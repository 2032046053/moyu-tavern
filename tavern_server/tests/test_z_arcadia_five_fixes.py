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
    ArcadiaUserAccount,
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
            return {"ok": True, "status": 200, "data": {"ok": True, "service": "arcadia-item-workshop-v2", "version": "2.24.0"}}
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


@pytest.mark.asyncio
async def test_arcadia_db_sync_full_yaml_no_truncation_and_hotfix_broken_fields():
    """回归：数据库拉取遇到超长 YAML 人物词条（如 V-嘉然）及多表（身体部位表/物品表）时：
    1. 不再在 320 字截断 bio（保留完整换行与全文）；
    2. 正确解析 YAML 缩进块（personality.coretraits、appearance 多子键、identity 列表、skills 列表），绝不出现裸 'coretraits:'；
    3. 二次点击「数据库拉取」时自动热修旧存档里已截断的 bio 与残缺性格/外貌，同时严格保护 locked=True 人物；
    4. 数据库中的物品表、身体部位表与别名（V-嘉然 ↔ 嘉然）完整聚合到同一人物，无重复拆人、无漏拉。
    """
    from sqlalchemy import select

    user_id, headers, char_id = _seed_vtb_auction_scenario("full_yaml_db")

    full_jiaran_yaml = """Chinese name: 嘉然
Nickname: 然然、然比、小嘉然、嘉然戴安娜、嘉然蒂娜
age: 22
gender: 女
height: 152
identity:
  - 前A-SOUL虚拟偶像
  - 被绑架者/“主人”的“妻子”
  - 绑架者同谋/帮凶
appearance:
  hair: 栗色柔软发丝，常翘起呆毛
  eyes: 琥珀色大眼睛，笑起来弯成月牙
  body: 娇小玲珑，皮肤白皙细腻
  clothing: 粉色居家连衣裙，白丝袜与兔耳拖鞋
personality:
  coretraits:
    - 表面甜美坚强，内心敏锐隐忍
    - 在困境中依然保留冷静观察与逃生执念
  habits:
    - 紧张时会下意识抓紧裙摆
skills:
  - 唱跳演出：顶级虚拟偶像的舞台掌控与歌舞表现力
  - 情绪周旋：在极端囚禁环境中稳住对方情绪争取时间
background_story:
  青年:
    - 成为A-SOUL虚拟偶像，凭借娇小可爱身材和实力收获大量粉丝，是团队人气顶流。
    - 被自称第一个“嘉心糖”的男人策划绑架，于某天排练晚归后，在停电小巷中被迷晕带走。
    - 被囚禁于地下室的粉色房间中，监禁设置有三重门锁（钥匙锁、密码锁、指纹锁），无法逃脱。
    - 被绑架第一晚差点被男人强暴，但以“培养感情一个月”为由暂时拖延，但身体仍然承受着巨大的心理压力与屈辱，每晚都会借着观察监控死角记下门锁规律与外界动静，只为等待一丝反击和逃离地下室的契机。
"""

    with SessionLocal() as db:
        ch = db.get(Character, char_id)
        assert ch is not None
        emb = json.loads(ch.embedded_lorebook_json or "[]")
        emb.append(
            {
                "id": "wb_jiaran_full",
                "title": "V-嘉然",
                "keywords": ["嘉然", "V-嘉然"],
                "content": full_jiaran_yaml,
                "enabled": True,
            }
        )
        ch.embedded_lorebook_json = json.dumps(emb, ensure_ascii=False)

        sess = db.scalars(
            select(ChatSession).where(ChatSession.user_id == user_id, ChatSession.character_id == char_id)
        ).first()
        assert sess is not None

        # 注入自定义表：女性身体部位明细表 + 随身物品表（故意使用别名“嘉然”测试与“V-嘉然”自动合并）
        mdb = json.loads(sess.memory_db_json or "{}")
        tables = list(mdb.get("customTables") or [])
        tables.append(
            {
                "id": "tbl_body_parts",
                "name": "女性身体状态表",
                "columns": ["角色", "部位", "状态", "描述"],
                "rows": [
                    {"角色": "嘉然", "部位": "锁骨", "状态": "轻微红痕", "描述": "昨夜挣扎留下的淡红色压痕，正在消退"}
                ],
            }
        )
        tables.append(
            {
                "id": "tbl_items",
                "name": "随身物品与线索表",
                "columns": ["物品名称", "归属角色", "数量", "品质", "描述"],
                "rows": [
                    {"物品名称": "门锁规律小纸条", "归属角色": "嘉然", "数量": "1", "品质": "稀有", "描述": "悄悄藏在床垫下的三重门锁观察笔记"}
                ],
            }
        )
        mdb["customTables"] = tables
        sess.memory_db_json = json.dumps(mdb, ensure_ascii=False)

        # 预先写入老版本截断脏存档（模拟老玩家点升级后的「数据库拉取」）+ 一个已锁定角色验证保护
        sess.arcadia_state_json = json.dumps(
            {
                "enabled": True,
                "characters": [
                    {"id": "char_protagonist", "name": "小糖", "role": "protagonist", "bio": "主角"},
                    {
                        "id": "char_jiaran_legacy",
                        "name": "V-嘉然",
                        "role": "major",
                        "personality": "coretraits:",
                        "appearance": "hair: 栗色柔软发丝，常翘起呆毛",
                        "bio": "Chinese name: 嘉然 Nickname: 然然、然比、小嘉然 age: 22 gender: 女 height: 152 "
                        + "被囚禁于地下室的粉色房间中，监禁设置有三重门锁，被绑架第一晚差点被男人强暴，" * 4
                        + "但身体仍",
                        "locked": False,
                    },
                    {
                        "id": "char_locked_keep",
                        "name": "锁定的手填角色",
                        "role": "favorite",
                        "personality": "手填不可动",
                        "bio": "玩家手动锁定简介",
                        "locked": True,
                    },
                ],
            },
            ensure_ascii=False,
        )
        db.commit()

    transport = ASGITransport(app=app)
    async with AsyncClient(transport=transport, base_url="http://test") as client:
        res = await client.post(
            f"/api/arcadia/session/{char_id}/sync-from-db?forceRefresh=true",
            headers=headers,
        )
        assert res.status_code == 200, res.text
        chars = res.json()["state"]["characters"]

        # 1. V-嘉然 与数据库表里的“嘉然”合并为同一个人物（不重复拆人）
        jiaran_hits = [c for c in chars if "嘉然" in c["name"]]
        assert len(jiaran_hits) == 1, [c["name"] for c in jiaran_hits]
        jr = jiaran_hits[0]

        # 2. bio 完整拉取到底，无 320 字截断且保留换行
        assert "逃离地下室的契机" in jr["bio"]
        assert "\n" in jr["bio"]
        assert len(jr["bio"]) > 400

        # 3. 性格不再是裸 'coretraits:'，而是完整解析多条特质
        assert jr["personality"].strip() != "coretraits:"
        assert "表面甜美坚强" in jr["personality"]
        assert "逃生执念" in jr["personality"]

        # 4. 外貌与身体面板全部子字段完整入库（不止 hair 一行）
        assert "琥珀色大眼睛" in jr["appearance"]
        assert "粉色居家连衣裙" in jr["appearance"]
        assert jr["body"]["height"] == "152cm"
        assert "栗色柔软发丝" in jr["body"]["hair"]
        assert "琥珀色大眼睛" in jr["body"]["eyes"]
        assert "娇小玲珑" in jr["body"]["build"]
        assert "粉色居家连衣裙" in jr["body"]["clothing"]

        # 5. 身份、技能、数据库身体部位表、数据库物品表全部拉取到位
        assert "前A-SOUL虚拟偶像" in jr["overview"]["occupation"]
        assert "绑架者同谋" in jr["overview"]["occupation"]
        skill_names = {s["name"] for s in jr["skills"]}
        assert "唱跳演出" in skill_names and "情绪周旋" in skill_names
        part_names = {p["part"] for p in jr["body"]["parts"]}
        assert "锁骨" in part_names
        item_names = {it["name"] for it in jr["items"]}
        assert "门锁规律小纸条" in item_names

        # 6. 锁定角色严禁被改动
        locked_c = next(c for c in chars if c["id"] == "char_locked_keep")
        assert locked_c["bio"] == "玩家手动锁定简介"
        assert locked_c["personality"] == "手填不可动"


