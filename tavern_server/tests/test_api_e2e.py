import json
import os
from pathlib import Path
import struct
import tempfile
import zlib

# 在导入 app 前指向独立临时测试数据库
_tmp_dir = tempfile.mkdtemp(prefix="moyu_tavern_test_")
os.environ["DATABASE_URL"] = f"sqlite:///{Path(_tmp_dir) / 'test.db'}"
os.environ["UPLOAD_DIR"] = str(Path(_tmp_dir) / "uploads")
os.environ["JWT_SECRET"] = "moyu-unit-test-only-signing-secret-2026"

import httpx  # noqa: E402
import pytest  # noqa: E402
from app.core.database import (  # noqa: E402
    Base,
    SessionLocal,
    engine,
    run_lightweight_migrations,
)
from app.engine.card_parser import embed_chara_into_png  # noqa: E402
from app.engine.lorebook_engine import (  # noqa: E402
    activate_lorebook_entries,
    resolve_lorebook_zones,
)
from app.engine.macro_and_status import extract_clean_reply_and_status  # noqa: E402
from app.engine.model_context import infer_model_context_tokens  # noqa: E402
from app.engine.prompt_builder import build_tavern_messages  # noqa: E402
from app.main import app  # noqa: E402
from app.services.llm_client import prepare_cache_aware_payload  # noqa: E402
from app.services.seed_data import seed_defaults_if_empty  # noqa: E402


def _make_minimal_1x1_png() -> bytes:
    sig = b"\x89PNG\r\n\x1a\n"
    ihdr_data = struct.pack(">IIBBBBB", 1, 1, 8, 2, 0, 0, 0)
    ihdr = (
        struct.pack(">I", len(ihdr_data))
        + b"IHDR"
        + ihdr_data
        + struct.pack(">I", zlib.crc32(b"IHDR" + ihdr_data) & 0xFFFFFFFF)
    )
    raw_pixel = zlib.compress(b"\x00\xff\x00\x00")
    idat = (
        struct.pack(">I", len(raw_pixel))
        + b"IDAT"
        + raw_pixel
        + struct.pack(">I", zlib.crc32(b"IDAT" + raw_pixel) & 0xFFFFFFFF)
    )
    iend = (
        struct.pack(">I", 0)
        + b"IEND"
        + struct.pack(">I", zlib.crc32(b"IEND") & 0xFFFFFFFF)
    )
    return sig + ihdr + idat + iend


@pytest.fixture(scope="module", autouse=True)
def setup_test_db():
    Base.metadata.create_all(bind=engine)
    run_lightweight_migrations()
    db = SessionLocal()
    try:
        seed_defaults_if_empty(db)
    finally:
        db.close()


def test_lorebook_recursive_activation_and_status_parser():
    entries = [
        {
            "id": "1",
            "title": "星轨仪",
            "keywords": "星轨",
            "content": "观测星轨必须使用琥珀星匙开启暗门。",
            "isConstant": False,
        },
        {
            "id": "2",
            "title": "琥珀星匙",
            "keywords": "琥珀星匙",
            "content": "由占星塔初代塔主留下的信物。",
            "isConstant": False,
        },
    ]
    # 用户仅提到“星轨”，递归引擎应连锁激活词条 1 与词条 2
    activated = activate_lorebook_entries(entries, "今晚的星轨好奇怪")
    assert len(activated) == 2

    raw = (
        "<think>先思考角色反应</think>*她微微一笑。*\n「你好呀。」\n"
        '<status>{"timeText":"子夜","location":"露台","mood":"温柔","affinity":78,"innerThought":"测试独白"}</status>'
    )
    prose, status_obj = extract_clean_reply_and_status(raw)
    assert "<think>" not in prose
    assert "<status>" not in prose
    assert "「你好呀。」" in prose
    assert status_obj is not None
    assert status_obj["affinity"] == 78


def test_two_zone_static_vs_dynamic_lorebook_prompt_builder():
    candidate_entries = [
        {
            "id": "static_rule",
            "title": "墨屿铁律",
            "keywords": "常驻",
            "content": "酒馆内严禁拔剑。",
            "isConstant": True,
            "bookLoadMode": "constant",
            "bookTitle": "基础世界观书",
        },
        {
            "id": "dynamic_secret",
            "title": "地下黑市暗门",
            "keywords": "黑市, 暗门",
            "content": "轻敲吧台三下即可开启通往地下黑市的通道。",
            "isConstant": False,
            "bookLoadMode": "selective",
            "bookTitle": "黑市扩展书",
        },
    ]

    # 1. 对话未提及“黑市”时：静态区常驻词条在 messages[0]，动态区不触发
    msgs_idle = build_tavern_messages(
        char_name="黑羽 凛",
        char_title="情报屋老板",
        system_persona="冷静的情报商人",
        user_name="旅人",
        user_persona="深夜访客",
        enable_status_bar=False,
        initial_location="吧台",
        current_affinity=65,
        candidate_lore_entries=candidate_entries,
        history=[{"role": "user", "content": "今晚来一杯威士忌。"}],
    )
    assert "【静态区 · 常驻加载世界书】" in msgs_idle[0]["content"]
    assert "酒馆内严禁拔剑" in msgs_idle[0]["content"]
    assert all("地下黑市" not in m["content"] for m in msgs_idle)

    # 2. 对话提及“黑市”时：messages[0] 静态前缀完全不变（利于缓存命中），动态词条注入在最新用户消息之前
    msgs_triggered = build_tavern_messages(
        char_name="黑羽 凛",
        char_title="情报屋老板",
        system_persona="冷静的情报商人",
        user_name="旅人",
        user_persona="深夜访客",
        enable_status_bar=False,
        initial_location="吧台",
        current_affinity=65,
        candidate_lore_entries=candidate_entries,
        history=[{"role": "user", "content": "听说这里有通往黑市的门？"}],
    )
    assert msgs_triggered[0]["content"] == msgs_idle[0]["content"]
    assert msgs_triggered[-1]["role"] == "user"
    assert msgs_triggered[-2]["role"] == "system"
    assert "【动态区 · 按需触发世界书设定】" in msgs_triggered[-2]["content"]
    assert "轻敲吧台三下" in msgs_triggered[-2]["content"]

    zones = resolve_lorebook_zones(candidate_entries, "黑市")
    assert len(zones["static"]) == 1
    assert len(zones["dynamic"]) == 1

    # 验证主流模型与显式长度后缀自动识别上下文窗口
    assert infer_model_context_tokens("gemini-2.5-pro") == 1048576
    assert infer_model_context_tokens("custom-rp-512k") == 524288
    assert infer_model_context_tokens("claude-3-7-sonnet-20250219") == 200000
    assert infer_model_context_tokens("deepseek-chat") == 131072

    # 验证 KV-Cache 静态前缀字节级稳定性：好感度变化绝不改变 messages[0]
    msgs_aff60 = build_tavern_messages(
        char_name="黑羽 凛",
        char_title="情报屋老板",
        system_persona="冷静的情报商人",
        user_name="旅人",
        user_persona="深夜访客",
        enable_status_bar=True,
        initial_location="吧台",
        current_affinity=60,
        candidate_lore_entries=candidate_entries,
        history=[{"role": "user", "content": "你好"}],
    )
    msgs_aff88 = build_tavern_messages(
        char_name="黑羽 凛",
        char_title="情报屋老板",
        system_persona="冷静的情报商人",
        user_name="旅人",
        user_persona="深夜访客",
        enable_status_bar=True,
        initial_location="二楼密室",
        current_affinity=88,
        candidate_lore_entries=candidate_entries,
        history=[
            {"role": "user", "content": "你好"},
            {"role": "assistant", "content": "欢迎光临"},
            {"role": "user", "content": "聊聊黑市吧"},
        ],
    )
    assert msgs_aff60[0]["content"] == msgs_aff88[0]["content"]
    assert "好感度：88" in msgs_aff88[-2]["content"]

    # 验证 Claude / OpenRouter 自动注入 2 个显式 cache_control 断点，DeepSeek 保持纯文本前缀
    claude_payload, or_headers = prepare_cache_aware_payload(
        messages=msgs_aff88,
        model="anthropic/claude-3.7-sonnet",
        base_url="https://openrouter.ai/api/v1",
        temperature=0.8,
    )
    assert isinstance(claude_payload["messages"][0]["content"], list)
    assert claude_payload["messages"][0]["content"][0]["cache_control"] == {
        "type": "ephemeral"
    }
    assert isinstance(claude_payload["messages"][2]["content"], list)
    assert claude_payload["messages"][2]["content"][0]["cache_control"] == {
        "type": "ephemeral"
    }
    assert or_headers.get("X-Title") == "Moyu Tavern"

    ds_payload, _ = prepare_cache_aware_payload(
        messages=msgs_aff88,
        model="deepseek-chat",
        base_url="https://api.deepseek.com/v1",
        temperature=0.8,
    )
    assert isinstance(ds_payload["messages"][0]["content"], str)


