"""墨屿酒馆 · 原生结构化记忆库异步服务层（辅助模型解析、Embedding/Rerank、填表调度与一键压缩上下文）。"""

from __future__ import annotations

import asyncio
import copy
from datetime import datetime, timezone
import json
import logging
from types import SimpleNamespace
from typing import Any, Dict, List, Optional, Sequence, Tuple
import uuid

import httpx
from sqlalchemy import delete, func, select
from sqlalchemy.orm import Session

from ..core.database import SessionLocal
from ..engine.acu_sheets import (
    apply_acu_row_mutation,
    build_acu_sql_fill_prompt,
    build_default_acu_sheets_from_custom_tables,
    execute_sql_statements_on_sheets,
    extract_sql_from_llm,
    format_acu_sheets_for_prompt,
    get_llm_writable_sheet_uids,
    is_acu_chat_sheets_json,
    iter_sheets,
    normalize_acu_chat_sheets,
    summarize_acu_sheets,
    validate_acu_sheets_ddl,
)
from ..engine.memory_vault import (
    ENTRY_KIND_STORY,
    ENTRY_KIND_WRITING_DIRECTIVE,
    RECALL_MODE_META,
    append_memory_runtime_log,
    apply_table_updates,
    build_extraction_prompt,
    build_llm_logic_recall_prompt,
    build_macro_summary_prompt,
    build_offline_heuristic_entries,
    build_offline_heuristic_entry,
    build_tag_backfill_prompt,
    clean_story_text_for_extraction,
    cosine_similarity,
    extract_json_object_from_llm,
    filter_story_dialogue_for_tables,
    format_custom_tables_for_prompt,
    format_memory_entries_for_prompt,
    format_writing_directives_for_prompt,
    normalize_entry_kind,
    normalize_identity_profiles,
    normalize_memory_aux_config,
    normalize_memory_db_config,
    recall_entries_classic,
    recall_entries_hybrid,
    sanitize_entry_payload,
    serialize_memory_entry,
)
from ..engine.model_context import estimate_text_tokens
from ..engine.semantic_memory import rank_semantic_with_scores
from ..engine.story_studio import normalize_worldlines_store
from ..models.entities import (
    Character,
    ChatMemoryEntry,
    ChatMessageEntity,
    ChatSession,
    OfficialModel,
    User,
)
from ..services import chatgpt_plan, gemini_plan
from ..services.llm_client import resolve_llm_credentials, stream_llm_completion
from ..services.wallet_holds import release_hold, reserve
from ..workers.generation_hub import OfficialModelSnapshot, generation_hub

logger = logging.getLogger(__name__)

_EXTRACTION_TASKS: Dict[str, asyncio.Task] = {}
_MAIN_EVENT_LOOP: Optional[asyncio.AbstractEventLoop] = None


def set_main_event_loop(loop: Optional[asyncio.AbstractEventLoop]) -> None:
    """在应用启动 lifespan 中登记主事件循环，使同步路由线程也能安全派发后台自动填表任务。"""
    global _MAIN_EVENT_LOOP
    _MAIN_EVENT_LOOP = loop


def _now() -> datetime:
    return datetime.now(timezone.utc)


def get_active_worldline_id(session: ChatSession) -> str:
    store = normalize_worldlines_store(getattr(session, "worldlines_json", "{}"))
    return str(store.get("activeWorldlineId") or "wl_main")


def load_session_memory_entries(
    db: Session,
    chat_id: str,
    worldline_id: Optional[str] = None,
) -> List[ChatMemoryEntry]:
    stmt = select(ChatMemoryEntry).where(ChatMemoryEntry.chat_id == chat_id)
    if worldline_id:
        stmt = stmt.where(ChatMemoryEntry.worldline_id == worldline_id)
    stmt = stmt.order_by(ChatMemoryEntry.entry_index.asc(), ChatMemoryEntry.source_end_seq.asc())
    return list(db.scalars(stmt).all())


def _load_saved_models(user: User) -> List[Dict[str, Any]]:
    try:
        raw = json.loads(getattr(user, "saved_llm_models_json", "[]") or "[]")
        return [x for x in raw if isinstance(x, dict)] if isinstance(raw, list) else []
    except Exception:
        return []


def resolve_aux_llm_target(
    db: Session,
    user: User,
    purpose: str = "extract",
    aux_override: Optional[Dict[str, Any]] = None,
) -> Tuple[Optional[SimpleNamespace], Optional[OfficialModelSnapshot], str]:
    """解析用户记忆辅助模型 / 召回模型的独立连接目标。
    返回 (user_snapshot, official_model_snapshot, display_label)。若均不可用则返回 (None, None, "")。
    注意：独立模式（custom / saved / official）会将 snapshot.id 置空以避免被主连接 ChatGPT/Gemini 订阅误劫持或报冲突。
    """
    aux = (
        normalize_memory_aux_config(aux_override)
        if isinstance(aux_override, dict)
        else normalize_memory_aux_config(getattr(user, "memory_aux_config_json", "{}"))
    )
    slot_key = "recallModel" if purpose in ("recall", "agent") else "extractModel"
    slot = aux.get(slot_key, {})
    mode = str(slot.get("channelMode") or "follow")
    if mode == "same_as_extract":
        slot = aux.get("extractModel", {})
        mode = str(slot.get("channelMode") or "follow")

    if mode == "custom":
        base_url = str(slot.get("baseUrl") or "").strip().rstrip("/")
        api_key = str(slot.get("apiKey") or "").strip()
        model_name = str(slot.get("model") or "").strip()
        if base_url and api_key and model_name:
            snap = SimpleNamespace(
                id="",
                custom_llm_base_url=base_url,
                custom_llm_api_key=api_key,
                custom_llm_model=model_name,
                llm_channel_mode="custom",
            )
            return snap, None, f"自定义辅助:{model_name}"

    if mode == "saved":
        saved_id = str(slot.get("savedModelId") or "").strip()
        if saved_id:
            matched = next((x for x in _load_saved_models(user) if str(x.get("id") or "") == saved_id), None)
            if matched and str(matched.get("baseUrl") or "").strip() and str(matched.get("apiKey") or "").strip():
                model_name = str(matched.get("model") or "").strip()
                snap = SimpleNamespace(
                    id="",
                    custom_llm_base_url=str(matched.get("baseUrl") or "").strip().rstrip("/"),
                    custom_llm_api_key=str(matched.get("apiKey") or "").strip(),
                    custom_llm_model=model_name,
                    llm_channel_mode="custom",
                )
                return snap, None, f"已保存模型:{matched.get('name') or model_name}"

    if mode == "official":
        om_id = str(slot.get("officialModelId") or "").strip()
        if om_id:
            om = db.get(OfficialModel, om_id)
            if om is not None and om.is_enabled and (om.api_key or "").strip():
                snap = SimpleNamespace(
                    id="",
                    custom_llm_base_url="",
                    custom_llm_api_key="",
                    custom_llm_model="",
                    llm_channel_mode="official",
                )
                return snap, OfficialModelSnapshot.from_model(om), f"官方模型:{om.display_name}"

    # follow：平滑跟随当前用户酒馆主连接（兼容本机 OAuth 订阅 / 官方模型 / 自定义 Key）
    if getattr(user, "llm_channel_mode", "custom") == "official" and getattr(user, "official_model_id", ""):
        om = db.get(OfficialModel, user.official_model_id)
        if om is not None and om.is_enabled and (om.api_key or "").strip():
            snap = SimpleNamespace(
                id="",
                custom_llm_base_url="",
                custom_llm_api_key="",
                custom_llm_model="",
                llm_channel_mode="official",
            )
            return snap, OfficialModelSnapshot.from_model(om), f"主连接官方:{om.display_name}"

    if chatgpt_plan.for_user(user) or gemini_plan.for_user(user):
        snap = SimpleNamespace(
            id=user.id,
            custom_llm_base_url=getattr(user, "custom_llm_base_url", "") or "",
            custom_llm_api_key=getattr(user, "custom_llm_api_key", "") or "",
            custom_llm_model=getattr(user, "custom_llm_model", "") or "",
            llm_channel_mode=getattr(user, "llm_channel_mode", "custom") or "custom",
        )
        return snap, None, "主连接订阅"

    base_url, api_key, model_name = resolve_llm_credentials(user)
    if (api_key or "").strip():
        snap = SimpleNamespace(
            id="",
            custom_llm_base_url=base_url,
            custom_llm_api_key=api_key,
            custom_llm_model=model_name,
            llm_channel_mode="custom",
        )
        return snap, None, f"主连接:{model_name}"

    return None, None, ""


async def run_aux_llm_completion(
    *,
    user_id: str,
    user_snapshot: SimpleNamespace,
    model_snapshot: Optional[OfficialModelSnapshot],
    messages: List[Dict[str, str]],
    temperature: float = 0.2,
    max_tokens: int = 2048,
    timeout_sec: float = 90.0,
) -> Tuple[str, Optional[Dict[str, Any]]]:
    """安全调用辅助 LLM（自动管理官方模型预扣/结算/释放，并在上游网络等待期间绝不占用 DB 连接）。"""
    request_id = f"memaux_{uuid.uuid4().hex[:16]}"
    held = False
    if model_snapshot is not None:
        with SessionLocal() as db:
            held = reserve(db, user_id, request_id, model_snapshot, messages, max_tokens)

    usage: Dict[str, Any] = {}
    raw_chunks: List[str] = []
    billing: Optional[Dict[str, Any]] = None
    try:
        async with asyncio.timeout(timeout_sec):
            async for delta in stream_llm_completion(
                messages=messages,
                temperature=temperature,
                sampling={"max_tokens": max_tokens},
                user=user_snapshot,
                official_model=model_snapshot,
                usage_out=usage,
            ):
                if delta:
                    raw_chunks.append(delta)
        raw_text = "".join(raw_chunks).strip()
        if model_snapshot is not None:
            with SessionLocal() as db:
                fresh_user = db.get(User, user_id)
                if fresh_user is not None:
                    billing = generation_hub.charge_official_usage(
                        request_id=request_id,
                        held=held,
                        db=db,
                        user=fresh_user,
                        official_model=model_snapshot,
                        prompt_messages=messages,
                        raw_completion=raw_text,
                        usage_out=usage,
                        commit=True,
                    )
                    held = False
        return raw_text, billing
    finally:
        if held:
            try:
                with SessionLocal() as db:
                    release_hold(db, user_id, request_id)
                    db.commit()
            except Exception:
                logger.warning("释放记忆辅助模型预扣失败: %s", request_id)


def resolve_embedding_endpoint_url(raw_url: str) -> str:
    """智能规范化 Embedding URL：支持纯域名、/v1 根路径与完整 /embeddings 路径。"""
    u = str(raw_url or "").strip().rstrip("/")
    if not u:
        return ""
    low = u.lower()
    if low.endswith("/embeddings") or low.endswith("/embed"):
        return u
    if low.endswith("/v1") or low.endswith("/v2") or low.endswith("/openai"):
        return f"{u}/embeddings"
    # 纯域名或无版本号路径（如 https://api.siliconflow.cn）自动补 /v1/embeddings
    from urllib.parse import urlparse

    parsed = urlparse(u)
    if not parsed.path or parsed.path == "/":
        return f"{u}/v1/embeddings"
    return f"{u}/embeddings"


def resolve_rerank_endpoint_url(raw_url: str) -> str:
    """智能规范化 Rerank URL：支持纯域名、/v1 /v2 根路径与完整 /rerank 路径。"""
    u = str(raw_url or "").strip().rstrip("/")
    if not u:
        return ""
    low = u.lower()
    if low.endswith("/rerank") or low.endswith("/reranker"):
        return u
    if low.endswith("/v1") or low.endswith("/v2") or low.endswith("/openai"):
        return f"{u}/rerank"
    from urllib.parse import urlparse

    parsed = urlparse(u)
    if not parsed.path or parsed.path == "/":
        return f"{u}/v1/rerank"
    return f"{u}/rerank"


