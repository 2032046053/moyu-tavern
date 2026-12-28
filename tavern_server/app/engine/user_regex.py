"""用户独立正则工坊引擎（User Regex Workshop）：

- 100% 兼容 SillyTavern Regex JSON 字段（findRegex / replaceString / placement / markdownOnly / promptOnly / minDepth / maxDepth / trimStrings / substituteRegex）；
- 支持 `global`（全局）与 `character`（绑定单张角色卡）两种作用域；
- 严格区分「展示层（markdownOnly）」与「提示词层（promptOnly）」：
  - 展示层规则绝不改写发给上游模型的历史消息，100% 保护 KV-Cache 前缀命中率；
  - 提示词层规则仅作用于发往模型的历史消息副本（并严格跳过 messages[0] 静态系统前缀），绝不破坏数据库保存的展示正文。
"""
from __future__ import annotations

import json
import re
from typing import Any, Dict, List, Optional, Tuple
import uuid

import regex as _regex_lib

from .macro_and_status import apply_regex_scripts

MAX_USER_REGEX_SCRIPTS = 160
MAX_REGEX_PATTERN_LEN = 4000
MAX_REPLACEMENT_LEN = 180_000

_VALID_SCOPES = ("global", "character")
_VALID_PLACEMENTS = (1, 2, 5)


def _clamp_int(val: Any, low: int, high: int) -> Optional[int]:
    if val is None or val == "":
        return None
    try:
        n = int(val)
    except (TypeError, ValueError):
        return None
    return max(low, min(high, n))


def _normalize_find_regex(raw: Any) -> str:
    s = str(raw or "").strip()
    if not s:
        return ""
    if len(s) > MAX_REGEX_PATTERN_LEN:
        s = s[:MAX_REGEX_PATTERN_LEN]
    return s


def validate_regex_pattern(find_regex: str) -> Tuple[bool, str]:
    """校验 SillyTavern 格式 `/pattern/flags` 或裸正则语法是否合法。"""
    raw = (find_regex or "").strip()
    if not raw:
        return False, "匹配正则表达式不能为空"
    if len(raw) > MAX_REGEX_PATTERN_LEN:
        return False, f"正则表达式过长（超过 {MAX_REGEX_PATTERN_LEN} 字符）"
    pattern = raw
    flags = "g"
    if raw.startswith("/") and len(raw) > 2:
        last = raw.rfind("/")
        if last > 0:
            pattern = raw[1:last]
            flags = raw[last + 1 :]
            bad_flags = set(flags) - set("gimsu")
            if bad_flags:
                return False, f"不支持的正则标志位：{''.join(sorted(bad_flags))}"
    if not pattern:
        return False, "匹配正则主体不能为空"
    opts = 0
    if "i" in flags:
        opts |= _regex_lib.I
    if "m" in flags:
        opts |= _regex_lib.M
    if "s" in flags:
        opts |= _regex_lib.S
    try:
        _regex_lib.compile(pattern, opts)
    except _regex_lib.error as exc:
        return False, f"正则语法错误：{exc}"
    return True, ""


