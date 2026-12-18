"""墨屿酒馆 · 角色情感台词导演引擎与多引擎 TTS 全链路测试。"""

from __future__ import annotations

import base64
import os
from pathlib import Path
import tempfile
from typing import Any, Dict, List
import uuid

# 若单独执行本测试文件，确保指向隔离的临时测试目录；绝不 reload 数据库模块以免破坏共享进程内其他测试
if "DATABASE_URL" not in os.environ:
    _tmp_dir = tempfile.mkdtemp(prefix="moyu_tavern_tts_test_")
    os.environ["DATABASE_URL"] = f"sqlite:///{(Path(_tmp_dir) / 'test.db').as_posix()}"
    os.environ["UPLOAD_DIR"] = str(Path(_tmp_dir) / "uploads")
    os.environ["JWT_SECRET"] = "moyu-unit-test-only-signing-secret-2026"

import httpx  # noqa: E402
import pytest  # noqa: E402

from app.core.database import Base, SessionLocal, engine, run_lightweight_migrations  # noqa: E402
from app.engine.dialogue_director import clean_roleplay_text, direct_roleplay_speech  # noqa: E402
from app.main import app  # noqa: E402
from app.models.entities import SiteSetting, User  # noqa: E402
from app.services import tts_service  # noqa: E402
from app.services.seed_data import seed_defaults_if_empty  # noqa: E402


@pytest.fixture(scope="module", autouse=True)
def _ensure_db():
    Base.metadata.create_all(bind=engine)
    run_lightweight_migrations()
    db = SessionLocal()
    try:
        seed_defaults_if_empty(db)
    finally:
        db.close()


def test_dialogue_director_extracts_quotes_cleans_meta_and_directs_emotions():
    raw_reply = """<think>先检查角色性格和好感度</think>
*她轻轻晃着红酒杯，嘴角勾起一抹狡黠的弧度，轻笑了一声凑近你的耳边。*
「给你一个机会——今晚……你是打算乖乖认输，还是把我一起带走呢~」
*说完她耳根微红，压低声音小声补充了一句。*
「其实……我等了你好久呢。」
<状态栏>好感度: 78 | 心情: 愉悦</状态栏>
((OOC: 剧情推进正常))
"""
    cleaned = clean_roleplay_text(raw_reply)
    assert "先检查角色性格" not in cleaned
    assert "好感度: 78" not in cleaned
    assert "OOC" not in cleaned

    # 1. 仅演角色台词（Galgame 模式）
    script = direct_roleplay_speech(
        raw_reply,
        mode="dialogue_only",
        character_name="夜魅·卡蜜拉",
        acting_style="慵懒魅惑带点笑意",
    )
    assert script.dialogue_count == 2
    assert len(script.segments) == 2
    assert script.fallback_to_full is False
    assert "给你一个机会" in script.segments[0].text
    assert "轻笑" not in script.segments[0].text  # 不把旁白念出来
    # 第一句动作有「轻笑」「狡黠」，应触发戏谑轻笑情绪并注入 <chuckle>，不被第二句羞怯动作串戏
    assert script.segments[0].emotion_code in ("teasing_playful", "mysterious_seductive")
    assert "<chuckle>" in script.segments[0].gemini_text
    assert "<short pause>" in script.segments[0].gemini_text
    # 第二句动作有「耳根微红」「压低声音」，应触发羞怯轻语
    assert script.segments[1].emotion_code == "whisper_shy"
    assert "慵懒魅惑带点笑意" in script.segments[0].gemini_style

    # 2. 旁白 + 台词完整演绎（有声剧模式）
    full_script = direct_roleplay_speech(
        raw_reply,
        mode="full_story",
        character_name="夜魅·卡蜜拉",
    )
    assert len(full_script.segments) >= 4
    assert any(not s.is_dialogue for s in full_script.segments)
    assert any(s.is_dialogue for s in full_script.segments)

    # 3. 纯独白无引号兜底（绝不报空）
    plain = direct_roleplay_speech("今晚的月色真温柔，适合再续一杯热红茶。", mode="dialogue_only")
    assert len(plain.segments) == 1
    assert "今晚的月色真温柔" in plain.spoken_text


def test_dialogue_director_strips_details_cot_and_splits_character_traveler_speakers():
    raw_reply = """<details><summary>思维链</summary>「这段折叠思考里的台词绝对不能被念出来」</details>
<cot>「内部推理也不该读」</cot>
{星野奏} 「太……太深了……」
{兽兽} 「是你的腰自己沉下来的。」
"""
    script = direct_roleplay_speech(
        raw_reply,
        mode="dialogue_only",
        character_name="星野 奏",
        traveler_name="兽兽",
    )
    assert len(script.segments) == 2
    assert "折叠思考" not in script.spoken_text
    assert "内部推理" not in script.spoken_text
    assert script.segments[0].speaker_role == "character"
    assert script.segments[0].speaker_name == "星野奏"
    assert script.segments[1].speaker_role == "traveler"
    assert script.segments[1].speaker_name == "兽兽"


