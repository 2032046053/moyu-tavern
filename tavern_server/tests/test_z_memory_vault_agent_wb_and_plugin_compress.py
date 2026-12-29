"""P0-P2 原生结构化记忆库、五种召回模式、AI 语义世界书与导演插件上下文压缩端到端回归测试。"""

from __future__ import annotations

import asyncio
import json
import uuid
from unittest.mock import AsyncMock, patch

import pytest
from fastapi.testclient import TestClient

from app.core.database import SessionLocal
from app.core.security import create_plugin_sandbox_token
from app.engine.memory_vault import (
    apply_table_updates,
    default_custom_tables,
    format_memory_entries_for_prompt,
    recall_entries_hybrid,
)
from app.main import create_app
from app.models.entities import ChatMessageEntity, ChatSession, User, UserPlugin
from app.services.memory_service import resolve_vault_memory_for_turn_async


@pytest.fixture(scope="module")
def client():
    with TestClient(create_app()) as c:
        yield c


def _register_and_headers(client: TestClient, tag: str) -> tuple[dict, str]:
    email = f"mv_{tag}_{uuid.uuid4().hex[:8]}@example.com"
    resp = client.post(
        "/api/auth/register",
        json={"email": email, "password": "Password123!", "nickname": f"旅人_{tag}"},
    )
    assert resp.status_code == 200, resp.text
    data = resp.json()
    return {"Authorization": f"Bearer {data['accessToken']}"}, data["user"]["id"]


def _create_char_and_chat(client: TestClient, headers: dict, name: str = "星野奏") -> tuple[str, str]:
    c_resp = client.post(
        "/api/characters",
        headers=headers,
        json={
            "name": name,
            "title": "测试角色",
            "systemPersona": f"{name} 是墨屿酒馆的主理人。",
            "openingMessage": "欢迎来到墨屿酒馆。",
        },
    )
    assert c_resp.status_code == 200, c_resp.text
    cid = c_resp.json()["character"]["id"]
    s_resp = client.get(f"/api/chats/by-character/{cid}", headers=headers)
    assert s_resp.status_code == 200, s_resp.text
    s_json = s_resp.json()
    return cid, (s_json.get("chatId") or (s_json.get("chat") or {}).get("id") or s_json["id"])


def _seed_chat_messages(chat_id: str, pairs: list[tuple[str, str]]) -> list[str]:
    ids: list[str] = []
    with SessionLocal() as db:
        existing = db.query(ChatMessageEntity).filter(ChatMessageEntity.chat_id == chat_id).count()
        seq = existing + 1
        for role, content in pairs:
            msg = ChatMessageEntity(
                chat_id=chat_id,
                seq=seq,
                role=role,
                branches_json=json.dumps([content], ensure_ascii=False),
                active_branch_index=0,
                status="done",
            )
            db.add(msg)
            db.flush()
            ids.append(msg.id)
            seq += 1
        db.commit()
    return ids


def test_01_hybrid_recall_graph_diffusion_mmr_and_hidden_tags():
    """验证混合算法：实体/标签直击 + 事件共现图谱 1 跳扩散 + MMR 去重 + 注入时彻底剥离召回标签。"""
    entries = [
        {
            "id": "m1",
            "entryIndex": 1,
            "sourceStartSeq": 1,
            "sourceEndSeq": 2,
            "title": "银月钟楼初遇",
            "summary": "我们在银月钟楼顶层发现了刻着血月徽记的古老怀表。",
            "recallTags": ["地点:银月钟楼", "物品:古老怀表", "线索:血月徽记"],
            "entities": ["银月钟楼", "古老怀表", "血月徽记"],
            "importance": 5,
        },
        {
            "id": "m2",
            "entryIndex": 2,
            "sourceStartSeq": 3,
            "sourceEndSeq": 4,
            "title": "怀表暗格中的遗书",
            "summary": "撬开古老怀表的暗格后，露出一张指向地下酒窖密室的地图。",
            "recallTags": ["物品:古老怀表", "秘密:地下酒窖密室"],
            "entities": ["古老怀表", "地下酒窖密室"],
            "importance": 5,
        },
    ]
    for i in range(3, 26):
        entries.append({
            "id": f"m{i}",
            "entryIndex": i,
            "sourceStartSeq": i * 2,
            "sourceEndSeq": i * 2 + 1,
            "title": f"普通午后茶话 {i}",
            "summary": f"第 {i} 天在酒馆大厅喝红茶聊天气，一切风平浪静没有特别事件。",
            "recallTags": [f"日常:红茶{i}"],
            "entities": ["红茶"],
            "importance": 1,
        })

    selected, hits = recall_entries_hybrid(
        entries,
        "我们今晚要不要再去银月钟楼查查血月徽记的来历？",
        top_k=8,
        min_score=0.15,
        mmr_lambda=0.78,
    )
    sel_ids = {e["id"] for e in selected}
    assert "m1" in sel_ids, f"应直接命中 m1，实际：{sel_ids}"
    assert "m2" in sel_ids, f"应通过实体「古老怀表」事件图谱扩散拉起因果关联纪要 m2，实际：{sel_ids}"
    assert len(selected) <= 8

    rendered = format_memory_entries_for_prompt(selected, mode_label="混合算法召回")
    assert "银月钟楼初遇" in rendered
    assert "怀表暗格中的遗书" in rendered
    assert "地点:银月钟楼" not in rendered
    assert "秘密:地下酒窖密室" not in rendered
    assert len(hits) == len(selected)


