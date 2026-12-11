"""动态立绘（循环 WebP / GIF / MP4）与真 Live2D Cubism（.moc3 / .zip）全链路后端测试。"""

import io
import json
import os
from pathlib import Path
import struct
import tempfile
import zipfile
import zlib

# 若单独执行本测试文件，确保指向隔离的临时测试目录
if "DATABASE_URL" not in os.environ:
    _tmp_dir = tempfile.mkdtemp(prefix="moyu_tavern_portrait_test_")
    os.environ["DATABASE_URL"] = f"sqlite:///{Path(_tmp_dir) / 'test.db'}"
    os.environ["UPLOAD_DIR"] = str(Path(_tmp_dir) / "uploads")
    os.environ["JWT_SECRET"] = "moyu-unit-test-only-signing-secret-2026"

import httpx  # noqa: E402
import pytest  # noqa: E402
from app.core.database import Base, SessionLocal, engine, run_lightweight_migrations  # noqa: E402
from app.main import app  # noqa: E402
from app.services.seed_data import seed_defaults_if_empty  # noqa: E402


def _minimal_png() -> bytes:
    sig = b"\x89PNG\r\n\x1a\n"
    ihdr_data = struct.pack(">IIBBBBB", 1, 1, 8, 2, 0, 0, 0)
    ihdr = (
        struct.pack(">I", len(ihdr_data))
        + b"IHDR"
        + ihdr_data
        + struct.pack(">I", zlib.crc32(b"IHDR" + ihdr_data) & 0xFFFFFFFF)
    )
    raw_pixel = zlib.compress(b"\x00\xff\x00\x00")
    idat = (
        struct.pack(">I", len(raw_pixel))
        + b"IDAT"
        + raw_pixel
        + struct.pack(">I", zlib.crc32(b"IDAT" + raw_pixel) & 0xFFFFFFFF)
    )
    iend = (
        struct.pack(">I", 0)
        + b"IEND"
        + struct.pack(">I", zlib.crc32(b"IEND") & 0xFFFFFFFF)
    )
    return sig + ihdr + idat + iend


def _minimal_animated_webp() -> bytes:
    # RIFF + WEBP + VP8X (含动画位 0x02) + ANIM 块
    vp8x_payload = bytes([0x02, 0, 0, 0, 0, 0, 0, 0, 0, 0])
    anim_payload = b"\x00\x00\x00\x00\x00\x00"
    body = (
        b"WEBP"
        + b"VP8X"
        + struct.pack("<I", len(vp8x_payload))
        + vp8x_payload
        + b"ANIM"
        + struct.pack("<I", len(anim_payload))
        + anim_payload
    )
    return b"RIFF" + struct.pack("<I", len(body)) + body


def _minimal_static_webp() -> bytes:
    vp8_payload = b"\x00\x00\x00\x00"
    body = b"WEBP" + b"VP8 " + struct.pack("<I", len(vp8_payload)) + vp8_payload
    return b"RIFF" + struct.pack("<I", len(body)) + body


def _minimal_gif() -> bytes:
    return (
        b"GIF89a\x01\x00\x01\x00\x80\x00\x00\x00\x00\x00\xff\xff\xff"
        b"!\xf9\x04\x01\x00\x00\x00\x00,\x00\x00\x00\x00\x01\x00\x01\x00\x00\x02\x02D\x01\x00;"
    )


def _minimal_mp4() -> bytes:
    return b"\x00\x00\x00\x18ftypisom\x00\x00\x02\x00isomiso2mp41"


def _minimal_moc3(version: int = 4) -> bytes:
    # 合法 Cubism .moc3 文件头：MOC3 + version byte + 占位字节
    return b"MOC3" + bytes([version, 0, 0, 0]) + b"\x00" * 56


