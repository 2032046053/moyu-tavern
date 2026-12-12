"""墨屿酒馆 · 角色情感语音演绎 (TTS) API 路由。"""

from __future__ import annotations

import json
import re
from typing import Any, Dict, List, Optional
import uuid
from fastapi import APIRouter, Depends, HTTPException
from fastapi.responses import FileResponse
from pydantic import BaseModel, Field
from sqlalchemy import select
from sqlalchemy.orm import Session

from ..core.database import get_db
from ..core.security import get_current_user
from ..models.entities import Character, ChatSession, SiteSetting, User
from ..services.upstream_models import query_upstream_models
from ..services.tts_service import (
    VOICE_PRESET_MAP,
    VOICE_PRESETS,
    get_tts_cache_dir,
    list_voice_presets,
    mask_tts_config_for_client,
    normalize_tts_provider_config,
    normalize_voice_config,
    resolve_effective_tts_config,
    synthesize_character_speech,
)

router = APIRouter(prefix="/api/tts", tags=["tts"])

OFFICIAL_TTS_SETTING_KEY = "official_tts_config"
_SAFE_AUDIO_FILENAME_RE = re.compile(r"^[a-f0-9]{16,64}\.(mp3|wav)$")


def get_official_tts_config(db: Session) -> Dict[str, Any]:
    row = db.get(SiteSetting, OFFICIAL_TTS_SETTING_KEY)
    if row and row.value_json:
        try:
            parsed = json.loads(row.value_json)
            if isinstance(parsed, dict):
                return normalize_tts_provider_config(parsed)
        except Exception:
            pass
    return normalize_tts_provider_config({"provider": "edge", "fallbackToEdge": True})


_TTS_MODEL_HINT_KEYWORDS = (
    "tts", "speech", "audio", "voice", "cosyvoice", "minimax", "fish",
    "kokoro", "chattts", "f5", "gpt-sovits", "sovits", "vits", "whisper",
)

_PROVIDER_SUGGESTED_TTS_MODELS: Dict[str, List[Dict[str, Any]]] = {
    "gemini": [
        {"id": "gemini-3.8-flash-tts", "label": "Gemini 3.8 Flash TTS（旗舰情感演艺）", "recommended": True},
        {"id": "gemini-3.8-flash-lite-tts", "label": "Gemini 3.8 Flash Lite TTS（高性价比快响应）", "recommended": True},
        {"id": "gemini-2.5-flash-preview-tts", "label": "Gemini 2.5 Flash Preview TTS", "recommended": True},
        {"id": "gemini-2.5-pro-preview-tts", "label": "Gemini 2.5 Pro Preview TTS", "recommended": True},
    ],
    "openai": [
        {"id": "gpt-4o-mini-tts", "label": "OpenAI gpt-4o-mini-tts（情感指令推荐）", "recommended": True},
        {"id": "tts-1-hd", "label": "OpenAI tts-1-hd（高清音质）", "recommended": True},
        {"id": "tts-1", "label": "OpenAI tts-1（标准低延迟）", "recommended": True},
        {"id": "FunAudioLLM/CosyVoice2-0.5B", "label": "硅基流动 CosyVoice2-0.5B（超自然中文）", "recommended": True},
    ],
    "fish": [
        {"id": "speech-1.6", "label": "Fish Audio speech-1.6（最新二次元声优级）", "recommended": True},
        {"id": "speech-1.5", "label": "Fish Audio speech-1.5（稳定细腻）", "recommended": True},
        {"id": "s1", "label": "Fish Audio S1（强情感表现）", "recommended": True},
    ],
}


def _normalize_saved_tts_item(raw: Dict[str, Any]) -> Optional[Dict[str, Any]]:
    norm = normalize_tts_provider_config(raw)
    model_id = (norm.get("model") or "").strip()
    if norm["provider"] == "edge":
        model_id = model_id or "edge-neural"
    if not model_id:
        return None
    item_id = str(raw.get("id") or "").strip() or f"ut_{uuid.uuid4().hex[:10]}"
    label = str(raw.get("label") or model_id).strip()[:120] or model_id
    return {
        "id": item_id,
        "label": label,
        "provider": norm["provider"],
        "baseUrl": norm["baseUrl"],
        "apiKey": norm["apiKey"],
        "model": model_id,
        "defaultVoice": norm["defaultVoice"],
        "fallbackToEdge": norm["fallbackToEdge"],
        "enabled": bool(raw.get("enabled", True)),
    }


