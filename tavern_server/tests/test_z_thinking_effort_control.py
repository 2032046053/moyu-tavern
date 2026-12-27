"""回归测试：验证酒馆原生「模型思考档位（Thinking Effort / Budget）」全链路能力：
1. 会话设置 PATCH / GET 持久化与同步指纹更新；
2. 预览（?preview=true）与实际发包（/messages/prepare）精确生效，follow 模式兼容预设，显式档位实时覆盖；
3. OpenAI 兼容 / 原生 Gemini / 原生 Claude / ChatGPT OAuth 协议精确映射（含 xhigh 与自定义 thinkingBudget）；
4. 不支持 reasoning_effort / xhigh 的严格上游网关返回 400 时自动平滑降级重试不报错。
"""
from __future__ import annotations

import json
import uuid

import httpx
import pytest
from fastapi.testclient import TestClient

from app.core.database import Base, SessionLocal, engine, run_lightweight_migrations
from app.core.security import create_access_token, hash_password
from app.main import app
from app.models.entities import Character, User
from app.services import chatgpt_plan, llm_client, native_llm


def _create_user_and_char(client: TestClient) -> tuple[dict[str, str], str, str]:
    Base.metadata.create_all(bind=engine)
    run_lightweight_migrations()
    email = f"effort_{uuid.uuid4().hex[:8]}@moyu.test"
    with SessionLocal() as db:
        u = User(
            email=email,
            password_hash=hash_password("TestPass123!"),
            nickname="思考档位测试员",
            is_active=True,
        )
        db.add(u)
        db.commit()
        db.refresh(u)
        token = create_access_token(u.id, token_version=int(u.token_version or 0))
    headers = {"Authorization": f"Bearer {token}"}
    res = client.post(
        "/api/characters",
        headers=headers,
        json={
            "name": "思考档位角色",
            "title": "测试",
            "systemPersona": "理性冷静的占星师。",
            "openingMessage": "今晚星象很清晰。",
        },
    )
    assert res.status_code == 200, res.text
    char_id = res.json()["character"]["id"]
    chat_res = client.get(f"/api/chats/by-character/{char_id}", headers=headers)
    assert chat_res.status_code == 200, chat_res.text
    chat_id = chat_res.json()["chat"]["id"]
    return headers, char_id, chat_id


def test_session_thinking_effort_crud_preview_and_prepare():
    with TestClient(app) as client:
        headers, char_id, chat_id = _create_user_and_char(client)

        # 默认值为 follow / '' / -1
        init_chat = client.get(f"/api/chats/by-character/{char_id}", headers=headers).json()["chat"]
        assert init_chat["thinkingMode"] == "follow"
        assert init_chat["reasoningEffort"] == ""
        assert init_chat["thinkingBudget"] == -1

        # 切换为「高」+ 自定义 16K 思考预算
        p1 = client.patch(
            f"/api/chats/{chat_id}/settings",
            headers=headers,
            json={"thinkingMode": "control", "reasoningEffort": "high", "thinkingBudget": 16384},
        )
        assert p1.status_code == 200, p1.text
        b1 = p1.json()
        assert b1["thinkingMode"] == "control"
        assert b1["reasoningEffort"] == "high"
        assert b1["thinkingBudget"] == 16384

        # 持久化读取 + ?preview=true 生效参数核验
        reloaded = client.get(f"/api/chats/by-character/{char_id}", headers=headers).json()["chat"]
        assert reloaded["thinkingMode"] == "control"
        assert reloaded["reasoningEffort"] == "high"
        assert reloaded["thinkingBudget"] == 16384

        prev = client.get(f"/api/chats/by-character/{char_id}?preview=true", headers=headers).json()
        assert prev["effectiveSampling"]["thinking_mode"] == "control"
        assert prev["effectiveSampling"]["reasoning_effort"] == "high"
        assert prev["effectiveSampling"]["thinkingBudget"] == 16384

        # /messages/prepare 发包 sampling 同步携带
        prep = client.post(
            f"/api/chats/{chat_id}/messages/prepare",
            headers=headers,
            json={"content": "请深度推演今晚的星象变化。"},
        )
        assert prep.status_code == 200, prep.text
        prep_samp = prep.json()["sampling"]
        assert prep_samp["thinking_mode"] == "control"
        assert prep_samp["reasoning_effort"] == "high"
        assert prep_samp["thinkingBudget"] == 16384

        # 切换为「极高 (xhigh)」且自动预算 (-1)
        p2 = client.patch(
            f"/api/chats/{chat_id}/settings",
            headers=headers,
            json={"thinkingMode": "control", "reasoningEffort": "xhigh", "thinkingBudget": -1},
        )
        assert p2.status_code == 200
        assert p2.json()["reasoningEffort"] == "xhigh"
        assert p2.json()["thinkingBudget"] == -1

        prev2 = client.get(f"/api/chats/by-character/{char_id}?preview=true", headers=headers).json()
        assert prev2["effectiveSampling"]["thinking_mode"] == "control"
        assert prev2["effectiveSampling"]["reasoning_effort"] == "xhigh"
        assert "thinkingBudget" not in prev2["effectiveSampling"]

        # 切换为「关闭 (disable)」
        p3 = client.patch(
            f"/api/chats/{chat_id}/settings",
            headers=headers,
            json={"thinkingMode": "disable"},
        )
        assert p3.status_code == 200
        assert p3.json()["thinkingMode"] == "disable"
        assert p3.json()["reasoningEffort"] == "none"
        assert p3.json()["thinkingBudget"] == 0

        prev3 = client.get(f"/api/chats/by-character/{char_id}?preview=true", headers=headers).json()
        assert prev3["effectiveSampling"]["thinking_mode"] == "disable"
        assert prev3["effectiveSampling"]["reasoning_effort"] == "none"
        assert prev3["effectiveSampling"]["thinkingBudget"] == 0


