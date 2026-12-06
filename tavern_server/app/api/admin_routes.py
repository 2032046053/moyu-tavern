import json
from pathlib import Path
import secrets
import string
from typing import Any, Dict, List, Optional
import uuid
from fastapi import APIRouter, Depends, File, HTTPException, Query, UploadFile
import httpx
from pydantic import BaseModel, Field
from sqlalchemy import delete, func, or_, select
from sqlalchemy.orm import Session
from ..core.config import get_settings
from ..core.database import get_db
from ..core.security import hash_password, require_admin_user
from ..engine.model_context import infer_model_context_tokens
from ..models.entities import (
    Character,
    ChatMessageEntity,
    ChatSession,
    OfficialModel,
    RedeemVoucher,
    User,
    UserWorldbookDownload,
    VoucherRedemption,
    WalletTransaction,
    WorldbookPackage,
)
from .wallet_routes import serialize_wallet_tx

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


class AdminTogglePublishRequest(BaseModel):
    isPublished: bool


class AdminSystemLlmRequest(BaseModel):
    llmBaseUrl: str
    llmApiKey: str = ""
    llmModel: str
    clearApiKey: bool = False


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
        "createdAt": wb.created_at.isoformat(),
    }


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

    db.execute(
        delete(UserWorldbookDownload).where(
            UserWorldbookDownload.worldbook_id == book_id
        )
    )
    db.delete(wb)
    db.commit()
    return {"ok": True}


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
        "walletBalance": round(float(u.wallet_balance or 0.0), 4),
        "llmChannelMode": u.llm_channel_mode or "custom",
        "hasCustomLlm": bool(u.custom_llm_api_key),
        "downloadedBooksCount": wb_counts.get(u.id, 0),
        "customCharactersCount": char_counts.get(u.id, 0),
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
    _: User = Depends(require_admin_user),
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

    if req.nickname is not None and req.nickname.strip():
        target.nickname = req.nickname.strip()
    if req.userPersona is not None:
        target.user_persona = req.userPersona.strip()
    if req.isActive is not None:
        target.is_active = req.isActive
    if req.isAdmin is not None:
        target.is_admin = req.isAdmin

    db.commit()
    db.refresh(target)
    return {"user": _serialize_admin_user(target, {}, {})}


@router.post("/users/{user_id}/reset-password")
def admin_reset_user_password(
    user_id: str,
    req: AdminResetPasswordRequest,
    _: User = Depends(require_admin_user),
    db: Session = Depends(get_db),
):
    target = db.get(User, user_id)
    if not target:
        raise HTTPException(status_code=404, detail="该用户不存在")
    target.password_hash = hash_password(req.newPassword)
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
        db.execute(delete(ChatSession).where(ChatSession.user_id == user_id))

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
    upload_dir.mkdir(parents=True, exist_ok=True)
    out_name = f"wb_{uuid.uuid4().hex[:14]}{suffix}"
    (upload_dir / out_name).write_bytes(data)
    return {"url": f"/uploads/{out_name}"}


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
        "hasApiKey": bool(s.llm_api_key.strip()),
        "maskedApiKey": masked,
    }


@router.put("/system-llm")
def admin_update_system_llm(
    req: AdminSystemLlmRequest,
    _: User = Depends(require_admin_user),
):
    s = get_settings()
    s.llm_base_url = req.llmBaseUrl.strip() or s.llm_base_url
    s.llm_model = req.llmModel.strip() or s.llm_model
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


class AdminQueryUpstreamModelsRequest(BaseModel):
    baseUrl: str
    apiKey: str = ""


