"""阿卡狄亚终端 5 项深度整改端到端回归测试：
1. 人物界面 7 大模块（概览/技能/效果/身体/关系/纹身/改造）持久化 + 数据库/世界书/MVU/上下文全量拉取 + 锁定保护；
2. 人物识别防误判：拦截非人物卡名（如 `VTB拍卖会` / `由小说角色卡提取器生成`）被当成人物，自动清理存量脏数据，并从数据库与上下文识别真实剧情人物；
3. 万界频道 & 兑换中心原插件服务器（ArcadiaItemWorkshop-v2/v1）账号密码登录/注册/退出 + 实时代理读写/收录/兑换入袋 + SSRF 严格拦截；
4. 任务大厅联动接取到阿卡狄亚 + 完成任务原子修改目标人物多维属性（好感/金钱/概览属性/技能升级/效果/身体/纹身/改造/物品）+ 幂等防双倍修改；
5. 世界词条全量识别整个世界（多世界书/地点全图/势力/规则/世界事件时间线/覆盖统计 + 正文静态/动态提示词编译）。
"""

import json
import uuid

import pytest
from httpx import ASGITransport, AsyncClient

from app.core.database import Base, SessionLocal, engine, run_lightweight_migrations
from app.core.security import create_access_token, hash_password
from app.main import app
from app.models.entities import (
    Character,
    ChatMemoryEntry,
    ChatMessageEntity,
    ChatSession,
    PlayerPersona,
    User,
    WorldbookPackage,
)
from app.services import arcadia_service


