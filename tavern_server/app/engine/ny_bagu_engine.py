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
import json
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


def _apply_negative_parallelism(
    text: str,
    hits_out: Optional[List[Dict[str, str]]] = None,
) -> str:
    def _record(before: str, after: str) -> str:
        if hits_out is not None and before != after:
            hits_out.append(
                {
                    "type": "syntax",
                    "ruleId": "negativeParallelism",
                    "ruleName": "否定排比去味",
                    "before": before[:120],
                    "after": after[:120],
                }
            )
        return after

    def _sub1(m: re.Match) -> str:
        subj = (m.group(1) or "").strip()
        tail = re.sub(r"^是+", "", (m.group(3) or "").strip()).strip()
        if subj:
            if _VERB_HEAD_RE.match(tail) and subj in ("他", "她", "它"):
                return _record(m.group(0), f"{subj}{tail}")
            return _record(m.group(0), f"{subj}是{tail}")
        return _record(m.group(0), f"是{tail}")

    def _sub2(m: re.Match) -> str:
        subj = (m.group(1) or "").strip()
        tail = re.sub(r"^是+", "", (m.group(3) or "").strip()).strip()
        return _record(m.group(0), f"{subj}是{tail}" if subj else f"是{tail}")

    def _sub3(m: re.Match) -> str:
        subj = (m.group(1) or "").strip()
        tail = re.sub(r"^是+", "", (m.group(3) or "").strip()).strip()
        return _record(m.group(0), f"{subj}是{tail}" if subj else tail)

    def _sub_en1(m: re.Match) -> str:
        verb = "was" if "was" in m.group(0).lower() else "is"
        return _record(m.group(0), f"It {verb} {m.group(2).strip()}")

    def _sub_en2(m: re.Match) -> str:
        body = m.group(2).strip()
        out_val = body[:1].upper() + body[1:] if body else body
        return _record(m.group(0), out_val)

    out = _NEG_PAT_1.sub(_sub1, text)
    out = _NEG_PAT_2.sub(_sub2, out)
    out = _NEG_PAT_3.sub(_sub3, out)
    out = _NEG_PAT_4.sub(
        lambda m: _record(m.group(0), f"更像是{m.group(2).strip()}"), out
    )
    out = _NEG_PAT_5.sub(
        lambda m: _record(m.group(0), f"透出几分{m.group(2).strip()}"), out
    )
    out = _NEG_PAT_EN_1.sub(_sub_en1, out)
    out = _NEG_PAT_EN_2.sub(_sub_en2, out)
    return out


