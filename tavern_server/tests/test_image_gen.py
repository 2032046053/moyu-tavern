"""剧情生图与提示词工坊（双通道 + 双写词模式 + 按张扣费 + 持久化保护）全栈测试。"""

import base64
import json
import os
from pathlib import Path
import tempfile
import uuid

if "DATABASE_URL" not in os.environ:
    _tmp_dir = tempfile.mkdtemp(prefix="moyu_tavern_image_gen_test_")
    os.environ["DATABASE_URL"] = f"sqlite:///{Path(_tmp_dir) / 'test.db'}"
    os.environ["UPLOAD_DIR"] = str(Path(_tmp_dir) / "uploads")
    os.environ["JWT_SECRET"] = "moyu-image-gen-test-secret-2026"

from fastapi.testclient import TestClient  # noqa: E402
import pytest  # noqa: E402

from app.core.database import Base, SessionLocal, engine, run_lightweight_migrations  # noqa: E402
from app.core.security import create_access_token, hash_password  # noqa: E402
from app.engine.macro_and_status import (  # noqa: E402
    extract_inline_image_prompt,
    strip_partial_blocks_for_display,
)
from app.engine.prompt_builder import build_tavern_messages  # noqa: E402
from app.api import image_gen_routes  # noqa: E402
from app.main import app  # noqa: E402
from app.models.entities import OfficialImageModel, User, WalletTransaction  # noqa: E402
from app.services import image_gen_service  # noqa: E402
from app.services.storage_manager import collect_db_referenced_uploads  # noqa: E402

# 合法 1×1 透明 PNG 魔数字节（用于本地模拟生图落盘校验）
_TINY_PNG = base64.b64decode(
    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII="
)


def _ensure_schema() -> None:
    Base.metadata.create_all(bind=engine)
    run_lightweight_migrations()


def _create_user(*, is_admin: bool = False, balance: float = 10.0) -> tuple[str, dict[str, str]]:
    _ensure_schema()
    suffix = uuid.uuid4().hex[:8]
    with SessionLocal() as db:
        u = User(
            email=f"img_{'adm' if is_admin else 'usr'}_{suffix}@test.local",
            password_hash=hash_password("Pass123456!"),
            nickname=f"画师测试_{suffix}",
            is_admin=is_admin,
            is_active=True,
            wallet_balance=balance,
        )
        db.add(u)
        db.commit()
        db.refresh(u)
        token = create_access_token(u.id, token_version=u.token_version)
        return u.id, {"Authorization": f"Bearer {token}"}


def _first_character_id(client: TestClient, headers: dict[str, str]) -> str:
    body = client.get("/api/characters", headers=headers).json()
    items = body if isinstance(body, list) else (body.get("items") or body.get("characters") or [])
    assert items, f"unexpected characters response: {body}"
    return items[0]["id"]


def test_inline_image_prompt_extraction_and_prompt_builder_injection():
    raw = (
        "月光洒在安静的酒馆木桌上，她轻轻眨了眨眼。\n"
        "<status>{\"time\":\"23:30\",\"location\":\"墨屿酒馆\",\"mood\":\"温柔\",\"affinity\":82,\"inner_thought\":\"今晚很安心\"}</status>\n"
        "<img_prompt>1girl, silver hair, amber eyes, cozy moonlit tavern, warm candlelight, anime CG</img_prompt>"
    )
    cleaned, inline_prompt = extract_inline_image_prompt(raw)
    assert inline_prompt == "1girl, silver hair, amber eyes, cozy moonlit tavern, warm candlelight, anime CG"
    assert "<img_prompt>" not in cleaned
    assert "<status>" in cleaned

    # 流式尾部尚未闭合的 <img_prompt> 也不得泄漏到前端可见正文
    partial = "她端起热可可。\n<img_prompt>1girl, holding hot cocoa, warm light"
    assert strip_partial_blocks_for_display(partial) == "她端起热可可。"

    msgs = build_tavern_messages(
        char_name="白露·绯羽",
        char_title="九尾狐仙",
        system_persona="优雅慵懒的狐仙少女",
        user_name="旅人",
        user_persona="",
        enable_status_bar=True,
        initial_location="神社暖廊",
        current_affinity=80,
        candidate_lore_entries=[],
        history=[{"role": "user", "content": "今晚下雪了吗？"}],
        inline_image_prompt_protocol="请在回复最末尾输出 <img_prompt>...</img_prompt>。",
    )
    assert msgs[-1]["role"] == "system"
    assert "<img_prompt>" in msgs[-1]["content"]