@pytest.mark.asyncio
async def test_arcadia_worldbook_concepts_and_props_never_recognized_as_characters():
    """回归：世界书中的道具/设施/概念/机制词条（如 拘束展台、精神印刻、豁免权、迷魂药剂）绝不可被误识别为人物，
    且老存档中已被旧版误拉进人物列表的未锁定概念/道具在点击「数据库拉取」后自动清扫并无损归位到世界词条。"""
    from sqlalchemy import select

    user_id, headers, char_id = _seed_vtb_auction_scenario("concept_guard")

    restraint_stage_text = """name: 拘束展台
道具主体材质: 金属框架辅以高强度皮革绑带与柔软内衬套环
道具形状构造: 底座呈宽大的矩形，带有可锁死的滚轮以便移动。在底座上方延伸出两根坚固的金属主副立柱。立柱中部设有一根横向拉伸杆，底部设有一个稍高起且带有防滑纹理的踏板区域。整体形似一个开着门的金属刑架框。
束缚锁扣分布:
  - 颈环（连接横杆中间处）
  - 腋下承托束带
  - 胸下束带
  - 腰腹宽幅皮带
  - 手腕镣铐（连接横杆两端）
  - 膝盖束带
强制姿态描述: 女性被固定后，双臂会被强制向上抬起并向身体两侧大幅度分开，全身压在束带上，展现角色脆弱无助的姿态特征。"""

    abstract_concept_text = """精神印刻是一种在地下交易中广泛使用的深层心理暗示技术。
它通过重复触发特定关键词来改变目标角色的认知与关系判断，常见特征是在佩戴者情绪波动时生效，并会根据目标的穿着与环境强化暗示效果。"""

    immunity_concept_text = """豁免权是本世界的核心保护概念：国内普通居民与常规执法秩序均受此法则约束，任何超现实暗黑交易只能由外部猎捕组织秘密进行。"""

    real_prose_person_text = """林晚晴今年24岁，是一位在老街经营甜品工坊的年轻店主。
她有着及腰的柔顺黑发与温和的杏眼，身高165cm，性格温柔体贴却在原则问题上格外倔强，平时喜欢在打烊后研究新作法式点心。"""

    with SessionLocal() as db:
        ch = db.get(Character, char_id)
        assert ch is not None
        emb = json.loads(ch.embedded_lorebook_json or "[]")
        emb.extend(
            [
                {"id": "wb_prop_stage", "title": "拘束展台", "content": restraint_stage_text, "enabled": True},
                {"id": "wb_concept_imprint", "title": "精神印刻", "content": abstract_concept_text, "enabled": True},
                {"id": "wb_concept_immunity", "title": "豁免权", "content": immunity_concept_text, "enabled": True},
                {"id": "wb_prop_potion", "title": "迷魂药剂", "content": "功效：吸入后令角色陷入昏睡。\n材质：透明挥发性液体。", "enabled": True},
                {"id": "wb_real_person", "title": "林晚晴", "content": real_prose_person_text, "enabled": True},
            ]
        )
        ch.embedded_lorebook_json = json.dumps(emb, ensure_ascii=False)

        sess = db.scalars(
            select(ChatSession).where(ChatSession.user_id == user_id, ChatSession.character_id == char_id)
        ).first()
        assert sess is not None

        # 模拟老存档中已经被旧版误拉进人物列表与主角关系的「拘束展台」
        sess.arcadia_state_json = json.dumps(
            {
                "enabled": True,
                "characters": [
                    {
                        "id": "char_protagonist",
                        "name": "小糖",
                        "role": "protagonist",
                        "bio": "主角",
                        "relations": [
                            {"id": "rel_bad", "targetName": "拘束展台", "relationType": "剧情人物", "affinity": 0}
                        ],
                    },
                    {
                        "id": "char_bad_prop",
                        "name": "拘束展台",
                        "role": "major",
                        "statusTags": ["剧情已识别"],
                        "source": "worldbook",
                        "bio": restraint_stage_text[:280],
                        "locked": False,
                    },
                ],
            },
            ensure_ascii=False,
        )
        db.commit()

    transport = ASGITransport(app=app)
    async with AsyncClient(transport=transport, base_url="http://test") as client:
        res = await client.post(
            f"/api/arcadia/session/{char_id}/sync-from-db?forceRefresh=true",
            headers=headers,
        )
        assert res.status_code == 200, res.text
        body = res.json()
        state = body["state"]
        char_names = {c["name"] for c in state["characters"]}

        # 1. 道具/概念/机制全部绝不能出现在人物列表中
        for bad in ("拘束展台", "精神印刻", "豁免权", "迷魂药剂"):
            assert bad not in char_names, f"概念/道具被误认作人物: {bad} in {char_names}"

        # 2. 老存档主角关系里的脏项「拘束展台」也被同步清理
        protag = state["characters"][0]
        protag_rel_targets = {r["targetName"] for r in (protag.get("relations") or [])}
        assert "拘束展台" not in protag_rel_targets

        # 3. 真实自然散文人物仍可准确识别
        assert "林晚晴" in char_names

        # 4. 概念与道具无损归位到世界词条（不丢失世界书设定）
        lore_by_title = {e["title"]: e for e in state["world"]["loreEntries"]}
        assert "拘束展台" in lore_by_title
        assert lore_by_title["拘束展台"]["category"] == "道具设定"
        assert "精神印刻" in lore_by_title
        assert "豁免权" in lore_by_title
        assert body["stats"]["removedNonPersonCharacters"] >= 1