def normalize_user_regex_script(
    item: Any,
    *,
    default_scope: str = "global",
    default_character_id: str = "",
) -> Optional[Dict[str, Any]]:
    if not isinstance(item, dict):
        return None
    find_regex = _normalize_find_regex(
        item.get("findRegex") if "findRegex" in item else item.get("pattern")
    )
    if not find_regex:
        return None

    script_id = str(item.get("id") or "").strip()[:48]
    if not script_id:
        script_id = f"urx_{uuid.uuid4().hex[:10]}"

    script_name = str(
        item.get("scriptName") or item.get("name") or item.get("title") or "未命名正则"
    ).strip()[:120]

    replace_str = str(
        item.get("replaceString")
        if "replaceString" in item
        else (item.get("replacement") or "")
    )
    if len(replace_str) > MAX_REPLACEMENT_LEN:
        replace_str = replace_str[:MAX_REPLACEMENT_LEN]

    raw_trim = item.get("trimStrings")
    trim_strings: List[str] = []
    if isinstance(raw_trim, list):
        for t in raw_trim[:20]:
            ts = str(t or "")
            if ts:
                trim_strings.append(ts[:200])

    raw_places = item.get("placement")
    places: List[int] = []
    if isinstance(raw_places, list):
        for p in raw_places:
            try:
                pi = int(p)
            except (TypeError, ValueError):
                continue
            if pi in _VALID_PLACEMENTS and pi not in places:
                places.append(pi)
    if not places:
        places = [2]

    markdown_only = bool(item.get("markdownOnly", False))
    prompt_only = bool(item.get("promptOnly", False))
    # 兼容简化 layer 字段（display | prompt | both）
    layer = str(item.get("layer") or "").strip().lower()
    if layer == "display":
        markdown_only, prompt_only = True, False
    elif layer == "prompt":
        markdown_only, prompt_only = False, True
    elif layer == "both":
        markdown_only, prompt_only = False, False
    elif markdown_only and prompt_only:
        # 不能同时为 True（否则两边都跳过），优先归为双层生效
        markdown_only, prompt_only = False, False

    sub_raw = item.get("substituteRegex", 0)
    try:
        sub_mode = int(sub_raw) if sub_raw is not None else 0
    except (TypeError, ValueError):
        sub_mode = 0
    if sub_mode not in (0, 1, 2):
        sub_mode = 0

    min_depth = _clamp_int(item.get("minDepth"), 0, 999)
    max_depth = _clamp_int(item.get("maxDepth"), 0, 999)
    if min_depth is not None and max_depth is not None and min_depth > max_depth:
        min_depth, max_depth = max_depth, min_depth

    scope = str(item.get("scope") or default_scope or "global").strip().lower()
    if scope not in _VALID_SCOPES:
        scope = "global"
    character_id = str(
        item.get("characterId")
        if item.get("characterId") is not None
        else default_character_id
    ).strip()[:64]
    if scope == "global":
        character_id = ""
    elif not character_id:
        scope = "global"

    source = str(item.get("source") or "user").strip().lower()
    if source not in ("user", "card"):
        source = "user"
    is_html_widget = bool(item.get("isHtmlStatusWidget", False))

    return {
        "id": script_id,
        "scriptName": script_name or "未命名正则",
        "findRegex": find_regex,
        "replaceString": replace_str,
        "trimStrings": trim_strings,
        "placement": places,
        "disabled": bool(item.get("disabled", False)),
        "markdownOnly": markdown_only,
        "promptOnly": prompt_only,
        "substituteRegex": sub_mode,
        "minDepth": min_depth,
        "maxDepth": max_depth,
        "scope": scope,
        "characterId": character_id,
        "source": source,
        "isHtmlStatusWidget": is_html_widget,
    }


def normalize_user_regex_list(
    raw: Any,
    *,
    default_scope: str = "global",
    default_character_id: str = "",
) -> List[Dict[str, Any]]:
    data = raw
    if isinstance(raw, str):
        try:
            data = json.loads(raw or "[]")
        except Exception:
            data = []
    if not isinstance(data, list):
        return []
    out: List[Dict[str, Any]] = []
    seen_ids: set[str] = set()
    for item in data[:MAX_USER_REGEX_SCRIPTS]:
        norm = normalize_user_regex_script(
            item,
            default_scope=default_scope,
            default_character_id=default_character_id,
        )
        if not norm:
            continue
        if norm["id"] in seen_ids:
            norm["id"] = f"urx_{uuid.uuid4().hex[:10]}"
        seen_ids.add(norm["id"])
        out.append(norm)
    return out


def parse_imported_regex_payload(
    raw: Any,
    *,
    default_scope: str = "global",
    default_character_id: str = "",
) -> List[Dict[str, Any]]:
    """兼容导入单条 SillyTavern 正则 JSON、数组、{regex_scripts: [...]} 或角色卡/预设 extensions 包。"""
    obj = raw
    if isinstance(raw, str):
        text = raw.lstrip("\ufeff").strip()
        if not text:
            return []
        obj = json.loads(text)

    candidates: List[Any] = []
    if isinstance(obj, list):
        candidates = obj
    elif isinstance(obj, dict):
        if "findRegex" in obj or "pattern" in obj:
            candidates = [obj]
        else:
            for key in ("regex_scripts", "regexScripts", "scripts", "regexes"):
                if isinstance(obj.get(key), list):
                    candidates.extend(obj[key])
            ext = obj.get("extensions")
            if isinstance(ext, dict) and isinstance(ext.get("regex_scripts"), list):
                candidates.extend(ext["regex_scripts"])
            data_node = obj.get("data")
            if isinstance(data_node, dict):
                d_ext = data_node.get("extensions")
                if isinstance(d_ext, dict) and isinstance(d_ext.get("regex_scripts"), list):
                    candidates.extend(d_ext["regex_scripts"])

    return normalize_user_regex_list(
        candidates,
        default_scope=default_scope,
        default_character_id=default_character_id,
    )


