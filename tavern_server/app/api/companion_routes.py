import asyncio
import json
import re
import uuid
from datetime import datetime, timedelta, timezone
from types import SimpleNamespace
from typing import Any, Callable, Dict, List, Literal, Optional
from urllib.parse import urlsplit

from fastapi import APIRouter, Depends, Header, HTTPException
from pydantic import BaseModel, Field
from sqlalchemy import delete, func, or_, select, update
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session

from ..core.config import get_global_llm_models_list, get_settings
from ..core.database import get_db
from ..core.security import get_current_user
from ..engine.macro_and_status import extract_clean_reply_and_status
from ..engine.story_studio import normalize_story_state
from ..models.entities import (
    Character,
    ChatMessageEntity,
    ChatSession,
    CompanionFriend,
    CompanionMessage,
    CompanionRequestReceipt,
    OfficialModel,
    PromptPreset,
    User,
)
from ..services import chatgpt_plan, gemini_plan
from ..services.llm_client import resolve_llm_credentials, stream_llm_completion
from ..services.tts_service import (
    VOICE_PRESET_MAP,
    infer_default_voice_preset,
    synthesize_character_speech,
)
from ..services.wallet_holds import release_hold, reserve
from .tts_routes import (
    _get_user_tts_config,
    get_official_tts_config,
    serve_cached_tts_audio,
)
from ..workers.generation_hub import OfficialModelSnapshot, generation_hub
from .auth_routes import _clean_base_url, _load_saved_llm_models
from .wallet_routes import serialize_public_official_model
from .chat_routes import (
    _get_or_create_session, _request_fingerprint,
    _resolve_active_official_model, _serialize_message,
)

router = APIRouter(prefix="/api", tags=["companion"])

_STICKERS = {
    "shocked_fox",
    "shy_cat",
    "angry_bun",
    "heart_spark",
    "laugh_cry",
    "sleepy_bear",
    "coffee_chill",
    "cheer_star",
    "pat_head",
    "hmpf_cat",
    "goodnight_moon",
    "hug_warm",
    "hug_cat",
    "blush_shy",
    "cheers_milk_tea",
    "sleepy_yawn",
    "sparkle_star",
    "cry_tears",
    "love_heart",
    "peek_curious",
}

_STICKER_ALIASES = {
    "angry": "angry_bun",
    "blush": "blush_shy",
    "shy": "blush_shy",
    "hug": "hug_cat",
    "love": "love_heart",
    "heart": "love_heart",
    "cry": "cry_tears",
    "tears": "cry_tears",
    "sleepy": "sleepy_yawn",
    "yawn": "sleepy_yawn",
    "sparkle": "sparkle_star",
    "star": "sparkle_star",
    "peek": "peek_curious",
    "cheers": "cheers_milk_tea",
    "milktea": "cheers_milk_tea",
    "milk_tea": "cheers_milk_tea",
    "pat": "pat_head",
    "laugh": "laugh_cry",
    "shocked": "shocked_fox",
}

_VISIBLE_TYPES = {"text", "location", "sticker", "gift", "play", "voice", "call"}


class AddCompanionRequest(BaseModel):
    characterId: str
    nicknameAlias: str = ""


class UpdateCompanionRequest(BaseModel):
    nicknameAlias: Optional[str] = None
    isPinned: Optional[bool] = None
    moodEmoji: Optional[str] = None
    statusText: Optional[str] = None
    presetId: Optional[str] = Field(default=None, max_length=64)
    llmConfig: Optional["CompanionModelConfig"] = None
    clearLlmConfig: Optional[bool] = None
    voiceId: Optional[str] = Field(default=None, max_length=64)
    voiceReplyMode: Optional[Literal["off", "occasional", "always"]] = None


class SendCompanionMessageRequest(BaseModel):
    msgType: str = "text"
    content: str = ""
    payload: Dict[str, Any] = Field(default_factory=dict)
    replyTo: Optional[Dict[str, Any]] = None


class CompanionModelConfig(BaseModel):
    channel: Literal["follow", "saved", "global", "official", "custom"] = "follow"
    modelId: str = Field(default="", max_length=256)
    baseUrl: str = Field(default="", max_length=512)
    apiKey: str = Field(default="", max_length=2048, repr=False)
    presetId: str = Field(default="", max_length=64)


class MemoryRequest(BaseModel):
    companionMemoryNote: str = Field(default="", max_length=4000)


def _now() -> datetime:
    return datetime.now(timezone.utc)


def _iso(value: Any) -> Optional[str]:
    if value is None:
        return None
    if isinstance(value, datetime):
        if value.tzinfo is None:
            value = value.replace(tzinfo=timezone.utc)
        return value.isoformat()
    return str(value)


def _days_together(added_at: Any) -> int:
    if not added_at:
        return 1
    now = _now()
    if added_at.tzinfo is None:
        added_at = added_at.replace(tzinfo=timezone.utc)
    return max(1, (now - added_at).days + 1)


def _get_accessible_character(
    db: Session, user: User, character_id: str
) -> Character:
    character = db.get(Character, character_id)
    if not character or not (
        bool(getattr(character, "is_official", False))
        or str(getattr(character, "owner_id", "")) == str(user.id)
    ):
        raise HTTPException(status_code=404, detail="角色不存在或无权访问")
    return character


def _clean_text(text: Any, limit: int = 160) -> str:
    value = str(text or "")
    value = re.sub(r"<think>.*?</think>", "", value, flags=re.S | re.I)
    value = re.sub(r"<status>.*?</status>", "", value, flags=re.S | re.I)
    value = re.sub(r"<story_state>.*?</story_state>", "", value, flags=re.S | re.I)
    value = re.sub(r"\s+", " ", value).strip()
    return value[:limit]


def _json_load(value: Any, default: Any) -> Any:
    try:
        return json.loads(value) if value else default
    except Exception:
        return default


def _friend_query(db: Session, user: User, character_id: str) -> Optional[CompanionFriend]:
    return db.scalar(
        select(CompanionFriend).where(
            CompanionFriend.user_id == user.id,
            CompanionFriend.character_id == character_id,
        )
    )


def _effective_companion_voice_id(
    friend: Optional[CompanionFriend], character: Character
) -> str:
    explicit = (getattr(friend, "voice_id", "") or "").strip() if friend else ""
    if explicit and explicit in VOICE_PRESET_MAP:
        return explicit
    return infer_default_voice_preset(
        name=getattr(character, "name", "") or "",
        title=getattr(character, "title", "") or "",
        persona=getattr(character, "system_persona", "") or "",
    )


def _user_requested_voice(text: str) -> bool:
    t = (text or "").strip().lower()
    if not t:
        return False
    return any(
        kw in t
        for kw in ("发语音", "发条语音", "语音回复", "用语音", "听声音", "听听你的声音", "念一下", "读给我听")
    )


async def synthesize_companion_voice_bubble(
    text: str,
    *,
    character_name: str,
    character_persona: str = "",
    voice_id: str = "",
    official_tts_cfg: Optional[Dict[str, Any]] = None,
    user_tts_cfg: Optional[Dict[str, Any]] = None,
) -> Optional[Dict[str, Any]]:
    """合成伴侣语音气泡音频，失败时静默返回 None 以保证降级为文本气泡。"""
    clean_text = (text or "").strip()
    if not clean_text:
        return None
    try:
        res = await synthesize_character_speech(
            raw_text=clean_text,
            character_name=character_name,
            character_persona=character_persona,
            voice_config={
                "voicePresetId": voice_id,
                "readMode": "dialogue_only",
                "speed": 1.0,
            },
            read_mode="dialogue_only",
            official_tts_cfg=official_tts_cfg,
            user_tts_cfg=user_tts_cfg,
        )
        raw_url = str(res.get("audioUrl") or "").strip()
        filename = raw_url.rsplit("/", 1)[-1] if raw_url else ""
        companion_url = f"/api/companion/voice/{filename}" if filename else raw_url
        return {
            "audioUrl": companion_url,
            "durationSec": max(1, int(res.get("durationEstimateSec") or 1)),
            "transcript": clean_text,
            "voiceId": str(res.get("voicePresetId") or voice_id),
            "provider": str(res.get("provider") or "edge"),
        }
    except Exception:
        return None


def _friend_llm_summary(friend: Optional[CompanionFriend]) -> Dict[str, Any]:
    raw_json = (getattr(friend, "llm_config_json", "") or "").strip() if friend else ""
    if not raw_json:
        return {"isCustomOverride": False, "channel": "", "modelId": "", "baseUrl": ""}
    try:
        cfg = CompanionModelConfig.model_validate_json(raw_json)
    except ValueError:
        return {"isCustomOverride": False, "channel": "", "modelId": "", "baseUrl": ""}
    return {
        "isCustomOverride": True,
        "channel": cfg.channel,
        "modelId": cfg.modelId,
        "baseUrl": cfg.baseUrl,
        "hasApiKey": bool((cfg.apiKey or "").strip()),
    }


