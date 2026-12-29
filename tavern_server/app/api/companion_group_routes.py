import asyncio
import json
import re
import uuid
from dataclasses import dataclass
from datetime import datetime, timedelta, timezone
from typing import Any, Callable, Dict, List, Optional, Sequence, Union

from fastapi import APIRouter, Depends, Header, HTTPException
from pydantic import BaseModel, Field
from sqlalchemy import delete, func, select, update
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session

from ..core.database import get_db
from ..core.security import get_current_user
from ..engine.macro_and_status import extract_clean_reply_and_status
from ..engine.session_worldbooks import _batch_load_worldbooks, _parse_bound_worldbooks
from ..models.entities import (
    Character,
    CompanionFriend,
    CompanionGroup,
    CompanionGroupMessage,
    CompanionGroupRequestReceipt,
    User,
)
from ..services import chatgpt_plan, gemini_plan
from ..services.llm_client import resolve_llm_credentials, stream_llm_completion
from ..services.tts_service import VOICE_PRESET_MAP
from ..services.wallet_holds import release_hold, reserve
from .tts_routes import _get_user_tts_config, get_official_tts_config
from ..workers.generation_hub import OfficialModelSnapshot, generation_hub
from .chat_routes import _request_fingerprint
from .companion_routes import (
    CompanionModelConfig,
    _collect_shared_tavern_memory,
    _companion_config,
    _companion_target,
    _describe_user_event_for_prompt,
    _effective_companion_voice_id,
    _friend_llm_summary,
    _get_accessible_character,
    _json_load,
    _normalize_sticker_id,
    _resolve_companion_config_for_character,
    _resolve_companion_preset,
    _user_requested_voice,
    synthesize_companion_voice_bubble,
)

router = APIRouter(prefix="/api", tags=["companion-groups"])

_GROUP_VISIBLE_TYPES = {"text", "sticker"}


class CreateGroupRequest(BaseModel):
    name: str = Field(default="", max_length=120)
    characterIds: List[str] = Field(default_factory=list)
    avatarEmoji: str = Field(default="✨", max_length=16)


class SendGroupMessageRequest(BaseModel):
    msgType: str = "text"
    content: str = ""
    payload: Dict[str, Any] = Field(default_factory=dict)
    mentions: List[str] = Field(default_factory=list)
    replyTo: Optional[Dict[str, Any]] = None
    replyMode: str = Field(default="smart", max_length=24)


class NudgeGroupRequest(BaseModel):
    replyMode: str = Field(default="smart", max_length=24)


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


def _load_group_members(db: Session, user: User, member_ids: List[str]) -> List[Character]:
    chars: List[Character] = []
    for cid in member_ids:
        char = db.get(Character, cid)
        if char and (bool(getattr(char, "is_official", False)) or str(getattr(char, "owner_id", "")) == str(user.id)):
            chars.append(char)
    return chars


@dataclass(frozen=True)
class _GroupMemberSnapshot:
    id: str
    name: str
    title: str
    accent_hex: str
    portrait_url: str
    portrait_type: str
    preset_id: str = ""
    llm_config: Optional[Dict[str, Any]] = None
    voice_id: str = ""
    voice_reply_mode: str = "occasional"


def _snapshot_member(
    char: Character,
    friend: Optional[CompanionFriend] = None,
) -> _GroupMemberSnapshot:
    preset_id = (
        (getattr(friend, "preset_id", "") or "").strip()
        or (getattr(char, "preset_id", "") or "").strip()
    )
    voice_id = _effective_companion_voice_id(friend, char)
    voice_mode = (getattr(friend, "voice_reply_mode", "") or "occasional").strip() or "occasional"
    return _GroupMemberSnapshot(
        id=str(char.id),
        name=char.name,
        title=char.title or "",
        accent_hex=char.accent_hex or "#FB7299",
        portrait_url=getattr(char, "portrait_url", "") or "",
        portrait_type=getattr(char, "portrait_type", "image") or "image",
        preset_id=preset_id,
        llm_config=_friend_llm_summary(friend),
        voice_id=voice_id,
        voice_reply_mode=voice_mode,
    )


def _serialize_member(
    char: Union[Character, _GroupMemberSnapshot],
    friend: Optional[CompanionFriend] = None,
) -> Dict[str, Any]:
    if isinstance(char, _GroupMemberSnapshot):
        preset_id = char.preset_id
        llm_cfg = char.llm_config or {"isCustomOverride": False, "channel": "", "modelId": "", "baseUrl": ""}
        voice_id = char.voice_id
        voice_mode = char.voice_reply_mode
    else:
        preset_id = (
            (getattr(friend, "preset_id", "") or "").strip()
            or (getattr(char, "preset_id", "") or "").strip()
        )
        llm_cfg = _friend_llm_summary(friend)
        voice_id = _effective_companion_voice_id(friend, char)
        voice_mode = (getattr(friend, "voice_reply_mode", "") or "occasional").strip() or "occasional"
    voice_label = VOICE_PRESET_MAP[voice_id].label if voice_id in VOICE_PRESET_MAP else "自动声线"
    return {
        "characterId": str(char.id),
        "name": char.name,
        "title": char.title or "",
        "accentHex": char.accent_hex or "#FB7299",
        "portraitUrl": getattr(char, "portrait_url", "") or "",
        "portraitType": getattr(char, "portrait_type", "image") or "image",
        "presetId": preset_id,
        "llmConfig": llm_cfg,
        "voiceId": voice_id,
        "voiceLabel": voice_label,
        "voiceReplyMode": voice_mode,
    }


def _load_member_friends(
    db: Session, user: User, members: Sequence[Character]
) -> Dict[str, CompanionFriend]:
    cids = [str(m.id) for m in members]
    if not cids:
        return {}
    rows = db.scalars(
        select(CompanionFriend).where(
            CompanionFriend.user_id == user.id,
            CompanionFriend.character_id.in_(cids),
        )
    ).all()
    return {str(r.character_id): r for r in rows}


def _serialize_group(
    group: CompanionGroup,
    members: Sequence[Union[Character, _GroupMemberSnapshot]],
    friend_map: Optional[Dict[str, CompanionFriend]] = None,
) -> Dict[str, Any]:
    return {
        "id": str(group.id),
        "name": group.name,
        "avatarEmoji": group.avatar_emoji or "✨",
        "memberIds": [str(m.id) for m in members],
        "members": [_serialize_member(m, (friend_map or {}).get(str(m.id))) for m in members],
        "lastMessagePreview": group.last_message_preview or "",
        "lastMessageAt": _iso(group.last_message_at),
        "createdAt": _iso(group.created_at),
    }


