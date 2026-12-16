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


@pytest.mark.asyncio
async def test_companion_group_send_with_idempotency_key_and_llm_stream(monkeypatch):
    """Regression test: Idempotency-Key commits & closes the DB session before save_group_reply;
    members/speakers must not raise DetachedInstanceError."""
    from app.api import companion_group_routes

    Base.metadata.create_all(bind=engine)
    transport = httpx.ASGITransport(app=app)
    async with httpx.AsyncClient(transport=transport, base_url="http://test") as client:
        email = f"grp_idem_{uuid.uuid4().hex[:10]}@example.com"
        reg = await client.post(
            "/api/auth/register",
            json={"email": email, "password": "Password123!", "nickname": "群聊旅人"},
        )
        assert reg.status_code == 200, reg.text
        token = reg.json()["accessToken"]
        user_id = reg.json()["user"]["id"]
        headers = {"Authorization": f"Bearer {token}"}

        c1_id = f"char_gi1_{uuid.uuid4().hex[:8]}"
        c2_id = f"char_gi2_{uuid.uuid4().hex[:8]}"
        with SessionLocal() as db:
            db.add(
                Character(
                    id=c1_id,
                    owner_id=user_id,
                    name="夜魅•卡蜜拉",
                    title="暗夜大小姐",
                    accent_hex="#9333EA",
                    is_official=False,
                )
            )
            db.add(
                Character(
                    id=c2_id,
                    owner_id=user_id,
                    name="星野 奏",
                    title="元气作曲家",
                    accent_hex="#FB7299",
                    is_official=False,
                )
            )
            db.commit()

        grp_resp = await client.post(
            "/api/companion/groups",
            headers=headers,
            json={"characterIds": [c1_id, c2_id]},
        )
        assert grp_resp.status_code == 200, grp_resp.text
        group_id = grp_resp.json()["group"]["id"]

        # 1. Send with Idempotency-Key in fallback mode (no LLM key configured)
        idem_key_1 = f"idem_{uuid.uuid4().hex[:12]}"
        send_1 = await client.post(
            f"/api/companion/groups/{group_id}/send",
            headers={**headers, "Idempotency-Key": idem_key_1},
            json={"msgType": "text", "content": "晚上好呀大家"},
        )
        assert send_1.status_code == 200, send_1.text
        data_1 = send_1.json()
        assert data_1["userMessage"]["content"] == "晚上好呀大家"
        assert len(data_1["assistantMessages"]) >= 1
        assert len(data_1["group"]["members"]) == 2

        # 2. Idempotent replay with same key & payload returns cached response without duplicating messages
        replay_1 = await client.post(
            f"/api/companion/groups/{group_id}/send",
            headers={**headers, "Idempotency-Key": idem_key_1},
            json={"msgType": "text", "content": "晚上好呀大家"},
        )
        assert replay_1.status_code == 200, replay_1.text
        assert replay_1.json()["userMessage"]["id"] == data_1["userMessage"]["id"]

        # 3. Same key with different payload returns 409
        conflict_1 = await client.post(
            f"/api/companion/groups/{group_id}/send",
            headers={**headers, "Idempotency-Key": idem_key_1},
            json={"msgType": "text", "content": "换个内容"},
        )
        assert conflict_1.status_code == 409

        # 4. Send with Idempotency-Key and mocked LLM stream returning [speaker:...] tags
        async def _fake_stream(*args, **kwargs):
            yield f"[speaker:{c1_id}] 晚上好呀，刚倒了杯红茶～\n"
            yield f"[speaker:{c2_id}] 我也刚写完副歌！[sticker:sparkle_star]"

        monkeypatch.setattr(companion_group_routes, "stream_llm_completion", _fake_stream)
        monkeypatch.setattr(
            companion_group_routes,
            "resolve_llm_credentials",
            lambda _u: ("https://mock.local/v1", "sk-mock-key", "mock-model"),
        )
        idem_key_2 = f"idem_{uuid.uuid4().hex[:12]}"
        send_2 = await client.post(
            f"/api/companion/groups/{group_id}/send",
            headers={**headers, "Idempotency-Key": idem_key_2},
            json={"msgType": "text", "content": "今天过得怎么样？"},
        )
        assert send_2.status_code == 200, send_2.text
        data_2 = send_2.json()
        assert data_2["fallbackUsed"] is False
        speakers = [m["speakerCharacterId"] for m in data_2["assistantMessages"]]
        assert c1_id in speakers
        assert c2_id in speakers
        assert any(m["msgType"] == "sticker" for m in data_2["assistantMessages"])


