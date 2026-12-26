import base64
import json
import uuid

import pytest
from httpx import ASGITransport, AsyncClient

from app.core.database import Base, SessionLocal, engine, run_lightweight_migrations
from app.core.security import create_access_token, hash_password
from app.main import app
from app.models.entities import Character, ChatSession, User
from app.services import tts_service
from app.services.seed_data import seed_defaults_if_empty


def _ensure_user_and_custom_char(email: str) -> tuple[str, str, str]:
    Base.metadata.create_all(bind=engine)
    run_lightweight_migrations()
    with SessionLocal() as db:
        seed_defaults_if_empty(db)
        user = db.query(User).filter(User.email == email).first()
        if not user:
            user = User(
                email=email,
                password_hash=hash_password("TestPass123!"),
                nickname="沉沦测试旅人",
                is_active=True,
            )
            db.add(user)
            db.commit()
            db.refresh(user)
        char = Character(
            owner_id=user.id,
            is_official=False,
            name="沉沦色欲的皇帝",
            title="外部音色测试角色",
            tagline="验证 Breeze 自定义音色不回退系统默认声",
            system_persona="深沉威严的帝王。",
            opening_message="「退下吧。」",
            initial_location="寝殿",
            initial_affinity=60,
            enable_status_bar=True,
        )
        db.add(char)
        db.commit()
        db.refresh(char)
        token = create_access_token(user.id, token_version=int(user.token_version or 0))
        return user.id, token, char.id