def _extract_upstream_http_error(resp: httpx.Response) -> str:
    """提取上游向量/重排/模型接口的真实错误详情，避免把 HTML/Cloudflare 页面原样吐给客户端导致网关误判。"""
    code = int(resp.status_code)
    text_preview = ""
    try:
        j = resp.json()
        if isinstance(j, dict):
            err = j.get("error")
            if isinstance(err, dict):
                text_preview = str(err.get("message") or err.get("detail") or err.get("code") or "")
            elif isinstance(err, str):
                text_preview = err
            if not text_preview:
                text_preview = str(j.get("message") or j.get("detail") or j.get("msg") or "")
    except Exception:
        raw_t = (resp.text or "").strip()
        if "<html" in raw_t.lower() or "<!doctype" in raw_t.lower():
            text_preview = "上游服务端返回了错误页面（可能是接口地址有误、服务临时维护或被上游防火墙拦截）"
        else:
            text_preview = raw_t[:180]
    text_preview = text_preview.strip()[:220]
    hint_map = {
        401: "API Key 无效或已过期",
        403: "API Key 无权限或触发上游访问限制",
        404: "接口路径或模型名不存在，请检查 URL 与模型名称",
        429: "上游请求限流或账户余额不足",
    }
    hint = hint_map.get(code, "")
    parts = [f"上游返回 HTTP {code}"]
    if hint:
        parts.append(hint)
    if text_preview and "cloudflare" not in text_preview.lower():
        parts.append(text_preview)
    elif text_preview:
        parts.append("目标反代网关临时不可用")
    return "：".join(parts)


async def fetch_external_embeddings_detailed(
    texts: Sequence[str],
    emb_cfg: Dict[str, Any],
    *,
    timeout_sec: float = 25.0,
    ignore_enabled: bool = False,
) -> Tuple[Optional[List[List[float]]], str, str]:
    """调用 OpenAI / SiliconFlow / 中转站兼容 Embeddings 接口，返回 `(vectors, error_detail, endpoint_url)`。"""
    if not texts:
        return None, "待编码文本为空", ""
    if not ignore_enabled and not emb_cfg.get("enabled"):
        return None, "尚未开启外部 Embedding 开关", ""
    url = resolve_embedding_endpoint_url(str(emb_cfg.get("baseUrl") or ""))
    api_key = str(emb_cfg.get("apiKey") or "").strip()
    model = str(emb_cfg.get("model") or "").strip()
    if not url:
        return None, "请先填写 Embedding 接口地址（如 https://api.siliconflow.cn/v1/embeddings）", ""
    if not api_key:
        return None, "请先填写 Embedding API Key", url
    if not model:
        return None, "请先填写 Embedding 模型名（如 Qwen/Qwen3-Embedding-8B）", url

    headers = {
        "Authorization": f"Bearer {api_key}",
        "Content-Type": "application/json",
        "Accept": "application/json",
        "User-Agent": "MoyuTavern-MemoryClient/2.2",
    }
    vectors: List[List[float]] = []
    try:
        async with httpx.AsyncClient(timeout=timeout_sec, follow_redirects=True) as client:
            for offset in range(0, len(texts), 16):
                batch = [str(t or "")[:2000] for t in texts[offset : offset + 16]]
                resp = await client.post(
                    url,
                    headers=headers,
                    json={"model": model, "input": batch},
                )
                if resp.status_code >= 400:
                    return None, _extract_upstream_http_error(resp), url
                try:
                    body = resp.json()
                except Exception:
                    return None, "上游接口未返回合法 JSON（请确认 URL 指向 /v1/embeddings 而非网页地址）", url
                data = body.get("data") if isinstance(body, dict) else None
                if not isinstance(data, list) or len(data) != len(batch):
                    return None, "上游返回结构不含有效的 data[].embedding 字段", url
                data_sorted = sorted(data, key=lambda x: int(x.get("index", 0)))
                for item in data_sorted:
                    emb = item.get("embedding")
                    if not isinstance(emb, list) or not emb:
                        return None, "上游返回的 embedding 向量为空或非数组", url
                    vectors.append([float(v) for v in emb])
        return vectors, "", url
    except httpx.TimeoutException:
        return None, f"连接上游 Embedding 服务超时（>{int(timeout_sec)}s），请检查网络或更换节点：{url}", url
    except httpx.ConnectError as exc:
        return None, f"无法连接到目标 Embedding 主机（DNS/TLS/网络不通）：{type(exc).__name__}", url
    except Exception as exc:
        logger.warning("外部 Embedding 调用失败：%s", exc)
        return None, f"Embedding 请求异常：{type(exc).__name__}", url


async def fetch_external_embeddings(
    texts: Sequence[str],
    emb_cfg: Dict[str, Any],
    *,
    timeout_sec: float = 25.0,
) -> Optional[List[List[float]]]:
    """调用 OpenAI / SiliconFlow 兼容 /v1/embeddings 接口生成句向量。"""
    vecs, _err, _url = await fetch_external_embeddings_detailed(
        texts,
        emb_cfg,
        timeout_sec=timeout_sec,
        ignore_enabled=False,
    )
    return vecs


async def fetch_external_rerank_detailed(
    query: str,
    documents: Sequence[str],
    rerank_cfg: Dict[str, Any],
    *,
    top_n: int = 30,
    timeout_sec: float = 25.0,
    ignore_enabled: bool = False,
) -> Tuple[Optional[List[Tuple[int, float]]], str, str]:
    """调用 SiliconFlow / Cohere / Jina / 中转站兼容 Rerank 接口，返回 `(ranked, error_detail, endpoint_url)`。"""
    if not query or not documents:
        return None, "重排查询或候选文档为空", ""
    if not ignore_enabled and not rerank_cfg.get("enabled"):
        return None, "尚未开启外部 Rerank 开关", ""
    url = resolve_rerank_endpoint_url(str(rerank_cfg.get("baseUrl") or ""))
    api_key = str(rerank_cfg.get("apiKey") or "").strip()
    model = str(rerank_cfg.get("model") or "").strip()
    if not url:
        return None, "请先填写 Rerank 接口地址（如 https://api.siliconflow.cn/v1/rerank）", ""
    if not api_key:
        return None, "请先填写 Rerank API Key", url
    if not model:
        return None, "请先填写 Rerank 模型名（如 Qwen/Qwen3-Reranker-8B）", url

    headers = {
        "Authorization": f"Bearer {api_key}",
        "Content-Type": "application/json",
        "Accept": "application/json",
        "User-Agent": "MoyuTavern-MemoryClient/2.2",
    }
    try:
        async with httpx.AsyncClient(timeout=timeout_sec, follow_redirects=True) as client:
            resp = await client.post(
                url,
                headers=headers,
                json={
                    "model": model,
                    "query": query[:1500],
                    "documents": [str(d or "")[:1500] for d in documents],
                    "top_n": min(top_n, len(documents)),
                    "return_documents": False,
                },
            )
            if resp.status_code >= 400:
                return None, _extract_upstream_http_error(resp), url
            try:
                body = resp.json()
            except Exception:
                return None, "上游 Rerank 接口未返回合法 JSON（请检查 URL 路径）", url
            results = None
            if isinstance(body, dict):
                results = body.get("results") if isinstance(body.get("results"), list) else body.get("data")
            if not isinstance(results, list):
                return None, "上游返回结构不含有效的 results / data 排序列表", url
            ranked: List[Tuple[int, float]] = []
            for item in results:
                if not isinstance(item, dict):
                    continue
                idx = int(item.get("index", -1))
                score = float(item.get("relevance_score", item.get("score", 0.0)))
                if 0 <= idx < len(documents):
                    ranked.append((idx, round(score, 4)))
            ranked.sort(key=lambda x: x[1], reverse=True)
            if not ranked:
                return None, "上游 Rerank 返回排序列表为空", url
            return ranked, "", url
    except httpx.TimeoutException:
        return None, f"连接上游 Rerank 服务超时（>{int(timeout_sec)}s），请检查网络或更换节点：{url}", url
    except httpx.ConnectError as exc:
        return None, f"无法连接到目标 Rerank 主机（DNS/TLS/网络不通）：{type(exc).__name__}", url
    except Exception as exc:
        logger.warning("外部 Rerank 调用失败：%s", exc)
        return None, f"Rerank 请求异常：{type(exc).__name__}", url


async def fetch_external_rerank(
    query: str,
    documents: Sequence[str],
    rerank_cfg: Dict[str, Any],
    *,
    top_n: int = 30,
    timeout_sec: float = 25.0,
) -> Optional[List[Tuple[int, float]]]:
    """调用 SiliconFlow / Cohere / Jina 兼容 /v1/rerank 接口对候选纪要重排序。"""
    ranked, _err, _url = await fetch_external_rerank_detailed(
        query,
        documents,
        rerank_cfg,
        top_n=top_n,
        timeout_sec=timeout_sec,
        ignore_enabled=False,
    )
    return ranked


async def build_vector_embeddings_for_session(
    db: Session,
    user: User,
    session: ChatSession,
    *,
    force_rebuild: bool = False,
) -> Dict[str, Any]:
    """为当前世界线所有缺失（或过期）向量的纪要建立 Embedding 缓存。"""
    aux = normalize_memory_aux_config(getattr(user, "memory_aux_config_json", "{}"))
    emb_cfg = aux.get("embedding", {})
    if not emb_cfg.get("enabled") or not emb_cfg.get("apiKey"):
        return {"indexed": 0, "skipped": 0, "provider": "none", "message": "未启用外部 Embedding 配置，运行时将自动回退本地语义/混合算法"}

    wl_id = get_active_worldline_id(session)
    rows = load_session_memory_entries(db, session.id, wl_id)
    target_model = str(emb_cfg.get("model") or "")
    need_rows: List[ChatMemoryEntry] = []
    for row in rows:
        if force_rebuild or not (row.embedding_json or "").strip() or row.embedding_model != target_model:
            need_rows.append(row)
    if not need_rows:
        return {"indexed": 0, "skipped": len(rows), "provider": target_model, "message": "所有纪要向量索引均已是最新"}

    texts = [f"{r.title}：{r.summary}" for r in need_rows]
    vectors = await fetch_external_embeddings(texts, emb_cfg)
    if not vectors or len(vectors) != len(need_rows):
        return {"indexed": 0, "skipped": len(rows), "provider": target_model, "error": "Embedding 接口调用失败，请检查地址、密钥与模型名"}

    for row, vec in zip(need_rows, vectors):
        row.embedding_json = json.dumps(vec, separators=(",", ":"))
        row.embedding_model = target_model
        row.updated_at = _now()
    db.commit()
    return {
        "indexed": len(need_rows),
        "skipped": len(rows) - len(need_rows),
        "provider": target_model,
        "message": f"已为 {len(need_rows)} 条纪要构建向量索引",
    }


def get_effective_session_acu_sheets(config: Dict[str, Any]) -> Dict[str, Any]:
    """返回会话当前生效的 ACU `chatSheets` v2 字典（未导入专用模板时自动投影原生多维表）。"""
    acu = config.get("acuSheets")
    if isinstance(acu, dict) and iter_sheets(acu):
        return acu
    return build_default_acu_sheets_from_custom_tables(config.get("customTables") or [])


def _split_story_and_directives(
    entries: List[Dict[str, Any]],
) -> Tuple[List[Dict[str, Any]], List[Dict[str, Any]]]:
    """将结构化记忆条目拆分为「已发生剧情纪要」与「与作者商定的长期写作约定」，避免互相干扰。"""
    story_entries: List[Dict[str, Any]] = []
    directive_entries: List[Dict[str, Any]] = []
    for e in entries:
        if normalize_entry_kind(e.get("entryKind")) == ENTRY_KIND_WRITING_DIRECTIVE:
            directive_entries.append(e)
        else:
            story_entries.append(e)
    return story_entries, directive_entries