def test_02_classic_mode_backfill_and_switch_restore(client: TestClient):
    """验证五种模式切换、经典模式大总结归并、切出恢复可见、补齐历史召回标签与星标默认。"""
    headers, _ = _register_and_headers(client, "classic")
    _, chat_id = _create_char_and_chat(client, headers)

    for i in range(1, 19):
        r = client.post(
            f"/api/chats/{chat_id}/memory-vault/entries",
            headers=headers,
            json={
                "title": f"章节事件 {i}",
                "summary": f"第 {i} 幕约定前往北境神殿寻找遗失的星光钥匙。",
                "recallTags": [],
                "entities": [],
                "importance": 3,
            },
        )
        assert r.status_code == 200, r.text

    cfg_r = client.put(
        f"/api/chats/{chat_id}/memory-vault/config",
        headers=headers,
        json={"recallMode": "classic", "setAsDefault": True},
    )
    assert cfg_r.status_code == 200
    assert cfg_r.json()["defaultRecallMode"] == "classic"
    assert cfg_r.json()["needsBackfill"] is True

    bf_r = client.post(
        f"/api/chats/{chat_id}/memory-vault/backfill",
        headers=headers,
        json={"targetMode": "classic"},
    )
    assert bf_r.status_code == 200
    assert bf_r.json()["updated"] == 3
    assert "章节事件 1" in bf_r.json()["macroSummary"]

    sw_r = client.put(
        f"/api/chats/{chat_id}/memory-vault/config",
        headers=headers,
        json={"recallMode": "hybrid"},
    )
    assert sw_r.status_code == 200
    assert sw_r.json()["needsBackfill"] is True

    vault_after = client.get(f"/api/chats/{chat_id}/memory-vault", headers=headers).json()
    assert all(not e["archivedInMacro"] for e in vault_after["entries"])

    tag_bf = client.post(
        f"/api/chats/{chat_id}/memory-vault/backfill",
        headers=headers,
        json={"targetMode": "hybrid"},
    )
    assert tag_bf.status_code == 200
    assert tag_bf.json()["updated"] == 18
    vault_tagged = client.get(f"/api/chats/{chat_id}/memory-vault", headers=headers).json()
    assert vault_tagged["stats"]["missingRecallTagsCount"] == 0


