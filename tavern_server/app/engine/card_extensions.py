"""SillyTavern 高级角色卡扩展包与 MVU（MagVarUpdate）动态状态栏引擎。

统一支持老玩家常导入的进阶角色卡（PNG / JSON / CHARX）随卡携带的全部扩展能力：
1. 角色卡内置正则（data.extensions.regex_scripts / SPreset.RegexBinding）提取、去重与前端 HTML 状态栏识别；
2. 角色卡内置酒馆助手脚本与快捷按钮（data.extensions.tavern_helper，同时兼容 JS-Slash-Runner 元组列表与对象字典两种导出结构）；
3. 角色卡深度提示词（data.extensions.depth_prompt）；
4. MVU（MagVarUpdate）变量系统：
   - 自动扫描世界书 [InitVar] 词条（同时支持 JSON 与 YAML 缩进语法）及 tavern_helper.variables 初始化 stat_data；
   - 解析 AI 每轮回复中的 <UpdateVariable>（<Analysis> + RFC-6902 <JSONPatch> + Lodash 风格 _.set / _.add / _.unset / _.assign / _.insert / _.remove）以及多段式 <状态栏>/<statusbar> 结构块；
   - 流式期实时隐藏协议标签防闪烁，持久层记录楼层快照与变更明细（diff），动态区注入 stat_data 绝不污染 messages[0] 静态前缀（保护 KV-Cache）。
"""
from __future__ import annotations

import copy
from datetime import datetime, timezone
import json
import re
from typing import Any, Dict, List, Optional, Tuple
import uuid

from .macro_and_status import extract_card_regex_scripts


_INIT_VAR_TITLE_RE = re.compile(
    r"(?:\[\s*init\s*var\s*\]|\binitvar\b|初始化变量|初始变量|变量初始化)",
    re.IGNORECASE,
)
_CODE_FENCE_RE = re.compile(
    r"```(?:json|yaml|yml|json5|javascript|js)?\s*\n([\s\S]*?)```",
    re.IGNORECASE,
)
_UPDATE_VAR_BLOCK_RE = re.compile(
    r"<UpdateVariable\b[^>]*>([\s\S]*?)</UpdateVariable\s*>",
    re.IGNORECASE,
)
_ANALYSIS_BLOCK_RE = re.compile(
    r"<Analysis\b[^>]*>([\s\S]*?)</Analysis\s*>",
    re.IGNORECASE,
)
_JSON_PATCH_BLOCK_RE = re.compile(
    r"<JSONPatch\b[^>]*>([\s\S]*?)</JSONPatch\s*>",
    re.IGNORECASE,
)
_VAR_EDIT_BLOCK_RE = re.compile(
    r"<VariableEdit\b[^>]*>([\s\S]*?)</VariableEdit\s*>",
    re.IGNORECASE,
)
_RICH_STATUS_PANEL_RE = re.compile(
    r"<(状态栏|角色状态栏|主角状态|statusbar|status_panel|statuspanel)\b[^>]*>([\s\S]*?)</\1\s*>",
    re.IGNORECASE,
)
_PARTIAL_MVU_TAG_RE = re.compile(
    r"<(?:UpdateVariable|JSONPatch|VariableEdit|Analysis|状态栏|角色状态栏|主角状态|statusbar|status_panel|statuspanel)(?:\s[^>]*)?>[\s\S]*$",
    re.IGNORECASE,
)
_LODASH_CALL_RE = re.compile(
    r"_\.(set|add|unset|assign|insert|remove)\s*\(([\s\S]*?)\)\s*;?(?:\s*//[^\n]*)?",
    re.IGNORECASE,
)
_HTML_STATUS_TEMPLATE_RE = re.compile(
    r"<(?:style|script|div|section|article|table|iframe|svg)\b",
    re.IGNORECASE,
)
_HTML_WIDGET_INTENT_RE = re.compile(
    r"(状态栏|状态面板|主角状态|角色状态|面板|仪表|属性|着装|生理|好感|status|hud|panel|card|stat_data|dashboard|tracker|bar)",
    re.IGNORECASE,
)
_CARD_MVU_HINT_RE = re.compile(
    r"(?:<UpdateVariable|<JSONPatch|stat_data|\[InitVar\]|_\.set\s*\(|<状态栏|<statusbar)",
    re.IGNORECASE,
)
_MAX_MVU_HISTORY = 30
_MAX_HTML_WIDGET_CHARS = 160_000


def _now_iso() -> str:
    return datetime.now(timezone.utc).isoformat()


def _parse_json_relaxed(raw: str) -> Any:
    """容错解析 JSON（允许尾逗号与单行 // 注释）。"""
    text = (raw or "").strip()
    if not text:
        return None
    try:
        return json.loads(text)
    except Exception:
        pass
    # 去掉行首或空白后的 // 注释（小心不破坏 https://）
    no_comments = re.sub(r"(^|[\s,{}\[\]])//[^\n]*", r"\1", text, flags=re.MULTILINE)
    no_trailing_commas = re.sub(r",\s*([}\]])", r"\1", no_comments)
    try:
        return json.loads(no_trailing_commas)
    except Exception:
        return None


def _parse_yaml_scalar(raw: str) -> Any:
    val = raw.strip()
    if not val:
        return ""
    if (val.startswith('"') and val.endswith('"')) or (
        val.startswith("'") and val.endswith("'")
    ):
        inner = val[1:-1]
        if val.startswith('"'):
            try:
                return json.loads(val)
            except Exception:
                return inner
        return inner.replace("''", "'")
    if val.startswith("{") or val.startswith("["):
        parsed = _parse_json_relaxed(val)
        if parsed is not None:
            return parsed
    low = val.lower()
    if low == "true":
        return True
    if low == "false":
        return False
    if low in ("null", "none", "~"):
        return None
    if re.fullmatch(r"[+-]?\d+", val):
        try:
            return int(val)
        except ValueError:
            pass
    if re.fullmatch(r"[+-]?\d+\.\d+", val):
        try:
            return float(val)
        except ValueError:
            pass
    return val


