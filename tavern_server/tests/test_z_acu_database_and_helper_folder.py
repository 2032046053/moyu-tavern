"""墨屿酒馆 · 奶·数据库 II（ACU chatSheets v2 模板）、SQLite SQL 模式、8 大开关与酒馆助手多脚本包端到端测试。"""

from __future__ import annotations

import json
from pathlib import Path
import shutil
import subprocess
from unittest.mock import patch

from fastapi.testclient import TestClient
import pytest

from app.core.database import SessionLocal
from app.core.security import create_plugin_sandbox_token
from app.engine.acu_sheets import is_acu_chat_sheets_json, validate_acu_sheets_ddl
from app.engine.plugin_engine import (
    extract_tavern_helper_script_plugin,
    is_tavern_helper_script_json,
    parse_plugin_json_package,
)
from app.main import create_app
from app.models.entities import ChatMessageEntity, ChatSession, UserPlugin
from tests.test_z_memory_vault_agent_wb_and_plugin_compress import (
    _create_char_and_chat,
    _register_and_headers,
    _seed_chat_messages,
)


@pytest.fixture(scope="module")
def client():
    with TestClient(create_app()) as c:
        yield c


def _sample_aphrodite_like_template() -> dict:
    """贴合 Aphrodite 模板结构的多表 ACU chatSheets v2 样例（含世界表、事件表、脚本维护隐身派生表）。"""
    return {
        "mate": {
            "type": "chatSheets",
            "version": 2,
            "updateConfigUiSentinel": -1,
            "globalInjectionConfig": {
                "readableEntryPlacement": {"position": "before_character_definition", "depth": 2, "order": 99981}
            },
        },
        "sheet_shijie": {
            "uid": "sheet_shijie",
            "name": "世界",
            "orderNo": 0,
            "sourceData": {
                "note": "记录当前世界地点、时间与天气。",
                "initNode": "插入 row_id=1 的初始状态。",
                "updateNode": "每轮更新 cur_time 与地点。",
                "insertNode": "禁止。",
                "deleteNode": "禁止。",
                "ddl": (
                    "CREATE TABLE shijie (\n"
                    "  row_id INTEGER PRIMARY KEY CHECK(row_id = 1), -- 行号\n"
                    "  current_location TEXT NOT NULL, -- 当前详细地点\n"
                    "  cur_time TEXT NOT NULL CHECK(cur_time GLOB '[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9] [0-9][0-9]:[0-9][0-9]'), -- 当前时间\n"
                    "  weather TEXT NOT NULL -- 天气\n"
                    ");"
                ),
            },
            "content": [["row_id", "当前详细地点", "当前时间", "天气"]],
            "updateConfig": {"updateFrequency": -1, "contextDepth": -1, "batchSize": -1},
            "exportConfig": {"injectIntoWorldbook": True, "entryName": "世界"},
        },
        "sheet_paisheng": {
            "uid": "sheet_paisheng",
            "name": "派生",
            "orderNo": 1,
            "sourceData": {
                "note": "仅由酒馆助手脚本维护，LLM 禁止写入，且对正文隐身。",
                "initNode": "禁止。",
                "updateNode": "禁止。",
                "insertNode": "禁止。",
                "deleteNode": "禁止。",
                "ddl": (
                    "CREATE TABLE paisheng (\n"
                    "  row_id INTEGER PRIMARY KEY CHECK(row_id = 1), -- 行号\n"
                    "  baoshidu INTEGER NOT NULL DEFAULT 100 CHECK(baoshidu BETWEEN 0 AND 100), -- 饱食度\n"
                    "  yinshuidu INTEGER NOT NULL DEFAULT 100 CHECK(yinshuidu BETWEEN 0 AND 100), -- 饮水度\n"
                    "  jiesuan_shijian TEXT NOT NULL DEFAULT '' -- 结算时间\n"
                    ");"
                ),
            },
            "content": [["row_id", "饱食度", "饮水度", "结算时间"]],
            "updateConfig": {"updateFrequency": 0, "contextDepth": -1, "batchSize": -1},
            "exportConfig": {"injectIntoWorldbook": False, "entryName": "派生"},
        },
    }


