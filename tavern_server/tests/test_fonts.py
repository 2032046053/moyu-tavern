from __future__ import annotations

import asyncio
from pathlib import Path
import httpx
import pytest

from app.api import font_routes
from app.main import app


def test_font_catalog_lists_all_official_fonts_and_rejects_unknown():
    async def _run():
        async with httpx.AsyncClient(
            transport=httpx.ASGITransport(app=app),
            base_url="http://testserver",
        ) as client:
            resp = await client.get("/api/fonts")
            assert resp.status_code == 200
            data = resp.json()
            ids = {item["id"] for item in data["fonts"]}
            assert {
                "lxgw_wenkai",
                "zcool_xiaowei",
                "noto_serif_sc",
                "zcool_qingke",
                "zcool_kuaile",
                "ma_shan_zheng",
                "long_cang",
                "zhi_mang_xing",
                "jetbrains_mono",
            }.issubset(ids)

            bad = await client.get("/api/fonts/not_a_real_font")
            assert bad.status_code == 404

    asyncio.run(_run())


def test_font_endpoint_caches_and_serves_immutable_binary(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
):
    fake_ttf = b"\x00\x01\x00\x00" + b"FAKE_TTF_DATA" * 2048
    fetch_calls = {"count": 0}

    async def _fake_fetch(spec: font_routes.OfficialFontSpec) -> bytes:
        fetch_calls["count"] += 1
        return fake_ttf

    monkeypatch.setattr(font_routes, "_get_font_cache_dir", lambda: tmp_path)
    monkeypatch.setattr(font_routes, "_fetch_font_bytes", _fake_fetch)

    async def _run():
        async with httpx.AsyncClient(
            transport=httpx.ASGITransport(app=app),
            base_url="http://testserver",
        ) as client:
            first = await client.get("/api/fonts/zcool_kuaile")
            assert first.status_code == 200
            assert first.content == fake_ttf
            assert "immutable" in (first.headers.get("cache-control") or "")
            assert fetch_calls["count"] == 1

            # 第二次直接命中服务端磁盘缓存，不再访问上游
            second = await client.get("/api/fonts/zcool_kuaile")
            assert second.status_code == 200
            assert second.content == fake_ttf
            assert fetch_calls["count"] == 1

    asyncio.run(_run())
