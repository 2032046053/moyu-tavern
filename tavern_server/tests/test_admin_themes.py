"""管理后台二次元多主题壁纸与静态托管测试。"""

import os
from pathlib import Path
import tempfile

_tmp_root = Path(tempfile.mkdtemp(prefix="moyu_tavern_admin_ui_"))
os.environ.setdefault("DATABASE_URL", f"sqlite:///{(_tmp_root / 'admin_ui.db').as_posix()}")
os.environ.setdefault("UPLOAD_DIR", str(_tmp_root / "uploads"))

import httpx  # noqa: E402
import pytest  # noqa: E402

from app.main import app  # noqa: E402

EXPECTED_THEMES = [
    "moonlit_tavern",
    "sakura_window",
    "cyber_neon",
    "azure_crossing",
    "sunset_shore",
    "starry_tower",
]


@pytest.mark.anyio
async def test_admin_console_html_contains_anime_themes_and_layouts():
    transport = httpx.ASGITransport(app=app)
    async with httpx.AsyncClient(transport=transport, base_url="http://testserver") as client:
        resp = await client.get("/admin", headers={"Accept-Encoding": "gzip"})
        assert resp.status_code == 200
        assert "text/html" in resp.headers.get("content-type", "")
        assert "no-cache" in resp.headers.get("cache-control", "").lower()

        body = resp.text
        # 核心二次元主题工坊、布局模式与 6 套预设均须完整存在
        assert 'id="theme-studio-modal"' in body
        assert 'id="bg-wallpaper-stage"' in body
        assert 'id="anime-ambient-canvas"' in body
        for layout_id in ("floating", "topbar", "compact"):
            assert layout_id in body
        for theme_id in EXPECTED_THEMES:
            assert f'data-theme="{theme_id}"' in body
            assert f"/admin/themes/{theme_id}.jpg" in body


@pytest.mark.anyio
async def test_admin_theme_wallpapers_served_with_immutable_cache_and_no_gzip():
    transport = httpx.ASGITransport(app=app)
    async with httpx.AsyncClient(transport=transport, base_url="http://testserver") as client:
        for theme_id in EXPECTED_THEMES:
            resp = await client.get(
                f"/admin/themes/{theme_id}.jpg",
                headers={"Accept-Encoding": "gzip"},
            )
            assert resp.status_code == 200, f"壁纸 {theme_id} 返回异常状态码"
            assert resp.headers.get("content-type", "").startswith("image/jpeg")
            cache_ctrl = resp.headers.get("cache-control", "")
            assert "immutable" in cache_ctrl and "2592000" in cache_ctrl
            # 二进制 JPEG 跳过 GZip 压缩，避免白耗 CPU
            assert resp.headers.get("content-encoding", "").lower() != "gzip"
            # 校验真实 JPEG 文件头与轻量化体积范围（100KB ~ 650KB）
            assert resp.content[:3] == b"\xff\xd8\xff"
            assert 100 * 1024 <= len(resp.content) <= 650 * 1024
