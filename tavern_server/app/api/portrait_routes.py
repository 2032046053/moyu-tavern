"""动态立绘（循环 WebP / GIF / MP4 / WebM）与真 Live2D Cubism（.moc3 / .model3.json）专用接口。"""

from __future__ import annotations

from pathlib import Path
from typing import List, Optional
from fastapi import APIRouter, Depends, File, HTTPException, Query, UploadFile
from fastapi.responses import HTMLResponse
from pydantic import BaseModel, Field
from ..core.config import get_settings
from ..core.security import get_current_user
from ..models.entities import User
from ..services.portrait_media import (
    infer_portrait_type_from_url,
    render_live2d_player_html,
    resolve_live2d_runtime_urls,
    save_live2d_bundle,
    save_portrait_media_file,
)

router = APIRouter(prefix="/api/portraits", tags=["portraits"])


class ValidateLive2dUrlRequest(BaseModel):
    modelUrl: str = Field(min_length=1, max_length=1024)
    posterUrl: str = Field(default="", max_length=1024)
    scale: float = Field(default=1.0, ge=0.3, le=3.0)
    offsetX: float = Field(default=0.0, ge=-1.0, le=1.0)
    offsetY: float = Field(default=0.0, ge=-1.0, le=1.0)
    interactive: bool = True


def _is_safe_media_url(raw: str) -> bool:
    clean = (raw or "").strip()
    if not clean:
        return False
    lower = clean.lower()
    return (
        lower.startswith("https://")
        or lower.startswith("http://")
        or clean.startswith("/uploads/")
    )


@router.post("/upload")
async def upload_portrait_media(
    file: UploadFile = File(...),
    poster: Optional[UploadFile] = File(default=None),
    _: User = Depends(get_current_user),
):
    """上传静态/动态立绘（支持 WebP、GIF、MP4、WebM、PNG、JPG），自动识别是否循环动态媒体。"""
    data = await file.read()
    poster_data = await poster.read() if poster is not None else None
    upload_dir = Path(get_settings().upload_dir)
    try:
        result = save_portrait_media_file(
            upload_dir=upload_dir,
            data=data,
            filename=file.filename or "portrait.webp",
            poster_data=poster_data if poster_data else None,
            poster_filename=poster.filename if poster is not None else None,
        )
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc
    return result


@router.post("/live2d/upload")
async def upload_live2d_portrait(
    files: Optional[List[UploadFile]] = File(default=None),
    file: Optional[UploadFile] = File(default=None),
    poster: Optional[UploadFile] = File(default=None),
    _: User = Depends(get_current_user),
):
    """上传真 Live2D Cubism（.moc3 / .model3.json）模型包（支持 .zip 整包或散文件多选）。"""
    incoming: list[UploadFile] = []
    if files:
        incoming.extend(files)
    if file is not None:
        incoming.append(file)
    if not incoming:
        raise HTTPException(
            status_code=400,
            detail="请选择 Live2D .zip 模型包或 .moc3 / .model3.json 与贴图文件",
        )

    uploaded_pairs: list[tuple[str, bytes]] = []
    for item in incoming:
        raw = await item.read()
        if raw:
            uploaded_pairs.append((item.filename or "model.moc3", raw))

    poster_data = await poster.read() if poster is not None else None
    upload_dir = Path(get_settings().upload_dir)
    try:
        result = save_live2d_bundle(
            upload_dir=upload_dir,
            uploaded_files=uploaded_pairs,
            poster_data=poster_data if poster_data else None,
            poster_filename=poster.filename if poster is not None else None,
        )
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc
    return result


@router.post("/live2d/validate-url")
def validate_live2d_model_url(
    req: ValidateLive2dUrlRequest,
    _: User = Depends(get_current_user),
):
    """校验并封装外部或站内 Live2D（.model3.json）模型直链。"""
    model_url = req.modelUrl.strip()
    if not _is_safe_media_url(model_url):
        raise HTTPException(
            status_code=400,
            detail="Live2D 模型地址仅支持 http://、https:// 或站内 /uploads/ 路径",
        )
    if infer_portrait_type_from_url(model_url) != "live2d":
        raise HTTPException(
            status_code=400,
            detail="请填写以 .model3.json（或 .moc3）结尾的 Live2D 模型地址",
        )

    poster_url = req.posterUrl.strip()
    if poster_url and not _is_safe_media_url(poster_url):
        raise HTTPException(
            status_code=400,
            detail="封面图地址仅支持 http://、https:// 或站内 /uploads/ 路径",
        )

    warnings: list[str] = []
    if model_url.lower().split("?", 1)[0].endswith(".moc3"):
        warnings.append(
            "直接填写 .moc3 链接缺少 .model3.json 与贴图映射，推荐指向 .model3.json 或上传完整 .zip 包"
        )

    meta = {
        "mediaUrl": model_url,
        "modelJsonUrl": model_url,
        "posterUrl": poster_url,
        "scale": req.scale,
        "offsetX": req.offsetX,
        "offsetY": req.offsetY,
        "interactive": req.interactive,
        "motions": [],
        "expressions": [],
        "warnings": warnings,
    }
    return {
        "portraitType": "live2d",
        "portraitUrl": poster_url or model_url,
        "modelJsonUrl": model_url,
        "posterUrl": poster_url,
        "portraitMeta": meta,
    }


@router.get("/live2d/runtime-status")
def get_live2d_runtime_status():
    """查询服务端 Live2D Cubism 运行时脚本配置（本地托管或 CDN 回退）。"""
    upload_dir = Path(get_settings().upload_dir)
    return resolve_live2d_runtime_urls(upload_dir)


@router.get("/live2d/player", include_in_schema=False)
def serve_live2d_player(
    model: str = Query(default=""),
    scale: float = Query(default=1.0, ge=0.3, le=3.0),
    offsetX: float = Query(default=0.0, ge=-1.0, le=1.0),
    offsetY: float = Query(default=0.0, ge=-1.0, le=1.0),
    interactive: int = Query(default=1),
    poster: str = Query(default=""),
    playerId: str = Query(default=""),
):
    """提供给 Flutter Web (iframe) 与 Android (WebView) 共用的透明背景真 Live2D WebGL 舞台页。"""
    clean_model = model.strip()
    if clean_model and not _is_safe_media_url(clean_model):
        raise HTTPException(status_code=400, detail="非法的 Live2D 模型地址")
    clean_poster = poster.strip()
    if clean_poster and not _is_safe_media_url(clean_poster):
        clean_poster = ""

    runtime = resolve_live2d_runtime_urls(Path(get_settings().upload_dir))
    html = render_live2d_player_html(
        model_url=clean_model,
        runtime=runtime,
        scale=scale,
        offset_x=offsetX,
        offset_y=offsetY,
        interactive=interactive != 0,
        poster_url=clean_poster,
        player_id=playerId.strip()[:64],
    )
    return HTMLResponse(
        content=html,
        headers={
            "Cache-Control": "no-cache, must-revalidate",
        },
    )
