import json
from typing import Any, Dict, List, Optional

from sqlalchemy import select
from sqlalchemy.orm import Session

from .card_parser import (
    DEFAULT_WORLDBOOK_TOKEN_BUDGET,
    MAX_WORLDBOOK_TOKEN_BUDGET,
    extract_embedded_worldbook,
    normalize_lorebook_entries_list,
)
from ..models.entities import (
    Character,
    ChatSession,
    User,
    UserWorldbookDownload,
    WorldbookPackage,
)


def build_companion_binding_entry(
    worldbook_id: str,
    book_meta: Optional[Dict[str, Any]] = None,
    *,
    enabled: bool = True,
) -> Dict[str, Any]:
    meta = book_meta if isinstance(book_meta, dict) else {}
    try:
        raw_depth = meta.get("scanDepth")
        parsed_depth = int(raw_depth) if raw_depth is not None else 8
        scan_depth = max(1, min(100, parsed_depth)) if parsed_depth > 0 else 8
    except (TypeError, ValueError):
        scan_depth = 8
    raw_budget = meta.get("tokenBudget")
    if raw_budget is None:
        token_budget = DEFAULT_WORLDBOOK_TOKEN_BUDGET
    else:
        try:
            parsed_budget = int(raw_budget)
            token_budget = 0 if parsed_budget <= 0 else max(128, min(MAX_WORLDBOOK_TOKEN_BUDGET, parsed_budget))
        except (TypeError, ValueError):
            token_budget = DEFAULT_WORLDBOOK_TOKEN_BUDGET
    recursive = meta.get("recursive") is not False
    return {
        "worldbookId": worldbook_id,
        "enabled": bool(enabled),
        "priority": 100,
        "scanDepth": scan_depth,
        "tokenBudget": token_budget,
        "recursive": recursive,
        "loadMode": "hybrid",
    }


def extract_character_book_meta(character: Character) -> Dict[str, Any]:
    """从角色 raw_card_json 中读取原始 character_book 元数据（名称、简介、扫描深度与预算）。"""
    default_meta: Dict[str, Any] = {
        "name": "",
        "description": "",
        "scanDepth": 8,
        "tokenBudget": DEFAULT_WORLDBOOK_TOKEN_BUDGET,
        "recursive": True,
    }
    raw_json = getattr(character, "raw_card_json", "") or ""
    if not raw_json or raw_json == "{}":
        return default_meta
    try:
        parsed = json.loads(raw_json)
        if isinstance(parsed, dict):
            _, meta = extract_embedded_worldbook(parsed)
            return meta
    except Exception:
        pass
    return default_meta


def ensure_character_companion_worldbook(
    db: Session,
    user: User,
    character_name: str,
    raw_entries: List[Any],
    book_meta: Optional[Dict[str, Any]] = None,
    *,
    cover_url: str = "",
    accent_hex: str = "#FB7299",
) -> Optional[WorldbookPackage]:
    """为角色卡内嵌世界书创建（或幂等复用）个人私有世界书包并加入当前用户书架。"""
    entries = normalize_lorebook_entries_list(raw_entries)
    if not entries:
        return None

    meta = book_meta if isinstance(book_meta, dict) else {}
    clean_char_name = (character_name or "导入角色").strip() or "导入角色"
    title = str(meta.get("name") or "").strip()[:160] or f"{clean_char_name} · 配套世界书"
    summary = (
        str(meta.get("description") or "").strip()[:500]
        or f"随角色卡「{clean_char_name}」自动导入的配套世界书，共 {len(entries)} 条设定词条。"
    )
    entries_json = json.dumps(entries, ensure_ascii=False)
    safe_cover = (cover_url or "").strip()[:512]
    safe_accent = (accent_hex or "#FB7299").strip()[:16] or "#FB7299"

    # 若当前用户已拥有同名且词条完全一致的私有世界书，直接幂等复用，避免重复导入刷屏
    existing = db.scalar(
        select(WorldbookPackage).where(
            WorldbookPackage.creator_id == user.id,
            WorldbookPackage.is_private.is_(True),
            WorldbookPackage.title == title,
            WorldbookPackage.entries_json == entries_json,
        )
    )
    if existing is not None:
        if not existing.cover_url and safe_cover:
            existing.cover_url = safe_cover
        has_dl = db.scalar(
            select(UserWorldbookDownload.id).where(
                UserWorldbookDownload.user_id == user.id,
                UserWorldbookDownload.worldbook_id == existing.id,
            )
        )
        if not has_dl:
            db.add(UserWorldbookDownload(user_id=user.id, worldbook_id=existing.id))
            db.flush()
        return existing

    wb = WorldbookPackage(
        creator_id=user.id,
        title=title,
        author_name=user.nickname or "旅人",
        summary=summary,
        cover_url=safe_cover,
        accent_hex=safe_accent,
        tags_json=json.dumps(["角色卡配套", "个人导入"], ensure_ascii=False),
        entries_json=entries_json,
        bundled_character_json="",
        downloads_count=1,
        is_official=False,
        is_published=False,
        is_private=True,
    )
    db.add(wb)
    db.flush()
    db.add(UserWorldbookDownload(user_id=user.id, worldbook_id=wb.id))
    db.flush()
    return wb


