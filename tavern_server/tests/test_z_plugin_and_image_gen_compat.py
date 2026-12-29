"""专项回归测试：第三方插件全链路报错防护 + 多厂商生图接口协议兼容。"""
from __future__ import annotations

import asyncio
import base64
from types import SimpleNamespace
import uuid

from fastapi.testclient import TestClient
import httpx
import pytest
from sqlalchemy import select

from app.api import plugin_routes
from app.core.database import SessionLocal
from app.main import app
from app.models.entities import OfficialImageModel, OfficialModel, User, UserPlugin
from app.services import image_gen_service, upstream_models

# 合法 1x1 透明 PNG 魔数字节
_TINY_PNG = base64.b64decode(
    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII="
)
_TINY_PNG_B64 = base64.b64encode(_TINY_PNG).decode("ascii")


def _register_user(client: TestClient, prefix: str = "compat") -> tuple[dict[str, str], str]:
    email = f"{prefix}_{uuid.uuid4().hex[:8]}@example.com"
    resp = client.post(
        "/api/auth/register",
        json={"email": email, "password": "Password123!", "nickname": f"{prefix}测试"},
    )
    assert resp.status_code == 200, resp.text
    data = resp.json()
    return {"Authorization": f"Bearer {data['accessToken']}"}, data["user"]["id"]


def test_extract_image_from_multi_vendor_payloads_and_sse():
    """覆盖硅基流动顶层 images、Google Imagen predictions、OpenAI Responses output、扁平结构、无后缀签名图床与 SSE 数组分片。"""
    # 1. 硅基流动 / SiliconFlow: 顶层 images[].url
    raw_b, url = image_gen_service._extract_image_from_any_payload(
        {"images": [{"url": "https://sc-maas.oss-cn-shanghai.aliyuncs.com/out/abc123"}], "seed": 42}
    )
    assert raw_b is None
    assert url == "https://sc-maas.oss-cn-shanghai.aliyuncs.com/out/abc123"

    # 2. Google Imagen 原生 :predict: predictions[].bytesBase64Encoded
    raw_b2, url2 = image_gen_service._extract_image_from_any_payload(
        {"predictions": [{"bytesBase64Encoded": _TINY_PNG_B64, "mimeType": "image/png"}]}
    )
    assert raw_b2 == _TINY_PNG and url2 is None

    # 3. OpenAI Responses API: output[].result (base64)
    raw_b3, url3 = image_gen_service._extract_image_from_any_payload(
        {"output": [{"type": "image_generation_call", "result": _TINY_PNG_B64}]}
    )
    assert raw_b3 == _TINY_PNG and url3 is None

    # 4. 顶层扁平 url / data dict
    raw_b4, url4 = image_gen_service._extract_image_from_any_payload(
        {"data": {"url": "https://cdn.example.com/gen/img_01.png"}}
    )
    assert raw_b4 is None and url4 == "https://cdn.example.com/gen/img_01.png"

    # 5. 无后缀签名图床 URL（如 Azure Blob / fal.media）
    raw_b5, url5 = image_gen_service._extract_image_from_text_blob(
        "已为你绘制完成：https://oaidalleapiprodscus.blob.core.windows.net/private/org-1/img-9?se=2099"
    )
    assert raw_b5 is None
    assert url5 == "https://oaidalleapiprodscus.blob.core.windows.net/private/org-1/img-9?se=2099"

    # 6. SSE 中 delta.content 为多模态数组分片
    sse_payload = (
        'data: {"choices":[{"delta":{"content":[{"type":"image_url","image_url":{"url":"data:image/png;base64,'
        + _TINY_PNG_B64
        + '"}}]}}]}\n\n'
        "data: [DONE]\n"
    )
    raw_b6, url6 = image_gen_service._extract_image_from_sse_text(sse_payload)
    assert raw_b6 == _TINY_PNG and url6 is None


