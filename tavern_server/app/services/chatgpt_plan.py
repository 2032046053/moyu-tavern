"""Per-process ChatGPT plan connection for the local launcher only."""
import asyncio
import json
import re
import threading
import time
from contextlib import asynccontextmanager
from dataclasses import dataclass, field

import httpx

from ..engine.preset_engine import is_suspicious_system_prefill

RESOURCE = "https://api.openai.com/v1"
ISSUER = "https://auth.openai.com"
TOKEN_URL = ISSUER + "/api/accounts/oauth/token"
DIRECT = "chatgpt.tokens.use.direct"
_INVALID_REFRESH = {
    "invalid_grant", "invalid_refresh_token", "token_expired", "refresh_token_expired",
    "refresh_token_invalidated", "refresh_token_reused",
}
_CAPACITY_CODES = {
    "server_is_overloaded", "server_overloaded", "model_overloaded",
    "capacity_exceeded", "capacity_limit", "overloaded_error", "engine_overloaded",
}
_CAPACITY_HINTS = (
    "at capacity",
    "server_overloaded",
    "server_is_overloaded",
    "overloaded",
    "too busy",
    "temporarily unavailable",
)
_CAPACITY_RETRY_DELAY = 1.5


class PlanError(RuntimeError):
    """Safe to display over the local bridge."""

    def __init__(self, message, *, reauthorize=False, at_capacity=False):
        super().__init__(message)
        self.reauthorize = reauthorize
        self.at_capacity = at_capacity


def _is_capacity_error(status, code, detail):
    if status in (503, 529):
        return True
    if isinstance(code, str) and code.strip().lower() in _CAPACITY_CODES:
        return True
    lower = (detail or "").lower()
    return any(hint in lower for hint in _CAPACITY_HINTS)


@dataclass(frozen=True, repr=False)
class _Tokens:
    access: str
    refresh: str | None = None
    refresh_at: float | None = None

    @classmethod
    def from_grant(cls, grant, previous_refresh=None):
        access = grant.get("access_token")
        refresh = grant.get("refresh_token") or previous_refresh
        if not isinstance(access, str) or not access.strip() or (refresh and not isinstance(refresh, str)):
            raise PlanError("ChatGPT 返回的授权凭据无效，请重新授权", reauthorize=True)
        refresh_at = None
        if grant.get("expires_in") is not None:
            try:
                now = time.time()
                expires = now + int(grant["expires_in"])
                refresh_at = expires - 60
                earliest = int(grant.get("earliest_refresh_at") or 0)
                refresh_at = min(expires, max(refresh_at, earliest))
            except (TypeError, ValueError, OverflowError):
                # An unusable expiry hint must not discard a rotated refresh token.
                pass
        return cls(access, refresh, refresh_at)


def _json_object(response):
    try:
        data = response.json()
    except ValueError:
        return {}
    return data if isinstance(data, dict) else {}


def _error_details(data, tokens, request_id=None):
    # Handle API errors, direct admission {"detail": ...}, and OAuth errors.
    error = data.get("error")
    fields = error if isinstance(error, dict) else data
    code = fields.get("code") or (error if isinstance(error, str) else None)
    message = fields.get("message") or data.get("error_description") or data.get("detail")
    parts = [code, fields.get("type"), fields.get("param"), message, request_id]
    detail = " · ".join(dict.fromkeys(p for p in parts if isinstance(p, str) and p))
    for secret in (tokens.access, tokens.refresh):
        if secret:
            detail = detail.replace(secret, "[已隐藏]")
    detail = re.sub(r"(?i)\bBearer\s+\S+|\beyJ[\w.-]+", "[已隐藏]", detail)
    detail = " ".join(detail.split())[:500]
    return code if isinstance(code, str) else None, f"（{detail}）" if detail else ""


