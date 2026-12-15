"""阶段 A 管理后台站长运营闭环测试：趋势毛利、公告维护守卫、360°用户详情与踢下线、限额折扣、审计/错误日志与导出热备。"""

import gzip
import os
from pathlib import Path
import tempfile
import uuid

if "DATABASE_URL" not in os.environ:
    _tmp_dir = tempfile.mkdtemp(prefix="moyu_tavern_admin_ops_test_")
    os.environ["DATABASE_URL"] = f"sqlite:///{Path(_tmp_dir) / 'test.db'}"
    os.environ["UPLOAD_DIR"] = str(Path(_tmp_dir) / "uploads")
    os.environ["JWT_SECRET"] = "moyu-unit-test-only-signing-secret-2026"

import httpx  # noqa: E402
import pytest  # noqa: E402
from app.core.database import Base, SessionLocal, engine, run_lightweight_migrations  # noqa: E402
from app.core.security import create_access_token, hash_password  # noqa: E402
from app.main import app  # noqa: E402
from app.models.entities import OfficialModel, User, WalletTransaction  # noqa: E402
from app.services.admin_ops import (  # noqa: E402
    check_user_daily_spend_limit,
    invalidate_broadcast_cache,
    record_system_error,
    save_broadcast_config,
)
from app.workers.generation_hub import GenerationHub  # noqa: E402


def _ensure_schema() -> None:
    Base.metadata.create_all(bind=engine)
    run_lightweight_migrations()


def _create_user(*, is_admin: bool, balance: float = 10.0) -> tuple[str, str]:
    _ensure_schema()
    suffix = uuid.uuid4().hex[:8]
    email = f"ops_{'adm' if is_admin else 'usr'}_{suffix}@test.local"
    with SessionLocal() as db:
        u = User(
            email=email,
            password_hash=hash_password("Pass123456!"),
            nickname=f"测试{'馆长' if is_admin else '旅人'}_{suffix}",
            is_admin=is_admin,
            is_active=True,
            wallet_balance=balance,
        )
        db.add(u)
        db.commit()
        db.refresh(u)
        token = create_access_token(u.id, token_version=u.token_version)
        return u.id, token


@pytest.mark.anyio
async def test_broadcast_and_maintenance_guard():
    _, admin_token = _create_user(is_admin=True)
    _, user_token = _create_user(is_admin=False)
    transport = httpx.ASGITransport(app=app)
    try:
        async with httpx.AsyncClient(transport=transport, base_url="http://test") as client:
            r = await client.put(
                "/api/admin/broadcast",
                headers={"Authorization": f"Bearer {admin_token}"},
                json={
                    "announcementEnabled": True,
                    "announcementTitle": "周末活动",
                    "announcementContent": "全场立绘焕新上线",
                    "announcementLevel": "promo",
                    "displayMode": "both",
                    "platforms": ["windows"],
                    "maintenanceEnabled": True,
                    "maintenanceTitle": "例行修缮",
                    "maintenanceMessage": "预计 10 分钟后恢复",
                    "maintenanceEta": "22:00",
                },
            )
            assert r.status_code == 200
            cfg = r.json()["config"]
            assert cfg["announcementId"].startswith("ann_")
            assert cfg["maintenanceEnabled"] is True

            # 平台过滤生效：windows 可见，android 不可见
            pub_win = await client.get("/api/system/broadcast?platform=windows")
            assert pub_win.status_code == 200
            assert pub_win.json()["announcement"]["active"] is True
            assert pub_win.json()["maintenance"]["enabled"] is True

            pub_and = await client.get("/api/system/broadcast?platform=android")
            assert pub_and.status_code == 200
            assert pub_and.json()["announcement"]["active"] is False

            # 维护模式拦截普通用户业务 API 返回 503，但放行管理员
            blocked = await client.get(
                "/api/characters",
                headers={"Authorization": f"Bearer {user_token}"},
            )
            assert blocked.status_code == 503
            assert blocked.json().get("maintenance") is True

            allowed = await client.get(
                "/api/characters",
                headers={"Authorization": f"Bearer {admin_token}"},
            )
            assert allowed.status_code == 200
    finally:
        with SessionLocal() as db:
            save_broadcast_config(
                db,
                {"announcementEnabled": False, "maintenanceEnabled": False},
            )
        invalidate_broadcast_cache()


