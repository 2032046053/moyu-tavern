import json
from pathlib import Path
from typing import List, Optional
import uuid
from fastapi import APIRouter, Depends, File, HTTPException, UploadFile
from pydantic import BaseModel, Field
from sqlalchemy import or_, select
from sqlalchemy.orm import Session
from ..core.config import get_settings
from ..core.database import get_db
from ..core.security import get_current_user
from ..engine.card_parser import (
    extract_png_chara_json,
    normalize_character_card_dict,
)
from ..models.entities import Character, User

router = APIRouter(prefix="/api/characters", tags=["characters"])


class CreateCharacterRequest(BaseModel):
    name: str = Field(min_length=1, max_length=100)
    title: str = "深夜秘境 · 专属酒馆主理人"
    tagline: str = ""
    tags: List[str] = Field(default_factory=lambda: ["自建"])
    systemPersona: str = ""
    openingMessage: str = ""
    initialLocation: str = "专属酒馆 · 吧台前"
    initialAffinity: int = 65
    enableStatusBar: bool = True
    accentHex: str = "#FB7299"
    themeColors: List[str] = Field(
        default_factory=lambda: ["#1F163D", "#392363", "#12182D"]
    )
    portraitUrl: Optional[str] = None


def serialize_character(c: Character, current_user_id: str) -> dict:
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

    return {
        "id": c.id,
        "name": c.name,
        "title": c.title,
        "tagline": c.tagline,
        "tags": tags,
        "systemPersona": c.system_persona,
        "openingMessage": c.opening_message,
        "initialLocation": c.initial_location,
        "initialAffinity": c.initial_affinity,
        "enableStatusBar": c.enable_status_bar,
        "accentHex": c.accent_hex,
        "themeColors": theme_colors,
        "portraitUrl": c.portrait_url,
        "lorebookCount": max(lore_count, 2 if c.is_official else lore_count),
        "isCustom": not c.is_official and c.owner_id == current_user_id,
    }


@router.get("")
def list_characters(
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    stmt = (
        select(Character)
        .where(
            or_(
                Character.is_official.is_(True),
                Character.owner_id == current_user.id,
            )
        )
        .order_by(Character.is_official.asc(), Character.created_at.desc())
    )
    rows = db.scalars(stmt).all()
    return {
        "characters": [serialize_character(c, current_user.id) for c in rows]
    }


@router.post("")
def create_custom_character(
    req: CreateCharacterRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    clean_name = req.name.strip()
    opening = req.openingMessage.strip() or (
        f"*木门上的风铃轻响，{clean_name}抬起头看向刚进门的你，微微一笑。*\n\n"
        "「欢迎来到我的酒馆，{{user}}。今晚想喝点什么，还是直接聊聊你的故事？」"
    )
    tagline = req.tagline.strip() or opening.replace("\n", " ")[:90]

    new_char = Character(
        owner_id=current_user.id,
        name=clean_name,
        title=req.title.strip() or "专属酒馆主理人",
        tagline=tagline,
        tags_json=json.dumps(req.tags or ["自建"], ensure_ascii=False),
        system_persona=req.systemPersona.strip(),
        opening_message=opening,
        initial_location=req.initialLocation.strip() or "专属酒馆 · 吧台前",
        initial_affinity=max(0, min(100, req.initialAffinity)),
        enable_status_bar=req.enableStatusBar,
        accent_hex=req.accentHex,
        theme_colors_json=json.dumps(req.themeColors),
        portrait_url=(req.portraitUrl or "").strip(),
        is_official=False,
    )
    db.add(new_char)
    db.commit()
    db.refresh(new_char)
    return {"character": serialize_character(new_char, current_user.id)}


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

    if filename.endswith(".png") or raw_bytes[:8] == b"\x89PNG\r\n\x1a\n":
        raw_card = extract_png_chara_json(raw_bytes)
        if not raw_card:
            raise HTTPException(
                status_code=400,
                detail="该 PNG 图片中未检测到有效的 Character Card V2/V3 元数据块",
            )
        # 将 PNG 原图保存作为角色背景立绘
        settings = get_settings()
        upload_dir = Path(settings.upload_dir)
        upload_dir.mkdir(parents=True, exist_ok=True)
        img_name = f"card_{uuid.uuid4().hex[:14]}.png"
        (upload_dir / img_name).write_bytes(raw_bytes)
        saved_portrait_url = f"/uploads/{img_name}"
    else:
        try:
            decoded = json.loads(raw_bytes.decode("utf-8"))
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

    new_char = Character(
        owner_id=current_user.id,
        name=norm["name"],
        title=norm["title"],
        tagline=norm["tagline"],
        tags_json=json.dumps(norm["tags"], ensure_ascii=False),
        system_persona=norm["system_persona"],
        opening_message=norm["opening_message"],
        portrait_url=saved_portrait_url,
        embedded_lorebook_json=json.dumps(norm["embedded_entries"], ensure_ascii=False),
        raw_card_json=json.dumps(raw_card, ensure_ascii=False),
        is_official=False,
    )
    db.add(new_char)
    db.commit()
    db.refresh(new_char)
    return {"character": serialize_character(new_char, current_user.id)}


@router.delete("/{character_id}")
def delete_character(
    character_id: str,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    char = db.get(Character, character_id)
    if not char:
        raise HTTPException(status_code=404, detail="未找到该角色")
    if char.is_official and not current_user.is_admin:
        raise HTTPException(status_code=403, detail="官方预设酒馆不可删除")
    if not char.is_official and char.owner_id != current_user.id and not current_user.is_admin:
        raise HTTPException(status_code=403, detail="无权删除他人创建的酒馆")

    db.delete(char)
    db.commit()
    return {"ok": True}