def _serialize_group_message(msg: CompanionGroupMessage) -> Dict[str, Any]:
    return {
        "id": str(msg.id),
        "groupId": str(msg.group_id),
        "seq": int(msg.seq),
        "role": msg.role,
        "speakerCharacterId": msg.speaker_character_id or "",
        "speakerName": msg.speaker_name or "",
        "msgType": msg.msg_type or "text",
        "content": msg.content or "",
        "payload": _json_load(msg.payload_json, {}),
        "createdAt": _iso(msg.created_at),
    }


def _get_user_group(db: Session, user: User, group_id: str) -> CompanionGroup:
    group = db.get(CompanionGroup, group_id)
    if not group or str(group.user_id) != str(user.id):
        raise HTTPException(status_code=404, detail="群聊不存在")
    return group


_VALID_REPLY_MODES = {"smart", "strict_mention", "all"}


def _normalize_reply_mode(reply_mode: Optional[str]) -> str:
    mode = (reply_mode or "smart").strip().lower()
    return mode if mode in _VALID_REPLY_MODES else "smart"


def _rank_members_for_turn(
    members: List[Character],
    *,
    recent_speaker_ids: Sequence[str] = (),
    content: str = "",
) -> List[Character]:
    recent_list = [str(x) for x in recent_speaker_ids if str(x).strip()]
    content_lower = (content or "").strip().lower()
    # Most recent speaker gets highest penalty so turns rotate across all members
    penalty_by_id: Dict[str, int] = {}
    total_recent = len(recent_list)
    for idx, sid in enumerate(recent_list):
        if sid not in penalty_by_id:
            penalty_by_id[sid] = total_recent - idx

    def sort_key(item: tuple[int, Character]) -> tuple[int, int, int]:
        orig_idx, m = item
        mid = str(m.id)
        name_l = (m.name or "").strip().lower()
        title_l = (m.title or "").strip().lower()
        boost = 0
        if content_lower:
            if name_l and name_l in content_lower:
                boost = 2
            elif title_l and len(title_l) >= 2 and title_l in content_lower:
                boost = 1
        recency_penalty = penalty_by_id.get(mid, 0)
        return (-boost, recency_penalty, orig_idx)

    return [m for _, m in sorted(enumerate(members), key=sort_key)]


def _select_responding_members(
    members: List[Character],
    mentions: List[str],
    *,
    reply_mode: str = "smart",
    recent_speaker_ids: Sequence[str] = (),
    content: str = "",
) -> List[Character]:
    mode = _normalize_reply_mode(reply_mode)
    by_id = {str(m.id): m for m in members}
    chosen: List[Character] = []
    for mid in mentions:
        if mid in by_id and by_id[mid] not in chosen:
            chosen.append(by_id[mid])
        if mode != "all" and len(chosen) >= 3:
            break

    ranked_all = _rank_members_for_turn(
        members, recent_speaker_ids=recent_speaker_ids, content=content
    )
    ranked_unchosen = [m for m in ranked_all if m not in chosen]

    if mode == "all":
        return (chosen + ranked_unchosen)[:5]

    if mode == "strict_mention":
        if chosen:
            return chosen[:3]
        return ranked_all[:1]

    # smart (default)
    if chosen:
        if len(chosen) == 1 and ranked_unchosen:
            return [chosen[0], ranked_unchosen[0]]
        return chosen[:3]
    return ranked_all[: min(3, max(1, len(members)))]


def _parse_group_bubbles(
    raw_text: str,
    speakers: Sequence[Union[Character, _GroupMemberSnapshot]],
    *,
    all_members: Optional[Sequence[Union[Character, _GroupMemberSnapshot]]] = None,
) -> List[Dict[str, Any]]:
    if not raw_text or not raw_text.strip() or not speakers:
        return []
    clean, _ = extract_clean_reply_and_status(raw_text or "")
    clean = re.sub(r"<(?:think|thinking|thought|reasoning)>.*?</(?:think|thinking|thought|reasoning)>", "", clean, flags=re.I | re.S)
    clean = re.sub(r"<(?:think|thinking|thought|reasoning)>.*$", "", clean, flags=re.I | re.S)
    clean = re.sub(r"</?(?:think|thinking|thought|reasoning)>", "", clean, flags=re.I)
    clean = re.sub(r"\[(?:status|mood):[^\]]*\]", "", clean, flags=re.I)
    clean = re.sub(r"\[(?:status|mood):[^\]]*$", "", clean, flags=re.I)
    if not clean.strip():
        return []

    lookup_pool = all_members if all_members else speakers
    by_id = {str(c.id).lower(): c for c in lookup_pool}
    by_name = {c.name.strip().lower(): c for c in lookup_pool}
    lines = [seg.strip() for seg in re.split(r"\n+|\|\|\|", clean) if seg and seg.strip()]

    bubbles: List[Dict[str, Any]] = []
    rr_idx = 0
    for line in lines:
        matched_char: Optional[Union[Character, _GroupMemberSnapshot]] = None
        body = line

        tag_match = re.match(r"^\[speaker:([^\]]+)\]\s*(.*)$", line, flags=re.I)
        if tag_match:
            key = tag_match.group(1).strip().lower()
            matched_char = by_id.get(key) or by_name.get(key)
            body = tag_match.group(2).strip()
        else:
            name_match = re.match(r"^([^：:\n]{1,24})[：:]\s*(.+)$", line)
            if name_match:
                cand = name_match.group(1).strip().lower()
                if cand in by_name:
                    matched_char = by_name[cand]
                    body = name_match.group(2).strip()

        if matched_char is None:
            matched_char = speakers[rr_idx % len(speakers)]
            rr_idx += 1

        wants_voice = bool(re.search(r"\[(?:voice|语音)\]", body, flags=re.I))
        stickers = re.findall(r"\[sticker:([a-zA-Z0-9_\-]+)\]", body, flags=re.I)
        text_only = re.sub(r"\[(?:voice|语音)\]", "", body, flags=re.I)
        text_only = re.sub(r"\[sticker:[^\]]*\]", "", text_only, flags=re.I)
        text_only = re.sub(r"\[sticker:[^\]]*$", "", text_only, flags=re.I).strip(" \"'“”‘’")

        if text_only:
            bubbles.append(
                {
                    "speakerCharacterId": str(matched_char.id),
                    "speakerName": matched_char.name,
                    "msgType": "text",
                    "content": text_only,
                    "payload": {"_wantsVoice": True} if wants_voice else {},
                }
            )
        for raw_st in stickers:
            st = _normalize_sticker_id(raw_st)
            if st:
                bubbles.append(
                    {
                        "speakerCharacterId": str(matched_char.id),
                        "speakerName": matched_char.name,
                        "msgType": "sticker",
                        "content": f"[{st}]",
                        "payload": {"stickerId": st},
                    }
                )
        if len(bubbles) >= 6:
            break
    return bubbles[:6]


