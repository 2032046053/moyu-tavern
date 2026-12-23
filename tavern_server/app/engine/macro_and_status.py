from datetime import datetime
import json
import hashlib
import random
import regex
import re
from typing import Any, Dict, Optional, Tuple

_THINK_RE = re.compile(r"<think>.*?</think>", re.DOTALL | re.IGNORECASE)
_STATUS_TAG_RE = re.compile(r"<status\b[^>]*>\s*(?:```(?:json)?\s*)?(\{[\s\S]*?\})\s*(?:```\s*)?</status\s*>", re.IGNORECASE)
_STATUS_FENCE_RE = re.compile(r"```status\s*(\{[\s\S]*?\})\s*```", re.IGNORECASE)
_STATUS_UNCLOSED_TAIL_RE = re.compile(r"<status\b[^>]*>\s*(?:```(?:json)?\s*)?(\{[\s\S]*?\})\s*(?:```\s*)?$", re.IGNORECASE)
_IMG_PROMPT_TAG_RE = re.compile(r"<img_prompt\b[^>]*>([\s\S]*?)</img_prompt\s*>", re.IGNORECASE)
_IMG_PROMPT_UNCLOSED_TAIL_RE = re.compile(r"<img_prompt\b[^>]*>([\s\S]*)$", re.IGNORECASE)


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
    r"<(status|think|thinking|img_prompt)>.*?</\1>|```status\s.*?```",
    re.DOTALL | re.IGNORECASE,
)


def card_prompt_filters(raw_card_json, extra_rules=()):
    """只接受用于发送提示词的删除规则，跳过使用替换模板的显示脚本。"""
    return split_card_prompt_scripts(raw_card_json, extra_rules)[0]


def split_card_prompt_scripts(raw_card_json, extra_rules=()):
    """仅将已编译为历史过滤器的卡片规则从通用正则管道中移除。"""
    scripts = extract_card_regex_scripts(raw_card_json)
    filters = []
    handled = set()
    rules = scripts + [
        {"findRegex": value, "promptOnly": True, "replaceString": "", "placement": [2]} for value in extra_rules]
    for index, rule in enumerate(rules):
        if rule.get("disabled") or rule.get("promptOnly") is not True:
            continue
        if rule.get("replaceString") != "" or rule.get("substituteRegex") in (1, 2):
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
            handled.add(index)
    return filters, [script for index, script in enumerate(scripts) if index not in handled]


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
_TEXTAREA_BLOCK_RE = re.compile(r"<textarea\b[^>]*>([\s\S]*?)</textarea\s*>", re.IGNORECASE)
_HTML_COMMENT_RE = re.compile(r"<!--[\s\S]*?-->")
_HTML_WRAPPER_TAG_RE = re.compile(
    r"</?(?:div|span|section|article|header|footer|main|aside|nav|figure|figcaption|table|thead|tbody|tr|td|th|button|textarea|i|b|u|em|strong|small|label|hr|img|p|now_plot|plot|content|story|body_text|main_text|正文)\b[^>]*>",
    re.IGNORECASE,
)
_ANY_HTML_TAG_RE = re.compile(r"</?[A-Za-z][A-Za-z0-9-]*\b[^>]*>")
_BR_TAG_RE = re.compile(r"<br\s*/?>", re.IGNORECASE)
_EMPTY_FENCE_RE = re.compile(r"(?:^|\n)[ \t]*```(?:html|css|js|javascript)?[ \t]*(?=\n|$)", re.IGNORECASE)
_MULTI_BLANK_LINE_RE = re.compile(r"\n{3,}")
_DETAILS_OPEN_RE = re.compile(r"<details\b[^>]*>", re.IGNORECASE)
_DETAILS_CLOSE_RE = re.compile(r"</details\s*>", re.IGNORECASE)
_SUMMARY_BLOCK_RE = re.compile(r"<summary\b[^>]*>([\s\S]*?)</summary\s*>", re.IGNORECASE)
_WEB_FRONTEND_TEMPLATE_RE = re.compile(
    r"<!doctype\s+html|<html\b|<head\b|<script\b|正文美化\.html|build-reading-external",
    re.IGNORECASE,
)
_FOLD_HINT_RE = re.compile(
    r"stthink|think|thinking|thought|draft|cot|reason|analysis|review|check|summary|memory|memo|思维|思考|推理|草稿|审查|摘要|总结|记忆|小剧场|状态栏",
    re.IGNORECASE,
)
_PROSE_WRAPPER_TAGS = {
    "now_plot", "plot", "content", "story", "body_text", "main_text", "text", "response", "reply", "正文",
    "output", "narrative", "scene", "chapter", "prose", "story_text", "正文内容", "剧情", "小说",
    "div", "section", "article", "main", "p", "span",
}
_STREAM_COT_HIDE_RE = re.compile(
    r"<(thinking|thought|cot|analysis|reasoning|draft|scratchpad)\b[^>]*>",
    re.IGNORECASE,
)
_PURE_TAG_RE = re.compile(r"^\s*</?[A-Za-z_\u4e00-\u9fff][\w\u4e00-\u9fff-]*\b[^>]*>\s*$")
_PLACEHOLDER_REF_RE = re.compile(r"\{\{match\}\}|\$(?:\d{1,2}|&|<[A-Za-z_]\w*>)")