def _strip_yaml_inline_comment(line: str) -> str:
    in_single = False
    in_double = False
    escaped = False
    for idx, ch in enumerate(line):
        if escaped:
            escaped = False
            continue
        if ch == "\\" and in_double:
            escaped = True
            continue
        if ch == "'" and not in_double:
            in_single = not in_single
        elif ch == '"' and not in_single:
            in_double = not in_double
        elif ch == "#" and not in_single and not in_double:
            if idx == 0 or line[idx - 1].isspace():
                return line[:idx].rstrip()
    return line.rstrip()


def parse_json_or_yaml_object(raw: str) -> Optional[Dict[str, Any]]:
    """纯 Python 零依赖解析 JSON 或常见 MVU YAML 缩进配置对象（支持嵌套字典、列表与 [值, 说明] 元组）。"""
    text = (raw or "").strip()
    if not text:
        return None

    # 若包含代码块，优先解析其中的 JSON / YAML
    fence_match = _CODE_FENCE_RE.search(text)
    candidates = [fence_match.group(1).strip(), text] if fence_match else [text]

    for cand in candidates:
        parsed_json = _parse_json_relaxed(cand)
        if isinstance(parsed_json, dict) and parsed_json:
            return parsed_json

        # 轻量 YAML 解析器：处理缩进映射与 `- item` 列表
        lines: List[Tuple[int, str]] = []
        for raw_line in cand.replace("\r\n", "\n").split("\n"):
            cleaned = _strip_yaml_inline_comment(raw_line)
            if not cleaned.strip():
                continue
            if cleaned.strip() in ("---", "..."):
                continue
            indent = len(cleaned) - len(cleaned.lstrip(" \t"))
            # 统一将 tab 视作 2 空格
            norm_indent = len(cleaned[:indent].replace("\t", "  "))
            lines.append((norm_indent, cleaned.strip()))

        if not lines:
            continue

        def _parse_block(start_idx: int, min_indent: int) -> Tuple[Any, int]:
            if start_idx >= len(lines):
                return {}, start_idx
            first_indent, first_content = lines[start_idx]
            if first_content.startswith("- ") or first_content == "-":
                arr: List[Any] = []
                i = start_idx
                while i < len(lines):
                    ind, content = lines[i]
                    if ind < min_indent:
                        break
                    if ind > first_indent:
                        break
                    if not (content.startswith("- ") or content == "-"):
                        break
                    rest = content[2:].strip() if content.startswith("- ") else ""
                    if not rest:
                        if i + 1 < len(lines) and lines[i + 1][0] > ind:
                            child, i = _parse_block(i + 1, lines[i + 1][0])
                            arr.append(child)
                        else:
                            arr.append(None)
                            i += 1
                    else:
                        # 检查是否是 `- key: val` 字典项
                        kv_m = re.match(r"^([^:\[\]{}]+?)\s*:\s*(.*)$", rest)
                        if kv_m and not rest.startswith(('"', "'")):
                            item_dict: Dict[str, Any] = {}
                            k = kv_m.group(1).strip().strip('"\'')
                            v_str = kv_m.group(2).strip()
                            if v_str:
                                item_dict[k] = _parse_yaml_scalar(v_str)
                                i += 1
                            elif i + 1 < len(lines) and lines[i + 1][0] > ind + 1:
                                child, i = _parse_block(i + 1, lines[i + 1][0])
                                item_dict[k] = child
                            else:
                                item_dict[k] = ""
                                i += 1
                            # 吸收同属该列表项的后续缩进键值
                            while i < len(lines) and lines[i][0] > ind:
                                sub_ind, sub_c = lines[i]
                                sub_kv = re.match(r"^([^:\[\]{}]+?)\s*:\s*(.*)$", sub_c)
                                if not sub_kv:
                                    break
                                sk = sub_kv.group(1).strip().strip('"\'')
                                sv = sub_kv.group(2).strip()
                                if sv:
                                    item_dict[sk] = _parse_yaml_scalar(sv)
                                    i += 1
                                elif i + 1 < len(lines) and lines[i + 1][0] > sub_ind:
                                    child, i = _parse_block(i + 1, lines[i + 1][0])
                                    item_dict[sk] = child
                                else:
                                    item_dict[sk] = ""
                                    i += 1
                            arr.append(item_dict)
                        else:
                            arr.append(_parse_yaml_scalar(rest))
                            i += 1
                return arr, i

            obj: Dict[str, Any] = {}
            i = start_idx
            while i < len(lines):
                ind, content = lines[i]
                if ind < min_indent:
                    break
                if ind > first_indent:
                    # 容错跳过异常多缩进行
                    i += 1
                    continue
                if content.startswith("- ") or content == "-":
                    break
                # 支持中文冒号与英文冒号（仅当未加引号的键名后紧跟冒号）
                colon_idx = -1
                in_q: Optional[str] = None
                for ci, ch in enumerate(content):
                    if ch in ('"', "'"):
                        if in_q == ch:
                            in_q = None
                        elif in_q is None:
                            in_q = ch
                    elif ch in (":", "：") and in_q is None:
                        colon_idx = ci
                        break
                if colon_idx <= 0:
                    i += 1
                    continue
                key = content[:colon_idx].strip().strip('"\'')
                val_part = content[colon_idx + 1 :].strip()
                if not key:
                    i += 1
                    continue
                if val_part in ("|", ">", "|-", ">-"):
                    # 多行文本块
                    block_lines: List[str] = []
                    i += 1
                    while i < len(lines) and lines[i][0] > ind:
                        block_lines.append(lines[i][1])
                        i += 1
                    obj[key] = ("\n" if val_part.startswith("|") else " ").join(block_lines)
                elif val_part:
                    obj[key] = _parse_yaml_scalar(val_part)
                    i += 1
                else:
                    if i + 1 < len(lines) and lines[i + 1][0] > ind:
                        child, i = _parse_block(i + 1, lines[i + 1][0])
                        obj[key] = child
                    else:
                        obj[key] = ""
                        i += 1
            return obj, i

        parsed_yaml, _ = _parse_block(0, lines[0][0])
        if isinstance(parsed_yaml, dict) and parsed_yaml:
            return parsed_yaml
    return None


