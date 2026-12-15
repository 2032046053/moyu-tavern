"""墨屿酒馆 · 剧情工坊四合一核心路由（Chat Studio Routes）：
1. 可视化上下文编译器 & Token 预算工作台（Context Compiler & Prompt AST）
2. 结构化剧情状态 & 关系变量引擎（Story State & Versioned Diff/Rollback）
3. 节点级世界线分支树 & 双线并排对比合并（Worldline Tree / Diff / Merge）
4. 多角色群聊剧场 & 导演式轮流发言（Group Theater & Director Turn Engine）
"""
from datetime import datetime, timezone
import json
from typing import Any, Dict, List, Optional
import uuid
from fastapi import APIRouter, Depends, Header, HTTPException
from pydantic import BaseModel, Field
from sqlalchemy import delete, func, or_, select
from sqlalchemy.orm import Session

from ..core.database import get_db
from ..core.security import get_current_user
from ..engine.lorebook_engine import resolve_lorebook_zones
from ..engine.macro_and_status import (
    clean_prompt_history,
    expand_macros,
    extract_card_regex_scripts,
)
from ..engine.model_context import estimate_messages_tokens
from ..engine.preset_engine import normalize_prompts
from ..engine.story_studio import (
    STORY_STATE_PROTOCOL_PROMPT,
    apply_story_state_patch,
    build_group_director_prompt,
    build_worldline_tree,
    compile_prompt_ast,
    diff_worldline_messages,
    format_story_state_for_prompt,
    normalize_compiler_config,
    normalize_group_config,
    normalize_story_state,
    normalize_worldlines_store,
    rollback_story_state,
    select_group_speakers,
)
from ..models.entities import (
    ArchivedMemoryBlock,
    Character,
    ChatMessageEntity,
    ChatSession,
    User,
)
from ..services.wallet_holds import recover_expired
from ..workers.generation_hub import generation_hub
from .chat_routes import (
    _archive,
    _bounded_messages,
    _claim_request,
    _collect_candidate_lore_entries,
    _latest_affinity,
    _macro_times,
    _player_identity,
    _prompt_input_limit,
    _replay_request,
    _request_fingerprint,
    _resolve_context_budget,
    _resolve_session_preset,
    _schedule_summary,
    _serialize_message,
    _set_message_worldbook_hits,
)

router = APIRouter(prefix="/api", tags=["chat-studio"])


def _get_owned_session(db: Session, user: User, chat_id: str) -> tuple[ChatSession, Character]:
    session = db.get(ChatSession, chat_id)
    if not session or session.user_id != user.id:
        raise HTTPException(status_code=404, detail="会话不存在")
    character = db.get(Character, session.character_id)
    if not character:
        raise HTTPException(status_code=404, detail="角色不存在")
    return session, character


def _load_session_messages(db: Session, chat_id: str) -> List[ChatMessageEntity]:
    return list(
        db.scalars(
            select(ChatMessageEntity)
            .where(ChatMessageEntity.chat_id == chat_id)
            .order_by(ChatMessageEntity.seq.asc())
        ).all()
    )


def _snapshot_rows(rows: List[ChatMessageEntity]) -> List[Dict[str, Any]]:
    items: List[Dict[str, Any]] = []
    for m in rows:
        try:
            branches = json.loads(m.branches_json or '[""]')
            if not isinstance(branches, list) or not branches:
                branches = [""]
        except Exception:
            branches = [""]
        items.append(
            {
                "id": m.id,
                "seq": m.seq,
                "role": m.role,
                "branches": branches,
                "activeBranchIndex": max(0, min(len(branches) - 1, int(m.active_branch_index or 0))),
                "status": "done" if m.status == "generating" else (m.status or "done"),
                "statusDataJson": m.status_data_json or "",
                "metaJson": getattr(m, "meta_json", "") or "{}",
                "voiceDurationSec": m.voice_duration_sec,
            }
        )
    return items


def _ensure_worldline_store(session: ChatSession, rows: List[ChatMessageEntity]) -> Dict[str, Any]:
    store = normalize_worldlines_store(getattr(session, "worldlines_json", "{}"))
    active_id = store["activeWorldlineId"]
    wls = store["worldlines"]
    # 同步最新主线快照，确保比较或切换时零数据陈旧
    snap = _snapshot_rows(rows)
    found_active = False
    for wl in wls:
        if wl.get("id") == active_id:
            wl["snapshotMessages"] = snap
            wl["messageCount"] = len(snap)
            found_active = True
            break
    if not found_active:
        wls.insert(
            0,
            {
                "id": "main",
                "name": "当前主线",
                "tag": "主线",
                "summary": "初始剧情时间线",
                "parentWorldlineId": None,
                "forkFromMessageId": None,
                "forkFromSeq": 0,
                "colorHex": "#FB7299",
                "createdAt": datetime.now(timezone.utc).isoformat(),
                "messageCount": len(snap),
                "snapshotMessages": snap,
            },
        )
        store["activeWorldlineId"] = "main"
    return store