def response_error(response, tokens, *, refreshing=False):
    status = response.status_code
    code, detail = _error_details(_json_object(response), tokens, response.headers.get("x-request-id"))
    if refreshing and status in (400, 401) and code in _INVALID_REFRESH:
        return PlanError(f"ChatGPT 刷新凭据已失效（HTTP {status}），请重新授权{detail}", reauthorize=True)
    at_capacity = not refreshing and _is_capacity_error(status, code, detail)
    if at_capacity:
        return PlanError(
            f"ChatGPT 所选模型当前算力满载，请切换其他备用模型或稍后重试（您的订阅额度不受影响，HTTP {status}）{detail}",
            at_capacity=True,
        )
    if status == 403:
        reason = {
            "subscription_sharing_user_not_eligible": "当前账号或工作区不允许使用 ChatGPT 套餐",
            "subscription_sharing_route_not_supported": "当前套餐通道不支持此接口",
            "chatpass_v2_scope_not_authorized": "当前授权范围不允许此操作",
            "chatpass_v2_invalid_authorization_context": "当前授权上下文不允许此操作",
        }.get(code, "访问被拒绝，请检查模型权限、授权范围、地区或工作区策略")
    elif refreshing:
        reason = "客户端配置无效" if code == "invalid_client" else "刷新授权失败，请稍后重试"
    elif status == 401:
        reason = "身份或套餐授权校验失败，请核对账号并重新授权"
    elif status == 429:
        reason = "额度或请求频率受限，请稍后再试"
    else:
        reason = "请求失败"
    return PlanError(f"ChatGPT {reason}（HTTP {status}）{detail}", reauthorize=status == 401 and not refreshing)


class PlanSession:
    """One in-memory credential set shared by the model picker and all streams."""

    def __init__(self, grant, client_id=None, account_id=None):
        self.client_id = client_id
        self.account_id = account_id
        self._tokens = _Tokens.from_grant(grant)
        if self._tokens.refresh and not client_id:
            raise PlanError("ChatGPT 刷新授权缺少客户端标识，请重新授权", reauthorize=True)
        self._lock = threading.Lock()
        self._invalid = None

    def headers(self, tokens, *, streaming=False):
        headers = {"Authorization": "Bearer " + tokens.access,
                   "Accept": "text/event-stream" if streaming else "application/json"}
        if self.account_id:
            headers["ChatGPT-Account-Id"] = self.account_id
        return headers

    def current(self):
        with self._lock:
            if self._invalid:
                raise PlanError(self._invalid, reauthorize=True)
            tokens = self._tokens
        if tokens.refresh and tokens.refresh_at is not None and time.time() >= tokens.refresh_at:
            return self.refresh(tokens)
        return tokens

    def refresh(self, previous):
        # Compare snapshots, even if the provider reissues the same access string.
        # The lock also covers rotation after cancellation of an awaiting stream.
        with self._lock:
            if self._invalid:
                raise PlanError(self._invalid, reauthorize=True)
            if self._tokens is not previous:
                return self._tokens
            try:
                response = httpx.post(TOKEN_URL, timeout=20, data={
                    "grant_type": "refresh_token", "client_id": self.client_id,
                    "refresh_token": previous.refresh, "resource": RESOURCE,
                })
                if response.status_code != 200:
                    raise response_error(response, previous, refreshing=True)
                grant = _json_object(response)
                if "scope" in grant and (not isinstance(grant["scope"], str) or DIRECT not in grant["scope"].split()):
                    raise PlanError("ChatGPT 刷新后缺少套餐使用权限，请重新授权", reauthorize=True)
                self._tokens = _Tokens.from_grant(grant, previous.refresh)
            except httpx.HTTPError:
                raise PlanError("ChatGPT 刷新授权时网络异常，请稍后重试") from None
            except PlanError as exc:
                if exc.reauthorize:
                    self._invalid = str(exc)
                    self._tokens = _Tokens("")
                raise
            return self._tokens


def session_for(access):
    return access if isinstance(access, PlanSession) else PlanSession({"access_token": access})


@dataclass(frozen=True)
class LocalPlan:
    user_id: str
    model: str
    access: str | PlanSession = field(repr=False)


_connection: LocalPlan | None = None


def connect(plan: LocalPlan):
    global _connection
    if _connection is not None or not all((plan.user_id, plan.model, plan.access)):
        raise RuntimeError("无效或重复的本地授权")
    _connection = plan


def for_user(user):
    if _connection and getattr(user, "id", None) == _connection.user_id:
        return _connection
    return None