@pytest.mark.asyncio
async def test_breeze_custom_voice_id_passes_voice_and_voice_id_and_never_poisons_cache(monkeypatch):
    """验证 [Breeze]breeze-tts-2.6 + voc_rn489h83rcvs：
    1) 请求携带 User-Agent、voice 与 voice_id，且不会对非 gpt-4o-mini-tts 模型盲传 instructions；
    2) 上游暂时失败降级 Edge-TTS 时，透传详细 fallbackNotice，且绝不把 Edge 音频写入主引擎缓存；
    3) 上游恢复后再次合成命中真实云端音色而非被污染的系统默认声；
    4) 含旅人台词时不会传 OpenAI 内置名 'ash' 导致整段崩坏回退。
    """
    uid, token, char_id = _ensure_user_and_custom_char(f"breeze_tts_{uuid.uuid4().hex[:8]}@moyu.test")
    headers = {"Authorization": f"Bearer {token}"}

    # 先模拟旧会话遗留过空的 voice_override_json，确认保存角色声线时会自动清理防止覆盖
    with SessionLocal() as db:
        db.add(
            ChatSession(
                user_id=uid,
                character_id=char_id,
                voice_override_json=json.dumps({"voicePresetId": "sakura_genki", "customVoiceId": ""}),
            )
        )
        db.commit()

    posted_requests = []
    fail_upstream = {"enabled": True}

    class _FakeResp:
        def __init__(self, status_code: int, content: bytes = b"", text: str = "", content_type: str = "audio/mpeg"):
            self.status_code = status_code
            self.content = content
            self.text = text
            self.headers = {"content-type": content_type}

        def json(self):
            return json.loads(self.text or "{}")

    class _FakeHttpClient:
        async def post(self, url, headers=None, json=None, timeout=None):
            posted_requests.append({"url": url, "headers": dict(headers or {}), "body": dict(json or {})})
            if fail_upstream["enabled"]:
                return _FakeResp(503, text='{"error":"upstream temporarily overloaded"}', content_type="application/json")
            # 模拟中转严格拒绝额外字段（但只认 voice_id 或 voice 时验证双字段都发送）
            body = json or {}
            assert body.get("voice") == "voc_rn489h83rcvs"
            assert body.get("voice_id") == "voc_rn489h83rcvs"
            assert "instructions" not in body  # 未手写 actingStyle 时不向 Breeze 乱发 OpenAI instructions
            assert "Mozilla/5.0" in (headers or {}).get("User-Agent", "")
            return _FakeResp(200, content=b"ID3" + b"BREEZE_AUDIO_" * 30, content_type="audio/mpeg")

    edge_calls = []

    async def _fake_edge(script, preset, voice_cfg):
        edge_calls.append(preset.id)
        return b"ID3" + b"EDGE_DEFAULT_" * 30, "audio/mpeg"

    monkeypatch.setattr(tts_service, "get_shared_http_client", lambda: _FakeHttpClient())
    monkeypatch.setattr(tts_service, "_synthesize_edge_tts", _fake_edge)

    transport = ASGITransport(app=app)
    async with AsyncClient(transport=transport, base_url="http://test") as client:
        # 1. 保存个人配音模型 [Breeze]breeze-tts-2.6（刻意不带 /v1 后缀也应兼容）
        save_m = await client.post(
            "/api/tts/user-models/batch",
            headers=headers,
            json={
                "provider": "openai",
                "baseUrl": "https://relay.breeze.test/v1",
                "apiKey": "sk-breeze-relay-test",
                "fallbackToEdge": True,
                "models": [{"id": "[Breeze]breeze-tts-2.6", "label": "[Breeze]breeze-tts-2.6"}],
                "activateFirst": True,
            },
        )
        assert save_m.status_code == 200, save_m.text

        # 2. 保存角色外部自定义音色 voc_rn489h83rcvs
        bind_res = await client.put(
            f"/api/tts/character/{char_id}/voice",
            headers=headers,
            json={
                "voicePresetId": "sakura_genki",
                "customVoiceId": "voc_rn489h83rcvs",
                "actingStyle": "",
                "readMode": "dialogue_only",
                "speed": 1.0,
            },
        )
        assert bind_res.status_code == 200
        assert bind_res.json()["voiceConfig"]["customVoiceId"] == "voc_rn489h83rcvs"

        # 确认角色列表读回时旧 session override 已被清除，不会被空 customVoiceId 覆盖
        chars_res = await client.get("/api/characters", headers=headers)
        target_char = next(c for c in chars_res.json()["characters"] if c["id"] == char_id)
        assert target_char["voiceConfig"]["customVoiceId"] == "voc_rn489h83rcvs"

        nonce = uuid.uuid4().hex[:8]
        line_text = f"{{沉沦色欲的皇帝}} 「爱卿编号{nonce}，过来。」\n{{沉沦测试旅人}} 「臣在。」"

        # 3. 首次上游临时 503 -> 临时降级 Edge-TTS，返回明确 fallbackNotice（含模型/音色/错误原因）
        r_fail = await client.post(
            "/api/tts/synthesize",
            headers=headers,
            json={"text": line_text, "characterId": char_id, "mode": "dialogue_only"},
        )
        assert r_fail.status_code == 200
        d_fail = r_fail.json()
        assert d_fail["provider"] == "edge"
        assert d_fail["usedFallback"] is True
        assert "[Breeze]breeze-tts-2.6" in d_fail["fallbackNotice"]
        assert "voc_rn489h83rcvs" in d_fail["fallbackNotice"]
        assert "503" in d_fail["fallbackNotice"]
        assert len(edge_calls) == 2  # 角色段 + 旅人段

        # 4. 上游恢复正常 -> 再次请求同一句台词，绝对不能命中之前的 Edge 降级缓存！
        fail_upstream["enabled"] = False
        posted_requests.clear()
        r_ok = await client.post(
            "/api/tts/synthesize",
            headers=headers,
            json={"text": line_text, "characterId": char_id, "mode": "dialogue_only"},
        )
        assert r_ok.status_code == 200, r_ok.text
        d_ok = r_ok.json()
        assert d_ok["provider"] == "openai"
        assert d_ok["usedFallback"] is False
        assert d_ok["fallbackNotice"] == ""
        assert d_ok["resolvedVoiceId"] == "voc_rn489h83rcvs"
        assert d_ok["cached"] is False
        # 角色段与旅人段均传了 voc_rn489h83rcvs，而不是报错的 'ash'
        assert len(posted_requests) == 2
        assert all(p["body"]["voice"] == "voc_rn489h83rcvs" for p in posted_requests)

        # 验证音频内容确实是上游 Breeze 音频，而不是 Edge 音频
        audio_resp = await client.get(d_ok["audioUrl"])
        assert audio_resp.status_code == 200
        assert b"BREEZE_AUDIO_" in audio_resp.content