def test_01_acu_template_import_presets_export_and_ddl_validation(client: TestClient):
    """验证奶·数据库 II（ACU chatSheets v2）模板导入、自动切 SQLite 模式、个人预设库与无损导出。"""
    headers, _ = _register_and_headers(client, "acuimp")
    _, chat_id = _create_char_and_chat(client, headers)
    tpl = _sample_aphrodite_like_template()
    assert is_acu_chat_sheets_json(tpl)

    imp_r = client.post(
        f"/api/chats/{chat_id}/memory-vault/sheets/import",
        headers=headers,
        json={"name": "Aphrodite测试模板", "template": tpl, "savePreset": True, "autoSwitchSqlite": True},
    )
    assert imp_r.status_code == 200, imp_r.text
    body = imp_r.json()
    assert body["storageEngine"] == "sqlite"
    assert body["ddlStatus"]["ready"] is True
    assert body["ddlStatus"]["validDdlTables"] == 2
    assert body["ddlStatus"]["scriptManagedTables"] == 1
    assert body["ddlStatus"]["hiddenTables"] == 1
    preset_id = body["presetId"]
    assert preset_id

    # 个人模板预设库可查
    list_r = client.get("/api/memory/templates", headers=headers)
    assert list_r.status_code == 200
    assert any(p["id"] == preset_id and p["name"] == "Aphrodite测试模板" for p in list_r.json()["presets"])

    # 仪表盘概览应反映 SQLite 就绪、2 张表、无 Error 日志
    vault = client.get(f"/api/chats/{chat_id}/memory-vault", headers=headers).json()
    assert vault["dashboard"]["sqlMode"]["ready"] is True
    assert vault["dashboard"]["runtimeLogs"]["badge"] == "无报错"
    assert len(vault["acuSheetsSummary"]) == 2

    # 导出标准 ACU v2 JSON 与导入同构
    exp_r = client.get(f"/api/chats/{chat_id}/memory-vault/sheets/export", headers=headers)
    assert exp_r.status_code == 200
    exported = exp_r.json()["sheets"]
    assert exported["mate"]["type"] == "chatSheets"
    assert "sheet_shijie" in exported and "sheet_paisheng" in exported

    # 新建会话可一键套用个人预设
    _, chat_id_2 = _create_char_and_chat(client, headers)
    apply_r = client.post(
        f"/api/chats/{chat_id_2}/memory-vault/sheets/apply-preset",
        headers=headers,
        json={"presetId": preset_id},
    )
    assert apply_r.status_code == 200
    assert apply_r.json()["templateName"] == "Aphrodite测试模板"

    # 删除个人预设
    del_r = client.delete(f"/api/memory/templates/{preset_id}", headers=headers)
    assert del_r.status_code == 200