BUILTIN_EDGE_TTS_ID = "__edge_free__"
BUILTIN_OFFICIAL_TTS_ID = "__official_default__"


def _load_user_tts_store(user: User) -> Dict[str, Any]:
    """加载用户配音配置与独立保存的多个个人配音模型（100% 向下兼容旧版单条配置，并支持显式切回免费微软/全局官方兜底）。"""
    raw_str = getattr(user, "custom_tts_config_json", "") or "{}"
    parsed: Dict[str, Any] = {}
    try:
        obj = json.loads(raw_str)
        if isinstance(obj, dict):
            parsed = obj
    except Exception:
        parsed = {}

    saved_models: List[Dict[str, Any]] = []
    raw_list = parsed.get("savedModels")
    if isinstance(raw_list, list):
        for entry in raw_list:
            if isinstance(entry, dict):
                norm_item = _normalize_saved_tts_item(entry)
                if norm_item is not None:
                    saved_models.append(norm_item)

    active_id = str(parsed.get("activeModelId") or "").strip()
    legacy_norm = normalize_tts_provider_config(parsed)
    legacy_enabled = bool(parsed.get("enabled", False))

    # 老数据兼容：若没有 savedModels 但之前开启过私有 TTS（或填了 API Key），自动投影为 1 条记录
    if (
        not saved_models
        and active_id not in (BUILTIN_EDGE_TTS_ID, BUILTIN_OFFICIAL_TTS_ID)
        and (legacy_enabled or legacy_norm.get("apiKey"))
    ):
        if legacy_norm["provider"] != "edge" or legacy_enabled:
            migrated = _normalize_saved_tts_item(
                {
                    **legacy_norm,
                    "id": f"ut_legacy_{user.id[-6:]}",
                    "label": legacy_norm.get("model") or legacy_norm["provider"],
                    "enabled": legacy_enabled,
                }
            )
            if migrated is not None:
                saved_models.append(migrated)
                if legacy_enabled:
                    active_id = migrated["id"]

    enabled_models = [x for x in saved_models if x.get("enabled", True)]
    if active_id in (BUILTIN_EDGE_TTS_ID, BUILTIN_OFFICIAL_TTS_ID):
        # 尊重用户显式切换到的内置免费微软神经语音或站长官方兜底，不自动抢回个人模型
        active_item = None
    else:
        active_item = next((x for x in enabled_models if x["id"] == active_id), None)
        if active_item is None and enabled_models:
            active_item = enabled_models[0]
            active_id = active_item["id"]
        elif active_item is None:
            active_id = ""

    return {
        "savedModels": saved_models,
        "activeModelId": active_id,
        "activeItem": active_item,
        "legacyEnabled": legacy_enabled,
        "legacyNorm": legacy_norm,
    }