def _fallback_group_bubbles(
    msg_type: str,
    content: str,
    payload: Dict[str, Any],
    speakers: Sequence[Union[Character, _GroupMemberSnapshot]],
) -> List[Dict[str, Any]]:
    bubbles: List[Dict[str, Any]] = []
    if msg_type == "sticker":
        label = str(payload.get("label") or content or "表情").strip()
        for idx, sp in enumerate(speakers[:2]):
            if idx == 0:
                bubbles.append(
                    {
                        "speakerCharacterId": str(sp.id),
                        "speakerName": sp.name,
                        "msgType": "text",
                        "content": f"哈哈哈哈这个「{label}」也太可爱了吧！",
                        "payload": {},
                    }
                )
            else:
                bubbles.append(
                    {
                        "speakerCharacterId": str(sp.id),
                        "speakerName": sp.name,
                        "msgType": "sticker",
                        "content": "[cheer_star]",
                        "payload": {"stickerId": "cheer_star"},
                    }
                )
        return bubbles

    snippet = (content or "").strip()[:24]
    for idx, sp in enumerate(speakers[:2]):
        reply = (
            f"收到啦！「{snippet}」我刚刚也在想呢～"
            if idx == 0 and snippet
            else "算我一个，大家一起聊才热闹嘛！"
        )
        bubbles.append(
            {
                "speakerCharacterId": str(sp.id),
                "speakerName": sp.name,
                "msgType": "text",
                "content": reply,
                "payload": {},
            }
        )
    return bubbles


def _fallback_nudge_bubbles(
    speakers: Sequence[Union[Character, _GroupMemberSnapshot]],
) -> List[Dict[str, Any]]:
    if not speakers:
        return []
    first = speakers[0]
    bubbles: List[Dict[str, Any]] = [
        {
            "speakerCharacterId": str(first.id),
            "speakerName": first.name,
            "msgType": "text",
            "content": "话说回来，大家今天过得怎么样呀～",
            "payload": {},
        }
    ]
    if len(speakers) > 1:
        second = speakers[1]
        bubbles.append(
            {
                "speakerCharacterId": str(second.id),
                "speakerName": second.name,
                "msgType": "text",
                "content": "我刚刚还想问呢，群里突然安静下来还有点不习惯！",
                "payload": {},
            }
        )
    return bubbles


async def _call_group_llm(
    db: Session,
    current_user: User,
    messages: List[Dict[str, str]],
    *,
    group_id: str,
    request_key: Optional[str],
    fingerprint: str,
    save_result: Callable[[CompanionGroup, str], Dict[str, Any]],
    temperature: float,
    max_tokens: int,
) -> Dict[str, Any]:
    request_id = uuid.uuid4().hex
    user_id = current_user.id
    if request_key:
        db.execute(
            delete(CompanionGroupRequestReceipt).where(
                CompanionGroupRequestReceipt.group_id == group_id,
                CompanionGroupRequestReceipt.request_key == request_key,
                CompanionGroupRequestReceipt.response_json == "",
                CompanionGroupRequestReceipt.created_at < _now() - timedelta(minutes=10),
            )
        )
        db.add(
            CompanionGroupRequestReceipt(
                group_id=group_id,
                request_key=request_key,
                fingerprint=fingerprint,
                request_id=request_id,
            )
        )
        try:
            db.commit()
        except IntegrityError:
            db.rollback()
            receipt = db.get(CompanionGroupRequestReceipt, (group_id, request_key))
            if not receipt or receipt.fingerprint != fingerprint:
                raise HTTPException(status_code=409, detail="请求标识已用于其他操作或参数")
            if not receipt.response_json:
                raise HTTPException(status_code=409, detail="请求正在处理中，请稍后刷新")
            return json.loads(receipt.response_json)

    held = False
    usage: Dict[str, Any] = {}
    raw = ""
    try:
        config = _companion_config(current_user)
        official_model, user_snapshot = _companion_target(db, current_user, config)
        model = OfficialModelSnapshot.from_model(official_model) if official_model else None
        has_key = bool(
            chatgpt_plan.for_user(current_user)
            or gemini_plan.for_user(current_user)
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
                        str(part)
                        async for part in stream_llm_completion(
                            messages,
                            temperature=temperature,
                            sampling={"max_tokens": max_tokens},
                            user=user_snapshot,
                            official_model=model,
                            usage_out=usage,
                        )
                    ]
                    raw = "".join(chunks).strip()
            except Exception:
                raw = ""
            if not raw and config.channel != "follow":
                raise HTTPException(502, "伴侣模型未返回内容，请检查模型接入或稍后重试")

        db.execute(
            update(CompanionGroup)
            .where(CompanionGroup.id == group_id)
            .values(name=CompanionGroup.name)
        )
        group = db.get(CompanionGroup, group_id)
        if group is None:
            raise HTTPException(status_code=404, detail="群聊不存在")
        result = save_result(group, raw)
        db.flush()
        billing = None
        if model and raw and not result["fallbackUsed"]:
            user = db.get(User, user_id)
            if user is None:
                raise HTTPException(status_code=404, detail="用户已不存在")
            try:
                billing = generation_hub.charge_official_usage(
                    request_id=request_id,
                    held=held,
                    db=db,
                    user=user,
                    official_model=model,
                    prompt_messages=messages,
                    raw_completion=raw,
                    usage_out=usage,
                    commit=False,
                )
            except ValueError as exc:
                raise HTTPException(status_code=402, detail=str(exc)) from exc
        elif held:
            release_hold(db, user_id, request_id)
        result["billing"] = billing
        if request_key:
            receipt = db.get(CompanionGroupRequestReceipt, (group_id, request_key))
            if not receipt or receipt.request_id != request_id:
                raise HTTPException(status_code=409, detail="群聊状态已变更，请刷新")
            receipt.response_json = json.dumps(result, ensure_ascii=False)
        db.commit()
        return result
    except (Exception, asyncio.CancelledError):
        db.rollback()
        if held:
            release_hold(db, user_id, request_id)
        if request_key:
            db.execute(
                delete(CompanionGroupRequestReceipt).where(
                    CompanionGroupRequestReceipt.group_id == group_id,
                    CompanionGroupRequestReceipt.request_key == request_key,
                    CompanionGroupRequestReceipt.request_id == request_id,
                    CompanionGroupRequestReceipt.response_json == "",
                )
            )
        db.commit()
        raise