def test_cross_provider_thinking_effort_mapping_including_xhigh():
    msgs = [
        {"role": "system", "content": "You are a storyteller."},
        {"role": "user", "content": "Continue the story."},
    ]

    # 1. OpenAI 兼容网关：xhigh 与 disable
    oai_xhigh, _ = llm_client.prepare_cache_aware_payload(
        messages=msgs,
        model="gemini-3-pro",
        base_url="https://relay.example.com/v1",
        temperature=0.8,
        sampling={"thinking_mode": "control", "reasoning_effort": "xhigh"},
    )
    assert oai_xhigh["reasoning_effort"] == "xhigh"

    oai_off, _ = llm_client.prepare_cache_aware_payload(
        messages=msgs,
        model="gemini-3-pro",
        base_url="https://relay.example.com/v1",
        temperature=0.8,
        sampling={"thinking_mode": "disable", "thinkingBudget": 0},
    )
    assert oai_off["reasoning_effort"] == "none"
    assert oai_off["thinking_budget"] == 0

    # 2. 原生 Gemini：xhigh -> thinkingBudget 16384；disable -> 0
    proto_g, _, _, body_g = native_llm.native_request(
        "https://generativelanguage.googleapis.com/v1beta",
        "gemini-2.5-pro",
        "key",
        msgs,
        {"thinking_mode": "control", "reasoning_effort": "xhigh"},
        0.8,
    )
    assert proto_g == "gemini"
    assert body_g["generationConfig"]["thinkingConfig"] == {"thinkingBudget": 16384}

    # 3. 原生 Claude：xhigh -> budget_tokens 16384 且自动抬升 max_tokens > 16384
    proto_c, _, _, body_c = native_llm.native_request(
        "https://api.anthropic.com/v1",
        "claude-sonnet-4-5",
        "key",
        msgs,
        {"thinking_mode": "control", "reasoning_effort": "xhigh", "max_tokens": 4096},
        0.8,
    )
    assert proto_c == "claude"
    assert body_c["thinking"] == {"type": "enabled", "budget_tokens": 16384}
    assert body_c["max_tokens"] > 16384

    # 4. ChatGPT OAuth Responses API：xhigh 与 minimal->low 映射
    cg_xhigh = chatgpt_plan.request_body(
        "gpt-5",
        msgs,
        {"thinking_mode": "control", "reasoning_effort": "xhigh"},
    )
    assert cg_xhigh["reasoning"] == {"effort": "xhigh"}

    cg_min = chatgpt_plan.request_body(
        "gpt-5",
        msgs,
        {"thinking_mode": "control", "reasoning_effort": "minimal"},
    )
    assert cg_min["reasoning"] == {"effort": "low"}


@pytest.mark.asyncio
async def test_stream_llm_completion_downgrades_unsupported_reasoning_effort_gracefully(monkeypatch):
    """上游不支持 xhigh 或 reasoning_effort/thinking_budget 报 400 时，零输出前自动平滑降级重试并成功返回。"""
    sent_payloads: list[dict] = []

    class _FakeStreamResp:
        def __init__(self, status_code: int, lines: list[str] | None = None):
            self.status_code = status_code
            self._lines = lines or []
            self.request = httpx.Request("POST", "https://strict-relay.example/v1/chat/completions")

        async def __aenter__(self):
            return self

        async def __aexit__(self, exc_type, exc, tb):
            return False

        def raise_for_status(self):
            if self.status_code >= 400:
                raise httpx.HTTPStatusError(
                    f"HTTP {self.status_code}",
                    request=self.request,
                    response=httpx.Response(self.status_code, request=self.request),
                )

        async def aiter_lines(self):
            for line in self._lines:
                yield line

    class _FakeClient:
        def stream(self, method, url, *, headers=None, json=None):
            sent_payloads.append(dict(json or {}))
            if len(sent_payloads) == 1:
                # 拒绝 xhigh
                return _FakeStreamResp(400)
            if len(sent_payloads) == 2:
                # 仍然拒绝 reasoning_effort/thinking_budget
                return _FakeStreamResp(400)
            # 第 3 次去掉思考字段后成功流式返回
            return _FakeStreamResp(
                200,
                [
                    'data: {"choices":[{"delta":{"content":"星光照亮酒馆。"}}]}',
                    "data: [DONE]",
                ],
            )

    monkeypatch.setattr(llm_client, "get_shared_http_client", lambda: _FakeClient())

    class _FakeUser:
        custom_llm_base_url = "https://strict-relay.example/v1"
        custom_llm_api_key = "sk-strict-test"
        custom_llm_model = "legacy-chat-model"
        id = "u_fake"

    monkeypatch.setattr(llm_client.chatgpt_plan, "for_user", lambda _u: None)
    monkeypatch.setattr(llm_client.gemini_plan, "for_user", lambda _u: None)

    chunks = []
    async for delta in llm_client.stream_llm_completion(
        messages=[{"role": "user", "content": "你好"}],
        temperature=0.8,
        sampling={"thinking_mode": "control", "reasoning_effort": "xhigh", "thinkingBudget": 8192},
        user=_FakeUser(),
    ):
        chunks.append(delta)

    assert "".join(chunks) == "星光照亮酒馆。"
    assert len(sent_payloads) == 3
    assert sent_payloads[0]["reasoning_effort"] == "xhigh"
    assert sent_payloads[1]["reasoning_effort"] == "high"
    assert "reasoning_effort" not in sent_payloads[2]
    assert "thinking_budget" not in sent_payloads[2]
