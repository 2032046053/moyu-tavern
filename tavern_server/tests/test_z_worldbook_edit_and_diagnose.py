import json
import uuid

import pytest
from httpx import ASGITransport, AsyncClient

from app.core.database import Base, SessionLocal, engine, run_lightweight_migrations
from app.core.security import create_access_token, hash_password
from app.main import app
from app.models.entities import (
    Character,
    ChatMessageEntity,
    ChatSession,
    PromptPreset,
    User,
    WorldbookPackage,
)


def _ensure_user(email: str, *, is_admin: bool = False) -> tuple[str, str]:
    Base.metadata.create_all(bind=engine)
    run_lightweight_migrations()
    with SessionLocal() as db:
        user = db.query(User).filter(User.email == email).first()
        if not user:
            user = User(
                email=email,
                password_hash=hash_password("TestPass123!"),
                nickname="世界书测试员",
                is_active=True,
                is_admin=is_admin,
            )
            db.add(user)
            db.commit()
            db.refresh(user)
        else:
            user.is_admin = is_admin
            db.commit()
        token = create_access_token(user.id, token_version=int(user.token_version or 0))
        return user.id, token


@pytest.mark.asyncio
async def test_worldbook_update_entries_st_flags_and_permission_guard():
    """验证世界书编辑接口：创建者可修改书名/词条与 ST 高级标志，其他非管理员用户编辑返回 403。"""
    owner_id, owner_token = _ensure_user("wb_edit_owner@moyu.test")
    other_id, other_token = _ensure_user("wb_edit_other@moyu.test")
    owner_headers = {"Authorization": f"Bearer {owner_token}"}
    other_headers = {"Authorization": f"Bearer {other_token}"}

    async with AsyncClient(
        transport=ASGITransport(app=app),
        base_url="http://testserver",
    ) as client:
        imp = await client.post(
            "/api/worldbooks/import",
            headers=owner_headers,
            json={
                "title": "初始设定集",
                "summary": "原始简介",
                "entries": [
                    {
                        "id": "e_init",
                        "title": "初始词条",
                        "keywords": "星塔",
                        "content": "星塔矗立于北境冰原。",
                        "isConstant": False,
                    }
                ],
            },
        )
        assert imp.status_code == 200, imp.text
        wb = imp.json()["worldbook"]
        book_id = wb["id"]
        assert wb["canEdit"] is True

        # 非创建者尝试修改返回 403
        forbidden = await client.put(
            f"/api/worldbooks/{book_id}",
            headers=other_headers,
            json={"title": "恶意篡改"},
        )
        assert forbidden.status_code == 403

        # 创建者更新书名、简介、标签及带 ST 高级标志的词条
        upd = await client.put(
            f"/api/worldbooks/{book_id}",
            headers=owner_headers,
            json={
                "title": "星塔编年史 · 修订版",
                "summary": "已完善递归与预算标志",
                "tags": ["奇幻", "修订版"],
                "entries": [
                    {
                        "id": "e_const",
                        "title": "星塔常驻法则",
                        "keywords": "星塔",
                        "content": "星塔内部重力减半，魔力回路自动放大。",
                        "isConstant": True,
                        "order": 120,
                        "enabled": True,
                        "ignoreBudget": True,
                        "preventRecursion": True,
                    },
                    {
                        "id": "e_dyn",
                        "title": "明前奶绿档案",
                        "keywords": "明前奶绿, 奶绿",
                        "secondaryKeywords": "花店, 七星",
                        "selectiveLogic": 0,
                        "content": "30岁花店关门后生活拮据，以38号陪侍身份在七星娱乐工作。",
                        "isConstant": False,
                        "order": 200,
                        "enabled": True,
                        "excludeRecursion": True,
                        "delayUntilRecursion": False,
                        "caseSensitive": False,
                        "matchWholeWords": False,
                        "entryScanDepth": 12,
                    },
                ],
            },
        )
        assert upd.status_code == 200, upd.text
        updated = upd.json()["worldbook"]
        assert updated["title"] == "星塔编年史 · 修订版"
        assert updated["summary"] == "已完善递归与预算标志"
        assert updated["tags"] == ["奇幻", "修订版"]
        assert len(updated["entries"]) == 2
        e0, e1 = updated["entries"]
        assert e0["isConstant"] is True
        assert e0["ignoreBudget"] is True
        assert e0["preventRecursion"] is True
        assert e1["secondaryKeywords"] == "花店, 七星"
        assert e1["excludeRecursion"] is True
        assert e1["entryScanDepth"] == 12

        # 重新 GET 详情核验持久化
        detail = await client.get(f"/api/worldbooks/{book_id}", headers=owner_headers)
        assert detail.status_code == 200
        d_wb = detail.json()["worldbook"]
        assert d_wb["title"] == "星塔编年史 · 修订版"
        assert len(d_wb["entries"]) == 2
        assert d_wb["entries"][0]["ignoreBudget"] is True


