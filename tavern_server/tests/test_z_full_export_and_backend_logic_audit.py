"""专项回归测试：全量无截断剧情导出（含多世界线）+ 后端 10 项逻辑漏洞修复验证。"""
from __future__ import annotations

import asyncio
import json
import uuid

from fastapi.testclient import TestClient
from sqlalchemy import select

from app.api import companion_group_routes, play_modes_routes
from app.core.database import SessionLocal
from app.main import app
from app.models.entities import (
    ArchivedMemoryBlock,
    Character,
    ChatCheckpoint,
    ChatMessageEntity,
    ChatSession,
    CompanionFriend,
    OfficialModel,
    PromptPreset,
    User,
    WalletHold,
    WorldbookPackage,
)


def _register_user(client: TestClient, prefix: str = "audit") -> tuple[dict[str, str], str]:
    email = f"{prefix}_{uuid.uuid4().hex[:8]}@example.com"
    resp = client.post(
        "/api/auth/register",
        json={"email": email, "password": "Password123!", "nickname": f"{prefix}旅人"},
    )
    assert resp.status_code == 200, resp.text
    data = resp.json()
    return {"Authorization": f"Bearer {data['accessToken']}"}, data["user"]["id"]


def _create_char(client: TestClient, headers: dict[str, str], name: str = "测试旅伴") -> str:
    resp = client.post(
        "/api/characters",
        headers=headers,
        json={
            "name": name,
            "title": "测试副标题",
            "openingMessage": "开场白第一幕。",
            "systemPersona": "温柔可靠的测试角色。",
        },
    )
    assert resp.status_code == 200, resp.text
    return resp.json()["character"]["id"]


def test_export_full_bypasses_pagination_and_supports_worldlines():
    """验证 /export-full 与 /export-jsonl 绕过分页窗口完整导出全部 150 幕、任意历史世界线与全世界线合集。"""
    with TestClient(app) as client:
        headers, _uid = _register_user(client, "expfull")
        char_id = _create_char(client, headers, "长篇主角")
        open_res = client.get(f"/api/chats/by-character/{char_id}", headers=headers)
        assert open_res.status_code == 200
        chat_id = open_res.json()["chat"]["id"]

        # 在数据库中补齐到 150 幕（seq 1..150），并包含群聊 speakerName
        with SessionLocal() as db:
            for seq in range(2, 151):
                role = "user" if seq % 2 == 0 else "assistant"
                meta = {"speakerName": "副角色·霜刃"} if (role == "assistant" and seq % 5 == 0) else {}
                db.add(
                    ChatMessageEntity(
                        chat_id=chat_id,
                        seq=seq,
                        role=role,
                        branches_json=json.dumps([f"第 {seq} 幕完整剧情正文内容"], ensure_ascii=False),
                        active_branch_index=0,
                        status="done",
                        meta_json=json.dumps(meta, ensure_ascii=False),
                    )
                )
            db.commit()

        # 普通聊天进房分页接口 limit=30 只返回最后 30 幕且 hasMore=True
        paged = client.get(f"/api/chats/by-character/{char_id}?limit=30", headers=headers)
        assert paged.status_code == 200
        assert len(paged.json()["messages"]) == 30
        assert paged.json()["hasMore"] is True
        assert paged.json()["totalMessages"] == 150

        # 从第 10 幕分叉第二条世界线并切换过去
        with SessionLocal() as db:
            m10 = db.scalar(
                select(ChatMessageEntity).where(
                    ChatMessageEntity.chat_id == chat_id,
                    ChatMessageEntity.seq == 10,
                )
            )
            assert m10 is not None
            m10_id = m10.id
        fork_res = client.post(
            f"/api/chats/{chat_id}/worldlines/fork",
            headers=headers,
            json={"name": "支线IF", "forkFromMessageId": m10_id, "switchImmediately": True},
        )
        assert fork_res.status_code == 200, fork_res.text
        branch_wl_id = fork_res.json()["createdWorldlineId"]

        # 1) 导出当前活跃支线（10 幕）
        exp_active = client.get(f"/api/chats/{chat_id}/export-full", headers=headers)
        assert exp_active.status_code == 200
        assert exp_active.json()["selectedWorldlineId"] == branch_wl_id
        assert exp_active.json()["totalMessages"] == 10
        assert len(exp_active.json()["messages"]) == 10

        # 2) 直接指定导出主线 main（完整 150 幕无截断，且保留群聊 speakerName）
        exp_main = client.get(f"/api/chats/{chat_id}/export-full?worldlineId=main", headers=headers)
        assert exp_main.status_code == 200
        main_data = exp_main.json()
        assert main_data["totalMessages"] == 150
        assert len(main_data["messages"]) == 150
        assert main_data["messages"][0]["seq"] == 1
        assert main_data["messages"][-1]["seq"] == 150
        assert "第 150 幕完整剧情正文内容" in main_data["messages"][-1]["branches"][0]
        assert main_data["messages"][4]["speakerName"] == "副角色·霜刃"

        # 3) 导出全部世界线合集（main 150 + branch 10 = 160 幕，2 卷）
        exp_all = client.get(f"/api/chats/{chat_id}/export-full?worldlineId=all", headers=headers)
        assert exp_all.status_code == 200
        all_data = exp_all.json()
        assert all_data["selectedWorldlineId"] == "all"
        assert len(all_data["volumes"]) == 2
        assert all_data["totalMessages"] == 160
        assert len(all_data["messages"]) == 160

        # 4) 服务端 JSONL 导出同样支持 worldlineId=main 全量 150 幕（1 行头 + 150 行消息 = 151 行）
        jsonl_resp = client.get(f"/api/chats/{chat_id}/export-jsonl?worldlineId=main", headers=headers)
        assert jsonl_resp.status_code == 200
        lines = [ln for ln in jsonl_resp.text.splitlines() if ln.strip()]
        assert len(lines) == 151


