import asyncio
import csv
from datetime import datetime, timezone
import io
import json
from pathlib import Path
import secrets
import string
from typing import Any, Dict, List, Optional
import uuid
from fastapi import APIRouter, Depends, File, HTTPException, Query, UploadFile
from fastapi.responses import Response
from pydantic import BaseModel, Field
from sqlalchemy import delete, func, or_, select
from sqlalchemy.orm import Session
from ..core.config import (
    get_global_llm_models_list,
    get_settings,
    normalize_global_llm_models,
)
from ..core.database import get_db
from ..core.security import hash_password, require_admin_user
from ..engine.card_parser import (
    extract_png_chara_json,
    normalize_character_card_dict,
)
from ..engine.model_context import infer_model_context_tokens
from ..models.entities import (
    AdminAuditLog,
    Character,
    ChatRequestReceipt, ArchivedMemoryBlock,
    ChatMessageEntity,
    ChatSession,
    OfficialModel,
    RedeemVoucher,
    SiteSetting,
    SystemErrorLog,
    User,
    UserWorldbookDownload,
    VoucherRedemption,
    WalletTransaction,
    WorldbookPackage,
)
from ..services.admin_ops import (
    build_trends_analytics,
    create_sqlite_backup_gzip_bytes,
    get_broadcast_config,
    get_user_today_spend,
    probe_official_model_health,
    record_admin_audit,
    save_broadcast_config,
    serialize_audit_log,
    serialize_error_log,
)
from ..services.storage_manager import (
    cleanup_unreferenced_managed_files,
    extract_character_upload_urls,
    extract_worldbook_upload_urls,
    inspect_storage_summary,
    run_storage_cleanup,
    save_deduplicated_upload,
)
from ..services.upstream_models import query_upstream_models
from ..services.tts_service import (
    list_voice_presets,
    mask_tts_config_for_client,
    normalize_tts_provider_config,
    synthesize_character_speech,
)
from .tts_routes import OFFICIAL_TTS_SETTING_KEY, get_official_tts_config
from ..services.wallet_holds import apply_wallet_delta
from .wallet_routes import positive_amount, serialize_wallet_tx

router = APIRouter(prefix="/api/admin", tags=["admin"])


# ───────────────────────── Pydantic 请求模型 ─────────────────────────


class AdminCreateUserRequest(BaseModel):
    nickname: str = Field(min_length=1, max_length=80)
    email: str = Field(min_length=3, max_length=160)
    password: str = Field(min_length=6, max_length=128)
    isAdmin: bool = False


class AdminUpdateUserRequest(BaseModel):
    nickname: Optional[str] = None
    userPersona: Optional[str] = None
    isActive: Optional[bool] = None
    isAdmin: Optional[bool] = None
    dailySpendLimit: Optional[float] = Field(default=None, ge=0, allow_inf_nan=False)
    discountRate: Optional[float] = Field(default=None, ge=0.05, le=1.0, allow_inf_nan=False)


class AdminResetPasswordRequest(BaseModel):
    newPassword: str = Field(min_length=6, max_length=128)


class AdminWorldbookEntry(BaseModel):
    id: Optional[str] = None
    title: str = Field(min_length=1, max_length=120)
    keywords: str = "常驻设定"
    content: str = Field(min_length=1)
    isConstant: bool = False


class AdminBundledCharacter(BaseModel):
    name: str
    title: str = "世界书配套角色"
    openingMessage: str = ""
    systemPersona: str = ""
    accentHex: str = "#FB7299"
    portraitUrl: str = ""


class AdminUpsertWorldbookRequest(BaseModel):
    title: str = Field(min_length=1, max_length=160)
    author: str = "墨屿馆长"
    summary: str = ""
    coverUrl: str = ""
    accentHex: str = "#FB7299"
    tags: List[str] = Field(default_factory=lambda: ["官方精选", "免费获取"])
    entries: List[AdminWorldbookEntry]
    bundledCharacter: Optional[AdminBundledCharacter] = None
    isPublished: bool = True
    targetGender: str = "male"  # "male" | "female" | "all"


class AdminTogglePublishRequest(BaseModel):
    isPublished: bool


class AdminSystemLlmRequest(BaseModel):
    llmBaseUrl: str
    llmApiKey: str = ""
    llmModel: str
    llmModels: Optional[List[str]] = None
    clearApiKey: bool = False


class AdminQueryUpstreamModelsRequest(BaseModel):
    baseUrl: str = ""
    apiKey: str = ""
    modelId: str = ""


# ───────────────────────── 1. 概览统计看板 ─────────────────────────


@router.get("/stats")
def get_admin_dashboard_stats(
    _: User = Depends(require_admin_user),
    db: Session = Depends(get_db),
):
    total_users = db.scalar(select(func.count(User.id))) or 0
    active_users = (
        db.scalar(select(func.count(User.id)).where(User.is_active.is_(True))) or 0
    )
    admin_users = (
        db.scalar(select(func.count(User.id)).where(User.is_admin.is_(True))) or 0
    )

    total_wb = db.scalar(select(func.count(WorldbookPackage.id))) or 0
    published_wb = (
        db.scalar(
            select(func.count(WorldbookPackage.id)).where(
                WorldbookPackage.is_published.is_(True)
            )
        )
        or 0
    )
    total_downloads = (
        db.scalar(select(func.sum(WorldbookPackage.downloads_count))) or 0
    )

    total_chars = db.scalar(select(func.count(Character.id))) or 0
    total_chats = db.scalar(select(func.count(ChatSession.id))) or 0
    total_msgs = db.scalar(select(func.count(ChatMessageEntity.id))) or 0

    settings = get_settings()
    return {
        "users": {
            "total": total_users,
            "active": active_users,
            "disabled": total_users - active_users,
            "admins": admin_users,
        },
        "worldbooks": {
            "total": total_wb,
            "published": published_wb,
            "unpublished": total_wb - published_wb,
            "totalDownloads": int(total_downloads),
        },
        "tavern": {
            "characters": total_chars,
            "chats": total_chats,
            "messages": total_msgs,
        },
        "llm": {
            "baseUrl": settings.llm_base_url,
            "model": settings.llm_model,
            "configured": bool(settings.llm_api_key.strip()),
        },
    }


# ───────────────────────── 2. 世界书上下架与全量管理 ─────────────────────────


def _serialize_admin_wb(wb: WorldbookPackage) -> Dict[str, Any]:
    try:
        tags = json.loads(wb.tags_json)
    except Exception:
        tags = []
    try:
        entries = json.loads(wb.entries_json)
    except Exception:
        entries = []
    bundled = None
    if wb.bundled_character_json:
        try:
            bundled = json.loads(wb.bundled_character_json)
        except Exception:
            bundled = None

    return {
        "id": wb.id,
        "title": wb.title,
        "author": wb.author_name,
        "summary": wb.summary,
        "coverUrl": wb.cover_url,
        "accentHex": wb.accent_hex,
        "tags": tags,
        "entries": entries,
        "entriesCount": len(entries),
        "bundledCharacter": bundled,
        "downloadsCount": wb.downloads_count,
        "isOfficial": wb.is_official,
        "isPublished": wb.is_published,
        "targetGender": (wb.target_gender or "male"),
        "createdAt": wb.created_at.isoformat(),
    }


def _normalize_target_gender(raw: str) -> str:
    clean = (raw or "").strip().lower()
    return clean if clean in ("male", "female", "all") else "male"


def _build_bundled_char_json(
    req: AdminUpsertWorldbookRequest,
) -> str:
    if not req.bundledCharacter or not req.bundledCharacter.name.strip():
        return ""
    bc = req.bundledCharacter
    cname = bc.name.strip()
    copen = bc.openingMessage.strip() or (
        f"*书页翻动间，{cname}向你伸出手。*\n\n「欢迎步入《{req.title.strip()}》的世界，{{{{user}}}}。」"
    )
    return json.dumps(
        {
            "name": cname,
            "title": bc.title.strip() or f"{req.title.strip()} · 配套角色",
            "tagline": copen.replace("\n", " ")[:80],
            "tags": ["世界书配套", "官方放送"],
            "system_persona": bc.systemPersona.strip(),
            "opening_message": copen,
            "accent_hex": bc.accentHex or req.accentHex,
            "portrait_url": bc.portraitUrl.strip() or req.coverUrl.strip(),
        },
        ensure_ascii=False,
    )


def _normalize_entries(entries: List[AdminWorldbookEntry]) -> List[Dict[str, Any]]:
    return [
        {
            "id": e.id or f"entry_{idx + 1}",
            "title": e.title.strip(),
            "keywords": e.keywords.strip() or "常驻设定",
            "content": e.content.strip(),
            "isConstant": e.isConstant or not e.keywords.strip(),
        }
        for idx, e in enumerate(entries)
    ]


