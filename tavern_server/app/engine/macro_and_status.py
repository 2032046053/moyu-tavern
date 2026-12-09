from datetime import datetime
import json
import hashlib
import random
import regex
import re
from typing import Any, Dict, Optional, Tuple

_THINK_RE = re.compile(r"<think>.*?</think>", re.DOTALL | re.IGNORECASE)
_STATUS_TAG_RE = re.compile(r"<status>\s*(\{.*?\})\s*</status>", re.DOTALL | re.IGNORECASE)
_STATUS_FENCE_RE = re.compile(r"```status\s*(\{.*?\})\s*```", re.DOTALL | re.IGNORECASE)


_MACRO_RE = re.compile(
    r"{{(char|user|persona|description|scenario|idle_duration|time|date|weekday|pick:[^{}]+|random:[^{}]+|roll:[^{}]+)}}|<(BOT|USER)>",
    re.IGNORECASE,
)
_DICE_RE = re.compile(r"(\d{1,2})d(\d{1,5})([+-]\d{1,6})?", re.IGNORECASE)


_ST_COMMENT_RE = re.compile(r"\{\{\s*//[\s\S]*?\}\}")
_ST_VAR_RE = re.compile(
    r"\{\{\s*(setvar|addvar|incvar|decvar|getvar|setglobalvar|addglobalvar|incglobalvar|decglobalvar|getglobalvar)\s*::([^{}]*?)\}\}",
    re.IGNORECASE,
)
_ST_TRIM_RE = re.compile(r"(?:[ \t]*\r?\n)*[ \t]*\{\{\s*trim\s*\}\}[ \t]*(?:\r?\n[ \t]*)*", re.IGNORECASE)
_ST_SIMPLE_RE = re.compile(r"\{\{\s*(newline|noop)\s*\}\}", re.IGNORECASE)


def _to_number(value: Any) -> Optional[float]:
    try:
        return float(str(value).strip())
    except (TypeError, ValueError):
        return None


def _format_number(value: float) -> str:
    return str(int(value)) if value == int(value) else str(value)


def expand_st_macros(text: str, variables: Optional[Dict[str, str]] = None) -> str:
    """展开 SillyTavern 预设常用的无状态/变量宏：
    - `{{// 注释}}` 整段移除，避免作者备注被当成规则发给模型；
    - `{{setvar::名::值}}` / `{{addvar}}` / `{{incvar}}` / `{{decvar}}` 及 global 版本：写入变量并输出空串；
    - `{{getvar::名}}` / `{{getglobalvar::名}}`：读取变量（未定义为空串）；
    - `{{trim}}`（吞掉两侧换行）、`{{newline}}`、`{{noop}}`。
    变量按调用顺序逐条求值，调用方应在同一次组装内复用同一个 variables 字典。
    """
    if not text or "{{" not in text:
        return text or ""
    store = variables if variables is not None else {}
    text = _ST_COMMENT_RE.sub("", text)

    def var_replace(match: re.Match) -> str:
        op = match.group(1).lower()
        scope = "g:" if "global" in op else "l:"
        base = op.replace("global", "")
        name, _sep, value = match.group(2).partition("::")
        key = scope + name.strip()
        if base == "getvar":
            return str(store.get(key, ""))
        if base == "setvar":
            store[key] = value
        elif base == "addvar":
            current = store.get(key, "")
            a, b = _to_number(current), _to_number(value)
            store[key] = _format_number(a + b) if a is not None and b is not None else str(current) + value
        elif base in ("incvar", "decvar"):
            current = _to_number(store.get(key, 0)) or 0.0
            store[key] = _format_number(current + (1 if base == "incvar" else -1))
        return ""

    text = _ST_VAR_RE.sub(var_replace, text)
    text = _ST_TRIM_RE.sub("", text)
    return _ST_SIMPLE_RE.sub(lambda m: "\n" if m.group(1).lower() == "newline" else "", text)


def expand_macros(text: str, char_name: str, user_name: str, *,
                  persona: Optional[str] = None, dynamic: bool = False, description=None, scenario=None, anchor=None, idle_seconds=None,
                  variables: Optional[Dict[str, str]] = None) -> str:
    """静态设定只展开固定值，实时宏在动态注入位置展开。"""
    text = expand_st_macros(text, variables)
    fixed = {"char": char_name, "bot": char_name, "user": user_name}
    if persona is not None:
        fixed["persona"] = persona
    fixed.update({key: value for key, value in (("description", description), ("scenario", scenario))
                  if value is not None})
    if dynamic and idle_seconds is not None:
        fixed["idle_duration"] = str(max(0, int(idle_seconds))) + "秒"
    now = datetime.now().astimezone() if dynamic else anchor

    def replace(match: re.Match) -> str:
        raw = match.group(1) or match.group(2)
        key = raw.lower()
        if key in fixed:
            return fixed[key]
        if key.startswith(("pick:", "random:")):
            argument = raw.partition(":")[2]
            choices = [v.strip() for v in (argument[1:].split("::") if argument.startswith(":") else argument.split(",")) if v.strip()]
            if not choices:
                return match.group()
            if key.startswith("pick:"):
                digest = hashlib.sha256((char_name + user_name + raw).encode()).digest()
                return choices[int.from_bytes(digest[:4], "big") % len(choices)]
            return random.choice(choices) if dynamic else choices[0]
        if now is None:
            return match.group()
        if key == "date":
            return now.date().isoformat()
        if key == "time":
            return now.strftime("%H:%M")
        if key == "weekday":
            return "星期" + "一二三四五六日"[now.weekday()]
        if dynamic and key.startswith("roll:"):
            dice = _DICE_RE.fullmatch(raw[5:].strip())
            if dice:
                count, sides = int(dice[1]), int(dice[2])
                if count and sides:
                    return str(sum(random.randint(1, sides) for _ in range(count))
                               + int(dice[3] or 0))
        return match.group()

    return _MACRO_RE.sub(replace, text or "")


