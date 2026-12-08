from contextlib import asynccontextmanager
import mimetypes
from pathlib import Path
import re
from fastapi import Depends, FastAPI
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import FileResponse, HTMLResponse, JSONResponse, Response
from fastapi.staticfiles import StaticFiles
from sqlalchemy.orm import Session
from .api.admin_routes import (
    get_community_contact_dict,
    router as admin_router,
)
from .api.auth_routes import router as auth_router
from .api.android_update_routes import router as android_update_router
from .api.character_routes import router as character_router
from .api.chat_routes import router as chat_router
from .api.portrait_routes import router as portrait_router
from .api.preset_routes import router as preset_router
from .api.wallet_routes import router as wallet_router
from .api.worldbook_routes import router as worldbook_router
from .core.config import get_settings
from .core.database import (
    Base,
    SessionLocal,
    engine,
    get_db,
    run_lightweight_migrations,
)
from .services.seed_data import seed_defaults_if_empty


def _enhance_ios_pwa_html(html: str, icon_ver: str) -> str:
    """为 Flutter Web 首页注入 iOS PWA 桌面全屏体验所需的 meta、apple-touch-icon 与防缩放样式。"""
    html = html.replace("<title>tavern_app</title>", "<title>墨屿酒馆</title>")
    html = html.replace('href="favicon.png"', f'href="/favicon.png?v={icon_ver}"')
    html = html.replace('href="manifest.json"', f'href="/manifest.json?v={icon_ver}"')
    html = html.replace(
        'href="icons/Icon-192.png"',
        f'href="/apple-touch-icon.png?v={icon_ver}"',
    )
    html = html.replace(
        'content="tavern_app"',
        'content="墨屿酒馆"',
    )

    viewport_tag = (
        '<meta name="viewport" content="width=device-width, initial-scale=1.0, '
        'maximum-scale=1.0, user-scalable=no, viewport-fit=cover">'
    )
    if re.search(r'<meta\s+name=["\']viewport["\'][^>]*>', html, flags=re.IGNORECASE):
        html = re.sub(
            r'<meta\s+name=["\']viewport["\'][^>]*>',
            viewport_tag,
            html,
            count=1,
            flags=re.IGNORECASE,
        )
    else:
        html = html.replace("</head>", f"  {viewport_tag}\n</head>", 1)

    inject_tags: list[str] = []
    if 'name="apple-mobile-web-app-capable"' not in html:
        inject_tags.append('<meta name="apple-mobile-web-app-capable" content="yes">')
    if 'name="mobile-web-app-capable"' not in html:
        inject_tags.append('<meta name="mobile-web-app-capable" content="yes">')
    if 'name="apple-mobile-web-app-status-bar-style"' not in html:
        inject_tags.append(
            '<meta name="apple-mobile-web-app-status-bar-style" content="black-translucent">'
        )
    if 'name="apple-mobile-web-app-title"' not in html:
        inject_tags.append('<meta name="apple-mobile-web-app-title" content="墨屿酒馆">')
    if 'name="theme-color"' not in html:
        inject_tags.append('<meta name="theme-color" content="#FB7299">')
    if 'name="format-detection"' not in html:
        inject_tags.append('<meta name="format-detection" content="telephone=no">')
    if "apple-touch-icon.png" not in html:
        inject_tags.append(
            f'<link rel="apple-touch-icon" sizes="180x180" href="/apple-touch-icon.png?v={icon_ver}">'
        )
    if "manifest.json" not in html:
        inject_tags.append(
            f'<link rel="manifest" href="/manifest.json?v={icon_ver}">'
        )

    ios_style = (
        "<style id=\"moyu-ios-pwa-style\">"
        "html,body{overscroll-behavior:none;background-color:#fff6f8;"
        "-webkit-tap-highlight-color:transparent;-webkit-touch-callout:none;}"
        "</style>"
    )
    if 'id="moyu-ios-pwa-style"' not in html:
        inject_tags.append(ios_style)

    if inject_tags and "</head>" in html:
        block = "\n  ".join(inject_tags)
        html = html.replace("</head>", f"  {block}\n</head>", 1)

    return html


