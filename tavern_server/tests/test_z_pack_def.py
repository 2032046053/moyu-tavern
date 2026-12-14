"""包 D / E / F 全链路集成测试：
- 包 D：防爆破限流 (429)、HTTP 安全响应头、SQLite 归档热备份滚存与下载、Webhook 告警配置与多平台 Payload
- 包 E：角色卡多开场白 (alternate_greetings) 全链路导入/首楼分支同步/导出、世界书实时命中透视 (worldbookHits)、卡文灵感助手
- 包 F：用户个人数据整号导出与幂等导入恢复
"""

import json
import uuid

import httpx
import pytest

from app.core.database import Base, SessionLocal, engine, run_lightweight_migrations
from app.main import app
from app.models.entities import User
from app.services.admin_ops import build_webhook_payload


async def _register(client: httpx.AsyncClient, *, nickname: str = "测试旅人", make_admin: bool = False):
    Base.metadata.create_all(bind=engine)
    run_lightweight_migrations()
    email = f"packdef_{uuid.uuid4().hex[:10]}@example.com"
    r = await client.post(
        "/api/auth/register",
        json={"nickname": nickname, "email": email, "password": "password123"},
    )
    assert r.status_code == 200, r.text
    data = r.json()
    uid = data["user"]["id"]
    if make_admin:
        with SessionLocal() as db:
            u = db.get(User, uid)
            assert u is not None
            u.is_admin = True
            db.commit()
    return email, uid, {"Authorization": f"Bearer {data['accessToken']}"}


@pytest.mark.asyncio
async def test_pack_d_security_headers_rate_limit_backups_and_webhook():
    transport = httpx.ASGITransport(app=app)
    async with httpx.AsyncClient(transport=transport, base_url="http://packdef.test") as client:
        # 1. HTTP 安全响应头验证
        health = await client.get("/health")
        assert health.status_code == 200
        assert health.headers.get("x-content-type-options") == "nosniff"
        assert health.headers.get("x-frame-options") == "SAMEORIGIN"
        assert "strict-origin" in (health.headers.get("referrer-policy") or "")

        # 2. 登录失败防爆破 429 限流验证（8 次失败后第 9 次直接 429）
        email, _, admin_hdr = await _register(client, nickname="安全站长", make_admin=True)
        for _ in range(8):
            bad = await client.post(
                "/api/auth/login",
                json={"email": email, "password": "wrong-password"},
            )
            assert bad.status_code == 401
        blocked = await client.post(
            "/api/auth/login",
            json={"email": email, "password": "wrong-password"},
        )
        assert blocked.status_code == 429, blocked.text
        assert "Retry-After" in blocked.headers

        # 3. 管理员热备份归档列表 / 手动创建 / 安全下载 / 非法文件名拒绝
        created = await client.post("/api/admin/backups/create?keep=3", headers=admin_hdr)
        assert created.status_code == 200, created.text
        fname = created.json()["created"]["filename"]
        assert fname.startswith("moyu_tavern_manual_") and fname.endswith(".db.gz")

        listed = await client.get("/api/admin/backups", headers=admin_hdr)
        assert listed.status_code == 200
        assert any(b["filename"] == fname for b in listed.json()["backups"])

        dl = await client.get(f"/api/admin/backups/{fname}", headers=admin_hdr)
        assert dl.status_code == 200
        assert dl.content[:2] == b"\x1f\x8b"  # GZip magic

        bad_dl = await client.get("/api/admin/backups/evil_not_allowed.db", headers=admin_hdr)
        assert bad_dl.status_code == 400

        # 4. 异常 Webhook 告警配置读写 + 多平台 Payload 格式化验证
        put_wh = await client.put(
            "/api/admin/alerts/webhook",
            headers=admin_hdr,
            json={
                "enabled": True,
                "url": "https://open.feishu.cn/open-apis/bot/v2/hook/demo-token",
                "provider": "auto",
                "errorBurstThreshold": 6,
                "cooldownMinutes": 10,
                "notifyOnMaintenance": True,
            },
        )
        assert put_wh.status_code == 200, put_wh.text
        cfg = put_wh.json()["config"]
        assert cfg["enabled"] is True and cfg["errorBurstThreshold"] == 6

        feishu_p = build_webhook_payload(
            "https://open.feishu.cn/open-apis/bot/v2/hook/x", "auto", title="标题", body="内容"
        )
        assert feishu_p["msg_type"] == "text"
        ding_p = build_webhook_payload(
            "https://oapi.dingtalk.com/robot/send?access_token=x", "auto", title="标题", body="内容"
        )
        assert ding_p["msgtype"] == "text"
        discord_p = build_webhook_payload(
            "https://discord.com/api/webhooks/1/2", "auto", title="标题", body="内容"
        )
        assert "content" in discord_p


