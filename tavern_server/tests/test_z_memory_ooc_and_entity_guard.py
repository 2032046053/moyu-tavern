"""客户反馈专项回归测试：
1. Bug 1：故事中的人物被误识别为剧本/角色卡名称（如 VTB拍卖会）、机械前缀与垃圾实体标签；
2. Bug 2：玩家跳出角色与故事作者/导演（如泉此方/小此）的纯场外脑暴对话被误计入实际发生剧情与表格；
3. Bug 2 特殊情况：玩家向作者/导演规定后续写作要求（文风/人设/动机/禁区），须独立归类为 writing_directive 入库并长期生效，不混入已发生剧情；
4. 历史脏纪要一键清洗（/entries/sanitize）与 Checkpoint 无损往返。
"""

from __future__ import annotations

import asyncio
import json
import uuid
from types import SimpleNamespace
from unittest.mock import AsyncMock, patch

import pytest
from fastapi.testclient import TestClient

from app.core.database import SessionLocal
from app.engine.acu_sheets import build_acu_sql_fill_prompt
from app.engine.memory_vault import (
    ENTRY_KIND_STORY,
    ENTRY_KIND_WRITING_DIRECTIVE,
    build_extraction_prompt,
    build_offline_heuristic_entries,
    classify_meta_dialogue_turn,
    extract_clean_entities_from_story,
    extract_structured_story_tags,
    parse_identity_profile_text,
    sanitize_entry_payload,
)
from app.main import create_app
from app.models.entities import Character, ChatMemoryEntry, ChatMessageEntity, ChatSession, User
from app.services.memory_service import (
    backfill_memory_for_mode,
    extract_memory_for_range,
    fill_acu_sheets_sql_async,
    get_active_worldline_id,
    resolve_vault_memory_for_turn_async,
)


@pytest.fixture(scope="module")
def client():
    with TestClient(create_app()) as c:
        yield c


def _register_and_headers(client: TestClient, tag: str, nickname: str = "sssss") -> tuple[dict, str]:
    email = f"mv_ooc_{tag}_{uuid.uuid4().hex[:8]}@example.com"
    resp = client.post(
        "/api/auth/register",
        json={"email": email, "password": "Password123!", "nickname": nickname},
    )
    assert resp.status_code == 200, resp.text
    data = resp.json()
    return {"Authorization": f"Bearer {data['accessToken']}"}, data["user"]["id"]


def _create_char_and_chat(client: TestClient, headers: dict, name: str = "VTB拍卖会") -> tuple[str, str]:
    c_resp = client.post(
        "/api/characters",
        headers=headers,
        json={
            "name": name,
            "title": "群像剧情世界观卡",
            "systemPersona": "这是一个多角色互动剧本，主要出场人物有小糖、奶绿、小琳和猫猫店主。",
            "openingMessage": "午后的地下车库略显潮湿，小糖手里提着环保袋。",
        },
    )
    assert c_resp.status_code == 200, c_resp.text
    cid = c_resp.json()["character"]["id"]
    s_resp = client.get(f"/api/chats/by-character/{cid}", headers=headers)
    assert s_resp.status_code == 200, s_resp.text
    s_json = s_resp.json()
    return cid, (s_json.get("chatId") or (s_json.get("chat") or {}).get("id") or s_json["id"])


def _seed_messages(chat_id: str, pairs: list[tuple[str, str]]) -> None:
    with SessionLocal() as db:
        existing = db.query(ChatMessageEntity).filter(ChatMessageEntity.chat_id == chat_id).count()
        seq = existing + 1
        for role, content in pairs:
            db.add(
                ChatMessageEntity(
                    chat_id=chat_id,
                    seq=seq,
                    role=role,
                    branches_json=json.dumps([content], ensure_ascii=False),
                    active_branch_index=0,
                    status="done",
                )
            )
            seq += 1
        db.commit()