async def _recover_wallet_holds():
    import asyncio
    import logging
    from .services.wallet_holds import recover_expired

    def recover():
        with SessionLocal() as db:
            recover_expired(db)
    while True:
        try:
            await asyncio.to_thread(recover)
        except Exception:
            logging.getLogger(__name__).exception("过期钱包预留恢复失败")
        await asyncio.sleep(60)


@asynccontextmanager
async def lifespan(_: FastAPI):
    Base.metadata.create_all(bind=engine)
    run_lightweight_migrations()
    db = SessionLocal()
    try:
        seed_defaults_if_empty(db)
    finally:
        db.close()
    import asyncio
    worker = asyncio.create_task(_recover_wallet_holds())
    try:
        yield
    finally:
        worker.cancel()
        await asyncio.gather(worker, return_exceptions=True)


def create_app() -> FastAPI:
    # 显式注册动态立绘与 Live2D 资源 MIME 类型（兼容 Windows 与 Linux 静态服务）
    mimetypes.add_type("image/webp", ".webp")
    mimetypes.add_type("image/gif", ".gif")
    mimetypes.add_type("video/mp4", ".mp4")
    mimetypes.add_type("video/webm", ".webm")
    mimetypes.add_type("application/octet-stream", ".moc3")
    mimetypes.add_type("application/json", ".json")

    settings = get_settings()
    app = FastAPI(
        title=settings.app_name,
        version=settings.app_version,
        lifespan=lifespan,
    )

    origins = [
        o.strip() for o in settings.cors_origins.split(",") if o.strip()
    ] or ["*"]
    app.add_middleware(
        CORSMiddleware,
        allow_origins=origins,
        allow_credentials=True,
        allow_methods=["*"],
        allow_headers=["*"],
    )

    upload_path = Path(settings.upload_dir)
    upload_path.mkdir(parents=True, exist_ok=True)
    app.mount("/uploads", StaticFiles(directory=str(upload_path)), name="uploads")

    app.include_router(auth_router)
    app.include_router(android_update_router)
    app.include_router(character_router)
    app.include_router(portrait_router)
    app.include_router(worldbook_router)
    app.include_router(chat_router)
    app.include_router(preset_router)
    app.include_router(wallet_router)
    app.include_router(admin_router)

    @app.get("/health", tags=["system"])
    def health_check():
        return {
            "status": "ok",
            "service": settings.app_name,
            "version": settings.app_version,
            "llmConfigured": bool(settings.llm_api_key.strip()),
        }

    @app.get("/api/community/contact", tags=["system"])
    def public_community_contact(db: Session = Depends(get_db)):
        """公开获取站长 QQ 与官方 QQ 群配置（供 APP / 网页端抽屉实时展示）。"""
        return {"contact": get_community_contact_dict(db)}

    # 独立网页版馆长管理后台（/admin）与统一站点图标，必须在 SPA 通配路由之前注册
    admin_ui_dir = Path(__file__).resolve().parent / "admin_ui"
    admin_html = admin_ui_dir / "index.html"
    app_favicon = admin_ui_dir / "favicon.png"
    prince_favicon = admin_ui_dir / "favicon_prince.jpg"

    _icon_no_cache_headers = {
        "Cache-Control": "no-cache, must-revalidate",
    }

    @app.get("/app-icon-prince.jpg", include_in_schema=False)
    def serve_prince_app_icon():
        target = prince_favicon if prince_favicon.is_file() else app_favicon
        media = "image/jpeg" if target.suffix.lower() in (".jpg", ".jpeg") else "image/png"
        return FileResponse(
            str(target),
            media_type=media,
            headers=_icon_no_cache_headers,
        )

    @app.get("/favicon.png", include_in_schema=False)
    @app.get("/favicon.ico", include_in_schema=False)
    @app.get("/admin/favicon.png", include_in_schema=False)
    @app.get("/apple-touch-icon.png", include_in_schema=False)
    @app.get("/apple-touch-icon-precomposed.png", include_in_schema=False)
    @app.get("/apple-touch-icon-180x180.png", include_in_schema=False)
    @app.get("/icons/Icon-192.png", include_in_schema=False)
    @app.get("/icons/Icon-512.png", include_in_schema=False)
    @app.get("/icons/Icon-maskable-192.png", include_in_schema=False)
    @app.get("/icons/Icon-maskable-512.png", include_in_schema=False)
    def serve_app_favicon():
        return FileResponse(
            str(app_favicon),
            media_type="image/png",
            headers=_icon_no_cache_headers,
        )

    @app.get("/manifest.json", include_in_schema=False)
    def serve_pwa_manifest():
        icon_ver = (
            str(int(app_favicon.stat().st_mtime))
            if app_favicon.is_file()
            else settings.app_version
        )
        manifest = {
            "id": "/",
            "name": "墨屿酒馆",
            "short_name": "墨屿酒馆",
            "description": "二次元立绘氛围风 AI 沉浸酒馆 — 支持世界书、角色卡与预设",
            "start_url": "/",
            "scope": "/",
            "display": "standalone",
            "display_override": ["standalone", "minimal-ui"],
            "orientation": "portrait-primary",
            "background_color": "#FFF6F8",
            "theme_color": "#FB7299",
            "prefer_related_applications": False,
            "icons": [
                {
                    "src": f"/icons/Icon-192.png?v={icon_ver}",
                    "sizes": "192x192",
                    "type": "image/png",
                    "purpose": "any",
                },
                {
                    "src": f"/icons/Icon-512.png?v={icon_ver}",
                    "sizes": "512x512",
                    "type": "image/png",
                    "purpose": "any",
                },
                {
                    "src": f"/icons/Icon-maskable-192.png?v={icon_ver}",
                    "sizes": "192x192",
                    "type": "image/png",
                    "purpose": "maskable",
                },
                {
                    "src": f"/icons/Icon-maskable-512.png?v={icon_ver}",
                    "sizes": "512x512",
                    "type": "image/png",
                    "purpose": "maskable",
                },
            ],
        }
        return JSONResponse(
            content=manifest,
            media_type="application/manifest+json; charset=utf-8",
            headers=_icon_no_cache_headers,
        )

    @app.get("/admin", include_in_schema=False)
    @app.get("/admin/", include_in_schema=False)
    def serve_admin_console():
        return FileResponse(str(admin_html))

    # 若存在编译好的 Flutter Web 静态产物，则在根域名直接提供网页版访问！
    web_dist = Path(__file__).resolve().parent.parent / "static_web"
    if (web_dist / "index.html").is_file():
        app.mount(
            "/assets",
            StaticFiles(directory=str(web_dist / "assets")),
            name="web_assets",
        )
        if (web_dist / "canvaskit").is_dir():
            app.mount(
                "/canvaskit",
                StaticFiles(directory=str(web_dist / "canvaskit")),
                name="web_canvaskit",
            )

        def _web_build_version() -> str:
            main_js = web_dist / "main.dart.js"
            if main_js.is_file():
                return str(int(main_js.stat().st_mtime))
            return settings.app_version

        _no_cache_headers = {
            "Cache-Control": "no-cache, no-store, must-revalidate",
            "Pragma": "no-cache",
            "Expires": "0",
        }

        @app.get("/{full_path:path}", include_in_schema=False)
        def serve_spa(full_path: str):
            ver = _web_build_version()
            if full_path == "flutter_bootstrap.js" and (web_dist / "flutter_bootstrap.js").is_file():
                js_text = (web_dist / "flutter_bootstrap.js").read_text(encoding="utf-8")
                js_text = js_text.replace("main.dart.js", f"main.dart.js?v={ver}")
                return Response(
                    content=js_text,
                    media_type="application/javascript; charset=utf-8",
                    headers=_no_cache_headers,
                )

            candidate = (web_dist / full_path).resolve()
            if (
                full_path
                and candidate.is_file()
                and str(candidate).startswith(str(web_dist.resolve()))
            ):
                if full_path in ("main.dart.js", "flutter_service_worker.js", "version.json"):
                    return FileResponse(str(candidate), headers=_no_cache_headers)
                return FileResponse(str(candidate))

            html = (web_dist / "index.html").read_text(encoding="utf-8")
            html = html.replace(
                "flutter_bootstrap.js",
                f"flutter_bootstrap.js?v={ver}",
            )
            icon_ver = (
                str(int(app_favicon.stat().st_mtime))
                if app_favicon.is_file()
                else ver
            )
            html = _enhance_ios_pwa_html(html, icon_ver)
            return HTMLResponse(content=html, headers=_no_cache_headers)

    return app


app = create_app()
