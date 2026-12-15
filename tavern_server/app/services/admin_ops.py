"""管理后台运营引擎：审计日志、系统报错聚合、全站公告与维护模式、趋势与毛利分析、模型巡检与 SQLite 热备份。"""

from __future__ import annotations

from collections import defaultdict
from datetime import datetime, timedelta, timezone
import gzip
import json
from pathlib import Path
import re
import sqlite3
import tempfile
import threading
import time
from typing import Any, Dict, List, Optional, Tuple
import uuid
import httpx
from sqlalchemy import delete, func, select
from sqlalchemy.orm import Session
from ..core.database import SessionLocal
from ..models.entities import (
    AdminAuditLog,
    ChatMessageEntity,
    ChatSession,
    OfficialModel,
    SiteSetting,
    SystemErrorLog,
    User,
    WalletTransaction,
)

BROADCAST_SETTING_KEY = "site_broadcast_config"

_DEFAULT_BROADCAST: Dict[str, Any] = {
    "announcementEnabled": False,
    "announcementId": "",
    "announcementTitle": "",
    "announcementContent": "",
    "announcementLevel": "info",  # info | promo | warning | urgent
    "displayMode": "banner",  # banner | modal | both
    "platforms": ["all"],  # ["all"] | ["windows", "android", "web"]
    "startsAt": "",
    "endsAt": "",
    "maintenanceEnabled": False,
    "maintenanceTitle": "墨屿酒馆正在修缮升级",
    "maintenanceMessage": "酒馆正在进行短暂维护升级，请稍候片刻再推门入座。",
    "maintenanceEta": "",
    "updatedAt": "",
}

# 维护模式热缓存（2 秒 TTL，避免高频请求反复查库，保存配置时立即失效）
_broadcast_cache: Optional[Dict[str, Any]] = None
_broadcast_cache_ts: float = 0.0
_BROADCAST_CACHE_TTL_SEC = 2.0


def _utcnow() -> datetime:
    return datetime.now(timezone.utc)


def invalidate_broadcast_cache() -> None:
    global _broadcast_cache, _broadcast_cache_ts
    _broadcast_cache = None
    _broadcast_cache_ts = 0.0


def normalize_broadcast_payload(raw: Dict[str, Any]) -> Dict[str, Any]:
    out = dict(_DEFAULT_BROADCAST)
    if not isinstance(raw, dict):
        return out
    out["announcementEnabled"] = bool(raw.get("announcementEnabled", False))
    out["announcementId"] = str(raw.get("announcementId") or "").strip()[:64]
    out["announcementTitle"] = str(raw.get("announcementTitle") or "").strip()[:120]
    out["announcementContent"] = str(raw.get("announcementContent") or "").strip()[:2000]
    level = str(raw.get("announcementLevel") or "info").strip().lower()
    out["announcementLevel"] = level if level in ("info", "promo", "warning", "urgent") else "info"
    mode = str(raw.get("displayMode") or "banner").strip().lower()
    out["displayMode"] = mode if mode in ("banner", "modal", "both") else "banner"

    raw_plats = raw.get("platforms")
    if isinstance(raw_plats, list):
        valid = [
            str(p).strip().lower()
            for p in raw_plats
            if str(p).strip().lower() in ("all", "windows", "android", "web")
        ]
        out["platforms"] = ["all"] if (not valid or "all" in valid) else list(dict.fromkeys(valid))
    else:
        out["platforms"] = ["all"]

    out["startsAt"] = str(raw.get("startsAt") or "").strip()[:40]
    out["endsAt"] = str(raw.get("endsAt") or "").strip()[:40]
    out["maintenanceEnabled"] = bool(raw.get("maintenanceEnabled", False))
    out["maintenanceTitle"] = (
        str(raw.get("maintenanceTitle") or "").strip()[:120]
        or _DEFAULT_BROADCAST["maintenanceTitle"]
    )
    out["maintenanceMessage"] = (
        str(raw.get("maintenanceMessage") or "").strip()[:1000]
        or _DEFAULT_BROADCAST["maintenanceMessage"]
    )
    out["maintenanceEta"] = str(raw.get("maintenanceEta") or "").strip()[:80]
    out["updatedAt"] = str(raw.get("updatedAt") or "").strip()[:40]
    return out


