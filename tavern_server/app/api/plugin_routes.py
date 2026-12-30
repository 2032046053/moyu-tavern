"""墨屿酒馆第三方插件管理与 SillyTavern 兼容沙盒路由。

安全隔离边界：
- 插件静态包存于独立私有目录（uploads 同级目录 plugins/），不暴露在公共 /uploads/ 路径；
- 所有第三方 JS 仅在客户端隔离沙盒（WebView2 / Android WebView / 同源 iframe）内执行，服务端绝不执行第三方代码；
- 沙盒仅获发单一插件作用域令牌（typ=plugin_sandbox, pid=plugin_id），通过路径隔离 HttpOnly Cookie 下发，
  无法访问钱包、模型 API Key、账号密码、管理员或其它插件接口；
- 远程安装严格校验 HTTPS 公网域名与解析 IP，防止 SSRF 与 Zip-Slip。
"""

from __future__ import annotations

import asyncio
from datetime import datetime, timezone
import hashlib
import html
import json
import mimetypes
from pathlib import Path
import re
import shutil
from types import SimpleNamespace
from typing import Any, Dict, List, Optional
from urllib.parse import quote, urljoin
import uuid

from fastapi import APIRouter, Cookie, Depends, File, Header, HTTPException, Query, Request, UploadFile
from fastapi.responses import HTMLResponse, Response, StreamingResponse
import httpx
from pydantic import BaseModel, ConfigDict, Field
from sqlalchemy import func, or_, select
from sqlalchemy.orm import Session

from ..core.config import get_settings
from ..core.database import SessionLocal, get_db
from ..core.security import (
    create_plugin_sandbox_token,
    decode_plugin_sandbox_token,
    get_current_user,
)
from ..engine.acu_sheets import (
    apply_acu_row_mutation,
    validate_acu_sheets_ddl,
)
from ..engine.memory_vault import (
    append_memory_runtime_log,
    clean_story_text_for_extraction,
    format_memory_entries_for_prompt,
    normalize_memory_db_config,
    serialize_memory_entry,
)
from ..engine.model_context import estimate_messages_tokens
from ..engine.ny_bagu_engine import merge_protected_ny_bagu_stats
from ..engine.plugin_engine import (
    BUILTIN_PLUGIN_TEMPLATES,
    append_plugin_log_entry,
    collect_user_plugin_slash_commands,
    compute_declarative_plugin_hash,
    compute_plugin_dir_hash,
    derive_plugin_tags,
    extract_safe_plugin_zip,
    extract_single_js_plugin,
    extract_tavern_helper_script_plugin,
    has_active_request_overrides,
    is_tavern_helper_script_json,
    make_plugin_slug,
    normalize_plugin_hooks,
    parse_plugin_json_package,
    resolve_remote_install_candidates,
    sanitize_shared_default_settings,
    validate_public_https_url,
)
from ..engine.preset_engine import (
    normalize_prompts,
    normalize_sampling,
    normalize_sandbox_st_prompts,
    serialize_preset_prompts_for_st_sandbox,
)
from ..models.entities import (
    Character,
    ChatMessageEntity,
    ChatSession,
    OfficialModel,
    PromptPreset,
    SharedPluginPackage,
    User,
    UserPlugin,
    UserWorldbookDownload,
    WorldbookPackage,
)
from ..services import chatgpt_plan, gemini_plan
from ..services.memory_service import (
    get_active_worldline_id,
    get_effective_session_acu_sheets,
    load_session_memory_entries,
    set_messages_hidden_by_ids,
    set_messages_hidden_state,
)
from ..services.plugin_sandbox_extras import (
    SANDBOX_LLM_KEY_PREFIX,
    VIRTUAL_ACU_TABLE_NAMES,
    augment_acu_tables_with_native_memory,
    build_full_memory_preface_for_plugin,
    build_native_memory_virtual_worldbook,
    extract_sandbox_token_from_auth,
    fetch_task_hall_tasks,
    import_task_hall_item_to_worldbook,
    is_native_memory_worldbook_name,
    list_sandbox_available_llm_models,
    load_session_native_memory_bundle,
    resolve_sandbox_llm_target,
    sanitize_upstream_error_text,
)
from ..services.llm_client import (
    SAFETY_FINISH_REASONS,
    UpstreamStreamError,
    format_llm_user_error,
    resolve_llm_credentials,
    stream_llm_completion,
)
from ..services.wallet_holds import release_hold, reserve
from ..workers.generation_hub import OfficialModelSnapshot, generation_hub

router = APIRouter(prefix="/api/plugins", tags=["plugins"])

_SANDBOX_COOKIE_NAME = "moyu_plg_stoken"
_MAX_REMOTE_DOWNLOAD_BYTES = 25 * 1024 * 1024
_ESM_DETECTION_CACHE: Dict[tuple, bool] = {}
_REWRITTEN_JS_CACHE: Dict[tuple, bytes] = {}
_ABS_ST_IMPORT_RE = re.compile(
    r"""((?:from|import)\s*\(?\s*['"])/(script\.js|scripts/[^'"]+)(['"])""",
)
_ES_MODULE_SYNTAX_RE = re.compile(
    r"""(?:^|[\r\n;])\s*(?:import\s*(?:\{|\*|\s+[\w$]|['"])|export\s*(?:\{|\*|default\b|const\b|let\b|var\b|function\b|async\s+function\b|class\b))|\bimport\.meta\b""",
)
_PARENT_HOST_PROP_RE = re.compile(
    r"""(?<![.\w$])(?:window\.(?:parent|top)|globalThis\.(?:parent|top)|self\.(?:parent|top))(?=\s*[.\[])""",
)
_BARE_PARENT_ST_RE = re.compile(
    r"""(?<![.\w$])parent\.(document|SillyTavern|TavernHelper|\$|jQuery|toastr|fetch|localStorage|sessionStorage|addEventListener|removeEventListener|dispatchEvent|getComputedStyle|MutationObserver|location|innerWidth|innerHeight)""",
)


class InstallPluginUrlRequest(BaseModel):
    url: str = Field(min_length=8, max_length=1024)


class ImportPluginSettingsRequest(BaseModel):
    rawJson: Optional[str] = None
    settings: Optional[Dict[str, Any]] = None
    merge: bool = True


class SandboxPresetUpdateRequest(BaseModel):
    name: Optional[str] = None
    characterId: str = ""
    sampling: Optional[Dict[str, Any]] = None
    settings: Optional[Dict[str, Any]] = None
    prompts: Optional[List[Dict[str, Any]]] = None
    prompt_order: Optional[List[Dict[str, Any]]] = None
    extensions: Optional[Dict[str, Any]] = None


class SandboxPresetCreateRequest(BaseModel):
    name: str = Field(min_length=1, max_length=100)
    description: str = ""
    sampling: Optional[Dict[str, Any]] = None
    settings: Optional[Dict[str, Any]] = None
    prompts: Optional[List[Dict[str, Any]]] = None
    prompt_order: Optional[List[Dict[str, Any]]] = None
    extensions: Optional[Dict[str, Any]] = None


class SandboxPresetSelectRequest(BaseModel):
    characterId: str = ""


class SandboxWorldbookWriteRequest(BaseModel):
    name: str = Field(min_length=1, max_length=160)
    entries: Optional[List[Dict[str, Any]]] = None
    stEntries: Optional[Dict[str, Any]] = None


class SandboxChatMessagesPatchRequest(BaseModel):
    characterId: str = Field(min_length=1, max_length=64)
    updates: List[Dict[str, Any]] = Field(default_factory=list)


class SandboxHideRangeRequest(BaseModel):
    characterId: str = Field(min_length=1, max_length=64)
    start: int = Field(default=0, ge=0)
    end: int = Field(default=0, ge=0)
    unhide: bool = False
    messageIds: Optional[List[str]] = None


class SandboxAcuRowRequest(BaseModel):
    characterId: str = Field(min_length=1, max_length=64)
    op: str = Field(default="insert")  # insert | update | delete
    tableName: str = Field(min_length=1, max_length=120)
    rowIndex: Optional[int] = Field(default=None, ge=1)
    data: Optional[Any] = None
    skipNotify: bool = False


class InstallPluginTemplateRequest(BaseModel):
    templateId: str = Field(min_length=1, max_length=80)


class UpdatePluginRequest(BaseModel):
    isEnabled: Optional[bool] = None
    loadOrder: Optional[int] = Field(default=None, ge=0, le=9999)
    name: Optional[str] = Field(default=None, min_length=1, max_length=160)
    settings: Optional[Dict[str, Any]] = None
    hooks: Optional[Dict[str, Any]] = None
    clearLogs: bool = False


class SandboxStateSyncRequest(BaseModel):
    settings: Optional[Dict[str, Any]] = None
    hooks: Optional[Dict[str, Any]] = None
    mergeHooks: bool = True
    logMessage: Optional[str] = None
    logLevel: str = "info"
    logStage: str = "sandbox"


class SandboxGenerateRawRequest(BaseModel):
    model_config = ConfigDict(extra="allow")

    messages: Optional[List[Dict[str, Any]]] = None
    prompt: Optional[Any] = None
    systemPrompt: Optional[str] = None
    system_prompt: Optional[str] = None
    prefill: Optional[str] = None
    temperature: Optional[Any] = None
    maxTokens: Optional[Any] = None
    max_tokens: Optional[Any] = None
    responseLength: Optional[Any] = None
    response_length: Optional[Any] = None
    topP: Optional[Any] = None
    top_p: Optional[Any] = None
    jsonSchema: Optional[Dict[str, Any]] = None
    json_schema: Optional[Dict[str, Any]] = None
    responseFormat: Optional[Dict[str, Any]] = None
    response_format: Optional[Dict[str, Any]] = None
    characterId: str = ""
    includeHistory: bool = False
    stripThinking: bool = True
    compactHistory: bool = True
    maxContextTokens: Optional[Any] = None
    model: Optional[str] = None


class SandboxOpenAIChatRequest(BaseModel):
    model_config = ConfigDict(extra="allow")

    model: Optional[str] = None
    messages: List[Dict[str, Any]] = Field(default_factory=list)
    temperature: Optional[Any] = None
    max_tokens: Optional[Any] = None
    max_completion_tokens: Optional[Any] = None
    top_p: Optional[Any] = None
    stream: bool = False


class TaskHallImportWorldbookRequest(BaseModel):
    title: str = Field(min_length=1, max_length=160)
    category: str = Field(default="任务规则", max_length=64)
    content: str = Field(min_length=1, max_length=120000)
    characterId: str = Field(default="", max_length=64)
    worldbookTitle: str = Field(default="任务大厅规则库", max_length=120)


def _coerce_opt_float(val: Any) -> Optional[float]:
    if val is None or isinstance(val, bool):
        return None
    if isinstance(val, (int, float)):
        return float(val)
    s = str(val).strip()
    if not s or s.lower() in ("null", "none", "undefined", "nan"):
        return None
    try:
        return float(s)
    except (TypeError, ValueError):
        return None


def _coerce_opt_int(val: Any) -> Optional[int]:
    f = _coerce_opt_float(val)
    if f is None:
        return None
    try:
        return int(f)
    except (TypeError, ValueError, OverflowError):
        return None


_THINK_BLOCK_RE = re.compile(
    r"<(think|thinking|thought|reasoning)\b[^>]*>[\s\S]*?</\1>\s*",
    re.IGNORECASE,
)
_UNCLOSED_THINK_RE = re.compile(
    r"<(?:think|thinking|thought|reasoning)\b[^>]*>[\s\S]*$",
    re.IGNORECASE,
)


def _strip_thinking_tags(raw: str) -> str:
    """与 SillyTavern 原生 generateRaw 保持一致：剥离推理链 <think>/<thinking>/<thought>/<reasoning> 标签，仅保留纯模型正文。"""
    text = str(raw or "")
    low = text.lower()
    if not text or (
        "<think" not in low
        and "<thought" not in low
        and "<reasoning" not in low
    ):
        return text
    cleaned = _THINK_BLOCK_RE.sub("", text)
    c_low = cleaned.lower()
    if "<think" in c_low or "<thought" in c_low or "<reasoning" in c_low:
        before = _UNCLOSED_THINK_RE.sub("", cleaned).strip()
        if before:
            cleaned = before
    return cleaned.strip() if cleaned.strip() else text.strip()


def _format_sandbox_llm_error(exc: Exception, *, is_official: bool = False) -> str:
    """将上游超时、HTTP 状态码 JSON 错误或网络异常转换为脱敏且简洁可读的中文提示（绝不泄露中转站 URL 或密钥）。"""
    return format_llm_user_error(exc, is_official=is_official)[:360]


def _resolve_sandbox_main_connection(
    db: Session,
    user: User,
) -> tuple[str, str, Optional[OfficialModelSnapshot]]:
    """解析用户当前酒馆主连接（与主聊天路由保持一致，支持服务端订阅 / 官方模型含默认回退 / 自定义接口）。"""
    cg = chatgpt_plan.for_user(user)
    if cg:
        return "chatgpt_plan", str(getattr(cg, "model", "") or "ChatGPT 订阅"), None
    gm = gemini_plan.for_user(user)
    if gm:
        return "gemini_plan", str(getattr(gm, "model", "") or "Gemini 订阅"), None
    if (user.llm_channel_mode or "").strip().lower() == "official":
        om: Optional[OfficialModel] = None
        if user.official_model_id:
            cand = db.get(OfficialModel, user.official_model_id)
            if cand is not None and bool(getattr(cand, "is_enabled", True)):
                om = cand
        if om is None:
            # 与主聊天路由一致：若用户处于官方渠道但尚未手动保存默认模型或原模型已下架，自动回退首个已启用的官方模型
            candidates = db.scalars(
                select(OfficialModel)
                .where(OfficialModel.is_enabled.is_(True))
                .order_by(OfficialModel.sort_order.asc(), OfficialModel.id.asc())
            ).all()
            for cand in candidates:
                if OfficialModelSnapshot.from_model(cand).has_api_key:
                    om = cand
                    break
        if om is not None:
            snap = OfficialModelSnapshot.from_model(om)
            if snap.has_api_key:
                return "official", (om.display_name or om.model_name or "官方模型"), snap
        return "none", "官方模型暂不可用", None
    base_url, api_key, custom_model = resolve_llm_credentials(user)
    if api_key and base_url:
        return "custom", (custom_model or "自定义模型"), None
    return "none", (custom_model or "未配置模型"), None


def _coerce_message_content(raw_content: Any) -> str:
    if isinstance(raw_content, str):
        return raw_content
    if isinstance(raw_content, list):
        parts: List[str] = []
        for item in raw_content:
            if isinstance(item, str):
                parts.append(item)
            elif isinstance(item, dict):
                txt = item.get("text") or item.get("content")
                if isinstance(txt, str) and txt:
                    parts.append(txt)
        return "\n".join(parts)
    if raw_content is None:
        return ""
    return str(raw_content)


def _normalize_sandbox_generate_messages(
    req: SandboxGenerateRawRequest,
    db: Session,
    user: User,
) -> List[Dict[str, str]]:
    """将 SillyTavern generateRaw / generateQuietPrompt / OpenAI messages 统一规整为标准对话列表。"""
    parsed: List[Dict[str, str]] = []

    raw_list: Optional[List[Any]] = None
    if isinstance(req.messages, list) and req.messages:
        raw_list = req.messages
    elif isinstance(req.prompt, list) and req.prompt:
        raw_list = req.prompt

    if raw_list is not None:
        for item in raw_list:
            if isinstance(item, str):
                txt = item.strip()
                if txt:
                    parsed.append({"role": "user", "content": txt})
                continue
            if not isinstance(item, dict):
                continue
            role = str(item.get("role") or "user").strip().lower()
            if role not in ("system", "user", "assistant"):
                role = "system" if role == "developer" else "user"
            content = _coerce_message_content(item.get("content")).strip()
            if content:
                parsed.append({"role": role, "content": content})

    if isinstance(req.prompt, str) and req.prompt.strip():
        prompt_text = req.prompt.strip()
        if not parsed or parsed[-1].get("content") != prompt_text:
            parsed.append({"role": "user", "content": prompt_text})

    # 若调用方请求包含当前会话上下文（例如 generateQuietPrompt / 导演插件），自动插入当前角色近期未隐藏历史 + 记忆摘要
    if req.includeHistory and req.characterId.strip():
        ch = db.get(Character, req.characterId.strip())
        if ch is not None and (ch.is_official or ch.owner_id == user.id):
            sess = db.scalar(
                select(ChatSession).where(
                    ChatSession.user_id == user.id,
                    ChatSession.character_id == ch.id,
                )
            )
            history_msgs: List[Dict[str, str]] = []
            vault_preface = ""
            if sess is not None:
                mdb_cfg = normalize_memory_db_config(getattr(sess, "memory_db_json", "{}"))
                keep_hist_limit = (
                    int(mdb_cfg["compactKeepRecentMessages"])
                    if mdb_cfg.get("compactContextEnabled")
                    else 24
                )
                rows = db.scalars(
                    select(ChatMessageEntity)
                    .where(ChatMessageEntity.chat_id == sess.id)
                    .order_by(ChatMessageEntity.seq.desc())
                    .limit(max(24, keep_hist_limit * 2))
                ).all()
                visible_rows = []
                for row in reversed(rows):
                    try:
                        meta = json.loads(getattr(row, "meta_json", "{}") or "{}")
                        if isinstance(meta, dict) and meta.get("is_hidden"):
                            continue
                    except Exception:
                        pass
                    visible_rows.append(row)
                if len(visible_rows) > keep_hist_limit:
                    visible_rows = visible_rows[-keep_hist_limit:]
                for row in visible_rows:
                    try:
                        branches = json.loads(row.branches_json or '[""]')
                        if not isinstance(branches, list) or not branches:
                            branches = [""]
                        idx = max(0, min(int(row.active_branch_index or 0), len(branches) - 1))
                        txt = str(branches[idx] or "").strip()
                    except Exception:
                        txt = ""
                    if req.compactHistory:
                        txt = clean_story_text_for_extraction(txt)
                    if not txt or txt == "（已中断生成）":
                        continue
                    history_msgs.append(
                        {
                            "role": "user" if row.role == "user" else "assistant",
                            "content": txt[:3200],
                        }
                    )
                # 当存在已隐藏旧楼层或结构化记忆库时，把全量原生记忆库编年史（AM0001..AMxxxx）+ 长期写作约定前置喂给插件避免失忆
                native_bundle = load_session_native_memory_bundle(db, user, character_id=ch.id)
                if native_bundle.get("hasData"):
                    vault_preface = build_full_memory_preface_for_plugin(
                        native_bundle,
                        max_chars=36000,
                    )
                else:
                    wl_id = get_active_worldline_id(sess)
                    v_entries = [
                        serialize_memory_entry(r)
                        for r in load_session_memory_entries(db, sess.id, wl_id)
                    ]
                    vault_preface = format_memory_entries_for_prompt(
                        v_entries,
                        macro_summary=mdb_cfg.get("macroSummary", ""),
                        mode_label="压缩记忆前情",
                    )
            if history_msgs or vault_preface:
                sys_head = [m for m in parsed if m["role"] == "system"]
                non_sys = [m for m in parsed if m["role"] != "system"]
                preface_list = [{"role": "system", "content": vault_preface[:36000]}] if vault_preface else []
                parsed = [*sys_head, *preface_list, *history_msgs, *non_sys]

    sys_prompt = str(req.systemPrompt or req.system_prompt or "").strip()
    if sys_prompt:
        if not parsed or parsed[0].get("role") != "system" or parsed[0].get("content") != sys_prompt:
            parsed.insert(0, {"role": "system", "content": sys_prompt})

    schema_obj = req.jsonSchema or req.json_schema
    if not schema_obj and isinstance(req.responseFormat or req.response_format, dict):
        rf = req.responseFormat or req.response_format or {}
        if isinstance(rf.get("json_schema"), dict):
            schema_obj = rf["json_schema"]
    if isinstance(schema_obj, dict) and schema_obj:
        try:
            schema_hint = (
                "请严格只输出符合以下 JSON Schema 的合法 JSON，不要附带额外解释：\n"
                + json.dumps(schema_obj, ensure_ascii=False)[:8000]
            )
            if parsed and parsed[0]["role"] == "system":
                if "JSON Schema" not in parsed[0]["content"]:
                    parsed[0]["content"] = f"{parsed[0]['content']}\n\n{schema_hint}"
            else:
                parsed.insert(0, {"role": "system", "content": schema_hint})
        except Exception:
            pass

    if not parsed:
        raise HTTPException(status_code=400, detail="缺少有效的提示词内容")

    # 保护总字符与 Token 规模上限（支持导演插件自定义 maxContextTokens 主动压缩上下文）
    max_ctx_tokens = _coerce_opt_int(req.maxContextTokens)
    max_total_chars = 240_000
    if max_ctx_tokens is not None and max_ctx_tokens >= 1024:
        max_total_chars = min(max_total_chars, max(2000, int(max_ctx_tokens * 2.0)))
    total_chars = sum(len(m["content"]) for m in parsed)
    if total_chars > max_total_chars:
        kept: List[Dict[str, str]] = []
        remaining = max_total_chars
        # 优先保留首条 system 与末尾最近消息
        if parsed[0]["role"] == "system":
            head_txt = parsed[0]["content"][: min(len(parsed[0]["content"]), 40_000)]
            kept.append({"role": "system", "content": head_txt})
            remaining -= len(head_txt)
            tail_pool = parsed[1:]
        else:
            tail_pool = parsed
        tail_kept: List[Dict[str, str]] = []
        for item in reversed(tail_pool):
            if remaining <= 0:
                break
            c = item["content"]
            if len(c) > remaining:
                c = c[-remaining:]
            tail_kept.append({"role": item["role"], "content": c})
            remaining -= len(c)
        tail_kept.reverse()
        parsed = [*kept, *tail_kept]

    return parsed


def _plugins_root_dir() -> Path:
    """私有插件存储根目录（位于 upload_dir 同级 plugins/，绝不挂载到公共 /uploads）。"""
    upload_dir = Path(get_settings().upload_dir).resolve()
    root = upload_dir.parent / "plugins"
    root.mkdir(parents=True, exist_ok=True)
    return root


def _plugin_storage_path(plugin: UserPlugin) -> Optional[Path]:
    return _resolve_rel_storage_path(plugin.storage_dir)


def _resolve_rel_storage_path(storage_dir: str) -> Optional[Path]:
    rel = (storage_dir or "").strip().replace("\\", "/").lstrip("/")
    if not rel or ".." in Path(rel).parts:
        return None
    root = _plugins_root_dir().resolve()
    target = (root / rel).resolve()
    if not target.is_relative_to(root):
        return None
    return target


def _new_plugin_staging_dir() -> Path:
    staging = _plugins_root_dir() / "_staging" / f"stg_{uuid.uuid4().hex[:16]}"
    staging.mkdir(parents=True, exist_ok=True)
    return staging


def _commit_staging_dir_to_cas_blob(staging_dir: Path) -> tuple[str, str, bool]:
    """将解压好的临时插件目录按 64 位 SHA-256 原子提交至共享只读 CAS 目录 blobs/<sha256>/。
    返回 (rel_storage_dir, content_hash, deduplicated)。
    """
    digest = compute_plugin_dir_hash(staging_dir, full=True)
    if not digest:
        shutil.rmtree(staging_dir, ignore_errors=True)
        return "", "", False
    rel_dir = f"blobs/{digest}"
    target_blob = _plugins_root_dir() / rel_dir
    if target_blob.is_dir():
        shutil.rmtree(staging_dir, ignore_errors=True)
        return rel_dir, digest, True
    target_blob.parent.mkdir(parents=True, exist_ok=True)
    try:
        shutil.move(str(staging_dir), str(target_blob))
        return rel_dir, digest, False
    except Exception:
        shutil.rmtree(staging_dir, ignore_errors=True)
        if target_blob.is_dir():
            return rel_dir, digest, True
        raise


def _cleanup_plugin_storage_if_unreferenced(db: Session, rel_dir: str) -> None:
    """仅当没有任何用户插件或共享插件库条目引用该存储目录时，才安全回收磁盘文件。"""
    clean = (rel_dir or "").strip().replace("\\", "/").lstrip("/")
    if not clean:
        return
    user_refs = int(
        db.scalar(
            select(func.count(UserPlugin.id)).where(UserPlugin.storage_dir == clean)
        )
        or 0
    )
    if user_refs > 0:
        return
    shared_refs = int(
        db.scalar(
            select(func.count(SharedPluginPackage.id)).where(
                SharedPluginPackage.storage_dir == clean
            )
        )
        or 0
    )
    if shared_refs > 0:
        return
    target = _resolve_rel_storage_path(clean)
    if target is not None and target.exists():
        shutil.rmtree(target, ignore_errors=True)


def _register_shared_library_package(
    db: Session,
    *,
    parsed: Dict[str, Any],
    uploader: Optional[User],
    storage_dir: str,
    content_hash: str,
    source_type: str,
    source_url: str = "",
) -> tuple[Optional[SharedPluginPackage], bool]:
    """将用户上传/导入的非备份插件按 content_hash 自动去重收录到云端共享插件库。
    返回 (shared_pkg, deduplicated)。
    """
    if (
        not content_hash
        or source_type == "builtin_template"
        or parsed.get("is_settings_backup")
    ):
        return None, False
    manifest = parsed.get("manifest") if isinstance(parsed.get("manifest"), dict) else {}
    if manifest.get("_isSettingsBackup") is True or manifest.get("type") == "settings_backup":
        return None, False

    existing = db.scalar(
        select(SharedPluginPackage).where(
            SharedPluginPackage.content_hash == content_hash
        )
    )
    if existing is not None:
        existing.installs_count = int(existing.installs_count or 0) + 1
        if storage_dir and not existing.storage_dir:
            existing.storage_dir = storage_dir
        existing.is_published = True
        existing.updated_at = datetime.now(timezone.utc)
        return existing, True

    hooks_norm = normalize_plugin_hooks(parsed.get("hooks") or {})
    clean_default_settings = sanitize_shared_default_settings(parsed.get("settings") or {})
    tags = derive_plugin_tags(
        runtime_type=str(parsed.get("runtime_type") or "declarative"),
        manifest=manifest,
        hooks=hooks_norm,
        entry_js=str(parsed.get("entry_js") or ""),
    )
    pkg = SharedPluginPackage(
        content_hash=content_hash,
        slug=str(parsed.get("slug") or "plugin")[:96],
        name=str(parsed.get("name") or "社区插件")[:160],
        version=str(parsed.get("version") or "1.0.0")[:40],
        author=str(parsed.get("author") or "第三方作者")[:120],
        description=str(parsed.get("description") or "")[:1000],
        home_page=str(parsed.get("home_page") or source_url or "")[:512],
        source_type=source_type[:24],
        source_url=(source_url or "")[:512],
        runtime_type=str(parsed.get("runtime_type") or "declarative")[:24],
        manifest_json=json.dumps(manifest, ensure_ascii=False),
        entry_js=str(parsed.get("entry_js") or "")[:256],
        entry_css=str(parsed.get("entry_css") or "")[:256],
        storage_dir=storage_dir,
        default_settings_json=json.dumps(clean_default_settings, ensure_ascii=False),
        default_hooks_json=json.dumps(hooks_norm, ensure_ascii=False),
        tags_json=json.dumps(tags, ensure_ascii=False),
        uploader_id=uploader.id if uploader is not None else None,
        uploader_name=((uploader.nickname if uploader else "") or "社区旅伴")[:80],
        installs_count=1,
        is_official=False,
        is_published=True,
    )
    db.add(pkg)
    db.flush()
    return pkg, False


def _backfill_existing_user_plugins_to_library(db: Session) -> None:
    """自动将存量旧路径（<user_id>/<plugin_id>）已上传第三方插件归并至 blobs/<sha256> 并去重入库。"""
    legacy_rows = db.scalars(
        select(UserPlugin)
        .where(
            UserPlugin.shared_package_id == "",
            UserPlugin.source_type != "builtin_template",
        )
        .order_by(UserPlugin.created_at.asc())
        .limit(80)
    ).all()
    if not legacy_rows:
        return

    changed = False
    old_dirs_to_check: List[str] = []
    for plg in legacy_rows:
        try:
            manifest = json.loads(plg.manifest_json or "{}")
            if not isinstance(manifest, dict):
                manifest = {}
        except Exception:
            manifest = {}
        if manifest.get("_isSettingsBackup") is True or manifest.get("type") == "settings_backup":
            continue
        try:
            hooks_obj = normalize_plugin_hooks(json.loads(plg.hooks_json or "{}"))
        except Exception:
            hooks_obj = normalize_plugin_hooks({})
        try:
            settings_obj = json.loads(plg.settings_json or "{}")
            if not isinstance(settings_obj, dict):
                settings_obj = {}
        except Exception:
            settings_obj = {}

        storage_dir = (plg.storage_dir or "").strip()
        content_hash = (plg.content_hash or "").strip()
        if storage_dir:
            src_path = _resolve_rel_storage_path(storage_dir)
            if src_path is None or not src_path.is_dir():
                continue
            digest = compute_plugin_dir_hash(src_path, full=True)
            if not digest:
                continue
            content_hash = digest
            blob_rel = f"blobs/{digest}"
            blob_path = _plugins_root_dir() / blob_rel
            if not blob_path.is_dir():
                blob_path.parent.mkdir(parents=True, exist_ok=True)
                shutil.copytree(src_path, blob_path, dirs_exist_ok=True)
            if storage_dir != blob_rel:
                old_dirs_to_check.append(storage_dir)
            storage_dir = blob_rel
        else:
            content_hash = compute_declarative_plugin_hash(
                runtime_type=plg.runtime_type or "declarative",
                hooks=hooks_obj,
                manifest=manifest,
            )

        uploader = db.get(User, plg.user_id)
        parsed_stub = {
            "slug": plg.slug,
            "name": plg.name,
            "version": plg.version,
            "author": plg.author,
            "description": plg.description,
            "home_page": plg.home_page,
            "runtime_type": plg.runtime_type,
            "manifest": manifest,
            "entry_js": plg.entry_js,
            "entry_css": plg.entry_css,
            "hooks": hooks_obj,
            "settings": settings_obj,
            "is_settings_backup": False,
        }
        pkg, _ = _register_shared_library_package(
            db,
            parsed=parsed_stub,
            uploader=uploader,
            storage_dir=storage_dir,
            content_hash=content_hash,
            source_type=plg.source_type or "zip",
            source_url=plg.source_url or "",
        )
        if pkg is not None:
            plg.storage_dir = storage_dir
            plg.content_hash = content_hash
            plg.shared_package_id = pkg.id
            changed = True

    if changed:
        db.commit()
        for old_rel in old_dirs_to_check:
            _cleanup_plugin_storage_if_unreferenced(db, old_rel)


def _serialize_shared_library_item(
    pkg: SharedPluginPackage,
    *,
    current_user: User,
    installed_pkg_ids: set[str],
    installed_hashes: set[str],
) -> Dict[str, Any]:
    try:
        tags = json.loads(pkg.tags_json or "[]")
        if not isinstance(tags, list):
            tags = []
    except Exception:
        tags = []
    installed = (pkg.id in installed_pkg_ids) or (
        bool(pkg.content_hash) and pkg.content_hash in installed_hashes
    )
    can_delete = bool(
        current_user.is_admin
        or (pkg.uploader_id and pkg.uploader_id == current_user.id)
    )
    return {
        "id": pkg.id,
        "contentHash": pkg.content_hash,
        "slug": pkg.slug,
        "name": pkg.name,
        "version": pkg.version,
        "author": pkg.author,
        "description": pkg.description,
        "homePage": pkg.home_page,
        "sourceType": pkg.source_type,
        "sourceUrl": pkg.source_url,
        "runtimeType": pkg.runtime_type,
        "hasSandboxUi": bool(pkg.entry_js),
        "uploaderName": pkg.uploader_name or "社区旅伴",
        "installsCount": int(pkg.installs_count or 1),
        "tags": [str(t) for t in tags[:6]],
        "installed": installed,
        "canDelete": can_delete,
        "updatedAt": pkg.updated_at.isoformat() if pkg.updated_at else "",
    }


def _query_shared_library(
    db: Session,
    current_user: User,
    user_plugins: List[UserPlugin],
    *,
    query: str = "",
    runtime_filter: str = "",
) -> List[Dict[str, Any]]:
    _backfill_existing_user_plugins_to_library(db)
    installed_pkg_ids = {p.shared_package_id for p in user_plugins if p.shared_package_id}
    installed_hashes = {p.content_hash for p in user_plugins if p.content_hash}

    stmt = (
        select(SharedPluginPackage)
        .where(SharedPluginPackage.is_published.is_(True))
        .order_by(
            SharedPluginPackage.installs_count.desc(),
            SharedPluginPackage.updated_at.desc(),
        )
        .limit(120)
    )
    if runtime_filter in ("sillytavern_js", "hybrid", "declarative"):
        stmt = stmt.where(SharedPluginPackage.runtime_type == runtime_filter)

    rows = db.scalars(stmt).all()
    q_low = (query or "").strip().lower()
    items: List[Dict[str, Any]] = []
    for pkg in rows:
        item = _serialize_shared_library_item(
            pkg,
            current_user=current_user,
            installed_pkg_ids=installed_pkg_ids,
            installed_hashes=installed_hashes,
        )
        if q_low:
            hay = " ".join(
                [
                    item["name"],
                    item["author"],
                    item["description"],
                    item["uploaderName"],
                    " ".join(item["tags"]),
                ]
            ).lower()
            if q_low not in hay:
                continue
        items.append(item)
    return items


def _resolve_active_model_label(db: Session, user: User) -> str:
    _, label, _ = _resolve_sandbox_main_connection(db, user)
    return label or "未配置模型"


def _list_plugin_files(plugin: UserPlugin) -> List[str]:
    base = _plugin_storage_path(plugin)
    if base is None or not base.is_dir():
        return []
    files: List[str] = []
    for p in sorted(base.rglob("*")):
        if p.is_file():
            files.append(p.relative_to(base).as_posix())
            if len(files) >= 80:
                break
    return files


def _serialize_plugin(
    plugin: UserPlugin,
    *,
    include_detail: bool = False,
    include_sandbox_url: bool = False,
) -> Dict[str, Any]:
    try:
        settings_obj = json.loads(plugin.settings_json or "{}")
        if not isinstance(settings_obj, dict):
            settings_obj = {}
    except Exception:
        settings_obj = {}
    try:
        hooks_obj = normalize_plugin_hooks(json.loads(plugin.hooks_json or "{}"))
    except Exception:
        hooks_obj = normalize_plugin_hooks({})
    try:
        logs_list = json.loads(plugin.logs_json or "[]")
        if not isinstance(logs_list, list):
            logs_list = []
    except Exception:
        logs_list = []
    try:
        manifest_obj = json.loads(plugin.manifest_json or "{}")
        if not isinstance(manifest_obj, dict):
            manifest_obj = {}
    except Exception:
        manifest_obj = {}

    ov = hooks_obj.get("requestOverrides") if isinstance(hooks_obj.get("requestOverrides"), dict) else {}
    raw_caps = manifest_obj.get("capabilities") if isinstance(manifest_obj.get("capabilities"), list) else []
    supports_req_overrides = bool(
        plugin.slug == "thinking-effort-studio"
        or manifest_obj.get("templateId") == "thinking-effort-studio"
        or any(str(c).lower() in ("request_overrides", "thinking_control", "stream_control") for c in raw_caps)
        or (
            not ov.get("respectTavernSettings", True)
            and (
                ov.get("thinkingMode") in ("control", "disable")
                or ov.get("stream") is not None
                or bool(ov.get("reasoningEffort"))
                or ov.get("sessionIdMode") in ("fixed", "random")
                or bool(str(ov.get("assistantPrefill") or "").strip())
                or bool(ov.get("antiTruncation"))
                or bool(ov.get("extraBody"))
            )
        )
    )
    is_settings_backup = bool(
        manifest_obj.get("_isSettingsBackup") is True
        or manifest_obj.get("type") == "settings_backup"
    )

    data: Dict[str, Any] = {
        "id": plugin.id,
        "slug": plugin.slug,
        "name": plugin.name,
        "version": plugin.version,
        "author": plugin.author,
        "description": plugin.description,
        "homePage": plugin.home_page,
        "sourceType": plugin.source_type,
        "sourceUrl": plugin.source_url,
        "runtimeType": plugin.runtime_type,
        "entryJs": plugin.entry_js,
        "entryCss": plugin.entry_css,
        "hasSandboxUi": bool(plugin.entry_js),
        "supportsRequestOverrides": supports_req_overrides,
        "isSettingsBackup": is_settings_backup,
        "isEnabled": bool(plugin.is_enabled),
        "loadOrder": int(plugin.load_order or 100),
        "hooks": hooks_obj,
        "settings": settings_obj,
        "logsCount": len(logs_list),
        "createdAt": plugin.created_at.isoformat() if plugin.created_at else "",
        "updatedAt": plugin.updated_at.isoformat() if plugin.updated_at else "",
    }
    if include_detail:
        data["manifest"] = manifest_obj
        data["logs"] = logs_list[-50:]
        data["files"] = _list_plugin_files(plugin)
    if include_sandbox_url and plugin.entry_js:
        stoken = create_plugin_sandbox_token(plugin.user_id, plugin.id)
        data["sandboxUrl"] = f"/api/plugins/sandbox/{plugin.id}/host.html?stoken={quote(stoken, safe='')}"
    else:
        data["sandboxUrl"] = ""
    return data


def _maybe_upgrade_misclassified_script_plugin(db: Session, plugin: UserPlugin) -> bool:
    """自动原地修复旧版本误判为「配置备份包」的酒馆助手脚本插件（如双马尾插件 v5.5.22.json），
    无需用户手动卸载重装，直接提取其中的 JS 脚本并激活沙盒原生设置面板。
    """
    if plugin.entry_js:
        return False
    try:
        settings_obj = json.loads(plugin.settings_json or "{}")
    except Exception:
        settings_obj = {}
    try:
        manifest_obj = json.loads(plugin.manifest_json or "{}")
    except Exception:
        manifest_obj = {}

    script_src: Any = None
    if is_tavern_helper_script_json(settings_obj):
        script_src = settings_obj
    elif is_tavern_helper_script_json(manifest_obj):
        script_src = manifest_obj
    if script_src is None:
        return False

    staging_dir = _new_plugin_staging_dir()
    src_filename = (
        str(manifest_obj.get("sourceFilename") or "").strip()
        if isinstance(manifest_obj, dict)
        else ""
    ) or f"{plugin.name}.json"
    try:
        parsed = extract_tavern_helper_script_plugin(
            script_src,
            staging_dir,
            filename=src_filename,
        )
        rel_dir, content_hash, _ = _commit_staging_dir_to_cas_blob(staging_dir)
    except Exception:
        shutil.rmtree(staging_dir, ignore_errors=True)
        return False

    old_storage = plugin.storage_dir
    plugin.storage_dir = rel_dir
    plugin.content_hash = content_hash
    plugin.name = parsed["name"] or plugin.name
    plugin.slug = parsed["slug"] or plugin.slug
    plugin.version = parsed["version"]
    plugin.author = parsed["author"]
    plugin.description = parsed["description"]
    plugin.runtime_type = parsed["runtime_type"]
    plugin.entry_js = parsed["entry_js"]
    plugin.entry_css = parsed["entry_css"]
    plugin.manifest_json = json.dumps(parsed["manifest"], ensure_ascii=False)
    plugin.settings_json = json.dumps(parsed["settings"], ensure_ascii=False)
    try:
        cur_hooks = normalize_plugin_hooks(json.loads(plugin.hooks_json or "{}"))
    except Exception:
        cur_hooks = normalize_plugin_hooks({})
    # 旧版误判时默认留下的空覆盖重置为尊重酒馆参数，避免静默篡改酒馆采样设置
    if not (cur_hooks["promptInjections"] or cur_hooks["regexRules"] or cur_hooks["macros"] or cur_hooks["slashCommands"]):
        cur_hooks["requestOverrides"]["respectTavernSettings"] = True
        plugin.hooks_json = json.dumps(cur_hooks, ensure_ascii=False)
    uploader = db.get(User, plugin.user_id)
    shared_pkg, _ = _register_shared_library_package(
        db,
        parsed=parsed,
        uploader=uploader,
        storage_dir=rel_dir,
        content_hash=content_hash,
        source_type=plugin.source_type or "json",
        source_url=plugin.source_url or "",
    )
    if shared_pkg is not None:
        plugin.shared_package_id = shared_pkg.id
    plugin.logs_json = append_plugin_log_entry(
        plugin.logs_json,
        stage="upgrade",
        message=f"已自动识别为酒馆助手可执行脚本（v{plugin.version}）并激活完整沙盒设置面板",
    )
    plugin.updated_at = datetime.now(timezone.utc)
    db.commit()
    db.refresh(plugin)
    if old_storage and old_storage != rel_dir:
        _cleanup_plugin_storage_if_unreferenced(db, old_storage)
    return True


def _require_sandbox_plugin(
    db: Session,
    plugin_id: str,
    *,
    stoken_query: Optional[str],
    stoken_header: Optional[str],
    stoken_cookie: Optional[str],
) -> tuple[UserPlugin, User, str]:
    token = (stoken_query or stoken_header or stoken_cookie or "").strip()
    if not token:
        raise HTTPException(status_code=401, detail="缺少插件沙盒隔离凭证")
    user_id = decode_plugin_sandbox_token(token, plugin_id)
    if not user_id:
        raise HTTPException(status_code=401, detail="插件沙盒凭证已过期或无权访问此插件")
    plugin = db.get(UserPlugin, plugin_id)
    if plugin is None or plugin.user_id != user_id:
        raise HTTPException(status_code=404, detail="插件不存在")
    _maybe_upgrade_misclassified_script_plugin(db, plugin)
    user = db.get(User, user_id)
    if user is None or not user.is_active:
        raise HTTPException(status_code=401, detail="账号不可用")
    return plugin, user, token


# ─────────────────────── 1. 插件管理 REST API ───────────────────────


@router.get("")
def list_user_plugins(
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    rows = db.scalars(
        select(UserPlugin)
        .where(UserPlugin.user_id == current_user.id)
        .order_by(UserPlugin.load_order.asc(), UserPlugin.created_at.desc())
    ).all()
    for p in rows:
        _maybe_upgrade_misclassified_script_plugin(db, p)
    installed_slugs = {p.slug for p in rows}
    templates = [
        {
            "templateId": t["templateId"],
            "slug": t["slug"],
            "name": t["name"],
            "version": t["version"],
            "author": t["author"],
            "description": t["description"],
            "runtimeType": t["runtimeType"],
            "tags": t["tags"],
            "installed": t["slug"] in installed_slugs,
        }
        for t in BUILTIN_PLUGIN_TEMPLATES.values()
    ]
    library_items = _query_shared_library(db, current_user, rows)
    return {
        "plugins": [_serialize_plugin(p, include_sandbox_url=True) for p in rows],
        "library": library_items,
        "templates": templates,
        "activeModel": _resolve_active_model_label(db, current_user),
        "slashCommands": collect_user_plugin_slash_commands(db, current_user.id),
    }


@router.get("/library")
def list_shared_plugin_library(
    q: str = Query(default="", max_length=120),
    runtimeType: str = Query(default="", max_length=32),
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """查询全站自动去重的共享插件库（多人共用云端源码包，个人配置独立隔离）。"""
    user_rows = db.scalars(
        select(UserPlugin).where(UserPlugin.user_id == current_user.id)
    ).all()
    items = _query_shared_library(
        db,
        current_user,
        user_rows,
        query=q,
        runtime_filter=runtimeType.strip().lower(),
    )
    return {"library": items}


@router.post("/library/{package_id}/install")
def install_plugin_from_shared_library(
    package_id: str,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """从云端共享插件库一键安装至当前账号（零重复存储，直接复用共享 blobs/<sha256> 源码，个人配置完全隔离）。"""
    pkg = db.get(SharedPluginPackage, package_id)
    if pkg is None or not pkg.is_published:
        raise HTTPException(status_code=404, detail="插件库中未找到该插件")

    existing = db.scalar(
        select(UserPlugin).where(
            UserPlugin.user_id == current_user.id,
            or_(
                UserPlugin.shared_package_id == pkg.id,
                UserPlugin.content_hash == pkg.content_hash,
            ),
        )
    )
    if existing is not None:
        existing.is_enabled = True
        existing.shared_package_id = pkg.id
        if pkg.storage_dir and not existing.storage_dir:
            existing.storage_dir = pkg.storage_dir
        existing.updated_at = datetime.now(timezone.utc)
        db.commit()
        db.refresh(existing)
        return {
            "plugin": _serialize_plugin(existing, include_detail=True, include_sandbox_url=True),
            "alreadyInstalled": True,
        }

    plugin = UserPlugin(
        user_id=current_user.id,
        slug=pkg.slug,
        name=pkg.name,
        version=pkg.version,
        author=pkg.author,
        description=pkg.description,
        home_page=pkg.home_page,
        source_type=pkg.source_type,
        source_url=pkg.source_url,
        runtime_type=pkg.runtime_type,
        manifest_json=pkg.manifest_json or "{}",
        entry_js=pkg.entry_js,
        entry_css=pkg.entry_css,
        storage_dir=pkg.storage_dir,
        shared_package_id=pkg.id,
        content_hash=pkg.content_hash,
        settings_json=pkg.default_settings_json or "{}",
        hooks_json=pkg.default_hooks_json or json.dumps(normalize_plugin_hooks({}), ensure_ascii=False),
        logs_json=append_plugin_log_entry(
            "[]",
            stage="install",
            message=f"已从共享插件库一键安装「{pkg.name}」（复用云端共享存储，个人配置独立隔离）",
        ),
        is_enabled=True,
        load_order=100,
    )
    db.add(plugin)
    pkg.installs_count = int(pkg.installs_count or 0) + 1
    pkg.updated_at = datetime.now(timezone.utc)
    db.commit()
    db.refresh(plugin)
    return {
        "plugin": _serialize_plugin(plugin, include_detail=True, include_sandbox_url=True),
        "alreadyInstalled": False,
    }


@router.delete("/library/{package_id}")
def delete_shared_library_package(
    package_id: str,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """管理员或原上传者可从公开插件库下架该共享条目（已安装的个人插件不受影响，磁盘仅在零引用时回收）。"""
    pkg = db.get(SharedPluginPackage, package_id)
    if pkg is None:
        raise HTTPException(status_code=404, detail="插件库条目不存在")
    if not current_user.is_admin and pkg.uploader_id != current_user.id:
        raise HTTPException(status_code=403, detail="仅原分享者或站长可移出共享插件库")

    old_storage = pkg.storage_dir
    db.delete(pkg)
    db.commit()
    if old_storage:
        _cleanup_plugin_storage_if_unreferenced(db, old_storage)
    return {"ok": True, "deletedId": package_id}


@router.get("/slash-commands")
def list_plugin_slash_commands(
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    return {"commands": collect_user_plugin_slash_commands(db, current_user.id)}


@router.get("/task-hall/tasks")
async def list_task_hall_tasks(
    kind: str = Query(default="all"),
    category: str = Query(default=""),
    q: str = Query(default=""),
    forceRefresh: bool = Query(default=False),
    current_user: User = Depends(get_current_user),
):
    """代理拉取并缓存状态栏配套「任务大厅」（https://renwu.momoaisite.com/）公开任务列表。"""
    _ = current_user
    return await fetch_task_hall_tasks(
        kind=kind,
        category=category,
        query=q,
        force_refresh=forceRefresh,
    )


@router.post("/task-hall/import-worldbook")
def import_task_hall_to_worldbook(
    req: TaskHallImportWorldbookRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """将任务大厅中的单条规则或详细任务一键导入用户世界书，并自动绑定启用至当前角色会话。"""
    try:
        return import_task_hall_item_to_worldbook(
            db,
            current_user,
            title=req.title,
            category=req.category,
            content=req.content,
            character_id=req.characterId,
            worldbook_title=req.worldbookTitle,
        )
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc))


@router.post("/install-template")
def install_builtin_plugin_template(
    req: InstallPluginTemplateRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    tpl = BUILTIN_PLUGIN_TEMPLATES.get(req.templateId.strip())
    if tpl is None:
        raise HTTPException(status_code=404, detail="未找到指定的官方插件模板")

    existing = db.scalar(
        select(UserPlugin).where(
            UserPlugin.user_id == current_user.id,
            UserPlugin.slug == tpl["slug"],
        )
    )
    if existing is not None:
        existing.is_enabled = True
        existing.updated_at = datetime.now(timezone.utc)
        db.commit()
        db.refresh(existing)
        return {
            "plugin": _serialize_plugin(existing, include_detail=True, include_sandbox_url=True),
            "alreadyInstalled": True,
        }

    plugin = UserPlugin(
        user_id=current_user.id,
        slug=tpl["slug"],
        name=tpl["name"],
        version=tpl["version"],
        author=tpl["author"],
        description=tpl["description"],
        home_page="",
        source_type="builtin_template",
        source_url=tpl["templateId"],
        runtime_type=tpl["runtimeType"],
        manifest_json=json.dumps(
            {
                "display_name": tpl["name"],
                "version": tpl["version"],
                "author": tpl["author"],
                "description": tpl["description"],
                "templateId": tpl["templateId"],
            },
            ensure_ascii=False,
        ),
        entry_js="index.js" if "index.js" in tpl["files"] else "",
        entry_css="style.css" if "style.css" in tpl["files"] else "",
        settings_json=json.dumps(tpl["defaultSettings"], ensure_ascii=False),
        hooks_json=json.dumps(tpl["defaultHooks"], ensure_ascii=False),
        logs_json=append_plugin_log_entry("[]", stage="install", message=f"已安装官方兼容模板「{tpl['name']}」"),
        is_enabled=True,
        load_order=100,
    )
    db.add(plugin)
    db.flush()

    if tpl["files"]:
        rel_dir = f"{current_user.id}/{plugin.id}"
        target_dir = _plugins_root_dir() / rel_dir
        target_dir.mkdir(parents=True, exist_ok=True)
        for fname, content in tpl["files"].items():
            (target_dir / fname).write_text(content, encoding="utf-8")
        plugin.storage_dir = rel_dir

    db.commit()
    db.refresh(plugin)
    return {
        "plugin": _serialize_plugin(plugin, include_detail=True, include_sandbox_url=True),
        "alreadyInstalled": False,
    }


def _find_matching_plugin_for_backup(
    db: Session,
    user_id: str,
    filename: str,
    backup_name: str,
) -> Optional[UserPlugin]:
    """根据设置备份文件名（如 Ny八股去除器-设置备份.json）智能匹配用户已安装的对应插件。"""
    candidates = db.scalars(
        select(UserPlugin)
        .where(UserPlugin.user_id == user_id)
        .order_by(UserPlugin.updated_at.desc())
    ).all()
    if not candidates:
        return None
    raw_label = Path(filename or backup_name or "").stem
    stripped = re.sub(
        r"[-_\s·]*(?:设置备份|配置备份|设置|配置|backup|settings|config).*$",
        "",
        raw_label,
        flags=re.IGNORECASE,
    ).strip()
    if not stripped or len(stripped) < 2:
        return None
    low_target = stripped.lower()
    slug_target = make_plugin_slug(stripped, fallback="")
    # 优先匹配带 JS 沙盒的已安装插件
    ranked = sorted(candidates, key=lambda p: (0 if p.entry_js else 1, p.load_order or 100))
    for p in ranked:
        pname = (p.name or "").strip().lower()
        pslug = (p.slug or "").strip().lower()
        if pname == low_target or (slug_target and pslug == slug_target):
            return p
    for p in ranked:
        pname = (p.name or "").strip().lower()
        pslug = (p.slug or "").strip().lower()
        if (low_target in pname or pname in low_target) and len(pname) >= 2:
            return p
        if slug_target and len(slug_target) >= 3 and (slug_target in pslug or pslug in slug_target):
            return p
    return None


@router.post("/install-file")
async def install_plugin_from_file(
    file: UploadFile = File(...),
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """上传 .zip（标准 SillyTavern 插件压缩包）、.js（单文件脚本）或 .json（墨屿插件 / ST 正则 / 插件设置备份）并安全安装。"""
    raw_bytes = await file.read()
    if not raw_bytes:
        raise HTTPException(status_code=400, detail="上传的插件文件为空")
    if len(raw_bytes) > _MAX_REMOTE_DOWNLOAD_BYTES:
        raise HTTPException(status_code=400, detail="插件包体积超过 25 MB 上限")

    filename = file.filename or "plugin.zip"
    lower = filename.lower()
    is_zip = lower.endswith(".zip") or raw_bytes[:4] == b"PK\x03\x04"
    is_js = lower.endswith((".js", ".mjs"))

    # 若上传的是 JSON，先区分：酒馆助手可执行脚本 JSON（如双马尾插件） vs 已有插件的设置备份 JSON
    decoded_json_obj: Any = None
    is_tavern_helper_script = False
    if not is_zip and not is_js:
        try:
            decoded_json_obj = json.loads(raw_bytes.decode("utf-8-sig"))
        except Exception as exc:
            raise HTTPException(status_code=400, detail=f"无法解析插件 JSON：{exc}") from exc
        is_tavern_helper_script = is_tavern_helper_script_json(decoded_json_obj)
        if not is_tavern_helper_script:
            try:
                preview = parse_plugin_json_package(raw_bytes, filename=filename)
            except ValueError as exc:
                raise HTTPException(status_code=400, detail=str(exc)) from exc
            if preview.get("is_settings_backup"):
                matched = _find_matching_plugin_for_backup(
                    db, current_user.id, filename, preview.get("name", "")
                )
                if matched is not None:
                    try:
                        existing_settings = json.loads(matched.settings_json or "{}")
                        if not isinstance(existing_settings, dict):
                            existing_settings = {}
                    except Exception:
                        existing_settings = {}
                    incoming = preview.get("settings") or {}
                    merged = {**existing_settings, **incoming}
                    matched.settings_json = json.dumps(merged, ensure_ascii=False)
                    matched.logs_json = append_plugin_log_entry(
                        matched.logs_json,
                        stage="settings_import",
                        message=f"已从「{filename}」自动合并 {len(incoming)} 项配置备份",
                    )
                    matched.updated_at = datetime.now(timezone.utc)
                    db.commit()
                    db.refresh(matched)
                    return {
                        "plugin": _serialize_plugin(matched, include_detail=True, include_sandbox_url=True),
                        "mergedIntoPlugin": True,
                        "mergedPluginName": matched.name,
                    }

    plugin = UserPlugin(
        user_id=current_user.id,
        slug="pending",
        name="pending",
        source_type="zip" if is_zip else ("js" if is_js else "json"),
    )
    db.add(plugin)
    db.flush()

    staging_dir = _new_plugin_staging_dir()
    has_files = False

    try:
        if is_zip:
            parsed = extract_safe_plugin_zip(
                raw_bytes,
                staging_dir,
                fallback_name=Path(filename).stem or "第三方插件",
            )
            has_files = True
        elif is_js:
            parsed = extract_single_js_plugin(
                raw_bytes,
                staging_dir,
                filename=filename,
            )
            has_files = True
        elif is_tavern_helper_script:
            parsed = extract_tavern_helper_script_plugin(
                decoded_json_obj,
                staging_dir,
                filename=filename,
            )
            has_files = True
        else:
            parsed = parse_plugin_json_package(raw_bytes, filename=filename)
    except ValueError as exc:
        db.rollback()
        shutil.rmtree(staging_dir, ignore_errors=True)
        raise HTTPException(status_code=400, detail=str(exc)) from exc

    blob_rel = ""
    content_hash = ""
    blob_dedup = False
    if has_files:
        blob_rel, content_hash, blob_dedup = _commit_staging_dir_to_cas_blob(staging_dir)
    else:
        shutil.rmtree(staging_dir, ignore_errors=True)
        if not parsed.get("is_settings_backup"):
            content_hash = compute_declarative_plugin_hash(
                runtime_type=parsed["runtime_type"],
                hooks=parsed["hooks"],
                manifest=parsed["manifest"],
            )

    # 若当前用户自己已经安装过完全一致的插件包，则直接复用已有记录并启用，避免本人重复堆叠
    existing_same = (
        db.scalar(
            select(UserPlugin).where(
                UserPlugin.user_id == current_user.id,
                UserPlugin.id != plugin.id,
                UserPlugin.content_hash == content_hash,
            )
        )
        if content_hash
        else None
    )
    if existing_same is not None:
        db.delete(plugin)
        existing_same.is_enabled = True
        if blob_rel:
            existing_same.storage_dir = blob_rel
        existing_same.updated_at = datetime.now(timezone.utc)
        shared_pkg, lib_dedup = _register_shared_library_package(
            db,
            parsed=parsed,
            uploader=current_user,
            storage_dir=blob_rel,
            content_hash=content_hash,
            source_type=existing_same.source_type,
        )
        if shared_pkg is not None:
            existing_same.shared_package_id = shared_pkg.id
        db.commit()
        db.refresh(existing_same)
        return {
            "plugin": _serialize_plugin(existing_same, include_detail=True, include_sandbox_url=True),
            "mergedIntoPlugin": False,
            "deduplicatedInLibrary": True,
            "sharedPackageId": shared_pkg.id if shared_pkg else "",
        }

    plugin.slug = parsed["slug"]
    plugin.name = parsed["name"]
    plugin.version = parsed["version"]
    plugin.author = parsed["author"]
    plugin.description = parsed["description"]
    plugin.home_page = parsed["home_page"]
    plugin.runtime_type = parsed["runtime_type"]
    plugin.manifest_json = json.dumps(parsed["manifest"], ensure_ascii=False)
    plugin.entry_js = parsed["entry_js"]
    plugin.entry_css = parsed["entry_css"]
    plugin.storage_dir = blob_rel
    plugin.content_hash = content_hash
    plugin.settings_json = json.dumps(parsed["settings"], ensure_ascii=False)
    plugin.hooks_json = json.dumps(parsed["hooks"], ensure_ascii=False)
    plugin.load_order = parsed["load_order"]
    shared_pkg, lib_dedup = _register_shared_library_package(
        db,
        parsed=parsed,
        uploader=current_user,
        storage_dir=blob_rel,
        content_hash=content_hash,
        source_type=plugin.source_type,
    )
    if shared_pkg is not None:
        plugin.shared_package_id = shared_pkg.id
    dedup_note = "（已自动去重复用共享插件库源码）" if (blob_dedup or lib_dedup) else ("（已收录至共享插件库）" if shared_pkg else "")
    plugin.logs_json = append_plugin_log_entry(
        "[]",
        stage="install",
        message=f"已从本地文件「{filename}」安装插件（{parsed['runtime_type']}）{dedup_note}",
    )
    plugin.is_enabled = True
    db.commit()
    db.refresh(plugin)
    return {
        "plugin": _serialize_plugin(plugin, include_detail=True, include_sandbox_url=True),
        "mergedIntoPlugin": False,
        "deduplicatedInLibrary": bool(blob_dedup or lib_dedup),
        "sharedPackageId": shared_pkg.id if shared_pkg else "",
    }


async def _fetch_remote_plugin_bytes(url: str) -> tuple[bytes, str, str, str]:
    """按 SSRF 校验后的候选链接下载插件包（含重定向逐跳公网校验与瞬断自动重试），返回 (bytes, kind, effective_url, subdir)。"""
    try:
        candidates = resolve_remote_install_candidates(url)
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc

    errors: List[str] = []
    timeout_cfg = httpx.Timeout(45.0, connect=15.0, read=45.0, write=15.0)
    headers = {
        "User-Agent": "Mozilla/5.0 (compatible; MoyuTavern-PluginInstaller/2.0)",
        "Accept": "application/zip, application/octet-stream, application/json, text/javascript, */*;q=0.8",
    }

    async with httpx.AsyncClient(
        timeout=timeout_cfg,
        follow_redirects=False,
        headers=headers,
    ) as client:
        for candidate_url, kind, subdir in candidates:
            for attempt in range(2):
                try:
                    cur_url = candidate_url
                    resp_data: Optional[bytes] = None
                    final_url = cur_url
                    status_code = 0

                    for _hop in range(7):
                        validate_public_https_url(cur_url)
                        async with client.stream("GET", cur_url) as resp:
                            status_code = resp.status_code
                            if status_code in (301, 302, 303, 307, 308):
                                loc = resp.headers.get("location", "").strip()
                                if not loc:
                                    break
                                cur_url = urljoin(cur_url, loc)
                                final_url = cur_url
                                continue
                            if status_code != 200:
                                break
                            content_type = (resp.headers.get("content-type") or "").lower()
                            chunks: List[bytes] = []
                            total = 0
                            async for chunk in resp.aiter_bytes():
                                total += len(chunk)
                                if total > _MAX_REMOTE_DOWNLOAD_BYTES:
                                    raise HTTPException(status_code=400, detail="远程插件包超过 25 MB 上限")
                                chunks.append(chunk)
                            raw = b"".join(chunks)
                            # 过滤误下载到的 GitHub/网页 HTML 登录页、拦截页或 404 页（覆盖 zip / js / json）
                            if raw and raw[:4] != b"PK\x03\x04":
                                head_sniff = raw[:512].lstrip().lower()
                                is_html_page = (
                                    head_sniff.startswith((b"<!doctype html", b"<html", b"<!--"))
                                    and (b"<head" in head_sniff or b"<body" in head_sniff or b"<title" in head_sniff or head_sniff.startswith((b"<!doctype html", b"<html")))
                                ) or "text/html" in content_type
                                if is_html_page:
                                    status_code = 422
                                    break
                            resp_data = raw
                            break

                    if resp_data:
                        if resp_data[:4] == b"PK\x03\x04":
                            effective_kind = "zip"
                        else:
                            effective_kind = kind
                        return resp_data, effective_kind, final_url, subdir

                    if status_code == 404:
                        errors.append(f"{candidate_url} -> HTTP 404")
                        break  # 404 无需原地重试，直接切换下一个候选分支
                    if status_code == 422:
                        errors.append(f"{candidate_url} -> 返回了 HTML 网页而非插件包")
                        break
                    errors.append(f"{candidate_url} -> HTTP {status_code or '无响应'}")
                    if status_code in (401, 403):
                        break
                except HTTPException:
                    raise
                except ValueError as exc:
                    errors.append(f"{candidate_url} -> {exc}")
                    break
                except Exception as exc:
                    errors.append(f"{candidate_url} -> {type(exc).__name__}: {exc}")
                    if attempt == 0:
                        continue

    detail_hint = errors[-1] if errors else "所有候选地址均无法连通"
    raise HTTPException(
        status_code=502,
        detail=f"拉取远程仓库失败（{detail_hint}）。请确认仓库为公开可访问状态，或尝试下载源码 .zip 后改用「本地上传 .zip」安装。",
    )


@router.post("/install-url")
async def install_plugin_from_url(
    req: InstallPluginUrlRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """通过 GitHub / Gitee / GitCode / GitLab 仓库链接或 HTTPS .zip/.js/.json 直链安装第三方插件。"""
    clean_url = req.url.strip()
    data, kind, effective_url, subdir = await _fetch_remote_plugin_bytes(clean_url)

    plugin = UserPlugin(
        user_id=current_user.id,
        slug="pending",
        name="pending",
        source_type="git_url",
        source_url=clean_url,
    )
    db.add(plugin)
    db.flush()

    staging_dir = _new_plugin_staging_dir()
    has_files = False
    clean_path_name = Path(clean_url.split("?", 1)[0].split("#", 1)[0].rstrip("/")).stem
    if clean_path_name.lower() in ("main", "master", "head", "latest", "releases", ""):
        parts = [p for p in clean_url.split("?", 1)[0].split("/") if p]
        clean_path_name = parts[-2] if len(parts) >= 2 else "远程插件"
    fallback_name = clean_path_name or "远程插件"

    try:
        if kind == "zip":
            parsed = extract_safe_plugin_zip(
                data,
                staging_dir,
                fallback_name=fallback_name,
                subdir=subdir,
            )
            has_files = True
        elif kind == "js":
            parsed = extract_single_js_plugin(
                data,
                staging_dir,
                filename=f"{fallback_name}.js",
            )
            has_files = True
        else:
            try:
                decoded_remote = json.loads(data.decode("utf-8-sig"))
            except Exception:
                decoded_remote = None
            if is_tavern_helper_script_json(decoded_remote):
                parsed = extract_tavern_helper_script_plugin(
                    decoded_remote,
                    staging_dir,
                    filename=f"{fallback_name}.json",
                )
                has_files = True
            else:
                parsed = parse_plugin_json_package(data, filename=f"{fallback_name}.json")
    except ValueError as exc:
        db.rollback()
        shutil.rmtree(staging_dir, ignore_errors=True)
        raise HTTPException(status_code=400, detail=str(exc)) from exc

    blob_rel = ""
    content_hash = ""
    blob_dedup = False
    if has_files:
        blob_rel, content_hash, blob_dedup = _commit_staging_dir_to_cas_blob(staging_dir)
    else:
        shutil.rmtree(staging_dir, ignore_errors=True)
        if not parsed.get("is_settings_backup"):
            content_hash = compute_declarative_plugin_hash(
                runtime_type=parsed["runtime_type"],
                hooks=parsed["hooks"],
                manifest=parsed["manifest"],
            )

    # 若当前用户自己已经安装过完全一致的插件包，直接复用已有记录并启用，避免重复 URL 安装堆叠双倍钩子
    existing_same = (
        db.scalar(
            select(UserPlugin).where(
                UserPlugin.user_id == current_user.id,
                UserPlugin.id != plugin.id,
                UserPlugin.content_hash == content_hash,
            )
        )
        if content_hash
        else None
    )
    if existing_same is not None:
        db.delete(plugin)
        existing_same.is_enabled = True
        if blob_rel:
            existing_same.storage_dir = blob_rel
        if clean_url and not existing_same.source_url:
            existing_same.source_url = clean_url
        existing_same.updated_at = datetime.now(timezone.utc)
        shared_pkg, lib_dedup = _register_shared_library_package(
            db,
            parsed=parsed,
            uploader=current_user,
            storage_dir=blob_rel,
            content_hash=content_hash,
            source_type=existing_same.source_type or "git_url",
            source_url=clean_url,
        )
        if shared_pkg is not None:
            existing_same.shared_package_id = shared_pkg.id
        db.commit()
        db.refresh(existing_same)
        return {
            "plugin": _serialize_plugin(existing_same, include_detail=True, include_sandbox_url=True),
            "alreadyInstalled": True,
            "deduplicatedInLibrary": True,
            "sharedPackageId": shared_pkg.id if shared_pkg else "",
        }

    plugin.slug = parsed["slug"]
    plugin.name = parsed["name"]
    plugin.version = parsed["version"]
    plugin.author = parsed["author"]
    plugin.description = parsed["description"]
    plugin.home_page = parsed["home_page"] or clean_url
    plugin.runtime_type = parsed["runtime_type"]
    plugin.manifest_json = json.dumps(parsed["manifest"], ensure_ascii=False)
    plugin.entry_js = parsed["entry_js"]
    plugin.entry_css = parsed["entry_css"]
    plugin.storage_dir = blob_rel
    plugin.content_hash = content_hash
    plugin.settings_json = json.dumps(parsed["settings"], ensure_ascii=False)
    plugin.hooks_json = json.dumps(parsed["hooks"], ensure_ascii=False)
    plugin.load_order = parsed["load_order"]
    shared_pkg, lib_dedup = _register_shared_library_package(
        db,
        parsed=parsed,
        uploader=current_user,
        storage_dir=blob_rel,
        content_hash=content_hash,
        source_type="git_url",
        source_url=clean_url,
    )
    if shared_pkg is not None:
        plugin.shared_package_id = shared_pkg.id
    dedup_note = "（已去重复用共享插件库）" if (blob_dedup or lib_dedup) else ("（已收录至共享插件库）" if shared_pkg else "")
    plugin.logs_json = append_plugin_log_entry(
        "[]",
        stage="install",
        message=f"已从远程地址安装（{effective_url}）{dedup_note}",
    )
    plugin.is_enabled = True
    db.commit()
    db.refresh(plugin)
    return {
        "plugin": _serialize_plugin(plugin, include_detail=True, include_sandbox_url=True),
        "deduplicatedInLibrary": bool(blob_dedup or lib_dedup),
        "sharedPackageId": shared_pkg.id if shared_pkg else "",
    }


@router.get("/{plugin_id}")
def get_plugin_detail(
    plugin_id: str,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    plugin = db.get(UserPlugin, plugin_id)
    if plugin is None or plugin.user_id != current_user.id:
        raise HTTPException(status_code=404, detail="插件不存在")
    _maybe_upgrade_misclassified_script_plugin(db, plugin)
    return {
        "plugin": _serialize_plugin(plugin, include_detail=True, include_sandbox_url=True),
        "activeModel": _resolve_active_model_label(db, current_user),
    }


@router.patch("/{plugin_id}")
def update_user_plugin(
    plugin_id: str,
    req: UpdatePluginRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    plugin = db.get(UserPlugin, plugin_id)
    if plugin is None or plugin.user_id != current_user.id:
        raise HTTPException(status_code=404, detail="插件不存在")

    if req.isEnabled is not None:
        plugin.is_enabled = bool(req.isEnabled)
        plugin.logs_json = append_plugin_log_entry(
            plugin.logs_json,
            stage="toggle",
            message="插件总开关已开启" if plugin.is_enabled else "插件总开关已关闭",
        )
    if req.loadOrder is not None:
        plugin.load_order = req.loadOrder
    if req.name is not None and req.name.strip():
        plugin.name = req.name.strip()[:160]
    if req.settings is not None:
        try:
            old_settings = json.loads(plugin.settings_json or "{}")
            if not isinstance(old_settings, dict):
                old_settings = {}
        except Exception:
            old_settings = {}
        merged_settings = merge_protected_ny_bagu_stats(old_settings, req.settings)
        serialized_settings = json.dumps(merged_settings, ensure_ascii=False)
        if len(serialized_settings.encode("utf-8")) > 4 * 1024 * 1024:
            raise HTTPException(
                status_code=413,
                detail="插件设置存储体积超过 4 MB 上限，请清理插件缓存数据后再试",
            )
        plugin.settings_json = serialized_settings
    if req.hooks is not None:
        normalized_hooks = normalize_plugin_hooks(req.hooks)
        plugin.hooks_json = json.dumps(normalized_hooks, ensure_ascii=False)
        if plugin.entry_js:
            ov_norm = normalized_hooks["requestOverrides"]
            has_active_ov = (
                not ov_norm.get("respectTavernSettings", True)
                and (
                    ov_norm.get("thinkingMode") != "follow"
                    or ov_norm.get("stream") is not None
                    or ov_norm.get("sessionIdMode") in ("fixed", "random")
                    or bool(str(ov_norm.get("assistantPrefill") or "").strip())
                    or bool(ov_norm.get("antiTruncation"))
                    or bool(ov_norm.get("extraBody"))
                )
            )
            has_hooks = bool(
                normalized_hooks["promptInjections"]
                or normalized_hooks["regexRules"]
                or normalized_hooks["macros"]
                or normalized_hooks["slashCommands"]
                or has_active_ov
            )
            plugin.runtime_type = "hybrid" if has_hooks else "sillytavern_js"
        plugin.logs_json = append_plugin_log_entry(
            plugin.logs_json,
            stage="config",
            message="已更新插件规则与请求钩子配置",
        )
    if req.clearLogs:
        plugin.logs_json = "[]"

    plugin.updated_at = datetime.now(timezone.utc)
    db.commit()
    db.refresh(plugin)
    return {"plugin": _serialize_plugin(plugin, include_detail=True, include_sandbox_url=True)}


@router.post("/{plugin_id}/check-update")
async def check_and_update_remote_plugin(
    plugin_id: str,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """对远程 URL 安装的插件拉取最新版本并保留用户既有设置。"""
    plugin = db.get(UserPlugin, plugin_id)
    if plugin is None or plugin.user_id != current_user.id:
        raise HTTPException(status_code=404, detail="插件不存在")
    if plugin.source_type != "git_url" or not plugin.source_url:
        return {
            "updated": False,
            "message": "该插件为本地包或内置模板，无需远程拉取更新",
            "plugin": _serialize_plugin(plugin, include_detail=True, include_sandbox_url=True),
        }

    old_dir = _plugin_storage_path(plugin)
    old_storage_rel = plugin.storage_dir
    old_hash = compute_plugin_dir_hash(old_dir, full=True) if old_dir else (plugin.content_hash or "")
    old_version = plugin.version

    data, kind, _, subdir = await _fetch_remote_plugin_bytes(plugin.source_url)
    staging_dir = _new_plugin_staging_dir()
    has_files = False

    try:
        if kind == "zip":
            parsed = extract_safe_plugin_zip(data, staging_dir, fallback_name=plugin.name, subdir=subdir)
            has_files = True
        elif kind == "js":
            parsed = extract_single_js_plugin(data, staging_dir, filename=f"{plugin.slug}.js")
            has_files = True
        else:
            try:
                decoded_upd = json.loads(data.decode("utf-8-sig"))
            except Exception:
                decoded_upd = None
            if is_tavern_helper_script_json(decoded_upd):
                parsed = extract_tavern_helper_script_plugin(
                    decoded_upd,
                    staging_dir,
                    filename=f"{plugin.slug}.json",
                )
                has_files = True
            else:
                parsed = parse_plugin_json_package(data, filename=f"{plugin.slug}.json")
    except ValueError as exc:
        shutil.rmtree(staging_dir, ignore_errors=True)
        raise HTTPException(status_code=400, detail=str(exc)) from exc

    new_rel = old_storage_rel
    new_hash = old_hash
    if has_files:
        new_rel, new_hash, _ = _commit_staging_dir_to_cas_blob(staging_dir)
        plugin.storage_dir = new_rel
        plugin.content_hash = new_hash
    else:
        shutil.rmtree(staging_dir, ignore_errors=True)
    changed = (parsed["version"] != old_version) or (bool(new_hash) and new_hash != old_hash)

    plugin.version = parsed["version"]
    plugin.author = parsed["author"]
    plugin.description = parsed["description"] or plugin.description
    plugin.manifest_json = json.dumps(parsed["manifest"], ensure_ascii=False)
    plugin.entry_js = parsed["entry_js"]
    plugin.entry_css = parsed["entry_css"]
    if changed and new_hash:
        shared_pkg, _ = _register_shared_library_package(
            db,
            parsed=parsed,
            uploader=current_user,
            storage_dir=new_rel,
            content_hash=new_hash,
            source_type=plugin.source_type,
            source_url=plugin.source_url,
        )
        if shared_pkg is not None:
            plugin.shared_package_id = shared_pkg.id
    plugin.logs_json = append_plugin_log_entry(
        plugin.logs_json,
        stage="update",
        message=f"检查更新完成：v{old_version} -> v{plugin.version}" if changed else f"已是最新版本 v{plugin.version}",
    )
    plugin.updated_at = datetime.now(timezone.utc)
    db.commit()
    if old_storage_rel and old_storage_rel != plugin.storage_dir:
        _cleanup_plugin_storage_if_unreferenced(db, old_storage_rel)
    db.refresh(plugin)
    return {
        "updated": changed,
        "message": f"已更新至 v{plugin.version}" if changed else f"当前已是最新版本 v{plugin.version}",
        "plugin": _serialize_plugin(plugin, include_detail=True, include_sandbox_url=True),
    }


@router.post("/{plugin_id}/import-settings")
def import_plugin_settings_backup(
    plugin_id: str,
    req: ImportPluginSettingsRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """将插件设置备份 JSON 导入并合并至指定已安装插件的 extension_settings 中。"""
    plugin = db.get(UserPlugin, plugin_id)
    if plugin is None or plugin.user_id != current_user.id:
        raise HTTPException(status_code=404, detail="插件不存在")

    incoming: Optional[Dict[str, Any]] = None
    if req.settings is not None:
        incoming = dict(req.settings)
    elif req.rawJson and req.rawJson.strip():
        try:
            decoded = json.loads(req.rawJson.lstrip("\ufeff"))
        except Exception as exc:
            raise HTTPException(status_code=400, detail=f"设置备份 JSON 解析失败：{exc}") from exc
        if not isinstance(decoded, dict):
            raise HTTPException(status_code=400, detail="设置备份 JSON 顶层必须是对象（{...}）")
        incoming = decoded
    if not incoming:
        raise HTTPException(status_code=400, detail="未提供有效的配置内容")

    try:
        existing = json.loads(plugin.settings_json or "{}")
        if not isinstance(existing, dict):
            existing = {}
    except Exception:
        existing = {}

    merged = {**existing, **incoming} if req.merge else incoming
    plugin.settings_json = json.dumps(merged, ensure_ascii=False)
    plugin.logs_json = append_plugin_log_entry(
        plugin.logs_json,
        stage="settings_import",
        message=f"已导入配置备份（{len(incoming)} 项配置键）",
    )
    plugin.updated_at = datetime.now(timezone.utc)
    db.commit()
    db.refresh(plugin)
    return {"plugin": _serialize_plugin(plugin, include_detail=True, include_sandbox_url=True)}


@router.get("/{plugin_id}/export-settings")
def export_plugin_settings_backup(
    plugin_id: str,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    plugin = db.get(UserPlugin, plugin_id)
    if plugin is None or plugin.user_id != current_user.id:
        raise HTTPException(status_code=404, detail="插件不存在")
    try:
        settings_obj = json.loads(plugin.settings_json or "{}")
        if not isinstance(settings_obj, dict):
            settings_obj = {}
    except Exception:
        settings_obj = {}
    return {
        "filename": f"{plugin.name}-设置备份.json",
        "exportJson": json.dumps(settings_obj, ensure_ascii=False, indent=2),
    }


@router.delete("/{plugin_id}")
def uninstall_user_plugin(
    plugin_id: str,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    plugin = db.get(UserPlugin, plugin_id)
    if plugin is None or plugin.user_id != current_user.id:
        raise HTTPException(status_code=404, detail="插件不存在")

    old_storage_rel = plugin.storage_dir
    db.delete(plugin)
    db.commit()
    if old_storage_rel:
        _cleanup_plugin_storage_if_unreferenced(db, old_storage_rel)
    return {"ok": True, "deletedId": plugin_id}


# ─────────────────── 2. SillyTavern 兼容沙盒运行时 ───────────────────


def _list_accessible_user_worldbooks(
    db: Session,
    user: User,
) -> List[WorldbookPackage]:
    downloaded = db.scalars(
        select(WorldbookPackage)
        .join(
            UserWorldbookDownload,
            UserWorldbookDownload.worldbook_id == WorldbookPackage.id,
        )
        .where(UserWorldbookDownload.user_id == user.id)
        .limit(60)
    ).all()
    owned = db.scalars(
        select(WorldbookPackage)
        .where(WorldbookPackage.creator_id == user.id)
        .limit(60)
    ).all()
    by_id: Dict[str, WorldbookPackage] = {}
    for wb in [*owned, *downloaded]:
        if wb.id not in by_id and (wb.title or "").strip():
            by_id[wb.id] = wb
    return list(by_id.values())


def _worldbook_entries_to_sandbox_formats(raw_entries_json: str) -> tuple[List[Dict[str, Any]], Dict[str, Any]]:
    try:
        raw_list = json.loads(raw_entries_json or "[]")
        if not isinstance(raw_list, list):
            raw_list = []
    except Exception:
        raw_list = []
    th_entries: List[Dict[str, Any]] = []
    st_entries: Dict[str, Any] = {}
    for idx, item in enumerate(raw_list):
        if not isinstance(item, dict):
            continue
        uid = int(item.get("uid", idx)) if str(item.get("uid", idx)).isdigit() else idx
        title = str(item.get("title") or item.get("comment") or f"词条 {idx + 1}")
        content = str(item.get("content") or "")
        enabled = item.get("enabled", True) is not False and not bool(item.get("disable", False))
        constant = bool(item.get("constant", False))
        raw_keys = item.get("keywords") or item.get("key") or item.get("keys") or []
        if isinstance(raw_keys, str):
            keys = [k.strip() for k in raw_keys.replace("，", ",").split(",") if k.strip()]
        elif isinstance(raw_keys, list):
            keys = [str(k).strip() for k in raw_keys if str(k).strip()]
        else:
            keys = []
        raw_sec = item.get("secondaryKeywords") or item.get("keysecondary") or []
        if isinstance(raw_sec, str):
            sec_keys = [k.strip() for k in raw_sec.replace("，", ",").split(",") if k.strip()]
        elif isinstance(raw_sec, list):
            sec_keys = [str(k).strip() for k in raw_sec if str(k).strip()]
        else:
            sec_keys = []
        order = int(item.get("order", item.get("insertion_order", 100)) or 100)
        depth = int(item.get("depth", 4) or 4)
        prob = int(item.get("probability", 100) or 100)
        pos_num = int(item.get("position", 0) or 0) if str(item.get("position", 0)).isdigit() else 0
        pos_type = "at_depth" if pos_num == 4 else ("after_character_definition" if pos_num == 1 else "before_character_definition")
        th_entries.append(
            {
                "uid": uid,
                "name": title,
                "enabled": enabled,
                "strategy": {
                    "type": "constant" if constant else "selective",
                    "keys": keys,
                    "keys_secondary": {
                        "logic": "and_any",
                        "keys": sec_keys,
                    },
                    "scan_depth": "same_as_global",
                },
                "position": {
                    "type": pos_type,
                    "role": "system",
                    "depth": depth,
                    "order": order,
                },
                "content": content,
                "probability": prob,
                "recursion": {
                    "prevent_incoming": bool(item.get("excludeRecursion", False)),
                    "prevent_outgoing": bool(item.get("preventRecursion", False)),
                    "delay_until": None,
                },
                "effect": {"sticky": None, "cooldown": None, "delay": None},
            }
        )
        st_entries[str(uid)] = {
            "uid": uid,
            "key": keys,
            "keysecondary": sec_keys,
            "comment": title,
            "content": content,
            "constant": constant,
            "selective": not constant,
            "order": order,
            "position": pos_num,
            "disable": not enabled,
            "depth": depth,
            "probability": prob,
        }
    return th_entries, st_entries


def _sandbox_worldbook_entries_to_internal(
    entries: Optional[List[Dict[str, Any]]] = None,
    st_entries: Optional[Dict[str, Any]] = None,
) -> List[Dict[str, Any]]:
    raw_items: List[Dict[str, Any]] = []
    if isinstance(entries, list):
        raw_items = [x for x in entries if isinstance(x, dict)]
    elif isinstance(st_entries, dict):
        raw_items = [x for x in st_entries.values() if isinstance(x, dict)]

    out: List[Dict[str, Any]] = []
    for idx, item in enumerate(raw_items[:400]):
        strat = item.get("strategy") if isinstance(item.get("strategy"), dict) else {}
        pos = item.get("position") if isinstance(item.get("position"), dict) else {}
        title = str(item.get("name") or item.get("title") or item.get("comment") or f"词条 {idx + 1}").strip()[:120]
        content = str(item.get("content") or "")
        if "enabled" in item:
            enabled = bool(item.get("enabled"))
        elif "disable" in item:
            enabled = not bool(item.get("disable"))
        else:
            enabled = True
        if strat:
            constant = str(strat.get("type") or "").strip().lower() == "constant"
            raw_keys = strat.get("keys") or []
            sec_obj = strat.get("keys_secondary") if isinstance(strat.get("keys_secondary"), dict) else {}
            raw_sec = sec_obj.get("keys") or []
        else:
            constant = bool(item.get("constant", False))
            raw_keys = item.get("keywords") or item.get("key") or item.get("keys") or []
            raw_sec = item.get("secondaryKeywords") or item.get("keysecondary") or []
        keys = [str(k).strip() for k in raw_keys if str(k).strip()] if isinstance(raw_keys, list) else [k.strip() for k in str(raw_keys).replace("，", ",").split(",") if k.strip()]
        sec_keys = [str(k).strip() for k in raw_sec if str(k).strip()] if isinstance(raw_sec, list) else [k.strip() for k in str(raw_sec).replace("，", ",").split(",") if k.strip()]
        order = int(pos.get("order", item.get("order", item.get("insertion_order", 100))) or 100)
        depth = int(pos.get("depth", item.get("depth", 4)) or 4)
        prob = int(item.get("probability", 100) or 100)
        out.append(
            {
                "uid": int(item.get("uid", idx)) if str(item.get("uid", idx)).isdigit() else idx,
                "title": title,
                "keywords": keys,
                "secondaryKeywords": sec_keys,
                "content": content,
                "constant": constant,
                "enabled": enabled,
                "order": order,
                "depth": depth,
                "probability": max(0, min(100, prob)),
            }
        )
    return out


def _serialize_preset_for_sandbox(
    pr: PromptPreset,
    *,
    include_prompts: bool = True,
) -> Dict[str, Any]:
    try:
        p_sampling = normalize_sampling(json.loads(pr.sampling_json or "{}"))
    except Exception:
        p_sampling = normalize_sampling({})
    if include_prompts:
        try:
            p_prompts = normalize_prompts(json.loads(pr.prompts_json or "[]"))
        except Exception:
            p_prompts = normalize_prompts([])
        st_prompts, prompt_order = serialize_preset_prompts_for_st_sandbox(p_prompts)
        rx_scripts = p_sampling.get("regex_scripts") if isinstance(p_sampling.get("regex_scripts"), list) else []
    else:
        st_prompts, prompt_order, rx_scripts = [], [], []
    return {
        "id": pr.id,
        "name": pr.name,
        "isOfficial": bool(pr.is_official),
        "promptsLoaded": bool(include_prompts),
        "sampling": p_sampling,
        "settings": p_sampling,
        "prompts": st_prompts,
        "prompt_order": prompt_order,
        "extensions": {"regex_scripts": rx_scripts},
    }


def _build_sandbox_state_payload(
    db: Session,
    plugin: UserPlugin,
    user: User,
    character_id: str = "",
    *,
    for_host_boot: bool = False,
) -> Dict[str, Any]:
    conn_channel, active_model, _ = _resolve_sandbox_main_connection(db, user)
    char_name = ""
    character_card: Optional[Dict[str, Any]] = None
    active_preset_id = (getattr(user, "default_preset_id", "") or "").strip() or "preset_default"
    recent_chat: List[Dict[str, Any]] = []
    bound_wb_ids: List[str] = []
    session_max_context = 128000
    acu_tables: Dict[str, Any] = {}
    if character_id:
        ch = db.get(Character, character_id)
        if ch is not None and (ch.is_official or ch.owner_id == user.id):
            char_name = ch.name
            character_card = {
                "id": ch.id,
                "name": ch.name or "",
                "title": ch.title or "",
                "tagline": ch.tagline or "",
                "description": (ch.system_persona or "")[:12000],
                "personality": (ch.tagline or ch.title or "")[:2000],
                "scenario": (ch.initial_location or "")[:1000],
                "first_mes": (ch.opening_message or "")[:6000],
                "avatar": (getattr(ch, "avatar_url", "") or "")[:512],
            }
            sess = db.scalar(
                select(ChatSession).where(
                    ChatSession.user_id == user.id,
                    ChatSession.character_id == ch.id,
                )
            )
            if sess is not None:
                if int(getattr(sess, "context_limit_tokens", 0) or 0) > 0:
                    session_max_context = int(sess.context_limit_tokens)
                mdb_for_acu = normalize_memory_db_config(getattr(sess, "memory_db_json", "{}"))
                acu_tables = get_effective_session_acu_sheets(mdb_for_acu)
                if (sess.preset_id or "").strip():
                    active_preset_id = sess.preset_id.strip()
                try:
                    raw_bound = json.loads(sess.bound_worldbooks_json or "[]")
                    if isinstance(raw_bound, list):
                        for b in raw_bound:
                            if isinstance(b, dict) and b.get("enabled", True) is not False and b.get("worldbookId"):
                                bound_wb_ids.append(str(b["worldbookId"]))
                except Exception:
                    pass
                chat_limit = 30 if for_host_boot else 160
                rows = db.scalars(
                    select(ChatMessageEntity)
                    .where(ChatMessageEntity.chat_id == sess.id)
                    .order_by(ChatMessageEntity.seq.desc())
                    .limit(chat_limit)
                ).all()
                for row in reversed(rows):
                    try:
                        branches = json.loads(row.branches_json or '[""]')
                        if not isinstance(branches, list) or not branches:
                            branches = [""]
                        branches_str = [str(b or "") for b in branches]
                        idx = max(0, min(int(row.active_branch_index or 0), len(branches_str) - 1))
                        text = branches_str[idx]
                    except Exception:
                        branches_str = [""]
                        idx = 0
                        text = ""
                    try:
                        meta_obj = json.loads(getattr(row, "meta_json", "{}") or "{}")
                        is_hidden = bool(isinstance(meta_obj, dict) and meta_obj.get("is_hidden", False))
                    except Exception:
                        is_hidden = False
                    if for_host_boot:
                        trimmed_text = text[:3500]
                        recent_chat.append(
                            {
                                "id": row.id,
                                "seq": int(row.seq or 0),
                                "name": user.nickname if row.role == "user" else char_name,
                                "is_user": row.role == "user",
                                "is_system": is_hidden,
                                "is_hidden": is_hidden,
                                "mes": trimmed_text,
                                "swipes": [trimmed_text],
                                "swipe_id": 0,
                                "send_date": row.created_at.isoformat() if row.created_at else "",
                            }
                        )
                    else:
                        recent_chat.append(
                            {
                                "id": row.id,
                                "seq": int(row.seq or 0),
                                "name": user.nickname if row.role == "user" else char_name,
                                "is_user": row.role == "user",
                                "is_system": is_hidden,
                                "is_hidden": is_hidden,
                                "mes": text,
                                "swipes": branches_str,
                                "swipe_id": idx,
                                "send_date": row.created_at.isoformat() if row.created_at else "",
                            }
                        )

    preset_rows = db.scalars(
        select(PromptPreset)
        .where(
            or_(
                PromptPreset.is_official.is_(True),
                PromptPreset.owner_id == user.id,
            )
        )
        .order_by(PromptPreset.is_official.desc(), PromptPreset.updated_at.desc())
        .limit(40)
    ).all()
    preset_summaries: List[Dict[str, Any]] = []
    active_preset_name = ""
    # 先确定实际生效的预设 ID：若用户默认预设 ID 不在列表中，提前回退到首条预设，避免首屏误发 prompts=[]
    effective_active_preset_id = active_preset_id
    if preset_rows and not any(pr.id == effective_active_preset_id for pr in preset_rows):
        effective_active_preset_id = preset_rows[0].id
        active_preset_id = effective_active_preset_id
    # 首屏 host.html 仅内联当前激活预设的完整 prompts，其余预设按需拉取，立减 70%+ 内联体积并加速首帧启动
    for pr in preset_rows:
        is_active = pr.id == effective_active_preset_id
        if is_active:
            active_preset_name = pr.name
        include_full = True if not for_host_boot else is_active
        preset_summaries.append(
            _serialize_preset_for_sandbox(pr, include_prompts=include_full)
        )
    if not active_preset_name and preset_summaries:
        active_preset_name = preset_summaries[0]["name"]
        active_preset_id = preset_summaries[0]["id"]

    try:
        settings_obj = json.loads(plugin.settings_json or "{}")
        if not isinstance(settings_obj, dict):
            settings_obj = {}
    except Exception:
        settings_obj = {}
    try:
        hooks_obj = normalize_plugin_hooks(json.loads(plugin.hooks_json or "{}"))
    except Exception:
        hooks_obj = normalize_plugin_hooks({})

    try:
        manifest_obj = json.loads(plugin.manifest_json or "{}")
        if not isinstance(manifest_obj, dict):
            manifest_obj = {}
    except Exception:
        manifest_obj = {}

    user_wbs = _list_accessible_user_worldbooks(db, user)
    wb_by_id = {wb.id: wb for wb in user_wbs}
    wb_names = [wb.title for wb in user_wbs]
    bound_wb_names = [wb_by_id[wid].title for wid in bound_wb_ids if wid in wb_by_id]

    # 全量同步墨屿原生结构化记忆库：暴露虚拟世界书（含全部 AM0001..AMxxxx 编年史）、ACU 只读编年史表与元数据
    native_memory_bundle = load_session_native_memory_bundle(db, user, character_id=character_id)
    virtual_wb_name = str(native_memory_bundle.get("worldbookName") or "")
    if native_memory_bundle.get("hasData") and virtual_wb_name:
        if virtual_wb_name not in wb_names:
            wb_names.append(virtual_wb_name)
        if virtual_wb_name not in bound_wb_names:
            bound_wb_names.append(virtual_wb_name)
        acu_tables = augment_acu_tables_with_native_memory(acu_tables, native_memory_bundle)

    memory_vault_meta = {
        "hasData": bool(native_memory_bundle.get("hasData")),
        "virtualWorldbookName": virtual_wb_name,
        "worldlineId": native_memory_bundle.get("worldlineId", "wl_main"),
        "totalEntries": int(native_memory_bundle.get("totalEntries") or 0),
        "storyCount": len(native_memory_bundle.get("storyEntries") or []),
        "directiveCount": len(native_memory_bundle.get("writingDirectives") or []),
        "hasMacroSummary": bool(native_memory_bundle.get("macroSummary")),
        "customTableCount": len(native_memory_bundle.get("customTables") or []),
    }

    default_llm_model, sandbox_llm_models = list_sandbox_available_llm_models(db, user)
    sandbox_llm_default = {
        "ready": bool(sandbox_llm_models) or conn_channel != "none",
        "baseUrlPath": f"/api/plugins/sandbox/{plugin.id}/llm/v1",
        "model": default_llm_model,
        "models": [
            {
                "id": m["id"],
                "displayName": m.get("display_name") or m["id"],
                "channel": m.get("channel") or "",
            }
            for m in sandbox_llm_models[:30]
        ],
    }

    meta_bucket = settings_obj.get("__chatMetadata")
    meta_key = character_id or "_global"
    chat_metadata = (
        dict(meta_bucket[meta_key])
        if isinstance(meta_bucket, dict) and isinstance(meta_bucket.get(meta_key), dict)
        else {}
    )

    payload_out: Dict[str, Any] = {
        "pluginId": plugin.id,
        "slug": plugin.slug,
        "pluginName": plugin.name,
        "version": plugin.version,
        "scriptId": str(manifest_obj.get("scriptId") or plugin.id),
        "scriptKind": str(manifest_obj.get("scriptKind") or ""),
        "scriptButtons": manifest_obj.get("scriptButtons") if isinstance(manifest_obj.get("scriptButtons"), list) else [],
        "activeModel": active_model,
        "mainConnectionReady": conn_channel != "none",
        "mainConnectionChannel": conn_channel,
        "userName": user.nickname or "旅人",
        "characterId": character_id,
        "characterName": char_name,
        "characterCard": character_card,
        "activePresetId": active_preset_id,
        "activePresetName": active_preset_name,
        "presets": preset_summaries,
        "worldbookNames": wb_names,
        "boundWorldbookNames": bound_wb_names,
        "settings": settings_obj,
        "chatMetadata": chat_metadata,
        "hooks": hooks_obj,
        "chat": recent_chat,
        "maxContext": session_max_context,
        "acuTables": acu_tables,
        "memoryVaultMeta": memory_vault_meta,
        "sandboxLlmDefault": sandbox_llm_default,
    }
    if not for_host_boot:
        payload_out["memoryVault"] = native_memory_bundle
    return payload_out


@router.get("/sandbox/{plugin_id}/state")
def get_sandbox_plugin_state(
    plugin_id: str,
    characterId: str = Query(default=""),
    lite: bool = Query(default=False),
    stoken: Optional[str] = Query(default=None),
    x_plugin_sandbox_token: Optional[str] = Header(default=None, alias="X-Plugin-Sandbox-Token"),
    moyu_plg_stoken: Optional[str] = Cookie(default=None, alias=_SANDBOX_COOKIE_NAME),
    db: Session = Depends(get_db),
):
    plugin, user, _ = _require_sandbox_plugin(
        db,
        plugin_id,
        stoken_query=stoken,
        stoken_header=x_plugin_sandbox_token,
        stoken_cookie=moyu_plg_stoken,
    )
    if lite:
        return _build_sandbox_lightweight_state(plugin)
    return _build_sandbox_state_payload(db, plugin, user, character_id=characterId)


def _build_sandbox_lightweight_state(plugin: UserPlugin) -> Dict[str, Any]:
    """用于 PUT /state 写回后的轻量响应（~2KB，跳过 40 个预设与历史聊天全量查询，提速 30x 消除沙盒交互卡顿）。"""
    try:
        settings_obj = json.loads(plugin.settings_json or "{}")
        if not isinstance(settings_obj, dict):
            settings_obj = {}
    except Exception:
        settings_obj = {}
    try:
        hooks_obj = normalize_plugin_hooks(json.loads(plugin.hooks_json or "{}"))
    except Exception:
        hooks_obj = normalize_plugin_hooks({})
    return {
        "pluginId": plugin.id,
        "slug": plugin.slug,
        "pluginName": plugin.name,
        "version": plugin.version,
        "settings": settings_obj,
        "hooks": hooks_obj,
    }


@router.put("/sandbox/{plugin_id}/state")
def sync_sandbox_plugin_state(
    plugin_id: str,
    req: SandboxStateSyncRequest,
    stoken: Optional[str] = Query(default=None),
    x_plugin_sandbox_token: Optional[str] = Header(default=None, alias="X-Plugin-Sandbox-Token"),
    moyu_plg_stoken: Optional[str] = Cookie(default=None, alias=_SANDBOX_COOKIE_NAME),
    db: Session = Depends(get_db),
):
    plugin, user, _ = _require_sandbox_plugin(
        db,
        plugin_id,
        stoken_query=stoken,
        stoken_header=x_plugin_sandbox_token,
        stoken_cookie=moyu_plg_stoken,
    )
    if req.settings is not None:
        try:
            old_settings = json.loads(plugin.settings_json or "{}")
            if not isinstance(old_settings, dict):
                old_settings = {}
        except Exception:
            old_settings = {}
        merged_settings = merge_protected_ny_bagu_stats(old_settings, req.settings)
        serialized_settings = json.dumps(merged_settings, ensure_ascii=False)
        if len(serialized_settings.encode("utf-8")) > 4 * 1024 * 1024:
            raise HTTPException(
                status_code=413,
                detail="插件设置存储体积超过 4 MB 上限，请清理插件缓存数据后再试",
            )
        plugin.settings_json = serialized_settings
    if req.hooks is not None:
        if req.mergeHooks:
            try:
                current = normalize_plugin_hooks(json.loads(plugin.hooks_json or "{}"))
            except Exception:
                current = normalize_plugin_hooks({})
            merged = {**current}
            for key in ("promptInjections", "regexRules", "slashCommands"):
                if key in req.hooks and isinstance(req.hooks[key], list):
                    merged[key] = req.hooks[key]
            if isinstance(req.hooks.get("macros"), dict):
                merged["macros"] = {**current.get("macros", {}), **req.hooks["macros"]}
            if isinstance(req.hooks.get("requestOverrides"), dict):
                cur_ov = current.get("requestOverrides", {})
                incoming_ov = dict(req.hooks["requestOverrides"])
                merged_ov = {**cur_ov, **incoming_ov}
                # 当插件初次从沙盒同步活跃运行指令且此前尚未配置过任何覆盖项时，自动放行覆盖开关，
                # 避免双马尾等沙盒脚本配置完毕后仍因初始默认 respectTavernSettings=True 而无法生效
                cur_had_active = has_active_request_overrides(cur_ov)
                inc_has_active = has_active_request_overrides(incoming_ov)
                if "respectTavernSettings" not in incoming_ov and not cur_had_active and inc_has_active:
                    merged_ov["respectTavernSettings"] = False
                merged["requestOverrides"] = merged_ov
            normalized = normalize_plugin_hooks(merged)
        else:
            normalized = normalize_plugin_hooks(req.hooks)
        plugin.hooks_json = json.dumps(normalized, ensure_ascii=False)
        if plugin.entry_js:
            plugin.runtime_type = "hybrid"
    if req.logMessage and req.logMessage.strip():
        plugin.logs_json = append_plugin_log_entry(
            plugin.logs_json,
            level=req.logLevel,
            stage=req.logStage,
            message=req.logMessage.strip(),
        )
    plugin.updated_at = datetime.now(timezone.utc)
    db.commit()
    db.refresh(plugin)
    return {"ok": True, "state": _build_sandbox_lightweight_state(plugin)}


def _render_sandbox_host_html(
    *,
    plugin: UserPlugin,
    initial_state: Dict[str, Any],
    stoken: str,
    theme: str,
    floating: bool = False,
    docked: bool = False,
) -> str:
    is_light = theme.strip().lower() == "light"
    safe_title = html.escape(plugin.name)
    safe_slug = quote(plugin.slug, safe="-_")
    entry_js_rel = plugin.entry_js.lstrip("/")
    entry_css_rel = plugin.entry_css.lstrip("/")
    css_tag = (
        f'<link rel="stylesheet" href="./scripts/extensions/third-party/{safe_slug}/{quote(entry_css_rel, safe="/-_.")}" />'
        if entry_css_rel
        else ""
    )
    use_es_module = True
    js_tags_list: List[str] = []
    manifest_obj = {}
    try:
        manifest_obj = json.loads(plugin.manifest_json or "{}")
    except Exception:
        manifest_obj = {}
    bundle_scripts = manifest_obj.get("bundleScripts") if isinstance(manifest_obj, dict) else None
    base_dir = _plugin_storage_path(plugin)

    def _file_is_esm(file_path: Path) -> bool:
        try:
            st = file_path.stat()
            cache_key = (str(file_path), int(st.st_mtime_ns), int(st.st_size))
            cached_esm = _ESM_DETECTION_CACHE.get(cache_key)
            if cached_esm is not None:
                return cached_esm
            sample_js = file_path.read_text(encoding="utf-8-sig", errors="ignore")[: 2 * 1024 * 1024]
            is_esm = bool(_ES_MODULE_SYNTAX_RE.search(sample_js))
            if len(_ESM_DETECTION_CACHE) >= 128:
                _ESM_DETECTION_CACHE.clear()
            _ESM_DETECTION_CACHE[cache_key] = is_esm
            return is_esm
        except Exception:
            return True

    # 多脚本酒馆助手组合包（如 Aphrodite 角色监控·计算 + 状态栏）：若全部子脚本均为经典非 ESM 脚本，
    # 直接按序以独立经典 <script> 加载（配合服务端 __MOYU_SAFE_WIN__ IIFE 隔离局部作用域与防父页面逃逸），
    # 避免强行用 ESM 严格模式加载非严格脚本。
    if isinstance(bundle_scripts, list) and len(bundle_scripts) > 1 and base_dir is not None:
        resolved_subs: List[tuple[str, bool]] = []
        all_found = True
        for sub in bundle_scripts:
            rel = str((sub or {}).get("file") or "").lstrip("/") if isinstance(sub, dict) else ""
            if not rel:
                all_found = False
                break
            sub_path = (base_dir / rel).resolve()
            if not sub_path.is_relative_to(base_dir.resolve()) or not sub_path.is_file():
                all_found = False
                break
            resolved_subs.append((rel, _file_is_esm(sub_path)))
        if all_found and resolved_subs and all(not is_esm for _, is_esm in resolved_subs):
            for rel, _ in resolved_subs:
                js_tags_list.append(
                    f'<script src="./scripts/extensions/third-party/{safe_slug}/{quote(rel, safe="/-_.")}"></script>'
                )

    if not js_tags_list and entry_js_rel:
        if base_dir is not None:
            entry_file = (base_dir / entry_js_rel).resolve()
            if entry_file.is_relative_to(base_dir.resolve()) and entry_file.is_file():
                use_es_module = _file_is_esm(entry_file)
        script_type_attr = ' type="module"' if use_es_module else ""
        js_tags_list.append(
            f'<script{script_type_attr} src="./scripts/extensions/third-party/{safe_slug}/{quote(entry_js_rel, safe="/-_.")}"></script>'
        )
    js_tag = "\n  ".join(js_tags_list)
    state_json = json.dumps(initial_state, ensure_ascii=False).replace("</", "<\\/")
    token_json = json.dumps(stoken)

    bg_color = "#f6f7fb" if is_light else "#12151f"
    fg_color = "#1f2430" if is_light else "#e8ecf5"
    panel_bg = "#ffffff" if is_light else "#1a1f2e"
    border_color = "rgba(31,36,48,0.12)" if is_light else "rgba(255,255,255,0.12)"
    banner_display = "none" if (floating or docked) else "flex"
    body_pad = "6px" if docked else ("10px" if floating else "14px")
    is_floating_js = "true" if floating else "false"
    is_docked_js = "true" if docked else "false"

    return f"""<!DOCTYPE html>
<html lang="zh-CN">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1.0" />
  <title>{safe_title} - 墨屿沙盒</title>
  <style>
    :root {{
      --SmartThemeBodyColor: {fg_color};
      --SmartThemeEmColor: #fb7299;
      --SmartThemeUnderlineColor: #60a5fa;
      --SmartThemeQuoteColor: #34d399;
      --SmartThemeBlurTintColor: {panel_bg};
      --SmartThemeChatTintColor: {bg_color};
      --SmartThemeBorderColor: {border_color};
      color-scheme: {"light" if is_light else "dark"};
    }}
    * {{ box-sizing: border-box; }}
    html, body {{
      min-height: 100%;
      overflow-x: hidden;
      -webkit-overflow-scrolling: touch;
      scroll-behavior: auto;
    }}
    html.moyu-dragging-scrollbar, html.moyu-dragging-scrollbar * {{
      user-select: none !important;
      -webkit-user-select: none !important;
      cursor: grabbing !important;
    }}
    /* 清晰易抓取的桌面端自定义滚动条，配合下方 JS 滚轮与拖拽护航确保电脑端 100% 顺滑可控 */
    ::-webkit-scrollbar {{
      width: 11px;
      height: 11px;
    }}
    ::-webkit-scrollbar-track {{
      background: {"rgba(31,36,48,0.05)" if is_light else "rgba(255,255,255,0.04)"};
      border-radius: 999px;
    }}
    ::-webkit-scrollbar-thumb {{
      background: {"rgba(31,36,48,0.28)" if is_light else "rgba(255,255,255,0.24)"};
      border-radius: 999px;
      border: 2px solid transparent;
      background-clip: content-box;
      min-height: 28px;
    }}
    ::-webkit-scrollbar-thumb:hover {{
      background: {"rgba(251,114,153,0.65)" if is_light else "rgba(251,114,153,0.72)"};
      border: 2px solid transparent;
      background-clip: content-box;
    }}
    ::-webkit-scrollbar-corner {{
      background: transparent;
    }}
    /* 页面内自定义下拉选择弹层（替代 Windows WebView2 离屏合成模式下会一闪一闪弹出的系统原生 <select> 弹窗） */
    #moyu_select_popover {{
      position: fixed;
      z-index: 2147483645;
      min-width: 150px;
      max-width: min(360px, calc(100vw - 16px));
      max-height: 260px;
      overflow-y: auto;
      overflow-x: hidden;
      padding: 5px;
      border-radius: 12px;
      background: {panel_bg};
      color: {fg_color};
      border: 1px solid {"rgba(31,36,48,0.18)" if is_light else "rgba(255,255,255,0.18)"};
      box-shadow: 0 14px 36px rgba(0, 0, 0, {"0.20" if is_light else "0.52"});
      display: none;
    }}
    .moyu-select-group {{
      padding: 5px 8px 3px;
      font-size: 11px;
      font-weight: 700;
      opacity: 0.6;
    }}
    .moyu-select-opt {{
      display: flex;
      align-items: center;
      justify-content: space-between;
      gap: 8px;
      padding: 7px 10px;
      border-radius: 8px;
      font-size: 12.8px;
      line-height: 1.35;
      cursor: pointer;
      user-select: none;
      word-break: break-word;
    }}
    .moyu-select-opt:hover {{
      background: rgba(251, 114, 153, 0.16);
    }}
    .moyu-select-opt.selected {{
      background: rgba(251, 114, 153, 0.24);
      font-weight: 700;
    }}
    .moyu-select-opt.disabled {{
      opacity: 0.42;
      pointer-events: none;
    }}
    /* 页面内轻量悬浮提示（替代 WebView2 离屏合成模式下会闪出到左上角的系统原生 title tooltip 窗口） */
    #moyu_dom_tooltip {{
      position: fixed;
      z-index: 2147483644;
      max-width: min(280px, calc(100vw - 16px));
      padding: 5px 9px;
      border-radius: 8px;
      font-size: 11.8px;
      line-height: 1.4;
      color: #fff;
      background: rgba(15, 20, 32, 0.94);
      border: 1px solid rgba(255, 255, 255, 0.16);
      box-shadow: 0 8px 20px rgba(0, 0, 0, 0.36);
      pointer-events: none;
      display: none;
      word-break: break-word;
    }}
    #extensions_settings, #extensions_settings2, #form_sheld, #sheld, #chat, #right-nav-panel, #left-nav-panel {{
      contain: layout style;
    }}
    body {{
      margin: 0;
      padding: {body_pad};
      background: {bg_color};
      color: {fg_color};
      font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", "PingFang SC", "Microsoft YaHei", sans-serif;
      font-size: 13.5px;
      line-height: 1.5;
    }}
    .moyu-sandbox-banner {{
      display: {banner_display};
      align-items: center;
      justify-content: space-between;
      gap: 10px;
      padding: 8px 12px;
      margin-bottom: 10px;
      border-radius: 12px;
      background: {panel_bg};
      border: 1px solid {border_color};
      font-size: 12px;
    }}
    .moyu-sandbox-pill {{
      display: inline-flex;
      align-items: center;
      gap: 6px;
      padding: 2px 9px;
      border-radius: 999px;
      background: rgba(16, 185, 129, 0.16);
      color: #10b981;
      font-weight: 600;
    }}
    #moyu_float_helper:empty, #moyu_script_buttons_bar:empty {{ display: none; }}
    #moyu_script_buttons_bar {{
      display: flex;
      align-items: center;
      flex-wrap: wrap;
      gap: 8px;
      margin-bottom: 10px;
      padding: 8px 10px;
      border-radius: 10px;
      background: rgba(16, 185, 129, 0.10);
      border: 1px solid rgba(16, 185, 129, 0.30);
      font-size: 12px;
    }}
    #moyu_script_buttons_bar button {{
      border: none;
      border-radius: 8px;
      padding: 5px 12px;
      background: #10b981;
      color: #052e16;
      font-size: 12.2px;
      font-weight: 700;
      cursor: pointer;
    }}
    #moyu_docked_reopen_card {{
      display: none;
      margin: 28px auto;
      max-width: 280px;
      padding: 18px 16px;
      border-radius: 14px;
      background: {panel_bg};
      border: 1px solid {border_color};
      text-align: center;
      box-shadow: 0 8px 24px rgba(0, 0, 0, {"0.10" if is_light else "0.28"});
    }}
    #moyu_docked_reopen_card .title {{
      font-size: 13.5px;
      font-weight: 700;
      margin-bottom: 6px;
    }}
    #moyu_docked_reopen_card .desc {{
      font-size: 12px;
      opacity: 0.72;
      margin-bottom: 12px;
      line-height: 1.45;
    }}
    #moyu_docked_reopen_card button {{
      border: none;
      border-radius: 10px;
      padding: 7px 16px;
      background: #fb7299;
      color: #fff;
      font-size: 12.5px;
      font-weight: 700;
      cursor: pointer;
    }}
    #moyu_docked_reopen_card .secondary-btn {{
      background: rgba(148, 163, 184, 0.2);
      color: {fg_color};
      margin-left: 8px;
    }}
    /* 沙盒首屏即时加载骨架：避免切到 NDE 等重型插件时出现整屏死黑 */
    #moyu_boot_splash {{
      position: fixed;
      inset: 0;
      z-index: 2147483620;
      display: flex;
      flex-direction: column;
      align-items: center;
      justify-content: center;
      gap: 12px;
      padding: 20px;
      background: {bg_color};
      color: {fg_color};
      transition: opacity 0.22s ease, visibility 0.22s ease;
    }}
    #moyu_boot_splash.moyu-splash-hidden {{
      opacity: 0;
      visibility: hidden;
      pointer-events: none;
    }}
    .moyu-boot-spinner {{
      width: 28px;
      height: 28px;
      border-radius: 999px;
      border: 2.5px solid {"rgba(31,36,48,0.14)" if is_light else "rgba(255,255,255,0.16)"};
      border-top-color: #fb7299;
      animation: moyuBootSpin 0.8s linear infinite;
    }}
    .moyu-boot-title {{
      font-size: 13.5px;
      font-weight: 700;
      letter-spacing: 0.2px;
    }}
    .moyu-boot-sub {{
      font-size: 11.8px;
      opacity: 0.68;
      text-align: center;
      max-width: 240px;
    }}
    @keyframes moyuBootSpin {{
      to {{ transform: rotate(360deg); }}
    }}
    #moyu_float_helper {{
      display: flex;
      align-items: center;
      flex-wrap: wrap;
      gap: 8px;
      margin-bottom: 10px;
      padding: 8px 10px;
      border-radius: 10px;
      background: rgba(251, 114, 153, 0.10);
      border: 1px solid rgba(251, 114, 153, 0.30);
      font-size: 12px;
    }}
    #moyu_float_helper button {{
      border: none;
      border-radius: 8px;
      padding: 4px 10px;
      background: #fb7299;
      color: #fff;
      font-size: 12px;
      font-weight: 600;
      cursor: pointer;
    }}
    /* SillyTavern 插件常见挂载区全部保持可见（为空时自动折叠，绝不用 display:none 屏蔽插件自带浮窗与按钮！） */
    #top-bar:empty, #top-settings-holder:empty, #extensionsMenu:empty,
    #send_form:empty, #nonQRFormItems:empty, #qr--bar:empty,
    #form_sheld:empty, #chat:empty, #sheld:empty, #right-nav-panel:empty, #left-nav-panel:empty {{
      display: none;
    }}
    #top-bar, #top-settings-holder, #extensionsMenu, #send_form, #nonQRFormItems, #qr--bar {{
      display: flex;
      flex-wrap: wrap;
      align-items: center;
      gap: 8px;
      margin-bottom: 8px;
      padding: 8px;
      border-radius: 10px;
      background: {panel_bg};
      border: 1px solid {border_color};
    }}
    #extensions_settings, #extensions_settings2, #form_sheld, #sheld, #chat, #right-nav-panel, #left-nav-panel {{
      display: flex;
      flex-direction: column;
      gap: 10px;
    }}
    /* SillyTavern 原生设置抽屉与控件样式（确保 Ny八股去除器 等标准 ST 扩展展开折叠、排版、按钮完全还原） */
    .inline-drawer {{
      border-radius: 12px;
      background: {panel_bg};
      border: 1px solid {border_color};
      overflow: hidden;
      margin-bottom: 8px;
    }}
    .inline-drawer-toggle, .inline-drawer-header {{
      display: flex;
      align-items: center;
      justify-content: space-between;
      gap: 8px;
      padding: 10px 12px;
      cursor: pointer;
      user-select: none;
      font-weight: 600;
    }}
    .inline-drawer-toggle:hover {{ background: rgba(255,255,255,0.04); }}
    .inline-drawer-content {{
      display: none;
      padding: 10px 12px 12px;
      border-top: 1px solid {border_color};
    }}
    .inline-drawer-content.open {{ display: block; }}
    .inline-drawer-icon {{ font-size: 13px; opacity: 0.8; }}
    .menu_button {{
      display: inline-flex;
      align-items: center;
      justify-content: center;
      gap: 6px;
      padding: 6px 11px;
      border-radius: 8px;
      border: 1px solid {border_color};
      background: rgba(255,255,255,0.07);
      color: {fg_color};
      font-size: 12.5px;
      font-weight: 600;
      cursor: pointer;
      transition: background 0.15s ease;
    }}
    .menu_button:hover {{ background: rgba(251, 114, 153, 0.22); border-color: rgba(251, 114, 153, 0.45); }}
    .text_pole, .textarea_compact, select.text_pole, input.text_pole, textarea.text_pole {{
      width: 100%;
      padding: 7px 10px;
      border-radius: 8px;
      border: 1px solid {border_color};
      background: rgba(0, 0, 0, 0.18);
      color: {fg_color};
      font-size: 13px;
      font-family: inherit;
    }}
    .checkbox_label {{
      display: inline-flex;
      align-items: center;
      gap: 7px;
      cursor: pointer;
      margin: 4px 0;
    }}
    .flex-container {{ display: flex; align-items: center; gap: 8px; flex-wrap: wrap; }}
    .flexFlowColumn {{ flex-direction: column; align-items: stretch; }}
    .flex1 {{ flex: 1 1 auto; min-width: 0; }}
    .wide100p {{ width: 100%; }}
    .marginBot5 {{ margin-bottom: 5px; }}
    .marginTop5 {{ margin-top: 5px; }}
    .notes, small.notes {{ display: block; font-size: 11.8px; opacity: 0.72; line-height: 1.45; }}
    .fa-solid, .fa-regular, .fas, .far {{ display: inline-block; font-style: normal; line-height: 1; }}
    .fa-circle-chevron-down::before {{ content: "▾"; }}
    .fa-circle-chevron-up::before {{ content: "▴"; }}
    .fa-gear::before, .fa-cog::before {{ content: "⚙"; }}
    .fa-plus::before {{ content: "+"; }}
    .fa-xmark::before, .fa-times::before {{ content: "×"; }}
    .fa-check::before {{ content: "✓"; }}
    .fa-trash::before, .fa-trash-can::before {{ content: "🗑"; }}
    .fa-rotate::before, .fa-arrows-rotate::before, .fa-sync::before {{ content: "↻"; }}
    #moyu_hidden_st_inputs {{ display: none !important; }}
    #moyu_toast_stack {{
      position: fixed;
      right: 12px;
      bottom: 12px;
      display: flex;
      flex-direction: column;
      gap: 6px;
      z-index: 2147483640;
      pointer-events: none;
    }}
    .moyu-toast {{
      padding: 8px 12px;
      border-radius: 10px;
      font-size: 12.5px;
      color: #fff;
      background: rgba(20, 26, 38, 0.94);
      border: 1px solid rgba(255,255,255,0.16);
      box-shadow: 0 8px 24px rgba(0,0,0,0.3);
    }}
    .moyu-toast.success {{ border-color: rgba(16,185,129,0.6); }}
    .moyu-toast.error {{ border-color: rgba(239,68,68,0.6); }}
    .moyu-popup-backdrop {{
      position: fixed;
      inset: 0;
      background: rgba(0,0,0,0.55);
      display: flex;
      align-items: center;
      justify-content: center;
      z-index: 2147483630;
      padding: 16px;
    }}
    .moyu-popup-box {{
      width: min(560px, 100%);
      max-height: 85vh;
      overflow: auto;
      background: {panel_bg};
      color: {fg_color};
      border: 1px solid {border_color};
      border-radius: 14px;
      padding: 16px;
    }}
  </style>
  {css_tag}
</head>
<body>
  <div id="moyu_boot_splash">
    <div class="moyu-boot-spinner"></div>
    <div class="moyu-boot-title">{safe_title}</div>
    <div class="moyu-boot-sub" id="moyu_boot_sub">正在连接酒馆数据并展开面板…</div>
  </div>
  <div class="moyu-sandbox-banner">
    <div style="display:flex;align-items:center;gap:8px;flex-wrap:wrap;">
      <span class="moyu-sandbox-pill">● SillyTavern 沙盒运行中</span>
      <span>模型：<strong id="moyu_banner_model"></strong></span>
    </div>
    <span style="opacity:0.7;">权限隔离：仅可访问当前插件状态</span>
  </div>

  <div id="moyu_script_buttons_bar"></div>
  <div id="moyu_float_helper"></div>
  <div id="moyu_docked_reopen_card">
    <div class="title" id="moyu_reopen_title">状态栏面板已收起</div>
    <div class="desc" id="moyu_reopen_desc">点击下方按钮可随时重新展开当前插件的状态栏面板</div>
    <div>
      <button type="button" id="moyu_docked_reopen_btn">展开插件面板</button>
      <button type="button" id="moyu_docked_reload_btn" class="secondary-btn">重新加载</button>
    </div>
  </div>
  <div id="top-bar"></div>
  <div id="top-settings-holder"></div>
  <div id="extensionsMenu"></div>
  <div id="extensions_settings"></div>
  <div id="extensions_settings2"></div>
  <div id="qr--bar"></div>
  <div id="nonQRFormItems"></div>
  <div id="send_form"></div>
  <div id="form_sheld"></div>
  <div id="sheld"></div>
  <div id="chat"></div>
  <div id="right-nav-panel"></div>
  <div id="left-nav-panel"></div>
  <div id="moyu_toast_stack"></div>

  <!-- 隐藏的虚拟 SillyTavern 表单字段（仅用于脚本读取模型与参数，绝不包裹插件 UI 挂载区） -->
  <div id="moyu_hidden_st_inputs">
    <select id="main_api"><option value="openai" selected>openai</option></select>
    <select id="chat_completion_source"><option value="custom" selected>custom</option></select>
    <select id="model_openai_select"></select>
    <select id="settings_preset_openai"></select>
    <input id="temp_openai" value="0.85" />
    <input id="openai_max_tokens" value="2048" />
    <textarea id="send_textarea"></textarea>
    <button id="send_but" type="button"></button>
    <select id="openai_reasoning_effort"><option value="" selected></option><option value="low">low</option><option value="medium">medium</option><option value="high">high</option></select>
  </div>

  <script>
  (function() {{
    const INITIAL = {state_json};
    const STOKEN = {token_json};
    const PLUGIN_SLUG = INITIAL.slug || 'plugin';
    const SANDBOX_BASE = './';

    // 0. 拦截并重写插件使用根路径 (/scripts/...、/script.js) 或去掉前导斜杠的沙盒相对路径 (api/plugins/sandbox/...) 发起的 fetch，
    //    同时温和应答 SillyTavern 扩展自检更新接口 (/api/extensions/version)，杜绝 404 与面板白屏
    const _origFetch = window.fetch.bind(window);
    window.fetch = function(input, init) {{
      try {{
        let urlStr = typeof input === 'string' ? input : (input && input.url ? input.url : '');
        if (urlStr) {{
          const cleanPathOnly = urlStr.split('?')[0].split('#')[0];
          if (cleanPathOnly === '/api/extensions/version' || cleanPathOnly === 'api/extensions/version') {{
            return Promise.resolve(new Response(JSON.stringify({{
              isUpToDate: true,
              currentBranchName: 'main',
              currentCommitHash: 'moyu-sandbox',
            }}), {{ status: 200, headers: {{ 'Content-Type': 'application/json' }} }}));
          }}
          if (cleanPathOnly === '/api/extensions/update' || cleanPathOnly === 'api/extensions/update') {{
            return Promise.resolve(new Response(JSON.stringify({{
              isUpToDate: true,
              message: '请在墨屿酒馆插件中心点击检查更新',
            }}), {{ status: 200, headers: {{ 'Content-Type': 'application/json' }} }}));
          }}
          if (
            cleanPathOnly === '/api/backends/chat-completions/generate' ||
            cleanPathOnly === 'api/backends/chat-completions/generate' ||
            cleanPathOnly === '/api/backends/text-completions/generate' ||
            cleanPathOnly === 'api/backends/text-completions/generate'
          ) {{
            return (async () => {{
              try {{
                const rawBody = init && typeof init.body === 'string' ? init.body : '{{}}';
                let bodyObj = {{}};
                try {{ bodyObj = JSON.parse(rawBody || '{{}}'); }} catch (_) {{}}
                const runner = window.__MOYU_ST_RUNTIME__?.stContext?.generateRaw;
                if (typeof runner !== 'function') {{
                  return new Response(JSON.stringify({{ error: {{ message: '沙盒主连接尚未就绪' }} }}), {{
                    status: 503,
                    headers: {{ 'Content-Type': 'application/json' }},
                  }});
                }}
                const content = await runner({{
                  messages: Array.isArray(bodyObj.messages) ? bodyObj.messages : undefined,
                  prompt: bodyObj.prompt,
                  systemPrompt: bodyObj.system_prompt || bodyObj.systemPrompt || undefined,
                  temperature: bodyObj.temperature,
                  maxTokens: bodyObj.max_tokens || bodyObj.maxTokens || bodyObj.max_new_tokens,
                  topP: bodyObj.top_p ?? bodyObj.topP,
                  jsonSchema: bodyObj.json_schema || bodyObj.jsonSchema,
                  responseFormat: bodyObj.response_format || bodyObj.responseFormat,
                }});
                const modelName = window.__MOYU_ST_RUNTIME__?.oai_settings?.openai_model || 'moyu-main';
                return new Response(JSON.stringify({{
                  id: 'moyu-raw-' + Date.now(),
                  object: 'chat.completion',
                  model: modelName,
                  choices: [{{
                    index: 0,
                    message: {{ role: 'assistant', content: String(content ?? '') }},
                    text: String(content ?? ''),
                    finish_reason: 'stop',
                  }}],
                }}), {{ status: 200, headers: {{ 'Content-Type': 'application/json' }} }});
              }} catch (err) {{
                const msg = err && err.message ? String(err.message) : String(err || '酒馆主连接调用失败');
                return new Response(JSON.stringify({{ error: {{ message: msg }} }}), {{
                  status: 502,
                  headers: {{ 'Content-Type': 'application/json' }},
                }});
              }}
            }})();
          }}
          if (
            cleanPathOnly === '/csrf-token' ||
            cleanPathOnly === 'csrf-token'
          ) {{
            return Promise.resolve(new Response(JSON.stringify({{ token: 'moyu-sandbox-csrf' }}), {{
              status: 200,
              headers: {{ 'Content-Type': 'application/json' }},
            }}));
          }}
          if (
            cleanPathOnly === '/api/backends/chat-completions/status' ||
            cleanPathOnly === 'api/backends/chat-completions/status'
          ) {{
            const ready = Boolean(window.__MOYU_ST_RUNTIME__?.stContext?.onlineStatus !== 'offline');
            return Promise.resolve(new Response(JSON.stringify({{ result: ready, status: ready ? 'ok' : 'offline' }}), {{
              status: 200,
              headers: {{ 'Content-Type': 'application/json' }},
            }}));
          }}
          if (
            cleanPathOnly === '/api/settings/get' ||
            cleanPathOnly === 'api/settings/get'
          ) {{
            const extSet = window.__MOYU_ST_RUNTIME__?.extension_settings || {{}};
            return Promise.resolve(new Response(JSON.stringify({{
              settings: JSON.stringify({{ extension_settings: extSet }}),
              extension_settings: extSet,
            }}), {{
              status: 200,
              headers: {{ 'Content-Type': 'application/json' }},
            }}));
          }}
          if (
            cleanPathOnly === '/api/worldinfo/list' ||
            cleanPathOnly === 'api/worldinfo/list'
          ) {{
            const wbNames = (window.TavernHelper && typeof window.TavernHelper.getWorldbookNames === 'function')
              ? window.TavernHelper.getWorldbookNames()
              : [];
            return Promise.resolve(new Response(JSON.stringify(wbNames), {{
              status: 200,
              headers: {{ 'Content-Type': 'application/json' }},
            }}));
          }}
          if (/^\\/?api\\/tokenizers\\/[^/]+\\/count$/.test(cleanPathOnly)) {{
            let rawText = '';
            try {{
              const rawBody = init && typeof init.body === 'string' ? init.body : '{{}}';
              const bodyObj = JSON.parse(rawBody || '{{}}');
              if (typeof bodyObj.text === 'string') {{
                rawText = bodyObj.text;
              }} else if (Array.isArray(bodyObj)) {{
                rawText = bodyObj.map(m => typeof m === 'string' ? m : String(m?.content || '')).join('\\n');
              }} else if (Array.isArray(bodyObj.messages)) {{
                rawText = bodyObj.messages.map(m => String(m?.content || '')).join('\\n');
              }}
            }} catch (_) {{}}
            const cjkCount = (rawText.match(/[\\u4e00-\\u9fff\\u3040-\\u30ff\\uac00-\\ud7af]/g) || []).length;
            const otherLen = Math.max(0, rawText.length - cjkCount);
            const estCount = Math.max(0, Math.ceil(cjkCount * 0.72 + otherLen / 3.8));
            return Promise.resolve(new Response(JSON.stringify({{ ids: [], count: estCount }}), {{
              status: 200,
              headers: {{ 'Content-Type': 'application/json' }},
            }}));
          }}
          if (
            cleanPathOnly === '/api/chats/save' ||
            cleanPathOnly === '/api/settings/save' ||
            cleanPathOnly === '/api/characters/merge-attributes'
          ) {{
            return Promise.resolve(new Response(JSON.stringify({{ ok: true }}), {{
              status: 200,
              headers: {{ 'Content-Type': 'application/json' }},
            }}));
          }}
          let rewrittenUrl = '';
          let isOwnSandboxLlmReq = false;
          try {{
            const resolvedUrlObj = new URL(urlStr, window.location.href);
            if (
              resolvedUrlObj.origin === window.location.origin &&
              /^\\/api\\/plugins\\/sandbox\\/[^/]+\\/llm(\\/v1)?\\/(models|chat\\/completions)\\/?$/i.test(resolvedUrlObj.pathname)
            ) {{
              isOwnSandboxLlmReq = true;
              rewrittenUrl = resolvedUrlObj.pathname + resolvedUrlObj.search;
            }}
          }} catch (_) {{}}
          if (!rewrittenUrl) {{
            if (urlStr.startsWith('api/plugins/sandbox/')) {{
              rewrittenUrl = '/' + urlStr;
            }} else if (urlStr.startsWith('/api/plugins/sandbox/')) {{
              rewrittenUrl = urlStr;
            }} else if (urlStr.startsWith('/scripts/') || urlStr === '/script.js') {{
              rewrittenUrl = SANDBOX_BASE + urlStr.replace(/^\\/+/, '');
            }} else if (urlStr.startsWith('scripts/extensions/')) {{
              rewrittenUrl = SANDBOX_BASE + urlStr;
            }}
          }}
          if (rewrittenUrl) {{
            const isReqObj = typeof Request !== 'undefined' && (input instanceof Request);
            const nextInit = Object.assign({{}}, init || {{}});
            const hdrs = new Headers(nextInit.headers || (isReqObj ? input.headers : undefined) || {{}});
            hdrs.set('X-Plugin-Sandbox-Token', STOKEN);
            if (isOwnSandboxLlmReq) {{
              // 自动续签墨屿沙盒第二 LLM 令牌，杜绝跨会话刷新后旧 stoken 401
              hdrs.set('Authorization', 'Bearer sk-moyu-sandbox-' + STOKEN);
            }}
            nextInit.headers = hdrs;
            const buildFetchTarget = () => {{
              if (isReqObj) {{
                // 保留原始 Request 的 method/body/signal 等属性，仅替换 URL 与注入令牌头
                return new Request(rewrittenUrl, Object.assign({{
                  method: nextInit.method || input.method,
                  headers: hdrs,
                  signal: nextInit.signal || input.signal,
                }}, nextInit.body !== undefined ? {{ body: nextInit.body }} : (input.method !== 'GET' && input.method !== 'HEAD' ? {{ body: input.clone().body, duplex: 'half' }} : {{}})));
              }}
              return rewrittenUrl;
            }};
            if (isOwnSandboxLlmReq && /\\/chat\\/completions/i.test(rewrittenUrl)) {{
              return (async () => {{
                let cachedReqText = '';
                if (typeof nextInit.body === 'string') {{
                  cachedReqText = nextInit.body;
                }} else if (isReqObj && input.method !== 'GET' && input.method !== 'HEAD') {{
                  try {{ cachedReqText = await input.clone().text(); }} catch (_) {{}}
                }}
                const target = isReqObj
                  ? new Request(rewrittenUrl, {{
                      method: nextInit.method || input.method || 'POST',
                      headers: hdrs,
                      body: nextInit.body !== undefined ? nextInit.body : (cachedReqText || undefined),
                      signal: nextInit.signal || input.signal,
                    }})
                  : rewrittenUrl;
                const resp = isReqObj ? await _origFetch(target) : await _origFetch(target, nextInit);
                if (resp.status === 400 && window.__MOYU_HOST_LOCAL_LLM_STATE__?.active) {{
                  try {{
                    const rawBody = cachedReqText || (typeof nextInit.body === 'string' ? nextInit.body : '{{}}');
                    const bodyObj = JSON.parse(rawBody || '{{}}');
                    const runner = window.__MOYU_ST_RUNTIME__?.stContext?.generateRaw;
                    if (typeof runner === 'function' && Array.isArray(bodyObj.messages) && bodyObj.messages.length > 0) {{
                      const content = await runner({{
                        messages: Array.isArray(bodyObj.messages) ? bodyObj.messages : undefined,
                        temperature: bodyObj.temperature,
                        maxTokens: bodyObj.max_tokens || bodyObj.max_completion_tokens,
                      }});
                      const modelName = window.__MOYU_HOST_LOCAL_LLM_STATE__?.modelName || bodyObj.model || 'moyu-local';
                      if (bodyObj.stream) {{
                        const sse = 'data: ' + JSON.stringify({{
                          id: 'moyu-local-' + Date.now(),
                          object: 'chat.completion.chunk',
                          model: modelName,
                          choices: [{{ index: 0, delta: {{ content: String(content ?? '') }}, finish_reason: null }}],
                        }}) + '\\n\\ndata: ' + JSON.stringify({{
                          id: 'moyu-local-' + Date.now(),
                          object: 'chat.completion.chunk',
                          model: modelName,
                          choices: [{{ index: 0, delta: {{}}, finish_reason: 'stop' }}],
                        }}) + '\\n\\ndata: [DONE]\\n\\n';
                        return new Response(sse, {{ status: 200, headers: {{ 'Content-Type': 'text/event-stream' }} }});
                      }}
                      return new Response(JSON.stringify({{
                        id: 'moyu-local-' + Date.now(),
                        object: 'chat.completion',
                        model: modelName,
                        choices: [{{ index: 0, message: {{ role: 'assistant', content: String(content ?? '') }}, finish_reason: 'stop' }}],
                      }}), {{ status: 200, headers: {{ 'Content-Type': 'application/json' }} }});
                    }}
                  }} catch (_) {{}}
                }}
                return resp;
              }})();
            }}
            if (isReqObj) {{
              return (async () => {{
                let reqBodyText = undefined;
                if (nextInit.body === undefined && input.method !== 'GET' && input.method !== 'HEAD') {{
                  try {{ reqBodyText = await input.clone().text(); }} catch (_) {{}}
                }}
                const reqCopy = new Request(rewrittenUrl, {{
                  method: nextInit.method || input.method,
                  headers: hdrs,
                  body: nextInit.body !== undefined ? nextInit.body : reqBodyText,
                  signal: nextInit.signal || input.signal,
                }});
                return _origFetch(reqCopy);
              }})();
            }}
            return _origFetch(buildFetchTarget(), nextInit);
          }}
        }}
      }} catch (_) {{}}
      return _origFetch(input, init);
    }};

    // 1. 完整轻量 jQuery 兼容层（覆盖 SillyTavern 浮窗拖拽、appendTo、尺寸坐标、伪选择器与 AJAX）
    function matchesSafe(el, sel) {{
      if (!el || !sel) return false;
      if (sel === ':visible') {{
        if (!el.getBoundingClientRect) return false;
        const cs = getComputedStyle(el);
        return cs.display !== 'none' && cs.visibility !== 'hidden' && cs.opacity !== '0';
      }}
      if (sel === ':hidden') return !matchesSafe(el, ':visible');
      if (sel === ':checked') return Boolean(el.checked);
      if (sel === ':selected') return Boolean(el.selected);
      if (sel === ':disabled') return Boolean(el.disabled);
      try {{ return Boolean(el.matches && el.matches(sel)); }} catch (_) {{ return false; }}
    }}

    function querySafe(root, sel) {{
      if (!root || !sel || typeof sel !== 'string') return [];
      const cleanSel = sel.replace(/:(?:visible|hidden|first|last|eq\\(\\d+\\))/g, '').trim() || '*';
      try {{
        let list = Array.from((root.querySelectorAll ? root : document).querySelectorAll(cleanSel));
        if (sel.includes(':visible')) list = list.filter(e => matchesSafe(e, ':visible'));
        if (sel.includes(':hidden')) list = list.filter(e => matchesSafe(e, ':hidden'));
        if (sel.includes(':first')) list = list.slice(0, 1);
        if (sel.includes(':last')) list = list.slice(-1);
        return list;
      }} catch (_) {{ return []; }}
    }}

    function toElements(sel, ctx) {{
      if (!sel) return [];
      if (sel._isMoyuJq) return sel.els;
      if (sel === window || sel === document || sel.nodeType) return [sel];
      if (Array.isArray(sel) || sel instanceof NodeList || sel instanceof HTMLCollection) return Array.from(sel);
      if (typeof sel === 'string') {{
        const trimmed = sel.trim();
        if (trimmed.startsWith('<')) {{
          const tpl = document.createElement('template');
          tpl.innerHTML = trimmed;
          return Array.from(tpl.content.childNodes).filter(n => n.nodeType === 1 || (n.nodeType === 3 && n.textContent.trim()));
        }}
        return querySafe(ctx || document, trimmed);
      }}
      return [];
    }}

    function attachJqPromise(p) {{
      p.done = (fn) => attachJqPromise(p.then(v => {{ fn && fn(v); return v; }}));
      p.fail = (fn) => attachJqPromise(p.catch(e => {{ fn && fn(e); throw e; }}));
      p.always = (fn) => attachJqPromise(p.finally(() => {{ fn && fn(); }}));
      return p;
    }}

    class MoyuJq {{
      constructor(els) {{
        this.els = els || [];
        this.length = this.els.length;
        this._isMoyuJq = true;
        for (let i = 0; i < this.els.length; i++) this[i] = this.els[i];
      }}
      [Symbol.iterator]() {{ return this.els[Symbol.iterator](); }}
      get(idx) {{ return idx === undefined ? this.els : this.els[idx]; }}
      eq(idx) {{
        const i = idx < 0 ? this.els.length + idx : idx;
        return new MoyuJq(this.els[i] ? [this.els[i]] : []);
      }}
      first() {{ return this.eq(0); }}
      last() {{ return this.eq(this.els.length - 1); }}
      each(fn) {{
        for (let i = 0; i < this.els.length; i++) {{
          if (fn.call(this.els[i], i, this.els[i]) === false) break;
        }}
        return this;
      }}
      map(fn) {{ return new MoyuJq(this.els.map((el, i) => fn.call(el, i, el)).filter(Boolean)); }}
      find(sel) {{
        const out = [];
        this.els.forEach(el => {{ out.push(...querySafe(el, sel)); }});
        return new MoyuJq(Array.from(new Set(out)));
      }}
      children(sel) {{
        const out = [];
        this.els.forEach(el => {{
          if (!el.children) return;
          Array.from(el.children).forEach(c => {{ if (!sel || matchesSafe(c, sel)) out.push(c); }});
        }});
        return new MoyuJq(out);
      }}
      parent(sel) {{
        const out = this.els.map(e => e.parentElement).filter(p => p && (!sel || matchesSafe(p, sel)));
        return new MoyuJq(Array.from(new Set(out)));
      }}
      parents(sel) {{
        const out = [];
        this.els.forEach(el => {{
          let p = el.parentElement;
          while (p) {{
            if (!sel || matchesSafe(p, sel)) out.push(p);
            p = p.parentElement;
          }}
        }});
        return new MoyuJq(Array.from(new Set(out)));
      }}
      closest(sel) {{
        const out = [];
        this.els.forEach(e => {{
          try {{ const c = e.closest ? e.closest(sel) : null; if (c) out.push(c); }} catch (_) {{}}
        }});
        return new MoyuJq(Array.from(new Set(out)));
      }}
      siblings(sel) {{
        const out = [];
        this.els.forEach(el => {{
          if (!el.parentElement) return;
          Array.from(el.parentElement.children).forEach(c => {{
            if (c !== el && (!sel || matchesSafe(c, sel))) out.push(c);
          }});
        }});
        return new MoyuJq(Array.from(new Set(out)));
      }}
      next(sel) {{
        const out = this.els.map(e => e.nextElementSibling).filter(n => n && (!sel || matchesSafe(n, sel)));
        return new MoyuJq(out);
      }}
      prev(sel) {{
        const out = this.els.map(e => e.previousElementSibling).filter(n => n && (!sel || matchesSafe(n, sel)));
        return new MoyuJq(out);
      }}
      filter(sel) {{
        if (typeof sel === 'function') return new MoyuJq(this.els.filter((el, i) => sel.call(el, i, el)));
        return new MoyuJq(this.els.filter(el => matchesSafe(el, sel)));
      }}
      not(sel) {{
        if (typeof sel === 'function') return new MoyuJq(this.els.filter((el, i) => !sel.call(el, i, el)));
        const excl = typeof sel === 'string' ? null : toElements(sel);
        return new MoyuJq(this.els.filter(el => excl ? !excl.includes(el) : !matchesSafe(el, sel)));
      }}
      has(sel) {{
        return new MoyuJq(this.els.filter(el => querySafe(el, sel).length > 0));
      }}
      index() {{
        const el = this.els[0];
        if (!el || !el.parentElement) return -1;
        return Array.from(el.parentElement.children).indexOf(el);
      }}
      is(sel) {{ return this.els.some(el => matchesSafe(el, sel)); }}
      html(val) {{
        if (val === undefined) return this.els[0]?.innerHTML ?? '';
        this.els.forEach(el => {{ el.innerHTML = String(val); }});
        return this;
      }}
      text(val) {{
        if (val === undefined) return this.els.map(e => e.textContent || '').join('');
        this.els.forEach(el => {{ el.textContent = String(val); }});
        return this;
      }}
      val(v) {{
        if (v === undefined) return this.els[0]?.value ?? '';
        this.els.forEach(el => {{ if ('value' in el) el.value = String(v); }});
        return this;
      }}
      attr(k, v) {{
        if (typeof k === 'object' && k !== null) {{
          Object.entries(k).forEach(([ak, av]) => this.attr(ak, av));
          return this;
        }}
        if (v === undefined) return this.els[0]?.getAttribute ? this.els[0].getAttribute(k) : undefined;
        this.els.forEach(el => {{ if (el.setAttribute) el.setAttribute(k, String(v)); }});
        return this;
      }}
      removeAttr(k) {{ this.els.forEach(el => el.removeAttribute && el.removeAttribute(k)); return this; }}
      prop(k, v) {{
        if (v === undefined) return this.els[0] ? this.els[0][k] : undefined;
        this.els.forEach(el => {{ el[k] = v; }});
        return this;
      }}
      data(k, v) {{
        if (k === undefined) return this.els[0]?.dataset ? Object.assign({{}}, this.els[0].dataset) : {{}};
        const camel = String(k).replace(/-([a-z])/g, (_, c) => c.toUpperCase());
        if (v === undefined) return this.els[0]?.dataset ? this.els[0].dataset[camel] : undefined;
        this.els.forEach(el => {{ if (el.dataset) el.dataset[camel] = String(v); }});
        return this;
      }}
      css(k, v) {{
        if (typeof k === 'object' && k !== null) {{
          Object.entries(k).forEach(([pk, pv]) => this.css(pk, pv));
          return this;
        }}
        if (v === undefined) return this.els[0] ? getComputedStyle(this.els[0])[k] : '';
        const valStr = typeof v === 'number' && !/^(opacity|z-index|zIndex|font-weight|fontWeight|line-height|lineHeight|flex|order|zoom)$/i.test(k) ? (v + 'px') : String(v);
        this.els.forEach(el => {{ if (el.style) el.style[k] = valStr; }});
        return this;
      }}
      offset(coords) {{
        const el = this.els[0];
        if (!coords) {{
          if (!el || !el.getBoundingClientRect) return {{ top: 0, left: 0 }};
          const r = el.getBoundingClientRect();
          return {{ top: r.top + window.scrollY, left: r.left + window.scrollX }};
        }}
        this.els.forEach(node => {{
          if (!node.style) return;
          if (coords.top !== undefined) node.style.top = coords.top + 'px';
          if (coords.left !== undefined) node.style.left = coords.left + 'px';
        }});
        return this;
      }}
      position() {{
        const el = this.els[0];
        if (!el) return {{ top: 0, left: 0 }};
        return {{ top: el.offsetTop || 0, left: el.offsetLeft || 0 }};
      }}
      width(v) {{
        if (v !== undefined) return this.css('width', v);
        const el = this.els[0];
        if (!el) return 0;
        if (el === window) return window.innerWidth;
        if (el === document) return document.documentElement.scrollWidth;
        return el.getBoundingClientRect ? el.getBoundingClientRect().width : 0;
      }}
      height(v) {{
        if (v !== undefined) return this.css('height', v);
        const el = this.els[0];
        if (!el) return 0;
        if (el === window) return window.innerHeight;
        if (el === document) return document.documentElement.scrollHeight;
        return el.getBoundingClientRect ? el.getBoundingClientRect().height : 0;
      }}
      outerWidth() {{ return this.width(); }}
      outerHeight() {{ return this.height(); }}
      innerWidth() {{ return this.width(); }}
      innerHeight() {{ return this.height(); }}
      scrollTop(v) {{
        const el = this.els[0];
        if (v === undefined) return el === window ? window.scrollY : (el ? el.scrollTop : 0);
        this.els.forEach(node => {{ if (node === window) window.scrollTo(window.scrollX, v); else node.scrollTop = v; }});
        return this;
      }}
      scrollLeft(v) {{
        const el = this.els[0];
        if (v === undefined) return el === window ? window.scrollX : (el ? el.scrollLeft : 0);
        this.els.forEach(node => {{ if (node === window) window.scrollTo(v, window.scrollY); else node.scrollLeft = v; }});
        return this;
      }}
      addClass(cls) {{
        const parts = String(cls || '').split(/\\s+/).filter(Boolean);
        this.els.forEach(el => el.classList && el.classList.add(...parts));
        return this;
      }}
      removeClass(cls) {{
        const parts = String(cls || '').split(/\\s+/).filter(Boolean);
        this.els.forEach(el => el.classList && el.classList.remove(...parts));
        return this;
      }}
      toggleClass(cls, force) {{
        const parts = String(cls || '').split(/\\s+/).filter(Boolean);
        this.els.forEach(el => el.classList && parts.forEach(c => el.classList.toggle(c, force)));
        return this;
      }}
      hasClass(cls) {{ return this.els.some(el => el.classList && el.classList.contains(cls)); }}
      show() {{ this.els.forEach(el => {{ if (el.style) el.style.display = el.dataset?.moyuOrigDisplay || ''; }}); return this; }}
      hide() {{
        this.els.forEach(el => {{
          if (!el.style) return;
          if (el.style.display && el.style.display !== 'none' && el.dataset) el.dataset.moyuOrigDisplay = el.style.display;
          el.style.display = 'none';
        }});
        return this;
      }}
      toggle(force) {{
        this.els.forEach(el => {{
          if (!el.style) return;
          const isHidden = getComputedStyle(el).display === 'none' || el.style.display === 'none';
          const showNow = force === undefined ? isHidden : Boolean(force);
          el.style.display = showNow ? (el.dataset?.moyuOrigDisplay || '') : 'none';
        }});
        return this;
      }}
      slideToggle(d, cb) {{ this.toggle(); if (typeof d === 'function') d(); if (typeof cb === 'function') cb(); return this; }}
      slideDown(d, cb) {{ this.show(); if (typeof d === 'function') d(); if (typeof cb === 'function') cb(); return this; }}
      slideUp(d, cb) {{ this.hide(); if (typeof d === 'function') d(); if (typeof cb === 'function') cb(); return this; }}
      fadeIn(d, cb) {{ this.show(); if (typeof d === 'function') d(); if (typeof cb === 'function') cb(); return this; }}
      fadeOut(d, cb) {{ this.hide(); if (typeof d === 'function') d(); if (typeof cb === 'function') cb(); return this; }}
      animate(props, dur, cb) {{ this.css(props); if (typeof dur === 'function') dur(); if (typeof cb === 'function') cb(); return this; }}
      stop() {{ return this; }}
      empty() {{ this.els.forEach(el => {{ el.innerHTML = ''; }}); return this; }}
      remove() {{ this.els.forEach(el => el.remove && el.remove()); return this; }}
      detach() {{ this.els.forEach(el => el.parentNode && el.parentNode.removeChild(el)); return this; }}
      replaceWith(content) {{
        const nodes = toElements(content);
        this.els.forEach((el, idx) => {{
          if (!el.parentNode) return;
          nodes.forEach(n => el.parentNode.insertBefore(idx === 0 ? n : n.cloneNode(true), el));
          el.remove();
        }});
        return this;
      }}
      wrap(htmlOrEl) {{
        this.els.forEach(el => {{
          const wrapper = toElements(htmlOrEl)[0];
          if (wrapper && el.parentNode) {{
            el.parentNode.insertBefore(wrapper, el);
            wrapper.appendChild(el);
          }}
        }});
        return this;
      }}
      clone() {{ return new MoyuJq(this.els.map(e => e.cloneNode(true))); }}
      append(...items) {{
        this.els.forEach((el, idx) => {{
          items.forEach(item => {{
            toElements(item).forEach(node => el.appendChild && el.appendChild(idx === 0 ? node : node.cloneNode(true)));
          }});
        }});
        return this;
      }}
      appendTo(target) {{
        const targets = toElements(target);
        targets.forEach((t, idx) => {{
          this.els.forEach(node => t.appendChild && t.appendChild(idx === 0 ? node : node.cloneNode(true)));
        }});
        return this;
      }}
      prepend(...items) {{
        this.els.forEach((el, idx) => {{
          items.forEach(item => {{
            toElements(item).reverse().forEach(node => el.insertBefore && el.insertBefore(idx === 0 ? node : node.cloneNode(true), el.firstChild));
          }});
        }});
        return this;
      }}
      prependTo(target) {{
        const targets = toElements(target);
        targets.forEach((t, idx) => {{
          [...this.els].reverse().forEach(node => t.insertBefore && t.insertBefore(idx === 0 ? node : node.cloneNode(true), t.firstChild));
        }});
        return this;
      }}
      after(...items) {{
        this.els.forEach(el => {{
          items.forEach(item => toElements(item).forEach(node => el.after && el.after(node)));
        }});
        return this;
      }}
      insertAfter(target) {{
        const targets = toElements(target);
        targets.forEach((t, idx) => {{
          this.els.forEach(node => t.after && t.after(idx === 0 ? node : node.cloneNode(true)));
        }});
        return this;
      }}
      before(...items) {{
        this.els.forEach(el => {{
          items.forEach(item => toElements(item).forEach(node => el.before && el.before(node)));
        }});
        return this;
      }}
      insertBefore(target) {{
        const targets = toElements(target);
        targets.forEach((t, idx) => {{
          this.els.forEach(node => t.before && t.before(idx === 0 ? node : node.cloneNode(true)));
        }});
        return this;
      }}
      on(events, selectorOrFn, maybeFn) {{
        const evList = String(events || '').split(/\\s+/).filter(Boolean);
        const delegated = typeof selectorOrFn === 'string' && typeof maybeFn === 'function';
        const handler = delegated ? maybeFn : selectorOrFn;
        if (typeof handler !== 'function') return this;
        this.els.forEach(el => {{
          el.__moyuHandlers = el.__moyuHandlers || [];
          evList.forEach(rawEv => {{
            const evName = rawEv.split('.')[0];
            const wrapped = (e) => {{
              if (!delegated) return handler.call(el, e);
              const matched = e.target?.closest ? e.target.closest(selectorOrFn) : null;
              if (matched && (el === document || el === window || (el.contains && el.contains(matched)))) return handler.call(matched, e);
            }};
            el.addEventListener && el.addEventListener(evName, wrapped);
            el.__moyuHandlers.push({{ rawEv, evName, handler, wrapped }});
          }});
        }});
        return this;
      }}
      off(events, handler) {{
        const evList = events ? String(events).split(/\\s+/).filter(Boolean) : null;
        this.els.forEach(el => {{
          if (!el.__moyuHandlers) return;
          el.__moyuHandlers = el.__moyuHandlers.filter(rec => {{
            const evMatch = !evList || evList.some(ev => rec.rawEv === ev || rec.evName === ev);
            const fnMatch = !handler || rec.handler === handler;
            if (evMatch && fnMatch) {{
              el.removeEventListener && el.removeEventListener(rec.evName, rec.wrapped);
              return false;
            }}
            return true;
          }});
        }});
        return this;
      }}
      one(events, fn) {{
        const onceFn = function(e) {{ $(this).off(events, onceFn); return fn.call(this, e); }};
        return this.on(events, onceFn);
      }}
      trigger(evName) {{
        const name = String(evName || '').split('.')[0];
        this.els.forEach(el => el.dispatchEvent && el.dispatchEvent(new Event(name, {{ bubbles: true, cancelable: true }})));
        return this;
      }}
      ready(fn) {{
        if (typeof fn === 'function') {{
          if (document.readyState !== 'loading') fn($);
          else document.addEventListener('DOMContentLoaded', () => fn($));
        }}
        return this;
      }}
      click(fn) {{ return fn ? this.on('click', fn) : this.trigger('click'); }}
      dblclick(fn) {{ return fn ? this.on('dblclick', fn) : this.trigger('dblclick'); }}
      change(fn) {{ return fn ? this.on('change', fn) : this.trigger('change'); }}
      input(fn) {{ return fn ? this.on('input', fn) : this.trigger('input'); }}
      submit(fn) {{ return fn ? this.on('submit', fn) : this.trigger('submit'); }}
      keydown(fn) {{ return fn ? this.on('keydown', fn) : this.trigger('keydown'); }}
      keyup(fn) {{ return fn ? this.on('keyup', fn) : this.trigger('keyup'); }}
      keypress(fn) {{ return fn ? this.on('keypress', fn) : this.trigger('keypress'); }}
      mousedown(fn) {{ return fn ? this.on('mousedown', fn) : this.trigger('mousedown'); }}
      mousemove(fn) {{ return fn ? this.on('mousemove', fn) : this.trigger('mousemove'); }}
      mouseup(fn) {{ return fn ? this.on('mouseup', fn) : this.trigger('mouseup'); }}
      touchstart(fn) {{ return fn ? this.on('touchstart', fn) : this.trigger('touchstart'); }}
      touchmove(fn) {{ return fn ? this.on('touchmove', fn) : this.trigger('touchmove'); }}
      touchend(fn) {{ return fn ? this.on('touchend', fn) : this.trigger('touchend'); }}
      hover(fnIn, fnOut) {{ if (fnIn) this.on('mouseenter', fnIn); if (fnOut) this.on('mouseleave', fnOut); return this; }}
      focus() {{ this.els[0]?.focus && this.els[0].focus(); return this; }}
      blur() {{ this.els[0]?.blur && this.els[0].blur(); return this; }}
      draggable(opts) {{
        if (typeof opts === 'string') return this;
        const handleSel = opts && typeof opts === 'object' ? opts.handle : null;
        this.els.forEach(el => {{
          if (!el || el.__moyuDraggableBound) return;
          el.__moyuDraggableBound = true;
          const handleEl = handleSel && el.querySelector ? (el.querySelector(handleSel) || el) : el;
          let dragging = false, sx = 0, sy = 0, ox = 0, oy = 0;
          handleEl.addEventListener('pointerdown', (e) => {{
            if (e.button !== 0 || /INPUT|TEXTAREA|SELECT|BUTTON|A/.test(e.target?.tagName || '')) return;
            dragging = true;
            const r = el.getBoundingClientRect();
            sx = e.clientX; sy = e.clientY; ox = r.left; oy = r.top;
            el.style.position = 'fixed';
            el.style.right = 'auto';
            el.style.bottom = 'auto';
          }});
          window.addEventListener('pointermove', (e) => {{
            if (!dragging) return;
            const nx = Math.max(4, Math.min(window.innerWidth - 48, ox + (e.clientX - sx)));
            const ny = Math.max(4, Math.min(window.innerHeight - 36, oy + (e.clientY - sy)));
            el.style.left = nx + 'px';
            el.style.top = ny + 'px';
          }});
          window.addEventListener('pointerup', () => {{ dragging = false; }});
        }});
        return this;
      }}
      sortable() {{ return this; }}
      resizable() {{ return this; }}
      tooltip() {{ return this; }}
      slider() {{ return this; }}
      dialog() {{ return this; }}
      select2() {{ return this; }}
    }}

    // SillyTavern 标准 inline-drawer 折叠展开托管（使所有第三方扩展抽屉开箱即用）
    document.addEventListener('click', (e) => {{
      const toggle = e.target?.closest ? e.target.closest('.inline-drawer-toggle') : null;
      if (!toggle) return;
      const drawer = toggle.closest('.inline-drawer');
      if (!drawer) return;
      const content = drawer.querySelector(':scope > .inline-drawer-content') || drawer.querySelector('.inline-drawer-content');
      if (!content) return;
      const isOpen = content.classList.toggle('open');
      content.style.display = isOpen ? 'block' : 'none';
      const icon = toggle.querySelector('.inline-drawer-icon');
      if (icon) {{
        icon.classList.toggle('down', !isOpen);
        icon.classList.toggle('up', isOpen);
        icon.classList.toggle('fa-circle-chevron-down', !isOpen);
        icon.classList.toggle('fa-circle-chevron-up', isOpen);
      }}
    }});

    function $(sel, ctx) {{
      if (typeof sel === 'function') {{
        if (document.readyState !== 'loading') sel($);
        else document.addEventListener('DOMContentLoaded', () => sel($));
        return new MoyuJq([document]);
      }}
      return new MoyuJq(toElements(sel, ctx));
    }}
    $.fn = MoyuJq.prototype;
    $.extend = function(...args) {{
      let deep = false, idx = 0;
      if (typeof args[0] === 'boolean') {{ deep = args[0]; idx = 1; }}
      const target = args[idx] || {{}};
      for (let i = idx + 1; i < args.length; i++) {{
        const src = args[i];
        if (!src || typeof src !== 'object') continue;
        for (const [k, v] of Object.entries(src)) {{
          if (deep && v && typeof v === 'object' && !Array.isArray(v)) {{
            target[k] = $.extend(true, target[k] && typeof target[k] === 'object' ? target[k] : {{}}, v);
          }} else if (v !== undefined) {{
            target[k] = v;
          }}
        }}
      }}
      return target;
    }};
    $.each = (obj, fn) => {{
      if (Array.isArray(obj)) obj.forEach((v, i) => fn.call(v, i, v));
      else if (obj && typeof obj === 'object') Object.entries(obj).forEach(([k, v]) => fn.call(v, k, v));
      return obj;
    }};
    $.isArray = Array.isArray;
    $.trim = (s) => String(s || '').trim();
    $.parseHTML = (str) => toElements(String(str || ''));
    $.grep = (arr, fn) => (Array.isArray(arr) ? arr.filter((v, i) => fn(v, i)) : []);
    $.map = (arr, fn) => (Array.isArray(arr) ? arr.map((v, i) => fn(v, i)).filter(v => v != null) : []);
    $.get = (url) => attachJqPromise(fetch(url).then(r => r.text()));
    $.getJSON = (url) => attachJqPromise(fetch(url).then(r => r.json()));
    $.post = (url, data) => attachJqPromise(fetch(url, {{
      method: 'POST',
      headers: {{ 'Content-Type': 'application/json' }},
      body: typeof data === 'string' ? data : JSON.stringify(data || {{}}),
    }}).then(r => r.json().catch(() => r.text())));
    $.ajax = (opts) => attachJqPromise(fetch(opts.url, {{
      method: opts.type || opts.method || 'GET',
      headers: opts.headers || {{}},
      body: opts.data ? (typeof opts.data === 'string' ? opts.data : JSON.stringify(opts.data)) : undefined,
    }}).then(r => (opts.dataType === 'json' ? r.json() : r.text())));
    window.$ = window.jQuery = $;

    // 轻量 lodash 与 DOMPurify 兜底（防止常见社区扩展引用 _ 或 DOMPurify 报错）
    if (!window._) {{
      window._ = {{
        debounce(fn, wait = 250) {{ let t; return (...a) => {{ clearTimeout(t); t = setTimeout(() => fn(...a), wait); }}; }},
        throttle(fn, wait = 250) {{ let last = 0; return (...a) => {{ const now = Date.now(); if (now - last >= wait) {{ last = now; return fn(...a); }} }}; }},
        cloneDeep(v) {{ try {{ return structuredClone(v); }} catch (_) {{ return JSON.parse(JSON.stringify(v ?? null)); }} }},
        merge(t, ...s) {{ return $.extend(true, t || {{}}, ...s); }},
        isEqual(a, b) {{ try {{ return JSON.stringify(a) === JSON.stringify(b); }} catch (_) {{ return a === b; }} }},
        get(obj, path, def) {{
          const keys = Array.isArray(path) ? path : String(path || '').split('.').filter(Boolean);
          let cur = obj;
          for (const k of keys) {{ if (cur == null) return def; cur = cur[k]; }}
          return cur === undefined ? def : cur;
        }},
        set(obj, path, val) {{
          const keys = Array.isArray(path) ? path : String(path || '').split('.').filter(Boolean);
          let cur = obj;
          for (let i = 0; i < keys.length - 1; i++) {{
            if (!cur[keys[i]] || typeof cur[keys[i]] !== 'object') cur[keys[i]] = {{}};
            cur = cur[keys[i]];
          }}
          if (keys.length) cur[keys[keys.length - 1]] = val;
          return obj;
        }},
      }};
    }}
    if (!window.DOMPurify) {{
      window.DOMPurify = {{
        sanitize: (s) => String(s || '').replace(/<script\\b[^>]*>[\\s\\S]*?<\\/script>/gi, ''),
      }};
    }}

    // 2. Toast & Popup
    function showToast(msg, cls) {{
      const stack = document.getElementById('moyu_toast_stack');
      const el = document.createElement('div');
      el.className = 'moyu-toast ' + (cls || '');
      el.textContent = String(msg || '');
      stack.appendChild(el);
      setTimeout(() => el.remove(), 3200);
    }}
    window.toastr = {{
      success: (m) => showToast(m, 'success'),
      info: (m) => showToast(m, 'info'),
      warning: (m) => showToast(m, 'warning'),
      error: (m) => showToast(m, 'error'),
      clear: () => {{ const s = document.getElementById('moyu_toast_stack'); if (s) s.innerHTML = ''; }},
    }};

    // 3. SillyTavern Event Bus & Context
    const listeners = new Map();
    const eventSource = {{
      on(ev, fn) {{
        if (!listeners.has(ev)) listeners.set(ev, []);
        listeners.get(ev).push(fn);
      }},
      once(ev, fn) {{
        const wrap = (...args) => {{ eventSource.off(ev, wrap); return fn(...args); }};
        eventSource.on(ev, wrap);
      }},
      off(ev, fn) {{
        const arr = listeners.get(ev);
        if (!arr) return;
        listeners.set(ev, arr.filter(f => f !== fn));
      }},
      makeFirst(ev, fn) {{
        if (!listeners.has(ev)) listeners.set(ev, []);
        listeners.get(ev).unshift(fn);
      }},
      makeLast(ev, fn) {{ eventSource.on(ev, fn); }},
      async emit(ev, ...args) {{
        const arr = [...(listeners.get(ev) || [])];
        for (const fn of arr) {{
          try {{ await fn(...args); }} catch (err) {{ console.error('[MoyuST Event Error]', ev, err); }}
        }}
      }},
    }};

    const event_types = {{
      APP_READY: 'app_ready',
      EXTRAS_CONNECTED: 'extras_connected',
      CHAT_CHANGED: 'chat_id_changed',
      MESSAGE_SENT: 'message_sent',
      MESSAGE_RECEIVED: 'message_received',
      MESSAGE_EDITED: 'message_edited',
      MESSAGE_DELETED: 'message_deleted',
      MESSAGE_SWIPED: 'message_swiped',
      GENERATION_STARTED: 'generation_started',
      GENERATION_STOPPED: 'generation_stopped',
      GENERATION_ENDED: 'generation_ended',
      GENERATION_AFTER_COMMANDS: 'generation_after_commands',
      CHAT_COMPLETION_PROMPT_READY: 'chat_completion_prompt_ready',
      CHAT_COMPLETION_SETTINGS_READY: 'chat_completion_settings_ready',
      SETTINGS_LOADED: 'settings_loaded',
      SETTINGS_UPDATED: 'settings_updated',
      WORLDINFO_SETTINGS_UPDATED: 'worldinfo_settings_updated',
      CHARACTER_MESSAGE_RENDERED: 'character_message_rendered',
      USER_MESSAGE_RENDERED: 'user_message_rendered',
      GENERATE_BEFORE_COMBINE_PROMPTS: 'generate_before_combine_prompts',
      GENERATE_AFTER_COMBINE_PROMPTS: 'generate_after_combine_prompts',
      PRESET_CHANGED: 'preset_changed',
    }};

    const extension_settings = Object.assign({{}}, INITIAL.settings || {{}});
    const localPresets = Array.isArray(INITIAL.presets) ? INITIAL.presets : [];
    const presetState = {{
      activeId: INITIAL.activePresetId || (localPresets[0]?.id || ''),
      activeName: INITIAL.activePresetName || (localPresets[0]?.name || ''),
      list: localPresets,
    }};
    const activePresetInit = localPresets.find(p => p.id === presetState.activeId) || localPresets[0] || null;
    const oai_settings = {{
      openai_model: INITIAL.activeModel || '未配置模型',
      chat_completion_source: 'custom',
      temp_openai: Number(activePresetInit?.sampling?.temperature ?? 0.85),
      openai_max_tokens: Number(activePresetInit?.sampling?.max_tokens ?? 2048),
      preset_settings_openai: presetState.activeName,
      prompts: activePresetInit?.prompts || [],
      prompt_order: activePresetInit?.prompt_order || [],
      reasoning_effort: (INITIAL.hooks?.requestOverrides?.reasoningEffort) || '',
      stream_openai: INITIAL.hooks?.requestOverrides?.stream !== false,
    }};
    const _initOaiEffort = oai_settings.reasoning_effort;
    const _initOaiStream = oai_settings.stream_openai;
    const extension_prompts = {{}};
    const thInjectedPrompts = {{}};
    const _manualPromptInjections = [];
    try {{
      const _initInjs = Array.isArray(INITIAL.hooks && INITIAL.hooks.promptInjections)
        ? INITIAL.hooks.promptInjections
        : [];
      for (const item of _initInjs) {{
        if (!item || typeof item !== 'object') continue;
        const iid = String(item.id || '');
        if (iid.startsWith('st_prompt_')) {{
          const k = iid.slice('st_prompt_'.length);
          const posNum = item.position === 'system_prefix' ? 2 : (item.position === 'depth' ? 1 : 0);
          const roleNum = item.role === 'user' ? 1 : (item.role === 'assistant' ? 2 : 0);
          extension_prompts[k] = {{ value: String(item.content || ''), position: posNum, depth: Number(item.depth || 1), scan: false, role: roleNum }};
        }} else if (iid.startsWith('th_inj_')) {{
          const k = iid.slice('th_inj_'.length);
          thInjectedPrompts[k] = {{
            id: k,
            position: item.position || 'depth',
            role: item.role || 'system',
            depth: Number(item.depth ?? 1),
            content: String(item.content || ''),
            enabled: item.enabled !== false,
          }};
        }} else if (!iid.startsWith('st_ready_')) {{
          _manualPromptInjections.push(item);
        }}
      }}
    }} catch (_) {{}}
    const registeredMacros = Object.assign({{}}, INITIAL.hooks?.macros || {{}});
    const registeredCommands = [...(INITIAL.hooks?.slashCommands || [])];
    const localVariables = {{}};
    let _lastOaiPromptsSig = '';
    try {{
      _lastOaiPromptsSig = JSON.stringify({{
        p: oai_settings.prompts || [],
        o: oai_settings.prompt_order || [],
      }});
    }} catch (_) {{}}

    function syncModelDom(modelName) {{
      oai_settings.openai_model = modelName || '未配置模型';
      const bannerEl = document.getElementById('moyu_banner_model');
      if (bannerEl) bannerEl.textContent = oai_settings.openai_model;
      const sel = document.getElementById('model_openai_select');
      if (sel) {{
        sel.innerHTML = '';
        const opt = document.createElement('option');
        opt.value = oai_settings.openai_model;
        opt.textContent = oai_settings.openai_model;
        opt.selected = true;
        sel.appendChild(opt);
      }}
      const pSel = document.getElementById('settings_preset_openai');
      if (pSel) {{
        pSel.innerHTML = '';
        presetState.list.forEach(p => {{
          const opt = document.createElement('option');
          opt.value = p.name;
          opt.textContent = p.name;
          opt.selected = p.id === presetState.activeId || p.name === presetState.activeName;
          pSel.appendChild(opt);
        }});
      }}
    }}
    syncModelDom(INITIAL.activeModel);

    function notifyParent(type, payload) {{
      const msg = JSON.stringify({{ source: 'moyu_plugin_sandbox', pluginId: INITIAL.pluginId, type, payload }});
      try {{ window.parent && window.parent !== window && window.parent.postMessage(msg, '*'); }} catch (_) {{}}
      try {{ window.chrome?.webview?.postMessage && window.chrome.webview.postMessage(msg); }} catch (_) {{}}
      try {{ window.MoyuAndroidPluginBridge?.postMessage && window.MoyuAndroidPluginBridge.postMessage(msg); }} catch (_) {{}}
    }}

    async function persistState(body) {{
      const resp = await fetch('./state?stoken=' + encodeURIComponent(STOKEN), {{
        method: 'PUT',
        headers: {{ 'Content-Type': 'application/json', 'X-Plugin-Sandbox-Token': STOKEN }},
        body: JSON.stringify(body),
      }});
      const json = await resp.json().catch(() => ({{}}));
      notifyParent('state_synced', {{ ok: resp.ok }});
      return json;
    }}

    async function ensurePresetLoaded(presetObj) {{
      if (!presetObj || !presetObj.id) return presetObj;
      if (presetObj.promptsLoaded !== false && Array.isArray(presetObj.prompts) && presetObj.prompts.length > 0) {{
        return presetObj;
      }}
      try {{
        const resp = await fetch('./presets/' + encodeURIComponent(presetObj.id) + '?stoken=' + encodeURIComponent(STOKEN));
        if (resp.ok) {{
          const json = await resp.json().catch(() => ({{}}));
          if (json && json.preset) {{
            const idx = presetState.list.findIndex(p => p.id === json.preset.id);
            if (idx >= 0) presetState.list[idx] = json.preset;
            return json.preset;
          }}
        }}
      }} catch (_) {{}}
      return presetObj;
    }}

    async function savePresetToServer(presetObj) {{
      if (!presetObj || !presetObj.id) return null;
      const existing = presetState.list.find(p => p.id === presetObj.id);
      const wasActive = (presetObj.id === presetState.activeId || presetObj.name === presetState.activeName);
      // 防止将未完整加载的空 prompts 误写回服务器导致覆盖清空预设
      const safePrompts = (Array.isArray(presetObj.prompts) && presetObj.prompts.length > 0)
        ? presetObj.prompts
        : (existing && existing.promptsLoaded === false ? undefined : presetObj.prompts);
      const resp = await fetch('./presets/' + encodeURIComponent(presetObj.id) + '?stoken=' + encodeURIComponent(STOKEN), {{
        method: 'PUT',
        headers: {{ 'Content-Type': 'application/json', 'X-Plugin-Sandbox-Token': STOKEN }},
        body: JSON.stringify({{
          name: presetObj.name,
          characterId: INITIAL.characterId || '',
          sampling: presetObj.sampling || presetObj.settings,
          settings: presetObj.settings || presetObj.sampling,
          prompts: safePrompts,
          prompt_order: safePrompts !== undefined ? presetObj.prompt_order : undefined,
          extensions: presetObj.extensions,
        }}),
      }});
      const json = await resp.json().catch(() => ({{}}));
      if (json && json.preset) {{
        const idx = presetState.list.findIndex(p => p.id === json.preset.id);
        if (idx >= 0) presetState.list[idx] = json.preset;
        else presetState.list.unshift(json.preset);
        if (wasActive || json.preset.id === presetState.activeId || json.preset.name === presetState.activeName) {{
          presetState.activeId = json.preset.id;
          presetState.activeName = json.preset.name;
          oai_settings.preset_settings_openai = json.preset.name;
          oai_settings.prompts = json.preset.prompts || [];
          oai_settings.prompt_order = json.preset.prompt_order || [];
          try {{
            _lastOaiPromptsSig = JSON.stringify({{
              p: oai_settings.prompts || [],
              o: oai_settings.prompt_order || [],
            }});
          }} catch (_) {{}}
        }}
        syncModelDom(oai_settings.openai_model);
        notifyParent('preset_changed', {{ presetId: json.preset.id, name: json.preset.name }});
        notifyParent('state_synced', {{ ok: true }});
      }}
      return json?.preset || null;
    }}

    async function createPresetOnServer(name, presetObj) {{
      const resp = await fetch('./presets?stoken=' + encodeURIComponent(STOKEN), {{
        method: 'POST',
        headers: {{ 'Content-Type': 'application/json', 'X-Plugin-Sandbox-Token': STOKEN }},
        body: JSON.stringify({{
          name: String(name || presetObj?.name || '插件新建预设'),
          description: String(presetObj?.description || ''),
          sampling: presetObj?.sampling || presetObj?.settings || {{}},
          settings: presetObj?.settings || presetObj?.sampling || {{}},
          prompts: Array.isArray(presetObj?.prompts) ? presetObj.prompts : [],
          prompt_order: Array.isArray(presetObj?.prompt_order) ? presetObj.prompt_order : undefined,
          extensions: presetObj?.extensions || undefined,
        }}),
      }});
      const json = await resp.json().catch(() => ({{}}));
      if (json && json.preset) {{
        presetState.list.unshift(json.preset);
        syncModelDom(oai_settings.openai_model);
        notifyParent('preset_changed', {{ presetId: json.preset.id, name: json.preset.name }});
      }}
      return json?.preset || null;
    }}

    async function deletePresetOnServer(presetId) {{
      const resp = await fetch('./presets/' + encodeURIComponent(presetId) + '?stoken=' + encodeURIComponent(STOKEN), {{
        method: 'DELETE',
        headers: {{ 'X-Plugin-Sandbox-Token': STOKEN }},
      }});
      if (resp.ok) {{
        presetState.list = presetState.list.filter(p => p.id !== presetId);
        syncModelDom(oai_settings.openai_model);
        notifyParent('preset_changed', {{ deletedId: presetId }});
      }}
      return resp.ok;
    }}

    async function selectPresetOnServer(presetObj) {{
      if (!presetObj) return false;
      const loaded = await ensurePresetLoaded(presetObj);
      presetState.activeId = loaded.id;
      presetState.activeName = loaded.name;
      oai_settings.preset_settings_openai = loaded.name;
      oai_settings.prompts = loaded.prompts || [];
      oai_settings.prompt_order = loaded.prompt_order || [];
      try {{
        _lastOaiPromptsSig = JSON.stringify({{
          p: oai_settings.prompts || [],
          o: oai_settings.prompt_order || [],
        }});
      }} catch (_) {{}}
      syncModelDom(oai_settings.openai_model);
      const resp = await fetch('./presets/' + encodeURIComponent(loaded.id) + '/select?stoken=' + encodeURIComponent(STOKEN), {{
        method: 'POST',
        headers: {{ 'Content-Type': 'application/json', 'X-Plugin-Sandbox-Token': STOKEN }},
        body: JSON.stringify({{ characterId: INITIAL.characterId || '' }}),
      }}).catch(() => null);
      eventSource.emit(event_types.PRESET_CHANGED, loaded.name);
      notifyParent('preset_changed', {{ presetId: loaded.id, name: loaded.name }});
      return Boolean(resp && resp.ok);
    }}

    // 智能运行时指令与正则桥接：提取双马尾/思考控制/抗截断/尾部预填充、以及 Ny八股去除器等扩展的正则规则，同步到后端执行管线
    let _lastDerivedHash = '';
    let _lastDerivedRxHash = '';
    let _lastReadyInjHash = '';
    let _hadDerivedOverrides = false;
    let _deriveTimer = null;
    try {{
      const initOv = (INITIAL.hooks && INITIAL.hooks.requestOverrides) || {{}};
      const seeded = {{}};
      if (initOv.thinkingMode && initOv.thinkingMode !== 'follow') seeded.thinkingMode = initOv.thinkingMode;
      if (initOv.reasoningEffort) seeded.reasoningEffort = initOv.reasoningEffort;
      if (typeof initOv.stream === 'boolean') seeded.stream = initOv.stream;
      if (initOv.sessionIdMode && initOv.sessionIdMode !== 'off') seeded.sessionIdMode = initOv.sessionIdMode;
      if (initOv.antiTruncation) seeded.antiTruncation = true;
      if (initOv.assistantPrefill) seeded.assistantPrefill = initOv.assistantPrefill;
      if (initOv.extraBody && Object.keys(initOv.extraBody).length) seeded.extraBody = initOv.extraBody;
      for (const nk of ['temperature', 'top_p', 'top_k', 'min_p', 'max_tokens', 'frequency_penalty', 'presence_penalty']) {{
        if (initOv[nk] !== null && initOv[nk] !== undefined) seeded[nk] = initOv[nk];
      }}
      if (Object.keys(seeded).length) {{
        _lastDerivedHash = JSON.stringify(seeded);
        _hadDerivedOverrides = true;
      }}
      const initRx = Array.isArray(INITIAL.hooks && INITIAL.hooks.regexRules)
        ? INITIAL.hooks.regexRules.filter(r => r && String(r.id || '').startsWith('st_ext_rx_'))
        : [];
      if (initRx.length) _lastDerivedRxHash = JSON.stringify(initRx);
      const initReadyInj = Array.isArray(INITIAL.hooks && INITIAL.hooks.promptInjections)
        ? INITIAL.hooks.promptInjections.filter(r => r && String(r.id || '').startsWith('st_ready_'))
        : [];
      if (initReadyInj.length) _lastReadyInjHash = JSON.stringify(initReadyInj);
    }} catch (_) {{}}

    function extractRegexRulesFromSandbox() {{
      const bridged = [];
      let foundRegexHost = false;
      try {{
        const candidates = [extension_settings];
        if (extension_settings && typeof extension_settings === 'object') {{
          for (const val of Object.values(extension_settings)) {{
            if (val && typeof val === 'object' && !Array.isArray(val)) candidates.push(val);
          }}
        }}
        for (const blob of candidates) {{
          if (!blob || !Array.isArray(blob.regexRules)) continue;
          foundRegexHost = true;
          // 尊重插件总开关及「只标出来，我自己点」(mode === 'review') 模式：不强制自动改写正文
          if (blob.enabled === false || blob.masterSwitch === false || String(blob.mode || '').toLowerCase() === 'review') continue;
          for (let i = 0; i < blob.regexRules.length && bridged.length < 150; i++) {{
            const rule = blob.regexRules[i];
            if (!rule || rule.enabled === false || rule.disabled === true) continue;
            const rawPat = String(rule.pattern || rule.findRegex || '').trim();
            if (!rawPat || rawPat.length > 3800) continue;
            let findRegex = rawPat;
            if (!findRegex.startsWith('/')) {{
              const flags = String(rule.flags || 'g').replace(/[^gimsu]/g, '') || 'g';
              findRegex = '/' + findRegex.replace(/\\//g, '\\\\/') + '/' + (flags.includes('g') ? flags : flags + 'g');
            }}
            const rep = String(rule.replacement ?? rule.replaceString ?? '');
            const hasPool = !rep.includes('{{{{') && (rep.includes('/') || rep.includes('|') || rep.includes('[删除]') || rep.includes('[空]'));
            const places = Array.isArray(rule.placement) && rule.placement.length ? rule.placement : [2];
            bridged.push({{
              id: 'st_ext_rx_' + (bridged.length + 1),
              scriptName: String(rule.name || rule.scriptName || ('扩展正则 ' + (bridged.length + 1))).slice(0, 80),
              findRegex,
              replaceString: rep.slice(0, 260000),
              placement: places,
              disabled: false,
              ...(Array.isArray(rule.trimStrings) && rule.trimStrings.length ? {{ trimStrings: rule.trimStrings }} : {{}}),
              ...(rule.promptOnly ? {{ promptOnly: true }} : {{}}),
              ...(rule.markdownOnly ? {{ markdownOnly: true }} : {{}}),
              ...(hasPool ? {{ candidatePool: true }} : {{}}),
              ...(rule.applyToDialogue ? {{ applyToDialogue: true }} : {{}}),
              ...(rule.keepFirst ? {{ keepFirst: true }} : {{}}),
              ...(rule.category ? {{ category: String(rule.category).slice(0, 32) }} : {{}}),
            }});
          }}
        }}
      }} catch (_) {{}}
      return {{ foundRegexHost, bridged }};
    }}
    function _normalizeEffortValue(raw) {{
      if (raw === null || raw === undefined || raw === '') return '';
      if (typeof raw === 'number') {{
        if (raw <= 0) return 'none';
        if (raw <= 0.15) return 'minimal';
        if (raw <= 0.35) return 'low';
        if (raw <= 0.65) return 'medium';
        return 'high';
      }}
      const s = String(raw).trim().toLowerCase();
      if (s === 'min' || s === 'minimum') return 'minimal';
      if (s === 'max' || s === 'maximum') return 'high';
      if (['none', 'minimal', 'low', 'medium', 'high'].includes(s)) return s;
      const num = parseFloat(s);
      if (!Number.isNaN(num)) return _normalizeEffortValue(num);
      return '';
    }}

    function _collectConfigBlobs(root, out, depth = 0, seen = new Set()) {{
      if (!root || typeof root !== 'object' || Array.isArray(root) || depth > 3 || seen.has(root)) return;
      seen.add(root);
      // 若当前子树存在显式主开关且关闭，跳过其内部覆写项
      if (root.enabled === false || root.masterSwitch === false || root.globalEnabled === false || root.mainSwitch === false) {{
        return;
      }}
      out.push(root);
      for (const [k, v] of Object.entries(root)) {{
        if (k === '__localStorage' || k === 'regexRules' || k === 'prompts' || k === 'stats') continue;
        if (v && typeof v === 'object' && !Array.isArray(v)) {{
          _collectConfigBlobs(v, out, depth + 1, seen);
        }}
      }}
    }}

    function extractRuntimeDirectivesFromSandbox() {{
      const patch = {{}};
      const readyInjections = [];
      const extraBody = {{}};
      const blobs = [];
      const seenBlobs = new Set();
      _collectConfigBlobs(extension_settings, blobs, 0, seenBlobs);
      try {{
        for (let i = 0; i < window.localStorage.length; i++) {{
          const k = window.localStorage.key(i);
          if (!k || k.startsWith(_lsPrefix)) continue;
          const v = window.localStorage.getItem(k);
          if (v && v.length <= 120000 && v.trim().startsWith('{{')) {{
            try {{
              const obj = JSON.parse(v);
              if (obj && typeof obj === 'object') _collectConfigBlobs(obj, blobs, 0, seenBlobs);
            }} catch (_) {{}}
          }}
        }}
      }} catch (_) {{}}

      for (const blob of blobs) {{
        if (!blob || typeof blob !== 'object') continue;
        const tm = blob.thinkingMode ?? blob.nativeThinkingMode ?? blob.thinkMode ?? blob.thinking_mode;
        if (tm !== undefined && tm !== null && tm !== '') {{
          const tms = String(tm).toLowerCase();
          if (['follow', 'control', 'disable'].includes(tms)) patch.thinkingMode = tms;
          else if (tms === 'off' || tms === 'none' || tms === 'ban' || tms === 'false') patch.thinkingMode = 'disable';
          else if (tms === 'on' || tms === 'custom' || tms === 'enable' || tms === 'true') patch.thinkingMode = 'control';
        }}
        const eff = _normalizeEffortValue(blob.reasoningEffort ?? blob.effortLevel ?? blob.reasoning_effort ?? blob.thinkEffort);
        if (eff) {{
          patch.reasoningEffort = eff;
          if (!patch.thinkingMode) patch.thinkingMode = eff === 'none' ? 'disable' : 'control';
        }}
        const tb = blob.thinkingBudget ?? blob.thinking_budget ?? blob.budget_tokens;
        if (typeof tb === 'number' && Number.isFinite(tb) && tb >= 0) {{
          extraBody.thinking_budget = Math.floor(tb);
          if (tb === 0 && !patch.thinkingMode) patch.thinkingMode = 'disable';
          else if (tb > 0 && !patch.thinkingMode) patch.thinkingMode = 'control';
        }}
        if (typeof blob.stream === 'boolean') patch.stream = blob.stream;
        else if (typeof blob.useStream === 'boolean') patch.stream = blob.useStream;
        else if (typeof blob.stream_openai === 'boolean') patch.stream = blob.stream_openai;
        const sid = blob.sessionIdMode ?? blob.session_id_mode ?? blob.sessionMode;
        if (sid !== undefined && sid !== null && sid !== '') {{
          const sids = String(sid).toLowerCase();
          if (['off', 'fixed', 'random'].includes(sids)) patch.sessionIdMode = sids;
        }}
        if (typeof blob.antiTruncation === 'boolean') patch.antiTruncation = blob.antiTruncation;
        else if (typeof blob.streamAntiTruncation === 'boolean') patch.antiTruncation = blob.streamAntiTruncation;
        else if (typeof blob.anti_truncation === 'boolean') patch.antiTruncation = blob.anti_truncation;
        const pf = blob.assistantPrefill ?? blob.tailPrefill ?? blob.assistant_prefill;
        if (typeof pf === 'string' && pf.trim()) {{
          patch.assistantPrefill = pf.slice(0, 500);
        }}
        for (const [srcK, dstK] of [
          ['temperature', 'temperature'],
          ['top_p', 'top_p'],
          ['topP', 'top_p'],
          ['top_k', 'top_k'],
          ['topK', 'top_k'],
          ['min_p', 'min_p'],
          ['minP', 'min_p'],
          ['max_tokens', 'max_tokens'],
          ['maxTokens', 'max_tokens'],
          ['frequency_penalty', 'frequency_penalty'],
          ['presence_penalty', 'presence_penalty'],
        ]) {{
          if (typeof blob[srcK] === 'number' && Number.isFinite(blob[srcK])) {{
            patch[dstK] = blob[srcK];
          }}
        }}
      }}

      const _isSystemStateBlock = (txt) => {{
        const s = String(txt || '').trim();
        if (!s) return false;
        if (/^(?:\\\\n)+\\s*</.test(s)) return true;
        return /<(?:current_event|progress|world_info|story_state|memory_vault|story_progress|system_prompt)\\b/i.test(s);
      }};

      // 若插件监听了 CHAT_COMPLETION_SETTINGS_READY，使用干净中性基线做无副作用试探，完整捕获全部参数与注入改写
      const readyListeners = listeners.get(event_types.CHAT_COMPLETION_SETTINGS_READY) || [];
      if (readyListeners.length > 0) {{
        const baseTemp = Number(activePresetInit?.sampling?.temperature ?? 0.85);
        const baseMax = Number(activePresetInit?.sampling?.max_tokens ?? 2048);
        const probe = {{
          model: oai_settings.openai_model,
          messages: [
            {{ role: 'system', content: '__moyu_probe_sys__' }},
            {{ role: 'user', content: '__moyu_probe_user__' }},
          ],
          temperature: baseTemp,
          max_tokens: baseMax,
          stream: true,
          reasoning_effort: '',
        }};
        for (const fn of readyListeners) {{
          try {{ fn(probe); }} catch (_) {{}}
        }}
        const probedEff = _normalizeEffortValue(
          probe.reasoning_effort ?? (probe.reasoning && typeof probe.reasoning === 'object' ? probe.reasoning.effort : '')
        );
        if (probedEff) {{
          patch.reasoningEffort = probedEff;
          patch.thinkingMode = probedEff === 'none' ? 'disable' : 'control';
        }}
        if (probe.enable_thinking === false) {{
          patch.thinkingMode = 'disable';
        }} else if (probe.enable_thinking === true && !patch.thinkingMode) {{
          patch.thinkingMode = 'control';
        }}
        const probedBudget =
          probe.thinking_budget ??
          probe.budget_tokens ??
          (probe.thinking && typeof probe.thinking === 'object' ? probe.thinking.budget_tokens : undefined) ??
          (probe.thinkingConfig && typeof probe.thinkingConfig === 'object' ? probe.thinkingConfig.thinkingBudget : undefined);
        if (typeof probedBudget === 'number' && Number.isFinite(probedBudget) && probedBudget >= 0) {{
          extraBody.thinking_budget = Math.floor(probedBudget);
          patch.thinkingMode = probedBudget === 0 ? 'disable' : 'control';
        }}
        if (probe.thinking && typeof probe.thinking === 'object' && String(probe.thinking.type || '').toLowerCase() === 'disabled') {{
          patch.thinkingMode = 'disable';
        }}
        if (typeof probe.stream === 'boolean' && probe.stream !== true) {{
          patch.stream = probe.stream;
        }}
        if (typeof probe.temperature === 'number' && Number.isFinite(probe.temperature) && Math.abs(probe.temperature - baseTemp) > 1e-4) {{
          patch.temperature = probe.temperature;
        }}
        if (typeof probe.max_tokens === 'number' && Number.isFinite(probe.max_tokens) && probe.max_tokens !== baseMax) {{
          patch.max_tokens = Math.floor(probe.max_tokens);
        }}
        for (const numKey of ['top_p', 'top_k', 'min_p', 'frequency_penalty', 'presence_penalty']) {{
          if (typeof probe[numKey] === 'number' && Number.isFinite(probe[numKey])) {{
            patch[numKey] = probe[numKey];
          }}
        }}
        if (typeof probe.seed === 'number' && Number.isFinite(probe.seed)) extraBody.seed = Math.floor(probe.seed);
        if (typeof probe.repetition_penalty === 'number' && Number.isFinite(probe.repetition_penalty)) extraBody.repetition_penalty = probe.repetition_penalty;
        if (Array.isArray(probe.messages) && probe.messages.length > 2) {{
          const userIdx = probe.messages.findIndex(m => m && m.content === '__moyu_probe_user__');
          let extraSeq = 0;
          for (let origIdx = 0; origIdx < probe.messages.length; origIdx++) {{
            const em = probe.messages[origIdx];
            if (!em || em.content === '__moyu_probe_sys__' || em.content === '__moyu_probe_user__') continue;
            const txt = String(em.content || '').trim();
            if (!txt) continue;
            extraSeq += 1;
            const role = ['system', 'user', 'assistant'].includes(String(em.role || '')) ? String(em.role) : 'system';
            const isSysData = _isSystemStateBlock(txt);
            const isBeforeUser = userIdx >= 0 && origIdx < userIdx;
            if (role === 'assistant' && !isSysData && !isBeforeUser && origIdx === probe.messages.length - 1) {{
              patch.assistantPrefill = txt.slice(0, 500);
            }} else {{
              readyInjections.push({{
                id: 'st_ready_s_' + extraSeq,
                name: '脚本动态注入 ' + extraSeq,
                position: (isSysData || isBeforeUser) ? 'before_last_user' : 'after_last_user',
                role: isSysData ? 'system' : role,
                depth: (isSysData || isBeforeUser) ? 1 : 0,
                content: txt.slice(0, 8000),
                enabled: true,
              }});
            }}
          }}
        }}
      }}

      // 若插件监听了 CHAT_COMPLETION_PROMPT_READY，也做无副作用试探提取其附加的提示词或 prefill
      const promptReadyListeners = listeners.get(event_types.CHAT_COMPLETION_PROMPT_READY) || [];
      if (promptReadyListeners.length > 0) {{
        const pEvent = {{
          chat: [
            {{ role: 'system', content: '__moyu_probe_sys__' }},
            {{ role: 'user', content: '__moyu_probe_user__' }},
          ],
          dryRun: true,
        }};
        for (const fn of promptReadyListeners) {{
          try {{ fn(pEvent); }} catch (_) {{}}
        }}
        if (Array.isArray(pEvent.chat) && pEvent.chat.length > 2) {{
          const userIdx = pEvent.chat.findIndex(m => m && m.content === '__moyu_probe_user__');
          let extraSeq = 0;
          for (let origIdx = 0; origIdx < pEvent.chat.length; origIdx++) {{
            const em = pEvent.chat[origIdx];
            if (!em || em.content === '__moyu_probe_sys__' || em.content === '__moyu_probe_user__') continue;
            const txt = String(em.content || '').trim();
            if (!txt) continue;
            extraSeq += 1;
            const role = ['system', 'user', 'assistant'].includes(String(em.role || '')) ? String(em.role) : 'system';
            const isSysData = _isSystemStateBlock(txt);
            const isBeforeUser = userIdx >= 0 && origIdx < userIdx;
            if (role === 'assistant' && !isSysData && !isBeforeUser && origIdx === pEvent.chat.length - 1 && !patch.assistantPrefill) {{
              patch.assistantPrefill = txt.slice(0, 500);
            }} else {{
              readyInjections.push({{
                id: 'st_ready_p_' + extraSeq,
                name: '脚本提示词钩子 ' + extraSeq,
                position: (isSysData || isBeforeUser) ? 'before_last_user' : 'after_last_user',
                role: isSysData ? 'system' : role,
                depth: (isSysData || isBeforeUser) ? 1 : 0,
                content: txt.slice(0, 8000),
                enabled: true,
              }});
            }}
          }}
        }}
      }}

      if (oai_settings.reasoning_effort && oai_settings.reasoning_effort !== _initOaiEffort) {{
        const oe = _normalizeEffortValue(oai_settings.reasoning_effort);
        if (oe && !patch.reasoningEffort) {{
          patch.reasoningEffort = oe;
          if (!patch.thinkingMode) patch.thinkingMode = oe === 'none' ? 'disable' : 'control';
        }}
      }}
      if (typeof oai_settings.stream_openai === 'boolean' && oai_settings.stream_openai !== _initOaiStream && patch.stream === undefined) {{
        patch.stream = oai_settings.stream_openai;
      }}

      if (Object.keys(extraBody).length) patch.extraBody = extraBody;
      return {{ patch, readyInjections }};
    }}

    function buildCombinedPromptInjections(readyInjections) {{
      const list = [..._manualPromptInjections];
      for (const [k, v] of Object.entries(extension_prompts)) {{
        if (!v || !String(v.value || '').trim() || Number(v.position) === -1) continue;
        const posNum = Number(v.position ?? 0);
        const posStr = posNum === 2 ? 'system_prefix' : (posNum === 1 ? 'depth' : 'system_suffix');
        const roleStr = Number(v.role) === 1 ? 'user' : (Number(v.role) === 2 ? 'assistant' : 'system');
        list.push({{
          id: 'st_prompt_' + k,
          name: 'ST 扩展注入: ' + k,
          position: posStr,
          role: roleStr,
          depth: Number(v.depth ?? 1),
          content: String(v.value || ''),
          enabled: true,
        }});
      }}
      for (const [k, v] of Object.entries(thInjectedPrompts)) {{
        if (!v || !String(v.content || '').trim() || v.enabled === false) continue;
        list.push({{
          id: 'th_inj_' + k,
          name: '酒馆助手注入: ' + k,
          position: v.position || 'depth',
          role: v.role || 'system',
          depth: Number(v.depth ?? 1),
          content: String(v.content || ''),
          enabled: true,
        }});
      }}
      if (Array.isArray(readyInjections) && readyInjections.length) {{
        for (const r of readyInjections) list.push(r);
      }}
      return list;
    }}

    function _buildHooksPayloadFromDerived(derived, rxInfo) {{
      const hooksPayload = {{}};
      const logParts = [];
      const patch = derived.patch || {{}};
      const keys = Object.keys(patch);
      if (keys.length) {{
        const hash = JSON.stringify(patch);
        if (hash !== _lastDerivedHash) {{
          _lastDerivedHash = hash;
          _hadDerivedOverrides = true;
          hooksPayload.requestOverrides = patch;
          logParts.push('运行参数(' + keys.join(', ') + ')');
        }}
      }} else if (_hadDerivedOverrides) {{
        // 用户在插件面板内关闭了之前开启的参数覆盖 -> 显式清回默认中性态，防止旧覆盖粘连不消退
        _hadDerivedOverrides = false;
        _lastDerivedHash = '';
        hooksPayload.requestOverrides = {{
          thinkingMode: 'follow',
          reasoningEffort: '',
          stream: null,
          sessionIdMode: 'off',
          assistantPrefill: '',
          antiTruncation: false,
          extraBody: {{}},
        }};
        logParts.push('已重置插件参数覆盖');
      }}
      const readyInjs = derived.readyInjections || [];
      const readyHash = JSON.stringify(readyInjs);
      if (readyHash !== _lastReadyInjHash) {{
        _lastReadyInjHash = readyHash;
        hooksPayload.promptInjections = buildCombinedPromptInjections(readyInjs);
        logParts.push('提示词钩子 ' + readyInjs.length + ' 条');
      }}
      if (rxInfo.foundRegexHost) {{
        const rxHash = JSON.stringify(rxInfo.bridged);
        if (rxHash !== _lastDerivedRxHash) {{
          _lastDerivedRxHash = rxHash;
          const manualRx = Array.isArray(INITIAL.hooks && INITIAL.hooks.regexRules)
            ? INITIAL.hooks.regexRules.filter(r => r && !String(r.id || '').startsWith('st_ext_rx_'))
            : [];
          hooksPayload.regexRules = [...manualRx, ...rxInfo.bridged].slice(0, 160);
          logParts.push('正则规则 ' + rxInfo.bridged.length + ' 条');
        }}
      }}
      return {{ hooksPayload, logParts }};
    }}

    function scheduleDerivedDirectivesSync() {{
      clearTimeout(_deriveTimer);
      _deriveTimer = setTimeout(() => {{
        const derived = extractRuntimeDirectivesFromSandbox();
        const rxInfo = extractRegexRulesFromSandbox();
        const {{ hooksPayload, logParts }} = _buildHooksPayloadFromDerived(derived, rxInfo);
        if (!Object.keys(hooksPayload).length) return;
        persistState({{
          hooks: hooksPayload,
          mergeHooks: true,
          logStage: 'directive_bridge',
          logMessage: '已自动桥接脚本：' + logParts.join('、'),
        }}).catch(() => {{}});
      }}, 700);
    }}

    let saveTimer = null;
    let _lastSavedSettingsJson = '';
    try {{ _lastSavedSettingsJson = JSON.stringify(extension_settings || {{}}); }} catch (_) {{}}
    function flushMergedSettingsAndDirectives(logStage, logMessage) {{
      // 检测扩展是否直接改写了 oai_settings.prompts / prompt_order，若是则自动同步回后端当前预设
      try {{
        const curOaiSig = JSON.stringify({{
          p: oai_settings.prompts || [],
          o: oai_settings.prompt_order || [],
        }});
        if (curOaiSig !== _lastOaiPromptsSig && Array.isArray(oai_settings.prompts) && oai_settings.prompts.length > 0) {{
          _lastOaiPromptsSig = curOaiSig;
          const activeTarget = presetState.list.find(p => p.id === presetState.activeId);
          if (activeTarget) {{
            savePresetToServer({{
              id: activeTarget.id,
              name: activeTarget.name,
              prompts: oai_settings.prompts,
              prompt_order: oai_settings.prompt_order,
              sampling: Object.assign({{}}, activeTarget.sampling || {{}}, {{
                temperature: Number(oai_settings.temp_openai ?? activeTarget.sampling?.temperature ?? 0.85),
                max_tokens: Number(oai_settings.openai_max_tokens ?? activeTarget.sampling?.max_tokens ?? 2048),
              }}),
              extensions: activeTarget.extensions,
            }}).catch(() => {{}});
          }}
        }}
      }} catch (_) {{}}

      let curJson = '';
      try {{ curJson = JSON.stringify(extension_settings || {{}}); }} catch (_) {{}}
      const settingsChanged = curJson && curJson !== _lastSavedSettingsJson;
      const body = {{}};
      if (settingsChanged) {{
        _lastSavedSettingsJson = curJson;
        body.settings = extension_settings;
      }}
      const derived = extractRuntimeDirectivesFromSandbox();
      const rxInfo = extractRegexRulesFromSandbox();
      const {{ hooksPayload, logParts }} = _buildHooksPayloadFromDerived(derived, rxInfo);
      if (Object.keys(hooksPayload).length) {{
        body.hooks = hooksPayload;
        body.mergeHooks = true;
      }}
      if (!body.settings && !body.hooks) return;
      body.logStage = body.hooks ? 'directive_bridge' : (logStage || 'settings');
      body.logMessage = body.hooks
        ? ('已自动桥接脚本：' + logParts.join('、'))
        : (logMessage || '插件已保存扩展设置');
      persistState(body).catch(() => {{}});
    }}
    function saveSettingsDebounced() {{
      clearTimeout(saveTimer);
      clearTimeout(_deriveTimer);
      saveTimer = setTimeout(() => {{
        flushMergedSettingsAndDirectives('settings', '插件已保存扩展设置');
      }}, 420);
    }}

    function syncPromptsToHooks() {{
      const injections = buildCombinedPromptInjections([]);
      persistState({{
        hooks: {{ promptInjections: injections }},
        mergeHooks: true,
        logMessage: '已同步 ' + injections.length + ' 条扩展提示词注入',
        logStage: 'prompt_hook',
      }}).catch(() => {{}});
    }}

    const presetManagerShim = {{
      getSelectedPresetName: () => presetState.activeName,
      getPresetList: () => ({{
        presets: presetState.list.map(p => p.name),
        preset_names: Object.fromEntries(presetState.list.map((p, i) => [p.name, i])),
      }}),
      getCompletionPresetByName: (name) => {{
        const found = presetState.list.find(p => p.name === name) || presetState.list.find(p => p.id === presetState.activeId) || presetState.list[0];
        if (!found) return null;
        return Object.assign(
          {{
            name: found.name,
            prompts: found.prompts || [],
            prompt_order: found.prompt_order || [],
            extensions: found.extensions || {{}},
          }},
          found.sampling || {{}},
        );
      }},
      savePreset: async (name, data) => {{
        const found = presetState.list.find(p => p.name === name) || presetState.list.find(p => p.id === presetState.activeId);
        if (!found) return await createPresetOnServer(name, data);
        const nextPrompts = Array.isArray(data?.prompts) ? data.prompts : found.prompts;
        const nextSampling = Object.assign({{}}, found.sampling || {{}}, data?.sampling || data?.settings || {{}});
        return await savePresetToServer({{
          id: found.id,
          name: name || found.name,
          prompts: nextPrompts,
          prompt_order: Array.isArray(data?.prompt_order) ? data.prompt_order : found.prompt_order,
          sampling: nextSampling,
          extensions: data?.extensions || found.extensions,
        }});
      }},
      deletePreset: async (name) => {{
        const found = presetState.list.find(p => p.name === name);
        return found ? await deletePresetOnServer(found.id) : false;
      }},
      selectPreset: (name) => {{
        const found = presetState.list.find(p => p.name === name);
        if (found) selectPresetOnServer(found);
      }},
    }};

    const _hostLocalLlm = {{ active: false, modelName: '' }};
    const _pendingHostLlmReqs = new Map();
    const _chatMetaKey = INITIAL.characterId || '_global';
    const chatMetadataObj = Object.assign({{}}, INITIAL.chatMetadata || {{}});
    const liveChatList = Array.isArray(INITIAL.chat) ? [...INITIAL.chat] : [];
    function _buildStCharacterEntry(card, fallbackName) {{
      const name = String(card?.name || fallbackName || '').trim();
      if (!name) return null;
      const desc = String(card?.description || '');
      const pers = String(card?.personality || '');
      const scen = String(card?.scenario || '');
      const firstMes = String(card?.first_mes || '');
      return {{
        name,
        avatar: String(card?.avatar || ''),
        description: desc,
        personality: pers,
        scenario: scen,
        first_mes: firstMes,
        mes_example: '',
        data: {{
          name,
          description: desc,
          personality: pers,
          scenario: scen,
          first_mes: firstMes,
          mes_example: '',
          extensions: {{}},
        }},
      }};
    }}
    const _initCharEntry = _buildStCharacterEntry(INITIAL.characterCard, INITIAL.characterName);
    const liveCharacters = _initCharEntry ? [_initCharEntry] : [];

    function _syncChatMetadataToExtensionSettings() {{
      if (!extension_settings.__chatMetadata || typeof extension_settings.__chatMetadata !== 'object') {{
        extension_settings.__chatMetadata = {{}};
      }}
      extension_settings.__chatMetadata[_chatMetaKey] = Object.assign({{}}, chatMetadataObj);
    }}
    function saveMetadataDebounced() {{
      _syncChatMetadataToExtensionSettings();
      saveSettingsDebounced();
    }}
    async function saveMetadata() {{
      _syncChatMetadataToExtensionSettings();
      flushMergedSettingsAndDirectives('chat_metadata', '已保存会话元数据');
    }}

    function _extractTextFromContent(raw) {{
      if (typeof raw === 'string') return raw;
      if (Array.isArray(raw)) {{
        return raw.map(item => (typeof item === 'string' ? item : String(item?.text || item?.content || ''))).filter(Boolean).join('\\n');
      }}
      return raw == null ? '' : String(raw);
    }}

    function _expandOrderedPrompts(orderedPrompts, userInput, maxHistory) {{
      const out = [];
      const limit = Number.isFinite(Number(maxHistory)) && Number(maxHistory) > 0 ? Number(maxHistory) : 20;
      for (const item of orderedPrompts) {{
        if (typeof item === 'string') {{
          const key = item.trim().toLowerCase();
          if (key === 'chat_history') {{
            const slice = liveChatList.slice(-limit);
            for (const m of slice) {{
              const txt = String(m?.mes || '').trim();
              if (!txt || txt === '（已中断生成）') continue;
              out.push({{ role: m.is_system ? 'system' : (m.is_user ? 'user' : 'assistant'), content: txt }});
            }}
          }} else if (key === 'char_description' || key === 'char_personality' || key === 'scenario') {{
            const c0 = liveCharacters[0];
            if (c0) {{
              const val = key === 'char_description' ? c0.description : (key === 'char_personality' ? c0.personality : c0.scenario);
              if (val) out.push({{ role: 'system', content: val }});
            }}
          }} else if (key === 'user_input') {{
            const u = String(userInput || '').trim();
            if (u) out.push({{ role: 'user', content: u }});
          }} else if (item.trim()) {{
            out.push({{ role: 'system', content: item.trim() }});
          }}
        }} else if (item && typeof item === 'object') {{
          const roleRaw = String(item.role || 'user').toLowerCase();
          const role = (roleRaw === 'system' || roleRaw === 'user' || roleRaw === 'assistant') ? roleRaw : 'user';
          const content = _extractTextFromContent(item.content ?? item.prompt ?? item.text).trim();
          if (content) out.push({{ role, content }});
        }}
      }}
      return out;
    }}

    function _normalizeGenerateArgs(firstArg, legacyArgs, isQuiet) {{
      let opts = {{}};
      if (firstArg && typeof firstArg === 'object' && !Array.isArray(firstArg)) {{
        opts = Object.assign({{}}, firstArg);
      }} else if (Array.isArray(firstArg)) {{
        opts = {{ prompt: firstArg }};
      }} else if (typeof firstArg === 'string') {{
        if (isQuiet) {{
          opts = {{
            quietPrompt: firstArg,
            quietToLoud: legacyArgs[0],
            skipWIAN: legacyArgs[1],
            quietImage: legacyArgs[2],
            quietName: legacyArgs[3],
            responseLength: legacyArgs[4],
          }};
        }} else {{
          opts = {{
            prompt: firstArg,
            api: legacyArgs[0],
            instructOverride: legacyArgs[1],
            quietToLoud: legacyArgs[2],
            systemPrompt: legacyArgs[3],
            responseLength: legacyArgs[4],
          }};
        }}
      }}

      let messages = [];
      if (Array.isArray(opts.messages) && opts.messages.length) {{
        messages = opts.messages
          .map(m => m && typeof m === 'object' ? ({{ role: String(m.role || 'user'), content: _extractTextFromContent(m.content).trim() }}) : null)
          .filter(m => m && m.content);
      }} else if (Array.isArray(opts.ordered_prompts) && opts.ordered_prompts.length) {{
        messages = _expandOrderedPrompts(opts.ordered_prompts, opts.user_input, opts.max_chat_history);
      }} else if (Array.isArray(opts.prompt) && opts.prompt.length) {{
        messages = opts.prompt
          .map(m => typeof m === 'string'
            ? ({{ role: 'user', content: m.trim() }})
            : (m && typeof m === 'object' ? ({{ role: String(m.role || 'user'), content: _extractTextFromContent(m.content).trim() }}) : null))
          .filter(m => m && m.content);
      }}

      if (Array.isArray(opts.injects) && opts.injects.length) {{
        for (const inj of opts.injects) {{
          const content = _extractTextFromContent(inj?.content).trim();
          if (!content) continue;
          const role = ['system', 'user', 'assistant'].includes(String(inj?.role || '').toLowerCase())
            ? String(inj.role).toLowerCase()
            : 'system';
          messages.push({{ role, content }});
        }}
      }}

      const textPrompt = isQuiet
        ? String(opts.quietPrompt ?? opts.quiet_prompt ?? opts.prompt ?? opts.user_input ?? '').trim()
        : (typeof opts.prompt === 'string' ? opts.prompt.trim() : String(opts.user_input ?? '').trim());
      if (textPrompt && (!messages.length || messages[messages.length - 1].content !== textPrompt)) {{
        messages.push({{ role: 'user', content: textPrompt }});
      }}

      const sysPrompt = String(opts.systemPrompt ?? opts.system_prompt ?? '').trim();
      if (sysPrompt && (!messages.length || messages[0].role !== 'system' || messages[0].content !== sysPrompt)) {{
        messages.unshift({{ role: 'system', content: sysPrompt }});
      }}

      const maxTokensRaw = opts.maxTokens ?? opts.max_tokens ?? opts.responseLength ?? opts.response_length ?? opts.overrides?.max_tokens;
      const maxTokens = (maxTokensRaw !== undefined && maxTokensRaw !== null && Number.isFinite(Number(maxTokensRaw)) && Number(maxTokensRaw) > 0)
        ? Math.floor(Number(maxTokensRaw))
        : undefined;
      const tempRaw = opts.temperature ?? opts.overrides?.temperature;
      const temperature = (tempRaw !== undefined && tempRaw !== null && Number.isFinite(Number(tempRaw)))
        ? Number(tempRaw)
        : undefined;
      const topPRaw = opts.topP ?? opts.top_p ?? opts.overrides?.top_p;
      const topP = (topPRaw !== undefined && topPRaw !== null && Number.isFinite(Number(topPRaw)))
        ? Number(topPRaw)
        : undefined;
      const prefill = String(opts.prefill ?? '').trim() || undefined;
      const jsonSchema = opts.jsonSchema || opts.json_schema || undefined;
      const responseFormat = opts.responseFormat || opts.response_format || undefined;
      const includeHistory = Boolean(isQuiet || opts.includeHistory || opts.include_history);

      return {{
        messages,
        prompt: messages.length ? undefined : textPrompt,
        systemPrompt: sysPrompt || undefined,
        prefill,
        temperature,
        maxTokens,
        topP,
        jsonSchema,
        responseFormat,
        characterId: INITIAL.characterId || '',
        includeHistory,
        stripThinking: opts.stripThinking !== false && opts.removeReasoning !== false,
      }};
    }}

    function _callHostLocalLlm(payload) {{
      return new Promise((resolve, reject) => {{
        const requestId = 'raw_' + Date.now() + '_' + Math.random().toString(16).slice(2, 8);
        const timer = setTimeout(() => {{
          _pendingHostLlmReqs.delete(requestId);
          reject(new Error('本机订阅主连接响应超时（120秒）'));
        }}, 120000);
        _pendingHostLlmReqs.set(requestId, {{ resolve, reject, timer }});
        notifyParent('llm_generate_raw', {{
          requestId,
          messages: payload.messages,
          temperature: payload.temperature,
          maxTokens: payload.maxTokens,
          prefill: payload.prefill,
          stripThinking: payload.stripThinking !== false,
        }});
      }});
    }}

    async function runTavernGenerateRaw(firstArg, ...legacyArgs) {{
      const payload = _normalizeGenerateArgs(firstArg, legacyArgs, false);
      if ((!payload.messages || !payload.messages.length) && !payload.prompt) {{
        throw new Error('generateRaw 缺少有效的提示词内容');
      }}
      if (_hostLocalLlm.active) {{
        const hostMsgs = [...(payload.messages || [])];
        if (payload.jsonSchema && typeof payload.jsonSchema === 'object') {{
          try {{
            hostMsgs.unshift({{
              role: 'system',
              content: '请严格只输出符合以下 JSON Schema 的合法 JSON：\\n' + JSON.stringify(payload.jsonSchema).slice(0, 8000),
            }});
          }} catch (_) {{}}
        }}
        if (payload.prefill) {{
          hostMsgs.push({{ role: 'assistant', content: payload.prefill }});
        }}
        const hostRes = await _callHostLocalLlm(Object.assign({{}}, payload, {{ messages: hostMsgs }}));
        if (hostRes && !hostRes.fallbackToServer) {{
          return String(hostRes.content ?? '');
        }}
      }}
      const resp = await _origFetch('./generate-raw?stoken=' + encodeURIComponent(STOKEN), {{
        method: 'POST',
        headers: {{ 'Content-Type': 'application/json', 'X-Plugin-Sandbox-Token': STOKEN }},
        body: JSON.stringify(payload),
      }});
      const data = await resp.json().catch(() => ({{}}));
      if (!resp.ok) {{
        const errMsg = String(data?.detail || data?.error?.message || ('酒馆主连接请求失败 (HTTP ' + resp.status + ')'));
        throw new Error(errMsg);
      }}
      return String(data?.content ?? '');
    }}

    async function runTavernGenerateQuietPrompt(firstArg, ...legacyArgs) {{
      const payload = _normalizeGenerateArgs(firstArg, legacyArgs, true);
      if ((!payload.messages || !payload.messages.length) && !payload.prompt) {{
        throw new Error('generateQuietPrompt 缺少有效的提示词内容');
      }}
      if (_hostLocalLlm.active) {{
        const histMsgs = liveChatList.slice(-18)
          .map(m => ({{ role: m.is_system ? 'system' : (m.is_user ? 'user' : 'assistant'), content: String(m?.mes || '').trim() }}))
          .filter(m => m.content && m.content !== '（已中断生成）');
        const sysHead = (payload.messages || []).filter(m => m.role === 'system');
        const nonSys = (payload.messages || []).filter(m => m.role !== 'system');
        const merged = [...sysHead, ...histMsgs, ...nonSys];
        const hostRes = await _callHostLocalLlm(Object.assign({{}}, payload, {{ messages: merged }}));
        if (hostRes && !hostRes.fallbackToServer) {{
          return String(hostRes.content ?? '');
        }}
      }}
      const resp = await _origFetch('./generate-raw?stoken=' + encodeURIComponent(STOKEN), {{
        method: 'POST',
        headers: {{ 'Content-Type': 'application/json', 'X-Plugin-Sandbox-Token': STOKEN }},
        body: JSON.stringify(payload),
      }});
      const data = await resp.json().catch(() => ({{}}));
      if (!resp.ok) {{
        const errMsg = String(data?.detail || data?.error?.message || ('酒馆静默生成请求失败 (HTTP ' + resp.status + ')'));
        throw new Error(errMsg);
      }}
      return String(data?.content ?? '');
    }}

    async function runTavernHelperGenerate(cfg = {{}}) {{
      const opts = (cfg && typeof cfg === 'object') ? Object.assign({{}}, cfg) : {{ user_input: String(cfg || '') }};
      return await runTavernGenerateQuietPrompt(opts);
    }}

    const ConnectionManagerRequestService = {{
      isRequestProfileAvailable: () => Boolean(_hostLocalLlm.active || INITIAL.mainConnectionReady),
      sendRequest: async (profileId, prompt, maxTokens = 2048, custom = {{}}, overridePayload = {{}}) => {{
        const content = await runTavernGenerateRaw({{
          prompt,
          maxTokens: maxTokens || overridePayload?.max_tokens || 2048,
          temperature: overridePayload?.temperature,
          topP: overridePayload?.top_p,
          systemPrompt: custom?.systemPrompt || custom?.system_prompt,
          jsonSchema: overridePayload?.json_schema || custom?.jsonSchema,
          responseFormat: overridePayload?.response_format,
        }});
        return {{ content, reasoning: '' }};
      }},
    }};

    const stContext = {{
      eventSource,
      event_types,
      extensionSettings: extension_settings,
      saveSettingsDebounced,
      saveMetadata,
      saveMetadataDebounced,
      updateChatMetadata: (patch) => {{
        if (patch && typeof patch === 'object') Object.assign(chatMetadataObj, patch);
        saveMetadataDebounced();
      }},
      saveChat: saveMetadata,
      saveChatDebounced: saveMetadataDebounced,
      saveChatConditional: saveMetadata,
      reloadCurrentChat: async () => await window.MoyuPluginBridge.refreshContext(),
      generateRaw: runTavernGenerateRaw,
      generateQuietPrompt: runTavernGenerateQuietPrompt,
      ConnectionManagerRequestService,
      oai_settings,
      chat: liveChatList,
      characters: liveCharacters,
      characterId: liveCharacters.length ? 0 : undefined,
      name1: INITIAL.userName || '旅人',
      name2: INITIAL.characterName || '',
      chatId: INITIAL.characterId || '',
      chatMetadata: chatMetadataObj,
      mainApi: 'openai',
      onlineStatus: (_hostLocalLlm.active || INITIAL.mainConnectionReady) ? 'online' : 'offline',
      getPresetManager: () => presetManagerShim,
      getCurrentChatId: () => INITIAL.characterId || '',
      getRequestHeaders: () => ({{ 'Content-Type': 'application/json', 'X-Plugin-Sandbox-Token': STOKEN }}),
      substituteParams: (str) => {{
        const chatArr = stContext.chat || [];
        const lastMsg = chatArr.length ? String(chatArr[chatArr.length - 1]?.mes || '') : '';
        const lastUser = [...chatArr].reverse().find(m => m?.is_user)?.mes || '';
        const lastChar = [...chatArr].reverse().find(m => !m?.is_user)?.mes || '';
        let out = String(str || '')
          .replace(/\\{{\\{{user\\}}\\}}/gi, stContext.name1)
          .replace(/\\{{\\{{char\\}}\\}}/gi, stContext.name2)
          .replace(/\\{{\\{{model\\}}\\}}/gi, oai_settings.openai_model || '')
          .replace(/\\{{\\{{lastMessageId\\}}\\}}/gi, String(Math.max(0, chatArr.length - 1)))
          .replace(/\\{{\\{{lastMessage\\}}\\}}/gi, lastMsg)
          .replace(/\\{{\\{{lastUserMessage\\}}\\}}/gi, String(lastUser))
          .replace(/\\{{\\{{lastCharMessage\\}}\\}}/gi, String(lastChar));
        out = out.replace(/\\{{\\{{getvar::([^}}]+)\\}}\\}}/gi, (_, k) => String(localVariables[String(k).trim()] ?? ''));
        out = out.replace(/\\{{\\{{setvar::([^:}}]+)::([^}}]*)\\}}\\}}/gi, (_, k, v) => {{
          localVariables[String(k).trim()] = v;
          scheduleVarPersist();
          return '';
        }});
        for (const [mk, mv] of Object.entries(registeredMacros || {{}})) {{
          if (mk) out = out.split('{{{{' + mk + '}}}}').join(String(mv ?? ''));
        }}
        return out;
      }},
      setExtensionPrompt: (key, value, position = 0, depth = 1, scan = false, role = 0) => {{
        extension_prompts[key] = {{ value, position, depth, scan, role }};
        syncPromptsToHooks();
      }},
      registerMacro: (key, valOrFn) => {{
        const resolved = typeof valOrFn === 'function' ? String(valOrFn() ?? '') : String(valOrFn ?? '');
        registeredMacros[key] = resolved;
        persistState({{ hooks: {{ macros: registeredMacros }}, mergeHooks: true }}).catch(() => {{}});
      }},
      registerSlashCommand: (name, cb, aliases, help) => {{
        const clean = '/' + String(name || '').replace(/^\\/+/, '');
        if (!registeredCommands.some(c => c.name === clean)) {{
          registeredCommands.push({{ name: clean, description: String(help || '扩展指令'), template: clean }});
          persistState({{ hooks: {{ slashCommands: registeredCommands }}, mergeHooks: true }}).catch(() => {{}});
        }}
      }},
      hideChatMessageRange: async (start, end, unhide = false) => {{
        if (!INITIAL.characterId) return false;
        const chatArr = stContext.chat || [];
        const total = chatArr.length;
        if (!total) return false;
        let a = Number.isFinite(Number(start)) ? Math.floor(Number(start)) : 0;
        let b = Number.isFinite(Number(end)) ? Math.floor(Number(end)) : a;
        if (a < 0) a = Math.max(0, total + a);
        if (b < 0) b = Math.max(0, total + b);
        const lo = Math.max(0, Math.min(a, b));
        const hi = Math.min(total - 1, Math.max(a, b));
        const hideFlag = !Boolean(unhide);
        const targetIds = [];
        for (let i = lo; i <= hi; i++) {{
          if (chatArr[i]) {{
            chatArr[i].is_hidden = hideFlag;
            chatArr[i].is_system = hideFlag;
            if (chatArr[i].id) targetIds.push(String(chatArr[i].id));
          }}
        }}
        const resp = await fetch('./chat/hide-range?stoken=' + encodeURIComponent(STOKEN), {{
          method: 'POST',
          headers: {{ 'Content-Type': 'application/json', 'X-Plugin-Sandbox-Token': STOKEN }},
          body: JSON.stringify({{ characterId: INITIAL.characterId, start: lo, end: hi, unhide: Boolean(unhide), messageIds: targetIds.length ? targetIds : undefined }}),
        }});
        if (resp.ok) {{
          notifyParent('chat_mutated', {{ hiddenRange: [lo, hi], unhide: Boolean(unhide) }});
          eventSource.emit(event_types.CHAT_CHANGED, INITIAL.characterId);
        }}
        return resp.ok;
      }},
      executeSlashCommandsWithOptions: async (cmd) => {{
        const rawCmd = String(cmd || '').trim();
        const hideMatch = rawCmd.match(/^\\/(hide|unhide)(?:\\s+(-?\\d+)(?:\\s*-\\s*(-?\\d+))?)?/i);
        if (hideMatch) {{
          const isUnhide = hideMatch[1].toLowerCase() === 'unhide';
          const total = (stContext.chat || []).length;
          const a = hideMatch[2] !== undefined ? parseInt(hideMatch[2], 10) : 0;
          const b = hideMatch[3] !== undefined ? parseInt(hideMatch[3], 10) : (hideMatch[2] !== undefined ? a : Math.max(0, total - 1));
          await stContext.hideChatMessageRange(a, b, isUnhide);
          return {{ pipe: '' }};
        }}
        notifyParent('slash_command', {{ command: rawCmd }});
        return {{ pipe: '' }};
      }},
      renderExtensionTemplateAsync: async (extPath, tplName) => {{
        const cleanName = String(tplName || '').endsWith('.html') ? tplName : (tplName + '.html');
        const url = './scripts/extensions/third-party/' + encodeURIComponent(PLUGIN_SLUG) + '/' + cleanName;
        const r = await fetch(url);
        return r.ok ? await r.text() : '';
      }},
      callGenericPopup: async (content, type) => {{
        return new Promise((resolve) => {{
          const wrap = document.createElement('div');
          wrap.className = 'moyu-popup-backdrop';
          const box = document.createElement('div');
          box.className = 'moyu-popup-box';
          if (typeof content === 'string') box.innerHTML = content;
          else if (content instanceof HTMLElement) box.appendChild(content);
          const btnBar = document.createElement('div');
          btnBar.style.cssText = 'display:flex;justify-content:flex-end;gap:8px;margin-top:14px;';
          const cancelBtn = document.createElement('button');
          cancelBtn.textContent = '关闭';
          cancelBtn.style.cssText = 'padding:6px 12px;border-radius:8px;border:1px solid rgba(255,255,255,0.2);background:transparent;color:inherit;cursor:pointer;';
          cancelBtn.onclick = () => {{ wrap.remove(); resolve(0); }};
          const okBtn = document.createElement('button');
          okBtn.textContent = '确定';
          okBtn.style.cssText = 'padding:6px 14px;border-radius:8px;border:none;background:#fb7299;color:#fff;cursor:pointer;';
          okBtn.onclick = () => {{ wrap.remove(); resolve(1); }};
          btnBar.appendChild(cancelBtn);
          btnBar.appendChild(okBtn);
          box.appendChild(btnBar);
          wrap.appendChild(box);
          document.body.appendChild(wrap);
        }});
      }},
    }};

    // 4. 酒馆助手 (TavernHelper / JS-Slash-Runner) 完整沙盒兼容桥（支持双马尾插件 / 泉此方 / Izumi / Aphrodite 等全生态脚本）
    //    构建隔离窗口代理 __MOYU_SAFE_WIN__：将 window.parent / current.parent / window.top / frameElement 安全锁死在沙盒 iframe 内，
    //    彻底阻止第三方脚本在同源网页版下通过 parent 链逃逸并把悬浮面板挂载到外层 Flutter 页面遮挡界面！
    const _MOYU_BOUND_WIN_FNS = new Set([
      'fetch', 'setTimeout', 'clearTimeout', 'setInterval', 'clearInterval',
      'requestAnimationFrame', 'cancelAnimationFrame', 'getComputedStyle', 'matchMedia',
      'addEventListener', 'removeEventListener', 'dispatchEvent', 'postMessage',
      'atob', 'btoa', 'scrollTo', 'scrollBy', 'scroll', 'alert', 'confirm', 'prompt',
      'open', 'close', 'focus', 'blur', 'queueMicrotask', 'structuredClone', 'getSelection',
    ]);
    let _moyuSafeWin = window;
    try {{
      _moyuSafeWin = new Proxy(window, {{
        get(target, prop) {{
          if (prop === 'parent' || prop === 'top' || prop === 'window' || prop === 'self' || prop === 'globalThis') {{
            return _moyuSafeWin;
          }}
          if (prop === 'frameElement') return null;
          const val = Reflect.get(target, prop);
          if (typeof val === 'function' && _MOYU_BOUND_WIN_FNS.has(String(prop))) {{
            return val.bind(target);
          }}
          return val;
        }},
        set(target, prop, value) {{
          return Reflect.set(target, prop, value);
        }},
        has(target, prop) {{
          return prop in target;
        }},
      }});
    }} catch (_) {{
      _moyuSafeWin = window;
    }}
    window.__MOYU_SAFE_WIN__ = _moyuSafeWin;
    window.__MOYU_HOST_WINDOW__ = _moyuSafeWin;
    const scriptId = INITIAL.scriptId || INITIAL.pluginId || PLUGIN_SLUG;
    const scriptName = INITIAL.pluginName || PLUGIN_SLUG;
    let scriptButtonsState = Array.isArray(INITIAL.scriptButtons) ? INITIAL.scriptButtons.map(b => ({{ name: String(b.name || ''), visible: b.visible !== false }})).filter(b => b.name) : [];
    const worldbookNames = Array.isArray(INITIAL.worldbookNames) ? [...INITIAL.worldbookNames] : [];
    const boundWorldbookNames = Array.isArray(INITIAL.boundWorldbookNames) ? [...INITIAL.boundWorldbookNames] : [];
    let liveRegexRules = [
      ...(Array.isArray(INITIAL.hooks?.regexRules) ? INITIAL.hooks.regexRules : []),
      ...(Array.isArray(activePresetInit?.extensions?.regex_scripts) ? activePresetInit.extensions.regex_scripts : []),
    ];

    function runTavernRegexes(text, placement = 2, opts = {{}}) {{
      let out = String(text ?? '');
      const depth = typeof opts?.depth === 'number' ? opts.depth : 0;
      const isEdit = Boolean(opts?.is_edit);
      const isPrompt = Boolean(opts?.is_prompt);
      const isMarkdown = Boolean(opts?.is_markdown);
      for (const rule of liveRegexRules) {{
        if (!rule || rule.disabled) continue;
        const places = Array.isArray(rule.placement) ? rule.placement.map(Number) : [2];
        if (placement !== null && placement !== undefined && !places.includes(Number(placement))) continue;
        if (isPrompt && rule.markdownOnly) continue;
        if (isMarkdown && rule.promptOnly) continue;
        if (isEdit && rule.runOnEdit === false) continue;
        if (typeof rule.minDepth === 'number' && depth < rule.minDepth) continue;
        if (typeof rule.maxDepth === 'number' && depth > rule.maxDepth) continue;
        let pat = String(rule.findRegex || '').trim();
        if (!pat) continue;
        let flags = 'g';
        if (pat.startsWith('/') && pat.lastIndexOf('/') > 0) {{
          const lastSlash = pat.lastIndexOf('/');
          flags = pat.slice(lastSlash + 1) || 'g';
          pat = pat.slice(1, lastSlash);
        }}
        if (Number(rule.substituteRegex || 0) > 0) pat = stContext.substituteParams(pat);
        try {{
          const rx = new RegExp(pat, flags);
          const rep = stContext.substituteParams(String(rule.replaceString ?? ''));
          out = out.replace(rx, (...args) => rep.replace(/\\{{\\{{match\\}}\\}}/gi, String(args[0] ?? '')));
        }} catch (_) {{}}
      }}
      return out;
    }}

    // 4.1 恢复与云端同步当前插件沙盒的 localStorage 配置（保障双马尾/泉此方等脚本设置跨刷新、跨端持久保留）
    const _lsPrefix = 'moyu_plg_ls_' + INITIAL.pluginId + '_';
    const _savedLs = (extension_settings && typeof extension_settings.__localStorage === 'object' && extension_settings.__localStorage) ? extension_settings.__localStorage : {{}};
    try {{
      Object.entries(_savedLs).forEach(([k, v]) => {{
        if (typeof k === 'string' && typeof v === 'string' && window.localStorage.getItem(k) === null) {{
          window.localStorage.setItem(k, v);
        }}
      }});
      const _origSetItem = Storage.prototype.setItem;
      const _origRemoveItem = Storage.prototype.removeItem;
      let _lsSyncTimer = null;
      const _scheduleLsSync = (key, val) => {{
        if (!key || key.startsWith(_lsPrefix)) return;
        if (!extension_settings.__localStorage || typeof extension_settings.__localStorage !== 'object') {{
          extension_settings.__localStorage = {{}};
        }}
        const prevVal = Object.prototype.hasOwnProperty.call(extension_settings.__localStorage, key)
          ? extension_settings.__localStorage[key]
          : null;
        if (val === null) {{
          if (prevVal === null) return;
          delete extension_settings.__localStorage[key];
        }} else {{
          const sVal = String(val);
          if (sVal.length > 350000 || prevVal === sVal) return;
          extension_settings.__localStorage[key] = sVal;
        }}
        clearTimeout(_lsSyncTimer);
        clearTimeout(_deriveTimer);
        _lsSyncTimer = setTimeout(() => {{
          flushMergedSettingsAndDirectives('storage', '已持久化脚本本地设置');
        }}, 700);
      }};
      Storage.prototype.setItem = function(k, v) {{
        const keyStr = String(k);
        const valStr = String(v);
        let prev = null;
        try {{ prev = this.getItem(keyStr); }} catch (_) {{}}
        _origSetItem.call(this, keyStr, valStr);
        if (this === window.localStorage && prev !== valStr) _scheduleLsSync(keyStr, valStr);
      }};
      Storage.prototype.removeItem = function(k) {{
        _origRemoveItem.call(this, k);
        if (this === window.localStorage) _scheduleLsSync(String(k), null);
      }};
    }} catch (_) {{}}

    // 4.1.5 插件第二 LLM 接口默认预填与自动续签（将酒馆已有模型连接直接填好，点「获取模型/测试连接」开箱即通）
    const _llmDefaultMeta = (INITIAL.sandboxLlmDefault && typeof INITIAL.sandboxLlmDefault === 'object') ? INITIAL.sandboxLlmDefault : {{}};
    const _sandboxLlmBaseUrl = window.location.origin + String(_llmDefaultMeta.baseUrlPath || ('/api/plugins/sandbox/' + INITIAL.pluginId + '/llm/v1'));
    const _sandboxLlmApiKey = 'sk-moyu-sandbox-' + STOKEN;
    const _sandboxLlmModel = String(_llmDefaultMeta.model || INITIAL.activeModel || 'moyu-main').trim();
    const _MOYU_SANDBOX_LLM = {{
      ready: Boolean(_llmDefaultMeta.ready || INITIAL.mainConnectionReady),
      baseUrl: _sandboxLlmBaseUrl,
      apiKey: _sandboxLlmApiKey,
      model: _sandboxLlmModel,
      temperature: 1,
      stream: false,
      models: Array.isArray(_llmDefaultMeta.models) ? _llmDefaultMeta.models : [],
    }};
    window.__MOYU_SANDBOX_LLM__ = _MOYU_SANDBOX_LLM;
    window.__MOYU_HOST_LOCAL_LLM_STATE__ = _hostLocalLlm;

    function _isPlaceholderOrMoyuBaseUrl(rawUrl) {{
      const u = String(rawUrl || '').trim().toLowerCase();
      if (!u) return true;
      if (u.includes('/api/plugins/sandbox/') && u.includes('/llm')) return true;
      if (u === 'http://127.0.0.1:11434/v1' || u === 'http://localhost:11434/v1' || u === 'https://api.openai.com/v1') return true;
      return false;
    }}

    function _ensureAphroditeAndStoredSecondLlm(force = false) {{
      try {{
        const key = 'acu-role-monitor-llm';
        let cur = null;
        try {{
          const raw = window.localStorage.getItem(key);
          if (raw) cur = JSON.parse(raw);
        }} catch (_) {{ cur = null; }}
        const curBase = cur && typeof cur === 'object' ? String(cur.baseUrl || '').trim() : '';
        if (force || !cur || typeof cur !== 'object' || _isPlaceholderOrMoyuBaseUrl(curBase)) {{
          const availIds = (_MOYU_SANDBOX_LLM.models || []).map((m) => String(m.id || '')).filter(Boolean);
          const curModel = cur && typeof cur === 'object' ? String(cur.model || '').trim() : '';
          const nextModel = (curModel && (!availIds.length || availIds.includes(curModel))) ? curModel : _sandboxLlmModel;
          const nextCfg = {{
            baseUrl: _sandboxLlmBaseUrl,
            apiKey: _sandboxLlmApiKey,
            model: nextModel,
            temperature: (cur && typeof cur.temperature === 'number' && !Number.isNaN(cur.temperature)) ? cur.temperature : 1,
            stream: Boolean(cur && cur.stream),
          }};
          window.localStorage.setItem(key, JSON.stringify(nextCfg));
        }}
      }} catch (_) {{}}
    }}
    _ensureAphroditeAndStoredSecondLlm(false);

    function _setDomInputValue(el, val) {{
      if (!el || el.disabled || el.readOnly) return;
      try {{
        const proto = el.tagName === 'TEXTAREA' ? window.HTMLTextAreaElement.prototype : window.HTMLInputElement.prototype;
        const desc = Object.getOwnPropertyDescriptor(proto, 'value');
        if (desc && typeof desc.set === 'function') desc.set.call(el, val);
        else el.value = val;
        el.dispatchEvent(new Event('input', {{ bubbles: true }}));
        el.dispatchEvent(new Event('change', {{ bubbles: true }}));
      }} catch (_) {{}}
    }}

    let _lastAutofillDomAt = 0;
    function _bindUserEditGuard(el) {{
      if (!el || el.dataset.moyuEditGuard === '1') return;
      el.dataset.moyuEditGuard = '1';
      el.addEventListener('input', (ev) => {{
        if (ev && ev.isTrusted) el.dataset.moyuUserEdited = '1';
      }});
    }}

    function _autofillSecondLlmDomInputs(forceRun = false) {{
      try {{
        const now = Date.now();
        if (!forceRun && now - _lastAutofillDomAt < 300) return;
        _lastAutofillDomAt = now;
        const inputs = Array.from(document.querySelectorAll('input:not([type="checkbox"]):not([type="radio"]):not([type="hidden"]):not([type="file"]):not([type="range"]):not([type="number"]):not([type="color"])'));
        if (!inputs.length) return;
        const urlRe = /(11434|\\/v1|api\\s*地址|接口地址|base\\s*url|endpoint|openai|proxy|反代|地址\\s*[（(])/i;
        const keyRe = /(sk-|api\\s*key|密钥|key\\s*[（(]|令牌|token)/i;
        const modelRe = /(获取模型|model|模型名|模型\\s*id|选择模型|输入模型)/i;
        const getHint = (el) => {{
          const lbl = el.id ? (document.querySelector('label[for="' + el.id.replace(/"/g, '') + '"]')?.textContent || '') : '';
          const prevTxt = el.previousElementSibling ? (el.previousElementSibling.textContent || '') : '';
          const parentLbl = el.closest('label') ? (el.closest('label').textContent || '') : '';
          return [el.placeholder || '', el.name || '', el.id || '', el.getAttribute('aria-label') || '', lbl, prevTxt, parentLbl].join(' ').slice(0, 180);
        }};
        for (const urlInp of inputs) {{
          if (!forceRun && (urlInp.dataset.moyuLlmAutofilled === '1' || urlInp.dataset.moyuUserEdited === '1')) continue;
          const hint = getHint(urlInp);
          if (!urlRe.test(hint)) continue;
          const scope = urlInp.closest('form, section, .crm-modal, .crm-panel, .inline-drawer-content, [class*="modal"], [class*="panel"], [class*="card"], [class*="setting"]') || document.body;
          const scopeInputs = Array.from(scope.querySelectorAll('input:not([type="checkbox"]):not([type="radio"]):not([type="hidden"]):not([type="file"]):not([type="range"]):not([type="number"]):not([type="color"])'));
          const keyInp = scopeInputs.find((i) => i !== urlInp && (i.type === 'password' || keyRe.test(getHint(i))));
          const modelInp = scopeInputs.find((i) => i !== urlInp && i !== keyInp && modelRe.test(getHint(i)));
          if (!keyInp && !modelInp) continue;
          const curUrl = String(urlInp.value || '').trim();
          if (forceRun || _isPlaceholderOrMoyuBaseUrl(curUrl)) {{
            _bindUserEditGuard(urlInp);
            urlInp.dataset.moyuLlmAutofilled = '1';
            _setDomInputValue(urlInp, _sandboxLlmBaseUrl);
            if (keyInp && (forceRun || keyInp.dataset.moyuUserEdited !== '1')) {{
              const curK = String(keyInp.value || '').trim();
              if (forceRun || !curK || curK.startsWith('sk-moyu-sandbox-')) {{
                _bindUserEditGuard(keyInp);
                keyInp.dataset.moyuLlmAutofilled = '1';
                _setDomInputValue(keyInp, _sandboxLlmApiKey);
              }}
            }}
            if (modelInp && (forceRun || modelInp.dataset.moyuUserEdited !== '1')) {{
              const curM = String(modelInp.value || '').trim();
              if (forceRun || !curM) {{
                _bindUserEditGuard(modelInp);
                modelInp.dataset.moyuLlmAutofilled = '1';
                _setDomInputValue(modelInp, _sandboxLlmModel);
              }}
            }}
          }}
        }}
      }} catch (_) {{}}
    }}

    window.MoyuSandboxLlm = {{
      getConfig: () => Object.assign({{}}, _MOYU_SANDBOX_LLM),
      fillDefault: () => {{
        _ensureAphroditeAndStoredSecondLlm(true);
        _autofillSecondLlmDomInputs(true);
        return Object.assign({{}}, _MOYU_SANDBOX_LLM);
      }},
    }};

    // 4.2 同步扩展数据变量（兼容酒馆助手 getVariables / replaceVariables / insertOrAssignVariables）
    Object.assign(localVariables, extension_settings || {{}});
    let _varSyncTimer = null;
    function scheduleVarPersist() {{
      clearTimeout(_varSyncTimer);
      _varSyncTimer = setTimeout(() => {{
        const merged = Object.assign({{}}, extension_settings, localVariables);
        persistState({{ settings: merged, logStage: 'variables', logMessage: '已保存酒馆助手脚本变量配置' }}).catch(() => {{}});
      }}, 450);
    }}

    function getButtonEventName(btnName) {{
      return 'script_button_' + scriptId + '_' + String(btnName || '');
    }}

    function renderScriptButtonsBar() {{
      const bar = document.getElementById('moyu_script_buttons_bar');
      if (!bar) return;
      bar.innerHTML = '';
      const visibleBtns = scriptButtonsState.filter(b => b && b.name && b.visible !== false);
      if (!visibleBtns.length) return;
      const label = document.createElement('span');
      label.textContent = '脚本快捷按钮：';
      bar.appendChild(label);
      visibleBtns.forEach(b => {{
        const btn = document.createElement('button');
        btn.type = 'button';
        btn.textContent = b.name;
        btn.onclick = async () => {{
          await eventSource.emit(getButtonEventName(b.name));
          await eventSource.emit(b.name);
        }};
        bar.appendChild(btn);
      }});
    }}
    renderScriptButtonsBar();

    const tavern_events = Object.assign({{}}, event_types, {{
      IFRAME_READY: 'iframe_ready',
    }});
    const iframe_events = {{
      MESSAGE_IFRAME_RENDER_STARTED: 'message_iframe_render_started',
      MESSAGE_IFRAME_RENDER_ENDED: 'message_iframe_render_ended',
      GENERATION_STARTED: event_types.GENERATION_STARTED,
      GENERATION_ENDED: event_types.GENERATION_ENDED,
    }};

    window.TavernHelper = {{
      generateRaw: runTavernGenerateRaw,
      generate: runTavernHelperGenerate,
      generateQuietPrompt: runTavernGenerateQuietPrompt,
      saveMetadata,
      saveMetadataDebounced,
      getPresetNames: () => presetState.list.map(p => p.name),
      getLoadedPresetName: () => presetState.activeName,
      getPreset: (name = 'in_use') => {{
        const target = (!name || name === 'in_use')
          ? (presetState.list.find(p => p.id === presetState.activeId) || presetState.list[0])
          : presetState.list.find(p => p.name === name);
        if (!target) return null;
        return {{
          id: target.id,
          name: target.name,
          prompts: JSON.parse(JSON.stringify(target.prompts || [])),
          prompts_unused: [],
          prompt_order: JSON.parse(JSON.stringify(target.prompt_order || [])),
          settings: Object.assign({{}}, target.sampling || target.settings || {{}}),
          sampling: Object.assign({{}}, target.sampling || target.settings || {{}}),
          extensions: JSON.parse(JSON.stringify(target.extensions || {{ regex_scripts: [] }})),
        }};
      }},
      replacePreset: async (name, preset) => {{
        const target = (!name || name === 'in_use')
          ? (presetState.list.find(p => p.id === presetState.activeId) || presetState.list[0])
          : presetState.list.find(p => p.name === name);
        if (!target) {{
          const created = await createPresetOnServer(name === 'in_use' ? '插件预设' : name, preset);
          return Boolean(created);
        }}
        const saved = await savePresetToServer({{
          id: target.id,
          name: target.name,
          prompts: Array.isArray(preset?.prompts) ? preset.prompts : target.prompts,
          prompt_order: Array.isArray(preset?.prompt_order) ? preset.prompt_order : target.prompt_order,
          sampling: Object.assign({{}}, target.sampling || {{}}, preset?.settings || preset?.sampling || {{}}),
          extensions: preset?.extensions || target.extensions,
        }});
        return Boolean(saved);
      }},
      setPreset: async (name, preset) => await window.TavernHelper.replacePreset(name, preset),
      createPreset: async (name, preset) => {{
        const created = await createPresetOnServer(name, preset);
        return Boolean(created);
      }},
      deletePreset: async (name) => {{
        const target = presetState.list.find(p => p.name === name);
        return target ? await deletePresetOnServer(target.id) : false;
      }},
      loadPreset: async (name) => {{
        const target = presetState.list.find(p => p.name === name);
        return target ? await selectPresetOnServer(target) : false;
      }},
      selectPreset: async (name) => await window.TavernHelper.loadPreset(name),
      updatePresetWith: async (name, updater) => {{
        const target = (!name || name === 'in_use')
          ? (presetState.list.find(p => p.id === presetState.activeId) || presetState.list[0])
          : presetState.list.find(p => p.name === name);
        if (target) await ensurePresetLoaded(target);
        const cur = window.TavernHelper.getPreset(name);
        if (!cur || typeof updater !== 'function') return cur;
        const next = await updater(cur);
        if (next) await window.TavernHelper.replacePreset(name, next);
        return next || cur;
      }},
      injectPrompts: (prompts) => {{
        const arr = Array.isArray(prompts) ? prompts : (prompts && typeof prompts === 'object' ? [prompts] : []);
        let changed = false;
        for (const item of arr) {{
          if (!item || typeof item !== 'object') continue;
          const content = String(item.content ?? '').trim();
          if (!content) continue;
          const id = String(item.id || ('p_' + Math.random().toString(16).slice(2, 8))).slice(0, 40);
          const rawPos = String(item.position || 'in_chat').toLowerCase();
          const pos = (rawPos === 'before_prompt' || rawPos === 'system_prefix')
            ? 'system_prefix'
            : ((rawPos === 'after_prompt' || rawPos === 'system_suffix')
              ? 'system_suffix'
              : (rawPos === 'after_last_user' ? 'after_last_user' : 'depth'));
          const role = ['system', 'user', 'assistant'].includes(String(item.role || '').toLowerCase())
            ? String(item.role).toLowerCase()
            : 'system';
          thInjectedPrompts[id] = {{
            id,
            position: pos,
            role,
            depth: Number(item.depth ?? 0),
            content: content.slice(0, 8000),
            enabled: item.enabled !== false,
          }};
          changed = true;
        }}
        if (changed) syncPromptsToHooks();
      }},
      uninjectPrompts: (ids) => {{
        const arr = Array.isArray(ids) ? ids : (typeof ids === 'string' ? [ids] : []);
        let changed = false;
        for (const id of arr) {{
          const key = String(id || '');
          if (key && Object.prototype.hasOwnProperty.call(thInjectedPrompts, key)) {{
            delete thInjectedPrompts[key];
            changed = true;
          }}
        }}
        if (changed) syncPromptsToHooks();
      }},
      getWorldbookNames: () => [...worldbookNames],
      getCharWorldbookNames: () => ({{
        primary: boundWorldbookNames[0] || worldbookNames[0] || null,
        additional: boundWorldbookNames.length > 1 ? boundWorldbookNames.slice(1) : worldbookNames.slice(1),
      }}),
      getWorldbook: async (name) => {{
        const targetName = String(name || boundWorldbookNames[0] || worldbookNames[0] || '').trim();
        if (!targetName) return [];
        const charPart = INITIAL.characterId ? ('&characterId=' + encodeURIComponent(INITIAL.characterId)) : '';
        const resp = await fetch('./worldbooks/by-name?name=' + encodeURIComponent(targetName) + charPart + '&stoken=' + encodeURIComponent(STOKEN));
        if (!resp.ok) return [];
        const data = await resp.json().catch(() => ({{}}));
        return Array.isArray(data?.entries) ? data.entries : [];
      }},
      replaceWorldbook: async (name, entries) => {{
        const targetName = String(name || '').trim();
        if (!targetName || !Array.isArray(entries)) return false;
        const resp = await fetch('./worldbooks/by-name?stoken=' + encodeURIComponent(STOKEN), {{
          method: 'PUT',
          headers: {{ 'Content-Type': 'application/json', 'X-Plugin-Sandbox-Token': STOKEN }},
          body: JSON.stringify({{ name: targetName, entries }}),
        }});
        if (resp.ok && !worldbookNames.includes(targetName)) worldbookNames.push(targetName);
        if (resp.ok) notifyParent('state_synced', {{ ok: true }});
        return resp.ok;
      }},
      updateWorldbookWith: async (name, updater) => {{
        const cur = await window.TavernHelper.getWorldbook(name);
        if (typeof updater !== 'function') return cur;
        const next = await updater(cur);
        if (Array.isArray(next)) await window.TavernHelper.replaceWorldbook(name, next);
        return Array.isArray(next) ? next : cur;
      }},
      createWorldbook: async (name, entries = []) => {{
        const targetName = String(name || '').trim();
        if (!targetName) return false;
        const resp = await fetch('./worldbooks?stoken=' + encodeURIComponent(STOKEN), {{
          method: 'POST',
          headers: {{ 'Content-Type': 'application/json', 'X-Plugin-Sandbox-Token': STOKEN }},
          body: JSON.stringify({{ name: targetName, entries: Array.isArray(entries) ? entries : [] }}),
        }});
        if (resp.ok && !worldbookNames.includes(targetName)) worldbookNames.push(targetName);
        return resp.ok;
      }},
      createOrReplaceWorldbook: async (name, entries = []) => {{
        if (worldbookNames.includes(String(name || '').trim())) {{
          return await window.TavernHelper.replaceWorldbook(name, entries);
        }}
        return await window.TavernHelper.createWorldbook(name, entries);
      }},
      getChatMessages: (range = '0-{{{{lastMessageId}}}}', opts = {{}}) => {{
        const chatArr = stContext.chat || [];
        const total = chatArr.length;
        if (!total) return [];
        const resolvedRange = typeof range === 'string'
          ? stContext.substituteParams(range).trim()
          : range;
        let startIdx = 0;
        let endIdx = total - 1;
        if (typeof resolvedRange === 'number') {{
          const idx = resolvedRange < 0 ? total + resolvedRange : resolvedRange;
          startIdx = endIdx = Math.max(0, Math.min(total - 1, idx));
        }} else if (typeof resolvedRange === 'string' && resolvedRange) {{
          const m = resolvedRange.match(/^(-?\\d+)\\s*-\\s*(-?\\d+)$/);
          if (m) {{
            let a = parseInt(m[1], 10);
            let b = parseInt(m[2], 10);
            if (a < 0) a = total + a;
            if (b < 0) b = total + b;
            startIdx = Math.max(0, Math.min(a, b));
            endIdx = Math.min(total - 1, Math.max(a, b));
          }} else if (/^-?\\d+$/.test(resolvedRange)) {{
            let idx = parseInt(resolvedRange, 10);
            if (idx < 0) idx = total + idx;
            startIdx = endIdx = Math.max(0, Math.min(total - 1, idx));
          }}
        }}
        const roleFilter = String(opts?.role || 'all').toLowerCase();
        const hideState = String(opts?.hide_state || 'all').toLowerCase();
        const includeSwipes = Boolean(opts?.include_swipes);
        const out = [];
        for (let i = startIdx; i <= endIdx; i++) {{
          const m = chatArr[i];
          if (!m) continue;
          const isHidden = Boolean(m.is_hidden || m.is_system);
          if (hideState === 'hidden' && !isHidden) continue;
          if (hideState === 'unhidden' && isHidden) continue;
          const role = m.is_user ? 'user' : 'assistant';
          if (roleFilter !== 'all' && roleFilter !== role) continue;
          const rec = {{
            message_id: i,
            id: m.id || String(i),
            name: m.name || '',
            role,
            is_hidden: isHidden,
            message: m.mes || '',
          }};
          if (includeSwipes) {{
            rec.swipes = Array.isArray(m.swipes) && m.swipes.length ? [...m.swipes] : [m.mes || ''];
            rec.swipe_id = typeof m.swipe_id === 'number' ? m.swipe_id : 0;
          }}
          out.push(rec);
        }}
        return out;
      }},
      setChatMessages: async (updates) => {{
        if (!Array.isArray(updates) || !updates.length || !INITIAL.characterId) return false;
        const payloadUpdates = [];
        const chatArr = stContext.chat || [];
        for (const u of updates) {{
          if (!u || typeof u !== 'object') continue;
          const idx = Number(u.message_id);
          const target = Number.isInteger(idx) && chatArr[idx] ? chatArr[idx] : null;
          const msgId = u.id || target?.id || '';
          const nextText = typeof u.message === 'string' ? u.message : (typeof u.mes === 'string' ? u.mes : null);
          const hasHidden = typeof u.is_hidden === 'boolean' || typeof u.is_system === 'boolean';
          const nextHidden = typeof u.is_hidden === 'boolean' ? u.is_hidden : Boolean(u.is_system);
          if (msgId && (nextText !== null || hasHidden)) {{
            const patchObj = {{ id: msgId }};
            if (nextText !== null) patchObj.message = nextText;
            if (hasHidden) patchObj.is_hidden = nextHidden;
            payloadUpdates.push(patchObj);
            if (target) {{
              if (nextText !== null) {{
                target.mes = nextText;
                if (Array.isArray(target.swipes) && typeof target.swipe_id === 'number') {{
                  target.swipes[target.swipe_id] = nextText;
                }}
              }}
              if (hasHidden) {{
                target.is_hidden = nextHidden;
                target.is_system = nextHidden;
              }}
            }}
          }}
        }}
        if (!payloadUpdates.length) return false;
        const resp = await fetch('./chat/messages?stoken=' + encodeURIComponent(STOKEN), {{
          method: 'PATCH',
          headers: {{ 'Content-Type': 'application/json', 'X-Plugin-Sandbox-Token': STOKEN }},
          body: JSON.stringify({{ characterId: INITIAL.characterId, updates: payloadUpdates }}),
        }});
        if (resp.ok) {{
          notifyParent('chat_mutated', {{ count: payloadUpdates.length }});
          eventSource.emit(event_types.MESSAGE_EDITED, payloadUpdates[0].id);
        }}
        return resp.ok;
      }},
      createChatMessages: async (msgs) => {{
        if (Array.isArray(msgs) && msgs.length && msgs[0]?.message) {{
          notifyParent('slash_command', {{ command: '/send ' + String(msgs[0].message) }});
        }}
      }},
      deleteChatMessages: async () => {{}},
      getLastMessageId: () => Math.max(0, (stContext.chat || []).length - 1),
      getCurrentMessageId: () => Math.max(0, (stContext.chat || []).length - 1),
      getScriptId: () => scriptId,
      getScriptName: () => scriptName,
      getScriptButtons: () => scriptButtonsState.map(b => Object.assign({{}}, b)),
      replaceScriptButtons: (buttons) => {{
        if (Array.isArray(buttons)) {{
          scriptButtonsState = buttons
            .map(b => typeof b === 'string' ? ({{ name: b, visible: true }}) : ({{ name: String(b?.name || ''), visible: b?.visible !== false }}))
            .filter(b => b.name);
          renderScriptButtonsBar();
        }}
      }},
      appendInexistentScriptButtons: (buttons) => {{
        if (!Array.isArray(buttons)) return;
        const existing = new Set(scriptButtonsState.map(b => b.name));
        buttons.forEach(b => {{
          const name = typeof b === 'string' ? b : String(b?.name || '');
          if (name && !existing.has(name)) {{
            existing.add(name);
            scriptButtonsState.push({{ name, visible: b?.visible !== false }});
          }}
        }});
        renderScriptButtonsBar();
      }},
      getButtonEvent: (name) => getButtonEventName(name),
      triggerSlash: async (cmd) => {{
        notifyParent('slash_command', {{ command: String(cmd || '') }});
        return '';
      }},
      substitudeMacros: (s) => stContext.substituteParams(s),
      substituteMacros: (s) => stContext.substituteParams(s),
      formatAsTavernRegexedString: (s, placement = 2, opts = {{}}) => runTavernRegexes(s, placement, opts),
      getTavernRegexes: () => JSON.parse(JSON.stringify(liveRegexRules)),
      replaceTavernRegexes: async (rules) => {{
        if (Array.isArray(rules)) {{
          liveRegexRules = JSON.parse(JSON.stringify(rules));
          await persistState({{ hooks: {{ regexRules: rules }}, mergeHooks: true, logStage: 'regex', logMessage: '脚本已同步正则规则（' + rules.length + ' 条）' }});
        }}
      }},
      updateTavernRegexesWith: async (updater) => {{
        const cur = window.TavernHelper.getTavernRegexes();
        if (typeof updater !== 'function') return cur;
        const next = await updater(cur);
        if (Array.isArray(next)) await window.TavernHelper.replaceTavernRegexes(next);
        return Array.isArray(next) ? next : cur;
      }},
      eventOn: (ev, fn) => {{ eventSource.on(ev, fn); return {{ stop: () => eventSource.off(ev, fn) }}; }},
      eventOnce: (ev, fn) => {{ eventSource.once(ev, fn); return {{ stop: () => eventSource.off(ev, fn) }}; }},
      eventOff: (ev, fn) => eventSource.off(ev, fn),
      eventMakeLast: (ev, fn) => {{ eventSource.makeLast(ev, fn); return {{ stop: () => eventSource.off(ev, fn) }}; }},
      eventMakeFirst: (ev, fn) => {{ eventSource.makeFirst(ev, fn); return {{ stop: () => eventSource.off(ev, fn) }}; }},
      eventRemoveListener: (ev, fn) => eventSource.off(ev, fn),
      eventClearAll: () => listeners.clear(),
      eventEmit: (ev, ...args) => eventSource.emit(ev, ...args),
      getVariables: () => Object.assign({{}}, localVariables),
      getAllVariables: () => Object.assign({{}}, localVariables),
      replaceVariables: (v) => {{
        Object.keys(localVariables).forEach(k => {{ if (k !== '__localStorage') delete localVariables[k]; }});
        Object.assign(localVariables, v || {{}});
        scheduleVarPersist();
      }},
      insertOrAssignVariables: (v) => {{
        Object.assign(localVariables, v || {{}});
        scheduleVarPersist();
      }},
      insertVariables: (v) => {{
        Object.entries(v || {{}}).forEach(([k, val]) => {{ if (!(k in localVariables)) localVariables[k] = val; }});
        scheduleVarPersist();
      }},
      deleteVariable: (path) => {{
        if (typeof path === 'string') delete localVariables[path];
        scheduleVarPersist();
      }},
      errorCatched: (fn) => (...args) => {{
        try {{ return fn(...args); }} catch (err) {{ console.error('[TavernHelper]', err); }}
      }},
      tavern_events,
      iframe_events,
      toastr: window.toastr,
    }};

    // 4.3 将酒馆助手常用 API 全部挂载到全局 window（兼容直接调用 eventOn / tavern_events / getVariables / getScriptButtons 的脚本）
    Object.assign(window, {{
      tavern_events,
      iframe_events,
      eventOn: window.TavernHelper.eventOn,
      eventOnce: window.TavernHelper.eventOnce,
      eventOff: window.TavernHelper.eventOff,
      eventEmit: window.TavernHelper.eventEmit,
      eventMakeLast: window.TavernHelper.eventMakeLast,
      eventMakeFirst: window.TavernHelper.eventMakeFirst,
      eventRemoveListener: window.TavernHelper.eventRemoveListener,
      eventClearAll: window.TavernHelper.eventClearAll,
      getVariables: window.TavernHelper.getVariables,
      getAllVariables: window.TavernHelper.getAllVariables,
      replaceVariables: window.TavernHelper.replaceVariables,
      insertOrAssignVariables: window.TavernHelper.insertOrAssignVariables,
      insertVariables: window.TavernHelper.insertVariables,
      deleteVariable: window.TavernHelper.deleteVariable,
      getChatMessages: window.TavernHelper.getChatMessages,
      setChatMessages: window.TavernHelper.setChatMessages,
      getLastMessageId: window.TavernHelper.getLastMessageId,
      getCurrentMessageId: window.TavernHelper.getCurrentMessageId,
      getScriptId: window.TavernHelper.getScriptId,
      getScriptName: window.TavernHelper.getScriptName,
      getScriptButtons: window.TavernHelper.getScriptButtons,
      replaceScriptButtons: window.TavernHelper.replaceScriptButtons,
      appendInexistentScriptButtons: window.TavernHelper.appendInexistentScriptButtons,
      getButtonEvent: window.TavernHelper.getButtonEvent,
      getPresetNames: window.TavernHelper.getPresetNames,
      getLoadedPresetName: window.TavernHelper.getLoadedPresetName,
      getPreset: window.TavernHelper.getPreset,
      setPreset: window.TavernHelper.setPreset,
      replacePreset: window.TavernHelper.replacePreset,
      createPreset: window.TavernHelper.createPreset,
      deletePreset: window.TavernHelper.deletePreset,
      loadPreset: window.TavernHelper.loadPreset,
      selectPreset: window.TavernHelper.selectPreset,
      updatePresetWith: window.TavernHelper.updatePresetWith,
      injectPrompts: window.TavernHelper.injectPrompts,
      uninjectPrompts: window.TavernHelper.uninjectPrompts,
      getWorldbookNames: window.TavernHelper.getWorldbookNames,
      getCharWorldbookNames: window.TavernHelper.getCharWorldbookNames,
      getWorldbook: window.TavernHelper.getWorldbook,
      replaceWorldbook: window.TavernHelper.replaceWorldbook,
      updateWorldbookWith: window.TavernHelper.updateWorldbookWith,
      createWorldbook: window.TavernHelper.createWorldbook,
      createOrReplaceWorldbook: window.TavernHelper.createOrReplaceWorldbook,
      triggerSlash: window.TavernHelper.triggerSlash,
      substitudeMacros: window.TavernHelper.substitudeMacros,
      substituteMacros: window.TavernHelper.substituteMacros,
      formatAsTavernRegexedString: window.TavernHelper.formatAsTavernRegexedString,
      getTavernRegexes: window.TavernHelper.getTavernRegexes,
      replaceTavernRegexes: window.TavernHelper.replaceTavernRegexes,
      updateTavernRegexesWith: window.TavernHelper.updateTavernRegexesWith,
      generateRaw: runTavernGenerateRaw,
      generateQuietPrompt: runTavernGenerateQuietPrompt,
      ConnectionManagerRequestService,
      saveMetadata,
      saveMetadataDebounced,
      errorCatched: window.TavernHelper.errorCatched,
    }});

    // 4.4 跨脚本共享全局对象原语（initializeGlobal / waitGlobalInitialized）与原生奶·数据库 AutoCardUpdaterAPI
    const _moyuGlobalRegistry = Object.create(null);
    const _moyuGlobalWaiters = Object.create(null);
    function initializeGlobal(name, value) {{
      const key = String(name || '').trim();
      if (!key) return value;
      _moyuGlobalRegistry[key] = value;
      try {{ window[key] = value; }} catch (_) {{}}
      const waiters = _moyuGlobalWaiters[key];
      if (Array.isArray(waiters) && waiters.length) {{
        delete _moyuGlobalWaiters[key];
        for (const resolveFn of waiters) {{
          try {{ resolveFn(value); }} catch (_) {{}}
        }}
      }}
      return value;
    }}
    function waitGlobalInitialized(name, timeoutMs = 15000) {{
      const key = String(name || '').trim();
      if (!key) return Promise.resolve(null);
      if (Object.prototype.hasOwnProperty.call(_moyuGlobalRegistry, key)) {{
        return Promise.resolve(_moyuGlobalRegistry[key]);
      }}
      if (window[key] !== undefined) {{
        return Promise.resolve(window[key]);
      }}
      return new Promise((resolve) => {{
        const timer = setTimeout(() => resolve(window[key] ?? _moyuGlobalRegistry[key] ?? null), Math.max(500, Number(timeoutMs) || 15000));
        const wrapped = (val) => {{
          clearTimeout(timer);
          resolve(val);
        }};
        if (!_moyuGlobalWaiters[key]) _moyuGlobalWaiters[key] = [];
        _moyuGlobalWaiters[key].push(wrapped);
      }});
    }}
    window.initializeGlobal = initializeGlobal;
    window.waitGlobalInitialized = waitGlobalInitialized;
    window.TavernHelper.initializeGlobal = initializeGlobal;
    window.TavernHelper.waitGlobalInitialized = waitGlobalInitialized;

    let _acuTablesCache = (INITIAL.acuTables && typeof INITIAL.acuTables === 'object')
      ? JSON.parse(JSON.stringify(INITIAL.acuTables))
      : {{ mate: {{ type: 'chatSheets', version: 2 }} }};
    const _acuUpdateCallbacks = new Set();
    const _acuFillStartCallbacks = new Set();

    function _cloneAcuTables() {{
      try {{
        return JSON.parse(JSON.stringify(_acuTablesCache || {{}}));
      }} catch (_) {{
        return {{ mate: {{ type: 'chatSheets', version: 2 }} }};
      }}
    }}

    function _emitAcuTableUpdated() {{
      const snap = _cloneAcuTables();
      for (const cb of Array.from(_acuUpdateCallbacks)) {{
        try {{
          Promise.resolve(cb(snap)).catch(() => {{}});
        }} catch (_) {{}}
      }}
    }}

    function _emitAcuFillStart() {{
      for (const cb of Array.from(_acuFillStartCallbacks)) {{
        try {{
          Promise.resolve(cb()).catch(() => {{}});
        }} catch (_) {{}}
      }}
    }}

    async function _acuMutateRow(op, payload) {{
      const opts = payload && typeof payload === 'object' ? payload : {{}};
      const tableName = String(opts.tableName || opts.sheetName || opts.table || '').trim();
      if (!tableName || !INITIAL.characterId) {{
        return op === 'insert' ? -1 : false;
      }}
      try {{
        const resp = await fetch('./acu/row?stoken=' + encodeURIComponent(STOKEN), {{
          method: 'POST',
          headers: {{ 'Content-Type': 'application/json', 'X-Plugin-Sandbox-Token': STOKEN }},
          body: JSON.stringify({{
            characterId: INITIAL.characterId,
            op,
            tableName,
            rowIndex: opts.rowIndex !== undefined && opts.rowIndex !== null ? Number(opts.rowIndex) : undefined,
            data: opts.data,
            skipNotify: Boolean(opts.skipNotify),
          }}),
        }});
        const json = await resp.json().catch(() => ({{}}));
        if (!resp.ok || !json.ok) {{
          return op === 'insert' ? -1 : false;
        }}
        if (json.tableData && typeof json.tableData === 'object') {{
          _acuTablesCache = json.tableData;
        }}
        if (!opts.skipNotify) {{
          _emitAcuTableUpdated();
        }}
        notifyParent('acu_table_mutated', {{ tableName, op, rowIndex: json.rowIndex }});
        return op === 'insert' ? Number(json.rowIndex || 1) : true;
      }} catch (_) {{
        return op === 'insert' ? -1 : false;
      }}
    }}

    async function _refreshAcuTablesFromServer(emitUpdate = true) {{
      if (!INITIAL.characterId) return _cloneAcuTables();
      try {{
        const resp = await fetch('./acu/tables?characterId=' + encodeURIComponent(INITIAL.characterId) + '&stoken=' + encodeURIComponent(STOKEN));
        if (resp.ok) {{
          const json = await resp.json().catch(() => ({{}}));
          if (json && json.tables && typeof json.tables === 'object') {{
            _acuTablesCache = json.tables;
            if (emitUpdate) _emitAcuTableUpdated();
          }}
        }}
      }} catch (_) {{}}
      return _cloneAcuTables();
    }}

    window.AutoCardUpdaterAPI = {{
      version: '2.2.1-moyu',
      exportTableAsJson: () => _cloneAcuTables(),
      getTableData: () => _cloneAcuTables(),
      refreshTables: () => _refreshAcuTablesFromServer(true),
      insertRow: async (arg1, arg2) => {{
        const opts = (typeof arg1 === 'string') ? {{ tableName: arg1, data: arg2 }} : (arg1 || {{}});
        return await _acuMutateRow('insert', opts);
      }},
      updateRow: async (arg1, arg2, arg3) => {{
        const opts = (typeof arg1 === 'string') ? {{ tableName: arg1, rowIndex: arg2, data: arg3 }} : (arg1 || {{}});
        return await _acuMutateRow('update', opts);
      }},
      deleteRow: async (arg1, arg2) => {{
        const opts = (typeof arg1 === 'string') ? {{ tableName: arg1, rowIndex: arg2 }} : (arg1 || {{}});
        return await _acuMutateRow('delete', opts);
      }},
      registerTableUpdateCallback: (cb) => {{
        if (typeof cb === 'function') _acuUpdateCallbacks.add(cb);
      }},
      unregisterTableUpdateCallback: (cb) => {{
        if (typeof cb === 'function') _acuUpdateCallbacks.delete(cb);
      }},
      registerTableFillStartCallback: (cb) => {{
        if (typeof cb === 'function') _acuFillStartCallbacks.add(cb);
      }},
      unregisterTableFillStartCallback: (cb) => {{
        if (typeof cb === 'function') _acuFillStartCallbacks.delete(cb);
      }},
    }};

    // 4.5 墨屿原生结构化记忆库直读 API（全量 80+ 条剧情纪要、作者写作约定、大总结与多维表按需实时拉取）
    let _memoryVaultCache = (INITIAL.memoryVault && typeof INITIAL.memoryVault === 'object') ? INITIAL.memoryVault : null;
    async function _fetchNativeMemoryVault(force = false) {{
      if (!force && _memoryVaultCache) return _memoryVaultCache;
      try {{
        const charPart = INITIAL.characterId ? ('characterId=' + encodeURIComponent(INITIAL.characterId) + '&') : '';
        const resp = await fetch('./memory-vault?' + charPart + 'stoken=' + encodeURIComponent(STOKEN));
        if (resp.ok) {{
          const data = await resp.json().catch(() => null);
          if (data && typeof data === 'object') {{
            _memoryVaultCache = data;
            return data;
          }}
        }}
      }} catch (_) {{}}
      return _memoryVaultCache || {{
        hasData: false,
        worldbookName: INITIAL.memoryVaultMeta?.virtualWorldbookName || '',
        storyEntries: [],
        writingDirectives: [],
        macroSummary: '',
        customTables: [],
        totalEntries: 0,
      }};
    }}
    window.MoyuMemoryVaultAPI = {{
      getMeta: () => Object.assign({{}}, INITIAL.memoryVaultMeta || {{}}),
      getWorldbookName: () => String(INITIAL.memoryVaultMeta?.virtualWorldbookName || ''),
      getAll: (force = false) => _fetchNativeMemoryVault(Boolean(force)),
      refresh: () => _fetchNativeMemoryVault(true),
      getEntries: async (force = false) => {{
        const d = await _fetchNativeMemoryVault(Boolean(force));
        return Array.isArray(d?.storyEntries) ? d.storyEntries : [];
      }},
      getDirectives: async (force = false) => {{
        const d = await _fetchNativeMemoryVault(Boolean(force));
        return Array.isArray(d?.writingDirectives) ? d.writingDirectives : [];
      }},
      getMacroSummary: async (force = false) => {{
        const d = await _fetchNativeMemoryVault(Boolean(force));
        return String(d?.macroSummary || '');
      }},
    }};

    window.SillyTavern = {{ getContext: () => stContext }};
    window.__MOYU_ST_RUNTIME__ = {{
      stContext,
      eventSource,
      event_types,
      extension_settings,
      oai_settings,
      extension_prompts,
      presetManagerShim,
      saveSettingsDebounced,
      INITIAL,
    }};
    function _syncServerStatsIntoSandbox(freshSettings) {{
      if (!freshSettings || typeof freshSettings !== 'object') return;
      let latestStats = null;
      for (const [k, val] of Object.entries(freshSettings)) {{
        if (k === '__localStorage' || !val || typeof val !== 'object' || !val.stats || typeof val.stats !== 'object') continue;
        if (!extension_settings[k] || typeof extension_settings[k] !== 'object') {{
          extension_settings[k] = val;
        }} else {{
          if (!extension_settings[k].stats || typeof extension_settings[k].stats !== 'object') {{
            extension_settings[k].stats = {{}};
          }}
          for (const sk of ['totalMessagesProcessed', 'totalHitsCleaned', 'syntaxHits', 'regexHits']) {{
            if (typeof val.stats[sk] === 'number') {{
              const cur = Number(extension_settings[k].stats[sk] || 0);
              extension_settings[k].stats[sk] = Math.max(cur, val.stats[sk]);
            }}
          }}
        }}
        latestStats = extension_settings[k].stats;
      }}
      if (latestStats) {{
        try {{ _lastSavedSettingsJson = JSON.stringify(extension_settings || {{}}); }} catch (_) {{}}
        // 同步刷新当前已渲染在 DOM 中的 Ny八股去除器统计卡片数值（零重载实时展示）
        const labelToVal = {{
          '已净化的回复': latestStats.totalMessagesProcessed,
          '累计干掉八股': latestStats.totalHitsCleaned,
          '改掉啰嗦句式': latestStats.syntaxHits,
          '替换老套词汇': latestStats.regexHits,
        }};
        try {{
          document.querySelectorAll('div, span, p, small').forEach((el) => {{
            const txt = (el.textContent || '').trim();
            if (!(txt in labelToVal)) return;
            const targetVal = labelToVal[txt];
            if (typeof targetVal !== 'number') return;
            const prev = el.previousElementSibling;
            if (prev && /^\\d+$/.test((prev.textContent || '').trim())) {{
              prev.textContent = String(targetVal);
            }}
          }});
        }} catch (_) {{}}
      }}
    }}

    let _lastLiteStatsSyncTs = 0;
    function refreshLiteServerStats() {{
      const now = Date.now();
      if (now - _lastLiteStatsSyncTs < 2200) return;
      _lastLiteStatsSyncTs = now;
      fetch('./state?lite=1&stoken=' + encodeURIComponent(STOKEN))
        .then(r => r.ok ? r.json() : null)
        .then(fresh => {{
          if (fresh && fresh.settings) _syncServerStatsIntoSandbox(fresh.settings);
        }})
        .catch(() => {{}});
    }}

    window.MoyuPluginBridge = {{
      async refreshContext() {{
        const q = INITIAL.characterId ? ('&characterId=' + encodeURIComponent(INITIAL.characterId)) : '';
        const resp = await fetch('./state?stoken=' + encodeURIComponent(STOKEN) + q);
        const fresh = await resp.json();
        syncModelDom(_hostLocalLlm.active && _hostLocalLlm.modelName ? _hostLocalLlm.modelName : fresh.activeModel);
        stContext.name1 = fresh.userName || stContext.name1;
        stContext.name2 = fresh.characterName || stContext.name2;
        stContext.onlineStatus = (_hostLocalLlm.active || fresh.mainConnectionReady) ? 'online' : 'offline';
        const nextChat = Array.isArray(fresh.chat) ? fresh.chat : [];
        // 就地更新数组，确保通过 ES Module `import {{ chat }} from 'script.js'` 持有的引用始终同步最新消息
        liveChatList.splice(0, liveChatList.length, ...nextChat);
        const nextCharEntry = _buildStCharacterEntry(fresh.characterCard, fresh.characterName);
        if (nextCharEntry) {{
          liveCharacters.splice(0, liveCharacters.length, nextCharEntry);
          stContext.characterId = 0;
        }}
        if (fresh.chatMetadata && typeof fresh.chatMetadata === 'object') {{
          Object.assign(chatMetadataObj, fresh.chatMetadata);
        }}
        if (fresh.settings) _syncServerStatsIntoSandbox(fresh.settings);
        if (Array.isArray(fresh.presets)) {{
          presetState.list = fresh.presets;
          presetState.activeId = fresh.activePresetId || presetState.activeId;
          presetState.activeName = fresh.activePresetName || presetState.activeName;
        }}
        if (fresh.acuTables && typeof fresh.acuTables === 'object') {{
          _acuTablesCache = fresh.acuTables;
          _emitAcuTableUpdated();
        }}
        if (fresh.memoryVault && typeof fresh.memoryVault === 'object') {{
          _memoryVaultCache = fresh.memoryVault;
        }}
        if (fresh.memoryVaultMeta && typeof fresh.memoryVaultMeta === 'object') {{
          INITIAL.memoryVaultMeta = fresh.memoryVaultMeta;
        }}
        if (Array.isArray(fresh.worldbookNames)) {{
          worldbookNames.splice(0, worldbookNames.length, ...fresh.worldbookNames);
        }}
        if (Array.isArray(fresh.boundWorldbookNames)) {{
          boundWorldbookNames.splice(0, boundWorldbookNames.length, ...fresh.boundWorldbookNames);
        }}
        await eventSource.emit(event_types.SETTINGS_UPDATED, fresh);
        return fresh;
      }},
      async syncRuntimeHooks(hooksPatch, merge = true) {{
        return await persistState({{
          hooks: hooksPatch,
          mergeHooks: merge,
          logMessage: '沙盒扩展已同步运行时规则至酒馆引擎',
          logStage: 'bridge',
        }});
      }},
      async saveSettings() {{
        return await persistState({{ settings: extension_settings }});
      }},
      async log(level, stage, message) {{
        return await persistState({{ logLevel: level, logStage: stage, logMessage: message }});
      }},
    }};

    // 5. 自动检测、提取并护航脚本自带的悬浮球与浮窗面板：
    //    - 提取脚本悬浮球真实图标（<img> / CSS background-image / <svg> / 表情标签），透传给外层聊天室悬浮球直接呈现；
    //    - 在聊天室浮窗模式（floating=1）下自动一键展开脚本面板并隐去沙盒内重复的悬浮球，消除「打开浮窗还得再点一次球」的割裂体验；
    //    - 对已扫描节点使用 WeakSet 缓存，杜绝每次 DOM 变动触发全页 getComputedStyle 重排卡顿。
    const IS_FLOATING_MODE = {is_floating_js};
    const IS_DOCKED_MODE = {is_docked_js};
    const _detectedFloats = new WeakSet();
    const _inspectedBodyNodes = new WeakSet();
    let _primaryFloatTrigger = null;
    let _primaryHiddenModal = null;
    let _lastBallMetaSig = '';
    let _autoOpenedFloatPanel = false;
    let _autoOpenAttempts = 0;
    let _autoOpenTimer = null;
    let _autoClickedScriptStatusBtn = false;
    let _everSawDockedMainPanel = false;
    let _delayedScriptBtnTimer = null;
    let _bootSplashHidden = false;
    let _primaryMenuTrigger = null;

    function _dismissBootSplash(hasVisibleUi = true) {{
      if (_bootSplashHidden) return;
      _bootSplashHidden = true;
      const sp = document.getElementById('moyu_boot_splash');
      if (sp) {{
        sp.classList.add('moyu-splash-hidden');
        setTimeout(() => {{ try {{ sp.style.display = 'none'; }} catch (_) {{}} }}, 260);
      }}
      notifyParent('sandbox_ui_ready', {{ hasVisibleUi: Boolean(hasVisibleUi), pluginId: INITIAL.pluginId }});
    }}

    const _reloadBtn = document.getElementById('moyu_docked_reload_btn');
    if (_reloadBtn) {{
      _reloadBtn.onclick = () => {{ window.location.reload(); }};
    }}

    function _isFullScreenOverlayModal(el, cs, r) {{
      try {{
        if (!el || el.nodeType !== 1) return false;
        if (el.dataset.moyuDockedPanel === '1') return false;
        const cls = String(el.className || '').toLowerCase();
        if (cls.includes('modal') || cls.includes('backdrop') || cls.includes('overlay') || cls.includes('dialog')) {{
          return true;
        }}
        if (el.querySelector && el.querySelector('.crm-mask, .modal-backdrop, [class*="backdrop"]')) {{
          return true;
        }}
        const vw = window.innerWidth || document.documentElement.clientWidth || 0;
        const vh = window.innerHeight || document.documentElement.clientHeight || 0;
        if (vw > 0 && vh > 0 && cs.left === '0px' && cs.top === '0px' && cs.right === '0px' && cs.bottom === '0px' && r.width >= vw - 4 && r.height >= vh - 4) {{
          // 本身已通过 inset: 0 铺满的顶层弹窗（如设置/商店/任务）不覆盖其内部定位
          return true;
        }}
      }} catch (_) {{}}
      return false;
    }}

    function _fitDockedPanelToViewport(el) {{
      if (!IS_DOCKED_MODE || !el || el.nodeType !== 1) return false;
      try {{
        const cs = getComputedStyle(el);
        if (cs.position !== 'fixed' || cs.display === 'none' || cs.visibility === 'hidden') return false;
        if (el.dataset.moyuLiftedBall === '1') return false;
        const r = el.getBoundingClientRect();
        // 仅对展开后的主体面板（非小悬浮球/小型提示条、非全屏子模态弹窗）进行停靠栏全屏贴合
        if (r.width <= 180 && r.height <= 120) return false;
        if (_isFullScreenOverlayModal(el, cs, r)) return false;
        el.dataset.moyuDockedPanel = '1';
        el.style.setProperty('left', '0', 'important');
        el.style.setProperty('top', '0', 'important');
        el.style.setProperty('right', '0', 'important');
        el.style.setProperty('bottom', '0', 'important');
        el.style.setProperty('width', '100%', 'important');
        el.style.setProperty('height', '100%', 'important');
        el.style.setProperty('max-width', '100%', 'important');
        el.style.setProperty('max-height', '100%', 'important');
        el.style.setProperty('transform', 'none', 'important');
        el.style.setProperty('margin', '0', 'important');
        el.style.setProperty('border-radius', '0', 'important');
        if (cs.overflowY === 'visible') {{
          el.style.setProperty('overflow-y', 'auto', 'important');
        }}
        // 停靠状态下隐藏浮窗右下角拖拽缩放手柄，视觉更贴合边栏
        if (el.querySelectorAll) {{
          el.querySelectorAll('.crm-resize').forEach((h) => {{
            h.style.display = 'none';
          }});
        }}
        return true;
      }} catch (_) {{
        return false;
      }}
    }}

    function _findPreferredScriptStatusButton() {{
      const btns = Array.from(document.querySelectorAll('#moyu_script_buttons_bar button'));
      if (!btns.length) return null;
      const keywords = ['状态栏', '状态', '面板', '主角', '监控', 'hud', 'status'];
      for (const kw of keywords) {{
        const hit = btns.find((b) => String(b.textContent || '').toLowerCase().includes(kw));
        if (hit) return hit;
      }}
      return btns[0];
    }}

    const _reopenBtn = document.getElementById('moyu_docked_reopen_btn');
    if (_reopenBtn) {{
      const _reopenBtnAction = () => {{
        const card = document.getElementById('moyu_docked_reopen_card');
        if (card) card.style.display = 'none';
        const statusBtn = _findPreferredScriptStatusButton();
        if (statusBtn && typeof statusBtn.click === 'function') {{
          statusBtn.click();
        }} else if (_primaryMenuTrigger) {{
          _fireFloatingTrigger(_primaryMenuTrigger);
        }} else {{
          toggleScriptFloatingPanel();
        }}
        setTimeout(inspectFloatingWidgets, 180);
        setTimeout(inspectFloatingWidgets, 560);
      }};
      _reopenBtn.onclick = _reopenBtnAction;
    }}

    function _extractFloatBallVisual(el) {{
      let iconUrl = '';
      let label = '';
      let bgColor = '';
      try {{
        const cs = getComputedStyle(el);
        if (cs.backgroundColor && cs.backgroundColor !== 'rgba(0, 0, 0, 0)' && cs.backgroundColor !== 'transparent') {{
          bgColor = cs.backgroundColor;
        }}
        const img = el.tagName === 'IMG' ? el : (el.querySelector ? el.querySelector('img') : null);
        if (img && img.getAttribute('src')) {{
          const rawSrc = String(img.getAttribute('src') || img.src || '').trim();
          if (rawSrc.startsWith('data:image/')) iconUrl = rawSrc;
          else if (rawSrc) {{
            try {{ iconUrl = new URL(rawSrc, window.location.href).href; }} catch (_) {{ iconUrl = rawSrc; }}
          }}
        }}
        if (!iconUrl && cs.backgroundImage && cs.backgroundImage !== 'none') {{
          const m = cs.backgroundImage.match(/url\\(["']?([^"')]+)["']?\\)/i);
          if (m && m[1]) {{
            const rawBg = m[1].trim();
            if (rawBg.startsWith('data:image/')) iconUrl = rawBg;
            else {{
              try {{ iconUrl = new URL(rawBg, window.location.href).href; }} catch (_) {{ iconUrl = rawBg; }}
            }}
          }}
        }}
        if (!iconUrl) {{
          const svg = el.tagName === 'SVG' ? el : (el.querySelector ? el.querySelector('svg') : null);
          if (svg) {{
            const xml = new XMLSerializer().serializeToString(svg);
            if (xml && xml.length <= 24000) {{
              iconUrl = 'data:image/svg+xml;charset=utf-8,' + encodeURIComponent(xml);
            }}
          }}
        }}
        label = String(
          el.getAttribute('title') ||
          el.getAttribute('aria-label') ||
          el.textContent ||
          ''
        ).replace(/\\s+/g, ' ').trim().slice(0, 18);
      }} catch (_) {{}}
      return {{ iconUrl: iconUrl.slice(0, 140000), label, bgColor }};
    }}

    function _fireFloatingTrigger(el) {{
      if (!el) return;
      try {{
        const r = el.getBoundingClientRect();
        const cx = r.left + (r.width || 24) / 2;
        const cy = r.top + (r.height || 24) / 2;
        const evOpts = {{ bubbles: true, cancelable: true, clientX: cx, clientY: cy, button: 0 }};
        try {{ el.dispatchEvent(new PointerEvent('pointerdown', evOpts)); }} catch (_) {{}}
        try {{ el.dispatchEvent(new MouseEvent('mousedown', evOpts)); }} catch (_) {{}}
        try {{ el.dispatchEvent(new PointerEvent('pointerup', evOpts)); }} catch (_) {{}}
        try {{ el.dispatchEvent(new MouseEvent('mouseup', evOpts)); }} catch (_) {{}}
        if (typeof el.click === 'function') el.click();
      }} catch (_) {{}}
    }}

    function toggleScriptFloatingPanel() {{
      if (_primaryFloatTrigger) {{
        _fireFloatingTrigger(_primaryFloatTrigger);
        return true;
      }}
      if (_primaryMenuTrigger) {{
        _fireFloatingTrigger(_primaryMenuTrigger);
        return true;
      }}
      if (_primaryHiddenModal) {{
        const isHidden = getComputedStyle(_primaryHiddenModal).display === 'none';
        _primaryHiddenModal.style.display = isHidden ? 'block' : 'none';
        return true;
      }}
      const firstScriptBtn = document.querySelector('#moyu_script_buttons_bar button');
      if (firstScriptBtn && typeof firstScriptBtn.click === 'function') {{
        firstScriptBtn.click();
        return true;
      }}
      return false;
    }}

    const _MOYU_RESERVED_IDS = new Set([
      'moyu_boot_splash','moyu_script_buttons_bar','moyu_float_helper','moyu_docked_reopen_card',
      'moyu_select_popover','moyu_dom_tooltip','top-bar','top-settings-holder','extensionsMenu',
      'extensions_settings','extensions_settings2','qr--bar','nonQRFormItems','send_form',
      'form_sheld','sheld','chat','right-nav-panel','left-nav-panel','moyu_toast_stack','moyu_hidden_st_inputs'
    ]);

    function _collectCandidatePluginNodes() {{
      const nodes = [];
      const seen = new Set();
      const pushNode = (el) => {{
        if (!el || el.nodeType !== 1 || seen.has(el)) return;
        const id = el.id || '';
        if (_MOYU_RESERVED_IDS.has(id)) return;
        if (el.classList.contains('moyu-sandbox-banner') || el.classList.contains('moyu-popup-backdrop')) return;
        if (el.tagName === 'SCRIPT' || el.tagName === 'STYLE' || el.tagName === 'LINK') return;
        seen.add(el);
        nodes.push(el);
      }};
      for (const child of Array.from(document.body.children)) {{
        pushNode(child);
        // 深度补扫 1~2 层 wrapper 容器，彻底解决 NDE 故事生态等把悬浮球/主面板包在 div wrapper 内部导致漏检黑屏的问题
        if (child && child.nodeType === 1 && !_MOYU_RESERVED_IDS.has(child.id || '') && child.tagName === 'DIV') {{
          const ccs = getComputedStyle(child);
          if (ccs.position !== 'fixed') {{
            for (const sub of Array.from(child.children)) {{
              if (!sub || sub.nodeType !== 1) continue;
              const scs = getComputedStyle(sub);
              if (scs.position === 'fixed' || scs.display === 'none') {{
                pushNode(sub);
              }}
            }}
          }}
        }}
      }}
      return nodes;
    }}

    function _findExtensionMenuTrigger() {{
      for (const cid of ['extensionsMenu', 'top-bar', 'top-settings-holder']) {{
        const host = document.getElementById(cid);
        if (!host || !host.children.length) continue;
        const clickable = host.querySelector('button, .list-group-item, .menu_button, [role="button"], a, div[id], div[class]');
        if (clickable) return clickable;
      }}
      return null;
    }}

    function inspectFloatingWidgets() {{
      const helper = document.getElementById('moyu_float_helper');
      if (!helper) return;
      _autofillSecondLlmDomInputs();

      const bodyChildren = _collectCandidatePluginNodes();
      if (!_primaryMenuTrigger) {{
        _primaryMenuTrigger = _findExtensionMenuTrigger();
      }}

      let hasVisibleDockedMainPanel = false;
      let hasAnySubstantialUi = false;

      for (const el of bodyChildren) {{
        const cs = getComputedStyle(el);
        const isVis = cs.display !== 'none' && cs.visibility !== 'hidden' && Number(cs.opacity || '1') > 0.05;
        const dr = el.getBoundingClientRect();
        if (isVis && (dr.width > 180 && dr.height > 100)) {{
          hasAnySubstantialUi = true;
        }}
        if (IS_DOCKED_MODE && cs.position === 'fixed' && isVis) {{
          if (dr.width > 180 || dr.height > 120) {{
            if (_fitDockedPanelToViewport(el)) {{
              hasVisibleDockedMainPanel = true;
              _everSawDockedMainPanel = true;
            }}
          }}
        }}
        if (_inspectedBodyNodes.has(el)) continue;
        _inspectedBodyNodes.add(el);
        if (cs.position === 'fixed') {{
          el.style.maxWidth = IS_DOCKED_MODE ? '100%' : 'calc(100vw - 16px)';
          el.style.maxHeight = IS_DOCKED_MODE ? '100%' : 'calc(100vh - 16px)';
          const r = el.getBoundingClientRect();
          if (r.width > 0 && r.height > 0 && r.width <= 180 && r.height <= 110) {{
            if (!_primaryFloatTrigger || !_lastBallMetaSig) {{
              _primaryFloatTrigger = el;
            }}
          }} else if (IS_DOCKED_MODE && isVis) {{
            if (_fitDockedPanelToViewport(el)) {{
              hasVisibleDockedMainPanel = true;
              _everSawDockedMainPanel = true;
            }}
          }}
          if (cs.display === 'none') {{
            _primaryHiddenModal = el;
          }}
        }} else if (cs.display === 'none' && el.innerHTML && el.innerHTML.length > 80) {{
          _primaryHiddenModal = el;
        }}
        if (!_detectedFloats.has(el)) {{
          _detectedFloats.add(el);
          notifyParent('floating_widget_detected', {{ tag: el.tagName, id: el.id || '' }});
        }}
      }}

      const settingsHasContent = Boolean(
        document.getElementById('extensions_settings')?.children.length ||
        document.getElementById('extensions_settings2')?.children.length ||
        document.getElementById('form_sheld')?.children.length ||
        document.getElementById('right-nav-panel')?.children.length
      );
      if (settingsHasContent || hasVisibleDockedMainPanel || hasAnySubstantialUi) {{
        _dismissBootSplash(true);
      }}

      // 一旦主面板已真实展开，才安全隐藏重复悬浮球（绝不在展开前盲目藏球导致黑屏锁死！）
      if (hasVisibleDockedMainPanel && _primaryFloatTrigger && _primaryFloatTrigger.dataset.moyuLiftedBall !== '1') {{
        _primaryFloatTrigger.dataset.moyuLiftedBall = '1';
        _primaryFloatTrigger.style.opacity = '0';
        _primaryFloatTrigger.style.pointerEvents = 'none';
      }}

      if (hasVisibleDockedMainPanel && _delayedScriptBtnTimer) {{
        clearTimeout(_delayedScriptBtnTimer);
        _delayedScriptBtnTimer = null;
      }}

      if ((hasVisibleDockedMainPanel || hasAnySubstantialUi) && _autoOpenTimer) {{
        clearTimeout(_autoOpenTimer);
        _autoOpenTimer = null;
      }}

      if (_primaryFloatTrigger) {{
        const visual = _extractFloatBallVisual(_primaryFloatTrigger);
        const sig = visual.iconUrl.slice(0, 120) + '|' + visual.label + '|' + visual.bgColor;
        if (!IS_DOCKED_MODE && sig !== _lastBallMetaSig) {{
          _lastBallMetaSig = sig;
          notifyParent('floating_ball_meta', {{
            pluginId: INITIAL.pluginId,
            iconUrl: visual.iconUrl,
            label: visual.label || INITIAL.pluginName || '',
            bgColor: visual.bgColor,
            hasTrigger: true,
          }});
        }}
        // 聊天室悬浮窗 / 右侧停靠栏模式：单定时器串行安全尝试自动展开（已看到实质界面则立即停止，绝不把展开的面板点关）
        if ((IS_FLOATING_MODE || IS_DOCKED_MODE) && !hasVisibleDockedMainPanel && !settingsHasContent && !hasAnySubstantialUi && !_everSawDockedMainPanel && _autoOpenAttempts < 3 && !_autoOpenTimer) {{
          const attemptNo = _autoOpenAttempts;
          _autoOpenAttempts += 1;
          const delayMs = attemptNo === 0 ? 180 : (attemptNo === 1 ? 620 : 1200);
          _autoOpenTimer = setTimeout(() => {{
            _autoOpenTimer = null;
            if (_everSawDockedMainPanel) return;
            _fireFloatingTrigger(_primaryFloatTrigger);
            setTimeout(inspectFloatingWidgets, 260);
          }}, delayMs);
        }}
      }} else if ((IS_FLOATING_MODE || IS_DOCKED_MODE) && _primaryMenuTrigger && !hasVisibleDockedMainPanel && !settingsHasContent && !hasAnySubstantialUi && !_autoOpenedFloatPanel) {{
        _autoOpenedFloatPanel = true;
        setTimeout(() => {{
          if (_everSawDockedMainPanel) return;
          _fireFloatingTrigger(_primaryMenuTrigger);
          setTimeout(inspectFloatingWidgets, 260);
          setTimeout(inspectFloatingWidgets, 780);
        }}, 240);
      }} else if ((IS_FLOATING_MODE || IS_DOCKED_MODE) && _primaryHiddenModal && !_autoOpenedFloatPanel) {{
        if (!settingsHasContent) {{
          _autoOpenedFloatPanel = true;
          _primaryHiddenModal.style.display = 'block';
          if (IS_DOCKED_MODE) {{
            if (_fitDockedPanelToViewport(_primaryHiddenModal)) {{
              hasVisibleDockedMainPanel = true;
              _everSawDockedMainPanel = true;
              _dismissBootSplash(true);
            }}
          }}
        }}
      }} else if (IS_DOCKED_MODE && !hasVisibleDockedMainPanel && !_everSawDockedMainPanel && !_autoClickedScriptStatusBtn && !_delayedScriptBtnTimer) {{
        // 等待脚本自身 $(() => init()) 完成挂载后再判定是否需要代点一次脚本「状态栏」按钮，避免把刚自启动的面板反手关掉
        const statusBtn = _findPreferredScriptStatusButton();
        if (statusBtn && !settingsHasContent) {{
          _delayedScriptBtnTimer = setTimeout(() => {{
            _delayedScriptBtnTimer = null;
            if (_everSawDockedMainPanel) return;
            const stillNoPanel = !_collectCandidatePluginNodes().some((node) => {{
              const ncs = getComputedStyle(node);
              if (ncs.display === 'none' || ncs.visibility === 'hidden') return false;
              const nr = node.getBoundingClientRect();
              return nr.width > 180 && nr.height > 120;
            }});
            const stillEmptySettings = !document.getElementById('extensions_settings')?.children.length
              && !document.getElementById('extensions_settings2')?.children.length;
            if (stillNoPanel && stillEmptySettings) {{
              _autoClickedScriptStatusBtn = true;
              try {{ statusBtn.click(); }} catch (_) {{}}
              setTimeout(inspectFloatingWidgets, 220);
              setTimeout(inspectFloatingWidgets, 650);
            }}
          }}, 750);
        }}
      }}

      const settingsEmpty = !settingsHasContent;
      const reopenCard = document.getElementById('moyu_docked_reopen_card');
      if (IS_DOCKED_MODE && reopenCard) {{
        const canReopen = Boolean(_findPreferredScriptStatusButton() || _primaryFloatTrigger || _primaryMenuTrigger || _primaryHiddenModal);
        if (_everSawDockedMainPanel && !hasVisibleDockedMainPanel && settingsEmpty && canReopen) {{
          reopenCard.style.display = 'block';
        }} else if (hasVisibleDockedMainPanel || !settingsEmpty || hasAnySubstantialUi) {{
          reopenCard.style.display = 'none';
        }}
      }}
      if (settingsEmpty && (_primaryFloatTrigger || _primaryMenuTrigger || _primaryHiddenModal) && !helper.dataset.mounted) {{
        helper.dataset.mounted = '1';
        const tip = document.createElement('span');
        tip.textContent = IS_FLOATING_MODE ? '悬浮球已同步至聊天窗：' : '已识别脚本自带浮窗控件：';
        const btn = document.createElement('button');
        btn.type = 'button';
        btn.textContent = '展开 / 切换脚本浮窗';
        btn.onclick = () => toggleScriptFloatingPanel();
        helper.appendChild(tip);
        helper.appendChild(btn);
      }}
    }}

    function autoOpenSettingsDrawers() {{
      for (const cid of ['extensions_settings', 'extensions_settings2']) {{
        const host = document.getElementById(cid);
        if (!host) continue;
        const drawers = host.querySelectorAll('.inline-drawer');
        drawers.forEach((drawer) => {{
          if (drawer.dataset.moyuAutoOpened) return;
          drawer.dataset.moyuAutoOpened = '1';
          const content = drawer.querySelector(':scope > .inline-drawer-content') || drawer.querySelector('.inline-drawer-content');
          if (content && !content.classList.contains('open')) {{
            content.classList.add('open');
            content.style.display = 'block';
            const icon = drawer.querySelector('.inline-drawer-icon');
            if (icon) {{
              icon.classList.remove('down', 'fa-circle-chevron-down');
              icon.classList.add('up', 'fa-circle-chevron-up');
            }}
          }}
        }});
      }}
    }}

    let _moTimer = null;
    function scheduleDomInspect() {{
      clearTimeout(_moTimer);
      _moTimer = setTimeout(() => {{
        autoOpenSettingsDrawers();
        inspectFloatingWidgets();
      }}, 220);
    }}
    const _mo = new MutationObserver(scheduleDomInspect);
    _mo.observe(document.body, {{ childList: true, subtree: false }});
    if (IS_DOCKED_MODE) {{
      window.addEventListener('resize', () => {{
        document.querySelectorAll('[data-moyu-docked-panel="1"]').forEach((node) => _fitDockedPanelToViewport(node));
      }});
    }}
    for (const cid of ['extensions_settings', 'extensions_settings2', 'extensionsMenu', 'top-bar', 'top-settings-holder']) {{
      const el = document.getElementById(cid);
      if (el) _mo.observe(el, {{ childList: true, subtree: true }});
    }}

    window.addEventListener('error', (ev) => {{
      const msg = '沙盒脚本异常：' + (ev.message || 'Unknown error');
      showToast(msg, 'error');
      persistState({{ logLevel: 'error', logStage: 'js_error', logMessage: msg }}).catch(() => {{}});
    }});
    window.addEventListener('unhandledrejection', (ev) => {{
      const reason = ev.reason ? (ev.reason.message || String(ev.reason)) : 'Promise rejected';
      const msg = '沙盒异步异常：' + reason;
      persistState({{ logLevel: 'error', logStage: 'js_error', logMessage: msg }}).catch(() => {{}});
    }});

    // 6. 桌面端 WebView2 离屏合成专属护航：
    //    (a) 用页面内 #moyu_select_popover 接管所有 <select>（含 Shadow DOM）及原生 color/date 选择器，彻底根治原生窗口闪现；
    //    (b) 用页面内 #moyu_dom_tooltip 主动剥离并接管原生 title 属性、关闭 autocomplete/datalist、拦截 alert/confirm/prompt/open/contextmenu；
    //    (c) 接收宿主转发的精确鼠标坐标滚轮事件（修复 webview_windows 把滚轮坐标硬编码为 0,0 导致内层面板无法滚轮滚动的缺陷）；
    //    (d) 接管桌面端垂直/水平滚动条滑块拖拽与轨道点击，确保电脑端所有滚动条 100% 顺滑可控。
    try {{
      window.alert = (msg) => {{ showToast(String(msg ?? ''), 'info'); }};
      window.confirm = (msg) => {{
        const text = String(msg ?? '').trim();
        if (text) showToast('已自动确认：' + text.slice(0, 72), 'info');
        return true;
      }};
      window.prompt = (msg, defaultVal = '') => {{
        const text = String(msg ?? '').trim();
        if (text) showToast('已拦截原生输入弹窗：' + text.slice(0, 72), 'info');
        return defaultVal === undefined || defaultVal === null ? '' : String(defaultVal);
      }};
      window.open = (url) => {{
        if (url) showToast('已拦截外部弹窗：' + String(url).slice(0, 72), 'info');
        return null;
      }};
    }} catch (_) {{}}

    function _findInComposedPath(ev, selector) {{
      try {{
        if (ev && typeof ev.composedPath === 'function') {{
          for (const node of ev.composedPath()) {{
            if (node && node.nodeType === 1 && typeof node.matches === 'function' && node.matches(selector)) {{
              return node;
            }}
          }}
        }}
      }} catch (_) {{}}
      return ev && ev.target && ev.target.closest ? ev.target.closest(selector) : null;
    }}

    function _sanitizeNativePopupAttrs(rootNode) {{
      if (!rootNode) return;
      const handleEl = (el) => {{
        if (!el || el.nodeType !== 1) return;
        if (el.hasAttribute('title')) {{
          const t = (el.getAttribute('title') || '').trim();
          if (t) el.setAttribute('data-moyu-title', t);
          el.removeAttribute('title');
        }}
        const tag = el.tagName;
        if (tag === 'INPUT' || tag === 'TEXTAREA' || tag === 'FORM') {{
          if (el.getAttribute('autocomplete') !== 'off') {{
            el.setAttribute('autocomplete', 'off');
          }}
          if (el.hasAttribute('list')) {{
            el.removeAttribute('list');
          }}
        }}
      }};
      try {{
        if (rootNode.nodeType === 1) handleEl(rootNode);
        if (typeof rootNode.querySelectorAll === 'function') {{
          rootNode.querySelectorAll('[title],input,textarea,form').forEach(handleEl);
        }}
      }} catch (_) {{}}
    }}

    let _selectPopoverEl = null;
    let _activeSelectEl = null;
    function _ensureSelectPopover() {{
      if (_selectPopoverEl && document.body.contains(_selectPopoverEl)) return _selectPopoverEl;
      _selectPopoverEl = document.createElement('div');
      _selectPopoverEl.id = 'moyu_select_popover';
      document.body.appendChild(_selectPopoverEl);
      return _selectPopoverEl;
    }}
    function _closeSelectPopover() {{
      if (_selectPopoverEl) _selectPopoverEl.style.display = 'none';
      _activeSelectEl = null;
    }}
    function _positionPopoverNearRect(pop, r, minW = 150) {{
      pop.style.display = 'block';
      pop.style.minWidth = Math.max(minW, Math.min(360, Math.round(r.width))) + 'px';
      const popH = Math.min(260, pop.scrollHeight + 12);
      const popW = Math.min(360, Math.max(pop.offsetWidth, r.width));
      let top = r.bottom + 4;
      if (top + popH > window.innerHeight - 8 && r.top - popH - 4 >= 8) {{
        top = r.top - popH - 4;
      }}
      top = Math.max(8, Math.min(window.innerHeight - popH - 8, top));
      const left = Math.max(8, Math.min(window.innerWidth - popW - 8, r.left));
      pop.style.top = Math.round(top) + 'px';
      pop.style.left = Math.round(left) + 'px';
    }}
    function _openColorPopover(inp) {{
      if (!inp || inp.disabled) return;
      if (_activeSelectEl === inp && _selectPopoverEl && _selectPopoverEl.style.display === 'block') {{
        _closeSelectPopover();
        return;
      }}
      const pop = _ensureSelectPopover();
      pop.innerHTML = '';
      _activeSelectEl = inp;
      const palette = ['#fb7299', '#f43f5e', '#f59e0b', '#10b981', '#06b6d4', '#3b82f6', '#8b5cf6', '#ec4899', '#ffffff', '#94a3b8', '#334155', '#0f172a'];
      const grid = document.createElement('div');
      grid.style.cssText = 'display:grid;grid-template-columns:repeat(6,1fr);gap:6px;padding:6px;';
      palette.forEach((hex) => {{
        const sw = document.createElement('button');
        sw.type = 'button';
        sw.style.cssText = 'width:24px;height:24px;border-radius:6px;border:1px solid rgba(255,255,255,0.28);cursor:pointer;background:' + hex + ';';
        sw.addEventListener('mousedown', (ev) => {{ ev.preventDefault(); ev.stopPropagation(); }});
        sw.addEventListener('click', (ev) => {{
          ev.preventDefault();
          ev.stopPropagation();
          inp.value = hex;
          _closeSelectPopover();
          inp.dispatchEvent(new Event('input', {{ bubbles: true }}));
          inp.dispatchEvent(new Event('change', {{ bubbles: true }}));
        }});
        grid.appendChild(sw);
      }});
      pop.appendChild(grid);
      const row = document.createElement('div');
      row.style.cssText = 'display:flex;gap:6px;padding:4px 6px 6px;';
      const hexBox = document.createElement('input');
      hexBox.type = 'text';
      hexBox.value = inp.value || '#fb7299';
      hexBox.autocomplete = 'off';
      hexBox.style.cssText = 'flex:1;min-width:92px;padding:4px 8px;border-radius:6px;border:1px solid rgba(255,255,255,0.2);background:rgba(0,0,0,0.28);color:inherit;font-size:12px;';
      const okBtn = document.createElement('button');
      okBtn.type = 'button';
      okBtn.textContent = '应用';
      okBtn.style.cssText = 'padding:4px 10px;border-radius:6px;border:none;background:#fb7299;color:#fff;font-size:12px;cursor:pointer;';
      okBtn.addEventListener('click', (ev) => {{
        ev.preventDefault();
        ev.stopPropagation();
        const v = hexBox.value.trim();
        if (/^#[0-9a-fA-F]{{6}}$/.test(v)) {{
          inp.value = v;
          inp.dispatchEvent(new Event('input', {{ bubbles: true }}));
          inp.dispatchEvent(new Event('change', {{ bubbles: true }}));
        }}
        _closeSelectPopover();
      }});
      row.appendChild(hexBox);
      row.appendChild(okBtn);
      pop.appendChild(row);
      _positionPopoverNearRect(pop, inp.getBoundingClientRect(), 188);
    }}
    function _openSelectPopover(sel) {{
      if (!sel || sel.disabled || sel.multiple || (sel.size && sel.size > 1)) return;
      if (_activeSelectEl === sel && _selectPopoverEl && _selectPopoverEl.style.display === 'block') {{
        _closeSelectPopover();
        return;
      }}
      const pop = _ensureSelectPopover();
      pop.innerHTML = '';
      _activeSelectEl = sel;
      const appendOption = (opt) => {{
        const row = document.createElement('div');
        row.className = 'moyu-select-opt' + (opt.selected ? ' selected' : '') + (opt.disabled ? ' disabled' : '');
        const txt = document.createElement('span');
        txt.textContent = opt.textContent || opt.label || opt.value || '';
        row.appendChild(txt);
        if (opt.selected) {{
          const chk = document.createElement('span');
          chk.textContent = '✓';
          chk.style.opacity = '0.85';
          row.appendChild(chk);
        }}
        row.addEventListener('mousedown', (ev) => {{ ev.preventDefault(); ev.stopPropagation(); }});
        row.addEventListener('click', (ev) => {{
          ev.preventDefault();
          ev.stopPropagation();
          if (opt.disabled) return;
          const prevVal = sel.value;
          sel.value = opt.value;
          opt.selected = true;
          _closeSelectPopover();
          if (sel.value !== prevVal || true) {{
            sel.dispatchEvent(new Event('input', {{ bubbles: true }}));
            sel.dispatchEvent(new Event('change', {{ bubbles: true }}));
          }}
        }});
        pop.appendChild(row);
      }};
      Array.from(sel.children).forEach((child) => {{
        if (child.tagName === 'OPTGROUP') {{
          const grp = document.createElement('div');
          grp.className = 'moyu-select-group';
          grp.textContent = child.label || '';
          pop.appendChild(grp);
          Array.from(child.children).forEach((o) => {{ if (o.tagName === 'OPTION') appendOption(o); }});
        }} else if (child.tagName === 'OPTION') {{
          appendOption(child);
        }}
      }});
      _positionPopoverNearRect(pop, sel.getBoundingClientRect(), 150);
      const selRow = pop.querySelector('.moyu-select-opt.selected');
      if (selRow && selRow.scrollIntoView) {{
        try {{ selRow.scrollIntoView({{ block: 'nearest' }}); }} catch (_) {{}}
      }}
    }}

    const _nativePickerSelector = 'input[type="color"],input[type="date"],input[type="datetime-local"],input[type="time"],input[type="month"],input[type="week"]';
    document.addEventListener('contextmenu', (e) => {{
      e.preventDefault();
    }}, true);
    document.addEventListener('pointerdown', (e) => {{
      const sel = _findInComposedPath(e, 'select');
      if (sel && !sel.disabled && !sel.multiple && !(sel.size && sel.size > 1)) {{
        e.preventDefault();
        e.stopPropagation();
        _openSelectPopover(sel);
        return;
      }}
      const picker = _findInComposedPath(e, _nativePickerSelector);
      if (picker && !picker.disabled) {{
        e.preventDefault();
        e.stopPropagation();
        if (picker.type === 'color') {{
          _openColorPopover(picker);
        }}
        return;
      }}
      if (_selectPopoverEl && _selectPopoverEl.style.display === 'block' && !_selectPopoverEl.contains(e.target)) {{
        _closeSelectPopover();
      }}
    }}, true);
    document.addEventListener('mousedown', (e) => {{
      const sel = _findInComposedPath(e, 'select');
      if (sel && !sel.disabled && !sel.multiple && !(sel.size && sel.size > 1)) {{
        e.preventDefault();
        e.stopPropagation();
        return;
      }}
      const picker = _findInComposedPath(e, _nativePickerSelector);
      if (picker && !picker.disabled) {{
        e.preventDefault();
        e.stopPropagation();
      }}
    }}, true);
    document.addEventListener('click', (e) => {{
      const sel = _findInComposedPath(e, 'select');
      if (sel && !sel.disabled && !sel.multiple && !(sel.size && sel.size > 1)) {{
        e.preventDefault();
        e.stopPropagation();
        return;
      }}
      const picker = _findInComposedPath(e, _nativePickerSelector);
      if (picker && !picker.disabled) {{
        e.preventDefault();
        e.stopPropagation();
        return;
      }}
      const anchor = _findInComposedPath(e, 'a[target="_blank"]');
      if (anchor) {{
        e.preventDefault();
        e.stopPropagation();
        const href = anchor.getAttribute('href') || '';
        if (href) showToast('沙盒内已屏蔽外链弹窗：' + href.slice(0, 64), 'info');
      }}
    }}, true);
    document.addEventListener('keydown', (e) => {{
      if (e.key === 'Escape' && _activeSelectEl) {{
        _closeSelectPopover();
        return;
      }}
      const sel = document.activeElement && document.activeElement.tagName === 'SELECT' ? document.activeElement : null;
      if (sel && !sel.multiple && !(sel.size && sel.size > 1) && (e.key === ' ' || e.key === 'Enter' || e.key === 'ArrowDown')) {{
        e.preventDefault();
        _openSelectPopover(sel);
      }}
    }}, true);

    // 拦截原生 title tooltip，改由页面内轻量提示呈现（防止 WebView2 弹出错位原生 tooltip 窗口闪烁）
    let _domTipEl = null;
    let _domTipTimer = null;
    function _hideDomTooltip() {{
      clearTimeout(_domTipTimer);
      if (_domTipEl) _domTipEl.style.display = 'none';
    }}
    _sanitizeNativePopupAttrs(document.body || document.documentElement);
    try {{
      let _attrSanitizeQueued = false;
      const _attrObserver = new MutationObserver(() => {{
        if (_attrSanitizeQueued) return;
        _attrSanitizeQueued = true;
        requestAnimationFrame(() => {{
          _attrSanitizeQueued = false;
          _sanitizeNativePopupAttrs(document.body || document.documentElement);
        }});
      }});
      _attrObserver.observe(document.documentElement, {{
        childList: true,
        subtree: true,
        attributes: true,
        attributeFilter: ['title', 'list'],
      }});
    }} catch (_) {{}}
    document.addEventListener('pointerover', (e) => {{
      let cur = e.target;
      let found = null;
      while (cur && cur.nodeType === 1) {{
        if (cur.hasAttribute('title')) {{
          const t = (cur.getAttribute('title') || '').trim();
          if (t) cur.setAttribute('data-moyu-title', t);
          cur.removeAttribute('title');
        }}
        if (!found && cur.getAttribute('data-moyu-title')) found = cur;
        cur = cur.parentElement;
      }}
      _hideDomTooltip();
      if (!found) return;
      const tipText = (found.getAttribute('data-moyu-title') || '').trim();
      if (!tipText) return;
      const px = e.clientX || 24;
      const py = e.clientY || 24;
      _domTipTimer = setTimeout(() => {{
        if (!_domTipEl || !document.body.contains(_domTipEl)) {{
          _domTipEl = document.createElement('div');
          _domTipEl.id = 'moyu_dom_tooltip';
          document.body.appendChild(_domTipEl);
        }}
        _domTipEl.textContent = tipText;
        _domTipEl.style.display = 'block';
        const tw = _domTipEl.offsetWidth || 160;
        const th = _domTipEl.offsetHeight || 28;
        const left = Math.max(8, Math.min(window.innerWidth - tw - 8, px + 10));
        const top = Math.max(8, Math.min(window.innerHeight - th - 8, py + 16));
        _domTipEl.style.left = Math.round(left) + 'px';
        _domTipEl.style.top = Math.round(top) + 'px';
      }}, 420);
    }}, true);
    document.addEventListener('pointerdown', _hideDomTooltip, true);
    document.addEventListener('pointerleave', _hideDomTooltip, true);

    // 精确命中光标下可滚动容器的滚轮引擎 + 桌面端滚动条滑块/轨道拖拽接管
    let _lastHostWheelTs = 0;
    function _isScrollableAxis(el, vertical) {{
      if (!el || el.nodeType !== 1) return false;
      const root = document.scrollingElement || document.documentElement;
      if (el === root || el === document.documentElement || el === document.body) {{
        return vertical ? (root.scrollHeight > root.clientHeight + 1) : (root.scrollWidth > root.clientWidth + 1);
      }}
      const cs = getComputedStyle(el);
      const ov = vertical ? cs.overflowY : cs.overflowX;
      if (!/(auto|scroll|overlay)/.test(ov)) return false;
      return vertical ? (el.scrollHeight > el.clientHeight + 1) : (el.scrollWidth > el.clientWidth + 1);
    }}
    function _deepElementFromPoint(x, y) {{
      let el = document.elementFromPoint(x, y);
      let guard = 0;
      while (el && el.shadowRoot && guard++ < 6) {{
        const inner = el.shadowRoot.elementFromPoint(x, y);
        if (!inner || inner === el) break;
        el = inner;
      }}
      return el;
    }}
    function _applyHostWheelScroll(x, y, dx, dy) {{
      _lastHostWheelTs = performance.now();
      _hideDomTooltip();
      const root = document.scrollingElement || document.documentElement;
      const startEl = _deepElementFromPoint(
        Math.max(1, Math.min(window.innerWidth - 1, Number(x) || 0)),
        Math.max(1, Math.min(window.innerHeight - 1, Number(y) || 0))
      );
      let remY = Number(dy) || 0;
      let remX = Number(dx) || 0;
      const chain = [];
      let node = startEl;
      while (node && node.nodeType === 1) {{
        chain.push(node);
        node = node.parentElement || (node.getRootNode && node.getRootNode().host) || null;
      }}
      if (!chain.includes(root)) chain.push(root);
      for (const el of chain) {{
        if (Math.abs(remY) > 0.1 && _isScrollableAxis(el, true)) {{
          const target = (el === document.body || el === document.documentElement) ? root : el;
          const before = target.scrollTop;
          const maxY = Math.max(0, target.scrollHeight - target.clientHeight);
          const next = Math.max(0, Math.min(maxY, before + remY));
          if (Math.abs(next - before) > 0.1) {{
            target.scrollTop = next;
            remY -= (next - before);
          }}
        }}
        if (Math.abs(remX) > 0.1 && _isScrollableAxis(el, false)) {{
          const target = (el === document.body || el === document.documentElement) ? root : el;
          const before = target.scrollLeft;
          const maxX = Math.max(0, target.scrollWidth - target.clientWidth);
          const next = Math.max(0, Math.min(maxX, before + remX));
          if (Math.abs(next - before) > 0.1) {{
            target.scrollLeft = next;
            remX -= (next - before);
          }}
        }}
        if (Math.abs(remY) <= 0.1 && Math.abs(remX) <= 0.1) break;
      }}
    }}

    window.addEventListener('wheel', (e) => {{
      const now = performance.now();
      if (now - _lastHostWheelTs < 150 || (e.clientX === 0 && e.clientY === 0)) {{
        e.preventDefault();
        e.stopPropagation();
      }}
    }}, {{ capture: true, passive: false }});

    // 桌面端滚动条轨道点击与滑块拖拽接管（弥补 WebView2 离屏合成模式下原生滚动条不响应鼠标拖拽的短板）
    let _sbDrag = null;
    function _findScrollbarHit(clientX, clientY, startEl) {{
      const root = document.scrollingElement || document.documentElement;
      const candidates = [];
      let cur = startEl;
      while (cur && cur.nodeType === 1) {{
        candidates.push(cur);
        cur = cur.parentElement;
      }}
      if (!candidates.includes(root)) candidates.push(root);
      for (const el of candidates) {{
        const isRoot = el === root || el === document.body || el === document.documentElement;
        const target = isRoot ? root : el;
        const rect = isRoot
          ? {{ left: 0, top: 0, right: window.innerWidth, bottom: window.innerHeight, width: window.innerWidth, height: window.innerHeight }}
          : target.getBoundingClientRect();
        if (_isScrollableAxis(target, true)) {{
          const sbW = Math.max(14, (rect.width - target.clientWidth) + 3);
          if (clientX >= rect.right - sbW && clientX <= rect.right + 2 && clientY >= rect.top && clientY <= rect.bottom) {{
            return {{ el: target, axis: 'y', rect }};
          }}
        }}
        if (_isScrollableAxis(target, false)) {{
          const sbH = Math.max(14, (rect.height - target.clientHeight) + 3);
          if (clientY >= rect.bottom - sbH && clientY <= rect.bottom + 2 && clientX >= rect.left && clientX <= rect.right) {{
            return {{ el: target, axis: 'x', rect }};
          }}
        }}
      }}
      return null;
    }}
    document.addEventListener('mousedown', (e) => {{
      if (e.button !== 0) return;
      const hit = _findScrollbarHit(e.clientX, e.clientY, e.target);
      if (!hit) return;
      e.preventDefault();
      e.stopPropagation();
      const el = hit.el;
      const isY = hit.axis === 'y';
      const trackLen = isY ? hit.rect.height : hit.rect.width;
      const viewLen = isY ? el.clientHeight : el.clientWidth;
      const contentLen = isY ? el.scrollHeight : el.scrollWidth;
      const maxScroll = Math.max(1, contentLen - viewLen);
      const thumbLen = Math.max(28, Math.min(trackLen * 0.85, (viewLen / Math.max(1, contentLen)) * trackLen));
      const playable = Math.max(1, trackLen - thumbLen);
      const curScroll = isY ? el.scrollTop : el.scrollLeft;
      const thumbStart = (isY ? hit.rect.top : hit.rect.left) + (curScroll / maxScroll) * playable;
      const clickPos = isY ? e.clientY : e.clientX;
      const clickedThumb = clickPos >= thumbStart - 4 && clickPos <= thumbStart + thumbLen + 4;
      if (!clickedThumb) {{
        const ratio = Math.max(0, Math.min(1, (clickPos - (isY ? hit.rect.top : hit.rect.left) - thumbLen / 2) / playable));
        if (isY) el.scrollTop = ratio * maxScroll;
        else el.scrollLeft = ratio * maxScroll;
      }}
      _sbDrag = {{
        el,
        isY,
        startPos: clickPos,
        startScroll: isY ? el.scrollTop : el.scrollLeft,
        maxScroll,
        playable,
      }};
      document.documentElement.classList.add('moyu-dragging-scrollbar');
    }}, true);
    window.addEventListener('mousemove', (e) => {{
      if (!_sbDrag) return;
      if ((e.buttons & 1) === 0) {{
        _sbDrag = null;
        document.documentElement.classList.remove('moyu-dragging-scrollbar');
        return;
      }}
      const delta = (_sbDrag.isY ? e.clientY : e.clientX) - _sbDrag.startPos;
      const next = Math.max(0, Math.min(_sbDrag.maxScroll, _sbDrag.startScroll + (delta / _sbDrag.playable) * _sbDrag.maxScroll));
      if (_sbDrag.isY) _sbDrag.el.scrollTop = next;
      else _sbDrag.el.scrollLeft = next;
    }}, true);
    function _endScrollbarDrag() {{
      if (!_sbDrag) return;
      _sbDrag = null;
      document.documentElement.classList.remove('moyu-dragging-scrollbar');
    }}
    window.addEventListener('mouseup', _endScrollbarDrag, true);
    window.addEventListener('blur', _endScrollbarDrag);

    function _handleHostBridgeMessage(raw) {{
      try {{
        const data = typeof raw === 'string' ? JSON.parse(raw) : raw;
        if (!data || data.source !== 'moyu_host') return;
        if (data.type === 'wheel_scroll') {{
          _applyHostWheelScroll(data.x, data.y, data.dx, data.dy);
          return;
        }}
        if (data.type === 'toggle_floating_panel') {{
          toggleScriptFloatingPanel();
          return;
        }}
        if (data.type === 'local_llm_status') {{
          _hostLocalLlm.active = Boolean(data.active);
          _hostLocalLlm.modelName = String(data.modelName || '').trim();
          stContext.onlineStatus = (_hostLocalLlm.active || INITIAL.mainConnectionReady) ? 'online' : 'offline';
          if (_hostLocalLlm.active && _hostLocalLlm.modelName) {{
            syncModelDom(_hostLocalLlm.modelName);
          }} else if (!_hostLocalLlm.active) {{
            syncModelDom(INITIAL.activeModel);
          }}
          return;
        }}
        if (data.type === 'llm_generate_raw_result') {{
          const reqId = String(data.requestId || '');
          const pending = _pendingHostLlmReqs.get(reqId);
          if (pending) {{
            _pendingHostLlmReqs.delete(reqId);
            clearTimeout(pending.timer);
            if (data.fallbackToServer) {{
              pending.resolve({{ fallbackToServer: true }});
            }} else if (data.ok) {{
              pending.resolve({{ ok: true, content: String(data.content ?? '') }});
            }} else {{
              pending.reject(new Error(String(data.error || '本机订阅主连接生成失败')));
            }}
          }}
          return;
        }}
        if (data.type === 'acu_fill_start') {{
          _emitAcuFillStart();
          return;
        }}
        if (data.type === 'acu_tables_updated') {{
          _refreshAcuTablesFromServer(true).catch(() => {{}});
          return;
        }}
        if (data.type === 'task_hall_apply') {{
          const title = String(data.title || '任务大厅规则').trim();
          const content = String(data.content || '').trim();
          if (content) {{
            window.__MOYU_LAST_TASK_HALL_ITEM__ = {{ title, content, category: String(data.category || ''), kind: String(data.kind || 'rule') }};
            try {{ window.localStorage.setItem('moyu_task_hall_draft', content); }} catch (_) {{}}
            let filled = false;
            try {{
              const textareas = Array.from(document.querySelectorAll('textarea'));
              const preferred = textareas.find((ta) => {{
                const ph = (ta.placeholder || '').toLowerCase();
                const cs = getComputedStyle(ta);
                return cs.display !== 'none' && cs.visibility !== 'hidden' && (ph.includes('补充') || ph.includes('任务') || ph.includes('要求') || ph.includes('brief') || ta.className.includes('brief'));
              }}) || textareas.find((ta) => {{
                const cs = getComputedStyle(ta);
                return cs.display !== 'none' && cs.visibility !== 'hidden' && ta.offsetHeight >= 48;
              }});
              if (preferred) {{
                _setDomInputValue(preferred, content);
                preferred.focus();
                filled = true;
              }}
            }} catch (_) {{}}
            showToast(filled ? ('已将《' + title + '》自动填入任务输入框') : ('已接收《' + title + '》，打开任务输入框即可粘贴或自动填入'), 'success');
          }}
          return;
        }}
        if (data.type === 'refresh_context' || data.type === 'chat_updated' || data.type === 'preset_changed') {{
          window.MoyuPluginBridge.refreshContext().then(() => {{
            if (data.type === 'chat_updated') {{
              const lastIdx = Math.max(0, (stContext.chat || []).length - 1);
              eventSource.emit(event_types.MESSAGE_RECEIVED, lastIdx);
              eventSource.emit(event_types.CHARACTER_MESSAGE_RENDERED, lastIdx);
              eventSource.emit(event_types.GENERATION_ENDED);
            }} else if (data.type === 'preset_changed') {{
              eventSource.emit(event_types.PRESET_CHANGED, presetState.activeName);
            }}
          }}).catch(() => {{}});
        }}
      }} catch (_) {{}}
    }}
    window.__MOYU_HANDLE_HOST_MSG__ = _handleHostBridgeMessage;
    window.addEventListener('message', (ev) => _handleHostBridgeMessage(ev.data));
    try {{
      window.chrome?.webview?.addEventListener && window.chrome.webview.addEventListener('message', (ev) => _handleHostBridgeMessage(ev.data));
    }} catch (_) {{}}

    window.addEventListener('focus', () => refreshLiteServerStats());
    window.addEventListener('pointerdown', () => refreshLiteServerStats(), {{ passive: true }});
    document.addEventListener('visibilitychange', () => {{
      if (!document.hidden) refreshLiteServerStats();
    }});
    document.addEventListener('click', (e) => {{
      const txt = String(e.target?.textContent || '');
      if (txt.includes('效果统计')) setTimeout(() => refreshLiteServerStats(), 80);
    }});

    // 捕获沙盒内第三方脚本运行时报错并轻量限流上报到插件运行日志，杜绝静默白屏无法排查
    let _runtimeErrCount = 0;
    let _runtimeErrResetAt = Date.now();
    const _seenRuntimeErrs = new Set();
    function _reportSandboxRuntimeError(kind, msg) {{
      try {{
        const text = String(msg || '').trim();
        if (!text || text.includes('ResizeObserver loop')) return;
        const now = Date.now();
        if (now - _runtimeErrResetAt > 15000) {{
          _runtimeErrCount = 0;
          _runtimeErrResetAt = now;
        }}
        const sig = kind + ':' + text.slice(0, 120);
        if (_runtimeErrCount >= 3 || _seenRuntimeErrs.has(sig)) return;
        _runtimeErrCount += 1;
        _seenRuntimeErrs.add(sig);
        persistState({{
          logMessage: '[' + kind + '] ' + text.slice(0, 260),
          logLevel: 'error',
          logStage: 'runtime_error',
        }}).catch(() => {{}});
      }} catch (_) {{}}
    }}
    window.addEventListener('error', (ev) => {{
      const detail = (ev && (ev.message || (ev.error && ev.error.message))) || '脚本执行异常';
      const loc = ev && ev.filename ? (' @ ' + String(ev.filename).split('/').pop() + ':' + (ev.lineno || 0)) : '';
      _reportSandboxRuntimeError('JS错误', detail + loc);
    }});
    window.addEventListener('unhandledrejection', (ev) => {{
      const r = ev ? ev.reason : '';
      const detail = (r && r.message) ? r.message : String(r || '未处理的异步异常');
      _reportSandboxRuntimeError('Promise异常', detail);
    }});

    window.addEventListener('load', () => {{
      eventSource.emit(event_types.SETTINGS_LOADED, extension_settings);
      eventSource.emit(event_types.APP_READY);
      setTimeout(() => {{ inspectFloatingWidgets(); _autofillSecondLlmDomInputs(); }}, 160);
      setTimeout(() => {{ inspectFloatingWidgets(); _autofillSecondLlmDomInputs(); }}, 650);
      // 最多 3.5 秒保底撤出骨架屏：绝不让用户干瞪黑屏，若仍无可见面板则自动弹出操作卡片
      setTimeout(() => {{
        inspectFloatingWidgets();
        if (!_bootSplashHidden) {{
          _dismissBootSplash(false);
          const reopenCard = document.getElementById('moyu_docked_reopen_card');
          const hasAnyDom = Boolean(
            _everSawDockedMainPanel ||
            document.getElementById('extensions_settings')?.children.length ||
            document.getElementById('extensions_settings2')?.children.length ||
            _collectCandidatePluginNodes().some((n) => {{
              const r = n.getBoundingClientRect();
              return r.width > 160 && r.height > 90;
            }})
          );
          if (IS_DOCKED_MODE && reopenCard && !hasAnyDom) {{
            const tEl = document.getElementById('moyu_reopen_title');
            const dEl = document.getElementById('moyu_reopen_desc');
            if (tEl) tEl.textContent = (INITIAL.pluginName || '插件') + ' 已加载就绪';
            if (dEl) dEl.textContent = '该插件未自动弹出独立面板，可点击下方按钮尝试展开或放大弹窗查看';
            reopenCard.style.display = 'block';
          }}
        }}
      }}, 3500);
      setTimeout(() => flushMergedSettingsAndDirectives('init_sync', '已自动同步扩展初始配置'), 750);
      setTimeout(() => flushMergedSettingsAndDirectives('init_sync', '已自动同步扩展初始配置'), 2200);
    }});
  }})();
  </script>
  {js_tag}
</body>
</html>"""


_VIRTUAL_SCRIPT_JS = """const rt = window.__MOYU_ST_RUNTIME__;
export const eventSource = rt.eventSource;
export const event_types = rt.event_types;
export const saveSettingsDebounced = rt.saveSettingsDebounced;
export const saveSettings = rt.saveSettingsDebounced;
export const extension_prompts = rt.extension_prompts;
export const extension_prompt_types = { NONE: -1, IN_PROMPT: 0, IN_CHAT: 1, BEFORE_PROMPT: 2 };
export const extension_prompt_roles = { SYSTEM: 0, USER: 1, ASSISTANT: 2 };
export const setExtensionPrompt = rt.stContext.setExtensionPrompt;
export const getRequestHeaders = rt.stContext.getRequestHeaders;
export const substituteParams = rt.stContext.substituteParams;
export const substituteParamsExtended = rt.stContext.substituteParams;
export const chat = rt.stContext.chat;
export const characters = rt.stContext.characters;
export const this_chid = rt.stContext.characterId;
export const name1 = rt.stContext.name1;
export const name2 = rt.stContext.name2;
export const chat_metadata = rt.stContext.chatMetadata;
export const main_api = 'openai';
export const online_status = 'online';
export const max_context = Number(rt.INITIAL?.maxContext || 128000);
export const amount_gen = 2048;
export const is_send_press = false;
export const streamingProcessor = null;
export const system_message_types = { GENERIC: 'generic', NARRATOR: 'narrator' };
export const getCurrentChatId = rt.stContext.getCurrentChatId;
export const reloadCurrentChat = (...args) => rt.stContext.reloadCurrentChat(...args);
export const saveChatConditional = (...args) => rt.stContext.saveChatConditional(...args);
export const saveChatDebounced = (...args) => rt.stContext.saveChatDebounced(...args);
export const saveChat = (...args) => rt.stContext.saveChat(...args);
export const saveMetadata = (...args) => rt.stContext.saveMetadata(...args);
export const saveMetadataDebounced = (...args) => rt.stContext.saveMetadataDebounced(...args);
export const addOneMessage = () => {};
export const updateMessageBlock = () => {};
export const printMessages = async () => {};
export const messageFormatting = (s) => String(s || '');
export const sendMessageAsUser = async (text) => rt.stContext.executeSlashCommandsWithOptions('/send ' + String(text || ''));
export const Generate = async () => {};
export const generateQuietPrompt = (...args) => rt.stContext.generateQuietPrompt(...args);
export const generateRaw = (...args) => rt.stContext.generateRaw(...args);
export const ConnectionManagerRequestService = rt.stContext.ConnectionManagerRequestService;
export const callPopup = rt.stContext.callGenericPopup;
export const getSlideToggleOptions = () => ({ duration: 150 });
export const setActiveCharacter = () => {};
export const setActiveGroup = () => {};
export const getStatus = () => rt.stContext.onlineStatus || 'online';
export const getThumbnailUrl = (_type, file) => String(file || '');
export const getCharacterCardFields = () => {
  const ch = (rt.stContext.characters && rt.stContext.characters[0]) || {};
  return {
    description: ch.description || '',
    personality: ch.personality || '',
    scenario: ch.scenario || '',
    persona: '',
    mesExamples: ch.mes_example || '',
    system: '',
    jailbreak: '',
    version: '1.0',
  };
};
export const getChatTranscript = () => (rt.stContext.chat || []).map(m => `${m.name || ''}: ${m.mes || ''}`).join('\\n');
export const appendMediaToMessage = () => {};
export const hideChatMessageRange = async (start, end, unhide = false) => rt.stContext.hideChatMessageRange(start, end, unhide);
export const unhideChatMessageRange = async (start, end) => rt.stContext.hideChatMessageRange(start, end, true);
export const is_group_generating = false;
export const selected_group = null;
export const token = '';
export default rt.stContext;
"""

_VIRTUAL_TOKENIZERS_JS = """function _estimateTokens(text) {
  const raw = String(text || '');
  if (!raw) return 0;
  const cjk = (raw.match(/[\\u4e00-\\u9fff\\u3040-\\u30ff\\uac00-\\ud7af]/g) || []).length;
  const other = Math.max(0, raw.length - cjk);
  return Math.max(1, Math.ceil(cjk * 0.72 + other / 3.8));
}
export const tokenizers = { NONE: 0, GPT3: 1, CLASSIC: 2, LLAMA: 3, NERD: 4, NERD2: 5, BEST_MATCH: 99 };
export const getTokenCount = (str) => _estimateTokens(str);
export const getTokenCountAsync = async (str) => _estimateTokens(str);
export const countTokens = (str) => _estimateTokens(str);
export const encode = (str) => new Array(_estimateTokens(str)).fill(0);
export const decode = () => '';
export default { tokenizers, getTokenCount, getTokenCountAsync, countTokens, encode, decode };
"""

_VIRTUAL_EXTENSIONS_JS = """const rt = window.__MOYU_ST_RUNTIME__;
export const extension_settings = rt.extension_settings;
export const extensionTypes = { SYSTEM: 'system', GLOBAL: 'global', LOCAL: 'local' };
export const extension_types = extensionTypes;
export const getContext = () => rt.stContext;
export const renderExtensionTemplateAsync = rt.stContext.renderExtensionTemplateAsync;
export const renderExtensionTemplate = rt.stContext.renderExtensionTemplateAsync;
export const saveMetadataDebounced = (...args) => rt.stContext.saveMetadataDebounced(...args);
export const saveMetadata = (...args) => rt.stContext.saveMetadata(...args);
export const ConnectionManagerRequestService = rt.stContext.ConnectionManagerRequestService;
export const writeExtensionField = async () => {};
export const loadExtensionSettings = async () => rt.extension_settings;
export const getExtensionDirectory = (name) => 'scripts/extensions/third-party/' + String(name || '');
export const extensionNames = [];
export const modules = [];
export const getApiUrl = () => '';
export const doExtrasFetch = async () => ({ ok: false });
export const enableExtension = async () => {};
export const disableExtension = async () => {};
export const updateExtensionStatus = () => {};
export class ModuleWorkerWrapper {
  constructor(fn) { this.fn = fn; }
  async update(...args) { return this.fn ? await this.fn(...args) : undefined; }
}
export default { extension_settings, extensionTypes, getContext, renderExtensionTemplateAsync };
"""

_VIRTUAL_OPENAI_JS = """const rt = window.__MOYU_ST_RUNTIME__;
export const oai_settings = rt.oai_settings;
export const openai_settings = [rt.oai_settings];
export const chat_completion_sources = {
  OPENAI: 'openai', CLAUDE: 'claude', OPENROUTER: 'openrouter',
  MAKERSUITE: 'makersuite', VERTEXAI: 'vertexai', CUSTOM: 'custom', DEEPSEEK: 'deepseek',
};
export const openai_setting_names = {};
export const getChatCompletionModel = () => rt.oai_settings.openai_model;
export const promptManager = {
  getPromptCollection: () => rt.oai_settings.prompts || [],
  render: () => {},
};
export const getPromptManager = () => promptManager;
export class PromptManager {}
export const setupChatCompletionConfirmations = () => {};
export const oai_preset_requires_key = false;
"""

_VIRTUAL_PRESET_MANAGER_JS = """const rt = window.__MOYU_ST_RUNTIME__;
export const getPresetManager = () => rt.presetManagerShim;
export class PresetManager {
  constructor() { Object.assign(this, rt.presetManagerShim); }
}
export default getPresetManager;
"""

_VIRTUAL_POPUP_JS = """const rt = window.__MOYU_ST_RUNTIME__;
export const POPUP_TYPE = { TEXT: 1, CONFIRM: 2, INPUT: 3, DISPLAY: 4 };
export const POPUP_RESULT = { AFFIRMATIVE: 1, NEGATIVE: 0, CANCELLED: null };
export const callGenericPopup = rt.stContext.callGenericPopup;
export class Popup {
  constructor(content, type, inputValue = '', options = {}) {
    this.content = content; this.type = type; this.inputValue = inputValue; this.options = options;
  }
  async show() { return await callGenericPopup(this.content, this.type); }
}
"""

_VIRTUAL_UTILS_JS = """export function debounce(fn, wait = 250) {
  let t; return (...args) => { clearTimeout(t); t = setTimeout(() => fn(...args), wait); };
}
export function throttle(fn, wait = 250) {
  let last = 0; return (...args) => { const now = Date.now(); if (now - last >= wait) { last = now; return fn(...args); } };
}
export const delay = (ms) => new Promise(r => setTimeout(r, ms));
export const uuidv4 = () => (crypto.randomUUID ? crypto.randomUUID() : String(Date.now()) + Math.random().toString(16).slice(2));
export const escapeHtml = (s) => String(s || '').replace(/[&<>"']/g, m => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[m]));
export const escapeRegex = (s) => String(s || '').replace(/[.*+?^${}()|[\\]\\\\]/g, '\\\\$&');
export const isTrueBoolean = (v) => v === true || String(v).toLowerCase() === 'true';
export const equalsIgnoreCaseAndAccents = (a, b) => String(a || '').toLowerCase() === String(b || '').toLowerCase();
export const getStringHash = (s) => { let h = 0; for (const c of String(s || '')) h = ((h << 5) - h + c.charCodeAt(0)) | 0; return h; };
export const copyText = async (t) => { try { await navigator.clipboard.writeText(String(t || '')); } catch (_) {} };
export const onlyUnique = (v, i, a) => a.indexOf(v) === i;
export const isMobile = () => window.innerWidth <= 768;
export const resetScrollHeight = () => {};
export const getSortableDelay = () => 150;
export const flashHighlight = () => {};
export const waitUntilCondition = async (cond, timeout = 3000, step = 50) => {
  const start = Date.now();
  while (Date.now() - start < timeout) { if (cond()) return true; await delay(step); }
  return false;
};
export const download = (content, fileName, contentType = 'application/json') => {
  try {
    const blob = new Blob([content], { type: contentType });
    const a = document.createElement('a');
    a.href = URL.createObjectURL(blob);
    a.download = fileName || 'export.json';
    a.click();
    setTimeout(() => URL.revokeObjectURL(a.href), 2000);
  } catch (_) {}
};
export const getFileText = (file) => new Promise((res, rej) => {
  const r = new FileReader(); r.onload = () => res(String(r.result || '')); r.onerror = rej; r.readAsText(file);
});
export const parseJsonFile = async (file) => JSON.parse(await getFileText(file));
export const getBase64Async = (file) => new Promise((res, rej) => {
  const r = new FileReader(); r.onload = () => res(String(r.result || '')); r.onerror = rej; r.readAsDataURL(file);
});
export const timestampToMoment = (ts) => ({ format: () => new Date(ts || Date.now()).toLocaleString() });
export const extractAllWords = (s) => String(s || '').split(/\\s+/).filter(Boolean);
export const trimToEndSentence = (s) => String(s || '');
export const trimToStartSentence = (s) => String(s || '');
export const getCharaFilename = () => '';
"""

_VIRTUAL_MACROS_JS = """const rt = window.__MOYU_ST_RUNTIME__;
export const MacrosParser = {
  registerMacro: rt.stContext.registerMacro,
  unregisterMacro: () => {},
};
export default MacrosParser;
"""

_VIRTUAL_SLASH_COMMANDS_JS = """const rt = window.__MOYU_ST_RUNTIME__;
export const ARGUMENT_TYPE = { STRING: 'string', NUMBER: 'number', BOOLEAN: 'boolean', LIST: 'list' };
export class SlashCommandArgument { static fromProps(p) { return p || {}; } }
export class SlashCommandNamedArgument { static fromProps(p) { return p || {}; } }
export class SlashCommandEnumValue { constructor(v, d) { this.value = v; this.description = d; } }
export class SlashCommand {
  static fromProps(p) { return p || {}; }
}
export const SlashCommandParser = {
  addCommandObject(cmd) {
    if (cmd && cmd.name) {
      rt.stContext.registerSlashCommand(cmd.name, cmd.callback, cmd.aliases, cmd.helpString || cmd.returns);
    }
  },
};
export const registerSlashCommand = rt.stContext.registerSlashCommand;
export const executeSlashCommands = rt.stContext.executeSlashCommandsWithOptions;
export const executeSlashCommandsWithOptions = rt.stContext.executeSlashCommandsWithOptions;
"""

_VIRTUAL_WORLD_INFO_JS = """const th = window.TavernHelper;
export const world_info = {};
export const world_names = th ? th.getWorldbookNames() : [];
export const selected_world_info = th ? [th.getCharWorldbookNames()?.primary, ...(th.getCharWorldbookNames()?.additional || [])].filter(Boolean) : [];
export const world_info_logic = { AND_ANY: 0, NOT_ALL: 1, NOT_ANY: 2, AND_ALL: 3 };
export const world_info_position = { before: 0, after: 1, ANTop: 2, ANBottom: 3, atDepth: 4 };
export const loadWorldInfo = async (name) => {
  const target = String(name || selected_world_info[0] || world_names[0] || '').trim();
  if (!target) return { entries: {} };
  const charId = String(window.__MOYU_ST_RUNTIME__?.INITIAL?.characterId || '');
  const charPart = charId ? ('&characterId=' + encodeURIComponent(charId)) : '';
  const r = await fetch('./worldbooks/by-name?name=' + encodeURIComponent(target) + charPart);
  if (!r.ok) return { entries: {} };
  const d = await r.json().catch(() => ({}));
  return { entries: d?.stEntries || {} };
};
export const saveWorldInfo = async (name, data) => {
  const target = String(name || '').trim();
  if (!target || !data) return false;
  const r = await fetch('./worldbooks/by-name', {
    method: 'PUT',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ name: target, stEntries: data.entries || data }),
  });
  return r.ok;
};
export const getWorldInfoPrompt = async () => ({ worldInfoBefore: '', worldInfoAfter: '' });
export const createNewWorldInfo = async (name) => th ? await th.createWorldbook(name, []) : false;
export default world_info;
"""

_VIRTUAL_REGEX_ENGINE_JS = """const th = window.TavernHelper;
export const regex_placement = { MD_DISPLAY: 0, USER_INPUT: 1, AI_OUTPUT: 2, SLASH_COMMAND: 3, WORLD_INFO: 5, REASONING: 6 };
export const getRegexedString = (s, placement = 2, opts = {}) =>
  th ? th.formatAsTavernRegexedString(s, placement, opts) : String(s || '');
export const runRegexScript = (script, text) => {
  if (!script || script.disabled || !script.findRegex) return String(text || '');
  let pat = String(script.findRegex).trim();
  let flags = 'g';
  if (pat.startsWith('/') && pat.lastIndexOf('/') > 0) {
    const idx = pat.lastIndexOf('/');
    flags = pat.slice(idx + 1) || 'g';
    pat = pat.slice(1, idx);
  }
  try {
    return String(text || '').replace(new RegExp(pat, flags), String(script.replaceString || ''));
  } catch (_) {
    return String(text || '');
  }
};
export default { regex_placement, getRegexedString, runRegexScript };
"""

_VIRTUAL_I18N_JS = """export const t = (strings, ...vals) => {
  if (typeof strings === 'string') return strings;
  return Array.isArray(strings) ? strings.reduce((acc, s, i) => acc + s + (vals[i] ?? ''), '') : '';
};
export const translate = (s) => String(s || '');
export const getCurrentLocale = () => 'zh-CN';
export default { t, translate, getCurrentLocale };
"""

_VIRTUAL_VARIABLES_JS = """const _local = {}; const _global = {};
export const variables = _local;
export const getLocalVariable = (k) => _local[k];
export const setLocalVariable = (k, v) => { _local[k] = v; };
export const getGlobalVariable = (k) => _global[k];
export const setGlobalVariable = (k, v) => { _global[k] = v; };
export default _local;
"""

_VIRTUAL_CONNECTION_MANAGER_JS = """const rt = window.__MOYU_ST_RUNTIME__;
export const ConnectionManagerRequestService = rt.stContext.ConnectionManagerRequestService;
export const generateRaw = (...args) => rt.stContext.generateRaw(...args);
export const generateQuietPrompt = (...args) => rt.stContext.generateQuietPrompt(...args);
export default { ConnectionManagerRequestService, generateRaw, generateQuietPrompt };
"""

_VIRTUAL_EMPTY_JS = (
    "export default {};\n"
    "export const power_user = { theme: 'dark', fast_ui_mode: false };\n"
    "export const applyPowerUserSettings = () => {};\n"
    "export const context = {};\n"
    "export const instruct = {};\n"
    "export const sysprompt = {};\n"
    "export const world_info = {};\n"
    "export const textgenerationwebui_settings = {};\n"
    "export const renderTemplateAsync = async () => '';\n"
    "export const renderTemplate = () => '';\n"
    "export const getRegexedString = (s) => String(s || '');\n"
    "export const regex_placement = { MD_DISPLAY: 0, USER_INPUT: 1, AI_OUTPUT: 2, SLASH_COMMAND: 3, WORLD_INFO: 5, REASONING: 6 };\n"
)


@router.get("/sandbox/{plugin_id}/lib/{lib_path:path}")
def serve_sandbox_virtual_lib(
    plugin_id: str,
    lib_path: str,
    stoken: Optional[str] = Query(default=None),
    x_plugin_sandbox_token: Optional[str] = Header(default=None, alias="X-Plugin-Sandbox-Token"),
    moyu_plg_stoken: Optional[str] = Cookie(default=None, alias=_SANDBOX_COOKIE_NAME),
    db: Session = Depends(get_db),
):
    """兼容插件按相对路径导入 ../../../../lib/lodash.min.js 或 purify.min.js。"""
    _require_sandbox_plugin(
        db,
        plugin_id,
        stoken_query=stoken,
        stoken_header=x_plugin_sandbox_token,
        stoken_cookie=moyu_plg_stoken,
    )
    low = (lib_path or "").lower()
    if "lodash" in low:
        return Response(
            content="const _l = window._ || {}; export default _l; export const debounce = _l.debounce; export const throttle = _l.throttle; export const cloneDeep = _l.cloneDeep; export const merge = _l.merge; export const isEqual = _l.isEqual; export const get = _l.get; export const set = _l.set;\n",
            media_type="application/javascript; charset=utf-8",
            headers={"Cache-Control": "no-store"},
        )
    if "purify" in low:
        return Response(
            content="const DP = window.DOMPurify || { sanitize: (h) => String(h || '') }; export default DP; export const sanitize = DP.sanitize;\n",
            media_type="application/javascript; charset=utf-8",
            headers={"Cache-Control": "no-store"},
        )
    if "marked" in low:
        return Response(
            content="const mk = window.marked || { parse: (s) => String(s || ''), parseInline: (s) => String(s || ''), setOptions: () => {} }; export default mk; export const marked = mk; export const parse = mk.parse;\n",
            media_type="application/javascript; charset=utf-8",
            headers={"Cache-Control": "no-store"},
        )
    if "jquery" in low:
        return Response(
            content="const jq = window.jQuery || window.$; export default jq; export const jQuery = jq;\n",
            media_type="application/javascript; charset=utf-8",
            headers={"Cache-Control": "no-store"},
        )
    if "yaml" in low:
        return Response(
            content="const y = window.jsyaml || window.YAML || { load: (s) => { try { return JSON.parse(s); } catch (_) { return {}; } }, dump: (o) => JSON.stringify(o, null, 2) }; export default y; export const load = y.load; export const dump = y.dump; export const parse = y.load; export const stringify = y.dump;\n",
            media_type="application/javascript; charset=utf-8",
            headers={"Cache-Control": "no-store"},
        )
    if "fuse" in low:
        return Response(
            content="export default class Fuse { constructor(list = []) { this._list = Array.isArray(list) ? list : []; } search(q) { const s = String(q || '').toLowerCase(); return this._list.filter(x => JSON.stringify(x).toLowerCase().includes(s)).map((item, refIndex) => ({ item, refIndex, score: 0 })); } }\n",
            media_type="application/javascript; charset=utf-8",
            headers={"Cache-Control": "no-store"},
        )
    if "moment" in low:
        return Response(
            content="const m = (d) => ({ format: () => new Date(d || Date.now()).toLocaleString(), valueOf: () => new Date(d || Date.now()).getTime(), toISOString: () => new Date(d || Date.now()).toISOString() }); export default m;\n",
            media_type="application/javascript; charset=utf-8",
            headers={"Cache-Control": "no-store"},
        )
    return Response(
        content="export default {};\n",
        media_type="application/javascript; charset=utf-8",
        headers={"Cache-Control": "no-store"},
    )


@router.get("/sandbox/{plugin_id}/presets")
def sandbox_list_presets(
    plugin_id: str,
    stoken: Optional[str] = Query(default=None),
    x_plugin_sandbox_token: Optional[str] = Header(default=None, alias="X-Plugin-Sandbox-Token"),
    moyu_plg_stoken: Optional[str] = Cookie(default=None, alias=_SANDBOX_COOKIE_NAME),
    db: Session = Depends(get_db),
):
    plugin, user, _ = _require_sandbox_plugin(
        db,
        plugin_id,
        stoken_query=stoken,
        stoken_header=x_plugin_sandbox_token,
        stoken_cookie=moyu_plg_stoken,
    )
    payload = _build_sandbox_state_payload(db, plugin, user)
    return {"presets": payload["presets"], "activePresetId": payload["activePresetId"]}


@router.get("/sandbox/{plugin_id}/presets/{preset_id}")
def sandbox_get_preset(
    plugin_id: str,
    preset_id: str,
    stoken: Optional[str] = Query(default=None),
    x_plugin_sandbox_token: Optional[str] = Header(default=None, alias="X-Plugin-Sandbox-Token"),
    moyu_plg_stoken: Optional[str] = Cookie(default=None, alias=_SANDBOX_COOKIE_NAME),
    db: Session = Depends(get_db),
):
    _, user, _ = _require_sandbox_plugin(
        db,
        plugin_id,
        stoken_query=stoken,
        stoken_header=x_plugin_sandbox_token,
        stoken_cookie=moyu_plg_stoken,
    )
    entity = db.get(PromptPreset, preset_id)
    if entity is None or (not entity.is_official and entity.owner_id != user.id):
        raise HTTPException(status_code=404, detail="预设不存在")
    return {"preset": _serialize_preset_for_sandbox(entity, include_prompts=True)}


@router.post("/sandbox/{plugin_id}/presets")
def sandbox_create_preset(
    plugin_id: str,
    req: SandboxPresetCreateRequest,
    stoken: Optional[str] = Query(default=None),
    x_plugin_sandbox_token: Optional[str] = Header(default=None, alias="X-Plugin-Sandbox-Token"),
    moyu_plg_stoken: Optional[str] = Cookie(default=None, alias=_SANDBOX_COOKIE_NAME),
    db: Session = Depends(get_db),
):
    plugin, user, _ = _require_sandbox_plugin(
        db,
        plugin_id,
        stoken_query=stoken,
        stoken_header=x_plugin_sandbox_token,
        stoken_cookie=moyu_plg_stoken,
    )
    merged_samp = dict(req.sampling or req.settings or {})
    if isinstance(req.extensions, dict) and isinstance(req.extensions.get("regex_scripts"), list):
        merged_samp["regex_scripts"] = req.extensions["regex_scripts"]
    prompts_norm = (
        normalize_sandbox_st_prompts(req.prompts, prompt_order=req.prompt_order)
        if req.prompts is not None
        else normalize_prompts([])
    )
    created = PromptPreset(
        owner_id=user.id,
        name=req.name.strip()[:100],
        description=(req.description or "").strip()[:400],
        sampling_json=json.dumps(normalize_sampling(merged_samp), ensure_ascii=False),
        prompts_json=json.dumps(prompts_norm, ensure_ascii=False),
        is_official=False,
    )
    db.add(created)
    plugin.logs_json = append_plugin_log_entry(
        plugin.logs_json,
        stage="preset_sync",
        message=f"沙盒脚本新建预设「{created.name}」",
    )
    db.commit()
    db.refresh(created)
    return {"preset": _serialize_preset_for_sandbox(created)}


@router.put("/sandbox/{plugin_id}/presets/{preset_id}")
def sandbox_update_preset(
    plugin_id: str,
    preset_id: str,
    req: SandboxPresetUpdateRequest,
    stoken: Optional[str] = Query(default=None),
    x_plugin_sandbox_token: Optional[str] = Header(default=None, alias="X-Plugin-Sandbox-Token"),
    moyu_plg_stoken: Optional[str] = Cookie(default=None, alias=_SANDBOX_COOKIE_NAME),
    db: Session = Depends(get_db),
):
    """允许沙盒内预设类插件（如泉此方 / Izumi）安全读写当前用户自己的预设（官方预设自动克隆副本）。"""
    plugin, user, _ = _require_sandbox_plugin(
        db,
        plugin_id,
        stoken_query=stoken,
        stoken_header=x_plugin_sandbox_token,
        stoken_cookie=moyu_plg_stoken,
    )
    entity = db.get(PromptPreset, preset_id)
    if entity is None or (not entity.is_official and entity.owner_id != user.id):
        raise HTTPException(status_code=404, detail="预设不存在")

    incoming_samp = req.sampling if req.sampling is not None else req.settings
    ext_regex = (
        req.extensions.get("regex_scripts")
        if isinstance(req.extensions, dict) and isinstance(req.extensions.get("regex_scripts"), list)
        else None
    )

    cloned_from_official = False
    if entity.is_official:
        cloned_from_official = True
        base_samp = (
            dict(incoming_samp)
            if incoming_samp is not None
            else dict(normalize_sampling(json.loads(entity.sampling_json or "{}")))
        )
        if ext_regex is not None:
            base_samp["regex_scripts"] = ext_regex
        norm_cloned_samp = normalize_sampling(base_samp)
        target = PromptPreset(
            owner_id=user.id,
            name=(req.name or f"{entity.name}（插件微调）").strip()[:100],
            description=entity.description or "",
            sampling_json=json.dumps(norm_cloned_samp, ensure_ascii=False),
            prompts_json=json.dumps(
                normalize_sandbox_st_prompts(req.prompts, prompt_order=req.prompt_order)
                if req.prompts
                else normalize_prompts(json.loads(entity.prompts_json or "[]")),
                ensure_ascii=False,
            ),
            is_official=False,
        )
        db.add(target)
        db.flush()
        # 自动将当前会话切换到新克隆的插件微调副本，确保用户在插件中修改官方预设立即生效
        char_id = (req.characterId or "").strip()
        if char_id:
            sess = db.scalar(
                select(ChatSession).where(
                    ChatSession.user_id == user.id,
                    ChatSession.character_id == char_id,
                )
            )
            if sess is not None:
                sess.preset_id = target.id
                if incoming_samp is not None and incoming_samp.get("temperature") is not None:
                    sess.temperature = float(norm_cloned_samp.get("temperature", sess.temperature))
    else:
        target = entity
        if req.name and req.name.strip():
            target.name = req.name.strip()[:100]
        if incoming_samp is not None or ext_regex is not None:
            try:
                old_samp = json.loads(target.sampling_json or "{}")
                if not isinstance(old_samp, dict):
                    old_samp = {}
            except Exception:
                old_samp = {}
            old_temp = normalize_sampling(old_samp).get("temperature", 0.85)
            new_samp = dict(incoming_samp) if incoming_samp is not None else dict(old_samp)
            if ext_regex is not None:
                new_samp["regex_scripts"] = ext_regex
            elif "regex_scripts" not in new_samp and old_samp.get("regex_scripts"):
                new_samp["regex_scripts"] = old_samp["regex_scripts"]
            norm_new_samp = normalize_sampling(new_samp)
            target.sampling_json = json.dumps(norm_new_samp, ensure_ascii=False)
            new_temp = norm_new_samp.get("temperature", 0.85)
            char_id = (req.characterId or "").strip()
            if char_id and abs(float(new_temp) - float(old_temp)) >= 1e-4:
                sess = db.scalar(
                    select(ChatSession).where(
                        ChatSession.user_id == user.id,
                        ChatSession.character_id == char_id,
                    )
                )
                if sess is not None and abs(float(sess.temperature) - float(old_temp)) < 0.015:
                    sess.temperature = float(new_temp)
        if req.prompts:
            target.prompts_json = json.dumps(
                normalize_sandbox_st_prompts(req.prompts, prompt_order=req.prompt_order),
                ensure_ascii=False,
            )
        target.updated_at = datetime.now(timezone.utc)

    plugin.logs_json = append_plugin_log_entry(
        plugin.logs_json,
        stage="preset_sync",
        message=f"沙盒脚本已同步预设「{target.name}」",
    )
    db.commit()
    db.refresh(target)
    return {
        "preset": _serialize_preset_for_sandbox(target),
        "clonedFromOfficial": cloned_from_official,
        "replacedPresetId": entity.id if cloned_from_official else None,
    }


@router.delete("/sandbox/{plugin_id}/presets/{preset_id}")
def sandbox_delete_preset(
    plugin_id: str,
    preset_id: str,
    stoken: Optional[str] = Query(default=None),
    x_plugin_sandbox_token: Optional[str] = Header(default=None, alias="X-Plugin-Sandbox-Token"),
    moyu_plg_stoken: Optional[str] = Cookie(default=None, alias=_SANDBOX_COOKIE_NAME),
    db: Session = Depends(get_db),
):
    plugin, user, _ = _require_sandbox_plugin(
        db,
        plugin_id,
        stoken_query=stoken,
        stoken_header=x_plugin_sandbox_token,
        stoken_cookie=moyu_plg_stoken,
    )
    entity = db.get(PromptPreset, preset_id)
    if entity is None or entity.is_official or entity.owner_id != user.id:
        raise HTTPException(status_code=404, detail="预设不存在或为官方预设不可删除")
    name = entity.name
    db.delete(entity)
    plugin.logs_json = append_plugin_log_entry(
        plugin.logs_json,
        stage="preset_sync",
        message=f"沙盒脚本删除用户预设「{name}」",
    )
    db.commit()
    return {"ok": True, "deletedId": preset_id}


@router.post("/sandbox/{plugin_id}/presets/{preset_id}/select")
def sandbox_select_preset(
    plugin_id: str,
    preset_id: str,
    req: SandboxPresetSelectRequest,
    stoken: Optional[str] = Query(default=None),
    x_plugin_sandbox_token: Optional[str] = Header(default=None, alias="X-Plugin-Sandbox-Token"),
    moyu_plg_stoken: Optional[str] = Cookie(default=None, alias=_SANDBOX_COOKIE_NAME),
    db: Session = Depends(get_db),
):
    plugin, user, _ = _require_sandbox_plugin(
        db,
        plugin_id,
        stoken_query=stoken,
        stoken_header=x_plugin_sandbox_token,
        stoken_cookie=moyu_plg_stoken,
    )
    entity = db.get(PromptPreset, preset_id)
    if entity is None or (not entity.is_official and entity.owner_id != user.id):
        raise HTTPException(status_code=404, detail="预设不存在")
    if req.characterId.strip():
        sess = db.scalar(
            select(ChatSession).where(
                ChatSession.user_id == user.id,
                ChatSession.character_id == req.characterId.strip(),
            )
        )
        if sess is not None:
            sess.preset_id = entity.id
            try:
                p_samp = normalize_sampling(json.loads(entity.sampling_json or "{}"))
                sess.temperature = float(p_samp.get("temperature", sess.temperature))
            except Exception:
                pass
    plugin.logs_json = append_plugin_log_entry(
        plugin.logs_json,
        stage="preset_sync",
        message=f"沙盒脚本切换当前预设为「{entity.name}」",
    )
    db.commit()
    return {"ok": True, "presetId": entity.id, "name": entity.name}


@router.get("/sandbox/{plugin_id}/worldbooks")
def sandbox_list_worldbooks(
    plugin_id: str,
    characterId: str = Query(default=""),
    stoken: Optional[str] = Query(default=None),
    x_plugin_sandbox_token: Optional[str] = Header(default=None, alias="X-Plugin-Sandbox-Token"),
    moyu_plg_stoken: Optional[str] = Cookie(default=None, alias=_SANDBOX_COOKIE_NAME),
    db: Session = Depends(get_db),
):
    _, user, _ = _require_sandbox_plugin(
        db,
        plugin_id,
        stoken_query=stoken,
        stoken_header=x_plugin_sandbox_token,
        stoken_cookie=moyu_plg_stoken,
    )
    wbs = _list_accessible_user_worldbooks(db, user)
    bound_ids: set[str] = set()
    if characterId.strip():
        sess = db.scalar(
            select(ChatSession).where(
                ChatSession.user_id == user.id,
                ChatSession.character_id == characterId.strip(),
            )
        )
        if sess is not None:
            try:
                for b in json.loads(sess.bound_worldbooks_json or "[]"):
                    if isinstance(b, dict) and b.get("enabled", True) is not False and b.get("worldbookId"):
                        bound_ids.add(str(b["worldbookId"]))
            except Exception:
                pass
    items_out = [
        {
            "id": wb.id,
            "name": wb.title,
            "isOwner": wb.creator_id == user.id,
            "bound": wb.id in bound_ids,
        }
        for wb in wbs
    ]
    native_bundle = load_session_native_memory_bundle(db, user, character_id=characterId.strip())
    if native_bundle.get("hasData") and native_bundle.get("worldbookName"):
        items_out.append(
            {
                "id": f"moyu_native_memory_{native_bundle.get('characterId') or 'active'}",
                "name": native_bundle["worldbookName"],
                "isOwner": True,
                "bound": True,
                "readOnly": True,
                "isVirtualMemoryVault": True,
                "entryCount": int(native_bundle.get("totalEntries") or 0),
            }
        )
    return {"worldbooks": items_out}


@router.get("/sandbox/{plugin_id}/worldbooks/by-name")
def sandbox_get_worldbook_by_name(
    plugin_id: str,
    name: str = Query(min_length=1, max_length=160),
    characterId: str = Query(default=""),
    stoken: Optional[str] = Query(default=None),
    x_plugin_sandbox_token: Optional[str] = Header(default=None, alias="X-Plugin-Sandbox-Token"),
    moyu_plg_stoken: Optional[str] = Cookie(default=None, alias=_SANDBOX_COOKIE_NAME),
    db: Session = Depends(get_db),
):
    _, user, _ = _require_sandbox_plugin(
        db,
        plugin_id,
        stoken_query=stoken,
        stoken_header=x_plugin_sandbox_token,
        stoken_cookie=moyu_plg_stoken,
    )
    target = name.strip()
    if is_native_memory_worldbook_name(target):
        bundle = load_session_native_memory_bundle(
            db,
            user,
            character_id=characterId.strip(),
            virtual_wb_name_hint=target,
        )
        th_entries, st_entries = build_native_memory_virtual_worldbook(bundle)
        return {
            "id": f"moyu_native_memory_{bundle.get('characterId') or 'active'}",
            "name": bundle.get("worldbookName") or target,
            "readOnly": True,
            "isVirtualMemoryVault": True,
            "totalMemoryEntries": int(bundle.get("totalEntries") or 0),
            "entries": th_entries,
            "stEntries": st_entries,
        }
    wbs = _list_accessible_user_worldbooks(db, user)
    found = next((w for w in wbs if w.title.strip() == target), None)
    if found is None:
        found = next((w for w in wbs if w.title.strip().lower() == target.lower()), None)
    if found is None:
        raise HTTPException(status_code=404, detail="未找到指定世界书")
    th_entries, st_entries = _worldbook_entries_to_sandbox_formats(found.entries_json)
    return {
        "id": found.id,
        "name": found.title,
        "entries": th_entries,
        "stEntries": st_entries,
    }


@router.put("/sandbox/{plugin_id}/worldbooks/by-name")
def sandbox_put_worldbook_by_name(
    plugin_id: str,
    req: SandboxWorldbookWriteRequest,
    stoken: Optional[str] = Query(default=None),
    x_plugin_sandbox_token: Optional[str] = Header(default=None, alias="X-Plugin-Sandbox-Token"),
    moyu_plg_stoken: Optional[str] = Cookie(default=None, alias=_SANDBOX_COOKIE_NAME),
    db: Session = Depends(get_db),
):
    plugin, user, _ = _require_sandbox_plugin(
        db,
        plugin_id,
        stoken_query=stoken,
        stoken_header=x_plugin_sandbox_token,
        stoken_cookie=moyu_plg_stoken,
    )
    target_name = req.name.strip()[:160]
    if is_native_memory_worldbook_name(target_name):
        # 虚拟原生记忆库为实时镜像视图，拒绝覆盖并温和返回最新内容
        bundle = load_session_native_memory_bundle(db, user, virtual_wb_name_hint=target_name)
        th_entries, st_entries = build_native_memory_virtual_worldbook(bundle)
        return {
            "ok": True,
            "readOnly": True,
            "id": f"moyu_native_memory_{bundle.get('characterId') or 'active'}",
            "name": bundle.get("worldbookName") or target_name,
            "entries": th_entries,
            "stEntries": st_entries,
        }
    internal_entries = _sandbox_worldbook_entries_to_internal(req.entries, req.stEntries)
    wbs = _list_accessible_user_worldbooks(db, user)
    owned_match = next(
        (w for w in wbs if w.creator_id == user.id and w.title.strip() == target_name),
        None,
    )
    if owned_match is not None:
        owned_match.entries_json = json.dumps(internal_entries, ensure_ascii=False)
        wb_target = owned_match
    else:
        wb_target = WorldbookPackage(
            creator_id=user.id,
            title=target_name,
            author_name=user.nickname or "插件创建",
            summary="由第三方插件沙盒同步的世界书",
            entries_json=json.dumps(internal_entries, ensure_ascii=False),
            is_official=False,
            is_published=False,
            is_private=True,
        )
        db.add(wb_target)
        db.flush()
        db.add(UserWorldbookDownload(user_id=user.id, worldbook_id=wb_target.id))

    plugin.logs_json = append_plugin_log_entry(
        plugin.logs_json,
        stage="worldbook_sync",
        message=f"沙盒脚本已写入世界书「{wb_target.title}」（{len(internal_entries)} 词条）",
    )
    db.commit()
    db.refresh(wb_target)
    th_entries, st_entries = _worldbook_entries_to_sandbox_formats(wb_target.entries_json)
    return {
        "ok": True,
        "id": wb_target.id,
        "name": wb_target.title,
        "entries": th_entries,
        "stEntries": st_entries,
    }


@router.post("/sandbox/{plugin_id}/worldbooks")
def sandbox_create_worldbook(
    plugin_id: str,
    req: SandboxWorldbookWriteRequest,
    stoken: Optional[str] = Query(default=None),
    x_plugin_sandbox_token: Optional[str] = Header(default=None, alias="X-Plugin-Sandbox-Token"),
    moyu_plg_stoken: Optional[str] = Cookie(default=None, alias=_SANDBOX_COOKIE_NAME),
    db: Session = Depends(get_db),
):
    return sandbox_put_worldbook_by_name(
        plugin_id=plugin_id,
        req=req,
        stoken=stoken,
        x_plugin_sandbox_token=x_plugin_sandbox_token,
        moyu_plg_stoken=moyu_plg_stoken,
        db=db,
    )


@router.get("/sandbox/{plugin_id}/chat")
def sandbox_get_chat_messages(
    plugin_id: str,
    characterId: str = Query(min_length=1, max_length=64),
    limit: int = Query(default=120, ge=1, le=500),
    hideState: str = Query(default="all"),  # all | hidden | unhidden
    stoken: Optional[str] = Query(default=None),
    x_plugin_sandbox_token: Optional[str] = Header(default=None, alias="X-Plugin-Sandbox-Token"),
    moyu_plg_stoken: Optional[str] = Cookie(default=None, alias=_SANDBOX_COOKIE_NAME),
    db: Session = Depends(get_db),
):
    _, user, _ = _require_sandbox_plugin(
        db,
        plugin_id,
        stoken_query=stoken,
        stoken_header=x_plugin_sandbox_token,
        stoken_cookie=moyu_plg_stoken,
    )
    ch = db.get(Character, characterId.strip())
    if ch is None or (not ch.is_official and ch.owner_id != user.id):
        return {"chat": [], "hiddenCount": 0}
    sess = db.scalar(
        select(ChatSession).where(
            ChatSession.user_id == user.id,
            ChatSession.character_id == ch.id,
        )
    )
    if sess is None:
        return {"chat": [], "hiddenCount": 0}
    rows = db.scalars(
        select(ChatMessageEntity)
        .where(ChatMessageEntity.chat_id == sess.id)
        .order_by(ChatMessageEntity.seq.desc())
        .limit(limit)
    ).all()
    chat_items: List[Dict[str, Any]] = []
    hidden_count = 0
    hs = (hideState or "all").strip().lower()
    for row in reversed(rows):
        try:
            branches = json.loads(row.branches_json or '[""]')
            branches_str = [str(b or "") for b in branches] if isinstance(branches, list) and branches else [""]
            idx = max(0, min(int(row.active_branch_index or 0), len(branches_str) - 1))
        except Exception:
            branches_str = [""]
            idx = 0
        try:
            meta_obj = json.loads(getattr(row, "meta_json", "{}") or "{}")
            is_hidden = bool(isinstance(meta_obj, dict) and meta_obj.get("is_hidden", False))
        except Exception:
            is_hidden = False
        if is_hidden:
            hidden_count += 1
        if hs == "hidden" and not is_hidden:
            continue
        if hs == "unhidden" and is_hidden:
            continue
        chat_items.append(
            {
                "id": row.id,
                "seq": int(row.seq or 0),
                "name": user.nickname if row.role == "user" else ch.name,
                "is_user": row.role == "user",
                "is_system": is_hidden,
                "is_hidden": is_hidden,
                "mes": branches_str[idx],
                "swipes": branches_str,
                "swipe_id": idx,
                "send_date": row.created_at.isoformat() if row.created_at else "",
            }
        )
    return {"chat": chat_items, "hiddenCount": hidden_count}


@router.post("/sandbox/{plugin_id}/chat/hide-range")
def sandbox_hide_chat_message_range(
    plugin_id: str,
    req: SandboxHideRangeRequest,
    stoken: Optional[str] = Query(default=None),
    x_plugin_sandbox_token: Optional[str] = Header(default=None, alias="X-Plugin-Sandbox-Token"),
    moyu_plg_stoken: Optional[str] = Cookie(default=None, alias=_SANDBOX_COOKIE_NAME),
    db: Session = Depends(get_db),
):
    """允许沙盒插件（如导演插件 / 总结脚本）真实隐藏或恢复指定楼层区间，联动主聊天压缩上下文。"""
    plugin, user, _ = _require_sandbox_plugin(
        db,
        plugin_id,
        stoken_query=stoken,
        stoken_header=x_plugin_sandbox_token,
        stoken_cookie=moyu_plg_stoken,
    )
    sess = db.scalar(
        select(ChatSession).where(
            ChatSession.user_id == user.id,
            ChatSession.character_id == req.characterId.strip(),
        )
    )
    if sess is None:
        raise HTTPException(status_code=404, detail="当前角色暂无会话")
    if req.messageIds:
        res = set_messages_hidden_by_ids(
            db,
            sess,
            message_ids=req.messageIds[:500],
            hidden=not req.unhide,
        )
    else:
        res = set_messages_hidden_state(
            db,
            sess,
            start_index=req.start,
            end_index=req.end,
            hidden=not req.unhide,
            by_seq=False,
        )
    plugin.logs_json = append_plugin_log_entry(
        plugin.logs_json,
        stage="chat_hide",
        message=f"沙盒脚本{'恢复' if req.unhide else '隐藏'}楼层 {req.start}-{req.end}（变更 {res['updated']} 条，当前隐藏 {res['hiddenCount']} 条）",
    )
    db.commit()
    return {"ok": True, **res}


@router.get("/sandbox/{plugin_id}/acu/tables")
def sandbox_get_acu_tables(
    plugin_id: str,
    characterId: str = Query(min_length=1, max_length=64),
    stoken: Optional[str] = Query(default=None),
    x_plugin_sandbox_token: Optional[str] = Header(default=None, alias="X-Plugin-Sandbox-Token"),
    moyu_plg_stoken: Optional[str] = Cookie(default=None, alias=_SANDBOX_COOKIE_NAME),
    db: Session = Depends(get_db),
):
    """为沙盒内酒馆助手脚本（如 Aphrodite 角色监控）提供奶·数据库 ACU chatSheets v2 实时读取。"""
    _plugin, user, _ = _require_sandbox_plugin(
        db,
        plugin_id,
        stoken_query=stoken,
        stoken_header=x_plugin_sandbox_token,
        stoken_cookie=moyu_plg_stoken,
    )
    sess = db.scalar(
        select(ChatSession).where(
            ChatSession.user_id == user.id,
            ChatSession.character_id == characterId.strip(),
        )
    )
    if sess is None:
        return {"ok": True, "tables": {"mate": {"type": "chatSheets", "version": 2}}}
    cfg = normalize_memory_db_config(getattr(sess, "memory_db_json", "{}"))
    tables = get_effective_session_acu_sheets(cfg)
    native_bundle = load_session_native_memory_bundle(db, user, character_id=characterId.strip())
    augmented = augment_acu_tables_with_native_memory(tables, native_bundle)
    return {
        "ok": True,
        "tables": augmented,
        "templateName": cfg.get("acuTemplateName") or "",
        "ddlStatus": validate_acu_sheets_ddl(tables),
        "nativeMemoryCount": int(native_bundle.get("totalEntries") or 0),
    }


@router.get("/sandbox/{plugin_id}/memory-vault")
def sandbox_get_native_memory_vault(
    plugin_id: str,
    characterId: str = Query(default=""),
    stoken: Optional[str] = Query(default=None),
    x_plugin_sandbox_token: Optional[str] = Header(default=None, alias="X-Plugin-Sandbox-Token"),
    moyu_plg_stoken: Optional[str] = Cookie(default=None, alias=_SANDBOX_COOKIE_NAME),
    db: Session = Depends(get_db),
):
    """允许沙盒内任意插件通过原生 API 完整读取当前会话的全部结构化记忆（剧情纪要、写作约定、大总结与多维表）。"""
    _plugin, user, _ = _require_sandbox_plugin(
        db,
        plugin_id,
        stoken_query=stoken,
        stoken_header=x_plugin_sandbox_token,
        stoken_cookie=moyu_plg_stoken,
    )
    bundle = load_session_native_memory_bundle(db, user, character_id=characterId.strip())
    return {"ok": True, **bundle}


@router.post("/sandbox/{plugin_id}/acu/row")
def sandbox_mutate_acu_row(
    plugin_id: str,
    req: SandboxAcuRowRequest,
    stoken: Optional[str] = Query(default=None),
    x_plugin_sandbox_token: Optional[str] = Header(default=None, alias="X-Plugin-Sandbox-Token"),
    moyu_plg_stoken: Optional[str] = Cookie(default=None, alias=_SANDBOX_COOKIE_NAME),
    db: Session = Depends(get_db),
):
    """允许沙盒脚本通过 `AutoCardUpdaterAPI.insertRow/updateRow/deleteRow` 读写当前会话的奶·数据库表格（含 SQLite DDL 约束校验）。"""
    plugin, user, _ = _require_sandbox_plugin(
        db,
        plugin_id,
        stoken_query=stoken,
        stoken_header=x_plugin_sandbox_token,
        stoken_cookie=moyu_plg_stoken,
    )
    if req.tableName.strip() in VIRTUAL_ACU_TABLE_NAMES:
        return {"ok": False, "rowIndex": -1, "error": "墨屿原生记忆库虚拟同步表为只读视图，请在原生记忆工坊中编辑。"}
    sess = db.scalar(
        select(ChatSession).where(
            ChatSession.user_id == user.id,
            ChatSession.character_id == req.characterId.strip(),
        )
    )
    if sess is None:
        raise HTTPException(status_code=404, detail="当前角色暂无会话")
    cfg = normalize_memory_db_config(getattr(sess, "memory_db_json", "{}"))
    tables = get_effective_session_acu_sheets(cfg)
    res = apply_acu_row_mutation(
        tables,
        table_name=req.tableName,
        op=req.op,
        row_index=req.rowIndex,
        data=req.data,
        enforce_sqlite=(cfg.get("storageEngine") == "sqlite"),
    )
    if not res["ok"]:
        append_memory_runtime_log(
            cfg,
            level="warn",
            stage="acu_script",
            message=f"脚本「{plugin.name}」写表 {req.tableName}({req.op}) 被拒：{res['error']}",
        )
        sess.memory_db_json = json.dumps(cfg, ensure_ascii=False)
        db.commit()
        return {"ok": False, "rowIndex": -1, "error": res["error"]}

    cfg["acuSheets"] = res["sheets"]
    append_memory_runtime_log(
        cfg,
        level="info",
        stage="acu_script",
        message=f"脚本「{plugin.name}」写入表「{res['tableName']}」({req.op} 行#{res['rowIndex']})",
    )
    sess.memory_db_json = json.dumps(cfg, ensure_ascii=False)
    sess.memory_version += 1
    db.commit()
    return {
        "ok": True,
        "rowIndex": res["rowIndex"],
        "tableData": res["sheets"],
    }


@router.patch("/sandbox/{plugin_id}/chat/messages")
def sandbox_patch_chat_messages(
    plugin_id: str,
    req: SandboxChatMessagesPatchRequest,
    stoken: Optional[str] = Query(default=None),
    x_plugin_sandbox_token: Optional[str] = Header(default=None, alias="X-Plugin-Sandbox-Token"),
    moyu_plg_stoken: Optional[str] = Cookie(default=None, alias=_SANDBOX_COOKIE_NAME),
    db: Session = Depends(get_db),
):
    plugin, user, _ = _require_sandbox_plugin(
        db,
        plugin_id,
        stoken_query=stoken,
        stoken_header=x_plugin_sandbox_token,
        stoken_cookie=moyu_plg_stoken,
    )
    sess = db.scalar(
        select(ChatSession).where(
            ChatSession.user_id == user.id,
            ChatSession.character_id == req.characterId.strip(),
        )
    )
    if sess is None:
        raise HTTPException(status_code=404, detail="当前角色暂无可编辑会话")
    updated_count = 0
    for item in req.updates[:50]:
        if not isinstance(item, dict):
            continue
        mid = str(item.get("id") or "").strip()
        text = item.get("message")
        has_hidden = isinstance(item.get("is_hidden"), bool) or isinstance(item.get("is_system"), bool)
        if not mid or (not isinstance(text, str) and not has_hidden):
            continue
        msg = db.get(ChatMessageEntity, mid)
        if msg is None or msg.chat_id != sess.id:
            continue
        if isinstance(text, str):
            try:
                branches = json.loads(msg.branches_json or '[""]')
                if not isinstance(branches, list) or not branches:
                    branches = [""]
            except Exception:
                branches = [""]
            idx = max(0, min(int(msg.active_branch_index or 0), len(branches) - 1))
            branches[idx] = text[:32000]
            msg.branches_json = json.dumps(branches, ensure_ascii=False)
        if has_hidden:
            next_hidden = item["is_hidden"] if isinstance(item.get("is_hidden"), bool) else bool(item.get("is_system"))
            try:
                meta_obj = json.loads(getattr(msg, "meta_json", "{}") or "{}")
                if not isinstance(meta_obj, dict):
                    meta_obj = {}
            except Exception:
                meta_obj = {}
            meta_obj["is_hidden"] = bool(next_hidden)
            msg.meta_json = json.dumps(meta_obj, ensure_ascii=False)
        updated_count += 1
    if updated_count:
        sess.memory_version += 1
        plugin.logs_json = append_plugin_log_entry(
            plugin.logs_json,
            stage="chat_edit",
            message=f"沙盒脚本更新了 {updated_count} 条会话消息",
        )
        db.commit()
    return {"ok": True, "updated": updated_count}


@router.post("/sandbox/{plugin_id}/generate-raw")
async def sandbox_generate_raw(
    plugin_id: str,
    req: SandboxGenerateRawRequest,
    stoken: Optional[str] = Query(default=None),
    x_plugin_sandbox_token: Optional[str] = Header(default=None, alias="X-Plugin-Sandbox-Token"),
    moyu_plg_stoken: Optional[str] = Cookie(default=None, alias=_SANDBOX_COOKIE_NAME),
):
    """沙盒「酒馆主连接」免 CORS 代理接口：支持 generateRaw / generateQuietPrompt / ConnectionManager。"""
    with SessionLocal() as db:
        plugin, user, _ = _require_sandbox_plugin(
            db,
            plugin_id,
            stoken_query=stoken,
            stoken_header=x_plugin_sandbox_token,
            stoken_cookie=moyu_plg_stoken,
        )
        prompt_messages = _normalize_sandbox_generate_messages(req, db, user)
        conn_channel, model_label, model_snapshot = _resolve_sandbox_main_connection(db, user)
        if conn_channel == "none":
            plugin.logs_json = append_plugin_log_entry(
                plugin.logs_json,
                level="error",
                stage="generate_raw",
                message="沙盒调用酒馆主连接失败：当前尚未配置可用的云端模型或 API Key",
            )
            db.commit()
            raise HTTPException(
                status_code=400,
                detail="当前酒馆主连接尚未配置可用的云端模型或 API Key，请先在「模型与语音」中启用官方模型或填写自定义接口；若你使用桌面端本机订阅，请确认本机订阅已连接。",
            )

        temperature_parsed = _coerce_opt_float(req.temperature)
        temperature = max(0.0, min(2.0, temperature_parsed if temperature_parsed is not None else 0.7))
        max_tokens_parsed = (
            _coerce_opt_int(req.maxTokens)
            or _coerce_opt_int(req.max_tokens)
            or _coerce_opt_int(req.responseLength)
            or _coerce_opt_int(req.response_length)
            or 2048
        )
        max_tokens = max(64, min(65536, max_tokens_parsed))
        sampling: Dict[str, Any] = {"max_tokens": max_tokens}
        top_p_parsed = _coerce_opt_float(req.topP)
        if top_p_parsed is None:
            top_p_parsed = _coerce_opt_float(req.top_p)
        if top_p_parsed is not None:
            if 0.0 < top_p_parsed < 1.0:
                sampling["top_p"] = top_p_parsed
        if req.prefill and str(req.prefill).strip():
            sampling["assistant_prefill"] = str(req.prefill).strip()

        user_id = user.id
        use_plan_id = conn_channel in ("chatgpt_plan", "gemini_plan")
        user_snapshot = SimpleNamespace(
            id=user.id if use_plan_id else "",
            custom_llm_base_url=getattr(user, "custom_llm_base_url", "") or "",
            custom_llm_api_key=getattr(user, "custom_llm_api_key", "") or "",
            custom_llm_model=getattr(user, "custom_llm_model", "") or "",
        )
        request_id = f"plgraw_{uuid.uuid4().hex[:16]}"
        held = False
        if model_snapshot is not None:
            try:
                held = reserve(
                    db,
                    user_id,
                    request_id,
                    model_snapshot,
                    prompt_messages,
                    max_tokens,
                )
            except ValueError as exc:
                raise HTTPException(status_code=402, detail=str(exc))

    def _release_raw_hold_sync() -> None:
        if not held:
            return
        with SessionLocal() as rel_db:
            release_hold(rel_db, user_id, request_id, record=True)
            rel_db.commit()

    usage_out: Dict[str, Any] = {}
    chunks: List[str] = []

    async def _run_upstream(target_model: Optional[OfficialModelSnapshot]) -> None:
        async with asyncio.timeout(120.0):
            async for delta in stream_llm_completion(
                messages=prompt_messages,
                temperature=temperature,
                sampling=sampling,
                user=user_snapshot,
                official_model=target_model,
                usage_out=usage_out,
            ):
                if delta:
                    chunks.append(delta)

    def _is_transient_upstream_err(exc: Exception) -> bool:
        if isinstance(exc, httpx.HTTPStatusError) and exc.response is not None:
            return exc.response.status_code in (429, 502, 503, 504, 520, 522, 524, 529)
        if isinstance(exc, (httpx.RemoteProtocolError, httpx.ReadError, httpx.ConnectError)):
            return True
        low = str(exc).lower()
        return any(k in low for k in ("429", "502", "503", "529", "overloaded", "at capacity"))

    active_target = model_snapshot
    settled = False
    try:
        try:
            try:
                await _run_upstream(active_target)
            except Exception as first_exc:
                if not chunks and active_target is not None and active_target.has_fallback:
                    usage_out.clear()
                    active_target = active_target.to_fallback_snapshot()
                    await _run_upstream(active_target)
                elif not chunks and _is_transient_upstream_err(first_exc):
                    usage_out.clear()
                    await asyncio.sleep(0.8)
                    await _run_upstream(active_target)
                else:
                    raise
        except Exception as exc:
            err_text = _format_sandbox_llm_error(exc, is_official=(model_snapshot is not None))

            def _log_err() -> None:
                with SessionLocal() as log_db:
                    plg = log_db.get(UserPlugin, plugin_id)
                    if plg is not None:
                        plg.logs_json = append_plugin_log_entry(
                            plg.logs_json,
                            level="error",
                            stage="generate_raw",
                            message=f"沙盒酒馆主连接调用失败（{model_label}）：{err_text[:240]}",
                        )
                        log_db.commit()

            await asyncio.to_thread(_log_err)
            raise HTTPException(status_code=502, detail=f"酒馆主连接调用失败：{err_text[:380]}")

        raw_text = "".join(chunks)
        if usage_out.get("is_demo"):
            raise HTTPException(
                status_code=400,
                detail="当前酒馆主连接尚未配置真实 API Key，无法执行插件主连接生成。",
            )

        if not raw_text.strip():
            fin = str(usage_out.get("finish_reason") or "").strip().lower()
            if fin in SAFETY_FINISH_REASONS:
                msg = _format_sandbox_llm_error(
                    UpstreamStreamError(f"上游模型安全策略拦截 [{fin}]", code=fin, status_code=422),
                    is_official=(model_snapshot is not None),
                )
                raise HTTPException(status_code=502, detail=f"酒馆主连接调用失败：{msg}")
            raise HTTPException(
                status_code=502,
                detail="酒馆主连接返回了空内容（可能是模型触发过滤或上游超时），请重试或切换模型。",
            )

        final_content = _strip_thinking_tags(raw_text) if req.stripThinking else raw_text

        def _settle_and_log() -> Optional[Dict[str, Any]]:
            billing_info: Optional[Dict[str, Any]] = None
            with SessionLocal.begin() as settle_db:
                if active_target is not None:
                    fresh_user = settle_db.get(User, user_id)
                    if fresh_user is not None:
                        billing_info = generation_hub.charge_official_usage(
                            request_id=request_id,
                            held=held,
                            db=settle_db,
                            user=fresh_user,
                            official_model=active_target,
                            prompt_messages=prompt_messages,
                            raw_completion=raw_text,
                            usage_out=usage_out,
                            commit=False,
                        )
                plg = settle_db.get(UserPlugin, plugin_id)
                if plg is not None:
                    plg.logs_json = append_plugin_log_entry(
                        plg.logs_json,
                        level="info",
                        stage="generate_raw",
                        message=f"沙盒通过酒馆主连接（{model_label}）生成成功，输出 {len(final_content)} 字",
                    )
            return billing_info

        billing_info = await asyncio.to_thread(_settle_and_log)
        settled = True
        return {
            "ok": True,
            "content": final_content,
            "rawContent": raw_text,
            "model": model_label,
            "channel": conn_channel,
            "usage": usage_out,
            "billing": billing_info,
        }
    finally:
        if held and not settled:
            try:
                await asyncio.shield(asyncio.to_thread(_release_raw_hold_sync))
            except Exception:
                pass


def _require_sandbox_llm_plugin(
    db: Session,
    plugin_id: str,
    *,
    authorization: Optional[str],
    x_api_key: Optional[str],
    stoken_query: Optional[str],
    stoken_header: Optional[str],
    stoken_cookie: Optional[str],
) -> tuple[UserPlugin, User, str]:
    auth_token = extract_sandbox_token_from_auth(authorization, x_api_key)
    return _require_sandbox_plugin(
        db,
        plugin_id,
        stoken_query=stoken_query or auth_token,
        stoken_header=stoken_header,
        stoken_cookie=stoken_cookie,
    )


@router.get("/sandbox/{plugin_id}/llm/v1/models")
@router.get("/sandbox/{plugin_id}/llm/models")
def sandbox_openai_list_models(
    plugin_id: str,
    authorization: Optional[str] = Header(default=None, alias="Authorization"),
    x_api_key: Optional[str] = Header(default=None, alias="x-api-key"),
    stoken: Optional[str] = Query(default=None),
    x_plugin_sandbox_token: Optional[str] = Header(default=None, alias="X-Plugin-Sandbox-Token"),
    moyu_plg_stoken: Optional[str] = Cookie(default=None, alias=_SANDBOX_COOKIE_NAME),
    db: Session = Depends(get_db),
):
    """标准 OpenAI 兼容 `/v1/models` 代理端点：供 Aphrodite 等插件「第二 LLM 接口」一键获取酒馆可用模型列表。"""
    _, user, _ = _require_sandbox_llm_plugin(
        db,
        plugin_id,
        authorization=authorization,
        x_api_key=x_api_key,
        stoken_query=stoken,
        stoken_header=x_plugin_sandbox_token,
        stoken_cookie=moyu_plg_stoken,
    )
    default_model, models = list_sandbox_available_llm_models(db, user)
    return {
        "object": "list",
        "default_model": default_model,
        "data": models,
    }


@router.post("/sandbox/{plugin_id}/llm/v1/chat/completions")
@router.post("/sandbox/{plugin_id}/llm/chat/completions")
async def sandbox_openai_chat_completions(
    plugin_id: str,
    req: SandboxOpenAIChatRequest,
    authorization: Optional[str] = Header(default=None, alias="Authorization"),
    x_api_key: Optional[str] = Header(default=None, alias="x-api-key"),
    stoken: Optional[str] = Query(default=None),
    x_plugin_sandbox_token: Optional[str] = Header(default=None, alias="X-Plugin-Sandbox-Token"),
    moyu_plg_stoken: Optional[str] = Cookie(default=None, alias=_SANDBOX_COOKIE_NAME),
):
    """标准 OpenAI 兼容 `/v1/chat/completions` 代理端点（支持流式 SSE 与非流式 JSON），
    让所有插件「第二 LLM 接口」直接复用酒馆已有连接（官方计费模型/自定义接口/填表辅助模型/订阅计划），零密钥泄露。
    """
    prompt_messages: List[Dict[str, str]] = []
    for item in req.messages or []:
        if not isinstance(item, dict):
            continue
        role = str(item.get("role") or "user").strip().lower()
        if role not in ("system", "user", "assistant"):
            role = "system" if role == "developer" else "user"
        content = _coerce_message_content(item.get("content")).strip()
        if content:
            prompt_messages.append({"role": role, "content": content})
    if not prompt_messages:
        raise HTTPException(status_code=400, detail="messages 不能为空")

    with SessionLocal() as db:
        plugin, user, _ = _require_sandbox_llm_plugin(
            db,
            plugin_id,
            authorization=authorization,
            x_api_key=x_api_key,
            stoken_query=stoken,
            stoken_header=x_plugin_sandbox_token,
            stoken_cookie=moyu_plg_stoken,
        )
        conn_channel, model_label, user_snapshot, model_snapshot = resolve_sandbox_llm_target(
            db,
            user,
            requested_model=str(req.model or "").strip(),
        )
        if conn_channel == "none" or user_snapshot is None:
            raise HTTPException(
                status_code=400,
                detail="当前酒馆尚未配置可用的云端模型或 API Key，请先在酒馆「模型与语音」中配置自定义接口或启用官方模型。",
            )
        temperature_parsed = _coerce_opt_float(req.temperature)
        temperature = max(0.0, min(2.0, temperature_parsed if temperature_parsed is not None else 0.9))
        max_tokens_parsed = (
            _coerce_opt_int(req.max_tokens)
            or _coerce_opt_int(req.max_completion_tokens)
            or 2048
        )
        max_tokens = max(32, min(65536, max_tokens_parsed))
        sampling: Dict[str, Any] = {"max_tokens": max_tokens}
        top_p_parsed = _coerce_opt_float(req.top_p)
        if top_p_parsed is not None and 0.0 < top_p_parsed < 1.0:
            sampling["top_p"] = top_p_parsed

        user_id = user.id
        request_id = f"plgllm_{uuid.uuid4().hex[:16]}"
        held = False
        if model_snapshot is not None:
            try:
                held = reserve(
                    db,
                    user_id,
                    request_id,
                    model_snapshot,
                    prompt_messages,
                    max_tokens,
                )
            except ValueError as exc:
                raise HTTPException(status_code=402, detail=str(exc))

    created_ts = int(datetime.now(timezone.utc).timestamp())
    completion_id = f"chatcmpl-{uuid.uuid4().hex[:18]}"

    def _release_hold_sync() -> None:
        if not held:
            return
        with SessionLocal() as rel_db:
            release_hold(rel_db, user_id, request_id, record=True)
            rel_db.commit()

    def _settle_sync(active_target: Optional[OfficialModelSnapshot], raw_text: str, usage_out: Dict[str, Any]) -> None:
        with SessionLocal.begin() as settle_db:
            if active_target is not None:
                fresh_user = settle_db.get(User, user_id)
                if fresh_user is not None:
                    generation_hub.charge_official_usage(
                        request_id=request_id,
                        held=held,
                        db=settle_db,
                        user=fresh_user,
                        official_model=active_target,
                        prompt_messages=prompt_messages,
                        raw_completion=raw_text,
                        usage_out=usage_out,
                        commit=False,
                    )
            plg = settle_db.get(UserPlugin, plugin_id)
            if plg is not None:
                plg.logs_json = append_plugin_log_entry(
                    plg.logs_json,
                    level="info",
                    stage="second_llm",
                    message=f"第二模型代理（{model_label}）生成成功，输出 {len(raw_text)} 字",
                )

    if req.stream:
        async def _sse_generator():
            usage_out: Dict[str, Any] = {}
            chunks: List[str] = []
            active_target = model_snapshot
            settled = False

            async def _stream_once(target_snap: Optional[OfficialModelSnapshot]):
                async with asyncio.timeout(120.0):
                    async for delta in stream_llm_completion(
                        messages=prompt_messages,
                        temperature=temperature,
                        sampling=sampling,
                        user=user_snapshot,
                        official_model=target_snap,
                        usage_out=usage_out,
                    ):
                        if usage_out.get("is_demo"):
                            return
                        if not delta:
                            continue
                        chunks.append(delta)
                        frame = {
                            "id": completion_id,
                            "object": "chat.completion.chunk",
                            "created": created_ts,
                            "model": model_label,
                            "choices": [
                                {
                                    "index": 0,
                                    "delta": {"content": delta},
                                    "finish_reason": None,
                                }
                            ],
                        }
                        yield f"data: {json.dumps(frame, ensure_ascii=False)}\n\n"

            try:
                try:
                    async for sse_line in _stream_once(active_target):
                        yield sse_line
                except Exception:
                    if not chunks and active_target is not None and active_target.has_fallback:
                        usage_out.clear()
                        active_target = active_target.to_fallback_snapshot()
                        async for sse_line in _stream_once(active_target):
                            yield sse_line
                    else:
                        raise
                raw_text = "".join(chunks)
                if usage_out.get("is_demo"):
                    err_frame = {"error": {"message": "当前酒馆尚未配置真实 API Key，无法执行第二模型请求。"}}
                    yield f"data: {json.dumps(err_frame, ensure_ascii=False)}\n\n"
                    yield "data: [DONE]\n\n"
                    return
                if not raw_text.strip():
                    fin = str(usage_out.get("finish_reason") or "").strip().lower()
                    if fin in SAFETY_FINISH_REASONS:
                        err_frame = {
                            "error": {
                                "message": _format_sandbox_llm_error(
                                    UpstreamStreamError(
                                        f"上游模型安全策略拦截 [{fin}]",
                                        code=fin,
                                        status_code=422,
                                    ),
                                    is_official=(model_snapshot is not None),
                                )
                            }
                        }
                        yield f"data: {json.dumps(err_frame, ensure_ascii=False)}\n\n"
                        yield "data: [DONE]\n\n"
                        return
                if raw_text.strip():
                    await asyncio.to_thread(_settle_sync, active_target, raw_text, usage_out)
                    settled = True
                end_frame = {
                    "id": completion_id,
                    "object": "chat.completion.chunk",
                    "created": created_ts,
                    "model": model_label,
                    "choices": [{"index": 0, "delta": {}, "finish_reason": "stop"}],
                }
                yield f"data: {json.dumps(end_frame, ensure_ascii=False)}\n\n"
                yield "data: [DONE]\n\n"
            except Exception as exc:
                err_frame = {"error": {"message": _format_sandbox_llm_error(exc, is_official=(model_snapshot is not None))}}
                yield f"data: {json.dumps(err_frame, ensure_ascii=False)}\n\n"
                yield "data: [DONE]\n\n"
            finally:
                if held and not settled:
                    try:
                        await asyncio.shield(asyncio.to_thread(_release_hold_sync))
                    except Exception:
                        pass

        return StreamingResponse(
            _sse_generator(),
            media_type="text/event-stream",
            headers={"Cache-Control": "no-cache", "X-Accel-Buffering": "no"},
        )

    # 非流式标准 OpenAI JSON 响应
    usage_out: Dict[str, Any] = {}
    chunks: List[str] = []
    active_target = model_snapshot
    settled = False
    try:
        async def _collect_once(target_snap: Optional[OfficialModelSnapshot]) -> None:
            async with asyncio.timeout(120.0):
                async for delta in stream_llm_completion(
                    messages=prompt_messages,
                    temperature=temperature,
                    sampling=sampling,
                    user=user_snapshot,
                    official_model=target_snap,
                    usage_out=usage_out,
                ):
                    if delta:
                        chunks.append(delta)

        try:
            try:
                await _collect_once(active_target)
            except Exception:
                if not chunks and active_target is not None and active_target.has_fallback:
                    usage_out.clear()
                    active_target = active_target.to_fallback_snapshot()
                    await _collect_once(active_target)
                else:
                    raise
        except Exception as exc:
            err_text = _format_sandbox_llm_error(exc, is_official=(model_snapshot is not None))
            raise HTTPException(status_code=502, detail=f"酒馆第二模型连接调用失败：{err_text[:380]}")

        raw_text = "".join(chunks)
        if usage_out.get("is_demo"):
            raise HTTPException(status_code=400, detail="当前酒馆尚未配置真实 API Key，无法执行第二模型请求。")
        if not raw_text.strip():
            fin = str(usage_out.get("finish_reason") or "").strip().lower()
            if fin in SAFETY_FINISH_REASONS:
                msg = _format_sandbox_llm_error(
                    UpstreamStreamError(f"上游模型安全策略拦截 [{fin}]", code=fin, status_code=422),
                    is_official=(model_snapshot is not None),
                )
                raise HTTPException(status_code=502, detail=f"酒馆第二模型连接调用失败：{msg}")
            raise HTTPException(status_code=502, detail="酒馆第二模型返回了空内容，请重试或切换模型。")

        await asyncio.to_thread(_settle_sync, active_target, raw_text, usage_out)
        settled = True
        prompt_toks = int(usage_out.get("prompt_tokens") or estimate_messages_tokens(prompt_messages))
        comp_toks = int(usage_out.get("completion_tokens") or max(1, len(raw_text) // 2))
        return {
            "id": completion_id,
            "object": "chat.completion",
            "created": created_ts,
            "model": model_label,
            "choices": [
                {
                    "index": 0,
                    "message": {"role": "assistant", "content": raw_text},
                    "finish_reason": "stop",
                }
            ],
            "usage": {
                "prompt_tokens": prompt_toks,
                "completion_tokens": comp_toks,
                "total_tokens": prompt_toks + comp_toks,
            },
        }
    finally:
        if held and not settled:
            try:
                await asyncio.shield(asyncio.to_thread(_release_hold_sync))
            except Exception:
                pass


@router.get("/sandbox/{plugin_id}/host.html")
def serve_plugin_sandbox_host(
    plugin_id: str,
    characterId: str = Query(default=""),
    theme: str = Query(default="dark"),
    floating: int = Query(default=0),
    docked: int = Query(default=0),
    stoken: Optional[str] = Query(default=None),
    x_plugin_sandbox_token: Optional[str] = Header(default=None, alias="X-Plugin-Sandbox-Token"),
    moyu_plg_stoken: Optional[str] = Cookie(default=None, alias=_SANDBOX_COOKIE_NAME),
    db: Session = Depends(get_db),
):
    plugin, user, resolved_token = _require_sandbox_plugin(
        db,
        plugin_id,
        stoken_query=stoken,
        stoken_header=x_plugin_sandbox_token,
        stoken_cookie=moyu_plg_stoken,
    )
    initial_state = _build_sandbox_state_payload(
        db,
        plugin,
        user,
        character_id=characterId,
        for_host_boot=True,
    )
    html_body = _render_sandbox_host_html(
        plugin=plugin,
        initial_state=initial_state,
        stoken=resolved_token,
        theme=theme,
        floating=bool(floating),
        docked=bool(docked),
    )
    resp = HTMLResponse(content=html_body, headers={"Cache-Control": "no-store"})
    resp.set_cookie(
        key=_SANDBOX_COOKIE_NAME,
        value=resolved_token,
        max_age=360 * 60,
        path=f"/api/plugins/sandbox/{plugin_id}/",
        httponly=True,
        samesite="lax",
    )
    return resp


@router.get("/sandbox/{plugin_id}/script.js")
def serve_virtual_st_script_js(
    plugin_id: str,
    stoken: Optional[str] = Query(default=None),
    x_plugin_sandbox_token: Optional[str] = Header(default=None, alias="X-Plugin-Sandbox-Token"),
    moyu_plg_stoken: Optional[str] = Cookie(default=None, alias=_SANDBOX_COOKIE_NAME),
    if_none_match: Optional[str] = Header(default=None, alias="If-None-Match"),
    db: Session = Depends(get_db),
):
    _require_sandbox_plugin(
        db,
        plugin_id,
        stoken_query=stoken,
        stoken_header=x_plugin_sandbox_token,
        stoken_cookie=moyu_plg_stoken,
    )
    etag = f'W/"st-script-{hashlib.sha1(_VIRTUAL_SCRIPT_JS.encode("utf-8")).hexdigest()[:12]}"'
    if if_none_match and if_none_match.strip() == etag:
        return Response(
            status_code=304,
            headers={"ETag": etag, "Cache-Control": "private, no-cache"},
        )
    return Response(
        content=_VIRTUAL_SCRIPT_JS,
        media_type="application/javascript; charset=utf-8",
        headers={"ETag": etag, "Cache-Control": "private, no-cache"},
    )


@router.get("/sandbox/{plugin_id}/scripts/{module_path:path}")
def serve_sandbox_scripts_and_assets(
    plugin_id: str,
    module_path: str,
    stoken: Optional[str] = Query(default=None),
    x_plugin_sandbox_token: Optional[str] = Header(default=None, alias="X-Plugin-Sandbox-Token"),
    moyu_plg_stoken: Optional[str] = Cookie(default=None, alias=_SANDBOX_COOKIE_NAME),
    if_none_match: Optional[str] = Header(default=None, alias="If-None-Match"),
    db: Session = Depends(get_db),
):
    plugin, _, _ = _require_sandbox_plugin(
        db,
        plugin_id,
        stoken_query=stoken,
        stoken_header=x_plugin_sandbox_token,
        stoken_cookie=moyu_plg_stoken,
    )
    clean_path = (module_path or "").replace("\\", "/").lstrip("/")

    # 1. 插件自身静态文件（位于 scripts/extensions/third-party/{slug}/...）
    tp_prefix = "extensions/third-party/"
    if clean_path.startswith(tp_prefix):
        rest = clean_path[len(tp_prefix) :]
        _, _, rel_file = rest.partition("/")
        if not rel_file or ".." in Path(rel_file).parts:
            raise HTTPException(status_code=404, detail="插件资源不存在")
        base_dir = _plugin_storage_path(plugin)
        if base_dir is None:
            raise HTTPException(status_code=404, detail="插件目录不存在")
        target = (base_dir / rel_file).resolve()
        if not target.is_relative_to(base_dir.resolve()) or not target.is_file():
            raise HTTPException(status_code=404, detail="插件资源不存在")
        stat = target.stat()
        etag = f'W/"{plugin.id}-{stat.st_size}-{int(stat.st_mtime_ns)}"'
        if if_none_match and if_none_match.strip() == etag:
            return Response(
                status_code=304,
                headers={"ETag": etag, "Cache-Control": "private, max-age=1800, stale-while-revalidate=600"},
            )
        mime, _ = mimetypes.guess_type(str(target))
        raw_bytes = target.read_bytes()
        if target.suffix.lower() in (".js", ".mjs"):
            mime = "application/javascript; charset=utf-8"
            js_cache_key = (plugin.id, rel_file, int(stat.st_mtime_ns), int(stat.st_size))
            cached_js = _REWRITTEN_JS_CACHE.get(js_cache_key)
            if cached_js is not None:
                raw_bytes = cached_js
            else:
                # 1) 重写根路径导入的 SillyTavern 核心模块为沙盒绝对路径
                # 2) 将脚本对 window.parent / window.top / parent.SillyTavern 等酒馆宿主引用安全指向沙盒宿主窗口，
                #    避免在 Flutter Web iframe 下尝试访问外层 Flutter SPA 导致面板挂载失败或跨域异常
                try:
                    js_text = raw_bytes.decode("utf-8-sig")
                    rewritten = _ABS_ST_IMPORT_RE.sub(
                        lambda m: f"{m.group(1)}/api/plugins/sandbox/{plugin.id}/{m.group(2)}{m.group(3)}",
                        js_text,
                    )
                    rewritten = _PARENT_HOST_PROP_RE.sub("window.__MOYU_HOST_WINDOW__", rewritten)
                    rewritten = _BARE_PARENT_ST_RE.sub(r"window.__MOYU_HOST_WINDOW__.\1", rewritten)
                    # 对经典非 ES Module 脚本（含酒馆助手单/多脚本）套一层 __MOYU_SAFE_WIN__ 隔离作用域：
                    # 1) 阻断类似 `let cur = window; cur = cur.parent` 在同源网页版逃逸到外层 Flutter 页面；
                    # 2) 多脚本组合包中各子脚本互不污染顶层 const/function 命名空间。
                    if not _ES_MODULE_SYNTAX_RE.search(rewritten):
                        rewritten = (
                            "(function(window,self,globalThis,top,parent){\n"
                            + rewritten
                            + "\n})(window.__MOYU_SAFE_WIN__||window,"
                            + "window.__MOYU_SAFE_WIN__||window,"
                            + "window.__MOYU_SAFE_WIN__||window,"
                            + "window.__MOYU_SAFE_WIN__||window,"
                            + "window.__MOYU_SAFE_WIN__||window);\n"
                        )
                    raw_bytes = rewritten.encode("utf-8")
                except Exception:
                    pass
                if len(raw_bytes) <= 2 * 1024 * 1024:
                    if len(_REWRITTEN_JS_CACHE) >= 48:
                        _REWRITTEN_JS_CACHE.clear()
                    _REWRITTEN_JS_CACHE[js_cache_key] = raw_bytes
        elif target.suffix.lower() == ".css":
            mime = "text/css; charset=utf-8"
        elif target.suffix.lower() == ".html":
            mime = "text/html; charset=utf-8"
        elif not mime:
            mime = "application/octet-stream"
        return Response(
            content=raw_bytes,
            media_type=mime,
            headers={"ETag": etag, "Cache-Control": "private, max-age=1800, stale-while-revalidate=600"},
        )

    # 2. SillyTavern 核心兼容虚拟 ES 模块（全面补齐 extensionTypes / preset-manager / world-info / i18n / variables 等）
    virtual_map = {
        "extensions.js": _VIRTUAL_EXTENSIONS_JS,
        "openai.js": _VIRTUAL_OPENAI_JS,
        "preset-manager.js": _VIRTUAL_PRESET_MANAGER_JS,
        "PresetManager.js": _VIRTUAL_PRESET_MANAGER_JS,
        "popup.js": _VIRTUAL_POPUP_JS,
        "utils.js": _VIRTUAL_UTILS_JS,
        "macros.js": _VIRTUAL_MACROS_JS,
        "tokenizers.js": _VIRTUAL_TOKENIZERS_JS,
        "slash-commands.js": _VIRTUAL_SLASH_COMMANDS_JS,
        "slash-commands/SlashCommandParser.js": _VIRTUAL_SLASH_COMMANDS_JS,
        "slash-commands/SlashCommand.js": _VIRTUAL_SLASH_COMMANDS_JS,
        "slash-commands/SlashCommandArgument.js": _VIRTUAL_SLASH_COMMANDS_JS,
        "slash-commands/SlashCommandNamedArgument.js": _VIRTUAL_SLASH_COMMANDS_JS,
        "slash-commands/SlashCommandEnumValue.js": _VIRTUAL_SLASH_COMMANDS_JS,
        "slash-commands/SlashCommandClosure.js": _VIRTUAL_SLASH_COMMANDS_JS,
        "slash-commands/SlashCommandScope.js": _VIRTUAL_SLASH_COMMANDS_JS,
        "st-context.js": _VIRTUAL_EXTENSIONS_JS,
        "world-info.js": _VIRTUAL_WORLD_INFO_JS,
        "i18n.js": _VIRTUAL_I18N_JS,
        "variables.js": _VIRTUAL_VARIABLES_JS,
        "extensions/regex/engine.js": _VIRTUAL_REGEX_ENGINE_JS,
        "regex/engine.js": _VIRTUAL_REGEX_ENGINE_JS,
        "extensions/shared.js": _VIRTUAL_CONNECTION_MANAGER_JS,
        "extensions/connection-manager/index.js": _VIRTUAL_CONNECTION_MANAGER_JS,
        "extensions/quick-reply/index.js": _VIRTUAL_EMPTY_JS,
        "extensions/memory/index.js": _VIRTUAL_EMPTY_JS,
        "extensions/vectors/index.js": _VIRTUAL_EMPTY_JS,
        "extensions/expressions/index.js": _VIRTUAL_EMPTY_JS,
        "extensions/translate/index.js": _VIRTUAL_EMPTY_JS,
        "extensions/tts/index.js": _VIRTUAL_EMPTY_JS,
        "constants.js": _VIRTUAL_EMPTY_JS,
        "st-echo.js": _VIRTUAL_EMPTY_JS,
        "custom-request.js": _VIRTUAL_CONNECTION_MANAGER_JS,
        "textgen-settings.js": _VIRTUAL_EMPTY_JS,
        "textgen-models.js": _VIRTUAL_EMPTY_JS,
        "kai-settings.js": _VIRTUAL_EMPTY_JS,
        "instruct-mode.js": _VIRTUAL_EMPTY_JS,
        "sysprompt.js": _VIRTUAL_EMPTY_JS,
        "context-template.js": _VIRTUAL_EMPTY_JS,
        "authors-note.js": _VIRTUAL_EMPTY_JS,
        "bookmarks.js": _VIRTUAL_EMPTY_JS,
        "power-user.js": _VIRTUAL_EMPTY_JS,
        "chats.js": _VIRTUAL_SCRIPT_JS,
        "characters.js": _VIRTUAL_SCRIPT_JS,
        "RossAscends-mods.js": _VIRTUAL_EMPTY_JS,
        "group-chats.js": _VIRTUAL_EMPTY_JS,
        "secrets.js": _VIRTUAL_EMPTY_JS,
        "tags.js": _VIRTUAL_EMPTY_JS,
        "templates.js": _VIRTUAL_EMPTY_JS,
    }
    js_src = virtual_map.get(clean_path)
    if js_src is not None:
        return Response(
            content=js_src,
            media_type="application/javascript; charset=utf-8",
            headers={"Cache-Control": "private, max-age=3600"},
        )
    raise HTTPException(status_code=404, detail="未知的沙盒模块路径")
