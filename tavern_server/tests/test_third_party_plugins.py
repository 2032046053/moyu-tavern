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


def test_remote_repo_url_resolution_mirrors_subdirs_and_single_js(monkeypatch, tmp_path):
    """验证 GitHub/Gitee/GitCode/GitLab、SSH/裸域名、子目录、镜像、单文件 JS 的远程解析与安全解压。"""
    import socket as _socket
    from app.engine import plugin_engine as pe

    monkeypatch.setattr(
        _socket,
        "getaddrinfo",
        lambda host, port, type=0: [
            (_socket.AF_INET, _socket.SOCK_STREAM, 6, "", ("140.82.121.4", int(port or 443)))
        ],
    )

    # 1. GitHub 根仓库自动支持 /zip/HEAD 默认分支（不再硬编码 main/master 导致非默认分支 404）
    cands = pe.resolve_remote_install_candidates("https://github.com/Naya1-1/Ny-bagu-remover?tab=readme-ov-file#top")
    assert cands[0] == ("https://codeload.github.com/Naya1-1/Ny-bagu-remover/zip/HEAD", "zip", "")
    assert any("/zip/refs/heads/main" in u for u, _, _ in cands)

    # 2. SSH 与省略 https:// 的主流仓库粘贴格式
    ssh_cands = pe.resolve_remote_install_candidates("git@github.com:Naya1-1/Ny-bagu-remover.git")
    assert ssh_cands[0][0] == "https://codeload.github.com/Naya1-1/Ny-bagu-remover/zip/HEAD"
    bare_cands = pe.resolve_remote_install_candidates("github.com/Naya1-1/Ny-bagu-remover/releases")
    assert bare_cands[0][0] == "https://codeload.github.com/Naya1-1/Ny-bagu-remover/zip/HEAD"

    # 3. GitHub /tree/branch/subdir 子目录
    sub_cands = pe.resolve_remote_install_candidates("https://github.com/org/monorepo/tree/dev/extensions/twintail")
    assert sub_cands[0] == ("https://codeload.github.com/org/monorepo/zip/refs/heads/dev", "zip", "extensions/twintail")

    # 4. GitHub /blob 单文件脚本 -> raw.githubusercontent.com
    blob_cands = pe.resolve_remote_install_candidates("https://github.com/org/repo/blob/main/izumi.js")
    assert blob_cands[0] == ("https://raw.githubusercontent.com/org/repo/main/izumi.js", "js", "")

    # 5. GitHub Release ZIP 资产直链优先
    rel_cands = pe.resolve_remote_install_candidates("https://github.com/org/repo/releases/download/v2.0/ext.zip")
    assert rel_cands[0] == ("https://github.com/org/repo/releases/download/v2.0/ext.zip", "zip", "")

    # 6. GitHub 加速镜像前缀解包 + 回退直连
    mir_cands = pe.resolve_remote_install_candidates("https://ghproxy.net/https://github.com/org/repo")
    assert any(u.startswith("https://ghproxy.net/https://github.com/org/repo/archive/") for u, _, _ in mir_cands)
    assert any(u == "https://codeload.github.com/org/repo/zip/HEAD" for u, _, _ in mir_cands)

    # 7. Gitee / GitCode / GitLab
    assert pe.resolve_remote_install_candidates("https://gitee.com/u/p")[0][0].startswith("https://gitee.com/u/p/repository/archive/")
    assert pe.resolve_remote_install_candidates("https://gitcode.com/u/p")[0][0].startswith("https://gitcode.com/u/p/-/archive/")
    assert pe.resolve_remote_install_candidates("https://gitlab.com/u/p/-/tree/v2/sub")[0] == (
        "https://gitlab.com/u/p/-/archive/v2/p-v2.zip",
        "zip",
        "sub",
    )

    # 8. 子目录 ZIP 解压与单文件 JS 解压
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w") as zf:
        zf.writestr("monorepo-dev/extensions/twintail/manifest.json", json.dumps({"display_name": "子目录双马尾", "js": "main.js"}))
        zf.writestr("monorepo-dev/extensions/twintail/main.js", "console.log('ok');")
    parsed_sub = pe.extract_safe_plugin_zip(buf.getvalue(), tmp_path / "sub_ext", subdir="extensions/twintail")
    assert parsed_sub["name"] == "子目录双马尾"
    assert parsed_sub["entry_js"] == "main.js"

    parsed_js = pe.extract_single_js_plugin(b"console.log('single');", tmp_path / "single_ext", filename="izumi_helper.js")
    assert parsed_js["runtime_type"] == "sillytavern_js"
    assert parsed_js["entry_js"] == "index.js"
    assert (tmp_path / "single_ext" / "index.js").is_file()