def test_03_vector_llm_logic_and_crossfire_modes_end_to_end(client: TestClient):
    """验证向量模式、LLM 逻辑召回、交火两段式召回及异常时自动平滑降级。"""
    headers, user_id = _register_and_headers(client, "modes")
    _, chat_id = _create_char_and_chat(client, headers)

    aux_r = client.put(
        "/api/memory/aux-config",
        headers=headers,
        json={
            "extractModel": {
                "channelMode": "custom",
                "baseUrl": "https://mock.local/v1",
                "apiKey": "sk-mock-extract-1234",
                "model": "flash-mock",
            },
            "recallModel": {"channelMode": "same_as_extract"},
            "embedding": {
                "enabled": True,
                "baseUrl": "https://mock.local/v1/embeddings",
                "apiKey": "sk-emb-1234",
                "model": "Qwen/Qwen3-Embedding-8B",
            },
            "rerank": {
                "enabled": True,
                "baseUrl": "https://mock.local/v1/rerank",
                "apiKey": "sk-rrk-1234",
                "model": "Qwen/Qwen3-Reranker-8B",
            },
        },
    )
    assert aux_r.status_code == 200

    for i in range(1, 36):
        client.post(
            f"/api/chats/{chat_id}/memory-vault/entries",
            headers=headers,
            json={
                "title": f"星海线索 #{i}",
                "summary": f"第 {i} 号密室记录：关于{'黑曜石圣杯' if i == 7 else '普通补给'}的情报。",
                "recallTags": ["物品:黑曜石圣杯"] if i == 7 else [f"杂项:{i}"],
                "entities": ["黑曜石圣杯"] if i == 7 else [],
                "importance": 5 if i == 7 else 2,
            },
        )

    history_msgs = [{"role": "user", "content": "黑曜石圣杯到底藏在哪里？"}]

    client.put(f"/api/chats/{chat_id}/memory-vault/config", headers=headers, json={"recallMode": "vector"})

    async def _fake_emb(texts, _cfg, **_kw):
        return [[1.0, 0.0, 0.0] if "黑曜石圣杯" in t else [0.1, 0.9, 0.0] for t in texts]

    async def _fake_rerank(_q, docs, _cfg, top_n=30, **_kw):
        ranked = [(i, 0.99 if "黑曜石圣杯" in d else 0.1) for i, d in enumerate(docs)]
        ranked.sort(key=lambda x: x[1], reverse=True)
        return ranked[:top_n]

    with SessionLocal() as db:
        u = db.get(User, user_id)
        s = db.get(ChatSession, chat_id)
        with patch("app.services.memory_service.fetch_external_embeddings", side_effect=_fake_emb), \
             patch("app.services.memory_service.fetch_external_rerank", side_effect=_fake_rerank):
            vec_res = asyncio.run(resolve_vault_memory_for_turn_async(db, u, s, history_messages=history_msgs))
        assert vec_res["effectiveMode"] == "vector"
        assert any(e["entryIndex"] == 7 for e in vec_res["selectedEntries"])

    client.put(f"/api/chats/{chat_id}/memory-vault/config", headers=headers, json={"recallMode": "llm_logic"})
    fake_llm_resp = AsyncMock(return_value=('{"selectedIndices": [7, 35], "reason": "黑曜石圣杯核心线索"}', None))
    with SessionLocal() as db:
        u = db.get(User, user_id)
        s = db.get(ChatSession, chat_id)
        with patch("app.services.memory_service.run_aux_llm_completion", fake_llm_resp):
            llm_res = asyncio.run(resolve_vault_memory_for_turn_async(db, u, s, history_messages=history_msgs))
        assert llm_res["effectiveMode"] == "llm_logic"
        assert [e["entryIndex"] for e in llm_res["selectedEntries"]] == [7, 35]

    client.put(
        f"/api/chats/{chat_id}/memory-vault/config",
        headers=headers,
        json={"recallMode": "crossfire", "crossfireThreshold": 30, "crossfireRecentKeep": 10},
    )
    with SessionLocal() as db:
        u = db.get(User, user_id)
        s = db.get(ChatSession, chat_id)
        with patch("app.services.memory_service.fetch_external_rerank", side_effect=_fake_rerank), \
             patch("app.services.memory_service.run_aux_llm_completion", fake_llm_resp):
            cf_res = asyncio.run(resolve_vault_memory_for_turn_async(db, u, s, history_messages=history_msgs))
        assert cf_res["effectiveMode"] == "crossfire"
        assert 7 in [e["entryIndex"] for e in cf_res["selectedEntries"]]

    with SessionLocal() as db:
        u = db.get(User, user_id)
        s = db.get(ChatSession, chat_id)
        with patch("app.services.memory_service.run_aux_llm_completion", side_effect=RuntimeError("upstream 503")):
            fb_res = asyncio.run(resolve_vault_memory_for_turn_async(db, u, s, history_messages=history_msgs))
        assert fb_res["effectiveMode"] == "hybrid"
        assert "降级" in fb_res["fallbackReason"]


def test_04_custom_tables_lock_protection_and_checkpoint_migration(client: TestClient):
    """验证多维表人工锁定保护与记忆快照导出/跨会话数据搬家导入。"""
    tables = default_custom_tables()
    tables[0]["rows"].append({
        "id": "r_locked_1",
        "locked": True,
        "sourceSeq": 2,
        "cells": {"name": "卡蜜拉", "identity": "暗夜女王", "relation": "挚友", "status": "钟楼"},
    })
    updated = apply_table_updates(
        tables,
        {
            "tbl_characters": {
                "upsert": [
                    {"id": "r_locked_1", "cells": {"name": "卡蜜拉", "relation": "敌人"}},
                    {"cells": {"name": "星野奏", "identity": "主唱", "relation": "信赖", "status": "酒馆"}},
                ],
                "deleteIds": ["r_locked_1"],
            }
        },
        source_seq=6,
    )
    char_rows = updated[0]["rows"]
    locked_row = next(r for r in char_rows if r["id"] == "r_locked_1")
    assert locked_row["cells"]["relation"] == "挚友"
    assert any(r["cells"]["name"] == "星野奏" for r in char_rows)

    headers, _ = _register_and_headers(client, "cp")
    _, chat_a = _create_char_and_chat(client, headers, name="旧卡角色")
    _, chat_b = _create_char_and_chat(client, headers, name="新卡角色")

    client.post(
        f"/api/chats/{chat_a}/memory-vault/entries",
        headers=headers,
        json={
            "title": "王城密约",
            "summary": "在王城北塔定下了三年之约。",
            "recallTags": ["地点:王城北塔", "约定:三年之约"],
            "entities": ["王城北塔"],
            "importance": 5,
            "locked": True,
        },
    )
    cp_resp = client.get(f"/api/chats/{chat_a}/memory-vault/checkpoint", headers=headers)
    assert cp_resp.status_code == 200
    cp_obj = cp_resp.json()["checkpoint"]
    assert cp_obj["format"] == "moyu_tavern_memory_checkpoint_v1"

    imp_resp = client.post(
        f"/api/chats/{chat_b}/memory-vault/checkpoint/import",
        headers=headers,
        json={"checkpoint": cp_obj, "replaceExisting": True},
    )
    assert imp_resp.status_code == 200
    assert imp_resp.json()["importedEntries"] == 1
    vault_b = client.get(f"/api/chats/{chat_b}/memory-vault", headers=headers).json()
    assert len(vault_b["entries"]) == 1
    assert vault_b["entries"][0]["title"] == "王城密约"
    assert vault_b["entries"][0]["locked"] is True


