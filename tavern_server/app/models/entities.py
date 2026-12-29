from datetime import datetime, timezone
from typing import Optional
import uuid
from sqlalchemy import Boolean, DateTime, Float, ForeignKey, Index, Integer, String, Text, UniqueConstraint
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
    default_persona_id: Mapped[str] = mapped_column(String(48), default="")
    default_preset_id: Mapped[str] = mapped_column(String(48), default="")
    user_persona: Mapped[str] = mapped_column(Text, default="")
    avatar_url: Mapped[str] = mapped_column(String(512), default="")
    status_text: Mapped[str] = mapped_column(String(80), default="在线 · 墨屿酒馆")
    gender: Mapped[str] = mapped_column(String(16), default="")  # "" | "male" | "female"
    is_admin: Mapped[bool] = mapped_column(Boolean, default=False)
    is_active: Mapped[bool] = mapped_column(Boolean, default=True)

    # 可选：用户自定义私有 API 渠道覆盖（为空则走服务器全局模型配置）
    custom_llm_base_url: Mapped[str] = mapped_column(String(256), default="")
    custom_llm_api_key: Mapped[str] = mapped_column(String(256), default="")
    custom_llm_model: Mapped[str] = mapped_column(String(120), default="")
    custom_llm_models_json: Mapped[str] = mapped_column(Text, default="[]")
    saved_llm_models_json: Mapped[str] = mapped_column(Text, default="[]")
    companion_llm_json: Mapped[str] = mapped_column(Text, default="{}")
    active_saved_llm_id: Mapped[str] = mapped_column(String(48), default="")
    custom_tts_config_json: Mapped[str] = mapped_column(Text, default="{}")
    image_gen_config_json: Mapped[str] = mapped_column(Text, default="{}")
    hidden_character_ids_json: Mapped[str] = mapped_column(Text, default="[]")
    desktop_prefs_json: Mapped[str] = mapped_column(Text, default="{}")

    # 钱包余额与官方自带模型通道选择
    wallet_balance: Mapped[float] = mapped_column(Float, default=0.0)
    llm_channel_mode: Mapped[str] = mapped_column(String(20), default="custom")  # "official" | "custom"
    official_model_id: Mapped[str] = mapped_column(String(48), default="")

    # 双重验证 (2FA / TOTP)
    totp_enabled: Mapped[bool] = mapped_column(Boolean, default=False)
    totp_secret: Mapped[str] = mapped_column(String(64), default="")
    totp_backup_codes_json: Mapped[str] = mapped_column(Text, default="[]")

    # 会话吊销版本、活跃画像与单户风控
    token_version: Mapped[int] = mapped_column(Integer, default=0)
    last_login_at: Mapped[Optional[datetime]] = mapped_column(DateTime(timezone=True), nullable=True)
    last_client_platform: Mapped[str] = mapped_column(String(24), default="")
    daily_spend_limit: Mapped[float] = mapped_column(Float, default=0.0)  # 0 = 不限，>0 为每日消费上限(元)
    discount_rate: Mapped[float] = mapped_column(Float, default=1.0)  # 1.0 = 原价，0.8 = 8 折
    # 用户独立正则工坊（SillyTavern 兼容正则列表，支持全局/单角色与展示层/提示词层分离）
    regex_scripts_json: Mapped[str] = mapped_column(Text, default="[]")
    # 记忆工坊与 AI 语义世界书辅助模型配置（填表/召回模型、Embedding/Rerank、新对话默认召回模式）
    memory_aux_config_json: Mapped[str] = mapped_column(Text, default="{}")
    # 用户保存的奶·数据库 II（ACU chatSheets v2）个人表格模板预设库
    memory_template_presets_json: Mapped[str] = mapped_column(Text, default="[]")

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
    alternate_greetings_json: Mapped[str] = mapped_column(Text, default="[]")
    initial_location: Mapped[str] = mapped_column(String(120), default="酒馆内室")
    initial_affinity: Mapped[int] = mapped_column(Integer, default=60)
    enable_status_bar: Mapped[bool] = mapped_column(Boolean, default=True)
    accent_hex: Mapped[str] = mapped_column(String(16), default="#FB7299")
    theme_colors_json: Mapped[str] = mapped_column(Text, default='["#1F163D","#392363","#12182D"]')
    portrait_url: Mapped[str] = mapped_column(String(512), default="")
    portrait_type: Mapped[str] = mapped_column(String(24), default="image")  # image | animated_image | video | live2d
    portrait_meta_json: Mapped[str] = mapped_column(Text, default="{}")
    voice_config_json: Mapped[str] = mapped_column(Text, default="{}")
    image_appearance_prompt: Mapped[str] = mapped_column(Text, default="")
    embedded_lorebook_json: Mapped[str] = mapped_column(Text, default="[]")
    companion_worldbook_id: Mapped[str] = mapped_column(String(48), default="")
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
    target_gender: Mapped[str] = mapped_column(String(16), default="male", index=True)  # "male" | "female" | "all"
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=_now)


class UserWorldbookDownload(Base):
    __tablename__ = "user_worldbook_downloads"
    __table_args__ = (UniqueConstraint("user_id", "worldbook_id", name="uq_user_wb"),)

    id: Mapped[int] = mapped_column(Integer, primary_key=True, autoincrement=True)
    user_id: Mapped[str] = mapped_column(String(40), ForeignKey("users.id"), index=True, nullable=False)
    worldbook_id: Mapped[str] = mapped_column(String(48), ForeignKey("worldbook_packages.id"), nullable=False)
    downloaded_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=_now)


class QuickReply(Base):
    __tablename__ = "quick_replies"

    id: Mapped[str] = mapped_column(String(48), primary_key=True, default=lambda: _uuid("quick"))
    user_id: Mapped[str] = mapped_column(ForeignKey("users.id"), index=True)
    content: Mapped[str] = mapped_column(Text)


