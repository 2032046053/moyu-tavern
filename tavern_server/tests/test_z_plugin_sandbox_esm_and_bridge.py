"""第三方插件沙盒深度回归测试：
1. 压缩版 ES Module（如 Ny八股去除器 `import{...}from"../../../../script.js"`）精准识别为 type="module"；
2. 经典 IIFE 脚本（如双马尾插件 `(function(){ 'use strict'; ... })();`）保持普通 script；
3. 沙盒 fetch 拦截兼容去掉前导斜杠的 `api/plugins/sandbox/.../settings.html` 与 `/api/extensions/version`；
4. 沙盒初次同步运行参数自动激活 `respectTavernSettings=False`，且 Ny八股去除器正则与避雷词真正在聊天管线生效。
"""

import io
import json
import os
from pathlib import Path
import tempfile
import uuid
import zipfile

if "DATABASE_URL" not in os.environ:
    _tmp_dir = tempfile.mkdtemp(prefix="moyu_tavern_plugin_esm_test_")
    os.environ["DATABASE_URL"] = f"sqlite:///{Path(_tmp_dir) / 'test.db'}"
    os.environ["UPLOAD_DIR"] = str(Path(_tmp_dir) / "uploads")
    os.environ["JWT_SECRET"] = "moyu-plugin-esm-test-secret-2026"

from fastapi.testclient import TestClient  # noqa: E402
import pytest  # noqa: E402

from app.core.database import Base, SessionLocal, engine, run_lightweight_migrations  # noqa: E402
from app.core.security import create_access_token, hash_password  # noqa: E402
from app.engine.plugin_engine import apply_user_plugins_to_turn  # noqa: E402
from app.main import app  # noqa: E402
from app.models.entities import User  # noqa: E402


def _create_user() -> tuple[str, dict[str, str]]:
    Base.metadata.create_all(bind=engine)
    run_lightweight_migrations()
    suffix = uuid.uuid4().hex[:8]
    with SessionLocal() as db:
        u = User(
            email=f"plgesm_{suffix}@test.local",
            password_hash=hash_password("Pass123456!"),
            nickname=f"沙盒测试_{suffix}",
            is_admin=False,
            is_active=True,
            wallet_balance=10.0,
        )
        db.add(u)
        db.commit()
        db.refresh(u)
        tok = create_access_token(u.id, token_version=u.token_version)
        return u.id, {"Authorization": f"Bearer {tok}"}


def _make_zip_bytes(files: dict[str, str]) -> bytes:
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w", zipfile.ZIP_DEFLATED) as zf:
        for rel, content in files.items():
            zf.writestr(rel, content)
    return buf.getvalue()