def test_05_reroll_guard_skip_latest_and_delete_rollback(client: TestClient):
    """验证防重 Roll 跳过最新楼层策略，以及删楼自动回滚未锁定纪要并保留锁定纪要。"""
    headers, _ = _register_and_headers(client, "reroll")
    _, chat_id = _create_char_and_chat(client, headers)

    msg_ids = _seed_chat_messages(
        chat_id,
        [
            ("user", "我们前往翡翠森林吧。"),
            ("assistant", "好，我在森林入口捡到了一把青铜钥匙。"),
            ("user", "继续往里走看看遗迹。"),
            ("assistant", "我们在遗迹门口遇到了守门石像。"),
        ],
    )
    client.put(f"/api/chats/{chat_id}/memory-vault/config", headers=headers, json={"skipLatestTurns": 1})

    ex_r = client.post(
        f"/api/chats/{chat_id}/memory-vault/extract",
        headers=headers,
        json={"useLlm": False, "respectSkipLatest": True},
    )
    assert ex_r.status_code == 200
    assert ex_r.json()["lastExtractedSeq"] <= 3

    ex_r2 = client.post(
        f"/api/chats/{chat_id}/memory-vault/extract",
        headers=headers,
        json={"useLlm": False, "respectSkipLatest": False},
    )
    assert ex_r2.status_code == 200
    assert ex_r2.json()["lastExtractedSeq"] == 5

    client.post(
        f"/api/chats/{chat_id}/memory-vault/entries",
        headers=headers,
        json={
            "title": "人工锁定伏笔",
            "summary": "重要手动备注",
            "sourceStartSeq": 4,
            "sourceEndSeq": 5,
            "locked": True,
        },
    )

    del_r = client.delete(f"/api/messages/{msg_ids[-1]}", headers=headers)
    assert del_r.status_code == 200
    vault = client.get(f"/api/chats/{chat_id}/memory-vault", headers=headers).json()
    titles = [e["title"] for e in vault["entries"]]
    assert "人工锁定伏笔" in titles
    assert all(e["locked"] or e["sourceEndSeq"] <= 4 for e in vault["entries"])


def test_06_p2_agent_worldbook_skillize_observe_and_takeover(client: TestClient):
    """验证 P2 原生 AI 语义世界书：一键 Skill 化、手动不覆写、昵称语义唤醒、零侵入不禁用原条目。"""
    headers, _ = _register_and_headers(client, "agentwb")
    cid, chat_id = _create_char_and_chat(client, headers)

    wb_r = client.post(
        "/api/worldbooks/import",
        headers=headers,
        json={
            "title": "暗夜都市设定集",
            "bindToCharacterId": cid,
            "entries": [
                {
                    "id": "e_const",
                    "title": "世界观总纲",
                    "keywords": "常驻设定",
                    "content": "这座城市永夜无昼，霓虹灯下暗流涌动。",
                    "isConstant": True,
                    "enabled": True,
                },
                {
                    "id": "e_camilla",
                    "title": "夜魅·卡蜜拉档案",
                    "keywords": "夜魅,卡蜜拉",
                    "content": "卡蜜拉是暗夜钟楼的怪盗女王，私下被熟人昵称为小卡或黑猫小姐。",
                    "isConstant": False,
                    "enabled": True,
                },
                {
                    "id": "e_sword",
                    "title": "霜华长剑",
                    "keywords": "霜华",
                    "content": "封印着极地寒风的古老佩剑。",
                    "isConstant": False,
                    "enabled": True,
                },
            ],
        },
    )
    assert wb_r.status_code == 200, wb_r.text
    wb_id = wb_r.json()["worldbook"]["id"]

    ed_r = client.put(
        f"/api/chats/{chat_id}/agent-worldbook/entry-skill",
        headers=headers,
        json={
            "bookId": wb_id,
            "entryId": "e_sword",
            "skillSummary": "手动标注的极寒佩剑",
            "triggerWhen": "提到冰剑、寒霜武器时激活",
        },
    )
    assert ed_r.status_code == 200

    sk_r = client.post(
        f"/api/chats/{chat_id}/agent-worldbook/skillize",
        headers=headers,
        json={"forceOverwrite": False},
    )
    assert sk_r.status_code == 200
    assert sk_r.json()["stats"]["updated"] == 1
    assert sk_r.json()["stats"]["skipped"] == 1

    aw_state = client.get(f"/api/chats/{chat_id}/agent-worldbook", headers=headers).json()
    sword_view = next(e for e in aw_state["entries"] if e["entryId"] == "e_sword")
    assert sword_view["skillSummary"] == "手动标注的极寒佩剑"
    assert sword_view["skillSource"] == "manual"

    client.put(
        "/api/memory/aux-config",
        headers=headers,
        json={
            "recallModel": {
                "channelMode": "custom",
                "baseUrl": "https://mock.local/v1",
                "apiKey": "sk-agent-1234",
                "model": "agent-flash",
            }
        },
    )
    client.put(
        f"/api/chats/{chat_id}/agent-worldbook/config",
        headers=headers,
        json={"mode": "takeover", "maxTokenBudget": 4000},
    )

    fake_agent_llm = AsyncMock(return_value=('{"selected": [1], "reason": "用户提到的昵称小卡即夜魅·卡蜜拉"}', None))
    with patch("app.engine.agent_worldbook.run_aux_llm_completion", fake_agent_llm):
        prep_r = client.post(
            f"/api/chats/{chat_id}/messages/prepare",
            headers=headers,
            json={"content": "今晚去找小卡借一把梯子吧。", "localModel": "gpt-5"},
        )
    assert prep_r.status_code == 200, prep_r.text
    prep_data = prep_r.json()
    joined_prompt = "\n".join(m["content"] for m in prep_data["promptMessages"])
    assert "暗夜钟楼的怪盗女王" in joined_prompt
    assert "封印着极地寒风" not in joined_prompt
    wb_hits = prep_data["assistantMessage"]["worldbookHits"]
    assert any(h["matchedKeyword"] == "AI语义唤醒" for h in wb_hits)

    wb_detail = client.get(f"/api/worldbooks/{wb_id}", headers=headers).json()
    camilla_orig = next(e for e in wb_detail["worldbook"]["entries"] if e["id"] == "e_camilla")
    assert camilla_orig["enabled"] is True


