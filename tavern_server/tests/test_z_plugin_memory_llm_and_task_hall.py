"""插件沙盒增强端到端回归测试：
1. 原生结构化记忆库（80 条剧情纪要 + 2 条长期写作约定 + 远期大总结 + 多维表）全量同步给插件：
   - 虚拟世界书（含 AM0000 总览 + AM0001..AM0080 全量词条 + 写作约定 + 多维表）
   - AutoCardUpdaterAPI 只读虚拟表（sheet_moyu_chronicle / sheet_moyu_directives）与只读保护
   - 原生 /memory-vault 端点全量读取
   - generateRaw(includeHistory=True) 不再截断为 15 条，可覆盖全部 80 条编年史与写作约定
2. 插件第二 LLM 接口（OpenAI 兼容 /llm/v1/models 与 /llm/v1/chat/completions）：
   - Bearer sk-moyu-sandbox-<stoken> 鉴权、模型清单聚合（主连接 + 已保存模型库 + 官方启用模型）
   - 非流式 JSON 与流式 SSE 双模式生成、以及沙盒 HTML 自动预填脚本与骨架屏防黑屏注入
3. 外部任务大厅（https://renwu.momoaisite.com/）代理、解析、筛选、缓存降级与一键导入世界书并绑定会话。
"""

import io
import json
import uuid
import zipfile

import pytest
from httpx import ASGITransport, AsyncClient

from app.api import plugin_routes as plugin_routes_module
from app.core.database import Base, SessionLocal, engine, run_lightweight_migrations
from app.core.security import create_access_token, hash_password
from app.main import app
from app.models.entities import (
    Character,
    ChatMemoryEntry,
    ChatSession,
    OfficialModel,
    PromptPreset,
    User,
    WorldbookPackage,
)
from app.services import plugin_sandbox_extras as extras_module


def _make_zip_bytes(files: dict[str, str]) -> bytes:
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w", zipfile.ZIP_DEFLATED) as zf:
        for rel, content in files.items():
            zf.writestr(rel, content)
    return buf.getvalue()


def _seed_user_session_with_82_memories() -> tuple[str, dict[str, str], str, str]:
    Base.metadata.create_all(bind=engine)
    run_lightweight_migrations()
    suffix = uuid.uuid4().hex[:8]
    with SessionLocal() as db:
        saved_models = [
            {
                "id": f"ul_{suffix}",
                "name": "轻量填表第二模型",
                "model": "gpt-4o-mini-saved",
                "baseUrl": "https://saved.example.com/v1",
                "apiKey": "sk-saved-secret",
                "enabled": True,
            }
        ]
        user = User(
            email=f"vault_{suffix}@test.local",
            password_hash=hash_password("Pass123456!"),
            nickname=f"档案测试_{suffix}",
            is_active=True,
            wallet_balance=20.0,
            llm_channel_mode="custom",
            custom_llm_base_url="https://mock.example.com/v1",
            custom_llm_api_key="sk-custom-main-key",
            custom_llm_model="claude-sonnet-main",
            saved_llm_models_json=json.dumps(saved_models, ensure_ascii=False),
        )
        db.add(user)
        db.flush()

        ch = Character(
            owner_id=user.id,
            is_official=False,
            name="奶绿花店",
            title="永安路花店日常",
            tagline="温暖又带暗线的城市故事",
            system_persona="角色设定文本",
            opening_message="清晨的花店刚打开玻璃门。",
            initial_location="永安路花店",
            initial_affinity=65,
            enable_status_bar=False,
        )
        db.add(ch)
        db.flush()

        # 额外造 3 个预设，验证首屏 host.html 轻量化只对激活预设内联完整 prompts
        preset_ids = []
        for idx in range(3):
            pr = PromptPreset(
                owner_id=user.id,
                is_official=False,
                name=f"测试预设_{suffix}_{idx}",
                description="用于验证首屏瘦身",
                prompts_json=json.dumps(
                    [{"id": f"p_{idx}", "role": "system", "name": f"条目{idx}", "content": "X" * 600, "enabled": True}],
                    ensure_ascii=False,
                ),
            )
            db.add(pr)
            db.flush()
            preset_ids.append(pr.id)

        mem_db_cfg = {
            "macroSummary": "远期总览：小糖与奶绿姐在永安路经营花店，并共同调查神秘猎捕组织的线索。",
            "customTables": [
                {
                    "id": "tbl_items",
                    "name": "重要道具表",
                    "enabled": True,
                    "injectMode": "dynamic",
                    "columns": [
                        {"key": "item", "label": "道具"},
                        {"key": "owner", "label": "持有者"},
                    ],
                    "rows": [{"item": "花店后门铜钥匙", "owner": "小糖"}],
                }
            ],
        }
        sess = ChatSession(
            user_id=user.id,
            character_id=ch.id,
            preset_id=preset_ids[0],
            memory_db_json=json.dumps(mem_db_cfg, ensure_ascii=False),
        )
        db.add(sess)
        db.flush()

        # 写入 80 条剧情纪要 + 2 条作者长期写作约定（与 get_active_worldline_id 默认值 main 对齐）
        for i in range(1, 81):
            db.add(
                ChatMemoryEntry(
                    chat_id=sess.id,
                    worldline_id="main",
                    entry_index=i,
                    source_start_seq=(i - 1) * 2 + 1,
                    source_end_seq=i * 2,
                    title=f"花店事件第{i}幕",
                    summary=f"第{i}条原生数据库纪要：小糖与奶绿姐处理了第{i}批鲜花并记录了线索编号K{i:03d}。",
                    entry_kind="story",
                    entities_json=json.dumps(["小糖", "奶绿姐"], ensure_ascii=False),
                    recall_tags_json=json.dumps([f"线索K{i:03d}"], ensure_ascii=False),
                    importance=3,
                )
            )
        for d_idx in range(1, 3):
            db.add(
                ChatMemoryEntry(
                    chat_id=sess.id,
                    worldline_id="main",
                    entry_index=100 + d_idx,
                    source_start_seq=0,
                    source_end_seq=0,
                    title=f"长期约定{d_idx}",
                    summary=f"写作铁律{d_idx}：有外人在场绝不暴露花店底细与两人真实关系。",
                    entry_kind="writing_directive",
                    entities_json="[]",
                    recall_tags_json="[]",
                    importance=5,
                )
            )
        db.commit()
        token = create_access_token(user.id)
        return user.id, {"Authorization": f"Bearer {token}"}, ch.id, sess.id