def _persist_user_tts_store(
    user: User,
    saved_models: List[Dict[str, Any]],
    *,
    preferred_active_id: Optional[str] = None,
) -> Dict[str, Any]:
    trimmed = saved_models[:80]
    enabled_models = [x for x in trimmed if x.get("enabled", True)]

    if preferred_active_id == BUILTIN_EDGE_TTS_ID:
        payload = {
            "enabled": True,
            "provider": "edge",
            "baseUrl": "",
            "apiKey": "",
            "model": "edge-neural",
            "defaultVoice": "",
            "fallbackToEdge": True,
            "activeModelId": BUILTIN_EDGE_TTS_ID,
            "savedModels": trimmed,
        }
        user.custom_tts_config_json = json.dumps(payload, ensure_ascii=False)
        return _load_user_tts_store(user)

    if preferred_active_id == BUILTIN_OFFICIAL_TTS_ID:
        payload = {
            "enabled": False,
            "provider": "edge",
            "baseUrl": "",
            "apiKey": "",
            "model": "",
            "defaultVoice": "",
            "fallbackToEdge": True,
            "activeModelId": BUILTIN_OFFICIAL_TTS_ID,
            "savedModels": trimmed,
        }
        user.custom_tts_config_json = json.dumps(payload, ensure_ascii=False)
        return _load_user_tts_store(user)

    active_item = (
        next((x for x in enabled_models if x["id"] == preferred_active_id), None)
        if preferred_active_id
        else None
    )
    if active_item is None and enabled_models:
        active_item = enabled_models[0]
    active_id = active_item["id"] if active_item is not None else ""

    if active_item is not None:
        payload = {
            "enabled": True,
            "provider": active_item["provider"],
            "baseUrl": active_item["baseUrl"],
            "apiKey": active_item["apiKey"],
            "model": active_item["model"],
            "defaultVoice": active_item["defaultVoice"],
            "fallbackToEdge": active_item["fallbackToEdge"],
            "activeModelId": active_id,
            "savedModels": trimmed,
        }
    else:
        payload = {
            "enabled": False,
            "provider": "edge",
            "baseUrl": "",
            "apiKey": "",
            "model": "",
            "defaultVoice": "",
            "fallbackToEdge": True,
            "activeModelId": "",
            "savedModels": trimmed,
        }
    user.custom_tts_config_json = json.dumps(payload, ensure_ascii=False)
    return _load_user_tts_store(user)


def _get_user_tts_config(user: User) -> Dict[str, Any]:
    store = _load_user_tts_store(user)
    if store["activeModelId"] == BUILTIN_EDGE_TTS_ID:
        forced_edge = normalize_tts_provider_config(
            {"provider": "edge", "model": "edge-neural", "fallbackToEdge": True}
        )
        forced_edge["enabled"] = True
        return forced_edge
    active_item = store["activeItem"]
    if active_item is not None:
        norm = normalize_tts_provider_config(active_item)
        norm["enabled"] = True
        return norm
    base = normalize_tts_provider_config({"provider": "edge"})
    base["enabled"] = False
    return base


def _serialize_tts_status_payload(db: Session, user: User) -> Dict[str, Any]:
    official_cfg = get_official_tts_config(db)
    store = _load_user_tts_store(user)
    user_cfg = _get_user_tts_config(user)
    effective_cfg, source = resolve_effective_tts_config(official_cfg, user_cfg)
    if store["activeModelId"] == BUILTIN_EDGE_TTS_ID and effective_cfg["provider"] == "edge":
        source = "edge_free"
    masked_user = mask_tts_config_for_client(user_cfg)
    masked_user["enabled"] = bool(user_cfg.get("enabled", False))
    active_id = store["activeModelId"]
    masked_saved = []
    for item in store["savedModels"]:
        m = mask_tts_config_for_client(item)
        m["id"] = item["id"]
        m["label"] = item["label"]
        m["enabled"] = bool(item.get("enabled", True))
        m["isActive"] = bool(item.get("enabled", True) and item["id"] == active_id)
        masked_saved.append(m)

    builtin_models: List[Dict[str, Any]] = [
        {
            "id": BUILTIN_EDGE_TTS_ID,
            "target": "edge",
            "label": "微软神经语音（免费永久兜底）",
            "provider": "edge",
            "model": "edge-neural",
            "badge": "免费永久兜底",
            "description": "免 Key 开箱即用，支持 10 套二次元男女声线，个人配音 Key 失效时可一键切回保底",
            "isActive": effective_cfg["provider"] == "edge",
        }
    ]
    if official_cfg.get("provider") != "edge" and official_cfg.get("apiKey"):
        builtin_models.insert(
            0,
            {
                "id": BUILTIN_OFFICIAL_TTS_ID,
                "target": "official",
                "label": "站长全局配音引擎（官方兜底）",
                "provider": official_cfg["provider"],
                "model": official_cfg.get("model") or official_cfg["provider"],
                "badge": "全局官方兜底",
                "description": "站长后台全局配置的情感演艺配音模型，所有人永久可用",
                "isActive": (
                    source == "official" and effective_cfg["provider"] != "edge"
                ),
            },
        )

    return {
        "presets": list_voice_presets(),
        "activeProvider": effective_cfg["provider"],
        "activeModel": effective_cfg.get("model") or "edge-neural",
        "configSource": source,
        "officialProvider": official_cfg["provider"],
        "userConfig": masked_user,
        "savedTtsModels": masked_saved,
        "builtinTtsModels": builtin_models,
        "activeTtsModelId": active_id,
    }


