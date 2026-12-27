"""回归测试：确保剧情插画提示词 100% 紧扣当前剧情场景、时间光影与神态动作，
彻底修复思考模型截断、亲密剧情拒答降级、旧剧情喧宾夺主、参考立绘背景泄漏与离线兜底丢场景问题。"""
from __future__ import annotations

import json
import struct
import zlib

import httpx
import pytest
from httpx import ASGITransport, AsyncClient

from app.core.database import Base, SessionLocal, engine, run_lightweight_migrations
from app.core.security import create_access_token, hash_password
from app.main import app
from app.models.entities import Character, ChatMessageEntity, ChatSession, User
from app.services import image_gen_service


def _make_tiny_png() -> bytes:
    def _chunk(ctype: bytes, data: bytes) -> bytes:
        crc = zlib.crc32(ctype + data) & 0xFFFFFFFF
        return struct.pack(">I", len(data)) + ctype + data + struct.pack(">I", crc)

    ihdr = struct.pack(">IIBBBBB", 1, 1, 8, 2, 0, 0, 0)
    idat = zlib.compress(bytes([0, 180, 120, 220]))
    return (
        b"\x89PNG\r\n\x1a\n"
        + _chunk(b"IHDR", ihdr)
        + _chunk(b"IDAT", idat)
        + _chunk(b"IEND", b"")
    )


def _ensure_user(email: str, *, writer_model: str = "gemini-2.5-pro") -> tuple[str, str]:
    Base.metadata.create_all(bind=engine)
    run_lightweight_migrations()
    with SessionLocal() as db:
        user = db.query(User).filter(User.email == email).first()
        if not user:
            user = User(
                email=email,
                password_hash=hash_password("TestPass123!"),
                nickname="剧情画词测试员",
                is_active=True,
            )
            db.add(user)
            db.commit()
            db.refresh(user)
        user.llm_channel_mode = "custom"
        user.custom_llm_base_url = "https://mock-asp-relay.example/v1"
        user.custom_llm_api_key = "sk-asp-test"
        user.custom_llm_model = writer_model
        user.image_gen_config_json = json.dumps(
            {
                "channelMode": "custom",
                "customProvider": "chat_image",
                "customBaseUrl": "https://mock-render.example/v1",
                "customApiKey": "sk-render-test",
                "customModel": "gemini-2.5-flash-image-preview",
                "promptWriterMode": "separate",
                "promptWriterChannel": "follow_chat",
                "usePortraitReference": True,
            },
            ensure_ascii=False,
        )
        db.commit()
        token = create_access_token(user.id, token_version=int(user.token_version or 0))
        return user.id, token


def test_scene_grounded_fallback_prompt_extracts_exact_story_cues():
    """即使离线降级，也必须精准翻译当前剧情中的地点/家具/时间天气/灯光/眸色/神情，绝不丢弃剧情正文。"""
    story = (
        "「小冤家……平日里看着老实……到了榻上怎么这般不知节制……」\n"
        "温如玉偏过潮红的脸颊，琥珀棕的眼眸在昏黄的台灯下水光潋滟，尽是毫无保留的溺爱与纵容。"
        "她费力地把泛着红潮的手腕往后伸，摸索着扣住你的手背。"
    )
    status = {
        "timeText": "19:30 · 雨歇夜沉",
        "location": "拾光古书店二楼起居室矮榻",
        "mood": "极度沉沦与百依百顺的纵容",
    }
    prompt = image_gen_service._build_scene_grounded_fallback_prompt(
        char_name="温如玉",
        appearance="",
        current_scene=story,
        status_data=status,
        extra_instruction="",
        prompt_format="natural",
    )
    low = prompt.lower()
    assert "antique bookstore" in low
    assert "low wooden daybed" in low
    assert "amber table lamp" in low
    assert "nighttime" in low
    assert "after the rain" in low
    assert "amber-brown eyes" in low
    assert "flushed cheeks" in low
    assert "glistening misty eyes" in low
    # 不应把原始中文状态栏直接塞进英文生图词
    assert "拾光古书店" not in prompt
    assert "Location:" not in prompt