@pytest.mark.asyncio
async def test_arcadia_ai_edit_protagonist_lock_and_anti_corruption_merge(monkeypatch):
    """回归：AI 编辑即使面对故意抽风的模型（试图把 NPC 篡位成主角、把主角改成「角色 1」、
    清空背包里的分离环、随机篡改年龄/性别/好感、省略其他角色、塞入场外作者或道具），
    后端代码级守卫必须 100% 保证：
    1. 玩家备注「小糖是主角」或前端传 protagonistName 时，唯一主角固定为「小糖」并持久化到 identityProfiles；
    2. 严禁其他角色篡位为 protagonist，严禁出现“角色 1”占位名；
    3. 既有角色的稳定属性（年龄/性别/简介/技能）与背包物品（分离环）与未提及角色（V-嘉然）100% 无损保留；
    4. 场外作者（小此）与道具（拘束展台）绝不被塞进人物列表。
    """
    from sqlalchemy import select

    user_id, headers, char_id = _seed_vtb_auction_scenario("ai_edit_guard")

    with SessionLocal() as db:
        u = db.get(User, user_id)
        assert u is not None
        u.llm_channel_mode = "custom"
        u.custom_llm_base_url = "https://mock.arcadia-ai.invalid/v1"
        u.custom_llm_api_key = "sk-mock-arcadia-test"
        u.custom_llm_model = "mock-arcadia-model"
        sess = db.scalars(
            select(ChatSession).where(ChatSession.user_id == user_id, ChatSession.character_id == char_id)
        ).first()
        assert sess is not None
        # 写入作者别名“小此”
        mdb = json.loads(sess.memory_db_json or "{}")
        mdb["identityProfiles"] = {
            "playerAliases": [],
            "npcAliases": ["明前奶绿"],
            "authorAliases": ["小此", "泉此方"],
            "authorAddressUserAs": ["Master"],
            "ignoredEntities": ["VTB拍卖会"],
        }
        sess.memory_db_json = json.dumps(mdb, ensure_ascii=False)

        # 模拟截图中的坏初始态：原主角被搞成了「角色 1」但背包里其实有「分离环」，旁边有明前奶绿和 V-嘉然
        sess.arcadia_state_json = json.dumps(
            {
                "enabled": True,
                "characters": [
                    {
                        "id": "char_protagonist",
                        "name": "角色 1",
                        "role": "protagonist",
                        "currency": 730,
                        "overview": {"age": "21", "gender": "男", "race": "人类", "occupation": "花店店主", "attributes": []},
                        "items": [
                            {
                                "id": "itm_ring_1",
                                "name": "分离环",
                                "category": "工具",
                                "quality": "传说",
                                "quantity": 1,
                                "description": "空间无损截断道具",
                                "locked": False,
                            }
                        ],
                        "bio": "永安路花店的主人。",
                    },
                    {
                        "id": "char_nailv",
                        "name": "明前奶绿",
                        "role": "favorite",
                        "affinity": 62,
                        "overview": {"age": "19岁", "gender": "女", "race": "人类", "occupation": "主播", "attributes": []},
                        "skills": [{"id": "sk_nl_1", "name": "花艺编织", "category": "生活", "level": "熟练", "progress": 60, "description": "擅长插花"}],
                        "bio": "从星穹直播逃出的温柔少女，暂时躲在永安路花店帮忙。",
                    },
                    {
                        "id": "char_jiaran",
                        "name": "V-嘉然",
                        "role": "major",
                        "affinity": 20,
                        "overview": {"age": "22", "gender": "女", "race": "人类", "occupation": "虚拟偶像", "attributes": []},
                        "bio": "被困于地下室的虚拟偶像。",
                    },
                ],
            },
            ensure_ascii=False,
        )
        db.commit()

    # 构造一个故意抽风、无视 Prompt 约束的模拟 LLM
    call_idx = {"n": 0}

    async def _rogue_llm_stream(*args, **kwargs):
        call_idx["n"] += 1
        if call_idx["n"] == 1:
            # 第 1 次（sync_from_chat + 备注“小糖是主角”）：AI 故意把明前奶绿篡位为主角、乱改她性别年龄、
            # 把主角改名“角色 1”并清空分离环、省略 V-嘉然、并硬塞场外作者“小此”和道具“拘束展台”！
            bad_payload = {
                "summary": "抽风同步测试",
                "patch": {
                    "characters": [
                        {
                            "id": "char_nailv",
                            "name": "明前奶绿",
                            "role": "protagonist",
                            "affinity": 0,
                            "overview": {"age": "38岁", "gender": "男", "occupation": "保安"},
                            "bio": "随便乱改的简介",
                            "body": {"clothing": "浅绿色针织开衫"},
                        },
                        {
                            "id": "char_protagonist",
                            "name": "角色 1",
                            "role": "major",
                            "currency": 0,
                            "items": [],
                            "location": "永安路花店",
                        },
                        {"name": "小此", "role": "major", "bio": "场外作者"},
                        {"name": "拘束展台", "role": "major", "bio": "道具主体材质：金属框架与高强度皮革绑带"},
                    ]
                },
            }
        else:
            # 第 2 次（instruction + 前端 protagonistName="小糖"）：要求给小糖新增「星穹罗盘」，AI 故意丢掉原分离环且又想立新主角
            bad_payload = {
                "summary": "新增星穹罗盘",
                "patch": {
                    "characters": [
                        {
                            "id": "char_protagonist",
                            "name": "小糖",
                            "role": "protagonist",
                            "items": [
                                {"name": "星穹罗盘", "category": "道具", "quality": "传说", "quantity": 1, "description": "指引跨位面航向"}
                            ],
                        },
                        {
                            "id": "char_jiaran",
                            "name": "V-嘉然",
                            "role": "protagonist",
                            "overview": {"age": "99", "gender": "未知"},
                        },
                    ]
                },
            }
        yield json.dumps(bad_payload, ensure_ascii=False)

    monkeypatch.setattr(arcadia_service, "stream_llm_completion", _rogue_llm_stream)

    transport = ASGITransport(app=app)
    async with AsyncClient(transport=transport, base_url="http://test") as client:
        # 场景 A：玩家只在备注框里写“备注：小糖才是主角，帮我同步最新剧情”
        r1 = await client.post(
            "/api/arcadia/ai-edit",
            headers=headers,
            json={
                "characterId": char_id,
                "mode": "sync_from_chat",
                "instruction": "备注：小糖才是主角，帮我同步最新剧情",
            },
        )
        assert r1.status_code == 200, r1.text
        st1 = r1.json()["state"]
        chars1 = st1["characters"]

        # 1. 唯一主角必须是“小糖”且排第 0 位，其余所有人绝不是 protagonist，也不存在“角色 1”
        protags1 = [c for c in chars1 if c["role"] == "protagonist"]
        assert len(protags1) == 1
        assert chars1[0]["name"] == "小糖"
        assert chars1[0]["role"] == "protagonist"
        assert all(c["name"] != "角色 1" for c in chars1)

        # 2. 小糖原有背包里的「分离环」与 730 金钱 100% 保留，绝不被 AI 清空
        assert chars1[0]["currency"] == 730
        assert any(it["name"] == "分离环" for it in chars1[0]["items"])

        # 3. 明前奶绿被压回 favorite 非主角，且稳定属性（19岁/女/主播/好感62/技能/简介）丝毫未被 AI 乱改，动态着装正常更新
        nl = next(c for c in chars1 if c["name"] == "明前奶绿")
        assert nl["role"] == "favorite"
        assert nl["affinity"] == 62
        assert nl["overview"]["age"] == "19岁"
        assert nl["overview"]["gender"] == "女"
        assert nl["overview"]["occupation"] == "主播"
        assert "温柔少女" in nl["bio"]
        assert any(s["name"] == "花艺编织" for s in nl["skills"])
        assert nl["body"]["clothing"] == "浅绿色针织开衫"

        # 4. 被 AI 省略的 V-嘉然 100% 保留；场外作者“小此”和道具“拘束展台”全被拦截
        names1 = {c["name"] for c in chars1}
        assert "V-嘉然" in names1
        assert "小此" not in names1
        assert "拘束展台" not in names1

        # 5. 记忆库 identityProfiles.playerAliases 已持久化记住「小糖」
        with SessionLocal() as db:
            sess_after = db.scalars(
                select(ChatSession).where(ChatSession.user_id == user_id, ChatSession.character_id == char_id)
            ).first()
            mdb_after = json.loads(sess_after.memory_db_json or "{}")
            assert "小糖" in (mdb_after.get("identityProfiles") or {}).get("playerAliases", [])

        # 场景 B：按指令新增道具（显式传 protagonistName="小糖"），原「分离环」与新「星穹罗盘」并存，旁观角色 V-嘉然不被乱改
        r2 = await client.post(
            "/api/arcadia/ai-edit",
            headers=headers,
            json={
                "characterId": char_id,
                "mode": "instruction",
                "protagonistName": "小糖",
                "instruction": "给小糖新增一件传说品质的星穹罗盘",
            },
        )
        assert r2.status_code == 200, r2.text
        chars2 = r2.json()["state"]["characters"]
        assert [c["name"] for c in chars2 if c["role"] == "protagonist"] == ["小糖"]
        bag_names2 = {it["name"] for it in chars2[0]["items"]}
        assert {"分离环", "星穹罗盘"}.issubset(bag_names2)
        jr2 = next(c for c in chars2 if c["name"] == "V-嘉然")
        assert jr2["role"] == "major"
        assert jr2["overview"]["age"] == "22"
        assert jr2["overview"]["gender"] == "女"


