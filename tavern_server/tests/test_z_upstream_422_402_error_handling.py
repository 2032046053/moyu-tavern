"""回归测试：验证墨屿酒馆上游 HTTP 422（AI Studio prohibited_content）、HTTP 402（strawberry_tip）、
SSE 内嵌错误、Gemini 原生安全阈值、官方 422 自动容灾、零正文安全拦截零扣费与插件沙盒错误透传。
"""
from __future__ import annotations

import asyncio
import json
import uuid

import httpx
import pytest
from httpx import ASGITransport, AsyncClient
from sqlalchemy import desc, select

from app.api import plugin_routes as plugin_routes_module
from app.core.database import Base, SessionLocal, engine, run_lightweight_migrations
from app.core.security import create_access_token, hash_password
from app.main import app
from app.models.entities import Character, OfficialModel, SystemErrorLog, User, UserPlugin
from app.services import llm_client, native_llm
from app.workers import generation_hub as gen_hub_module


def _setup_user_and_char(email: str) -> tuple[str, str, str]:
    Base.metadata.create_all(bind=engine)
    run_lightweight_migrations()
    with SessionLocal() as db:
        u = User(
            email=email,
            password_hash=hash_password("TestPass123!"),
            nickname="风控排障测试员",
            is_active=True,
            wallet_balance=10.0,
            llm_channel_mode="custom",
            custom_llm_base_url="https://sugarberry.cc/v1",
            custom_llm_api_key="sk-berry-secret-99999999",
            custom_llm_model="次/抗截断/gemini-2.5-pro",
        )
        db.add(u)
        db.flush()
        ch = Character(
            owner_id=u.id,
            name="测试剧场角色",
            title="排障角色",
            system_persona="你是一名冷静严谨的剧场观察者。",
            opening_message="剧场幕布缓缓拉开。",
        )
        db.add(ch)
        db.commit()
        db.refresh(u)
        db.refresh(ch)
        token = create_access_token(u.id, token_version=int(u.token_version or 0))
        return u.id, token, ch.id


async def _wait_task_done(task_id: str, timeout_sec: float = 8.0) -> None:
    deadline = asyncio.get_running_loop().time() + timeout_sec
    while asyncio.get_running_loop().time() < deadline:
        ts = gen_hub_module.generation_hub.get_task(task_id)
        if ts is not None and ts.finished:
            return
        await asyncio.sleep(0.03)
    raise AssertionError(f"generation task {task_id} did not finish within {timeout_sec}s")


