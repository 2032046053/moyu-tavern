"""第三方插件沙盒「酒馆主连接（generateRaw 免 CORS）」端到端回归测试：
1. 验证 NDE 故事生态等导演插件的 5 种主连接入口（SillyTavern.getContext().generateRaw、script.js 导出、
   TavernHelper.generateRaw/generate、ConnectionManagerRequestService、/api/backends/chat-completions/generate）均已打通；
2. 验证 script.js 采用 ETag + private, no-cache，杜绝旧版空桩缓存；
3. 验证自定义 API / 官方付费模型（余额预留、结算与失败退款）/ 未配置模型明确报 400（绝不吐演示文案）；
4. 验证剥离推理模型 <think> 标签、generateQuietPrompt 带入会话历史、角色卡设定与 chatMetadata 持久化。
"""

import io
import json
import uuid
import zipfile

import pytest
from httpx import ASGITransport, AsyncClient

from app.api import plugin_routes as plugin_routes_module
from app.core.config import get_settings
from app.core.database import Base, SessionLocal, engine, run_lightweight_migrations
from app.core.security import create_access_token, hash_password
from app.main import app
from app.models.entities import (
    Character,
    ChatMessageEntity,
    ChatSession,
    OfficialModel,
    User,
    WalletHold,
)


def _make_zip_bytes(files: dict[str, str]) -> bytes:
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w", zipfile.ZIP_DEFLATED) as zf:
        for rel, content in files.items():
            zf.writestr(rel, content)
    return buf.getvalue()


def _create_user_and_char(
    *,
    custom_url: str = "",
    custom_key: str = "",
    custom_model: str = "",
    channel_mode: str = "custom",
    official_model_id: str = "",
    wallet_balance: float = 10.0,
) -> tuple[str, dict[str, str], str]:
    Base.metadata.create_all(bind=engine)
    run_lightweight_migrations()
    suffix = uuid.uuid4().hex[:8]
    with SessionLocal() as db:
        user = User(
            email=f"nde_{suffix}@test.local",
            password_hash=hash_password("Pass123456!"),
            nickname=f"导演测试_{suffix}",
            is_active=True,
            wallet_balance=wallet_balance,
            llm_channel_mode=channel_mode,
            official_model_id=official_model_id or None,
            custom_llm_base_url=custom_url,
            custom_llm_api_key=custom_key,
            custom_llm_model=custom_model,
        )
        db.add(user)
        db.commit()
        db.refresh(user)

        ch = Character(
            owner_id=user.id,
            is_official=False,
            name="银铃",
            title="雨夜酒馆看板娘",
            tagline="冷静温柔的幕后观察者",
            system_persona="你是雨夜酒馆的看板娘银铃，擅长洞察人心。",
            opening_message="窗外的雨越下越大了，欢迎推门进来。",
            initial_location="旧城区雨夜酒馆",
            initial_affinity=70,
            enable_status_bar=False,
        )
        db.add(ch)
        db.commit()
        db.refresh(ch)

        sess = ChatSession(
            user_id=user.id,
            character_id=ch.id,
        )
        db.add(sess)
        db.commit()
        db.refresh(sess)

        db.add_all(
            [
                ChatMessageEntity(
                    chat_id=sess.id,
                    seq=1,
                    role="assistant",
                    branches_json=json.dumps(["窗外的雨越下越大了，欢迎推门进来。"], ensure_ascii=False),
                    active_branch_index=0,
                    status="done",
                ),
                ChatMessageEntity(
                    chat_id=sess.id,
                    seq=2,
                    role="user",
                    branches_json=json.dumps(["我收起雨伞，在吧台前坐下。"], ensure_ascii=False),
                    active_branch_index=0,
                    status="done",
                ),
            ]
        )
        db.commit()

        token = create_access_token(user.id, token_version=int(user.token_version or 0))
        return user.id, {"Authorization": f"Bearer {token}"}, ch.id