def test_01_story_characters_not_confused_with_card_title_or_quote_garbage():
    """复现客户截图 1：剧本卡名 VTB拍卖会、占位用户名 sssss 与整句对话严禁冒充人物与实体标签。"""
    dialogue = [
        {"seq": 85, "role": "user", "content": "继续跟着小糖和奶绿往地下车库走。"},
        {
            "seq": 86,
            "role": "assistant",
            "content": (
                "小糖没有再反对，起身去玄关拿了车钥匙和环保袋，跟着奶绿一起乘电梯下到地下车库。\n"
                "“怎么了，汤不合胃口？”\n"
                "“没有，汤很鲜。”奶绿抬起头，看了一眼阳台那几盆迎风摇晃的栀子花，"
                "“就是刚才在屋里待久了，总觉得胸口闷得慌。”"
            ),
        },
    ]

    entries = build_offline_heuristic_entries(
        dialogue,
        char_name="VTB拍卖会",
        user_name="sssss",
    )
    assert len(entries) == 1
    ent = entries[0]
    assert ent["entryKind"] == ENTRY_KIND_STORY
    assert "VTB拍卖会:" not in ent["summary"]
    assert "VTB拍卖会：" not in ent["summary"]
    assert "sssss" not in ent["summary"]

    # 真实人物应被准确提取，剧本卡名、乱码用户名和对话句子绝不能混入 entities/recallTags
    assert "小糖" in ent["entities"]
    assert "奶绿" in ent["entities"]
    assert "VTB拍卖会" not in ent["entities"]
    assert "sssss" not in ent["entities"]
    joined_tags = " ".join(ent["recallTags"])
    assert "VTB拍卖会" not in joined_tags
    assert "sssss" not in joined_tags
    assert "怎么了，汤不合胃口？" not in joined_tags
    assert "没有，汤很鲜。" not in joined_tags

    # 提取 Prompt 与 ACU SQL Prompt 都不再把 AI 回复标成 VTB拍卖会：
    ext_prompts = build_extraction_prompt(
        char_name="VTB拍卖会",
        user_name="sssss",
        dialogue_slice=dialogue,
        existing_entries=[],
        custom_tables=[],
    )
    assert "[楼层#86 · AI输出]" in ext_prompts[1]["content"]
    assert "VTB拍卖会：" not in ext_prompts[1]["content"]
    assert "严禁以卡代人" in ext_prompts[0]["content"]
    assert "writing_directive" in ext_prompts[0]["content"]

    acu_prompts = build_acu_sql_fill_prompt(
        sheets={
            "mate": {"type": "chatSheets", "version": 2},
            "sheet_npc": {
                "uid": "sheet_npc",
                "name": "登场人物",
                "sourceData": {"ddl": "CREATE TABLE npc (row_id INTEGER PRIMARY KEY, name TEXT NOT NULL);"},
                "content": [["row_id", "姓名"]],
                "updateConfig": {"updateFrequency": -1},
                "exportConfig": {"injectIntoWorldbook": True},
            },
        },
        recent_messages=dialogue,
        character_name="VTB拍卖会",
        user_name="sssss",
        writable_uids={"sheet_npc"},
    )
    assert "[楼层#86 · AI输出]" in acu_prompts[1]["content"]
    assert "[楼层#86 VTB拍卖会]" not in acu_prompts[1]["content"]
    assert "严禁以卡代人" in acu_prompts[0]["content"]
    assert "严禁将场外作者讨论与元叙事勘误写入剧情表" in acu_prompts[0]["content"]


