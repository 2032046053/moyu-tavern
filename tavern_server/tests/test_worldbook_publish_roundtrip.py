import pytest
import httpx

from app.core.database import Base, SessionLocal, engine
from app.core.security import create_access_token, hash_password
from app.main import app
from app.models.entities import User


@pytest.mark.asyncio
async def test_worldbook_publish_preserves_sillytavern_advanced_fields():
    """P0-5：发布与获取世界书全流程无损保留 secondaryKeywords / selectiveLogic / order / enabled。"""
    Base.metadata.create_all(bind=engine)
    with SessionLocal() as db:
        admin = db.query(User).filter(User.email == "wb_roundtrip_admin@moyu.test").first()
        if not admin:
            admin = User(
                email="wb_roundtrip_admin@moyu.test",
                password_hash=hash_password("TestPass123!"),
                nickname="世界书验收官",
                is_admin=True,
                is_active=True,
            )
            db.add(admin)
            db.commit()
            db.refresh(admin)
        token = create_access_token(admin.id, token_version=int(admin.token_version or 0))

    headers = {"Authorization": f"Bearer {token}"}
    payload = {
        "title": "星穹测试世界书·高级词条",
        "summary": "验证二级关键词、逻辑关系、排序与禁用开关不丢失",
        "tags": ["验收", "高级词条"],
        "entries": [
            {
                "id": "entry_adv_1",
                "title": "禁忌法阵",
                "keywords": "法阵, 禁忌",
                "secondaryKeywords": "血月, 午夜",
                "selectiveLogic": 1,
                "content": "只有在血月午夜提及法阵时才会唤醒禁忌仪式。",
                "isConstant": False,
                "order": 42,
                "enabled": False,
            },
            {
                "id": "entry_const_2",
                "title": "酒馆公约",
                "keywords": "常驻设定",
                "secondaryKeywords": "",
                "selectiveLogic": 0,
                "content": "墨屿酒馆内禁止斗殴。",
                "isConstant": True,
                "order": 10,
                "enabled": True,
            },
        ],
    }

    async with httpx.AsyncClient(
        transport=httpx.ASGITransport(app=app),
        base_url="http://test",
    ) as client:
        create_res = await client.post("/api/worldbooks", json=payload, headers=headers)
        assert create_res.status_code == 200, create_res.text
        created = create_res.json()["worldbook"]
        book_id = created["id"]

        # 核验返回体保留全部高级字段
        entries = created["entries"]
        assert len(entries) == 2
        e1 = next(e for e in entries if e["title"] == "禁忌法阵")
        assert e1["secondaryKeywords"] == "血月, 午夜"
        assert e1["selectiveLogic"] == 1
        assert e1["order"] == 42
        assert e1["enabled"] is False
        assert e1["isConstant"] is False

        # 重新从书库列表拉取做完整 round-trip 校验
        list_res = await client.get("/api/worldbooks", headers=headers)
        assert list_res.status_code == 200
        matched = next(
            (b for b in list_res.json()["worldbooks"] if b["id"] == book_id),
            None,
        )
        assert matched is not None
        e1_fetched = next(e for e in matched["entries"] if e["title"] == "禁忌法阵")
        assert e1_fetched["secondaryKeywords"] == "血月, 午夜"
        assert e1_fetched["selectiveLogic"] == 1
        assert e1_fetched["order"] == 42
        assert e1_fetched["enabled"] is False