def _seed_vtb_auction_scenario(tag: str):
    """构造完整测试场景：模拟非人物场景卡 `VTB拍卖会` + 占位昵称 `sssss` + 真实世界书/记忆库/ACU/MVU/内嵌状态栏。"""
    Base.metadata.create_all(bind=engine)
    run_lightweight_migrations()
    suffix = f"{tag}_{uuid.uuid4().hex[:6]}"
    with SessionLocal() as db:
        user = User(
            email=f"arc5_{suffix}@test.local",
            password_hash=hash_password("Pass123456!"),
            nickname="sssss",  # 模拟占位用户名
            is_active=True,
            is_admin=True,
            wallet_balance=20.0,
        )
        db.add(user)
        db.flush()

        persona = PlayerPersona(
            user_id=user.id,
            name="林川",
            description="经营永安路花店的年轻店主",
        )
        db.add(persona)
        db.flush()

        embedded_wb = [
            {
                "uid": 1,
                "title": "现代都市世界观总览",
                "keywords": ["世界观"],
                "content": "故事发生于霓虹繁华的滨海大都市，线下实业与虚拟主播地下拍卖产业交织并行。",
                "constant": True,
                "enabled": True,
            },
            {
                "uid": 2,
                "title": "地下拍卖会核心规则",
                "keywords": ["规则"],
                "content": "所有参拍主播必须佩戴匿名面具，竞拍采用加隆或信用点实时结算。",
                "constant": True,
                "enabled": True,
            },
            {
                "uid": 3,
                "title": "永安路花店",
                "keywords": ["花店"],
                "content": "位于旧城区永安路转角的静谧花店，白日卖花、夜间常成暗流交汇之地。",
                "enabled": True,
            },
            {
                "uid": 4,
                "title": "星穹直播公会",
                "keywords": ["星穹"],
                "content": "掌控本市半数虚拟主播合约的大型资本势力，立场偏利益至上。",
                "enabled": True,
            },
            {
                "uid": 5,
                "title": "小糖",
                "keywords": ["小糖"],
                "content": "姓名：小糖\n年龄：20岁\n性别：女\n职业：人气甜系VTB主播\n性格：古灵精怪但暗藏警惕\n技能：声线伪装、控场直播、钢琴\n纹身：锁骨星轨纹身",
                "enabled": True,
            },
        ]

        ch = Character(
            owner_id=user.id,
            is_official=False,
            name="VTB拍卖会",
            title="由小说角色卡提取器生成",
            tagline="由小说角色卡提取器生成",
            system_persona="虚拟主播都市群像剧场，包含多位性格迥异的主播与幕后势力。",
            opening_message="傍晚微风拂过永安路花店门口。",
            initial_location="永安路花店",
            initial_affinity=50,
            enable_status_bar=False,
            embedded_lorebook_json=json.dumps(embedded_wb, ensure_ascii=False),
        )
        db.add(ch)
        db.flush()

        ext_wb = WorldbookPackage(
            creator_id=user.id,
            title="滨海市全境设定集",
            author_name="Tester",
            summary="扩展地理与势力",
            entries_json=json.dumps(
                [
                    {
                        "uid": 10,
                        "title": "滨海港地下拍卖会场",
                        "keywords": ["会场"],
                        "content": "藏匿在旧集装箱码头地下的奢华圆形竞拍厅。",
                        "enabled": True,
                    },
                    {
                        "uid": 11,
                        "title": "绯红经纪事务所",
                        "keywords": ["绯红"],
                        "content": "专门运作高净值神秘企划的灰色经纪组织。",
                        "enabled": True,
                    },
                ],
                ensure_ascii=False,
            ),
            is_official=False,
            is_published=False,
            is_private=True,
        )
        db.add(ext_wb)
        db.flush()

        # 故意先往 arcadia_state_json 塞入一条旧版遗留的脏数据（把 VTB拍卖会 当成人物）
        legacy_dirty_state = {
            "enabled": True,
            "selectedCharacterId": "char_protagonist",
            "characters": [
                {
                    "id": "char_protagonist",
                    "name": "sssss",
                    "role": "protagonist",
                    "title": "主角",
                    "currency": 300,
                    "items": [],
                },
                {
                    "id": "char_companion",
                    "name": "VTB拍卖会",
                    "role": "favorite",
                    "title": "由小说角色卡提取器生成",
                    "bio": "由小说角色卡提取器生成",
                    "currency": 200,
                    "items": [],
                },
            ],
        }

        memory_db = {
            "identityProfiles": {
                "playerAliases": ["林川"],
                "npcAliases": ["张阿姨"],
                "ignoredEntities": ["VTB拍卖会"],
            },
            "macroSummary": "林川在永安路花店收留了逃离星穹直播公会的明前奶绿，并意外卷入地下拍卖风波。",
            "customTables": [
                {
                    "name": "登场人物与关系",
                    "columns": ["人物", "身份", "关系", "好感度", "技能"],
                    "rows": [
                        {
                            "人物": "陆沉",
                            "身份": "地下情报掮客",
                            "关系": "合作线人",
                            "好感度": "25",
                            "技能": "情报检索、反追踪",
                        }
                    ],
                }
            ],
            "acuSheets": {
                "sheet_1": {
                    "name": "ACU人物改造档案",
                    "content": [
                        ["角色", "改造", "效果"],
                        ["0", "陆沉", "义眼光学扫描", "夜间红外视野"],
                    ],
                }
            },
        }

        mvu_state = {
            "stat_data": {
                "世界": {"地点": "永安路花店", "时间": "第1日 傍晚"},
                "小糖": {"好感度": 42, "体力": 88, "服装": "淡粉针织开衫与百褶裙"},
            }
        }

        sess = ChatSession(
            user_id=user.id,
            character_id=ch.id,
            active_persona_id=persona.id,
            bound_worldbooks_json=json.dumps([{"worldbookId": ext_wb.id, "enabled": True}], ensure_ascii=False),
            memory_db_json=json.dumps(memory_db, ensure_ascii=False),
            mvu_state_json=json.dumps(mvu_state, ensure_ascii=False),
            arcadia_state_json=json.dumps(legacy_dirty_state, ensure_ascii=False),
        )
        db.add(sess)
        db.flush()

        db.add(
            ChatMemoryEntry(
                chat_id=sess.id,
                worldline_id="wl_main",
                entry_index=1,
                title="花店雨夜初遇",
                entry_kind="story",
                summary="明前奶绿冒雨躲进永安路花店，向林川求助摆脱星穹公会的追踪。",
                entities_json=json.dumps(["林川", "明前奶绿", "VTB拍卖会"], ensure_ascii=False),
                importance=4,
                source_start_seq=1,
                source_end_seq=4,
            )
        )

        # 模拟剧情对话里的角色状态栏（提取明前奶绿的身体/着装/好感/数值属性）
        status_reply = (
            "明前奶绿轻轻推开花店木门。\n"
            "---明前奶绿状态栏---\n"
            "『2026/12/29』『傍晚』『明前奶绿』『永安路花店』\n"
            "种族：人类\n"
            "外表年龄：19岁\n"
            "对林川的好感值：62\n"
            "魅力：78/100\n"
            "服装：浅绿针织毛衣配白色百褶裙\n"
            "身体状态：微喘，发梢带着雨珠\n"
        )
        db.add(
            ChatMessageEntity(
                chat_id=sess.id,
                seq=1,
                role="assistant",
                branches_json=json.dumps([status_reply], ensure_ascii=False),
                active_branch_index=0,
            )
        )
        db.commit()
        token = create_access_token(user.id)
        return user.id, {"Authorization": f"Bearer {token}"}, ch.id


