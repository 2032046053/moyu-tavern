"""上游模型查询服务与管理后台 /api/admin/official-models/query 回归测试。"""

from __future__ import annotations

import httpx
import pytest
from fastapi import HTTPException

from sqlalchemy import create_engine
from sqlalchemy.orm import sessionmaker

from app.api import admin_routes
from app.core.database import Base
from app.models.entities import OfficialModel, User
from app.services.upstream_models import query_upstream_models


@pytest.mark.asyncio
async def test_openai_prefers_v1_models_and_sets_browser_ua():
    seen = []

    def handler(request: httpx.Request) -> httpx.Response:
        seen.append((str(request.url), dict(request.headers)))
        if request.url.path == "/v1/models":
            assert request.headers.get("authorization") == "Bearer sk-test-123"
            assert "MoyuTavern" in request.headers.get("user-agent", "")
            return httpx.Response(
                200,
                json={
                    "data": [
                        {"id": "gpt-4o-mini", "context_window": 128000},
                        {"id": "deepseek-chat"},
                    ]
                },
            )
        return httpx.Response(200, text="<html><title>SPA</title></html>")

    async with httpx.AsyncClient(transport=httpx.MockTransport(handler)) as client:
        res = await query_upstream_models("relay.example.com", "sk-test-123", client=client)

    assert res["baseUrl"] == "https://relay.example.com/v1"
    assert [m["id"] for m in res["models"]] == ["deepseek-chat", "gpt-4o-mini"]
    assert res["models"][1]["contextTokens"] == 128000
    assert len(seen) == 1
    assert seen[0][0] == "https://relay.example.com/v1/models"


@pytest.mark.asyncio
async def test_local_url_defaults_to_http_and_falls_back_to_models():
    def handler(request: httpx.Request) -> httpx.Response:
        if request.url.path == "/v1/models":
            return httpx.Response(404, json={"detail": "Not Found"})
        if request.url.path == "/models":
            return httpx.Response(200, json=["local-model-a"])
        return httpx.Response(500)

    async with httpx.AsyncClient(transport=httpx.MockTransport(handler)) as client:
        res = await query_upstream_models("127.0.0.1:8317", "", client=client)

    assert res["baseUrl"] == "http://127.0.0.1:8317"
    assert [m["id"] for m in res["models"]] == ["local-model-a"]


@pytest.mark.asyncio
async def test_claude_native_relay_preserves_messages_suffix_and_retries_bearer():
    auth_attempts = []

    def handler(request: httpx.Request) -> httpx.Response:
        assert request.url.path == "/v1/models"
        assert request.headers.get("anthropic-version") == "2023-06-01"
        if "x-api-key" in request.headers:
            auth_attempts.append("x-api-key")
            return httpx.Response(401, json={"error": {"message": "need bearer"}})
        auth_attempts.append("bearer")
        assert request.headers.get("authorization") == "Bearer cpa-key-99"
        return httpx.Response(200, json={"data": [{"id": "claude-sonnet-4-5"}]})

    async with httpx.AsyncClient(transport=httpx.MockTransport(handler)) as client:
        res = await query_upstream_models(
            "https://claude-relay.example.com/v1/messages",
            "cpa-key-99",
            client=client,
        )

    assert auth_attempts == ["x-api-key", "bearer"]
    assert res["baseUrl"] == "https://claude-relay.example.com/v1/messages"
    assert [m["id"] for m in res["models"]] == ["claude-sonnet-4-5"]


