"""墨屿酒馆 · 剧情插画与生图提示词模块路由（/api/image-gen/*）。"""
from __future__ import annotations

import asyncio
from collections import OrderedDict
from dataclasses import dataclass
from datetime import datetime, timezone
import json
from pathlib import Path
import time
from typing import Any, Callable, Dict, List, Optional
import uuid

from fastapi import APIRouter, Depends, HTTPException, Query, Response
from pydantic import BaseModel, Field
from sqlalchemy import select
from sqlalchemy.orm import Session, sessionmaker

from ..core.config import get_settings
from ..core.database import SessionLocal, get_db
from ..core.security import get_current_user
from ..models.entities import (
    Character,
    ChatMessageEntity,
    ChatSession,
    OfficialImageModel,
    User,
    WalletTransaction,
)
from ..services.admin_ops import check_user_daily_spend_limit
from ..services.image_gen_service import (
    DEFAULT_STYLE_PRESETS,
    DEFAULT_WRITER_SYSTEM_PROMPT_NATURAL,
    DEFAULT_WRITER_SYSTEM_PROMPT_TAGS,
    compose_story_image_prompt,
    is_valid_inline_image_prompt,
    load_reference_portrait_image,
    normalize_image_gen_config,
    public_image_gen_config,
    query_image_gen_models,
    render_image_bytes,
    resolve_character_appearance,
    resolve_character_reference_portrait_url,
    strip_non_story_for_image_prompt,
)
from ..services.storage_manager import save_deduplicated_upload

router = APIRouter(prefix="/api/image-gen", tags=["image-gen"])


def _now_iso() -> str:
    return datetime.now(timezone.utc).isoformat()


def _serialize_public_official_image_model(m: OfficialImageModel) -> Dict[str, Any]:
    return {
        "id": m.id,
        "displayName": m.display_name,
        "provider": m.provider or "openai",
        "modelName": m.model_name,
        "defaultSize": m.default_size or "832x1216",
        "pricePerImage": round(float(m.price_per_image or 0.0), 4),
        "sortOrder": int(m.sort_order or 100),
    }


def _load_message_meta(msg: ChatMessageEntity) -> Dict[str, Any]:
    try:
        obj = json.loads(getattr(msg, "meta_json", "") or "{}")
        return obj if isinstance(obj, dict) else {}
    except Exception:
        return {}


class UpdateImageGenConfigRequest(BaseModel):
    channelMode: Optional[str] = None
    officialImageModelId: Optional[str] = None
    customProvider: Optional[str] = None
    customBaseUrl: Optional[str] = None
    customApiKey: Optional[str] = None
    clearCustomApiKey: bool = False
    customModel: Optional[str] = None
    size: Optional[str] = None
    stylePreset: Optional[str] = None
    stylePrefix: Optional[str] = None
    negativePrompt: Optional[str] = None
    promptFormat: Optional[str] = None
    promptWriterMode: Optional[str] = None
    promptWriterSystemPrompt: Optional[str] = None
    promptWriterChannel: Optional[str] = None
    writerBaseUrl: Optional[str] = None
    writerApiKey: Optional[str] = None
    clearWriterApiKey: bool = False
    writerModel: Optional[str] = None
    autoGenerate: Optional[bool] = None
    confirmBeforeGenerate: Optional[bool] = None
    usePortraitReference: Optional[bool] = None
    allowNsfwPrompt: Optional[bool] = None
    sdSteps: Optional[int] = None
    sdCfgScale: Optional[float] = None


class UpdateAppearanceRequest(BaseModel):
    appearancePrompt: str = Field(default="", max_length=800)


class DraftImagePromptRequest(BaseModel):
    chatId: str = ""
    messageId: str = ""
    characterId: str = ""
    # 允许旧版客户端或长剧情携带较长原文，由服务端剥离预设思维链/选项/状态栏后安全裁剪
    sceneText: str = Field(default="", max_length=40000)
    extraInstruction: str = Field(default="", max_length=800)
    referencePortraitUrl: str = Field(default="", max_length=1024)
    usePortraitReference: Optional[bool] = None
    forceRedraft: bool = False
    statusData: Optional[Dict[str, Any]] = None