def test_02_sqlite_sql_fill_writer_separation_self_heal_and_console(client: TestClient):
    """验证 SQL 模式填表、写者分离硬拦截（LLM 禁止改派生表）、CHECK 约束自愈重试与 SQL 控制台。"""
    headers, _ = _register_and_headers(client, "acusql")
    _, chat_id = _create_char_and_chat(client, headers)
    _seed_chat_messages(chat_id, [("user", "我们清晨九点来到樱花庭院。"), ("assistant", "微风拂过樱花庭院，天气晴朗。")])
    client.post(
        f"/api/chats/{chat_id}/memory-vault/sheets/import",
        headers=headers,
        json={"name": "SQL测试", "template": _sample_aphrodite_like_template(), "savePreset": False},
    )
    client.patch(
        "/api/auth/llm-config",
        headers=headers,
        json={"baseUrl": "https://mock.local/v1", "apiKey": "sk-test-sql", "model": "mock-sql"},
    )

    # 第 1 次 LLM 输出：故意包含非法时间格式触发 CHECK 报错 + 试图写脚本维护表 paisheng 触发写者分离拦截
    # 第 2 次 LLM 自愈重试：输出合规 SQL
    call_count = {"n": 0}

    async def _fake_aux(**_kw):
        call_count["n"] += 1
        if call_count["n"] == 1:
            return (
                "```sql\n"
                "INSERT INTO shijie (row_id, current_location, cur_time, weather) VALUES (1, '樱花庭院', 'BAD-TIME', '晴');\n"
                "INSERT INTO paisheng (row_id, baoshidu, yinshuidu, jiesuan_shijian) VALUES (1, 80, 80, '2026-04-01 09:00');\n"
                "```",
                {},
            )
        return (
            "```sql\n"
            "INSERT INTO shijie (row_id, current_location, cur_time, weather) VALUES (1, '樱花庭院', '2026-04-01 09:00', '晴');\n"
            "```",
            {},
        )

    with patch("app.services.memory_service.run_aux_llm_completion", side_effect=_fake_aux):
        fill_r = client.post(
            f"/api/chats/{chat_id}/memory-vault/sheets/sql-fill",
            headers=headers,
            json={"initOnly": True, "ignoreFrequency": True},
        )
    assert fill_r.status_code == 200, fill_r.text
    f_body = fill_r.json()
    assert call_count["n"] == 2, "遇到 CHECK/写者分离失败应自动带报错自愈重试一次"
    assert f_body["ok"] is True
    assert "世界" in f_body["changedTables"]
    assert "派生" not in f_body["changedTables"]

    # SQL 调试控制台：只读 SELECT 与受控 UPDATE
    q_r = client.post(
        f"/api/chats/{chat_id}/memory-vault/sql",
        headers=headers,
        json={"sql": "SELECT current_location, cur_time, weather FROM shijie;", "allowWrite": False},
    )
    assert q_r.status_code == 200
    assert q_r.json()["selectResults"][0]["rows"] == [["樱花庭院", "2026-04-01 09:00", "晴"]]

    # 安全拦截：禁止 DROP / PRAGMA / ATTACH
    bad_r = client.post(
        f"/api/chats/{chat_id}/memory-vault/sql",
        headers=headers,
        json={"sql": "DROP TABLE shijie;", "allowWrite": True},
    )
    assert bad_r.status_code == 200
    assert bad_r.json()["failed"] == 1
    assert "安全拦截" in bad_r.json()["errors"][0]

    # 单行 CRUD 接口应校验 CHECK 约束
    bad_row = client.post(
        f"/api/chats/{chat_id}/memory-vault/sheets/sheet_paisheng/rows",
        headers=headers,
        json={"op": "insert", "data": {"饱食度": 999, "饮水度": 90, "结算时间": "2026-04-01 09:00"}},
    )
    assert bad_row.status_code == 400
    assert "CHECK" in bad_row.text