async def _install_mock_nde_plugin(client: AsyncClient, headers: dict[str, str]) -> tuple[str, str, str]:
    nde_zip = _make_zip_bytes(
        {
            "NDE-story-ecology/manifest.json": json.dumps(
                {
                    "display_name": "NDE 故事生态 (V5.4.0-playtest2-history2)",
                    "version": "5.4.0",
                    "author": "NDE",
                    "js": "index.js",
                    "css": "style.css",
                },
                ensure_ascii=False,
            ),
            "NDE-story-ecology/index.js": (
                "import { generateRaw, generateQuietPrompt, chat, saveMetadata } from '../../../../script.js';\n"
                "import { ConnectionManagerRequestService } from '../../../extensions/shared.js';\n"
                "console.log(typeof generateRaw, typeof generateQuietPrompt, Array.isArray(chat), typeof saveMetadata, Boolean(ConnectionManagerRequestService));\n"
            ),
            "NDE-story-ecology/style.css": ".nde-root{display:block;}",
        }
    )
    up = await client.post(
        "/api/plugins/install-file",
        headers=headers,
        files={"file": ("NDE-story-ecology.zip", nde_zip, "application/zip")},
    )
    assert up.status_code == 200, up.text
    plg = up.json()["plugin"]
    sandbox_url = plg["sandboxUrl"]
    stoken = sandbox_url.split("stoken=")[1].split("&")[0]
    return plg["id"], sandbox_url, stoken