def _decorate_vault_texts_with_acu_and_plot(
    *,
    config: Dict[str, Any],
    static_text: str,
    dynamic_text: str,
    directives_text: str = "",
) -> Tuple[str, str]:
    """叠加长期写作约定、ACU 可见表格（跳过 injectIntoWorldbook=False 隐身表）、剧情推进指引与 0TK 策略。"""
    acu_sheets = config.get("acuSheets")
    acu_block = ""
    if isinstance(acu_sheets, dict) and iter_sheets(acu_sheets):
        acu_block = format_acu_sheets_for_prompt(
            acu_sheets,
            isolation_tag=str(config.get("isolationTag") or ""),
            max_chars=4500 if config.get("zeroTkMode") else 7000,
        )
    plot_block = ""
    if config.get("plotAdvanceEnabled", True):
        pa_prompt = str(config.get("plotAdvancePrompt") or "").strip()
        if pa_prompt:
            plot_block = f"【剧情推进指引】\n{pa_prompt}"

    clean_directives = str(directives_text or "").strip()
    if config.get("zeroTkMode"):
        # 0TK 模式下静态区留空，但仍把玩家定下的长期写作约定放入动态区确保始终遵守
        final_static = ""
        dyn_parts = [x for x in (clean_directives, dynamic_text, acu_block, plot_block) if x and x.strip()]
    else:
        final_static = "\n\n".join(x for x in (clean_directives, static_text) if x and x.strip())
        dyn_parts = [x for x in (dynamic_text, acu_block, plot_block) if x and x.strip()]
    return final_static, "\n\n".join(dyn_parts)


def _recall_sync_for_turn(
    *,
    config: Dict[str, Any],
    entries: List[Dict[str, Any]],
    query_text: str,
) -> Dict[str, Any]:
    """同步零阻塞召回（适用于 hybrid / classic，或预览回退）。"""
    mode = str(config.get("recallMode") or "hybrid")
    if not config.get("masterEnabled", True):
        return {
            "mode": mode,
            "effectiveMode": "disabled",
            "staticText": "",
            "dynamicText": "",
            "selectedEntries": [],
            "directiveEntries": [],
            "hits": [],
            "fallbackReason": "数据库接管总开关已关闭",
        }

    story_entries, directive_entries = _split_story_and_directives(entries)
    directives_block = format_writing_directives_for_prompt(directive_entries)

    tables = config.get("customTables") or []
    has_acu = isinstance(config.get("acuSheets"), dict) and bool(iter_sheets(config["acuSheets"]))
    # 若已加载完整 ACU 模板，仅以 ACU 可见表为准，避免与默认 3 张通用空表重复注入
    static_tables = "" if has_acu else format_custom_tables_for_prompt(tables, inject_mode="static")
    dynamic_tables = "" if has_acu else format_custom_tables_for_prompt(tables, inject_mode="dynamic")
    plot_on = config.get("plotAdvanceEnabled", True)

    if mode == "classic":
        if plot_on:
            macro, recent, hits = recall_entries_classic(
                story_entries,
                macro_summary=config.get("macroSummary", ""),
                keep_recent=int(config.get("classicKeepRecent", 15)),
            )
            static_mem = format_memory_entries_for_prompt(
                recent,
                macro_summary=macro,
                mode_label=RECALL_MODE_META["classic"]["name"],
            )
        else:
            recent, hits, static_mem = [], [], ""
        static_combined = "\n\n".join(x for x in (static_mem, static_tables) if x)
        final_static, final_dynamic = _decorate_vault_texts_with_acu_and_plot(
            config=config,
            static_text=static_combined,
            dynamic_text=dynamic_tables,
            directives_text=directives_block,
        )
        return {
            "mode": "classic",
            "effectiveMode": "classic",
            "staticText": final_static,
            "dynamicText": final_dynamic,
            "selectedEntries": recent,
            "directiveEntries": directive_entries,
            "hits": hits,
            "fallbackReason": "",
        }

    if plot_on:
        selected, hits = recall_entries_hybrid(
            story_entries,
            query_text,
            top_k=int(config.get("recallTopK", 20)),
            min_score=float(config.get("hybridMinScore", 0.18)),
            mmr_lambda=float(config.get("hybridMmrLambda", 0.78)),
        )
        dyn_mem = format_memory_entries_for_prompt(
            selected,
            mode_label=RECALL_MODE_META["hybrid"]["name"],
        )
    else:
        selected, hits, dyn_mem = [], [], ""
    dyn_combined = "\n\n".join(x for x in (dyn_mem, dynamic_tables) if x)
    final_static, final_dynamic = _decorate_vault_texts_with_acu_and_plot(
        config=config,
        static_text=static_tables,
        dynamic_text=dyn_combined,
        directives_text=directives_block,
    )
    return {
        "mode": mode,
        "effectiveMode": "hybrid",
        "staticText": final_static,
        "dynamicText": final_dynamic,
        "selectedEntries": selected,
        "directiveEntries": directive_entries,
        "hits": hits,
        "fallbackReason": "" if mode == "hybrid" else "sync_preview_fallback",
    }


