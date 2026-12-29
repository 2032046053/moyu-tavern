import json
from pathlib import Path
from typing import Any, Dict, List, Literal, Optional
import uuid
from fastapi import APIRouter, Depends, File, HTTPException, UploadFile
from fastapi.responses import Response
from pydantic import BaseModel, Field
from sqlalchemy import delete, or_, select
from sqlalchemy.orm import Session, defer
from ..core.config import get_settings
from ..core.database import get_db
from ..core.security import get_current_user
from ..engine.card_extensions import extract_card_bundle
from ..engine.card_parser import (
    embed_chara_into_png,
    extract_charx_card,
    extract_embedded_worldbook,
    extract_png_chara_json,
    normalize_character_card_dict,
    normalize_lorebook_entries_list,
)
from ..engine.session_worldbooks import ensure_character_companion_worldbook
from ..engine.user_regex import import_card_regex_scripts_for_user
from ..models.entities import (
    ArchivedMemoryBlock,
    Character,
    ChatCheckpoint,
    ChatMemoryEntry,
    ChatMessageEntity,
    ChatRequestReceipt,
    ChatSession,
    CompanionDiaryEntry,
    CompanionFriend,
    CompanionMessage,
    CompanionMoment,
    CompanionRequestReceipt,
    PolaroidMemory,
    User,
    WorldbookPackage,
)
from ..workers.generation_hub import generation_hub
from ..services.portrait_media import (
    normalize_portrait_fields,
    save_live2d_bundle,
    save_portrait_media_file,
)
from ..services.storage_manager import (
    cleanup_unreferenced_managed_files,
    extract_character_upload_urls,
    save_deduplicated_upload,
)
from ..services.tts_service import normalize_voice_config

router = APIRouter(prefix="/api/characters", tags=["characters"])


class CreateCharacterRequest(BaseModel):
    name: str = Field(min_length=1, max_length=100)
    title: str = "深夜秘境 · 专属酒馆主理人"
    tagline: str = ""
    tags: List[str] = Field(default_factory=lambda: ["自建"])
    systemPersona: str = ""
    openingMessage: str = ""
    alternateGreetings: List[str] = Field(default_factory=list)
    initialLocation: str = "专属酒馆 · 吧台前"
    initialAffinity: int = 65
    enableStatusBar: bool = True
    accentHex: str = "#FB7299"
    themeColors: List[str] = Field(
        default_factory=lambda: ["#1F163D", "#392363", "#12182D"]
    )
    portraitUrl: Optional[str] = None
    portraitType: Optional[str] = None
    portraitMeta: Optional[Dict[str, Any]] = None
    voiceConfig: Optional[Dict[str, Any]] = None
    embeddedLorebook: Optional[List[Dict[str, Any]]] = None
    embeddedLorebookTitle: Optional[str] = None
    embeddedLorebookSummary: Optional[str] = None
    rawCardJson: Optional[str] = None


class UpdateCharacterRequest(BaseModel):
    name: Optional[str] = Field(default=None, min_length=1, max_length=100)
    title: Optional[str] = None
    tagline: Optional[str] = None
    tags: Optional[List[str]] = None
    systemPersona: Optional[str] = None
    openingMessage: Optional[str] = None
    alternateGreetings: Optional[List[str]] = None
    initialLocation: Optional[str] = None
    initialAffinity: Optional[int] = None
    enableStatusBar: Optional[bool] = None
    accentHex: Optional[str] = None
    themeColors: Optional[List[str]] = None
    portraitUrl: Optional[str] = None
    portraitType: Optional[str] = None
    portraitMeta: Optional[Dict[str, Any]] = None
    voiceConfig: Optional[Dict[str, Any]] = None
    embeddedLorebook: Optional[List[Dict[str, Any]]] = None
    embeddedLorebookTitle: Optional[str] = None
    embeddedLorebookSummary: Optional[str] = None
    rawCardJson: Optional[str] = None


class UpdateCharacterPortraitRequest(BaseModel):
    portraitUrl: str = ""
    portraitType: Optional[str] = None
    portraitMeta: Optional[Dict[str, Any]] = None


def _get_hidden_char_ids(user: User) -> set[str]:
    try:
        arr = json.loads(user.hidden_character_ids_json or "[]")
        if isinstance(arr, list):
            return {str(x) for x in arr}
    except Exception:
        pass
    return set()