@pytest.mark.asyncio
async def test_full_tavern_backend_e2e_flow(monkeypatch):
    transport = httpx.ASGITransport(app=app)
    async with httpx.AsyncClient(
        transport=transport, base_url="http://testserver"
    ) as client:
        # 1. 健康检查与统一站点图标检查
        r = await client.get("/health")
        assert r.status_code == 200
        assert r.json()["status"] == "ok"

        fav = await client.get("/favicon.png")
        assert fav.status_code == 200
        assert fav.content[:8] == b"\x89PNG\r\n\x1a\n"
        admin_fav = await client.get("/admin/favicon.png")
        assert admin_fav.status_code == 200
        assert admin_fav.content[:8] == b"\x89PNG\r\n\x1a\n"
        apple_icon = await client.get("/apple-touch-icon.png")
        assert apple_icon.status_code == 200
        assert apple_icon.content[:8] == b"\x89PNG\r\n\x1a\n"

        manifest_res = await client.get("/manifest.json")
        assert manifest_res.status_code == 200
        manifest_data = manifest_res.json()
        assert manifest_data["name"] == "墨屿酒馆"
        assert manifest_data["display"] == "standalone"
        assert manifest_data["orientation"] == "any"
        assert len(manifest_data["icons"]) >= 2

        from app.main import _enhance_ios_pwa_html

        enhanced_html = _enhance_ios_pwa_html(
            '<html><head><meta name="viewport" content="width=device-width"><title>tavern_app</title><link rel="icon" href="favicon.png"></head><body></body></html>',
            "20261207",
        )
        assert "<title>墨屿酒馆</title>" in enhanced_html
        assert "viewport-fit=cover" in enhanced_html
        assert 'name="apple-mobile-web-app-capable" content="yes"' in enhanced_html
        assert 'name="apple-mobile-web-app-title" content="墨屿酒馆"' in enhanced_html
        assert "/apple-touch-icon.png?v=20261207" in enhanced_html

        # 2. 馆长注册（首名用户自动成为管理员）与修改人设
        reg = await client.post(
            "/api/auth/register",
            json={
                "nickname": "墨屿馆长",
                "email": "curator@moyubooks.icu",
                "password": "password123",
            },
        )
        assert reg.status_code == 200
        admin_token = reg.json()["accessToken"]
        assert reg.json()["user"]["isAdmin"] is True
        admin_headers = {"Authorization": f"Bearer {admin_token}"}

        # 3. 上传真实二进制 Character Card V2 PNG 角色卡并解析入库
        v2_card = {
            "spec": "chara_card_v2",
            "spec_version": "2.0",
            "data": {
                "name": "艾莉娅",
                "creator_notes": "迷雾港湾 · 占卜酒馆老板娘",
                "description": "{{char}} 擅长塔罗占卜。",
                "first_mes": "「欢迎来到迷雾港湾，{{user}}！」",
                "tags": ["奇幻", "占卜"],
                "character_book": {
                    "entries": [
                        {
                            "comment": "塔罗牌规则",
                            "keys": ["占卜", "塔罗"],
                            "content": "每日午夜只翻三张牌。",
                            "constant": False,
                        }
                    ]
                },
            },
        }
        png_bytes = embed_chara_into_png(_make_minimal_1x1_png(), v2_card)
        imp = await client.post(
            "/api/characters/import-card",
            headers=admin_headers,
            files={"file": ("aria_card.png", png_bytes, "image/png")},
        )
        assert imp.status_code == 200
        imported_char = imp.json()["character"]
        assert imported_char["name"] == "艾莉娅"
        assert imported_char["lorebookCount"] == 1

        # 4. 馆长向世界书库上架一本附带配套角色的新书
        pub = await client.post(
            "/api/worldbooks",
            headers=admin_headers,
            json={
                "title": "深海人鱼歌剧院设定集",
                "summary": "馆长免费放送的海底歌剧院世界书",
                "entries": [
                    {
                        "title": "潮汐歌剧院",
                        "keywords": "人鱼, 歌声",
                        "content": "满月之夜浮上海面的水晶剧院。",
                        "isConstant": True,
                    }
                ],
                "bundledCharacter": {
                    "name": "洛蕾莱",
                    "title": "潮汐剧院 · 首席歌姬",
                    "openingMessage": "「听见海浪里的旋律了吗，{{user}}？」",
                },
            },
        )
        assert pub.status_code == 200
        new_book_id = pub.json()["worldbook"]["id"]

        # 5. 普通用户注册并免费下载该世界书到自己账号（自动解锁「洛蕾莱」）
        reg2 = await client.post(
            "/api/auth/register",
            json={
                "nickname": "星海旅人",
                "email": "player@moyubooks.icu",
                "password": "userpass123",
            },
        )
        assert reg2.status_code == 200
        user_token = reg2.json()["accessToken"]
        user_headers = {"Authorization": f"Bearer {user_token}"}

        dl = await client.post(
            f"/api/worldbooks/{new_book_id}/download",
            headers=user_headers,
        )
        assert dl.status_code == 200
        assert dl.json()["unlockedCharacter"]["name"] == "洛蕾莱"

        # 6. 开启聊天会话（验证 {{user}} 宏已自动替换为“星海旅人”）并发起异步 SSE 流式对话
        unlocked_char_id = dl.json()["unlockedCharacter"]["id"]
        chat_res = await client.get(
            f"/api/chats/by-character/{unlocked_char_id}",
            headers=user_headers,
        )
        assert chat_res.status_code == 200
        chat_id = chat_res.json()["chat"]["id"]
        first_msg = chat_res.json()["messages"][0]["branches"][0]
        assert "星海旅人" in first_msg

        shortcuts = "/api/quick-replies"
        added = await client.post(shortcuts, headers=user_headers, json={"content": " 把钥匙还给她。 "})
        assert added.status_code == 200
        shortcut_id = added.json()["id"]
        assert (await client.get(shortcuts, headers=user_headers)).json()["items"] == [
            {"id": shortcut_id, "content": "把钥匙还给她。"}]
        assert (await client.get(shortcuts, headers=admin_headers)).json()["items"] == []
        assert (await client.delete(f"{shortcuts}/{shortcut_id}", headers=admin_headers)).status_code == 404
        assert (await client.delete(f"{shortcuts}/{shortcut_id}", headers=user_headers)).status_code == 200
        assert (await client.get(shortcuts, headers=user_headers)).json()["items"] == []

        persona_url = f"/api/chats/{chat_id}/personas"
        created = await client.post(persona_url, headers=user_headers,
                                    json={"name": "青岚", "description": "来自北港的铜器匠"})
        assert created.status_code == 200
        persona_id = created.json()["activeId"]
        listing = await client.get(persona_url, headers=user_headers)
        assert listing.json()["activeId"] == persona_id
        assert listing.json()["personas"][0]["name"] == "青岚"
        assert (await client.get(persona_url, headers=admin_headers)).status_code == 404
        preview_url = f"/api/chats/by-character/{unlocked_char_id}?preview=true"
        preview_data = (await client.get(preview_url, headers=user_headers)).json()
        assert any("来自北港的铜器匠" in msg["content"] and "青岚" in msg["content"]
                   for msg in preview_data["messages"])
        switch_url = f"/api/chats/{chat_id}/persona"
        assert (await client.put(switch_url, headers=user_headers,
                                 json={"personaId": "missing"})).status_code == 404
        reset = await client.put(switch_url, headers=user_headers, json={"personaId": None})
        assert reset.status_code == 200
        reset_preview = (await client.get(preview_url, headers=user_headers)).json()
        assert all("来自北港的铜器匠" not in msg["content"] for msg in reset_preview["messages"])

        memory_url = f"/api/chats/{chat_id}/memory"
        edit = {"note": "双方约定次日归还铜钥匙", "expectedVersion": 0}
        saved = await client.put(memory_url, headers=user_headers, json=edit)
        assert saved.status_code == 200 and saved.json()["version"] == 1
        stale = await client.put(memory_url, headers=user_headers, json=edit)
        assert stale.status_code == 409
        forbidden = await client.put(memory_url, headers=admin_headers, json=edit)
        assert forbidden.status_code == 404
        preview = await client.get(f"/api/chats/by-character/{unlocked_char_id}?preview=true",
                                   headers=user_headers)
        assert preview.status_code == 200 and preview.json()["estimatedTokens"] > 0
        assert any(edit["note"] in item["content"] for item in preview.json()["messages"])

        from app.api import chat_routes
        draft_url = f"/api/chats/{chat_id}/memory/draft"
        assert (await client.post(draft_url, headers=admin_headers)).status_code == 404
        with monkeypatch.context() as patch:
            patch.setattr(chat_routes, "resolve_llm_credentials", lambda user: ("", "", ""))
            assert (await client.post(draft_url, headers=user_headers)).status_code == 409
            patch.setattr(chat_routes, "resolve_llm_credentials", lambda user: ("", "test", ""))

            async def draft_stream(messages, **kwargs):
                assert edit["note"] in messages[1]["content"]
                yield "<think>草稿推理</think>次日归还铜钥匙。"

            patch.setattr(chat_routes, "stream_llm_completion", draft_stream)
            draft = await client.post(draft_url, headers=user_headers)
            assert draft.status_code == 200
            assert draft.json()["note"] == "次日归还铜钥匙。" and draft.json()["version"] == 1
            assert (await client.get(preview_url, headers=user_headers)).json()["note"] == edit["note"]

            async def failed_stream(messages, **kwargs):
                raise RuntimeError("模拟上游超时")
                yield ""

            patch.setattr(chat_routes, "stream_llm_completion", failed_stream)
            assert (await client.post(draft_url, headers=user_headers)).status_code == 502
            assert (await client.get(preview_url, headers=user_headers)).json()["version"] == 1

        send_path = f"/api/chats/{chat_id}/messages"
        payload = {"content": "*推开水晶剧院的大门* 「晚上好，洛蕾莱。」"}
        retry_headers = {**user_headers, "Idempotency-Key": "same-send"}
        send_res = await client.post(send_path, headers=retry_headers, json=payload)
        assert send_res.status_code == 200
        task_id = send_res.json()["taskId"]
        replay = await client.post(send_path, headers=retry_headers, json=payload)
        assert replay.json() == send_res.json()
        assert (await client.post(send_path, headers=retry_headers, json={"content": "另一个请求"})).status_code == 409
        assert (await client.post(f"/api/chats/{chat_id}/regenerate", headers=retry_headers)).status_code == 409

        # 订阅 SSE 流直至 done 事件
        sse_body = ""
        async with client.stream(
            "GET", f"/api/tasks/{task_id}/stream?token={user_token}"
        ) as sse_resp:
            assert sse_resp.status_code == 200
            async for chunk in sse_resp.aiter_text():
                sse_body += chunk

        assert "event: done" in sse_body

        # 验证落库后的消息已剥离 <status> 并解析出结构化 statusData
        after_chat = await client.get(
            f"/api/chats/by-character/{unlocked_char_id}",
            headers=user_headers,
        )
        last_ai_msg = after_chat.json()["messages"][-1]
        assert last_ai_msg["status"] == "done"
        assert "<status>" not in last_ai_msg["branches"][0]
        assert last_ai_msg["statusData"]["affinity"] == 72

        regen_path = f"/api/chats/{chat_id}/regenerate"
        regen_headers = {**user_headers, "Idempotency-Key": "same-regen"}
        regenerated = await client.post(regen_path, headers=regen_headers)
        assert regenerated.status_code == 200
        replay = await client.post(regen_path, headers=regen_headers)
        assert replay.json() == regenerated.json()
        task = regenerated.json()["taskId"]
        assert "event: done" in (await client.get(f"/api/tasks/{task}/stream?token={user_token}")).text
        updated = (await client.get(f"/api/chats/by-character/{unlocked_char_id}", headers=user_headers)).json()
        assert len(updated["messages"]) == 3 and len(updated["messages"][-1]["branches"]) == 2

        # 7. 验证网页版管理后台 HTML 页面与管理员权限门禁
        admin_page = await client.get("/admin")
        assert admin_page.status_code == 200
        assert "墨屿酒馆 - 馆长管理后台" in admin_page.text

        forbidden_res = await client.get("/api/admin/stats", headers=user_headers)
        assert forbidden_res.status_code == 403

        stats_res = await client.get("/api/admin/stats", headers=admin_headers)
        assert stats_res.status_code == 200
        assert stats_res.json()["users"]["total"] == 2

        # 8. 管理员后台下架世界书 -> 普通用户书库立即隐藏且禁止下载；重新上架后恢复可见
        unpub_res = await client.patch(
            f"/api/admin/worldbooks/{new_book_id}/publish",
            headers=admin_headers,
            json={"isPublished": False},
        )
        assert unpub_res.status_code == 200
        assert unpub_res.json()["worldbook"]["isPublished"] is False

        user_wb_list = await client.get("/api/worldbooks", headers=user_headers)
        visible_ids = {b["id"] for b in user_wb_list.json()["worldbooks"]}
        assert new_book_id not in visible_ids

        blocked_dl = await client.post(
            f"/api/worldbooks/{new_book_id}/download",
            headers=user_headers,
        )
        assert blocked_dl.status_code == 403

        repub_res = await client.patch(
            f"/api/admin/worldbooks/{new_book_id}/publish",
            headers=admin_headers,
            json={"isPublished": True},
        )
        assert repub_res.status_code == 200
        user_wb_list_after = await client.get("/api/worldbooks", headers=user_headers)
        assert new_book_id in {b["id"] for b in user_wb_list_after.json()["worldbooks"]}

        # 9. 管理员后台用户管理：停用封禁用户 -> 登录与会话拦截 -> 重置密码并恢复启用
        player_id = reg2.json()["user"]["id"]
        ban_res = await client.patch(
            f"/api/admin/users/{player_id}",
            headers=admin_headers,
            json={"isActive": False},
        )
        assert ban_res.status_code == 200
        assert ban_res.json()["user"]["isActive"] is False

        me_after_ban = await client.get("/api/auth/me", headers=user_headers)
        assert me_after_ban.status_code == 403

        login_banned = await client.post(
            "/api/auth/login",
            json={"email": "player@moyubooks.icu", "password": "userpass123"},
        )
        assert login_banned.status_code == 403

        rst_res = await client.post(
            f"/api/admin/users/{player_id}/reset-password",
            headers=admin_headers,
            json={"newPassword": "newpassword888"},
        )
        assert rst_res.status_code == 200

        unban_res = await client.patch(
            f"/api/admin/users/{player_id}",
            headers=admin_headers,
            json={"isActive": True},
        )
        assert unban_res.status_code == 200

        relogin = await client.post(
            "/api/auth/login",
            json={"email": "player@moyubooks.icu", "password": "newpassword888"},
        )
        assert relogin.status_code == 200
        player_new_headers = {
            "Authorization": f"Bearer {relogin.json()['accessToken']}"
        }

        # 10. 独立导入 SillyTavern JSON 世界书 + 单角色绑定多本世界书（静态区常驻 + 动态区按需）
        st_json_a = (
            '{"name":"星海法则书","entries":{"0":{"uid":0,"comment":"星海公约","key":[],'
            '"constant":true,"content":"所有星舰停靠必须缴纳税金。"}}}'
        )
        st_json_b = (
            '{"name":"暗巷黑市录","entries":{"0":{"uid":0,"comment":"暗语接头","key":["黑市","接头"],'
            '"constant":false,"content":"暗号是‘今晚潮汐偏东’。"}}}'
        )
        imp_a = await client.post(
            "/api/worldbooks/import",
            headers=player_new_headers,
            json={"rawJson": st_json_a, "defaultLoadMode": "constant"},
        )
        assert imp_a.status_code == 200
        wb_a_id = imp_a.json()["worldbook"]["id"]
        assert imp_a.json()["worldbook"]["isPrivate"] is True

        imp_b = await client.post(
            "/api/worldbooks/import",
            headers=player_new_headers,
            json={"rawJson": st_json_b, "defaultLoadMode": "selective"},
        )
        assert imp_b.status_code == 200
        wb_b_id = imp_b.json()["worldbook"]["id"]

        # 私有导入的世界书出现在 /mine 中，但不会污染公共书库
        mine_res = await client.get("/api/worldbooks/mine", headers=player_new_headers)
        assert mine_res.status_code == 200
        mine_ids = {b["id"] for b in mine_res.json()["worldbooks"]}
        assert wb_a_id in mine_ids and wb_b_id in mine_ids

        pub_res = await client.get("/api/worldbooks", headers=player_new_headers)
        pub_ids = {b["id"] for b in pub_res.json()["worldbooks"]}
        assert wb_a_id not in pub_ids and wb_b_id not in pub_ids

        # 将两本世界书同时绑定到同一个角色会话，并分别设置静态常驻与动态按需触发
        bind_res = await client.put(
            f"/api/chats/{chat_id}/worldbooks",
            headers=player_new_headers,
            json={
                "bindings": [
                    {"worldbookId": wb_a_id, "enabled": True, "loadMode": "constant"},
                    {"worldbookId": wb_b_id, "enabled": True, "loadMode": "selective"},
                ],
                "enableEmbeddedLorebook": True,
            },
        )
        assert bind_res.status_code == 200
        bound = bind_res.json()["boundWorldbooks"]
        assert len(bound) == 2
        assert bound[0]["loadMode"] == "constant"
        assert bound[0]["constantCount"] == 1
        assert bound[1]["loadMode"] == "selective"
        assert bound[1]["selectiveCount"] == 1

        # 11. 验证普通用户可移除官方自带角色书（仅对自身隐藏），且可二次编辑已导入自己账号的角色书
        list_before = await client.get("/api/characters", headers=player_new_headers)
        assert list_before.status_code == 200
        official_chars = [
            c for c in list_before.json()["characters"] if not c["isCustom"]
        ]
        assert len(official_chars) >= 1
        target_official_id = official_chars[0]["id"]

        rm_official = await client.delete(
            f"/api/characters/{target_official_id}",
            headers=player_new_headers,
        )
        assert rm_official.status_code == 200
        assert rm_official.json().get("hidden") is True

        list_after_rm = await client.get("/api/characters", headers=player_new_headers)
        assert target_official_id not in {
            c["id"] for c in list_after_rm.json()["characters"]
        }
        # 其他账号（馆长）仍正常可见该官方角色
        admin_chars = await client.get("/api/characters", headers=admin_headers)
        assert target_official_id in {
            c["id"] for c in admin_chars.json()["characters"]
        }

        # 二次编辑已解锁到 player 账号下的角色书「洛蕾莱」
        edit_char = await client.patch(
            f"/api/characters/{unlocked_char_id}",
            headers=player_new_headers,
            json={
                "name": "洛蕾莱·改",
                "title": "深海潮汐剧院 · 首席歌姬（二次编辑）",
                "systemPersona": "温柔而神秘的歌姬，已由玩家二次定制人设。",
            },
        )
        assert edit_char.status_code == 200
        assert edit_char.json()["character"]["name"] == "洛蕾莱·改"
        assert "二次编辑" in edit_char.json()["character"]["title"]

        # 12. 验证普通用户上传本地相册图片（头像 / 角色立绘）
        up_img = await client.post(
            "/api/auth/upload-image",
            headers=player_new_headers,
            files={"file": ("avatar.png", _make_minimal_1x1_png(), "image/png")},
        )
        assert up_img.status_code == 200
        uploaded_url = up_img.json()["url"]
        assert uploaded_url.startswith("/uploads/img_")
        img_fetch = await client.get(uploaded_url)
        assert img_fetch.status_code == 200

        # 13. 验证会话上下文预算支持自动跟随模型及手动切换（512K / 自动）
        ctx_512k = await client.patch(
            f"/api/chats/{chat_id}/settings",
            headers=player_new_headers,
            json={"contextLimitTokens": 524288},
        )
        assert ctx_512k.status_code == 200
        assert ctx_512k.json()["contextLimitTokens"] == 524288
        assert ctx_512k.json()["autoContextLimit"] is False

        ctx_auto = await client.patch(
            f"/api/chats/{chat_id}/settings",
            headers=player_new_headers,
            json={"contextLimitTokens": 0},
        )
        assert ctx_auto.status_code == 200
        assert ctx_auto.json()["autoContextLimit"] is True
        assert (
            ctx_auto.json()["contextLimitTokens"]
            == ctx_auto.json()["modelContextLimit"]
        )

        # 14. 验证保存自定义模型渠道与列表，并仅切换模型时保留原 Key 不丢失且自动联动上下文预算
        save_llm = await client.patch(
            "/api/auth/llm-config",
            headers=player_new_headers,
            json={
                "baseUrl": "https://api.example.com/v1/",
                "apiKey": "sk-test-keep-me",
                "model": "deepseek-chat",
                "availableModels": ["deepseek-chat", "gemini-2.5-pro", "custom-512k"],
            },
        )
        assert save_llm.status_code == 200
        assert save_llm.json()["user"]["hasCustomLlm"] is True
        assert "gemini-2.5-pro" in save_llm.json()["user"]["availableLlmModels"]

        # 仅切换模型（不传 apiKey）时，原有 Key 保持存在，且会话自动匹配为 1M 上下文
        switch_llm = await client.patch(
            "/api/auth/llm-config",
            headers=player_new_headers,
            json={"model": "gemini-2.5-pro"},
        )
        assert switch_llm.status_code == 200
        assert switch_llm.json()["user"]["hasCustomLlm"] is True
        assert switch_llm.json()["user"]["customLlmModel"] == "gemini-2.5-pro"

        chat_after_switch = await client.get(
            f"/api/chats/by-character/{unlocked_char_id}",
            headers=player_new_headers,
        )
        assert chat_after_switch.status_code == 200
        assert chat_after_switch.json()["chat"]["activeModel"] == "gemini-2.5-pro"
        assert chat_after_switch.json()["chat"]["contextLimitTokens"] == 1048576

        # 15. 钱包充值 / 赠送 / 退款 / 兑换券 / 官方自带模型按缓存命中扣费全链路测试
        model_config = {
            "displayName": "官方 Claude 3.7",
            "modelName": "claude-3-7-sonnet-20250219",
            "baseUrl": "https://api.example.com/v1",
            "apiKey": "fixture-only",
            "contextLimitTokens": 200000,
            "inputPricePerM": 15.0,
            "cachedInputPricePerM": 1.5,
            "outputPricePerM": 60.0,
            "isEnabled": True,
        }
        models_url = "/api/admin/official-models"
        for missing in ("apiKey", "baseUrl"):
            rejected = await client.post(models_url, headers=admin_headers,
                                         json={**model_config, missing: " "})
            assert rejected.status_code == 400
        om_res = await client.post(models_url, headers=admin_headers, json=model_config)
        assert om_res.status_code == 200
        om_id = om_res.json()["model"]["id"]

        # 管理员后台充值 100、赠送 5、退款 20
        adj1 = await client.post(
            "/api/admin/wallet/adjust",
            headers=admin_headers,
            json={"userId": player_id, "action": "recharge", "amount": 100.0, "description": "首充"},
        )
        assert adj1.status_code == 200
        adj2 = await client.post(
            "/api/admin/wallet/adjust",
            headers=admin_headers,
            json={"userId": player_id, "action": "gift", "amount": 5.0, "description": "新人赠金"},
        )
        assert adj2.status_code == 200
        adj3 = await client.post(
            "/api/admin/wallet/adjust",
            headers=admin_headers,
            json={"userId": player_id, "action": "refund", "amount": 20.0, "description": "部分退款"},
        )
        assert adj3.status_code == 200
        assert adj3.json()["balance"] == 85.0

        # 管理员生成一张 15 元兑换券，用户兑换后余额变 100.0，重复兑换返回 409
        vch_res = await client.post(
            "/api/admin/vouchers",
            headers=admin_headers,
            json={"amount": 15.0, "count": 1, "maxUses": 2, "customCode": "MOYU-TEST2026"},
        )
        assert vch_res.status_code == 200
        redeem_ok = await client.post(
            "/api/wallet/redeem",
            headers=player_new_headers,
            json={"code": "moyu-test2026"},
        )
        assert redeem_ok.status_code == 200
        assert redeem_ok.json()["balance"] == 100.0
        redeem_dup = await client.post(
            "/api/wallet/redeem",
            headers=player_new_headers,
            json={"code": "MOYU-TEST2026"},
        )
        assert redeem_dup.status_code == 409

        # 用户切换至官方自带模型并发送对话，验证自动扣费与缓存命中记账
        sel_om = await client.post(
            "/api/wallet/select-channel",
            headers=player_new_headers,
            json={"channelMode": "official", "officialModelId": om_id},
        )
        assert sel_om.status_code == 200
        assert sel_om.json()["user"]["llmChannelMode"] == "official"

        from app.services import llm_client

        def official_reply(request):
            assert str(request.url) == "https://api.example.com/v1/chat/completions"
            assert request.headers["authorization"] == "Bearer fixture-only"
            assert json.loads(request.content)["stream"] is True
            return httpx.Response(200, text=(
                'data: {"choices":[{"delta":{"content":"official-reply"}}]}\n\n'
                'data: {"choices":[],"usage":{"prompt_tokens":1000,"completion_tokens":17,'
                '"prompt_tokens_details":{"cached_tokens":602}}}\n\n'
                'data: [DONE]\n\n'
            ))

        async with httpx.AsyncClient(transport=httpx.MockTransport(official_reply)) as upstream:
            with monkeypatch.context() as patch:
                patch.setattr(llm_client, "get_shared_http_client", lambda: upstream)
                om_send = await client.post(
                    f"/api/chats/{chat_id}/messages",
                    headers=player_new_headers,
                    json={"content": "试试官方模型的回复与计费吧"},
                )
                assert om_send.status_code == 200
                om_sse = await client.get(f"/api/tasks/{om_send.json()['taskId']}/stream",
                                          params={"token": relogin.json()["accessToken"]})
                assert om_sse.status_code == 200
                assert "event: done" in om_sse.text and "official-reply" in om_sse.text
                assert '"cost": 0.007893' in om_sse.text

        # 核验用户钱包明细与后台财务汇总（收入 100，退款 20，净收入 80，赠送+兑换券 20，且有调用扣费）
        wallet_sum = await client.get("/api/wallet/summary", headers=player_new_headers)
        assert wallet_sum.status_code == 200
        assert wallet_sum.json()["balance"] == 99.992107
        usage_txs = [
            t for t in wallet_sum.json()["transactions"] if t["txType"] == "usage"
        ]
        assert len(usage_txs) == 1
        usage_tx = usage_txs[0]
        assert usage_tx["promptTokens"] == 1000 and usage_tx["completionTokens"] == 17
        assert usage_tx["cacheHit"] and usage_tx["cachedTokens"] == 602
        assert usage_tx["amount"] == -0.007893 and usage_tx["balanceAfter"] == 99.992107

        # 同一账号保留已选的付费渠道，本地订阅发言与重生成均不应产生钱包流水。
        from app.services import chatgpt_plan

        attempts = []

        def subscription_reply(request):
            assert str(request.url) == chatgpt_plan.RESOURCE + "/responses"
            payload = json.loads(request.content)
            assert payload["model"] == "test-plan"
            assert any("本地订阅测试" in msg["content"] for msg in payload["input"])
            attempts.append(request.headers["authorization"])
            if len(attempts) == 1:
                return httpx.Response(401, json={"detail": "expired"})
            return httpx.Response(200, text=(
                'data: {"type":"response.output_text.delta","delta":"local-plan-reply"}\n\n'
                'data: {"type":"response.completed","response":{}}\n\n'
            ))

        def renew(url, data, **kwargs):
            assert url == chatgpt_plan.TOKEN_URL and data["refresh_token"] == "mock-refresh"
            return httpx.Response(200, json={"access_token": "renewed", "refresh_token": "rotated"})

        with monkeypatch.context() as patch:
            session = chatgpt_plan.PlanSession({"access_token": "dummy", "refresh_token": "mock-refresh"}, "issued")
            patch.setattr(chatgpt_plan, "_connection",
                          chatgpt_plan.LocalPlan(player_id, "test-plan", session))
            async_client = httpx.AsyncClient
            patch.setattr(httpx, "AsyncClient", lambda **kw: async_client(
                transport=httpx.MockTransport(subscription_reply), **kw))
            patch.setattr(httpx, "post", renew)
            for action, body in (("messages", {"content": "本地订阅测试"}), ("regenerate", {})):
                reply = await client.post(f"/api/chats/{chat_id}/{action}",
                                          headers=player_new_headers, json=body)
                assert reply.status_code == 200, reply.text
                stream = await client.get(f"/api/tasks/{reply.json()['taskId']}/stream",
                                          params={"token": relogin.json()["accessToken"]})
                assert "event: done" in stream.text and "local-plan-reply" in stream.text
                assert "billing_summary" not in stream.text
                assert "mock-refresh" not in stream.text and "renewed" not in stream.text
            assert attempts == ["Bearer dummy", "Bearer renewed", "Bearer renewed"]
            after = (await client.get("/api/wallet/summary", headers=player_new_headers)).json()
            assert after["balance"] == wallet_sum.json()["balance"]
            assert after["transactions"] == wallet_sum.json()["transactions"]

        fin_ov = await client.get("/api/admin/wallet/overview", headers=admin_headers)
        assert fin_ov.status_code == 200
        fin_sum = fin_ov.json()["summary"]
        assert fin_sum["totalRecharge"] == 100.0
        assert fin_sum["totalRefund"] == 20.0
        assert fin_sum["netRevenue"] == 80.0
        assert fin_sum["totalGiftAndVoucher"] == 20.0
        assert fin_sum["usageCalls"] >= 1

        # 13. 提示词预设系统：内置列表、SillyTavern JSON 导入、深度注入、导出与会话绑定
        presets_res = await client.get("/api/presets", headers=player_new_headers)
        assert presets_res.status_code == 200
        builtin_ids = {p["id"] for p in presets_res.json()["presets"]}
        assert {"preset_default", "preset_literary", "preset_cot"}.issubset(builtin_ids)

        st_preset_json = json.dumps(
            {
                "name": "ST 老玩家破甲测试预设",
                "temperature": 0.91,
                "top_p": 0.94,
                "openai_max_tokens": 3000,
                "prompts": [
                    {
                        "identifier": "main",
                        "name": "主规则",
                        "role": "system",
                        "content": "你是 {{char}}，与 {{user}} 深度扮演。",
                    },
                    {
                        "identifier": "worldInfoBefore",
                        "name": "World Info (before)",
                        "marker": True,
                    },
                    {
                        "identifier": "charDescription",
                        "name": "Char Description",
                        "marker": True,
                    },
                    {
                        "identifier": "chatHistory",
                        "name": "Chat History",
                        "marker": True,
                    },
                    {
                        "identifier": "jb_depth1",
                        "name": "后置破甲指令",
                        "role": "system",
                        "injection_position": 1,
                        "injection_depth": 1,
                        "content": "[深度1提醒：请保持 {{char}} 语气，不许说教。]",
                    },
                ],
                "prompt_order": [
                    {
                        "character_id": 100001,
                        "order": [
                            {"identifier": "main", "enabled": True},
                            {"identifier": "worldInfoBefore", "enabled": True},
                            {"identifier": "charDescription", "enabled": True},
                            {"identifier": "chatHistory", "enabled": True},
                            {"identifier": "jb_depth1", "enabled": True},
                        ],
                    }
                ],
            },
            ensure_ascii=False,
        )
        imp_preset = await client.post(
            "/api/presets/import",
            headers=player_new_headers,
            json={"rawJson": st_preset_json},
        )
        assert imp_preset.status_code == 200
        imported_p = imp_preset.json()["preset"]
        assert imported_p["name"] == "ST 老玩家破甲测试预设"
        assert imported_p["sampling"]["temperature"] == 0.91
        assert imported_p["sampling"]["max_tokens"] == 3000

        # 验证深度注入拼装与中转 system 降级兼容
        from app.engine.prompt_builder import build_tavern_messages
        from app.services.llm_client import prepare_cache_aware_payload

        assembled = build_tavern_messages(
            char_name="塞拉菲娜",
            char_title="占星师",
            system_persona="银白长发占星师",
            user_name="旅人",
            user_persona="深夜访客",
            enable_status_bar=False,
            initial_location="观测塔",
            current_affinity=65,
            candidate_lore_entries=[],
            history=[
                {"role": "assistant", "content": "欢迎来到塔顶。"},
                {"role": "user", "content": "今晚星象如何？"},
            ],
            preset=imported_p,
        )
        assert assembled[0]["role"] == "system"
        assert "深度1提醒" in assembled[-2]["content"]
        assert assembled[-1]["content"] == "今晚星象如何？"

        gem_payload, _ = prepare_cache_aware_payload(
            messages=assembled,
            model="gemini-2.5-pro",
            base_url="https://api.example.com/v1",
            temperature=0.91,
            sampling=imported_p["sampling"],
        )
        assert gem_payload["messages"][0]["role"] == "system"
        assert gem_payload["messages"][-2]["role"] == "user"
        assert "[System Note]" in gem_payload["messages"][-2]["content"]
        assert gem_payload["max_tokens"] == 3000

        # 绑定预设到当前会话并核验导出
        bind_p = await client.patch(
            f"/api/chats/{chat_id}/settings",
            headers=player_new_headers,
            json={"presetId": imported_p["id"]},
        )
        assert bind_p.status_code == 200
        assert bind_p.json()["presetId"] == imported_p["id"]
        assert bind_p.json()["temperature"] == 0.91

        exp_p = await client.get(
            f"/api/presets/{imported_p['id']}/export",
            headers=player_new_headers,
        )
        assert exp_p.status_code == 200
        assert "ST 老玩家破甲测试预设" in exp_p.json()["exportJson"]

        # 14. 管理后台统一导入解析：PNG 角色卡 / JSON 角色卡 / 纯世界书 JSON
        admin_png_res = await client.post(
            "/api/admin/worldbooks/parse-import",
            headers=admin_headers,
            files={"file": ("aria_admin_card.png", png_bytes, "image/png")},
        )
        assert admin_png_res.status_code == 200
        png_parsed = admin_png_res.json()
        assert png_parsed["sourceType"] == "png_character_card"
        assert png_parsed["coverUrl"].startswith("/uploads/admin_card_")
        assert png_parsed["bundledCharacter"]["name"] == "艾莉娅"
        assert png_parsed["bundledCharacter"]["portraitUrl"] == png_parsed["coverUrl"]
        assert png_parsed["entriesCount"] == 1
        assert png_parsed["autoGeneratedEntry"] is False

        # JSON 角色卡（不含 character_book）自动提炼 1 条核心常驻词条
        json_card_bytes = json.dumps(
            {
                "spec": "chara_card_v2",
                "spec_version": "2.0",
                "data": {
                    "name": "白夜",
                    "description": "隐居钟楼的机械师。",
                    "first_mes": "「齿轮还在转呢，{{user}}。」",
                    "tags": ["蒸汽朋克", "悬疑"],
                },
            },
            ensure_ascii=False,
        ).encode("utf-8")
        admin_json_card_res = await client.post(
            "/api/admin/worldbooks/parse-import",
            headers=admin_headers,
            files={"file": ("baiye.json", json_card_bytes, "application/json")},
        )
        assert admin_json_card_res.status_code == 200
        jc_parsed = admin_json_card_res.json()
        assert jc_parsed["sourceType"] == "json_character_card"
        assert jc_parsed["bundledCharacter"]["name"] == "白夜"
        assert jc_parsed["autoGeneratedEntry"] is True
        assert jc_parsed["entriesCount"] == 1

        # 纯 SillyTavern 世界书 JSON（entries 字典格式）
        pure_wb_bytes = json.dumps(
            {
                "name": "云端浮岛编年史",
                "entries": {
                    "0": {
                        "comment": "浮岛引力石",
                        "key": ["引力石", "浮岛"],
                        "content": "每座浮岛核心都镶嵌着古代引力晶核。",
                        "constant": False,
                        "disable": False,
                    },
                    "1": {
                        "comment": "已禁用草稿",
                        "key": ["草稿"],
                        "content": "不应被导入的禁用词条",
                        "disable": True,
                    },
                },
            },
            ensure_ascii=False,
        ).encode("utf-8")
        admin_wb_res = await client.post(
            "/api/admin/worldbooks/parse-import",
            headers=admin_headers,
            files={"file": ("cloud_island.json", pure_wb_bytes, "application/json")},
        )
        assert admin_wb_res.status_code == 200
        wb_parsed = admin_wb_res.json()
        assert wb_parsed["sourceType"] == "json_worldbook"
        assert wb_parsed["bundledCharacter"] is None
        assert wb_parsed["title"] == "云端浮岛编年史"
        assert wb_parsed["entriesCount"] == 1

        # 无角色卡元数据的普通 PNG 应返回明确 400 提示
        plain_png_res = await client.post(
            "/api/admin/worldbooks/parse-import",
            headers=admin_headers,
            files={"file": ("plain.png", _make_minimal_1x1_png(), "image/png")},
        )
        assert plain_png_res.status_code == 400
        assert "Character Card" in plain_png_res.json()["detail"]

        # 15. 站长 QQ 与官方 QQ 群配置（管理后台更新 + 前台公开实时读取）
        save_comm = await client.put(
            "/api/admin/community-contact",
            headers=admin_headers,
            json={
                "ownerQq": "2032046053",
                "ownerQqName": "墨屿馆长",
                "qqGroupNumber": "987654321",
                "qqGroupName": "墨屿酒馆官方交流群",
                "qqGroupJoinUrl": "https://qm.qq.com/q/example",
                "notice": "欢迎加群交流角色卡与世界书",
            },
        )
        assert save_comm.status_code == 200
        assert save_comm.json()["contact"]["ownerQq"] == "2032046053"

        # 普通用户无权修改
        forbid_comm = await client.put(
            "/api/admin/community-contact",
            headers=player_new_headers,
            json={"ownerQq": "111"},
        )
        assert forbid_comm.status_code == 403

        # 公开接口实时可读最新站长 QQ 与群号
        pub_comm = await client.get("/api/community/contact")
        assert pub_comm.status_code == 200
        comm_data = pub_comm.json()["contact"]
        assert comm_data["ownerQq"] == "2032046053"
        assert comm_data["qqGroupNumber"] == "987654321"
        assert comm_data["qqGroupJoinUrl"] == "https://qm.qq.com/q/example"

        # 16. 账号双重验证 (2FA / TOTP) 全链路测试
        from app.core.security import generate_totp_code

        tfa_setup = await client.post(
            "/api/auth/2fa/setup",
            headers=player_new_headers,
        )
        assert tfa_setup.status_code == 200
        tfa_secret = tfa_setup.json()["secret"]
        assert tfa_setup.json()["otpauthUri"].startswith("otpauth://totp/")

        # 用实时生成的 6 位动态码开启 2FA
        totp_now = generate_totp_code(tfa_secret)
        tfa_enable = await client.post(
            "/api/auth/2fa/enable",
            headers=player_new_headers,
            json={"code": totp_now},
        )
        assert tfa_enable.status_code == 200
        assert tfa_enable.json()["user"]["twoFactorEnabled"] is True
        backup_codes = tfa_enable.json()["backupCodes"]
        assert len(backup_codes) == 8

        # 开启 2FA 后登录应先返回 requires2fa 与临时挑战 token
        login_step1 = await client.post(
            "/api/auth/login",
            json={
                "email": "player@moyubooks.icu",
                "password": "newpassword888",
            },
        )
        assert login_step1.status_code == 200
        assert login_step1.json()["requires2fa"] is True
        challenge_tok = login_step1.json()["twoFactorToken"]

        # 临时挑战 token 绝不能直接访问正式受保护接口
        spoof_me = await client.get(
            "/api/auth/me",
            headers={"Authorization": f"Bearer {challenge_tok}"},
        )
        assert spoof_me.status_code == 401

        # 错误验证码应被拦截
        bad_verify = await client.post(
            "/api/auth/login/verify-2fa",
            json={"twoFactorToken": challenge_tok, "code": "000000"},
        )
        assert bad_verify.status_code == 401

        # 使用正确 6 位动态码完成登录
        good_verify = await client.post(
            "/api/auth/login/verify-2fa",
            json={
                "twoFactorToken": challenge_tok,
                "code": generate_totp_code(tfa_secret),
            },
        )
        assert good_verify.status_code == 200
        assert good_verify.json()["accessToken"]

        # 使用一次性备用恢复码登录（成功后该备用码立即作废，二次复用应失败）
        first_backup = backup_codes[0]
        backup_login = await client.post(
            "/api/auth/login/verify-2fa",
            json={"twoFactorToken": challenge_tok, "code": first_backup},
        )
        assert backup_login.status_code == 200
        assert backup_login.json()["usedBackupCode"] is True
        assert backup_login.json()["remainingBackupCodes"] == 7

        reuse_backup = await client.post(
            "/api/auth/login/verify-2fa",
            json={"twoFactorToken": challenge_tok, "code": first_backup},
        )
        assert reuse_backup.status_code == 401

        # 关闭 2FA（需当前密码 + 动态码）
        disable_res = await client.post(
            "/api/auth/2fa/disable",
            headers=player_new_headers,
            json={
                "password": "newpassword888",
                "code": generate_totp_code(tfa_secret),
            },
        )
        assert disable_res.status_code == 200
        assert disable_res.json()["user"]["twoFactorEnabled"] is False

        # 17. 注册选择性别（female）与金发帅哥应用图标路由检查
        reg_female = await client.post(
            "/api/auth/register",
            json={
                "nickname": "星月少女",
                "email": "girl@moyubooks.icu",
                "password": "girlpassword123",
                "gender": "female",
            },
        )
        assert reg_female.status_code == 200
        assert reg_female.json()["user"]["gender"] == "female"

        prince_icon_res = await client.get("/app-icon-prince.jpg")
        assert prince_icon_res.status_code == 200
        assert len(prince_icon_res.content) > 1000

        # 18. 世界书库男女板块隔离测试（已有存量默认为男生板块；女生板块仅女生可见）
        female_headers = {
            "Authorization": f"Bearer {reg_female.json()['accessToken']}"
        }
        create_female_wb = await client.post(
            "/api/admin/worldbooks",
            headers=admin_headers,
            json={
                "title": "玫瑰公爵庄园编年史",
                "summary": "女生向专属乙游世界书",
                "targetGender": "female",
                "entries": [
                    {
                        "title": "绯夜古堡",
                        "keywords": "古堡, 公爵",
                        "content": "午夜钟声敲响时玫瑰盛开。",
                        "isConstant": True,
                    }
                ],
                "isPublished": True,
            },
        )
        assert create_female_wb.status_code == 200
        female_wb_id = create_female_wb.json()["worldbook"]["id"]
        assert create_female_wb.json()["worldbook"]["targetGender"] == "female"

        # 女生账号查询书库：能看到女生板块的书，不会看到男生板块存量书
        girl_books = await client.get("/api/worldbooks", headers=female_headers)
        assert girl_books.status_code == 200
        girl_ids = {b["id"] for b in girl_books.json()["worldbooks"]}
        assert female_wb_id in girl_ids
        assert new_book_id not in girl_ids

        # 将 player 切换为男生账号后查询书库：能看到男生板块存量书，看不到女生板块的书
        set_male = await client.patch(
            "/api/auth/me",
            headers=player_new_headers,
            json={"gender": "male"},
        )
        assert set_male.status_code == 200
        male_books = await client.get("/api/worldbooks", headers=player_new_headers)
        assert male_books.status_code == 200
        male_ids = {b["id"] for b in male_books.json()["worldbooks"]}
        assert new_book_id in male_ids
        assert female_wb_id not in male_ids



