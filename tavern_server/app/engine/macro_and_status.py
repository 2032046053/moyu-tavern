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


_JS_REPL_RE = re.compile(r"\$(\d{1,2}|&|<[A-Za-z_]\w*>)")
_PATTERN_TAG_RE = re.compile(r"<([A-Za-z_\u4e00-\u9fff][\w\u4e00-\u9fff-]*)>")
_CLOSING_TAG_RE = re.compile(r"<\\?/([A-Za-z_\u4e00-\u9fff][\w\u4e00-\u9fff-]*)>")
_HTML_NOISE_BLOCK_RE = re.compile(r"<(style|script|svg)\b[^>]*>[\s\S]*?</\1\s*>", re.IGNORECASE)
_HTML_COMMENT_RE = re.compile(r"<!--[\s\S]*?-->")
_UNCLOSED_STYLE_RE = re.compile(
    r"<(style|script)\b[^>]*>[\s\S]*?(?=<(?:details|summary|now_plot|content|story|text|正文)\b|$)",
    re.IGNORECASE,
)
_HTML_WRAPPER_TAG_RE = re.compile(
    r"</?(?:div|span|section|article|header|footer|main|aside|nav|figure|figcaption|table|thead|tbody|tr|td|th|button|i|b|u|em|strong|small|label|hr|img|now_plot|plot|content|story|body_text|正文)\b[^>]*>",
    re.IGNORECASE,
)
_BR_TAG_RE = re.compile(r"<br\s*/?>", re.IGNORECASE)
_EMPTY_FENCE_RE = re.compile(r"(?:^|\n)[ \t]*```(?:html)?[ \t]*(?=\n|$)", re.IGNORECASE)
_MULTI_BLANK_LINE_RE = re.compile(r"\n{3,}")
_WEB_FRONTEND_TEMPLATE_RE = re.compile(
    r"<!doctype\s+html|<html\b|<head\b|<script\b|正文美化\.html|build-reading-external",
    re.IGNORECASE,
)


def _is_web_frontend_template(replace_string: str) -> bool:
    """判断 ST 正则替换串是否为依赖浏览器 iframe / JS 运行的整页网页美化模板。"""
    if not replace_string:
        return False
    if _WEB_FRONTEND_TEMPLATE_RE.search(replace_string):
        return True
    # 兼容被旧上限截断的 ``` 网页美化注释块（无 <details> 折叠意图但带长注释/样式）
    if len(replace_string) > 1500 and "```" in replace_string and "<!--" in replace_string and "<details" not in replace_string.lower():
        return True
    return False


def _extract_plain_from_match(match, trim_strings=()) -> str:
    """当跳过网页前端美化模板时，保留捕获到的纯净正文内容，避免正文被吞掉。"""
    groups = [g for g in match.groups() if isinstance(g, str) and g.strip()]
    if groups:
        text = "\n".join(groups)
    else:
        text = match.group(0)
    for t in trim_strings:
        if t:
            text = text.replace(t, "")
    return text


def strip_web_markup_for_display(text: str) -> str:
    """清理 ST 网页美化正则产出的 <style>/<script>/<svg> 与外壳 HTML 标签，保留 <details>/<summary> 折叠块与纯净正文。"""
    if not text or ("<" not in text and "```" not in text):
        return text
    cleaned = _HTML_COMMENT_RE.sub("", text)
    cleaned = _HTML_NOISE_BLOCK_RE.sub("", cleaned)
    if re.search(r"<(?:style|script)\b", cleaned, re.IGNORECASE):
        cleaned = _UNCLOSED_STYLE_RE.sub("", cleaned)
    cleaned = _BR_TAG_RE.sub("\n", cleaned)
    cleaned = _HTML_WRAPPER_TAG_RE.sub("", cleaned)
    cleaned = _EMPTY_FENCE_RE.sub("\n", cleaned)
    # 清理未配对的孤立 </details> 标签，避免页面尾部露出闭合标签
    open_cnt = len(re.findall(r"<details\b[^>]*>", cleaned, re.IGNORECASE))
    close_cnt = len(re.findall(r"</details\s*>", cleaned, re.IGNORECASE))
    if close_cnt > open_cnt:
        extra = close_cnt - open_cnt
        for _ in range(extra):
            idx = cleaned.lower().rfind("</details>")
            if idx != -1:
                cleaned = cleaned[:idx] + cleaned[idx + len("</details>"):]
    cleaned = _MULTI_BLANK_LINE_RE.sub("\n\n", cleaned)
    return cleaned.strip()


def extract_card_regex_scripts(raw_card_json: str) -> list:
    """提取角色卡 extensions.regex_scripts 中携带的正则脚本。"""
    if not raw_card_json:
        return []
    try:
        card = json.loads(raw_card_json)
    except (ValueError, TypeError):
        return []
    if not isinstance(card, dict):
        return []
    data = card.get("data") if isinstance(card.get("data"), dict) else card
    ext = data.get("extensions") if isinstance(data, dict) else None
    if not isinstance(ext, dict):
        return []
    scripts = ext.get("regex_scripts")
    return [s for s in scripts[:32] if isinstance(s, dict)] if isinstance(scripts, list) else []


