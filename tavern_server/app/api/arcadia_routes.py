"""墨屿酒馆原生「阿卡狄亚终端」（Arcadia Terminal · 对齐 QingyuanSTUDIO/ArcadiaItemWorkshop-v2）REST API 路由。"""

from __future__ import annotations

import asyncio
from datetime import datetime, timezone
import hashlib
import json
from typing import Any, Dict, List, Optional
from urllib.parse import urlparse
import uuid

from fastapi import APIRouter, Depends, HTTPException, Query
from pydantic import BaseModel, Field
from sqlalchemy import desc, or_, select, update
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session

from ..core.database import get_db
from ..core.security import get_current_user
from ..engine.plugin_engine import validate_public_https_url
from ..models.entities import (
    ArcadiaArchiveRecord,
    ArcadiaChannelMessage,
    ArcadiaQuestClaim,
    ArcadiaUserAccount,
    ArcadiaWorkshopEntry,
    ArcadiaWorkshopInteraction,
    Character,
    ChatSession,
    User,
)
from ..services.plugin_sandbox_extras import sanitize_upstream_error_text
from ..services.arcadia_service import (
    ARCADIA_QUALITIES,
    ARCADIA_QUEST_RANKS,
    _append_ledger,
    _build_v2_item_package,
    _format_relative_active,
    compute_creator_profile,
    ensure_arcadia_user_account,
    ensure_default_workshop_seeded,
    export_arcadia_item_to_worldbook,
    get_arcadia_upstream_snapshot,
    load_arcadia_archive_bundle,
    normalize_arcadia_session_state,
    proxy_external_arcadia_request,
    run_arcadia_ai_edit,
    serialize_workshop_entry,
    sync_arcadia_upstream,
)

router = APIRouter(prefix="/api/arcadia", tags=["arcadia"])


class ArcadiaSessionStateSaveRequest(BaseModel):
    state: Dict[str, Any] = Field(default_factory=dict)


class ArcadiaWorkshopCreateRequest(BaseModel):
    name: str = Field(min_length=1, max_length=100)
    productCategory: str = Field(default="道具", max_length=32)
    itemType: str = Field(default="特殊道具", max_length=32)
    quality: str = Field(default="普通", max_length=24)
    tags: List[str] = Field(default_factory=list)
    pointPrice: int = Field(default=0, ge=0, le=999999999)
    redeemPrice: int = Field(default=10, ge=0, le=999999999)
    worldName: str = Field(default="阿卡狄亚", max_length=80)
    summary: str = Field(default="", max_length=240)
    unit: str = Field(default="件", max_length=12)
    quantity: int = Field(default=1, ge=1, le=9999)
    slot: str = Field(default="", max_length=32)
    effects: List[str] = Field(default_factory=list)
    loreUsage: str = Field(default="", max_length=1850)
    loreScenarios: str = Field(default="", max_length=800)
    loreSafety: str = Field(default="", max_length=800)
    loreAi: str = Field(default="", max_length=1000)
    keywords: List[str] = Field(default_factory=list)


class ArcadiaCollectRequest(BaseModel):
    free: bool = False


class ArcadiaRedeemToBagRequest(BaseModel):
    characterId: str = Field(min_length=1, max_length=64)
    targetRoleCharId: str = Field(default="", max_length=64)


class ArcadiaChannelPostRequest(BaseModel):
    identityMode: str = Field(default="character", max_length=16)  # account | character | anonymous
    displayName: str = Field(default="", max_length=80)
    worldLabel: str = Field(default="", max_length=80)
    content: str = Field(min_length=1, max_length=1000)


class ArcadiaQuestClaimRequest(BaseModel):
    characterId: str = Field(default="", max_length=64)
    questId: str = Field(min_length=1, max_length=64)
    title: str = Field(min_length=1, max_length=100)
    rank: str = Field(default="E", max_length=8)
    rewardDilong: int = Field(default=20, ge=0, le=99999)
    completionMode: str = Field(default="manual", max_length=16)


class ArcadiaSetTitleRequest(BaseModel):
    titleId: str = Field(min_length=1, max_length=64)


class ArcadiaSetPointsRequest(BaseModel):
    points: int = Field(ge=0, le=999999999)


class ArcadiaArchiveSaveRequest(BaseModel):
    kind: str = Field(pattern="^(private|draft)$")
    recordKey: str = Field(default="", max_length=96)
    title: str = Field(min_length=1, max_length=160)
    data: Dict[str, Any] = Field(default_factory=dict)


class ArcadiaExportWorldbookRequest(BaseModel):
    characterId: str = Field(default="", max_length=64)
    worldbookTitle: str = Field(default="阿卡狄亚终端 · 物品设定集", max_length=120)
    item: Dict[str, Any] = Field(default_factory=dict)


class ArcadiaAiEditRequest(BaseModel):
    characterId: str = Field(min_length=1, max_length=64)
    mode: str = Field(default="instruction")  # sync_from_chat | instruction
    instruction: str = Field(default="", max_length=2000)
    model: str = Field(default="", max_length=120)


class ArcadiaExternalServerConfigRequest(BaseModel):
    serverUrl: str = Field(default="", max_length=512)
    token: str = Field(default="", max_length=512)
    clearToken: bool = False


class ArcadiaExternalProxyRequest(BaseModel):
    path: str = Field(min_length=5, max_length=256)
    method: str = Field(default="GET", max_length=12)
    body: Optional[Dict[str, Any]] = None


