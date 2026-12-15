import asyncio
import json
import re
import uuid
from datetime import datetime, timezone
from types import SimpleNamespace
from typing import Any, Dict, List, Optional

from fastapi import APIRouter, Depends, HTTPException
from pydantic import BaseModel, Field
from sqlalchemy import delete, func, select
from sqlalchemy.orm import Session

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
    OfficialModel,
    User,
)
from ..services import chatgpt_plan, gemini_plan
from ..services.llm_client import resolve_llm_credentials, stream_llm_completion
from ..services.wallet_holds import recover_expired, release_hold, reserve
from ..workers.generation_hub import generation_hub
from .chat_routes import _resolve_active_official_model, _serialize_message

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
}

_VISIBLE_TYPES = {"text", "location", "sticker", "gift", "play"}


class AddCompanionRequest(BaseModel):
    characterId: str
    nicknameAlias: str = ""


class UpdateCompanionRequest(BaseModel):
    nicknameAlias: Optional[str] = None
    isPinned: Optional[bool] = None
    moodEmoji: Optional[str] = None
    statusText: Optional[str] = None


class SendCompanionMessageRequest(BaseModel):
    msgType: str = "text"
    content: str = ""
    payload: Dict[str, Any] = Field(default_factory=dict)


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
                speaker = "你" if row.role == "user" else character.name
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
    character: Character,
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


