import regex
from .model_context import estimate_text_tokens
from typing import Any, Dict, List, Optional, Set, Tuple


_CONSTANT_PLACEHOLDER_KEYS = {"常驻", "常驻设定", "常驻激活", "常驻触发"}
DEFAULT_WORLDBOOK_TOKEN_BUDGET = 16384
MAX_WORLDBOOK_TOKEN_BUDGET = 131072
DEFAULT_MAX_STATIC_CHARS = 32000
DEFAULT_MAX_DYNAMIC_CHARS = 32000


def _pick_first_non_empty(entry: Dict[str, Any], fields: Tuple[str, ...]) -> Any:
    for field in fields:
        val = entry.get(field)
        if val not in (None, "", []):
            return val
    return ""


def _parse_keywords(raw: Any) -> List[str]:
    if isinstance(raw, list):
        items = [str(k).strip() for k in raw]
    else:
        items = [k.strip() for k in str(raw or "").replace("，", ",").split(",")]
    return [k for k in items if k and k not in _CONSTANT_PLACEHOLDER_KEYS]


def _keyword_matches(
    keyword: str,
    text: str,
    *,
    case_sensitive: bool = False,
    match_whole_words: bool = False,
) -> bool:
    if keyword.startswith("/"):
        pattern, separator, flags = keyword[1:].rpartition("/")
        if separator and set(flags) <= set("gimsu"):
            if not pattern or len(pattern) > 512:
                return False
            re_flags = 0
            if "i" in flags:
                re_flags |= regex.I
            if "m" in flags:
                re_flags |= regex.M
            if "s" in flags:
                re_flags |= regex.S
            try:
                return regex.search(pattern, text, re_flags, timeout=0.01) is not None
            except (regex.error, TimeoutError):
                return False
    if match_whole_words and any(ord(c) < 128 and c.isalnum() for c in keyword):
        left = r"(?<![A-Za-z0-9_])" if (ord(keyword[0]) < 128 and (keyword[0].isalnum() or keyword[0] == "_")) else ""
        right = r"(?![A-Za-z0-9_])" if (ord(keyword[-1]) < 128 and (keyword[-1].isalnum() or keyword[-1] == "_")) else ""
        try:
            return (
                regex.search(
                    left + regex.escape(keyword) + right,
                    text,
                    0 if case_sensitive else regex.I,
                    timeout=0.01,
                )
                is not None
            )
        except (regex.error, TimeoutError):
            return False
    if case_sensitive:
        return keyword in text
    return keyword.lower() in text.lower()


def _effective_scan_depth(entry: Dict[str, Any]) -> int:
    raw = entry.get("entryScanDepth")
    if raw is None:
        raw = entry.get("scanDepth", 8)
    try:
        val = int(raw)
    except (TypeError, ValueError):
        return 8
    return max(0, val)


def _entry_ignores_budget(entry: Dict[str, Any]) -> bool:
    return bool(entry.get("ignoreBudget"))


def _entry_token_budget(entry: Dict[str, Any]) -> int:
    if "tokenBudget" not in entry or entry.get("tokenBudget") is None:
        return DEFAULT_WORLDBOOK_TOKEN_BUDGET
    try:
        return int(entry["tokenBudget"])
    except (TypeError, ValueError):
        return DEFAULT_WORLDBOOK_TOKEN_BUDGET