def test_format_422_content_policy_and_402_strawberry_tip_sanitization():
    """验证图 1（422 AI Studio prohibited_content）与图 2（402 strawberry_tip）精准解析与脱敏。"""
    req = httpx.Request("POST", "https://sugarberry.cc/v1/chat/completions")

    # 1. 复现图 1：上游截断的嵌套 JSON + strawberry_tip
    resp_422 = httpx.Response(
        422,
        request=req,
        json={
            "error": {
                "message": '{"error":{"message":"AI Studio rejected current input: prohibited_content: The prompt could not be submitted. The prompt contains sensitive',
                "type": "strawberry_gateway_error",
                "code": "content_policy_rejected",
                "strawberry_tip": '本次提示词未通过上游安全审核（已 0 扣费自动退回）：{"error":{"message":"AI Studio rejected current input: prohibited_content: The prompt contains sensitive',
            }
        },
    )
    exc_422 = httpx.HTTPStatusError(
        "Client error '422 Unprocessable Entity' for url 'https://sugarberry.cc/v1/chat/completions'",
        request=req,
        response=resp_422,
    )
    cus_422 = llm_client.format_llm_user_error(exc_422, is_official=False)
    assert "内容安全审核拦截" in cus_422
    assert "HTTP 422" in cus_422
    assert "参数不被当前通道支持" not in cus_422
    assert '{"error":' not in cus_422
    assert "AI Studio rejected current input: prohibited_content" in cus_422
    assert "sugarberry.cc" not in cus_422

    off_422 = llm_client.format_llm_user_error(exc_422, is_official=True, model_label="云端 Gemini")
    assert "内容安全审核拦截" in off_422 and "本次未扣费" in off_422
    assert "sugarberry.cc" not in off_422
    assert "AI Studio" not in off_422  # 官方渠道不泄露底层供应商细节

    # 2. 复现图 2a：402 超长上下文预扣超可用余额（透传精准中文 strawberry_tip）
    resp_402_ctx = httpx.Response(
        402,
        request=req,
        json={
            "error": {
                "message": "Insufficient strawberry balance or key quota reached",
                "type": "strawberry_gateway_error",
                "code": "insufficient_balance",
                "strawberry_tip": "当前可用余额（¥0.1200）不足以覆盖本次请求预估费用（¥1.2500），请先充值或缩短对话长度哦～",
            }
        },
    )
    exc_402_ctx = httpx.HTTPStatusError("402", request=req, response=resp_402_ctx)
    cus_402_ctx = llm_client.format_llm_user_error(exc_402_ctx, is_official=False)
    assert "自定义模型接口返回 402" in cus_402_ctx
    assert "¥0.1200" in cus_402_ctx and "¥1.2500" in cus_402_ctx
    assert "缩短对话长度" in cus_402_ctx
    assert "sugarberry.cc" not in cus_402_ctx

    # 3. 复现图 2b：402 单密钥安全额度上限（即使 tip 混入 URL/Key 也会被彻底脱敏）
    resp_402_key = httpx.Response(
        402,
        request=req,
        json={
            "error": {
                "message": "Insufficient balance",
                "code": "insufficient_balance",
                "strawberry_tip": "这把专属钥匙 sk-secretkey998877 已到达你设置的安全额度上限，前往 https://sugarberry.cc/keys 调高限额～",
            }
        },
    )
    exc_402_key = httpx.HTTPStatusError("402", request=req, response=resp_402_key)
    cus_402_key = llm_client.format_llm_user_error(exc_402_key, is_official=False)
    assert "安全额度上限" in cus_402_key
    assert "sk-secretkey" not in cus_402_key
    assert "sugarberry.cc" not in cus_402_key

    # 4. 400 按次模式上下文超限透传 tip
    resp_400_ctx = httpx.Response(
        400,
        request=req,
        json={
            "error": {
                "message": "Context length exceeds per-call limit",
                "code": "per_call_context_exceeded",
                "strawberry_tip": "本次记忆上下文约 469,300 Tokens，超过了当前模型按次模式的上限（65,536 Tokens）哦～",
            }
        },
    )
    exc_400_ctx = httpx.HTTPStatusError("400", request=req, response=resp_400_ctx)
    cus_400_ctx = llm_client.format_llm_user_error(exc_400_ctx, is_official=False)
    assert "上下文超出模型单次长度上限" in cus_400_ctx
    assert "469,300 Tokens" in cus_400_ctx

    # 5. 审计回归：中文紧贴密钥、中文紧贴 URL 保留后半句、裸域名脱敏
    scrub_key = llm_client._scrub_sensitive_error_fragments("这把钥匙sk-secretkey998877已到达上限，密钥AIzaSyD1234567890abcdefg无效")
    assert "sk-secretkey" not in scrub_key and "AIzaSyD123" not in scrub_key
    assert "这把钥匙sk-***已到达上限" in scrub_key and "密钥AIza***无效" in scrub_key

    scrub_url_cn = llm_client._scrub_sensitive_error_fragments("请前往https://sugarberry.cc/keys调整额度，或访问 (sugarberry.cc/billing), 查看")
    assert "sugarberry.cc" not in scrub_url_cn
    assert "调整额度" in scrub_url_cn and "查看" in scrub_url_cn and ")" in scrub_url_cn

    # 5b. 审计终审反误伤回归：正常英文点分参数路径绝不能被裸域名正则误删
    for intact in (
        "Invalid field: messages.0.content must be a string",
        "Invalid parameter: generation.config.thinking_budget",
        "Error at chat.completions endpoint",
        "Field error.code is required",
        "Invalid value for request.top_p",
        "Invalid field user.message in body",
        "Field candidate.prohibited_content triggered",
    ):
        assert llm_client._scrub_sensitive_error_fragments(intact) == intact, f"正则误伤正常报错: {intact}"

    # 6. 审计回归：官方渠道在 400 参数错/409 兜底/截断 JSON tip 在前场景下，严禁泄露中转站品牌词或原文
    resp_trunc_tip_first = httpx.Response(
        400,
        request=req,
        content='{"error":{"strawberry_tip":"小草莓专属提示：去甜蜜补给站","message":"Unknown vendor detail from sugarberry.cc'.encode("utf-8"),
        headers={"content-type": "application/json"},
    )
    exc_trunc_off = httpx.HTTPStatusError("400", request=req, response=resp_trunc_tip_first)
    off_400 = llm_client.format_llm_user_error(exc_trunc_off, is_official=True, model_label="云端主力")
    assert "小草莓" not in off_400 and "sugarberry" not in off_400 and "本次未扣费" in off_400

    resp_409 = httpx.Response(409, request=req, json={"error": {"message": "Upstream conflict on api.relay.com"}})
    off_409 = llm_client.format_llm_user_error(httpx.HTTPStatusError("409", request=req, response=resp_409), is_official=True, model_label="云端主力")
    assert "api.relay.com" not in off_409 and "本次未扣费" in off_409

    off_stream_err = llm_client.format_llm_user_error(
        llm_client.UpstreamStreamError("vendor leak on api.relay.com", tip="小草莓内部提示"),
        is_official=True,
        model_label="云端主力",
    )
    assert "api.relay.com" not in off_stream_err and "小草莓" not in off_stream_err and "本次未扣费" in off_stream_err
    # 官方通道下本地内部异常（如结算失败/预设泄漏拦截）必须如实保留中文原因，不能被误吞
    assert "结算失败" in llm_client.format_llm_user_error(ValueError("结算失败"), is_official=True, model_label="云端主力")

    # 7. 审计回归：双层转义截断 JSON 完整剥皮 + 普通 SAFETY/safety filters/finish_reason=SAFETY/SPII 识别
    double_escaped_trunc = '{"error":{"message":"{\\"error\\":{\\"message\\":\\"AI Studio rejected current input: prohibited_content'
    unwrapped = llm_client._unwrap_nested_error_text(double_escaped_trunc, allow_tip=False)
    assert "AI Studio rejected current input: prohibited_content" in unwrapped
    assert llm_client.is_content_policy_error_text(unwrapped)

    for sample_text, sample_code in (
        ("Blocked due to SAFETY", "safety"),
        ("Candidate was blocked due to SAFETY", ""),
        ("Response blocked by safety filters", ""),
        ("finish_reason=SAFETY", ""),
        ("finishReason: PROHIBITED_CONTENT", ""),
        ("Blocked because of SPII", ""),
    ):
        assert llm_client.is_content_policy_error_text(sample_text, sample_code), f"漏判: {sample_text}"
        assert not llm_client._should_retry_without_thinking(422, sample_text, "", sample_code)

    # 8. 审计回归：HTTP 400 "credit balance" / "Insufficient balance" 绝不触发思考参数降级重试
    assert not llm_client._should_retry_without_thinking(400, "Your credit balance is too low to access the API", "", "")
    assert not llm_client._should_retry_without_thinking(422, "Insufficient balance", "", "")