async def resolve_vault_memory_for_turn_async(
    db: Session,
    user: User,
    session: ChatSession,
    *,
    history_messages: Sequence[Dict[str, str]],
    allow_remote_calls: bool = True,
) -> Dict[str, Any]:
    """为本轮对话执行结构化记忆库召回（完整支持五种召回模式 + 奶·数据库 ACU 表格注入 + 失败自动平滑回退混合算法）。"""
    aux = normalize_memory_aux_config(getattr(user, "memory_aux_config_json", "{}"))
    config = normalize_memory_db_config(
        getattr(session, "memory_db_json", "{}"),
        default_recall_mode=aux.get("defaultRecallMode", "hybrid"),
    )
    if not config.get("masterEnabled", True):
        return {
            "mode": config["recallMode"],
            "effectiveMode": "disabled",
            "staticText": "",
            "dynamicText": "",
            "selectedEntries": [],
            "hits": [],
            "fallbackReason": "数据库接管总开关已关闭",
        }

    wl_id = get_active_worldline_id(session)
    orm_rows = load_session_memory_entries(db, session.id, wl_id)
    entries = [serialize_memory_entry(r) for r in orm_rows]
    tables = config.get("customTables") or []
    has_table_rows = any((t.get("enabled") is not False) and (t.get("rows") or []) for t in tables)
    acu_sheets = config.get("acuSheets")
    has_acu_rows = isinstance(acu_sheets, dict) and any(
        len(sh.get("content") or []) >= 2 and (sh.get("exportConfig") or {}).get("injectIntoWorldbook") is not False
        for _, sh in iter_sheets(acu_sheets)
    )
    has_plot_prompt = bool(config.get("plotAdvanceEnabled", True) and str(config.get("plotAdvancePrompt") or "").strip())

    if not entries and not config.get("macroSummary", "").strip() and not has_table_rows and not has_acu_rows and not has_plot_prompt:
        return {
            "mode": config["recallMode"],
            "effectiveMode": config["recallMode"],
            "staticText": "",
            "dynamicText": "",
            "selectedEntries": [],
            "hits": [],
            "fallbackReason": "",
        }

    # 拼装查询上下文：本轮用户输入 + 最近 2 轮对话（与文档混合算法规范对齐）
    recent_slice = [m for m in history_messages[-5:] if (m.get("content") or "").strip()]
    last_user_msg = next((m["content"] for m in reversed(history_messages) if m.get("role") == "user"), "")
    query_text = "\n".join(clean_story_text_for_extraction(m.get("content", ""))[:600] for m in recent_slice)
    mode = config["recallMode"]

    if mode in ("classic", "hybrid") or not allow_remote_calls or not config.get("plotAdvanceEnabled", True):
        return _recall_sync_for_turn(config=config, entries=entries, query_text=query_text)

    story_orm_rows = [
        r for r in orm_rows if normalize_entry_kind(getattr(r, "entry_kind", ENTRY_KIND_STORY)) != ENTRY_KIND_WRITING_DIRECTIVE
    ]
    story_entries, directive_entries = _split_story_and_directives(entries)
    directives_block = format_writing_directives_for_prompt(directive_entries)

    has_acu = isinstance(acu_sheets, dict) and bool(iter_sheets(acu_sheets))
    static_tables = "" if has_acu else format_custom_tables_for_prompt(tables, inject_mode="static")
    dynamic_tables = "" if has_acu else format_custom_tables_for_prompt(tables, inject_mode="dynamic")
    top_k = int(config.get("recallTopK", 20))

    # 若当前仅有写作约定/表格而尚无剧情纪要，直接输出无需白调远程召回接口
    if not story_entries:
        final_static, final_dynamic = _decorate_vault_texts_with_acu_and_plot(
            config=config,
            static_text=static_tables,
            dynamic_text=dynamic_tables,
            directives_text=directives_block,
        )
        return {
            "mode": mode,
            "effectiveMode": mode,
            "staticText": final_static,
            "dynamicText": final_dynamic,
            "selectedEntries": [],
            "directiveEntries": directive_entries,
            "hits": [],
            "fallbackReason": "",
        }

    # ────────────── 模式 2：向量表格模式（vector） ──────────────
    if mode == "vector":
        vec_top_k = max(top_k, 30)
        if len(story_entries) <= vec_top_k:
            ordered = sorted(story_entries, key=lambda x: x["entryIndex"])
            dyn_mem = format_memory_entries_for_prompt(ordered, mode_label="向量表格模式")
            final_static, final_dynamic = _decorate_vault_texts_with_acu_and_plot(
                config=config,
                static_text=static_tables,
                dynamic_text="\n\n".join(x for x in (dyn_mem, dynamic_tables) if x),
                directives_text=directives_block,
            )
            return {
                "mode": "vector",
                "effectiveMode": "vector",
                "staticText": final_static,
                "dynamicText": final_dynamic,
                "selectedEntries": ordered,
                "directiveEntries": directive_entries,
                "hits": [{"id": e["id"], "entryIndex": e["entryIndex"], "title": e["title"], "score": 1.0, "reason": "纪要少于30条全量注入"} for e in ordered],
                "fallbackReason": "",
            }

        ranked_pairs: List[Tuple[int, float]] = []
        emb_cfg = aux.get("embedding", {})
        if emb_cfg.get("enabled") and emb_cfg.get("apiKey"):
            q_vecs = await fetch_external_embeddings([query_text or last_user_msg], emb_cfg)
            if q_vecs:
                q_vec = q_vecs[0]
                target_model = str(emb_cfg.get("model") or "")
                missing_idx = [
                    i for i, r in enumerate(story_orm_rows)
                    if not (r.embedding_json or "").strip() or r.embedding_model != target_model
                ]
                if missing_idx:
                    new_vecs = await fetch_external_embeddings(
                        [f"{story_orm_rows[i].title}：{story_orm_rows[i].summary}" for i in missing_idx],
                        emb_cfg,
                    )
                    if new_vecs and len(new_vecs) == len(missing_idx):
                        for i, vec in zip(missing_idx, new_vecs):
                            story_orm_rows[i].embedding_json = json.dumps(vec, separators=(",", ":"))
                            story_orm_rows[i].embedding_model = target_model
                        db.commit()
                for i, r in enumerate(story_orm_rows):
                    if (r.embedding_json or "").strip():
                        try:
                            vec = json.loads(r.embedding_json)
                            ranked_pairs.append((i, cosine_similarity(q_vec, vec)))
                        except Exception:
                            pass
                ranked_pairs.sort(key=lambda x: x[1], reverse=True)

        # 若无外部 Embedding，自动尝试本地 ONNX 语义模型
        if not ranked_pairs:
            local_ranked = rank_semantic_with_scores(
                query_text or last_user_msg,
                [f"{e['title']}：{e['summary']}" for e in story_entries],
            )
            ranked_pairs = [(idx, float(sc)) for idx, sc in local_ranked]

        if not ranked_pairs:
            fb = _recall_sync_for_turn(config={**config, "recallMode": "hybrid"}, entries=entries, query_text=query_text)
            fb["mode"] = "vector"
            fb["fallbackReason"] = "未配置可用 Embedding 服务，已自动平滑回退混合算法召回"
            return fb

        coarse = ranked_pairs[: min(60, len(ranked_pairs))]
        rerank_cfg = aux.get("rerank", {})
        if rerank_cfg.get("enabled") and rerank_cfg.get("apiKey"):
            coarse_docs = [f"{story_entries[i]['title']}：{story_entries[i]['summary']}" for i, _ in coarse]
            rr = await fetch_external_rerank(query_text or last_user_msg, coarse_docs, rerank_cfg, top_n=vec_top_k)
            if rr:
                final_pairs = [(coarse[pos][0], score) for pos, score in rr[:vec_top_k]]
            else:
                final_pairs = coarse[:vec_top_k]
        else:
            final_pairs = coarse[:vec_top_k]

        final_pairs.sort(key=lambda pair: story_entries[pair[0]]["entryIndex"])
        selected = [story_entries[i] for i, _ in final_pairs]
        hits = [
            {
                "id": story_entries[i]["id"],
                "entryIndex": story_entries[i]["entryIndex"],
                "title": story_entries[i]["title"],
                "score": round(score, 3),
                "reason": "向量语义+重排召回" if rerank_cfg.get("enabled") else "向量语义召回",
            }
            for i, score in final_pairs
        ]
        dyn_mem = format_memory_entries_for_prompt(selected, mode_label="向量表格模式")
        final_static, final_dynamic = _decorate_vault_texts_with_acu_and_plot(
            config=config,
            static_text=static_tables,
            dynamic_text="\n\n".join(x for x in (dyn_mem, dynamic_tables) if x),
            directives_text=directives_block,
        )
        return {
            "mode": "vector",
            "effectiveMode": "vector",
            "staticText": final_static,
            "dynamicText": final_dynamic,
            "selectedEntries": selected,
            "directiveEntries": directive_entries,
            "hits": hits,
            "fallbackReason": "",
        }

    # ────────────── 模式 3 & 4：LLM 逻辑召回 / 交火模式 ──────────────
    candidates = list(story_entries)
    stage_note = "LLM 逻辑召回"
    if mode == "crossfire":
        threshold = int(config.get("crossfireThreshold", 200))
        recent_keep = int(config.get("crossfireRecentKeep", 50))
        if len(story_entries) >= threshold:
            # 保底最近 50 条 + 较旧纪要向量/混合粗筛 + Rerank 收敛至 200 条目录
            recent_tail = story_entries[-recent_keep:]
            older_pool = story_entries[:-recent_keep]
            older_budget = max(20, 200 - len(recent_tail))
            older_selected, _ = recall_entries_hybrid(
                older_pool,
                query_text,
                top_k=older_budget,
                min_score=0.05,
                mmr_lambda=0.85,
            )
            rerank_cfg = aux.get("rerank", {})
            if rerank_cfg.get("enabled") and rerank_cfg.get("apiKey") and older_selected:
                rr = await fetch_external_rerank(
                    query_text or last_user_msg,
                    [f"{e['title']}：{e['summary']}" for e in older_selected],
                    rerank_cfg,
                    top_n=older_budget,
                )
                if rr:
                    older_selected = [older_selected[pos] for pos, _ in rr]
            seen_ids = {e["id"] for e in recent_tail}
            merged_cands = [e for e in older_selected if e["id"] not in seen_ids] + recent_tail
            merged_cands.sort(key=lambda x: x["entryIndex"])
            candidates = merged_cands[:200]
            stage_note = f"交火模式（粗筛 {len(candidates)} → LLM 精选）"
        else:
            stage_note = f"交火模式（未达 {threshold} 门槛，直接 LLM 精选）"

    user_snap, model_snap, _label = resolve_aux_llm_target(db, user, purpose="recall")
    if user_snap is None:
        fb = _recall_sync_for_turn(config={**config, "recallMode": "hybrid"}, entries=entries, query_text=query_text)
        fb["mode"] = mode
        fb["fallbackReason"] = "未配置可用召回模型，已自动平滑回退混合算法召回"
        return fb

    prompts = build_llm_logic_recall_prompt(
        candidates=candidates,
        user_input=last_user_msg,
        recent_dialogue=query_text,
        top_k=top_k,
    )
    try:
        raw, _billing = await run_aux_llm_completion(
            user_id=user.id,
            user_snapshot=user_snap,
            model_snapshot=model_snap,
            messages=prompts,
            temperature=0.1,
            max_tokens=512,
            timeout_sec=35.0,
        )
        parsed = extract_json_object_from_llm(raw)
        raw_indices = parsed.get("selectedIndices") if isinstance(parsed, dict) else None
        reason_text = str(parsed.get("reason") or stage_note)[:120] if isinstance(parsed, dict) else stage_note
        if not isinstance(raw_indices, list):
            raise ValueError("召回模型未返回有效 selectedIndices")
        wanted: Set[int] = set()
        for val in raw_indices[:top_k]:
            try:
                wanted.add(int(str(val).lstrip("#").strip()))
            except (TypeError, ValueError):
                continue
        selected = [e for e in candidates if e["entryIndex"] in wanted]
        if not selected:
            raise ValueError("召回编码未命中候选目录")
        selected.sort(key=lambda x: x["entryIndex"])
        hits = [
            {
                "id": e["id"],
                "entryIndex": e["entryIndex"],
                "title": e["title"],
                "score": 1.0,
                "reason": reason_text,
            }
            for e in selected
        ]
        dyn_mem = format_memory_entries_for_prompt(selected, mode_label=stage_note)
        final_static, final_dynamic = _decorate_vault_texts_with_acu_and_plot(
            config=config,
            static_text=static_tables,
            dynamic_text="\n\n".join(x for x in (dyn_mem, dynamic_tables) if x),
            directives_text=directives_block,
        )
        return {
            "mode": mode,
            "effectiveMode": mode,
            "staticText": final_static,
            "dynamicText": final_dynamic,
            "selectedEntries": selected,
            "directiveEntries": directive_entries,
            "hits": hits,
            "fallbackReason": "",
        }
    except Exception as exc:
        logger.warning("LLM 逻辑/交火召回异常，平滑降级混合算法：%s", exc)
        fb = _recall_sync_for_turn(config={**config, "recallMode": "hybrid"}, entries=entries, query_text=query_text)
        fb["mode"] = mode
        fb["fallbackReason"] = f"召回模型异常({type(exc).__name__})，已平滑降级混合算法"
        return fb


def _extract_msg_text(msg: ChatMessageEntity) -> str:
    try:
        branches = json.loads(msg.branches_json or '[""]')
        if not isinstance(branches, list) or not branches:
            return ""
        idx = max(0, min(int(msg.active_branch_index or 0), len(branches) - 1))
        return str(branches[idx] or "").strip()
    except Exception:
        return ""