def _entry_matches_buffer(entry: Dict[str, Any], scan_buffer: str) -> bool:
    """遵循 SillyTavern World Info 关键词触发规则：
    - 主关键词 (keywords / key / keys)：任意命中即触发
    - 可选副关键词 (secondaryKeywords / secondary_keys / keysecondary) + selectiveLogic：
      0 = AND ANY（至少命中一个副词）
      1 = NOT ALL（不能全部命中副词）
      2 = NOT ANY（不能命中任一副词）
      3 = AND ALL（必须命中全部副词）
    - 支持 caseSensitive / matchWholeWords / selective=False / useProbability(probability<=0)
    """
    if entry.get("useProbability") is True:
        try:
            if float(entry.get("probability", 100)) <= 0:
                return False
        except (TypeError, ValueError):
            pass

    case_sensitive = entry.get("caseSensitive") is True
    match_whole_words = entry.get("matchWholeWords") is True

    primary_keys = _parse_keywords(
        _pick_first_non_empty(entry, ("keywords", "key", "keys"))
    )
    if not primary_keys:
        return False
    if not any(
        _keyword_matches(
            kw,
            scan_buffer,
            case_sensitive=case_sensitive,
            match_whole_words=match_whole_words,
        )
        for kw in primary_keys
    ):
        return False

    if entry.get("selective") is False:
        return True

    secondary_keys = _parse_keywords(
        _pick_first_non_empty(entry, ("secondaryKeywords", "secondary_keys", "keysecondary"))
    )
    if not secondary_keys:
        return True

    try:
        logic = int(entry.get("selectiveLogic", 0) or 0)
    except (TypeError, ValueError):
        logic = 0
    excluded = [kw[1:] for kw in secondary_keys if kw.startswith("!") and len(kw) > 1]
    if any(
        _keyword_matches(
            word,
            scan_buffer,
            case_sensitive=case_sensitive,
            match_whole_words=match_whole_words,
        )
        for word in excluded
    ):
        return False
    hits = [
        _keyword_matches(
            kw,
            scan_buffer,
            case_sensitive=case_sensitive,
            match_whole_words=match_whole_words,
        )
        for kw in secondary_keys
        if not kw.startswith("!")
    ]
    if not hits:
        return True
    if logic == 0:
        return any(hits)
    if logic == 1:
        return not all(hits)
    if logic == 2:
        return not any(hits)
    if logic == 3:
        return all(hits)
    return any(hits)


def _entry_order(entry: Dict[str, Any], fallback_idx: int) -> Tuple[int, int, int]:
    raw_order = entry.get("order", entry.get("insertion_order", 100))
    try:
        order_val = int(raw_order)
    except Exception:
        order_val = 100
    return (-int(entry.get("bookPriority", 0)), order_val, fallback_idx)


def _recursion_delay_depth(entry: Dict[str, Any]) -> int:
    raw = entry.get("delayUntilRecursion")
    if raw is True:
        return 1
    if isinstance(raw, int) and not isinstance(raw, bool) and raw > 0:
        return raw
    return 0


