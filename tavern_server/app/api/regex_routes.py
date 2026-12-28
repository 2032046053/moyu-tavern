"""用户独立正则工坊路由（Regex Workshop API）：
- GET  /api/regex-scripts          查询当前用户的全部正则规则（支持按 characterId 标注生效状态）
- PUT  /api/regex-scripts          保存/更新用户自定义正则规则列表
- POST /api/regex-scripts/import   一键导入 SillyTavern Regex JSON（单条 / 数组 / 预设或角色卡 extensions 包）
- GET  /api/regex-scripts/export   导出标准 SillyTavern 兼容 Regex JSON
- POST /api/regex-scripts/test     展示层 / 提示词层双通道实时正则测试沙盒
"""
from __future__ import annotations

import json
from typing import Any, Dict, List, Literal, Optional

from fastapi import APIRouter, Depends, HTTPException, Query
from fastapi.responses import Response
from pydantic import BaseModel, Field
from sqlalchemy.orm import Session

from ..core.database import get_db
from ..core.security import get_current_user
from ..engine.user_regex import (
    MAX_USER_REGEX_SCRIPTS,
    normalize_user_regex_list,
    normalize_user_regex_script,
    parse_imported_regex_payload,
    test_user_regex_preview,
    validate_regex_pattern,
)
from ..models.entities import User

router = APIRouter(prefix="/api/regex-scripts", tags=["regex-scripts"])


class SaveRegexScriptsRequest(BaseModel):
    scripts: List[Dict[str, Any]] = Field(default_factory=list)


class ImportRegexScriptsRequest(BaseModel):
    content: Any = None
    scope: Literal["global", "character"] = "global"
    characterId: str = ""
    replaceExisting: bool = False


class TestRegexScriptsRequest(BaseModel):
    sampleText: str = ""
    scripts: Optional[List[Dict[str, Any]]] = None
    findRegex: Optional[str] = None
    replaceString: Optional[str] = None
    placement: int = Field(default=2, ge=1, le=5)
    markdownOnly: bool = False
    promptOnly: bool = False
    trimStrings: List[str] = Field(default_factory=list)
    substituteRegex: int = Field(default=0, ge=0, le=2)
    depth: int = Field(default=0, ge=0, le=999)
    charName: str = "角色"
    userName: str = "旅人"
    characterId: str = ""


def _summarize_scripts(scripts: List[Dict[str, Any]], character_id: str = "") -> Dict[str, Any]:
    clean_cid = (character_id or "").strip()
    enabled = [s for s in scripts if not s.get("disabled")]
    active_for_char = [
        s
        for s in enabled
        if (s.get("scope") or "global") == "global"
        or (clean_cid and s.get("characterId") == clean_cid)
    ]
    return {
        "total": len(scripts),
        "enabled": len(enabled),
        "activeForCharacter": len(active_for_char),
        "displayOnlyCount": sum(1 for s in enabled if s.get("markdownOnly")),
        "promptOnlyCount": sum(1 for s in enabled if s.get("promptOnly")),
        "bothLayerCount": sum(
            1 for s in enabled if not s.get("markdownOnly") and not s.get("promptOnly")
        ),
    }


@router.get("")
def list_user_regex_scripts(
    characterId: str = Query(default=""),
    current_user: User = Depends(get_current_user),
):
    scripts = normalize_user_regex_list(getattr(current_user, "regex_scripts_json", "[]"))
    return {
        "scripts": scripts,
        "summary": _summarize_scripts(scripts, characterId),
    }