def test_admin_official_image_models_and_user_config_persistence():
    with TestClient(app) as client:
        _, admin_headers = _create_user(is_admin=True, balance=50.0)
        _, user_headers = _create_user(is_admin=False, balance=12.5)
        char_id = _first_character_id(client, user_headers)

        # 非管理员无权访问官方生图模型管理接口
        forbid = client.get("/api/admin/official-image-models", headers=admin_headers)
        assert forbid.status_code == 200
        non_admin = client.get("/api/admin/official-image-models", headers=user_headers)
        assert non_admin.status_code == 403

        # 管理员创建官方生图模型
        create_res = client.post(
            "/api/admin/official-image-models",
            headers=admin_headers,
            json={
                "displayName": "Nano Banana Pro 测试画室",
                "provider": "chat_image",
                "baseUrl": "https://img-relay.example.com/v1",
                "apiKey": "sk-official-secret-99998888",
                "modelName": "gemini-2.5-flash-image",
                "defaultSize": "832x1216",
                "pricePerImage": 0.35,
                "enabled": True,
                "isDefault": True,
                "sortOrder": 10,
                "description": "高清二次元剧场生图",
            },
        )
        assert create_res.status_code == 200, create_res.text
        created = create_res.json()["model"]
        model_id = created["id"]
        assert created["pricePerImage"] == pytest.approx(0.35)
        assert created["hasApiKey"] is True
        assert "sk-official-secret-99998888" not in json.dumps(created)

        # 管理员更新价格且留空 apiKey 时保留原密钥
        upd_res = client.put(
            f"/api/admin/official-image-models/{model_id}",
            headers=admin_headers,
            json={
                "displayName": "Nano Banana Pro 测试画室",
                "provider": "chat_image",
                "baseUrl": "https://img-relay.example.com/v1",
                "apiKey": "",
                "modelName": "gemini-2.5-flash-image",
                "defaultSize": "832x1216",
                "pricePerImage": 0.28,
                "isEnabled": True,
                "sortOrder": 10,
            },
        )
        assert upd_res.status_code == 200, upd_res.text
        assert upd_res.json()["model"]["pricePerImage"] == pytest.approx(0.28)
        assert upd_res.json()["model"]["hasApiKey"] is True

        # 普通用户读取配置：看到官方模型列表（不含密钥）与钱包余额
        cfg_res = client.get(f"/api/image-gen/config?characterId={char_id}", headers=user_headers)
        assert cfg_res.status_code == 200, cfg_res.text
        cfg_body = cfg_res.json()
        assert cfg_body["walletBalance"] == pytest.approx(12.5)
        assert any(m["id"] == model_id for m in cfg_body["officialModels"])
        assert "sk-official-secret-99998888" not in json.dumps(cfg_body)

        # 用户保存自定义生图配置 + 角色专属外貌锚点
        save_res = client.put(
            "/api/image-gen/config",
            headers=user_headers,
            json={
                "channelMode": "custom",
                "customProvider": "openai",
                "customBaseUrl": "https://my-img.example.com/v1",
                "customApiKey": "sk-user-img-key-12345678",
                "customModel": "gpt-image-1",
                "promptWriterMode": "inline_tag",
                "promptFormat": "tags",
                "stylePreset": "watercolor",
                "autoGenerate": True,
                "confirmBeforeGenerate": False,
            },
        )
        assert save_res.status_code == 200, save_res.text
        saved_cfg = save_res.json()["config"]
        assert saved_cfg["channelMode"] == "custom"
        assert saved_cfg["promptWriterMode"] == "inline_tag"
        assert saved_cfg["promptFormat"] == "tags"
        assert saved_cfg["hasCustomApiKey"] is True
        assert saved_cfg["autoGenerate"] is True
        assert "sk-user-img-key-12345678" not in json.dumps(saved_cfg)

        app_res = client.put(
            f"/api/image-gen/characters/{char_id}/appearance",
            headers=user_headers,
            json={"appearancePrompt": "1girl, silver twin-tails, crimson hairpin, amber eyes"},
        )
        assert app_res.status_code == 200, app_res.text
        assert "silver twin-tails" in app_res.json()["appearancePrompt"]

        # 重新拉取配置，确认外貌锚点与自定义配置均持久化
        cfg_again = client.get(f"/api/image-gen/config?characterId={char_id}", headers=user_headers).json()
        assert "silver twin-tails" in cfg_again["characterAppearancePrompt"]
        assert cfg_again["config"]["hasCustomApiKey"] is True

        # 清理官方测试模型
        del_res = client.delete(f"/api/admin/official-image-models/{model_id}", headers=admin_headers)
        assert del_res.status_code == 200