class PlayerPersona(Base):
    __tablename__ = "player_personas"

    id: Mapped[str] = mapped_column(String(48), primary_key=True, default=lambda: _uuid("persona"))
    user_id: Mapped[str] = mapped_column(ForeignKey("users.id"), index=True)
    name: Mapped[str] = mapped_column(String(80))
    avatar_url: Mapped[str] = mapped_column(String(512), default="")
    sort_order: Mapped[int] = mapped_column(Integer, default=100)
    injection_depth: Mapped[int] = mapped_column(Integer, default=-1)
    description: Mapped[str] = mapped_column(Text)


class ChatSession(Base):
    __tablename__ = "chat_sessions"
    __table_args__ = (UniqueConstraint("user_id", "character_id", name="uq_user_char_chat"),)

    id: Mapped[str] = mapped_column(String(48), primary_key=True, default=lambda: _uuid("chat"))
    user_id: Mapped[str] = mapped_column(String(40), ForeignKey("users.id"), index=True, nullable=False)
    character_id: Mapped[str] = mapped_column(String(48), ForeignKey("characters.id"), nullable=False)
    temperature: Mapped[float] = mapped_column(Float, default=0.85)
    context_limit_tokens: Mapped[int] = mapped_column(Integer, default=0)  # 0 = 自动跟随当前模型
    disabled_lorebooks_json: Mapped[str] = mapped_column(Text, default="[]")
    active_persona_id: Mapped[Optional[str]] = mapped_column(ForeignKey("player_personas.id"), nullable=True)
    memory_options_json: Mapped[str] = mapped_column(Text, default="{}")
    merged_summary: Mapped[str] = mapped_column(Text, default="")
    merged_count: Mapped[int] = mapped_column(Integer, default=0)
    merged_digest: Mapped[str] = mapped_column(String(64), default="")
    memory_note: Mapped[str] = mapped_column(Text, default="")
    memory_version: Mapped[int] = mapped_column(Integer, default=0)
    bound_worldbooks_json: Mapped[str] = mapped_column(Text, default="[]")
    voice_override_json: Mapped[str] = mapped_column(Text, default="{}")
    preset_id: Mapped[str] = mapped_column(String(48), default="")  # "" = 使用默认官方预设
    context_compiler_config_json: Mapped[str] = mapped_column(Text, default="{}")
    story_state_json: Mapped[str] = mapped_column(Text, default="{}")
    mvu_state_json: Mapped[str] = mapped_column(Text, default="{}")
    worldlines_json: Mapped[str] = mapped_column(Text, default="{}")
    group_config_json: Mapped[str] = mapped_column(Text, default="{}")
    enable_affinity: Mapped[bool] = mapped_column(Boolean, default=True)
    thinking_mode: Mapped[str] = mapped_column(String(16), default="follow")  # follow | control | disable
    reasoning_effort: Mapped[str] = mapped_column(String(16), default="")  # '' | none | minimal | low | medium | high | xhigh
    thinking_budget: Mapped[int] = mapped_column(Integer, default=-1)  # -1 = 自动随档位, 0 = 关闭, >0 = 显式 Token 预算
    # 原生结构化记忆库配置、自定义多维表与大总结状态（P0/P1）
    memory_db_json: Mapped[str] = mapped_column(Text, default="{}")
    # 原生 AI 语义世界书（Agent 世界书）配置与决策日志（P2）
    agent_worldbook_json: Mapped[str] = mapped_column(Text, default="{}")
    # 原生「阿卡狄亚终端」（ArcadiaItemWorkshop-v2 生态深度整合）会话状态
    arcadia_state_json: Mapped[str] = mapped_column(Text, default="{}")
    updated_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=_now)


class ChatRequestReceipt(Base):
    __tablename__ = "chat_request_receipts"

    chat_id: Mapped[str] = mapped_column(ForeignKey("chat_sessions.id", ondelete="CASCADE"), primary_key=True)
    request_key: Mapped[str] = mapped_column(String(128), primary_key=True)
    fingerprint: Mapped[str] = mapped_column(String(64))
    task_id: Mapped[str] = mapped_column(String(48))
    response_json: Mapped[str] = mapped_column(Text, default="")


class ArchivedMemoryBlock(Base):
    __tablename__ = "archived_memory_blocks"

    chat_id: Mapped[str] = mapped_column(ForeignKey("chat_sessions.id", ondelete="CASCADE"), primary_key=True)
    block_index: Mapped[int] = mapped_column(Integer, primary_key=True)
    source_digest: Mapped[str] = mapped_column(String(64))
    summary: Mapped[str] = mapped_column(Text)


class ChatMemoryEntry(Base):
    """原生结构化剧情纪要表（支持五种召回模式、隐藏召回标签、共现实体图谱、向量缓存与人工锁定）。"""

    __tablename__ = "chat_memory_entries"

    id: Mapped[str] = mapped_column(String(48), primary_key=True, default=lambda: _uuid("mem"))
    chat_id: Mapped[str] = mapped_column(
        String(48), ForeignKey("chat_sessions.id", ondelete="CASCADE"), index=True, nullable=False
    )
    worldline_id: Mapped[str] = mapped_column(String(48), default="wl_main", index=True)
    entry_index: Mapped[int] = mapped_column(Integer, default=1, index=True)
    source_start_seq: Mapped[int] = mapped_column(Integer, default=0)
    source_end_seq: Mapped[int] = mapped_column(Integer, default=0)
    title: Mapped[str] = mapped_column(String(160), default="剧情纪要")
    summary: Mapped[str] = mapped_column(Text, default="")
    entry_kind: Mapped[str] = mapped_column(String(24), default="story", index=True)  # story | writing_directive
    recall_tags_json: Mapped[str] = mapped_column(Text, default="[]")
    entities_json: Mapped[str] = mapped_column(Text, default="[]")
    importance: Mapped[int] = mapped_column(Integer, default=3)  # 1~5
    locked: Mapped[bool] = mapped_column(Boolean, default=False)
    archived_in_macro: Mapped[bool] = mapped_column(Boolean, default=False)
    embedding_json: Mapped[str] = mapped_column(Text, default="")
    embedding_model: Mapped[str] = mapped_column(String(120), default="")
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=_now)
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
    meta_json: Mapped[str] = mapped_column(Text, default="{}")
    voice_duration_sec: Mapped[Optional[int]] = mapped_column(Integer, nullable=True)
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=_now)


