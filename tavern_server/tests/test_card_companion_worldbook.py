import base64
import io
import json
import struct
import uuid
import zipfile
import zlib

import httpx
import pytest

from app.core.database import Base, SessionLocal, engine
from app.engine.card_parser import (
    embed_chara_into_png,
    extract_png_chara_json,
)
from app.main import app
from app.models.entities import Character, User


def _make_minimal_1x1_png() -> bytes:
    sig = b"\x89PNG\r\n\x1a\n"

    def _chunk(ctype: bytes, data: bytes) -> bytes:
        crc = zlib.crc32(ctype + data) & 0xFFFFFFFF
        return struct.pack(">I", len(data)) + ctype + data + struct.pack(">I", crc)

    ihdr = _chunk(b"IHDR", struct.pack(">IIBBBBB", 1, 1, 8, 2, 0, 0, 0))
    idat = _chunk(b"IDAT", zlib.compress(b"\x00\xff\x80\xa0"))
    iend = _chunk(b"IEND", b"")
    return sig + ihdr + idat + iend


def _make_dual_chunk_png(ccv3_dict: dict, chara_dict: dict) -> bytes:
    base_png = _make_minimal_1x1_png()
    iend_offset = base_png.rfind(b"\x00\x00\x00\x00IEND")

    def _text_chunk(keyword: bytes, payload: dict) -> bytes:
        b64 = base64.b64encode(json.dumps(payload, ensure_ascii=False).encode("utf-8"))
        chunk_data = keyword + b"\x00" + b64
        crc = zlib.crc32(b"tEXt" + chunk_data) & 0xFFFFFFFF
        return struct.pack(">I", len(chunk_data)) + b"tEXt" + chunk_data + struct.pack(">I", crc)

    return (
        base_png[:iend_offset]
        + _text_chunk(b"ccv3", ccv3_dict)
        + _text_chunk(b"chara", chara_dict)
        + base_png[iend_offset:]
    )


async def _register_user(client: httpx.AsyncClient, nickname: str) -> tuple[str, dict]:
    email = f"wbcard_{uuid.uuid4().hex[:10]}@moyu.test"
    res = await client.post(
        "/api/auth/register",
        json={"nickname": nickname, "email": email, "password": "TestPassword123!"},
    )
    assert res.status_code == 200, res.text
    token = res.json()["accessToken"]
    return res.json()["user"]["id"], {"Authorization": f"Bearer {token}"}