def test_strip_endpoint_tail_and_upstream_models_image_paths():
    """粘贴完整生图或 Gemini/Imagen 端点地址时，应能自动剥离尾缀还原为干净 Base URL。"""
    assert (
        image_gen_service._strip_endpoint_tail(
            "https://generativelanguage.googleapis.com/v1beta/models/imagen-3.0-generate-002:predict"
        )
        == "https://generativelanguage.googleapis.com/v1beta"
    )
    assert (
        image_gen_service._strip_endpoint_tail("https://api.openai.com/v1/images/edits")
        == "https://api.openai.com/v1"
    )
    q_base, _, proto = upstream_models._normalize_base_url(
        "https://api.siliconflow.cn/v1/images/generations"
    )
    assert q_base == "https://api.siliconflow.cn/v1"
    assert proto == "openai"
    q_base_gem, _, proto_gem = upstream_models._normalize_base_url(
        "https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash-image:generateContent"
    )
    assert q_base_gem == "https://generativelanguage.googleapis.com/v1beta"
    assert proto_gem == "gemini"


def test_render_image_siliconflow_google_imagen_edits_fallback_and_html_rejection(monkeypatch):
    """验证硅基流动 image_size、Google Imagen :predict、/images/edits 403 回退、400 未知参数降级以及拒绝 HTML 错误页伪装图片。"""
    monkeypatch.setattr(image_gen_service, "_RETRY_DELAY_SECONDS", 0.0)

    # 1. 硅基流动：首轮发送 image_size，并成功解析顶层 images[].url 并拉取真实 PNG
    sf_seen: list[dict] = []

    def _sf_handler(request: httpx.Request) -> httpx.Response:
        if request.method == "POST":
            import json as _json

            sf_seen.append(_json.loads(request.content.decode("utf-8")))
            return httpx.Response(
                200,
                json={"images": [{"url": "https://sc-maas.oss-cn-shanghai.aliyuncs.com/sf/out.png"}]},
            )
        return httpx.Response(200, content=_TINY_PNG, headers={"content-type": "image/png"})

    orig_async_client = httpx.AsyncClient

    def _make_mock_client(handler):
        def _factory(*args, **kwargs):
            kwargs.pop("transport", None)
            return orig_async_client(*args, transport=httpx.MockTransport(handler), **kwargs)

        return _factory

    monkeypatch.setattr(image_gen_service.httpx, "AsyncClient", _make_mock_client(_sf_handler))
    raw_sf, ext_sf = asyncio.run(
        image_gen_service.render_image_bytes(
            provider="openai",
            base_url="https://api.siliconflow.cn/v1",
            api_key="sk-sf-test",
            model_name="black-forest-labs/FLUX.1-schnell",
            prompt="anime night rain street",
            size="832x1216",
        )
    )
    assert raw_sf == _TINY_PNG and ext_sf == ".png"
    assert sf_seen and "image_size" in sf_seen[0]

    # 2. Google Imagen 原生直连走 :predict 且传 aspectRatio
    imagen_urls: list[str] = []

    def _imagen_handler(request: httpx.Request) -> httpx.Response:
        imagen_urls.append(str(request.url))
        assert ":predict" in str(request.url)
        return httpx.Response(
            200,
            json={"predictions": [{"bytesBase64Encoded": _TINY_PNG_B64, "mimeType": "image/png"}]},
        )

    monkeypatch.setattr(image_gen_service.httpx, "AsyncClient", _make_mock_client(_imagen_handler))
    raw_im, ext_im = asyncio.run(
        image_gen_service.render_image_bytes(
            provider="chat_image",
            base_url="https://generativelanguage.googleapis.com/v1beta",
            api_key="AIza-test",
            model_name="imagen-3.0-generate-002",
            prompt="cinematic sunrise castle",
            size="832x1216",
        )
    )
    assert raw_im == _TINY_PNG and ext_im == ".png"
    assert imagen_urls and imagen_urls[0].endswith("/models/imagen-3.0-generate-002:predict")

    # 3. /images/edits 返回 403 端点未开放 -> 自动平滑回退 /images/generations；
    #    且 /images/generations 首次因未知参数 `n` 报 400 -> 自动降级去掉 `n` 成功出图
    oai_calls: list[tuple[str, dict]] = []

    def _edits_fallback_handler(request: httpx.Request) -> httpx.Response:
        url_str = str(request.url)
        if url_str.endswith("/images/edits"):
            oai_calls.append(("edits", {}))
            return httpx.Response(403, json={"error": {"message": "endpoint /images/edits is not allowed"}})
        import json as _json

        body = _json.loads(request.content.decode("utf-8"))
        oai_calls.append(("generations", body))
        if "n" in body:
            return httpx.Response(400, json={"error": {"message": "Unknown parameter: 'n'"}})
        return httpx.Response(200, json={"data": [{"b64_json": _TINY_PNG_B64}]})

    monkeypatch.setattr(image_gen_service.httpx, "AsyncClient", _make_mock_client(_edits_fallback_handler))
    raw_fb, ext_fb = asyncio.run(
        image_gen_service.render_image_bytes(
            provider="openai",
            base_url="https://relay.example.com/v1",
            api_key="sk-relay",
            model_name="gpt-image-1",
            prompt="moonlit balcony",
            size="832x1216",
            reference_image=(_TINY_PNG, "image/png"),
        )
    )
    assert raw_fb == _TINY_PNG and ext_fb == ".png"
    assert oai_calls[0][0] == "edits"
    assert any(kind == "generations" and "n" not in payload for kind, payload in oai_calls)

    # 4. 上游返回的 remote_url 实际给出 HTML 错误页（HTTP 200）时必须报错拒绝落盘裂图
    def _html_fake_img_handler(request: httpx.Request) -> httpx.Response:
        if request.method == "POST":
            return httpx.Response(200, json={"data": [{"url": "https://cdn.example.com/expired.png"}]})
        return httpx.Response(
            200,
            content=b"<!DOCTYPE html><html><body>403 Expired Link</body></html>",
            headers={"content-type": "text/html"},
        )

    monkeypatch.setattr(image_gen_service.httpx, "AsyncClient", _make_mock_client(_html_fake_img_handler))
    with pytest.raises(RuntimeError, match="并非有效图片文件"):
        asyncio.run(
            image_gen_service.render_image_bytes(
                provider="openai",
                base_url="https://relay.example.com/v1",
                api_key="sk-relay",
                model_name="dall-e-3",
                prompt="test html rejection",
                size="1024x1024",
            )
        )