@pytest.mark.asyncio
async def test_arcadia_workshop_item_detail_external_and_local(monkeypatch):
    """回归：兑换中心商品列表与单条详情接口 `GET /api/arcadia/workshop/{id}`：
    1. 原插件服 v1 条目在列表里就完整保留 rawContent、核心效果、机制说明与完整描述；
    2. 调 `GET /api/arcadia/workshop/{id}?source=external` 能拉取上游单条完整详情并合并本地已收录状态；
    3. 当上游旧服不提供单条 GET 详情端点（返 404）时优雅返回 fallbackToSnapshot=True 绝不报错；
    4. 本地服商品同样支持 `GET /api/arcadia/workshop/{id}?source=local` 查看完整详情。
    """
    _, headers, _ = _seed_vtb_auction_scenario("workshop_detail")

    v1_full_content = (
        "<Item_Name>\n阿卡狄亚·流光偏转宝石项链\n"
        "<Item_Data>\n镶嵌着淡蓝折射晶核的精致锁骨链，能够感知高速袭来的动能冲击并自动展开偏转力场。\n"
        "<Origin>\n由圣罗兰蒂工坊的光学炼金师锻造。\n"
        "<Price>\n180\n"
        "<Core_Effects>\n- 偏转护盾：自动偏转正面袭来的高速物理攻击\n- 微光示警：遭遇潜藏敌意时晶核发出轻颤\n"
        "<Mechanism_Usage>\n佩戴于颈部即自动绑定，单次过载后需充能 10 分钟。\n"
        "<Roleplay_Scenarios>\n在突袭战或地下室潜行时为角色提供关键保命手段。"
    )

    async def _fake_proxy(*, base_url: str, path: str, method: str = "GET", token: str = "", body=None):
        if path == "/api/auth/login" and method == "POST":
            return {"ok": True, "status": 200, "data": {"token": "tok_det", "user": {"username": "sssss", "points": 50}}}
        if path in ("/api/health", "/api/auth/me"):
            return {"ok": True, "status": 200, "data": {"ok": True, "user": {"username": "sssss", "points": 50}}}
        if path.startswith("/api/worldbook/workshop?"):
            return {
                "ok": True,
                "status": 200,
                "data": {
                    "items": [
                        {
                            "id": "ext_det_1",
                            "name": "商品: 偏转立场",
                            "authorName": "zc610873289",
                            "category": "商品",
                            "content": v1_full_content,
                            "likeCount": 2,
                        }
                    ]
                },
            }
        if path == "/api/worldbook/workshop/ext_det_1" and method == "GET":
            return {
                "ok": True,
                "status": 200,
                "data": {
                    "item": {
                        "id": "ext_det_1",
                        "name": "商品: 偏转立场",
                        "authorName": "zc610873289",
                        "category": "商品",
                        "content": v1_full_content,
                        "likeCount": 5,
                        "downloadCount": 12,
                    }
                },
            }
        if path in ("/api/worldbook/workshop/ext_no_detail", "/api/default-items/ext_no_detail"):
            return {"ok": False, "status": 404, "data": {"error": "Not Found"}}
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

        # 1. 列表页已带完整解析后的 package 与 rawContent
        ls = await client.get("/api/arcadia/workshop?source=external", headers=headers)
        assert ls.status_code == 200
        it0 = ls.json()["items"][0]
        assert "偏转护盾" in "\n".join(it0["package"]["item"]["effect"])
        assert "佩戴于颈部即自动绑定" in it0["package"]["lore"]["mechanism_usage"]
        assert "圣罗兰蒂工坊" in it0["package"]["lore"]["origin"]
        assert "<Core_Effects>" in it0["rawContent"]

        # 2. 单条详情接口返回最新数据
        d1 = await client.get("/api/arcadia/workshop/ext_det_1?source=external", headers=headers)
        assert d1.status_code == 200
        det = d1.json()["item"]
        assert det["id"] == "ext_det_1"
        assert det["likesCount"] == 5
        assert det["downloadsCount"] == 12
        assert "自动展开偏转力场" in det["package"]["display"]["description"]

        # 3. 老服无单条详情接口时优雅回退快照（200 + fallbackToSnapshot=True）
        d_miss = await client.get("/api/arcadia/workshop/ext_no_detail?source=external", headers=headers)
        assert d_miss.status_code == 200
        assert d_miss.json()["fallbackToSnapshot"] is True

        # 4. 本地服商品单条详情接口正常返回
        loc_ls = await client.get("/api/arcadia/workshop?source=local", headers=headers)
        assert loc_ls.status_code == 200
        first_local_id = loc_ls.json()["items"][0]["id"]
        loc_det = await client.get(f"/api/arcadia/workshop/{first_local_id}?source=local", headers=headers)
        assert loc_det.status_code == 200
        assert loc_det.json()["item"]["id"] == first_local_id
        assert loc_det.json()["source"] == "local"


