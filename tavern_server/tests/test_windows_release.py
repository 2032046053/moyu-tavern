import hashlib
import json
from pathlib import Path

from fastapi import FastAPI
from fastapi.testclient import TestClient
import pytest

from app.api.android_update_routes import router
from app.core.config import get_settings
from app.services.android_release import AndroidReleaseNotes
from app.services.windows_release import (
    load_windows_release_notes_file,
    prune_old_windows_releases,
    publish_windows_release,
    read_windows_release,
)


@pytest.fixture
def windows_delivery(tmp_path, monkeypatch):
    directory = tmp_path / "windows-releases"
    monkeypatch.setattr(get_settings(), "windows_release_dir", str(directory))
    app = FastAPI()
    app.include_router(router)
    with TestClient(app) as client:
        yield client, directory


def _publish_win(
    directory: Path,
    build: int,
    installer_bytes: bytes,
    portable_bytes: bytes | None = None,
    notes: AndroidReleaseNotes | None = None,
):
    inst_src = directory.parent / f"src-{build}.exe"
    inst_src.write_bytes(installer_bytes)
    port_src = None
    if portable_bytes is not None:
        port_src = directory.parent / f"src-{build}.zip"
        port_src.write_bytes(portable_bytes)
    return publish_windows_release(
        inst_src,
        build=build,
        directory=directory,
        portable_source=port_src,
        keep=2,
        notes=notes,
    )


def test_windows_unpublished_manifest_and_github_fallback(windows_delivery):
    client, _ = windows_delivery

    resp = client.get("/api/app/windows/latest")
    assert resp.status_code == 200
    assert resp.headers["cache-control"] == "no-store"
    data = resp.json()
    assert data["available"] is False
    assert "MoyuTavern-Setup-win64.exe" in data["githubInstallerUrl"]
    assert "MoyuTavern-win64-portable.zip" in data["githubPortableUrl"]

    # 未发布本机资产时，官网直链自动 302 兜底跳转 GitHub Release
    for url, suffix in (
        ("/downloads/MoyuTavern-Setup-win64.exe", "MoyuTavern-Setup-win64.exe"),
        ("/downloads/MoyuTavern-win64-portable.zip", "MoyuTavern-win64-portable.zip"),
    ):
        r = client.get(url, follow_redirects=False)
        assert r.status_code == 302
        assert r.headers["location"].endswith(suffix)
        h = client.head(url, follow_redirects=False)
        assert h.status_code == 302
        assert h.headers["location"].endswith(suffix)


def test_windows_publish_manifest_direct_download_and_range(windows_delivery):
    client, directory = windows_delivery
    exe_content = b"MZ\x90\x00" + bytes(range(256))
    zip_content = b"PK\x03\x04" + b"portable-payload-" * 32
    notes = AndroidReleaseNotes(
        title="Windows 桌面端第二阶段打磨",
        summary="支持全屏剧场、窗口记忆与本地缓存。",
        added=["F11 无边框全屏", "500MB 本地动态立绘缓存"],
        optimized=["桌面端纹理缓存扩容至 160MB"],
    )

    rel = _publish_win(directory, 85, exe_content, zip_content, notes=notes)
    assert rel.installerSha256 == hashlib.sha256(exe_content).hexdigest()
    assert rel.portableSha256 == hashlib.sha256(zip_content).hexdigest()
    assert read_windows_release(directory) == rel

    manifest = client.get("/api/app/windows/latest")
    assert manifest.status_code == 200
    body = manifest.json()
    assert body["available"] is True
    assert body["build"] == 85
    assert body["installerSize"] == len(exe_content)
    assert body["installerSha256"] == rel.installerSha256
    assert body["portableSize"] == len(zip_content)
    assert body["portableSha256"] == rel.portableSha256
    assert body["installerUrl"] == f"/api/app/windows/releases/85/{rel.installerSha256}.exe"
    assert body["notes"]["title"] == "Windows 桌面端第二阶段打磨"

    # 校验安装包官网直链、哈希不可变地址与 Range 断点续传
    for url in (
        "/downloads/MoyuTavern-Setup-win64.exe",
        f"/api/app/windows/releases/85/{rel.installerSha256}.exe",
    ):
        r = client.get(url, follow_redirects=False)
        assert r.status_code == 200
        assert r.content == exe_content
        h = client.head(url, follow_redirects=False)
        assert h.status_code == 200
        assert int(h.headers["content-length"]) == len(exe_content)
        rng = client.get(url, headers={"Range": "bytes=0-31"})
        assert rng.status_code == 206
        assert rng.content == exe_content[:32]
        assert rng.headers.get("accept-ranges") == "bytes"
        assert rng.headers.get("content-range") == f"bytes 0-31/{len(exe_content)}"

        # 模拟断点续传第二段（从偏移 32 续传至末尾，且带 Accept-Encoding: gzip 不应被压缩破坏偏移）
        tail = client.get(
            url,
            headers={"Range": "bytes=32-", "Accept-Encoding": "gzip"},
        )
        assert tail.status_code == 206
        assert tail.headers.get("content-encoding") is None
        assert tail.headers.get("content-range") == f"bytes 32-{len(exe_content) - 1}/{len(exe_content)}"
        assert rng.content + tail.content == exe_content

    # 校验绿色便携包直链下载
    z_resp = client.get("/downloads/MoyuTavern-win64-portable.zip", follow_redirects=False)
    assert z_resp.status_code == 200
    assert z_resp.content == zip_content


