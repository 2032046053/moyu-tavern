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
    agent_selected_keys: Optional[Set[str]] = None,
    agent_managed_keys: Optional[Set[str]] = None,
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

    def _book_scope_key(entry: Dict[str, Any]) -> str:
        bid = entry.get("bookId")
        if bid not in (None, ""):
            return str(bid)
        return "__default_book__"

    def _find_matched_message_offset(entry: Dict[str, Any], msgs: List[Dict[str, Any]]) -> Tuple[Optional[int], str]:
        """从最新消息往前定位真实命中关键词的消息偏移（0=最新条，1=前一条…）与命中词。"""
        for rev_idx, msg in enumerate(reversed(msgs)):
            m_txt = str(msg.get("content") or "")
            if not m_txt:
                continue
            if _entry_matches_buffer(entry, m_txt):
                return rev_idx, _first_matched_keyword(entry, m_txt)
        joined = "\n".join(str(m.get("content") or "") for m in msgs)
        return None, _first_matched_keyword(entry, joined)

    # 递归扫描缓冲区按书隔离：book_key -> [(source_title, source_content), ...]
    # 铁律：静态常驻词条（蓝灯，如世界观总览/背景介绍）默认绝不灌入动态递归缓冲区，
    # 杜绝“正文里一个关键词没出现，却被常驻词条正文像多米诺骨牌一样把整本世界书全炸出来”的远古 Bug！
    # （仅当单条静态词条显式声明 allowStaticRecursion=True 时才允许参与同书递归。）
    book_rec_sources: Dict[str, List[Tuple[str, str]]] = {}

    for _, entry in static_candidates:
        content = str(entry.get("content") or "").strip()
        ignores_budget = _entry_ignores_budget(entry)
        if (not ignores_budget and used_static + len(content) > max_static_chars) or not admit(entry, content):
            continue
        static_selected.append(entry)
        if not ignores_budget:
            used_static += len(content)
        if (
            bool(entry.get("allowStaticRecursion"))
            and entry.get("recursive", True) is not False
            and not bool(entry.get("preventRecursion"))
        ):
            bkey = _book_scope_key(entry)
            book_rec_sources.setdefault(bkey, []).append(
                (str(entry.get("title") or "常驻设定").strip()[:80], content)
            )

    # 2. 动态区：depth=0 仅基于对话正文关键词匹配；depth>=1 仅由上一轮同书新激活的动态词条正文触发递归
    # 若启用了 P2 原生 AI 语义世界书（agent_selected_keys is not None），
    # 处于 agent_managed_keys 内的绿灯条目改由语义决策精准放行，未接管条目仍沿用原生关键词触发。
    activated_dynamic_indices: Set[int] = set()
    activation_meta: Dict[int, Dict[str, Any]] = {}
    managed_set = agent_managed_keys or set()

    def _entry_composite_key(entry: Dict[str, Any]) -> str:
        bid = str(entry.get("bookId") or "embedded").strip() or "embedded"
        eid = str(entry.get("id") or entry.get("title") or "").strip()
        return f"{bid}::{eid}"

    if agent_selected_keys is not None:
        for orig_idx, entry in dynamic_candidates:
            ekey = _entry_composite_key(entry)
            if ekey in agent_selected_keys:
                activated_dynamic_indices.add(orig_idx)
                activation_meta[orig_idx] = {
                    "_agentActivated": True,
                    "_triggerMode": "agent",
                    "_matchedKeyword": "AI语义唤醒",
                    "_recursionDepth": 0,
                    "_triggeredByTitle": "",
                    "_matchedMessageOffset": None,
                }
                if entry.get("recursive", True) is not False and not bool(entry.get("preventRecursion")):
                    bkey = _book_scope_key(entry)
                    book_rec_sources.setdefault(bkey, []).append(
                        (str(entry.get("title") or "设定").strip()[:80], str(entry.get("content") or ""))
                    )

    for depth in range(max_recursion_depth + 1):
        next_rec_sources: Dict[str, List[Tuple[str, str]]] = {}
        for orig_idx, entry in dynamic_candidates:
            if orig_idx in activated_dynamic_indices:
                continue
            if agent_selected_keys is not None and _entry_composite_key(entry) in managed_set:
                # 已被 Agent 语义接管但本轮未选中的条目，不再走关键词扫描
                continue
            min_depth = _recursion_delay_depth(entry)
            if depth < min_depth:
                continue

            bkey = _book_scope_key(entry)
            allow_rec = entry.get("recursive", True) is not False and not bool(entry.get("excludeRecursion"))
            book_sources = book_rec_sources.get(bkey) or []

            if depth == 0:
                # 第 0 轮严格只扫描对话正文（不混入常驻世界书正文，彻底杜绝零关键词误炸！）
                # 仅当存在显式 allowStaticRecursion 的静态词条且允许递归时，才允许其参与
                if history is None:
                    base_msgs = None
                    base_source = recent_messages_text
                else:
                    sd = _effective_scan_depth(entry)
                    base_msgs = [] if sd <= 0 else list(history[-sd:])
                    base_source = "\n".join(str(m.get("content") or "") for m in base_msgs)

                matched_direct = bool(base_source) and _entry_matches_buffer(entry, base_source)
                matched_via_static_optin = False
                trigger_title = ""
                matched_kw = ""
                msg_offset: Optional[int] = None

                if matched_direct:
                    if base_msgs is not None:
                        msg_offset, matched_kw = _find_matched_message_offset(entry, base_msgs)
                    else:
                        matched_kw = _first_matched_keyword(entry, base_source)
                elif allow_rec and book_sources:
                    rec_buf = "\n".join(txt for _, txt in book_sources)
                    combined = (base_source + "\n" + rec_buf) if base_source else rec_buf
                    if _entry_matches_buffer(entry, combined):
                        matched_via_static_optin = True
                        for st_title, st_txt in book_sources:
                            if _entry_matches_buffer(entry, st_txt):
                                trigger_title = st_title
                                matched_kw = _first_matched_keyword(entry, st_txt)
                                break
                        if not matched_kw:
                            trigger_title = book_sources[0][0]
                            matched_kw = _first_matched_keyword(entry, combined)

                if matched_direct or matched_via_static_optin:
                    activated_dynamic_indices.add(orig_idx)
                    activation_meta[orig_idx] = {
                        "_agentActivated": False,
                        "_triggerMode": "recursion" if matched_via_static_optin else "direct",
                        "_matchedKeyword": matched_kw,
                        "_recursionDepth": 1 if matched_via_static_optin else 0,
                        "_triggeredByTitle": trigger_title,
                        "_matchedMessageOffset": msg_offset,
                    }
                    if entry.get("recursive", True) is not False and not bool(entry.get("preventRecursion")):
                        next_rec_sources.setdefault(bkey, []).append(
                            (str(entry.get("title") or "设定").strip()[:80], str(entry.get("content") or ""))
                        )
            else:
                # 递归轮次（depth >= 1）：仅扫描同书已激活词条进入的递归缓冲区，绝不跨书串台，
                # 也绝不在无递归源时重复扫历史造成误命中。
                if not allow_rec or not book_sources:
                    continue
                rec_buf = "\n".join(txt for _, txt in book_sources)
                if history is None:
                    base_source = recent_messages_text
                else:
                    sd = _effective_scan_depth(entry)
                    base_source = (
                        ""
                        if sd <= 0
                        else "\n".join(str(m.get("content") or "") for m in history[-sd:])
                    )
                combined_rec = (base_source + "\n" + rec_buf) if base_source else rec_buf
                if _entry_matches_buffer(entry, combined_rec):
                    trigger_title = ""
                    matched_kw = ""
                    for src_title, src_txt in book_sources:
                        if _entry_matches_buffer(entry, src_txt):
                            trigger_title = src_title
                            matched_kw = _first_matched_keyword(entry, src_txt)
                            break
                    if not trigger_title:
                        # 副关键词跨越正文与递归缓冲区共同满足时，优先从递归缓冲区取源标题
                        for src_title, src_txt in book_sources:
                            kw_try = _first_matched_keyword(entry, src_txt, fallback_text="")
                            if kw_try and _keyword_matches(
                                kw_try,
                                src_txt,
                                case_sensitive=entry.get("caseSensitive") is True,
                                match_whole_words=entry.get("matchWholeWords") is True,
                            ):
                                trigger_title = src_title
                                matched_kw = kw_try
                                break
                        if not trigger_title:
                            trigger_title = book_sources[-1][0]
                        if not matched_kw:
                            matched_kw = _first_matched_keyword(entry, combined_rec)
                    activated_dynamic_indices.add(orig_idx)
                    activation_meta[orig_idx] = {
                        "_agentActivated": False,
                        "_triggerMode": "recursion",
                        "_matchedKeyword": matched_kw,
                        "_recursionDepth": depth,
                        "_triggeredByTitle": trigger_title,
                        "_matchedMessageOffset": None,
                    }
                    if entry.get("recursive", True) is not False and not bool(entry.get("preventRecursion")):
                        next_rec_sources.setdefault(bkey, []).append(
                            (str(entry.get("title") or "设定").strip()[:80], str(entry.get("content") or ""))
                        )

        if not next_rec_sources:
            if depth == 0 and any(book_rec_sources.values()):
                continue
            break
        for bk, items_list in next_rec_sources.items():
            book_rec_sources.setdefault(bk, []).extend(items_list)

    dynamic_matched = [
        (
            orig_idx,
            {**entry, **(activation_meta.get(orig_idx) or {})},
        )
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
    """生成可供前端展示的世界书实时命中透视摘要列表（带精确触发来源：本轮正文 / 前第N条历史 / 递归自某词条 / AI语义）。"""
    recursion_corpus = "\n".join(
        str(e.get("content") or "")
        for e in dynamic_entries
        if not bool(e.get("preventRecursion"))
    )
    hits: List[Dict[str, Any]] = []
    for zone, items in (("static", static_entries), ("dynamic", dynamic_entries)):
        for e in items:
            content = str(e.get("content") or "").strip()
            title = str(e.get("title") or "未命名设定").strip()[:80]
            book_title = str(e.get("bookTitle") or "").strip()[:60]
            if zone == "static":
                trigger_mode = "static"
                kw = "常驻加载"
                rec_depth = 0
                triggered_by = ""
                msg_offset = None
                source_label = "常驻设定"
            elif e.get("_agentActivated") or e.get("_triggerMode") == "agent":
                trigger_mode = "agent"
                kw = "AI语义唤醒"
                rec_depth = 0
                triggered_by = ""
                msg_offset = None
                source_label = "AI 语义世界书"
            else:
                trigger_mode = str(e.get("_triggerMode") or "direct")
                rec_depth = int(e.get("_recursionDepth") or 0)
                triggered_by = str(e.get("_triggeredByTitle") or "").strip()[:80]
                msg_offset = e.get("_matchedMessageOffset")
                kw = str(e.get("_matchedKeyword") or "").strip() or _first_matched_keyword(
                    e, recent_text, fallback_text=recursion_corpus
                )
                if trigger_mode == "recursion" or rec_depth > 0:
                    trigger_mode = "recursion"
                    source_label = (
                        f"递归自《{triggered_by}》"
                        if triggered_by
                        else f"第 {max(1, rec_depth)} 层递归唤醒"
                    )
                elif isinstance(msg_offset, int):
                    if msg_offset == 0:
                        source_label = "最新发言正文"
                    elif msg_offset == 1:
                        source_label = "上一条正文"
                    else:
                        source_label = f"前第 {msg_offset + 1} 条历史正文"
                else:
                    source_label = "近期对话正文"

            hits.append(
                {
                    "title": title,
                    "bookTitle": book_title,
                    "zone": zone,
                    "matchedKeyword": kw[:60],
                    "triggerMode": trigger_mode,
                    "recursionDepth": rec_depth,
                    "triggeredBy": triggered_by,
                    "matchedMessageOffset": msg_offset,
                    "triggerSource": source_label,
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
        if bool(entry.get("allowStaticRecursion")) and not bool(entry.get("preventRecursion")):
            scan_buffer += "\n" + content
        matched_entries.append(_entry_meta(entry, orig_idx, "static", "常驻加载", 0))

    activated_dynamic: Dict[int, Tuple[int, str]] = {}
    for depth in range(max_recursion_depth + 1):
        next_contents: List[str] = []
        if depth == 0:
            current_buffer = recent_messages_text + ("\n" + scan_buffer if scan_buffer else "")
        else:
            if not scan_buffer:
                break
            current_buffer = recent_messages_text + "\n" + scan_buffer
        for orig_idx, entry in dynamic_candidates:
            if orig_idx in activated_dynamic:
                continue
            if depth < _recursion_delay_depth(entry):
                continue
            allow_rec = entry.get("recursive", True) is not False and not bool(entry.get("excludeRecursion"))
            if depth > 0 and not allow_rec:
                continue
            source = current_buffer if (allow_rec and (depth > 0 or scan_buffer)) else recent_messages_text
            if source and _entry_matches_buffer(entry, source):
                kw = _first_matched_keyword(entry, source)
                activated_dynamic[orig_idx] = (depth, kw)
                if entry.get("recursive", True) is not False and not bool(entry.get("preventRecursion")):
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


def _validate_regex_keyword(keyword: str) -> Optional[str]:
    if not keyword.startswith("/"):
        return None
    pattern, separator, flags = keyword[1:].rpartition("/")
    if not separator:
        return None
    if set(flags) - set("gimsu"):
        return f"包含不支持的正则标志「{flags}」（仅支持 g/i/m/s/u）"
    if not pattern:
        return "正则表达式内容为空"
    if len(pattern) > 512:
        return "正则表达式长度超过 512 字符限制，将被引擎跳过"
    re_flags = 0
    if "i" in flags:
        re_flags |= regex.I
    if "m" in flags:
        re_flags |= regex.M
    if "s" in flags:
        re_flags |= regex.S
    try:
        regex.compile(pattern, re_flags)
    except regex.error as exc:
        return f"正则语法错误：{exc}"
    return None


def diagnose_lorebook_entries(
    all_entries: List[Dict[str, Any]],
    *,
    book_load_mode: str = "hybrid",
    token_budget: int = DEFAULT_WORLDBOOK_TOKEN_BUDGET,
    scan_depth: int = 8,
    recursive: bool = True,
    max_recursion_depth: int = 3,
    max_static_chars: int = DEFAULT_MAX_STATIC_CHARS,
    max_dynamic_chars: int = DEFAULT_MAX_DYNAMIC_CHARS,
    recent_messages_text: str = "",
    history: Optional[List[Dict[str, str]]] = None,
    preset_slots: Optional[Dict[str, Any]] = None,
) -> Dict[str, Any]:
    """世界书全面体检与加载检测引擎：
    1. 静态规则审计：空正文、无效正则、绿灯缺关键词、重复标题/ID、副词过滤陷阱、递归死链；
    2. 预算容量分析：计算常驻/动态 Token 分布、Top 超大单条，提前预警会被预算裁剪或挤压的词条；
    3. 实况加载检测（当传入最近对话或会话历史时）：精准给出本轮实际命中词条、跳过词条与预设槽位状态。
    """
    mode = str(book_load_mode or "hybrid").strip().lower()
    if mode not in ("hybrid", "constant", "selective"):
        mode = "hybrid"

    issues: List[Dict[str, Any]] = []
    seen_ids: Dict[str, int] = {}
    seen_titles: Dict[str, List[str]] = {}
    heavy_entries: List[Dict[str, Any]] = []

    enabled_count = 0
    disabled_count = 0
    static_count = 0
    dynamic_count = 0
    static_tokens = 0
    dynamic_tokens = 0
    static_chars = 0
    ignore_budget_count = 0
    exclude_recursion_count = 0
    prevent_recursion_count = 0
    delay_recursion_count = 0

    max_entry_tokens = 0
    max_entry_title = ""
    max_entry_id = ""

    unlimited_budget = int(token_budget) <= 0
    effective_budget = int(token_budget)

    def _add_issue(
        severity: str,
        code: str,
        title: str,
        detail: str,
        suggestion: str,
        *,
        entry_id: str = "",
        entry_title: str = "",
    ) -> None:
        issues.append(
            {
                "severity": severity,
                "code": code,
                "title": title,
                "detail": detail,
                "suggestion": suggestion,
                "entryId": entry_id,
                "entryTitle": entry_title,
            }
        )

    if not all_entries:
        _add_issue(
            "error",
            "empty_worldbook",
            "世界书暂无任何词条",
            "当前世界书词条列表为空，绑定到会话后不会向模型注入任何世界观设定。",
            "点击「新增词条」添加至少一条常驻或关键词触发设定。",
        )

    for idx, raw_entry in enumerate(all_entries):
        if not isinstance(raw_entry, dict):
            continue
        entry_id = str(raw_entry.get("id") or f"entry_{idx + 1}").strip()
        title = str(raw_entry.get("title") or f"词条 {idx + 1}").strip()[:80]
        content = str(raw_entry.get("content") or "").strip()
        is_enabled = raw_entry.get("enabled") is not False and raw_entry.get("disable") is not True
        is_constant_entry = bool(raw_entry.get("isConstant") or raw_entry.get("constant"))
        ignores_budget = _entry_ignores_budget(raw_entry)
        exclude_rec = bool(raw_entry.get("excludeRecursion"))
        prevent_rec = bool(raw_entry.get("preventRecursion"))
        delay_depth = _recursion_delay_depth(raw_entry)

        if entry_id:
            seen_ids[entry_id] = seen_ids.get(entry_id, 0) + 1
        if title:
            seen_titles.setdefault(title, []).append(entry_id)

        if not is_enabled:
            disabled_count += 1
        else:
            enabled_count += 1

        if ignores_budget:
            ignore_budget_count += 1
        if exclude_rec:
            exclude_recursion_count += 1
        if prevent_rec:
            prevent_recursion_count += 1
        if delay_depth > 0:
            delay_recursion_count += 1

        if not content:
            _add_issue(
                "error",
                "empty_content",
                f"词条「{title}」正文为空",
                "正文为空的词条在运行时会被引擎直接忽略，不会注入提示词。",
                "补充词条正文内容，或删除该空白词条。",
                entry_id=entry_id,
                entry_title=title,
            )
            continue

        tokens = int(estimate_text_tokens(content))
        if tokens > max_entry_tokens:
            max_entry_tokens = tokens
            max_entry_title = title
            max_entry_id = entry_id

        if mode == "constant":
            zone = "static"
        elif mode == "selective":
            zone = "dynamic"
        else:
            zone = "static" if is_constant_entry else "dynamic"

        primary_raw = _pick_first_non_empty(raw_entry, ("keywords", "key", "keys"))
        primary_keys = _parse_keywords(primary_raw)
        sec_raw = _pick_first_non_empty(raw_entry, ("secondaryKeywords", "secondary_keys", "keysecondary"))
        sec_keys = _parse_keywords(sec_raw)

        if is_enabled:
            if zone == "static":
                static_count += 1
                static_tokens += tokens
                static_chars += len(content)
            else:
                dynamic_count += 1
                dynamic_tokens += tokens

            # 1) 绿灯/动态词条缺少有效主关键词
            if zone == "dynamic" and not primary_keys:
                _add_issue(
                    "error",
                    "missing_keywords",
                    f"动态词条「{title}」缺少有效触发关键词",
                    "该词条处于按需触发模式，但主关键词为空或仅含「常驻设定」占位词，对话中永远不会被触发。",
                    "为该词条补充至少一个具体关键词，或将其切换为「常驻设定（蓝灯）」。",
                    entry_id=entry_id,
                    entry_title=title,
                )

            # 2) 正则关键词合法性校验
            for kw in (*primary_keys, *[k[1:] if k.startswith("!") else k for k in sec_keys]):
                reg_err = _validate_regex_keyword(kw)
                if reg_err:
                    _add_issue(
                        "error",
                        "invalid_regex",
                        f"词条「{title}」正则关键词无效",
                        f"关键词 `{kw}` 无法编译：{reg_err}。",
                        "修正正则语法，或改用普通逗号分隔关键词。",
                        entry_id=entry_id,
                        entry_title=title,
                    )

            # 3) 超大单条词条预算冲突检测
            exceeds_budget = (
                not ignores_budget
                and not unlimited_budget
                and tokens > effective_budget
            )
            if exceeds_budget:
                _add_issue(
                    "error",
                    "oversized_entry",
                    f"词条「{title}」单条即超出当前 Token 预算（~{tokens} > {effective_budget} tok）",
                    "该词条体积大于整本书的单书 Token 预算，且未勾选「无视回复限额」，触发时必定被静默跳过。",
                    "将本书 Token 预算提高至 16384 或设为 0（不限额），或勾选该词条的「无视回复限额」。",
                    entry_id=entry_id,
                    entry_title=title,
                )
            elif not ignores_budget and not unlimited_budget and tokens >= max(1200, int(effective_budget * 0.55)):
                _add_issue(
                    "warning",
                    "heavy_single_entry",
                    f"词条「{title}」体积较大（约 {tokens} tok）",
                    f"单条已占当前预算（{effective_budget} tok）的一半以上，若与其他词条同时命中容易触发预算裁剪。",
                    "建议将本书预算设为 16384 以上或 0（不限额），或为关键核心档案勾选「无视回复限额」。",
                    entry_id=entry_id,
                    entry_title=title,
                )

            # 4) 副关键词配置陷阱检测
            if sec_keys and raw_entry.get("selective") is False:
                _add_issue(
                    "warning",
                    "selective_disabled_with_secondary",
                    f"词条「{title}」填写了副关键词但关闭了副词过滤",
                    f"已配置副关键词（{', '.join(sec_keys[:4])}），但 selective=False 会忽略副词条件，导致命中主词即直接触发。",
                    "如需启用副关键词过滤，请在编辑器高级选项中打开「启用副关键词过滤」。",
                    entry_id=entry_id,
                    entry_title=title,
                )
            else:
                try:
                    logic_val = int(raw_entry.get("selectiveLogic", 0) or 0)
                except (TypeError, ValueError):
                    logic_val = 0
                pos_sec = [k for k in sec_keys if not k.startswith("!")]
                if logic_val == 3 and len(pos_sec) >= 4:
                    _add_issue(
                        "warning",
                        "strict_and_all_secondary",
                        f"词条「{title}」使用「与全部」且副词达 {len(pos_sec)} 个",
                        "所有副关键词必须同时出现在最近消息中才会触发，实战中非常容易漏触发。",
                        "若无需全部同时出现，建议将副关键词逻辑改为「与任意 (AND ANY)」。",
                        entry_id=entry_id,
                        entry_title=title,
                    )

            # 5) 递归死锁 / 永不触发检测
            if zone == "dynamic" and delay_depth > 0 and (not recursive or max_recursion_depth < delay_depth or exclude_rec):
                _add_issue(
                    "warning",
                    "dead_delay_recursion",
                    f"词条「{title}」设置了延迟到递归但当前无法递归唤醒",
                    "该词条要求仅在递归层触发，但当前关闭了递归扫描、递归层数不足或同时勾选了「不可递归」，将永远不会激活。",
                    "开启世界书递归触发并确保递归层数 >= 延迟层数，同时取消「不可递归」。",
                    entry_id=entry_id,
                    entry_title=title,
                )

            # 6) 0% 触发概率检测
            if raw_entry.get("useProbability") is True:
                try:
                    if float(raw_entry.get("probability", 100)) <= 0:
                        _add_issue(
                            "warning",
                            "zero_probability",
                            f"词条「{title}」触发概率为 0%",
                            "已启用概率触发且概率为 0%，运行时永远不会生效。",
                            "将概率调回 100% 或关闭概率限制。",
                            entry_id=entry_id,
                            entry_title=title,
                        )
                except (TypeError, ValueError):
                    pass

        heavy_entries.append(
            {
                "id": entry_id,
                "title": title,
                "zone": zone,
                "tokens": tokens,
                "chars": len(content),
                "enabled": is_enabled,
                "ignoreBudget": ignores_budget,
                "keywords": ", ".join(primary_keys[:5]) if primary_keys else ("常驻设定" if zone == "static" else ""),
                "exceedsBudget": (
                    is_enabled
                    and not ignores_budget
                    and not unlimited_budget
                    and tokens > effective_budget
                ),
            }
        )

    # 书级检查：重复 ID / 重复标题
    dup_ids = [eid for eid, cnt in seen_ids.items() if cnt > 1]
    if dup_ids:
        _add_issue(
            "warning",
            "duplicate_entry_id",
            f"存在 {len(dup_ids)} 组重复词条 ID",
            f"重复 ID：{', '.join(dup_ids[:5])}，编辑或定位词条时可能产生混淆。",
            "在世界书编辑器保存一次即可自动规范唯一 ID。",
        )

    dup_titles = [t for t, ids in seen_titles.items() if len(ids) > 1]
    if dup_titles:
        _add_issue(
            "info",
            "duplicate_entry_title",
            f"存在 {len(dup_titles)} 组同名词条",
            f"同名标题：{', '.join(dup_titles[:5])}。同书内同名均可加载，但跨多本世界书绑定时高优先级书会覆盖低优先级书的同名词条。",
            "建议为不同设定起具区分度的标题，便于在命中透视与检测中快速辨认。",
        )

    # 书级检查：常驻区预算挤压预警
    if not unlimited_budget and static_tokens > effective_budget:
        _add_issue(
            "error",
            "static_exceeds_budget",
            f"常驻设定总计约 {static_tokens} tok，已超过单书预算（{effective_budget} tok）",
            "静态常驻词条会先占用预算，导致部分常驻词条与全部动态按需词条无法载入！",
            "立即将本书 Token 预算调大至 16384 以上（或设为 0 不限额），或将部分非核心常驻词条改为关键词触发。",
        )
    elif not unlimited_budget and dynamic_count > 0 and static_tokens >= int(effective_budget * 0.7):
        _add_issue(
            "warning",
            "static_budget_pressure",
            f"常驻设定已占预算 {int(static_tokens * 100 / max(1, effective_budget))}%（{static_tokens}/{effective_budget} tok）",
            f"剩余预算仅约 {max(0, effective_budget - static_tokens)} tok，长动态词条（如最大单条 ~{max_entry_tokens} tok）命中时极易被跳过。",
            "建议将本书 Token 预算提高至 16384 或设为 0（不限额）。",
        )

    if not unlimited_budget and effective_budget <= 2048 and (static_tokens + max_entry_tokens > effective_budget):
        _add_issue(
            "warning",
            "legacy_small_budget",
            f"当前单书预算偏小（{effective_budget} tok）",
            f"常驻设定（~{static_tokens} tok）加上最大单条词条（~{max_entry_tokens} tok）已超当前预算，容易出现「短条目能读、长档案读不全」。",
            "在会话右侧「检索与优先级设置」中将预算调至 16384 或 0（不限额）。",
        )

    if static_chars > max_static_chars:
        _add_issue(
            "warning",
            "static_chars_high",
            f"常驻区总字数偏大（{static_chars} 字符）",
            f"超过常规静态区字符水位（{max_static_chars} 字符），在较小上下文模型下可能触发截断。",
            "建议精简常驻内容或把角色档案拆分改为关键词按需触发。",
        )

    if disabled_count > 0:
        _add_issue(
            "info",
            "disabled_entries_present",
            f"包含 {disabled_count} 条已停用词条",
            "已停用词条不会参与本轮扫描与注入，如需启用可在编辑器中一键打开开关。",
            "检查是否有误关闭的重要词条。",
        )

    if isinstance(preset_slots, dict):
        if preset_slots.get("worldInfoAfterEnabled") is False and dynamic_count > 0:
            _add_issue(
                "info",
                "preset_slot_fallback",
                f"当前预设「{preset_slots.get('presetName', '当前预设')}」未开启 worldInfoAfter 槽位（已自动兜底保护）",
                "该第三方预设仅启用了前置槽位；墨屿引擎已自动通过深度注入兜底加载全部命中的动态词条，不会再静默丢失。",
                "无需手动修改预设；若想改变动态词条插入深度，可在预设编排器中开启 world_info_after。",
            )

    # 实况触发检测（传入对话文本或真实会话历史时，统一先剥离隐藏状态栏/变量/折叠块等非正文噪声）
    live_check: Optional[Dict[str, Any]] = None
    effective_scan_text = (recent_messages_text or "").strip()
    if history is not None:
        from .macro_and_status import build_lore_scan_history

        sd = max(1, int(scan_depth or 8))
        prose_hist = build_lore_scan_history(history)
        effective_scan_text = "\n".join(str(m.get("content") or "") for m in prose_hist[-sd:]).strip()
    if effective_scan_text or history is not None:
        sim_entries = [
            {**e, "bookLoadMode": mode, "recursive": recursive}
            for e in all_entries
            if isinstance(e, dict)
        ]
        live_check = simulate_lorebook_entries(
            sim_entries,
            effective_scan_text,
            max_recursion_depth=max_recursion_depth if recursive else 0,
            max_static_chars=max_static_chars,
            max_dynamic_chars=max_dynamic_chars,
            token_budget=effective_budget,
        )
        skipped_live = live_check.get("skippedEntries") or []
        if skipped_live:
            skipped_names = "、".join(str(x.get("title") or "") for x in skipped_live[:4])
            _add_issue(
                "error",
                "live_entries_skipped",
                f"当前对话实测有 {len(skipped_live)} 条命中词条因预算/上限被跳过",
                f"被跳过词条：{skipped_names}{' 等' if len(skipped_live) > 4 else ''}。",
                "调大本书 Token 预算（推荐 16384 或 0 不限额）或为这些核心词条勾选「无视回复限额」。",
                entry_id=str(skipped_live[0].get("id") or ""),
                entry_title=str(skipped_live[0].get("title") or ""),
            )

    # 综合健康评分
    error_cnt = sum(1 for i in issues if i["severity"] == "error")
    warn_cnt = sum(1 for i in issues if i["severity"] == "warning")
    score = max(0, min(100, 100 - error_cnt * 22 - warn_cnt * 8))
    status = "error" if error_cnt > 0 else ("warning" if warn_cnt > 0 else "healthy")

    heavy_entries.sort(key=lambda item: (-item["tokens"], item["title"]))

    return {
        "score": score,
        "status": status,
        "summary": {
            "totalEntries": len(all_entries),
            "enabledEntries": enabled_count,
            "disabledEntries": disabled_count,
            "staticCount": static_count,
            "staticTokens": static_tokens,
            "dynamicCount": dynamic_count,
            "dynamicTokens": dynamic_tokens,
            "totalTokens": static_tokens + dynamic_tokens,
            "tokenBudget": effective_budget,
            "scanDepth": int(scan_depth or 8),
            "bookLoadMode": mode,
            "recursive": bool(recursive),
            "maxSingleEntryTokens": max_entry_tokens,
            "maxSingleEntryTitle": max_entry_title,
            "maxSingleEntryId": max_entry_id,
            "ignoreBudgetCount": ignore_budget_count,
            "excludeRecursionCount": exclude_recursion_count,
            "preventRecursionCount": prevent_recursion_count,
            "delayUntilRecursionCount": delay_recursion_count,
            "errorCount": error_cnt,
            "warningCount": warn_cnt,
        },
        "issues": issues,
        "topHeavyEntries": heavy_entries[:10],
        "liveCheck": live_check,
    }
