from contextlib import asynccontextmanager
import gzip
import mimetypes
from pathlib import Path
import re
from fastapi import Depends, FastAPI, HTTPException, Query
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import FileResponse, HTMLResponse, JSONResponse, Response
from fastapi.staticfiles import StaticFiles
from sqlalchemy.orm import Session
from starlette.datastructures import MutableHeaders
from starlette.types import ASGIApp, Message, Receive, Scope, Send
from .api.admin_routes import (
    get_community_contact_dict,
    router as admin_router,
)
from .api.auth_routes import router as auth_router
from .api.android_update_routes import router as android_update_router
from .api.arcadia_routes import router as arcadia_router
from .api.card_extensions_routes import router as card_extensions_router
from .api.character_routes import router as character_router
from .api.chat_routes import router as chat_router
from .api.chat_studio_routes import router as chat_studio_router
from .api.companion_routes import router as companion_router
from .api.companion_group_routes import router as companion_group_router
from .api.font_routes import router as font_router
from .api.fun_modes_routes import router as fun_modes_router
from .api.image_gen_routes import router as image_gen_router
from .api.memory_routes import router as memory_router
from .api.mystery_routes import router as mystery_router
from .api.play_modes_routes import router as play_modes_router
from .api.plugin_routes import router as plugin_router
from .api.portrait_routes import router as portrait_router
from .api.preset_routes import router as preset_router
from .api.regex_routes import router as regex_router
from .api.tts_routes import router as tts_router
from .api.wallet_routes import router as wallet_router
from .api.worldbook_routes import router as worldbook_router
import asyncio
import logging
from .core.config import DEV_JWT_SECRET, get_settings
from .core.database import (
    Base,
    SessionLocal,
    engine,
    get_db,
    run_lightweight_migrations,
)
from .core.security import decode_access_token_claims
from .models.entities import User
from .services.admin_ops import (
    filter_public_broadcast,
    get_broadcast_config,
    get_cached_maintenance_state,
)
from .services.llm_client import close_shared_http_client
from .services.seed_data import seed_defaults_if_empty

_COMPRESSIBLE_MIME_PREFIXES = (
    "application/json",
    "application/javascript",
    "application/manifest+json",
    "text/html",
    "text/plain",
    "text/css",
    "text/javascript",
    "image/svg+xml",
)


class _MaintenanceGuardMiddleware:
    """酒馆维护模式守卫：开启维护时拦截普通用户业务 API（返回 503），放行管理员、后台、登录、广播与静态资源。"""

    _BYPASS_PREFIXES = (
        "/health",
        "/api/system/",
        "/api/community/",
        "/api/auth/",
        "/api/admin/",
        "/api/android/",
        "/api/windows/",
        "/api/fonts/",
        "/admin",
        "/uploads/",
        "/official-media/",
    )

    def __init__(self, app: ASGIApp) -> None:
        self.app = app

    async def __call__(self, scope: Scope, receive: Receive, send: Send) -> None:
        if scope["type"] != "http":
            await self.app(scope, receive, send)
            return
        path = scope.get("path") or ""
        if not path.startswith("/api/") or any(path.startswith(p) for p in self._BYPASS_PREFIXES):
            await self.app(scope, receive, send)
            return

        maint = get_cached_maintenance_state()
        if not maint.get("enabled"):
            await self.app(scope, receive, send)
            return

        # 管理员凭证放行以便验收线上状态
        auth_header = ""
        for k, v in scope.get("headers") or ():
            if k.lower() == b"authorization":
                auth_header = v.decode("latin1").strip()
                break
        if auth_header.lower().startswith("bearer "):
            token = auth_header[7:].strip()
            claims = decode_access_token_claims(token)
            uid = str(claims.get("sub") or "") if claims else ""
            if uid:
                token_tv = int(claims.get("tv", 0) or 0)
                def _is_active_admin() -> bool:
                    with SessionLocal() as db:
                        user = db.get(User, uid)
                        return bool(
                            user
                            and user.is_active
                            and user.is_admin
                            and token_tv == int(getattr(user, "token_version", 0) or 0)
                        )
                if await asyncio.to_thread(_is_active_admin):
                    await self.app(scope, receive, send)
                    return

        resp = JSONResponse(
            status_code=503,
            content={
                "detail": maint.get("message") or "墨屿酒馆正在维护升级，请稍后再试",
                "maintenance": True,
                "title": maint.get("title") or "墨屿酒馆正在修缮升级",
                "eta": maint.get("eta") or "",
            },
        )
        await resp(scope, receive, send)