@router.get("/worldbooks")
def admin_list_worldbooks(
    q: str = Query(default=""),
    publish_status: str = Query(default="all"),  # all | published | unpublished
    target_gender: str = Query(default="all"),  # all | male | female
    _: User = Depends(require_admin_user),
    db: Session = Depends(get_db),
):
    stmt = (
        select(WorldbookPackage)
        .where(WorldbookPackage.is_private.is_(False))
        .order_by(WorldbookPackage.created_at.desc())
    )
    if publish_status == "published":
        stmt = stmt.where(WorldbookPackage.is_published.is_(True))
    elif publish_status == "unpublished":
        stmt = stmt.where(WorldbookPackage.is_published.is_(False))

    if target_gender == "male":
        stmt = stmt.where(WorldbookPackage.target_gender == "male")
    elif target_gender == "female":
        stmt = stmt.where(WorldbookPackage.target_gender == "female")

    keyword = q.strip()
    if keyword:
        like = f"%{keyword}%"
        stmt = stmt.where(
            or_(
                WorldbookPackage.title.ilike(like),
                WorldbookPackage.summary.ilike(like),
                WorldbookPackage.author_name.ilike(like),
            )
        )

    rows = db.scalars(stmt).all()
    return {"worldbooks": [_serialize_admin_wb(wb) for wb in rows]}


@router.post("/worldbooks")
def admin_create_worldbook(
    req: AdminUpsertWorldbookRequest,
    admin_user: User = Depends(require_admin_user),
    db: Session = Depends(get_db),
):
    if not req.entries:
        raise HTTPException(status_code=400, detail="世界书至少需要包含 1 条设定词条")

    wb = WorldbookPackage(
        creator_id=admin_user.id,
        title=req.title.strip(),
        author_name=req.author.strip() or admin_user.nickname,
        summary=req.summary.strip(),
        cover_url=req.coverUrl.strip(),
        accent_hex=req.accentHex.strip() or "#FB7299",
        tags_json=json.dumps(req.tags, ensure_ascii=False),
        entries_json=json.dumps(_normalize_entries(req.entries), ensure_ascii=False),
        bundled_character_json=_build_bundled_char_json(req),
        downloads_count=0,
        is_official=True,
        is_published=req.isPublished,
        target_gender=_normalize_target_gender(req.targetGender),
    )
    db.add(wb)
    db.commit()
    db.refresh(wb)
    return {"worldbook": _serialize_admin_wb(wb)}


@router.put("/worldbooks/{book_id}")
def admin_update_worldbook(
    book_id: str,
    req: AdminUpsertWorldbookRequest,
    _: User = Depends(require_admin_user),
    db: Session = Depends(get_db),
):
    wb = db.get(WorldbookPackage, book_id)
    if not wb:
        raise HTTPException(status_code=404, detail="世界书不存在")
    if not req.entries:
        raise HTTPException(status_code=400, detail="世界书至少需要包含 1 条设定词条")

    wb.title = req.title.strip()
    wb.author_name = req.author.strip() or wb.author_name
    wb.summary = req.summary.strip()
    wb.cover_url = req.coverUrl.strip()
    wb.accent_hex = req.accentHex.strip() or wb.accent_hex
    wb.tags_json = json.dumps(req.tags, ensure_ascii=False)
    wb.entries_json = json.dumps(_normalize_entries(req.entries), ensure_ascii=False)
    wb.bundled_character_json = _build_bundled_char_json(req)
    wb.is_published = req.isPublished
    wb.target_gender = _normalize_target_gender(req.targetGender)

    db.commit()
    db.refresh(wb)
    return {"worldbook": _serialize_admin_wb(wb)}


@router.patch("/worldbooks/{book_id}/publish")
def admin_toggle_worldbook_publish(
    book_id: str,
    req: AdminTogglePublishRequest,
    _: User = Depends(require_admin_user),
    db: Session = Depends(get_db),
):
    wb = db.get(WorldbookPackage, book_id)
    if not wb:
        raise HTTPException(status_code=404, detail="世界书不存在")
    wb.is_published = req.isPublished
    db.commit()
    db.refresh(wb)
    return {"worldbook": _serialize_admin_wb(wb)}


@router.delete("/worldbooks/{book_id}")
def admin_delete_worldbook(
    book_id: str,
    _: User = Depends(require_admin_user),
    db: Session = Depends(get_db),
):
    wb = db.get(WorldbookPackage, book_id)
    if not wb:
        raise HTTPException(status_code=404, detail="世界书不存在")

    old_urls = extract_worldbook_upload_urls(wb)
    db.execute(
        delete(UserWorldbookDownload).where(
            UserWorldbookDownload.worldbook_id == book_id
        )
    )
    db.delete(wb)
    db.commit()
    if old_urls:
        cleanup_unreferenced_managed_files(db, old_urls, Path(get_settings().upload_dir))
    return {"ok": True}


def _extract_admin_import_entries(raw_obj: Any) -> List[Dict[str, Any]]:
    """从纯 SillyTavern 世界书或角色卡内嵌 character_book 中提取标准化词条列表。"""
    raw_entries: List[Any] = []
    if isinstance(raw_obj, dict):
        book_node: Any = raw_obj
        if isinstance(raw_obj.get("data"), dict) and isinstance(
            raw_obj["data"].get("character_book"), dict
        ):
            book_node = raw_obj["data"]["character_book"]
        elif isinstance(raw_obj.get("character_book"), dict):
            book_node = raw_obj["character_book"]

        entries_field = book_node.get("entries") if isinstance(book_node, dict) else None
        if isinstance(entries_field, dict):
            raw_entries = list(entries_field.values())
        elif isinstance(entries_field, list):
            raw_entries = entries_field
    elif isinstance(raw_obj, list):
        raw_entries = raw_obj

    normalized: List[Dict[str, Any]] = []
    for idx, item in enumerate(raw_entries):
        if not isinstance(item, dict):
            continue
        if item.get("enabled") is False or bool(item.get("disable", False)):
            continue
        content = str(item.get("content") or item.get("entry") or "").strip()
        if not content:
            continue

        raw_keys = (
            item.get("keys")
            if "keys" in item
            else item.get("key", item.get("keywords", ""))
        )
        if isinstance(raw_keys, list):
            keys_str = ", ".join(str(k).strip() for k in raw_keys if str(k).strip())
        else:
            keys_str = str(raw_keys or "").strip()

        is_const = bool(item.get("constant") or item.get("isConstant")) or not keys_str
        title = str(
            item.get("comment")
            or item.get("title")
            or item.get("name")
            or (keys_str.split(",")[0].strip() if keys_str else f"词条 {idx + 1}")
        ).strip()

        normalized.append(
            {
                "id": str(item.get("uid") or item.get("id") or f"imp_{idx + 1}"),
                "title": title or f"词条 {idx + 1}",
                "keywords": keys_str or "常驻设定",
                "content": content,
                "isConstant": is_const,
            }
        )
    return normalized


def _looks_like_character_card(raw_obj: Any, is_png: bool) -> bool:
    """判断解析出的对象是否为 SillyTavern / Character Card V1/V2/V3 角色卡。"""
    if not isinstance(raw_obj, dict):
        return False
    if is_png:
        return True
    node = raw_obj.get("data") if isinstance(raw_obj.get("data"), dict) else raw_obj
    name = str(node.get("name") or "").strip()
    if not name:
        return False
    spec = str(raw_obj.get("spec") or "").lower()
    if "chara_card" in spec:
        return True
    has_char_fields = any(
        str(node.get(k) or "").strip()
        for k in ("first_mes", "firstMessage", "personality", "scenario", "mes_example")
    )
    if has_char_fields:
        return True
    # 若同时带有 character_book 与 description，也视为角色卡
    if isinstance(node.get("character_book"), dict) and str(node.get("description") or "").strip():
        return True
    return False