@pytest.mark.asyncio
async def test_sandbox_floating_ui_extension_types_and_preset_bridge():
    """验证 Ny八股去除器 / 泉此方等脚本所需的 extensionTypes、可见 DOM 锚点、绝对导入重写、TavernHelper 与预设读写桥。"""
    Base.metadata.create_all(bind=engine)
    transport = httpx.ASGITransport(app=app)
    async with httpx.AsyncClient(transport=transport, base_url="http://plugin3.test") as client:
        _, hdr = await _register(client, "浮窗桥测试员")

        buf = io.BytesIO()
        manifest = {
            "display_name": "Ny八股去除器",
            "js": "index.js",
            "version": "1.0.5",
            "author": "Naya1-1",
        }
        index_js = (
            "import { extensionTypes, extension_settings, getContext } from '../../../extensions.js';\n"
            "import { getPresetManager } from '/scripts/preset-manager.js';\n"
            "import _ from '../../../../lib/lodash.min.js';\n"
            "console.log(extensionTypes.THIRD_PARTY, typeof getPresetManager, typeof _.debounce);\n"
        )
        with zipfile.ZipFile(buf, "w") as zf:
            zf.writestr("Ny-bagu-remover-main/manifest.json", json.dumps(manifest, ensure_ascii=False))
            zf.writestr("Ny-bagu-remover-main/index.js", index_js)

        imp = await client.post(
            "/api/plugins/install-file",
            headers=hdr,
            files={"file": ("Ny-bagu-remover.zip", buf.getvalue(), "application/zip")},
        )
        assert imp.status_code == 200, imp.text
        plugin = imp.json()["plugin"]
        pid = plugin["id"]
        slug = plugin["slug"]
        assert plugin["supportsRequestOverrides"] is False
        assert plugin["isSettingsBackup"] is False

        stoken = parse_qs(urlparse(plugin["sandboxUrl"]).query)["stoken"][0]
        st_hdr = {"X-Plugin-Sandbox-Token": stoken}

        # 1. 核心虚拟模块必须导出 extensionTypes、preset-manager、lodash
        ext_js = await client.get(f"/api/plugins/sandbox/{pid}/scripts/extensions.js", headers=st_hdr)
        assert ext_js.status_code == 200
        assert "export const extensionTypes" in ext_js.text

        pm_js = await client.get(f"/api/plugins/sandbox/{pid}/scripts/preset-manager.js", headers=st_hdr)
        assert pm_js.status_code == 200
        assert "export const getPresetManager" in pm_js.text

        lodash_js = await client.get(f"/api/plugins/sandbox/{pid}/lib/lodash.min.js", headers=st_hdr)
        assert lodash_js.status_code == 200
        assert "debounce" in lodash_js.text

        # 2. 插件源码中的根路径 /scripts/... 导入必须自动重写为当前沙盒路径
        entry_resp = await client.get(
            f"/api/plugins/sandbox/{pid}/scripts/extensions/third-party/{slug}/index.js",
            headers=st_hdr,
        )
        assert entry_resp.status_code == 200
        assert f"/api/plugins/sandbox/{pid}/scripts/preset-manager.js" in entry_resp.text

        # 3. 浮窗模式 host.html：关键 ST 挂载锚点可见、MoyuJq.appendTo 与 TavernHelper 齐全
        host_resp = await client.get(f"{plugin['sandboxUrl']}&floating=1")
        assert host_resp.status_code == 200
        assert "window.TavernHelper" in host_resp.text
        assert "appendTo(" in host_resp.text
        assert 'id="send_form"' in host_resp.text
        assert "#moyu_virtual_st_dom { display: none" not in host_resp.text

        # 4. 沙盒预设读写接口（供泉此方等脚本同步酒馆预设）
        pr_list = await client.get(f"/api/plugins/sandbox/{pid}/presets", headers=st_hdr)
        assert pr_list.status_code == 200
        presets = pr_list.json()["presets"]
        if presets:
            target_pid = presets[0]["id"]
            upd = await client.put(
                f"/api/plugins/sandbox/{pid}/presets/{target_pid}",
                headers=st_hdr,
                json={"name": "泉此方同步预设", "sampling": {"temperature": 0.9}},
            )
            assert upd.status_code == 200, upd.text
            assert upd.json()["preset"]["name"] == "泉此方同步预设"