@pytest.mark.asyncio
async def test_import_png_card_creates_and_autobinds_companion_worldbook():
    """导入带 character_book 的 PNG 角色卡应同步入库个人世界书、自动绑定会话、零重复注入且支持开关生效。"""
    Base.metadata.create_all(bind=engine)
    transport = httpx.ASGITransport(app=app)
    async with httpx.AsyncClient(transport=transport, base_url="http://wbcard.test") as client:
        _, hdr = await _register_user(client, "星月旅人")

        v2_card = {
            "spec": "chara_card_v2",
            "spec_version": "2.0",
            "data": {
                "name": "莉莉丝",
                "creator_notes": "银月塔 · 炼金术师",
                "description": "{{char}} 掌管银月塔的古代典籍。",
                "first_mes": "「欢迎来到银月塔，{{user}}。」",
                "tags": ["奇幻", "炼金"],
                "character_book": {
                    "name": "星月秘典",
                    "description": "银月塔与禁忌炼金术核心设定",
                    "scan_depth": 12,
                    "token_budget": 4096,
                    "recursive_scanning": True,
                    "entries": [
                        {
                            "id": 10,
                            "comment": "银月塔常驻法则",
                            "keys": [],
                            "constant": True,
                            "insertion_order": 10,
                            "content": "银月塔内禁止携带未经封印的虚空结晶。",
                        },
                        {
                            "id": 11,
                            "comment": "贤者之石秘方",
                            "keys": ["贤者之石", "炼金阵"],
                            "secondary_keys": ["血月", "午夜"],
                            "constant": False,
                            "insertion_order": 50,
                            "extensions": {"selectiveLogic": 0},
                            "content": "唯有在血月或午夜绘制炼金阵，方可炼成贤者之石。",
                        },
                        {
                            "id": 12,
                            "comment": "未启用支线设定",
                            "keys": ["黑塔"],
                            "constant": False,
                            "disable": True,
                            "content": "这是一条默认关闭的可选支线词条，不应在未开启时触发。",
                        },
                    ],
                },
            },
        }
        png_bytes = embed_chara_into_png(_make_minimal_1x1_png(), v2_card)
        imp = await client.post(
            "/api/characters/import-card",
            headers=hdr,
            files={"file": ("lilith.png", png_bytes, "image/png")},
        )
        assert imp.status_code == 200, imp.text
        body = imp.json()
        char = body["character"]
        wb = body["worldbook"]
        assert body["importedWorldbookEntries"] == 3
        assert wb is not None
        assert wb["title"] == "星月秘典"
        assert wb["isPrivate"] is True
        assert wb["entriesCount"] == 3
        assert char["companionWorldbookId"] == wb["id"]
        assert char["lorebookCount"] == 3

        e_stone = next(e for e in wb["entries"] if e["title"] == "贤者之石秘方")
        assert e_stone["secondaryKeywords"] == "血月, 午夜"
        assert e_stone["selectiveLogic"] == 0
        e_disabled = next(e for e in wb["entries"] if e["title"] == "未启用支线设定")
        assert e_disabled["enabled"] is False

        # 配套世界书立即出现在 /mine，且不污染公共书库
        mine = await client.get("/api/worldbooks/mine", headers=hdr)
        assert mine.status_code == 200
        assert any(b["id"] == wb["id"] for b in mine.json()["worldbooks"])
        pub = await client.get("/api/worldbooks", headers=hdr)
        assert pub.status_code == 200
        assert all(b["id"] != wb["id"] for b in pub.json()["worldbooks"])

        # 首次进入会话，自动绑定配套世界书并保留 scanDepth / tokenBudget，且内嵌不重复计数
        sess_res = await client.get(f"/api/chats/by-character/{char['id']}", headers=hdr)
        assert sess_res.status_code == 200, sess_res.text
        sess_data = sess_res.json()
        chat_id = sess_data["chat"]["id"]
        bound = sess_data["boundWorldbooks"]
        assert len(bound) == 1
        assert bound[0]["worldbookId"] == wb["id"]
        assert bound[0]["title"] == "星月秘典"
        assert bound[0]["enabled"] is True
        assert bound[0]["scanDepth"] == 12
        assert bound[0]["tokenBudget"] == 4096
        assert bound[0]["constantCount"] == 1
        assert bound[0]["selectiveCount"] == 1
        assert sess_data["embeddedLorebook"]["totalEntries"] == 0

        # 触发关键词演练：常驻 + 动态各命中 1 次（绝不重复注入），禁用词条不触发
        prep = await client.post(
            f"/api/chats/{chat_id}/messages/prepare",
            headers=hdr,
            json={
                "content": "今晚血月升起，我想请教你贤者之石和黑塔的秘密。",
                "localModel": "gpt-test",
                "localContextLimit": 32768,
            },
        )
        assert prep.status_code == 200, prep.text
        hits = prep.json()["assistantMessage"]["worldbookHits"]
        titles = [h["title"] for h in hits]
        assert titles.count("银月塔常驻法则") == 1
        assert titles.count("贤者之石秘方") == 1
        assert "未启用支线设定" not in titles

        # 在会话中关闭该配套世界书后，不应再从 embedded_lorebook_json 偷偷回灌
        off_res = await client.put(
            f"/api/chats/{chat_id}/worldbooks",
            headers=hdr,
            json={
                "bindings": [
                    {
                        "worldbookId": wb["id"],
                        "enabled": False,
                        "loadMode": "hybrid",
                    }
                ]
            },
        )
        assert off_res.status_code == 200
        prep_off = await client.post(
            f"/api/chats/{chat_id}/messages/prepare",
            headers=hdr,
            json={
                "content": "再次询问血月与贤者之石。",
                "localModel": "gpt-test",
                "localContextLimit": 32768,
            },
        )
        assert prep_off.status_code == 200
        assert prep_off.json()["assistantMessage"]["worldbookHits"] == []