def collect_user_regex_scripts(
    user: Any,
    *,
    character_id: str = "",
    layer: str = "all",
) -> List[Dict[str, Any]]:
    """收集当前用户针对指定角色生效的自定义正则（global + 匹配 character_id）。

    layer:
      - "display": 仅展示层或双层规则（过滤掉 promptOnly）
      - "prompt": 仅提示词层或双层规则（过滤掉 markdownOnly）
      - "all": 全部启用规则
    """
    raw_json = getattr(user, "regex_scripts_json", "[]") if user is not None else "[]"
    all_rules = normalize_user_regex_list(raw_json)
    clean_cid = (character_id or "").strip()
    matched: List[Dict[str, Any]] = []
    for rule in all_rules:
        if rule.get("disabled"):
            continue
        scope = rule.get("scope") or "global"
        if scope == "character" and (not clean_cid or rule.get("characterId") != clean_cid):
            continue
        if layer == "display" and rule.get("promptOnly"):
            continue
        if layer == "prompt" and rule.get("markdownOnly"):
            continue
        matched.append(rule)
    return matched


def import_card_regex_scripts_for_user(
    user: Any,
    character_id: str,
    card_regexes: List[Dict[str, Any]],
) -> Tuple[int, List[Dict[str, Any]]]:
    """将角色卡自带 extensions.regex_scripts 自动导入并绑定到用户正则工坊（按 character_id 作用域去重）。"""
    clean_cid = (character_id or "").strip()
    if user is None or not clean_cid or not card_regexes:
        return 0, []

    existing = normalize_user_regex_list(getattr(user, "regex_scripts_json", "[]"))
    existing_sigs = {
        (
            str(r.get("characterId") or ""),
            str(r.get("scriptName") or "").strip(),
            str(r.get("findRegex") or "").strip(),
        )
        for r in existing
    }
    seen_ids = {str(r.get("id") or "") for r in existing}
    added_rules: List[Dict[str, Any]] = []

    for idx, raw_rule in enumerate(card_regexes[:64]):
        if not isinstance(raw_rule, dict):
            continue
        candidate = dict(raw_rule)
        candidate["scope"] = "character"
        candidate["characterId"] = clean_cid
        candidate["source"] = "card"
        norm = normalize_user_regex_script(
            candidate,
            default_scope="character",
            default_character_id=clean_cid,
        )
        if not norm:
            continue
        sig = (clean_cid, norm["scriptName"].strip(), norm["findRegex"].strip())
        if sig in existing_sigs:
            continue
        if norm["id"] in seen_ids or norm["id"].startswith("card_rx_"):
            norm["id"] = f"crx_{clean_cid[-6:]}_{idx + 1}_{uuid.uuid4().hex[:6]}"
        seen_ids.add(norm["id"])
        existing_sigs.add(sig)
        added_rules.append(norm)

    if added_rules:
        merged = (existing + added_rules)[:MAX_USER_REGEX_SCRIPTS]
        user.regex_scripts_json = json.dumps(merged, ensure_ascii=False)
    return len(added_rules), added_rules


