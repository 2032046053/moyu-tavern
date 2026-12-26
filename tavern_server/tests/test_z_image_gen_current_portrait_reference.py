import base64
import json
from pathlib import Path
import struct
import zlib

import httpx
import pytest
from httpx import ASGITransport, AsyncClient

from app.core.config import get_settings
from app.core.database import Base, SessionLocal, engine, run_lightweight_migrations
from app.core.security import create_access_token, hash_password
from app.main import app
from app.models.entities import Character, User
from app.services import image_gen_service


def _make_solid_png(r: int, g: int, b: int) -> bytes:
    """生成最小合法 1x1 彩色 PNG 字节，用于区分旧立绘 A 与新立绘 B。"""
    def _chunk(ctype: bytes, data: bytes) -> bytes:
        crc = zlib.crc32(ctype + data) & 0xFFFFFFFF
        return struct.pack(">I", len(data)) + ctype + data + struct.pack(">I", crc)

    ihdr = struct.pack(">IIBBBBB", 1, 1, 8, 2, 0, 0, 0)
    raw_scanline = bytes([0, r, g, b])
    idat = zlib.compress(raw_scanline)
    return (
        b"\x89PNG\r\n\x1a\n"
        + _chunk(b"IHDR", ihdr)
        + _chunk(b"IDAT", idat)
        + _chunk(b"IEND", b"")
    )


def _create_user_and_token(email: str) -> tuple[str, str]:
    Base.metadata.create_all(bind=engine)
    run_lightweight_migrations()
    with SessionLocal() as db:
        user = db.query(User).filter(User.email == email).first()
        if not user:
            user = User(
                email=email,
                password_hash=hash_password("TestPass123!"),
                nickname="立绘参考测试员",
                is_active=True,
            )
            db.add(user)
            db.commit()
            db.refresh(user)
        user.custom_llm_base_url = "https://mock-writer.example/v1"
        user.custom_llm_api_key = "sk-writer-test"
        user.custom_llm_model = "gemini-2.5-flash"
        user.llm_channel_mode = "custom"
        user.image_gen_config_json = json.dumps(
            {
                "channelMode": "custom",
                "customProvider": "chat_image",
                "customBaseUrl": "https://mock-img.example/v1",
                "customApiKey": "sk-img-test",
                "customModel": "gemini-2.5-flash-image-preview",
                "usePortraitReference": True,
                "promptWriterChannel": "follow_chat",
            },
            ensure_ascii=False,
        )
        db.commit()
        token = create_access_token(user.id, token_version=int(user.token_version or 0))
        return user.id, token


@pytest.mark.asyncio
async def test_portrait_update_immediately_switches_image_gen_reference_for_writer_and_renderer(
    monkeypatch,
):
    """更换角色立绘后，剧情生图的写词阶段与出图阶段均必须立即参考新立绘，绝不残留导入时的旧立绘。"""
    upload_dir = Path(get_settings().upload_dir)
    portraits_dir = upload_dir / "portraits"
    portraits_dir.mkdir(parents=True, exist_ok=True)

    png_old = _make_solid_png(220, 20, 20)
    png_new = _make_solid_png(20, 80, 240)
    png_out = _make_solid_png(40, 220, 120)
    b64_old = base64.b64encode(png_old).decode("ascii")
    b64_new = base64.b64encode(png_new).decode("ascii")
    b64_out = base64.b64encode(png_out).decode("ascii")

    old_file = portraits_dir / "test_ref_old_a.png"
    new_file = portraits_dir / "test_ref_new_b.png"
    old_file.write_bytes(png_old)
    new_file.write_bytes(png_new)
    try:
        await _run_portrait_update_reference_flow(
            monkeypatch,
            b64_old=b64_old,
            b64_new=b64_new,
            b64_out=b64_out,
        )
    finally:
        for f in (old_file, new_file):
            try:
                f.unlink(missing_ok=True)
            except OSError:
                pass


