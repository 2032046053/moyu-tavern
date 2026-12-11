from __future__ import annotations

import asyncio
from dataclasses import dataclass
import os
from pathlib import Path
from fastapi import APIRouter, HTTPException
from fastapi.responses import FileResponse
import httpx
from ..core.config import get_settings

router = APIRouter(prefix="/api/fonts", tags=["fonts"])


@dataclass(frozen=True)
class OfficialFontSpec:
    font_id: str
    label: str
    ext: str
    media_type: str
    upstream_urls: tuple[str, ...]


# 官方精选正版开源字体白名单（OFL 协议，按需首次拉取并持久化缓存至服务端，
# 避免膨胀 Git 仓库与客户端安装包体积，同时保证国内三端零墙直连与 30 天强缓存）
OFFICIAL_FONTS: dict[str, OfficialFontSpec] = {
    "lxgw_wenkai": OfficialFontSpec(
        font_id="lxgw_wenkai",
        label="霞鹜文楷",
        ext=".ttf",
        media_type="font/ttf",
        upstream_urls=(
            "https://cdn.jsdelivr.net/gh/lxgw/LxgwWenKai-Lite@main/fonts/TTF/LXGWWenKaiLite-Regular.ttf",
            "https://raw.githubusercontent.com/lxgw/LxgwWenKai-Lite/main/fonts/TTF/LXGWWenKaiLite-Regular.ttf",
        ),
    ),
    "zcool_xiaowei": OfficialFontSpec(
        font_id="zcool_xiaowei",
        label="站酷小薇",
        ext=".ttf",
        media_type="font/ttf",
        upstream_urls=(
            "https://cdn.jsdelivr.net/gh/google/fonts@main/ofl/zcoolxiaowei/ZCOOLXiaoWei-Regular.ttf",
            "https://raw.githubusercontent.com/google/fonts/main/ofl/zcoolxiaowei/ZCOOLXiaoWei-Regular.ttf",
        ),
    ),
    "noto_serif_sc": OfficialFontSpec(
        font_id="noto_serif_sc",
        label="思源宋体",
        ext=".otf",
        media_type="font/otf",
        upstream_urls=(
            "https://raw.githubusercontent.com/notofonts/noto-cjk/main/Serif/OTF/SimplifiedChinese/NotoSerifCJKsc-Regular.otf",
            "https://raw.githubusercontent.com/google/fonts/main/ofl/notoserifsc/NotoSerifSC%5Bwght%5D.ttf",
        ),
    ),
    "zcool_qingke": OfficialFontSpec(
        font_id="zcool_qingke",
        label="站酷黄油",
        ext=".ttf",
        media_type="font/ttf",
        upstream_urls=(
            "https://cdn.jsdelivr.net/gh/google/fonts@main/ofl/zcoolqingkehuangyou/ZCOOLQingKeHuangYou-Regular.ttf",
            "https://raw.githubusercontent.com/google/fonts/main/ofl/zcoolqingkehuangyou/ZCOOLQingKeHuangYou-Regular.ttf",
        ),
    ),
    "zcool_kuaile": OfficialFontSpec(
        font_id="zcool_kuaile",
        label="站酷快乐",
        ext=".ttf",
        media_type="font/ttf",
        upstream_urls=(
            "https://cdn.jsdelivr.net/gh/google/fonts@main/ofl/zcoolkuaile/ZCOOLKuaiLe-Regular.ttf",
            "https://raw.githubusercontent.com/google/fonts/main/ofl/zcoolkuaile/ZCOOLKuaiLe-Regular.ttf",
        ),
    ),
    "ma_shan_zheng": OfficialFontSpec(
        font_id="ma_shan_zheng",
        label="水墨行楷",
        ext=".ttf",
        media_type="font/ttf",
        upstream_urls=(
            "https://cdn.jsdelivr.net/gh/google/fonts@main/ofl/mashanzheng/MaShanZheng-Regular.ttf",
            "https://raw.githubusercontent.com/google/fonts/main/ofl/mashanzheng/MaShanZheng-Regular.ttf",
        ),
    ),
    "long_cang": OfficialFontSpec(
        font_id="long_cang",
        label="龙藏手写",
        ext=".ttf",
        media_type="font/ttf",
        upstream_urls=(
            "https://cdn.jsdelivr.net/gh/google/fonts@main/ofl/longcang/LongCang-Regular.ttf",
            "https://raw.githubusercontent.com/google/fonts/main/ofl/longcang/LongCang-Regular.ttf",
        ),
    ),
    "zhi_mang_xing": OfficialFontSpec(
        font_id="zhi_mang_xing",
        label="芝芒行书",
        ext=".ttf",
        media_type="font/ttf",
        upstream_urls=(
            "https://cdn.jsdelivr.net/gh/google/fonts@main/ofl/zhimangxing/ZhiMangXing-Regular.ttf",
            "https://raw.githubusercontent.com/google/fonts/main/ofl/zhimangxing/ZhiMangXing-Regular.ttf",
        ),
    ),
    "jetbrains_mono": OfficialFontSpec(
        font_id="jetbrains_mono",
        label="赛博等宽",
        ext=".ttf",
        media_type="font/ttf",
        upstream_urls=(
            "https://raw.githubusercontent.com/google/fonts/main/ofl/jetbrainsmono/JetBrainsMono%5Bwght%5D.ttf",
            "https://cdn.jsdelivr.net/gh/google/fonts@main/ofl/jetbrainsmono/JetBrainsMono%5Bwght%5D.ttf",
        ),
    ),
}

