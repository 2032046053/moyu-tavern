import json
from pathlib import Path
from typing import Any, Dict, List, Optional
from fastapi import APIRouter, Depends, HTTPException, Query
from pydantic import BaseModel, Field
from sqlalchemy import delete, select
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session
from ..core.config import get_settings
from ..core.database import get_db
from ..core.security import get_current_user, require_admin_user
from ..engine.card_parser import (
    DEFAULT_WORLDBOOK_TOKEN_BUDGET,
    MAX_WORLDBOOK_TOKEN_BUDGET,
    extract_embedded_worldbook,
    normalize_lorebook_entries_list,
)
from ..models.entities import (
    Character,
    ChatMessageEntity,
    ChatSession,
    PromptPreset,
    User,
    UserWorldbookDownload,
    WorldbookPackage,
)
from ..services.storage_manager import (
    cleanup_unreferenced_managed_files,
    extract_worldbook_upload_urls,
)
from .character_routes import serialize_character
from ..engine.lorebook_engine import diagnose_lorebook_entries, simulate_lorebook_entries
from ..engine.macro_and_status import clean_prompt_history
from ..engine.preset_engine import get_default_preset_dict, normalize_prompts
from ..engine.session_worldbooks import _parse_bound_worldbooks

router = APIRouter(prefix="/api/worldbooks", tags=["worldbooks"])


class WorldbookEntryInput(BaseModel):
    id: Optional[str] = None
    title: str = Field(min_length=1, max_length=120)
    keywords: str = "常驻设定"
    secondaryKeywords: str = ""
    selectiveLogic: int = 0
    content: str = Field(min_length=1)
    isConstant: bool = False
    order: int = 100
    enabled: bool = True
    ignoreBudget: bool = False
    excludeRecursion: bool = False
    preventRecursion: bool = False
    delayUntilRecursion: Any = False
    selective: bool = True
    caseSensitive: Optional[bool] = None
    matchWholeWords: Optional[bool] = None
    entryScanDepth: Optional[int] = None
    useProbability: bool = False
    probability: int = 100
    skillSummary: str = ""
    triggerWhen: str = ""
    skillSource: str = ""


class BundledCharacterInput(BaseModel):
    name: str
    title: str = "世界书配套角色"
    openingMessage: str = ""
    systemPersona: str = ""
    accentHex: str = "#FB7299"
    portraitUrl: str = ""


class PublishWorldbookRequest(BaseModel):
    title: str = Field(min_length=1, max_length=160)
    summary: str = ""
    coverUrl: str = ""
    accentHex: str = "#FB7299"
    tags: List[str] = Field(default_factory=lambda: ["馆长上新", "免费获取"])
    entries: List[WorldbookEntryInput]
    bundledCharacter: Optional[BundledCharacterInput] = None
    targetGender: str = "male"  # "male" | "female" | "all"


class ImportWorldbookRequest(BaseModel):
    title: str = ""
    summary: str = ""
    rawJson: Optional[str] = None
    entries: Optional[List[Dict[str, Any]]] = None
    defaultLoadMode: str = "hybrid"  # hybrid | constant | selective
    bindToCharacterId: Optional[str] = None
    shareToLibrary: bool = False


class SimulateWorldbookRequest(BaseModel):
    scanText: str = ""
    sampleMessages: List[str] = Field(default_factory=list)
    bookLoadMode: str = "hybrid"  # hybrid | constant | selective
    maxRecursionDepth: int = Field(default=2, ge=0, le=5)
    tokenBudget: int = Field(default=DEFAULT_WORLDBOOK_TOKEN_BUDGET, ge=0, le=MAX_WORLDBOOK_TOKEN_BUDGET)
    entries: Optional[List[Dict[str, Any]]] = None


class UpdateWorldbookRequest(BaseModel):
    title: Optional[str] = Field(default=None, min_length=1, max_length=160)
    summary: Optional[str] = Field(default=None, max_length=1000)
    tags: Optional[List[str]] = None
    accentHex: Optional[str] = Field(default=None, max_length=16)
    entries: Optional[List[Dict[str, Any]]] = None


class ForkWorldbookRequest(BaseModel):
    title: str = Field(default="", max_length=160)
    replaceInChatId: Optional[str] = None


class DiagnoseWorldbookRequest(BaseModel):
    chatId: Optional[str] = None
    scanText: str = ""
    sampleMessages: List[str] = Field(default_factory=list)
    bookLoadMode: Optional[str] = None
    tokenBudget: Optional[int] = Field(default=None, ge=0, le=MAX_WORLDBOOK_TOKEN_BUDGET)
    scanDepth: Optional[int] = Field(default=None, ge=1, le=100)
    recursive: Optional[bool] = None
    maxRecursionDepth: int = Field(default=3, ge=0, le=5)
    entries: Optional[List[Dict[str, Any]]] = None


