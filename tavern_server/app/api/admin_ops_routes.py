"""管理后台运维子路由：经营趋势与毛利、公告与维护、审计与异常日志、自动热备份、Webhook 告警与 CSV 导出。"""

from __future__ import annotations

import csv
from datetime import datetime, timezone
import io
from typing import List

from fastapi import APIRouter, Depends, HTTPException, Query
from fastapi.responses import Response
from pydantic import BaseModel, Field
from sqlalchemy import delete, func, or_, select
from sqlalchemy.orm import Session

from ..core.config import get_settings
from ..core.database import get_db
from ..core.security import require_admin_user
from ..models.entities import (
    AdminAuditLog,
    RedeemVoucher,
    SystemErrorLog,
    User,
    WalletTransaction,
)
from ..services.admin_ops import (
    build_trends_analytics,
    create_scheduled_sqlite_backup,
    create_sqlite_backup_gzip_bytes,
    get_broadcast_config,
    get_webhook_config,
    list_sqlite_backups,
    notify_maintenance_changed_if_enabled,
    record_admin_audit,
    resolve_sqlite_backup_file,
    save_broadcast_config,
    save_webhook_config,
    send_webhook_alert_async,
    serialize_audit_log,
    serialize_error_log,
)

ops_router = APIRouter(tags=["admin-ops"])


@ops_router.get("/analytics/trends")
def admin_analytics_trends(
    days: int = Query(default=14, ge=3, le=90),
    _: User = Depends(require_admin_user),
    db: Session = Depends(get_db),
):
    """返回最近 N 天经营趋势序列（新增/日活/消息/充值/消耗/Token）与官方模型毛利排行。"""
    return build_trends_analytics(db, days=days)


class AdminBroadcastRequest(BaseModel):
    announcementEnabled: bool = False
    announcementId: str = ""
    announcementTitle: str = Field(default="", max_length=120)
    announcementContent: str = Field(default="", max_length=2000)
    announcementLevel: str = "info"
    displayMode: str = "banner"
    platforms: List[str] = Field(default_factory=lambda: ["all"])
    startsAt: str = ""
    endsAt: str = ""
    maintenanceEnabled: bool = False
    maintenanceTitle: str = Field(default="墨屿酒馆正在修缮升级", max_length=120)
    maintenanceMessage: str = Field(
        default="酒馆正在进行短暂维护升级，请稍候片刻再推门入座。",
        max_length=1000,
    )
    maintenanceEta: str = Field(default="", max_length=80)


@ops_router.get("/broadcast")
def admin_get_broadcast(
    _: User = Depends(require_admin_user),
    db: Session = Depends(get_db),
):
    return {"config": get_broadcast_config(db, use_cache=False)}


@ops_router.put("/broadcast")
def admin_update_broadcast(
    req: AdminBroadcastRequest,
    admin_user: User = Depends(require_admin_user),
    db: Session = Depends(get_db),
):
    prev = get_broadcast_config(db, use_cache=False)
    saved = save_broadcast_config(db, req.model_dump())
    record_admin_audit(
        db,
        admin_user=admin_user,
        action="site.broadcast_update",
        target_type="site_setting",
        target_id="site_broadcast_config",
        summary=(
            f"更新全站公告({'开' if saved['announcementEnabled'] else '关'})"
            f"与维护模式({'开' if saved['maintenanceEnabled'] else '关'})"
        ),
        detail={
            "announcementEnabled": saved["announcementEnabled"],
            "announcementTitle": saved["announcementTitle"],
            "maintenanceEnabled": saved["maintenanceEnabled"],
        },
        commit=True,
    )
    if bool(prev.get("maintenanceEnabled")) != bool(saved.get("maintenanceEnabled")):
        notify_maintenance_changed_if_enabled(
            db, saved, admin_user.nickname or admin_user.email
        )
    return {"config": saved}


@ops_router.get("/audit-logs")
def admin_list_audit_logs(
    action: str = Query(default=""),
    q: str = Query(default=""),
    limit: int = Query(default=100, ge=1, le=300),
    _: User = Depends(require_admin_user),
    db: Session = Depends(get_db),
):
    stmt = select(AdminAuditLog).order_by(AdminAuditLog.created_at.desc())
    if action.strip():
        stmt = stmt.where(AdminAuditLog.action.like(f"{action.strip()}%"))
    if q.strip():
        like = f"%{q.strip()}%"
        stmt = stmt.where(
            or_(
                AdminAuditLog.summary.ilike(like),
                AdminAuditLog.admin_nickname.ilike(like),
                AdminAuditLog.target_id.ilike(like),
            )
        )
    rows = db.scalars(stmt.limit(limit)).all()
    return {"logs": [serialize_audit_log(r) for r in rows]}