class OfficialModel(Base):
    """管理员后台配置的官方自带模型（含上游渠道、窗口大小与每百万 Token 阶梯定价）。"""

    __tablename__ = "official_models"

    id: Mapped[str] = mapped_column(String(48), primary_key=True, default=lambda: _uuid("om"))
    display_name: Mapped[str] = mapped_column(String(120), nullable=False)
    model_name: Mapped[str] = mapped_column(String(160), nullable=False)
    base_url: Mapped[str] = mapped_column(String(256), nullable=False)
    api_key: Mapped[str] = mapped_column(String(256), default="")
    context_limit_tokens: Mapped[int] = mapped_column(Integer, default=131072)
    input_price_per_m: Mapped[float] = mapped_column(Float, default=10.0)
    cached_input_price_per_m: Mapped[float] = mapped_column(Float, default=2.0)
    output_price_per_m: Mapped[float] = mapped_column(Float, default=30.0)
    # 上游采购成本（用于毛利分析）与主备自动故障转移渠道
    cost_input_per_m: Mapped[float] = mapped_column(Float, default=0.0)
    cost_output_per_m: Mapped[float] = mapped_column(Float, default=0.0)
    fallback_base_url: Mapped[str] = mapped_column(String(256), default="")
    fallback_api_key: Mapped[str] = mapped_column(String(256), default="")
    fallback_model_name: Mapped[str] = mapped_column(String(160), default="")
    is_enabled: Mapped[bool] = mapped_column(Boolean, default=True, index=True)
    sort_order: Mapped[int] = mapped_column(Integer, default=100)
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=_now)


class OfficialImageModel(Base):
    """管理员后台配置的官方剧情生图模型（支持 OpenAI /v1/images/generations、多模态聊天返图与 SD WebUI，按张从钱包扣费）。"""

    __tablename__ = "official_image_models"

    id: Mapped[str] = mapped_column(String(48), primary_key=True, default=lambda: _uuid("oim"))
    display_name: Mapped[str] = mapped_column(String(120), nullable=False)
    provider: Mapped[str] = mapped_column(String(32), default="openai")  # openai | chat_image | sd_webui
    model_name: Mapped[str] = mapped_column(String(160), nullable=False)
    base_url: Mapped[str] = mapped_column(String(256), nullable=False)
    api_key: Mapped[str] = mapped_column(String(256), default="")
    default_size: Mapped[str] = mapped_column(String(32), default="832x1216")
    price_per_image: Mapped[float] = mapped_column(Float, default=0.15)
    cost_per_image: Mapped[float] = mapped_column(Float, default=0.0)
    is_enabled: Mapped[bool] = mapped_column(Boolean, default=True, index=True)
    sort_order: Mapped[int] = mapped_column(Integer, default=100)
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=_now)


class WalletHold(Base):
    __tablename__ = "wallet_holds"

    request_id: Mapped[str] = mapped_column(String(64), primary_key=True)
    user_id: Mapped[str] = mapped_column(ForeignKey("users.id"), index=True)
    amount: Mapped[float] = mapped_column(Float)
    expires_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), index=True)


class WalletTransaction(Base):
    """全站钱包资金流水与官方模型调用扣费记账（含缓存命中 Token 明细）。"""

    __tablename__ = "wallet_transactions"

    id: Mapped[str] = mapped_column(String(48), primary_key=True, default=lambda: _uuid("tx"))
    user_id: Mapped[str] = mapped_column(String(40), ForeignKey("users.id"), index=True, nullable=False)
    tx_type: Mapped[str] = mapped_column(String(24), index=True, nullable=False)  # recharge | gift | voucher | refund | usage
    amount: Mapped[float] = mapped_column(Float, nullable=False)  # 正数入账，负数扣减
    balance_after: Mapped[float] = mapped_column(Float, default=0.0)
    description: Mapped[str] = mapped_column(String(256), default="")
    official_model_id: Mapped[Optional[str]] = mapped_column(String(48), nullable=True)
    model_name: Mapped[str] = mapped_column(String(160), default="")
    prompt_tokens: Mapped[int] = mapped_column(Integer, default=0)
    cached_tokens: Mapped[int] = mapped_column(Integer, default=0)
    completion_tokens: Mapped[int] = mapped_column(Integer, default=0)
    reserved_amount: Mapped[float] = mapped_column(Float, default=0.0)
    refunded_amount: Mapped[float] = mapped_column(Float, default=0.0)
    cache_write_tokens: Mapped[int] = mapped_column(Integer, default=0)
    cache_hit: Mapped[bool] = mapped_column(Boolean, default=False)
    operator_id: Mapped[Optional[str]] = mapped_column(String(40), nullable=True)
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=_now)


class RedeemVoucher(Base):
    """管理员后台生成的余额兑换券。"""

    __tablename__ = "redeem_vouchers"

    id: Mapped[str] = mapped_column(String(48), primary_key=True, default=lambda: _uuid("vch"))
    code: Mapped[str] = mapped_column(String(64), unique=True, index=True, nullable=False)
    amount: Mapped[float] = mapped_column(Float, nullable=False)
    max_uses: Mapped[int] = mapped_column(Integer, default=1)
    used_count: Mapped[int] = mapped_column(Integer, default=0)
    is_active: Mapped[bool] = mapped_column(Boolean, default=True)
    note: Mapped[str] = mapped_column(String(160), default="")
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=_now)