@pytest.mark.asyncio
async def test_arcadia_fix1_fix2_fix5_characters_7tabs_card_filter_and_whole_world():
    _, headers, char_id = _seed_vtb_auction_scenario("fullsync")
    transport = ASGITransport(app=app)
    async with AsyncClient(transport=transport, base_url="http://test") as client:
        # 1. Bootstrap 自动清理遗留卡名脏角色并拉取真实剧情人物 + 全量世界
        boot = await client.get(f"/api/arcadia/bootstrap?characterId={char_id}", headers=headers)
        assert boot.status_code == 200, boot.text
        body = boot.json()
        st = body["state"]

        char_names = [c["name"] for c in st["characters"]]
        # Fix #2: 卡名 VTB拍卖会 绝不能被识别为人物，占位名 sssss 已修正为人设名 林川
        assert "VTB拍卖会" not in char_names
        assert "sssss" not in char_names
        assert st["characters"][0]["name"] == "林川"
        assert "小糖" in char_names
        assert "明前奶绿" in char_names
        assert "陆沉" in char_names
        assert "张阿姨" in char_names
        # 无任何提取器噪音残留
        for c in st["characters"]:
            assert "提取器" not in c["title"]
            assert "提取器" not in c["bio"]

        # Fix #1: 校验 7 大人物模块完整提取
        xiaotang = next(c for c in st["characters"] if c["name"] == "小糖")
        assert xiaotang["overview"]["age"] == "20岁"
        assert xiaotang["overview"]["gender"] == "女"
        assert any(s["name"] == "声线伪装" for s in xiaotang["skills"])
        assert any("锁骨星轨纹身" in t["name"] for t in xiaotang["tattoos"])
        assert "百褶裙" in xiaotang["body"]["clothing"]

        mingqian = next(c for c in st["characters"] if c["name"] == "明前奶绿")
        assert mingqian["affinity"] == 62
        assert mingqian["overview"]["race"] == "人类"
        assert "浅绿针织毛衣" in mingqian["body"]["clothing"]
        assert any(a["name"] == "魅力" and a["value"] == 78 for a in mingqian["overview"]["attributes"])

        luchen = next(c for c in st["characters"] if c["name"] == "陆沉")
        assert any("义眼光学扫描" in m["name"] for m in luchen["modifications"])
        assert any("夜间红外视野" in e["name"] for e in luchen["effects"])

        # 主角关系网自动关联已识别 NPC
        assert len(st["characters"][0]["relations"]) >= 3

        # Fix #1: 手动编辑并锁定一条技能/纹身/改造，持久化后再触发 sync-from-db 绝不丢失
        mingqian["skills"].append(
            {
                "id": "sk_locked_1",
                "name": "花艺编织",
                "category": "经营",
                "level": "精通",
                "progress": 82,
                "description": "手工锁定的专属技能",
                "locked": True,
            }
        )
        mingqian["tattoos"].append(
            {
                "id": "tat_locked_1",
                "name": "翡翠叶印",
                "part": "手腕内侧",
                "kind": "祝福印记",
                "effect": "安抚情绪",
                "description": "锁定纹身",
                "locked": True,
            }
        )
        save_res = await client.put(
            f"/api/arcadia/session/{char_id}/state",
            headers=headers,
            json={"state": st},
        )
        assert save_res.status_code == 200, save_res.text

        resync = await client.post(
            f"/api/arcadia/session/{char_id}/sync-from-db?forceRefresh=true",
            headers=headers,
        )
        assert resync.status_code == 200, resync.text
        st2 = resync.json()["state"]
        mq2 = next(c for c in st2["characters"] if c["name"] == "明前奶绿")
        assert any(s["id"] == "sk_locked_1" and s["locked"] is True for s in mq2["skills"])
        assert any(t["id"] == "tat_locked_1" and t["locked"] is True for t in mq2["tattoos"])

        # Fix #5: 世界词条识别整个世界而非仅当前场景切片
        w = st2["world"]
        assert w["coverage"]["worldbookCount"] >= 2
        assert w["coverage"]["worldbookEntriesTotal"] >= 7
        assert w["coverage"]["memoryEntriesTotal"] >= 1
        loc_names = [l["name"] for l in w["locations"]]
        assert "永安路花店" in loc_names
        assert "滨海港地下拍卖会场" in loc_names
        fac_names = [f["name"] for f in w["factions"]]
        assert "星穹直播公会" in fac_names
        assert "绯红经纪事务所" in fac_names
        assert len(w["coreRules"]) >= 1
        assert len(w["loreEntries"]) >= 4
        assert len(w["worldEvents"]) >= 1
        assert "滨海大都市" in w["overview"]

        # 编译提示词包含世界全貌、已知区域与人物 7 大模块信息
        static_blk, dyn_blk = arcadia_service.format_arcadia_for_prompt(json.dumps(st2, ensure_ascii=False))
        assert "阿卡狄亚世界全貌" in static_blk
        assert "星穹直播公会" in static_blk
        assert "滨海港地下拍卖会场" in dyn_blk
        assert "花艺编织" in dyn_blk
        assert "翡翠叶印" in dyn_blk