@pytest.mark.asyncio
async def test_native_80_memories_exposed_to_plugins_and_boot_optimized():
    _, headers, char_id, _ = _seed_user_session_with_82_memories()
    zip_bytes = _make_zip_bytes(
        {
            "manifest.json": json.dumps(
                {
                    "display_name": "NDE 记忆验证插件",
                    "version": "5.4.0",
                    "js": "index.js",
                },
                ensure_ascii=False,
            ),
            "index.js": "console.log('nde mock ready');",
        }
    )

    transport = ASGITransport(app=app)
    async with AsyncClient(transport=transport, base_url="http://test") as client:
        up = await client.post(
            "/api/plugins/install-file",
            headers=headers,
            files={"file": ("nde-mock.zip", zip_bytes, "application/zip")},
        )
        assert up.status_code == 200, up.text
        plugin = up.json()["plugin"]
        plugin_id = plugin["id"]
        sandbox_url = plugin["sandboxUrl"]
        stoken = sandbox_url.split("stoken=")[1].split("&")[0]

        # 1. 首屏 host.html：确认包含骨架屏、第二 LLM 自动预填、MoyuMemoryVaultAPI 与 task_hall_apply
        host_resp = await client.get(
            f"/api/plugins/sandbox/{plugin_id}/host.html?characterId={char_id}&docked=1&stoken={stoken}"
        )
        assert host_resp.status_code == 200
        html_text = host_resp.text
        assert "moyu_boot_splash" in html_text
        assert "sandbox_ui_ready" in html_text
        assert "acu-role-monitor-llm" in html_text
        assert "MoyuMemoryVaultAPI" in html_text
        assert "task_hall_apply" in html_text
        assert "[墨屿原生记忆库] 奶绿花店" in html_text
        # 验证首屏状态精简：只有一个激活预设带 promptsLoaded=true
        assert '"promptsLoaded": false' in html_text

        # 2. 世界书列表包含虚拟原生记忆库，读取按名称返回全部 AM0001..AM0080 + 总览 + 写作约定 + 多维表
        wb_list_resp = await client.get(
            f"/api/plugins/sandbox/{plugin_id}/worldbooks?characterId={char_id}&stoken={stoken}"
        )
        assert wb_list_resp.status_code == 200
        wbs = wb_list_resp.json()["worldbooks"]
        virtual_wb = next((w for w in wbs if w.get("isVirtualMemoryVault")), None)
        assert virtual_wb is not None
        assert virtual_wb["bound"] is True
        assert virtual_wb["entryCount"] == 82

        wb_detail = await client.get(
            f"/api/plugins/sandbox/{plugin_id}/worldbooks/by-name",
            params={"name": virtual_wb["name"], "characterId": char_id, "stoken": stoken},
        )
        assert wb_detail.status_code == 200
        wb_json = wb_detail.json()
        assert wb_json["totalMemoryEntries"] == 82
        names = [e["name"] for e in wb_json["entries"]]
        assert any(n.startswith("AM0000") for n in names)
        assert any(n.startswith("AM0001") for n in names)
        assert any(n.startswith("AM0080") for n in names)
        assert any("作者长期写作约定" in n for n in names)
        assert any("多维记忆表" in n for n in names)
        # 80 条编年史 + 1 总览 + 1 写作约定 + 1 多维表 = 83 词条
        assert len(wb_json["entries"]) == 83
        assert len(wb_json["stEntries"]) == 83
        # 确认虚拟编年史词条为 selective（constant=False），防止被插件按蓝灯全量常驻塞入引发双倍上下文膨胀
        am1 = next(e for e in wb_json["entries"] if e["name"].startswith("AM0001"))
        assert am1["strategy"]["type"] == "selective"
        st_am1 = next(v for v in wb_json["stEntries"].values() if v["comment"].startswith("AM0001"))
        assert st_am1["constant"] is False

        # 写只读虚拟世界书应温和返回 readOnly=True 且不报错
        wb_put = await client.put(
            f"/api/plugins/sandbox/{plugin_id}/worldbooks/by-name?stoken={stoken}",
            json={"name": virtual_wb["name"], "entries": []},
        )
        assert wb_put.status_code == 200
        assert wb_put.json()["readOnly"] is True

        # 3. ACU 表自动同步原生编年史虚拟表，且拒绝插件误改虚拟表
        acu_resp = await client.get(
            f"/api/plugins/sandbox/{plugin_id}/acu/tables?characterId={char_id}&stoken={stoken}"
        )
        assert acu_resp.status_code == 200
        acu_tables = acu_resp.json()["tables"]
        assert "sheet_moyu_chronicle" in acu_tables
        assert len(acu_tables["sheet_moyu_chronicle"]["content"]) == 81  # 表头 + 80 条
        assert "sheet_moyu_directives" in acu_tables
        assert len(acu_tables["sheet_moyu_directives"]["content"]) == 3  # 表头 + 2 条

        mut_resp = await client.post(
            f"/api/plugins/sandbox/{plugin_id}/acu/row?stoken={stoken}",
            json={
                "characterId": char_id,
                "op": "delete",
                "tableName": "墨屿剧情纪要编年史",
                "rowIndex": 1,
            },
        )
        assert mut_resp.status_code == 200
        assert mut_resp.json()["ok"] is False

        # 4. 原生 /memory-vault 端点返回全量 80 条纪要 + 2 条写作约定
        vault_resp = await client.get(
            f"/api/plugins/sandbox/{plugin_id}/memory-vault?characterId={char_id}&stoken={stoken}"
        )
        assert vault_resp.status_code == 200
        vdata = vault_resp.json()
        assert len(vdata["storyEntries"]) == 80
        assert len(vdata["writingDirectives"]) == 2

        # 5. generateRaw(includeHistory=True) 不再截断成最后 15 条，完整喂入 AM0001..AM0080
        with SessionLocal() as db:
            user = db.scalar(
                plugin_routes_module.select(User).where(User.id == plugin_routes_module.decode_plugin_sandbox_token(stoken, plugin_id))
            )
            req = plugin_routes_module.SandboxGenerateRawRequest(
                prompt="总结全部 80 条前情",
                characterId=char_id,
                includeHistory=True,
            )
            msgs = plugin_routes_module._normalize_sandbox_generate_messages(req, db, user)
            combined = "\n".join(m["content"] for m in msgs)
            assert "AM0001" in combined
            assert "AM0040" in combined
            assert "AM0080" in combined
            assert "有外人在场绝不暴露花店底细" in combined


