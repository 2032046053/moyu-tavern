from pathlib import Path
from typing import Generator
from sqlalchemy import create_engine, event, inspect, text
from sqlalchemy.orm import DeclarativeBase, Session, sessionmaker
from sqlalchemy.pool import QueuePool
from .config import get_settings


class Base(DeclarativeBase):
    pass


def _configure_sqlite_connection(dbapi_conn, *, is_memory: bool) -> None:
    """开启 SQLite WAL 并发读写、锁等待超时与内存页缓存，显著提升多并发抗压能力。"""
    cursor = dbapi_conn.cursor()
    try:
        cursor.execute("PRAGMA busy_timeout=15000")
        cursor.execute("PRAGMA temp_store=MEMORY")
        cursor.execute("PRAGMA cache_size=-32000")  # 约 32MB 页缓存
        if not is_memory:
            cursor.execute("PRAGMA journal_mode=WAL")
            cursor.execute("PRAGMA synchronous=NORMAL")
            cursor.execute("PRAGMA wal_autocheckpoint=1000")
            cursor.execute("PRAGMA mmap_size=268435456")  # 256MB 只读内存映射加速
    finally:
        cursor.close()


def _build_engine():
    settings = get_settings()
    url = settings.database_url
    connect_args = {}
    engine_kwargs = {"pool_pre_ping": True}
    is_sqlite = url.startswith("sqlite:")
    is_memory = False
    if url.startswith("sqlite:///"):
        raw_path = url.replace("sqlite:///", "", 1)
        is_memory = raw_path == ":memory:" or raw_path.startswith(":memory:")
        if not is_memory:
            Path(raw_path).parent.mkdir(parents=True, exist_ok=True)
            # 磁盘 SQLite 启用复用连接池（扩大上限防并发耗尽，同时保留连接级页缓存热度）
            engine_kwargs.update(
                poolclass=QueuePool,
                pool_size=20,
                max_overflow=30,
                pool_timeout=30,
                pool_recycle=1800,
            )
        connect_args = {"check_same_thread": False, "timeout": 15.0}
    elif is_sqlite:
        is_memory = True
        connect_args = {"check_same_thread": False, "timeout": 15.0}
    else:
        # PostgreSQL / MySQL 等外部高并发数据库增大连接池
        engine_kwargs.update(
            pool_size=20,
            max_overflow=40,
            pool_timeout=30,
            pool_recycle=1800,
        )

    eng = create_engine(url, connect_args=connect_args, **engine_kwargs)
    if is_sqlite:
        @event.listens_for(eng, "connect")
        def _on_sqlite_connect(dbapi_connection, _connection_record):
            _configure_sqlite_connection(dbapi_connection, is_memory=is_memory)
    return eng


engine = _build_engine()
SessionLocal = sessionmaker(bind=engine, autoflush=False, autocommit=False)


