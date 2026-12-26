import json
import uuid

import httpx
import pytest
from httpx import ASGITransport, AsyncClient

from app.core.database import Base, SessionLocal, engine, run_lightweight_migrations
from app.core.security import create_access_token, hash_password
from app.main import app
from app.models.entities import User
from app.services import tts_service
from app.services.seed_data import seed_defaults_if_empty


def _ensure_user(email: str) -> tuple[str, str]:
    Base.metadata.create_all(bind=engine)
    run_lightweight_migrations()
    with SessionLocal() as db:
        seed_defaults_if_empty(db)
        user = db.query(User).filter(User.email == email).first()
        if not user:
            user = User(
                email=email,
                password_hash=hash_password("TestPass123!"),
                nickname="音源库测试员",
                is_active=True,
            )
            db.add(user)
            db.commit()
            db.refresh(user)
        token = create_access_token(user.id, token_version=int(user.token_version or 0))
        return user.id, token


@pytest.mark.asyncio
async def test_voice_library_catalog_builtin_upstream_and_favorites(monkeypatch):
    """验证多引擎音源库目录（OpenAI / CosyVoice2+硅基流动复刻 / Gemini / Edge / Fish Audio社区）与个人收藏闭环。"""
    _, token = _ensure_user(f"tts_vlib_{uuid.uuid4().hex[:8]}@moyu.test")
    headers = {"Authorization": f"Bearer {token}"}

    class _FakeResp:
        def __init__(self, status_code: int, payload):
            self.status_code = status_code
            self._payload = payload
            self.text = json.dumps(payload, ensure_ascii=False)
            self.content = b"ID3" + b"\x00" * 240
            self.headers = {"content-type": "audio/mpeg"}

        def json(self):
            return self._payload

    captured_gets = []
    captured_posts = []

    class _FakeClient:
        async def get(self, url, headers=None, params=None, timeout=None):
            captured_gets.append({"url": url, "params": params})
            if "siliconflow" in url and url.endswith("/audio/voice/list"):
                return _FakeResp(
                    200,
                    {
                        "results": [
                            {
                                "uri": "speech:my-custom-sakura:abc123",
                                "customName": "我的专属樱音复刻",
                                "model": "FunAudioLLM/CosyVoice2-0.5B",
                            }
                        ]
                    },
                )
            if "fish.audio" in url and url.endswith("/model"):
                if params and params.get("self") == "true":
                    return _FakeResp(
                        200,
                        {
                            "items": [
                                {
                                    "_id": "fish_my_001",
                                    "title": "自建温柔御姐声",
                                    "description": "个人私有声优复刻",
                                    "tags": ["御姐", "中文"],
                                }
                            ]
                        },
                    )
                return _FakeResp(
                    200,
                    {
                        "items": [
                            {
                                "_id": "fish_pub_raiden",
                                "title": "雷电将军 · 高冷御姐",
                                "description": "高人气中文二次元声优",
                                "tags": ["御姐", "二次元"],
                            }
                        ]
                    },
                )
            return _FakeResp(404, {"detail": "not found"})

        async def post(self, url, headers=None, json=None, timeout=None):
            captured_posts.append({"url": url, "json": json})
            return _FakeResp(200, {"ok": True})

    monkeypatch.setattr(tts_service, "get_shared_http_client", lambda: _FakeClient())

    async with AsyncClient(
        transport=ASGITransport(app=app),
        base_url="http://testserver",
    ) as client:
        # 1. Gemini 内置音源库
        g_res = await client.post(
            "/api/tts/voices/catalog",
            headers=headers,
            json={"provider": "gemini", "model": "gemini-3.8-flash-tts"},
        )
        assert g_res.status_code == 200, g_res.text
        g_ids = {v["voiceId"] for v in g_res.json()["voices"]}
        assert "Aoede" in g_ids and "Zephyr" in g_ids and "Charon" in g_ids

        # 2. SiliconFlow + CosyVoice2：自动拼装 model:voice 预置 + 合并实时拉取的个人复刻音色
        sf_res = await client.post(
            "/api/tts/voices/catalog",
            headers=headers,
            json={
                "provider": "openai",
                "baseUrl": "https://api.siliconflow.cn/v1",
                "apiKey": "sk-sf-mock-123456",
                "model": "FunAudioLLM/CosyVoice2-0.5B",
            },
        )
        assert sf_res.status_code == 200, sf_res.text
        sf_voices = sf_res.json()["voices"]
        sf_ids = [v["voiceId"] for v in sf_voices]
        assert sf_ids[0] == "speech:my-custom-sakura:abc123"
        assert "FunAudioLLM/CosyVoice2-0.5B:anna" in sf_ids
        assert "nova" in sf_ids

        # 3. Fish Audio 实时拉取个人声音 + 社区热门音源
        fish_res = await client.post(
            "/api/tts/voices/catalog",
            headers=headers,
            json={
                "provider": "fish",
                "baseUrl": "https://api.fish.audio",
                "apiKey": "fish-mock-key-8888",
                "search": "御姐",
            },
        )
        assert fish_res.status_code == 200, fish_res.text
        fish_ids = [v["voiceId"] for v in fish_res.json()["voices"]]
        assert "fish_my_001" in fish_ids
        assert "fish_pub_raiden" in fish_ids

        # 4. 收藏 Fish Audio 热门音色 -> GET /presets 与 /voices/catalog 置顶并标记 isFavorite=True
        fav_save = await client.post(
            "/api/tts/favorite-voices",
            headers=headers,
            json={
                "voiceId": "fish_pub_raiden",
                "name": "雷电将军 · 高冷御姐",
                "provider": "fish",
                "gender": "female",
                "badge": "Fish 收藏",
            },
        )
        assert fav_save.status_code == 200, fav_save.text
        favs = fav_save.json()["favoriteVoices"]
        assert len(favs) == 1
        assert favs[0]["voiceId"] == "fish_pub_raiden"
        fav_id = favs[0]["favoriteId"]

        fish_again = await client.post(
            "/api/tts/voices/catalog",
            headers=headers,
            json={"provider": "fish", "includeUpstream": False},
        )
        assert fish_again.status_code == 200
        assert fish_again.json()["voices"][0]["voiceId"] == "fish_pub_raiden"
        assert fish_again.json()["voices"][0]["isFavorite"] is True

        # 5. 使用指定临时引擎参数 + 选定音色进行试听，验证实际发往上游的 voice 字段准确无误
        aud_nonce = uuid.uuid4().hex[:8]
        aud = await client.post(
            "/api/tts/audition",
            headers=headers,
            json={
                "voicePresetId": "sakura_genki",
                "customVoiceId": "FunAudioLLM/CosyVoice2-0.5B:claire",
                "provider": "openai",
                "baseUrl": "https://api.siliconflow.cn/v1",
                "apiKey": "sk-sf-mock-123456",
                "model": "FunAudioLLM/CosyVoice2-0.5B",
                "sampleText": f"「这是一句硅基流动音源库试听台词 {aud_nonce}。」",
            },
        )
        assert aud.status_code == 200, aud.text
        assert aud.json()["provider"] == "openai"
        assert any(
            p["json"].get("voice") == "FunAudioLLM/CosyVoice2-0.5B:claire"
            for p in captured_posts
        )

        # 6. 取消收藏
        fav_del = await client.delete(
            f"/api/tts/favorite-voices/{fav_id}",
            headers=headers,
        )
        assert fav_del.status_code == 200
        assert fav_del.json()["favoriteVoices"] == []
