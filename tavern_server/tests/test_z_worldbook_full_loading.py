import json

import pytest
from httpx import ASGITransport, AsyncClient
from sqlalchemy import text

from app.core.database import Base, SessionLocal, engine, run_lightweight_migrations
from app.core.security import create_access_token, hash_password
from app.engine.card_parser import extract_embedded_worldbook
from app.engine.lorebook_engine import (
    resolve_lorebook_zones,
    simulate_lorebook_entries,
    summarize_lorebook_hits,
)
from app.engine.preset_engine import parse_imported_preset_json
from app.engine.prompt_builder import build_tavern_messages
from app.api.worldbook_routes import parse_sillytavern_worldbook_json
from app.main import app
from app.models.entities import Character, ChatSession, User


def _build_large_dossier(marker: str, repeat: int = 85) -> str:
    """构造约 1600+ token（~2500+ 字符）的长世界书词条，复现 V-明前奶绿档案体量。"""
    base = (
        "在拉普拉斯花店工作十几年积累积蓄，从猫猫店主处盘下店铺，但花店生意失败亏损关门。"
        "30岁花店关门后生活拮据，开始从事风俗业，在“七星娱乐”以38号陪侍“明前奶绿”身份工作，成为头牌之一。"
        "35岁已从业五年，身体开始吃不消，计划再做半年退休。"
    )
    return "\n".join([f"[档案段落 {i}] {base}" for i in range(repeat)]) + f"\n[尾端核心设定] {marker}"


def test_large_worldbook_entries_not_truncated_or_dropped():
    """复现 2 条常驻世界观 + 多条 1500+ token 动态大词条（如 V-明前奶绿），确认全量加载零丢失。"""
    static_1 = {
        "id": "st_1",
        "title": "世界观总览",
        "keywords": "常驻设定",
        "isConstant": True,
        "order": 10,
        "bookId": "wb_vtb",
        "bookTitle": "---VTB拍卖",
        "bookLoadMode": "hybrid",
        "tokenBudget": 16384,
        "scanDepth": 8,
        "content": "虚拟偶像(VTB)、coser 是神秘猎捕组织眼中的高价值猎物。" * 35,
    }
    static_2 = {
        "id": "st_2",
        "title": "拍卖场暗黑机制",
        "keywords": "常驻设定",
        "isConstant": True,
        "order": 20,
        "bookId": "wb_vtb",
        "bookTitle": "---VTB拍卖",
        "bookLoadMode": "hybrid",
        "tokenBudget": 16384,
        "scanDepth": 8,
        "content": "硬币与催情粉雾是地下拍卖场的核心规则，日常阶段保持信息隔离。" * 35,
    }
    nailv_tail = "30岁花店关门后进入七星娱乐担任38号陪侍明前奶绿，35岁计划半年后退休"
    dyn_nailv = {
        "id": "42",
        "title": "V-明前奶绿",
        "keywords": "明前奶绿, 奶绿",
        "isConstant": False,
        "order": 100,
        "bookId": "wb_vtb",
        "bookTitle": "---VTB拍卖",
        "bookLoadMode": "hybrid",
        "tokenBudget": 16384,
        "scanDepth": 8,
        "content": _build_large_dossier(nailv_tail, repeat=28),
    }
    qixing_tail = "七星娱乐表面是高端会所，暗中对接地下拍卖通道"
    dyn_qixing = {
        "id": "43",
        "title": "七星娱乐",
        "keywords": "七星娱乐",
        "isConstant": False,
        "order": 110,
        "bookId": "wb_vtb",
        "bookTitle": "---VTB拍卖",
        "bookLoadMode": "hybrid",
        "tokenBudget": 16384,
        "scanDepth": 8,
        "content": _build_large_dossier(qixing_tail, repeat=24),
    }

    history = [
        {"role": "user", "content": "我想了解一下奶绿和七星娱乐的真实背景。"},
        {"role": "assistant", "content": "好的，让我来核对一下相关档案。"},
        {"role": "user", "content": "直接和小此对话，这和世界书符合吗？"},
    ]
    hits = []
    messages = build_tavern_messages(
        char_name="VTB拍卖会",
        char_title="由小说角色卡提取器生成",
        system_persona="沉浸式互动世界观场景。",
        user_name="旅人",
        user_persona="",
        enable_status_bar=False,
        initial_location="会场后台",
        current_affinity=60,
        candidate_lore_entries=[static_1, static_2, dyn_nailv, dyn_qixing],
        history=history,
        max_context_chars=262144,
        lore_hits_out=hits,
    )

    joined = "\n".join(m["content"] for m in messages)
    assert nailv_tail in joined
    assert qixing_tail in joined
    hit_titles = {h["title"] for h in hits}
    assert {"世界观总览", "拍卖场暗黑机制", "V-明前奶绿", "七星娱乐"}.issubset(hit_titles)


