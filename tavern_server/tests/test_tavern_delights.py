"""10 项小巧思后端回归测试：
- 导演秘密纸条（directorWhisper）一次性注入且不进入聊天记录
- 防复读避雷词（bannedPhrases）注入与去重
- 破冰微剧情钩子（/api/play/plot-sparks）
- 旅人生日偏好（birthdayMmDd）规范化与非法日期拦截
- 现实时间感知彩蛋（/api/fun/easter-eggs/check）：生日慢递+拍立得幂等发放、凌晨热牛奶、周五夜邀约
"""
import uuid

from fastapi.testclient import TestClient

from app.engine.prompt_builder import build_tavern_messages
from app.main import app
from app.services.desktop_prefs import normalize_desktop_prefs


def _register_headers(client: TestClient) -> dict[str, str]:
    email = f"delight_{uuid.uuid4().hex[:10]}@example.com"
    res = client.post(
        "/api/auth/register",
        json={
            "nickname": "星尘旅人",
            "email": email,
            "password": "password123",
        },
    )
    assert res.status_code == 200, res.text
    token = res.json()["accessToken"]
    return {"Authorization": f"Bearer {token}"}


def test_prompt_builder_whisper_and_banned_phrases():
    msgs = build_tavern_messages(
        char_name="星野 奏",
        char_title="主唱",
        system_persona="傲娇乐队主唱",
        user_name="旅人",
        user_persona="",
        enable_status_bar=True,
        initial_location="排练室",
        current_affinity=75,
        candidate_lore_entries=[],
        history=[{"role": "user", "content": "今晚喝什么？"}],
        director_whisper="下一轮让她因为吃醋故意转移话题",
        banned_phrases=["嘴角勾起", "空气仿佛凝固", "嘴角勾起", "  "],
    )
    joined = "\n".join(m["content"] for m in msgs)
    assert "导演秘密纸条" in joined
    assert "下一轮让她因为吃醋故意转移话题" in joined
    assert "防复读文风约束" in joined
    assert "「嘴角勾起」、「空气仿佛凝固」" in joined
    # 秘密纸条位于最后一条 system 注入，权重最高且未改写用户原话
    assert msgs[-1]["role"] == "system"
    assert "导演秘密纸条" in msgs[-1]["content"]


def _first_character_id(client: TestClient, headers: dict[str, str]) -> str:
    body = client.get("/api/characters", headers=headers).json()
    items = body if isinstance(body, list) else (body.get("items") or body.get("characters") or [])
    assert items, f"unexpected characters response: {body}"
    return items[0]["id"]


def test_prepare_local_message_whisper_never_pollutes_visible_history():
    with TestClient(app) as client:
        headers = _register_headers(client)
        char_id = _first_character_id(client, headers)
        chat = client.get(f"/api/chats/by-character/{char_id}", headers=headers).json()
        chat_id = chat["chat"]["id"]

        res = client.post(
            f"/api/chats/{chat_id}/messages/prepare",
            headers=headers,
            json={
                "content": "我把热可可推到她手边。",
                "directorWhisper": "窗外突然打雷停电，让她下意识抓紧我衣袖",
                "bannedPhrases": ["嘴角勾起", "眼中闪过一丝"],
            },
        )
        assert res.status_code == 200, res.text
        data = res.json()
        # 1) 用户可见消息里绝对不包含秘密纸条内容
        user_text = data["userMessage"]["branches"][0]
        assert user_text == "我把热可可推到她手边。"
        assert "打雷停电" not in user_text

        # 2) promptMessages 尾部精准包含避雷词与秘密纸条
        prompt_text = "\n".join(m["content"] for m in data["promptMessages"])
        assert "窗外突然打雷停电，让她下意识抓紧我衣袖" in prompt_text
        assert "「嘴角勾起」、「眼中闪过一丝」" in prompt_text


def test_plot_sparks_birthday_prefs_and_realtime_easter_eggs():
    # 1) birthdayMmDd 校验
    assert normalize_desktop_prefs({"birthdayMmDd": "02-29"})["birthdayMmDd"] == "02-29"
    assert normalize_desktop_prefs({"birthdayMmDd": "13-40"})["birthdayMmDd"] == ""
    assert normalize_desktop_prefs({"birthdayMmDd": "invalid"})["birthdayMmDd"] == ""

    with TestClient(app) as client:
        headers = _register_headers(client)
        char_id = _first_character_id(client, headers)

        # 2) 破冰微剧情钩子
        sparks_res = client.post(
            "/api/play/plot-sparks",
            headers=headers,
            json={"characterId": char_id, "recentContext": "两人安静坐在窗边喝茶。"},
        )
        assert sparks_res.status_code == 200, sparks_res.text
        sparks = sparks_res.json()["sparks"]
        assert len(sparks) == 3
        assert all(s.get("title") and s.get("promptText") for s in sparks)

        # 3) 云端保存生日
        patch_res = client.patch(
            "/api/auth/desktop-prefs",
            headers=headers,
            json={"birthdayMmDd": "08-15"},
        )
        assert patch_res.status_code == 200, patch_res.text
        assert patch_res.json()["desktopPrefs"]["birthdayMmDd"] == "08-15"

        # 4) 生日当天首次检查：自动投递慢递长信 + 生日拍立得
        bday1 = client.post(
            "/api/fun/easter-eggs/check",
            headers=headers,
            json={
                "clientHour": 10,
                "clientDate": "2026-08-15",
                "clientWeekday": 6,
                "characterId": char_id,
            },
        )
        assert bday1.status_code == 200, bday1.text
        d1 = bday1.json()
        assert d1["triggered"] is True
        assert d1["occasion"] == "birthday"
        assert d1["newlyCreated"] is True
        assert d1["letterId"]
        assert d1["polaroidId"]

        # 二次检查幂等：不再重复创建信件与拍立得
        bday2 = client.post(
            "/api/fun/easter-eggs/check",
            headers=headers,
            json={
                "clientHour": 11,
                "clientDate": "2026-08-15",
                "clientWeekday": 6,
                "characterId": char_id,
            },
        )
        assert bday2.status_code == 200
        d2 = bday2.json()
        assert d2["occasion"] == "birthday"
        assert d2["newlyCreated"] is False
        assert d2["letterId"] == d1["letterId"]

        # 5) 凌晨 2 点：深夜热牛奶关怀
        night = client.post(
            "/api/fun/easter-eggs/check",
            headers=headers,
            json={
                "clientHour": 2,
                "clientDate": "2026-09-10",
                "clientWeekday": 4,
                "characterId": char_id,
            },
        ).json()
        assert night["triggered"] is True
        assert night["occasion"] == "late_night"
        assert "牛奶" in night["message"]

        # 6) 周五晚 20 点：微醺邀约
        fri = client.post(
            "/api/fun/easter-eggs/check",
            headers=headers,
            json={
                "clientHour": 20,
                "clientDate": "2026-09-11",
                "clientWeekday": 5,
                "characterId": char_id,
            },
        ).json()
        assert fri["triggered"] is True
        assert fri["occasion"] == "friday_night"

        # 7) 普通周二下午：不误触发
        normal = client.post(
            "/api/fun/easter-eggs/check",
            headers=headers,
            json={
                "clientHour": 15,
                "clientDate": "2026-09-08",
                "clientWeekday": 2,
                "characterId": char_id,
            },
        ).json()
        assert normal["triggered"] is False