@pytest.mark.asyncio
async def test_worldbook_fork_public_book_and_replace_chat_binding():
    """验证公共/官方世界书一键克隆为个人可编辑副本，并自动替换指定会话绑定。"""
    admin_id, _ = _ensure_user("wb_fork_admin@moyu.test", is_admin=True)
    user_id, user_token = _ensure_user("wb_fork_player@moyu.test", is_admin=False)
    headers = {"Authorization": f"Bearer {user_token}"}

    pub_id = f"wb_pub_{uuid.uuid4().hex[:8]}"
    char_id = f"char_fork_{uuid.uuid4().hex[:8]}"
    chat_id = f"chat_fork_{uuid.uuid4().hex[:8]}"

    with SessionLocal() as db:
        db.add(
            WorldbookPackage(
                id=pub_id,
                creator_id=admin_id,
                title="公共星海典籍",
                author_name="官方馆长",
                summary="公共只读示例世界书",
                tags_json=json.dumps(["官方", "星海"], ensure_ascii=False),
                entries_json=json.dumps(
                    [
                        {
                            "id": "pub_e1",
                            "title": "星港规则",
                            "keywords": "星港",
                            "content": "午夜后星港禁止跃迁引擎预热。",
                            "isConstant": False,
                            "enabled": True,
                        }
                    ],
                    ensure_ascii=False,
                ),
                is_official=True,
                is_published=True,
                is_private=False,
            )
        )
        db.add(
            Character(
                id=char_id,
                owner_id=user_id,
                name="测试旅伴",
                title="星港向导",
                system_persona="友善的向导",
                opening_message="欢迎来到星港。",
            )
        )
        db.add(
            ChatSession(
                id=chat_id,
                user_id=user_id,
                character_id=char_id,
                bound_worldbooks_json=json.dumps(
                    [
                        {
                            "worldbookId": pub_id,
                            "loadMode": "hybrid",
                            "enabled": True,
                            "priority": 120,
                            "scanDepth": 10,
                            "tokenBudget": 16384,
                            "recursive": True,
                        }
                    ],
                    ensure_ascii=False,
                ),
            )
        )
        db.commit()

    async with AsyncClient(
        transport=ASGITransport(app=app),
        base_url="http://testserver",
    ) as client:
        # 公共书对普通玩家 canEdit=False
        detail = await client.get(f"/api/worldbooks/{pub_id}", headers=headers)
        assert detail.status_code == 200
        assert detail.json()["worldbook"]["canEdit"] is False

        # 克隆并替换会话绑定
        forked_resp = await client.post(
            f"/api/worldbooks/{pub_id}/fork",
            headers=headers,
            json={"replaceInChatId": chat_id},
        )
        assert forked_resp.status_code == 200, forked_resp.text
        forked = forked_resp.json()["worldbook"]
        assert forked["id"] != pub_id
        assert forked["isPrivate"] is True
        assert forked["canEdit"] is True
        assert "个人编辑版" in forked["title"]
        assert len(forked["entries"]) == 1

        # 校验会话绑定已被替换为副本并保留原参数
        with SessionLocal() as db:
            sess = db.get(ChatSession, chat_id)
            bindings = json.loads(sess.bound_worldbooks_json or "[]")
            assert len(bindings) == 1
            assert bindings[0]["worldbookId"] == forked["id"]
            assert bindings[0]["priority"] == 120
            assert bindings[0]["scanDepth"] == 10