def _compile_script(find: str):
    source = find.strip()
    flags, pattern = "", source
    if source.startswith("/"):
        body, sep, tail = source[1:].rpartition("/")
        if sep and body and not (set(tail) - set("gimsuyd")):
            pattern, flags = body, tail
    options = sum(flag for letter, flag in (("i", regex.I), ("m", regex.M), ("s", regex.S)) if letter in flags)
    try:
        return regex.compile(pattern, options), pattern, ("g" in flags or not source.startswith("/"))
    except regex.error:
        return None


def _expand_replacement(template: str, match, trim_strings=()) -> str:
    matched_text = match.group(0)
    for t in trim_strings:
        if t:
            matched_text = matched_text.replace(t, "")
    template = template.replace("{{match}}", matched_text)

    def sub(m: re.Match) -> str:
        key = m.group(1)
        if key == "&":
            return matched_text
        try:
            value = match.group(key[1:-1] if key.startswith("<") else int(key))
        except (IndexError, regex.error):
            return m.group(0)
        return value or ""

    return _JS_REPL_RE.sub(sub, template)


def apply_regex_scripts(text: str, scripts, *, placement: int = 2, for_prompt: bool = False,
                        streaming: bool = False, depth: Optional[int] = None,
                        char_name: str = "", user_name: str = "") -> str:
    """对文本应用预设或角色卡自带的 SillyTavern 正则脚本。

    - for_prompt=False：用于保存/展示回复，跳过 promptOnly 脚本；
    - for_prompt=True：用于发送给模型的历史，跳过 markdownOnly 脚本；
    - streaming=True：流式输出时同时隐藏尚未闭合的「<标签>」块，避免推理内容闪现。
    """
    if not text or not isinstance(scripts, list):
        return text
    for script in scripts:
        if not isinstance(script, dict) or script.get("disabled"):
            continue
        if placement not in (script.get("placement") or [2]):
            continue
        if for_prompt and script.get("markdownOnly"):
            continue
        if not for_prompt and script.get("promptOnly"):
            continue
        if depth is not None:
            low, high = script.get("minDepth"), script.get("maxDepth")
            if isinstance(low, int) and depth < low:
                continue
            if isinstance(high, int) and depth > high:
                continue
        find_raw = str(script.get("findRegex") or "")
        sub_mode = script.get("substituteRegex")
        if sub_mode in (1, 2) and (char_name or user_name):
            c_val = regex.escape(char_name) if sub_mode == 2 else char_name
            u_val = regex.escape(user_name) if sub_mode == 2 else user_name
            find_raw = re.sub(r"\{\{char\}\}", lambda _: c_val, find_raw, flags=re.IGNORECASE)
            find_raw = re.sub(r"\{\{user\}\}", lambda _: u_val, find_raw, flags=re.IGNORECASE)
        compiled = _compile_script(find_raw)
        if not compiled:
            continue
        pattern, source, is_global = compiled
        replacement = str(script.get("replaceString") or "")
        trim_strings = script.get("trimStrings") if isinstance(script.get("trimStrings"), list) else ()
        is_web_tpl = (not for_prompt) and _is_web_frontend_template(replacement)
        try:
            if is_web_tpl:
                # 网页 iframe / JS 正文美化脚本在原生端无法执行脚本渲染，直接保留捕获到的纯净正文
                text = pattern.sub(lambda m: _extract_plain_from_match(m, trim_strings), text,
                                   count=0 if is_global else 1, timeout=0.2)
            else:
                text = pattern.sub(lambda m: _expand_replacement(replacement, m, trim_strings), text,
                                   count=0 if is_global else 1, timeout=0.2)
        except TimeoutError:
            continue
        if streaming and text:
            # 1) 若正则针对 <tag>...</tag> 块，流式期间隐藏已出现但尚未闭合的 <tag> 尾部
            tags = _PATTERN_TAG_RE.findall(source)
            for tag in tags:
                open_m = None
                for m in re.finditer(rf"<{re.escape(tag)}(?:\s[^>]*)?>", text, re.IGNORECASE):
                    open_m = m
                if open_m is not None:
                    close_m = re.search(rf"</{re.escape(tag)}\s*>", text[open_m.end():], re.IGNORECASE)
                    if close_m is None:
                        text = text[:open_m.start()]
            # 2) 若正则用于删除开头的未带开标签思维链（如 ^[\s\S]*?<\/thinking>），在闭合标签出现前先隐藏
            if not tags and not replacement.strip():
                close_tags = _CLOSING_TAG_RE.findall(source)
                if close_tags and (source.startswith("^") or source.startswith("[\\s\\S]*?") or source.startswith(".*?")) and not any(
                    re.search(rf"</{re.escape(t)}\s*>", text, re.IGNORECASE) for t in close_tags
                ):
                    text = ""
    if not for_prompt:
        text = strip_web_markup_for_display(text)
    return text.strip()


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