@router.put("")
def save_user_regex_scripts(
    req: SaveRegexScriptsRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    normalized = normalize_user_regex_list(req.scripts)
    for s in normalized:
        ok, err = validate_regex_pattern(s["findRegex"])
        if not ok:
            raise HTTPException(
                status_code=422,
                detail=f"规则「{s['scriptName']}」{err}",
            )
    current_user.regex_scripts_json = json.dumps(normalized, ensure_ascii=False)
    db.commit()
    return {
        "ok": True,
        "scripts": normalized,
        "summary": _summarize_scripts(normalized),
    }


@router.post("/import")
def import_user_regex_scripts(
    req: ImportRegexScriptsRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    try:
        incoming = parse_imported_regex_payload(
            req.content,
            default_scope=req.scope,
            default_character_id=req.characterId.strip(),
        )
    except Exception as exc:
        raise HTTPException(status_code=422, detail=f"正则 JSON 解析失败：{exc}") from exc

    if not incoming:
        raise HTTPException(
            status_code=422,
            detail="未识别到有效的 SillyTavern 正则规则（需包含 findRegex 字段）",
        )

    valid_incoming: List[Dict[str, Any]] = []
    skipped_invalid = 0
    for item in incoming:
        ok, _err = validate_regex_pattern(item["findRegex"])
        if ok:
            valid_incoming.append(item)
        else:
            skipped_invalid += 1

    if not valid_incoming:
        raise HTTPException(
            status_code=422,
            detail="导入的正则规则均存在语法错误，请检查正则表达式",
        )

    existing = (
        []
        if req.replaceExisting
        else normalize_user_regex_list(getattr(current_user, "regex_scripts_json", "[]"))
    )
    seen_keys = {
        (s["scriptName"], s["findRegex"], s.get("scope", "global"), s.get("characterId", ""))
        for s in existing
    }
    added = 0
    for item in valid_incoming:
        dedup_key = (
            item["scriptName"],
            item["findRegex"],
            item.get("scope", "global"),
            item.get("characterId", ""),
        )
        if dedup_key in seen_keys:
            continue
        if len(existing) >= MAX_USER_REGEX_SCRIPTS:
            break
        seen_keys.add(dedup_key)
        existing.append(item)
        added += 1

    current_user.regex_scripts_json = json.dumps(existing, ensure_ascii=False)
    db.commit()
    return {
        "ok": True,
        "importedCount": added,
        "skippedDuplicates": max(0, len(valid_incoming) - added),
        "skippedInvalid": skipped_invalid,
        "scripts": existing,
        "summary": _summarize_scripts(existing, req.characterId),
    }


@router.get("/export")
def export_user_regex_scripts(
    scope: Literal["all", "global", "character"] = "all",
    characterId: str = Query(default=""),
    current_user: User = Depends(get_current_user),
):
    all_scripts = normalize_user_regex_list(getattr(current_user, "regex_scripts_json", "[]"))
    clean_cid = characterId.strip()
    selected = []
    for s in all_scripts:
        if scope == "global" and (s.get("scope") or "global") != "global":
            continue
        if scope == "character" and (
            (s.get("scope") or "global") != "character"
            or (clean_cid and s.get("characterId") != clean_cid)
        ):
            continue
        selected.append(s)

    payload = {
        "format": "moyu_tavern_regex_v1",
        "regex_scripts": selected,
    }
    return Response(
        json.dumps(payload, ensure_ascii=False, indent=2),
        media_type="application/json",
        headers={"Content-Disposition": 'attachment; filename="moyu-regex-scripts.json"'},
    )


@router.post("/test")
def test_user_regex_scripts(
    req: TestRegexScriptsRequest,
    current_user: User = Depends(get_current_user),
):
    if req.findRegex is not None:
        ok, err = validate_regex_pattern(req.findRegex)
        if not ok:
            return {
                "validRegex": False,
                "error": err,
                "before": req.sampleText,
                "displayAfter": req.sampleText,
                "promptAfter": req.sampleText,
                "changedDisplay": False,
                "changedPrompt": False,
            }
        single = normalize_user_regex_script(
            {
                "id": "preview_single",
                "scriptName": "测试规则",
                "findRegex": req.findRegex,
                "replaceString": req.replaceString or "",
                "placement": [req.placement],
                "markdownOnly": req.markdownOnly,
                "promptOnly": req.promptOnly,
                "trimStrings": req.trimStrings,
                "substituteRegex": req.substituteRegex,
                "disabled": False,
            }
        )
        scripts = [single] if single else []
    elif req.scripts is not None:
        scripts = normalize_user_regex_list(req.scripts)
        for s in scripts:
            ok, err = validate_regex_pattern(s["findRegex"])
            if not ok:
                return {
                    "validRegex": False,
                    "error": f"规则「{s['scriptName']}」{err}",
                    "before": req.sampleText,
                    "displayAfter": req.sampleText,
                    "promptAfter": req.sampleText,
                    "changedDisplay": False,
                    "changedPrompt": False,
                }
    else:
        raw_saved = normalize_user_regex_list(getattr(current_user, "regex_scripts_json", "[]"))
        clean_cid = req.characterId.strip()
        scripts = [
            s
            for s in raw_saved
            if not s.get("disabled")
            and (
                (s.get("scope") or "global") == "global"
                or (clean_cid and s.get("characterId") == clean_cid)
            )
        ]

    result = test_user_regex_preview(
        sample_text=req.sampleText,
        scripts=scripts,
        placement=req.placement,
        depth=req.depth,
        char_name=req.charName or "角色",
        user_name=req.userName or "旅人",
    )
    return {
        "validRegex": True,
        "error": "",
        **result,
    }
