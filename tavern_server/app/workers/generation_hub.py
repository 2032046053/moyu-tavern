import asyncio
from dataclasses import dataclass, field
import json
from typing import Any, AsyncGenerator, Dict, List, Optional
import uuid
from ..core.database import SessionLocal
from ..engine.macro_and_status import (
    extract_clean_reply_and_status,
    strip_partial_blocks_for_display,
)
from ..engine.model_context import estimate_messages_tokens, estimate_text_tokens
from ..models.entities import ChatMessageEntity, OfficialModel, User, WalletTransaction
from ..services.llm_client import stream_llm_completion


@dataclass
class GenerationTaskState:
    task_id: str
    message_id: str
    branch_index: int
    raw_buffer: str = ""
    display_text: str = ""
    status_data: Optional[Dict[str, Any]] = None
    finished: bool = False
    aborted: bool = False
    error: Optional[str] = None
    subscribers: List[asyncio.Queue] = field(default_factory=list)
    bg_task: Optional[asyncio.Task] = None


class GenerationHub:
    """后台异步流式生成中心（移动端锁屏/断网自动后台续写并落库）。"""

    def __init__(self) -> None:
        self._tasks: Dict[str, GenerationTaskState] = {}

    def get_task(self, task_id: str) -> Optional[GenerationTaskState]:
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
    ) -> GenerationTaskState:
        task_id = f"tsk_{uuid.uuid4().hex[:16]}"
        task_state = GenerationTaskState(
            task_id=task_id,
            message_id=message_id,
            branch_index=branch_index,
        )
        self._tasks[task_id] = task_state

        task_state.bg_task = asyncio.create_task(
            self._run_worker(
                task_state=task_state,
                prompt_messages=prompt_messages,
                temperature=temperature,
                sampling=sampling,
                user_id=user_id,
                char_name=char_name,
                default_location=default_location,
                enable_status_bar=enable_status_bar,
                fallback_affinity=fallback_affinity,
                official_model_id=official_model_id,
            )
        )
        return task_state

    def abort_task(self, task_id: str) -> bool:
        task_state = self._tasks.get(task_id)
        if not task_state or task_state.finished:
            return False
        task_state.aborted = True
        if task_state.bg_task and not task_state.bg_task.done():
            task_state.bg_task.cancel()
        return True

    async def subscribe_sse(self, task_id: str) -> AsyncGenerator[str, None]:
        task_state = self._tasks.get(task_id)
        if not task_state:
            yield _sse_frame("error", {"message": "任务不存在或已过期"})
            return

        queue: asyncio.Queue = asyncio.Queue()
        task_state.subscribers.append(queue)
        try:
            # 若已有累积内容（例如重连），立即推一次快照
            if task_state.display_text:
                yield _sse_frame(
                    "snapshot",
                    {"content": task_state.display_text},
                )
            if task_state.finished:
                yield _sse_frame(
                    "done",
                    {
                        "content": task_state.display_text,
                        "statusData": task_state.status_data,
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
            await q.put((event_name, payload))

    async def _run_worker(
        self,
        *,
        task_state: GenerationTaskState,
        prompt_messages: List[Dict[str, str]],
        temperature: float,
        sampling: Optional[Dict[str, Any]] = None,
        user_id: str,
        char_name: str,
        default_location: str,
        enable_status_bar: bool,
        fallback_affinity: int,
        official_model_id: Optional[str] = None,
    ) -> None:
        db = SessionLocal()
        try:
            user = db.get(User, user_id)
            official_model = (
                db.get(OfficialModel, official_model_id)
                if official_model_id
                else None
            )
            usage_out: Dict[str, int] = {}
            prev_len = 0

            async for raw_delta in stream_llm_completion(
                messages=prompt_messages,
                temperature=temperature,
                sampling=sampling,
                user=user,
                official_model=official_model,
                usage_out=usage_out,
                char_name=char_name,
                default_location=default_location,
            ):
                task_state.raw_buffer += raw_delta
                visible = strip_partial_blocks_for_display(task_state.raw_buffer)
                if len(visible) > prev_len:
                    delta_visible = visible[prev_len:]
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
                billing_info = self._charge_official_usage(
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
            db.close()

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
    def _charge_official_usage(
        *,
        db,
        user: User,
        official_model: OfficialModel,
        prompt_messages: List[Dict[str, str]],
        raw_completion: str,
        usage_out: Dict[str, int],
    ) -> Dict[str, Any]:
        prompt_tokens = int(
            usage_out.get("prompt_tokens") or estimate_messages_tokens(prompt_messages)
        )
        cached_tokens = min(prompt_tokens, int(usage_out.get("cached_tokens") or 0))
        completion_tokens = int(
            usage_out.get("completion_tokens") or estimate_text_tokens(raw_completion)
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

        db.refresh(user)
        new_balance = round(max(0.0, float(user.wallet_balance or 0.0) - cost), 6)
        user.wallet_balance = new_balance

        cache_hit = cached_tokens > 0
        tx = WalletTransaction(
            user_id=user.id,
            tx_type="usage",
            amount=-cost,
            balance_after=new_balance,
            description=f"调用官方模型「{official_model.display_name}」",
            official_model_id=official_model.id,
            model_name=official_model.model_name,
            prompt_tokens=prompt_tokens,
            cached_tokens=cached_tokens,
            completion_tokens=completion_tokens,
            cache_hit=cache_hit,
        )
        db.add(tx)
        db.commit()
        return {
            "cost": cost,
            "balanceAfter": new_balance,
            "promptTokens": prompt_tokens,
            "cachedTokens": cached_tokens,
            "completionTokens": completion_tokens,
            "cacheHit": cache_hit,
            "modelName": official_model.display_name,
        }


def _sse_frame(event: str, data: Dict[str, Any]) -> str:
    return f"event: {event}\ndata: {json.dumps(data, ensure_ascii=False)}\n\n"


generation_hub = GenerationHub()
