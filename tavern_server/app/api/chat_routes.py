import json
from typing import Any, Dict, List, Optional
from fastapi import APIRouter, Depends, File, HTTPException, Query, UploadFile
from fastapi.responses import StreamingResponse
from pydantic import BaseModel
from sqlalchemy import func, select
from sqlalchemy.orm import Session
from ..core.config import get_settings
from ..core.database import get_db
from ..core.security import decode_access_token, get_current_user
from ..engine.macro_and_status import expand_macros
from ..engine.prompt_builder import build_tavern_messages
from ..models.entities import (
    Character,
    ChatMessageEntity,
    ChatSession,
    User,
    UserWorldbookDownload,
    WorldbookPackage,
)
from ..services.llm_client import transcribe_voice_bytes
from ..workers.generation_hub import generation_hub

router = APIRouter(prefix="/api", tags=["chat"])


class SendMessageRequest(BaseModel):
    content: str
    voiceDurationSec: Optional[int] = None


class EditMessageRequest(BaseModel):
    content: Optional[str] = None
    activeBranchIndex: Optional[int] = None


class UpdateChatSettingsRequest(BaseModel):
    temperature: Optional[float] = None
    disabledLorebookIds: Optional[List[str]] = None


def _serialize_message(m: ChatMessageEntity) -> Dict[str, Any]:
    try:
        branches = json.loads(m.branches_json)
        if not isinstance(branches, list) or not branches:
            branches = [""]
    except Exception:
        branches = [""]

    status_data = None
    if m.status_data_json:
        try:
            status_data = json.loads(m.status_data_json)
        except Exception:
            status_data = None

    return {
        "id": m.id,
        "role": m.role,
        "branches": branches,
        "activeBranchIndex": max(0, min(len(branches) - 1, m.active_branch_index)),
        "status": m.status,
        "isStreaming": m.status == "generating",
        "statusData": status_data,
        "voiceDurationSec": m.voice_duration_sec,
        "createdAt": m.created_at.isoformat(),
    }


def _collect_candidate_lore_entries(
    db: Session,
    user_id: str,
    character: Character,
    disabled_ids: set[str],
) -> List[Dict[str, Any]]:
    entries: List[Dict[str, Any]] = []

    # 1. 角色卡自带内嵌世界书
    if "char_embedded" not in disabled_ids and character.embedded_lorebook_json:
        try:
            emb = json.loads(character.embedded_lorebook_json)
            if isinstance(emb, list):
                entries.extend(emb)
        except Exception:
            pass

    # 2. 用户从世界书库免费下载到自己账号的所有已启用世界书
    stmt = (
        select(WorldbookPackage)
        .join(
            UserWorldbookDownload,
            UserWorldbookDownload.worldbook_id == WorldbookPackage.id,
        )
        .where(UserWorldbookDownload.user_id == user_id)
    )
    for wb in db.scalars(stmt).all():
        if wb.id in disabled_ids:
            continue
        try:
            wb_entries = json.loads(wb.entries_json)
            if isinstance(wb_entries, list):
                entries.extend(wb_entries)
        except Exception:
            continue

    return entries


def _latest_affinity(messages: List[ChatMessageEntity], default_val: int) -> int:
    for m in reversed(messages):
        if m.status_data_json:
            try:
                sd = json.loads(m.status_data_json)
                if isinstance(sd, dict) and "affinity" in sd:
                    return int(sd["affinity"])
            except Exception:
                continue
    return default_val


