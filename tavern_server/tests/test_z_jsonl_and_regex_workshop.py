import json
import uuid

from fastapi.testclient import TestClient

from app.core.database import Base, SessionLocal, engine, run_lightweight_migrations
from app.core.security import create_access_token, hash_password
from app.main import app
from app.models.entities import User


def _register_and_auth(_client: TestClient):
    Base.metadata.create_all(bind=engine)
    run_lightweight_migrations()
    email = f"jsonl_rx_{uuid.uuid4().hex[:8]}@moyu.test"
    with SessionLocal() as db:
        u = User(
            email=email,
            password_hash=hash_password("Password123!"),
            nickname="老酒馆旅人",
            is_active=True,
        )
        db.add(u)
        db.commit()
        uid = u.id
    token = create_access_token(uid)
    return {"Authorization": f"Bearer {token}"}


def _create_char(client: TestClient, headers: dict, name: str = "白露") -> str:
    res = client.post(
        "/api/characters",
        headers=headers,
        json={
            "name": name,
            "title": "测试角色",
            "systemPersona": f"你是{name}，请保持角色人设。STATIC_PREFIX_TOKEN",
            "openingMessage": f"「欢迎来到酒馆，{{{{user}}}}。」",
        },
    )
    assert res.status_code == 200, res.text
    return res.json()["character"]["id"]


def test_sillytavern_jsonl_export_and_import_modes():
    with TestClient(app) as client:
        headers = _register_and_auth(client)
        char_id = _create_char(client, headers, "白露")

        chat_res = client.get(f"/api/chats/by-character/{char_id}", headers=headers)
        assert chat_res.status_code == 200, chat_res.text
        chat_id = chat_res.json()["chat"]["id"]

        # 1. 导出初始会话为标准 SillyTavern .jsonl
        exp = client.get(f"/api/chats/{chat_id}/export-jsonl", headers=headers)
        assert exp.status_code == 200
        exp_lines = [ln for ln in exp.text.splitlines() if ln.strip()]
        assert len(exp_lines) >= 2
        hdr = json.loads(exp_lines[0])
        assert hdr["character_name"] == "白露"
        assert hdr["chat_metadata"]["moyu_tavern_export"] is True

        # 2. 构造带多分支 swipes 与 swipe_id 的标准 SillyTavern .jsonl
        st_jsonl = "\n".join(
            [
                json.dumps(
                    {
                        "user_name": "老酒馆旅人",
                        "character_name": "白露",
                        "create_date": "2026-12-28@12h00m00s",
                        "chat_metadata": {"note": "from_st"},
                    },
                    ensure_ascii=False,
                ),
                json.dumps(
                    {
                        "name": "白露",
                        "is_user": False,
                        "is_system": False,
                        "send_date": "2026-12-28T12:00:01Z",
                        "mes": "分支二：窗外雨声淅沥。",
                        "swipes": [
                            "分支一：月光照进酒馆。",
                            "分支二：窗外雨声淅沥。",
                            "分支三：烛火轻轻摇曳。",
                        ],
                        "swipe_id": 1,
                    },
                    ensure_ascii=False,
                ),
                json.dumps(
                    {
                        "name": "老酒馆旅人",
                        "is_user": True,
                        "is_system": False,
                        "send_date": "2026-12-28T12:01:00Z",
                        "mes": "给我来一杯热苹果酒。",
                    },
                    ensure_ascii=False,
                ),
            ]
        )

        # 2a) new_worldline 模式：保留旧世界线，为导入内容新建独立世界线并完整保留 3 个分支
        imp1 = client.post(
            f"/api/chats/{chat_id}/import-jsonl",
            headers=headers,
            json={
                "content": st_jsonl,
                "mode": "new_worldline",
                "worldlineName": "ST 迁入主线",
                "filename": "bailu_2026.jsonl",
            },
        )
        assert imp1.status_code == 200, imp1.text
        d1 = imp1.json()
        assert d1["ok"] is True
        assert d1["importedCount"] == 2
        assert d1["swipeCount"] == 4  # 3 swipes + 1 user turn
        assert len(d1["worldlines"]) >= 2
        assert len(d1["messages"]) == 2
        assert d1["messages"][0]["branches"] == [
            "分支一：月光照进酒馆。",
            "分支二：窗外雨声淅沥。",
            "分支三：烛火轻轻摇曳。",
        ]
        assert d1["messages"][0]["activeBranchIndex"] == 1
        assert d1["messages"][1]["role"] == "user"

        # 2b) 再次导出验证无损往返（swipes + swipe_id 100% 一致）
        exp2 = client.get(f"/api/chats/{chat_id}/export-jsonl", headers=headers)
        assert exp2.status_code == 200
        exp2_lines = [json.loads(ln) for ln in exp2.text.splitlines() if ln.strip()]
        assert len(exp2_lines) == 3  # header + 2 messages
        assert exp2_lines[1]["swipe_id"] == 1
        assert len(exp2_lines[1]["swipes"]) == 3

        # 2c) append 模式：追加 1 条对话至末尾
        append_jsonl = json.dumps(
            {"name": "白露", "is_user": False, "mes": "热苹果酒端上来了。"},
            ensure_ascii=False,
        )
        imp2 = client.post(
            f"/api/chats/{chat_id}/import-jsonl",
            headers=headers,
            json={"content": append_jsonl, "mode": "append"},
        )
        assert imp2.status_code == 200, imp2.text
        assert len(imp2.json()["messages"]) == 3

        # 2d) replace 模式：先自动创建安全备份世界线，再替换当前对话
        wl_before_replace = len(imp2.json()["worldlines"])
        imp3 = client.post(
            f"/api/chats/{chat_id}/import-jsonl",
            headers=headers,
            json={
                "content": json.dumps(
                    [{"role": "assistant", "content": "全新覆盖后的开篇。"}],
                    ensure_ascii=False,
                ),
                "mode": "replace",
            },
        )
        assert imp3.status_code == 200, imp3.text
        d3 = imp3.json()
        assert len(d3["messages"]) == 1
        assert len(d3["worldlines"]) == wl_before_replace + 1
        assert any(w.get("tag") == "自动备份" for w in d3["worldlines"])

        # 2e) 非法空内容返回 422
        bad = client.post(
            f"/api/chats/{chat_id}/import-jsonl",
            headers=headers,
            json={"content": "not json at all\nstill broken", "mode": "new_worldline"},
        )
        assert bad.status_code == 422