def test_inline_tag_prepare_commit_and_prompt_draft(monkeypatch):
    with TestClient(app) as client:
        _, user_headers = _create_user(is_admin=False, balance=20.0)
        char_id = _first_character_id(client, user_headers)

        # 开启随文伴生 <img_prompt> 模式 + 绑定角色外貌标签
        client.put(
            "/api/image-gen/config",
            headers=user_headers,
            json={"promptWriterMode": "inline_tag", "promptFormat": "tags"},
        )
        client.put(
            f"/api/image-gen/characters/{char_id}/appearance",
            headers=user_headers,
            json={"appearancePrompt": "1girl, white fox ears, red kimono"},
        )

        chat_body = client.get(f"/api/chats/by-character/{char_id}", headers=user_headers).json()
        chat_id = chat_body["chat"]["id"]

        prep = client.post(
            f"/api/chats/{chat_id}/messages/prepare",
            headers=user_headers,
            json={"content": "今晚院子里飘雪了，一起看雪吧。"},
        )
        assert prep.status_code == 200, prep.text
        prep_data = prep.json()
        prompt_joined = "\n".join(m["content"] for m in prep_data["promptMessages"])
        assert "<img_prompt>" in prompt_joined

        assistant_msg_id = prep_data["assistantMessage"]["id"]
        commit = client.post(
            f"/api/chats/{chat_id}/messages/{assistant_msg_id}/commit-local",
            headers=user_headers,
            json={
                "branchIndex": 0,
                "status": "done",
                "rawContent": (
                    "细雪落在檐角，她裹紧披风回眸一笑。\n"
                    "<status>{\"time\":\"22:15\",\"location\":\"雪夜走廊\",\"mood\":\"雀跃\",\"affinity\":84,\"inner_thought\":\"好想一直这样\"}</status>\n"
                    "<img_prompt>1girl, white fox ears, red kimono, snowy courtyard at night, warm lantern glow, gentle smile</img_prompt>"
                ),
            },
        )
        assert commit.status_code == 200, commit.text
        commit_data = commit.json()
        assert "<img_prompt>" not in commit_data["content"]
        assert "snowy courtyard at night" in commit_data["inlineImagePrompt"]

        # 刷新聊天详情：inlineImagePrompt 已随消息持久化返回
        reloaded = client.get(f"/api/chats/by-character/{char_id}", headers=user_headers).json()
        matched = [m for m in reloaded["messages"] if m["id"] == assistant_msg_id]
        assert matched and "snowy courtyard at night" in matched[0]["inlineImagePrompt"]

        # 测试阶段 1 独立写词接口（通过 mock 写词模型 HTTP 返回，真实验证 <think> 清洗 + 外貌锚点注入）
        client.put(
            "/api/image-gen/config",
            headers=user_headers,
            json={
                "promptWriterChannel": "custom",
                "writerBaseUrl": "https://writer.example.com/v1",
                "writerApiKey": "sk-writer-test-key",
                "writerModel": "deepseek-chat",
            },
        )

        class _FakeWriterResp:
            status_code = 200
            text = ""

            def json(self):
                return {
                    "choices": [
                        {
                            "message": {
                                "content": "<think>plan framing</think>1girl, white fox ears, red kimono, snowy courtyard, lantern bokeh"
                            }
                        }
                    ]
                }

        class _FakeWriterClient:
            def __init__(self, *args, **kwargs):
                pass

            async def __aenter__(self):
                return self

            async def __aexit__(self, exc_type, exc, tb):
                return False

            async def post(self, url, headers=None, json=None):
                joined = "\n".join(m["content"] for m in (json or {}).get("messages", []))
                assert "white fox ears" in joined
                return _FakeWriterResp()

        monkeypatch.setattr(image_gen_service.httpx, "AsyncClient", _FakeWriterClient)
        draft_res = client.post(
            "/api/image-gen/prompt-draft",
            headers=user_headers,
            json={
                "chatId": chat_id,
                "messageId": assistant_msg_id,
                "characterId": char_id,
                "extraInstruction": "特写回眸光影",
            },
        )
        assert draft_res.status_code == 200, draft_res.text
        draft_data = draft_res.json()
        assert "white fox ears" in draft_data["prompt"]
        assert "<think>" not in draft_data["prompt"]
        assert draft_data["source"] == "llm:deepseek-chat"


