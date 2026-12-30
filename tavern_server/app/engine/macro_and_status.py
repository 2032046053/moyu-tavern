from datetime import datetime
import html as _html
import json
import hashlib
import random
import regex
import re
from typing import Any, Dict, List, Optional, Tuple

from .ny_bagu_engine import (
    SeededShuffleBagPicker,
    apply_candidate_pool_script,
    looks_like_candidate_pool_replacement,
)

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
    text = _ST_COMMENT_RE.sub("", text or "")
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

    # 先展开固定/实时宏，再求值 ST 变量宏（支持 {{setvar::k::{{char}}...}}{{getvar::k}} 同段嵌套），
    # 最后若 getvar 展开值内含宏再补一轮展开。
    expanded = _MACRO_RE.sub(replace, text)
    expanded = expand_st_macros(expanded, variables)
    if "{{" in expanded or "<BOT>" in expanded or "<USER>" in expanded:
        expanded = _MACRO_RE.sub(replace, expanded)
    return expanded


_HISTORY_STATUS_RE = re.compile(
    r"<status\b[^>]*>[\s\S]*?</status\s*>|```status\s[\s\S]*?```|"
    r"<(dice|dice_calculation|dice_roll|roll|roll_result|calculation|calc|judge|judgment|verdict|skill_check|combat_calc|检定|判定|骰子|骰子计算|骰子检定)\b[^>]*>[\s\S]*?</\1\s*>",
    re.IGNORECASE,
)
_HISTORY_COT_BLOCK_RE = re.compile(
    r"<(think|thinking|thought|thoughts|thinking_process|thought_process|chain_of_thought|reasoning|cot|tucao|konatan_planning~?|plan|planning|scratchpad|draft|reflection|self_check|review|audit|analysis|inner_monologue|img_prompt|story_state|moyu_choices|思考|思考过程|思维链|推理|推演|规划|草稿|反思|自检|审查|吐槽|心声|内心思考)\b[^>]*>[\s\S]*?</\1\s*>",
    re.IGNORECASE,
)
_HISTORY_UNCLOSED_COT_RE = re.compile(
    r"<(?:think|thinking|thought|thoughts|thinking_process|thought_process|chain_of_thought|reasoning|cot|konatan_planning~?|scratchpad|思考|思考过程|思维链|推理)\b[^>]*>[\s\S]*$",
    re.IGNORECASE,
)
_HISTORY_STRAY_COT_CLOSE_RE = re.compile(
    r"</(?:think|thinking|thought|thoughts|thinking_process|thought_process|chain_of_thought|reasoning|cot|konatan_planning~?|scratchpad|思考|思考过程|思维链|推理)\s*>",
    re.IGNORECASE,
)
_HISTORY_DETAILS_BLOCK_RE = re.compile(
    r"<details\b[^>]*>([\s\S]*?)</details\s*>",
    re.IGNORECASE,
)
_HISTORY_COT_DETAILS_HINT_RE = re.compile(
    r"stthink|think|thinking|thought|draft|cot|reason|analysis|review|check|planning|konatan|tucao|advice|options?|choices?|思维|思考|推理|草稿|审查|规划|吐槽|自检|选项|行动建议",
    re.IGNORECASE,
)
_MOYU_CHOICES_BLOCK_RE = re.compile(
    r"<moyu_choices\b[^>]*>[\s\S]*?</moyu_choices\s*>",
    re.IGNORECASE,
)
_DISPLAY_HTML_TEMPLATE_RE = re.compile(
    r"<(?:style|script|svg|div|section|article|table|textarea|details|summary|button|iframe|!doctype|html|head)\b|triggerSlash|sendMessageAsUser|#send_textarea|```html",
    re.IGNORECASE,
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


def _strip_cot_details_for_history(content: str) -> str:
    """从发给模型的历史 assistant 消息中剥离思维链/吐槽/规划/选项类 <details> 折叠块，
    杜绝每轮几千字的 CoT 自检规划重复灌回上下文导致模型陷入复读与剧情停滞。
    """
    if not content or "<details" not in content.lower():
        return content

    def _replace_details(match: re.Match) -> str:
        inner = match.group(1) or ""
        sum_m = _SUMMARY_BLOCK_RE.search(inner)
        summary_text = (sum_m.group(1) if sum_m else "")[:120]
        if (
            _HISTORY_COT_DETAILS_HINT_RE.search(summary_text)
            or _HISTORY_COT_BLOCK_RE.search(inner)
            or len(inner) >= 600
            and _HISTORY_COT_DETAILS_HINT_RE.search(inner[:400])
        ):
            return ""
        return match.group(0)

    cleaned = _HISTORY_DETAILS_BLOCK_RE.sub(_replace_details, content)
    return _MULTI_BLANK_LINE_RE.sub("\n\n", cleaned).strip()


_LORE_SCAN_TECH_BLOCK_RE = re.compile(
    r"<(status|statusblock|status_block|updatevariable|update_variable|variables|mvu|mvu_state|arcadia_state|"
    r"story_state|moyu_choices|summary|img_prompt|style|script|svg|details|"
    r"dice|dice_calculation|dice_roll|roll|roll_result|calculation|calc|judge|judgment|verdict|skill_check|combat_calc|"
    r"检定|判定|骰子|骰子计算|骰子检定)\b[^>]*>[\s\S]*?</\1\s*>",
    re.IGNORECASE,
)
_LORE_SCAN_UNCLOSED_TECH_RE = re.compile(
    r"<(?:status|statusblock|status_block|updatevariable|update_variable|variables|mvu|mvu_state|arcadia_state|"
    r"story_state|moyu_choices|img_prompt)\b[^>]*>[\s\S]*$",
    re.IGNORECASE,
)
_LORE_SCAN_CODE_FENCE_RE = re.compile(
    r"```(?:status|json|yaml|yml|html|xml|css|js|javascript|mvu|arcadia)\b[\s\S]*?```",
    re.IGNORECASE,
)
_LORE_SCAN_HTML_TABLE_PANEL_RE = re.compile(
    r"<(table|div|section|aside)\b[^>]*(?:class|id|style)\s*=\s*[\"'][^\"']*(?:status|panel|hud|card|stat|sheet|bar|mvu|arcadia)[^\"']*[\"'][^>]*>[\s\S]*?</\1\s*>",
    re.IGNORECASE,
)


def strip_non_prose_for_lore_scan(content: str) -> str:
    """专供世界书动态关键词扫描使用的纯正文提取器（绝不影响发给模型的对话历史）：
    剥离最近消息中仍保留的 <status>、状态栏块、MVU/变量更新指令、<details> 折叠面板、
    HTML 注释/样式/脚本、JSON/YAML/HTML 状态代码块与 CoT 思维链，
    彻底防止隐藏状态栏或技术标签里的旧名词把整本世界书误唤醒。
    """
    text = str(content or "")
    if not text.strip():
        return ""
    text = _HISTORY_COT_BLOCK_RE.sub("", text)
    text = _HISTORY_UNCLOSED_COT_RE.sub("", text)
    text = _HISTORY_STRAY_COT_CLOSE_RE.sub("", text)
    # 先移除嵌套的折叠块/状态块/变量更新块/样式脚本块（最多 3 轮处理嵌套标签）
    for _ in range(3):
        next_text = _LORE_SCAN_TECH_BLOCK_RE.sub("", text)
        if next_text == text:
            break
        text = next_text
    text = _LORE_SCAN_UNCLOSED_TECH_RE.sub("", text)
    text = _LORE_SCAN_CODE_FENCE_RE.sub("", text)
    text = _LORE_SCAN_HTML_TABLE_PANEL_RE.sub("", text)
    text = _HTML_COMMENT_RE.sub("", text)
    text = _HISTORY_STATUS_RE.sub("", text)
    return _MULTI_BLANK_LINE_RE.sub("\n\n", text).strip()


def build_lore_scan_history(history: List[Dict[str, Any]]) -> List[Dict[str, str]]:
    """按条构造与 history 索引严格对齐的纯正文扫描历史副本，供世界书按 scanDepth 精准扫描。"""
    out: List[Dict[str, str]] = []
    for item in history or ():
        if not isinstance(item, dict):
            continue
        role = str(item.get("role") or "user")
        raw = str(item.get("content") or "")
        prose = strip_non_prose_for_lore_scan(raw) if role == "assistant" else _HTML_COMMENT_RE.sub("", raw).strip()
        out.append({"role": role, "content": prose})
    return out


def clean_prompt_history(history, keep_recent=4, filters=()):
    """清理发往模型的历史对话副本（绝不改动数据库展示原文）：
    - 所有 assistant 历史消息均始终剥离 <think>/<thinking>/<tucao>/<konatan_planning~>/<moyu_choices>/<story_state>
      以及思维链/规划/吐槽类 <details> 折叠块，防止陈旧 CoT 占满上下文引发复读与剧情停滞；
    - 仅较早于 keep_recent 窗口的旧消息才剥离轻量 <status> 状态块。
    """
    cleaned = []
    cutoff = len(history) - keep_recent
    for index, item in enumerate(history):
        content = item.get("content", "").strip()
        if item["role"] == "assistant":
            if "<details" in content.lower():
                content = _strip_cot_details_for_history(content)
            content = _HISTORY_COT_BLOCK_RE.sub("", content).strip()
            # 同时清除因截断/中断遗留的未闭合思维链尾部及孤立闭合标签，防止旧轮半截思考灌回下轮上下文
            content = _HISTORY_UNCLOSED_COT_RE.sub("", content).strip()
            content = _HISTORY_STRAY_COT_CLOSE_RE.sub("", content).strip()
            if index < cutoff:
                content = _HISTORY_STATUS_RE.sub("", content).strip()
            content = _MULTI_BLANK_LINE_RE.sub("\n\n", content).strip()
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
    r"</?(?:div|span|section|article|header|footer|main|aside|nav|figure|figcaption|table|thead|tbody|tfoot|tr|td|th|colgroup|col|caption|button|textarea|center|font|picture|source|marquee|i|b|u|em|strong|small|label|hr|p|now_plot|plot|content|story|body_text|main_text|正文)\b[^>]*>",
    re.IGNORECASE,
)
_HTML_IMG_TAG_RE = re.compile(r"<img(?=\s|/|>)[\s\S]*?>", re.IGNORECASE)
_HTML_BG_IMAGE_TAG_RE = re.compile(
    r"<(?:div|span|td|section|figure)\b[^>]*\bstyle\s*=\s*([\"'])([^\"']*background(?:-image)?\s*:[^\"']*url\([^)]+\)[^\"']*)\1[^>]*>",
    re.IGNORECASE,
)
_CSS_URL_RE = re.compile(r"url\(\s*[\"']?([^\"')\s]+)[\"']?\s*\)", re.IGNORECASE)
_IMG_ATTR_RE = re.compile(
    r"""\b(src|data-src|data-original|data-lazy-src|srcset|alt)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>`]+))""",
    re.IGNORECASE,
)
_SAFE_DATA_IMG_RE = re.compile(
    r"^data:image/(?:png|jpeg|jpg|webp|gif|avif|bmp);base64,[A-Za-z0-9+/=\s]+$",
    re.IGNORECASE,
)
_STATUS_BLOCK_CONTAINER_RE = re.compile(
    r"<(statusblock|status_block)(?:\s[^>]*)?>([\s\S]*?)</\1\s*>",
    re.IGNORECASE,
)
_STATUS_BLOCK_TAG_ONLY_RE = re.compile(r"</?(?:statusblock|status_block)(?:\s[^>]*)?>", re.IGNORECASE)


