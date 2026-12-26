"""Ny八股去除器兼容执行引擎与多候选同义词随机抽选器。

完整还原 Ny八股去除器（Ny-bagu-remover）的核心行为：
1. 候选词池随机抽选（shuffle-bag 无连续重复）：
   - 兼容前导捕获组 `$1`..`$9`（如 `"$1阴道 / 穴口 / 甬道 / 肉壁"`）；
   - 兼容 `/` 与 `|` 分隔的多候选词池，每次命中仅随机选取 **1 个** 生动词，绝不把整条候选池原样拼入正文；
   - 兼容 `[删除]` / `[空]` 哨兵标记（命中后删除八股词并保留前导 `$1`）；
   - 采用基于消息种子的确定性洗牌袋：流式吐字零闪烁，同消息内多次命中自动轮换不重样，不同消息自然变化；
2. 语义防误伤保护区：
   - 保护 `<details>...</details>`、代码块、HTML/前端标签、自定义 XML 块（`<thinking>/<status>/<summary>` 等）与 `『...』`；
   - 默认保护人物对话引号（`“...”`、`「...」`、`\"...\"`），仅在规则勾选 `applyToDialogue=true` 时才替换对话内文本；
   - 支持 `keepFirst`（保留首次出现、仅替换第 2 次起）与「原文已属自然候选词则不重复改写」判定；
3. 句式去味调优（syntaxRules）：
   - `negativeParallelism`（改掉「不是…而是 / 并非…而是 / 与其说…不如说 / 少了几分…多了几分 / It wasn't A, it was B / Not A, but B」）；
   - `densityQuota`（删掉超过单条限额的高频水词）；
   - `telegraphicMerge`（合并连续孤立短句）；
   - `echoFinaleTrim`（删掉结尾老套升华并保留句号）。
"""
from __future__ import annotations

import hashlib
import random
import re
from typing import Any, Dict, List, Optional, Sequence, Tuple

import regex

_DEFAULT_CUSTOM_XML_TAGS = "thinking, think, status, summary"
_DELETE_SENTINELS = frozenset({"[删除]", "[空]"})
_LEADING_GROUP_RE = re.compile(r"^(\$[1-9])")
_CANDIDATE_SPLIT_RE = re.compile(r"\s*(?:/|\|)\s*")
_JS_REPL_REF_RE = re.compile(r"\$(?:([1-9]\d?)|&|<([^>]+)>)")

_FRONTEND_PROTECTED_TAGS = frozenset(
    {
        "style",
        "script",
        "iframe",
        "svg",
        "canvas",
        "audio",
        "video",
        "math",
        "object",
        "embed",
        "noscript",
        "template",
        "textarea",
        "pre",
        "code",
        "table",
        "moyu_choices",
        "status",
        "story_state",
        "img_prompt",
    }
)
_XML_TAG_TOKEN_RE = re.compile(
    r"<(/?)([a-zA-Z\u4e00-\u9fff_][\w\u4e00-\u9fff.:-]*)(?:\s+[^<>]*?)?(/?)>",
    re.IGNORECASE,
)
_CODE_SPAN_RE = re.compile(r"```[\s\S]*?```|~~~[\s\S]*?~~~|`[^`\n]+`")
_DOUBLE_CORNER_RE = re.compile(r"『[\s\S]*?』")
_HTML_TAG_OR_COMMENT_RE = re.compile(
    r"<!--[\s\S]*?-->|</?[a-zA-Z\u4e00-\u9fff_][\w\u4e00-\u9fff.:-]*(?:\s+[^<>]*?)?>"
)
_DIALOGUE_QUOTE_RE = re.compile(r"“[^”\n]{1,600}”|「[^」\n]{1,600}」|\"[^\"\n]{1,600}\"")
_NON_POOL_URL_OR_HTML_RE = re.compile(
    r"(?:https?://|://|</?[a-zA-Z]|<!--|\[[^\]]*\]\()",
    re.IGNORECASE,
)


