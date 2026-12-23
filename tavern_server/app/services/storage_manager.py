"""服务端存储治理服务：内容去重落盘、引用扫描、安全清理、数据库压缩与容量监控。"""

from __future__ import annotations

import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import time
from typing import Any, Iterable, Optional
from urllib.parse import unquote, urlparse
import uuid

from sqlalchemy import delete, func, select, text
from sqlalchemy.orm import Session

from ..core.database import engine
from ..models.entities import (
    ArchivedMemoryBlock,
    Character,
    ChatMessageEntity,
    ChatRequestReceipt,
    ChatSession,
    PlayerPersona,
    PromptPreset,
    SiteSetting,
    User,
    WalletTransaction,
    WorldbookPackage,
)
from .android_release import prune_old_releases, read_release

_UPLOADS_URL_RE = re.compile(r"/uploads/[^\s\"'<>\\]+")

# 仅由服务端角色卡导入与管理后台世界书封面生成的受管前缀（绝不会与客户端本地自定义背景混淆）
_MANAGED_CARD_COVER_PREFIXES = ("card_", "admin_card_", "wb_")


def save_deduplicated_upload(
    target_dir: Path,
    *,
    prefix: str,
    suffix: str,
    data: bytes,
    url_prefix: str = "/uploads",
) -> tuple[str, bool]:
    """按 SHA-256 内容指纹原子落盘，重复上传完全相同文件时直接复用，避免磁盘冗余。

    返回 (url, deduplicated)。
    """
    target_dir.mkdir(parents=True, exist_ok=True)
    digest = hashlib.sha256(data).hexdigest()[:20]
    clean_suffix = suffix if suffix.startswith(".") else f".{suffix}"
    filename = f"{prefix}_{digest}{clean_suffix.lower()}"
    final_path = target_dir / filename
    url = f"{url_prefix.rstrip('/')}/{filename}"

    if final_path.is_file():
        try:
            if final_path.stat().st_size == len(data):
                return url, True
        except OSError:
            pass

    tmp_path = target_dir / f".tmp_{uuid.uuid4().hex[:10]}_{filename}"
    try:
        tmp_path.write_bytes(data)
        os.replace(tmp_path, final_path)
    finally:
        if tmp_path.exists():
            try:
                tmp_path.unlink()
            except OSError:
                pass
    return url, False


def _normalize_upload_rel_path(raw_url: str) -> Optional[str]:
    """将 /uploads/... 或完整 URL 提取为相对于 upload_dir 的安全 POSIX 相对路径。"""
    clean = (raw_url or "").strip()
    if not clean:
        return None
    if "://" in clean:
        clean = urlparse(clean).path
    clean = clean.split("?", 1)[0].split("#", 1)[0]
    if not clean.startswith("/uploads/"):
        return None
    rel = unquote(clean[len("/uploads/") :]).lstrip("/")
    if not rel or ".." in Path(rel).parts:
        return None
    return rel.replace("\\", "/")


def _extract_urls_from_text(blob: str) -> list[str]:
    if not blob or "/uploads/" not in blob:
        return []
    return _UPLOADS_URL_RE.findall(blob)


def extract_character_upload_urls(char: Character) -> set[str]:
    """提取角色记录当前引用的所有 /uploads/ 路径。"""
    urls: set[str] = set()
    if char.portrait_url and "/uploads/" in char.portrait_url:
        urls.add(char.portrait_url)
    if char.portrait_meta_json:
        urls.update(_extract_urls_from_text(char.portrait_meta_json))
    return urls


def extract_worldbook_upload_urls(wb: WorldbookPackage) -> set[str]:
    """提取世界书记录当前引用的所有 /uploads/ 路径。"""
    urls: set[str] = set()
    if wb.cover_url and "/uploads/" in wb.cover_url:
        urls.add(wb.cover_url)
    if wb.bundled_character_json:
        urls.update(_extract_urls_from_text(wb.bundled_character_json))
    return urls


