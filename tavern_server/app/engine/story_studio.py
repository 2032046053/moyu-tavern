from __future__ import annotations

import copy
import json
import re
from datetime import datetime, timezone
from typing import Any, Dict, List, Optional, Tuple

from .model_context import estimate_messages_tokens, estimate_text_tokens


_SOURCE_TYPES = {
    "preset",
    "character",
    "persona",
    "worldbook_constant",
    "worldbook_dynamic",
    "story_state",
    "memory",
    "author_note",
    "history",
}


def _as_text(value: Any) -> str:
    return str(value) if value is not None else ""


def _unique_strings(value: Any, limit: int) -> List[str]:
    if not isinstance(value, (list, tuple)):
        value = [value] if value is not None else []
    result: List[str] = []
    seen = set()
    for item in value:
        text = _as_text(item).strip()
        if text and text not in seen:
            seen.add(text)
            result.append(text)
        if len(result) >= limit:
            break
    return result


def _as_dict(raw: Any) -> Dict[str, Any]:
    if isinstance(raw, dict):
        return raw
    if isinstance(raw, str) and raw.strip():
        try:
            parsed = json.loads(raw)
            if isinstance(parsed, dict):
                return parsed
        except Exception:
            return {}
    return {}


def normalize_compiler_config(raw: Any) -> Dict[str, Any]:
    raw = _as_dict(raw)
    ratios = raw.get("budgetRatios")
    ratios = ratios if isinstance(ratios, dict) else {}
    defaults = {"worldbook": 0.25, "memory": 0.15, "history": 0.55}
    normalized_ratios: Dict[str, float] = {}
    for key, default in defaults.items():
        try:
            value = float(ratios.get(key, default))
        except (TypeError, ValueError):
            value = default
        normalized_ratios[key] = max(0.05, min(0.90, value))
    try:
        depth = int(raw.get("authorNoteDepth", 2))
    except (TypeError, ValueError):
        depth = 2
    return {
        "excludedBlockIds": _unique_strings(raw.get("excludedBlockIds"), 120),
        "lockedBlockIds": _unique_strings(raw.get("lockedBlockIds"), 120),
        "authorNote": _as_text(raw.get("authorNote")).strip()[:2000],
        "authorNoteDepth": max(0, min(12, depth)),
        "budgetRatios": normalized_ratios,
    }


def compile_prompt_ast(
    blocks: List[Dict[str, Any]],
    *,
    target_limit_tokens: int,
    config: Optional[Dict[str, Any]] = None,
) -> Dict[str, Any]:
    cfg = normalize_compiler_config(config)
    try:
        limit = max(1024, int(target_limit_tokens or 131072))
    except (TypeError, ValueError):
        limit = 131072
    excluded_ids = set(cfg["excludedBlockIds"])
    locked_ids = set(cfg["lockedBlockIds"])
    items: List[Dict[str, Any]] = []
    for index, source in enumerate(blocks or []):
        source = source if isinstance(source, dict) else {}
        content = _as_text(source.get("content"))
        block_id = _as_text(source.get("blockId")).strip()
        source_type = _as_text(source.get("sourceType"))
        try:
            priority = int(source.get("priority", 0))
        except (TypeError, ValueError):
            priority = 0
        can_exclude = bool(source.get("canExclude", False))
        can_lock = bool(source.get("canLock", False))
        excluded = can_exclude and block_id in excluded_ids
        locked = bool(source.get("defaultLocked", False)) or (
            can_lock and block_id in locked_ids
        )
        items.append({
            "source": source,
            "index": index,
            "content": content,
            "tokenCount": max(0, int(estimate_text_tokens(content)) + 6),
            "priority": priority,
            "excluded": excluded,
            "locked": locked,
            "truncated": False,
        })

    used = 0
    for item in items:
        if not item["excluded"] and item["locked"]:
            used += item["tokenCount"]
    for item in sorted(
        (x for x in items if not x["excluded"] and not x["locked"]),
        key=lambda x: (x["priority"], x["index"]),
        reverse=True,
    ):
        if used + item["tokenCount"] <= limit:
            used += item["tokenCount"]
        else:
            item["truncated"] = True

    output_blocks: List[Dict[str, Any]] = []
    category: Dict[str, int] = {}
    excluded_tokens = dropped_tokens = 0
    compiled: List[Dict[str, str]] = []
    for item in items:
        source = item["source"]
        excluded = item["excluded"]
        truncated = item["truncated"]
        if excluded:
            excluded_tokens += item["tokenCount"]
        elif truncated:
            dropped_tokens += item["tokenCount"]
        if not excluded and not truncated:
            category[_as_text(source.get("sourceType"))] = (
                category.get(_as_text(source.get("sourceType")), 0)
                + item["tokenCount"]
            )
            compiled.append({
                "role": _as_text(source.get("role")) or "user",
                "content": item["content"],
            })
        output_blocks.append({
            "blockId": _as_text(source.get("blockId")),
            "sourceType": _as_text(source.get("sourceType")),
            "title": _as_text(source.get("title")),
            "role": _as_text(source.get("role")),
            "tokenCount": item["tokenCount"],
            "priority": item["priority"],
            "locked": item["locked"],
            "excluded": excluded,
            "truncated": truncated,
            "droppedReason": "exceeds_token_budget" if truncated else "",
            "canExclude": bool(source.get("canExclude", False)),
            "canLock": bool(source.get("canLock", False)),
            "preview": item["content"][:260],
        })
    return {
        "targetLimitTokens": limit,
        "usedTokens": used,
        "excludedTokens": excluded_tokens,
        "droppedTokens": dropped_tokens,
        "utilization": round(used / limit, 4),
        "categoryBreakdown": category,
        "blocks": output_blocks,
        "compiledMessages": compiled,
        "config": cfg,
    }