def parse_candidate_pool(template: str) -> Tuple[str, List[str], bool]:
    """解析 Ny八股去除器风格的候选词池模板。

    返回 `(leading_group, raw_candidates, is_pool_or_delete)`：
    - `leading_group`: 前导捕获组（如 `"$1"`）或 `""`；
    - `raw_candidates`: 拆分并去首尾空白后的候选列表（保留 `[删除]`/`[空]` 以保持等概率抽选）；
    - `is_pool_or_delete`: 是否为多候选池或删除哨兵（需要走抽选器而非字面原样替换）。
    """
    raw = str(template or "")
    if not raw:
        return "", [], False
    leading = ""
    body = raw
    m = _LEADING_GROUP_RE.match(raw)
    if m:
        leading = m.group(1)
        body = raw[len(leading):]
    if "/" not in body and "|" not in body:
        stripped = body.strip()
        if stripped in _DELETE_SENTINELS:
            return leading, [stripped], True
        return leading, [stripped] if stripped else [], False
    parts = [p.strip() for p in _CANDIDATE_SPLIT_RE.split(body) if p.strip()]
    if not parts:
        return leading, [], True
    return leading, parts, len(parts) > 1 or parts[0] in _DELETE_SENTINELS


def looks_like_candidate_pool_replacement(template: str) -> bool:
    """判断一条扩展桥接正则的替换串是否为候选词池或 `[删除]`/`[空]` 哨兵（排除 URL、HTML 标签与 Markdown 链接）。"""
    raw = str(template or "").strip()
    if not raw:
        return False
    if _NON_POOL_URL_OR_HTML_RE.search(raw):
        return False
    _, parts, is_pool = parse_candidate_pool(raw)
    if not is_pool:
        return False
    if len(parts) == 1 and parts[0] in _DELETE_SENTINELS:
        return True
    if len(parts) >= 2 and all(len(p) <= 60 and "\n" not in p for p in parts):
        return True
    return False


class SeededShuffleBagPicker:
    """确定性洗牌袋随机抽选器：同消息内轮换不连续重复，流式多帧零闪烁，跨消息自然多样。"""

    def __init__(self, seed_key: str = "") -> None:
        self._seed_key = str(seed_key or "")
        self._bags: Dict[str, List[str]] = {}
        self._last_picked: Dict[str, Optional[str]] = {}
        self._round: Dict[str, int] = {}

    def pick(self, rule_key: str, template: str) -> str:
        leading, candidates, is_pool = parse_candidate_pool(template)
        if not is_pool:
            if len(candidates) == 1 and candidates[0] in _DELETE_SENTINELS:
                return leading
            return str(template or "")
        if not candidates:
            return leading
        if len(candidates) == 1:
            choice = candidates[0]
            return leading if choice in _DELETE_SENTINELS else f"{leading}{choice}"

        bag_key = f"{rule_key}::{'/'.join(candidates)}"
        bag = self._bags.get(bag_key)
        if not bag:
            round_idx = self._round.get(bag_key, 0)
            self._round[bag_key] = round_idx + 1
            digest = hashlib.sha256(
                f"{self._seed_key}|{bag_key}|{round_idx}".encode("utf-8")
            ).digest()
            rng = random.Random(int.from_bytes(digest[:8], "big"))
            shuffled = list(candidates)
            for i in range(len(shuffled) - 1, 0, -1):
                j = rng.randint(0, i)
                shuffled[i], shuffled[j] = shuffled[j], shuffled[i]
            last = self._last_picked.get(bag_key)
            if last is not None and len(shuffled) > 1 and shuffled[0] == last:
                swap_idx = rng.randint(1, len(shuffled) - 1)
                shuffled[0], shuffled[swap_idx] = shuffled[swap_idx], shuffled[0]
            bag = shuffled
            self._bags[bag_key] = bag

        picked = bag.pop(0)
        self._last_picked[bag_key] = picked
        if picked in _DELETE_SENTINELS:
            return leading
        return f"{leading}{picked}"


def _expand_js_replacement(template: str, match, trim_strings: Sequence[str] = ()) -> str:
    matched_text = match.group(0)
    for t in trim_strings:
        if t:
            matched_text = matched_text.replace(t, "")
    out = template.replace("{{match}}", matched_text)

    def _sub(m: re.Match) -> str:
        num = m.group(1)
        named = m.group(2)
        if num is None and named is None:
            return matched_text
        try:
            if named is not None:
                val = match.group(named)
            else:
                val = match.group(int(num))
        except (IndexError, regex.error):
            return ""
        return val or ""

    return _JS_REPL_REF_RE.sub(_sub, out)