def _serialize_friend(
    friend: CompanionFriend,
    character: Character,
    *,
    unread: int = 0,
    has_tavern_memory: bool = False,
) -> Dict[str, Any]:
    return {
        "id": str(friend.id),
        "characterId": str(character.id),
        "characterName": character.name,
        "characterTitle": getattr(character, "title", "") or "",
        "accentHex": getattr(character, "accent_hex", "") or "#FB7299",
        "portraitUrl": getattr(character, "portrait_url", "") or "",
        "portraitType": getattr(character, "portrait_type", "") or "image",
        "nicknameAlias": friend.nickname_alias or "",
        "intimacyScore": int(friend.intimacy_score or 60),
        "moodEmoji": friend.mood_emoji or "🌸",
        "statusText": friend.status_text or "在线 · 等你发消息",
        "isPinned": bool(friend.is_pinned),
        "daysTogether": _days_together(friend.added_at),
        "lastMessagePreview": friend.last_message_preview or "",
        "lastMessageAt": _iso(friend.last_message_at),
        "addedAt": _iso(friend.added_at),
        "hasTavernMemory": bool(has_tavern_memory),
        "unreadCount": unread,
        "presetId": (getattr(friend, "preset_id", "") or "").strip() or (getattr(character, "preset_id", "") or "").strip(),
        "llmConfig": _friend_llm_summary(friend),
        "voiceId": _effective_companion_voice_id(friend, character),
        "voiceLabel": VOICE_PRESET_MAP[_effective_companion_voice_id(friend, character)].label
        if _effective_companion_voice_id(friend, character) in VOICE_PRESET_MAP
        else "自动声线",
        "voiceReplyMode": (getattr(friend, "voice_reply_mode", "") or "occasional").strip() or "occasional",
    }


def _message_dict(message: CompanionMessage) -> Dict[str, Any]:
    return {
        "id": str(message.id),
        "seq": message.seq,
        "role": message.role,
        "msgType": message.msg_type,
        "content": message.content or "",
        "payload": _json_load(message.payload_json, {}),
        "isRead": bool(message.is_read),
        "createdAt": _iso(message.created_at),
    }


def _collect_shared_tavern_memory(
    db: Session,
    user: User,
    character: Character,
    companion_memory_note: str = "",
) -> Dict[str, Any]:
    """实时聚合该角色在酒馆正式剧情中的长期记忆、归档摘要、结构化关系状态与近期剧情亮点。"""
    session = db.scalar(
        select(ChatSession).where(
            ChatSession.user_id == user.id,
            ChatSession.character_id == character.id,
        )
    )
    highlights: List[str] = []
    if session:
        rows = db.scalars(
            select(ChatMessageEntity)
            .where(
                ChatMessageEntity.chat_id == session.id,
                ChatMessageEntity.status == "done",
            )
            .order_by(ChatMessageEntity.seq.desc())
            .limit(8)
        ).all()
        for row in reversed(rows):
            item = _serialize_message(row)
            branches = item.get("branches") or []
            idx = int(item.get("activeBranchIndex") or 0)
            raw_content = branches[idx] if 0 <= idx < len(branches) else ""
            cleaned = _clean_text(raw_content, 160)
            if cleaned:
                speaker = "你" if row.role == "user" else (item.get("speakerName") or character.name)
                highlights.append(f"{speaker}：{cleaned}")
        highlights = highlights[-6:]

    raw_story = normalize_story_state(
        getattr(session, "story_state_json", None) if session else None,
        initial_location=getattr(character, "initial_location", "") or "酒馆内室",
        initial_affinity=int(getattr(character, "initial_affinity", 60) or 60),
    )
    state = dict(raw_story.get("variables") or {})
    note = (getattr(session, "memory_note", "") or "").strip() if session else ""
    summary = (getattr(session, "merged_summary", "") or "").strip() if session else ""
    daily_note = (companion_memory_note or "").strip()

    block_lines = ["【你们在酒馆剧情中的共同记忆与关系现状（请自然记在心里，不要生硬朗读）】"]
    if not session and not daily_note:
        block_lines.append("目前尚未开启酒馆长篇剧情，请像刚加上微信/好友的熟悉伴侣一样自然轻松互动。")
    else:
        if session:
            rel_parts = [
                f"好感 {state.get('affinity', 50)}",
                f"信任 {state.get('trust', 50)}",
            ]
            if state.get("relationshipStage"):
                rel_parts.append(f"关系：{state['relationshipStage']}")
            if state.get("location"):
                rel_parts.append(f"酒馆上次所在：{state['location']}")
            if state.get("inventory"):
                rel_parts.append("共同物品：" + "、".join(str(x) for x in state["inventory"][:6]))
            if state.get("activeQuests"):
                rel_parts.append("未完成约定：" + "、".join(str(x) for x in state["activeQuests"][:4]))
            block_lines.append("关系档案：" + " · ".join(rel_parts))
        if note:
            block_lines.append(f"酒馆剧情记忆：{note[:1200]}")
        if summary:
            block_lines.append(f"过往归档摘要：{summary[:1000]}")
        if highlights:
            block_lines.append("酒馆近期发生片段：\n" + "\n".join(f"- {h}" for h in highlights))
        if daily_note:
            block_lines.append(f"日常私聊补充备忘：{daily_note[:1000]}")

    return {
        "hasTavernSession": bool(session),
        "tavernChatId": str(session.id) if session else None,
        "tavernMemoryNote": note,
        "tavernMergedSummary": summary,
        "storyState": state,
        "recentTavernHighlights": highlights,
        "companionMemoryNote": daily_note,
        "promptBlock": "\n".join(block_lines),
    }


def _default_phone_snapshot(character: Character, memory: Dict[str, Any]) -> Dict[str, Any]:
    highlights = memory.get("recentTavernHighlights") or []
    memos = [h[:42] for h in highlights[-2:]]
    if not memos:
        memos = [
            f"下次见到你的时候，想跟你说点悄悄话",
            "把今天好玩的事记下来，待会儿发消息告诉你",
        ]
    return {
        "currentActivity": f"窝在沙发边刷着手机，顺手等你消息",
        "battery": 78,
        "listeningSong": "夜风与旧唱片 · Acoustic",
        "memoNotes": memos,
        "secretThought": f"其实刚点开屏幕就是想看看你有没有发新消息给 {character.name}。",
        "updatedAt": _iso(_now()),
    }


def _fallback_reply(
    msg_type: str,
    content: str,
    payload: Dict[str, Any],
    memory: Dict[str, Any],
) -> str:
    remember_hint = ""
    if memory.get("tavernMemoryNote"):
        snippet = _clean_text(memory["tavernMemoryNote"], 36)
        remember_hint = f"对了，酒馆里「{snippet}」那件事我可一直好好记着呢～"
    elif memory.get("hasTavernSession"):
        remember_hint = "咱们在酒馆里经历过的事我都还记着呢。"

    if msg_type == "location":
        place = str(payload.get("placeName") or content or "神秘地点").strip()
        return (
            f"？？？|||"
            f"你发给我的「{place}」是什么位置啊！！我看到名字直接愣了三秒[sticker:shocked_fox]|||"
            f"认真的，你现在到底在哪呢，发个正经地名我看看"
        )
    if msg_type == "gift":
        gift = str(payload.get("giftName") or content or "小礼物").strip()
        return (
            f"哇！？你居然特意给我送了「{gift}」？|||"
            f"[sticker:heart_spark]那我就超开心收下啦！|||"
            f"{remember_hint or '下次进酒馆剧情里我一定好好回礼给你～'}"
        )
    if msg_type == "sticker":
        label = str(payload.get("label") or content or "表情").strip()
        return (
            f"哈哈哈哈你突然发个「{label}」干嘛啦～|||"
            f"[sticker:shy_cat]{remember_hint or '今天怎么这么会逗我呀'}"
        )
    if msg_type == "poke":
        return (
            f"刚把手机拿起来就看到你在找我啦[status:正在秒回你消息]|||"
            f"{remember_hint or '我这边刚忙完一阵，你现在有空聊天吗？'}"
        )
    if msg_type == "play":
        game = str(payload.get("gameName") or content or "小游戏").strip()
        return (
            f"好啊，玩「{game}」我可不会让着你哦！|||"
            f"[sticker:cheer_star]说好了输的人待会儿要答应对方一个小要求～"
        )
    user_snippet = _clean_text(content, 40)
    if user_snippet:
        return (
            f"刚看到你发的「{user_snippet}」啦～|||"
            f"{remember_hint or '今天心情怎么样？跟我多说说嘛'}"
        )
    return f"在呢在呢～|||{remember_hint or '随时找我聊天我都秒回！'}"


def _normalize_sticker_id(raw_id: str) -> Optional[str]:
    key = (raw_id or "").strip().lower()
    if not key:
        return None
    mapped = _STICKER_ALIASES.get(key, key)
    return mapped if mapped in _STICKERS else None


def _apply_voice_synth_to_bubbles(
    bubbles: List[Dict[str, Any]], voice_opts: Optional[Dict[str, Any]]
) -> None:
    synth_map = (voice_opts or {}).get("_results") or {}
    for b in bubbles:
        pl = dict(b.get("payload") or {})
        pl.pop("_wantsVoice", None)
        if b.get("msgType") == "text" and b.get("content") in synth_map:
            b["msgType"] = "voice"
            pl.update(synth_map[b["content"]])
        b["payload"] = pl