def resolve_lorebook_zones(
    all_entries: List[Dict[str, Any]],
    recent_messages_text: str,
    max_recursion_depth: int = 3,
    max_static_chars: int = DEFAULT_MAX_STATIC_CHARS,
    max_dynamic_chars: int = DEFAULT_MAX_DYNAMIC_CHARS,
    history=None,
) -> Dict[str, List[Dict[str, Any]]]:
    """酒馆双区世界书解析引擎（Static 静态区 vs Dynamic 动态按需触发区）。

    规则：
    1. 静态区（Static Zone / 常驻加载）：
       - 书级策略 bookLoadMode == "constant" 的全部启用词条，或
       - 书级策略 bookLoadMode == "hybrid" 且词条本身 isConstant == True（蓝灯常驻）的词条。
       - 按确定性顺序放入 System Prompt 静态前缀，跨轮次稳定不变以最大化 Prompt Cache 命中率。
    2. 动态区（Dynamic Zone / 关键词按需加载）：
       - 书级策略 bookLoadMode == "selective" 的全部启用词条，或
       - 书级策略 bookLoadMode == "hybrid" 且词条本身 isConstant == False（绿灯触发）的词条。
       - 仅当最近对话或已激活词条命中其关键词（支持递归连锁触发）时才加载，注入于动态上下文区。
    3. 完整遵循 SillyTavern 预算与递归标志：
       - tokenBudget <= 0 表示该书不限额；
       - ignoreBudget=True（无视回复限额）不受单书预算与分区字符上限裁剪；
       - excludeRecursion=True（不可递归）仅扫描对话历史，不被其他词条正文触发；
       - preventRecursion=True（防止进一步递归）自身内容不进入递归扫描缓冲区；
       - delayUntilRecursion（延迟到递归）仅在递归轮次触发。
    """
    if not all_entries:
        return {"static": [], "dynamic": []}

    static_candidates: List[Tuple[int, Dict[str, Any]]] = []
    dynamic_candidates: List[Tuple[int, Dict[str, Any]]] = []

    priorities = {}
    for entry in all_entries:
        title = str(entry.get("title") or "").strip()
        if title and "bookPriority" in entry and entry.get("enabled") is not False and not entry.get("disable") and str(entry.get("content") or "").strip():
            priorities[title] = max(priorities.get(title, 0), entry["bookPriority"])

    for idx, entry in enumerate(all_entries):
        if entry.get("enabled") is False or entry.get("disable") is True:
            continue
        content = str(entry.get("content") or "").strip()
        if not content:
            continue

        title = str(entry.get("title") or "").strip()
        if "bookPriority" in entry and entry["bookPriority"] < priorities.get(title, 0):
            continue

        book_mode = str(entry.get("bookLoadMode") or "hybrid").strip().lower()
        is_constant_entry = bool(entry.get("isConstant") or entry.get("constant"))

        if book_mode == "constant":
            static_candidates.append((idx, entry))
        elif book_mode == "selective":
            dynamic_candidates.append((idx, entry))
        else:
            # hybrid（酒馆标准混合模式：蓝灯常驻进静态区，绿灯按关键词进动态区）
            if is_constant_entry:
                static_candidates.append((idx, entry))
            else:
                dynamic_candidates.append((idx, entry))

    # 1. 静态区：按 (order, idx) 稳定排序并按静态区预算裁剪
    static_candidates.sort(key=lambda pair: _entry_order(pair[1], pair[0]))
    static_selected: List[Dict[str, Any]] = []
    used_static = 0
    book_usage: Dict[Any, int] = {}

    def admit(entry: Dict[str, Any], content: str) -> bool:
        if _entry_ignores_budget(entry):
            return True
        if "bookId" not in entry:
            return True
        budget = _entry_token_budget(entry)
        if budget <= 0:
            return True
        book = entry["bookId"]
        tokens = estimate_text_tokens(content)
        if book_usage.get(book, 0) + tokens > budget:
            return False
        book_usage[book] = book_usage.get(book, 0) + tokens
        return True

    scan_buffer = ""

    for _, entry in static_candidates:
        content = str(entry.get("content") or "").strip()
        ignores_budget = _entry_ignores_budget(entry)
        if (not ignores_budget and used_static + len(content) > max_static_chars) or not admit(entry, content):
            continue
        static_selected.append(entry)
        if not ignores_budget:
            used_static += len(content)
        if not bool(entry.get("preventRecursion")):
            scan_buffer += "\n" + content

    # 2. 动态区：基于最近对话 + 静态区内容进行关键词匹配与递归激活
    activated_dynamic_indices: Set[int] = set()
    for depth in range(max_recursion_depth + 1):
        next_contents: List[str] = []
        for orig_idx, entry in dynamic_candidates:
            if orig_idx in activated_dynamic_indices:
                continue
            min_depth = _recursion_delay_depth(entry)
            if depth < min_depth:
                continue
            if history is None:
                base_source = recent_messages_text
            else:
                sd = _effective_scan_depth(entry)
                base_source = (
                    ""
                    if sd <= 0
                    else "\n".join(str(m.get("content") or "") for m in history[-sd:])
                )
            allow_rec = entry.get("recursive", True) is not False and not bool(entry.get("excludeRecursion"))
            source = (base_source + "\n" + scan_buffer) if (allow_rec and scan_buffer) else base_source
            if _entry_matches_buffer(entry, source):
                activated_dynamic_indices.add(orig_idx)
                if not bool(entry.get("preventRecursion")):
                    next_contents.append(str(entry.get("content") or ""))
        if not next_contents:
            break
        scan_buffer += "\n" + "\n".join(next_contents)

    dynamic_matched = [
        (orig_idx, entry)
        for orig_idx, entry in dynamic_candidates
        if orig_idx in activated_dynamic_indices
    ]
    dynamic_matched.sort(key=lambda pair: _entry_order(pair[1], pair[0]))

    dynamic_selected: List[Dict[str, Any]] = []
    used_dynamic = 0
    for _, entry in dynamic_matched:
        content = str(entry.get("content") or "").strip()
        ignores_budget = _entry_ignores_budget(entry)
        if (not ignores_budget and used_dynamic + len(content) > max_dynamic_chars) or not admit(entry, content):
            continue
        dynamic_selected.append(entry)
        if not ignores_budget:
            used_dynamic += len(content)

    return {
        "static": static_selected,
        "dynamic": dynamic_selected,
    }


def _first_matched_keyword(
    entry: Dict[str, Any],
    text: str,
    fallback_text: str = "",
) -> str:
    case_sensitive = entry.get("caseSensitive") is True
    match_whole_words = entry.get("matchWholeWords") is True
    primary_keys = _parse_keywords(
        _pick_first_non_empty(entry, ("keywords", "key", "keys"))
    )
    for kw in primary_keys:
        if _keyword_matches(
            kw, text, case_sensitive=case_sensitive, match_whole_words=match_whole_words
        ):
            return kw
    if fallback_text:
        for kw in primary_keys:
            if _keyword_matches(
                kw,
                fallback_text,
                case_sensitive=case_sensitive,
                match_whole_words=match_whole_words,
            ):
                return kw
    return primary_keys[0] if primary_keys else "关键词触发"


