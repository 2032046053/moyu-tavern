"""将 Windows 客户端安装包与便携压缩包原子发布到本机，支持自动清理旧版本。"""

import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import tempfile
import time

from pydantic import BaseModel, ConfigDict, Field

from .android_release import AndroidReleaseNotes, load_release_notes_file


class WindowsRelease(BaseModel):
    model_config = ConfigDict(strict=True, extra="forbid")
    build: int = Field(gt=0)
    installerSize: int = Field(gt=0)
    installerSha256: str = Field(pattern=r"^[a-f0-9]{64}$")
    portableSize: int = Field(default=0, ge=0)
    portableSha256: str = Field(default="")
    notifyAuto: bool = Field(default=True)
    notes: AndroidReleaseNotes | None = None

    def installer_path(self, directory: Path) -> Path:
        return directory / str(self.build) / f"{self.installerSha256}.exe"

    def portable_path(self, directory: Path) -> Path | None:
        if self.portableSize <= 0 or not self.portableSha256:
            return None
        return directory / str(self.build) / f"{self.portableSha256}.zip"


def read_windows_release(directory: Path, build: int | None = None) -> WindowsRelease:
    manifest = (
        directory / "latest.json"
        if build is None
        else directory / str(build) / "release.json"
    )
    release = WindowsRelease.model_validate_json(manifest.read_bytes())
    if build is not None and release.build != build:
        raise ValueError("Windows 版本清单与目录不匹配")
    if release.installer_path(directory).stat().st_size != release.installerSize:
        raise ValueError("Windows 安装包大小与版本清单不匹配")
    portable = release.portable_path(directory)
    if portable is not None and (
        not portable.is_file() or portable.stat().st_size != release.portableSize
    ):
        raise ValueError("Windows 便携包大小与版本清单不匹配")
    return release


def list_recent_windows_releases(directory: Path, *, limit: int = 10) -> list[WindowsRelease]:
    """按构建号降序返回本机已发布的有效 Windows 版本清单（用于桌面端与下载中心查看更新日志）。"""
    if not directory.is_dir():
        return []
    cap = max(1, min(30, int(limit)))
    by_build: dict[int, WindowsRelease] = {}
    for entry in directory.iterdir():
        if not (entry.is_dir() and entry.name.isdigit()):
            continue
        build_num = int(entry.name)
        try:
            rel = read_windows_release(directory, build_num)
            by_build[rel.build] = rel
        except Exception:
            continue
    try:
        latest = read_windows_release(directory)
        by_build.setdefault(latest.build, latest)
    except Exception:
        pass
    return [by_build[b] for b in sorted(by_build.keys(), reverse=True)[:cap]]


def _sha256_file(path: Path) -> tuple[int, str]:
    h = hashlib.sha256()
    size = 0
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            size += len(chunk)
            h.update(chunk)
    return size, h.hexdigest()


def prune_old_windows_releases(
    directory: Path,
    *,
    keep: int = 2,
    stale_temp_seconds: int = 3600,
) -> dict[str, int]:
    if not directory.is_dir():
        return {"removedCount": 0, "freedBytes": 0, "keptCount": 0}

    latest_build = 0
    try:
        if (directory / "latest.json").is_file():
            latest_build = read_windows_release(directory).build
    except Exception:
        latest_build = 0

    version_dirs: list[tuple[int, Path]] = []
    removed_count = 0
    freed_bytes = 0
    now = time.time()

    for entry in directory.iterdir():
        if entry.is_dir() and entry.name.isdigit():
            version_dirs.append((int(entry.name), entry))
        elif entry.name.startswith(("incoming-", ".publishing-", ".latest-")):
            try:
                if now - entry.stat().st_mtime >= stale_temp_seconds:
                    if entry.is_dir():
                        shutil.rmtree(entry, ignore_errors=True)
                    else:
                        freed_bytes += entry.stat().st_size
                        entry.unlink(missing_ok=True)
            except OSError:
                pass

    version_dirs.sort(key=lambda item: item[0], reverse=True)
    keep_n = max(1, int(keep))
    kept = 0
    for build_num, path in version_dirs:
        if build_num == latest_build or kept < keep_n:
            kept += 1
            continue
        try:
            for item in path.rglob("*"):
                if item.is_file():
                    freed_bytes += item.stat().st_size
            shutil.rmtree(path, ignore_errors=True)
            removed_count += 1
        except OSError:
            pass

    return {
        "removedCount": removed_count,
        "freedBytes": freed_bytes,
        "keptCount": kept,
    }


