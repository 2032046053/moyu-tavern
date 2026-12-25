from pathlib import Path

from fastapi import APIRouter, HTTPException, Path as PathParameter, Query
from fastapi.responses import FileResponse, JSONResponse, RedirectResponse
from pydantic import ValidationError

from ..core.config import get_settings
from ..services.android_release import list_recent_releases, read_release
from ..services.windows_release import list_recent_windows_releases, read_windows_release

router = APIRouter(tags=["android-update"])

GITHUB_WIN_SETUP_FALLBACK = (
    "https://github.com/2032046053/moyu-tavern/releases/download/latest/"
    "MoyuTavern-Setup-win64.exe"
)
GITHUB_WIN_PORTABLE_FALLBACK = (
    "https://github.com/2032046053/moyu-tavern/releases/download/latest/"
    "MoyuTavern-win64-portable.zip"
)


def _release(build: int | None = None):
    directory = Path(get_settings().android_release_dir)
    try:
        return directory, read_release(directory, build)
    except (OSError, ValueError, ValidationError):
        raise HTTPException(
            status_code=503 if build is None else 404,
            detail="安装包暂未就绪，请稍后重试。",
            headers={"Cache-Control": "no-store"},
        ) from None


def _windows_release(build: int | None = None):
    directory = Path(get_settings().windows_release_dir)
    try:
        return directory, read_windows_release(directory, build)
    except (OSError, ValueError, ValidationError):
        return None, None


@router.get("/api/app/android/latest")
def latest_android_release():
    _, release = _release()
    return JSONResponse(
        release.model_dump(exclude_none=True),
        headers={"Cache-Control": "no-store"},
    )


@router.api_route("/downloads/moyu-tavern-latest.apk", methods=["GET", "HEAD"])
def latest_android_apk():
    directory, release = _release()
    return FileResponse(
        release.apk_path(directory),
        media_type="application/vnd.android.package-archive",
        filename="moyu-tavern-latest.apk",
        headers={"Cache-Control": "no-store"},
    )


@router.api_route("/api/app/android/releases/{build}/{digest}.apk", methods=["GET", "HEAD"])
def versioned_android_apk(
    build: int = PathParameter(gt=0),
    digest: str = PathParameter(pattern=r"^[a-f0-9]{64}$"),
):
    directory, release = _release(build)
    if release.sha256 != digest:
        raise HTTPException(status_code=404, detail="安装包不存在")
    return FileResponse(
        release.apk_path(directory),
        media_type="application/vnd.android.package-archive",
        filename="moyu-tavern-latest.apk",
        headers={"Cache-Control": "public, max-age=31536000, immutable"},
    )


@router.get("/api/app/windows/latest")
def latest_windows_release():
    _, release = _windows_release()
    if release is None:
        return JSONResponse(
            {
                "available": False,
                "installerUrl": "/downloads/MoyuTavern-Setup-win64.exe",
                "portableUrl": "/downloads/MoyuTavern-win64-portable.zip",
                "githubInstallerUrl": GITHUB_WIN_SETUP_FALLBACK,
                "githubPortableUrl": GITHUB_WIN_PORTABLE_FALLBACK,
            },
            headers={"Cache-Control": "no-store"},
        )
    data = release.model_dump(exclude_none=True)
    data.update(
        {
            "available": True,
            "installerUrl": f"/api/app/windows/releases/{release.build}/{release.installerSha256}.exe",
            "directInstallerUrl": "/downloads/MoyuTavern-Setup-win64.exe",
            "portableUrl": "/downloads/MoyuTavern-win64-portable.zip",
            "githubInstallerUrl": GITHUB_WIN_SETUP_FALLBACK,
            "githubPortableUrl": GITHUB_WIN_PORTABLE_FALLBACK,
        }
    )
    return JSONResponse(data, headers={"Cache-Control": "no-store"})


@router.api_route("/downloads/MoyuTavern-Setup-win64.exe", methods=["GET", "HEAD"])
def latest_windows_installer():
    directory, release = _windows_release()
    if directory is None or release is None:
        return RedirectResponse(url=GITHUB_WIN_SETUP_FALLBACK, status_code=302)
    return FileResponse(
        release.installer_path(directory),
        media_type="application/vnd.microsoft.portable-executable",
        filename="MoyuTavern-Setup-win64.exe",
        headers={"Cache-Control": "no-store"},
    )


@router.api_route("/downloads/MoyuTavern-win64-portable.zip", methods=["GET", "HEAD"])
def latest_windows_portable():
    directory, release = _windows_release()
    if directory is None or release is None:
        return RedirectResponse(url=GITHUB_WIN_PORTABLE_FALLBACK, status_code=302)
    p = release.portable_path(directory)
    if p is None or not p.is_file():
        return RedirectResponse(url=GITHUB_WIN_PORTABLE_FALLBACK, status_code=302)
    return FileResponse(
        p,
        media_type="application/zip",
        filename="MoyuTavern-win64-portable.zip",
        headers={"Cache-Control": "no-store"},
    )


@router.api_route(
    "/api/app/windows/releases/{build}/{digest}.exe",
    methods=["GET", "HEAD"],
)
def versioned_windows_installer(
    build: int = PathParameter(gt=0),
    digest: str = PathParameter(pattern=r"^[a-f0-9]{64}$"),
):
    directory, release = _windows_release(build)
    if directory is None or release is None or release.installerSha256 != digest:
        raise HTTPException(status_code=404, detail="Windows 安装包不存在")
    return FileResponse(
        release.installer_path(directory),
        media_type="application/vnd.microsoft.portable-executable",
        filename="MoyuTavern-Setup-win64.exe",
        headers={"Cache-Control": "public, max-age=31536000, immutable"},
    )


@router.get("/api/app/changelog")
def app_release_changelog(
    platform: str = Query(default="android", pattern=r"^(android|windows)$"),
    limit: int = Query(default=10, ge=1, le=20),
):
    """返回指定平台近期正式发布版本的更新公告清单，供客户端设置页与下载中心随时回看。"""
    settings = get_settings()
    if platform == "windows":
        releases = list_recent_windows_releases(
            Path(settings.windows_release_dir),
            limit=limit,
        )
        latest_build = releases[0].build if releases else 0
        items = [
            {
                "build": rel.build,
                "size": rel.installerSize,
                "sha256": rel.installerSha256,
                "portableSize": rel.portableSize,
                "notifyAuto": rel.notifyAuto,
                "isLatest": idx == 0,
                **({"notes": rel.notes.model_dump(exclude_none=True)} if rel.notes is not None else {}),
            }
            for idx, rel in enumerate(releases)
        ]
    else:
        releases = list_recent_releases(
            Path(settings.android_release_dir),
            limit=limit,
        )
        latest_build = releases[0].build if releases else 0
        items = [
            {
                "build": rel.build,
                "size": rel.size,
                "sha256": rel.sha256,
                "isLatest": idx == 0,
                **({"notes": rel.notes.model_dump(exclude_none=True)} if rel.notes is not None else {}),
            }
            for idx, rel in enumerate(releases)
        ]

    return JSONResponse(
        {
            "platform": platform,
            "latestBuild": latest_build,
            "items": items,
        },
        headers={"Cache-Control": "no-store"},
    )