def test_play_llm_fixes_friend_config_and_detached_user(monkeypatch):
    """验证 _run_play_llm 修复传入 friend 时缺失 character 参数的 TypeError，以及 use_tavern_model 脱库快照不再报 DetachedInstanceError。"""
    with TestClient(app) as client:
        headers, user_id = _register_user(client, "playfix")
        char_id = _create_char(client, headers, "玩伴小星")
        add_res = client.post(
            "/api/companions",
            headers=headers,
            json={"characterId": char_id},
        )
        assert add_res.status_code == 200, add_res.text

        seen_users: list = []

        async def _fake_stream(messages, **kwargs):
            u = kwargs.get("user")
            # 访问属性确保不是已过期的脱库 SQLAlchemy ORM 实例
            seen_users.append((getattr(u, "id", ""), getattr(u, "custom_llm_api_key", "")))
            yield "真实大模型生成的内容"

        monkeypatch.setattr(play_modes_routes, "stream_llm_completion", _fake_stream)

        with SessionLocal() as db:
            u = db.get(User, user_id)
            assert u is not None
            u.llm_channel_mode = "custom"
            u.custom_llm_base_url = "https://api.example.com/v1"
            u.custom_llm_api_key = "sk-play-ok"
            u.custom_llm_model = "gpt-4o-mini"
            db.commit()
            friend = db.scalar(
                select(CompanionFriend).where(
                    CompanionFriend.user_id == user_id,
                    CompanionFriend.character_id == char_id,
                )
            )
            assert friend is not None

            out_friend = asyncio.run(
                play_modes_routes._run_play_llm(
                    db,
                    u,
                    [{"role": "user", "content": "测试伴侣玩法"}],
                    friend=friend,
                )
            )
            assert out_friend == "真实大模型生成的内容"

            out_tavern = asyncio.run(
                play_modes_routes._run_play_llm(
                    db,
                    u,
                    [{"role": "user", "content": "测试主酒馆续写"}],
                    use_tavern_model=True,
                )
            )
            assert out_tavern == "真实大模型生成的内容"

        assert len(seen_users) == 2
        assert seen_users[0] == (user_id, "sk-play-ok")
        assert seen_users[1] == (user_id, "sk-play-ok")