@pytest.mark.asyncio
async def test_gemini_native_models_parsing_and_prefix_strip():
    def handler(request: httpx.Request) -> httpx.Response:
        assert str(request.url) == "https://generativelanguage.googleapis.com/v1beta/models"
        assert request.headers.get("x-goog-api-key") == "AIza-demo"
        return httpx.Response(
            200,
            json={
                "models": [
                    {
                        "name": "models/gemini-2.5-pro",
                        "inputTokenLimit": 1048576,
                    }
                ]
            },
        )

    async with httpx.AsyncClient(transport=httpx.MockTransport(handler)) as client:
        res = await query_upstream_models(
            "https://generativelanguage.googleapis.com",
            "AIza-demo",
            client=client,
        )

    assert res["baseUrl"] == "https://generativelanguage.googleapis.com/v1beta"
    assert res["models"] == [{"id": "gemini-2.5-pro", "contextTokens": 1048576}]


@pytest.mark.asyncio
async def test_preserves_first_401_detail_and_handles_cloudflare_and_timeout():
    def handler_401_then_404(request: httpx.Request) -> httpx.Response:
        if request.url.path == "/v1/models":
            return httpx.Response(
                401, json={"error": {"message": "Incorrect API key provided"}}
            )
        return httpx.Response(404, text="<html><title>404 Not Found</title></html>")

    async with httpx.AsyncClient(transport=httpx.MockTransport(handler_401_then_404)) as client:
        with pytest.raises(HTTPException) as exc_info:
            await query_upstream_models("https://relay.example.com", "bad-key", client=client)

    assert exc_info.value.status_code == 502
    assert "HTTP 401: Incorrect API key provided" in exc_info.value.detail
    assert "/models -> HTTP 404" in exc_info.value.detail

    def handler_cf(request: httpx.Request) -> httpx.Response:
        return httpx.Response(
            403,
            text="<html><head><title>Just a moment...</title></head></html>",
            headers={"content-type": "text/html"},
        )

    async with httpx.AsyncClient(transport=httpx.MockTransport(handler_cf)) as client:
        with pytest.raises(HTTPException) as cf_exc:
            await query_upstream_models("https://cf.example.com/v1", "k", client=client)
    assert "Cloudflare" in cf_exc.value.detail

    def handler_timeout(request: httpx.Request) -> httpx.Response:
        raise httpx.ReadTimeout("")

    async with httpx.AsyncClient(transport=httpx.MockTransport(handler_timeout)) as client:
        with pytest.raises(HTTPException) as to_exc:
            await query_upstream_models("https://slow.example.com/v1", "k", client=client)
    assert "超时" in to_exc.value.detail


@pytest.mark.asyncio
async def test_admin_query_reuses_saved_api_key_when_editing(monkeypatch):
    engine = create_engine("sqlite:///:memory:", connect_args={"check_same_thread": False})
    Base.metadata.create_all(bind=engine)
    TestSession = sessionmaker(bind=engine)
    captured = {}

    async def fake_query(raw_url: str, api_key: str, **kwargs):
        captured["raw_url"] = raw_url
        captured["api_key"] = api_key
        return {"models": [{"id": "gemini-4-hydrogen", "contextTokens": 1048576}], "baseUrl": raw_url}

    monkeypatch.setattr(admin_routes, "query_upstream_models", fake_query)

    db = TestSession()
    try:
        model = OfficialModel(
            display_name="测试官方模型",
            model_name="gemini-4-hydrogen",
            base_url="https://relay.example.com/v1",
            api_key="sk-saved-secret-key",
        )
        db.add(model)
        db.commit()
        db.refresh(model)
        mid = model.id

        dummy_admin = User(id="u_test_admin", nickname="admin", email="a@test.local", password_hash="x", is_admin=True)
        res = await admin_routes.admin_query_upstream_models(
            admin_routes.AdminQueryUpstreamModelsRequest(
                baseUrl="https://relay.example.com/v1",
                apiKey="",
                modelId=mid,
            ),
            _=dummy_admin,
            db=db,
        )
        assert captured == {
            "raw_url": "https://relay.example.com/v1",
            "api_key": "sk-saved-secret-key",
        }
        assert res["models"][0]["id"] == "gemini-4-hydrogen"
    finally:
        db.close()
        engine.dispose()
