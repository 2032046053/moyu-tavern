"""服务端存储治理测试：
1. SHA-256 上传内容去重（立绘、头像、世界书封面、Live2D 包）；
2. Android 历史 APK 裁剪（保留最新 keep 版，清理老版本与超时临时包）；
3. 角色/世界书删除时的受管文件引用计数安全回收（共用保留、归零回收、不误删本地背景区）；
4. 管理后台 GET /api/admin/storage/summary 与 POST /api/admin/storage/cleanup（含权限校验与 SQLite 压缩）。
"""

import io
import json
import os
from pathlib import Path
import struct
import tempfile
import time
import uuid
import zipfile
import zlib

_tmp_root = Path(tempfile.mkdtemp(prefix="moyu_tavern_storage_"))
os.environ.setdefault("DATABASE_URL", f"sqlite:///{(_tmp_root / 'storage.db').as_posix()}")
os.environ.setdefault("UPLOAD_DIR", str(_tmp_root / "uploads"))
os.environ.setdefault("ANDROID_RELEASE_DIR", str(_tmp_root / "android-releases"))

import httpx  # noqa: E402
import pytest  # noqa: E402

from app.core.config import get_settings  # noqa: E402
from app.core.database import (  # noqa: E402
    Base,
    SessionLocal,
    engine,
    run_lightweight_migrations,
)
from app.main import app  # noqa: E402
from app.models.entities import ChatRequestReceipt, ChatSession, User  # noqa: E402
from app.services.android_release import prune_old_releases, publish_release, read_release  # noqa: E402
from app.services.seed_data import seed_defaults_if_empty  # noqa: E402


def _make_png(color_byte: int = 0xAA, chara_json: dict | None = None) -> bytes:
    sig = b"\x89PNG\r\n\x1a\n"
    ihdr_data = struct.pack(">IIBBBBB", 2, 2, 8, 2, 0, 0, 0)
    ihdr = (
        struct.pack(">I", len(ihdr_data))
        + b"IHDR"
        + ihdr_data
        + struct.pack(">I", zlib.crc32(b"IHDR" + ihdr_data) & 0xFFFFFFFF)
    )
    chunks = [sig, ihdr]
    if chara_json is not None:
        import base64

        b64 = base64.b64encode(json.dumps(chara_json, ensure_ascii=False).encode("utf-8"))
        text_payload = b"chara\x00" + b64
        chunks.append(
            struct.pack(">I", len(text_payload))
            + b"tEXt"
            + text_payload
            + struct.pack(">I", zlib.crc32(b"tEXt" + text_payload) & 0xFFFFFFFF)
        )
    raw_pixels = zlib.compress(b"".join(b"\x00" + bytes([color_byte] * 6) for _ in range(2)))
    idat = (
        struct.pack(">I", len(raw_pixels))
        + b"IDAT"
        + raw_pixels
        + struct.pack(">I", zlib.crc32(b"IDAT" + raw_pixels) & 0xFFFFFFFF)
    )
    iend = (
        struct.pack(">I", 0)
        + b"IEND"
        + struct.pack(">I", zlib.crc32(b"IEND") & 0xFFFFFFFF)
    )
    chunks.extend([idat, iend])
    return b"".join(chunks)


def _make_live2d_zip(seed: int = 1) -> bytes:
    buf = io.BytesIO()
    model3 = {
        "Version": 3,
        "FileReferences": {"Moc": "demo.moc3", "Textures": ["tex.png"]},
    }
    with zipfile.ZipFile(buf, "w") as zf:
        zf.writestr("demo.model3.json", json.dumps(model3))
        zf.writestr("demo.moc3", b"MOC3" + bytes([4, seed, 0, 0]) + b"\x00" * 32)
        zf.writestr("tex.png", _make_png(seed))
    return buf.getvalue()


@pytest.fixture(scope="module", autouse=True)
def _setup_db():
    Base.metadata.create_all(bind=engine)
    run_lightweight_migrations()
    db = SessionLocal()
    try:
        seed_defaults_if_empty(db)
    finally:
        db.close()
    yield


async def _register(client: httpx.AsyncClient, *, is_admin: bool = False) -> tuple[str, dict[str, str]]:
    email = f"store_{uuid.uuid4().hex[:8]}@test.local"
    r = await client.post(
        "/api/auth/register",
        json={"nickname": "存储测试", "email": email, "password": "password123"},
    )
    assert r.status_code == 200, r.text
    uid = r.json()["user"]["id"]
    token = r.json()["accessToken"]
    if is_admin:
        with SessionLocal() as db:
            u = db.get(User, uid)
            assert u is not None
            u.is_admin = True
            db.commit()
    return uid, {"Authorization": f"Bearer {token}"}