async def _run_portrait_update_reference_flow(
    monkeypatch,
    *,
    b64_old: str,
    b64_new: str,
    b64_out: str,
):

    _uid, token = _create_user_and_token("portrait_ref_sync@moyu.test")
    headers = {"Authorization": f"Bearer {token}"}

    captured_calls = []

    class _FakeAsyncClient:
        def __init__(self, *args, **kwargs):
            pass

        async def __aenter__(self):
            return self

        async def __aexit__(self, exc_type, exc, tb):
            return False

        async def post(self, url, *, json=None, headers=None, data=None, files=None):
            captured_calls.append({"url": url, "json": json, "data": data, "files": files})
            req = httpx.Request("POST", url)
            if "mock-writer.example" in url:
                return httpx.Response(
                    200,
                    request=req,
                    json={
                        "choices": [
                            {
                                "message": {
                                    "content": "1girl matching updated blue portrait, soft evening tavern light"
                                }
                            }
                        ]
                    },
                )
            return httpx.Response(
                200,
                request=req,
                json={
                    "choices": [
                        {
                            "message": {
                                "images": [f"data:image/png;base64,{b64_out}"]
                            }
                        }
                    ]
                },
            )

    monkeypatch.setattr(image_gen_service.httpx, "AsyncClient", _FakeAsyncClient)

    transport = ASGITransport(app=app)
    async with AsyncClient(transport=transport, base_url="http://test") as client:
        # 1. 创建带初始立绘 A 的自定义角色
        create_res = await client.post(
            "/api/characters",
            headers=headers,
            json={
                "name": "星野奏测试卡",
                "title": "主唱",
                "systemPersona": "原本导入时描述：红发红裙。",
                "openingMessage": "晚上好。",
                "portraitUrl": "/uploads/portraits/test_ref_old_a.png",
                "portraitType": "image",
                "portraitMeta": {
                    "mediaUrl": "/uploads/portraits/test_ref_old_a.png",
                    "posterUrl": "/uploads/portraits/test_ref_old_a.png",
                },
            },
        )
        assert create_res.status_code == 200, create_res.text
        char_id = create_res.json()["character"]["id"]

        # 2. 更换角色立绘为新立绘 B（即使旧 meta 残留旧 mediaUrl/posterUrl，normalize_portrait_fields 也应彻底切换为新图）
        upd_res = await client.put(
            f"/api/characters/{char_id}/portrait",
            headers=headers,
            json={
                "portraitUrl": "/uploads/portraits/test_ref_new_b.png",
                "portraitType": "image",
                "portraitMeta": {
                    "mediaUrl": "/uploads/portraits/test_ref_old_a.png",
                    "posterUrl": "/uploads/portraits/test_ref_old_a.png",
                },
            },
        )
        assert upd_res.status_code == 200, upd_res.text
        updated_char = upd_res.json()["character"]
        assert updated_char["portraitUrl"] == "/uploads/portraits/test_ref_new_b.png"
        assert updated_char["portraitMeta"]["mediaUrl"] == "/uploads/portraits/test_ref_new_b.png"
        assert "posterUrl" not in updated_char["portraitMeta"]

        # 3. 查询 /api/image-gen/config 应实时返回新立绘 B
        cfg_res = await client.get(f"/api/image-gen/config?characterId={char_id}", headers=headers)
        assert cfg_res.status_code == 200, cfg_res.text
        assert cfg_res.json()["currentReferencePortraitUrl"] == "/uploads/portraits/test_ref_new_b.png"

        # 4. 写词阶段应把新立绘 B（绝非旧立绘 A）作为视觉参考喂给写词模型
        draft_res = await client.post(
            "/api/image-gen/prompt-draft",
            headers=headers,
            json={
                "characterId": char_id,
                "sceneText": "她在雨后的露台微笑回望。",
                "forceRedraft": True,
            },
        )
        assert draft_res.status_code == 200, draft_res.text
        draft_data = draft_res.json()
        assert draft_data["referencePortraitUrl"] == "/uploads/portraits/test_ref_new_b.png"
        assert draft_data["source"].startswith("llm_vision:")

        writer_call = captured_calls[-1]
        writer_user_content = writer_call["json"]["messages"][1]["content"]
        assert isinstance(writer_user_content, list)
        sent_writer_img = writer_user_content[0]["image_url"]["url"]
        assert b64_new in sent_writer_img
        assert b64_old not in sent_writer_img

        # 5. 生图阶段应把新立绘 B（绝非旧立绘 A）作为参考图喂给多模态生图模型
        captured_calls.clear()
        gen_res = await client.post(
            "/api/image-gen/generate",
            headers=headers,
            json={
                "characterId": char_id,
                "sceneText": "她在雨后的露台微笑回望。",
                "prompt": "anime visual novel illustration on a rainy terrace at dusk",
            },
        )
        assert gen_res.status_code == 200, gen_res.text
        ill = gen_res.json()["illustration"]
        assert ill["referencePortraitUrl"] == "/uploads/portraits/test_ref_new_b.png"
        assert len(captured_calls) == 1
        img_user_content = captured_calls[0]["json"]["messages"][0]["content"]
        assert isinstance(img_user_content, list)
        sent_render_img = img_user_content[0]["image_url"]["url"]
        assert b64_new in sent_render_img
        assert b64_old not in sent_render_img

        # 6. 关闭 usePortraitReference=False 时，不应再携带任何参考立绘
        captured_calls.clear()
        no_ref_res = await client.post(
            "/api/image-gen/generate",
            headers=headers,
            json={
                "characterId": char_id,
                "prompt": "pure text landscape scene",
                "usePortraitReference": False,
            },
        )
        assert no_ref_res.status_code == 200, no_ref_res.text
        assert no_ref_res.json()["illustration"]["referencePortraitUrl"] == ""
        assert isinstance(captured_calls[0]["json"]["messages"][0]["content"], str)


