import asyncio
from collections import OrderedDict
from datetime import datetime, timezone
from time import monotonic
import hashlib
from types import SimpleNamespace
import httpx
from sqlalchemy import update
from dataclasses import dataclass, field
import json
from typing import Any, AsyncGenerator, Dict, List, Optional
import uuid
from ..core.database import SessionLocal
from ..engine.macro_and_status import (
    apply_regex_scripts,
    detect_preset_or_prompt_leak,
    extract_clean_reply_and_status,
    sanitize_leaked_preset_blocks_for_display,
    strip_partial_blocks_for_display,
)
from ..engine.ny_bagu_engine import (
    apply_ny_bagu_cleaner,
    increment_ny_bagu_plugin_stats,
    run_ny_bagu_pipeline,
)
from ..engine.model_context import estimate_messages_tokens, estimate_text_tokens
from ..engine.prompt_builder import insert_before_last_user
from ..models.entities import ChatMessageEntity, ChatSession, OfficialModel, User, WalletHold, WalletTransaction
from ..services.admin_ops import check_user_daily_spend_limit, record_system_error
from ..services.wallet_holds import reserve, release_hold
from ..services.llm_client import (
    SAFETY_FINISH_REASONS,
    UpstreamStreamError,
    _extract_http_error_parts,
    extract_llm_http_status_code,
    format_llm_admin_error,
    format_llm_user_error,
    is_content_policy_error_text,
    stream_llm_completion,
)

# 流式吐字正则重算与 SSE 广播节流窗口（秒）：兼顾 ~18fps 顺滑打字机与高并发低 CPU/带宽
_STREAM_EMIT_INTERVAL_SEC = 0.055
_STREAM_EMIT_FAST_SEC = 0.025


@dataclass(frozen=True)
class OfficialModelSnapshot:
    id: str
    display_name: str
    model_name: str
    base_url: str
    api_key: str = field(repr=False)
    input_price_per_m: float
    cached_input_price_per_m: float
    output_price_per_m: float
    fallback_base_url: str = ""
    fallback_api_key: str = field(default="", repr=False)
    fallback_model_name: str = ""

    @property
    def has_api_key(self) -> bool:
        return bool(self.api_key.strip())

    @property
    def has_fallback(self) -> bool:
        return bool(self.fallback_base_url.strip() and self.fallback_api_key.strip())

    def to_fallback_snapshot(self) -> "OfficialModelSnapshot":
        return OfficialModelSnapshot(
            id=self.id,
            display_name=self.display_name,
            model_name=self.fallback_model_name.strip() or self.model_name,
            base_url=self.fallback_base_url.strip(),
            api_key=self.fallback_api_key.strip(),
            input_price_per_m=self.input_price_per_m,
            cached_input_price_per_m=self.cached_input_price_per_m,
            output_price_per_m=self.output_price_per_m,
        )

    @classmethod
    def from_model(cls, model: OfficialModel):
        return cls(
            id=model.id, display_name=model.display_name or "", model_name=model.model_name or "",
            base_url=model.base_url or "", api_key=model.api_key or "",
            input_price_per_m=model.input_price_per_m or 0.0,
            cached_input_price_per_m=model.cached_input_price_per_m or 0.0,
            output_price_per_m=model.output_price_per_m or 0.0,
            fallback_base_url=getattr(model, "fallback_base_url", "") or "",
            fallback_api_key=getattr(model, "fallback_api_key", "") or "",
            fallback_model_name=getattr(model, "fallback_model_name", "") or "",
        )


def _is_failover_eligible_error(exc: Exception) -> bool:
    """判断官方模型主上游异常是否适合无缝故障转移至已配置的备用上游（含 402 欠费/额度耗尽、401/403 鉴权失效、429 限流、5xx 与网络超时）。"""
    if isinstance(
        exc,
        (
            TimeoutError,
            asyncio.TimeoutError,
            httpx.TimeoutException,
            httpx.ConnectError,
            httpx.RemoteProtocolError,
            httpx.ReadError,
        ),
    ):
        return True
    code = extract_llm_http_status_code(exc)
    if code in (401, 402, 403, 408, 422, 429, 451, 500, 502, 503, 504, 520, 522, 524, 529):
        return True
    err_code = ""
    err_blob = str(exc or "")
    if isinstance(exc, httpx.HTTPStatusError) and exc.response is not None:
        r_msg, r_tip, r_code = _extract_http_error_parts(exc.response)
        err_code = r_code
        err_blob = f"{err_blob} {r_msg} {r_tip}".strip()
    elif isinstance(exc, UpstreamStreamError):
        err_code = exc.code
        err_blob = f"{err_blob} {exc.error_message} {exc.tip}".strip()
    if is_content_policy_error_text(err_blob, err_code):
        return True
    msg = err_blob.lower()
    return any(
        k in msg
        for k in (
            "402",
            "429",
            "500",
            "502",
            "503",
            "504",
            "529",
            "payment required",
            "insufficient",
            "quota",
            "overloaded",
            "at capacity",
            "rate limit",
            "timeout",
            "timed out",
            "bad gateway",
            "service unavailable",
            "connection",
            "余额不足",
            "额度",
            "满载",
            "限流",
            "超时",
        )
    )


def _usage_count(value: Any) -> Optional[int]:
    if isinstance(value, bool) or (isinstance(value, float) and not value.is_integer()):
        return None
    try:
        count = int(value)
    except (TypeError, ValueError, OverflowError):
        return None
    return count if count >= 0 else None


class _TaskAbortedDuringPersist(Exception):
    """内部哨兵异常：任务在落库阶段被用户中止，跳过 done 写回与扣费。"""


@dataclass
class GenerationTaskState:
    task_id: str
    message_id: str
    branch_index: int
    owner_id: str = ""
    chat_id: str = ""
    raw_buffer: str = ""
    display_text: str = ""
    status_data: Optional[Dict[str, Any]] = None
    billing: Optional[Dict[str, Any]] = None
    story_state_diff: List[Dict[str, Any]] = field(default_factory=list)
    mvu_diff: List[Dict[str, Any]] = field(default_factory=list)
    card_html_widgets: List[Dict[str, str]] = field(default_factory=list)
    inline_image_prompt: str = ""
    plugin_clean_report: Optional[Dict[str, Any]] = None
    finished: bool = False
    aborted: bool = False
    started: bool = False
    error: Optional[str] = None
    subscribers: List[asyncio.Queue] = field(default_factory=list)
    bg_task: Optional[asyncio.Task] = None