def _is_already_natural(
    matched_text: str,
    match,
    leading_group: str,
    candidates: Sequence[str],
    *,
    category: str = "",
) -> bool:
    natural_cands = [c for c in candidates if c and c not in _DELETE_SENTINELS]
    if not natural_cands:
        return False
    for cand in natural_cands:
        tpl = f"{leading_group}{cand}" if leading_group else cand
        expanded = _expand_js_replacement(tpl, match)
        if expanded == matched_text or cand == matched_text:
            return True
        if category == "nsfw" and len(cand) >= 2 and matched_text.endswith(cand):
            return True
    return False


def _parse_custom_xml_tags(raw: Any) -> List[str]:
    if not isinstance(raw, str) or not raw.strip():
        return []
    out: List[str] = []
    seen: set[str] = set()
    for part in re.split(r"[,，、;；\r\n]+", raw):
        cleaned = re.sub(r"^[<\s/]+|[>\s/]+$", "", part.strip()).strip()
        if not cleaned:
            continue
        for token in cleaned.split():
            tag = re.sub(r"^[</]+|[>/]+$", "", token).strip()
            if not tag or "=" in tag:
                continue
            if not re.fullmatch(r"[a-zA-Z\u4e00-\u9fff_][\w\u4e00-\u9fff.:-]*", tag):
                continue
            low = tag.lower()
            if low not in seen:
                seen.add(low)
                out.append(low)
    return out


def _find_balanced_tag_spans(text: str, tag_names: set[str]) -> List[Tuple[int, int, str]]:
    if not tag_names:
        return []
    spans: List[Tuple[int, int, str]] = []
    stacks: Dict[str, List[int]] = {}
    for m in _XML_TAG_TOKEN_RE.finditer(text):
        is_close = m.group(1) == "/"
        name = m.group(2).lower()
        is_self = m.group(3) == "/"
        if name not in tag_names:
            continue
        start, end = m.start(), m.end()
        if not is_close and is_self:
            spans.append((start, end, "protected"))
            continue
        if is_close:
            stk = stacks.get(name)
            if stk:
                open_start = stk[0]
                stk.pop()
                if not stk:
                    spans.append((open_start, end, "protected"))
        else:
            stacks.setdefault(name, []).append(start)
    return spans


def segment_protected_text(
    text: str,
    *,
    protect_details: bool = True,
    protect_double_corner: bool = True,
    protect_dialogue: bool = True,
    protect_xml: bool = True,
    custom_xml_tags: str = _DEFAULT_CUSTOM_XML_TAGS,
) -> List[Tuple[str, str]]:
    """将正文拆分为 `("text" | "dialogue" | "protected", value)` 片段，精准保护折叠块、XML、代码与人物台词。"""
    if not text:
        return []

    raw_spans: List[Tuple[int, int, str]] = []
    if protect_details:
        raw_spans.extend(_find_balanced_tag_spans(text, {"details"}))
    for m in _CODE_SPAN_RE.finditer(text):
        raw_spans.append((m.start(), m.end(), "protected"))
    raw_spans.extend(_find_balanced_tag_spans(text, set(_FRONTEND_PROTECTED_TAGS)))
    if protect_xml:
        xml_tags = set(_parse_custom_xml_tags(custom_xml_tags))
        if xml_tags:
            raw_spans.extend(_find_balanced_tag_spans(text, xml_tags))
    if protect_double_corner:
        for m in _DOUBLE_CORNER_RE.finditer(text):
            raw_spans.append((m.start(), m.end(), "protected"))
    for m in _HTML_TAG_OR_COMMENT_RE.finditer(text):
        raw_spans.append((m.start(), m.end(), "protected"))
    if protect_dialogue:
        for m in _DIALOGUE_QUOTE_RE.finditer(text):
            raw_spans.append((m.start(), m.end(), "dialogue"))

    accepted: List[Tuple[int, int, str]] = []
    for start, end, kind in raw_spans:
        if end <= start:
            continue
        if any(start < e and end > s for s, e, _ in accepted):
            continue
        accepted.append((start, end, kind))
    accepted.sort(key=lambda item: item[0])

    segments: List[Tuple[str, str]] = []
    cursor = 0
    for start, end, kind in accepted:
        if start > cursor:
            segments.append(("text", text[cursor:start]))
        segments.append((kind, text[start:end]))
        cursor = end
    if cursor < len(text):
        segments.append(("text", text[cursor:]))
    return segments