def collect_db_referenced_uploads(db: Session) -> tuple[set[str], set[str]]:
    """扫描数据库全部实体，返回 (被引用的相对文件路径集合, 被引用的 Live2D bundleId 集合)。"""
    rel_files: set[str] = set()
    live2d_bundles: set[str] = set()

    def _register_url(raw: str) -> None:
        rel = _normalize_upload_rel_path(raw)
        if not rel:
            return
        rel_files.add(rel)
        if rel.startswith("live2d/"):
            parts = rel.split("/")
            if len(parts) >= 2 and parts[1]:
                live2d_bundles.add(parts[1])

    for (avatar,) in db.execute(select(User.avatar_url)).all():
        if avatar:
            _register_url(str(avatar))

    for (avatar,) in db.execute(select(PlayerPersona.avatar_url)).all():
        if avatar:
            _register_url(str(avatar))

    for p_url, p_meta in db.execute(
        select(Character.portrait_url, Character.portrait_meta_json)
    ).all():
        if p_url:
            _register_url(str(p_url))
        if p_meta:
            for u in _extract_urls_from_text(str(p_meta)):
                _register_url(u)
            try:
                meta_obj = json.loads(p_meta)
                if isinstance(meta_obj, dict):
                    bid = str(meta_obj.get("bundleId") or "").strip()
                    if bid:
                        live2d_bundles.add(bid)
            except Exception:
                pass

    for cover_url, bundled_json in db.execute(
        select(WorldbookPackage.cover_url, WorldbookPackage.bundled_character_json)
    ).all():
        if cover_url:
            _register_url(str(cover_url))
        if bundled_json:
            for u in _extract_urls_from_text(str(bundled_json)):
                _register_url(u)

    for (val_json,) in db.execute(select(SiteSetting.value_json)).all():
        if val_json:
            for u in _extract_urls_from_text(str(val_json)):
                _register_url(u)

    for (meta_json,) in db.execute(select(ChatMessageEntity.meta_json)).all():
        if meta_json and "/uploads/" in str(meta_json):
            for u in _extract_urls_from_text(str(meta_json)):
                _register_url(u)

    return rel_files, live2d_bundles


def cleanup_unreferenced_managed_files(
    db: Session,
    candidate_urls: Iterable[str],
    upload_dir: Path,
) -> int:
    """角色/世界书删除或替换后，安全回收不再被数据库引用的受管角色卡原图（card_*）与世界书封面（wb_*）。

    不触碰用户通过通用接口上传且可能被客户端本地自定义背景复用的 portraits/ 与 img_*，彻底杜绝误删。
    """
    candidates: set[str] = set()
    for raw in candidate_urls:
        rel = _normalize_upload_rel_path(raw)
        if not rel or "/" in rel:
            continue
        if rel.startswith(_MANAGED_CARD_COVER_PREFIXES):
            candidates.add(rel)
    if not candidates:
        return 0

    ref_files, _ = collect_db_referenced_uploads(db)
    root = upload_dir.resolve()
    freed = 0
    for rel in candidates:
        if rel in ref_files:
            continue
        target = (root / rel).resolve()
        if not str(target).startswith(str(root)) or not target.is_file():
            continue
        try:
            size = target.stat().st_size
            target.unlink(missing_ok=True)
            freed += size
        except OSError:
            pass
    return freed


def _dir_size_and_count(directory: Path) -> tuple[int, int]:
    if not directory.exists():
        return 0, 0
    total_bytes = 0
    file_count = 0
    for item in directory.rglob("*"):
        if item.is_file():
            try:
                total_bytes += item.stat().st_size
                file_count += 1
            except OSError:
                pass
    return total_bytes, file_count


def _sqlite_db_path(db_url: str) -> Optional[Path]:
    if not db_url.startswith("sqlite:///"):
        return None
    raw = db_url.replace("sqlite:///", "", 1)
    if raw == ":memory:" or raw.startswith(":memory:"):
        return None
    return Path(raw)