def serialize_character(
    c: Character,
    current_user_id: str,
    voice_override: Optional[Dict[str, Any]] = None,
) -> dict:
    try:
        tags = json.loads(c.tags_json)
    except Exception:
        tags = []
    try:
        theme_colors = json.loads(c.theme_colors_json)
    except Exception:
        theme_colors = ["#1F163D", "#392363", "#12182D"]
    try:
        emb = json.loads(c.embedded_lorebook_json)
        lore_count = len(emb) if isinstance(emb, list) else 0
    except Exception:
        lore_count = 0
    try:
        raw_portrait_meta = json.loads(c.portrait_meta_json or "{}")
        if not isinstance(raw_portrait_meta, dict):
            raw_portrait_meta = {}
    except Exception:
        raw_portrait_meta = {}
    try:
        raw_voice = json.loads(getattr(c, "voice_config_json", "") or "{}")
        if not isinstance(raw_voice, dict):
            raw_voice = {}
    except Exception:
        raw_voice = {}
    if isinstance(voice_override, dict):
        raw_voice = {**raw_voice, **{k: v for k, v in voice_override.items() if v is not None}}

    voice_config = normalize_voice_config(
        raw_voice,
        name=c.name,
        title=c.title,
        tags=tags if isinstance(tags, list) else [],
        persona=c.system_persona,
    )

    portrait_url, portrait_type, portrait_meta = normalize_portrait_fields(
        c.portrait_url,
        getattr(c, "portrait_type", None),
        raw_portrait_meta,
    )

    try:
        raw_alts = json.loads(getattr(c, "alternate_greetings_json", "") or "[]")
        alt_greetings = (
            [str(x).strip() for x in raw_alts if str(x or "").strip()][:20]
            if isinstance(raw_alts, list)
            else []
        )
    except Exception:
        alt_greetings = []

    return {
        "id": c.id,
        "name": c.name,
        "title": c.title,
        "tagline": c.tagline,
        "tags": tags,
        "systemPersona": c.system_persona,
        "openingMessage": c.opening_message,
        "alternateGreetings": alt_greetings,
        "initialLocation": c.initial_location,
        "initialAffinity": c.initial_affinity,
        "enableStatusBar": c.enable_status_bar,
        "accentHex": c.accent_hex,
        "themeColors": theme_colors,
        "portraitUrl": portrait_url,
        "portraitType": portrait_type,
        "portraitMeta": portrait_meta,
        "voiceConfig": voice_config,
        "lorebookCount": max(lore_count, 2 if c.is_official else lore_count),
        "companionWorldbookId": (getattr(c, "companion_worldbook_id", "") or "").strip(),
        "isCustom": not c.is_official and c.owner_id == current_user_id,
    }


def _serialize_companion_worldbook(wb: Optional[WorldbookPackage]) -> Optional[Dict[str, Any]]:
    if wb is None:
        return None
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
    constant_count = sum(
        1
        for e in entries
        if isinstance(e, dict) and (e.get("isConstant") or e.get("constant"))
    )
    return {
        "id": wb.id,
        "title": wb.title,
        "author": wb.author_name,
        "summary": wb.summary,
        "coverUrl": wb.cover_url,
        "accentHex": wb.accent_hex,
        "tags": tags,
        "entries": entries,
        "entriesLoaded": True,
        "entriesCount": len(entries),
        "constantCount": constant_count,
        "selectiveCount": len(entries) - constant_count,
        "downloadsCount": wb.downloads_count,
        "bundledCharacter": None,
        "isDownloaded": True,
        "isPublished": wb.is_published,
        "isPrivate": wb.is_private,
        "targetGender": (wb.target_gender or "male"),
    }


