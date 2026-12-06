from datetime import datetime, timezone
from typing import Optional
import uuid
from sqlalchemy import Boolean, DateTime, Float, ForeignKey, Integer, String, Text, UniqueConstraint
from sqlalchemy.orm import Mapped, mapped_column
from ..core.database import Base


def _now() -> datetime:
    return datetime.now(timezone.utc)


def _uuid(prefix: str) -> str:
    return f"{prefix}_{uuid.uuid4().hex[:16]}"


class User(Base):
    __tablename__ = "users"

    id: Mapped[str] = mapped_column(String(40), primary_key=True, default=lambda: _uuid("usr"))
    email: Mapped[str] = mapped_column(String(160), unique=True, index=True, nullable=False)
    password_hash: Mapped[str] = mapped_column(String(256), nullable=False)
    nickname: Mapped[str] = mapped_column(String(80), nullable=False)
    user_persona: Mapped[str] = mapped_column(Text, default="")
    avatar_url: Mapped[str] = mapped_column(String(512), default="")
    status_text: Mapped[str] = mapped_column(String(80), default="在线 · 墨屿酒馆")
    is_admin: Mapped[bool] = mapped_column(Boolean, default=False)
    is_active: Mapped[bool] = mapped_column(Boolean, default=True)

    # 可选：用户自定义私有 API 渠道覆盖（为空则走服务器全局模型配置）
    custom_llm_base_url: Mapped[str] = mapped_column(String(256), default="")
    custom_llm_api_key: Mapped[str] = mapped_column(String(256), default="")
    custom_llm_model: Mapped[str] = mapped_column(String(120), default="")

    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=_now)


class Character(Base):
    __tablename__ = "characters"

    id: Mapped[str] = mapped_column(String(48), primary_key=True, default=lambda: _uuid("char"))
    owner_id: Mapped[Optional[str]] = mapped_column(String(40), ForeignKey("users.id"), nullable=True, index=True)
    name: Mapped[str] = mapped_column(String(100), nullable=False)
    title: Mapped[str] = mapped_column(String(160), default="专属酒馆主理人")
    tagline: Mapped[str] = mapped_column(Text, default="")
    tags_json: Mapped[str] = mapped_column(Text, default="[]")
    system_persona: Mapped[str] = mapped_column(Text, default="")
    opening_message: Mapped[str] = mapped_column(Text, default="")
    initial_location: Mapped[str] = mapped_column(String(120), default="酒馆内室")
    initial_affinity: Mapped[int] = mapped_column(Integer, default=60)
    enable_status_bar: Mapped[bool] = mapped_column(Boolean, default=True)
    accent_hex: Mapped[str] = mapped_column(String(16), default="#FB7299")
    theme_colors_json: Mapped[str] = mapped_column(Text, default='["#1F163D","#392363","#12182D"]')
    portrait_url: Mapped[str] = mapped_column(String(512), default="")
    embedded_lorebook_json: Mapped[str] = mapped_column(Text, default="[]")
    raw_card_json: Mapped[str] = mapped_column(Text, default="{}")
    is_official: Mapped[bool] = mapped_column(Boolean, default=False, index=True)
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=_now)


class WorldbookPackage(Base):
    __tablename__ = "worldbook_packages"

    id: Mapped[str] = mapped_column(String(48), primary_key=True, default=lambda: _uuid("wb"))
    creator_id: Mapped[Optional[str]] = mapped_column(String(40), ForeignKey("users.id"), nullable=True)
    title: Mapped[str] = mapped_column(String(160), nullable=False)
    author_name: Mapped[str] = mapped_column(String(80), default="墨屿馆长")
    summary: Mapped[str] = mapped_column(Text, default="")
    cover_url: Mapped[str] = mapped_column(String(512), default="")
    accent_hex: Mapped[str] = mapped_column(String(16), default="#FB7299")
    tags_json: Mapped[str] = mapped_column(Text, default="[]")
    entries_json: Mapped[str] = mapped_column(Text, default="[]")
    bundled_character_json: Mapped[str] = mapped_column(Text, default="")
    downloads_count: Mapped[int] = mapped_column(Integer, default=0)
    is_official: Mapped[bool] = mapped_column(Boolean, default=True)
    is_published: Mapped[bool] = mapped_column(Boolean, default=True, index=True)
    is_private: Mapped[bool] = mapped_column(Boolean, default=False, index=True)
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=_now)


class UserWorldbookDownload(Base):
    __tablename__ = "user_worldbook_downloads"
    __table_args__ = (UniqueConstraint("user_id", "worldbook_id", name="uq_user_wb"),)

    id: Mapped[int] = mapped_column(Integer, primary_key=True, autoincrement=True)
    user_id: Mapped[str] = mapped_column(String(40), ForeignKey("users.id"), index=True, nullable=False)
    worldbook_id: Mapped[str] = mapped_column(String(48), ForeignKey("worldbook_packages.id"), nullable=False)
    downloaded_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=_now)


class ChatSession(Base):
    __tablename__ = "chat_sessions"
    __table_args__ = (UniqueConstraint("user_id", "character_id", name="uq_user_char_chat"),)

    id: Mapped[str] = mapped_column(String(48), primary_key=True, default=lambda: _uuid("chat"))
    user_id: Mapped[str] = mapped_column(String(40), ForeignKey("users.id"), index=True, nullable=False)
    character_id: Mapped[str] = mapped_column(String(48), ForeignKey("characters.id"), nullable=False)
    temperature: Mapped[float] = mapped_column(Float, default=0.85)
    disabled_lorebooks_json: Mapped[str] = mapped_column(Text, default="[]")
    bound_worldbooks_json: Mapped[str] = mapped_column(Text, default="[]")
    updated_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=_now)


class ChatMessageEntity(Base):
    __tablename__ = "chat_messages"

    id: Mapped[str] = mapped_column(String(48), primary_key=True, default=lambda: _uuid("msg"))
    chat_id: Mapped[str] = mapped_column(String(48), ForeignKey("chat_sessions.id"), index=True, nullable=False)
    seq: Mapped[int] = mapped_column(Integer, index=True, nullable=False)
    role: Mapped[str] = mapped_column(String(20), nullable=False)  # "user" | "assistant"
    branches_json: Mapped[str] = mapped_column(Text, default='[""]')
    active_branch_index: Mapped[int] = mapped_column(Integer, default=0)
    status: Mapped[str] = mapped_column(String(20), default="done")  # "generating" | "done" | "aborted" | "error"
    status_data_json: Mapped[str] = mapped_column(Text, default="")
    voice_duration_sec: Mapped[Optional[int]] = mapped_column(Integer, nullable=True)
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=_now)