def load_windows_release_notes_file(
    path: Path | None,
) -> tuple[AndroidReleaseNotes | None, bool]:
    """读取 Windows 专属更新公告 JSON，返回 (结构化公告, 是否自动向桌面端弹窗提醒)。"""
    if path is None or not path.is_file():
        return None, True
    raw = json.loads(path.read_text(encoding="utf-8"))
    if not isinstance(raw, dict):
        raise ValueError("Windows 更新公告 JSON 必须为对象格式")
    notify_auto = raw.get("notifyAuto", True)
    if not isinstance(notify_auto, bool):
        notify_auto = True
    notes = load_release_notes_file(path)
    return notes, notify_auto


def publish_windows_release(
    installer_source: Path,
    *,
    build: int,
    directory: Path,
    portable_source: Path | None = None,
    keep: int = 2,
    notes: AndroidReleaseNotes | None = None,
    notify_auto: bool = True,
) -> WindowsRelease:
    if build <= 0:
        raise ValueError("build 必须为正整数")
    if not installer_source.is_file():
        raise ValueError("Windows 安装包不存在")

    directory.mkdir(parents=True, exist_ok=True)
    inst_size, inst_hash = _sha256_file(installer_source)
    if inst_size <= 0:
        raise ValueError("Windows 安装包为空")

    port_size = 0
    port_hash = ""
    if portable_source is not None and portable_source.is_file():
        port_size, port_hash = _sha256_file(portable_source)

    release = WindowsRelease(
        build=build,
        installerSize=inst_size,
        installerSha256=inst_hash,
        portableSize=port_size,
        portableSha256=port_hash,
        notifyAuto=notify_auto,
        notes=notes,
    )

    stage_dir = Path(tempfile.mkdtemp(prefix=f".publishing-{build}-", dir=directory))
    try:
        shutil.copy2(installer_source, stage_dir / f"{inst_hash}.exe")
        if portable_source is not None and portable_source.is_file() and port_hash:
            shutil.copy2(portable_source, stage_dir / f"{port_hash}.zip")
        payload = json.dumps(
            release.model_dump(exclude_none=True),
            ensure_ascii=False,
            indent=2,
        )
        (stage_dir / "release.json").write_text(payload, encoding="utf-8")

        target_dir = directory / str(build)
        if target_dir.exists():
            shutil.rmtree(target_dir)
        os.replace(stage_dir, target_dir)

        tmp_latest = directory / f".latest-{build}-{os.getpid()}.json"
        tmp_latest.write_text(payload, encoding="utf-8")
        os.replace(tmp_latest, directory / "latest.json")
    finally:
        if stage_dir.exists():
            shutil.rmtree(stage_dir, ignore_errors=True)

    prune_old_windows_releases(directory, keep=keep)
    return release


def main() -> None:
    parser = argparse.ArgumentParser(description="原子发布 Windows 客户端版本")
    parser.add_argument("installer", type=Path, help="MoyuTavern-Setup-win64.exe 路径")
    parser.add_argument("--portable", type=Path, default=None, help="便携版 ZIP 路径")
    parser.add_argument("--build", type=int, required=True, help="构建号")
    parser.add_argument("--directory", type=Path, required=True, help="发布目录")
    parser.add_argument("--keep", type=int, default=2, help="保留最近版本数量")
    parser.add_argument("--notes-file", type=Path, default=None, help="Windows 专属更新公告 JSON 文件")
    parser.add_argument(
        "--no-auto-notify",
        action="store_true",
        help="禁止桌面端启动自动弹窗提醒（仅允许设置页手动检查）",
    )
    args = parser.parse_args()

    notes, file_notify_auto = load_windows_release_notes_file(args.notes_file)
    notify_auto = False if args.no_auto_notify else file_notify_auto
    rel = publish_windows_release(
        args.installer,
        build=args.build,
        directory=args.directory,
        portable_source=args.portable,
        keep=args.keep,
        notes=notes,
        notify_auto=notify_auto,
    )
    print(json.dumps(rel.model_dump(exclude_none=True), ensure_ascii=False))


if __name__ == "__main__":
    main()