def test_history_cleanup_and_worldbook_budget():
    from app.engine.macro_and_status import clean_prompt_history
    old = "铜钥匙仍在。<status>旧状态</status>"
    history = [{"role": "assistant", "content": old}] * 5
    cleaned = clean_prompt_history(history)
    assert cleaned[0]["content"] == "铜钥匙仍在。"
    assert cleaned[-1]["content"] == old and history[0]["content"] == old
    entries = [{"constant": True, "content": "过长的剧情设定"},
               {"constant": True, "content": "钥匙"}]
    zones = resolve_lorebook_zones(entries, "", max_static_chars=2)
    assert [item["content"] for item in zones["static"]] == ["钥匙"]



@pytest.mark.parametrize(("key", "message", "matched"), [
    (r"/Key\d+/", "Key42", True),
    (r"/Key\d+/", "key42", False),
    (r"/Key\d+/i", "key42", True),
    ("/[/i", "钥匙", False),
    ("KEY", "key42", True),
])
def test_worldbook_regex_keyword(key, message, matched):
    zones = resolve_lorebook_zones([{"key": [key], "content": "已触发"}], message)
    assert bool(zones["dynamic"]) is matched



def test_imported_card_regex_is_prompt_only():
    from app.engine.macro_and_status import card_prompt_filters, clean_prompt_history
    rule = {"promptOnly": True, "placement": [2], "findRegex": "/secret/gi", "replaceString": ""}
    history = [{"role": role, "content": "正文 Secret secret"} for role in ("assistant", "user")]
    card = {"data": {"extensions": {"regex_scripts": [rule]}}}
    filters = card_prompt_filters(json.dumps(card))
    assert clean_prompt_history(history, filters=filters) == [
        {"role": "assistant", "content": "正文"}, history[1]]
    assert history[0]["content"] == "正文 Secret secret"
    rule["promptOnly"] = False
    assert card_prompt_filters(json.dumps(card)) == []