@pytest.mark.asyncio
async def test_import_bom_json_dual_chunk_png_and_charx():
    """验证 UTF-8 BOM + 顶层 character_book、双块 ccv3/chara PNG 补全、CHARX 打包导入与重复导入幂等去重。"""
    Base.metadata.create_all(bind=engine)

    # 1. 双块 PNG：ccv3 缺失 character_book，但 chara 含完整世界书 -> 自动补全
    ccv3_only = {
        "spec": "chara_card_v3",
        "spec_version": "3.0",
        "data": {"name": "雾隐雪", "first_mes": "「雪落了。」"},
    }
    chara_with_book = {
        "spec": "chara_card_v2",
        "spec_version": "2.0",
        "data": {
            "name": "雾隐雪",
            "first_mes": "「雪落了。」",
            "character_book": {
                "name": "雪国志",
                "entries": [
                    {"comment": "永冬纪年", "keys": ["永冬"], "content": "北境已冰封三百年。"}
                ],
            },
        },
    }
    dual_png = _make_dual_chunk_png(ccv3_only, chara_with_book)
    extracted = extract_png_chara_json(dual_png)
    assert extracted is not None
    assert extracted["data"]["character_book"]["name"] == "雪国志"

    transport = httpx.ASGITransport(app=app)
    async with httpx.AsyncClient(transport=transport, base_url="http://wbcard2.test") as client:
        _, hdr = await _register_user(client, "多格式测试员")

        # 2. UTF-8 BOM + 顶层 character_book（entries 为字典）
        bom_card = {
            "spec": "chara_card_v2",
            "data": {
                "name": "墨璃",
                "description": "旧书阁管理员。",
                "first_mes": "「请轻声翻阅。」",
            },
            "character_book": {
                "name": "旧书阁目录",
                "entries": {
                    "0": {
                        "uid": 0,
                        "comment": "禁书区",
                        "key": ["禁书"],
                        "content": "三楼东侧为禁书区，需馆长手谕方可入内。",
                    }
                },
            },
        }
        bom_bytes = b"\xef\xbb\xbf" + json.dumps(bom_card, ensure_ascii=False).encode("utf-8")
        r1 = await client.post(
            "/api/characters/import-card",
            headers=hdr,
            files={"file": ("moli.json", bom_bytes, "application/json")},
        )
        assert r1.status_code == 200, r1.text
        wb1_id = r1.json()["worldbook"]["id"]
        assert r1.json()["worldbook"]["title"] == "旧书阁目录"

        # 重复导入同一卡片应复用同款私有世界书，不制造重复脏条目
        r2 = await client.post(
            "/api/characters/import-card",
            headers=hdr,
            files={"file": ("moli_copy.json", bom_bytes, "application/json")},
        )
        assert r2.status_code == 200, r2.text
        assert r2.json()["worldbook"]["id"] == wb1_id

        # 3. CHARX (ZIP 容器) 导入：含 card.json + assets/icon/images/main.png + character_book
        buf = io.BytesIO()
        charx_card = {
            "spec": "chara_card_v3",
            "spec_version": "3.0",
            "data": {
                "name": "汐羽",
                "description": "深海列车乘务长。",
                "first_mes": "「欢迎登上零号深海快车。」",
                "character_book": {
                    "name": "深海铁路时刻表",
                    "entries": [
                        {
                            "comment": "零号站台",
                            "keys": ["站台", "车票"],
                            "content": "零号站台仅在退潮时刻浮现十分钟。",
                        }
                    ],
                },
            },
        }
        with zipfile.ZipFile(buf, "w", compression=zipfile.ZIP_DEFLATED) as zf:
            zf.writestr("card.json", json.dumps(charx_card, ensure_ascii=False))
            zf.writestr("assets/icon/images/main.png", _make_minimal_1x1_png())
        r_charx = await client.post(
            "/api/characters/import-card",
            headers=hdr,
            files={"file": ("xiyu.charx", buf.getvalue(), "application/octet-stream")},
        )
        assert r_charx.status_code == 200, r_charx.text
        assert r_charx.json()["character"]["portraitUrl"].startswith("/uploads/card_")
        assert r_charx.json()["worldbook"]["title"] == "深海铁路时刻表"


