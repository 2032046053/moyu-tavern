from pathlib import Path
from typing import Generator
from sqlalchemy import create_engine, inspect, text
from sqlalchemy.orm import DeclarativeBase, Session, sessionmaker
from .config import get_settings


class Base(DeclarativeBase):
    pass


def _build_engine():
    settings = get_settings()
    url = settings.database_url
    connect_args = {}
    if url.startswith("sqlite:///"):
        raw_path = url.replace("sqlite:///", "", 1)
        if raw_path != ":memory:":
            Path(raw_path).parent.mkdir(parents=True, exist_ok=True)
        connect_args = {"check_same_thread": False}
    return create_engine(url, connect_args=connect_args, pool_pre_ping=True)


engine = _build_engine()
SessionLocal = sessionmaker(bind=engine, autoflush=False, autocommit=False)


def run_lightweight_migrations() -> None:
    """平滑自动补齐新增列（确保线上已有 SQLite / PostgreSQL 数据库零停机无损升级）。"""
    inspector = inspect(engine)
    tables = set(inspector.get_table_names())
    with engine.begin() as conn:
        if "users" in tables:
            user_cols = {c["name"] for c in inspector.get_columns("users")}
            if "is_active" not in user_cols:
                conn.execute(
                    text("ALTER TABLE users ADD COLUMN is_active BOOLEAN NOT NULL DEFAULT 1")
                )
        if "worldbook_packages" in tables:
            wb_cols = {c["name"] for c in inspector.get_columns("worldbook_packages")}
            if "is_published" not in wb_cols:
                conn.execute(
                    text("ALTER TABLE worldbook_packages ADD COLUMN is_published BOOLEAN NOT NULL DEFAULT 1")
                )
            if "is_private" not in wb_cols:
                conn.execute(
                    text("ALTER TABLE worldbook_packages ADD COLUMN is_private BOOLEAN NOT NULL DEFAULT 0")
                )
        if "chat_sessions" in tables:
            chat_cols = {c["name"] for c in inspector.get_columns("chat_sessions")}
            if "bound_worldbooks_json" not in chat_cols:
                conn.execute(
                    text("ALTER TABLE chat_sessions ADD COLUMN bound_worldbooks_json TEXT NOT NULL DEFAULT '[]'")
                )


def get_db() -> Generator[Session, None, None]:
    db = SessionLocal()
    try:
        yield db
    finally:
        db.close()