def _clean_template_noise(tpl: str) -> str:
    """在单条正则替换模板内部剥离 <style>/<script>/<svg> 与 HTML 注释（含旧截断残留），绝不跨界影响外部正文。"""
    if not tpl:
        return ""
    s = _HTML_COMMENT_RE.sub("", tpl)
    s = _HTML_NOISE_BLOCK_RE.sub("", s)
    # 若模板内部仍有未闭合的 <style>/<script>/<svg>，仅截断到下一个 <details 或模板末尾
    while True:
        m = re.search(r"<(?:style|script|svg)\b[^>]*>", s, re.IGNORECASE)
        if not m:
            break
        next_det = _DETAILS_OPEN_RE.search(s, m.end())
        if next_det:
            s = s[:m.start()] + s[next_det.start():]
        else:
            s = s[:m.start()]
            break
    # 清理模板内部被截断的未闭合 HTML 注释
    cm = s.find("<!--")
    if cm != -1:
        next_det = _DETAILS_OPEN_RE.search(s, cm)
        s = s[:cm] + (s[next_det.start():] if next_det else "")
    s = _EMPTY_FENCE_RE.sub("\n", s)
    return s


def _is_web_frontend_template(replace_string: str) -> bool:
    """判断不含 <details> 的 ST 正则替换串是否为依赖浏览器 iframe / JS 运行的整页网页美化模板。"""
    if not replace_string:
        return False
    if _WEB_FRONTEND_TEMPLATE_RE.search(replace_string):
        return True
    if len(replace_string) > 1500 and "```" in replace_string and "<!--" in replace_string:
        return True
    return False


def _is_fold_intent(script_name: str, source: str, replacement: str) -> bool:
    """判断一条正则的语义是否为折叠思维链/草稿/摘要，防止被展开成裸文本。"""
    tags = _PATTERN_TAG_RE.findall(source)
    if tags and all(t.lower() in _PROSE_WRAPPER_TAGS for t in tags):
        return False
    if any(_FOLD_HINT_RE.search(t) for t in tags):
        return True
    if _FOLD_HINT_RE.search(script_name or ""):
        return True
    if "stthink" in (replacement or "").lower():
        return True
    return False


def _default_fold_title(script_name: str, source: str) -> str:
    name = (script_name or "").strip()
    if name:
        return name[:24]
    low = (source or "").lower()
    if "summary" in low or "摘要" in low or "总结" in low:
        return "摘要"
    if "memory" in low or "记忆" in low:
        return "记忆"
    return "思维链"