def test_02_ooc_author_brainstorm_vs_writing_directive_vs_in_story_speech():
    """验证三态语义分类器：纯场外脑暴 -> ooc_chat；写作规定 -> writing_directive；剧情内角色台词 -> story。"""
    # 1) 客户截图 2/3 真实案例：跳出角色与泉此方/小此讨论脑暴备选副本
    u_ooc = "直接和小此对话 不错 这三个有动机了 再换几个副本"
    a_ooc = (
        "收到啦Master！既然前面那三个带着“赔钱危机”、“救自己人”和“销毁把柄”的动机对上胃口了，"
        "那咱再给Master换几个同样动机硬核、利益或危机直接怼到脸上、而且完全不走无聊日常的新副本方向：\n"
        "1. 【意外截胡+高额悬赏：失踪V的“天价寻人启事”】\n"
        "- 硬核动机：暗网论坛匿名挂出几十万悬赏。\n"
        "- 为什么非去不可：小糖和奶绿姐联手救人顺便扫荡据点。\n"
        "2. 【主动诱饵+以身入局：反钓鱼“捕猎员”】\n"
        "- 硬核动机：与其被盯上，不如主动设局反钓鱼。\n"
        "3. 【神秘委托+猫猫店主牵线：必须拿回的“特殊物品”】\n"
        "- 硬核动机：拉普拉斯花店的猫猫店主开出极高报酬。"
    )
    assert classify_meta_dialogue_turn(u_ooc, a_ooc, char_name="VTB拍卖会") == "ooc_chat"
    assert build_offline_heuristic_entries(
        [{"seq": 91, "role": "user", "content": u_ooc}, {"seq": 92, "role": "assistant", "content": a_ooc}],
        char_name="VTB拍卖会",
        user_name="sssss",
    ) == []

    # 2) 特殊情况：玩家对作者下达长期写作规定（即使 AI 顺手附带了备选脑暴列表，也只入库写作规定不污染剧情！）
    u_rule = "直接和小此对话，规定一下：以后完全不要写无聊日常，每次副本都要有硬核动机，小糖保持冷静果断人设，再给我换两个方向看看"
    assert classify_meta_dialogue_turn(u_rule, a_ooc, char_name="VTB拍卖会") == ENTRY_KIND_WRITING_DIRECTIVE
    rule_entries = build_offline_heuristic_entries(
        [{"seq": 93, "role": "user", "content": u_rule}, {"seq": 94, "role": "assistant", "content": a_ooc}],
        char_name="VTB拍卖会",
        user_name="sssss",
    )
    assert len(rule_entries) == 1
    assert rule_entries[0]["entryKind"] == ENTRY_KIND_WRITING_DIRECTIVE
    assert "不要写无聊日常" in rule_entries[0]["summary"]
    assert "意外截胡" not in rule_entries[0]["summary"]  # 未采用脑暴副本绝不混入约定

    # 3) 防误伤：故事里角色对白包含“以后不准…”仍必须归类为真实剧情 story
    u_story = "我把热汤推到奶绿面前，低声问她是不是哪里不舒服。"
    a_story = "小糖盯着奶绿说：“以后不准一个人深夜出门调查组织，太危险了。”奶绿轻轻点了点头。"
    assert classify_meta_dialogue_turn(u_story, a_story, char_name="VTB拍卖会") == ENTRY_KIND_STORY

    # 4) 防误伤：单人真实姓名角色卡（星野奏）在正文中真实出场时正常保留为实体
    solo_ents = extract_clean_entities_from_story(
        "星野奏笑着把热咖啡推到桌前，随后拿起钥匙走向后院。",
        char_name="星野奏",
        user_name="林川",
    )
    assert "星野奏" in solo_ents

    # 5) 弱模型后处理拦截：即使某辅助模型误把“玩家与作者小此场外讨论副本方向”写成剧情总结，也能被自动识别为 ooc_chat
    assert classify_meta_dialogue_turn("", "玩家与作者小此在场外讨论了三个新的副本方向和悬赏动机。") == "ooc_chat"