@pytest.mark.asyncio
async def test_stream_llm_does_not_retry_422_prohibited_content_or_context_limit(monkeypatch):
    """验证 422 prohibited_content 与 400 上下文超限时只发 1 次请求，绝不盲目降级思考参数重发 3 次；
    而真正不支持 reasoning_effort 的 422 参数报错仍能正常平滑降级重试。
    """

    class _FakeStreamResp:
        def __init__(self, status_code: int, payload: dict | None = None, lines: list[str] | None = None):
            self.status_code = status_code
            self._payload = payload
            self._lines = lines or []
            self.request = httpx.Request("POST", "https://sugarberry.cc/v1/chat/completions")

        async def __aenter__(self):
            return self

        async def __aexit__(self, exc_type, exc, tb):
            return False

        async def aread(self):
            return b""

        def raise_for_status(self):
            if self.status_code >= 400:
                resp = (
                    httpx.Response(self.status_code, request=self.request, json=self._payload)
                    if self._payload is not None
                    else httpx.Response(self.status_code, request=self.request)
                )
                raise httpx.HTTPStatusError(f"HTTP {self.status_code}", request=self.request, response=resp)

        async def aiter_lines(self):
            for line in self._lines:
                yield line

    class _DummyUser:
        id = ""
        custom_llm_base_url = "https://sugarberry.cc/v1"
        custom_llm_api_key = "sk-test-berry-key"
        custom_llm_model = "次/抗截断/gemini-2.5-pro"

    msgs = [{"role": "user", "content": "继续推进剧情"}]
    sampling = {"thinking_mode": "control", "reasoning_effort": "xhigh", "thinkingBudget": 8192}

    # Case A: 422 prohibited_content -> 严格仅发送 1 次，绝不连轰 3 次！
    calls_policy: list[dict] = []

    class _PolicyClient:
        def stream(self, method, url, *, headers=None, json=None):
            calls_policy.append(dict(json or {}))
            return _FakeStreamResp(
                422,
                payload={
                    "error": {
                        "message": "AI Studio rejected current input: prohibited_content: The prompt contains sensitive",
                        "code": "content_policy_rejected",
                    }
                },
            )

    monkeypatch.setattr(llm_client, "get_shared_http_client", lambda: _PolicyClient())
    with pytest.raises(httpx.HTTPStatusError):
        async for _ in llm_client.stream_llm_completion(msgs, sampling=sampling, user=_DummyUser()):
            pass
    assert len(calls_policy) == 1, f"422 内容审核拦截绝不能重试，实际发了 {len(calls_policy)} 次"

    # Case B: 400 per_call_context_exceeded -> 严格仅发送 1 次！
    calls_ctx: list[dict] = []

    class _CtxClient:
        def stream(self, method, url, *, headers=None, json=None):
            calls_ctx.append(dict(json or {}))
            return _FakeStreamResp(
                400,
                payload={
                    "error": {
                        "message": "Context length exceeds per-call limit",
                        "code": "per_call_context_exceeded",
                    }
                },
            )

    monkeypatch.setattr(llm_client, "get_shared_http_client", lambda: _CtxClient())
    with pytest.raises(httpx.HTTPStatusError):
        async for _ in llm_client.stream_llm_completion(msgs, sampling=sampling, user=_DummyUser()):
            pass
    assert len(calls_ctx) == 1

    # Case C: 422 Unknown parameter reasoning_effort -> 仍应平滑降级重试成功！
    calls_param: list[dict] = []

    class _ParamClient:
        def stream(self, method, url, *, headers=None, json=None):
            calls_param.append(dict(json or {}))
            if "reasoning_effort" in (json or {}) or "thinking_budget" in (json or {}):
                return _FakeStreamResp(
                    422,
                    payload={"error": {"message": "Unknown parameter: reasoning_effort / thinking_budget"}},
                )
            return _FakeStreamResp(
                200,
                lines=[
                    'data: {"choices":[{"delta":{"content":"参数降级成功！"}}]}',
                    "data: [DONE]",
                ],
            )

    monkeypatch.setattr(llm_client, "get_shared_http_client", lambda: _ParamClient())
    out = [
        part
        async for part in llm_client.stream_llm_completion(msgs, sampling=sampling, user=_DummyUser())
    ]
    assert "".join(out) == "参数降级成功！"
    assert len(calls_param) == 3
    assert "reasoning_effort" not in calls_param[-1] and "thinking_budget" not in calls_param[-1]

    # Case D: SSE HTTP 200 中途内嵌 error（含 OpenRouter choices[0].error 格式）保留真实错误与 strawberry_tip
    class _SseErrClient:
        def stream(self, method, url, *, headers=None, json=None):
            return _FakeStreamResp(
                200,
                lines=[
                    'data: {"error":{"message":"Upstream SSE error: PROHIBITED_CONTENT","code":"content_policy_rejected","strawberry_tip":"本轮内容触发了上游官方内容安全拦截，本次未扣你余额！"}}',
                ],
            )

    monkeypatch.setattr(llm_client, "get_shared_http_client", lambda: _SseErrClient())
    with pytest.raises(llm_client.UpstreamStreamError) as exc_info:
        async for _ in llm_client.stream_llm_completion(msgs, sampling={}, user=_DummyUser()):
            pass
    sse_msg = llm_client.format_llm_user_error(exc_info.value, is_official=False)
    assert "内容安全审核拦截" in sse_msg
    assert "本次未扣你余额" in sse_msg

    class _ChoiceErrClient:
        def stream(self, method, url, *, headers=None, json=None):
            return _FakeStreamResp(
                200,
                lines=[
                    'data: {"choices":[{"finish_reason":"error","error":{"message":"Response blocked by safety filters","code":"safety"}}]}',
                ],
            )

    monkeypatch.setattr(llm_client, "get_shared_http_client", lambda: _ChoiceErrClient())
    with pytest.raises(llm_client.UpstreamStreamError) as choice_exc:
        async for _ in llm_client.stream_llm_completion(msgs, sampling={}, user=_DummyUser()):
            pass
    assert "内容安全审核拦截" in llm_client.format_llm_user_error(choice_exc.value, is_official=False)


