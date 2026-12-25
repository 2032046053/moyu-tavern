import io
import json
from urllib.parse import parse_qs, urlparse
import uuid
import zipfile

import httpx
import pytest

from app.core.database import Base, engine
from app.main import app
from app.services.llm_client import prepare_cache_aware_payload


async def _register(client: httpx.AsyncClient, nickname: str) -> tuple[str, dict]:
    email = f"plg_{uuid.uuid4().hex[:10]}@moyu.test"
    res = await client.post(
        "/api/auth/register",
        json={"nickname": nickname, "email": email, "password": "TestPassword123!"},
    )
    assert res.status_code == 200, res.text
    token = res.json()["accessToken"]
    return res.json()["user"]["id"], {"Authorization": f"Bearer {token}"}


def _build_st_extension_zip() -> bytes:
    buf = io.BytesIO()
    manifest = {
        "display_name": "双马尾风格兼容示例扩展",
        "loading_order": 50,
        "js": "index.js",
        "css": "style.css",
        "author": "社区开发者",
        "version": "2.3.4",
        "description": "测试 SillyTavern manifest.json + ES 模块相对路径导入 + 沙盒双向状态同步",
    }
    index_js = (
        "import { eventSource, event_types, saveSettingsDebounced } from '../../../../script.js';\n"
        "import { extension_settings, getContext } from '../../../extensions.js';\n"
        "console.log('loaded', getContext().oai_settings.openai_model);\n"
    )
    with zipfile.ZipFile(buf, "w", compression=zipfile.ZIP_DEFLATED) as zf:
        zf.writestr("st-sample-ext-main/manifest.json", json.dumps(manifest, ensure_ascii=False))
        zf.writestr("st-sample-ext-main/index.js", index_js)
        zf.writestr("st-sample-ext-main/style.css", ".demo-panel { color: #10b981; }\n")
        # 故意混入 Zip-Slip 恶意路径，验证被严格忽略拦截
        zf.writestr("../../outside_escape.txt", "should_never_be_written")
    return buf.getvalue()