def _collect_character_worldbook_snippet(
    db: Session,
    character: Character,
    query_text: str = "",
    *,
    max_chars: int = 800,
) -> str:
    """提取角色内嵌或绑定的世界书常驻/关键词条目，补充群聊背景设定。"""
    entries: List[Dict[str, Any]] = []
    if getattr(character, "embedded_lorebook_json", None):
        emb = _json_load(character.embedded_lorebook_json, [])
        if isinstance(emb, list):
            entries.extend(e for e in emb if isinstance(e, dict))

    comp_wb_id = (getattr(character, "companion_worldbook_id", "") or "").strip()
    if not entries and comp_wb_id:
        wb_map = _batch_load_worldbooks(db, [comp_wb_id])
        wb = wb_map.get(comp_wb_id)
        if wb is not None:
            wb_entries = _json_load(getattr(wb, "entries_json", "[]"), [])
            if isinstance(wb_entries, list):
                entries.extend(e for e in wb_entries if isinstance(e, dict))

    bound = _parse_bound_worldbooks(getattr(character, "bound_worldbooks_json", "") or "[]")
    wb_ids = [b["worldbookId"] for b in bound if b.get("enabled", True)]
    if wb_ids:
        wb_map = _batch_load_worldbooks(db, wb_ids)
        for b in bound:
            if not b.get("enabled", True):
                continue
            wb = wb_map.get(b["worldbookId"])
            if not wb:
                continue
            wb_entries = _json_load(getattr(wb, "entries_json", "[]"), [])
            if isinstance(wb_entries, list):
                entries.extend(e for e in wb_entries if isinstance(e, dict))

    if not entries:
        return ""

    query_l = (query_text or "").lower()
    picked: List[str] = []
    total_len = 0
    for e in entries:
        if e.get("enabled") is False or e.get("disable") is True:
            continue
        content = str(e.get("content") or "").strip()
        if not content:
            continue
        is_const = bool(e.get("isConstant") or e.get("constant"))
        keys = e.get("keys") or e.get("key") or []
        if isinstance(keys, str):
            keys = [k.strip() for k in keys.split(",") if k.strip()]
        key_hit = any(str(k).strip().lower() in query_l for k in keys if str(k).strip()) if query_l else False
        if not is_const and not key_hit:
            continue
        title = str(e.get("comment") or e.get("title") or "").strip()
        line = f"- {title}：{content}" if title else f"- {content}"
        if total_len + len(line) > max_chars and picked:
            break
        picked.append(line[:max_chars])
        total_len += len(line)
        if total_len >= max_chars:
            break

    if not picked:
        return ""
    return "【角色世界书设定参考】\n" + "\n".join(picked)


@dataclass
class _SpeakerTurnPlan:
    snapshot: _GroupMemberSnapshot
    system_prompt: str
    config: CompanionModelConfig
    temperature: float
    max_tokens: int
    persona_summary: str = ""