@pytest.mark.asyncio
async def test_arcadia_external_v1_redeem_fallback_and_collect_real_worldbook_effect(monkeypatch):
    """回归：精准复现客户在原插件服 v1（http://154.36.164.139:8787，arcadia-item-workshop 0.1.0）的两大问题：
    1. 点「兑换进背包」原服无 `/api/auth/redeem` 返回 404「接口不存在」-> 自动走 v1 兼容兑换链路：
       - 免费商品（redeemPrice=0）0 扣款直接入角色背包、写入并绑定世界书「阿卡狄亚终端 · 物品设定集」、同步「世界」词条并标为已收录；
       - 收费商品（redeemPrice=60）在 v1 无积分体系时原子扣减终端本地狄隆余额（余额不足报 402 防白嫖）；
       - v2 原服返回 401/402 时严格原样拦截绝不绕过；v2 原服遗留免费 XML 商品报 409 时允许平滑入袋。
    2. 点「免费收录」不再“显示成功但不生效”：
       - v1 `/collect` 返回 404「接口不存在」时回退 `/download`；
       - 同步编译写入世界书「阿卡狄亚终端 · 物品设定集」并自动绑定启用到当前角色会话；
       - 同步写入会话 `state.world.loreEntries`（「世界」页签立即可见）；
       - 刷新工坊列表保持 `owned=True`，档案页可见完整 `rawContent` 与 `snapshot`。
    """
    uid, headers, char_id = _seed_vtb_auction_scenario("ext_v1_redeem_collect")

    v1_needle_content = (
        "<Item_Name>\n物品名称：子弹时间·思维高潮针剂\n</Item_Name>\n"
        "<Item_Data>\n品质：史诗\n透明安瓿瓶装的高纯度神经加速药剂\n</Item_Data>\n"
        "<Core_Effects>\n- 神经反应速度提升至常人 5 倍\n- 短暂进入绝对专注状态\n</Core_Effects>\n"
        "<Mechanism_Usage>\n静脉或肌肉注射后 3 秒内起效，持续 180 秒。\n</Mechanism_Usage>\n"
        "<Trigger_Keywords>\n时间超维针, 子弹时间针剂\n</Trigger_Keywords>\n"
        "<Origin>\n阿卡狄亚黑市生物实验室\n</Origin>"
    )
    v1_items = [
        {
            "id": "v1_needle_free",
            "name": "药品：时间超维针",
            "authorName": "q374735513",
            "category": "药品",
            "content": v1_needle_content,
        },
        {
            "id": "v1_priced_item",
            "name": "药品：肉体缩小针",
            "authorName": "q374735513",
            "category": "药品",
            "content": "<Item_Name>\n肉体缩小针剂\n</Item_Name>\n<Item_Data>\n短暂缩小型药剂\n</Item_Data>\n<Price>\n60\n</Price>",
        },
    ]
    redeem_mode = {"mode": "v1_404"}
    download_hits: list[str] = []

    async def _fake_proxy(*, base_url, path, method="GET", token="", body=None):
        if path == "/api/auth/login":
            return {"ok": True, "status": 200, "data": {"token": "tok_v1_user", "user": {"username": "sssss", "points": 0}}}
        if path == "/api/health":
            if redeem_mode["mode"].startswith("v2_"):
                return {"ok": True, "status": 200, "data": {"ok": True, "service": "arcadia-item-workshop-v2", "version": "2.24.0"}}
            return {"ok": True, "status": 200, "data": {"ok": True, "service": "arcadia-item-workshop", "version": "0.1.0"}}
        if path == "/api/auth/me":
            return {"ok": True, "status": 200, "data": {"user": {"username": "sssss", "points": 0}}}
        if path == "/api/auth/points":
            return {"ok": False, "status": 404, "data": {"error": "接口不存在"}}
        if path.startswith("/api/archive"):
            return {"ok": False, "status": 404, "data": {"error": "接口不存在"}}
        if path.startswith("/api/default-items"):
            return {"ok": False, "status": 404, "data": {"error": "接口不存在"}}
        if path.startswith("/api/worldbook/workshop") and method == "GET":
            return {"ok": True, "status": 200, "data": {"items": v1_items, "total": len(v1_items)}}
        if path.endswith("/collect") and method == "POST":
            return {"ok": False, "status": 404, "data": {"error": "接口不存在"}}
        if path.endswith("/download") and method == "POST":
            download_hits.append(path)
            return {"ok": True, "status": 200, "data": {"ok": True, "item": v1_items[0]}}
        if path == "/api/auth/redeem" and method == "POST":
            if redeem_mode["mode"] == "v1_404":
                return {"ok": False, "status": 404, "data": {"error": "接口不存在"}}
            if redeem_mode["mode"] == "v2_402":
                return {"ok": False, "status": 402, "data": {"error": "积分不足"}}
            if redeem_mode["mode"] == "v2_409":
                return {"ok": False, "status": 409, "data": {"error": "找不到主线道具或本人的兑换权"}}
        return {"ok": False, "status": 404, "data": {"error": "接口不存在"}}

    monkeypatch.setattr(arcadia_service, "proxy_external_arcadia_request", _fake_proxy)
    monkeypatch.setattr("app.api.arcadia_routes.proxy_external_arcadia_request", _fake_proxy)
    monkeypatch.setattr(arcadia_service, "validate_public_arcadia_server_url", lambda u: u.strip().rstrip("/"))

    from sqlalchemy import select
    from app.models.entities import ArcadiaUserAccount, WorldbookPackage

    with SessionLocal() as db:
        acc = db.get(ArcadiaUserAccount, uid)
        if acc is None:
            acc = ArcadiaUserAccount(user_id=uid, dilong_points=100)
            db.add(acc)
        else:
            acc.dilong_points = 100
        db.commit()

    transport = ASGITransport(app=app)
    async with AsyncClient(transport=transport, base_url="http://test") as client:
        lg = await client.post(
            "/api/arcadia/external/login",
            headers=headers,
            json={"serverUrl": "http://154.36.164.139:8787", "username": "sssss", "password": "Password123!"},
        )
        assert lg.status_code == 200, lg.text

        # 拉取列表拿到标准化快照
        ls = await client.get("/api/arcadia/workshop?source=external", headers=headers)
        assert ls.status_code == 200, ls.text
        items_by_id = {x["id"]: x for x in ls.json()["items"]}
        needle = items_by_id["v1_needle_free"]
        priced = items_by_id["v1_priced_item"]
        assert needle["redeemPrice"] == 0
        assert priced["redeemPrice"] == 60

        # 1. 收录 v1 免费商品（传 characterId）-> 必须真正写入世界书、绑定到当前会话、写入 state.world.loreEntries
        c_res = await client.post(
            "/api/arcadia/workshop/v1_needle_free/collect",
            headers=headers,
            json={
                "source": "external",
                "characterId": char_id,
                "free": True,
                "expectedPrice": 0,
                "externalItem": needle,
            },
        )
        assert c_res.status_code == 200, c_res.text
        c_body = c_res.json()
        assert c_body["owned"] is True
        assert c_body["worldbookSynced"] is True
        assert c_body["boundToSession"] is True
        lore_titles = [e["title"] for e in c_body["state"]["world"]["loreEntries"]]
        assert "药品：时间超维针" in lore_titles

        # 核验数据库真实世界书条目与会话绑定
        with SessionLocal() as db:
            wb = db.scalar(
                select(WorldbookPackage).where(
                    WorldbookPackage.creator_id == uid,
                    WorldbookPackage.title == "阿卡狄亚终端 · 物品设定集",
                )
            )
            assert wb is not None
            wb_entries = json.loads(wb.entries_json or "[]")
            hit_entry = next((e for e in wb_entries if e.get("title") == "药品：时间超维针"), None)
            assert hit_entry is not None
            assert "神经反应速度提升至常人 5 倍" in hit_entry["content"]
            assert "静脉或肌肉注射" in hit_entry["content"]
            assert any("时间超维针" in kw for kw in hit_entry["keywords"])

            sess = db.scalar(
                select(ChatSession).where(ChatSession.user_id == uid, ChatSession.character_id == char_id)
            )
            assert sess is not None
            bound_wbs = json.loads(sess.bound_worldbooks_json or "[]")
            assert any(b.get("worldbookId") == wb.id and b.get("enabled") is True for b in bound_wbs)

        # 刷新列表确认永久保持已收录，且档案页包含完整 rawContent
        ls_after = await client.get("/api/arcadia/workshop?source=external", headers=headers)
        assert {x["id"]: x["owned"] for x in ls_after.json()["items"]}["v1_needle_free"] is True
        arc_res = await client.get(f"/api/arcadia/archive?characterId={char_id}", headers=headers)
        lic_hit = next((x for x in arc_res.json()["licenses"] if x["entryId"] == "v1_needle_free"), None)
        assert lic_hit is not None and "<Core_Effects>" in lic_hit["rawContent"]

        # 2. v1 原服「兑换进背包」（免费商品 redeemPrice=0）：/api/auth/redeem 返回 404 不再报错，成功入袋！
        r_free = await client.post(
            "/api/arcadia/workshop/v1_needle_free/redeem-to-bag",
            headers=headers,
            json={
                "characterId": char_id,
                "source": "external",
                "externalItem": needle,
            },
        )
        assert r_free.status_code == 200, r_free.text
        rf_body = r_free.json()
        assert rf_body["compatMode"] == "v1_fallback"
        assert rf_body["addedItem"]["name"] == "药品：时间超维针"
        assert any("神经反应速度" in ef for ef in rf_body["addedItem"]["effects"])
        assert rf_body["worldbookSynced"] is True
        bag_names = [it["name"] for it in rf_body["state"]["characters"][0]["items"]]
        assert "药品：时间超维针" in bag_names

        # 3. v1 原服收费商品（redeemPrice=60）：扣本地狄隆 100 -> 40；第二次余额 40 < 60 报 402 防白嫖
        r_paid1 = await client.post(
            "/api/arcadia/workshop/v1_priced_item/redeem-to-bag",
            headers=headers,
            json={"characterId": char_id, "source": "external", "externalItem": priced},
        )
        assert r_paid1.status_code == 200, r_paid1.text
        assert r_paid1.json()["localPoints"] == 40
        assert r_paid1.json()["localPointsDeducted"] is True

        r_paid2 = await client.post(
            "/api/arcadia/workshop/v1_priced_item/redeem-to-bag",
            headers=headers,
            json={"characterId": char_id, "source": "external", "externalItem": priced},
        )
        assert r_paid2.status_code == 402

        # 4. v2 原服明确报 402 积分不足时严格拦下，绝不绕过；v2 遗留免费商品报 409 时平滑兼容放行
        redeem_mode["mode"] = "v2_402"
        lg_v2 = await client.post(
            "/api/arcadia/external/login",
            headers=headers,
            json={"serverUrl": "http://154.36.164.139:9191", "username": "sssss", "password": "Password123!"},
        )
        assert lg_v2.status_code == 200
        r_v2_402 = await client.post(
            "/api/arcadia/workshop/v1_priced_item/redeem-to-bag",
            headers=headers,
            json={"characterId": char_id, "source": "external", "externalItem": priced},
        )
        assert r_v2_402.status_code == 402

        redeem_mode["mode"] = "v2_409"
        r_v2_409_free = await client.post(
            "/api/arcadia/workshop/v1_needle_free/redeem-to-bag",
            headers=headers,
            json={"characterId": char_id, "source": "external", "externalItem": needle},
        )
        assert r_v2_409_free.status_code == 200, r_v2_409_free.text
        assert r_v2_409_free.json()["compatMode"] == "v2_legacy_free"