@pytest.mark.asyncio
async def test_sandbox_second_llm_openai_proxy_models_and_streaming(monkeypatch):
    _, headers, _, _ = _seed_user_session_with_82_memories()
    zip_bytes = _make_zip_bytes(
        {
            "manifest.json": json.dumps(
                {"display_name": "Aphrodite 测试状态栏", "version": "0.5.0", "js": "index.js"},
                ensure_ascii=False,
            ),
            "index.js": "console.log('aphrodite ready');",
        }
    )

    captured_calls: list[dict] = []

    async def _fake_stream_llm_completion(
        *,
        messages,
        temperature=0.8,
        sampling=None,
        user=None,
        official_model=None,
        usage_out=None,
    ):
        captured_calls.append(
            {
                "model": getattr(user, "custom_llm_model", ""),
                "base_url": getattr(user, "custom_llm_base_url", ""),
                "messages": messages,
            }
        )
        if usage_out is not None:
            usage_out["prompt_tokens"] = 42
            usage_out["completion_tokens"] = 12
        yield "连接"
        yield "测试成功！"

    monkeypatch.setattr(plugin_routes_module, "stream_llm_completion", _fake_stream_llm_completion)

    transport = ASGITransport(app=app)
    async with AsyncClient(transport=transport, base_url="http://test") as client:
        up = await client.post(
            "/api/plugins/install-file",
            headers=headers,
            files={"file": ("aphrodite.zip", zip_bytes, "application/zip")},
        )
        assert up.status_code == 200
        plugin = up.json()["plugin"]
        plugin_id = plugin["id"]
        stoken = plugin["sandboxUrl"].split("stoken=")[1].split("&")[0]
        bearer_headers = {"Authorization": f"Bearer sk-moyu-sandbox-{stoken}"}

        # 1. GET /llm/v1/models 使用 Bearer sk-moyu-sandbox-<stoken> 鉴权并返回主模型 + 已保存模型库
        models_resp = await client.get(
            f"/api/plugins/sandbox/{plugin_id}/llm/v1/models",
            headers=bearer_headers,
        )
        assert models_resp.status_code == 200, models_resp.text
        m_json = models_resp.json()
        assert m_json["object"] == "list"
        model_ids = [m["id"] for m in m_json["data"]]
        assert "claude-sonnet-main" in model_ids
        assert "gpt-4o-mini-saved" in model_ids

        # 2. POST /llm/v1/chat/completions 非流式（精确路由到已保存的第二模型）
        chat_resp = await client.post(
            f"/api/plugins/sandbox/{plugin_id}/llm/v1/chat/completions",
            headers=bearer_headers,
            json={
                "model": "gpt-4o-mini-saved",
                "messages": [{"role": "user", "content": "测试第二模型连通性"}],
                "temperature": 0.7,
                "stream": False,
            },
        )
        assert chat_resp.status_code == 200, chat_resp.text
        c_json = chat_resp.json()
        assert c_json["object"] == "chat.completion"
        assert c_json["choices"][0]["message"]["content"] == "连接测试成功！"
        assert captured_calls[-1]["model"] == "gpt-4o-mini-saved"
        assert captured_calls[-1]["base_url"] == "https://saved.example.com/v1"

        # 3. POST /llm/v1/chat/completions 流式 SSE
        sse_resp = await client.post(
            f"/api/plugins/sandbox/{plugin_id}/llm/v1/chat/completions",
            headers=bearer_headers,
            json={
                "model": "claude-sonnet-main",
                "messages": [{"role": "user", "content": "流式测试"}],
                "stream": True,
            },
        )
        assert sse_resp.status_code == 200
        assert "text/event-stream" in sse_resp.headers.get("content-type", "")
        body = sse_resp.text
        assert "data: [DONE]" in body
        assert "测试成功" in body


