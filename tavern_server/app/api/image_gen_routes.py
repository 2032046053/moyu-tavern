"""墨屿酒馆 · 剧情插画与生图提示词模块路由（/api/image-gen/*）。"""
from __future__ import annotations

from datetime import datetime, timezone
import json
from pathlib import Path
from typing import Any, Dict, List, Optional
import uuid

from fastapi import APIRouter, Depends, HTTPException, Query
from pydantic import BaseModel, Field
from sqlalchemy import select
from sqlalchemy.orm import Session

from ..core.config import get_settings
from ..core.database import get_db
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
    normalize_image_gen_config,
    public_image_gen_config,
    query_image_gen_models,
    render_image_bytes,
    resolve_character_appearance,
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
    extraInstruction: str = Field(default="", max_length=320)


class GenerateStoryImageRequest(BaseModel):
    chatId: str = ""
    messageId: str = ""
    characterId: str = ""
    prompt: str = Field(default="", max_length=2000)
    negativePrompt: str = Field(default="", max_length=600)
    sceneText: str = Field(default="", max_length=40000)
    extraInstruction: str = Field(default="", max_length=320)
    size: str = Field(default="", max_length=32)
    channelMode: str = ""  # 可选临时覆盖 official | custom
    officialImageModelId: str = ""


class QueryImageGenModelsRequest(BaseModel):
    target: str = Field(default="image", max_length=16)  # image | writer
    provider: str = Field(default="openai", max_length=32)  # openai | chat_image | sd_webui
    baseUrl: str = Field(default="", max_length=256)
    apiKey: str = Field(default="", max_length=256)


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
    if characterId.strip():
        ch = db.get(Character, characterId.strip())
        if ch and (ch.is_official or ch.owner_id == current_user.id):
            appearance = resolve_character_appearance(current_user, ch)

    return {
        "config": public_image_gen_config(getattr(current_user, "image_gen_config_json", "{}")),
        "officialModels": [_serialize_public_official_image_model(m) for m in official_rows],
        "stylePresets": DEFAULT_STYLE_PRESETS,
        "defaultWriterPrompts": {
            "natural": DEFAULT_WRITER_SYSTEM_PROMPT_NATURAL,
            "tags": DEFAULT_WRITER_SYSTEM_PROMPT_TAGS,
        },
        "characterAppearancePrompt": appearance,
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
) -> tuple[Optional[ChatSession], Optional[ChatMessageEntity], Optional[Character], str, Optional[Dict[str, Any]]]:
    session: Optional[ChatSession] = None
    target_msg: Optional[ChatMessageEntity] = None
    character: Optional[Character] = None
    status_data: Optional[Dict[str, Any]] = None
    excerpt_parts: List[str] = []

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
                        .limit(4)
                    ).all()
                    recent = list(reversed(recent))
                else:
                    # 开场白 / 尚未落库的临时消息 ID：宽容回退到会话最近消息 + scene_text，绝不直接报 404
                    recent = db.scalars(
                        select(ChatMessageEntity)
                        .where(ChatMessageEntity.chat_id == session.id)
                        .order_by(ChatMessageEntity.seq.desc())
                        .limit(4)
                    ).all()
                    recent = list(reversed(recent))
            else:
                recent = db.scalars(
                    select(ChatMessageEntity)
                    .where(ChatMessageEntity.chat_id == session.id)
                    .order_by(ChatMessageEntity.seq.desc())
                    .limit(4)
                ).all()
                recent = list(reversed(recent))
                if recent:
                    target_msg = recent[-1]

            for m in recent:
                try:
                    branches = json.loads(m.branches_json or '[""]')
                    idx = max(0, min(len(branches) - 1, int(m.active_branch_index or 0)))
                    raw_txt = str(branches[idx] or "").strip()
                except Exception:
                    raw_txt = ""
                txt = strip_non_story_for_image_prompt(raw_txt, max_chars=480)
                if txt:
                    role_label = "User" if m.role == "user" else (character.name if character else "Character")
                    excerpt_parts.append(f"{role_label}: {txt}")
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

    clean_scene = strip_non_story_for_image_prompt(scene_text, max_chars=1800)
    if clean_scene:
        # 避免与数据库最后一条已清洗的剧情消息重复拼接
        if not excerpt_parts or clean_scene[:120] not in excerpt_parts[-1]:
            excerpt_parts.append(clean_scene)

    return session, target_msg, character, "\n".join(excerpt_parts), status_data