STORY_STATE_PROTOCOL_PROMPT = (
    "当剧情中信任、好感、体力、金钱、地点、时段、关系阶段、身体状态、"
    "持有道具或任务目标发生实质变化时，请在回复最末尾附加单行 "
    "<story_state>{...}</story_state>。仅输出有变动的字段，支持 "
    "trustDelta、affinityDelta、staminaDelta、goldDelta、location、timeOfDay、"
    "relationshipStage、condition、addItems、removeItems、addQuests、"
    "completeQuests、custom。正文中不要提及此标签。"
)

STORY_STATE_PROTOCOL_PROMPT_NO_AFFINITY = (
    "当剧情中信任、体力、金钱、地点、时段、关系阶段、身体状态、"
    "持有道具或任务目标发生实质变化时，请在回复最末尾附加单行 "
    "<story_state>{...}</story_state>。仅输出有变动的字段，支持 "
    "trustDelta、staminaDelta、goldDelta、location、timeOfDay、"
    "relationshipStage、condition、addItems、removeItems、addQuests、"
    "completeQuests、custom。正文中不要提及此标签。"
)


def default_story_state(
    *, initial_location: str = "酒馆内室", initial_affinity: int = 60
) -> Dict[str, Any]:
    try:
        affinity = int(initial_affinity)
    except (TypeError, ValueError):
        affinity = 60
    return {
        "enabled": True,
        "autoExtract": True,
        "version": 1,
        "variables": {
            "affinity": max(0, min(100, affinity)),
            "trust": 50,
            "stamina": 100,
            "gold": 100,
            "location": (_as_text(initial_location).strip() or "酒馆内室")[:80],
            "timeOfDay": "初夜",
            "relationshipStage": "初遇",
            "condition": "正常",
            "inventory": [],
            "activeQuests": [],
            "custom": {},
        },
        "history": [],
    }


def normalize_story_state(
    raw: Any, *, initial_location: str = "酒馆内室", initial_affinity: int = 60
) -> Dict[str, Any]:
    if isinstance(raw, str):
        try:
            raw = json.loads(raw)
        except (TypeError, ValueError, json.JSONDecodeError):
            raw = None
    base = default_story_state(
        initial_location=initial_location, initial_affinity=initial_affinity
    )
    if not isinstance(raw, dict):
        return base
    base["enabled"] = bool(raw.get("enabled", True))
    base["autoExtract"] = bool(raw.get("autoExtract", True))
    base["version"] = max(1, int(raw.get("version", 1) or 1))
    variables = raw.get("variables")
    if isinstance(variables, dict):
        base["variables"].update(copy.deepcopy(variables))
    base["history"] = copy.deepcopy(raw.get("history", [])) if isinstance(raw.get("history"), list) else []
    return base


def extract_story_state_tag(raw_text: str) -> Tuple[str, Optional[Dict[str, Any]]]:
    text = _as_text(raw_text)
    pattern = re.compile(r"<story_state>(.*?)</story_state>", re.I | re.S)
    matches = list(pattern.finditer(text))
    parsed: Optional[Dict[str, Any]] = None
    if matches:
        for match in reversed(matches):
            try:
                value = json.loads(match.group(1).strip())
                if isinstance(value, dict):
                    parsed = value
                    break
            except (TypeError, ValueError, json.JSONDecodeError):
                continue
        text = pattern.sub("", text)
    else:
        text = re.sub(r"<story_state>.*$", "", text, flags=re.I | re.S)
    return text.strip(), parsed