@pytest.mark.asyncio
async def test_install_sillytavern_zip_sandbox_isolation_and_module_resolution():
    """验证 SillyTavern .zip 扩展包安装、防 Zip-Slip、沙盒令牌强隔离与虚拟核心 ES 模块路径解析。"""
    Base.metadata.create_all(bind=engine)
    transport = httpx.ASGITransport(app=app)
    async with httpx.AsyncClient(transport=transport, base_url="http://plugin.test") as client:
        _, hdr = await _register(client, "插件测试员")

        zip_bytes = _build_st_extension_zip()
        imp = await client.post(
            "/api/plugins/install-file",
            headers=hdr,
            files={"file": ("twintail_demo.zip", zip_bytes, "application/zip")},
        )
        assert imp.status_code == 200, imp.text
        plugin = imp.json()["plugin"]
        pid = plugin["id"]
        slug = plugin["slug"]
        assert plugin["name"] == "双马尾风格兼容示例扩展"
        assert plugin["version"] == "2.3.4"
        assert plugin["runtimeType"] == "sillytavern_js"
        assert plugin["hasSandboxUi"] is True
        assert "outside_escape.txt" not in plugin["files"]

        sandbox_url = plugin["sandboxUrl"]
        assert sandbox_url.startswith(f"/api/plugins/sandbox/{pid}/host.html?stoken=")
        stoken = parse_qs(urlparse(sandbox_url).query)["stoken"][0]

        # 关键安全断言：沙盒令牌绝对不能冒充主账号 Bearer 访问钱包、角色或插件列表接口
        for forbidden_ep in ("/api/characters", "/api/wallet/summary", "/api/plugins"):
            r_forbid = await client.get(
                forbidden_ep,
                headers={"Authorization": f"Bearer {stoken}"},
            )
            assert r_forbid.status_code == 401, f"{forbidden_ep} should reject sandbox token"

        # 打开沙盒 host.html，验证下发路径隔离 HttpOnly Cookie
        host_resp = await client.get(sandbox_url)
        assert host_resp.status_code == 200
        assert "SillyTavern" in host_resp.text
        assert "MoyuPluginBridge" in host_resp.text
        assert f"/scripts/extensions/third-party/{slug}/index.js" in host_resp.text
        set_cookie = host_resp.headers.get("set-cookie", "")
        assert "moyu_plg_stoken=" in set_cookie
        assert f"Path=/api/plugins/sandbox/{pid}/" in set_cookie or f"path=/api/plugins/sandbox/{pid}/" in set_cookie

        # 仅携带沙盒令牌校验所有 SillyTavern 核心虚拟 ES 模块与插件静态资源均可正常解析
        st_hdr = {"X-Plugin-Sandbox-Token": stoken}
        for mod_path in (
            f"/api/plugins/sandbox/{pid}/script.js",
            f"/api/plugins/sandbox/{pid}/scripts/extensions.js",
            f"/api/plugins/sandbox/{pid}/scripts/openai.js",
            f"/api/plugins/sandbox/{pid}/scripts/popup.js",
            f"/api/plugins/sandbox/{pid}/scripts/utils.js",
            f"/api/plugins/sandbox/{pid}/scripts/macros.js",
            f"/api/plugins/sandbox/{pid}/scripts/slash-commands/SlashCommandParser.js",
            f"/api/plugins/sandbox/{pid}/scripts/extensions/third-party/{slug}/index.js",
            f"/api/plugins/sandbox/{pid}/scripts/extensions/third-party/{slug}/style.css",
        ):
            mr = await client.get(mod_path, headers=st_hdr)
            assert mr.status_code == 200, f"failed {mod_path}: {mr.status_code}"

        # 路径穿越必须被拒绝
        trav = await client.get(
            f"/api/plugins/sandbox/{pid}/scripts/extensions/third-party/{slug}/../../evil.js",
            headers=st_hdr,
        )
        assert trav.status_code == 404

        # 沙盒状态回写：保存扩展设置与同步声明式钩子
        sync_res = await client.put(
            f"/api/plugins/sandbox/{pid}/state",
            headers=st_hdr,
            json={
                "settings": {"demoSlot": 2},
                "hooks": {
                    "macros": {"sandbox_flag": "READY_OK"},
                    "slashCommands": [
                        {
                            "name": "/st-demo",
                            "description": "演示沙盒注册指令",
                            "template": "（来自沙盒指令）",
                        }
                    ],
                },
                "logMessage": "沙盒初始化完成",
            },
        )
        assert sync_res.status_code == 200, sync_res.text
        assert sync_res.json()["state"]["settings"]["demoSlot"] == 2

        # 跨插件令牌隔离：再装一个模板插件 B，用 A 的 stoken 访问 B 必须 401
        tpl_b = await client.post(
            "/api/plugins/install-template",
            headers=hdr,
            json={"templateId": "st-compat-inspector"},
        )
        assert tpl_b.status_code == 200
        pid_b = tpl_b.json()["plugin"]["id"]
        cross = await client.get(f"/api/plugins/sandbox/{pid_b}/state", headers=st_hdr)
        assert cross.status_code == 401

        # 卸载清理
        del_r = await client.delete(f"/api/plugins/{pid}", headers=hdr)
        assert del_r.status_code == 200
        assert (await client.get(f"/api/plugins/{pid}", headers=hdr)).status_code == 404