class GenerateStoryImageRequest(BaseModel):
    chatId: str = ""
    messageId: str = ""
    characterId: str = ""
    prompt: str = Field(default="", max_length=6000)
    negativePrompt: str = Field(default="", max_length=1500)
    sceneText: str = Field(default="", max_length=40000)
    extraInstruction: str = Field(default="", max_length=800)
    size: str = Field(default="", max_length=32)
    channelMode: str = ""  # 可选临时覆盖 official | custom
    officialImageModelId: str = ""
    referencePortraitUrl: str = Field(default="", max_length=1024)
    usePortraitReference: Optional[bool] = None
    statusData: Optional[Dict[str, Any]] = None


class QueryImageGenModelsRequest(BaseModel):
    target: str = Field(default="image", max_length=16)  # image | writer
    provider: str = Field(default="openai", max_length=32)  # openai | chat_image | sd_webui
    baseUrl: str = Field(default="", max_length=512)
    apiKey: str = Field(default="", max_length=1024)


@router.post("/models/query")
async def query_user_image_gen_models(
    req: QueryImageGenModelsRequest,
    current_user: User = Depends(get_current_user),
):
    """根据用户填写的生图或独立写词 API 地址与 Key，直接读取上游可用模型列表。"""
    target = (req.target or "image").strip().lower()
    if target not in {"image", "writer"}:
        target = "image"
    cfg = normalize_image_gen_config(getattr(current_user, "image_gen_config_json", "{}"))
    provider = (req.provider or cfg.get("customProvider") or "openai").strip().lower()
    if target == "writer":
        base_url = req.baseUrl.strip() or str(cfg.get("writerBaseUrl") or "").strip()
        api_key = req.apiKey.strip() or str(cfg.get("writerApiKey") or "").strip()
        if not api_key and base_url and base_url.rstrip("/") == (current_user.custom_llm_base_url or "").strip().rstrip("/"):
            api_key = (current_user.custom_llm_api_key or "").strip()
        provider = "openai"
    else:
        base_url = req.baseUrl.strip() or str(cfg.get("customBaseUrl") or "").strip()
        api_key = req.apiKey.strip() or str(cfg.get("customApiKey") or "").strip()
        if not api_key and base_url and base_url.rstrip("/") == (current_user.custom_llm_base_url or "").strip().rstrip("/"):
            api_key = (current_user.custom_llm_api_key or "").strip()

    return await query_image_gen_models(
        provider=provider,
        base_url=base_url,
        api_key=api_key,
        target=target,
    )