class VoucherRedemption(Base):
    """用户兑换券领取记录（防止同一用户重复兑换同一张券）。"""

    __tablename__ = "voucher_redemptions"
    __table_args__ = (UniqueConstraint("voucher_id", "user_id", name="uq_voucher_user"),)

    id: Mapped[int] = mapped_column(Integer, primary_key=True, autoincrement=True)
    voucher_id: Mapped[str] = mapped_column(String(48), ForeignKey("redeem_vouchers.id"), index=True, nullable=False)
    user_id: Mapped[str] = mapped_column(String(40), ForeignKey("users.id"), index=True, nullable=False)
    redeemed_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=_now)


class PromptPreset(Base):
    """对话预设（Prompt Orchestration Pipeline + 采样参数包，兼容 SillyTavern JSON）。"""

    __tablename__ = "prompt_presets"

    id: Mapped[str] = mapped_column(String(48), primary_key=True, default=lambda: _uuid("pst"))
    owner_id: Mapped[Optional[str]] = mapped_column(String(40), ForeignKey("users.id"), nullable=True, index=True)
    name: Mapped[str] = mapped_column(String(120), nullable=False)
    description: Mapped[str] = mapped_column(Text, default="")
    sampling_json: Mapped[str] = mapped_column(Text, default="{}")
    prompts_json: Mapped[str] = mapped_column(Text, default="[]")
    is_official: Mapped[bool] = mapped_column(Boolean, default=False, index=True)
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=_now)
    updated_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=_now)


class SiteSetting(Base):
    """全站动态键值对配置表（如站长QQ、官方QQ群、全站公告与维护模式等由管理后台实时编辑的设置）。"""

    __tablename__ = "site_settings"

    key: Mapped[str] = mapped_column(String(64), primary_key=True)
    value_json: Mapped[str] = mapped_column(Text, default="{}")
    updated_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=_now)


class AdminAuditLog(Base):
    """管理员后台关键操作审计日志（财务调账、发券、封号/踢下线、改价、公告与维护、备份等全留痕）。"""

    __tablename__ = "admin_audit_logs"

    id: Mapped[str] = mapped_column(String(48), primary_key=True, default=lambda: _uuid("aud"))
    admin_id: Mapped[str] = mapped_column(String(40), index=True, default="")
    admin_email: Mapped[str] = mapped_column(String(160), default="")
    admin_nickname: Mapped[str] = mapped_column(String(80), default="")
    action: Mapped[str] = mapped_column(String(64), index=True, nullable=False)
    target_type: Mapped[str] = mapped_column(String(40), default="")
    target_id: Mapped[str] = mapped_column(String(64), default="")
    summary: Mapped[str] = mapped_column(String(280), default="")
    detail_json: Mapped[str] = mapped_column(Text, default="{}")
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), index=True, default=_now)


class SystemErrorLog(Base):
    """线上异常与上游模型故障聚合日志（滚动保留最新 500 条，免 SSH 排障）。"""

    __tablename__ = "system_error_logs"

    id: Mapped[str] = mapped_column(String(48), primary_key=True, default=lambda: _uuid("err"))
    category: Mapped[str] = mapped_column(String(32), index=True, default="internal")  # capacity | rate_limit | auth | timeout | upstream | internal
    source: Mapped[str] = mapped_column(String(64), default="chat")
    status_code: Mapped[int] = mapped_column(Integer, default=0)
    user_id: Mapped[str] = mapped_column(String(40), default="")
    model_name: Mapped[str] = mapped_column(String(160), default="")
    message: Mapped[str] = mapped_column(Text, default="")
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), index=True, default=_now)


class ChatCheckpoint(Base):
    """Galgame 剧情存档点 / 多世界线分支快照（完整冻存截止楼层的消息分支、状态栏与记忆笔记）。"""

    __tablename__ = "chat_checkpoints"

    id: Mapped[str] = mapped_column(String(48), primary_key=True, default=lambda: _uuid("chk"))
    chat_id: Mapped[str] = mapped_column(String(48), ForeignKey("chat_sessions.id", ondelete="CASCADE"), index=True, nullable=False)
    user_id: Mapped[str] = mapped_column(String(40), ForeignKey("users.id"), index=True, nullable=False)
    character_id: Mapped[str] = mapped_column(String(48), index=True, nullable=False)
    title: Mapped[str] = mapped_column(String(120), nullable=False)
    note: Mapped[str] = mapped_column(String(280), default="")
    message_count: Mapped[int] = mapped_column(Integer, default=0)
    preview_text: Mapped[str] = mapped_column(String(240), default="")
    snapshot_json: Mapped[str] = mapped_column(Text, default="{}")
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), index=True, default=_now)


class CompanionFriend(Base):
    """角色好友 / 伴侣日常通讯录（与酒馆正式剧情会话分离存储，共享角色记忆与关系档案）。"""

    __tablename__ = "companion_friends"
    __table_args__ = (UniqueConstraint("user_id", "character_id", name="uq_user_char_companion"),)

    id: Mapped[str] = mapped_column(String(48), primary_key=True, default=lambda: _uuid("cmp"))
    user_id: Mapped[str] = mapped_column(String(40), ForeignKey("users.id"), index=True, nullable=False)
    character_id: Mapped[str] = mapped_column(String(48), ForeignKey("characters.id"), index=True, nullable=False)
    nickname_alias: Mapped[str] = mapped_column(String(80), default="")
    intimacy_score: Mapped[int] = mapped_column(Integer, default=60)
    mood_emoji: Mapped[str] = mapped_column(String(16), default="🌸")
    status_text: Mapped[str] = mapped_column(String(160), default="在线 · 等你发消息")
    companion_memory_note: Mapped[str] = mapped_column(Text, default="")
    phone_snapshot_json: Mapped[str] = mapped_column(Text, default="{}")
    preset_id: Mapped[str] = mapped_column(String(48), default="")
    llm_config_json: Mapped[str] = mapped_column(Text, default="")
    voice_id: Mapped[str] = mapped_column(String(64), default="")
    voice_reply_mode: Mapped[str] = mapped_column(String(24), default="occasional")
    is_pinned: Mapped[bool] = mapped_column(Boolean, default=False)
    last_message_preview: Mapped[str] = mapped_column(String(240), default="")
    last_message_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=_now)
    last_proactive_at: Mapped[Optional[datetime]] = mapped_column(DateTime(timezone=True), nullable=True)
    added_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=_now)