async def _call_group_llm_multi(
    db: Session,
    current_user: User,
    speaker_plans: List[_SpeakerTurnPlan],
    *,
    base_context: List[Dict[str, str]],
    user_prompt: str,
    group_id: str,
    request_key: Optional[str],
    fingerprint: str,
    all_members: Sequence[_GroupMemberSnapshot],
    save_result: Callable[[CompanionGroup, List[Dict[str, Any]], bool], Dict[str, Any]],
    official_tts_cfg: Optional[Dict[str, Any]] = None,
    user_tts_cfg: Optional[Dict[str, Any]] = None,
    user_asked_voice: bool = False,
) -> Dict[str, Any]:
    """按发言顺序依次使用各角色独立的模型/预设/人设生成群聊回复，并注入同轮前序发言上下文。"""
    request_id = uuid.uuid4().hex
    user_id = current_user.id
    if request_key:
        db.execute(
            delete(CompanionGroupRequestReceipt).where(
                CompanionGroupRequestReceipt.group_id == group_id,
                CompanionGroupRequestReceipt.request_key == request_key,
                CompanionGroupRequestReceipt.response_json == "",
                CompanionGroupRequestReceipt.created_at < _now() - timedelta(minutes=10),
            )
        )
        db.add(
            CompanionGroupRequestReceipt(
                group_id=group_id,
                request_key=request_key,
                fingerprint=fingerprint,
                request_id=request_id,
            )
        )
        try:
            db.commit()
        except IntegrityError:
            db.rollback()
            receipt = db.get(CompanionGroupRequestReceipt, (group_id, request_key))
            if not receipt or receipt.fingerprint != fingerprint:
                raise HTTPException(status_code=409, detail="请求标识已用于其他操作或参数")
            if not receipt.response_json:
                raise HTTPException(status_code=409, detail="请求正在处理中，请稍后刷新")
            return json.loads(receipt.response_json)

    held_items: List[tuple[str, OfficialModelSnapshot]] = []
    try:
        # 1. Pre-resolve all speaker model targets & reserve official holds while DB session is open
        resolved_targets: List[tuple[_SpeakerTurnPlan, Optional[OfficialModelSnapshot], Any, bool]] = []
        for idx, plan in enumerate(speaker_plans):
            official_model, user_snapshot = _companion_target(db, current_user, plan.config)
            model = OfficialModelSnapshot.from_model(official_model) if official_model else None
            has_key = bool(
                chatgpt_plan.for_user(current_user)
                or gemini_plan.for_user(current_user)
                or (model.api_key if model else resolve_llm_credentials(user_snapshot)[1]).strip()
            )
            sub_req_id = f"{request_id}_{idx}"
            if has_key and model:
                hold_msgs = [{"role": "system", "content": plan.system_prompt}] + base_context + [
                    {"role": "user", "content": user_prompt}
                ]
                try:
                    if reserve(db, user_id, sub_req_id, model, hold_msgs, plan.max_tokens):
                        held_items.append((sub_req_id, model))
                except ValueError as exc:
                    raise HTTPException(status_code=402, detail=str(exc)) from exc
            resolved_targets.append((plan, model, user_snapshot, has_key))

        db.close()

        # 2. Stream each speaker's turn sequentially so later speakers see earlier speakers' replies
        all_bubbles: List[Dict[str, Any]] = []
        round_context: List[Dict[str, str]] = []
        billing_records: List[Dict[str, Any]] = []
        speaker_outputs: List[tuple[int, _SpeakerTurnPlan, Optional[OfficialModelSnapshot], List[Dict[str, str]], str, Dict[str, Any], bool]] = []
        per_speaker_cap = 3

        for idx, (plan, model, user_snapshot, has_key) in enumerate(resolved_targets):
            if len(all_bubbles) >= 6:
                break
            msgs = (
                [{"role": "system", "content": plan.system_prompt}]
                + base_context
                + [{"role": "user", "content": user_prompt}]
                + round_context
            )
            usage: Dict[str, Any] = {}
            raw = ""
            if has_key:
                try:
                    async with asyncio.timeout(90):
                        chunks = [
                            str(part)
                            async for part in stream_llm_completion(
                                msgs,
                                temperature=plan.temperature,
                                sampling={"max_tokens": plan.max_tokens},
                                user=user_snapshot,
                                official_model=model,
                                usage_out=usage,
                            )
                        ]
                        raw = "".join(chunks).strip()
                except Exception:
                    raw = ""
                if not raw and plan.config.channel != "follow" and idx == 0:
                    raise HTTPException(502, "伴侣模型未返回内容，请检查模型接入或稍后重试")

            parsed = _parse_group_bubbles(
                raw, [plan.snapshot], all_members=all_members
            )[:per_speaker_cap]
            used = False
            if parsed:
                used = True
                speaker_voice_sent = False
                member_by_id = {m.id: m for m in all_members}
                for b in parsed:
                    pl = dict(b.get("payload") or {})
                    wants_voice = bool(pl.pop("_wantsVoice", False))
                    b["payload"] = pl
                    if b.get("msgType") != "text":
                        continue
                    sp_snap = member_by_id.get(str(b.get("speakerCharacterId") or ""), plan.snapshot)
                    v_mode = sp_snap.voice_reply_mode or "occasional"
                    should_voice = (
                        v_mode != "off"
                        and not speaker_voice_sent
                        and (wants_voice or v_mode == "always" or (user_asked_voice and idx == 0))
                    )
                    if should_voice:
                        s_res = await synthesize_companion_voice_bubble(
                            str(b.get("content") or ""),
                            character_name=sp_snap.name,
                            character_persona=plan.persona_summary,
                            voice_id=sp_snap.voice_id,
                            official_tts_cfg=official_tts_cfg,
                            user_tts_cfg=user_tts_cfg,
                        )
                        if s_res is not None:
                            b["msgType"] = "voice"
                            b["payload"] = {**pl, **s_res}
                            speaker_voice_sent = True
                all_bubbles.extend(parsed)
                for b in parsed:
                    txt = (b.get("content") or "").strip()
                    if txt:
                        round_context.append(
                            {"role": "assistant", "content": f"[{b['speakerName']}] {txt}"}
                        )
            speaker_outputs.append((idx, plan, model, msgs, raw, usage, used))

        all_bubbles = all_bubbles[:6]
        fallback_used = not all_bubbles

        db.execute(
            update(CompanionGroup)
            .where(CompanionGroup.id == group_id)
            .values(name=CompanionGroup.name)
        )
        group = db.get(CompanionGroup, group_id)
        if group is None:
            raise HTTPException(status_code=404, detail="群聊不存在")
        result = save_result(group, all_bubbles, fallback_used)
        db.flush()

        held_map = {sub_id: True for sub_id, _ in held_items}
        for idx, plan, model, msgs, raw, usage, used in speaker_outputs:
            sub_req_id = f"{request_id}_{idx}"
            was_held = held_map.pop(sub_req_id, False)
            if model and raw and used and not fallback_used:
                user = db.get(User, user_id)
                if user is None:
                    raise HTTPException(status_code=404, detail="用户已不存在")
                try:
                    b_rec = generation_hub.charge_official_usage(
                        request_id=sub_req_id,
                        held=was_held,
                        db=db,
                        user=user,
                        official_model=model,
                        prompt_messages=msgs,
                        raw_completion=raw,
                        usage_out=usage,
                        commit=False,
                    )
                    if b_rec:
                        billing_records.append(b_rec)
                except ValueError as exc:
                    raise HTTPException(status_code=402, detail=str(exc)) from exc
            elif was_held:
                release_hold(db, user_id, sub_req_id)

        # 若因单轮气泡数提前触顶而跳过了后续发言角色，必须释放其提前预扣的钱包暂留额度，杜绝 10 分钟余额冻结泄露
        for leftover_sub_id in list(held_map.keys()):
            release_hold(db, user_id, leftover_sub_id)

        result["billing"] = billing_records[0] if len(billing_records) == 1 else (billing_records or None)
        if request_key:
            receipt = db.get(CompanionGroupRequestReceipt, (group_id, request_key))
            if not receipt or receipt.request_id != request_id:
                raise HTTPException(status_code=409, detail="群聊状态已变更，请刷新")
            receipt.response_json = json.dumps(result, ensure_ascii=False)
        db.commit()
        return result
    except (Exception, asyncio.CancelledError):
        db.rollback()
        for sub_req_id, _ in held_items:
            try:
                release_hold(db, user_id, sub_req_id)
            except Exception:
                pass
        if request_key:
            db.execute(
                delete(CompanionGroupRequestReceipt).where(
                    CompanionGroupRequestReceipt.group_id == group_id,
                    CompanionGroupRequestReceipt.request_key == request_key,
                    CompanionGroupRequestReceipt.request_id == request_id,
                    CompanionGroupRequestReceipt.response_json == "",
                )
            )
        db.commit()
        raise