@pytest.mark.asyncio
async def test_worldbook_diagnose_static_rules_and_live_chat_session_check():
    """验证世界书健康检测引擎：静态规则审计（空正文/缺关键词/无效正则/超预算/死链递归）与实时会话加载检测。"""
    user_id, token = _ensure_user("wb_diag_user@moyu.test")
    headers = {"Authorization": f"Bearer {token}"}

    async with AsyncClient(
        transport=ASGITransport(app=app),
        base_url="http://testserver",
    ) as client:
        # 1) 临时草稿体检：覆盖所有核心阻断错误与预警
        adhoc = await client.post(
            "/api/worldbooks/diagnose",
            headers=headers,
            json={
                "bookLoadMode": "hybrid",
                "tokenBudget": 300,
                "recursive": False,
                "entries": [
                    {
                        "id": "e_empty",
                        "title": "空白词条",
                        "keywords": "空",
                        "content": "   ",
                        "enabled": True,
                    },
                    {
                        "id": "e_nokey",
                        "title": "无词绿灯",
                        "keywords": "",
                        "content": "这条绿灯词条没有关键词。",
                        "isConstant": False,
                        "enabled": True,
                    },
                    {
                        "id": "e_badregex",
                        "title": "坏正则词条",
                        "keywords": "/[unclosed/i",
                        "content": "包含错误正则语法。",
                        "isConstant": False,
                        "enabled": True,
                    },
                    {
                        "id": "e_huge",
                        "title": "超长档案",
                        "keywords": "奶绿",
                        "content": "这是一段极长的角色档案设定。" * 80,
                        "isConstant": False,
                        "enabled": True,
                    },
                    {
                        "id": "e_dead_delay",
                        "title": "死链延迟递归",
                        "keywords": "彩蛋",
                        "content": "仅在递归触发，但全局递归关了。",
                        "isConstant": False,
                        "delayUntilRecursion": True,
                        "enabled": True,
                    },
                ],
            },
        )
        assert adhoc.status_code == 200, adhoc.text
        data = adhoc.json()
        codes = {i["code"] for i in data["issues"]}
        assert "empty_content" in codes
        assert "missing_keywords" in codes
        assert "invalid_regex" in codes
        assert "oversized_entry" in codes
        assert "dead_delay_recursion" in codes
        assert data["status"] == "error"
        assert data["score"] < 100
        assert len(data["topHeavyEntries"]) >= 1
        assert data["topHeavyEntries"][0]["id"] == "e_huge"
        assert data["topHeavyEntries"][0]["exceedsBudget"] is True

        # 2) 真实会话实况检测（含预设 worldInfoAfter 关闭提示 + 实时对话命中与预算跳过）
        wb_id = f"wb_live_{uuid.uuid4().hex[:8]}"
        char_id = f"char_live_{uuid.uuid4().hex[:8]}"
        chat_id = f"chat_live_{uuid.uuid4().hex[:8]}"
        preset_id = f"preset_live_{uuid.uuid4().hex[:8]}"

        with SessionLocal() as db:
            db.add(
                PromptPreset(
                    id=preset_id,
                    owner_id=user_id,
                    name="无后置槽位预设",
                    prompts_json=json.dumps(
                        [
                            {"identifier": "main", "name": "Main", "role": "system", "content": "sys", "enabled": True},
                            {"identifier": "world_info_before", "name": "WI Before", "marker": True, "enabled": True},
                            {"identifier": "world_info_after", "name": "WI After", "marker": True, "enabled": False},
                            {"identifier": "chat_history", "name": "History", "marker": True, "enabled": True},
                        ],
                        ensure_ascii=False,
                    ),
                )
            )
            db.add(
                WorldbookPackage(
                    id=wb_id,
                    creator_id=user_id,
                    title="实况检测书",
                    author_name="测试员",
                    summary="用于会话实况检测",
                    entries_json=json.dumps(
                        [
                            {
                                "id": "live_const",
                                "title": "常驻世界观",
                                "keywords": "常驻",
                                "content": "背景设定：七星娱乐位于海湾新区。",
                                "isConstant": True,
                                "enabled": True,
                            },
                            {
                                "id": "live_hit",
                                "title": "明前奶绿",
                                "keywords": "明前奶绿, 奶绿",
                                "content": "30岁花店关门后进入七星娱乐。" * 60,
                                "isConstant": False,
                                "enabled": True,
                            },
                        ],
                        ensure_ascii=False,
                    ),
                    is_official=False,
                    is_published=False,
                    is_private=True,
                )
            )
            db.add(
                Character(
                    id=char_id,
                    owner_id=user_id,
                    name="实况角色",
                    title="测试",
                    system_persona="测试人设",
                    opening_message="开场白",
                )
            )
            db.add(
                ChatSession(
                    id=chat_id,
                    user_id=user_id,
                    character_id=char_id,
                    preset_id=preset_id,
                    bound_worldbooks_json=json.dumps(
                        [
                            {
                                "worldbookId": wb_id,
                                "loadMode": "hybrid",
                                "enabled": True,
                                "priority": 100,
                                "scanDepth": 8,
                                "tokenBudget": 200,
                                "recursive": True,
                            }
                        ],
                        ensure_ascii=False,
                    ),
                )
            )
            db.add(
                ChatMessageEntity(
                    chat_id=chat_id,
                    seq=1,
                    role="user",
                    branches_json=json.dumps(["给我介绍一下明前奶绿的过去经历"], ensure_ascii=False),
                    active_branch_index=0,
                )
            )
            db.commit()

        live_resp = await client.post(
            f"/api/worldbooks/{wb_id}/diagnose",
            headers=headers,
            json={"chatId": chat_id},
        )
        assert live_resp.status_code == 200, live_resp.text
        live_data = live_resp.json()
        assert live_data["sessionBindingInfo"]["tokenBudget"] == 200
        assert live_data["liveCheck"] is not None
        matched_ids = [e["id"] for e in live_data["liveCheck"]["matchedEntries"]]
        skipped_ids = [e["id"] for e in live_data["liveCheck"]["skippedEntries"]]
        assert "live_const" in matched_ids
        assert "live_hit" in skipped_ids
        live_codes = {i["code"] for i in live_data["issues"]}
        assert "live_entries_skipped" in live_codes
        assert "preset_slot_fallback" in live_codes