def test_group_speaker_selection_rotation_reply_modes_and_parse_all_members():
    from types import SimpleNamespace
    from app.api.companion_group_routes import (
        _GroupMemberSnapshot,
        _parse_group_bubbles,
        _select_responding_members,
    )

    members = [
        SimpleNamespace(id="c1", name="星野奏", title="作曲家"),
        SimpleNamespace(id="c2", name="莱莉", title="毒舌室友"),
        SimpleNamespace(id="c3", name="卡蜜拉", title="暗夜大小姐"),
        SimpleNamespace(id="c4", name="白露", title="茶馆掌柜"),
        SimpleNamespace(id="c5", name="凌霄", title="剑修大师兄"),
    ]

    # 1. smart mode without @ rotates past recent speakers (c1, c2, c3 -> picks c4, c5, c3/c2)
    picked = _select_responding_members(
        members,
        [],
        reply_mode="smart",
        recent_speaker_ids=["c1", "c2", "c3"],
    )
    assert [m.id for m in picked[:2]] == ["c4", "c5"]

    # 2. keyword boost brings matching member to front even without @
    boosted = _select_responding_members(
        members,
        [],
        reply_mode="smart",
        recent_speaker_ids=["c5"],
        content="剑修大师兄今天练剑吗？",
    )
    assert boosted[0].id == "c5"

    # 3. smart mode with 1 @mention adds 1 rotating unmentioned member
    smart_one = _select_responding_members(
        members,
        ["c2"],
        reply_mode="smart",
        recent_speaker_ids=["c1"],
    )
    assert [m.id for m in smart_one] == ["c2", "c3"]

    # 4. strict_mention with 1 @mention returns only that member; without @ returns 1 rotating lead
    strict_one = _select_responding_members(members, ["c2"], reply_mode="strict_mention")
    assert [m.id for m in strict_one] == ["c2"]
    strict_none = _select_responding_members(
        members, [], reply_mode="strict_mention", recent_speaker_ids=["c1", "c2"]
    )
    assert [m.id for m in strict_none] == ["c3"]

    # 5. all mode includes all 5 members
    all_picked = _select_responding_members(members, ["c4"], reply_mode="all")
    assert len(all_picked) == 5
    assert all_picked[0].id == "c4"

    # 6. _parse_group_bubbles attributes unmentioned member tags via all_members
    snaps = [
        _GroupMemberSnapshot(id=m.id, name=m.name, title=m.title, accent_hex="#FB7299", portrait_url="", portrait_type="image")
        for m in members
    ]
    bubbles = _parse_group_bubbles(
        "[speaker:c5] 我来插一句话。\n这句没标说话人",
        snaps[:1],
        all_members=snaps,
    )
    assert bubbles[0]["speakerCharacterId"] == "c5"
    assert bubbles[1]["speakerCharacterId"] == "c1"


@pytest.mark.asyncio
async def test_companion_group_nudge_and_reply_modes():
    Base.metadata.create_all(bind=engine)
    transport = httpx.ASGITransport(app=app)
    async with httpx.AsyncClient(transport=transport, base_url="http://test") as client:
        email = f"grp_nudge_{uuid.uuid4().hex[:10]}@example.com"
        reg = await client.post(
            "/api/auth/register",
            json={"email": email, "password": "Password123!", "nickname": "群聊旅人"},
        )
        assert reg.status_code == 200, reg.text
        token = reg.json()["accessToken"]
        user_id = reg.json()["user"]["id"]
        headers = {"Authorization": f"Bearer {token}"}

        cids = []
        with SessionLocal() as db:
            for idx in range(4):
                cid = f"char_gn_{idx}_{uuid.uuid4().hex[:6]}"
                cids.append(cid)
                db.add(
                    Character(
                        id=cid,
                        owner_id=user_id,
                        name=f"群友{idx}",
                        title=f"头衔{idx}",
                        accent_hex="#FB7299",
                        is_official=False,
                    )
                )
            db.commit()

        grp_resp = await client.post(
            "/api/companion/groups",
            headers=headers,
            json={"characterIds": cids},
        )
        assert grp_resp.status_code == 200, grp_resp.text
        group_id = grp_resp.json()["group"]["id"]

        # strict_mention with 1 mention only returns 1 speaker in fallback
        strict_send = await client.post(
            f"/api/companion/groups/{group_id}/send",
            headers=headers,
            json={
                "msgType": "text",
                "content": "@群友1 出来聊两句",
                "mentions": [cids[1]],
                "replyMode": "strict_mention",
            },
        )
        assert strict_send.status_code == 200, strict_send.text
        assert [m["speakerCharacterId"] for m in strict_send.json()["assistantMessages"]] == [cids[1]]

        # nudge endpoint appends assistant messages without a user message
        before_msgs = await client.get(f"/api/companion/groups/{group_id}/messages", headers=headers)
        before_count = len(before_msgs.json()["messages"])

        nudge_resp = await client.post(
            f"/api/companion/groups/{group_id}/nudge",
            headers=headers,
            json={"replyMode": "smart"},
        )
        assert nudge_resp.status_code == 200, nudge_resp.text
        nudge_data = nudge_resp.json()
        assert len(nudge_data["assistantMessages"]) >= 1
        assert all(m["role"] == "assistant" for m in nudge_data["assistantMessages"])

        after_msgs = await client.get(f"/api/companion/groups/{group_id}/messages", headers=headers)
        after_list = after_msgs.json()["messages"]
        assert len(after_list) == before_count + len(nudge_data["assistantMessages"])
        assert all(m["role"] == "assistant" for m in after_list[before_count:])