def get_broadcast_config(db: Session, *, use_cache: bool = False) -> Dict[str, Any]:
    global _broadcast_cache, _broadcast_cache_ts
    now = time.monotonic()
    if use_cache and _broadcast_cache is not None and (now - _broadcast_cache_ts) < _BROADCAST_CACHE_TTL_SEC:
        return dict(_broadcast_cache)

    row = db.get(SiteSetting, BROADCAST_SETTING_KEY)
    parsed: Dict[str, Any] = {}
    if row and row.value_json:
        try:
            loaded = json.loads(row.value_json)
            if isinstance(loaded, dict):
                parsed = loaded
        except Exception:
            parsed = {}
    cfg = normalize_broadcast_payload(parsed)
    _broadcast_cache = dict(cfg)
    _broadcast_cache_ts = now
    return cfg


def save_broadcast_config(db: Session, raw: Dict[str, Any]) -> Dict[str, Any]:
    prev = get_broadcast_config(db, use_cache=False)
    cfg = normalize_broadcast_payload(raw)
    # 公告内容或标题变化且开启公告时，自动生成新 announcementId，确保客户端能弹出新公告
    content_changed = (
        cfg["announcementTitle"] != prev["announcementTitle"]
        or cfg["announcementContent"] != prev["announcementContent"]
    )
    if cfg["announcementEnabled"] and (not cfg["announcementId"] or content_changed):
        cfg["announcementId"] = f"ann_{uuid.uuid4().hex[:10]}"
    cfg["updatedAt"] = _utcnow().isoformat()

    row = db.get(SiteSetting, BROADCAST_SETTING_KEY)
    payload_text = json.dumps(cfg, ensure_ascii=False)
    if not row:
        row = SiteSetting(key=BROADCAST_SETTING_KEY, value_json=payload_text)
        db.add(row)
    else:
        row.value_json = payload_text
        row.updated_at = _utcnow()
    db.commit()
    invalidate_broadcast_cache()
    return cfg


def _parse_iso_dt(value: str) -> Optional[datetime]:
    text = (value or "").strip()
    if not text:
        return None
    try:
        dt = datetime.fromisoformat(text.replace("Z", "+00:00"))
        if dt.tzinfo is None:
            dt = dt.replace(tzinfo=timezone.utc)
        return dt
    except Exception:
        return None


def filter_public_broadcast(cfg: Dict[str, Any], platform: str = "all") -> Dict[str, Any]:
    """按当前时间与客户端平台过滤公开广播载荷。"""
    now = _utcnow()
    active = bool(cfg.get("announcementEnabled")) and bool(
        (cfg.get("announcementTitle") or "").strip()
        or (cfg.get("announcementContent") or "").strip()
    )
    starts_at = _parse_iso_dt(cfg.get("startsAt") or "")
    ends_at = _parse_iso_dt(cfg.get("endsAt") or "")
    if starts_at and now < starts_at:
        active = False
    if ends_at and now > ends_at:
        active = False

    plat = (platform or "all").strip().lower()
    plats = cfg.get("platforms") or ["all"]
    if plat and plat != "all" and "all" not in plats and plat not in plats:
        active = False

    return {
        "announcement": {
            "active": active,
            "id": cfg.get("announcementId") or "",
            "title": cfg.get("announcementTitle") or "",
            "content": cfg.get("announcementContent") or "",
            "level": cfg.get("announcementLevel") or "info",
            "displayMode": cfg.get("displayMode") or "banner",
            "platforms": plats,
            "startsAt": cfg.get("startsAt") or "",
            "endsAt": cfg.get("endsAt") or "",
        },
        "maintenance": {
            "enabled": bool(cfg.get("maintenanceEnabled")),
            "title": cfg.get("maintenanceTitle") or _DEFAULT_BROADCAST["maintenanceTitle"],
            "message": cfg.get("maintenanceMessage") or _DEFAULT_BROADCAST["maintenanceMessage"],
            "eta": cfg.get("maintenanceEta") or "",
        },
        "updatedAt": cfg.get("updatedAt") or "",
    }


def get_cached_maintenance_state() -> Dict[str, Any]:
    """中间件热路径读取当前维护模式状态（2 秒内存缓存）。"""
    global _broadcast_cache, _broadcast_cache_ts
    now = time.monotonic()
    if _broadcast_cache is not None and (now - _broadcast_cache_ts) < _BROADCAST_CACHE_TTL_SEC:
        cfg = _broadcast_cache
    else:
        try:
            with SessionLocal() as db:
                cfg = get_broadcast_config(db, use_cache=False)
        except Exception:
            cfg = _DEFAULT_BROADCAST
    return {
        "enabled": bool(cfg.get("maintenanceEnabled")),
        "title": cfg.get("maintenanceTitle") or _DEFAULT_BROADCAST["maintenanceTitle"],
        "message": cfg.get("maintenanceMessage") or _DEFAULT_BROADCAST["maintenanceMessage"],
        "eta": cfg.get("maintenanceEta") or "",
    }