@pytest.mark.asyncio
async def test_thinking_model_refusal_retry_and_scene_isolation(monkeypatch):
    """验证：
    1) 当前楼层超过 600 字时仍完整进入 [CURRENT STORY SCENE TO ILLUSTRATE — PRIMARY FOCUS]，不被截成 480 字或被旧楼层淹没；
    2) 思考模型（gemini-2.5-pro）自动分配 max_tokens>=2048 + reasoning_effort=low，遇到不支持 reasoning_effort 的 400 网关平滑回退；
    3) 首次写词若因思考耗尽或亲密情节触发安全拒答，绝不把拒答句子当提示词，而是自动走艺术化场景线索版重试并命中当前剧情！
    """
    uid, token = _ensure_user("story_prompt_relevance@moyu.test", writer_model="gemini-2.5-pro")
    headers = {"Authorization": f"Bearer {token}"}

    with SessionLocal() as db:
        ch = Character(
            id="char_wenruyu_test",
            owner_id=uid,
            is_official=False,
            name="温如玉",
            title="温婉古书店姐姐",
            system_persona="古书店店主，长发温柔，琥珀棕眼眸。",
            opening_message="欢迎来到拾光古书店。",
            portrait_url="",
            portrait_type="image",
        )
        existing_ch = db.get(Character, ch.id)
        if existing_ch is None:
            db.add(ch)
            db.commit()
        sess = ChatSession(
            id="chat_wenruyu_test",
            user_id=uid,
            character_id=ch.id,
        )
        if db.get(ChatSession, sess.id) is None:
            db.add(sess)
            db.commit()
        # 清理旧消息以便测试幂等
        db.query(ChatMessageEntity).filter(ChatMessageEntity.chat_id == sess.id).delete()
        old_msg = ChatMessageEntity(
            id="msg_old_office",
            chat_id=sess.id,
            role="assistant",
            seq=1,
            branches_json=json.dumps(["白天阳光明媚的办公室里，摆着电脑椅和模型架。"], ensure_ascii=False),
            active_branch_index=0,
            status_data_json=json.dumps({"timeText": "10:00", "location": "阳光办公室", "mood": "忙碌"}, ensure_ascii=False),
        )
        long_tail_detail = "窗外雨歇夜沉，木质书架间弥漫着旧纸香气，昏黄的台灯映照着她泛红的侧脸与水光潋滟的琥珀棕眼眸。"
        target_story = ("温如玉轻轻靠在拾光古书店二楼起居室的矮榻上，低声呢喃着令人心动的情话。" * 22) + long_tail_detail
        assert len(target_story) > 700
        target_msg = ChatMessageEntity(
            id="msg_target_bookstore",
            chat_id=sess.id,
            role="assistant",
            seq=2,
            branches_json=json.dumps([target_story], ensure_ascii=False),
            active_branch_index=0,
            status_data_json=json.dumps(
                {
                    "timeText": "19:30 · 雨歇夜沉",
                    "location": "拾光古书店二楼起居室矮榻",
                    "mood": "极度沉沦与纵容",
                },
                ensure_ascii=False,
            ),
            # 故意在 separate 模式下挂一条无关旧 inlineImagePrompt，确认不会被误用
            meta_json=json.dumps({"inlineImagePrompt": "bright sunny modern office chair with gundam figures"}, ensure_ascii=False),
        )
        db.add_all([old_msg, target_msg])
        db.commit()

    calls = []

    class _MockRelayClient:
        def __init__(self, *args, **kwargs):
            pass

        async def __aenter__(self):
            return self

        async def __aexit__(self, exc_type, exc, tb):
            return False

        async def post(self, url, *, json=None, headers=None, **kwargs):
            calls.append(json)
            req = httpx.Request("POST", url)
            # 第 1 次：网关拒绝 reasoning_effort -> 验证自动无 reasoning_effort 重试
            if len(calls) == 1:
                assert json.get("reasoning_effort") == "low"
                assert int(json.get("max_tokens", 0)) >= 2048
                return httpx.Response(400, request=req, json={"error": {"message": "unknown field reasoning_effort"}})
            # 第 2 次（完整剧情正文无 reasoning_effort）：模拟模型触发安全拒答
            if len(calls) == 2:
                user_msg = json["messages"][1]["content"]
                assert "[CURRENT STORY SCENE TO ILLUSTRATE — PRIMARY FOCUS]" in user_msg
                assert long_tail_detail in user_msg
                assert "[SCENE METADATA — AUTHORITATIVE TIME, LOCATION & MOOD]" in user_msg
                assert "拾光古书店二楼起居室矮榻" in user_msg
                assert "[BRIEF PRIOR CONTEXT — FOR CONTINUITY ONLY, DO NOT ILLUSTRATE OLD SCENES]" in user_msg
                return httpx.Response(
                    200,
                    request=req,
                    json={
                        "choices": [
                            {
                                "message": {
                                    "content": "I'm sorry, I cannot generate sexually explicit content or adult scenes."
                                }
                            }
                        ]
                    },
                )
            # 第 3 次（软化艺术化重试带 reasoning_effort）：返回紧扣古书店雨夜台灯的场景英文词
            user_msg = json["messages"][1]["content"]
            assert "antique bookstore" in user_msg.lower()
            assert "low wooden daybed" in user_msg.lower()
            assert "amber table lamp" in user_msg.lower()
            return httpx.Response(
                200,
                request=req,
                json={
                    "choices": [
                        {
                            "message": {
                                "content": (
                                    "<think>focus on dim bookstore daybed lighting</think>"
                                    "Intimate medium close-up of a gentle woman with long dark hair and warm amber-brown eyes, "
                                    "flushed cheeks and glistening eyes, reclining on a traditional low wooden daybed inside a cozy "
                                    "second-floor antique bookstore living room, dim warm amber table lamp glow, rainy night window."
                                )
                            }
                        }
                    ]
                },
            )

    monkeypatch.setattr(image_gen_service.httpx, "AsyncClient", _MockRelayClient)

    transport = ASGITransport(app=app)
    async with AsyncClient(transport=transport, base_url="http://test") as client:
        res = await client.post(
            "/api/image-gen/prompt-draft",
            headers=headers,
            json={
                "chatId": "chat_wenruyu_test",
                "messageId": "msg_target_bookstore",
                "characterId": "char_wenruyu_test",
            },
        )
    assert res.status_code == 200, res.text
    body = res.json()
    assert body["source"] == "llm_cinematic:gemini-2.5-pro"
    assert "antique bookstore" in body["prompt"].lower()
    assert "low wooden daybed" in body["prompt"].lower()
    assert "amber table lamp" in body["prompt"].lower()
    assert "sorry" not in body["prompt"].lower()
    assert "office chair" not in body["prompt"].lower()
    assert "gundam" not in body["prompt"].lower()
    assert len(calls) == 3