@pytest.mark.anyio
async def test_user_detail_kick_risk_policy_and_discount():
    _, admin_token = _create_user(is_admin=True)
    user_id, user_token = _create_user(is_admin=False, balance=50.0)
    transport = httpx.ASGITransport(app=app)

    async with httpx.AsyncClient(transport=transport, base_url="http://test") as client:
        # 1. 设置单用户每日消费上限与 VIP 8 折
        r = await client.patch(
            f"/api/admin/users/{user_id}",
            headers={"Authorization": f"Bearer {admin_token}"},
            json={"dailySpendLimit": 5.0, "discountRate": 0.8},
        )
        assert r.status_code == 200
        assert r.json()["user"]["dailySpendLimit"] == 5.0
        assert r.json()["user"]["discountRate"] == 0.8

        # 2. 验证 VIP 折扣计费与每日消费上限拦截
        with SessionLocal() as db:
            m = OfficialModel(
                display_name="测试毛利模型",
                model_name="test-margin-model",
                base_url="https://example.invalid/v1",
                api_key="sk-test-key",
                input_price_per_m=100.0,
                cached_input_price_per_m=10.0,
                output_price_per_m=200.0,
                cost_input_per_m=40.0,
                cost_output_per_m=80.0,
                fallback_base_url="https://backup.invalid/v1",
                fallback_api_key="sk-backup-key",
            )
            db.add(m)
            db.commit()
            db.refresh(m)

            u = db.get(User, user_id)
            def settle(prompt_tokens):
                return GenerationHub.charge_official_usage(
                    db=db,
                    request_id=f"req_{uuid.uuid4().hex[:8]}",
                    user=u,
                    official_model=m,
                    prompt_messages=[{"role": "user", "content": "hi"}],
                    raw_completion="hello",
                    usage_out={"prompt_tokens": prompt_tokens, "completion_tokens": 10_000},
                )

            # 折后 5.6 元超过 5 元上限，整笔拒绝。
            with pytest.raises(ValueError, match="每日上限"):
                settle(50_000)
            db.rollback()
            assert u.wallet_balance == 50.0
            assert not db.query(WalletTransaction).filter_by(user_id=user_id, tx_type="usage").count()

            # 原价 6.25 元，八折后正好到达 5 元上限。
            receipt = settle(42_500)
            assert receipt["cost"] == 5.0 and u.wallet_balance == 45.0
            with pytest.raises(ValueError, match="每日上限"):
                check_user_daily_spend_limit(db, u)

        # 3. 360° 详情抽屉接口
        det = await client.get(
            f"/api/admin/users/{user_id}/detail",
            headers={"Authorization": f"Bearer {admin_token}"},
        )
        assert det.status_code == 200
        data = det.json()
        assert data["metrics"]["todaySpend"] == 5.0
        assert len(data["recentTransactions"]) >= 1

        # 4. 强制全端踢下线：旧 JWT 应立刻 401
        ok_before = await client.get(
            "/api/auth/me",
            headers={"Authorization": f"Bearer {user_token}"},
        )
        assert ok_before.status_code == 200

        kick = await client.post(
            f"/api/admin/users/{user_id}/kick",
            headers={"Authorization": f"Bearer {admin_token}"},
        )
        assert kick.status_code == 200
        assert kick.json()["tokenVersion"] >= 1

        revoked = await client.get(
            "/api/auth/me",
            headers={"Authorization": f"Bearer {user_token}"},
        )
        assert revoked.status_code == 401