def maybe_promote_legacy_embedded_worldbook(
    db: Session,
    session: ChatSession,
    character: Character,
    user: User,
) -> bool:
    """将旧版导入时仅落库在 embedded_lorebook_json 中的配套世界书自动升级为个人世界书并绑定至会话。"""
    if character.is_official or character.owner_id != user.id:
        return False
    if (getattr(character, "companion_worldbook_id", "") or "").strip():
        return False
    if not character.embedded_lorebook_json or character.embedded_lorebook_json.strip() in ("", "[]"):
        return False
    try:
        parsed_emb = json.loads(character.embedded_lorebook_json)
    except Exception:
        return False
    if not isinstance(parsed_emb, list) or not parsed_emb:
        return False

    meta = extract_character_book_meta(character)
    wb = ensure_character_companion_worldbook(
        db=db,
        user=user,
        character_name=character.name,
        raw_entries=parsed_emb,
        book_meta=meta,
        cover_url=character.portrait_url if (character.portrait_url or "").startswith("/uploads/") else "",
        accent_hex=character.accent_hex or "#FB7299",
    )
    if wb is None:
        return False

    character.companion_worldbook_id = wb.id
    try:
        disabled_ids = set(json.loads(session.disabled_lorebooks_json or "[]"))
    except Exception:
        disabled_ids = set()
    bindings = _parse_bound_worldbooks(session.bound_worldbooks_json)
    if not any(b["worldbookId"] == wb.id for b in bindings):
        bindings.append(
            build_companion_binding_entry(
                wb.id,
                meta,
                enabled=("char_embedded" not in disabled_ids),
            )
        )
        session.bound_worldbooks_json = json.dumps(bindings, ensure_ascii=False)
    return True


def _parse_bound_worldbooks(raw_json: str) -> List[Dict[str, Any]]:
    try:
        data = json.loads(raw_json or "[]")
        if not isinstance(data, list):
            return []
    except Exception:
        return []
    result: List[Dict[str, Any]] = []
    seen = set()
    for item in data:
        if not isinstance(item, dict):
            continue
        wb_id = str(item.get("worldbookId") or "").strip()
        if not wb_id or wb_id in seen:
            continue
        seen.add(wb_id)
        mode = str(item.get("loadMode") or "hybrid").strip().lower()
        if mode not in ("hybrid", "constant", "selective"):
            mode = "hybrid"
        raw_tb = item.get("tokenBudget")
        token_budget = DEFAULT_WORLDBOOK_TOKEN_BUDGET if raw_tb is None else raw_tb
        result.append(
            {
                "worldbookId": wb_id,
                "enabled": item.get("enabled") is not False,
                "priority": item.get("priority", 100),
                "scanDepth": item.get("scanDepth", 8),
                "tokenBudget": token_budget,
                "recursive": item.get("recursive", True),
                "loadMode": mode,
            }
        )
    return result