def _compile_ny_regex(pattern_str: str, flags_str: str = "g"):
    raw = str(pattern_str or "").strip()
    if not raw or len(raw) > 512:
        return None
    flags = str(flags_str or "g")
    body = raw
    if raw.startswith("/"):
        inner, sep, tail = raw[1:].rpartition("/")
        if sep and inner and not (set(tail) - set("gimsuyd")):
            body, flags = inner, tail
    opts = 0
    if "i" in flags:
        opts |= regex.I
    if "m" in flags:
        opts |= regex.M
    if "s" in flags:
        opts |= regex.S
    try:
        return regex.compile(body, opts), ("g" in flags or not raw.startswith("/"))
    except regex.error:
        return None


def apply_candidate_pool_script(
    text: str,
    pattern,
    replacement: str,
    *,
    script_id: str = "",
    script_name: str = "",
    is_global: bool = True,
    trim_strings: Sequence[str] = (),
    apply_to_dialogue: bool = False,
    keep_first: bool = False,
    category: str = "",
    protect_details: bool = True,
    protect_double_corner: bool = True,
    protect_dialogue: bool = True,
    protect_xml: bool = True,
    custom_xml_tags: str = _DEFAULT_CUSTOM_XML_TAGS,
    picker: Optional[SeededShuffleBagPicker] = None,
    seed_key: str = "",
) -> str:
    """对单条候选词池正则执行防误伤 + 洗牌袋随机单项替换。"""
    if not text:
        return text
    active_picker = picker or SeededShuffleBagPicker(
        seed_key=seed_key or text[:48].strip()
    )
    leading, candidates, _ = parse_candidate_pool(replacement)
    rule_key = script_id or script_name or "pool_rx"
    segments = segment_protected_text(
        text,
        protect_details=protect_details,
        protect_double_corner=protect_double_corner,
        protect_dialogue=protect_dialogue,
        protect_xml=protect_xml,
        custom_xml_tags=custom_xml_tags,
    )
    hit_count = 0
    sub_count = 0 if is_global else 1
    out_parts: List[str] = []

    for kind, seg_val in segments:
        if kind == "protected" or (kind == "dialogue" and not apply_to_dialogue):
            out_parts.append(seg_val)
            continue

        def _replace_match(m) -> str:
            nonlocal hit_count
            matched = m.group(0)
            if _is_already_natural(
                matched, m, leading, candidates, category=category
            ):
                return matched
            hit_count += 1
            if keep_first and hit_count == 1:
                return matched
            chosen_tpl = active_picker.pick(rule_key, replacement)
            return _expand_js_replacement(chosen_tpl, m, trim_strings)

        try:
            replaced = pattern.sub(_replace_match, seg_val, count=sub_count, timeout=1.5)
        except TimeoutError:
            replaced = seg_val
        out_parts.append(replaced)

    return "".join(out_parts)


# ---------------------------------------------------------------------------
# Ny八股去除器内置 4 项句式去味规则（It / Ot / Pt / Bt）
# ---------------------------------------------------------------------------

