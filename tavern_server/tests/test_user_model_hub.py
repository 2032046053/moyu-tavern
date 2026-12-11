"""墨屿酒馆 · 个人模型与语音接口中心（多选勾选保存 / 独立启用关闭 / 删除 / 多 Key 混存切换）测试。"""

from __future__ import annotations

import os
from pathlib import Path
import tempfile
import uuid

if "DATABASE_URL" not in os.environ:
    _tmp_dir = tempfile.mkdtemp(prefix="moyu_tavern_model_hub_test_")
    os.environ["DATABASE_URL"] = f"sqlite:///{(Path(_tmp_dir) / 'test.db').as_posix()}"
    os.environ["UPLOAD_DIR"] = str(Path(_tmp_dir) / "uploads")
    os.environ["JWT_SECRET"] = "moyu-unit-test-only-signing-secret-2026"

import httpx  # noqa: E402
import pytest  # noqa: E402

from app.api import tts_routes  # noqa: E402
from app.core.database import Base, SessionLocal, engine, run_lightweight_migrations  # noqa: E402
from app.main import app  # noqa: E402
from app.models.entities import SiteSetting, User  # noqa: E402
from app.services.llm_client import resolve_llm_credentials  # noqa: E402
from app.services.seed_data import seed_defaults_if_empty  # noqa: E402


@pytest.fixture(scope="module", autouse=True)
def _ensure_db():
    Base.metadata.create_all(bind=engine)
    run_lightweight_migrations()
    db = SessionLocal()
    try:
        seed_defaults_if_empty(db)
    finally:
        db.close()


async def _register_test_user(client: httpx.AsyncClient) -> tuple[str, dict[str, str]]:
    nonce = uuid.uuid4().hex[:10]
    email = f"hub_{nonce}@example.com"
    resp = await client.post(
        "/api/auth/register",
        json={
            "nickname": f"模型旅人{nonce[:4]}",
            "email": email,
            "password": "password123",
        },
    )
    assert resp.status_code == 200, resp.text
    data = resp.json()
    return data["user"]["id"], {"Authorization": f"Bearer {data['accessToken']}"}