def _count_entry_zones(entries: List[Any], load_mode: str) -> tuple[int, int]:
    total_valid = 0
    const_cnt = 0
    for e in entries:
        if not isinstance(e, dict):
            continue
        if e.get("enabled") is False or e.get("disable") is True:
            continue
        total_valid += 1
        if load_mode == "constant":
            const_cnt += 1
        elif load_mode == "selective":
            continue
        else:
            if e.get("isConstant") or e.get("constant"):
                const_cnt += 1
    return const_cnt, total_valid - const_cnt


def _batch_load_worldbooks(
    db: Session,
    wb_ids: List[str],
    existing: Dict[str, WorldbookPackage] | None = None,
) -> Dict[str, WorldbookPackage]:
    wb_map = dict(existing or {})
    missing = [wid for wid in dict.fromkeys(wb_ids) if wid and wid not in wb_map]
    if missing:
        for wb in db.scalars(
            select(WorldbookPackage).where(WorldbookPackage.id.in_(missing))
        ).all():
            wb_map[wb.id] = wb
    return wb_map


def _build_session_worldbooks_payload(
    db: Session,
    session: ChatSession,
    character: Character,
    user_id: str,
) -> Dict[str, Any]:
    try:
        disabled_ids = set(json.loads(session.disabled_lorebooks_json or "[]"))
    except Exception:
        disabled_ids = set()

    # 1. 角色卡自带内嵌世界书（若已升级为独立配套世界书包，则由 boundWorldbooks 统一管理，避免重复计数与双倍注入）
    promoted_wb_id = (getattr(character, "companion_worldbook_id", "") or "").strip()
    emb_entries: List[Any] = []
    if not promoted_wb_id and character.embedded_lorebook_json:
        try:
            parsed_emb = json.loads(character.embedded_lorebook_json)
            if isinstance(parsed_emb, list):
                emb_entries = parsed_emb
        except Exception:
            emb_entries = []
    emb_const, emb_sel = _count_entry_zones(emb_entries, "hybrid")

    # 2. 用户个人书架拥有的全部世界书（本地导入 + 书库领取）
    owned_wbs = db.scalars(
        select(WorldbookPackage)
        .join(
            UserWorldbookDownload,
            UserWorldbookDownload.worldbook_id == WorldbookPackage.id,
        )
        .where(UserWorldbookDownload.user_id == user_id)
        .order_by(UserWorldbookDownload.downloaded_at.desc())
    ).all()
    wb_map = {wb.id: wb for wb in owned_wbs}

    # 3. 当前角色会话已绑定的多本世界书（批量补齐缺失引用并缓存反序列化结果）
    raw_bindings = _parse_bound_worldbooks(session.bound_worldbooks_json)
    wb_map = _batch_load_worldbooks(
        db,
        [b["worldbookId"] for b in raw_bindings],
        existing=wb_map,
    )
    entries_cache: Dict[str, List[Any]] = {}

    def _get_wb_entries(wb_obj: WorldbookPackage) -> List[Any]:
        cached = entries_cache.get(wb_obj.id)
        if cached is not None:
            return cached
        try:
            parsed = json.loads(wb_obj.entries_json)
            result = parsed if isinstance(parsed, list) else []
        except Exception:
            result = []
        entries_cache[wb_obj.id] = result
        return result

    bound_list: List[Dict[str, Any]] = []
    for b in raw_bindings:
        wb = wb_map.get(b["worldbookId"])
        if not wb or (wb.is_private and wb.creator_id != user_id):
            continue
        entries = _get_wb_entries(wb)
        const_cnt, sel_cnt = _count_entry_zones(entries, b["loadMode"])
        bound_list.append(
            {
                "worldbookId": wb.id,
                "title": wb.title,
                "author": wb.author_name,
                "enabled": b["enabled"],
                "priority": b["priority"],
                "scanDepth": b["scanDepth"],
                "tokenBudget": b["tokenBudget"],
                "recursive": b["recursive"],
                "loadMode": b["loadMode"],
                "totalEntries": len(entries),
                "constantCount": const_cnt,
                "selectiveCount": sel_cnt,
                "isPrivate": wb.is_private,
            }
        )

    available_list: List[Dict[str, Any]] = []
    for wb in owned_wbs:
        entries = _get_wb_entries(wb)
        const_cnt, sel_cnt = _count_entry_zones(entries, "hybrid")
        available_list.append(
            {
                "id": wb.id,
                "title": wb.title,
                "author": wb.author_name,
                "summary": wb.summary,
                "totalEntries": len(entries),
                "constantCount": const_cnt,
                "selectiveCount": sel_cnt,
                "isPrivate": wb.is_private,
            }
        )

    # 兼容旧版前端 lorebooks 字段
    legacy_toggles = [
        {
            "id": item["worldbookId"],
            "title": item["title"],
            "keywords": (
                "全书常驻(静态区)"
                if item["loadMode"] == "constant"
                else "按需触发(动态区)"
                if item["loadMode"] == "selective"
                else f"静态 {item['constantCount']} / 动态 {item['selectiveCount']}"
            ),
            "enabled": item["enabled"],
            "loadMode": item["loadMode"],
            "constantCount": item["constantCount"],
            "selectiveCount": item["selectiveCount"],
        }
        for item in bound_list
    ]

    return {
        "embeddedLorebook": {
            "enabled": "char_embedded" not in disabled_ids,
            "totalEntries": len(emb_entries),
            "constantCount": emb_const,
            "selectiveCount": emb_sel,
            "promotedWorldbookId": promoted_wb_id,
        },
        "boundWorldbooks": bound_list,
        "availableWorldbooks": available_list,
        "lorebooks": legacy_toggles,
    }