def test_two_stage_generate_official_billing_storage_protection_and_delete(monkeypatch):
    with TestClient(app) as client:
        _, admin_headers = _create_user(is_admin=True, balance=100.0)
        user_id, user_headers = _create_user(is_admin=False, balance=0.40)
        char_id = _first_character_id(client, user_headers)

        # 创建按张 ¥0.25 扣费的官方生图模型
        m_res = client.post(
            "/api/admin/official-image-models",
            headers=admin_headers,
            json={
                "displayName": "官方按张测试模型",
                "provider": "openai",
                "baseUrl": "https://official-img.example.com/v1",
                "apiKey": "sk-official-billing-test-key",
                "modelName": "gpt-image-1",
                "defaultSize": "1024x1024",
                "pricePerImage": 0.25,
                "enabled": True,
                "isDefault": True,
            },
        )
        assert m_res.status_code == 200, m_res.text
        official_model_id = m_res.json()["model"]["id"]

        client.put(
            "/api/image-gen/config",
            headers=user_headers,
            json={
                "channelMode": "official",
                "officialImageModelId": official_model_id,
                "promptWriterMode": "separate",
            },
        )

        chat_body = client.get(f"/api/chats/by-character/{char_id}", headers=user_headers).json()
        chat_id = chat_body["chat"]["id"]
        msg_id = chat_body["messages"][-1]["id"]

        async def _fake_compose(**kwargs):
            return {
                "prompt": "masterpiece, moonlit tavern CG, warm bokeh",
                "negativePrompt": "lowres, watermark",
                "appearanceTag": "",
                "stylePreset": "anime",
                "source": "writer_llm",
            }

        async def _fake_render(**kwargs):
            assert kwargs["provider"] == "openai"
            assert kwargs["api_key"] == "sk-official-billing-test-key"
            assert "moonlit tavern CG" in kwargs["prompt"]
            return _TINY_PNG, ".png"

        monkeypatch.setattr(image_gen_routes, "compose_story_image_prompt", _fake_compose)
        monkeypatch.setattr(image_gen_routes, "render_image_bytes", _fake_render)

        # 第 1 次生图：余额 0.40 -> 扣除 0.25 -> 余 0.15
        gen1 = client.post(
            "/api/image-gen/generate",
            headers=user_headers,
            json={
                "chatId": chat_id,
                "messageId": msg_id,
                "characterId": char_id,
                "sceneText": "窗外细雨绵绵，她轻轻点亮烛灯。",
            },
        )
        assert gen1.status_code == 200, gen1.text
        g1 = gen1.json()
        assert g1["cost"] == pytest.approx(0.25)
        assert g1["balanceAfter"] == pytest.approx(0.15)
        ill = g1["illustration"]
        assert ill["url"].startswith("/uploads/cg_")
        assert ill["url"].endswith(".png")
        assert ill["promptSource"] == "writer_llm"

        # 验证本地磁盘存在 + storage_manager GC 扫描受保护
        fname = ill["url"].rsplit("/", 1)[-1]
        with SessionLocal() as db:
            referenced_files, _ = collect_db_referenced_uploads(db)
            assert fname in referenced_files
            txs = (
                db.query(WalletTransaction)
                .filter(WalletTransaction.user_id == user_id)
                .all()
            )
            assert any(abs(t.amount + 0.25) < 1e-6 for t in txs)

        # 重新加载会话，验证消息携带 illustrations 列表
        reloaded = client.get(f"/api/chats/by-character/{char_id}", headers=user_headers).json()
        target_msg = [m for m in reloaded["messages"] if m["id"] == msg_id][0]
        assert len(target_msg["illustrations"]) == 1
        assert target_msg["illustrations"][0]["id"] == ill["id"]

        # 第 2 次生图：余额 0.15 < 0.25 -> 返回 HTTP 402，且不扣费
        gen2 = client.post(
            "/api/image-gen/generate",
            headers=user_headers,
            json={
                "chatId": chat_id,
                "messageId": msg_id,
                "characterId": char_id,
            },
        )
        assert gen2.status_code == 402
        with SessionLocal() as db:
            u_after = db.query(User).filter(User.id == user_id).first()
            assert u_after.wallet_balance == pytest.approx(0.15)

        # 删除该插画 -> illustrations 清空
        del_ill = client.delete(
            f"/api/image-gen/chats/{chat_id}/messages/{msg_id}/illustrations/{ill['id']}",
            headers=user_headers,
        )
        assert del_ill.status_code == 200, del_ill.text
        assert del_ill.json()["illustrations"] == []

        # 清理官方模型
        with SessionLocal() as db:
            db.query(OfficialImageModel).filter(OfficialImageModel.id == official_model_id).delete()
            db.commit()