@pytest.mark.asyncio
async def test_saved_llm_models_batch_toggle_multi_key_and_delete():
    transport = httpx.ASGITransport(app=app)
    async with httpx.AsyncClient(transport=transport, base_url="http://test") as client:
        user_id, headers = await _register_test_user(client)

        # 1. 同一个 Key 下勾选 3 个喜欢的对话模型批量保存（默认全部启用）
        batch1 = await client.post(
            "/api/auth/llm-models/batch",
            headers=headers,
            json={
                "baseUrl": "https://api.deepseek.com/v1",
                "apiKey": "sk-deepseek-key-11112222",
                "models": [
                    {"id": "deepseek-chat", "contextTokens": 131072},
                    {"id": "deepseek-reasoner", "contextTokens": 131072},
                    {"id": "deepseek-v3-pro", "contextTokens": 262144},
                ],
                "activateFirst": True,
            },
        )
        assert batch1.status_code == 200, batch1.text
        b1 = batch1.json()
        assert b1["addedCount"] == 3
        user1 = b1["user"]
        saved1 = user1["savedLlmModels"]
        assert len(saved1) == 3
        assert all(item["enabled"] is True for item in saved1)
        assert user1["customLlmModel"] == "deepseek-chat"
        assert user1["availableLlmModels"] == [
            "deepseek-chat",
            "deepseek-reasoner",
            "deepseek-v3-pro",
        ]
        # 返回结果绝不泄露完整明文 Key
        assert all("sk-deepseek-key-11112222" not in str(item) for item in saved1)
        assert saved1[0]["apiKeyMasked"] == "sk-d…2222"

        id_chat = saved1[0]["id"]
        id_reasoner = saved1[1]["id"]
        id_pro = saved1[2]["id"]

        # 2. 单独关闭第 2 个模型（deepseek-reasoner）-> 从可用清单隐藏，但记录保留且 enabled=False
        off_res = await client.patch(
            f"/api/auth/llm-models/{id_reasoner}",
            headers=headers,
            json={"enabled": False},
        )
        assert off_res.status_code == 200, off_res.text
        u_off = off_res.json()["user"]
        assert u_off["availableLlmModels"] == ["deepseek-chat", "deepseek-v3-pro"]
        target_reasoner = next(x for x in u_off["savedLlmModels"] if x["id"] == id_reasoner)
        assert target_reasoner["enabled"] is False
        assert target_reasoner["isActive"] is False

        # 3. 追加第 2 套完全不同的 Key + Base URL 下的 1 个模型，并验证多 Key 混存切换生效
        batch2 = await client.post(
            "/api/auth/llm-models/batch",
            headers=headers,
            json={
                "baseUrl": "https://relay.example.com/v1",
                "apiKey": "sk-relay-second-99998888",
                "models": [
                    {"id": "claude-sonnet-4-5", "contextTokens": 200000},
                ],
                "activateFirst": False,
            },
        )
        assert batch2.status_code == 200, batch2.text
        u_b2 = batch2.json()["user"]
        assert len(u_b2["savedLlmModels"]) == 4
        claude_item = next(
            x for x in u_b2["savedLlmModels"] if x["model"] == "claude-sonnet-4-5"
        )
        id_claude = claude_item["id"]

        # 一键激活第 2 套 Key 的 claude-sonnet-4-5，验证底层 User.custom_llm_* 切换为第 2 套 Key
        act_res = await client.patch(
            f"/api/auth/llm-models/{id_claude}",
            headers=headers,
            json={"activate": True},
        )
        assert act_res.status_code == 200, act_res.text
        u_act = act_res.json()["user"]
        assert u_act["customLlmModel"] == "claude-sonnet-4-5"
        assert u_act["customLlmBaseUrl"] == "https://relay.example.com/v1"
        db = SessionLocal()
        try:
            db_user = db.get(User, user_id)
            assert db_user is not None
            assert db_user.custom_llm_api_key == "sk-relay-second-99998888"
            assert db_user.custom_llm_base_url == "https://relay.example.com/v1"
            assert db_user.custom_llm_model == "claude-sonnet-4-5"
        finally:
            db.close()

        # 4. 删除当前激活的 claude-sonnet-4-5 -> 自动顺延回到已启用的 deepseek-chat 并恢复对应 Key
        del_res = await client.delete(
            f"/api/auth/llm-models/{id_claude}",
            headers=headers,
        )
        assert del_res.status_code == 200, del_res.text
        u_del = del_res.json()["user"]
        assert len(u_del["savedLlmModels"]) == 3
        assert u_del["customLlmModel"] == "deepseek-chat"
        db = SessionLocal()
        try:
            db_user = db.get(User, user_id)
            assert db_user is not None
            assert db_user.custom_llm_api_key == "sk-deepseek-key-11112222"
        finally:
            db.close()

        # 4.5 个人 Key 失效时一键切回全局保存兜底模型 -> 保留所有个人模型且底层回退站长全局配置
        use_global = await client.post(
            "/api/auth/llm-models/use-global",
            headers=headers,
        )
        assert use_global.status_code == 200, use_global.text
        u_global = use_global.json()["user"]
        assert u_global["globalDefaultLlm"]["isActive"] is True
        assert u_global["activeSavedLlmId"] == ""
        assert u_global["customLlmModel"] == ""
        assert u_global["customLlmBaseUrl"] == ""
        # 个人保存的模型一条不少，原有启用状态完整保留
        assert len(u_global["savedLlmModels"]) == 3
        assert u_global["availableLlmModels"] == ["deepseek-chat", "deepseek-v3-pro"]
        db = SessionLocal()
        try:
            db_user = db.get(User, user_id)
            assert db_user is not None
            g_url, g_key, g_model = resolve_llm_credentials(db_user)
            assert g_model == u_global["globalDefaultLlm"]["model"]
            assert g_url != "https://api.deepseek.com/v1" or db_user.custom_llm_base_url == ""
            assert db_user.custom_llm_api_key == ""
        finally:
            db.close()

        # 随时可以一键切回个人模型
        back_personal = await client.patch(
            f"/api/auth/llm-models/{id_chat}",
            headers=headers,
            json={"activate": True},
        )
        assert back_personal.status_code == 200, back_personal.text
        assert back_personal.json()["user"]["globalDefaultLlm"]["isActive"] is False
        assert back_personal.json()["user"]["customLlmModel"] == "deepseek-chat"

        # 5. 将剩余启用的两条全部关闭 -> 清空激活模型并自动回退全局兜底，避免误发请求
        for mid in (id_chat, id_pro):
            r = await client.patch(
                f"/api/auth/llm-models/{mid}",
                headers=headers,
                json={"enabled": False},
            )
            assert r.status_code == 200, r.text
        me = (await client.get("/api/auth/me", headers=headers)).json()["user"]
        assert me["availableLlmModels"] == []
        assert me["customLlmModel"] == ""
        assert me["customLlmBaseUrl"] == ""
        assert me["activeSavedLlmId"] == ""
        assert me["globalDefaultLlm"]["isActive"] is True