def test_03_helper_folder_package_and_auto_card_updater_sandbox_bridge(client: TestClient, tmp_path):
    """验证酒馆助手 folder 多脚本包（计算+状态栏）完整提取、AutoCardUpdaterAPI 沙盒读写与隐身表防剧透。"""
    headers, user_id = _register_and_headers(client, "acubridge")
    cid, chat_id = _create_char_and_chat(client, headers)
    client.post(
        f"/api/chats/{chat_id}/memory-vault/sheets/import",
        headers=headers,
        json={"name": "Aphrodite桥接", "template": _sample_aphrodite_like_template(), "savePreset": False},
    )

    folder_pkg = {
        "type": "folder",
        "enabled": True,
        "name": "Aphrodite双脚本测试",
        "id": "folder_aph_01",
        "scripts": [
            {
                "type": "script",
                "enabled": True,
                "name": "角色监控·计算",
                "id": "sc_calc",
                "content": "const T = { a: 1 }; window.initializeGlobal('角色监控', { getSnapshot: () => T });",
                "button": {"enabled": False, "buttons": []},
            },
            {
                "type": "script",
                "enabled": True,
                "name": "角色监控·状态栏",
                "id": "sc_ui",
                "content": "const T = { b: 2 }; window.waitGlobalInitialized('角色监控').then(() => console.log(T));",
                "button": {"enabled": True, "buttons": [{"name": "状态栏", "visible": True}]},
            },
        ],
    }
    assert is_tavern_helper_script_json(folder_pkg)
    extracted = extract_tavern_helper_script_plugin(folder_pkg, tmp_path / "aph_plg", filename="Aphrodite_脚本包.json")
    assert extracted["name"] == "Aphrodite双脚本测试"
    assert extracted["files"] == ["manifest.json", "index.js", "script_0.js", "script_1.js"]
    assert extracted["manifest"]["scriptKind"] == "tavern_helper_folder"
    assert any(b["name"] == "状态栏" for b in extracted["manifest"]["scriptButtons"])

    # 误将数据库模板 JSON 上传给插件解析器时，给出清晰中文引导
    with pytest.raises(ValueError, match="奶·数据库"):
        parse_plugin_json_package(
            json.dumps(_sample_aphrodite_like_template(), ensure_ascii=False).encode("utf-8"),
            filename="Aphrodite_数据库模版.json",
        )

    # 通过插件上传接口真实安装该双脚本包
    up_r = client.post(
        "/api/plugins/install-file",
        headers=headers,
        files={
            "file": (
                "Aphrodite_酒馆助手脚本包.json",
                json.dumps(folder_pkg, ensure_ascii=False).encode("utf-8"),
                "application/json",
            )
        },
    )
    assert up_r.status_code == 200, up_r.text
    pid = up_r.json()["plugin"]["id"]
    stoken = create_plugin_sandbox_token(user_id=user_id, plugin_id=pid)

    # 1) 沙盒状态应直接预装 acuTables
    st_r = client.get(f"/api/plugins/sandbox/{pid}/state?characterId={cid}&stoken={stoken}")
    assert st_r.status_code == 200
    assert "sheet_paisheng" in st_r.json()["acuTables"]

    # 2) 沙盒脚本调用 AutoCardUpdaterAPI.insertRow / updateRow 写世界表和隐身派生表
    ins_w = client.post(
        f"/api/plugins/sandbox/{pid}/acu/row?stoken={stoken}",
        json={
            "characterId": cid,
            "op": "insert",
            "tableName": "世界",
            "data": {"当前详细地点": "月光温泉", "当前时间": "2026-04-02 20:30", "天气": "微风"},
        },
    )
    assert ins_w.status_code == 200 and ins_w.json()["ok"] is True

    ins_p = client.post(
        f"/api/plugins/sandbox/{pid}/acu/row?stoken={stoken}",
        json={
            "characterId": cid,
            "op": "insert",
            "tableName": "派生",
            "data": {"饱食度": 86, "饮水度": 72, "结算时间": "2026-04-02 20:30"},
        },
    )
    assert ins_p.status_code == 200 and ins_p.json()["ok"] is True and ins_p.json()["rowIndex"] == 1

    # 3) 主聊天准备 Prompt：世界表可见、派生表（injectIntoWorldbook=False）绝不泄漏；关闭 masterEnabled 总开关后全部暂停注入
    client.put(
        f"/api/chats/{chat_id}/memory-vault/config",
        headers=headers,
        json={"isolationTag": "Aphrodite", "plotAdvancePrompt": "保持细腻的节奏推进"},
    )
    prep1 = client.post(
        f"/api/chats/{chat_id}/messages/prepare",
        headers=headers,
        json={"content": "现在感觉怎么样？", "localModel": "gpt-4o", "localContextLimit": 16384},
    )
    assert prep1.status_code == 200, prep1.text
    joined1 = "\n".join(m["content"] for m in prep1.json()["promptMessages"])
    assert "[ACU-Aphrodite]" in joined1
    assert "月光温泉" in joined1
    assert "保持细腻的节奏推进" in joined1
    assert "饱食度" not in joined1, "injectIntoWorldbook=False 的隐身派生表不得泄漏进正文上下文"

    # 关闭总开关 masterEnabled=False -> 全部数据库注入暂停
    client.put(
        f"/api/chats/{chat_id}/memory-vault/config",
        headers=headers,
        json={"masterEnabled": False},
    )
    prep2 = client.post(
        f"/api/chats/{chat_id}/messages/prepare",
        headers=headers,
        json={"content": "再看一次", "localModel": "gpt-4o", "localContextLimit": 16384},
    )
    assert prep2.status_code == 200
    joined2 = "\n".join(m["content"] for m in prep2.json()["promptMessages"])
    assert "月光温泉" not in joined2
    assert "保持细腻的节奏推进" not in joined2