def _extract_plain_from_match(match, trim_strings=(), template: str = "") -> str:
    """从正则匹配中安全提取纯净内容（优先按模板引用的捕获组，避免嵌套捕获组重复拼接）。"""
    selected: list[str] = []
    # 1. 若模板明确引用了数字捕获组（$1/$2...），优先提取对应组
    if template:
        refs = []
        for m in re.finditer(r"\$(\d{1,2})", template):
            idx = int(m.group(1))
            if idx > 0 and idx not in refs:
                refs.append(idx)
        for idx in refs:
            try:
                val = match.group(idx)
            except (IndexError, regex.error):
                continue
            if isinstance(val, str) and val.strip() and not _PURE_TAG_RE.match(val):
                selected.append(val)
    # 2. 否则使用非纯标签的捕获组
    if not selected:
        for g in match.groups():
            if isinstance(g, str) and g.strip() and not _PURE_TAG_RE.match(g):
                selected.append(g)
    # 去除被更长捕获组完全包含的嵌套子组，避免正文重复
    if len(selected) > 1:
        deduped: list[str] = []
        for item in selected:
            if any(other != item and item in other for other in selected):
                continue
            if item not in deduped:
                deduped.append(item)
        selected = deduped or selected[:1]
    text = "\n".join(selected) if selected else match.group(0)
    for t in trim_strings:
        if t:
            text = text.replace(t, "")
    text = _HTML_WRAPPER_TAG_RE.sub("", text)
    return text.strip()


def _render_details_replacement(replacement: str, match, trim_strings, fallback_title: str) -> str:
    """将含 <details> 的 ST 折叠美化正则（含 <textarea aria-hidden> 隐藏源、CSS/JS/SVG）归一化为严格单层原生折叠块。"""
    cleaned_tpl = _clean_template_noise(replacement)
    open_m = _DETAILS_OPEN_RE.search(cleaned_tpl)
    if not open_m:
        body = _extract_plain_from_match(match, trim_strings, replacement)
        return f"\n<details><summary>{fallback_title}</summary>\n{body}\n</details>\n" if body else ""

    prefix_tpl = cleaned_tpl[:open_m.start()]
    rest = cleaned_tpl[open_m.end():]
    close_m = _DETAILS_CLOSE_RE.search(rest)
    inner_tpl = rest[:close_m.start()] if close_m else rest
    suffix_tpl = rest[close_m.end():] if close_m else ""

    # 关键：ST 模板（如 stthink）常把 $1 藏在 </details> 外的 <textarea aria-hidden="true">$1</textarea> 给 JS 读取；
    # 必须从 prefix/suffix 中提取其内容模板并剥离外部 <textarea>，避免把思考全文裸露到折叠块外面！
    hidden_source_tpls = [
        m.group(1) for m in _TEXTAREA_BLOCK_RE.finditer(prefix_tpl + "\n" + suffix_tpl) if m.group(1).strip()
    ]
    prefix_tpl = _TEXTAREA_BLOCK_RE.sub("", prefix_tpl)
    suffix_tpl = _TEXTAREA_BLOCK_RE.sub("", suffix_tpl)

    title = fallback_title
    sum_m = _SUMMARY_BLOCK_RE.search(inner_tpl)
    if sum_m:
        raw_title = _expand_replacement(sum_m.group(1), match, trim_strings)
        plain_title = re.sub(r"\s+", " ", _ANY_HTML_TAG_RE.sub(" ", raw_title)).strip()
        if plain_title:
            title = plain_title[:32]
        inner_tpl = inner_tpl[:sum_m.start()] + inner_tpl[sum_m.end():]

    inner_tpl = _TEXTAREA_BLOCK_RE.sub(lambda m: m.group(1), inner_tpl)
    if _PLACEHOLDER_REF_RE.search(inner_tpl):
        body_raw = _expand_replacement(inner_tpl, match, trim_strings)
    elif hidden_source_tpls and any(_PLACEHOLDER_REF_RE.search(t) for t in hidden_source_tpls):
        body_raw = "\n".join(_expand_replacement(t, match, trim_strings) for t in hidden_source_tpls)
    else:
        body_raw = _extract_plain_from_match(match, trim_strings, replacement)

    # 若原文捕获本身自带外层 <details>/<summary>，剥掉内层标签避免产生嵌套 <details><details>
    body_clean = _SUMMARY_BLOCK_RE.sub("", body_raw)
    body_clean = _DETAILS_OPEN_RE.sub("", body_clean)
    body_clean = _DETAILS_CLOSE_RE.sub("", body_clean)
    body_clean = _BR_TAG_RE.sub("\n", body_clean)
    body_clean = _HTML_WRAPPER_TAG_RE.sub("", body_clean).strip()
    if not body_clean:
        body_clean = _extract_plain_from_match(match, trim_strings, replacement)

    def _clean_side(side_tpl: str) -> str:
        # 仅保留不含大段原文占位符的轻量旁白，若 side_tpl 含 $1/{{match}} 说明原本是隐藏数据副本，直接丢弃防泄漏
        if not side_tpl.strip() or _PLACEHOLDER_REF_RE.search(side_tpl):
            return ""
        out = _BR_TAG_RE.sub("\n", _expand_replacement(side_tpl, match, trim_strings))
        out = _DETAILS_OPEN_RE.sub("", out)
        out = _DETAILS_CLOSE_RE.sub("", out)
        out = _HTML_WRAPPER_TAG_RE.sub("", out)
        return out.strip()

    prefix_out = _clean_side(prefix_tpl)
    suffix_out = _clean_side(suffix_tpl)

    parts = []
    if prefix_out:
        parts.append(prefix_out)
    if body_clean:
        parts.append(f"<details><summary>{title}</summary>\n{body_clean}\n</details>")
    if suffix_out:
        parts.append(suffix_out)
    return "\n" + "\n".join(parts) + "\n" if parts else ""