# ───────────────────────── 审计日志 ─────────────────────────


def record_admin_audit(
    db: Session,
    *,
    admin_user: Optional[User],
    action: str,
    target_type: str = "",
    target_id: str = "",
    summary: str = "",
    detail: Optional[Dict[str, Any]] = None,
    commit: bool = False,
) -> AdminAuditLog:
    entry = AdminAuditLog(
        admin_id=admin_user.id if admin_user else "",
        admin_email=admin_user.email if admin_user else "",
        admin_nickname=admin_user.nickname if admin_user else "系统",
        action=action[:64],
        target_type=target_type[:40],
        target_id=str(target_id or "")[:64],
        summary=summary[:280],
        detail_json=json.dumps(detail or {}, ensure_ascii=False)[:4000],
    )
    db.add(entry)
    if commit:
        db.commit()
    return entry


def serialize_audit_log(row: AdminAuditLog) -> Dict[str, Any]:
    try:
        detail = json.loads(row.detail_json or "{}")
    except Exception:
        detail = {}
    return {
        "id": row.id,
        "adminId": row.admin_id,
        "adminEmail": row.admin_email,
        "adminNickname": row.admin_nickname,
        "action": row.action,
        "targetType": row.target_type,
        "targetId": row.target_id,
        "summary": row.summary,
        "detail": detail,
        "createdAt": row.created_at.isoformat() if row.created_at else "",
    }


# ───────────────────────── 线上错误聚合日志 ─────────────────────────


def classify_error_category(message: str, status_code: int = 0) -> str:
    low = (message or "").lower()
    if status_code in (503, 529) or any(
        k in low for k in ("at capacity", "overloaded", "满载", "server_is_overloaded")
    ):
        return "capacity"
    if status_code == 429 or "rate limit" in low or "限流" in low or "too many" in low:
        return "rate_limit"
    if status_code in (401, 403) or any(
        k in low for k in ("unauthorized", "invalid api key", "invalid_api_key", "鉴权", "密钥", "认证")
    ):
        return "auth"
    if status_code in (408, 504) or "timeout" in low or "timed out" in low or "超时" in low:
        return "timeout"
    if status_code >= 500 or any(k in low for k in ("bad gateway", "upstream", "上游", "502", "余额不足")):
        return "upstream"
    return "internal"


def record_system_error(
    *,
    message: str,
    source: str = "chat",
    category: Optional[str] = None,
    status_code: int = 0,
    user_id: str = "",
    model_name: str = "",
) -> None:
    """独立短事务落库报错，并滚动保留最新 500 条，自身失败绝不影响主流程。"""
    try:
        clean_msg = (message or "").strip()[:1500]
        cat = category or classify_error_category(clean_msg, status_code=status_code)
        with SessionLocal() as db:
            db.add(
                SystemErrorLog(
                    category=cat[:32],
                    source=source[:64],
                    status_code=int(status_code or 0),
                    user_id=(user_id or "")[:40],
                    model_name=(model_name or "")[:160],
                    message=clean_msg,
                )
            )
            db.commit()
            # 轻量滚动裁剪，控制总行数 <= 500
            total = int(db.scalar(select(func.count(SystemErrorLog.id))) or 0)
            if total > 550:
                keep_ids = db.scalars(
                    select(SystemErrorLog.id)
                    .order_by(SystemErrorLog.created_at.desc())
                    .limit(500)
                ).all()
                if keep_ids:
                    db.execute(delete(SystemErrorLog).where(SystemErrorLog.id.not_in(keep_ids)))
                    db.commit()
            _maybe_dispatch_error_burst_alert(db, cat, clean_msg)
    except Exception:
        pass


def serialize_error_log(row: SystemErrorLog) -> Dict[str, Any]:
    return {
        "id": row.id,
        "category": row.category,
        "source": row.source,
        "statusCode": row.status_code,
        "userId": row.user_id,
        "modelName": row.model_name,
        "message": row.message,
        "createdAt": row.created_at.isoformat() if row.created_at else "",
    }


# ───────────────────────── 单用户每日消费上限防刷校验 ─────────────────────────


def get_user_today_spend(db: Session, user_id: str) -> float:
    now = _utcnow()
    day_start = datetime(now.year, now.month, now.day, tzinfo=timezone.utc)
    spent = float(
        db.scalar(
            select(func.sum(WalletTransaction.amount)).where(
                WalletTransaction.user_id == user_id,
                WalletTransaction.tx_type == "usage",
                WalletTransaction.created_at >= day_start,
            )
        )
        or 0.0
    )
    return round(abs(spent), 6)