def merge_effective_card_and_user_regex_scripts(
    user: Any,
    *,
    character_id: str,
    raw_card_json: str,
    layer: str = "display",
) -> List[Dict[str, Any]]:
    """合并用户正则工坊与角色卡内置正则，严格防重复执行并尊重用户在工坊中对卡内正则的启停/编辑。"""
    from .macro_and_status import extract_card_regex_scripts

    clean_cid = (character_id or "").strip()
    all_user_rules = normalize_user_regex_list(
        getattr(user, "regex_scripts_json", "[]") if user is not None else "[]"
    )
    active_user_rules = collect_user_regex_scripts(
        user,
        character_id=clean_cid,
        layer=layer,
    )
    # 无论用户在工坊中是否禁用，只要该角色卡的某条正则已被纳管进工坊，均以工坊版本为准（不再回退执行原卡旧副本）
    managed_sigs = {
        (
            str(r.get("scriptName") or "").strip(),
            str(r.get("findRegex") or "").strip(),
        )
        for r in all_user_rules
        if (r.get("scope") == "character" and r.get("characterId") == clean_cid)
    }
    managed_find_only = {
        str(r.get("findRegex") or "").strip()
        for r in all_user_rules
        if (
            r.get("scope") == "character"
            and r.get("characterId") == clean_cid
            and r.get("source") == "card"
        )
    }

    fallback_card_rules: List[Dict[str, Any]] = []
    for raw_rule in extract_card_regex_scripts(raw_card_json) or ():
        if not isinstance(raw_rule, dict) or raw_rule.get("disabled"):
            continue
        if layer == "display" and raw_rule.get("promptOnly"):
            continue
        if layer == "prompt" and raw_rule.get("markdownOnly"):
            continue
        name_k = str(raw_rule.get("scriptName") or raw_rule.get("name") or "").strip()
        find_k = str(raw_rule.get("findRegex") or "").strip()
        if (name_k, find_k) in managed_sigs or (find_k and find_k in managed_find_only):
            continue
        fallback_card_rules.append(raw_rule)

    return [*active_user_rules, *fallback_card_rules]


def apply_user_prompt_regexes_to_messages(
    messages: List[Dict[str, str]],
    scripts: List[Dict[str, Any]],
    *,
    char_name: str = "",
    user_name: str = "",
) -> List[Dict[str, str]]:
    """在发送给模型的 prompt 消息副本上执行提示词层正则：
    - 绝不修改 `messages[0]` 静态系统前缀（100% 保护 KV-Cache 前缀命中）；
    - 跳过所有 `markdownOnly` 展示层规则；
    - 按真实历史深度（从最后一条消息倒数 0, 1, 2...）与角色（user=1, assistant=2）精准匹配。
    """
    if not messages or not scripts:
        return messages
    prompt_rules = [s for s in scripts if not s.get("disabled") and not s.get("markdownOnly")]
    if not prompt_rules:
        return messages

    total = len(messages)
    updated: List[Dict[str, str]] = []
    for idx, msg in enumerate(messages):
        role = str(msg.get("role") or "")
        content = str(msg.get("content") or "")
        # 严格保护 messages[0] 静态系统设定块不被正则改动，守住 KV-Cache 前缀
        if idx == 0 and role == "system":
            updated.append(msg)
            continue
        if role == "user":
            placement = 1
        elif role == "assistant":
            placement = 2
        else:
            updated.append(msg)
            continue
        depth = total - 1 - idx
        transformed = apply_regex_scripts(
            content,
            prompt_rules,
            placement=placement,
            for_prompt=True,
            depth=depth,
            char_name=char_name,
            user_name=user_name,
        )
        if transformed != content:
            updated.append({**msg, "content": transformed})
        else:
            updated.append(msg)
    return updated


def test_user_regex_preview(
    *,
    sample_text: str,
    scripts: List[Dict[str, Any]],
    placement: int = 2,
    depth: int = 0,
    char_name: str = "角色",
    user_name: str = "旅人",
) -> Dict[str, Any]:
    """实时测试展示层与提示词层双通道正则效果（ReDoS 超时保护由底层 engine 保障）。"""
    before = str(sample_text or "")
    display_after = apply_regex_scripts(
        before,
        scripts,
        placement=placement,
        for_prompt=False,
        depth=depth,
        char_name=char_name,
        user_name=user_name,
        seed_key="regex_preview",
    )
    prompt_after = apply_regex_scripts(
        before,
        scripts,
        placement=placement,
        for_prompt=True,
        depth=depth,
        char_name=char_name,
        user_name=user_name,
        seed_key="regex_preview",
    )
    return {
        "before": before,
        "displayAfter": display_after,
        "promptAfter": prompt_after,
        "changedDisplay": display_after != before,
        "changedPrompt": prompt_after != before,
    }
