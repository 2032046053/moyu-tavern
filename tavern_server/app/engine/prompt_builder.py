from typing import Any, Dict, List
from .lorebook_engine import resolve_lorebook_zones
from .macro_and_status import expand_macros

# 分块截断步长（每次超限时按固定 8 条消息 = 4 轮对话整块丢弃，避免逐条挤出导致前缀平移击穿 KV Cache）
CHUNK_EVICTION_STRIDE = 8


def _format_lore_lines(
    entries: List[Dict[str, Any]],
    char_name: str,
    user_name: str,
) -> str:
    lines: List[str] = []
    for e in entries:
        book_prefix = f"《{e['bookTitle']}》" if e.get("bookTitle") else ""
        title = str(e.get("title") or "设定").strip()
        body = expand_macros(str(e.get("content") or "").strip(), char_name, user_name)
        lines.append(f"- {book_prefix}[{title}]: {body}")
    return "\n".join(lines)


def _chunked_evict_history(
    clean_history: List[Dict[str, str]],
    max_history_chars: int,
    chunk_stride: int = CHUNK_EVICTION_STRIDE,
) -> List[Dict[str, str]]:
    """确定性分块截断（Chunked Eviction）：
    - 未超限时严格 Append-Only，保持历史前缀 100% 字节级稳定。
    - 超限时按固定步长（chunk_stride 条消息）从最旧端整块丢弃，直至总长度落入安全水位，
      保证接下来数十轮对话继续稳定命中 KV Cache，避免“每轮踢出 1 条”导致的 0% 缓存命中。
    """
    if not clean_history:
        return []

    total_chars = sum(len(m["content"]) for m in clean_history)
    if total_chars <= max_history_chars:
        return clean_history

    start_idx = 0
    n = len(clean_history)
    # 至少保留最后 2 条消息（最新一轮对话）
    max_start = max(0, n - 2)
    while start_idx < max_start:
        next_start = min(max_start, start_idx + chunk_stride)
        dropped_chars = sum(
            len(clean_history[i]["content"]) for i in range(start_idx, next_start)
        )
        total_chars -= dropped_chars
        start_idx = next_start
        if total_chars <= max_history_chars:
            break

    return clean_history[start_idx:]


def build_tavern_messages(
    *,
    char_name: str,
    char_title: str,
    system_persona: str,
    user_name: str,
    user_persona: str,
    enable_status_bar: bool,
    initial_location: str,
    current_affinity: int,
    candidate_lore_entries: List[Dict[str, Any]],
    history: List[Dict[str, str]],
    max_context_chars: int = 24000,
) -> List[Dict[str, str]]:
    """严格遵循 KV-Cache 友好的「从静到动」Prompt 组装顺序：
    1. 静态区（messages[0] system 前缀，100% 字节级稳定，严禁混入动态时间/好感度/随机宏）：
       - 固定系统指令与排版规范
       - 角色卡核心设定（Description / Personality / Scenario）
       - 旅人静态人设
       - 静态区常驻世界书（Constant Lorebook）
       - 固定状态栏输出格式协议（不含任何动态数值）
    2. 历史对话记录（Append-Only + 超限时确定性分块截断 Chunked Eviction）
    3. 动态区（Depth=1，严格后置紧贴最新用户输入之前）：
       - 关键词按需触发的动态世界书（Triggered Lorebook）
       - 本轮动态状态栏变量（当前好感度、当前场景）
    """
    recent_text = "\n".join(m.get("content", "") for m in history[-8:])
    zones = resolve_lorebook_zones(
        all_entries=candidate_lore_entries,
        recent_messages_text=recent_text,
    )
    static_entries = zones["static"]
    dynamic_entries = zones["dynamic"]

    # ───────── 1. 静态区（100% Static Prefix，跨轮次字节级稳定） ─────────
    system_blocks: List[str] = [
        f"你正在进行沉浸式角色扮演，扮演角色「{char_name}」（{char_title}），与旅人「{user_name}」互动。",
        "写作排版规范：\n"
        "1. 使用 *星号包裹动作、神态、环境与心理描写*，使用「直角引号包裹角色说出的台词」。\n"
        "2. 严禁代替用户（旅人）说话或替用户做决定，保持角色性格与口吻连贯自然、富有画面感。",
    ]

    if system_persona.strip():
        system_blocks.append(
            "【角色与酒馆设定】\n"
            + expand_macros(system_persona.strip(), char_name, user_name)
        )

    if user_persona.strip():
        system_blocks.append(f"【旅人（{user_name}）人设】\n{user_persona.strip()}")

    if static_entries:
        system_blocks.append(
            "【静态区 · 常驻加载世界书】\n"
            + _format_lore_lines(static_entries, char_name, user_name)
        )

    if enable_status_bar:
        # 静态协议模板：严禁在此插入动态 affinity 或时间，防止每轮好感度变化击穿全局 KV Cache
        system_blocks.append(
            "【原生状态栏输出协议】\n"
            "在每轮角色回复正文的最末尾，另起一行附加一段单行 JSON 状态块（使用 <status> 标签包裹，正文中不要提及此标签）：\n"
            '<status>{"timeText":"当前时刻与天气","location":"当前所处地点","mood":"角色当前心境","affinity":0到100之间的整数,"innerThought":"角色此刻未说出口的一句真实内心独白"}</status>'
        )

    messages: List[Dict[str, str]] = [
        {"role": "system", "content": "\n\n".join(system_blocks)}
    ]

    # ───────── 2. 动态区内容组装（严格后置在 Depth=1，绝不污染静态前缀） ─────────
    dynamic_blocks: List[str] = []
    if dynamic_entries:
        dynamic_blocks.append(
            "【动态区 · 按需触发世界书设定】\n"
            "以下设定因本轮对话命中关键词而临时唤醒，请自然融入当前剧情演绎：\n"
            + _format_lore_lines(dynamic_entries, char_name, user_name)
        )
    if enable_status_bar:
        dynamic_blocks.append(
            f"【动态状态参考】当前场景：{initial_location} | 当前好感度：{current_affinity}"
        )

    dynamic_msg: Dict[str, str] | None = (
        {"role": "system", "content": "\n\n".join(dynamic_blocks)}
        if dynamic_blocks
        else None
    )

    # ───────── 3. 历史对话记录（Append-Only + 确定性分块截断） ─────────
    clean_history = [
        {"role": item["role"], "content": item.get("content", "").strip()}
        for item in history
        if item.get("content", "").strip()
    ]
    fixed_overhead = len(messages[0]["content"]) + (
        len(dynamic_msg["content"]) if dynamic_msg else 0
    )
    history_budget = max(2000, max_context_chars - fixed_overhead)
    selected_history = _chunked_evict_history(clean_history, history_budget)

    # ───────── 4. 动态区插入于 Depth=1（紧贴最新一轮用户消息之前） ─────────
    if dynamic_msg is not None:
        if selected_history and selected_history[-1]["role"] == "user":
            messages.extend(selected_history[:-1])
            messages.append(dynamic_msg)
            messages.append(selected_history[-1])
        else:
            messages.extend(selected_history)
            messages.append(dynamic_msg)
    else:
        messages.extend(selected_history)

    return messages