@pytest.mark.asyncio
async def test_task_hall_proxy_filter_and_import_worldbook(monkeypatch):
    _, headers, char_id, sess_id = _seed_user_session_with_82_memories()

    mock_remote_tasks = [
        {
            "id": "task-r1",
            "title": "自带-基础露出类任务",
            "category": "露出类任务",
            "kind": "rule",
            "content": "<momo_rule>分阶段露出任务规则正文内容</momo_rule>",
        },
        {
            "id": "task-d1",
            "title": "深夜轰趴派对的共犯",
            "category": "陪玩类任务",
            "content": "[DETAIL_TASK_JSON]\n"
            + json.dumps(
                {
                    "深夜轰趴派对的共犯": {
                        "任务类型": "陪玩类任务",
                        "时长任务": False,
                        "任务地点": "霖州步行街_勿忘我酒店",
                        "基础任务目标": "完成派对指定互动目标",
                        "额外任务内容": {"支线A": {"完成状态": False}},
                    }
                },
                ensure_ascii=False,
            ),
        },
    ]

    class _FakeResp:
        status_code = 200

        async def __aenter__(self):
            return self

        async def __aexit__(self, exc_type, exc, tb):
            return False

        async def aiter_bytes(self):
            yield json.dumps({"tasks": mock_remote_tasks}, ensure_ascii=False).encode("utf-8")

        def json(self):
            return {"tasks": mock_remote_tasks}

    class _FakeClient:
        def __init__(self, *args, **kwargs):
            pass

        async def __aenter__(self):
            return self

        async def __aexit__(self, exc_type, exc, tb):
            return False

        async def get(self, url):
            return _FakeResp()

        def stream(self, method, url, **kwargs):
            return _FakeResp()

    # 清空缓存并注入 mock http 客户端
    extras_module._TASK_HALL_CACHE["tasks"] = []
    extras_module._TASK_HALL_CACHE["fetched_at"] = 0.0
    extras_module._TASK_HALL_CACHE["next_retry_mono"] = 0.0
    monkeypatch.setattr(extras_module.httpx, "AsyncClient", _FakeClient)

    transport = ASGITransport(app=app)
    async with AsyncClient(transport=transport, base_url="http://test") as client:
        # 1. 拉取任务大厅并验证双榜识别与 detailMeta 摘要解析
        all_resp = await client.get("/api/plugins/task-hall/tasks?kind=all", headers=headers)
        assert all_resp.status_code == 200, all_resp.text
        data = all_resp.json()
        assert data["ruleCount"] == 1
        assert data["detailCount"] == 1
        assert data["total"] == 2

        detail_resp = await client.get("/api/plugins/task-hall/tasks?kind=detail&q=派对", headers=headers)
        assert detail_resp.status_code == 200
        d_tasks = detail_resp.json()["tasks"]
        assert len(d_tasks) == 1
        assert d_tasks[0]["detailMeta"]["location"] == "霖州步行街_勿忘我酒店"
        assert d_tasks[0]["detailMeta"]["extraCount"] == 1

        # 2. 一键导入世界书并绑定到当前角色会话（重复导入自动更新不重复建条）
        imp1 = await client.post(
            "/api/plugins/task-hall/import-worldbook",
            headers=headers,
            json={
                "title": "自带-基础露出类任务",
                "category": "露出类任务",
                "content": "<momo_rule>V1</momo_rule>",
                "characterId": char_id,
            },
        )
        assert imp1.status_code == 200, imp1.text
        imp1_j = imp1.json()
        assert imp1_j["ok"] is True
        assert imp1_j["boundToSession"] is True
        assert imp1_j["entryCount"] == 1

        imp2 = await client.post(
            "/api/plugins/task-hall/import-worldbook",
            headers=headers,
            json={
                "title": "自带-基础露出类任务",
                "category": "露出类任务",
                "content": "<momo_rule>V2</momo_rule>",
                "characterId": char_id,
            },
        )
        assert imp2.status_code == 200
        assert imp2.json()["updatedExisting"] is True
        assert imp2.json()["entryCount"] == 1

        with SessionLocal() as db:
            sess = db.get(ChatSession, sess_id)
            bound = json.loads(sess.bound_worldbooks_json or "[]")
            assert any(b.get("worldbookId") == imp1_j["worldbookId"] and b.get("enabled") for b in bound)
            wb = db.get(WorldbookPackage, imp1_j["worldbookId"])
            entries = json.loads(wb.entries_json)
            assert entries[0]["content"] == "<momo_rule>V2</momo_rule>"

    # 3. 脱敏校验：上游错误文案中的密钥、Bearer 与中转 URL 绝不泄露
    sanitized = extras_module.sanitize_upstream_error_text(
        "upstream https://secret-relay.internal/v1/chat failed with Authorization: Bearer sk-1234567890abcdef12345 and key=AIzaSySecretKey123456789"
    )
    assert "sk-1234567890abcdef12345" not in sanitized
    assert "AIzaSySecretKey123456789" not in sanitized
    assert "secret-relay.internal" not in sanitized