async def extract_memory_for_range(
    db: Session,
    user: User,
    session: ChatSession,
    character: Character,
    *,
    start_seq: Optional[int] = None,
    end_seq: Optional[int] = None,
    use_llm: bool = True,
    respect_skip_latest: bool = False,
) -> Dict[str, Any]:
    """对指定楼层区间执行结构化填表提取（写入 ChatMemoryEntry + 增量更新多维表）。"""
    aux = normalize_memory_aux_config(getattr(user, "memory_aux_config_json", "{}"))
    config = normalize_memory_db_config(
        getattr(session, "memory_db_json", "{}"),
        default_recall_mode=aux.get("defaultRecallMode", "hybrid"),
    )
    wl_id = get_active_worldline_id(session)
    all_rows = list(
        db.scalars(
            select(ChatMessageEntity)
            .where(ChatMessageEntity.chat_id == session.id, ChatMessageEntity.status == "done")
            .order_by(ChatMessageEntity.seq.asc())
        ).all()
    )
    if not all_rows:
        return {"created": 0, "tablesUpdated": False, "lastExtractedSeq": config["lastExtractedSeq"], "usedLlm": False}

    effective_rows = all_rows
    if respect_skip_latest and config["skipLatestTurns"] > 0:
        # 按 AI 回复楼层跳过最新 N 轮（防重 Roll 核心策略）
        ai_seqs = [r.seq for r in all_rows if r.role == "assistant"]
        if len(ai_seqs) <= config["skipLatestTurns"]:
            return {"created": 0, "tablesUpdated": False, "lastExtractedSeq": config["lastExtractedSeq"], "usedLlm": False, "skippedForRerollGuard": True}
        cutoff_seq = ai_seqs[-(config["skipLatestTurns"] + 1)]
        effective_rows = [r for r in all_rows if r.seq <= cutoff_seq]

    if start_seq is not None:
        effective_rows = [r for r in effective_rows if r.seq >= start_seq]
    else:
        effective_rows = [r for r in effective_rows if r.seq > config["lastExtractedSeq"]]
    if end_seq is not None:
        effective_rows = [r for r in effective_rows if r.seq <= end_seq]

    dialogue_slice = [
        {"seq": int(r.seq or 0), "role": r.role, "content": _extract_msg_text(r)}
        for r in effective_rows
        if _extract_msg_text(r) and _extract_msg_text(r) != "（已中断生成）"
    ]
    if not dialogue_slice:
        return {"created": 0, "tablesUpdated": False, "lastExtractedSeq": config["lastExtractedSeq"], "usedLlm": False}

    # 按 batchTurns 分批处理（1 轮 ≈ 2 条消息），避免一次性输入太长
    batch_msg_size = max(4, int(config.get("batchTurns", 3)) * 2)
    existing_orm = load_session_memory_entries(db, session.id, wl_id)
    next_index = (max((int(r.entry_index or 0) for r in existing_orm), default=0)) + 1
    existing_serialized = [serialize_memory_entry(r) for r in existing_orm]

    user_snap, model_snap, _label = resolve_aux_llm_target(db, user, purpose="extract") if use_llm else (None, None, "")
    identity_profiles = normalize_identity_profiles(config.get("identityProfiles"))
    created_entries: List[Dict[str, Any]] = []
    tables_updated = False
    used_llm = False
    skipped_ooc_batches = 0
    directives_created = 0
    stories_created = 0
    existing_directive_sigs = {
        "".join(str(e.get("summary") or "").split()).lower()
        for e in existing_serialized
        if normalize_entry_kind(e.get("entryKind")) == ENTRY_KIND_WRITING_DIRECTIVE
    }

    for offset in range(0, len(dialogue_slice), batch_msg_size):
        batch = dialogue_slice[offset : offset + batch_msg_size]
        b_start = batch[0]["seq"]
        b_end = batch[-1]["seq"]
        parsed_entries: List[Dict[str, Any]] = []
        table_patch: Optional[Dict[str, Any]] = None
        llm_succeeded = False
        batch_skipped_reason = ""

        if user_snap is not None:
            prompts = build_extraction_prompt(
                char_name=character.name,
                user_name=user.nickname or "旅人",
                dialogue_slice=batch,
                existing_entries=existing_serialized,
                custom_tables=config["customTables"],
                include_recall_tags=True,
                include_tags=config.get("extractTagsInclude") or (),
                exclude_tags=config.get("extractTagsExclude") or (),
                identity_profiles=identity_profiles,
            )
            try:
                raw, _billing = await run_aux_llm_completion(
                    user_id=user.id,
                    user_snapshot=user_snap,
                    model_snapshot=model_snap,
                    messages=prompts,
                    temperature=0.2,
                    max_tokens=2048,
                    timeout_sec=75.0,
                )
                obj = extract_json_object_from_llm(raw)
                if isinstance(obj, dict):
                    used_llm = True
                    llm_succeeded = True
                    batch_skipped_reason = str(obj.get("skippedReason") or "").strip()[:160]
                    raw_ents = obj.get("entries")
                    batch_has_real_story = bool(
                        filter_story_dialogue_for_tables(
                            batch,
                            char_name=character.name,
                            identity_profiles=identity_profiles,
                        )
                    )
                    if isinstance(raw_ents, list):
                        for item in raw_ents[:6]:
                            if not isinstance(item, dict) or not str(item.get("summary") or "").strip():
                                continue
                            raw_kind = normalize_entry_kind(item.get("entryKind") or item.get("entry_kind"))
                            cleaned = sanitize_entry_payload(
                                title=str(item.get("title") or "").strip(),
                                summary=str(item.get("summary") or "").strip(),
                                recall_tags=item.get("recallTags") or [],
                                entities=item.get("entities") or [],
                                entry_kind=raw_kind,
                                char_name=character.name,
                                user_name=user.nickname or "",
                                identity_profiles=identity_profiles,
                            )
                            if cleaned["action"] == "drop_ooc":
                                continue
                            # 源楼层零真实剧情兜底防线：防止弱辅助模型强行将整批纯场外脑暴编成 story
                            if cleaned["entryKind"] == ENTRY_KIND_STORY and not batch_has_real_story:
                                continue
                            parsed_entries.append(
                                {
                                    "entryKind": cleaned["entryKind"],
                                    "sourceStartSeq": int(item.get("sourceStartSeq") or b_start),
                                    "sourceEndSeq": int(item.get("sourceEndSeq") or b_end),
                                    "title": cleaned["title"],
                                    "summary": cleaned["summary"],
                                    "recallTags": cleaned["recallTags"],
                                    "entities": cleaned["entities"],
                                    "importance": item.get("importance") or (5 if cleaned["entryKind"] == ENTRY_KIND_WRITING_DIRECTIVE else 3),
                                }
                            )
                    if isinstance(obj.get("tableUpdates"), dict):
                        # 仅当本批包含实际发生剧情时才允许更新剧情多维表，防止纯场外讨论污染表格
                        if batch_has_real_story or any(
                            normalize_entry_kind(x.get("entryKind")) == ENTRY_KIND_STORY for x in parsed_entries
                        ):
                            table_patch = obj["tableUpdates"]
            except Exception as exc:
                logger.warning("记忆库 LLM 填表失败，改用本地启发式兜底：%s", exc)

        # 关键修复：只有 LLM 未配置或调用/解析失败时才回退本地兜底！
        # 若 LLM 已成功解析且有意返回 entries=[]（如本批全为纯场外作者脑暴），绝不强塞假纪要！
        if not llm_succeeded:
            fallbacks = build_offline_heuristic_entries(
                batch,
                char_name=character.name,
                user_name=user.nickname or "旅人",
                include_tags=config.get("extractTagsInclude") or (),
                exclude_tags=config.get("extractTagsExclude") or (),
                identity_profiles=identity_profiles,
            )
            parsed_entries.extend(fallbacks)

        if not parsed_entries:
            skipped_ooc_batches += 1
            reason_note = batch_skipped_reason or "本批为纯场外作者讨论/剧情脑暴草案，未实际发生剧情"
            append_memory_runtime_log(
                config,
                level="info",
                stage="extract",
                message=f"跳过楼层 L{b_start}-L{b_end}：{reason_note}",
            )

        for item in parsed_entries:
            entry_kind = normalize_entry_kind(item.get("entryKind"))
            summary_str = str(item.get("summary") or "").strip()[:1200]
            if not summary_str:
                continue
            if entry_kind == ENTRY_KIND_WRITING_DIRECTIVE:
                sig = "".join(summary_str.split()).lower()
                if sig in existing_directive_sigs:
                    continue
                existing_directive_sigs.add(sig)
                directives_created += 1
                default_title = f"L{b_start}-L{b_end} 作者写作约定"
                imp = max(4, min(5, int(item.get("importance") or 5)))
            else:
                stories_created += 1
                default_title = f"L{b_start}-L{b_end} 剧情纪要"
                imp = max(1, min(5, int(item.get("importance") or 3)))

            ent_row = ChatMemoryEntry(
                chat_id=session.id,
                worldline_id=wl_id,
                entry_index=next_index,
                source_start_seq=int(item.get("sourceStartSeq") or b_start),
                source_end_seq=int(item.get("sourceEndSeq") or b_end),
                title=str(item.get("title") or default_title).strip()[:160],
                summary=summary_str,
                entry_kind=entry_kind,
                recall_tags_json=json.dumps(item.get("recallTags") or [], ensure_ascii=False),
                entities_json=json.dumps(item.get("entities") or [], ensure_ascii=False),
                importance=imp,
                locked=False,
                archived_in_macro=False,
            )
            db.add(ent_row)
            db.flush()
            ser = serialize_memory_entry(ent_row)
            created_entries.append(ser)
            existing_serialized.append(ser)
            next_index += 1

        if table_patch:
            config["customTables"] = apply_table_updates(
                config["customTables"],
                table_patch,
                source_seq=b_end,
            )
            tables_updated = True

        config["lastExtractedSeq"] = max(config["lastExtractedSeq"], b_end)

    skip_note = f"，跳过纯场外讨论 {skipped_ooc_batches} 批" if skipped_ooc_batches else ""
    dir_note = f"（含写作约定 {directives_created} 条）" if directives_created else ""
    append_memory_runtime_log(
        config,
        level="info",
        stage="extract",
        message=f"完成结构化纪要填表：新增 {len(created_entries)} 条{dir_note}（{'辅助LLM' if used_llm else '本地兜底'}）{skip_note}，推进至楼层 #{config['lastExtractedSeq']}",
    )
    session.memory_db_json = json.dumps(config, ensure_ascii=False)
    session.memory_version += 1
    db.commit()

    sql_fill_res: Optional[Dict[str, Any]] = None
    if (
        use_llm
        and config.get("storageEngine") == "sqlite"
        and isinstance(config.get("acuSheets"), dict)
        and iter_sheets(config["acuSheets"])
    ):
        story_tail = filter_story_dialogue_for_tables(
            dialogue_slice[-max(4, int(config.get("contextDepth", 6))):],
            char_name=character.name,
            identity_profiles=identity_profiles,
        )
        if story_tail:
            sql_fill_res = await fill_acu_sheets_sql_async(
                db,
                user,
                session,
                character,
                recent_messages=story_tail,
                init_only=False,
                use_llm=True,
            )
            if sql_fill_res.get("changedTables"):
                tables_updated = True
        else:
            sql_fill_res = {
                "ok": True,
                "executed": 0,
                "failed": 0,
                "changedTables": [],
                "errors": [],
                "skippedOoc": True,
                "message": "近期楼层为场外作者讨论，跳过数据库表格更新",
            }

    return {
        "created": len(created_entries),
        "storiesCreated": stories_created,
        "directivesCreated": directives_created,
        "skippedOocBatches": skipped_ooc_batches,
        "entries": created_entries,
        "tablesUpdated": tables_updated,
        "lastExtractedSeq": config["lastExtractedSeq"],
        "usedLlm": used_llm,
        "sqlFill": sql_fill_res,
    }