@pytest.mark.anyio
async def test_render_image_bytes_supports_openai_chat_image_and_sd_webui(monkeypatch):
    b64_png = base64.b64encode(_TINY_PNG).decode("ascii")
    called_urls: list[str] = []

    class _FakeResponse:
        def __init__(self, payload: dict, status_code: int = 200):
            self.status_code = status_code
            self._payload = payload
            self.text = json.dumps(payload)
            self.headers = {"content-type": "application/json"}

        def json(self):
            return self._payload

    class _FakeClient:
        def __init__(self, *args, **kwargs):
            pass

        async def __aenter__(self):
            return self

        async def __aexit__(self, exc_type, exc, tb):
            return False

        async def post(self, url, headers=None, json=None):
            called_urls.append(url)
            assert headers and "Mozilla/5.0" in headers.get("User-Agent", "")
            if url.endswith("/images/generations"):
                # gpt-image-1 竖版 832x1216 应自动映射为合法的 1024x1536
                if (json or {}).get("model") == "gpt-image-1":
                    assert (json or {}).get("size") in ("1024x1024", "1024x1536")
                return _FakeResponse({"data": [{"b64_json": b64_png}]})
            if url.endswith("/chat/completions"):
                return _FakeResponse(
                    {
                        "choices": [
                            {
                                "message": {
                                    "content": f"Here is your CG:\n![cg](data:image/png;base64,{b64_png})"
                                }
                            }
                        ]
                    }
                )
            if ":generateContent" in url:
                return _FakeResponse(
                    {
                        "candidates": [
                            {
                                "content": {
                                    "parts": [
                                        {"inlineData": {"mimeType": "image/png", "data": b64_png}}
                                    ]
                                }
                            }
                        ]
                    }
                )
            if url.endswith("/sdapi/v1/txt2img"):
                return _FakeResponse({"images": [b64_png]})
            raise AssertionError(f"unexpected url: {url}")

    monkeypatch.setattr(image_gen_service.httpx, "AsyncClient", _FakeClient)

    raw1, ext1 = await image_gen_service.render_image_bytes(
        provider="openai",
        base_url="api.example.com/v1/chat/completions",  # 故意缺协议且带错后缀，验证自动规范化
        api_key="sk-test",
        model_name="gpt-image-1",
        prompt="anime sunset",
        negative_prompt="lowres",
        size="832x1216",
    )
    assert raw1 == _TINY_PNG and ext1 == ".png"

    # 即使用户把 Gemini 返图模型错留在 openai 协议下，也应自动切到 chat_image 成功出图
    raw2, ext2 = await image_gen_service.render_image_bytes(
        provider="openai",
        base_url="https://relay.example.com/v1",
        api_key="sk-test",
        model_name="gemini-2.5-flash-image",
        prompt="anime sunset",
        negative_prompt="lowres",
        size="832x1216",
    )
    assert raw2 == _TINY_PNG and ext2 == ".png"

    # 原生 Google Gemini 地址直连 :generateContent
    raw_gem, ext_gem = await image_gen_service.render_image_bytes(
        provider="chat_image",
        base_url="https://generativelanguage.googleapis.com/v1beta",
        api_key="AIza-test-key",
        model_name="gemini-2.5-flash-image-preview",
        prompt="anime sunset",
        negative_prompt="lowres",
        size="832x1216",
    )
    assert raw_gem == _TINY_PNG and ext_gem == ".png"

    raw3, ext3 = await image_gen_service.render_image_bytes(
        provider="sd_webui",
        base_url="http://127.0.0.1:7860",
        api_key="",
        model_name="anything-v5",
        prompt="1girl, sunset",
        negative_prompt="lowres",
        size="768x1024",
        sd_steps=20,
        sd_cfg_scale=6.5,
    )
    assert raw3 == _TINY_PNG and ext3 == ".png"
    assert any(u.endswith("/images/generations") for u in called_urls)
    assert any(u.endswith("/chat/completions") for u in called_urls)
    assert any(":generateContent" in u for u in called_urls)
    assert any(u.endswith("/sdapi/v1/txt2img") for u in called_urls)