def run_lightweight_migrations() -> None:
    """平滑自动补齐新增列（确保线上已有 SQLite / PostgreSQL 数据库零停机无损升级）。"""
    inspector = inspect(engine)
    tables = set(inspector.get_table_names())
    true_sql, false_sql = ("TRUE", "FALSE") if engine.dialect.name == "postgresql" else ("1", "0")
    with engine.begin() as conn:
        additions = {
            "wallet_transactions": {"reserved_amount": "FLOAT NOT NULL DEFAULT 0", "refunded_amount": "FLOAT NOT NULL DEFAULT 0", "cache_write_tokens": "INTEGER NOT NULL DEFAULT 0"},
            "users": {
                "default_persona_id": "VARCHAR(48) NOT NULL DEFAULT ''",
                "custom_tts_config_json": "TEXT NOT NULL DEFAULT '{}'",
                "image_gen_config_json": "TEXT NOT NULL DEFAULT '{}'",
                "saved_llm_models_json": "TEXT NOT NULL DEFAULT '[]'",
                "companion_llm_json": "TEXT NOT NULL DEFAULT '{}'",
                "active_saved_llm_id": "VARCHAR(48) NOT NULL DEFAULT ''",
                "desktop_prefs_json": "TEXT NOT NULL DEFAULT '{}'",
                "token_version": "INTEGER NOT NULL DEFAULT 0",
                "last_login_at": "DATETIME",
                "last_client_platform": "VARCHAR(24) NOT NULL DEFAULT ''",
                "daily_spend_limit": "FLOAT NOT NULL DEFAULT 0.0",
                "discount_rate": "FLOAT NOT NULL DEFAULT 1.0",
                "regex_scripts_json": "TEXT NOT NULL DEFAULT '[]'",
                "memory_aux_config_json": "TEXT NOT NULL DEFAULT '{}'",
                "memory_template_presets_json": "TEXT NOT NULL DEFAULT '[]'",
            },
            "official_models": {
                "cost_input_per_m": "FLOAT NOT NULL DEFAULT 0.0",
                "cost_output_per_m": "FLOAT NOT NULL DEFAULT 0.0",
                "fallback_base_url": "VARCHAR(256) NOT NULL DEFAULT ''",
                "fallback_api_key": "VARCHAR(256) NOT NULL DEFAULT ''",
                "fallback_model_name": "VARCHAR(160) NOT NULL DEFAULT ''",
            },
            "characters": {
                "portrait_type": "VARCHAR(24) NOT NULL DEFAULT 'image'",
                "portrait_meta_json": "TEXT NOT NULL DEFAULT '{}'",
                "voice_config_json": "TEXT NOT NULL DEFAULT '{}'",
                "image_appearance_prompt": "TEXT NOT NULL DEFAULT ''",
                "alternate_greetings_json": "TEXT NOT NULL DEFAULT '[]'",
                "companion_worldbook_id": "VARCHAR(48) NOT NULL DEFAULT ''",
            },
            "chat_messages": {
                "meta_json": "TEXT NOT NULL DEFAULT '{}'",
            },
            "player_personas": {"avatar_url": "VARCHAR(512) NOT NULL DEFAULT ''",
                                "sort_order": "INTEGER NOT NULL DEFAULT 100",
                                "injection_depth": "INTEGER NOT NULL DEFAULT -1"},
            "chat_sessions": {"memory_options_json": "TEXT NOT NULL DEFAULT '{}'",
                              "merged_summary": "TEXT NOT NULL DEFAULT ''",
                              "merged_digest": "VARCHAR(64) NOT NULL DEFAULT ''",
                              "merged_count": "INTEGER NOT NULL DEFAULT 0",
                              "voice_override_json": "TEXT NOT NULL DEFAULT '{}'",
                              "context_compiler_config_json": "TEXT NOT NULL DEFAULT '{}'",
                              "story_state_json": "TEXT NOT NULL DEFAULT '{}'",
                              "mvu_state_json": "TEXT NOT NULL DEFAULT '{}'",
                              "worldlines_json": "TEXT NOT NULL DEFAULT '{}'",
                              "group_config_json": "TEXT NOT NULL DEFAULT '{}'",
                              "thinking_mode": "VARCHAR(16) NOT NULL DEFAULT 'follow'",
                              "reasoning_effort": "VARCHAR(16) NOT NULL DEFAULT ''",
                              "thinking_budget": "INTEGER NOT NULL DEFAULT -1",
                              "memory_db_json": "TEXT NOT NULL DEFAULT '{}'",
                              "agent_worldbook_json": "TEXT NOT NULL DEFAULT '{}'",
                              "arcadia_state_json": "TEXT NOT NULL DEFAULT '{}'"},
            "companion_friends": {
                "last_proactive_at": "DATETIME",
            },
            "chat_memory_entries": {
                "entry_kind": "VARCHAR(24) NOT NULL DEFAULT 'story'",
            },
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
                    text(f"ALTER TABLE users ADD COLUMN is_active BOOLEAN NOT NULL DEFAULT {true_sql}")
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
                    text("ALTER TABLE users ADD COLUMN wallet_balance FLOAT NOT NULL DEFAULT 0.0")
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
                    text(f"ALTER TABLE users ADD COLUMN totp_enabled BOOLEAN NOT NULL DEFAULT {false_sql}")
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
            if "default_preset_id" not in user_cols:
                conn.execute(
                    text("ALTER TABLE users ADD COLUMN default_preset_id VARCHAR(48) NOT NULL DEFAULT ''")
                )
        if "worldbook_packages" in tables:
            wb_cols = {c["name"] for c in inspector.get_columns("worldbook_packages")}
            if "is_published" not in wb_cols:
                conn.execute(
                    text(f"ALTER TABLE worldbook_packages ADD COLUMN is_published BOOLEAN NOT NULL DEFAULT {true_sql}")
                )
            if "is_private" not in wb_cols:
                conn.execute(
                    text(f"ALTER TABLE worldbook_packages ADD COLUMN is_private BOOLEAN NOT NULL DEFAULT {false_sql}")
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
            if "enable_affinity" not in chat_cols:
                conn.execute(
                    text(f"ALTER TABLE chat_sessions ADD COLUMN enable_affinity BOOLEAN NOT NULL DEFAULT {true_sql}")
                )

        if "companion_friends" in tables:
            cf_cols = {c["name"] for c in inspector.get_columns("companion_friends")}
            if "preset_id" not in cf_cols:
                conn.execute(
                    text("ALTER TABLE companion_friends ADD COLUMN preset_id VARCHAR(48) NOT NULL DEFAULT ''")
                )
            if "llm_config_json" not in cf_cols:
                conn.execute(
                    text("ALTER TABLE companion_friends ADD COLUMN llm_config_json TEXT NOT NULL DEFAULT ''")
                )
            if "voice_id" not in cf_cols:
                conn.execute(
                    text("ALTER TABLE companion_friends ADD COLUMN voice_id VARCHAR(64) NOT NULL DEFAULT ''")
                )
            if "voice_reply_mode" not in cf_cols:
                conn.execute(
                    text("ALTER TABLE companion_friends ADD COLUMN voice_reply_mode VARCHAR(24) NOT NULL DEFAULT 'occasional'")
                )

        if "user_plugins" in tables:
            plg_cols = {c["name"] for c in inspector.get_columns("user_plugins")}
            if "shared_package_id" not in plg_cols:
                conn.execute(
                    text("ALTER TABLE user_plugins ADD COLUMN shared_package_id VARCHAR(48) NOT NULL DEFAULT ''")
                )
            if "content_hash" not in plg_cols:
                conn.execute(
                    text("ALTER TABLE user_plugins ADD COLUMN content_hash VARCHAR(64) NOT NULL DEFAULT ''")
                )

        if "arcadia_user_accounts" in tables:
            arc_cols = {c["name"] for c in inspector.get_columns("arcadia_user_accounts")}
            if "external_username" not in arc_cols:
                conn.execute(
                    text("ALTER TABLE arcadia_user_accounts ADD COLUMN external_username VARCHAR(80) NOT NULL DEFAULT ''")
                )
            if "external_profile_json" not in arc_cols:
                conn.execute(
                    text("ALTER TABLE arcadia_user_accounts ADD COLUMN external_profile_json TEXT NOT NULL DEFAULT '{}'")
                )

        if "companion_messages" in tables and not any(
            idx["name"] == "uq_companion_friend_seq"
            for idx in inspector.get_indexes("companion_messages")
        ):
            # 仅修复已有重复序号的好友。按消息落库时间重排，保留全部消息及原始 ID。
            conn.execute(text("""
                WITH affected AS (
                    SELECT friend_id FROM companion_messages
                    GROUP BY friend_id, seq HAVING COUNT(*) > 1
                ), numbered AS (
                    SELECT id, ROW_NUMBER() OVER (
                        PARTITION BY friend_id ORDER BY created_at, seq, id
                    ) AS new_seq
                    FROM companion_messages WHERE friend_id IN (SELECT friend_id FROM affected)
                )
                UPDATE companion_messages SET seq = numbered.new_seq
                FROM numbered WHERE companion_messages.id = numbered.id
            """))
            conn.execute(text("""
                CREATE UNIQUE INDEX IF NOT EXISTS uq_companion_friend_seq
                ON companion_messages (friend_id, seq)
            """))

        # 幂等补齐高频查询组合索引（防止随数据量增长退化为全表扫描）
        composite_indexes = [
            ("chat_messages", "idx_chat_messages_chat_seq", "chat_messages (chat_id, seq)"),
            ("chat_messages", "idx_chat_messages_chat_status_seq", "chat_messages (chat_id, status, seq)"),
            ("chat_messages", "idx_chat_messages_created_chat", "chat_messages (created_at, chat_id)"),
            ("wallet_transactions", "idx_wallet_tx_user_created", "wallet_transactions (user_id, created_at)"),
            ("wallet_transactions", "idx_wallet_tx_type_created", "wallet_transactions (tx_type, created_at)"),
            ("worldbook_packages", "idx_worldbooks_store_filter", "worldbook_packages (is_published, is_private, target_gender, created_at)"),
            ("user_worldbook_downloads", "idx_user_wb_dl_user_time", "user_worldbook_downloads (user_id, downloaded_at)"),
            ("characters", "idx_characters_official_owner_time", "characters (is_official, owner_id, created_at)"),
            ("prompt_presets", "idx_presets_official_owner_time", "prompt_presets (is_official, owner_id, updated_at)"),
            ("chat_sessions", "idx_chat_sessions_user_updated", "chat_sessions (user_id, updated_at)"),
            ("chat_checkpoints", "idx_chat_checkpoints_chat_created", "chat_checkpoints (chat_id, created_at)"),
            ("chat_memory_entries", "idx_chat_mem_entries_chat_wl_idx", "chat_memory_entries (chat_id, worldline_id, entry_index)"),
            ("chat_memory_entries", "idx_chat_mem_entries_chat_seq", "chat_memory_entries (chat_id, source_end_seq)"),
            ("admin_audit_logs", "idx_admin_audit_created_action", "admin_audit_logs (created_at, action)"),
            ("system_error_logs", "idx_sys_error_created_cat", "system_error_logs (created_at, category)"),
            ("arcadia_archive_records", "ix_arcadia_archive_user_kind_created", "arcadia_archive_records (user_id, kind, created_at)"),
        ]
        for table_name, idx_name, idx_def in composite_indexes:
            if table_name in tables:
                conn.execute(text(f"CREATE INDEX IF NOT EXISTS {idx_name} ON {idx_def}"))

        # 幂等清理历史版本为无开场白（first_mes 为空）的非官方角色卡自动生成的「推开酒馆木门/欢迎光临」默认导入语句，
        # 同时清理仅含那一条未改动假开场白的会话首楼，避免场景卡/世界观卡残留不恰当的人物迎宾台词。
        if "characters" in tables:
            from ..engine.card_parser import is_legacy_auto_generated_opening
            import json as _json

            char_rows = conn.execute(
                text(
                    "SELECT id, opening_message, raw_card_json FROM characters "
                    "WHERE is_official = 0 AND opening_message <> ''"
                )
            ).fetchall()
            cleared_char_ids = []
            for cid, c_open, raw_json in char_rows:
                if not is_legacy_auto_generated_opening(str(c_open or "")):
                    continue
                # 若原卡 raw_card_json 中本身带有非空 first_mes，则不清理
                has_real_first_mes = False
                if raw_json and str(raw_json).strip() not in ("", "{}"):
                    try:
                        parsed_raw = _json.loads(str(raw_json))
                        node = (
                            parsed_raw.get("data")
                            if isinstance(parsed_raw, dict) and isinstance(parsed_raw.get("data"), dict)
                            else parsed_raw
                        )
                        if isinstance(node, dict):
                            raw_fm = str(node.get("first_mes") or node.get("firstMessage") or "").strip()
                            if raw_fm and not is_legacy_auto_generated_opening(raw_fm):
                                has_real_first_mes = True
                    except Exception:
                        pass
                if not has_real_first_mes:
                    conn.execute(
                        text("UPDATE characters SET opening_message = '' WHERE id = :cid"),
                        {"cid": cid},
                    )
                    cleared_char_ids.append(cid)

            if cleared_char_ids and "chat_sessions" in tables and "chat_messages" in tables:
                for cid in cleared_char_ids:
                    sess_rows = conn.execute(
                        text("SELECT id FROM chat_sessions WHERE character_id = :cid"),
                        {"cid": cid},
                    ).fetchall()
                    for (sid,) in sess_rows:
                        msg_rows = conn.execute(
                            text(
                                "SELECT id, role, branches_json FROM chat_messages "
                                "WHERE chat_id = :sid ORDER BY seq ASC LIMIT 2"
                            ),
                            {"sid": sid},
                        ).fetchall()
                        if len(msg_rows) == 1 and msg_rows[0][1] == "assistant":
                            try:
                                br = _json.loads(msg_rows[0][2] or "[]")
                            except Exception:
                                br = []
                            if (
                                isinstance(br, list)
                                and len(br) == 1
                                and is_legacy_auto_generated_opening(str(br[0] or ""))
                            ):
                                conn.execute(
                                    text("DELETE FROM chat_messages WHERE id = :mid"),
                                    {"mid": msg_rows[0][0]},
                                )

        # 幂等升级存量会话中因旧版默认 2048 Token 预算或旧版 token_budget=0→128 / scan_depth=0→1 误裁导致的大词条静默丢弃问题，
        # 不触碰用户手动设置的自定义值（如 4096 / 8192 / 0）。
        if "chat_sessions" in tables:
            import json as _json

            sess_wb_rows = conn.execute(
                text(
                    "SELECT s.id, s.bound_worldbooks_json, c.raw_card_json "
                    "FROM chat_sessions s LEFT JOIN characters c ON s.character_id = c.id "
                    "WHERE s.bound_worldbooks_json IS NOT NULL "
                    "AND s.bound_worldbooks_json <> '' "
                    "AND s.bound_worldbooks_json <> '[]'"
                )
            ).fetchall()
            for sid, raw_bwb, raw_card in sess_wb_rows:
                try:
                    bindings = _json.loads(str(raw_bwb or "[]"))
                except Exception:
                    continue
                if not isinstance(bindings, list) or not bindings:
                    continue

                card_zero_depth = False
                if raw_card and str(raw_card).strip() not in ("", "{}"):
                    try:
                        parsed_card = _json.loads(str(raw_card))
                        if isinstance(parsed_card, dict):
                            node = parsed_card.get("data") if isinstance(parsed_card.get("data"), dict) else parsed_card
                            cb = node.get("character_book") if isinstance(node, dict) else None
                            if isinstance(cb, dict):
                                rd = cb.get("scan_depth")
                                if rd is None:
                                    rd = cb.get("scanDepth")
                                if rd in (None, 0, "0"):
                                    card_zero_depth = True
                    except Exception:
                        pass

                changed = False
                for b in bindings:
                    if not isinstance(b, dict):
                        continue
                    tb = b.get("tokenBudget")
                    if tb in (None, 128, 2048):
                        b["tokenBudget"] = 16384
                        changed = True
                    if b.get("scanDepth") == 1 and card_zero_depth:
                        b["scanDepth"] = 8
                        changed = True
                if changed:
                    conn.execute(
                        text("UPDATE chat_sessions SET bound_worldbooks_json = :bwb WHERE id = :sid"),
                        {"bwb": _json.dumps(bindings, ensure_ascii=False), "sid": sid},
                    )

        if engine.dialect.name == "sqlite":
            conn.execute(text("PRAGMA optimize"))


def get_db() -> Generator[Session, None, None]:
    db = SessionLocal()
    try:
        yield db
    finally:
        db.close()