def _parse_companion_bubbles(raw_text: str) -> Dict[str, Any]:
    clean, _ = extract_clean_reply_and_status(raw_text or "")
    status = None
    mood = None

    match = re.search(r"\[status:(.*?)\]", clean, re.I)
    if match:
        status = match.group(1).strip()[:120]
        clean = clean.replace(match.group(0), "")
    match = re.search(r"\[mood:(.*?)\]", clean, re.I)
    if match:
        mood = match.group(1).strip()[:12]
        clean = clean.replace(match.group(0), "")
    # 清理截断残留的未闭合标签，防止泄露到气泡正文
    clean = re.sub(r"\[(?:status|mood):[^\]]*$", "", clean, flags=re.I)

    # 保留文本与贴纸出现的自然顺序
    raw_segments = re.split(r"\|\|\||\n{2,}|\n", clean)
    bubbles: List[Dict[str, Any]] = []
    text_seen = 0
    for seg in raw_segments:
        if not seg or not seg.strip():
            continue
        wants_voice = bool(re.search(r"\[(?:voice|语音)\]", seg, flags=re.I))
        stickers_in_seg = re.findall(r"\[sticker:([a-zA-Z0-9_\-]+)\]", seg, flags=re.I)
        text_only = re.sub(r"\[(?:voice|语音)\]", "", seg, flags=re.I)
        text_only = re.sub(r"\[sticker:[^\]]*\]", "", text_only, flags=re.I)
        text_only = re.sub(r"\[sticker:[^\]]*$", "", text_only, flags=re.I)
        text_only = re.sub(r"^[\-\d\.\)、]+\s*", "", text_only).strip(" \"'“”‘’")
        if text_only:
            payload: Dict[str, Any] = {}
            if text_seen == 0:
                payload["voiceSec"] = max(2, min(15, len(text_only) // 5 + 1))
            if wants_voice:
                payload["_wantsVoice"] = True
            bubbles.append({"msgType": "text", "content": text_only, "payload": payload})
            text_seen += 1
        for raw_st in stickers_in_seg:
            st = _normalize_sticker_id(raw_st)
            if st:
                bubbles.append(
                    {
                        "msgType": "sticker",
                        "content": f"[{st}]",
                        "payload": {"stickerId": st},
                    }
                )
        if len(bubbles) >= 5:
            break

    return {"bubbles": bubbles[:5], "status": status, "mood": mood}


def _describe_user_event_for_prompt(
    msg_type: str, content: str, payload: Dict[str, Any]
) -> str:
    if msg_type == "location":
        place = str(payload.get("placeName") or content or "未知地点").strip()
        return f"【对方在聊天里给你分享了一个定位位置卡片：{place}】请自然吐槽或关心对方为什么在这个地方！"
    if msg_type == "sticker":
        label = str(payload.get("label") or content or "表情").strip()
        sticker_id = str(payload.get("stickerId") or "").strip()
        tag_hint = f"（{sticker_id}）" if sticker_id else ""
        return f"【对方给你发了一个可爱表情贴纸：{label}{tag_hint}】请顺着这个表情传达的情绪自然回应或互动！"
    if msg_type == "gift":
        gift = str(payload.get("giftName") or content or "礼物").strip()
        note = str(payload.get("note") or "").strip()
        extra = f"（附言：{note}）" if note else ""
        return f"【对方送了你一份礼物：{gift}{extra}】请根据你的人设自然反应并表达心情。"
    if msg_type == "poke":
        return "【对方来查岗/问你现在正在干嘛】请顺着人设说说你此刻正在做的日常小事，并反问对方在干嘛。"
    if msg_type == "play":
        game = str(payload.get("gameName") or content or "互动小游戏").strip()
        return f"【对方邀请你一起玩：{game}】请热情自然地接茬并开启第一轮！"
    return content or "在干嘛呀？"


def _companion_config(user: User) -> CompanionModelConfig:
    try:
        return CompanionModelConfig.model_validate_json(user.companion_llm_json or "{}")
    except ValueError:
        raise HTTPException(409, "请重新设置伴侣模型接入") from None


def _companion_target(db: Session, user: User, config: CompanionModelConfig):
    """只创建本次请求的模型快照，不切换酒馆账号的当前渠道。"""
    snapshot = SimpleNamespace(id=user.id, custom_llm_base_url="", custom_llm_api_key="", custom_llm_model="")
    if chatgpt_plan.for_user(user) or gemini_plan.for_user(user):
        return None, snapshot
    if config.channel == "follow":
        snapshot.custom_llm_base_url = user.custom_llm_base_url
        snapshot.custom_llm_api_key = user.custom_llm_api_key
        snapshot.custom_llm_model = user.custom_llm_model
        return _resolve_active_official_model(db, user), snapshot

    unavailable = HTTPException(409, "伴侣模型已停用或配置不完整，请在伴侣设置中重新选择")
    if config.channel == "official":
        model = db.get(OfficialModel, config.modelId)
        if not model or not model.is_enabled or not (model.api_key or "").strip():
            raise unavailable
        return model, snapshot
    if config.channel == "global":
        settings = get_settings()
        if config.modelId not in get_global_llm_models_list(settings) or not settings.llm_api_key.strip():
            raise unavailable
        snapshot.custom_llm_base_url = settings.llm_base_url
        snapshot.custom_llm_api_key = settings.llm_api_key
        snapshot.custom_llm_model = config.modelId
    elif config.channel == "saved":
        item = next((m for m in _load_saved_llm_models(user)
                     if m["id"] == config.modelId and m["enabled"] and m["apiKey"]), None)
        if item is None:
            raise unavailable
        snapshot.custom_llm_base_url = item["baseUrl"]
        snapshot.custom_llm_api_key = item["apiKey"]
        snapshot.custom_llm_model = item["model"]
    else:
        if not config.baseUrl or not config.apiKey or not config.modelId:
            raise unavailable
        snapshot.custom_llm_base_url = config.baseUrl
        snapshot.custom_llm_api_key = config.apiKey
        snapshot.custom_llm_model = config.modelId
    return None, snapshot


def _resolve_companion_preset(
    db: Session, user: User, preset_id: str,
    *, default_temperature: float = 0.88, default_max_tokens: int = 480,
) -> Dict[str, Any]:
    pid = (preset_id or "").strip()
    if not pid:
        return {"stylePrompt": "", "temperature": default_temperature, "maxTokens": default_max_tokens}
    preset = db.get(PromptPreset, pid)
    if not preset or not (preset.is_official or str(preset.owner_id or "") == str(user.id)):
        return {"stylePrompt": "", "temperature": default_temperature, "maxTokens": default_max_tokens}

    sampling = _json_load(preset.sampling_json, {})
    if not isinstance(sampling, dict):
        sampling = {}
    try:
        temp = float(sampling.get("temperature", default_temperature))
    except (TypeError, ValueError):
        temp = default_temperature
    temp = max(0.1, min(1.5, temp))
    try:
        max_tok = int(sampling.get("max_tokens", default_max_tokens))
    except (TypeError, ValueError):
        max_tok = default_max_tokens
    max_tok = max(160, min(900, max_tok))

    prompts = _json_load(preset.prompts_json, [])
    style_parts: List[str] = []
    if isinstance(prompts, list):
        for item in prompts:
            if not isinstance(item, dict) or item.get("enabled") is False:
                continue
            content = str(item.get("content") or "").strip()
            if not content or content.startswith("{{"):
                continue
            style_parts.append(content)
            if sum(len(p) for p in style_parts) >= 1200:
                break
    style_prompt = "\n".join(style_parts)[:1200].strip()
    return {"stylePrompt": style_prompt, "temperature": temp, "maxTokens": max_tok}


def _resolve_companion_config_for_character(
    db: Session,
    user: User,
    character: Character,
    friend: Optional[CompanionFriend] = None,
) -> tuple[CompanionModelConfig, str]:
    """解析角色专属的模型接入与文风预设；未单独配置时回退至角色默认预设与用户全局伴侣配置。"""
    if friend is None:
        friend = _friend_query(db, user, str(character.id))
    try:
        base_cfg = _companion_config(user)
    except HTTPException:
        base_cfg = CompanionModelConfig()

    char_cfg = base_cfg
    raw_override = (getattr(friend, "llm_config_json", "") or "").strip() if friend else ""
    if raw_override:
        try:
            char_cfg = CompanionModelConfig.model_validate_json(raw_override)
        except ValueError:
            char_cfg = base_cfg

    effective_preset = (
        (getattr(friend, "preset_id", "") or "").strip()
        or (char_cfg.presetId if raw_override else "").strip()
        or (getattr(character, "preset_id", "") or "").strip()
        or (base_cfg.presetId or "").strip()
    )
    return char_cfg, effective_preset


@router.get("/companion-model")
def get_companion_model(db: Session = Depends(get_db), user: User = Depends(get_current_user)):
    try:
        config = _companion_config(user)
    except HTTPException:
        # 损坏的配置仍允许从设置页重新选择，发送时则拒绝自动改用其他渠道。
        config = None
    settings = get_settings()
    official = db.scalars(select(OfficialModel).where(OfficialModel.is_enabled.is_(True))
                          .order_by(OfficialModel.sort_order.asc(), OfficialModel.created_at.desc()))
    presets = db.scalars(
        select(PromptPreset)
        .where(or_(PromptPreset.is_official.is_(True), PromptPreset.owner_id == user.id))
        .order_by(PromptPreset.is_official.desc(), PromptPreset.updated_at.desc())
    ).all()
    return {
        "channel": config.channel if config else "unavailable",
        "modelId": config.modelId if config else "",
        "baseUrl": config.baseUrl if config else "",
        "presetId": config.presetId if config else "",
        "presets": [
            {
                "id": p.id,
                "name": p.name,
                "description": p.description or "",
                "isOfficial": bool(p.is_official),
            }
            for p in presets
        ],
        "saved": [{"id": m["id"], "label": m["label"], "model": m["model"], "baseUrl": m["baseUrl"]}
                  for m in _load_saved_llm_models(user) if m["enabled"] and m["apiKey"]],
        "global": get_global_llm_models_list(settings) if settings.llm_api_key.strip() else [],
        "official": [serialize_public_official_model(m) for m in official if (m.api_key or "").strip()],
        "balance": user.wallet_balance,
    }


@router.put("/companion-model")
def set_companion_model(body: CompanionModelConfig, db: Session = Depends(get_db),
                        user: User = Depends(get_current_user)):
    preset_id = body.presetId.strip()
    if preset_id:
        preset = db.get(PromptPreset, preset_id)
        if not preset or not (preset.is_official or str(preset.owner_id or "") == str(user.id)):
            raise HTTPException(404, "所选预设不存在或无权访问")

    if chatgpt_plan.for_user(user) or gemini_plan.for_user(user):
        config = CompanionModelConfig(channel="follow", presetId=preset_id)
        user.companion_llm_json = config.model_dump_json(exclude_defaults=True)
        db.commit()
        return {"channel": config.channel, "modelId": config.modelId, "baseUrl": config.baseUrl, "presetId": config.presetId}

    config = CompanionModelConfig(channel=body.channel, presetId=preset_id)
    if body.channel != "follow":
        config.modelId = body.modelId.strip()
        if not config.modelId:
            raise HTTPException(400, "请选择或填写模型名称")
    if body.channel == "custom":
        config.baseUrl = _clean_base_url(body.baseUrl)
        config.apiKey = body.apiKey.strip()
        try:
            url = urlsplit(config.baseUrl)
            if (url.scheme not in ("https", "http") or not url.hostname or url.username is not None
                    or url.query or url.fragment):
                raise ValueError
        except ValueError:
            raise HTTPException(400, "请填写有效的模型接口地址") from None
        if not config.apiKey:
            raise HTTPException(400, "请填写伴侣专用的 API Key")
    _companion_target(db, user, config)
    user.companion_llm_json = config.model_dump_json(exclude_defaults=True)
    db.commit()
    return {"channel": config.channel, "modelId": config.modelId, "baseUrl": config.baseUrl, "presetId": config.presetId}


async def _call_user_llm(
    db: Session,
    current_user: User,
    messages: List[Dict[str, str]],
    *,
    friend_id: str,
    request_key: Optional[str],
    fingerprint: str,
    save_result: Callable[[CompanionFriend, str], Dict[str, Any]],
    temperature: float,
    max_tokens: int,
    config_override: Optional[CompanionModelConfig] = None,
    voice_opts: Optional[Dict[str, Any]] = None,
) -> Dict[str, Any]:
    """网络等待期间释放连接，返回后在同一事务保存结果、结算和记录回执。"""
    request_id = uuid.uuid4().hex
    user_id = current_user.id
    if request_key:
        # 异常退出可能留下未完成占位，超过预留有效期后允许同键重试。
        db.execute(delete(CompanionRequestReceipt).where(
            CompanionRequestReceipt.friend_id == friend_id,
            CompanionRequestReceipt.request_key == request_key,
            CompanionRequestReceipt.response_json == "",
            CompanionRequestReceipt.created_at < _now() - timedelta(minutes=10),
        ))
        db.add(CompanionRequestReceipt(
            friend_id=friend_id, request_key=request_key,
            fingerprint=fingerprint, request_id=request_id,
        ))
        try:
            db.commit()
        except IntegrityError:
            db.rollback()
            receipt = db.get(CompanionRequestReceipt, (friend_id, request_key))
            if not receipt or receipt.fingerprint != fingerprint:
                raise HTTPException(status_code=409, detail="请求标识已用于其他操作或参数")
            if not receipt.response_json:
                raise HTTPException(status_code=409, detail="请求正在处理中，请稍后刷新")
            return json.loads(receipt.response_json)

    held = False
    usage: Dict[str, Any] = {}
    raw = ""
    try:
        # 先处理已完成的重试，再读取当前配置，切换模型后重试也只结算一次。
        config = config_override if config_override is not None else _companion_config(current_user)
        official_model, user_snapshot = _companion_target(db, current_user, config)
        model = OfficialModelSnapshot.from_model(official_model) if official_model else None
        has_key = bool(
            chatgpt_plan.for_user(current_user) or gemini_plan.for_user(current_user)
            or (model.api_key if model else resolve_llm_credentials(user_snapshot)[1]).strip()
        )
        if has_key and model:
            try:
                held = reserve(db, user_id, request_id, model, messages, max_tokens)
            except ValueError as exc:
                raise HTTPException(status_code=402, detail=str(exc)) from exc
        db.close()
        if has_key:
            try:
                async with asyncio.timeout(90):
                    chunks = [
                        str(part) async for part in stream_llm_completion(
                            messages, temperature=temperature, sampling={"max_tokens": max_tokens},
                            user=user_snapshot, official_model=model, usage_out=usage,
                        )
                    ]
                    raw = "".join(chunks).strip()
            except Exception:
                raw = ""
            # 独立接入失败时提示用户检查配置，避免将演示回复误认为模型输出。
            if not raw and config.channel != "follow":
                raise HTTPException(502, "伴侣模型未返回内容，请检查模型接入或稍后重试")

        if voice_opts and voice_opts.get("voice_reply_mode", "occasional") != "off" and raw:
            preview_parsed = _parse_companion_bubbles(raw)
            v_mode = voice_opts.get("voice_reply_mode", "occasional")
            asked = bool(voice_opts.get("user_asked_voice"))
            synth_map: Dict[str, Dict[str, Any]] = {}
            voice_count = 0
            first_text_seen = False
            for b in preview_parsed["bubbles"]:
                if b["msgType"] != "text":
                    continue
                wants = bool(b["payload"].get("_wantsVoice"))
                should_voice = wants or (not first_text_seen and (v_mode == "always" or asked))
                first_text_seen = True
                if should_voice and voice_count < 1:
                    s_res = await synthesize_companion_voice_bubble(
                        b["content"],
                        character_name=voice_opts.get("character_name", "角色"),
                        character_persona=voice_opts.get("character_persona", ""),
                        voice_id=voice_opts.get("voice_id", ""),
                        official_tts_cfg=voice_opts.get("official_tts_cfg"),
                        user_tts_cfg=voice_opts.get("user_tts_cfg"),
                    )
                    if s_res is not None:
                        synth_map[b["content"]] = s_res
                        voice_count += 1
            voice_opts["_results"] = synth_map

        # SQLite 和 PostgreSQL 均先取得写锁，再分配同一好友的连续序号。
        db.execute(update(CompanionFriend).where(CompanionFriend.id == friend_id)
                   .values(intimacy_score=CompanionFriend.intimacy_score))
        friend = db.get(CompanionFriend, friend_id)
        if friend is None:
            raise HTTPException(status_code=404, detail="好友记录不存在")
        result = save_result(friend, raw)
        db.flush()
        billing = None
        if model and raw and not result["fallbackUsed"]:
            user = db.get(User, user_id)
            if user is None:
                raise HTTPException(status_code=404, detail="用户已不存在")
            try:
                billing = generation_hub.charge_official_usage(
                    request_id=request_id, held=held, db=db, user=user, official_model=model,
                    prompt_messages=messages, raw_completion=raw, usage_out=usage, commit=False,
                )
            except ValueError as exc:
                raise HTTPException(status_code=402, detail=str(exc)) from exc
        elif held:
            release_hold(db, user_id, request_id)
        result["billing"] = billing
        if request_key:
            receipt = db.get(CompanionRequestReceipt, (friend_id, request_key))
            if not receipt or receipt.request_id != request_id:
                raise HTTPException(status_code=409, detail="聊天记录已清空，请刷新")
            receipt.response_json = json.dumps(result, ensure_ascii=False)
        db.commit()
        return result
    except (Exception, asyncio.CancelledError):
        db.rollback()
        if held:
            release_hold(db, user_id, request_id)
        if request_key:
            db.execute(delete(CompanionRequestReceipt).where(
                CompanionRequestReceipt.friend_id == friend_id,
                CompanionRequestReceipt.request_key == request_key,
                CompanionRequestReceipt.request_id == request_id,
                CompanionRequestReceipt.response_json == "",
            ))
        db.commit()
        raise


def _ensure_friend(
    db: Session, user: User, character: Character, alias: str = ""
) -> CompanionFriend:
    friend = _friend_query(db, user, character.id)
    if friend:
        return friend
    memory = _collect_shared_tavern_memory(db, user, character)
    now = _now()
    friend = CompanionFriend(
        id=f"cmp_{uuid.uuid4().hex[:16]}",
        user_id=user.id,
        character_id=character.id,
        nickname_alias=alias.strip(),
        intimacy_score=int(getattr(character, "initial_affinity", 60) or 60),
        mood_emoji="🌸",
        status_text="在线 · 等你发消息",
        companion_memory_note="",
        phone_snapshot_json=json.dumps(
            _default_phone_snapshot(character, memory), ensure_ascii=False
        ),
        is_pinned=False,
        added_at=now,
        last_message_at=now,
    )
    db.add(friend)
    try:
        db.flush()
    except IntegrityError:
        db.rollback()
        existing = _friend_query(db, user, character.id)
        if existing is None:
            raise
        return existing
    greeting = (
        f"刚从酒馆那边回来～咱们之前的事我都还记着呢，平时想闲聊随时给我发消息！"
        if memory["hasTavernSession"]
        else f"终于加上好友啦！不想走长篇剧情的时候，随时来这儿找我唠嗑呀～"
    )
    db.add(
        CompanionMessage(
            id=f"cmsg_{uuid.uuid4().hex[:16]}",
            friend_id=friend.id,
            seq=1,
            role="assistant",
            msg_type="text",
            content=greeting,
            payload_json=json.dumps({"voiceSec": 4}, ensure_ascii=False),
            is_read=True,
            created_at=now,
        )
    )
    friend.last_message_preview = greeting
    friend.last_message_at = now
    db.commit()
    db.refresh(friend)
    return friend


class CompanionVoiceSynthRequest(BaseModel):
    characterId: str = Field(default="", max_length=48)
    text: str = Field(min_length=1, max_length=800)
    voiceId: str = Field(default="", max_length=64)


@router.get("/companion/voice/{filename}")
def serve_companion_voice_audio(filename: str):
    """提供伴侣语音消息音频流（复用 TTS 缓存目录，支持 Range 与 CORS）。"""
    return serve_cached_tts_audio(filename)


@router.post("/companion/voice/synthesize")
async def synthesize_companion_voice_endpoint(
    body: CompanionVoiceSynthRequest,
    db: Session = Depends(get_db),
    user: User = Depends(get_current_user),
):
    """按需将伴侣私聊/群聊文本气泡合成为可播放语音。"""
    char: Optional[Character] = None
    friend: Optional[CompanionFriend] = None
    if body.characterId.strip():
        char = _get_accessible_character(db, user, body.characterId.strip())
        friend = _friend_query(db, user, str(char.id))
    voice_id = body.voiceId.strip() or (
        _effective_companion_voice_id(friend, char) if char is not None else "sakura_genki"
    )
    char_name = char.name if char is not None else "角色"
    char_persona = (char.system_persona or char.tagline) if char is not None else ""
    official_tts_cfg = get_official_tts_config(db)
    user_tts_cfg = _get_user_tts_config(user)
    db.close()
    res = await synthesize_companion_voice_bubble(
        body.text,
        character_name=char_name,
        character_persona=char_persona,
        voice_id=voice_id,
        official_tts_cfg=official_tts_cfg,
        user_tts_cfg=user_tts_cfg,
    )
    if res is None:
        raise HTTPException(status_code=502, detail="语音合成暂时不可用，请稍后重试")
    return res


@router.get("/companions")
def list_companions(
    db: Session = Depends(get_db), user: User = Depends(get_current_user)
):
    friends = db.scalars(
        select(CompanionFriend)
        .where(CompanionFriend.user_id == user.id)
        .order_by(CompanionFriend.is_pinned.desc(), CompanionFriend.last_message_at.desc())
    ).all()

    tavern_char_ids = set(
        db.scalars(
            select(ChatSession.character_id).where(ChatSession.user_id == user.id)
        ).all()
    )

    characters = db.scalars(
        select(Character).where(
            (Character.is_official.is_(True)) | (Character.owner_id == user.id)
        )
    ).all()
    char_map = {str(c.id): c for c in characters}

    friend_ids = [f.id for f in friends]
    unread_map = {}
    if friend_ids:
        unread_rows = db.execute(
            select(CompanionMessage.friend_id, func.count(CompanionMessage.id))
            .where(
                CompanionMessage.friend_id.in_(friend_ids),
                CompanionMessage.role == "assistant",
                CompanionMessage.is_read.is_(False),
            )
            .group_by(CompanionMessage.friend_id)
        ).all()
        unread_map = {fid: int(cnt or 0) for fid, cnt in unread_rows}

    result = []
    used = set()
    for friend in friends:
        character = char_map.get(str(friend.character_id))
        if not character:
            continue
        used.add(str(character.id))
        unread = unread_map.get(friend.id, 0)
        result.append(
            _serialize_friend(
                friend,
                character,
                unread=unread,
                has_tavern_memory=character.id in tavern_char_ids,
            )
        )
    available = [
        {
            "id": str(c.id),
            "name": c.name,
            "title": getattr(c, "title", "") or "",
            "tagline": getattr(c, "tagline", "") or "",
            "portraitUrl": getattr(c, "portrait_url", "") or "",
        }
        for c in characters
        if str(c.id) not in used
    ]
    return {"companions": result, "availableCharacters": available}


@router.post("/companions")
def add_companion(
    body: AddCompanionRequest,
    db: Session = Depends(get_db),
    user: User = Depends(get_current_user),
):
    character = _get_accessible_character(db, user, body.characterId)
    existed = _friend_query(db, user, character.id)
    friend = _ensure_friend(db, user, character, body.nicknameAlias)
    memory = _collect_shared_tavern_memory(db, user, character, friend.companion_memory_note)
    return {
        "companion": _serialize_friend(
            friend, character, has_tavern_memory=memory["hasTavernSession"]
        ),
        "created": not bool(existed),
    }


@router.delete("/companions/{character_id}")
def delete_companion(
    character_id: str,
    db: Session = Depends(get_db),
    user: User = Depends(get_current_user),
):
    friend = _friend_query(db, user, character_id)
    if friend:
        db.execute(delete(CompanionRequestReceipt).where(CompanionRequestReceipt.friend_id == friend.id))
        db.execute(delete(CompanionMessage).where(CompanionMessage.friend_id == friend.id))
        db.delete(friend)
        db.commit()
    return {"ok": True}


@router.patch("/companions/{character_id}")
def update_companion(
    character_id: str,
    body: UpdateCompanionRequest,
    db: Session = Depends(get_db),
    user: User = Depends(get_current_user),
):
    character = _get_accessible_character(db, user, character_id)
    friend = _friend_query(db, user, character_id)
    if not friend:
        raise HTTPException(status_code=404, detail="尚未添加该好友")
    for field, value in (
        ("nickname_alias", body.nicknameAlias),
        ("is_pinned", body.isPinned),
        ("mood_emoji", body.moodEmoji),
        ("status_text", body.statusText),
    ):
        if value is not None:
            setattr(friend, field, value)
    if body.presetId is not None:
        pid = body.presetId.strip()
        if pid:
            preset = db.get(PromptPreset, pid)
            if not preset or not (preset.is_official or str(preset.owner_id or "") == str(user.id)):
                raise HTTPException(status_code=404, detail="所选预设不存在或无权访问")
        friend.preset_id = pid
    if body.clearLlmConfig:
        friend.llm_config_json = ""
    elif body.llmConfig is not None:
        raw_in = body.llmConfig
        if chatgpt_plan.for_user(user) or gemini_plan.for_user(user):
            cfg_to_save = CompanionModelConfig(channel="follow", presetId=friend.preset_id or "")
        else:
            cfg_to_save = CompanionModelConfig(channel=raw_in.channel, presetId=raw_in.presetId.strip())
            if raw_in.channel != "follow":
                cfg_to_save.modelId = raw_in.modelId.strip()
                if not cfg_to_save.modelId:
                    raise HTTPException(status_code=400, detail="请选择或填写模型名称")
            if raw_in.channel == "custom":
                cfg_to_save.baseUrl = _clean_base_url(raw_in.baseUrl)
                api_key_val = raw_in.apiKey.strip()
                if not api_key_val and friend.llm_config_json:
                    try:
                        prev_cfg = CompanionModelConfig.model_validate_json(friend.llm_config_json)
                        if prev_cfg.channel == "custom" and prev_cfg.baseUrl == cfg_to_save.baseUrl:
                            api_key_val = prev_cfg.apiKey
                    except ValueError:
                        pass
                cfg_to_save.apiKey = api_key_val
                try:
                    url = urlsplit(cfg_to_save.baseUrl)
                    if (
                        url.scheme not in ("https", "http")
                        or not url.hostname
                        or url.username is not None
                        or url.query
                        or url.fragment
                    ):
                        raise ValueError
                except ValueError:
                    raise HTTPException(status_code=400, detail="请填写有效的模型接口地址") from None
                if not cfg_to_save.apiKey:
                    raise HTTPException(status_code=400, detail="请填写角色专用的 API Key")
            _companion_target(db, user, cfg_to_save)
        friend.llm_config_json = cfg_to_save.model_dump_json(exclude_defaults=True)
    if body.voiceId is not None:
        vid = body.voiceId.strip()
        if vid and vid not in VOICE_PRESET_MAP:
            raise HTTPException(status_code=400, detail="无效的角色声线 ID")
        friend.voice_id = vid
    if body.voiceReplyMode is not None:
        friend.voice_reply_mode = body.voiceReplyMode
    db.commit()
    memory = _collect_shared_tavern_memory(db, user, character, friend.companion_memory_note)
    return {
        "companion": _serialize_friend(
            friend, character, has_tavern_memory=memory["hasTavernSession"]
        )
    }


@router.get("/companions/{character_id}/chat")
def companion_chat(
    character_id: str,
    db: Session = Depends(get_db),
    user: User = Depends(get_current_user),
):
    character = _get_accessible_character(db, user, character_id)
    friend = _ensure_friend(db, user, character)
    messages = db.scalars(
        select(CompanionMessage)
        .where(CompanionMessage.friend_id == friend.id)
        .order_by(CompanionMessage.seq)
    ).all()
    dirty = False
    for item in messages:
        if item.role == "assistant" and not item.is_read:
            item.is_read = True
            dirty = True
    if dirty:
        db.commit()
    memory = _collect_shared_tavern_memory(db, user, character, friend.companion_memory_note)
    phone = _json_load(friend.phone_snapshot_json, None) or _default_phone_snapshot(
        character, memory
    )
    return {
        "companion": _serialize_friend(
            friend, character, has_tavern_memory=memory["hasTavernSession"]
        ),
        "messages": [_message_dict(x) for x in messages],
        "sharedMemory": memory,
        "phone": phone,
    }


@router.post("/companions/{character_id}/send")
async def send_companion(
    character_id: str,
    body: SendCompanionMessageRequest,
    request_key: Optional[str] = Header(None, alias="Idempotency-Key", min_length=1, max_length=128),
    db: Session = Depends(get_db),
    user: User = Depends(get_current_user),
):
    character = _get_accessible_character(db, user, character_id)
    friend = _ensure_friend(db, user, character)
    if body.msgType not in _VISIBLE_TYPES | {"poke"}:
        raise HTTPException(status_code=400, detail="不支持的消息类型")

    rows = db.scalars(
        select(CompanionMessage)
        .where(CompanionMessage.friend_id == friend.id)
        .order_by(CompanionMessage.seq.desc())
        .limit(24)
    ).all()
    context: List[Dict[str, str]] = []
    for x in reversed(rows):
        txt = x.content or ""
        if x.msg_type == "location":
            pl = _json_load(x.payload_json, {})
            txt = f"[分享位置：{pl.get('placeName') or txt}]"
        elif x.msg_type == "gift":
            pl = _json_load(x.payload_json, {})
            txt = f"[送出礼物：{pl.get('giftName') or txt}]"
        if txt.strip():
            context.append(
                {"role": "assistant" if x.role == "assistant" else "user", "content": txt}
            )

    memory = _collect_shared_tavern_memory(db, user, character, friend.companion_memory_note)
    friend_id = friend.id
    cfg, effective_preset_id = _resolve_companion_config_for_character(db, user, character, friend)
    voice_opts: Dict[str, Any] = {
        "voice_id": _effective_companion_voice_id(friend, character),
        "voice_reply_mode": (getattr(friend, "voice_reply_mode", "") or "occasional").strip() or "occasional",
        "character_name": character.name,
        "character_persona": (character.system_persona or character.tagline or ""),
        "user_asked_voice": _user_requested_voice(body.content),
        "official_tts_cfg": get_official_tts_config(db),
        "user_tts_cfg": _get_user_tts_config(user),
    }
    preset_cfg = _resolve_companion_preset(db, user, effective_preset_id)
    preset_block = (
        f"\n【参考文风预设（仅作语气参考，仍需严格遵守短气泡私聊规则）】\n{preset_cfg['stylePrompt']}\n"
        if preset_cfg["stylePrompt"]
        else ""
    )

    system_prompt = (
        f"你现在正在手机微信/伴侣私聊里和对方日常聊天，你就是角色「{character.name}」（{character.title}）。\n"
        f"核心人设：{character.system_persona or character.tagline}\n\n"
        f"{memory['promptBlock']}\n"
        f"{preset_block}\n"
        "【日常手机私聊风格要求】\n"
        "1. 像真人发微信一样口语化、有情绪、有生活气息，严禁写长篇小说动作旁白（不要用大段 *动作* 或 <status> 标签）。\n"
        "2. 请把你的回复自然拆成 2 到 4 条短消息，用 `|||` 分隔，每条 5~45 字，还原真实连发消息的节奏。\n"
        "3. 如果情绪到位，可以在某条消息里附带一个贴纸标签（可选：[sticker:shocked_fox]、[sticker:shy_cat]、[sticker:angry_bun]、[sticker:heart_spark]、[sticker:laugh_cry]、[sticker:sleepy_bear]、[sticker:coffee_chill]、[sticker:cheer_star]、[sticker:pat_head]、[sticker:hmpf_cat]、[sticker:goodnight_moon]、[sticker:hug_warm]、[sticker:hug_cat]、[sticker:blush_shy]、[sticker:cheers_milk_tea]、[sticker:sleepy_yawn]、[sticker:sparkle_star]、[sticker:cry_tears]、[sticker:love_heart]、[sticker:peek_curious]），也可在末尾附带 [status:此刻在做什么] 更新状态。\n"
        "4. 如果对方提到你们在酒馆剧情里发生过的事、关系或约定，要自然地承接并记得，让对方感受到跨模式记忆是完全连贯的。\n"
        "5. 如想发语音消息（或对方要求听语音），可在该条短消息开头加 `[voice]` 标签（每轮最多 1 条语音）。"
    )
    user_payload = dict(body.payload or {})
    reply_to = body.replyTo or (user_payload.get("replyTo") if isinstance(user_payload.get("replyTo"), dict) else None)
    if reply_to:
        user_payload["replyTo"] = reply_to
    user_prompt = _describe_user_event_for_prompt(body.msgType, body.content, user_payload)
    if reply_to and str(reply_to.get("content") or "").strip():
        quoted_text = str(reply_to.get("content") or "").strip()[:120]
        user_prompt = f"【对方引用回复了消息「{quoted_text}」】\n{user_prompt}"
    llm_messages = [{"role": "system", "content": system_prompt}] + context + [
        {"role": "user", "content": user_prompt}
    ]

    def save_reply(friend: CompanionFriend, raw: str) -> Dict[str, Any]:
        fresh_char = db.get(Character, character_id)
        if fresh_char is None:
            raise HTTPException(status_code=404, detail="角色不存在")
        parsed = _parse_companion_bubbles(raw)
        fallback_used = not parsed["bubbles"]
        if fallback_used:
            parsed = _parse_companion_bubbles(
                _fallback_reply(body.msgType, body.content, body.payload, memory)
            )

        seq_cursor = (
            db.scalar(
                select(func.max(CompanionMessage.seq)).where(
                    CompanionMessage.friend_id == friend.id
                )
            )
            or 0
        )
        user_message: Optional[CompanionMessage] = None
        if body.msgType in _VISIBLE_TYPES:
            user_message = CompanionMessage(
                id=f"cmsg_{uuid.uuid4().hex[:16]}",
                friend_id=friend.id,
                seq=seq_cursor + 1,
                role="user",
                msg_type=body.msgType,
                content=body.content,
                payload_json=json.dumps(user_payload, ensure_ascii=False),
                is_read=True,
                created_at=_now(),
            )
            db.add(user_message)
            seq_cursor += 1

        _apply_voice_synth_to_bubbles(parsed["bubbles"], voice_opts)
        assistant_messages: List[CompanionMessage] = []
        for bubble in parsed["bubbles"]:
            seq_cursor += 1
            item = CompanionMessage(
                id=f"cmsg_{uuid.uuid4().hex[:16]}",
                friend_id=friend.id,
                seq=seq_cursor,
                role="assistant",
                msg_type=bubble["msgType"],
                content=bubble["content"],
                payload_json=json.dumps(bubble["payload"], ensure_ascii=False),
                is_read=True,
                created_at=_now(),
            )
            db.add(item)
            assistant_messages.append(item)

        friend.intimacy_score = min(
            100, int(friend.intimacy_score or 60) + (3 if body.msgType == "gift" else 1)
        )
        last_preview = ""
        for m in reversed(assistant_messages):
            if m.msg_type == "voice":
                last_preview = f"[语音] {(m.content or '').strip()[:100]}"
                break
            if m.msg_type == "text" and m.content.strip():
                last_preview = m.content.strip()[:120]
                break
        if not last_preview:
            last_preview = "[表情]" if assistant_messages else "刚刚发来一条消息"
        friend.last_message_preview = last_preview
        friend.last_message_at = _now()
        if parsed["status"]:
            friend.status_text = parsed["status"]
        if parsed["mood"]:
            friend.mood_emoji = parsed["mood"]
        return {
            "companion": _serialize_friend(
                friend, fresh_char, has_tavern_memory=memory["hasTavernSession"]
            ),
            "userMessage": _message_dict(user_message) if user_message else None,
            "assistantMessages": [_message_dict(x) for x in assistant_messages],
            "fallbackUsed": fallback_used,
        }

    result = await _call_user_llm(
        db, user, llm_messages, friend_id=friend_id, request_key=request_key,
        fingerprint=_request_fingerprint("send", body.model_dump()),
        save_result=save_reply, temperature=preset_cfg["temperature"], max_tokens=preset_cfg["maxTokens"],
        config_override=cfg, voice_opts=voice_opts,
    )
    return {**result, "sharedMemory": memory}


@router.get("/companions/{character_id}/memory")
def get_memory(
    character_id: str,
    db: Session = Depends(get_db),
    user: User = Depends(get_current_user),
):
    character = _get_accessible_character(db, user, character_id)
    friend = _ensure_friend(db, user, character)
    memory = _collect_shared_tavern_memory(db, user, character, friend.companion_memory_note)
    return {"companionMemoryNote": friend.companion_memory_note or "", "sharedMemory": memory}


@router.put("/companions/{character_id}/memory")
def put_memory(
    character_id: str,
    body: MemoryRequest,
    db: Session = Depends(get_db),
    user: User = Depends(get_current_user),
):
    character = _get_accessible_character(db, user, character_id)
    friend = _ensure_friend(db, user, character)
    friend.companion_memory_note = body.companionMemoryNote.strip()
    db.commit()
    memory = _collect_shared_tavern_memory(db, user, character, friend.companion_memory_note)
    return {"companionMemoryNote": friend.companion_memory_note or "", "sharedMemory": memory}


@router.post("/companions/{character_id}/memory/sync-to-tavern")
def sync_memory(
    character_id: str,
    db: Session = Depends(get_db),
    user: User = Depends(get_current_user),
):
    """将好友日常重要记忆与最近私聊亮点同步写入酒馆剧情记忆（ChatSession.memory_note），实现双向记忆互通。"""
    character = _get_accessible_character(db, user, character_id)
    friend = _ensure_friend(db, user, character)
    session = _get_or_create_session(db, user, character)

    recent = db.scalars(
        select(CompanionMessage)
        .where(CompanionMessage.friend_id == friend.id)
        .order_by(CompanionMessage.seq.desc())
        .limit(6)
    ).all()
    parts: List[str] = []
    if friend.companion_memory_note and friend.companion_memory_note.strip():
        parts.append(friend.companion_memory_note.strip())
    if recent:
        snippets = []
        for x in reversed(recent):
            if x.msg_type == "location":
                pl = _json_load(x.payload_json, {})
                snippets.append(f"分享位置「{pl.get('placeName') or x.content}」")
            elif x.msg_type == "gift":
                pl = _json_load(x.payload_json, {})
                snippets.append(f"赠送礼物「{pl.get('giftName') or x.content}」")
            elif x.msg_type == "text" and x.content.strip():
                who = "玩家" if x.role == "user" else character.name
                snippets.append(f"{who}说：{_clean_text(x.content, 60)}")
        if snippets:
            parts.append("【好友日常私聊同步】" + "；".join(snippets[-4:]))

    if not parts:
        raise HTTPException(status_code=409, detail="暂无可同步的日常记忆")
    addition = "\n".join(parts)
    existing = (session.memory_note or "").strip()
    if addition not in existing:
        merged = f"{existing}\n{addition}".strip() if existing else addition
        if len(merged) > 4000:
            raise HTTPException(status_code=409, detail="酒馆剧情记忆将超过 4000 字，请先精简记忆再同步")
        changed = db.execute(update(ChatSession).where(
            ChatSession.id == session.id, ChatSession.memory_version == session.memory_version,
        ).values(memory_note=merged, memory_version=ChatSession.memory_version + 1))
        if changed.rowcount != 1:
            raise HTTPException(status_code=409, detail="剧情记忆已更新，请刷新后重试")
    db.commit()
    memory = _collect_shared_tavern_memory(db, user, character, friend.companion_memory_note)
    return {"sharedMemory": memory, "synced": True}


@router.get("/companions/{character_id}/phone")
def get_phone(
    character_id: str,
    db: Session = Depends(get_db),
    user: User = Depends(get_current_user),
):
    character = _get_accessible_character(db, user, character_id)
    friend = _ensure_friend(db, user, character)
    memory = _collect_shared_tavern_memory(db, user, character, friend.companion_memory_note)
    phone = _json_load(friend.phone_snapshot_json, None) or _default_phone_snapshot(
        character, memory
    )
    return {"phone": phone}


@router.post("/companions/{character_id}/phone/refresh")
async def refresh_phone(
    character_id: str,
    request_key: Optional[str] = Header(None, alias="Idempotency-Key", min_length=1, max_length=128),
    db: Session = Depends(get_db),
    user: User = Depends(get_current_user),
):
    character = _get_accessible_character(db, user, character_id)
    friend = _ensure_friend(db, user, character)
    memory = _collect_shared_tavern_memory(db, user, character, friend.companion_memory_note)
    friend_id = friend.id

    phone = _default_phone_snapshot(character, memory)
    prompt = [
        {
            "role": "system",
            "content": (
                f"你是角色「{character.name}」。请根据你的人设与和对方的记忆，输出一个 JSON 对象模拟「偷看 TA 的手机」实时状态，"
                "字段仅限：currentActivity（此刻在做什么，20字内）、battery（15~99整数）、listeningSong（正在听的歌）、"
                "memoNotes（2条可爱/走心的备忘录字符串数组）、secretThought（一句没发出去的内心小秘密）。只输出合法 JSON。"
            ),
        },
        {"role": "user", "content": memory["promptBlock"]},
    ]
    def save_phone(friend: CompanionFriend, raw: str) -> Dict[str, Any]:
        match = re.search(r"\{.*\}", raw, flags=re.S)
        parsed = _json_load(match.group(0), None) if match else None
        fields = {}
        if isinstance(parsed, dict):
            for key, limit in (("currentActivity", 80), ("listeningSong", 60), ("secretThought", 160)):
                value = parsed.get(key)
                if isinstance(value, str) and value.strip():
                    fields[key] = value.strip()[:limit]
            battery = str(parsed.get("battery", "")).strip()
            if re.fullmatch(r"[0-9]{1,3}%?", battery):
                fields["battery"] = max(5, min(100, int(battery.rstrip("%"))))
            notes = parsed.get("memoNotes")
            if isinstance(notes, list):
                valid = [x.strip()[:80] for x in notes if isinstance(x, str) and x.strip()]
                if valid:
                    fields["memoNotes"] = valid[:4]
        if not fields:
            previous = _json_load(friend.phone_snapshot_json, None)
            return {"phone": previous or phone, "fallbackUsed": True}
        snapshot = {**phone, **fields, "updatedAt": _iso(_now())}
        friend.phone_snapshot_json = json.dumps(snapshot, ensure_ascii=False)
        friend.status_text = snapshot["currentActivity"]
        return {"phone": snapshot, "fallbackUsed": False}

    result = await _call_user_llm(
        db, user, prompt, friend_id=friend_id, request_key=request_key,
        fingerprint=_request_fingerprint("phone", {}), save_result=save_phone,
        temperature=0.9, max_tokens=260,
    )
    return {**result, "sharedMemory": memory}


@router.delete("/companions/{character_id}/messages")
def clear_messages(
    character_id: str,
    db: Session = Depends(get_db),
    user: User = Depends(get_current_user),
):
    friend = _friend_query(db, user, character_id)
    if friend:
        db.execute(delete(CompanionRequestReceipt).where(CompanionRequestReceipt.friend_id == friend.id))
        db.execute(delete(CompanionMessage).where(CompanionMessage.friend_id == friend.id))
        friend.last_message_preview = ""
        db.commit()
    return {"ok": True}


@router.delete("/companions/{character_id}/messages/{message_id}")
def delete_single_message(
    character_id: str,
    message_id: str,
    db: Session = Depends(get_db),
    user: User = Depends(get_current_user),
):
    character = _get_accessible_character(db, user, character_id)
    friend = _ensure_friend(db, user, character)
    msg = db.scalar(
        select(CompanionMessage).where(
            CompanionMessage.id == message_id,
            CompanionMessage.friend_id == friend.id,
        )
    )
    if not msg:
        raise HTTPException(status_code=404, detail="消息不存在")
    db.delete(msg)
    db.flush()

    latest = db.scalar(
        select(CompanionMessage)
        .where(CompanionMessage.friend_id == friend.id)
        .order_by(CompanionMessage.seq.desc())
        .limit(1)
    )
    if latest:
        friend.last_message_preview = (latest.content or "[表情]")[:120]
        friend.last_message_at = latest.created_at
    else:
        friend.last_message_preview = "已清空私聊记录"
    db.commit()
    memory = _collect_shared_tavern_memory(db, user, character, friend.companion_memory_note)
    return {
        "deleted": True,
        "deletedId": message_id,
        "companion": _serialize_friend(friend, character, has_tavern_memory=memory["hasTavernSession"]),
    }


@router.post("/companions/{character_id}/regenerate")
async def regenerate_companion_reply(
    character_id: str,
    request_key: Optional[str] = Header(None, alias="Idempotency-Key", min_length=1, max_length=128),
    db: Session = Depends(get_db),
    user: User = Depends(get_current_user),
):
    character = _get_accessible_character(db, user, character_id)
    friend = _ensure_friend(db, user, character)
    all_rows = db.scalars(
        select(CompanionMessage)
        .where(CompanionMessage.friend_id == friend.id)
        .order_by(CompanionMessage.seq.asc())
    ).all()
    if not all_rows:
        raise HTTPException(status_code=400, detail="暂无可重新生成的消息")

    last_user_idx = -1
    for idx, row in enumerate(all_rows):
        if row.role == "user":
            last_user_idx = idx
    if last_user_idx < 0:
        raise HTTPException(status_code=400, detail="请先发送一条消息再重新生成")

    target_user_msg = all_rows[last_user_idx]
    trailing_ids = [r.id for r in all_rows[last_user_idx + 1 :] if r.role == "assistant"]
    history_rows = all_rows[:last_user_idx][-24:]

    context: List[Dict[str, str]] = []
    for x in history_rows:
        txt = x.content or ""
        if txt.strip():
            context.append({"role": "assistant" if x.role == "assistant" else "user", "content": txt})

    memory = _collect_shared_tavern_memory(db, user, character, friend.companion_memory_note)
    cfg, effective_preset_id = _resolve_companion_config_for_character(db, user, character, friend)
    voice_opts: Dict[str, Any] = {
        "voice_id": _effective_companion_voice_id(friend, character),
        "voice_reply_mode": (getattr(friend, "voice_reply_mode", "") or "occasional").strip() or "occasional",
        "character_name": character.name,
        "character_persona": (character.system_persona or character.tagline or ""),
        "user_asked_voice": _user_requested_voice(target_user_msg.content),
        "official_tts_cfg": get_official_tts_config(db),
        "user_tts_cfg": _get_user_tts_config(user),
    }
    preset_cfg = _resolve_companion_preset(db, user, effective_preset_id)
    preset_block = (
        f"\n【参考文风预设（仅作语气参考，仍需严格遵守短气泡私聊规则）】\n{preset_cfg['stylePrompt']}\n"
        if preset_cfg["stylePrompt"]
        else ""
    )

    system_prompt = (
        f"你现在正在手机微信/伴侣私聊里和对方日常聊天，你就是角色「{character.name}」（{character.title}）。\n"
        f"核心人设：{character.system_persona or character.tagline}\n\n"
        f"{memory['promptBlock']}\n"
        f"{preset_block}\n"
        "【日常手机私聊风格要求】\n"
        "1. 像真人发微信一样口语化、有情绪、有生活气息，严禁写长篇小说动作旁白（不要用大段 *动作* 或 <status> 标签）。\n"
        "2. 请把你的回复自然拆成 2 到 4 条短消息，用 `|||` 分隔，每条 5~45 字，还原真实连发消息的节奏。\n"
        "3. 如果情绪到位，可以在某条消息里附带一个贴纸标签（可选：[sticker:shocked_fox]、[sticker:shy_cat]、[sticker:angry_bun]、[sticker:heart_spark]、[sticker:laugh_cry]、[sticker:sleepy_bear]、[sticker:coffee_chill]、[sticker:cheer_star]、[sticker:pat_head]、[sticker:hmpf_cat]、[sticker:goodnight_moon]、[sticker:hug_warm]、[sticker:hug_cat]、[sticker:blush_shy]、[sticker:cheers_milk_tea]、[sticker:sleepy_yawn]、[sticker:sparkle_star]、[sticker:cry_tears]、[sticker:love_heart]、[sticker:peek_curious]），也可在末尾附带 [status:此刻在做什么] 更新状态。\n"
        "4. 如想发语音消息（或对方要求听语音），可在该条短消息开头加 `[voice]` 标签（每轮最多 1 条语音）。"
    )
    target_payload = _json_load(target_user_msg.payload_json, {})
    user_prompt = _describe_user_event_for_prompt(
        target_user_msg.msg_type, target_user_msg.content, target_payload
    )
    llm_messages = [{"role": "system", "content": system_prompt}] + context + [
        {"role": "user", "content": user_prompt}
    ]

    def save_regen(friend_obj: CompanionFriend, raw: str) -> Dict[str, Any]:
        fresh_char = db.get(Character, character_id)
        if fresh_char is None:
            raise HTTPException(status_code=404, detail="角色不存在")
        if trailing_ids:
            db.execute(
                delete(CompanionMessage).where(
                    CompanionMessage.friend_id == friend_obj.id,
                    CompanionMessage.id.in_(trailing_ids),
                )
            )
            db.flush()
        parsed = _parse_companion_bubbles(raw)
        fallback_used = not parsed["bubbles"]
        if fallback_used:
            parsed = _parse_companion_bubbles(
                _fallback_reply(target_user_msg.msg_type, target_user_msg.content, target_payload, memory)
            )
        seq_cursor = (
            db.scalar(
                select(func.max(CompanionMessage.seq)).where(
                    CompanionMessage.friend_id == friend_obj.id
                )
            )
            or 0
        )
        _apply_voice_synth_to_bubbles(parsed["bubbles"], voice_opts)
        assistant_messages: List[CompanionMessage] = []
        for bubble in parsed["bubbles"]:
            seq_cursor += 1
            item = CompanionMessage(
                id=f"cmsg_{uuid.uuid4().hex[:16]}",
                friend_id=friend_obj.id,
                seq=seq_cursor,
                role="assistant",
                msg_type=bubble["msgType"],
                content=bubble["content"],
                payload_json=json.dumps(bubble["payload"], ensure_ascii=False),
                is_read=True,
                created_at=_now(),
            )
            db.add(item)
            assistant_messages.append(item)

        last_preview = ""
        for m in reversed(assistant_messages):
            if m.msg_type == "voice":
                last_preview = f"[语音] {(m.content or '').strip()[:100]}"
                break
            if m.msg_type == "text" and m.content.strip():
                last_preview = m.content.strip()[:120]
                break
        if not last_preview:
            last_preview = "[表情]" if assistant_messages else "刚刚发来一条消息"
        friend_obj.last_message_preview = last_preview
        friend_obj.last_message_at = _now()
        if parsed["status"]:
            friend_obj.status_text = parsed["status"]
        if parsed["mood"]:
            friend_obj.mood_emoji = parsed["mood"]
        return {
            "companion": _serialize_friend(
                friend_obj, fresh_char, has_tavern_memory=memory["hasTavernSession"]
            ),
            "deletedMessageIds": trailing_ids,
            "assistantMessages": [_message_dict(x) for x in assistant_messages],
            "fallbackUsed": fallback_used,
        }

    result = await _call_user_llm(
        db, user, llm_messages, friend_id=friend.id, request_key=request_key,
        fingerprint=_request_fingerprint("regen", {"targetId": target_user_msg.id, "trailing": trailing_ids}),
        save_result=save_regen, temperature=preset_cfg["temperature"], max_tokens=preset_cfg["maxTokens"],
        config_override=cfg, voice_opts=voice_opts,
    )
    return {**result, "sharedMemory": memory}


@router.post("/companions/{character_id}/messages/{message_id}/continue")
async def continue_companion_message(
    character_id: str,
    message_id: str,
    db: Session = Depends(get_db),
    user: User = Depends(get_current_user),
):
    """伴侣私聊气泡续写：保留原文并在末尾自然接续，不覆盖重写原句。"""
    character = _get_accessible_character(db, user, character_id)
    friend = _ensure_friend(db, user, character)
    target = db.scalar(
        select(CompanionMessage).where(
            CompanionMessage.id == message_id,
            CompanionMessage.friend_id == friend.id,
        )
    )
    if target is None or target.role != "assistant":
        raise HTTPException(status_code=404, detail="未找到可续写的角色消息")
    original = (target.content or "").strip()
    if not original:
        raise HTTPException(status_code=400, detail="空消息无法续写")

    prior_rows = db.scalars(
        select(CompanionMessage)
        .where(
            CompanionMessage.friend_id == friend.id,
            CompanionMessage.seq < target.seq,
        )
        .order_by(CompanionMessage.seq.desc())
        .limit(8)
    ).all()
    prior_rows = list(reversed(prior_rows))
    context: List[Dict[str, str]] = []
    for row in prior_rows:
        if (row.content or "").strip():
            context.append(
                {
                    "role": "assistant" if row.role == "assistant" else "user",
                    "content": row.content.strip(),
                }
            )
    memory = _collect_shared_tavern_memory(db, user, character, friend.companion_memory_note)
    cfg, effective_preset_id = _resolve_companion_config_for_character(db, user, character, friend)
    preset_cfg = _resolve_companion_preset(db, user, effective_preset_id)
    sys_prompt = (
        f"你正在手机私聊中扮演「{character.name}」（{character.title}）。\n"
        f"核心人设：{character.system_persona or character.tagline}\n"
        f"{memory['promptBlock']}\n"
        "请紧接在用户给出的【已发原句】末尾自然续写 1~2 句口语化内容（15~80字）：\n"
        "1. 严禁重复或重写原句，直接输出紧跟在后面的新文字。\n"
        "2. 不要使用 ||| 分隔符、不要输出标签或思考过程。"
    )
    llm_messages = (
        [{"role": "system", "content": sys_prompt}]
        + context
        + [{"role": "user", "content": f"【已发原句（请直接从末尾续写，不要重复）】：\n{original}"}]
    )

    def save_continue(friend_obj: CompanionFriend, raw: str) -> Dict[str, Any]:
        fresh_char = db.get(Character, character_id)
        fresh_msg = db.get(CompanionMessage, message_id)
        if fresh_char is None or fresh_msg is None:
            raise HTTPException(status_code=404, detail="消息已不存在")
        cleaned = re.sub(r"<(?:think|thinking|thought|reasoning)\b[^>]*>[\s\S]*?</(?:think|thinking|thought|reasoning)\s*>", "", raw or "", flags=re.IGNORECASE).strip()
        cleaned = cleaned.replace("|||", " ").strip().strip('"“”')
        if original and cleaned:
            max_check = min(len(original), len(cleaned), 32)
            for overlap in range(max_check, 4, -1):
                if original.endswith(cleaned[:overlap]):
                    cleaned = cleaned[overlap:].lstrip()
                    break
        if len(cleaned) < 2:
            cleaned = "对了，刚才那句话还没说完呢，你现在有空吗？"
        ends_punct = bool(re.search(r"[。！？…\.!\?~～]$", original))
        merged = f"{original}{'' if ends_punct else '，'}{cleaned}"
        fresh_msg.content = merged
        friend_obj.last_message_preview = merged[:120]
        friend_obj.last_message_at = _now()
        return {
            "message": _message_dict(fresh_msg),
            "previousContent": original,
            "continuation": cleaned,
            "companion": _serialize_friend(
                friend_obj, fresh_char, has_tavern_memory=memory["hasTavernSession"]
            ),
        }

    return await _call_user_llm(
        db,
        user,
        llm_messages,
        friend_id=friend.id,
        request_key=None,
        fingerprint=_request_fingerprint("continue", {"msgId": message_id, "len": len(original)}),
        save_result=save_continue,
        temperature=preset_cfg["temperature"],
        max_tokens=220,
        config_override=cfg,
        voice_opts=None,
    )