def test_compose_story_image_prompt_passes_usage_and_on_payload_to_oauth_plan(monkeypatch):
    """验证本机/服务端 ChatGPT OAuth 订阅用户在 Stage 1 写词时传入完整 4 个必填参数，不再静默 TypeError。"""
    called_args: dict = {}

    async def _fake_stream(plan, messages, usage, on_payload, *, sampling=None):
        called_args["plan"] = plan
        called_args["messages"] = messages
        called_args["usage"] = usage
        called_args["on_payload"] = on_payload
        called_args["sampling"] = sampling
        yield "cinematic medium shot, silver-haired girl standing under warm lantern light on a rainy street"

    monkeypatch.setattr(image_gen_service.chatgpt_plan, "for_user", lambda _u: SimpleNamespace(model="gpt-5.4"))
    monkeypatch.setattr(image_gen_service.chatgpt_plan, "stream", _fake_stream)
    monkeypatch.setattr(image_gen_service.gemini_plan, "for_user", lambda _u: None)

    fake_user = SimpleNamespace(
        id="u_test",
        image_gen_config_json="{}",
        llm_channel_mode="chatgpt_plan",
        official_model_id="",
        custom_llm_base_url="",
        custom_llm_api_key="",
        custom_llm_model="",
    )
    with SessionLocal() as db:
        out = asyncio.run(
            image_gen_service.compose_story_image_prompt(
                db=db,
                user=fake_user,
                character=None,
                scene_excerpt="雨夜的街角，她撑着透明伞回头朝我微笑，路灯洒下暖橘色光晕。",
            )
        )
    assert out["source"] == "llm:gpt-5.4"
    assert isinstance(called_args.get("usage"), dict)
    assert called_args.get("on_payload") is None
    assert "lantern light" in out["prompt"]