class AdminUpsertOfficialModelRequest(BaseModel):
    displayName: str = Field(min_length=1, max_length=120)
    modelName: str = Field(min_length=1, max_length=160)
    baseUrl: str = Field(min_length=3, max_length=256)
    apiKey: str = ""
    contextLimitTokens: int = 0
    inputPricePerM: float = Field(default=10.0, ge=0)
    cachedInputPricePerM: float = Field(default=2.0, ge=0)
    outputPricePerM: float = Field(default=30.0, ge=0)
    isEnabled: bool = True
    sortOrder: int = 100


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
            "totalRecharge": round(total_recharge, 4),
            "totalRefund": round(total_refund, 4),
            "netRevenue": round(total_recharge - total_refund, 4),
            "totalGiftAndVoucher": round(total_gift_voucher, 4),
            "totalUsage": round(total_usage, 4),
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

    amt = round(float(req.amount), 4)
    current_bal = float(target.wallet_balance or 0.0)

    if req.action == "refund":
        if current_bal < amt:
            raise HTTPException(
                status_code=400,
                detail=f"用户当前余额（¥{current_bal:.4f}）不足以扣回退款金额 ¥{amt:.4f}",
            )
        delta = -amt
        default_desc = f"管理员退款扣回（操作人：{admin_user.nickname}）"
    elif req.action == "gift":
        delta = amt
        default_desc = f"管理员赠送余额（操作人：{admin_user.nickname}）"
    else:
        delta = amt
        default_desc = f"管理员钱包充值入账（操作人：{admin_user.nickname}）"

    new_bal = round(max(0.0, current_bal + delta), 4)
    target.wallet_balance = new_bal

    tx = WalletTransaction(
        user_id=target.id,
        tx_type=req.action,
        amount=delta,
        balance_after=new_bal,
        description=req.description.strip() or default_desc,
        operator_id=admin_user.id,
    )
    db.add(tx)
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
        "amount": round(float(v.amount or 0.0), 4),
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
    _: User = Depends(require_admin_user),
    db: Session = Depends(get_db),
):
    created: List[RedeemVoucher] = []
    if req.customCode.strip() and req.count == 1:
        code = req.customCode.strip().upper()
        if db.scalar(select(RedeemVoucher.id).where(RedeemVoucher.code == code)):
            raise HTTPException(status_code=409, detail="该兑换券码已存在")
        v = RedeemVoucher(
            code=code,
            amount=round(float(req.amount), 4),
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
                amount=round(float(req.amount), 4),
                max_uses=req.maxUses,
                note=req.note.strip(),
                is_active=True,
            )
            db.add(v)
            created.append(v)

    db.commit()
    for v in created:
        db.refresh(v)
    return {"vouchers": [_serialize_voucher(v) for v in created]}


@router.patch("/vouchers/{voucher_id}")
def admin_toggle_voucher(
    voucher_id: str,
    req: AdminToggleVoucherRequest,
    _: User = Depends(require_admin_user),
    db: Session = Depends(get_db),
):
    v = db.get(RedeemVoucher, voucher_id)
    if not v:
        raise HTTPException(status_code=404, detail="兑换券不存在")
    v.is_active = req.isActive
    db.commit()
    db.refresh(v)
    return {"voucher": _serialize_voucher(v)}


@router.delete("/vouchers/{voucher_id}")
def admin_delete_voucher(
    voucher_id: str,
    _: User = Depends(require_admin_user),
    db: Session = Depends(get_db),
):
    v = db.get(RedeemVoucher, voucher_id)
    if not v:
        raise HTTPException(status_code=404, detail="兑换券不存在")
    db.execute(
        delete(VoucherRedemption).where(VoucherRedemption.voucher_id == voucher_id)
    )
    db.delete(v)
    db.commit()
    return {"ok": True}


# ───────────────────────── 7. 官方自带模型配置与每百万 Token 定价 ─────────────────────────


def _serialize_admin_official_model(m: OfficialModel) -> Dict[str, Any]:
    masked = ""
    if m.api_key:
        k = m.api_key.strip()
        masked = f"{k[:6]}...{k[-4:]}" if len(k) > 10 else "已配置"
    return {
        "id": m.id,
        "displayName": m.display_name,
        "modelName": m.model_name,
        "baseUrl": m.base_url,
        "hasApiKey": bool(m.api_key.strip()),
        "maskedApiKey": masked,
        "contextLimitTokens": m.context_limit_tokens,
        "inputPricePerM": round(float(m.input_price_per_m or 0.0), 4),
        "cachedInputPricePerM": round(float(m.cached_input_price_per_m or 0.0), 4),
        "outputPricePerM": round(float(m.output_price_per_m or 0.0), 4),
        "isEnabled": m.is_enabled,
        "sortOrder": m.sort_order,
        "createdAt": m.created_at.isoformat(),
    }