def test_native_gemini_safety_settings_and_prompt_feedback_block():
    """验证原生 Gemini 请求默认注入 4 类 BLOCK_NONE 安全阈值，并准确捕获 promptFeedback.blockReason。"""
    msgs = [{"role": "system", "content": "你是故事旁白。"}, {"role": "user", "content": "继续。"}]
    proto, _, _, body = native_llm.native_request(
        "https://generativelanguage.googleapis.com/v1beta",
        "gemini-2.5-pro",
        "AIza-test",
        msgs,
        {},
        0.8,
    )
    assert proto == "gemini"
    safety = body.get("safetySettings")
    assert isinstance(safety, list) and len(safety) == 4
    assert all(item["threshold"] == "BLOCK_NONE" for item in safety)

    # 支持显式覆盖自定义 safetySettings
    custom_safety = [{"category": "HARM_CATEGORY_HARASSMENT", "threshold": "BLOCK_ONLY_HIGH"}]
    _, _, _, body_custom = native_llm.native_request(
        "https://generativelanguage.googleapis.com/v1beta",
        "gemini-2.5-pro",
        "AIza-test",
        msgs,
        {"safetySettings": custom_safety},
        0.8,
    )
    assert body_custom["safetySettings"] == custom_safety

    # promptFeedback.blockReason 拦截不再静默吐空串，而是抛出精准 UpstreamStreamError
    # 同时验证 BLOCK_REASON_UNSPECIFIED 默认枚举不会误抛异常，且 blockReason=SAFETY + blockReasonMessage 能被准确识别为安全拦截
    usage_unspec: dict = {}
    assert native_llm.native_chunk(
        "gemini",
        {"promptFeedback": {"blockReason": "BLOCK_REASON_UNSPECIFIED"}},
        usage_unspec,
    ) == ""

    usage: dict = {}
    with pytest.raises(native_llm.UpstreamStreamError) as exc_info:
        native_llm.native_chunk(
            "gemini",
            {"promptFeedback": {"blockReason": "SAFETY", "blockReasonMessage": "Blocked due to SAFETY"}},
            usage,
        )
    assert usage["finish_reason"] == "SAFETY"
    friendly = llm_client.format_llm_user_error(exc_info.value, is_official=False)
    assert "内容安全审核拦截" in friendly
    assert "参数不被当前通道支持" not in friendly