def _is_card_html_status_regex(script: Dict[str, Any]) -> bool:
    """判断一条角色卡自带正则是否属于 HTML/CSS/JS 前端状态栏/面板美化模板。"""
    if not isinstance(script, dict):
        return False
    rep = str(script.get("replaceString") or "")
    if not rep.strip():
        return False
    if not _HTML_STATUS_TEMPLATE_RE.search(rep):
        return False
    name = str(script.get("scriptName") or script.get("name") or "")
    find_rx = str(script.get("findRegex") or "")
    # 若明显只是折叠块或纯小文字装饰标签（长度很短且无状态/面板语义），不误判为整块状态栏
    if len(rep) < 90 and not _HTML_WIDGET_INTENT_RE.search(f"{name} {find_rx} {rep}"):
        return False
    if "<details" in rep.lower() and not _HTML_WIDGET_INTENT_RE.search(f"{name} {find_rx}"):
        return False
    return True


def _extract_tavern_helper_raw(ext: Dict[str, Any]) -> Tuple[List[Dict[str, Any]], Dict[str, Any]]:
    """兼容 JS-Slash-Runner 两种常见导出结构：
    1) 元组数组：extensions.tavern_helper = [["scripts", [...]], ["variables", {...}]]
    2) 对象字典：extensions.tavern_helper = {"scripts": [...], "variables": {...}}
    """
    raw_th = (
        ext.get("tavern_helper")
        or ext.get("tavernHelper")
        or ext.get("js_slash_runner")
        or ext.get("JS-Slash-Runner")
    )
    scripts_raw: List[Any] = []
    variables_raw: Dict[str, Any] = {}

    if isinstance(raw_th, list):
        for pair in raw_th:
            if isinstance(pair, (list, tuple)) and len(pair) >= 2:
                k = str(pair[0] or "").strip().lower()
                v = pair[1]
                if k == "scripts" and isinstance(v, list):
                    scripts_raw.extend(v)
                elif k == "variables" and isinstance(v, dict):
                    variables_raw.update(v)
            elif isinstance(pair, dict):
                # 某些卡片直接将脚本列表放在数组里
                if pair.get("type") == "script" or "content" in pair:
                    scripts_raw.append(pair)
    elif isinstance(raw_th, dict):
        if isinstance(raw_th.get("scripts"), list):
            scripts_raw.extend(raw_th["scripts"])
        if isinstance(raw_th.get("variables"), dict):
            variables_raw.update(raw_th["variables"])
        if raw_th.get("type") == "script" and raw_th.get("content"):
            scripts_raw.append(raw_th)

    normalized_scripts: List[Dict[str, Any]] = []
    seen_ids: set[str] = set()
    for idx, item in enumerate(scripts_raw[:40]):
        if not isinstance(item, dict):
            continue
        content = str(item.get("content") or "").strip()
        name = str(item.get("name") or item.get("scriptName") or f"角色脚本 {idx + 1}").strip()[:120]
        raw_id = str(item.get("id") or f"card_script_{idx + 1}").strip()[:64]
        if raw_id in seen_ids:
            raw_id = f"{raw_id}_{idx + 1}"
        seen_ids.add(raw_id)

        raw_btn_obj = item.get("button") if isinstance(item.get("button"), dict) else {}
        btn_enabled = raw_btn_obj.get("enabled") is not False
        raw_btns = raw_btn_obj.get("buttons") if isinstance(raw_btn_obj.get("buttons"), list) else []
        buttons: List[Dict[str, Any]] = []
        if btn_enabled:
            for b in raw_btns[:24]:
                if isinstance(b, str) and b.strip():
                    buttons.append({"name": b.strip()[:40], "visible": True})
                elif isinstance(b, dict):
                    bname = str(b.get("name") or "").strip()[:40]
                    if bname:
                        buttons.append({"name": bname, "visible": b.get("visible") is not False})

        # 如果没有内容也没有按钮，跳过无效占位项
        if not content and not buttons:
            continue

        normalized_scripts.append(
            {
                "id": raw_id,
                "name": name,
                "enabled": item.get("enabled") is not False,
                "info": str(item.get("info") or "").strip()[:600],
                "content": content[:260_000],
                "buttons": buttons,
                "data": item.get("data") if isinstance(item.get("data"), dict) else {},
            }
        )

    return normalized_scripts, variables_raw


def extract_mvu_init_var(
    raw_card_json: str,
    embedded_entries: Optional[List[Dict[str, Any]]] = None,
    *,
    tavern_helper_variables: Optional[Dict[str, Any]] = None,
) -> Dict[str, Any]:
    """从角色卡配套世界书 [InitVar] 词条或 tavern_helper.variables 提取 MVU 初始 stat_data。"""
    entries: List[Dict[str, Any]] = []
    if isinstance(embedded_entries, list):
        entries.extend(e for e in embedded_entries if isinstance(e, dict))

    if not entries and raw_card_json:
        try:
            card = json.loads(raw_card_json.lstrip("\ufeff"))
        except Exception:
            card = None
        if isinstance(card, dict):
            data = card.get("data") if isinstance(card.get("data"), dict) else card
            book = data.get("character_book") if isinstance(data, dict) else None
            if isinstance(book, dict):
                raw_book_entries = book.get("entries")
                if isinstance(raw_book_entries, list):
                    entries.extend(e for e in raw_book_entries if isinstance(e, dict))
                elif isinstance(raw_book_entries, dict):
                    entries.extend(e for e in raw_book_entries.values() if isinstance(e, dict))

    # 1. 优先查找标题/备注/关键词包含 [InitVar] 的世界书词条
    for entry in entries:
        title = str(
            entry.get("title")
            or entry.get("comment")
            or entry.get("name")
            or ""
        ).strip()
        keys = entry.get("keywords") or entry.get("keys") or []
        keys_str = " ".join(str(k) for k in keys) if isinstance(keys, list) else str(keys)
        if not _INIT_VAR_TITLE_RE.search(f"{title} {keys_str}"):
            continue
        content = str(entry.get("content") or "").strip()
        if not content:
            continue
        parsed = parse_json_or_yaml_object(content)
        if isinstance(parsed, dict) and parsed:
            if isinstance(parsed.get("stat_data"), dict):
                return copy.deepcopy(parsed["stat_data"])
            return parsed

    # 2. 回退读取 tavern_helper.variables（含 stat_data 或直接状态字典）
    if isinstance(tavern_helper_variables, dict) and tavern_helper_variables:
        if isinstance(tavern_helper_variables.get("stat_data"), dict):
            return copy.deepcopy(tavern_helper_variables["stat_data"])
        filtered = {
            k: v
            for k, v in tavern_helper_variables.items()
            if not str(k).startswith("$") and not str(k).startswith("__")
        }
        if filtered:
            return copy.deepcopy(filtered)

    return {}