def test_minified_esm_ny_bagu_and_classic_iife_twintail_sandbox_and_activation():
    with TestClient(app) as client:
        user_id, headers = _create_user()

        # 1) 安装模拟真实 Ny八股去除器（压缩无空格 ESM `import{...}from"..."` + settings.html + style.css）
        ny_zip = _make_zip_bytes(
            {
                "Ny-bagu-remover/manifest.json": json.dumps(
                    {
                        "display_name": "Ny八股去除器",
                        "version": "1.0.5",
                        "author": "Ny",
                        "js": "index.js",
                        "css": "style.css",
                    },
                    ensure_ascii=False,
                ),
                "Ny-bagu-remover/index.js": (
                    'import{chat as at,eventSource as U,event_types as N,saveSettingsDebounced as ut}from"../../../../script.js";'
                    'import{extension_settings as Re,extensionTypes as W}from"../../../extensions.js";'
                    'var nt=(()=>{let t=new URL(".",import.meta.url).pathname.replace(/\\/+$/,"");return t.startsWith("/")?t.slice(1):t})();'
                    'console.log(nt,W.LOCAL);'
                ),
                "Ny-bagu-remover/settings.html": (
                    '<div class="inline-drawer" id="nybg_settings_root">'
                    '<div class="inline-drawer-toggle"><b>Ny八股去除器</b></div>'
                    '<div class="inline-drawer-content">设置面板</div></div>'
                ),
                "Ny-bagu-remover/style.css": ".nybg-settings-container{display:flex;}",
            }
        )
        up_ny = client.post(
            "/api/plugins/install-file",
            headers=headers,
            files={"file": ("Ny-bagu-remover.zip", ny_zip, "application/zip")},
        )
        assert up_ny.status_code == 200, up_ny.text
        ny_plg = up_ny.json()["plugin"]
        ny_id = ny_plg["id"]
        ny_url = ny_plg["sandboxUrl"]
        assert ny_url

        # 验证 host.html 精准使用 <script type="module"> 并包含双前缀 fetch 修复、扩展版本应答、悬浮球图标提取与合并防抖同步
        ny_host = client.get(ny_url)
        assert ny_host.status_code == 200, ny_host.text
        assert '<script type="module" src="./scripts/extensions/third-party/' in ny_host.text
        assert "urlStr.startsWith('api/plugins/sandbox/')" in ny_host.text
        assert "/api/extensions/version" in ny_host.text
        assert "autoOpenSettingsDrawers" in ny_host.text
        assert "extractRegexRulesFromSandbox" in ny_host.text
        assert "_extractFloatBallVisual" in ny_host.text
        assert "floating_ball_meta" in ny_host.text
        assert "flushMergedSettingsAndDirectives" in ny_host.text

        # 验证聊天室浮窗模式 host.html?floating=1 开启悬浮球抬升与自动展开面板标记
        sep = "&" if "?" in ny_url else "?"
        ny_float_host = client.get(f"{ny_url}{sep}floating=1")
        assert ny_float_host.status_code == 200
        assert "const IS_FLOATING_MODE = true;" in ny_float_host.text
        assert "toggle_floating_panel" in ny_float_host.text

        # 验证 settings.html 在真实沙盒路径下返回 200 + ETag，带 If-None-Match 命中 304 加速缓存
        stoken = ny_url.split("stoken=")[1]
        settings_url = f"/api/plugins/sandbox/{ny_id}/scripts/extensions/third-party/{ny_plg['slug']}/settings.html"
        settings_res = client.get(
            settings_url,
            headers={"X-Plugin-Sandbox-Token": stoken},
        )
        assert settings_res.status_code == 200
        assert "nybg_settings_root" in settings_res.text
        etag = settings_res.headers.get("etag")
        assert etag
        cached_res = client.get(
            settings_url,
            headers={"X-Plugin-Sandbox-Token": stoken, "If-None-Match": etag},
        )
        assert cached_res.status_code == 304

        # 验证 ../../../extensions.js 虚拟模块导出 extensionTypes 与 extension_settings 并开启私密缓存提速
        ext_js_res = client.get(
            f"/api/plugins/sandbox/{ny_id}/scripts/extensions.js",
            headers={"X-Plugin-Sandbox-Token": stoken},
        )
        assert ext_js_res.status_code == 200
        assert "export const extensionTypes" in ext_js_res.text
        assert "max-age=3600" in (ext_js_res.headers.get("cache-control") or "")

        # 模拟 Ny八股去除器在沙盒中保存配置与桥接的正则规则 -> 验证在聊天管线真正生效
        sync_ny = client.put(
            f"/api/plugins/sandbox/{ny_id}/state",
            headers={"X-Plugin-Sandbox-Token": stoken},
            json={
                "settings": {
                    "Ny-bagu-remover": {
                        "enabled": True,
                        "regexRules": [
                            {
                                "name": "一丝笑意",
                                "enabled": True,
                                "pattern": "嘴角勾起一丝(?:若有似无的)?笑意",
                                "flags": "g",
                                "replacement": "神色微微一松",
                            }
                        ],
                    }
                },
                "hooks": {
                    "regexRules": [
                        {
                            "id": "st_ext_rx_1",
                            "scriptName": "一丝笑意",
                            "findRegex": "/嘴角勾起一丝(?:若有似无的)?笑意/g",
                            "replaceString": "神色微微一松",
                            "placement": [2],
                            "disabled": False,
                        }
                    ]
                },
                "mergeHooks": True,
            },
        )
        assert sync_ny.status_code == 200, sync_ny.text

        # 2) 安装模拟双马尾经典 IIFE 脚本（非 ES Module）
        twintail_json = json.dumps(
            {
                "type": "script",
                "enabled": True,
                "name": "双马尾测试脚本 v5.5.22",
                "content": "(function () { 'use strict'; window.__twintail = true; })();",
            },
            ensure_ascii=False,
        ).encode("utf-8")
        up_tt = client.post(
            "/api/plugins/install-file",
            headers=headers,
            files={"file": ("twintail.json", twintail_json, "application/json")},
        )
        assert up_tt.status_code == 200, up_tt.text
        tt_plg = up_tt.json()["plugin"]
        tt_id = tt_plg["id"]
        tt_url = tt_plg["sandboxUrl"]

        tt_host = client.get(tt_url)
        assert tt_host.status_code == 200
        assert '<script src="./scripts/extensions/third-party/' in tt_host.text
        assert '<script type="module" src="./scripts/extensions/third-party/' not in tt_host.text

        # 模拟双马尾脚本首次从沙盒同步运行参数 -> 自动放行 respectTavernSettings=False
        tt_stoken = tt_url.split("stoken=")[1]
        sync_tt = client.put(
            f"/api/plugins/sandbox/{tt_id}/state",
            headers={"X-Plugin-Sandbox-Token": tt_stoken},
            json={
                "hooks": {
                    "requestOverrides": {
                        "thinkingMode": "control",
                        "reasoningEffort": "medium",
                        "antiTruncation": True,
                        "sessionIdMode": "fixed",
                    }
                },
                "mergeHooks": True,
            },
        )
        assert sync_tt.status_code == 200, sync_tt.text
        synced_state = sync_tt.json()["state"]
        # PUT /state 返回轻量负载（不携带重型 presets/chat 列表），彻底消除点击卡顿
        assert "presets" not in synced_state
        assert "chat" not in synced_state
        synced_ov = synced_state["hooks"]["requestOverrides"]
        assert synced_ov["respectTavernSettings"] is False
        assert synced_ov["thinkingMode"] == "control"
        assert synced_ov["antiTruncation"] is True

        # 3) 验证两个插件在 apply_user_plugins_to_turn 真实对话管线中同时正确生效
        with SessionLocal() as db:
            msgs, samp, applied = apply_user_plugins_to_turn(
                db,
                user_id,
                [
                    {"role": "system", "content": "你是酒馆向导。"},
                    {"role": "assistant", "content": "她嘴角勾起一丝若有似无的笑意。"},
                    {"role": "user", "content": "继续说。"},
                ],
                {"temperature": 0.8},
                char_name="小剧场角色",
                user_name="旅人",
                chat_id="chat_plg_verify_1",
            )
        assert samp.get("thinking_mode") == "control"
        assert samp.get("reasoning_effort") == "medium"
        assert samp.get("anti_truncation") is True
        assert str(samp.get("session_id") or "").startswith("moyu_")
        assert any("神色微微一松" in m["content"] for m in msgs if m["role"] == "assistant")
        assert any("一丝笑意" in m["content"] for m in msgs if m["role"] == "system")
        assert len(applied) == 2

        # 4) 验证 host.html 包含桌面端防原生弹窗闪烁护航（页面内 select 弹层、DOM tooltip、alert/open 拦截）
        #    以及精确光标滚轮 + 滚动条拖拽接管逻辑，且所有内联 JS 语法零错误
        host_html_resp = client.get(
            f"/api/plugins/sandbox/{tt_id}/host.html?stoken={tt_stoken}&theme=dark&floating=1"
        )
        assert host_html_resp.status_code == 200
        html_doc = host_html_resp.text
        for needle in (
            "moyu_select_popover",
            "moyu_dom_tooltip",
            "wheel_scroll",
            "_applyHostWheelScroll",
            "_findScrollbarHit",
            "moyu-dragging-scrollbar",
            "window.chrome?.webview?.addEventListener",
            "window.alert =",
            "window.confirm =",
            "window.prompt =",
            "window.open =",
            "_findInComposedPath",
            "_sanitizeNativePopupAttrs",
            "_openColorPopover",
            "contextmenu",
            "MutationObserver",
        ):
            assert needle in html_doc, f"host.html 缺少桌面端护航能力: {needle}"

        # 若系统安装了 node，直接对渲染后的完整内联 <script> 做真实 JS 语法校验，杜绝 f-string 转义错误
        import re
        import shutil
        import subprocess

        inline_scripts = re.findall(r"<script>\s*([\s\S]*?)\s*</script>", html_doc)
        assert inline_scripts, "未找到沙盒内联脚本"
        if shutil.which("node"):
            check_proc = subprocess.run(
                ["node", "-e", "const fs=require('fs'); new Function(fs.readFileSync(0,'utf8'));"],
                input=inline_scripts[0].encode("utf-8"),
                capture_output=True,
                timeout=15,
            )
            assert check_proc.returncode == 0, check_proc.stderr.decode("utf-8", errors="ignore")
