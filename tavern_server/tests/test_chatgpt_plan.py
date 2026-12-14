import asyncio
import io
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
                              json=dict(scope=local.DIRECT, access_token="mock-access", id_token="mock-id",
                                        refresh_token="mock-refresh", expires_in=3600))

    monkeypatch.setattr(local.webbrowser, "open", browser)
    monkeypatch.setattr(local.httpx, "post", post)
    monkeypatch.setattr(local.jwt.PyJWKClient, "get_signing_key_from_jwt", lambda *a: SimpleNamespace(key=None))
    monkeypatch.setattr(local.jwt, "decode", lambda *a, **kw: {
        "nonce": attempts[-1]["nonce"][0], "sub": "mock-user",
        "https://api.openai.com/auth": {"chatgpt_account_id": "mock-account"},
    })
    for _ in range(2):
        assert local.authorize("alice") == "mock-access"
    session = local.authorize("alice", with_session=True)
    assert session.client_id == "issued" and session.account_id == "mock-account"
    assert session.current().refresh == "mock-refresh"
    assert session.current().refresh_at is not None
    assert attempts[0]["client_id"] == [local.DYNAMIC]
    assert attempts[1]["client_id"] == ["issued"]
    assert "agent_name_hint" in attempts[0] and "agent_name_hint" not in attempts[1]
    assert attempts[0]["ext_agent_host_id"] == attempts[1]["ext_agent_host_id"]
    assert attempts[0]["nonce"] != attempts[1]["nonce"]
    for f in (tmp_path / "data/local-chatgpt").iterdir():
        assert all(s not in f.read_text() for s in ("mock-access", "mock-id", "mock-refresh", "mock-account"))


def credentials(**kwargs):
    return plan.PlanSession(dict(access_token="access-old", refresh_token="refresh-old", **kwargs),
                            "issued", "account")


def mock_stream(monkeypatch, handle):
    client = httpx.AsyncClient
    monkeypatch.setattr(httpx, "AsyncClient", lambda **kw: client(transport=httpx.MockTransport(handle), **kw))


def success():
    return httpx.Response(200, text='data: {"type":"response.output_text.delta","delta":"ok"}\n\n'
                                    'data: {"type":"response.completed","response":{}}\n\n')


async def collect(session, on_payload=None):
    local = plan.LocalPlan("alice", "selected", session)
    return [part async for part in plan.stream(local, [], {}, on_payload)]


def test_catalog_401_then_scope_denial_preserves_session(monkeypatch):
    from local_chatgpt import available_models

    session = credentials()
    requests = []

    def get(url, headers, **kw):
        requests.append(headers["Authorization"])
        if len(requests) == 1:
            return httpx.Response(401)
        return httpx.Response(403, json={"error": {"code": "chatpass_v2_scope_not_authorized"}})

    monkeypatch.setattr(httpx, "get", get)
    monkeypatch.setattr(httpx, "post", lambda *a, **kw: httpx.Response(200, json={"access_token": "next"}))
    with pytest.raises(plan.PlanError, match="授权范围") as error:
        available_models(session)
    assert not error.value.reauthorize
    assert requests == ["Bearer access-old", "Bearer next"]
    assert session.current().access == "next"


@pytest.mark.asyncio
async def test_temporary_refresh_error_preserves_session(monkeypatch):
    session = credentials(expires_in=0)
    calls = []

    def refresh(url, data, **kw):
        calls.append(data["refresh_token"])
        if len(calls) == 1:
            raise httpx.ConnectTimeout("unavailable")
        return httpx.Response(200, json={"access_token": "new", "expires_in": 3600})

    monkeypatch.setattr(httpx, "post", refresh)
    mock_stream(monkeypatch, lambda req: success())
    with pytest.raises(plan.PlanError, match="网络异常") as error:
        await collect(session)
    assert not error.value.reauthorize
    assert await collect(session) == ["ok"]
    assert calls == ["refresh-old", "refresh-old"]


@pytest.mark.asyncio
async def test_sse_failure_after_text_never_replays(monkeypatch):
    upstream(monkeypatch, 200, [
        {"type": "response.output_text.delta", "delta": "partial"},
        {"type": "response.failed", "response": {"error": {"code": "model_denied", "message": "restricted"}}},
    ])
    monkeypatch.setattr(httpx, "post", lambda *a, **kw: pytest.fail("must not replay"))
    session = plan.PlanSession({"access_token": "dummy", "refresh_token": "refresh-old"}, "issued")
    stream = plan.stream(plan.LocalPlan("alice", "selected", session), [], {}, None)
    assert await anext(stream) == "partial"
    with pytest.raises(plan.PlanError, match="model_denied.*restricted"):
        await anext(stream)


