"""墨屿酒馆原生「阿卡狄亚终端」（ArcadiaItemWorkshop-v2 深度整合）端到端回归测试：
1. 上游 GitHub 仓库实时追踪同步（版本升级 + 词库热更新 + 离线基线容错）；
2. 会话 7 大模块持久化与酒馆主对话正文提示词编译注入（静态常驻块 + 动态实况块）；
3. 阿卡狄亚网络全流程：发布 v2 道具、多维筛选、赞踩、付费收录与作者收益分成、一键兑换进角色背包；
4. 万界频道三身份（角色/匿名）留言与隐私隔离；
5. 任务领奖防重领、E~SSS 八档跨聊天成就与称号解锁佩戴、物品编译导出至酒馆世界书、AI 编辑直连模型更新。
"""

import json
import uuid

import pytest
from httpx import ASGITransport, AsyncClient

from app.core.database import Base, SessionLocal, engine, run_lightweight_migrations
from app.core.security import create_access_token, hash_password
from app.main import app
from app.models.entities import Character, ChatSession, User, WorldbookPackage
from app.services import arcadia_service


def _create_user_and_char(tag: str, *, is_admin: bool = True) -> tuple[str, dict[str, str], str]:
    Base.metadata.create_all(bind=engine)
    run_lightweight_migrations()
    suffix = f"{tag}_{uuid.uuid4().hex[:6]}"
    with SessionLocal() as db:
        user = User(
            email=f"arc_{suffix}@test.local",
            password_hash=hash_password("Pass123456!"),
            nickname=f"旅者_{suffix}",
            is_active=True,
            is_admin=is_admin,  # 管理员免发言冷却便于连测多身份留言；普通用户用于权限回归校验
            wallet_balance=20.0,
            llm_channel_mode="custom",
            custom_llm_base_url="https://mock.example.com/v1",
            custom_llm_api_key="sk-arcadia-test",
            custom_llm_model="claude-test",
        )
        db.add(user)
        db.flush()

        ch = Character(
            owner_id=user.id,
            is_official=False,
            name="艾琳娜",
            title="圣罗兰蒂领航员",
            tagline="随身携带分离环与星辉印信的旅伴",
            system_persona="艾琳娜角色设定",
            opening_message="下城商业区的早春微风吹过街巷。",
            initial_location="下城区 - 下城商业区",
            initial_affinity=80,
            enable_status_bar=False,
        )
        db.add(ch)
        db.commit()
        token = create_access_token(user.id)
        return user.id, {"Authorization": f"Bearer {token}"}, ch.id


