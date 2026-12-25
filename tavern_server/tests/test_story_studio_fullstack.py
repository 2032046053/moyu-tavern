import pytest
import httpx

from app.core.database import Base, SessionLocal, engine, run_lightweight_migrations
from app.core.security import create_access_token, hash_password
from app.engine.story_studio import (
    apply_story_state_patch,
    build_group_director_prompt,
    compile_prompt_ast,
    default_story_state,
    diff_worldline_messages,
    extract_story_state_tag,
    rollback_story_state,
    select_group_speakers,
)
from app.main import app
from app.models.entities import Character, User


def test_story_studio_pure_engine_algorithms():
    """单元测试：覆盖上下文编译器 AST、剧情状态提取/回滚、世界线 Diff、多角色群聊选角。"""
    # 1. 上下文编译器：锁定/排除/超预算截断模拟
    blocks = [
        {
            "blockId": "character_card",
            "sourceType": "character",
            "title": "角色设定",
            "role": "system",
            "content": "林晚设定" * 100,
            "priority": 100,
            "canExclude": False,
            "canLock": True,
            "defaultLocked": True,
        },
        {
            "blockId": "worldbook_dynamic",
            "sourceType": "worldbook_dynamic",
            "title": "动态世界书",
            "role": "system",
            "content": "钟楼秘密" * 120,
            "priority": 86,
            "canExclude": True,
            "canLock": True,
            "defaultLocked": False,
        },
        {
            "blockId": "history_1",
            "sourceType": "history",
            "title": "旧楼层",
            "role": "user",
            "content": "很早之前的对话" * 300,
            "priority": 45,
            "canExclude": True,
            "canLock": True,
            "defaultLocked": False,
        },
        {
            "blockId": "history_2",
            "sourceType": "history",
            "title": "最新楼层",
            "role": "user",
            "content": "今晚我们去哪？",
            "priority": 90,
            "canExclude": False,
            "canLock": True,
            "defaultLocked": True,
        },
    ]
    ast = compile_prompt_ast(
        blocks,
        target_limit_tokens=1024,
        config={"excludedBlockIds": ["worldbook_dynamic"], "lockedBlockIds": []},
    )
    wb_blk = next(b for b in ast["blocks"] if b["blockId"] == "worldbook_dynamic")
    assert wb_blk["excluded"] is True
    h1_blk = next(b for b in ast["blocks"] if b["blockId"] == "history_1")
    assert h1_blk["truncated"] is True
    assert h1_blk["droppedReason"] == "exceeds_token_budget"
    assert ast["usedTokens"] <= 1024

    # 2. 结构化剧情状态：标签提取 + 增量更新 + 版本回溯
    cleaned, patch = extract_story_state_tag(
        '她悄悄递来一把黄铜钥匙。\n<story_state>{"trustDelta":8,"location":"钟楼顶层","addItems":["黄铜钥匙"],"addQuests":["开启密室"]}</story_state>'
    )
    assert cleaned == "她悄悄递来一把黄铜钥匙。"
    assert patch is not None and patch["trustDelta"] == 8

    st0 = default_story_state(initial_location="酒馆大厅", initial_affinity=65)
    st1, diff1 = apply_story_state_patch(st0, patch, source="ai", message_id="m1")
    assert st1["version"] == 2
    assert st1["variables"]["trust"] == 58
    assert st1["variables"]["location"] == "钟楼顶层"
    assert "黄铜钥匙" in st1["variables"]["inventory"]
    assert "开启密室" in st1["variables"]["activeQuests"]
    assert len(diff1) >= 3

    st2, _ = apply_story_state_patch(
        st1,
        {"trustDelta": -20, "removeItems": ["黄铜钥匙"], "completeQuests": ["开启密室"]},
        source="user",
    )
    assert st2["version"] == 3
    assert st2["variables"]["trust"] == 38
    assert "黄铜钥匙" not in st2["variables"]["inventory"]

    st_rb, rb_diff = rollback_story_state(st2, target_version=2)
    assert st_rb["variables"]["trust"] == 58
    assert "黄铜钥匙" in st_rb["variables"]["inventory"]
    assert len(rb_diff) >= 1

    # 3. 世界线并排 Diff
    diff_res = diff_worldline_messages(
        [
            {"id": "1", "seq": 1, "role": "assistant", "content": "欢迎来到酒馆"},
            {"id": "2", "seq": 2, "role": "user", "content": "走左边的门"},
            {"id": "3", "seq": 3, "role": "assistant", "content": "你推开了密室"},
        ],
        [
            {"id": "1", "seq": 1, "role": "assistant", "content": "欢迎来到酒馆"},
            {"id": "2b", "seq": 2, "role": "user", "content": "走右边的门"},
        ],
    )
    assert diff_res["commonPrefixCount"] == 1
    assert diff_res["divergenceCount"] == 2

    # 4. 多角色群聊选角 & 导演提示词
    members = [
        {"id": "c1", "name": "林晚", "title": "酒馆老板", "tags": ["温柔", "调酒"]},
        {"id": "c2", "name": "星野奏", "title": "乐队主唱", "tags": ["音乐", "吉他"]},
        {"id": "c3", "name": "卡蜜拉", "title": "夜魅怪盗", "tags": ["潜行", "宝石"]},
    ]
    cfg = {
        "enabled": True,
        "memberCharacterIds": ["c1", "c2", "c3"],
        "turnPolicy": "contextual",
        "mutedCharacterIds": ["c3"],
        "nextTurnIndex": 0,
    }
    picked, _ = select_group_speakers(cfg, members, user_text="@星野奏 今晚唱什么歌？")
    assert len(picked) == 1 and picked[0]["id"] == "c2"

    all_cfg = {**cfg, "turnPolicy": "all_reply"}
    picked_all, _ = select_group_speakers(all_cfg, members, user_text="大家怎么看？")
    assert [p["id"] for p in picked_all] == ["c1", "c2"]  # c3 被静音旁观

    director_txt = build_group_director_prompt(
        speaker=members[1],
        all_members=members,
        muted_ids=["c3"],
        user_name="旅人",
        director_instruction="保持轻快气氛",
    )
    assert "星野奏" in director_txt and "卡蜜拉" in director_txt and "保持轻快气氛" in director_txt