@pytest.mark.asyncio
async def test_early_refresh_and_rotation_across_models_and_stream(monkeypatch):
    from local_chatgpt import available_models

    session = credentials(expires_in=30)
    refreshes, requests, payloads = [], [], []

    def refresh(url, data, **kw):
        assert url == plan.TOKEN_URL
        assert data == dict(client_id="issued", grant_type="refresh_token", resource=plan.RESOURCE,
                            refresh_token="refresh-new" if refreshes else "refresh-old")
        refreshes.append(data["refresh_token"])
        grant = dict(access_token=f"access-{len(refreshes)}", expires_in=3600)
        if len(refreshes) == 1:
            grant["refresh_token"] = "refresh-new"
        return httpx.Response(200, json=grant)

    def get(url, headers, **kw):
        assert url == plan.RESOURCE + "/models"
        assert headers["Authorization"] == "Bearer access-1"
        assert headers["ChatGPT-Account-Id"] == "account"
        return httpx.Response(200, json={"models": [{"slug": "selected", "visibility": "list"}]})

    def handle(req):
        assert req.headers["accept"] == "text/event-stream"
        assert req.headers["chatgpt-account-id"] == "account"
        assert req.headers["content-type"] == "application/json"
        assert json.loads(req.content) == payloads[-1]
        requests.append(req.headers["authorization"])
        return httpx.Response(401) if len(requests) == 1 else success()

    monkeypatch.setattr(httpx, "post", refresh)
    monkeypatch.setattr(httpx, "get", get)
    mock_stream(monkeypatch, handle)
    assert available_models(session)[0]["slug"] == "selected"
    assert await collect(session, payloads.append) == ["ok"]
    assert await collect(session, payloads.append) == ["ok"]
    assert requests == ["Bearer access-1", "Bearer access-2", "Bearer access-2"]
    assert refreshes == ["refresh-old", "refresh-new"]
    assert session.current().refresh == "refresh-new"
    assert len(payloads) == 2 and "access-" not in str(payloads)


@pytest.mark.asyncio
async def test_simultaneous_401_and_retry_limit(monkeypatch):
    session = credentials()
    refreshes, requests = [], []
    barrier = asyncio.Event()

    def refresh(url, data, **kw):
        refreshes.append(data["refresh_token"])
        return httpx.Response(200, json={"access_token": "access-next", "refresh_token": "refresh-next"})

    async def handle(req):
        requests.append(req.headers["authorization"])
        if len(requests) == 2:
            barrier.set()
        await asyncio.wait_for(barrier.wait(), timeout=5)
        return httpx.Response(401, json={"error": {"code": "bad_token", "message": "denied"}})

    monkeypatch.setattr(httpx, "post", refresh)
    mock_stream(monkeypatch, handle)
    errors = await asyncio.gather(collect(session), collect(session), return_exceptions=True)
    assert all(isinstance(e, plan.PlanError) and e.reauthorize and "401" in str(e) and "bad_token" in str(e)
               for e in errors)
    assert requests == ["Bearer access-old"] * 2 + ["Bearer access-next"] * 2
    assert refreshes == ["refresh-old"]


@pytest.mark.asyncio
@pytest.mark.parametrize("status, body, expected", [
    (403, {"error": {"code": "model_denied", "type": "permission_error",
                     "message": "No access to model access-old refresh-old"}}, "model_denied · permission_error · No access"),
    (403, {"detail": "ChatGPT workspace is restricted"}, "workspace is restricted"),
    (403, None, "访问被拒绝"),
    (401, {"error": {"code": "bad_token", "message": "invalid identity"}}, "bad_token · invalid identity"),
])
async def test_http_details_and_redaction(monkeypatch, status, body, expected):
    class ErrorBody(httpx.AsyncByteStream):
        async def __aiter__(self):
            yield json.dumps(body).encode() if body else b"<html>secret proxy page</html>"

    mock_stream(monkeypatch, lambda req: httpx.Response(status, stream=ErrorBody(), headers={"x-request-id": "req_01"}))
    monkeypatch.setattr(httpx, "post", lambda *a, **kw: pytest.fail("must not refresh"))
    with pytest.raises(plan.PlanError) as error:
        await collect(credentials() if status == 403 else "access-old")
    message = str(error.value)
    assert expected in message and str(status) in message and "req_01" in message
    assert error.value.reauthorize == (status == 401)
    assert all(s not in message for s in ("access-old", "refresh-old", "secret proxy page", "未授权", "过期"))


@pytest.mark.asyncio
async def test_revoked_refresh_is_not_reused(monkeypatch):
    session = credentials(expires_in=0)
    calls = []

    def refresh(url, data, **kw):
        calls.append(data["refresh_token"])
        return httpx.Response(400, json={"error": "invalid_grant", "error_description": "revoked refresh-old"})

    monkeypatch.setattr(httpx, "post", refresh)
    mock_stream(monkeypatch, lambda req: pytest.fail("must not submit expired credentials"))
    for _ in range(2):
        with pytest.raises(plan.PlanError, match="invalid_grant") as error:
            await collect(session)
        assert error.value.reauthorize and "refresh-old" not in str(error.value)
    assert calls == ["refresh-old"]