class _SafeGZipMiddleware:
    """纯 ASGI 轻量 GZip 压缩中间件：
    - 仅压缩 >= 1KB 的 JSON / HTML / JS / CSS 文本响应，降低 70%~85% 传输体积；
    - 严格跳过 text/event-stream (SSE)、图片/视频二进制流与已压缩响应，绝不阻塞流式吐字。
    """

    def __init__(self, app: ASGIApp, minimum_size: int = 1024, compresslevel: int = 5) -> None:
        self.app = app
        self.minimum_size = minimum_size
        self.compresslevel = compresslevel

    async def __call__(self, scope: Scope, receive: Receive, send: Send) -> None:
        if scope["type"] != "http" or scope.get("method") == "HEAD":
            await self.app(scope, receive, send)
            return

        path = scope.get("path") or ""
        # SSE 流式订阅、安装包断点续传直链与二进制媒体目录直通，零额外内存缓冲
        if (
            path.startswith("/api/tasks/")
            or path.startswith("/api/tts/audio/")
            or path.startswith("/api/fonts/")
            or path.startswith("/downloads/")
            or path.startswith("/api/app/android/releases/")
            or path.startswith("/api/app/windows/releases/")
            or path.startswith("/uploads/")
            or path.startswith("/official-media/")
            or path.startswith("/admin/themes/")
        ):
            await self.app(scope, receive, send)
            return

        accept_encoding = ""
        for k, v in scope.get("headers") or ():
            if k.lower() == b"accept-encoding":
                accept_encoding = v.decode("latin1").lower()
                break
        if "gzip" not in accept_encoding:
            await self.app(scope, receive, send)
            return

        passthrough = False
        start_message: Message | None = None
        chunks: list[bytes] = []

        async def _send_wrapper(message: Message) -> None:
            nonlocal passthrough, start_message
            msg_type = message["type"]
            if msg_type == "http.response.start":
                headers = MutableHeaders(scope=message)
                content_type = (headers.get("content-type") or "").split(";")[0].strip().lower()
                already_encoded = bool(headers.get("content-encoding"))
                status_code = int(message.get("status", 200))
                should_buffer = (
                    not already_encoded
                    and 200 <= status_code < 300
                    and status_code not in (204, 206)
                    and content_type != "text/event-stream"
                    and any(content_type.startswith(p) for p in _COMPRESSIBLE_MIME_PREFIXES)
                )
                if not should_buffer:
                    passthrough = True
                    await send(message)
                    return
                start_message = message
                return

            if msg_type == "http.response.body":
                if passthrough or start_message is None:
                    await send(message)
                    return
                body = message.get("body", b"")
                if body:
                    chunks.append(body)
                if message.get("more_body", False):
                    return

                full_body = b"".join(chunks)
                headers = MutableHeaders(scope=start_message)
                if len(full_body) >= self.minimum_size:
                    compressed = gzip.compress(full_body, compresslevel=self.compresslevel)
                    if len(compressed) < len(full_body):
                        full_body = compressed
                        headers["Content-Encoding"] = "gzip"
                        headers.add_vary_header("Accept-Encoding")
                headers["Content-Length"] = str(len(full_body))
                await send(start_message)
                await send({"type": "http.response.body", "body": full_body, "more_body": False})
                return

            await send(message)

        await self.app(scope, receive, _send_wrapper)


class _CachedStaticFiles(StaticFiles):
    """附带缓存策略的静态资源挂载器，支持别名映射、零缓存清单与按目录精细控缓。"""

    def __init__(
        self,
        *args,
        cache_control: str,
        short_cache_prefixes: tuple[str, ...] = (),
        no_cache_keywords: tuple[str, ...] = (),
        path_aliases: dict[str, str] | None = None,
        **kwargs,
    ) -> None:
        super().__init__(*args, **kwargs)
        self._cache_control = cache_control
        self._short_cache_prefixes = short_cache_prefixes
        self._no_cache_keywords = no_cache_keywords
        self._path_aliases = path_aliases or {}

    async def get_response(self, path: str, scope: Scope):
        norm = path.lstrip("/")
        if norm in self._path_aliases:
            path = self._path_aliases[norm]
            norm = path.lstrip("/")
        response = await super().get_response(path, scope)
        if response.status_code in (200, 206) and "cache-control" not in response.headers:
            if any(k in norm for k in self._no_cache_keywords):
                response.headers["Cache-Control"] = "no-cache, no-store, must-revalidate"
            elif any(p in norm for p in self._short_cache_prefixes):
                response.headers["Cache-Control"] = "public, max-age=300, must-revalidate"
            else:
                response.headers["Cache-Control"] = self._cache_control
        return response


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