def test_imported_preset_with_disabled_world_info_after_still_injects_dynamic_entries():
    """第三方 ST 预设（如 Izumi_0923）关闭或省略 worldInfoAfter 时，动态触发词条仍必须通过兜底注入进入上下文。"""
    st_preset_json = json.dumps(
        {
            "name": "Izumi_Test_NoWIAfter",
            "prompts": [
                {"identifier": "main", "name": "Main", "role": "system", "content": "核心指令。"},
                {"identifier": "worldInfoBefore", "name": "World Info (before)", "marker": True},
                {"identifier": "charDescription", "name": "Char Description", "marker": True},
                {"identifier": "worldInfoAfter", "name": "World Info (after)", "marker": True},
                {"identifier": "chatHistory", "name": "Chat History", "marker": True},
            ],
            "prompt_order": [
                {
                    "character_id": 100001,
                    "order": [
                        {"identifier": "main", "enabled": True},
                        {"identifier": "worldInfoBefore", "enabled": True},
                        {"identifier": "charDescription", "enabled": True},
                        {"identifier": "worldInfoAfter", "enabled": False},
                        {"identifier": "chatHistory", "enabled": True},
                    ],
                }
            ],
        },
        ensure_ascii=False,
    )
    _name, _desc, sampling, prompts = parse_imported_preset_json(st_preset_json)
    preset_dict = {"sampling": sampling, "prompts": prompts}

    entries = [
        {
            "id": "s1",
            "title": "常驻规则",
            "keywords": "常驻设定",
            "isConstant": True,
            "content": "规则甲：拍卖会每月初一开启。",
        },
        {
            "id": "d1",
            "title": "V-明前奶绿",
            "keywords": "明前奶绿, 奶绿",
            "isConstant": False,
            "content": "明前奶绿曾经营拉普拉斯花店，关门后在七星娱乐担任38号陪侍。",
        },
    ]

    messages = build_tavern_messages(
        char_name="VTB拍卖会",
        char_title="场景卡",
        system_persona="背景说明",
        user_name="旅人",
        user_persona="",
        enable_status_bar=False,
        initial_location="后台",
        current_affinity=60,
        candidate_lore_entries=entries,
        history=[{"role": "user", "content": "请告诉我奶绿的真实过往"}],
        preset=preset_dict,
    )
    full_text = "\n".join(m["content"] for m in messages)
    assert "规则甲：拍卖会每月初一开启。" in full_text
    assert "明前奶绿曾经营拉普拉斯花店" in full_text
    # 静态前缀应只放静态常驻词条，动态词条通过 depth 注入（不破坏 messages[0] 静态前缀）
    assert "明前奶绿曾经营拉普拉斯花店" not in messages[0]["content"]

    # 若用户在上下文编译器里显式排除 worldbook_dynamic，则应尊重排除而不强行兜底注入
    excluded_msgs = build_tavern_messages(
        char_name="VTB拍卖会",
        char_title="场景卡",
        system_persona="背景说明",
        user_name="旅人",
        user_persona="",
        enable_status_bar=False,
        initial_location="后台",
        current_affinity=60,
        candidate_lore_entries=entries,
        history=[{"role": "user", "content": "请告诉我奶绿的真实过往"}],
        preset=preset_dict,
        compiler_config={"excludedBlockIds": ["worldbook_dynamic"]},
    )
    assert "明前奶绿曾经营拉普拉斯花店" not in "\n".join(m["content"] for m in excluded_msgs)