_NEG_PAT_1 = re.compile(
    r"((?:这|那|它|他|她|其|眼神|目光|声音|笑容|动作|语气)?)?(?:并|绝)?不是([^，。；！？\n]{1,36})[，,]\s*"
    r"(?:(?:甚至|也|更)?不是[^，。；！？\n]{1,30}[，,]\s*)*(?:而是|是)([^。；！？\n]+)"
)
_NEG_PAT_2 = re.compile(
    r"((?:这|那|它|他|她)?)?(?:并|绝)?不是([^。！？\n]{1,28})[。.]\s*"
    r"(?:(?:甚至|也)?不是[^。！？\n]{1,25}[，,。.]\s*)*(?:而是|只是|是)([^。！？\n]+)"
)
_NEG_PAT_3 = re.compile(
    r"((?:这|那|它|他|她)?)并非(?:出于|因为)?([^，。；！？\n]{1,36})[，,]\s*(?:而是|是)(?:出于|因为)?([^。；！？\n]+)"
)
_NEG_PAT_4 = re.compile(
    r"与其说是([^，。；！？\n]{1,30})[，,]\s*(?:倒)?不如说是([^。；！？\n]+)"
)
_NEG_PAT_5 = re.compile(
    r"少了几分([^，。；！？\n]{1,20})[，,]\s*多了几分([^。；！？\n]+)"
)
_NEG_PAT_EN_1 = re.compile(
    r"\bIt\s+(?:wasn't|was\s+not|isn't|is\s+not)\s+(?:just\s+|merely\s+)?([^,.;!?\n]{1,45})[,;—-]\s*it\s+(?:was|is)\s+([^.;!?\n]+)",
    re.IGNORECASE,
)
_NEG_PAT_EN_2 = re.compile(
    r"\bNot\s+(?:a\s+|an\s+|just\s+|merely\s+)?([^,.;!?\n—-]{2,35})(?:,\s*but\s+|\s+[—-]\s+)(?:rather\s+)?([a-zA-Z][^.;!?\n]+)"
)
_VERB_HEAD_RE = re.compile(r"^(?:在|因为|出于|为了|想|要|敢|能|会)")


def _apply_negative_parallelism(text: str) -> str:
    def _sub1(m: re.Match) -> str:
        subj = (m.group(1) or "").strip()
        tail = re.sub(r"^是+", "", (m.group(3) or "").strip()).strip()
        if subj:
            if _VERB_HEAD_RE.match(tail) and subj in ("他", "她", "它"):
                return f"{subj}{tail}"
            return f"{subj}是{tail}"
        return f"是{tail}"

    def _sub2(m: re.Match) -> str:
        subj = (m.group(1) or "").strip()
        tail = re.sub(r"^是+", "", (m.group(3) or "").strip()).strip()
        return f"{subj}是{tail}" if subj else f"是{tail}"

    def _sub3(m: re.Match) -> str:
        subj = (m.group(1) or "").strip()
        tail = re.sub(r"^是+", "", (m.group(3) or "").strip()).strip()
        return f"{subj}是{tail}" if subj else tail

    def _sub_en1(m: re.Match) -> str:
        verb = "was" if "was" in m.group(0).lower() else "is"
        return f"It {verb} {m.group(2).strip()}"

    def _sub_en2(m: re.Match) -> str:
        body = m.group(2).strip()
        return body[:1].upper() + body[1:] if body else body

    out = _NEG_PAT_1.sub(_sub1, text)
    out = _NEG_PAT_2.sub(_sub2, out)
    out = _NEG_PAT_3.sub(_sub3, out)
    out = _NEG_PAT_4.sub(lambda m: f"更像是{m.group(2).strip()}", out)
    out = _NEG_PAT_5.sub(lambda m: f"透出几分{m.group(2).strip()}", out)
    out = _NEG_PAT_EN_1.sub(_sub_en1, out)
    out = _NEG_PAT_EN_2.sub(_sub_en2, out)
    return out


def _apply_density_quota(
    segments: List[Tuple[str, str]],
    cfg: Dict[str, Any],
) -> List[Tuple[str, str]]:
    words_raw = str(cfg.get("words") or "")
    words = [w.strip() for w in re.split(r"[,，、\s]+", words_raw) if len(w.strip()) >= 2]
    if not words:
        return segments
    try:
        max_per = max(1, int(cfg.get("maxPerMessage", 2)))
    except (TypeError, ValueError):
        max_per = 2
    pat = re.compile("(" + "|".join(re.escape(w) for w in words) + ")")
    counts: Dict[str, int] = {}

    def _sub(m: re.Match) -> str:
        w = m.group(0)
        c = counts.get(w, 0) + 1
        counts[w] = c
        return w if c <= max_per else ""

    return [
        (kind, pat.sub(_sub, val) if kind == "text" else val)
        for kind, val in segments
    ]


