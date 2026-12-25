import io
import json
from urllib.parse import parse_qs, urlparse
import uuid
import zipfile

import httpx
import pytest

from app.core.database import Base, SessionLocal, engine
from app.engine.plugin_engine import apply_user_plugins_to_turn
from app.engine.prompt_builder import build_tavern_messages
from app.main import app
from app.models.entities import Character, ChatMessageEntity, ChatSession, User, UserPlugin
from app.services.llm_client import prepare_cache_aware_payload
from app.workers.generation_hub import GenerationHub


async def _register(client: httpx.AsyncClient, nickname: str) -> tuple[str, dict]:
    email = f"aff_{uuid.uuid4().hex[:10]}@moyu.test"
    res = await client.post(
        "/api/auth/register",
        json={"nickname": nickname, "email": email, "password": "TestPassword123!"},
    )
    assert res.status_code == 200, res.text
    token = res.json()["accessToken"]
    return res.json()["user"]["id"], {"Authorization": f"Bearer {token}"}


async def _create_char(client: httpx.AsyncClient, hdr: dict, name: str = "拍卖会主持") -> str:
    res = await client.post(
        "/api/characters",
        headers=hdr,
        json={
            "name": name,
            "title": "世界观模拟器",
            "tagline": "无需好感度的纯剧情卡",
            "systemPersona": "你负责主持拍卖会进程。",
            "openingMessage": "欢迎来到今晚的拍卖会。",
            "initialLocation": "拍卖大厅",
            "initialAffinity": 60,
            "enableStatusBar": True,
        },
    )
    assert res.status_code == 200, res.text
    return res.json()["character"]["id"]


def _make_sample_zip() -> bytes:
    buf = io.BytesIO()
    manifest = {
        "display_name": "深度沙盒桥测试插件",
        "loading_order": 40,
        "js": "index.js",
        "author": "测试作者",
        "version": "1.2.3",
    }
    with zipfile.ZipFile(buf, "w", compression=zipfile.ZIP_DEFLATED) as zf:
        zf.writestr("pkg/manifest.json", json.dumps(manifest, ensure_ascii=False))
        zf.writestr(
            "pkg/index.js",
            "import { loadWorldInfo } from '../../../world-info.js';\n"
            "import { getRegexedString } from '../../../regex/engine.js';\n"
            "console.log(typeof loadWorldInfo, typeof getRegexedString);\n",
        )
    return buf.getvalue()


@pytest.mark.asyncio
async def test_sidebar_affinity_toggle_persists_and_omits_prompt_affinity():
    """侧边栏关闭好感度系统后：数据库持久保存，且提示词状态栏与剧情工坊中彻底去除好感度字样。"""
    Base.metadata.create_all(bind=engine)
    transport = httpx.ASGITransport(app=app)
    async with httpx.AsyncClient(transport=transport, base_url="http://affinity.test") as client:
        _, hdr = await _register(client, "旅人甲")
        cid = await _create_char(client, hdr)

        init_res = await client.get(f"/api/chats/by-character/{cid}", headers=hdr)
        assert init_res.status_code == 200, init_res.text
        chat_obj = init_res.json()["chat"]
        chat_id = chat_obj["id"]
        assert chat_obj["enableAffinity"] is True

        preview_on = await client.get(
            f"/api/chats/by-character/{cid}?preview=true", headers=hdr
        )
        assert preview_on.status_code == 200
        blob_on = "\n".join(m["content"] for m in preview_on.json()["messages"])
        assert "当前好感度" in blob_on
        assert '"affinity"' in blob_on

        # 通过侧边栏设置关闭本会话好感度系统
        patch_res = await client.patch(
            f"/api/chats/{chat_id}/settings",
            headers=hdr,
            json={"enableAffinity": False},
        )
        assert patch_res.status_code == 200, patch_res.text
        assert patch_res.json()["enableAffinity"] is False

        # 重新加载会话，验证持久化生效
        reload_res = await client.get(f"/api/chats/by-character/{cid}", headers=hdr)
        assert reload_res.status_code == 200
        assert reload_res.json()["chat"]["enableAffinity"] is False

        preview_off = await client.get(
            f"/api/chats/by-character/{cid}?preview=true", headers=hdr
        )
        assert preview_off.status_code == 200
        blob_off = "\n".join(m["content"] for m in preview_off.json()["messages"])
        assert "当前好感度" not in blob_off
        assert '"affinity"' not in blob_off
        assert "当前场景：拍卖大厅" in blob_off

    # 验证 story_state 在 enable_affinity=False 时也不注入好感/affinityDelta
    msgs_story_off = build_tavern_messages(
        char_name="拍卖会主持",
        char_title="主持",
        system_persona="主持拍卖",
        user_name="旅人甲",
        user_persona="",
        enable_status_bar=True,
        enable_affinity=False,
        initial_location="拍卖大厅",
        current_affinity=60,
        candidate_lore_entries=[],
        history=[{"role": "user", "content": "开始吧"}],
        story_state={
            "enabled": True,
            "autoExtract": True,
            "variables": {"affinity": 60, "trust": 55, "stamina": 90, "gold": 500, "location": "拍卖大厅"},
        },
    )
    story_blob = "\n".join(m["content"] for m in msgs_story_off)
    assert "affinityDelta" not in story_blob
    assert "好感60" not in story_blob
    assert "信任55" in story_blob