def test_image_gen_daily_spend_limit_returns_403_not_500():
    """验证官方生图触发单用户每日消费上限时返回友好 HTTP 403，而非未捕获 ValueError 导致 500。"""
    with TestClient(app) as client:
        headers, user_id = _register_user(client, "imglimit")
        om_id = f"oim_{uuid.uuid4().hex[:8]}"
        with SessionLocal() as db:
            u = db.get(User, user_id)
            assert u is not None
            u.wallet_balance = 100.0
            u.daily_spend_limit = 0.05
            db.add(
                OfficialImageModel(
                    id=om_id,
                    display_name="限额测试画师",
                    provider="openai",
                    base_url="https://api.example.com/v1",
                    api_key="sk-test-official",
                    model_name="gpt-image-1",
                    price_per_image=0.20,
                    is_enabled=True,
                )
            )
            db.commit()

        try:
            resp = client.post(
                "/api/image-gen/generate",
                headers=headers,
                json={
                    "prompt": "anime girl by the seaside at sunset",
                    "channelMode": "official",
                    "officialImageModelId": om_id,
                },
            )
            assert resp.status_code == 403, resp.text
            assert "每日上限" in resp.json().get("detail", "")
        finally:
            with SessionLocal() as db:
                oim = db.get(OfficialImageModel, om_id)
                if oim is not None:
                    db.delete(oim)
                    db.commit()


def test_plugin_thinking_tags_official_fallback_and_sandbox_compat(monkeypatch):
    """覆盖插件全链路修复：多思考标签清洗、官方模型空 ID 自动回退、宽容字符串参数、HTML 伪装拦截、URL 安装去重与新虚拟模块。"""
    # 1. 多思考标签清洗（think / thinking / thought / reasoning）
    assert plugin_routes._strip_thinking_tags('<thinking>plan...</thinking>{"ok":true}') == '{"ok":true}'
    assert plugin_routes._strip_thinking_tags('<thought>step 1</thought>\n{"a":1}') == '{"a":1}'
    assert plugin_routes._strip_thinking_tags('<reasoning>internal</reasoning>正文回答') == "正文回答"
    assert plugin_routes._strip_thinking_tags('前缀正文<thinking>未闭合思考') == "前缀正文"

    with TestClient(app) as client:
        headers, user_id = _register_user(client, "plgcompat")

        # 2. 官方模式且 official_model_id 为空时，_resolve_sandbox_main_connection 应自动回退首个已启用官方模型
        om_id = f"om_{uuid.uuid4().hex[:8]}"
        with SessionLocal() as db:
            u = db.get(User, user_id)
            assert u is not None
            u.llm_channel_mode = "official"
            u.official_model_id = ""
            u.custom_llm_api_key = ""
            db.add(
                OfficialModel(
                    id=om_id,
                    display_name="沙盒默认回退官方模型",
                    base_url="https://api.example.com/v1",
                    api_key="sk-official-sandbox",
                    model_name="gpt-4o-mini",
                    is_enabled=True,
                    sort_order=1,
                )
            )
            db.commit()
            channel, label, snap = plugin_routes._resolve_sandbox_main_connection(db, u)
            assert channel == "official"
            assert snap is not None and snap.has_api_key
            assert label

        try:
            # 3. 安装单文件 JS 插件并验证：沙盒宿主页含 /csrf-token & tokenizers 拦截 & runtime_error 监控，
            #    且新增虚拟模块 /scripts/tokenizers.js 与 /lib/marked.min.js 返回 200 JS
            sample_js = b"console.log('moyu compat test plugin');"
            up = client.post(
                "/api/plugins/install-file",
                headers=headers,
                files={"file": ("compat_demo.js", sample_js, "application/javascript")},
            )
            assert up.status_code == 200, up.text
            plg = up.json()["plugin"]
            pid = plg["id"]
            stoken = plg["sandboxUrl"].split("stoken=")[1].split("&")[0]

            host_resp = client.get(f"/api/plugins/sandbox/{pid}/host.html?stoken={stoken}")
            assert host_resp.status_code == 200
            assert "/csrf-token" in host_resp.text
            assert "tokenizers" in host_resp.text
            assert "runtime_error" in host_resp.text

            tok_js = client.get(f"/api/plugins/sandbox/{pid}/scripts/tokenizers.js?stoken={stoken}")
            assert tok_js.status_code == 200
            assert "getTokenCountAsync" in tok_js.text

            marked_js = client.get(f"/api/plugins/sandbox/{pid}/lib/marked.min.js?stoken={stoken}")
            assert marked_js.status_code == 200
            assert "export const parse" in marked_js.text

            # 4. sandbox_generate_raw 宽容字符串数值（如 temperature="0.6", maxTokens=""）且剥离 <thinking>
            async def _fake_stream_llm(**kwargs):
                yield "<thinking>reasoning...</thinking>"
                yield '{"scene":"ok"}'

            monkeypatch.setattr(plugin_routes, "stream_llm_completion", _fake_stream_llm)
            with SessionLocal() as db:
                u = db.get(User, user_id)
                assert u is not None
                u.wallet_balance = 50.0
                db.commit()

            gen_resp = client.post(
                f"/api/plugins/sandbox/{pid}/generate-raw?stoken={stoken}",
                json={
                    "prompt": "输出 JSON",
                    "temperature": "0.6",
                    "maxTokens": "",
                    "topP": "0.9",
                },
            )
            assert gen_resp.status_code == 200, gen_resp.text
            assert gen_resp.json()["content"] == '{"scene":"ok"}'

            # 5. install-url 同用户重复 URL 安装去重，不再堆叠 2 条插件记录
            fake_js_bytes = b"window.__DUP_TEST__ = 1;\n"

            async def _fake_fetch(_url: str):
                return fake_js_bytes, "js", "https://example.com/dup_demo.js", ""

            monkeypatch.setattr(plugin_routes, "_fetch_remote_plugin_bytes", _fake_fetch)
            r1 = client.post(
                "/api/plugins/install-url",
                headers=headers,
                json={"url": "https://example.com/dup_demo.js"},
            )
            assert r1.status_code == 200, r1.text
            r2 = client.post(
                "/api/plugins/install-url",
                headers=headers,
                json={"url": "https://example.com/dup_demo.js"},
            )
            assert r2.status_code == 200, r2.text
            assert r2.json()["plugin"]["id"] == r1.json()["plugin"]["id"]
            assert r2.json().get("alreadyInstalled") is True

            with SessionLocal() as db:
                same_rows = db.scalars(
                    select(UserPlugin).where(
                        UserPlugin.user_id == user_id,
                        UserPlugin.source_url == "https://example.com/dup_demo.js",
                    )
                ).all()
                assert len(same_rows) == 1
        finally:
            with SessionLocal() as db:
                om = db.get(OfficialModel, om_id)
                if om is not None:
                    db.delete(om)
                    db.commit()


