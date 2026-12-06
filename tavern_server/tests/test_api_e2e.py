import os
from pathlib import Path
import struct
import tempfile
import zlib

# 在导入 app 前指向独立临时测试数据库
_tmp_dir = tempfile.mkdtemp(prefix="moyu_tavern_test_")
os.environ["DATABASE_URL"] = f"sqlite:///{Path(_tmp_dir) / 'test.db'}"
os.environ["UPLOAD_DIR"] = str(Path(_tmp_dir) / "uploads")
os.environ["JWT_SECRET"] = "unit-test-secret-key-2026"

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
from app.engine.prompt_builder import build_tavern_messages  # noqa: E402
from app.main import app  # noqa: E402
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


@pytest.mark.asyncio
async def test_full_tavern_backend_e2e_flow():
    transport = httpx.ASGITransport(app=app)
    async with httpx.AsyncClient(
        transport=transport, base_url="http://testserver"
    ) as client:
        # 1. 健康检查
        r = await client.get("/health")
        assert r.status_code == 200
        assert r.json()["status"] == "ok"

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

        send_res = await client.post(
            f"/api/chats/{chat_id}/messages",
            headers=user_headers,
            json={"content": "*推开水晶剧院的大门* 「晚上好，洛蕾莱。」"},
        )
        assert send_res.status_code == 200
        task_id = send_res.json()["taskId"]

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
