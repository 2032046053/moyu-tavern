from typing import Any, Dict, List
from .lorebook_engine import activate_lorebook_entries
from .macro_and_status import expand_macros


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
    """组装完整酒馆上下文消息数组（系统指令 + 人设 + 激活的世界书 + 滑动窗口历史 + 状态栏协议）。"""
    recent_text = "\n".join(m.get("content", "") for m in history[-8:])
    active_entries = activate_lorebook_entries(
        all_entries=candidate_lore_entries,
        recent_messages_text=recent_text,
    )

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

    if active_entries:
        lore_lines = [
            f"- [{e.get('title', '设定')}]: {expand_macros(str(e.get('content', '')), char_name, user_name)}"
            for e in active_entries
        ]
        system_blocks.append("【已激活的世界书设定】\n" + "\n".join(lore_lines))

    if enable_status_bar:
        system_blocks.append(
            "【原生状态栏输出协议】\n"
            "在每轮角色回复正文的最末尾，另起一行附加一段单行 JSON 状态块（使用 <status> 标签包裹，正文中不要提及此标签）：\n"
            f'<status>{{"timeText":"当前时刻与天气","location":"{initial_location}","mood":"角色当前心境","affinity":{current_affinity},"innerThought":"角色此刻未说出口的一句真实内心独白"}}</status>'
        )

    messages: List[Dict[str, str]] = [
        {"role": "system", "content": "\n\n".join(system_blocks)}
    ]

    # 按字符预算从近到远裁剪历史消息
    selected_history: List[Dict[str, str]] = []
    used = sum(len(m["content"]) for m in messages)
    for item in reversed(history):
        content = item.get("content", "").strip()
        if not content:
            continue
        if used + len(content) > max_context_chars and selected_history:
            break
        selected_history.append({"role": item["role"], "content": content})
        used += len(content)

    selected_history.reverse()
    messages.extend(selected_history)
    return messages