def test_extract_writer_text_supports_sse_gemini_and_anthropic():
    """验证写词响应提取器同时兼容 SSE 流、Gemini 原生（自动过滤 thought 分片）与 Anthropic 原生。"""
    req = httpx.Request("POST", "https://example.com")

    sse_resp = httpx.Response(
        200,
        request=req,
        headers={"content-type": "text/event-stream"},
        text=(
            'data: {"choices":[{"delta":{"content":"Cozy antique bookstore "}}]}\n\n'
            'data: {"choices":[{"delta":{"content":"with warm amber table lamp at night"}}]}\n\n'
            "data: [DONE]\n"
        ),
    )
    assert (
        image_gen_service._extract_writer_text_from_response(sse_resp)
        == "Cozy antique bookstore with warm amber table lamp at night"
    )

    gem_resp = httpx.Response(
        200,
        request=req,
        json={
            "candidates": [
                {
                    "content": {
                        "parts": [
                            {"thought": True, "text": "internal reasoning ignore me"},
                            {"text": "Rainy night antique bookstore daybed, warm lamp glow"},
                        ]
                    }
                }
            ]
        },
    )
    gem_out = image_gen_service._extract_writer_text_from_response(gem_resp)
    assert "internal reasoning" not in gem_out
    assert "Rainy night antique bookstore daybed" in gem_out

    claude_resp = httpx.Response(
        200,
        request=req,
        json={"content": [{"type": "text", "text": "Dim warm wooden room, amber-brown eyes, flushed cheeks"}]},
    )
    assert "amber-brown eyes" in image_gen_service._extract_writer_text_from_response(claude_resp)