@router.post("/worldbooks/parse-import")
async def admin_parse_worldbook_or_card_import(
    file: UploadFile = File(...),
    _: User = Depends(require_admin_user),
):
    """管理后台统一解析上传的 PNG 角色卡、JSON 角色卡（V1/V2/V3）或纯 SillyTavern 世界书 JSON。"""
    raw_bytes = await file.read()
    if not raw_bytes:
        raise HTTPException(status_code=400, detail="上传文件为空")

    filename = file.filename or ""
    lower_name = filename.lower()
    is_png = lower_name.endswith(".png") or raw_bytes[:8] == b"\x89PNG\r\n\x1a\n"
    is_other_img = lower_name.endswith((".jpg", ".jpeg", ".webp")) or raw_bytes[:3] == b"\xff\xd8\xff"

    saved_cover_url = ""
    raw_obj: Any = None

    if is_png:
        raw_obj = extract_png_chara_json(raw_bytes)
        if not raw_obj:
            raise HTTPException(
                status_code=400,
                detail="该 PNG 图片中未检测到 Character Card V2/V3 角色卡数据（若经微信/QQ转发未勾选原图，会导致元数据丢失）",
            )
        # 将 PNG 原图按内容指纹去重保存到 uploads 目录，自动作为世界书封面与配套角色立绘
        settings = get_settings()
        upload_dir = Path(settings.upload_dir)
        saved_cover_url, _ = save_deduplicated_upload(
            upload_dir,
            prefix="admin_card",
            suffix=".png",
            data=raw_bytes,
            url_prefix="/uploads",
        )
    elif is_other_img:
        raise HTTPException(
            status_code=400,
            detail="检测到 JPG/WebP 图片而非原始 PNG 角色卡。微信/QQ保存时若未勾选「原图」会被转为 JPG 并清除角色卡数据，请上传原始 .png 文件",
        )
    else:
        try:
            raw_obj = json.loads(raw_bytes.decode("utf-8-sig"))
        except Exception as exc:
            raise HTTPException(
                status_code=400,
                detail=f"无法识别的文件格式，请上传 .png 角色卡原图或有效 .json 文件（{exc}）",
            ) from exc

    entries = _extract_admin_import_entries(raw_obj)
    bundled_character: Optional[Dict[str, Any]] = None
    inferred_tags: List[str] = []
    char_summary = ""

    if _looks_like_character_card(raw_obj, is_png=is_png):
        # 兼容部分第三方 JSON 使用 firstMessage 替代 first_mes
        card_payload = raw_obj
        if isinstance(raw_obj, dict):
            node = raw_obj.get("data") if isinstance(raw_obj.get("data"), dict) else raw_obj
            if not node.get("first_mes") and node.get("firstMessage"):
                card_payload = json.loads(json.dumps(raw_obj, ensure_ascii=False))
                target_node = (
                    card_payload["data"]
                    if isinstance(card_payload.get("data"), dict)
                    else card_payload
                )
                target_node["first_mes"] = target_node.get("firstMessage", "")

        try:
            norm = normalize_character_card_dict(card_payload)
        except ValueError as exc:
            raise HTTPException(status_code=400, detail=str(exc)) from exc

        # 若前面未从 character_book 提取到词条，兜底使用 card_parser 的内嵌词条
        if not entries and norm.get("embedded_entries"):
            entries = norm["embedded_entries"]

        node = raw_obj.get("data") if isinstance(raw_obj.get("data"), dict) else raw_obj
        char_summary = str(
            node.get("creator_notes")
            or node.get("description")
            or node.get("scenario")
            or norm.get("tagline")
            or ""
        ).strip()
        inferred_tags = [t for t in (norm.get("tags") or []) if t and t != "导入角色"][:5]

        bundled_character = {
            "name": norm["name"],
            "title": norm["title"] if norm["title"] != "导入酒馆角色" else f"{norm['name']} 配套角色",
            "openingMessage": norm["opening_message"],
            "systemPersona": norm["system_persona"],
            "portraitUrl": saved_cover_url,
            "tags": norm["tags"],
        }

    if not entries and not bundled_character:
        raise HTTPException(
            status_code=400,
            detail="未在文件中识别到有效的世界书词条或角色卡数据",
        )

    auto_generated_entry = False
    if not entries and bundled_character:
        # 角色卡未附带 character_book 时，自动提炼 1 条核心常驻词条以便直接上架
        entries = [
            {
                "id": "imp_char_core",
                "title": f"{bundled_character['name']} 核心世界观设定",
                "keywords": "常驻设定",
                "content": (
                    bundled_character["systemPersona"]
                    or bundled_character["openingMessage"]
                    or f"{bundled_character['name']} 角色核心设定。"
                ),
                "isConstant": True,
            }
        ]
        auto_generated_entry = True

    clean_stem = Path(filename).stem.strip() if filename else ""
    book_name = ""
    book_desc = ""
    if isinstance(raw_obj, dict):
        cb = (
            raw_obj.get("data", {}).get("character_book")
            if isinstance(raw_obj.get("data"), dict)
            else raw_obj.get("character_book")
        )
        if isinstance(cb, dict):
            book_name = str(cb.get("name") or "").strip()
            book_desc = str(cb.get("description") or "").strip()

    if book_name:
        inferred_title = book_name
    elif bundled_character:
        inferred_title = f"{bundled_character['name']} 角色世界书"
    elif isinstance(raw_obj, dict):
        inferred_title = str(
            raw_obj.get("name") or raw_obj.get("title") or clean_stem or ""
        ).strip()
    else:
        inferred_title = clean_stem

    inferred_summary = (
        book_desc
        or (
            str(raw_obj.get("description") or raw_obj.get("summary") or "").strip()
            if isinstance(raw_obj, dict) and not bundled_character
            else ""
        )
        or char_summary
    )[:240]

    if is_png:
        source_type = "png_character_card"
    elif bundled_character:
        source_type = "json_character_card"
    else:
        source_type = "json_worldbook"

    return {
        "sourceType": source_type,
        "title": inferred_title,
        "summary": inferred_summary,
        "coverUrl": saved_cover_url,
        "tags": inferred_tags,
        "entries": entries,
        "entriesCount": len(entries),
        "autoGeneratedEntry": auto_generated_entry,
        "bundledCharacter": bundled_character,
    }


# ───────────────────────── 3. 注册用户全生命周期管理 ─────────────────────────


def _serialize_admin_user(
    u: User,
    wb_counts: Dict[str, int],
    char_counts: Dict[str, int],
) -> Dict[str, Any]:
    return {
        "id": u.id,
        "nickname": u.nickname,
        "email": u.email,
        "userPersona": u.user_persona,
        "avatarUrl": u.avatar_url,
        "statusText": u.status_text,
        "isAdmin": u.is_admin,
        "isActive": u.is_active,
        "twoFactorEnabled": bool(u.totp_enabled),
        "walletBalance": round(float(u.wallet_balance or 0.0), 6),
        "llmChannelMode": u.llm_channel_mode or "custom",
        "hasCustomLlm": bool(u.custom_llm_api_key),
        "downloadedBooksCount": wb_counts.get(u.id, 0),
        "customCharactersCount": char_counts.get(u.id, 0),
        "tokenVersion": int(getattr(u, "token_version", 0) or 0),
        "lastLoginAt": u.last_login_at.isoformat() if getattr(u, "last_login_at", None) else "",
        "lastClientPlatform": getattr(u, "last_client_platform", "") or "",
        "dailySpendLimit": round(float(getattr(u, "daily_spend_limit", 0.0) or 0.0), 4),
        "discountRate": round(float(getattr(u, "discount_rate", 1.0) or 1.0), 4),
        "createdAt": u.created_at.isoformat(),
    }


@router.get("/users")
def admin_list_users(
    q: str = Query(default=""),
    role_filter: str = Query(default="all"),  # all | admin | blocked
    _: User = Depends(require_admin_user),
    db: Session = Depends(get_db),
):
    stmt = select(User).order_by(User.created_at.desc())
    if role_filter == "admin":
        stmt = stmt.where(User.is_admin.is_(True))
    elif role_filter == "blocked":
        stmt = stmt.where(User.is_active.is_(False))

    keyword = q.strip()
    if keyword:
        like = f"%{keyword}%"
        stmt = stmt.where(
            or_(User.nickname.ilike(like), User.email.ilike(like))
        )

    users = db.scalars(stmt).all()

    wb_rows = db.execute(
        select(
            UserWorldbookDownload.user_id,
            func.count(UserWorldbookDownload.id),
        ).group_by(UserWorldbookDownload.user_id)
    ).all()
    wb_counts = {str(uid): int(cnt) for uid, cnt in wb_rows}

    char_rows = db.execute(
        select(Character.owner_id, func.count(Character.id))
        .where(Character.owner_id.is_not(None))
        .group_by(Character.owner_id)
    ).all()
    char_counts = {str(uid): int(cnt) for uid, cnt in char_rows}

    return {
        "users": [_serialize_admin_user(u, wb_counts, char_counts) for u in users]
    }


@router.post("/users")
def admin_create_user(
    req: AdminCreateUserRequest,
    admin_user: User = Depends(require_admin_user),
    db: Session = Depends(get_db),
):
    clean_email = req.email.strip().lower()
    if "@" not in clean_email:
        raise HTTPException(status_code=400, detail="请输入有效的邮箱地址")

    exists = db.scalar(select(User.id).where(User.email == clean_email))
    if exists:
        raise HTTPException(status_code=409, detail="该邮箱已存在")

    u = User(
        email=clean_email,
        password_hash=hash_password(req.password),
        nickname=req.nickname.strip(),
        user_persona=f"以「{req.nickname.strip()}」之名游历各处酒馆的旅人。",
        is_admin=req.isAdmin,
        is_active=True,
    )
    db.add(u)
    db.flush()
    record_admin_audit(
        db,
        admin_user=admin_user,
        action="user.create",
        target_type="user",
        target_id=u.id,
        summary=f"手动创建账号 {u.nickname} ({u.email})",
        detail={"isAdmin": u.is_admin},
    )
    db.commit()
    db.refresh(u)
    return {"user": _serialize_admin_user(u, {}, {})}