class CompanionRequestReceipt(Base):
    """同一好友的发送和刷新请求共用幂等凭据。"""

    __tablename__ = "companion_request_receipts"

    friend_id: Mapped[str] = mapped_column(ForeignKey("companion_friends.id", ondelete="CASCADE"), primary_key=True)
    request_key: Mapped[str] = mapped_column(String(128), primary_key=True)
    fingerprint: Mapped[str] = mapped_column(String(64))
    request_id: Mapped[str] = mapped_column(String(32))
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=_now)
    response_json: Mapped[str] = mapped_column(Text, default="")


class CompanionMessage(Base):
    """角色好友日常私聊消息气泡（支持普通文本、位置分享卡、表情贴纸、礼物卡、语音时长条与互动事件）。"""

    __tablename__ = "companion_messages"

    id: Mapped[str] = mapped_column(String(48), primary_key=True, default=lambda: _uuid("cmsg"))
    friend_id: Mapped[str] = mapped_column(
        String(48),
        ForeignKey("companion_friends.id", ondelete="CASCADE"),
        index=True,
        nullable=False,
    )
    seq: Mapped[int] = mapped_column(Integer, index=True, nullable=False)
    role: Mapped[str] = mapped_column(String(20), nullable=False)  # user | assistant
    msg_type: Mapped[str] = mapped_column(String(24), default="text")  # text | location | sticker | gift | voice
    content: Mapped[str] = mapped_column(Text, default="")
    payload_json: Mapped[str] = mapped_column(Text, default="{}")
    is_read: Mapped[bool] = mapped_column(Boolean, default=True)
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), index=True, default=_now)


class CompanionGroup(Base):
    """角色手机群聊房间（支持 2-5 名角色共同参与日常群聊）。"""

    __tablename__ = "companion_groups"

    id: Mapped[str] = mapped_column(String(48), primary_key=True, default=lambda: _uuid("cgrp"))
    user_id: Mapped[str] = mapped_column(String(40), ForeignKey("users.id"), index=True, nullable=False)
    name: Mapped[str] = mapped_column(String(120), nullable=False)
    avatar_emoji: Mapped[str] = mapped_column(String(16), default="✨")
    member_ids_json: Mapped[str] = mapped_column(Text, default="[]")
    last_message_preview: Mapped[str] = mapped_column(String(240), default="")
    last_message_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=_now)
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=_now)


class CompanionGroupRequestReceipt(Base):
    """同一群聊的发送请求幂等凭据。"""

    __tablename__ = "companion_group_request_receipts"

    group_id: Mapped[str] = mapped_column(ForeignKey("companion_groups.id", ondelete="CASCADE"), primary_key=True)
    request_key: Mapped[str] = mapped_column(String(128), primary_key=True)
    fingerprint: Mapped[str] = mapped_column(String(64))
    request_id: Mapped[str] = mapped_column(String(32))
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=_now)
    response_json: Mapped[str] = mapped_column(Text, default="")


class CompanionGroupMessage(Base):
    """角色手机群聊消息记录（携带发言角色 ID 与名称）。"""

    __tablename__ = "companion_group_messages"

    id: Mapped[str] = mapped_column(String(48), primary_key=True, default=lambda: _uuid("cgmsg"))
    group_id: Mapped[str] = mapped_column(
        String(48),
        ForeignKey("companion_groups.id", ondelete="CASCADE"),
        index=True,
        nullable=False,
    )
    seq: Mapped[int] = mapped_column(Integer, index=True, nullable=False)
    role: Mapped[str] = mapped_column(String(20), nullable=False)  # user | assistant
    speaker_character_id: Mapped[str] = mapped_column(String(48), default="")
    speaker_name: Mapped[str] = mapped_column(String(80), default="")
    msg_type: Mapped[str] = mapped_column(String(24), default="text")  # text | sticker
    content: Mapped[str] = mapped_column(Text, default="")
    payload_json: Mapped[str] = mapped_column(Text, default="{}")
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), index=True, default=_now)


class CompanionMoment(Base):
    """墨屿朋友圈 / 角色动态圈（基于最新剧情与私聊记忆发布日常，支持点赞、评论与好友互串门吃醋）。"""

    __tablename__ = "companion_moments"

    id: Mapped[str] = mapped_column(String(48), primary_key=True, default=lambda: _uuid("mom"))
    user_id: Mapped[str] = mapped_column(String(40), ForeignKey("users.id"), index=True, nullable=False)
    character_id: Mapped[str] = mapped_column(String(48), ForeignKey("characters.id"), index=True, nullable=False)
    content: Mapped[str] = mapped_column(Text, default="")
    mood_emoji: Mapped[str] = mapped_column(String(16), default="✨")
    location_tag: Mapped[str] = mapped_column(String(80), default="")
    topic_tag: Mapped[str] = mapped_column(String(64), default="")
    liked_by_user: Mapped[bool] = mapped_column(Boolean, default=False)
    likes_json: Mapped[str] = mapped_column(Text, default="[]")
    comments_json: Mapped[str] = mapped_column(Text, default="[]")
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), index=True, default=_now)