@pytest.mark.asyncio
async def test_generation_hub_422_failover_and_zero_prose_safety_block_no_charge(monkeypatch):
    """端到端验证：
    1. 官方模型主渠道触发 422 prohibited_content 且配了备用上游时，无缝切备用上游成功生成；
    2. 上游返回 0 字正文 + finish_reason='PROHIBITED_CONTENT' 时走报错分支、0 扣费释放预占、不落库污染历史；
    3. 插件沙盒 generate-raw 遇到草莓站 402（单 Key 限额）与 422（内容审核）时，清晰透传脱敏中文原因。
    """
    uid, token, char_id = _setup_user_and_char(f"err422_{uuid.uuid4().hex[:8]}@moyu.test")
    headers = {"Authorization": f"Bearer {token}"}

    with SessionLocal() as db:
        om_fb = OfficialModel(
            display_name="官方422容灾模型",
            model_name="gemini-2.5-pro",
            base_url="https://ai-studio-primary.example/v1",
            api_key="sk-primary-123",
            fallback_base_url="https://vertex-backup.example/v1",
            fallback_api_key="sk-backup-456",
            fallback_model_name="claude-backup",
            input_price_per_m=1.0,
            output_price_per_m=2.0,
            is_enabled=True,
        )
        om_single = OfficialModel(
            display_name="官方单通道安全拦截测试",
            model_name="gemini-single",
            base_url="https://ai-studio-single.example/v1",
            api_key="sk-single-123",
            input_price_per_m=1.0,
            output_price_per_m=2.0,
            is_enabled=True,
        )
        plugin = UserPlugin(
            user_id=uid,
            name="测试导演插件",
            slug=f"test-dir-{uuid.uuid4().hex[:6]}",
            version="1.0.0",
            source_type="manual",
            is_enabled=True,
            hooks_json="{}",
            settings_json="{}",
            manifest_json="{}",
        )
        db.add_all([om_fb, om_single, plugin])
        db.flush()
        u = db.get(User, uid)
        assert u is not None
        u.llm_channel_mode = "official"
        u.official_model_id = om_fb.id
        db.commit()
        om_single_id = om_single.id
        plugin_id = plugin.id

    fake_req_422 = httpx.Request("POST", "https://ai-studio-primary.example/v1/chat/completions")
    exc_422 = httpx.HTTPStatusError(
        "422",
        request=fake_req_422,
        response=httpx.Response(
            422,
            request=fake_req_422,
            json={"error": {"message": "AI Studio rejected current input: prohibited_content", "code": "content_policy_rejected"}},
        ),
    )

    # 额外验证 HTTP 200 零正文 + finish_reason='PROHIBITED_CONTENT' 在带备用上游的官方模型上也能自动切换备用上游成功！
    with SessionLocal() as db:
        om_fb_zero = OfficialModel(
            display_name="官方零字安全拦截容灾模型",
            model_name="gemini-zero-fb",
            base_url="https://ai-studio-zero-primary.example/v1",
            api_key="sk-zero-primary-123",
            fallback_base_url="https://vertex-backup.example/v1",
            fallback_api_key="sk-backup-456",
            fallback_model_name="claude-backup",
            input_price_per_m=1.0,
            output_price_per_m=2.0,
            is_enabled=True,
        )
        db.add(om_fb_zero)
        db.commit()
        om_fb_zero_id = om_fb_zero.id

    # 验证 HTTP 400 带 content_filter 响应体也被 _is_failover_eligible_error 识别
    req_400_cf = httpx.Request("POST", "https://azure-primary.example/v1/chat/completions")
    exc_400_cf = httpx.HTTPStatusError(
        "400 Bad Request",
        request=req_400_cf,
        response=httpx.Response(400, request=req_400_cf, json={"error": {"code": "content_filter", "message": "Filtered"}}),
    )
    assert gen_hub_module._is_failover_eligible_error(exc_400_cf)

    async def _fake_stream_hub(**kwargs):
        om = kwargs.get("official_model")
        usage_out = kwargs.get("usage_out")
        if om is not None and "ai-studio-primary.example" in (om.base_url or ""):
            raise exc_422
        if om is not None and "ai-studio-zero-primary.example" in (om.base_url or ""):
            if isinstance(usage_out, dict):
                usage_out["finish_reason"] = "PROHIBITED_CONTENT"
            return
            yield ""  # pragma: no cover
        if om is not None and "ai-studio-single.example" in (om.base_url or ""):
            if isinstance(usage_out, dict):
                usage_out["finish_reason"] = "PROHIBITED_CONTENT"
            # 模拟 0 字正文直接被安全策略阻断
            return
            yield ""  # pragma: no cover
        yield "备用 Vertex 线路无缝接管，成功输出剧情正文！"

    monkeypatch.setattr(gen_hub_module, "stream_llm_completion", _fake_stream_hub)

    transport = ASGITransport(app=app)
    async with AsyncClient(transport=transport, base_url="http://test") as client:
        init_res = await client.get(f"/api/chats/by-character/{char_id}", headers=headers)
        assert init_res.status_code == 200
        chat_id = init_res.json()["chat"]["id"]

        # 1. 官方主渠道 422 prohibited_content -> 自动切备用上游成功
        r1 = await client.post(
            f"/api/chats/{chat_id}/messages",
            headers=headers,
            json={"content": "第一轮测试 422 自动切换备用上游"},
        )
        assert r1.status_code == 200, r1.text
        t1 = r1.json()["taskId"]
        await _wait_task_done(t1)
        ts1 = gen_hub_module.generation_hub.get_task(t1)
        assert ts1 is not None and ts1.error is None
        assert "备用 Vertex 线路无缝接管" in ts1.display_text

        # 1b. 官方主渠道 HTTP 200 零字正文 + finish_reason='PROHIBITED_CONTENT' -> 同样自动切备用上游成功！
        with SessionLocal() as db:
            u = db.get(User, uid)
            assert u is not None
            u.official_model_id = om_fb_zero_id
            db.commit()

        r1b = await client.post(
            f"/api/chats/{chat_id}/messages",
            headers=headers,
            json={"content": "第一轮续测 HTTP 200 零字安全拦截自动切备用"},
        )
        assert r1b.status_code == 200, r1b.text
        t1b = r1b.json()["taskId"]
        await _wait_task_done(t1b)
        ts1b = gen_hub_module.generation_hub.get_task(t1b)
        assert ts1b is not None and ts1b.error is None
        assert "备用 Vertex 线路无缝接管" in ts1b.display_text

        # 2. 单渠道 0 字正文 + finish_reason='PROHIBITED_CONTENT' -> 报错、0 扣费释放预占
        with SessionLocal() as db:
            u = db.get(User, uid)
            assert u is not None
            balance_before = float(u.wallet_balance)
            u.official_model_id = om_single_id
            db.commit()

        r2 = await client.post(
            f"/api/chats/{chat_id}/messages",
            headers=headers,
            json={"content": "第二轮测试零正文安全拦截零扣费"},
        )
        assert r2.status_code == 200, r2.text
        t2 = r2.json()["taskId"]
        await _wait_task_done(t2)
        ts2 = gen_hub_module.generation_hub.get_task(t2)
        assert ts2 is not None and ts2.error is not None
        assert "内容安全审核拦截" in ts2.error and "本次未扣费" in ts2.error

        with SessionLocal() as db:
            u = db.get(User, uid)
            assert u is not None
            assert abs(float(u.wallet_balance) - balance_before) < 1e-6
            # 切回自定义草莓站模式供插件沙盒测试
            u.llm_channel_mode = "custom"
            db.commit()

        # 3. 插件沙盒 generate-raw 透传自定义草莓站 402 strawberry_tip（单 Key 限额已满）
        req_berry = httpx.Request("POST", "https://sugarberry.cc/v1/chat/completions")
        exc_402_berry = httpx.HTTPStatusError(
            "402",
            request=req_berry,
            response=httpx.Response(
                402,
                request=req_berry,
                json={
                    "error": {
                        "message": "Insufficient strawberry balance or key quota reached",
                        "code": "insufficient_balance",
                        "strawberry_tip": "这把专属钥匙已到达你设置的安全额度上限哦（保护钱包不超支），可在「我的钥匙」调高限额～",
                    }
                },
            ),
        )

        async def _fake_plugin_stream(**kwargs):
            raise exc_402_berry
            yield ""  # pragma: no cover

        monkeypatch.setattr(plugin_routes_module, "stream_llm_completion", _fake_plugin_stream)
        stoken = plugin_routes_module.create_plugin_sandbox_token(uid, plugin_id)
        p_res = await client.post(
            f"/api/plugins/sandbox/{plugin_id}/generate-raw",
            params={"stoken": stoken},
            json={"prompt": "请同步更新剧情状态"},
        )
        assert p_res.status_code == 502
        detail = p_res.json()["detail"]
        assert "安全额度上限" in detail
        assert "sugarberry.cc" not in detail

        # 4. 插件沙盒 generate-raw 遇到 0 字正文 + finish_reason='SAFETY' 返回明确安全审核拦截提示
        async def _fake_plugin_safety_empty(**kwargs):
            usage_out = kwargs.get("usage_out")
            if isinstance(usage_out, dict):
                usage_out["finish_reason"] = "SAFETY"
            return
            yield ""  # pragma: no cover

        monkeypatch.setattr(plugin_routes_module, "stream_llm_completion", _fake_plugin_safety_empty)
        p_res2 = await client.post(
            f"/api/plugins/sandbox/{plugin_id}/generate-raw",
            params={"stoken": stoken},
            json={"prompt": "请同步更新剧情状态"},
        )
        assert p_res2.status_code == 502
        assert "内容安全审核拦截" in p_res2.json()["detail"]
