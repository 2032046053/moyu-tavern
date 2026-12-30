import json
import re
import uuid
import hashlib
from dataclasses import dataclass
from datetime import datetime, timezone
import asyncio
from types import SimpleNamespace
from typing import Any, Dict, List, Optional
from fastapi import APIRouter, Depends, File, Header, HTTPException, Query, UploadFile
from fastapi.responses import StreamingResponse
from pydantic import BaseModel, Field
from sqlalchemy import delete, func, or_, select, update
from sqlalchemy.orm import Session
from sqlalchemy.exc import IntegrityError
from ..core.config import get_settings
from ..core.database import SessionLocal, get_db
from ..core.security import (
    decode_access_token_claims,
    get_current_user,
)
from ..engine.agent_worldbook import (
    build_entry_composite_key,
    decide_agent_worldbook_for_turn,
    normalize_agent_worldbook_config,
)
from ..engine.card_extensions import (
    apply_mvu_turn_update,
    extract_and_apply_mvu_updates,
    extract_mvu_init_var,
    normalize_mvu_state,
)
from ..engine.macro_and_status import (
    apply_regex_scripts,
    expand_macros,
    extract_card_regex_scripts,
    extract_clean_reply_and_status,
    extract_inline_image_prompt,
    normalize_choice_blocks_for_display,
    detect_preset_or_prompt_leak,
    sanitize_leaked_preset_blocks_for_display,
)
from ..engine.memory_vault import (
    normalize_memory_aux_config,
    normalize_memory_db_config,
    serialize_memory_entry,
)
from ..engine.model_context import (
    estimate_text_tokens,
    estimate_messages_tokens,
    infer_model_context_tokens,
)
from ..engine.ny_bagu_engine import (
    increment_ny_bagu_plugin_stats,
    run_ny_bagu_pipeline,
)
from ..engine.plugin_engine import (
    apply_user_plugins_to_turn,
    capture_dynamic_plugin_injections_snapshot,
    collect_user_plugin_postprocessors,
)
from ..engine.preset_engine import (
    get_default_preset_dict,
    is_suspicious_system_prefill,
    normalize_prompts,
    normalize_sampling,
)
from ..engine.session_worldbooks import (
    _build_session_worldbooks_payload,
    _collect_candidate_lore_entries,
    _count_entry_zones,
    _parse_bound_worldbooks,
    build_companion_binding_entry,
    extract_character_book_meta,
    maybe_promote_legacy_embedded_worldbook,
)
from ..engine.prompt_builder import build_tavern_messages
from ..engine.story_studio import (
    build_group_director_prompt,
    normalize_compiler_config,
    normalize_group_config,
    normalize_worldlines_store,
)
from ..engine.user_regex import (
    apply_user_prompt_regexes_to_messages,
    collect_user_regex_scripts,
    merge_effective_card_and_user_regex_scripts,
)
from ..models.entities import (
    ArchivedMemoryBlock,
    ChatCheckpoint,
    ChatMemoryEntry,
    ChatRequestReceipt,
    Character,
    ChatMessageEntity,
    ChatSession,
    OfficialModel,
    PlayerPersona,
    QuickReply,
    PromptPreset,
    User,
    UserWorldbookDownload,
    WorldbookPackage,
)
from ..services.admin_ops import check_user_daily_spend_limit
from ..services.image_gen_service import (
    INLINE_IMG_PROMPT_PROTOCOL,
    INLINE_IMG_PROMPT_PROTOCOL_SFW,
    normalize_image_gen_config,
    resolve_character_appearance,
)
from ..services.memory_service import (
    _recall_sync_for_turn,
    get_active_worldline_id,
    load_session_memory_entries,
    resolve_vault_memory_for_turn_async,
    rollback_memory_entries_after_seq,
    schedule_memory_extraction,
)
from ..services.rolling_memory import rolling_memory
from ..services.wallet_holds import reserve, release_hold, recover_expired
from ..services.wallet_holds import estimate_request_cost
from ..services import chatgpt_plan, gemini_plan
from ..services.arcadia_service import format_arcadia_for_prompt
from ..services.llm_client import resolve_llm_credentials, stream_llm_completion, transcribe_voice_bytes
from ..workers.generation_hub import OfficialModelSnapshot, generation_hub

router = APIRouter(prefix="/api", tags=["chat"])


class SendMessageRequest(BaseModel):
    content: str
    voiceDurationSec: Optional[int] = None
    directorWhisper: str = Field(default="", max_length=400)
    bannedPhrases: List[str] = Field(default_factory=list, max_length=30)


class PrepareLocalMessageRequest(BaseModel):
    content: str
    clientRequestId: Optional[str] = Field(default=None, min_length=1, max_length=128)
    voiceDurationSec: Optional[int] = None
    localModel: str = ""
    localContextLimit: Optional[int] = None
    directorWhisper: str = Field(default="", max_length=400)
    bannedPhrases: List[str] = Field(default_factory=list, max_length=30)


class PrepareLocalRegenerateRequest(BaseModel):
    clientRequestId: Optional[str] = Field(default=None, min_length=1, max_length=128)
    localModel: str = ""
    localContextLimit: Optional[int] = None


class CommitLocalReplyRequest(BaseModel):
    branchIndex: int = 0
    rawContent: str = ""
    status: str = "done"  # done | aborted | error
    usage: Optional[Dict[str, Any]] = None


class EditMessageRequest(BaseModel):
    content: Optional[str] = None
    activeBranchIndex: Optional[int] = None


class SessionWorldbookBindingInput(BaseModel):
    worldbookId: str
    enabled: bool = True
    scanDepth: int = Field(default=8, ge=1, le=100)
    tokenBudget: int = Field(default=16384, ge=0, le=131072)
    recursive: bool = True
    priority: int = Field(default=100, ge=0, le=1000)
    loadMode: str = "hybrid"  # hybrid | constant | selective


class UpdateSessionWorldbooksRequest(BaseModel):
    bindings: List[SessionWorldbookBindingInput]
    enableEmbeddedLorebook: Optional[bool] = None


class UpdateChatSettingsRequest(BaseModel):
    temperature: Optional[float] = None
    contextLimitTokens: Optional[int] = None  # 0 = 自动跟随当前模型
    presetId: Optional[str] = None
    enableAffinity: Optional[bool] = None
    thinkingMode: Optional[str] = None  # follow | control | disable
    reasoningEffort: Optional[str] = None  # '' | none | minimal | low | medium | high | xhigh
    thinkingBudget: Optional[int] = None  # -1 = 自动随档位, 0 = 关闭, 1..65536 = 显式预算
    disabledLorebookIds: Optional[List[str]] = None
    boundWorldbooks: Optional[List[SessionWorldbookBindingInput]] = None


def _resolve_session_preset(
    db: Session,
    current_user: User,
    session: ChatSession,
) -> tuple[str, str, Dict[str, Any]]:
    user_default_pid = (getattr(current_user, "default_preset_id", "") or "").strip()
    pid = (session.preset_id or "").strip() or user_default_pid or "preset_default"
    entity = db.get(PromptPreset, pid)
    if entity and (entity.is_official or entity.owner_id == current_user.id):
        try:
            sampling = normalize_sampling(json.loads(entity.sampling_json or "{}"))
        except Exception:
            sampling = normalize_sampling({})
        try:
            prompts = normalize_prompts(json.loads(entity.prompts_json or "[]"))
        except Exception:
            prompts = normalize_prompts([])
        return entity.id, entity.name, {"sampling": sampling, "prompts": prompts}
    default_p = get_default_preset_dict()
    return default_p["id"], default_p["name"], default_p


def _resolve_active_official_model(
    db: Session,
    current_user: User,
) -> Optional[OfficialModel]:
    if chatgpt_plan.for_user(current_user) or gemini_plan.for_user(current_user):
        return None
    if (current_user.llm_channel_mode or "custom") != "official":
        return None
    if current_user.official_model_id:
        om = db.get(OfficialModel, current_user.official_model_id)
        if om and om.is_enabled:
            return om
    # 若未指定或已下架，自动回退到首个启用的官方模型
    return db.scalar(
        select(OfficialModel)
        .where(OfficialModel.is_enabled.is_(True))
        .order_by(OfficialModel.sort_order.asc(), OfficialModel.created_at.desc())
        .limit(1)
    )


def _resolve_context_budget(
    db: Session,
    current_user: User,
    session: ChatSession,
) -> Dict[str, Any]:
    official_model = _resolve_active_official_model(db, current_user)
    plan = chatgpt_plan.for_user(current_user)
    gemini = gemini_plan.for_user(current_user)
    if plan or gemini:
        active_plan = plan or gemini
        active_model = active_plan.model
        # Gemini 模型动态获取，上下文统一按 1M（更小模型按 1M 亦安全）
        model_limit = 1_000_000 if gemini else infer_model_context_tokens(active_model)
    elif official_model is not None:
        active_model = official_model.display_name or official_model.model_name
        model_limit = int(
            official_model.context_limit_tokens
            or infer_model_context_tokens(official_model.model_name)
        )
    else:
        settings = get_settings()
        active_model = (
            current_user.custom_llm_model.strip()
            if current_user.custom_llm_model and current_user.custom_llm_model.strip()
            else settings.llm_model
        )
        model_limit = infer_model_context_tokens(active_model)
    saved_limit = int(session.context_limit_tokens or 0)
    auto_mode = saved_limit <= 0
    effective_limit = model_limit if auto_mode else max(4096, min(2097152, saved_limit))
    return {
        "activeModel": active_model,
        "modelContextLimit": model_limit,
        "contextLimitTokens": effective_limit,
        "autoContextLimit": auto_mode,
        "maxContextChars": max(8000, int(effective_limit * 2.0)),
        "officialModel": official_model,
        "channelMode": ("gemini_plan" if gemini else ("chatgpt_plan" if plan else ("official" if official_model is not None else "custom"))),
    }