@pytest.mark.asyncio
async def test_arcadia_upstream_sync_and_prompt_injection(monkeypatch):
    _, headers, char_id = _create_user_and_char("sync")

    class _FakeResp:
        def __init__(self, status_code: int, payload=None, text: str = ""):
            self.status_code = status_code
            self._payload = payload
            self.text = text

        async def __aenter__(self):
            return self

        async def __aexit__(self, exc_type, exc, tb):
            return False

        async def aiter_bytes(self):
            if self._payload is not None:
                yield json.dumps(self._payload, ensure_ascii=False).encode("utf-8")
            elif self.text:
                yield self.text.encode("utf-8")

        def json(self):
            return self._payload

    class _FakeClient:
        def __init__(self, *args, **kwargs):
            pass

        async def __aenter__(self):
            return self

        async def __aexit__(self, exc_type, exc, tb):
            return False

        def _make(self, url: str):
            if url.endswith("package.json"):
                return _FakeResp(200, {"name": "arcadia-item-workshop-server", "version": "2.25.1"})
            if url.endswith("workshop-vocabulary.json"):
                voc = json.loads(json.dumps(arcadia_service.BASELINE_VOCABULARY, ensure_ascii=False))
                voc["types"]["道具"].append("星盘")
                return _FakeResp(200, {"types": voc["types"], "tagGroups": voc["tagGroups"]})
            return _FakeResp(404)

        async def get(self, url: str):
            return self._make(url)

        def stream(self, method: str, url: str, **kwargs):
            return self._make(url)

    monkeypatch.setattr(arcadia_service.httpx, "AsyncClient", _FakeClient)

    transport = ASGITransport(app=app)
    async with AsyncClient(transport=transport, base_url="http://test") as client:
        up = await client.get("/api/arcadia/upstream?refresh=true", headers=headers)
        assert up.status_code == 200, up.text
        up_j = up.json()
        assert up_j["version"] == "2.25.1"
        assert "星盘" in up_j["vocabulary"]["types"]["道具"]

        boot = await client.get(f"/api/arcadia/bootstrap?characterId={char_id}", headers=headers)
        assert boot.status_code == 200, boot.text
        st = boot.json()["state"]
        assert len(st["characters"]) >= 2

        # 启用正文注入并往主角背包塞入传说级分离环
        st["enabled"] = True
        st["injectToPrompt"] = True
        st["characters"][0]["items"].append(
            {
                "id": "itm_ring_1",
                "name": "分离环",
                "category": "道具",
                "itemType": "工具",
                "quality": "传说",
                "quantity": 6,
                "unit": "件",
                "value": 5000,
                "state": "完美",
                "durability": 100,
                "effects": ["空间无损截断", "感官全域回传"],
                "equipped": False,
            }
        )
        save = await client.put(
            f"/api/arcadia/session/{char_id}/state",
            headers=headers,
            json={"state": st},
        )
        assert save.status_code == 200, save.text
        saved_json = json.dumps(save.json()["state"], ensure_ascii=False)
        static_blk, dyn_blk = arcadia_service.format_arcadia_for_prompt(saved_json)
        assert "阿卡狄亚终端" in static_blk
        assert "分离环×6件[传说" in dyn_blk