class GenerationHub:
    """后台异步流式生成中心（移动端锁屏/断网自动后台续写并落库）。"""

    # 已完成回复已持久化；短时保留终态供客户端重连。
    _replay_seconds = 1800
    _replay_limit = 256
    _subscriber_queue_size = 32
    _sse_keepalive_seconds = 15.0

    def __init__(self) -> None:
        self._last_payloads = {}
        self._tasks: Dict[str, GenerationTaskState] = {}
        self._completed: OrderedDict[str, float] = OrderedDict()
        self._loop: Optional[asyncio.AbstractEventLoop] = None

    def bind_loop(self, loop: asyncio.AbstractEventLoop) -> None:
        self._loop = loop

    def _prune_completed(self) -> None:
        cutoff = monotonic() - self._replay_seconds
        while self._completed:
            oldest = next(iter(self._completed))
            if len(self._completed) <= self._replay_limit and self._completed[oldest] > cutoff:
                break
            self._completed.pop(oldest)
            self._tasks.pop(oldest, None)

    def last_payload(self, chat_id):
        return self._last_payloads.get(chat_id)

    def forget_payload(self, chat_id):
        self._last_payloads.pop(chat_id, None)

    def _remember_payload(self, chat_id, payload):
        if chat_id:
            self.forget_payload(chat_id)
            self._last_payloads[chat_id] = payload
            if len(self._last_payloads) > 64:
                self._last_payloads.pop(next(iter(self._last_payloads)))

    def get_task(self, task_id: str) -> Optional[GenerationTaskState]:
        self._prune_completed()
        return self._tasks.get(task_id)

    def get_active_task_for_chat(
        self,
        chat_id: str,
        owner_id: Optional[str] = None,
    ) -> Optional[GenerationTaskState]:
        """查找指定会话当前仍在后台运行中的流式任务（支持移动端切后台/重启及跨端实时续接）。"""
        if not chat_id:
            return None
        self._prune_completed()
        matched: Optional[GenerationTaskState] = None
        for task in self._tasks.values():
            if task.chat_id != chat_id or task.finished or task.aborted:
                continue
            if owner_id is not None and task.owner_id != owner_id:
                continue
            matched = task
        return matched

    @staticmethod
    def build_done_payload(task_state: GenerationTaskState) -> Dict[str, Any]:
        payload: Dict[str, Any] = {
            "content": task_state.display_text,
            "statusData": task_state.status_data,
        }
        if task_state.aborted:
            payload["aborted"] = True
        if task_state.story_state_diff:
            payload["storyStateDiff"] = list(task_state.story_state_diff)
        if task_state.mvu_diff:
            payload["mvuDiff"] = list(task_state.mvu_diff)
        if task_state.card_html_widgets:
            payload["cardHtmlWidgets"] = list(task_state.card_html_widgets)
        if task_state.inline_image_prompt:
            payload["inlineImagePrompt"] = task_state.inline_image_prompt
        if task_state.plugin_clean_report:
            payload["pluginCleanReport"] = task_state.plugin_clean_report
        if task_state.billing is not None:
            payload["billing"] = task_state.billing
        return payload

    def get_task_status_payload(
        self,
        task_id: str,
        owner_id: Optional[str] = None,
    ) -> Optional[Dict[str, Any]]:
        """返回任务实时进度与完整终态载荷，供移动端从后台唤醒后秒级恢复结果。"""
        task_state = self.get_task(task_id)
        if not task_state:
            return None
        if owner_id is not None and task_state.owner_id != owner_id:
            return None
        return {
            "taskId": task_state.task_id,
            "chatId": task_state.chat_id,
            "messageId": task_state.message_id,
            "branchIndex": task_state.branch_index,
            "started": task_state.started,
            "finished": task_state.finished,
            "aborted": task_state.aborted,
            "content": task_state.display_text,
            "statusData": task_state.status_data,
            "billing": task_state.billing,
            "storyStateDiff": list(task_state.story_state_diff),
            "mvuDiff": list(task_state.mvu_diff),
            "cardHtmlWidgets": list(task_state.card_html_widgets),
            "inlineImagePrompt": task_state.inline_image_prompt,
            "pluginCleanReport": task_state.plugin_clean_report,
            "error": task_state.error,
        }

    def start_generation(
        self,
        *,
        message_id: str,
        branch_index: int,
        prompt_messages: List[Dict[str, str]],
        temperature: float,
        sampling: Optional[Dict[str, Any]] = None,
        user_id: str,
        char_name: str,
        default_location: str,
        enable_status_bar: bool,
        fallback_affinity: int,
        official_model_id: Optional[str] = None,
        chat_id: Optional[str] = None,
        task_id: Optional[str] = None,
        extra_regex_scripts: Optional[List[Dict[str, Any]]] = None,
        user_name: str = "",
    ) -> GenerationTaskState:
        task_id = task_id or f"tsk_{uuid.uuid4().hex[:16]}"
        # 在调度前冻结调用凭据与报价，预留、请求和结算共享同一份快照。
        model_snapshot = None
        if official_model_id:
            with SessionLocal() as db:
                model = db.get(OfficialModel, official_model_id)
                if model is not None:
                    model_snapshot = OfficialModelSnapshot.from_model(model)
        task_state = GenerationTaskState(
            task_id=task_id,
            message_id=message_id,
            branch_index=branch_index,
            owner_id=user_id,
            chat_id=chat_id or "",
        )
        self._tasks[task_id] = task_state

        coro = self._run_worker(
            task_state=task_state, chat_id=chat_id,
            prompt_messages=prompt_messages,
            temperature=temperature,
            sampling=sampling,
            user_id=user_id,
            char_name=char_name,
            default_location=default_location,
            enable_status_bar=enable_status_bar,
            fallback_affinity=fallback_affinity,
            official_model_id=official_model_id,
            model_snapshot=model_snapshot,
            extra_regex_scripts=extra_regex_scripts,
            user_name=user_name,
        )
        try:
            loop = asyncio.get_running_loop()
            self._loop = loop
            task_state.bg_task = asyncio.create_task(coro)
        except RuntimeError:
            loop = self._loop
            if loop is None or loop.is_closed():
                coro.close()
                raise RuntimeError("GenerationHub event loop is not bound")
            def _schedule() -> None:
                task_state.bg_task = asyncio.create_task(coro)
            loop.call_soon_threadsafe(_schedule)
        return task_state

    def _cancel_bg_task_safely(self, bg_task: Optional[asyncio.Task]) -> None:
        if bg_task is None or bg_task.done():
            return
        try:
            running_loop = asyncio.get_running_loop()
        except RuntimeError:
            running_loop = None
        task_loop = bg_task.get_loop()
        if running_loop is task_loop:
            bg_task.cancel()
        elif not task_loop.is_closed():
            task_loop.call_soon_threadsafe(bg_task.cancel)

    def abort_task(self, task_id: str) -> bool:
        task_state = self._tasks.get(task_id)
        if not task_state or task_state.finished:
            return False
        task_state.aborted = True
        # worker 尚未进入 try 块前由其入口检查 aborted 后自行转入 CancelledError 清理；
        # 已启动时再跨线程安全取消协程，确保既能立即打断上游流又不会跳过 aborted 落库。
        if task_state.started:
            self._cancel_bg_task_safely(task_state.bg_task)
        return True

    def abort_tasks_for_chat(
        self,
        chat_id: str,
        *,
        message_id: Optional[str] = None,
        exclude_task_id: Optional[str] = None,
    ) -> List[str]:
        """中止指定会话（或指定消息）上全部未结束的生成任务，防止旧任务继续落库或被同步探针拉回。"""
        if not chat_id:
            return []
        aborted_ids: List[str] = []
        for task in list(self._tasks.values()):
            if task.chat_id != chat_id or task.finished:
                continue
            if exclude_task_id and task.task_id == exclude_task_id:
                continue
            if message_id and task.message_id != message_id:
                continue
            if self.abort_task(task.task_id):
                aborted_ids.append(task.task_id)
        return aborted_ids

    async def subscribe_sse(self, task_id: str) -> AsyncGenerator[str, None]:
        task_state = self.get_task(task_id)
        if not task_state:
            yield _sse_frame("error", {"message": "任务不存在或已过期"})
            return

        queue: asyncio.Queue = asyncio.Queue(maxsize=self._subscriber_queue_size)
        task_state.subscribers.append(queue)
        try:
            # 若已有累积内容（例如重连），立即推一次快照
            if task_state.display_text:
                yield _sse_frame(
                    "snapshot",
                    {"content": task_state.display_text},
                )
            if task_state.finished:
                if task_state.error is not None:
                    yield _sse_frame("error", {"message": task_state.error})
                    return
                yield _sse_frame("done", self.build_done_payload(task_state))
                return

            while True:
                try:
                    event_name, payload = await asyncio.wait_for(
                        queue.get(),
                        timeout=self._sse_keepalive_seconds,
                    )
                except asyncio.TimeoutError:
                    if task_state.finished:
                        if task_state.error is not None:
                            yield _sse_frame("error", {"message": task_state.error})
                        else:
                            yield _sse_frame("done", self.build_done_payload(task_state))
                        break
                    # 定期推送 SSE 注释心跳，防止长思考期间被手机运营商 NAT / Nginx 静默掐断
                    yield ": keepalive\n\n"
                    continue
                yield _sse_frame(event_name, payload)
                if event_name in ("done", "error"):
                    break
        finally:
            if queue in task_state.subscribers:
                task_state.subscribers.remove(queue)

    async def _broadcast(
        self,
        task_state: GenerationTaskState,
        event_name: str,
        payload: Dict[str, Any],
    ) -> None:
        for q in list(task_state.subscribers):
            if q.full():
                # 慢连接用当前全文追平；终态事件自身携带最终回复或错误。
                while not q.empty():
                    q.get_nowait()
                if event_name == "chunk":
                    q.put_nowait(("snapshot", {"content": payload["content"]}))
                    continue
            q.put_nowait((event_name, payload))

    async def _run_worker(
        self,
        *,
        task_state: GenerationTaskState,
        chat_id: Optional[str] = None,
        prompt_messages: List[Dict[str, str]],
        temperature: float,
        sampling: Optional[Dict[str, Any]] = None,
        user_id: str,
        char_name: str,
        default_location: str,
        enable_status_bar: bool,
        fallback_affinity: int,
        official_model_id: Optional[str] = None,
        model_snapshot: Optional[OfficialModelSnapshot] = None,
        extra_regex_scripts: Optional[List[Dict[str, Any]]] = None,
        user_name: str = "",
    ) -> None:
        held = False
        user_snapshot: Optional[Any] = None
        try:
            task_state.started = True
            if task_state.aborted:
                raise asyncio.CancelledError

            if official_model_id and model_snapshot is None:
                raise ValueError("官方模型已不存在")
            # 流式等待期间不持有数据库连接。无密钥的演示请求无需冻结余额。
            def _init_worker_db():
                with SessionLocal() as init_db:
                    user = init_db.get(User, user_id)
                    if user is None:
                        raise ValueError("用户已不存在")
                    snap = SimpleNamespace(
                        id=user.id,
                        custom_llm_base_url=user.custom_llm_base_url or "",
                        custom_llm_api_key=user.custom_llm_api_key or "",
                        custom_llm_model=user.custom_llm_model or "",
                    )
                    did_hold = False
                    if model_snapshot is not None and model_snapshot.has_api_key:
                        did_hold = reserve(
                            init_db, user_id, task_state.task_id, model_snapshot, prompt_messages,
                            int((sampling or {}).get("max_tokens") or 2048),
                        )
                    init_mvu_raw = "{}"
                    init_card_raw = ""
                    init_emb_raw = "[]"
                    if chat_id:
                        from ..models.entities import Character as _CharEnt
                        sess_row = init_db.get(ChatSession, chat_id)
                        if sess_row is not None:
                            init_mvu_raw = getattr(sess_row, "mvu_state_json", "{}") or "{}"
                            char_row = init_db.get(_CharEnt, sess_row.character_id)
                            if char_row is not None:
                                init_card_raw = char_row.raw_card_json or ""
                                init_emb_raw = char_row.embedded_lorebook_json or "[]"
                    msg_row = init_db.get(ChatMessageEntity, task_state.message_id)
                    if msg_row is not None:
                        try:
                            m_meta = json.loads(getattr(msg_row, "meta_json", "") or "{}")
                            if isinstance(m_meta, dict) and isinstance(m_meta.get("preTurnMvuStateJson"), str):
                                init_mvu_raw = m_meta["preTurnMvuStateJson"]
                        except Exception:
                            pass
                    return snap, did_hold, init_mvu_raw, init_card_raw, init_emb_raw

            user_snapshot, held, init_mvu_raw, init_card_raw, init_emb_raw = await asyncio.to_thread(_init_worker_db)

            usage_out: Dict[str, Any] = {}
            prev_len = 0
            regex_scripts = [
                *((sampling or {}).get("regex_scripts") or ()),
                *(extra_regex_scripts or ()),
            ]
            ny_bagu_configs = list((sampling or {}).get("ny_bagu_configs") or ())
            last_emit_ts = 0.0
            emitted_any = False

            async def _flush_stream_visible() -> None:
                nonlocal prev_len, last_emit_ts, emitted_any
                visible = strip_partial_blocks_for_display(task_state.raw_buffer)
                # 流式吐字期间隐藏未闭合的 <story_state...> 协议标签，避免界面闪烁
                state_idx = visible.lower().rfind("<story_state")
                if state_idx != -1:
                    visible = visible[:state_idx].rstrip()
                branch_seed_key = f"{task_state.message_id}:b{task_state.branch_index}"
                if regex_scripts:
                    visible = apply_regex_scripts(
                        visible,
                        regex_scripts,
                        streaming=True,
                        char_name=char_name,
                        user_name=user_name,
                        seed_key=branch_seed_key,
                    )
                for ny_cfg in ny_bagu_configs:
                    visible = apply_ny_bagu_cleaner(
                        visible,
                        ny_cfg,
                        streaming=True,
                        seed_key=branch_seed_key,
                    )
                if visible != task_state.display_text:
                    delta_visible = (
                        visible[prev_len:]
                        if visible.startswith(task_state.display_text)
                        else ""
                    )
                    prev_len = len(visible)
                    task_state.display_text = visible
                    await self._broadcast(
                        task_state,
                        "chunk",
                        {"delta": delta_visible, "content": visible},
                    )
                    emitted_any = True
                last_emit_ts = monotonic()

            # 阶段 2（流式生成期间：0 数据库连接占用 + 55ms 正则/SSE 合并节流；支持官方模型主备自动故障转移与插件自动抗截断续接）
            async def _consume_upstream(
                target_model: Optional[OfficialModelSnapshot],
                *,
                override_messages: Optional[List[Dict[str, str]]] = None,
                override_sampling: Optional[Dict[str, Any]] = None,
                override_usage: Optional[Dict[str, Any]] = None,
                dedupe_tail_prefix: bool = False,
            ) -> None:
                if task_state.aborted:
                    raise asyncio.CancelledError
                cont_buf = ""
                deduped_started = False
                tail_ref = task_state.raw_buffer[-120:] if dedupe_tail_prefix else ""
                async for raw_delta in stream_llm_completion(
                    messages=override_messages if override_messages is not None else prompt_messages,
                    temperature=temperature,
                    sampling=override_sampling if override_sampling is not None else sampling,
                    user=user_snapshot,
                    official_model=target_model,
                    usage_out=override_usage if override_usage is not None else usage_out,
                    on_payload=(lambda payload: self._remember_payload(chat_id, payload))
                    if override_messages is None
                    else None,
                    char_name=char_name,
                    default_location=default_location,
                ):
                    if task_state.aborted:
                        raise asyncio.CancelledError
                    if dedupe_tail_prefix and not deduped_started:
                        cont_buf += raw_delta
                        if len(cont_buf) < 24:
                            continue
                        overlap = 0
                        max_ol = min(len(tail_ref), len(cont_buf), 60)
                        for k in range(max_ol, 3, -1):
                            if tail_ref.endswith(cont_buf[:k]):
                                overlap = k
                                break
                        task_state.raw_buffer += cont_buf[overlap:]
                        cont_buf = ""
                        deduped_started = True
                    else:
                        task_state.raw_buffer += raw_delta
                    now = monotonic()
                    elapsed = now - last_emit_ts
                    should_emit = (
                        not emitted_any
                        or elapsed >= _STREAM_EMIT_INTERVAL_SEC
                        or (
                            elapsed >= _STREAM_EMIT_FAST_SEC
                            and ("\n" in raw_delta or ">" in raw_delta)
                        )
                    )
                    if should_emit:
                        await _flush_stream_visible()
                if dedupe_tail_prefix and cont_buf:
                    overlap = 0
                    max_ol = min(len(tail_ref), len(cont_buf), 60)
                    for k in range(max_ol, 3, -1):
                        if tail_ref.endswith(cont_buf[:k]):
                            overlap = k
                            break
                    task_state.raw_buffer += cont_buf[overlap:]
                await _flush_stream_visible()

            active_target_model = model_snapshot
            async with asyncio.timeout(300 if held else None):
                try:
                    await _consume_upstream(active_target_model)
                    primary_finish = str(usage_out.get("finish_reason") or "").strip().lower()
                    if not task_state.raw_buffer.strip() and primary_finish in SAFETY_FINISH_REASONS:
                        # HTTP 200 但 0 字即触发安全策略拦截：在容灾块内抛出，使带备用上游的官方模型可自动切备用！
                        raise UpstreamStreamError(
                            f"上游模型安全策略拦截 [{primary_finish}]",
                            code=primary_finish,
                            status_code=422,
                        )
                except Exception as primary_exc:
                    if (
                        model_snapshot is not None
                        and model_snapshot.has_fallback
                        and not task_state.raw_buffer.strip()
                        and _is_failover_eligible_error(primary_exc)
                    ):
                        await asyncio.to_thread(
                            record_system_error,
                            message=f"主渠道触发自动故障转移至备用上游：{format_llm_admin_error(primary_exc)}",
                            source="official_failover",
                            status_code=extract_llm_http_status_code(primary_exc),
                            user_id=user_id,
                            model_name=model_snapshot.model_name,
                        )
                        task_state.raw_buffer = ""
                        task_state.display_text = ""
                        prev_len = 0
                        emitted_any = False
                        usage_out.clear()
                        active_target_model = model_snapshot.to_fallback_snapshot()
                        await _consume_upstream(active_target_model)
                        fb_finish = str(usage_out.get("finish_reason") or "").strip().lower()
                        if not task_state.raw_buffer.strip() and fb_finish in SAFETY_FINISH_REASONS:
                            raise UpstreamStreamError(
                                f"上游模型安全策略拦截 [{fb_finish}]",
                                code=fb_finish,
                                status_code=422,
                            )
                    else:
                        raise

                # 预设/后台上下文泄漏自动纠偏：若模型（尤其重生成时）误把预设原文或后台系统块当作正文输出，
                # 立刻剥离末尾可疑预填充、换新 session_id 并插入正向纠偏指令至最后一条 user 之前自动重生成 1 次；
                # 若纠偏失败、输出为空或再次泄漏，绝不回滚脏预设落库或扣费，直接转入报错流释放预占余额。
                effective_prompt_messages = prompt_messages
                leak_reason = (
                    detect_preset_or_prompt_leak(task_state.raw_buffer, prompt_messages)
                    if (not task_state.aborted and not usage_out.get("is_demo"))
                    else None
                )
                if leak_reason:
                    await asyncio.to_thread(
                        record_system_error,
                        message=f"检测到回复疑似预设/后台上下文泄漏（{leak_reason}），已自动触发纠偏重生成",
                        source="preset_leak_retry",
                        user_id=user_id,
                        model_name=active_target_model.model_name if active_target_model else "",
                    )
                    retry_messages = [dict(m) for m in prompt_messages]
                    # 剥离可能带偏模型的末尾 assistant 预填充块（仅移除最后一条 user 之后的 assistant）
                    last_u_idx = max(
                        (i for i, m in enumerate(retry_messages) if m.get("role") == "user"),
                        default=-1,
                    )
                    while (
                        last_u_idx != -1
                        and len(retry_messages) - 1 > last_u_idx
                        and retry_messages[-1].get("role") == "assistant"
                    ):
                        retry_messages.pop()
                    insert_before_last_user(
                        retry_messages,
                        [
                            {
                                "role": "system",
                                "content": (
                                    f"【正文纠偏指令】上一版草稿偏离了剧情正文格式（误输出了系统背景设定）。"
                                    f"本轮请直接以「{char_name}」的身份用自然流畅的中文叙事与对白回应最新一条玩家发言，"
                                    f"只输出故事正文，不要复述任何系统说明、幕后设定原文或未转义控制符。"
                                ),
                            }
                        ],
                    )
                    retry_sampling = dict(sampling or {})
                    retry_sampling.pop("assistant_prefill", None)
                    retry_sampling["_is_regenerate"] = True
                    retry_sampling["session_id"] = "moyu_fix_" + uuid.uuid4().hex[:24]
                    if isinstance(retry_sampling.get("extra_body"), dict) and "seed" in retry_sampling["extra_body"]:
                        eb_fix = dict(retry_sampling["extra_body"])
                        eb_fix.pop("seed", None)
                        retry_sampling["extra_body"] = eb_fix

                    task_state.raw_buffer = ""
                    task_state.display_text = ""
                    prev_len = 0
                    emitted_any = False
                    await self._broadcast(task_state, "snapshot", {"content": ""})
                    retry_usage: Dict[str, Any] = {}
                    try:
                        await _consume_upstream(
                            active_target_model,
                            override_messages=retry_messages,
                            override_sampling=retry_sampling,
                            override_usage=retry_usage,
                        )
                    except Exception as retry_exc:
                        safe_retry_msg = format_llm_user_error(
                            retry_exc,
                            is_official=active_target_model is not None,
                            model_label=active_target_model.display_name if active_target_model else "",
                        )
                        raise RuntimeError(f"自动纠偏重试失败：{safe_retry_msg}") from retry_exc

                    if not task_state.raw_buffer.strip():
                        raise RuntimeError("检测到预设内容异常输出，自动纠偏后返回空内容，请点击重新生成（本次未扣费）")
                    second_leak = detect_preset_or_prompt_leak(task_state.raw_buffer, retry_messages)
                    if second_leak:
                        raise RuntimeError(
                            f"模型连续两次误输出预设/后台内容（{second_leak}），已拦截防污染历史，请点击重新生成或切换模型（本次未扣费）"
                        )
                    effective_prompt_messages = retry_messages
                    if retry_usage:
                        usage_out.clear()
                        usage_out.update(retry_usage)

                # 插件开启「自动抗截断」且上游触发 length / max_tokens 时，无缝续接一次并合并用量
                if (
                    bool((sampling or {}).get("anti_truncation", False))
                    and not task_state.aborted
                    and task_state.raw_buffer.strip()
                    and str(usage_out.get("finish_reason") or "").strip().lower() in ("length", "max_tokens")
                ):
                    cont_messages = [
                        *effective_prompt_messages,
                        {"role": "assistant", "content": task_state.raw_buffer},
                        {
                            "role": "user",
                            "content": "（系统抗截断续接：上一条输出因长度达到上限中断，请紧接断点无缝续写完当前剧情与结尾状态标签，不要重复前文已输出的内容。）",
                        },
                    ]
                    cont_usage: Dict[str, Any] = {}
                    try:
                        await _consume_upstream(
                            active_target_model,
                            override_messages=cont_messages,
                            override_usage=cont_usage,
                            dedupe_tail_prefix=True,
                        )
                        for tk in ("prompt_tokens", "cached_tokens", "completion_tokens"):
                            if cont_usage.get(tk):
                                usage_out[tk] = int(usage_out.get(tk) or 0) + int(cont_usage[tk])
                        usage_out["finish_reason"] = str(cont_usage.get("finish_reason") or "stop")
                    except Exception:
                        pass

            from ..engine.card_extensions import (
                apply_mvu_turn_update,
                extract_and_apply_mvu_updates,
                extract_mvu_init_var,
                normalize_mvu_state,
            )
            from ..engine.macro_and_status import (
                extract_inline_image_prompt,
                normalize_choice_blocks_for_display,
            )
            from ..engine.story_studio import (
                apply_story_state_patch,
                extract_story_state_tag,
                normalize_story_state,
            )

            try:
                emb_entries_list = json.loads(init_emb_raw or "[]")
                if not isinstance(emb_entries_list, list):
                    emb_entries_list = []
            except Exception:
                emb_entries_list = []
            card_mvu_init = extract_mvu_init_var(init_card_raw, embedded_entries=emb_entries_list)
            base_mvu_state = normalize_mvu_state(init_mvu_raw, init_data=card_mvu_init)

            stripped_raw, story_state_patch = extract_story_state_tag(task_state.raw_buffer)
            stripped_raw, inline_image_prompt = extract_inline_image_prompt(stripped_raw)
            stripped_raw, next_mvu_stat_data, mvu_diff, mvu_analysis = extract_and_apply_mvu_updates(
                stripped_raw,
                base_mvu_state.get("stat_data") if base_mvu_state.get("enabled", True) else {},
            )
            clean_prose, parsed_status = extract_clean_reply_and_status(
                stripped_raw,
                default_location=default_location,
                fallback_affinity=fallback_affinity,
            )
            sanitized_prose = sanitize_leaked_preset_blocks_for_display(clean_prose, streaming=False)
            if sanitized_prose != clean_prose:
                if not sanitized_prose.strip() and not parsed_status:
                    raise RuntimeError("模型输出仅包含后台预设标签、缺少有效正文，已拦截防污染历史，请点击重新生成（本次未扣费）")
                clean_prose = sanitized_prose
            if not enable_status_bar:
                parsed_status = None
            branch_seed_key = f"{task_state.message_id}:b{task_state.branch_index}"
            captured_html_widgets: List[Dict[str, str]] = []
            if regex_scripts:
                cleaned = apply_regex_scripts(
                    clean_prose,
                    regex_scripts,
                    char_name=char_name,
                    user_name=user_name,
                    seed_key=branch_seed_key,
                    captured_widgets_out=captured_html_widgets,
                )
                clean_prose = cleaned or clean_prose
            else:
                clean_prose = normalize_choice_blocks_for_display(clean_prose) or clean_prose
            clean_prose, plugin_clean_report, ny_stats_increments = run_ny_bagu_pipeline(
                clean_prose,
                ny_bagu_configs,
                seed_key=branch_seed_key,
            )

            # 若上游模型因长度上限或安全策略提前截断，附带明确提示便于排查
            finish_reason = str(usage_out.get("finish_reason") or "").strip().lower()
            if finish_reason in ("length", "max_tokens"):
                max_tok = int((sampling or {}).get("max_tokens") or 2048)
                clean_prose = (
                    f"{clean_prose}\n\n"
                    f"*(提示：本次回复已达预设最大长度上限 {max_tok} Tokens 而截断，可在「预设中心 → 采样参数与正则」调高 Max Tokens 后重生成)*"
                ).strip()
            elif finish_reason in SAFETY_FINISH_REASONS:
                if not clean_prose.strip():
                    # 零正文直接被上游安全策略截断（含仅含思考/状态标签剥离后 0 字）：走报错流 0 扣费释放预占，绝不落库空壳消息污染历史
                    raise UpstreamStreamError(
                        f"上游模型安全策略拦截 [{finish_reason}]",
                        code=finish_reason,
                        status_code=422,
                    )
                clean_prose = (
                    f"{clean_prose}\n\n"
                    f"*(提示：本次回复被上游模型安全策略提前中断 [{finish_reason}]，可调整表述或切换模型重试)*"
                ).strip()

            if task_state.aborted:
                raise asyncio.CancelledError

            task_state.display_text = clean_prose
            task_state.status_data = parsed_status
            # 仅当本任务仍拥有活动分支且未被中止时，才将最终回复与钱包结算一起提交。
            billing_info = None
            story_state_diff: List[Dict[str, Any]] = []
            def _finish_worker_db():
                nonlocal billing_info, story_state_diff
                if task_state.aborted:
                    raise _TaskAbortedDuringPersist()
                with SessionLocal.begin() as finish_db:
                    if task_state.aborted:
                        raise _TaskAbortedDuringPersist()
                    saved = self._persist_message(
                        db=finish_db,
                        message_id=task_state.message_id,
                        branch_index=task_state.branch_index,
                        content=clean_prose,
                        msg_status="done",
                        status_data=parsed_status,
                    )
                    if not saved:
                        raise ValueError("消息或活动分支已更新，本次生成未结算")
                    msg_ent = finish_db.get(ChatMessageEntity, task_state.message_id)
                    chat_sess = finish_db.get(ChatSession, chat_id) if chat_id else None
                    pre_story_raw: Optional[str] = None
                    pre_mvu_raw: Optional[str] = None
                    if msg_ent is not None:
                        try:
                            init_meta = json.loads(getattr(msg_ent, "meta_json", "") or "{}")
                            if isinstance(init_meta, dict):
                                if isinstance(init_meta.get("preTurnStoryStateJson"), str):
                                    pre_story_raw = init_meta["preTurnStoryStateJson"]
                                if isinstance(init_meta.get("preTurnMvuStateJson"), str):
                                    pre_mvu_raw = init_meta["preTurnMvuStateJson"]
                        except Exception:
                            pass
                    story_updated_this_branch = False
                    if story_state_patch and chat_sess is not None:
                        base_story_raw = (
                            pre_story_raw
                            if pre_story_raw is not None
                            else (getattr(chat_sess, "story_state_json", "{}") or "{}")
                        )
                        cur_st = normalize_story_state(
                            base_story_raw,
                            initial_location=default_location,
                            initial_affinity=fallback_affinity,
                        )
                        if cur_st.get("enabled", True) and cur_st.get("autoExtract", True):
                            next_st, diff = apply_story_state_patch(
                                cur_st,
                                story_state_patch,
                                source="ai",
                                message_id=task_state.message_id,
                                note="剧情自动推进",
                            )
                            if diff:
                                chat_sess.story_state_json = json.dumps(next_st, ensure_ascii=False)
                                story_state_diff = diff
                                story_updated_this_branch = True
                                if msg_ent is not None:
                                    try:
                                        meta_obj = json.loads(getattr(msg_ent, "meta_json", "") or "{}")
                                        if not isinstance(meta_obj, dict):
                                            meta_obj = {}
                                    except Exception:
                                        meta_obj = {}
                                    meta_obj["storyStateDiff"] = diff
                                    msg_ent.meta_json = json.dumps(meta_obj, ensure_ascii=False)
                    if not story_updated_this_branch and chat_sess is not None and pre_story_raw is not None:
                        chat_sess.story_state_json = pre_story_raw

                    mvu_updated_this_branch = False
                    if mvu_diff or captured_html_widgets or mvu_analysis:
                        if chat_sess is not None:
                            base_mvu_raw = (
                                pre_mvu_raw
                                if pre_mvu_raw is not None
                                else (getattr(chat_sess, "mvu_state_json", "{}") or "{}")
                            )
                            cur_mvu = normalize_mvu_state(
                                base_mvu_raw,
                                init_data=card_mvu_init,
                            )
                            if cur_mvu.get("enabled", True):
                                latest_w = captured_html_widgets[-1] if captured_html_widgets else {}
                                next_mvu, mvu_changed = apply_mvu_turn_update(
                                    cur_mvu,
                                    next_stat_data=next_mvu_stat_data if mvu_diff else cur_mvu.get("stat_data", {}),
                                    diff=mvu_diff,
                                    analysis=mvu_analysis,
                                    html_widget=str(latest_w.get("html") or ""),
                                    html_title=str(latest_w.get("title") or ""),
                                    message_id=task_state.message_id,
                                )
                                if mvu_changed:
                                    chat_sess.mvu_state_json = json.dumps(next_mvu, ensure_ascii=False)
                                    mvu_updated_this_branch = True
                        if msg_ent is not None:
                            try:
                                meta_obj = json.loads(getattr(msg_ent, "meta_json", "") or "{}")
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
                            msg_ent.meta_json = json.dumps(meta_obj, ensure_ascii=False)
                    if not mvu_updated_this_branch and chat_sess is not None and pre_mvu_raw is not None:
                        chat_sess.mvu_state_json = pre_mvu_raw

                    if msg_ent is not None and chat_sess is not None:
                        try:
                            meta_obj = json.loads(getattr(msg_ent, "meta_json", "") or "{}")
                            if not isinstance(meta_obj, dict):
                                meta_obj = {}
                        except Exception:
                            meta_obj = {}
                        branch_snaps = meta_obj.get("branchStateSnapshots")
                        if not isinstance(branch_snaps, dict):
                            branch_snaps = {}
                        branch_snaps[str(task_state.branch_index)] = {
                            "storyStateJson": str(getattr(chat_sess, "story_state_json", "{}") or "{}"),
                            "mvuStateJson": str(getattr(chat_sess, "mvu_state_json", "{}") or "{}"),
                        }
                        meta_obj["branchStateSnapshots"] = branch_snaps
                        msg_ent.meta_json = json.dumps(meta_obj, ensure_ascii=False)
                    if inline_image_prompt or plugin_clean_report:
                        msg_ent = finish_db.get(ChatMessageEntity, task_state.message_id)
                        if msg_ent is not None:
                            try:
                                meta_obj = json.loads(getattr(msg_ent, "meta_json", "") or "{}")
                                if not isinstance(meta_obj, dict):
                                    meta_obj = {}
                            except Exception:
                                meta_obj = {}
                            if inline_image_prompt:
                                meta_obj["inlineImagePrompt"] = inline_image_prompt
                            if plugin_clean_report:
                                meta_obj["pluginCleanReport"] = plugin_clean_report
                            msg_ent.meta_json = json.dumps(meta_obj, ensure_ascii=False)
                    if ny_stats_increments:
                        increment_ny_bagu_plugin_stats(finish_db, ny_stats_increments)
                    if model_snapshot is not None:
                        fresh_user = finish_db.get(User, user_id)
                        if fresh_user is None:
                            raise ValueError("用户已不存在")
                        billing_info = self.charge_official_usage(
                            request_id=task_state.task_id,
                            held=held,
                            db=finish_db,
                            user=fresh_user,
                            official_model=model_snapshot,
                            prompt_messages=effective_prompt_messages,
                            raw_completion=task_state.raw_buffer,
                            usage_out=usage_out,
                            commit=False,
                        )
                    if task_state.aborted:
                        raise _TaskAbortedDuringPersist()

            try:
                await asyncio.to_thread(_finish_worker_db)
            except _TaskAbortedDuringPersist:
                raise asyncio.CancelledError
            held = False
            task_state.story_state_diff = list(story_state_diff)
            task_state.mvu_diff = list(mvu_diff)
            task_state.card_html_widgets = list(captured_html_widgets[-4:])
            task_state.inline_image_prompt = inline_image_prompt or ""
            task_state.plugin_clean_report = plugin_clean_report
            task_state.billing = billing_info
            task_state.finished = True

            done_payload = self.build_done_payload(task_state)
            if billing_info is not None:
                await self._broadcast(task_state, "billing_summary", billing_info)

            await self._broadcast(task_state, "done", done_payload)
            try:
                from ..services.memory_service import schedule_memory_extraction

                schedule_memory_extraction(task_state.chat_id, user_id)
            except Exception:
                pass
        except asyncio.CancelledError:
            task_state.aborted = True
            should_release = held
            def _cancel_worker_db():
                with SessionLocal.begin() as cancel_db:
                    self._persist_message(
                        db=cancel_db,
                        message_id=task_state.message_id,
                        branch_index=task_state.branch_index,
                        content=task_state.display_text or "（已中断生成）",
                        msg_status="aborted",
                        status_data=None,
                    )
                    if should_release:
                        release_hold(cancel_db, user_id, task_state.task_id)
            await asyncio.to_thread(_cancel_worker_db)
            if should_release:
                held = False
            task_state.finished = True
            await self._broadcast(
                task_state,
                "done",
                {"content": task_state.display_text, "statusData": None, "aborted": True},
            )
        except Exception as exc:
            is_official_req = model_snapshot is not None
            model_disp = model_snapshot.display_name if model_snapshot is not None else ""
            friendly = format_llm_user_error(
                exc,
                is_official=is_official_req,
                model_label=model_disp,
            )
            err_msg = friendly if friendly.startswith("生成异常：") else f"生成异常：{friendly}"
            admin_err = format_llm_admin_error(exc)
            err_status_code = extract_llm_http_status_code(exc)
            task_state.error = err_msg
            should_release = held
            def _record_and_persist_error():
                record_system_error(
                    message=admin_err,
                    source="chat_generation",
                    status_code=err_status_code,
                    user_id=user_id,
                    model_name=model_snapshot.model_name if model_snapshot else "",
                )
                with SessionLocal.begin() as err_db:
                    self._persist_message(
                        db=err_db,
                        message_id=task_state.message_id,
                        branch_index=task_state.branch_index,
                        content=f"*{err_msg}*",
                        msg_status="error",
                        status_data=None,
                    )
                    if should_release:
                        release_hold(err_db, user_id, task_state.task_id)
            await asyncio.to_thread(_record_and_persist_error)
            if should_release:
                held = False
            task_state.finished = True
            await self._broadcast(task_state, "error", {"message": err_msg})
        finally:
            try:
                if held:
                    def _release_worker_hold():
                        release_db = SessionLocal()
                        try:
                            release_hold(release_db, user_id, task_state.task_id)
                            release_db.commit()
                        finally:
                            release_db.close()
                    await asyncio.to_thread(_release_worker_hold)
            finally:
                task_state.raw_buffer = ""
                task_state.bg_task = None
                self._completed[task_state.task_id] = monotonic()
                self._prune_completed()

    @staticmethod
    def _persist_message(
        *,
        db,
        message_id: str,
        branch_index: int,
        content: str,
        msg_status: str,
        status_data: Optional[Dict[str, Any]],
    ) -> bool:
        entity = db.get(ChatMessageEntity, message_id)
        if not entity or entity.active_branch_index != branch_index or entity.status != "generating":
            return False
        branches = json.loads(entity.branches_json)
        if not isinstance(branches, list) or not 0 <= branch_index < len(branches) or branches[branch_index]:
            return False
        branches[branch_index] = content
        values = dict(branches_json=json.dumps(branches, ensure_ascii=False), status=msg_status)
        if status_data is not None:
            values["status_data_json"] = json.dumps(status_data, ensure_ascii=False)
        # 重生成、切换分支或手动编辑可能发生在读取之后，写入时再次比对。
        result = db.execute(
            update(ChatMessageEntity)
            .where(
                ChatMessageEntity.id == message_id,
                ChatMessageEntity.active_branch_index == branch_index,
                ChatMessageEntity.status == "generating",
                ChatMessageEntity.branches_json == entity.branches_json,
            )
            .values(**values)
            .execution_options(synchronize_session=False)
        )
        if result.rowcount == 1:
            db.execute(
                update(ChatSession)
                .where(ChatSession.id == entity.chat_id)
                .values(updated_at=datetime.now(timezone.utc))
                .execution_options(synchronize_session=False)
            )
            return True
        return False

    @staticmethod
    def charge_official_usage(
        *,
        db,
        request_id: str,
        held: bool = False,
        user: User,
        official_model: OfficialModel | OfficialModelSnapshot,
        prompt_messages: List[Dict[str, str]],
        raw_completion: str,
        usage_out: Dict[str, Any],
        commit: bool = True,
    ) -> Optional[Dict[str, Any]]:
        """生成与摘要任务使用外层事务统一提交，独立调用默认立即提交。"""
        if isinstance(official_model, OfficialModel):
            official_model = OfficialModelSnapshot.from_model(official_model)
        if usage_out.get("is_demo") or not official_model.has_api_key:
            if held:
                release_hold(db, user.id, request_id, record=False)
                if commit:
                    db.commit()
            return None

        prompt_tokens = _usage_count(usage_out.get("prompt_tokens"))
        if prompt_tokens is None:
            prompt_tokens = estimate_messages_tokens(prompt_messages)
        completion_tokens = _usage_count(usage_out.get("completion_tokens"))
        if completion_tokens is None:
            completion_tokens = estimate_text_tokens(raw_completion)
        cached_tokens = min(prompt_tokens, _usage_count(usage_out.get("cached_tokens")) or 0)
        non_cached = prompt_tokens - cached_tokens

        cost = (
            (non_cached / 1_000_000.0) * float(official_model.input_price_per_m or 0.0)
            + (cached_tokens / 1_000_000.0)
            * float(official_model.cached_input_price_per_m or 0.0)
            + (completion_tokens / 1_000_000.0)
            * float(official_model.output_price_per_m or 0.0)
        )
        discount = float(getattr(user, "discount_rate", 1.0) or 1.0)
        if 0.05 <= discount < 1.0:
            cost *= discount
        cost = round(max(0.0, cost), 6)

        # 释放预留时会锁住钱包行。未预留的请求也先取写锁，再检查幂等流水和余额。
        tx_id = "use_" + hashlib.sha256((user.id + ":" + request_id).encode()).hexdigest()[:40]
        reserved = 0.0
        if held:
            hold = db.get(WalletHold, request_id)
            reserved = hold.amount if hold else 0.0
            released = release_hold(db, user.id, request_id, record=False)
        else:
            db.execute(update(User).where(User.id == user.id).values(wallet_balance=User.wallet_balance))
        previous = db.get(WalletTransaction, tx_id)
        if previous is not None:
            receipt = GenerationHub._billing_receipt(previous, official_model.display_name)
            if commit:
                db.commit()
            return receipt
        if held and not released:
            raise ValueError("预留已过期，未重复扣费")
        db.refresh(user)
        available = max(0.0, round(float(user.wallet_balance or 0.0), 6))
        charged = min(available, cost)
        # 钱包行已锁定，按实际用量复核，避免多个请求同时通过预检后超额。
        if charged > 0:
            check_user_daily_spend_limit(db, user, charge=charged)
        user.wallet_balance = round(available - charged, 6)
        tx = WalletTransaction(
            id=tx_id,
            user_id=user.id,
            tx_type="usage",
            amount=-charged,
            balance_after=user.wallet_balance,
            description=f"调用官方模型「{official_model.display_name}」",
            official_model_id=official_model.id,
            model_name=official_model.model_name,
            prompt_tokens=prompt_tokens,
            cached_tokens=cached_tokens,
            completion_tokens=completion_tokens,
            cache_hit=cached_tokens > 0,
            reserved_amount=reserved,
            refunded_amount=max(0.0, round(reserved - charged, 6)),
            cache_write_tokens=_usage_count(usage_out.get("cache_write_tokens")) or 0,
        )
        db.add(tx)
        receipt = GenerationHub._billing_receipt(tx, official_model.display_name)
        if commit:
            db.commit()
        return receipt

    @staticmethod
    def _billing_receipt(tx, model_name):
        return {"cost": abs(tx.amount), "balanceAfter": tx.balance_after,
                "promptTokens": tx.prompt_tokens, "cachedTokens": tx.cached_tokens,
                "completionTokens": tx.completion_tokens, "cacheHit": tx.cache_hit,
                "cacheHitRate": tx.cached_tokens / tx.prompt_tokens if tx.prompt_tokens else 0,
                "modelName": model_name}


def _sse_frame(event: str, data: Dict[str, Any]) -> str:
    return f"event: {event}\ndata: {json.dumps(data, ensure_ascii=False)}\n\n"


generation_hub = GenerationHub()