def test_windows_prune_keeps_latest_two_builds(windows_delivery):
    client, directory = windows_delivery
    r1 = _publish_win(directory, 81, b"MZ-build-81", b"PK-81")
    r2 = _publish_win(directory, 82, b"MZ-build-82", b"PK-82")
    r3 = _publish_win(directory, 83, b"MZ-build-83", b"PK-83")

    assert not (directory / "81").exists()
    assert (directory / "82").is_dir()
    assert (directory / "83").is_dir()

    # 保留的旧版本仍可通过不可变 URL 访问，已清理的返回 404
    assert client.get(f"/api/app/windows/releases/82/{r2.installerSha256}.exe").status_code == 200
    assert client.get(f"/api/app/windows/releases/83/{r3.installerSha256}.exe").status_code == 200
    assert client.get(f"/api/app/windows/releases/81/{r1.installerSha256}.exe").status_code == 404

    stats = prune_old_windows_releases(directory, keep=2)
    assert stats["keptCount"] == 2
    assert stats["removedCount"] == 0


def test_windows_dedicated_notes_and_silent_auto_notify_flag(windows_delivery):
    client, directory = windows_delivery
    notes_file = directory.parent / "release_notes_windows.json"
    notes_file.write_text(
        json.dumps(
            {
                "notifyAuto": False,
                "title": "仅移动端改动同步构建",
                "summary": "桌面端功能无变化，无需启动弹窗打扰。",
                "added": [],
                "optimized": ["同步最新构建号"],
            },
            ensure_ascii=False,
        ),
        encoding="utf-8",
    )

    notes, notify_auto = load_windows_release_notes_file(notes_file)
    assert notify_auto is False
    assert notes is not None
    assert notes.title == "仅移动端改动同步构建"

    inst_src = directory.parent / "src-88.exe"
    inst_src.write_bytes(b"MZ-build-88")
    rel = publish_windows_release(
        inst_src,
        build=88,
        directory=directory,
        notes=notes,
        notify_auto=notify_auto,
    )
    assert rel.notifyAuto is False

    manifest = client.get("/api/app/windows/latest")
    assert manifest.status_code == 200
    body = manifest.json()
    assert body["notifyAuto"] is False
    assert body["notes"]["title"] == "仅移动端改动同步构建"


def test_windows_changelog_endpoint_returns_recent_builds(windows_delivery):
    client, directory = windows_delivery
    empty = client.get("/api/app/changelog?platform=windows")
    assert empty.status_code == 200
    assert empty.json()["items"] == []

    _publish_win(
        directory,
        90,
        b"MZ-90",
        b"PK-90",
        notes=AndroidReleaseNotes(title="桌面90", added=["新增A"]),
    )
    _publish_win(
        directory,
        91,
        b"MZ-91",
        b"PK-91",
        notes=AndroidReleaseNotes(title="桌面91", optimized=["优化B"]),
    )

    resp = client.get("/api/app/changelog?platform=windows")
    assert resp.status_code == 200
    body = resp.json()
    assert body["platform"] == "windows"
    assert body["latestBuild"] == 91
    assert [it["build"] for it in body["items"]] == [91, 90]
    assert body["items"][0]["isLatest"] is True
    assert body["items"][0]["notes"]["title"] == "桌面91"
    assert body["items"][1]["notes"]["added"] == ["新增A"]