def test_worldbook_priority_override():
    cards = [{"title": "港口", "constant": True, "content": "废港", "bookPriority": 50},
             {"title": "港口", "constant": True, "content": "新港", "bookPriority": 100}]
    for entries in (cards, cards[::-1]):
        assert resolve_lorebook_zones(entries, "")["static"] == [cards[1]]
    cards[1]["enabled"] = False
    assert resolve_lorebook_zones(cards, "")["static"] == [cards[0]]



def test_long_history_recall_uses_current_branch_and_budget():
    from app.engine.history_memory import build_history_memory
    old = [{"role": "user", "content": "我把铜钥匙交给了青岚。"}]
    old.extend({"role": "assistant", "content": f"今天是第{i}天。"} for i in range(45))
    excerpt = build_history_memory(old, "铜钥匙在谁那里？", 400)
    assert "我把铜钥匙交给了青岚。" in excerpt and len(excerpt) <= 400
    old[0]["content"] = "我把铜钥匙交给了小雪。"
    revised = build_history_memory(old, "铜钥匙在谁那里？", 400)
    assert "小雪" in revised and "青岚" not in revised
    assert build_history_memory(old, "", 80) == ""
    del old[0]
    assert "铜钥匙" not in build_history_memory(old, "铜钥匙", 400)


