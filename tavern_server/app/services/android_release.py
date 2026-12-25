"""将正式 APK 与版本清单一起发布到本机，通过原子替换切换最新版本。"""

import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import tempfile
import time

from pydantic import BaseModel, ConfigDict, Field


class AndroidReleaseNotes(BaseModel):
    model_config = ConfigDict(extra="ignore")
    title: str = ""
    summary: str = ""
    added: list[str] = Field(default_factory=list)
    optimized: list[str] = Field(default_factory=list)

    def cleaned(self) -> "AndroidReleaseNotes":
        return AndroidReleaseNotes(
            title=self.title.strip(),
            summary=self.summary.strip(),
            added=[item.strip() for item in self.added if isinstance(item, str) and item.strip()],
            optimized=[item.strip() for item in self.optimized if isinstance(item, str) and item.strip()],
        )

    @property
    def is_empty(self) -> bool:
        return not (self.title or self.summary or self.added or self.optimized)


class AndroidRelease(BaseModel):
    model_config = ConfigDict(strict=True, extra="forbid")
    build: int = Field(gt=0)
    size: int = Field(gt=0)
    sha256: str = Field(pattern=r"^[a-f0-9]{64}$")
    notes: AndroidReleaseNotes | None = None

    def apk_path(self, directory: Path) -> Path:
        return directory / str(self.build) / f"{self.sha256}.apk"


def load_release_notes_file(path: Path | None) -> AndroidReleaseNotes | None:
    if path is None or not path.is_file():
        return None
    raw = json.loads(path.read_text(encoding="utf-8"))
    if not isinstance(raw, dict):
        raise ValueError("更新公告 JSON 必须为对象格式")
    notes = AndroidReleaseNotes.model_validate(raw).cleaned()
    return None if notes.is_empty else notes


def read_release(directory: Path, build: int | None = None) -> AndroidRelease:
    manifest = directory / "latest.json" if build is None else directory / str(build) / "release.json"
    release = AndroidRelease.model_validate_json(manifest.read_bytes())
    if build is not None and release.build != build:
        raise ValueError("版本清单与目录不匹配")
    if release.apk_path(directory).stat().st_size != release.size:
        raise ValueError("安装包大小与版本清单不匹配")
    return release


def list_recent_releases(directory: Path, *, limit: int = 10) -> list[AndroidRelease]:
    """按构建号降序返回本机已发布的有效 Android 版本清单（用于客户端查看历史更新日志）。"""
    if not directory.is_dir():
        return []
    cap = max(1, min(30, int(limit)))
    by_build: dict[int, AndroidRelease] = {}
    for entry in directory.iterdir():
        if not (entry.is_dir() and entry.name.isdigit()):
            continue
        build_num = int(entry.name)
        try:
            rel = read_release(directory, build_num)
            by_build[rel.build] = rel
        except Exception:
            continue
    try:
        latest = read_release(directory)
        by_build.setdefault(latest.build, latest)
    except Exception:
        pass
    return [by_build[b] for b in sorted(by_build.keys(), reverse=True)[:cap]]


def _path_size(path: Path) -> int:
    if path.is_file():
        try:
            return path.stat().st_size
        except OSError:
            return 0
    total = 0
    if path.is_dir():
        for item in path.rglob("*"):
            if item.is_file():
                try:
                    total += item.stat().st_size
                except OSError:
                    pass
    return total