def extract_card_depth_prompt(raw_card_json: str) -> Optional[Dict[str, Any]]:
    """提取 SillyTavern 角色卡 data.extensions.depth_prompt（角色专属深度提示词）。"""
    if not raw_card_json:
        return None
    try:
        card = json.loads(raw_card_json.lstrip("\ufeff"))
    except Exception:
        return None
    if not isinstance(card, dict):
        return None
    data = card.get("data") if isinstance(card.get("data"), dict) else card
    ext = data.get("extensions") if isinstance(data, dict) else None
    if not isinstance(ext, dict):
        return None
    dp = ext.get("depth_prompt")
    if not isinstance(dp, dict):
        return None
    prompt = str(dp.get("prompt") or "").strip()
    if not prompt:
        return None
    try:
        depth = max(0, min(50, int(dp.get("depth", 4))))
    except (TypeError, ValueError):
        depth = 4
    role = str(dp.get("role") or "system").strip().lower()
    if role not in ("system", "user", "assistant"):
        role = "system"
    return {"prompt": prompt[:12000], "depth": depth, "role": role}


def extract_card_bundle(
    raw_card_json: str,
    embedded_entries: Optional[List[Dict[str, Any]]] = None,
) -> Dict[str, Any]:
    """一站式解析角色卡随卡携带的全部扩展能力：正则、酒馆助手脚本与按钮、MVU InitVar、深度提示词。"""
    card: Dict[str, Any] = {}
    if raw_card_json:
        try:
            parsed = json.loads(raw_card_json.lstrip("\ufeff"))
            if isinstance(parsed, dict):
                card = parsed
        except Exception:
            card = {}
    data = card.get("data") if isinstance(card.get("data"), dict) else card
    ext = data.get("extensions") if isinstance(data, dict) and isinstance(data.get("extensions"), dict) else {}

    raw_regexes = extract_card_regex_scripts(raw_card_json)
    # 兼容直接挂在顶层 regex_scripts 的简化导出卡
    if not raw_regexes and isinstance(card.get("regex_scripts"), list):
        raw_regexes = [s for s in card["regex_scripts"][:64] if isinstance(s, dict)]

    regex_items: List[Dict[str, Any]] = []
    html_status_regex_count = 0
    for idx, rx in enumerate(raw_regexes):
        find_rx = str(rx.get("findRegex") or "").strip()
        if not find_rx:
            continue
        is_html_widget = _is_card_html_status_regex(rx)
        if is_html_widget:
            html_status_regex_count += 1
        item = dict(rx)
        item["id"] = str(rx.get("id") or f"card_rx_{idx + 1}")[:48]
        item["scriptName"] = str(rx.get("scriptName") or rx.get("name") or f"卡内正则 {idx + 1}").strip()[:120]
        item["isHtmlStatusWidget"] = is_html_widget
        item["source"] = "card"
        regex_items.append(item)

    th_scripts, th_vars = _extract_tavern_helper_raw(ext)
    mvu_init = extract_mvu_init_var(
        raw_card_json,
        embedded_entries=embedded_entries,
        tavern_helper_variables=th_vars,
    )
    depth_prompt = extract_card_depth_prompt(raw_card_json)

    script_buttons: List[Dict[str, Any]] = []
    for sc in th_scripts:
        if not sc.get("enabled", True):
            continue
        for btn in sc.get("buttons") or []:
            if btn.get("visible", True):
                script_buttons.append(
                    {
                        "scriptId": sc["id"],
                        "scriptName": sc["name"],
                        "name": btn["name"],
                    }
                )

    # 检测角色卡世界书或设定中是否显式声明了 MVU / 自定义状态栏指令
    lore_hint = False
    for e in (embedded_entries or []):
        if isinstance(e, dict):
            blob = f"{e.get('title', '')} {e.get('content', '')}"
            if _CARD_MVU_HINT_RE.search(blob):
                lore_hint = True
                break
    persona_hint = bool(
        _CARD_MVU_HINT_RE.search(
            str(data.get("description") or "")
            + "\n"
            + str(data.get("system_prompt") or "")
            + "\n"
            + str(data.get("post_history_instructions") or "")
        )
    )
    has_mvu = bool(mvu_init) or lore_hint or persona_hint
    has_frontend_status = bool(
        mvu_init or html_status_regex_count > 0 or script_buttons or th_scripts
    )

    return {
        "regexScripts": regex_items,
        "tavernHelperScripts": th_scripts,
        "tavernHelperVariables": th_vars,
        "scriptButtons": script_buttons,
        "mvuInitData": mvu_init,
        "depthPrompt": depth_prompt,
        "summary": {
            "worldbookCount": len(embedded_entries) if isinstance(embedded_entries, list) else 0,
            "regexCount": len(regex_items),
            "htmlStatusRegexCount": html_status_regex_count,
            "scriptCount": len(th_scripts),
            "buttonCount": len(script_buttons),
            "hasMvu": has_mvu,
            "hasInitVar": bool(mvu_init),
            "hasDepthPrompt": depth_prompt is not None,
            "hasFrontendStatusBar": has_frontend_status,
            "scriptButtons": script_buttons,
        },
    }


