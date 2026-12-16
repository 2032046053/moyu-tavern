import json
import uuid
import pytest
import httpx

from app.api.companion_routes import _parse_companion_bubbles
from app.core.database import Base, SessionLocal, engine
from app.main import app
from app.models.entities import Character, PromptPreset


def test_parse_companion_bubbles_strips_unclosed_and_maps_aliases():
    raw = (
        "你脑子是没睡醒还是烧糊涂了啊！\n"
        "[sticker:angry\n"
        "[status:正在生闷气"
    )
    parsed = _parse_companion_bubbles(raw)
    assert len(parsed["bubbles"]) == 1
    assert parsed["bubbles"][0]["msgType"] == "text"
    assert "[sticker:" not in parsed["bubbles"][0]["content"]
    assert "[status:" not in parsed["bubbles"][0]["content"]

    raw_alias = "哼才没有想你呢[sticker:angry]|||[sticker:blush][sticker:unknown_tag]喝奶茶去[sticker:cheers]"
    parsed_alias = _parse_companion_bubbles(raw_alias)
    sticker_ids = [
        b["payload"]["stickerId"]
        for b in parsed_alias["bubbles"]
        if b["msgType"] == "sticker"
    ]
    assert sticker_ids == ["angry_bun", "blush_shy", "cheers_milk_tea"]


@pytest.mark.asyncio
async def test_companion_preset_quote_delete_regen_and_group_chat():
    Base.metadata.create_all(bind=engine)
    transport = httpx.ASGITransport(app=app)
    async with httpx.AsyncClient(transport=transport, base_url="http://test") as client:
        email = f"rich_{uuid.uuid4().hex[:10]}@example.com"
        reg = await client.post(
            "/api/auth/register",
            json={"email": email, "password": "Password123!", "nickname": "测试旅人"},
        )
        assert reg.status_code == 200, reg.text
        token = reg.json()["accessToken"]
        user_id = reg.json()["user"]["id"]
        headers = {"Authorization": f"Bearer {token}"}

        c1_id = f"char_g1_{uuid.uuid4().hex[:8]}"
        c2_id = f"char_g2_{uuid.uuid4().hex[:8]}"
        preset_id = f"pst_cmp_{uuid.uuid4().hex[:8]}"
        with SessionLocal() as db:
            db.add(
                Character(
                    id=c1_id,
                    owner_id=user_id,
                    name="星野 奏",
                    title="元气作曲家",
                    tagline="喜欢在凌晨写副歌",
                    system_persona="元气直率，喜欢拉你一起吃早餐。",
                    accent_hex="#FB7299",
                    is_official=False,
                )
            )
            db.add(
                Character(
                    id=c2_id,
                    owner_id=user_id,
                    name="莱莉",
                    title="毒舌室友",
                    tagline="打完排位总爱斗嘴",
                    system_persona="嘴硬心软，爱吐槽。",
                    accent_hex="#22C55E",
                    is_official=False,
                )
            )
            db.add(
                PromptPreset(
                    id=preset_id,
                    owner_id=user_id,
                    name="甜宠日常文风",
                    description="轻松甜蜜的日常口语",
                    sampling_json=json.dumps({"temperature": 0.75, "max_tokens": 320}),
                    prompts_json=json.dumps(
                        [{"name": "style", "enabled": True, "content": "语气轻快亲昵，多用日常口语。"}]
                    ),
                    is_official=False,
                )
            )
            db.commit()

        # 1. Preset binding on companion-model
        put_model = await client.put(
            "/api/companion-model",
            headers=headers,
            json={"channel": "follow", "presetId": preset_id},
        )
        assert put_model.status_code == 200, put_model.text
        assert put_model.json()["presetId"] == preset_id

        get_model = await client.get("/api/companion-model", headers=headers)
        assert get_model.status_code == 200, get_model.text
        assert get_model.json()["presetId"] == preset_id
        assert any(p["id"] == preset_id for p in get_model.json()["presets"])

        # 2. 1-on-1 send with replyTo, regenerate, and delete single message
        send_resp = await client.post(
            f"/api/companions/{c1_id}/send",
            headers=headers,
            json={
                "msgType": "text",
                "content": "早餐想吃三明治！",
                "replyTo": {"id": "prev_1", "content": "要三明治还是热包子？"},
            },
        )
        assert send_resp.status_code == 200, send_resp.text
        send_data = send_resp.json()
        assert send_data["userMessage"]["payload"]["replyTo"]["content"] == "要三明治还是热包子？"
        assert len(send_data["assistantMessages"]) >= 1

        regen_resp = await client.post(f"/api/companions/{c1_id}/regenerate", headers=headers)
        assert regen_resp.status_code == 200, regen_resp.text
        regen_data = regen_resp.json()
        assert len(regen_data["assistantMessages"]) >= 1
        first_ai_id = regen_data["assistantMessages"][0]["id"]

        del_resp = await client.delete(
            f"/api/companions/{c1_id}/messages/{first_ai_id}",
            headers=headers,
        )
        assert del_resp.status_code == 200, del_resp.text
        assert del_resp.json()["deleted"] is True

        # 3. Group chat validation (< 2 members rejected)
        bad_grp = await client.post(
            "/api/companion/groups",
            headers=headers,
            json={"name": "单人无效群", "characterIds": [c1_id]},
        )
        assert bad_grp.status_code == 400

        # 4. Create group, list groups, send message with @mention, fetch messages
        grp_resp = await client.post(
            "/api/companion/groups",
            headers=headers,
            json={"name": "早安干饭小分队", "characterIds": [c1_id, c2_id]},
        )
        assert grp_resp.status_code == 200, grp_resp.text
        group_id = grp_resp.json()["group"]["id"]
        assert len(grp_resp.json()["group"]["members"]) == 2

        list_grp = await client.get("/api/companion/groups", headers=headers)
        assert list_grp.status_code == 200
        assert any(g["id"] == group_id for g in list_grp.json()["groups"])

        gsend = await client.post(
            f"/api/companion/groups/{group_id}/send",
            headers=headers,
            json={
                "msgType": "text",
                "content": f"@{ '星野 奏' } 早上好呀！",
                "mentions": [c1_id],
            },
        )
        assert gsend.status_code == 200, gsend.text
        gsend_data = gsend.json()
        assert gsend_data["userMessage"]["content"] == "@星野 奏 早上好呀！"
        assert len(gsend_data["assistantMessages"]) >= 1
        assert gsend_data["assistantMessages"][0]["speakerCharacterId"] == c1_id

        gmsgs = await client.get(f"/api/companion/groups/{group_id}/messages", headers=headers)
        assert gmsgs.status_code == 200
        assert len(gmsgs.json()["messages"]) >= 3