_TELEGRAPHIC_SKIP_HEAD_RE = re.compile(r"^(?:[#*>|-]|\d+\.|<|“|”|\"|「|」|『|』|【|】|\*)")
_TELEGRAPHIC_SKIP_ANY_RE = re.compile(r"[“”\"「」『』<>]")


def _apply_telegraphic_merge(text: str, cfg: Dict[str, Any]) -> str:
    try:
        max_chars = max(2, int(cfg.get("maxChars", 8)))
    except (TypeError, ValueError):
        max_chars = 8
    try:
        min_consec = max(2, int(cfg.get("minConsecutive", 2)))
    except (TypeError, ValueError):
        min_consec = 2
    lines = text.split("\n")
    if len(lines) < min_consec:
        return text

    def _is_short_narration(line: str) -> bool:
        s = line.strip()
        if not s or _TELEGRAPHIC_SKIP_HEAD_RE.match(s) or _TELEGRAPHIC_SKIP_ANY_RE.search(s):
            return False
        if not s.endswith("。"):
            return False
        body = re.sub(r"[。！!？?…]+$", "", s)
        return 2 <= len(body) <= max_chars

    out: List[str] = []
    i = 0
    n = len(lines)
    while i < n:
        if not _is_short_narration(lines[i]):
            out.append(lines[i])
            i += 1
            continue
        group = [lines[i].strip()]
        j = i + 1
        last_idx = i
        while j < n:
            if not lines[j].strip():
                if j + 1 < n and _is_short_narration(lines[j + 1]):
                    group.append(lines[j + 1].strip())
                    last_idx = j + 1
                    j += 2
                    continue
                break
            if _is_short_narration(lines[j]):
                group.append(lines[j].strip())
                last_idx = j
                j += 1
            else:
                break
        if len(group) >= min_consec:
            merged = "".join(
                (re.sub(r"。$", "，", item) if idx < len(group) - 1 else item)
                for idx, item in enumerate(group)
            )
            out.append(merged)
            i = last_idx + 1
        else:
            out.append(lines[i])
            i += 1
    return "\n".join(out)


_ECHO_CN_BASES = (
    r"(?:毕竟[，,]?\s*)?(?:一切才刚刚开始|好戏才刚刚开场|故事才刚刚开始|未来还很长|夜还很长)",
    r"(?:现在[，,]?\s*)?(?:决定权|选择权)(?:交到了|就在)(?:你的|你)(?:手里|手中|手上)",
    r"(?:而这[，,]?\s*)?(?:又是另一个故事了|只有时间能给出答案了?)",
)
_ECHO_CN_SENT_RES = [
    regex.compile(
        rf"(?:^|(?<=[。！!？?…\n]))[ \t]*(?:(?:毕竟|而|只是|不过|然而)[，,]?\s*)?{base}[，,。！!？?… \t]*(?=\r?\n*$)"
    )
    for base in _ECHO_CN_BASES
]
_ECHO_CN_CLAUSE_RES = [
    regex.compile(
        rf"([，,][\s]*(?:(?:毕竟|而|只是|不过)[，,]?\s*)?{base})([。！!？?…]+)[ \t]*(?=\r?\n*$)"
    )
    for base in _ECHO_CN_BASES
]
_ECHO_EN_CLAUSE_RE = re.compile(
    r"(,\s*(?:because\s+|for\s+|as\s+)?(?:the ball is in your court|the choice is yours|the night (?:is|was) still young|(?:it|everything|this) was only just beginning))([.!?]+)[ \t]*(?=\r?\n*$)",
    re.IGNORECASE,
)
_ECHO_EN_SENT_RE = re.compile(
    r"\b(?:The ball is in your court|The choice is yours|The night (?:is|was) still young|Everything is just beginning)[.!? \t]*(?=\r?\n*$)",
    re.IGNORECASE,
)