def test_03_llm_empty_entries_does_not_fallback_and_directives_inject_across_all_modes(client: TestClient):
    """核心端到端测试：
    - LLM 判定纯场外讨论返回 entries=[] 时绝不回退离线兜底强造假剧情；
    - ACU SQL 填表自动跳过纯场外作者讨论；
    - 长期写作约定在 hybrid/classic/vector/zeroTkMode 下独立注入且不被 classic 大总结压没。
    """
    headers, user_id = _register_and_headers(client, "e2e", nickname="sssss")
    _, chat_id = _create_char_and_chat(client, headers, name="VTB拍卖会")

    # 仅写入一轮纯场外作者脑暴对话
    _seed_messages(
        chat_id,
        [
            ("user", "直接和小此对话 不错 这三个有动机了 再换几个副本"),
            (
                "assistant",
                "收到啦Master！再给Master换几个新副本方向：\n"
                "1. 【意外截胡+高额悬赏】\n- 硬核动机：几十万悬赏。\n"
                "2. 【主动诱饵+以身入局】\n- 硬核动机：反钓鱼捕猎员。",
            ),
        ],
    )

    # 模拟 LLM 正常返回 entries=[]（表示整批纯 OOC）
    fake_snap = SimpleNamespace(id=user_id, custom_llm_base_url="http://mock", custom_llm_api_key="k", custom_llm_model="m")
    with (
        patch("app.services.memory_service.resolve_aux_llm_target", return_value=(fake_snap, None, "mock")),
        patch(
            "app.services.memory_service.run_aux_llm_completion",
            new=AsyncMock(return_value=('{"entries": [], "tableUpdates": {}, "skippedReason": "玩家与小此场外讨论副本方向"}', None)),
        ),
    ):
        with SessionLocal() as db:
            user = db.get(User, user_id)
            session = db.get(ChatSession, chat_id)
            character = db.get(Character, session.character_id)
            res = asyncio.run(extract_memory_for_range(db, user, session, character, use_llm=True))

    assert res["usedLlm"] is True
    assert res["created"] == 0
    assert res["skippedOocBatches"] == 1
    assert res["lastExtractedSeq"] >= 2

    # 校验 ACU SQL 填表同样自动跳过纯场外脑暴楼层，绝不发给 SQL LLM 污染表
    with SessionLocal() as db:
        session = db.get(ChatSession, chat_id)
        cfg = json.loads(session.memory_db_json or "{}")
        cfg["storageEngine"] = "sqlite"
        cfg["acuSheets"] = {
            "mate": {"type": "chatSheets", "version": 2},
            "sheet_events": {
                "uid": "sheet_events",
                "name": "大事记",
                "sourceData": {"ddl": "CREATE TABLE events (row_id INTEGER PRIMARY KEY, detail TEXT NOT NULL);"},
                "content": [["row_id", "事件详情"], ["1", "开场初遇"]],
                "updateConfig": {"updateFrequency": -1},
                "exportConfig": {"injectIntoWorldbook": True},
            },
        }
        session.memory_db_json = json.dumps(cfg, ensure_ascii=False)
        db.commit()

        user = db.get(User, user_id)
        character = db.get(Character, session.character_id)
        with patch("app.services.memory_service.run_aux_llm_completion", new=AsyncMock()) as mocked_sql_llm:
            sql_res = asyncio.run(
                fill_acu_sheets_sql_async(
                    db,
                    user,
                    session,
                    character,
                    recent_messages=[
                        {"seq": 2, "role": "user", "content": "直接和小此对话 再换几个副本"},
                        {"seq": 3, "role": "assistant", "content": "收到啦Master！新副本方向：\n1. 【意外截胡】\n- 硬核动机：悬赏\n2. 【反钓鱼】\n- 硬核动机：抓捕猎员"},
                    ],
                    init_only=False,
                    use_llm=True,
                )
            )
            assert sql_res["ok"] is True
            assert sql_res.get("skippedOoc") is True
            assert mocked_sql_llm.await_count == 0

    # 现在追加一轮「玩家给作者定长期写作规矩」+ 一轮「真实剧情」，走本地提取验证双轨入库
    _seed_messages(
        chat_id,
        [
            ("user", "直接和小此对话，规定一下：以后不要写无聊日常，必须保持强动机高冲突，小糖保持冷静果断人设"),
            ("assistant", "收到啦Master！已牢记你的长期写作要求，后续剧情绝不水日常。"),
            ("user", "小糖拿上车钥匙后，我们立刻开车前往拉普拉斯花店调查线索。"),
            ("assistant", "小糖发动汽车驶出地下车库，奶绿把刚找到的加密硬盘收进背包，两人直奔拉普拉斯花店。"),
        ],
    )
    with SessionLocal() as db:
        user = db.get(User, user_id)
        session = db.get(ChatSession, chat_id)
        character = db.get(Character, session.character_id)
        ext2 = asyncio.run(extract_memory_for_range(db, user, session, character, use_llm=False))

    assert ext2["storiesCreated"] == 1
    assert ext2["directivesCreated"] == 1

    # 验证召回：hybrid / classic / vector / zeroTkMode 均将写作约定独立注入且不混进剧情纪要
    for mode, zero_tk in (("hybrid", False), ("classic", False), ("vector", False), ("hybrid", True)):
        with SessionLocal() as db:
            user = db.get(User, user_id)
            session = db.get(ChatSession, chat_id)
            cfg = json.loads(session.memory_db_json or "{}")
            cfg["recallMode"] = mode
            cfg["zeroTkMode"] = zero_tk
            session.memory_db_json = json.dumps(cfg, ensure_ascii=False)
            db.commit()

            recalled = asyncio.run(
                resolve_vault_memory_for_turn_async(
                    db,
                    user,
                    session,
                    history_messages=[{"role": "user", "content": "继续推进调查"}],
                    allow_remote_calls=True,
                )
            )
            combined = f"{recalled['staticText']}\n{recalled['dynamicText']}"
            assert "与作者/导演商定的长期写作约定" in combined
            assert "不要写无聊日常" in combined
            assert "拉普拉斯花店" in combined
            # 写作约定绝不混在已发生剧情 selectedEntries 中
            assert all(e["entryKind"] != ENTRY_KIND_WRITING_DIRECTIVE for e in recalled["selectedEntries"])
            assert len(recalled["directiveEntries"]) == 1
            if not zero_tk:
                assert "与作者/导演商定的长期写作约定" in recalled["staticText"]
            else:
                assert recalled["staticText"] == ""
                assert "与作者/导演商定的长期写作约定" in recalled["dynamicText"]

    # 验证 classic 大总结归并时保护 writing_directive 不被压没归档
    with SessionLocal() as db:
        user = db.get(User, user_id)
        session = db.get(ChatSession, chat_id)
        cfg = json.loads(session.memory_db_json or "{}")
        cfg["classicKeepRecent"] = 5
        session.memory_db_json = json.dumps(cfg, ensure_ascii=False)
        wl_id = get_active_worldline_id(session)
        for i in range(8):
            db.add(
                ChatMemoryEntry(
                    chat_id=chat_id,
                    worldline_id=wl_id,
                    entry_index=50 + i,
                    source_start_seq=100 + i * 2,
                    source_end_seq=101 + i * 2,
                    title=f"普通剧情 {i}",
                    summary=f"小糖与奶绿完成第 {i} 次外围侦查。",
                    entry_kind=ENTRY_KIND_STORY,
                    importance=3,
                )
            )
        db.commit()

        bf = asyncio.run(backfill_memory_for_mode(db, user, session, target_mode="classic"))
        assert bf["updated"] >= 1
        directives = (
            db.query(ChatMemoryEntry)
            .filter(
                ChatMemoryEntry.chat_id == chat_id,
                ChatMemoryEntry.entry_kind == ENTRY_KIND_WRITING_DIRECTIVE,
            )
            .all()
        )
        assert len(directives) == 1
        assert directives[0].archived_in_macro is False