def test_companion_group_releases_leftover_wallet_holds_on_early_break(monkeypatch):
    """验证群聊多角色回复因气泡数提前达到 6 条跳出循环时，未发言角色的预扣 WalletHold 必须全部释放。"""
    with TestClient(app) as client:
        headers, user_id = _register_user(client, "grphold")
        c1 = _create_char(client, headers, "角色甲")
        c2 = _create_char(client, headers, "角色乙")
        c3 = _create_char(client, headers, "角色丙")
        for cid in (c1, c2, c3):
            client.post("/api/companions", headers=headers, json={"characterId": cid})

        grp_res = client.post(
            "/api/companion/groups",
            headers=headers,
            json={"name": "测试三人行", "characterIds": [c1, c2, c3]},
        )
        assert grp_res.status_code == 200, grp_res.text
        group_id = grp_res.json()["group"]["id"]

        om_id = f"om_grp_{uuid.uuid4().hex[:8]}"
        with SessionLocal() as db:
            u = db.get(User, user_id)
            assert u is not None
            u.wallet_balance = 20.0
            u.llm_channel_mode = "official"
            u.official_model_id = om_id
            db.add(
                OfficialModel(
                    id=om_id,
                    display_name="群聊计量模型",
                    base_url="https://api.example.com/v1",
                    api_key="sk-grp-test",
                    model_name="gpt-4o-mini",
                    input_price_per_m=10.0,
                    output_price_per_m=30.0,
                    is_enabled=True,
                )
            )
            db.commit()

        # 每位角色各产出 3 条气泡 -> 前 2 位角色即满 6 条上限，第 3 位角色被 break 跳过
        async def _fake_group_stream(messages, **kwargs):
            yield "气泡一\n气泡二\n气泡三"

        monkeypatch.setattr(companion_group_routes, "stream_llm_completion", _fake_group_stream)

        try:
            send_res = client.post(
                f"/api/companion/groups/{group_id}/send",
                headers=headers,
                json={"content": "大家一起聊聊吧！", "replyMode": "all"},
            )
            assert send_res.status_code == 200, send_res.text
            with SessionLocal() as db:
                leftover_holds = db.scalars(
                    select(WalletHold).where(WalletHold.user_id == user_id)
                ).all()
                assert leftover_holds == [], f"存在未释放的钱包暂扣：{leftover_holds}"
        finally:
            with SessionLocal() as db:
                om = db.get(OfficialModel, om_id)
                if om is not None:
                    db.delete(om)
                    db.commit()