_download_locks: dict[str, asyncio.Lock] = {}


def _get_font_cache_dir() -> Path:
    cache_dir = Path(get_settings().font_cache_dir)
    cache_dir.mkdir(parents=True, exist_ok=True)
    return cache_dir


def _cached_font_path(spec: OfficialFontSpec) -> Path:
    return _get_font_cache_dir() / f"{spec.font_id}{spec.ext}"


async def _fetch_font_bytes(spec: OfficialFontSpec) -> bytes:
    last_error: Exception | None = None
    timeout = httpx.Timeout(connect=12.0, read=60.0, write=15.0, pool=12.0)
    async with httpx.AsyncClient(follow_redirects=True, timeout=timeout) as client:
        for url in spec.upstream_urls:
            try:
                resp = await client.get(
                    url,
                    headers={"User-Agent": "MoyuTavernFontProxy/1.0"},
                )
                if resp.status_code == 200 and len(resp.content) > 16 * 1024:
                    return resp.content
                last_error = RuntimeError(
                    f"HTTP {resp.status_code} ({len(resp.content)} bytes)"
                )
            except Exception as exc:
                last_error = exc
    raise HTTPException(
        status_code=502,
        detail=f"字体「{spec.label}」暂时拉取失败，请稍后重试（{last_error}）",
    )


async def _ensure_font_cached(spec: OfficialFontSpec) -> Path:
    target = _cached_font_path(spec)
    if target.is_file() and target.stat().st_size > 16 * 1024:
        return target

    lock = _download_locks.setdefault(spec.font_id, asyncio.Lock())
    async with lock:
        if target.is_file() and target.stat().st_size > 16 * 1024:
            return target
        data = await _fetch_font_bytes(spec)
        tmp = target.with_suffix(target.suffix + ".tmp")
        tmp.write_bytes(data)
        os.replace(tmp, target)
        return target


@router.get("")
def list_official_fonts():
    """返回官方支持的云端字体清单与本地缓存状态。"""
    items = []
    for spec in OFFICIAL_FONTS.values():
        path = _cached_font_path(spec)
        cached = path.is_file() and path.stat().st_size > 16 * 1024
        items.append(
            {
                "id": spec.font_id,
                "label": spec.label,
                "url": f"/api/fonts/{spec.font_id}",
                "cached": cached,
                "sizeBytes": path.stat().st_size if cached else 0,
            }
        )
    return {"fonts": items}


@router.get("/{font_id}")
async def get_official_font(font_id: str):
    """按需拉取并强缓存官方开源字体，供 Windows / Android / Web 三端零墙直连加载。"""
    clean_id = (font_id or "").strip().lower()
    spec = OFFICIAL_FONTS.get(clean_id)
    if spec is None:
        raise HTTPException(status_code=404, detail="未找到指定的官方字体")

    cached_path = await _ensure_font_cached(spec)
    return FileResponse(
        path=cached_path,
        media_type=spec.media_type,
        filename=f"{spec.font_id}{spec.ext}",
        headers={
            "Cache-Control": "public, max-age=2592000, immutable",
            "Access-Control-Allow-Origin": "*",
        },
    )