def test_04_sanitize_legacy_entries_and_checkpoint_roundtrip(client: TestClient):
    """验证老会话一键清洗 API（/entries/sanitize）与手工 CRUD + Checkpoint 导入导出保留 entryKind。"""
    headers, _ = _register_and_headers(client, "sanitize", nickname="sssss")
    _, chat_id = _create_char_and_chat(client, headers, name="VTB拍卖会")

    # 1) 造 4 条典型旧数据：脏前缀剧情 / 误入的纯OOC脑暴 / 误标story的写作约定 / 用户锁定条目
    r1 = client.post(
        f"/api/chats/{chat_id}/memory-vault/entries",
        headers=headers,
        json={
            "title": "L85-L90 压缩剧情纪要",
            "summary": (
                "VTB拍卖会: 小糖没有再反对，起身去玄关拿了车钥匙和环保袋，跟着奶绿一起乘电梯下到地下车库。 "
                "VTB拍卖会: “怎么了，汤不合胃口？ VTB拍卖会: “没有，汤很鲜。"
            ),
            "recallTags": ["实体:VTB拍卖会", "实体:sssss", "实体:怎么了，汤不合胃口？", "实体:没有，汤很鲜。", "线索:钥匙"],
            "entities": ["VTB拍卖会", "sssss", "怎么了，汤不合胃口？", "没有，汤很鲜。"],
            "importance": 3,
            "locked": False,
        },
    )
    assert r1.status_code == 200, r1.text
    dirty_story_id = r1.json()["entry"]["id"]

    r2 = client.post(
        f"/api/chats/{chat_id}/memory-vault/entries",
        headers=headers,
        json={
            "title": "L91-L92 压缩剧情纪要",
            "summary": (
                "直接和小此对话 不错 再换几个副本 "
                "收到啦Master！再给Master换几个新副本方向：1. 【意外截胡】 - 硬核动机：几十万悬赏。 "
                "2. 【反钓鱼】 - 为什么非去不可：抓捕猎员。"
            ),
            "recallTags": ["实体:VTB拍卖会"],
            "entities": ["VTB拍卖会"],
            "importance": 3,
            "locked": False,
        },
    )
    assert r2.status_code == 200, r2.text

    r3 = client.post(
        f"/api/chats/{chat_id}/memory-vault/entries",
        headers=headers,
        json={
            "title": "L93-L94 压缩剧情纪要",
            "summary": "直接和小此对话，规定一下：以后不要再写无聊日常，文风保持冷峻克制。",
            "recallTags": ["实体:VTB拍卖会"],
            "entities": ["VTB拍卖会"],
            "importance": 3,
            "locked": False,
        },
    )
    assert r3.status_code == 200, r3.text
    legacy_rule_id = r3.json()["entry"]["id"]

    r4 = client.post(
        f"/api/chats/{chat_id}/memory-vault/entries",
        headers=headers,
        json={
            "title": "人工锁定条目",
            "summary": "VTB拍卖会: 这条已被玩家手动锁定，清洗时不得篡改。",
            "recallTags": ["实体:VTB拍卖会"],
            "entities": ["VTB拍卖会"],
            "importance": 5,
            "locked": True,
        },
    )
    assert r4.status_code == 200, r4.text
    locked_id = r4.json()["entry"]["id"]

    # 2) 调用一键清洗接口
    s_resp = client.post(f"/api/chats/{chat_id}/memory-vault/entries/sanitize", headers=headers)
    assert s_resp.status_code == 200, s_resp.text
    s_data = s_resp.json()
    assert s_data["removedOoc"] == 1
    assert s_data["reclassifiedDirectives"] == 1
    assert s_data["cleanedEntries"] >= 2
    assert s_data["skippedLocked"] == 1

    # 3) 校验清洗结果与统计字段
    vault = client.get(f"/api/chats/{chat_id}/memory-vault", headers=headers).json()
    by_id = {e["id"]: e for e in vault["entries"]}
    assert len(by_id) == 3  # 误入的纯 OOC 脑暴已被剔除
    assert vault["stats"]["storyCount"] == 2
    assert vault["stats"]["directiveCount"] == 1

    cleaned_story = by_id[dirty_story_id]
    assert "VTB拍卖会:" not in cleaned_story["summary"]
    assert "小糖" in cleaned_story["entities"]
    assert "奶绿" in cleaned_story["entities"]
    assert "VTB拍卖会" not in cleaned_story["entities"]
    assert "sssss" not in cleaned_story["entities"]
    assert "物品:车钥匙" in cleaned_story["recallTags"]
    assert "地点:地下车库" in cleaned_story["recallTags"]
    assert "线索:钥匙" not in cleaned_story["recallTags"]
    assert "实体:怎么了，汤不合胃口？" not in cleaned_story["recallTags"]

    migrated_rule = by_id[legacy_rule_id]
    assert migrated_rule["entryKind"] == ENTRY_KIND_WRITING_DIRECTIVE
    assert migrated_rule["importance"] >= 4

    kept_locked = by_id[locked_id]
    assert kept_locked["summary"].startswith("VTB拍卖会:")

    # 4) 验证手工 PATCH 切换 entryKind + Checkpoint 导出导入完整保留 entryKind
    cp = client.get(f"/api/chats/{chat_id}/memory-vault/checkpoint", headers=headers).json()["checkpoint"]
    assert any(x.get("entryKind") == ENTRY_KIND_WRITING_DIRECTIVE for x in cp["entries"])

    imp = client.post(
        f"/api/chats/{chat_id}/memory-vault/checkpoint/import",
        headers=headers,
        json={"checkpoint": cp, "replaceExisting": True},
    )
    assert imp.status_code == 200, imp.text
    vault_after = client.get(f"/api/chats/{chat_id}/memory-vault", headers=headers).json()
    assert vault_after["stats"]["directiveCount"] == 1
    assert vault_after["stats"]["storyCount"] == 2