@pytest.mark.asyncio
async def test_desktop_bridge_reuses_session_and_reports_errors(monkeypatch):
    import desktop_plan
    import uvicorn

    apps, emitted, requests = [], [], []
    monkeypatch.setattr(desktop_plan, "emit", lambda **event: emitted.append(event))
    monkeypatch.setattr(desktop_plan, "sys", SimpleNamespace(stdin=io.StringIO()))
    monkeypatch.setattr(desktop_plan, "secrets", SimpleNamespace(token_urlsafe=lambda n: "ticket",
                                                               compare_digest=lambda a, b: a == b))
    monkeypatch.setattr(uvicorn.Server, "run", lambda self, sockets: apps.append(self.config.app))
    desktop_plan.serve_bridge(credentials(), [{"slug": "one"}, {"slug": "two"}])
    assert emitted == [{"models": [{"slug": "one", "name": "one"}, {"slug": "two", "name": "two"}]}]

    def handle(req):
        requests.append((json.loads(req.content)["model"], req.headers["authorization"]))
        if len(requests) in (1, 4):
            return httpx.Response(401)
        if len(requests) == 3:
            return httpx.Response(403, json={"error": {"code": "model_denied"}})
        return success()

    def refresh(url, data, **kw):
        if data["refresh_token"] == "refresh-old":
            return httpx.Response(200, json={"access_token": "access-new", "refresh_token": "refresh-new"})
        return httpx.Response(400, json={"error": "invalid_grant"})

    async with httpx.AsyncClient(transport=httpx.ASGITransport(app=apps[0]), base_url="http://local") as client:
        mock_stream(monkeypatch, handle)
        monkeypatch.setattr(httpx, "post", refresh)
        endpoint = "/api/bridge/stream"
        body = {"model": "", "messages": []}
        assert (await client.post(endpoint, json=body)).status_code == 401
        client.headers["Authorization"] = "Bearer ticket"
        reply = await client.post(endpoint, json=body)
        assert "event: chunk" in reply.text and "event: done" in reply.text
        body["model"] = "two"
        denied = await client.post(endpoint, json=body)
        assert "model_denied" in denied.text and "reauthorize" not in denied.text
        revoked = await client.post(endpoint, json=body)
        assert "invalid_grant" in revoked.text and '"reauthorize": true' in revoked.text
        assert "event: done" not in revoked.text
    assert requests == [("one", "Bearer access-old"), ("one", "Bearer access-new"),
                        ("two", "Bearer access-new"), ("two", "Bearer access-new")]


@pytest.mark.parametrize("launcher", ["local_chatgpt", "local_gemini"])
def test_launcher_migrates_legacy_users_before_lookup(monkeypatch, launcher):
    import importlib
    import sys
    from sqlalchemy import create_engine, text
    from sqlalchemy.orm import sessionmaker
    from app.core import database

    local = importlib.import_module(launcher)
    legacy = create_engine("sqlite://")
    with legacy.begin() as conn:
        conn.execute(text("CREATE TABLE users (id TEXT PRIMARY KEY, email TEXT)"))
        conn.execute(text("INSERT INTO users VALUES ('old', 'old@example.test')"))
    monkeypatch.setattr(database, "engine", legacy)
    monkeypatch.setattr(local, "engine", legacy)
    monkeypatch.setattr(local, "SessionLocal", sessionmaker(bind=legacy))
    monkeypatch.setattr(sys, "argv", [launcher, "missing@example.test"])
    if launcher == "local_gemini":
        async def ready():
            return True, ""
        monkeypatch.setattr(local, "agy_available", ready)

    with pytest.raises(SystemExit, match="请先在本地酒馆注册"):
        local.main()
    database.run_lightweight_migrations()
    with legacy.connect() as conn:
        assert conn.execute(text("SELECT is_active, totp_enabled FROM users")).one() == (1, 0)
    legacy.dispose()


@pytest.mark.asyncio
async def test_capacity_transient_503_retries_once_and_recovers(monkeypatch):
    monkeypatch.setattr(plan, "_CAPACITY_RETRY_DELAY", 0.0)
    session = credentials()
    calls = 0

    def handle(req):
        nonlocal calls
        calls += 1
        if calls == 1:
            return httpx.Response(
                503,
                json={"error": {"code": "server_is_overloaded", "message": "Selected model is at capacity."}},
            )
        return success()

    mock_stream(monkeypatch, handle)
    parts = await collect(session)
    assert parts == ["ok"]
    assert calls == 2


@pytest.mark.asyncio
async def test_capacity_sse_failure_marks_at_capacity_without_reauth(monkeypatch):
    monkeypatch.setattr(plan, "_CAPACITY_RETRY_DELAY", 0.0)
    session = credentials()

    def handle(req):
        event = {
            "type": "response.failed",
            "response": {
                "error": {
                    "code": "server_is_overloaded",
                    "message": "Selected model is at capacity. Please try a different model.",
                }
            },
        }
        return httpx.Response(200, text="data: " + json.dumps(event) + "\n\n")

    mock_stream(monkeypatch, handle)
    with pytest.raises(plan.PlanError, match="算力满载") as exc_info:
        await collect(session)
    assert exc_info.value.at_capacity is True
    assert exc_info.value.reauthorize is False

