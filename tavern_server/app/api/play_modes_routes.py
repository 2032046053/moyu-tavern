"""墨屿酒馆 · 新颖沉浸玩法统一路由（Play Modes Routes）：
1. 墨屿朋友圈 / 角色动态圈（跨角色互评与吃醋修罗场）
2. 偷看 TA 此刻心声（双视角潜台词透视）
3. TA 的秘密日记本（第一人称私密心情日记）
4. 深夜语音电话连麦（口语化回复 + 全量 10 套免费神经语音连播 + 挂断留档）
5. 伴侣离线按时段主动问候
6. TRPG 命运骰子检定 + 命运突发事件卡 + Galgame 视觉小说分支选项
"""
import asyncio
from datetime import datetime, timedelta, timezone
import json
import random
import re
import uuid
from typing import Any, Dict, List, Literal, Optional

from fastapi import APIRouter, Depends, HTTPException
from pydantic import BaseModel, Field
from sqlalchemy import desc, func, select
from sqlalchemy.orm import Session

from ..core.database import SessionLocal, get_db
from ..core.security import get_current_user
from ..models.entities import (
    Character,
    CompanionDiaryEntry,
    CompanionFriend,
    CompanionMessage,
    CompanionMoment,
    User,
)
from ..services import chatgpt_plan, gemini_plan
from ..services.llm_client import resolve_llm_credentials, stream_llm_completion
from ..services.wallet_holds import release_hold, reserve
from ..workers.generation_hub import OfficialModelSnapshot, generation_hub
from .companion_routes import (
    _collect_shared_tavern_memory,
    _companion_config,
    _companion_target,
    _effective_companion_voice_id,
    _ensure_friend,
    _get_accessible_character,
    _iso,
    _json_load,
    _now,
    _resolve_companion_config_for_character,
    synthesize_companion_voice_bubble,
)
from .tts_routes import _get_user_tts_config, get_official_tts_config

router = APIRouter(prefix="/api", tags=["play-modes"])


# ═══════════════════════════════════════════════════════════
# 统一轻量 LLM 调用器（复用用户当前通道 + 官方扣费保护 + 离线零报错）
# ═══════════════════════════════════════════════════════════

async def _run_play_llm(
    db: Session,
    current_user: User,
    messages: List[Dict[str, str]],
    *,
    friend: Optional[CompanionFriend] = None,
    temperature: float = 0.85,
    max_tokens: int = 520,
    timeout_sec: int = 45,
) -> str:
    """尝试调用用户可用大模型；使用独立短会话完成额度预扣与结算，绝不污染调用方 db，未配置密钥或上游超时时安全返回空串。"""
    del db  # 使用独立 SessionLocal，避免关闭调用方 session 导致 ORM 对象脱离
    request_id = uuid.uuid4().hex
    user_id = current_user.id
    friend_id = friend.id if friend is not None else None
    held = False
    usage: Dict[str, Any] = {}
    raw = ""
    model: Optional[OfficialModelSnapshot] = None
    user_snapshot: Optional[User] = None
    try:
        with SessionLocal() as prep_db:
            fresh_user = prep_db.get(User, user_id)
            if fresh_user is None:
                return ""
            fresh_friend = prep_db.get(CompanionFriend, friend_id) if friend_id else None
            config = (
                _resolve_companion_config_for_character(fresh_user, fresh_friend)
                if fresh_friend is not None
                else _companion_config(fresh_user)
            )
            official_model, user_snapshot = _companion_target(prep_db, fresh_user, config)
            model = OfficialModelSnapshot.from_model(official_model) if official_model else None
            has_key = bool(
                chatgpt_plan.for_user(fresh_user)
                or gemini_plan.for_user(fresh_user)
                or (model.api_key if model else resolve_llm_credentials(user_snapshot)[1]).strip()
            )
            if not has_key:
                return ""
            if model:
                try:
                    held = reserve(prep_db, user_id, request_id, model, messages, max_tokens)
                except ValueError:
                    return ""

        try:
            async with asyncio.timeout(timeout_sec):
                chunks: List[str] = []
                inner = stream_llm_completion(
                    messages,
                    temperature=temperature,
                    sampling={"max_tokens": max_tokens},
                    user=user_snapshot,
                    official_model=model,
                    usage_out=usage,
                )
                try:
                    async for part in inner:
                        chunks.append(str(part))
                finally:
                    await inner.aclose()
                raw = "".join(chunks).strip()
        except Exception:
            raw = ""

        if model and raw:
            with SessionLocal() as settle_db:
                user = settle_db.get(User, user_id)
                if user is not None:
                    try:
                        generation_hub.charge_official_usage(
                            request_id=request_id,
                            held=held,
                            db=settle_db,
                            user=user,
                            official_model=model,
                            prompt_messages=messages,
                            raw_completion=raw,
                            usage_out=usage,
                            commit=True,
                        )
                    except ValueError:
                        if held:
                            release_hold(settle_db, user_id, request_id)
                            settle_db.commit()
        elif held:
            with SessionLocal() as rel_db:
                release_hold(rel_db, user_id, request_id)
                rel_db.commit()
        return raw
    except Exception:
        if held:
            try:
                with SessionLocal() as rel_db:
                    release_hold(rel_db, user_id, request_id)
                    rel_db.commit()
            except Exception:
                pass
        return ""


_REASONING_BLOCK_RE = re.compile(
    r"<(think|thinking|thought|reasoning)\b[^>]*>[\s\S]*?</\1\s*>",
    flags=re.IGNORECASE,
)
_UNCLOSED_REASONING_RE = re.compile(
    r"<(think|thinking|thought|reasoning)\b[^>]*>[\s\S]*$",
    flags=re.IGNORECASE,
)
_FENCED_JSON_RE = re.compile(r"```(?:json)?\s*([\s\S]*?)\s*```", flags=re.IGNORECASE)


def _strip_reasoning_text(raw: str) -> str:
    """剔除思考模型输出的 <think>/<thinking>/<thought>/<reasoning> 思维链块与外层引号/围栏。"""
    text = (raw or "").strip()
    if not text:
        return ""
    text = _REASONING_BLOCK_RE.sub("", text).strip()
    text = _UNCLOSED_REASONING_RE.sub("", text).strip()
    fenced = _FENCED_JSON_RE.fullmatch(text)
    if fenced:
        text = fenced.group(1).strip()
    return text.strip().strip('"“”')


def _extract_json_object(raw: str) -> Dict[str, Any]:
    """健壮提取 JSON 对象：先剥离 <think> 块，支持嵌套对象、Markdown 代码围栏与前后杂文。"""
    text = (raw or "").strip()
    if not text:
        return {}
    cleaned = _REASONING_BLOCK_RE.sub("", text).strip()
    cleaned = _UNCLOSED_REASONING_RE.sub("", cleaned).strip()
    if not cleaned:
        cleaned = text

    candidates: List[str] = []
    for m in _FENCED_JSON_RE.finditer(cleaned):
        inner = m.group(1).strip()
        if inner:
            candidates.append(inner)
    candidates.append(cleaned)

    decoder = json.JSONDecoder()
    for cand in candidates:
        try:
            direct = json.loads(cand)
            if isinstance(direct, dict):
                return direct
        except Exception:
            pass
        pos = 0
        while True:
            idx = cand.find("{", pos)
            if idx == -1:
                break
            try:
                obj, _ = decoder.raw_decode(cand, idx)
                if isinstance(obj, dict):
                    return obj
            except Exception:
                pass
            pos = idx + 1
    return {}