def test_query_image_models_user_admin_and_unsynced_opening_message(monkeypatch):
    with TestClient(app) as client:
        _, admin_headers = _create_user(is_admin=True, balance=50.0)
        _, user_headers = _create_user(is_admin=False, balance=20.0)
        char_id = _first_character_id(client, user_headers)
        chat_id = client.get(f"/api/chats/by-character/{char_id}", headers=user_headers).json()["chat"]["id"]

        # 1) 在未落库/开场白 messageId='msg_opening' 上请求写词草稿，绝不再报 404 消息不存在
        draft_open = client.post(
            "/api/image-gen/prompt-draft",
            headers=user_headers,
            json={
                "chatId": chat_id,
                "messageId": "msg_opening",
                "characterId": char_id,
                "sceneText": "窗外细雨飘落，酒馆暖灯微亮。",
            },
        )
        assert draft_open.status_code == 200, draft_open.text
        assert draft_open.json()["prompt"].strip()

        # 2) 用户端直接读取 OpenAI/中转站可用生图模型（生图模型自动置顶并识别推荐协议）
        async def _fake_upstream(base_url, api_key, require_non_empty=False):
            assert api_key == "sk-relay-query-key"
            return {
                "baseUrl": base_url,
                "models": [
                    {"id": "gpt-4o-mini"},
                    {"id": "gemini-2.5-flash-image"},
                    {"id": "black-forest-labs/FLUX.1-schnell"},
                ],
            }

        monkeypatch.setattr(image_gen_service, "query_upstream_models", _fake_upstream)
        q_res = client.post(
            "/api/image-gen/models/query",
            headers=user_headers,
            json={
                "target": "image",
                "provider": "openai",
                "baseUrl": "https://relay.example.com/v1",
                "apiKey": "sk-relay-query-key",
            },
        )
        assert q_res.status_code == 200, q_res.text
        models = q_res.json()["models"]
        assert len(models) == 3
        # 生图模型应置顶排在普通对话模型前面
        top_two = {models[0]["id"], models[1]["id"]}
        assert top_two == {"gemini-2.5-flash-image", "black-forest-labs/FLUX.1-schnell"}
        gem_entry = next(m for m in models if m["id"] == "gemini-2.5-flash-image")
        assert gem_entry["suggestedProvider"] == "chat_image"
        assert gem_entry["recommended"] is True

        # 3) SD WebUI 本地读取 /sdapi/v1/sd-models
        class _FakeSdResp:
            status_code = 200
            text = ""

            def json(self):
                return [{"model_name": "animagine-xl-3.1", "title": "animagine-xl-3.1.safetensors"}]

        class _FakeSdClient:
            def __init__(self, *args, **kwargs):
                pass

            async def __aenter__(self):
                return self

            async def __aexit__(self, exc_type, exc, tb):
                return False

            async def get(self, url, headers=None):
                assert url.endswith("/sdapi/v1/sd-models")
                return _FakeSdResp()

        monkeypatch.setattr(image_gen_service.httpx, "AsyncClient", _FakeSdClient)
        sd_q = client.post(
            "/api/image-gen/models/query",
            headers=user_headers,
            json={"target": "image", "provider": "sd_webui", "baseUrl": "http://127.0.0.1:7860"},
        )
        assert sd_q.status_code == 200, sd_q.text
        assert any(m["id"] == "animagine-xl-3.1" for m in sd_q.json()["models"])

        # 4) 管理后台官方生图模型查询接口（编辑已有模型留空 apiKey 自动复用已存密钥）
        created_oim = client.post(
            "/api/admin/official-image-models",
            headers=admin_headers,
            json={
                "displayName": "查询测试官方画室",
                "provider": "openai",
                "baseUrl": "https://relay.example.com/v1",
                "apiKey": "sk-relay-query-key",
                "modelName": "black-forest-labs/FLUX.1-schnell",
                "pricePerImage": 0.2,
            },
        ).json()["model"]
        adm_q = client.post(
            "/api/admin/official-image-models/query",
            headers=admin_headers,
            json={
                "provider": "openai",
                "baseUrl": "https://relay.example.com/v1",
                "apiKey": "",
                "modelId": created_oim["id"],
            },
        )
        assert adm_q.status_code == 200, adm_q.text
        assert any(m["id"] == "gemini-2.5-flash-image" for m in adm_q.json()["models"])
        client.delete(f"/api/admin/official-image-models/{created_oim['id']}", headers=admin_headers)