def test_sillytavern_entry_flags_and_empty_key_fallback():
    """验证空 key 回退 keys、ignoreBudget、excludeRecursion、preventRecursion、delayUntilRecursion、selective=False 与 /regex/gi。"""
    raw_wb = json.dumps(
        {
            "name": "---VTB拍卖",
            "entries": {
                "0": {
                    "uid": 0,
                    "comment": "V-明前奶绿",
                    "key": [],
                    "keys": ["明前奶绿", "奶绿"],
                    "secondary_keys": [],
                    "keysecondary": ["七星娱乐"],
                    "selective": False,
                    "constant": False,
                    "ignoreBudget": True,
                    "content": "明前奶绿真实履历：" + ("详尽档案" * 300),
                },
                "1": {
                    "uid": 1,
                    "comment": "防止递归源",
                    "key": ["触发源A"],
                    "preventRecursion": True,
                    "content": "这里提到了隐藏词BETA但禁止继续递归。",
                },
                "2": {
                    "uid": 2,
                    "comment": "仅递归被阻止目标",
                    "key": ["隐藏词BETA"],
                    "content": "不应该被 preventRecursion 的条目唤醒。",
                },
                "3": {
                    "uid": 3,
                    "comment": "允许递归源",
                    "key": ["触发源B"],
                    "content": "正文包含暗语GAMMA与暗语DELTA。",
                },
                "4": {
                    "uid": 4,
                    "comment": "不可递归目标",
                    "key": ["暗语GAMMA"],
                    "excludeRecursion": True,
                    "content": "只扫描对话历史，不吃递归缓冲区。",
                },
                "5": {
                    "uid": 5,
                    "comment": "延迟到递归目标",
                    "key": ["暗语DELTA"],
                    "delayUntilRecursion": True,
                    "content": "仅在递归层触发的秘密档案。",
                },
                "6": {
                    "uid": 6,
                    "comment": "正则大小写全词",
                    "key": ["/VTB-\\d+/gi"],
                    "content": "匹配标准正则 flags。",
                },
            },
        },
        ensure_ascii=False,
    )

    title, _summary, parsed = parse_sillytavern_worldbook_json(raw_wb)
    assert title == "---VTB拍卖"
    by_title = {e["title"]: e for e in parsed}
    assert by_title["V-明前奶绿"]["isConstant"] is False
    assert "奶绿" in by_title["V-明前奶绿"]["keywords"]
    assert by_title["V-明前奶绿"]["ignoreBudget"] is True
    assert by_title["V-明前奶绿"]["selective"] is False
    assert by_title["防止递归源"]["preventRecursion"] is True
    assert by_title["不可递归目标"]["excludeRecursion"] is True
    assert by_title["延迟到递归目标"]["delayUntilRecursion"] is True

    # 给书设置极小 tokenBudget=10 与极小 max_dynamic_chars=120，验证 ignoreBudget 仍能完整放行
    tagged = [
        {**e, "bookId": "wb_flags", "tokenBudget": 10, "scanDepth": 8, "recursive": True}
        for e in parsed
    ]
    zones = resolve_lorebook_zones(
        tagged,
        "今天聊到奶绿、触发源A、触发源B 和 vtb-38",
        max_dynamic_chars=120,
    )
    dyn_titles = {e["title"] for e in zones["dynamic"]}
    # V-明前奶绿因 ignoreBudget=True 且 selective=False（忽略未出现的七星娱乐），即使超过 10 token 和 120 字符依然完整加载！
    assert "V-明前奶绿" in dyn_titles
    # 防止递归源不应触发 仅递归被阻止目标
    assert "仅递归被阻止目标" not in dyn_titles
    # 不可递归目标不应被 触发源B 的正文触发
    assert "不可递归目标" not in dyn_titles
    # 延迟到递归目标应被 触发源B 递归触发，且在未启用递归/首轮扫描时不会被对话直接命中
    zones_large_budget = resolve_lorebook_zones(
        [{**e, "bookId": "wb_flags", "tokenBudget": 0, "scanDepth": 8, "recursive": True} for e in parsed],
        "今天聊到触发源B 和 vtb-38",
    )
    dyn_titles2 = {e["title"] for e in zones_large_budget["dynamic"]}
    assert "延迟到递归目标" in dyn_titles2
    assert "正则大小写全词" in dyn_titles2
    assert "不可递归目标" not in dyn_titles2

    # summarize_lorebook_hits 应为递归触发条目解析到真实命中关键词
    hits = summarize_lorebook_hits(
        zones_large_budget["static"],
        zones_large_budget["dynamic"],
        "今天聊到触发源B 和 vtb-38",
    )
    delta_hit = next(h for h in hits if h["title"] == "延迟到递归目标")
    assert delta_hit["matchedKeyword"] == "暗语DELTA"

    # simulate_lorebook_entries 支持 token_budget=0（不限额）
    sim = simulate_lorebook_entries(parsed, "奶绿 触发源B", token_budget=0)
    assert any(m["title"] == "V-明前奶绿" for m in sim["matchedEntries"])
    assert sim["skippedEntries"] == []


