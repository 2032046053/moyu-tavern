from pathlib import Path

from fastapi import APIRouter, HTTPException, Path as PathParameter
from fastapi.responses import FileResponse, JSONResponse
from pydantic import ValidationError

from ..core.config import get_settings
from ..services.android_release import read_release

router = APIRouter(tags=["android-update"])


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