@pytest.mark.asyncio
async def test_saved_tts_models_query_batch_toggle_and_fallback(monkeypatch):
    # 清理官方站点 TTS 配置以确保全关回退测试稳定指向 edge，结束后恢复
    db = SessionLocal()
    prev_val = None
    had_prev = False
    try:
        row = db.query(SiteSetting).filter(SiteSetting.key == "official_tts_config").first()
        if row is not None:
            had_prev = True
            prev_val = row.value
            db.delete(row)
            db.commit()
    finally:
        db.close()

    async def fake_query_upstream(base_url: str, api_key: str, require_non_empty: bool = False):
        return {
            "baseUrl": base_url.rstrip("/"),
            "models": [
                {"id": "gpt-4o"},
                {"id": "gpt-4o-mini-tts"},
                {"id": "tts-1-hd"},
            ],
        }

    monkeypatch.setattr(tts_routes, "query_upstream_models", fake_query_upstream)

    try:
        transport = httpx.ASGITransport(app=app)
        async with httpx.AsyncClient(transport=transport, base_url="http://test") as client:
            _, headers = await _register_test_user(client)

            # 1. 查询上游配音模型：TTS 模型应标为 recommended=True 且自动置顶
            q_res = await client.post(
                "/api/tts/user-models/query",
                headers=headers,
                json={
                    "provider": "openai",
                    "baseUrl": "https://tts-relay.example.com/v1",
                    "apiKey": "sk-tts-secret-55556666",
                },
            )
            assert q_res.status_code == 200, q_res.text
            q_models = q_res.json()["models"]
            assert q_models[0]["recommended"] is True
            assert q_models[0]["id"] in ("gpt-4o-mini-tts", "tts-1-hd")

            # 2. 勾选保存其中 2 个配音模型 -> 默认全部启用，第 1 个立即成为生效配音引擎
            b_res = await client.post(
                "/api/tts/user-models/batch",
                headers=headers,
                json={
                    "provider": "openai",
                    "baseUrl": "https://tts-relay.example.com/v1",
                    "apiKey": "sk-tts-secret-55556666",
                    "defaultVoice": "nova",
                    "fallbackToEdge": True,
                    "models": [
                        {"id": "gpt-4o-mini-tts", "label": "GPT-4o Mini TTS"},
                        {"id": "tts-1-hd", "label": "TTS-1 HD"},
                    ],
                    "activateFirst": True,
                },
            )
            assert b_res.status_code == 200, b_res.text
            b_data = b_res.json()
            assert b_data["addedCount"] == 2
            assert b_data["activeProvider"] == "openai"
            assert b_data["activeModel"] == "gpt-4o-mini-tts"
            assert b_data["configSource"] == "user_custom"
            saved_tts = b_data["savedTtsModels"]
            assert len(saved_tts) == 2
            assert all(x["enabled"] is True for x in saved_tts)
            assert saved_tts[0]["isActive"] is True
            assert saved_tts[0]["apiKeyMasked"] == "sk-t…6666"

            id_first = saved_tts[0]["id"]
            id_second = saved_tts[1]["id"]

            # 3. 激活第 2 个配音模型
            act = await client.patch(
                f"/api/tts/user-models/{id_second}",
                headers=headers,
                json={"activate": True},
            )
            assert act.status_code == 200, act.text
            assert act.json()["activeModel"] == "tts-1-hd"
            # 免费的微软神经语音始终在 builtinTtsModels 中永久显示
            builtins_now = act.json()["builtinTtsModels"]
            assert any(b["id"] == "__edge_free__" for b in builtins_now)

            # 3.5 个人配音 Key 失效时，无需关闭或删除个人模型，一键切回免费微软神经语音兜底
            use_edge = await client.post(
                "/api/tts/user-models/use-builtin",
                headers=headers,
                json={"target": "edge"},
            )
            assert use_edge.status_code == 200, use_edge.text
            edge_data = use_edge.json()
            assert edge_data["activeProvider"] == "edge"
            assert edge_data["activeTtsModelId"] == "__edge_free__"
            assert len(edge_data["savedTtsModels"]) == 2
            assert all(x["enabled"] is True for x in edge_data["savedTtsModels"])
            assert all(x["isActive"] is False for x in edge_data["savedTtsModels"])
            assert next(b for b in edge_data["builtinTtsModels"] if b["id"] == "__edge_free__")["isActive"] is True

            # 4. 全部关闭 -> 自动回退免费微软神经语音（edge），但两条模型记录仍保留方便重新打开
            for tid in (id_first, id_second):
                r = await client.patch(
                    f"/api/tts/user-models/{tid}",
                    headers=headers,
                    json={"enabled": False},
                )
                assert r.status_code == 200, r.text
            presets = (await client.get("/api/tts/presets", headers=headers)).json()
            assert presets["activeProvider"] == "edge"
            assert presets["configSource"] in ("official", "edge_free")
            assert len(presets["savedTtsModels"]) == 2
            assert all(x["enabled"] is False for x in presets["savedTtsModels"])

            # 5. 删除第 1 个配音模型 -> 仅剩第 2 个
            d_res = await client.delete(
                f"/api/tts/user-models/{id_first}",
                headers=headers,
            )
            assert d_res.status_code == 200, d_res.text
            assert len(d_res.json()["savedTtsModels"]) == 1
            assert d_res.json()["savedTtsModels"][0]["id"] == id_second
    finally:
        if had_prev and prev_val is not None:
            db = SessionLocal()
            try:
                db.add(SiteSetting(key="official_tts_config", value=prev_val))
                db.commit()
            finally:
                db.close()


