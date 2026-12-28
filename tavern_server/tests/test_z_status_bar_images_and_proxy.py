"""回归测试：角色卡状态栏内嵌立绘图片保留、残留标签清理（<center>/<StatusBlock>）、开场白正则与安全图床代理。"""
from __future__ import annotations

import io
import uuid

from fastapi.testclient import TestClient

from app.api import card_extensions_routes
from app.core.database import SessionLocal
from app.core.security import create_access_token
from app.engine.card_parser import embed_chara_into_png
from app.engine.macro_and_status import (
    apply_regex_scripts,
    extract_inline_image_prompt,
    preserve_html_images_as_markdown,
    strip_web_markup_for_display,
)
from app.main import app
from app.models.entities import User


def _make_minimal_png_bytes() -> bytes:
    import struct
    import zlib

    def _chunk(ctype: bytes, data: bytes) -> bytes:
        crc = zlib.crc32(ctype + data) & 0xFFFFFFFF
        return struct.pack(">I", len(data)) + ctype + data + struct.pack(">I", crc)

    ihdr = struct.pack(">IIBBBBB", 1, 1, 8, 2, 0, 0, 0)
    idat = zlib.compress(b"\x00\xff\x72\x99")
    return b"\x89PNG\r\n\x1a\n" + _chunk(b"IHDR", ihdr) + _chunk(b"IDAT", idat) + _chunk(b"IEND", b"")


def _create_user_headers() -> tuple[str, dict[str, str]]:
    email = f"status_img_{uuid.uuid4().hex[:8]}@example.com"
    with SessionLocal() as db:
        u = User(
            email=email,
            password_hash="test_hash",
            nickname="指挥官",
            is_active=True,
        )
        db.add(u)
        db.commit()
        db.refresh(u)
        uid = u.id
        token = create_access_token(uid, token_version=u.token_version)
    return uid, {"Authorization": f"Bearer {token}"}


def test_status_bar_preserves_images_cleans_center_and_statusblock_and_keeps_img_prompt_safe():
    # 1. 复现妮姬卡片真实输出：<StatusBlock> + <details> + <center><img src="...&amp;..."></center>
    raw_reply = (
        "阿尼斯对着拉毗吐了吐舌头。\n"
        "<StatusBlock>\n"
        "<details><summary>---阿尼斯状态栏---</summary>\n"
        '<div class="status-grid"><div class="pic"><center>'
        '<img src="https://cdn.discordapp.com/attachments/1/2/anis.png?ex=abc&amp;is=def" alt="阿尼斯立绘" style="width:100%">'
        "</center></div>\n"
        '<div class="info">『2134/08/15/下午』 『14:35』 『周四』 『阿尼斯』 『前哨基地指挥中心』\n'
        "🤖种族：妮姬\n"
        "💋对指挥官的好感值：85</div></div>\n"
        "</details>\n"
        "</StatusBlock>\n"
        "<img_prompt>1girl, blonde hair, commander office, anime style</img_prompt>"
    )

    # 先剥离 <img_prompt> 确保不会被当成 <img>
    without_prompt, extracted_prompt = extract_inline_image_prompt(raw_reply)
    assert "commander office" in extracted_prompt
    assert "<img_prompt>" not in without_prompt

    cleaned = strip_web_markup_for_display(without_prompt)
    assert "<StatusBlock>" not in cleaned
    assert "</StatusBlock>" not in cleaned
    assert "<center>" not in cleaned
    assert "</center>" not in cleaned
    assert "<details><summary>---阿尼斯状态栏---</summary>" in cleaned
    assert "![阿尼斯立绘](https://cdn.discordapp.com/attachments/1/2/anis.png?ex=abc&is=def)" in cleaned
    assert "🤖种族：妮姬" in cleaned

    # 2. 验证卡内动态正则（含 $1 替换图片 URL 与 <style>/<center>/<div> 外壳）不丢图
    card_regex = [
        {
            "id": "nikke_pic_rx",
            "scriptName": "妮姬立绘状态栏美化",
            "findRegex": r"/<details><summary>---(.*?)状态栏---<\/summary>([\s\S]*?)<\/details>/gi",
            "replaceString": (
                "<style>.nk-card{display:flex;gap:12px;}</style>"
                "<details><summary>---$1状态栏---</summary>"
                '<div class="nk-card"><center><img src="https://files.catbox.moe/$1.webp" alt="$1"></center>'
                '<div class="nk-info">$2</div></div></details>'
            ),
            "placement": [2],
            "markdownOnly": True,
            "disabled": False,
        }
    ]
    sample = (
        "<StatusBlock>\n"
        "<details><summary>---芬琪状态栏---</summary>\n"
        "『2134/12/16』 『晚上』 『芬琪』\n🤖种族：人类\n"
        "</details>\n"
        "</StatusBlock>"
    )
    rendered = apply_regex_scripts(sample, card_regex, placement=2, for_prompt=False)
    assert "<StatusBlock>" not in rendered
    assert "<center>" not in rendered
    assert "![芬琪](https://files.catbox.moe/芬琪.webp)" in rendered
    assert "🤖种族：人类" in rendered

    # 3. 拒绝危险协议（javascript: / data:image/svg+xml）
    unsafe = '<img src="javascript:alert(1)"><img src="data:image/svg+xml;base64,PHN2Zz4=">'
    assert preserve_html_images_as_markdown(unsafe).strip() == ""