@pytest.mark.asyncio
async def test_arcadia_fix3_external_server_login_register_and_live_proxy(monkeypatch):
    _, headers, char_id = _seed_vtb_auction_scenario("extsrv")
    recorded_calls = []

    class _FakeResp:
        def __init__(self, status_code: int, payload: dict):
            self.status_code = status_code
            self._payload = payload

        async def __aenter__(self):
            return self

        async def __aexit__(self, exc_type, exc, tb):
            return False

        async def aiter_bytes(self):
            yield json.dumps(self._payload, ensure_ascii=False).encode("utf-8")

    class _FakeClient:
        def __init__(self, *args, **kwargs):
            pass

        async def __aenter__(self):
            return self

        async def __aexit__(self, exc_type, exc, tb):
            return False

        def stream(self, method: str, url: str, headers=None, json=None):
            recorded_calls.append({"method": method, "url": url, "headers": headers or {}, "json": json})
            if url.endswith("/api/health"):
                return _FakeResp(200, {"ok": True, "service": "arcadia-item-workshop-v2", "version": "2.24.0"})
            if url.endswith("/api/auth/register"):
                # 模拟上游 v2 register 返回 201 不含 token，测试自动二次 login
                return _FakeResp(201, {"user": {"id": "u_up_1", "username": json["username"], "points": 1888}})
            if url.endswith("/api/auth/login"):
                if json.get("password") != "StrongPass123":
                    return _FakeResp(401, {"error": "账号或密码错误"})
                return _FakeResp(
                    200,
                    {
                        "token": "upstream_bearer_tok_999",
                        "user": {
                            "id": "u_up_1",
                            "username": json["username"],
                            "points": 1888,
                            "shortCode": "#778899",
                        },
                    },
                )
            if url.endswith("/api/auth/me"):
                assert headers.get("Authorization") == "Bearer upstream_bearer_tok_999"
                return _FakeResp(200, {"user": {"username": "arc_tester", "points": 1808, "shortCode": "#778899"}})
            if "/api/chat/messages" in url and method == "GET":
                assert headers.get("Authorization") == "Bearer upstream_bearer_tok_999"
                return _FakeResp(
                    200,
                    {
                        "items": [
                            {
                                "id": "up_m1",
                                "persona": "星界商旅",
                                "world": "原服主城",
                                "content": "来自原插件服务器的实时万界广播！",
                                "anonymous": False,
                                "createdAt": "2026-12-29T10:00:00Z",
                            }
                        ],
                        "announcement": {
                            "version": "2.24.0",
                            "title": "原服公告",
                            "content": "原插件万界频道连通正常",
                        },
                        "creator": {"username": "arc_tester", "points": 1888},
                    },
                )
            if "/api/chat/messages" in url and method == "POST":
                assert json["content"] == "测试发往原服"
                assert json["anonymous"] is False
                assert json["persona"] == "林川"
                return _FakeResp(
                    201,
                    {
                        "message": {
                            "id": "up_m2",
                            "persona": "林川",
                            "world": "永安路花店",
                            "content": "测试发往原服",
                            "anonymous": False,
                            "createdAt": "2026-12-29T10:01:00Z",
                        },
                        "creator": {"username": "arc_tester", "points": 1888},
                    },
                )
            if "/api/worldbook/workshop" in url and method == "GET":
                return _FakeResp(
                    200,
                    {
                        "items": [
                            {
                                "id": "up_wks_1",
                                "name": "原服星穹怀表",
                                "authorName": "青原工坊",
                                "productCategory": "饰品",
                                "itemType": "吊坠",
                                "quality": "传说",
                                "pointPrice": 0,
                                "redeemPrice": 80,
                                "summary": "来自原插件服务器兑换中心的传说饰品",
                                "likeCount": 19,
                                "collected": True,
                                "updatedAt": "2026-12-29T09:00:00Z",
                            }
                        ]
                    },
                )
            if "/api/default-items" in url and method == "GET":
                return _FakeResp(200, {"items": []})
            if url.endswith("/api/auth/redeem") and method == "POST":
                assert json["offerId"] == "up_wks_1"
                assert json["price"] == 80
                assert json["confirmDelivery"] is True
                return _FakeResp(200, {"ok": True, "points": 1808})
            if url.endswith("/api/auth/logout") and method == "POST":
                return _FakeResp(200, {"ok": True})
            return _FakeResp(404, {"error": "not found"})

    monkeypatch.setattr(arcadia_service.httpx, "AsyncClient", _FakeClient)

    transport = ASGITransport(app=app)
    async with AsyncClient(transport=transport, base_url="http://test") as client:
        # 1. SSRF 拦截测试：内网/回环必须拒绝 400
        for bad_url in ("http://127.0.0.1:9191", "http://192.168.1.5:8787", "https://localhost:9191"):
            bad = await client.post(
                "/api/arcadia/external/login",
                headers=headers,
                json={"serverUrl": bad_url, "username": "u", "password": "StrongPass123"},
            )
            assert bad.status_code == 400, f"{bad_url} should be rejected"

        # 2. 注册并自动登录（支持公网 HTTP 原插件服务器地址）
        reg = await client.post(
            "/api/arcadia/external/register",
            headers=headers,
            json={
                "serverUrl": "http://154.36.164.139:8787",
                "username": "arc_tester",
                "password": "StrongPass123",
            },
        )
        assert reg.status_code == 200, reg.text
        reg_j = reg.json()
        assert reg_j["profile"]["externalConnected"] is True
        assert reg_j["profile"]["externalUsername"] == "arc_tester"
        assert reg_j["profile"]["externalPoints"] == 1888

        # 3. 拉取万界频道自动走原插件服务器
        ch_get = await client.get("/api/arcadia/channel/messages?source=auto", headers=headers)
        assert ch_get.status_code == 200, ch_get.text
        ch_j = ch_get.json()
        assert ch_j["source"] == "external"
        assert ch_j["points"] == 1888
        assert any("原插件服务器的实时万界广播" in m["content"] for m in ch_j["messages"])

        # 4. 发万界频道留言透传原服
        ch_post = await client.post(
            "/api/arcadia/channel/messages",
            headers=headers,
            json={
                "source": "external",
                "identityMode": "character",
                "displayName": "林川",
                "worldLabel": "永安路花店",
                "content": "测试发往原服",
            },
        )
        assert ch_post.status_code == 200, ch_post.text
        assert ch_post.json()["source"] == "external"

        # 5. 拉取兑换中心自动走原服并可兑换实物直接进入本地阿卡狄亚背包
        wk_get = await client.get("/api/arcadia/workshop?source=external", headers=headers)
        assert wk_get.status_code == 200, wk_get.text
        wk_items = wk_get.json()["items"]
        assert len(wk_items) == 1
        assert wk_items[0]["name"] == "原服星穹怀表"

        red = await client.post(
            "/api/arcadia/workshop/up_wks_1/redeem-to-bag",
            headers=headers,
            json={
                "characterId": char_id,
                "source": "external",
                "externalItem": wk_items[0],
            },
        )
        assert red.status_code == 200, red.text
        assert red.json()["source"] == "external"
        assert red.json()["points"] == 1808
        bag_names = [it["name"] for it in red.json()["state"]["characters"][0]["items"]]
        assert "原服星穹怀表" in bag_names

        # 6. 退出原插件服务器登录态后自动切回本地服
        lo = await client.post("/api/arcadia/external/logout", headers=headers)
        assert lo.status_code == 200, lo.text
        assert lo.json()["profile"]["externalConnected"] is False
        ch_local = await client.get("/api/arcadia/channel/messages?source=auto", headers=headers)
        assert ch_local.json()["source"] == "local"


