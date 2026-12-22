"""桌面端偏好设置的规范化、合并与序列化工具。"""

from __future__ import annotations

import json
from typing import Any


DEFAULT_DESKTOP_PREFS: dict[str, Any] = {
    "pinnedCharacterIds": [],
    "recentCharacterIds": [],
    "hallViewMode": "cinema",
    "hallSortMode": "pinned_recent",
    "mediaFilter": "all",
    "spotlightOpen": True,
    "railCollapsed": False,
    "fxProfile": "cinematic",
    "windowAlwaysOnTop": False,
    "closeToTray": False,
    "bossKeyEnabled": True,
    "bossKeyCombo": "alt+grave",
    "birthdayMmDd": "",
}

_LIST_LIMITS = {
    "pinnedCharacterIds": 60,
    "recentCharacterIds": 24,
}

_ENUM_VALUES = {
    "hallViewMode": {"cinema", "poster", "compact"},
    "hallSortMode": {"pinned_recent", "newest", "name"},
    "mediaFilter": {"all", "dynamic", "static"},
    "fxProfile": {"cinematic", "balanced", "calm"},
    "bossKeyCombo": {"alt+grave", "ctrl+shift+h", "alt+q"},
}

_BOOL_FIELDS = {
    "spotlightOpen",
    "railCollapsed",
    "windowAlwaysOnTop",
    "closeToTray",
    "bossKeyEnabled",
}


def _as_mapping(raw: Any) -> dict[str, Any]:
    """尽量将输入转换为字典，任何异常都返回空字典。"""
    try:
        if raw is None:
            return {}
        if isinstance(raw, str):
            value = json.loads(raw)
            return value if isinstance(value, dict) else {}
        return raw if isinstance(raw, dict) else {}
    except Exception:
        return {}


def _clean_string_list(value: Any, limit: int) -> list[str]:
    """清洗字符串列表，去除空值、重复项并保持原有顺序。"""
    if not isinstance(value, (list, tuple)):
        return []

    result: list[str] = []
    seen: set[str] = set()
    for item in value:
        if not isinstance(item, str):
            continue
        item = item.strip()
        if not item or item in seen:
            continue
        seen.add(item)
        result.append(item)
        if len(result) >= limit:
            break
    return result


def _clean_birthday_mmdd(value: Any) -> str:
    """校验 MM-DD 生日格式（允许 02-29），非法或空值返回空字符串。"""
    if not isinstance(value, str):
        return ""
    s = value.strip()
    if len(s) != 5 or s[2] != "-":
        return ""
    mm_str, dd_str = s[:2], s[3:]
    if not (mm_str.isdigit() and dd_str.isdigit()):
        return ""
    month = int(mm_str)
    day = int(dd_str)
    max_days = {
        1: 31, 2: 29, 3: 31, 4: 30, 5: 31, 6: 30,
        7: 31, 8: 31, 9: 30, 10: 31, 11: 30, 12: 31,
    }
    if month not in max_days or day < 1 or day > max_days[month]:
        return ""
    return f"{month:02d}-{day:02d}"


def normalize_desktop_prefs(raw: Any) -> dict[str, Any]:
    """安全地返回规范化桌面偏好设置，永不向调用方抛出异常。"""
    try:
        source = _as_mapping(raw)
        result: dict[str, Any] = {
            "pinnedCharacterIds": _clean_string_list(
                source.get("pinnedCharacterIds", DEFAULT_DESKTOP_PREFS["pinnedCharacterIds"]),
                _LIST_LIMITS["pinnedCharacterIds"],
            ),
            "recentCharacterIds": _clean_string_list(
                source.get("recentCharacterIds", DEFAULT_DESKTOP_PREFS["recentCharacterIds"]),
                _LIST_LIMITS["recentCharacterIds"],
            ),
        }

        for field, allowed in _ENUM_VALUES.items():
            value = source.get(field, DEFAULT_DESKTOP_PREFS[field])
            result[field] = value if isinstance(value, str) and value in allowed else DEFAULT_DESKTOP_PREFS[field]

        for field in _BOOL_FIELDS:
            value = source.get(field, DEFAULT_DESKTOP_PREFS[field])
            result[field] = value if isinstance(value, bool) else DEFAULT_DESKTOP_PREFS[field]

        result["birthdayMmDd"] = _clean_birthday_mmdd(source.get("birthdayMmDd", ""))

        return result
    except Exception:
        return dict(DEFAULT_DESKTOP_PREFS)


def merge_desktop_prefs(current_raw: Any, patch: Any) -> dict[str, Any]:
    """仅合并补丁中出现的字段，并对每个字段执行安全规范化。"""
    current = normalize_desktop_prefs(current_raw)
    patch_mapping = _as_mapping(patch)

    merged = dict(current)
    for field in DEFAULT_DESKTOP_PREFS:
        if field in patch_mapping:
            merged[field] = patch_mapping[field]

    normalized = normalize_desktop_prefs(merged)

    for field in DEFAULT_DESKTOP_PREFS:
        if field not in patch_mapping:
            normalized[field] = current[field]

    return normalized


def dump_desktop_prefs(prefs: dict[str, Any]) -> str:
    """将偏好设置规范化后序列化为 UTF-8 JSON 字符串。"""
    return json.dumps(
        normalize_desktop_prefs(prefs),
        ensure_ascii=False,
        separators=(",", ":"),
    )