@pytest.mark.asyncio
async def test_pack_e_alternate_greetings_worldbook_hits_and_suggestions():
    transport = httpx.ASGITransport(app=app)
    async with httpx.AsyncClient(transport=transport, base_url="http://packe.test") as client:
        _, _, hdr = await _register(client, nickname="深潜旅人")

        # 1. 导入带 alternate_greetings 与内嵌世界书的 V2 JSON 角色卡
        card_v2 = {
            "spec": "chara_card_v2",
            "spec_version": "2.0",
            "data": {
                "name": "星野凌音",
                "description": "守望星海灯塔的观星少女。",
                "first_mes": "「欢迎来到星海灯塔，{{user}}。」",
                "alternate_greetings": [
                    "「雨夜的码头这么冷，{{user}}快进屋喝杯热可可吧。」",
                    "「嘘——别出声，{{user}}，流星雨马上要落下来了。」",
                ],
                "tags": ["多开场白", "观星"],
                "character_book": {
                    "entries": [
                        {
                            "comment": "灯塔常驻规矩",
                            "keys": [],
                            "constant": True,
                            "content": "灯塔顶层的星象仪每逢午夜自动转动。",
                        },
                        {
                            "comment": "暗影怀表秘密",
                            "keys": ["怀表", "星陨"],
                            "constant": False,
                            "content": "星野凌音随身携带一块刻着旧纪元日期的银色怀表。",
                        },
                    ]
                },
            },
        }
        imp = await client.post(
            "/api/characters/import-card",
            headers=hdr,
            files={
                "file": (
                    "lingyin.json",
                    json.dumps(card_v2, ensure_ascii=False).encode("utf-8"),
                    "application/json",
                )
            },
        )
        assert imp.status_code == 200, imp.text
        char = imp.json()["character"]
        char_id = char["id"]
        assert len(char["alternateGreetings"]) == 2

        # 2. 导出角色卡保留 alternate_greetings
        exp = await client.get(f"/api/characters/{char_id}/export?format=json", headers=hdr)
        assert exp.status_code == 200
        assert len(exp.json()["data"]["alternate_greetings"]) == 2

        # 3. 首次进入会话，首楼应直接拥有 3 条可切开场白分支（主开场白 + 2 条备用开场白）
        sess_r = await client.get(f"/api/chats/by-character/{char_id}", headers=hdr)
        assert sess_r.status_code == 200, sess_r.text
        sess = sess_r.json()
        chat_id = sess["chat"]["id"]
        first_msg = sess["messages"][0]
        assert len(first_msg["branches"]) == 3
        assert "深潜旅人" in first_msg["branches"][1]

        # 4. 二次编辑追加第 3 条备用开场白，再次进房自动同步到首楼
        patch_r = await client.patch(
            f"/api/characters/{char_id}",
            headers=hdr,
            json={
                "alternateGreetings": [
                    "「雨夜的码头这么冷，{{user}}快进屋喝杯热可可吧。」",
                    "「嘘——别出声，{{user}}，流星雨马上要落下来了。」",
                    "「清晨的海风吹醒了整个港湾，早安，{{user}}。」",
                ]
            },
        )
        assert patch_r.status_code == 200
        sess_r2 = await client.get(f"/api/chats/by-character/{char_id}", headers=hdr)
        assert len(sess_r2.json()["messages"][0]["branches"]) == 4

        # 5. 通过 /messages/prepare 触发「怀表」关键词，校验 worldbookHits 实时透视记录
        prep = await client.post(
            f"/api/chats/{chat_id}/messages/prepare",
            headers=hdr,
            json={
                "content": "我注意到你口袋里露出了一块银色怀表，能给我看看吗？",
                "localModel": "gpt-test",
                "localContextLimit": 32768,
            },
        )
        assert prep.status_code == 200, prep.text
        hits = prep.json()["assistantMessage"]["worldbookHits"]
        titles = [h["title"] for h in hits]
        assert "灯塔常驻规矩" in titles
        assert "暗影怀表秘密" in titles
        dyn_hit = next(h for h in hits if h["title"] == "暗影怀表秘密")
        assert dyn_hit["zone"] == "dynamic"
        assert dyn_hit["matchedKeyword"] == "怀表"

        # 6. 卡文灵感助手（无模型兜底模式也能秒返 3 条风格各异的回复）
        sug = await client.post(
            f"/api/chats/{chat_id}/suggestions",
            headers=hdr,
            json={"useFallbackOnly": True},
        )
        assert sug.status_code == 200, sug.text
        sugs = sug.json()["suggestions"]
        assert len(sugs) == 3
        assert {s["style"] for s in sugs} == {"温柔互动", "推进剧情", "整活反差"}