def _apply_echo_finale_trim(segments: List[Tuple[str, str]]) -> List[Tuple[str, str]]:
    out = list(segments)
    for idx in range(len(out) - 1, -1, -1):
        kind, val = out[idx]
        if kind != "text" or not val.strip():
            continue
        cur = val
        for sent_re, clause_re in zip(_ECHO_CN_SENT_RES, _ECHO_CN_CLAUSE_RES):
            if sent_re.search(cur):
                cur = sent_re.sub("", cur)
                continue
            if clause_re.search(cur):
                cur = clause_re.sub(
                    lambda m: "。" if m.group(2).startswith(("？", "?")) else m.group(2),
                    cur,
                )
        if _ECHO_EN_CLAUSE_RE.search(cur):
            cur = _ECHO_EN_CLAUSE_RE.sub(lambda m: m.group(2), cur)
        else:
            cur = _ECHO_EN_SENT_RE.sub("", cur)
        out[idx] = (kind, cur)
        break
    return out


# ---------------------------------------------------------------------------
# 配置识别与全管线执行入口
# ---------------------------------------------------------------------------

def _is_ny_bagu_blob(obj: Any) -> bool:
    if not isinstance(obj, dict):
        return False
    rx = obj.get("regexRules")
    if not isinstance(rx, list):
        return False
    if any(
        k in obj
        for k in (
            "syntaxRules",
            "protectDialogue",
            "protectDetails",
            "protectDoubleCorner",
            "protectXml",
            "nsfwStyle",
            "mode",
        )
    ):
        return True
    # 兼容仅含 enabled + regexRules（含 pattern/replacement 字段）的精简去八股配置
    return any(
        isinstance(item, dict) and "pattern" in item and "replacement" in item
        for item in rx[:5]
    )


def extract_ny_bagu_configs(settings_obj: Any) -> List[Dict[str, Any]]:
    """从插件 `settings_json` 提取所有 Ny八股去除器风格配置对象。

    即使插件处于停用或 `mode == "review"`（只标出来，我自己点）也会返回其归一化对象，
    以便上层明确识别该插件已由原生引擎接管，不会回退执行残留的旧版 `st_ext_rx_*` 桥接正则。
    """
    if not isinstance(settings_obj, dict):
        return []
    candidates: List[Dict[str, Any]] = []
    if _is_ny_bagu_blob(settings_obj):
        candidates.append(settings_obj)
    for k, v in settings_obj.items():
        if k == "__localStorage":
            continue
        if _is_ny_bagu_blob(v):
            candidates.append(v)

    configs: List[Dict[str, Any]] = []
    for blob in candidates:
        enabled = blob.get("enabled") is not False and blob.get("masterSwitch") is not False
        mode = str(blob.get("mode") or "silent").strip().lower()
        auto_rewrite = enabled and mode != "review"
        raw_rules = blob.get("regexRules") if isinstance(blob.get("regexRules"), list) else []
        rules: List[Dict[str, Any]] = []
        for idx, r in enumerate(raw_rules[:200]):
            if not isinstance(r, dict):
                continue
            if r.get("enabled") is False or r.get("disabled") is True:
                continue
            pat = str(r.get("pattern") or r.get("findRegex") or "").strip()
            if not pat or len(pat) > 512:
                continue
            rules.append(
                {
                    "id": str(r.get("id") or f"ny_rx_{idx + 1}")[:64],
                    "name": str(r.get("name") or r.get("scriptName") or f"规则 {idx + 1}")[:80],
                    "pattern": pat,
                    "flags": str(r.get("flags") or "g")[:10],
                    "replacement": str(
                        r.get("replacement")
                        if r.get("replacement") is not None
                        else (r.get("replaceString") or "")
                    )[:1000],
                    "applyToDialogue": bool(r.get("applyToDialogue", False)),
                    "keepFirst": bool(r.get("keepFirst", False)),
                    "category": str(r.get("category") or "")[:32],
                }
            )
        syntax_rules = (
            dict(blob["syntaxRules"])
            if isinstance(blob.get("syntaxRules"), dict)
            else None
        )
        configs.append(
            {
                "enabled": enabled,
                "mode": mode,
                "autoRewrite": auto_rewrite,
                "protectDetails": blob.get("protectDetails") is not False,
                "protectDoubleCorner": blob.get("protectDoubleCorner") is not False,
                "protectDialogue": blob.get("protectDialogue") is not False,
                "protectXml": blob.get("protectXml") is not False,
                "customXmlTags": str(blob.get("customXmlTags") or _DEFAULT_CUSTOM_XML_TAGS)[:600],
                "syntaxRules": syntax_rules,
                "regexRules": rules,
            }
        )
    return configs