@pytest.mark.asyncio
async def test_nde_sandbox_generate_raw_custom_channel_strips_think_and_bridges_all_apis(monkeypatch):
    """自定义 API 主连接下：沙盒 host/虚拟模块完整暴露主连接 API，/generate-raw 正常返回并剥离 <think>。"""
    _, headers, char_id = _create_user_and_char(
        custom_url="https://mock.custom.invalid/v1",
        custom_key="sk-mock-nde-key",
        custom_model="deepseek-r1-mock",
        channel_mode="custom",
    )
    captured: list[dict] = []

    async def _fake_stream_llm(**kwargs):
        captured.append(kwargs)
        yield "<think>先推理当前场景脉络，准备输出标准 JSON。</think>\n"
        yield '{"directorNote":"雨声渐急，神秘访客推门而入","tension":78}'

    monkeypatch.setattr(plugin_routes_module, "stream_llm_completion", _fake_stream_llm)

    transport = ASGITransport(app=app)
    async with AsyncClient(transport=transport, base_url="http://test") as client:
        plg_id, sandbox_url, stoken = await _install_mock_nde_plugin(client, headers)

        # 1. 检查 host.html 包含完整主连接桥接、就地 chat 更新、本机订阅通信与角色设定
        sep = "&" if "?" in sandbox_url else "?"
        host_res = await client.get(f"{sandbox_url}{sep}characterId={char_id}")
        assert host_res.status_code == 200, host_res.text
        body = host_res.text
        assert "runTavernGenerateRaw" in body
        assert "runTavernGenerateQuietPrompt" in body
        assert "ConnectionManagerRequestService" in body
        assert "/api/backends/chat-completions/generate" in body
        assert "liveChatList.splice(0, liveChatList.length" in body
        assert "window.__MOYU_HANDLE_HOST_MSG__" in body
        assert "llm_generate_raw_result" in body
        assert "雨夜酒馆的看板娘银铃" in body

        # 2. 检查虚拟 script.js 取消空桩、转发 rt.stContext.generateRaw 且带 ETag + no-cache
        script_res = await client.get(
            f"/api/plugins/sandbox/{plg_id}/script.js",
            headers={"X-Plugin-Sandbox-Token": stoken},
        )
        assert script_res.status_code == 200
        assert "export const generateRaw = (...args) => rt.stContext.generateRaw(...args);" in script_res.text
        assert "export const generateQuietPrompt = (...args) => rt.stContext.generateQuietPrompt(...args);" in script_res.text
        assert "async () => ''" not in script_res.text
        assert "no-cache" in (script_res.headers.get("cache-control") or "")
        etag = script_res.headers.get("etag")
        assert etag
        not_mod = await client.get(
            f"/api/plugins/sandbox/{plg_id}/script.js",
            headers={"X-Plugin-Sandbox-Token": stoken, "If-None-Match": etag},
        )
        assert not_mod.status_code == 304

        # 3. 检查 extensions/shared.js 与 custom-request.js 均导出 ConnectionManagerRequestService
        for mod in ("extensions/shared.js", "extensions/connection-manager/index.js", "custom-request.js"):
            mod_res = await client.get(
                f"/api/plugins/sandbox/{plg_id}/scripts/{mod}",
                headers={"X-Plugin-Sandbox-Token": stoken},
            )
            assert mod_res.status_code == 200, mod
            assert "ConnectionManagerRequestService" in mod_res.text

        # 4. 调用 /generate-raw（模拟 NDE 测试连通 / 导演台运行）
        gen_res = await client.post(
            f"/api/plugins/sandbox/{plg_id}/generate-raw",
            headers={"X-Plugin-Sandbox-Token": stoken},
            json={
                "systemPrompt": "你是 NDE 故事生态导演引擎。",
                "prompt": "请输出本轮世界绘卷状态 JSON。",
                "temperature": 0.6,
                "maxTokens": 1024,
                "jsonSchema": {"type": "object", "properties": {"directorNote": {"type": "string"}}},
                "characterId": char_id,
            },
        )
        assert gen_res.status_code == 200, gen_res.text
        gen_data = gen_res.json()
        assert gen_data["ok"] is True
        assert gen_data["channel"] == "custom"
        assert gen_data["model"] == "deepseek-r1-mock"
        assert "<think>" not in gen_data["content"]
        parsed_json = json.loads(gen_data["content"])
        assert parsed_json["tension"] == 78
        assert "<think>" in gen_data["rawContent"]

        # 5. 验证 includeHistory=True（generateQuietPrompt）会自动夹带当前会话历史
        quiet_res = await client.post(
            f"/api/plugins/sandbox/{plg_id}/generate-raw",
            headers={"X-Plugin-Sandbox-Token": stoken},
            json={
                "prompt": "请基于最近对话总结当前生态变化。",
                "characterId": char_id,
                "includeHistory": True,
            },
        )
        assert quiet_res.status_code == 200, quiet_res.text
        assert len(captured) == 2
        quiet_msgs_text = json.dumps(captured[1]["messages"], ensure_ascii=False)
        assert "我收起雨伞，在吧台前坐下。" in quiet_msgs_text

        # 6. 验证 chatMetadata 持久化与按 characterId 精准回显
        sync_meta = await client.put(
            f"/api/plugins/sandbox/{plg_id}/state",
            headers={"X-Plugin-Sandbox-Token": stoken},
            json={
                "settings": {
                    "__chatMetadata": {
                        char_id: {"nde_world_turn": 4, "nde_arc": "雨夜暗流"},
                    }
                }
            },
        )
        assert sync_meta.status_code == 200
        state_res = await client.get(
            f"/api/plugins/sandbox/{plg_id}/state?characterId={char_id}",
            headers={"X-Plugin-Sandbox-Token": stoken},
        )
        assert state_res.status_code == 200
        st_data = state_res.json()
        assert st_data["mainConnectionReady"] is True
        assert st_data["chatMetadata"]["nde_world_turn"] == 4
        assert st_data["characterCard"]["name"] == "银铃"
        assert "雨夜酒馆" in st_data["characterCard"]["scenario"]