def test_05_mixed_meta_narrative_sentence_stripping_and_semantic_clues():
    """复现客户第二轮截图 2 与截图 3：
    1. 同一条纪要/回复中前半段为作者元叙事勘误（立刻换掉老彪 / 如果Master觉得OK，咱下一轮就…），后半段为真剧情（阿鬼 / 七星娱乐 / 看管新货）；
    2. 必须按句剥离元叙事与已被作废的“老彪”，完整保留后半段真剧情；
    3. 彻底清除 `实体:我明白了……`、`实体:管事的，人带过来了。` 与孤立动词 `线索:失去`，重抽高质量 人物/组织/地点/物品/动宾线索。
    """
    prof = parse_identity_profile_text(
        "玩家：小糖，糖糖  NPC：奶绿，阿鬼，猫猫店主  作者：泉此方，小此  作者称呼：Master  忽略：VTB拍卖会，sssss"
    )
    assert prof["playerAliases"] == ["小糖", "糖糖"]
    assert "阿鬼" in prof["npcAliases"]
    assert "泉此方" in prof["authorAliases"]
    assert "Master" in prof["authorAddressUserAs"]
    assert "VTB拍卖会" in prof["ignoredEntities"]

    # 截图 2 真实文本（#69 L360-L365）
    mixed_summary = (
        'VTB拍卖会: 1. **立刻换掉"老彪"**: 上轮正文里不小心用了“老彪”这个名字，确实没注意到他是已经存在且认识奶绿的人！ '
        'VTB拍卖会: 如果Master觉得OK，咱下一轮就直接把上轮那个“老彪”替换掉，从**奶绿刚被陌生接应人带进三号冷库铁门、小糖在百米外荒草地里熄火盯梢**这里正式把副本往下推！ '
        'VTB拍卖会: “阿鬼，怎么带了个熟女回来？ '
        'VTB拍卖会: “这是找来帮忙看管新货的，以前在七星娱乐干过，懂规矩。'
    )
    cleaned = sanitize_entry_payload(
        title="L360-L365 压缩剧情纪要",
        summary=mixed_summary,
        recall_tags=["实体:VTB拍卖会", "实体:sssss", "实体:老彪", "实体:管事的，人带过来了。", "实体:我明白了……", "线索:失去"],
        entities=["VTB拍卖会", "sssss", "老彪", "管事的，人带过来了。", "我明白了……"],
        char_name="VTB拍卖会",
        user_name="sssss",
        identity_profiles=prof,
    )
    assert cleaned["action"] == "keep"
    assert "立刻换掉" not in cleaned["summary"]
    assert "老彪" not in cleaned["summary"]
    assert "Master" not in cleaned["summary"]
    assert "阿鬼" in cleaned["summary"]
    assert "七星娱乐" in cleaned["summary"]

    # 垃圾标签与被作废人物全部清光，高质量结构化标签自动补齐
    assert "老彪" not in cleaned["entities"]
    assert "VTB拍卖会" not in cleaned["entities"]
    assert "sssss" not in cleaned["entities"]
    assert "阿鬼" in cleaned["entities"]
    assert "七星娱乐" in cleaned["entities"]

    tags = cleaned["recallTags"]
    assert "人物:阿鬼" in tags
    assert "组织:七星娱乐" in tags
    assert any(t.startswith("线索:看管新货") for t in tags), tags
    assert all("我明白了" not in t for t in tags)
    assert all("管事的" not in t for t in tags)
    assert "线索:失去" not in tags

    # 截图 3：确认高语义线索短语正常提取，但孤立动词绝不单独输出
    ents3, tags3 = extract_structured_story_tags(
        "小糖在三号冷库外潜伏时失去了与拉普拉斯花店的联系，奶绿在屋内发现加密硬盘被转移。",
        char_name="VTB拍卖会",
        user_name="sssss",
        identity_profiles=prof,
    )
    assert "小糖" in ents3 and "奶绿" in ents3
    assert "地点:三号冷库" in tags3
    assert "地点:拉普拉斯花店" in tags3
    assert "物品:加密硬盘" in tags3
    assert "线索:失去" not in tags3
    assert "线索:发现" not in tags3
    assert any(t.startswith("线索:") and len(t) >= 6 for t in tags3), tags3