def _flatten_nested_details(text: str) -> str:
    """将意外产生的嵌套 <details> 拍平为严格单层 <details><summary>...</summary>...</details>，防止前端非贪婪正则错位配对。"""
    if not text or "<details" not in text.lower():
        return text
    token_re = re.compile(r"(<details\b[^>]*>|</details\s*>)", re.IGNORECASE)
    out: list[str] = []
    depth = 0
    cursor = 0
    block_start = -1
    for m in token_re.finditer(text):
        is_open = m.group(1).lower().startswith("<details")
        if is_open:
            if depth == 0:
                out.append(text[cursor:m.start()])
                block_start = m.end()
            depth += 1
        else:
            if depth > 0:
                depth -= 1
                if depth == 0:
                    raw_inner = text[block_start:m.start()]
                    # 从最外层/内层 summary 中提取最后一个有效标题（优先非空具体标题）
                    titles = [
                        re.sub(r"\s+", " ", _ANY_HTML_TAG_RE.sub(" ", sm.group(1))).strip()
                        for sm in _SUMMARY_BLOCK_RE.finditer(raw_inner)
                    ]
                    titles = [t for t in titles if t]
                    title = titles[-1][:32] if titles else "折叠内容"
                    body = _SUMMARY_BLOCK_RE.sub("", raw_inner)
                    body = _DETAILS_OPEN_RE.sub("", body)
                    body = _DETAILS_CLOSE_RE.sub("", body).strip()
                    if body:
                        out.append(f"<details><summary>{title}</summary>\n{body}\n</details>")
                    cursor = m.end()
    if depth > 0 and block_start != -1:
        # 存在未闭合的 <details>，将其内层标签拍平并自动补闭合
        raw_inner = text[block_start:]
        titles = [
            re.sub(r"\s+", " ", _ANY_HTML_TAG_RE.sub(" ", sm.group(1))).strip()
            for sm in _SUMMARY_BLOCK_RE.finditer(raw_inner)
        ]
        titles = [t for t in titles if t]
        title = titles[-1][:32] if titles else "折叠内容"
        body = _SUMMARY_BLOCK_RE.sub("", raw_inner)
        body = _DETAILS_OPEN_RE.sub("", body)
        body = _DETAILS_CLOSE_RE.sub("", body).strip()
        if body:
            out.append(f"<details><summary>{title}</summary>\n{body}\n</details>")
    else:
        out.append(text[cursor:])
    return "".join(out)