def summarize_lorebook_hits(
    static_entries: List[Dict[str, Any]],
    dynamic_entries: List[Dict[str, Any]],
    recent_text: str,
) -> List[Dict[str, Any]]:
    """生成可供前端展示的世界书实时命中透视摘要列表。"""
    recursion_corpus = "\n".join(
        str(e.get("content") or "")
        for e in (*static_entries, *dynamic_entries)
        if not bool(e.get("preventRecursion"))
    )
    hits: List[Dict[str, Any]] = []
    for zone, items in (("static", static_entries), ("dynamic", dynamic_entries)):
        for e in items:
            content = str(e.get("content") or "").strip()
            title = str(e.get("title") or "未命名设定").strip()[:80]
            book_title = str(e.get("bookTitle") or "").strip()[:60]
            kw = (
                "常驻加载"
                if zone == "static"
                else _first_matched_keyword(e, recent_text, fallback_text=recursion_corpus)
            )
            hits.append(
                {
                    "title": title,
                    "bookTitle": book_title,
                    "zone": zone,
                    "matchedKeyword": kw[:60],
                    "tokens": int(estimate_text_tokens(content)),
                    "excerpt": content[:180],
                }
            )
    return hits


def activate_lorebook_entries(
    all_entries: List[Dict[str, Any]],
    recent_messages_text: str,
    max_recursion_depth: int = 2,
    max_total_chars: int = 24000,
) -> List[Dict[str, Any]]:
    """兼容旧版调用接口：合并返回静态区与动态区激活词条。"""
    zones = resolve_lorebook_zones(
        all_entries=all_entries,
        recent_messages_text=recent_messages_text,
        max_recursion_depth=max_recursion_depth,
        max_static_chars=max_total_chars,
        max_dynamic_chars=max_total_chars,
    )
    combined = zones["static"] + zones["dynamic"]
    selected: List[Dict[str, Any]] = []
    used = 0
    for entry in combined:
        content = str(entry.get("content") or "").strip()
        if used + len(content) > max_total_chars:
            continue
        selected.append(entry)
        used += len(content)
    return selected


