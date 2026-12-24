"""2025-2026 酒馆热门三连玩法后端回归测试：
- 偷看 TA 的手机（POST /api/play/phone-peek）：好感度备注联动、兜底完整结构与 LLM JSON 清洗合并
- AI 替身代写（POST /api/play/impersonate）：4 种文风、草稿提示与思维链/状态栏剥离
- 剧情无缝续写（POST /api/play/continue-story）：无缝续写、重复前缀自动剥离与权限隔离
"""
import json
import uuid

from fastapi.testclient import TestClient

from app.api import play_modes_routes
from app.main import app


def _register_headers(client: TestClient) -> dict[str, str]:
    email = f"viral_{uuid.uuid4().hex[:10]}@example.com"
    res = client.post(
        "/api/auth/register",
        json={
            "nickname": "夜航旅人",
            "email": email,
            "password": "password123",
        },
    )
    assert res.status_code == 200, res.text
    token = res.json()["accessToken"]
    return {"Authorization": f"Bearer {token}"}


def _first_character_id(client: TestClient, headers: dict[str, str]) -> str:
    body = client.get("/api/characters", headers=headers).json()
    items = body if isinstance(body, list) else (body.get("items") or body.get("characters") or [])
    assert items, f"unexpected characters response: {body}"
    return items[0]["id"]


def test_dedupe_continuation_prefix_strips_accidental_overlap():
    orig = "她轻轻眨了眨眼，将微凉的指尖搭在你的手背上，声音低得几乎听不见。"
    cont_with_overlap = "声音低得几乎听不见。 「……其实我等了你一整晚。」"
    cleaned = play_modes_routes._dedupe_continuation_prefix(orig, cont_with_overlap)
    assert cleaned == "「……其实我等了你一整晚。」"

    cont_clean = "窗外恰好掠过一阵晚风。"
    assert play_modes_routes._dedupe_continuation_prefix(orig, cont_clean) == cont_clean


def test_phone_peek_impersonate_and_continue_fallback_endpoints():
    with TestClient(app) as client:
        headers = _register_headers(client)
        char_id = _first_character_id(client, headers)

        # 1) 偷看 TA 的手机（高好感备注）
        phone_res = client.post(
            "/api/play/phone-peek",
            headers=headers,
            json={
                "characterId": char_id,
                "recentContext": "两人坐在二楼露台听雨。",
                "affinity": 90,
                "location": "二楼观星露台",
                "mood": "心跳加速",
                "useFallbackOnly": True,
            },
        )
        assert phone_res.status_code == 200, phone_res.text
        pdata = phone_res.json()
        assert pdata["source"] == "fallback"
        phone = pdata["phone"]
        assert "特别关心" in phone["userRemark"]
        assert len(phone["chats"]) >= 2
        assert len(phone["searches"]) >= 4
        assert len(phone["notes"]) >= 2
        assert len(phone["cart"]) >= 3

        # 2) AI 替身代写（不同风格 + 方向提示）
        for style in ("warm", "bold", "playful", "literary"):
            imp_res = client.post(
                "/api/play/impersonate",
                headers=headers,
                json={
                    "characterId": char_id,
                    "style": style,
                    "recentContext": "她红着耳朵撇过头去。",
                    "useFallbackOnly": True,
                },
            )
            assert imp_res.status_code == 200, imp_res.text
            idata = imp_res.json()
            assert idata["style"] == style
            assert len(idata["content"]) >= 20

        hint_res = client.post(
            "/api/play/impersonate",
            headers=headers,
            json={
                "characterId": char_id,
                "style": "warm",
                "draftHint": "把手里的热可可递给你",
                "useFallbackOnly": True,
            },
        )
        assert hint_res.status_code == 200
        assert "热可可" in hint_res.json()["content"]

        # 3) 剧情无缝续写
        cont_res = client.post(
            "/api/play/continue-story",
            headers=headers,
            json={
                "characterId": char_id,
                "messageContent": "她轻轻把折扇合拢，目光停留在窗外的灯火上。",
                "directionHint": "轻轻靠过来",
                "useFallbackOnly": True,
            },
        )
        assert cont_res.status_code == 200, cont_res.text
        cdata = cont_res.json()
        assert cdata["source"] == "fallback"
        assert "轻轻靠过来" in cdata["continuation"]

        # 4) 不存在角色返回 404
        bad_res = client.post(
            "/api/play/phone-peek",
            headers=headers,
            json={"characterId": "char_nonexistent_999", "useFallbackOnly": True},
        )
        assert bad_res.status_code == 404