def test_overflow_recall_reaches_prompt_without_replacing_manual_note():
    history = [{"role": "user", "content": "我把铜钥匙交给了青岚。"}]
    history.extend({"role": "assistant", "content": "雨落在窗外。" * 90} for _ in range(16))
    history.append({"role": "user", "content": "铜钥匙呢？"})
    args = dict(char_name="洛蕾莱", char_title="", system_persona="", user_name="旅人",
                user_persona="", enable_status_bar=False, initial_location="", current_affinity=0,
                candidate_lore_entries=[], memory_note="明早见面", max_context_chars=2600)
    output = build_tavern_messages(history=history, **args)
    text = "\n".join(m["content"] for m in output)
    assert all(fragment in text for fragment in ("明早见面", "铜钥匙交给了青岚", "较早剧情摘录", "铜钥匙呢"))
    assert not any("与当前发言相关的旧对话" in m["content"] for m in build_tavern_messages(history=history[-1:], **args))



def test_concurrent_voucher_and_wallet_updates():
    from concurrent.futures import ThreadPoolExecutor
    from threading import Barrier
    from fastapi import HTTPException
    from sqlalchemy import select
    from app.api import admin_routes as admin, wallet_routes as wallet
    from app.models.entities import RedeemVoucher, User, VoucherRedemption, WalletTransaction

    with SessionLocal.begin() as db:
        users = [User(email=f"race-{n}@example.test", nickname="旅人", password_hash="test",
                      wallet_balance=0.000009) for n in range(4)]
        last = RedeemVoucher(code="LAST", amount=1.000001, max_uses=1)
        shared = RedeemVoucher(code="SHARED", amount=0.000007, max_uses=4)
        db.add_all([*users, last, shared])
        db.flush()
        ids = [u.id for u in users]
        last_id, shared_id = last.id, shared.id

    def race(operations):
        barrier = Barrier(len(operations), timeout=10)

        def run(operation):
            uid, action, amount = operation
            with SessionLocal() as db:
                user = db.get(User, uid)
                barrier.wait()  # 所有会话均已读到同一个初始余额
                try:
                    if amount is None:
                        result = wallet.redeem_voucher_code(wallet.RedeemVoucherRequest(code=action), user, db)
                        assert result["user"]["walletBalance"] == result["balance"]
                    else:
                        req = admin.AdminWalletAdjustRequest(userId=uid, action=action, amount=amount)
                        result = admin.admin_adjust_user_wallet(req, user, db)
                    assert result["balance"] == result["transaction"]["balanceAfter"]
                    return 200
                except HTTPException as exc:
                    return exc.status_code

        with ThreadPoolExecutor(max_workers=len(operations)) as pool:
            return sorted(pool.map(run, operations))

    assert race([(uid, "LAST", None) for uid in ids[1:]]) == [200, 400, 400]
    uid = ids[0]
    assert race([(uid, "SHARED", None)] * 3 + [(uid, "recharge", 1), (uid, "gift", 0.000003)]) == [
        200, 200, 200, 409, 409
    ]
    assert race([(uid, "refund", 1)] * 2) == [200, 400]
    assert race([(uid, "recharge", 0.0000001)]) == [400]
    with SessionLocal() as db:
        assert db.get(RedeemVoucher, last_id).used_count == db.get(RedeemVoucher, shared_id).used_count == 1
        claims = db.scalars(select(VoucherRedemption).where(
            VoucherRedemption.voucher_id.in_([last_id, shared_id]))).all()
        assert len(claims) == 2
        assert db.get(User, uid).wallet_balance == 0.000019
        ledger = db.scalars(select(WalletTransaction).where(WalletTransaction.user_id == uid)
                            .order_by(WalletTransaction.created_at)).all()
        assert len(ledger) == 4
        balance = 0.000009
        for tx in ledger:
            balance = round(balance + tx.amount, 6)
            assert tx.balance_after == balance