@pytest.mark.anyio
async def test_trends_audit_errors_exports_and_backup():
    _, admin_token = _create_user(is_admin=True)
    record_system_error(
        message="Selected model is at capacity",
        source="chat_generation",
        status_code=503,
        model_name="test-cap-model",
    )
    transport = httpx.ASGITransport(app=app)
    async with httpx.AsyncClient(transport=transport, base_url="http://test") as client:
        headers = {"Authorization": f"Bearer {admin_token}"}

        tr = await client.get("/api/admin/analytics/trends?days=7", headers=headers)
        assert tr.status_code == 200
        assert len(tr.json()["series"]) == 7

        aud = await client.get("/api/admin/audit-logs?limit=50", headers=headers)
        assert aud.status_code == 200
        assert isinstance(aud.json()["logs"], list)

        errs = await client.get("/api/admin/error-logs?category=capacity", headers=headers)
        assert errs.status_code == 200
        assert errs.json()["total"] >= 1
        assert errs.json()["summary"].get("capacity", 0) >= 1

        csv_fin = await client.get("/api/admin/export/finance.csv", headers=headers)
        assert csv_fin.status_code == 200
        assert "流水ID" in csv_fin.content.decode("utf-8-sig")

        csv_vch = await client.get("/api/admin/export/vouchers.csv", headers=headers)
        assert csv_vch.status_code == 200
        assert "券码" in csv_vch.content.decode("utf-8-sig")

        bak = await client.get("/api/admin/backup/sqlite", headers=headers)
        assert bak.status_code == 200
        raw_db = gzip.decompress(bak.content)
        assert raw_db.startswith(b"SQLite format 3\x00")


@pytest.mark.anyio
async def test_chat_checkpoints_branch_and_auto_backup():
    """验证 Galgame 剧情存档：指定楼层存档 -> 继续推进 -> 读档回退并自动保留原进度备份 -> 删除存档。"""
    from app.models.entities import Character, ChatMessageEntity, ChatSession

    user_id, user_token = _create_user(is_admin=False)
    headers = {"Authorization": f"Bearer {user_token}"}
    with SessionLocal() as db:
        char = Character(
            owner_id=user_id,
            name="星海测试旅伴",
            opening_message="第一幕开场白",
        )
        db.add(char)
        db.flush()
        chat = ChatSession(user_id=user_id, character_id=char.id)
        db.add(chat)
        db.flush()
        m1 = ChatMessageEntity(chat_id=chat.id, seq=1, role="assistant", branches_json='["第一幕开场白"]', active_branch_index=0)
        m2 = ChatMessageEntity(chat_id=chat.id, seq=2, role="user", branches_json='["选择路线A"]', active_branch_index=0)
        m3 = ChatMessageEntity(chat_id=chat.id, seq=3, role="assistant", branches_json='["进入A线结局"]', active_branch_index=0)
        db.add_all([m1, m2, m3])
        db.commit()
        chat_id, m1_id = chat.id, m1.id

    transport = httpx.ASGITransport(app=app)
    async with httpx.AsyncClient(transport=transport, base_url="http://test") as client:
        # 1. 在第 1 幕创建命名分支存档
        c_res = await client.post(
            f"/api/chats/{chat_id}/checkpoints",
            headers=headers,
            json={"title": "分歧点之前", "note": "准备走B线", "upToMessageId": m1_id},
        )
        assert c_res.status_code == 200
        cp = c_res.json()["checkpoint"]
        assert cp["messageCount"] == 1
        assert cp["title"] == "分歧点之前"

        # 2. 读档切回第 1 幕，且自动保存原 3 幕进度作为防丢备份
        r_res = await client.post(
            f"/api/chats/{chat_id}/checkpoints/{cp['id']}/restore",
            headers=headers,
            json={"autoBackup": True},
        )
        assert r_res.status_code == 200
        r_data = r_res.json()
        assert len(r_data["messages"]) == 1
        assert r_data["autoBackup"] is not None
        assert r_data["autoBackup"]["messageCount"] == 3

        # 3. 列表应能看到原存档 + 自动备份共 2 条，并可删除
        l_res = await client.get(f"/api/chats/{chat_id}/checkpoints", headers=headers)
        assert l_res.status_code == 200
        assert len(l_res.json()["checkpoints"]) == 2

        d_res = await client.delete(
            f"/api/chats/{chat_id}/checkpoints/{cp['id']}",
            headers=headers,
        )
        assert d_res.status_code == 200