def _inspect_sqlite_storage(db_url: str) -> dict[str, Any]:
    db_path = _sqlite_db_path(db_url)
    info: dict[str, Any] = {
        "dialect": engine.dialect.name,
        "path": str(db_path) if db_path else "",
        "mainBytes": 0,
        "walBytes": 0,
        "shmBytes": 0,
        "totalBytes": 0,
        "reclaimableFreelistBytes": 0,
    }
    if db_path is not None:
        for key, candidate in (
            ("mainBytes", db_path),
            ("walBytes", Path(f"{db_path}-wal")),
            ("shmBytes", Path(f"{db_path}-shm")),
        ):
            if candidate.is_file():
                try:
                    info[key] = candidate.stat().st_size
                except OSError:
                    info[key] = 0
        info["totalBytes"] = info["mainBytes"] + info["walBytes"] + info["shmBytes"]

    if engine.dialect.name == "sqlite":
        try:
            with engine.connect() as conn:
                page_size = int(conn.execute(text("PRAGMA page_size")).scalar() or 0)
                freelist = int(conn.execute(text("PRAGMA freelist_count")).scalar() or 0)
                info["reclaimableFreelistBytes"] = max(0, page_size * freelist)
        except Exception:
            pass
    return info


def cleanup_old_chat_receipts(db: Session, *, keep_latest: int = 300) -> int:
    """清理过期的聊天幂等回执（保留最近 keep_latest 条），避免 chat_request_receipts 表无限增长。"""
    total = int(db.scalar(select(func.count()).select_from(ChatRequestReceipt)) or 0)
    if total <= keep_latest:
        return 0
    if engine.dialect.name == "sqlite":
        res = db.execute(
            text(
                "DELETE FROM chat_request_receipts "
                "WHERE rowid NOT IN ("
                "  SELECT rowid FROM chat_request_receipts ORDER BY rowid DESC LIMIT :keep"
                ")"
            ),
            {"keep": max(0, int(keep_latest))},
        )
        db.commit()
        return max(0, int(res.rowcount or 0))
    # 非 SQLite 数据库按 task_id 留存最新记录
    to_keep = db.scalars(
        select(ChatRequestReceipt.task_id)
        .order_by(ChatRequestReceipt.task_id.desc())
        .limit(max(0, int(keep_latest)))
    ).all()
    if not to_keep:
        return 0
    res = db.execute(
        delete(ChatRequestReceipt).where(ChatRequestReceipt.task_id.not_in(to_keep))
    )
    db.commit()
    return max(0, int(res.rowcount or 0))


def compact_sqlite_database(
    db_url: str,
    *,
    force_vacuum: bool = False,
    vacuum_threshold_bytes: int = 512 * 1024,
) -> dict[str, Any]:
    """截断 SQLite WAL 日志并按需执行 VACUUM 回收空闲碎片页。"""
    if engine.dialect.name != "sqlite":
        return {"supported": False, "beforeBytes": 0, "afterBytes": 0, "freedBytes": 0, "vacuumed": False}

    before = _inspect_sqlite_storage(db_url)
    vacuumed = False
    with engine.connect().execution_options(isolation_level="AUTOCOMMIT") as conn:
        conn.execute(text("PRAGMA wal_checkpoint(TRUNCATE)"))
        page_size = int(conn.execute(text("PRAGMA page_size")).scalar() or 0)
        freelist = int(conn.execute(text("PRAGMA freelist_count")).scalar() or 0)
        freelist_bytes = max(0, page_size * freelist)
        if force_vacuum or freelist_bytes >= vacuum_threshold_bytes:
            conn.execute(text("VACUUM"))
            conn.execute(text("PRAGMA wal_checkpoint(TRUNCATE)"))
            vacuumed = True
        conn.execute(text("PRAGMA optimize"))

    after = _inspect_sqlite_storage(db_url)
    freed = max(0, before["totalBytes"] - after["totalBytes"])
    return {
        "supported": True,
        "beforeBytes": before["totalBytes"],
        "afterBytes": after["totalBytes"],
        "freedBytes": freed,
        "vacuumed": vacuumed,
    }