def test_07_context_compress_for_director_plugin_and_hide_range(client: TestClient):
    """核心验证：一键压缩旧楼层释放上下文给导演插件，以及一键展开恢复。"""
    headers, _ = _register_and_headers(client, "compress")
    cid, chat_id = _create_char_and_chat(client, headers)

    long_pairs = []
    for i in range(1, 9):
        long_pairs.append(("user", f"第{i}幕探索：我们在古堡大厅里发现了秘宝线索{i}。" + "这是一段非常详细的环境探索描写。" * 25))
        long_pairs.append(("assistant", f"第{i}幕回应：角色仔细端详了秘宝线索{i}并记在笔记本上。" + "这是一段细腻的剧情动作与对白演出。" * 25))
    _seed_chat_messages(chat_id, long_pairs)

    before_preview = client.get(f"/api/chats/by-character/{cid}?preview=true", headers=headers).json()
    before_tokens = before_preview["estimatedTokens"]
    assert before_tokens > 1500

    comp_r = client.post(
        f"/api/chats/{chat_id}/memory-vault/compress-context",
        headers=headers,
        json={"keepRecentMessages": 4, "reservePluginTokens": 4000, "useLlm": False},
    )
    assert comp_r.status_code == 200, comp_r.text
    comp_data = comp_r.json()
    assert comp_data["compressedMessages"] >= 12
    assert comp_data["createdEntries"] >= 1
    assert comp_data["hiddenCount"] >= 12
    assert comp_data["savedTokensEstimate"] > 1000

    after_preview = client.get(f"/api/chats/by-character/{cid}?preview=true", headers=headers).json()
    assert after_preview["estimatedTokens"] < before_tokens * 0.65
    assert after_preview["hiddenMessagesCount"] >= 12
    assert after_preview["memoryVaultSummary"]["compactContextEnabled"] is True
    assert after_preview["memoryVaultSummary"]["reservePluginTokens"] == 4000
    assert any("剧情纪要记忆" in m["content"] for m in after_preview["messages"])

    chat_list = client.get(f"/api/chats/by-character/{cid}", headers=headers).json()
    assert sum(1 for m in chat_list["messages"] if m.get("isHidden")) >= 12

    uncomp_r = client.post(f"/api/chats/{chat_id}/memory-vault/uncompress-context", headers=headers)
    assert uncomp_r.status_code == 200
    assert uncomp_r.json()["hiddenCount"] == 0