def test_android_release_auto_prune_keeps_latest_n(tmp_path):
    """验证发布新 APK 时自动裁剪旧版（保留最新 2 版），同时清理过期残留临时包。"""
    rel_dir = tmp_path / "apks"
    for build in range(101, 106):
        src = tmp_path / f"v{build}.apk"
        src.write_bytes(f"apk-binary-build-{build}-".encode() + b"x" * 2048)
        publish_release(src, build, rel_dir, keep=2)

    # 仅保留 104、105 两个版本目录
    remaining = sorted(int(p.name) for p in rel_dir.iterdir() if p.is_dir() and p.name.isdigit())
    assert remaining == [104, 105]
    assert read_release(rel_dir).build == 105
    assert read_release(rel_dir, 104).build == 104

    # 放置一个超时残留的 incoming-*.apk，验证 prune 会安全清理
    stale_tmp = rel_dir / "incoming-99.apk"
    stale_tmp.write_bytes(b"0" * 4096)
    old_ts = time.time() - 7200
    os.utime(stale_tmp, (old_ts, old_ts))
    res = prune_old_releases(rel_dir, keep=2)
    assert res["freedBytes"] >= 4096
    assert not stale_tmp.exists()


@pytest.mark.asyncio
async def test_upload_dedup_and_refcounted_managed_file_cleanup():
    """验证重复上传按 SHA-256 去重，且角色卡 PNG 在无任何引用后自动安全回收。"""
    transport = httpx.ASGITransport(app=app)
    async with httpx.AsyncClient(transport=transport, base_url="http://store.test") as client:
        _, hdr = await _register(client)

        # 1. 同一张头像 / 立绘 / Live2D 重复上传两次，URL 完全一致（0 额外磁盘写入）
        png_bytes = _make_png(0x55)
        u1 = await client.post(
            "/api/auth/upload-image",
            headers=hdr,
            files={"file": ("avatar1.png", png_bytes, "image/png")},
        )
        u2 = await client.post(
            "/api/auth/upload-image",
            headers=hdr,
            files={"file": ("avatar2.png", png_bytes, "image/png")},
        )
        assert u1.status_code == 200 and u2.status_code == 200
        assert u1.json()["url"] == u2.json()["url"]

        p1 = await client.post(
            "/api/portraits/upload",
            headers=hdr,
            files={"file": ("p1.png", png_bytes, "image/png")},
        )
        p2 = await client.post(
            "/api/portraits/upload",
            headers=hdr,
            files={"file": ("p2.png", png_bytes, "image/png")},
        )
        assert p1.status_code == 200 and p2.status_code == 200
        assert p1.json()["portraitUrl"] == p2.json()["portraitUrl"]

        l2d_zip = _make_live2d_zip(7)
        l1 = await client.post(
            "/api/portraits/live2d/upload",
            headers=hdr,
            files={"files": ("m1.zip", l2d_zip, "application/zip")},
        )
        l2 = await client.post(
            "/api/portraits/live2d/upload",
            headers=hdr,
            files={"files": ("m2.zip", l2d_zip, "application/zip")},
        )
        assert l1.status_code == 200 and l2.status_code == 200
        assert l1.json()["bundleId"] == l2.json()["bundleId"]

        # 2. 同一张 PNG 角色卡导入两次（产生 2 个角色共用同一 card_*.png）
        card_png = _make_png(
            0x77,
            chara_json={
                "spec": "chara_card_v2",
                "data": {"name": "去重测试角色", "first_mes": "你好！"},
            },
        )
        c1 = await client.post(
            "/api/characters/import-card",
            headers=hdr,
            files={"file": ("dup_card.png", card_png, "image/png")},
        )
        c2 = await client.post(
            "/api/characters/import-card",
            headers=hdr,
            files={"file": ("dup_card_copy.png", card_png, "image/png")},
        )
        assert c1.status_code == 200 and c2.status_code == 200
        url1 = c1.json()["character"]["portraitUrl"]
        url2 = c2.json()["character"]["portraitUrl"]
        assert url1 == url2 and url1.startswith("/uploads/card_")

        upload_dir = Path(get_settings().upload_dir)
        disk_file = upload_dir / url1.removeprefix("/uploads/")
        assert disk_file.is_file()

        # 删除第 1 个角色时，第 2 个角色仍在引用，磁盘文件必须保留
        del1 = await client.delete(f"/api/characters/{c1.json()['character']['id']}", headers=hdr)
        assert del1.status_code == 200
        assert disk_file.is_file()

        # 删除第 2 个角色后引用计数归 0，card_*.png 立即安全回收
        del2 = await client.delete(f"/api/characters/{c2.json()['character']['id']}", headers=hdr)
        assert del2.status_code == 200
        assert not disk_file.exists()