def _load_character_effective_voice(
    db: Session,
    user: User,
    char: Optional[Character],
    override: Optional[Dict[str, Any]] = None,
) -> Dict[str, Any]:
    merged: Dict[str, Any] = {}
    name = ""
    title = ""
    persona = ""
    tags = []
    if char is not None:
        name = char.name or ""
        title = char.title or ""
        persona = char.system_persona or ""
        try:
            tags = json.loads(char.tags_json or "[]")
        except Exception:
            tags = []
        try:
            c_raw = json.loads(getattr(char, "voice_config_json", "") or "{}")
            if isinstance(c_raw, dict):
                merged.update(c_raw)
        except Exception:
            pass
        # 若该用户在当前角色会话中单独覆盖过声线（例如给官方角色换声线），优先叠加
        session = db.scalar(
            select(ChatSession).where(
                ChatSession.user_id == user.id,
                ChatSession.character_id == char.id,
            )
        )
        if session is not None:
            try:
                s_raw = json.loads(getattr(session, "voice_override_json", "") or "{}")
                if isinstance(s_raw, dict):
                    merged.update({k: v for k, v in s_raw.items() if v is not None})
            except Exception:
                pass
    if isinstance(override, dict):
        merged.update({k: v for k, v in override.items() if v is not None})
    return normalize_voice_config(
        merged,
        name=name,
        title=title,
        tags=tags if isinstance(tags, list) else [],
        persona=persona,
    )


# ───────────────────────── 请求体定义 ─────────────────────────


class SynthesizeSpeechRequest(BaseModel):
    text: str = Field(min_length=1, max_length=12000)
    characterId: Optional[str] = None
    characterName: Optional[str] = None
    characterPersona: Optional[str] = None
    travelerName: Optional[str] = None
    mode: Optional[str] = None  # "dialogue_only" | "full_story"
    voiceConfig: Optional[Dict[str, Any]] = None


class AuditionVoiceRequest(BaseModel):
    voicePresetId: str = "sakura_genki"
    customVoiceId: str = ""
    actingStyle: str = ""
    speed: float = Field(default=1.0, ge=0.75, le=1.35)
    sampleText: Optional[str] = None


class UpdateCharacterVoiceRequest(BaseModel):
    voicePresetId: str = "sakura_genki"
    travelerVoicePresetId: str = ""
    customVoiceId: str = ""
    actingStyle: str = ""
    readMode: str = "dialogue_only"
    speed: float = Field(default=1.0, ge=0.75, le=1.35)


class UpdateUserTtsConfigRequest(BaseModel):
    enabled: bool = False
    provider: str = "edge"
    baseUrl: str = ""
    apiKey: str = ""  # 留空保留原有密钥
    model: str = ""
    defaultVoice: str = ""
    fallbackToEdge: bool = True


class QueryUserTtsModelsRequest(BaseModel):
    provider: str = "openai"
    baseUrl: str = ""
    apiKey: str = ""


class SavedTtsModelInput(BaseModel):
    id: str = Field(min_length=1, max_length=160)
    label: str = ""
    defaultVoice: str = ""


class BatchSaveUserTtsModelsRequest(BaseModel):
    provider: str = "openai"
    baseUrl: str = ""
    apiKey: str = ""
    defaultVoice: str = ""
    fallbackToEdge: bool = True
    models: List[SavedTtsModelInput] = Field(min_length=1, max_length=60)
    activateFirst: bool = True