async def fill_acu_sheets_sql_async(
    db: Session,
    user: User,
    session: ChatSession,
    character: Character,
    *,
    recent_messages: Optional[Sequence[Dict[str, Any]]] = None,
    init_only: bool = False,
    target_uids: Optional[Sequence[str]] = None,
    use_llm: bool = True,
    ignore_frequency: bool = False,
) -> Dict[str, Any]:
    """奶·数据库 SQL 模式填表引擎（支持初始化空表、增量 SQL 填表、写者分离强制拦截与 CHECK 失败 1 次自愈重试）。"""
    aux = normalize_memory_aux_config(getattr(user, "memory_aux_config_json", "{}"))
    config = normalize_memory_db_config(
        getattr(session, "memory_db_json", "{}"),
        default_recall_mode=aux.get("defaultRecallMode", "hybrid"),
    )
    acu_sheets = config.get("acuSheets")
    if not isinstance(acu_sheets, dict) or not iter_sheets(acu_sheets):
        return {"ok": False, "executed": 0, "failed": 0, "changedTables": [], "errors": ["当前会话尚未载入奶·数据库模板"]}

    all_done = list(
        db.scalars(
            select(ChatMessageEntity)
            .where(ChatMessageEntity.chat_id == session.id, ChatMessageEntity.status == "done")
            .order_by(ChatMessageEntity.seq.asc())
        ).all()
    )
    turn_num = max(1, sum(1 for r in all_done if r.role == "assistant"))
    writable_uids = get_llm_writable_sheet_uids(
        acu_sheets,
        turn_number=turn_num,
        ignore_frequency=ignore_frequency or init_only,
        target_uids=target_uids,
    )
    if init_only:
        writable_uids = {
            uid
            for uid in writable_uids
            if len((acu_sheets.get(uid) or {}).get("content") or []) < 2
        }
    if not writable_uids:
        return {"ok": True, "executed": 0, "failed": 0, "changedTables": [], "errors": [], "message": "本轮没有需要更新的可写表"}

    if recent_messages is None:
        depth = max(2, int(config.get("contextDepth", 6)))
        recent_messages = [
            {"seq": int(r.seq or 0), "role": r.role, "content": _extract_msg_text(r)}
            for r in all_done[-depth:]
            if _extract_msg_text(r)
        ]

    # 过滤掉纯场外作者讨论/脑暴草案，并对混合楼层做句子级元叙事剥离，防止未发生方案污染 ACU 剧情表
    identity_profiles = normalize_identity_profiles(config.get("identityProfiles"))
    filtered_recent = filter_story_dialogue_for_tables(
        recent_messages,
        char_name=character.name,
        identity_profiles=identity_profiles,
    )
    if not init_only and recent_messages and not filtered_recent:
        append_memory_runtime_log(
            config,
            level="info",
            stage="sql_fill",
            message="本轮近期楼层均为场外作者讨论/脑暴草案，跳过 SQL 数据库表格更新",
        )
        session.memory_db_json = json.dumps(config, ensure_ascii=False)
        db.commit()
        return {
            "ok": True,
            "executed": 0,
            "failed": 0,
            "changedTables": [],
            "errors": [],
            "skippedOoc": True,
            "message": "本轮近期楼层均为场外作者讨论，已跳过 SQL 填表",
        }
    recent_messages = filtered_recent if filtered_recent else recent_messages

    if not use_llm:
        return {"ok": True, "executed": 0, "failed": 0, "changedTables": [], "errors": [], "message": "未启用 LLM 填表"}

    user_snap, model_snap, _label = resolve_aux_llm_target(db, user, purpose="extract")
    if user_snap is None:
        append_memory_runtime_log(config, level="warn", stage="sql_fill", message="未配置可用辅助模型，跳过 SQL 模式填表")
        session.memory_db_json = json.dumps(config, ensure_ascii=False)
        db.commit()
        return {"ok": False, "executed": 0, "failed": 0, "changedTables": [], "errors": ["未配置可用辅助模型"]}

    ordered_writable = [uid for uid, _ in iter_sheets(acu_sheets) if uid in writable_uids]
    # 超过 6 张可写表（如 Aphrodite 24 表模板）自动按每批 6 张表并发执行，大幅提速并彻底避免超时
    batch_size = 6
    uid_batches: List[Set[str]] = (
        [set(ordered_writable[i : i + batch_size]) for i in range(0, len(ordered_writable), batch_size)]
        if len(ordered_writable) > batch_size
        else [set(ordered_writable)]
    )
    sem = asyncio.Semaphore(3)
    per_call_timeout = 55.0 if len(uid_batches) > 1 else 80.0
    char_name_val = character.name
    user_nick_val = user.nickname or "旅人"
    user_id_val = user.id

    async def _run_single_sql_batch(batch_uids: Set[str]) -> Dict[str, Any]:
        async with sem:
            local_sheets = copy.deepcopy(acu_sheets)
            retry_errors: Optional[List[str]] = None
            batch_logs: List[Tuple[str, str]] = []
            last_res: Dict[str, Any] = {
                "executed": 0,
                "failed": 0,
                "errors": [],
                "changedTables": [],
                "sheets": local_sheets,
            }
            for attempt in range(2):
                prompts = build_acu_sql_fill_prompt(
                    local_sheets,
                    recent_messages=recent_messages,
                    character_name=char_name_val,
                    user_name=user_nick_val,
                    writable_uids=batch_uids,
                    init_only=init_only,
                    retry_errors=retry_errors,
                    identity_profiles=identity_profiles,
                )
                try:
                    raw, _billing = await run_aux_llm_completion(
                        user_id=user_id_val,
                        user_snapshot=user_snap,
                        model_snapshot=model_snap,
                        messages=prompts,
                        temperature=0.15,
                        max_tokens=2560 if len(uid_batches) > 1 else 3072,
                        timeout_sec=per_call_timeout,
                    )
                except Exception as exc:
                    msg = f"SQL 模式辅助模型调用异常：{exc}"
                    batch_logs.append(("error", msg))
                    return {
                        "batchUids": batch_uids,
                        "executed": last_res["executed"],
                        "failed": last_res["failed"] + 1,
                        "errors": [*last_res["errors"], msg],
                        "changedTables": last_res["changedTables"],
                        "sheets": local_sheets,
                        "logs": batch_logs,
                    }

                sql_block = extract_sql_from_llm(raw)
                if not sql_block:
                    return {
                        "batchUids": batch_uids,
                        "executed": last_res["executed"],
                        "failed": last_res["failed"],
                        "errors": last_res["errors"],
                        "changedTables": last_res["changedTables"],
                        "sheets": local_sheets,
                        "logs": batch_logs,
                    }

                exec_res = execute_sql_statements_on_sheets(
                    local_sheets,
                    sql_block,
                    allow_write=True,
                    writable_uids=batch_uids,
                )
                local_sheets = exec_res["sheets"]
                last_res = exec_res
                if exec_res["failed"] == 0:
                    break
                retry_errors = exec_res["errors"]
                batch_logs.append(
                    (
                        "warn",
                        f"第 {attempt + 1} 次 SQL 执行有 {exec_res['failed']} 条约束报错，准备自愈重试：{retry_errors[0][:120] if retry_errors else ''}",
                    )
                )

            return {
                "batchUids": batch_uids,
                "executed": last_res["executed"],
                "failed": last_res["failed"],
                "errors": last_res["errors"],
                "changedTables": last_res["changedTables"],
                "sheets": local_sheets,
                "logs": batch_logs,
            }

    if len(uid_batches) == 1:
        batch_results = [await _run_single_sql_batch(uid_batches[0])]
    else:
        batch_results = list(await asyncio.gather(*(_run_single_sql_batch(bu) for bu in uid_batches)))

    cur_sheets = copy.deepcopy(acu_sheets)
    total_executed = 0
    total_failed = 0
    all_changed: List[str] = []
    all_errors: List[str] = []
    for br in batch_results:
        for lv, msg in br.get("logs") or []:
            append_memory_runtime_log(config, level=lv, stage="sql_fill", message=msg)
        total_executed += int(br.get("executed") or 0)
        total_failed += int(br.get("failed") or 0)
        for tbl_name in br.get("changedTables") or []:
            if tbl_name not in all_changed:
                all_changed.append(tbl_name)
        all_errors.extend(br.get("errors") or [])
        br_sheets = br.get("sheets") or {}
        for uid in br["batchUids"]:
            if uid in br_sheets:
                cur_sheets[uid] = br_sheets[uid]

    config["acuSheets"] = cur_sheets
    if total_executed == 0 and total_failed == 0:
        append_memory_runtime_log(config, level="info", stage="sql_fill", message="SQL 填表本轮无需更新（模型未输出 SQL）")
        session.memory_db_json = json.dumps(config, ensure_ascii=False)
        db.commit()
        return {
            "ok": True,
            "executed": 0,
            "failed": 0,
            "changedTables": [],
            "errors": [],
            "batches": len(uid_batches),
            "sheetsSummary": summarize_acu_sheets(cur_sheets),
        }

    log_level = "info" if total_failed == 0 else "error"
    batch_note = f"（{len(uid_batches)} 批并行）" if len(uid_batches) > 1 else ""
    append_memory_runtime_log(
        config,
        level=log_level,
        stage="sql_fill",
        message=f"SQL 填表完成{batch_note}：成功 {total_executed} 句 / 失败 {total_failed} 句，更新表：{', '.join(all_changed) or '无'}",
    )
    session.memory_db_json = json.dumps(config, ensure_ascii=False)
    session.memory_version += 1
    db.commit()
    return {
        "ok": total_failed == 0,
        "executed": total_executed,
        "failed": total_failed,
        "changedTables": all_changed,
        "errors": all_errors,
        "batches": len(uid_batches),
        "sheetsSummary": summarize_acu_sheets(cur_sheets),
    }


def load_user_template_presets(user: User) -> List[Dict[str, Any]]:
    """读取用户保存的奶·数据库模板预设库。"""
    try:
        raw = json.loads(getattr(user, "memory_template_presets_json", "[]") or "[]")
        if not isinstance(raw, list):
            return []
        return [x for x in raw if isinstance(x, dict) and x.get("id") and isinstance(x.get("sheets"), dict)]
    except Exception:
        return []


def save_user_template_preset(
    db: Session,
    user: User,
    *,
    name: str,
    sheets: Dict[str, Any],
    description: str = "",
) -> Dict[str, Any]:
    """将一份规范化的 ACU `chatSheets` v2 模板保存到用户的个人预设库。"""
    norm = normalize_acu_chat_sheets(sheets)
    if not norm or not iter_sheets(norm):
        raise ValueError("无效的奶·数据库模板：未包含任何 sheet_* 表格")
    val = validate_acu_sheets_ddl(norm)
    presets = load_user_template_presets(user)
    clean_name = str(name or "未命名数据库模板").strip()[:100] or "未命名数据库模板"
    preset_id = f"tpl_{uuid.uuid4().hex[:12]}"
    # 同名覆盖更新
    presets = [p for p in presets if str(p.get("name") or "").strip() != clean_name]
    entry = {
        "id": preset_id,
        "name": clean_name,
        "description": str(description or "").strip()[:300],
        "tableCount": val["totalTables"],
        "ddlReady": val["ready"],
        "scriptManagedTables": val["scriptManagedTables"],
        "hiddenTables": val["hiddenTables"],
        "updatedAt": _now().isoformat(),
        "sheets": norm,
    }
    presets.insert(0, entry)
    user.memory_template_presets_json = json.dumps(presets[:20], ensure_ascii=False)
    db.commit()
    return entry


def delete_user_template_preset(db: Session, user: User, preset_id: str) -> bool:
    presets = load_user_template_presets(user)
    next_list = [p for p in presets if str(p.get("id") or "") != preset_id]
    if len(next_list) == len(presets):
        return False
    user.memory_template_presets_json = json.dumps(next_list, ensure_ascii=False)
    db.commit()
    return True


async def backfill_memory_for_mode(
    db: Session,
    user: User,
    session: ChatSession,
    *,
    target_mode: str,
) -> Dict[str, Any]:
    """模式切换数据补齐：
    - 切入 hybrid：仅基于已有纪要行分批补充缺失的「召回标签」与实体（不携带聊天上下文与世界书）；
    - 切入 classic：将超出最近 classicKeepRecent 条的旧纪要压缩归并进 macroSummary；
    - 切入 vector / crossfire：构建缺失的向量索引。
    """
    aux = normalize_memory_aux_config(getattr(user, "memory_aux_config_json", "{}"))
    config = normalize_memory_db_config(
        getattr(session, "memory_db_json", "{}"),
        default_recall_mode=aux.get("defaultRecallMode", "hybrid"),
    )
    wl_id = get_active_worldline_id(session)
    rows = load_session_memory_entries(db, session.id, wl_id)

    if target_mode == "hybrid":
        missing = [r for r in rows if not json.loads(r.recall_tags_json or "[]")]
        if not missing:
            return {"updated": 0, "message": "所有纪要均已包含召回标签"}
        identity_profiles = normalize_identity_profiles(config.get("identityProfiles"))
        char_obj = db.get(Character, session.character_id)
        char_name_val = char_obj.name if char_obj else ""
        user_snap, model_snap, _ = resolve_aux_llm_target(db, user, purpose="extract")
        updated = 0
        for offset in range(0, len(missing), 15):
            batch = missing[offset : offset + 15]
            applied_llm = False
            if user_snap is not None:
                prompts = build_tag_backfill_prompt(
                    [serialize_memory_entry(r) for r in batch],
                    identity_profiles=identity_profiles,
                    char_name=char_name_val,
                )
                try:
                    raw, _ = await run_aux_llm_completion(
                        user_id=user.id,
                        user_snapshot=user_snap,
                        model_snapshot=model_snap,
                        messages=prompts,
                        temperature=0.1,
                        max_tokens=1536,
                        timeout_sec=60.0,
                    )
                    obj = extract_json_object_from_llm(raw)
                    items = obj.get("items") if isinstance(obj, dict) else None
                    if isinstance(items, list):
                        by_idx = {int(x.get("entryIndex", -1)): x for x in items if isinstance(x, dict)}
                        for r in batch:
                            hit = by_idx.get(r.entry_index)
                            if hit and hit.get("recallTags"):
                                cleaned = sanitize_entry_payload(
                                    title=r.title or "",
                                    summary=r.summary or "",
                                    recall_tags=hit["recallTags"][:12],
                                    entities=hit.get("entities") or [],
                                    entry_kind=getattr(r, "entry_kind", ENTRY_KIND_STORY),
                                    char_name=char_name_val,
                                    user_name=user.nickname or "",
                                    identity_profiles=identity_profiles,
                                )
                                r.recall_tags_json = json.dumps(cleaned["recallTags"][:12], ensure_ascii=False)
                                if cleaned["entities"]:
                                    r.entities_json = json.dumps(cleaned["entities"][:10], ensure_ascii=False)
                                r.updated_at = _now()
                                updated += 1
                                applied_llm = True
                except Exception as exc:
                    logger.warning("LLM 补齐召回标签失败，回退本地抽取：%s", exc)
            if not applied_llm:
                for r in batch:
                    heur = build_offline_heuristic_entry(
                        [{"seq": r.source_end_seq, "role": "assistant", "content": f"{r.title} {r.summary}"}],
                        char_name=char_name_val,
                        user_name=user.nickname or "",
                        identity_profiles=identity_profiles,
                    )
                    if heur:
                        r.recall_tags_json = json.dumps(heur["recallTags"], ensure_ascii=False)
                        if not json.loads(r.entities_json or "[]"):
                            r.entities_json = json.dumps(heur["entities"], ensure_ascii=False)
                        r.updated_at = _now()
                        updated += 1
        session.memory_version += 1
        db.commit()
        return {"updated": updated, "message": f"已为 {updated} 条历史纪要补齐召回标签"}

    if target_mode == "classic":
        keep_n = int(config.get("classicKeepRecent", 15))
        # 保护「作者写作约定」不被归档压缩进剧情大总结
        unarchived = [
            r
            for r in rows
            if not r.archived_in_macro
            and normalize_entry_kind(getattr(r, "entry_kind", ENTRY_KIND_STORY)) != ENTRY_KIND_WRITING_DIRECTIVE
        ]
        if len(unarchived) <= keep_n:
            return {"updated": 0, "macroSummary": config["macroSummary"], "message": f"当前未归档纪要仅 {len(unarchived)} 条，无需压缩大总结"}
        to_archive = unarchived[:-keep_n]
        user_snap, model_snap, _ = resolve_aux_llm_target(db, user, purpose="extract")
        new_macro = ""
        if user_snap is not None:
            prompts = build_macro_summary_prompt(config["macroSummary"], [serialize_memory_entry(r) for r in to_archive])
            try:
                raw, _ = await run_aux_llm_completion(
                    user_id=user.id,
                    user_snapshot=user_snap,
                    model_snapshot=model_snap,
                    messages=prompts,
                    temperature=0.2,
                    max_tokens=1536,
                    timeout_sec=60.0,
                )
                new_macro = clean_story_text_for_extraction(raw)[:6000]
            except Exception as exc:
                logger.warning("经典大总结归并失败，回退拼接压缩：%s", exc)
        if not new_macro:
            joined = "\n".join(f"- {r.title}：{r.summary[:140]}" for r in to_archive)
            new_macro = (f"{config['macroSummary']}\n{joined}" if config["macroSummary"] else joined).strip()[:6000]
        for r in to_archive:
            r.archived_in_macro = True
            r.updated_at = _now()
        config["macroSummary"] = new_macro
        session.memory_db_json = json.dumps(config, ensure_ascii=False)
        session.memory_version += 1
        db.commit()
        return {"updated": len(to_archive), "macroSummary": new_macro, "message": f"已将 {len(to_archive)} 条早期纪要压缩入经典大总结"}

    if target_mode in ("vector", "crossfire"):
        return await build_vector_embeddings_for_session(db, user, session)

    return {"updated": 0, "message": "当前模式无需额外补齐"}


