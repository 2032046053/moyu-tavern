from datetime import datetime, timezone
import json
from typing import Any, Dict, List, Optional
from fastapi import APIRouter, Depends, HTTPException
from pydantic import BaseModel
from sqlalchemy import or_, select
from sqlalchemy.orm import Session
from ..core.database import get_db
from ..core.security import get_current_user
from ..engine.preset_engine import (
    normalize_prompts,
    normalize_sampling,
    parse_imported_preset_json,
)
from ..models.entities import PromptPreset, User

router = APIRouter(prefix="/api/presets", tags=["presets"])


class CreatePresetRequest(BaseModel):
    name: str
    description: str = ""
    sampling: Optional[Dict[str, Any]] = None
    prompts: Optional[List[Dict[str, Any]]] = None
    cloneFromId: Optional[str] = None


class UpdatePresetRequest(BaseModel):
    name: Optional[str] = None
    description: Optional[str] = None
    sampling: Optional[Dict[str, Any]] = None
    prompts: Optional[List[Dict[str, Any]]] = None


class ImportPresetRequest(BaseModel):
    rawJson: str
    name: Optional[str] = None


def serialize_preset(p: PromptPreset) -> Dict[str, Any]:
    try:
        sampling = normalize_sampling(json.loads(p.sampling_json or "{}"))
    except Exception:
        sampling = normalize_sampling({})
    try:
        prompts = normalize_prompts(json.loads(p.prompts_json or "[]"))
    except Exception:
        prompts = normalize_prompts([])

    return {
        "id": p.id,
        "ownerId": p.owner_id,
        "name": p.name,
        "description": p.description or "",
        "isOfficial": bool(p.is_official),
        "sampling": sampling,
        "prompts": prompts,
        "updatedAt": (p.updated_at or p.created_at).isoformat(),
    }


@router.get("")
def list_presets(
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    rows = db.scalars(
        select(PromptPreset)
        .where(
            or_(
                PromptPreset.is_official.is_(True),
                PromptPreset.owner_id == current_user.id,
            )
        )
        .order_by(PromptPreset.is_official.desc(), PromptPreset.updated_at.desc())
    ).all()
    return {"presets": [serialize_preset(p) for p in rows]}


@router.post("")
def create_preset(
    req: CreatePresetRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    name = req.name.strip()
    if not name:
        raise HTTPException(status_code=400, detail="预设名称不能为空")

    sampling = req.sampling
    prompts = req.prompts
    description = req.description.strip()

    if req.cloneFromId:
        src = db.get(PromptPreset, req.cloneFromId)
        if src and (src.is_official or src.owner_id == current_user.id):
            if sampling is None:
                sampling = json.loads(src.sampling_json or "{}")
            if prompts is None:
                prompts = json.loads(src.prompts_json or "[]")
            if not description:
                description = src.description or ""

    norm_sampling = normalize_sampling(sampling)
    norm_prompts = normalize_prompts(prompts)

    entity = PromptPreset(
        owner_id=current_user.id,
        name=name[:100],
        description=description[:400],
        sampling_json=json.dumps(norm_sampling, ensure_ascii=False),
        prompts_json=json.dumps(norm_prompts, ensure_ascii=False),
        is_official=False,
    )
    db.add(entity)
    db.commit()
    db.refresh(entity)
    return {"preset": serialize_preset(entity)}


@router.post("/import")
def import_preset(
    req: ImportPresetRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    if not req.rawJson or not req.rawJson.strip():
        raise HTTPException(status_code=400, detail="请粘贴或选择有效的预设 JSON 文件")
    try:
        parsed_name, desc, sampling, prompts = parse_imported_preset_json(
            req.rawJson,
            fallback_name=(req.name or "导入的酒馆预设").strip() or "导入的酒馆预设",
        )
    except Exception as exc:
        raise HTTPException(status_code=400, detail=f"预设 JSON 解析失败：{exc}") from exc

    final_name = (req.name or "").strip() or parsed_name
    entity = PromptPreset(
        owner_id=current_user.id,
        name=final_name[:100],
        description=desc[:400],
        sampling_json=json.dumps(sampling, ensure_ascii=False),
        prompts_json=json.dumps(prompts, ensure_ascii=False),
        is_official=False,
    )
    db.add(entity)
    db.commit()
    db.refresh(entity)
    return {"preset": serialize_preset(entity)}


@router.patch("/{preset_id}")
def update_preset(
    preset_id: str,
    req: UpdatePresetRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    entity = db.get(PromptPreset, preset_id)
    if not entity:
        raise HTTPException(status_code=404, detail="预设不存在")

    # 官方预设不可直接覆盖，自动另存为当前用户的个人副本
    if entity.is_official:
        new_name = (req.name or f"{entity.name}（我的定制）").strip()[:100]
        new_desc = (
            req.description.strip()
            if req.description is not None
            else (entity.description or "")
        )[:400]
        new_sampling = (
            normalize_sampling(req.sampling)
            if req.sampling is not None
            else normalize_sampling(json.loads(entity.sampling_json or "{}"))
        )
        new_prompts = (
            normalize_prompts(req.prompts)
            if req.prompts is not None
            else normalize_prompts(json.loads(entity.prompts_json or "[]"))
        )
        cloned = PromptPreset(
            owner_id=current_user.id,
            name=new_name,
            description=new_desc,
            sampling_json=json.dumps(new_sampling, ensure_ascii=False),
            prompts_json=json.dumps(new_prompts, ensure_ascii=False),
            is_official=False,
        )
        db.add(cloned)
        db.commit()
        db.refresh(cloned)
        return {"preset": serialize_preset(cloned), "clonedFromOfficial": True}

    if entity.owner_id != current_user.id:
        raise HTTPException(status_code=403, detail="无权修改他人预设")

    if req.name is not None and req.name.strip():
        entity.name = req.name.strip()[:100]
    if req.description is not None:
        entity.description = req.description.strip()[:400]
    if req.sampling is not None:
        entity.sampling_json = json.dumps(
            normalize_sampling(req.sampling), ensure_ascii=False
        )
    if req.prompts is not None:
        entity.prompts_json = json.dumps(
            normalize_prompts(req.prompts), ensure_ascii=False
        )
    entity.updated_at = datetime.now(timezone.utc)
    db.commit()
    db.refresh(entity)
    return {"preset": serialize_preset(entity), "clonedFromOfficial": False}


@router.delete("/{preset_id}")
def delete_preset(
    preset_id: str,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    entity = db.get(PromptPreset, preset_id)
    if not entity:
        raise HTTPException(status_code=404, detail="预设不存在")
    if entity.is_official:
        raise HTTPException(status_code=400, detail="官方内置预设不可删除")
    if entity.owner_id != current_user.id:
        raise HTTPException(status_code=403, detail="无权删除他人预设")

    db.delete(entity)
    db.commit()
    return {"ok": True}


@router.get("/{preset_id}/export")
def export_preset(
    preset_id: str,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    entity = db.get(PromptPreset, preset_id)
    if not entity or (not entity.is_official and entity.owner_id != current_user.id):
        raise HTTPException(status_code=404, detail="预设不存在")
    ser = serialize_preset(entity)
    export_obj = {
        "preset_name": ser["name"],
        "description": ser["description"],
        "sampling": ser["sampling"],
        "prompts": ser["prompts"],
    }
    return {"exportJson": json.dumps(export_obj, ensure_ascii=False, indent=2)}