def card_defines_custom_status_protocol(
    raw_card_json: str,
    embedded_entries: Optional[List[Dict[str, Any]]] = None,
) -> bool:
    """判断角色卡是否自带 MVU / 自定义状态栏协议（用于避免与墨屿默认 <status> 协议双写冲突）。"""
    bundle = extract_card_bundle(raw_card_json, embedded_entries=embedded_entries)
    summary = bundle["summary"]
    return bool(summary.get("hasMvu") or summary.get("htmlStatusRegexCount", 0) > 0)


# ─────────────────────────────────────────────────────────────────────────────
# MVU (MagVarUpdate) 变量状态机与增量补丁引擎
# ─────────────────────────────────────────────────────────────────────────────


def default_mvu_state(init_data: Optional[Dict[str, Any]] = None) -> Dict[str, Any]:
    init_copy = copy.deepcopy(init_data) if isinstance(init_data, dict) else {}
    return {
        "enabled": True,
        "initialized": bool(init_copy),
        "version": 1,
        "stat_data": init_copy,
        "latestHtmlWidget": "",
        "latestHtmlTitle": "",
        "lastAnalysis": "",
        "lastDiff": [],
        "history": [],
    }


def normalize_mvu_state(
    raw: Any,
    *,
    init_data: Optional[Dict[str, Any]] = None,
) -> Dict[str, Any]:
    obj: Dict[str, Any] = {}
    if isinstance(raw, dict):
        obj = copy.deepcopy(raw)
    elif isinstance(raw, str) and raw.strip():
        try:
            parsed = json.loads(raw)
            if isinstance(parsed, dict):
                obj = parsed
        except Exception:
            obj = {}

    if not obj:
        return default_mvu_state(init_data)

    stat_data = obj.get("stat_data")
    if not isinstance(stat_data, dict):
        stat_data = copy.deepcopy(init_data) if isinstance(init_data, dict) else {}
    elif not stat_data and not obj.get("initialized") and isinstance(init_data, dict) and init_data:
        stat_data = copy.deepcopy(init_data)
        obj["initialized"] = True

    return {
        "enabled": obj.get("enabled") is not False,
        "initialized": bool(obj.get("initialized") or stat_data),
        "version": max(1, int(obj.get("version") or 1)),
        "stat_data": stat_data,
        "latestHtmlWidget": str(obj.get("latestHtmlWidget") or "")[:_MAX_HTML_WIDGET_CHARS],
        "latestHtmlTitle": str(obj.get("latestHtmlTitle") or "")[:120],
        "lastAnalysis": str(obj.get("lastAnalysis") or "")[:2000],
        "lastDiff": obj.get("lastDiff") if isinstance(obj.get("lastDiff"), list) else [],
        "history": obj.get("history") if isinstance(obj.get("history"), list) else [],
    }


def _decode_json_pointer(path: str) -> List[str]:
    clean = (path or "").strip()
    if clean.startswith("/"):
        clean = clean[1:]
    if not clean:
        return []
    return [seg.replace("~1", "/").replace("~0", "~") for seg in clean.split("/")]


def _split_lodash_path(path: str) -> List[str]:
    clean = (path or "").strip().strip('"\'')
    if not clean:
        return []
    if clean.startswith("/"):
        return _decode_json_pointer(clean)
    # 支持 a.b[0].c 或 中文路径.字段
    tokens: List[str] = []
    for part in re.split(r"\.(?![^\[]*\])", clean):
        part = part.strip()
        if not part:
            continue
        bracket_parts = re.findall(r"[^\[\]]+", part)
        for bp in bracket_parts:
            b = bp.strip().strip('"\'')
            if b:
                tokens.append(b)
    return tokens


def _is_mvu_meta_tuple(val: Any) -> bool:
    """MVU 常见结构：[实际值, "给 AI 看的字段说明"]。"""
    return (
        isinstance(val, list)
        and len(val) == 2
        and isinstance(val[1], str)
        and not isinstance(val[0], (dict, list))
    )


def _unwrap_mvu_value(val: Any) -> Any:
    if _is_mvu_meta_tuple(val):
        return val[0]
    return val


def _apply_value_preserving_mvu_tuple(existing: Any, new_val: Any) -> Any:
    if _is_mvu_meta_tuple(existing) and not _is_mvu_meta_tuple(new_val) and not isinstance(new_val, (dict, list)):
        return [new_val, existing[1]]
    return new_val


def _get_at_tokens(root: Any, tokens: List[str]) -> Tuple[bool, Any]:
    cur = root
    for tok in tokens:
        if isinstance(cur, dict) and tok in cur:
            cur = cur[tok]
        elif isinstance(cur, list):
            if tok.isdigit() and 0 <= int(tok) < len(cur):
                cur = cur[int(tok)]
            else:
                return False, None
        else:
            return False, None
    return True, cur


