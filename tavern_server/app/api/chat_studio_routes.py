"""墨屿酒馆 · 剧情工坊四合一核心路由（Chat Studio Routes）：
1. 可视化上下文编译器 & Token 预算工作台（Context Compiler & Prompt AST）
2. 结构化剧情状态 & 关系变量引擎（Story State & Versioned Diff/Rollback）
3. 节点级世界线分支树 & 双线并排对比合并（Worldline Tree / Diff / Merge）
4. 多角色群聊剧场 & 导演式轮流发言（Group Theater & Director Turn Engine）
"""
from datetime import datetime, timezone
import json
from typing import Any, Dict, List, Literal, Optional
from urllib.parse import quote
import uuid
from fastapi import APIRouter, Depends, Header, HTTPException, Query
from fastapi.responses import Response
from pydantic import BaseModel, Field
from sqlalchemy import delete, func, select, update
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
from ..engine.plugin_engine import normalize_plugin_hooks
from ..engine.preset_engine import normalize_prompts
from ..engine.story_studio import (
    apply_story_state_patch,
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
from ..engine.st_chat_jsonl import (
    parse_sillytavern_jsonl,
    serialize_sillytavern_jsonl,
)
from ..engine.plugin_engine import capture_dynamic_plugin_injections_snapshot
from ..engine.user_regex import collect_user_regex_scripts
from ..models.entities import (
    ArchivedMemoryBlock,
    Character,
    ChatMemoryEntry,
    ChatMessageEntity,
    ChatRequestReceipt,
    ChatSession,
    User,
    UserPlugin,
)
from ..services.wallet_holds import recover_expired
from ..workers.generation_hub import generation_hub
from .chat_routes import (
    _archive,
    _build_opening_branches,
    _build_turn_prompt,
    _capture_turn_baseline_meta,
    _resolve_group_members,
    _claim_request,
    _collect_candidate_lore_entries,
    _player_identity,
    _prompt_input_limit,
    _replay_request,
    _request_fingerprint,
    _resolve_context_budget,
    _resolve_session_preset,
    _resolve_turn_temperature,
    _schedule_summary,
    _serialize_message,
    _settle_stale_generating_placeholders,
    _set_message_memory_hits,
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


def _lock_worldline_session(db: Session, user: User, chat_id: str) -> ChatSession:
    # 先锁定会话再读取快照，防止两个设备同时切线时覆盖彼此的记忆。
    db.execute(update(ChatSession).where(
        ChatSession.id == chat_id, ChatSession.user_id == user.id,
    ).values(memory_version=ChatSession.memory_version))
    session, _ = _get_owned_session(db, user, chat_id)
    return session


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


def _snapshot_memory(session: ChatSession) -> Dict[str, Any]:
    return {
        "storyStateJson": session.story_state_json,
        "mvuStateJson": getattr(session, "mvu_state_json", "{}") or "{}",
        "memoryDbJson": getattr(session, "memory_db_json", "{}") or "{}",
        "memoryNote": session.memory_note,
        "mergedSummary": session.merged_summary,
        "mergedDigest": session.merged_digest,
        "mergedCount": session.merged_count,
    }


def _ensure_worldline_store(session: ChatSession, rows: List[ChatMessageEntity]) -> Dict[str, Any]:
    store = normalize_worldlines_store(session.worldlines_json)
    active = next(w for w in store["worldlines"] if w["id"] == store["activeWorldlineId"])
    active["snapshotMessages"] = _snapshot_rows(rows)
    active["messageCount"] = len(rows)
    active["snapshotMemory"] = _snapshot_memory(session)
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
    for idx_m, m in enumerate(all_msgs):
        ser = _serialize_message(m)
        if ser.get("isHidden") and idx_m < len(all_msgs) - 1:
            continue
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
    opts, archived_count, summary = _archive(db, session, history_pairs, False, config=compiler_config)
    active_hist = history_pairs[archived_count:]
    budget = _resolve_context_budget(db, current_user, session)
    max_context_chars = int(budget.get("maxContextChars") or 24000)
    lore_static_cap = max(24000, min(160000, int(max_context_chars * 0.25)))
    lore_dynamic_cap = max(24000, min(160000, int(max_context_chars * 0.30)))

    recent_text = "\n".join(m.get("content", "") for m in active_hist[-8:])
    zones = resolve_lorebook_zones(
        all_entries=candidate_lore,
        recent_messages_text=recent_text,
        max_static_chars=lore_static_cap,
        max_dynamic_chars=lore_dynamic_cap,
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

    # 1B. 已启用插件的提示词注入块（与发送时实际注入保持一致）
    enabled_plugins = db.scalars(
        select(UserPlugin)
        .where(UserPlugin.user_id == current_user.id, UserPlugin.is_enabled.is_(True))
        .order_by(UserPlugin.load_order.asc(), UserPlugin.created_at.asc())
    ).all()
    plugin_inj_texts: List[str] = []
    plugin_names: List[str] = []
    for plg in enabled_plugins:
        try:
            hooks = normalize_plugin_hooks(json.loads(plg.hooks_json or "{}"))
        except Exception:
            continue
        for inj in hooks.get("promptInjections") or []:
            if not inj.get("enabled", True):
                continue
            txt = expand_macros(
                str(inj.get("content") or "").strip(),
                character.name,
                player_name,
                persona=player_description,
            )
            if txt:
                plugin_inj_texts.append(f"[{plg.name}] {txt}")
                if plg.name not in plugin_names:
                    plugin_names.append(plg.name)
    if plugin_inj_texts:
        blocks.append(
            {
                "blockId": "plugin_injections",
                "sourceType": "preset",
                "title": f"扩展插件注入（{'、'.join(plugin_names[:2])}）",
                "role": "system",
                "content": "\n\n".join(plugin_inj_texts),
                "priority": 95,
                "canExclude": False,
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


class StartNewChatRequest(BaseModel):
    title: str = Field(default="", max_length=80)
    archiveCurrent: bool = True
    openingBranchIndex: int = Field(default=0, ge=0, le=50)


class DiffWorldlinesRequest(BaseModel):
    leftWorldlineId: str
    rightWorldlineId: str


class MergeWorldlineNodeRequest(BaseModel):
    sourceWorldlineId: str
    seq: int = Field(ge=1)


def _replace_session_messages_from_snapshot(
    db: Session,
    session: ChatSession,
    node: Dict[str, Any],
) -> List[ChatMessageEntity]:
    snapshot_items = node.get("snapshotMessages") or []
    # 旧版本只保存了消息。缺少快照时从角色初始状态开始，避免带入离开前的剧情。
    memory = node.get("snapshotMemory") or {}
    session.story_state_json = memory.get("storyStateJson") or "{}"
    session.mvu_state_json = memory.get("mvuStateJson") or "{}"
    if "memoryDbJson" in memory:
        session.memory_db_json = memory.get("memoryDbJson") or "{}"
    session.memory_note = memory.get("memoryNote") or ""
    session.merged_summary = memory.get("mergedSummary") or ""
    session.merged_digest = memory.get("mergedDigest") or ""
    session.merged_count = int(memory.get("mergedCount") or 0)
    # 版本在整个会话内单调递增，防止旧页签或后台摘要覆盖新世界线。
    session.memory_version += 1
    generation_hub.abort_tasks_for_chat(session.id)
    generation_hub.forget_payload(session.id)
    db.execute(update(ChatRequestReceipt).where(
        ChatRequestReceipt.chat_id == session.id
    ).values(response_json=""))
    db.execute(delete(ChatMessageEntity).where(ChatMessageEntity.chat_id == session.id))
    db.execute(delete(ArchivedMemoryBlock).where(ArchivedMemoryBlock.chat_id == session.id))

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
    session = _lock_worldline_session(db, current_user, chat_id)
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
        # 从历史楼层分叉时没有该时刻的完整记忆，不能带入后续剧情。
        "snapshotMemory": _snapshot_memory(session) if fork_seq == len(rows) else {},
    }
    store["worldlines"].append(new_node)

    # 平行世界线分叉时，将父线中截止到分叉楼层的结构化记忆条目无损克隆到新世界线，保证分叉后前情记忆不断层
    fork_max_seq = max((int(m.seq or 0) for m in target_rows), default=0)
    parent_mem_rows = list(
        db.scalars(
            select(ChatMemoryEntry)
            .where(
                ChatMemoryEntry.chat_id == chat_id,
                ChatMemoryEntry.worldline_id == parent_id,
            )
            .order_by(ChatMemoryEntry.entry_index.asc())
        ).all()
    )
    clone_idx = 1
    for p_mem in parent_mem_rows:
        p_kind = getattr(p_mem, "entry_kind", "story") or "story"
        if int(p_mem.source_end_seq or 0) <= fork_max_seq or p_kind == "writing_directive":
            db.add(
                ChatMemoryEntry(
                    chat_id=chat_id,
                    worldline_id=new_id,
                    entry_index=clone_idx,
                    source_start_seq=p_mem.source_start_seq,
                    source_end_seq=p_mem.source_end_seq,
                    title=p_mem.title,
                    summary=p_mem.summary,
                    entry_kind=p_kind,
                    recall_tags_json=p_mem.recall_tags_json,
                    entities_json=p_mem.entities_json,
                    importance=p_mem.importance,
                    locked=p_mem.locked,
                    archived_in_macro=p_mem.archived_in_macro,
                    embedding_json=p_mem.embedding_json,
                    embedding_model=p_mem.embedding_model,
                )
            )
            clone_idx += 1

    rebuilt_msgs: Optional[List[ChatMessageEntity]] = None
    if req.switchImmediately:
        store["activeWorldlineId"] = new_id
        rebuilt_msgs = _replace_session_messages_from_snapshot(db, session, new_node)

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


@router.post("/chats/{chat_id}/new-chat")
def start_new_chat_for_same_character(
    chat_id: str,
    req: StartNewChatRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """同一张角色卡开启全新对话：默认自动归档当前聊天记录至历史世界线中（随时可切回），
    并从角色开场白（含多开场白分支）开启一条干净的新聊天，同时保留已绑定的世界书、预设与温度。"""
    session = _lock_worldline_session(db, current_user, chat_id)
    character = db.get(Character, session.character_id)
    if not character:
        raise HTTPException(status_code=404, detail="角色不存在")

    rows = _load_session_messages(db, chat_id)
    store = _ensure_worldline_store(session, rows)

    opening_name, opening_persona, _ = _player_identity(db, current_user, session)
    opening_branches = _build_opening_branches(
        character, opening_name, opening_persona
    )
    branch_idx = (
        max(0, min(req.openingBranchIndex, len(opening_branches) - 1))
        if opening_branches
        else 0
    )

    fresh_opening_snap: List[Dict[str, Any]] = []
    if opening_branches:
        init_status = (
            json.dumps(
                {
                    "timeText": "23:10 · 新篇章",
                    "location": character.initial_location,
                    "mood": "平静 · 略带好奇",
                    "affinity": character.initial_affinity,
                    "innerThought": f"“今晚又迎来了「{opening_name}」，会展开怎样的新故事呢。”",
                },
                ensure_ascii=False,
            )
            if character.enable_status_bar
            else ""
        )
        fresh_opening_snap = [
            {
                "id": f"open_{uuid.uuid4().hex[:10]}",
                "seq": 1,
                "role": "assistant",
                "branches": opening_branches,
                "activeBranchIndex": branch_idx,
                "status": "done",
                "statusDataJson": init_status,
                "metaJson": "{}",
                "voiceDurationSec": None,
            }
        ]

    if req.archiveCurrent:
        next_num = len(store["worldlines"]) + 1
        title = req.title.strip() or f"新对话 #{next_num - 1}"
        new_id = f"wl_{uuid.uuid4().hex[:10]}"
        new_node = {
            "id": new_id,
            "name": title,
            "tag": "新聊天",
            "summary": "同一角色卡开启的全新对话（旧记录已保留，随时可切回）",
            "parentWorldlineId": None,
            "forkFromMessageId": None,
            "forkFromSeq": len(fresh_opening_snap),
            "colorHex": "#10B981",
            "createdAt": datetime.now(timezone.utc).isoformat(),
            "messageCount": len(fresh_opening_snap),
            "snapshotMessages": fresh_opening_snap,
            "snapshotMemory": {},
        }
        store["worldlines"].append(new_node)
        store["activeWorldlineId"] = new_id
        rebuilt_msgs = _replace_session_messages_from_snapshot(db, session, new_node)
        target_id = new_id
    else:
        active_node = next(
            w for w in store["worldlines"] if w["id"] == store["activeWorldlineId"]
        )
        if req.title.strip():
            active_node["name"] = req.title.strip()
        active_node["snapshotMessages"] = fresh_opening_snap
        active_node["snapshotMemory"] = {}
        active_node["messageCount"] = len(fresh_opening_snap)
        rebuilt_msgs = _replace_session_messages_from_snapshot(db, session, active_node)
        target_id = active_node["id"]

    session.worldlines_json = json.dumps(store, ensure_ascii=False)
    session.updated_at = datetime.now(timezone.utc)
    db.commit()

    tree = build_worldline_tree(
        store["worldlines"], store["activeWorldlineId"], len(rebuilt_msgs)
    )
    used_tokens = (
        estimate_messages_tokens(
            [{"role": "assistant", "content": opening_branches[branch_idx]}]
        )
        if opening_branches
        else 0
    )
    return {
        "activeWorldlineId": store["activeWorldlineId"],
        "createdWorldlineId": target_id,
        "worldlines": tree,
        "messages": [_serialize_message(m) for m in rebuilt_msgs],
        "contextTokensUsed": used_tokens,
    }


@router.post("/chats/{chat_id}/worldlines/{worldline_id}/switch")
def switch_chat_worldline(
    chat_id: str,
    worldline_id: str,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    session = _lock_worldline_session(db, current_user, chat_id)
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

    rebuilt = _replace_session_messages_from_snapshot(db, session, target)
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
    session = _lock_worldline_session(db, current_user, chat_id)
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
    session.memory_version += 1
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
    session = _lock_worldline_session(db, current_user, chat_id)
    rows = _load_session_messages(db, chat_id)
    store = _ensure_worldline_store(session, rows)
    if worldline_id == "main" or worldline_id == store["activeWorldlineId"]:
        raise HTTPException(status_code=400, detail="不能删除根主线或当前正在进行的世界线")

    before_len = len(store["worldlines"])
    store["worldlines"] = [w for w in store["worldlines"] if w.get("id") != worldline_id]
    if len(store["worldlines"]) == before_len:
        raise HTTPException(status_code=404, detail="目标世界线不存在")

    db.execute(
        delete(ChatMemoryEntry).where(
            ChatMemoryEntry.chat_id == chat_id,
            ChatMemoryEntry.worldline_id == worldline_id,
        )
    )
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

    generation_hub.abort_tasks_for_chat(chat_id)
    _settle_stale_generating_placeholders(db, chat_id)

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
    if not clean_content and req.mentionedCharacterIds and not any(
        speaker["id"] in req.mentionedCharacterIds for speaker in selected_speakers
    ):
        raise HTTPException(status_code=409, detail="指定发言角色已退出或已被静音")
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
        "directorInstruction": req.directorInstruction.strip(),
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

    pre_turn_story_json = str(getattr(session, "story_state_json", "{}") or "{}")
    pre_turn_dyn_inj = capture_dynamic_plugin_injections_snapshot(db, current_user.id)
    turn = _build_turn_prompt(
        db, current_user, session, speaker_char, all_msgs, budget,
        group={
            "speaker": speaker_meta, "all_members": members_payload,
            "muted_ids": cfg["mutedCharacterIds"], "director_instruction": req.directorInstruction.strip(),
        },
    )
    _capture_turn_baseline_meta(
        ai_msg,
        pre_story_state_json=pre_turn_story_json,
        pre_mvu_state_json=str(getattr(session, "mvu_state_json", "{}") or "{}"),
        pre_dynamic_plugin_injections=pre_turn_dyn_inj,
    )
    _set_message_worldbook_hits(ai_msg, turn.lore_hits)
    _set_message_memory_hits(ai_msg, turn.memory_hits)
    used_tokens = estimate_messages_tokens(turn.messages)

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
    session.updated_at = datetime.now(timezone.utc)
    db.commit()

    generation_hub.start_generation(
        task_id=task_id,
        chat_id=chat_id,
        message_id=ai_msg.id,
        branch_index=0,
        prompt_messages=turn.messages,
        temperature=_resolve_turn_temperature(turn.sampling, session.temperature),
        sampling=turn.sampling,
        user_id=current_user.id,
        char_name=speaker_char.name,
        default_location=speaker_char.initial_location,
        enable_status_bar=speaker_char.enable_status_bar,
        fallback_affinity=turn.affinity,
        official_model_id=official_model.id if official_model is not None else None,
        extra_regex_scripts=[
            *collect_user_regex_scripts(
                current_user, character_id=speaker_char.id, layer="display"
            ),
            *(extract_card_regex_scripts(speaker_char.raw_card_json) or ()),
        ],
        user_name=turn.player_name,
    )

    if turn.needs_summary:
        _schedule_summary(chat_id, current_user.id)
    return response


class ImportChatJsonlRequest(BaseModel):
    content: str = Field(min_length=1, max_length=12_000_000)
    mode: Literal["new_worldline", "append", "replace"] = "new_worldline"
    worldlineName: str = Field(default="", max_length=80)
    filename: str = Field(default="", max_length=160)


def _serialize_worldline_snapshot_message(
    item: Dict[str, Any],
    *,
    fallback_seq: int,
) -> Dict[str, Any]:
    """将历史世界线快照中的消息节点转换为与 `_serialize_message` 一致的完整前端导出格式。"""
    raw_branches = item.get("branches")
    if isinstance(raw_branches, list) and raw_branches:
        branches = [str(b or "") for b in raw_branches]
    else:
        branches = [str(item.get("content") or "")]
    try:
        idx = int(item.get("activeBranchIndex") or 0)
    except (TypeError, ValueError):
        idx = 0
    idx = max(0, min(len(branches) - 1, idx))
    status_data = None
    raw_sd = item.get("statusDataJson")
    if isinstance(raw_sd, str) and raw_sd.strip():
        try:
            parsed_sd = json.loads(raw_sd)
            if isinstance(parsed_sd, dict):
                status_data = parsed_sd
        except Exception:
            status_data = None
    meta_obj: Dict[str, Any] = {}
    raw_meta = item.get("metaJson")
    if isinstance(raw_meta, str) and raw_meta.strip():
        try:
            parsed_m = json.loads(raw_meta)
            if isinstance(parsed_m, dict):
                meta_obj = parsed_m
        except Exception:
            meta_obj = {}
    role = "user" if item.get("role") == "user" else "assistant"
    created_at = str(
        item.get("createdAt")
        or meta_obj.get("importedSendDate")
        or datetime.now(timezone.utc).isoformat()
    )
    return {
        "id": str(item.get("id") or f"wl_msg_{fallback_seq}"),
        "seq": int(item.get("seq") or fallback_seq),
        "role": role,
        "branches": branches,
        "activeBranchIndex": idx,
        "isStreaming": False,
        "status": "done",
        "statusData": status_data,
        "voiceDurationSec": item.get("voiceDurationSec"),
        "speakerCharacterId": meta_obj.get("speakerCharacterId"),
        "speakerName": meta_obj.get("speakerName") or meta_obj.get("importedSpeaker"),
        "speakerAvatar": meta_obj.get("speakerAvatar"),
        "speakerAccentHex": meta_obj.get("speakerAccentHex"),
        "illustrations": meta_obj.get("illustrations")
        if isinstance(meta_obj.get("illustrations"), list)
        else [],
        "createdAt": created_at,
    }


def _collect_export_worldline_messages(
    rows: List[ChatMessageEntity],
    store: Dict[str, Any],
    worldline_id: Optional[str],
) -> tuple[str, str, List[Dict[str, Any]], List[Dict[str, Any]]]:
    """解析待导出的世界线范围（默认当前活跃线；支持指定历史线 ID 或 'all' 全世界线合集）。"""
    active_id = str(store.get("activeWorldlineId") or "main")
    worldlines = list(store.get("worldlines") or [])
    req_wl = (worldline_id or "").strip()

    if req_wl.lower() == "all":
        volumes: List[Dict[str, Any]] = []
        flat_msgs: List[Dict[str, Any]] = []
        for wl in worldlines:
            wid = str(wl.get("id") or "")
            wname = str(wl.get("name") or "未命名世界线")
            if wid == active_id:
                wl_msgs = [_serialize_message(m) for m in rows]
            else:
                snaps = list(wl.get("snapshotMessages") or [])
                wl_msgs = [
                    _serialize_worldline_snapshot_message(item, fallback_seq=i)
                    for i, item in enumerate(snaps, start=1)
                    if isinstance(item, dict)
                ]
            volumes.append(
                {
                    "id": wid,
                    "name": wname,
                    "tag": str(wl.get("tag") or ""),
                    "isActive": wid == active_id,
                    "messageCount": len(wl_msgs),
                    "messages": wl_msgs,
                }
            )
            flat_msgs.extend(wl_msgs)
        return "all", "全部世界线合集", flat_msgs, volumes

    target_id = req_wl or active_id
    target_node = next((w for w in worldlines if w.get("id") == target_id), None)
    if target_node is None:
        raise HTTPException(status_code=404, detail="指定的世界线不存在")

    wname = str(target_node.get("name") or "当前主线")
    if target_id == active_id:
        msgs = [_serialize_message(m) for m in rows]
    else:
        snaps = list(target_node.get("snapshotMessages") or [])
        msgs = [
            _serialize_worldline_snapshot_message(item, fallback_seq=i)
            for i, item in enumerate(snaps, start=1)
            if isinstance(item, dict)
        ]
    volumes = [
        {
            "id": target_id,
            "name": wname,
            "tag": str(target_node.get("tag") or ""),
            "isActive": target_id == active_id,
            "messageCount": len(msgs),
            "messages": msgs,
        }
    ]
    return target_id, wname, msgs, volumes


@router.get("/chats/{chat_id}/export-full")
def export_chat_full_messages(
    chat_id: str,
    worldlineId: Optional[str] = Query(default=None),
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """全量无截断导出会话剧情数据（绕过前端分页窗口，直接从数据库按 seq 升序完整返回全部楼层；支持指定世界线或 worldlineId=all）。"""
    session, character = _get_owned_session(db, current_user, chat_id)
    rows = _load_session_messages(db, chat_id)
    store = _ensure_worldline_store(session, rows)
    player_name, _, _ = _player_identity(db, current_user, session)
    tree = build_worldline_tree(
        store["worldlines"], store["activeWorldlineId"], len(rows)
    )
    resolved_wl_id, resolved_wl_name, messages, volumes = _collect_export_worldline_messages(
        rows, store, worldlineId
    )
    return {
        "chatId": session.id,
        "characterId": character.id,
        "characterName": character.name,
        "playerName": player_name,
        "activeWorldlineId": store["activeWorldlineId"],
        "selectedWorldlineId": resolved_wl_id,
        "selectedWorldlineName": resolved_wl_name,
        "totalMessages": len(messages),
        "worldlines": tree,
        "volumes": volumes,
        "messages": messages,
    }


@router.get("/chats/{chat_id}/export-jsonl")
def export_chat_sillytavern_jsonl(
    chat_id: str,
    worldlineId: Optional[str] = Query(default=None),
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """无损导出标准 SillyTavern `.jsonl` 聊天记录（全量无截断，支持指定世界线或当前主线，完整保留多分支 swipes 与时间线）。"""
    session, character = _get_owned_session(db, current_user, chat_id)
    rows = _load_session_messages(db, chat_id)
    store = _ensure_worldline_store(session, rows)
    player_name, _, _ = _player_identity(db, current_user, session)
    _, _, serialized, _ = _collect_export_worldline_messages(rows, store, worldlineId)
    body = serialize_sillytavern_jsonl(
        character_name=character.name,
        user_name=player_name,
        messages=serialized,
    )
    utf8_name = quote(f"{character.name}-moyu-chat.jsonl")
    return Response(
        body,
        media_type="application/x-ndjson; charset=utf-8",
        headers={
            "Content-Disposition": (
                f'attachment; filename="moyu-chat-{chat_id}.jsonl"; '
                f"filename*=UTF-8''{utf8_name}"
            )
        },
    )


@router.post("/chats/{chat_id}/import-jsonl")
def import_chat_sillytavern_jsonl(
    chat_id: str,
    req: ImportChatJsonlRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """无损导入 SillyTavern `.jsonl` / JSON 聊天记录：
    - new_worldline（推荐默认）：自动保留当前对话世界线，为导入内容创建独立新世界线并切换过去；
    - append：追加到当前对话末尾并保留全部分支；
    - replace：先自动备份当前对话至历史世界线，再用导入记录替换当前对话。
    """
    try:
        parsed = parse_sillytavern_jsonl(req.content)
    except ValueError as exc:
        raise HTTPException(status_code=422, detail=str(exc)) from exc

    session = _lock_worldline_session(db, current_user, chat_id)
    rows = _load_session_messages(db, chat_id)
    store = _ensure_worldline_store(session, rows)
    imported_snaps: List[Dict[str, Any]] = parsed["messages"]

    clean_file_stem = (
        (req.filename or "")
        .strip()
        .rsplit("/", 1)[-1]
        .rsplit("\\", 1)[-1]
    )
    for ext in (".jsonl", ".json", ".txt"):
        if clean_file_stem.lower().endswith(ext):
            clean_file_stem = clean_file_stem[: -len(ext)]
            break
    default_title = (
        req.worldlineName.strip()
        or (f"导入 · {clean_file_stem[:28]}" if clean_file_stem else "")
        or (
            f"导入 · {parsed['characterName'][:24]}"
            if parsed.get("characterName")
            else "SillyTavern 导入存档"
        )
    )

    created_worldline_id: Optional[str] = None
    if req.mode == "new_worldline":
        new_id = f"wl_{uuid.uuid4().hex[:10]}"
        new_node = {
            "id": new_id,
            "name": default_title,
            "tag": "ST导入",
            "summary": f"从 SillyTavern 导入 {parsed['importedCount']} 幕（共 {parsed['swipeCount']} 个分支）",
            "parentWorldlineId": None,
            "forkFromMessageId": None,
            "forkFromSeq": len(imported_snaps),
            "colorHex": "#38BDF8",
            "createdAt": datetime.now(timezone.utc).isoformat(),
            "messageCount": len(imported_snaps),
            "snapshotMessages": imported_snaps,
            "snapshotMemory": {},
        }
        store["worldlines"].append(new_node)
        store["activeWorldlineId"] = new_id
        rebuilt_msgs = _replace_session_messages_from_snapshot(db, session, new_node)
        created_worldline_id = new_id
    elif req.mode == "append":
        next_seq = (rows[-1].seq if rows else 0) + 1
        rebuilt_msgs = list(rows)
        for item in imported_snaps:
            branches = item.get("branches") or [""]
            ent = ChatMessageEntity(
                chat_id=session.id,
                seq=next_seq,
                role="user" if item.get("role") == "user" else "assistant",
                branches_json=json.dumps([str(b) for b in branches], ensure_ascii=False),
                active_branch_index=max(
                    0, min(len(branches) - 1, int(item.get("activeBranchIndex") or 0))
                ),
                status="done",
                status_data_json="",
                meta_json=str(item.get("metaJson") or "{}"),
            )
            db.add(ent)
            rebuilt_msgs.append(ent)
            next_seq += 1
        db.flush()
        for ent in rebuilt_msgs[len(rows) :]:
            db.refresh(ent)
        active_node = next(
            w for w in store["worldlines"] if w["id"] == store["activeWorldlineId"]
        )
        active_node["snapshotMessages"] = _snapshot_rows(rebuilt_msgs)
        active_node["messageCount"] = len(rebuilt_msgs)
        created_worldline_id = active_node["id"]
    else:
        # replace：若当前会话已有对话，先自动留存安全备份世界线，绝不丢历史进度
        if rows:
            backup_id = f"wl_{uuid.uuid4().hex[:10]}"
            backup_node = {
                "id": backup_id,
                "name": f"导入前自动备份 ({len(rows)}幕)",
                "tag": "自动备份",
                "summary": "覆盖导入 SillyTavern 聊天记录前自动保留的旧世界线",
                "parentWorldlineId": None,
                "forkFromMessageId": None,
                "forkFromSeq": len(rows),
                "colorHex": "#F59E0B",
                "createdAt": datetime.now(timezone.utc).isoformat(),
                "messageCount": len(rows),
                "snapshotMessages": _snapshot_rows(rows),
                "snapshotMemory": _snapshot_memory(session),
            }
            store["worldlines"].append(backup_node)
        active_node = next(
            w for w in store["worldlines"] if w["id"] == store["activeWorldlineId"]
        )
        if req.worldlineName.strip():
            active_node["name"] = req.worldlineName.strip()
        active_node["snapshotMessages"] = imported_snaps
        active_node["snapshotMemory"] = {}
        active_node["messageCount"] = len(imported_snaps)
        rebuilt_msgs = _replace_session_messages_from_snapshot(db, session, active_node)
        created_worldline_id = active_node["id"]

    session.worldlines_json = json.dumps(store, ensure_ascii=False)
    session.updated_at = datetime.now(timezone.utc)
    db.commit()

    serialized = [_serialize_message(m) for m in rebuilt_msgs]
    tree = build_worldline_tree(
        store["worldlines"], store["activeWorldlineId"], len(rebuilt_msgs)
    )
    used_tokens = estimate_messages_tokens(
        [
            {
                "role": m["role"],
                "content": m["branches"][m["activeBranchIndex"]],
            }
            for m in serialized[-40:]
        ]
    )
    return {
        "ok": True,
        "mode": req.mode,
        "importedCount": parsed["importedCount"],
        "swipeCount": parsed["swipeCount"],
        "skippedLines": parsed["skippedLines"],
        "truncated": bool(parsed.get("truncated", False)),
        "activeWorldlineId": store["activeWorldlineId"],
        "createdWorldlineId": created_worldline_id,
        "worldlines": tree,
        "messages": serialized,
        "contextTokensUsed": used_tokens,
    }
