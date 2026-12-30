"""墨屿酒馆原生「阿卡狄亚终端」（Arcadia Terminal · 对齐 QingyuanSTUDIO/ArcadiaItemWorkshop-v2）REST API 路由。"""

from __future__ import annotations

import asyncio
from datetime import datetime, timezone
import hashlib
import json
import re
from typing import Any, Dict, List, Optional
from urllib.parse import quote, urlencode, urlparse
import uuid

from fastapi import APIRouter, Depends, HTTPException, Query
from pydantic import BaseModel, Field
from sqlalchemy import desc, or_, select, update
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session

from ..core.database import get_db
from ..core.security import get_current_user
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
from ..services.arcadia_hydration import (
    apply_quest_reward_effects_to_state,
    hydrate_arcadia_state_from_database,
    infer_quest_from_task_hall,
    normalize_quest_record,
    normalize_quest_reward_effects,
)
from ..services.arcadia_service import (
    ARCADIA_QUALITIES,
    ARCADIA_QUEST_RANKS,
    V2_TO_V1_LEGACY_CATEGORY,
    _append_ledger,
    _build_v2_item_package,
    _extract_upstream_error,
    _format_relative_active,
    _is_accidental_v1_empty_creation,
    build_workshop_item_worldbook_payload,
    classify_external_arcadia_protocol,
    cleanup_accidental_external_entry,
    compute_creator_profile,
    delete_user_collected_external_workshop_item,
    detect_external_arcadia_protocol,
    ensure_arcadia_user_account,
    ensure_default_workshop_seeded,
    export_arcadia_item_to_worldbook,
    extract_upstream_license_items,
    filter_workshop_items,
    find_user_collected_external_workshop_item,
    get_arcadia_upstream_snapshot,
    load_arcadia_archive_bundle,
    load_external_collected_ids,
    load_user_collected_external_workshop_items,
    login_external_arcadia_server,
    normalize_arcadia_session_state,
    normalize_upstream_chat_messages,
    normalize_upstream_workshop_items,
    proxy_external_arcadia_request,
    record_external_workshop_collection,
    register_external_arcadia_server,
    run_arcadia_ai_edit,
    serialize_workshop_entry,
    sync_arcadia_upstream,
    sync_collected_workshop_item_to_session,
    validate_public_arcadia_server_url,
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
    source: str = Field(default="auto", max_length=16)  # auto | external | local


class ArcadiaCollectRequest(BaseModel):
    free: bool = False
    expectedPrice: int = Field(default=0, ge=0, le=999999999)
    ifUpdatedAt: str = Field(default="", max_length=64)
    source: str = Field(default="auto", max_length=16)
    characterId: str = Field(default="", max_length=64)
    externalItem: Optional[Dict[str, Any]] = None


class ArcadiaRedeemToBagRequest(BaseModel):
    characterId: str = Field(min_length=1, max_length=64)
    targetRoleCharId: str = Field(default="", max_length=64)
    source: str = Field(default="auto", max_length=16)
    externalItem: Optional[Dict[str, Any]] = None


class ArcadiaChannelPostRequest(BaseModel):
    identityMode: str = Field(default="character", max_length=16)  # account | character | anonymous
    displayName: str = Field(default="", max_length=80)
    worldLabel: str = Field(default="", max_length=80)
    content: str = Field(min_length=1, max_length=1000)
    source: str = Field(default="auto", max_length=16)  # auto | external | local


class ArcadiaQuestClaimRequest(BaseModel):
    characterId: str = Field(default="", max_length=64)
    questId: str = Field(min_length=1, max_length=64)
    title: str = Field(min_length=1, max_length=100)
    rank: str = Field(default="E", max_length=8)
    rewardDilong: int = Field(default=20, ge=0, le=99999)
    completionMode: str = Field(default="manual", max_length=16)


class ArcadiaAcceptTaskHallRequest(BaseModel):
    characterId: str = Field(min_length=1, max_length=64)
    targetRoleCharId: str = Field(default="", max_length=64)
    taskId: str = Field(default="", max_length=80)
    title: str = Field(min_length=1, max_length=120)
    category: str = Field(default="任务大厅", max_length=40)
    kind: str = Field(default="rule", max_length=24)
    content: str = Field(default="", max_length=6000)
    rank: str = Field(default="", max_length=8)
    rewardDilong: Optional[int] = Field(default=None, ge=0, le=500)
    objectives: Optional[List[str]] = None
    rewardEffects: Optional[List[Dict[str, Any]]] = None


class ArcadiaExternalAuthRequest(BaseModel):
    serverUrl: str = Field(min_length=8, max_length=512)
    username: str = Field(min_length=1, max_length=64)
    password: str = Field(min_length=1, max_length=128)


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
    protagonistName: str = Field(default="", max_length=64)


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


def _resolve_network_source(acc: ArcadiaUserAccount, requested_source: str) -> str:
    mode = (requested_source or "auto").strip().lower()
    has_ext = bool((acc.external_server_url or "").strip() and (acc.external_token or "").strip())
    if mode == "local":
        return "local"
    if mode == "external":
        if not has_ext:
            raise HTTPException(
                status_code=401,
                detail="尚未登录原插件服务器，请先填写原服地址并使用账号密码登录",
            )
        return "external"
    return "external" if has_ext else "local"


def _persist_external_profile_snapshot(
    db: Session,
    acc: ArcadiaUserAccount,
    *,
    user_data: Optional[Dict[str, Any]] = None,
    creator_data: Optional[Dict[str, Any]] = None,
    commit: bool = True,
) -> None:
    try:
        cur = json.loads(getattr(acc, "external_profile_json", "{}") or "{}")
        if not isinstance(cur, dict):
            cur = {}
    except Exception:
        cur = {}
    src = user_data if isinstance(user_data, dict) else (creator_data if isinstance(creator_data, dict) else {})
    if src:
        for k in ("id", "username", "role", "points", "shortCode", "activeTitle", "activeTitleName"):
            if k in src and src[k] is not None:
                cur[k] = src[k]
        if str(src.get("username") or "").strip():
            acc.external_username = str(src["username"]).strip()[:80]
        acc.external_profile_json = json.dumps(cur, ensure_ascii=False)
        if commit:
            db.commit()
        else:
            db.flush()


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
    hydration_stats: Dict[str, Any] = {}
    if characterId.strip():
        ch, sess = _get_or_create_session(db, current_user, characterId.strip())
        raw_before = getattr(sess, "arcadia_state_json", "{}") or "{}"
        base_state = normalize_arcadia_session_state(raw_before, ch, current_user)
        # 每次引导自动从记忆库/世界书/MVU/上下文轻量同步，自动清除被误认的非人物卡名并补全整个世界识别统计
        sess_state, hydration_stats = hydrate_arcadia_state_from_database(
            db, current_user, ch, sess, base_state, force_refresh=False
        )
        new_json = json.dumps(sess_state, ensure_ascii=False)
        if new_json != raw_before:
            sess.arcadia_state_json = new_json
            db.commit()
    else:
        sess_state = normalize_arcadia_session_state({}, None, current_user)

    profile = compute_creator_profile(db, current_user, acc)
    return {
        "ok": True,
        "upstream": upstream,
        "profile": profile,
        "state": sess_state,
        "hydration": hydration_stats,
    }


@router.post("/session/{character_id}/sync-from-db")
def sync_arcadia_from_database_route(
    character_id: str,
    forceRefresh: bool = Query(default=True),
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """手动触发从数据库（记忆库表格/ACU表/MVU/世界书全量词条/剧情状态）与近期上下文全量拉取人物 7 大模块与整个世界。"""
    ch, sess = _get_or_create_session(db, current_user, character_id)
    base_state = normalize_arcadia_session_state(getattr(sess, "arcadia_state_json", "{}"), ch, current_user)
    hydrated, stats = hydrate_arcadia_state_from_database(
        db, current_user, ch, sess, base_state, force_refresh=forceRefresh
    )
    sess.arcadia_state_json = json.dumps(hydrated, ensure_ascii=False)
    db.commit()
    return {
        "ok": True,
        "state": hydrated,
        "stats": stats,
    }


@router.put("/session/{character_id}/state")
def save_arcadia_session_state_route(
    character_id: str,
    req: ArcadiaSessionStateSaveRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """保存当前角色会话的阿卡狄亚终端状态（人物 7 大模块/物品/装备/任务/世界全貌/正文注入开关），
    并当玩家手动修改主角/配角定位时，自动维护唯一主角顺序并同步写入记忆库身份锚点（identityProfiles），防下次同步覆写。
    """
    ch, sess = _get_or_create_session(db, current_user, character_id)
    prev_state = normalize_arcadia_session_state(getattr(sess, "arcadia_state_json", "{}"), ch, current_user)
    prev_protag = next(
        (c for c in (prev_state.get("characters") or []) if isinstance(c, dict) and c.get("role") == "protagonist"),
        None,
    )
    prev_protag_id = str(prev_protag.get("id") or "") if isinstance(prev_protag, dict) else ""
    prev_protag_name = str(prev_protag.get("name") or "").strip() if isinstance(prev_protag, dict) else ""

    norm = normalize_arcadia_session_state(req.state, ch, current_user)
    chars = [c for c in (norm.get("characters") or []) if isinstance(c, dict)]

    # 强制维护唯一主角秩序：若前端传来了多个 protagonist（例如玩家将新角色设为主角），优先保留新提拔者并把旧主角降级为重要角色
    protag_indices = [i for i, c in enumerate(chars) if c.get("role") == "protagonist"]
    chosen_protag: Optional[Dict[str, Any]] = None
    if len(protag_indices) > 1:
        chosen_idx = next(
            (i for i in protag_indices if str(chars[i].get("id") or "") != prev_protag_id),
            protag_indices[0],
        )
        for i in protag_indices:
            if i != chosen_idx:
                chars[i]["role"] = "major"
                if str(chars[i].get("relation") or "").strip() == "本人":
                    chars[i]["relation"] = "剧情人物"
        chosen_protag = chars.pop(chosen_idx)
        chars.insert(0, chosen_protag)
    elif len(protag_indices) == 1:
        chosen_idx = protag_indices[0]
        chosen_protag = chars[chosen_idx]
        if chosen_idx != 0:
            chars.pop(chosen_idx)
            chars.insert(0, chosen_protag)
    norm["characters"] = chars

    # 若主角发生变更（或用户手动确认了具体非占位主角名），同步持久化写入 memory_db_json.identityProfiles，
    # 保证后续「数据库拉取」「AI 编辑」「语义记忆提取」永久尊重用户指定的主角与配角身份！
    chosen_protag_id = str(chosen_protag.get("id") or "") if isinstance(chosen_protag, dict) else ""
    chosen_protag_name = str(chosen_protag.get("name") or "").strip() if isinstance(chosen_protag, dict) else ""
    protag_changed = bool(chosen_protag_name) and (
        chosen_protag_id != prev_protag_id or chosen_protag_name != prev_protag_name
    )
    if protag_changed and not re.fullmatch(r"(?:角色|人物|NPC|char(?:acter)?)\s*\d+", chosen_protag_name, re.IGNORECASE):
        try:
            mem_cfg = json.loads(getattr(sess, "memory_db_json", "{}") or "{}")
            if not isinstance(mem_cfg, dict):
                mem_cfg = {}
            id_prof = mem_cfg.get("identityProfiles")
            if not isinstance(id_prof, dict):
                id_prof = {}
            p_aliases = [str(x).strip() for x in (id_prof.get("playerAliases") or []) if str(x).strip()]
            npc_aliases = [str(x).strip() for x in (id_prof.get("npcAliases") or []) if str(x).strip()]
            # 新主角置顶 playerAliases，并从 npcAliases 移出
            p_aliases = [chosen_protag_name] + [x for x in p_aliases if x.lower() != chosen_protag_name.lower()]
            npc_aliases = [x for x in npc_aliases if x.lower() != chosen_protag_name.lower()]
            # 若旧主角被降级成了配角且是有效具名角色，从 playerAliases 移除并加入 npcAliases
            if (
                prev_protag_name
                and prev_protag_name.lower() != chosen_protag_name.lower()
                and any(
                    isinstance(c, dict)
                    and str(c.get("name") or "").strip().lower() == prev_protag_name.lower()
                    and c.get("role") != "protagonist"
                    for c in chars
                )
            ):
                p_aliases = [x for x in p_aliases if x.lower() != prev_protag_name.lower()]
                if not any(x.lower() == prev_protag_name.lower() for x in npc_aliases):
                    npc_aliases.insert(0, prev_protag_name)
            id_prof["playerAliases"] = p_aliases[:16]
            id_prof["npcAliases"] = npc_aliases[:32]
            mem_cfg["identityProfiles"] = id_prof
            sess.memory_db_json = json.dumps(mem_cfg, ensure_ascii=False)
        except Exception:
            pass

    sess.arcadia_state_json = json.dumps(norm, ensure_ascii=False)
    db.commit()
    return {"ok": True, "state": norm}


# ─────────────────────── 2. 阿卡狄亚网络：工坊、主线道具、赞踩、收录与兑换（支持原插件联机服 + 本地服双模） ───────────────────────


@router.get("/workshop")
async def list_arcadia_workshop(
    scope: str = Query(default="all"),  # all | collected | workshop | default_item
    productCategory: str = Query(default=""),
    itemType: str = Query(default=""),
    quality: str = Query(default=""),
    tag: str = Query(default=""),
    q: str = Query(default=""),
    mine: bool = Query(default=False),
    sort: str = Query(default="newest"),
    limit: int = Query(default=30, ge=1, le=80),
    offset: int = Query(default=0, ge=0),
    source: str = Query(default="auto"),  # auto | external | local
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """多维筛选阿卡狄亚创意工坊与主线道具目录（支持原插件联机服实时拉取与墨屿本地服双模式）。"""
    ensure_default_workshop_seeded(db)
    acc = ensure_arcadia_user_account(db, current_user)
    active_source = _resolve_network_source(acc, source)

    if active_source == "external":
        ext_items: List[Dict[str, Any]] = []
        ext_points: Optional[int] = None
        ext_user = str(getattr(acc, "external_username", "") or "")
        ext_base = str(acc.external_server_url or "")
        ext_tok = str(acc.external_token or "")
        # 探测原服协议代际（v1 如 0.1.0 无 /api/archive 与 /api/default-items，跳过冗余 404 探测更快更稳）
        ext_proto = await detect_external_arcadia_protocol(db, acc)
        # 读取墨屿本地为当前原插件服账号持久化的已收录条目 ID（兜底兼容不返回 owned 的旧版/社区服）
        merged_owned_ids: set[str] = load_external_collected_ids(
            db,
            current_user.id,
            server_url=ext_base,
            external_username=ext_user,
        )
        # 上游工坊允许 limit 为 10 / 20 / 50
        up_limit = 50 if limit >= 30 else (20 if limit >= 15 else 10)
        try:
            async def _fetch_upstream_licenses() -> set[str]:
                if ext_proto != "v2":
                    return set()
                try:
                    lic_res = await proxy_external_arcadia_request(
                        base_url=ext_base,
                        path="/api/archive?kind=license&limit=100",
                        method="GET",
                        token=ext_tok,
                    )
                    if lic_res.get("ok") and isinstance(lic_res.get("data"), dict):
                        return {
                            x["entryId"]
                            for x in extract_upstream_license_items(lic_res["data"])
                            if x.get("entryId")
                        }
                except Exception:
                    pass
                return set()

            async def _fetch_upstream_me() -> Optional[Dict[str, Any]]:
                try:
                    me_res = await proxy_external_arcadia_request(
                        base_url=ext_base,
                        path="/api/auth/me",
                        method="GET",
                        token=ext_tok,
                    )
                    if me_res.get("ok") and isinstance(me_res.get("data"), dict):
                        u_info = me_res["data"].get("user")
                        if isinstance(u_info, dict):
                            return u_info
                except Exception:
                    pass
                return None

            async def _fetch_workshop_page() -> Optional[Dict[str, Any]]:
                if not (scope in ("all", "workshop", "collected") or mine):
                    return None
                params: Dict[str, Any] = {"limit": up_limit, "offset": offset}
                if mine:
                    params["mine"] = "1"
                if productCategory.strip() and productCategory.strip() != "全部":
                    params["productCategory"] = productCategory.strip()
                if itemType.strip() and itemType.strip() != "全部":
                    params["itemType"] = itemType.strip()
                if quality.strip() and quality.strip() != "全部":
                    params["quality"] = quality.strip()
                if tag.strip():
                    params["tag"] = tag.strip()
                if q.strip():
                    params["q"] = q.strip()
                if sort in ("likes_desc", "downloads_desc", "oldest", "newest"):
                    params["sort"] = sort
                qs = urlencode(params)
                return await proxy_external_arcadia_request(
                    base_url=ext_base,
                    path=f"/api/worldbook/workshop?{qs}",
                    method="GET",
                    token=ext_tok,
                )

            async def _fetch_default_items() -> Optional[Dict[str, Any]]:
                if ext_proto != "v2" or mine or scope not in ("all", "default_item"):
                    return None
                try:
                    return await proxy_external_arcadia_request(
                        base_url=ext_base,
                        path=f"/api/default-items?offset={offset}",
                        method="GET",
                        token=ext_tok,
                    )
                except Exception:
                    return None

            ws_res, d_res, upstream_lic_ids, me_user = await asyncio.gather(
                _fetch_workshop_page(),
                _fetch_default_items(),
                _fetch_upstream_licenses(),
                _fetch_upstream_me(),
            )
            merged_owned_ids |= upstream_lic_ids

            if ws_res is not None:
                if ws_res.get("status") == 401:
                    raise HTTPException(status_code=401, detail="原插件服务器登录已失效，请重新使用账号密码登录")
                if not ws_res.get("ok"):
                    raise HTTPException(
                        status_code=502,
                        detail=_extract_upstream_error(ws_res.get("data"), f"原服兑换中心异常（HTTP {ws_res.get('status')}）"),
                    )
                data_obj = ws_res.get("data") if isinstance(ws_res.get("data"), dict) else {}
                ws_norm = normalize_upstream_workshop_items(
                    data_obj,
                    scope="workshop",
                    current_username=ext_user,
                    owned_ids=merged_owned_ids,
                )
                has_local_filter = bool(
                    (productCategory.strip() and productCategory.strip() != "全部")
                    or (itemType.strip() and itemType.strip() != "全部")
                    or (quality.strip() and quality.strip() != "全部")
                    or tag.strip()
                    or q.strip()
                )
                upstream_supports_v2_filter = bool(data_obj.get("qualityFilter") or data_obj.get("tagFilter"))
                # 兼容 v1 / 旧版原插件服：若上游忽略了 productCategory/quality（未声明 v2 过滤标志）且首页命中不足，
                # 自动并发按 v1 category 映射或顺延翻页多拉最多 3 页候选条目，再执行严格二次过滤，既不漏数据也不混入无关分类！
                if has_local_filter and not upstream_supports_v2_filter:
                    ws_filtered = filter_workshop_items(
                        ws_norm,
                        product_category=productCategory,
                        item_type=itemType,
                        quality=quality,
                        tag=tag,
                        q=q,
                        mine=mine,
                        current_username=ext_user,
                    )
                    extra_tasks = []
                    v1_cat = V2_TO_V1_LEGACY_CATEGORY.get(productCategory.strip(), "")
                    if v1_cat and not mine:
                        v1_params: Dict[str, Any] = {"limit": up_limit, "offset": offset, "category": v1_cat}
                        if q.strip():
                            v1_params["q"] = q.strip()
                        extra_tasks.append(
                            proxy_external_arcadia_request(
                                base_url=ext_base,
                                path=f"/api/worldbook/workshop?{urlencode(v1_params)}",
                                method="GET",
                                token=ext_tok,
                            )
                        )
                    up_total = int(data_obj.get("total") or 0)
                    page_step = max(len(ws_norm), 10)
                    if len(ws_filtered) < limit and up_total > offset + page_step:
                        for page_idx in range(1, 4):
                            nxt_off = offset + page_step * page_idx
                            if nxt_off >= up_total:
                                break
                            p_more: Dict[str, Any] = {"limit": up_limit, "offset": nxt_off}
                            if mine:
                                p_more["mine"] = "1"
                            if q.strip():
                                p_more["q"] = q.strip()
                            extra_tasks.append(
                                proxy_external_arcadia_request(
                                    base_url=ext_base,
                                    path=f"/api/worldbook/workshop?{urlencode(p_more)}",
                                    method="GET",
                                    token=ext_tok,
                                )
                            )
                    if extra_tasks:
                        extra_results = await asyncio.gather(*extra_tasks, return_exceptions=True)
                        seen_ws_ids = {x["id"] for x in ws_norm}
                        for er in extra_results:
                            if isinstance(er, dict) and er.get("ok") and isinstance(er.get("data"), dict):
                                more_items = normalize_upstream_workshop_items(
                                    er["data"],
                                    scope="workshop",
                                    current_username=ext_user,
                                    owned_ids=merged_owned_ids,
                                )
                                for mi in more_items:
                                    if mi["id"] not in seen_ws_ids:
                                        seen_ws_ids.add(mi["id"])
                                        ws_norm.append(mi)
                ext_items.extend(ws_norm)

            if d_res is not None and d_res.get("ok") and isinstance(d_res.get("data"), dict):
                def_items = normalize_upstream_workshop_items(
                    d_res["data"],
                    scope="default_item",
                    current_username=ext_user,
                    owned_ids=merged_owned_ids,
                )
                ext_items.extend(def_items)

            # 当筛选「已收录」时，把当前原服账号本地已持久化的收录条目也补并进来（避免原服翻页漏显示），且只保留 owned=True
            if scope == "collected" and not mine:
                ext_origin_norm = ext_base.strip().rstrip("/").lower()
                ext_user_low = ext_user.strip().lower()
                seen_ws_cur = {x["id"] for x in ext_items}
                for cached_row in load_user_collected_external_workshop_items(db, current_user.id):
                    c_url = str(cached_row.get("externalServerUrl") or "").strip().rstrip("/").lower()
                    c_user = str(cached_row.get("externalUsername") or "").strip().lower()
                    if ext_origin_norm and c_url and c_url != ext_origin_norm:
                        continue
                    if ext_user_low and c_user and c_user != ext_user_low:
                        continue
                    if cached_row["id"] not in seen_ws_cur:
                        seen_ws_cur.add(cached_row["id"])
                        ext_items.append({**cached_row, "source": "external", "owned": True})
                ext_items = [x for x in ext_items if x.get("owned")]

            # 无论原插件服是 v2 还是 v1，最终统一做一次严格本地过滤与去重，彻底杜绝切换分类/品质标签后仍返回无关商品
            ext_items = filter_workshop_items(
                ext_items,
                product_category=productCategory,
                item_type=itemType,
                quality=quality,
                tag=tag,
                q=q,
                mine=mine,
                current_username=ext_user,
            )
            dedup_ext: List[Dict[str, Any]] = []
            seen_final_ids: set[str] = set()
            for item_row in ext_items:
                if item_row["id"] not in seen_final_ids:
                    seen_final_ids.add(item_row["id"])
                    dedup_ext.append(item_row)
            ext_items = dedup_ext

            if isinstance(me_user, dict) and "points" in me_user:
                ext_points = int(me_user["points"] or 0)
                _persist_external_profile_snapshot(db, acc, user_data=me_user)
        except HTTPException:
            raise
        except ValueError as exc:
            raise HTTPException(status_code=400, detail=str(exc))
        except Exception as exc:
            # 当用户查看「已收录」而原插件服临时离线不可达时，自动降级返回本地收录缓存确保离线仍可用
            if scope == "collected" and not mine:
                offline_items = filter_workshop_items(
                    load_user_collected_external_workshop_items(db, current_user.id),
                    product_category=productCategory,
                    item_type=itemType,
                    quality=quality,
                    tag=tag,
                    q=q,
                    mine=False,
                )
                return {
                    "ok": True,
                    "source": "local",
                    "offlineFallback": True,
                    "total": len(offline_items),
                    "limit": limit,
                    "offset": offset,
                    "points": int(acc.dilong_points or 0),
                    "items": offline_items[offset : offset + limit],
                }
            raise HTTPException(
                status_code=502,
                detail=f"无法连接原插件服务器兑换中心：{sanitize_upstream_error_text(str(exc), fallback='网络异常')[:180]}",
            )

        prof = compute_creator_profile(db, current_user, acc)
        return {
            "ok": True,
            "source": "external",
            "serverUrl": acc.external_server_url,
            "externalUsername": prof["externalUsername"],
            "total": len(ext_items),
            "limit": limit,
            "offset": offset,
            "points": ext_points if ext_points is not None else prof["externalPoints"],
            "items": ext_items[:limit],
        }

    # ── 墨屿本地服市场（永久合并用户从原插件服收录落盘到本地的离线道具，离线/退出原服永不丢失） ──
    stmt = select(ArcadiaWorkshopEntry).where(ArcadiaWorkshopEntry.status == "published")
    if mine:
        stmt = stmt.where(ArcadiaWorkshopEntry.author_user_id == current_user.id)
    all_rows = list(db.scalars(stmt).all())
    all_entry_ids = [r.id for r in all_rows]
    inter_map: Dict[str, ArcadiaWorkshopInteraction] = {}
    if all_entry_ids:
        inters = db.scalars(
            select(ArcadiaWorkshopInteraction).where(
                ArcadiaWorkshopInteraction.user_id == current_user.id,
                ArcadiaWorkshopInteraction.entry_id.in_(all_entry_ids),
            )
        ).all()
        inter_map = {i.entry_id: i for i in inters}

    merged_local: List[Dict[str, Any]] = []
    seen_local_ids: set[str] = set()

    # 1. 先放入从原插件服收录并保存在本地市场的离线副本（置前优先展示，支持离线看详情与直接兑换入袋）
    cached_ext_items: List[Dict[str, Any]] = []
    if not mine:
        cached_ext_items = load_user_collected_external_workshop_items(db, current_user.id)
        for c_it in cached_ext_items:
            cid = str(c_it.get("id") or "")
            if cid and cid not in seen_local_ids:
                seen_local_ids.add(cid)
                merged_local.append(c_it)

    # 2. 再合并墨屿本地市场原生主线目录与本地工坊条目
    for row in all_rows:
        if row.id in seen_local_ids:
            continue
        seen_local_ids.add(row.id)
        merged_local.append(
            serialize_workshop_entry(
                row,
                interaction=inter_map.get(row.id),
                current_user_id=current_user.id,
            )
        )

    # 3. 来源范围筛选（all | collected | workshop | default_item）
    if scope == "collected":
        merged_local = [it for it in merged_local if bool(it.get("owned"))]
    elif scope in ("workshop", "default_item"):
        merged_local = [it for it in merged_local if str(it.get("scope") or "workshop") == scope]

    # 4. 统一多维精准筛选（分类 / 子类 / 品质 / 标签 / 关键词）
    filtered_items = filter_workshop_items(
        merged_local,
        product_category=productCategory,
        item_type=itemType,
        quality=quality,
        tag=tag,
        q=q,
        mine=mine,
    )

    # 5. 排序（newest 默认确保刚收录到本地市场的物品排在前列）
    if sort == "likes_desc":
        filtered_items.sort(
            key=lambda x: (int(x.get("likesCount") or 0), str(x.get("updatedAt") or "")),
            reverse=True,
        )
    elif sort == "downloads_desc":
        filtered_items.sort(
            key=lambda x: (int(x.get("downloadsCount") or 0), str(x.get("updatedAt") or "")),
            reverse=True,
        )
    elif sort == "oldest":
        filtered_items.sort(key=lambda x: str(x.get("createdAt") or x.get("updatedAt") or ""))
    else:
        filtered_items.sort(
            key=lambda x: (
                1 if x.get("offlineCached") else 0,
                str(x.get("updatedAt") or x.get("createdAt") or ""),
            ),
            reverse=True,
        )

    total = len(filtered_items)
    page_items = filtered_items[offset : offset + limit]

    return {
        "ok": True,
        "source": "local",
        "total": total,
        "cachedExternalCount": len(cached_ext_items),
        "limit": limit,
        "offset": offset,
        "points": int(acc.dilong_points or 0),
        "items": page_items,
    }


@router.get("/workshop/{entry_id}")
async def get_arcadia_workshop_item_detail(
    entry_id: str,
    source: str = Query(default="auto"),  # auto | external | local
    scope: str = Query(default="workshop"),  # workshop | default_item
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """获取兑换中心单个商品的完整详情（兼容墨屿本地服与原插件联机服 v1/v2；上游无单条详情端点时优雅回退列表快照）。"""
    ensure_default_workshop_seeded(db)
    acc = ensure_arcadia_user_account(db, current_user)
    use_external = (
        source == "external"
        or (source == "auto" and bool((acc.external_server_url or "").strip() and (acc.external_token or "").strip()))
    )
    if use_external and (acc.external_server_url or "").strip() and (acc.external_token or "").strip():
        ext_base = (acc.external_server_url or "").strip().rstrip("/")
        ext_tok = (acc.external_token or "").strip()
        ext_user = (acc.external_username or "").strip()
        owned_ids = load_external_collected_ids(
            db,
            current_user.id,
            server_url=ext_base,
            external_username=ext_user,
        )
        safe_id = quote(entry_id.strip(), safe="")
        candidate_paths = (
            [f"/api/default-items/{safe_id}", f"/api/worldbook/workshop/{safe_id}"]
            if scope == "default_item"
            else [f"/api/worldbook/workshop/{safe_id}", f"/api/default-items/{safe_id}"]
        )
        for path in candidate_paths:
            try:
                res = await proxy_external_arcadia_request(
                    base_url=ext_base,
                    path=path,
                    method="GET",
                    token=ext_tok,
                )
            except Exception:
                continue
            if not res.get("ok"):
                continue
            raw_data = res.get("data")
            raw_row: Optional[Dict[str, Any]] = None
            if isinstance(raw_data, dict):
                if isinstance(raw_data.get("item"), dict):
                    raw_row = raw_data["item"]
                elif isinstance(raw_data.get("entry"), dict):
                    raw_row = raw_data["entry"]
                elif isinstance(raw_data.get("data"), dict):
                    raw_row = raw_data["data"]
                elif raw_data.get("id") or raw_data.get("name") or raw_data.get("content"):
                    raw_row = raw_data
            if raw_row is None:
                continue
            row_scope = "default_item" if path.startswith("/api/default-items/") else "workshop"
            if not raw_row.get("id"):
                raw_row = {**raw_row, "id": entry_id}
            norm_list = normalize_upstream_workshop_items(
                {"items": [raw_row]},
                scope=row_scope,
                current_username=ext_user,
                owned_ids=owned_ids,
            )
            if norm_list:
                return {
                    "ok": True,
                    "source": "external",
                    "item": norm_list[0],
                }
        # 若原服无单条详情接口，优先检查当前用户是否已有本地离线收录副本，否则优雅回退列表快照
        cached_ext_hit = find_user_collected_external_workshop_item(db, current_user.id, entry_id)
        if cached_ext_hit is not None:
            return {
                "ok": True,
                "source": "external",
                "item": {**cached_ext_hit, "source": "external"},
            }
        return {
            "ok": True,
            "source": "external",
            "fallbackToSnapshot": True,
            "item": None,
        }

    row = db.get(ArcadiaWorkshopEntry, entry_id)
    if row is None or row.status != "published":
        # 离线/本地服分支：若为从原插件服收录落盘到本地市场的离线副本，直接返回完整详情
        cached_ext = find_user_collected_external_workshop_item(db, current_user.id, entry_id)
        if cached_ext is not None:
            return {
                "ok": True,
                "source": "local_cached",
                "item": cached_ext,
            }
        raise HTTPException(status_code=404, detail="兑换中心商品不存在或已下架")
    inter = db.scalar(
        select(ArcadiaWorkshopInteraction).where(
            ArcadiaWorkshopInteraction.user_id == current_user.id,
            ArcadiaWorkshopInteraction.entry_id == row.id,
        )
    )
    return {
        "ok": True,
        "source": "local",
        "item": serialize_workshop_entry(
            row,
            interaction=inter,
            current_user_id=current_user.id,
        ),
    }


@router.post("/workshop")
async def publish_arcadia_workshop_item(
    req: ArcadiaWorkshopCreateRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """按 arcadia-item v2 规范发布新道具到阿卡狄亚创意工坊（支持原插件联机服直传与本地服）。"""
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

    active_source = _resolve_network_source(acc, req.source)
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
        author_name=acc.external_username if active_source == "external" and acc.external_username else (current_user.nickname or "万界旅者"),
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

    if active_source == "external":
        try:
            res = await proxy_external_arcadia_request(
                base_url=acc.external_server_url,
                path="/api/worldbook/workshop",
                method="POST",
                token=acc.external_token,
                body={
                    "name": req.name.strip(),
                    "category": V2_TO_V1_LEGACY_CATEGORY.get(cat, "商品"),
                    "productCategory": cat,
                    "itemType": item_type,
                    "quality": quality,
                    "content": json.dumps(pkg, ensure_ascii=False),
                    "worldbookName": req.worldName.strip() or "阿卡狄亚",
                    "enabled": True,
                },
            )
        except Exception as exc:
            raise HTTPException(
                status_code=502,
                detail=f"上传至原插件服务器失败：{sanitize_upstream_error_text(str(exc), fallback='网络异常')[:180]}",
            )
        if res.get("status") == 401:
            raise HTTPException(status_code=401, detail="原插件服务器登录已失效，请重新登录")
        if not res.get("ok"):
            raise HTTPException(
                status_code=res.get("status") or 400,
                detail=_extract_upstream_error(res.get("data"), "上传至原插件服务器失败"),
            )
        up_data = res.get("data") if isinstance(res.get("data"), dict) else {}
        up_item = up_data.get("item") if isinstance(up_data.get("item"), dict) else up_data
        norm_list = normalize_upstream_workshop_items({"items": [up_item]}, scope="workshop", current_username=acc.external_username or "")
        return {
            "ok": True,
            "source": "external",
            "item": norm_list[0] if norm_list else up_item,
            "profile": compute_creator_profile(db, current_user, acc),
        }

    dup = db.scalar(
        select(ArcadiaWorkshopEntry.id).where(
            ArcadiaWorkshopEntry.entry_scope == "workshop",
            ArcadiaWorkshopEntry.status == "published",
            ArcadiaWorkshopEntry.name == req.name.strip(),
        )
    )
    if dup is not None:
        raise HTTPException(status_code=409, detail="工坊中已存在同名作品，请更换道具名称")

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
        "source": "local",
        "item": serialize_workshop_entry(entry, current_user_id=current_user.id),
        "profile": compute_creator_profile(db, current_user, acc),
    }


@router.delete("/workshop/{entry_id}/collected-cache")
def remove_local_collected_workshop_cache(
    entry_id: str,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """将从原插件服收录保存至本地市场的离线副本移出本地缓存（不影响原插件服务器上的作品）。"""
    removed = delete_user_collected_external_workshop_item(db, current_user.id, entry_id)
    if removed <= 0:
        raise HTTPException(status_code=404, detail="本地市场未找到该已收录物品缓存")
    db.commit()
    return {"ok": True, "removedCount": removed, "entryId": entry_id}


@router.delete("/workshop/{entry_id}")
async def delete_arcadia_workshop_item(
    entry_id: str,
    source: str = Query(default="auto"),
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    acc = ensure_arcadia_user_account(db, current_user)
    if _resolve_network_source(acc, source) == "external":
        try:
            res = await proxy_external_arcadia_request(
                base_url=acc.external_server_url,
                path=f"/api/worldbook/workshop/{quote(entry_id, safe='')}",
                method="DELETE",
                token=acc.external_token,
            )
        except ValueError as exc:
            raise HTTPException(status_code=400, detail=str(exc))
        except Exception as exc:
            raise HTTPException(
                status_code=502,
                detail=f"连接原插件服务器下架失败：{sanitize_upstream_error_text(str(exc), fallback='网络异常')[:180]}",
            )
        if res.get("status") == 401:
            raise HTTPException(status_code=401, detail="原插件服务器登录已失效，请重新登录")
        if not res.get("ok"):
            raise HTTPException(
                status_code=res.get("status") or 400,
                detail=_extract_upstream_error(res.get("data"), "下架原服作品失败"),
            )
        return {"ok": True, "source": "external", "deletedId": entry_id}

    entry = db.get(ArcadiaWorkshopEntry, entry_id)
    if entry is None:
        raise HTTPException(status_code=404, detail="工坊条目不存在")
    if entry.author_user_id != current_user.id:
        raise HTTPException(status_code=403, detail="仅原作者可下架此作品")
    entry.status = "removed"
    entry.updated_at = datetime.now(timezone.utc)
    db.commit()
    return {"ok": True, "source": "local", "deletedId": entry_id}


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
async def vote_arcadia_workshop_item(
    entry_id: str,
    vote: str = Query(pattern="^(like|dislike)$"),
    source: str = Query(default="auto"),
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    acc = ensure_arcadia_user_account(db, current_user)
    if _resolve_network_source(acc, source) == "external":
        ext_proto = await detect_external_arcadia_protocol(db, acc)
        if ext_proto != "v2" and vote == "dislike":
            # 铁律防误建：v1 原服（0.1.0）仅支持 like/report，发送 POST .../dislike 会掉进通用建单路由凭空上架「未命名道具」！
            raise HTTPException(
                status_code=400,
                detail="当前连接的原插件服务器为 v1 版本，仅支持点赞（👍），暂不支持点踩（👎）",
            )
        try:
            res = await proxy_external_arcadia_request(
                base_url=acc.external_server_url,
                path=f"/api/worldbook/workshop/{quote(entry_id, safe='')}/{vote}",
                method="POST",
                token=acc.external_token,
            )
            accidental_id = _is_accidental_v1_empty_creation(res, entry_id)
            if accidental_id:
                await cleanup_accidental_external_entry(
                    base_url=acc.external_server_url,
                    token=acc.external_token,
                    accidental_id=accidental_id,
                )
                raise HTTPException(
                    status_code=400,
                    detail="当前原插件服务器不支持该投票操作（已自动拦截并清理空壳请求）",
                )
        except HTTPException:
            raise
        except ValueError as exc:
            raise HTTPException(status_code=400, detail=str(exc))
        except Exception as exc:
            raise HTTPException(
                status_code=502,
                detail=f"连接原插件服务器投票失败：{sanitize_upstream_error_text(str(exc), fallback='网络异常')[:180]}",
            )
        if res.get("status") == 401:
            raise HTTPException(status_code=401, detail="原插件服务器登录已失效，请重新登录")
        if not res.get("ok"):
            raise HTTPException(
                status_code=res.get("status") or 400,
                detail=_extract_upstream_error(res.get("data"), "原服投票失败"),
            )
        up_data = res.get("data") if isinstance(res.get("data"), dict) else {}
        up_item = up_data.get("item") if isinstance(up_data.get("item"), dict) else {}
        local_owned = load_external_collected_ids(
            db,
            current_user.id,
            server_url=acc.external_server_url or "",
            external_username=acc.external_username or "",
        )
        norm_list = normalize_upstream_workshop_items(
            {"items": [up_item]} if up_item else {"items": []},
            scope="workshop",
            current_username=acc.external_username or "",
            owned_ids=local_owned,
        )
        return {"ok": True, "source": "external", "item": norm_list[0] if norm_list else up_item}

    entry = db.get(ArcadiaWorkshopEntry, entry_id)
    if entry is None or entry.status != "published":
        if find_user_collected_external_workshop_item(db, current_user.id, entry_id) is not None:
            raise HTTPException(
                status_code=400,
                detail="该物品为原插件服离线收录副本，请连接原插件服务器后再点赞或点踩",
            )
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
        "source": "local",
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
        if find_user_collected_external_workshop_item(db, current_user.id, entry_id) is not None:
            raise HTTPException(
                status_code=400,
                detail="该物品已永久保存在本地市场，无需重复收藏",
            )
        raise HTTPException(status_code=404, detail="作品不存在")
    inter = _get_or_create_interaction(db, current_user.id, entry.id)
    inter.favorite = not bool(inter.favorite)
    inter.updated_at = datetime.now(timezone.utc)
    db.commit()
    return {"ok": True, "favorite": inter.favorite}


@router.post("/workshop/{entry_id}/collect")
async def collect_arcadia_workshop_item(
    entry_id: str,
    req: ArcadiaCollectRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """收录工坊道具兑换权（支持原插件联机服 v1/v2 兼容透传、本地 SQL 防并发重扣，并实时同步写入世界书与会话「世界」词条）。"""
    acc = ensure_arcadia_user_account(db, current_user, commit=False)
    if _resolve_network_source(acc, req.source) == "external":
        db.commit()
        ext_base = str(acc.external_server_url or "")
        ext_tok = str(acc.external_token or "")
        ext_user = str(acc.external_username or "")
        is_free_req = int(req.expectedPrice or 0) == 0 and bool(req.free)
        ext_meta = req.externalItem if isinstance(req.externalItem, dict) else {}
        ext_proto = await detect_external_arcadia_protocol(db, acc)
        try:
            if ext_proto != "v2":
                # 铁律防误建：v1 原服（如 154.36.164.139:8787 0.1.0）无 /collect 路由，
                # 盲发 POST .../collect 会触发 v1 服务端通用 POST 建单 Bug 凭空上架「未命名道具」！必须直走 /download！
                res = await proxy_external_arcadia_request(
                    base_url=ext_base,
                    path=f"/api/worldbook/workshop/{quote(entry_id, safe='')}/download",
                    method="POST",
                    token=ext_tok,
                )
                if not res.get("ok") and is_free_req and int(res.get("status") or 0) in (404, 405) and ext_meta:
                    res = {"ok": True, "status": 200, "data": {"fallbackLocal": True}}
            else:
                res = await proxy_external_arcadia_request(
                    base_url=ext_base,
                    path=f"/api/worldbook/workshop/{quote(entry_id, safe='')}/collect",
                    method="POST",
                    token=ext_tok,
                    body={
                        "free": is_free_req,
                        "expectedPrice": int(req.expectedPrice or 0),
                        "ifUpdatedAt": req.ifUpdatedAt.strip() or datetime.now(timezone.utc).isoformat(),
                    },
                )
                # 双重保险：万一某自改服把 /collect 误当建单返回了 201 空壳条目，立即自动 DELETE 清理并改走 /download
                accidental_id = _is_accidental_v1_empty_creation(res, entry_id)
                if accidental_id:
                    await cleanup_accidental_external_entry(
                        base_url=ext_base,
                        token=ext_tok,
                        accidental_id=accidental_id,
                    )
                    res = await proxy_external_arcadia_request(
                        base_url=ext_base,
                        path=f"/api/worldbook/workshop/{quote(entry_id, safe='')}/download",
                        method="POST",
                        token=ext_tok,
                    )
                # 兼容 v2 服中旧版 <Item_Name> 免费 XML 条目(400)或接口缺失(404/405)
                if not res.get("ok"):
                    st_code = int(res.get("status") or 0)
                    err_txt = _extract_upstream_error(res.get("data"), "")
                    is_v1_missing_endpoint = st_code in (404, 405)
                    is_v2_legacy_xml_free = is_free_req and st_code == 400 and (
                        "v2" in err_txt.lower() or "格式" in err_txt or "商品" in err_txt
                    )
                    if is_v1_missing_endpoint or is_v2_legacy_xml_free:
                        dl_res = await proxy_external_arcadia_request(
                            base_url=ext_base,
                            path=f"/api/worldbook/workshop/{quote(entry_id, safe='')}/download",
                            method="POST",
                            token=ext_tok,
                        )
                        if dl_res.get("ok"):
                            res = dl_res
                        elif is_v1_missing_endpoint and is_free_req and int(dl_res.get("status") or 0) in (404, 405) and ext_meta:
                            res = {"ok": True, "status": 200, "data": {"fallbackLocal": True}}
        except ValueError as exc:
            raise HTTPException(status_code=400, detail=str(exc))
        except Exception as exc:
            raise HTTPException(
                status_code=502,
                detail=f"连接原插件服务器收录失败：{sanitize_upstream_error_text(str(exc), fallback='网络异常')[:180]}",
            )
        if res.get("status") == 401:
            raise HTTPException(status_code=401, detail="原插件服务器登录已失效，请重新登录")
        if not res.get("ok"):
            raise HTTPException(
                status_code=res.get("status") or 400,
                detail=_extract_upstream_error(res.get("data"), "原服收录兑换权失败"),
            )
        up_data = res.get("data") if isinstance(res.get("data"), dict) else {}
        if isinstance(up_data.get("user"), dict):
            _persist_external_profile_snapshot(db, acc, user_data=up_data["user"], commit=False)
            ext_user = str(acc.external_username or ext_user)
        # 1. 双写持久化原服已收录记录到墨屿归档表，彻底根治切换标签/刷新回退为未收录
        rec = record_external_workshop_collection(
            db,
            current_user.id,
            server_url=ext_base,
            external_username=ext_user,
            entry_id=entry_id,
            item_meta=ext_meta if ext_meta else None,
            raw_upstream=up_data,
        )
        # 2. 立即编译写入酒馆世界书「阿卡狄亚终端 · 物品设定集」并同步到当前会话「世界」词条，让收录真正生效！
        up_item = up_data.get("item") if isinstance(up_data.get("item"), dict) else {}
        wb_item_payload = build_workshop_item_worldbook_payload(
            name=str(ext_meta.get("name") or up_item.get("name") or rec.title or f"原服道具 {entry_id[:8]}"),
            item_meta=ext_meta,
            raw_content=str(ext_meta.get("rawContent") or up_item.get("content") or ""),
            origin_label=f"收录自原插件联机服 · {ext_meta.get('worldName') or '阿卡狄亚网络'}",
        )
        updated_state, wb_res = sync_collected_workshop_item_to_session(
            db,
            current_user,
            entry_id=entry_id,
            item_payload=wb_item_payload,
            character_id=req.characterId,
            source="external",
        )
        db.commit()

        pts = up_data.get("points")
        if pts is None and isinstance(up_data.get("user"), dict):
            pts = up_data["user"].get("points")
        resp_body: Dict[str, Any] = {
            "ok": True,
            "source": "external",
            "owned": True,
            "alreadyOwned": bool(up_data.get("alreadyCollected") or up_data.get("alreadyOwned")),
            "points": int(pts) if pts is not None else compute_creator_profile(db, current_user, acc)["externalPoints"],
            "worldbookSynced": bool(wb_res.get("ok")),
            "worldbookTitle": wb_res.get("worldbookTitle") or "阿卡狄亚终端 · 物品设定集",
            "boundToSession": bool(wb_res.get("boundToSession")),
            "raw": up_data,
        }
        if updated_state is not None:
            resp_body["state"] = updated_state
        return resp_body

    entry = db.get(ArcadiaWorkshopEntry, entry_id)
    if entry is None or entry.status != "published":
        cached_ext = find_user_collected_external_workshop_item(db, current_user.id, entry_id)
        if cached_ext is not None:
            pkg_c = cached_ext.get("package") if isinstance(cached_ext.get("package"), dict) else {}
            wb_payload_c = build_workshop_item_worldbook_payload(
                name=str(cached_ext["name"]),
                item_meta=cached_ext,
                package=pkg_c,
                raw_content=str(cached_ext.get("rawContent") or ""),
                origin_label=f"本地已收录市场 · {cached_ext.get('worldName') or '阿卡狄亚原服'}",
            )
            updated_state_c, wb_res_c = sync_collected_workshop_item_to_session(
                db,
                current_user,
                entry_id=str(cached_ext["id"]),
                item_payload=wb_payload_c,
                character_id=req.characterId,
                source="local_cached",
            )
            db.commit()
            resp_cached: Dict[str, Any] = {
                "ok": True,
                "source": "local_cached",
                "alreadyOwned": True,
                "owned": True,
                "points": int(acc.dilong_points or 0),
                "worldbookSynced": bool(wb_res_c.get("ok")),
                "worldbookTitle": wb_res_c.get("worldbookTitle") or "阿卡狄亚终端 · 物品设定集",
                "boundToSession": bool(wb_res_c.get("boundToSession")),
                "item": cached_ext,
            }
            if updated_state_c is not None:
                resp_cached["state"] = updated_state_c
            return resp_cached
        raise HTTPException(status_code=404, detail="作品不存在或已下架")
    try:
        entry_pkg = json.loads(entry.package_json or "{}")
    except Exception:
        entry_pkg = {}
    local_wb_payload = build_workshop_item_worldbook_payload(
        name=entry.name,
        item_meta={
            "name": entry.name,
            "productCategory": entry.product_category,
            "itemType": entry.item_type,
            "quality": entry.quality,
            "worldName": entry.world_name,
            "summary": entry.summary,
        },
        package=entry_pkg if isinstance(entry_pkg, dict) else {},
        origin_label=f"收录自阿卡狄亚工坊 · {entry.world_name or '阿卡狄亚'}",
    )
    inter = _get_or_create_interaction(db, current_user.id, entry.id)
    if inter.collected:
        updated_state, wb_res = sync_collected_workshop_item_to_session(
            db,
            current_user,
            entry_id=entry.id,
            item_payload=local_wb_payload,
            character_id=req.characterId,
            source="local",
        )
        db.commit()
        resp_owned: Dict[str, Any] = {
            "ok": True,
            "alreadyOwned": True,
            "owned": True,
            "points": int(acc.dilong_points or 0),
            "worldbookSynced": bool(wb_res.get("ok")),
            "worldbookTitle": wb_res.get("worldbookTitle") or "阿卡狄亚终端 · 物品设定集",
            "boundToSession": bool(wb_res.get("boundToSession")),
            "item": serialize_workshop_entry(entry, interaction=inter, current_user_id=current_user.id),
        }
        if updated_state is not None:
            resp_owned["state"] = updated_state
        return resp_owned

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
            "owned": True,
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
    updated_state, wb_res = sync_collected_workshop_item_to_session(
        db,
        current_user,
        entry_id=entry.id,
        item_payload=local_wb_payload,
        character_id=req.characterId,
        source="local",
    )
    db.commit()
    db.refresh(acc)
    db.refresh(inter)
    db.refresh(entry)
    resp_local: Dict[str, Any] = {
        "ok": True,
        "alreadyOwned": False,
        "owned": True,
        "points": int(acc.dilong_points or 0),
        "worldbookSynced": bool(wb_res.get("ok")),
        "worldbookTitle": wb_res.get("worldbookTitle") or "阿卡狄亚终端 · 物品设定集",
        "boundToSession": bool(wb_res.get("boundToSession")),
        "item": serialize_workshop_entry(entry, interaction=inter, current_user_id=current_user.id),
    }
    if updated_state is not None:
        resp_local["state"] = updated_state
    return resp_local


@router.post("/workshop/{entry_id}/redeem-to-bag")
async def redeem_arcadia_item_to_bag(
    entry_id: str,
    req: ArcadiaRedeemToBagRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """扣除单次兑换价狄隆，直接将工坊/主线道具实体兑换进当前角色会话的背包中（全面兼容原插件联机服 v1/v2、本地服与离线已收录缓存）。"""
    acc = ensure_arcadia_user_account(db, current_user, commit=False)
    req_src_norm = (req.source or "auto").strip().lower()
    has_ext_login = bool((acc.external_server_url or "").strip() and (acc.external_token or "").strip())
    # 若用户已退出原服离线，但此前已将该物品收录落盘到本地市场，自动优雅走本地离线兑换而非报错 401
    if req_src_norm == "external" and not has_ext_login:
        if find_user_collected_external_workshop_item(db, current_user.id, entry_id) is not None:
            resolved_src = "local"
        else:
            resolved_src = _resolve_network_source(acc, req.source)
    else:
        resolved_src = _resolve_network_source(acc, req.source)
    if resolved_src == "external":
        ch, sess = _get_or_create_session(db, current_user, req.characterId, commit=True)
        # 在向原服发起扣款或扣除本地狄隆前，先校验目标角色已存在，杜绝扣款后落袋失败
        base_state = normalize_arcadia_session_state(getattr(sess, "arcadia_state_json", "{}"), ch, current_user)
        state, _ = hydrate_arcadia_state_from_database(db, current_user, ch, sess, base_state, force_refresh=False)
        chars = state.get("characters") or []
        target_char = next(
            (c for c in chars if req.targetRoleCharId and c.get("id") == req.targetRoleCharId),
            chars[0] if chars else None,
        )
        if target_char is None:
            raise HTTPException(status_code=400, detail="当前会话未初始化角色列表")

        ext_base = str(acc.external_server_url or "")
        ext_tok = str(acc.external_token or "")
        ext_user = str(acc.external_username or "")
        ext_item = req.externalItem if isinstance(req.externalItem, dict) else {}
        item_name = str(ext_item.get("name") or f"原服道具 {entry_id[:8]}").strip()[:80]
        scope_val = str(ext_item.get("scope") or "workshop").strip()
        point_price = max(0, int(ext_item.get("pointPrice") or 0))
        redeem_price = max(0, int(ext_item.get("redeemPrice") or 0))
        op_id = uuid.uuid4().hex
        redeem_body: Dict[str, Any] = {
            "operationId": op_id,
            "price": redeem_price,
            "label": f"兑换实物：{item_name}"[:80],
            "confirmDelivery": True,
        }
        if scope_val == "default_item":
            redeem_body["defaultItemId"] = entry_id
        else:
            redeem_body["offerId"] = entry_id

        ext_proto = await detect_external_arcadia_protocol(db, acc)
        if ext_proto != "v2":
            # v1 原服无 /api/auth/redeem，直接走 v1 兼容兑换链路，免去无谓的 404 探测
            res = {"ok": False, "status": 404, "data": {"error": "v1_server_no_redeem_endpoint"}}
        else:
            try:
                res = await proxy_external_arcadia_request(
                    base_url=ext_base,
                    path="/api/auth/redeem",
                    method="POST",
                    token=ext_tok,
                    body=redeem_body,
                )
            except ValueError as exc:
                raise HTTPException(status_code=400, detail=str(exc))
            except Exception as exc:
                raise HTTPException(
                    status_code=502,
                    detail=f"连接原插件服务器兑换失败：{sanitize_upstream_error_text(str(exc), fallback='网络异常')[:180]}",
                )

        if res.get("status") == 401:
            raise HTTPException(status_code=401, detail="原插件服务器登录已失效，请重新登录")

        compat_mode = "v2"
        up_data: Dict[str, Any] = res.get("data") if isinstance(res.get("data"), dict) else {}
        local_points_deducted = False

        if not res.get("ok"):
            st_code = int(res.get("status") or 0)
            is_v1_no_redeem = st_code in (404, 405)
            is_v2_legacy_free = st_code == 409 and redeem_price == 0 and point_price == 0
            if not (is_v1_no_redeem or is_v2_legacy_free):
                raise HTTPException(
                    status_code=st_code or 400,
                    detail=_extract_upstream_error(res.get("data"), "原插件服务器扣款兑换失败"),
                )
            # 原插件服为 v1（如 0.1.0 无 /api/auth/redeem 返回 404 接口不存在）或 v2 中遗留免费 XML 商品：
            compat_mode = "v1_fallback" if is_v1_no_redeem else "v2_legacy_free"
            up_data = {}
            if is_v1_no_redeem and redeem_price > 0:
                deducted_upstream = False
                try:
                    me_res = await proxy_external_arcadia_request(
                        base_url=ext_base,
                        path="/api/auth/me",
                        method="GET",
                        token=ext_tok,
                    )
                    me_u = (me_res.get("data") or {}).get("user") if (me_res.get("ok") and isinstance(me_res.get("data"), dict)) else None
                    if isinstance(me_u, dict) and me_u.get("points") is not None:
                        up_pts = max(0, int(me_u.get("points") or 0))
                        if up_pts >= redeem_price:
                            pts_res = await proxy_external_arcadia_request(
                                base_url=ext_base,
                                path="/api/auth/points",
                                method="POST",
                                token=ext_tok,
                                body={"points": up_pts - redeem_price},
                            )
                            if pts_res.get("ok"):
                                deducted_upstream = True
                                up_data = pts_res.get("data") if isinstance(pts_res.get("data"), dict) else {"points": up_pts - redeem_price}
                except Exception:
                    pass
                if not deducted_upstream:
                    # v1 原服无积分体系时，按终端顶栏狄隆余额原子扣减并记流水（余额不足明确报 402）
                    deduct_local = db.execute(
                        update(ArcadiaUserAccount)
                        .where(
                            ArcadiaUserAccount.user_id == current_user.id,
                            ArcadiaUserAccount.dilong_points >= redeem_price,
                        )
                        .values(dilong_points=ArcadiaUserAccount.dilong_points - redeem_price)
                    )
                    if int(deduct_local.rowcount or 0) == 0:
                        db.rollback()
                        fresh_acc = ensure_arcadia_user_account(db, current_user)
                        raise HTTPException(
                            status_code=402,
                            detail=f"狄隆余额不足（单次兑换需 {redeem_price} 狄隆，当前终端余额 {int(fresh_acc.dilong_points or 0)} 狄隆）",
                        )
                    db.refresh(acc)
                    _append_ledger(
                        db,
                        user_id=current_user.id,
                        kind="redeem",
                        amount=-redeem_price,
                        balance_after=int(acc.dilong_points or 0),
                        label=f"原服兼容兑换：{item_name}",
                        extra={"entryId": entry_id, "source": "external_v1"},
                    )
                    local_points_deducted = True
            # 顺带尝试帮原服累计一次下载计数（静默容错，绝不阻塞实物发放入袋）
            if scope_val != "default_item":
                try:
                    dl_res = await proxy_external_arcadia_request(
                        base_url=ext_base,
                        path=f"/api/worldbook/workshop/{quote(entry_id, safe='')}/download",
                        method="POST",
                        token=ext_tok,
                    )
                    if dl_res.get("ok") and isinstance(dl_res.get("data"), dict) and not up_data:
                        up_data = dl_res["data"]
                except Exception:
                    pass

        if isinstance(up_data.get("user"), dict):
            _persist_external_profile_snapshot(db, acc, user_data=up_data["user"], commit=False)
            ext_user = str(acc.external_username or ext_user)

        wb_item_payload = build_workshop_item_worldbook_payload(
            name=item_name,
            item_meta=ext_item,
            raw_content=str(ext_item.get("rawContent") or ""),
            origin_label=f"兑换自原插件联机服 · {ext_item.get('worldName') or '阿卡狄亚网络'}",
        )
        pkg = ext_item.get("package") if isinstance(ext_item.get("package"), dict) else {}
        item_block = pkg.get("item") if isinstance(pkg.get("item"), dict) else {}

        desc_parts = [str(wb_item_payload.get("description") or "").strip()]
        if str(wb_item_payload.get("mechanismUsage") or "").strip() and len(desc_parts[0]) < 160:
            desc_parts.append(str(wb_item_payload["mechanismUsage"]).strip()[:360])
        full_desc = "\n".join(p for p in desc_parts if p)[:1200]

        new_item = {
            "id": f"itm_{uuid.uuid4().hex[:10]}",
            "name": item_name,
            "category": str(wb_item_payload.get("category") or ext_item.get("productCategory") or "道具"),
            "itemType": str(wb_item_payload.get("itemType") or ext_item.get("itemType") or "特殊道具"),
            "quality": str(wb_item_payload.get("quality") or ext_item.get("quality") or "普通"),
            "quantity": int(item_block.get("quantity") or 1),
            "unit": str(item_block.get("unit") or "件"),
            "value": redeem_price,
            "state": "完美",
            "durability": 100,
            "maxDurability": 100,
            "slot": str(item_block.get("slot") or ""),
            "description": full_desc,
            "effects": list(wb_item_payload.get("effects") or []),
            "origin": str(wb_item_payload.get("origin") or f"兑换自原插件联机服 · {ext_item.get('worldName') or '阿卡狄亚网络'}"),
            "locked": False,
            "equipped": False,
        }
        target_char.setdefault("items", []).append(new_item)
        state["enabled"] = True
        state["injectToPrompt"] = True
        sess.arcadia_state_json = json.dumps(state, ensure_ascii=False)

        # 兑换成功后同步落盘已收录标记 + 自动写入并绑定到当前角色会话的世界书与「世界」词条
        record_external_workshop_collection(
            db,
            current_user.id,
            server_url=ext_base,
            external_username=ext_user,
            entry_id=entry_id,
            item_meta=ext_item if ext_item else None,
            raw_upstream=up_data,
        )
        synced_state, wb_res = sync_collected_workshop_item_to_session(
            db,
            current_user,
            entry_id=entry_id,
            item_payload=wb_item_payload,
            character_id=req.characterId,
            source="external",
        )
        if synced_state is not None:
            state = synced_state
        db.commit()
        ext_pts = up_data.get("points")
        if ext_pts is None and isinstance(up_data.get("user"), dict):
            ext_pts = up_data["user"].get("points")
        return {
            "ok": True,
            "source": "external",
            "compatMode": compat_mode,
            "collected": True,
            "worldbookSynced": bool(wb_res.get("ok")),
            "worldbookTitle": wb_res.get("worldbookTitle") or "阿卡狄亚终端 · 物品设定集",
            "points": int(ext_pts) if ext_pts is not None else compute_creator_profile(db, current_user, acc)["externalPoints"],
            "localPoints": int(acc.dilong_points or 0),
            "localPointsDeducted": local_points_deducted,
            "addedItem": new_item,
            "targetCharacterName": target_char.get("name") or "",
            "state": state,
        }

    entry = db.get(ArcadiaWorkshopEntry, entry_id)
    if entry is None or entry.status != "published":
        # 本地/离线兜底：优先查找用户从原插件服收录并保存在本地市场的离线副本，实现彻底离线兑换入袋！
        cached_ext = find_user_collected_external_workshop_item(db, current_user.id, entry_id)
        if cached_ext is None:
            raise HTTPException(status_code=404, detail="道具不存在或已下架")
        ch, sess = _get_or_create_session(db, current_user, req.characterId, commit=False)
        base_state = normalize_arcadia_session_state(getattr(sess, "arcadia_state_json", "{}"), ch, current_user)
        state, _ = hydrate_arcadia_state_from_database(db, current_user, ch, sess, base_state, force_refresh=False)
        chars = state.get("characters") or []
        target_char = next(
            (c for c in chars if req.targetRoleCharId and c.get("id") == req.targetRoleCharId),
            chars[0] if chars else None,
        )
        if target_char is None:
            raise HTTPException(status_code=400, detail="当前会话未初始化角色列表")

        price = max(0, int(cached_ext.get("redeemPrice") or 0))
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
                label=f"本地离线兑换：{cached_ext['name']}",
                extra={"entryId": cached_ext["id"], "characterId": ch.id, "source": "local_cached"},
            )

        pkg_c = cached_ext.get("package") if isinstance(cached_ext.get("package"), dict) else {}
        item_blk_c = pkg_c.get("item") if isinstance(pkg_c.get("item"), dict) else {}
        wb_payload_c = build_workshop_item_worldbook_payload(
            name=str(cached_ext["name"]),
            item_meta=cached_ext,
            package=pkg_c,
            raw_content=str(cached_ext.get("rawContent") or ""),
            origin_label=f"兑换自本地已收录市场 · {cached_ext.get('worldName') or '阿卡狄亚原服'}",
        )
        desc_parts_c = [str(wb_payload_c.get("description") or "").strip()]
        if str(wb_payload_c.get("mechanismUsage") or "").strip() and len(desc_parts_c[0]) < 160:
            desc_parts_c.append(str(wb_payload_c["mechanismUsage"]).strip()[:360])
        full_desc_c = "\n".join(p for p in desc_parts_c if p)[:1200]
        new_item_c = {
            "id": f"itm_{uuid.uuid4().hex[:10]}",
            "name": str(cached_ext["name"]),
            "category": str(wb_payload_c.get("category") or cached_ext.get("productCategory") or "道具"),
            "itemType": str(wb_payload_c.get("itemType") or cached_ext.get("itemType") or "特殊道具"),
            "quality": str(wb_payload_c.get("quality") or cached_ext.get("quality") or "普通"),
            "quantity": int(item_blk_c.get("quantity") or 1),
            "unit": str(item_blk_c.get("unit") or "件"),
            "value": price,
            "state": "完美",
            "durability": 100,
            "maxDurability": 100,
            "slot": str(item_blk_c.get("slot") or ""),
            "description": full_desc_c,
            "effects": list(wb_payload_c.get("effects") or []),
            "origin": str(wb_payload_c.get("origin") or f"兑换自本地已收录市场 · {cached_ext.get('worldName') or '阿卡狄亚原服'}"),
            "locked": False,
            "equipped": False,
        }
        target_char.setdefault("items", []).append(new_item_c)
        state["enabled"] = True
        state["injectToPrompt"] = True
        sess.arcadia_state_json = json.dumps(state, ensure_ascii=False)
        synced_state_c, wb_res_c = sync_collected_workshop_item_to_session(
            db,
            current_user,
            entry_id=str(cached_ext["id"]),
            item_payload=wb_payload_c,
            character_id=req.characterId,
            source="local_cached",
        )
        if synced_state_c is not None:
            state = synced_state_c
        db.commit()
        db.refresh(acc)
        return {
            "ok": True,
            "source": "local_cached",
            "offlineRedeemed": True,
            "collected": True,
            "worldbookSynced": bool(wb_res_c.get("ok")),
            "worldbookTitle": wb_res_c.get("worldbookTitle") or "阿卡狄亚终端 · 物品设定集",
            "points": int(acc.dilong_points or 0),
            "addedItem": new_item_c,
            "targetCharacterName": target_char.get("name") or "",
            "state": state,
        }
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
    state["injectToPrompt"] = True
    sess.arcadia_state_json = json.dumps(state, ensure_ascii=False)
    local_wb_payload = build_workshop_item_worldbook_payload(
        name=entry.name,
        item_meta={
            "name": entry.name,
            "productCategory": entry.product_category,
            "itemType": entry.item_type,
            "quality": entry.quality,
            "worldName": entry.world_name,
            "summary": entry.summary,
        },
        package=pkg if isinstance(pkg, dict) else {},
        origin_label=f"兑换自阿卡狄亚网络 · {entry.world_name or '万界枢纽'}",
    )
    synced_state, wb_res = sync_collected_workshop_item_to_session(
        db,
        current_user,
        entry_id=entry.id,
        item_payload=local_wb_payload,
        character_id=req.characterId,
        source="local",
    )
    if synced_state is not None:
        state = synced_state
    db.execute(
        update(ArcadiaWorkshopEntry)
        .where(ArcadiaWorkshopEntry.id == entry.id)
        .values(downloads_count=ArcadiaWorkshopEntry.downloads_count + 1)
    )
    db.commit()
    db.refresh(acc)
    return {
        "ok": True,
        "worldbookSynced": bool(wb_res.get("ok")),
        "worldbookTitle": wb_res.get("worldbookTitle") or "阿卡狄亚终端 · 物品设定集",
        "points": int(acc.dilong_points or 0),
        "addedItem": new_item,
        "targetCharacterName": target_char.get("name") or "",
        "state": state,
    }


# ─────────────────────── 3. 万界频道（支持原插件联机服直连与墨屿本地服双模） ───────────────────────


@router.get("/channel/messages")
async def list_arcadia_channel_messages(
    limit: int = Query(default=50, ge=1, le=200),
    source: str = Query(default="auto"),
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    acc = ensure_arcadia_user_account(db, current_user)
    active_source = _resolve_network_source(acc, source)
    upstream = get_arcadia_upstream_snapshot()

    if active_source == "external":
        try:
            res = await proxy_external_arcadia_request(
                base_url=acc.external_server_url,
                path=f"/api/chat/messages?limit={limit}",
                method="GET",
                token=acc.external_token,
            )
        except ValueError as exc:
            raise HTTPException(status_code=400, detail=str(exc))
        except Exception as exc:
            raise HTTPException(
                status_code=502,
                detail=f"连接原插件服务器万界频道失败：{sanitize_upstream_error_text(str(exc), fallback='网络异常')[:180]}",
            )
        if res.get("status") == 401:
            raise HTTPException(status_code=401, detail="原插件服务器登录已失效，请重新使用账号密码登录")
        if not res.get("ok"):
            raise HTTPException(
                status_code=502,
                detail=_extract_upstream_error(res.get("data"), f"原服万界频道异常（HTTP {res.get('status')}）"),
            )
        data_obj = res.get("data") if isinstance(res.get("data"), dict) else {}
        norm = normalize_upstream_chat_messages(data_obj, current_username=acc.external_username or "")
        if norm.get("creator"):
            _persist_external_profile_snapshot(db, acc, creator_data=norm["creator"])
        prof = compute_creator_profile(db, current_user, acc)
        return {
            "ok": True,
            "source": "external",
            "serverUrl": acc.external_server_url,
            "externalUsername": prof["externalUsername"],
            "announcement": norm["announcement"] or upstream["announcement"],
            "version": upstream["version"],
            "points": norm["points"] if norm["points"] is not None else prof["externalPoints"],
            "messages": norm["messages"],
            "mutedUntil": norm.get("mutedUntil"),
            "cooldownUntil": norm.get("cooldownUntil"),
        }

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

    return {
        "ok": True,
        "source": "local",
        "announcement": upstream["announcement"],
        "version": upstream["version"],
        "points": int(acc.dilong_points or 0),
        "messages": messages_out,
    }


@router.post("/channel/messages")
async def post_arcadia_channel_message(
    req: ArcadiaChannelPostRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    acc = ensure_arcadia_user_account(db, current_user)
    mode = req.identityMode.strip().lower()
    if mode not in ("account", "character", "anonymous"):
        mode = "character"
    content = req.content.strip()
    if not content:
        raise HTTPException(status_code=400, detail="留言内容不能为空")

    active_source = _resolve_network_source(acc, req.source)
    if active_source == "external":
        payload: Dict[str, Any] = {"content": content, "anonymous": mode == "anonymous"}
        if mode != "anonymous":
            if mode == "character" and req.displayName.strip():
                payload["persona"] = req.displayName.strip()[:80]
            if req.worldLabel.strip():
                payload["world"] = req.worldLabel.strip()[:80]
        try:
            res = await proxy_external_arcadia_request(
                base_url=acc.external_server_url,
                path="/api/chat/messages",
                method="POST",
                token=acc.external_token,
                body=payload,
            )
        except Exception as exc:
            raise HTTPException(
                status_code=502,
                detail=f"发送至原插件服务器失败：{sanitize_upstream_error_text(str(exc), fallback='网络异常')[:180]}",
            )
        if res.get("status") == 401:
            raise HTTPException(status_code=401, detail="原插件服务器登录已失效，请重新使用账号密码登录")
        if not res.get("ok"):
            raise HTTPException(
                status_code=res.get("status") or 400,
                detail=_extract_upstream_error(res.get("data"), "原插件服务器发言失败"),
            )
        up_data = res.get("data") if isinstance(res.get("data"), dict) else {}
        if isinstance(up_data.get("creator"), dict):
            _persist_external_profile_snapshot(db, acc, creator_data=up_data["creator"])
        raw_msg = up_data.get("message") if isinstance(up_data.get("message"), dict) else {}
        norm = normalize_upstream_chat_messages(
            {"messages": [raw_msg] if raw_msg else [], "creator": up_data.get("creator")},
            current_username=acc.external_username or "",
        )
        msg_out = (
            norm["messages"][0]
            if norm["messages"]
            else {
                "id": uuid.uuid4().hex,
                "identityMode": mode,
                "displayName": "匿名旅人" if mode == "anonymous" else (req.displayName.strip() or acc.external_username or "旅人"),
                "worldLabel": "" if mode == "anonymous" else req.worldLabel.strip(),
                "titleBadge": "",
                "shortCode": "",
                "activeLabel": "" if mode == "anonymous" else "刚刚活跃",
                "content": content,
                "isMine": True,
                "createdAt": datetime.now(timezone.utc).isoformat(),
            }
        )
        return {
            "ok": True,
            "source": "external",
            "message": msg_out,
            "profile": compute_creator_profile(db, current_user, acc),
        }

    now = datetime.now(timezone.utc)
    # 发言冷却 5 秒（管理员免冷却）
    if not current_user.is_admin and acc.last_chat_at is not None:
        last_dt = acc.last_chat_at if acc.last_chat_at.tzinfo else acc.last_chat_at.replace(tzinfo=timezone.utc)
        elapsed = (now - last_dt).total_seconds()
        if elapsed < 5.0:
            raise HTTPException(status_code=429, detail=f"发言过快，请 {int(5 - elapsed) + 1} 秒后再试")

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
        "source": "local",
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


# ─────────────────────── 4. 任务大厅联动接取、完成结算修改人物属性、称号、积分与归档 ───────────────────────


@router.post("/quests/accept-from-hall")
def accept_task_hall_to_arcadia(
    req: ArcadiaAcceptTaskHallRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """将任务大厅规则/详细任务接取为阿卡狄亚正式委托，绑定目标人物与完成后的人物属性结算规则，并同步注入正文上下文。"""
    ch, sess = _get_or_create_session(db, current_user, req.characterId)
    base_state = normalize_arcadia_session_state(getattr(sess, "arcadia_state_json", "{}"), ch, current_user)
    state, _ = hydrate_arcadia_state_from_database(db, current_user, ch, sess, base_state, force_refresh=False)

    chars = state.get("characters") or []
    target_char = next(
        (c for c in chars if req.targetRoleCharId and c.get("id") == req.targetRoleCharId),
        None,
    )
    if target_char is None:
        # 优先默认绑定第一个非主角角色（更贴合人物养成），若无则绑定主角
        target_char = next((c for c in chars if c.get("role") != "protagonist"), chars[0] if chars else None)

    quest = infer_quest_from_task_hall(
        task_id=req.taskId,
        title=req.title,
        category=req.category,
        kind=req.kind,
        content=req.content,
        target_char=target_char,
    )
    if req.rank.strip().upper() in ARCADIA_QUEST_RANKS:
        quest["rank"] = req.rank.strip().upper()
    if req.rewardDilong is not None:
        quest["rewardDilong"] = max(0, min(500, int(req.rewardDilong)))
    if req.objectives is not None:
        clean_objs = [str(o).strip()[:160] for o in req.objectives if str(o).strip()][:10]
        if clean_objs:
            quest["objectives"] = clean_objs
    if req.rewardEffects is not None:
        quest["rewardEffects"] = normalize_quest_reward_effects(req.rewardEffects)

    norm_quest = normalize_quest_record(quest)
    if norm_quest is None:
        raise HTTPException(status_code=400, detail="任务标题不能为空")

    state.setdefault("quests", []).insert(0, norm_quest)
    state["enabled"] = True
    state["injectToPrompt"] = True
    sess.arcadia_state_json = json.dumps(state, ensure_ascii=False)
    db.commit()
    return {
        "ok": True,
        "quest": norm_quest,
        "state": state,
    }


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

    # 应用任务绑定的目标人物属性变更（好感/金钱/概览属性/技能/效果/身体/纹身/改造/物品）
    applied_changes, target_char_name = apply_quest_reward_effects_to_state(st, target_quest)
    target_quest["appliedChanges"] = applied_changes
    if target_char_name and not target_quest.get("targetCharacterName"):
        target_quest["targetCharacterName"] = target_char_name

    db.add(
        ArcadiaArchiveRecord(
            user_id=current_user.id,
            kind="quest_claim",
            record_key=qid,
            title=server_title,
            amount=reward,
            balance_after=int(acc.dilong_points or 0),
            data_json=json.dumps(
                {
                    "rank": rank,
                    "completion": req.completionMode,
                    "targetCharacterName": target_char_name,
                    "appliedChanges": applied_changes,
                },
                ensure_ascii=False,
            ),
        )
    )
    _append_ledger(
        db,
        user_id=current_user.id,
        kind="quest",
        amount=reward,
        balance_after=int(acc.dilong_points or 0),
        label=f"任务奖励：{server_title}",
        extra={"questId": qid, "rank": rank, "appliedChanges": applied_changes},
    )

    target_quest["status"] = "claimed"
    sess.arcadia_state_json = json.dumps(st, ensure_ascii=False)
    db.commit()
    db.refresh(acc)
    return {
        "ok": True,
        "alreadyClaimed": False,
        "points": int(acc.dilong_points or 0),
        "appliedChanges": applied_changes,
        "targetCharacterName": target_char_name,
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
async def get_arcadia_archive(
    characterId: str = Query(default=""),
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """加载「档案」标签页：原生剧情编年史 + 私人道具 + 草稿 + 收藏 + 兑换权快照（含原插件服）+ 狄隆流水。"""
    acc = ensure_arcadia_user_account(db, current_user)
    ext_licenses: List[Dict[str, Any]] = []
    if (acc.external_server_url or "").strip() and (acc.external_token or "").strip():
        try:
            lic_res = await proxy_external_arcadia_request(
                base_url=acc.external_server_url,
                path="/api/archive?kind=license&limit=100",
                method="GET",
                token=acc.external_token,
            )
            if lic_res.get("ok") and isinstance(lic_res.get("data"), dict):
                ext_licenses = extract_upstream_license_items(lic_res["data"])
        except Exception:
            pass
    bundle = load_arcadia_archive_bundle(
        db,
        current_user,
        character_id=characterId.strip(),
        external_licenses=ext_licenses,
    )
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
            protagonist_name=req.protagonistName,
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
            clean_url = await asyncio.to_thread(validate_public_arcadia_server_url, clean_url)
        except ValueError as exc:
            raise HTTPException(status_code=400, detail=str(exc))
    acc = ensure_arcadia_user_account(db, current_user)
    prev_origin = (urlparse(acc.external_server_url or "").netloc or "").lower()
    next_origin = (urlparse(clean_url).netloc or "").lower() if clean_url else ""
    new_token = req.token.strip()
    acc.external_server_url = clean_url
    if not clean_url or req.clearToken:
        acc.external_token = ""
        acc.external_username = ""
        acc.external_profile_json = "{}"
    elif new_token:
        acc.external_token = new_token
    elif prev_origin and next_origin and prev_origin != next_origin:
        # 切换到了不同的外部主机且未提供新令牌时，主动清空旧主机令牌防止凭据泄露给第三方服务器
        acc.external_token = ""
        acc.external_username = ""
        acc.external_profile_json = "{}"
    db.commit()
    return {
        "ok": True,
        "externalServerUrl": acc.external_server_url,
        "hasExternalToken": bool(acc.external_token),
        "profile": compute_creator_profile(db, current_user, acc),
    }


@router.post("/external/login")
async def arcadia_external_login_route(
    req: ArcadiaExternalAuthRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """使用原插件服务器账号密码直连登录 ArcadiaItemWorkshop-v2/v1 服务端并持久化会话令牌。"""
    try:
        res = await login_external_arcadia_server(
            server_url=req.serverUrl,
            username=req.username,
            password=req.password,
        )
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc))
    except PermissionError as exc:
        raise HTTPException(status_code=401, detail=str(exc))
    except Exception as exc:
        raise HTTPException(
            status_code=502,
            detail=f"连接原插件服务器失败：{sanitize_upstream_error_text(str(exc), fallback='请检查服务器地址是否可访问')[:180]}",
        )
    acc = ensure_arcadia_user_account(db, current_user)
    acc.external_server_url = res["serverUrl"]
    acc.external_token = res["token"]
    user_obj = dict(res.get("user")) if isinstance(res.get("user"), dict) else {}
    health_obj = res.get("health") if isinstance(res.get("health"), dict) else {}
    parsed_srv = urlparse(res["serverUrl"])
    srv_origin = f"{parsed_srv.scheme.lower()}://{parsed_srv.netloc.lower()}" if parsed_srv.scheme and parsed_srv.netloc else res["serverUrl"].lower()
    user_obj["serverOrigin"] = srv_origin
    user_obj["serverProtocol"] = classify_external_arcadia_protocol(health_obj)
    if health_obj:
        user_obj["serverService"] = str(health_obj.get("service") or "")[:64]
        user_obj["serverVersion"] = str(health_obj.get("version") or "")[:32]
    acc.external_username = str(user_obj.get("username") or req.username.strip())[:80]
    acc.external_profile_json = json.dumps(user_obj, ensure_ascii=False)
    db.commit()
    return {
        "ok": True,
        "serverUrl": acc.external_server_url,
        "username": acc.external_username,
        "user": user_obj,
        "health": res.get("health") or {},
        "profile": compute_creator_profile(db, current_user, acc),
    }


@router.post("/external/register")
async def arcadia_external_register_route(
    req: ArcadiaExternalAuthRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """在原插件服务器注册账号并自动登录换取令牌。"""
    try:
        res = await register_external_arcadia_server(
            server_url=req.serverUrl,
            username=req.username,
            password=req.password,
        )
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc))
    except PermissionError as exc:
        raise HTTPException(status_code=400, detail=str(exc))
    except Exception as exc:
        raise HTTPException(
            status_code=502,
            detail=f"注册连接原插件服务器失败：{sanitize_upstream_error_text(str(exc), fallback='网络异常')[:180]}",
        )
    acc = ensure_arcadia_user_account(db, current_user)
    acc.external_server_url = res["serverUrl"]
    acc.external_token = res["token"]
    user_obj = dict(res.get("user")) if isinstance(res.get("user"), dict) else {}
    health_obj = res.get("health") if isinstance(res.get("health"), dict) else {}
    parsed_srv = urlparse(res["serverUrl"])
    srv_origin = f"{parsed_srv.scheme.lower()}://{parsed_srv.netloc.lower()}" if parsed_srv.scheme and parsed_srv.netloc else res["serverUrl"].lower()
    user_obj["serverOrigin"] = srv_origin
    user_obj["serverProtocol"] = classify_external_arcadia_protocol(health_obj)
    if health_obj:
        user_obj["serverService"] = str(health_obj.get("service") or "")[:64]
        user_obj["serverVersion"] = str(health_obj.get("version") or "")[:32]
    acc.external_username = str(user_obj.get("username") or req.username.strip())[:80]
    acc.external_profile_json = json.dumps(user_obj, ensure_ascii=False)
    db.commit()
    return {
        "ok": True,
        "serverUrl": acc.external_server_url,
        "username": acc.external_username,
        "user": user_obj,
        "health": res.get("health") or {},
        "profile": compute_creator_profile(db, current_user, acc),
    }


@router.post("/external/logout")
async def arcadia_external_logout_route(
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """退出原插件服务器登录态（保留服务器地址方便再次登录，彻底吊销并清除令牌）。"""
    acc = ensure_arcadia_user_account(db, current_user)
    if acc.external_server_url and acc.external_token:
        try:
            await proxy_external_arcadia_request(
                base_url=acc.external_server_url,
                path="/api/auth/logout",
                method="POST",
                token=acc.external_token,
            )
        except Exception:
            pass
    acc.external_token = ""
    acc.external_username = ""
    acc.external_profile_json = "{}"
    db.commit()
    return {"ok": True, "profile": compute_creator_profile(db, current_user, acc)}


@router.get("/external/status")
async def arcadia_external_status_route(
    serverUrl: str = Query(default=""),
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """检测原插件服务器连通性（/api/health）与当前账号登录态（/api/auth/me）。"""
    acc = ensure_arcadia_user_account(db, current_user)
    target_url = serverUrl.strip().rstrip("/") or (acc.external_server_url or "").strip()
    if not target_url:
        return {"ok": True, "configured": False, "connected": False, "serverUrl": "", "health": {}, "user": None}
    try:
        target_url = await asyncio.to_thread(validate_public_arcadia_server_url, target_url)
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc))

    health: Dict[str, Any] = {}
    reachable = False
    err_msg = ""
    try:
        h_res = await proxy_external_arcadia_request(base_url=target_url, path="/api/health", method="GET")
        if h_res.get("ok"):
            reachable = True
            if isinstance(h_res.get("data"), dict):
                health = h_res["data"]
        else:
            err_msg = _extract_upstream_error(h_res.get("data"), f"HTTP {h_res.get('status')}")
    except Exception as exc:
        err_msg = sanitize_upstream_error_text(str(exc), fallback="服务器不可达")[:160]

    user_info = None
    logged_in = False
    if reachable and acc.external_token and target_url == (acc.external_server_url or "").strip():
        try:
            me_res = await proxy_external_arcadia_request(
                base_url=target_url,
                path="/api/auth/me",
                method="GET",
                token=acc.external_token,
            )
            if me_res.get("ok") and isinstance(me_res.get("data"), dict):
                u = me_res["data"].get("user")
                if isinstance(u, dict):
                    user_info = u
                    logged_in = True
                    _persist_external_profile_snapshot(db, acc, user_data=u)
        except Exception:
            pass

    return {
        "ok": True,
        "configured": True,
        "reachable": reachable,
        "connected": logged_in,
        "serverUrl": target_url,
        "health": health,
        "user": user_info,
        "error": err_msg,
        "profile": compute_creator_profile(db, current_user, acc),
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
