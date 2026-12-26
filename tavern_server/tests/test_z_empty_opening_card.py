"""无开场白（first_mes 为空）的场景卡/世界观卡回归测试：
- 导入与自建时不自动捏造「推开酒馆木门 / 欢迎光临」等不恰当人物迎宾词；
- 首次进入会话与开启新聊天均以 0 条消息干净开局；
- 历史遗留的自动生成假开场白会在启动迁移时自动清空，且真实自定义的开场白不受影响。
"""

import json
import os
from pathlib import Path
import tempfile
import uuid

if "DATABASE_URL" not in os.environ:
    _tmp_dir = tempfile.mkdtemp(prefix="moyu_tavern_empty_opening_")
    os.environ["DATABASE_URL"] = f"sqlite:///{Path(_tmp_dir) / 'test.db'}"
    os.environ["UPLOAD_DIR"] = str(Path(_tmp_dir) / "uploads")
    os.environ["JWT_SECRET"] = "moyu-empty-opening-test-secret-2026"

from fastapi.testclient import TestClient  # noqa: E402

from app.core.database import Base, SessionLocal, engine, run_lightweight_migrations  # noqa: E402
from app.core.security import create_access_token, hash_password  # noqa: E402
from app.engine.card_parser import (  # noqa: E402
    is_legacy_auto_generated_opening,
    normalize_character_card_dict,
)
from app.main import app  # noqa: E402
from app.models.entities import Character, ChatMessageEntity, ChatSession, User  # noqa: E402


def _make_user_and_headers():
    Base.metadata.create_all(bind=engine)
    run_lightweight_migrations()
    suffix = uuid.uuid4().hex[:8]
    with SessionLocal() as db:
        u = User(
            email=f"empty_open_{suffix}@test.local",
            password_hash=hash_password("Pass123456!"),
            nickname="sssss",
        )
        db.add(u)
        db.commit()
        uid = u.id
    token = create_access_token(uid)
    return uid, {"Authorization": f"Bearer {token}"}


def test_import_and_chat_without_first_mes_never_fabricates_tavern_greeting():
    # 1. card_parser 对缺少 first_mes 的场景卡保留空开场白
    norm = normalize_character_card_dict(
        {
            "spec": "chara_card_v2",
            "data": {
                "name": "VTB拍卖会",
                "description": "一场神秘的虚拟主播拍卖会场设定。",
                "first_mes": "",
            },
        }
    )
    assert norm["opening_message"] == ""
    assert "推开酒馆木门" not in norm["opening_message"]

    # 2. 通过自建/导入接口创建无开场白卡片 -> 会话与开启新聊天均保持 0 条假消息
    _, headers = _make_user_and_headers()
    client = TestClient(app)

    create_resp = client.post(
        "/api/characters",
        json={
            "name": "VTB拍卖会",
            "title": "由小说角色卡提取器生成",
            "systemPersona": "一场大型竞拍舞台与规则设定。",
            "openingMessage": "",
        },
        headers=headers,
    )
    assert create_resp.status_code == 200, create_resp.text
    ch = create_resp.json()["character"]
    assert ch["openingMessage"] == ""
    char_id = ch["id"]

    # 首次进入会话：messages 为空列表，不捏造欢迎光临
    chat_resp = client.get(f"/api/chats/by-character/{char_id}", headers=headers)
    assert chat_resp.status_code == 200, chat_resp.text
    chat_data = chat_resp.json()
    assert chat_data["messages"] == []
    chat_id = chat_data["chat"]["id"]

    # 开启新聊天：同样保持 0 条消息，不塞入「你好，欢迎光临墨屿酒馆」
    new_resp = client.post(
        f"/api/chats/{chat_id}/new-chat",
        json={"title": "重开一局", "archiveCurrent": False},
        headers=headers,
    )
    assert new_resp.status_code == 200, new_resp.text
    assert new_resp.json()["messages"] == []


def test_migration_clears_legacy_auto_generated_opening_but_preserves_real_openings():
    uid, _ = _make_user_and_headers()
    legacy_text = "*推开酒馆木门，VTB拍卖会抬头望向你。*\n\n「欢迎光临，{{user}}。」"
    legacy_expanded = "*推开酒馆木门，VTB拍卖会抬头望向你。*\n\n「欢迎光临，sssss。」"
    real_text = "拍卖师敲响木槌，全场灯光骤然暗下。"
    assert is_legacy_auto_generated_opening(legacy_text) is True
    assert is_legacy_auto_generated_opening(legacy_expanded) is True
    assert is_legacy_auto_generated_opening(real_text) is False

    with SessionLocal() as db:
        legacy_char = Character(
            id=f"ch_leg_{uuid.uuid4().hex[:8]}",
            owner_id=uid,
            name="VTB拍卖会",
            title="导入场景卡",
            opening_message=legacy_text,
            raw_card_json=json.dumps({"data": {"name": "VTB拍卖会", "first_mes": ""}}, ensure_ascii=False),
            is_official=False,
        )
        real_char = Character(
            id=f"ch_real_{uuid.uuid4().hex[:8]}",
            owner_id=uid,
            name="星野奏",
            title="主唱",
            opening_message=real_text,
            raw_card_json=json.dumps({"data": {"name": "星野奏", "first_mes": real_text}}, ensure_ascii=False),
            is_official=False,
        )
        db.add_all([legacy_char, real_char])
        db.flush()

        sess = ChatSession(
            id=f"cs_leg_{uuid.uuid4().hex[:8]}",
            user_id=uid,
            character_id=legacy_char.id,
        )
        db.add(sess)
        db.flush()
        db.add(
            ChatMessageEntity(
                id=f"cm_leg_{uuid.uuid4().hex[:8]}",
                chat_id=sess.id,
                seq=1,
                role="assistant",
                branches_json=json.dumps([legacy_expanded], ensure_ascii=False),
                active_branch_index=0,
                status="done",
            )
        )
        db.commit()
        leg_cid, real_cid, leg_sid = legacy_char.id, real_char.id, sess.id

    # 运行启动迁移：自动清空遗留的假开场白及对应会话首楼，保留真实自定义开场白
    run_lightweight_migrations()

    with SessionLocal() as db:
        c_leg = db.get(Character, leg_cid)
        c_real = db.get(Character, real_cid)
        msgs = db.query(ChatMessageEntity).filter(ChatMessageEntity.chat_id == leg_sid).all()
        assert c_leg is not None and c_leg.opening_message == ""
        assert c_real is not None and c_real.opening_message == real_text
        assert msgs == []