@router.get("")
def list_characters(
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    stmt = (
        select(Character)
        # 列表页不返回 raw_card_json，延迟加载该大字段以避免大批量角色卡全表读盘
        .options(defer(Character.raw_card_json))
        .where(
            or_(
                Character.is_official.is_(True),
                Character.owner_id == current_user.id,
            )
        )
        .order_by(Character.is_official.asc(), Character.created_at.desc())
    )
    rows = db.scalars(stmt).all()
    hidden_ids = _get_hidden_char_ids(current_user)
    visible = [c for c in rows if c.id not in hidden_ids]
    # 一次性查出当前用户对各角色的会话声线覆盖，避免 N+1 查询
    override_map: Dict[str, Dict[str, Any]] = {}
    session_rows = db.execute(
        select(ChatSession.character_id, ChatSession.voice_override_json).where(
            ChatSession.user_id == current_user.id
        )
    ).all()
    for cid, raw_v in session_rows:
        if raw_v and raw_v != "{}":
            try:
                parsed_v = json.loads(raw_v)
                if isinstance(parsed_v, dict) and parsed_v:
                    override_map[cid] = parsed_v
            except Exception:
                pass
    return {
        "characters": [
            serialize_character(c, current_user.id, voice_override=override_map.get(c.id))
            for c in visible
        ]
    }


@router.post("")
def create_custom_character(
    req: CreateCharacterRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    clean_name = req.name.strip()
    opening = req.openingMessage.strip()
    tagline = (
        req.tagline.strip()
        or (opening.replace("\n", " ")[:90] if opening else f"与{clean_name}的专属故事")
    )

    norm_url, norm_type, norm_meta = normalize_portrait_fields(
        req.portraitUrl, req.portraitType, req.portraitMeta
    )
    norm_voice = normalize_voice_config(
        req.voiceConfig,
        name=clean_name,
        title=req.title.strip() or "专属酒馆主理人",
        tags=req.tags or ["自建"],
        persona=req.systemPersona.strip(),
    )

    emb_entries: List[Dict[str, Any]] = []
    book_meta: Dict[str, Any] = {
        "name": (req.embeddedLorebookTitle or "").strip(),
        "description": (req.embeddedLorebookSummary or "").strip(),
        "scanDepth": 8,
        "tokenBudget": 16384,
        "recursive": True,
    }
    raw_card_str = "{}"
    if req.rawCardJson and req.rawCardJson.strip():
        try:
            parsed_raw = json.loads(req.rawCardJson.strip())
            if isinstance(parsed_raw, dict):
                raw_card_str = json.dumps(parsed_raw, ensure_ascii=False)
                raw_emb, raw_meta = extract_embedded_worldbook(parsed_raw)
                if raw_emb:
                    emb_entries = raw_emb
                    if not book_meta["name"] and raw_meta.get("name"):
                        book_meta["name"] = raw_meta["name"]
                    if not book_meta["description"] and raw_meta.get("description"):
                        book_meta["description"] = raw_meta["description"]
                    book_meta["scanDepth"] = raw_meta.get("scanDepth", 8)
                    book_meta["tokenBudget"] = raw_meta.get("tokenBudget", 16384)
                    book_meta["recursive"] = raw_meta.get("recursive", True)
        except Exception:
            pass
    if not emb_entries and req.embeddedLorebook:
        emb_entries = normalize_lorebook_entries_list(req.embeddedLorebook)

    companion_wb: Optional[WorldbookPackage] = None
    if emb_entries:
        companion_wb = ensure_character_companion_worldbook(
            db=db,
            user=current_user,
            character_name=clean_name,
            raw_entries=emb_entries,
            book_meta=book_meta,
            cover_url=norm_url if norm_url.startswith("/uploads/") else "",
            accent_hex=req.accentHex,
        )

    new_char = Character(
        owner_id=current_user.id,
        name=clean_name,
        title=req.title.strip() or "专属酒馆主理人",
        tagline=tagline,
        tags_json=json.dumps(req.tags or ["自建"], ensure_ascii=False),
        system_persona=req.systemPersona.strip(),
        opening_message=opening,
        alternate_greetings_json=json.dumps(
            [str(x).strip() for x in req.alternateGreetings if str(x or "").strip()][:20],
            ensure_ascii=False,
        ),
        initial_location=req.initialLocation.strip() or "专属酒馆 · 吧台前",
        initial_affinity=max(0, min(100, req.initialAffinity)),
        enable_status_bar=req.enableStatusBar,
        accent_hex=req.accentHex,
        theme_colors_json=json.dumps(req.themeColors),
        portrait_url=norm_url,
        portrait_type=norm_type,
        portrait_meta_json=json.dumps(norm_meta, ensure_ascii=False),
        voice_config_json=json.dumps(norm_voice, ensure_ascii=False),
        embedded_lorebook_json=json.dumps(emb_entries, ensure_ascii=False),
        companion_worldbook_id=companion_wb.id if companion_wb else "",
        raw_card_json=raw_card_str,
        is_official=False,
    )
    db.add(new_char)
    db.flush()
    card_bundle = extract_card_bundle(new_char.raw_card_json, embedded_entries=emb_entries)
    imported_regex_count = 0
    if card_bundle["regexScripts"]:
        imported_regex_count, _ = import_card_regex_scripts_for_user(
            current_user, new_char.id, card_bundle["regexScripts"]
        )
    db.commit()
    db.refresh(new_char)
    bundle_summary = dict(card_bundle["summary"])
    return {
        "character": serialize_character(new_char, current_user.id),
        "worldbook": _serialize_companion_worldbook(companion_wb),
        "importedWorldbookEntries": len(emb_entries),
        "importedRegexCount": imported_regex_count or bundle_summary.get("regexCount", 0),
        "importedScriptCount": bundle_summary.get("scriptCount", 0),
        "hasMvu": bool(bundle_summary.get("hasMvu")),
        "hasFrontendStatusBar": bool(bundle_summary.get("hasFrontendStatusBar")),
        "scriptButtons": bundle_summary.get("scriptButtons") or [],
        "cardBundle": bundle_summary,
    }


@router.post("/import-card")
async def import_character_card_file(
    file: UploadFile = File(...),
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """直接上传 SillyTavern PNG 角色卡图片或 JSON 角色卡文件并自动解析入库。"""
    raw_bytes = await file.read()
    if not raw_bytes:
        raise HTTPException(status_code=400, detail="上传文件为空")

    filename = (file.filename or "").lower()
    raw_card: Optional[dict] = None
    saved_portrait_url = ""
    charx_portrait: Optional[tuple[bytes, str]] = None

    is_png = filename.endswith(".png") or raw_bytes[:8] == b"\x89PNG\r\n\x1a\n"
    is_charx = filename.endswith((".charx", ".zip")) or raw_bytes[:4] == b"PK\x03\x04"
    if is_png:
        raw_card = extract_png_chara_json(raw_bytes)
        if not raw_card:
            raise HTTPException(
                status_code=400,
                detail="该 PNG 图片中未检测到 Character Card V2/V3 角色卡数据（若经微信/QQ转发未勾选原图，会导致元数据丢失）",
            )
    elif is_charx:
        raw_card, charx_portrait = extract_charx_card(raw_bytes)
        if not raw_card:
            raise HTTPException(
                status_code=400,
                detail="该 CHARX/ZIP 文件中未检测到有效的 card.json 角色卡数据",
            )
    elif filename.endswith((".jpg", ".jpeg", ".webp")) or raw_bytes[:3] == b"\xff\xd8\xff":
        raise HTTPException(
            status_code=400,
            detail="检测到 JPG/WebP 图片而非原始 PNG 角色卡。微信/QQ保存时若未勾选「原图」会被转为 JPG 并清除角色卡数据，请上传原始 .png 文件",
        )
    else:
        try:
            decoded = json.loads(raw_bytes.decode("utf-8-sig"))
            if isinstance(decoded, dict):
                raw_card = decoded
        except Exception:
            raw_card = None
        if not raw_card:
            raise HTTPException(status_code=400, detail="无法识别的角色卡 JSON 文件")

    try:
        norm = normalize_character_card_dict(raw_card)
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc))

    if is_png:
        saved_portrait_url, _ = save_deduplicated_upload(
            Path(get_settings().upload_dir),
            prefix="card",
            suffix=".png",
            data=raw_bytes,
            url_prefix="/uploads",
        )
    elif charx_portrait is not None:
        p_bytes, p_ext = charx_portrait
        saved_portrait_url, _ = save_deduplicated_upload(
            Path(get_settings().upload_dir),
            prefix="card",
            suffix=p_ext,
            data=p_bytes,
            url_prefix="/uploads",
        )

    embedded_entries = norm.get("embedded_entries") or []
    companion_wb: Optional[WorldbookPackage] = None
    if embedded_entries:
        companion_wb = ensure_character_companion_worldbook(
            db=db,
            user=current_user,
            character_name=norm["name"],
            raw_entries=embedded_entries,
            book_meta=norm.get("embedded_book_meta"),
            cover_url=saved_portrait_url,
            accent_hex="#FB7299",
        )

    new_char = Character(
        owner_id=current_user.id,
        name=norm["name"],
        title=norm["title"],
        tagline=norm["tagline"],
        tags_json=json.dumps(norm["tags"], ensure_ascii=False),
        system_persona=norm["system_persona"],
        opening_message=norm["opening_message"],
        alternate_greetings_json=json.dumps(
            norm.get("alternate_greetings") or [], ensure_ascii=False
        ),
        portrait_url=saved_portrait_url,
        embedded_lorebook_json=json.dumps(embedded_entries, ensure_ascii=False),
        companion_worldbook_id=companion_wb.id if companion_wb else "",
        raw_card_json=json.dumps(raw_card, ensure_ascii=False),
        is_official=False,
    )
    db.add(new_char)
    db.flush()
    card_bundle = extract_card_bundle(new_char.raw_card_json, embedded_entries=embedded_entries)
    imported_regex_count = 0
    if card_bundle["regexScripts"]:
        imported_regex_count, _ = import_card_regex_scripts_for_user(
            current_user, new_char.id, card_bundle["regexScripts"]
        )
    db.commit()
    db.refresh(new_char)
    bundle_summary = dict(card_bundle["summary"])
    return {
        "character": serialize_character(new_char, current_user.id),
        "worldbook": _serialize_companion_worldbook(companion_wb),
        "importedWorldbookEntries": len(embedded_entries),
        "importedRegexCount": imported_regex_count or bundle_summary.get("regexCount", 0),
        "importedScriptCount": bundle_summary.get("scriptCount", 0),
        "hasMvu": bool(bundle_summary.get("hasMvu")),
        "hasFrontendStatusBar": bool(bundle_summary.get("hasFrontendStatusBar")),
        "scriptButtons": bundle_summary.get("scriptButtons") or [],
        "cardBundle": bundle_summary,
    }


@router.get("/{character_id}/export")
def export_character_card(
    character_id: str,
    format: Literal["json", "png"] = "json",
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    character = db.get(Character, character_id)
    if not character or character.owner_id != current_user.id:
        raise HTTPException(status_code=404, detail="找不到自己的角色卡")
    raw = json.loads(character.raw_card_json or "{}")
    if isinstance(raw.get("data"), dict):
        card = raw
        data = card["data"]
    else:
        data = dict(raw)
        card = {"spec": "chara_card_v2", "spec_version": "2.0", "data": data}
    # 未修改的导入卡保留原有字段拆分、世界书和扩展。
    old = normalize_character_card_dict(raw) if data.get("name") else {}
    if old.get("system_persona") != character.system_persona:
        data.update(description=character.system_persona, personality="", scenario="",
                    mes_example="", system_prompt="")
    if old.get("title") != character.title:
        data["creator_notes"] = character.title
    data.update(name=character.name, first_mes=character.opening_message,
                tags=json.loads(character.tags_json or "[]"))
    for key in ("description", "personality", "scenario", "mes_example", "system_prompt",
                "creator_notes", "post_history_instructions", "creator", "character_version"):
        data.setdefault(key, "")
    try:
        saved_alts = json.loads(getattr(character, "alternate_greetings_json", "") or "[]")
        if not isinstance(saved_alts, list):
            saved_alts = []
    except Exception:
        saved_alts = []
    data["alternate_greetings"] = [str(x).strip() for x in saved_alts if str(x or "").strip()]
    data.setdefault("extensions", {})
    if not isinstance(data.get("character_book"), dict):
        export_entries: List[Dict[str, Any]] = []
        book_name = f"{character.name} · 配套世界书"
        book_desc = ""
        comp_wb_id = (getattr(character, "companion_worldbook_id", "") or "").strip()
        if comp_wb_id:
            comp_wb = db.get(WorldbookPackage, comp_wb_id)
            if comp_wb is not None:
                book_name = comp_wb.title or book_name
                book_desc = comp_wb.summary or ""
                try:
                    parsed_wb = json.loads(comp_wb.entries_json or "[]")
                    if isinstance(parsed_wb, list):
                        export_entries = [e for e in parsed_wb if isinstance(e, dict)]
                except Exception:
                    export_entries = []
        if not export_entries and character.embedded_lorebook_json:
            try:
                parsed_emb = json.loads(character.embedded_lorebook_json or "[]")
                if isinstance(parsed_emb, list):
                    export_entries = [e for e in parsed_emb if isinstance(e, dict)]
            except Exception:
                export_entries = []
        if export_entries:
            data["character_book"] = {
                "name": book_name,
                "description": book_desc,
                "entries": [
                    {
                        "id": idx,
                        "keys": [
                            k.strip()
                            for k in str(e.get("keywords") or "").replace("，", ",").split(",")
                            if k.strip() and k.strip() != "常驻设定"
                        ],
                        "secondary_keys": [
                            k.strip()
                            for k in str(e.get("secondaryKeywords") or "").replace("，", ",").split(",")
                            if k.strip()
                        ],
                        "comment": str(e.get("title") or f"设定 {idx + 1}"),
                        "content": str(e.get("content") or ""),
                        "constant": bool(e.get("isConstant") or e.get("constant")),
                        "selective": bool(str(e.get("secondaryKeywords") or "").strip()),
                        "insertion_order": int(e.get("order") or 100),
                        "enabled": e.get("enabled") is not False,
                        "extensions": {"selectiveLogic": int(e.get("selectiveLogic") or 0)},
                    }
                    for idx, e in enumerate(export_entries)
                ],
            }
    headers = {"Content-Disposition": f'attachment; filename="character.{format}"'}
    if format == "json":
        return Response(json.dumps(card, ensure_ascii=False, indent=2),
                        media_type="application/json", headers=headers)
    portrait = Path(__file__).resolve().parents[1] / "admin_ui" / "favicon.png"
    candidate_urls = [character.portrait_url or ""]
    try:
        pmeta = json.loads(character.portrait_meta_json or "{}")
        if isinstance(pmeta, dict) and pmeta.get("posterUrl"):
            candidate_urls.insert(0, str(pmeta["posterUrl"]))
    except Exception:
        pass
    root = Path(get_settings().upload_dir).resolve()
    for url in candidate_urls:
        if url.startswith("/uploads/") and url.lower().endswith(".png"):
            candidate = (root / url[len("/uploads/"):]).resolve()
            if candidate.is_relative_to(root) and candidate.is_file():
                portrait = candidate
                break
    try:
        payload = embed_chara_into_png(portrait.read_bytes(), card)
    except ValueError as exc:
        raise HTTPException(status_code=422, detail=str(exc)) from exc
    return Response(payload, media_type="image/png", headers=headers)


@router.patch("/{character_id}")
def update_custom_character(
    character_id: str,
    req: UpdateCharacterRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """对已导入或自建到当前账号下的角色书进行二次编辑。"""
    char = db.get(Character, character_id)
    if not char:
        raise HTTPException(status_code=404, detail="未找到该角色")
    if char.is_official or (char.owner_id != current_user.id and not current_user.is_admin):
        raise HTTPException(status_code=403, detail="仅支持二次编辑已导入到自己账号的角色书")

    if req.name is not None and req.name.strip():
        char.name = req.name.strip()
    if req.title is not None:
        char.title = req.title.strip() or char.title
    if req.openingMessage is not None and req.openingMessage.strip():
        char.opening_message = req.openingMessage.strip()
    if req.alternateGreetings is not None:
        clean_alts = [str(x).strip() for x in req.alternateGreetings if str(x or "").strip()][:20]
        char.alternate_greetings_json = json.dumps(clean_alts, ensure_ascii=False)
    if req.tagline is not None:
        clean_tag = req.tagline.strip()
        char.tagline = clean_tag or char.opening_message.replace("\n", " ")[:90]
    if req.tags is not None:
        char.tags_json = json.dumps(req.tags or ["自建"], ensure_ascii=False)
    if req.systemPersona is not None:
        char.system_persona = req.systemPersona.strip()
    if req.initialLocation is not None and req.initialLocation.strip():
        char.initial_location = req.initialLocation.strip()
    if req.initialAffinity is not None:
        char.initial_affinity = max(0, min(100, req.initialAffinity))
    if req.enableStatusBar is not None:
        char.enable_status_bar = req.enableStatusBar
    if req.accentHex is not None and req.accentHex.strip():
        char.accent_hex = req.accentHex.strip()
    if req.themeColors is not None and len(req.themeColors) >= 2:
        char.theme_colors_json = json.dumps(req.themeColors)
    old_urls = extract_character_upload_urls(char)
    if req.portraitUrl is not None or req.portraitType is not None or req.portraitMeta is not None:
        try:
            existing_meta = json.loads(char.portrait_meta_json or "{}")
            if not isinstance(existing_meta, dict):
                existing_meta = {}
        except Exception:
            existing_meta = {}
        next_url = req.portraitUrl if req.portraitUrl is not None else char.portrait_url
        next_type = req.portraitType if req.portraitType is not None else (
            None if req.portraitUrl is not None else char.portrait_type
        )
        next_meta = req.portraitMeta if req.portraitMeta is not None else (
            {} if req.portraitUrl is not None and req.portraitUrl != char.portrait_url else existing_meta
        )
        norm_url, norm_type, norm_meta = normalize_portrait_fields(
            next_url, next_type, next_meta
        )
        char.portrait_url = norm_url
        char.portrait_type = norm_type
        char.portrait_meta_json = json.dumps(norm_meta, ensure_ascii=False)
    if req.voiceConfig is not None:
        norm_voice = normalize_voice_config(
            req.voiceConfig,
            name=char.name,
            title=char.title,
            persona=char.system_persona,
        )
        char.voice_config_json = json.dumps(norm_voice, ensure_ascii=False)

    db.commit()
    db.refresh(char)
    stale_urls = old_urls - extract_character_upload_urls(char)
    if stale_urls:
        cleanup_unreferenced_managed_files(db, stale_urls, Path(get_settings().upload_dir))
    return {"character": serialize_character(char, current_user.id)}


@router.put("/{character_id}/portrait")
def update_character_portrait(
    character_id: str,
    req: UpdateCharacterPortraitRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """直接为指定角色绑定静态/动态立绘（WebP / GIF / MP4）或 Live2D（.moc3）配置。"""
    char = db.get(Character, character_id)
    if not char:
        raise HTTPException(status_code=404, detail="未找到该角色")
    if char.is_official or (char.owner_id != current_user.id and not current_user.is_admin):
        raise HTTPException(status_code=403, detail="仅支持为自己账号下的角色更新立绘")

    old_urls = extract_character_upload_urls(char)
    norm_url, norm_type, norm_meta = normalize_portrait_fields(
        req.portraitUrl, req.portraitType, req.portraitMeta
    )
    char.portrait_url = norm_url
    char.portrait_type = norm_type
    char.portrait_meta_json = json.dumps(norm_meta, ensure_ascii=False)
    db.commit()
    db.refresh(char)
    stale_urls = old_urls - extract_character_upload_urls(char)
    if stale_urls:
        cleanup_unreferenced_managed_files(db, stale_urls, Path(get_settings().upload_dir))
    return {"character": serialize_character(char, current_user.id)}


@router.post("/{character_id}/portrait/upload")
async def upload_and_bind_character_portrait(
    character_id: str,
    file: UploadFile = File(...),
    poster: Optional[UploadFile] = File(default=None),
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """一步上传动态 WebP / GIF / MP4 或静态立绘并立即绑定到指定角色。"""
    char = db.get(Character, character_id)
    if not char:
        raise HTTPException(status_code=404, detail="未找到该角色")
    if char.is_official or (char.owner_id != current_user.id and not current_user.is_admin):
        raise HTTPException(status_code=403, detail="仅支持为自己账号下的角色更新立绘")

    old_urls = extract_character_upload_urls(char)
    data = await file.read()
    poster_data = await poster.read() if poster is not None else None
    try:
        res = save_portrait_media_file(
            upload_dir=Path(get_settings().upload_dir),
            data=data,
            filename=file.filename or "portrait.webp",
            poster_data=poster_data if poster_data else None,
            poster_filename=poster.filename if poster is not None else None,
        )
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc

    char.portrait_url = res["portraitUrl"]
    char.portrait_type = res["portraitType"]
    char.portrait_meta_json = json.dumps(res["portraitMeta"], ensure_ascii=False)
    db.commit()
    db.refresh(char)
    stale_urls = old_urls - extract_character_upload_urls(char)
    if stale_urls:
        cleanup_unreferenced_managed_files(db, stale_urls, Path(get_settings().upload_dir))
    return {**res, "character": serialize_character(char, current_user.id)}


@router.post("/{character_id}/live2d/upload")
async def upload_and_bind_character_live2d(
    character_id: str,
    files: Optional[List[UploadFile]] = File(default=None),
    file: Optional[UploadFile] = File(default=None),
    poster: Optional[UploadFile] = File(default=None),
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """一步上传 Live2D Cubism（.zip / .moc3 / .model3.json）并立即绑定到指定角色。"""
    char = db.get(Character, character_id)
    if not char:
        raise HTTPException(status_code=404, detail="未找到该角色")
    if char.is_official or (char.owner_id != current_user.id and not current_user.is_admin):
        raise HTTPException(status_code=403, detail="仅支持为自己账号下的角色绑定 Live2D 模型")

    old_urls = extract_character_upload_urls(char)
    incoming: list[UploadFile] = []
    if files:
        incoming.extend(files)
    if file is not None:
        incoming.append(file)
    if not incoming:
        raise HTTPException(status_code=400, detail="请选择 Live2D 模型文件")

    pairs: list[tuple[str, bytes]] = []
    for item in incoming:
        raw = await item.read()
        if raw:
            pairs.append((item.filename or "model.moc3", raw))
    poster_data = await poster.read() if poster is not None else None

    try:
        res = save_live2d_bundle(
            upload_dir=Path(get_settings().upload_dir),
            uploaded_files=pairs,
            poster_data=poster_data if poster_data else None,
            poster_filename=poster.filename if poster is not None else None,
        )
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc

    char.portrait_url = res["portraitUrl"]
    char.portrait_type = res["portraitType"]
    char.portrait_meta_json = json.dumps(res["portraitMeta"], ensure_ascii=False)
    db.commit()
    db.refresh(char)
    stale_urls = old_urls - extract_character_upload_urls(char)
    if stale_urls:
        cleanup_unreferenced_managed_files(db, stale_urls, Path(get_settings().upload_dir))
    return {**res, "character": serialize_character(char, current_user.id)}


@router.delete("/{character_id}")
def delete_character(
    character_id: str,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    char = db.get(Character, character_id)
    if not char:
        raise HTTPException(status_code=404, detail="未找到该角色")

    # 官方自带角色书：按当前账号维度从书架隐藏移除，不影响其他用户
    if char.is_official:
        hidden = _get_hidden_char_ids(current_user)
        hidden.add(char.id)
        current_user.hidden_character_ids_json = json.dumps(sorted(hidden))

        sess_ids = db.scalars(
            select(ChatSession.id).where(
                ChatSession.user_id == current_user.id,
                ChatSession.character_id == char.id,
            )
        ).all()
        if sess_ids:
            for sid in sess_ids:
                generation_hub.abort_tasks_for_chat(sid)
                generation_hub.forget_payload(sid)
            db.execute(
                delete(ChatMessageEntity).where(
                    ChatMessageEntity.chat_id.in_(sess_ids)
                )
            )
            db.execute(delete(ChatCheckpoint).where(ChatCheckpoint.chat_id.in_(sess_ids)))
            db.execute(delete(ChatMemoryEntry).where(ChatMemoryEntry.chat_id.in_(sess_ids)))
            db.execute(delete(ChatRequestReceipt).where(ChatRequestReceipt.chat_id.in_(sess_ids)))
            db.execute(delete(ArchivedMemoryBlock).where(ArchivedMemoryBlock.chat_id.in_(sess_ids)))
            db.execute(delete(ChatSession).where(ChatSession.id.in_(sess_ids)))
        db.commit()
        return {"ok": True, "hidden": True}

    if char.owner_id != current_user.id and not current_user.is_admin:
        raise HTTPException(status_code=403, detail="无权删除他人创建的酒馆")

    sess_ids = db.scalars(
        select(ChatSession.id).where(ChatSession.character_id == char.id)
    ).all()
    if sess_ids:
        for sid in sess_ids:
            generation_hub.abort_tasks_for_chat(sid)
            generation_hub.forget_payload(sid)
        db.execute(
            delete(ChatMessageEntity).where(ChatMessageEntity.chat_id.in_(sess_ids))
        )
        db.execute(delete(ChatCheckpoint).where(ChatCheckpoint.chat_id.in_(sess_ids)))
        db.execute(delete(ChatMemoryEntry).where(ChatMemoryEntry.chat_id.in_(sess_ids)))
        db.execute(delete(ChatRequestReceipt).where(ChatRequestReceipt.chat_id.in_(sess_ids)))
        db.execute(delete(ArchivedMemoryBlock).where(ArchivedMemoryBlock.chat_id.in_(sess_ids)))
        db.execute(delete(ChatSession).where(ChatSession.id.in_(sess_ids)))
    # 清理与被删自建角色关联的存档点及伴侣/记忆孤儿记录
    db.execute(delete(ChatCheckpoint).where(ChatCheckpoint.character_id == char.id))
    friend_ids = db.scalars(
        select(CompanionFriend.id).where(CompanionFriend.character_id == char.id)
    ).all()
    if friend_ids:
        db.execute(delete(CompanionMessage).where(CompanionMessage.friend_id.in_(friend_ids)))
        db.execute(delete(CompanionRequestReceipt).where(CompanionRequestReceipt.friend_id.in_(friend_ids)))
        db.execute(delete(CompanionFriend).where(CompanionFriend.id.in_(friend_ids)))
    db.execute(delete(CompanionDiaryEntry).where(CompanionDiaryEntry.character_id == char.id))
    db.execute(delete(CompanionMoment).where(CompanionMoment.character_id == char.id))
    db.execute(delete(PolaroidMemory).where(PolaroidMemory.character_id == char.id))

    old_urls = extract_character_upload_urls(char)
    db.delete(char)
    db.commit()
    if old_urls:
        cleanup_unreferenced_managed_files(db, old_urls, Path(get_settings().upload_dir))
    return {"ok": True, "deleted": True}