@pytest.fixture
def official_generation():
    import uuid
    from app.models.entities import ChatMessageEntity, OfficialModel, User
    from app.workers.generation_hub import GenerationHub

    with SessionLocal.begin() as db:
        user = User(email=f"{uuid.uuid4().hex}@example.test", nickname="旅人", password_hash="test",
                    wallet_balance=1)
        model = OfficialModel(display_name="原报价", model_name="test", api_key="fixture",
                              base_url="https://example.test", input_price_per_m=10,
                              cached_input_price_per_m=2, output_price_per_m=1000)
        msg = ChatMessageEntity(chat_id=uuid.uuid4().hex, seq=1, role="assistant",
                                branches_json='["初稿", ""]', active_branch_index=1, status="generating")
        db.add_all([user, model, msg])
        db.flush()
        return GenerationHub(), dict(
            message_id=msg.id, branch_index=1, prompt_messages=[], temperature=1,
            sampling={"max_tokens": 100}, user_id=user.id, char_name="角色",
            default_location="", enable_status_bar=False, fallback_affinity=0,
            official_model_id=model.id,
        )


@pytest.mark.asyncio
@pytest.mark.parametrize("empty_key", [True, False])
async def test_official_demo_never_bills(monkeypatch, official_generation, empty_key):
    from sqlalchemy import select
    from app.models.entities import ChatMessageEntity, OfficialModel, User, WalletHold, WalletTransaction

    hub, args = official_generation
    if empty_key:
        # 模拟升级前遗留的已启用付费空密钥模型，实际走本地演示回复。
        with SessionLocal.begin() as db:
            db.get(OfficialModel, args["official_model_id"]).api_key = " "
    else:
        async def fallback(**kwargs):
            with SessionLocal() as db:
                assert db.get(User, args["user_id"]).wallet_balance == 0.9
            kwargs["usage_out"].update(is_demo=True, completion_tokens=80)
            yield "演示回复"
        monkeypatch.setattr("app.workers.generation_hub.stream_llm_completion", fallback)
    state = hub.start_generation(**args)
    await state.bg_task
    assert state.finished and not state.error and state.billing is None
    with SessionLocal() as db:
        assert db.get(ChatMessageEntity, state.message_id).status == "done"
        assert db.get(User, state.owner_id).wallet_balance == 1
        assert db.get(WalletHold, state.task_id) is None
        assert db.scalar(select(WalletTransaction).where(WalletTransaction.user_id == state.owner_id)) is None