@router.post("/prompt-draft")
async def draft_story_image_prompt(
    req: DraftImagePromptRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """第 1 阶段：根据当前故事上下文 + 角色外貌锚点生成生图提示词草稿（供预览微调或直接出图）。"""
    _sess, target_msg, character, excerpt, status_data = _collect_story_context(
        db,
        current_user,
        chat_id=req.chatId,
        message_id=req.messageId,
        character_id=req.characterId,
        scene_text=req.sceneText,
    )
    cfg = normalize_image_gen_config(getattr(current_user, "image_gen_config_json", "{}"))

    # 若正文内嵌标签模式已为该消息提取了 <img_prompt> 且未要求额外重改，可直接作为高速初稿返回
    if target_msg is not None and not req.extraInstruction.strip():
        meta = _load_message_meta(target_msg)
        inline_p = str(meta.get("inlineImagePrompt") or "").strip()
        if inline_p:
            appearance = resolve_character_appearance(current_user, character)
            style_prefix = str(cfg.get("stylePrefix") or "").strip()
            parts = [p for p in (style_prefix, appearance, inline_p) if p]
            return {
                "prompt": ", ".join(parts)[:1800],
                "negativePrompt": str(cfg.get("negativePrompt") or "")[:600],
                "appearanceTag": appearance,
                "stylePreset": str(cfg.get("stylePreset") or "anime"),
                "source": "inline_tag",
            }

    draft = await compose_story_image_prompt(
        db=db,
        user=current_user,
        character=character,
        scene_excerpt=excerpt,
        status_data=status_data,
        extra_instruction=req.extraInstruction,
        cfg_override=cfg,
    )
    return draft


@router.post("/generate")
async def generate_story_image(
    req: GenerateStoryImageRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """第 2 阶段（含全自动 1+2 管线）：将提示词喂入生图模型，落盘保存并绑定到对应剧情消息。"""
    session, target_msg, character, excerpt, status_data = _collect_story_context(
        db,
        current_user,
        chat_id=req.chatId,
        message_id=req.messageId,
        character_id=req.characterId,
        scene_text=req.sceneText,
    )
    cfg = normalize_image_gen_config(getattr(current_user, "image_gen_config_json", "{}"))

    # 解析生图通道（官方按张钱包扣费 vs 玩家自带 API）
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
            limit_err = check_user_daily_spend_limit(db, current_user)
            if limit_err:
                raise HTTPException(status_code=403, detail=limit_err)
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

    # 若未显式传入 prompt，则自动执行第 1 阶段写词
    final_prompt = req.prompt.strip()
    final_negative = req.negativePrompt.strip() or str(cfg.get("negativePrompt") or "")
    prompt_source = "manual"
    if not final_prompt:
        if target_msg is not None and not req.extraInstruction.strip():
            inline_p = str(_load_message_meta(target_msg).get("inlineImagePrompt") or "").strip()
            if inline_p:
                appearance = resolve_character_appearance(current_user, character)
                style_prefix = str(cfg.get("stylePrefix") or "").strip()
                final_prompt = ", ".join(p for p in (style_prefix, appearance, inline_p) if p)[:1800]
                prompt_source = "inline_tag"
        if not final_prompt:
            draft = await compose_story_image_prompt(
                db=db,
                user=current_user,
                character=character,
                scene_excerpt=excerpt,
                status_data=status_data,
                extra_instruction=req.extraInstruction,
                cfg_override=cfg,
            )
            final_prompt = draft["prompt"]
            if not req.negativePrompt.strip():
                final_negative = draft["negativePrompt"]
            prompt_source = draft["source"]

    # 释放外层读事务，避免长耗时生图 HTTP 请求持有 SQLite 读锁
    try:
        db.rollback()
    except Exception:
        pass

    try:
        img_bytes, suffix = await render_image_bytes(
            provider=provider,
            base_url=base_url,
            api_key=api_key,
            model_name=model_name,
            prompt=final_prompt,
            negative_prompt=final_negative,
            size=effective_size,
            sd_steps=int(cfg.get("sdSteps", 24)),
            sd_cfg_scale=float(cfg.get("sdCfgScale", 7.0)),
        )
    except Exception as exc:
        raise HTTPException(status_code=502, detail=str(exc))

    settings = get_settings()
    upload_dir = Path(settings.upload_dir)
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
        "model": display_model_label,
        "provider": provider,
        "size": effective_size,
        "cost": price_per_image if official_model is not None else 0.0,
        "promptSource": prompt_source,
        "createdAt": _now_iso(),
    }

    # 重新加载需要写入的用户与消息实体，执行原子扣费与落库
    fresh_user = db.get(User, current_user.id)
    if fresh_user is None:
        raise HTTPException(status_code=401, detail="用户不存在")

    charged_cost = 0.0
    if official_model is not None and price_per_image > 0:
        before_bal = float(fresh_user.wallet_balance or 0.0)
        if before_bal < price_per_image:
            raise HTTPException(status_code=402, detail="钱包余额不足，扣费未完成")
        after_bal = round(before_bal - price_per_image, 6)
        fresh_user.wallet_balance = after_bal
        charged_cost = price_per_image
        tx = WalletTransaction(
            user_id=fresh_user.id,
            tx_type="usage",
            amount=-price_per_image,
            balance_after=after_bal,
            description=f"官方生图模型 · {display_model_label} ({effective_size})",
            official_model_id=official_model.id,
            model_name=model_name,
        )
        db.add(tx)

    if session is not None and target_msg is not None:
        fresh_msg = db.get(ChatMessageEntity, target_msg.id)
        if fresh_msg is not None and fresh_msg.chat_id == session.id:
            meta = _load_message_meta(fresh_msg)
            items = meta.get("illustrations")
            if not isinstance(items, list):
                items = []
            items.append(illustration)
            meta["illustrations"] = items[-6:]
            fresh_msg.meta_json = json.dumps(meta, ensure_ascii=False)

    db.commit()
    db.refresh(fresh_user)

    return {
        "illustration": illustration,
        "prompt": final_prompt,
        "negativePrompt": final_negative,
        "cost": charged_cost,
        "balanceAfter": round(float(fresh_user.wallet_balance or 0.0), 4),
    }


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
