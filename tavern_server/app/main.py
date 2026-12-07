from contextlib import asynccontextmanager
from pathlib import Path
from fastapi import FastAPI
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import FileResponse, HTMLResponse, Response
from fastapi.staticfiles import StaticFiles
from .api.admin_routes import router as admin_router
from .api.auth_routes import router as auth_router
from .api.character_routes import router as character_router
from .api.chat_routes import router as chat_router
from .api.preset_routes import router as preset_router
from .api.wallet_routes import router as wallet_router
from .api.worldbook_routes import router as worldbook_router
from .core.config import get_settings
from .core.database import Base, SessionLocal, engine, run_lightweight_migrations
from .services.seed_data import seed_defaults_if_empty


@asynccontextmanager
async def lifespan(_: FastAPI):
    Base.metadata.create_all(bind=engine)
    run_lightweight_migrations()
    db = SessionLocal()
    try:
        seed_defaults_if_empty(db)
    finally:
        db.close()
    yield


def create_app() -> FastAPI:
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
    app.include_router(character_router)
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

    # 独立网页版馆长管理后台（/admin）与统一站点图标，必须在 SPA 通配路由之前注册
    admin_ui_dir = Path(__file__).resolve().parent / "admin_ui"
    admin_html = admin_ui_dir / "index.html"
    app_favicon = admin_ui_dir / "favicon.png"

    _icon_no_cache_headers = {
        "Cache-Control": "no-cache, must-revalidate",
    }

    @app.get("/favicon.png", include_in_schema=False)
    @app.get("/favicon.ico", include_in_schema=False)
    @app.get("/admin/favicon.png", include_in_schema=False)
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
            html = html.replace(
                'href="favicon.png"',
                f'href="favicon.png?v={icon_ver}"',
            )
            html = html.replace(
                "<title>tavern_app</title>",
                "<title>墨屿酒馆</title>",
            )
            return HTMLResponse(content=html, headers=_no_cache_headers)

    return app


app = create_app()