def check_user_daily_spend_limit(db: Session, user: User, *, charge: float = 0.0) -> None:
    limit = float(getattr(user, "daily_spend_limit", 0.0) or 0.0)
    if limit <= 0:
        return
    spent = get_user_today_spend(db, user.id)
    if spent < limit and round(spent + charge, 6) > limit:
        raise ValueError(f"本次消费将超过每日上限 ¥{limit:.2f}，请减少回复长度或切换模型")
    if spent >= limit:
        raise ValueError(
            f"今日官方模型消费已达管理员设定的每日上限 ¥{limit:.2f}（今日已消耗 ¥{spent:.2f}），如需调额请联系站长或切换自有/本机模型"
        )


# ───────────────────────── 经营趋势与官方模型毛利分析 ─────────────────────────


def _utc_day_key(dt: Optional[datetime]) -> str:
    if dt is None:
        return ""
    if dt.tzinfo is None:
        dt = dt.replace(tzinfo=timezone.utc)
    else:
        dt = dt.astimezone(timezone.utc)
    return dt.strftime("%Y-%m-%d")


def build_trends_analytics(db: Session, *, days: int = 14) -> Dict[str, Any]:
    days = max(3, min(int(days or 14), 90))
    now = _utcnow()
    today = datetime(now.year, now.month, now.day, tzinfo=timezone.utc)
    start_dt = today - timedelta(days=days - 1)

    day_keys = [(start_dt + timedelta(days=i)).strftime("%Y-%m-%d") for i in range(days)]
    buckets: Dict[str, Dict[str, Any]] = {
        k: {
            "date": k,
            "newUsers": 0,
            "activeUsers": 0,
            "messages": 0,
            "recharge": 0.0,
            "usage": 0.0,
            "tokens": 0,
        }
        for k in day_keys
    }
    dau_sets: Dict[str, set[str]] = defaultdict(set)

    # 1. 每日新增用户
    for (created_at,) in db.execute(
        select(User.created_at).where(User.created_at >= start_dt)
    ).all():
        k = _utc_day_key(created_at)
        if k in buckets:
            buckets[k]["newUsers"] += 1

    # 2. 每日消息量 + 活跃用户（通过会话归属 user_id）
    msg_rows = db.execute(
        select(ChatMessageEntity.created_at, ChatSession.user_id)
        .join(ChatSession, ChatSession.id == ChatMessageEntity.chat_id)
        .where(ChatMessageEntity.created_at >= start_dt)
    ).all()
    for created_at, uid in msg_rows:
        k = _utc_day_key(created_at)
        if k in buckets:
            buckets[k]["messages"] += 1
            if uid:
                dau_sets[k].add(str(uid))

    # 3. 每日财务流水 + 模型维度营收与毛利统计
    tx_rows = db.scalars(
        select(WalletTransaction).where(WalletTransaction.created_at >= start_dt)
    ).all()
    for tx in tx_rows:
        k = _utc_day_key(tx.created_at)
        if k in buckets:
            if tx.user_id:
                dau_sets[k].add(str(tx.user_id))
            if tx.tx_type == "recharge":
                buckets[k]["recharge"] = round(buckets[k]["recharge"] + max(0.0, float(tx.amount or 0.0)), 4)
            elif tx.tx_type == "usage":
                buckets[k]["usage"] = round(buckets[k]["usage"] + abs(float(tx.amount or 0.0)), 4)
                buckets[k]["tokens"] += int(tx.prompt_tokens or 0) + int(tx.completion_tokens or 0)

    for k, uids in dau_sets.items():
        buckets[k]["activeUsers"] = len(uids)

    # 4. 官方模型全周期毛利与用量排行
    models_by_id = {m.id: m for m in db.scalars(select(OfficialModel)).all()}
    model_stats: Dict[str, Dict[str, Any]] = {}
    all_usage_txs = db.scalars(
        select(WalletTransaction).where(WalletTransaction.tx_type == "usage")
    ).all()
    for tx in all_usage_txs:
        key = tx.official_model_id or tx.model_name or "unknown"
        model_obj = models_by_id.get(tx.official_model_id or "")
        if key not in model_stats:
            model_stats[key] = {
                "modelId": tx.official_model_id or "",
                "displayName": model_obj.display_name if model_obj else (tx.model_name or "已删除模型"),
                "modelName": model_obj.model_name if model_obj else (tx.model_name or ""),
                "calls": 0,
                "cacheHitCalls": 0,
                "promptTokens": 0,
                "cachedTokens": 0,
                "completionTokens": 0,
                "revenue": 0.0,
                "estimatedCost": 0.0,
                "costConfigured": bool(
                    model_obj
                    and (
                        float(getattr(model_obj, "cost_input_per_m", 0.0) or 0.0) > 0
                        or float(getattr(model_obj, "cost_output_per_m", 0.0) or 0.0) > 0
                    )
                ),
            }
        st = model_stats[key]
        st["calls"] += 1
        if tx.cache_hit:
            st["cacheHitCalls"] += 1
        pt = int(tx.prompt_tokens or 0)
        ct = int(tx.cached_tokens or 0)
        ot = int(tx.completion_tokens or 0)
        st["promptTokens"] += pt
        st["cachedTokens"] += ct
        st["completionTokens"] += ot
        st["revenue"] += abs(float(tx.amount or 0.0))
        if model_obj is not None:
            ci = float(getattr(model_obj, "cost_input_per_m", 0.0) or 0.0)
            co = float(getattr(model_obj, "cost_output_per_m", 0.0) or 0.0)
            if ci > 0 or co > 0:
                st["estimatedCost"] += (pt / 1_000_000.0) * ci + (ot / 1_000_000.0) * co

    ranking: List[Dict[str, Any]] = []
    for st in model_stats.values():
        rev = round(st["revenue"], 4)
        cost = round(st["estimatedCost"], 4)
        profit = round(rev - cost, 4) if st["costConfigured"] else None
        margin = round((profit / rev) * 100.0, 1) if (profit is not None and rev > 0) else None
        calls = st["calls"]
        ranking.append(
            {
                **st,
                "revenue": rev,
                "estimatedCost": cost,
                "grossProfit": profit,
                "grossMarginPct": margin,
                "cacheHitRate": round((st["cacheHitCalls"] / calls * 100.0) if calls else 0.0, 1),
            }
        )
    ranking.sort(key=lambda x: (x["revenue"], x["calls"]), reverse=True)

    series = [buckets[k] for k in day_keys]
    return {
        "days": days,
        "series": series,
        "totals": {
            "newUsers": sum(x["newUsers"] for x in series),
            "messages": sum(x["messages"] for x in series),
            "recharge": round(sum(x["recharge"] for x in series), 4),
            "usage": round(sum(x["usage"] for x in series), 4),
            "tokens": sum(x["tokens"] for x in series),
            "peakDau": max((x["activeUsers"] for x in series), default=0),
        },
        "modelRanking": ranking,
    }