@pytest.mark.asyncio
async def test_settings_backup_auto_merge_and_respect_tavern_settings():
    """验证设置备份 JSON 自动合并至已安装插件，以及 respectTavernSettings 避免与酒馆自带设置重叠冲突。"""
    from app.core.database import SessionLocal
    from app.engine.plugin_engine import apply_user_plugins_to_turn

    Base.metadata.create_all(bind=engine)
    transport = httpx.ASGITransport(app=app)
    async with httpx.AsyncClient(transport=transport, base_url="http://plugin4.test") as client:
        uid, hdr = await _register(client, "防重叠验收员")

        # 1. 先安装 Ny八股去除器
        buf = io.BytesIO()
        with zipfile.ZipFile(buf, "w") as zf:
            zf.writestr(
                "manifest.json",
                json.dumps({"display_name": "Ny八股去除器", "js": "index.js", "version": "1.0.5"}, ensure_ascii=False),
            )
            zf.writestr("index.js", "console.log('ny');")
        base_imp = await client.post(
            "/api/plugins/install-file",
            headers=hdr,
            files={"file": ("ny.zip", buf.getvalue(), "application/zip")},
        )
        assert base_imp.status_code == 200
        ny_id = base_imp.json()["plugin"]["id"]

        # 2. 上传 Ny八股去除器-设置备份.json -> 自动合并到已安装的 Ny八股去除器，不再多出一个空壳插件
        backup_payload = {"enabled": True, "baguWords": ["不禁", "微微一怔"], "autoClean": True}
        merged_imp = await client.post(
            "/api/plugins/install-file",
            headers=hdr,
            files={
                "file": (
                    "Ny八股去除器-设置备份.json",
                    json.dumps(backup_payload, ensure_ascii=False).encode("utf-8"),
                    "application/json",
                )
            },
        )
        assert merged_imp.status_code == 200, merged_imp.text
        assert merged_imp.json()["mergedIntoPlugin"] is True
        assert merged_imp.json()["plugin"]["id"] == ny_id
        assert merged_imp.json()["plugin"]["settings"]["baguWords"] == ["不禁", "微微一怔"]

        # 3. 导出配置备份接口与显式导入配置备份接口
        exp_r = await client.get(f"/api/plugins/{ny_id}/export-settings", headers=hdr)
        assert exp_r.status_code == 200
        assert "微微一怔" in exp_r.json()["exportJson"]

        imp_set = await client.post(
            f"/api/plugins/{ny_id}/import-settings",
            headers=hdr,
            json={"settings": {"extraKey": 42}, "merge": True},
        )
        assert imp_set.status_code == 200
        assert imp_set.json()["plugin"]["settings"]["extraKey"] == 42
        assert imp_set.json()["plugin"]["settings"]["autoClean"] is True

        # 4. 上传未匹配到目标插件的独立设置备份 JSON -> 标记 isSettingsBackup=True 且 supportsRequestOverrides=False
        orphan_imp = await client.post(
            "/api/plugins/install-file",
            headers=hdr,
            files={
                "file": (
                    "未知脚本-设置备份.json",
                    json.dumps({"threshold": 3, "mode": "safe"}).encode("utf-8"),
                    "application/json",
                )
            },
        )
        assert orphan_imp.status_code == 200, orphan_imp.text
        assert orphan_imp.json()["mergedIntoPlugin"] is False
        orphan_plg = orphan_imp.json()["plugin"]
        assert orphan_plg["isSettingsBackup"] is True
        assert orphan_plg["supportsRequestOverrides"] is False

        # 5. respectTavernSettings=True 时绝不覆盖酒馆原生的 temperature / stream / thinking_mode
        await client.patch(
            f"/api/plugins/{ny_id}",
            headers=hdr,
            json={
                "hooks": {
                    "promptInjections": [
                        {
                            "id": "inj_clean",
                            "name": "去八股提示",
                            "position": "system_suffix",
                            "role": "system",
                            "content": "禁止重复套话",
                            "enabled": True,
                        }
                    ],
                    "requestOverrides": {
                        "respectTavernSettings": True,
                        "thinkingMode": "disable",
                        "stream": False,
                        "temperature": 0.15,
                    },
                }
            },
        )
        with SessionLocal() as db:
            msgs_respect, samp_respect, _ = apply_user_plugins_to_turn(
                db,
                uid,
                messages=[{"role": "system", "content": "base"}, {"role": "user", "content": "hi"}],
                sampling={"temperature": 0.85, "stream": True, "thinking_mode": "follow"},
                char_name="艾琳",
                user_name="旅人",
            )
            assert any("禁止重复套话" in m["content"] for m in msgs_respect)
            assert samp_respect["temperature"] == 0.85
            assert samp_respect["stream"] is True
            assert samp_respect["thinking_mode"] == "follow"

        # 显式关闭 respectTavernSettings 后，才允许接管思考/流式/温度
        await client.patch(
            f"/api/plugins/{ny_id}",
            headers=hdr,
            json={
                "hooks": {
                    "requestOverrides": {
                        "respectTavernSettings": False,
                        "thinkingMode": "disable",
                        "stream": False,
                        "temperature": 0.35,
                    }
                }
            },
        )
        with SessionLocal() as db:
            _, samp_override, _ = apply_user_plugins_to_turn(
                db,
                uid,
                messages=[{"role": "system", "content": "base"}, {"role": "user", "content": "hi"}],
                sampling={"temperature": 0.85, "stream": True, "thinking_mode": "follow"},
                char_name="艾琳",
                user_name="旅人",
            )
            assert samp_override["temperature"] == 0.35
            assert samp_override["stream"] is False
            assert samp_override["thinking_mode"] == "disable"