class CompanionDiaryEntry(Base):
    """角色秘密日记本（第一人称记录对旅人的暗恋、在意细节与悄悄话）。"""

    __tablename__ = "companion_diary_entries"

    id: Mapped[str] = mapped_column(String(48), primary_key=True, default=lambda: _uuid("dry"))
    user_id: Mapped[str] = mapped_column(String(40), ForeignKey("users.id"), index=True, nullable=False)
    character_id: Mapped[str] = mapped_column(String(48), ForeignKey("characters.id"), index=True, nullable=False)
    title: Mapped[str] = mapped_column(String(120), default="今日心事")
    content: Mapped[str] = mapped_column(Text, default="")
    mood_emoji: Mapped[str] = mapped_column(String(16), default="🌙")
    secret_whisper: Mapped[str] = mapped_column(String(280), default="")
    intimacy_snapshot: Mapped[int] = mapped_column(Integer, default=60)
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), index=True, default=_now)


class MysteryGameSession(Base):
    """单人 AI 剧本杀 / 密室推理剧场会话（隐藏身份隔离、公聊对质、小黑屋私聊、搜证线索板与指认结案）。"""

    __tablename__ = "mystery_game_sessions"

    id: Mapped[str] = mapped_column(String(48), primary_key=True, default=lambda: _uuid("mys"))
    user_id: Mapped[str] = mapped_column(String(40), ForeignKey("users.id"), index=True, nullable=False)
    scenario_id: Mapped[str] = mapped_column(String(64), default="custom")
    title: Mapped[str] = mapped_column(String(120), nullable=False)
    synopsis: Mapped[str] = mapped_column(Text, default="")
    status: Mapped[str] = mapped_column(String(24), default="active")  # active | solved
    suspects_json: Mapped[str] = mapped_column(Text, default="[]")
    clues_json: Mapped[str] = mapped_column(Text, default="[]")
    public_messages_json: Mapped[str] = mapped_column(Text, default="[]")
    private_chats_json: Mapped[str] = mapped_column(Text, default="{}")
    verdict_json: Mapped[str] = mapped_column(Text, default="{}")
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), index=True, default=_now)
    updated_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), index=True, default=_now)


class CompanionLetter(Base):
    """墨屿慢递信箱：角色手写长信与随信附赠的小信物（支持火漆拆信仪式与信物陈列）。"""

    __tablename__ = "companion_letters"

    id: Mapped[str] = mapped_column(String(48), primary_key=True, default=lambda: _uuid("ltr"))
    user_id: Mapped[str] = mapped_column(String(40), ForeignKey("users.id"), index=True, nullable=False)
    character_id: Mapped[str] = mapped_column(String(48), ForeignKey("characters.id"), index=True, nullable=False)
    direction: Mapped[str] = mapped_column(String(20), default="to_user")  # to_user | from_user
    paper_style: Mapped[str] = mapped_column(String(24), default="sakura")  # sakura | parchment | starlight | tea
    title: Mapped[str] = mapped_column(String(140), default="致旅人的一封信")
    content: Mapped[str] = mapped_column(Text, default="")
    postscript: Mapped[str] = mapped_column(String(280), default="")
    keepsake_emoji: Mapped[str] = mapped_column(String(16), default="🌸")
    keepsake_name: Mapped[str] = mapped_column(String(80), default="压干的樱花书签")
    keepsake_note: Mapped[str] = mapped_column(String(240), default="")
    is_opened: Mapped[bool] = mapped_column(Boolean, default=False)
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), index=True, default=_now)


class PolaroidMemory(Base):
    """心动拍立得纪念册：将酒馆或伴侣聊天中的名场面定格成带角色手写批注与地点戳的纪念卡片。"""

    __tablename__ = "polaroid_memories"

    id: Mapped[str] = mapped_column(String(48), primary_key=True, default=lambda: _uuid("plr"))
    user_id: Mapped[str] = mapped_column(String(40), ForeignKey("users.id"), index=True, nullable=False)
    character_id: Mapped[str] = mapped_column(String(48), ForeignKey("characters.id"), index=True, nullable=False)
    quote: Mapped[str] = mapped_column(Text, default="")
    handwritten_note: Mapped[str] = mapped_column(String(280), default="")
    location_stamp: Mapped[str] = mapped_column(String(80), default="墨屿酒馆 · 窗边")
    mood_emoji: Mapped[str] = mapped_column(String(16), default="✨")
    frame_style: Mapped[str] = mapped_column(String(24), default="classic")  # classic | sakura | midnight | gold
    source: Mapped[str] = mapped_column(String(24), default="tavern")  # tavern | companion | manual
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), index=True, default=_now)


class FocusStudyRecord(Base):
    """伴侣番茄自习室打卡记录：记录陪伴角色、专注时长、氛围音景与角色夸夸评语。"""

    __tablename__ = "focus_study_records"

    id: Mapped[str] = mapped_column(String(48), primary_key=True, default=lambda: _uuid("fcs"))
    user_id: Mapped[str] = mapped_column(String(40), ForeignKey("users.id"), index=True, nullable=False)
    character_id: Mapped[str] = mapped_column(String(48), ForeignKey("characters.id"), index=True, nullable=False)
    duration_minutes: Mapped[int] = mapped_column(Integer, default=25)
    ambience: Mapped[str] = mapped_column(String(24), default="rain")  # rain | fireplace | ocean | night
    task_title: Mapped[str] = mapped_column(String(120), default="专注陪伴")
    companion_praise: Mapped[str] = mapped_column(Text, default="")
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), index=True, default=_now)