@pytest.mark.asyncio
async def test_arcadia_network_workshop_channel_quests_worldbook_and_ai_edit(monkeypatch):
    author_id, author_headers, author_char = _create_user_and_char("author")
    buyer_id, buyer_headers, buyer_char = _create_user_and_char("buyer")

    transport = ASGITransport(app=app)
    async with AsyncClient(transport=transport, base_url="http://test") as client:
        # 1. 作者发布一件付费工坊道具
        item_name = f"星穹折跃罗盘_{uuid.uuid4().hex[:5]}"
        pub = await client.post(
            "/api/arcadia/workshop",
            headers=author_headers,
            json={
                "name": item_name,
                "productCategory": "道具",
                "itemType": "工具",
                "quality": "传说",
                "tags": ["魔法", "探索"],
                "pointPrice": 120,
                "redeemPrice": 80,
                "worldName": "圣罗兰蒂",
                "summary": "定位异世界坐标的传说罗盘",
                "effects": ["跨界导航", "锚点回溯"],
            },
        )
        assert pub.status_code == 200, pub.text
        entry_id = pub.json()["item"]["id"]

        # 2. 买家多维筛选命中、点赞、付费收录（检查买家扣分 & 作者收益到账）
        ls = await client.get(
            "/api/arcadia/workshop",
            headers=buyer_headers,
            params={"productCategory": "道具", "quality": "传说", "q": item_name},
        )
        assert ls.status_code == 200
        assert any(x["id"] == entry_id for x in ls.json()["items"])

        vote = await client.post(f"/api/arcadia/workshop/{entry_id}/vote?vote=like", headers=buyer_headers)
        assert vote.status_code == 200
        assert vote.json()["item"]["likesCount"] == 1

        # 哪怕客户端伪造 free=True 试图白嫖他人收费作品，服务端仍严格按 entry.point_price=120 扣款
        col = await client.post(
            f"/api/arcadia/workshop/{entry_id}/collect",
            headers=buyer_headers,
            json={"free": True},
        )
        assert col.status_code == 200, col.text
        assert col.json()["points"] == 1000 - 120

        # 重复收录不重复扣费
        col2 = await client.post(
            f"/api/arcadia/workshop/{entry_id}/collect",
            headers=buyer_headers,
            json={"free": False},
        )
        assert col2.status_code == 200
        assert col2.json()["alreadyOwned"] is True
        assert col2.json()["points"] == 880

        # 验证作者收到 120 狄隆分成
        author_boot = await client.get(f"/api/arcadia/bootstrap?characterId={author_char}", headers=author_headers)
        assert author_boot.json()["profile"]["points"] == 1000 + 120

        # 3. 买家兑换实物直接进入当前角色背包
        red = await client.post(
            f"/api/arcadia/workshop/{entry_id}/redeem-to-bag",
            headers=buyer_headers,
            json={"characterId": buyer_char},
        )
        assert red.status_code == 200, red.text
        assert red.json()["points"] == 880 - 80
        bag_names = [it["name"] for it in red.json()["state"]["characters"][0]["items"]]
        assert item_name in bag_names

        # 4. 万界频道：公开角色身份 + 匿名身份隐私校验
        p1 = await client.post(
            "/api/arcadia/channel/messages",
            headers=buyer_headers,
            json={
                "identityMode": "character",
                "displayName": "奥黛丽·德·莫雷",
                "worldLabel": "迷失在圣罗兰蒂",
                "content": "位面投影测试消息",
            },
        )
        assert p1.status_code == 200
        assert p1.json()["message"]["displayName"] == "奥黛丽·德·莫雷"
        assert p1.json()["message"]["shortCode"].startswith("#")

        p2 = await client.post(
            "/api/arcadia/channel/messages",
            headers=buyer_headers,
            json={
                "identityMode": "anonymous",
                "displayName": "不应暴露",
                "worldLabel": "不应暴露",
                "content": "匿名留言测试",
            },
        )
        assert p2.status_code == 200
        assert p2.json()["message"]["displayName"] == "匿名旅人"
        assert p2.json()["message"]["shortCode"] == ""

        # 拉取万界频道列表，校验非匿名消息正确解析作者活跃状态且匿名消息保持隐私隔离
        ch_list = await client.get("/api/arcadia/channel/messages?limit=20", headers=buyer_headers)
        assert ch_list.status_code == 200, ch_list.text
        ch_msgs = ch_list.json()["messages"]
        assert any(
            m["displayName"] == "奥黛丽·德·莫雷" and m["shortCode"].startswith("#") and bool(m["activeLabel"])
            for m in ch_msgs
        )
        assert any(
            m["displayName"] == "匿名旅人" and m["shortCode"] == "" and m["worldLabel"] == ""
            for m in ch_msgs
        )

        # 5. 任务领奖（严格核验会话真实任务 + 服务端数值为准防篡改 + 防重领 + 成就统计 + 佩戴解锁称号）
        # 5a. 伪造不存在的 questId 必须返回 404
        fake_cl = await client.post(
            "/api/arcadia/quests/claim",
            headers=buyer_headers,
            json={
                "characterId": buyer_char,
                "questId": "forged_quest_999",
                "title": "伪造刷分任务",
                "rank": "SSS",
                "rewardDilong": 99999,
            },
        )
        assert fake_cl.status_code == 404

        # 5b. 先往买家会话中写入真实任务，再领奖（前端故意篡改 rewardDilong=99999，服务端仍严格按任务自身 250 发放）
        qid = uuid.uuid4().hex
        buyer_boot = await client.get(f"/api/arcadia/bootstrap?characterId={buyer_char}", headers=buyer_headers)
        buyer_st = buyer_boot.json()["state"]
        buyer_st["quests"].append(
            {
                "id": qid,
                "title": "护送商队穿越迷雾",
                "rank": "S",
                "status": "active",
                "rewardDilong": 250,
                "description": "护送星辉商队",
                "completionMode": "system",
            }
        )
        save_q = await client.put(
            f"/api/arcadia/session/{buyer_char}/state",
            headers=buyer_headers,
            json={"state": buyer_st},
        )
        assert save_q.status_code == 200, save_q.text

        cl1 = await client.post(
            "/api/arcadia/quests/claim",
            headers=buyer_headers,
            json={
                "characterId": buyer_char,
                "questId": qid,
                "title": "前端篡改标题",
                "rank": "SSS",
                "rewardDilong": 99999,
                "completionMode": "system",
            },
        )
        assert cl1.status_code == 200, cl1.text
        assert cl1.json()["alreadyClaimed"] is False
        assert cl1.json()["points"] == 800 + 250
        assert cl1.json()["profile"]["questStats"]["byRank"]["S"] == 1

        cl2 = await client.post(
            "/api/arcadia/quests/claim",
            headers=buyer_headers,
            json={
                "characterId": buyer_char,
                "questId": qid,
                "title": "护送商队穿越迷雾",
                "rank": "S",
                "rewardDilong": 250,
            },
        )
        assert cl2.json()["alreadyClaimed"] is True
        assert cl2.json()["points"] == 1050

        tit = await client.post(
            "/api/arcadia/profile/title",
            headers=buyer_headers,
            json={"titleId": "hunter"},
        )
        assert tit.status_code == 200
        assert tit.json()["profile"]["activeTitleName"] == "委托猎手"

        # 6. 物品编译导出为酒馆世界书并自动绑定会话
        exp = await client.post(
            "/api/arcadia/export-worldbook",
            headers=buyer_headers,
            json={
                "characterId": buyer_char,
                "item": {
                    "name": item_name,
                    "category": "道具",
                    "itemType": "工具",
                    "quality": "传说",
                    "description": "定位异世界坐标的传说罗盘",
                    "effects": ["跨界导航"],
                },
            },
        )
        assert exp.status_code == 200, exp.text
        assert exp.json()["boundToSession"] is True
        with SessionLocal() as db:
            wb = db.get(WorldbookPackage, exp.json()["worldbookId"])
            assert wb is not None
            assert item_name in wb.entries_json

        # 7. AI 编辑直连酒馆已有模型并结构化更新背包
        async def _fake_stream(**kwargs):
            yield json.dumps(
                {
                    "summary": "已为主角补充星辉斗篷",
                    "patch": {
                        "world": {"weather": "夜空极光闪烁"},
                    },
                },
                ensure_ascii=False,
            )

        monkeypatch.setattr(arcadia_service, "stream_llm_completion", _fake_stream)
        ai_resp = await client.post(
            "/api/arcadia/ai-edit",
            headers=buyer_headers,
            json={
                "characterId": buyer_char,
                "mode": "instruction",
                "instruction": "将天气改为夜空极光闪烁",
            },
        )
        assert ai_resp.status_code == 200, ai_resp.text
        assert ai_resp.json()["state"]["world"]["weather"] == "夜空极光闪烁"

        # 8. 安全回归：IDOR（跨用户 AI 编辑他人私有角色 404）、普通用户刷分 403、外接服务器 SSRF 400、
        #    未收录付费工坊道具绕过收录直接 redeem-to-bag 必须返回 402、双重编码路径穿越必须被拦截
        _, normal_headers, normal_char = _create_user_and_char("normal", is_admin=False)
        bypass_redeem = await client.post(
            f"/api/arcadia/workshop/{entry_id}/redeem-to-bag",
            headers=normal_headers,
            json={"characterId": normal_char},
        )
        assert bypass_redeem.status_code == 402, bypass_redeem.text

        idor_resp = await client.post(
            "/api/arcadia/ai-edit",
            headers=normal_headers,
            json={"characterId": author_char, "mode": "instruction", "instruction": "越权修改"},
        )
        assert idor_resp.status_code == 404

        pts_resp = await client.post(
            "/api/arcadia/profile/points",
            headers=normal_headers,
            json={"points": 999999},
        )
        assert pts_resp.status_code == 403

        ssrf_resp = await client.put(
            "/api/arcadia/external-server",
            headers=normal_headers,
            json={"serverUrl": "https://127.0.0.1:8080/internal", "token": "x"},
        )
        assert ssrf_resp.status_code == 400

        with pytest.raises(ValueError, match="仅允许转发合法的 /api/ 相对接口路径"):
            await arcadia_service.proxy_external_arcadia_request(
                base_url="https://1.1.1.1",
                path="/api/items/%252e%252e/admin",
                method="GET",
            )