def _sanitize_inline_image_url(raw_url: str) -> str:
    """仅放行安全的站内/公网图片 URL 与非 SVG base64 data URI，并反转义 HTML 实体（如 Discord CDN 中的 &amp;）。"""
    u = _html.unescape((raw_url or "").strip())
    if not u:
        return ""
    if u.startswith("//"):
        u = "https:" + u
    low = u.lower()
    if low.startswith(("https://", "http://")):
        # 避免 Markdown 链接括号/空白截断
        return u.replace(" ", "%20").replace("(", "%28").replace(")", "%29")[:2048]
    if u.startswith(("/uploads/", "/official-media/")):
        return u.replace(" ", "%20")[:512]
    if _SAFE_DATA_IMG_RE.match(u) and len(u) <= 4_000_000:
        return re.sub(r"\s+", "", u)
    return ""


def preserve_html_images_as_markdown(text: str) -> str:
    """在剥离 HTML 外壳标签之前，将所有合法 <img ...> 及内联 CSS 背景立绘无损转换为规范 Markdown 图片语法 ![alt](url)。"""
    if not text or "<" not in text:
        return text

    seen_urls: set[str] = set()

    def _replace_img(m: re.Match) -> str:
        tag = m.group(0)
        attrs: Dict[str, str] = {}
        for am in _IMG_ATTR_RE.finditer(tag):
            k = am.group(1).lower()
            val = am.group(2) if am.group(2) is not None else (am.group(3) if am.group(3) is not None else (am.group(4) or ""))
            if k not in attrs or not attrs[k]:
                attrs[k] = val
        raw_src = (
            attrs.get("src")
            or attrs.get("data-src")
            or attrs.get("data-original")
            or attrs.get("data-lazy-src")
            or ""
        )
        if not raw_src and attrs.get("srcset"):
            first_entry = attrs["srcset"].split(",")[0].strip()
            raw_src = first_entry.split()[0] if first_entry else ""
        safe_url = _sanitize_inline_image_url(raw_src)
        if not safe_url:
            return ""
        seen_urls.add(safe_url)
        raw_alt = _html.unescape(attrs.get("alt") or "").strip()
        safe_alt = re.sub(r"[\[\]\r\n]+", " ", raw_alt)[:60].strip()
        return f"\n![{safe_alt}]({safe_url})\n"

    out = _HTML_IMG_TAG_RE.sub(_replace_img, text)

    # 兼容部分角色卡状态栏使用 <div style="background-image: url('https://...')"> 显示立绘
    def _extract_bg_img(m: re.Match) -> str:
        style_val = m.group(2) or ""
        um = _CSS_URL_RE.search(style_val)
        if not um:
            return m.group(0)
        safe_url = _sanitize_inline_image_url(um.group(1))
        if not safe_url or safe_url in seen_urls:
            return m.group(0)
        seen_urls.add(safe_url)
        return f"{m.group(0)}\n![]({safe_url})\n"

    if "background" in out.lower() and "url(" in out.lower():
        out = _HTML_BG_IMAGE_TAG_RE.sub(_extract_bg_img, out)

    return out


