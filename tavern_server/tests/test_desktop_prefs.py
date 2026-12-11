import asyncio
import json
import uuid

import httpx
import pytest

from app.core.database import Base, engine, run_lightweight_migrations
from app.main import app
from app.services.desktop_prefs import DEFAULT_DESKTOP_PREFS, normalize_desktop_prefs


def _client() -> httpx.AsyncClient:
    return httpx.AsyncClient(
        transport=httpx.ASGITransport(app=app),
        base_url="http://test",
    )


def _registration_payload() -> dict[str, str]:
    suffix = uuid.uuid4().hex
    return {
        "email": f"desktop-prefs-{suffix}@example.com",
        "password": "StrongPassword123!",
        "nickname": f"Desktop Prefs {suffix[:8]}",
    }


async def _register_and_get_headers(client: httpx.AsyncClient) -> dict[str, str]:
    response = await client.post("/api/auth/register", json=_registration_payload())
    assert response.status_code in {200, 201}
    body = response.json()
    token = (
        body.get("accessToken")
        or body.get("token")
        or body.get("access_token")
        or body.get("data", {}).get("accessToken")
        or body.get("data", {}).get("token")
    )
    assert token
    return {"Authorization": f"Bearer {token}"}


def _prepare_database() -> None:
    Base.metadata.create_all(bind=engine)
    run_lightweight_migrations()


def test_desktop_prefs_requires_auth() -> None:
    async def scenario() -> None:
        _prepare_database()
        async with _client() as client:
            get_response = await client.get("/api/auth/desktop-prefs")
            patch_response = await client.patch(
                "/api/auth/desktop-prefs",
                json={"hallViewMode": "poster"},
            )
            assert get_response.status_code == 401
            assert patch_response.status_code == 401

    asyncio.run(scenario())


def test_desktop_prefs_defaults_and_me_serialization() -> None:
    async def scenario() -> None:
        _prepare_database()
        async with _client() as client:
            headers = await _register_and_get_headers(client)

            register_response = await client.post(
                "/api/auth/register",
                json=_registration_payload(),
            )
            if register_response.status_code not in {200, 201}:
                register_response = await client.get("/api/auth/me", headers=headers)

            me_response = await client.get("/api/auth/me", headers=headers)
            prefs_response = await client.get(
                "/api/auth/desktop-prefs",
                headers=headers,
            )

            assert me_response.status_code == 200
            assert prefs_response.status_code == 200

            me_body = me_response.json()
            prefs_body = prefs_response.json()
            user = me_body.get("user", me_body)
            registered_user = register_response.json().get("user", register_response.json())

            assert registered_user.get("desktopPrefs", DEFAULT_DESKTOP_PREFS) == DEFAULT_DESKTOP_PREFS
            assert user.get("desktopPrefs") == DEFAULT_DESKTOP_PREFS
            assert prefs_body.get("desktopPrefs", prefs_body) == DEFAULT_DESKTOP_PREFS

    asyncio.run(scenario())


def test_desktop_prefs_partial_patch_merge_and_persistence() -> None:
    async def scenario() -> None:
        _prepare_database()
        async with _client() as client:
            headers = await _register_and_get_headers(client)

            first = await client.patch(
                "/api/auth/desktop-prefs",
                headers=headers,
                json={
                    "pinnedCharacterIds": [" char-a ", "char-b"],
                    "hallViewMode": "poster",
                    "windowAlwaysOnTop": True,
                },
            )
            assert first.status_code in {200, 201}

            second = await client.patch(
                "/api/auth/desktop-prefs",
                headers=headers,
                json={
                    "fxProfile": "balanced",
                    "spotlightOpen": False,
                },
            )
            assert second.status_code in {200, 201}

            saved = await client.get("/api/auth/desktop-prefs", headers=headers)
            assert saved.status_code == 200
            prefs = saved.json().get("desktopPrefs", saved.json())

            assert prefs["pinnedCharacterIds"] == ["char-a", "char-b"]
            assert prefs["hallViewMode"] == "poster"
            assert prefs["windowAlwaysOnTop"] is True
            assert prefs["fxProfile"] == "balanced"
            assert prefs["spotlightOpen"] is False

    asyncio.run(scenario())


def test_desktop_prefs_sanitizes_invalid_values_and_long_lists() -> None:
    async def scenario() -> None:
        _prepare_database()
        async with _client() as client:
            headers = await _register_and_get_headers(client)
            long_ids = [" same ", *[f"char-{index}" for index in range(80)], "same"]

            response = await client.patch(
                "/api/auth/desktop-prefs",
                headers=headers,
                json={
                    "hallViewMode": "broken",
                    "spotlightOpen": "yes",
                    "pinnedCharacterIds": long_ids,
                },
            )
            assert response.status_code in {200, 201}

            saved = await client.get("/api/auth/desktop-prefs", headers=headers)
            assert saved.status_code == 200
            prefs = saved.json().get("desktopPrefs", saved.json())

            assert prefs["hallViewMode"] == DEFAULT_DESKTOP_PREFS["hallViewMode"]
            assert prefs["spotlightOpen"] is True
            assert len(prefs["pinnedCharacterIds"]) <= 60
            assert prefs["pinnedCharacterIds"][0] == "same"
            assert len(prefs["pinnedCharacterIds"]) == len(set(prefs["pinnedCharacterIds"]))
            assert all(isinstance(item, str) and item.strip() for item in prefs["pinnedCharacterIds"])

            assert normalize_desktop_prefs("{bad") == DEFAULT_DESKTOP_PREFS

    asyncio.run(scenario())