@pytest.mark.asyncio
async def test_tavern_helper_script_json_install_auto_heal_and_sandbox_runtime():
    """回归测试：
    1. 酒馆助手脚本 JSON（如双马尾插件 v5.5.22）正确识别为可运行沙盒脚本而非死配置备份；
    2. 旧版本误存成配置备份的数据库行自动原地升级为沙盒插件；
    3. 沙盒 host.html 注入完整酒馆助手全局 API、脚本按钮栏、classic 脚本标签与 window.parent 安全重定向。
    """
    twintail_script_json = {
        "type": "script",
        "enabled": True,
        "name": "双马尾插件 v5.5.22",
        "id": "de61d8b7-cf76-4074-b4c0-83fc38f6be10",
        "content": (
            "(function () {\n"
            "  'use strict';\n"
            "  const SCRIPT_NAME = '双马尾插件 v5.5.22';\n"
            "  const VERSION = '5.5.22';\n"
            "  const hostDoc = window.parent.document;\n"
            "  eventOn(getButtonEvent('打开双马尾设置'), () => {\n"
            "    hostDoc.getElementById('extensions_settings').innerHTML = '<div>双马尾设置面板</div>';\n"
            "  });\n"
            "})();\n"
        ),
        "info": "双马尾流式保护与面板脚本",
        "button": {
            "enabled": True,
            "buttons": [
                {"name": "打开双马尾设置", "visible": True},
            ],
        },
        "data": {"activeSlot": 1, "keepAlive": True},
    }

    async with httpx.AsyncClient(
        transport=httpx.ASGITransport(app=app),
        base_url="http://test",
    ) as client:
        uid, hdr = await _register(client, "双马尾测试玩家")

        # 1. 上传双马尾插件 JSON -> 直接识别为 sillytavern_js 沙盒插件
        imp = await client.post(
            "/api/plugins/install-file",
            headers=hdr,
            files={
                "file": (
                    "双马尾插件 v5.5.22.json",
                    json.dumps(twintail_script_json, ensure_ascii=False).encode("utf-8"),
                    "application/json",
                )
            },
        )
        assert imp.status_code == 200, imp.text
        plg = imp.json()["plugin"]
        assert plg["isSettingsBackup"] is False
        assert plg["hasSandboxUi"] is True
        assert plg["runtimeType"] == "sillytavern_js"
        assert plg["version"] == "5.5.22"
        assert plg["settings"]["keepAlive"] is True
        assert plg["sandboxUrl"]

        # 2. 验证沙盒 host.html 使用 classic <script>（非 module）且渲染酒馆助手按钮栏和全局 API
        host_res = await client.get(plg["sandboxUrl"])
        assert host_res.status_code == 200, host_res.text
        html_body = host_res.text
        assert 'id="moyu_script_buttons_bar"' in html_body
        assert "getButtonEvent" in html_body
        assert "replaceScriptButtons" in html_body
        assert "打开双马尾设置" in html_body
        assert '<script src="./scripts/extensions/third-party/' in html_body

        # 3. 验证 served index.js 中 window.parent 被安全重定向到 window.__MOYU_HOST_WINDOW__
        stoken = plg["sandboxUrl"].split("stoken=")[1]
        js_res = await client.get(
            f"/api/plugins/sandbox/{plg['id']}/scripts/extensions/third-party/{plg['slug']}/index.js?stoken={stoken}"
        )
        assert js_res.status_code == 200, js_res.text
        assert "window.__MOYU_HOST_WINDOW__.document" in js_res.text
        assert "window.parent.document" not in js_res.text

        # 4. 模拟旧版数据库里已误存为「配置备份包」的双马尾插件 -> GET /api/plugins 自动原地自愈升级
        from app.core.database import SessionLocal
        from app.models.entities import UserPlugin

        with SessionLocal() as db:
            legacy = UserPlugin(
                user_id=uid,
                slug="twintail-legacy",
                name="双马尾插件 v5.5.22",
                version="1.0.0",
                author="配置备份",
                description="旧版误判备份",
                source_type="json",
                runtime_type="declarative",
                manifest_json=json.dumps({"_isSettingsBackup": True, "type": "settings_backup"}),
                entry_js="",
                settings_json=json.dumps(twintail_script_json, ensure_ascii=False),
                hooks_json="{}",
                is_enabled=True,
            )
            db.add(legacy)
            db.commit()
            legacy_id = legacy.id

        listed = await client.get("/api/plugins", headers=hdr)
        assert listed.status_code == 200
        healed = next(p for p in listed.json()["plugins"] if p["id"] == legacy_id)
        assert healed["isSettingsBackup"] is False
        assert healed["hasSandboxUi"] is True
        assert healed["runtimeType"] == "sillytavern_js"
        assert healed["version"] == "5.5.22"
        assert healed["sandboxUrl"]