@pytest.mark.asyncio
async def test_generation_freezes_prices_before_scheduling(monkeypatch, official_generation):
    from sqlalchemy import select
    from app.models.entities import OfficialModel, User, WalletHold, WalletTransaction

    hub, args = official_generation

    async def upstream(**kwargs):
        with SessionLocal.begin() as db:
            db.delete(db.get(OfficialModel, args["official_model_id"]))
        kwargs["usage_out"].update(prompt_tokens=10, cached_tokens=50, completion_tokens=5,
                                   cache_write_tokens=-2)
        yield "按原报价"

    monkeypatch.setattr("app.workers.generation_hub.stream_llm_completion", upstream)
    state = hub.start_generation(**args)
    with SessionLocal.begin() as db:
        model = db.get(OfficialModel, args["official_model_id"])
        model.display_name, model.output_price_per_m = "新报价", 9000
    await state.bg_task
    assert not state.error and state.billing["modelName"] == "原报价"
    assert state.billing["cost"] == 0.00502
    with SessionLocal() as db:
        tx = db.scalar(select(WalletTransaction).where(WalletTransaction.user_id == state.owner_id))
        assert tx.reserved_amount == 0.1 and tx.refunded_amount == 0.09498
        assert tx.cached_tokens == tx.prompt_tokens == 10 and tx.cache_write_tokens == 0
        assert db.get(User, state.owner_id).wallet_balance == 0.99498
        assert db.get(WalletHold, state.task_id) is None


@pytest.mark.asyncio
@pytest.mark.parametrize("stale", [True, False])
async def test_generation_stale_branch_or_failed_settlement(monkeypatch, official_generation, stale):
    from sqlalchemy import select
    from app.models.entities import ChatMessageEntity, User, WalletHold, WalletTransaction

    hub, args = official_generation

    async def upstream(**kwargs):
        if stale:
            with SessionLocal.begin() as db:
                msg = db.get(ChatMessageEntity, args["message_id"])
                msg.active_branch_index = 2
                msg.branches_json = '["初稿", "", "新分支"]'
                msg.status = "done"
        kwargs["usage_out"].update(completion_tokens=5)
        yield "过期回复"

    settle = hub.charge_official_usage

    def fail_after_flush(**kwargs):
        settle(**kwargs)
        kwargs["db"].flush()
        raise ValueError("结算失败")

    monkeypatch.setattr("app.workers.generation_hub.stream_llm_completion", upstream)
    if not stale:
        monkeypatch.setattr(hub, "charge_official_usage", fail_after_flush)
    state = hub.start_generation(**args)
    await state.bg_task
    assert state.error and state.billing is None
    with SessionLocal() as db:
        msg = db.get(ChatMessageEntity, state.message_id)
        if stale:
            assert msg.status == "done" and msg.active_branch_index == 2
            assert json.loads(msg.branches_json) == ["初稿", "", "新分支"]
        else:
            assert msg.status == "error" and "结算失败" in state.error
        assert "过期回复" not in msg.branches_json
        assert db.get(User, state.owner_id).wallet_balance == 1
        assert db.get(WalletHold, state.task_id) is None
        assert db.scalar(select(WalletTransaction).where(
            WalletTransaction.user_id == state.owner_id, WalletTransaction.tx_type == "usage")) is None


def test_concurrent_usage_retry_charges_only_available_balance():
    from concurrent.futures import ThreadPoolExecutor
    from sqlalchemy import select
    from app.models.entities import User, OfficialModel, WalletTransaction
    from app.workers.generation_hub import generation_hub

    with SessionLocal() as db:
        user = User(email="wallet-test@example.test", password_hash="test", nickname="旅人",
                    wallet_balance=1.5)
        model = OfficialModel(display_name="测试模型", model_name="test", base_url="https://example.test", api_key="fixture",
                              input_price_per_m=1.0, output_price_per_m=1.0)
        db.add_all([user, model])
        db.commit()
        user_id, model_id = user.id, model.id

    def settle(request_id):
        with SessionLocal() as db:
            return generation_hub.charge_official_usage(
                db=db, user=db.get(User, user_id), official_model=db.get(OfficialModel, model_id),
                request_id=request_id, prompt_messages=[], raw_completion="正文",
                usage_out={"prompt_tokens": 1000000, "completion_tokens": 0})

    with ThreadPoolExecutor(max_workers=4) as pool:
        receipts = list(pool.map(settle, ("first", "first", "second", "second")))
    assert receipts[0] == receipts[1] and receipts[2] == receipts[3]
    assert receipts[0]["completionTokens"] == 0
    with SessionLocal() as db:
        assert db.get(User, user_id).wallet_balance == 0
        ledger = db.scalars(select(WalletTransaction).where(WalletTransaction.user_id == user_id)).all()
        assert len(ledger) == 2 and sum(row.amount for row in ledger) == -1.5



def test_wallet_hold_settle_cancel_and_restart_recovery():
    from datetime import datetime, timedelta, timezone
    from app.models.entities import User, OfficialModel, WalletHold
    from app.services.wallet_holds import reserve, release_hold, recover_expired
    from app.workers.generation_hub import generation_hub
    with SessionLocal() as db:
        user = User(email="hold@example.test", password_hash="test", nickname="旅人", wallet_balance=1)
        model = OfficialModel(display_name="测试", model_name="test", base_url="https://example.test", api_key="fixture",
                              input_price_per_m=0, cached_input_price_per_m=0, output_price_per_m=1000)
        db.add_all([user, model])
        db.commit()
        uid, mid = user.id, model.id
        assert reserve(db, uid, "hold-a", model, [], 800)
        assert user.wallet_balance == pytest.approx(.2)
        with pytest.raises(ValueError):
            reserve(db, uid, "hold-b", model, [], 800)
        args = dict(db=db, request_id="hold-a", held=True, user=user, official_model=model,
                    prompt_messages=[], raw_completion="", usage_out={"completion_tokens":300})
        receipt = generation_hub.charge_official_usage(**args)
        assert receipt["cost"] == .3 and user.wallet_balance == pytest.approx(.7)
        assert generation_hub.charge_official_usage(**args) == receipt
        assert reserve(db, uid, "cancel", model, [], 500)
        assert release_hold(db, uid, "cancel") == 1
        assert release_hold(db, uid, "cancel") == 0
        db.commit()
        assert user.wallet_balance == pytest.approx(.7)
        assert reserve(db, uid, "restart", model, [], 500)
        expired = datetime.now(timezone.utc) - timedelta(seconds=1)
        db.get(WalletHold, "restart").expires_at = expired
        db.add(WalletHold(request_id="orphan", user_id="deleted", amount=1, expires_at=expired))
        db.commit()
    with SessionLocal() as db:
        assert recover_expired(db) == 2 and recover_expired(db) == 0
        assert db.get(WalletHold, "orphan") is None
        assert db.get(User, uid).wallet_balance == pytest.approx(.7)



def test_persistent_rolling_archive_tracks_current_source():
    from app.services.rolling_memory import rolling_memory
    from app.models.entities import ArchivedMemoryBlock
    history = [{"role":"user", "content":"青岚约定明早归还铜钥匙。"}]
    history += [{"role":"assistant", "content":"窗外下着小雨。"} for _ in range(59)]
    with SessionLocal() as db:
        assert rolling_memory(db, "memory-test", history[:59]) == ""
        first = rolling_memory(db, "memory-test", history)
        assert "青岚" in first
    with SessionLocal() as db:
        row = db.get(ArchivedMemoryBlock, ("memory-test", 0))
        digest = row.source_digest
        assert rolling_memory(db, "memory-test", history) == first
        history[0]["content"] = "小雪约定明早归还铜钥匙。"
        revised = rolling_memory(db, "memory-test", history)
        assert "小雪" in revised and "青岚" not in revised
        assert db.get(ArchivedMemoryBlock, ("memory-test", 0)).source_digest != digest
        assert rolling_memory(db, "memory-test", history[1:]) == ""