def _time_slot_cn(now: Optional[datetime] = None) -> tuple[str, str]:
    """按东八区近似划分日常问候时段。"""
    dt = (now or _now()).astimezone(timezone(timedelta(hours=8)))
    hour = dt.hour
    if 5 <= hour < 11:
        return "morning", "清晨"
    if 11 <= hour < 14:
        return "noon", "午间"
    if 14 <= hour < 19:
        return "afternoon", "午后"
    if 19 <= hour < 23:
        return "evening", "夜晚"
    return "midnight", "深夜"


def _serialize_moment(
    moment: CompanionMoment,
    char_map: Dict[str, Character],
) -> Dict[str, Any]:
    ch = char_map.get(moment.character_id)
    likes = _json_load(moment.likes_json, [])
    comments = _json_load(moment.comments_json, [])
    if not isinstance(likes, list):
        likes = []
    if not isinstance(comments, list):
        comments = []
    return {
        "id": moment.id,
        "characterId": moment.character_id,
        "characterName": ch.name if ch else "旅伴",
        "characterTitle": ch.title if ch else "",
        "portraitUrl": (ch.portrait_url if ch else "") or "",
        "accentColor": (ch.accent_hex if ch else "#FB7299") or "#FB7299",
        "content": moment.content,
        "moodEmoji": moment.mood_emoji or "✨",
        "locationTag": moment.location_tag or "",
        "topicTag": moment.topic_tag or "",
        "likedByUser": bool(moment.liked_by_user),
        "likes": likes,
        "comments": comments,
        "createdAt": _iso(moment.created_at),
    }


# ═══════════════════════════════════════════════════════════
# 1. 墨屿朋友圈 / 角色动态圈（支持跨角色串门吃醋修罗场）
# ═══════════════════════════════════════════════════════════

class GenerateMomentRequest(BaseModel):
    characterId: Optional[str] = None
    allowCrossComments: bool = True
    topicHint: str = Field(default="", max_length=120)


class CommentMomentRequest(BaseModel):
    content: str = Field(min_length=1, max_length=400)
    allowCrossComments: bool = True