class UpdateSavedTtsModelRequest(BaseModel):
    enabled: Optional[bool] = None
    activate: Optional[bool] = None
    label: Optional[str] = None
    defaultVoice: Optional[str] = None


# ───────────────────────── 路由实现 ─────────────────────────


@router.get("/presets")
def get_tts_presets_and_status(
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """获取全量二次元声线原型目录、当前生效 TTS 引擎与用户已保存的个人配音模型库。"""
    return _serialize_tts_status_payload(db, current_user)


@router.post("/user-models/query")
async def query_user_tts_models(
    req: QueryUserTtsModelsRequest,
    current_user: User = Depends(get_current_user),
):
    """根据用户填写的配音渠道与 API Key 查询可用配音模型列表（优先置顶语音/TTS模型，并附推荐预设）。"""
    provider = (req.provider or "openai").strip().lower()
    store = _load_user_tts_store(current_user)
    fallback_cfg = _get_user_tts_config(current_user)
    norm = normalize_tts_provider_config(
        {
            "provider": provider,
            "baseUrl": req.baseUrl.strip() or fallback_cfg.get("baseUrl", ""),
            "apiKey": req.apiKey.strip() or fallback_cfg.get("apiKey", ""),
        }
    )
    api_key = norm["apiKey"]
    base_url = norm["baseUrl"]
    if not api_key:
        same_p = next(
            (x for x in store["savedModels"] if x["provider"] == provider and x.get("apiKey")),
            None,
        )
        if same_p:
            api_key = same_p["apiKey"]

    suggested = [dict(x) for x in _PROVIDER_SUGGESTED_TTS_MODELS.get(provider, [])]
    if provider == "fish":
        return {
            "provider": provider,
            "baseUrl": base_url,
            "models": suggested,
            "notice": "已列出 Fish Audio 官方精选语音引擎模型，您也可手动添加任意模型或音色 ID。",
        }

    if not base_url:
        raise HTTPException(status_code=400, detail="请先填写配音接口地址 (Base URL)")

    try:
        res = await query_upstream_models(base_url, api_key, require_non_empty=False)
        raw_models = res.get("models") or []
        resolved_base = res.get("baseUrl") or base_url
        out: List[Dict[str, Any]] = []
        seen = set()
        for m in raw_models:
            mid = str(m.get("id") or "").strip()
            if not mid or mid in seen:
                continue
            seen.add(mid)
            low = mid.lower()
            is_tts_like = any(k in low for k in _TTS_MODEL_HINT_KEYWORDS)
            out.append(
                {
                    "id": mid,
                    "label": mid,
                    "recommended": is_tts_like,
                }
            )
        # 语音相关模型优先排在前面，方便勾选
        out.sort(key=lambda x: (not x["recommended"], x["id"].lower()))
        if not out:
            return {
                "provider": provider,
                "baseUrl": resolved_base,
                "models": suggested,
                "notice": "上游未返回模型清单，已提供该渠道常用配音模型供直接勾选。",
            }
        return {
            "provider": provider,
            "baseUrl": resolved_base,
            "models": out[:200],
            "notice": "",
        }
    except HTTPException as exc:
        # 遇到不支持 /models 查询的专用 TTS 网关时，给出预设模型兜底而不阻断玩家保存
        if suggested and api_key:
            return {
                "provider": provider,
                "baseUrl": base_url,
                "models": suggested,
                "notice": f"该网关暂不支持自动枚举模型（{exc.detail}），已为您列出常用配音模型，您也可手动输入任意模型名保存。",
            }
        raise


@router.post("/user-models/batch")
def batch_save_user_tts_models(
    req: BatchSaveUserTtsModelsRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """从一个配音 Key 下勾选 1 个或多个喜欢的配音模型批量保存（默认启用，独立管理）。"""
    store = _load_user_tts_store(current_user)
    saved_models = list(store["savedModels"])
    provider = (req.provider or "openai").strip().lower()
    prev_cfg = _get_user_tts_config(current_user)
    api_key = req.apiKey.strip() or prev_cfg.get("apiKey", "")
    if not api_key and provider != "edge":
        same_p = next(
            (x for x in saved_models if x["provider"] == provider and x.get("apiKey")),
            None,
        )
        if same_p:
            api_key = same_p["apiKey"]
    norm_base = normalize_tts_provider_config(
        {
            "provider": provider,
            "baseUrl": req.baseUrl.strip() or prev_cfg.get("baseUrl", ""),
            "apiKey": api_key,
            "defaultVoice": req.defaultVoice,
            "fallbackToEdge": req.fallbackToEdge,
        }
    )
    if norm_base["provider"] != "edge" and not norm_base["apiKey"]:
        raise HTTPException(status_code=400, detail="请先填写该配音渠道对应的 API Key")

    first_id: Optional[str] = None
    added_count = 0
    updated_count = 0
    for item in req.models:
        model_id = item.id.strip()
        if not model_id:
            continue
        label = (item.label or "").strip()[:120] or model_id
        voice_id = (item.defaultVoice or req.defaultVoice or "").strip()
        existing = next(
            (
                x
                for x in saved_models
                if x["provider"] == norm_base["provider"]
                and x["baseUrl"] == norm_base["baseUrl"]
                and x["model"] == model_id
            ),
            None,
        )
        if existing is not None:
            existing["apiKey"] = norm_base["apiKey"]
            existing["label"] = label
            existing["defaultVoice"] = voice_id
            existing["fallbackToEdge"] = norm_base["fallbackToEdge"]
            existing["enabled"] = True
            if first_id is None:
                first_id = existing["id"]
            updated_count += 1
        else:
            new_id = f"ut_{uuid.uuid4().hex[:10]}"
            saved_models.append(
                {
                    "id": new_id,
                    "label": label,
                    "provider": norm_base["provider"],
                    "baseUrl": norm_base["baseUrl"],
                    "apiKey": norm_base["apiKey"],
                    "model": model_id,
                    "defaultVoice": voice_id,
                    "fallbackToEdge": norm_base["fallbackToEdge"],
                    "enabled": True,
                }
            )
            if first_id is None:
                first_id = new_id
            added_count += 1

    saved_count = added_count + updated_count
    if saved_count == 0:
        raise HTTPException(status_code=400, detail="请至少勾选 1 个配音模型后再保存")

    preferred = first_id if (req.activateFirst or not store["activeModelId"]) else store["activeModelId"]
    _persist_user_tts_store(current_user, saved_models, preferred_active_id=preferred)
    db.commit()
    db.refresh(current_user)
    payload = _serialize_tts_status_payload(db, current_user)
    payload["addedCount"] = added_count
    payload["updatedCount"] = updated_count
    payload["savedCount"] = saved_count
    return payload


class UseBuiltinTtsModelRequest(BaseModel):
    target: str = Field(default="edge", pattern="^(edge|official)$")


@router.post("/user-models/use-builtin")
def use_builtin_tts_model(
    req: UseBuiltinTtsModelRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """一键切换回内置免费微软神经语音或站长官方全局配音引擎（完整保留玩家已保存的个人配音模型）。"""
    store = _load_user_tts_store(current_user)
    preferred = (
        BUILTIN_OFFICIAL_TTS_ID
        if req.target == "official"
        else BUILTIN_EDGE_TTS_ID
    )
    _persist_user_tts_store(
        current_user,
        list(store["savedModels"]),
        preferred_active_id=preferred,
    )
    db.commit()
    db.refresh(current_user)
    return _serialize_tts_status_payload(db, current_user)


@router.patch("/user-models/{item_id}")
def update_saved_tts_model(
    item_id: str,
    req: UpdateSavedTtsModelRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """单独启用/关闭、编辑或一键激活某条已保存的个人配音模型。"""
    store = _load_user_tts_store(current_user)
    saved_models = list(store["savedModels"])
    target = next((x for x in saved_models if x["id"] == item_id), None)
    if target is None:
        raise HTTPException(status_code=404, detail="未找到该已保存配音模型")

    if req.label is not None and req.label.strip():
        target["label"] = req.label.strip()[:120]
    if req.defaultVoice is not None:
        target["defaultVoice"] = req.defaultVoice.strip()[:160]
    if req.enabled is not None:
        target["enabled"] = bool(req.enabled)

    preferred = store["activeModelId"]
    if req.activate:
        target["enabled"] = True
        preferred = target["id"]

    _persist_user_tts_store(current_user, saved_models, preferred_active_id=preferred)
    db.commit()
    db.refresh(current_user)
    return _serialize_tts_status_payload(db, current_user)


@router.delete("/user-models/{item_id}")
def delete_saved_tts_model(
    item_id: str,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """删除某条已保存的个人配音模型（全部删除或停用后自动回退站长官方/免费保底语音）。"""
    store = _load_user_tts_store(current_user)
    saved_models = list(store["savedModels"])
    remaining = [x for x in saved_models if x["id"] != item_id]
    if len(remaining) == len(saved_models):
        raise HTTPException(status_code=404, detail="未找到该已保存配音模型")

    _persist_user_tts_store(
        current_user,
        remaining,
        preferred_active_id=store["activeModelId"],
    )
    db.commit()
    db.refresh(current_user)
    return _serialize_tts_status_payload(db, current_user)


@router.put("/user-config")
def update_user_tts_config(
    req: UpdateUserTtsConfigRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """兼容接口：保存玩家个人私有 TTS 单条渠道配置（同步写入已保存配音模型库）。"""
    store = _load_user_tts_store(current_user)
    saved_models = list(store["savedModels"])
    prev = _get_user_tts_config(current_user)
    final_key = req.apiKey.strip() if req.apiKey.strip() else prev.get("apiKey", "")
    normalized = normalize_tts_provider_config(
        {
            "provider": req.provider,
            "baseUrl": req.baseUrl,
            "apiKey": final_key,
            "model": req.model,
            "defaultVoice": req.defaultVoice,
            "fallbackToEdge": req.fallbackToEdge,
        }
    )
    if not req.enabled:
        for item in saved_models:
            item["enabled"] = False
        _persist_user_tts_store(current_user, saved_models, preferred_active_id="")
    else:
        entry = _normalize_saved_tts_item({**normalized, "enabled": True})
        preferred = store["activeModelId"]
        if entry is not None:
            existing = next(
                (
                    x
                    for x in saved_models
                    if x["provider"] == entry["provider"]
                    and x["baseUrl"] == entry["baseUrl"]
                    and x["model"] == entry["model"]
                ),
                None,
            )
            if existing is not None:
                existing.update(
                    {
                        "apiKey": entry["apiKey"],
                        "defaultVoice": entry["defaultVoice"],
                        "fallbackToEdge": entry["fallbackToEdge"],
                        "enabled": True,
                    }
                )
                preferred = existing["id"]
            else:
                saved_models.append(entry)
                preferred = entry["id"]
        _persist_user_tts_store(current_user, saved_models, preferred_active_id=preferred)
    db.commit()
    db.refresh(current_user)
    return _serialize_tts_status_payload(db, current_user)


@router.put("/character/{character_id}/voice")
def update_character_voice_binding(
    character_id: str,
    req: UpdateCharacterVoiceRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """为指定角色绑定专属声线与演戏风格（自建角色直存角色卡，官方角色独立存当前用户会话，互不串扰）。"""
    char = db.get(Character, character_id)
    if not char:
        raise HTTPException(status_code=404, detail="未找到该角色")
    if not char.is_official and char.owner_id != current_user.id and not current_user.is_admin:
        raise HTTPException(status_code=403, detail="无权修改此角色声线")

    norm_voice = normalize_voice_config(
        req.model_dump(),
        name=char.name,
        title=char.title,
        persona=char.system_persona,
    )
    if not char.is_official and char.owner_id == current_user.id:
        char.voice_config_json = json.dumps(norm_voice, ensure_ascii=False)
    else:
        session = db.scalar(
            select(ChatSession).where(
                ChatSession.user_id == current_user.id,
                ChatSession.character_id == char.id,
            )
        )
        if session is None:
            session = ChatSession(
                user_id=current_user.id,
                character_id=char.id,
                voice_override_json=json.dumps(norm_voice, ensure_ascii=False),
            )
            db.add(session)
        else:
            session.voice_override_json = json.dumps(norm_voice, ensure_ascii=False)
    db.commit()
    preset = VOICE_PRESET_MAP.get(norm_voice["voicePresetId"], VOICE_PRESETS[0])
    return {
        "characterId": char.id,
        "voiceConfig": norm_voice,
        "voiceLabel": preset.label,
    }


@router.post("/synthesize")
async def synthesize_dialogue_audio(
    req: SynthesizeSpeechRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """提取剧情台词并结合动作神态导演情绪，合成富有感情的角色演出语音。"""
    char = db.get(Character, req.characterId) if req.characterId else None
    if char is not None and not char.is_official and char.owner_id != current_user.id and not current_user.is_admin:
        char = None

    effective_voice = _load_character_effective_voice(
        db, current_user, char, override=req.voiceConfig
    )
    char_name = (req.characterName or (char.name if char else "") or "角色").strip()
    char_persona = (req.characterPersona or (char.system_persona if char else "")).strip()
    traveler_name = (req.travelerName or current_user.nickname or "").strip()
    traveler_gender = (getattr(current_user, "gender", "") or "").strip()

    official_cfg = get_official_tts_config(db)
    user_cfg = _get_user_tts_config(current_user)
    try:
        result = await synthesize_character_speech(
            raw_text=req.text,
            character_name=char_name,
            character_persona=char_persona,
            traveler_name=traveler_name,
            traveler_gender=traveler_gender,
            voice_config=effective_voice,
            read_mode=req.mode,
            official_tts_cfg=official_cfg,
            user_tts_cfg=user_cfg,
        )
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc
    except RuntimeError as exc:
        raise HTTPException(status_code=502, detail=str(exc)) from exc
    return result


@router.post("/audition")
async def audition_voice_preset(
    req: AuditionVoiceRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """试听任意声线原型或角色当前演戏配置。"""
    preset = VOICE_PRESET_MAP.get(req.voicePresetId, VOICE_PRESETS[0])
    sample_text = (req.sampleText or "").strip() or preset.sample_line
    official_cfg = get_official_tts_config(db)
    user_cfg = _get_user_tts_config(current_user)
    try:
        result = await synthesize_character_speech(
            raw_text=sample_text,
            character_name=preset.label,
            voice_config={
                "voicePresetId": preset.id,
                "customVoiceId": req.customVoiceId,
                "actingStyle": req.actingStyle,
                "readMode": "dialogue_only",
                "speed": req.speed,
            },
            read_mode="dialogue_only",
            official_tts_cfg=official_cfg,
            user_tts_cfg=user_cfg,
        )
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc
    except RuntimeError as exc:
        raise HTTPException(status_code=502, detail=str(exc)) from exc
    return result


@router.get("/audio/{filename}")
def serve_cached_tts_audio(filename: str):
    """提供内容哈希命名的角色语音音频流（仅允许哈希文件名，支持浏览器原生 Range 流式播放）。"""
    clean = (filename or "").strip()
    if not _SAFE_AUDIO_FILENAME_RE.match(clean):
        raise HTTPException(status_code=404, detail="音频资源不存在")
    target = (get_tts_cache_dir() / clean).resolve()
    if not target.is_file() or target.parent != get_tts_cache_dir().resolve():
        raise HTTPException(status_code=404, detail="音频已过期或不存在，请重新点击播放生成")
    media_type = "audio/wav" if clean.endswith(".wav") else "audio/mpeg"
    return FileResponse(
        str(target),
        media_type=media_type,
        headers={
            "Cache-Control": "public, max-age=604800, immutable",
            "Accept-Ranges": "bytes",
        },
    )
