from typing import Any, Dict, List
from .lorebook_engine import resolve_lorebook_zones
from .macro_and_status import expand_macros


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
    """组装符合酒馆双区规则的上下文消息数组：
    1. 静态区（messages[0] system 前缀）：角色人设 + 旅人人设 + 静态常驻世界书（稳定不变，利于 Prompt Cache 命中）
    2. 对话历史滑动窗口（user / assistant 交替记录）
    3. 动态区（插入在最新一轮用户消息之前）：仅当关键词触发时才按需加载的世界书词条，避免污染静态前缀缓存
    """
    recent_text = "\n".join(m.get("content", "") for m in history[-8:])
    zones = resolve_lorebook_zones(
        all_entries=candidate_lore_entries,
        recent_messages_text=recent_text,
    )
    static_entries = zones["static"]
    dynamic_entries = zones["dynamic"]

    # ───────── 1. 静态区（Static System Prefix） ─────────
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
        system_blocks.append(
            "【原生状态栏输出协议】\n"
            "在每轮角色回复正文的最末尾，另起一行附加一段单行 JSON 状态块（使用 <status> 标签包裹，正文中不要提及此标签）：\n"
            f'<status>{{"timeText":"当前时刻与天气","location":"{initial_location}","mood":"角色当前心境","affinity":{current_affinity},"innerThought":"角色此刻未说出口的一句真实内心独白"}}</status>'
        )

    messages: List[Dict[str, str]] = [
        {"role": "system", "content": "\n\n".join(system_blocks)}
    ]

    # ───────── 2. 历史消息裁剪 ─────────
    dynamic_msg: Dict[str, str] | None = None
    if dynamic_entries:
        dynamic_msg = {
            "role": "system",
            "content": (
                "【动态区 · 按需触发世界书设定】\n"
                "以下设定因本轮对话命中关键词而临时唤醒，请自然融入当前剧情演绎：\n"
                + _format_lore_lines(dynamic_entries, char_name, user_name)
            ),
        }

    reserved = len(dynamic_msg["content"]) if dynamic_msg else 0
    selected_history: List[Dict[str, str]] = []
    used = sum(len(m["content"]) for m in messages) + reserved

    for item in reversed(history):
        content = item.get("content", "").strip()
        if not content:
            continue
        if used + len(content) > max_context_chars and selected_history:
            break
        selected_history.append({"role": item["role"], "content": content})
        used += len(content)

    selected_history.reverse()

    # ───────── 3. 动态区按需注入（紧贴最新一轮用户消息之前，Depth=1） ─────────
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