@router.post("/official-models/query")
async def admin_query_upstream_models(
    req: AdminQueryUpstreamModelsRequest,
    _: User = Depends(require_admin_user),
):
    raw_url = req.baseUrl.strip().rstrip("/")
    if not raw_url:
        raise HTTPException(status_code=400, detail="请先输入上游接口 URL")
    if raw_url.endswith("/chat/completions"):
        raw_url = raw_url[: -len("/chat/completions")]
    elif raw_url.endswith("/models"):
        raw_url = raw_url[: -len("/models")]

    endpoints = [f"{raw_url}/models"]
    if not raw_url.endswith("/v1"):
        endpoints.append(f"{raw_url}/v1/models")

    headers = {"Accept": "application/json"}
    if req.apiKey.strip():
        headers["Authorization"] = f"Bearer {req.apiKey.strip()}"

    payload = None
    last_err = ""
    async with httpx.AsyncClient(timeout=18.0, follow_redirects=True) as client:
        for ep in endpoints:
            try:
                resp = await client.get(ep, headers=headers)
                if resp.status_code == 200:
                    payload = resp.json()
                    if ep.endswith("/v1/models") and not raw_url.endswith("/v1"):
                        raw_url = f"{raw_url}/v1"
                    break
                last_err = f"HTTP {resp.status_code}"
            except Exception as exc:
                last_err = str(exc)

    if payload is None:
        raise HTTPException(
            status_code=502,
            detail=f"查询上游模型失败（{last_err or '连接异常'}）",
        )

    items = payload.get("data", []) if isinstance(payload, dict) else (payload if isinstance(payload, list) else [])
    models = []
    seen = set()
    for item in items:
        mid = (
            item.strip()
            if isinstance(item, str)
            else str(item.get("id") or item.get("name") or "").strip()
            if isinstance(item, dict)
            else ""
        )
        if not mid or mid in seen:
            continue
        seen.add(mid)
        models.append(
            {
                "id": mid,
                "contextTokens": infer_model_context_tokens(mid),
            }
        )
    models.sort(key=lambda x: x["id"].lower())
    return {"models": models, "baseUrl": raw_url}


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
    _: User = Depends(require_admin_user),
    db: Session = Depends(get_db),
):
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
        input_price_per_m=round(float(req.inputPricePerM), 4),
        cached_input_price_per_m=round(float(req.cachedInputPricePerM), 4),
        output_price_per_m=round(float(req.outputPricePerM), 4),
        is_enabled=req.isEnabled,
        sort_order=req.sortOrder,
    )
    db.add(m)
    db.commit()
    db.refresh(m)
    return {"model": _serialize_admin_official_model(m)}


@router.put("/official-models/{model_id}")
def admin_update_official_model(
    model_id: str,
    req: AdminUpsertOfficialModelRequest,
    _: User = Depends(require_admin_user),
    db: Session = Depends(get_db),
):
    m = db.get(OfficialModel, model_id)
    if not m:
        raise HTTPException(status_code=404, detail="官方模型不存在")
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
    m.input_price_per_m = round(float(req.inputPricePerM), 4)
    m.cached_input_price_per_m = round(float(req.cachedInputPricePerM), 4)
    m.output_price_per_m = round(float(req.outputPricePerM), 4)
    m.is_enabled = req.isEnabled
    m.sort_order = req.sortOrder
    db.commit()
    db.refresh(m)
    return {"model": _serialize_admin_official_model(m)}


@router.delete("/official-models/{model_id}")
def admin_delete_official_model(
    model_id: str,
    _: User = Depends(require_admin_user),
    db: Session = Depends(get_db),
):
    m = db.get(OfficialModel, model_id)
    if not m:
        raise HTTPException(status_code=404, detail="官方模型不存在")
    db.delete(m)
    db.commit()
    return {"ok": True}