@pytest.mark.asyncio
async def test_arcadia_fix4_task_hall_integration_and_character_attribute_mutation():
    _, headers, char_id = _seed_vtb_auction_scenario("taskhall")
    transport = ASGITransport(app=app)
    async with AsyncClient(transport=transport, base_url="http://test") as client:
        boot = await client.get(f"/api/arcadia/bootstrap?characterId={char_id}", headers=headers)
        st = boot.json()["state"]
        mq = next(c for c in st["characters"] if c["name"] == "明前奶绿")
        old_aff = mq["affinity"]
        old_money = mq["currency"]

        # 1. 从任务大厅接取任务到阿卡狄亚并绑定目标人物明前奶绿 + 完整多维属性奖励
        acc = await client.post(
            "/api/arcadia/quests/accept-from-hall",
            headers=headers,
            json={
                "characterId": char_id,
                "targetRoleCharId": mq["id"],
                "taskId": "th_exposure_01",
                "title": "自带-基础露出类任务",
                "category": "露出类任务",
                "kind": "rule",
                "content": "# 分阶段任务系统：基础露出类任务\n1. 在花店橱窗前完成指定穿搭展示",
                "rank": "B",
                "rewardDilong": 120,
                "rewardEffects": [
                    {"type": "affinity", "delta": 15},
                    {"type": "currency", "delta": 250},
                    {"type": "attribute", "name": "胆量", "delta": 18},
                    {"type": "skill", "name": "舞台表现", "category": "社交", "level": "入门", "delta": 110},
                    {"type": "effect", "name": "心跳加速", "kind": "状态", "duration": "2小时"},
                    {"type": "body", "part": "双颊", "state": "泛红微热", "description": "完成挑战后脸颊发烫"},
                    {"type": "tattoo", "name": "星芒契约印", "part": "锁骨", "kind": "契约印记"},
                    {"type": "modification", "name": "神经灵敏微调", "part": "感官", "kind": "身体改造", "state": "已生效"},
                    {"type": "item", "name": "挑战纪念徽章", "category": "纪念品", "quality": "史诗", "quantity": 1},
                ],
            },
        )
        assert acc.status_code == 200, acc.text
        quest = acc.json()["quest"]
        assert quest["source"] == "task_hall"
        assert quest["targetCharacterName"] == "明前奶绿"
        assert len(quest["rewardEffects"]) == 9

        # 验证正文注入包含任务大厅接取的委托与目标人物
        _, dyn_before = arcadia_service.format_arcadia_for_prompt(json.dumps(acc.json()["state"], ensure_ascii=False))
        assert "自带-基础露出类任务" in dyn_before
        assert "对象:明前奶绿" in dyn_before

        # 2. 完成并结算任务：验证全部 9 项属性精准落库到目标人物
        cl = await client.post(
            "/api/arcadia/quests/claim",
            headers=headers,
            json={
                "characterId": char_id,
                "questId": quest["id"],
                "title": quest["title"],
                "rank": "B",
                "rewardDilong": 120,
            },
        )
        assert cl.status_code == 200, cl.text
        cl_j = cl.json()
        assert cl_j["alreadyClaimed"] is False
        assert cl_j["points"] == 1000 + 120
        assert len(cl_j["appliedChanges"]) == 9

        mq_after = next(c for c in cl_j["state"]["characters"] if c["id"] == mq["id"])
        assert mq_after["affinity"] == old_aff + 15
        assert mq_after["currency"] == old_money + 250
        assert any(a["name"] == "胆量" and a["value"] == 18 for a in mq_after["overview"]["attributes"])
        assert any(s["name"] == "舞台表现" and s["level"] == "熟练" and s["progress"] == 10 for s in mq_after["skills"])
        assert any(e["name"] == "心跳加速" for e in mq_after["effects"])
        assert any(p["part"] == "双颊" and p["state"] == "泛红微热" for p in mq_after["body"]["parts"])
        assert any(t["name"] == "星芒契约印" for t in mq_after["tattoos"])
        assert any(m["name"] == "神经灵敏微调" for m in mq_after["modifications"])
        assert any(it["name"] == "挑战纪念徽章" for it in mq_after["items"])

        # 3. 幂等校验：重复点击结算绝不二次修改人物属性或重复发狄隆
        cl2 = await client.post(
            "/api/arcadia/quests/claim",
            headers=headers,
            json={
                "characterId": char_id,
                "questId": quest["id"],
                "title": quest["title"],
                "rank": "B",
                "rewardDilong": 120,
            },
        )
        assert cl2.status_code == 200
        assert cl2.json()["alreadyClaimed"] is True
        mq_after2 = next(c for c in cl2.json()["state"]["characters"] if c["id"] == mq["id"])
        assert mq_after2["affinity"] == old_aff + 15
        assert mq_after2["currency"] == old_money + 250