def _build_live2d_zip(include_zip_slip: bool = False) -> bytes:
    buf = io.BytesIO()
    model3 = {
        "Version": 3,
        "FileReferences": {
            "Moc": "hero.moc3",
            "Textures": ["textures/texture_00.png"],
            "Physics": "hero.physics3.json",
            "Expressions": [{"Name": "smile", "File": "expressions/smile.exp3.json"}],
            "Motions": {
                "Idle": [{"File": "motions/idle_01.motion3.json"}],
                "TapBody": [{"File": "motions/tap_01.motion3.json"}],
            },
        },
        "HitAreas": [{"Id": "HitAreaBody", "Name": "Body"}],
    }
    with zipfile.ZipFile(buf, "w", compression=zipfile.ZIP_DEFLATED) as zf:
        zf.writestr("hero_pkg/hero.model3.json", json.dumps(model3, ensure_ascii=False))
        zf.writestr("hero_pkg/hero.moc3", _minimal_moc3(4))
        zf.writestr("hero_pkg/textures/texture_00.png", _minimal_png())
        zf.writestr("hero_pkg/hero.physics3.json", "{}")
        zf.writestr("hero_pkg/expressions/smile.exp3.json", "{}")
        zf.writestr("hero_pkg/motions/idle_01.motion3.json", "{}")
        zf.writestr("hero_pkg/motions/tap_01.motion3.json", "{}")
        zf.writestr("hero_pkg/preview.png", _minimal_png())
        if include_zip_slip:
            zf.writestr("../../escaped.txt", "should_be_ignored")
    return buf.getvalue()


@pytest.fixture(scope="module", autouse=True)
def _ensure_db():
    Base.metadata.create_all(bind=engine)
    run_lightweight_migrations()
    db = SessionLocal()
    try:
        seed_defaults_if_empty(db)
    finally:
        db.close()


async def _register_and_headers(client: httpx.AsyncClient, email: str) -> dict[str, str]:
    resp = await client.post(
        "/api/auth/register",
        json={"nickname": "立绘测试旅人", "email": email, "password": "password123"},
    )
    assert resp.status_code == 200, resp.text
    token = resp.json()["accessToken"]
    return {"Authorization": f"Bearer {token}"}


@pytest.mark.asyncio
async def test_dynamic_webp_gif_mp4_portrait_uploads_and_serving():
    transport = httpx.ASGITransport(app=app)
    async with httpx.AsyncClient(transport=transport, base_url="http://test") as client:
        headers = await _register_and_headers(client, "portrait-media-1@example.test")

        # 1. 循环动态 WebP
        r_anim_webp = await client.post(
            "/api/portraits/upload",
            headers=headers,
            files={"file": ("idle.webp", _minimal_animated_webp(), "image/webp")},
        )
        assert r_anim_webp.status_code == 200, r_anim_webp.text
        d_webp = r_anim_webp.json()
        assert d_webp["portraitType"] == "animated_image"
        assert d_webp["portraitMeta"]["format"] == "webp"
        assert d_webp["portraitMeta"]["animated"] is True
        assert d_webp["portraitMeta"]["loop"] is True

        # 2. 静态 WebP 精确区分
        r_static_webp = await client.post(
            "/api/portraits/upload",
            headers=headers,
            files={"file": ("static.webp", _minimal_static_webp(), "image/webp")},
        )
        assert r_static_webp.status_code == 200
        assert r_static_webp.json()["portraitType"] == "image"
        assert r_static_webp.json()["portraitMeta"]["animated"] is False

        # 3. 循环 GIF
        r_gif = await client.post(
            "/api/portraits/upload",
            headers=headers,
            files={"file": ("blink.gif", _minimal_gif(), "image/gif")},
        )
        assert r_gif.status_code == 200
        assert r_gif.json()["portraitType"] == "animated_image"
        assert r_gif.json()["portraitMeta"]["format"] == "gif"

        # 4. 静音循环 MP4 + 附加静态封面图
        r_mp4 = await client.post(
            "/api/portraits/upload",
            headers=headers,
            files={
                "file": ("loop_idle.mp4", _minimal_mp4(), "video/mp4"),
                "poster": ("cover.png", _minimal_png(), "image/png"),
            },
        )
        assert r_mp4.status_code == 200, r_mp4.text
        d_mp4 = r_mp4.json()
        assert d_mp4["portraitType"] == "video"
        assert d_mp4["portraitMeta"]["format"] == "mp4"
        assert d_mp4["portraitMeta"]["loop"] is True
        assert d_mp4["portraitMeta"]["muted"] is True
        assert d_mp4["posterUrl"].startswith("/uploads/portraits/")

        # 验证静态文件服务返回正确 MIME
        serve_mp4 = await client.get(d_mp4["mediaUrl"])
        assert serve_mp4.status_code == 200
        assert "video/mp4" in serve_mp4.headers.get("content-type", "")


