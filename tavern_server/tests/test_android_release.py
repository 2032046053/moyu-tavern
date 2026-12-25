import hashlib
from pathlib import Path

from fastapi import FastAPI
from fastapi.testclient import TestClient
import pytest

from app.api.android_update_routes import router
from app.core.config import get_settings
from app.services import android_release
from app.services.android_release import (
    AndroidReleaseNotes,
    load_release_notes_file,
    publish_release,
    read_release,
)


@pytest.fixture
def delivery(tmp_path, monkeypatch):
    directory = tmp_path / "releases"
    monkeypatch.setattr(get_settings(), "android_release_dir", str(directory))
    app = FastAPI()
    app.include_router(router)
    with TestClient(app) as client:
        yield client, directory


def _publish(directory: Path, build: int, content: bytes):
    source = directory.parent / "source.apk"
    source.write_bytes(content)
    return publish_release(source, build, directory)


def test_unpublished_returns_retryable_status(delivery):
    client, _ = delivery
    for url in ("/api/app/android/latest", "/downloads/moyu-tavern-latest.apk"):
        response = client.get(url)
        assert response.status_code == 503
        assert response.headers["cache-control"] == "no-store"


def test_manifest_download_head_and_range(delivery):
    client, directory = delivery
    content = b"PK\x03\x04" + bytes(range(256))
    release = _publish(directory, 43, content)
    assert release.sha256 == hashlib.sha256(content).hexdigest()
    manifest = client.get("/api/app/android/latest")
    assert manifest.json() == release.model_dump(exclude_none=True)
    assert manifest.headers["cache-control"] == "no-store"
    urls = ["/downloads/moyu-tavern-latest.apk",
            f"/api/app/android/releases/43/{release.sha256}.apk"]
    for url in urls:
        response = client.get(url, follow_redirects=False)
        assert response.status_code == 200
        assert response.content == content
        assert "location" not in response.headers
        assert response.headers["content-type"] == "application/vnd.android.package-archive"
        response = client.head(url)
        assert response.status_code == 200
        assert int(response.headers["content-length"]) == len(content)
        assert response.content == b""
        response = client.get(url, headers={"Range": "bytes=4-15"})
        assert response.status_code == 206
        assert response.content == content[4:16]
        assert response.headers["content-range"] == f"bytes 4-15/{len(content)}"


def test_new_release_keeps_previous_download_available(delivery):
    client, directory = delivery
    old = _publish(directory, 43, b"old apk")
    latest = _publish(directory, 44, b"new apk")
    assert client.get("/api/app/android/latest").json() == latest.model_dump(exclude_none=True)
    assert client.get(f"/api/app/android/releases/43/{old.sha256}.apk").content == b"old apk"
    assert client.get("/downloads/moyu-tavern-latest.apk").content == b"new apk"
    assert client.get(f"/api/app/android/releases/44/{old.sha256}.apk").status_code == 404


def test_failed_publish_keeps_old_manifest_and_retry_succeeds(delivery, monkeypatch):
    _, directory = delivery
    old = _publish(directory, 43, b"old apk")
    replace = android_release.os.replace

    def fail_replace(*args):
        raise OSError("模拟发布中断")

    monkeypatch.setattr(android_release.os, "replace", fail_replace)
    with pytest.raises(OSError):
        _publish(directory, 44, b"new apk")
    assert read_release(directory) == old
    assert not list(directory.glob(".latest-*"))
    assert not list(directory.glob(".publishing-*"))
    monkeypatch.setattr(android_release.os, "replace", replace)
    latest = _publish(directory, 44, b"new apk")
    assert read_release(directory) == latest


def test_conflicting_build_and_rollback_rejected(delivery):
    _, directory = delivery
    latest = _publish(directory, 44, b"new apk")
    assert _publish(directory, 44, b"new apk") == latest
    with pytest.raises(ValueError):
        _publish(directory, 44, b"different apk")
    with pytest.raises(ValueError):
        _publish(directory, 43, b"old apk")
    assert read_release(directory) == latest