@pytest.mark.asyncio
async def test_generation_abort_before_worker_and_replay_expiration(monkeypatch):
    from app.workers.generation_hub import GenerationHub, GenerationTaskState

    hub = GenerationHub()
    hub._replay_limit = 1
    writes = []
    monkeypatch.setattr(hub, "_persist_message", lambda **kw: writes.append(kw["msg_status"]))
    active = GenerationTaskState("active", "message", 0)
    hub._tasks["active"] = active
    for task_id in ("first", "second"):
        state = hub.start_generation(message_id="message", branch_index=0, prompt_messages=[],
                                     temperature=1.0, user_id="user", char_name="角色",
                                     default_location="", enable_status_bar=False,
                                     fallback_affinity=0, task_id=task_id)
        worker = state.bg_task
        assert hub.abort_task(task_id)
        await worker
        frames = [frame async for frame in hub.subscribe_sse(task_id)]
        assert state.finished and state.aborted and len(frames) == 1 and "event: done" in frames[0]
    assert writes == ["aborted", "aborted"]
    assert hub.get_task("first") is None
    hub._replay_seconds = 0
    assert hub.get_task("second") is None
    assert hub.get_task("active") is active


@pytest.mark.asyncio
async def test_generation_slow_subscriber_and_error_replay():
    import asyncio
    from app.workers.generation_hub import GenerationHub, GenerationTaskState

    hub = GenerationHub()
    state = GenerationTaskState("task", "message", 0)
    hub._tasks[state.task_id] = state
    queue = asyncio.Queue(maxsize=2)
    state.subscribers.append(queue)
    for content in ("甲", "甲乙", "甲乙丙"):
        await hub._broadcast(state, "chunk", {"delta": content[-1], "content": content})
    assert queue.get_nowait() == ("snapshot", {"content": "甲乙丙"})
    await hub._broadcast(state, "chunk", {"content": "甲乙丙丁"})
    await hub._broadcast(state, "billing_summary", {"cost": 1})
    done = {"content": "甲乙丙丁", "billing": {"cost": 1}}
    await hub._broadcast(state, "done", done)
    assert queue.get_nowait() == ("done", done)
    state.finished = True
    state.error = "模型请求失败"
    frames = [frame async for frame in hub.subscribe_sse("task")]
    assert len(frames) == 1 and "event: error" in frames[0] and state.error in frames[0]


@pytest.mark.skipif(not os.environ.get("TAVERN_EMBEDDING_DIR"), reason="需安装本地句向量模型")
def test_real_semantic_recall_paraphrases():
    from app.engine.semantic_memory import rank_semantic
    texts = ["在破晓的时候，林舟把受伤的旅客背到了医馆。",
             "店主把午餐剩下的面包放进了柜子。",
             "她将一枚银币藏在枕头底下。"]
    for question, expected in [("谁救治了那个病人？", 0), ("那笔钱藏在什么地方？", 2)]:
        assert rank_semantic(question, texts)[:1] == [expected]
    assert rank_semantic("钱被收在哪儿？", texts) == []  # 模型对这句简略问法置信度不足
    assert rank_semantic("怎样校准太空望远镜的光学镜片？", texts) == []



def test_concurrent_request_claim_returns_one_winner():
    from concurrent.futures import ThreadPoolExecutor
    from threading import Barrier
    from app.api.chat_routes import _claim_request
    barrier = Barrier(2)

    def claim():
        with SessionLocal() as db:
            barrier.wait(timeout=5)
            receipt, existing = _claim_request(db, "race-chat", "one-key", "same-payload")
            if existing is not None:
                return False, existing["taskId"]
            receipt.response_json = json.dumps({"taskId": receipt.task_id})
            task_id = receipt.task_id
            db.commit()
            return True, task_id

    with ThreadPoolExecutor(max_workers=2) as pool:
        results = [f.result() for f in [pool.submit(claim), pool.submit(claim)]]
    assert sum(won for won, _ in results) == 1
    assert len({task for _, task in results}) == 1



def test_card_post_history_instructions_override_and_original():
    preset = {"prompts":[{"identifier":"chat_history", "is_slot":True},
                         {"identifier":"post_history_instructions","content":"保留格式","role":"system"}]}
    args = dict(char_name="霜", char_title="", system_persona="", user_name="旅人",
                user_persona="", enable_status_bar=False, initial_location="", current_affinity=0,
                candidate_lore_entries=[], history=[{"role":"user","content":"你好"}], preset=preset)
    def render(post):
        return build_tavern_messages(raw_card_json=json.dumps({"data":{"post_history_instructions":post}}),
                                     **args)[-1]["content"]
    assert render("") == "保留格式"
    assert render("只写对白") == "只写对白"
    assert render("{{original}}，以{{char}}作答") == "保留格式，以霜作答"



def test_native_protocol_events_and_headers():
    from app.services.native_llm import native_request, native_chunk
    msgs = [{"role":"system","content":"设定"},{"role":"user","content":"早上好"}]
    protocol, url, headers, body = native_request("https://api.anthropic.com/v1", "claude-test", "fixture", msgs, {})
    assert protocol == "claude" and url.endswith("/v1/messages") and headers["x-api-key"] == "fixture"
    assert body["system"][0]["cache_control"]["type"] == "ephemeral"
    usage = {}
    native_chunk(protocol, {"type":"message_start","message":{"usage":{"input_tokens":5,
                 "cache_creation_input_tokens":10,"cache_read_input_tokens":8}}}, usage)
    assert native_chunk(protocol, {"delta":{"type":"text_delta","text":"早"}}, usage) == "早"
    native_chunk(protocol, {"type":"message_delta","usage":{"output_tokens":7}}, usage)
    assert usage == {"prompt_tokens":23,"cache_write_tokens":10,"cached_tokens":8,"completion_tokens":7}
    protocol, url, headers, body = native_request("https://generativelanguage.googleapis.com/v1beta", "gemini-test", "fixture", msgs, {})
    assert "alt=sse" in url and "systemInstruction" in body and headers["x-goog-api-key"] == "fixture"
    usage = {}
    assert native_chunk(protocol, {"candidates":[{"content":{"parts":[{"text":"隐藏","thought":True},{"text":"答复"}]}}],
        "usageMetadata":{"promptTokenCount":20,"cachedContentTokenCount":4,"candidatesTokenCount":7,"thoughtsTokenCount":3}}, usage) == "答复"
    assert usage == {"prompt_tokens":20,"cached_tokens":4,"completion_tokens":10}
    assert native_request("https://generativelanguage.googleapis.com/v1beta/openai","gemini","",msgs,{}) is None


def test_budget_enforcement_and_context_macros():
    from datetime import datetime
    from app.engine.model_context import enforce_prompt_budget, estimate_messages_tokens
    from app.engine.macro_and_status import expand_macros
    rows = [{"role":"system","content":"设定"},{"role":"assistant","content":"旧"*80},{"role":"user","content":"新"}]
    keep = {id(rows[0]), id(rows[-1])}
    assert enforce_prompt_budget(rows, 20, keep) == [rows[0], rows[-1]]
    with pytest.raises(ValueError):
        enforce_prompt_budget(rows, 3, keep)
    assert expand_macros("{{description}}/{{scenario}}/{{random:a,b}}/{{time}}","甲","乙",
                         description="医生",scenario="医院",anchor=datetime(2026,1,1,3)) == "医生/医院/a/03:00"
    assert expand_macros("{{idle_duration}}","甲","乙",dynamic=True,idle_seconds=125) == "125秒"
    assert expand_macros("{{pick:a,b}}","甲","乙") in ("a","b")


def test_per_book_scan_and_token_budget():
    from app.engine.lorebook_engine import resolve_lorebook_zones
    entries = [dict(title="门",key=["铜钥匙"],content="密室",bookId="A",scanDepth=1,tokenBudget=30)]
    history = [{"content":"铜钥匙"},{"content":"你好"}]
    assert not resolve_lorebook_zones(entries,"",history=history)["dynamic"]
    entries[0]["scanDepth"] = 2
    assert resolve_lorebook_zones(entries,"",history=history)["dynamic"]
    entries[0]["tokenBudget"] = 1
    assert not resolve_lorebook_zones(entries,"",history=history)["dynamic"]



@pytest.mark.asyncio
@pytest.mark.parametrize("with_plan", [False, True])
async def test_automatic_incremental_summary(monkeypatch, with_plan):
    from app.api import chat_routes
    from app.models.entities import ChatSession, ChatMessageEntity, User
    with SessionLocal() as db:
        user = User(email=f"auto-summary-{with_plan}@example.test", password_hash="demo",nickname="测试旅人")
        db.add(user)
        db.flush()
        session = ChatSession(user_id=user.id, character_id="test-memory",
                              memory_options_json=json.dumps({"autoSummarize":True,"chunkSize":2,"activeWindow":4}))
        db.add(session)
        db.flush()
        uid, cid = user.id, session.id
        for n in range(8):
            db.add(ChatMessageEntity(chat_id=cid,seq=n+1,role="user" if n%2==0 else "assistant",
                                     branches_json=json.dumps([f"剧情{n}"]),active_branch_index=0,status="done"))
        db.commit()
    calls = []
    async def fake_summary(db, user, model, prompts):
        calls.append(prompts[1]["content"])
        return f"第{len(calls)}次摘要", None
    monkeypatch.setattr(chat_routes, "_generate_summary", fake_summary)
    if with_plan:
        from app.services import chatgpt_plan
        monkeypatch.setattr(chatgpt_plan, "_connection", chatgpt_plan.LocalPlan(uid, "test", "dummy"))
        monkeypatch.setattr(chat_routes, "resolve_llm_credentials", lambda u: pytest.fail("unexpected fallback"))
    else:
        monkeypatch.setattr(chat_routes, "resolve_llm_credentials", lambda u: ("","fixture",""))
    for _ in range(3):
        await chat_routes._merge_archived(cid, uid)
    assert len(calls) == 2 and "第1次摘要" in calls[1] and "剧情2" in calls[1]
    with SessionLocal() as db:
        session = db.get(ChatSession,cid)
        assert session.merged_count == 4 and session.merged_summary == "第2次摘要"