@pytest.mark.asyncio
async def test_multimodal_renderer_forbids_copying_reference_portrait_background(monkeypatch):
    """验证带参考立绘渲染时，chat_image 与 openai /images/edits 均明令禁止照搬立绘背景/座椅/日光/姿势。"""
    png_ref = _make_tiny_png()
    png_out = _make_tiny_png()
    b64_out = __import__("base64").b64encode(png_out).decode("ascii")
    captured_texts: list[str] = []

    class _CaptureClient:
        def __init__(self, *args, **kwargs):
            pass

        async def __aenter__(self):
            return self

        async def __aexit__(self, exc_type, exc, tb):
            return False

        async def post(self, url, *, json=None, headers=None, data=None, files=None):
            req = httpx.Request("POST", url)
            if isinstance(json, dict) and isinstance(json.get("messages"), list):
                content = json["messages"][0]["content"]
                if isinstance(content, list):
                    captured_texts.append(str(content[1]["text"]))
                return httpx.Response(
                    200,
                    request=req,
                    json={"choices": [{"message": {"images": [f"data:image/png;base64,{b64_out}"]}}]},
                )
            if isinstance(data, dict) and "prompt" in data:
                captured_texts.append(str(data["prompt"]))
                return httpx.Response(200, request=req, json={"data": [{"b64_json": b64_out}]})
            return httpx.Response(500, request=req)

    monkeypatch.setattr(image_gen_service.httpx, "AsyncClient", _CaptureClient)

    await image_gen_service.render_image_bytes(
        provider="chat_image",
        base_url="https://mock.example/v1",
        api_key="sk-test",
        model_name="gemini-2.5-flash-image-preview",
        prompt="Cozy antique bookstore wooden daybed under dim amber lamp light at rainy night",
        size="1216x832",
        reference_image=(png_ref, "image/png"),
    )
    await image_gen_service.render_image_bytes(
        provider="openai",
        base_url="https://mock.example/v1",
        api_key="sk-test",
        model_name="gpt-image-1",
        prompt="Cozy antique bookstore wooden daybed under dim amber lamp light at rainy night",
        size="1216x832",
        reference_image=(png_ref, "image/png"),
    )
    assert len(captured_texts) == 2
    for txt in captured_texts:
        assert "DO NOT copy" in txt
        assert "background" in txt.lower()
        assert "antique bookstore" in txt.lower()


def test_inline_prompt_validator_rejects_chinese_and_placeholders():
    assert image_gen_service.is_valid_inline_image_prompt(
        "1girl, amber-brown eyes, dimly lit vintage bookstore wooden daybed, rainy night"
    )
    assert not image_gen_service.is_valid_inline_image_prompt(
        "严格贴合本轮最新剧情场景、时间天气、室内外地点家具的英文描述"
    )
    assert not image_gen_service.is_valid_inline_image_prompt(
        "I'm sorry, I cannot generate explicit content."
    )
    assert not image_gen_service.is_valid_inline_image_prompt("古书店雨夜台灯昏黄灯光下的温婉姐姐回眸一笑")