def set_messages_hidden_state(
    db: Session,
    session: ChatSession,
    *,
    start_index: int,
    end_index: int,
    hidden: bool,
    by_seq: bool = False,
) -> Dict[str, Any]:
    """按消息序号(0-based index 或 seq)真实持久化楼层隐藏状态（供主聊天上下文压缩与导演插件共用）。"""
    rows = list(
        db.scalars(
            select(ChatMessageEntity)
            .where(ChatMessageEntity.chat_id == session.id)
            .order_by(ChatMessageEntity.seq.asc())
        ).all()
    )
    if not rows:
        return {"updated": 0, "totalMessages": 0, "hiddenCount": 0}

    lo = min(start_index, end_index)
    hi = max(start_index, end_index)
    updated = 0
    hidden_count = 0
    for idx, row in enumerate(rows):
        key = int(row.seq or 0) if by_seq else idx
        try:
            meta = json.loads(row.meta_json or "{}")
            if not isinstance(meta, dict):
                meta = {}
        except Exception:
            meta = {}
        cur_hidden = bool(meta.get("is_hidden", False))
        if lo <= key <= hi:
            if cur_hidden != hidden:
                meta["is_hidden"] = bool(hidden)
                if hidden:
                    meta["hiddenAt"] = _now().isoformat()
                else:
                    meta.pop("hiddenAt", None)
                row.meta_json = json.dumps(meta, ensure_ascii=False)
                updated += 1
                cur_hidden = hidden
        if cur_hidden:
            hidden_count += 1
    if updated > 0:
        session.memory_version += 1
        db.commit()
    return {
        "updated": updated,
        "totalMessages": len(rows),
        "hiddenCount": hidden_count,
    }


def set_messages_hidden_by_ids(
    db: Session,
    session: ChatSession,
    *,
    message_ids: Sequence[str],
    hidden: bool,
) -> Dict[str, Any]:
    """按精确消息 ID 列表更新隐藏状态（彻底消除长会话分页/切片下的沙盒索引错位问题）。"""
    wanted = {str(mid).strip() for mid in message_ids if str(mid).strip()}
    rows = list(
        db.scalars(
            select(ChatMessageEntity)
            .where(ChatMessageEntity.chat_id == session.id)
            .order_by(ChatMessageEntity.seq.asc())
        ).all()
    )
    updated = 0
    hidden_count = 0
    for row in rows:
        try:
            meta = json.loads(row.meta_json or "{}")
            if not isinstance(meta, dict):
                meta = {}
        except Exception:
            meta = {}
        cur_hidden = bool(meta.get("is_hidden", False))
        if row.id in wanted:
            if cur_hidden != hidden:
                meta["is_hidden"] = bool(hidden)
                if hidden:
                    meta["hiddenAt"] = _now().isoformat()
                else:
                    meta.pop("hiddenAt", None)
                row.meta_json = json.dumps(meta, ensure_ascii=False)
                updated += 1
                cur_hidden = hidden
        if cur_hidden:
            hidden_count += 1
    if updated > 0:
        session.memory_version += 1
        db.commit()
    return {
        "updated": updated,
        "totalMessages": len(rows),
        "hiddenCount": hidden_count,
    }


async def compress_chat_context_for_plugins(
    db: Session,
    user: User,
    session: ChatSession,
    character: Character,
    *,
    keep_recent_messages: int = 8,
    reserve_plugin_tokens: Optional[int] = None,
    use_llm: bool = True,
    enable_compact_mode: bool = True,
) -> Dict[str, Any]:
    """一键压缩旧楼层上下文（专治「上下文过长无法配合导演插件使用」）：
    1. 找出除最近 keep_recent_messages 条外的所有未隐藏旧楼层；
    2. 将未归档入记忆库的旧楼层提取为结构化纪要（含召回标签）并持久化到 ChatMemoryEntry；
    3. 标记这些旧楼层 meta_json.is_hidden = True（聊天界面照常可查阅、可随时一键展开，发送给正文模型和插件时跳过）；
    4. 同步开启 compactContextEnabled 并可设定 reservePluginTokens，立即为导演插件腾出大量 Token 预算！
    """
    keep_n = max(2, min(60, int(keep_recent_messages)))
    rows = list(
        db.scalars(
            select(ChatMessageEntity)
            .where(ChatMessageEntity.chat_id == session.id, ChatMessageEntity.status == "done")
            .order_by(ChatMessageEntity.seq.asc())
        ).all()
    )
    if len(rows) <= keep_n:
        # 即使消息还不多，仍保存紧凑窗口与插件预算预留设置
        aux = normalize_memory_aux_config(getattr(user, "memory_aux_config_json", "{}"))
        config = normalize_memory_db_config(
            getattr(session, "memory_db_json", "{}"),
            default_recall_mode=aux.get("defaultRecallMode", "hybrid"),
        )
        if enable_compact_mode:
            config["compactContextEnabled"] = True
            config["compactKeepRecentMessages"] = keep_n
        if reserve_plugin_tokens is not None:
            config["reservePluginTokens"] = max(0, min(64000, int(reserve_plugin_tokens)))
        session.memory_db_json = json.dumps(config, ensure_ascii=False)
        db.commit()
        return {
            "compressedMessages": 0,
            "createdEntries": 0,
            "savedTokensEstimate": 0,
            "hiddenCount": sum(1 for r in rows if _is_row_hidden(r)),
            "keepRecentMessages": keep_n,
            "message": f"当前会话共 {len(rows)} 条消息，未超过保留条数 {keep_n}，已为你保存紧凑上下文与插件预算配置",
        }

    older_rows = rows[:-keep_n]
    unhidden_older = [r for r in older_rows if not _is_row_hidden(r)]
    saved_tokens = sum(estimate_text_tokens(_extract_msg_text(r)) for r in unhidden_older)

    extract_res = {"created": 0, "usedLlm": False}
    if unhidden_older:
        start_seq = int(unhidden_older[0].seq or 0)
        end_seq = int(unhidden_older[-1].seq or 0)
        extract_res = await extract_memory_for_range(
            db,
            user,
            session,
            character,
            start_seq=start_seq,
            end_seq=end_seq,
            use_llm=use_llm,
            respect_skip_latest=False,
        )

    hide_res = set_messages_hidden_state(
        db,
        session,
        start_index=0,
        end_index=len(older_rows) - 1,
        hidden=True,
        by_seq=False,
    )

    aux = normalize_memory_aux_config(getattr(user, "memory_aux_config_json", "{}"))
    config = normalize_memory_db_config(
        getattr(session, "memory_db_json", "{}"),
        default_recall_mode=aux.get("defaultRecallMode", "hybrid"),
    )
    if enable_compact_mode:
        config["compactContextEnabled"] = True
        config["compactKeepRecentMessages"] = keep_n
    if reserve_plugin_tokens is not None:
        config["reservePluginTokens"] = max(0, min(64000, int(reserve_plugin_tokens)))
    session.memory_db_json = json.dumps(config, ensure_ascii=False)
    session.memory_version += 1
    db.commit()

    return {
        "compressedMessages": len(unhidden_older),
        "createdEntries": int(extract_res.get("created") or 0),
        "usedLlm": bool(extract_res.get("usedLlm", False)),
        "savedTokensEstimate": saved_tokens,
        "hiddenCount": hide_res["hiddenCount"],
        "totalMessages": len(rows),
        "keepRecentMessages": keep_n,
        "reservePluginTokens": config["reservePluginTokens"],
        "message": f"已将 {len(unhidden_older)} 条旧楼层压缩为 {extract_res.get('created', 0)} 条结构化纪要并隐藏，预计释放约 {saved_tokens} Token 上下文空间",
    }


def _is_row_hidden(row: ChatMessageEntity) -> bool:
    try:
        meta = json.loads(getattr(row, "meta_json", "{}") or "{}")
        return bool(isinstance(meta, dict) and meta.get("is_hidden", False))
    except Exception:
        return False