@pytest.mark.asyncio
async def test_card_zero_budget_and_zero_scan_depth_import_and_migration():
    """验证角色卡 character_book 中 scan_depth=0 / token_budget=0 不会被压成 1 和 128，且存量旧库可自动平滑修复。"""
    Base.metadata.create_all(bind=engine)
    card_dict = {
        "spec": "chara_card_v2",
        "spec_version": "2.0",
        "data": {
            "name": "零配置测试场景卡",
            "description": "小说角色卡提取器导出卡片",
            "first_mes": "",
            "character_book": {
                "name": "零参数大书",
                "scan_depth": 0,
                "token_budget": 0,
                "entries": [
                    {
                        "uid": 1,
                        "comment": "长档案条目",
                        "keys": ["明前奶绿", "奶绿"],
                        "constant": False,
                        "content": _build_large_dossier("零参数无限额尾端校验", repeat=30),
                    }
                ],
            },
        },
    }
    entries, meta = extract_embedded_worldbook(card_dict)
    assert len(entries) == 1
    assert meta["scanDepth"] == 8
    assert meta["tokenBudget"] == 0

    with SessionLocal() as db:
        email = "wb_zero_budget_test@moyu.test"
        user = db.query(User).filter(User.email == email).first()
        if not user:
            user = User(
                email=email,
                password_hash=hash_password("Pass123456!"),
                nickname="世界书测试旅人",
                is_active=True,
            )
            db.add(user)
            db.commit()
            db.refresh(user)
        user_id = user.id
        token = create_access_token(user.id, token_version=int(user.token_version or 0))
    headers = {"Authorization": f"Bearer {token}"}

    transport = ASGITransport(app=app)
    async with AsyncClient(transport=transport, base_url="http://test") as client:
        create_res = await client.post(
            "/api/characters",
            headers=headers,
            json={
                "name": "零配置测试场景卡",
                "title": "提取器生成",
                "openingMessage": "",
                "systemPersona": "测试世界观",
                "rawCardJson": json.dumps(card_dict, ensure_ascii=False),
            },
        )
        assert create_res.status_code == 200, create_res.text
        char_id = create_res.json()["character"]["id"]

        sess_res = await client.get(f"/api/chats/by-character/{char_id}", headers=headers)
        assert sess_res.status_code == 200, sess_res.text
        chat_id = sess_res.json()["chat"]["id"]
        bound = sess_res.json()["boundWorldbooks"]
        assert len(bound) == 1
        assert bound[0]["scanDepth"] == 8
        assert bound[0]["tokenBudget"] == 0

        # 验证数据库启动迁移：模拟旧版本存量会话中遗留的 tokenBudget=2048、128 以及 scanDepth=1
        wb_id = bound[0]["worldbookId"]
        legacy_bindings = [
            {
                "worldbookId": wb_id,
                "enabled": True,
                "priority": 100,
                "scanDepth": 1,
                "tokenBudget": 128,
                "recursive": True,
                "loadMode": "hybrid",
            },
            {
                "worldbookId": "wb_legacy_2048",
                "enabled": True,
                "priority": 100,
                "scanDepth": 8,
                "tokenBudget": 2048,
                "recursive": True,
                "loadMode": "hybrid",
            },
            {
                "worldbookId": "wb_custom_4096",
                "enabled": True,
                "priority": 100,
                "scanDepth": 12,
                "tokenBudget": 4096,
                "recursive": True,
                "loadMode": "hybrid",
            },
        ]
        with engine.begin() as conn:
            conn.execute(
                text("UPDATE chat_sessions SET bound_worldbooks_json = :b WHERE id = :cid"),
                {"b": json.dumps(legacy_bindings, ensure_ascii=False), "cid": chat_id},
            )

        run_lightweight_migrations()

        with SessionLocal() as db:
            sess_obj = db.get(ChatSession, chat_id)
            assert sess_obj is not None
            migrated = json.loads(sess_obj.bound_worldbooks_json)
            by_id = {b["worldbookId"]: b for b in migrated}
            assert by_id[wb_id]["tokenBudget"] == 16384
            assert by_id[wb_id]["scanDepth"] == 8
            assert by_id["wb_legacy_2048"]["tokenBudget"] == 16384
            assert by_id["wb_custom_4096"]["tokenBudget"] == 4096
            assert by_id["wb_custom_4096"]["scanDepth"] == 12