def test_04_real_user_aphrodite_files_if_present(client: TestClient, tmp_path):
    """若本机存在用户提供的真实 Aphrodite 模板与双脚本包文件，执行端到端真机验收（CI 不存在则跳过）。"""
    tpl_path = Path(r"c:\Users\Mayn\Documents\Tencent Files\3373947587\FileRecv\女性身体状态Beta_0_5\Aphrodite_数据库模版_Beta_0_5.json")
    pkg_path = Path(r"c:\Users\Mayn\Documents\Tencent Files\3373947587\FileRecv\女性身体状态Beta_0_5\Aphrodite_酒馆助手脚本包_Beta_0_5.json")
    if not (tpl_path.is_file() and pkg_path.is_file()):
        pytest.skip("本机测试样例文件不存在（CI 环境跳过）")

    headers, user_id = _register_and_headers(client, "realaph")
    cid, chat_id = _create_char_and_chat(client, headers)

    raw_tpl = json.loads(tpl_path.read_text(encoding="utf-8"))
    imp = client.post(
        f"/api/chats/{chat_id}/memory-vault/sheets/import",
        headers=headers,
        json={"name": "Aphrodite_Beta_0_5", "template": raw_tpl, "savePreset": True, "autoSwitchSqlite": True},
    )
    assert imp.status_code == 200, imp.text
    ddl_st = imp.json()["ddlStatus"]
    assert ddl_st["ready"] is True
    assert ddl_st["totalTables"] == 24
    assert ddl_st["validDdlTables"] == 24

    up = client.post(
        "/api/plugins/install-file",
        headers=headers,
        files={"file": (pkg_path.name, pkg_path.read_bytes(), "application/json")},
    )
    assert up.status_code == 200, up.text
    plg = up.json()["plugin"]
    assert plg["name"] == "Aphrodite"
    pid = plg["id"]
    stoken = create_plugin_sandbox_token(user_id=user_id, plugin_id=pid)

    # 验证沙盒可拉取完整 24 张表并写入「派生」表
    tbls_r = client.get(f"/api/plugins/sandbox/{pid}/acu/tables?characterId={cid}&stoken={stoken}")
    assert tbls_r.status_code == 200
    assert len([k for k in tbls_r.json()["tables"] if k.startswith("sheet_")]) == 24

    mut_r = client.post(
        f"/api/plugins/sandbox/{pid}/acu/row?stoken={stoken}",
        json={
            "characterId": cid,
            "op": "insert",
            "tableName": "派生",
            "data": {
                "饱食度": 96,
                "饮水度": 94,
                "精力值": 92,
                "小便": 12,
                "大便": 6,
                "结算时间": "2026-04-01 09:30",
                "衰减水位": "2026-04-01 09:30",
            },
        },
    )
    assert mut_r.status_code == 200 and mut_r.json()["ok"] is True

    # 验证沙盒提供的 index.js / script_0.js / script_1.js 全都能经 HTTP 拉取且 Node V8 零报错
    node_bin = shutil.which("node")
    slug = plg["slug"]
    for fname in ("index.js", "script_0.js", "script_1.js"):
        sr = client.get(f"/api/plugins/sandbox/{pid}/scripts/extensions/third-party/{slug}/{fname}?stoken={stoken}")
        assert sr.status_code == 200, f"{fname} HTTP {sr.status_code}"
        if node_bin:
            fp = tmp_path / f"real_{fname}.mjs"
            fp.write_text(sr.text, encoding="utf-8")
            proc = subprocess.run([node_bin, "--check", str(fp)], capture_output=True, text=True)
            assert proc.returncode == 0, f"{fname} V8 syntax error:\n{proc.stderr}"