def test_checkpoint_restore_preserves_meta_story_state_and_cleans_archive():
    """验证存档与读档完整保留消息 metaJson（插画/发言人）、storyState、mvuState，并递增 memory_version 且清理旧归档记忆。"""
    with TestClient(app) as client:
        headers, _uid = _register_user(client, "cpmeta")
        char_id = _create_char(client, headers, "存档角色")
        chat_id = client.get(f"/api/chats/by-character/{char_id}", headers=headers).json()["chat"]["id"]

        with SessionLocal() as db:
            sess = db.get(ChatSession, chat_id)
            assert sess is not None
            sess.story_state_json = json.dumps({"version": 3, "variables": {"gold": 888, "location": "古堡"}})
            sess.mvu_state_json = json.dumps({"stat_data": {"hp": 95}})
            first_msg = db.scalar(
                select(ChatMessageEntity).where(ChatMessageEntity.chat_id == chat_id)
            )
            assert first_msg is not None
            first_msg.meta_json = json.dumps(
                {"speakerName": "古堡管家", "illustrations": [{"id": "cg1", "url": "/uploads/cg1.png"}]},
                ensure_ascii=False,
            )
            db.commit()

        cp_res = client.post(
            f"/api/chats/{chat_id}/checkpoints",
            headers=headers,
            json={"title": "古堡节点"},
        )
        assert cp_res.status_code == 200
        cp_id = cp_res.json()["checkpoint"]["id"]

        # 推进并篡改会话状态 + 插入一条后续归档记忆
        with SessionLocal() as db:
            sess = db.get(ChatSession, chat_id)
            assert sess is not None
            ver_before = int(sess.memory_version or 0)
            sess.story_state_json = json.dumps({"version": 9, "variables": {"gold": 0, "location": "废墟"}})
            sess.mvu_state_json = json.dumps({"stat_data": {"hp": 10}})
            db.add(
                ArchivedMemoryBlock(
                    chat_id=chat_id,
                    block_index=0,
                    source_digest="stale_digest_hash",
                    summary="旧世界线脏摘要",
                )
            )
            db.commit()

        restore_res = client.post(
            f"/api/chats/{chat_id}/checkpoints/{cp_id}/restore",
            headers=headers,
            json={"autoBackup": False},
        )
        assert restore_res.status_code == 200, restore_res.text
        restored_msgs = restore_res.json()["messages"]
        assert restored_msgs[0]["speakerName"] == "古堡管家"
        assert len(restored_msgs[0]["illustrations"]) == 1

        with SessionLocal() as db:
            sess = db.get(ChatSession, chat_id)
            assert sess is not None
            assert json.loads(sess.story_state_json)["variables"]["gold"] == 888
            assert json.loads(sess.mvu_state_json)["stat_data"]["hp"] == 95
            assert int(sess.memory_version or 0) > ver_before
            archives = db.scalars(
                select(ArchivedMemoryBlock).where(ArchivedMemoryBlock.chat_id == chat_id)
            ).all()
            assert archives == []


def test_regenerate_402_preserves_story_state_and_discount_estimate():
    """验证重生成遇 402 余额不足时不会误提交回滚会话剧情状态，且费用估算正确应用用户折扣率。"""
    with TestClient(app) as client:
        headers, user_id = _register_user(client, "regen402")
        char_id = _create_char(client, headers, "计费角色")
        chat_id = client.get(f"/api/chats/by-character/{char_id}", headers=headers).json()["chat"]["id"]

        om_id = f"om_reg_{uuid.uuid4().hex[:8]}"
        saved_story = json.dumps({"version": 4, "variables": {"gold": 500, "location": "钟楼"}})
        pre_story = json.dumps({"version": 1, "variables": {"gold": 100, "location": "大厅"}})
        with SessionLocal() as db:
            u = db.get(User, user_id)
            assert u is not None
            u.wallet_balance = 0.0
            u.discount_rate = 0.5
            u.llm_channel_mode = "official"
            u.official_model_id = om_id
            db.add(
                OfficialModel(
                    id=om_id,
                    display_name="高价测试模型",
                    base_url="https://api.example.com/v1",
                    api_key="sk-reg-test",
                    model_name="gpt-4o",
                    input_price_per_m=20.0,
                    output_price_per_m=60.0,
                    is_enabled=True,
                )
            )
            sess = db.get(ChatSession, chat_id)
            assert sess is not None
            sess.story_state_json = saved_story
            last_msg = db.scalar(
                select(ChatMessageEntity).where(ChatMessageEntity.chat_id == chat_id)
            )
            assert last_msg is not None
            last_msg.meta_json = json.dumps({"preTurnStoryStateJson": pre_story})
            db.commit()

        try:
            # 1) 402 余额不足重生成不得覆盖 story_state_json
            reg = client.post(f"/api/chats/{chat_id}/regenerate", headers=headers)
            assert reg.status_code == 402
            with SessionLocal() as db:
                sess = db.get(ChatSession, chat_id)
                assert sess is not None
                assert json.loads(sess.story_state_json)["variables"]["gold"] == 500

            # 2) estimate 折扣计算：maxCost 应为 reserveAmount 的 50%
            est = client.post(
                f"/api/chats/{chat_id}/estimate",
                headers=headers,
                json={"draftText": "测试折扣估算", "maxOutputTokens": 2000},
            )
            assert est.status_code == 200
            body = est.json()
            assert body["reserveAmount"] > 0
            assert abs(body["maxCost"] - round(body["reserveAmount"] * 0.5, 6)) < 1e-5
        finally:
            with SessionLocal() as db:
                om = db.get(OfficialModel, om_id)
                if om is not None:
                    db.delete(om)
                    db.commit()