def test_missing_or_truncated_apk_is_not_advertised(delivery):
    client, directory = delivery
    release = _publish(directory, 43, b"full apk")
    release.apk_path(directory).write_bytes(b"partial")
    assert client.get("/api/app/android/latest").status_code == 503
    release.apk_path(directory).unlink()
    assert client.get("/downloads/moyu-tavern-latest.apk").status_code == 503


def test_invalid_paths_and_corrupt_manifest(delivery):
    client, directory = delivery
    _publish(directory, 43, b"full apk")
    assert client.get("/api/app/android/releases/0/invalid.apk").status_code == 422
    (directory / "latest.json").write_text("{}", encoding="utf-8")
    assert client.get("/api/app/android/latest").status_code == 503


def test_publish_release_with_structured_announcement(delivery, tmp_path):
    client, directory = delivery
    notes_file = tmp_path / "release_notes.json"
    notes_file.write_text(
        '{"title":"手机端大升级","summary":"后台无打扰下载更新","added":["新增后台通知栏下载进度与网速",""],"optimized":["修复更新弹窗卡住界面问题"]}',
        encoding="utf-8",
    )
    loaded = load_release_notes_file(notes_file)
    assert isinstance(loaded, AndroidReleaseNotes)
    assert loaded.added == ["新增后台通知栏下载进度与网速"]
    assert loaded.optimized == ["修复更新弹窗卡住界面问题"]

    source = directory.parent / "source_with_notes.apk"
    source.write_bytes(b"PK\x03\x04android-apk-bytes")
    published = publish_release(source, 70, directory, notes=loaded)
    assert published.notes == loaded

    resp = client.get("/api/app/android/latest")
    assert resp.status_code == 200
    data = resp.json()
    assert data["build"] == 70
    assert data["notes"]["title"] == "手机端大升级"
    assert data["notes"]["added"] == ["新增后台通知栏下载进度与网速"]
    assert data["notes"]["optimized"] == ["修复更新弹窗卡住界面问题"]

    # 同时验证仓库内置的 tavern_app/release_notes.json 结构合法可读
    repo_notes = Path(__file__).resolve().parents[2] / "tavern_app" / "release_notes.json"
    repo_loaded = load_release_notes_file(repo_notes)
    assert repo_loaded is not None
    assert len(repo_loaded.added) >= 1
    assert len(repo_loaded.optimized) >= 1


def test_android_changelog_lists_recent_builds_descending(delivery):
    client, directory = delivery
    empty = client.get("/api/app/changelog?platform=android")
    assert empty.status_code == 200
    assert empty.json() == {"platform": "android", "latestBuild": 0, "items": []}

    s1 = directory.parent / "apk_71.apk"
    s1.write_bytes(b"PK\x03\x04-71")
    publish_release(
        s1,
        71,
        directory,
        notes=AndroidReleaseNotes(title="第71版", summary="修复A", added=["功能A"]),
    )
    s2 = directory.parent / "apk_72.apk"
    s2.write_bytes(b"PK\x03\x04-72")
    publish_release(
        s2,
        72,
        directory,
        notes=AndroidReleaseNotes(title="第72版", summary="修复B", optimized=["优化B"]),
    )

    resp = client.get("/api/app/changelog?platform=android&limit=5")
    assert resp.status_code == 200
    assert resp.headers["cache-control"] == "no-store"
    body = resp.json()
    assert body["platform"] == "android"
    assert body["latestBuild"] == 72
    assert [item["build"] for item in body["items"]] == [72, 71]
    assert body["items"][0]["isLatest"] is True
    assert body["items"][0]["notes"]["title"] == "第72版"
    assert body["items"][1]["isLatest"] is False
    assert body["items"][1]["notes"]["added"] == ["功能A"]

    assert client.get("/api/app/changelog?platform=ios").status_code == 422