def _get_or_create_session(
    db: Session,
    user: User,
    character_id: str,
    *,
    commit: bool = True,
) -> tuple[Character, ChatSession]:
    ch = db.get(Character, character_id.strip())
    if ch is None or (not ch.is_official and ch.owner_id != user.id):
        raise HTTPException(status_code=404, detail="角色不存在或无权访问")
    sess = db.scalar(
        select(ChatSession).where(
            ChatSession.user_id == user.id,
            ChatSession.character_id == ch.id,
        )
    )
    if sess is None:
        try:
            with db.begin_nested():
                sess = ChatSession(user_id=user.id, character_id=ch.id)
                db.add(sess)
                db.flush()
            if commit:
                db.commit()
                db.refresh(sess)
        except IntegrityError:
            sess = db.scalar(
                select(ChatSession).where(
                    ChatSession.user_id == user.id,
                    ChatSession.character_id == ch.id,
                )
            )
            if sess is None:
                raise
    return ch, sess


# ─────────────────────── 1. 上游实时同步与终端全量引导 ───────────────────────


@router.get("/upstream")
async def get_arcadia_upstream_info(
    refresh: bool = Query(default=False),
    current_user: User = Depends(get_current_user),
):
    """查看或立即触发与 GitHub 上游仓库 QingyuanSTUDIO/ArcadiaItemWorkshop-v2 的实时词库与版本同步。"""
    _ = current_user
    snap = await sync_arcadia_upstream(force=refresh)
    return {"ok": True, **snap}