@ops_router.get("/error-logs")
def admin_list_error_logs(
    category: str = Query(default=""),
    limit: int = Query(default=120, ge=1, le=300),
    _: User = Depends(require_admin_user),
    db: Session = Depends(get_db),
):
    cat_counts_rows = db.execute(
        select(SystemErrorLog.category, func.count(SystemErrorLog.id)).group_by(
            SystemErrorLog.category
        )
    ).all()
    summary = {str(cat): int(cnt) for cat, cnt in cat_counts_rows}
    stmt = select(SystemErrorLog).order_by(SystemErrorLog.created_at.desc())
    if category.strip() and category.strip() != "all":
        stmt = stmt.where(SystemErrorLog.category == category.strip())
    rows = db.scalars(stmt.limit(limit)).all()
    return {
        "total": sum(summary.values()),
        "summary": summary,
        "logs": [serialize_error_log(r) for r in rows],
    }


@ops_router.delete("/error-logs")
def admin_clear_error_logs(
    admin_user: User = Depends(require_admin_user),
    db: Session = Depends(get_db),
):
    deleted = db.execute(delete(SystemErrorLog)).rowcount or 0
    record_admin_audit(
        db,
        admin_user=admin_user,
        action="ops.clear_errors",
        target_type="system_error_log",
        summary=f"清空线上异常日志（共 {deleted} 条）",
    )
    db.commit()
    return {"ok": True, "deleted": int(deleted)}


@ops_router.get("/backup/sqlite")
def admin_download_sqlite_backup(
    admin_user: User = Depends(require_admin_user),
    db: Session = Depends(get_db),
):
    """在线一致性 SQLite 热备份并 GZip 压缩直下（绝不锁库）。"""
    settings = get_settings()
    try:
        gz_bytes = create_sqlite_backup_gzip_bytes(settings.database_url)
    except (ValueError, FileNotFoundError) as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc
    record_admin_audit(
        db,
        admin_user=admin_user,
        action="ops.sqlite_backup",
        target_type="database",
        summary=f"下载 SQLite 一致性热备份 ({len(gz_bytes) // 1024} KB)",
        commit=True,
    )
    stamp = datetime.now(timezone.utc).strftime("%Y%m%d_%H%M%S")
    return Response(
        content=gz_bytes,
        media_type="application/gzip",
        headers={
            "Content-Disposition": f'attachment; filename="moyu_tavern_backup_{stamp}.db.gz"',
            "Cache-Control": "no-store",
        },
    )


@ops_router.get("/backups")
def admin_list_sqlite_backups(
    _: User = Depends(require_admin_user),
):
    """列出服务器磁盘上自动/手动滚存保存的 SQLite GZip 热备份归档。"""
    settings = get_settings()
    return {"backups": list_sqlite_backups(settings.database_url)}


@ops_router.post("/backups/create")
def admin_create_sqlite_backup_archive(
    keep: int = Query(default=7, ge=1, le=30),
    admin_user: User = Depends(require_admin_user),
    db: Session = Depends(get_db),
):
    """立即在服务器创建一份归档热备份（按 keep 份滚存保留）。"""
    settings = get_settings()
    try:
        item = create_scheduled_sqlite_backup(
            settings.database_url, keep=keep, manual=True
        )
    except (ValueError, FileNotFoundError) as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc
    record_admin_audit(
        db,
        admin_user=admin_user,
        action="ops.sqlite_backup_archive",
        target_type="database",
        target_id=item["filename"] if item else "",
        summary=f"生成服务器归档热备份 {item['filename'] if item else ''}",
        commit=True,
    )
    return {
        "created": item,
        "backups": list_sqlite_backups(settings.database_url),
    }


@ops_router.get("/backups/{filename}")
def admin_download_archived_backup(
    filename: str,
    admin_user: User = Depends(require_admin_user),
    db: Session = Depends(get_db),
):
    """下载指定的历史自动/手动归档 SQLite 备份。"""
    settings = get_settings()
    try:
        path = resolve_sqlite_backup_file(settings.database_url, filename)
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc
    except FileNotFoundError as exc:
        raise HTTPException(status_code=404, detail=str(exc)) from exc
    data = path.read_bytes()
    record_admin_audit(
        db,
        admin_user=admin_user,
        action="ops.sqlite_backup_download",
        target_type="database",
        target_id=path.name,
        summary=f"下载归档热备份 {path.name}",
        commit=True,
    )
    return Response(
        content=data,
        media_type="application/gzip",
        headers={
            "Content-Disposition": f'attachment; filename="{path.name}"',
            "Cache-Control": "no-store",
        },
    )


class AdminWebhookConfigRequest(BaseModel):
    enabled: bool = False
    url: str = Field(default="", max_length=600)
    provider: str = Field(default="auto", max_length=24)
    errorBurstThreshold: int = Field(default=5, ge=1, le=200)
    cooldownMinutes: int = Field(default=15, ge=1, le=1440)
    notifyOnMaintenance: bool = True


@ops_router.get("/alerts/webhook")
def admin_get_webhook_config(
    _: User = Depends(require_admin_user),
    db: Session = Depends(get_db),
):
    return {"config": get_webhook_config(db)}


