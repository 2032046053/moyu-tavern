import json
from typing import Any, Dict, List

from sqlalchemy import select
from sqlalchemy.orm import Session

from ..models.entities import (
    Character,
    ChatSession,
    UserWorldbookDownload,
    WorldbookPackage,
)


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
        result.append(
            {
                "worldbookId": wb_id,
                "enabled": item.get("enabled") is not False,
                "priority": item.get("priority", 100),
                "scanDepth": item.get("scanDepth", 8),
                "tokenBudget": item.get("tokenBudget", 2048),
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

    # 1. 角色卡自带内嵌世界书
    emb_entries: List[Any] = []
    if character.embedded_lorebook_json:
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
        if not wb:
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

    # 1. 角色卡自带内嵌世界书（默认遵循按词条规则）
    if "char_embedded" not in disabled_ids and character.embedded_lorebook_json:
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
        if not wb:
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