_HISTORY_BLOCK_RE = re.compile(
    r"<(status|think|thinking)>.*?</\1>|```status\s.*?```",
    re.DOTALL | re.IGNORECASE,
)


def card_prompt_filters(raw_card_json, extra_rules=()):
    """只接受用于发送提示词的删除规则，跳过使用替换模板的显示脚本。"""
    try:
        card = json.loads(raw_card_json or "{}")
    except (ValueError, TypeError):
        return []
    data = card.get("data", card) if isinstance(card, dict) else {}
    extensions = data.get("extensions") if isinstance(data, dict) else None
    scripts = extensions.get("regex_scripts") if isinstance(extensions, dict) else None
    filters = []
    rules = (scripts[:32] if isinstance(scripts, list) else []) + [
        {"findRegex": value, "promptOnly": True, "replaceString": "", "placement": [2]} for value in extra_rules]
    for rule in rules:
        if not isinstance(rule, dict) or rule.get("disabled") or rule.get("promptOnly") is not True:
            continue
        if rule.get("replaceString") != "":
            continue
        source = rule.get("findRegex")
        places = rule.get("placement")
        if not isinstance(source, str) or not source.startswith("/") or not isinstance(places, list):
            continue
        pattern, sep, flags = source[1:].rpartition("/")
        if not sep or not pattern or len(pattern) > 512 or set(flags) - set("gimsu"):
            continue
        options = sum(flag for letter, flag in (("i", regex.I), ("m", regex.M), ("s", regex.S))
                      if letter in flags)
        try:
            compiled = regex.compile(pattern, options)
        except regex.error:
            continue
        roles = {role for position, role in ((1, "user"), (2, "assistant")) if position in places}
        if roles:
            low, high = rule.get("minDepth"), rule.get("maxDepth")
            if any(v is not None and not isinstance(v, int) for v in (low, high)):
                continue
            filters.append((roles, compiled, 0 if "g" in flags else 1, low, high))
    return filters


def clean_prompt_history(history, keep_recent=4, filters=()):
    """仅清理较早的角色输出副本，保留玩家引用、近期状态和原始聊天记录。"""
    cleaned = []
    cutoff = len(history) - keep_recent
    for index, item in enumerate(history):
        content = item.get("content", "").strip()
        if index < cutoff and item["role"] == "assistant":
            content = _HISTORY_BLOCK_RE.sub("", content).strip()
        for roles, pattern, count, low, high in filters:
            depth = len(history) - 1 - index
            if (low is not None and depth < low) or (high is not None and depth > high):
                continue
            if item["role"] in roles:
                try:
                    content = pattern.sub("", content, count=count, timeout=0.01).strip()
                except TimeoutError:
                    continue
        if content:
            cleaned.append({"role": item["role"], "content": content})
    return cleaned


def strip_partial_blocks_for_display(streaming_text: str) -> str:
    """在流式吐字阶段隐藏未闭合或已闭合的 <think> 与 <status> 块，让前端打字机只展示纯净正文。"""
    cleaned = _THINK_RE.sub("", streaming_text)
    if "<think>" in cleaned.lower():
        idx = cleaned.lower().find("<think>")
        cleaned = cleaned[:idx]

    cleaned = _STATUS_TAG_RE.sub("", cleaned)
    cleaned = _STATUS_FENCE_RE.sub("", cleaned)
    for marker in ("<status>", "```status"):
        idx = cleaned.lower().find(marker)
        if idx != -1:
            cleaned = cleaned[:idx]
    return cleaned.strip()


def extract_clean_reply_and_status(
    raw_output: str,
    default_location: str = "酒馆内室",
    fallback_affinity: int = 65,
) -> Tuple[str, Optional[Dict[str, Any]]]:
    """剥离 <think> 与 <status> 块，返回 (纯净角色回复正文, 原生状态栏字典)。"""
    without_think = _THINK_RE.sub("", raw_output)
    status_dict: Optional[Dict[str, Any]] = None

    match = _STATUS_TAG_RE.search(without_think) or _STATUS_FENCE_RE.search(without_think)
    if match:
        raw_json = match.group(1)
        try:
            parsed = json.loads(raw_json)
            if isinstance(parsed, dict):
                affinity_val = parsed.get("affinity", fallback_affinity)
                try:
                    affinity_int = max(0, min(100, int(affinity_val)))
                except Exception:
                    affinity_int = fallback_affinity
                status_dict = {
                    "timeText": str(parsed.get("timeText") or "深夜 · 灯火微明"),
                    "location": str(parsed.get("location") or default_location),
                    "mood": str(parsed.get("mood") or "专注倾听"),
                    "affinity": affinity_int,
                    "innerThought": str(parsed.get("innerThought") or ""),
                }
        except Exception:
            status_dict = None

    clean_prose = _STATUS_TAG_RE.sub("", without_think)
    clean_prose = _STATUS_FENCE_RE.sub("", clean_prose).strip()
    return clean_prose, status_dict