def _set_at_tokens(root: Dict[str, Any], tokens: List[str], value: Any, *, op: str = "replace") -> Tuple[bool, Any, Any]:
    if not tokens:
        return False, None, None
    cur: Any = root
    for i, tok in enumerate(tokens[:-1]):
        nxt_tok = tokens[i + 1]
        if isinstance(cur, dict):
            if tok not in cur or cur[tok] is None:
                cur[tok] = [] if (nxt_tok == "-" or nxt_tok.isdigit()) else {}
            elif not isinstance(cur[tok], (dict, list)):
                cur[tok] = {}
            cur = cur[tok]
        elif isinstance(cur, list) and tok.isdigit():
            idx = int(tok)
            if 0 <= idx < len(cur):
                cur = cur[idx]
            else:
                return False, None, None
        else:
            return False, None, None

    last = tokens[-1]
    if isinstance(cur, dict):
        before = copy.deepcopy(cur.get(last))
        if op == "remove":
            if last in cur:
                del cur[last]
                return True, before, None
            return False, None, None
        if op == "add_num":
            base_val = _unwrap_mvu_value(cur.get(last, 0))
            try:
                delta = float(value)
                cur_num = float(base_val) if base_val is not None else 0.0
                res_num: Any = cur_num + delta
                if float(res_num).is_integer() and isinstance(base_val, int) and isinstance(value, int):
                    res_num = int(res_num)
                cur[last] = _apply_value_preserving_mvu_tuple(cur.get(last), res_num)
                return True, _unwrap_mvu_value(before), _unwrap_mvu_value(cur[last])
            except (TypeError, ValueError):
                return False, None, None
        if op == "assign" and isinstance(value, dict):
            existing = cur.get(last)
            if not isinstance(existing, dict):
                existing = {}
                cur[last] = existing
            existing.update(copy.deepcopy(value))
            return True, before, copy.deepcopy(existing)
        if op == "insert":
            existing = cur.get(last)
            if not isinstance(existing, list):
                existing = []
                cur[last] = existing
            existing.append(copy.deepcopy(value))
            return True, before, copy.deepcopy(existing)
        if op == "remove_item":
            existing = cur.get(last)
            if isinstance(existing, list):
                new_list = [x for x in existing if x != value]
                if len(new_list) != len(existing):
                    cur[last] = new_list
                    return True, before, copy.deepcopy(new_list)
            return False, None, None
        cur[last] = _apply_value_preserving_mvu_tuple(cur.get(last), copy.deepcopy(value))
        return True, _unwrap_mvu_value(before), _unwrap_mvu_value(cur[last])

    if isinstance(cur, list):
        if op == "remove":
            if last.isdigit() and 0 <= int(last) < len(cur):
                before = cur.pop(int(last))
                return True, before, None
            return False, None, None
        if last == "-":
            cur.append(copy.deepcopy(value))
            return True, None, copy.deepcopy(value)
        if last.isdigit():
            idx = int(last)
            if op == "add" and 0 <= idx <= len(cur):
                cur.insert(idx, copy.deepcopy(value))
                return True, None, copy.deepcopy(value)
            if 0 <= idx < len(cur):
                before = copy.deepcopy(cur[idx])
                cur[idx] = copy.deepcopy(value)
                return True, before, copy.deepcopy(value)
    return False, None, None


def _split_js_args(raw_args: str) -> List[str]:
    """按顶层逗号拆分 _.set('path', val, // comment) 参数列表。"""
    args: List[str] = []
    buf: List[str] = []
    depth_brack = 0
    depth_brace = 0
    depth_paren = 0
    in_q: Optional[str] = None
    escaped = False
    for ch in raw_args:
        if escaped:
            buf.append(ch)
            escaped = False
            continue
        if in_q:
            buf.append(ch)
            if ch == "\\":
                escaped = True
            elif ch == in_q:
                in_q = None
            continue
        if ch in ('"', "'", "`"):
            in_q = ch
            buf.append(ch)
        elif ch == "[":
            depth_brack += 1
            buf.append(ch)
        elif ch == "]":
            depth_brack = max(0, depth_brack - 1)
            buf.append(ch)
        elif ch == "{":
            depth_brace += 1
            buf.append(ch)
        elif ch == "}":
            depth_brace = max(0, depth_brace - 1)
            buf.append(ch)
        elif ch == "(":
            depth_paren += 1
            buf.append(ch)
        elif ch == ")":
            depth_paren = max(0, depth_paren - 1)
            buf.append(ch)
        elif ch == "," and depth_brack == 0 and depth_brace == 0 and depth_paren == 0:
            args.append("".join(buf).strip())
            buf = []
        else:
            buf.append(ch)
    tail = "".join(buf).strip()
    if tail:
        args.append(tail)
    return args


def _parse_js_value(raw: str) -> Any:
    s = re.sub(r"//[^\n]*", "", raw or "").strip()
    if not s:
        return ""
    if s.startswith("`") and s.endswith("`"):
        return s[1:-1]
    parsed = _parse_json_relaxed(s)
    if parsed is not None:
        return parsed
    return _parse_yaml_scalar(s)


def _merge_rich_section_dict(target: Dict[str, Any], incoming: Dict[str, Any], diff_out: List[Dict[str, Any]], prefix: str = "") -> None:
    for k, v in incoming.items():
        path = f"{prefix}.{k}" if prefix else str(k)
        if isinstance(v, dict) and isinstance(target.get(k), dict):
            _merge_rich_section_dict(target[k], v, diff_out, prefix=path)
        else:
            before = _unwrap_mvu_value(target.get(k))
            next_v = _apply_value_preserving_mvu_tuple(target.get(k), copy.deepcopy(v))
            if _unwrap_mvu_value(next_v) != before:
                target[k] = next_v
                diff_out.append(
                    {
                        "path": path,
                        "label": str(k),
                        "op": "replace" if before is not None else "add",
                        "before": before,
                        "after": _unwrap_mvu_value(next_v),
                        "summary": f"{k}: {_unwrap_mvu_value(next_v)}",
                    }
                )


def strip_partial_mvu_blocks_for_display(text: str) -> str:
    """流式输出期间实时隐藏未闭合或已闭合的 MVU <UpdateVariable> / <JSONPatch> / <Analysis> / <状态栏> 协议块。"""
    if not text or "<" not in text:
        return text
    cleaned = _UPDATE_VAR_BLOCK_RE.sub("", text)
    cleaned = _JSON_PATCH_BLOCK_RE.sub("", cleaned)
    cleaned = _VAR_EDIT_BLOCK_RE.sub("", cleaned)
    cleaned = _ANALYSIS_BLOCK_RE.sub("", cleaned)
    cleaned = _RICH_STATUS_PANEL_RE.sub("", cleaned)
    cleaned = _PARTIAL_MVU_TAG_RE.sub("", cleaned)
    return cleaned.rstrip()