def test_06_identity_profiles_api_and_custom_author_detection(client: TestClient):
    """验证玩家通过 API 保存手动身份字典（支持快捷自然文本）后，自定义冷门作者/称呼与单字角色名立即可用。"""
    headers, _ = _register_and_headers(client, "idprof", nickname="sssss")
    _, chat_id = _create_char_and_chat(client, headers, name="夜雾剧本集")

    # 保存自定义身份字典（冷门作者名“白猫老师”、冷门称呼“老板”、单字主角“K”）
    put_resp = client.put(
        f"/api/chats/{chat_id}/memory-vault/config",
        headers=headers,
        json={
            "identityProfiles": {
                "quickText": "玩家：K，凯哥  NPC：红隼，阿鬼  作者：白猫老师  作者称呼：老板  忽略：夜雾剧本集，sssss"
            }
        },
    )
    assert put_resp.status_code == 200, put_resp.text
    prof = put_resp.json()["config"]["identityProfiles"]
    assert prof["playerAliases"] == ["K", "凯哥"]
    assert "红隼" in prof["npcAliases"]
    assert prof["authorAliases"] == ["白猫老师"]
    assert prof["authorAddressUserAs"] == ["老板"]
    assert "夜雾剧本集" in prof["ignoredEntities"]

    # 离线提取：混合“冷门作者勘误 + K 与红隼的真实剧情”
    entries = build_offline_heuristic_entries(
        [
            {"seq": 10, "role": "user", "content": "白猫老师，上轮那个名字写错了，换掉后继续推"},
            {
                "seq": 11,
                "role": "assistant",
                "content": (
                    "收到啦老板！上轮正文里不小心写重了名字，咱下一轮直接把那个名字替换掉。\n"
                    "K推开三号冷库铁门，红隼立刻递来一枚加密硬盘，低声提醒他小心七星娱乐的埋伏。"
                ),
            },
        ],
        char_name="夜雾剧本集",
        user_name="sssss",
        identity_profiles=prof,
    )
    # 整轮为玩家喊冷门作者“白猫老师”沟通，但 AI 后半段包含真实剧情正文 -> 剥离元叙事句后仍保留真剧情！
    assert len(entries) == 1
    e = entries[0]
    assert e["entryKind"] == ENTRY_KIND_STORY
    assert "收到啦老板" not in e["summary"]
    assert "白猫老师" not in e["summary"]
    assert "K" in e["entities"]
    assert "红隼" in e["entities"]
    assert "白猫老师" not in e["entities"]
    assert "夜雾剧本集" not in e["entities"]