@pytest.mark.asyncio
async def test_openai_edits_gemini_native_and_text_only_graceful_fallback(monkeypatch):
    """验证 OpenAI /images/edits 携带立绘参考 + Gemini 原生 inlineData + 纯文本网关 400 自动回退零报错。"""
    png_ref = _make_solid_png(12, 34, 56)
    png_out = _make_solid_png(78, 90, 123)
    b64_ref = base64.b64encode(png_ref).decode("ascii")
    b64_out = base64.b64encode(png_out).decode("ascii")

    events = []

    class _MockClient:
        def __init__(self, *args, **kwargs):
            pass

        async def __aenter__(self):
            return self

        async def __aexit__(self, exc_type, exc, tb):
            return False

        async def post(self, url, *, json=None, headers=None, data=None, files=None):
            events.append({"url": url, "json": json, "data": data, "has_files": bool(files)})
            req = httpx.Request("POST", url)
            # 场景 A：OpenAI gpt-image-1 走 /images/edits 成功
            if url.endswith("/images/edits"):
                assert files is not None and "image" in files
                assert files["image"][1] == png_ref
                return httpx.Response(200, request=req, json={"data": [{"b64_json": b64_out}]})
            # 场景 B：Gemini 原生首次带 inlineData 正常出图
            if ":generateContent" in url:
                parts = json["contents"][0]["parts"]
                if any("inlineData" in p for p in parts):
                    assert parts[0]["inlineData"]["data"] == b64_ref
                return httpx.Response(
                    200,
                    request=req,
                    json={
                        "candidates": [
                            {
                                "content": {
                                    "parts": [
                                        {"inlineData": {"mimeType": "image/png", "data": b64_out}}
                                    ]
                                }
                            }
                        ]
                    },
                )
            # 场景 C：纯文本中转站拒绝多模态 image_url 返回 400，第二次纯文本重试成功
            if url.endswith("/chat/completions"):
                content = json["messages"][0]["content"]
                if isinstance(content, list):
                    return httpx.Response(400, request=req, json={"error": {"message": "image input not supported"}})
                return httpx.Response(
                    200,
                    request=req,
                    json={"choices": [{"message": {"images": [f"data:image/png;base64,{b64_out}"]}}]},
                )
            return httpx.Response(404, request=req)

    monkeypatch.setattr(image_gen_service.httpx, "AsyncClient", _MockClient)

    # A) OpenAI gpt-image-1 优先走 /v1/images/edits 携带当前立绘
    out_a, suffix_a = await image_gen_service.render_image_bytes(
        provider="openai",
        base_url="https://api.openai.com/v1",
        api_key="sk-test",
        model_name="gpt-image-1",
        prompt="character holding a lantern in snow",
        reference_image=(png_ref, "image/png"),
    )
    assert out_a == png_out and suffix_a == ".png"
    assert events[-1]["url"].endswith("/images/edits")
    assert events[-1]["has_files"] is True

    # B) Gemini 原生 :generateContent 携带 inlineData 当前立绘
    events.clear()
    out_b, suffix_b = await image_gen_service.render_image_bytes(
        provider="chat_image",
        base_url="https://generativelanguage.googleapis.com/v1beta",
        api_key="gem-key",
        model_name="gemini-2.5-flash-image",
        prompt="character smiling in sunlit cafe",
        reference_image=(png_ref, "image/png"),
    )
    assert out_b == png_out and suffix_b == ".png"
    assert ":generateContent" in events[-1]["url"]
    assert any("inlineData" in p for p in events[-1]["json"]["contents"][0]["parts"])

    # C) 仅支持纯文本的 chat_image 网关拒绝 image_url 时自动回退纯文本且成功返回图片
    events.clear()
    out_c, suffix_c = await image_gen_service.render_image_bytes(
        provider="chat_image",
        base_url="https://text-only-relay.example/v1",
        api_key="sk-relay",
        model_name="gpt-4o-image",
        prompt="character standing under cherry blossoms",
        reference_image=(png_ref, "image/png"),
    )
    assert out_c == png_out and suffix_c == ".png"
    assert len(events) == 2
    assert isinstance(events[0]["json"]["messages"][0]["content"], list)
    assert isinstance(events[1]["json"]["messages"][0]["content"], str)