def test_05_aux_embedding_rerank_draft_test_and_no_502(client: TestClient):
    """验证向量/重排与辅助模型连通测试：支持未保存草稿、无需先开开关、自动补齐 /v1/embeddings、上游报错绝不抛 HTTP 502。"""
    import httpx
    from app.services.memory_service import resolve_embedding_endpoint_url, resolve_rerank_endpoint_url

    assert resolve_embedding_endpoint_url("https://api.siliconflow.cn") == "https://api.siliconflow.cn/v1/embeddings"
    assert resolve_embedding_endpoint_url("https://api.siliconflow.cn/v1") == "https://api.siliconflow.cn/v1/embeddings"
    assert resolve_embedding_endpoint_url("https://api.siliconflow.cn/v1/embeddings") == "https://api.siliconflow.cn/v1/embeddings"
    assert resolve_rerank_endpoint_url("https://api.siliconflow.cn") == "https://api.siliconflow.cn/v1/rerank"
    assert resolve_rerank_endpoint_url("https://api.siliconflow.cn/v1/") == "https://api.siliconflow.cn/v1/rerank"

    headers, _ = _register_and_headers(client, "auxtest")

    # 1) 未保存、未开启 enabled 开关，直接传草稿 override 测试 Embedding 成功
    class _FakeResp:
        def __init__(self, status_code: int, payload=None, text: str = ""):
            self.status_code = status_code
            self._payload = payload
            self.text = text

        def json(self):
            if self._payload is None:
                raise ValueError("not json")
            return self._payload

    captured_urls = []

    async def _fake_post_ok(self, url, **_kw):
        captured_urls.append(url)
        if url.endswith("/embeddings"):
            return _FakeResp(200, {"data": [{"index": 0, "embedding": [0.1, 0.2, 0.3, 0.4]}]})
        return _FakeResp(200, {"results": [{"index": 0, "relevance_score": 0.96}]})

    with patch.object(httpx.AsyncClient, "post", _fake_post_ok):
        r_emb = client.post(
            "/api/memory/aux-config/test",
            headers=headers,
            json={
                "target": "embedding",
                "override": {
                    "embedding": {
                        "enabled": False,
                        "baseUrl": "https://api.siliconflow.cn",
                        "apiKey": "sk-draft-emb",
                        "model": "Qwen/Qwen3-Embedding-8B",
                    }
                },
            },
        )
        assert r_emb.status_code == 200
        assert r_emb.json()["ok"] is True
        assert r_emb.json()["dimensions"] == 4
        assert captured_urls[-1] == "https://api.siliconflow.cn/v1/embeddings"

        r_rr = client.post(
            "/api/memory/aux-config/test",
            headers=headers,
            json={
                "target": "rerank",
                "override": {
                    "rerank": {
                        "enabled": False,
                        "baseUrl": "https://api.siliconflow.cn/v1",
                        "apiKey": "sk-draft-rr",
                        "model": "Qwen/Qwen3-Reranker-8B",
                    }
                },
            },
        )
        assert r_rr.status_code == 200
        assert r_rr.json()["ok"] is True
        assert captured_urls[-1] == "https://api.siliconflow.cn/v1/rerank"

    # 2) 上游中转站返回 502 Cloudflare HTML 或 401 -> 后端必须返 HTTP 200 + ok=False + 清晰中文原因，绝不返 502
    async def _fake_post_cf502(self, url, **_kw):
        return _FakeResp(502, None, text="<html><title>502 Bad Gateway | Cloudflare</title></html>")

    with patch.object(httpx.AsyncClient, "post", _fake_post_cf502):
        r_fail = client.post(
            "/api/memory/aux-config/test",
            headers=headers,
            json={
                "target": "embedding",
                "override": {
                    "embedding": {
                        "enabled": True,
                        "baseUrl": "https://proxy.example.com/v1/embeddings",
                        "apiKey": "sk-bad",
                        "model": "text-embedding-3-small",
                    }
                },
            },
        )
    assert r_fail.status_code == 200
    assert r_fail.json()["ok"] is False
    assert "上游返回 HTTP 502" in r_fail.json()["message"]
    assert "cloudflare" not in r_fail.json()["message"].lower()

    # 3) 辅助 LLM 测试遇到上游异常同样返 HTTP 200 + ok=False，绝不抛 502
    async def _boom(**_kw):
        raise RuntimeError("Cloudflare 502 Bad Gateway from upstream proxy")

    with patch("app.api.memory_routes.run_aux_llm_completion", side_effect=_boom):
        r_llm = client.post(
            "/api/memory/aux-config/test",
            headers=headers,
            json={
                "target": "extract",
                "override": {
                    "extractModel": {
                        "channelMode": "custom",
                        "baseUrl": "https://proxy.example.com/v1",
                        "apiKey": "sk-aux",
                        "model": "gpt-4o-mini",
                    }
                },
            },
        )
    assert r_llm.status_code == 200
    assert r_llm.json()["ok"] is False
    assert "调用失败" in r_llm.json()["message"]

