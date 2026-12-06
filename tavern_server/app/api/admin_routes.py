import json
from pathlib import Path
from typing import Any, Dict, List, Optional
import uuid
from fastapi import APIRouter, Depends, File, HTTPException, Query, UploadFile
from pydantic import BaseModel, Field
from sqlalchemy import delete, func, or_, select
from sqlalchemy.orm import Session
from ..core.config import get_settings
from ..core.database import get_db
from ..core.security import hash_password, require_admin_user
from ..models.entities import (
    Character,
    ChatMessageEntity,
    ChatSession,
    User,
    UserWorldbookDownload,
    WorldbookPackage,
)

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