@pytest.mark.asyncio
async def test_pack_f_personal_bundle_export_and_idempotent_import():
    transport = httpx.ASGITransport(app=app)
    async with httpx.AsyncClient(transport=transport, base_url="http://packf.test") as client:
        _, _, hdr_a = await _register(client, nickname="源账号")
        _, _, hdr_b = await _register(client, nickname="目标账号")

        # 源账号创建 1 个自建角色（带多开场白）、1 本私有世界书与 1 个自定义预设
        c_res = await client.post(
            "/api/characters",
            headers=hdr_a,
            json={
                "name": "青岚剑姬",
                "title": "竹林剑客",
                "openingMessage": "「剑已出鞘。」",
                "alternateGreetings": ["「今日无风，正好论剑。」"],
            },
        )
        assert c_res.status_code == 200, c_res.text

        wb_res = await client.post(
            "/api/worldbooks/import",
            headers=hdr_a,
            json={
                "title": "青岚宗设定集",
                "rawJson": json.dumps(
                    {
                        "entries": {
                            "0": {
                                "comment": "青岚剑诀",
                                "key": ["剑诀"],
                                "content": "青岚宗七式剑法。",
                            }
                        }
                    },
                    ensure_ascii=False,
                ),
            },
        )
        assert wb_res.status_code == 200, wb_res.text

        # 导出源账号整号备份包
        exp = await client.get("/api/auth/me/export-bundle", headers=hdr_a)
        assert exp.status_code == 200, exp.text
        bundle = exp.json()
        assert bundle["schemaVersion"] == 1
        assert any(c["name"] == "青岚剑姬" for c in bundle["characters"])
        assert any(w["title"] == "青岚宗设定集" for w in bundle["worldbooks"])

        # 导入到目标账号 B
        imp1 = await client.post("/api/auth/me/import-bundle", headers=hdr_b, json=bundle)
        assert imp1.status_code == 200, imp1.text
        assert imp1.json()["imported"]["characters"] >= 1
        assert imp1.json()["imported"]["worldbooks"] >= 1

        # 重复导入幂等去重，不再重复创建
        imp2 = await client.post("/api/auth/me/import-bundle", headers=hdr_b, json=bundle)
        assert imp2.status_code == 200
        assert imp2.json()["imported"]["characters"] == 0
        assert imp2.json()["imported"]["worldbooks"] == 0