@pytest.mark.asyncio
async def test_story_studio_fullstack_api_endpoints():
    """端到端集成测试：一次性验证上下文编译器、剧情状态档案、世界线分支树/Diff/合并与群聊剧场全套接口。"""
    Base.metadata.create_all(bind=engine)
    run_lightweight_migrations()

    import uuid as _uuid

    suffix = _uuid.uuid4().hex[:8]
    with SessionLocal() as db:
        user = User(
            email=f"studio_fullstack_{suffix}@moyu.test",
            password_hash=hash_password("StudioPass123!"),
            nickname="剧情导演",
            is_active=True,
            llm_channel_mode="custom",
        )
        db.add(user)
        db.flush()

        c1 = Character(
            owner_id=user.id,
            name=f"工坊测试·林晚_{suffix}",
            title="首席调酒师",
            system_persona="温柔聪慧的酒馆主理人。",
            opening_message="夜色正好，欢迎回到墨屿酒馆。",
            initial_location="吧台角落",
            initial_affinity=66,
        )
        c2 = Character(
            owner_id=user.id,
            name=f"工坊测试·星野_{suffix}",
            title="驻唱主唱",
            system_persona="元气直球的吉他主唱。",
            opening_message="音箱调好了！",
            initial_location="舞台边",
            initial_affinity=62,
        )
        db.add_all([c1, c2])
        db.commit()
        db.refresh(user)
        db.refresh(c1)
        db.refresh(c2)
        token = create_access_token(user.id, token_version=int(user.token_version or 0))
        c1_id, c2_id = c1.id, c2.id
        c1_name = c1.name

    headers = {"Authorization": f"Bearer {token}"}
    async with httpx.AsyncClient(
        transport=httpx.ASGITransport(app=app),
        base_url="http://test",
    ) as client:
        # 1. 打开会话
        open_res = await client.get(f"/api/chats/by-character/{c1_id}", headers=headers)
        assert open_res.status_code == 200, open_res.text
        chat_id = open_res.json()["chat"]["id"]
        first_msg_id = open_res.json()["messages"][0]["id"]

        # 2. 上下文编译器：模拟编译 + 保存配置
        comp_res = await client.post(
            f"/api/chats/{chat_id}/context-compiler/compile",
            json={"simulateLimitTokens": 32768},
            headers=headers,
        )
        assert comp_res.status_code == 200, comp_res.text
        comp_data = comp_res.json()
        assert comp_data["targetLimitTokens"] == 32768
        assert len(comp_data["blocks"]) >= 2

        save_comp = await client.put(
            f"/api/chats/{chat_id}/context-compiler/config",
            json={
                "excludedBlockIds": ["memory_summary"],
                "lockedBlockIds": ["character_card"],
                "authorNote": "请保持悬疑电影般的冷峻氛围。",
                "authorNoteDepth": 1,
            },
            headers=headers,
        )
        assert save_comp.status_code == 200, save_comp.text
        assert any(b["blockId"] == "author_note" for b in save_comp.json()["blocks"])

        # 3. 结构化剧情状态：读取 + 更新 + 回滚
        st_get = await client.get(f"/api/chats/{chat_id}/story-state", headers=headers)
        assert st_get.status_code == 200
        assert st_get.json()["storyState"]["variables"]["location"] == "吧台角落"

        st_put = await client.put(
            f"/api/chats/{chat_id}/story-state",
            json={
                "trust": 82,
                "location": "天台雨夜",
                "addItems": ["银色怀表"],
                "addQuests": ["调查失踪的唱片"],
                "custom": {"秘密暗号": "星海"},
            },
            headers=headers,
        )
        assert st_put.status_code == 200, st_put.text
        v2 = st_put.json()["storyState"]["version"]
        assert st_put.json()["storyState"]["variables"]["trust"] == 82
        assert "银色怀表" in st_put.json()["storyState"]["variables"]["inventory"]

        st_put2 = await client.put(
            f"/api/chats/{chat_id}/story-state",
            json={"trust": 40, "removeItems": ["银色怀表"]},
            headers=headers,
        )
        assert st_put2.status_code == 200
        assert st_put2.json()["storyState"]["variables"]["trust"] == 40

        st_rb = await client.post(
            f"/api/chats/{chat_id}/story-state/rollback",
            json={"targetVersion": v2},
            headers=headers,
        )
        assert st_rb.status_code == 200, st_rb.text
        assert st_rb.json()["storyState"]["variables"]["trust"] == 82
        assert "银色怀表" in st_rb.json()["storyState"]["variables"]["inventory"]

        # 4. 节点级世界线分支树：分叉 -> 改写分支 -> 双线并排 Diff -> 合并回主线 -> 删除测试分支
        fork_res = await client.post(
            f"/api/chats/{chat_id}/worldlines/fork",
            json={
                "name": "暗夜推理线",
                "tag": "悬疑",
                "summary": "从开场白分叉探索另一条线索",
                "forkFromMessageId": first_msg_id,
                "switchImmediately": True,
            },
            headers=headers,
        )
        assert fork_res.status_code == 200, fork_res.text
        fork_id = fork_res.json()["createdWorldlineId"]
        fork_first_msg_id = fork_res.json()["messages"][0]["id"]

        # 修改暗夜线首楼内容制造差异
        patch_msg = await client.patch(
            f"/api/messages/{fork_first_msg_id}",
            json={"content": "暗夜线专属开场：雷雨敲打着酒馆的彩色玻璃窗。"},
            headers=headers,
        )
        assert patch_msg.status_code == 200

        diff_res = await client.post(
            f"/api/chats/{chat_id}/worldlines/diff",
            json={"leftWorldlineId": "main", "rightWorldlineId": fork_id},
            headers=headers,
        )
        assert diff_res.status_code == 200, diff_res.text
        assert diff_res.json()["divergenceCount"] >= 1

        # 切回主线并把暗夜线第 1 楼合并带回主线
        sw_res = await client.post(
            f"/api/chats/{chat_id}/worldlines/main/switch",
            headers=headers,
        )
        assert sw_res.status_code == 200
        merge_res = await client.post(
            f"/api/chats/{chat_id}/worldlines/merge-node",
            json={"sourceWorldlineId": fork_id, "seq": 1},
            headers=headers,
        )
        assert merge_res.status_code == 200, merge_res.text
        merged_branches = merge_res.json()["messages"][0]["branches"]
        assert any("暗夜线专属开场" in b for b in merged_branches)

        del_res = await client.delete(
            f"/api/chats/{chat_id}/worldlines/{fork_id}",
            headers=headers,
        )
        assert del_res.status_code == 200

        # 5. 多角色群聊剧场：配置双角色 + 导演式触发轮流发言
        grp_put = await client.put(
            f"/api/chats/{chat_id}/group",
            json={
                "enabled": True,
                "memberCharacterIds": [c1_id, c2_id],
                "turnPolicy": "all_reply",
                "mutedCharacterIds": [],
            },
            headers=headers,
        )
        assert grp_put.status_code == 200, grp_put.text
        assert len(grp_put.json()["members"]) == 2

        turn_res = await client.post(
            f"/api/chats/{chat_id}/group/turn",
            json={
                "content": "大家今晚有什么演出计划？",
                "mentionedCharacterIds": [],
                "directorInstruction": "先由第一位接话",
            },
            headers=headers,
        )
        assert turn_res.status_code == 200, turn_res.text
        turn_data = turn_res.json()
        assert turn_data["speaker"]["id"] == c1_id
        assert turn_data["remainingSpeakerIds"] == [c2_id]
        assert turn_data["assistantMessage"]["speakerCharacterId"] == c1_id
        assert turn_data["assistantMessage"]["speakerName"] == c1_name

        # 6. 同一张角色卡开启新聊天（归档当前对话 + 保留世界书/预设 + 随时切回主线 + 不归档直接重开）
        # 先往当前线追加一条标记内容，便于验证归档后主线完好无损
        pre_msgs_res = await client.get(f"/api/chats/by-character/{c1_id}", headers=headers)
        assert pre_msgs_res.status_code == 200
        pre_first_id = pre_msgs_res.json()["messages"][0]["id"]
        await client.patch(
            f"/api/messages/{pre_first_id}",
            json={"content": "旧主线珍贵回忆：窗外正飘着初雪。"},
            headers=headers,
        )

        # 修改温度验证开启新聊天后会保留当前会话参数
        await client.patch(
            f"/api/chats/{chat_id}/settings",
            json={"temperature": 1.15},
            headers=headers,
        )

        new_chat_res = await client.post(
            f"/api/chats/{chat_id}/new-chat",
            json={"title": "全新平行初遇", "archiveCurrent": True, "openingBranchIndex": 0},
            headers=headers,
        )
        assert new_chat_res.status_code == 200, new_chat_res.text
        new_data = new_chat_res.json()
        new_wl_id = new_data["createdWorldlineId"]
        assert new_data["activeWorldlineId"] == new_wl_id
        assert len(new_data["messages"]) == 1
        new_opening_text = new_data["messages"][0]["branches"][
            new_data["messages"][0].get("activeBranchIndex", 0)
        ]
        assert "夜色正好，欢迎回到墨屿酒馆" in new_opening_text
        assert "旧主线珍贵回忆" not in new_opening_text

        # 验证原有温度配置未被重置
        after_open = await client.get(f"/api/chats/by-character/{c1_id}", headers=headers)
        assert after_open.status_code == 200
        assert abs(after_open.json()["chat"]["temperature"] - 1.15) < 1e-6

        # 切回原 main 世界线，确认旧对话原封不动被归档保留
        back_main = await client.post(
            f"/api/chats/{chat_id}/worldlines/main/switch",
            headers=headers,
        )
        assert back_main.status_code == 200, back_main.text
        assert any(
            "旧主线珍贵回忆" in " ".join(m.get("branches") or [])
            for m in back_main.json()["messages"]
        )

        # 再切回新聊天线并验证 archiveCurrent=False 直接就地清空重开（不新增世界线）
        await client.post(
            f"/api/chats/{chat_id}/worldlines/{new_wl_id}/switch",
            headers=headers,
        )
        before_count = len((await client.get(f"/api/chats/{chat_id}/worldlines", headers=headers)).json()["worldlines"])
        reset_res = await client.post(
            f"/api/chats/{chat_id}/new-chat",
            json={"archiveCurrent": False, "openingBranchIndex": 0},
            headers=headers,
        )
        assert reset_res.status_code == 200, reset_res.text
        assert len(reset_res.json()["worldlines"]) == before_count
        assert len(reset_res.json()["messages"]) == 1