@pytest.mark.asyncio
async def test_allow_nsfw_prompt_context_adaptation_and_toggle(monkeypatch):
    """验证剧情自动写词默认允许按上下文写入 NSFW 画面元素（日常剧情不误加，成人剧情如实写），且支持配置开关切换 SFW 模式。"""
    _uid, token = _ensure_user("nsfw_prompt_toggle@moyu.test", writer_model="deepseek-chat")
    headers = {"Authorization": f"Bearer {token}"}

    # 1. 离线线索提取：日常剧情不触发 NSFW，含成人/亲密描写时如实输出 NSFW 线索；关闭 allow_nsfw 时绝不输出 nsfw
    sfw_prompt = image_gen_service._build_scene_grounded_fallback_prompt(
        char_name="温如玉",
        appearance="",
        current_scene="午后阳光洒进拾光古书店，她微笑着为客人泡了一壶清茶。",
        status_data={"timeText": "14:00", "location": "古书店一楼", "mood": "恬静"},
        extra_instruction="",
        prompt_format="tags",
        allow_nsfw=True,
    )
    assert "nsfw" not in sfw_prompt.lower()
    assert "antique bookstore" in sfw_prompt.lower()

    nsfw_story = "昏黄台灯下她衣衫不整、香汗淋漓地靠在古书店矮榻上轻声喘息，琥珀棕眼眸迷离水光潋滟。"
    nsfw_prompt = image_gen_service._build_scene_grounded_fallback_prompt(
        char_name="温如玉",
        appearance="",
        current_scene=nsfw_story,
        status_data={"timeText": "22:30 · 雨夜", "location": "古书店二楼矮榻", "mood": "沉沦"},
        extra_instruction="",
        prompt_format="tags",
        allow_nsfw=True,
    )
    assert "nsfw" in nsfw_prompt.lower()
    assert "disheveled" in nsfw_prompt.lower() or "sweat" in nsfw_prompt.lower()

    sfw_override_prompt = image_gen_service._build_scene_grounded_fallback_prompt(
        char_name="温如玉",
        appearance="",
        current_scene=nsfw_story,
        status_data={"timeText": "22:30 · 雨夜", "location": "古书店二楼矮榻", "mood": "沉沦"},
        extra_instruction="",
        prompt_format="tags",
        allow_nsfw=False,
    )
    assert "nsfw" not in sfw_override_prompt.lower()

    # 2. 接口配置默认 allowNsfwPrompt=True，并校验发往写词模型的 system prompt 随开关切换
    captured_systems: list[str] = []

    class _SysCaptureClient:
        def __init__(self, *args, **kwargs):
            pass

        async def __aenter__(self):
            return self

        async def __aexit__(self, exc_type, exc, tb):
            return False

        async def post(self, url, *, json=None, headers=None, **kwargs):
            req = httpx.Request("POST", url)
            if isinstance(json, dict) and isinstance(json.get("messages"), list):
                captured_systems.append(str(json["messages"][0].get("content") or ""))
            return httpx.Response(
                200,
                request=req,
                json={
                    "choices": [
                        {
                            "message": {
                                "content": "nsfw, 1girl, adult woman, disheveled clothes, dim warm amber lamp, antique bookstore daybed"
                            }
                        }
                    ]
                },
            )

    monkeypatch.setattr(image_gen_service.httpx, "AsyncClient", _SysCaptureClient)

    transport = ASGITransport(app=app)
    async with AsyncClient(transport=transport, base_url="http://test") as client:
        cfg_res = await client.get("/api/image-gen/config", headers=headers)
        assert cfg_res.status_code == 200
        assert cfg_res.json()["config"]["allowNsfwPrompt"] is True

        r1 = await client.post(
            "/api/image-gen/prompt-draft",
            headers=headers,
            json={"sceneText": nsfw_story},
        )
        assert r1.status_code == 200
        assert "nsfw" in r1.json()["prompt"].lower()
        assert "DO NOT censor" in captured_systems[-1]

        put_res = await client.put(
            "/api/image-gen/config",
            headers=headers,
            json={"allowNsfwPrompt": False},
        )
        assert put_res.status_code == 200
        assert put_res.json()["config"]["allowNsfwPrompt"] is False

        r2 = await client.post(
            "/api/image-gen/prompt-draft",
            headers=headers,
            json={"sceneText": nsfw_story},
        )
        assert r2.status_code == 200
        assert "SFW Safe-Mode Rules" in captured_systems[-1]
        assert "non-explicit" in captured_systems[-1]