@router.get("/companion/groups")
def list_companion_groups(
    db: Session = Depends(get_db),
    user: User = Depends(get_current_user),
):
    groups = db.scalars(
        select(CompanionGroup)
        .where(CompanionGroup.user_id == user.id)
        .order_by(CompanionGroup.last_message_at.desc(), CompanionGroup.created_at.desc())
    ).all()
    items = []
    for g in groups:
        member_ids = [str(x) for x in (_json_load(g.member_ids_json, []) or [])]
        members = _load_group_members(db, user, member_ids)
        friend_map = _load_member_friends(db, user, members)
        items.append(_serialize_group(g, members, friend_map))
    return {"groups": items}


@router.post("/companion/groups")
def create_companion_group(
    body: CreateGroupRequest,
    db: Session = Depends(get_db),
    user: User = Depends(get_current_user),
):
    unique_ids: List[str] = []
    for cid in body.characterIds:
        clean_id = str(cid or "").strip()
        if clean_id and clean_id not in unique_ids:
            unique_ids.append(clean_id)
    if len(unique_ids) < 2 or len(unique_ids) > 5:
        raise HTTPException(status_code=400, detail="请选择 2 到 5 名角色发起群聊")

    members = [_get_accessible_character(db, user, cid) for cid in unique_ids]
    name = (body.name or "").strip()
    if not name:
        names = [m.name for m in members[:3]]
        name = "、".join(names) + (" 等" if len(members) > 3 else "") + "的小群"
        name = name[:120]

    group = CompanionGroup(
        id=f"cgrp_{uuid.uuid4().hex[:14]}",
        user_id=str(user.id),
        name=name,
        avatar_emoji=(body.avatarEmoji or "✨").strip()[:16] or "✨",
        member_ids_json=json.dumps([str(m.id) for m in members], ensure_ascii=False),
        last_message_preview="群聊已建立，发句话打个招呼吧～",
        last_message_at=_now(),
        created_at=_now(),
    )
    db.add(group)
    db.flush()

    welcome = CompanionGroupMessage(
        id=f"cgmsg_{uuid.uuid4().hex[:16]}",
        group_id=group.id,
        seq=1,
        role="assistant",
        speaker_character_id=str(members[0].id),
        speaker_name=members[0].name,
        msg_type="text",
        content=f"哈喽～大家都进群啦，今天想聊点什么呀？",
        payload_json="{}",
        created_at=_now(),
    )
    db.add(welcome)
    db.commit()
    friend_map = _load_member_friends(db, user, members)
    return {"group": _serialize_group(group, members, friend_map), "messages": [_serialize_group_message(welcome)]}


@router.get("/companion/groups/{group_id}/messages")
def get_companion_group_messages(
    group_id: str,
    db: Session = Depends(get_db),
    user: User = Depends(get_current_user),
):
    group = _get_user_group(db, user, group_id)
    member_ids = [str(x) for x in (_json_load(group.member_ids_json, []) or [])]
    members = _load_group_members(db, user, member_ids)
    messages = db.scalars(
        select(CompanionGroupMessage)
        .where(CompanionGroupMessage.group_id == group.id)
        .order_by(CompanionGroupMessage.seq.asc())
    ).all()
    friend_map = _load_member_friends(db, user, members)
    return {
        "group": _serialize_group(group, members, friend_map),
        "messages": [_serialize_group_message(m) for m in messages],
    }