@router.patch("/users/{user_id}")
def admin_update_user(
    user_id: str,
    req: AdminUpdateUserRequest,
    admin_user: User = Depends(require_admin_user),
    db: Session = Depends(get_db),
):
    target = db.get(User, user_id)
    if not target:
        raise HTTPException(status_code=404, detail="该用户不存在")

    if target.id == admin_user.id:
        if req.isActive is False:
            raise HTTPException(status_code=400, detail="不能停用自己当前登录的管理员账号")
        if req.isAdmin is False:
            raise HTTPException(status_code=400, detail="不能取消自己当前的管理员权限")

    changes: Dict[str, Any] = {}
    if req.nickname is not None and req.nickname.strip():
        target.nickname = req.nickname.strip()
        changes["nickname"] = target.nickname
    if req.userPersona is not None:
        target.user_persona = req.userPersona.strip()
        changes["userPersona"] = "updated"
    if req.isActive is not None:
        was_active = target.is_active
        target.is_active = req.isActive
        changes["isActive"] = req.isActive
        if was_active and not req.isActive:
            target.token_version = int(getattr(target, "token_version", 0) or 0) + 1
            changes["tokenRevoked"] = True
    if req.isAdmin is not None:
        target.is_admin = req.isAdmin
        changes["isAdmin"] = req.isAdmin
    if req.dailySpendLimit is not None:
        target.daily_spend_limit = round(float(req.dailySpendLimit), 4)
        changes["dailySpendLimit"] = target.daily_spend_limit
    if req.discountRate is not None:
        target.discount_rate = round(float(req.discountRate), 4)
        changes["discountRate"] = target.discount_rate

    record_admin_audit(
        db,
        admin_user=admin_user,
        action="user.update",
        target_type="user",
        target_id=target.id,
        summary=f"更新用户 {target.nickname} ({target.email})",
        detail=changes,
    )
    db.commit()
    db.refresh(target)
    return {"user": _serialize_admin_user(target, {}, {})}


@router.get("/users/{user_id}/detail")
def admin_get_user_detail(
    user_id: str,
    _: User = Depends(require_admin_user),
    db: Session = Depends(get_db),
):
    """旅人 360° 详情抽屉：画像、角色/会话/消息量、今日消费、近期资金流水与官方模型调用明细。"""
    target = db.get(User, user_id)
    if not target:
        raise HTTPException(status_code=404, detail="该用户不存在")

    wb_cnt = int(
        db.scalar(
            select(func.count(UserWorldbookDownload.id)).where(
                UserWorldbookDownload.user_id == user_id
            )
        )
        or 0
    )
    char_cnt = int(
        db.scalar(
            select(func.count(Character.id)).where(Character.owner_id == user_id)
        )
        or 0
    )
    chat_ids = db.scalars(
        select(ChatSession.id).where(ChatSession.user_id == user_id)
    ).all()
    msg_cnt = 0
    if chat_ids:
        msg_cnt = int(
            db.scalar(
                select(func.count(ChatMessageEntity.id)).where(
                    ChatMessageEntity.chat_id.in_(chat_ids)
                )
            )
            or 0
        )

    total_recharge = float(
        db.scalar(
            select(func.sum(WalletTransaction.amount)).where(
                WalletTransaction.user_id == user_id,
                WalletTransaction.tx_type == "recharge",
            )
        )
        or 0.0
    )
    total_usage = abs(
        float(
            db.scalar(
                select(func.sum(WalletTransaction.amount)).where(
                    WalletTransaction.user_id == user_id,
                    WalletTransaction.tx_type == "usage",
                )
            )
            or 0.0
        )
    )
    today_spend = get_user_today_spend(db, user_id)

    recent_txs = db.scalars(
        select(WalletTransaction)
        .where(WalletTransaction.user_id == user_id)
        .order_by(WalletTransaction.created_at.desc())
        .limit(30)
    ).all()
    recent_errors = db.scalars(
        select(SystemErrorLog)
        .where(SystemErrorLog.user_id == user_id)
        .order_by(SystemErrorLog.created_at.desc())
        .limit(15)
    ).all()

    uinfo = {"nickname": target.nickname, "email": target.email}
    return {
        "user": _serialize_admin_user(
            target, {user_id: wb_cnt}, {user_id: char_cnt}
        ),
        "metrics": {
            "sessionsCount": len(chat_ids),
            "messagesCount": msg_cnt,
            "totalRecharge": round(total_recharge, 4),
            "totalUsage": round(total_usage, 4),
            "todaySpend": round(today_spend, 4),
        },
        "recentTransactions": [serialize_wallet_tx(t, uinfo) for t in recent_txs],
        "recentErrors": [serialize_error_log(e) for e in recent_errors],
    }


@router.post("/users/{user_id}/kick")
def admin_kick_user_sessions(
    user_id: str,
    admin_user: User = Depends(require_admin_user),
    db: Session = Depends(get_db),
):
    """强制全端踢下线：递增 token_version 立即吊销该用户在所有设备上的登录凭证。"""
    target = db.get(User, user_id)
    if not target:
        raise HTTPException(status_code=404, detail="该用户不存在")
    if target.id == admin_user.id:
        raise HTTPException(status_code=400, detail="不能强制踢出当前正在登录的管理员自己")
    target.token_version = int(getattr(target, "token_version", 0) or 0) + 1
    record_admin_audit(
        db,
        admin_user=admin_user,
        action="user.kick",
        target_type="user",
        target_id=target.id,
        summary=f"强制踢下线 {target.nickname} ({target.email})",
        detail={"tokenVersion": target.token_version},
    )
    db.commit()
    return {"ok": True, "tokenVersion": target.token_version}


@router.post("/users/{user_id}/reset-password")
def admin_reset_user_password(
    user_id: str,
    req: AdminResetPasswordRequest,
    admin_user: User = Depends(require_admin_user),
    db: Session = Depends(get_db),
):
    target = db.get(User, user_id)
    if not target:
        raise HTTPException(status_code=404, detail="该用户不存在")
    target.password_hash = hash_password(req.newPassword)
    target.token_version = int(getattr(target, "token_version", 0) or 0) + 1
    record_admin_audit(
        db,
        admin_user=admin_user,
        action="user.reset_password",
        target_type="user",
        target_id=target.id,
        summary=f"重置密码并吊销旧会话 {target.nickname} ({target.email})",
    )
    db.commit()
    return {"ok": True}


@router.post("/users/{user_id}/reset-2fa")
def admin_reset_user_2fa(
    user_id: str,
    admin_user: User = Depends(require_admin_user),
    db: Session = Depends(get_db),
):
    """管理员紧急为用户解绑关闭 2FA（用于用户丢失验证器手机且遗失备用码时）。"""
    target = db.get(User, user_id)
    if not target:
        raise HTTPException(status_code=404, detail="该用户不存在")
    target.totp_enabled = False
    target.totp_secret = ""
    target.totp_backup_codes_json = "[]"
    record_admin_audit(
        db,
        admin_user=admin_user,
        action="user.reset_2fa",
        target_type="user",
        target_id=target.id,
        summary=f"紧急解绑 2FA：{target.nickname} ({target.email})",
    )
    db.commit()
    return {"ok": True}


@router.delete("/users/{user_id}")
def admin_delete_user(
    user_id: str,
    admin_user: User = Depends(require_admin_user),
    db: Session = Depends(get_db),
):
    if user_id == admin_user.id:
        raise HTTPException(status_code=400, detail="不能删除当前正在登录的管理员自身账号")

    target = db.get(User, user_id)
    if not target:
        raise HTTPException(status_code=404, detail="该用户不存在")

    chat_ids = db.scalars(
        select(ChatSession.id).where(ChatSession.user_id == user_id)
    ).all()
    if chat_ids:
        db.execute(
            delete(ChatMessageEntity).where(
                ChatMessageEntity.chat_id.in_(chat_ids)
            )
        )
        db.execute(delete(ChatRequestReceipt).where(ChatRequestReceipt.chat_id.in_(chat_ids)))
        db.execute(delete(ArchivedMemoryBlock).where(ArchivedMemoryBlock.chat_id.in_(chat_ids)))
        db.execute(delete(ChatSession).where(ChatSession.user_id == user_id))

    owned_chars = db.scalars(
        select(Character).where(
            Character.owner_id == user_id,
            Character.is_official.is_(False),
        )
    ).all()
    stale_urls: set[str] = set()
    for c in owned_chars:
        stale_urls.update(extract_character_upload_urls(c))

    db.execute(
        delete(UserWorldbookDownload).where(
            UserWorldbookDownload.user_id == user_id
        )
    )
    db.execute(
        delete(Character).where(
            Character.owner_id == user_id,
            Character.is_official.is_(False),
        )
    )
    db.delete(target)
    db.commit()
    if stale_urls:
        cleanup_unreferenced_managed_files(db, stale_urls, Path(get_settings().upload_dir))
    return {"ok": True}


