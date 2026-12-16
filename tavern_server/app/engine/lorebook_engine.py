import regex
from .model_context import estimate_text_tokens
from typing import Any, Dict, List, Set, Tuple


_CONSTANT_PLACEHOLDER_KEYS = {"常驻", "常驻设定", "常驻激活", "常驻触发"}


def _parse_keywords(raw: Any) -> List[str]:
    if isinstance(raw, list):
        items = [str(k).strip() for k in raw]
    else:
        items = [k.strip() for k in str(raw or "").replace("，", ",").split(",")]
    return [k for k in items if k and k not in _CONSTANT_PLACEHOLDER_KEYS]


def _keyword_matches(keyword: str, text: str) -> bool:
    if keyword.startswith("/"):
        pattern, separator, flags = keyword[1:].rpartition("/")
        if separator and flags in ("", "i"):
            if not pattern or len(pattern) > 512:
                return False
            try:
                return regex.search(pattern, text, regex.I if flags else 0,
                                    timeout=0.01) is not None
            except (regex.error, TimeoutError):
                return False
    return keyword.lower() in text.lower()


def _entry_matches_buffer(entry: Dict[str, Any], scan_buffer: str) -> bool:
    """遵循 SillyTavern World Info 关键词触发规则：
    - 主关键词 (keywords / key)：任意命中即触发
    - 可选副关键词 (secondaryKeywords / keysecondary) + selectiveLogic：
      0 = AND ANY（至少命中一个副词）
      1 = NOT ALL（不能全部命中副词）
      2 = NOT ANY（不能命中任一副词）
      3 = AND ALL（必须命中全部副词）
    """
    primary_keys = _parse_keywords(entry.get("keywords") or entry.get("key") or entry.get("keys"))
    if not primary_keys:
        return False
    if not any(_keyword_matches(kw, scan_buffer) for kw in primary_keys):
        return False

    secondary_keys = _parse_keywords(
        entry.get("secondaryKeywords") or entry.get("keysecondary")
    )
    if not secondary_keys:
        return True

    try:
        logic = int(entry.get("selectiveLogic", 0) or 0)
    except (TypeError, ValueError):
        logic = 0
    excluded = [kw[1:] for kw in secondary_keys if kw.startswith("!") and len(kw) > 1]
    if any(_keyword_matches(word, scan_buffer) for word in excluded):
        return False
    hits = [_keyword_matches(kw, scan_buffer) for kw in secondary_keys if not kw.startswith("!")]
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


def _entry_order(entry: Dict[str, Any], fallback_idx: int) -> Tuple[int, int]:
    raw_order = entry.get("order", entry.get("insertion_order", 100))
    try:
        order_val = int(raw_order)
    except Exception:
        order_val = 100
    return (-int(entry.get("bookPriority", 0)), order_val, fallback_idx)


def resolve_lorebook_zones(
    all_entries: List[Dict[str, Any]],
    recent_messages_text: str,
    max_recursion_depth: int = 2,
    max_static_chars: int = 5000,
    max_dynamic_chars: int = 3500,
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
       - 仅当最近对话或已激活词条命中其关键词（支持最多 2 层递归连锁触发）时才加载，注入于动态上下文区。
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
    book_usage = {}
    def admit(entry, content):
        if "bookId" not in entry:
            return True
        book = entry["bookId"]
        tokens = estimate_text_tokens(content)
        if book_usage.get(book, 0) + tokens > entry.get("tokenBudget", 2048):
            return False
        book_usage[book] = book_usage.get(book, 0) + tokens
        return True
    scan_buffer = ""

    for _, entry in static_candidates:
        content = str(entry.get("content") or "").strip()
        if used_static + len(content) > max_static_chars or not admit(entry, content):
            continue
        static_selected.append(entry)
        used_static += len(content)
        scan_buffer += "\n" + content

    # 2. 动态区：基于最近对话 + 静态区内容进行关键词匹配与递归激活
    activated_dynamic_indices: Set[int] = set()
    for _ in range(max_recursion_depth + 1):
        next_contents = []
        for orig_idx, entry in dynamic_candidates:
            if orig_idx in activated_dynamic_indices:
                continue
            source = recent_messages_text if history is None else "\n".join(
                m["content"] for m in history[-entry.get("scanDepth", 8):])
            if entry.get("recursive", True):
                source += "\n" + scan_buffer
            if _entry_matches_buffer(entry, source):
                activated_dynamic_indices.add(orig_idx)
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
        if used_dynamic + len(content) > max_dynamic_chars or not admit(entry, content):
            continue
        dynamic_selected.append(entry)
        used_dynamic += len(content)

    return {
        "static": static_selected,
        "dynamic": dynamic_selected,
    }


def _first_matched_keyword(entry: Dict[str, Any], text: str) -> str:
    primary_keys = _parse_keywords(entry.get("keywords") or entry.get("key") or entry.get("keys"))
    for kw in primary_keys:
        if _keyword_matches(kw, text):
            return kw
    return primary_keys[0] if primary_keys else "关键词触发"


def summarize_lorebook_hits(
    static_entries: List[Dict[str, Any]],
    dynamic_entries: List[Dict[str, Any]],
    recent_text: str,
) -> List[Dict[str, Any]]:
    """生成可供前端展示的世界书实时命中透视摘要列表。"""
    hits: List[Dict[str, Any]] = []
    for zone, items in (("static", static_entries), ("dynamic", dynamic_entries)):
        for e in items:
            content = str(e.get("content") or "").strip()
            title = str(e.get("title") or "未命名设定").strip()[:80]
            book_title = str(e.get("bookTitle") or "").strip()[:60]
            kw = "常驻加载" if zone == "static" else _first_matched_keyword(e, recent_text)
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
    max_total_chars: int = 6000,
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
    max_static_chars: int = 5000,
    max_dynamic_chars: int = 3500,
    token_budget: int = 2048,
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
        if used_static + len(content) > max_static_chars:
            skipped_entries.append({
                **_entry_meta(entry, orig_idx, "static", "常驻加载", 0),
                "reason": "超出静态区字符上限",
            })
            continue
        if used_tokens + tokens > token_budget:
            skipped_entries.append({
                **_entry_meta(entry, orig_idx, "static", "常驻加载", 0),
                "reason": "超出世界书 Token 预算",
            })
            continue
        used_static += len(content)
        used_tokens += tokens
        scan_buffer += "\n" + content
        matched_entries.append(_entry_meta(entry, orig_idx, "static", "常驻加载", 0))

    activated_dynamic: Dict[int, Tuple[int, str]] = {}
    for depth in range(max_recursion_depth + 1):
        next_contents: List[str] = []
        current_buffer = recent_messages_text + ("\n" + scan_buffer if scan_buffer else "")
        for orig_idx, entry in dynamic_candidates:
            if orig_idx in activated_dynamic:
                continue
            source = current_buffer if entry.get("recursive", True) else recent_messages_text
            if _entry_matches_buffer(entry, source):
                kw = _first_matched_keyword(entry, source)
                activated_dynamic[orig_idx] = (depth, kw)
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
        if used_dynamic + len(content) > max_dynamic_chars:
            skipped_entries.append({
                **_entry_meta(entry, orig_idx, "dynamic", kw, depth),
                "reason": "超出动态区字符上限",
            })
            continue
        if used_tokens + tokens > token_budget:
            skipped_entries.append({
                **_entry_meta(entry, orig_idx, "dynamic", kw, depth),
                "reason": "超出世界书 Token 预算",
            })
            continue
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
