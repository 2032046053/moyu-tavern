import pytest
from fastapi.testclient import TestClient

from app.core.database import Base, SessionLocal, engine
from app.core.security import create_access_token, hash_password
from app.engine.history_memory import build_history_memory_with_hits
from app.engine.lorebook_engine import simulate_lorebook_entries
from app.main import app
from app.models.entities import OfficialModel, User


def test_simulate_lorebook_entries_recursive_and_budget():
    entries = [
        {
            "id": "e1",
            "title": "常驻世界观",
            "keywords": "常驻",
            "content": "这是一座悬浮在云海之上的机械浮空城。",
            "isConstant": True,
            "order": 10,
        },
        {
            "id": "e2",
            "title": "飞空艇港口",
            "keywords": "港口, 飞空艇",
            "content": "第七港口停泊着皇家海军的红隼号。",
            "isConstant": False,
            "order": 20,
        },
        {
            "id": "e3",
            "title": "红隼号舰长",
            "keywords": "红隼号",
            "content": "红隼号现任舰长是艾琳娜上校，性格冷静果断。",
            "isConstant": False,
            "order": 30,
        },
        {
            "id": "e4",
            "title": "超大设定被预算跳过",
            "keywords": "港口",
            "content": "超长设定内容" * 300,
            "isConstant": False,
            "order": 40,
        },
    ]
    res = simulate_lorebook_entries(
        entries,
        "我们今晚去第七港口看看吧。",
        max_recursion_depth=2,
        token_budget=500,
    )
    matched_ids = [m["id"] for m in res["matchedEntries"]]
    assert "e1" in matched_ids
    assert "e2" in matched_ids
    assert "e3" in matched_ids  # 递归命中：e2 内容触发 e3
    e3_item = next(m for m in res["matchedEntries"] if m["id"] == "e3")
    assert e3_item["recursionDepth"] == 1
    assert e3_item["zone"] == "dynamic"
    assert res["staticCount"] == 1
    assert res["dynamicCount"] == 2
    assert any(s["id"] == "e4" for s in res["skippedEntries"])


def test_build_history_memory_with_hits_returns_structured_items():
    archived = [
        {"role": "user", "content": "还记得我们约定在钟楼见面吗？"},
        {"role": "assistant", "content": "当然记得，我会带着那把铜钥匙准时赴约。"},
        {"role": "user", "content": "今天天气真不错，适合喝一杯热可可。"},
    ]
    text, hits = build_history_memory_with_hits(archived, "钟楼的约定和钥匙", 400)
    assert "钟楼" in text or "钥匙" in text
    assert len(hits) >= 1
    assert all("excerpt" in h and "source" in h and "role" in h for h in hits)


def test_worldbook_simulate_and_chat_estimate_api():
    Base.metadata.create_all(bind=engine)
    with SessionLocal() as db:
        user = db.query(User).filter(User.email == "p0_tester@moyu.test").first()
        if not user:
            user = User(
                email="p0_tester@moyu.test",
                password_hash=hash_password("TestPass123!"),
                nickname="P0测试员",
                is_active=True,
            )
            db.add(user)
            db.commit()
            db.refresh(user)
        user.llm_channel_mode = "custom"
        user.official_model_id = ""
        user.wallet_balance = 0.000001
        om = db.get(OfficialModel, "om_p0_test")
        if not om:
            om = OfficialModel(
                id="om_p0_test",
                display_name="P0测试计量模型",
                model_name="gemini-2.5-flash",
                base_url="https://example.com/v1",
                api_key="sk-test",
                context_limit_tokens=32768,
                input_price_per_m=2.0,
                cached_input_price_per_m=0.5,
                output_price_per_m=8.0,
                is_enabled=True,
            )
            db.add(om)
        db.commit()
        user_id = user.id
        token = create_access_token(user.id, token_version=int(user.token_version or 0))
    headers = {"Authorization": f"Bearer {token}"}

    with TestClient(app) as client:
        # 1. 导入世界书并运行 /{book_id}/simulate & /simulate
        imp = client.post(
            "/api/worldbooks/import",
            headers=headers,
            json={
                "title": "P0 模拟测试书",
                "entries": [
                    {
                        "title": "银月酒馆",
                        "keywords": "银月, 酒馆",
                        "content": "银月酒馆每晚十点供应星尘麦酒。",
                        "isConstant": False,
                    }
                ],
            },
        )
        assert imp.status_code == 200, imp.text
        book_id = imp.json()["worldbook"]["id"]

        sim = client.post(
            f"/api/worldbooks/{book_id}/simulate",
            headers=headers,
            json={"scanText": "今晚去银月酒馆喝一杯"},
        )
        assert sim.status_code == 200, sim.text
        sim_data = sim.json()
        assert sim_data["dynamicCount"] == 1
        assert sim_data["matchedEntries"][0]["matchedKeyword"] in ("银月", "酒馆")

        adhoc = client.post(
            "/api/worldbooks/simulate",
            headers=headers,
            json={
                "scanText": "查看星辰罗盘",
                "entries": [
                    {
                        "title": "星辰罗盘",
                        "keywords": "星辰罗盘",
                        "content": "指向北极星的古老仪器。",
                    }
                ],
            },
        )
        assert adhoc.status_code == 200, adhoc.text
        assert adhoc.json()["dynamicCount"] == 1

        # 2. 创建测试角色并调用 /api/chats/{char_id}/estimate（先 custom，再 official）
        char_resp = client.post(
            "/api/characters",
            headers=headers,
            json={
                "name": "测试向导",
                "title": "向导",
                "openingMessage": "你好，旅人。",
                "systemPersona": "温柔耐心的酒馆向导。",
            },
        )
        assert char_resp.status_code == 200, char_resp.text
        char_id = char_resp.json()["character"]["id"]
        sess_resp = client.get(f"/api/chats/by-character/{char_id}", headers=headers)
        assert sess_resp.status_code == 200, sess_resp.text
        chat_id = sess_resp.json()["chat"]["id"]

        est_free = client.post(
            f"/api/chats/{chat_id}/estimate",
            headers=headers,
            json={"draftText": "我想打听一下银月酒馆的消息"},
        )
        assert est_free.status_code == 200, est_free.text
        assert est_free.json()["isMetered"] is False
        assert est_free.json()["canAfford"] is True

        # 切换到 official 模型并测试余额不足预估
        with SessionLocal() as db:
            u = db.get(User, user_id)
            u.llm_channel_mode = "official"
            u.official_model_id = "om_p0_test"
            u.wallet_balance = 0.000001
            db.commit()

        est_official = client.post(
            f"/api/chats/{chat_id}/estimate",
            headers=headers,
            json={"draftText": "我想打听一下银月酒馆的消息", "maxOutputTokens": 4096},
        )
        assert est_official.status_code == 200, est_official.text
        ed = est_official.json()
        assert ed["isMetered"] is True
        assert ed["modelDisplayName"] == "P0测试计量模型"
        assert ed["maxCost"] > 0
        assert ed["canAfford"] is False