def test_08_plugin_sandbox_hide_range_and_generate_raw_compact(client: TestClient):
    """核心验证：导演插件沙盒内真实打通 hideChatMessageRange / hide_state / generateRaw 上下文压缩与前情注入。"""
    headers, user_id = _register_and_headers(client, "plghide")
    cid, chat_id = _create_char_and_chat(client, headers)
    _seed_chat_messages(
        chat_id,
        [
            ("user", "第一幕：我们在钟楼顶拿到了神秘钥匙。"),
            ("assistant", "第二幕：我把钥匙锁进了暗格。"),
            ("user", "第三幕：现在来到港口酒馆。"),
            ("assistant", "第四幕：港口酒馆人声鼎沸。"),
        ],
    )
    client.post(
        f"/api/chats/{chat_id}/memory-vault/entries",
        headers=headers,
        json={
            "title": "钟楼暗格钥匙",
            "summary": "此前在钟楼顶拿到神秘钥匙并锁进了暗格。",
            "recallTags": ["物品:神秘钥匙"],
            "entities": ["神秘钥匙"],
        },
    )

    with SessionLocal() as db:
        plg = UserPlugin(
            user_id=user_id,
            slug="nde-director-test",
            name="NDE 导演测试插件",
            runtime_type="sillytavern_js",
            is_enabled=True,
        )
        db.add(plg)
        db.commit()
        pid = plg.id

    stoken = create_plugin_sandbox_token(user_id=user_id, plugin_id=pid)

    script_js = client.get(f"/api/plugins/sandbox/{pid}/script.js?stoken={stoken}")
    assert script_js.status_code == 200
    assert "rt.stContext.hideChatMessageRange" in script_js.text
    assert "unhideChatMessageRange" in script_js.text

    hr_r = client.post(
        f"/api/plugins/sandbox/{pid}/chat/hide-range?stoken={stoken}",
        json={"characterId": cid, "start": 0, "end": 2, "unhide": False},
    )
    assert hr_r.status_code == 200, hr_r.text
    assert hr_r.json()["hiddenCount"] == 3

    unhidden_r = client.get(
        f"/api/plugins/sandbox/{pid}/chat?characterId={cid}&hideState=unhidden&stoken={stoken}"
    ).json()
    hidden_r = client.get(
        f"/api/plugins/sandbox/{pid}/chat?characterId={cid}&hideState=hidden&stoken={stoken}"
    ).json()
    assert len(hidden_r["chat"]) == 3
    assert all(m["is_hidden"] is True and m["is_system"] is True for m in hidden_r["chat"])
    assert len(unhidden_r["chat"]) == 2
    assert all(m["is_hidden"] is False for m in unhidden_r["chat"])

    target_id = unhidden_r["chat"][0]["id"]
    patch_r = client.patch(
        f"/api/plugins/sandbox/{pid}/chat/messages?stoken={stoken}",
        json={"characterId": cid, "updates": [{"id": target_id, "is_hidden": True}]},
    )
    assert patch_r.status_code == 200
    assert patch_r.json()["updated"] == 1

    client.patch(
        "/api/auth/llm-config",
        headers=headers,
        json={"baseUrl": "https://mock.local/v1", "apiKey": "sk-main-test", "model": "mock-gpt"},
    )
    captured_messages = []

    async def _fake_stream(messages, **_kw):
        captured_messages.extend(messages)
        yield "导演推进建议：港口暗流涌动。"

    with patch("app.api.plugin_routes.stream_llm_completion", side_effect=_fake_stream):
        raw_r = client.post(
            f"/api/plugins/sandbox/{pid}/generate-raw?stoken={stoken}",
            json={
                "characterId": cid,
                "includeHistory": True,
                "maxContextTokens": 4096,
                "prompt": "请根据当前局面给出导演推演。",
            },
        )
    assert raw_r.status_code == 200, raw_r.text
    joined = "\n".join(m["content"] for m in captured_messages)
    assert "第一幕：我们在钟楼顶拿到了神秘钥匙" not in joined
    assert "第四幕：港口酒馆人声鼎沸" in joined
    assert "钟楼暗格钥匙" in joined


def test_09_aux_config_key_masking_and_partial_update(client: TestClient):
    """验证辅助模型密钥掩码、留空更新不覆盖原 Key 与显式 clearApiKey 清空。"""
    headers, _ = _register_and_headers(client, "auxmask")
    r1 = client.put(
        "/api/memory/aux-config",
        headers=headers,
        json={
            "extractModel": {
                "channelMode": "custom",
                "baseUrl": "https://api.example.com/v1",
                "apiKey": "sk-super-secret-9999",
                "model": "flash-1",
            }
        },
    )
    assert r1.status_code == 200
    cfg1 = r1.json()["config"]["extractModel"]
    assert cfg1["apiKey"] == ""
    assert cfg1["hasApiKey"] is True
    assert cfg1["apiKeyMasked"] == "sk-s****9999"

    # 仅修改模型名、留空 apiKey 应保留原密钥
    r2 = client.put(
        "/api/memory/aux-config",
        headers=headers,
        json={"extractModel": {"model": "flash-2", "apiKey": ""}},
    )
    assert r2.status_code == 200
    assert r2.json()["config"]["extractModel"]["hasApiKey"] is True
    assert r2.json()["config"]["extractModel"]["model"] == "flash-2"

    # 显式 clearApiKey=True 清空密钥
    r3 = client.put(
        "/api/memory/aux-config",
        headers=headers,
        json={"extractModel": {"clearApiKey": True}},
    )
    assert r3.status_code == 200
    assert r3.json()["config"]["extractModel"]["hasApiKey"] is False