def test_context_anti_repetition_and_native_preset_purity():
    """深度回归：防止原生酒馆预设出现上下文重复、思维链灌爆、前端美化正则污染与剧情停滞。"""
    from app.engine.macro_and_status import apply_regex_scripts, clean_prompt_history
    from app.engine.preset_engine import normalize_sandbox_st_prompts, parse_imported_preset_json
    from app.engine.prompt_builder import build_tavern_messages

    # 1. clean_prompt_history 必须剥离所有历史 assistant 中的 <details> 思考规划、<tucao>、<konatan_planning~> 与 <think>
    dirty_history = [
        {"role": "user", "content": "推开隔离室的门。"},
        {
            "role": "assistant",
            "content": (
                "<details><summary>◆ 小此思考中...</summary>\n"
                "<tucao>这次通过思考了Master的指令</tucao>\n"
                "<konatan_planning~>搜索相关人物事件信息：神秘猎捕组织、禁区钥匙</konatan_planning~>\n"
                "</details>\n\n"
                "防弹玻璃门缓缓滑开，她抬起微红的眼眸望向你。\n\n"
                "<moyu_choices>{\"title\":\"选项\",\"items\":[{\"text\":\"走近\"}]}</moyu_choices>"
            ),
        },
        {"role": "user", "content": "现在是什么情况？"},
    ]
    cleaned = clean_prompt_history(dirty_history, keep_recent=4)
    ai_cleaned = cleaned[1]["content"]
    assert "小此思考中" not in ai_cleaned
    assert "konatan_planning" not in ai_cleaned
    assert "神秘猎捕组织" not in ai_cleaned
    assert "moyu_choices" not in ai_cleaned
    assert "防弹玻璃门缓缓滑开" in ai_cleaned

    # 2. for_prompt=True 绝不把未标 markdownOnly 的前端 HTML/CSS/JS 美化模板替换进模型历史
    beautify_scripts = [
        {
            "scriptName": "正文美化",
            "findRegex": "/([\\s\\S]+)/g",
            "replaceString": "<style>.card{color:red}</style><div class='card'>$1</div><script>triggerSlash('/send')</script>",
            "placement": [2],
            "markdownOnly": False,
            "promptOnly": False,
        },
        {
            "scriptName": "纯提示词清理",
            "findRegex": "/\\[草稿\\]/g",
            "replaceString": "",
            "placement": [2],
            "markdownOnly": False,
            "promptOnly": True,
        },
    ]
    prompt_text = apply_regex_scripts("她轻笑了一声。[草稿]", beautify_scripts, placement=2, for_prompt=True)
    assert "<style>" not in prompt_text
    assert "<script>" not in prompt_text
    assert "[草稿]" not in prompt_text
    assert "她轻笑了一声。" in prompt_text

    # 3. 导入自带 status/summary_format 规范的原生 ST 预设时不自动开启冲突状态栏插槽；
    #    且空 story_state="{}" 不往系统提示里硬塞「初夜 / 初遇」，世界书扫描不命中已剥离的思维链关键词！
    st_preset_json = json.dumps(
        {
            "name": "Izumi_Test",
            "prompts": [
                {
                    "identifier": "main",
                    "name": "主规则",
                    "role": "system",
                    "content": "末尾必须完整包含options、tucao、summary_format和单行status。",
                },
                {"identifier": "worldInfoBefore", "marker": True},
                {"identifier": "charDescription", "marker": True},
                {"identifier": "chatHistory", "marker": True},
                {"identifier": "worldInfoAfter", "marker": True},
            ],
            "prompt_order": [
                {
                    "character_id": 100001,
                    "order": [
                        {"identifier": "main", "enabled": True},
                        {"identifier": "worldInfoBefore", "enabled": True},
                        {"identifier": "charDescription", "enabled": True},
                        {"identifier": "chatHistory", "enabled": True},
                        {"identifier": "worldInfoAfter", "enabled": True},
                    ],
                }
            ],
        },
        ensure_ascii=False,
    )
    _, _, samp, prompts = parse_imported_preset_json(st_preset_json)
    status_slot = next(p for p in prompts if p["identifier"] == "status_bar_protocol")
    dyn_slot = next(p for p in prompts if p["identifier"] == "dynamic_status")
    assert status_slot["enabled"] is False
    assert dyn_slot["enabled"] is False

    lore_hits = []
    assembled = build_tavern_messages(
        char_name="龙娘",
        char_title="特级展品",
        system_persona="冷傲龙娘",
        user_name="旅人",
        user_persona="",
        enable_status_bar=True,
        initial_location="初始大厅",
        current_affinity=60,
        candidate_lore_entries=[
            {
                "id": "wb_trap",
                "title": "神秘猎捕组织档案",
                "keywords": "神秘猎捕组织, 禁区钥匙",
                "content": "仅在正文真正提到时才应触发的世界书条目。",
                "isConstant": False,
                "enabled": True,
            }
        ],
        history=dirty_history,
        story_state="{}",
        preset={"sampling": samp, "prompts": prompts},
        lore_hits_out=lore_hits,
    )
    joined_all = "\n".join(m["content"] for m in assembled)
    assert "结构化剧情状态档案" not in joined_all
    assert "原生状态栏输出协议" not in joined_all
    assert "神秘猎捕组织档案" not in joined_all
    assert lore_hits == []

    # 4. Gemini squash_mid_system 合并连续相邻 [System Note] 并去重
    gem_payload, _ = prepare_cache_aware_payload(
        messages=[
            {"role": "system", "content": "base"},
            {"role": "assistant", "content": "hi"},
            {"role": "system", "content": "规则A"},
            {"role": "system", "content": "规则B"},
            {"role": "system", "content": "规则A"},
            {"role": "user", "content": "玩家发言"},
        ],
        model="gemini-4-hydrogen",
        base_url="https://api.example.com/v1",
        temperature=0.85,
    )
    assert len(gem_payload["messages"]) == 4
    assert gem_payload["messages"][2]["role"] == "user"
    assert "规则A" in gem_payload["messages"][2]["content"]
    assert "规则B" in gem_payload["messages"][2]["content"]
    assert gem_payload["messages"][2]["content"].count("规则A") == 1
    assert gem_payload["messages"][3]["content"] == "玩家发言"

    # 5. 沙盒回写 ST 格式 prompts（含 chatHistory marker）时保持 chat_history 位置不错乱
    norm_sb = normalize_sandbox_st_prompts(
        [
            {"identifier": "main", "role": "system", "content": "前文规则", "enabled": True},
            {"identifier": "chatHistory", "marker": True, "enabled": True},
            {"identifier": "post_rule", "role": "system", "content": "后置规则", "enabled": True},
        ]
    )
    ids = [p["identifier"] for p in norm_sb]
    assert ids == ["main", "chat_history", "post_rule"]