def test_private_worldbook_idor_guard_and_cleanup_invariants():
    """验证私有世界书防越权绑定、损坏世界书 JSON 返回 400、删预设清会话引用与删角色清存档/伴侣孤儿数据。"""
    with TestClient(app) as client:
        headers_a, _uid_a = _register_user(client, "owner_a")
        headers_b, _uid_b = _register_user(client, "other_b")

        # 1) 畸形 JSON 导入世界书应返回 400 而非 500
        bad_wb = client.post(
            "/api/worldbooks/import",
            headers=headers_a,
            json={"rawJson": "{invalid-json!!!", "title": "坏世界书"},
        )
        assert bad_wb.status_code == 400

        # 2) 用户 A 导入一本私有世界书；用户 B 试图越权绑定或下载必须被拦截
        good_wb = client.post(
            "/api/worldbooks/import",
            headers=headers_a,
            json={
                "title": "A的绝密设定",
                "entries": [{"title": "秘密", "keywords": "暗号", "content": "TOP_SECRET_A"}],
                "shareToLibrary": False,
            },
        )
        assert good_wb.status_code == 200, good_wb.text
        priv_wb_id = good_wb.json()["worldbook"]["id"]

        dl_b = client.post(f"/api/worldbooks/{priv_wb_id}/download", headers=headers_b)
        assert dl_b.status_code == 403

        char_b = _create_char(client, headers_b, "B的角色")
        chat_b = client.get(f"/api/chats/by-character/{char_b}", headers=headers_b).json()["chat"]["id"]

        bind_b = client.put(
            f"/api/chats/{chat_b}/worldbooks",
            headers=headers_b,
            json={"bindings": [{"worldbookId": priv_wb_id, "enabled": True}]},
        )
        assert bind_b.status_code == 200
        assert all(item["worldbookId"] != priv_wb_id for item in bind_b.json()["boundWorldbooks"])

        patch_b = client.patch(
            f"/api/chats/{chat_b}/settings",
            headers=headers_b,
            json={"boundWorldbooks": [{"worldbookId": priv_wb_id, "enabled": True}]},
        )
        assert patch_b.status_code == 200
        with SessionLocal() as db:
            sb = db.get(ChatSession, chat_b)
            assert sb is not None
            assert priv_wb_id not in (sb.bound_worldbooks_json or "")

        # 3) 删除自定义预设同步清理 ChatSession.preset_id
        pr = client.post("/api/presets", headers=headers_b, json={"name": "临时测试预设"})
        assert pr.status_code == 200
        pid = pr.json()["preset"]["id"]
        client.patch(f"/api/chats/{chat_b}/settings", headers=headers_b, json={"presetId": pid})
        del_pr = client.delete(f"/api/presets/{pid}", headers=headers_b)
        assert del_pr.status_code == 200
        with SessionLocal() as db:
            sb = db.get(ChatSession, chat_b)
            assert sb is not None
            assert sb.preset_id == ""

        # 4) 删除自建角色时级联清理 ChatCheckpoint 与 CompanionFriend，零孤儿残留
        client.post(f"/api/chats/{chat_b}/checkpoints", headers=headers_b, json={"title": "待清理存档"})
        client.post("/api/companions", headers=headers_b, json={"characterId": char_b})
        del_ch = client.delete(f"/api/characters/{char_b}", headers=headers_b)
        assert del_ch.status_code == 200
        with SessionLocal() as db:
            assert db.scalars(select(ChatCheckpoint).where(ChatCheckpoint.character_id == char_b)).all() == []
            assert db.scalars(select(CompanionFriend).where(CompanionFriend.character_id == char_b)).all() == []