@pytest.mark.asyncio
async def test_breeze_direct_cloud_and_json_audio_wrapper_and_strict_openai_retry(monkeypatch):
    """验证：
    1) 严格 OpenAI 网关拒绝 voice_id 字段返回 422 时，自动重试标准精简 payload（仅 model/input/voice/response_format）；
    2) 直连 api.breeze.blue 自动走 /v1/text-to-speech/{voice_id}?output_format=mp3 + xi-api-key；
    3) 上游返回 JSON base64 包装音频时自动解包成功而不降级。
    """
    _, token, char_id = _ensure_user_and_custom_char(f"breeze_compat_{uuid.uuid4().hex[:8]}@moyu.test")
    headers = {"Authorization": f"Bearer {token}"}

    calls = []

    class _FakeResp:
        def __init__(self, status_code: int, content: bytes = b"", text: str = "", content_type: str = "audio/mpeg"):
            self.status_code = status_code
            self.content = content
            self.text = text
            self.headers = {"content-type": content_type}

        def json(self):
            return json.loads(self.text or "{}")

    class _StrictGatewayClient:
        async def post(self, url, headers=None, json=None, timeout=None):
            calls.append({"url": url, "headers": dict(headers or {}), "body": dict(json or {})})
            if "api.breeze.blue" in url:
                assert "/v1/text-to-speech/voc_rn489h83rcvs" in url
                assert (headers or {}).get("xi-api-key") == "brz-direct-key"
                return _FakeResp(200, content=b"ID3" + b"DIRECT_BREEZE_" * 25, content_type="audio/mpeg")
            if "voice_id" in (json or {}):
                return _FakeResp(422, text='{"error":"unknown field voice_id"}', content_type="application/json")
            # 二次精简重试返回 JSON base64 包装的音频
            b64_audio = base64.b64encode(b"ID3" + b"JSON_WRAPPED_MP3_" * 20).decode("ascii")
            return _FakeResp(
                200,
                text=json_dumps({"data": {"audio": b64_audio}}),
                content_type="application/json",
            )

    json_dumps = json.dumps
    monkeypatch.setattr(tts_service, "get_shared_http_client", lambda: _StrictGatewayClient())

    transport = ASGITransport(app=app)
    async with AsyncClient(transport=transport, base_url="http://test") as client:
        # 场景 A：严格 OpenAI 网关拒绝 voice_id，自动回退精简体并解包 JSON Base64 音频
        await client.post(
            "/api/tts/user-models/batch",
            headers=headers,
            json={
                "provider": "openai",
                "baseUrl": "https://strict-openai.test/v1",
                "apiKey": "sk-strict-key",
                "fallbackToEdge": False,
                "models": [{"id": "[Breeze]breeze-tts-2.6"}],
                "activateFirst": True,
            },
        )
        r1 = await client.post(
            "/api/tts/audition",
            headers=headers,
            json={
                "voicePresetId": "sakura_genki",
                "customVoiceId": "voc_rn489h83rcvs",
                "sampleText": f"「测试严格中转重试 {uuid.uuid4().hex[:6]}」",
            },
        )
        assert r1.status_code == 200, r1.text
        assert r1.json()["provider"] == "openai"
        assert r1.json()["usedFallback"] is False
        assert len(calls) == 2
        assert "voice_id" in calls[0]["body"]
        assert "voice_id" not in calls[1]["body"]
        assert calls[1]["body"]["voice"] == "voc_rn489h83rcvs"

        # 场景 B：直连 BreezeBlue Cloud (`https://api.breeze.blue/v1`)
        calls.clear()
        await client.post(
            "/api/tts/user-models/batch",
            headers=headers,
            json={
                "provider": "openai",
                "baseUrl": "https://api.breeze.blue/v1",
                "apiKey": "brz-direct-key",
                "fallbackToEdge": False,
                "models": [{"id": "breeze-tts-2.6"}],
                "activateFirst": True,
            },
        )
        r2 = await client.post(
            "/api/tts/audition",
            headers=headers,
            json={
                "voicePresetId": "sakura_genki",
                "customVoiceId": "voc_rn489h83rcvs",
                "sampleText": f"「测试直连 Breeze 云端 {uuid.uuid4().hex[:6]}」",
            },
        )
        assert r2.status_code == 200, r2.text
        assert r2.json()["provider"] == "openai"
        assert len(calls) == 1
        assert "/v1/text-to-speech/voc_rn489h83rcvs" in calls[0]["url"]