def _coerce_entry_dicts(raw_entries: Optional[List[Any]]) -> List[Dict[str, Any]]:
    if not raw_entries:
        return []
    out: List[Dict[str, Any]] = []
    for item in raw_entries:
        if isinstance(item, dict):
            out.append(dict(item))
        elif hasattr(item, "model_dump"):
            out.append(item.model_dump())
    return out


def parse_sillytavern_worldbook_json(raw_json: str) -> tuple[str, str, List[Dict[str, Any]]]:
    """解析 SillyTavern 标准 World Info / Lorebook JSON 或角色卡内嵌 character_book。"""
    try:
        decoded = json.loads(raw_json)
    except Exception as exc:
        raise HTTPException(status_code=400, detail=f"JSON 格式无效：{exc}") from exc

    inferred_title = ""
    inferred_summary = ""
    raw_entries: List[Any] = []

    if isinstance(decoded, dict):
        # 优先兼容角色卡内嵌 character_book（含 data.character_book、顶层 character_book、extensions 等变体）
        emb_entries, emb_meta = extract_embedded_worldbook(decoded)
        if emb_entries and "entries" not in decoded:
            inferred_title = str(
                emb_meta.get("name")
                or (decoded.get("data", {}).get("name") if isinstance(decoded.get("data"), dict) else "")
                or decoded.get("name")
                or ""
            ).strip()
            inferred_summary = str(emb_meta.get("description") or "").strip()
            return inferred_title, inferred_summary, emb_entries

        book_node = decoded
        if isinstance(decoded.get("data"), dict) and isinstance(
            decoded["data"].get("character_book"), dict
        ):
            book_node = decoded["data"]["character_book"]
            inferred_title = str(
                book_node.get("name") or decoded["data"].get("name") or ""
            ).strip()
            inferred_summary = str(book_node.get("description") or "").strip()
        elif isinstance(decoded.get("character_book"), dict):
            book_node = decoded["character_book"]
            inferred_title = str(book_node.get("name") or "").strip()
            inferred_summary = str(book_node.get("description") or "").strip()
        else:
            inferred_title = str(decoded.get("name") or decoded.get("title") or "").strip()
            inferred_summary = str(
                decoded.get("description") or decoded.get("summary") or ""
            ).strip()

        entries_field = book_node.get("entries")
        if isinstance(entries_field, dict):
            raw_entries = list(entries_field.values())
        elif isinstance(entries_field, list):
            raw_entries = entries_field
    elif isinstance(decoded, list):
        raw_entries = decoded

    normalized = normalize_lorebook_entries_list(
        raw_entries,
        id_prefix="entry",
        title_prefix="词条",
    )

    if not normalized:
        raise HTTPException(status_code=400, detail="未在 JSON 中识别到任何有效世界书词条")

    return inferred_title, inferred_summary, normalized


def _serialize_worldbook(
    wb: WorldbookPackage,
    owned_ids: set[str],
    *,
    include_entries: bool = True,
    current_user_id: Optional[str] = None,
    is_admin: bool = False,
) -> Dict[str, Any]:
    try:
        tags = json.loads(wb.tags_json)
    except Exception:
        tags = []
    try:
        entries = json.loads(wb.entries_json)
        if not isinstance(entries, list):
            entries = []
    except Exception:
        entries = []
    bundled = None
    if wb.bundled_character_json:
        try:
            bundled = json.loads(wb.bundled_character_json)
        except Exception:
            bundled = None

    constant_count = sum(
        1
        for e in entries
        if isinstance(e, dict) and (e.get("isConstant") or e.get("constant"))
    )
    selective_count = len(entries) - constant_count
    can_edit = bool(
        is_admin or (current_user_id and wb.creator_id and wb.creator_id == current_user_id)
    )

    return {
        "id": wb.id,
        "title": wb.title,
        "author": wb.author_name,
        "summary": wb.summary,
        "coverUrl": wb.cover_url,
        "accentHex": wb.accent_hex,
        "tags": tags,
        "entries": entries if include_entries else [],
        "entriesLoaded": include_entries,
        "entriesCount": len(entries),
        "constantCount": constant_count,
        "selectiveCount": selective_count,
        "downloadsCount": wb.downloads_count,
        "bundledCharacter": bundled,
        "isDownloaded": wb.id in owned_ids,
        "isPublished": wb.is_published,
        "isPrivate": wb.is_private,
        "isOfficial": wb.is_official,
        "canEdit": can_edit,
        "targetGender": (wb.target_gender or "male"),
    }