# ───────────────────────── 官方模型连通性健康巡检 ─────────────────────────


def _normalize_probe_url(base_url: str) -> str:
    base = (base_url or "").strip().rstrip("/")
    if not base:
        return ""
    if base.endswith("/models"):
        return base
    if base.endswith("/v1") or base.endswith("/v1beta"):
        return f"{base}/models"
    return f"{base}/v1/models"


async def probe_official_model_health(model: OfficialModel) -> Dict[str, Any]:
    checked_at = _utcnow().isoformat()
    base = (model.base_url or "").strip()
    key = (model.api_key or "").strip()
    if not base or not key:
        return {
            "modelId": model.id,
            "displayName": model.display_name,
            "modelName": model.model_name,
            "ok": False,
            "status": "unconfigured",
            "statusCode": 0,
            "latencyMs": 0,
            "error": "未配置上游 BaseURL 或 API Key",
            "hasFallback": bool((model.fallback_base_url or "").strip() and (model.fallback_api_key or "").strip()),
            "checkedAt": checked_at,
        }

    probe_url = _normalize_probe_url(base)
    headers = {"Authorization": f"Bearer {key}", "Accept": "application/json"}
    t0 = time.perf_counter()
    try:
        async with httpx.AsyncClient(timeout=10.0, follow_redirects=True) as client:
            resp = await client.get(probe_url, headers=headers)
        latency_ms = int((time.perf_counter() - t0) * 1000)
        ok = 200 <= resp.status_code < 300
        status_label = "healthy" if (ok and latency_ms < 2500) else ("slow" if ok else "error")
        err = "" if ok else f"HTTP {resp.status_code}: {resp.text[:160].strip()}"
        return {
            "modelId": model.id,
            "displayName": model.display_name,
            "modelName": model.model_name,
            "ok": ok,
            "status": status_label,
            "statusCode": resp.status_code,
            "latencyMs": latency_ms,
            "error": err,
            "hasFallback": bool((model.fallback_base_url or "").strip() and (model.fallback_api_key or "").strip()),
            "checkedAt": checked_at,
        }
    except Exception as exc:
        latency_ms = int((time.perf_counter() - t0) * 1000)
        return {
            "modelId": model.id,
            "displayName": model.display_name,
            "modelName": model.model_name,
            "ok": False,
            "status": "error",
            "statusCode": 0,
            "latencyMs": latency_ms,
            "error": str(exc)[:180],
            "hasFallback": bool((model.fallback_base_url or "").strip() and (model.fallback_api_key or "").strip()),
            "checkedAt": checked_at,
        }


