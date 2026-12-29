"""墨屿酒馆 · 原生结构化记忆工坊、上下文压缩与 AI 语义世界书全套 API 路由（P0 + P1 + P2）。"""

from __future__ import annotations

from datetime import datetime, timezone
import json
from typing import Any, Dict, List, Optional

from fastapi import APIRouter, Depends, HTTPException
from pydantic import BaseModel, Field
from sqlalchemy import delete, select
from sqlalchemy.orm import Session

from ..core.database import get_db
from ..core.security import get_current_user
from ..engine.agent_worldbook import (
    build_entry_composite_key,
    filter_agent_candidates,
    is_green_light_entry,
    normalize_agent_worldbook_config,
    skillize_entries_batch,
)
from ..engine.memory_vault import (
    RECALL_MODES,
    RECALL_MODE_META,
    export_memory_checkpoint,
    mask_memory_aux_config,
    merge_memory_aux_config,
    normalize_custom_tables,
    normalize_memory_aux_config,
    normalize_memory_db_config,
    serialize_memory_entry,
)
from ..engine.model_context import estimate_text_tokens
from ..models.entities import (
    Character,
    ChatMemoryEntry,
    ChatMessageEntity,
    ChatSession,
    OfficialModel,
    User,
    WorldbookPackage,
)
from ..services.memory_service import (
    backfill_memory_for_mode,
    build_vector_embeddings_for_session,
    compress_chat_context_for_plugins,
    extract_memory_for_range,
    fetch_external_embeddings,
    fetch_external_rerank,
    get_active_worldline_id,
    load_session_memory_entries,
    resolve_aux_llm_target,
    run_aux_llm_completion,
    set_messages_hidden_state,
)
from .chat_routes import _collect_candidate_lore_entries

router = APIRouter(prefix="/api", tags=["memory-vault"])


def _now() -> datetime:
    return datetime.now(timezone.utc)


def _owned_session(db: Session, user: User, chat_id: str) -> tuple[ChatSession, Character]:
    session = db.get(ChatSession, chat_id)
    if not session or session.user_id != user.id:
        raise HTTPException(status_code=404, detail="会话不存在")
    character = db.get(Character, session.character_id)
    if not character:
        raise HTTPException(status_code=404, detail="角色不存在")
    return session, character


def _session_message_stats(db: Session, chat_id: str) -> Dict[str, int]:
    rows = list(
        db.scalars(
            select(ChatMessageEntity)
            .where(ChatMessageEntity.chat_id == chat_id)
            .order_by(ChatMessageEntity.seq.asc())
        ).all()
    )
    hidden_cnt = 0
    total_tokens = 0
    hidden_tokens = 0
    for r in rows:
        try:
            br = json.loads(r.branches_json or '[""]')
            idx = max(0, min(int(r.active_branch_index or 0), len(br) - 1)) if isinstance(br, list) and br else 0
            txt = str(br[idx] or "") if isinstance(br, list) and br else ""
        except Exception:
            txt = ""
        tok = estimate_text_tokens(txt)
        total_tokens += tok
        try:
            meta = json.loads(r.meta_json or "{}")
            is_h = bool(isinstance(meta, dict) and meta.get("is_hidden", False))
        except Exception:
            is_h = False
        if is_h:
            hidden_cnt += 1
            hidden_tokens += tok
    return {
        "totalMessages": len(rows),
        "hiddenMessages": hidden_cnt,
        "visibleMessages": max(0, len(rows) - hidden_cnt),
        "totalHistoryTokens": total_tokens,
        "hiddenHistoryTokens": hidden_tokens,
        "activeHistoryTokens": max(0, total_tokens - hidden_tokens),
    }


# ─────────────────────── 1. 用户级记忆辅助模型 & 向量/重排配置 ───────────────────────


class MemoryAuxConfigUpdateRequest(BaseModel):
    defaultRecallMode: Optional[str] = None
    extractModel: Optional[Dict[str, Any]] = None
    recallModel: Optional[Dict[str, Any]] = None
    embedding: Optional[Dict[str, Any]] = None
    rerank: Optional[Dict[str, Any]] = None


class MemoryAuxTestRequest(BaseModel):
    target: str = Field(default="extract")  # extract | recall | embedding | rerank


