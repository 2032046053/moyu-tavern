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
    normalize_regex_scripts,
    normalize_sampling,
    parse_imported_preset_json,
    parse_imported_regex_json,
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


class ImportRegexRequest(BaseModel):
    rawJson: str
    replace: bool = False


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


@router.post("/{preset_id}/import-regex")
def import_preset_regex(
    preset_id: str,
    req: ImportRegexRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """为指定预设单独导入 SillyTavern 正则 JSON（支持单条 regex-*.json、数组或含正则的预设包）。"""
    entity = db.get(PromptPreset, preset_id)
    if not entity or (not entity.is_official and entity.owner_id != current_user.id):
        raise HTTPException(status_code=404, detail="预设不存在")
    if not req.rawJson or not req.rawJson.strip():
        raise HTTPException(status_code=400, detail="请粘贴或选择有效的正则 JSON 文件")
    try:
        incoming = parse_imported_regex_json(req.rawJson)
    except Exception as exc:
        raise HTTPException(status_code=400, detail=f"正则 JSON 解析失败：{exc}") from exc

    try:
        current_sampling = normalize_sampling(json.loads(entity.sampling_json or "{}"))
    except Exception:
        current_sampling = normalize_sampling({})

    existing = [] if req.replace else normalize_regex_scripts(current_sampling.get("regex_scripts"))
    seen_keys = {(s.get("scriptName", ""), s.get("findRegex", "")) for s in existing}
    merged = list(existing)
    added_count = 0
    for item in incoming:
        key = (item.get("scriptName", ""), item.get("findRegex", ""))
        if key in seen_keys:
            # 同名同规则覆盖为最新导入版本
            merged = [item if (x.get("scriptName", ""), x.get("findRegex", "")) == key else x for x in merged]
        else:
            seen_keys.add(key)
            merged.append(item)
        added_count += 1

    current_sampling["regex_scripts"] = normalize_regex_scripts(merged)

    if entity.is_official:
        cloned = PromptPreset(
            owner_id=current_user.id,
            name=f"{entity.name}（含自定义正则）"[:100],
            description=entity.description or "",
            sampling_json=json.dumps(current_sampling, ensure_ascii=False),
            prompts_json=entity.prompts_json or "[]",
            is_official=False,
        )
        db.add(cloned)
        db.commit()
        db.refresh(cloned)
        return {
            "preset": serialize_preset(cloned),
            "importedCount": added_count,
            "clonedFromOfficial": True,
        }

    entity.sampling_json = json.dumps(current_sampling, ensure_ascii=False)
    entity.updated_at = datetime.now(timezone.utc)
    db.commit()
    db.refresh(entity)
    return {
        "preset": serialize_preset(entity),
        "importedCount": added_count,
        "clonedFromOfficial": False,
    }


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


@router.post("/{preset_id}/import-regex")
def import_preset_regex(
    preset_id: str,
    req: ImportRegexRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """为指定预设单独导入 SillyTavern 正则 JSON（支持单条 regex-*.json、数组或含正则的预设包）。"""
    entity = db.get(PromptPreset, preset_id)
    if not entity or (not entity.is_official and entity.owner_id != current_user.id):
        raise HTTPException(status_code=404, detail="预设不存在")
    if not req.rawJson or not req.rawJson.strip():
        raise HTTPException(status_code=400, detail="请粘贴或选择有效的正则 JSON 文件")
    try:
        incoming = parse_imported_regex_json(req.rawJson)
    except Exception as exc:
        raise HTTPException(status_code=400, detail=f"正则 JSON 解析失败：{exc}") from exc

    try:
        current_sampling = normalize_sampling(json.loads(entity.sampling_json or "{}"))
    except Exception:
        current_sampling = normalize_sampling({})

    existing = [] if req.replace else normalize_regex_scripts(current_sampling.get("regex_scripts"))
    seen_keys = {(s.get("scriptName", ""), s.get("findRegex", "")) for s in existing}
    merged = list(existing)
    added_count = 0
    for item in incoming:
        key = (item.get("scriptName", ""), item.get("findRegex", ""))
        if key in seen_keys:
            # 同名同规则覆盖为最新导入版本
            merged = [item if (x.get("scriptName", ""), x.get("findRegex", "")) == key else x for x in merged]
        else:
            seen_keys.add(key)
            merged.append(item)
        added_count += 1

    current_sampling["regex_scripts"] = normalize_regex_scripts(merged)

    if entity.is_official:
        cloned = PromptPreset(
            owner_id=current_user.id,
            name=f"{entity.name}（含自定义正则）"[:100],
            description=entity.description or "",
            sampling_json=json.dumps(current_sampling, ensure_ascii=False),
            prompts_json=entity.prompts_json or "[]",
            is_official=False,
        )
        db.add(cloned)
        db.commit()
        db.refresh(cloned)
        return {
            "preset": serialize_preset(cloned),
            "importedCount": added_count,
            "clonedFromOfficial": True,
        }

    entity.sampling_json = json.dumps(current_sampling, ensure_ascii=False)
    entity.updated_at = datetime.now(timezone.utc)
    db.commit()
    db.refresh(entity)
    return {
        "preset": serialize_preset(entity),
        "importedCount": added_count,
        "clonedFromOfficial": False,
    }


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
        new_sampling = dict(req.sampling)
        if "regex_scripts" not in new_sampling:  # 前端不认识该字段，保存时不能把导入的正则清掉
            try:
                old = json.loads(entity.sampling_json or "{}").get("regex_scripts")
            except Exception:
                old = None
            if old:
                new_sampling["regex_scripts"] = old
        entity.sampling_json = json.dumps(
            normalize_sampling(new_sampling), ensure_ascii=False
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