def request_body(model, messages, sampling=None):
    items = []
    for msg in messages:
        role = msg["role"]
        if role not in ("system", "developer", "user", "assistant") or not isinstance(msg["content"], str):
            raise ValueError("订阅通道目前仅支持文本角色对话")
        items.append({"role": "developer" if role == "system" else role, "content": msg["content"]})
    samp = sampling if isinstance(sampling, dict) else {}
    prefill = str(samp.get("assistant_prefill") or "")
    if (
        prefill.strip()
        and not is_suspicious_system_prefill(prefill)
        and (not items or items[-1]["role"] != "assistant")
    ):
        items.append({"role": "assistant", "content": prefill})
    body = {"model": model, "input": items, "store": False, "stream": True}
    mode = str(samp.get("thinking_mode") or "follow").strip().lower()
    effort = str(samp.get("reasoning_effort") or "").strip().lower()
    if effort == "minimal":
        effort = "low"
    if mode == "control" and effort in ("low", "medium", "high", "xhigh"):
        body["reasoning"] = {"effort": effort}
    elif mode == "follow" and effort in ("low", "medium", "high", "xhigh"):
        body["reasoning"] = {"effort": effort}
    return body


@asynccontextmanager
async def _open_stream(session, body):
    # The launcher also uses this synchronous session before uvicorn starts.
    # Run refresh off the event loop, including the lock protecting rotation.
    tokens = await asyncio.to_thread(session.current)
    refreshed = False
    capacity_retried = False
    async with httpx.AsyncClient(timeout=120) as client:
        while True:
            action = None
            async with client.stream("POST", RESOURCE + "/responses", json=body,
                                     headers=session.headers(tokens, streaming=True)) as response:
                if response.status_code == 200:
                    yield response, tokens
                    return
                await response.aread()
                if response.status_code == 401 and not refreshed and tokens.refresh:
                    refreshed = True
                    action = "refresh"
                else:
                    err = response_error(response, tokens)
                    if err.at_capacity and not capacity_retried:
                        capacity_retried = True
                        action = "capacity"
                    else:
                        raise err
            # Retry only before any SSE content could have been delivered.
            if action == "refresh":
                tokens = await asyncio.to_thread(session.refresh, tokens)
            elif action == "capacity" and _CAPACITY_RETRY_DELAY > 0:
                await asyncio.sleep(_CAPACITY_RETRY_DELAY)


async def stream(plan, messages, usage, on_payload, *, sampling=None):
    body = request_body(plan.model, messages, sampling=sampling)
    if on_payload:
        on_payload(body)
    async with _open_stream(session_for(plan.access), body) as (response, tokens):
        has_text = False
        async for line in response.aiter_lines():
            if not line.startswith("data:"):
                continue
            data = line[5:].strip()
            if data == "[DONE]":
                break
            try:
                event = json.loads(data)
            except json.JSONDecodeError:
                raise PlanError("ChatGPT 返回的数据不完整，请重新生成") from None
            kind = event.get("type")
            if kind in ("response.output_text.delta", "response.refusal.delta"):
                delta = event["delta"]
                has_text = has_text or bool(delta.strip())
                yield delta
            elif kind in ("response.failed", "response.incomplete", "error"):
                error_data = event.get("response") or event
                code, detail = _error_details(error_data, tokens, response.headers.get("x-request-id"))
                if _is_capacity_error(None, code, detail):
                    raise PlanError(
                        f"ChatGPT 所选模型当前算力满载，请切换其他备用模型或稍后重试（您的订阅额度不受影响）{detail}",
                        at_capacity=True,
                    )
                raise PlanError(f"ChatGPT 未完成本次回复{detail}")
            elif kind == "response.completed":
                if not has_text:
                    raise PlanError("ChatGPT 未返回可用文本，请重新生成")
                counts = event["response"].get("usage") or {}
                if usage is not None:
                    usage.update(prompt_tokens=counts.get("input_tokens", 0),
                                 completion_tokens=counts.get("output_tokens", 0),
                                 cached_tokens=(counts.get("input_tokens_details") or {}).get("cached_tokens", 0))
                return
    raise PlanError("ChatGPT 回复中断，未收到完成事件")