def test_phone_peek_impersonate_and_continue_llm_sanitization(monkeypatch):
    async def fake_run_play_llm(db, current_user, messages, **kwargs):
        sys_txt = messages[0]["content"]
        if "亮起的手机屏幕" in sys_txt:
            payload = {
                "userRemark": "专属房东大人",
                "lockNote": "下雨了记得提醒他带伞",
                "wallpaperMood": "雨夜微醺",
                "chats": [
                    {
                        "contactName": "狐族堂姐",
                        "relation": "亲友",
                        "unread": 1,
                        "lastTime": "刚刚",
                        "messages": [
                            {"sender": "other", "text": "今天又在蹭顺毛了吗？"},
                            {"sender": "self", "text": "才不是，是他自己非要摸的！"},
                        ],
                    }
                ],
                "searches": [
                    {"query": "怎样在被夸可爱时保持威严", "time": "3分钟前", "tag": "急救"},
                ],
                "notes": [
                    {"title": "顺毛时间表", "body": "早晚各十分钟，绝不能少。", "pinned": True, "date": "今天"},
                ],
                "cart": [
                    {"title": "京都特产甜酱油油豆腐", "price": "¥59", "note": "宵夜加餐", "emoji": "🦊"},
                ],
            }
            return f"<think>先构思一下手机内容</think>\n```json\n{json.dumps(payload, ensure_ascii=False)}\n```"
        if "替身代写助手" in sys_txt:
            return "<think>思考玩家语气</think>*我轻轻笑了一声，替她披上外套* 「别嘴硬啦，耳朵都红了。」<status>{\"affinity\":99}</status>"
        return "<think>续写构思</think>窗外的灯火上。 就在此时，微风吹动了薄纱窗帘，她悄悄伸手勾住了你的衣袖。<status>{\"affinity\":90}</status>"

    monkeypatch.setattr(play_modes_routes, "_run_play_llm", fake_run_play_llm)

    with TestClient(app) as client:
        headers = _register_headers(client)
        char_id = _first_character_id(client, headers)

        p = client.post(
            "/api/play/phone-peek",
            headers=headers,
            json={"characterId": char_id, "recentContext": "刚顺完毛"},
        ).json()
        assert p["source"] == "llm"
        assert p["phone"]["userRemark"] == "专属房东大人"
        assert p["phone"]["chats"][0]["contactName"] == "狐族堂姐"
        assert p["phone"]["searches"][0]["query"] == "怎样在被夸可爱时保持威严"

        imp = client.post(
            "/api/play/impersonate",
            headers=headers,
            json={"characterId": char_id, "style": "playful", "recentContext": "她别过脸去"},
        ).json()
        assert imp["source"] == "llm"
        assert "<think>" not in imp["content"]
        assert "<status>" not in imp["content"]
        assert "替她披上外套" in imp["content"]

        cont = client.post(
            "/api/play/continue-story",
            headers=headers,
            json={
                "characterId": char_id,
                "messageContent": "她轻轻把折扇合拢，目光停留在窗外的灯火上。",
            },
        ).json()
        assert cont["source"] == "llm"
        assert "<think>" not in cont["continuation"]
        assert "<status>" not in cont["continuation"]
        assert not cont["continuation"].startswith("窗外的灯火上。")
        assert "勾住了你的衣袖" in cont["continuation"]