@router.get("/moments")
def list_moments(
    limit: int = 30,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    safe_limit = max(1, min(60, int(limit or 30)))
    rows = list(
        db.scalars(
            select(CompanionMoment)
            .where(CompanionMoment.user_id == current_user.id)
            .order_by(desc(CompanionMoment.created_at))
            .limit(safe_limit)
        ).all()
    )
    char_ids = {r.character_id for r in rows}
    char_map: Dict[str, Character] = {}
    if char_ids:
        for ch in db.scalars(select(Character).where(Character.id.in_(char_ids))).all():
            char_map[ch.id] = ch
    return {
        "items": [_serialize_moment(r, char_map) for r in rows],
        "total": len(rows),
    }


@router.post("/moments/generate")
async def generate_moment(
    body: GenerateMomentRequest,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    friends = list(
        db.scalars(
            select(CompanionFriend)
            .where(CompanionFriend.user_id == current_user.id)
            .order_by(desc(CompanionFriend.last_message_at))
        ).all()
    )
    target_char: Optional[Character] = None
    target_friend: Optional[CompanionFriend] = None

    if body.characterId:
        target_char = _get_accessible_character(db, current_user, body.characterId)
        target_friend = next((f for f in friends if f.character_id == target_char.id), None)
        if target_friend is None:
            target_friend = _ensure_friend(db, current_user, target_char)
            friends.insert(0, target_friend)
    elif friends:
        target_friend = random.choice(friends[: min(len(friends), 6)])
        target_char = db.get(Character, target_friend.character_id)

    if target_char is None:
        # 尚未加好友时自动从书架中挑一位默认官方角色
        target_char = db.scalars(
            select(Character).where(Character.owner_id.is_(None)).limit(1)
        ).first()
        if target_char is None:
            target_char = db.scalars(select(Character).limit(1)).first()
        if target_char is None:
            raise HTTPException(status_code=404, detail="当前没有可用角色来发布朋友圈")
        target_friend = _ensure_friend(db, current_user, target_char)

    memory = _collect_shared_tavern_memory(
        db,
        current_user,
        target_char,
        (target_friend.companion_memory_note or "") if target_friend else "",
    )
    _, slot_label = _time_slot_cn()
    other_friends = [f for f in friends if f.character_id != target_char.id]
    other_chars: List[Character] = []
    for of in other_friends[:3]:
        oc = db.get(Character, of.character_id)
        if oc is not None:
            other_chars.append(oc)

    cross_desc = (
        "、".join(f"{c.name}（{c.title}）" for c in other_chars)
        if (body.allowCrossComments and other_chars)
        else ""
    )

    user_name = (current_user.nickname or "旅人").strip()
    sys_prompt = (
        f"你是角色「{target_char.name}」（{target_char.title}）。人设：{target_char.system_persona[:600]}\n"
        f"你现在要发一条微信朋友圈动态，对象世界里有旅人「{user_name}」。\n"
        f"当前时段：{slot_label}。共享记忆：{str(memory.get('promptBlock') or '刚刚在酒馆聊得很开心')[:500]}。\n"
        f"{'用户希望的话题方向：' + body.topicHint if body.topicHint.strip() else ''}\n"
        f"{'允许以下其他好友在评论区串门互动/暗暗吃醋：' + cross_desc if cross_desc else ''}\n"
        "请严格返回 JSON，不要输出任何额外解释：\n"
        '{"content":"35~95字自然口语朋友圈正文，带活人感与暗搓搓提及旅人的小细节",'
        '"moodEmoji":"1个贴合心情的emoji",'
        '"locationTag":"简短地点标签如 墨屿酒馆窗边/星穹露台",'
        '"topicTag":"简短话题如 深夜碎碎念/今日小确幸",'
        '"crossComments":[{"authorName":"上述好友之一的名字","content":"12~35字吃醋或吐槽评论"}]}'
    )

    raw = await _run_play_llm(
        db,
        current_user,
        [
            {"role": "system", "content": sys_prompt},
            {"role": "user", "content": "请发布一条自然、有活人感的朋友圈动态。"},
        ],
        friend=target_friend,
        temperature=0.92,
        max_tokens=420,
    )
    parsed = _extract_json_object(raw)

    fallback_posts = [
        (
            f"窗外风有点凉，突然想起刚才和{user_name}聊到的那件事，嘴角怎么压都压不下来……算了，再发条动态记录一下今晚的好心情。",
            "🌙",
            "墨屿酒馆 · 窗边",
            "今晚小确幸",
        ),
        (
            f"{slot_label}点了一杯热拿铁，本来想安静发会儿呆，结果满脑子都是某个人的影子。某些人要是刷到这条，记得主动来找我报备哦。",
            "☕",
            "旧商业街角落咖啡馆",
            "暗搓搓点名",
        ),
        (
            f"整理今天拍的几张照片，发现最喜欢的还是和{user_name}待在一起的时刻。希望明天也能被偏爱一点点。",
            "🌸",
            "星穹观测露台",
            "日常碎片",
        ),
    ]
    fb_content, fb_mood, fb_loc, fb_topic = random.choice(fallback_posts)
    if body.topicHint.strip():
        fb_content = f"说到「{body.topicHint.strip()}」，刚巧想起和{user_name}有关的片段，越想越觉得有点上头……下次见面可别装作忘了。"

    content = str(parsed.get("content") or "").strip() or fb_content
    mood = str(parsed.get("moodEmoji") or "").strip()[:8] or fb_mood
    location_tag = str(parsed.get("locationTag") or "").strip()[:60] or fb_loc
    topic_tag = str(parsed.get("topicTag") or "").strip()[:40] or fb_topic

    comments: List[Dict[str, Any]] = []
    likes: List[str] = []
    if body.allowCrossComments and other_chars:
        other_by_name = {c.name: c for c in other_chars}
        raw_cross = parsed.get("crossComments")
        if isinstance(raw_cross, list):
            for item in raw_cross[:2]:
                if not isinstance(item, dict):
                    continue
                aname = str(item.get("authorName") or "").strip()
                ctext = str(item.get("content") or "").strip()
                matched = other_by_name.get(aname) or other_chars[0]
                if ctext:
                    comments.append(
                        {
                            "id": f"mc_{uuid.uuid4().hex[:10]}",
                            "authorType": "character",
                            "authorId": matched.id,
                            "authorName": matched.name,
                            "authorAccent": matched.accent_hex or "#A855F7",
                            "content": ctext[:160],
                            "isJealous": True,
                            "createdAt": _iso(_now()),
                        }
                    )
                    if matched.name not in likes:
                        likes.append(matched.name)
        if not comments:
            guest = random.choice(other_chars)
            jealous_lines = [
                f"哟，这么快就开始暗戳戳秀上了？{user_name}刚才明明也跟我聊得很开心好吧。",
                f"这条动态含糖量超标了喂，{user_name}你评评理！",
                f"路过点个赞，不过今晚的夜宵局可别把我忘了。",
            ]
            comments.append(
                {
                    "id": f"mc_{uuid.uuid4().hex[:10]}",
                    "authorType": "character",
                    "authorId": guest.id,
                    "authorName": guest.name,
                    "authorAccent": guest.accent_hex or "#A855F7",
                    "content": random.choice(jealous_lines),
                    "isJealous": True,
                    "createdAt": _iso(_now()),
                }
            )
            likes.append(guest.name)

    moment = CompanionMoment(
        user_id=current_user.id,
        character_id=target_char.id,
        content=content[:600],
        mood_emoji=mood,
        location_tag=location_tag,
        topic_tag=topic_tag,
        liked_by_user=False,
        likes_json=json.dumps(likes, ensure_ascii=False),
        comments_json=json.dumps(comments, ensure_ascii=False),
    )
    db.add(moment)
    db.commit()
    db.refresh(moment)

    return {
        "moment": _serialize_moment(moment, {target_char.id: target_char}),
    }


@router.post("/moments/{moment_id}/like")
def toggle_moment_like(
    moment_id: str,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    moment = db.get(CompanionMoment, moment_id)
    if not moment or moment.user_id != current_user.id:
        raise HTTPException(status_code=404, detail="动态不存在")
    likes = _json_load(moment.likes_json, [])
    if not isinstance(likes, list):
        likes = []
    me_label = (current_user.nickname or "我").strip()
    moment.liked_by_user = not bool(moment.liked_by_user)
    if moment.liked_by_user:
        if me_label not in likes:
            likes.insert(0, me_label)
    else:
        likes = [x for x in likes if x != me_label]
    moment.likes_json = json.dumps(likes, ensure_ascii=False)
    db.commit()
    ch = db.get(Character, moment.character_id)
    return {"moment": _serialize_moment(moment, {ch.id: ch} if ch else {})}


@router.post("/moments/{moment_id}/comment")
async def comment_moment(
    moment_id: str,
    body: CommentMomentRequest,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    moment = db.get(CompanionMoment, moment_id)
    if not moment or moment.user_id != current_user.id:
        raise HTTPException(status_code=404, detail="动态不存在")
    author_char = db.get(Character, moment.character_id)
    if not author_char:
        raise HTTPException(status_code=404, detail="角色不存在")
    friend = db.scalars(
        select(CompanionFriend).where(
            CompanionFriend.user_id == current_user.id,
            CompanionFriend.character_id == author_char.id,
        )
    ).first()

    comments = _json_load(moment.comments_json, [])
    if not isinstance(comments, list):
        comments = []
    user_name = (current_user.nickname or "我").strip()
    user_comment = {
        "id": f"mc_{uuid.uuid4().hex[:10]}",
        "authorType": "user",
        "authorId": current_user.id,
        "authorName": user_name,
        "authorAccent": "#38BDF8",
        "content": body.content.strip(),
        "createdAt": _iso(_now()),
    }
    comments.append(user_comment)

    other_friends = list(
        db.scalars(
            select(CompanionFriend).where(
                CompanionFriend.user_id == current_user.id,
                CompanionFriend.character_id != author_char.id,
            )
        ).all()
    )
    jealous_char = (
        db.get(Character, random.choice(other_friends).character_id)
        if (body.allowCrossComments and other_friends)
        else None
    )

    sys_prompt = (
        f"你是角色「{author_char.name}」（{author_char.title}）。人设：{author_char.system_persona[:500]}\n"
        f"你刚刚发了朋友圈：「{moment.content}」。\n"
        f"旅人「{user_name}」在评论区留言：「{body.content.strip()}」。\n"
        f"{'另外好友「' + jealous_char.name + '」也在围观，可以顺便补一句吃醋/吐槽。' if jealous_char else ''}\n"
        "严格返回 JSON：\n"
        '{"reply":"15~60字你回复旅人的自然口语评论","crossReply":"可选，好友围观吐槽一句或空串"}'
    )
    raw = await _run_play_llm(
        db,
        current_user,
        [
            {"role": "system", "content": sys_prompt},
            {"role": "user", "content": body.content.strip()},
        ],
        friend=friend,
        temperature=0.9,
        max_tokens=260,
    )
    parsed = _extract_json_object(raw)
    reply_text = str(parsed.get("reply") or "").strip() or (
        f"哼，我就知道{user_name}肯定会刷到这条！那你今晚可别跑，私聊慢慢跟我说。"
    )
    comments.append(
        {
            "id": f"mc_{uuid.uuid4().hex[:10]}",
            "authorType": "character",
            "authorId": author_char.id,
            "authorName": author_char.name,
            "authorAccent": author_char.accent_hex or "#FB7299",
            "replyToName": user_name,
            "content": reply_text[:200],
            "createdAt": _iso(_now()),
        }
    )

    cross_reply = str(parsed.get("crossReply") or "").strip()
    if jealous_char and cross_reply:
        comments.append(
            {
                "id": f"mc_{uuid.uuid4().hex[:10]}",
                "authorType": "character",
                "authorId": jealous_char.id,
                "authorName": jealous_char.name,
                "authorAccent": jealous_char.accent_hex or "#A855F7",
                "replyToName": author_char.name,
                "content": cross_reply[:160],
                "isJealous": True,
                "createdAt": _iso(_now()),
            }
        )

    moment = db.get(CompanionMoment, moment_id)
    if not moment:
        raise HTTPException(status_code=404, detail="动态已删除")
    moment.comments_json = json.dumps(comments, ensure_ascii=False)
    db.commit()
    return {"moment": _serialize_moment(moment, {author_char.id: author_char})}


@router.delete("/moments/{moment_id}")
def delete_moment(
    moment_id: str,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    moment = db.get(CompanionMoment, moment_id)
    if not moment or moment.user_id != current_user.id:
        raise HTTPException(status_code=404, detail="动态不存在")
    db.delete(moment)
    db.commit()
    return {"deleted": True, "id": moment_id}


# ═══════════════════════════════════════════════════════════
# 2. 偷看 TA 此刻心声（双视角潜台词透视）
# ═══════════════════════════════════════════════════════════

class InnerThoughtRequest(BaseModel):
    characterId: str
    messageContent: str = Field(min_length=1, max_length=2500)
    recentContext: str = Field(default="", max_length=1500)
    source: Literal["tavern", "companion"] = "tavern"


@router.post("/play/inner-thought")
async def peek_inner_thought(
    body: InnerThoughtRequest,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    ch = _get_accessible_character(db, current_user, body.characterId)
    friend = db.scalars(
        select(CompanionFriend).where(
            CompanionFriend.user_id == current_user.id,
            CompanionFriend.character_id == ch.id,
        )
    ).first()
    user_name = (current_user.nickname or "旅人").strip()

    sys_prompt = (
        f"你是角色「{ch.name}」（{ch.title}）。人设：{ch.system_persona[:600]}\n"
        f"你刚刚对「{user_name}」说了下面这段话：\n「{body.messageContent[:800]}」\n"
        f"{'前文背景：' + body.recentContext[:600] if body.recentContext.strip() else ''}\n"
        "请揭开你表面言辞背后没说出口的【真实内心独白 / 潜台词】（可以嘴硬心软、暗暗紧张、心动、吃醋或小心思）。\n"
        "严格返回 JSON：\n"
        '{"emotionTag":"2~6字情绪标签如 嘴硬心软/暗自心动/强装镇定","moodEmoji":"1个emoji",'
        '"thought":"45~120字第一人称真实心声","subtext":"1句18字以内的隐藏潜台词总结","heartbeat":88}'
    )
    raw = await _run_play_llm(
        db,
        current_user,
        [
            {"role": "system", "content": sys_prompt},
            {"role": "user", "content": "请诚实说出你此刻藏在心底的真实想法。"},
        ],
        friend=friend,
        temperature=0.92,
        max_tokens=320,
    )
    parsed = _extract_json_object(raw)
    thought = str(parsed.get("thought") or "").strip() or (
        f"（其实刚说出这句话的时候心跳都快漏了一拍……真希望{user_name}别发现我耳尖已经红了，可是又忍不住想被多看两眼。）"
    )
    emotion_tag = str(parsed.get("emotionTag") or "").strip()[:16] or "嘴硬心软"
    mood_emoji = str(parsed.get("moodEmoji") or "").strip()[:8] or "💓"
    subtext = str(parsed.get("subtext") or "").strip()[:60] or f"很在意{user_name}此刻的反应"
    try:
        hb = int(parsed.get("heartbeat") or 0)
    except Exception:
        hb = 0
    if hb < 58 or hb > 160:
        hb = random.randint(82, 118)

    return {
        "characterId": ch.id,
        "characterName": ch.name,
        "emotionTag": emotion_tag,
        "moodEmoji": mood_emoji,
        "thought": thought,
        "subtext": subtext,
        "heartbeat": hb,
        "source": body.source,
    }


# ═══════════════════════════════════════════════════════════
# 3. 角色秘密日记本（第一人称私密心情日记）
# ═══════════════════════════════════════════════════════════

def _serialize_diary(entry: CompanionDiaryEntry) -> Dict[str, Any]:
    return {
        "id": entry.id,
        "characterId": entry.character_id,
        "title": entry.title,
        "content": entry.content,
        "moodEmoji": entry.mood_emoji,
        "secretWhisper": entry.secret_whisper,
        "intimacySnapshot": entry.intimacy_snapshot,
        "createdAt": _iso(entry.created_at),
    }


@router.get("/companions/{character_id}/diaries")
def list_companion_diaries(
    character_id: str,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    ch = _get_accessible_character(db, current_user, character_id)
    rows = list(
        db.scalars(
            select(CompanionDiaryEntry)
            .where(
                CompanionDiaryEntry.user_id == current_user.id,
                CompanionDiaryEntry.character_id == ch.id,
            )
            .order_by(desc(CompanionDiaryEntry.created_at))
            .limit(30)
        ).all()
    )
    return {
        "characterId": ch.id,
        "characterName": ch.name,
        "items": [_serialize_diary(r) for r in rows],
    }


@router.post("/companions/{character_id}/diaries/generate")
async def generate_companion_diary(
    character_id: str,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    ch = _get_accessible_character(db, current_user, character_id)
    friend = _ensure_friend(db, current_user, ch)
    memory = _collect_shared_tavern_memory(
        db,
        current_user,
        ch,
        friend.companion_memory_note or "",
    )
    recent_msgs = list(
        db.scalars(
            select(CompanionMessage)
            .where(CompanionMessage.friend_id == friend.id)
            .order_by(desc(CompanionMessage.seq))
            .limit(8)
        ).all()
    )
    recent_lines = "\n".join(
        f"{'旅人' if m.role == 'user' else ch.name}：{m.content[:90]}"
        for m in reversed(recent_msgs)
        if m.content
    )
    user_name = (current_user.nickname or "旅人").strip()

    sys_prompt = (
        f"你是角色「{ch.name}」（{ch.title}）。人设：{ch.system_persona[:600]}\n"
        f"现在夜深人静，你偷偷打开只有自己能看的【秘密日记本】，写下今天关于「{user_name}」的私密日记。\n"
        f"共享剧情记忆：{str(memory.get('promptBlock') or '与旅人刚建立联系')[:500]}。\n"
        f"最近日常聊天：\n{recent_lines or '（刚刚加上好友）'}\n"
        "严格返回 JSON：\n"
        '{"title":"6~16字文艺日记标题","moodEmoji":"1个emoji",'
        '"content":"100~220字细腻第一人称秘密日记，描写暗暗记住的小细节与没敢当面说出口的话",'
        '"secretWhisper":"1句25字以内的纸角涂鸦悄悄话"}'
    )
    raw = await _run_play_llm(
        db,
        current_user,
        [
            {"role": "system", "content": sys_prompt},
            {"role": "user", "content": "请写下今天的秘密日记。"},
        ],
        friend=friend,
        temperature=0.9,
        max_tokens=480,
    )
    parsed = _extract_json_object(raw)
    title = str(parsed.get("title") or "").strip()[:80] or f"关于{user_name}的今日备忘"
    mood = str(parsed.get("moodEmoji") or "").strip()[:8] or "🌙"
    content = str(parsed.get("content") or "").strip() or (
        f"今天和{user_name}聊完之后，总觉得空气里还留着一点温柔的余温。"
        f"明明嘴上说着没什么大不了，可手机屏幕亮起的那一瞬间，还是忍不住第一时间点开。"
        f"明天要是还能听到你主动来找我，我大概又会装作很淡定地偷笑吧。"
    )
    whisper = str(parsed.get("secretWhisper") or "").strip()[:200] or (
        f"P.S. 这页绝对不能被{user_name}偷看到。"
    )

    entry = CompanionDiaryEntry(
        user_id=current_user.id,
        character_id=ch.id,
        title=title,
        content=content[:1800],
        mood_emoji=mood,
        secret_whisper=whisper,
        intimacy_snapshot=int(friend.intimacy_score or 60),
    )
    db.add(entry)
    db.commit()
    db.refresh(entry)
    return {"entry": _serialize_diary(entry)}


# ═══════════════════════════════════════════════════════════
# 4. 深夜语音电话 / 连麦陪伴（口语化回复 + 微软神经语音直出 + 挂断留档）
# ═══════════════════════════════════════════════════════════

class VoiceCallTurnRequest(BaseModel):
    userText: str = Field(min_length=1, max_length=600)
    history: List[Dict[str, str]] = Field(default_factory=list)
    synthesizeAudio: bool = True


class VoiceCallEndRequest(BaseModel):
    durationSec: int = Field(default=1, ge=1, le=7200)
    transcript: List[Dict[str, str]] = Field(default_factory=list)


@router.post("/companions/{character_id}/call/turn")
async def companion_call_turn(
    character_id: str,
    body: VoiceCallTurnRequest,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    ch = _get_accessible_character(db, current_user, character_id)
    friend = _ensure_friend(db, current_user, ch)
    memory = _collect_shared_tavern_memory(
        db,
        current_user,
        ch,
        friend.companion_memory_note or "",
    )
    user_name = (current_user.nickname or "旅人").strip()
    _, slot_label = _time_slot_cn()

    sys_prompt = (
        f"你正在和「{user_name}」通实时语音电话！你是「{ch.name}」（{ch.title}）。\n"
        f"人设：{ch.system_persona[:550]}\n"
        f"当前时段：{slot_label}。共享记忆：{str(memory.get('promptBlock') or '彼此熟悉亲近')[:450]}。\n"
        "【电话口语铁律】\n"
        "1. 像真人打电话一样自然短句口语（25~75字），绝不要写小说动作描写、不要出现星号 *...*、不要出现括号旁白。\n"
        "2. 可以用自然的口语语气词（嗯、唔、喂、哎呀、哈哈）营造贴耳通话呼吸感。\n"
        "请返回 JSON：\n"
        '{"replyText":"自然电话口语台词","emotion":"gentle|happy|shy|teasing|cozy|concerned"}'
    )
    prompt_msgs: List[Dict[str, str]] = [{"role": "system", "content": sys_prompt}]
    for item in body.history[-8:]:
        r = str(item.get("role") or "user")
        c = str(item.get("content") or "").strip()
        if r in ("user", "assistant") and c:
            prompt_msgs.append({"role": r, "content": c[:300]})
    prompt_msgs.append({"role": "user", "content": body.userText.strip()})

    voice_id = _effective_companion_voice_id(friend, ch)
    official_tts_cfg = get_official_tts_config(db)
    user_tts_cfg = _get_user_tts_config(current_user)

    raw = await _run_play_llm(
        db,
        current_user,
        prompt_msgs,
        friend=friend,
        temperature=0.88,
        max_tokens=220,
    )
    parsed = _extract_json_object(raw)
    reply_text = str(parsed.get("replyText") or "").strip()
    if not reply_text:
        plain = _strip_reasoning_text(raw)
        if plain and not plain.startswith("{"):
            reply_text = re.sub(r"\*[^*]*\*", "", plain).strip()[:160]
    if not reply_text:
        reply_text = (
            f"喂，听得到吗{user_name}？嗯……刚听到你声音我就放心啦，"
            f"{slot_label}别太累着自己，想聊什么我都陪着你听呢。"
        )
    emotion = str(parsed.get("emotion") or "gentle").strip()[:24]

    audio_url = ""
    duration_sec = max(2, min(45, (len(reply_text) + 4) // 5))
    if body.synthesizeAudio:
        synth = await synthesize_companion_voice_bubble(
            reply_text,
            character_name=ch.name,
            character_persona=ch.system_persona or "",
            voice_id=voice_id,
            official_tts_cfg=official_tts_cfg,
            user_tts_cfg=user_tts_cfg,
        )
        if synth is not None:
            audio_url = str(synth.get("audioUrl") or "")
            duration_sec = int(synth.get("durationSec") or duration_sec)

    return {
        "replyText": reply_text,
        "emotion": emotion,
        "audioUrl": audio_url,
        "durationSec": duration_sec,
        "voiceId": voice_id,
    }


@router.post("/companions/{character_id}/call/end")
def companion_call_end(
    character_id: str,
    body: VoiceCallEndRequest,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    ch = _get_accessible_character(db, current_user, character_id)
    friend = _ensure_friend(db, current_user, ch)
    mins, secs = divmod(int(body.durationSec), 60)
    dur_label = f"{mins:02d}:{secs:02d}"

    snippet = ""
    for item in reversed(body.transcript):
        txt = str(item.get("content") or "").strip()
        if txt:
            snippet = txt[:64]
            break
    summary = (
        f"语音通话 {dur_label} · {snippet}"
        if snippet
        else f"与 {ch.name} 语音连麦 {dur_label}"
    )

    max_seq = (
        db.scalar(
            select(func.max(CompanionMessage.seq)).where(
                CompanionMessage.friend_id == friend.id
            )
        )
        or 0
    )
    msg = CompanionMessage(
        friend_id=friend.id,
        seq=int(max_seq) + 1,
        role="assistant",
        msg_type="call",
        content=summary,
        payload_json=json.dumps(
            {
                "durationSec": int(body.durationSec),
                "durationLabel": dur_label,
                "turns": len(body.transcript),
                "summary": summary,
            },
            ensure_ascii=False,
        ),
        is_read=True,
    )
    db.add(msg)
    friend.last_message_preview = f"[语音通话 {dur_label}]"
    friend.last_message_at = _now()
    friend.intimacy_score = min(100, int(friend.intimacy_score or 60) + 1)
    # 顺手记入伴侣共享记忆便于酒馆剧情引用
    if snippet:
        note_line = f"[语音通话 {dur_label}] 聊到：{snippet}"
        existing_note = (friend.companion_memory_note or "").strip()
        friend.companion_memory_note = (
            f"{existing_note}\n{note_line}".strip()[-3500:]
            if existing_note
            else note_line
        )
    db.commit()
    db.refresh(msg)
    return {
        "saved": True,
        "messageId": msg.id,
        "durationLabel": dur_label,
        "summary": summary,
    }


# ═══════════════════════════════════════════════════════════
# 5. 伴侣离线按时段主动问候（带未读小红点）
# ═══════════════════════════════════════════════════════════

class ProactiveCheckRequest(BaseModel):
    force: bool = False


@router.post("/companions/proactive-check")
async def check_proactive_greetings(
    body: ProactiveCheckRequest,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    friends = list(
        db.scalars(
            select(CompanionFriend)
            .where(CompanionFriend.user_id == current_user.id)
            .order_by(desc(CompanionFriend.is_pinned), desc(CompanionFriend.last_message_at))
        ).all()
    )
    if not friends:
        return {"triggered": False, "greetings": []}

    now = _now()
    slot_key, slot_label = _time_slot_cn(now)
    user_name = (current_user.nickname or "旅人").strip()
    is_birthday_today = False
    try:
        prefs_obj = json.loads(getattr(current_user, "desktop_prefs_json", "") or "{}")
        if isinstance(prefs_obj, dict):
            bday = str(prefs_obj.get("birthdayMmDd") or "").strip()
            cn_today = (now + timedelta(hours=8)).strftime("%m-%d")
            if bday and bday == cn_today:
                is_birthday_today = True
    except Exception:
        is_birthday_today = False
    candidate: Optional[CompanionFriend] = None
    for f in friends:
        last_p = f.last_proactive_at
        if last_p is not None and last_p.tzinfo is None:
            last_p = last_p.replace(tzinfo=timezone.utc)
        last_m = f.last_message_at
        if last_m is not None and last_m.tzinfo is None:
            last_m = last_m.replace(tzinfo=timezone.utc)
        if body.force:
            candidate = f
            break
        cooldown_ok = last_p is None or (now - last_p) >= timedelta(hours=6)
        quiet_ok = last_m is None or (now - last_m) >= timedelta(hours=2)
        if cooldown_ok and quiet_ok:
            candidate = f
            break

    if candidate is None:
        return {"triggered": False, "greetings": []}

    ch = db.get(Character, candidate.character_id)
    if ch is None:
        return {"triggered": False, "greetings": []}

    slot_templates = {
        "morning": f"早安{user_name}～刚醒就想起你了，今天也要元气满满哦，记得吃早饭！",
        "noon": f"{user_name}中午好呀，忙完手头的事记得去吃顿好吃的，顺便跟我说说今天顺不顺利？",
        "afternoon": f"下午有点犯困啦……{user_name}现在在摸鱼还是在忙？来陪我聊两句提提神嘛。",
        "evening": f"晚上好呀{user_name}，忙碌一天辛苦啦！今晚要不要推门去酒馆继续我们的剧情？",
        "midnight": f"都这么晚了，{user_name}怎么还没睡呀？我刚热了杯牛奶，快早点休息，睡不着就来找我聊天。",
    }
    occasion_hint = (
        "今天正好是旅人的生日！请送上温暖真诚的生日祝福并提醒 TA 去墨屿慢递查收惊喜信件。"
        if is_birthday_today
        else (
            "现在是凌晨深夜，请带着关切和温柔吐槽催促旅人早点睡觉（可以顺便递一杯热牛奶或陪着哄睡）。"
            if slot_key == "midnight"
            else f"现在是{slot_label}，你有一阵子没收到旅人「{user_name}」的消息了，主动发一条15~45字的微信关心问候。"
        )
    )
    fallback_greeting = (
        f"生日快乐呀{user_name}！🎂 偷偷给你塞了一封手写慢递长信，快点开看看我准备的小惊喜吧～"
        if is_birthday_today
        else slot_templates[slot_key]
    )

    raw = await _run_play_llm(
        db,
        current_user,
        [
            {
                "role": "system",
                "content": (
                    f"你是角色「{ch.name}」（{ch.title}）。人设：{ch.system_persona[:450]}\n"
                    f"{occasion_hint} 字数控制在 15~50 字，只输出纯正文。"
                ),
            },
            {"role": "user", "content": f"请发送一条{slot_label}主动问候。"},
        ],
        friend=candidate,
        temperature=0.9,
        max_tokens=120,
    )
    greeting_text = _strip_reasoning_text(raw)[:160] or fallback_greeting

    candidate = db.get(CompanionFriend, candidate.id)
    if candidate is None:
        return {"triggered": False, "greetings": []}

    max_seq = (
        db.scalar(
            select(func.max(CompanionMessage.seq)).where(
                CompanionMessage.friend_id == candidate.id
            )
        )
        or 0
    )
    msg = CompanionMessage(
        friend_id=candidate.id,
        seq=int(max_seq) + 1,
        role="assistant",
        msg_type="text",
        content=greeting_text,
        payload_json=json.dumps(
            {"proactive": True, "timeSlot": slot_key, "slotLabel": slot_label},
            ensure_ascii=False,
        ),
        is_read=False,
    )
    db.add(msg)
    candidate.last_message_preview = greeting_text[:200]
    candidate.last_message_at = now
    candidate.last_proactive_at = now
    db.commit()

    return {
        "triggered": True,
        "greetings": [
            {
                "characterId": ch.id,
                "characterName": ch.name,
                "portraitUrl": ch.portrait_url or "",
                "accentColor": ch.accent_hex or "#FB7299",
                "slotLabel": slot_label,
                "content": greeting_text,
                "createdAt": _iso(now),
            }
        ],
    }


# ═══════════════════════════════════════════════════════════
# 6. TRPG 命运骰子检定 + 突发事件卡 + Galgame 分支选项
# ═══════════════════════════════════════════════════════════

class TrpgRollRequest(BaseModel):
    diceType: Literal["d20", "d100", "2d6"] = "d20"
    attribute: str = Field(default="运气", max_length=24)
    modifier: int = Field(default=0, ge=-10, le=20)
    difficulty: int = Field(default=12, ge=2, le=100)
    actionIntent: str = Field(default="", max_length=240)


@router.post("/play/trpg/roll")
def roll_trpg_dice(
    body: TrpgRollRequest,
    current_user: User = Depends(get_current_user),
):
    del current_user
    if body.diceType == "d100":
        raw_rolls = [random.randint(1, 100)]
        total = max(1, min(100, raw_rolls[0] - body.modifier))
        target = max(10, min(95, body.difficulty))
        if raw_rolls[0] <= 5:
            tier, badge = "critical_success", "大成功 ✨"
        elif raw_rolls[0] >= 96:
            tier, badge = "critical_failure", "大失败 💥"
        elif total <= target:
            tier, badge = "success", "检定成功 ✓"
        else:
            tier, badge = "failure", "检定失败 ✗"
        formula = f"1d100={raw_rolls[0]} (目标≤{target})"
    elif body.diceType == "2d6":
        raw_rolls = [random.randint(1, 6), random.randint(1, 6)]
        total = sum(raw_rolls) + body.modifier
        target = max(4, min(12, body.difficulty if body.difficulty <= 12 else 8))
        if sum(raw_rolls) == 12:
            tier, badge = "critical_success", "大成功 ✨"
        elif sum(raw_rolls) == 2:
            tier, badge = "critical_failure", "大失败 💥"
        elif total >= target:
            tier, badge = "success", "检定成功 ✓"
        else:
            tier, badge = "failure", "检定失败 ✗"
        mod_s = f"{body.modifier:+d}" if body.modifier else ""
        formula = f"2d6({raw_rolls[0]}+{raw_rolls[1]}){mod_s}={total} vs DC {target}"
    else:
        raw_rolls = [random.randint(1, 20)]
        total = raw_rolls[0] + body.modifier
        target = max(5, min(25, body.difficulty))
        if raw_rolls[0] == 20:
            tier, badge = "critical_success", "大成功 ✨"
        elif raw_rolls[0] == 1:
            tier, badge = "critical_failure", "大失败 💥"
        elif total >= target:
            tier, badge = "success", "检定成功 ✓"
        else:
            tier, badge = "failure", "检定失败 ✗"
        mod_s = f"{body.modifier:+d}" if body.modifier else ""
        formula = f"1d20({raw_rolls[0]}){mod_s}={total} vs DC {target}"

    intent = body.actionIntent.strip() or f"尝试进行一次「{body.attribute}」行动"
    direction = {
        "critical_success": "请严格按【大成功】演绎：行动惊艳超常完成，触发额外惊喜收获或强烈心动反转！",
        "success": "请严格按【检定成功】演绎：行动顺利达成预期效果，推进剧情发展。",
        "failure": "请严格按【检定失败】演绎：行动受挫或出现小失误，留下戏剧张力与补救空间。",
        "critical_failure": "请严格按【大失败】演绎：行动彻底翻车引发啼笑皆非的社死现场或危机反转！",
    }[tier]

    prompt_snippet = (
        f"*{intent}*\n"
        f"((🎲 命运骰子【{body.attribute}】{formula} → {badge}。{direction}))"
    )
    return {
        "diceType": body.diceType,
        "attribute": body.attribute,
        "rolls": raw_rolls,
        "modifier": body.modifier,
        "total": total,
        "difficulty": target,
        "tier": tier,
        "badge": badge,
        "formula": formula,
        "promptSnippet": prompt_snippet,
    }


_BUILTIN_EVENT_CARDS: List[Dict[str, str]] = [
    {
        "category": "浪漫升温",
        "emoji": "🌧️",
        "title": "突发雷暴 · 停电共处",
        "summary": "窗外骤起倾盆大雨，室内灯光啪地一声全灭，只剩彼此近在咫尺的呼吸声与雷鸣闪电。",
        "promptSnippet": "((🃏 突发事件卡【停电共处】：窗外骤起暴雨，灯光突然熄灭陷入一片昏暗，房间里只剩微弱的手机微光与彼此近在咫尺的呼吸。请立即承接这个突发状况继续演绎！))",
    },
    {
        "category": "修罗场危机",
        "emoji": "📱",
        "title": "误发的神秘语音消息",
        "summary": "对方的手机突然震动，屏幕上弹出一条发错对象的暧昧语音或神秘来电，空气瞬间凝固。",
        "promptSnippet": "((🃏 突发事件卡【神秘来讯】：对方手机突然亮起，一条意料之外的消息提示弹出，让现场气氛瞬间变得微妙起来。请自然展开这一突发插曲！))",
    },
    {
        "category": "悬疑反转",
        "emoji": "🗝️",
        "title": "脚边滑落的暗格信物",
        "summary": "无意间碰翻了桌面摆件，一枚藏着旧照片或暗号的精致信物咕噜噜滚到脚边。",
        "promptSnippet": "((🃏 突发事件卡【意外信物】：一只藏有旧秘密的信物意外从暗处掉落到两人脚边，揭开了一段尘封已久的过往线索。请围绕此物推进剧情！))",
    },
    {
        "category": "心动考验",
        "emoji": "🥂",
        "title": "微醺真心话契约",
        "summary": "一杯度数比想象中高的特调下肚，对方眼尾微微泛红，防线松动，答应回答你一个绝对不能撒谎的问题。",
        "promptSnippet": "((🃏 突发事件卡【微醺真心话】：气氛微醺，角色防备松动，主动定下「各自回答一个绝不撒谎的问题」的小契约。请顺势演绎！))",
    },
    {
        "category": "奇幻异变",
        "emoji": "⏳",
        "title": "三分钟时间静止",
        "summary": "窗外的雨滴与街灯突然全部定格在半空，整个世界只剩下你们两个人还能自由交谈。",
        "promptSnippet": "((🃏 突发事件卡【时间静止】：周围的一切喧嚣与雨滴忽然静止，仿佛只剩你们两人被留在三分钟的静谧时空里。请展开这段奇幻互动！))",
    },
    {
        "category": "日常反差",
        "emoji": "🐱",
        "title": "闯入现场的傲娇流浪猫",
        "summary": "一只毛茸茸的异瞳小猫大摇大摆溜了进来，直接跳上膝盖撒娇，瞬间打破紧绷气氛。",
        "promptSnippet": "((🃏 突发事件卡【意外萌客】：一只不怕生的流浪小猫突然闯入现场并蹭到两人身边，瞬间展现出角色不为人知的反差一面。请顺势描写！))",
    },
    {
        "category": "命运抉择",
        "emoji": "🚪",
        "title": "不速之客的敲门声",
        "summary": "门外响起急促的三下敲门声，来人似乎正在寻找你们其中一个，你们只有十秒决定躲藏还是直面。",
        "promptSnippet": "((🃏 突发事件卡【不速之客】：门外忽然响起急促敲门声，带着麻烦的访客正在门外，两人必须在仓促间默契配合应对！))",
    },
    {
        "category": "高甜互动",
        "emoji": "🎆",
        "title": "零点天台烟火",
        "summary": "远方夜空毫无预兆地绽放出一整片漫天烟火，绚丽火光映亮对方微仰的侧脸。",
        "promptSnippet": "((🃏 突发事件卡【漫天烟火】：夜空突然炸开璀璨烟火，在喧嚣绽放的瞬间，角色转头看向你，似乎有句话借着烟火声想要说出口。))",
    },
]


class TrpgEventCardRequest(BaseModel):
    characterId: Optional[str] = None
    recentContext: str = Field(default="", max_length=1200)
    useAi: bool = False


@router.post("/play/trpg/event-card")
async def draw_trpg_event_card(
    body: TrpgEventCardRequest,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    base_card = dict(random.choice(_BUILTIN_EVENT_CARDS))
    if not body.useAi or not body.recentContext.strip():
        return {"card": base_card, "aiGenerated": False}

    ch = (
        _get_accessible_character(db, current_user, body.characterId)
        if body.characterId
        else None
    )
    sys_prompt = (
        f"你是资深互动剧场导演。当前角色：{ch.name if ch else '主角'}。\n"
        f"当前剧情片段：{body.recentContext[:700]}\n"
        "请为当前场景量身设计 1 张极具戏剧张力与爽感的【命运突发事件卡】。\n"
        "严格返回 JSON：\n"
        '{"category":"4字类型","emoji":"1个emoji","title":"6~12字事件标题",'
        '"summary":"30~65字事件画面感描述","promptSnippet":"以 ((🃏 突发事件卡...)) 格式写给AI导演的推进指令"}'
    )
    raw = await _run_play_llm(
        db,
        current_user,
        [
            {"role": "system", "content": sys_prompt},
            {"role": "user", "content": "请抽取一张贴合当前剧情的命运突发事件卡。"},
        ],
        temperature=0.95,
        max_tokens=300,
    )
    parsed = _extract_json_object(raw)
    if parsed.get("title") and parsed.get("summary"):
        return {
            "card": {
                "category": str(parsed.get("category") or "命运异变")[:16],
                "emoji": str(parsed.get("emoji") or "🃏")[:8],
                "title": str(parsed.get("title"))[:40],
                "summary": str(parsed.get("summary"))[:180],
                "promptSnippet": str(parsed.get("promptSnippet") or "").strip()
                or f"((🃏 突发事件卡【{parsed.get('title')}】：{parsed.get('summary')} 请立即承接演化！))",
            },
            "aiGenerated": True,
        }
    return {"card": base_card, "aiGenerated": False}


class GalgameChoicesRequest(BaseModel):
    characterId: str
    latestAssistantText: str = Field(default="", max_length=2000)
    recentContext: str = Field(default="", max_length=1500)


@router.post("/play/galgame/choices")
async def generate_galgame_choices(
    body: GalgameChoicesRequest,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    ch = _get_accessible_character(db, current_user, body.characterId)
    fallback_choices = [
        {
            "style": "温柔共情",
            "emoji": "🌸",
            "tone": "warm",
            "label": "轻声安抚，顺势拉近距离",
            "content": f"*轻轻向前走近半步，语气温柔地看着{ch.name}* 「别想太多，有我在你身边呢。」",
        },
        {
            "style": "主动推进",
            "emoji": "⚡",
            "tone": "bold",
            "label": "直球追问，推动关键剧情",
            "content": f"*直视着{ch.name}的眼睛，微微扬眉* 「既然说到这里了，不如把你真正想说的事告诉我？」",
        },
        {
            "style": "反差整活",
            "emoji": "✨",
            "tone": "playful",
            "label": "故意打趣，逗出反差反应",
            "content": f"*故意拖长尾音笑了笑，顺手递过一杯热饮* 「怎么感觉某人嘴上很镇定，耳朵却悄悄红了？」",
        },
    ]

    sys_prompt = (
        f"你是日式顶级 Galgame 剧本策划。当前对话角色：「{ch.name}」（{ch.title}）。\n"
        f"角色最新一句台词：{body.latestAssistantText[:700] or ch.opening_message[:400]}\n"
        "请为玩家生成 3 个截然不同风格的分支选项（1:温柔共情 2:主动推进 3:反差整活）。\n"
        "严格返回 JSON：\n"
        '{"choices":[{"style":"4字风格","emoji":"1个emoji","tone":"warm|bold|playful",'
        '"label":"10~18字简短选项标题","content":"25~70字带*动作*与「对话」的完整玩家回复"}]}'
    )
    raw = await _run_play_llm(
        db,
        current_user,
        [
            {"role": "system", "content": sys_prompt},
            {"role": "user", "content": "请生成 3 个高代入感 Galgame 剧情分支选项。"},
        ],
        temperature=0.9,
        max_tokens=500,
    )
    parsed = _extract_json_object(raw)
    raw_choices = parsed.get("choices")
    choices: List[Dict[str, str]] = []
    if isinstance(raw_choices, list):
        for idx, item in enumerate(raw_choices[:3]):
            if not isinstance(item, dict):
                continue
            label = str(item.get("label") or "").strip()
            content = str(item.get("content") or "").strip()
            if label and content:
                fb = fallback_choices[idx % len(fallback_choices)]
                choices.append(
                    {
                        "style": str(item.get("style") or fb["style"])[:12],
                        "emoji": str(item.get("emoji") or fb["emoji"])[:8],
                        "tone": str(item.get("tone") or fb["tone"])[:16],
                        "label": label[:36],
                        "content": content[:260],
                    }
                )
    if len(choices) < 3:
        choices = fallback_choices

    return {
        "characterId": ch.id,
        "choices": choices,
    }


class PlotSparksRequest(BaseModel):
    characterId: str
    recentContext: str = Field(default="", max_length=1600)


@router.post("/play/plot-sparks")
async def generate_plot_sparks(
    body: PlotSparksRequest,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    ch = _get_accessible_character(db, current_user, body.characterId)
    user_name = (current_user.nickname or "旅人").strip()
    fallback_sparks = [
        {
            "emoji": "📱",
            "tag": "突生变故",
            "title": "屏幕突然亮起一条陌生备注消息",
            "promptText": f"*放在桌边的手机忽然震动亮起，屏幕上跳出一条备注神秘的未读消息，我下意识瞥了{ch.name}一眼* 「……这是谁发来的？」",
        },
        {
            "emoji": "🌧️",
            "tag": "心动升温",
            "title": "窗外骤雨停电，屋内只剩微弱余光",
            "promptText": f"*窗外忽地响起一阵急促雨声，头顶灯光闪烁两下后彻底熄灭，昏暗里我和{ch.name}的距离骤然拉近* 「别动，我先确认一下你有没有撞到。」",
        },
        {
            "emoji": "🗝️",
            "tag": "反转伏笔",
            "title": "角落滑出一张折痕很深的旧纸条",
            "promptText": f"*我不经意碰落桌角的一本书，夹层里滑出一张字迹泛黄的旧纸条，上面竟然写着{ch.name}的名字* 「这个……你早就藏在这里了吗？」",
        },
    ]

    sys_prompt = (
        f"你是擅长制造剧情张力的轻小说编剧。当前角色：「{ch.name}」（{ch.title}），旅人：「{user_name}」。\n"
        f"角色设定：{ch.system_persona[:360]}\n"
        f"近期对话上下文：{body.recentContext[:900] or ch.opening_message[:300]}\n"
        "玩家现在聊到有点卡壳，需要 3 个超好接戏的【微剧情钩子】（1:突生变故 2:心动升温 3:反转伏笔）。\n"
        "严格返回 JSON：\n"
        '{"sparks":[{"emoji":"1个emoji","tag":"4字类型","title":"10~18字看点标题","promptText":"30~85字带*动作*与「对话」的玩家破冰行动"}]}'
    )
    raw = await _run_play_llm(
        db,
        current_user,
        [
            {"role": "system", "content": sys_prompt},
            {"role": "user", "content": "请提供 3 个自然好接戏的破冰微剧情钩子。"},
        ],
        temperature=0.95,
        max_tokens=520,
    )
    parsed = _extract_json_object(raw)
    raw_sparks = parsed.get("sparks")
    sparks: List[Dict[str, str]] = []
    if isinstance(raw_sparks, list):
        for idx, item in enumerate(raw_sparks[:3]):
            if not isinstance(item, dict):
                continue
            title = str(item.get("title") or "").strip()
            prompt_text = str(item.get("promptText") or "").strip()
            if title and prompt_text:
                fb = fallback_sparks[idx % len(fallback_sparks)]
                sparks.append(
                    {
                        "emoji": str(item.get("emoji") or fb["emoji"])[:8],
                        "tag": str(item.get("tag") or fb["tag"])[:12],
                        "title": title[:32],
                        "promptText": prompt_text[:280],
                    }
                )
    if len(sparks) < 3:
        sparks = fallback_sparks

    return {
        "characterId": ch.id,
        "sparks": sparks,
    }