def test_voice_preset_inference_matches_character_archetypes():
    assert tts_service.infer_default_voice_preset(name="夜魅·卡蜜拉", title="暗夜怪盗女王") == "velvet_queen"
    assert tts_service.infer_default_voice_preset(name="裴玄衣", title="古风病弱美人世子") == "ancient_noble_male"
    assert tts_service.infer_default_voice_preset(name="星野 奏", title="元气草莓汽水主唱") == "sakura_genki"
    assert tts_service.infer_default_voice_preset(name="陆星辞", title="反差纯情傲娇同桌") == "sweet_tsundere"
    assert tts_service.infer_default_voice_preset(name="银曜公爵", title="低沉禁欲执事") == "deep_duke_male"


@pytest.mark.asyncio
async def test_tts_api_e2e_multi_engine_cache_voice_binding_and_admin(monkeypatch):
    # 记录测试前的官方 TTS 站点配置，结束后无痕恢复
    db = SessionLocal()
    prev_setting_value = None
    had_prev_setting = False
    try:
        existing_row = db.query(SiteSetting).filter(SiteSetting.key == "official_tts_config").first()
        if existing_row is not None:
            had_prev_setting = True
            prev_setting_value = existing_row.value
            db.delete(existing_row)
            db.commit()
    finally:
        db.close()

    # 记录模拟引擎调用次数与请求参数，验证内容哈希缓存与 Gemini 3.8 TTS 规范
    edge_calls: List[str] = []
    gemini_calls: List[Dict[str, Any]] = []
    nonce = uuid.uuid4().hex[:8]

    async def fake_edge_tts(script, preset, voice_cfg):
        edge_calls.append(f"{preset.id}:{script.spoken_text}")
        return b"ID3" + b"\x00" * 300, "audio/mpeg"

    class FakeResp:
        def __init__(self, status_code: int, payload: Dict[str, Any]):
            self.status_code = status_code
            self._payload = payload
            self.text = str(payload)
            self.content = b""
            self.headers = {"content-type": "application/json"}

        def json(self):
            return self._payload

    class FakeHttpClient:
        async def post(self, url, headers=None, json=None, timeout=None):
            gemini_calls.append({"url": url, "headers": headers, "body": json})
            fake_wav = b"RIFF" + b"\x00" * 240
            return FakeResp(
                200,
                {
                    "steps": [
                        {
                            "type": "model_output",
                            "content": [
                                {
                                    "type": "audio",
                                    "mime_type": "audio/wav",
                                    "data": base64.b64encode(fake_wav).decode("ascii"),
                                }
                            ],
                        }
                    ]
                },
            )

    monkeypatch.setattr(tts_service, "_synthesize_edge_tts", fake_edge_tts)
    monkeypatch.setattr(tts_service, "get_shared_http_client", lambda: FakeHttpClient())

    try:
        transport = httpx.ASGITransport(app=app)
        async with httpx.AsyncClient(transport=transport, base_url="http://test") as client:
            # 1. 注册测试管理员（并显式赋予管理员权限）与普通玩家
            admin_email = f"tts-admin-{nonce}@example.test"
            player_email = f"tts-player-{nonce}@example.test"

            admin_reg = await client.post(
                "/api/auth/register",
                json={"email": admin_email, "password": "Password123!", "nickname": "语音测试馆长"},
            )
            assert admin_reg.status_code == 200, admin_reg.text
            admin_hdr = {"Authorization": f"Bearer {admin_reg.json()['accessToken']}"}

            db_promote = SessionLocal()
            try:
                admin_user = db_promote.query(User).filter(User.email == admin_email).first()
                assert admin_user is not None
                admin_user.is_admin = True
                db_promote.commit()
            finally:
                db_promote.close()

            user_reg = await client.post(
                "/api/auth/register",
                json={"email": player_email, "password": "Password123!", "nickname": "声控旅人"},
            )
            assert user_reg.status_code == 200, user_reg.text
            user_hdr = {"Authorization": f"Bearer {user_reg.json()['accessToken']}"}

            # 2. 获取声线原型库（默认免费 Edge-TTS 保底开箱可用）
            presets_resp = await client.get("/api/tts/presets", headers=user_hdr)
            assert presets_resp.status_code == 200, presets_resp.text
            pdata = presets_resp.json()
            assert len(pdata["presets"]) == 10
            assert pdata["activeProvider"] == "edge"

            # 3. 给官方角色绑定专属声线，确认玩家列表可见且不影响管理员视角（账号完全隔离）
            chars_resp = await client.get("/api/characters", headers=user_hdr)
            assert chars_resp.status_code == 200
            first_char = chars_resp.json()["characters"][0]
            bind_resp = await client.put(
                f"/api/tts/character/{first_char['id']}/voice",
                headers=user_hdr,
                json={
                    "voicePresetId": "velvet_queen",
                    "actingStyle": "低声轻笑、慵懒撩人",
                    "readMode": "dialogue_only",
                    "speed": 0.95,
                },
            )
            assert bind_resp.status_code == 200, bind_resp.text
            assert bind_resp.json()["voiceConfig"]["voicePresetId"] == "velvet_queen"

            reloaded_user_chars = (await client.get("/api/characters", headers=user_hdr)).json()["characters"]
            reloaded_target = next(c for c in reloaded_user_chars if c["id"] == first_char["id"])
            assert reloaded_target["voiceConfig"]["voicePresetId"] == "velvet_queen"
            assert reloaded_target["voiceConfig"]["actingStyle"] == "低声轻笑、慵懒撩人"

            admin_chars = (await client.get("/api/characters", headers=admin_hdr)).json()["characters"]
            admin_target = next(c for c in admin_chars if c["id"] == first_char["id"])
            assert admin_target["voiceConfig"]["actingStyle"] != "低声轻笑、慵懒撩人"

            # 4. 首次合成角色台词 -> 调用 Edge-TTS 并落盘缓存
            synth_body = {
                "text": f"*她掩唇轻笑，眼底带着狡黠的光芒* 「今晚的风真舒服呀，编号{nonce}的旅人，要陪我喝一杯吗？」",
                "characterId": first_char["id"],
                "mode": "dialogue_only",
            }
            r1 = await client.post("/api/tts/synthesize", headers=user_hdr, json=synth_body)
            assert r1.status_code == 200, r1.text
            d1 = r1.json()
            assert d1["provider"] == "edge"
            assert d1["cached"] is False
            assert d1["voicePresetId"] == "velvet_queen"
            assert d1["audioUrl"].startswith("/api/tts/audio/")
            assert len(edge_calls) == 1

            # 5. 二次合成同一台词 -> 直接命中哈希缓存，0 重复合成
            r2 = await client.post("/api/tts/synthesize", headers=user_hdr, json=synth_body)
            assert r2.status_code == 200, r2.text
            assert r2.json()["cached"] is True
            assert len(edge_calls) == 1

            # 6. 拉取音频流成功 + 路径穿越攻击被拦截
            audio_resp = await client.get(d1["audioUrl"])
            assert audio_resp.status_code == 200
            assert audio_resp.headers["content-type"].startswith("audio/mpeg")
            assert len(audio_resp.content) > 128

            bad_resp = await client.get("/api/tts/audio/..secret.mp3")
            assert bad_resp.status_code == 404
            missing_resp = await client.get("/api/tts/audio/0123456789abcdef0123456789abcdef.mp3")
            assert missing_resp.status_code == 404
            traversal_resp = await client.get("/api/tts/audio/..%2F..%2Fsecret.mp3")
            assert not traversal_resp.headers.get("content-type", "").startswith("audio/")

            # 7. 管理后台切换官方 TTS 引擎为 Gemini 3.8 Flash TTS 并试听验证
            admin_save = await client.put(
                "/api/admin/tts-config",
                headers=admin_hdr,
                json={
                    "provider": "gemini",
                    "baseUrl": "https://generativelanguage.googleapis.com",
                    "apiKey": "AIzaSyMockSecretKeyForTest123456",
                    "model": "gemini-3.8-flash-tts",
                    "fallbackToEdge": True,
                },
            )
            assert admin_save.status_code == 200, admin_save.text
            assert admin_save.json()["config"]["provider"] == "gemini"
            assert admin_save.json()["config"]["hasApiKey"] is True
            assert "AIzaSyMock" not in admin_save.json()["config"]["apiKeyMasked"]

            test_res = await client.post(
                "/api/admin/tts-config/test",
                headers=admin_hdr,
                json={
                    "voicePresetId": "sakura_genki",
                    "sampleText": f"*她眼眸亮晶晶地凑近，语气轻快活泼* 「哈喽编号{nonce}的旅人！今天也来听听我的新声线吧~」",
                },
            )
            assert test_res.status_code == 200, test_res.text
            tinfo = test_res.json()["result"]
            assert tinfo["provider"] == "gemini"
            assert tinfo["mimeType"] == "audio/wav"
            assert len(gemini_calls) == 1
            req_sent = gemini_calls[0]
            assert req_sent["url"].endswith("/v1beta/interactions")
            assert req_sent["body"]["model"] == "gemini-3.8-flash-tts"
            assert req_sent["body"]["response_format"]["mime_type"] == "audio/wav"
            assert req_sent["body"]["generation_config"]["speech_config"][0]["voice"] == "Zephyr"
            # 验证 speech_metadata.style 情感表演注解已正确附带
            content_item = req_sent["body"]["input"][0]["content"][0]
            assert content_item["annotations"][0]["type"] == "speech_metadata"
            assert content_item["annotations"][0]["style"]
    finally:
        db_restore = SessionLocal()
        try:
            row = db_restore.query(SiteSetting).filter(SiteSetting.key == "official_tts_config").first()
            if had_prev_setting:
                if row is None:
                    db_restore.add(SiteSetting(key="official_tts_config", value=prev_setting_value or "{}"))
                else:
                    row.value = prev_setting_value or "{}"
            elif row is not None:
                db_restore.delete(row)
            db_restore.commit()
        finally:
            db_restore.close()