@ops_router.put("/alerts/webhook")
def admin_update_webhook_config(
    req: AdminWebhookConfigRequest,
    admin_user: User = Depends(require_admin_user),
    db: Session = Depends(get_db),
):
    saved = save_webhook_config(db, req.model_dump())
    record_admin_audit(
        db,
        admin_user=admin_user,
        action="ops.webhook_update",
        target_type="site_setting",
        target_id="alert_webhook_config",
        summary=f"更新异常告警 Webhook（{'启用' if saved['enabled'] else '关闭'} / {saved['provider']}）",
        commit=True,
    )
    return {"config": saved}


@ops_router.post("/alerts/webhook/test")
async def admin_test_webhook(
    req: AdminWebhookConfigRequest | None = None,
    admin_user: User = Depends(require_admin_user),
    db: Session = Depends(get_db),
):
    cfg = get_webhook_config(db)
    if req is not None:
        if req.url.strip():
            cfg["url"] = req.url.strip()
        if req.provider.strip():
            cfg["provider"] = req.provider.strip()
    ok, detail = await send_webhook_alert_async(
        cfg,
        title="告警通道连通性测试",
        body=f"由管理员「{admin_user.nickname or admin_user.email}」从墨屿酒馆管理后台发起，收到此消息说明 Webhook 告警配置正常。",
        level="info",
    )
    return {"ok": ok, "detail": detail}


@ops_router.get("/export/finance.csv")
def admin_export_finance_csv(
    tx_type: str = Query(default="all"),
    admin_user: User = Depends(require_admin_user),
    db: Session = Depends(get_db),
):
    """导出财务与官方模型调用流水 CSV（带 UTF-8 BOM 方便 Excel 直接打开）。"""
    stmt = select(WalletTransaction).order_by(WalletTransaction.created_at.desc())
    if tx_type in ("recharge", "gift", "voucher", "refund", "usage"):
        stmt = stmt.where(WalletTransaction.tx_type == tx_type)
    rows = db.scalars(stmt.limit(5000)).all()
    uids = {t.user_id for t in rows}
    umap = {
        u.id: (u.nickname, u.email)
        for u in (db.scalars(select(User).where(User.id.in_(uids))).all() if uids else [])
    }

    buf = io.StringIO()
    buf.write("\ufeff")
    writer = csv.writer(buf)
    writer.writerow(
        [
            "流水ID",
            "时间(UTC)",
            "类型",
            "用户昵称",
            "用户邮箱",
            "金额(元)",
            "变动后余额",
            "模型",
            "输入Token",
            "缓存命中Token",
            "输出Token",
            "备注说明",
        ]
    )
    for t in rows:
        nick, mail = umap.get(t.user_id, ("", ""))
        writer.writerow(
            [
                t.id,
                t.created_at.isoformat() if t.created_at else "",
                t.tx_type,
                nick,
                mail,
                f"{float(t.amount or 0.0):.6f}",
                f"{float(t.balance_after or 0.0):.6f}",
                t.model_name or "",
                int(t.prompt_tokens or 0),
                int(t.cached_tokens or 0),
                int(t.completion_tokens or 0),
                t.description or "",
            ]
        )
    record_admin_audit(
        db,
        admin_user=admin_user,
        action="ops.export_finance_csv",
        target_type="wallet_transaction",
        summary=f"导出财务对账 CSV（{len(rows)} 条）",
        commit=True,
    )
    stamp = datetime.now(timezone.utc).strftime("%Y%m%d_%H%M%S")
    return Response(
        content=buf.getvalue().encode("utf-8"),
        media_type="text/csv; charset=utf-8",
        headers={
            "Content-Disposition": f'attachment; filename="moyu_finance_{stamp}.csv"',
            "Cache-Control": "no-store",
        },
    )


@ops_router.get("/export/vouchers.csv")
def admin_export_vouchers_csv(
    admin_user: User = Depends(require_admin_user),
    db: Session = Depends(get_db),
):
    """导出全部兑换券 CSV（带 UTF-8 BOM）。"""
    rows = db.scalars(
        select(RedeemVoucher).order_by(RedeemVoucher.created_at.desc())
    ).all()
    buf = io.StringIO()
    buf.write("\ufeff")
    writer = csv.writer(buf)
    writer.writerow(
        ["券码", "面值(元)", "最大次数", "已用次数", "状态", "备注", "创建时间(UTC)"]
    )
    for v in rows:
        writer.writerow(
            [
                v.code,
                f"{float(v.amount or 0.0):.2f}",
                int(v.max_uses or 1),
                int(v.used_count or 0),
                "启用" if v.is_active else "停用",
                v.note or "",
                v.created_at.isoformat() if v.created_at else "",
            ]
        )
    record_admin_audit(
        db,
        admin_user=admin_user,
        action="ops.export_vouchers_csv",
        target_type="voucher",
        summary=f"导出兑换券 CSV（{len(rows)} 张）",
        commit=True,
    )
    stamp = datetime.now(timezone.utc).strftime("%Y%m%d_%H%M%S")
    return Response(
        content=buf.getvalue().encode("utf-8"),
        media_type="text/csv; charset=utf-8",
        headers={
            "Content-Disposition": f'attachment; filename="moyu_vouchers_{stamp}.csv"',
            "Cache-Control": "no-store",
        },
    )