# ───────────────────────── SQLite 一致性在线热备份 ─────────────────────────


def create_sqlite_backup_gzip_bytes(database_url: str) -> bytes:
    """使用 SQLite 原生 online backup API 制作零锁库一致性快照并 GZip 压缩。"""
    if not database_url.startswith("sqlite:///"):
        raise ValueError("当前数据库非本地 SQLite 文件，不支持直接导出 SQLite 热备份")
    raw_path = database_url.replace("sqlite:///", "", 1)
    if raw_path == ":memory:" or raw_path.startswith(":memory:"):
        raise ValueError("内存测试数据库不支持导出文件快照")
    src_path = Path(raw_path)
    if not src_path.is_file():
        raise FileNotFoundError(f"数据库文件不存在：{src_path}")

    with tempfile.TemporaryDirectory(prefix="moyu_backup_") as tmpdir:
        dst_path = Path(tmpdir) / "tavern_backup.db"
        src_conn = sqlite3.connect(str(src_path), timeout=15.0)
        dst_conn = sqlite3.connect(str(dst_path))
        try:
            src_conn.backup(dst_conn)
        finally:
            dst_conn.close()
            src_conn.close()
        raw_bytes = dst_path.read_bytes()
    return gzip.compress(raw_bytes, compresslevel=6)


_SAFE_BACKUP_NAME_RE = re.compile(r"^moyu_tavern_(?:auto|manual)_\d{8}_\d{6}\.db\.gz$")


def get_sqlite_backup_dir(database_url: str) -> Path:
    if not database_url.startswith("sqlite:///"):
        raise ValueError("当前数据库非本地 SQLite 文件，不支持归档热备份")
    raw_path = database_url.replace("sqlite:///", "", 1)
    if raw_path == ":memory:" or raw_path.startswith(":memory:"):
        raise ValueError("内存测试数据库不支持文件归档热备份")
    db_file = Path(raw_path).resolve()
    backup_dir = db_file.parent / "backups"
    backup_dir.mkdir(parents=True, exist_ok=True)
    return backup_dir


def list_sqlite_backups(database_url: str) -> List[Dict[str, Any]]:
    try:
        backup_dir = get_sqlite_backup_dir(database_url)
    except ValueError:
        return []
    items: List[Dict[str, Any]] = []
    for p in sorted(backup_dir.glob("*.db.gz"), key=lambda x: x.stat().st_mtime, reverse=True):
        if not _SAFE_BACKUP_NAME_RE.match(p.name):
            continue
        st = p.stat()
        items.append(
            {
                "filename": p.name,
                "sizeBytes": int(st.st_size),
                "sizeKb": round(st.st_size / 1024.0, 1),
                "kind": "manual" if "_manual_" in p.name else "auto",
                "createdAt": datetime.fromtimestamp(st.st_mtime, tz=timezone.utc).isoformat(),
            }
        )
    return items


def create_scheduled_sqlite_backup(
    database_url: str,
    *,
    keep: int = 7,
    only_if_due_hours: float = 0.0,
    manual: bool = False,
) -> Optional[Dict[str, Any]]:
    """生成 SQLite GZip 热备份文件并按 keep 份自动滚存清理旧备份。"""
    backup_dir = get_sqlite_backup_dir(database_url)
    existing = list_sqlite_backups(database_url)
    if only_if_due_hours > 0 and existing:
        newest = backup_dir / existing[0]["filename"]
        age_hours = (time.time() - newest.stat().st_mtime) / 3600.0
        if age_hours < only_if_due_hours:
            return None

    gz_bytes = create_sqlite_backup_gzip_bytes(database_url)
    stamp = _utcnow().strftime("%Y%m%d_%H%M%S")
    tag = "manual" if manual else "auto"
    filename = f"moyu_tavern_{tag}_{stamp}.db.gz"
    target = backup_dir / filename
    tmp = backup_dir / f".{filename}.tmp"
    tmp.write_bytes(gz_bytes)
    tmp.replace(target)

    # 按修改时间倒序保留最新 keep 份
    keep_n = max(1, min(int(keep or 7), 30))
    all_files = sorted(
        [p for p in backup_dir.glob("*.db.gz") if _SAFE_BACKUP_NAME_RE.match(p.name)],
        key=lambda x: x.stat().st_mtime,
        reverse=True,
    )
    for stale in all_files[keep_n:]:
        try:
            stale.unlink(missing_ok=True)
        except Exception:
            pass

    st = target.stat()
    return {
        "filename": filename,
        "sizeBytes": int(st.st_size),
        "sizeKb": round(st.st_size / 1024.0, 1),
        "kind": tag,
        "createdAt": datetime.fromtimestamp(st.st_mtime, tz=timezone.utc).isoformat(),
    }