def test_all_10_edge_voice_presets_are_distinct_verified_and_remap_legacy():
    retired_voices = {
        "zh-CN-XiaoshuangNeural",
        "zh-CN-XiaohanNeural",
        "zh-CN-XiaomengNeural",
        "zh-CN-XiaoruiNeural",
    }
    assert len(tts_service.VOICE_PRESETS) == 10
    edge_voices = [p.edge_voice for p in tts_service.VOICE_PRESETS]
    assert len(set(edge_voices)) == 10, f"存在重复 Edge 音色: {edge_voices}"
    for preset in tts_service.VOICE_PRESETS:
        assert preset.edge_voice.endswith("Neural")
        assert preset.edge_voice not in retired_voices

    # 验证历史角色自定义填写的已下线微软音色会被自动映射到有效可用音色
    sample_preset = tts_service.VOICE_PRESET_MAP["sweet_tsundere"]
    for old_voice in retired_voices:
        remapped = tts_service._resolve_edge_voice_name(
            sample_preset, {"customVoiceId": old_voice}
        )
        assert remapped not in retired_voices
        assert remapped.endswith("Neural")


@pytest.mark.asyncio
async def test_edge_tts_resilience_neutral_prosody_and_gender_fallback(monkeypatch):
    import types
    import sys

    script = direct_roleplay_speech("「今晚月色真美，一起来听听看吧！」", mode="dialogue_only")
    female_preset = tts_service.VOICE_PRESET_MAP["sweet_tsundere"]
    male_preset = tts_service.VOICE_PRESET_MAP["deep_duke_male"]

    # 场景 1：带动态语速/音高首次报错，自动以 +0%/+0Hz 中性参数重试并成功
    seen_calls_1: List[tuple[str, str, str]] = []

    class FakeCommProsodyRetry:
        def __init__(self, text: str, voice: str, rate: str = "+0%", pitch: str = "+0Hz"):
            self._key = (voice, rate, pitch)
            seen_calls_1.append(self._key)

        async def stream(self):
            voice, rate, pitch = self._key
            if rate != "+0%" or pitch != "+0Hz":
                raise RuntimeError("mock prosody rejection")
            yield {"type": "audio", "data": b"ID3" + b"\x01" * 256}

    monkeypatch.setitem(sys.modules, "edge_tts", types.SimpleNamespace(Communicate=FakeCommProsodyRetry))
    audio1, mime1 = await tts_service._synthesize_edge_tts(
        script, female_preset, {"speed": 1.0, "customVoiceId": ""}
    )
    assert mime1 == "audio/mpeg"
    assert len(audio1) > 128
    assert seen_calls_1[0][0] == female_preset.edge_voice
    assert seen_calls_1[1] == (female_preset.edge_voice, "+0%", "+0Hz")

    # 场景 2：主音色完全不可用，自动按性别回退到对应性别兜底音色并成功出声
    seen_calls_2: List[str] = []

    class FakeCommVoiceFallback:
        def __init__(self, text: str, voice: str, rate: str = "+0%", pitch: str = "+0Hz"):
            self._voice = voice
            seen_calls_2.append(voice)

        async def stream(self):
            if self._voice == male_preset.edge_voice:
                raise RuntimeError("mock 1007 closed")
            yield {"type": "audio", "data": b"ID3" + b"\x02" * 256}

    monkeypatch.setitem(sys.modules, "edge_tts", types.SimpleNamespace(Communicate=FakeCommVoiceFallback))
    audio2, mime2 = await tts_service._synthesize_edge_tts(
        script, male_preset, {"speed": 1.0, "customVoiceId": ""}
    )
    assert mime2 == "audio/mpeg"
    assert len(audio2) > 128
    assert seen_calls_2[-1] in tts_service.EDGE_FALLBACK_VOICES_BY_GENDER["male"]
    assert seen_calls_2[-1] != male_preset.edge_voice