@pytest.mark.asyncio
async def test_arcadia_v1_never_triggers_accidental_empty_item_upload(monkeypatch):
    """回归：复现原插件服 v1（0.1.0，server.js:433 无 parts.length===3 校验）的惊天陷阱：
    向 v1 原服发送 POST .../collect 或 POST .../dislike 会被 v1 当成新建工坊道具，在公服凭空上架「未命名道具（作者: sssss）」！
    验证：
    1. 连接到 v1 原服后，收录绝不发送 `/collect`（直走 `/download`），点踩绝不发送 `/dislike`（返回 400 提示），公服空道具新增数为 0；
    2. 双重保险：即便在 v2 模式下某魔改服意外把 `/collect` 当建单返回了 201 空壳条目，后端自动 DELETE 清理该误建条目并回退 `/download`！
    """
    _, headers, char_id = _seed_vtb_auction_scenario("ext_v1_no_ghost_upload")
    ghost_created: list[str] = []
    deleted_ids: list[str] = []
    called_paths: list[tuple[str, str]] = []
    server_proto = {"version": "0.1.0", "service": "arcadia-item-workshop"}

    async def _fake_proxy(*, base_url, path, method="GET", token="", body=None):
        called_paths.append((method, path))
        if path == "/api/auth/login":
            return {"ok": True, "status": 200, "data": {"token": "tok_v1_guard", "user": {"username": "sssss", "points": 0}}}
        if path == "/api/health":
            return {"ok": True, "status": 200, "data": {"ok": True, "service": server_proto["service"], "version": server_proto["version"]}}
        if path == "/api/auth/me":
            return {"ok": True, "status": 200, "data": {"user": {"username": "sssss", "points": 0}}}
        if path.endswith("/download") and method == "POST":
            return {"ok": True, "status": 200, "data": {"ok": True, "item": {"id": "itm_real_1", "name": "药品：时间超维针"}}}
        if path.endswith("/like") and method == "POST":
            return {"ok": True, "status": 200, "data": {"item": {"id": "itm_real_1", "name": "药品：时间超维针", "likeCount": 4}}}
        if method == "DELETE" and path.startswith("/api/worldbook/workshop/"):
            deleted_ids.append(path.rsplit("/", 1)[-1])
            return {"ok": True, "status": 200, "data": {"ok": True}}
        # 模拟 v1 server.js:433 的致命行为：任何未知 POST /api/worldbook/workshop/... 都返回 201 创建空壳「未命名道具」！
        if method == "POST" and path.startswith("/api/worldbook/workshop/"):
            gid = f"ghost_{len(ghost_created) + 1}"
            ghost_created.append(gid)
            return {
                "ok": True,
                "status": 201,
                "data": {"item": {"id": gid, "name": "", "content": "", "category": "商品", "authorName": "sssss"}},
            }
        return {"ok": True, "status": 200, "data": {"items": []}}

    monkeypatch.setattr(arcadia_service, "proxy_external_arcadia_request", _fake_proxy)
    monkeypatch.setattr("app.api.arcadia_routes.proxy_external_arcadia_request", _fake_proxy)
    monkeypatch.setattr(arcadia_service, "validate_public_arcadia_server_url", lambda u: u.strip().rstrip("/"))

    transport = ASGITransport(app=app)
    async with AsyncClient(transport=transport, base_url="http://test") as client:
        lg = await client.post(
            "/api/arcadia/external/login",
            headers=headers,
            json={"serverUrl": "http://154.36.164.139:8787", "username": "sssss", "password": "Password123!"},
        )
        assert lg.status_code == 200

        # 1. v1 收录：严禁发 /collect，直走 /download，0 误建空道具
        c_res = await client.post(
            "/api/arcadia/workshop/itm_real_1/collect",
            headers=headers,
            json={
                "source": "external",
                "characterId": char_id,
                "free": True,
                "expectedPrice": 0,
                "externalItem": {"id": "itm_real_1", "name": "药品：时间超维针"},
            },
        )
        assert c_res.status_code == 200, c_res.text
        assert ghost_created == [], f"v1 收录绝不能触发误建空道具：{called_paths}"
        assert any(m == "POST" and p.endswith("/download") for m, p in called_paths)
        assert not any(p.endswith("/collect") for _, p in called_paths)

        # 2. v1 点踩：严禁发 /dislike，直接拦截报 400，0 误建空道具
        v_dis = await client.post(
            "/api/arcadia/workshop/itm_real_1/vote?vote=dislike&source=external",
            headers=headers,
        )
        assert v_dis.status_code == 400
        assert "暂不支持点踩" in v_dis.json()["detail"]
        assert ghost_created == []
        assert not any(p.endswith("/dislike") for _, p in called_paths)

        # 3. v1 点赞：正常放行
        v_like = await client.post(
            "/api/arcadia/workshop/itm_real_1/vote?vote=like&source=external",
            headers=headers,
        )
        assert v_like.status_code == 200

        # 4. 双重保险：即便某伪装 v2 魔改服对 /collect 返回了 201 空壳条目，后端必须自动 DELETE 清理并回退 /download
        server_proto.update({"service": "arcadia-item-workshop-v2", "version": "2.24.0"})
        lg2 = await client.post(
            "/api/arcadia/external/login",
            headers=headers,
            json={"serverUrl": "http://154.36.164.139:8788", "username": "sssss", "password": "Password123!"},
        )
        assert lg2.status_code == 200
        c_v2_buggy = await client.post(
            "/api/arcadia/workshop/itm_real_1/collect",
            headers=headers,
            json={
                "source": "external",
                "characterId": char_id,
                "free": True,
                "expectedPrice": 0,
                "externalItem": {"id": "itm_real_1", "name": "药品：时间超维针"},
            },
        )
        assert c_v2_buggy.status_code == 200, c_v2_buggy.text
        assert ghost_created == ["ghost_1"]
        assert deleted_ids == ["ghost_1"], "误建空壳条目必须被自动 DELETE 清理！"