@pytest.mark.asyncio
async def test_deep_plugin_sandbox_worldbook_chat_preset_and_host_fidelity():
    """验证第三方插件沙盒深度桥接：世界书读写、预设创建/ST position+prompt_order 编辑/切换/删除、会话消息读写与 host.html 原生抽屉能力。"""
    Base.metadata.create_all(bind=engine)
    transport = httpx.ASGITransport(app=app)
    async with httpx.AsyncClient(transport=transport, base_url="http://bridge.test") as client:
        _, hdr = await _register(client, "插件深度测试员")
        cid = await _create_char(client, hdr, name="泉此方")

        chat_res = await client.get(f"/api/chats/by-character/{cid}", headers=hdr)
        assert chat_res.status_code == 200
        opening_msg_id = chat_res.json()["messages"][0]["id"]

        imp = await client.post(
            "/api/plugins/install-file",
            headers=hdr,
            files={"file": ("deep_bridge.zip", _make_sample_zip(), "application/zip")},
        )
        assert imp.status_code == 200, imp.text
        plugin = imp.json()["plugin"]
        pid = plugin["id"]
        sandbox_url = plugin["sandboxUrl"]
        stoken = parse_qs(urlparse(sandbox_url).query)["stoken"][0]
        st_hdr = {"X-Plugin-Sandbox-Token": stoken}

        # 1. host.html 完整兼容特征检查
        host_resp = await client.get(f"{sandbox_url}&characterId={cid}")
        assert host_resp.status_code == 200
        html_text = host_resp.text
        assert ".inline-drawer-toggle" in html_text
        assert "draggable(" in html_text
        assert "0-{{lastMessageId}}" in html_text
        assert "createWorldbook:" in html_text
        assert "replaceWorldbook:" in html_text
        assert "formatAsTavernRegexedString:" in html_text
        assert "extractRuntimeDirectivesFromSandbox" in html_text

        # 虚拟 ES 模块检查（world-info / regex engine / characters）
        for mod in ("world-info.js", "regex/engine.js", "extensions/regex/engine.js", "characters.js"):
            r = await client.get(f"/api/plugins/sandbox/{pid}/scripts/{mod}", headers=st_hdr)
            assert r.status_code == 200, f"missing module {mod}"
        wi_js = (await client.get(f"/api/plugins/sandbox/{pid}/scripts/world-info.js", headers=st_hdr)).text
        assert "./worldbooks/by-name" in wi_js

        # 2. 世界书双向读写桥
        wb_create = await client.post(
            f"/api/plugins/sandbox/{pid}/worldbooks",
            headers=st_hdr,
            json={
                "name": "沙盒测试世界书",
                "entries": [
                    {
                        "uid": 1,
                        "name": "拍卖规则",
                        "enabled": True,
                        "strategy": {"type": "selective", "keys": ["硬币", "拍卖"]},
                        "position": {"type": "before_character_definition", "depth": 4, "order": 120},
                        "content": "每次加价至少十枚硬币。",
                    }
                ],
            },
        )
        assert wb_create.status_code == 200, wb_create.text
        assert wb_create.json()["entries"][0]["name"] == "拍卖规则"
        assert "1" in wb_create.json()["stEntries"]

        wb_read = await client.get(
            f"/api/plugins/sandbox/{pid}/worldbooks/by-name",
            params={"name": "沙盒测试世界书"},
            headers=st_hdr,
        )
        assert wb_read.status_code == 200
        assert wb_read.json()["entries"][0]["content"] == "每次加价至少十枚硬币。"

        wb_put = await client.put(
            f"/api/plugins/sandbox/{pid}/worldbooks/by-name",
            headers=st_hdr,
            json={
                "name": "沙盒测试世界书",
                "stEntries": {
                    "1": {
                        "uid": 1,
                        "comment": "拍卖规则（已修订）",
                        "key": ["硬币"],
                        "content": "加价上限不限。",
                        "constant": True,
                        "disable": False,
                    }
                },
            },
        )
        assert wb_put.status_code == 200
        assert wb_put.json()["entries"][0]["strategy"]["type"] == "constant"
        assert wb_put.json()["entries"][0]["content"] == "加价上限不限。"

        # 3. 预设全保真桥：创建（TavernHelper v3 position + extensions.regex_scripts）、更新（prompt_order）、切换、删除
        pr_create = await client.post(
            f"/api/plugins/sandbox/{pid}/presets",
            headers=st_hdr,
            json={
                "name": "Izumi_Custom_Test",
                "settings": {"temperature": 0.91},
                "extensions": {
                    "regex_scripts": [
                        {
                            "scriptName": "去多余空格",
                            "findRegex": "/ {2,}/g",
                            "replaceString": " ",
                            "placement": [2],
                        }
                    ]
                },
                "prompts": [
                    {
                        "id": "main",
                        "name": "主系统",
                        "role": "system",
                        "enabled": True,
                        "position": {"type": "relative", "depth": 0, "order": 10},
                        "content": "保持生动叙事。",
                    },
                    {"id": "chatHistory", "name": "历史", "marker": True, "enabled": True},
                    {
                        "id": "depth_rule",
                        "name": "深度破甲",
                        "role": "system",
                        "enabled": True,
                        "position": {"type": "in_chat", "depth": 2, "order": 20},
                        "content": "推进剧情不原地打转。",
                    },
                ],
            },
        )
        assert pr_create.status_code == 200, pr_create.text
        created_preset = pr_create.json()["preset"]
        pr_id = created_preset["id"]
        depth_item = next(p for p in created_preset["prompts"] if p["identifier"] == "depth_rule")
        assert depth_item["position"]["type"] == "in_chat"
        assert depth_item["position"]["depth"] == 2
        assert len(created_preset["extensions"]["regex_scripts"]) == 1

        # 通过 prompt_order 关闭 depth_rule
        pr_upd = await client.put(
            f"/api/plugins/sandbox/{pid}/presets/{pr_id}",
            headers=st_hdr,
            json={
                "prompts": created_preset["prompts"],
                "prompt_order": [
                    {
                        "character_id": 100001,
                        "order": [
                            {"identifier": "main", "enabled": True},
                            {"identifier": "chatHistory", "enabled": True},
                            {"identifier": "depth_rule", "enabled": False},
                        ],
                    }
                ],
            },
        )
        assert pr_upd.status_code == 200, pr_upd.text
        upd_depth = next(p for p in pr_upd.json()["preset"]["prompts"] if p["identifier"] == "depth_rule")
        assert upd_depth["enabled"] is False

        # 切换当前角色会话预设
        pr_sel = await client.post(
            f"/api/plugins/sandbox/{pid}/presets/{pr_id}/select",
            headers=st_hdr,
            json={"characterId": cid},
        )
        assert pr_sel.status_code == 200
        chat_after_sel = await client.get(f"/api/chats/by-character/{cid}", headers=hdr)
        assert chat_after_sel.json()["chat"]["presetId"] == pr_id

        # 删除用户自建预设
        pr_del = await client.delete(f"/api/plugins/sandbox/{pid}/presets/{pr_id}", headers=st_hdr)
        assert pr_del.status_code == 200

        # 4. 会话消息读写桥
        chat_get = await client.get(
            f"/api/plugins/sandbox/{pid}/chat",
            params={"characterId": cid},
            headers=st_hdr,
        )
        assert chat_get.status_code == 200
        assert len(chat_get.json()["chat"]) >= 1
        assert chat_get.json()["chat"][0]["id"] == opening_msg_id

        chat_patch = await client.patch(
            f"/api/plugins/sandbox/{pid}/chat/messages",
            headers=st_hdr,
            json={
                "characterId": cid,
                "updates": [{"id": opening_msg_id, "message": "沙盒脚本已修订本条开场白。"}],
            },
        )
        assert chat_patch.status_code == 200
        assert chat_patch.json()["updated"] == 1
        chat_get2 = await client.get(
            f"/api/plugins/sandbox/{pid}/chat",
            params={"characterId": cid},
            headers=st_hdr,
        )
        assert chat_get2.json()["chat"][0]["mes"] == "沙盒脚本已修订本条开场白。"