def _macro_times(rows):
    if not rows:
        return {}
    index = ((len(rows) - 1) // 20) * 20
    anchor = rows[index].created_at.replace(minute=0, second=0, microsecond=0)
    previous = rows[-2] if len(rows) > 1 and rows[-1].role == "user" else rows[-1]
    stamp = previous.created_at
    stamp = stamp if stamp.tzinfo else stamp.replace(tzinfo=timezone.utc)
    return {"macro_anchor": anchor, "idle_seconds": (datetime.now(timezone.utc) - stamp).total_seconds()}


def _hide_excluded_history(history, config):
    # 维持原楼层编号和分块边界，避免被排除的楼层经摘要或语义召回再次进入提示词。
    excluded = set(config["excludedBlockIds"])
    if not any(key.startswith("history_") for key in excluded):
        return history
    return [
        {"role": item["role"], "content": ""}
        if index < len(history) and f"history_{index}" in excluded else item
        for index, item in enumerate(history, start=1)
    ]


def _archive(db, session, history, commit, *, config=None):
    if config is None:
        config = normalize_compiler_config(session.context_compiler_config_json)
    history = _hide_excluded_history(history, config)
    opts = _options(session)
    size = max(0, (len(history) - opts.activeWindow) // opts.chunkSize) * opts.chunkSize
    summary = rolling_memory(db, session.id, history, commit=commit, window=opts.activeWindow, chunk=opts.chunkSize)
    if session.merged_count == size and size and session.merged_digest == _digest(history[:size]):
        summary = session.merged_summary or summary
    return opts, size if summary else 0, summary


def _digest(history):
    return hashlib.sha256(json.dumps(history, ensure_ascii=False, sort_keys=True).encode()).hexdigest()


def _prompt_input_limit(budget, preset):
    output = int((preset.get("sampling") or {}).get("max_tokens") or 2048)
    window = min(budget["contextLimitTokens"], budget["modelContextLimit"])
    # 防止高 max_tokens（如 30000 / 65536）在较小上下文窗口模型下把输入空间扣至 0 触发误报 422：
    # 至少保留一半窗口给输入上下文；大窗口模型仍按精确差值计算。
    reserved_output = (
        min(output, max(0, window // 2))
        if window >= 4096
        else min(output, max(0, window - 512))
    )
    return max(0, window - reserved_output)


def _bounded_messages(budget, preset, **kwargs):
    try:
        return build_tavern_messages(input_limit=_prompt_input_limit(budget, preset), preset=preset, **kwargs)
    except ValueError as exc:
        raise HTTPException(status_code=422, detail=str(exc)) from exc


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

    worldbook_hits: List[Dict[str, Any]] = []
    memory_hits: List[Dict[str, Any]] = []
    story_state_diff: List[Dict[str, Any]] = []
    mvu_diff: List[Dict[str, Any]] = []
    card_html_widgets: List[Dict[str, str]] = []
    illustrations: List[Dict[str, Any]] = []
    inline_image_prompt = ""
    plugin_clean_report: Optional[Dict[str, Any]] = None
    speaker_id = None
    speaker_name = None
    speaker_avatar = None
    speaker_accent = None
    is_hidden = False
    raw_meta = getattr(m, "meta_json", "") or ""
    if raw_meta:
        try:
            meta_obj = json.loads(raw_meta)
            if isinstance(meta_obj, dict):
                if isinstance(meta_obj.get("worldbookHits"), list):
                    worldbook_hits = meta_obj["worldbookHits"]
                if isinstance(meta_obj.get("memoryHits"), list):
                    memory_hits = meta_obj["memoryHits"]
                if isinstance(meta_obj.get("storyStateDiff"), list):
                    story_state_diff = meta_obj["storyStateDiff"]
                if isinstance(meta_obj.get("mvuDiff"), list):
                    mvu_diff = meta_obj["mvuDiff"]
                if isinstance(meta_obj.get("cardHtmlWidgets"), list):
                    card_html_widgets = meta_obj["cardHtmlWidgets"]
                if isinstance(meta_obj.get("illustrations"), list):
                    illustrations = meta_obj["illustrations"]
                inline_image_prompt = str(meta_obj.get("inlineImagePrompt") or "")
                if isinstance(meta_obj.get("pluginCleanReport"), dict):
                    plugin_clean_report = meta_obj["pluginCleanReport"]
                speaker_id = meta_obj.get("speakerCharacterId")
                speaker_name = meta_obj.get("speakerName")
                speaker_avatar = meta_obj.get("speakerAvatar")
                speaker_accent = meta_obj.get("speakerAccentHex")
                is_hidden = bool(meta_obj.get("is_hidden", False))
        except Exception:
            worldbook_hits = []
            memory_hits = []
            story_state_diff = []
            mvu_diff = []
            card_html_widgets = []
            illustrations = []
            inline_image_prompt = ""
            plugin_clean_report = None
            is_hidden = False

    return {
        "id": m.id,
        "seq": m.seq,
        "role": m.role,
        "branches": branches,
        "activeBranchIndex": max(0, min(len(branches) - 1, m.active_branch_index)),
        "status": m.status,
        "isStreaming": m.status == "generating",
        "isHidden": is_hidden,
        "statusData": status_data,
        "worldbookHits": worldbook_hits,
        "memoryHits": memory_hits,
        "storyStateDiff": story_state_diff,
        "mvuDiff": mvu_diff,
        "cardHtmlWidgets": card_html_widgets,
        "illustrations": illustrations,
        "inlineImagePrompt": inline_image_prompt,
        "pluginCleanReport": plugin_clean_report,
        "speakerCharacterId": speaker_id,
        "speakerName": speaker_name,
        "speakerAvatar": speaker_avatar,
        "speakerAccentHex": speaker_accent,
        "voiceDurationSec": m.voice_duration_sec,
        "createdAt": m.created_at.isoformat(),
    }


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


def _reply_speaker(db, user, session, primary, message):
    """从原消息还原发言人和当轮指令，并按当前权限核对群成员。"""
    try:
        meta = json.loads(message.meta_json or "{}")
    except ValueError:
        meta = {}
    speaker_id = meta.get("speakerCharacterId") if isinstance(meta, dict) else None
    if not speaker_id:
        return primary, None
    cfg = normalize_group_config(session.group_config_json, primary.id)
    chars, members = _resolve_group_members(
        db, user, primary, cfg["memberCharacterIds"], cfg["mutedCharacterIds"],
    )
    speaker = next((c for c in chars if c.id == speaker_id), None)
    if speaker is None:
        raise HTTPException(status_code=409, detail="原发言角色已退出群聊或不可用")
    return speaker, {
        "speaker": next(m for m in members if m["id"] == speaker_id),
        "all_members": members,
        "muted_ids": cfg["mutedCharacterIds"],
        "director_instruction": str(meta.get("directorInstruction") or ""),
    }


def _resolve_turn_temperature(
    sampling: Optional[Dict[str, Any]],
    session_temperature: Optional[float],
) -> float:
    """统一解析本轮生效温度：插件显式 temperature 覆盖 > 会话温度滑块（切预设时已同步为预设温度） > 预设温度兜底。"""
    if isinstance(sampling, dict):
        if sampling.get("_plugin_temperature_override") and sampling.get("temperature") is not None:
            return float(sampling["temperature"])
    if session_temperature is not None:
        return float(session_temperature)
    if isinstance(sampling, dict) and sampling.get("temperature") is not None:
        return float(sampling["temperature"])
    return 0.85


def _normalize_thinking_fields(
    thinking_mode: Optional[str],
    reasoning_effort: Optional[str],
    thinking_budget: Optional[int],
) -> tuple[str, str, int]:
    """统一校验会话原生思考档位三元组 (thinking_mode, reasoning_effort, thinking_budget)。"""
    tm = str(thinking_mode or "follow").strip().lower()
    if tm not in ("follow", "control", "disable"):
        tm = "follow"
    eff = str(reasoning_effort or "").strip().lower()
    if eff in ("min", "minimum"):
        eff = "minimal"
    elif eff in ("max", "maximum", "ultra"):
        eff = "xhigh"
    if eff not in ("", "none", "minimal", "low", "medium", "high", "xhigh"):
        eff = ""
    try:
        tb = int(thinking_budget) if thinking_budget is not None else -1
    except (TypeError, ValueError):
        tb = -1
    tb = max(-1, min(65536, tb))
    if tm == "disable":
        eff = "none"
        tb = 0
    elif tm == "control":
        if eff in ("", "none"):
            eff = "medium"
        if tb == 0:
            tb = -1
    else:
        eff = ""
        if tb == 0:
            tb = -1
    return tm, eff, tb


def _apply_session_thinking_override(
    sampling: Optional[Dict[str, Any]],
    session: ChatSession,
) -> Dict[str, Any]:
    """将会话原生「模型思考档位」应用到最终采样包：
    - 当会话设为 follow 且未指定自定义 thinkingBudget（-1）时，完全尊重预设与插件规则；
    - 当会话显式切换为 disable 或 control（或指定 thinkingBudget >= 0）时，立即生效并覆盖默认值。
    """
    out = dict(sampling) if isinstance(sampling, dict) else {}
    tm, eff, tb = _normalize_thinking_fields(
        getattr(session, "thinking_mode", "follow"),
        getattr(session, "reasoning_effort", ""),
        getattr(session, "thinking_budget", -1),
    )
    if tm == "disable":
        out["thinking_mode"] = "disable"
        out["reasoning_effort"] = "none"
        out["thinkingBudget"] = 0
        if isinstance(out.get("extra_body"), dict):
            eb = dict(out["extra_body"])
            eb.pop("thinking_budget", None)
            out["extra_body"] = eb
        return out
    if tm == "control":
        out["thinking_mode"] = "control"
        out["reasoning_effort"] = eff
        if tb > 0:
            out["thinkingBudget"] = tb
        else:
            out.pop("thinkingBudget", None)
        if isinstance(out.get("extra_body"), dict):
            eb = dict(out["extra_body"])
            eb.pop("thinking_budget", None)
            out["extra_body"] = eb
        return out
    if tb > 0:
        out["thinkingBudget"] = tb
    return out


def _summarize_effective_sampling(
    sampling: Optional[Dict[str, Any]],
    effective_temperature: float,
) -> Dict[str, Any]:
    """提炼供预览与本机订阅透传的安全采样摘要（剥离内部标记与大体积正则列表）。"""
    samp = sampling if isinstance(sampling, dict) else {}
    out: Dict[str, Any] = {
        "temperature": round(float(effective_temperature), 4),
        "top_p": samp.get("top_p"),
        "top_k": samp.get("top_k"),
        "min_p": samp.get("min_p"),
        "frequency_penalty": samp.get("frequency_penalty"),
        "presence_penalty": samp.get("presence_penalty"),
        "max_tokens": samp.get("max_tokens"),
        "thinking_mode": samp.get("thinking_mode", "follow"),
        "reasoning_effort": samp.get("reasoning_effort", ""),
        "stream": samp.get("stream", True),
        "anti_truncation": bool(samp.get("anti_truncation", False)),
        "has_prefill": bool(str(samp.get("assistant_prefill") or "").strip()),
        "regex_count": len(samp.get("regex_scripts") or ()),
        "ny_bagu_count": len(samp.get("ny_bagu_configs") or ()),
    }
    if samp.get("thinkingBudget") is not None:
        out["thinkingBudget"] = samp["thinkingBudget"]
    if isinstance(samp.get("extra_body"), dict) and samp["extra_body"]:
        out["extra_body"] = dict(samp["extra_body"])
    return {k: v for k, v in out.items() if v is not None}


def _append_prefill_to_local_messages(
    messages: List[Dict[str, str]],
    sampling: Optional[Dict[str, Any]],
) -> List[Dict[str, str]]:
    out = list(messages)
    prefill = str((sampling or {}).get("assistant_prefill") or "")
    if (
        prefill.strip()
        and not is_suspicious_system_prefill(prefill)
        and (not out or out[-1].get("role") != "assistant")
    ):
        out.append({"role": "assistant", "content": prefill})
    return out


@dataclass
class _TurnPrompt:
    messages: List[Dict[str, str]]
    lore_hits: List[Dict[str, Any]]
    memory_hits: List[Dict[str, Any]]
    player_name: str
    affinity: int
    sampling: Dict[str, Any]
    needs_summary: bool
    preset_id: str = ""
    preset_name: str = ""
    applied_plugins: List[Dict[str, Any]] = None  # type: ignore[assignment]


_EMPTY_ABORTED_PLACEHOLDERS = {"", "（已中断生成）"}


def _is_empty_interrupted_assistant_row(row: ChatMessageEntity) -> bool:
    """判断是否为尚未生成有效正文的空壳中断/未完成/纯报错 AI 占位消息（绝不塞入后续历史上下文污染剧情）。"""
    if getattr(row, "role", None) != "assistant":
        return False
    status = str(getattr(row, "status", "") or "").strip().lower()
    if status not in ("aborted", "generating", "error"):
        return False
    item = _serialize_message(row)
    branches = item.get("branches") or [""]
    active_idx = int(item.get("activeBranchIndex") or 0)
    active_text = str(branches[active_idx] if 0 <= active_idx < len(branches) else "").strip()
    if active_text in _EMPTY_ABORTED_PLACEHOLDERS:
        return True
    if status == "error" and (
        active_text.startswith("*生成异常")
        or active_text.startswith("生成异常：")
        or active_text == "*生成异常*"
    ):
        return True
    return False


def _settle_stale_generating_placeholders(db: Session, chat_id: str) -> None:
    """新一轮发言/重生成前，将会话内残留的 generating 状态消息收敛为 aborted，防止陈旧后台任务事后抢写。"""
    stale_rows = db.scalars(
        select(ChatMessageEntity).where(
            ChatMessageEntity.chat_id == chat_id,
            ChatMessageEntity.status == "generating",
        )
    ).all()
    for row in stale_rows:
        row.status = "aborted"
        try:
            branches = json.loads(row.branches_json or '[""]')
            if not isinstance(branches, list) or not branches:
                branches = [""]
        except Exception:
            branches = [""]
        idx = max(0, min(len(branches) - 1, int(row.active_branch_index or 0)))
        if not str(branches[idx] or "").strip():
            branches[idx] = "（已中断生成）"
            row.branches_json = json.dumps(branches, ensure_ascii=False)


def _merge_session_agent_skill_overrides(
    session: ChatSession,
    lore_entries: List[Dict[str, Any]],
) -> List[Dict[str, Any]]:
    """将会话级 Skill 元数据覆盖合入候选世界书列表（确保只读公共世界书也能无损启用 AI 语义触发）。"""
    try:
        raw_aw = json.loads(getattr(session, "agent_worldbook_json", "{}") or "{}")
        overrides = raw_aw.get("skillOverrides") if isinstance(raw_aw, dict) else None
    except Exception:
        overrides = None
    if not isinstance(overrides, dict) or not overrides:
        return lore_entries
    merged: List[Dict[str, Any]] = []
    for e in lore_entries:
        ck = build_entry_composite_key(e)
        ov = overrides.get(ck)
        if isinstance(ov, dict):
            merged.append({**e, **ov})
        else:
            merged.append(e)
    return merged


def _trim_history_after_plugin_injection(
    messages: List[Dict[str, str]],
    input_limit: int,
) -> List[Dict[str, str]]:
    """导演插件等注入大段绘卷后若超模型输入窗口，优先裁剪最早的可丢弃对话历史（绝不删静态前缀与插件指令）。"""
    if input_limit <= 0 or estimate_messages_tokens(messages) <= input_limit:
        return messages
    trimmed = list(messages)
    while len(trimmed) > 3 and estimate_messages_tokens(trimmed) > input_limit:
        # 仅裁剪索引 1 .. len-3 之间的普通 user/assistant 历史，保护首条 system 前缀与尾部最新对话/插件指令
        drop_idx = next(
            (i for i in range(1, len(trimmed) - 2) if trimmed[i].get("role") in ("user", "assistant")),
            None,
        )
        if drop_idx is None:
            break
        trimmed.pop(drop_idx)
    return trimmed


async def _prepare_turn_intelligence_async(
    db: Session,
    user: User,
    chat_id: str,
    *,
    pending_user_text: str = "",
    drop_last_assistant: bool = False,
) -> tuple[Optional[Dict[str, Any]], Optional[Dict[str, Any]]]:
    """异步前置执行需要网络 I/O 的记忆召回（vector/llm_logic/crossfire）与 P2 AI 语义世界书决策。
    对于默认的 hybrid/classic + off 会话，毫秒级直接返回 (None, None) 零开销。
    """
    session = db.get(ChatSession, chat_id)
    if session is None or session.user_id != user.id:
        return None, None
    character = db.get(Character, session.character_id)
    if character is None:
        return None, None

    aux = normalize_memory_aux_config(getattr(user, "memory_aux_config_json", "{}"))
    mdb = normalize_memory_db_config(
        getattr(session, "memory_db_json", "{}"),
        default_recall_mode=aux.get("defaultRecallMode", "hybrid"),
    )
    aw_cfg = normalize_agent_worldbook_config(getattr(session, "agent_worldbook_json", "{}"))
    need_async_vault = mdb["recallMode"] in ("vector", "llm_logic", "crossfire")
    need_async_agent = aw_cfg["mode"] in ("observe", "takeover")
    if not need_async_vault and not need_async_agent:
        return None, None

    rows = list(
        db.scalars(
            select(ChatMessageEntity)
            .where(ChatMessageEntity.chat_id == chat_id)
            .order_by(ChatMessageEntity.seq.asc())
        ).all()
    )
    if drop_last_assistant and rows and rows[-1].role == "assistant":
        rows = rows[:-1]

    visible_history: List[Dict[str, str]] = []
    for r in rows:
        if _is_empty_interrupted_assistant_row(r):
            continue
        ser = _serialize_message(r)
        if ser.get("isHidden"):
            continue
        visible_history.append({"role": r.role, "content": ser["branches"][ser["activeBranchIndex"]]})
    if pending_user_text.strip():
        visible_history.append({"role": "user", "content": pending_user_text.strip()})

    vault_res: Optional[Dict[str, Any]] = None
    agent_res: Optional[Dict[str, Any]] = None

    if need_async_vault:
        vault_res = await resolve_vault_memory_for_turn_async(
            db, user, session, history_messages=visible_history, allow_remote_calls=True
        )
    if need_async_agent:
        lore = _merge_session_agent_skill_overrides(
            session,
            _collect_candidate_lore_entries(db=db, session=session, character=character),
        )
        agent_res = await decide_agent_worldbook_for_turn(
            db,
            user,
            session,
            all_entries=lore,
            history_messages=visible_history,
            allow_remote_calls=True,
        )
        if agent_res and agent_res.get("decision"):
            try:
                raw_aw = json.loads(getattr(session, "agent_worldbook_json", "{}") or "{}")
                if not isinstance(raw_aw, dict):
                    raw_aw = {}
            except Exception:
                raw_aw = {}
            raw_aw["lastDecision"] = agent_res["decision"]
            session.agent_worldbook_json = json.dumps(raw_aw, ensure_ascii=False)
            db.commit()
    return vault_res, agent_res


def _build_turn_prompt(
    db,
    user,
    session,
    character,
    rows,
    budget,
    *,
    group=None,
    director_whisper: str = "",
    banned_phrases: Optional[List[str]] = None,
    is_regenerate: bool = False,
    regen_branch_index: int = 0,
    dynamic_plugin_injections_override: Optional[Dict[str, List[Dict[str, Any]]]] = None,
    precomputed_vault: Optional[Dict[str, Any]] = None,
    precomputed_agent: Optional[Dict[str, Any]] = None,
) -> _TurnPrompt:
    history = []
    last_row_idx = len(rows) - 1
    for idx, row in enumerate(rows):
        if _is_empty_interrupted_assistant_row(row):
            continue
        item = _serialize_message(row)
        # 已通过上下文压缩 / 导演插件隐藏的旧楼层不进入正文历史（保护最新一条发言永不被跳过）
        if item.get("isHidden") and idx < last_row_idx:
            continue
        text = item["branches"][item["activeBranchIndex"]]
        if group and row.role == "assistant" and item["speakerName"]:
            text = f"【{item['speakerName']}】\n{text}"
        history.append({"role": row.role, "content": text})

    lore = _merge_session_agent_skill_overrides(
        session,
        _collect_candidate_lore_entries(db=db, session=session, character=character),
    )
    affinity = _latest_affinity(rows, character.initial_affinity)
    current_location = _latest_location(rows, character.initial_location)
    preset_id, preset_name, preset = _resolve_session_preset(db, user, session)
    player, description, depth = _player_identity(db, user, session)
    config = normalize_compiler_config(session.context_compiler_config_json)
    # 先基于真实历史计算归档边界 count，再在传给模型的活跃历史副本中按需补重生成占位 user，绝不污染归档计数！
    opts, count, summary = _archive(db, session, history, False, config=config)

    # 原生结构化记忆库（五种召回模式 + 紧凑正文窗口 + 插件预算预留）
    aux_cfg = normalize_memory_aux_config(getattr(user, "memory_aux_config_json", "{}"))
    mdb_cfg = normalize_memory_db_config(
        getattr(session, "memory_db_json", "{}"),
        default_recall_mode=aux_cfg.get("defaultRecallMode", "hybrid"),
    )
    vault_res = precomputed_vault
    if vault_res is None:
        wl_id = get_active_worldline_id(session)
        v_entries = [serialize_memory_entry(r) for r in load_session_memory_entries(db, session.id, wl_id)]
        has_tables = any((t.get("enabled") is not False) and (t.get("rows") or []) for t in (mdb_cfg.get("customTables") or []))
        has_acu = isinstance(mdb_cfg.get("acuSheets"), dict) and any(
            k.startswith("sheet_") and isinstance(v, dict) and len(v.get("content") or []) >= 2
            for k, v in mdb_cfg["acuSheets"].items()
        )
        has_plot_prompt = bool(mdb_cfg.get("plotAdvanceEnabled", True) and str(mdb_cfg.get("plotAdvancePrompt") or "").strip())
        if mdb_cfg.get("masterEnabled", True) and (v_entries or mdb_cfg.get("macroSummary", "").strip() or has_tables or has_acu or has_plot_prompt):
            recent_q = "\n".join(m["content"][:600] for m in history[-5:] if m.get("content"))
            vault_res = _recall_sync_for_turn(config=mdb_cfg, entries=v_entries, query_text=recent_q)
        else:
            vault_res = {"staticText": "", "dynamicText": "", "hits": [], "effectiveMode": mdb_cfg["recallMode"]}

    compact_keep = (
        int(mdb_cfg["compactKeepRecentMessages"])
        if mdb_cfg.get("compactContextEnabled")
        else (min(4, int(mdb_cfg.get("compactKeepRecentMessages", 4))) if mdb_cfg.get("zeroTkMode") else None)
    )
    reserve_plugin_tok = int(mdb_cfg.get("reservePluginTokens") or 0)
    agent_sel_keys = precomputed_agent.get("selectedKeys") if isinstance(precomputed_agent, dict) else None
    agent_mng_keys = precomputed_agent.get("managedKeys") if isinstance(precomputed_agent, dict) else None

    lore_hits = []
    memory_hits = []
    img_cfg = normalize_image_gen_config(getattr(user, "image_gen_config_json", "{}"))
    inline_img_proto = ""
    if img_cfg.get("promptWriterMode") == "inline_tag":
        appearance = resolve_character_appearance(user, character)
        inline_img_proto = (
            INLINE_IMG_PROMPT_PROTOCOL
            if img_cfg.get("allowNsfwPrompt", True)
            else INLINE_IMG_PROMPT_PROTOCOL_SFW
        )
        if appearance:
            inline_img_proto = f"{inline_img_proto}\n角色固定外貌锚点（务必保持一致）：{appearance}"
    # 若角色卡携带 MVU [InitVar] 且会话尚未初始化 mvu_state_json，自动就地初始化用于本轮动态上下文
    effective_mvu_json = getattr(session, "mvu_state_json", "{}") or "{}"
    if effective_mvu_json.strip() in ("", "{}"):
        try:
            emb_list = json.loads(getattr(character, "embedded_lorebook_json", "[]") or "[]")
            if not isinstance(emb_list, list):
                emb_list = []
        except Exception:
            emb_list = []
        init_mvu = extract_mvu_init_var(character.raw_card_json or "", embedded_entries=emb_list)
        if init_mvu:
            norm_mvu = normalize_mvu_state({}, init_data=init_mvu)
            effective_mvu_json = json.dumps(norm_mvu, ensure_ascii=False)
            session.mvu_state_json = effective_mvu_json
    arc_static, arc_dynamic = format_arcadia_for_prompt(getattr(session, "arcadia_state_json", "{}"))
    prompt_active_history = list(history[count:])
    if is_regenerate and (not prompt_active_history or prompt_active_history[-1].get("role") != "user"):
        # 防止重生成开场白（history 为空）或删消息后末尾非 user 时，发给模型的末尾全为 system 预设块而诱导模型复读预设
        prompt_active_history.append(
            {
                "role": "user",
                "content": f"（请以「{character.name}」的身份，自然演绎或重新书写本轮剧情正文。）",
            }
        )
    messages = _bounded_messages(
        budget, preset,
        **_macro_times(rows),
        char_name=character.name,
        char_title=character.title,
        system_persona=character.system_persona,
        persona_depth=depth,
        user_name=player,
        user_persona=description,
        enable_status_bar=character.enable_status_bar,
        enable_affinity=bool(getattr(session, "enable_affinity", True)),
        initial_location=current_location,
        current_affinity=affinity,
        candidate_lore_entries=lore,
        history=prompt_active_history,
        archived_history=history[:count],
        keep_status=opts.keepStatus,
        regex_rules=opts.regexRules,
        memory_note=session.memory_note,
        archived_summary=summary,
        raw_card_json=character.raw_card_json,
        max_context_chars=budget["maxContextChars"],
        lore_hits_out=lore_hits,
        memory_hits_out=memory_hits,
        compiler_config=config,
        story_state=session.story_state_json,
        director_prompt=build_group_director_prompt(user_name=player, **group) if group else "",
        director_whisper=director_whisper,
        banned_phrases=banned_phrases,
        inline_image_prompt_protocol=inline_img_proto,
        mvu_state_json=effective_mvu_json,
        vault_static_memory=str(vault_res.get("staticText") or ""),
        vault_dynamic_memory=str(vault_res.get("dynamicText") or ""),
        arcadia_static_memory=arc_static,
        arcadia_dynamic_memory=arc_dynamic,
        compact_keep_messages=compact_keep,
        reserve_plugin_tokens=reserve_plugin_tok,
        agent_selected_keys=agent_sel_keys,
        agent_managed_keys=agent_mng_keys,
    )
    for vh in (vault_res.get("hits") or [])[:12]:
        memory_hits.append({
            "source": f"vault_{vault_res.get('effectiveMode') or 'hybrid'}",
            "role": "system",
            "excerpt": f"#{vh.get('entryIndex', '')} {vh.get('title', '')}（{vh.get('reason', '')}）"[:160],
            "score": vh.get("score"),
        })
    if summary and not any(h.get("source") == "rolling_summary" for h in memory_hits):
        memory_hits.append({
            "source": "rolling_summary",
            "role": "system",
            "excerpt": summary.strip()[:160],
            "score": None,
        })
    messages, merged_sampling, plugin_audit = apply_user_plugins_to_turn(
        db=db,
        user_id=user.id,
        messages=messages,
        sampling=preset.get("sampling"),
        char_name=character.name,
        user_name=player,
        chat_id=session.id,
        is_regenerate=is_regenerate,
        regen_branch_index=regen_branch_index,
        dynamic_plugin_injections_override=dynamic_plugin_injections_override,
    )
    # 导演插件等大体积注入后若触碰输入上限，自动安全收缩最早非保护正文历史，绝不因开启导演插件直接爆窗
    if plugin_audit:
        eff_in_limit = _prompt_input_limit(budget, {"sampling": merged_sampling})
        messages = _trim_history_after_plugin_injection(messages, eff_in_limit)
    # 用户独立正则工坊：仅对提示词层规则执行（自动跳过展示层 markdownOnly 与 messages[0] 静态前缀，100% 保护 KV-Cache）
    user_prompt_rx = collect_user_regex_scripts(
        user, character_id=character.id, layer="prompt"
    )
    if user_prompt_rx:
        messages = apply_user_prompt_regexes_to_messages(
            messages,
            user_prompt_rx,
            char_name=character.name,
            user_name=player,
        )
    merged_sampling = _apply_session_thinking_override(merged_sampling, session)
    return _TurnPrompt(
        messages=messages, lore_hits=lore_hits, memory_hits=memory_hits, player_name=player, affinity=affinity,
        sampling=merged_sampling,
        needs_summary=opts.autoSummarize and count > session.merged_count
        and "memory_summary" not in config["excludedBlockIds"],
        preset_id=preset_id,
        preset_name=preset_name,
        applied_plugins=plugin_audit,
    )


def _build_opening_branches(
    character: Character,
    opening_name: str,
    opening_persona: str,
    *,
    user: Optional[User] = None,
) -> List[str]:
    """展开主开场白与角色卡多开场白（alternate_greetings）为首楼可切换分支列表。
    若角色卡/场景卡本身未配置开场白，返回空列表而不自动捏造人物迎宾语。
    同时执行角色卡自带展示层正则（兼容首楼就带立绘状态栏的高级角色卡）。
    """
    from ..engine.card_parser import is_legacy_auto_generated_opening

    opening_rx = merge_effective_card_and_user_regex_scripts(
        user,
        character_id=character.id,
        raw_card_json=character.raw_card_json or "",
        layer="display",
    )

    def _format_opening(raw_text: str) -> str:
        expanded = expand_macros(
            raw_text,
            character.name,
            opening_name,
            persona=opening_persona,
        ).strip()
        if not expanded:
            return ""
        if opening_rx:
            transformed = apply_regex_scripts(
                expanded,
                opening_rx,
                placement=2,
                for_prompt=False,
                char_name=character.name,
                user_name=opening_name,
                seed_key=f"opening_{character.id}",
            )
            return (transformed or expanded).strip()
        return expanded

    branches: List[str] = []
    raw_main = (character.opening_message or "").strip()
    if raw_main and not is_legacy_auto_generated_opening(raw_main):
        main_opening = _format_opening(raw_main)
        if main_opening:
            branches.append(main_opening)
    try:
        raw_alts = json.loads(getattr(character, "alternate_greetings_json", "") or "[]")
    except Exception:
        raw_alts = []
    if isinstance(raw_alts, list):
        for item in raw_alts[:20]:
            s = str(item or "").strip()
            if not s:
                continue
            expanded = _format_opening(s)
            if expanded and expanded not in branches:
                branches.append(expanded)
    return branches


def _set_message_worldbook_hits(msg: ChatMessageEntity, hits: List[Dict[str, Any]]) -> None:
    try:
        cur = json.loads(getattr(msg, "meta_json", "") or "{}")
        if not isinstance(cur, dict):
            cur = {}
    except Exception:
        cur = {}
    cur["worldbookHits"] = hits[:40]
    msg.meta_json = json.dumps(cur, ensure_ascii=False)


def _set_message_memory_hits(msg: ChatMessageEntity, hits: List[Dict[str, Any]]) -> None:
    try:
        cur = json.loads(getattr(msg, "meta_json", "") or "{}")
        if not isinstance(cur, dict):
            cur = {}
    except Exception:
        cur = {}
    cur["memoryHits"] = hits[:20]
    msg.meta_json = json.dumps(cur, ensure_ascii=False)


def _capture_turn_baseline_meta(
    msg: ChatMessageEntity,
    *,
    pre_story_state_json: str,
    pre_mvu_state_json: str,
    pre_dynamic_plugin_injections: Dict[str, List[Dict[str, Any]]],
) -> None:
    """在首轮生成前将本轮开始前的会话状态与插件运行时动态注入冻结至 ai_msg.meta_json，
    确保后续对该楼层连续重新生成时可精准回滚，绝不沿用前一次或前几次被放弃分支的思考与状态污染。
    """
    try:
        cur = json.loads(getattr(msg, "meta_json", "") or "{}")
        if not isinstance(cur, dict):
            cur = {}
    except Exception:
        cur = {}
    cur["preTurnStoryStateJson"] = str(pre_story_state_json or "{}")
    cur["preTurnMvuStateJson"] = str(pre_mvu_state_json or "{}")
    cur["preTurnDynamicPluginInjections"] = pre_dynamic_plugin_injections
    msg.meta_json = json.dumps(cur, ensure_ascii=False)


def _restore_turn_baseline_for_regenerate(
    db: Session,
    current_user: User,
    session: ChatSession,
    target_msg: ChatMessageEntity,
) -> Dict[str, List[Dict[str, Any]]]:
    """重新生成指定回复前，将会话状态（story_state / mvu_state）与插件运行时动态注入恢复至本轮生成前的基线快照。"""
    try:
        meta_obj = json.loads(getattr(target_msg, "meta_json", "") or "{}")
        if not isinstance(meta_obj, dict):
            meta_obj = {}
    except Exception:
        meta_obj = {}
    dirty = False

    if isinstance(meta_obj.get("preTurnStoryStateJson"), str):
        session.story_state_json = meta_obj["preTurnStoryStateJson"]
    else:
        meta_obj["preTurnStoryStateJson"] = str(getattr(session, "story_state_json", "{}") or "{}")
        dirty = True

    if isinstance(meta_obj.get("preTurnMvuStateJson"), str):
        session.mvu_state_json = meta_obj["preTurnMvuStateJson"]
    else:
        meta_obj["preTurnMvuStateJson"] = str(getattr(session, "mvu_state_json", "{}") or "{}")
        dirty = True

    raw_dyn = meta_obj.get("preTurnDynamicPluginInjections")
    if isinstance(raw_dyn, dict):
        dyn_snapshot = raw_dyn
    else:
        dyn_snapshot = capture_dynamic_plugin_injections_snapshot(db, current_user.id)
        meta_obj["preTurnDynamicPluginInjections"] = dyn_snapshot
        dirty = True

    if dirty:
        target_msg.meta_json = json.dumps(meta_obj, ensure_ascii=False)
    return dyn_snapshot


def _sync_session_state_for_branch_switch(
    db: Session,
    session: ChatSession,
    msg: ChatMessageEntity,
    active_idx: int,
) -> None:
    """当用户切换最新一楼 AI 消息的分支时，同步恢复对应分支的 story_state / mvu_state 快照，保持上下文与选中分支完全一致。"""
    if msg.role != "assistant":
        return
    has_newer = db.scalar(
        select(ChatMessageEntity.id)
        .where(
            ChatMessageEntity.chat_id == session.id,
            ChatMessageEntity.seq > msg.seq,
        )
        .limit(1)
    )
    if has_newer is not None:
        return
    try:
        meta_obj = json.loads(getattr(msg, "meta_json", "") or "{}")
        if not isinstance(meta_obj, dict):
            return
    except Exception:
        return
    branch_snaps = meta_obj.get("branchStateSnapshots")
    snap = branch_snaps.get(str(active_idx)) if isinstance(branch_snaps, dict) else None
    if isinstance(snap, dict):
        if isinstance(snap.get("storyStateJson"), str):
            session.story_state_json = snap["storyStateJson"]
        if isinstance(snap.get("mvuStateJson"), str):
            session.mvu_state_json = snap["mvuStateJson"]
        return
    if isinstance(meta_obj.get("preTurnStoryStateJson"), str):
        session.story_state_json = meta_obj["preTurnStoryStateJson"]
    if isinstance(meta_obj.get("preTurnMvuStateJson"), str):
        session.mvu_state_json = meta_obj["preTurnMvuStateJson"]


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


def _latest_location(messages: List[ChatMessageEntity], default_val: str) -> str:
    """提取最近一轮角色状态栏里的真实地点，避免多轮剧情推进后仍把陈旧的初始地点硬塞进动态提示词。"""
    for m in reversed(messages):
        if m.status_data_json:
            try:
                sd = json.loads(m.status_data_json)
                if isinstance(sd, dict):
                    loc = str(sd.get("location") or "").strip()
                    if loc:
                        return loc[:120]
            except Exception:
                continue
    return default_val


class QuickReplyInput(BaseModel):
    content: str = Field(min_length=1, max_length=4000)


@router.get("/quick-replies")
def list_quick_replies(current_user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    rows = db.scalars(select(QuickReply).where(QuickReply.user_id == current_user.id)
                      .order_by(QuickReply.content, QuickReply.id)).all()
    return {"items": [{"id": row.id, "content": row.content} for row in rows]}


@router.post("/quick-replies")
def add_quick_reply(req: QuickReplyInput, current_user: User = Depends(get_current_user),
                    db: Session = Depends(get_db)):
    if not req.content.strip():
        raise HTTPException(status_code=422, detail="快捷回复不能为空")
    row = QuickReply(user_id=current_user.id, content=req.content.strip())
    db.add(row)
    db.commit()
    return {"id": row.id}


@router.delete("/quick-replies/{reply_id}")
def remove_quick_reply(reply_id: str, current_user: User = Depends(get_current_user),
                       db: Session = Depends(get_db)):
    row = db.get(QuickReply, reply_id)
    if not row or row.user_id != current_user.id:
        raise HTTPException(status_code=404, detail="快捷回复不存在")
    db.delete(row)
    db.commit()
    return {"ok": True}


class PersonaInput(BaseModel):
    name: str = Field(min_length=1, max_length=80)
    description: str = Field(max_length=4000)
    avatarUrl: str = Field(default="", max_length=512)
    sortOrder: int = Field(default=100, ge=0, le=1000)
    injectionDepth: int = Field(default=-1, ge=-1, le=50)
    globalDefault: bool = False


class PersonaSelection(BaseModel):
    personaId: Optional[str] = None


def _persona_session(db, user, chat_id):
    session = db.get(ChatSession, chat_id)
    if not session or session.user_id != user.id:
        raise HTTPException(status_code=404, detail="会话不存在")
    return session


def _player_identity(db, user, session):
    selected_id = session.active_persona_id or user.default_persona_id
    persona = db.get(PlayerPersona, selected_id) if selected_id else None
    if persona and persona.user_id == user.id:
        return persona.name, persona.description, persona.injection_depth
    return user.nickname, user.user_persona, -1


@router.get("/chats/{chat_id}/personas")
def list_personas(chat_id: str, current_user: User = Depends(get_current_user),
                  db: Session = Depends(get_db)):
    session = _persona_session(db, current_user, chat_id)
    personas = db.scalars(select(PlayerPersona).where(PlayerPersona.user_id == current_user.id)
                          .order_by(PlayerPersona.sort_order, PlayerPersona.name, PlayerPersona.id)).all()
    return {"activeId": session.active_persona_id, "defaultName": next((p.name for p in personas if p.id == current_user.default_persona_id), current_user.nickname),
            "personas": [{"id": p.id, "name": p.name, "description": p.description, "avatarUrl": p.avatar_url, "sortOrder": p.sort_order,
                          "injectionDepth": p.injection_depth} for p in personas]}


@router.post("/chats/{chat_id}/personas")
def create_and_select_persona(chat_id: str, req: PersonaInput,
                              current_user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    session = _persona_session(db, current_user, chat_id)
    if not req.name.strip():
        raise HTTPException(status_code=422, detail="请输入人设名称")
    persona = PlayerPersona(user_id=current_user.id, name=req.name.strip(), description=req.description.strip(),
                           avatar_url=req.avatarUrl, sort_order=req.sortOrder, injection_depth=req.injectionDepth)
    db.add(persona)
    db.flush()
    if req.globalDefault:
        current_user.default_persona_id = persona.id
    session.active_persona_id = persona.id
    db.commit()
    return {"activeId": persona.id}


@router.put("/chats/{chat_id}/persona")
def switch_persona(chat_id: str, req: PersonaSelection,
                   current_user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    session = _persona_session(db, current_user, chat_id)
    if req.personaId is not None:
        persona = db.get(PlayerPersona, req.personaId)
        if not persona or persona.user_id != current_user.id:
            raise HTTPException(status_code=404, detail="人设不存在")
    session.active_persona_id = req.personaId
    db.commit()
    return {"activeId": session.active_persona_id}


class MemoryOptions(BaseModel):
    activeWindow: int = Field(default=40, ge=4, le=200)
    chunkSize: int = Field(default=20, ge=2, le=100)
    keepStatus: int = Field(default=4, ge=0, le=40)
    autoSummarize: bool = False
    regexRules: List[str] = Field(default_factory=list, max_length=16)


def _options(session):
    return MemoryOptions.model_validate_json(session.memory_options_json or "{}")


@router.put("/chats/{chat_id}/memory/options")
def set_memory_options(chat_id: str, req: MemoryOptions, current_user: User = Depends(get_current_user),
                       db: Session = Depends(get_db)):
    session = _persona_session(db, current_user, chat_id)
    session.memory_options_json = req.model_dump_json()
    session.merged_summary, session.merged_count, session.merged_digest = "", 0, ""
    session.memory_version += 1
    db.commit()
    return req.model_dump()


class MemoryNoteRequest(BaseModel):
    note: str = Field(max_length=4000)
    expectedVersion: int = Field(ge=0)


@router.post("/chats/{chat_id}/memory/draft")
async def draft_memory(chat_id: str, current_user: User = Depends(get_current_user),
                       db: Session = Depends(get_db)):
    session = _persona_session(db, current_user, chat_id)
    model = _resolve_active_official_model(db, current_user)
    if not chatgpt_plan.for_user(current_user) and not gemini_plan.for_user(current_user) and not (model.api_key if model else resolve_llm_credentials(current_user)[1]).strip():
        raise HTTPException(status_code=409, detail="当前模型尚未配置密钥")
    if model:
        recover_expired(db, current_user.id)
    if model and (model.input_price_per_m > 0 or model.output_price_per_m > 0) and current_user.wallet_balance <= 0:
        raise HTTPException(status_code=402, detail="钱包余额不足")
    rows = db.scalars(select(ChatMessageEntity).where(ChatMessageEntity.chat_id == chat_id,
                      ChatMessageEntity.status == "done").order_by(ChatMessageEntity.seq.desc()).limit(40)).all()
    if not rows:
        raise HTTPException(status_code=409, detail="暂无已完成的对话")
    # 先记录版本。生成完成时只返回草稿，由用户审阅后通过原有版本检查保存。
    version = session.memory_version
    note = session.memory_note
    snippets = []
    remaining = min(12000, max(1000, _resolve_context_budget(db, current_user, session)["maxContextChars"] - len(note) - 2000))
    for row in rows:
        item = _serialize_message(row)
        content = item["branches"][item["activeBranchIndex"]].strip()
        if not content:
            continue
        line = f"{row.role}: {content}"
        snippets.append(line[:remaining])
        remaining -= len(snippets[-1]) + 1
        if remaining <= 0:
            break
    messages = [{"role": "system", "content": "根据已有记忆和对话拟写中文剧情摘要，保留地点、关系、物品和未完成的约定。仅输出摘要，不续写剧情，不添加事实。"},
                {"role": "user", "content": "已有记忆：\n" + note + "\n最近对话：\n" + "\n".join(reversed(snippets))}]
    draft, billing = await _generate_summary(db, current_user, model, messages)
    return {"note": draft[:4000], "version": version, "billing": billing}


async def _generate_summary(db, current_user, model, messages, *, save_draft=None):
    usage = {}
    request_id = uuid.uuid4().hex
    held = False
    user_id = current_user.id
    user_snapshot = SimpleNamespace(
        id=user_id,
        custom_llm_base_url=getattr(current_user, "custom_llm_base_url", "") or "",
        custom_llm_api_key=getattr(current_user, "custom_llm_api_key", "") or "",
        custom_llm_model=getattr(current_user, "custom_llm_model", "") or "",
    )
    model_snapshot = OfficialModelSnapshot.from_model(model) if model is not None else None
    if model_snapshot is not None:
        try:
            held = reserve(db, user_id, request_id, model_snapshot, messages, 512)
        except ValueError as exc:
            raise HTTPException(status_code=402, detail=str(exc)) from exc
    # 上游网络流式等待期间立即归还数据库连接，避免高并发摘要生成拖垮连接池
    db.close()
    try:
        try:
            async with asyncio.timeout(120):
                raw = "".join([part async for part in stream_llm_completion(messages, temperature=0.2,
                              sampling={"max_tokens": 512}, user=user_snapshot, official_model=model_snapshot, usage_out=usage)])
        except Exception:
            raise HTTPException(status_code=502, detail="模型生成摘要失败，原记忆已保留")
        draft, _ = extract_clean_reply_and_status(raw)
        draft = re.sub(
            r"<(think|thinking|thought|reasoning)\b[^>]*>[\s\S]*?</\1\s*>",
            "",
            draft,
            flags=re.IGNORECASE,
        )
        draft = re.sub(
            r"<(?:think|thinking|thought|reasoning)\b[^>]*>[\s\S]*$",
            "",
            draft,
            flags=re.IGNORECASE,
        ).strip()
        if not draft:
            raise HTTPException(status_code=502, detail="模型未返回可用摘要")
        if save_draft is not None:
            save_draft(draft.strip())
        billing = None
        if model_snapshot is not None:
            fresh_user = db.get(User, user_id)
            if fresh_user is None:
                raise HTTPException(status_code=404, detail="用户已不存在")
            try:
                billing = generation_hub.charge_official_usage(
                    request_id=request_id, held=held, db=db, user=fresh_user,
                    official_model=model_snapshot, prompt_messages=messages,
                    raw_completion=raw, usage_out=usage, commit=False,
                )
            except ValueError as exc:
                raise HTTPException(status_code=402, detail=str(exc)) from exc
        db.commit()
        held = False
    finally:
        if held:
            db.rollback()
            release_hold(db, user_id, request_id)
            db.commit()
    return draft.strip(), billing



_summary_jobs = {}


async def _merge_archived(chat_id, user_id):
    import logging
    try:
        with SessionLocal() as db:
            session = db.get(ChatSession, chat_id)
            if not session or session.user_id != user_id or not _options(session).autoSummarize:
                return
            config = normalize_compiler_config(session.context_compiler_config_json)
            if "memory_summary" in config["excludedBlockIds"]:
                return
            user = db.get(User, user_id)
            model = _resolve_active_official_model(db, user)
            if not chatgpt_plan.for_user(user) and not gemini_plan.for_user(user) and not (model.api_key if model else resolve_llm_credentials(user)[1]).strip():
                return
            rows = db.scalars(select(ChatMessageEntity).where(ChatMessageEntity.chat_id == chat_id)
                              .order_by(ChatMessageEntity.seq.asc())).all()
            items = [_serialize_message(row) for row in rows]
            source = [{"role": x["role"], "content": x["branches"][x["activeBranchIndex"]]} for x in items]
            source = _hide_excluded_history(source, config)
            opts = _options(session)
            old_count, version = session.merged_count, session.memory_version
            start = old_count if old_count and session.merged_digest == _digest(source[:old_count]) else 0
            end = start + opts.chunkSize
            if end > len(source) - opts.activeWindow:
                return
            digest = _digest(source[:end])
            prior = session.merged_summary if start else ""
            content = "\n".join(m["role"] + ": " + m["content"] for m in source[start:end] if m["content"])
            prompts = [{
                "role": "system",
                "content": (
                    "合并已有摘要和新增剧情，保留正文真实出场人物、道具、关系、约定及伏笔。限400个中文字，不续写。"
                    "注意：严禁把剧本/角色卡标题当作人物名；忽略玩家跳出角色与作者/导演的纯场外讨论或假设副本脑暴；"
                    "若玩家向作者明确规定了后续长期写作要求，请单列「写作约定：…」保留，不混入已发生剧情。"
                ),
            },
                       {"role": "user", "content": "已有摘要：\n" + prior + "\n新增剧情：\n" + content}]
            if estimate_messages_tokens(prompts) + 512 > _resolve_context_budget(db, user, session)["contextLimitTokens"]:
                return

            def save_draft(draft):
                updated = db.execute(
                    update(ChatSession).where(
                        ChatSession.id == chat_id,
                        ChatSession.memory_version == version,
                        ChatSession.merged_count == old_count,
                    ).values(merged_count=end, merged_digest=digest, merged_summary=draft[:400])
                )
                if not updated.rowcount:
                    raise ValueError("会话或世界线已更新，取消本次自动摘要结算")

            await _generate_summary(db, user, model, prompts, save_draft=save_draft)
    except Exception as exc:
        logging.getLogger(__name__).warning("自动剧情摘要未更新：%s", type(exc).__name__)


def _schedule_summary(chat_id, user_id):
    if chat_id not in _summary_jobs:
        job = asyncio.create_task(_merge_archived(chat_id, user_id))
        _summary_jobs[chat_id] = job
        job.add_done_callback(lambda _: _summary_jobs.pop(chat_id, None))


@router.put("/chats/{chat_id}/memory")
def save_memory_note(chat_id: str, req: MemoryNoteRequest,
                     current_user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    result = db.execute(update(ChatSession).where(
        ChatSession.id == chat_id, ChatSession.user_id == current_user.id,
        ChatSession.memory_version == req.expectedVersion,
    ).values(memory_note=req.note.strip(), memory_version=ChatSession.memory_version + 1))
    if result.rowcount != 1:
        db.rollback()
        session = db.get(ChatSession, chat_id)
        if not session or session.user_id != current_user.id:
            raise HTTPException(status_code=404, detail="会话不存在")
        raise HTTPException(status_code=409, detail="剧情记忆已更新，请重新打开并核对内容")
    db.commit()
    return {"note": req.note.strip(), "version": req.expectedVersion + 1}


def _get_or_create_session(db: Session, current_user: User, character: Character) -> ChatSession:
    session = db.scalar(
        select(ChatSession).where(
            ChatSession.user_id == current_user.id,
            ChatSession.character_id == character.id,
        )
    )
    if not session:
        initial_bindings: List[Dict[str, Any]] = []
        comp_wb_id = (getattr(character, "companion_worldbook_id", "") or "").strip()
        if comp_wb_id and db.get(WorldbookPackage, comp_wb_id) is not None:
            meta = extract_character_book_meta(character)
            initial_bindings.append(build_companion_binding_entry(comp_wb_id, meta, enabled=True))
        init_temp = 0.85
        user_default_pid = (getattr(current_user, "default_preset_id", "") or "").strip()
        if user_default_pid:
            dp_ent = db.get(PromptPreset, user_default_pid)
            if dp_ent and (dp_ent.is_official or dp_ent.owner_id == current_user.id):
                try:
                    dp_samp = normalize_sampling(json.loads(dp_ent.sampling_json or "{}"))
                    init_temp = float(dp_samp.get("temperature", 0.85))
                except Exception:
                    init_temp = 0.85
        session = ChatSession(
            user_id=current_user.id,
            character_id=character.id,
            temperature=init_temp,
            bound_worldbooks_json=json.dumps(initial_bindings, ensure_ascii=False),
        )
        db.add(session)
        try:
            db.flush()
            setattr(session, "_just_created", True)
        except IntegrityError:
            db.rollback()
            existing = db.scalar(select(ChatSession).where(
                ChatSession.user_id == current_user.id, ChatSession.character_id == character.id,
            ))
            if existing is None:
                raise
            return existing
    elif "【好友日常私聊同步】" in (session.memory_note or "") and session.worldlines_json in ("", "{}"):
        # 旧版伴侣同步可能创建只有记忆、没有开场白的会话。
        first_message = select(ChatMessageEntity.id).where(ChatMessageEntity.chat_id == session.id).limit(1)
        if db.scalar(first_message):
            return session
        db.execute(update(ChatSession).where(ChatSession.id == session.id)
                   .values(memory_version=ChatSession.memory_version))
        if db.scalar(first_message):
            return session
    else:
        return session

    opening_name, opening_persona, _ = _player_identity(db, current_user, session)
    opening_branches = _build_opening_branches(
        character, opening_name, opening_persona, user=current_user
    )
    if opening_branches:
        init_status = (
            json.dumps(
                {
                    "timeText": "23:10 · 初遇",
                    "location": character.initial_location,
                    "mood": "平静 · 略带好奇",
                    "affinity": character.initial_affinity,
                    "innerThought": f"“今晚迎来了「{opening_name}」这样有意思的访客。”",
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
            branches_json=json.dumps(opening_branches, ensure_ascii=False),
            active_branch_index=0,
            status="done",
            status_data_json=init_status,
        )
        db.add(opening_msg)
    return session


def _active_worldline_meta(session: ChatSession) -> tuple[str, str]:
    store = normalize_worldlines_store(getattr(session, "worldlines_json", "{}"))
    active_id = str(store.get("activeWorldlineId") or "main")
    active_name = "当前主线"
    for wl in store.get("worldlines") or []:
        if isinstance(wl, dict) and str(wl.get("id") or "") == active_id:
            name = str(wl.get("name") or "").strip()
            if name:
                active_name = name
            break
    return active_id, active_name


def _active_task_summary(chat_id: str, owner_id: str) -> Optional[Dict[str, Any]]:
    task = generation_hub.get_active_task_for_chat(chat_id, owner_id=owner_id)
    if task is None:
        return None
    return {
        "taskId": task.task_id,
        "messageId": task.message_id,
        "branchIndex": task.branch_index,
        "content": task.display_text,
    }


def _compute_sync_fingerprint(
    *,
    session: ChatSession,
    total_messages: int,
    last_msg: Optional[ChatMessageEntity],
    active_worldline_id: str,
    active_task: Optional[Dict[str, Any]],
) -> str:
    parts = [
        session.updated_at.isoformat() if session.updated_at else "",
        str(int(session.memory_version or 0)),
        str(int(total_messages or 0)),
        active_worldline_id,
        str(getattr(session, "preset_id", "") or ""),
        str(bool(getattr(session, "enable_affinity", True))),
        str(getattr(session, "thinking_mode", "follow") or "follow"),
        str(getattr(session, "reasoning_effort", "") or ""),
        str(int(getattr(session, "thinking_budget", -1))),
        str(active_task.get("taskId") or "") if active_task else "",
        str(len(str(active_task.get("content") or ""))) if active_task else "",
    ]
    if last_msg is not None:
        parts.extend(
            [
                last_msg.id,
                str(last_msg.seq),
                last_msg.status or "",
                str(last_msg.active_branch_index),
                last_msg.branches_json or "",
                getattr(last_msg, "meta_json", "") or "",
            ]
        )
    raw = "\x1f".join(parts).encode("utf-8", errors="ignore")
    return hashlib.sha256(raw).hexdigest()[:16]


@router.get("/chats/by-character/{character_id}")
def get_or_create_chat_session(
    character_id: str,
    preview: bool = False,
    limit: Optional[int] = Query(default=None, ge=1, le=500),
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    character = db.get(Character, character_id)
    if not character or (not character.is_official and character.owner_id != current_user.id):
        raise HTTPException(status_code=404, detail="角色不存在")

    session = _get_or_create_session(db, current_user, character)
    promoted_legacy = maybe_promote_legacy_embedded_worldbook(
        db=db,
        session=session,
        character=character,
        user=current_user,
    )
    if db.new or promoted_legacy or getattr(session, "_just_created", False):
        db.commit()

    opts = _options(session)
    total_messages = int(
        db.scalar(
            select(func.count(ChatMessageEntity.id)).where(
                ChatMessageEntity.chat_id == session.id
            )
        )
        or 0
    )
    # 针对长历史会话，非预览模式下仅拉取末尾窗口消息，大幅降低单次进房读盘与内存开销
    window_fetch = max(limit or 0, opts.activeWindow + 20)
    use_tail_slice = (not preview) and (limit is not None) and (total_messages > max(limit, 120))
    if use_tail_slice:
        recent_desc = db.scalars(
            select(ChatMessageEntity)
            .where(ChatMessageEntity.chat_id == session.id)
            .order_by(ChatMessageEntity.seq.desc())
            .limit(window_fetch)
        ).all()
        msgs = list(reversed(recent_desc))
    else:
        msgs = db.scalars(
            select(ChatMessageEntity)
            .where(ChatMessageEntity.chat_id == session.id)
            .order_by(ChatMessageEntity.seq.asc())
        ).all()

    # 若当前会话仍停留在开局首楼，自动同步角色卡新增的多开场白（alternate_greetings）
    if len(msgs) == 1 and msgs[0].seq == 1 and msgs[0].role == "assistant":
        try:
            cur_branches = json.loads(msgs[0].branches_json or "[]")
        except Exception:
            cur_branches = []
        opening_name, opening_persona, _ = _player_identity(db, current_user, session)
        desired_branches = _build_opening_branches(
            character, opening_name, opening_persona, user=current_user
        )
        if len(desired_branches) > len(cur_branches):
            merged = list(cur_branches) if cur_branches else [desired_branches[0]]
            for b in desired_branches:
                if b not in merged:
                    merged.append(b)
            msgs[0].branches_json = json.dumps(merged, ensure_ascii=False)
            db.commit()
            db.refresh(msgs[0])

    wb_payload = _build_session_worldbooks_payload(
        db=db,
        session=session,
        character=character,
        user_id=current_user.id,
    )
    budget = _resolve_context_budget(db, current_user, session)
    serialized_msgs: List[Dict[str, Any]] = []
    history_pairs: List[Dict[str, str]] = []
    hidden_count = 0
    for idx_m, m in enumerate(msgs):
        ser = _serialize_message(m)
        serialized_msgs.append(ser)
        if ser.get("isHidden") and idx_m < len(msgs) - 1:
            hidden_count += 1
            continue
        history_pairs.append(
            {"role": m.role, "content": ser["branches"][ser["activeBranchIndex"]]}
        )
    candidate_lore = _merge_session_agent_skill_overrides(
        session,
        _collect_candidate_lore_entries(
            db=db,
            session=session,
            character=character,
        ),
    )
    preset_id, preset_name, preset_dict = _resolve_session_preset(
        db, current_user, session
    )
    player_name, player_description, persona_depth = _player_identity(db, current_user, session)
    zone_usage = {}
    if use_tail_slice:
        archived_count = 0
        excluded = normalize_compiler_config(session.context_compiler_config_json)["excludedBlockIds"]
        summary = "" if any(key.startswith("history_") for key in excluded) else session.merged_summary
        active_hist = history_pairs[-opts.activeWindow:]
        archived_hist = []
    else:
        opts, archived_count, summary = _archive(db, session, history_pairs, True)
        active_hist = history_pairs[archived_count:]
        archived_hist = history_pairs[:archived_count]

    aux_cfg = normalize_memory_aux_config(getattr(current_user, "memory_aux_config_json", "{}"))
    mdb_cfg = normalize_memory_db_config(
        getattr(session, "memory_db_json", "{}"),
        default_recall_mode=aux_cfg.get("defaultRecallMode", "hybrid"),
    )
    aw_cfg = normalize_agent_worldbook_config(getattr(session, "agent_worldbook_json", "{}"))
    wl_id = get_active_worldline_id(session)
    v_entries = [serialize_memory_entry(r) for r in load_session_memory_entries(db, session.id, wl_id)]
    has_tables = any((t.get("enabled") is not False) and (t.get("rows") or []) for t in (mdb_cfg.get("customTables") or []))
    if v_entries or mdb_cfg.get("macroSummary", "").strip() or has_tables:
        preview_q = "\n".join(m["content"][:600] for m in active_hist[-5:] if m.get("content"))
        preview_vault = _recall_sync_for_turn(config=mdb_cfg, entries=v_entries, query_text=preview_q)
    else:
        preview_vault = {"staticText": "", "dynamicText": "", "hits": [], "effectiveMode": mdb_cfg["recallMode"]}

    preview_arc_static, preview_arc_dynamic = format_arcadia_for_prompt(getattr(session, "arcadia_state_json", "{}"))
    preview_prompt = _bounded_messages(budget, preset_dict, zone_usage=zone_usage, preview_only=True,
        **_macro_times(msgs),
        compiler_config=session.context_compiler_config_json,
        story_state=session.story_state_json,
        history_offset=total_messages - len(active_hist) if use_tail_slice else 0,
        char_name=character.name,
        char_title=character.title,
        system_persona=character.system_persona,
        persona_depth=persona_depth,
        user_name=player_name,
        user_persona=player_description,
        enable_status_bar=character.enable_status_bar,
        enable_affinity=bool(getattr(session, "enable_affinity", True)),
        initial_location=_latest_location(msgs, character.initial_location),
        current_affinity=_latest_affinity(msgs, character.initial_affinity),
        candidate_lore_entries=candidate_lore,
        history=active_hist,
        archived_history=archived_hist,
        keep_status=opts.keepStatus, regex_rules=opts.regexRules,
        memory_note=session.memory_note,
        archived_summary=summary,
        raw_card_json=character.raw_card_json,
        max_context_chars=budget["maxContextChars"],
        vault_static_memory=str(preview_vault.get("staticText") or ""),
        vault_dynamic_memory=str(preview_vault.get("dynamicText") or ""),
        arcadia_static_memory=preview_arc_static,
        arcadia_dynamic_memory=preview_arc_dynamic,
        compact_keep_messages=(
            int(mdb_cfg["compactKeepRecentMessages"])
            if mdb_cfg.get("compactContextEnabled")
            else None
        ),
        reserve_plugin_tokens=int(mdb_cfg.get("reservePluginTokens") or 0),
    )
    preview_prompt, preview_sampling, applied_plugins = apply_user_plugins_to_turn(
        db=db,
        user_id=current_user.id,
        messages=preview_prompt,
        sampling=preset_dict.get("sampling"),
        char_name=character.name,
        user_name=player_name,
        chat_id=session.id,
        record_logs=False,
    )
    preview_sampling = _apply_session_thinking_override(preview_sampling, session)
    effective_temp = _resolve_turn_temperature(preview_sampling, session.temperature)
    used_tokens = estimate_messages_tokens(preview_prompt)
    input_limit = _prompt_input_limit(budget, {"sampling": preview_sampling})
    preview_budget = {"contextInputLimitTokens": input_limit, "contextBudgetExceeded": used_tokens > input_limit}
    if preview:
        preview_messages = _append_prefill_to_local_messages(preview_prompt, preview_sampling)
        return {
            "messages": preview_messages,
            "estimatedTokens": estimate_messages_tokens(preview_messages),
            "zoneTokens": zone_usage,
            **preview_budget,
            "note": session.memory_note,
            "version": session.memory_version,
            "memoryOptions": opts.model_dump(),
            "archivedCount": archived_count,
            "hiddenMessagesCount": hidden_count,
            "memoryVaultSummary": {
                "recallMode": mdb_cfg["recallMode"],
                "entryCount": len(v_entries),
                "recalledCount": len(preview_vault.get("hits") or []),
                "compactContextEnabled": bool(mdb_cfg.get("compactContextEnabled", False)),
                "compactKeepRecentMessages": int(mdb_cfg.get("compactKeepRecentMessages", 10)),
                "reservePluginTokens": int(mdb_cfg.get("reservePluginTokens", 0)),
                "agentWorldbookMode": aw_cfg["mode"],
                "agentLastDecision": aw_cfg.get("lastDecision") or {},
            },
            "activePreset": {"id": preset_id, "name": preset_name},
            "effectiveTemperature": effective_temp,
            "effectiveSampling": _summarize_effective_sampling(preview_sampling, effective_temp),
            "appliedPlugins": applied_plugins,
        }

    returned_msgs = serialized_msgs[-limit:] if (limit is not None and len(serialized_msgs) > limit) else serialized_msgs
    has_more = total_messages > len(returned_msgs)
    oldest_seq = int(returned_msgs[0]["seq"]) if returned_msgs else 0

    active_wl_id, active_wl_name = _active_worldline_meta(session)
    active_task = _active_task_summary(session.id, current_user.id)
    if active_task and not any(item["id"] == active_task["messageId"] for item in returned_msgs):
        # 活跃任务指向的消息已被删除（如中断后立即删楼），立即清理孤儿任务指针
        generation_hub.abort_task(active_task["taskId"])
        active_task = None
    for item in returned_msgs:
        if active_task and item["id"] == active_task["messageId"]:
            item["isStreaming"] = True
            live_text = str(active_task.get("content") or "")
            if live_text:
                b_idx = int(active_task.get("branchIndex") or 0)
                branches = list(item.get("branches") or [""])
                while len(branches) <= b_idx:
                    branches.append("")
                branches[b_idx] = live_text
                item["branches"] = branches
                item["activeBranchIndex"] = b_idx
        elif item.get("isStreaming"):
            # 后端已无对应活跃生成任务（如服务重启或旧本地任务残留），取消前端永转圈态
            item["isStreaming"] = False

    last_entity = msgs[-1] if msgs else None
    sync_fp = _compute_sync_fingerprint(
        session=session,
        total_messages=total_messages,
        last_msg=last_entity,
        active_worldline_id=active_wl_id,
        active_task=active_task,
    )

    return {
        "chat": {
            "id": session.id,
            "characterId": session.character_id,
            "temperature": session.temperature,
            "presetId": preset_id,
            "presetName": preset_name,
            "activeModel": budget["activeModel"],
            "modelContextLimit": budget["modelContextLimit"],
            "contextLimitTokens": budget["contextLimitTokens"],
            "autoContextLimit": budget["autoContextLimit"],
            "contextTokensUsed": used_tokens,
            "enableAffinity": bool(getattr(session, "enable_affinity", True)),
            "thinkingMode": str(getattr(session, "thinking_mode", "follow") or "follow"),
            "reasoningEffort": str(getattr(session, "reasoning_effort", "") or ""),
            "thinkingBudget": int(getattr(session, "thinking_budget", -1)),
            "activeWorldlineId": active_wl_id,
            "activeWorldlineName": active_wl_name,
            "updatedAt": session.updated_at.isoformat() if session.updated_at else "",
            "memoryVersion": int(session.memory_version or 0),
            "syncFingerprint": sync_fp,
            **preview_budget,
        },
        "messages": returned_msgs,
        "hasMore": has_more,
        "totalMessages": total_messages,
        "oldestSeq": oldest_seq,
        "activeTask": active_task,
        **wb_payload,
    }


@router.get("/chats/{chat_id}/sync-state")
def get_chat_sync_state(
    chat_id: str,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """超轻量跨端同步探针（零上下文编译开销），供桌面端/移动端快速感知另一端的新进度或正在进行的后台生成。"""
    session = db.get(ChatSession, chat_id)
    if not session or session.user_id != current_user.id:
        raise HTTPException(status_code=404, detail="会话不存在")

    total_messages = int(
        db.scalar(
            select(func.count(ChatMessageEntity.id)).where(
                ChatMessageEntity.chat_id == session.id
            )
        )
        or 0
    )
    last_msg = db.scalar(
        select(ChatMessageEntity)
        .where(ChatMessageEntity.chat_id == session.id)
        .order_by(ChatMessageEntity.seq.desc())
        .limit(1)
    )
    active_wl_id, active_wl_name = _active_worldline_meta(session)
    active_task = _active_task_summary(session.id, current_user.id)
    if active_task:
        task_msg = db.get(ChatMessageEntity, active_task["messageId"])
        if task_msg is None or task_msg.chat_id != session.id:
            generation_hub.abort_task(active_task["taskId"])
            active_task = None
    sync_fp = _compute_sync_fingerprint(
        session=session,
        total_messages=total_messages,
        last_msg=last_msg,
        active_worldline_id=active_wl_id,
        active_task=active_task,
    )
    return {
        "chatId": session.id,
        "updatedAt": session.updated_at.isoformat() if session.updated_at else "",
        "memoryVersion": int(session.memory_version or 0),
        "totalMessages": total_messages,
        "activeWorldlineId": active_wl_id,
        "activeWorldlineName": active_wl_name,
        "syncFingerprint": sync_fp,
        "activeTask": active_task,
    }


@router.get("/chats/{chat_id}/messages")
def list_chat_messages_page(
    chat_id: str,
    beforeSeq: Optional[int] = Query(default=None),
    limit: int = Query(default=50, ge=1, le=200),
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """按 seq 向上分页拉取历史消息（配合 (chat_id, seq) 组合索引，长会话秒级翻页）。"""
    session = db.get(ChatSession, chat_id)
    if not session or session.user_id != current_user.id:
        raise HTTPException(status_code=404, detail="会话不存在")

    stmt = select(ChatMessageEntity).where(ChatMessageEntity.chat_id == chat_id)
    if beforeSeq is not None:
        stmt = stmt.where(ChatMessageEntity.seq < beforeSeq)
    rows_desc = db.scalars(
        stmt.order_by(ChatMessageEntity.seq.desc()).limit(limit + 1)
    ).all()
    has_more = len(rows_desc) > limit
    page_rows = list(reversed(rows_desc[:limit]))
    serialized = [_serialize_message(m) for m in page_rows]
    oldest_seq = int(serialized[0]["seq"]) if serialized else 0
    return {
        "messages": serialized,
        "hasMore": has_more,
        "oldestSeq": oldest_seq,
    }


def _request_fingerprint(operation, payload):
    data = json.dumps([operation, payload], ensure_ascii=False, sort_keys=True)
    return hashlib.sha256(data.encode()).hexdigest()


def _replay_request(db, chat_id, key, fingerprint):
    if key is None:
        return None
    receipt = db.get(ChatRequestReceipt, (chat_id, key))
    if receipt is None:
        return None
    if receipt.fingerprint != fingerprint:
        raise HTTPException(status_code=409, detail="请求标识已用于其他操作或参数")
    if not receipt.response_json:
        raise HTTPException(status_code=410, detail="该请求涉及的聊天记录已修改，请刷新会话")
    return json.loads(receipt.response_json)


def _claim_request(db, chat_id, key, fingerprint):
    if key is None:
        return None, None
    receipt = ChatRequestReceipt(chat_id=chat_id, request_key=key, fingerprint=fingerprint,
                                 task_id="tsk_" + uuid.uuid4().hex)
    db.add(receipt)
    try:
        db.flush()
    except IntegrityError:
        db.rollback()
        replay = _replay_request(db, chat_id, key, fingerprint)
        if replay is None:
            raise
        return None, replay
    return receipt, None


@router.post("/chats/{chat_id}/messages")
async def send_chat_message(
    chat_id: str,
    req: SendMessageRequest,
    request_key: Optional[str] = Header(None, alias="Idempotency-Key", min_length=1, max_length=128),
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    pre_vault, pre_agent = await _prepare_turn_intelligence_async(
        db, current_user, chat_id, pending_user_text=req.content or ""
    )
    response, gen_kwargs, summary_args = await asyncio.to_thread(
        _send_chat_message_sync,
        chat_id,
        req,
        request_key,
        current_user,
        db,
        pre_vault,
        pre_agent,
    )
    if gen_kwargs is not None:
        generation_hub.start_generation(**gen_kwargs)
    if summary_args is not None:
        _schedule_summary(*summary_args)
    return response


def _send_chat_message_sync(
    chat_id: str,
    req: SendMessageRequest,
    request_key: Optional[str],
    current_user: User,
    db: Session,
    precomputed_vault: Optional[Dict[str, Any]] = None,
    precomputed_agent: Optional[Dict[str, Any]] = None,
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

    fingerprint = _request_fingerprint(
        "send",
        [clean_content, req.voiceDurationSec, req.directorWhisper.strip(), list(req.bannedPhrases)],
    )
    replay = _replay_request(db, chat_id, request_key, fingerprint)
    if replay is not None:
        return replay, None, None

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
        return replay, None, None

    generation_hub.abort_tasks_for_chat(chat_id)
    _settle_stale_generating_placeholders(db, chat_id)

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
    db.flush()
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

    pre_turn_story_json = str(getattr(session, "story_state_json", "{}") or "{}")
    pre_turn_dyn_inj = capture_dynamic_plugin_injections_snapshot(db, current_user.id)
    turn = _build_turn_prompt(
        db,
        current_user,
        session,
        character,
        all_msgs,
        budget,
        director_whisper=req.directorWhisper,
        banned_phrases=req.bannedPhrases,
        precomputed_vault=precomputed_vault,
        precomputed_agent=precomputed_agent,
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
        "userMessage": _serialize_message(user_msg),
        "assistantMessage": _serialize_message(ai_msg),
        "taskId": task_id,
        "contextTokensUsed": used_tokens,
        "contextLimitTokens": budget["contextLimitTokens"],
    }
    if receipt is not None:
        receipt.response_json = json.dumps(response, ensure_ascii=False)
    session.updated_at = datetime.now(timezone.utc)
    db.commit()
    gen_kwargs = dict(
        task_id=task_id, chat_id=chat_id,
        message_id=ai_msg.id,
        branch_index=0,
        prompt_messages=turn.messages,
        temperature=_resolve_turn_temperature(turn.sampling, session.temperature),
        sampling=turn.sampling,
        user_id=current_user.id,
        char_name=character.name,
        default_location=character.initial_location,
        enable_status_bar=character.enable_status_bar,
        fallback_affinity=turn.affinity,
        official_model_id=official_model.id if official_model is not None else None,
        extra_regex_scripts=merge_effective_card_and_user_regex_scripts(
            current_user,
            character_id=character.id,
            raw_card_json=character.raw_card_json,
            layer="display",
        ),
        user_name=turn.player_name,
    )
    summary_args = (chat_id, current_user.id) if turn.needs_summary else None
    return response, gen_kwargs, summary_args


@router.post("/chats/{chat_id}/regenerate")
async def regenerate_last_reply(
    chat_id: str,
    request_key: Optional[str] = Header(None, alias="Idempotency-Key", min_length=1, max_length=128),
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    pre_vault, pre_agent = await _prepare_turn_intelligence_async(
        db, current_user, chat_id, drop_last_assistant=True
    )
    response, gen_kwargs = await asyncio.to_thread(
        _regenerate_last_reply_sync,
        chat_id,
        request_key,
        current_user,
        db,
        pre_vault,
        pre_agent,
    )
    if gen_kwargs is not None:
        generation_hub.start_generation(**gen_kwargs)
    return response


def _regenerate_last_reply_sync(
    chat_id: str,
    request_key: Optional[str],
    current_user: User,
    db: Session,
    precomputed_vault: Optional[Dict[str, Any]] = None,
    precomputed_agent: Optional[Dict[str, Any]] = None,
):
    session = db.get(ChatSession, chat_id)
    if not session or session.user_id != current_user.id:
        raise HTTPException(status_code=404, detail="会话不存在")

    character = db.get(Character, session.character_id)
    if not character:
        raise HTTPException(status_code=404, detail="角色不存在")

    fingerprint = _request_fingerprint("regenerate", {})
    replay = _replay_request(db, chat_id, request_key, fingerprint)
    if replay is not None:
        return replay, None

    # 必须先中止当前会话可能仍在跑的旧生成任务并清掉旧 payload，再读取消息列表构建重生成上下文，防止并发竞态污染
    generation_hub.abort_tasks_for_chat(chat_id)
    generation_hub.forget_payload(chat_id)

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

    # 先校验余额与幂等请求认领，再回滚会话状态与插件注入，避免 recover_expired 内部 commit 在 402 报错前误落库回滚状态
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
        return replay, None

    # 回滚上一分支写入的 story_state / mvu_state 与插件运行时动态注入，保证每次重生成都基于本轮开始前的纯净基线
    pre_turn_dyn_inj = _restore_turn_baseline_for_regenerate(
        db, current_user, session, target_msg
    )

    prior_msgs = all_msgs[:-1]
    character, group = _reply_speaker(db, current_user, session, character, target_msg)
    turn = _build_turn_prompt(
        db,
        current_user,
        session,
        character,
        prior_msgs,
        budget,
        group=group,
        is_regenerate=True,
        regen_branch_index=new_branch_idx,
        dynamic_plugin_injections_override=pre_turn_dyn_inj,
        precomputed_vault=precomputed_vault,
        precomputed_agent=precomputed_agent,
    )
    generation_hub.abort_tasks_for_chat(chat_id)
    target_msg.branches_json = json.dumps(new_branches, ensure_ascii=False)
    target_msg.active_branch_index = new_branch_idx
    target_msg.status = "generating"
    _set_message_worldbook_hits(target_msg, turn.lore_hits)
    _set_message_memory_hits(target_msg, turn.memory_hits)
    db.flush()

    task_id = receipt.task_id if receipt is not None else "tsk_" + uuid.uuid4().hex
    response = {
        "assistantMessage": _serialize_message(target_msg),
        "taskId": task_id,
    }
    if receipt is not None:
        receipt.response_json = json.dumps(response, ensure_ascii=False)
    session.updated_at = datetime.now(timezone.utc)
    db.commit()
    gen_kwargs = dict(
        task_id=task_id, chat_id=chat_id,
        message_id=target_msg.id,
        branch_index=new_branch_idx,
        prompt_messages=turn.messages,
        temperature=_resolve_turn_temperature(turn.sampling, session.temperature),
        sampling=turn.sampling,
        user_id=current_user.id,
        char_name=character.name,
        default_location=character.initial_location,
        enable_status_bar=character.enable_status_bar,
        fallback_affinity=turn.affinity,
        official_model_id=official_model.id if official_model is not None else None,
        extra_regex_scripts=merge_effective_card_and_user_regex_scripts(
            current_user,
            character_id=character.id,
            raw_card_json=character.raw_card_json,
            layer="display",
        ),
        user_name=turn.player_name,
    )
    return response, gen_kwargs


def _resolve_local_subscription_budget(
    session: ChatSession,
    *,
    local_model: str = "",
    local_context_limit: Optional[int] = None,
) -> Dict[str, Any]:
    clean_model = (local_model or "").strip() or "local-subscription"
    if local_context_limit and local_context_limit >= 4096:
        model_limit = min(2097152, int(local_context_limit))
    else:
        model_limit = infer_model_context_tokens(clean_model)
    saved_limit = int(session.context_limit_tokens or 0)
    auto_mode = saved_limit <= 0
    effective_limit = model_limit if auto_mode else max(4096, min(2097152, saved_limit))
    return {
        "activeModel": clean_model,
        "modelContextLimit": model_limit,
        "contextLimitTokens": effective_limit,
        "autoContextLimit": auto_mode,
        "maxContextChars": max(8000, int(effective_limit * 2.0)),
        "officialModel": None,
        "channelMode": "local_subscription",
    }


def _claim_local_prepare(db, chat_id, req):
    key = req.clientRequestId
    if key is None:
        return None, None
    payload = req.model_dump(exclude={"clientRequestId"})
    payload["localModel"] = req.localModel.strip()
    if isinstance(req, PrepareLocalMessageRequest):
        payload["content"] = req.content.strip()
        operation = "prepare_message"
    else:
        operation = "prepare_regenerate"
    fingerprint = _request_fingerprint(operation, payload)
    replay = _replay_request(db, chat_id, key, fingerprint)
    if replay is not None:
        return None, replay
    return _claim_request(db, chat_id, key, fingerprint)


def _commit_local_prepare(db, receipt, response):
    if receipt is not None:
        receipt.response_json = json.dumps(response, ensure_ascii=False)
    db.commit()
    return response


@router.post("/chats/{chat_id}/messages/prepare")
async def prepare_local_chat_message(
    chat_id: str,
    req: PrepareLocalMessageRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    pre_vault, pre_agent = await _prepare_turn_intelligence_async(
        db, current_user, chat_id, pending_user_text=req.content or ""
    )
    bind = db.get_bind()
    if bind.dialect.name == "sqlite" and (not bind.url.database or bind.url.database == ":memory:"):
        return _prepare_local_chat_message_sync(chat_id, req, current_user, db, pre_vault, pre_agent)
    return await asyncio.to_thread(
        _prepare_local_chat_message_sync, chat_id, req, current_user, db, pre_vault, pre_agent
    )


def _prepare_local_chat_message_sync(
    chat_id: str,
    req: PrepareLocalMessageRequest,
    current_user: User,
    db: Session,
    precomputed_vault: Optional[Dict[str, Any]] = None,
    precomputed_agent: Optional[Dict[str, Any]] = None,
):
    """混合本机订阅模式第 1 步：在云端会话落库用户消息与占位回复，并按完整角色卡/世界书/预设组装 promptMessages（不扣钱包）。"""
    session = db.get(ChatSession, chat_id)
    if not session or session.user_id != current_user.id:
        raise HTTPException(status_code=404, detail="会话不存在")

    character = db.get(Character, session.character_id)
    if not character:
        raise HTTPException(status_code=404, detail="角色不存在")

    clean_content = req.content.strip()
    if not clean_content:
        raise HTTPException(status_code=400, detail="消息内容不能为空")

    receipt, replay = _claim_local_prepare(db, chat_id, req)
    if replay is not None:
        return replay

    generation_hub.abort_tasks_for_chat(chat_id)
    _settle_stale_generating_placeholders(db, chat_id)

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
    db.flush()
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

    budget = _resolve_local_subscription_budget(
        session,
        local_model=req.localModel,
        local_context_limit=req.localContextLimit,
    )
    pre_turn_story_json = str(getattr(session, "story_state_json", "{}") or "{}")
    pre_turn_dyn_inj = capture_dynamic_plugin_injections_snapshot(db, current_user.id)
    turn = _build_turn_prompt(
        db,
        current_user,
        session,
        character,
        all_msgs,
        budget,
        director_whisper=req.directorWhisper,
        banned_phrases=req.bannedPhrases,
        precomputed_vault=precomputed_vault,
        precomputed_agent=precomputed_agent,
    )
    _capture_turn_baseline_meta(
        ai_msg,
        pre_story_state_json=pre_turn_story_json,
        pre_mvu_state_json=str(getattr(session, "mvu_state_json", "{}") or "{}"),
        pre_dynamic_plugin_injections=pre_turn_dyn_inj,
    )
    _set_message_worldbook_hits(ai_msg, turn.lore_hits)
    _set_message_memory_hits(ai_msg, turn.memory_hits)
    local_messages = _append_prefill_to_local_messages(turn.messages, turn.sampling)
    used_tokens = estimate_messages_tokens(local_messages)
    eff_temp = _resolve_turn_temperature(turn.sampling, session.temperature)

    return _commit_local_prepare(db, receipt, {
        "userMessage": _serialize_message(user_msg),
        "assistantMessage": _serialize_message(ai_msg),
        "branchIndex": 0,
        "promptMessages": local_messages,
        "sampling": _summarize_effective_sampling(turn.sampling, eff_temp),
        "effectiveTemperature": eff_temp,
        "appliedPlugins": turn.applied_plugins or [],
        "contextTokensUsed": used_tokens,
        "contextLimitTokens": budget["contextLimitTokens"],
    })


@router.post("/chats/{chat_id}/regenerate/prepare")
async def prepare_local_regenerate(
    chat_id: str,
    req: PrepareLocalRegenerateRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    pre_vault, pre_agent = await _prepare_turn_intelligence_async(
        db, current_user, chat_id, drop_last_assistant=True
    )
    bind = db.get_bind()
    if bind.dialect.name == "sqlite" and (not bind.url.database or bind.url.database == ":memory:"):
        return _prepare_local_regenerate_sync(chat_id, req, current_user, db, pre_vault, pre_agent)
    return await asyncio.to_thread(
        _prepare_local_regenerate_sync, chat_id, req, current_user, db, pre_vault, pre_agent
    )


def _prepare_local_regenerate_sync(
    chat_id: str,
    req: PrepareLocalRegenerateRequest,
    current_user: User,
    db: Session,
    precomputed_vault: Optional[Dict[str, Any]] = None,
    precomputed_agent: Optional[Dict[str, Any]] = None,
):
    """混合本机订阅模式重生成第 1 步：追加新分支并返回完整组装好的 promptMessages（不扣钱包）。"""
    session = db.get(ChatSession, chat_id)
    if not session or session.user_id != current_user.id:
        raise HTTPException(status_code=404, detail="会话不存在")

    character = db.get(Character, session.character_id)
    if not character:
        raise HTTPException(status_code=404, detail="角色不存在")

    receipt, replay = _claim_local_prepare(db, chat_id, req)
    if replay is not None:
        return replay

    generation_hub.abort_tasks_for_chat(chat_id)
    generation_hub.forget_payload(chat_id)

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

    pre_turn_dyn_inj = _restore_turn_baseline_for_regenerate(
        db, current_user, session, target_msg
    )

    prior_msgs = all_msgs[:-1]
    budget = _resolve_local_subscription_budget(
        session,
        local_model=req.localModel,
        local_context_limit=req.localContextLimit,
    )
    character, group = _reply_speaker(db, current_user, session, character, target_msg)
    turn = _build_turn_prompt(
        db,
        current_user,
        session,
        character,
        prior_msgs,
        budget,
        group=group,
        is_regenerate=True,
        regen_branch_index=new_branch_idx,
        dynamic_plugin_injections_override=pre_turn_dyn_inj,
        precomputed_vault=precomputed_vault,
        precomputed_agent=precomputed_agent,
    )
    local_messages = _append_prefill_to_local_messages(turn.messages, turn.sampling)
    used_tokens = estimate_messages_tokens(local_messages)
    eff_temp = _resolve_turn_temperature(turn.sampling, session.temperature)

    target_msg.branches_json = json.dumps(new_branches, ensure_ascii=False)
    # 客户端在新分支上展示流式内容，数据库保留原选中分支，直到新回复提交。
    target_msg.status = "generating"
    _set_message_worldbook_hits(target_msg, turn.lore_hits)
    _set_message_memory_hits(target_msg, turn.memory_hits)

    return _commit_local_prepare(db, receipt, {
        "assistantMessage": {**_serialize_message(target_msg), "activeBranchIndex": new_branch_idx},
        "branchIndex": new_branch_idx,
        "promptMessages": local_messages,
        "sampling": _summarize_effective_sampling(turn.sampling, eff_temp),
        "effectiveTemperature": eff_temp,
        "appliedPlugins": turn.applied_plugins or [],
        "contextTokensUsed": used_tokens,
        "contextLimitTokens": budget["contextLimitTokens"],
    })


@router.post("/chats/{chat_id}/messages/{message_id}/commit-local")
def commit_local_chat_reply(
    chat_id: str,
    message_id: str,
    req: CommitLocalReplyRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """混合本机订阅模式第 2 步：解析状态栏与显示正则，持久化本机订阅生成的最终回复至云端账号。"""
    session = db.get(ChatSession, chat_id)
    if not session or session.user_id != current_user.id:
        raise HTTPException(status_code=404, detail="会话不存在")
    character = db.get(Character, session.character_id)
    if not character:
        raise HTTPException(status_code=404, detail="角色不存在")
    msg = db.get(ChatMessageEntity, message_id)
    req_status_preview = (req.status or "done").strip().lower()
    if not msg or msg.chat_id != chat_id or msg.role != "assistant":
        if req_status_preview == "aborted":
            return {
                "ok": True,
                "deleted": True,
                "message": None,
                "content": "",
                "statusData": None,
                "storyStateDiff": [],
                "inlineImagePrompt": "",
                "pluginCleanReport": None,
            }
        raise HTTPException(status_code=404, detail="回复消息不存在")
    character, _ = _reply_speaker(db, current_user, session, character, msg)

    prior_msgs = db.scalars(
        select(ChatMessageEntity)
        .where(
            ChatMessageEntity.chat_id == chat_id,
            ChatMessageEntity.seq < msg.seq,
        )
        .order_by(ChatMessageEntity.seq.asc())
    ).all()
    fallback_aff = _latest_affinity(prior_msgs, character.initial_affinity)
    _pid, _pname, preset_dict = _resolve_session_preset(db, current_user, session)
    player_name, _, _ = _player_identity(db, current_user, session)
    sampling = preset_dict.get("sampling") if isinstance(preset_dict, dict) else None
    plugin_rx, plugin_ny_bagu = collect_user_plugin_postprocessors(db, current_user.id)
    merged_display_rx = merge_effective_card_and_user_regex_scripts(
        current_user,
        character_id=character.id,
        raw_card_json=character.raw_card_json,
        layer="display",
    )
    regex_scripts = [
        *((sampling or {}).get("regex_scripts") or ()),
        *plugin_rx,
        *merged_display_rx,
    ]

    req_status = (req.status or "done").strip().lower()
    if req_status not in ("done", "aborted", "error"):
        req_status = "done"

    parsed_status: Optional[Dict[str, Any]] = None
    story_state_diff: List[Dict[str, Any]] = []
    mvu_diff: List[Dict[str, Any]] = []
    captured_html_widgets: List[Dict[str, str]] = []
    inline_image_prompt = ""
    plugin_clean_report: Optional[Dict[str, Any]] = None
    ny_stats_increments: List[Dict[str, Any]] = []
    raw_content = req.rawContent or ""
    if req_status == "done" and not raw_content.strip():
        req_status = "error"
    if req_status == "done":
        from ..engine.story_studio import (
            apply_story_state_patch,
            extract_story_state_tag,
            normalize_story_state,
        )

        try:
            existing_meta = json.loads(getattr(msg, "meta_json", "") or "{}")
            if not isinstance(existing_meta, dict):
                existing_meta = {}
        except Exception:
            existing_meta = {}
        pre_story_raw = (
            existing_meta["preTurnStoryStateJson"]
            if isinstance(existing_meta.get("preTurnStoryStateJson"), str)
            else None
        )
        pre_mvu_raw = (
            existing_meta["preTurnMvuStateJson"]
            if isinstance(existing_meta.get("preTurnMvuStateJson"), str)
            else None
        )

        try:
            emb_list = json.loads(getattr(character, "embedded_lorebook_json", "[]") or "[]")
            if not isinstance(emb_list, list):
                emb_list = []
        except Exception:
            emb_list = []
        card_mvu_init = extract_mvu_init_var(character.raw_card_json or "", embedded_entries=emb_list)
        base_mvu_raw = pre_mvu_raw if pre_mvu_raw is not None else (getattr(session, "mvu_state_json", "{}") or "{}")
        cur_mvu = normalize_mvu_state(base_mvu_raw, init_data=card_mvu_init)

        stripped_raw, state_patch = extract_story_state_tag(raw_content)
        stripped_raw, inline_image_prompt = extract_inline_image_prompt(stripped_raw)
        stripped_raw, next_mvu_stat_data, mvu_diff, mvu_analysis = extract_and_apply_mvu_updates(
            stripped_raw,
            cur_mvu.get("stat_data") if cur_mvu.get("enabled", True) else {},
        )
        clean_prose, parsed_status = extract_clean_reply_and_status(
            stripped_raw,
            default_location=character.initial_location,
            fallback_affinity=fallback_aff,
        )
        local_leak_reason = detect_preset_or_prompt_leak(raw_content)
        sanitized_local = sanitize_leaked_preset_blocks_for_display(clean_prose, streaming=False)
        if local_leak_reason and not sanitized_local:
            clean_prose = "（检测到模型本轮误输出了后台预设标签，已自动拦截，请点击重新生成。）"
        elif sanitized_local != clean_prose:
            # 若原文本经剥离后变为空串，绝不把未剥离的脏预设块原样回落落库
            clean_prose = sanitized_local or "（检测到模型本轮仅输出后台标签，已拦截，请点击重新生成。）"
        if not character.enable_status_bar:
            parsed_status = None
        branch_seed_key = f"{message_id}:b{max(0, int(req.branchIndex))}"
        if regex_scripts:
            cleaned = apply_regex_scripts(
                clean_prose,
                regex_scripts,
                char_name=character.name,
                user_name=player_name,
                seed_key=branch_seed_key,
                captured_widgets_out=captured_html_widgets,
            )
            clean_prose = cleaned or clean_prose
        else:
            clean_prose = normalize_choice_blocks_for_display(clean_prose) or clean_prose
        clean_prose, plugin_clean_report, ny_stats_increments = run_ny_bagu_pipeline(
            clean_prose,
            plugin_ny_bagu,
            seed_key=branch_seed_key,
        )
        mvu_updated_this_branch = False
        if mvu_diff or captured_html_widgets or mvu_analysis:
            if cur_mvu.get("enabled", True):
                latest_w = captured_html_widgets[-1] if captured_html_widgets else {}
                next_mvu, mvu_changed = apply_mvu_turn_update(
                    cur_mvu,
                    next_stat_data=next_mvu_stat_data if mvu_diff else cur_mvu.get("stat_data", {}),
                    diff=mvu_diff,
                    analysis=mvu_analysis,
                    html_widget=str(latest_w.get("html") or ""),
                    html_title=str(latest_w.get("title") or ""),
                    message_id=msg.id,
                )
                if mvu_changed:
                    session.mvu_state_json = json.dumps(next_mvu, ensure_ascii=False)
                    mvu_updated_this_branch = True
            try:
                meta_obj = json.loads(getattr(msg, "meta_json", "") or "{}")
                if not isinstance(meta_obj, dict):
                    meta_obj = {}
            except Exception:
                meta_obj = {}
            if mvu_diff:
                meta_obj["mvuDiff"] = mvu_diff
                meta_obj["mvuStateSnapshot"] = next_mvu_stat_data
            if mvu_analysis:
                meta_obj["mvuAnalysis"] = mvu_analysis
            if captured_html_widgets:
                meta_obj["cardHtmlWidgets"] = captured_html_widgets[-4:]
            msg.meta_json = json.dumps(meta_obj, ensure_ascii=False)
        if not mvu_updated_this_branch and pre_mvu_raw is not None:
            session.mvu_state_json = pre_mvu_raw
        story_updated_this_branch = False
        if state_patch:
            base_story_raw = (
                pre_story_raw
                if pre_story_raw is not None
                else (getattr(session, "story_state_json", "{}") or "{}")
            )
            cur_st = normalize_story_state(
                base_story_raw,
                initial_location=character.initial_location,
                initial_affinity=character.initial_affinity,
            )
            if cur_st.get("enabled", True) and cur_st.get("autoExtract", True):
                next_st, diff = apply_story_state_patch(
                    cur_st,
                    state_patch,
                    source="ai",
                    message_id=msg.id,
                    note="剧情自动推进",
                )
                if diff:
                    session.story_state_json = json.dumps(next_st, ensure_ascii=False)
                    story_state_diff = diff
                    story_updated_this_branch = True
                    try:
                        meta_obj = json.loads(getattr(msg, "meta_json", "") or "{}")
                        if not isinstance(meta_obj, dict):
                            meta_obj = {}
                    except Exception:
                        meta_obj = {}
                    meta_obj["storyStateDiff"] = diff
                    msg.meta_json = json.dumps(meta_obj, ensure_ascii=False)
        if not story_updated_this_branch and pre_story_raw is not None:
            session.story_state_json = pre_story_raw
        try:
            meta_obj = json.loads(getattr(msg, "meta_json", "") or "{}")
            if not isinstance(meta_obj, dict):
                meta_obj = {}
        except Exception:
            meta_obj = {}
        branch_snaps = meta_obj.get("branchStateSnapshots")
        if not isinstance(branch_snaps, dict):
            branch_snaps = {}
        branch_snaps[str(max(0, int(req.branchIndex)))] = {
            "storyStateJson": str(getattr(session, "story_state_json", "{}") or "{}"),
            "mvuStateJson": str(getattr(session, "mvu_state_json", "{}") or "{}"),
        }
        meta_obj["branchStateSnapshots"] = branch_snaps
        msg.meta_json = json.dumps(meta_obj, ensure_ascii=False)
        if inline_image_prompt or plugin_clean_report:
            try:
                meta_obj = json.loads(getattr(msg, "meta_json", "") or "{}")
                if not isinstance(meta_obj, dict):
                    meta_obj = {}
            except Exception:
                meta_obj = {}
            if inline_image_prompt:
                meta_obj["inlineImagePrompt"] = inline_image_prompt
            if plugin_clean_report:
                meta_obj["pluginCleanReport"] = plugin_clean_report
            msg.meta_json = json.dumps(meta_obj, ensure_ascii=False)
        if ny_stats_increments:
            increment_ny_bagu_plugin_stats(db, ny_stats_increments)
    elif req_status == "aborted":
        clean_prose = raw_content.strip() or "（已中断生成）"
    else:
        clean_prose = raw_content.strip() or "*生成异常*"

    try:
        branches = json.loads(msg.branches_json or "[]")
        if not isinstance(branches, list):
            branches = []
    except Exception:
        branches = []
    b_idx = max(0, int(req.branchIndex))
    while len(branches) <= b_idx:
        branches.append("")
    active = b_idx
    empty_error = req_status == "error" and not raw_content.strip()
    if empty_error:
        # 兼容旧版 prepare 已将空分支设为活动分支的记录。
        previous = msg.active_branch_index
        if 0 <= previous < len(branches) and branches[previous].strip():
            active = previous
        else:
            active = next((i for i in reversed(range(b_idx)) if branches[i].strip()), b_idx)
    if not empty_error or not branches[b_idx].strip():
        branches[b_idx] = clean_prose
    msg.branches_json = json.dumps(branches, ensure_ascii=False)
    msg.active_branch_index = active
    msg.status = req_status
    if req_status == "done":
        msg.status_data_json = json.dumps(parsed_status, ensure_ascii=False) if parsed_status is not None else ""
    session.updated_at = datetime.now(timezone.utc)
    db.commit()
    db.refresh(msg)
    if req_status == "done":
        schedule_memory_extraction(session.id, current_user.id)

    return {
        "message": _serialize_message(msg),
        "content": clean_prose,
        "statusData": parsed_status,
        "storyStateDiff": story_state_diff,
        "mvuDiff": mvu_diff,
        "cardHtmlWidgets": captured_html_widgets[-4:],
        "inlineImagePrompt": inline_image_prompt,
        "pluginCleanReport": plugin_clean_report,
    }


class ToggleCleanDraftRequest(BaseModel):
    restore: bool = True


@router.post("/chats/{chat_id}/messages/{message_id}/toggle-clean-draft")
def toggle_message_clean_draft(
    chat_id: str,
    message_id: str,
    req: ToggleCleanDraftRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """一键在 Ny八股去除器「原稿」与「去八股净化版」之间无损切换（同时兼容 review 模式的一键应用）。"""
    session = db.get(ChatSession, chat_id)
    if not session or session.user_id != current_user.id:
        raise HTTPException(status_code=404, detail="会话不存在")
    msg = db.get(ChatMessageEntity, message_id)
    if not msg or msg.chat_id != session.id:
        raise HTTPException(status_code=404, detail="消息不存在")
    try:
        meta_obj = json.loads(getattr(msg, "meta_json", "") or "{}")
        if not isinstance(meta_obj, dict):
            meta_obj = {}
    except Exception:
        meta_obj = {}
    report = meta_obj.get("pluginCleanReport")
    if not isinstance(report, dict):
        raise HTTPException(status_code=400, detail="该消息没有可切换的去八股底稿")
    original_text = str(report.get("originalText") or "")
    cleaned_text = str(report.get("cleanedText") or "")
    if not original_text or not cleaned_text:
        raise HTTPException(status_code=400, detail="该消息未保留底稿，无法切换原稿")

    next_text = original_text if req.restore else cleaned_text
    try:
        branches = json.loads(msg.branches_json or '[""]')
        if not isinstance(branches, list) or not branches:
            branches = [""]
    except Exception:
        branches = [""]
    active_idx = max(0, min(len(branches) - 1, int(msg.active_branch_index or 0)))
    branches[active_idx] = next_text
    msg.branches_json = json.dumps(branches, ensure_ascii=False)

    report = dict(report)
    report["restored"] = bool(req.restore)
    if not req.restore and not report.get("statsCounted"):
        pid = str(report.get("pluginId") or "").strip()
        if pid:
            increment_ny_bagu_plugin_stats(
                db,
                [
                    {
                        "pluginId": pid,
                        "settingsKey": str(report.get("settingsKey") or "Ny-bagu-remover"),
                        "messagesDelta": 1,
                        "totalHits": int(report.get("totalHits") or 0),
                        "regexHits": int(report.get("regexHits") or 0),
                        "syntaxHits": int(report.get("syntaxHits") or 0),
                    }
                ],
            )
        report["statsCounted"] = True

    meta_obj["pluginCleanReport"] = report
    msg.meta_json = json.dumps(meta_obj, ensure_ascii=False)
    session.updated_at = datetime.now(timezone.utc)
    db.commit()
    db.refresh(msg)
    return {
        "message": _serialize_message(msg),
        "content": next_text,
        "pluginCleanReport": report,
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
        _sync_session_state_for_branch_switch(db, session, msg, active_idx)

    if req.content is not None and req.content.strip():
        branches[active_idx] = req.content.strip()
        msg.branches_json = json.dumps(branches, ensure_ascii=False)

    generation_hub.forget_payload(msg.chat_id)
    session.merged_count, session.merged_digest, session.merged_summary = 0, "", ""
    session.memory_version += 1
    session.updated_at = datetime.now(timezone.utc)
    db.execute(update(ChatRequestReceipt).where(ChatRequestReceipt.chat_id == msg.chat_id).values(response_json=""))
    db.execute(delete(ArchivedMemoryBlock).where(ArchivedMemoryBlock.chat_id == msg.chat_id))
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

    # 删除消息时立即中止该会话受影响的后台流式任务（指向被删消息或其之后楼层的任务），防止旧任务继续落库或污染后续生成
    for active in list(generation_hub._tasks.values()):
        if active.chat_id != msg.chat_id or active.finished:
            continue
        if active.message_id == msg.id:
            generation_hub.abort_task(active.task_id)
            continue
        active_msg = db.get(ChatMessageEntity, active.message_id)
        if active_msg is None or active_msg.seq >= msg.seq:
            generation_hub.abort_task(active.task_id)
    generation_hub.forget_payload(msg.chat_id)
    session.merged_count, session.merged_digest, session.merged_summary = 0, "", ""
    session.memory_version += 1
    session.updated_at = datetime.now(timezone.utc)
    db.execute(update(ChatRequestReceipt).where(ChatRequestReceipt.chat_id == msg.chat_id).values(response_json=""))
    db.execute(delete(ArchivedMemoryBlock).where(ArchivedMemoryBlock.chat_id == msg.chat_id))

    deleted_ids: List[str] = [msg.id]
    rollback_candidate: Optional[ChatMessageEntity] = None
    if msg.role == "assistant":
        rollback_candidate = msg
    # 若删除的是用户发言，且紧随其后的下一条是尚未生成有效正文的空壳中断/未完成 AI 占位，一并联动清理
    if msg.role == "user":
        next_row = db.scalar(
            select(ChatMessageEntity)
            .where(
                ChatMessageEntity.chat_id == msg.chat_id,
                ChatMessageEntity.seq > msg.seq,
            )
            .order_by(ChatMessageEntity.seq.asc())
            .limit(1)
        )
        if next_row is not None and _is_empty_interrupted_assistant_row(next_row):
            try:
                next_branches = json.loads(next_row.branches_json or '[""]')
            except Exception:
                next_branches = [""]
            if isinstance(next_branches, list) and len(next_branches) <= 1:
                deleted_ids.append(next_row.id)
                rollback_candidate = next_row
                db.delete(next_row)

    # 若删除的是末尾 AI 回复，将会话 story_state / mvu_state 回滚回该轮生成前基线，避免被删回复的思考状态残留到下一次重发
    if rollback_candidate is not None:
        has_newer_remaining = db.scalar(
            select(ChatMessageEntity.id)
            .where(
                ChatMessageEntity.chat_id == msg.chat_id,
                ChatMessageEntity.seq > rollback_candidate.seq,
                ChatMessageEntity.id.notin_(deleted_ids),
            )
            .limit(1)
        )
        if has_newer_remaining is None:
            try:
                del_meta = json.loads(getattr(rollback_candidate, "meta_json", "") or "{}")
                if isinstance(del_meta, dict):
                    if isinstance(del_meta.get("preTurnStoryStateJson"), str):
                        session.story_state_json = del_meta["preTurnStoryStateJson"]
                    if isinstance(del_meta.get("preTurnMvuStateJson"), str):
                        session.mvu_state_json = del_meta["preTurnMvuStateJson"]
            except Exception:
                pass

    db.delete(msg)
    db.flush()
    remaining_max_seq = int(
        db.scalar(
            select(func.max(ChatMessageEntity.seq)).where(ChatMessageEntity.chat_id == msg.chat_id)
        )
        or 0
    )
    rollback_memory_entries_after_seq(
        db,
        msg.chat_id,
        get_active_worldline_id(session),
        remaining_max_seq,
    )
    db.commit()
    return {"ok": True, "deletedMessageIds": deleted_ids}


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

    if req.presetId is not None:
        pid = req.presetId.strip()
        if pid:
            p_entity = db.get(PromptPreset, pid)
            if not p_entity or (
                not p_entity.is_official and p_entity.owner_id != current_user.id
            ):
                raise HTTPException(status_code=404, detail="预设不存在或无权使用")
            session.preset_id = p_entity.id
            # 若未显式覆盖温度，则同步应用新预设的默认温度
            if req.temperature is None:
                try:
                    p_samp = normalize_sampling(
                        json.loads(p_entity.sampling_json or "{}")
                    )
                    session.temperature = float(p_samp.get("temperature", 0.85))
                except Exception:
                    pass
        else:
            session.preset_id = ""
    if req.temperature is not None:
        session.temperature = max(0.0, min(2.0, req.temperature))
    if req.enableAffinity is not None:
        session.enable_affinity = bool(req.enableAffinity)
    if (
        req.thinkingMode is not None
        or req.reasoningEffort is not None
        or req.thinkingBudget is not None
    ):
        next_tm = (
            req.thinkingMode
            if req.thinkingMode is not None
            else getattr(session, "thinking_mode", "follow")
        )
        next_re = (
            req.reasoningEffort
            if req.reasoningEffort is not None
            else getattr(session, "reasoning_effort", "")
        )
        next_tb = (
            req.thinkingBudget
            if req.thinkingBudget is not None
            else getattr(session, "thinking_budget", -1)
        )
        tm, eff, tb = _normalize_thinking_fields(next_tm, next_re, next_tb)
        session.thinking_mode = tm
        session.reasoning_effort = eff
        session.thinking_budget = tb
    if req.contextLimitTokens is not None:
        session.context_limit_tokens = (
            0
            if req.contextLimitTokens <= 0
            else max(4096, min(2097152, int(req.contextLimitTokens)))
        )
    if req.disabledLorebookIds is not None:
        session.disabled_lorebooks_json = json.dumps(req.disabledLorebookIds)
    if req.boundWorldbooks is not None:
        normalized_settings_wbs = []
        seen_sw = set()
        for b in req.boundWorldbooks:
            wb_id = (b.worldbookId or "").strip()
            if not wb_id or wb_id in seen_sw:
                continue
            wb_row = db.get(WorldbookPackage, wb_id)
            if not wb_row or (wb_row.is_private and wb_row.creator_id != current_user.id):
                continue
            seen_sw.add(wb_id)
            normalized_settings_wbs.append(
                {
                    "worldbookId": wb_id,
                    "enabled": b.enabled,
                    "priority": b.priority,
                    "scanDepth": b.scanDepth,
                    "tokenBudget": b.tokenBudget,
                    "recursive": b.recursive,
                    "loadMode": b.loadMode
                    if b.loadMode in ("hybrid", "constant", "selective")
                    else "hybrid",
                }
            )
        session.bound_worldbooks_json = json.dumps(normalized_settings_wbs, ensure_ascii=False)

    db.commit()
    budget = _resolve_context_budget(db, current_user, session)
    preset_id, preset_name, _pdict = _resolve_session_preset(db, current_user, session)
    return {
        "ok": True,
        "temperature": session.temperature,
        "presetId": preset_id,
        "presetName": preset_name,
        "activeModel": budget["activeModel"],
        "modelContextLimit": budget["modelContextLimit"],
        "contextLimitTokens": budget["contextLimitTokens"],
        "autoContextLimit": budget["autoContextLimit"],
        "enableAffinity": bool(getattr(session, "enable_affinity", True)),
        "thinkingMode": str(getattr(session, "thinking_mode", "follow") or "follow"),
        "reasoningEffort": str(getattr(session, "reasoning_effort", "") or ""),
        "thinkingBudget": int(getattr(session, "thinking_budget", -1)),
    }


@router.put("/chats/{chat_id}/worldbooks")
def update_session_worldbooks(
    chat_id: str,
    req: UpdateSessionWorldbooksRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """为当前角色会话绑定/解绑多本世界书，并独立设置每本书的加载区（按词条规则 / 静态常驻区 / 动态按需触发区）。"""
    session = db.get(ChatSession, chat_id)
    if not session or session.user_id != current_user.id:
        raise HTTPException(status_code=404, detail="会话不存在")
    character = db.get(Character, session.character_id)
    if not character:
        raise HTTPException(status_code=404, detail="角色不存在")

    normalized: List[Dict[str, Any]] = []
    seen = set()
    for b in req.bindings:
        wb_id = b.worldbookId.strip()
        if not wb_id or wb_id in seen:
            continue
        wb_row = db.get(WorldbookPackage, wb_id)
        if not wb_row or (wb_row.is_private and wb_row.creator_id != current_user.id):
            continue
        seen.add(wb_id)
        mode = b.loadMode.strip().lower()
        if mode not in ("hybrid", "constant", "selective"):
            mode = "hybrid"
        normalized.append(
            {
                "worldbookId": wb_id,
                "enabled": bool(b.enabled),
                "priority": b.priority,
                "scanDepth": b.scanDepth, "tokenBudget": b.tokenBudget, "recursive": b.recursive,
                "loadMode": mode,
            }
        )

    session.bound_worldbooks_json = json.dumps(normalized, ensure_ascii=False)

    if req.enableEmbeddedLorebook is not None:
        try:
            disabled_ids = set(json.loads(session.disabled_lorebooks_json or "[]"))
        except Exception:
            disabled_ids = set()
        if req.enableEmbeddedLorebook:
            disabled_ids.discard("char_embedded")
        else:
            disabled_ids.add("char_embedded")
        session.disabled_lorebooks_json = json.dumps(list(disabled_ids))

    db.commit()
    db.refresh(session)
    return _build_session_worldbooks_payload(
        db=db,
        session=session,
        character=character,
        user_id=current_user.id,
    )


@router.get("/chats/{chat_id}/last-payload")
def last_payload(chat_id: str, current_user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    session = _persona_session(db, current_user, chat_id)
    return generation_hub.last_payload(session.id) or {}


@router.get("/tasks/{task_id}/stream")
async def stream_generation_task(
    task_id: str,
    token: Optional[str] = Query(default=None),
    authorization: Optional[str] = Header(None),
):
    """SSE 实时订阅生成任务增量输出（支持 Header Bearer 或 ?token= 鉴权）。"""
    credential = token or (authorization[7:] if authorization and authorization.startswith("Bearer ") else "")
    claims = decode_access_token_claims(credential) if credential else None
    uid = str(claims.get("sub") or "") if claims else None
    with SessionLocal() as db:
        u = db.get(User, uid) if uid else None
        if not u or not u.is_active:
            raise HTTPException(status_code=401, detail="无效的访问令牌")
        token_tv = int(claims.get("tv", 0) or 0) if claims else -1
        if token_tv != int(getattr(u, "token_version", 0) or 0):
            raise HTTPException(status_code=401, detail="登录会话已失效，请重新登录")
    task = generation_hub.get_task(task_id)
    if not task or task.owner_id != uid:
        raise HTTPException(status_code=404, detail="任务不存在")
    return StreamingResponse(
        generation_hub.subscribe_sse(task_id),
        media_type="text/event-stream",
        headers={
            "Cache-Control": "no-cache",
            "Connection": "keep-alive",
            "X-Accel-Buffering": "no",  # 自动通知 Nginx 关闭代理缓冲
        },
    )


@router.get("/tasks/{task_id}/status")
def get_generation_task_status(
    task_id: str,
    current_user: User = Depends(get_current_user),
):
    """查询后台异步生成任务实时快照或完整终态结果，支持移动端切后台唤醒后无损续接。"""
    payload = generation_hub.get_task_status_payload(task_id, owner_id=current_user.id)
    if payload is None:
        raise HTTPException(status_code=404, detail="任务不存在或已过期")
    return payload


@router.post("/tasks/{task_id}/abort")
def abort_generation_task(
    task_id: str,
    current_user: User = Depends(get_current_user),
):
    task = generation_hub.get_task(task_id)
    if not task or task.owner_id != current_user.id:
        raise HTTPException(status_code=404, detail="任务不存在")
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


# ───────────────────────── Galgame 剧情存档点 / 多世界线分支 ─────────────────────────


class CreateCheckpointRequest(BaseModel):
    title: str = Field(min_length=1, max_length=120)
    note: str = Field(default="", max_length=280)
    upToMessageId: Optional[str] = None


class RestoreCheckpointRequest(BaseModel):
    autoBackup: bool = True


def _serialize_checkpoint(cp: ChatCheckpoint) -> Dict[str, Any]:
    return {
        "id": cp.id,
        "chatId": cp.chat_id,
        "characterId": cp.character_id,
        "title": cp.title,
        "note": cp.note,
        "messageCount": cp.message_count,
        "previewText": cp.preview_text,
        "createdAt": cp.created_at.isoformat() if cp.created_at else "",
    }


def _build_checkpoint_snapshot(
    chat: ChatSession,
    msgs: List[ChatMessageEntity],
) -> tuple[str, str]:
    serialized_msgs = [
        {
            "seq": m.seq,
            "role": m.role,
            "branchesJson": m.branches_json,
            "activeBranchIndex": m.active_branch_index,
            "status": "done" if m.status == "generating" else m.status,
            "statusDataJson": m.status_data_json,
            "metaJson": getattr(m, "meta_json", "") or "{}",
            "voiceDurationSec": m.voice_duration_sec,
        }
        for m in msgs
    ]
    preview = ""
    if msgs:
        last = msgs[-1]
        try:
            branches = json.loads(last.branches_json)
            if isinstance(branches, list) and branches:
                idx = max(0, min(last.active_branch_index, len(branches) - 1))
                preview = str(branches[idx] or "").replace("\n", " ").strip()[:180]
        except Exception:
            preview = ""
    snap = {
        "memoryNote": chat.memory_note or "",
        "mergedSummary": chat.merged_summary or "",
        "mergedCount": int(chat.merged_count or 0),
        "mergedDigest": chat.merged_digest or "",
        "storyStateJson": getattr(chat, "story_state_json", "") or "{}",
        "mvuStateJson": getattr(chat, "mvu_state_json", "") or "{}",
        "memoryDbJson": getattr(chat, "memory_db_json", "") or "{}",
        "agentWorldbookJson": getattr(chat, "agent_worldbook_json", "") or "{}",
        "messages": serialized_msgs,
    }
    return json.dumps(snap, ensure_ascii=False), preview


@router.get("/chats/{chat_id}/checkpoints")
def list_chat_checkpoints(
    chat_id: str,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    chat = db.get(ChatSession, chat_id)
    if not chat or chat.user_id != current_user.id:
        raise HTTPException(status_code=404, detail="会话不存在")
    rows = db.scalars(
        select(ChatCheckpoint)
        .where(
            ChatCheckpoint.chat_id == chat_id,
            ChatCheckpoint.user_id == current_user.id,
        )
        .order_by(ChatCheckpoint.created_at.desc())
        .limit(50)
    ).all()
    return {"checkpoints": [_serialize_checkpoint(cp) for cp in rows]}


@router.post("/chats/{chat_id}/checkpoints")
def create_chat_checkpoint(
    chat_id: str,
    req: CreateCheckpointRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    chat = db.get(ChatSession, chat_id)
    if not chat or chat.user_id != current_user.id:
        raise HTTPException(status_code=404, detail="会话不存在")

    msgs = list(
        db.scalars(
            select(ChatMessageEntity)
            .where(ChatMessageEntity.chat_id == chat_id)
            .order_by(ChatMessageEntity.seq.asc())
        ).all()
    )
    if req.upToMessageId:
        cutoff = next((i for i, m in enumerate(msgs) if m.id == req.upToMessageId), None)
        if cutoff is None:
            raise HTTPException(status_code=404, detail="指定的楼层消息不存在")
        msgs = msgs[: cutoff + 1]

    snap_json, preview = _build_checkpoint_snapshot(chat, msgs)
    cp = ChatCheckpoint(
        chat_id=chat.id,
        user_id=current_user.id,
        character_id=chat.character_id,
        title=req.title.strip(),
        note=req.note.strip(),
        message_count=len(msgs),
        preview_text=preview,
        snapshot_json=snap_json,
    )
    db.add(cp)
    db.commit()
    db.refresh(cp)
    return {"checkpoint": _serialize_checkpoint(cp)}


@router.post("/chats/{chat_id}/checkpoints/{checkpoint_id}/restore")
def restore_chat_checkpoint(
    chat_id: str,
    checkpoint_id: str,
    req: RestoreCheckpointRequest = RestoreCheckpointRequest(),
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """读取指定剧情存档切换世界线；默认读档前先自动备份当前进度，永不丢原剧情。"""
    chat = db.get(ChatSession, chat_id)
    if not chat or chat.user_id != current_user.id:
        raise HTTPException(status_code=404, detail="会话不存在")
    cp = db.get(ChatCheckpoint, checkpoint_id)
    if not cp or cp.chat_id != chat_id or cp.user_id != current_user.id:
        raise HTTPException(status_code=404, detail="剧情存档不存在")

    try:
        snap = json.loads(cp.snapshot_json or "{}")
    except Exception as exc:
        raise HTTPException(status_code=500, detail="存档数据损坏无法读取") from exc

    cur_msgs = list(
        db.scalars(
            select(ChatMessageEntity)
            .where(ChatMessageEntity.chat_id == chat_id)
            .order_by(ChatMessageEntity.seq.asc())
        ).all()
    )
    backup_cp = None
    if req.autoBackup and cur_msgs:
        bk_json, bk_preview = _build_checkpoint_snapshot(chat, cur_msgs)
        stamp = datetime.now(timezone.utc).strftime("%m-%d %H:%M")
        backup_cp = ChatCheckpoint(
            chat_id=chat.id,
            user_id=current_user.id,
            character_id=chat.character_id,
            title=f"读档前自动备份 ({stamp})",
            note=f"切回「{cp.title}」前自动留档",
            message_count=len(cur_msgs),
            preview_text=bk_preview,
            snapshot_json=bk_json,
        )
        db.add(backup_cp)

    generation_hub.abort_tasks_for_chat(chat_id)
    generation_hub.forget_payload(chat_id)
    db.execute(delete(ChatMessageEntity).where(ChatMessageEntity.chat_id == chat_id))
    db.execute(delete(ChatRequestReceipt).where(ChatRequestReceipt.chat_id == chat_id))
    db.execute(delete(ArchivedMemoryBlock).where(ArchivedMemoryBlock.chat_id == chat_id))

    restored_entities: List[ChatMessageEntity] = []
    for idx, item in enumerate(snap.get("messages") or [], start=1):
        entity = ChatMessageEntity(
            chat_id=chat_id,
            seq=int(item.get("seq") or idx),
            role=str(item.get("role") or "assistant"),
            branches_json=str(item.get("branchesJson") or '[""]'),
            active_branch_index=int(item.get("activeBranchIndex") or 0),
            status=str(item.get("status") or "done"),
            status_data_json=str(item.get("statusDataJson") or ""),
            meta_json=str(item.get("metaJson") or "{}"),
            voice_duration_sec=item.get("voiceDurationSec"),
        )
        db.add(entity)
        restored_entities.append(entity)

    chat.memory_note = str(snap.get("memoryNote") or "")
    chat.merged_summary = str(snap.get("mergedSummary") or "")
    chat.merged_count = int(snap.get("mergedCount") or 0)
    chat.merged_digest = str(snap.get("mergedDigest") or "")
    if "storyStateJson" in snap:
        chat.story_state_json = str(snap.get("storyStateJson") or "{}")
    if "mvuStateJson" in snap:
        chat.mvu_state_json = str(snap.get("mvuStateJson") or "{}")
    if "memoryDbJson" in snap:
        chat.memory_db_json = str(snap.get("memoryDbJson") or "{}")
    if "agentWorldbookJson" in snap:
        chat.agent_worldbook_json = str(snap.get("agentWorldbookJson") or "{}")
    restored_max_seq = max((int(e.seq or 0) for e in restored_entities), default=0)
    rollback_memory_entries_after_seq(db, chat_id, get_active_worldline_id(chat), restored_max_seq)
    chat.memory_version = int(chat.memory_version or 0) + 1
    chat.updated_at = datetime.now(timezone.utc)
    db.flush()
    # 同步刷新当前活跃世界线的快照，避免读档后世界线导出或切换看到读档前的旧消息
    try:
        from ..engine.story_studio import normalize_worldlines_store

        wl_store = normalize_worldlines_store(chat.worldlines_json)
        active_wl = next(
            (w for w in wl_store["worldlines"] if w["id"] == wl_store["activeWorldlineId"]),
            None,
        )
        if active_wl is not None:
            active_wl["messageCount"] = len(restored_entities)
            active_wl["snapshotMessages"] = [
                {
                    "id": e.id,
                    "seq": e.seq,
                    "role": e.role,
                    "branches": json.loads(e.branches_json or '[""]'),
                    "activeBranchIndex": int(e.active_branch_index or 0),
                    "status": "done",
                    "statusDataJson": e.status_data_json or "",
                    "metaJson": getattr(e, "meta_json", "") or "{}",
                    "voiceDurationSec": e.voice_duration_sec,
                }
                for e in restored_entities
            ]
            chat.worldlines_json = json.dumps(wl_store, ensure_ascii=False)
    except Exception:
        pass
    db.commit()
    for e in restored_entities:
        db.refresh(e)
    if backup_cp is not None:
        db.refresh(backup_cp)

    return {
        "ok": True,
        "checkpoint": _serialize_checkpoint(cp),
        "autoBackup": _serialize_checkpoint(backup_cp) if backup_cp else None,
        "messages": [_serialize_message(e) for e in restored_entities],
    }


@router.delete("/chats/{chat_id}/checkpoints/{checkpoint_id}")
def delete_chat_checkpoint(
    chat_id: str,
    checkpoint_id: str,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    cp = db.get(ChatCheckpoint, checkpoint_id)
    if not cp or cp.chat_id != chat_id or cp.user_id != current_user.id:
        raise HTTPException(status_code=404, detail="剧情存档不存在")
    db.delete(cp)
    db.commit()
    return {"ok": True}


# ───────────────────────── 多开场白同步 & 卡文灵感助手 ─────────────────────────


@router.post("/chats/{chat_id}/sync-greetings")
def sync_chat_opening_greetings(
    chat_id: str,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """将角色当前主开场白与全部 alternate_greetings 同步到首楼分支列表。"""
    session = db.get(ChatSession, chat_id)
    if not session or session.user_id != current_user.id:
        raise HTTPException(status_code=404, detail="会话不存在")
    character = db.get(Character, session.character_id)
    if not character:
        raise HTTPException(status_code=404, detail="角色不存在")
    first_msg = db.scalar(
        select(ChatMessageEntity)
        .where(ChatMessageEntity.chat_id == chat_id)
        .order_by(ChatMessageEntity.seq.asc())
        .limit(1)
    )
    if not first_msg or first_msg.role != "assistant":
        raise HTTPException(status_code=400, detail="当前会话没有可同步的角色开场白首楼")
    opening_name, opening_persona, _ = _player_identity(db, current_user, session)
    desired = _build_opening_branches(character, opening_name, opening_persona, user=current_user)
    first_msg.branches_json = json.dumps(desired, ensure_ascii=False)
    if first_msg.active_branch_index >= len(desired):
        first_msg.active_branch_index = 0
    session.memory_version = int(session.memory_version or 0) + 1
    session.updated_at = datetime.now(timezone.utc)
    db.commit()
    db.refresh(first_msg)
    return {"ok": True, "message": _serialize_message(first_msg)}


def _build_fallback_suggestions(char_name: str, location: str, last_ai_text: str) -> List[Dict[str, str]]:
    clean_loc = (location or "酒馆里").strip()
    short_hint = (last_ai_text or "").strip().replace("\n", " ")[:40]
    return [
        {
            "style": "温柔互动",
            "text": f"*轻轻靠近一步，放柔了声音看向{char_name}。* 「别一个人扛着了，先坐下来歇一会儿，把刚才没说完的话慢慢告诉我吧。」",
        },
        {
            "style": "推进剧情",
            "text": f"*目光扫过{clean_loc}周围的动静，压低嗓音问道。* 「刚才那件事绝对没那么简单——{char_name}，你是不是还有什么线索没告诉我？」",
        },
        {
            "style": "整活反差",
            "text": (
                f"*忽然一本正经地打量起{char_name}，嘴角藏不住笑意。* "
                f"「等等，你刚才那句话我可记小本本上了——现在坦白从宽，请客还是给我个惊喜？」"
                if not short_hint
                else f"*眨了眨眼，故意顺着{char_name}的话头调侃起来。* 「听起来很有故事嘛，那我可要搬好小板凳细听了，不许敷衍我哦。」"
            ),
        },
    ]


class ReplySuggestionRequest(BaseModel):
    useFallbackOnly: bool = False


@router.post("/chats/{chat_id}/suggestions")
async def generate_reply_suggestions(
    chat_id: str,
    req: ReplySuggestionRequest = ReplySuggestionRequest(),
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """卡文灵感助手：根据最近剧情生成 3 条不同风格（温柔互动 / 推进剧情 / 整活反差）的玩家回复建议。"""
    session = db.get(ChatSession, chat_id)
    if not session or session.user_id != current_user.id:
        raise HTTPException(status_code=404, detail="会话不存在")
    character = db.get(Character, session.character_id)
    if not character:
        raise HTTPException(status_code=404, detail="角色不存在")

    recent_msgs = list(
        reversed(
            db.scalars(
                select(ChatMessageEntity)
                .where(ChatMessageEntity.chat_id == chat_id)
                .order_by(ChatMessageEntity.seq.desc())
                .limit(6)
            ).all()
        )
    )
    excerpt_lines: List[str] = []
    last_ai = ""
    for m in recent_msgs:
        ser = _serialize_message(m)
        txt = (ser["branches"][ser["activeBranchIndex"]] or "").strip()
        if not txt:
            continue
        clean, _ = extract_clean_reply_and_status(txt)
        clean = (clean or txt).strip()[:400]
        speaker = character.name if m.role == "assistant" else "玩家"
        excerpt_lines.append(f"{speaker}: {clean}")
        if m.role == "assistant":
            last_ai = clean

    fallback = _build_fallback_suggestions(
        character.name, character.initial_location, last_ai
    )
    if req.useFallbackOnly:
        return {"source": "fallback", "suggestions": fallback}

    budget = _resolve_context_budget(db, current_user, session)
    has_oauth_plan = bool(chatgpt_plan.for_user(current_user) or gemini_plan.for_user(current_user))
    official_model = None if has_oauth_plan else budget.get("officialModel")
    has_custom = bool(
        (getattr(current_user, "custom_llm_base_url", "") or "").strip()
        and (getattr(current_user, "custom_llm_api_key", "") or "").strip()
    )
    # 若既没有可用官方模型（或余额为 0 且需付费）又没有个人配置与服务端订阅，直接秒返本地灵感
    if official_model is not None:
        try:
            check_user_daily_spend_limit(db, current_user)
        except ValueError:
            return {"source": "fallback", "suggestions": fallback}
        has_price = (
            float(official_model.input_price_per_m or 0) > 0
            or float(official_model.output_price_per_m or 0) > 0
        )
        if has_price and float(current_user.wallet_balance or 0.0) <= 0.0:
            return {"source": "fallback", "suggestions": fallback}
    elif not has_custom and not has_oauth_plan:
        return {"source": "fallback", "suggestions": fallback}

    player_name, _, _ = _player_identity(db, current_user, session)
    prompt = [
        {
            "role": "system",
            "content": (
                "你是二次元角色扮演剧情灵感助手。请根据当前对话上下文，站在玩家视角提供 3 条风格各异、可直接发送的中文回复建议"
                "（包含简短动作描写与台词，每条 25~75 字）。\n"
                "严格只输出 JSON 数组，格式为："
                '[{"style":"温柔互动","text":"..."},{"style":"推进剧情","text":"..."},{"style":"整活反差","text":"..."}]'
            ),
        },
        {
            "role": "user",
            "content": (
                f"角色：{character.name}（{character.title}）\n"
                f"玩家名：{player_name}\n"
                f"最近剧情：\n" + ("\n".join(excerpt_lines) or character.opening_message[:300])
            ),
        },
    ]

    user_id = current_user.id
    user_snapshot = SimpleNamespace(
        id=user_id,
        custom_llm_base_url=getattr(current_user, "custom_llm_base_url", "") or "",
        custom_llm_api_key=getattr(current_user, "custom_llm_api_key", "") or "",
        custom_llm_model=getattr(current_user, "custom_llm_model", "") or "",
    )
    model_snapshot = (
        OfficialModelSnapshot.from_model(official_model)
        if official_model is not None
        else None
    )
    request_id = f"sug_{uuid.uuid4().hex[:16]}"
    held = False
    if model_snapshot is not None:
        try:
            held = reserve(db, user_id, request_id, model_snapshot, prompt, 360)
        except ValueError:
            return {"source": "fallback", "suggestions": fallback}
    usage: Dict[str, Any] = {}
    db.close()
    raw = ""
    try:
        async with asyncio.timeout(15):
            raw = "".join(
                [
                    part
                    async for part in stream_llm_completion(
                        prompt,
                        temperature=0.9,
                        sampling={"max_tokens": 360},
                        user=user_snapshot,
                        official_model=model_snapshot,
                        usage_out=usage,
                    )
                ]
            )
        if model_snapshot is not None and raw.strip():
            with SessionLocal() as settle_db:
                fresh_user = settle_db.get(User, user_id)
                if fresh_user is not None:
                    try:
                        generation_hub.charge_official_usage(
                            request_id=request_id,
                            held=held,
                            db=settle_db,
                            user=fresh_user,
                            official_model=model_snapshot,
                            prompt_messages=prompt,
                            raw_completion=raw,
                            usage_out=usage,
                            commit=True,
                        )
                        held = False
                    except ValueError:
                        if held:
                            release_hold(settle_db, user_id, request_id)
                            settle_db.commit()
                            held = False
        elif held:
            with SessionLocal() as rel_db:
                release_hold(rel_db, user_id, request_id)
                rel_db.commit()
                held = False
        start = raw.find("[")
        end = raw.rfind("]")
        if start >= 0 and end > start:
            parsed = json.loads(raw[start : end + 1])
            if isinstance(parsed, list):
                cleaned: List[Dict[str, str]] = []
                for idx, item in enumerate(parsed[:3]):
                    if isinstance(item, dict) and str(item.get("text") or "").strip():
                        default_style = ("温柔互动", "推进剧情", "整活反差")[min(idx, 2)]
                        cleaned.append(
                            {
                                "style": str(item.get("style") or default_style).strip()[:16],
                                "text": str(item.get("text")).strip()[:260],
                            }
                        )
                if cleaned:
                    return {"source": "llm", "suggestions": cleaned}
    except Exception:
        if held:
            try:
                with SessionLocal() as rel_db:
                    release_hold(rel_db, user_id, request_id)
                    rel_db.commit()
            except Exception:
                pass
    return {"source": "fallback", "suggestions": fallback}


class EstimateCostRequest(BaseModel):
    draftText: str = Field(default="", max_length=20000)
    maxOutputTokens: Optional[int] = Field(default=None, ge=64, le=65536)


@router.post("/chats/{chat_id}/estimate")
def estimate_chat_request_cost(
    chat_id: str,
    req: EstimateCostRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """发送前轻量估算本次请求输入 Token 与官方模型费用区间。"""
    session = db.get(ChatSession, chat_id)
    if not session or session.user_id != current_user.id:
        raise HTTPException(status_code=404, detail="会话不存在")
    character = db.get(Character, session.character_id)
    if not character:
        raise HTTPException(status_code=404, detail="角色不存在")
    budget = _resolve_context_budget(db, current_user, session)
    official_model = budget.get("officialModel")
    channel_mode = budget.get("channelMode") or "custom"

    rows = db.scalars(
        select(ChatMessageEntity)
        .where(ChatMessageEntity.chat_id == session.id)
        .order_by(ChatMessageEntity.seq.asc())
    ).all()

    history_tokens = 0
    for row in rows:
        item = _serialize_message(row)
        branch_text = item["branches"][item["activeBranchIndex"]]
        history_tokens += estimate_text_tokens(branch_text) + 4

    persona_tokens = estimate_text_tokens(character.system_persona or "")
    draft_tokens = estimate_text_tokens(req.draftText or "")
    preset_tokens = 240  # 轻量估算预设与系统指令基础开销
    raw_input_tokens = history_tokens + persona_tokens + draft_tokens + preset_tokens
    _, _, preset = _resolve_session_preset(db, current_user, session)
    default_max_out = int((preset.get("sampling") or {}).get("max_tokens") or 2048)
    max_output = int(req.maxOutputTokens or default_max_out)
    input_limit = max(256, _prompt_input_limit(budget, {"sampling": {"max_tokens": max_output}}))
    estimated_input_tokens = min(raw_input_tokens, input_limit)

    wallet_balance = round(float(current_user.wallet_balance or 0.0), 6)
    if channel_mode != "official" or official_model is None:
        label = "订阅直连 · 免费" if channel_mode in ("chatgpt_plan", "gemini_plan") else "自定义节点 · 免费"
        return {
            "isMetered": False,
            "channelMode": channel_mode,
            "modelDisplayName": budget.get("activeModel") or "",
            "modelName": budget.get("activeModel") or "",
            "label": label,
            "estimatedInputTokens": estimated_input_tokens,
            "estimatedMaxOutputTokens": max_output,
            "minCost": 0.0,
            "maxCost": 0.0,
            "reserveAmount": 0.0,
            "walletBalance": wallet_balance,
            "canAfford": True,
        }

    user_discount = float(getattr(current_user, "discount_rate", 1.0) or 1.0)
    cost = estimate_request_cost(
        official_model,
        estimated_input_tokens,
        max_output,
        discount_rate=user_discount,
    )
    return {
        "isMetered": True,
        "channelMode": "official",
        "modelDisplayName": official_model.display_name,
        "modelName": official_model.model_name,
        "label": f"{official_model.display_name}（官方计量）",
        "estimatedInputTokens": estimated_input_tokens,
        "estimatedMaxOutputTokens": max_output,
        "minCost": cost["minCost"],
        "maxCost": cost["maxCost"],
        "reserveAmount": cost["reserveAmount"],
        "walletBalance": wallet_balance,
        "canAfford": wallet_balance >= cost["reserveAmount"],
    }