def test_user_regex_workshop_layers_scope_and_kv_cache_protection():
    with TestClient(app) as client:
        headers = _register_and_auth(client)
        char_a = _create_char(client, headers, "霜狐")
        char_b = _create_char(client, headers, "铃兰")

        # 1. 一键导入 SillyTavern 正则包（展示层全局 + 提示词层全局 + 角色专属展示层）
        import_payload = {
            "regex_scripts": [
                {
                    "id": "st_disp_1",
                    "scriptName": "展示层隐藏备注",
                    "findRegex": r"/<note>[\s\S]*?<\/note>/gi",
                    "replaceString": "",
                    "placement": [2],
                    "markdownOnly": True,
                    "promptOnly": False,
                    "disabled": False,
                },
                {
                    "id": "st_prompt_1",
                    "scriptName": "提示词层清理口癖",
                    "findRegex": r"/STATIC_PREFIX_TOKEN|旧口癖/g",
                    "replaceString": "新表达",
                    "placement": [1, 2],
                    "markdownOnly": False,
                    "promptOnly": True,
                    "disabled": False,
                },
            ]
        }
        imp = client.post(
            "/api/regex-scripts/import",
            headers=headers,
            json={"content": json.dumps(import_payload, ensure_ascii=False), "scope": "global"},
        )
        assert imp.status_code == 200, imp.text
        assert imp.json()["importedCount"] == 2

        # 重复导入自动去重
        imp_dup = client.post(
            "/api/regex-scripts/import",
            headers=headers,
            json={"content": json.dumps(import_payload, ensure_ascii=False), "scope": "global"},
        )
        assert imp_dup.status_code == 200
        assert imp_dup.json()["importedCount"] == 0
        assert imp_dup.json()["skippedDuplicates"] == 2

        # 追加一条仅对角色 A 生效的正则
        scripts = imp.json()["scripts"]
        scripts.append(
            {
                "id": "char_a_only",
                "scriptName": "仅角色A口吻替换",
                "findRegex": "/FOX_TAG/g",
                "replaceString": "狐尾轻摇",
                "placement": [2],
                "markdownOnly": True,
                "promptOnly": False,
                "scope": "character",
                "characterId": char_a,
            }
        )
        saved = client.put("/api/regex-scripts", headers=headers, json={"scripts": scripts})
        assert saved.status_code == 200, saved.text
        assert saved.json()["summary"]["total"] == 3

        # 导出 JSON 校验
        exported = client.get("/api/regex-scripts/export", headers=headers)
        assert exported.status_code == 200
        exp_obj = exported.json()
        assert len(exp_obj["regex_scripts"]) == 3

        # 非法正则语法返回 422
        invalid_save = client.put(
            "/api/regex-scripts",
            headers=headers,
            json={
                "scripts": [
                    {
                        "scriptName": "坏正则",
                        "findRegex": "/[unclosed/g",
                        "replaceString": "",
                    }
                ]
            },
        )
        assert invalid_save.status_code == 422

        # 2. 双层实时测试沙盒：验证展示层与提示词层完全隔离
        test_res = client.post(
            "/api/regex-scripts/test",
            headers=headers,
            json={
                "sampleText": "<note>内部隐藏</note>旧口癖与FOX_TAG",
                "placement": 2,
                "characterId": char_a,
            },
        )
        assert test_res.status_code == 200, test_res.text
        tr = test_res.json()
        assert tr["validRegex"] is True
        # 展示层：隐藏 <note> 并替换 FOX_TAG，但保留“旧口癖”（因为它是 promptOnly）
        assert "<note>" not in tr["displayAfter"]
        assert "狐尾轻摇" in tr["displayAfter"]
        assert "旧口癖" in tr["displayAfter"]
        # 提示词层：把“旧口癖”替换为“新表达”，但不跑 markdownOnly 的 <note> 和 FOX_TAG 规则
        assert "新表达" in tr["promptAfter"]
        assert "<note>内部隐藏</note>" in tr["promptAfter"]
        assert "FOX_TAG" in tr["promptAfter"]

        # 3. 验证真实聊天管线：
        #    (a) 静态 messages[0] 里的 STATIC_PREFIX_TOKEN 绝不被正则改写（KV-Cache 前缀 100% 受保护）
        #    (b) 历史消息中的 promptOnly 规则生效，markdownOnly 规则不污染模型上下文
        #    (c) commit-local 保存回复时，角色 A 命中 char_a_only 规则，角色 B 不命中
        chat_a_id = client.get(f"/api/chats/by-character/{char_a}", headers=headers).json()["chat"]["id"]
        chat_b_id = client.get(f"/api/chats/by-character/{char_b}", headers=headers).json()["chat"]["id"]

        prep_a = client.post(
            f"/api/chats/{chat_a_id}/messages/prepare",
            headers=headers,
            json={"content": "用户说了旧口癖", "localModel": "gpt-4o"},
        )
        assert prep_a.status_code == 200, prep_a.text
        prep_data = prep_a.json()
        prompt_msgs = prep_data["promptMessages"]
        # messages[0] 静态系统前缀保持原样（STATIC_PREFIX_TOKEN 未被替换，保住 KV-Cache）
        assert "STATIC_PREFIX_TOKEN" in prompt_msgs[0]["content"]
        # 历史中的 user 消息命中了 promptOnly 规则
        assert any(
            m["role"] == "user" and "新表达" in m["content"] and "旧口癖" not in m["content"]
            for m in prompt_msgs
        )

        # commit-local 角色 A：展示层规则生效（<note> 隐藏、FOX_TAG -> 狐尾轻摇），promptOnly 不改动展示文本
        ai_msg_a_id = prep_data["assistantMessage"]["id"]
        commit_a = client.post(
            f"/api/chats/{chat_a_id}/messages/{ai_msg_a_id}/commit-local",
            headers=headers,
            json={
                "rawContent": "<note>密语</note>旧口癖与FOX_TAG",
                "status": "done",
            },
        )
        assert commit_a.status_code == 200, commit_a.text
        c_a_text = commit_a.json()["content"]
        assert "<note>" not in c_a_text
        assert "狐尾轻摇" in c_a_text
        assert "旧口癖" in c_a_text

        # commit-local 角色 B：全局 <note> 规则生效，但角色 A 专属 FOX_TAG 不生效
        prep_b = client.post(
            f"/api/chats/{chat_b_id}/messages/prepare",
            headers=headers,
            json={"content": "你好", "localModel": "gpt-4o"},
        )
        assert prep_b.status_code == 200, prep_b.text
        ai_msg_b_id = prep_b.json()["assistantMessage"]["id"]
        commit_b = client.post(
            f"/api/chats/{chat_b_id}/messages/{ai_msg_b_id}/commit-local",
            headers=headers,
            json={"rawContent": "<note>密语</note>保持FOX_TAG", "status": "done"},
        )
        assert commit_b.status_code == 200, commit_b.text
        c_b_text = commit_b.json()["content"]
        assert "<note>" not in c_b_text
        assert "FOX_TAG" in c_b_text