def test_plugin_runtime_directives_prefill_session_id_extra_body_and_bagu_words():
    """验证插件运行时指令（尾部预填充 / Session-ID / 白名单扩展参数 / 去八股词表）端到端注入上游请求。"""
    Base.metadata.create_all(bind=engine)
    with SessionLocal() as db:
        user = User(
            nickname="测试旅人",
            email=f"dir_{uuid.uuid4().hex[:10]}@moyu.test",
            password_hash="x",
        )
        db.add(user)
        db.flush()
        plugin = UserPlugin(
            user_id=user.id,
            slug="twintail-bagu-combo",
            name="双马尾与去八股联调",
            is_enabled=True,
            load_order=10,
            settings_json=json.dumps(
                {
                    "enabled": True,
                    "baguWords": ["不禁瞳孔一缩", "嘴角勾起一抹弧度"],
                },
                ensure_ascii=False,
            ),
            hooks_json=json.dumps(
                {
                    "requestOverrides": {
                        "respectTavernSettings": False,
                        "thinkingMode": "control",
                        "reasoningEffort": "medium",
                        "sessionIdMode": "fixed",
                        "assistantPrefill": "*夜雨微凉，{{char}}轻轻抬眸。*",
                        "antiTruncation": True,
                        "extraBody": {"seed": 42, "repetition_penalty": 1.08, "evil_param": 999},
                    }
                },
                ensure_ascii=False,
            ),
        )
        db.add(plugin)
        db.commit()

        msgs, samp, summary = apply_user_plugins_to_turn(
            db=db,
            user_id=user.id,
            messages=[
                {"role": "system", "content": "扮演角色"},
                {"role": "user", "content": "晚上好"},
            ],
            sampling={"temperature": 0.85},
            char_name="黑羽",
            user_name="旅人",
            chat_id="chat_fixed_demo",
        )

    assert len(summary) == 1
    assert samp["thinking_mode"] == "control"
    assert samp["reasoning_effort"] == "medium"
    assert samp["anti_truncation"] is True
    assert samp["session_id"].startswith("moyu_")
    assert samp["assistant_prefill"] == "*夜雨微凉，黑羽轻轻抬眸。*"
    assert samp["extra_body"] == {"seed": 42, "repetition_penalty": 1.08}
    assert any("不禁瞳孔一缩" in m["content"] for m in msgs)

    payload, headers = prepare_cache_aware_payload(
        messages=msgs,
        model="gpt-4o",
        base_url="https://api.example.com/v1",
        temperature=0.85,
        sampling=samp,
    )
    assert payload["messages"][-1] == {
        "role": "assistant",
        "content": "*夜雨微凉，黑羽轻轻抬眸。*",
    }
    assert headers["X-Session-Id"] == samp["session_id"]
    assert payload["seed"] == 42
    assert payload["repetition_penalty"] == 1.08
    assert "evil_param" not in payload