@pytest.mark.asyncio
async def test_admin_storage_summary_and_safe_cleanup(tmp_path, monkeypatch):
    """验证管理后台存储诊断与一键安全瘦身（权限校验、旧 APK/孤立卡片/过期回执清理、保留立绘区）。"""
    iso_uploads = tmp_path / "iso_uploads"
    iso_releases = tmp_path / "iso_releases"
    iso_uploads.mkdir(parents=True, exist_ok=True)
    iso_releases.mkdir(parents=True, exist_ok=True)
    settings = get_settings()
    monkeypatch.setattr(settings, "upload_dir", str(iso_uploads))
    monkeypatch.setattr(settings, "android_release_dir", str(iso_releases))

    # 造 4 个历史 APK 版本
    for b in (201, 202, 203, 204):
        src = tmp_path / f"b{b}.apk"
        src.write_bytes(f"apk-{b}-".encode() + b"A" * 4096)
        publish_release(src, b, iso_releases)

    # 造 1 个超过 48 小时的孤立角色卡原图（应被安全清理）
    orphan_card = iso_uploads / "card_deadbeef000000000001.png"
    orphan_card.write_bytes(b"X" * 8192)
    old_mtime = time.time() - 48 * 3600
    os.utime(orphan_card, (old_mtime, old_mtime))

    # 造 1 个未入库的用户本地背景立绘（默认安全清理绝不能误删！）
    portraits_dir = iso_uploads / "portraits"
    portraits_dir.mkdir(parents=True, exist_ok=True)
    local_bg = portraits_dir / "prt_localbg0000000000001.webp"
    local_bg.write_bytes(b"B" * 4096)
    os.utime(local_bg, (old_mtime, old_mtime))

    transport = httpx.ASGITransport(app=app)
    async with httpx.AsyncClient(transport=transport, base_url="http://store.test") as client:
        _, user_hdr = await _register(client, is_admin=False)
        admin_uid, admin_hdr = await _register(client, is_admin=True)

        # 造 25 条历史聊天幂等回执
        with SessionLocal() as db:
            sess = ChatSession(user_id=admin_uid, character_id="char_storage_receipt_test")
            db.add(sess)
            db.flush()
            for i in range(25):
                db.add(
                    ChatRequestReceipt(
                        chat_id=sess.id,
                        request_key=f"rk_{i}",
                        fingerprint=f"fp_{i}",
                        task_id=f"tsk_{i:04d}",
                        response_json='{"ok":true}',
                    )
                )
            db.commit()

        # 普通用户无权查看或清理存储
        assert (await client.get("/api/admin/storage/summary", headers=user_hdr)).status_code == 403
        assert (
            await client.post("/api/admin/storage/cleanup", headers=user_hdr, json={})
        ).status_code == 403

        # 管理员拉取存储概览
        summary_resp = await client.get("/api/admin/storage/summary", headers=admin_hdr)
        assert summary_resp.status_code == 200, summary_resp.text
        summary = summary_resp.json()
        assert summary["androidReleases"]["versionCount"] == 4
        assert summary["androidReleases"]["oldVersionCount"] == 2
        assert summary["cardsAndCovers"]["orphanCount"] == 1
        assert summary["portraitsAndAvatars"]["fileCount"] == 1

        # 执行默认一键安全瘦身（不勾选深度清理未入库立绘）
        clean_resp = await client.post(
            "/api/admin/storage/cleanup",
            headers=admin_hdr,
            json={
                "pruneApks": True,
                "keepApks": 2,
                "cleanupOrphanCardsCovers": True,
                "cleanupOldReceipts": True,
                "keepReceipts": 5,
                "compactDatabase": True,
                "cleanupUnreferencedPortraits": False,
                "graceHours": 24,
            },
        )
        assert clean_resp.status_code == 200, clean_resp.text
        cleanup = clean_resp.json()["cleanup"]
        assert cleanup["apks"]["removedVersions"] == 2
        assert cleanup["cardsAndCovers"]["removedFiles"] == 1
        assert cleanup["receipts"]["removedRows"] >= 20
        assert cleanup["totalFreedBytes"] > 0
        assert not orphan_card.exists()
        # 玩家本地自定义背景文件必须完整保留！
        assert local_bg.is_file()