_LABELS = {
    "affinity": "好感度", "trust": "信任度", "stamina": "体力", "gold": "金钱",
    "location": "地点", "timeOfDay": "时段", "relationshipStage": "关系阶段",
    "condition": "身体状态", "inventory": "持有道具", "activeQuests": "任务目标",
    "custom": "自定义变量",
}


def _make_diff(key: str, before: Any, after: Any, summary: Optional[str] = None) -> Dict[str, Any]:
    return {
        "key": key,
        "label": _LABELS.get(key, key),
        "before": copy.deepcopy(before),
        "after": copy.deepcopy(after),
        "summary": summary or f"{_LABELS.get(key, key)}已更新",
    }


def _clean_list(value: Any, limit: int) -> List[str]:
    return _unique_strings(value, limit)


def apply_story_state_patch(
    state: Dict[str, Any],
    patch: Dict[str, Any],
    *,
    source: str = "ai",
    message_id: str = "",
    note: str = "",
) -> Tuple[Dict[str, Any], List[Dict[str, Any]]]:
    new_state = normalize_story_state(copy.deepcopy(state))
    variables = new_state["variables"]
    patch = patch if isinstance(patch, dict) else {}
    diffs: List[Dict[str, Any]] = []

    for key in ("enabled", "autoExtract"):
        if key in patch and isinstance(patch[key], bool):
            old = new_state[key]
            if old != patch[key]:
                new_state[key] = patch[key]
    numeric = {"affinity": (0, 100), "trust": (0, 100), "stamina": (0, 100), "gold": (0, None)}
    for key, bounds in numeric.items():
        old = variables.get(key, 0)
        value = old
        if key + "Delta" in patch:
            try:
                value = old + int(patch[key + "Delta"])
            except (TypeError, ValueError):
                value = old
        if key in patch:
            try:
                value = int(patch[key])
            except (TypeError, ValueError):
                value = old
        value = max(bounds[0], value) if bounds[1] is None else max(bounds[0], min(bounds[1], value))
        if value != old:
            delta = value - old
            diffs.append(_make_diff(key, old, value, f"{_LABELS[key]} {old} → {value} ({delta:+d})"))
            variables[key] = value

    for key in ("location", "timeOfDay", "relationshipStage", "condition"):
        if key in patch:
            value = _as_text(patch[key]).strip()[:80]
            if value and value != variables.get(key):
                diffs.append(_make_diff(key, variables.get(key), value))
                variables[key] = value

    for key, add_key, remove_key, limit in (
        ("inventory", "addItems", "removeItems", 40),
        ("activeQuests", "addQuests", "completeQuests", 20),
    ):
        old = _clean_list(variables.get(key), limit)
        if key in patch and isinstance(patch[key], list):
            current = _clean_list(patch[key], limit)
        else:
            current = old[:]
            for item in _clean_list(patch.get(add_key), limit):
                if item not in current:
                    current.append(item)
            current = [x for x in current if x not in set(_clean_list(patch.get(remove_key), limit))]
            current = current[:limit]
        if current != old:
            diffs.append(_make_diff(key, old, current))
            variables[key] = current

    if isinstance(patch.get("custom"), dict):
        old = copy.deepcopy(variables.get("custom", {}))
        custom = old if isinstance(old, dict) else {}
        for key, value in patch["custom"].items():
            if value is None or value == "":
                custom.pop(str(key), None)
            else:
                custom[str(key)] = value
        variables["custom"] = dict(list(custom.items())[:24])
        if variables["custom"] != old:
            diffs.append(_make_diff("custom", old, variables["custom"]))
    if diffs:
        new_state["version"] = int(new_state.get("version", 1)) + 1
        new_state.setdefault("history", []).append({
            "version": new_state["version"],
            "timestamp": datetime.now(timezone.utc).isoformat(),
            "source": source,
            "messageId": message_id,
            "note": note,
            "diff": diffs,
            "snapshot": copy.deepcopy(variables),
        })
        new_state["history"] = new_state["history"][-60:]
    return new_state, diffs