def test_no_false_dynamic_worldbook_hits_from_static_recursion_or_hidden_status_blocks():
    """复现并根治远古 Bug：正文不出现关键词时，绝不能被常驻设定正文、跨书正文、或最近消息隐藏状态栏/变量/折叠面板误唤醒动态世界书。"""
    vtb_entries = [
        {
            "id": "st_world",
            "title": "世界观总览",
            "keywords": "常驻设定",
            "isConstant": True,
            "order": 10,
            "bookId": "wb_vtb",
            "bookTitle": "---VTB拍卖",
            "bookLoadMode": "hybrid",
            "scanDepth": 8,
            "recursive": True,
            "content": "故事背景中存在神秘猎捕组织与地下拍卖场，使用硬币交易，涉及VTB明前奶绿。",
        },
        {
            "id": "st_rules",
            "title": "暗黑规则总纲",
            "keywords": "常驻设定",
            "isConstant": True,
            "order": 20,
            "bookId": "wb_vtb",
            "bookTitle": "---VTB拍卖",
            "bookLoadMode": "hybrid",
            "scanDepth": 8,
            "recursive": True,
            "content": "组织在偏僻仓库使用魅惑香水、催情粉雾将猎物调教成肉便器。",
        },
        {
            "id": "dyn_org",
            "title": "神秘猎捕组织",
            "keywords": "组织, 猎捕组织",
            "isConstant": False,
            "order": 100,
            "bookId": "wb_vtb",
            "bookTitle": "---VTB拍卖",
            "bookLoadMode": "hybrid",
            "scanDepth": 8,
            "recursive": True,
            "content": "非法组织在城郊破旧仓库设有据点，使用特殊硬币竞拍。",
        },
        {
            "id": "dyn_auction",
            "title": "地下拍卖场",
            "keywords": "仓库, 地下拍卖场",
            "isConstant": False,
            "order": 110,
            "bookId": "wb_vtb",
            "bookTitle": "---VTB拍卖",
            "bookLoadMode": "hybrid",
            "scanDepth": 8,
            "recursive": True,
            "content": "隐藏在破旧仓库地下的华丽拍卖大厅，流通硬币。",
        },
        {
            "id": "dyn_coin",
            "title": "硬币",
            "keywords": "硬币",
            "isConstant": False,
            "order": 120,
            "bookId": "wb_vtb",
            "bookTitle": "---VTB拍卖",
            "bookLoadMode": "hybrid",
            "scanDepth": 8,
            "recursive": True,
            "content": "组织内部流通的唯一货币，外形类似小号游戏币。",
        },
        {
            "id": "dyn_prey",
            "title": "猎物与货物",
            "keywords": "肉便器, 猎物",
            "isConstant": False,
            "order": 130,
            "bookId": "wb_vtb",
            "bookTitle": "---VTB拍卖",
            "bookLoadMode": "hybrid",
            "scanDepth": 8,
            "recursive": True,
            "content": "被捕获后的V被统称为货物或猎物。",
        },
        {
            "id": "dyn_nailv",
            "title": "V-明前奶绿",
            "keywords": "明前奶绿, 奶绿",
            "isConstant": False,
            "order": 140,
            "bookId": "wb_vtb",
            "bookTitle": "---VTB拍卖",
            "bookLoadMode": "hybrid",
            "scanDepth": 8,
            "recursive": True,
            "content": "明前奶绿详尽人物档案。",
        },
        {
            "id": "dyn_perfume",
            "title": "催情与控制道具",
            "keywords": "魅惑香水",
            "isConstant": False,
            "order": 150,
            "bookId": "wb_vtb",
            "bookTitle": "---VTB拍卖",
            "bookLoadMode": "hybrid",
            "scanDepth": 8,
            "recursive": True,
            "content": "包括针对雌性的魅惑香水与控制装置。",
        },
    ]

    # 1. 纯日常对话（正文未提任何关键词）：常驻设定正文绝不连锁引爆任何动态词条！
    hits_clean: list = []
    build_tavern_messages(
        char_name="VTB拍卖会",
        char_title="场景卡",
        system_persona="沉浸剧情",
        user_name="小糖",
        user_persona="",
        enable_status_bar=True,
        initial_location="花店",
        current_affinity=70,
        candidate_lore_entries=vtb_entries,
        history=[
            {"role": "user", "content": "早安，今天花店阳光真好，帮我修剪一下白玫瑰吧。"},
            {"role": "assistant", "content": "早安，我已经把剪刀和丝带准备好了，这就开始修剪。"},
            {"role": "user", "content": "顺便泡一壶花茶吧。"},
        ],
        lore_hits_out=hits_clean,
    )
    dyn_hits_1 = [h for h in hits_clean if h["zone"] == "dynamic"]
    stat_hits_1 = [h for h in hits_clean if h["zone"] == "static"]
    assert len(stat_hits_1) == 2
    assert dyn_hits_1 == [], f"纯日常正文不应误触发任何动态词条，实际命中：{dyn_hits_1}"

    # 2. 正文仍无关键词，但上一条 assistant 末尾带 <status>/<UpdateVariable>/<details>面板/JSON 代码块：
    #    隐藏技术块绝不能误触发动态世界书，同时发给模型的消息仍保留最近 status 格式！
    hits_status: list = []
    noisy_assistant = (
        "茶壶已经冒出热气，淡淡的玫瑰香气在柜台间散开。\n"
        '<status>{"timeText":"午后","location":"城郊仓库附近","mood":"平静","affinity":72,"innerThought":"警惕神秘猎捕组织与明前奶绿"}</status>\n'
        "<UpdateVariable>硬币: 30; 魅惑香水: 1; 状态: 肉便器</UpdateVariable>\n"
        "<details><summary>状态栏面板</summary>地下拍卖场 仓库 魅惑香水 明前奶绿</details>\n"
        '```json\n{"npc": "明前奶绿", "item": "魅惑香水", "coin": "硬币"}\n```'
    )
    msgs_status = build_tavern_messages(
        char_name="VTB拍卖会",
        char_title="场景卡",
        system_persona="沉浸剧情",
        user_name="小糖",
        user_persona="",
        enable_status_bar=True,
        initial_location="花店",
        current_affinity=70,
        candidate_lore_entries=vtb_entries,
        history=[
            {"role": "user", "content": "泡一壶玫瑰花茶。"},
            {"role": "assistant", "content": noisy_assistant},
            {"role": "user", "content": "嗯，真香，再来一块曲奇。"},
        ],
        lore_hits_out=hits_status,
    )
    dyn_hits_2 = [h for h in hits_status if h["zone"] == "dynamic"]
    assert dyn_hits_2 == [], f"隐藏状态栏/变量/折叠面板绝不应误触发动态世界书，实际命中：{dyn_hits_2}"
    # 确认发给模型的历史仍正常保留最近 4 条内的 <status>（仅扫描语料剥离，不破坏模型格式延续）
    assert any("<status>" in m["content"] for m in msgs_status if m["role"] == "assistant")

    # 3. 跨书递归严格隔离：A 书《阿卡狄亚物品集》的动态词条命中后，其正文提及“组织/明前奶绿”，绝不跨书唤醒 B 书《---VTB拍卖》！
    other_book_entry = {
        "id": "arc_1",
        "title": "流光偏转项链",
        "keywords": "偏转项链",
        "isConstant": False,
        "order": 90,
        "bookId": "wb_arcadia",
        "bookTitle": "阿卡狄亚终端 · 物品设定集",
        "bookLoadMode": "hybrid",
        "scanDepth": 8,
        "recursive": True,
        "content": "佩戴后可防御神秘猎捕组织在仓库里的魅惑香水，也能保护明前奶绿。",
    }
    hits_cross: list = []
    build_tavern_messages(
        char_name="VTB拍卖会",
        char_title="场景卡",
        system_persona="沉浸剧情",
        user_name="小糖",
        user_persona="",
        enable_status_bar=False,
        initial_location="花店",
        current_affinity=70,
        candidate_lore_entries=[*vtb_entries, other_book_entry],
        history=[{"role": "user", "content": "我把偏转项链戴在脖子上试了试。"}],
        lore_hits_out=hits_cross,
    )
    dyn_titles_cross = {h["title"] for h in hits_cross if h["zone"] == "dynamic"}
    assert dyn_titles_cross == {"流光偏转项链"}

    # 4. 正文真实提到“神秘猎捕组织”时：精准直接命中 + 同书合法递归 + 精确归因来源
    hits_real: list = []
    build_tavern_messages(
        char_name="VTB拍卖会",
        char_title="场景卡",
        system_persona="沉浸剧情",
        user_name="小糖",
        user_persona="",
        enable_status_bar=False,
        initial_location="花店",
        current_affinity=70,
        candidate_lore_entries=vtb_entries,
        history=[{"role": "user", "content": "昨晚我在新闻里听说那个神秘猎捕组织又活动了。"}],
        lore_hits_out=hits_real,
    )
    by_title_real = {h["title"]: h for h in hits_real if h["zone"] == "dynamic"}
    assert "神秘猎捕组织" in by_title_real
    assert by_title_real["神秘猎捕组织"]["triggerMode"] == "direct"
    assert by_title_real["神秘猎捕组织"]["triggerSource"] == "最新发言正文"
    assert "地下拍卖场" in by_title_real
    assert by_title_real["地下拍卖场"]["triggerMode"] == "recursion"
    assert by_title_real["地下拍卖场"]["triggeredBy"] == "神秘猎捕组织"
    assert "V-明前奶绿" not in by_title_real
    assert "催情与控制道具" not in by_title_real

    # 5. 关闭该书递归（recursive=False）时，正文提及“神秘猎捕组织”只唤醒该条本身，不再连锁唤醒《地下拍卖场》和《硬币》
    no_rec_entries = [{**e, "recursive": False} for e in vtb_entries]
    hits_no_rec: list = []
    build_tavern_messages(
        char_name="VTB拍卖会",
        char_title="场景卡",
        system_persona="沉浸剧情",
        user_name="小糖",
        user_persona="",
        enable_status_bar=False,
        initial_location="花店",
        current_affinity=70,
        candidate_lore_entries=no_rec_entries,
        history=[{"role": "user", "content": "昨晚我在新闻里听说那个神秘猎捕组织又活动了。"}],
        lore_hits_out=hits_no_rec,
    )
    assert [h["title"] for h in hits_no_rec if h["zone"] == "dynamic"] == ["神秘猎捕组织"]