def _build_compiler_blocks(
    *,
    db: Session,
    current_user: User,
    session: ChatSession,
    character: Character,
    all_msgs: List[ChatMessageEntity],
    compiler_config: Dict[str, Any],
) -> List[Dict[str, Any]]:
    """把会话全部 Prompt 组件拆解为结构化分块，供上下文编译器 AST 可视化与预算裁剪使用。"""
    history_pairs: List[Dict[str, str]] = []
    for m in all_msgs:
        ser = _serialize_message(m)
        branches = ser["branches"]
        active_text = branches[ser["activeBranchIndex"]]
        history_pairs.append({"role": m.role, "content": active_text})

    candidate_lore = _collect_candidate_lore_entries(
        db=db, session=session, character=character
    )
    _pid, preset_name, preset_dict = _resolve_session_preset(db, current_user, session)
    player_name, player_description, _persona_depth = _player_identity(
        db, current_user, session
    )
    opts, archived_count, summary = _archive(db, session, history_pairs, False)
    active_hist = history_pairs[archived_count:]

    recent_text = "\n".join(m.get("content", "") for m in active_hist[-8:])
    zones = resolve_lorebook_zones(
        all_entries=candidate_lore,
        recent_messages_text=recent_text,
        history=active_hist,
    )
    static_entries = zones["static"]
    dynamic_entries = zones["dynamic"]

    blocks: List[Dict[str, Any]] = []

    # 1. 预设指令块
    preset_prompts = normalize_prompts(preset_dict.get("prompts"))
    preset_texts: List[str] = []
    for entry in preset_prompts:
        if not entry.get("enabled", True) or entry.get("is_slot", False):
            continue
        ident = str(entry.get("identifier") or "")
        if ident == "chat_history":
            continue
        content = str(entry.get("content") or "").strip()
        if content:
            preset_texts.append(
                expand_macros(content, character.name, player_name, persona=player_description)
            )
    if preset_texts:
        blocks.append(
            {
                "blockId": "preset_system",
                "sourceType": "preset",
                "title": f"提示词预设 · {preset_name}",
                "role": "system",
                "content": "\n\n".join(preset_texts),
                "priority": 98,
                "canExclude": True,
                "canLock": True,
                "defaultLocked": True,
            }
        )

    # 2. 角色设定块
    char_body = f"角色名称：{character.name}（{character.title}）"
    if character.system_persona.strip():
        char_body += "\n" + expand_macros(
            character.system_persona.strip(),
            character.name,
            player_name,
            persona=player_description,
        )
    blocks.append(
        {
            "blockId": "character_card",
            "sourceType": "character",
            "title": f"角色设定 · {character.name}",
            "role": "system",
            "content": char_body,
            "priority": 100,
            "canExclude": False,
            "canLock": True,
            "defaultLocked": True,
        }
    )

    # 3. 玩家人设块
    if player_description.strip():
        blocks.append(
            {
                "blockId": "user_persona",
                "sourceType": "persona",
                "title": f"玩家人设 · {player_name}",
                "role": "system",
                "content": f"【旅人（{player_name}）人设】\n{player_description.strip()}",
                "priority": 92,
                "canExclude": True,
                "canLock": True,
                "defaultLocked": False,
            }
        )

    # 4. 静态常驻世界书
    if static_entries:
        static_text = "\n".join(
            f"- [{e.get('title', '设定')}]: {e.get('content', '')}" for e in static_entries
        )
        blocks.append(
            {
                "blockId": "worldbook_constant",
                "sourceType": "worldbook_constant",
                "title": f"常驻世界书（{len(static_entries)} 条）",
                "role": "system",
                "content": "【静态区 · 常驻世界书】\n" + static_text,
                "priority": 88,
                "canExclude": True,
                "canLock": True,
                "defaultLocked": False,
            }
        )

    # 5. 动态触发世界书
    if dynamic_entries:
        dyn_text = "\n".join(
            f"- [{e.get('title', '设定')}]: {e.get('content', '')}" for e in dynamic_entries
        )
        blocks.append(
            {
                "blockId": "worldbook_dynamic",
                "sourceType": "worldbook_dynamic",
                "title": f"动态触发世界书（{len(dynamic_entries)} 条）",
                "role": "system",
                "content": "【动态区 · 关键词触发世界书】\n" + dyn_text,
                "priority": 86,
                "canExclude": True,
                "canLock": True,
                "defaultLocked": False,
            }
        )

    # 6. 结构化剧情状态与关系变量
    story_state = normalize_story_state(
        getattr(session, "story_state_json", "{}"),
        initial_location=character.initial_location,
        initial_affinity=character.initial_affinity,
    )
    state_prompt = format_story_state_for_prompt(story_state)
    if state_prompt:
        blocks.append(
            {
                "blockId": "story_state",
                "sourceType": "story_state",
                "title": f"结构化剧情状态档案 (v{story_state.get('version', 1)})",
                "role": "system",
                "content": state_prompt,
                "priority": 85,
                "canExclude": True,
                "canLock": True,
                "defaultLocked": False,
            }
        )

    # 7. 自动归档摘要 & 手动记忆笔记
    mem_parts = []
    if summary.strip():
        mem_parts.append("【自动分块剧情摘要】\n" + summary.strip())
    if (session.memory_note or "").strip():
        mem_parts.append("【本会话剧情记忆】\n" + session.memory_note.strip())
    if mem_parts:
        blocks.append(
            {
                "blockId": "memory_summary",
                "sourceType": "memory",
                "title": "剧情记忆与归档摘要",
                "role": "system",
                "content": "\n\n".join(mem_parts),
                "priority": 82,
                "canExclude": True,
                "canLock": True,
                "defaultLocked": False,
            }
        )

    # 8. 历史对话楼层（最近 1 条强制锁定，保证当前轮次完整）
    clean_hist = clean_prompt_history(active_hist, keep_recent=opts.keepStatus)
    total_h = len(clean_hist)
    for idx, item in enumerate(clean_hist):
        floor_no = archived_count + idx + 1
        is_latest = idx == total_h - 1
        role_label = "旅人" if item["role"] == "user" else character.name
        blocks.append(
            {
                "blockId": f"history_{floor_no}",
                "sourceType": "history",
                "title": f"第 {floor_no} 楼 · {role_label}",
                "role": item["role"],
                "content": item["content"],
                "priority": 40 + min(40, int((idx + 1) / max(1, total_h) * 40)),
                "canExclude": not is_latest,
                "canLock": True,
                "defaultLocked": is_latest,
            }
        )

    # 9. 导演补充指令（Author's Note）按 authorNoteDepth 插入历史尾部倒数第 N 轮前
    author_note = str(compiler_config.get("authorNote") or "").strip()
    if author_note:
        depth = int(compiler_config.get("authorNoteDepth", 2) or 0)
        note_block = {
            "blockId": "author_note",
            "sourceType": "author_note",
            "title": f"导演补充指令 (Depth {depth})",
            "role": "system",
            "content": f"【本轮导演补充指令】\n{author_note}",
            "priority": 95,
            "canExclude": True,
            "canLock": True,
            "defaultLocked": True,
        }
        insert_pos = max(0, len(blocks) - depth)
        blocks.insert(insert_pos, note_block)

    return blocks