def strip_web_markup_for_display(text: str) -> str:
    """清理已闭合的网页样式/脚本块、隐藏 textarea、注释与外壳 HTML 标签，保持单层 <details> 折叠块，绝不跨界吞正文。"""
    if not text or ("<" not in text and "```" not in text):
        return text
    cleaned = _HTML_COMMENT_RE.sub("", text)
    cleaned = _HTML_NOISE_BLOCK_RE.sub("", cleaned)
    # 移除带有 aria-hidden / stthink-source 等网页脚本数据源的隐藏 textarea
    cleaned = re.sub(
        r'<textarea\b[^>]*(?:aria-hidden\s*=\s*["\']true["\']|stthink-source|display\s*:\s*none)[^>]*>[\s\S]*?</textarea\s*>',
        "",
        cleaned,
        flags=re.IGNORECASE,
    )
    cleaned = _BR_TAG_RE.sub("\n", cleaned)
    cleaned = _HTML_WRAPPER_TAG_RE.sub("", cleaned)
    cleaned = _EMPTY_FENCE_RE.sub("\n", cleaned)
    cleaned = _flatten_nested_details(cleaned)
    # 清理未配对的孤立 </details> 标签，避免页面尾部露出闭合标签
    open_cnt = len(_DETAILS_OPEN_RE.findall(cleaned))
    close_cnt = len(_DETAILS_CLOSE_RE.findall(cleaned))
    if close_cnt > open_cnt:
        for _ in range(close_cnt - open_cnt):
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
    protected_blocks: Dict[str, str] = {}

    def _protect_block(rendered: str) -> str:
        """将已渲染好的标准折叠块隔离进占位符，防止后续正则脚本二次误匹配造成 <details> 嵌套。"""
        if not rendered or "<details" not in rendered.lower():
            return rendered
        token = f"\x00MOYU_DETAILS_{len(protected_blocks)}\x00"
        protected_blocks[token] = rendered
        return token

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
        script_name = str(script.get("scriptName") or "")
        replacement = str(script.get("replaceString") or "")
        trim_strings = script.get("trimStrings") if isinstance(script.get("trimStrings"), list) else ()
        sub_count = 0 if is_global else 1
        should_hide_unclosed = False

        try:
            if for_prompt:
                text = pattern.sub(lambda m: _expand_replacement(replacement, m, trim_strings), text,
                                   count=sub_count, timeout=1.5)
            elif not replacement.strip():
                # 类型 1：纯删除规则
                should_hide_unclosed = True
                text = pattern.sub("", text, count=sub_count, timeout=1.5)
            elif _DETAILS_OPEN_RE.search(replacement):
                # 类型 2：折叠卡片规则（优先于网页模板判定，生成后立刻隔离保护防后续正则二次嵌套）
                should_hide_unclosed = True
                fallback_title = _default_fold_title(script_name, source)
                text = pattern.sub(
                    lambda m: _protect_block(
                        _render_details_replacement(replacement, m, trim_strings, fallback_title)
                    ),
                    text, count=sub_count, timeout=1.5,
                )
            elif _is_web_frontend_template(replacement):
                # 类型 3：整页 iframe / JS 美化模板（如 正文美化.html）
                if _is_fold_intent(script_name, source, replacement):
                    should_hide_unclosed = True
                    fallback_title = _default_fold_title(script_name, source)
                    text = pattern.sub(
                        lambda m: _protect_block(
                            f"\n<details><summary>{fallback_title}</summary>\n"
                            f"{_extract_plain_from_match(m, trim_strings, replacement)}\n</details>\n"
                            if _extract_plain_from_match(m, trim_strings, replacement) else ""
                        ),
                        text, count=sub_count, timeout=1.5,
                    )
                else:
                    text = pattern.sub(
                        lambda m: _extract_plain_from_match(m, trim_strings, replacement),
                        text, count=sub_count, timeout=1.5,
                    )
            elif re.search(r"<(?:style|script|svg|div|span|section|table|textarea)\b|<!--", replacement, re.IGNORECASE):
                # 类型 4：纯 HTML + CSS 小组件（先在模板内部剥离样式，绝不跨界吞正文）
                clean_tpl = _BR_TAG_RE.sub("\n", _clean_template_noise(replacement))
                clean_tpl = _HTML_WRAPPER_TAG_RE.sub("", clean_tpl).strip()
                if not clean_tpl and len(replacement) > 120:
                    # 模板因历史旧长度上限被截断导致清空：自动按语义兜底（思考折叠 / 正文保留）
                    if _is_fold_intent(script_name, source, replacement):
                        should_hide_unclosed = True
                        fallback_title = _default_fold_title(script_name, source)
                        text = pattern.sub(
                            lambda m: _protect_block(
                                f"\n<details><summary>{fallback_title}</summary>\n"
                                f"{_extract_plain_from_match(m, trim_strings, replacement)}\n</details>\n"
                                if _extract_plain_from_match(m, trim_strings, replacement) else ""
                            ),
                            text, count=sub_count, timeout=1.5,
                        )
                    else:
                        text = pattern.sub(
                            lambda m: _extract_plain_from_match(m, trim_strings, replacement),
                            text, count=sub_count, timeout=1.5,
                        )
                else:
                    text = pattern.sub(
                        lambda m: _expand_replacement(clean_tpl, m, trim_strings),
                        text, count=sub_count, timeout=1.5,
                    )
            else:
                # 类型 5：普通纯文本 / Markdown 正则替换
                text = pattern.sub(
                    lambda m: _expand_replacement(replacement, m, trim_strings),
                    text, count=sub_count, timeout=1.5,
                )
        except TimeoutError:
            continue

        if streaming and text and should_hide_unclosed:
            # 1) 仅对删除规则或明确的 CoT/折叠语义标签隐藏尚未闭合的 <tag> 尾部（绝不阻塞普通正文包裹标签）
            is_delete_rule = not replacement.strip()
            tags = [
                t for t in _PATTERN_TAG_RE.findall(source)
                if t.lower() not in _PROSE_WRAPPER_TAGS
                and (is_delete_rule or _FOLD_HINT_RE.search(t) or _FOLD_HINT_RE.search(script_name))
            ]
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
                close_tags = [t for t in _CLOSING_TAG_RE.findall(source) if t.lower() not in _PROSE_WRAPPER_TAGS]
                if close_tags and (source.startswith("^") or source.startswith("[\\s\\S]*?") or source.startswith(".*?")) and not any(
                    re.search(rf"</{re.escape(t)}\s*>", text, re.IGNORECASE) for t in close_tags
                ):
                    text = ""

    for token, block in protected_blocks.items():
        text = text.replace(token, block)
    if not for_prompt:
        text = strip_web_markup_for_display(text)
    return text.strip()