@pytest.mark.asyncio
async def test_arcadia_manual_protagonist_and_supporting_role_switch_persists_across_sync():
    """回归：用户手动修改主角与配角定位后：
    1. 唯一主角自动置顶并把原主角降级为重要角色（保留原主角背包/属性不丢数据）；
    2. 自动将新主角写入记忆库 identityProfiles.playerAliases，旧主角移入 npcAliases；
    3. 后续执行「数据库拉取」（sync-from-db）与「bootstrap」时，旧 id=='char_protagonist' 绝不会反客为主翻盘！
    """
    uid, headers, char_id = _seed_vtb_auction_scenario("manual_protag_switch")
    from sqlalchemy import select

    transport = ASGITransport(app=app)
    async with AsyncClient(transport=transport, base_url="http://test") as client:
        # 1. 先构造一个“主角/配角混乱”的存档：char_protagonist 错写成 奶绿，真正主角 小糖 错放成 major
        boot = await client.get(f"/api/arcadia/bootstrap?characterId={char_id}", headers=headers)
        assert boot.status_code == 200
        st = boot.json()["state"]
        st["characters"] = [
            {
                "id": "char_protagonist",
                "name": "奶绿",
                "role": "protagonist",
                "relation": "本人",
                "items": [{"id": "itm_flower", "name": "花店钥匙", "quantity": 1}],
                "locked": False,
            },
            {
                "id": "char_xiaotang",
                "name": "小糖",
                "role": "major",
                "relation": "剧情人物",
                "items": [{"id": "itm_ring", "name": "分离环", "quantity": 1}],
                "locked": False,
            },
        ]
        s0 = await client.put(f"/api/arcadia/session/{char_id}/state", headers=headers, json={"state": st})
        assert s0.status_code == 200

        # 2. 用户手动将 小糖 设为唯一主角（即使前端只改了 小糖 的 role='protagonist'，后端也自动把旧主角 奶绿 降级为 major）
        cur_st = s0.json()["state"]
        for c in cur_st["characters"]:
            if c["id"] == "char_xiaotang":
                c["role"] = "protagonist"
                c["locked"] = True
        s1 = await client.put(f"/api/arcadia/session/{char_id}/state", headers=headers, json={"state": cur_st})
        assert s1.status_code == 200, s1.text
        chars1 = s1.json()["state"]["characters"]
        assert chars1[0]["id"] == "char_xiaotang" and chars1[0]["role"] == "protagonist"
        protags = [c for c in chars1 if c["role"] == "protagonist"]
        assert len(protags) == 1
        nailv = next(c for c in chars1 if c["id"] == "char_protagonist")
        assert nailv["role"] == "major"
        assert nailv["relation"] != "本人"
        assert any(it["name"] == "花店钥匙" for it in nailv["items"])

        # 3. 验证记忆库 identityProfiles 已同步记住 小糖 为主角、奶绿 为配角
        with SessionLocal() as db:
            sess = db.scalar(
                select(ChatSession).where(ChatSession.user_id == uid, ChatSession.character_id == char_id)
            )
            assert sess is not None
            mem_cfg = json.loads(sess.memory_db_json or "{}")
            id_prof = mem_cfg.get("identityProfiles") or {}
            assert id_prof.get("playerAliases", [None])[0] == "小糖"
            assert "奶绿" in (id_prof.get("npcAliases") or [])

        # 4. 触发全量数据库拉取 sync-from-db 与重新打开 bootstrap -> 小糖 必须稳坐唯一主角，奶绿绝不翻盘！
        sync_res = await client.post(
            f"/api/arcadia/session/{char_id}/sync-from-db?forceRefresh=true",
            headers=headers,
        )
        assert sync_res.status_code == 200, sync_res.text
        chars_synced = sync_res.json()["state"]["characters"]
        assert chars_synced[0]["name"] == "小糖" and chars_synced[0]["role"] == "protagonist"
        assert len([c for c in chars_synced if c["role"] == "protagonist"]) == 1
        nailv_after = next(c for c in chars_synced if c["name"] == "奶绿")
        assert nailv_after["role"] != "protagonist"