@pytest.mark.asyncio
async def test_create_character_with_raw_card_json_and_legacy_promotion():
    """验证手动粘贴角色卡 JSON 创建角色同步落库世界书，且旧版仅存 embedded_lorebook_json 的角色进房自动升级绑定。"""
    Base.metadata.create_all(bind=engine)
    transport = httpx.ASGITransport(app=app)
    async with httpx.AsyncClient(transport=transport, base_url="http://wbcard3.test") as client:
        user_id, hdr = await _register_user(client, "工坊创作者")

        raw_card = {
            "spec": "chara_card_v2",
            "data": {
                "name": "霜华",
                "description": "霜叶亭剑客。",
                "first_mes": "「来者何人？」",
                "character_book": {
                    "name": "霜叶剑谱",
                    "entries": [
                        {
                            "comment": "寒霜三式",
                            "keys": ["剑法", "霜叶"],
                            "content": "寒霜三式以守代攻，见雪封喉。",
                        }
                    ],
                },
            },
        }
        create_res = await client.post(
            "/api/characters",
            headers=hdr,
            json={
                "name": "霜华",
                "title": "霜叶亭剑客",
                "openingMessage": "「来者何人？」",
                "rawCardJson": json.dumps(raw_card, ensure_ascii=False),
            },
        )
        assert create_res.status_code == 200, create_res.text
        created_wb = create_res.json()["worldbook"]
        created_char_id = create_res.json()["character"]["id"]
        assert created_wb is not None
        assert created_wb["title"] == "霜叶剑谱"

        chat_res = await client.get(f"/api/chats/by-character/{created_char_id}", headers=hdr)
        assert chat_res.status_code == 200
        assert any(
            b["worldbookId"] == created_wb["id"]
            for b in chat_res.json()["boundWorldbooks"]
        )

        # 模拟旧版导入遗留角色（仅有 embedded_lorebook_json，companion_worldbook_id 为空）
        with SessionLocal() as db:
            legacy_char = Character(
                owner_id=user_id,
                name="旧版角色",
                title="历史导入",
                opening_message="「久别重逢。」",
                embedded_lorebook_json=json.dumps(
                    [
                        {
                            "id": "old_1",
                            "title": "旧城秘闻",
                            "keywords": "旧城",
                            "content": "旧城钟楼每逢雨夜自鸣。",
                            "isConstant": False,
                        }
                    ],
                    ensure_ascii=False,
                ),
                companion_worldbook_id="",
                is_official=False,
            )
            db.add(legacy_char)
            db.commit()
            db.refresh(legacy_char)
            legacy_id = legacy_char.id

        legacy_sess = await client.get(f"/api/chats/by-character/{legacy_id}", headers=hdr)
        assert legacy_sess.status_code == 200, legacy_sess.text
        legacy_bound = legacy_sess.json()["boundWorldbooks"]
        assert len(legacy_bound) == 1
        assert "旧版角色" in legacy_bound[0]["title"]
        assert legacy_sess.json()["embeddedLorebook"]["totalEntries"] == 0