def test_fetch_remote_plugin_rejects_html_disguised_as_js(monkeypatch):
    """验证远程安装 .js 链接实际返回 HTML 登录页/404 页面时会被嗅探拦截，不会把 HTML 当 JS 装进沙盒。"""
    from app.engine import plugin_engine

    monkeypatch.setattr(plugin_routes, "validate_public_https_url", lambda u: u)
    monkeypatch.setattr(plugin_engine, "validate_public_https_url", lambda u: u)

    def _html_handler(request: httpx.Request) -> httpx.Response:
        return httpx.Response(
            200,
            content=b"<!DOCTYPE html><html><head><title>Sign in</title></head><body>login</body></html>",
            headers={"content-type": "text/html; charset=utf-8"},
        )

    orig_async_client = httpx.AsyncClient

    def _mock_client(*args, **kwargs):
        kwargs.pop("transport", None)
        return orig_async_client(*args, transport=httpx.MockTransport(_html_handler), **kwargs)

    monkeypatch.setattr(plugin_routes.httpx, "AsyncClient", _mock_client)
    from fastapi import HTTPException

    with pytest.raises(HTTPException) as exc_info:
        asyncio.run(plugin_routes._fetch_remote_plugin_bytes("https://example.com/fake_script.js"))
    assert exc_info.value.status_code == 502
    assert "HTML 网页" in str(exc_info.value.detail)
