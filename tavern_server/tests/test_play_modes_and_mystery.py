"""墨屿酒馆 · 6 大创新玩法模式 + 单人 AI 剧本杀 后端端到端验收测试。"""
import uuid
import httpx
import pytest

from app.core.database import Base, SessionLocal, engine, run_lightweight_migrations
from app.main import app
from app.models.entities import Character


async def _register_and_seed_characters(client: httpx.AsyncClient):
    email = f"play_{uuid.uuid4().hex[:10]}@example.com"
    reg = await client.post(
        "/api/auth/register",
        json={"email": email, "password": "Password123!", "nickname": "星夜旅人"},
    )
    assert reg.status_code == 200, reg.text
    token = reg.json()["accessToken"]
    user_id = reg.json()["user"]["id"]
    headers = {"Authorization": f"Bearer {token}"}

    c1_id = f"char_pm1_{uuid.uuid4().hex[:8]}"
    c2_id = f"char_pm2_{uuid.uuid4().hex[:8]}"
    with SessionLocal() as db:
        db.add(
            Character(
                id=c1_id,
                owner_id=user_id,
                name="星野 奏",
                title="回声地下室主唱",
                tagline="喜欢深夜写歌与喝草莓汽水",
                system_persona="表面酷酷的，私下非常傲娇护短，很在意旅人的看法。",
                opening_message="「喂，今晚前排可给你留了专座。」",
                accent_hex="#FB7299",
                is_official=False,
            )
        )
        db.add(
            Character(
                id=c2_id,
                owner_id=user_id,
                name="夜魅·卡蜜拉",
                title="暗夜怪盗女王",
                tagline="月色下从不失手的危险美人",
                system_persona="优雅神秘，喜欢调侃旅人，偶尔会和别人争风吃醋。",
                opening_message="「月色正好，要一起逃离这场无聊的舞会吗？」",
                accent_hex="#A855F7",
                is_official=False,
            )
        )
        db.commit()

    # 将两位角色加入伴侣好友，激活跨角色串门与共享记忆
    for cid in (c1_id, c2_id):
        add_res = await client.post(
            "/api/companions",
            headers=headers,
            json={"characterId": cid},
        )
        assert add_res.status_code == 200, add_res.text

    return headers, c1_id, c2_id