async def _periodic_storage_maintenance():
    """后台零风险定期轻维护（每 6 小时执行一次）：
    1. 自动裁剪超出最新 2 版的历史 Android APK 与超时临时包；
    2. 清理过期聊天幂等回执（保留最新 500 条）；
    3. 截断 SQLite WAL 日志并按需压缩碎片，防止长期运行后磁盘缓慢膨胀。
    绝不触碰任何用户立绘或自定义背景文件。
    """
    import asyncio
    import logging
    from .services.android_release import prune_old_releases
    from .services.windows_release import prune_old_windows_releases
    from .services.storage_manager import (
        cleanup_old_chat_receipts,
        compact_sqlite_database,
    )

    def maintain():
        settings = get_settings()
        prune_old_releases(Path(settings.android_release_dir), keep=2)
        prune_old_windows_releases(Path(settings.windows_release_dir), keep=2)
        with SessionLocal() as db:
            cleanup_old_chat_receipts(db, keep_latest=500)
        compact_sqlite_database(
            settings.database_url,
            force_vacuum=False,
            vacuum_threshold_bytes=4 * 1024 * 1024,
        )
        try:
            from .services.admin_ops import create_scheduled_sqlite_backup

            create_scheduled_sqlite_backup(
                settings.database_url,
                keep=7,
                only_if_due_hours=20.0,
                manual=False,
            )
        except Exception:
            pass

    # 启动后稍作延迟，避免与服务刚拉起时的健康检查争抢 IO
    await asyncio.sleep(30)
    while True:
        try:
            await asyncio.to_thread(maintain)
        except Exception:
            logging.getLogger(__name__).exception("定期存储轻维护失败")
        await asyncio.sleep(6 * 3600)


async def _periodic_arcadia_upstream_sync() -> None:
    """后台定期跟随上游仓库 QingyuanSTUDIO/ArcadiaItemWorkshop-v2 实时同步版本、词库与常驻条目。"""
    from .services.arcadia_service import sync_arcadia_upstream

    await asyncio.sleep(8)
    while True:
        try:
            await sync_arcadia_upstream(force=False)
        except asyncio.CancelledError:
            raise
        except Exception:
            logging.getLogger(__name__).debug("阿卡狄亚上游定时同步跳过（使用内置基线）")
        await asyncio.sleep(6 * 3600)


@asynccontextmanager
async def lifespan(_: FastAPI):
    Base.metadata.create_all(bind=engine)
    run_lightweight_migrations()
    db = SessionLocal()
    try:
        seed_defaults_if_empty(db)
    finally:
        db.close()
    from .workers.generation_hub import generation_hub
    from .services.memory_service import set_main_event_loop
    running_loop = asyncio.get_running_loop()
    generation_hub.bind_loop(running_loop)
    set_main_event_loop(running_loop)
    worker = asyncio.create_task(_recover_wallet_holds())
    storage_worker = asyncio.create_task(_periodic_storage_maintenance())
    arcadia_sync_worker = asyncio.create_task(_periodic_arcadia_upstream_sync())
    try:
        yield
    finally:
        set_main_event_loop(None)
        worker.cancel()
        storage_worker.cancel()
        arcadia_sync_worker.cancel()
        await asyncio.gather(
            worker, storage_worker, arcadia_sync_worker, return_exceptions=True
        )
        await close_shared_http_client()