def prune_old_releases(
    directory: Path,
    *,
    keep: int = 2,
    stale_temp_seconds: int = 3600,
) -> dict[str, int]:
    """裁剪历史旧版 APK 目录与超时残留临时文件，仅保留最新 keep 个版本，防止服务器磁盘持续膨胀。"""
    if not directory.is_dir():
        return {"removedCount": 0, "freedBytes": 0, "keptCount": 0}

    latest_build = 0
    try:
        if (directory / "latest.json").is_file():
            latest_build = read_release(directory).build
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
                    freed_bytes += _path_size(entry)
                    if entry.is_dir():
                        shutil.rmtree(entry, ignore_errors=True)
                    else:
                        entry.unlink(missing_ok=True)
            except OSError:
                pass

    version_dirs.sort(key=lambda item: item[0], reverse=True)
    keep_n = max(1, int(keep))
    keep_builds = {b for b, _ in version_dirs[:keep_n]}
    if latest_build > 0:
        keep_builds.add(latest_build)

    for build_num, folder in version_dirs:
        if build_num in keep_builds:
            continue
        freed_bytes += _path_size(folder)
        shutil.rmtree(folder, ignore_errors=True)
        removed_count += 1

    return {
        "removedCount": removed_count,
        "freedBytes": freed_bytes,
        "keptCount": len(version_dirs) - removed_count,
    }


def publish_release(
    source: Path,
    build: int,
    directory: Path,
    *,
    keep: int | None = None,
    notes: AndroidReleaseNotes | None = None,
) -> AndroidRelease:
    directory.mkdir(parents=True, exist_ok=True)
    cleaned_notes = notes.cleaned() if notes is not None else None
    if cleaned_notes is not None and cleaned_notes.is_empty:
        cleaned_notes = None
    # 先完整写入独立版本目录，再切换清单。下载中的旧版本文件保持可用。
    with tempfile.TemporaryDirectory(prefix=".publishing-", dir=directory) as staging:
        staging_path = Path(staging)
        staged_apk = staging_path / "package.apk"
        shutil.copyfile(source, staged_apk)
        with staged_apk.open("rb") as stream:
            digest = hashlib.file_digest(stream, "sha256").hexdigest()
        release = AndroidRelease(
            build=build,
            size=staged_apk.stat().st_size,
            sha256=digest,
            notes=cleaned_notes,
        )
        staged_apk.rename(staging_path / f"{digest}.apk")
        payload = release.model_dump_json(exclude_none=True)
        (staging_path / "release.json").write_text(payload, encoding="utf-8")
        staging_path.chmod(0o755)
        for item in staging_path.iterdir():
            item.chmod(0o644)
        destination = directory / str(build)
        if destination.exists():
            existing = read_release(directory, build)
            if (existing.build, existing.size, existing.sha256) != (
                release.build,
                release.size,
                release.sha256,
            ):
                raise ValueError("同一构建号已有不同的安装包")
            if existing.notes != release.notes:
                (destination / "release.json").write_text(payload, encoding="utf-8")
        else:
            # 复制到目标目录的临时文件都在同一文件系统，rename 不会暴露半成品。
            staging_path.rename(destination)
            staging_path.mkdir()
        if (directory / "latest.json").exists() and read_release(directory).build > build:
            raise ValueError("拒绝使用旧构建覆盖最新版本")
        with tempfile.NamedTemporaryFile(dir=directory, prefix=".latest-", delete=False) as stream:
            temporary_manifest = Path(stream.name)
            stream.write(payload.encode("utf-8"))
        try:
            temporary_manifest.chmod(0o644)
            os.replace(temporary_manifest, directory / "latest.json")
        finally:
            temporary_manifest.unlink(missing_ok=True)
    if keep is not None and keep >= 1:
        prune_old_releases(directory, keep=keep)
    return release


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("apk", type=Path)
    parser.add_argument("--build", type=int, required=True)
    parser.add_argument("--directory", type=Path, required=True)
    parser.add_argument("--keep", type=int, default=2, help="自动保留的最新历史 APK 版本数量")
    parser.add_argument("--notes-file", type=Path, default=None, help="可选更新公告 JSON 文件路径")
    args = parser.parse_args()
    release_notes = load_release_notes_file(args.notes_file)
    print(
        publish_release(
            args.apk,
            args.build,
            args.directory,
            keep=args.keep,
            notes=release_notes,
        ).model_dump_json(exclude_none=True)
    )