def apply_session_studio_prompt_overlays(
    *,
    prompt_messages: List[Dict[str, str]],
    session: ChatSession,
    character: Character,
    director_extra_prompt: str = "",
) -> List[Dict[str, str]]:
    """将本会话已生效的「结构化剧情状态」「导演补充指令」「上下文排除规则」与「群聊导演指令」
    真实应用到即将发送给上游大模型的 prompt_messages 中，确保工坊设置真正影响生成质量！
    """
    messages = [dict(m) for m in prompt_messages]
    cfg = normalize_compiler_config(getattr(session, "context_compiler_config_json", "{}"))
    excluded = set(cfg.get("excludedBlockIds") or [])

    # 1. 结构化剧情状态与自动更新协议
    if "story_state" not in excluded:
        st = normalize_story_state(
            getattr(session, "story_state_json", "{}"),
            initial_location=character.initial_location,
            initial_affinity=character.initial_affinity,
        )
        state_block = format_story_state_for_prompt(st)
        if state_block:
            extra_parts = [state_block]
            if st.get("autoExtract", True):
                extra_parts.append(STORY_STATE_PROTOCOL_PROMPT)
            combined = "\n\n".join(extra_parts)
            if messages and messages[0].get("role") == "system":
                messages[0]["content"] = messages[0]["content"] + "\n\n" + combined
            else:
                messages.insert(0, {"role": "system", "content": combined})

    # 2. 导演补充指令（Author's Note）按深度插入
    author_note = str(cfg.get("authorNote") or "").strip()
    if author_note and "author_note" not in excluded:
        depth = max(0, min(12, int(cfg.get("authorNoteDepth", 2) or 0)))
        insert_at = max(1, len(messages) - depth) if messages else 0
        messages.insert(
            insert_at,
            {"role": "system", "content": f"【本轮导演补充指令】\n{author_note}"},
        )

    # 3. 群聊导演约束（发言角色锁定）
    if director_extra_prompt.strip():
        messages.append({"role": "system", "content": director_extra_prompt.strip()})

    return messages


# ==============================================================================
# 1. 可视化上下文编译器与 Token 预算工作台接口
# ==============================================================================


class CompileContextRequest(BaseModel):
    simulateLimitTokens: Optional[int] = Field(default=None, ge=1024, le=4194304)
    previewConfig: Optional[Dict[str, Any]] = None


class SaveCompilerConfigRequest(BaseModel):
    excludedBlockIds: List[str] = Field(default_factory=list)
    lockedBlockIds: List[str] = Field(default_factory=list)
    authorNote: str = ""
    authorNoteDepth: int = Field(default=2, ge=0, le=12)
    budgetRatios: Optional[Dict[str, float]] = None