def resolve_sqlite_backup_file(database_url: str, filename: str) -> Path:
    clean = (filename or "").strip()
    if not _SAFE_BACKUP_NAME_RE.match(clean):
        raise ValueError("非法的备份文件名")
    backup_dir = get_sqlite_backup_dir(database_url)
    target = (backup_dir / clean).resolve()
    if target.parent != backup_dir.resolve() or not target.is_file():
        raise FileNotFoundError("指定的备份文件不存在")
    return target


# ───────────────────────── 异常 Webhook 实时告警引擎 ─────────────────────────

ALERT_WEBHOOK_SETTING_KEY = "alert_webhook_config"
_ALERT_COOLDOWN_LOCK = threading.Lock()
_LAST_BURST_ALERT_AT: float = 0.0

_DEFAULT_WEBHOOK_CONFIG: Dict[str, Any] = {
    "enabled": False,
    "url": "",
    "provider": "auto",  # auto | feishu | dingtalk | wecom | discord | bark | generic
    "errorBurstThreshold": 5,
    "cooldownMinutes": 15,
    "notifyOnMaintenance": True,
    "updatedAt": "",
}


def get_webhook_config(db: Session) -> Dict[str, Any]:
    cfg = dict(_DEFAULT_WEBHOOK_CONFIG)
    row = db.get(SiteSetting, ALERT_WEBHOOK_SETTING_KEY)
    if row and row.value_json:
        try:
            saved = json.loads(row.value_json)
            if isinstance(saved, dict):
                cfg.update(saved)
        except Exception:
            pass
    cfg["enabled"] = bool(cfg.get("enabled", False))
    cfg["url"] = str(cfg.get("url") or "").strip()[:600]
    provider = str(cfg.get("provider") or "auto").strip().lower()
    if provider not in ("auto", "feishu", "dingtalk", "wecom", "discord", "bark", "generic"):
        provider = "auto"
    cfg["provider"] = provider
    cfg["errorBurstThreshold"] = max(1, min(int(cfg.get("errorBurstThreshold") or 5), 200))
    cfg["cooldownMinutes"] = max(1, min(int(cfg.get("cooldownMinutes") or 15), 1440))
    cfg["notifyOnMaintenance"] = bool(cfg.get("notifyOnMaintenance", True))
    return cfg


def save_webhook_config(db: Session, payload: Dict[str, Any]) -> Dict[str, Any]:
    cur = get_webhook_config(db)
    cur["enabled"] = bool(payload.get("enabled", cur["enabled"]))
    if "url" in payload and payload["url"] is not None:
        cur["url"] = str(payload["url"]).strip()[:600]
    if "provider" in payload and payload["provider"]:
        p = str(payload["provider"]).strip().lower()
        if p in ("auto", "feishu", "dingtalk", "wecom", "discord", "bark", "generic"):
            cur["provider"] = p
    if "errorBurstThreshold" in payload and payload["errorBurstThreshold"] is not None:
        cur["errorBurstThreshold"] = max(1, min(int(payload["errorBurstThreshold"]), 200))
    if "cooldownMinutes" in payload and payload["cooldownMinutes"] is not None:
        cur["cooldownMinutes"] = max(1, min(int(payload["cooldownMinutes"]), 1440))
    if "notifyOnMaintenance" in payload:
        cur["notifyOnMaintenance"] = bool(payload["notifyOnMaintenance"])
    cur["updatedAt"] = _utcnow().isoformat()

    raw = json.dumps(cur, ensure_ascii=False)
    row = db.get(SiteSetting, ALERT_WEBHOOK_SETTING_KEY)
    if not row:
        db.add(SiteSetting(key=ALERT_WEBHOOK_SETTING_KEY, value_json=raw))
    else:
        row.value_json = raw
    db.commit()
    return cur


def _detect_webhook_provider(url: str, configured: str) -> str:
    if configured and configured != "auto":
        return configured
    low = (url or "").lower()
    if "feishu.cn" in low or "larksuite.com" in low:
        return "feishu"
    if "dingtalk.com" in low:
        return "dingtalk"
    if "qyapi.weixin.qq.com" in low:
        return "wecom"
    if "discord.com/api/webhooks" in low or "discordapp.com/api/webhooks" in low:
        return "discord"
    if "api.day.app" in low or "/push" in low and "bark" in low:
        return "bark"
    return "generic"