@router.get("/config")
def get_image_gen_config(
    characterId: str = Query(default=""),
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    official_rows = db.scalars(
        select(OfficialImageModel)
        .where(OfficialImageModel.is_enabled.is_(True))
        .order_by(OfficialImageModel.sort_order.asc(), OfficialImageModel.created_at.desc())
    ).all()
    appearance = ""
    current_ref_portrait = ""
    if characterId.strip():
        ch = db.get(Character, characterId.strip())
        if ch and (ch.is_official or ch.owner_id == current_user.id):
            appearance = resolve_character_appearance(current_user, ch)
            current_ref_portrait = resolve_character_reference_portrait_url(ch)

    return {
        "config": public_image_gen_config(getattr(current_user, "image_gen_config_json", "{}")),
        "officialModels": [_serialize_public_official_image_model(m) for m in official_rows],
        "stylePresets": DEFAULT_STYLE_PRESETS,
        "defaultWriterPrompts": {
            "natural": DEFAULT_WRITER_SYSTEM_PROMPT_NATURAL,
            "tags": DEFAULT_WRITER_SYSTEM_PROMPT_TAGS,
        },
        "characterAppearancePrompt": appearance,
        "currentReferencePortraitUrl": current_ref_portrait,
        "walletBalance": round(float(current_user.wallet_balance or 0.0), 4),
    }


@router.put("/config")
def update_image_gen_config(
    req: UpdateImageGenConfigRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    current = normalize_image_gen_config(getattr(current_user, "image_gen_config_json", "{}"))
    patch = req.model_dump(exclude_unset=True)

    for key in (
        "channelMode",
        "officialImageModelId",
        "customProvider",
        "customBaseUrl",
        "customModel",
        "size",
        "stylePreset",
        "stylePrefix",
        "negativePrompt",
        "promptFormat",
        "promptWriterMode",
        "promptWriterSystemPrompt",
        "promptWriterChannel",
        "writerBaseUrl",
        "writerModel",
        "autoGenerate",
        "confirmBeforeGenerate",
        "usePortraitReference",
        "allowNsfwPrompt",
        "sdSteps",
        "sdCfgScale",
    ):
        if key in patch and patch[key] is not None:
            current[key] = patch[key]

    if req.clearCustomApiKey:
        current["customApiKey"] = ""
    elif req.customApiKey is not None and req.customApiKey.strip():
        current["customApiKey"] = req.customApiKey.strip()

    if req.clearWriterApiKey:
        current["writerApiKey"] = ""
    elif req.writerApiKey is not None and req.writerApiKey.strip():
        current["writerApiKey"] = req.writerApiKey.strip()

    normalized = normalize_image_gen_config(current)
    current_user.image_gen_config_json = json.dumps(normalized, ensure_ascii=False)
    db.commit()
    db.refresh(current_user)
    return {"config": public_image_gen_config(current_user.image_gen_config_json)}


@router.put("/characters/{character_id}/appearance")
def update_character_appearance(
    character_id: str,
    req: UpdateAppearanceRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    ch = db.get(Character, character_id)
    if not ch or (not ch.is_official and ch.owner_id != current_user.id):
        raise HTTPException(status_code=404, detail="角色不存在或无权访问")

    clean = req.appearancePrompt.strip()[:800]
    if ch.owner_id == current_user.id and not ch.is_official:
        ch.image_appearance_prompt = clean

    cfg = normalize_image_gen_config(getattr(current_user, "image_gen_config_json", "{}"))
    apps = dict(cfg.get("characterAppearances") or {})
    if clean:
        apps[ch.id] = clean
    else:
        apps.pop(ch.id, None)
    cfg["characterAppearances"] = apps
    current_user.image_gen_config_json = json.dumps(cfg, ensure_ascii=False)
    db.commit()
    return {"characterId": ch.id, "appearancePrompt": clean}


def _collect_story_context(
    db: Session,
    current_user: User,
    *,
    chat_id: str,
    message_id: str,
    character_id: str,
    scene_text: str,
    client_status_data: Optional[Dict[str, Any]] = None,
) -> tuple[Optional[ChatSession], Optional[ChatMessageEntity], Optional[Character], str, str, Optional[Dict[str, Any]]]:
    """分别提取 (session, target_msg, character, current_scene, prior_context, status_data)，
    确保当前目标消息正文完整作为主画面依据，前 1~2 轮仅作紧凑衔接背景，不再把旧剧情混进主画面或截断当前楼层。
    """
    session: Optional[ChatSession] = None
    target_msg: Optional[ChatMessageEntity] = None
    character: Optional[Character] = None
    status_data: Optional[Dict[str, Any]] = None
    prior_parts: List[str] = []
    db_target_scene = ""

    if chat_id.strip():
        cand_session = db.get(ChatSession, chat_id.strip())
        if cand_session and cand_session.user_id == current_user.id:
            session = cand_session
            character = db.get(Character, session.character_id)

            if message_id.strip():
                cand_msg = db.get(ChatMessageEntity, message_id.strip())
                if cand_msg and cand_msg.chat_id == session.id:
                    target_msg = cand_msg
                    recent = db.scalars(
                        select(ChatMessageEntity)
                        .where(
                            ChatMessageEntity.chat_id == session.id,
                            ChatMessageEntity.seq <= target_msg.seq,
                        )
                        .order_by(ChatMessageEntity.seq.desc())
                        .limit(3)
                    ).all()
                    recent = list(reversed(recent))
                else:
                    recent = db.scalars(
                        select(ChatMessageEntity)
                        .where(ChatMessageEntity.chat_id == session.id)
                        .order_by(ChatMessageEntity.seq.desc())
                        .limit(3)
                    ).all()
                    recent = list(reversed(recent))
            else:
                recent = db.scalars(
                    select(ChatMessageEntity)
                    .where(ChatMessageEntity.chat_id == session.id)
                    .order_by(ChatMessageEntity.seq.desc())
                    .limit(3)
                ).all()
                recent = list(reversed(recent))
                if recent:
                    target_msg = recent[-1]

            for idx_m, m in enumerate(recent):
                try:
                    branches = json.loads(m.branches_json or '[""]')
                    idx = max(0, min(len(branches) - 1, int(m.active_branch_index or 0)))
                    raw_txt = str(branches[idx] or "").strip()
                except Exception:
                    raw_txt = ""
                is_target = (target_msg is not None and m.id == target_msg.id) or (
                    target_msg is None and idx_m == len(recent) - 1
                )
                if is_target:
                    db_target_scene = strip_non_story_for_image_prompt(raw_txt, max_chars=1600)
                else:
                    txt = strip_non_story_for_image_prompt(raw_txt, max_chars=260)
                    if txt:
                        role_label = "User" if m.role == "user" else (character.name if character else "Character")
                        prior_parts.append(f"{role_label}: {txt}")
                if m.status_data_json:
                    try:
                        parsed_st = json.loads(m.status_data_json)
                        if isinstance(parsed_st, dict):
                            status_data = parsed_st
                    except Exception:
                        pass
        elif not scene_text.strip() and not character_id.strip():
            raise HTTPException(status_code=404, detail="会话不存在")

    if character is None and character_id.strip():
        ch = db.get(Character, character_id.strip())
        if ch and (ch.is_official or ch.owner_id == current_user.id):
            character = ch

    clean_scene = strip_non_story_for_image_prompt(scene_text, max_chars=1600)
    # 优先使用更完整的当前楼层原文（前端直传或数据库目标楼层），绝不把当前楼层截成 480 字后丢弃全文
    current_scene = clean_scene if len(clean_scene) >= len(db_target_scene) else db_target_scene
    if not current_scene:
        current_scene = clean_scene or db_target_scene
    prior_context = "\n".join(prior_parts)

    # 若客户端附带实时状态栏（例如刚流式完成或未落库楼层），合并补全缺失的时间/地点/心境字段
    if isinstance(client_status_data, dict) and client_status_data:
        merged_status = dict(status_data) if isinstance(status_data, dict) else {}
        for k, v in client_status_data.items():
            if v is not None and str(v).strip() and not str(merged_status.get(k) or "").strip():
                merged_status[k] = v
        status_data = merged_status or status_data

    return session, target_msg, character, current_scene, prior_context, status_data


@router.post("/prompt-draft")
async def draft_story_image_prompt(
    req: DraftImagePromptRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """第 1 阶段：根据当前故事上下文 + 角色外貌锚点生成生图提示词草稿（供预览微调或直接出图）。"""
    _sess, target_msg, character, current_scene, prior_context, status_data = _collect_story_context(
        db,
        current_user,
        chat_id=req.chatId,
        message_id=req.messageId,
        character_id=req.characterId,
        scene_text=req.sceneText,
        client_status_data=req.statusData,
    )
    cfg = normalize_image_gen_config(getattr(current_user, "image_gen_config_json", "{}"))
    if req.usePortraitReference is not None:
        cfg["usePortraitReference"] = bool(req.usePortraitReference)
    resolved_ref_url = (
        resolve_character_reference_portrait_url(character, req.referencePortraitUrl)
        if cfg.get("usePortraitReference", True)
        else ""
    )

    # 仅在用户处于正文内嵌标签模式（inline_tag）且提取的 <img_prompt> 通过英文质量校验时复用；
    # 在独立画师写词模式（separate）下始终调用独立写词模型，避免旧/劣质伴生标签跳过画师写词。
    if (
        cfg.get("promptWriterMode") == "inline_tag"
        and target_msg is not None
        and not req.extraInstruction.strip()
        and not req.forceRedraft
    ):
        meta = _load_message_meta(target_msg)
        inline_p = str(meta.get("inlineImagePrompt") or "").strip()
        if inline_p and is_valid_inline_image_prompt(inline_p):
            appearance = resolve_character_appearance(current_user, character)
            style_prefix = str(cfg.get("stylePrefix") or "").strip()
            parts = [p for p in (style_prefix, appearance, inline_p) if p]
            return {
                "prompt": ", ".join(parts)[:1800],
                "negativePrompt": str(cfg.get("negativePrompt") or "")[:600],
                "appearanceTag": appearance,
                "stylePreset": str(cfg.get("stylePreset") or "anime"),
                "source": "inline_tag",
                "referencePortraitUrl": resolved_ref_url,
            }

    draft = await compose_story_image_prompt(
        db=db,
        user=current_user,
        character=character,
        scene_excerpt=current_scene,
        current_scene=current_scene,
        prior_context=prior_context,
        status_data=status_data,
        extra_instruction=req.extraInstruction,
        cfg_override=cfg,
        reference_portrait_url=resolved_ref_url,
    )
    return draft


@dataclass
class _PreparedImageGenJob:
    user_id: str
    session_id: Optional[str]
    target_message_id: Optional[str]
    character_id: Optional[str]
    excerpt: str
    prior_context: str
    status_data: Optional[Dict[str, Any]]
    cfg: Dict[str, Any]
    extra_instruction: str
    explicit_prompt: str
    explicit_negative: str
    inline_prompt_candidate: str
    appearance_prompt: str
    provider: str
    base_url: str
    api_key: str
    model_name: str
    display_model_label: str
    effective_size: str
    official_model_id: Optional[str]
    price_per_image: float
    use_portrait_reference: bool = True
    reference_portrait_url: str = ""


@dataclass
class _ImageGenTaskState:
    task_id: str
    user_id: str
    chat_id: str = ""
    message_id: str = ""
    status: str = "queued"  # queued | writing_prompt | rendering | saving | done | failed
    stage_text: str = "正在准备剧情插画..."
    prompt: str = ""
    negative_prompt: str = ""
    illustration: Optional[Dict[str, Any]] = None
    cost: float = 0.0
    balance_after: Optional[float] = None
    error: Optional[str] = None
    status_code: int = 200
    created_at_ts: float = 0.0
    finished_at_ts: float = 0.0


_IMAGE_GEN_TASKS: "OrderedDict[str, _ImageGenTaskState]" = OrderedDict()
_ACTIVE_IMAGE_GEN_BG_TASKS: set[asyncio.Task[Any]] = set()
_MAX_STORED_IMAGE_GEN_TASKS = 256
_IMAGE_GEN_TASK_TTL_SECONDS = 1800.0


def _prune_image_gen_tasks() -> None:
    now = time.monotonic()
    expired = [
        tid
        for tid, item in _IMAGE_GEN_TASKS.items()
        if item.finished_at_ts > 0 and (now - item.finished_at_ts) > _IMAGE_GEN_TASK_TTL_SECONDS
    ]
    for tid in expired:
        _IMAGE_GEN_TASKS.pop(tid, None)
    while len(_IMAGE_GEN_TASKS) > _MAX_STORED_IMAGE_GEN_TASKS:
        evicted = False
        for tid, item in list(_IMAGE_GEN_TASKS.items()):
            if item.status in ("done", "failed"):
                _IMAGE_GEN_TASKS.pop(tid, None)
                evicted = True
                break
        if not evicted:
            _IMAGE_GEN_TASKS.popitem(last=False)


def _serialize_image_gen_task(task: _ImageGenTaskState) -> Dict[str, Any]:
    return {
        "taskId": task.task_id,
        "chatId": task.chat_id,
        "messageId": task.message_id,
        "status": task.status,
        "stageText": task.stage_text,
        "prompt": task.prompt,
        "negativePrompt": task.negative_prompt,
        "illustration": task.illustration,
        "cost": task.cost,
        "balanceAfter": task.balance_after,
        "error": task.error,
        "statusCode": task.status_code,
    }


def _make_session_factory(db: Session):
    try:
        bind = db.get_bind()
        if bind is not None:
            return sessionmaker(bind=bind, autoflush=False, autocommit=False)
    except Exception:
        pass
    return SessionLocal


def _prepare_image_gen_job(
    db: Session,
    current_user: User,
    req: GenerateStoryImageRequest,
) -> _PreparedImageGenJob:
    session, target_msg, character, current_scene, prior_context, status_data = _collect_story_context(
        db,
        current_user,
        chat_id=req.chatId,
        message_id=req.messageId,
        character_id=req.characterId,
        scene_text=req.sceneText,
        client_status_data=req.statusData,
    )
    cfg = normalize_image_gen_config(getattr(current_user, "image_gen_config_json", "{}"))

    channel_mode = (req.channelMode or cfg["channelMode"] or "official").strip().lower()
    if channel_mode not in {"official", "custom"}:
        channel_mode = "official"

    official_model: Optional[OfficialImageModel] = None
    provider = "openai"
    base_url = ""
    api_key = ""
    model_name = ""
    display_model_label = ""
    price_per_image = 0.0
    effective_size = req.size.strip() or str(cfg.get("size") or "832x1216")

    if channel_mode == "official":
        wanted_id = req.officialImageModelId.strip() or str(cfg.get("officialImageModelId") or "").strip()
        if wanted_id:
            cand = db.get(OfficialImageModel, wanted_id)
            if cand and cand.is_enabled:
                official_model = cand
        if official_model is None:
            official_model = db.scalars(
                select(OfficialImageModel)
                .where(OfficialImageModel.is_enabled.is_(True))
                .order_by(OfficialImageModel.sort_order.asc(), OfficialImageModel.created_at.desc())
                .limit(1)
            ).first()
        if official_model is None:
            raise HTTPException(
                status_code=400,
                detail="管理员暂未配置官方生图模型，请切换为「自带生图 API」或联系站长在后台添加官方生图模型",
            )
        provider = official_model.provider or "openai"
        base_url = official_model.base_url
        api_key = official_model.api_key or ""
        model_name = official_model.model_name
        display_model_label = official_model.display_name
        if not req.size.strip() and official_model.default_size:
            effective_size = official_model.default_size
        discount = max(0.0, min(1.0, float(getattr(current_user, "discount_rate", 1.0) or 1.0)))
        price_per_image = round(max(0.0, float(official_model.price_per_image or 0.0) * discount), 4)

        if price_per_image > 0:
            try:
                check_user_daily_spend_limit(db, current_user, charge=price_per_image)
            except ValueError as exc:
                raise HTTPException(status_code=403, detail=str(exc))
            if float(current_user.wallet_balance or 0.0) < price_per_image:
                raise HTTPException(
                    status_code=402,
                    detail=f"钱包余额不足（本张插画需 ¥{price_per_image:.2f}，当前余额 ¥{float(current_user.wallet_balance or 0.0):.2f}），请充值或切换自带生图 API",
                )
    else:
        provider = str(cfg.get("customProvider") or "openai")
        base_url = str(cfg.get("customBaseUrl") or "").strip()
        api_key = str(cfg.get("customApiKey") or "").strip()
        model_name = str(cfg.get("customModel") or "").strip()
        display_model_label = model_name or provider
        if not base_url:
            raise HTTPException(
                status_code=400,
                detail="请先在「模型与接口中心 -> 剧情生图」中填写自带生图接口 URL",
            )
        if provider != "sd_webui" and not model_name:
            raise HTTPException(
                status_code=400,
                detail="请先填写生图模型名称（如 gpt-image-1、flux-pro 或 gemini-2.5-flash-image）",
            )

    inline_prompt_candidate = ""
    if (
        cfg.get("promptWriterMode") == "inline_tag"
        and target_msg is not None
        and not req.extraInstruction.strip()
    ):
        cand_inline = str(_load_message_meta(target_msg).get("inlineImagePrompt") or "").strip()
        if cand_inline and is_valid_inline_image_prompt(cand_inline):
            inline_prompt_candidate = cand_inline
    appearance_prompt = resolve_character_appearance(current_user, character)
    use_portrait_reference = (
        bool(req.usePortraitReference)
        if req.usePortraitReference is not None
        else bool(cfg.get("usePortraitReference", True))
    )
    reference_portrait_url = (
        resolve_character_reference_portrait_url(character, req.referencePortraitUrl)
        if use_portrait_reference
        else ""
    )

    return _PreparedImageGenJob(
        user_id=current_user.id,
        session_id=session.id if session is not None else None,
        target_message_id=target_msg.id if target_msg is not None else None,
        character_id=character.id if character is not None else None,
        excerpt=current_scene,
        prior_context=prior_context,
        status_data=status_data,
        cfg=cfg,
        extra_instruction=req.extraInstruction,
        explicit_prompt=req.prompt.strip(),
        explicit_negative=req.negativePrompt.strip(),
        inline_prompt_candidate=inline_prompt_candidate,
        appearance_prompt=appearance_prompt,
        provider=provider,
        base_url=base_url,
        api_key=api_key,
        model_name=model_name,
        display_model_label=display_model_label,
        effective_size=effective_size,
        official_model_id=official_model.id if official_model is not None else None,
        price_per_image=price_per_image,
        use_portrait_reference=use_portrait_reference,
        reference_portrait_url=reference_portrait_url,
    )


async def _execute_prepared_image_gen_job(
    job: _PreparedImageGenJob,
    session_factory,
    *,
    on_stage: Optional[Callable[[str, str], None]] = None,
    on_prompt_ready: Optional[Callable[[str, str], None]] = None,
) -> Dict[str, Any]:
    settings = get_settings()
    upload_dir = Path(settings.upload_dir)
    ref_image: Optional[tuple[bytes, str]] = None
    if job.use_portrait_reference and job.reference_portrait_url:
        ref_image = await load_reference_portrait_image(
            job.reference_portrait_url,
            upload_dir=upload_dir,
        )

    final_prompt = job.explicit_prompt
    final_negative = job.explicit_negative or str(job.cfg.get("negativePrompt") or "")
    prompt_source = "manual"

    if not final_prompt:
        if job.inline_prompt_candidate:
            style_prefix = str(job.cfg.get("stylePrefix") or "").strip()
            final_prompt = ", ".join(
                p for p in (style_prefix, job.appearance_prompt, job.inline_prompt_candidate) if p
            )[:1800]
            prompt_source = "inline_tag"
        else:
            if on_stage is not None:
                on_stage("writing_prompt", "正在结合当前立绘与剧情构思生图提示词...")
            with session_factory() as stage1_db:
                stage1_user = stage1_db.get(User, job.user_id)
                if stage1_user is None:
                    raise HTTPException(status_code=401, detail="用户不存在")
                stage1_char = stage1_db.get(Character, job.character_id) if job.character_id else None
                stage1_cfg = {**job.cfg, "usePortraitReference": job.use_portrait_reference}
                draft = await compose_story_image_prompt(
                    db=stage1_db,
                    user=stage1_user,
                    character=stage1_char,
                    scene_excerpt=job.excerpt,
                    current_scene=job.excerpt,
                    prior_context=job.prior_context,
                    status_data=job.status_data,
                    extra_instruction=job.extra_instruction,
                    cfg_override=stage1_cfg,
                    reference_portrait_url=job.reference_portrait_url,
                    reference_image=ref_image,
                )
            final_prompt = draft["prompt"]
            if not job.explicit_negative:
                final_negative = draft["negativePrompt"]
            prompt_source = draft["source"]

    if on_prompt_ready is not None:
        on_prompt_ready(final_prompt, final_negative)

    if on_stage is not None:
        on_stage("rendering", f"正在调用 {job.display_model_label} 绘制剧情插画...")

    try:
        img_bytes, suffix = await render_image_bytes(
            provider=job.provider,
            base_url=job.base_url,
            api_key=job.api_key,
            model_name=job.model_name,
            prompt=final_prompt,
            negative_prompt=final_negative,
            size=job.effective_size,
            sd_steps=int(job.cfg.get("sdSteps", 24)),
            sd_cfg_scale=float(job.cfg.get("sdCfgScale", 7.0)),
            reference_image=ref_image,
        )
    except HTTPException:
        raise
    except Exception as exc:
        raise HTTPException(status_code=502, detail=str(exc))

    if on_stage is not None:
        on_stage("saving", "插画绘制完成，正在保存...")

    saved_url, _ = save_deduplicated_upload(
        upload_dir,
        prefix="cg",
        suffix=suffix,
        data=img_bytes,
        url_prefix="/uploads",
    )

    illustration: Dict[str, Any] = {
        "id": f"cg_{uuid.uuid4().hex[:12]}",
        "url": saved_url,
        "prompt": final_prompt,
        "negativePrompt": final_negative,
        "model": job.display_model_label,
        "provider": job.provider,
        "size": job.effective_size,
        "cost": job.price_per_image if job.official_model_id is not None else 0.0,
        "promptSource": prompt_source,
        "referencePortraitUrl": job.reference_portrait_url if ref_image is not None else "",
        "createdAt": _now_iso(),
    }

    with session_factory() as commit_db:
        fresh_user = commit_db.get(User, job.user_id)
        if fresh_user is None:
            raise HTTPException(status_code=401, detail="用户不存在")

        charged_cost = 0.0
        if job.official_model_id is not None and job.price_per_image > 0:
            before_bal = float(fresh_user.wallet_balance or 0.0)
            if before_bal < job.price_per_image:
                raise HTTPException(status_code=402, detail="钱包余额不足，扣费未完成")
            after_bal = round(before_bal - job.price_per_image, 6)
            fresh_user.wallet_balance = after_bal
            charged_cost = job.price_per_image
            tx = WalletTransaction(
                user_id=fresh_user.id,
                tx_type="usage",
                amount=-job.price_per_image,
                balance_after=after_bal,
                description=f"官方生图模型 · {job.display_model_label} ({job.effective_size})",
                official_model_id=job.official_model_id,
                model_name=job.model_name,
            )
            commit_db.add(tx)

        if job.session_id is not None and job.target_message_id is not None:
            fresh_msg = commit_db.get(ChatMessageEntity, job.target_message_id)
            if fresh_msg is not None and fresh_msg.chat_id == job.session_id:
                meta = _load_message_meta(fresh_msg)
                items = meta.get("illustrations")
                if not isinstance(items, list):
                    items = []
                items.append(illustration)
                meta["illustrations"] = items[-6:]
                fresh_msg.meta_json = json.dumps(meta, ensure_ascii=False)

        commit_db.commit()
        commit_db.refresh(fresh_user)
        balance_after = round(float(fresh_user.wallet_balance or 0.0), 4)

    return {
        "illustration": illustration,
        "prompt": final_prompt,
        "negativePrompt": final_negative,
        "cost": charged_cost,
        "balanceAfter": balance_after,
    }


async def _run_image_gen_task(
    task: _ImageGenTaskState,
    job: _PreparedImageGenJob,
    session_factory,
) -> None:
    def _set_stage(st: str, text: str) -> None:
        task.status = st
        task.stage_text = text

    def _set_prompt(prompt: str, negative_prompt: str) -> None:
        task.prompt = prompt
        task.negative_prompt = negative_prompt

    try:
        result = await _execute_prepared_image_gen_job(
            job,
            session_factory,
            on_stage=_set_stage,
            on_prompt_ready=_set_prompt,
        )
        task.illustration = result["illustration"]
        task.prompt = result["prompt"]
        task.negative_prompt = result["negativePrompt"]
        task.cost = float(result["cost"] or 0.0)
        task.balance_after = result["balanceAfter"]
        task.status = "done"
        task.stage_text = "剧情插画已生成"
        task.status_code = 200
    except HTTPException as exc:
        task.status = "failed"
        task.error = str(exc.detail or "剧情生图失败")
        task.stage_text = task.error
        task.status_code = int(exc.status_code or 502)
    except Exception as exc:
        task.status = "failed"
        task.error = str(exc) or "剧情生图失败"
        task.stage_text = task.error
        task.status_code = 502
    finally:
        task.finished_at_ts = time.monotonic()
        _prune_image_gen_tasks()


@router.post("/tasks")
async def create_story_image_task(
    req: GenerateStoryImageRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """异步创建剧情插画生图任务：立即返回 taskId（<50ms），彻底规避 Cloudflare/Nginx 同步长耗时 520/524 超时。"""
    job = _prepare_image_gen_job(db, current_user, req)
    session_factory = _make_session_factory(db)
    try:
        db.rollback()
    except Exception:
        pass

    _prune_image_gen_tasks()
    task = _ImageGenTaskState(
        task_id=f"imgtask_{uuid.uuid4().hex[:16]}",
        user_id=current_user.id,
        chat_id=job.session_id or req.chatId.strip(),
        message_id=job.target_message_id or req.messageId.strip(),
        status="queued",
        stage_text="已提交生图任务，正在准备剧情画面...",
        created_at_ts=time.monotonic(),
    )
    _IMAGE_GEN_TASKS[task.task_id] = task
    bg = asyncio.create_task(_run_image_gen_task(task, job, session_factory))
    _ACTIVE_IMAGE_GEN_BG_TASKS.add(bg)
    bg.add_done_callback(_ACTIVE_IMAGE_GEN_BG_TASKS.discard)
    return _serialize_image_gen_task(task)


@router.get("/tasks/{task_id}")
def get_story_image_task(
    task_id: str,
    response: Response,
    current_user: User = Depends(get_current_user),
):
    """查询异步剧情生图任务状态与最终生成的插画数据（单次 <10ms）。"""
    response.headers["Cache-Control"] = "no-store"
    task = _IMAGE_GEN_TASKS.get(task_id.strip())
    if task is None or task.user_id != current_user.id:
        raise HTTPException(status_code=404, detail="生图任务不存在或已过期")
    return _serialize_image_gen_task(task)


@router.post("/generate")
async def generate_story_image(
    req: GenerateStoryImageRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """第 2 阶段（同步兼容入口）：将提示词喂入生图模型，落盘保存并绑定到对应剧情消息。"""
    job = _prepare_image_gen_job(db, current_user, req)
    session_factory = _make_session_factory(db)
    try:
        db.rollback()
    except Exception:
        pass
    return await _execute_prepared_image_gen_job(job, session_factory)


@router.delete("/chats/{chat_id}/messages/{message_id}/illustrations/{illustration_id}")
def delete_message_illustration(
    chat_id: str,
    message_id: str,
    illustration_id: str,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    session = db.get(ChatSession, chat_id)
    if not session or session.user_id != current_user.id:
        raise HTTPException(status_code=404, detail="会话不存在")
    msg = db.get(ChatMessageEntity, message_id)
    if not msg or msg.chat_id != session.id:
        raise HTTPException(status_code=404, detail="消息不存在")

    meta = _load_message_meta(msg)
    items = meta.get("illustrations")
    if not isinstance(items, list):
        return {"deleted": False, "illustrations": []}
    remaining = [it for it in items if isinstance(it, dict) and str(it.get("id")) != illustration_id]
    meta["illustrations"] = remaining
    msg.meta_json = json.dumps(meta, ensure_ascii=False)
    db.commit()
    return {"deleted": len(remaining) != len(items), "illustrations": remaining}