@pytest.mark.asyncio
async def test_arcadia_external_collect_persists_across_reload_and_archive(monkeypatch):
    """回归：原插件服兑换中心收录后，切换其他标签重新拉取列表（哪怕原服不返回 owned 字段或为旧版 <Item_Name> 免费条目）
    仍永久保持已收录状态、档案页可见、换原服账号严格隔离，且付费条目绝不绕过扣款。"""
    _, headers, char_id = _seed_vtb_auction_scenario("ext_collect_persist")

    async def _fake_proxy(*, base_url: str, path: str, method: str = "GET", token: str = "", body=None):
        if path == "/api/auth/login" and method == "POST":
            uname = (body or {}).get("username", "sssss")
            return {
                "ok": True,
                "status": 200,
                "data": {
                    "token": f"tok_{uname}",
                    "user": {"id": f"u_{uname}", "username": uname, "points": 0},
                },
            }
        if path == "/api/health":
            return {"ok": True, "status": 200, "data": {"ok": True}}
        if path == "/api/auth/me":
            uname = "other_user" if token == "tok_other_user" else "sssss"
            return {"ok": True, "status": 200, "data": {"user": {"id": f"u_{uname}", "username": uname, "points": 0}}}
        if path.startswith("/api/worldbook/workshop?") and method == "GET":
            # 刻意模拟真实原服：返回的条目完全不带 owned / collected 字段，且含 <Item_Name> 旧格式
            return {
                "ok": True,
                "status": 200,
                "data": {
                    "items": [
                        {
                            "id": "ext_legacy_free_1",
                            "name": "商品: 偏转立场",
                            "authorName": "zc610873289",
                            "category": "商品",
                            "content": "<Item_Name>\n阿卡狄亚·流光偏转宝石项链",
                            "likeCount": 2,
                            "dislikeCount": 0,
                            "updatedAt": "2026-12-29T01:00:00Z",
                        },
                        {
                            "id": "ext_v2_free_2",
                            "name": "商品: 万变衣橱",
                            "authorName": "zc610873289",
                            "category": "商品",
                            "content": json.dumps(
                                {"meta": {"point_price": 0, "redeem_price": 0}, "item": {"item_name": "万变衣橱"}},
                                ensure_ascii=False,
                            ),
                            "likeCount": 1,
                            "dislikeCount": 0,
                            "updatedAt": "2026-12-29T01:00:00Z",
                        },
                        {
                            "id": "ext_from_upstream_license_3",
                            "name": "商品: 肌肉cos服(试用版)",
                            "authorName": "ymel",
                            "category": "商品",
                            "content": "<Item_Name>\n肌肉cos服",
                            "likeCount": 1,
                            "dislikeCount": 0,
                            "updatedAt": "2026-12-29T01:00:00Z",
                        },
                        {
                            "id": "ext_paid_4",
                            "name": "收费传说装备",
                            "authorName": "creator_x",
                            "pointPrice": 500,
                            "redeemPrice": 20,
                            "updatedAt": "2026-12-29T01:00:00Z",
                        },
                    ]
                },
            }
        if path.startswith("/api/default-items"):
            return {"ok": True, "status": 200, "data": {"items": []}}
        if path.startswith("/api/archive?kind=license") and method == "GET":
            if token == "tok_sssss":
                return {
                    "ok": True,
                    "status": 200,
                    "data": {
                        "items": [
                            {"id": "ext_from_upstream_license_3", "name": "商品: 肌肉cos服(试用版)", "authorName": "ymel"}
                        ]
                    },
                }
            return {"ok": True, "status": 200, "data": {"items": []}}
        if path == "/api/worldbook/workshop/ext_legacy_free_1/collect" and method == "POST":
            return {"ok": False, "status": 400, "data": {"error": "只能收录含有效积分价格的单个 v2 商品"}}
        if path == "/api/worldbook/workshop/ext_legacy_free_1/download" and method == "POST":
            return {"ok": True, "status": 200, "data": {"item": {"id": "ext_legacy_free_1", "name": "商品: 偏转立场"}}}
        if path == "/api/worldbook/workshop/ext_v2_free_2/collect" and method == "POST":
            return {"ok": True, "status": 200, "data": {"points": 0, "alreadyOwned": False}}
        if path == "/api/worldbook/workshop/ext_paid_4/collect" and method == "POST":
            return {"ok": False, "status": 402, "data": {"error": "积分不足"}}
        if path == "/api/worldbook/workshop/ext_paid_4/download" and method == "POST":
            raise AssertionError("付费条目绝不允许回退 /download 绕过扣款")
        return {"ok": True, "status": 200, "data": {}}

    monkeypatch.setattr(arcadia_service, "proxy_external_arcadia_request", _fake_proxy)
    monkeypatch.setattr("app.api.arcadia_routes.proxy_external_arcadia_request", _fake_proxy)
    monkeypatch.setattr(arcadia_service, "validate_public_arcadia_server_url", lambda u: u.strip().rstrip("/"))

    transport = ASGITransport(app=app)
    async with AsyncClient(transport=transport, base_url="http://test") as client:
        # 1. 登录原插件服账号 sssss
        lg = await client.post(
            "/api/arcadia/external/login",
            headers=headers,
            json={"serverUrl": "http://154.36.164.139", "username": "sssss", "password": "Password123!"},
        )
        assert lg.status_code == 200, lg.text

        # 2. 首次拉兑换中心：ext_from_upstream_license_3 来自上游 license 应直接为 owned=True，其余为 False
        w0 = await client.get("/api/arcadia/workshop?source=external", headers=headers)
        assert w0.status_code == 200, w0.text
        map0 = {it["id"]: it for it in w0.json()["items"]}
        assert map0["ext_legacy_free_1"]["owned"] is False
        assert map0["ext_v2_free_2"]["owned"] is False
        assert map0["ext_from_upstream_license_3"]["owned"] is True

        # 3. 分别收录旧格式免费条目与 v2 免费条目
        c1 = await client.post(
            "/api/arcadia/workshop/ext_legacy_free_1/collect",
            headers=headers,
            json={
                "source": "external",
                "free": True,
                "expectedPrice": 0,
                "ifUpdatedAt": "2026-12-29T01:00:00Z",
                "externalItem": map0["ext_legacy_free_1"],
            },
        )
        assert c1.status_code == 200, c1.text

        c2 = await client.post(
            "/api/arcadia/workshop/ext_v2_free_2/collect",
            headers=headers,
            json={
                "source": "external",
                "free": True,
                "expectedPrice": 0,
                "ifUpdatedAt": "2026-12-29T01:00:00Z",
                "externalItem": map0["ext_v2_free_2"],
            },
        )
        assert c2.status_code == 200, c2.text

        # 4. 模拟切换其他标签再回到兑换中心重新拉取列表：必须全部稳定保持 owned=True
        w1 = await client.get("/api/arcadia/workshop?source=external", headers=headers)
        assert w1.status_code == 200, w1.text
        map1 = {it["id"]: it for it in w1.json()["items"]}
        assert map1["ext_legacy_free_1"]["owned"] is True
        assert map1["ext_v2_free_2"]["owned"] is True
        assert map1["ext_from_upstream_license_3"]["owned"] is True
        assert map1["ext_paid_4"]["owned"] is False

        # 5. 档案页同样可见原插件服已收录的 3 条兑换权（且去重）
        arc = await client.get(f"/api/arcadia/archive?characterId={char_id}", headers=headers)
        assert arc.status_code == 200, arc.text
        lic_ids = [x["entryId"] for x in arc.json()["licenses"]]
        assert "ext_legacy_free_1" in lic_ids
        assert "ext_v2_free_2" in lic_ids
        assert "ext_from_upstream_license_3" in lic_ids

        # 6. 付费条目积分不足返 402，绝不回退 /download 且仍为未收录
        c_paid = await client.post(
            "/api/arcadia/workshop/ext_paid_4/collect",
            headers=headers,
            json={"source": "external", "free": False, "expectedPrice": 500, "ifUpdatedAt": "2026-12-29T01:00:00Z"},
        )
        assert c_paid.status_code == 402

        # 7. 切换到另一原服账号 other_user：sssss 的已收录记录绝不串号到 other_user
        lg2 = await client.post(
            "/api/arcadia/external/login",
            headers=headers,
            json={"serverUrl": "http://154.36.164.139", "username": "other_user", "password": "Password123!"},
        )
        assert lg2.status_code == 200, lg2.text
        w2 = await client.get("/api/arcadia/workshop?source=external", headers=headers)
        map2 = {it["id"]: it for it in w2.json()["items"]}
        assert map2["ext_legacy_free_1"]["owned"] is False
        assert map2["ext_v2_free_2"]["owned"] is False
        assert map2["ext_from_upstream_license_3"]["owned"] is False