def rollback_story_state(
    state: Dict[str, Any], target_version: int
) -> Tuple[Dict[str, Any], List[Dict[str, Any]]]:
    normalized = normalize_story_state(state)
    record = next((x for x in normalized["history"] if x.get("version") == target_version), None)
    if not record or not isinstance(record.get("snapshot"), dict):
        raise ValueError("未找到目标版本快照")
    old = normalized["variables"]
    new_state = copy.deepcopy(normalized)
    new_state["variables"] = copy.deepcopy(record["snapshot"])
    diffs = [
        _make_diff(k, old.get(k), new_state["variables"].get(k))
        for k in set(old) | set(new_state["variables"])
        if old.get(k) != new_state["variables"].get(k)
    ]
    if diffs:
        new_state["version"] += 1
        new_state["history"].append({
            "version": new_state["version"],
            "timestamp": datetime.now(timezone.utc).isoformat(),
            "source": "rollback",
            "messageId": "",
            "note": f"恢复至版本 {target_version}",
            "diff": diffs,
            "snapshot": copy.deepcopy(new_state["variables"]),
        })
        new_state["history"] = new_state["history"][-60:]
    return new_state, diffs


def format_story_state_for_prompt(
    state: Dict[str, Any],
    *,
    enable_affinity: bool = True,
) -> str:
    if not isinstance(state, dict) or not state.get("enabled", True):
        return ""
    v = state.get("variables", {})
    inventory = "、".join(v.get("inventory", [])) or "无"
    quests = "、".join(v.get("activeQuests", [])) or "无"
    metric_parts = []
    if enable_affinity:
        metric_parts.append(f"好感{v.get('affinity', 0)}")
    metric_parts.extend([
        f"信任{v.get('trust', 0)}",
        f"体力{v.get('stamina', 0)}",
        f"金钱{v.get('gold', 0)}",
    ])
    return (
        "【剧情状态】\n"
        + " ".join(metric_parts)
        + "\n"
        f"地点:{v.get('location', '')} 时段:{v.get('timeOfDay', '')} "
        f"关系:{v.get('relationshipStage', '')} 状态:{v.get('condition', '')}\n"
        f"道具:{inventory} 任务:{quests}"
    )


def normalize_worldlines_store(raw: Any) -> Dict[str, Any]:
    raw = _as_dict(raw)
    lines = raw.get("worldlines", [])
    lines = lines if isinstance(lines, list) else []
    result: List[Dict[str, Any]] = []
    seen = set()
    for item in lines:
        if not isinstance(item, dict):
            continue
        ident = _as_text(item.get("id")).strip()
        if ident and ident not in seen:
            seen.add(ident)
            result.append(copy.deepcopy(item))
    if "main" not in seen:
        result.insert(0, {"id": "main", "name": "当前主线"})
    active = _as_text(raw.get("activeWorldlineId")).strip() or "main"
    if active not in {x["id"] for x in result}:
        active = "main"
    return {"activeWorldlineId": active, "worldlines": result}


def build_worldline_tree(
    worldlines: List[Dict[str, Any]], active_id: str, current_message_count: int
) -> List[Dict[str, Any]]:
    nodes = {x.get("id"): x for x in worldlines if isinstance(x, dict) and x.get("id")}
    children: Dict[str, List[str]] = {key: [] for key in nodes}
    roots: List[str] = []
    for ident, node in nodes.items():
        parent = node.get("parentWorldlineId")
        if parent in nodes:
            children[parent].append(ident)
        else:
            roots.append(ident)
    result: List[Dict[str, Any]] = []
    def visit(ident: str, depth: int) -> None:
        node = nodes[ident]
        messages = node.get("snapshotMessages")
        count = current_message_count if ident == active_id else (
            len(messages) if isinstance(messages, list) else int(node.get("messageCount", 0) or 0)
        )
        result.append({
            **{k: copy.deepcopy(v) for k, v in node.items() if k not in {"snapshotMessages", "snapshotMemory"}},
            "depth": depth,
            "childrenIds": children.get(ident, []),
            "isActive": ident == active_id,
            "messageCount": count,
        })
        for child in children.get(ident, []):
            visit(child, depth + 1)
    for root in roots:
        visit(root, 0)
    return result