def sanitize_legacy_memory_entries(
    db: Session,
    user: User,
    session: ChatSession,
    character: Character,
) -> Dict[str, Any]:
    """一键深度清洗当前世界线历史脏纪要（支持原始聊天楼层溯源重析 + 块级元叙事剥离）：
    1. 若旧纪要带有 source_start_seq..source_end_seq，直接溯源核对原始聊天楼层：
       - 原楼层 100% 为纯场外作者脑暴 -> 即使旧纪要截成了看不出 OOC 的残句也 100% 精准剔除；
       - 原楼层 0 剧情、全为写作约定 -> 自动提纯并重分类为 writing_directive；
       - 原楼层为混合轮（脑暴/勘误 + 真剧情）而旧纪要截歪了 -> 自动用源楼层还原真实剧情，并补齐遗漏的写作约定；
    2. 剥离旧版机械拼接的「卡片名:」前缀、垃圾实体标签（省略号台词/孤立动词线索），结合身份修正字典重抽高质量标签；
    3. 严格跳过 locked=True 的人工锁定条目，绝不篡改用户手工保存内容。
    """
    aux = normalize_memory_aux_config(getattr(user, "memory_aux_config_json", "{}"))
    config = normalize_memory_db_config(
        getattr(session, "memory_db_json", "{}"),
        default_recall_mode=aux.get("defaultRecallMode", "hybrid"),
    )
    wl_id = get_active_worldline_id(session)
    rows = load_session_memory_entries(db, session.id, wl_id)
    identity_profiles = normalize_identity_profiles(config.get("identityProfiles"))

    # 一次性载入会话原始楼层索引，供溯源核验（彻底消灭断章取义的脑暴残句漏网）
    all_done_msgs = list(
        db.scalars(
            select(ChatMessageEntity)
            .where(ChatMessageEntity.chat_id == session.id, ChatMessageEntity.status == "done")
            .order_by(ChatMessageEntity.seq.asc())
        ).all()
    )
    msg_by_seq: Dict[int, Dict[str, Any]] = {}
    for m in all_done_msgs:
        txt = _extract_msg_text(m)
        if txt and txt != "（已中断生成）":
            msg_by_seq[int(m.seq or 0)] = {"seq": int(m.seq or 0), "role": m.role, "content": txt}

    existing_directive_sigs = {
        "".join(str(r.summary or "").split()).lower()
        for r in rows
        if normalize_entry_kind(getattr(r, "entry_kind", ENTRY_KIND_STORY)) == ENTRY_KIND_WRITING_DIRECTIVE
    }
    next_index = max((int(r.entry_index or 0) for r in rows), default=0) + 1
    include_tags = config.get("extractTagsInclude") or ()
    exclude_tags = config.get("extractTagsExclude") or ()

    cleaned_count = 0
    removed_ooc_count = 0
    reclassified_count = 0
    recovered_from_source_count = 0
    skipped_locked_count = 0

    for r in rows:
        if r.locked:
            skipped_locked_count += 1
            continue
        cur_kind = normalize_entry_kind(getattr(r, "entry_kind", ENTRY_KIND_STORY))
        orig_tags = json.loads(r.recall_tags_json or "[]") if (r.recall_tags_json or "").strip() else []
        orig_ents = json.loads(r.entities_json or "[]") if (r.entities_json or "").strip() else []

        # ── Step 1：若有源楼层记录，先溯源核对源楼层的真实语义分类 ──
        s_seq = int(r.source_start_seq or 0)
        e_seq = int(r.source_end_seq or 0)
        src_stories: List[Dict[str, Any]] = []
        src_directives: List[Dict[str, Any]] = []
        has_source_slice = False
        if cur_kind == ENTRY_KIND_STORY and s_seq > 0 and e_seq >= s_seq:
            src_slice = [msg_by_seq[q] for q in range(s_seq, e_seq + 1) if q in msg_by_seq]
            if src_slice:
                has_source_slice = True
                src_items = build_offline_heuristic_entries(
                    src_slice,
                    char_name=character.name,
                    user_name=user.nickname or "",
                    include_tags=include_tags,
                    exclude_tags=exclude_tags,
                    identity_profiles=identity_profiles,
                )
                src_stories = [x for x in src_items if normalize_entry_kind(x.get("entryKind")) == ENTRY_KIND_STORY]
                src_directives = [
                    x for x in src_items if normalize_entry_kind(x.get("entryKind")) == ENTRY_KIND_WRITING_DIRECTIVE
                ]
                # 情况 1A：源楼层 100% 纯场外作者脑暴（0 剧情、0 约定）-> 直接连根删除
                if not src_stories and not src_directives:
                    db.delete(r)
                    removed_ooc_count += 1
                    continue
                # 情况 1B：源楼层 0 剧情，全为作者写作约定 -> 提纯重分类为 writing_directive
                if not src_stories and src_directives:
                    d0 = src_directives[0]
                    d_sum = str(d0.get("summary") or "").strip()[:1200]
                    d_sig = "".join(d_sum.split()).lower()
                    if d_sig in existing_directive_sigs:
                        db.delete(r)
                        removed_ooc_count += 1
                        continue
                    existing_directive_sigs.add(d_sig)
                    r.entry_kind = ENTRY_KIND_WRITING_DIRECTIVE
                    r.title = str(d0.get("title") or f"L{s_seq}-L{e_seq} 作者写作约定")[:160]
                    r.summary = d_sum
                    r.recall_tags_json = json.dumps(d0.get("recallTags") or ["约定:写作规则"], ensure_ascii=False)
                    r.entities_json = json.dumps(d0.get("entities") or [], ensure_ascii=False)
                    r.importance = max(4, int(r.importance or 5))
                    r.embedding_json = ""
                    r.updated_at = _now()
                    reclassified_count += 1
                    cleaned_count += 1
                    continue
                # 情况 1C：源楼层同时包含真实剧情和被旧版漏掉的写作约定 -> 补建独立写作约定（去重）
                for d_item in src_directives:
                    d_sum = str(d_item.get("summary") or "").strip()[:1200]
                    d_sig = "".join(d_sum.split()).lower()
                    if d_sum and d_sig not in existing_directive_sigs:
                        existing_directive_sigs.add(d_sig)
                        db.add(
                            ChatMemoryEntry(
                                chat_id=session.id,
                                worldline_id=wl_id,
                                entry_index=next_index,
                                source_start_seq=int(d_item.get("sourceStartSeq") or s_seq),
                                source_end_seq=int(d_item.get("sourceEndSeq") or e_seq),
                                title=str(d_item.get("title") or f"L{s_seq}-L{e_seq} 作者写作约定")[:160],
                                summary=d_sum,
                                entry_kind=ENTRY_KIND_WRITING_DIRECTIVE,
                                recall_tags_json=json.dumps(d_item.get("recallTags") or ["约定:写作规则"], ensure_ascii=False),
                                entities_json=json.dumps(d_item.get("entities") or [], ensure_ascii=False),
                                importance=5,
                                locked=False,
                                archived_in_macro=False,
                            )
                        )
                        next_index += 1
                        reclassified_count += 1

        # ── Step 2：对当前条目的文本/标签执行块级剥离与实体重抽 ──
        res = sanitize_entry_payload(
            title=r.title or "",
            summary=r.summary or "",
            recall_tags=orig_tags if isinstance(orig_tags, list) else [],
            entities=orig_ents if isinstance(orig_ents, list) else [],
            entry_kind=cur_kind,
            char_name=character.name,
            user_name=user.nickname or "",
            identity_profiles=identity_profiles,
        )

        # 若旧版离线截歪了（导致当前条目剥离后为空，但源楼层其实有真实剧情），自动从源楼层无损恢复！
        is_legacy_offline_entry = (
            "压缩剧情纪要" in (r.title or "")
            or (bool(character.name) and f"{character.name}:" in (r.summary or ""))
            or (bool(character.name) and f"{character.name}：" in (r.summary or ""))
        )
        if has_source_slice and src_stories and (
            res["action"] == "drop_ooc"
            or (is_legacy_offline_entry and res["action"] == "keep" and len(res["summary"]) < 24)
        ):
            st0 = src_stories[0]
            r.title = str(st0.get("title") or r.title or f"L{s_seq}-L{e_seq} 剧情纪要")[:160]
            r.summary = str(st0.get("summary") or "")[:1200]
            r.entry_kind = ENTRY_KIND_STORY
            r.recall_tags_json = json.dumps(st0.get("recallTags") or [], ensure_ascii=False)
            r.entities_json = json.dumps(st0.get("entities") or [], ensure_ascii=False)
            r.embedding_json = ""
            r.updated_at = _now()
            cleaned_count += 1
            recovered_from_source_count += 1
            continue

        if res["action"] == "drop_ooc":
            db.delete(r)
            removed_ooc_count += 1
            continue
        if res["action"] == "reclassify_directive":
            d_sig = "".join(str(res["summary"] or "").split()).lower()
            if d_sig in existing_directive_sigs:
                db.delete(r)
                removed_ooc_count += 1
                continue
            existing_directive_sigs.add(d_sig)
            r.entry_kind = ENTRY_KIND_WRITING_DIRECTIVE
            r.importance = max(4, int(r.importance or 4))
            reclassified_count += 1
        if res["changed"]:
            r.title = res["title"][:160]
            r.summary = res["summary"][:1200]
            r.entry_kind = res["entryKind"]
            r.recall_tags_json = json.dumps(res["recallTags"], ensure_ascii=False)
            r.entities_json = json.dumps(res["entities"], ensure_ascii=False)
            r.embedding_json = ""
            r.updated_at = _now()
            cleaned_count += 1

    total_touched = cleaned_count + removed_ooc_count + reclassified_count
    if total_touched > 0:
        rec_note = f"，溯源还原真剧情 {recovered_from_source_count} 条" if recovered_from_source_count else ""
        append_memory_runtime_log(
            config,
            level="info",
            stage="sanitize",
            message=(
                f"历史纪要深度清洗完成：净化前缀/实体 {cleaned_count} 条，"
                f"移除误入场外脑暴 {removed_ooc_count} 条，转归写作约定 {reclassified_count} 条{rec_note}"
            ),
        )
        session.memory_db_json = json.dumps(config, ensure_ascii=False)
        session.memory_version += 1
        db.commit()

    rec_msg = f"，溯源还原真剧情 {recovered_from_source_count} 条" if recovered_from_source_count else ""
    return {
        "scanned": len(rows),
        "cleanedEntries": cleaned_count,
        "removedOoc": removed_ooc_count,
        "reclassifiedDirectives": reclassified_count,
        "recoveredFromSource": recovered_from_source_count,
        "skippedLocked": skipped_locked_count,
        "message": (
            f"已深度扫描 {len(rows)} 条纪要：净化前缀/标签 {cleaned_count} 条，"
            f"剔除场外脑暴 {removed_ooc_count} 条，归类写作约定 {reclassified_count} 条{rec_msg}"
            if total_touched > 0
            else f"已扫描 {len(rows)} 条纪要，未发现需要清洗的卡片名前缀或场外讨论脏数据"
        ),
    }


def rollback_memory_entries_after_seq(
    db: Session,
    chat_id: str,
    worldline_id: str,
    max_seq: int,
) -> int:
    """删楼或回滚时，自动清理 source_end_seq > max_seq 且未锁定的记忆条目，保持与楼层严格一致。"""
    res = db.execute(
        delete(ChatMemoryEntry).where(
            ChatMemoryEntry.chat_id == chat_id,
            ChatMemoryEntry.worldline_id == worldline_id,
            ChatMemoryEntry.locked.is_(False),
            ChatMemoryEntry.source_end_seq > max_seq,
        )
    )
    return int(res.rowcount or 0)


async def _background_extract_worker(chat_id: str, user_id: str) -> None:
    try:
        with SessionLocal() as db:
            session = db.get(ChatSession, chat_id)
            if session is None or session.user_id != user_id:
                return
            user = db.get(User, user_id)
            character = db.get(Character, session.character_id)
            if user is None or character is None:
                return
            aux = normalize_memory_aux_config(getattr(user, "memory_aux_config_json", "{}"))
            config = normalize_memory_db_config(
                getattr(session, "memory_db_json", "{}"),
                default_recall_mode=aux.get("defaultRecallMode", "hybrid"),
            )
            if not config.get("masterEnabled", True) or not config.get("autoExtract"):
                return
            # 统计上次提取后新增的已完成 AI 回复轮数
            ai_count = int(
                db.scalar(
                    select(func.count(ChatMessageEntity.id)).where(
                        ChatMessageEntity.chat_id == chat_id,
                        ChatMessageEntity.role == "assistant",
                        ChatMessageEntity.status == "done",
                        ChatMessageEntity.seq > int(config.get("lastExtractedSeq", 0)),
                    )
                )
                or 0
            )
            needed = int(config.get("extractInterval", 2)) + int(config.get("skipLatestTurns", 1))
            if ai_count < needed:
                return
            await extract_memory_for_range(
                db,
                user,
                session,
                character,
                use_llm=True,
                respect_skip_latest=True,
            )
    except Exception as exc:
        logger.warning("后台结构化记忆自动填表异常(chat=%s)：%s", chat_id, exc)


def schedule_memory_extraction(chat_id: str, user_id: str) -> None:
    """在每轮生成完成后非阻塞调度后台结构化填表（按 chat_id 去重防并发冲突，支持同步线程安全派发）。"""
    existing = _EXTRACTION_TASKS.get(chat_id)
    if existing is not None and not existing.done():
        return
    try:
        loop = asyncio.get_running_loop()
    except RuntimeError:
        main_loop = _MAIN_EVENT_LOOP
        if main_loop is not None and main_loop.is_running():
            main_loop.call_soon_threadsafe(schedule_memory_extraction, chat_id, user_id)
        return
    task = loop.create_task(_background_extract_worker(chat_id, user_id))
    _EXTRACTION_TASKS[chat_id] = task
    task.add_done_callback(lambda _: _EXTRACTION_TASKS.pop(chat_id, None))