class _SecurityHeadersMiddleware:
    """为所有 HTTP 响应附加基础安全响应头（纯 ASGI，零缓冲不阻塞 SSE 流）。"""

    def __init__(self, app):
        self.app = app

    async def __call__(self, scope, receive, send):
        if scope.get("type") != "http":
            await self.app(scope, receive, send)
            return

        async def send_with_headers(message):
            if message.get("type") == "http.response.start":
                headers = list(message.get("headers", []))
                existing = {k.lower() for k, _ in headers}
                defaults = [
                    (b"x-content-type-options", b"nosniff"),
                    (b"referrer-policy", b"strict-origin-when-cross-origin"),
                    (b"x-frame-options", b"SAMEORIGIN"),
                ]
                for k, v in defaults:
                    if k not in existing:
                        headers.append((k, v))
                message = {**message, "headers": headers}
            await send(message)

        await self.app(scope, receive, send_with_headers)


def create_app() -> FastAPI:
    # 显式注册动态立绘与 Live2D 资源 MIME 类型（兼容 Windows 与 Linux 静态服务）
    mimetypes.add_type("image/webp", ".webp")
    mimetypes.add_type("image/gif", ".gif")
    mimetypes.add_type("video/mp4", ".mp4")
    mimetypes.add_type("video/webm", ".webm")
    mimetypes.add_type("application/octet-stream", ".moc3")
    mimetypes.add_type("application/json", ".json")
    mimetypes.add_type("audio/mpeg", ".mp3")
    mimetypes.add_type("audio/wav", ".wav")
    mimetypes.add_type("font/ttf", ".ttf")
    mimetypes.add_type("font/otf", ".otf")

    settings = get_settings()
    app = FastAPI(
        title=settings.app_name,
        version=settings.app_version,
        lifespan=lifespan,
    )

    if settings.jwt_secret == DEV_JWT_SECRET:
        logging.getLogger(__name__).warning(
            "安全警告：当前正在使用默认开发 JWT 密钥 (DEV_JWT_SECRET)，生产环境请务必在 .env 中覆盖 JWT_SECRET"
        )
    origins = [
        o.strip() for o in settings.cors_origins.split(",") if o.strip()
    ] or ["*"]
    allow_creds = origins != ["*"]
    app.add_middleware(_MaintenanceGuardMiddleware)
    app.add_middleware(_SafeGZipMiddleware, minimum_size=1024, compresslevel=5)
    app.add_middleware(_SecurityHeadersMiddleware)
    app.add_middleware(
        CORSMiddleware,
        allow_origins=origins,
        allow_credentials=allow_creds,
        allow_methods=["*"],
        allow_headers=["*"],
    )

    upload_path = Path(settings.upload_dir)
    upload_path.mkdir(parents=True, exist_ok=True)
    # 上传资源均带随机 UUID 文件名，开启 30 天 immutable 强缓存大幅降低并发带宽和磁盘读压力
    app.mount(
        "/uploads",
        _CachedStaticFiles(
            directory=str(upload_path),
            cache_control="public, max-age=2592000, immutable",
        ),
        name="uploads",
    )

    # 官方内置高清动态 MP4 媒体目录（支持 HTTP Range 流式分片播放与 30 天强缓存；旧横版路径无缝别名指向真 2K 版）
    official_media_dir = Path(__file__).resolve().parent / "official_media"
    official_media_dir.mkdir(parents=True, exist_ok=True)
    app.mount(
        "/official-media",
        _CachedStaticFiles(
            directory=str(official_media_dir),
            cache_control="public, max-age=2592000, immutable",
            path_aliases={
                "starlight_oracle_wide.mp4": "starlight_oracle_wide_2k.mp4",
            },
        ),
        name="official_media",
    )

    app.include_router(auth_router)
    app.include_router(android_update_router)
    app.include_router(card_extensions_router)
    app.include_router(character_router)
    app.include_router(font_router)
    app.include_router(portrait_router)
    app.include_router(worldbook_router)
    app.include_router(chat_router)
    app.include_router(chat_studio_router)
    app.include_router(memory_router)
    app.include_router(companion_router)
    app.include_router(companion_group_router)
    app.include_router(play_modes_router)
    app.include_router(plugin_router)
    app.include_router(arcadia_router)
    app.include_router(fun_modes_router)
    app.include_router(image_gen_router)
    app.include_router(mystery_router)
    app.include_router(preset_router)
    app.include_router(regex_router)
    app.include_router(tts_router)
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

    @app.get("/api/system/broadcast", tags=["system"])
    def public_system_broadcast(
        platform: str = Query(default="all"),
        db: Session = Depends(get_db),
    ):
        """公开获取全站公告与维护模式状态（供 Web / Android / Windows 客户端实时展示）。"""
        cfg = get_broadcast_config(db, use_cache=True)
        return filter_public_broadcast(cfg, platform=platform)

    # 独立网页版馆长管理后台（/admin）与统一站点图标，必须在 SPA 通配路由之前注册
    admin_ui_dir = Path(__file__).resolve().parent / "admin_ui"
    admin_html = admin_ui_dir / "index.html"
    admin_themes_dir = admin_ui_dir / "themes"
    app_favicon = admin_ui_dir / "favicon.png"
    prince_favicon = admin_ui_dir / "favicon_prince.jpg"

    if admin_themes_dir.is_dir():
        app.mount(
            "/admin/themes",
            _CachedStaticFiles(
                directory=str(admin_themes_dir),
                cache_control="public, max-age=2592000, immutable",
            ),
            name="admin_themes",
        )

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
            "orientation": "any",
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
        return FileResponse(str(admin_html), headers=_icon_no_cache_headers)

    # 若存在编译好的 Flutter Web 静态产物，则在根域名直接提供网页版访问！
    web_dist = Path(__file__).resolve().parent.parent / "static_web"
    if (web_dist / "index.html").is_file():
        app.mount(
            "/assets",
            _CachedStaticFiles(
                directory=str(web_dist / "assets"),
                cache_control="public, max-age=604800",
                short_cache_prefixes=("wallpapers/",),
                no_cache_keywords=("AssetManifest", "FontManifest", "NOTICES", "fonts/"),
            ),
            name="web_assets",
        )
        if (web_dist / "canvaskit").is_dir():
            app.mount(
                "/canvaskit",
                _CachedStaticFiles(
                    directory=str(web_dist / "canvaskit"),
                    cache_control="public, max-age=604800",
                ),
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
        _spa_cache: dict[str, tuple[tuple[str, str], str]] = {}

        @app.get("/{full_path:path}", include_in_schema=False)
        def serve_spa(full_path: str):
            normalized = full_path.lstrip("/")
            if normalized == "api" or normalized.startswith("api/"):
                raise HTTPException(status_code=404, detail="Not Found")
            ver = _web_build_version()
            if full_path == "flutter_bootstrap.js" and (web_dist / "flutter_bootstrap.js").is_file():
                boot_file = web_dist / "flutter_bootstrap.js"
                boot_key = (ver, str(int(boot_file.stat().st_mtime)))
                cached_boot = _spa_cache.get("bootstrap")
                if cached_boot and cached_boot[0] == boot_key:
                    js_text = cached_boot[1]
                else:
                    js_text = boot_file.read_text(encoding="utf-8").replace(
                        "main.dart.js", f"main.dart.js?v={ver}"
                    )
                    _spa_cache["bootstrap"] = (boot_key, js_text)
                return Response(
                    content=js_text,
                    media_type="application/javascript; charset=utf-8",
                    headers=_no_cache_headers,
                )

            candidate = (web_dist / full_path).resolve()
            if (
                full_path
                and candidate.is_file()
                and candidate.is_relative_to(web_dist.resolve())
            ):
                if full_path in ("main.dart.js", "flutter_service_worker.js", "version.json"):
                    return FileResponse(str(candidate), headers=_no_cache_headers)
                return FileResponse(
                    str(candidate),
                    headers={"Cache-Control": "public, max-age=604800"},
                )

            index_file = web_dist / "index.html"
            icon_ver = (
                str(int(app_favicon.stat().st_mtime))
                if app_favicon.is_file()
                else ver
            )
            index_key = (f"{ver}:{icon_ver}", str(int(index_file.stat().st_mtime)))
            cached_index = _spa_cache.get("index")
            if cached_index and cached_index[0] == index_key:
                html = cached_index[1]
            else:
                html = index_file.read_text(encoding="utf-8").replace(
                    "flutter_bootstrap.js",
                    f"flutter_bootstrap.js?v={ver}",
                )
                html = _enhance_ios_pwa_html(html, icon_ver)
                _spa_cache["index"] = (index_key, html)
            return HTMLResponse(content=html, headers=_no_cache_headers)

    return app


app = create_app()
