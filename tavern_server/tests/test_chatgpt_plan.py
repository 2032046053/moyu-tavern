import json
from types import SimpleNamespace

import httpx
import pytest

from app.api.chat_routes import _resolve_context_budget
from app.services import chatgpt_plan as plan
from app.services.llm_client import stream_llm_completion
from local_chatgpt import callback


def test_authorization_callback():
    params = {"code": ["test"], "state": ["ok"], "client_id": ["issued"]}
    assert callback(params, "wrong", None) is None
    assert callback(params, "ok", None) == ("issued", "test")
    with pytest.raises(ValueError):
        callback(params, "ok", "different")
    with pytest.raises(ValueError):
        callback({"state": ["ok"], "error": ["denied"]}, "ok", None)
    del params["client_id"]
    assert callback(params, "ok", "issued") == ("issued", "test")
    with pytest.raises(ValueError):
        callback(params, "ok", None)


@pytest.fixture
def owner(monkeypatch):
    monkeypatch.setattr(plan, "_connection", None)
    plan.connect(plan.LocalPlan("alice", "selected", "dummy"))
    return SimpleNamespace(id="alice", llm_channel_mode="official")


def test_isolated_no_wallet(owner):
    budget = _resolve_context_budget(None, owner, SimpleNamespace(context_limit_tokens=0))
    assert budget["officialModel"] is None
    assert budget["activeModel"] == "selected"
    assert budget["channelMode"] == "chatgpt_plan"
    assert plan.for_user(SimpleNamespace(id="bob")) is None
    assert plan.for_user(None) is None


def upstream(monkeypatch, status, events):
    client = httpx.AsyncClient
    def handle(req):
        assert str(req.url) == "https://api.openai.com/v1/responses"
        assert req.headers["authorization"] == "Bearer dummy"
        return httpx.Response(status, text="".join("data: " + json.dumps(e) + "\n\n" for e in events))
    monkeypatch.setattr(httpx, "AsyncClient", lambda **kw: client(transport=httpx.MockTransport(handle), **kw))


@pytest.mark.asyncio
async def test_stream_and_usage(owner, monkeypatch):
    upstream(monkeypatch, 200, [
        {"type": "response.output_text.delta", "delta": "你"},
        {"type": "response.output_text.delta", "delta": "好"},
        {"type": "response.completed", "response": {"usage": {
            "input_tokens": 20, "output_tokens": 2, "input_tokens_details": {"cached_tokens": 5}}}},
    ])
    usage, payload = {}, {}
    messages = [{"role": role, "content": role} for role in ("system", "user", "assistant", "system", "user")]
    parts = [part async for part in stream_llm_completion(
        messages, user=owner, usage_out=usage, on_payload=payload.update, sampling={"temperature": 1})]
    assert parts == ["你", "好"]
    assert usage == dict(prompt_tokens=20, cached_tokens=5, completion_tokens=2)
    assert [m["role"] for m in payload["input"]] == ["developer", "user", "assistant", "developer", "user"]
    assert payload["store"] is False and payload["stream"] is True
    assert "temperature" not in payload and "dummy" not in str(payload)


@pytest.mark.asyncio
@pytest.mark.parametrize("status, events", [(401, []), (403, []), (429, []), (500, []),
                                            (200, []), (200, [{"type": "response.failed"}]),
                                            (200, [{"type": "response.completed", "response": {}}]),
                                            (200, [{"type": "response.output_text.delta", "delta": "partial"}])])
async def test_no_fallback(owner, monkeypatch, status, events):
    upstream(monkeypatch, status, events)
    with pytest.raises(RuntimeError, match="ChatGPT"):
        _ = [part async for part in stream_llm_completion([], user=owner)]


def test_browser_consent_and_returning_user(tmp_path, monkeypatch):
    from urllib.parse import parse_qs, urlencode, urlsplit
    import threading
    import local_chatgpt as local

    monkeypatch.chdir(tmp_path)
    attempts = []
    real_get = httpx.get

    def browser(url):
        params = parse_qs(urlsplit(url).query)
        attempts.append(params)
        assert params["code_challenge_method"] == ["S256"]
        query = dict(state=params["state"][0], code="mock-code")
        if len(attempts) == 1:
            query["client_id"] = "issued"
        threading.Thread(target=real_get, args=(params["redirect_uri"][0] + "?" + urlencode(query),),
                         kwargs={"trust_env": False}, daemon=True).start()
        return True

    def post(url, data, **kw):
        assert data["client_id"] == "issued"
        assert data["code"] == "mock-code"
        return httpx.Response(200, request=httpx.Request("POST", url),
                              json=dict(scope=local.DIRECT, access_token="mock-access", id_token="mock-id"))

    monkeypatch.setattr(local.webbrowser, "open", browser)
    monkeypatch.setattr(local.httpx, "post", post)
    monkeypatch.setattr(local.jwt.PyJWKClient, "get_signing_key_from_jwt", lambda *a: SimpleNamespace(key=None))
    monkeypatch.setattr(local.jwt, "decode", lambda *a, **kw: dict(nonce=attempts[-1]["nonce"][0], sub="mock-user"))
    for _ in range(2):
        assert local.authorize("alice") == "mock-access"
    assert attempts[0]["client_id"] == [local.DYNAMIC]
    assert attempts[1]["client_id"] == ["issued"]
    assert attempts[0]["ext_agent_host_id"] == attempts[1]["ext_agent_host_id"]
    assert attempts[0]["nonce"] != attempts[1]["nonce"]
    for f in (tmp_path / "data/local-chatgpt").iterdir():
        assert "mock-access" not in f.read_text() and "mock-id" not in f.read_text()