def extract_and_apply_mvu_updates(
    raw_text: str,
    current_stat_data: Optional[Dict[str, Any]] = None,
) -> Tuple[str, Dict[str, Any], List[Dict[str, Any]], str]:
    """从单轮 AI 原始回复中提取并应用 MVU 更新与自定义多段式 <状态栏> 块。

    返回：(cleaned_text, next_stat_data, diff_list, analysis_text)
    """
    next_data: Dict[str, Any] = copy.deepcopy(current_stat_data) if isinstance(current_stat_data, dict) else {}
    diff: List[Dict[str, Any]] = []
    analyses: List[str] = []

    if not raw_text or "<" not in raw_text:
        return raw_text, next_data, diff, ""

    def _apply_json_patch_array(ops: Any) -> None:
        if not isinstance(ops, list):
            return
        for item in ops[:120]:
            if not isinstance(item, dict):
                continue
            op = str(item.get("op") or "replace").strip().lower()
            path = str(item.get("path") or "").strip()
            if not path:
                continue
            tokens = _decode_json_pointer(path)
            if not tokens:
                continue
            if op in ("replace", "add"):
                ok, before, after = _set_at_tokens(next_data, tokens, item.get("value"), op=op)
            elif op == "remove":
                ok, before, after = _set_at_tokens(next_data, tokens, None, op="remove")
            elif op == "move":
                from_tokens = _decode_json_pointer(str(item.get("from") or ""))
                found, moved_val = _get_at_tokens(next_data, from_tokens)
                if found:
                    _set_at_tokens(next_data, from_tokens, None, op="remove")
                    ok, before, after = _set_at_tokens(next_data, tokens, moved_val, op="add")
                else:
                    ok, before, after = False, None, None
            elif op == "copy":
                from_tokens = _decode_json_pointer(str(item.get("from") or ""))
                found, copied_val = _get_at_tokens(next_data, from_tokens)
                ok, before, after = (
                    _set_at_tokens(next_data, tokens, copy.deepcopy(copied_val), op="add")
                    if found
                    else (False, None, None)
                )
            else:
                ok, before, after = False, None, None

            if ok and before != after:
                label = tokens[-1]
                diff.append(
                    {
                        "path": "/".join(tokens),
                        "label": label,
                        "op": op,
                        "before": before,
                        "after": after,
                        "summary": f"{label}: {after}" if op != "remove" else f"移除 {label}",
                    }
                )

    def _process_update_body(body: str) -> None:
        # 1) 提取 <Analysis>
        for am in _ANALYSIS_BLOCK_RE.finditer(body):
            txt = am.group(1).strip()
            if txt:
                analyses.append(txt[:800])
        body_wo_analysis = _ANALYSIS_BLOCK_RE.sub("", body)

        # 2) 解析 <JSONPatch>
        handled_any = False
        for jm in _JSON_PATCH_BLOCK_RE.finditer(body_wo_analysis):
            inner = jm.group(1).strip()
            fm = _CODE_FENCE_RE.search(inner)
            if fm:
                inner = fm.group(1).strip()
            ops = _parse_json_relaxed(inner)
            if isinstance(ops, list):
                _apply_json_patch_array(ops)
                handled_any = True
        body_wo_jp = _JSON_PATCH_BLOCK_RE.sub("", body_wo_analysis)

        # 3) 解析 Lodash 风格命令 _.set / _.add / _.unset / _.assign / _.insert / _.remove
        for lm in _LODASH_CALL_RE.finditer(body_wo_jp):
            fn = lm.group(1).lower()
            args = _split_js_args(lm.group(2))
            if not args:
                continue
            path_arg = str(_parse_js_value(args[0]) or "").strip()
            tokens = _split_lodash_path(path_arg)
            if not tokens:
                continue
            val = _parse_js_value(args[1]) if len(args) >= 2 else None
            # 兼容经典 MVU 四参签名 _.set('path', oldVal, newVal)
            if fn == "set" and len(args) >= 3:
                val = _parse_js_value(args[2])
            op_map = {
                "set": "replace",
                "add": "add_num",
                "unset": "remove",
                "assign": "assign",
                "insert": "insert",
                "remove": "remove_item",
            }
            ok, before, after = _set_at_tokens(next_data, tokens, val, op=op_map[fn])
            handled_any = True
            if ok and before != after:
                label = tokens[-1]
                diff.append(
                    {
                        "path": ".".join(tokens),
                        "label": label,
                        "op": fn,
                        "before": before,
                        "after": after,
                        "summary": f"{label}: {after}" if fn != "unset" else f"清除 {label}",
                    }
                )

        # 4) 若块内直接写了一个 JSONPatch 数组或键值 YAML/JSON 对象，兜底解析
        if not handled_any and body_wo_jp.strip():
            raw_clean = body_wo_jp.strip()
            fm = _CODE_FENCE_RE.search(raw_clean)
            if fm:
                raw_clean = fm.group(1).strip()
            maybe_arr = _parse_json_relaxed(raw_clean)
            if isinstance(maybe_arr, list):
                _apply_json_patch_array(maybe_arr)
            else:
                maybe_obj = parse_json_or_yaml_object(raw_clean)
                if isinstance(maybe_obj, dict) and maybe_obj:
                    _merge_rich_section_dict(next_data, maybe_obj, diff)

    cleaned = raw_text
    for m in _UPDATE_VAR_BLOCK_RE.finditer(cleaned):
        _process_update_body(m.group(1))
    cleaned = _UPDATE_VAR_BLOCK_RE.sub("", cleaned)

    for m in _VAR_EDIT_BLOCK_RE.finditer(cleaned):
        _process_update_body(m.group(1))
    cleaned = _VAR_EDIT_BLOCK_RE.sub("", cleaned)

    for m in _JSON_PATCH_BLOCK_RE.finditer(cleaned):
        inner = m.group(1).strip()
        fm = _CODE_FENCE_RE.search(inner)
        if fm:
            inner = fm.group(1).strip()
        ops = _parse_json_relaxed(inner)
        if isinstance(ops, list):
            _apply_json_patch_array(ops)
    cleaned = _JSON_PATCH_BLOCK_RE.sub("", cleaned)

    for m in _ANALYSIS_BLOCK_RE.finditer(cleaned):
        txt = m.group(1).strip()
        if txt:
            analyses.append(txt[:800])
    cleaned = _ANALYSIS_BLOCK_RE.sub("", cleaned)

    # 同时兼容无 MVU 协议的传统多段式 <状态栏>...</状态栏> / <statusbar>...</statusbar> 结构化输出
    for m in _RICH_STATUS_PANEL_RE.finditer(cleaned):
        body = m.group(2).strip()
        if body:
            parsed_panel = parse_json_or_yaml_object(body)
            if isinstance(parsed_panel, dict) and parsed_panel:
                _merge_rich_section_dict(next_data, parsed_panel, diff)
    cleaned = _RICH_STATUS_PANEL_RE.sub("", cleaned)

    cleaned = re.sub(r"\n{3,}", "\n\n", cleaned).strip()
    return cleaned, next_data, diff[:40], "\n".join(analyses).strip()[:2000]