def _parse_companion_bubbles(
    raw_text: str, *, character_name: str
) -> Dict[str, Any]:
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

    # 保留文本与贴纸出现的自然顺序
    raw_segments = re.split(r"\|\|\||\n{2,}|\n", clean)
    bubbles: List[Dict[str, Any]] = []
    text_seen = 0
    for seg in raw_segments:
        if not seg or not seg.strip():
            continue
        stickers_in_seg = re.findall(r"\[sticker:([a-zA-Z0-9_]+)\]", seg)
        text_only = re.sub(r"\[sticker:[a-zA-Z0-9_]+\]", "", seg)
        text_only = re.sub(r"^[\-\d\.\)、]+\s*", "", text_only).strip(" \"'“”‘’")
        if text_only:
            payload: Dict[str, Any] = {}
            if text_seen == 0:
                payload["voiceSec"] = max(2, min(15, len(text_only) // 5 + 1))
            bubbles.append({"msgType": "text", "content": text_only, "payload": payload})
            text_seen += 1
        for st in stickers_in_seg:
            if st in _STICKERS:
                bubbles.append(
                    {
                        "msgType": "sticker",
                        "content": f"[{st}]",
                        "payload": {"stickerId": st},
                    }
                )
        if len(bubbles) >= 5:
            break

    if not bubbles:
        bubbles.append(
            {
                "msgType": "text",
                "content": f"{character_name} 轻轻回了一个微笑。",
                "payload": {"voiceSec": 2},
            }
        )
    return {"bubbles": bubbles[:5], "status": status, "mood": mood}


def _describe_user_event_for_prompt(
    msg_type: str, content: str, payload: Dict[str, Any]
) -> str:
    if msg_type == "location":
        place = str(payload.get("placeName") or content or "未知地点").strip()
        return f"【对方在聊天里给你分享了一个定位位置卡片：{place}】请自然吐槽或关心对方为什么在这个地方！"
    if msg_type == "sticker":
        label = str(payload.get("label") or content or "表情").strip()
        return f"【对方给你发了一个表情贴纸：{label}】"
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


async def _call_user_llm(
    db: Session,
    current_user: User,
    messages: List[Dict[str, str]],
    *,
    temperature: float = 0.88,
    max_tokens: int = 480,
) -> tuple[Optional[str], Optional[Dict[str, Any]]]:
    """统一复用用户的自定义模型 / 官方计费模型 / 本地计划，安全预扣结算并在网络等待期间释放 DB 连接。"""
    official_model = _resolve_active_official_model(db, current_user)
    _, custom_key, _ = resolve_llm_credentials(current_user)
    has_key = bool(
        chatgpt_plan.for_user(current_user)
        or gemini_plan.for_user(current_user)
        or (getattr(official_model, "api_key", "") if official_model else custom_key).strip()
    )
    if not has_key:
        return None, None

    user_id = current_user.id
    model_id = official_model.id if official_model is not None else None
    request_id = uuid.uuid4().hex
    held = False
    usage: Dict[str, Any] = {}

    if official_model is not None:
        recover_expired(db, user_id)
        if (
            float(official_model.input_price_per_m or 0) > 0
            or float(official_model.output_price_per_m or 0) > 0
        ) and float(current_user.wallet_balance or 0) <= 0:
            return None, {"status": 402, "detail": "钱包余额不足"}
        try:
            held = reserve(db, user_id, request_id, official_model, messages, max_tokens)
        except ValueError:
            return None, {"status": 402, "detail": "钱包余额不足"}

    user_snapshot = SimpleNamespace(
        id=user_id,
        custom_llm_base_url=getattr(current_user, "custom_llm_base_url", "") or "",
        custom_llm_api_key=getattr(current_user, "custom_llm_api_key", "") or "",
        custom_llm_model=getattr(current_user, "custom_llm_model", "") or "",
    )
    model_snapshot = (
        SimpleNamespace(
            id=official_model.id,
            display_name=getattr(official_model, "display_name", "") or "",
            model_name=getattr(official_model, "model_name", "") or "",
            base_url=getattr(official_model, "base_url", "") or "",
            api_key=getattr(official_model, "api_key", "") or "",
            input_price_per_m=getattr(official_model, "input_price_per_m", 0.0),
            cached_input_price_per_m=getattr(official_model, "cached_input_price_per_m", 0.0),
            output_price_per_m=getattr(official_model, "output_price_per_m", 0.0),
        )
        if official_model is not None
        else None
    )

    # 释放数据库连接避免等待上游流期间占满连接池
    db.close()
    raw = ""
    billing = None
    try:
        async with asyncio.timeout(90):
            chunks: List[str] = []
            async for part in stream_llm_completion(
                messages,
                temperature=temperature,
                sampling={"max_tokens": max_tokens},
                user=user_snapshot,
                official_model=model_snapshot,
                usage_out=usage,
            ):
                chunks.append(str(part))
            raw = "".join(chunks).strip()
        if raw and model_id is not None:
            fresh_user = db.get(User, user_id)
            fresh_model = db.get(OfficialModel, model_id)
            if fresh_user is not None and fresh_model is not None:
                billing = generation_hub.charge_official_usage(
                    request_id=request_id,
                    held=held,
                    db=db,
                    user=fresh_user,
                    official_model=fresh_model,
                    prompt_messages=messages,
                    raw_completion=raw,
                    usage_out=usage,
                )
    except Exception:
        raw = ""
    finally:
        if held:
            db.rollback()
            release_hold(db, user_id, request_id)
            db.commit()
    return (raw or None), billing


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
    db.flush()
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

    result = []
    used = set()
    for friend in friends:
        character = db.get(Character, friend.character_id)
        if not character or not (
            bool(getattr(character, "is_official", False))
            or str(getattr(character, "owner_id", "")) == str(user.id)
        ):
            continue
        used.add(str(character.id))
        unread = (
            db.scalar(
                select(func.count(CompanionMessage.id)).where(
                    CompanionMessage.friend_id == friend.id,
                    CompanionMessage.role == "assistant",
                    CompanionMessage.is_read.is_(False),
                )
            )
            or 0
        )
        result.append(
            _serialize_friend(
                friend,
                character,
                unread=int(unread),
                has_tavern_memory=character.id in tavern_char_ids,
            )
        )

    characters = db.scalars(
        select(Character).where(
            (Character.is_official.is_(True)) | (Character.owner_id == user.id)
        )
    ).all()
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
    db: Session = Depends(get_db),
    user: User = Depends(get_current_user),
):
    character = _get_accessible_character(db, user, character_id)
    friend = _ensure_friend(db, user, character)
    if body.msgType not in _VISIBLE_TYPES | {"poke"}:
        raise HTTPException(status_code=400, detail="不支持的消息类型")

    last_seq = (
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
            seq=last_seq + 1,
            role="user",
            msg_type=body.msgType,
            content=body.content,
            payload_json=json.dumps(body.payload, ensure_ascii=False),
            is_read=True,
            created_at=_now(),
        )
        db.add(user_message)
        db.flush()

    rows = db.scalars(
        select(CompanionMessage)
        .where(CompanionMessage.friend_id == friend.id)
        .order_by(CompanionMessage.seq.desc())
        .limit(24)
    ).all()
    context: List[Dict[str, str]] = []
    for x in reversed(rows):
        if user_message and x.id == user_message.id:
            continue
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
    user_msg_dict = _message_dict(user_message) if user_message else None
    seq_cursor = last_seq + (1 if user_message else 0)
    db.commit()

    system_prompt = (
        f"你现在正在手机微信/伴侣私聊里和对方日常聊天，你就是角色「{character.name}」（{character.title}）。\n"
        f"核心人设：{character.system_persona or character.tagline}\n\n"
        f"{memory['promptBlock']}\n\n"
        "【日常手机私聊风格要求】\n"
        "1. 像真人发微信一样口语化、有情绪、有生活气息，严禁写长篇小说动作旁白（不要用大段 *动作* 或 <status> 标签）。\n"
        "2. 请把你的回复自然拆成 2 到 4 条短消息，用 `|||` 分隔，每条 5~45 字，还原真实连发消息的节奏。\n"
        "3. 如果情绪到位，可以在某条消息里附带一个贴纸标签（可选集合：[sticker:shocked_fox]、[sticker:shy_cat]、[sticker:angry_bun]、[sticker:heart_spark]、[sticker:laugh_cry]、[sticker:sleepy_bear]、[sticker:coffee_chill]、[sticker:cheer_star]、[sticker:pat_head]、[sticker:hmpf_cat]、[sticker:goodnight_moon]、[sticker:hug_warm]），也可在末尾附带 [status:此刻在做什么] 更新状态。\n"
        "4. 如果对方提到你们在酒馆剧情里发生过的事、关系或约定，要自然地承接并记得，让对方感受到跨模式记忆是完全连贯的。"
    )
    user_prompt = _describe_user_event_for_prompt(body.msgType, body.content, body.payload)
    llm_messages = [{"role": "system", "content": system_prompt}] + context + [
        {"role": "user", "content": user_prompt}
    ]

    raw_text, billing = await _call_user_llm(
        db, user, llm_messages, temperature=0.88, max_tokens=480
    )
    fallback_used = raw_text is None
    if fallback_used:
        raw_text = _fallback_reply(character, body.msgType, body.content, body.payload, memory)

    parsed = _parse_companion_bubbles(raw_text or "", character_name=character.name)

    # 重新加载当前会话内对象（因为等待 LLM 时归还了 DB 连接）
    fresh_friend = db.get(CompanionFriend, friend_id)
    fresh_char = db.get(Character, character_id)
    if fresh_friend is None or fresh_char is None:
        raise HTTPException(status_code=404, detail="好友记录不存在")

    assistant_messages: List[CompanionMessage] = []
    for bubble in parsed["bubbles"]:
        seq_cursor += 1
        item = CompanionMessage(
            id=f"cmsg_{uuid.uuid4().hex[:16]}",
            friend_id=fresh_friend.id,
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

    fresh_friend.intimacy_score = min(
        100, int(fresh_friend.intimacy_score or 60) + (3 if body.msgType == "gift" else 1)
    )
    last_preview = ""
    for m in reversed(assistant_messages):
        if m.msg_type == "text" and m.content.strip():
            last_preview = m.content.strip()[:120]
            break
    if not last_preview:
        last_preview = "[表情]" if assistant_messages else "刚刚发来一条消息"
    fresh_friend.last_message_preview = last_preview
    fresh_friend.last_message_at = _now()
    if parsed["status"]:
        fresh_friend.status_text = parsed["status"]
    if parsed["mood"]:
        fresh_friend.mood_emoji = parsed["mood"]
    db.commit()

    return {
        "companion": _serialize_friend(
            fresh_friend, fresh_char, has_tavern_memory=memory["hasTavernSession"]
        ),
        "userMessage": user_msg_dict,
        "assistantMessages": [_message_dict(x) for x in assistant_messages],
        "sharedMemory": memory,
        "fallbackUsed": fallback_used,
        "billing": billing,
    }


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
    session = db.scalar(
        select(ChatSession).where(
            ChatSession.user_id == user.id,
            ChatSession.character_id == character.id,
        )
    )
    if not session:
        session = ChatSession(
            id=f"chat_{uuid.uuid4().hex[:16]}",
            user_id=user.id,
            character_id=character.id,
            memory_note="",
            merged_summary="",
            story_state_json=json.dumps(normalize_story_state(None), ensure_ascii=False),
            memory_version=1,
        )
        db.add(session)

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

    if parts:
        addition = "\n".join(parts)
        existing = (session.memory_note or "").strip()
        if addition not in existing:
            merged = f"{existing}\n{addition}".strip() if existing else addition
            session.memory_note = merged[:4000]
            session.memory_version = int(session.memory_version or 0) + 1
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
    raw_json, _ = await _call_user_llm(db, user, prompt, temperature=0.9, max_tokens=260)
    if raw_json:
        m = re.search(r"\{.*\}", raw_json, flags=re.S)
        if m:
            parsed = _json_load(m.group(0), None)
            if isinstance(parsed, dict):
                phone = {
                    "currentActivity": str(parsed.get("currentActivity") or phone["currentActivity"])[:80],
                    "battery": max(5, min(100, int(parsed.get("battery") or 78))),
                    "listeningSong": str(parsed.get("listeningSong") or phone["listeningSong"])[:60],
                    "memoNotes": [
                        str(x).strip()[:80]
                        for x in (parsed.get("memoNotes") or phone["memoNotes"])
                        if str(x).strip()
                    ][:4]
                    or phone["memoNotes"],
                    "secretThought": str(parsed.get("secretThought") or phone["secretThought"])[:160],
                    "updatedAt": _iso(_now()),
                }

    fresh_friend = db.get(CompanionFriend, friend_id)
    if fresh_friend is not None:
        fresh_friend.phone_snapshot_json = json.dumps(phone, ensure_ascii=False)
        fresh_friend.status_text = phone["currentActivity"]
        db.commit()
    return {"phone": phone, "sharedMemory": memory}


@router.delete("/companions/{character_id}/messages")
def clear_messages(
    character_id: str,
    db: Session = Depends(get_db),
    user: User = Depends(get_current_user),
):
    friend = _friend_query(db, user, character_id)
    if friend:
        db.execute(delete(CompanionMessage).where(CompanionMessage.friend_id == friend.id))
        friend.last_message_preview = ""
        db.commit()
    return {"ok": True}