class UserPlugin(Base):
    """用户安装的第三方酒馆插件（兼容 SillyTavern manifest.json + JS/CSS 沙盒扩展与原生声明式规则插件）。"""

    __tablename__ = "user_plugins"

    id: Mapped[str] = mapped_column(String(48), primary_key=True, default=lambda: _uuid("plg"))
    user_id: Mapped[str] = mapped_column(String(40), ForeignKey("users.id"), index=True, nullable=False)
    slug: Mapped[str] = mapped_column(String(96), index=True, nullable=False)
    name: Mapped[str] = mapped_column(String(160), nullable=False)
    version: Mapped[str] = mapped_column(String(40), default="1.0.0")
    author: Mapped[str] = mapped_column(String(120), default="第三方作者")
    description: Mapped[str] = mapped_column(Text, default="")
    home_page: Mapped[str] = mapped_column(String(512), default="")
    source_type: Mapped[str] = mapped_column(String(24), default="zip")  # git_url | zip | json | builtin_template
    source_url: Mapped[str] = mapped_column(String(512), default="")
    runtime_type: Mapped[str] = mapped_column(String(24), default="declarative")  # sillytavern_js | declarative | hybrid
    manifest_json: Mapped[str] = mapped_column(Text, default="{}")
    entry_js: Mapped[str] = mapped_column(String(256), default="")
    entry_css: Mapped[str] = mapped_column(String(256), default="")
    storage_dir: Mapped[str] = mapped_column(String(512), default="")
    shared_package_id: Mapped[str] = mapped_column(String(48), default="", index=True)
    content_hash: Mapped[str] = mapped_column(String(64), default="", index=True)
    settings_json: Mapped[str] = mapped_column(Text, default="{}")
    hooks_json: Mapped[str] = mapped_column(Text, default="{}")
    logs_json: Mapped[str] = mapped_column(Text, default="[]")
    is_enabled: Mapped[bool] = mapped_column(Boolean, default=True, index=True)
    load_order: Mapped[int] = mapped_column(Integer, default=100)
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), index=True, default=_now)
    updated_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), index=True, default=_now)


class SharedPluginPackage(Base):
    """云端共享去重插件库：按 SHA-256 内容指纹自动去重存储（blobs/<sha256>），供多用户一键安装复用源码，个人配置独立隔离。"""

    __tablename__ = "shared_plugin_packages"

    id: Mapped[str] = mapped_column(String(48), primary_key=True, default=lambda: _uuid("splg"))
    content_hash: Mapped[str] = mapped_column(String(64), unique=True, index=True, nullable=False)
    slug: Mapped[str] = mapped_column(String(96), index=True, nullable=False)
    name: Mapped[str] = mapped_column(String(160), nullable=False)
    version: Mapped[str] = mapped_column(String(40), default="1.0.0")
    author: Mapped[str] = mapped_column(String(120), default="第三方作者")
    description: Mapped[str] = mapped_column(Text, default="")
    home_page: Mapped[str] = mapped_column(String(512), default="")
    source_type: Mapped[str] = mapped_column(String(24), default="zip")
    source_url: Mapped[str] = mapped_column(String(512), default="")
    runtime_type: Mapped[str] = mapped_column(String(24), default="sillytavern_js")
    manifest_json: Mapped[str] = mapped_column(Text, default="{}")
    entry_js: Mapped[str] = mapped_column(String(256), default="")
    entry_css: Mapped[str] = mapped_column(String(256), default="")
    storage_dir: Mapped[str] = mapped_column(String(512), default="")
    default_settings_json: Mapped[str] = mapped_column(Text, default="{}")
    default_hooks_json: Mapped[str] = mapped_column(Text, default="{}")
    tags_json: Mapped[str] = mapped_column(Text, default="[]")
    uploader_id: Mapped[Optional[str]] = mapped_column(String(40), ForeignKey("users.id"), nullable=True)
    uploader_name: Mapped[str] = mapped_column(String(80), default="社区旅伴")
    installs_count: Mapped[int] = mapped_column(Integer, default=1, index=True)
    is_official: Mapped[bool] = mapped_column(Boolean, default=False)
    is_published: Mapped[bool] = mapped_column(Boolean, default=True, index=True)
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), index=True, default=_now)
    updated_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), index=True, default=_now)


# ─────────────────────── 原生阿卡狄亚终端（ArcadiaItemWorkshop-v2 生态表） ───────────────────────


class ArcadiaUserAccount(Base):
    """玩家在阿卡狄亚网络的统一账户：狄隆余额、创作者称号、跨聊天任务成就与可选外接上游服务端。"""

    __tablename__ = "arcadia_user_accounts"

    user_id: Mapped[str] = mapped_column(String(40), ForeignKey("users.id", ondelete="CASCADE"), primary_key=True)
    short_code: Mapped[str] = mapped_column(String(16), index=True, default="")
    dilong_points: Mapped[int] = mapped_column(Integer, default=1000)
    active_title_id: Mapped[str] = mapped_column(String(64), default="traveler")
    custom_title: Mapped[str] = mapped_column(String(64), default="")
    quest_stats_json: Mapped[str] = mapped_column(Text, default="{}")
    chat_messages_count: Mapped[int] = mapped_column(Integer, default=0)
    external_server_url: Mapped[str] = mapped_column(String(512), default="")
    external_token: Mapped[str] = mapped_column(String(512), default="")
    external_username: Mapped[str] = mapped_column(String(80), default="")
    external_profile_json: Mapped[str] = mapped_column(Text, default="{}")
    last_chat_at: Mapped[Optional[datetime]] = mapped_column(DateTime(timezone=True), nullable=True)
    last_active_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=_now)
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=_now)
    updated_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=_now)