@pytest.mark.asyncio
async def test_live2d_moc3_zip_loose_validation_and_player():
    transport = httpx.ASGITransport(app=app)
    async with httpx.AsyncClient(transport=transport, base_url="http://test") as client:
        headers = await _register_and_headers(client, "portrait-live2d-1@example.test")

        # 1. 标准 Live2D .zip 包（含 Zip Slip 攻击条目，必须自动过滤）
        zip_bytes = _build_live2d_zip(include_zip_slip=True)
        r_zip = await client.post(
            "/api/portraits/live2d/upload",
            headers=headers,
            files=[("files", ("hero_live2d.zip", zip_bytes, "application/zip"))],
        )
        assert r_zip.status_code == 200, r_zip.text
        d_l2d = r_zip.json()
        assert d_l2d["portraitType"] == "live2d"
        meta = d_l2d["portraitMeta"]
        assert meta["moc3Version"] == 4
        assert meta["moc3VersionLabel"] == "Cubism 4.2"
        assert meta["hasPhysics"] is True
        assert meta["textureCount"] == 1
        assert "Idle" in meta["motions"]
        assert "TapBody" in meta["motions"]
        assert "smile" in meta["expressions"]
        assert d_l2d["posterUrl"].endswith("/preview.png")
        assert meta["warnings"] == []

        # 验证 model3.json 与 moc3 可通过 /uploads/ 访问
        r_model = await client.get(d_l2d["modelJsonUrl"])
        assert r_model.status_code == 200
        assert r_model.json()["FileReferences"]["Moc"] == "hero.moc3"
        r_moc = await client.get(d_l2d["moc3Url"])
        assert r_moc.status_code == 200
        assert r_moc.content[:4] == b"MOC3"

        # 2. 直接多选 .moc3 + 贴图散文件（自动合成 model3.json）
        r_loose = await client.post(
            "/api/portraits/live2d/upload",
            headers=headers,
            files=[
                ("files", ("chibi.moc3", _minimal_moc3(5), "application/octet-stream")),
                ("files", ("texture_00.png", _minimal_png(), "image/png")),
            ],
        )
        assert r_loose.status_code == 200, r_loose.text
        d_loose = r_loose.json()
        assert d_loose["portraitMeta"]["synthesizedModelJson"] is True
        assert d_loose["portraitMeta"]["moc3Version"] == 5
        assert d_loose["portraitMeta"]["textureCount"] == 1
        assert d_loose["modelJsonUrl"].endswith("chibi.model3.json")

        # 3. 单独上传 .moc3（缺少贴图）应成功并给出清晰警告提示
        r_only_moc = await client.post(
            "/api/portraits/live2d/upload",
            headers=headers,
            files=[("files", ("solo.moc3", _minimal_moc3(3), "application/octet-stream"))],
        )
        assert r_only_moc.status_code == 200, r_only_moc.text
        assert any("缺少贴图纹理" in w for w in r_only_moc.json()["portraitMeta"]["warnings"])

        # 4. 伪造非法 .moc3 文件头必须被拦截
        r_bad_moc = await client.post(
            "/api/portraits/live2d/upload",
            headers=headers,
            files=[("files", ("fake.moc3", b"NOT_A_MOC3_FILE", "application/octet-stream"))],
        )
        assert r_bad_moc.status_code == 400

        # 5. 远程 .model3.json URL 校验接口
        r_val = await client.post(
            "/api/portraits/live2d/validate-url",
            headers=headers,
            json={"modelUrl": "https://cdn.example.com/live2d/aria.model3.json", "scale": 1.2},
        )
        assert r_val.status_code == 200
        assert r_val.json()["portraitType"] == "live2d"
        assert r_val.json()["portraitMeta"]["scale"] == 1.2

        r_bad_url = await client.post(
            "/api/portraits/live2d/validate-url",
            headers=headers,
            json={"modelUrl": "javascript:alert(1)"},
        )
        assert r_bad_url.status_code == 400

        # 6. 运行时状态与 Live2D WebGL 舞台页
        r_rt = await client.get("/api/portraits/live2d/runtime-status")
        assert r_rt.status_code == 200
        assert "coreUrl" in r_rt.json()

        r_player = await client.get(
            "/api/portraits/live2d/player",
            params={"model": d_l2d["modelJsonUrl"], "scale": "1.1", "interactive": "1"},
        )
        assert r_player.status_code == 200
        assert "window.MoyuLive2D" in r_player.text
        assert d_l2d["modelJsonUrl"] in r_player.text

        r_bad_player = await client.get(
            "/api/portraits/live2d/player",
            params={"model": "javascript:alert(1)"},
        )
        assert r_bad_player.status_code == 400


