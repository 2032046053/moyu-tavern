import hashlib
from pathlib import Path

from fastapi import FastAPI
from fastapi.testclient import TestClient
import pytest

from app.api.android_update_routes import router
from app.core.config import get_settings
from app.services import android_release
from app.services.android_release import publish_release, read_release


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
    assert manifest.json() == release.model_dump()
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
    assert client.get("/api/app/android/latest").json() == latest.model_dump()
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