@router.get("/memory/aux-config")
def get_memory_aux_config(
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    cfg = normalize_memory_aux_config(getattr(current_user, "memory_aux_config_json", "{}"))
    saved_models: List[Dict[str, Any]] = []
    try:
        raw_saved = json.loads(getattr(current_user, "saved_llm_models_json", "[]") or "[]")
        if isinstance(raw_saved, list):
            for item in raw_saved:
                if isinstance(item, dict) and item.get("enabled", True) is not False and str(item.get("id") or "").strip():
                    saved_models.append({
                        "id": str(item["id"]),
                        "name": str(item.get("name") or item.get("model") or "已保存模型"),
                        "model": str(item.get("model") or ""),
                    })
    except Exception:
        pass
    official_rows = list(
        db.scalars(
            select(OfficialModel)
            .where(OfficialModel.is_enabled.is_(True))
            .order_by(OfficialModel.sort_order.asc())
        ).all()
    )
    official_models = [
        {"id": om.id, "displayName": om.display_name, "modelName": om.model_name}
        for om in official_rows
    ]
    return {
        "config": mask_memory_aux_config(cfg),
        "recallModes": RECALL_MODE_META,
        "savedModels": saved_models,
        "officialModels": official_models,
    }


@router.put("/memory/aux-config")
def update_memory_aux_config(
    req: MemoryAuxConfigUpdateRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    patch = req.model_dump(exclude_none=True)
    merged = merge_memory_aux_config(getattr(current_user, "memory_aux_config_json", "{}"), patch)
    current_user.memory_aux_config_json = json.dumps(merged, ensure_ascii=False)
    db.commit()
    return {
        "ok": True,
        "config": mask_memory_aux_config(merged),
    }


@router.post("/memory/aux-config/test")
async def test_memory_aux_config(
    req: MemoryAuxTestRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    target = (req.target or "extract").strip().lower()
    cfg = normalize_memory_aux_config(getattr(current_user, "memory_aux_config_json", "{}"))

    if target == "embedding":
        vecs = await fetch_external_embeddings(["墨屿酒馆记忆系统连通测试"], cfg["embedding"], timeout_sec=15.0)
        if not vecs:
            raise HTTPException(status_code=400, detail="Embedding 接口测试失败，请检查地址、API Key 和模型名并确认已开启开关")
        return {"ok": True, "target": "embedding", "dimensions": len(vecs[0]), "message": f"Embedding 连通成功（维度 {len(vecs[0])}）"}

    if target == "rerank":
        rr = await fetch_external_rerank(
            "银色钥匙与钟楼秘密",
            ["我们在钟楼顶层发现了刻着月亮纹章的银钥匙。", "今天晚饭吃了草莓蛋糕。"],
            cfg["rerank"],
            top_n=2,
            timeout_sec=15.0,
        )
        if not rr:
            raise HTTPException(status_code=400, detail="Rerank 接口测试失败，请检查地址、API Key 和模型名并确认已开启开关")
        return {"ok": True, "target": "rerank", "topIndex": rr[0][0], "topScore": rr[0][1], "message": f"Rerank 连通成功（Top1 得分 {rr[0][1]}）"}

    purpose = "recall" if target in ("recall", "agent") else "extract"
    user_snap, model_snap, label = resolve_aux_llm_target(db, current_user, purpose=purpose)
    if user_snap is None:
        raise HTTPException(status_code=400, detail="尚未配置可用的辅助模型或主连接密钥")
    try:
        raw, _ = await run_aux_llm_completion(
            user_id=current_user.id,
            user_snapshot=user_snap,
            model_snapshot=model_snap,
            messages=[
                {"role": "system", "content": "请仅回复 JSON: {\"ok\": true}"},
                {"role": "user", "content": "ping"},
            ],
            temperature=0.0,
            max_tokens=32,
            timeout_sec=20.0,
        )
        return {"ok": True, "target": purpose, "model": label, "reply": raw[:80], "message": f"{label} 连通成功"}
    except Exception as exc:
        raise HTTPException(status_code=502, detail=f"{label} 调用失败：{exc}") from exc


# ─────────────────────── 2. 会话级结构化记忆工坊 & 上下文压缩 ───────────────────────


class MemoryVaultConfigUpdateRequest(BaseModel):
    recallMode: Optional[str] = None
    setAsDefault: bool = False
    autoExtract: Optional[bool] = None
    extractInterval: Optional[int] = Field(default=None, ge=1, le=20)
    skipLatestTurns: Optional[int] = Field(default=None, ge=0, le=5)
    batchTurns: Optional[int] = Field(default=None, ge=1, le=10)
    recallTopK: Optional[int] = Field(default=None, ge=5, le=40)
    classicKeepRecent: Optional[int] = Field(default=None, ge=5, le=40)
    hybridMinScore: Optional[float] = Field(default=None, ge=0.0, le=0.9)
    hybridMmrLambda: Optional[float] = Field(default=None, ge=0.2, le=1.0)
    crossfireThreshold: Optional[int] = Field(default=None, ge=30, le=1000)
    crossfireRecentKeep: Optional[int] = Field(default=None, ge=10, le=120)
    compactContextEnabled: Optional[bool] = None
    compactKeepRecentMessages: Optional[int] = Field(default=None, ge=2, le=60)
    reservePluginTokens: Optional[int] = Field(default=None, ge=0, le=64000)
    macroSummary: Optional[str] = None
    extractTagsInclude: Optional[List[str]] = None
    extractTagsExclude: Optional[List[str]] = None


class MemoryEntryCreateRequest(BaseModel):
    title: str = Field(min_length=1, max_length=160)
    summary: str = Field(min_length=1, max_length=2000)
    recallTags: List[str] = Field(default_factory=list)
    entities: List[str] = Field(default_factory=list)
    importance: int = Field(default=3, ge=1, le=5)
    locked: bool = False
    sourceStartSeq: int = 0
    sourceEndSeq: int = 0


class MemoryEntryUpdateRequest(BaseModel):
    title: Optional[str] = Field(default=None, min_length=1, max_length=160)
    summary: Optional[str] = Field(default=None, min_length=1, max_length=2000)
    recallTags: Optional[List[str]] = None
    entities: Optional[List[str]] = None
    importance: Optional[int] = Field(default=None, ge=1, le=5)
    locked: Optional[bool] = None
    archivedInMacro: Optional[bool] = None


class MemoryTablesUpdateRequest(BaseModel):
    tables: List[Dict[str, Any]] = Field(default_factory=list)


class MemoryExtractRequest(BaseModel):
    startSeq: Optional[int] = None
    endSeq: Optional[int] = None
    useLlm: bool = True
    respectSkipLatest: bool = False


class MemoryBackfillRequest(BaseModel):
    targetMode: str = Field(default="hybrid")
    forceRebuild: bool = False


class CompressContextRequest(BaseModel):
    keepRecentMessages: int = Field(default=8, ge=2, le=60)
    reservePluginTokens: Optional[int] = Field(default=None, ge=0, le=64000)
    useLlm: bool = True
    enableCompactMode: bool = True


class HideRangeRequest(BaseModel):
    startIndex: int = Field(default=0, ge=0)
    endIndex: int = Field(default=0, ge=0)
    hidden: bool = True
    bySeq: bool = False


class ImportCheckpointRequest(BaseModel):
    checkpoint: Dict[str, Any]
    replaceExisting: bool = True


@router.get("/chats/{chat_id}/memory-vault")
def get_chat_memory_vault(
    chat_id: str,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    session, character = _owned_session(db, current_user, chat_id)
    aux = normalize_memory_aux_config(getattr(current_user, "memory_aux_config_json", "{}"))
    config = normalize_memory_db_config(
        getattr(session, "memory_db_json", "{}"),
        default_recall_mode=aux.get("defaultRecallMode", "hybrid"),
    )
    wl_id = get_active_worldline_id(session)
    entries = [serialize_memory_entry(r) for r in load_session_memory_entries(db, session.id, wl_id)]
    missing_tags = sum(1 for e in entries if not e["recallTags"])
    missing_embeddings = sum(1 for e in entries if not e["hasEmbedding"])
    unarchived_count = sum(1 for e in entries if not e["archivedInMacro"])
    msg_stats = _session_message_stats(db, session.id)
    return {
        "chatId": session.id,
        "characterId": character.id,
        "characterName": character.name,
        "worldlineId": wl_id,
        "defaultRecallMode": aux.get("defaultRecallMode", "hybrid"),
        "recallModes": RECALL_MODE_META,
        "config": config,
        "entries": entries,
        "stats": {
            **msg_stats,
            "entryCount": len(entries),
            "missingRecallTagsCount": missing_tags,
            "missingEmbeddingsCount": missing_embeddings,
            "unarchivedEntriesCount": unarchived_count,
        },
    }


@router.put("/chats/{chat_id}/memory-vault/config")
def update_chat_memory_vault_config(
    chat_id: str,
    req: MemoryVaultConfigUpdateRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    session, _character = _owned_session(db, current_user, chat_id)
    aux = normalize_memory_aux_config(getattr(current_user, "memory_aux_config_json", "{}"))
    config = normalize_memory_db_config(
        getattr(session, "memory_db_json", "{}"),
        default_recall_mode=aux.get("defaultRecallMode", "hybrid"),
    )
    prev_mode = config["recallMode"]
    patch = req.model_dump(exclude_none=True, exclude={"setAsDefault"})
    if "recallMode" in patch and str(patch["recallMode"]).strip().lower() not in RECALL_MODES:
        raise HTTPException(status_code=400, detail="不支持的召回模式")
    config.update(patch)
    config = normalize_memory_db_config(config, default_recall_mode=aux.get("defaultRecallMode", "hybrid"))

    # 从经典表格模式切出时，恢复所有旧纪要可见（保留大总结字段供切回复用）
    wl_id = get_active_worldline_id(session)
    if prev_mode == "classic" and config["recallMode"] != "classic":
        rows = load_session_memory_entries(db, session.id, wl_id)
        for r in rows:
            if r.archived_in_macro:
                r.archived_in_macro = False
                r.updated_at = _now()

    if req.setAsDefault:
        aux["defaultRecallMode"] = config["recallMode"]
        current_user.memory_aux_config_json = json.dumps(aux, ensure_ascii=False)

    session.memory_db_json = json.dumps(config, ensure_ascii=False)
    session.memory_version += 1
    db.commit()

    entries = [serialize_memory_entry(r) for r in load_session_memory_entries(db, session.id, wl_id)]
    needs_backfill = False
    if config["recallMode"] == "hybrid":
        needs_backfill = any(not e["recallTags"] for e in entries)
    elif config["recallMode"] == "classic":
        needs_backfill = sum(1 for e in entries if not e["archivedInMacro"]) > config["classicKeepRecent"]
    elif config["recallMode"] in ("vector", "crossfire"):
        needs_backfill = bool(aux["embedding"].get("enabled")) and any(not e["hasEmbedding"] for e in entries)

    return {
        "ok": True,
        "config": config,
        "defaultRecallMode": aux["defaultRecallMode"],
        "needsBackfill": needs_backfill,
    }


@router.post("/chats/{chat_id}/memory-vault/entries")
def create_chat_memory_entry(
    chat_id: str,
    req: MemoryEntryCreateRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    session, _ = _owned_session(db, current_user, chat_id)
    wl_id = get_active_worldline_id(session)
    existing = load_session_memory_entries(db, session.id, wl_id)
    next_idx = max((int(r.entry_index or 0) for r in existing), default=0) + 1
    row = ChatMemoryEntry(
        chat_id=session.id,
        worldline_id=wl_id,
        entry_index=next_idx,
        source_start_seq=req.sourceStartSeq,
        source_end_seq=req.sourceEndSeq,
        title=req.title.strip(),
        summary=req.summary.strip(),
        recall_tags_json=json.dumps([t.strip() for t in req.recallTags if t.strip()][:16], ensure_ascii=False),
        entities_json=json.dumps([e.strip() for e in req.entities if e.strip()][:16], ensure_ascii=False),
        importance=req.importance,
        locked=req.locked,
    )
    db.add(row)
    session.memory_version += 1
    db.commit()
    db.refresh(row)
    return {"ok": True, "entry": serialize_memory_entry(row)}


@router.patch("/chats/{chat_id}/memory-vault/entries/{entry_id}")
def update_chat_memory_entry(
    chat_id: str,
    entry_id: str,
    req: MemoryEntryUpdateRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    session, _ = _owned_session(db, current_user, chat_id)
    row = db.get(ChatMemoryEntry, entry_id)
    if row is None or row.chat_id != session.id:
        raise HTTPException(status_code=404, detail="纪要条目不存在")
    if req.title is not None:
        row.title = req.title.strip()
        row.embedding_json = ""
    if req.summary is not None:
        row.summary = req.summary.strip()
        row.embedding_json = ""
    if req.recallTags is not None:
        row.recall_tags_json = json.dumps([t.strip() for t in req.recallTags if t.strip()][:16], ensure_ascii=False)
    if req.entities is not None:
        row.entities_json = json.dumps([e.strip() for e in req.entities if e.strip()][:16], ensure_ascii=False)
    if req.importance is not None:
        row.importance = req.importance
    if req.locked is not None:
        row.locked = req.locked
    if req.archivedInMacro is not None:
        row.archived_in_macro = req.archivedInMacro
    row.updated_at = _now()
    session.memory_version += 1
    db.commit()
    db.refresh(row)
    return {"ok": True, "entry": serialize_memory_entry(row)}


@router.delete("/chats/{chat_id}/memory-vault/entries/{entry_id}")
def delete_chat_memory_entry(
    chat_id: str,
    entry_id: str,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    session, _ = _owned_session(db, current_user, chat_id)
    row = db.get(ChatMemoryEntry, entry_id)
    if row is None or row.chat_id != session.id:
        raise HTTPException(status_code=404, detail="纪要条目不存在")
    db.delete(row)
    session.memory_version += 1
    db.commit()
    return {"ok": True, "deletedId": entry_id}


@router.put("/chats/{chat_id}/memory-vault/tables")
def update_chat_memory_tables(
    chat_id: str,
    req: MemoryTablesUpdateRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    session, _ = _owned_session(db, current_user, chat_id)
    aux = normalize_memory_aux_config(getattr(current_user, "memory_aux_config_json", "{}"))
    config = normalize_memory_db_config(
        getattr(session, "memory_db_json", "{}"),
        default_recall_mode=aux.get("defaultRecallMode", "hybrid"),
    )
    config["customTables"] = normalize_custom_tables(req.tables)
    session.memory_db_json = json.dumps(config, ensure_ascii=False)
    session.memory_version += 1
    db.commit()
    return {"ok": True, "customTables": config["customTables"]}


@router.post("/chats/{chat_id}/memory-vault/extract")
async def trigger_chat_memory_extract(
    chat_id: str,
    req: MemoryExtractRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    session, character = _owned_session(db, current_user, chat_id)
    result = await extract_memory_for_range(
        db,
        current_user,
        session,
        character,
        start_seq=req.startSeq,
        end_seq=req.endSeq,
        use_llm=req.useLlm,
        respect_skip_latest=req.respectSkipLatest,
    )
    return {"ok": True, **result}


@router.post("/chats/{chat_id}/memory-vault/backfill")
async def trigger_chat_memory_backfill(
    chat_id: str,
    req: MemoryBackfillRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    session, _ = _owned_session(db, current_user, chat_id)
    mode = (req.targetMode or "hybrid").strip().lower()
    if mode not in RECALL_MODES:
        raise HTTPException(status_code=400, detail="不支持的目标模式")
    if mode in ("vector", "crossfire") and req.forceRebuild:
        res = await build_vector_embeddings_for_session(db, current_user, session, force_rebuild=True)
    else:
        res = await backfill_memory_for_mode(db, current_user, session, target_mode=mode)
    return {"ok": True, **res}


@router.post("/chats/{chat_id}/memory-vault/compress-context")
async def compress_chat_context_route(
    chat_id: str,
    req: CompressContextRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """一键压缩旧楼层上下文（沉淀纪要 + 隐藏旧楼层 + 释放 Token 给导演插件）。"""
    session, character = _owned_session(db, current_user, chat_id)
    result = await compress_chat_context_for_plugins(
        db,
        current_user,
        session,
        character,
        keep_recent_messages=req.keepRecentMessages,
        reserve_plugin_tokens=req.reservePluginTokens,
        use_llm=req.useLlm,
        enable_compact_mode=req.enableCompactMode,
    )
    return {"ok": True, **result}


@router.post("/chats/{chat_id}/memory-vault/uncompress-context")
def uncompress_chat_context_route(
    chat_id: str,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """一键展开全部隐藏楼层并关闭紧凑压缩窗口（保留已提取的记忆纪要）。"""
    session, _ = _owned_session(db, current_user, chat_id)
    res = set_messages_hidden_state(db, session, start_index=0, end_index=999999, hidden=False, by_seq=False)
    aux = normalize_memory_aux_config(getattr(current_user, "memory_aux_config_json", "{}"))
    config = normalize_memory_db_config(
        getattr(session, "memory_db_json", "{}"),
        default_recall_mode=aux.get("defaultRecallMode", "hybrid"),
    )
    config["compactContextEnabled"] = False
    session.memory_db_json = json.dumps(config, ensure_ascii=False)
    session.memory_version += 1
    db.commit()
    return {"ok": True, **res, "compactContextEnabled": False}


@router.post("/chats/{chat_id}/memory-vault/hide-range")
def hide_chat_message_range_route(
    chat_id: str,
    req: HideRangeRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    session, _ = _owned_session(db, current_user, chat_id)
    res = set_messages_hidden_state(
        db,
        session,
        start_index=req.startIndex,
        end_index=req.endIndex,
        hidden=req.hidden,
        by_seq=req.bySeq,
    )
    return {"ok": True, **res}


@router.get("/chats/{chat_id}/memory-vault/checkpoint")
def export_chat_memory_checkpoint(
    chat_id: str,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    session, character = _owned_session(db, current_user, chat_id)
    aux = normalize_memory_aux_config(getattr(current_user, "memory_aux_config_json", "{}"))
    config = normalize_memory_db_config(
        getattr(session, "memory_db_json", "{}"),
        default_recall_mode=aux.get("defaultRecallMode", "hybrid"),
    )
    wl_id = get_active_worldline_id(session)
    entries = [serialize_memory_entry(r) for r in load_session_memory_entries(db, session.id, wl_id)]
    snap = export_memory_checkpoint(
        chat_id=session.id,
        character_name=character.name,
        worldline_id=wl_id,
        config=config,
        entries=entries,
    )
    return {"ok": True, "checkpoint": snap}


@router.post("/chats/{chat_id}/memory-vault/checkpoint/import")
def import_chat_memory_checkpoint(
    chat_id: str,
    req: ImportCheckpointRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    session, _ = _owned_session(db, current_user, chat_id)
    cp = req.checkpoint
    if not isinstance(cp, dict) or cp.get("format") != "moyu_tavern_memory_checkpoint_v1":
        raise HTTPException(status_code=400, detail="记忆快照格式不受支持，请导入有效的墨屿记忆 Checkpoint JSON")
    wl_id = get_active_worldline_id(session)
    if req.replaceExisting:
        db.execute(
            delete(ChatMemoryEntry).where(
                ChatMemoryEntry.chat_id == session.id,
                ChatMemoryEntry.worldline_id == wl_id,
            )
        )
    aux = normalize_memory_aux_config(getattr(current_user, "memory_aux_config_json", "{}"))
    existing = [] if req.replaceExisting else load_session_memory_entries(db, session.id, wl_id)
    next_idx = max((int(r.entry_index or 0) for r in existing), default=0) + 1

    raw_entries = cp.get("entries") if isinstance(cp.get("entries"), list) else []
    imported = 0
    for item in raw_entries[:1000]:
        if not isinstance(item, dict) or not str(item.get("summary") or "").strip():
            continue
        db.add(
            ChatMemoryEntry(
                chat_id=session.id,
                worldline_id=wl_id,
                entry_index=next_idx,
                source_start_seq=int(item.get("sourceStartSeq") or 0),
                source_end_seq=int(item.get("sourceEndSeq") or 0),
                title=str(item.get("title") or f"导入纪要 #{next_idx}").strip()[:160],
                summary=str(item.get("summary") or "").strip()[:1200],
                recall_tags_json=json.dumps(item.get("recallTags") or [], ensure_ascii=False),
                entities_json=json.dumps(item.get("entities") or [], ensure_ascii=False),
                importance=max(1, min(5, int(item.get("importance") or 3))),
                locked=bool(item.get("locked", False)),
                archived_in_macro=bool(item.get("archivedInMacro", False)),
            )
        )
        next_idx += 1
        imported += 1

    if isinstance(cp.get("config"), dict):
        merged_cfg = normalize_memory_db_config(cp["config"], default_recall_mode=aux.get("defaultRecallMode", "hybrid"))
        merged_cfg["lastExtractedSeq"] = 0
        session.memory_db_json = json.dumps(merged_cfg, ensure_ascii=False)
    session.memory_version += 1
    db.commit()
    return {"ok": True, "importedEntries": imported}


# ─────────────────────── 3. P2 原生 AI 语义世界书（Agent 世界书） ───────────────────────


class AgentWorldbookConfigRequest(BaseModel):
    mode: Optional[str] = None  # off | observe | takeover
    scopeMode: Optional[str] = None  # character | manual
    selectedWorldbookIds: Optional[List[str]] = None
    recentLayers: Optional[int] = Field(default=None, ge=1, le=16)
    maxCandidates: Optional[int] = Field(default=None, ge=10, le=150)
    minTokenBudget: Optional[int] = Field(default=None, ge=0, le=16000)
    maxTokenBudget: Optional[int] = Field(default=None, ge=300, le=32000)
    skillizeConcurrency: Optional[int] = Field(default=None, ge=1, le=5)


class AgentSkillizeRequest(BaseModel):
    entryKeys: Optional[List[str]] = None  # 为空则一键对范围内所有候选绿灯 Skill 化
    forceOverwrite: bool = False


class AgentEntrySkillEditRequest(BaseModel):
    bookId: str = Field(min_length=1, max_length=64)
    entryId: str = Field(min_length=1, max_length=120)
    skillSummary: str = Field(default="", max_length=140)
    triggerWhen: str = Field(default="", max_length=220)


class AgentClearSkillsRequest(BaseModel):
    entryKeys: Optional[List[str]] = None


def _persist_skills_to_storage(
    db: Session,
    user: User,
    character: Character,
    updates_by_key: Dict[str, Optional[Dict[str, str]]],
) -> int:
    """将 Skill 元数据写回 WorldbookPackage.entries_json 或角色内嵌 embedded_lorebook_json。"""
    by_book: Dict[str, Dict[str, Optional[Dict[str, str]]]] = {}
    for comp_key, meta in updates_by_key.items():
        if "::" not in comp_key:
            continue
        bid, eid = comp_key.split("::", 1)
        by_book.setdefault(bid, {})[eid] = meta

    saved = 0
    for bid, entry_map in by_book.items():
        if bid in ("embedded", "char_embedded"):
            if not character.is_official and character.owner_id == user.id:
                try:
                    raw_list = json.loads(character.embedded_lorebook_json or "[]")
                except Exception:
                    raw_list = []
                if isinstance(raw_list, list):
                    changed = False
                    for item in raw_list:
                        if not isinstance(item, dict):
                            continue
                        eid = str(item.get("id") or item.get("title") or "").strip()
                        if eid in entry_map:
                            meta = entry_map[eid]
                            if meta is None:
                                item.pop("skillSummary", None)
                                item.pop("triggerWhen", None)
                                item.pop("skillSource", None)
                            else:
                                item["skillSummary"] = meta["skillSummary"]
                                item["triggerWhen"] = meta["triggerWhen"]
                                item["skillSource"] = meta.get("skillSource") or "ai"
                            changed = True
                            saved += 1
                    if changed:
                        character.embedded_lorebook_json = json.dumps(raw_list, ensure_ascii=False)
            continue

        wb = db.get(WorldbookPackage, bid)
        if wb is None:
            continue
        # 仅允许修改用户自己创建的私有世界书或管理员编辑官方世界书；他人只读世界书不越权改写
        if wb.creator_id != user.id and not user.is_admin:
            continue
        try:
            raw_list = json.loads(wb.entries_json or "[]")
        except Exception:
            raw_list = []
        if not isinstance(raw_list, list):
            continue
        changed = False
        for item in raw_list:
            if not isinstance(item, dict):
                continue
            eid = str(item.get("id") or item.get("title") or "").strip()
            if eid in entry_map:
                meta = entry_map[eid]
                if meta is None:
                    item.pop("skillSummary", None)
                    item.pop("triggerWhen", None)
                    item.pop("skillSource", None)
                else:
                    item["skillSummary"] = meta["skillSummary"]
                    item["triggerWhen"] = meta["triggerWhen"]
                    item["skillSource"] = meta.get("skillSource") or "ai"
                changed = True
                saved += 1
        if changed:
            wb.entries_json = json.dumps(raw_list, ensure_ascii=False)
    return saved


@router.get("/chats/{chat_id}/agent-worldbook")
def get_agent_worldbook_state(
    chat_id: str,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    session, character = _owned_session(db, current_user, chat_id)
    cfg = normalize_agent_worldbook_config(getattr(session, "agent_worldbook_json", "{}"))
    all_entries = _collect_candidate_lore_entries(db=db, session=session, character=character)
    # 同时汇总会话可用的所有世界书列表
    books_map: Dict[str, Dict[str, Any]] = {}
    entries_view: List[Dict[str, Any]] = []
    # 记录对哪些书有写权限（可持久化 Skill 到世界书包；无写权限的公有书将存会话覆盖字典）
    session_skill_overrides: Dict[str, Dict[str, str]] = {}
    try:
        raw_aw = json.loads(getattr(session, "agent_worldbook_json", "{}") or "{}")
        if isinstance(raw_aw, dict) and isinstance(raw_aw.get("skillOverrides"), dict):
            session_skill_overrides = raw_aw["skillOverrides"]
    except Exception:
        pass

    for e in all_entries:
        bid = str(e.get("bookId") or "embedded")
        btitle = str(e.get("bookTitle") or f"{character.name} · 内嵌设定")
        books_map.setdefault(bid, {"bookId": bid, "bookTitle": btitle, "greenCount": 0, "skillCount": 0})
        is_green = is_green_light_entry(e)
        comp_key = build_entry_composite_key(e)
        override = session_skill_overrides.get(comp_key) if isinstance(session_skill_overrides.get(comp_key), dict) else {}
        s_sum = str(override.get("skillSummary") or e.get("skillSummary") or "").strip()
        t_when = str(override.get("triggerWhen") or e.get("triggerWhen") or "").strip()
        s_src = str(override.get("skillSource") or e.get("skillSource") or "").strip()
        if is_green:
            books_map[bid]["greenCount"] += 1
            if s_sum:
                books_map[bid]["skillCount"] += 1
        entries_view.append(
            {
                "key": comp_key,
                "bookId": bid,
                "bookTitle": btitle,
                "entryId": str(e.get("id") or e.get("title") or ""),
                "title": str(e.get("title") or "未命名设定"),
                "keywords": str(e.get("keywords") or ""),
                "isConstant": not is_green,
                "enabled": e.get("enabled") is not False and not e.get("disable"),
                "estimatedTokens": estimate_text_tokens(str(e.get("content") or "")),
                "hasSkill": bool(s_sum),
                "skillSummary": s_sum,
                "triggerWhen": t_when,
                "skillSource": s_src,
            }
        )

    return {
        "chatId": session.id,
        "config": cfg,
        "books": list(books_map.values()),
        "entries": entries_view,
    }


@router.put("/chats/{chat_id}/agent-worldbook/config")
def update_agent_worldbook_config(
    chat_id: str,
    req: AgentWorldbookConfigRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    session, _ = _owned_session(db, current_user, chat_id)
    try:
        raw_dict = json.loads(getattr(session, "agent_worldbook_json", "{}") or "{}")
        if not isinstance(raw_dict, dict):
            raw_dict = {}
    except Exception:
        raw_dict = {}
    overrides = raw_dict.get("skillOverrides") if isinstance(raw_dict.get("skillOverrides"), dict) else {}
    cfg = normalize_agent_worldbook_config(raw_dict)
    cfg.update(req.model_dump(exclude_none=True))
    cfg = normalize_agent_worldbook_config(cfg)
    persist_obj = {**cfg, "skillOverrides": overrides}
    session.agent_worldbook_json = json.dumps(persist_obj, ensure_ascii=False)
    db.commit()
    return {"ok": True, "config": cfg}


@router.post("/chats/{chat_id}/agent-worldbook/skillize")
async def skillize_agent_worldbook_entries(
    chat_id: str,
    req: AgentSkillizeRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    session, character = _owned_session(db, current_user, chat_id)
    try:
        raw_dict = json.loads(getattr(session, "agent_worldbook_json", "{}") or "{}")
        if not isinstance(raw_dict, dict):
            raw_dict = {}
    except Exception:
        raw_dict = {}
    overrides = dict(raw_dict.get("skillOverrides") or {}) if isinstance(raw_dict.get("skillOverrides"), dict) else {}
    cfg = normalize_agent_worldbook_config(raw_dict)

    all_entries = _collect_candidate_lore_entries(db=db, session=session, character=character)
    # 合并会话级覆盖（支持只读公共世界书也能无损 Skill 化！）
    merged_entries: List[Dict[str, Any]] = []
    for e in all_entries:
        ck = build_entry_composite_key(e)
        if ck in overrides and isinstance(overrides[ck], dict):
            merged_entries.append({**e, **overrides[ck]})
        else:
            merged_entries.append(e)

    candidates = filter_agent_candidates(merged_entries, cfg)
    if req.entryKeys:
        wanted = set(req.entryKeys)
        candidates = [e for e in candidates if build_entry_composite_key(e) in wanted]
    candidates = candidates[: int(cfg.get("maxCandidates", 60))]

    results, stats = await skillize_entries_batch(
        db,
        current_user,
        candidates,
        concurrency=int(cfg.get("skillizeConcurrency", 3)),
        force_overwrite=req.forceOverwrite,
    )
    # 同时写回自有世界书包 + 会话级 skillOverrides（确保公共世界书与私有世界书全都能立即生效）
    _persist_skills_to_storage(db, current_user, character, results)
    overrides.update(results)
    session.agent_worldbook_json = json.dumps({**cfg, "skillOverrides": overrides}, ensure_ascii=False)
    db.commit()
    return {"ok": True, "stats": stats, "updatedKeys": list(results.keys())}


@router.put("/chats/{chat_id}/agent-worldbook/entry-skill")
def edit_single_entry_skill(
    chat_id: str,
    req: AgentEntrySkillEditRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    session, character = _owned_session(db, current_user, chat_id)
    try:
        raw_dict = json.loads(getattr(session, "agent_worldbook_json", "{}") or "{}")
        if not isinstance(raw_dict, dict):
            raw_dict = {}
    except Exception:
        raw_dict = {}
    overrides = dict(raw_dict.get("skillOverrides") or {}) if isinstance(raw_dict.get("skillOverrides"), dict) else {}
    cfg = normalize_agent_worldbook_config(raw_dict)

    comp_key = f"{req.bookId.strip()}::{req.entryId.strip()}"
    s_sum = req.skillSummary.strip()
    t_when = req.triggerWhen.strip()
    if not s_sum and not t_when:
        overrides.pop(comp_key, None)
        _persist_skills_to_storage(db, current_user, character, {comp_key: None})
    else:
        meta = {
            "skillSummary": s_sum[:140],
            "triggerWhen": t_when[:220],
            "skillSource": "manual",
        }
        overrides[comp_key] = meta
        _persist_skills_to_storage(db, current_user, character, {comp_key: meta})

    session.agent_worldbook_json = json.dumps({**cfg, "skillOverrides": overrides}, ensure_ascii=False)
    db.commit()
    return {"ok": True, "key": comp_key}


@router.post("/chats/{chat_id}/agent-worldbook/clear-skills")
def clear_agent_worldbook_skills(
    chat_id: str,
    req: AgentClearSkillsRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    session, character = _owned_session(db, current_user, chat_id)
    try:
        raw_dict = json.loads(getattr(session, "agent_worldbook_json", "{}") or "{}")
        if not isinstance(raw_dict, dict):
            raw_dict = {}
    except Exception:
        raw_dict = {}
    overrides = dict(raw_dict.get("skillOverrides") or {}) if isinstance(raw_dict.get("skillOverrides"), dict) else {}
    cfg = normalize_agent_worldbook_config(raw_dict)

    all_entries = _collect_candidate_lore_entries(db=db, session=session, character=character)
    target_keys = (
        list(req.entryKeys)
        if req.entryKeys
        else [build_entry_composite_key(e) for e in filter_agent_candidates(all_entries, cfg)]
    )
    clear_map = {k: None for k in target_keys}
    _persist_skills_to_storage(db, current_user, character, clear_map)
    for k in target_keys:
        overrides.pop(k, None)
    session.agent_worldbook_json = json.dumps({**cfg, "skillOverrides": overrides}, ensure_ascii=False)
    db.commit()
    return {"ok": True, "cleared": len(target_keys)}
