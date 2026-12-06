from contextlib import asynccontextmanager
from pathlib import Path
from fastapi import FastAPI
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import FileResponse
from fastapi.staticfiles import StaticFiles
from .api.auth_routes import router as auth_router
from .api.character_routes import router as character_router
from .api.chat_routes import router as chat_router
from .api.worldbook_routes import router as worldbook_router
from .core.config import get_settings
from .core.database import Base, SessionLocal, engine
from .services.seed_data import seed_defaults_if_empty


@asynccontextmanager
async def lifespan(_: FastAPI):
    Base.metadata.create_all(bind=engine)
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

    @app.get("/health", tags=["system"])
    def health_check():
        return {
            "status": "ok",
            "service": settings.app_name,
            "version": settings.app_version,
            "llmConfigured": bool(settings.llm_api_key.strip()),
        }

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

        @app.get("/{full_path:path}", include_in_schema=False)
        def serve_spa(full_path: str):
            candidate = (web_dist / full_path).resolve()
            if (
                full_path
                and candidate.is_file()
                and str(candidate).startswith(str(web_dist.resolve()))
            ):
                return FileResponse(str(candidate))
            return FileResponse(str(web_dist / "index.html"))

    return app


app = create_app()
