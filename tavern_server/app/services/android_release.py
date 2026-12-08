"""将正式 APK 与版本清单一起发布到本机，通过原子替换切换最新版本。"""

import argparse
import hashlib
import os
from pathlib import Path
import shutil
import tempfile

from pydantic import BaseModel, ConfigDict, Field


class AndroidRelease(BaseModel):
    model_config = ConfigDict(strict=True, extra="forbid")
    build: int = Field(gt=0)
    size: int = Field(gt=0)
    sha256: str = Field(pattern=r"^[a-f0-9]{64}$")

    def apk_path(self, directory: Path) -> Path:
        return directory / str(self.build) / f"{self.sha256}.apk"


def read_release(directory: Path, build: int | None = None) -> AndroidRelease:
    manifest = directory / "latest.json" if build is None else directory / str(build) / "release.json"
    release = AndroidRelease.model_validate_json(manifest.read_bytes())
    if build is not None and release.build != build:
        raise ValueError("版本清单与目录不匹配")
    if release.apk_path(directory).stat().st_size != release.size:
        raise ValueError("安装包大小与版本清单不匹配")
    return release


def publish_release(source: Path, build: int, directory: Path) -> AndroidRelease:
    directory.mkdir(parents=True, exist_ok=True)
    # 先完整写入独立版本目录，再切换清单。下载中的旧版本文件保持可用。
    with tempfile.TemporaryDirectory(prefix=".publishing-", dir=directory) as staging:
        staging_path = Path(staging)
        staged_apk = staging_path / "package.apk"
        shutil.copyfile(source, staged_apk)
        with staged_apk.open("rb") as stream:
            digest = hashlib.file_digest(stream, "sha256").hexdigest()
        release = AndroidRelease(build=build, size=staged_apk.stat().st_size, sha256=digest)
        staged_apk.rename(staging_path / f"{digest}.apk")
        payload = release.model_dump_json()
        (staging_path / "release.json").write_text(payload, encoding="utf-8")
        staging_path.chmod(0o755)
        for item in staging_path.iterdir():
            item.chmod(0o644)
        destination = directory / str(build)
        if destination.exists():
            if read_release(directory, build) != release:
                raise ValueError("同一构建号已有不同的安装包")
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
    return release


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("apk", type=Path)
    parser.add_argument("--build", type=int, required=True)
    parser.add_argument("--directory", type=Path, required=True)
    args = parser.parse_args()
    print(publish_release(args.apk, args.build, args.directory).model_dump_json())