def apply_mvu_turn_update(
    current_state: Dict[str, Any],
    *,
    next_stat_data: Dict[str, Any],
    diff: List[Dict[str, Any]],
    analysis: str = "",
    html_widget: str = "",
    html_title: str = "",
    message_id: str = "",
) -> Tuple[Dict[str, Any], bool]:
    """将单轮解析出的 stat_data 与前端 HTML 状态栏合入会话 MVU 状态。"""
    st = normalize_mvu_state(current_state)
    changed = False

    if isinstance(next_stat_data, dict) and next_stat_data != st.get("stat_data"):
        st["stat_data"] = copy.deepcopy(next_stat_data)
        st["initialized"] = True
        changed = True
    if diff:
        st["lastDiff"] = diff[:40]
        changed = True
    if analysis:
        st["lastAnalysis"] = analysis[:2000]
        changed = True
    if html_widget and html_widget.strip():
        st["latestHtmlWidget"] = html_widget.strip()[:_MAX_HTML_WIDGET_CHARS]
        st["latestHtmlTitle"] = (html_title or st.get("latestHtmlTitle") or "角色状态栏").strip()[:120]
        changed = True

    if changed:
        st["version"] = int(st.get("version") or 1) + 1
        hist = list(st.get("history") or [])
        summary_text = (
            " | ".join(str(d.get("summary") or d.get("label") or "") for d in diff[:4] if isinstance(d, dict))
            or (f"更新前端面板：{st['latestHtmlTitle']}" if html_widget else "状态同步")
        )
        hist.append(
            {
                "version": st["version"],
                "messageId": message_id,
                "summary": summary_text[:200],
                "ts": _now_iso(),
            }
        )
        st["history"] = hist[-_MAX_MVU_HISTORY:]
    return st, changed


def format_mvu_state_for_prompt(mvu_state_raw: Any) -> str:
    """将当前会话的 MVU stat_data 格式化为紧凑、清晰的动态区上下文（绝不进入 messages[0] 静态前缀）。"""
    st = normalize_mvu_state(mvu_state_raw)
    if not st.get("enabled", True):
        return ""
    stat_data = st.get("stat_data")
    if not isinstance(stat_data, dict) or not stat_data:
        return ""
    try:
        dumped = json.dumps(stat_data, ensure_ascii=False, indent=2)
    except Exception:
        return ""
    if len(dumped) > 10_000:
        dumped = json.dumps(stat_data, ensure_ascii=False)[:10_000] + "..."
    return (
        "【当前角色状态变量（MVU stat_data，动态快照）】\n"
        "以下是截至上一轮的最新角色状态数据。请保持剧情数值、时间、地点、状态与着装连贯一致；"
        "若角色卡要求使用 <UpdateVariable>（<JSONPatch> 或 _.set）同步状态变动，请务必在回复末尾规范输出变动补丁。\n"
        f"```json\n{dumped}\n```"
    )


def expand_mvu_variable_macros(text: str, mvu_state_raw: Any) -> str:
    """展开角色卡世界书/深度提示词中常见的 MVU 变量宏（{{get_message_variable::stat_data}} / {{stat_data}}）。"""
    if not text or "{{" not in text:
        return text
    st = normalize_mvu_state(mvu_state_raw)
    stat_data = st.get("stat_data") if isinstance(st.get("stat_data"), dict) else {}
    if not stat_data:
        return text

    def _lookup(raw_key: str) -> Optional[str]:
        key = raw_key.strip()
        if not key:
            return None
        if key in ("stat_data", "stat_data."):
            return json.dumps(stat_data, ensure_ascii=False, indent=2)
        if key.startswith("stat_data.") or key.startswith("stat_data/"):
            sub = key[len("stat_data") + 1 :]
            found, val = _get_at_tokens(stat_data, _split_lodash_path(sub))
            if found:
                v = _unwrap_mvu_value(val)
                return json.dumps(v, ensure_ascii=False) if isinstance(v, (dict, list)) else str(v)
        found, val = _get_at_tokens(stat_data, _split_lodash_path(key))
        if found:
            v = _unwrap_mvu_value(val)
            return json.dumps(v, ensure_ascii=False) if isinstance(v, (dict, list)) else str(v)
        return None

    out = re.sub(
        r"\{\{\s*(?:get_message_variable|getvar)\s*::\s*([^}]+?)\s*\}\}",
        lambda m: _lookup(m.group(1)) if _lookup(m.group(1)) is not None else m.group(0),
        text,
        flags=re.IGNORECASE,
    )
    out = re.sub(
        r"\{\{\s*stat_data\s*\}\}",
        lambda _: json.dumps(stat_data, ensure_ascii=False, indent=2),
        out,
        flags=re.IGNORECASE,
    )
    return out