# ───────────────────────── 4. 图片上传与全局模型配置 ─────────────────────────


@router.post("/upload-image")
async def admin_upload_cover_image(
    file: UploadFile = File(...),
    _: User = Depends(require_admin_user),
):
    data = await file.read()
    if not data:
        raise HTTPException(status_code=400, detail="上传文件为空")

    suffix = Path(file.filename or "cover.jpg").suffix.lower()
    if suffix not in (".jpg", ".jpeg", ".png", ".webp"):
        suffix = ".jpg"

    settings = get_settings()
    upload_dir = Path(settings.upload_dir)
    url, _ = save_deduplicated_upload(
        upload_dir,
        prefix="wb",
        suffix=suffix,
        data=data,
        url_prefix="/uploads",
    )
    return {"url": url}


@router.get("/system-llm")
def admin_get_system_llm(_: User = Depends(require_admin_user)):
    s = get_settings()
    masked = ""
    if s.llm_api_key:
        k = s.llm_api_key.strip()
        masked = f"{k[:6]}...{k[-4:]}" if len(k) > 10 else "已配置"
    return {
        "llmBaseUrl": s.llm_base_url,
        "llmModel": s.llm_model,
        "llmModels": get_global_llm_models_list(s),
        "hasApiKey": bool(s.llm_api_key.strip()),
        "maskedApiKey": masked,
    }


@router.post("/system-llm/query")
async def admin_query_system_llm_models(
    req: AdminQueryUpstreamModelsRequest,
    _: User = Depends(require_admin_user),
):
    s = get_settings()
    raw_url = req.baseUrl.strip() or (s.llm_base_url or "").strip()
    api_key = req.apiKey.strip() or (s.llm_api_key or "").strip()
    return await query_upstream_models(raw_url, api_key)


@router.put("/system-llm")
def admin_update_system_llm(
    req: AdminSystemLlmRequest,
    _: User = Depends(require_admin_user),
):
    s = get_settings()
    s.llm_base_url = req.llmBaseUrl.strip() or s.llm_base_url
    s.llm_model = req.llmModel.strip() or s.llm_model
    if req.llmModels is not None:
        normalized_models = normalize_global_llm_models(req.llmModels, s.llm_model)
        s.llm_models = ",".join(normalized_models)
    else:
        normalized_models = get_global_llm_models_list(s)
        s.llm_models = ",".join(normalized_models)
    if req.clearApiKey:
        s.llm_api_key = ""
    elif req.llmApiKey.strip():
        s.llm_api_key = req.llmApiKey.strip()

    # 同步持久化写回 tavern_server/.env 文件，确保服务重启后依然生效
    env_path = Path(__file__).resolve().parent.parent.parent / ".env"
    lines: List[str] = []
    if env_path.is_file():
        lines = env_path.read_text(encoding="utf-8").splitlines()

    updates = {
        "LLM_BASE_URL": s.llm_base_url,
        "LLM_API_KEY": s.llm_api_key,
        "LLM_MODEL": s.llm_model,
        "LLM_MODELS": s.llm_models,
    }
    written_keys = set()
    new_lines: List[str] = []
    for line in lines:
        stripped = line.strip()
        if "=" in stripped and not stripped.startswith("#"):
            k = stripped.split("=", 1)[0].strip()
            if k in updates:
                new_lines.append(f"{k}={updates[k]}")
                written_keys.add(k)
                continue
        new_lines.append(line)

    for k, v in updates.items():
        if k not in written_keys:
            new_lines.append(f"{k}={v}")

    try:
        env_path.write_text("\n".join(new_lines) + "\n", encoding="utf-8")
    except Exception:
        pass

    return admin_get_system_llm(_)


# ───────────────────────── 5. 钱包财务记账、充值、赠送、退款 ─────────────────────────


class AdminWalletAdjustRequest(BaseModel):
    userId: str
    action: str = Field(pattern="^(recharge|gift|refund)$")
    amount: float = Field(gt=0)
    description: str = ""


class AdminCreateVoucherRequest(BaseModel):
    amount: float = Field(gt=0)
    count: int = Field(default=1, ge=1, le=50)
    maxUses: int = Field(default=1, ge=1, le=10000)
    customCode: str = ""
    note: str = ""


class AdminToggleVoucherRequest(BaseModel):
    isActive: bool


class AdminUpsertOfficialModelRequest(BaseModel):
    displayName: str = Field(min_length=1, max_length=120)
    modelName: str = Field(min_length=1, max_length=160)
    baseUrl: str = Field(default="", max_length=256)
    apiKey: str = ""
    contextLimitTokens: int = 0
    inputPricePerM: float = Field(default=10.0, ge=0, allow_inf_nan=False)
    cachedInputPricePerM: float = Field(default=2.0, ge=0, allow_inf_nan=False)
    outputPricePerM: float = Field(default=30.0, ge=0, allow_inf_nan=False)
    costInputPerM: float = Field(default=0.0, ge=0, allow_inf_nan=False)
    costOutputPerM: float = Field(default=0.0, ge=0, allow_inf_nan=False)
    fallbackBaseUrl: str = Field(default="", max_length=256)
    fallbackApiKey: str = ""
    fallbackModelName: str = Field(default="", max_length=160)
    clearFallbackApiKey: bool = False
    isEnabled: bool = True
    sortOrder: int = 100

    def validate_channel(self, existing_key: str = "") -> None:
        paid = max(self.inputPricePerM, self.cachedInputPricePerM, self.outputPricePerM) > 0
        if self.isEnabled and paid and (
            not self.baseUrl.strip().rstrip("/") or not (self.apiKey.strip() or existing_key.strip())
        ):
            raise HTTPException(status_code=400, detail="启用付费官方模型前请填写 Base URL 和 API Key")


@router.get("/wallet/overview")
def admin_wallet_overview(
    tx_type: str = Query(default="all"),
    q: str = Query(default=""),
    _: User = Depends(require_admin_user),
    db: Session = Depends(get_db),
):
    total_recharge = float(
        db.scalar(
            select(func.sum(WalletTransaction.amount)).where(
                WalletTransaction.tx_type == "recharge"
            )
        )
        or 0.0
    )
    total_refund = abs(
        float(
            db.scalar(
                select(func.sum(WalletTransaction.amount)).where(
                    WalletTransaction.tx_type == "refund"
                )
            )
            or 0.0
        )
    )
    total_gift_voucher = float(
        db.scalar(
            select(func.sum(WalletTransaction.amount)).where(
                WalletTransaction.tx_type.in_(["gift", "voucher"])
            )
        )
        or 0.0
    )
    total_usage = abs(
        float(
            db.scalar(
                select(func.sum(WalletTransaction.amount)).where(
                    WalletTransaction.tx_type == "usage"
                )
            )
            or 0.0
        )
    )
    usage_calls = int(
        db.scalar(
            select(func.count(WalletTransaction.id)).where(
                WalletTransaction.tx_type == "usage"
            )
        )
        or 0
    )
    cache_hit_calls = int(
        db.scalar(
            select(func.count(WalletTransaction.id)).where(
                WalletTransaction.tx_type == "usage",
                WalletTransaction.cache_hit.is_(True),
            )
        )
        or 0
    )
    total_cached_tokens = int(
        db.scalar(
            select(func.sum(WalletTransaction.cached_tokens)).where(
                WalletTransaction.tx_type == "usage"
            )
        )
        or 0
    )
    total_prompt_tokens = int(
        db.scalar(
            select(func.sum(WalletTransaction.prompt_tokens)).where(
                WalletTransaction.tx_type == "usage"
            )
        )
        or 0
    )

    stmt = select(WalletTransaction).order_by(WalletTransaction.created_at.desc())
    if tx_type in ("recharge", "gift", "voucher", "refund", "usage"):
        stmt = stmt.where(WalletTransaction.tx_type == tx_type)

    rows = db.scalars(stmt.limit(200)).all()
    user_ids = {t.user_id for t in rows}
    users_map: Dict[str, Dict[str, str]] = {}
    if user_ids:
        for u in db.scalars(select(User).where(User.id.in_(user_ids))).all():
            users_map[u.id] = {"nickname": u.nickname, "email": u.email}

    kw = q.strip().lower()
    tx_list = []
    for t in rows:
        uinfo = users_map.get(t.user_id, {"nickname": "", "email": ""})
        if kw:
            hay = f"{uinfo['nickname']} {uinfo['email']} {t.description} {t.model_name}".lower()
            if kw not in hay:
                continue
        tx_list.append(serialize_wallet_tx(t, uinfo))

    return {
        "summary": {
            "totalRecharge": round(total_recharge, 6),
            "totalRefund": round(total_refund, 6),
            "netRevenue": round(total_recharge - total_refund, 6),
            "totalGiftAndVoucher": round(total_gift_voucher, 6),
            "totalUsage": round(total_usage, 6),
            "usageCalls": usage_calls,
            "cacheHitCalls": cache_hit_calls,
            "cacheHitRate": round(
                (cache_hit_calls / usage_calls * 100.0) if usage_calls else 0.0, 1
            ),
            "totalPromptTokens": total_prompt_tokens,
            "totalCachedTokens": total_cached_tokens,
        },
        "transactions": tx_list,
    }