def test_07_acu_sql_fill_concurrent_batching_for_large_templates(client: TestClient):
    """复现客户截图 1：面对 14 张可写大模板（如 Aphrodite 24 表），自动拆成 3 批并发执行防止超时并正确合并结果。"""
    headers, user_id = _register_and_headers(client, "sqlbatch", nickname="sssss")
    _, chat_id = _create_char_and_chat(client, headers, name="VTB拍卖会")

    # 构造 14 张带 DDL 的可写表
    acu_sheets = {"mate": {"type": "chatSheets", "version": 2}}
    for idx in range(1, 15):
        uid = f"sheet_t{idx:02d}"
        acu_sheets[uid] = {
            "uid": uid,
            "name": f"档案表{idx:02d}",
            "sourceData": {
                "note": f"记录模块{idx:02d}状态" * 80,
                "ddl": f"CREATE TABLE tbl_{idx:02d} (row_id INTEGER PRIMARY KEY, val TEXT NOT NULL);",
            },
            "content": [["row_id", "内容"]],
            "updateConfig": {"updateFrequency": -1},
            "exportConfig": {"injectIntoWorldbook": True},
        }

    with SessionLocal() as db:
        session = db.get(ChatSession, chat_id)
        cfg = json.loads(session.memory_db_json or "{}")
        cfg["storageEngine"] = "sqlite"
        cfg["acuSheets"] = acu_sheets
        cfg["identityProfiles"] = {
            "playerAliases": ["小糖"],
            "npcAliases": ["奶绿", "阿鬼"],
            "authorAliases": ["小此"],
            "authorAddressUserAs": ["Master"],
            "ignoredEntities": ["VTB拍卖会"],
        }
        session.memory_db_json = json.dumps(cfg, ensure_ascii=False)
        db.commit()

        user = db.get(User, user_id)
        character = db.get(Character, session.character_id)
        fake_snap = SimpleNamespace(
            id=user_id, custom_llm_base_url="http://mock", custom_llm_api_key="k", custom_llm_model="m"
        )

        seen_prompts: list[str] = []

        async def _fake_sql_llm(*, messages, **kwargs):
            sys_txt = messages[0]["content"]
            usr_txt = messages[1]["content"]
            seen_prompts.append(sys_txt)
            # 为当前批次出现的每张表生成一条合法 INSERT
            import re as _re
            sqls = []
            for tname in _re.findall(r"SQL 表名: `(tbl_\d+)`", usr_txt):
                sqls.append(f"INSERT INTO {tname} (row_id, val) VALUES (1, '小糖已入库_{tname}');")
            return "```sql\n" + "\n".join(sqls) + "\n```", None

        with (
            patch("app.services.memory_service.resolve_aux_llm_target", return_value=(fake_snap, None, "mock")),
            patch("app.services.memory_service.run_aux_llm_completion", side_effect=_fake_sql_llm),
        ):
            res = asyncio.run(
                fill_acu_sheets_sql_async(
                    db,
                    user,
                    session,
                    character,
                    recent_messages=[
                        {"seq": 1, "role": "user", "content": "小糖和奶绿抵达三号冷库。"},
                        {"seq": 2, "role": "assistant", "content": "阿鬼在三号冷库门口接应了两人。"},
                    ],
                    init_only=False,
                    use_llm=True,
                )
            )

        assert res["ok"] is True, res
        assert res["batches"] == 3  # 14 张表按每批 6 张自动拆分为 6 + 6 + 2 = 3 批并发
        assert res["executed"] == 14
        assert res["failed"] == 0
        assert len(res["changedTables"]) == 14
        # 验证身份锚定字典已注入每一批 SQL 填表系统提示词
        assert len(seen_prompts) == 3
        assert all("玩家手动锚定的身份字典" in p and "小糖" in p and "小此" in p for p in seen_prompts)