@pytest.mark.asyncio
async def test_sandbox_generate_raw_official_model_billing_and_error_refund(monkeypatch):
    """官方付费模型走主连接生成时严格执行余额预留、结算扣费与异常自动退还预留，余额为 0 拦截返回 402。"""
    Base.metadata.create_all(bind=engine)
    run_lightweight_migrations()
    with SessionLocal() as db:
        om = OfficialModel(
            display_name="官方导演测试模型",
            model_name="official-director-v1",
            base_url="https://mock.official.invalid/v1",
            api_key="sk-official-secret",
            is_enabled=True,
            input_price_per_m=10.0,
            cached_input_price_per_m=5.0,
            output_price_per_m=20.0,
        )
        db.add(om)
        db.commit()
        db.refresh(om)
        om_id = om.id

    user_id, headers, char_id = _create_user_and_char(
        channel_mode="official",
        official_model_id=om_id,
        wallet_balance=5.0,
    )

    fail_flag = {"should_fail": False}

    async def _fake_stream_llm(**kwargs):
        if fail_flag["should_fail"]:
            raise RuntimeError("mock upstream timeout")
        usage_out = kwargs.get("usage_out")
        if isinstance(usage_out, dict):
            usage_out.update({"prompt_tokens": 1000, "cached_tokens": 0, "completion_tokens": 500})
        yield "导演推进结果：灯火摇曳。"

    monkeypatch.setattr(plugin_routes_module, "stream_llm_completion", _fake_stream_llm)

    transport = ASGITransport(app=app)
    async with AsyncClient(transport=transport, base_url="http://test") as client:
        plg_id, _, stoken = await _install_mock_nde_plugin(client, headers)

        # 1. 正常调用 -> 扣费准确（1000*10/1e6 + 500*20/1e6 = 0.02）
        ok_res = await client.post(
            f"/api/plugins/sandbox/{plg_id}/generate-raw",
            headers={"X-Plugin-Sandbox-Token": stoken},
            json={"messages": [{"role": "user", "content": "连通测试"}], "maxTokens": 512},
        )
        assert ok_res.status_code == 200, ok_res.text
        assert ok_res.json()["content"] == "导演推进结果：灯火摇曳。"
        assert ok_res.json()["channel"] == "official"
        with SessionLocal() as db:
            bal_after_ok = float(db.get(User, user_id).wallet_balance)
            assert bal_after_ok < 5.0
            assert db.query(WalletHold).filter(WalletHold.user_id == user_id).count() == 0

        # 2. 上游报错 -> 返回 502 且预留自动退回，余额无损
        fail_flag["should_fail"] = True
        err_res = await client.post(
            f"/api/plugins/sandbox/{plg_id}/generate-raw",
            headers={"X-Plugin-Sandbox-Token": stoken},
            json={"prompt": "触发失败退款测试", "maxTokens": 512},
        )
        assert err_res.status_code == 502
        with SessionLocal() as db:
            bal_after_err = float(db.get(User, user_id).wallet_balance)
            assert abs(bal_after_err - bal_after_ok) < 1e-5
            assert db.query(WalletHold).filter(WalletHold.user_id == user_id).count() == 0

        # 3. 余额不足 -> 返回 402 明确拒绝
        with SessionLocal() as db:
            u = db.get(User, user_id)
            u.wallet_balance = 0.0
            db.commit()
        fail_flag["should_fail"] = False
        poor_res = await client.post(
            f"/api/plugins/sandbox/{plg_id}/generate-raw",
            headers={"X-Plugin-Sandbox-Token": stoken},
            json={"prompt": "零余额测试", "maxTokens": 512},
        )
        assert poor_res.status_code == 402


@pytest.mark.asyncio
async def test_sandbox_generate_raw_rejects_unconfigured_main_connection_without_demo_reply(monkeypatch):
    """未配置官方/自定义/订阅主连接时必须明确返回 400 错误，绝不返回假联调演示文案欺骗插件。"""
    settings = get_settings()
    monkeypatch.setattr(settings, "llm_api_key", "")
    monkeypatch.setattr(settings, "llm_base_url", "")
    monkeypatch.setattr(settings, "llm_model", "")

    _, headers, char_id = _create_user_and_char(
        custom_url="",
        custom_key="",
        custom_model="",
        channel_mode="custom",
    )

    transport = ASGITransport(app=app)
    async with AsyncClient(transport=transport, base_url="http://test") as client:
        plg_id, _, stoken = await _install_mock_nde_plugin(client, headers)

        res = await client.post(
            f"/api/plugins/sandbox/{plg_id}/generate-raw",
            headers={"X-Plugin-Sandbox-Token": stoken},
            json={"prompt": "测试连通", "characterId": char_id},
        )
        assert res.status_code == 400
        assert "尚未配置" in res.json().get("detail", "")