@router.post("/wallet/adjust")
def admin_adjust_user_wallet(
    req: AdminWalletAdjustRequest,
    admin_user: User = Depends(require_admin_user),
    db: Session = Depends(get_db),
):
    target = db.get(User, req.userId)
    if not target:
        raise HTTPException(status_code=404, detail="目标用户不存在")

    amt = positive_amount(req.amount)
    if req.action == "refund":
        delta = -amt
        default_desc = f"管理员退款扣回（操作人：{admin_user.nickname}）"
    elif req.action == "gift":
        delta = amt
        default_desc = f"管理员赠送余额（操作人：{admin_user.nickname}）"
    else:
        delta = amt
        default_desc = f"管理员钱包充值入账（操作人：{admin_user.nickname}）"

    if not apply_wallet_delta(db, target.id, delta):
        db.rollback()
        if delta < 0:
            raise HTTPException(status_code=400, detail=f"用户余额不足以扣回退款金额 ¥{amt:.6f}")
        raise HTTPException(status_code=404, detail="目标用户不存在")
    db.refresh(target)
    new_bal = target.wallet_balance

    tx = WalletTransaction(
        user_id=target.id,
        tx_type=req.action,
        amount=delta,
        balance_after=new_bal,
        description=req.description.strip() or default_desc,
        operator_id=admin_user.id,
    )
    db.add(tx)
    record_admin_audit(
        db,
        admin_user=admin_user,
        action=f"wallet.{req.action}",
        target_type="user",
        target_id=target.id,
        summary=f"用户调账({req.action}) {target.nickname} ¥{delta:+.2f}",
        detail={"amount": delta, "balanceAfter": new_bal, "description": tx.description},
    )
    db.commit()
    db.refresh(target)
    db.refresh(tx)
    return {
        "ok": True,
        "balance": new_bal,
        "transaction": serialize_wallet_tx(
            tx, {"nickname": target.nickname, "email": target.email}
        ),
    }


# ───────────────────────── 6. 兑换券管理 ─────────────────────────


def _gen_voucher_code() -> str:
    alphabet = string.ascii_uppercase + string.digits
    part1 = "".join(secrets.choice(alphabet) for _ in range(4))
    part2 = "".join(secrets.choice(alphabet) for _ in range(4))
    return f"MOYU-{part1}-{part2}"


def _serialize_voucher(v: RedeemVoucher) -> Dict[str, Any]:
    return {
        "id": v.id,
        "code": v.code,
        "amount": round(float(v.amount or 0.0), 6),
        "maxUses": v.max_uses,
        "usedCount": v.used_count,
        "isActive": v.is_active,
        "note": v.note,
        "createdAt": v.created_at.isoformat(),
    }


@router.get("/vouchers")
def admin_list_vouchers(
    _: User = Depends(require_admin_user),
    db: Session = Depends(get_db),
):
    rows = db.scalars(
        select(RedeemVoucher).order_by(RedeemVoucher.created_at.desc())
    ).all()
    return {"vouchers": [_serialize_voucher(v) for v in rows]}


@router.post("/vouchers")
def admin_create_vouchers(
    req: AdminCreateVoucherRequest,
    admin_user: User = Depends(require_admin_user),
    db: Session = Depends(get_db),
):
    amount = positive_amount(req.amount)
    created: List[RedeemVoucher] = []
    if req.customCode.strip() and req.count == 1:
        code = req.customCode.strip().upper()
        if db.scalar(select(RedeemVoucher.id).where(RedeemVoucher.code == code)):
            raise HTTPException(status_code=409, detail="该兑换券码已存在")
        v = RedeemVoucher(
            code=code,
            amount=amount,
            max_uses=req.maxUses,
            note=req.note.strip(),
            is_active=True,
        )
        db.add(v)
        created.append(v)
    else:
        for _ in range(req.count):
            code = _gen_voucher_code()
            while db.scalar(select(RedeemVoucher.id).where(RedeemVoucher.code == code)):
                code = _gen_voucher_code()
            v = RedeemVoucher(
                code=code,
                amount=amount,
                max_uses=req.maxUses,
                note=req.note.strip(),
                is_active=True,
            )
            db.add(v)
            created.append(v)

    record_admin_audit(
        db,
        admin_user=admin_user,
        action="voucher.create",
        target_type="voucher",
        target_id=created[0].code if created else "",
        summary=f"批量生成 {len(created)} 张面值 ¥{amount:.2f} 兑换券",
        detail={"count": len(created), "amount": amount, "maxUses": req.maxUses, "note": req.note.strip()},
    )
    db.commit()
    for v in created:
        db.refresh(v)
    return {"vouchers": [_serialize_voucher(v) for v in created]}


@router.patch("/vouchers/{voucher_id}")
def admin_toggle_voucher(
    voucher_id: str,
    req: AdminToggleVoucherRequest,
    admin_user: User = Depends(require_admin_user),
    db: Session = Depends(get_db),
):
    v = db.get(RedeemVoucher, voucher_id)
    if not v:
        raise HTTPException(status_code=404, detail="兑换券不存在")
    v.is_active = req.isActive
    record_admin_audit(
        db,
        admin_user=admin_user,
        action="voucher.toggle",
        target_type="voucher",
        target_id=v.id,
        summary=f"{'启用' if req.isActive else '停用'}兑换券 {v.code}",
    )
    db.commit()
    db.refresh(v)
    return {"voucher": _serialize_voucher(v)}


@router.delete("/vouchers/{voucher_id}")
def admin_delete_voucher(
    voucher_id: str,
    admin_user: User = Depends(require_admin_user),
    db: Session = Depends(get_db),
):
    v = db.get(RedeemVoucher, voucher_id)
    if not v:
        raise HTTPException(status_code=404, detail="兑换券不存在")
    code_copy = v.code
    db.execute(
        delete(VoucherRedemption).where(VoucherRedemption.voucher_id == voucher_id)
    )
    db.delete(v)
    record_admin_audit(
        db,
        admin_user=admin_user,
        action="voucher.delete",
        target_type="voucher",
        target_id=voucher_id,
        summary=f"删除兑换券 {code_copy}",
    )
    db.commit()
    return {"ok": True}


# ───────────────────────── 7. 官方自带模型配置与每百万 Token 定价 ─────────────────────────


def _serialize_admin_official_model(m: OfficialModel) -> Dict[str, Any]:
    masked = ""
    if m.api_key:
        k = m.api_key.strip()
        masked = f"{k[:6]}...{k[-4:]}" if len(k) > 10 else "已配置"
    fb_key = (getattr(m, "fallback_api_key", "") or "").strip()
    fb_masked = ""
    if fb_key:
        fb_masked = f"{fb_key[:6]}...{fb_key[-4:]}" if len(fb_key) > 10 else "已配置"
    return {
        "id": m.id,
        "displayName": m.display_name,
        "modelName": m.model_name,
        "baseUrl": m.base_url,
        "hasApiKey": bool(m.api_key.strip()),
        "maskedApiKey": masked,
        "contextLimitTokens": m.context_limit_tokens,
        "inputPricePerM": round(float(m.input_price_per_m or 0.0), 6),
        "cachedInputPricePerM": round(float(m.cached_input_price_per_m or 0.0), 6),
        "outputPricePerM": round(float(m.output_price_per_m or 0.0), 6),
        "costInputPerM": round(float(getattr(m, "cost_input_per_m", 0.0) or 0.0), 6),
        "costOutputPerM": round(float(getattr(m, "cost_output_per_m", 0.0) or 0.0), 6),
        "fallbackBaseUrl": getattr(m, "fallback_base_url", "") or "",
        "fallbackModelName": getattr(m, "fallback_model_name", "") or "",
        "hasFallbackApiKey": bool(fb_key),
        "maskedFallbackApiKey": fb_masked,
        "isEnabled": m.is_enabled,
        "sortOrder": m.sort_order,
        "createdAt": m.created_at.isoformat(),
    }