@pytest.mark.asyncio
async def test_generation_hub_anti_truncation_auto_continues_with_overlap_dedupe(monkeypatch):
    """开启插件抗截断后，上游触发 finish_reason=length 时自动无缝续接一次并去重衔接前缀。"""
    Base.metadata.create_all(bind=engine)
    with SessionLocal() as db:
        user = User(
            nickname="续接旅人",
            email=f"cont_{uuid.uuid4().hex[:10]}@moyu.test",
            password_hash="x",
        )
        db.add(user)
        db.flush()
        ch = Character(
            owner_id=user.id,
            name="银铃",
            title="旅伴",
            is_official=False,
        )
        db.add(ch)
        db.flush()
        sess = ChatSession(user_id=user.id, character_id=ch.id)
        db.add(sess)
        db.flush()
        msg = ChatMessageEntity(
            chat_id=sess.id,
            seq=1,
            role="assistant",
            branches_json=json.dumps([""], ensure_ascii=False),
            active_branch_index=0,
            status="generating",
        )
        db.add(msg)
        db.commit()
        uid, cid_chat, mid = user.id, sess.id, msg.id

    call_count = 0

    async def fake_stream_llm_completion(**kwargs):
        nonlocal call_count
        call_count += 1
        usage_out = kwargs.get("usage_out")
        if call_count == 1:
            if usage_out is not None:
                usage_out.update({"prompt_tokens": 100, "completion_tokens": 50, "finish_reason": "length"})
            yield "雨滴敲打着窗棂，她缓缓开口说道"
        else:
            if usage_out is not None:
                usage_out.update({"prompt_tokens": 120, "completion_tokens": 30, "finish_reason": "stop"})
            yield "缓缓开口说道：「今晚别走了。」"

    monkeypatch.setattr("app.workers.generation_hub.stream_llm_completion", fake_stream_llm_completion)

    hub = GenerationHub()
    task_state = hub.start_generation(
        message_id=mid,
        branch_index=0,
        prompt_messages=[{"role": "user", "content": "讲个故事"}],
        temperature=0.85,
        sampling={"anti_truncation": True, "max_tokens": 2048},
        user_id=uid,
        char_name="银铃",
        default_location="酒馆",
        enable_status_bar=False,
        fallback_affinity=60,
        chat_id=cid_chat,
    )
    assert task_state.bg_task is not None
    await task_state.bg_task

    assert call_count == 2
    assert task_state.finished is True
    assert task_state.display_text == "雨滴敲打着窗棂，她缓缓开口说道：「今晚别走了。」"
    assert "截断" not in task_state.display_text