@pytest.mark.asyncio
async def test_arcadia_external_workshop_category_and_quality_filtering(monkeypatch):
    """回归：原插件服为 v1 或忽略 productCategory/quality 参数时，切「纹身」「改造」「饰品」「传说」等标签必须严格筛选，
    同时正确解析 v1 `<Item_Name>` 文本格式与自动补拉 v1 `category=` 分类及后续分页。"""
    _, headers, _ = _seed_vtb_auction_scenario("ext_filter")

    v1_catalog = [
        {
            "id": "v1_1",
            "name": "改造: 完美身材药剂",
            "authorName": "chenye123456",
            "category": "改造",
            "content": "<Item_Name>\n物品名称：全相潜能塑态血清\n<Item_Data>\n重塑体态的基因药剂\n<Price>\n120",
        },
        {
            "id": "v1_2",
            "name": "商品: 幻形衣",
            "authorName": "zc610873289",
            "category": "商品",
            "content": "<Item_Name>\n阿卡狄亚·千幻流光手镯\n<Item_Data>\n品质：传说\n可自由变换服装外观",
        },
        {
            "id": "v1_3",
            "name": "商品: 偏转立场",
            "authorName": "zc610873289",
            "category": "商品",
            "content": "<Item_Name>\n阿卡狄亚·流光偏转宝石项链\n<Item_Data>\n偏转物理冲击的饰品",
        },
        {
            "id": "v1_4",
            "name": "纹身: 星芒契约印",
            "authorName": "inkmaster",
            "category": "商品",
            "content": "<Item_Name>\n星芒契约纹身\n<Item_Data>\n品质：史诗\n浮现于锁骨的契约纹身",
        },
    ]

    async def _fake_proxy(*, base_url: str, path: str, method: str = "GET", token: str = "", body=None):
        if path == "/api/auth/login" and method == "POST":
            return {"ok": True, "status": 200, "data": {"token": "tok_v1", "user": {"username": "sssss", "points": 0}}}
        if path in ("/api/health", "/api/auth/me"):
            return {"ok": True, "status": 200, "data": {"ok": True, "user": {"username": "sssss", "points": 0}}}
        if path.startswith("/api/worldbook/workshop?"):
            # 刻意模拟 v1 服务端：完全忽略 productCategory 和 quality，仅认 category；不返回 qualityFilter 标志
            if "category=%E6%94%B9%E9%80%A0" in path:
                return {"ok": True, "status": 200, "data": {"total": 1, "items": [v1_catalog[0]]}}
            return {"ok": True, "status": 200, "data": {"total": len(v1_catalog), "items": v1_catalog}}
        return {"ok": True, "status": 200, "data": {"items": []}}

    monkeypatch.setattr(arcadia_service, "proxy_external_arcadia_request", _fake_proxy)
    monkeypatch.setattr("app.api.arcadia_routes.proxy_external_arcadia_request", _fake_proxy)
    monkeypatch.setattr(arcadia_service, "validate_public_arcadia_server_url", lambda u: u.strip().rstrip("/"))

    transport = ASGITransport(app=app)
    async with AsyncClient(transport=transport, base_url="http://test") as client:
        lg = await client.post(
            "/api/arcadia/external/login",
            headers=headers,
            json={"serverUrl": "http://154.36.164.139", "username": "sssss", "password": "Password123!"},
        )
        assert lg.status_code == 200

        # 1. 切换「纹身」标签：绝不能混入 改造/饰品/装备，只返回真正的纹身条目
        r_tat = await client.get("/api/arcadia/workshop?source=external&productCategory=纹身", headers=headers)
        assert r_tat.status_code == 200
        tat_items = r_tat.json()["items"]
        assert [x["id"] for x in tat_items] == ["v1_4"]
        assert tat_items[0]["productCategory"] == "纹身"
        assert tat_items[0]["quality"] == "史诗"
        assert "<Item_Name>" not in tat_items[0]["summary"]

        # 2. 切换「武器」标签（原服中没有武器）：应返回干净的空列表，绝不退化为全库展示
        r_wpn = await client.get("/api/arcadia/workshop?source=external&productCategory=武器", headers=headers)
        assert r_wpn.status_code == 200
        assert r_wpn.json()["items"] == []

        # 3. 切换「改造」标签：命中 改造: 完美身材药剂 且自动提取 <Price>=120 与干净简介
        r_mod = await client.get("/api/arcadia/workshop?source=external&productCategory=改造", headers=headers)
        assert r_mod.status_code == 200
        mod_items = r_mod.json()["items"]
        assert [x["id"] for x in mod_items] == ["v1_1"]
        assert mod_items[0]["redeemPrice"] == 120
        assert "重塑体态的基因药剂" in mod_items[0]["summary"]

        # 4. 切换「品质=传说」标签：只返回传说品质条目
        r_leg = await client.get("/api/arcadia/workshop?source=external&quality=传说", headers=headers)
        assert r_leg.status_code == 200
        assert [x["id"] for x in r_leg.json()["items"]] == ["v1_2"]