@router.post("/official-models/query")
async def admin_query_upstream_models(
    req: AdminQueryUpstreamModelsRequest,
    _: User = Depends(require_admin_user),
    db: Session = Depends(get_db),
):
    raw_url = req.baseUrl.strip()
    api_key = req.apiKey.strip()

    # 编辑已有官方模型时若密钥框留空，自动复用数据库内已保存的密钥（URL 留空亦兜底复用）
    if req.modelId.strip() and (not api_key or not raw_url):
        existing = db.get(OfficialModel, req.modelId.strip())
        if existing is not None:
            if not api_key:
                api_key = (existing.api_key or "").strip()
            if not raw_url:
                raw_url = (existing.base_url or "").strip()

    return await query_upstream_models(raw_url, api_key)


@router.get("/official-models")
def admin_list_official_models(
    _: User = Depends(require_admin_user),
    db: Session = Depends(get_db),
):
    rows = db.scalars(
        select(OfficialModel).order_by(
            OfficialModel.sort_order.asc(), OfficialModel.created_at.desc()
        )
    ).all()
    return {"models": [_serialize_admin_official_model(m) for m in rows]}


@router.post("/official-models")
def admin_create_official_model(
    req: AdminUpsertOfficialModelRequest,
    admin_user: User = Depends(require_admin_user),
    db: Session = Depends(get_db),
):
    req.validate_channel()
    ctx = (
        int(req.contextLimitTokens)
        if req.contextLimitTokens > 0
        else infer_model_context_tokens(req.modelName)
    )
    m = OfficialModel(
        display_name=req.displayName.strip(),
        model_name=req.modelName.strip(),
        base_url=req.baseUrl.strip().rstrip("/"),
        api_key=req.apiKey.strip(),
        context_limit_tokens=ctx,
        input_price_per_m=round(float(req.inputPricePerM), 6),
        cached_input_price_per_m=round(float(req.cachedInputPricePerM), 6),
        output_price_per_m=round(float(req.outputPricePerM), 6),
        cost_input_per_m=round(float(req.costInputPerM), 6),
        cost_output_per_m=round(float(req.costOutputPerM), 6),
        fallback_base_url=req.fallbackBaseUrl.strip().rstrip("/"),
        fallback_api_key=req.fallbackApiKey.strip(),
        fallback_model_name=req.fallbackModelName.strip(),
        is_enabled=req.isEnabled,
        sort_order=req.sortOrder,
    )
    db.add(m)
    db.flush()
    record_admin_audit(
        db,
        admin_user=admin_user,
        action="official_model.create",
        target_type="official_model",
        target_id=m.id,
        summary=f"新增官方模型「{m.display_name}」({m.model_name})",
        detail={"inputPrice": m.input_price_per_m, "outputPrice": m.output_price_per_m},
    )
    db.commit()
    db.refresh(m)
    return {"model": _serialize_admin_official_model(m)}


@router.put("/official-models/{model_id}")
def admin_update_official_model(
    model_id: str,
    req: AdminUpsertOfficialModelRequest,
    admin_user: User = Depends(require_admin_user),
    db: Session = Depends(get_db),
):
    m = db.get(OfficialModel, model_id)
    if not m:
        raise HTTPException(status_code=404, detail="官方模型不存在")
    req.validate_channel(m.api_key or "")
    m.display_name = req.displayName.strip()
    m.model_name = req.modelName.strip()
    m.base_url = req.baseUrl.strip().rstrip("/")
    if req.apiKey.strip():
        m.api_key = req.apiKey.strip()
    m.context_limit_tokens = (
        int(req.contextLimitTokens)
        if req.contextLimitTokens > 0
        else infer_model_context_tokens(req.modelName)
    )
    m.input_price_per_m = round(float(req.inputPricePerM), 6)
    m.cached_input_price_per_m = round(float(req.cachedInputPricePerM), 6)
    m.output_price_per_m = round(float(req.outputPricePerM), 6)
    m.cost_input_per_m = round(float(req.costInputPerM), 6)
    m.cost_output_per_m = round(float(req.costOutputPerM), 6)
    m.fallback_base_url = req.fallbackBaseUrl.strip().rstrip("/")
    m.fallback_model_name = req.fallbackModelName.strip()
    if req.clearFallbackApiKey:
        m.fallback_api_key = ""
    elif req.fallbackApiKey.strip():
        m.fallback_api_key = req.fallbackApiKey.strip()
    m.is_enabled = req.isEnabled
    m.sort_order = req.sortOrder
    record_admin_audit(
        db,
        admin_user=admin_user,
        action="official_model.update",
        target_type="official_model",
        target_id=m.id,
        summary=f"更新官方模型「{m.display_name}」({m.model_name})",
        detail={"inputPrice": m.input_price_per_m, "outputPrice": m.output_price_per_m, "isEnabled": m.is_enabled},
    )
    db.commit()
    db.refresh(m)
    return {"model": _serialize_admin_official_model(m)}


@router.delete("/official-models/{model_id}")
def admin_delete_official_model(
    model_id: str,
    admin_user: User = Depends(require_admin_user),
    db: Session = Depends(get_db),
):
    m = db.get(OfficialModel, model_id)
    if not m:
        raise HTTPException(status_code=404, detail="官方模型不存在")
    name_copy = f"{m.display_name} ({m.model_name})"
    db.delete(m)
    record_admin_audit(
        db,
        admin_user=admin_user,
        action="official_model.delete",
        target_type="official_model",
        target_id=model_id,
        summary=f"删除官方模型「{name_copy}」",
    )
    db.commit()
    return {"ok": True}


class AdminModelHealthCheckRequest(BaseModel):
    modelId: str = ""


@router.post("/official-models/health-check")
async def admin_check_official_models_health(
    req: AdminModelHealthCheckRequest = AdminModelHealthCheckRequest(),
    _: User = Depends(require_admin_user),
    db: Session = Depends(get_db),
):
    """并发巡检全部（或指定）官方模型的上游接口连通性与延迟。"""
    if req.modelId.strip():
        m = db.get(OfficialModel, req.modelId.strip())
        if not m:
            raise HTTPException(status_code=404, detail="官方模型不存在")
        targets = [m]
    else:
        targets = db.scalars(
            select(OfficialModel).order_by(OfficialModel.sort_order.asc())
        ).all()
    results = await asyncio.gather(*(probe_official_model_health(m) for m in targets))
    healthy_count = sum(1 for r in results if r["ok"])
    return {
        "checkedCount": len(results),
        "healthyCount": healthy_count,
        "results": list(results),
    }


# ───────────────────────── 8. 站长 QQ 与官方 QQ 群配置 ─────────────────────────

_COMMUNITY_SETTING_KEY = "community_contact"

_DEFAULT_COMMUNITY_CONTACT: Dict[str, str] = {
    "ownerQq": "",
    "ownerQqName": "墨屿站长",
    "qqGroupNumber": "",
    "qqGroupName": "墨屿酒馆官方交流群",
    "qqGroupJoinUrl": "",
    "notice": "反馈建议、兑换券咨询或结识同好欢迎加群联系",
}


class AdminCommunityContactRequest(BaseModel):
    ownerQq: str = Field(default="", max_length=40)
    ownerQqName: str = Field(default="墨屿站长", max_length=60)
    qqGroupNumber: str = Field(default="", max_length=40)
    qqGroupName: str = Field(default="墨屿酒馆官方交流群", max_length=80)
    qqGroupJoinUrl: str = Field(default="", max_length=512)
    notice: str = Field(default="", max_length=300)


def get_community_contact_dict(db: Session) -> Dict[str, str]:
    row = db.get(SiteSetting, _COMMUNITY_SETTING_KEY)
    result = dict(_DEFAULT_COMMUNITY_CONTACT)
    if row and row.value_json:
        try:
            saved = json.loads(row.value_json)
            if isinstance(saved, dict):
                for k in _DEFAULT_COMMUNITY_CONTACT:
                    if k in saved and saved[k] is not None:
                        result[k] = str(saved[k]).strip()
        except Exception:
            pass
    return result


@router.get("/community-contact")
def admin_get_community_contact(
    _: User = Depends(require_admin_user),
    db: Session = Depends(get_db),
):
    return {"contact": get_community_contact_dict(db)}