@router.post("/companion/groups/{group_id}/send")
async def send_companion_group_message(
    group_id: str,
    body: SendGroupMessageRequest,
    request_key: Optional[str] = Header(None, alias="Idempotency-Key", min_length=1, max_length=128),
    db: Session = Depends(get_db),
    user: User = Depends(get_current_user),
):
    group = _get_user_group(db, user, group_id)
    if body.msgType not in _GROUP_VISIBLE_TYPES:
        raise HTTPException(status_code=400, detail="不支持的消息类型")
    member_ids = [str(x) for x in (_json_load(group.member_ids_json, []) or [])]
    members = _load_group_members(db, user, member_ids)
    if not members:
        raise HTTPException(status_code=400, detail="群聊暂无可用角色")

    history_rows = db.scalars(
        select(CompanionGroupMessage)
        .where(CompanionGroupMessage.group_id == group.id)
        .order_by(CompanionGroupMessage.seq.desc())
        .limit(24)
    ).all()
    recent_speaker_ids = [
        str(r.speaker_character_id)
        for r in history_rows[:8]
        if r.role == "assistant" and str(r.speaker_character_id or "").strip()
    ]

    # 也支持从文本中提取 @角色名
    mentions = [str(x) for x in (body.mentions or []) if str(x).strip()]
    if body.content:
        for m in members:
            if f"@{m.name}" in body.content and str(m.id) not in mentions:
                mentions.append(str(m.id))
    reply_mode = _normalize_reply_mode(body.replyMode)
    speakers = _select_responding_members(
        members,
        mentions,
        reply_mode=reply_mode,
        recent_speaker_ids=recent_speaker_ids,
        content=body.content,
    )
    context: List[Dict[str, str]] = []
    for row in reversed(history_rows):
        txt = (row.content or "").strip()
        if not txt:
            continue
        if row.role == "assistant":
            speaker_tag = row.speaker_name or "群友"
            context.append({"role": "assistant", "content": f"[{speaker_tag}] {txt}"})
        else:
            context.append({"role": "user", "content": txt})

    user_payload = dict(body.payload or {})
    reply_to = body.replyTo or (user_payload.get("replyTo") if isinstance(user_payload.get("replyTo"), dict) else None)
    if reply_to:
        user_payload["replyTo"] = reply_to
    if mentions:
        user_payload["mentions"] = mentions
    user_prompt = _describe_user_event_for_prompt(body.msgType, body.content, user_payload)
    if reply_to and str(reply_to.get("content") or "").strip():
        quoted = str(reply_to.get("content") or "").strip()[:120]
        user_prompt = f"【用户引用回复了「{quoted}」】\n{user_prompt}"

    friend_map = _load_member_friends(db, user, members)
    member_snapshots = [_snapshot_member(m, friend_map.get(str(m.id))) for m in members]
    speaker_snapshots = [_snapshot_member(s, friend_map.get(str(s.id))) for s in speakers]
    roster_desc = "\n".join(
        f"- id={m.id}，名字={m.name}（{m.title or '群友'}）：{(m.system_persona or m.tagline or '')[:140]}"
        for m in members
    )

    speaker_plans: List[_SpeakerTurnPlan] = []
    for s, s_snap in zip(speakers, speaker_snapshots):
        s_friend = friend_map.get(str(s.id))
        char_cfg, eff_preset_id = _resolve_companion_config_for_character(db, user, s, s_friend)
        preset_cfg = _resolve_companion_preset(db, user, eff_preset_id, default_max_tokens=420)
        preset_block = (
            f"\n【参考文风预设（仅作语气参考）】\n{preset_cfg['stylePrompt']}\n"
            if preset_cfg["stylePrompt"]
            else ""
        )
        memory = _collect_shared_tavern_memory(
            db, user, s, getattr(s_friend, "companion_memory_note", "") if s_friend else ""
        )
        wb_block = _collect_character_worldbook_snippet(db, s, body.content)
        persona_full = (s.system_persona or s.tagline or "").strip()
        s_prompt = (
            f"你现在在手机群聊「{group.name}」里扮演角色「{s.name}」（{s.title or '群友'}），和群友及用户日常聊天。\n"
            f"你的完整人设：{persona_full}\n\n"
            f"{memory['promptBlock']}\n"
            f"{wb_block}\n"
            f"{preset_block}\n"
            f"同群其他成员（供你呼应或吐槽）：\n{roster_desc}\n\n"
            "【群聊回复格式要求】\n"
            f"1. 你本轮只以「{s.name}」的身份发言，输出 1 到 2 条短消息（每条占一行，使用 `[speaker:{s.id}] 消息内容` 格式）。\n"
            "2. 口语化、自然接上前面群友或用户的话，每条 5~45 字，严禁输出 `<think>` 思考过程或长篇小说动作旁白。\n"
            "3. 可在消息里附带一个贴纸标签（如 `[sticker:shocked_fox]`、`[sticker:laugh_cry]`、`[sticker:blush_shy]`、`[sticker:hug_cat]`、`[sticker:cheers_milk_tea]`、`[sticker:sparkle_star]`）。"
            + ("\n4. 如想发一条语音消息，可在该条内容前加 `[voice]` 标签（每轮最多 1 条语音）。" if s_snap.voice_reply_mode != "off" else "")
        )
        speaker_plans.append(
            _SpeakerTurnPlan(
                snapshot=s_snap,
                system_prompt=s_prompt,
                config=char_cfg,
                temperature=preset_cfg["temperature"],
                max_tokens=preset_cfg["maxTokens"],
                persona_summary=persona_full[:300],
            )
        )

    def save_group_reply(
        group_obj: CompanionGroup,
        parsed_bubbles: List[Dict[str, Any]],
        fallback_used: bool,
    ) -> Dict[str, Any]:
        if fallback_used:
            parsed_bubbles = _fallback_group_bubbles(body.msgType, body.content, user_payload, speaker_snapshots)

        seq_cursor = (
            db.scalar(
                select(func.max(CompanionGroupMessage.seq)).where(
                    CompanionGroupMessage.group_id == group_obj.id
                )
            )
            or 0
        )
        user_msg = CompanionGroupMessage(
            id=f"cgmsg_{uuid.uuid4().hex[:16]}",
            group_id=group_obj.id,
            seq=seq_cursor + 1,
            role="user",
            speaker_character_id="",
            speaker_name="我",
            msg_type=body.msgType,
            content=body.content,
            payload_json=json.dumps(user_payload, ensure_ascii=False),
            created_at=_now(),
        )
        db.add(user_msg)
        seq_cursor += 1

        assistant_msgs: List[CompanionGroupMessage] = []
        for b in parsed_bubbles:
            seq_cursor += 1
            item = CompanionGroupMessage(
                id=f"cgmsg_{uuid.uuid4().hex[:16]}",
                group_id=group_obj.id,
                seq=seq_cursor,
                role="assistant",
                speaker_character_id=b["speakerCharacterId"],
                speaker_name=b["speakerName"],
                msg_type=b["msgType"],
                content=b["content"],
                payload_json=json.dumps(b["payload"], ensure_ascii=False),
                created_at=_now(),
            )
            db.add(item)
            assistant_msgs.append(item)

        preview = ""
        for m in reversed(assistant_msgs):
            if m.content.strip():
                prefix = f"{m.speaker_name}: " if m.speaker_name else ""
                preview = f"{prefix}{m.content.strip()}"[:120]
                break
        group_obj.last_message_preview = preview or "群里有新消息"
        group_obj.last_message_at = _now()
        return {
            "group": _serialize_group(group_obj, member_snapshots),
            "userMessage": _serialize_group_message(user_msg),
            "assistantMessages": [_serialize_group_message(m) for m in assistant_msgs],
            "fallbackUsed": fallback_used,
        }

    return await _call_group_llm_multi(
        db,
        user,
        speaker_plans,
        base_context=context,
        user_prompt=user_prompt,
        group_id=group.id,
        request_key=request_key,
        fingerprint=_request_fingerprint("group_send", body.model_dump()),
        all_members=member_snapshots,
        save_result=save_group_reply,
        official_tts_cfg=get_official_tts_config(db),
        user_tts_cfg=_get_user_tts_config(user),
        user_asked_voice=_user_requested_voice(body.content),
    )