def _collect_candidate_lore_entries(
    db: Session,
    session: ChatSession,
    character: Character,
) -> List[Dict[str, Any]]:
    entries: List[Dict[str, Any]] = []
    try:
        disabled_ids = set(json.loads(session.disabled_lorebooks_json or "[]"))
    except Exception:
        disabled_ids = set()

    # 1. 角色卡自带内嵌世界书（仅在未升级为独立配套世界书包时注入，彻底杜绝重复注入与开关失效）
    promoted_wb_id = (getattr(character, "companion_worldbook_id", "") or "").strip()
    if not promoted_wb_id and "char_embedded" not in disabled_ids and character.embedded_lorebook_json:
        try:
            emb = json.loads(character.embedded_lorebook_json)
            if isinstance(emb, list):
                for item in emb:
                    if isinstance(item, dict):
                        cloned = dict(item)
                        cloned["bookLoadMode"] = "hybrid"
                        cloned["bookPriority"] = 50
                        cloned["bookTitle"] = f"{character.name} 内嵌设定"
                        entries.append(cloned)
        except Exception:
            pass

    # 2. 当前角色会话绑定的多本世界书（批量查询后按各自 loadMode 分配）
    bindings = _parse_bound_worldbooks(session.bound_worldbooks_json)
    enabled_bindings = [b for b in bindings if b["enabled"]]
    wb_map = _batch_load_worldbooks(
        db,
        [b["worldbookId"] for b in enabled_bindings],
    )
    for b in enabled_bindings:
        wb = wb_map.get(b["worldbookId"])
        if not wb or (wb.is_private and wb.creator_id != session.user_id):
            continue
        try:
            wb_entries = json.loads(wb.entries_json)
            if isinstance(wb_entries, list):
                for item in wb_entries:
                    if isinstance(item, dict):
                        cloned = dict(item)
                        cloned["bookLoadMode"] = b["loadMode"]
                        cloned.update(
                            bookId=wb.id,
                            scanDepth=b["scanDepth"],
                            tokenBudget=b["tokenBudget"],
                            recursive=b["recursive"],
                        )
                        cloned["bookPriority"] = b["priority"]
                        cloned["bookTitle"] = wb.title
                        entries.append(cloned)
        except Exception:
            continue

    return entries