@pytest.mark.asyncio
async def test_plugin_hooks_prompt_regex_thinking_effort_ssrf_and_non_stream():
    """验证原生思考档位、非流式模式、提示词注入、宏、正则包、斜杠指令与 SSRF 拦截。"""
    Base.metadata.create_all(bind=engine)
    transport = httpx.ASGITransport(app=app)
    async with httpx.AsyncClient(transport=transport, base_url="http://plugin2.test") as client:
        _, hdr = await _register(client, "钩子验收员")

        # 1. SSRF 拦截校验（禁止 http / loopback / 私有网段 / 元数据 IP）
        for bad_url in (
            "http://example.com/plugin.zip",
            "https://127.0.0.1/plugin.zip",
            "https://localhost/plugin.zip",
            "https://169.254.169.254/latest/meta-data",
            "https://192.168.1.10/plugin.zip",
        ):
            bad_r = await client.post(
                "/api/plugins/install-url",
                headers=hdr,
                json={"url": bad_url},
            )
            assert bad_r.status_code == 400, f"expected 400 for {bad_url}, got {bad_r.status_code}"

        # 2. 安装官方「原生思考与流式档位控制」模板并配置钩子
        tpl = await client.post(
            "/api/plugins/install-template",
            headers=hdr,
            json={"templateId": "thinking-effort-studio"},
        )
        assert tpl.status_code == 200, tpl.text
        plg_id = tpl.json()["plugin"]["id"]

        patch = await client.patch(
            f"/api/plugins/{plg_id}",
            headers=hdr,
            json={
                "hooks": {
                    "promptInjections": [
                        {
                            "id": "inj_guild",
                            "name": "公会暗语注入",
                            "position": "system_suffix",
                            "role": "system",
                            "content": "当前公会暗号：{{guild_code}}",
                            "enabled": True,
                        }
                    ],
                    "requestOverrides": {
                        "thinkingMode": "control",
                        "reasoningEffort": "high",
                        "stream": False,
                    },
                    "macros": {"guild_code": "STARLIGHT-77"},
                    "slashCommands": [
                        {
                            "name": "/guild",
                            "description": "插入公会暗号",
                            "template": "报上暗号：STARLIGHT-77",
                        }
                    ],
                }
            },
        )
        assert patch.status_code == 200, patch.text

        # 3. 上传 SillyTavern 单条正则脚本 JSON 自动封装成插件
        st_regex = {
            "scriptName": "净化星号标记",
            "findRegex": "/\\[DEBUG\\]/g",
            "replaceString": "",
            "placement": [1, 2],
        }
        rx_imp = await client.post(
            "/api/plugins/install-file",
            headers=hdr,
            files={
                "file": (
                    "clean_debug.json",
                    json.dumps(st_regex, ensure_ascii=False).encode("utf-8"),
                    "application/json",
                )
            },
        )
        assert rx_imp.status_code == 200, rx_imp.text
        assert rx_imp.json()["plugin"]["runtimeType"] == "declarative"

        # 4. 校验 /api/plugins/slash-commands 汇总自定义指令
        cmds = await client.get("/api/plugins/slash-commands", headers=hdr)
        assert cmds.status_code == 200
        assert any(c["name"] == "/guild" for c in cmds.json()["commands"])

        # 5. 创建角色并触发 /messages/prepare，验证提示词注入与自定义宏生效
        c_res = await client.post(
            "/api/characters",
            headers=hdr,
            json={"name": "艾琳", "openingMessage": "「晚上好。」"},
        )
        assert c_res.status_code == 200
        char_id = c_res.json()["character"]["id"]
        sess = await client.get(f"/api/chats/by-character/{char_id}", headers=hdr)
        assert sess.status_code == 200
        chat_id = sess.json()["chat"]["id"]

        prep = await client.post(
            f"/api/chats/{chat_id}/messages/prepare",
            headers=hdr,
            json={
                "content": "你好 [DEBUG] 艾琳",
                "localModel": "gemini-4-hydrogen",
                "localContextLimit": 65536,
            },
        )
        assert prep.status_code == 200, prep.text
        sent_messages = prep.json()["promptMessages"]
        assert any("STARLIGHT-77" in m["content"] for m in sent_messages)
        assert all("[DEBUG]" not in m["content"] for m in sent_messages)

        # 6. 验证 prepare_cache_aware_payload 精确透传 thinking_mode / reasoning_effort / stream=False
        payload_ctrl, _ = prepare_cache_aware_payload(
            messages=[{"role": "user", "content": "hi"}],
            model="gemini-4-hydrogen",
            base_url="https://api.example.com/v1",
            temperature=0.8,
            sampling={"thinking_mode": "control", "reasoning_effort": "high", "stream": False},
        )
        assert payload_ctrl["reasoning_effort"] == "high"
        assert payload_ctrl["stream"] is False
        assert "stream_options" not in payload_ctrl

        payload_off, _ = prepare_cache_aware_payload(
            messages=[{"role": "user", "content": "hi"}],
            model="gemini-4-hydrogen",
            base_url="https://api.example.com/v1",
            temperature=0.8,
            sampling={"thinking_mode": "disable"},
        )
        assert payload_off["reasoning_effort"] == "none"
        assert payload_off["stream"] is True