def _unwrap_status_block_containers(text: str) -> str:
    """当 <StatusBlock>...</StatusBlock> 内部已包含 <details> 状态卡时，剥除多余外层容器标签避免在正文裸露。"""
    if not text or "status" not in text.lower():
        return text

    def _unwrap_match(m: re.Match) -> str:
        inner = m.group(2) or ""
        if "<details" in inner.lower():
            return "\n" + inner.strip() + "\n"
        return m.group(0)

    out = _STATUS_BLOCK_CONTAINER_RE.sub(_unwrap_match, text)
    # 若存在未闭合的孤立 <StatusBlock> 且其后紧跟 <details>，同样剥离外壳标签
    if re.search(r"<status_?block(?:\s[^>]*)?>", out, re.IGNORECASE) and "<details" in out.lower():
        if not re.search(r"</status_?block\s*>", out, re.IGNORECASE):
            out = _STATUS_BLOCK_TAG_ONLY_RE.sub("", out)
    return out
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
    r"stthink|think|thinking|thought|draft|cot|reason|analysis|review|check|summary|memory|memo|archive|archive_log|"
    r"dice|roll|calc|calculation|rng|seed|judge|judgment|judgement|verdict|variable|update_variable|plan|planning|tucao|advice|"
    r"思维|思考|推理|草稿|审查|摘要|总结|记忆|小剧场|状态栏|记录|档案|日志|检定|判定|骰子|计算|推演|变量|规划|吐槽",
    re.IGNORECASE,
)
_CHOICE_INTERACTIVE_REPL_RE = re.compile(
    r"triggerSlash|sendMessageAsUser|sendTextarea|#send_textarea|#send_but|['\"`]/(?:send|setinput)\b|"
    r"data-(?:choice|option)|(?:option|choice)[-_](?:btn|card|item|list|box|button|row)|quick[-_]?repl",
    re.IGNORECASE,
)
_CHOICE_HINT_RE = re.compile(
    r"(?:^|[_\-\s/])(?:options?|choices?|branches?|suggestions?|next_?actions?|next_?options?|"
    r"quick_?repl(?:y|ies)|option_?box|option_?list|option_?card|choice_?box|choice_?list|choice_?card|"
    r"selections?|actions?)(?:$|[_\-\s/])|"
    r"选项|选项卡|分支选项|剧情选项|行动选项|推荐选项|快速选项|互动选项|小此选项|快捷回复|快捷选项|行动建议|选项美化|选项卡片",
    re.IGNORECASE,
)
_CHOICE_HTML_MARKUP_RE = re.compile(
    r"<(?:div|button|style|script|li|ul|ol|a|details|section|table|span|!doctype|html)\b|```html",
    re.IGNORECASE,
)
_CHOICE_TITLE_ELEM_RE = re.compile(
    r"<summary\b[^>]*>([\s\S]*?)</summary\s*>|"
    r"<h[1-6]\b[^>]*>([\s\S]*?)</h[1-6]\s*>|"
    r"<(?:div|span|p|header|label)\b[^>]*(?:class|id)\s*=\s*[\"'][^\"']*(?:title|header|heading|caption|banner|head)[^\"']*[\"'][^>]*>([\s\S]*?)</(?:div|span|p|header|label)\s*>",
    re.IGNORECASE,
)
_CHOICE_BUTTON_TPL_RE = re.compile(
    r"<(button|li|a)\b[^>]*>([\s\S]*?)</\1\s*>",
    re.IGNORECASE,
)
_CHOICE_SUBTAG_RE = re.compile(
    r"<(option|choice|opt|item|branch|action|suggestion|button|li|选项|行动)\b[^>]*>([\s\S]*?)</\1\s*>",
    re.IGNORECASE,
)
_RAW_CHOICE_XML_BLOCK_RE = re.compile(
    r"<(options|option_box|option_list|option_card|choices|choice_box|choice_list|choice_card|"
    r"branches|next_options|next_actions|suggestions|quick_replies|actions|selections|"
    r"选项|选项卡|剧情选项|行动选项|分支选项|推荐选项|快速选项|互动选项|小此选项|快捷选项|行动建议)"
    r"(\s+[^>]*)?>([\s\S]*?)</\1\s*>",
    re.IGNORECASE,
)
_RAW_CHOICE_FENCE_RE = re.compile(
    r"(?:^|\n)[ \t]*```(?:options|choices|选项|剧情选项|行动选项|分支选项)[ \t]*\r?\n([\s\S]*?)\r?\n[ \t]*```[ \t]*(?=\n|$)",
    re.IGNORECASE,
)
_RAW_CONSECUTIVE_OPTION_TAGS_RE = re.compile(
    r"(?:<[ \t]*(?:option|choice|opt|选项)\b[^>]*>[\s\S]*?</(?:option|choice|opt|选项)\s*>\s*){2,}",
    re.IGNORECASE,
)
_RAW_TAIL_CHOICE_HEADER_RE = re.compile(
    r"(?:^|\n)[ \t]*(?:#{1,4}[ \t]*)?(?:[\U0001F300-\U0001FAFF\u2600-\u27BF✨✦★☆]+\s*)?"
    r"(?:【)?([^\n<>]{2,32}(?:为你准备了几个选项|剧情选项|行动选项|分支选项|推荐选项|行动建议|剧情分支|接下来你可以|选项)[^\n<>]{0,12})(?:】)?[：:~～!！]*[ \t]*\r?\n"
    r"((?:[ \t]*(?:[-*•▸▹►➤→]|\d{1,2}[.、)）]|[①②③④⑤⑥⑦⑧⑨⑩]|[\[(【](?:选项)?\d{1,2}[\])】]|(?:选项|Option|Choice)\s*\d{1,2}\s*[:：]|[\U0001F300-\U0001FAFF\u2600-\u27BF])[^\n]+\r?\n?){2,8})\s*$",
    re.IGNORECASE,
)
_STREAM_CHOICE_HIDE_RE = re.compile(
    r"<(moyu_choices|options|option_box|option_list|option_card|choices|choice_box|choice_list|choice_card|"
    r"branches|next_options|next_actions|suggestions|quick_replies|"
    r"选项|选项卡|剧情选项|行动选项|分支选项|推荐选项|快速选项|互动选项|小此选项|快捷选项|行动建议)(?=[\s/>]|$)[^>]*>",
    re.IGNORECASE,
)
_LEADING_EMOJI_RE = re.compile(
    r"^((?:[\U0001F1E6-\U0001F1FF]{2}|[\U0001F300-\U0001FAFF\u2600-\u27BF][\uFE0E\uFE0F]?(?:[\U0001F3FB-\U0001F3FF])?(?:\u200D[\U0001F300-\U0001FAFF\u2600-\u27BF][\uFE0E\uFE0F]?)*))\s*"
)
_CHOICE_LIST_PREFIX_RE = re.compile(
    r"^(?:"
    r"[-*•·▸▹►➤→]\s+|"
    r"\d{1,2}\s*[.、)）:：]\s*|"
    r"[（(]\d{1,2}[)）]\s*|"
    r"[\[(【](?:选项|分支|行动)?\s*[0-9一二三四五六七八九十A-Za-z]{1,2}[\])】]\s*[:：]?\s*|"
    r"[①②③④⑤⑥⑦⑧⑨⑩]\s*|"
    r"(?:选项|分支|行动|Option|Choice)\s*[0-9一二三四五六七八九十A-Za-z]{1,2}\s*[:：.、]\s*|"
    r"[A-Da-d][.、)）]\s+"
    r")",
    re.IGNORECASE,
)
_CHOICE_LABEL_PREFIX_RE = re.compile(
    r"^(?:[\[(【]([^\]\)】]{1,10})[\])】]|\*\*([^*\n]{1,10})\*\*\s*[:：]?)\s*(.+)$"
)
_CHOICE_HEADER_LINE_RE = re.compile(
    r"^(?:#{1,4}\s*)?(?:[\U0001F300-\U0001FAFF\u2600-\u27BF✨✦★☆]+\s*)?"
    r"(?:【)?([^\n]{2,34}(?:选项|分支|行动|建议|选择|为你准备)[^\n]{0,12})(?:】)?[：:~～!！]*$"
)
_CHOICE_GENERIC_SCRIPT_SUFFIX_RE = re.compile(
    r"(?:美化|正则|脚本|渲染|样式|前端|界面|ui|regex|script|card|box)$",
    re.IGNORECASE,
)
_PROSE_WRAPPER_TAGS = {
    "now_plot", "plot", "content", "story", "body_text", "main_text", "text", "response", "reply", "正文",
    "output", "narrative", "scene", "chapter", "prose", "story_text", "正文内容", "剧情", "小说",
    "div", "section", "article", "main", "p", "span",
}
_STREAM_COT_HIDE_RE = re.compile(
    r"<(thinking|thought|cot|analysis|reasoning|draft|scratchpad|tucao|planning|konatan_planning~?|"
    r"dice|dice_calculation|dice_roll|roll_result|calculation|calc|judge|judgment|verdict|"
    r"update_variable|update_variables|variable_update|"
    r"[A-Za-z0-9_~-]+_(?:calculation|calc|dice|roll|check|planning|thinking|thought|update)|"
    r"检定|判定|骰子|骰子计算|推演|思考|思维链)(?=\s|>)[^>]*>",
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
    if any(k in low for k in ("dice", "roll", "calc", "judge", "rng", "seed", "检定", "判定", "骰子", "计算", "推演")):
        return "检定 / 推演计算"
    if any(k in low for k in ("variable", "update", "stat", "状态栏", "变量")):
        return "状态 / 变量记录"
    if "summary" in low or "摘要" in low or "总结" in low:
        return "摘要"
    if "memory" in low or "记忆" in low:
        return "记忆"
    if "archive" in low or "记录" in low or "档案" in low or "日志" in low:
        return "记录 / 档案"
    return "思维链"


def _is_choice_card_intent(script_name: str, source: str, replacement: str) -> bool:
    """判断一条 ST 正则是否为预设自带的互动选项卡（如小此选项/剧情选项按钮卡片）。"""
    if not replacement or not replacement.strip():
        return False
    # 强交互特征：显式包含 ST 点击发送接口（triggerSlash / sendMessageAsUser / #send_textarea 等）或选项按钮类名
    if _CHOICE_INTERACTIVE_REPL_RE.search(replacement):
        return True
    tags = _PATTERN_TAG_RE.findall(source or "")
    if tags and all(t.lower() in _PROSE_WRAPPER_TAGS for t in tags):
        return False
    has_choice_hint = bool(
        _CHOICE_HINT_RE.search(script_name or "")
        or any(_CHOICE_HINT_RE.search(t) for t in tags)
    )
    if not has_choice_hint:
        return False
    # 明确具备思维链/摘要折叠语义且无点击触发器时，保持折叠卡片而非误判成选项卡
    if _FOLD_HINT_RE.search(script_name or "") and not _CHOICE_INTERACTIVE_REPL_RE.search(replacement):
        return False
    if _CHOICE_HTML_MARKUP_RE.search(replacement):
        return True
    return any(_CHOICE_HINT_RE.search(t) for t in tags)


def _clean_choice_title(raw: str) -> str:
    cleaned = _ANY_HTML_TAG_RE.sub(" ", raw or "")
    cleaned = re.sub(r"\$\{[^}]*\}", "", cleaned)
    cleaned = _PLACEHOLDER_REF_RE.sub("", cleaned)
    cleaned = re.sub(r"\s+", " ", cleaned).strip()
    cleaned = cleaned.strip("✨✦★☆◆◇•·【】[]：: ")
    if not cleaned or len(cleaned) > 48:
        return ""
    return cleaned


def _extract_choice_title_from_template(replacement: str, match, trim_strings) -> str:
    cleaned_tpl = _clean_template_noise(replacement)
    cleaned_tpl = _TEXTAREA_BLOCK_RE.sub("", cleaned_tpl)
    for tm in _CHOICE_TITLE_ELEM_RE.finditer(cleaned_tpl):
        raw_seg = next((g for g in tm.groups() if g is not None), "")
        if not raw_seg.strip():
            continue
        if _PLACEHOLDER_REF_RE.search(raw_seg):
            expanded = _expand_replacement(raw_seg, match, trim_strings)
            if "\n" in expanded.strip() or len(expanded.strip()) > 60:
                continue
            raw_seg = expanded
        title = _clean_choice_title(raw_seg)
        if title and not title.lower().startswith(("function", "const ", "let ", "var ")):
            return title
    return ""


def _parse_single_choice_item(raw_line: str) -> Optional[Dict[str, str]]:
    s = _BR_TAG_RE.sub(" ", raw_line or "")
    s = _ANY_HTML_TAG_RE.sub("", s)
    s = re.sub(r"\s+", " ", s).strip()
    if not s or len(s) < 2:
        return None
    if re.fullmatch(r"[-=*_~—–·•\s]{2,}", s):
        return None
    # 剥离可能的前置编号或前置 emoji（兼容 "1. 😳 ..." 与 "😳 1. ..." 与 "😳 ..."）
    emoji = ""
    em = _LEADING_EMOJI_RE.match(s)
    if em:
        emoji = em.group(1).strip()
        s = s[em.end():].strip()
    s = _CHOICE_LIST_PREFIX_RE.sub("", s).strip()
    if not emoji:
        em2 = _LEADING_EMOJI_RE.match(s)
        if em2:
            emoji = em2.group(1).strip()
            s = s[em2.end():].strip()
    # 剥离外层成对加粗星号或反引号
    if len(s) > 4 and ((s.startswith("**") and s.endswith("**")) or (s.startswith("`") and s.endswith("`"))):
        s = s.strip("*`").strip()
    label = ""
    lm = _CHOICE_LABEL_PREFIX_RE.match(s)
    if lm:
        cand_label = (lm.group(1) or lm.group(2) or "").strip()
        rest = (lm.group(3) or "").strip()
        if cand_label and len(rest) >= 2:
            label = cand_label[:12]
            s = rest
    s = s.strip()
    if len(s) < 2:
        return None
    item: Dict[str, str] = {"text": s[:400]}
    if emoji:
        item["emoji"] = emoji
    if label:
        item["label"] = label
    return item


def _parse_choice_items_from_body(body: str) -> Tuple[str, list[Dict[str, str]]]:
    """从原始选项区块文本中提取 (可选标题, 选项列表)。"""
    raw = (body or "").strip()
    if not raw:
        return "", []
    extracted_title = ""
    items: list[Dict[str, str]] = []

    # 1. JSON 数组 / 对象格式容错
    if raw.startswith(("[", "{")) and raw.endswith(("]", "}")):
        try:
            obj = json.loads(raw)
            raw_list = None
            if isinstance(obj, list):
                raw_list = obj
            elif isinstance(obj, dict):
                extracted_title = _clean_choice_title(str(obj.get("title") or ""))
                for k in ("items", "options", "choices"):
                    if isinstance(obj.get(k), list):
                        raw_list = obj[k]
                        break
            if isinstance(raw_list, list):
                for entry in raw_list[:12]:
                    if isinstance(entry, str):
                        parsed = _parse_single_choice_item(entry)
                        if parsed:
                            items.append(parsed)
                    elif isinstance(entry, dict):
                        txt = str(entry.get("text") or entry.get("content") or entry.get("label") or "").strip()
                        parsed = _parse_single_choice_item(txt)
                        if parsed:
                            if entry.get("emoji") and not parsed.get("emoji"):
                                parsed["emoji"] = str(entry["emoji"]).strip()[:8]
                            if entry.get("style") and not parsed.get("label"):
                                parsed["label"] = str(entry["style"]).strip()[:12]
                            items.append(parsed)
                if items:
                    return extracted_title, items
        except Exception:
            pass

    # 2. 显式子标签（<option> / <choice> / <button> / <li> 等）
    sub_matches = list(_CHOICE_SUBTAG_RE.finditer(raw))
    if sub_matches:
        for sm in sub_matches[:12]:
            parsed = _parse_single_choice_item(sm.group(2))
            if parsed:
                items.append(parsed)
        if items:
            return extracted_title, items

    # 3. 按行切分（兼容竖线单行分隔）
    raw_lines = [ln.strip() for ln in re.split(r"\r?\n", raw) if ln.strip()]
    if len(raw_lines) == 1 and ("|" in raw_lines[0] or "｜" in raw_lines[0]):
        parts = [p.strip() for p in re.split(r"[|｜]", raw_lines[0]) if p.strip()]
        if 2 <= len(parts) <= 10 and all(len(p) >= 2 for p in parts):
            raw_lines = parts

    if len(raw_lines) >= 3:
        first_line = raw_lines[0]
        hm = _CHOICE_HEADER_LINE_RE.match(first_line)
        if hm and not _CHOICE_LIST_PREFIX_RE.match(first_line):
            cand = _clean_choice_title(hm.group(1))
            if cand:
                extracted_title = cand
                raw_lines = raw_lines[1:]

    for ln in raw_lines:
        if len(items) >= 12:
            break
        parsed = _parse_single_choice_item(ln)
        if parsed:
            items.append(parsed)
    return extracted_title, items


def _encode_moyu_choices_block(title: str, items: list[Dict[str, str]]) -> str:
    clean_title = _clean_choice_title(title) or "剧情行动选项"
    payload = {"title": clean_title, "items": items[:12]}
    return f"\n<moyu_choices>{json.dumps(payload, ensure_ascii=False, separators=(',', ':'))}</moyu_choices>\n"


def _render_choice_card_replacement(
    replacement: str,
    match,
    trim_strings,
    script_name: str,
    source: str,
) -> str:
    """将 ST 选项美化正则（含 HTML/CSS/JS/triggerSlash/button）归一化为原生 <moyu_choices> 互动选项卡。"""
    title = _extract_choice_title_from_template(replacement, match, trim_strings)
    items: list[Dict[str, str]] = []

    # 1. 若模板包含静态 <button>/<li>/<a> 且引用了捕获组，直接展开以保留模板自带 emoji
    cleaned_tpl = _TEXTAREA_BLOCK_RE.sub("", _clean_template_noise(replacement))
    tpl_buttons = [
        bm.group(2)
        for bm in _CHOICE_BUTTON_TPL_RE.finditer(cleaned_tpl)
        if _PLACEHOLDER_REF_RE.search(bm.group(2))
    ]
    if len(tpl_buttons) >= 2:
        for btn_tpl in tpl_buttons[:12]:
            expanded = _expand_replacement(btn_tpl, match, trim_strings)
            parsed = _parse_single_choice_item(expanded)
            if parsed:
                items.append(parsed)

    # 2. 若正则包含多个非标签独立捕获组（如分别捕获选项 1~4），逐组提取
    if not items:
        content_groups = [
            g for g in match.groups()
            if isinstance(g, str) and g.strip() and not _PURE_TAG_RE.match(g)
        ]
        # 去重嵌套子组
        dedup_groups: list[str] = []
        for g in content_groups:
            if any(other != g and g in other for other in content_groups):
                continue
            if g not in dedup_groups:
                dedup_groups.append(g)
        if len(dedup_groups) >= 2:
            for g in dedup_groups[:12]:
                val = g
                for t in trim_strings:
                    if t:
                        val = val.replace(t, "")
                parsed = _parse_single_choice_item(val)
                if parsed:
                    items.append(parsed)

    # 3. 通用单块选项正文提取（覆盖 JS 动态拆分 `$1` 的主流 ST 选项卡模板）
    if not items:
        body = _extract_plain_from_match(match, trim_strings, replacement)
        body_title, body_items = _parse_choice_items_from_body(body)
        if body_title and not title:
            title = body_title
        items = body_items

    if not items:
        return _extract_plain_from_match(match, trim_strings, replacement)

    if not title:
        # 尝试从原始匹配开标签属性 title="..." 中提取
        attr_m = re.search(r'\btitle\s*=\s*["\']([^"\']{1,48})["\']', match.group(0), re.IGNORECASE)
        if attr_m:
            title = _clean_choice_title(attr_m.group(1))
    if not title and script_name:
        cand = _CHOICE_GENERIC_SCRIPT_SUFFIX_RE.sub("", script_name.strip()).strip(" -_·")
        if cand and cand.lower() not in ("option", "options", "choice", "choices", "选项"):
            title = _clean_choice_title(cand)
    return _encode_moyu_choices_block(title, items)


def normalize_choice_blocks_for_display(text: str) -> str:
    """将尚未被正则转换的原始预设选项标签（<options>/<choices>/<剧情选项>/```options 等）归一化为原生 <moyu_choices> 选项卡。"""
    if not text:
        return text

    protected: Dict[str, str] = {}

    def _stash(match: re.Match) -> str:
        tok = f"\x00MOYU_KEEP_{len(protected)}\x00"
        protected[tok] = match.group(0)
        return tok

    def _stash_block(rendered: str) -> str:
        tok = f"\x00MOYU_KEEP_{len(protected)}\x00"
        protected[tok] = rendered
        return tok

    def _stash_or_promote_details(match: re.Match) -> str:
        raw_det = match.group(0)
        sum_m = _SUMMARY_BLOCK_RE.search(raw_det)
        if sum_m:
            title = _clean_choice_title(sum_m.group(1))
            if title and re.search(
                r"(?:为你准备了几个选项|剧情选项|行动选项|分支选项|推荐选项|快速选项|互动选项|小此选项|选项卡片|快捷选项|options?|choices?)",
                title,
                re.IGNORECASE,
            ) and not _FOLD_HINT_RE.search(title):
                inner = _DETAILS_OPEN_RE.sub("", raw_det)
                inner = _DETAILS_CLOSE_RE.sub("", inner)
                inner = _SUMMARY_BLOCK_RE.sub("", inner)
                _, items = _parse_choice_items_from_body(inner)
                if len(items) >= 2:
                    return _stash_block(_encode_moyu_choices_block(title, items))
        return _stash(match)

    work = _MOYU_CHOICES_BLOCK_RE.sub(_stash, text)
    work = re.sub(r"<details\b[^>]*>[\s\S]*?</details\s*>", _stash_or_promote_details, work, flags=re.IGNORECASE)

    # 1. 显式 XML 选项容器标签
    def _replace_xml_choices(m: re.Match) -> str:
        tag_name = (m.group(1) or "").strip()
        attrs = m.group(2) or ""
        inner = m.group(3) or ""
        title = ""
        attr_m = re.search(r'\btitle\s*=\s*["\']([^"\']{1,48})["\']', attrs, re.IGNORECASE)
        if attr_m:
            title = _clean_choice_title(attr_m.group(1))
        body_title, items = _parse_choice_items_from_body(inner)
        if not items:
            return m.group(0)
        if not title:
            title = body_title
        if not title and tag_name and any("\u4e00" <= ch <= "\u9fff" for ch in tag_name) and tag_name != "选项":
            title = tag_name
        return _stash_block(_encode_moyu_choices_block(title, items))

    work = _RAW_CHOICE_XML_BLOCK_RE.sub(_replace_xml_choices, work)

    # 2. ```options / ```choices / ```选项 代码块
    def _replace_fence_choices(m: re.Match) -> str:
        body_title, items = _parse_choice_items_from_body(m.group(1) or "")
        if len(items) < 2:
            return m.group(0)
        return _stash_block(_encode_moyu_choices_block(body_title, items))

    work = _RAW_CHOICE_FENCE_RE.sub(_replace_fence_choices, work)

    # 3. 连续独立的 <option>...</option> / <choice>...</choice> 列表
    def _replace_consecutive_options(m: re.Match) -> str:
        body_title, items = _parse_choice_items_from_body(m.group(0))
        if len(items) < 2:
            return m.group(0)
        return _stash_block(_encode_moyu_choices_block(body_title, items))

    work = _RAW_CONSECUTIVE_OPTION_TAGS_RE.sub(_replace_consecutive_options, work)

    # 4. 回复最末尾的显式中文选项标题 + 列表（无 XML 标签的纯文本预设兜底）
    def _replace_tail_header_choices(m: re.Match) -> str:
        header = _clean_choice_title(m.group(1) or "")
        _, items = _parse_choice_items_from_body(m.group(2) or "")
        if len(items) < 2:
            return m.group(0)
        return _stash_block(_encode_moyu_choices_block(header, items))

    work = _RAW_TAIL_CHOICE_HEADER_RE.sub(_replace_tail_header_choices, work)

    for tok, orig in protected.items():
        work = work.replace(tok, orig)
    work = _MULTI_BLANK_LINE_RE.sub("\n\n", work)
    return work.strip()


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
    text = preserve_html_images_as_markdown(text)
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
    body_clean = preserve_html_images_as_markdown(body_clean)
    body_clean = _BR_TAG_RE.sub("\n", body_clean)
    body_clean = _HTML_WRAPPER_TAG_RE.sub("", body_clean).strip()
    if not body_clean:
        body_clean = _extract_plain_from_match(match, trim_strings, replacement)

    def _clean_side(side_tpl: str) -> str:
        # 仅保留不含大段原文占位符的轻量旁白，若 side_tpl 含 $1/{{match}} 说明原本是隐藏数据副本，直接丢弃防泄漏
        if not side_tpl.strip() or _PLACEHOLDER_REF_RE.search(side_tpl):
            return ""
        out = preserve_html_images_as_markdown(_expand_replacement(side_tpl, match, trim_strings))
        out = _BR_TAG_RE.sub("\n", out)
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
    """清理已闭合的网页样式/脚本块、隐藏 textarea、注释与外壳 HTML 标签，保持单层 <details> 与 <moyu_choices>，绝不跨界吞正文。"""
    if not text or ("<" not in text and "```" not in text):
        return text
    preserved_choices: Dict[str, str] = {}

    def _stash_choices(m: re.Match) -> str:
        tok = f"\x00MOYU_CHOICE_SAFE_{len(preserved_choices)}\x00"
        preserved_choices[tok] = m.group(0)
        return tok

    cleaned = _MOYU_CHOICES_BLOCK_RE.sub(_stash_choices, text)
    cleaned = _HTML_COMMENT_RE.sub("", cleaned)
    cleaned = _HTML_NOISE_BLOCK_RE.sub("", cleaned)
    # 移除带有 aria-hidden / stthink-source 等网页脚本数据源的隐藏 textarea
    cleaned = re.sub(
        r'<textarea\b[^>]*(?:aria-hidden\s*=\s*["\']true["\']|stthink-source|display\s*:\s*none)[^>]*>[\s\S]*?</textarea\s*>',
        "",
        cleaned,
        flags=re.IGNORECASE,
    )
    cleaned = preserve_html_images_as_markdown(cleaned)
    cleaned = _BR_TAG_RE.sub("\n", cleaned)
    cleaned = _HTML_WRAPPER_TAG_RE.sub("", cleaned)
    cleaned = _EMPTY_FENCE_RE.sub("\n", cleaned)
    cleaned = _flatten_nested_details(cleaned)
    cleaned = _unwrap_status_block_containers(cleaned)
    # 清理未配对的孤立 </details> 标签，避免页面尾部露出闭合标签
    open_cnt = len(_DETAILS_OPEN_RE.findall(cleaned))
    close_cnt = len(_DETAILS_CLOSE_RE.findall(cleaned))
    if close_cnt > open_cnt:
        for _ in range(close_cnt - open_cnt):
            idx = cleaned.lower().rfind("</details>")
            if idx != -1:
                cleaned = cleaned[:idx] + cleaned[idx + len("</details>"):]
    for tok, block in preserved_choices.items():
        cleaned = cleaned.replace(tok, block)
    cleaned = _MULTI_BLANK_LINE_RE.sub("\n\n", cleaned)
    return cleaned.strip()


def extract_card_regex_scripts(raw_card_json: str) -> list:
    """提取角色卡 extensions.regex_scripts（及 SPreset/RegexBinding）中携带的正则脚本。"""
    if not raw_card_json:
        return []
    try:
        card = json.loads(raw_card_json.lstrip("\ufeff"))
    except (ValueError, TypeError):
        return []
    if not isinstance(card, dict):
        return []
    data = card.get("data") if isinstance(card.get("data"), dict) else card
    ext = data.get("extensions") if isinstance(data, dict) else None
    if not isinstance(ext, dict):
        return []
    collected = []
    for key in ("regex_scripts", "regex", "regexes"):
        val = ext.get(key)
        if isinstance(val, list):
            collected.extend(val)
    spreset = ext.get("SPreset") or ext.get("spreset")
    if isinstance(spreset, dict):
        binding = spreset.get("RegexBinding") or spreset.get("regexBinding")
        if isinstance(binding, dict) and isinstance(binding.get("regexes"), list):
            collected.extend(binding["regexes"])
    return [s for s in collected[:64] if isinstance(s, dict)]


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
                        char_name: str = "", user_name: str = "",
                        seed_key: str = "",
                        captured_widgets_out: Optional[List[Dict[str, str]]] = None) -> str:
    """对文本应用预设或角色卡自带的 SillyTavern 正则脚本。

    - for_prompt=False：用于保存/展示回复，跳过 promptOnly 脚本；
    - for_prompt=True：用于发送给模型的历史，跳过 markdownOnly 脚本；
    - streaming=True：流式输出时同时隐藏尚未闭合的「<标签>」块，避免推理内容闪现。
    """
    if not text or not isinstance(scripts, list):
        return text
    protected_blocks: Dict[str, str] = {}
    pool_picker: Optional[SeededShuffleBagPicker] = None

    def _protect_block(rendered: str) -> str:
        """将已渲染好的标准折叠块与原生选项卡隔离进占位符，防止后续正则脚本二次误匹配。"""
        low_rendered = (rendered or "").lower()
        if not rendered or ("<details" not in low_rendered and "<moyu_choices" not in low_rendered):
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
        script_id = str(script.get("id") or "")
        script_name = str(script.get("scriptName") or "")
        replacement = str(script.get("replaceString") or "")
        trim_strings = script.get("trimStrings") if isinstance(script.get("trimStrings"), list) else ()
        sub_count = 0 if is_global else 1
        should_hide_unclosed = False
        is_pool_rule = (
            bool(script.get("candidatePool")) or script_id.startswith("st_ext_rx_")
        ) and looks_like_candidate_pool_replacement(replacement)

        try:
            if for_prompt:
                # 关键保护：未勾选 promptOnly 且替换串属于前端美化 HTML/CSS/JS/选项卡/折叠模板的正则，
                # 绝不能在发送给模型的历史上下文中执行替换，防止大段 HTML/CSS/JS 或重复模板污染模型导致复读死循环！
                if (
                    not script.get("promptOnly")
                    and replacement.strip()
                    and (
                        _is_web_frontend_template(replacement)
                        or _is_choice_card_intent(script_name, source, replacement)
                        or _DISPLAY_HTML_TEMPLATE_RE.search(replacement)
                    )
                ):
                    continue
                if is_pool_rule:
                    if pool_picker is None:
                        pool_picker = SeededShuffleBagPicker(
                            seed_key=seed_key or text[:48].strip()
                        )
                    text = apply_candidate_pool_script(
                        text,
                        pattern,
                        replacement,
                        script_id=script_id,
                        script_name=script_name,
                        is_global=is_global,
                        trim_strings=trim_strings,
                        apply_to_dialogue=bool(script.get("applyToDialogue", False)),
                        keep_first=bool(script.get("keepFirst", False)),
                        category=str(script.get("category") or ""),
                        picker=pool_picker,
                    )
                else:
                    text = pattern.sub(lambda m: _expand_replacement(replacement, m, trim_strings), text,
                                       count=sub_count, timeout=1.5)
            elif not replacement.strip():
                # 类型 1：纯删除规则
                should_hide_unclosed = True
                text = pattern.sub("", text, count=sub_count, timeout=1.5)
            elif _is_choice_card_intent(script_name, source, replacement):
                # 类型 2A：预设自带互动选项卡（小此选项 / 剧情选项按钮卡片，优先于折叠与网页模板判定）
                should_hide_unclosed = True
                text = pattern.sub(
                    lambda m: _protect_block(
                        _render_choice_card_replacement(
                            replacement, m, trim_strings, script_name, source
                        )
                    ),
                    text, count=sub_count, timeout=1.5,
                )
            elif _DETAILS_OPEN_RE.search(replacement):
                # 类型 2B：折叠卡片规则（优先于网页模板判定，生成后立刻隔离保护防后续正则二次嵌套）
                should_hide_unclosed = True
                fallback_title = _default_fold_title(script_name, source)
                text = pattern.sub(
                    lambda m: _protect_block(
                        _render_details_replacement(replacement, m, trim_strings, fallback_title)
                    ),
                    text, count=sub_count, timeout=1.5,
                )
            elif _is_web_frontend_template(replacement):
                # 类型 3：整页 iframe / JS / 卡片前端状态栏模板（如 正文美化.html / 角色卡状态栏）
                if captured_widgets_out is not None and not streaming:
                    def _capture_web_tpl(m: re.Match) -> str:
                        rendered_html = _expand_replacement(replacement, m, trim_strings).strip()
                        if rendered_html and len(rendered_html) >= 40:
                            captured_widgets_out.append(
                                {
                                    "title": (script_name or "角色前端状态栏")[:80],
                                    "html": rendered_html[:160000],
                                    "source": "regex_web_template",
                                }
                            )
                        if _is_fold_intent(script_name, source, replacement):
                            fallback_title = _default_fold_title(script_name, source)
                            plain_inner = _extract_plain_from_match(m, trim_strings, replacement)
                            return (
                                _protect_block(
                                    f"\n<details><summary>{fallback_title}</summary>\n{plain_inner}\n</details>\n"
                                )
                                if plain_inner
                                else ""
                            )
                        # 若该正则专用于渲染状态栏/面板，剥离冗余原始标签保持气泡正文整洁
                        if re.search(
                            r"(状态栏|状态面板|主角状态|角色状态|面板|status|statusbar|panel|hud|stat_data|dashboard)",
                            f"{script_name} {source}",
                            re.IGNORECASE,
                        ):
                            return ""
                        return _extract_plain_from_match(m, trim_strings, replacement)

                    if _is_fold_intent(script_name, source, replacement):
                        should_hide_unclosed = True
                    text = pattern.sub(_capture_web_tpl, text, count=sub_count, timeout=1.5)
                elif _is_fold_intent(script_name, source, replacement):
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
                # 类型 4：纯 HTML + CSS 小组件（若属于卡片状态栏/面板则先捕获完整前端片段，再在正文安全剥离）
                is_status_html_card = (
                    captured_widgets_out is not None
                    and not streaming
                    and len(replacement) >= 90
                    and bool(
                        re.search(
                            r"(状态栏|状态面板|主角状态|角色状态|面板|仪表|着装|生理|status|statusbar|panel|hud|card|dashboard)",
                            f"{script_name} {source} {replacement[:400]}",
                            re.IGNORECASE,
                        )
                    )
                )
                if is_status_html_card and captured_widgets_out is not None:
                    def _capture_html_card(m: re.Match) -> str:
                        rendered_html = _expand_replacement(replacement, m, trim_strings).strip()
                        if rendered_html:
                            captured_widgets_out.append(
                                {
                                    "title": (script_name or "角色状态栏")[:80],
                                    "html": rendered_html[:160000],
                                    "source": "regex_html_card",
                                }
                            )
                        # 若该状态栏 HTML 模板内含立绘/图片或折叠状态卡，同步保留可渲染的图片与折叠卡在气泡中，避免图片凭空消失
                        if rendered_html and (
                            _HTML_IMG_TAG_RE.search(rendered_html)
                            or "![" in rendered_html
                            or _DETAILS_OPEN_RE.search(rendered_html)
                        ):
                            inline_body = preserve_html_images_as_markdown(_clean_template_noise(rendered_html))
                            inline_body = _BR_TAG_RE.sub("\n", inline_body)
                            inline_body = _HTML_WRAPPER_TAG_RE.sub("", inline_body)
                            inline_body = _unwrap_status_block_containers(inline_body).strip()
                            if inline_body:
                                if _DETAILS_OPEN_RE.search(inline_body):
                                    return inline_body
                                card_title = _default_fold_title(script_name, source)
                                return _protect_block(
                                    f"\n<details><summary>{card_title}</summary>\n{inline_body}\n</details>\n"
                                )
                        return ""

                    text = pattern.sub(_capture_html_card, text, count=sub_count, timeout=1.5)
                    continue
                cleaned_no_noise = _BR_TAG_RE.sub("\n", _clean_template_noise(replacement))
                # 若模板内含 <img ...>，先展开 $1/{{match}} 再将图片转为 Markdown 并剥离 HTML 壳，防止 $1 未替换前被清空
                if _HTML_IMG_TAG_RE.search(cleaned_no_noise):
                    def _expand_and_keep_img(m: re.Match) -> str:
                        exp = _expand_replacement(cleaned_no_noise, m, trim_strings)
                        exp = preserve_html_images_as_markdown(exp)
                        return _HTML_WRAPPER_TAG_RE.sub("", exp).strip()

                    text = pattern.sub(_expand_and_keep_img, text, count=sub_count, timeout=1.5)
                    continue
                clean_tpl = _HTML_WRAPPER_TAG_RE.sub("", cleaned_no_noise).strip()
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
            elif is_pool_rule:
                # 类型 5A：去八股 / 同义词池正则（按 Ny八股去除器语义：防误伤保护 + 洗牌袋随机抽 1 个自然词，绝不拼入整个候选列表）
                if pool_picker is None:
                    pool_picker = SeededShuffleBagPicker(
                        seed_key=seed_key or text[:48].strip()
                    )
                text = apply_candidate_pool_script(
                    text,
                    pattern,
                    replacement,
                    script_id=script_id,
                    script_name=script_name,
                    is_global=is_global,
                    trim_strings=trim_strings,
                    apply_to_dialogue=bool(script.get("applyToDialogue", False)),
                    keep_first=bool(script.get("keepFirst", False)),
                    category=str(script.get("category") or ""),
                    picker=pool_picker,
                )
            else:
                # 类型 5B：普通纯文本 / Markdown 正则替换
                text = pattern.sub(
                    lambda m: _expand_replacement(replacement, m, trim_strings),
                    text, count=sub_count, timeout=1.5,
                )
        except TimeoutError:
            continue

        if streaming and text and should_hide_unclosed:
            # 1) 仅对删除规则或明确的 CoT/折叠/选项卡语义标签隐藏尚未闭合的 <tag> 尾部（绝不阻塞普通正文包裹标签）
            is_delete_rule = not replacement.strip()
            tags = [
                t for t in _PATTERN_TAG_RE.findall(source)
                if t.lower() not in _PROSE_WRAPPER_TAGS
                and (
                    is_delete_rule
                    or _FOLD_HINT_RE.search(t)
                    or _FOLD_HINT_RE.search(script_name)
                    or _CHOICE_HINT_RE.search(t)
                    or _CHOICE_HINT_RE.search(script_name)
                )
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
        if not streaming:
            text = normalize_choice_blocks_for_display(text)
    return text.strip()


_LEAKED_BACKEND_BLOCK_RE = re.compile(
    r"(?:\\n|\r?\n)*<(?:(current_event)\b[^>]*>[\s\S]*?</current_event\s*>|(progress)(?![^>]*\b(?:value|max)\s*=)\b[^>]*>[\s\S]*?</progress\s*>)(?:\\n)*",
    re.IGNORECASE,
)
_LEAKED_BACKEND_UNCLOSED_RE = re.compile(
    r"(?:\\n)*\s*<(?:current_event\b[^>]*>|progress(?![^>]*\b(?:value|max)\s*=)\b[^>]*>)[\s\S]*$",
    re.IGNORECASE,
)
_HAS_BACKEND_STATE_TAG_RE = re.compile(
    r"<current_event(?=[\s/>]|$)|</current_event\s*>|<progress(?![^>]*\b(?:value|max)\s*=)(?=[\s/>]|$)",
    re.IGNORECASE,
)
_LEADING_LITERAL_NEWLINES_RE = re.compile(r"^(?:\s*\\n)+\s*")
_LEADING_ESCAPED_SYS_RE = re.compile(
    r"^(?:\\n)+\s*<(?:current_event|progress(?![^>]*\b(?:value|max)\s*=)|world_info|story_state|system|instructions|memory_vault)\b",
    re.IGNORECASE,
)
_SYS_LEAK_NORMALIZE_RE = re.compile(r"[\s\r\n\\`*_~#>\-\[\]()（）【】「」『』\"'：:，,。！？!?；;·]+")


def sanitize_leaked_preset_blocks_for_display(text: str, *, streaming: bool = False) -> str:
    """清理模型偶发夹带或开头吐出的后台系统元标签（如 NDE <current_event>/<progress> 及前置字面量 \\n）。
    - streaming=True：流式阶段同时遮罩尚未闭合的 <current_event>/<progress> 与纯字面量 \\n 开头，避免屏幕闪烁；
    - streaming=False：剥离已闭合的后台状态块及仅在剥离后残留的前置字面量 \\n；若剥离后已无有效正文则返回空串，交由上层判断处理。
    """
    if not text:
        return ""
    raw = str(text)
    has_backend_tag = bool(_HAS_BACKEND_STATE_TAG_RE.search(raw))
    has_leading_escaped_nl = bool(_LEADING_LITERAL_NEWLINES_RE.match(raw))
    if not has_backend_tag and not has_leading_escaped_nl:
        return raw

    out = raw
    if has_backend_tag:
        out = _LEAKED_BACKEND_BLOCK_RE.sub("", out)
        # <current_event> 与非 HTML5 <progress> 均为纯后台状态元标签，哪怕非流式因 max_tokens 截断未闭合也必须剥离防污染落库
        out = _LEAKED_BACKEND_UNCLOSED_RE.sub("", out)
        # 若原本带字面量 \n 且剥离后台块后开头残留字面量 \n，顺带清理
        out = _LEADING_LITERAL_NEWLINES_RE.sub("", out)
    elif has_leading_escaped_nl:
        # 流式刚开始只吐出了 "\n\n\n\n"（等待后面判断是不是 <current_event>），暂缓展示；仅在后续为空或未完整开标签时遮罩
        rest = _LEADING_LITERAL_NEWLINES_RE.sub("", out)
        if streaming and (not rest or re.match(r"^<[a-zA-Z_]*$", rest)):
            return ""
        if rest:
            out = rest
    return out.strip()


def detect_preset_or_prompt_leak(
    raw_output: str,
    prompt_messages: Optional[List[Dict[str, str]]] = None,
) -> Optional[str]:
    """检测上游模型（尤其在重新生成时）是否误将预设条目、系统指令或 NDE <current_event>/<progress> 后台块当作正文输出。
    仅在命中高置信度泄漏特征时返回原因码，绝不误判正常剧情正文。
    """
    text = str(raw_output or "").strip()
    if not text:
        return None
    # 先剥离全部思维链标签（涵盖 <think>/<thinking>/<thought>/<reasoning>/<tucao> 等），避免带 <thinking> 前缀的预设泄漏逃过检测
    without_think = _THINK_RE.sub("", text)
    without_think = _HISTORY_COT_BLOCK_RE.sub("", without_think)
    without_think = _HISTORY_UNCLOSED_COT_RE.sub("", without_think)
    without_think = _HISTORY_STRAY_COT_CLOSE_RE.sub("", without_think).strip()
    if not without_think:
        return None
    low = without_think.lower()

    has_nde_tag = bool(_HAS_BACKEND_STATE_TAG_RE.search(without_think))
    literal_nl_count = without_think.count("\\n")
    real_nl_count = without_think.count("\n")

    # 1. 字面量 \n 转义开头紧跟系统标签（如 \n\n\n\n<current_event>\n...\n<progress>\n...）
    if _LEADING_ESCAPED_SYS_RE.match(without_think):
        stripped = sanitize_leaked_preset_blocks_for_display(without_think, streaming=True)
        if len(stripped.replace("\\n", "").strip()) < 30:
            return "escaped_system_tag_leak"

    # 2. 大量字面量 \n（无真实换行）包裹系统状态块或 [System Note]
    if literal_nl_count >= 3 and real_nl_count <= 1 and (has_nde_tag or "[system note]" in low):
        stripped = sanitize_leaked_preset_blocks_for_display(without_think, streaming=True)
        if len(stripped.replace("\\n", "").strip()) < 30:
            return "escaped_prompt_block_leak"

    # 3. 整条回复几乎全由 <current_event>/<progress> 后台状态标签构成，几乎没有剧情正文
    if has_nde_tag:
        stripped = sanitize_leaked_preset_blocks_for_display(without_think, streaming=True)
        if len(stripped.replace("\\n", "").strip()) < 20:
            return "nde_state_block_only"

    # 4. 整段逐字复读发给模型的 system 预设/世界书/插件注入原文
    if prompt_messages and len(without_think) >= 50:
        unescaped = without_think.replace("\\n", "\n")
        norm_out = _SYS_LEAK_NORMALIZE_RE.sub("", unescaped)
        if len(norm_out) >= 45:
            sys_blobs: List[str] = []
            for m in prompt_messages:
                role = str(m.get("role") or "")
                content = str(m.get("content") or "")
                if not content:
                    continue
                if role == "system" or (role == "user" and content.lstrip().startswith("[System Note]")):
                    norm_s = _SYS_LEAK_NORMALIZE_RE.sub("", content.replace("\\n", "\n"))
                    if len(norm_s) >= 45:
                        sys_blobs.append(norm_s)
            if sys_blobs:
                if any(norm_out in blob for blob in sys_blobs):
                    return "system_prompt_verbatim_echo"
                # 滑动窗口检测：若超过 75% 的正文分片逐字抄自 system 预设块，同样判定为预设泄漏
                win = 28
                if len(norm_out) >= win * 2:
                    step = max(14, len(norm_out) // 10)
                    samples = [norm_out[i : i + win] for i in range(0, len(norm_out) - win + 1, step)][:12]
                    if samples:
                        hits = sum(1 for seg in samples if any(seg in blob for blob in sys_blobs))
                        if hits / len(samples) >= 0.75:
                            return "system_prompt_verbatim_echo"
    return None


def strip_partial_blocks_for_display(streaming_text: str) -> str:
    """在流式吐字阶段隐藏未闭合或已闭合的 <think>/<status> 及未闭合的 CoT/选项卡/后台系统块尾部，让前端只展示纯净正文。"""
    cleaned = _THINK_RE.sub("", streaming_text)
    if "<think>" in cleaned.lower():
        idx = cleaned.lower().find("<think>")
        cleaned = cleaned[:idx]
    cleaned = sanitize_leaked_preset_blocks_for_display(cleaned, streaming=True)

    # 对常见 CoT 标签与预设选项标签，仅隐藏「尚未闭合」的尾部（已闭合的保留给后续正则或前端组件处理）
    for hide_re in (_STREAM_COT_HIDE_RE, _STREAM_CHOICE_HIDE_RE):
        for m in hide_re.finditer(cleaned):
            tag_name = m.group(1)
            if not re.search(rf"</{re.escape(tag_name)}\s*>", cleaned[m.end():], re.IGNORECASE):
                cleaned = cleaned[:m.start()]
                break

    cleaned = _STATUS_TAG_RE.sub("", cleaned)
    cleaned = _STATUS_FENCE_RE.sub("", cleaned)
    cleaned = _IMG_PROMPT_TAG_RE.sub("", cleaned)
    # 同时隐藏 MVU 变量协议与多段式自定义状态栏标签，防止流式吐字期间闪烁原始补丁 XML
    cleaned = re.sub(
        r"<(UpdateVariable|JSONPatch|VariableEdit|Analysis|状态栏|角色状态栏|主角状态|statusbar|status_panel|statuspanel)\b[^>]*>[\s\S]*?</\1\s*>",
        "",
        cleaned,
        flags=re.IGNORECASE,
    )
    for marker in (
        "<status>",
        "```status",
        "<img_prompt>",
        "<updatevariable",
        "<jsonpatch",
        "<variableedit",
        "<analysis",
        "<状态栏",
        "<角色状态栏",
        "<主角状态",
        "<statusbar",
        "<status_panel",
    ):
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
