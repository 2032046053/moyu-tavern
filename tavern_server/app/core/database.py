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
        additions = {
            "wallet_transactions": {"reserved_amount": "FLOAT NOT NULL DEFAULT 0", "refunded_amount": "FLOAT NOT NULL DEFAULT 0", "cache_write_tokens": "INTEGER NOT NULL DEFAULT 0"},
            "users": {"default_persona_id": "VARCHAR(48) NOT NULL DEFAULT ''"},
            "characters": {
                "portrait_type": "VARCHAR(24) NOT NULL DEFAULT 'image'",
                "portrait_meta_json": "TEXT NOT NULL DEFAULT '{}'",
            },
            "player_personas": {"avatar_url": "VARCHAR(512) NOT NULL DEFAULT ''",
                                "sort_order": "INTEGER NOT NULL DEFAULT 100",
                                "injection_depth": "INTEGER NOT NULL DEFAULT -1"},
            "chat_sessions": {"memory_options_json": "TEXT NOT NULL DEFAULT '{}'",
                              "merged_summary": "TEXT NOT NULL DEFAULT ''",
                              "merged_digest": "VARCHAR(64) NOT NULL DEFAULT ''",
                              "merged_count": "INTEGER NOT NULL DEFAULT 0"},
        }
        for table, fields in additions.items():
            if table in tables:
                existing = {c["name"] for c in inspector.get_columns(table)}
                for field, definition in fields.items():
                    if field not in existing:
                        conn.execute(text(f"ALTER TABLE {table} ADD COLUMN {field} {definition}"))
        if "users" in tables:
            user_cols = {c["name"] for c in inspector.get_columns("users")}
            if "is_active" not in user_cols:
                conn.execute(
                    text("ALTER TABLE users ADD COLUMN is_active BOOLEAN NOT NULL DEFAULT 1")
                )
            if "hidden_character_ids_json" not in user_cols:
                conn.execute(
                    text("ALTER TABLE users ADD COLUMN hidden_character_ids_json TEXT NOT NULL DEFAULT '[]'")
                )
            if "custom_llm_models_json" not in user_cols:
                conn.execute(
                    text("ALTER TABLE users ADD COLUMN custom_llm_models_json TEXT NOT NULL DEFAULT '[]'")
                )
            if "wallet_balance" not in user_cols:
                conn.execute(
                    text("ALTER TABLE users ADD COLUMN wallet_balance REAL NOT NULL DEFAULT 0.0")
                )
            if "llm_channel_mode" not in user_cols:
                conn.execute(
                    text("ALTER TABLE users ADD COLUMN llm_channel_mode VARCHAR(20) NOT NULL DEFAULT 'custom'")
                )
            if "official_model_id" not in user_cols:
                conn.execute(
                    text("ALTER TABLE users ADD COLUMN official_model_id VARCHAR(48) NOT NULL DEFAULT ''")
                )
            if "totp_enabled" not in user_cols:
                conn.execute(
                    text("ALTER TABLE users ADD COLUMN totp_enabled BOOLEAN NOT NULL DEFAULT 0")
                )
            if "totp_secret" not in user_cols:
                conn.execute(
                    text("ALTER TABLE users ADD COLUMN totp_secret VARCHAR(64) NOT NULL DEFAULT ''")
                )
            if "totp_backup_codes_json" not in user_cols:
                conn.execute(
                    text("ALTER TABLE users ADD COLUMN totp_backup_codes_json TEXT NOT NULL DEFAULT '[]'")
                )
            if "gender" not in user_cols:
                conn.execute(
                    text("ALTER TABLE users ADD COLUMN gender VARCHAR(16) NOT NULL DEFAULT ''")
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
            if "target_gender" not in wb_cols:
                # 已有存量世界书全部默认划分到男生板块
                conn.execute(
                    text("ALTER TABLE worldbook_packages ADD COLUMN target_gender VARCHAR(16) NOT NULL DEFAULT 'male'")
                )
        if "chat_sessions" in tables:
            chat_cols = {c["name"] for c in inspector.get_columns("chat_sessions")}
            if "active_persona_id" not in chat_cols:
                conn.execute(text("ALTER TABLE chat_sessions ADD COLUMN active_persona_id VARCHAR(48) REFERENCES player_personas(id)"))
            if "memory_note" not in chat_cols:
                conn.execute(text("ALTER TABLE chat_sessions ADD COLUMN memory_note TEXT NOT NULL DEFAULT ''"))
            if "memory_version" not in chat_cols:
                conn.execute(text("ALTER TABLE chat_sessions ADD COLUMN memory_version INTEGER NOT NULL DEFAULT 0"))
            if "bound_worldbooks_json" not in chat_cols:
                conn.execute(
                    text("ALTER TABLE chat_sessions ADD COLUMN bound_worldbooks_json TEXT NOT NULL DEFAULT '[]'")
                )
            if "context_limit_tokens" not in chat_cols:
                conn.execute(
                    text("ALTER TABLE chat_sessions ADD COLUMN context_limit_tokens INTEGER NOT NULL DEFAULT 0")
                )
            if "preset_id" not in chat_cols:
                conn.execute(
                    text("ALTER TABLE chat_sessions ADD COLUMN preset_id VARCHAR(48) NOT NULL DEFAULT ''")
                )


def get_db() -> Generator[Session, None, None]:
    db = SessionLocal()
    try:
        yield db
    finally:
        db.close()