def test_strip_preset_cot_and_long_scene_text_for_image_prompt(monkeypatch):
    """验证生图写词彻底剥离预设思维链（<details>/<tucao>/<konatan_planning~>/<think>/<options>/<status>），
    超 3000 字也不再报 422 string_too_long，且写词模型只收到纯净可视化剧情正文。"""
    giant_cot = (
        "<details><summary>◆ 小此思考中...</summary>\n"
        "<tucao>这次通过思考了Master的指令，绝不踩ban词和转折句雷区！</tucao>\n"
        "<konatan_planning~>\n"
        + ("- 考虑规则与伏笔规划：保持冷峻氛围、不要使用禁用词、输出至少1500字。\n" * 60)
        + "</konatan_planning~>\n"
        "</details>\n"
        "雨夜的霓虹灯映在玻璃幕墙上，银发少女披着黑色风衣缓步走过回廊，手里提着一盏暖金色提灯。\n"
        "<moyu_choices><option>推门走进去</option><option>留在走廊观望</option></moyu_choices>\n"
        "<status>{\"time\":\"23:40\",\"location\":\"雨夜长廊\",\"mood\":\"沉静\",\"affinity\":86}</status>\n"
        "((OOC: 本轮保持紧凑节奏))"
    )
    assert len(giant_cot) > 2400

    cleaned = image_gen_service.strip_non_story_for_image_prompt(giant_cot)
    assert "小此思考中" not in cleaned
    assert "Master的指令" not in cleaned
    assert "konatan_planning" not in cleaned
    assert "推门走进去" not in cleaned
    assert "OOC" not in cleaned
    assert "银发少女披着黑色风衣缓步走过回廊" in cleaned

    captured_user_prompt: list[str] = []

    class _FakeWriterResp:
        status_code = 200

        def json(self):
            return {
                "choices": [
                    {
                        "message": {
                            "content": "<think>plan</think>1girl, silver hair, black trench coat, holding warm golden lantern in rainy neon corridor"
                        }
                    }
                ]
            }

    class _FakeWriterClient:
        def __init__(self, *args, **kwargs):
            pass

        async def __aenter__(self):
            return self

        async def __aexit__(self, exc_type, exc, tb):
            return False

        async def post(self, url, json=None, headers=None):
            if isinstance(json, dict) and isinstance(json.get("messages"), list):
                for m in json["messages"]:
                    if m.get("role") == "user":
                        captured_user_prompt.append(str(m.get("content") or ""))
            return _FakeWriterResp()

    with TestClient(app) as client:
        _, user_headers = _create_user(is_admin=False, balance=10.0)
        char_id = _first_character_id(client, user_headers)

        client.put(
            "/api/image-gen/config",
            headers=user_headers,
            json={
                "promptWriterMode": "separate",
                "promptWriterChannel": "custom",
                "writerBaseUrl": "https://writer.example.com/v1",
                "writerApiKey": "sk-writer-test",
                "writerModel": "deepseek-chat",
            },
        )
        monkeypatch.setattr(image_gen_service.httpx, "AsyncClient", _FakeWriterClient)

        res = client.post(
            "/api/image-gen/prompt-draft",
            headers=user_headers,
            json={
                "characterId": char_id,
                "sceneText": giant_cot,
                "extraInstruction": "电影广角镜头",
            },
        )
        assert res.status_code == 200, res.text
        body = res.json()
        assert "warm golden lantern" in body["prompt"]
        assert "<think>" not in body["prompt"]
        assert captured_user_prompt
        sent = captured_user_prompt[-1]
        assert "小此思考中" not in sent
        assert "Master的指令" not in sent
        assert "konatan_planning" not in sent
        assert "银发少女披着黑色风衣缓步走过回廊" in sent