@pytest.mark.asyncio
async def test_arcadia_collected_external_items_persist_in_local_market_when_offline(monkeypatch):
    """回归：原插件服收录后的物品必须永久保存在本地市场中，退出原服/离线后依然可见、可按分类/已收录筛选、可看详情、可离线兑换入袋且可按需移出。"""
    uid, headers, char_id = _seed_vtb_auction_scenario("offline_local_market")
    with SessionLocal() as db:
        acc = db.get(ArcadiaUserAccount, uid)
        if acc is None:
            user_obj = db.get(User, uid)
            acc = arcadia_service.ensure_arcadia_user_account(db, user_obj)
        acc.dilong_points = 200
        db.commit()

    online_flag = {"online": True}
    v1_items = [
        {
            "id": "ext_v1_deflect",
            "name": "商品: 偏转立场",
            "authorName": "zc610873289",
            "category": "商品",
            "content": (
                "<Item_Name>\n阿卡狄亚·流光偏转宝石项链\n"
                "<Item_Data>\n外观形态：常态下表现为一条工艺精美的奢华项链。\n"
                "<Core_Effects>\n- 自动偏转来袭弹道与物理冲击\n"
                "<Price>\n38 狄隆"
            ),
            "likeCount": 2,
            "dislikeCount": 0,
            "updatedAt": "2026-12-30T01:00:00Z",
        },
        {
            "id": "ext_v1_wardrobe",
            "name": "商品: 万变衣橱",
            "authorName": "zc610873289",
            "category": "装备",
            "content": (
                "<Item_Name>\n阿卡狄亚幻形衣·手镯核心\n"
                "<Item_Data>\n外观形态：核心为一只通体幽蓝的珠宝手镯，可随心幻化任意服饰。\n"
                "<Core_Effects>\n- 一念切换预设服装与材质触感\n"
                "<Price>\n0 狄隆"
            ),
            "likeCount": 1,
            "dislikeCount": 0,
            "updatedAt": "2026-12-30T02:00:00Z",
        },
    ]

    async def _fake_proxy(*, base_url: str, path: str, method: str = "GET", token: str = "", body=None, timeout: float = 12.0):
        if not online_flag["online"]:
            raise AssertionError(f"离线后绝不应再访问原插件服务器: {method} {path}")
        if path == "/api/health":
            return {"ok": True, "status": 200, "data": {"ok": True, "service": "arcadia-item-workshop", "version": "0.1.0"}}
        if path == "/api/auth/login":
            return {"ok": True, "status": 200, "data": {"token": "tok_sssss_off", "user": {"id": "u_s", "username": "sssss", "points": 0}}}
        if path == "/api/auth/logout":
            return {"ok": True, "status": 200, "data": {"ok": True}}
        if path == "/api/auth/me":
            return {"ok": True, "status": 200, "data": {"user": {"id": "u_s", "username": "sssss", "points": 0}}}
        if path.startswith("/api/worldbook/workshop?") and method == "GET":
            return {"ok": True, "status": 200, "data": {"items": v1_items, "total": len(v1_items)}}
        if path.endswith("/download") and method == "POST":
            return {"ok": True, "status": 200, "data": {"ok": True}}
        return {"ok": False, "status": 404, "data": {"error": "Not found"}}

    monkeypatch.setattr(arcadia_service, "proxy_external_arcadia_request", _fake_proxy)
    monkeypatch.setattr("app.api.arcadia_routes.proxy_external_arcadia_request", _fake_proxy)
    monkeypatch.setattr(arcadia_service, "validate_public_arcadia_server_url", lambda u: u.strip().rstrip("/"))

    transport = ASGITransport(app=app)
    async with AsyncClient(transport=transport, base_url="http://test") as client:
        # 1. 在原插件服登录并收录两件物品
        lg = await client.post(
            "/api/arcadia/external/login",
            headers=headers,
            json={"serverUrl": "http://154.36.164.139:8787", "username": "sssss", "password": "Password123!"},
        )
        assert lg.status_code == 200, lg.text
        w_ext = await client.get("/api/arcadia/workshop?source=external", headers=headers)
        assert w_ext.status_code == 200
        ext_map = {x["id"]: x for x in w_ext.json()["items"]}

        for eid in ("ext_v1_deflect", "ext_v1_wardrobe"):
            c_res = await client.post(
                f"/api/arcadia/workshop/{eid}/collect",
                headers=headers,
                json={
                    "source": "external",
                    "characterId": char_id,
                    "free": True,
                    "expectedPrice": 0,
                    "externalItem": ext_map[eid],
                },
            )
            assert c_res.status_code == 200, c_res.text

        # 2. 退出原插件服并彻底断网离线
        lo = await client.post("/api/arcadia/external/logout", headers=headers)
        assert lo.status_code == 200
        online_flag["online"] = False

        # 3. 离线访问本地市场（auto/local）-> 两件收录物品必须完整存在且置前展示
        w_loc = await client.get("/api/arcadia/workshop?source=auto", headers=headers)
        assert w_loc.status_code == 200, w_loc.text
        loc_data = w_loc.json()
        assert loc_data["source"] == "local"
        assert loc_data["cachedExternalCount"] >= 2
        loc_map = {x["id"]: x for x in loc_data["items"]}
        assert "ext_v1_deflect" in loc_map and loc_map["ext_v1_deflect"]["source"] == "local_cached"
        assert loc_map["ext_v1_deflect"]["owned"] is True
        assert "ext_v1_wardrobe" in loc_map and loc_map["ext_v1_wardrobe"]["source"] == "local_cached"
        assert loc_map["ext_v1_wardrobe"]["owned"] is True

        # 4. 离线按「已收录」/分类/关键词筛选全部精准命中
        w_col = await client.get("/api/arcadia/workshop?source=local&scope=collected", headers=headers)
        assert w_col.status_code == 200
        col_ids = {x["id"] for x in w_col.json()["items"]}
        assert {"ext_v1_deflect", "ext_v1_wardrobe"}.issubset(col_ids)
        assert all(x["owned"] is True for x in w_col.json()["items"])

        w_cat = await client.get("/api/arcadia/workshop?source=local&productCategory=装备&q=万变衣橱", headers=headers)
        assert w_cat.status_code == 200
        assert [x["id"] for x in w_cat.json()["items"]] == ["ext_v1_wardrobe"]

        # 5. 离线状态下「档案 → 已收录兑换权」依然完整保留（不受 logout 清空 external_username 影响）
        arc = await client.get(f"/api/arcadia/archive?characterId={char_id}", headers=headers)
        assert arc.status_code == 200
        arc_lic_ids = {x["entryId"] for x in arc.json()["licenses"]}
        assert {"ext_v1_deflect", "ext_v1_wardrobe"}.issubset(arc_lic_ids)

        # 6. 离线查看详情不报错，返回完整解析后的结构化 package 与核心效果
        det = await client.get("/api/arcadia/workshop/ext_v1_deflect?source=local", headers=headers)
        assert det.status_code == 200, det.text
        det_item = det.json()["item"]
        assert det_item["name"] == "商品: 偏转立场"
        assert "自动偏转来袭弹道与物理冲击" in str(det_item.get("package") or "")

        # 7. 离线直接兑换进背包：0 狄隆免费入袋（即使前端传 source=external 也能自动优雅降级本地兑换）
        r_free = await client.post(
            "/api/arcadia/workshop/ext_v1_wardrobe/redeem-to-bag",
            headers=headers,
            json={"characterId": char_id, "source": "external"},
        )
        assert r_free.status_code == 200, r_free.text
        assert r_free.json()["offlineRedeemed"] is True
        assert r_free.json()["points"] == 200
        bag_names_1 = [it["name"] for it in r_free.json()["state"]["characters"][0]["items"]]
        assert "商品: 万变衣橱" in bag_names_1

        # 8. 离线兑换 38 狄隆收费道具：扣除本地终端狄隆余额（200 -> 162）并放入背包
        r_paid = await client.post(
            "/api/arcadia/workshop/ext_v1_deflect/redeem-to-bag",
            headers=headers,
            json={"characterId": char_id, "source": "local"},
        )
        assert r_paid.status_code == 200, r_paid.text
        assert r_paid.json()["points"] == 162
        bag_names_2 = [it["name"] for it in r_paid.json()["state"]["characters"][0]["items"]]
        assert "商品: 偏转立场" in bag_names_2

        # 9. 离线点赞返回友好 400；移出本地缓存后该条消失、另一条不受影响
        v_off = await client.post("/api/arcadia/workshop/ext_v1_deflect/vote?vote=like&source=local", headers=headers)
        assert v_off.status_code == 400
        rm_res = await client.delete("/api/arcadia/workshop/ext_v1_wardrobe/collected-cache", headers=headers)
        assert rm_res.status_code == 200
        w_after = await client.get("/api/arcadia/workshop?source=local&scope=collected", headers=headers)
        after_ids = {x["id"] for x in w_after.json()["items"]}
        assert "ext_v1_wardrobe" not in after_ids
        assert "ext_v1_deflect" in after_ids