@pytest.mark.asyncio
async def test_shared_plugin_library_cas_dedup_multi_user_install_isolation_and_safe_uninstall():
    """验证云端共享插件库：多用户上传自动按 SHA-256 去重共用磁盘目录、个人配置隔离、过滤配置备份与安全引用计数回收。"""
    from app.api.plugin_routes import _plugins_root_dir
    from app.models.entities import SharedPluginPackage

    Base.metadata.create_all(bind=engine)
    transport = httpx.ASGITransport(app=app)
    async with httpx.AsyncClient(transport=transport, base_url="http://library.test") as client:
        uid_a, hdr_a = await _register(client, "分享者小A")
        uid_b, hdr_b = await _register(client, "旅伴小B")
        uid_c, hdr_c = await _register(client, "旅伴小C")

        script_payload = {
            "type": "script",
            "enabled": True,
            "name": "双马尾共享库联调脚本 v5.5.22",
            "id": f"twintail_lib_{uuid.uuid4().hex[:8]}",
            "content": "(function(){ 'use strict'; const VERSION='5.5.22'; console.log(window.TavernHelper); })();",
            "button": {"enabled": True, "buttons": [{"name": "打开双马尾面板", "visible": True}]},
            "data": {"defaultSlot": 1, "apiKey": "sk-secret-must-not-leak", "__localStorage": {"private": "1"}},
        }
        raw_script_bytes = json.dumps(script_payload, ensure_ascii=False).encode("utf-8")

        # 1. 小 A 上传脚本 -> 落盘 blobs/<sha256> 并自动收录进共享插件库
        imp_a = await client.post(
            "/api/plugins/install-file",
            headers=hdr_a,
            files={"file": ("twintail_lib_demo.json", raw_script_bytes, "application/json")},
        )
        assert imp_a.status_code == 200, imp_a.text
        body_a = imp_a.json()
        pid_a = body_a["plugin"]["id"]
        pkg_id = body_a["sharedPackageId"]
        assert pkg_id
        assert body_a["deduplicatedInLibrary"] is False

        with SessionLocal() as db:
            plg_a = db.get(UserPlugin, pid_a)
            shared_pkg = db.get(SharedPluginPackage, pkg_id)
            assert plg_a is not None and shared_pkg is not None
            assert plg_a.storage_dir.startswith("blobs/")
            assert shared_pkg.storage_dir == plg_a.storage_dir
            shared_blob_rel = shared_pkg.storage_dir
            default_cfg = json.loads(shared_pkg.default_settings_json or "{}")
            assert "apiKey" not in default_cfg
            assert "__localStorage" not in default_cfg
            assert default_cfg.get("defaultSlot") == 1

        # 个人设置备份 JSON 绝不进入公开插件库
        backup_bytes = json.dumps({"myPrivateSwitch": True, "customSlot": 3}).encode("utf-8")
        bak_res = await client.post(
            "/api/plugins/install-file",
            headers=hdr_a,
            files={"file": ("私人备份-设置备份.json", backup_bytes, "application/json")},
        )
        assert bak_res.status_code == 200
        lib_check = await client.get("/api/plugins/library", headers=hdr_c)
        assert lib_check.status_code == 200
        lib_items = lib_check.json()["library"]
        assert all("私人备份" not in it["name"] for it in lib_items)
        matched_item = next(it for it in lib_items if it["id"] == pkg_id)
        assert matched_item["installsCount"] == 1
        assert matched_item["installed"] is False
        assert matched_item["canDelete"] is False
        assert matched_item["uploaderName"] == "分享者小A"

        # 2. 小 B 上传完全相同的文件 -> 自动去重复用同一份 blobs/<sha256> 目录，插件库不出现重复条目
        imp_b = await client.post(
            "/api/plugins/install-file",
            headers=hdr_b,
            files={"file": ("twintail_lib_demo_copy.json", raw_script_bytes, "application/json")},
        )
        assert imp_b.status_code == 200, imp_b.text
        assert imp_b.json()["deduplicatedInLibrary"] is True
        assert imp_b.json()["sharedPackageId"] == pkg_id
        pid_b = imp_b.json()["plugin"]["id"]

        with SessionLocal() as db:
            plg_b = db.get(UserPlugin, pid_b)
            assert plg_b is not None
            assert plg_b.storage_dir == shared_blob_rel
            same_hash_rows = db.query(SharedPluginPackage).filter(
                SharedPluginPackage.content_hash == plg_b.content_hash
            ).count()
            assert same_hash_rows == 1

        # 3. 小 C 从插件库一键安装 -> 复用同一 blobs/<sha256>，个人配置独立隔离
        inst_c = await client.post(f"/api/plugins/library/{pkg_id}/install", headers=hdr_c)
        assert inst_c.status_code == 200, inst_c.text
        assert inst_c.json()["alreadyInstalled"] is False
        plg_c_json = inst_c.json()["plugin"]
        pid_c = plg_c_json["id"]

        # 小 C 修改自己的设置不影响小 A
        patch_c = await client.patch(
            f"/api/plugins/{pid_c}",
            headers=hdr_c,
            json={"settings": {"cOnlyFlag": "isolated_c"}},
        )
        assert patch_c.status_code == 200
        detail_a = await client.get(f"/api/plugins/{pid_a}", headers=hdr_a)
        assert "cOnlyFlag" not in detail_a.json()["plugin"]["settings"]

        # 小 C 再次查插件库应显示已安装且安装次数为 3
        lib_c2 = await client.get("/api/plugins/library", headers=hdr_c)
        item_c2 = next(it for it in lib_c2.json()["library"] if it["id"] == pkg_id)
        assert item_c2["installed"] is True
        assert item_c2["installsCount"] == 3

        # 4. 引用计数安全回收校验：
        blob_abs = _plugins_root_dir() / shared_blob_rel
        assert blob_abs.is_dir()

        # 小 A 卸载自己的插件 -> 共享包与小 B/C 的文件依然完好
        assert (await client.delete(f"/api/plugins/{pid_a}", headers=hdr_a)).status_code == 200
        assert blob_abs.is_dir()
        assert (await client.get(plg_c_json["sandboxUrl"])).status_code == 200

        # 非原分享者小 C 不可移出公开插件库
        assert (await client.delete(f"/api/plugins/library/{pkg_id}", headers=hdr_c)).status_code == 403

        # 原分享者小 A 从插件库下架 -> 仍被小 B/C 引用，磁盘文件继续保留
        assert (await client.delete(f"/api/plugins/library/{pkg_id}", headers=hdr_a)).status_code == 200
        assert blob_abs.is_dir()

        # 当小 B 与小 C 也全部卸载后，零引用磁盘目录安全回收
        assert (await client.delete(f"/api/plugins/{pid_b}", headers=hdr_b)).status_code == 200
        assert blob_abs.is_dir()
        assert (await client.delete(f"/api/plugins/{pid_c}", headers=hdr_c)).status_code == 200
        assert not blob_abs.exists()