@router.put("/community-contact")
def admin_update_community_contact(
    req: AdminCommunityContactRequest,
    _: User = Depends(require_admin_user),
    db: Session = Depends(get_db),
):
    payload = {
        "ownerQq": req.ownerQq.strip(),
        "ownerQqName": req.ownerQqName.strip() or "墨屿站长",
        "qqGroupNumber": req.qqGroupNumber.strip(),
        "qqGroupName": req.qqGroupName.strip() or "墨屿酒馆官方交流群",
        "qqGroupJoinUrl": req.qqGroupJoinUrl.strip(),
        "notice": req.notice.strip(),
    }
    row = db.get(SiteSetting, _COMMUNITY_SETTING_KEY)
    if not row:
        row = SiteSetting(
            key=_COMMUNITY_SETTING_KEY,
            value_json=json.dumps(payload, ensure_ascii=False),
        )
        db.add(row)
    else:
        row.value_json = json.dumps(payload, ensure_ascii=False)
    db.commit()
    return {"contact": payload}


# ───────────────────────── 9. 服务器存储诊断与一键瘦身 ─────────────────────────


class AdminStorageCleanupRequest(BaseModel):
    pruneApks: bool = True
    keepApks: int = Field(default=2, ge=1, le=10)
    cleanupOrphanCardsCovers: bool = True
    cleanupOldReceipts: bool = True
    keepReceipts: int = Field(default=300, ge=0, le=5000)
    compactDatabase: bool = True
    # 默认关闭：避免误删仅保存在玩家客户端本地配置里的自定义首页/聊天室背景
    cleanupUnreferencedPortraits: bool = False
    graceHours: int = Field(default=24, ge=0, le=720)


@router.get("/storage/summary")
def admin_storage_summary(
    keep_apks: int = Query(default=2, ge=1, le=10),
    grace_hours: int = Query(default=24, ge=0, le=720),
    _: User = Depends(require_admin_user),
    db: Session = Depends(get_db),
):
    """实时盘点服务器磁盘、SQLite 数据库碎片、历史 APK 与各类上传文件占用。"""
    settings = get_settings()
    web_dist = Path(__file__).resolve().parent.parent / "static_web"
    return inspect_storage_summary(
        db,
        upload_dir=Path(settings.upload_dir),
        release_dir=Path(settings.android_release_dir),
        web_dist_dir=web_dist,
        db_url=settings.database_url,
        keep_apks=keep_apks,
        orphan_grace_hours=grace_hours,
    )


@router.post("/storage/cleanup")
def admin_storage_cleanup(
    req: AdminStorageCleanupRequest,
    _: User = Depends(require_admin_user),
    db: Session = Depends(get_db),
):
    """执行服务器存储瘦身（旧版 APK 裁剪、孤立角色卡/封面回收、过期幂等回执清理与 SQLite 压缩）。"""
    settings = get_settings()
    web_dist = Path(__file__).resolve().parent.parent / "static_web"
    result = run_storage_cleanup(
        db,
        upload_dir=Path(settings.upload_dir),
        release_dir=Path(settings.android_release_dir),
        db_url=settings.database_url,
        prune_apks=req.pruneApks,
        keep_apks=req.keepApks,
        cleanup_orphan_cards_covers=req.cleanupOrphanCardsCovers,
        cleanup_old_receipts=req.cleanupOldReceipts,
        keep_receipts=req.keepReceipts,
        compact_database=req.compactDatabase,
        cleanup_unreferenced_portraits=req.cleanupUnreferencedPortraits,
        grace_hours=req.graceHours,
    )
    summary = inspect_storage_summary(
        db,
        upload_dir=Path(settings.upload_dir),
        release_dir=Path(settings.android_release_dir),
        web_dist_dir=web_dist,
        db_url=settings.database_url,
        keep_apks=req.keepApks,
        orphan_grace_hours=req.graceHours,
    )
    return {"cleanup": result, "summary": summary}


# ───────────────────────── 10. 官方角色情感语音 (TTS) 引擎配置 ─────────────────────────


class AdminTtsConfigRequest(BaseModel):
    provider: str = "edge"  # edge | gemini | openai | fish
    baseUrl: str = ""
    apiKey: str = ""  # 留空保留原有密钥
    model: str = ""
    defaultVoice: str = ""
    fallbackToEdge: bool = True


class AdminTtsTestRequest(BaseModel):
    provider: Optional[str] = None
    baseUrl: Optional[str] = None
    apiKey: Optional[str] = None
    model: Optional[str] = None
    defaultVoice: Optional[str] = None
    voicePresetId: str = "velvet_queen"
    sampleText: str = "*她轻摇着酒杯，眉眼弯弯带笑* 「欢迎回到墨屿酒馆，今晚的故事……要从哪里开始讲起呢？」"


@router.get("/tts-config")
def admin_get_tts_config(
    _: User = Depends(require_admin_user),
    db: Session = Depends(get_db),
):
    cfg = get_official_tts_config(db)
    return {
        "config": mask_tts_config_for_client(cfg),
        "presets": list_voice_presets(),
    }


@router.put("/tts-config")
def admin_update_tts_config(
    req: AdminTtsConfigRequest,
    _: User = Depends(require_admin_user),
    db: Session = Depends(get_db),
):
    prev = get_official_tts_config(db)
    final_key = req.apiKey.strip() if req.apiKey.strip() else prev.get("apiKey", "")
    normalized = normalize_tts_provider_config(
        {
            "provider": req.provider,
            "baseUrl": req.baseUrl,
            "apiKey": final_key,
            "model": req.model,
            "defaultVoice": req.defaultVoice,
            "fallbackToEdge": req.fallbackToEdge,
        }
    )
    row = db.get(SiteSetting, OFFICIAL_TTS_SETTING_KEY)
    if not row:
        row = SiteSetting(
            key=OFFICIAL_TTS_SETTING_KEY,
            value_json=json.dumps(normalized, ensure_ascii=False),
        )
        db.add(row)
    else:
        row.value_json = json.dumps(normalized, ensure_ascii=False)
    db.commit()
    return {"config": mask_tts_config_for_client(normalized)}


@router.post("/tts-config/test")
async def admin_test_tts_config(
    req: AdminTtsTestRequest,
    _: User = Depends(require_admin_user),
    db: Session = Depends(get_db),
):
    saved = get_official_tts_config(db)
    merged = {
        "provider": req.provider or saved.get("provider", "edge"),
        "baseUrl": req.baseUrl if req.baseUrl is not None else saved.get("baseUrl", ""),
        "apiKey": (req.apiKey or "").strip() or saved.get("apiKey", ""),
        "model": req.model if req.model is not None else saved.get("model", ""),
        "defaultVoice": req.defaultVoice if req.defaultVoice is not None else saved.get("defaultVoice", ""),
        "fallbackToEdge": False,  # 测试接口关闭静默降级，以便管理员准确排查密钥/端点是否通畅
    }
    test_cfg = normalize_tts_provider_config(merged)
    if test_cfg["provider"] != "edge" and not test_cfg["apiKey"]:
        raise HTTPException(status_code=400, detail="请先填写对应引擎的 API Key 再试听测试")
    try:
        res = await synthesize_character_speech(
            raw_text=req.sampleText,
            character_name="墨屿试听角色",
            voice_config={"voicePresetId": req.voicePresetId},
            read_mode="dialogue_only",
            official_tts_cfg=test_cfg,
            user_tts_cfg=None,
        )
    except Exception as exc:
        raise HTTPException(status_code=502, detail=str(exc)) from exc
    return {"result": res}


# ───────────────────────── 11. 经营趋势、毛利排行、全站公告/维护、审计、异常与备份导出 ─────────────────────────


@router.get("/analytics/trends")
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


@router.get("/broadcast")
def admin_get_broadcast(
    _: User = Depends(require_admin_user),
    db: Session = Depends(get_db),
):
    return {"config": get_broadcast_config(db, use_cache=False)}


@router.put("/broadcast")
def admin_update_broadcast(
    req: AdminBroadcastRequest,
    admin_user: User = Depends(require_admin_user),
    db: Session = Depends(get_db),
):
    saved = save_broadcast_config(db, req.model_dump())
    record_admin_audit(
        db,
        admin_user=admin_user,
        action="site.broadcast_update",
        target_type="site_setting",
        target_id="site_broadcast_config",
        summary=(
            f"更新全站公告({ '开' if saved['announcementEnabled'] else '关' })"
            f"与维护模式({ '开' if saved['maintenanceEnabled'] else '关' })"
        ),
        detail={
            "announcementEnabled": saved["announcementEnabled"],
            "announcementTitle": saved["announcementTitle"],
            "maintenanceEnabled": saved["maintenanceEnabled"],
        },
        commit=True,
    )
    return {"config": saved}


@router.get("/audit-logs")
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


@router.get("/error-logs")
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


@router.delete("/error-logs")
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


@router.get("/backup/sqlite")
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


@router.get("/export/finance.csv")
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


@router.get("/export/vouchers.csv")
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