def diff_worldline_messages(
    left_messages: List[Dict[str, Any]], right_messages: List[Dict[str, Any]]
) -> Dict[str, Any]:
    def normalize(messages: List[Dict[str, Any]]) -> List[Dict[str, Any]]:
        return [{
            "id": _as_text(x.get("id")),
            "seq": x.get("seq", i + 1),
            "role": _as_text(x.get("role")),
            "content": _as_text(x.get("content")),
        } for i, x in enumerate(messages or []) if isinstance(x, dict)]
    left, right = normalize(left_messages), normalize(right_messages)
    common = 0
    while common < len(left) and common < len(right) and left[common] == right[common]:
        common += 1
    fork = common + 1
    start = max(0, common - 1)
    rows = []
    for i in range(start, max(len(left), len(right))):
        l = left[i] if i < len(left) else None
        r = right[i] if i < len(right) else None
        status = "same" if l == r else ("left_only" if r is None else ("right_only" if l is None else "changed"))
        rows.append({"seq": i + 1, "status": status, "left": l, "right": r})
    return {
        "forkSeq": fork,
        "commonPrefixCount": common,
        "leftCount": len(left),
        "rightCount": len(right),
        "divergenceCount": sum(x["status"] != "same" for x in rows),
        "rows": rows,
    }


def normalize_group_config(raw: Any, primary_character_id: str) -> Dict[str, Any]:
    raw = _as_dict(raw)
    primary = _as_text(primary_character_id).strip()
    members = _unique_strings(raw.get("memberCharacterIds"), 6)
    members = [x for x in members if x != primary]
    members.insert(0, primary)
    policy = raw.get("turnPolicy")
    if policy not in {"sequential", "contextual", "manual", "all_reply"}:
        policy = "sequential"
    try:
        index = max(0, int(raw.get("nextTurnIndex", 0)))
    except (TypeError, ValueError):
        index = 0
    return {
        "enabled": bool(raw.get("enabled", False)),
        "memberCharacterIds": members[:6],
        "turnPolicy": policy,
        "mutedCharacterIds": [x for x in _unique_strings(raw.get("mutedCharacterIds"), 6) if x in members],
        "nextTurnIndex": index,
    }


def select_group_speakers(
    config: Dict[str, Any],
    members: List[Dict[str, Any]],
    *,
    user_text: str = "",
    mentioned_character_ids: Optional[List[str]] = None,
    recent_speaker_ids: Optional[List[str]] = None,
) -> Tuple[List[Dict[str, Any]], int]:
    muted = set(config.get("mutedCharacterIds", []))
    active = [m for m in members if m.get("id") not in muted]
    if not active:
        active = list(members[:1])
    mentions = mentioned_character_ids or []
    found: List[Dict[str, Any]] = []
    for wanted in mentions:
        for member in active:
            if member.get("id") == wanted and member not in found:
                found.append(member)
    for member in active:
        name = _as_text(member.get("name"))
        if name and re.search(r"@" + re.escape(name), user_text):
            if member not in found:
                found.append(member)
    if found:
        return found[:4], (int(config.get("nextTurnIndex", 0)) + len(found)) % max(1, len(active))
    index = int(config.get("nextTurnIndex", 0)) % max(1, len(active))
    policy = config.get("turnPolicy", "sequential")
    if policy == "all_reply":
        return active[:4], (index + len(active[:4])) % max(1, len(active))
    if policy == "contextual":
        def score(member: Dict[str, Any]) -> int:
            values = [_as_text(member.get("name")), _as_text(member.get("title"))]
            values += [_as_text(x) for x in member.get("tags", [])]
            return sum(1 for value in values if value and value.lower() in user_text.lower())
        scores = [score(m) for m in active]
        if max(scores, default=0) == 0 and recent_speaker_ids:
            recent = recent_speaker_ids[-1]
            index = next((i for i, m in enumerate(active) if m.get("id") == recent), index)
            index = (index + 1) % len(active)
        else:
            index = max(range(len(active)), key=lambda i: scores[i])
    return [active[index]], (index + 1) % max(1, len(active))


def build_group_director_prompt(
    *,
    speaker: Dict[str, Any],
    all_members: List[Dict[str, Any]],
    muted_ids: List[str],
    user_name: str,
    director_instruction: str = "",
) -> str:
    speaker_id = speaker.get("id")
    present = [m.get("name", m.get("id", "")) for m in all_members if m.get("id") != speaker_id and m.get("id") not in set(muted_ids)]
    muted = [m.get("name", m.get("id", "")) for m in all_members if m.get("id") in set(muted_ids)]
    text = (
        f"【群聊导演指令】本轮唯一发言角色：{speaker.get('name', speaker_id)}。\n"
        f"在场同行：{'、'.join(present) or '无'}；旁观沉默：{'、'.join(muted) or '无'}。\n"
        f"请严格以当前角色第一视角演出，只回应旅人{user_name}及当前情境，"
        "绝不替其他角色或旅人代写台词、行动或内心。保持角色口吻，不要解释导演规则。"
    )
    if director_instruction.strip():
        text += "\n导演补充：" + director_instruction.strip()
    return text