def test_10_plugin_overflow_post_trim_no_422(client: TestClient):
    """验证在较紧上下文上限下启用大体积导演插件注入时，主聊天自动安全收缩最早可裁剪历史而不崩 422。"""
    headers, user_id = _register_and_headers(client, "plgtrim")
    cid, chat_id = _create_char_and_chat(client, headers)

    _seed_chat_messages(
        chat_id,
        [("user" if i % 2 == 0 else "assistant", f"旧剧情第{i}段：" + "详细对白与场景描写。" * 35) for i in range(14)],
    )
    client.patch(f"/api/chats/{chat_id}/settings", headers=headers, json={"contextLimitTokens": 4096})

    with SessionLocal() as db:
        plg = UserPlugin(
            user_id=user_id,
            slug="heavy-director-plugin",
            name="重型导演绘卷插件",
            runtime_type="declarative",
            is_enabled=True,
            hooks_json=json.dumps(
                {
                    "promptInjections": [
                        {
                            "id": "dir_world_scroll",
                            "enabled": True,
                            "role": "system",
                            "position": "after_history",
                            "content": "【NDE导演世界绘卷】" + ("势力暗流涌动、人物动态演化记录。" * 60),
                        }
                    ]
                },
                ensure_ascii=False,
            ),
        )
        db.add(plg)
        db.commit()

    client.put(
        f"/api/chats/{chat_id}/memory-vault/config",
        headers=headers,
        json={"reservePluginTokens": 1600},
    )
    prep_r = client.post(
        f"/api/chats/{chat_id}/messages/prepare",
        headers=headers,
        json={"content": "现在开始执行港口潜入计划！", "localModel": "gpt-4o", "localContextLimit": 4096},
    )
    assert prep_r.status_code == 200, prep_r.text
    prompt_msgs = prep_r.json()["promptMessages"]
    joined = "\n".join(m["content"] for m in prompt_msgs)
    assert "【NDE导演世界绘卷】" in joined
    assert "现在开始执行港口潜入计划！" in joined


def test_11_worldline_fork_inherits_memory_entries_and_delete_cleans_up(client: TestClient):
    """二次复核验证：平行世界线分叉继承截止楼层的结构化记忆，删除分支时级联清理孤儿记忆。"""
    headers, _ = _register_and_headers(client, "wlfork")
    _, chat_id = _create_char_and_chat(client, headers)
    msg_ids = _seed_chat_messages(
        chat_id,
        [
            ("user", "第1轮对话"),
            ("assistant", "第1轮回复"),
            ("user", "第2轮对话"),
            ("assistant", "第2轮回复"),
        ],
    )
    # seq=1开场白, 2..3为第1轮, 4..5为第2轮
    client.post(
        f"/api/chats/{chat_id}/memory-vault/entries",
        headers=headers,
        json={"title": "分叉前纪要", "summary": "第1轮已发生", "sourceStartSeq": 2, "sourceEndSeq": 3},
    )
    client.post(
        f"/api/chats/{chat_id}/memory-vault/entries",
        headers=headers,
        json={"title": "分叉后纪要", "summary": "第2轮才发生", "sourceStartSeq": 4, "sourceEndSeq": 5},
    )

    # 从 msg_ids[1]（seq=3）分叉平行世界线并立即切换
    fork_r = client.post(
        f"/api/chats/{chat_id}/worldlines/fork",
        headers=headers,
        json={"name": "平行支线A", "forkFromMessageId": msg_ids[1], "switchImmediately": True},
    )
    assert fork_r.status_code == 200, fork_r.text
    wl_new = fork_r.json()["createdWorldlineId"]

    vault_fork = client.get(f"/api/chats/{chat_id}/memory-vault", headers=headers).json()
    fork_titles = [e["title"] for e in vault_fork["entries"]]
    assert "分叉前纪要" in fork_titles, "分叉线应继承分叉点之前的记忆"
    assert "分叉后纪要" not in fork_titles, "分叉线不应泄露分叉点之后的记忆"

    # 切回主线并删除该平行分支，验证该分支记忆行被级联清理
    client.post(f"/api/chats/{chat_id}/worldlines/main/switch", headers=headers)
    del_wl = client.delete(f"/api/chats/{chat_id}/worldlines/{wl_new}", headers=headers)
    assert del_wl.status_code == 200, del_wl.text
    from app.models.entities import ChatMemoryEntry
    with SessionLocal() as db:
        leftover = db.query(ChatMemoryEntry).filter(
            ChatMemoryEntry.chat_id == chat_id,
            ChatMemoryEntry.worldline_id == wl_new,
        ).count()
    assert leftover == 0


def test_12_sandbox_hide_range_by_exact_message_ids_and_aux_model_choices(client: TestClient):
    """二次复核验证：沙盒 hide-range 按精确 messageIds 隐藏绝不索引错位，且 aux-config 返回已保存/官方模型选项。"""
    headers, user_id = _register_and_headers(client, "exacthide")
    cid, chat_id = _create_char_and_chat(client, headers)
    msg_ids = _seed_chat_messages(
        chat_id,
        [("user", f"消息 {i}") for i in range(1, 7)],
    )
    with SessionLocal() as db:
        plg = UserPlugin(
            user_id=user_id,
            slug="nde-exact-hide",
            name="导演精确隐藏测试",
            runtime_type="sillytavern_js",
            is_enabled=True,
        )
        db.add(plg)
        db.commit()
        pid = plg.id

    stoken = create_plugin_sandbox_token(user_id=user_id, plugin_id=pid)
    # 故意传 start=0, end=0 但指定 messageIds=[msg_ids[3], msg_ids[4]]，验证精准命中指定 ID 而非第 0 条
    hr = client.post(
        f"/api/plugins/sandbox/{pid}/chat/hide-range?stoken={stoken}",
        json={"characterId": cid, "start": 0, "end": 0, "unhide": False, "messageIds": [msg_ids[3], msg_ids[4]]},
    )
    assert hr.status_code == 200, hr.text
    assert hr.json()["hiddenCount"] == 2
    hidden_items = client.get(
        f"/api/plugins/sandbox/{pid}/chat?characterId={cid}&hideState=hidden&stoken={stoken}"
    ).json()["chat"]
    assert {m["id"] for m in hidden_items} == {msg_ids[3], msg_ids[4]}

    aux_get = client.get("/api/memory/aux-config", headers=headers)
    assert aux_get.status_code == 200
    assert "savedModels" in aux_get.json()
    assert "officialModels" in aux_get.json()