@router.get("")
def list_worldbooks(
    section: str = Query(default=""),  # "" 自动按账号性别 | male | female | all
    lite: bool = Query(default=False),  # True 时不返回词条全文，大幅减轻书库列表带宽与解析负载
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    owned_rows = db.scalars(
        select(UserWorldbookDownload.worldbook_id).where(
            UserWorldbookDownload.user_id == current_user.id
        )
    ).all()
    owned_ids = set(owned_rows)

    stmt = select(WorldbookPackage).where(
        WorldbookPackage.is_published.is_(True),
        WorldbookPackage.is_private.is_(False),
    )

    eff_section = section.strip().lower()
    if not eff_section:
        user_gender = (current_user.gender or "").strip().lower()
        if user_gender in ("male", "female"):
            eff_section = user_gender

    if eff_section == "male":
        stmt = stmt.where(WorldbookPackage.target_gender.in_(["male", "all"]))
    elif eff_section == "female":
        stmt = stmt.where(WorldbookPackage.target_gender.in_(["female", "all"]))

    books = db.scalars(stmt.order_by(WorldbookPackage.created_at.desc())).all()
    return {
        "worldbooks": [
            _serialize_worldbook(
                b,
                owned_ids,
                include_entries=not lite,
                current_user_id=current_user.id,
                is_admin=bool(current_user.is_admin),
            )
            for b in books
        ]
    }


@router.get("/mine")
def list_my_worldbooks(
    lite: bool = Query(default=False),
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """返回当前用户账号拥有的全部世界书（包含：本地导入的私有世界书 + 从公共书库免费领取的世界书）。"""
    rows = db.scalars(
        select(WorldbookPackage)
        .join(
            UserWorldbookDownload,
            UserWorldbookDownload.worldbook_id == WorldbookPackage.id,
        )
        .where(UserWorldbookDownload.user_id == current_user.id)
        .order_by(UserWorldbookDownload.downloaded_at.desc())
    ).all()
    owned_ids = {b.id for b in rows}
    return {
        "worldbooks": [
            _serialize_worldbook(
                b,
                owned_ids,
                include_entries=not lite,
                current_user_id=current_user.id,
                is_admin=bool(current_user.is_admin),
            )
            for b in rows
        ]
    }


@router.get("/{book_id}")
def get_worldbook_detail(
    book_id: str,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """按需拉取单本世界书的完整词条详情（配合 lite=true 列表接口实现懒加载）。"""
    wb = db.get(WorldbookPackage, book_id)
    if not wb:
        raise HTTPException(status_code=404, detail="世界书不存在")
    if wb.is_private and wb.creator_id != current_user.id and not current_user.is_admin:
        raise HTTPException(status_code=404, detail="世界书不存在")
    if not wb.is_published and not wb.is_private and not current_user.is_admin:
        downloaded = db.scalar(
            select(UserWorldbookDownload.id).where(
                UserWorldbookDownload.user_id == current_user.id,
                UserWorldbookDownload.worldbook_id == book_id,
            )
        )
        if not downloaded:
            raise HTTPException(status_code=404, detail="世界书不存在")
    is_owned = bool(
        db.scalar(
            select(UserWorldbookDownload.id).where(
                UserWorldbookDownload.user_id == current_user.id,
                UserWorldbookDownload.worldbook_id == book_id,
            )
        )
    )
    owned_ids = {book_id} if is_owned else set()
    return {
        "worldbook": _serialize_worldbook(
            wb,
            owned_ids,
            include_entries=True,
            current_user_id=current_user.id,
            is_admin=bool(current_user.is_admin),
        )
    }


@router.put("/{book_id}")
def update_worldbook(
    book_id: str,
    req: UpdateWorldbookRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """编辑用户自己创建/导入的世界书（或管理员编辑任意世界书）：支持修改书名、简介、标签与全部词条及高级标志。"""
    wb = db.get(WorldbookPackage, book_id)
    if not wb:
        raise HTTPException(status_code=404, detail="世界书不存在")
    if not current_user.is_admin and wb.creator_id != current_user.id:
        raise HTTPException(
            status_code=403,
            detail="公共/官方世界书不可直接修改，请先点击「克隆为个人可编辑副本」后再编辑",
        )

    if req.title is not None:
        clean_title = req.title.strip()
        if not clean_title:
            raise HTTPException(status_code=400, detail="世界书标题不能为空")
        wb.title = clean_title[:160]
    if req.summary is not None:
        wb.summary = req.summary.strip()[:1000]
    if req.accentHex is not None and req.accentHex.strip():
        wb.accent_hex = req.accentHex.strip()[:16]
    if req.tags is not None:
        cleaned_tags = [str(t).strip()[:32] for t in req.tags if str(t or "").strip()][:12]
        wb.tags_json = json.dumps(cleaned_tags or ["个人编辑"], ensure_ascii=False)
    if req.entries is not None:
        if not req.entries:
            raise HTTPException(status_code=400, detail="世界书至少需要保留 1 条设定词条")
        normalized_entries = normalize_lorebook_entries_list(
            _coerce_entry_dicts(req.entries),
            id_prefix="entry",
            title_prefix="词条",
        )
        if not normalized_entries:
            raise HTTPException(status_code=400, detail="词条正文不可全部为空")
        wb.entries_json = json.dumps(normalized_entries, ensure_ascii=False)

    db.commit()
    db.refresh(wb)
    is_owned = bool(
        db.scalar(
            select(UserWorldbookDownload.id).where(
                UserWorldbookDownload.user_id == current_user.id,
                UserWorldbookDownload.worldbook_id == book_id,
            )
        )
    )
    return {
        "worldbook": _serialize_worldbook(
            wb,
            {book_id} if is_owned else set(),
            include_entries=True,
            current_user_id=current_user.id,
            is_admin=bool(current_user.is_admin),
        )
    }


@router.post("/{book_id}/fork")
def fork_worldbook_for_edit(
    book_id: str,
    req: ForkWorldbookRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """将任意可读世界书克隆为当前账号的私有可编辑副本，并可选直接替换指定会话中的原书绑定。"""
    src = db.get(WorldbookPackage, book_id)
    if not src:
        raise HTTPException(status_code=404, detail="世界书不存在")
    if src.is_private and src.creator_id != current_user.id and not current_user.is_admin:
        raise HTTPException(status_code=404, detail="世界书不存在")
    if not src.is_published and not src.is_private and not current_user.is_admin:
        downloaded = db.scalar(
            select(UserWorldbookDownload.id).where(
                UserWorldbookDownload.user_id == current_user.id,
                UserWorldbookDownload.worldbook_id == book_id,
            )
        )
        if not downloaded:
            raise HTTPException(status_code=404, detail="世界书不存在")

    new_title = req.title.strip()[:160] or f"{src.title[:140]}（个人编辑版）"
    try:
        src_tags = json.loads(src.tags_json or "[]")
        if not isinstance(src_tags, list):
            src_tags = []
    except Exception:
        src_tags = []
    merged_tags = [str(t).strip() for t in src_tags if str(t or "").strip()][:8]
    if "个人编辑" not in merged_tags:
        merged_tags.insert(0, "个人编辑")

    cloned = WorldbookPackage(
        creator_id=current_user.id,
        title=new_title,
        author_name=current_user.nickname or "旅人",
        summary=src.summary,
        cover_url=src.cover_url,
        accent_hex=src.accent_hex or "#8B5CF6",
        tags_json=json.dumps(merged_tags[:10], ensure_ascii=False),
        entries_json=src.entries_json,
        bundled_character_json="",
        downloads_count=1,
        is_official=False,
        is_published=False,
        is_private=True,
    )
    db.add(cloned)
    db.flush()
    db.add(UserWorldbookDownload(user_id=current_user.id, worldbook_id=cloned.id))

    if req.replaceInChatId and req.replaceInChatId.strip():
        sess = db.get(ChatSession, req.replaceInChatId.strip())
        if sess and sess.user_id == current_user.id:
            bindings = _parse_bound_worldbooks(sess.bound_worldbooks_json)
            replaced = False
            for b in bindings:
                if b["worldbookId"] == book_id:
                    b["worldbookId"] = cloned.id
                    replaced = True
                    break
            if not replaced:
                bindings.append(
                    {
                        "worldbookId": cloned.id,
                        "enabled": True,
                        "priority": 100,
                        "scanDepth": 8,
                        "tokenBudget": DEFAULT_WORLDBOOK_TOKEN_BUDGET,
                        "recursive": True,
                        "loadMode": "hybrid",
                    }
                )
            sess.bound_worldbooks_json = json.dumps(bindings, ensure_ascii=False)

    db.commit()
    db.refresh(cloned)
    return {
        "worldbook": _serialize_worldbook(
            cloned,
            {cloned.id},
            include_entries=True,
            current_user_id=current_user.id,
            is_admin=bool(current_user.is_admin),
        )
    }


@router.post("/import")
def import_personal_worldbook(
    req: ImportWorldbookRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """独立导入酒馆世界书（支持 SillyTavern JSON 或结构化词条），存入个人书架并可选直接绑定到指定角色。"""
    inferred_title = ""
    inferred_summary = ""
    normalized_entries: List[Dict[str, Any]] = []

    if req.rawJson and req.rawJson.strip():
        try:
            inferred_title, inferred_summary, normalized_entries = (
                parse_sillytavern_worldbook_json(req.rawJson)
            )
        except (ValueError, json.JSONDecodeError) as exc:
            raise HTTPException(status_code=400, detail=f"世界书 JSON 解析失败：{exc}") from exc
    elif req.entries:
        normalized_entries = normalize_lorebook_entries_list(
            _coerce_entry_dicts(req.entries),
            id_prefix="entry",
            title_prefix="词条",
        )
    else:
        raise HTTPException(status_code=400, detail="请提供有效的世界书 JSON 或词条列表")

    final_title = req.title.strip() or inferred_title or "导入的世界书"
    final_summary = (
        req.summary.strip()
        or inferred_summary
        or f"用户导入世界书，共 {len(normalized_entries)} 条设定词条。"
    )

    load_mode = req.defaultLoadMode.strip().lower()
    if load_mode not in ("hybrid", "constant", "selective"):
        load_mode = "hybrid"

    wb = WorldbookPackage(
        creator_id=current_user.id,
        title=final_title,
        author_name=current_user.nickname,
        summary=final_summary,
        cover_url="",
        accent_hex="#8B5CF6",
        tags_json=json.dumps(
            ["个人导入", "SillyTavern 兼容"] if not req.shareToLibrary else ["用户投稿", "免费获取"],
            ensure_ascii=False,
        ),
        entries_json=json.dumps(normalized_entries, ensure_ascii=False),
        bundled_character_json="",
        downloads_count=1,
        is_official=False,
        is_published=bool(req.shareToLibrary),
        is_private=not bool(req.shareToLibrary),
    )
    db.add(wb)
    db.flush()

    db.add(
        UserWorldbookDownload(
            user_id=current_user.id,
            worldbook_id=wb.id,
        )
    )

    # 若指定了角色 ID，直接将该世界书追加绑定到该角色的会话中
    if req.bindToCharacterId and req.bindToCharacterId.strip():
        char_id = req.bindToCharacterId.strip()
        if db.get(Character, char_id):
            session = db.scalar(
                select(ChatSession).where(
                    ChatSession.user_id == current_user.id,
                    ChatSession.character_id == char_id,
                )
            )
            if session:
                try:
                    bindings = json.loads(session.bound_worldbooks_json or "[]")
                    if not isinstance(bindings, list):
                        bindings = []
                except Exception:
                    bindings = []
                if not any(b.get("worldbookId") == wb.id for b in bindings if isinstance(b, dict)):
                    bindings.append(
                        {
                            "worldbookId": wb.id,
                            "enabled": True,
                            "priority": 100,
                            "scanDepth": 8,
                            "tokenBudget": DEFAULT_WORLDBOOK_TOKEN_BUDGET,
                            "recursive": True,
                            "loadMode": load_mode,
                        }
                    )
                    session.bound_worldbooks_json = json.dumps(bindings, ensure_ascii=False)

    db.commit()
    db.refresh(wb)
    return {
        "worldbook": _serialize_worldbook(
            wb,
            {wb.id},
            current_user_id=current_user.id,
            is_admin=bool(current_user.is_admin),
        )
    }


@router.delete("/mine/{book_id}")
def remove_my_worldbook(
    book_id: str,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """从当前用户书架移除世界书（若是个人私有导入的书则彻底删除，并解绑各角色会话与配套引用）。"""
    wb = db.get(WorldbookPackage, book_id)
    dl_result = db.execute(
        delete(UserWorldbookDownload).where(
            UserWorldbookDownload.user_id == current_user.id,
            UserWorldbookDownload.worldbook_id == book_id,
        )
    )
    removed_download = (dl_result.rowcount or 0) > 0

    # 清理当前用户所有会话中的绑定引用
    user_sessions = db.scalars(
        select(ChatSession).where(ChatSession.user_id == current_user.id)
    ).all()
    for sess in user_sessions:
        try:
            bindings = json.loads(sess.bound_worldbooks_json or "[]")
            if isinstance(bindings, list):
                filtered = [
                    b for b in bindings
                    if isinstance(b, dict) and b.get("worldbookId") != book_id
                ]
                if len(filtered) != len(bindings):
                    sess.bound_worldbooks_json = json.dumps(filtered, ensure_ascii=False)
        except Exception:
            pass

    is_owner_private = bool(wb and wb.is_private and wb.creator_id == current_user.id)

    # 清理当前用户名下角色的配套世界书引用，避免私有配套世界书被删除后在下次打开会话时被旧版内嵌升级逻辑复活
    linked_chars = db.scalars(
        select(Character).where(
            Character.owner_id == current_user.id,
            Character.companion_worldbook_id == book_id,
        )
    ).all()
    for ch in linked_chars:
        ch.companion_worldbook_id = ""
        if is_owner_private:
            ch.embedded_lorebook_json = "[]"

    old_urls: set[str] = set()
    deleted_permanently = False
    remaining_downloads = 0
    if is_owner_private and wb is not None:
        # 保险起见一并清理指向该私有世界书的领取记录，避免外键约束异常
        db.execute(
            delete(UserWorldbookDownload).where(
                UserWorldbookDownload.worldbook_id == book_id,
            )
        )
        old_urls = extract_worldbook_upload_urls(wb)
        db.delete(wb)
        deleted_permanently = True
    elif wb is not None:
        if removed_download:
            wb.downloads_count = max(0, int(wb.downloads_count or 0) - 1)
        remaining_downloads = int(wb.downloads_count or 0)

    db.commit()
    if old_urls:
        cleanup_unreferenced_managed_files(db, old_urls, Path(get_settings().upload_dir))
    return {
        "ok": True,
        "bookId": book_id,
        "deletedPermanently": deleted_permanently,
        "downloadsCount": remaining_downloads,
    }


@router.post("")
def publish_worldbook(
    req: PublishWorldbookRequest,
    current_user: User = Depends(require_admin_user),
    db: Session = Depends(get_db),
):
    if not req.entries:
        raise HTTPException(status_code=400, detail="世界书至少需要包含 1 条设定词条")

    normalized_entries = [
        {
            "id": e.id or f"entry_{idx + 1}",
            "title": e.title.strip(),
            "keywords": e.keywords.strip() or "常驻设定",
            "secondaryKeywords": e.secondaryKeywords.strip(),
            "selectiveLogic": e.selectiveLogic,
            "content": e.content.strip(),
            "isConstant": e.isConstant or not e.keywords.strip(),
            "order": e.order,
            "enabled": e.enabled,
        }
        for idx, e in enumerate(req.entries)
    ]

    bundled_json_str = ""
    if req.bundledCharacter and req.bundledCharacter.name.strip():
        bc = req.bundledCharacter
        cname = bc.name.strip()
        copen = bc.openingMessage.strip() or (
            f"*书页翻动间，{cname}向你伸出手。*\n\n「欢迎步入《{req.title.strip()}》的世界，{{{{user}}}}。」"
        )
        bundled_json_str = json.dumps(
            {
                "name": cname,
                "title": bc.title.strip() or f"{req.title.strip()} 配套角色",
                "tagline": copen.replace("\n", " ")[:80],
                "tags": ["世界书配套", "免费上新"],
                "system_persona": bc.systemPersona.strip(),
                "opening_message": copen,
                "accent_hex": bc.accentHex,
                "portrait_url": bc.portraitUrl.strip() or req.coverUrl.strip(),
            },
            ensure_ascii=False,
        )

    new_wb = WorldbookPackage(
        creator_id=current_user.id,
        title=req.title.strip(),
        author_name=current_user.nickname,
        summary=req.summary.strip() or "精选角色世界书，供所有旅人免费下载到自己账号。",
        cover_url=req.coverUrl.strip(),
        accent_hex=req.accentHex,
        tags_json=json.dumps(req.tags, ensure_ascii=False),
        entries_json=json.dumps(normalized_entries, ensure_ascii=False),
        bundled_character_json=bundled_json_str,
        downloads_count=1,
        is_official=current_user.is_admin,
        is_published=True,
        is_private=False,
    )
    db.add(new_wb)
    db.flush()

    db.add(
        UserWorldbookDownload(
            user_id=current_user.id,
            worldbook_id=new_wb.id,
        )
    )
    db.commit()
    db.refresh(new_wb)
    return {
        "worldbook": _serialize_worldbook(
            new_wb,
            {new_wb.id},
            current_user_id=current_user.id,
            is_admin=bool(current_user.is_admin),
        )
    }


@router.post("/{book_id}/download")
def download_worldbook_to_account(
    book_id: str,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    wb = db.get(WorldbookPackage, book_id)
    if not wb:
        raise HTTPException(status_code=404, detail="该世界书不存在")
    if not wb.is_published or (wb.is_private and wb.creator_id != current_user.id):
        raise HTTPException(status_code=403, detail="该世界书已下架或为私有，暂不可下载")

    existing = db.scalar(
        select(UserWorldbookDownload).where(
            UserWorldbookDownload.user_id == current_user.id,
            UserWorldbookDownload.worldbook_id == book_id,
        )
    )

    unlocked_char = None
    if not existing:
        try:
            with db.begin_nested():
                db.add(
                    UserWorldbookDownload(
                        user_id=current_user.id,
                        worldbook_id=book_id,
                    )
                )
                db.flush()
            wb.downloads_count += 1
        except IntegrityError:
            existing = db.scalar(
                select(UserWorldbookDownload).where(
                    UserWorldbookDownload.user_id == current_user.id,
                    UserWorldbookDownload.worldbook_id == book_id,
                )
            )

        # 若该世界书附赠配套角色，且当前账号尚未拥有同名角色，则自动克隆到其书架
        if wb.bundled_character_json:
            try:
                bc = json.loads(wb.bundled_character_json)
                if isinstance(bc, dict) and bc.get("name"):
                    already_has = db.scalar(
                        select(Character.id).where(
                            Character.owner_id == current_user.id,
                            Character.name == bc["name"],
                        )
                    )
                    if not already_has:
                        cloned = Character(
                            owner_id=current_user.id,
                            name=bc["name"],
                            title=bc.get("title", "世界书配套角色"),
                            tagline=bc.get("tagline", ""),
                            tags_json=json.dumps(
                                bc.get("tags", ["世界书配套"]),
                                ensure_ascii=False,
                            ),
                            system_persona=bc.get("system_persona", ""),
                            opening_message=bc.get("opening_message", ""),
                            initial_location=bc.get("initial_location", "酒馆内室"),
                            initial_affinity=int(bc.get("initial_affinity", 68)),
                            accent_hex=bc.get("accent_hex", wb.accent_hex),
                            portrait_url=bc.get("portrait_url", wb.cover_url),
                            companion_worldbook_id=wb.id,
                            is_official=False,
                        )
                        db.add(cloned)
                        db.flush()
                        unlocked_char = serialize_character(
                            cloned, current_user.id
                        )
            except Exception:
                unlocked_char = None

        db.commit()

    return {
        "ok": True,
        "bookId": wb.id,
        "downloadsCount": wb.downloads_count,
        "unlockedCharacter": unlocked_char,
    }


def _build_simulation_entries(
    raw_entries: List[Dict[str, Any]],
    load_mode: str,
) -> List[Dict[str, Any]]:
    mode = load_mode.strip().lower()
    if mode not in ("hybrid", "constant", "selective"):
        mode = "hybrid"
    result: List[Dict[str, Any]] = []
    for idx, item in enumerate(raw_entries):
        if not isinstance(item, dict):
            continue
        entry = dict(item)
        entry.setdefault("id", f"entry_{idx + 1}")
        entry["bookLoadMode"] = mode
        result.append(entry)
    return result


@router.post("/simulate")
def simulate_adhoc_worldbook(
    req: SimulateWorldbookRequest,
    current_user: User = Depends(get_current_user),
):
    """对临时/未保存的世界书词条列表执行触发模拟，返回命中词条与 Token 预算评估。"""
    if not req.entries:
        raise HTTPException(status_code=400, detail="请提供待模拟的词条列表")
    scan_parts = [m.strip() for m in req.sampleMessages if m and m.strip()]
    if req.scanText.strip():
        scan_parts.append(req.scanText.strip())
    scan_text = "\n".join(scan_parts)
    entries = _build_simulation_entries(
        _coerce_entry_dicts(req.entries),
        req.bookLoadMode,
    )
    sim = simulate_lorebook_entries(
        entries,
        scan_text,
        max_recursion_depth=req.maxRecursionDepth,
        token_budget=req.tokenBudget,
    )
    return {"worldbookId": "", "title": "自定义词条演练", **sim}


@router.post("/{book_id}/simulate")
def simulate_worldbook_by_id(
    book_id: str,
    req: SimulateWorldbookRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """对指定世界书执行触发模拟（支持传入示例对话与负载模式）。"""
    wb = db.get(WorldbookPackage, book_id)
    if not wb:
        raise HTTPException(status_code=404, detail="世界书不存在")
    if wb.is_private and wb.creator_id != current_user.id and not current_user.is_admin:
        raise HTTPException(status_code=404, detail="世界书不存在")
    if not wb.is_published and not wb.is_private and not current_user.is_admin:
        downloaded = db.scalar(
            select(UserWorldbookDownload.id).where(
                UserWorldbookDownload.user_id == current_user.id,
                UserWorldbookDownload.worldbook_id == book_id,
            )
        )
        if not downloaded:
            raise HTTPException(status_code=404, detail="世界书不存在")

    if req.entries:
        raw_entries = _coerce_entry_dicts(req.entries)
    else:
        try:
            raw_entries = json.loads(wb.entries_json or "[]")
            if not isinstance(raw_entries, list):
                raw_entries = []
        except Exception:
            raw_entries = []

    scan_parts = [m.strip() for m in req.sampleMessages if m and m.strip()]
    if req.scanText.strip():
        scan_parts.append(req.scanText.strip())
    scan_text = "\n".join(scan_parts)

    entries = _build_simulation_entries(raw_entries, req.bookLoadMode)
    sim = simulate_lorebook_entries(
        entries,
        scan_text,
        max_recursion_depth=req.maxRecursionDepth,
        token_budget=req.tokenBudget,
    )
    return {"worldbookId": wb.id, "title": wb.title, **sim}


def _resolve_session_diagnostic_context(
    db: Session,
    current_user: User,
    chat_id: Optional[str],
    book_id: str,
) -> tuple[Optional[Dict[str, Any]], Optional[List[Dict[str, str]]], Optional[Dict[str, Any]]]:
    """若检测请求附带了 chatId，提取该会话真实绑定的世界书参数、最近清洗后历史消息以及预设槽位状态。"""
    if not chat_id or not chat_id.strip():
        return None, None, None
    sess = db.get(ChatSession, chat_id.strip())
    if not sess or sess.user_id != current_user.id:
        return None, None, None

    binding_info: Optional[Dict[str, Any]] = None
    for b in _parse_bound_worldbooks(sess.bound_worldbooks_json):
        if b["worldbookId"] == book_id:
            binding_info = dict(b)
            break

    msg_rows = db.scalars(
        select(ChatMessageEntity)
        .where(ChatMessageEntity.chat_id == sess.id)
        .order_by(ChatMessageEntity.seq.desc())
        .limit(40)
    ).all()
    raw_history: List[Dict[str, str]] = []
    for m in reversed(msg_rows):
        try:
            branches = json.loads(m.branches_json or '[""]')
            idx = max(0, min(len(branches) - 1, int(m.active_branch_index or 0)))
            txt = str(branches[idx] or "")
        except Exception:
            txt = ""
        raw_history.append({"role": m.role, "content": txt})
    cleaned_hist = clean_prompt_history(raw_history, keep_recent=4)

    # 检查当前生效预设的世界书槽位状态
    user_default_pid = (getattr(current_user, "default_preset_id", "") or "").strip()
    pid = (sess.preset_id or "").strip() or user_default_pid or "preset_default"
    preset_ent = db.get(PromptPreset, pid)
    if preset_ent and (preset_ent.is_official or preset_ent.owner_id == current_user.id):
        preset_name = preset_ent.name
        try:
            prompts = normalize_prompts(json.loads(preset_ent.prompts_json or "[]"))
        except Exception:
            prompts = normalize_prompts([])
    else:
        dp = get_default_preset_dict()
        preset_name = dp["name"]
        prompts = normalize_prompts(dp.get("prompts"))

    wi_before = any(
        p.get("identifier") == "world_info_before" and p.get("enabled", True)
        for p in prompts
    )
    wi_after = any(
        p.get("identifier") == "world_info_after" and p.get("enabled", True)
        for p in prompts
    )
    preset_slots = {
        "presetName": preset_name,
        "worldInfoBeforeEnabled": wi_before,
        "worldInfoAfterEnabled": wi_after,
    }
    return binding_info, cleaned_hist, preset_slots


@router.post("/diagnose")
def diagnose_adhoc_worldbook(
    req: DiagnoseWorldbookRequest,
    current_user: User = Depends(get_current_user),
):
    """对编辑器中未保存的词条列表执行全面静态与预算健康检测。"""
    if req.entries is None:
        raise HTTPException(status_code=400, detail="请提供待检测的词条列表")
    raw_entries = [dict(e) for e in req.entries if isinstance(e, dict)]
    scan_parts = [m.strip() for m in req.sampleMessages if m and m.strip()]
    if req.scanText.strip():
        scan_parts.append(req.scanText.strip())
    report = diagnose_lorebook_entries(
        raw_entries,
        book_load_mode=req.bookLoadMode or "hybrid",
        token_budget=req.tokenBudget if req.tokenBudget is not None else DEFAULT_WORLDBOOK_TOKEN_BUDGET,
        scan_depth=req.scanDepth or 8,
        recursive=req.recursive if req.recursive is not None else True,
        max_recursion_depth=req.maxRecursionDepth,
        recent_messages_text="\n".join(scan_parts),
    )
    return {"worldbookId": "", "title": "当前编辑草稿", "sessionBindingInfo": None, **report}


@router.post("/{book_id}/diagnose")
def diagnose_worldbook_by_id(
    book_id: str,
    req: DiagnoseWorldbookRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """对指定世界书执行全面健康体检与可选实时会话加载检测。"""
    wb = db.get(WorldbookPackage, book_id)
    if not wb:
        raise HTTPException(status_code=404, detail="世界书不存在")
    if wb.is_private and wb.creator_id != current_user.id and not current_user.is_admin:
        raise HTTPException(status_code=404, detail="世界书不存在")
    if not wb.is_published and not wb.is_private and not current_user.is_admin:
        downloaded = db.scalar(
            select(UserWorldbookDownload.id).where(
                UserWorldbookDownload.user_id == current_user.id,
                UserWorldbookDownload.worldbook_id == book_id,
            )
        )
        if not downloaded:
            raise HTTPException(status_code=404, detail="世界书不存在")

    if req.entries is not None:
        raw_entries = [dict(e) for e in req.entries if isinstance(e, dict)]
    else:
        try:
            raw_entries = json.loads(wb.entries_json or "[]")
            if not isinstance(raw_entries, list):
                raw_entries = []
        except Exception:
            raw_entries = []

    binding_info, session_history, preset_slots = _resolve_session_diagnostic_context(
        db, current_user, req.chatId, book_id
    )

    eff_mode = req.bookLoadMode or (binding_info["loadMode"] if binding_info else "hybrid")
    eff_budget = (
        req.tokenBudget
        if req.tokenBudget is not None
        else (int(binding_info["tokenBudget"]) if binding_info else DEFAULT_WORLDBOOK_TOKEN_BUDGET)
    )
    eff_depth = req.scanDepth or (int(binding_info["scanDepth"]) if binding_info else 8)
    eff_rec = (
        req.recursive
        if req.recursive is not None
        else (bool(binding_info["recursive"]) if binding_info else True)
    )

    scan_parts = [m.strip() for m in req.sampleMessages if m and m.strip()]
    if req.scanText.strip():
        scan_parts.append(req.scanText.strip())
    scan_text = "\n".join(scan_parts)

    report = diagnose_lorebook_entries(
        raw_entries,
        book_load_mode=eff_mode,
        token_budget=eff_budget,
        scan_depth=eff_depth,
        recursive=eff_rec,
        max_recursion_depth=req.maxRecursionDepth,
        recent_messages_text=scan_text,
        history=None if scan_text else session_history,
        preset_slots=preset_slots,
    )
    return {
        "worldbookId": wb.id,
        "title": wb.title,
        "sessionBindingInfo": binding_info,
        "presetSlots": preset_slots,
        **report,
    }