@router.post("/chats/{chat_id}/context-compiler/compile")
def compile_chat_context_ast(
    chat_id: str,
    req: CompileContextRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    session, character = _get_owned_session(db, current_user, chat_id)
    all_msgs = _load_session_messages(db, chat_id)
    budget = _resolve_context_budget(db, current_user, session)
    _pid, _pname, preset_dict = _resolve_session_preset(db, current_user, session)
    default_limit = _prompt_input_limit(budget, preset_dict)

    saved_cfg = normalize_compiler_config(getattr(session, "context_compiler_config_json", "{}"))
    active_cfg = (
        normalize_compiler_config(req.previewConfig)
        if req.previewConfig is not None
        else saved_cfg
    )
    target_limit = int(req.simulateLimitTokens or default_limit)
    blocks = _build_compiler_blocks(
        db=db,
        current_user=current_user,
        session=session,
        character=character,
        all_msgs=all_msgs,
        compiler_config=active_cfg,
    )
    result = compile_prompt_ast(
        blocks,
        target_limit_tokens=target_limit,
        config=active_cfg,
    )
    result["activeModel"] = budget["activeModel"]
    result["defaultLimitTokens"] = default_limit
    return result


@router.put("/chats/{chat_id}/context-compiler/config")
def save_chat_compiler_config(
    chat_id: str,
    req: SaveCompilerConfigRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    session, character = _get_owned_session(db, current_user, chat_id)
    cfg = normalize_compiler_config(req.model_dump())
    session.context_compiler_config_json = json.dumps(cfg, ensure_ascii=False)
    session.updated_at = datetime.now(timezone.utc)
    db.commit()

    all_msgs = _load_session_messages(db, chat_id)
    budget = _resolve_context_budget(db, current_user, session)
    _pid, _pname, preset_dict = _resolve_session_preset(db, current_user, session)
    default_limit = _prompt_input_limit(budget, preset_dict)
    blocks = _build_compiler_blocks(
        db=db,
        current_user=current_user,
        session=session,
        character=character,
        all_msgs=all_msgs,
        compiler_config=cfg,
    )
    result = compile_prompt_ast(blocks, target_limit_tokens=default_limit, config=cfg)
    result["activeModel"] = budget["activeModel"]
    result["defaultLimitTokens"] = default_limit
    return result


# ==============================================================================
# 2. 结构化剧情状态与关系变量引擎接口
# ==============================================================================


class UpdateStoryStateRequest(BaseModel):
    enabled: Optional[bool] = None
    autoExtract: Optional[bool] = None
    affinity: Optional[int] = None
    trust: Optional[int] = None
    stamina: Optional[int] = None
    gold: Optional[int] = None
    affinityDelta: Optional[int] = None
    trustDelta: Optional[int] = None
    staminaDelta: Optional[int] = None
    goldDelta: Optional[int] = None
    location: Optional[str] = None
    timeOfDay: Optional[str] = None
    relationshipStage: Optional[str] = None
    condition: Optional[str] = None
    inventory: Optional[List[str]] = None
    activeQuests: Optional[List[str]] = None
    addItems: Optional[List[str]] = None
    removeItems: Optional[List[str]] = None
    addQuests: Optional[List[str]] = None
    completeQuests: Optional[List[str]] = None
    custom: Optional[Dict[str, Any]] = None
    note: str = ""


class RollbackStoryStateRequest(BaseModel):
    targetVersion: int = Field(ge=1)


@router.get("/chats/{chat_id}/story-state")
def get_chat_story_state(
    chat_id: str,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    session, character = _get_owned_session(db, current_user, chat_id)
    st = normalize_story_state(
        getattr(session, "story_state_json", "{}"),
        initial_location=character.initial_location,
        initial_affinity=character.initial_affinity,
    )
    return {"storyState": st}


@router.put("/chats/{chat_id}/story-state")
def update_chat_story_state(
    chat_id: str,
    req: UpdateStoryStateRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    session, character = _get_owned_session(db, current_user, chat_id)
    st = normalize_story_state(
        getattr(session, "story_state_json", "{}"),
        initial_location=character.initial_location,
        initial_affinity=character.initial_affinity,
    )
    patch = {k: v for k, v in req.model_dump().items() if v is not None and k != "note"}
    next_st, diff = apply_story_state_patch(
        st,
        patch,
        source="user",
        note=req.note.strip() or "玩家手动调整变量档案",
    )
    session.story_state_json = json.dumps(next_st, ensure_ascii=False)
    session.updated_at = datetime.now(timezone.utc)
    db.commit()
    return {"storyState": next_st, "diff": diff}


@router.post("/chats/{chat_id}/story-state/rollback")
def rollback_chat_story_state(
    chat_id: str,
    req: RollbackStoryStateRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    session, character = _get_owned_session(db, current_user, chat_id)
    st = normalize_story_state(
        getattr(session, "story_state_json", "{}"),
        initial_location=character.initial_location,
        initial_affinity=character.initial_affinity,
    )
    try:
        next_st, diff = rollback_story_state(st, req.targetVersion)
    except ValueError as exc:
        raise HTTPException(status_code=404, detail=str(exc)) from exc
    session.story_state_json = json.dumps(next_st, ensure_ascii=False)
    session.updated_at = datetime.now(timezone.utc)
    db.commit()
    return {"storyState": next_st, "diff": diff}


# ==============================================================================
# 3. 节点级世界线分支树、双线并排对比与节点合并接口
# ==============================================================================


class ForkWorldlineRequest(BaseModel):
    name: str = Field(min_length=1, max_length=80)
    tag: str = Field(default="", max_length=32)
    summary: str = Field(default="", max_length=240)
    forkFromMessageId: Optional[str] = None
    switchImmediately: bool = True
    colorHex: str = "#8B5CF6"


class DiffWorldlinesRequest(BaseModel):
    leftWorldlineId: str
    rightWorldlineId: str


class MergeWorldlineNodeRequest(BaseModel):
    sourceWorldlineId: str
    seq: int = Field(ge=1)


def _replace_session_messages_from_snapshot(
    db: Session,
    session: ChatSession,
    snapshot_items: List[Dict[str, Any]],
) -> List[ChatMessageEntity]:
    db.execute(delete(ChatMessageEntity).where(ChatMessageEntity.chat_id == session.id))
    db.execute(delete(ArchivedMemoryBlock).where(ArchivedMemoryBlock.chat_id == session.id))
    session.merged_summary = ""
    session.merged_digest = ""
    session.merged_count = 0

    rebuilt: List[ChatMessageEntity] = []
    for idx, item in enumerate(snapshot_items, start=1):
        branches = item.get("branches")
        if not isinstance(branches, list) or not branches:
            branches = [""]
        entity = ChatMessageEntity(
            chat_id=session.id,
            seq=idx,
            role="user" if item.get("role") == "user" else "assistant",
            branches_json=json.dumps([str(b) for b in branches], ensure_ascii=False),
            active_branch_index=max(
                0, min(len(branches) - 1, int(item.get("activeBranchIndex") or 0))
            ),
            status="done",
            status_data_json=str(item.get("statusDataJson") or ""),
            meta_json=str(item.get("metaJson") or "{}"),
            voice_duration_sec=item.get("voiceDurationSec"),
        )
        db.add(entity)
        rebuilt.append(entity)
    db.flush()
    for ent in rebuilt:
        db.refresh(ent)
    return rebuilt


@router.get("/chats/{chat_id}/worldlines")
def list_chat_worldlines(
    chat_id: str,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    session, _character = _get_owned_session(db, current_user, chat_id)
    rows = _load_session_messages(db, chat_id)
    store = _ensure_worldline_store(session, rows)
    tree = build_worldline_tree(
        store["worldlines"],
        store["activeWorldlineId"],
        len(rows),
    )
    return {
        "activeWorldlineId": store["activeWorldlineId"],
        "worldlines": tree,
    }


@router.post("/chats/{chat_id}/worldlines/fork")
def fork_chat_worldline(
    chat_id: str,
    req: ForkWorldlineRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    session, _character = _get_owned_session(db, current_user, chat_id)
    rows = _load_session_messages(db, chat_id)
    store = _ensure_worldline_store(session, rows)
    parent_id = store["activeWorldlineId"]

    target_rows = rows
    fork_seq = len(rows)
    if req.forkFromMessageId:
        cut_idx = next(
            (i for i, m in enumerate(rows) if m.id == req.forkFromMessageId),
            None,
        )
        if cut_idx is None:
            raise HTTPException(status_code=404, detail="指定的分叉楼层消息不存在")
        target_rows = rows[: cut_idx + 1]
        fork_seq = cut_idx + 1

    new_id = f"wl_{uuid.uuid4().hex[:10]}"
    fork_snap = _snapshot_rows(target_rows)
    new_node = {
        "id": new_id,
        "name": req.name.strip(),
        "tag": req.tag.strip(),
        "summary": req.summary.strip() or f"从第 {fork_seq} 楼分叉出的平行世界线",
        "parentWorldlineId": parent_id,
        "forkFromMessageId": req.forkFromMessageId,
        "forkFromSeq": fork_seq,
        "colorHex": (req.colorHex or "#8B5CF6").strip()[:16],
        "createdAt": datetime.now(timezone.utc).isoformat(),
        "messageCount": len(fork_snap),
        "snapshotMessages": fork_snap,
    }
    store["worldlines"].append(new_node)

    rebuilt_msgs: Optional[List[ChatMessageEntity]] = None
    if req.switchImmediately:
        store["activeWorldlineId"] = new_id
        rebuilt_msgs = _replace_session_messages_from_snapshot(db, session, fork_snap)

    session.worldlines_json = json.dumps(store, ensure_ascii=False)
    session.updated_at = datetime.now(timezone.utc)
    db.commit()

    active_count = len(rebuilt_msgs) if rebuilt_msgs is not None else len(rows)
    tree = build_worldline_tree(
        store["worldlines"], store["activeWorldlineId"], active_count
    )
    return {
        "activeWorldlineId": store["activeWorldlineId"],
        "createdWorldlineId": new_id,
        "worldlines": tree,
        "messages": [_serialize_message(m) for m in rebuilt_msgs]
        if rebuilt_msgs is not None
        else None,
    }


@router.post("/chats/{chat_id}/worldlines/{worldline_id}/switch")
def switch_chat_worldline(
    chat_id: str,
    worldline_id: str,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    session, _character = _get_owned_session(db, current_user, chat_id)
    rows = _load_session_messages(db, chat_id)
    store = _ensure_worldline_store(session, rows)
    target = next((w for w in store["worldlines"] if w.get("id") == worldline_id), None)
    if not target:
        raise HTTPException(status_code=404, detail="目标世界线不存在")

    if store["activeWorldlineId"] == worldline_id:
        return {
            "activeWorldlineId": worldline_id,
            "worldlines": build_worldline_tree(
                store["worldlines"], worldline_id, len(rows)
            ),
            "messages": [_serialize_message(m) for m in rows],
        }

    rebuilt = _replace_session_messages_from_snapshot(
        db, session, list(target.get("snapshotMessages") or [])
    )
    store["activeWorldlineId"] = worldline_id
    session.worldlines_json = json.dumps(store, ensure_ascii=False)
    session.updated_at = datetime.now(timezone.utc)
    db.commit()

    return {
        "activeWorldlineId": worldline_id,
        "worldlines": build_worldline_tree(
            store["worldlines"], worldline_id, len(rebuilt)
        ),
        "messages": [_serialize_message(m) for m in rebuilt],
    }


@router.post("/chats/{chat_id}/worldlines/diff")
def diff_chat_worldlines(
    chat_id: str,
    req: DiffWorldlinesRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    session, _character = _get_owned_session(db, current_user, chat_id)
    rows = _load_session_messages(db, chat_id)
    store = _ensure_worldline_store(session, rows)
    left = next((w for w in store["worldlines"] if w.get("id") == req.leftWorldlineId), None)
    right = next((w for w in store["worldlines"] if w.get("id") == req.rightWorldlineId), None)
    if not left or not right:
        raise HTTPException(status_code=404, detail="待对比的世界线不存在")

    def _to_plain(snap_list: List[Dict[str, Any]]) -> List[Dict[str, Any]]:
        out = []
        for idx, item in enumerate(snap_list, start=1):
            branches = item.get("branches") or [""]
            b_idx = max(0, min(len(branches) - 1, int(item.get("activeBranchIndex") or 0)))
            out.append(
                {
                    "id": item.get("id") or f"seq_{idx}",
                    "seq": idx,
                    "role": item.get("role") or "assistant",
                    "content": str(branches[b_idx] or ""),
                }
            )
        return out

    diff = diff_worldline_messages(
        _to_plain(list(left.get("snapshotMessages") or [])),
        _to_plain(list(right.get("snapshotMessages") or [])),
    )
    diff["leftId"] = left["id"]
    diff["leftName"] = left.get("name") or "左侧世界线"
    diff["rightId"] = right["id"]
    diff["rightName"] = right.get("name") or "右侧世界线"
    return diff


@router.post("/chats/{chat_id}/worldlines/merge-node")
def merge_worldline_node_into_active(
    chat_id: str,
    req: MergeWorldlineNodeRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """将另一条世界线指定楼层的内容无损带回当前活跃世界线（作为新候选分支或追加楼层）。"""
    session, _character = _get_owned_session(db, current_user, chat_id)
    rows = _load_session_messages(db, chat_id)
    store = _ensure_worldline_store(session, rows)
    source = next(
        (w for w in store["worldlines"] if w.get("id") == req.sourceWorldlineId),
        None,
    )
    if not source:
        raise HTTPException(status_code=404, detail="来源世界线不存在")
    source_snaps = list(source.get("snapshotMessages") or [])
    if req.seq < 1 or req.seq > len(source_snaps):
        raise HTTPException(status_code=404, detail="来源世界线不存在该楼层消息")

    src_item = source_snaps[req.seq - 1]
    src_branches = src_item.get("branches") or [""]
    src_idx = max(0, min(len(src_branches) - 1, int(src_item.get("activeBranchIndex") or 0)))
    src_text = str(src_branches[src_idx] or "").strip()
    if not src_text:
        raise HTTPException(status_code=400, detail="来源节点正文为空，无法合并")

    if req.seq <= len(rows):
        target_msg = rows[req.seq - 1]
        cur_branches = json.loads(target_msg.branches_json or '[""]')
        if src_text not in cur_branches:
            cur_branches.append(src_text)
        target_msg.branches_json = json.dumps(cur_branches, ensure_ascii=False)
        target_msg.active_branch_index = cur_branches.index(src_text)
    else:
        max_seq = rows[-1].seq if rows else 0
        new_msg = ChatMessageEntity(
            chat_id=chat_id,
            seq=max_seq + 1,
            role="user" if src_item.get("role") == "user" else "assistant",
            branches_json=json.dumps([src_text], ensure_ascii=False),
            active_branch_index=0,
            status="done",
            status_data_json=str(src_item.get("statusDataJson") or ""),
            meta_json=str(src_item.get("metaJson") or "{}"),
        )
        db.add(new_msg)

    db.execute(delete(ArchivedMemoryBlock).where(ArchivedMemoryBlock.chat_id == chat_id))
    session.merged_summary = ""
    session.merged_digest = ""
    session.merged_count = 0
    db.flush()

    refreshed = _load_session_messages(db, chat_id)
    store = _ensure_worldline_store(session, refreshed)
    session.worldlines_json = json.dumps(store, ensure_ascii=False)
    session.updated_at = datetime.now(timezone.utc)
    db.commit()

    return {
        "ok": True,
        "messages": [_serialize_message(m) for m in refreshed],
        "worldlines": build_worldline_tree(
            store["worldlines"], store["activeWorldlineId"], len(refreshed)
        ),
    }


@router.delete("/chats/{chat_id}/worldlines/{worldline_id}")
def delete_chat_worldline(
    chat_id: str,
    worldline_id: str,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    session, _character = _get_owned_session(db, current_user, chat_id)
    rows = _load_session_messages(db, chat_id)
    store = _ensure_worldline_store(session, rows)
    if worldline_id == "main" or worldline_id == store["activeWorldlineId"]:
        raise HTTPException(status_code=400, detail="不能删除根主线或当前正在进行的世界线")

    before_len = len(store["worldlines"])
    store["worldlines"] = [w for w in store["worldlines"] if w.get("id") != worldline_id]
    if len(store["worldlines"]) == before_len:
        raise HTTPException(status_code=404, detail="目标世界线不存在")

    session.worldlines_json = json.dumps(store, ensure_ascii=False)
    session.updated_at = datetime.now(timezone.utc)
    db.commit()
    return {
        "ok": True,
        "activeWorldlineId": store["activeWorldlineId"],
        "worldlines": build_worldline_tree(
            store["worldlines"], store["activeWorldlineId"], len(rows)
        ),
    }


# ==============================================================================
# 4. 多角色群聊剧场 & 导演式轮流发言接口
# ==============================================================================


class SaveGroupConfigRequest(BaseModel):
    enabled: bool = False
    memberCharacterIds: List[str] = Field(default_factory=list)
    turnPolicy: str = "contextual"
    mutedCharacterIds: List[str] = Field(default_factory=list)


class GroupTurnRequest(BaseModel):
    content: str = ""
    mentionedCharacterIds: List[str] = Field(default_factory=list)
    directorInstruction: str = ""
    voiceDurationSec: Optional[int] = None


def _resolve_group_members(
    db: Session,
    current_user: User,
    primary_char: Character,
    member_ids: List[str],
    muted_ids: List[str],
) -> tuple[List[Character], List[Dict[str, Any]]]:
    allowed_chars = db.scalars(
        select(Character).where(
            Character.id.in_(member_ids),
            or_(Character.is_official.is_(True), Character.owner_id == current_user.id),
        )
    ).all()
    by_id = {c.id: c for c in allowed_chars}
    by_id[primary_char.id] = primary_char

    ordered_chars: List[Character] = []
    seen = set()
    for cid in [primary_char.id, *member_ids]:
        if cid in by_id and cid not in seen:
            seen.add(cid)
            ordered_chars.append(by_id[cid])
            if len(ordered_chars) >= 6:
                break

    muted_set = set(muted_ids)
    serialized: List[Dict[str, Any]] = []
    for c in ordered_chars:
        try:
            tags = json.loads(c.tags_json or "[]")
            if not isinstance(tags, list):
                tags = []
        except Exception:
            tags = []
        serialized.append(
            {
                "id": c.id,
                "name": c.name,
                "title": c.title,
                "portraitUrl": c.portrait_url or "",
                "accentHex": c.accent_hex or "#FB7299",
                "tags": tags,
                "isPrimary": c.id == primary_char.id,
                "isMuted": c.id in muted_set,
            }
        )
    return ordered_chars, serialized


@router.get("/chats/{chat_id}/group")
def get_chat_group_config(
    chat_id: str,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    session, primary_char = _get_owned_session(db, current_user, chat_id)
    cfg = normalize_group_config(getattr(session, "group_config_json", "{}"), primary_char.id)
    _, members_payload = _resolve_group_members(
        db, current_user, primary_char, cfg["memberCharacterIds"], cfg["mutedCharacterIds"]
    )
    return {
        "enabled": cfg["enabled"],
        "turnPolicy": cfg["turnPolicy"],
        "mutedCharacterIds": cfg["mutedCharacterIds"],
        "members": members_payload,
    }


@router.put("/chats/{chat_id}/group")
def update_chat_group_config(
    chat_id: str,
    req: SaveGroupConfigRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    session, primary_char = _get_owned_session(db, current_user, chat_id)
    existing = normalize_group_config(getattr(session, "group_config_json", "{}"), primary_char.id)
    merged = normalize_group_config(
        {
            "enabled": req.enabled,
            "memberCharacterIds": req.memberCharacterIds,
            "turnPolicy": req.turnPolicy,
            "mutedCharacterIds": req.mutedCharacterIds,
            "nextTurnIndex": existing.get("nextTurnIndex", 0),
        },
        primary_char.id,
    )
    ordered_chars, members_payload = _resolve_group_members(
        db, current_user, primary_char, merged["memberCharacterIds"], merged["mutedCharacterIds"]
    )
    merged["memberCharacterIds"] = [c.id for c in ordered_chars]
    merged["mutedCharacterIds"] = [
        cid for cid in merged["mutedCharacterIds"] if cid in merged["memberCharacterIds"]
    ]
    session.group_config_json = json.dumps(merged, ensure_ascii=False)
    session.updated_at = datetime.now(timezone.utc)
    db.commit()
    return {
        "enabled": merged["enabled"],
        "turnPolicy": merged["turnPolicy"],
        "mutedCharacterIds": merged["mutedCharacterIds"],
        "members": members_payload,
    }


@router.post("/chats/{chat_id}/group/turn")
async def trigger_group_chat_turn(
    chat_id: str,
    req: GroupTurnRequest,
    request_key: Optional[str] = Header(None, alias="Idempotency-Key", min_length=1, max_length=128),
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """多角色群聊导演发言端点：
    - 支持用户发言（content 非空）或导演推进接话（content 为空直接让下一位角色发言）；
    - 根据 turnPolicy / @点名 / 旁观静音规则选出本轮发言队列；
    - 仅对队首角色立即启动单任务 SSE 流式生成，其余队列通过 `remainingSpeakerIds` 交由前端串行接力，
      彻底杜绝多角色并发扣费竞争，并支持随时按 Esc 叫停。
    """
    session, primary_char = _get_owned_session(db, current_user, chat_id)
    cfg = normalize_group_config(getattr(session, "group_config_json", "{}"), primary_char.id)
    ordered_chars, members_payload = _resolve_group_members(
        db, current_user, primary_char, cfg["memberCharacterIds"], cfg["mutedCharacterIds"]
    )
    chars_by_id = {c.id: c for c in ordered_chars}

    clean_content = req.content.strip()
    fingerprint = _request_fingerprint(
        "group_turn",
        [clean_content, req.mentionedCharacterIds, req.directorInstruction.strip()],
    )
    replay = _replay_request(db, chat_id, request_key, fingerprint)
    if replay is not None:
        return replay

    budget = _resolve_context_budget(db, current_user, session)
    official_model = budget["officialModel"]
    if official_model is not None:
        recover_expired(db, current_user.id)
        has_price = (
            float(official_model.input_price_per_m or 0) > 0
            or float(official_model.output_price_per_m or 0) > 0
        )
        if has_price and float(current_user.wallet_balance or 0.0) <= 0.0:
            raise HTTPException(
                status_code=402,
                detail="钱包余额不足，请前往「我的钱包」充值或兑换券，或切换为自定义 API 模型",
            )

    receipt, replay = _claim_request(db, chat_id, request_key, fingerprint)
    if replay is not None:
        return replay

    prior_msgs = _load_session_messages(db, chat_id)
    recent_speaker_ids: List[str] = []
    for m in prior_msgs[-6:]:
        if m.role == "assistant":
            try:
                meta_obj = json.loads(getattr(m, "meta_json", "") or "{}")
                sid = meta_obj.get("speakerCharacterId")
                if sid:
                    recent_speaker_ids.append(str(sid))
            except Exception:
                pass

    selected_speakers, next_idx = select_group_speakers(
        cfg,
        members_payload,
        user_text=clean_content,
        mentioned_character_ids=req.mentionedCharacterIds or None,
        recent_speaker_ids=recent_speaker_ids,
    )
    speaker_meta = selected_speakers[0]
    speaker_char = chars_by_id.get(speaker_meta["id"], primary_char)
    remaining_ids = [s["id"] for s in selected_speakers[1:]]

    cfg["nextTurnIndex"] = next_idx
    session.group_config_json = json.dumps(cfg, ensure_ascii=False)

    max_seq = (
        db.scalar(
            select(func.max(ChatMessageEntity.seq)).where(
                ChatMessageEntity.chat_id == chat_id
            )
        )
        or 0
    )

    user_msg: Optional[ChatMessageEntity] = None
    next_seq = max_seq + 1
    if clean_content:
        user_msg = ChatMessageEntity(
            chat_id=chat_id,
            seq=next_seq,
            role="user",
            branches_json=json.dumps([clean_content], ensure_ascii=False),
            active_branch_index=0,
            status="done",
            voice_duration_sec=req.voiceDurationSec,
        )
        db.add(user_msg)
        next_seq += 1

    ai_meta = {
        "speakerCharacterId": speaker_char.id,
        "speakerName": speaker_char.name,
        "speakerAvatar": speaker_char.portrait_url or "",
        "speakerAccentHex": speaker_char.accent_hex or "#FB7299",
    }
    ai_msg = ChatMessageEntity(
        chat_id=chat_id,
        seq=next_seq,
        role="assistant",
        branches_json=json.dumps([""], ensure_ascii=False),
        active_branch_index=0,
        status="generating",
        meta_json=json.dumps(ai_meta, ensure_ascii=False),
    )
    db.add(ai_msg)
    db.flush()
    if user_msg is not None:
        db.refresh(user_msg)
    db.refresh(ai_msg)

    all_msgs = db.scalars(
        select(ChatMessageEntity)
        .where(
            ChatMessageEntity.chat_id == chat_id,
            ChatMessageEntity.seq < ai_msg.seq,
        )
        .order_by(ChatMessageEntity.seq.asc())
    ).all()

    history_pairs: List[Dict[str, str]] = []
    for m in all_msgs:
        ser = _serialize_message(m)
        branches = ser["branches"]
        active_text = branches[ser["activeBranchIndex"]]
        if m.role == "assistant" and ser.get("speakerName"):
            active_text = f"【{ser['speakerName']}】\n{active_text}"
        history_pairs.append({"role": m.role, "content": active_text})

    candidate_lore = _collect_candidate_lore_entries(
        db=db, session=session, character=speaker_char
    )
    current_aff = _latest_affinity(all_msgs, speaker_char.initial_affinity)
    _pid, _pname, preset_dict = _resolve_session_preset(db, current_user, session)
    player_name, player_description, persona_depth = _player_identity(
        db, current_user, session
    )
    opts, archived_count, summary = _archive(db, session, history_pairs, False)
    lore_hits: List[Dict[str, Any]] = []
    prompt_messages = _bounded_messages(
        budget,
        preset_dict,
        **_macro_times(all_msgs),
        char_name=speaker_char.name,
        char_title=speaker_char.title,
        system_persona=speaker_char.system_persona,
        persona_depth=persona_depth,
        user_name=player_name,
        user_persona=player_description,
        enable_status_bar=speaker_char.enable_status_bar,
        initial_location=speaker_char.initial_location,
        current_affinity=current_aff,
        candidate_lore_entries=candidate_lore,
        history=history_pairs[archived_count:],
        archived_history=history_pairs[:archived_count],
        keep_status=opts.keepStatus,
        regex_rules=opts.regexRules,
        memory_note=session.memory_note,
        archived_summary=summary,
        raw_card_json=speaker_char.raw_card_json,
        max_context_chars=budget["maxContextChars"],
        lore_hits_out=lore_hits,
    )

    director_prompt = build_group_director_prompt(
        speaker=speaker_meta,
        all_members=members_payload,
        muted_ids=cfg["mutedCharacterIds"],
        user_name=player_name,
        director_instruction=req.directorInstruction.strip(),
    )
    prompt_messages = apply_session_studio_prompt_overlays(
        prompt_messages=prompt_messages,
        session=session,
        character=speaker_char,
        director_extra_prompt=director_prompt,
    )
    _set_message_worldbook_hits(ai_msg, lore_hits)
    used_tokens = estimate_messages_tokens(prompt_messages)

    task_id = receipt.task_id if receipt is not None else "tsk_" + uuid.uuid4().hex
    response = {
        "userMessage": _serialize_message(user_msg) if user_msg is not None else None,
        "assistantMessage": _serialize_message(ai_msg),
        "speaker": speaker_meta,
        "remainingSpeakerIds": remaining_ids,
        "taskId": task_id,
        "contextTokensUsed": used_tokens,
        "contextLimitTokens": budget["contextLimitTokens"],
    }
    if receipt is not None:
        receipt.response_json = json.dumps(response, ensure_ascii=False)
    db.commit()

    generation_hub.start_generation(
        task_id=task_id,
        chat_id=chat_id,
        message_id=ai_msg.id,
        branch_index=0,
        prompt_messages=prompt_messages,
        temperature=session.temperature,
        sampling=preset_dict.get("sampling"),
        user_id=current_user.id,
        char_name=speaker_char.name,
        default_location=speaker_char.initial_location,
        enable_status_bar=speaker_char.enable_status_bar,
        fallback_affinity=current_aff,
        official_model_id=official_model.id if official_model is not None else None,
        extra_regex_scripts=extract_card_regex_scripts(speaker_char.raw_card_json),
        user_name=player_name,
    )

    if opts.autoSummarize and archived_count > session.merged_count:
        _schedule_summary(chat_id, current_user.id)
    return response
