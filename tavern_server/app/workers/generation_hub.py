import asyncio
from collections import OrderedDict
from time import monotonic
import hashlib
from sqlalchemy import update
from sqlalchemy.exc import IntegrityError
from dataclasses import dataclass, field
import json
from typing import Any, AsyncGenerator, Dict, List, Optional
import uuid
from ..core.database import SessionLocal
from ..engine.macro_and_status import (
    apply_regex_scripts,
    extract_clean_reply_and_status,
    strip_partial_blocks_for_display,
)
from ..engine.model_context import estimate_messages_tokens, estimate_text_tokens
from ..models.entities import ChatMessageEntity, OfficialModel, User, WalletHold, WalletTransaction
from ..services.wallet_holds import reserve, release_hold
from ..services.llm_client import stream_llm_completion


@dataclass
class GenerationTaskState:
    task_id: str
    message_id: str
    branch_index: int
    owner_id: str = ""
    raw_buffer: str = ""
    display_text: str = ""
    status_data: Optional[Dict[str, Any]] = None
    billing: Optional[Dict[str, Any]] = None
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

    def __init__(self) -> None:
        self._last_payloads = {}
        self._tasks: Dict[str, GenerationTaskState] = {}
        self._completed: OrderedDict[str, float] = OrderedDict()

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
        task_state = GenerationTaskState(
            task_id=task_id,
            message_id=message_id,
            branch_index=branch_index, owner_id=user_id,
        )
        self._tasks[task_id] = task_state

        task_state.bg_task = asyncio.create_task(
            self._run_worker(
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
                extra_regex_scripts=extra_regex_scripts,
                user_name=user_name,
            )
        )
        return task_state

    def abort_task(self, task_id: str) -> bool:
        task_state = self._tasks.get(task_id)
        if not task_state or task_state.finished:
            return False
        task_state.aborted = True
        if task_state.started and task_state.bg_task and not task_state.bg_task.done():
            task_state.bg_task.cancel()
        return True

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
                yield _sse_frame(
                    "done",
                    {
                        "content": task_state.display_text,
                        "statusData": task_state.status_data,
                        "billing": task_state.billing,
                    },
                )
                return

            while True:
                event_name, payload = await queue.get()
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
        extra_regex_scripts: Optional[List[Dict[str, Any]]] = None,
        user_name: str = "",
    ) -> None:
        db = SessionLocal()
        held = False
        try:
            task_state.started = True
            if task_state.aborted:
                raise asyncio.CancelledError
            user = db.get(User, user_id)
            official_model = (
                db.get(OfficialModel, official_model_id)
                if official_model_id
                else None
            )
            usage_out: Dict[str, Any] = {}
            prev_len = 0
            regex_scripts = [
                *((sampling or {}).get("regex_scripts") or ()),
                *(extra_regex_scripts or ()),
            ]

            if official_model:
                held = reserve(db, user_id, task_state.task_id, official_model, prompt_messages,
                               int((sampling or {}).get("max_tokens") or 2048))
            async with asyncio.timeout(300 if held else None):
                async for raw_delta in stream_llm_completion(
                    messages=prompt_messages,
                    temperature=temperature,
                    sampling=sampling,
                    user=user,
                    official_model=official_model,
                    usage_out=usage_out,
                    on_payload=lambda payload: self._remember_payload(chat_id, payload),
                    char_name=char_name,
                    default_location=default_location,
                ):
                    task_state.raw_buffer += raw_delta
                    visible = strip_partial_blocks_for_display(task_state.raw_buffer)
                    if regex_scripts:
                        visible = apply_regex_scripts(
                            visible, regex_scripts, streaming=True,
                            char_name=char_name, user_name=user_name,
                        )
                    if visible != task_state.display_text:
                        delta_visible = visible[prev_len:] if visible.startswith(task_state.display_text) else ""
                        prev_len = len(visible)
                        task_state.display_text = visible
                        await self._broadcast(
                            task_state,
                            "chunk",
                            {"delta": delta_visible, "content": visible},
                        )

            clean_prose, parsed_status = extract_clean_reply_and_status(
                task_state.raw_buffer,
                default_location=default_location,
                fallback_affinity=fallback_affinity,
            )
            if not enable_status_bar:
                parsed_status = None
            if regex_scripts:
                cleaned = apply_regex_scripts(
                    clean_prose, regex_scripts,
                    char_name=char_name, user_name=user_name,
                )
                clean_prose = cleaned or clean_prose

            # 若上游模型因长度上限或安全策略提前截断，附带明确提示便于排查
            finish_reason = str(usage_out.get("finish_reason") or "").strip().lower()
            if finish_reason in ("length", "max_tokens"):
                max_tok = int((sampling or {}).get("max_tokens") or 2048)
                clean_prose = (
                    f"{clean_prose}\n\n"
                    f"*(提示：本次回复已达预设最大长度上限 {max_tok} Tokens 而截断，可在「预设中心 → 采样参数与正则」调高 Max Tokens 后重生成)*"
                ).strip()
            elif finish_reason in (
                "content_filter",
                "safety",
                "prohibited_content",
                "blocklist",
                "recitation",
                "spii",
            ):
                clean_prose = (
                    f"{clean_prose}\n\n"
                    f"*(提示：本次回复被上游模型安全策略提前中断 [{finish_reason}]，可调整表述或切换模型重试)*"
                ).strip()

            task_state.display_text = clean_prose
            task_state.status_data = parsed_status
            task_state.finished = True

            self._persist_message(
                db=db,
                message_id=task_state.message_id,
                branch_index=task_state.branch_index,
                content=clean_prose,
                msg_status="done",
                status_data=parsed_status,
            )

            billing_info: Optional[Dict[str, Any]] = None
            if user is not None and official_model is not None:
                billing_info = self.charge_official_usage(
                    request_id=task_state.task_id,
                    held=held,
                    db=db,
                    user=user,
                    official_model=official_model,
                    prompt_messages=prompt_messages,
                    raw_completion=task_state.raw_buffer,
                    usage_out=usage_out,
                )

            done_payload: Dict[str, Any] = {
                "content": clean_prose,
                "statusData": parsed_status,
            }
            if billing_info is not None:
                await self._broadcast(task_state, "billing_summary", billing_info)
                task_state.billing = billing_info
                done_payload["billing"] = billing_info

            await self._broadcast(task_state, "done", done_payload)
        except asyncio.CancelledError:
            task_state.finished = True
            self._persist_message(
                db=db,
                message_id=task_state.message_id,
                branch_index=task_state.branch_index,
                content=task_state.display_text or "（已中断生成）",
                msg_status="aborted",
                status_data=None,
            )
            await self._broadcast(
                task_state,
                "done",
                {"content": task_state.display_text, "statusData": None},
            )
        except Exception as exc:
            db.rollback()
            err_msg = f"生成异常：{exc}"
            task_state.error = err_msg
            task_state.finished = True
            self._persist_message(
                db=db,
                message_id=task_state.message_id,
                branch_index=task_state.branch_index,
                content=task_state.display_text or f"*{err_msg}*",
                msg_status="error",
                status_data=None,
            )
            await self._broadcast(task_state, "error", {"message": err_msg})
        finally:
            try:
                if held:
                    db.rollback()
                    release_hold(db, user_id, task_state.task_id)
                    db.commit()
            finally:
                db.close()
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
    ) -> None:
        entity = db.get(ChatMessageEntity, message_id)
        if not entity:
            return
        try:
            branches = json.loads(entity.branches_json)
            if not isinstance(branches, list):
                branches = [""]
        except Exception:
            branches = [""]
        while len(branches) <= branch_index:
            branches.append("")
        branches[branch_index] = content
        entity.branches_json = json.dumps(branches, ensure_ascii=False)
        entity.active_branch_index = branch_index
        entity.status = msg_status
        if status_data is not None:
            entity.status_data_json = json.dumps(status_data, ensure_ascii=False)
        db.commit()

    @staticmethod
    def charge_official_usage(
        *,
        db,
        request_id: str,
        held: bool = False,
        user: User,
        official_model: OfficialModel,
        prompt_messages: List[Dict[str, str]],
        raw_completion: str,
        usage_out: Dict[str, int],
    ) -> Dict[str, Any]:
        prompt_tokens = int(
            usage_out.get("prompt_tokens", estimate_messages_tokens(prompt_messages))
        )
        cached_tokens = min(prompt_tokens, int(usage_out.get("cached_tokens") or 0))
        completion_tokens = int(
            usage_out.get("completion_tokens", estimate_text_tokens(raw_completion))
        )
        non_cached = max(0, prompt_tokens - cached_tokens)

        cost = (
            (non_cached / 1_000_000.0) * float(official_model.input_price_per_m or 0.0)
            + (cached_tokens / 1_000_000.0)
            * float(official_model.cached_input_price_per_m or 0.0)
            + (completion_tokens / 1_000_000.0)
            * float(official_model.output_price_per_m or 0.0)
        )
        cost = round(max(0.0, cost), 6)

        # 使用现有流水主键去重，让余额扣减与流水记录在同一个事务提交。
        tx_id = "use_" + hashlib.sha256((user.id + ":" + request_id).encode()).hexdigest()[:40]
        previous = db.get(WalletTransaction, tx_id)
        if previous is not None:
            return GenerationHub._billing_receipt(previous, official_model.display_name)
        tx = WalletTransaction(
            id=tx_id,
            user_id=user.id,
            tx_type="usage",
            amount=0.0,
            balance_after=0.0,
            description=f"调用官方模型「{official_model.display_name}」",
            official_model_id=official_model.id,
            model_name=official_model.model_name,
            prompt_tokens=prompt_tokens,
            cached_tokens=cached_tokens,
            completion_tokens=completion_tokens,
            cache_hit=cached_tokens > 0,
        )
        db.add(tx)
        try:
            db.flush()
        except IntegrityError:
            db.rollback()
            previous = db.get(WalletTransaction, tx_id)
            if previous is None:
                raise
            return GenerationHub._billing_receipt(previous, official_model.display_name)
        hold = db.get(WalletHold, request_id) if held else None
        tx.reserved_amount = hold.amount if hold else 0.0
        tx.cache_write_tokens = int(usage_out.get('cache_write_tokens', 0))
        if held and release_hold(db, user.id, request_id, record=False) != 1:
            db.rollback()
            raise ValueError("预留已过期，未重复扣费")
        # 先取得钱包行写锁，再读余额。并发请求各自以实际可扣余额记账。
        db.execute(update(User).where(User.id == user.id).values(wallet_balance=User.wallet_balance))
        db.refresh(user)
        available = max(0.0, float(user.wallet_balance or 0.0))
        charged = min(available, cost)
        user.wallet_balance = round(available - charged, 6)
        tx.refunded_amount = max(0.0, round(tx.reserved_amount - charged, 6))
        tx.amount = -charged
        tx.balance_after = user.wallet_balance
        db.commit()
        return GenerationHub._billing_receipt(tx, official_model.display_name)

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