def test_13_all_sandbox_virtual_js_and_host_html_valid_syntax(client: TestClient, tmp_path):
    """永久防线：验证沙盒全部虚拟 ES 模块、虚拟库与宿主页面内联脚本均无 JS SyntaxError（如未转义换行）。"""
    import re
    import shutil
    import subprocess
    from app.api import plugin_routes

    assert ".join('\\n')" in plugin_routes._VIRTUAL_SCRIPT_JS
    assert ".join('\n')" not in plugin_routes._VIRTUAL_SCRIPT_JS

    node_bin = shutil.which("node")
    # 1. 校验所有 _VIRTUAL_*_JS 常量
    for name in sorted(dir(plugin_routes)):
        if not (name.startswith("_VIRTUAL_") and name.endswith("_JS")):
            continue
        code = getattr(plugin_routes, name)
        assert isinstance(code, str) and code.strip()
        if node_bin:
            f = tmp_path / f"{name}.mjs"
            f.write_text(code, encoding="utf-8")
            proc = subprocess.run([node_bin, "--check", str(f)], capture_output=True, text=True)
            assert proc.returncode == 0, f"{name} JS syntax error:\n{proc.stderr}"

    # 2. 校验宿主页面在常规与悬浮两种模式下产出的所有 <script> 块
    fake_plugin = UserPlugin(
        id="plg_syntax_guard",
        user_id="u_guard",
        slug="syntax-guard",
        name="Syntax Guard",
        version="1.0.0",
        runtime_type="sillytavern_js",
        author="Tester",
        description="",
        manifest_json="{}",
        settings_json="{}",
        hooks_json="{}",
        is_enabled=True,
        entry_js="index.js",
        entry_css="",
        storage_dir="",
    )
    for floating, docked in ((False, False), (True, False), (True, True)):
        html = plugin_routes._render_sandbox_host_html(
            plugin=fake_plugin,
            initial_state={
                "pluginId": "plg_syntax_guard",
                "characterId": "c1",
                "activeModel": "gpt-4o",
                "chat": [],
                "maxContext": 128000,
                "presets": [],
                "worldbooks": [],
                "settings": {},
                "extensionSettings": {},
                "chatMetadata": {},
                "hooks": {},
            },
            stoken="tok_guard",
            theme="dark",
            floating=floating,
            docked=docked,
        )
        if docked:
            assert "const IS_DOCKED_MODE = true;" in html
        scripts = [
            (m.group(1), m.group(2))
            for m in re.finditer(r"<script([^>]*)>([\s\S]*?)</script>", html, re.I)
            if m.group(2).strip()
        ]
        assert scripts, f"floating={floating}, docked={docked} should emit sandbox scripts"
        if node_bin:
            for idx, (attrs, body) in enumerate(scripts):
                ext = ".mjs" if "module" in attrs.lower() else ".js"
                f = tmp_path / f"host_fl{int(floating)}_dk{int(docked)}_{idx}{ext}"
                f.write_text(body, encoding="utf-8")
                proc = subprocess.run([node_bin, "--check", str(f)], capture_output=True, text=True)
                assert proc.returncode == 0, f"host script floating={floating} docked={docked} #{idx} syntax error:\n{proc.stderr}"

    # 3. 验证通过真实沙盒 HTTP 路由拉取 /script.js 与 docked=1 host.html 均通过 Node V8 解析
    headers, user_id = _register_and_headers(client, "jsguard")
    with SessionLocal() as db:
        plg = UserPlugin(
            user_id=user_id,
            slug="js-guard-http",
            name="JS Guard HTTP",
            runtime_type="sillytavern_js",
            is_enabled=True,
        )
        db.add(plg)
        db.commit()
        pid = plg.id
    stoken = create_plugin_sandbox_token(user_id=user_id, plugin_id=pid)
    resp = client.get(f"/api/plugins/sandbox/{pid}/script.js?stoken={stoken}")
    assert resp.status_code == 200
    assert ".join('\\n')" in resp.text
    if node_bin:
        f = tmp_path / "http_script.mjs"
        f.write_text(resp.text, encoding="utf-8")
        proc = subprocess.run([node_bin, "--check", str(f)], capture_output=True, text=True)
        assert proc.returncode == 0, f"HTTP /script.js syntax error:\n{proc.stderr}"
    docked_resp = client.get(f"/api/plugins/sandbox/{pid}/host.html?floating=1&docked=1&stoken={stoken}")
    assert docked_resp.status_code == 200
    assert "const IS_DOCKED_MODE = true;" in docked_resp.text