def _apply_density_quota(
    segments: List[Tuple[str, str]],
    cfg: Dict[str, Any],
    hits_out: Optional[List[Dict[str, str]]] = None,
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
        if c <= max_per:
            return w
        if hits_out is not None:
            hits_out.append(
                {
                    "type": "syntax",
                    "ruleId": "densityQuota",
                    "ruleName": "高频词限额",
                    "before": w[:80],
                    "after": "",
                }
            )
        return ""

    return [
        (kind, pat.sub(_sub, val) if kind == "text" else val)
        for kind, val in segments
    ]


_TELEGRAPHIC_SKIP_HEAD_RE = re.compile(r"^(?:[#*>|-]|\d+\.|<|“|”|\"|「|」|『|』|【|】|\*)")
_TELEGRAPHIC_SKIP_ANY_RE = re.compile(r"[“”\"「」『』<>]")


def _apply_telegraphic_merge(
    text: str,
    cfg: Dict[str, Any],
    hits_out: Optional[List[Dict[str, str]]] = None,
) -> str:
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
            if hits_out is not None:
                hits_out.append(
                    {
                        "type": "syntax",
                        "ruleId": "telegraphicMerge",
                        "ruleName": "碎短句合并",
                        "before": " / ".join(group)[:120],
                        "after": merged[:120],
                    }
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


def _apply_echo_finale_trim(
    segments: List[Tuple[str, str]],
    hits_out: Optional[List[Dict[str, str]]] = None,
) -> List[Tuple[str, str]]:
    out = list(segments)
    for idx in range(len(out) - 1, -1, -1):
        kind, val = out[idx]
        if kind != "text" or not val.strip():
            continue
        cur = val

        def _record_trim(before_text: str, after_text: str) -> str:
            if hits_out is not None and before_text.strip() != after_text.strip():
                hits_out.append(
                    {
                        "type": "syntax",
                        "ruleId": "echoFinaleTrim",
                        "ruleName": "结尾升华裁除",
                        "before": before_text.strip()[:120],
                        "after": after_text.strip()[:40],
                    }
                )
            return after_text

        for sent_re, clause_re in zip(_ECHO_CN_SENT_RES, _ECHO_CN_CLAUSE_RES):
            if sent_re.search(cur):
                cur = sent_re.sub(lambda m: _record_trim(m.group(0), ""), cur)
                continue
            if clause_re.search(cur):
                cur = clause_re.sub(
                    lambda m: _record_trim(
                        m.group(0),
                        "。" if m.group(2).startswith(("？", "?")) else m.group(2),
                    ),
                    cur,
                )
        if _ECHO_EN_CLAUSE_RE.search(cur):
            cur = _ECHO_EN_CLAUSE_RE.sub(
                lambda m: _record_trim(m.group(0), m.group(2)), cur
            )
        else:
            cur = _ECHO_EN_SENT_RE.sub(
                lambda m: _record_trim(m.group(0), ""), cur
            )
        out[idx] = (kind, cur)
        break
    return out


# ---------------------------------------------------------------------------
# 配置识别、JS 默认规则兜底提取与全管线执行入口
# ---------------------------------------------------------------------------

_DEFAULT_NY_SYNTAX_RULES: Dict[str, Any] = {
    "negativeParallelism": {"enabled": True},
    "densityQuota": {
        "enabled": True,
        "maxPerMessage": 2,
        "words": "一丝, 仿佛, 宛如, 如同, 微微, 轻轻, 缓缓, 淡淡, 隐隐, 莫名",
    },
    "telegraphicMerge": {"enabled": True, "maxChars": 8, "minConsecutive": 2},
    "echoFinaleTrim": {"enabled": True},
}
_NY_JS_DEFAULT_CACHE: Dict[str, Optional[Dict[str, Any]]] = {}
_NY_JS_KEY_RE = re.compile(r"""\b(?:const|let|var)\s+[A-Za-z_$]\w*\s*=\s*["'](Ny-bagu-remover|ny-bagu-remover)["']""")
_NY_JS_FIELD_STR_RE = {
    k: re.compile(rf'(?:^|[,{{\s]){k}\s*:\s*"((?:\\.|[^"\\])*)"')
    for k in ("id", "name", "pattern", "flags", "replacement", "category")
}
_NY_JS_FIELD_BOOL_RE = {
    k: re.compile(rf'(?:^|[,{{\s]){k}\s*:\s*(true|false|!0|!1)\b')
    for k in ("enabled", "applyToDialogue", "keepFirst")
}


def _decode_js_str_literal(raw: str) -> str:
    try:
        return json.loads('"' + raw + '"')
    except Exception:
        return raw


def _parse_js_bool(raw: str) -> bool:
    return raw in ("true", "!0")


def extract_default_ny_bagu_config_from_js(
    js_text: str,
    *,
    plugin_id: str = "",
    plugin_name: str = "",
) -> Optional[Dict[str, Any]]:
    """当用户刚安装/启用 Ny八股去除器、尚未打开沙盒触发首次保存导致 settings_json 为空时，
    直接从插件自身的 index.js 静态解析默认规则集，实现真正零配置开箱即用。
    """
    if not js_text or len(js_text) < 200:
        return None
    if "Ny-bagu-remover" not in js_text and "negativeParallelism" not in js_text:
        return None

    cache_key = hashlib.sha256(js_text.encode("utf-8", errors="ignore")).hexdigest()[:20]
    cached = _NY_JS_DEFAULT_CACHE.get(cache_key)
    if cached is not None or cache_key in _NY_JS_DEFAULT_CACHE:
        if cached is None:
            return None
        return {
            **cached,
            "pluginId": plugin_id,
            "pluginName": plugin_name or cached.get("pluginName") or "Ny八股去除器",
        }

    m_key = _NY_JS_KEY_RE.search(js_text)
    settings_key = m_key.group(1) if m_key else "Ny-bagu-remover"

    # 定位内置规则数组（如 ie=[{id:...,pattern:...,replacement:...}] 或 regexRules:[...]）
    rules: List[Dict[str, Any]] = []
    seen_ids: set[str] = set()
    for arr_match in re.finditer(r'(?:[A-Za-z_$]\w*\s*=\s*|regexRules\s*:\s*)\[\s*\{', js_text):
        start_bracket = js_text.find("[", arr_match.start())
        if start_bracket == -1:
            continue
        depth = 0
        in_str: Optional[str] = None
        escaped = False
        end_bracket = -1
        scan_limit = min(len(js_text), start_bracket + 180000)
        for i in range(start_bracket, scan_limit):
            ch = js_text[i]
            if in_str is not None:
                if escaped:
                    escaped = False
                elif ch == "\\":
                    escaped = True
                elif ch == in_str:
                    in_str = None
                continue
            if ch in ('"', "'"):
                in_str = ch
                continue
            if ch == "[":
                depth += 1
            elif ch == "]":
                depth -= 1
                if depth == 0:
                    end_bracket = i + 1
                    break
        if end_bracket == -1:
            continue
        arr_src = js_text[start_bracket:end_bracket]
        if "pattern:" not in arr_src or "replacement:" not in arr_src:
            continue

        # 提取每个单层对象字面量 { ... }
        obj_depth = 0
        obj_start = -1
        in_str = None
        escaped = False
        for i, ch in enumerate(arr_src):
            if in_str is not None:
                if escaped:
                    escaped = False
                elif ch == "\\":
                    escaped = True
                elif ch == in_str:
                    in_str = None
                continue
            if ch in ('"', "'"):
                in_str = ch
                continue
            if ch == "{":
                if obj_depth == 0:
                    obj_start = i
                obj_depth += 1
            elif ch == "}":
                obj_depth -= 1
                if obj_depth == 0 and obj_start != -1:
                    obj_src = arr_src[obj_start : i + 1]
                    obj_start = -1
                    m_pat = _NY_JS_FIELD_STR_RE["pattern"].search(obj_src)
                    m_rep = _NY_JS_FIELD_STR_RE["replacement"].search(obj_src)
                    if not m_pat or not m_rep:
                        continue
                    m_en = _NY_JS_FIELD_BOOL_RE["enabled"].search(obj_src)
                    if m_en and not _parse_js_bool(m_en.group(1)):
                        continue
                    m_id = _NY_JS_FIELD_STR_RE["id"].search(obj_src)
                    rid = _decode_js_str_literal(m_id.group(1)) if m_id else f"ny_def_{len(rules) + 1}"
                    if rid in seen_ids:
                        continue
                    seen_ids.add(rid)
                    m_name = _NY_JS_FIELD_STR_RE["name"].search(obj_src)
                    m_flags = _NY_JS_FIELD_STR_RE["flags"].search(obj_src)
                    m_cat = _NY_JS_FIELD_STR_RE["category"].search(obj_src)
                    m_dial = _NY_JS_FIELD_BOOL_RE["applyToDialogue"].search(obj_src)
                    m_kf = _NY_JS_FIELD_BOOL_RE["keepFirst"].search(obj_src)
                    pat_val = _decode_js_str_literal(m_pat.group(1)).strip()
                    if not pat_val or len(pat_val) > 512:
                        continue
                    rules.append(
                        {
                            "id": rid[:64],
                            "name": (_decode_js_str_literal(m_name.group(1)) if m_name else rid)[:80],
                            "pattern": pat_val,
                            "flags": (_decode_js_str_literal(m_flags.group(1)) if m_flags else "g")[:10],
                            "replacement": _decode_js_str_literal(m_rep.group(1))[:1000],
                            "applyToDialogue": bool(m_dial and _parse_js_bool(m_dial.group(1))),
                            "keepFirst": bool(m_kf and _parse_js_bool(m_kf.group(1))),
                            "category": (_decode_js_str_literal(m_cat.group(1)) if m_cat else "")[:32],
                        }
                    )
        if len(rules) >= 5:
            break

    if not rules:
        if len(_NY_JS_DEFAULT_CACHE) >= 32:
            _NY_JS_DEFAULT_CACHE.clear()
        _NY_JS_DEFAULT_CACHE[cache_key] = None
        return None

    built = {
        "pluginId": plugin_id,
        "pluginName": plugin_name or "Ny八股去除器",
        "settingsKey": settings_key,
        "enabled": True,
        "mode": "silent",
        "autoRewrite": True,
        "keepOriginal": True,
        "protectDetails": True,
        "protectDoubleCorner": True,
        "protectDialogue": True,
        "protectXml": True,
        "customXmlTags": _DEFAULT_CUSTOM_XML_TAGS,
        "syntaxRules": {k: dict(v) for k, v in _DEFAULT_NY_SYNTAX_RULES.items()},
        "regexRules": rules[:200],
    }
    if len(_NY_JS_DEFAULT_CACHE) >= 32:
        _NY_JS_DEFAULT_CACHE.clear()
    _NY_JS_DEFAULT_CACHE[cache_key] = built
    return dict(built)


def synthesize_ny_bagu_config_from_bridged_regex(
    regex_rules: Sequence[Dict[str, Any]],
    *,
    plugin_id: str = "",
    plugin_name: str = "",
    settings_key: str = "Ny-bagu-remover",
) -> Optional[Dict[str, Any]]:
    """兜底兼容：若插件尚未同步 settings_json 但 hooks_json 中已桥接了至少 2 条去八股候选池正则，
    则自动合成为原生 Ny八股配置，确保照常产出底稿报告、每条消息提示胶囊与统计数据。
    """
    bridged = [
        r
        for r in (regex_rules or ())
        if isinstance(r, dict)
        and not r.get("disabled")
        and str(r.get("id") or "").startswith("st_ext_rx_")
    ]
    pool_count = sum(
        1
        for r in bridged
        if r.get("candidatePool")
        or looks_like_candidate_pool_replacement(str(r.get("replaceString") or ""))
    )
    if pool_count < 2:
        return None
    converted: List[Dict[str, Any]] = []
    for idx, r in enumerate(bridged[:200]):
        pat = str(r.get("findRegex") or "").strip()
        if not pat or len(pat) > 512:
            continue
        converted.append(
            {
                "id": str(r.get("id") or f"ny_br_{idx + 1}")[:64],
                "name": str(r.get("scriptName") or f"规则 {idx + 1}")[:80],
                "pattern": pat,
                "flags": "g",
                "replacement": str(r.get("replaceString") or "")[:1000],
                "applyToDialogue": bool(r.get("applyToDialogue", False)),
                "keepFirst": bool(r.get("keepFirst", False)),
                "category": str(r.get("category") or "")[:32],
            }
        )
    if not converted:
        return None
    return {
        "pluginId": plugin_id,
        "pluginName": plugin_name or "去八股插件",
        "settingsKey": settings_key,
        "enabled": True,
        "mode": "silent",
        "autoRewrite": True,
        "keepOriginal": True,
        "protectDetails": True,
        "protectDoubleCorner": True,
        "protectDialogue": True,
        "protectXml": True,
        "customXmlTags": _DEFAULT_CUSTOM_XML_TAGS,
        "syntaxRules": {k: dict(v) for k, v in _DEFAULT_NY_SYNTAX_RULES.items()},
        "regexRules": converted,
    }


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


def extract_ny_bagu_configs(
    settings_obj: Any,
    *,
    plugin_id: str = "",
    plugin_name: str = "",
) -> List[Dict[str, Any]]:
    """从插件 `settings_json` 提取所有 Ny八股去除器风格配置对象。

    即使插件处于停用或 `mode == "review"`（只标出来，我自己点）也会返回其归一化对象，
    以便上层明确识别该插件已由原生引擎接管，不会回退执行残留的旧版 `st_ext_rx_*` 桥接正则。
    """
    if not isinstance(settings_obj, dict):
        return []
    candidates: List[Tuple[str, Dict[str, Any]]] = []
    if _is_ny_bagu_blob(settings_obj):
        candidates.append(("", settings_obj))
    for k, v in settings_obj.items():
        if k == "__localStorage":
            continue
        if _is_ny_bagu_blob(v):
            candidates.append((str(k), v))

    configs: List[Dict[str, Any]] = []
    for settings_key, blob in candidates:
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
                "pluginId": plugin_id,
                "pluginName": plugin_name or "Ny八股去除器",
                "settingsKey": settings_key or "Ny-bagu-remover",
                "enabled": enabled,
                "mode": mode,
                "autoRewrite": auto_rewrite,
                "keepOriginal": blob.get("keepOriginal") is not False,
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


def apply_ny_bagu_cleaner_detailed(
    text: str,
    config: Dict[str, Any],
    *,
    streaming: bool = False,
    seed_key: str = "",
    dry_run: bool = False,
) -> Dict[str, Any]:
    """按 Ny八股去除器真实引擎语义执行文风净化与同义词洗牌袋随机替换，并记录全部命中明细。"""
    base_res = {
        "outputText": text,
        "cleanedText": text,
        "originalText": text,
        "changed": False,
        "applied": False,
        "hits": [],
        "totalHits": 0,
        "regexHits": 0,
        "syntaxHits": 0,
    }
    if not text or not text.strip():
        return base_res
    if not isinstance(config, dict) or not config.get("enabled", True):
        return base_res
    if not dry_run and not config.get("autoRewrite", False):
        return base_res

    hits: List[Dict[str, str]] = []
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
                (k, _apply_negative_parallelism(v, hits) if k == "text" else v)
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
        rule_name = str(rule.get("name") or rule_id)[:60]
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
                replaced_val = _expand_js_replacement(chosen_tpl, m)
                if replaced_val != matched:
                    hits.append(
                        {
                            "type": "regex",
                            "ruleId": rule_id[:64],
                            "ruleName": rule_name,
                            "before": matched[:80],
                            "after": replaced_val[:80],
                        }
                    )
                return replaced_val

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
            segments = _apply_density_quota(segments, dq_cfg, hits)
        tm_cfg = syntax.get("telegraphicMerge")
        if isinstance(tm_cfg, dict) and tm_cfg.get("enabled") is not False:
            segments = [
                (k, _apply_telegraphic_merge(v, tm_cfg, hits) if k == "text" else v)
                for k, v in segments
            ]
        ef_cfg = syntax.get("echoFinaleTrim")
        if ef_cfg is None or (isinstance(ef_cfg, dict) and ef_cfg.get("enabled") is not False):
            segments = _apply_echo_finale_trim(segments, hits)

    cleaned_text = "".join(val for _, val in segments)
    changed = cleaned_text != text
    regex_hits = sum(1 for h in hits if h.get("type") == "regex")
    syntax_hits = sum(1 for h in hits if h.get("type") == "syntax")
    return {
        "outputText": text if dry_run else cleaned_text,
        "cleanedText": cleaned_text,
        "originalText": text,
        "changed": changed,
        "applied": changed and not dry_run,
        "hits": hits[:40],
        "totalHits": len(hits),
        "regexHits": regex_hits,
        "syntaxHits": syntax_hits,
    }


def apply_ny_bagu_cleaner(
    text: str,
    config: Dict[str, Any],
    *,
    streaming: bool = False,
    seed_key: str = "",
) -> str:
    """按 Ny八股去除器真实引擎语义执行文风净化与同义词洗牌袋随机替换（返回纯文本）。"""
    return str(
        apply_ny_bagu_cleaner_detailed(
            text,
            config,
            streaming=streaming,
            seed_key=seed_key,
            dry_run=False,
        )["outputText"]
    )


def run_ny_bagu_pipeline(
    text: str,
    configs: Sequence[Dict[str, Any]],
    *,
    seed_key: str = "",
) -> Tuple[str, Optional[Dict[str, Any]], List[Dict[str, Any]]]:
    """在单条 AI 回复落库前执行全部启用的 Ny八股配置，返回 `(final_prose, clean_report, stats_increments)`。"""
    if not text or not text.strip() or not configs:
        return text, None, []

    original_text = text
    working_text = text
    all_hits: List[Dict[str, str]] = []
    total_hits = 0
    total_regex = 0
    total_syntax = 0
    stats_increments: List[Dict[str, Any]] = []
    primary_cfg: Optional[Dict[str, Any]] = None
    any_applied = False
    any_review_changed = False
    review_preview_text = text

    for cfg in configs:
        if not isinstance(cfg, dict) or not cfg.get("enabled", True):
            continue
        is_review = str(cfg.get("mode") or "silent").strip().lower() == "review"
        res = apply_ny_bagu_cleaner_detailed(
            working_text,
            cfg,
            streaming=False,
            seed_key=seed_key,
            dry_run=is_review,
        )
        if not res["changed"] or res["totalHits"] <= 0:
            continue
        if primary_cfg is None:
            primary_cfg = cfg
        total_hits += int(res["totalHits"])
        total_regex += int(res["regexHits"])
        total_syntax += int(res["syntaxHits"])
        for h in res["hits"]:
            if len(all_hits) < 40:
                all_hits.append(h)
        if is_review:
            any_review_changed = True
            review_preview_text = str(res["cleanedText"])
        else:
            any_applied = True
            working_text = str(res["cleanedText"])
            review_preview_text = working_text
            pid = str(cfg.get("pluginId") or "").strip()
            if pid:
                stats_increments.append(
                    {
                        "pluginId": pid,
                        "settingsKey": str(cfg.get("settingsKey") or "Ny-bagu-remover"),
                        "messagesDelta": 1,
                        "totalHits": int(res["totalHits"]),
                        "regexHits": int(res["regexHits"]),
                        "syntaxHits": int(res["syntaxHits"]),
                    }
                )

    if total_hits <= 0 or primary_cfg is None:
        return working_text, None, stats_increments

    effective_mode = "silent" if any_applied else ("review" if any_review_changed else "silent")
    keep_original = bool(primary_cfg.get("keepOriginal", True)) or effective_mode == "review"
    cleaned_snapshot = working_text if any_applied else review_preview_text

    report: Dict[str, Any] = {
        "pluginId": str(primary_cfg.get("pluginId") or ""),
        "pluginName": str(primary_cfg.get("pluginName") or "Ny八股去除器"),
        "settingsKey": str(primary_cfg.get("settingsKey") or "Ny-bagu-remover"),
        "mode": effective_mode,
        "keepOriginal": keep_original,
        "restored": not any_applied,
        "statsCounted": any_applied,
        "totalHits": total_hits,
        "regexHits": total_regex,
        "syntaxHits": total_syntax,
        "originalText": original_text[:32000] if keep_original else "",
        "cleanedText": cleaned_snapshot[:32000] if keep_original else "",
        "hits": all_hits,
    }
    return working_text, report, stats_increments


_STAT_COUNTER_KEYS = (
    "totalMessagesProcessed",
    "totalHitsCleaned",
    "syntaxHits",
    "regexHits",
)


def increment_ny_bagu_plugin_stats(db, stats_increments: Sequence[Dict[str, Any]]) -> None:
    """将后端真实执行的去八股次数原子累加回 UserPlugin.settings_json[key]['stats']，
    使插件自身的「效果统计」面板实时展示真实数字而非 0/0/0/0。
    """
    if not stats_increments:
        return
    import json
    from datetime import datetime, timezone
    from ..models.entities import UserPlugin

    for inc in stats_increments:
        pid = str(inc.get("pluginId") or "").strip()
        if not pid:
            continue
        plugin = db.get(UserPlugin, pid)
        if plugin is None:
            continue
        try:
            settings_obj = json.loads(plugin.settings_json or "{}")
            if not isinstance(settings_obj, dict):
                settings_obj = {}
        except Exception:
            settings_obj = {}

        s_key = str(inc.get("settingsKey") or "Ny-bagu-remover").strip() or "Ny-bagu-remover"
        target_blob = settings_obj.get(s_key)
        if not isinstance(target_blob, dict):
            # 若此前已存有任意去八股对象则复用该 key，否则新建标准 Ny-bagu-remover 槽位
            existing_key = next(
                (k for k, v in settings_obj.items() if k != "__localStorage" and _is_ny_bagu_blob(v)),
                None,
            )
            if existing_key is not None:
                s_key = existing_key
                target_blob = settings_obj[existing_key]
            else:
                target_blob = {}
                settings_obj[s_key] = target_blob

        stats = target_blob.get("stats")
        if not isinstance(stats, dict):
            stats = {}
            target_blob["stats"] = stats

        stats["totalMessagesProcessed"] = int(stats.get("totalMessagesProcessed") or 0) + int(
            inc.get("messagesDelta") or 1
        )
        stats["totalHitsCleaned"] = int(stats.get("totalHitsCleaned") or 0) + int(
            inc.get("totalHits") or 0
        )
        stats["syntaxHits"] = int(stats.get("syntaxHits") or 0) + int(
            inc.get("syntaxHits") or 0
        )
        stats["regexHits"] = int(stats.get("regexHits") or 0) + int(
            inc.get("regexHits") or 0
        )
        plugin.settings_json = json.dumps(settings_obj, ensure_ascii=False)
        plugin.updated_at = datetime.now(timezone.utc)


def merge_protected_ny_bagu_stats(
    old_settings: Any,
    new_settings: Any,
) -> Any:
    """在沙盒 PUT /state 写回 settings 时，保护服务端已累计的去八股统计数据，
    防止保活沙盒内陈旧的 0/0/0/0 覆盖真实统计。
    """
    if not isinstance(old_settings, dict) or not isinstance(new_settings, dict):
        return new_settings
    merged = dict(new_settings)
    for k, old_val in old_settings.items():
        if k == "__localStorage" or not isinstance(old_val, dict):
            continue
        old_stats = old_val.get("stats")
        if not isinstance(old_stats, dict) or not any(sk in old_stats for sk in _STAT_COUNTER_KEYS):
            continue
        inc_val = merged.get(k)
        if not isinstance(inc_val, dict):
            continue
        inc_copy = dict(inc_val)
        inc_stats = dict(inc_copy.get("stats")) if isinstance(inc_copy.get("stats"), dict) else {}
        for sk in _STAT_COUNTER_KEYS:
            try:
                ov = int(old_stats.get(sk) or 0)
            except (TypeError, ValueError):
                ov = 0
            try:
                nv = int(inc_stats.get(sk) or 0)
            except (TypeError, ValueError):
                nv = 0
            inc_stats[sk] = max(ov, nv)
        inc_copy["stats"] = inc_stats
        merged[k] = inc_copy
    return merged