@router.post("/companion/groups/{group_id}/nudge")
async def nudge_companion_group(
    group_id: str,
    body: Optional[NudgeGroupRequest] = None,
    request_key: Optional[str] = Header(None, alias="Idempotency-Key", min_length=1, max_length=128),
    db: Session = Depends(get_db),
    user: User = Depends(get_current_user),
):
    group = _get_user_group(db, user, group_id)
    member_ids = [str(x) for x in (_json_load(group.member_ids_json, []) or [])]
    members = _load_group_members(db, user, member_ids)
    if not members:
        raise HTTPException(status_code=400, detail="群聊暂无可用角色")

    history_rows = db.scalars(
        select(CompanionGroupMessage)
        .where(CompanionGroupMessage.group_id == group.id)
        .order_by(CompanionGroupMessage.seq.desc())
        .limit(24)
    ).all()
    recent_speaker_ids = [
        str(r.speaker_character_id)
        for r in history_rows[:8]
        if r.role == "assistant" and str(r.speaker_character_id or "").strip()
    ]
    reply_mode = _normalize_reply_mode(body.replyMode if body else "smart")
    speakers = _select_responding_members(
        members,
        [],
        reply_mode=reply_mode,
        recent_speaker_ids=recent_speaker_ids,
    )
    if reply_mode != "all":
        speakers = speakers[:2] if len(speakers) >= 2 else speakers

    context: List[Dict[str, str]] = []
    for row in reversed(history_rows):
        txt = (row.content or "").strip()
        if not txt:
            continue
        if row.role == "assistant":
            speaker_tag = row.speaker_name or "群友"
            context.append({"role": "assistant", "content": f"[{speaker_tag}] {txt}"})
        else:
            context.append({"role": "user", "content": txt})

    friend_map = _load_member_friends(db, user, members)
    member_snapshots = [_snapshot_member(m, friend_map.get(str(m.id))) for m in members]
    speaker_snapshots = [_snapshot_member(s, friend_map.get(str(s.id))) for s in speakers]
    roster_desc = "\n".join(
        f"- id={m.id}，名字={m.name}（{m.title or '群友'}）：{(m.system_persona or m.tagline or '')[:140]}"
        for m in members
    )
    nudge_prompt = "（群内自然续聊 1~2 句即可）"
    speaker_plans: List[_SpeakerTurnPlan] = []
    for s, s_snap in zip(speakers, speaker_snapshots):
        s_friend = friend_map.get(str(s.id))
        char_cfg, eff_preset_id = _resolve_companion_config_for_character(db, user, s, s_friend)
        preset_cfg = _resolve_companion_preset(db, user, eff_preset_id, default_max_tokens=360)
        preset_block = (
            f"\n【参考文风预设（仅作语气参考）】\n{preset_cfg['stylePrompt']}\n"
            if preset_cfg["stylePrompt"]
            else ""
        )
        memory = _collect_shared_tavern_memory(
            db, user, s, getattr(s_friend, "companion_memory_note", "") if s_friend else ""
        )
        wb_block = _collect_character_worldbook_snippet(db, s, "")
        persona_full = (s.system_persona or s.tagline or "").strip()
        s_prompt = (
            f"你现在在手机群聊「{group.name}」里扮演角色「{s.name}」（{s.title or '群友'}），正在群里自然续聊。\n"
            f"你的完整人设：{persona_full}\n\n"
            f"{memory['promptBlock']}\n"
            f"{wb_block}\n"
            f"{preset_block}\n"
            f"同群其他成员：\n{roster_desc}\n\n"
            "【群聊续聊格式要求】\n"
            f"1. 群里刚刚安静了一会儿，请只以「{s.name}」的身份自然接上一句日常吐槽、关心或话题延续（1 条消息，使用 `[speaker:{s.id}] 消息内容` 格式）。\n"
            "2. 口语化、短平快，5~40 字，不要假装用户刚发了新消息，严禁输出 `<think>` 思考过程。"
        )
        speaker_plans.append(
            _SpeakerTurnPlan(
                snapshot=s_snap,
                system_prompt=s_prompt,
                config=char_cfg,
                temperature=preset_cfg["temperature"],
                max_tokens=min(360, preset_cfg["maxTokens"]),
            )
        )

    def save_nudge_reply(
        group_obj: CompanionGroup,
        parsed_bubbles: List[Dict[str, Any]],
        fallback_used: bool,
    ) -> Dict[str, Any]:
        parsed_bubbles = parsed_bubbles[:3]
        if fallback_used:
            parsed_bubbles = _fallback_nudge_bubbles(speaker_snapshots)

        seq_cursor = (
            db.scalar(
                select(func.max(CompanionGroupMessage.seq)).where(
                    CompanionGroupMessage.group_id == group_obj.id
                )
            )
            or 0
        )
        assistant_msgs: List[CompanionGroupMessage] = []
        for b in parsed_bubbles:
            seq_cursor += 1
            item = CompanionGroupMessage(
                id=f"cgmsg_{uuid.uuid4().hex[:16]}",
                group_id=group_obj.id,
                seq=seq_cursor,
                role="assistant",
                speaker_character_id=b["speakerCharacterId"],
                speaker_name=b["speakerName"],
                msg_type=b["msgType"],
                content=b["content"],
                payload_json=json.dumps(b["payload"], ensure_ascii=False),
                created_at=_now(),
            )
            db.add(item)
            assistant_msgs.append(item)

        preview = ""
        for m in reversed(assistant_msgs):
            if m.content.strip():
                prefix = f"{m.speaker_name}: " if m.speaker_name else ""
                preview = f"{prefix}{m.content.strip()}"[:120]
                break
        if preview:
            group_obj.last_message_preview = preview
        group_obj.last_message_at = _now()
        return {
            "group": _serialize_group(group_obj, member_snapshots),
            "assistantMessages": [_serialize_group_message(m) for m in assistant_msgs],
            "fallbackUsed": fallback_used,
        }

    return await _call_group_llm_multi(
        db,
        user,
        speaker_plans,
        base_context=context,
        user_prompt=nudge_prompt,
        group_id=group.id,
        request_key=request_key,
        fingerprint=_request_fingerprint("group_nudge", {"replyMode": reply_mode}),
        all_members=member_snapshots,
        save_result=save_nudge_reply,
        official_tts_cfg=get_official_tts_config(db),
        user_tts_cfg=_get_user_tts_config(user),
    )


@router.delete("/companion/groups/{group_id}/messages")
def clear_companion_group_messages(
    group_id: str,
    db: Session = Depends(get_db),
    user: User = Depends(get_current_user),
):
    group = _get_user_group(db, user, group_id)
    db.execute(
        delete(CompanionGroupMessage).where(CompanionGroupMessage.group_id == group.id)
    )
    group.last_message_preview = "已清空群聊记录"
    db.commit()
    return {"cleared": True}


@router.delete("/companion/groups/{group_id}")
def delete_companion_group(
    group_id: str,
    db: Session = Depends(get_db),
    user: User = Depends(get_current_user),
):
    group = _get_user_group(db, user, group_id)
    db.delete(group)
    db.commit()
    return {"deleted": True}