def strip_partial_blocks_for_display(streaming_text: str) -> str:
    """在流式吐字阶段隐藏未闭合或已闭合的 <think>/<status> 及未闭合的 CoT 思考标签尾部，让前端只展示纯净正文。"""
    cleaned = _THINK_RE.sub("", streaming_text)
    if "<think>" in cleaned.lower():
        idx = cleaned.lower().find("<think>")
        cleaned = cleaned[:idx]

    # 对常见 CoT 标签，仅隐藏「尚未闭合」的尾部（已闭合的保留给后续正则折叠或前端折叠卡片处理）
    for m in _STREAM_COT_HIDE_RE.finditer(cleaned):
        tag_name = m.group(1)
        if not re.search(rf"</{re.escape(tag_name)}\s*>", cleaned[m.end():], re.IGNORECASE):
            cleaned = cleaned[:m.start()]
            break

    cleaned = _STATUS_TAG_RE.sub("", cleaned)
    cleaned = _STATUS_FENCE_RE.sub("", cleaned)
    cleaned = _IMG_PROMPT_TAG_RE.sub("", cleaned)
    for marker in ("<status>", "```status", "<img_prompt>"):
        idx = cleaned.lower().find(marker)
        if idx != -1:
            cleaned = cleaned[:idx]
    return cleaned.strip()