@pytest.mark.asyncio
async def test_moments_inner_thought_diary_voice_call_and_proactive():
    Base.metadata.create_all(bind=engine)
    run_lightweight_migrations()
    transport = httpx.ASGITransport(app=app)
    async with httpx.AsyncClient(transport=transport, base_url="http://test") as client:
        headers, c1_id, _ = await _register_and_seed_characters(client)

        # 1. 墨屿朋友圈：生成（含好友串门吃醋评论）→ 列表 → 点赞 → 评论 → 删除
        gen_m = await client.post(
            "/api/moments/generate",
            headers=headers,
            json={
                "characterId": c1_id,
                "allowCrossComments": True,
                "topicHint": "深夜草莓汽水",
            },
        )
        assert gen_m.status_code == 200, gen_m.text
        moment = gen_m.json()["moment"]
        assert moment["characterId"] == c1_id
        assert moment["content"]
        assert len(moment["comments"]) >= 1
        assert any(c.get("isJealous") for c in moment["comments"])

        list_m = await client.get("/api/moments", headers=headers)
        assert list_m.status_code == 200, list_m.text
        assert any(item["id"] == moment["id"] for item in list_m.json()["items"])

        like_on = await client.post(
            f"/api/moments/{moment['id']}/like",
            headers=headers,
        )
        assert like_on.status_code == 200, like_on.text
        assert like_on.json()["moment"]["likedByUser"] is True

        like_off = await client.post(
            f"/api/moments/{moment['id']}/like",
            headers=headers,
        )
        assert like_off.status_code == 200
        assert like_off.json()["moment"]["likedByUser"] is False

        cmt = await client.post(
            f"/api/moments/{moment['id']}/comment",
            headers=headers,
            json={"content": "今晚我也给你留了最甜的那杯！", "allowCrossComments": True},
        )
        assert cmt.status_code == 200, cmt.text
        updated_comments = cmt.json()["moment"]["comments"]
        assert any(c["authorType"] == "user" for c in updated_comments)
        assert any(
            c["authorType"] == "character" and c.get("replyToName") == "星夜旅人"
            for c in updated_comments
        )

        # 2. 偷看 TA 此刻心声
        thought_res = await client.post(
            "/api/play/inner-thought",
            headers=headers,
            json={
                "characterId": c1_id,
                "messageContent": "哼，我才不是特意等你到这么晚的呢。",
                "recentContext": "刚刚一起从排练室出来",
                "source": "tavern",
            },
        )
        assert thought_res.status_code == 200, thought_res.text
        td = thought_res.json()
        assert td["characterId"] == c1_id
        assert td["thought"]
        assert td["emotionTag"]
        assert td["subtext"]
        assert 58 <= td["heartbeat"] <= 160

        # 3. TA 的秘密日记本
        diary_gen = await client.post(
            f"/api/companions/{c1_id}/diaries/generate",
            headers=headers,
        )
        assert diary_gen.status_code == 200, diary_gen.text
        entry = diary_gen.json()["entry"]
        assert entry["title"]
        assert entry["content"]
        assert entry["secretWhisper"]

        diary_list = await client.get(
            f"/api/companions/{c1_id}/diaries",
            headers=headers,
        )
        assert diary_list.status_code == 200, diary_list.text
        assert len(diary_list.json()["items"]) >= 1

        # 4. 深夜语音电话连麦（回合 + 挂断自动生成私聊通话记录卡片）
        call_turn = await client.post(
            f"/api/companions/{c1_id}/call/turn",
            headers=headers,
            json={
                "userText": "刚忙完工作，突然很想听听你的声音。",
                "history": [],
                "synthesizeAudio": False,
            },
        )
        assert call_turn.status_code == 200, call_turn.text
        ct = call_turn.json()
        assert ct["replyText"]
        assert ct["durationSec"] >= 2

        call_end = await client.post(
            f"/api/companions/{c1_id}/call/end",
            headers=headers,
            json={
                "durationSec": 125,
                "transcript": [
                    {"role": "user", "content": "刚忙完有点想你"},
                    {"role": "assistant", "content": ct["replyText"]},
                ],
            },
        )
        assert call_end.status_code == 200, call_end.text
        assert call_end.json()["saved"] is True
        assert call_end.json()["durationLabel"] == "02:05"

        # 验证私聊历史中正常展示 call 类型通话卡片
        msgs_res = await client.get(
            f"/api/companions/{c1_id}/chat",
            headers=headers,
        )
        assert msgs_res.status_code == 200, msgs_res.text
        msgs = msgs_res.json()["messages"]
        assert any(
            m["msgType"] == "call" and m["payload"].get("durationLabel") == "02:05"
            for m in msgs
        )

        # 5. 伴侣按时段主动问候
        proactive = await client.post(
            "/api/companions/proactive-check",
            headers=headers,
            json={"force": True},
        )
        assert proactive.status_code == 200, proactive.text
        pd = proactive.json()
        assert pd["triggered"] is True
        assert len(pd["greetings"]) == 1
        assert pd["greetings"][0]["slotLabel"]
        assert pd["greetings"][0]["content"]

        # 清理朋友圈动态
        del_m = await client.delete(
            f"/api/moments/{moment['id']}",
            headers=headers,
        )
        assert del_m.status_code == 200
        assert del_m.json()["deleted"] is True


