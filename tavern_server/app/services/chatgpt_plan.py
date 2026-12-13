"""Per-process ChatGPT plan connection for the local launcher only."""
import json
from dataclasses import dataclass, field

import httpx

RESOURCE = "https://api.openai.com/v1"


@dataclass(frozen=True)
class LocalPlan:
    user_id: str
    model: str
    access: str = field(repr=False)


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


def request_body(model, messages):
    items = []
    for msg in messages:
        role = msg["role"]
        if role not in ("system", "developer", "user", "assistant") or not isinstance(msg["content"], str):
            raise ValueError("订阅通道目前仅支持文本角色对话")
        items.append({"role": "developer" if role == "system" else role, "content": msg["content"]})
    return {"model": model, "input": items, "store": False, "stream": True}


async def stream(plan, messages, usage, on_payload):
    body = request_body(plan.model, messages)
    if on_payload:
        on_payload(body)
    async with httpx.AsyncClient(timeout=120) as client:
        async with client.stream("POST", RESOURCE + "/responses", json=body,
                                 headers={"Authorization": "Bearer " + plan.access}) as response:
            if response.status_code in (401, 403):
                raise RuntimeError("ChatGPT 未授权或授权过期，请重新启动本地订阅服务并授权")
            if response.status_code == 429:
                raise RuntimeError("ChatGPT 额度或请求频率受限，请稍后再试")
            if response.status_code != 200:
                raise RuntimeError(f"ChatGPT 请求失败（{response.status_code}）")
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
                    raise RuntimeError("ChatGPT 返回的数据不完整，请重新生成") from None
                kind = event.get("type")
                if kind in ("response.output_text.delta", "response.refusal.delta"):
                    delta = event["delta"]
                    has_text = has_text or bool(delta.strip())
                    yield delta
                elif kind in ("response.failed", "response.incomplete", "error"):
                    raise RuntimeError("ChatGPT 未完成本次回复，请检查授权和额度")
                elif kind == "response.completed":
                    if not has_text:
                        raise RuntimeError("ChatGPT 未返回可用文本，请重新生成")
                    counts = event["response"].get("usage") or {}
                    if usage is not None:
                        usage.update(prompt_tokens=counts.get("input_tokens", 0),
                                     completion_tokens=counts.get("output_tokens", 0),
                                     cached_tokens=(counts.get("input_tokens_details") or {}).get("cached_tokens", 0))
                    return
    raise RuntimeError("ChatGPT 回复中断，未收到完成事件")