def extract_inline_image_prompt(raw_output: str) -> Tuple[str, str]:
    """从主模型回复中剥离并提取隐藏的 <img_prompt>...</img_prompt> 生图提示词。"""
    text = raw_output or ""
    if "<img_prompt" not in text.lower():
        return text, ""
    matches = list(_IMG_PROMPT_TAG_RE.finditer(text))
    extracted = ""
    if matches:
        extracted = matches[-1].group(1).strip()
        cleaned = _IMG_PROMPT_TAG_RE.sub("", text)
    else:
        tail = _IMG_PROMPT_UNCLOSED_TAIL_RE.search(text)
        if tail:
            extracted = tail.group(1).strip()
            cleaned = _IMG_PROMPT_UNCLOSED_TAIL_RE.sub("", text)
        else:
            cleaned = text
    extracted = re.sub(r"\s+", " ", extracted).strip()[:1600]
    return cleaned.strip(), extracted


def _parse_status_json_tolerant(
    raw_json: str,
    default_location: str,
    fallback_affinity: int,
) -> Optional[Dict[str, Any]]:
    """容错解析 <status> 内部 JSON：支持标准 JSON、尾逗号清理与字段级正则兜底。"""
    parsed: Optional[Dict[str, Any]] = None
    cleaned = re.sub(r",\s*}", "}", (raw_json or "").strip())
    for candidate in (raw_json, cleaned):
        try:
            obj = json.loads(candidate)
            if isinstance(obj, dict):
                parsed = obj
                break
        except Exception:
            continue

    if parsed is None:
        # 字段级容错提取（防止 innerThought 内出现未转义引号导致整块解析失败）
        def _field(name: str) -> str:
            m = re.search(rf'"{name}"\s*:\s*"((?:[^"\\]|\\.)*)"', cleaned)
            return m.group(1).replace('\\"', '"').replace("\\n", "\n") if m else ""

        aff_m = re.search(r'"affinity"\s*:\s*(-?\d+)', cleaned)
        t_val, l_val, m_val, i_val = (
            _field("timeText"),
            _field("location"),
            _field("mood"),
            _field("innerThought"),
        )
        if not any((t_val, l_val, m_val, i_val, aff_m)):
            return None
        parsed = {
            "timeText": t_val,
            "location": l_val,
            "mood": m_val,
            "affinity": int(aff_m.group(1)) if aff_m else fallback_affinity,
            "innerThought": i_val,
        }

    affinity_val = parsed.get("affinity", fallback_affinity)
    try:
        affinity_int = max(0, min(100, int(affinity_val)))
    except Exception:
        affinity_int = fallback_affinity
    return {
        "timeText": str(parsed.get("timeText") or "深夜 · 灯火微明"),
        "location": str(parsed.get("location") or default_location),
        "mood": str(parsed.get("mood") or "专注倾听"),
        "affinity": affinity_int,
        "innerThought": str(parsed.get("innerThought") or ""),
    }


def extract_clean_reply_and_status(
    raw_output: str,
    default_location: str = "酒馆内室",
    fallback_affinity: int = 65,
) -> Tuple[str, Optional[Dict[str, Any]]]:
    """剥离 <think> 与 <status> 块，倒序优先提取最后一个合法原生状态栏字典（避免被草稿内的示例标签干扰）。"""
    without_think = _THINK_RE.sub("", raw_output)
    status_dict: Optional[Dict[str, Any]] = None

    candidates = (
        list(_STATUS_TAG_RE.finditer(without_think))
        + list(_STATUS_FENCE_RE.finditer(without_think))
        + list(_STATUS_UNCLOSED_TAIL_RE.finditer(without_think))
    )
    candidates.sort(key=lambda m: m.start(), reverse=True)
    for match in candidates:
        parsed = _parse_status_json_tolerant(
            match.group(1),
            default_location=default_location,
            fallback_affinity=fallback_affinity,
        )
        if parsed is not None:
            status_dict = parsed
            break

    clean_prose = _STATUS_TAG_RE.sub("", without_think)
    clean_prose = _STATUS_FENCE_RE.sub("", clean_prose)
    clean_prose = _STATUS_UNCLOSED_TAIL_RE.sub("", clean_prose).strip()
    return clean_prose, status_dict