@pytest.mark.asyncio
async def test_trpg_dice_event_cards_and_galgame_choices():
    Base.metadata.create_all(bind=engine)
    run_lightweight_migrations()
    transport = httpx.ASGITransport(app=app)
    async with httpx.AsyncClient(transport=transport, base_url="http://test") as client:
        headers, c1_id, _ = await _register_and_seed_characters(client)

        # TRPG 骰子：d20 / d100 / 2d6
        for dice_type, dc, roll_len, max_face in [
            ("d20", 12, 1, 20),
            ("d100", 60, 1, 100),
            ("2d6", 8, 2, 6),
        ]:
            res = await client.post(
                "/api/play/trpg/roll",
                headers=headers,
                json={
                    "diceType": dice_type,
                    "attribute": "魅惑",
                    "modifier": 2,
                    "difficulty": dc,
                    "actionIntent": "趁灯光暗下来时牵住对方的手",
                },
            )
            assert res.status_code == 200, res.text
            data = res.json()
            assert data["diceType"] == dice_type
            assert len(data["rolls"]) == roll_len
            assert all(1 <= r <= max_face for r in data["rolls"])
            assert data["tier"] in {
                "critical_success",
                "success",
                "failure",
                "critical_failure",
            }
            assert "命运骰子" in data["promptSnippet"]

        # 突发事件卡抽卡
        card_res = await client.post(
            "/api/play/trpg/event-card",
            headers=headers,
            json={
                "characterId": c1_id,
                "recentContext": "两人正在雨夜酒馆吧台旁对坐。",
                "useAi": False,
            },
        )
        assert card_res.status_code == 200, card_res.text
        card = card_res.json()["card"]
        assert card["title"]
        assert card["summary"]
        assert "突发事件卡" in card["promptSnippet"]

        # Galgame 视觉小说 3 风格分支选项
        gal_res = await client.post(
            "/api/play/galgame/choices",
            headers=headers,
            json={
                "characterId": c1_id,
                "latestAssistantText": "「喂，你盯着我看半天了，到底想说什么呀？」",
            },
        )
        assert gal_res.status_code == 200, gal_res.text
        choices = gal_res.json()["choices"]
        assert len(choices) == 3
        for opt in choices:
            assert opt["style"]
            assert opt["label"]
            assert opt["content"]


