import json
from typing import Any, Dict, List, Optional
from fastapi import APIRouter, Depends, HTTPException
from pydantic import BaseModel, Field
from sqlalchemy import select
from sqlalchemy.orm import Session
from ..core.database import get_db
from ..core.security import get_current_user
from ..models.entities import (
    Character,
    User,
    UserWorldbookDownload,
    WorldbookPackage,
)
from .character_routes import serialize_character

router = APIRouter(prefix="/api/worldbooks", tags=["worldbooks"])


class WorldbookEntryInput(BaseModel):
    id: Optional[str] = None
    title: str = Field(min_length=1, max_length=120)
    keywords: str = "常驻设定"
    content: str = Field(min_length=1)
    isConstant: bool = False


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


def _serialize_worldbook(
    wb: WorldbookPackage,
    owned_ids: set[str],
) -> Dict[str, Any]:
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
        "downloadsCount": wb.downloads_count,
        "bundledCharacter": bundled,
        "isDownloaded": wb.id in owned_ids,
        "isPublished": wb.is_published,
    }


@router.get("")
def list_worldbooks(
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    owned_rows = db.scalars(
        select(UserWorldbookDownload.worldbook_id).where(
            UserWorldbookDownload.user_id == current_user.id
        )
    ).all()
    owned_ids = set(owned_rows)

    books = db.scalars(
        select(WorldbookPackage)
        .where(WorldbookPackage.is_published.is_(True))
        .order_by(WorldbookPackage.created_at.desc())
    ).all()
    return {
        "worldbooks": [_serialize_worldbook(b, owned_ids) for b in books]
    }


@router.post("")
def publish_worldbook(
    req: PublishWorldbookRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    if not req.entries:
        raise HTTPException(status_code=400, detail="世界书至少需要包含 1 条设定词条")

    normalized_entries = [
        {
            "id": e.id or f"entry_{idx + 1}",
            "title": e.title.strip(),
            "keywords": e.keywords.strip() or "常驻设定",
            "content": e.content.strip(),
            "isConstant": e.isConstant or not e.keywords.strip(),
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
                "title": bc.title.strip() or f"{req.title.strip()} · 配套角色",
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