def inspect_storage_summary(
    db: Session,
    *,
    upload_dir: Path,
    release_dir: Path,
    web_dist_dir: Path,
    db_url: str,
    keep_apks: int = 2,
    orphan_grace_hours: int = 24,
) -> dict[str, Any]:
    """全面扫描服务器磁盘、数据库、历史 APK 与各类上传资源，给出可释放空间评估。"""
    probe_dir = upload_dir if upload_dir.exists() else Path(".")
    disk_usage = shutil.disk_usage(probe_dir)
    disk_info = {
        "totalBytes": int(disk_usage.total),
        "usedBytes": int(disk_usage.used),
        "freeBytes": int(disk_usage.free),
        "usedPercent": round((disk_usage.used / disk_usage.total) * 100.0, 1)
        if disk_usage.total
        else 0.0,
    }

    ref_files, ref_live2d = collect_db_referenced_uploads(db)
    cutoff_ts = time.time() - max(0, orphan_grace_hours) * 3600

    # 1. Android 历史 APK 分析
    latest_build = 0
    try:
        if (release_dir / "latest.json").is_file():
            latest_build = read_release(release_dir).build
    except Exception:
        latest_build = 0

    apk_versions: list[tuple[int, int]] = []
    stale_apk_temp_bytes = 0
    if release_dir.is_dir():
        for entry in release_dir.iterdir():
            if entry.is_dir() and entry.name.isdigit():
                sz, _ = _dir_size_and_count(entry)
                apk_versions.append((int(entry.name), sz))
            elif entry.name.startswith(("incoming-", ".publishing-")):
                try:
                    if entry.stat().st_mtime < time.time() - 3600:
                        if entry.is_dir():
                            sz, _ = _dir_size_and_count(entry)
                        else:
                            sz = entry.stat().st_size
                        stale_apk_temp_bytes += sz
                except OSError:
                    pass
    apk_versions.sort(key=lambda x: x[0], reverse=True)
    keep_set = {b for b, _ in apk_versions[: max(1, keep_apks)]}
    if latest_build > 0:
        keep_set.add(latest_build)
    apk_total_bytes = sum(sz for _, sz in apk_versions) + stale_apk_temp_bytes
    apk_reclaimable_bytes = (
        sum(sz for b, sz in apk_versions if b not in keep_set) + stale_apk_temp_bytes
    )
    apk_old_count = sum(1 for b, _ in apk_versions if b not in keep_set)

    # 2. 上传目录分类统计
    cards_bytes = 0
    cards_count = 0
    cards_orphan_bytes = 0
    cards_orphan_count = 0

    portraits_bytes = 0
    portraits_count = 0
    portraits_unreferenced_bytes = 0
    portraits_unreferenced_count = 0

    live2d_bytes = 0
    live2d_bundles_count = 0
    live2d_unreferenced_bytes = 0
    live2d_unreferenced_count = 0

    other_uploads_bytes = 0
    other_uploads_count = 0

    if upload_dir.is_dir():
        # 2a. 根目录文件（card_* / admin_card_* / wb_* / img_*）
        for entry in upload_dir.iterdir():
            if not entry.is_file() or entry.name.startswith(".tmp_"):
                continue
            try:
                st = entry.stat()
            except OSError:
                continue
            rel = entry.name
            if rel.startswith(_MANAGED_CARD_COVER_PREFIXES):
                cards_bytes += st.st_size
                cards_count += 1
                if rel not in ref_files and st.st_mtime <= cutoff_ts:
                    cards_orphan_bytes += st.st_size
                    cards_orphan_count += 1
            elif rel.startswith("img_"):
                portraits_bytes += st.st_size
                portraits_count += 1
                if rel not in ref_files and st.st_mtime <= cutoff_ts:
                    portraits_unreferenced_bytes += st.st_size
                    portraits_unreferenced_count += 1
            else:
                other_uploads_bytes += st.st_size
                other_uploads_count += 1

        # 2b. portraits/ 子目录
        portraits_dir = upload_dir / "portraits"
        if portraits_dir.is_dir():
            for entry in portraits_dir.iterdir():
                if not entry.is_file() or entry.name.startswith(".tmp_"):
                    continue
                try:
                    st = entry.stat()
                except OSError:
                    continue
                rel = f"portraits/{entry.name}"
                portraits_bytes += st.st_size
                portraits_count += 1
                if rel not in ref_files and st.st_mtime <= cutoff_ts:
                    portraits_unreferenced_bytes += st.st_size
                    portraits_unreferenced_count += 1

        # 2c. live2d/ 子目录
        live2d_dir = upload_dir / "live2d"
        if live2d_dir.is_dir():
            for bundle_dir in live2d_dir.iterdir():
                if not bundle_dir.is_dir():
                    continue
                sz, _ = _dir_size_and_count(bundle_dir)
                live2d_bytes += sz
                live2d_bundles_count += 1
                try:
                    mtime = bundle_dir.stat().st_mtime
                except OSError:
                    mtime = time.time()
                if bundle_dir.name not in ref_live2d and mtime <= cutoff_ts:
                    live2d_unreferenced_bytes += sz
                    live2d_unreferenced_count += 1

    web_bytes, web_files = _dir_size_and_count(web_dist_dir)
    db_storage = _inspect_sqlite_storage(db_url)

    table_counts = {
        "users": int(db.scalar(select(func.count(User.id))) or 0),
        "characters": int(db.scalar(select(func.count(Character.id))) or 0),
        "worldbooks": int(db.scalar(select(func.count(WorldbookPackage.id))) or 0),
        "presets": int(db.scalar(select(func.count(PromptPreset.id))) or 0),
        "chatSessions": int(db.scalar(select(func.count(ChatSession.id))) or 0),
        "chatMessages": int(db.scalar(select(func.count(ChatMessageEntity.id))) or 0),
        "chatReceipts": int(db.scalar(select(func.count()).select_from(ChatRequestReceipt)) or 0),
        "archivedMemoryBlocks": int(
            db.scalar(select(func.count()).select_from(ArchivedMemoryBlock)) or 0
        ),
        "walletTransactions": int(db.scalar(select(func.count(WalletTransaction.id))) or 0),
    }

    safe_reclaimable_bytes = (
        apk_reclaimable_bytes
        + cards_orphan_bytes
        + db_storage["reclaimableFreelistBytes"]
        + db_storage["walBytes"]
    )
    app_data_total_bytes = (
        db_storage["totalBytes"]
        + apk_total_bytes
        + cards_bytes
        + portraits_bytes
        + live2d_bytes
        + other_uploads_bytes
        + web_bytes
    )

    return {
        "disk": disk_info,
        "appDataTotalBytes": app_data_total_bytes,
        "safeReclaimableBytes": safe_reclaimable_bytes,
        "database": {
            **db_storage,
            "tableCounts": table_counts,
        },
        "androidReleases": {
            "totalBytes": apk_total_bytes,
            "versionCount": len(apk_versions),
            "latestBuild": latest_build,
            "oldVersionCount": apk_old_count,
            "reclaimableBytes": apk_reclaimable_bytes,
            "keepDefault": keep_apks,
        },
        "cardsAndCovers": {
            "totalBytes": cards_bytes,
            "fileCount": cards_count,
            "orphanCount": cards_orphan_count,
            "reclaimableBytes": cards_orphan_bytes,
        },
        "portraitsAndAvatars": {
            "totalBytes": portraits_bytes,
            "fileCount": portraits_count,
            "unreferencedCount": portraits_unreferenced_count,
            "unreferencedBytes": portraits_unreferenced_bytes,
        },
        "live2dBundles": {
            "totalBytes": live2d_bytes,
            "bundleCount": live2d_bundles_count,
            "unreferencedCount": live2d_unreferenced_count,
            "unreferencedBytes": live2d_unreferenced_bytes,
        },
        "webDist": {
            "totalBytes": web_bytes,
            "fileCount": web_files,
        },
    }