@pytest.mark.asyncio
async def test_character_portrait_binding_and_png_export_with_dynamic_media():
    transport = httpx.ASGITransport(app=app)
    async with httpx.AsyncClient(transport=transport, base_url="http://test") as client:
        headers = await _register_and_headers(client, "portrait-char-1@example.test")

        # 1. 创建角色并直接指定动态 MP4 立绘
        r_create = await client.post(
            "/api/characters",
            headers=headers,
            json={
                "name": "汐羽",
                "title": "海雾钟楼守望者",
                "portraitUrl": "https://cdn.example.com/idle.mp4",
                "portraitType": "video",
                "portraitMeta": {"mediaUrl": "https://cdn.example.com/idle.mp4", "loop": True, "muted": True},
            },
        )
        assert r_create.status_code == 200, r_create.text
        char = r_create.json()["character"]
        char_id = char["id"]
        assert char["portraitType"] == "video"
        assert char["portraitMeta"]["loop"] is True

        # 2. 一步上传动态 WebP 绑定到角色
        r_bind_webp = await client.post(
            f"/api/characters/{char_id}/portrait/upload",
            headers=headers,
            files={"file": ("wave.webp", _minimal_animated_webp(), "image/webp")},
        )
        assert r_bind_webp.status_code == 200, r_bind_webp.text
        assert r_bind_webp.json()["character"]["portraitType"] == "animated_image"

        # 3. 一步上传 Live2D (.zip) 绑定到角色
        r_bind_l2d = await client.post(
            f"/api/characters/{char_id}/live2d/upload",
            headers=headers,
            files=[("files", ("hero.zip", _build_live2d_zip(), "application/zip"))],
        )
        assert r_bind_l2d.status_code == 200, r_bind_l2d.text
        bound_char = r_bind_l2d.json()["character"]
        assert bound_char["portraitType"] == "live2d"
        assert bound_char["portraitMeta"]["moc3Version"] == 4

        # 4. 导出 PNG 角色卡应正常使用 Live2D 的 preview.png（或默认图标）而不会崩溃
        r_export = await client.get(
            f"/api/characters/{char_id}/export",
            headers=headers,
            params={"format": "png"},
        )
        assert r_export.status_code == 200
        assert r_export.content[:8] == b"\x89PNG\r\n\x1a\n"


@pytest.mark.asyncio
async def test_official_mp4_media_endpoints_support_range_streaming():
    transport = httpx.ASGITransport(app=app)
    async with httpx.AsyncClient(transport=transport, base_url="http://test") as client:
        for fname in (
            "starlight_oracle_portrait.mp4",
            "starlight_oracle_portrait_mobile.mp4",
            "starlight_oracle_wide_2k.mp4",
            "starlight_oracle_wide.mp4",
            "astral_neko_portrait.mp4",
            "astral_neko_portrait_mobile.mp4",
            "sakura_starlight_portrait.mp4",
            "sakura_starlight_portrait_mobile.mp4",
            "sakura_starlight_wide.mp4",
            "crimson_kitsune_portrait.mp4",
            "crimson_kitsune_portrait_mobile.mp4",
            "crimson_kitsune_wide.mp4",
            "abyss_dragon_portrait.mp4",
            "abyss_dragon_portrait_mobile.mp4",
            "abyss_dragon_wide.mp4",
        ):
            url = f"/official-media/{fname}"
            r_head = await client.head(url)
            assert r_head.status_code == 200, url
            assert "video/mp4" in (r_head.headers.get("content-type") or "")
            assert int(r_head.headers.get("content-length") or 0) > 1_000_000

            r_range = await client.get(url, headers={"Range": "bytes=0-31"})
            assert r_range.status_code == 206, url
            assert len(r_range.content) == 32
            assert b"ftyp" in r_range.content
