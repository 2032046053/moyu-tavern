import json
from pathlib import Path
from typing import Any, Dict, List, Optional
from fastapi import APIRouter, Depends, HTTPException, Query
from pydantic import BaseModel, Field
from sqlalchemy import delete, select
from sqlalchemy.orm import Session
from ..core.config import get_settings
from ..core.database import get_db
from ..core.security import get_current_user, require_admin_user
from ..engine.card_parser import extract_embedded_worldbook
from ..models.entities import (
    Character,
    ChatSession,
    User,
    UserWorldbookDownload,
    WorldbookPackage,
)
from ..services.storage_manager import (
    cleanup_unreferenced_managed_files,
    extract_worldbook_upload_urls,
)
from .character_routes import serialize_character
from ..engine.lorebook_engine import simulate_lorebook_entries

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
    entries: Optional[List[WorldbookEntryInput]] = None
    defaultLoadMode: str = "hybrid"  # hybrid | constant | selective
    bindToCharacterId: Optional[str] = None
    shareToLibrary: bool = False


class SimulateWorldbookRequest(BaseModel):
    scanText: str = ""
    sampleMessages: List[str] = Field(default_factory=list)
    bookLoadMode: str = "hybrid"  # hybrid | constant | selective
    maxRecursionDepth: int = Field(default=2, ge=0, le=5)
    tokenBudget: int = Field(default=2048, ge=128, le=32768)
    entries: Optional[List[WorldbookEntryInput]] = None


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

    normalized: List[Dict[str, Any]] = []
    for idx, item in enumerate(raw_entries):
        if not isinstance(item, dict):
            continue
        content = str(item.get("content") or item.get("entry") or "").strip()
        if not content:
            continue

        raw_keys = item.get("key") if "key" in item else item.get("keys", item.get("keywords", ""))
        if isinstance(raw_keys, list):
            keys_str = ", ".join(str(k).strip() for k in raw_keys if str(k).strip())
        else:
            keys_str = str(raw_keys or "").strip()

        raw_sec = (
            item.get("secondary_keys")
            if "secondary_keys" in item
            else item.get("keysecondary", item.get("secondaryKeywords", ""))
        )
        if isinstance(raw_sec, list):
            sec_str = ", ".join(str(k).strip() for k in raw_sec if str(k).strip())
        else:
            sec_str = str(raw_sec or "").strip()

        is_const = bool(item.get("constant") or item.get("isConstant"))
        if not keys_str and not is_const:
            is_const = True

        title = str(
            item.get("comment")
            or item.get("title")
            or item.get("name")
            or (keys_str.split(",")[0] if keys_str else f"词条 {idx + 1}")
        ).strip()

        enabled = not bool(item.get("disable", False))
        if item.get("enabled") is False:
            enabled = False

        try:
            order_val = int(item.get("order", item.get("insertion_order", 100)))
        except Exception:
            order_val = 100

        try:
            ext = item.get("extensions") if isinstance(item.get("extensions"), dict) else {}
            raw_logic = item.get("selectiveLogic")
            if raw_logic is None:
                raw_logic = ext.get("selectiveLogic", 0)
            logic_val = int(raw_logic)
        except Exception:
            logic_val = 0

        normalized.append(
            {
                "id": str(item.get("uid") or item.get("id") or f"entry_{idx + 1}"),
                "title": title or f"词条 {idx + 1}",
                "keywords": keys_str or "常驻设定",
                "secondaryKeywords": sec_str,
                "selectiveLogic": logic_val,
                "content": content,
                "isConstant": is_const,
                "order": order_val,
                "enabled": enabled,
            }
        )

    if not normalized:
        raise HTTPException(status_code=400, detail="未在 JSON 中识别到任何有效世界书词条")

    return inferred_title, inferred_summary, normalized


def _serialize_worldbook(
    wb: WorldbookPackage,
    owned_ids: set[str],
    *,
    include_entries: bool = True,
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
            _serialize_worldbook(b, owned_ids, include_entries=not lite)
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
            _serialize_worldbook(b, owned_ids, include_entries=not lite)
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
    return {"worldbook": _serialize_worldbook(wb, owned_ids, include_entries=True)}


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
        inferred_title, inferred_summary, normalized_entries = (
            parse_sillytavern_worldbook_json(req.rawJson)
        )
    elif req.entries:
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
                            "loadMode": load_mode,
                        }
                    )
                    session.bound_worldbooks_json = json.dumps(bindings, ensure_ascii=False)

    db.commit()
    db.refresh(wb)
    return {"worldbook": _serialize_worldbook(wb, {wb.id})}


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
    return {"worldbook": _serialize_worldbook(new_wb, {new_wb.id})}


@router.post("/{book_id}/download")
def download_worldbook_to_account(
    book_id: str,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    wb = db.get(WorldbookPackage, book_id)
    if not wb:
        raise HTTPException(status_code=404, detail="该世界书不存在")
    if not wb.is_published:
        raise HTTPException(status_code=403, detail="该世界书已下架，暂不可下载")

    existing = db.scalar(
        select(UserWorldbookDownload).where(
            UserWorldbookDownload.user_id == current_user.id,
            UserWorldbookDownload.worldbook_id == book_id,
        )
    )

    unlocked_char = None
    if not existing:
        db.add(
            UserWorldbookDownload(
                user_id=current_user.id,
                worldbook_id=book_id,
            )
        )
        wb.downloads_count += 1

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
        [e.model_dump() for e in req.entries],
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
        raw_entries = [e.model_dump() for e in req.entries]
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