def simulate_lorebook_entries(
    all_entries: List[Dict[str, Any]],
    recent_messages_text: str,
    max_recursion_depth: int = 2,
    max_static_chars: int = DEFAULT_MAX_STATIC_CHARS,
    max_dynamic_chars: int = DEFAULT_MAX_DYNAMIC_CHARS,
    token_budget: int = DEFAULT_WORLDBOOK_TOKEN_BUDGET,
) -> Dict[str, Any]:
    """世界书触发模拟器（Dry-Run）：返回命中词条、触发关键词、递归深度、分区与 Token 预算占用。"""
    if not all_entries:
        return {
            "matchedEntries": [],
            "skippedEntries": [],
            "staticCount": 0,
            "dynamicCount": 0,
            "totalEntries": 0,
            "estimatedTokens": 0,
            "tokenBudget": token_budget,
            "staticChars": 0,
            "maxStaticChars": max_static_chars,
            "dynamicChars": 0,
            "maxDynamicChars": max_dynamic_chars,
        }

    static_candidates: List[Tuple[int, Dict[str, Any]]] = []
    dynamic_candidates: List[Tuple[int, Dict[str, Any]]] = []

    for idx, entry in enumerate(all_entries):
        if entry.get("enabled") is False or entry.get("disable") is True:
            continue
        content = str(entry.get("content") or "").strip()
        if not content:
            continue
        book_mode = str(entry.get("bookLoadMode") or "hybrid").strip().lower()
        is_constant_entry = bool(entry.get("isConstant") or entry.get("constant"))
        if book_mode == "constant":
            static_candidates.append((idx, entry))
        elif book_mode == "selective":
            dynamic_candidates.append((idx, entry))
        else:
            if is_constant_entry:
                static_candidates.append((idx, entry))
            else:
                dynamic_candidates.append((idx, entry))

    static_candidates.sort(key=lambda pair: _entry_order(pair[1], pair[0]))

    matched_entries: List[Dict[str, Any]] = []
    skipped_entries: List[Dict[str, Any]] = []
    used_static = 0
    used_tokens = 0
    scan_buffer = ""
    unlimited_budget = token_budget <= 0

    def _entry_meta(entry: Dict[str, Any], idx: int, zone: str, kw: str, depth: int) -> Dict[str, Any]:
        content = str(entry.get("content") or "").strip()
        return {
            "id": str(entry.get("id") or f"entry_{idx + 1}"),
            "title": str(entry.get("title") or "未命名设定").strip()[:80],
            "zone": zone,
            "matchedKeyword": kw[:60],
            "recursionDepth": depth,
            "tokens": int(estimate_text_tokens(content)),
            "chars": len(content),
            "order": int(entry.get("order", entry.get("insertion_order", 100)) or 100),
            "excerpt": content[:180],
        }

    for orig_idx, entry in static_candidates:
        content = str(entry.get("content") or "").strip()
        tokens = int(estimate_text_tokens(content))
        ignores_budget = _entry_ignores_budget(entry)
        if not ignores_budget and used_static + len(content) > max_static_chars:
            skipped_entries.append({
                **_entry_meta(entry, orig_idx, "static", "常驻加载", 0),
                "reason": "超出静态区字符上限",
            })
            continue
        if not ignores_budget and not unlimited_budget and used_tokens + tokens > token_budget:
            skipped_entries.append({
                **_entry_meta(entry, orig_idx, "static", "常驻加载", 0),
                "reason": "超出世界书 Token 预算",
            })
            continue
        if not ignores_budget:
            used_static += len(content)
            used_tokens += tokens
        if not bool(entry.get("preventRecursion")):
            scan_buffer += "\n" + content
        matched_entries.append(_entry_meta(entry, orig_idx, "static", "常驻加载", 0))

    activated_dynamic: Dict[int, Tuple[int, str]] = {}
    for depth in range(max_recursion_depth + 1):
        next_contents: List[str] = []
        current_buffer = recent_messages_text + ("\n" + scan_buffer if scan_buffer else "")
        for orig_idx, entry in dynamic_candidates:
            if orig_idx in activated_dynamic:
                continue
            if depth < _recursion_delay_depth(entry):
                continue
            allow_rec = entry.get("recursive", True) is not False and not bool(entry.get("excludeRecursion"))
            source = current_buffer if allow_rec else recent_messages_text
            if _entry_matches_buffer(entry, source):
                kw = _first_matched_keyword(entry, source)
                activated_dynamic[orig_idx] = (depth, kw)
                if not bool(entry.get("preventRecursion")):
                    next_contents.append(str(entry.get("content") or ""))
        if not next_contents:
            break
        scan_buffer += "\n" + "\n".join(next_contents)

    dynamic_matched = [
        (orig_idx, entry)
        for orig_idx, entry in dynamic_candidates
        if orig_idx in activated_dynamic
    ]
    dynamic_matched.sort(key=lambda pair: _entry_order(pair[1], pair[0]))

    used_dynamic = 0
    static_count = len(matched_entries)
    dynamic_count = 0
    for orig_idx, entry in dynamic_matched:
        content = str(entry.get("content") or "").strip()
        tokens = int(estimate_text_tokens(content))
        depth, kw = activated_dynamic[orig_idx]
        ignores_budget = _entry_ignores_budget(entry)
        if not ignores_budget and used_dynamic + len(content) > max_dynamic_chars:
            skipped_entries.append({
                **_entry_meta(entry, orig_idx, "dynamic", kw, depth),
                "reason": "超出动态区字符上限",
            })
            continue
        if not ignores_budget and not unlimited_budget and used_tokens + tokens > token_budget:
            skipped_entries.append({
                **_entry_meta(entry, orig_idx, "dynamic", kw, depth),
                "reason": "超出世界书 Token 预算",
            })
            continue
        if not ignores_budget:
            used_dynamic += len(content)
            used_tokens += tokens
        dynamic_count += 1
        matched_entries.append(_entry_meta(entry, orig_idx, "dynamic", kw, depth))

    return {
        "matchedEntries": matched_entries,
        "skippedEntries": skipped_entries,
        "staticCount": static_count,
        "dynamicCount": dynamic_count,
        "totalEntries": len(all_entries),
        "estimatedTokens": used_tokens,
        "tokenBudget": token_budget,
        "staticChars": used_static,
        "maxStaticChars": max_static_chars,
        "dynamicChars": used_dynamic,
        "maxDynamicChars": max_dynamic_chars,
    }
