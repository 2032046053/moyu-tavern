"""墨屿酒馆 · 角色情感语音演绎 (TTS) API 路由。"""

from __future__ import annotations

import json
import re
from typing import Any, Dict, Optional
from fastapi import APIRouter, Depends, HTTPException
from fastapi.responses import FileResponse
from pydantic import BaseModel, Field
from sqlalchemy import select
from sqlalchemy.orm import Session

from ..core.database import get_db
from ..core.security import get_current_user
from ..models.entities import Character, ChatSession, SiteSetting, User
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


def _get_user_tts_config(user: User) -> Dict[str, Any]:
    raw_str = getattr(user, "custom_tts_config_json", "") or "{}"
    try:
        parsed = json.loads(raw_str)
        if isinstance(parsed, dict):
            enabled = bool(parsed.get("enabled", False))
            norm = normalize_tts_provider_config(parsed)
            norm["enabled"] = enabled
            return norm
    except Exception:
        pass
    base = normalize_tts_provider_config({"provider": "edge"})
    base["enabled"] = False
    return base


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


# ───────────────────────── 路由实现 ─────────────────────────


@router.get("/presets")
def get_tts_presets_and_status(
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """获取全量二次元声线原型目录、当前生效 TTS 引擎与用户自定义语音配置状态。"""
    official_cfg = get_official_tts_config(db)
    user_cfg = _get_user_tts_config(current_user)
    effective_cfg, source = resolve_effective_tts_config(official_cfg, user_cfg)
    masked_user = mask_tts_config_for_client(user_cfg)
    masked_user["enabled"] = bool(user_cfg.get("enabled", False))
    return {
        "presets": list_voice_presets(),
        "activeProvider": effective_cfg["provider"],
        "activeModel": effective_cfg.get("model") or "edge-neural",
        "configSource": source,
        "officialProvider": official_cfg["provider"],
        "userConfig": masked_user,
    }


@router.put("/user-config")
def update_user_tts_config(
    req: UpdateUserTtsConfigRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """保存玩家个人私有 TTS 语音渠道配置（未启用或留空时自动回退站长官方/免费保底语音）。"""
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
    normalized["enabled"] = bool(req.enabled)
    current_user.custom_tts_config_json = json.dumps(normalized, ensure_ascii=False)
    db.commit()
    db.refresh(current_user)
    masked = mask_tts_config_for_client(normalized)
    masked["enabled"] = normalized["enabled"]
    official_cfg = get_official_tts_config(db)
    effective_cfg, source = resolve_effective_tts_config(official_cfg, normalized)
    return {
        "userConfig": masked,
        "activeProvider": effective_cfg["provider"],
        "configSource": source,
    }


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

    official_cfg = get_official_tts_config(db)
    user_cfg = _get_user_tts_config(current_user)
    try:
        result = await synthesize_character_speech(
            raw_text=req.text,
            character_name=char_name,
            character_persona=char_persona,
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