@pytest.mark.asyncio
async def test_admin_system_llm_multi_model_query_save_and_user_switch(monkeypatch):
    from pathlib import Path
    from app.api import admin_routes
    from app.core.config import get_settings
    from app.models.entities import User

    s = get_settings()
    orig_base = s.llm_base_url
    orig_key = s.llm_api_key
    orig_model = s.llm_model
    orig_models = s.llm_models
    env_path = Path(admin_routes.__file__).resolve().parent.parent.parent / ".env"
    had_env = env_path.is_file()
    orig_env_text = env_path.read_text(encoding="utf-8") if had_env else None

    async def fake_admin_query(base_url: str, api_key: str):
        assert api_key == "sk-admin-global-9999"
        return {
            "baseUrl": base_url.rstrip("/"),
            "models": [
                {"id": "deepseek-v4-flash", "contextTokens": 131072},
                {"id": "claude-sonnet-4", "contextTokens": 200000},
                {"id": "gemini-2.5-pro", "contextTokens": 1000000},
            ],
        }

    monkeypatch.setattr(admin_routes, "query_upstream_models", fake_admin_query)

    try:
        transport = httpx.ASGITransport(app=app)
        async with httpx.AsyncClient(transport=transport, base_url="http://test") as client:
            admin_id, admin_headers = await _register_test_user(client)
            db = SessionLocal()
            try:
                u = db.get(User, admin_id)
                u.is_admin = True
                db.commit()
            finally:
                db.close()

            # 1. 站长保存全局默认网关与 Key（先只存 1 个默认模型）
            put1 = await client.put(
                "/api/admin/system-llm",
                headers=admin_headers,
                json={
                    "llmBaseUrl": "https://relay.example.com/v1",
                    "llmModel": "deepseek-v4-flash",
                    "llmApiKey": "sk-admin-global-9999",
                },
            )
            assert put1.status_code == 200, put1.text

            # 2. 站长在密钥框留空的情况下查询该 Key 下的所有可用模型 -> 自动复用已存密钥
            q_res = await client.post(
                "/api/admin/system-llm/query",
                headers=admin_headers,
                json={"baseUrl": "", "apiKey": ""},
            )
            assert q_res.status_code == 200, q_res.text
            assert [m["id"] for m in q_res.json()["models"]] == [
                "deepseek-v4-flash",
                "claude-sonnet-4",
                "gemini-2.5-pro",
            ]

            # 3. 站长勾选多个模型对外展示（含默认 deepseek-v4-flash 与 claude-sonnet-4）
            put2 = await client.put(
                "/api/admin/system-llm",
                headers=admin_headers,
                json={
                    "llmBaseUrl": "https://relay.example.com/v1",
                    "llmModel": "deepseek-v4-flash",
                    "llmModels": ["deepseek-v4-flash", "claude-sonnet-4"],
                    "llmApiKey": "",
                },
            )
            assert put2.status_code == 200, put2.text
            assert put2.json()["llmModels"] == ["deepseek-v4-flash", "claude-sonnet-4"]

            # 4. 普通用户在 /api/auth/me 可见全部展示模型，并可一键切换
            _, user_headers = await _register_test_user(client)
            me = (await client.get("/api/auth/me", headers=user_headers)).json()["user"]
            assert [m["model"] for m in me["globalDefaultLlms"]] == [
                "deepseek-v4-flash",
                "claude-sonnet-4",
            ]
            assert me["globalDefaultLlm"]["model"] == "deepseek-v4-flash"

            sw = await client.post(
                "/api/auth/llm-models/use-global",
                headers=user_headers,
                json={"model": "claude-sonnet-4"},
            )
            assert sw.status_code == 200, sw.text
            u_after = sw.json()["user"]
            assert u_after["globalDefaultLlm"]["model"] == "claude-sonnet-4"
            assert u_after["globalDefaultLlm"]["isActive"] is True
            assert next(
                m for m in u_after["globalDefaultLlms"] if m["model"] == "claude-sonnet-4"
            )["isActive"] is True

            # 5. 未被站长勾选展示的模型应被拒绝
            bad = await client.post(
                "/api/auth/llm-models/use-global",
                headers=user_headers,
                json={"model": "gemini-2.5-pro"},
            )
            assert bad.status_code == 400
    finally:
        s.llm_base_url = orig_base
        s.llm_api_key = orig_key
        s.llm_model = orig_model
        s.llm_models = orig_models
        if had_env and orig_env_text is not None:
            env_path.write_text(orig_env_text, encoding="utf-8")
        elif not had_env and env_path.is_file():
            env_path.unlink()