@pytest.mark.asyncio
async def test_mystery_theater_official_and_custom_end_to_end():
    Base.metadata.create_all(bind=engine)
    run_lightweight_migrations()
    transport = httpx.ASGITransport(app=app)
    async with httpx.AsyncClient(transport=transport, base_url="http://test") as client:
        headers, c1_id, c2_id = await _register_and_seed_characters(client)

        # 1. 获取官方 3 套独立剧本
        sc_res = await client.get("/api/mystery/scenarios", headers=headers)
        assert sc_res.status_code == 200, sc_res.text
        scenarios = sc_res.json()["items"]
        assert len(scenarios) == 3

        # 2. 开一局官方剧本「雨夜古堡 · 绯红之心失窃案」
        create_res = await client.post(
            "/api/mystery/sessions",
            headers=headers,
            json={"scenarioId": "castle_ruby"},
        )
        assert create_res.status_code == 200, create_res.text
        session = create_res.json()["session"]
        sid = session["id"]
        assert session["status"] == "active"
        assert session["discoveredClueCount"] == 0
        assert session["totalClueCount"] == 3
        # 严格校验隐藏身份隔离：结案前不能泄露真凶标记、秘密动机与真相总结
        for sp in session["suspects"]:
            assert "isCulprit" not in sp
            assert "secretMotive" not in sp
        assert session["verdict"] == {}
        assert all(c["title"] == "未搜查区域" for c in session["clues"])

        # 3. 大厅公聊对质
        pub = await client.post(
            f"/api/mystery/sessions/{sid}/public-chat",
            headers=headers,
            json={
                "content": "停电那三分钟，卡蜜拉你真的在露台吗？",
                "targetSuspectId": "sus_camilla",
            },
        )
        assert pub.status_code == 200, pub.text
        assert len(pub.json()["replies"]) >= 1

        # 4. 拉执事进小黑屋 1v1 私聊套话
        priv = await client.post(
            f"/api/mystery/sessions/{sid}/private-chat",
            headers=headers,
            json={
                "suspectId": "sus_butler",
                "content": "这里没有外人，你刚才是不是看到谁去过配电箱？",
            },
        )
        assert priv.status_code == 200, priv.text
        assert priv.json()["reply"]["content"]
        assert len(priv.json()["session"]["privateChats"]["sus_butler"]) == 2

        # 5. 连续搜证解锁全部 3 条物证
        for _ in range(3):
            inv = await client.post(
                f"/api/mystery/sessions/{sid}/investigate",
                headers=headers,
                json={},
            )
            assert inv.status_code == 200, inv.text
            assert inv.json()["unlockedClue"] is not None

        detail = await client.get(f"/api/mystery/sessions/{sid}", headers=headers)
        assert detail.status_code == 200
        assert detail.json()["session"]["discoveredClueCount"] == 3

        # 6. 指认正确凶手卡蜜拉结案，应获 S 级并揭晓全部底牌
        accuse = await client.post(
            f"/api/mystery/sessions/{sid}/accuse",
            headers=headers,
            json={
                "suspectId": "sus_camilla",
                "reasoning": "配电箱闸柄留下带玫瑰香的紫丝线头，而且展柜是用吸盘切割不需要钥匙，真凶一定是卡蜜拉！",
            },
        )
        assert accuse.status_code == 200, accuse.text
        solved = accuse.json()["session"]
        assert solved["status"] == "solved"
        assert solved["verdict"]["isCorrect"] is True
        assert solved["verdict"]["rank"] == "S"
        assert "卡蜜拉" in solved["verdict"]["truthSummary"]
        assert any(s.get("isCulprit") for s in solved["suspects"])

        # 6b. 已结案房间重复指认不应覆盖原始结论（防止偷看真相后刷 S 级）
        re_accuse = await client.post(
            f"/api/mystery/sessions/{sid}/accuse",
            headers=headers,
            json={
                "suspectId": "sus_butler",
                "reasoning": "尝试改判",
            },
        )
        assert re_accuse.status_code == 200
        assert re_accuse.json().get("alreadySolved") is True
        assert re_accuse.json()["session"]["verdict"]["accusedId"] == "sus_camilla"

        # 7. 自定义角色卡组局（去重保护：传入重复角色 ID 时不应创建重复嫌疑人）
        dup_custom = await client.post(
            "/api/mystery/sessions",
            headers=headers,
            json={
                "scenarioId": "custom",
                "customCharacterIds": [c1_id, c1_id],
                "customTheme": "重复角色校验",
            },
        )
        assert dup_custom.status_code == 400

        custom_res = await client.post(
            "/api/mystery/sessions",
            headers=headers,
            json={
                "scenarioId": "custom",
                "customCharacterIds": [c1_id, c2_id, c1_id],
                "customTheme": "星穹怀表失踪夜",
            },
        )
        assert custom_res.status_code == 200, custom_res.text
        cs = custom_res.json()["session"]
        assert len(cs["suspects"]) == 2
        assert "星穹怀表失踪夜" in cs["title"]

        # 删除测试房间
        del_res = await client.delete(
            f"/api/mystery/sessions/{cs['id']}",
            headers=headers,
        )
        assert del_res.status_code == 200
        assert del_res.json()["deleted"] is True


def test_extract_json_and_strip_reasoning_blocks():
    from app.api.play_modes_routes import _extract_json_object, _strip_reasoning_text

    # 1. 含 <think> 思考块 + 内部花括号 + 嵌套 JSON 数组代码围栏，必须准确解析真实 JSON
    raw_nested = (
        '<think>先构思 {"draft": true} 不要输出这个</think>\n'
        '```json\n'
        '{"lines": [{"speakerName": "星野 奏", "content": "今晚我请客！"}, '
        '{"speakerName": "白露·绯羽", "content": "哼，别抢我台词。"}]}\n'
        '```'
    )
    parsed = _extract_json_object(raw_nested)
    assert isinstance(parsed.get("lines"), list)
    assert len(parsed["lines"]) == 2
    assert parsed["lines"][0]["speakerName"] == "星野 奏"

    # 2. 剧本杀/自习室纯文本输出必须彻底剔除 <think> / 未闭合 <thinking>，防止真凶自爆内心独白
    culprit_leak = "<think>我是真凶，我要把怀疑推给执事</think>「停电时我一直在露台吹风呢。」"
    assert _strip_reasoning_text(culprit_leak) == "「停电时我一直在露台吹风呢。」"
    unclosed = "「哼，才不是我。」<thinking>差点说漏嘴"
    assert _strip_reasoning_text(unclosed) == "「哼，才不是我。」"