class ArcadiaWorkshopEntry(Base):
    """阿卡狄亚创意工坊与主线道具目录（完全兼容 arcadia-item v2 商品包与 2.24.0 词库筛选）。"""

    __tablename__ = "arcadia_workshop_entries"

    id: Mapped[str] = mapped_column(String(64), primary_key=True, default=lambda: _uuid("arc"))
    author_user_id: Mapped[Optional[str]] = mapped_column(String(40), ForeignKey("users.id", ondelete="SET NULL"), index=True, nullable=True)
    author_name: Mapped[str] = mapped_column(String(80), default="阿卡狄亚工坊")
    entry_scope: Mapped[str] = mapped_column(String(24), default="workshop", index=True)  # workshop | default_item
    name: Mapped[str] = mapped_column(String(120), index=True, nullable=False)
    product_category: Mapped[str] = mapped_column(String(32), default="道具", index=True)
    item_type: Mapped[str] = mapped_column(String(32), default="特殊道具", index=True)
    quality: Mapped[str] = mapped_column(String(24), default="普通", index=True)
    tags_json: Mapped[str] = mapped_column(Text, default="[]")
    point_price: Mapped[int] = mapped_column(Integer, default=0)
    redeem_price: Mapped[int] = mapped_column(Integer, default=10)
    world_name: Mapped[str] = mapped_column(String(80), default="阿卡狄亚")
    summary: Mapped[str] = mapped_column(String(240), default="")
    package_json: Mapped[str] = mapped_column(Text, default="{}")
    likes_count: Mapped[int] = mapped_column(Integer, default=0, index=True)
    dislikes_count: Mapped[int] = mapped_column(Integer, default=0)
    downloads_count: Mapped[int] = mapped_column(Integer, default=0, index=True)
    collections_count: Mapped[int] = mapped_column(Integer, default=0)
    status: Mapped[str] = mapped_column(String(24), default="published", index=True)  # published | removed
    revision: Mapped[int] = mapped_column(Integer, default=1)
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), index=True, default=_now)
    updated_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), index=True, default=_now)


class ArcadiaWorkshopInteraction(Base):
    """玩家与工坊条目的赞/踩、收藏与永久兑换权快照。"""

    __tablename__ = "arcadia_workshop_interactions"
    __table_args__ = (UniqueConstraint("user_id", "entry_id", name="uq_arcadia_user_entry"),)

    id: Mapped[str] = mapped_column(String(48), primary_key=True, default=lambda: _uuid("arci"))
    user_id: Mapped[str] = mapped_column(String(40), ForeignKey("users.id", ondelete="CASCADE"), index=True, nullable=False)
    entry_id: Mapped[str] = mapped_column(String(64), ForeignKey("arcadia_workshop_entries.id", ondelete="CASCADE"), index=True, nullable=False)
    vote: Mapped[str] = mapped_column(String(16), default="")  # "" | like | dislike
    favorite: Mapped[bool] = mapped_column(Boolean, default=False)
    collected: Mapped[bool] = mapped_column(Boolean, default=False, index=True)
    snapshot_json: Mapped[str] = mapped_column(Text, default="")
    snapshot_hash: Mapped[str] = mapped_column(String(64), default="")
    collected_at: Mapped[Optional[datetime]] = mapped_column(DateTime(timezone=True), nullable=True)
    updated_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=_now)


class ArcadiaChannelMessage(Base):
    """阿卡狄亚网络 · 万界频道公开留言流（支持账号/角色/匿名三身份）。"""

    __tablename__ = "arcadia_channel_messages"

    id: Mapped[str] = mapped_column(String(48), primary_key=True, default=lambda: _uuid("arcm"))
    user_id: Mapped[str] = mapped_column(String(40), ForeignKey("users.id", ondelete="CASCADE"), index=True, nullable=False)
    identity_mode: Mapped[str] = mapped_column(String(16), default="character")  # account | character | anonymous
    display_name: Mapped[str] = mapped_column(String(80), default="匿名旅人")
    world_label: Mapped[str] = mapped_column(String(80), default="")
    title_badge: Mapped[str] = mapped_column(String(64), default="")
    short_code: Mapped[str] = mapped_column(String(16), default="")
    content: Mapped[str] = mapped_column(Text, default="")
    is_hidden: Mapped[bool] = mapped_column(Boolean, default=False, index=True)
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), index=True, default=_now)


class ArcadiaArchiveRecord(Base):
    """玩家归档表：私人道具（private）、草稿（draft）、狄隆流水（ledger）、任务领取记录（quest_claim）。"""

    __tablename__ = "arcadia_archive_records"
    __table_args__ = (Index("ix_arcadia_archive_user_kind_created", "user_id", "kind", "created_at"),)

    id: Mapped[str] = mapped_column(String(48), primary_key=True, default=lambda: _uuid("arca"))
    user_id: Mapped[str] = mapped_column(String(40), ForeignKey("users.id", ondelete="CASCADE"), index=True, nullable=False)
    kind: Mapped[str] = mapped_column(String(24), index=True, nullable=False)  # private | draft | ledger | quest_claim
    record_key: Mapped[str] = mapped_column(String(96), index=True, default="")
    title: Mapped[str] = mapped_column(String(160), default="")
    amount: Mapped[int] = mapped_column(Integer, default=0)
    balance_after: Mapped[int] = mapped_column(Integer, default=0)
    data_json: Mapped[str] = mapped_column(Text, default="{}")
    revision: Mapped[int] = mapped_column(Integer, default=1)
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), index=True, default=_now)
    updated_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), index=True, default=_now)


class ArcadiaQuestClaim(Base):
    """阿卡狄亚任务领奖数据库级唯一幂等锁表，杜绝高并发重复领取奖励与成就刷分。"""

    __tablename__ = "arcadia_quest_claims"

    user_id: Mapped[str] = mapped_column(String(40), ForeignKey("users.id", ondelete="CASCADE"), primary_key=True)
    quest_id: Mapped[str] = mapped_column(String(64), primary_key=True)
    character_id: Mapped[str] = mapped_column(String(64), default="")
    rank: Mapped[str] = mapped_column(String(8), default="E")
    reward_dilong: Mapped[int] = mapped_column(Integer, default=0)
    claimed_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=_now)