@router.get("/chats/by-character/{character_id}")
def get_or_create_chat_session(
    character_id: str,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    character = db.get(Character, character_id)
    if not character:
        raise HTTPException(status_code=404, detail="角色不存在")

    session = db.scalar(
        select(ChatSession).where(
            ChatSession.user_id == current_user.id,
            ChatSession.character_id == character_id,
        )
    )
    if not session:
        session = ChatSession(
            user_id=current_user.id,
            character_id=character_id,
            temperature=0.85,
        )
        db.add(session)
        db.flush()

        opening_text = expand_macros(
            character.opening_message or f"欢迎光临，{current_user.nickname}。",
            character.name,
            current_user.nickname,
        )
        init_status = (
            json.dumps(
                {
                    "timeText": "23:10 · 初遇",
                    "location": character.initial_location,
                    "mood": "平静 · 略带好奇",
                    "affinity": character.initial_affinity,
                    "innerThought": f"“今晚迎来了「{current_user.nickname}」这样有意思的访客。”",
                },
                ensure_ascii=False,
            )
            if character.enable_status_bar
            else ""
        )
        opening_msg = ChatMessageEntity(
            chat_id=session.id,
            seq=1,
            role="assistant",
            branches_json=json.dumps([opening_text], ensure_ascii=False),
            active_branch_index=0,
            status="done",
            status_data_json=init_status,
        )
        db.add(opening_msg)
        db.commit()
        db.refresh(session)

    msgs = db.scalars(
        select(ChatMessageEntity)
        .where(ChatMessageEntity.chat_id == session.id)
        .order_by(ChatMessageEntity.seq.asc())
    ).all()

    try:
        disabled_ids = set(json.loads(session.disabled_lorebooks_json))
    except Exception:
        disabled_ids = set()

    # 列出当前用户可在右侧抽屉挂载开关的世界书列表
    owned_wbs = db.scalars(
        select(WorldbookPackage)
        .join(
            UserWorldbookDownload,
            UserWorldbookDownload.worldbook_id == WorldbookPackage.id,
        )
        .where(UserWorldbookDownload.user_id == current_user.id)
    ).all()

    lorebook_toggles = [
        {
            "id": wb.id,
            "title": f"【书库】{wb.title}",
            "keywords": f"账号已领世界书",
            "enabled": wb.id not in disabled_ids,
        }
        for wb in owned_wbs
    ]

    return {
        "chat": {
            "id": session.id,
            "characterId": session.character_id,
            "temperature": session.temperature,
        },
        "messages": [_serialize_message(m) for m in msgs],
        "lorebooks": lorebook_toggles,
    }


@router.post("/chats/{chat_id}/messages")
async def send_chat_message(
    chat_id: str,
    req: SendMessageRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    session = db.get(ChatSession, chat_id)
    if not session or session.user_id != current_user.id:
        raise HTTPException(status_code=404, detail="会话不存在")

    character = db.get(Character, session.character_id)
    if not character:
        raise HTTPException(status_code=404, detail="角色不存在")

    clean_content = req.content.strip()
    if not clean_content:
        raise HTTPException(status_code=400, detail="消息内容不能为空")

    max_seq = (
        db.scalar(
            select(func.max(ChatMessageEntity.seq)).where(
                ChatMessageEntity.chat_id == chat_id
            )
        )
        or 0
    )

    user_msg = ChatMessageEntity(
        chat_id=chat_id,
        seq=max_seq + 1,
        role="user",
        branches_json=json.dumps([clean_content], ensure_ascii=False),
        active_branch_index=0,
        status="done",
        voice_duration_sec=req.voiceDurationSec,
    )
    ai_msg = ChatMessageEntity(
        chat_id=chat_id,
        seq=max_seq + 2,
        role="assistant",
        branches_json=json.dumps([""], ensure_ascii=False),
        active_branch_index=0,
        status="generating",
    )
    db.add_all([user_msg, ai_msg])
    db.commit()
    db.refresh(user_msg)
    db.refresh(ai_msg)

    all_msgs = db.scalars(
        select(ChatMessageEntity)
        .where(
            ChatMessageEntity.chat_id == chat_id,
            ChatMessageEntity.seq <= user_msg.seq,
        )
        .order_by(ChatMessageEntity.seq.asc())
    ).all()

    history_pairs: List[Dict[str, str]] = []
    for m in all_msgs:
        ser = _serialize_message(m)
        branches = ser["branches"]
        active_text = branches[ser["activeBranchIndex"]]
        history_pairs.append({"role": m.role, "content": active_text})

    try:
        disabled_ids = set(json.loads(session.disabled_lorebooks_json))
    except Exception:
        disabled_ids = set()

    candidate_lore = _collect_candidate_lore_entries(
        db=db,
        user_id=current_user.id,
        character=character,
        disabled_ids=disabled_ids,
    )
    current_aff = _latest_affinity(all_msgs, character.initial_affinity)
    settings = get_settings()

    prompt_messages = build_tavern_messages(
        char_name=character.name,
        char_title=character.title,
        system_persona=character.system_persona,
        user_name=current_user.nickname,
        user_persona=current_user.user_persona,
        enable_status_bar=character.enable_status_bar,
        initial_location=character.initial_location,
        current_affinity=current_aff,
        candidate_lore_entries=candidate_lore,
        history=history_pairs,
        max_context_chars=settings.llm_max_context_chars,
    )

    task = generation_hub.start_generation(
        message_id=ai_msg.id,
        branch_index=0,
        prompt_messages=prompt_messages,
        temperature=session.temperature,
        user_id=current_user.id,
        char_name=character.name,
        default_location=character.initial_location,
        enable_status_bar=character.enable_status_bar,
        fallback_affinity=current_aff,
    )

    return {
        "userMessage": _serialize_message(user_msg),
        "assistantMessage": _serialize_message(ai_msg),
        "taskId": task.task_id,
    }


@router.post("/chats/{chat_id}/regenerate")
async def regenerate_last_reply(
    chat_id: str,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    session = db.get(ChatSession, chat_id)
    if not session or session.user_id != current_user.id:
        raise HTTPException(status_code=404, detail="会话不存在")

    character = db.get(Character, session.character_id)
    if not character:
        raise HTTPException(status_code=404, detail="角色不存在")

    all_msgs = db.scalars(
        select(ChatMessageEntity)
        .where(ChatMessageEntity.chat_id == chat_id)
        .order_by(ChatMessageEntity.seq.asc())
    ).all()
    if not all_msgs or all_msgs[-1].role != "assistant":
        raise HTTPException(status_code=400, detail="最后一条消息不是角色回复，无法重生成")

    target_msg = all_msgs[-1]
    ser_target = _serialize_message(target_msg)
    new_branches = ser_target["branches"] + [""]
    new_branch_idx = len(new_branches) - 1

    target_msg.branches_json = json.dumps(new_branches, ensure_ascii=False)
    target_msg.active_branch_index = new_branch_idx
    target_msg.status = "generating"
    db.commit()

    prior_msgs = all_msgs[:-1]
    history_pairs = []
    for m in prior_msgs:
        ser = _serialize_message(m)
        history_pairs.append(
            {"role": m.role, "content": ser["branches"][ser["activeBranchIndex"]]}
        )

    try:
        disabled_ids = set(json.loads(session.disabled_lorebooks_json))
    except Exception:
        disabled_ids = set()

    candidate_lore = _collect_candidate_lore_entries(
        db=db,
        user_id=current_user.id,
        character=character,
        disabled_ids=disabled_ids,
    )
    current_aff = _latest_affinity(prior_msgs, character.initial_affinity)

    prompt_messages = build_tavern_messages(
        char_name=character.name,
        char_title=character.title,
        system_persona=character.system_persona,
        user_name=current_user.nickname,
        user_persona=current_user.user_persona,
        enable_status_bar=character.enable_status_bar,
        initial_location=character.initial_location,
        current_affinity=current_aff,
        candidate_lore_entries=candidate_lore,
        history=history_pairs,
        max_context_chars=get_settings().llm_max_context_chars,
    )

    task = generation_hub.start_generation(
        message_id=target_msg.id,
        branch_index=new_branch_idx,
        prompt_messages=prompt_messages,
        temperature=session.temperature,
        user_id=current_user.id,
        char_name=character.name,
        default_location=character.initial_location,
        enable_status_bar=character.enable_status_bar,
        fallback_affinity=current_aff,
    )

    return {
        "assistantMessage": _serialize_message(target_msg),
        "taskId": task.task_id,
    }


@router.patch("/messages/{message_id}")
def update_message(
    message_id: str,
    req: EditMessageRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    msg = db.get(ChatMessageEntity, message_id)
    if not msg:
        raise HTTPException(status_code=404, detail="消息不存在")
    session = db.get(ChatSession, msg.chat_id)
    if not session or session.user_id != current_user.id:
        raise HTTPException(status_code=403, detail="无权修改该消息")

    ser = _serialize_message(msg)
    branches = ser["branches"]
    active_idx = ser["activeBranchIndex"]

    if req.activeBranchIndex is not None:
        active_idx = max(0, min(len(branches) - 1, req.activeBranchIndex))
        msg.active_branch_index = active_idx

    if req.content is not None and req.content.strip():
        branches[active_idx] = req.content.strip()
        msg.branches_json = json.dumps(branches, ensure_ascii=False)

    db.commit()
    db.refresh(msg)
    return {"message": _serialize_message(msg)}


@router.delete("/messages/{message_id}")
def delete_message(
    message_id: str,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    msg = db.get(ChatMessageEntity, message_id)
    if not msg:
        raise HTTPException(status_code=404, detail="消息不存在")
    session = db.get(ChatSession, msg.chat_id)
    if not session or session.user_id != current_user.id:
        raise HTTPException(status_code=403, detail="无权删除该消息")

    db.delete(msg)
    db.commit()
    return {"ok": True}


@router.patch("/chats/{chat_id}/settings")
def update_chat_settings(
    chat_id: str,
    req: UpdateChatSettingsRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    session = db.get(ChatSession, chat_id)
    if not session or session.user_id != current_user.id:
        raise HTTPException(status_code=404, detail="会话不存在")

    if req.temperature is not None:
        session.temperature = max(0.1, min(1.5, req.temperature))
    if req.disabledLorebookIds is not None:
        session.disabled_lorebooks_json = json.dumps(req.disabledLorebookIds)

    db.commit()
    return {"ok": True}


@router.get("/tasks/{task_id}/stream")
async def stream_generation_task(
    task_id: str,
    token: Optional[str] = Query(default=None),
    db: Session = Depends(get_db),
):
    """SSE 实时订阅生成任务增量输出（支持 Header Bearer 或 ?token= 鉴权）。"""
    if token:
        uid = decode_access_token(token)
        if not uid or not db.get(User, uid):
            raise HTTPException(status_code=401, detail="无效的访问令牌")

    return StreamingResponse(
        generation_hub.subscribe_sse(task_id),
        media_type="text/event-stream",
        headers={
            "Cache-Control": "no-cache",
            "Connection": "keep-alive",
            "X-Accel-Buffering": "no",  # 自动通知 Nginx 关闭代理缓冲
        },
    )


@router.post("/tasks/{task_id}/abort")
def abort_generation_task(
    task_id: str,
    current_user: User = Depends(get_current_user),
):
    aborted = generation_hub.abort_task(task_id)
    return {"ok": aborted}


@router.post("/audio/transcribe")
async def transcribe_voice_upload(
    file: UploadFile = File(...),
    current_user: User = Depends(get_current_user),
):
    audio_bytes = await file.read()
    if not audio_bytes:
        raise HTTPException(status_code=400, detail="语音文件为空")
    text = await transcribe_voice_bytes(
        audio_bytes=audio_bytes,
        filename=file.filename or "voice.m4a",
        user=current_user,
    )
    return {"text": text}