@pytest.mark.asyncio
async def test_delete_private_companion_worldbook_and_remove_public_worldbook():
    """删除个人私有配套世界书彻底移除且永不复活；移出公共世界书仅移除账号领取与会话绑定，保留公共馆藏。"""
    from app.services.seed_data import seed_defaults_if_empty

    Base.metadata.create_all(bind=engine)
    with SessionLocal() as db:
        seed_defaults_if_empty(db)

    transport = httpx.ASGITransport(app=app)
    async with httpx.AsyncClient(transport=transport, base_url="http://wbcard.test") as client:
        _, hdr = await _register_user(client, "wb_delete_user")
        _, other_hdr = await _register_user(client, "wb_delete_other")

        # 1. 创建带内嵌世界书的私有角色（自动生成私有配套世界书并绑定到会话）
        raw_card = {
            "spec": "chara_card_v2",
            "data": {
                "name": "拍卖场大小姐",
                "first_mes": "「欢迎来到地下拍卖场。」",
                "character_book": {
                    "name": "VTB拍卖会设定集",
                    "entries": [
                        {
                            "id": 1,
                            "comment": "包厢规则",
                            "keys": ["包厢"],
                            "constant": True,
                            "content": "西侧贵宾包厢只对持金卡旅人开放。",
                        }
                    ],
                },
            },
        }
        create_res = await client.post(
            "/api/characters",
            headers=hdr,
            json={
                "name": "拍卖场大小姐",
                "title": "包厢主人",
                "openingMessage": "「欢迎来到地下拍卖场。」",
                "rawCardJson": json.dumps(raw_card, ensure_ascii=False),
            },
        )
        assert create_res.status_code == 200, create_res.text
        char_id = create_res.json()["character"]["id"]
        wb_id = create_res.json()["worldbook"]["id"]

        # 打开会话确认已绑定
        sess1 = await client.get(f"/api/chats/by-character/{char_id}", headers=hdr)
        assert sess1.status_code == 200
        assert any(b["worldbookId"] == wb_id for b in sess1.json()["boundWorldbooks"])

        # 他人调用删除接口不得删除本人的私有世界书
        other_del = await client.delete(f"/api/worldbooks/mine/{wb_id}", headers=other_hdr)
        assert other_del.status_code == 200
        assert other_del.json()["deletedPermanently"] is False
        mine_still = await client.get("/api/worldbooks/mine", headers=hdr)
        assert any(b["id"] == wb_id for b in mine_still.json()["worldbooks"])

        # 本人删除私有配套世界书：彻底删除 + 解绑会话 + 清除角色配套引用与内嵌副本
        del_res = await client.delete(f"/api/worldbooks/mine/{wb_id}", headers=hdr)
        assert del_res.status_code == 200, del_res.text
        assert del_res.json()["ok"] is True
        assert del_res.json()["deletedPermanently"] is True

        mine_after = await client.get("/api/worldbooks/mine", headers=hdr)
        assert not any(b["id"] == wb_id for b in mine_after.json()["worldbooks"])

        # 再次打开该角色会话，严禁触发旧版内嵌升级逻辑把已删世界书复活
        sess2 = await client.get(f"/api/chats/by-character/{char_id}", headers=hdr)
        assert sess2.status_code == 200
        assert sess2.json()["boundWorldbooks"] == []
        assert sess2.json()["embeddedLorebook"]["totalEntries"] == 0
        mine_recheck = await client.get("/api/worldbooks/mine", headers=hdr)
        assert not any(b["title"] == "VTB拍卖会设定集" for b in mine_recheck.json()["worldbooks"])

        # 2. 领取公共书库世界书后再移出：仅移出个人书架并回落计数，公共书库仍可正常查看与重新领取
        from app.models.entities import WorldbookPackage

        with SessionLocal() as db:
            pub_entity = WorldbookPackage(
                creator_id=None,
                title=f"公共测试世界书_{uuid.uuid4().hex[:6]}",
                author_name="墨屿馆长",
                summary="测试公共书库移出行为",
                cover_url="",
                accent_hex="#FB7299",
                tags_json=json.dumps(["测试"], ensure_ascii=False),
                entries_json=json.dumps(
                    [
                        {
                            "id": "pub_1",
                            "title": "广场法则",
                            "keywords": "广场",
                            "content": "灯塔广场彻夜明亮。",
                            "isConstant": True,
                            "enabled": True,
                        }
                    ],
                    ensure_ascii=False,
                ),
                bundled_character_json="",
                downloads_count=10,
                is_official=True,
                is_published=True,
                is_private=False,
                target_gender="all",
            )
            db.add(pub_entity)
            db.commit()
            db.refresh(pub_entity)
            pub_id = pub_entity.id
            before_count = pub_entity.downloads_count

        dl_res = await client.post(f"/api/worldbooks/{pub_id}/download", headers=hdr)
        assert dl_res.status_code == 200
        assert dl_res.json()["downloadsCount"] == before_count + 1

        rm_pub = await client.delete(f"/api/worldbooks/mine/{pub_id}", headers=hdr)
        assert rm_pub.status_code == 200
        assert rm_pub.json()["deletedPermanently"] is False
        assert rm_pub.json()["downloadsCount"] == before_count

        mine_after_pub = await client.get("/api/worldbooks/mine", headers=hdr)
        assert not any(b["id"] == pub_id for b in mine_after_pub.json()["worldbooks"])
        pub_after = await client.get(f"/api/worldbooks/{pub_id}", headers=hdr)
        assert pub_after.status_code == 200
        assert pub_after.json()["worldbook"]["isDownloaded"] is False