@router.get("/bootstrap")
async def get_arcadia_bootstrap(
    characterId: str = Query(default=""),
    syncUpstream: bool = Query(default=False),
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """一次性拉取阿卡狄亚终端完整启动数据包：上游实时版本/词库 + 玩家账户/称号 + 会话 7 大模块状态 + 公告。"""
    ensure_default_workshop_seeded(db)
    acc = ensure_arcadia_user_account(db, current_user)
    acc.last_active_at = datetime.now(timezone.utc)
    db.commit()

    upstream = await sync_arcadia_upstream(force=syncUpstream) if syncUpstream else get_arcadia_upstream_snapshot()
    ch: Optional[Character] = None
    sess_state: Dict[str, Any] = {}
    if characterId.strip():
        ch, sess = _get_or_create_session(db, current_user, characterId.strip())
        sess_state = normalize_arcadia_session_state(getattr(sess, "arcadia_state_json", "{}"), ch, current_user)
    else:
        sess_state = normalize_arcadia_session_state({}, None, current_user)

    profile = compute_creator_profile(db, current_user, acc)
    return {
        "ok": True,
        "upstream": upstream,
        "profile": profile,
        "state": sess_state,
    }


@router.put("/session/{character_id}/state")
def save_arcadia_session_state_route(
    character_id: str,
    req: ArcadiaSessionStateSaveRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """保存当前角色会话的阿卡狄亚终端状态（人物/物品/装备/任务/世界/正文注入开关）。"""
    ch, sess = _get_or_create_session(db, current_user, character_id)
    norm = normalize_arcadia_session_state(req.state, ch, current_user)
    sess.arcadia_state_json = json.dumps(norm, ensure_ascii=False)
    db.commit()
    return {"ok": True, "state": norm}


# ─────────────────────── 2. 阿卡狄亚网络：工坊、主线道具、赞踩、收录与兑换 ───────────────────────


@router.get("/workshop")
def list_arcadia_workshop(
    scope: str = Query(default="all"),  # all | workshop | default_item
    productCategory: str = Query(default=""),
    itemType: str = Query(default=""),
    quality: str = Query(default=""),
    tag: str = Query(default=""),
    q: str = Query(default=""),
    mine: bool = Query(default=False),
    sort: str = Query(default="newest"),
    limit: int = Query(default=30, ge=1, le=80),
    offset: int = Query(default=0, ge=0),
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """多维筛选阿卡狄亚创意工坊与主线道具目录（支持 11 大分类 / 物品类型 / 标签 / 8 档品质 / 我的上传）。"""
    ensure_default_workshop_seeded(db)
    acc = ensure_arcadia_user_account(db, current_user)

    stmt = select(ArcadiaWorkshopEntry).where(ArcadiaWorkshopEntry.status == "published")
    if scope in ("workshop", "default_item"):
        stmt = stmt.where(ArcadiaWorkshopEntry.entry_scope == scope)
    if mine:
        stmt = stmt.where(ArcadiaWorkshopEntry.author_user_id == current_user.id)
    if productCategory.strip() and productCategory.strip() != "全部":
        stmt = stmt.where(ArcadiaWorkshopEntry.product_category == productCategory.strip())
    if itemType.strip() and itemType.strip() != "全部":
        stmt = stmt.where(ArcadiaWorkshopEntry.item_type == itemType.strip())
    if quality.strip() and quality.strip() != "全部":
        stmt = stmt.where(ArcadiaWorkshopEntry.quality == quality.strip())

    if sort == "likes_desc":
        stmt = stmt.order_by(desc(ArcadiaWorkshopEntry.likes_count), desc(ArcadiaWorkshopEntry.updated_at))
    elif sort == "downloads_desc":
        stmt = stmt.order_by(desc(ArcadiaWorkshopEntry.downloads_count), desc(ArcadiaWorkshopEntry.updated_at))
    elif sort == "oldest":
        stmt = stmt.order_by(ArcadiaWorkshopEntry.created_at.asc())
    else:
        stmt = stmt.order_by(desc(ArcadiaWorkshopEntry.updated_at))

    all_rows = list(db.scalars(stmt).all())
    q_low = q.strip().lower()
    tag_clean = tag.strip()
    filtered: List[ArcadiaWorkshopEntry] = []
    for row in all_rows:
        try:
            r_tags = json.loads(row.tags_json or "[]")
        except Exception:
            r_tags = []
        if tag_clean and tag_clean not in r_tags:
            continue
        if q_low:
            hay = f"{row.name} {row.author_name} {row.summary} {row.world_name} {' '.join(str(t) for t in r_tags)}".lower()
            if q_low not in hay:
                continue
        filtered.append(row)

    total = len(filtered)
    page_rows = filtered[offset : offset + limit]
    entry_ids = [r.id for r in page_rows]
    inter_map: Dict[str, ArcadiaWorkshopInteraction] = {}
    if entry_ids:
        inters = db.scalars(
            select(ArcadiaWorkshopInteraction).where(
                ArcadiaWorkshopInteraction.user_id == current_user.id,
                ArcadiaWorkshopInteraction.entry_id.in_(entry_ids),
            )
        ).all()
        inter_map = {i.entry_id: i for i in inters}

    return {
        "ok": True,
        "total": total,
        "limit": limit,
        "offset": offset,
        "points": int(acc.dilong_points or 0),
        "items": [
            serialize_workshop_entry(
                r,
                interaction=inter_map.get(r.id),
                current_user_id=current_user.id,
            )
            for r in page_rows
        ],
    }


@router.post("/workshop")
def publish_arcadia_workshop_item(
    req: ArcadiaWorkshopCreateRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """按 arcadia-item v2 规范发布新道具到阿卡狄亚创意工坊（严格校验上游实时词库）。"""
    ensure_default_workshop_seeded(db)
    acc = ensure_arcadia_user_account(db, current_user)
    vocab = get_arcadia_upstream_snapshot()["vocabulary"]
    types_map = vocab.get("types") or {}
    cat = req.productCategory.strip()
    if cat not in types_map:
        raise HTTPException(status_code=400, detail=f"商品分类「{cat}」不在当前词库中")
    item_type = req.itemType.strip()
    allowed_types = types_map.get(cat) or []
    if allowed_types and item_type not in allowed_types:
        item_type = allowed_types[-1]
    quality = req.quality.strip() if req.quality.strip() in ARCADIA_QUALITIES else "普通"

    dup = db.scalar(
        select(ArcadiaWorkshopEntry.id).where(
            ArcadiaWorkshopEntry.entry_scope == "workshop",
            ArcadiaWorkshopEntry.status == "published",
            ArcadiaWorkshopEntry.name == req.name.strip(),
        )
    )
    if dup is not None:
        raise HTTPException(status_code=409, detail="工坊中已存在同名作品，请更换道具名称")

    entry_id = f"wks_{uuid.uuid4().hex[:14]}"
    pkg = _build_v2_item_package(
        item_id=entry_id,
        name=req.name.strip(),
        category=cat,
        item_type=item_type,
        quality=quality,
        tags=[str(t).strip() for t in req.tags if str(t).strip()][:20],
        point_price=req.pointPrice,
        redeem_price=req.redeemPrice,
        world_name=req.worldName.strip() or "阿卡狄亚",
        author_name=current_user.nickname or "万界旅者",
        summary=req.summary.strip(),
        effects=req.effects,
        unit=req.unit.strip() or "件",
        quantity=req.quantity,
        slot=req.slot.strip(),
        lore_usage=req.loreUsage.strip(),
        lore_scenarios=req.loreScenarios.strip(),
        lore_safety=req.loreSafety.strip(),
        lore_ai=req.loreAi.strip(),
        keywords=req.keywords or [req.name.strip(), item_type],
    )
    entry = ArcadiaWorkshopEntry(
        id=entry_id,
        author_user_id=current_user.id,
        author_name=current_user.nickname or "万界旅者",
        entry_scope="workshop",
        name=req.name.strip(),
        product_category=cat,
        item_type=item_type,
        quality=quality,
        tags_json=json.dumps(pkg["meta"]["tags"], ensure_ascii=False),
        point_price=req.pointPrice,
        redeem_price=req.redeemPrice,
        world_name=req.worldName.strip() or "阿卡狄亚",
        summary=req.summary.strip(),
        package_json=json.dumps(pkg, ensure_ascii=False),
        status="published",
        revision=1,
    )
    db.add(entry)
    acc.last_active_at = datetime.now(timezone.utc)
    db.commit()
    db.refresh(entry)
    return {
        "ok": True,
        "item": serialize_workshop_entry(entry, current_user_id=current_user.id),
        "profile": compute_creator_profile(db, current_user, acc),
    }


@router.delete("/workshop/{entry_id}")
def delete_arcadia_workshop_item(
    entry_id: str,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    entry = db.get(ArcadiaWorkshopEntry, entry_id)
    if entry is None:
        raise HTTPException(status_code=404, detail="工坊条目不存在")
    if entry.author_user_id != current_user.id:
        raise HTTPException(status_code=403, detail="仅原作者可下架此作品")
    entry.status = "removed"
    entry.updated_at = datetime.now(timezone.utc)
    db.commit()
    return {"ok": True, "deletedId": entry_id}


def _get_or_create_interaction(db: Session, user_id: str, entry_id: str) -> ArcadiaWorkshopInteraction:
    inter = db.scalar(
        select(ArcadiaWorkshopInteraction).where(
            ArcadiaWorkshopInteraction.user_id == user_id,
            ArcadiaWorkshopInteraction.entry_id == entry_id,
        )
    )
    if inter is None:
        try:
            with db.begin_nested():
                inter = ArcadiaWorkshopInteraction(user_id=user_id, entry_id=entry_id)
                db.add(inter)
                db.flush()
        except IntegrityError:
            inter = db.scalar(
                select(ArcadiaWorkshopInteraction).where(
                    ArcadiaWorkshopInteraction.user_id == user_id,
                    ArcadiaWorkshopInteraction.entry_id == entry_id,
                )
            )
            if inter is None:
                raise
    return inter


@router.post("/workshop/{entry_id}/vote")
def vote_arcadia_workshop_item(
    entry_id: str,
    vote: str = Query(pattern="^(like|dislike)$"),
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    entry = db.get(ArcadiaWorkshopEntry, entry_id)
    if entry is None or entry.status != "published":
        raise HTTPException(status_code=404, detail="作品不存在或已下架")
    inter = _get_or_create_interaction(db, current_user.id, entry.id)
    prev = inter.vote
    if prev == vote:
        inter.vote = ""
        if vote == "like":
            entry.likes_count = max(0, int(entry.likes_count or 0) - 1)
        else:
            entry.dislikes_count = max(0, int(entry.dislikes_count or 0) - 1)
    else:
        if prev == "like":
            entry.likes_count = max(0, int(entry.likes_count or 0) - 1)
        elif prev == "dislike":
            entry.dislikes_count = max(0, int(entry.dislikes_count or 0) - 1)
        inter.vote = vote
        if vote == "like":
            entry.likes_count = int(entry.likes_count or 0) + 1
        else:
            entry.dislikes_count = int(entry.dislikes_count or 0) + 1
    inter.updated_at = datetime.now(timezone.utc)
    db.commit()
    return {
        "ok": True,
        "item": serialize_workshop_entry(entry, interaction=inter, current_user_id=current_user.id),
    }


@router.post("/workshop/{entry_id}/favorite")
def toggle_arcadia_favorite(
    entry_id: str,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    entry = db.get(ArcadiaWorkshopEntry, entry_id)
    if entry is None or entry.status != "published":
        raise HTTPException(status_code=404, detail="作品不存在")
    inter = _get_or_create_interaction(db, current_user.id, entry.id)
    inter.favorite = not bool(inter.favorite)
    inter.updated_at = datetime.now(timezone.utc)
    db.commit()
    return {"ok": True, "favorite": inter.favorite}


@router.post("/workshop/{entry_id}/collect")
def collect_arcadia_workshop_item(
    entry_id: str,
    req: ArcadiaCollectRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """收录工坊道具兑换权（价格严格以服务端条目为准，SQL 原子防并发重扣与负余额，支持作者即时收益）。"""
    _ = req  # 严禁信任客户端 free 参数，价格与是否免费一律由服务端条目决定
    entry = db.get(ArcadiaWorkshopEntry, entry_id)
    if entry is None or entry.status != "published":
        raise HTTPException(status_code=404, detail="作品不存在或已下架")
    acc = ensure_arcadia_user_account(db, current_user, commit=False)
    inter = _get_or_create_interaction(db, current_user.id, entry.id)
    if inter.collected:
        db.commit()
        return {
            "ok": True,
            "alreadyOwned": True,
            "points": int(acc.dilong_points or 0),
            "item": serialize_workshop_entry(entry, interaction=inter, current_user_id=current_user.id),
        }

    is_self_work = bool(entry.author_user_id and entry.author_user_id == current_user.id)
    price = 0 if is_self_work else max(0, int(entry.point_price or 0))
    now_dt = datetime.now(timezone.utc)
    snap_str = entry.package_json or "{}"
    snap_hash = hashlib.sha256(snap_str.encode("utf-8")).hexdigest()

    # 先通过 SQL 原子条件更新抢占 collected=False -> True，彻底杜绝并发双扣
    mark_res = db.execute(
        update(ArcadiaWorkshopInteraction)
        .where(
            ArcadiaWorkshopInteraction.id == inter.id,
            ArcadiaWorkshopInteraction.collected.is_(False),
        )
        .values(
            collected=True,
            snapshot_json=snap_str,
            snapshot_hash=snap_hash,
            collected_at=now_dt,
            updated_at=now_dt,
        )
    )
    if int(mark_res.rowcount or 0) == 0:
        db.commit()
        db.refresh(inter)
        db.refresh(acc)
        return {
            "ok": True,
            "alreadyOwned": True,
            "points": int(acc.dilong_points or 0),
            "item": serialize_workshop_entry(entry, interaction=inter, current_user_id=current_user.id),
        }

    if price > 0:
        deduct_res = db.execute(
            update(ArcadiaUserAccount)
            .where(
                ArcadiaUserAccount.user_id == current_user.id,
                ArcadiaUserAccount.dilong_points >= price,
            )
            .values(dilong_points=ArcadiaUserAccount.dilong_points - price)
        )
        if int(deduct_res.rowcount or 0) == 0:
            db.rollback()
            fresh_acc = ensure_arcadia_user_account(db, current_user)
            raise HTTPException(
                status_code=402,
                detail=f"狄隆余额不足（需要 {price} 狄隆，当前余额 {int(fresh_acc.dilong_points or 0)}）",
            )
        db.refresh(acc)
        _append_ledger(
            db,
            user_id=current_user.id,
            kind="collect",
            amount=-price,
            balance_after=int(acc.dilong_points or 0),
            label=f"收录兑换权：{entry.name}",
            extra={"entryId": entry.id},
        )
        # 作者收益即时原子到账（自购不计收益）
        if entry.author_user_id and entry.author_user_id != current_user.id:
            author_u = db.get(User, entry.author_user_id)
            if author_u is not None:
                author_acc = ensure_arcadia_user_account(db, author_u, commit=False)
                db.execute(
                    update(ArcadiaUserAccount)
                    .where(ArcadiaUserAccount.user_id == author_u.id)
                    .values(dilong_points=ArcadiaUserAccount.dilong_points + price)
                )
                db.refresh(author_acc)
                _append_ledger(
                    db,
                    user_id=author_u.id,
                    kind="workshop_sale",
                    amount=price,
                    balance_after=int(author_acc.dilong_points or 0),
                    label=f"作品被收录收益：{entry.name}",
                    extra={"entryId": entry.id, "buyerId": current_user.id},
                )
    else:
        _append_ledger(
            db,
            user_id=current_user.id,
            kind="collect",
            amount=0,
            balance_after=int(acc.dilong_points or 0),
            label=f"免费收录兑换权：{entry.name}",
            extra={"entryId": entry.id},
        )

    db.execute(
        update(ArcadiaWorkshopEntry)
        .where(ArcadiaWorkshopEntry.id == entry.id)
        .values(
            collections_count=ArcadiaWorkshopEntry.collections_count + 1,
            downloads_count=ArcadiaWorkshopEntry.downloads_count + 1,
        )
    )
    db.commit()
    db.refresh(acc)
    db.refresh(inter)
    db.refresh(entry)
    return {
        "ok": True,
        "alreadyOwned": False,
        "points": int(acc.dilong_points or 0),
        "item": serialize_workshop_entry(entry, interaction=inter, current_user_id=current_user.id),
    }


@router.post("/workshop/{entry_id}/redeem-to-bag")
def redeem_arcadia_item_to_bag(
    entry_id: str,
    req: ArcadiaRedeemToBagRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """扣除单次兑换价狄隆，直接将工坊/主线道具实体兑换进当前角色会话的背包中（全链路单事务原子提交）。"""
    entry = db.get(ArcadiaWorkshopEntry, entry_id)
    if entry is None or entry.status != "published":
        raise HTTPException(status_code=404, detail="道具不存在或已下架")
    # 付费工坊条目必须先收录兑换权（或为原作者本人/免费条目/默认主线条目）才允许兑换实物，杜绝绕过收录费白嫖
    is_paid_workshop = (
        entry.entry_scope == "workshop"
        and max(0, int(entry.point_price or 0)) > 0
        and not (entry.author_user_id and entry.author_user_id == current_user.id)
    )
    if is_paid_workshop:
        owned_inter = db.scalar(
            select(ArcadiaWorkshopInteraction).where(
                ArcadiaWorkshopInteraction.user_id == current_user.id,
                ArcadiaWorkshopInteraction.entry_id == entry.id,
                ArcadiaWorkshopInteraction.collected.is_(True),
            )
        )
        if owned_inter is None:
            raise HTTPException(
                status_code=402,
                detail=f"该工坊作品需先收录永久兑换权（{int(entry.point_price or 0)} 狄隆）后，方可兑换实体入袋",
            )
    ch, sess = _get_or_create_session(db, current_user, req.characterId, commit=False)

    try:
        pkg = json.loads(entry.package_json or "{}")
    except Exception:
        pkg = {}
    item_block = pkg.get("item") if isinstance(pkg.get("item"), dict) else {}
    lore_block = pkg.get("lore") if isinstance(pkg.get("lore"), dict) else {}
    disp_block = pkg.get("display") if isinstance(pkg.get("display"), dict) else {}

    state = normalize_arcadia_session_state(getattr(sess, "arcadia_state_json", "{}"), ch, current_user)
    chars = state.get("characters") or []
    target_char = next(
        (c for c in chars if req.targetRoleCharId and c.get("id") == req.targetRoleCharId),
        chars[0] if chars else None,
    )
    if target_char is None:
        raise HTTPException(status_code=400, detail="当前会话未初始化角色列表")

    acc = ensure_arcadia_user_account(db, current_user, commit=False)
    price = max(0, int(entry.redeem_price or 0))
    if price > 0:
        deduct_res = db.execute(
            update(ArcadiaUserAccount)
            .where(
                ArcadiaUserAccount.user_id == current_user.id,
                ArcadiaUserAccount.dilong_points >= price,
            )
            .values(dilong_points=ArcadiaUserAccount.dilong_points - price)
        )
        if int(deduct_res.rowcount or 0) == 0:
            db.rollback()
            fresh_acc = ensure_arcadia_user_account(db, current_user)
            raise HTTPException(
                status_code=402,
                detail=f"狄隆余额不足（单次兑换需 {price} 狄隆，当前 {int(fresh_acc.dilong_points or 0)}）",
            )
        db.refresh(acc)
        _append_ledger(
            db,
            user_id=current_user.id,
            kind="redeem",
            amount=-price,
            balance_after=int(acc.dilong_points or 0),
            label=f"兑换实物：{entry.name}",
            extra={"entryId": entry.id, "characterId": ch.id},
        )
        if entry.author_user_id and entry.author_user_id != current_user.id:
            author_u = db.get(User, entry.author_user_id)
            if author_u is not None:
                author_acc = ensure_arcadia_user_account(db, author_u, commit=False)
                db.execute(
                    update(ArcadiaUserAccount)
                    .where(ArcadiaUserAccount.user_id == author_u.id)
                    .values(dilong_points=ArcadiaUserAccount.dilong_points + price)
                )
                db.refresh(author_acc)
                _append_ledger(
                    db,
                    user_id=author_u.id,
                    kind="workshop_sale",
                    amount=price,
                    balance_after=int(author_acc.dilong_points or 0),
                    label=f"作品被兑换收益：{entry.name}",
                    extra={"entryId": entry.id},
                )

    new_item = {
        "id": f"itm_{uuid.uuid4().hex[:10]}",
        "name": entry.name,
        "category": entry.product_category,
        "itemType": entry.item_type,
        "quality": entry.quality,
        "quantity": int(item_block.get("quantity") or 1),
        "unit": str(item_block.get("unit") or "件"),
        "value": max(0, int(entry.redeem_price or 0)),
        "state": "完美",
        "durability": 100,
        "maxDurability": 100,
        "slot": str(item_block.get("slot") or ""),
        "description": str(disp_block.get("summary") or lore_block.get("mechanism_usage") or entry.summary or ""),
        "effects": list(item_block.get("effect") or []),
        "origin": f"兑换自阿卡狄亚网络 · {entry.world_name or '万界枢纽'}",
        "locked": False,
        "equipped": False,
    }
    target_char.setdefault("items", []).append(new_item)
    state["enabled"] = True
    sess.arcadia_state_json = json.dumps(state, ensure_ascii=False)
    db.execute(
        update(ArcadiaWorkshopEntry)
        .where(ArcadiaWorkshopEntry.id == entry.id)
        .values(downloads_count=ArcadiaWorkshopEntry.downloads_count + 1)
    )
    db.commit()
    db.refresh(acc)
    return {
        "ok": True,
        "points": int(acc.dilong_points or 0),
        "addedItem": new_item,
        "targetCharacterName": target_char.get("name") or "",
        "state": state,
    }


# ─────────────────────── 3. 万界频道（账号/角色/匿名实时留言与系统公告） ───────────────────────


@router.get("/channel/messages")
def list_arcadia_channel_messages(
    limit: int = Query(default=50, ge=1, le=200),
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    acc = ensure_arcadia_user_account(db, current_user)
    rows = db.scalars(
        select(ArcadiaChannelMessage)
        .where(ArcadiaChannelMessage.is_hidden.is_(False))
        .order_by(desc(ArcadiaChannelMessage.created_at))
        .limit(limit)
    ).all()
    rows = list(reversed(rows))

    # 批量取作者活跃时间
    uids = {r.user_id for r in rows if r.identity_mode != "anonymous"}
    acc_map: Dict[str, Any] = {}
    if uids:
        accs = db.scalars(select(ArcadiaUserAccount).where(ArcadiaUserAccount.user_id.in_(uids))).all()
        acc_map = {a.user_id: a for a in accs}

    messages_out = []
    for r in rows:
        is_anon = r.identity_mode == "anonymous"
        author_acc = None if is_anon else acc_map.get(r.user_id)
        messages_out.append(
            {
                "id": r.id,
                "identityMode": r.identity_mode,
                "displayName": "匿名旅人" if is_anon else r.display_name,
                "worldLabel": "" if is_anon else r.world_label,
                "titleBadge": "" if is_anon else r.title_badge,
                "shortCode": "" if is_anon else r.short_code,
                "activeLabel": "" if is_anon else _format_relative_active(author_acc.last_active_at if author_acc else r.created_at),
                "content": r.content,
                "isMine": r.user_id == current_user.id,
                "createdAt": r.created_at.isoformat() if r.created_at else "",
            }
        )

    upstream = get_arcadia_upstream_snapshot()
    return {
        "ok": True,
        "announcement": upstream["announcement"],
        "version": upstream["version"],
        "points": int(acc.dilong_points or 0),
        "messages": messages_out,
    }


@router.post("/channel/messages")
def post_arcadia_channel_message(
    req: ArcadiaChannelPostRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    acc = ensure_arcadia_user_account(db, current_user)
    now = datetime.now(timezone.utc)
    # 发言冷却 5 秒（管理员免冷却）
    if not current_user.is_admin and acc.last_chat_at is not None:
        last_dt = acc.last_chat_at if acc.last_chat_at.tzinfo else acc.last_chat_at.replace(tzinfo=timezone.utc)
        elapsed = (now - last_dt).total_seconds()
        if elapsed < 5.0:
            raise HTTPException(status_code=429, detail=f"发言过快，请 {int(5 - elapsed) + 1} 秒后再试")

    mode = req.identityMode.strip().lower()
    if mode not in ("account", "character", "anonymous"):
        mode = "character"
    content = req.content.strip()
    if not content:
        raise HTTPException(status_code=400, detail="留言内容不能为空")

    profile = compute_creator_profile(db, current_user, acc)
    if mode == "anonymous":
        disp_name = "匿名旅人"
        world_lbl = ""
        title_badge = ""
        short_code = ""
    elif mode == "account":
        disp_name = (current_user.nickname or "万界旅者").strip()[:80]
        world_lbl = req.worldLabel.strip()[:80] or "墨屿酒馆"
        title_badge = profile["activeTitleName"]
        short_code = acc.short_code
    else:
        disp_name = (req.displayName.strip() or current_user.nickname or "旅人")[:80]
        world_lbl = req.worldLabel.strip()[:80]
        title_badge = profile["activeTitleName"]
        short_code = acc.short_code

    msg = ArcadiaChannelMessage(
        user_id=current_user.id,
        identity_mode=mode,
        display_name=disp_name,
        world_label=world_lbl,
        title_badge=title_badge,
        short_code=short_code,
        content=content,
    )
    db.add(msg)
    acc.last_chat_at = now
    if mode != "anonymous":
        acc.last_active_at = now
        acc.chat_messages_count = int(acc.chat_messages_count or 0) + 1
    db.commit()
    db.refresh(msg)
    return {
        "ok": True,
        "message": {
            "id": msg.id,
            "identityMode": msg.identity_mode,
            "displayName": msg.display_name,
            "worldLabel": msg.world_label,
            "titleBadge": msg.title_badge,
            "shortCode": msg.short_code,
            "activeLabel": "" if mode == "anonymous" else "刚刚活跃",
            "content": msg.content,
            "isMine": True,
            "createdAt": msg.created_at.isoformat() if msg.created_at else "",
        },
        "profile": compute_creator_profile(db, current_user, acc),
    }


# ─────────────────────── 4. 任务领奖、称号、积分、档案与世界书导出 ───────────────────────


@router.post("/quests/claim")
def claim_arcadia_quest_reward(
    req: ArcadiaQuestClaimRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """领取任务狄隆奖励（核验会话真实任务、服务端数值封顶、唯一约束防并发重领并累计跨聊天成就）。"""
    char_id = req.characterId.strip()
    qid = req.questId.strip()
    if not char_id:
        raise HTTPException(status_code=400, detail="请先在角色会话中打开终端后再领取任务奖励")

    ch = db.get(Character, char_id)
    if ch is None or (not ch.is_official and ch.owner_id != current_user.id):
        raise HTTPException(status_code=404, detail="角色不存在或无权访问")
    sess = db.scalar(
        select(ChatSession).where(
            ChatSession.user_id == current_user.id,
            ChatSession.character_id == ch.id,
        )
    )
    if sess is None:
        raise HTTPException(status_code=404, detail="当前角色会话不存在")

    st = normalize_arcadia_session_state(getattr(sess, "arcadia_state_json", "{}"), ch, current_user)
    target_quest = next(
        (q for q in (st.get("quests") or []) if isinstance(q, dict) and str(q.get("id") or "").strip() == qid),
        None,
    )
    if target_quest is None:
        raise HTTPException(status_code=404, detail="当前会话中未找到该任务")

    acc = ensure_arcadia_user_account(db, current_user, commit=False)
    if str(target_quest.get("status") or "").strip().lower() == "claimed":
        db.commit()
        db.refresh(acc)
        return {
            "ok": True,
            "alreadyClaimed": True,
            "points": int(acc.dilong_points or 0),
            "profile": compute_creator_profile(db, current_user, acc),
            "state": st,
        }

    # 严格以服务端会话任务中的等级与奖励为准（单次奖励上限 500 狄隆防刷分）
    server_title = str(target_quest.get("title") or req.title or "未命名任务").strip()[:120]
    rank = str(target_quest.get("rank") or "").strip().upper()
    if rank not in ARCADIA_QUEST_RANKS:
        rank = ""
    try:
        raw_reward = int(target_quest.get("rewardDilong") or 0)
    except (TypeError, ValueError):
        raw_reward = 0
    reward = max(0, min(500, raw_reward))

    # 数据库主键 (user_id, quest_id) 幂等抢占，彻底防止并发重复领取
    try:
        with db.begin_nested():
            db.add(
                ArcadiaQuestClaim(
                    user_id=current_user.id,
                    quest_id=qid,
                    character_id=ch.id,
                    rank=rank or "E",
                    reward_dilong=reward,
                )
            )
            db.flush()
    except IntegrityError:
        target_quest["status"] = "claimed"
        sess.arcadia_state_json = json.dumps(st, ensure_ascii=False)
        db.commit()
        db.refresh(acc)
        return {
            "ok": True,
            "alreadyClaimed": True,
            "points": int(acc.dilong_points or 0),
            "profile": compute_creator_profile(db, current_user, acc),
            "state": st,
        }

    if reward > 0:
        db.execute(
            update(ArcadiaUserAccount)
            .where(ArcadiaUserAccount.user_id == current_user.id)
            .values(dilong_points=ArcadiaUserAccount.dilong_points + reward)
        )
        db.refresh(acc)
        if int(acc.dilong_points or 0) > 999999999:
            acc.dilong_points = 999999999

    # 更新跨聊天任务统计
    try:
        qstats = json.loads(acc.quest_stats_json or "{}")
        if not isinstance(qstats, dict):
            qstats = {}
    except Exception:
        qstats = {}
    by_rank = {r: int((qstats.get("byRank") or {}).get(r, 0) or 0) for r in ARCADIA_QUEST_RANKS}
    qstats["total"] = int(qstats.get("total") or 0) + 1
    if rank:
        by_rank[rank] = by_rank.get(rank, 0) + 1
    else:
        qstats["unranked"] = int(qstats.get("unranked") or 0) + 1
    qstats["byRank"] = by_rank
    acc.quest_stats_json = json.dumps(qstats, ensure_ascii=False)

    db.add(
        ArcadiaArchiveRecord(
            user_id=current_user.id,
            kind="quest_claim",
            record_key=qid,
            title=server_title,
            amount=reward,
            balance_after=int(acc.dilong_points or 0),
            data_json=json.dumps({"rank": rank, "completion": req.completionMode}, ensure_ascii=False),
        )
    )
    _append_ledger(
        db,
        user_id=current_user.id,
        kind="quest",
        amount=reward,
        balance_after=int(acc.dilong_points or 0),
        label=f"任务奖励：{server_title}",
        extra={"questId": qid, "rank": rank},
    )

    target_quest["status"] = "claimed"
    sess.arcadia_state_json = json.dumps(st, ensure_ascii=False)
    db.commit()
    db.refresh(acc)
    return {
        "ok": True,
        "alreadyClaimed": False,
        "points": int(acc.dilong_points or 0),
        "profile": compute_creator_profile(db, current_user, acc),
        "state": st,
    }


@router.post("/profile/title")
def set_arcadia_active_title(
    req: ArcadiaSetTitleRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    acc = ensure_arcadia_user_account(db, current_user)
    profile = compute_creator_profile(db, current_user, acc)
    target = next((t for t in profile["titles"] if t["id"] == req.titleId.strip() and t["unlocked"]), None)
    if target is None:
        raise HTTPException(status_code=400, detail="该称号尚未解锁或不存在")
    acc.active_title_id = target["id"]
    db.commit()
    return {"ok": True, "profile": compute_creator_profile(db, current_user, acc)}


@router.post("/profile/points")
def set_arcadia_points(
    req: ArcadiaSetPointsRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    if not current_user.is_admin:
        raise HTTPException(status_code=403, detail="仅管理员可手动校准狄隆余额")
    acc = ensure_arcadia_user_account(db, current_user)
    diff = int(req.points) - int(acc.dilong_points or 0)
    acc.dilong_points = int(req.points)
    _append_ledger(
        db,
        user_id=current_user.id,
        kind="set",
        amount=diff,
        balance_after=acc.dilong_points,
        label="管理员校准狄隆余额",
    )
    db.commit()
    return {"ok": True, "points": acc.dilong_points}


@router.get("/archive")
def get_arcadia_archive(
    characterId: str = Query(default=""),
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """加载「档案」标签页：原生剧情编年史 + 私人道具 + 草稿 + 收藏 + 兑换权快照 + 狄隆流水。"""
    ensure_arcadia_user_account(db, current_user)
    bundle = load_arcadia_archive_bundle(db, current_user, character_id=characterId.strip())
    return {"ok": True, **bundle}


@router.post("/archive")
def save_arcadia_archive_record(
    req: ArcadiaArchiveSaveRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    key = req.recordKey.strip() or f"{req.kind}_{uuid.uuid4().hex[:10]}"
    existing = db.scalar(
        select(ArcadiaArchiveRecord).where(
            ArcadiaArchiveRecord.user_id == current_user.id,
            ArcadiaArchiveRecord.kind == req.kind,
            ArcadiaArchiveRecord.record_key == key,
        )
    )
    if existing is not None:
        existing.title = req.title.strip()[:160]
        existing.data_json = json.dumps(req.data, ensure_ascii=False)
        existing.revision = int(existing.revision or 1) + 1
        existing.updated_at = datetime.now(timezone.utc)
        rec = existing
    else:
        rec = ArcadiaArchiveRecord(
            user_id=current_user.id,
            kind=req.kind,
            record_key=key,
            title=req.title.strip()[:160],
            data_json=json.dumps(req.data, ensure_ascii=False),
            revision=1,
        )
        db.add(rec)
    db.commit()
    db.refresh(rec)
    return {"ok": True, "id": rec.id, "key": rec.record_key, "revision": rec.revision}


@router.delete("/archive/{record_id}")
def delete_arcadia_archive_record(
    record_id: str,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    rec = db.get(ArcadiaArchiveRecord, record_id)
    if rec is None or rec.user_id != current_user.id or rec.kind not in ("private", "draft"):
        raise HTTPException(status_code=404, detail="归档记录不存在")
    db.delete(rec)
    db.commit()
    return {"ok": True, "deletedId": record_id}


@router.post("/export-worldbook")
def export_arcadia_to_worldbook_route(
    req: ArcadiaExportWorldbookRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    try:
        return export_arcadia_item_to_worldbook(
            db,
            current_user,
            item_data=req.item,
            character_id=req.characterId,
            worldbook_title=req.worldbookTitle,
        )
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc))


# ─────────────────────── 5. AI 编辑与可选外接上游服务端代理 ───────────────────────


@router.post("/ai-edit")
async def arcadia_ai_edit_route(
    req: ArcadiaAiEditRequest,
    current_user: User = Depends(get_current_user),
):
    """阿卡狄亚终端右上角「AI 编辑」：直连酒馆已有模型，支持剧情自动同步或自然语言结构化改写。"""
    try:
        return await run_arcadia_ai_edit(
            user_id=current_user.id,
            character_id=req.characterId,
            mode=req.mode,
            instruction=req.instruction,
            requested_model=req.model,
        )
    except LookupError as exc:
        raise HTTPException(status_code=404, detail=str(exc))
    except PermissionError as exc:
        raise HTTPException(status_code=402, detail=str(exc))
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc))


@router.put("/external-server")
async def save_arcadia_external_server_config(
    req: ArcadiaExternalServerConfigRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    clean_url = req.serverUrl.strip().rstrip("/")
    if clean_url:
        try:
            await asyncio.to_thread(validate_public_https_url, clean_url)
        except ValueError as exc:
            raise HTTPException(status_code=400, detail=str(exc))
    acc = ensure_arcadia_user_account(db, current_user)
    prev_origin = (urlparse(acc.external_server_url or "").netloc or "").lower()
    next_origin = (urlparse(clean_url).netloc or "").lower() if clean_url else ""
    new_token = req.token.strip()
    acc.external_server_url = clean_url
    if not clean_url or req.clearToken:
        acc.external_token = ""
    elif new_token:
        acc.external_token = new_token
    elif prev_origin and next_origin and prev_origin != next_origin:
        # 切换到了不同的外部主机且未提供新令牌时，主动清空旧主机令牌防止凭据泄露给第三方服务器
        acc.external_token = ""
    db.commit()
    return {
        "ok": True,
        "externalServerUrl": acc.external_server_url,
        "hasExternalToken": bool(acc.external_token),
    }


@router.post("/external-proxy")
async def arcadia_external_proxy_route(
    req: ArcadiaExternalProxyRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    acc = ensure_arcadia_user_account(db, current_user)
    if not acc.external_server_url:
        raise HTTPException(status_code=400, detail="尚未配置外部 ArcadiaItemWorkshop-v2 服务器地址")
    try:
        return await proxy_external_arcadia_request(
            base_url=acc.external_server_url,
            path=req.path,
            method=req.method,
            token=acc.external_token,
            body=req.body,
        )
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc))
    except Exception as exc:
        safe_msg = sanitize_upstream_error_text(str(exc), fallback="外部服务端连接异常")
        raise HTTPException(status_code=502, detail=f"连接外部阿卡狄亚服务端失败：{safe_msg[:180]}")