def test_opening_message_runs_card_image_regex_and_image_proxy_enforces_security(monkeypatch):
    _, headers = _create_user_headers()
    card_dict = {
        "spec": "chara_card_v2",
        "spec_version": "2.0",
        "data": {
            "name": "胜利女神：妮姬",
            "creator_notes": "妮姬状态栏带图测试卡",
            "description": "前哨基地指挥中心日常。",
            "first_mes": (
                "阿尼斯笑嘻嘻地把汽水递给你。\n"
                "<StatusBlock>\n"
                "<details><summary>---阿尼斯状态栏---</summary>\n"
                "<pic>anis_01</pic>\n"
                "🤖种族：妮姬\n"
                "</details>\n"
                "</StatusBlock>"
            ),
            "extensions": {
                "regex_scripts": [
                    {
                        "id": "nikke_pic_tag",
                        "scriptName": "妮姬状态栏插图替换",
                        "findRegex": r"/<pic>([^<]+)<\/pic>/gi",
                        "replaceString": '<div class="pic-box"><center><img src="https://files.catbox.moe/$1.png" alt="状态栏立绘"></center></div>',
                        "placement": [2],
                        "markdownOnly": True,
                        "disabled": False,
                    }
                ]
            },
        },
    }
    png_bytes = embed_chara_into_png(_make_minimal_png_bytes(), card_dict)

    with TestClient(app) as client:
        imp = client.post(
            "/api/characters/import-card",
            headers=headers,
            files={"file": ("nikke.png", io.BytesIO(png_bytes), "image/png")},
        )
        assert imp.status_code == 200, imp.text
        char_id = imp.json()["character"]["id"]

        # 首楼开场白即应完成卡内正则替换，保留立绘 Markdown 且无残留标签
        chat_res = client.get(f"/api/chats/by-character/{char_id}", headers=headers)
        assert chat_res.status_code == 200, chat_res.text
        msgs = chat_res.json()["messages"]
        assert msgs
        opening_text = msgs[0]["branches"][0]
        assert "![状态栏立绘](https://files.catbox.moe/anis_01.png)" in opening_text
        assert "<center>" not in opening_text
        assert "<StatusBlock>" not in opening_text

        # 图床代理安全校验：未鉴权 401，内网/回环地址 403
        unauth = client.get("/api/media/card-image-proxy?url=https://example.com/a.png")
        assert unauth.status_code == 401

        ssrf_localhost = client.get(
            "/api/media/card-image-proxy?url=http://127.0.0.1:8000/secret.png",
            headers=headers,
        )
        assert ssrf_localhost.status_code == 403

        ssrf_private = client.get(
            "/api/media/card-image-proxy?url=http://192.168.1.1/admin.png",
            headers=headers,
        )
        assert ssrf_private.status_code == 403

        # 模拟公网图床返回真实 PNG 字节 -> 代理成功返回 + CORS 头 + 拒绝 SVG/HTML
        sample_png = _make_minimal_png_bytes()

        class _FakeStreamResp:
            def __init__(self, status_code: int, ctype: str, body: bytes):
                self.status_code = status_code
                self.headers = {"content-type": ctype}
                self._body = body

            async def __aenter__(self):
                return self

            async def __aexit__(self, exc_type, exc, tb):
                return False

            async def aiter_bytes(self, chunk_size: int = 65536):
                yield self._body

        class _FakeAsyncClient:
            def __init__(self, *args, **kwargs):
                pass

            async def __aenter__(self):
                return self

            async def __aexit__(self, exc_type, exc, tb):
                return False

            def stream(self, method: str, url: str, headers=None):
                if url.endswith(".svg"):
                    return _FakeStreamResp(200, "image/svg+xml", b"<svg></svg>")
                return _FakeStreamResp(200, "image/png", sample_png)

        monkeypatch.setattr(card_extensions_routes, "_validate_public_image_url", lambda u: u)
        monkeypatch.setattr(card_extensions_routes.httpx, "AsyncClient", _FakeAsyncClient)

        ok_img = client.get(
            f"/api/media/card-image-proxy?url=https://files.catbox.moe/test_{uuid.uuid4().hex[:8]}.png",
            headers=headers,
        )
        assert ok_img.status_code == 200, ok_img.text
        assert ok_img.headers.get("content-type", "").startswith("image/png")
        assert ok_img.headers.get("access-control-allow-origin") == "*"
        assert ok_img.content == sample_png

        bad_svg = client.get(
            f"/api/media/card-image-proxy?url=https://files.catbox.moe/evil_{uuid.uuid4().hex[:8]}.svg",
            headers=headers,
        )
        assert bad_svg.status_code == 415