def run_storage_cleanup(
    db: Session,
    *,
    upload_dir: Path,
    release_dir: Path,
    db_url: str,
    prune_apks: bool = True,
    keep_apks: int = 2,
    cleanup_orphan_cards_covers: bool = True,
    cleanup_old_receipts: bool = True,
    keep_receipts: int = 300,
    compact_database: bool = True,
    cleanup_unreferenced_portraits: bool = False,
    grace_hours: int = 24,
) -> dict[str, Any]:
    """按勾选策略安全执行服务器存储瘦身，并返回各分项精准释放字节数。"""
    freed_apks_bytes = 0
    removed_apk_versions = 0
    if prune_apks:
        apk_res = prune_old_releases(release_dir, keep=max(1, keep_apks))
        freed_apks_bytes = int(apk_res.get("freedBytes") or 0)
        removed_apk_versions = int(apk_res.get("removedCount") or 0)

    cutoff_ts = time.time() - max(0, grace_hours) * 3600
    ref_files, ref_live2d = collect_db_referenced_uploads(db)

    freed_cards_bytes = 0
    removed_cards_count = 0
    freed_portraits_bytes = 0
    removed_portraits_count = 0
    freed_live2d_bytes = 0
    removed_live2d_count = 0

    if upload_dir.is_dir():
        root = upload_dir.resolve()
        # 清理残留临时写入文件
        for tmp in upload_dir.rglob(".tmp_*"):
            if tmp.is_file():
                try:
                    if tmp.stat().st_mtime <= time.time() - 3600:
                        tmp.unlink(missing_ok=True)
                except OSError:
                    pass

        if cleanup_orphan_cards_covers:
            for entry in upload_dir.iterdir():
                if not entry.is_file() or not entry.name.startswith(_MANAGED_CARD_COVER_PREFIXES):
                    continue
                if entry.name in ref_files:
                    continue
                try:
                    st = entry.stat()
                    if st.st_mtime > cutoff_ts:
                        continue
                    entry.unlink(missing_ok=True)
                    freed_cards_bytes += st.st_size
                    removed_cards_count += 1
                except OSError:
                    pass

        if cleanup_unreferenced_portraits:
            # 深度清理（仅管理员显式勾选）：清理超过保护期的未入库头像、立绘与 Live2D
            for entry in upload_dir.iterdir():
                if not entry.is_file() or not entry.name.startswith("img_"):
                    continue
                if entry.name in ref_files:
                    continue
                try:
                    st = entry.stat()
                    if st.st_mtime > cutoff_ts:
                        continue
                    entry.unlink(missing_ok=True)
                    freed_portraits_bytes += st.st_size
                    removed_portraits_count += 1
                except OSError:
                    pass

            portraits_dir = upload_dir / "portraits"
            if portraits_dir.is_dir():
                for entry in portraits_dir.iterdir():
                    if not entry.is_file() or entry.name.startswith(".tmp_"):
                        continue
                    rel = f"portraits/{entry.name}"
                    if rel in ref_files:
                        continue
                    try:
                        st = entry.stat()
                        if st.st_mtime > cutoff_ts:
                            continue
                        entry.unlink(missing_ok=True)
                        freed_portraits_bytes += st.st_size
                        removed_portraits_count += 1
                    except OSError:
                        pass

            live2d_dir = upload_dir / "live2d"
            if live2d_dir.is_dir():
                for bundle_dir in live2d_dir.iterdir():
                    if not bundle_dir.is_dir() or bundle_dir.name in ref_live2d:
                        continue
                    resolved = bundle_dir.resolve()
                    if not str(resolved).startswith(str(root)):
                        continue
                    try:
                        if bundle_dir.stat().st_mtime > cutoff_ts:
                            continue
                        sz, _ = _dir_size_and_count(bundle_dir)
                        shutil.rmtree(bundle_dir, ignore_errors=True)
                        freed_live2d_bytes += sz
                        removed_live2d_count += 1
                    except OSError:
                        pass

    removed_receipts = 0
    if cleanup_old_receipts:
        removed_receipts = cleanup_old_chat_receipts(db, keep_latest=keep_receipts)

    db_compact_res = {"freedBytes": 0, "vacuumed": False}
    if compact_database:
        # 关闭当前事务持有的只读快照，避免与 VACUUM 冲突
        db.commit()
        db_compact_res = compact_sqlite_database(db_url, force_vacuum=True)

    total_freed = (
        freed_apks_bytes
        + freed_cards_bytes
        + freed_portraits_bytes
        + freed_live2d_bytes
        + int(db_compact_res.get("freedBytes") or 0)
    )
    return {
        "totalFreedBytes": total_freed,
        "apks": {
            "removedVersions": removed_apk_versions,
            "freedBytes": freed_apks_bytes,
        },
        "cardsAndCovers": {
            "removedFiles": removed_cards_count,
            "freedBytes": freed_cards_bytes,
        },
        "portraitsAndAvatars": {
            "removedFiles": removed_portraits_count,
            "freedBytes": freed_portraits_bytes,
        },
        "live2dBundles": {
            "removedBundles": removed_live2d_count,
            "freedBytes": freed_live2d_bytes,
        },
        "receipts": {
            "removedRows": removed_receipts,
        },
        "database": db_compact_res,
    }