def apply_ny_bagu_cleaner(
    text: str,
    config: Dict[str, Any],
    *,
    streaming: bool = False,
    seed_key: str = "",
) -> str:
    """按 Ny八股去除器真实引擎语义执行文风净化与同义词洗牌袋随机替换。"""
    if not text or not text.strip():
        return text
    if not isinstance(config, dict) or not config.get("autoRewrite", False):
        return text

    segments = segment_protected_text(
        text,
        protect_details=bool(config.get("protectDetails", True)),
        protect_double_corner=bool(config.get("protectDoubleCorner", True)),
        protect_dialogue=bool(config.get("protectDialogue", True)),
        protect_xml=bool(config.get("protectXml", True)),
        custom_xml_tags=str(config.get("customXmlTags") or _DEFAULT_CUSTOM_XML_TAGS),
    )

    syntax = config.get("syntaxRules") if isinstance(config.get("syntaxRules"), dict) else None
    if syntax is not None:
        neg_cfg = syntax.get("negativeParallelism")
        if not isinstance(neg_cfg, dict) or neg_cfg.get("enabled") is not False:
            segments = [
                (k, _apply_negative_parallelism(v) if k == "text" else v)
                for k, v in segments
            ]

    picker = SeededShuffleBagPicker(seed_key=seed_key or text[:48].strip())
    rules = config.get("regexRules") if isinstance(config.get("regexRules"), list) else []

    for rule in rules:
        if not isinstance(rule, dict):
            continue
        compiled = _compile_ny_regex(
            str(rule.get("pattern") or ""),
            str(rule.get("flags") or "g"),
        )
        if not compiled:
            continue
        pattern, is_global = compiled
        rep_tpl = str(rule.get("replacement") or "")
        leading, candidates, _ = parse_candidate_pool(rep_tpl)
        rule_id = str(rule.get("id") or rule.get("name") or "ny_rx")
        apply_to_dialogue = bool(rule.get("applyToDialogue", False))
        keep_first = bool(rule.get("keepFirst", False))
        category = str(rule.get("category") or "")
        hit_count = 0
        sub_count = 0 if is_global else 1

        next_segments: List[Tuple[str, str]] = []
        for kind, seg_val in segments:
            if kind == "protected" or (kind == "dialogue" and not apply_to_dialogue):
                next_segments.append((kind, seg_val))
                continue

            def _sub_match(m) -> str:
                nonlocal hit_count
                matched = m.group(0)
                if _is_already_natural(
                    matched, m, leading, candidates, category=category
                ):
                    return matched
                hit_count += 1
                if keep_first and hit_count == 1:
                    return matched
                chosen_tpl = picker.pick(rule_id, rep_tpl)
                return _expand_js_replacement(chosen_tpl, m)

            try:
                replaced = pattern.sub(_sub_match, seg_val, count=sub_count, timeout=1.2)
            except TimeoutError:
                replaced = seg_val
            next_segments.append((kind, replaced))
        segments = next_segments

    # 以下 3 项句式后处理依赖完整段落与结尾边界，仅在非流式（最终成文 / 历史上下文）阶段执行
    if not streaming and syntax is not None:
        dq_cfg = syntax.get("densityQuota")
        if isinstance(dq_cfg, dict) and dq_cfg.get("enabled") is not False:
            segments = _apply_density_quota(segments, dq_cfg)
        tm_cfg = syntax.get("telegraphicMerge")
        if isinstance(tm_cfg, dict) and tm_cfg.get("enabled") is not False:
            segments = [
                (k, _apply_telegraphic_merge(v, tm_cfg) if k == "text" else v)
                for k, v in segments
            ]
        ef_cfg = syntax.get("echoFinaleTrim")
        if ef_cfg is None or (isinstance(ef_cfg, dict) and ef_cfg.get("enabled") is not False):
            segments = _apply_echo_finale_trim(segments)

    return "".join(val for _, val in segments)
