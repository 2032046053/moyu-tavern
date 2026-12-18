import json
import uuid
import pytest
import httpx

from app.core.database import Base, SessionLocal, engine, run_lightweight_migrations
from app.main import app
from app.models.entities import Character, ChatMessageEntity, ChatSession


@pytest.mark.asyncio
async def test_companion_friend_chat_and_cross_mode_tavern_memory_roundtrip():
    Base.metadata.create_all(bind=engine)
    run_lightweight_migrations()
    transport = httpx.ASGITransport(app=app)
    async with httpx.AsyncClient(transport=transport, base_url="http://test") as client:
        # 1. 注册测试账号
        email = f"cmp_{uuid.uuid4().hex[:10]}@example.com"
        reg = await client.post(
            "/api/auth/register",
            json={"email": email, "password": "Password123!", "nickname": "星海旅人"},
        )
        assert reg.status_code == 200, reg.text
        token = reg.json()["accessToken"]
        user_id = reg.json()["user"]["id"]
        headers = {"Authorization": f"Bearer {token}"}

        # 2. 创建一张导入/自建角色卡，并预置酒馆正式剧情会话、长期记忆、关系变量与近期剧情消息
        char_id = f"char_custom_{uuid.uuid4().hex[:10]}"
        chat_id = f"chat_tavern_{uuid.uuid4().hex[:10]}"
        with SessionLocal() as db:
            db.add(
                Character(
                    id=char_id,
                    owner_id=user_id,
                    name="莱莉·绿雾",
                    title="熬夜开黑的毒舌室友",
                    tagline="嘴硬心软，打完排位总爱找你斗嘴",
                    system_persona="性格直爽毒舌但很护短，喜欢打王者，私下很黏玩家。",
                    accent_hex="#22C55E",
                    is_official=False,
                )
            )
            db.add(
                ChatSession(
                    id=chat_id,
                    user_id=user_id,
                    character_id=char_id,
                    memory_note="雨夜天台一起吃关东煮，约好周末去海边看日出。",
                    merged_summary="两人从合租斗嘴逐渐变成彼此最信赖的伴侣。",
                    story_state_json=json.dumps(
                        {
                            "enabled": True,
                            "version": 2,
                            "variables": {
                                "affinity": 86,
                                "trust": 82,
                                "location": "雨夜天台",
                                "relationshipStage": "心意相通",
                                "inventory": ["银色钥匙扣"],
                                "activeQuests": ["周末海边日出之约"],
                            },
                        },
                        ensure_ascii=False,
                    ),
                    memory_version=2,
                )
            )
            db.add(
                ChatMessageEntity(
                    id=f"msg_{uuid.uuid4().hex[:12]}",
                    chat_id=chat_id,
                    seq=1,
                    role="assistant",
                    branches_json=json.dumps(["她把热可可塞进你手里，小声嘀咕下次别淋雨了。"], ensure_ascii=False),
                    active_branch_index=0,
                    status="done",
                )
            )
            db.commit()

        # 3. 将导入角色卡加为好友，验证相识天数与酒馆记忆互通标识
        add_resp = await client.post(
            "/api/companions",
            headers=headers,
            json={"characterId": char_id, "nicknameAlias": "Riley"},
        )
        assert add_resp.status_code == 200, add_resp.text
        add_data = add_resp.json()
        assert add_data["created"] is True
        assert add_data["companion"]["nicknameAlias"] == "Riley"
        assert add_data["companion"]["daysTogether"] >= 1
        assert add_data["companion"]["hasTavernMemory"] is True

        # 4. 拉取好友通讯录列表
        list_resp = await client.get("/api/companions", headers=headers)
        assert list_resp.status_code == 200, list_resp.text
        companions = list_resp.json()["companions"]
        assert any(c["characterId"] == char_id and c["hasTavernMemory"] for c in companions)

        # 5. 进入日常私聊，验证完整保留并注入了酒馆剧情记忆与近期片段
        chat_resp = await client.get(f"/api/companions/{char_id}/chat", headers=headers)
        assert chat_resp.status_code == 200, chat_resp.text
        chat_data = chat_resp.json()
        shared = chat_data["sharedMemory"]
        assert shared["hasTavernSession"] is True
        assert "雨夜天台一起吃关东煮" in shared["tavernMemoryNote"]
        assert shared["storyState"]["relationshipStage"] == "心意相通"
        assert any("热可可" in h for h in shared["recentTavernHighlights"])
        assert len(chat_data["messages"]) >= 1

        # 6. 发送位置分享卡片与送礼卡片（触发多条短气泡 + 贴纸 + 亲密度上涨）
        loc_resp = await client.post(
            f"/api/companions/{char_id}/send",
            headers=headers,
            json={
                "msgType": "location",
                "content": "神秘摸鱼基地",
                "payload": {"placeName": "神秘摸鱼基地", "subtitle": "分享了位置给 TA"},
            },
        )
        assert loc_resp.status_code == 200, loc_resp.text
        loc_data = loc_resp.json()
        assert loc_data["userMessage"]["msgType"] == "location"
        assert len(loc_data["assistantMessages"]) >= 2
        assert any(m["msgType"] == "sticker" for m in loc_data["assistantMessages"])

        before_intimacy = loc_data["companion"]["intimacyScore"]
        gift_resp = await client.post(
            f"/api/companions/{char_id}/send",
            headers=headers,
            json={
                "msgType": "gift",
                "content": "草莓奶油小蛋糕",
                "payload": {"giftName": "草莓奶油小蛋糕", "giftEmoji": "🍰"},
            },
        )
        assert gift_resp.status_code == 200, gift_resp.text
        assert gift_resp.json()["companion"]["intimacyScore"] >= min(100, before_intimacy + 3)

        # 7. 编辑好友日常记忆并一键同步回酒馆剧情记忆，且不污染酒馆原有正式消息楼层
        put_mem = await client.put(
            f"/api/companions/{char_id}/memory",
            headers=headers,
            json={"companionMemoryNote": "刚刚在日常私聊里约好今晚十点一起打双排。"},
        )
        assert put_mem.status_code == 200, put_mem.text
        assert "今晚十点一起打双排" in put_mem.json()["sharedMemory"]["companionMemoryNote"]

        sync_resp = await client.post(
            f"/api/companions/{char_id}/memory/sync-to-tavern",
            headers=headers,
        )
        assert sync_resp.status_code == 200, sync_resp.text
        assert sync_resp.json()["synced"] is True
        assert "今晚十点一起打双排" in sync_resp.json()["sharedMemory"]["tavernMemoryNote"]

        with SessionLocal() as db:
            # 确认酒馆正式消息楼层依然纯净（仅有原 1 条，未被日常微信短句污染）
            tavern_msgs = db.query(ChatMessageEntity).filter_by(chat_id=chat_id).all()
            assert len(tavern_msgs) == 1

        # 8. 刷新 TA 的手机动态
        phone_resp = await client.post(f"/api/companions/{char_id}/phone/refresh", headers=headers)
        assert phone_resp.status_code == 200, phone_resp.text
        assert phone_resp.json()["phone"]["currentActivity"]

        # 9. 移出好友后确认原角色卡与酒馆剧情会话完整保留
        del_resp = await client.delete(f"/api/companions/{char_id}", headers=headers)
        assert del_resp.status_code == 200
        with SessionLocal() as db:
            assert db.get(Character, char_id) is not None
            assert db.get(ChatSession, chat_id) is not None