def build_webhook_payload(
    url: str,
    provider: str,
    *,
    title: str,
    body: str,
    level: str = "warning",
) -> Dict[str, Any]:
    actual = _detect_webhook_provider(url, provider)
    text_msg = f"【墨屿酒馆告警】{title}\n{body}"
    if actual == "feishu":
        return {"msg_type": "text", "content": {"text": text_msg}}
    if actual == "dingtalk":
        return {"msgtype": "text", "text": {"content": text_msg}}
    if actual == "wecom":
        return {"msgtype": "markdown", "markdown": {"content": f"**{title}**\n{body}"}}
    if actual == "discord":
        return {"content": f"**{title}**\n{body}"}
    if actual == "bark":
        return {"title": title, "body": body, "group": "墨屿酒馆"}
    return {
        "event": "moyu_tavern_alert",
        "level": level,
        "title": title,
        "message": body,
        "timestamp": _utcnow().isoformat(),
    }


async def send_webhook_alert_async(
    cfg: Dict[str, Any],
    *,
    title: str,
    body: str,
    level: str = "warning",
) -> Tuple[bool, str]:
    url = str(cfg.get("url") or "").strip()
    if not url.startswith(("http://", "https://")):
        return False, "请先填写有效的 http(s) Webhook 地址"
    payload = build_webhook_payload(
        url,
        str(cfg.get("provider") or "auto"),
        title=title,
        body=body,
        level=level,
    )
    try:
        async with httpx.AsyncClient(timeout=8.0, follow_redirects=True) as client:
            resp = await client.post(url, json=payload)
        if 200 <= resp.status_code < 300:
            return True, f"推送成功（HTTP {resp.status_code}）"
        return False, f"目标返回 HTTP {resp.status_code}: {resp.text[:160].strip()}"
    except Exception as exc:
        return False, f"请求失败：{str(exc)[:160]}"


def _dispatch_webhook_in_background(
    cfg: Dict[str, Any], *, title: str, body: str, level: str = "warning"
) -> None:
    url = str(cfg.get("url") or "").strip()
    if not cfg.get("enabled") or not url.startswith(("http://", "https://")):
        return
    payload = build_webhook_payload(
        url,
        str(cfg.get("provider") or "auto"),
        title=title,
        body=body,
        level=level,
    )

    def _worker() -> None:
        try:
            with httpx.Client(timeout=6.0, follow_redirects=True) as client:
                client.post(url, json=payload)
        except Exception:
            pass

    threading.Thread(target=_worker, daemon=True).start()


def _maybe_dispatch_error_burst_alert(db: Session, category: str, recent_msg: str) -> None:
    global _LAST_BURST_ALERT_AT
    cfg = get_webhook_config(db)
    if not cfg.get("enabled") or not cfg.get("url"):
        return
    cooldown_sec = int(cfg.get("cooldownMinutes") or 15) * 60
    now_mono = time.monotonic()
    with _ALERT_COOLDOWN_LOCK:
        if _LAST_BURST_ALERT_AT > 0 and (now_mono - _LAST_BURST_ALERT_AT) < cooldown_sec:
            return
    since = _utcnow() - timedelta(minutes=10)
    recent_cnt = int(
        db.scalar(select(func.count(SystemErrorLog.id)).where(SystemErrorLog.created_at >= since))
        or 0
    )
    threshold = int(cfg.get("errorBurstThreshold") or 5)
    if recent_cnt < threshold:
        return
    with _ALERT_COOLDOWN_LOCK:
        if _LAST_BURST_ALERT_AT > 0 and (now_mono - _LAST_BURST_ALERT_AT) < cooldown_sec:
            return
        _LAST_BURST_ALERT_AT = now_mono
    _dispatch_webhook_in_background(
        cfg,
        title=f"近 10 分钟线上报错已达 {recent_cnt} 条",
        body=f"最新分类：{category}\n摘要：{recent_msg[:220]}\n请前往管理后台「审计与运维」查看详情。",
        level="error",
    )


def notify_maintenance_changed_if_enabled(db: Session, saved_broadcast: Dict[str, Any], operator: str) -> None:
    cfg = get_webhook_config(db)
    if not cfg.get("enabled") or not cfg.get("notifyOnMaintenance"):
        return
    state = "开启停服维护" if saved_broadcast.get("maintenanceEnabled") else "关闭维护（恢复服务）"
    _dispatch_webhook_in_background(
        cfg,
        title=f"全站维护状态变更：{state}",
        body=f"操作管理员：{operator}\n维护提示：{saved_broadcast.get('maintenanceTitle', '')}",
        level="info",
    )
