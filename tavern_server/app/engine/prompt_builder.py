import json
from typing import Any, Dict, List, Optional
from .model_context import enforce_prompt_budget, estimate_messages_tokens
from .history_memory import build_history_memory_with_hits
from .lorebook_engine import resolve_lorebook_zones, summarize_lorebook_hits
from .macro_and_status import (
    apply_regex_scripts,
    build_lore_scan_history,
    clean_prompt_history,
    expand_macros,
    split_card_prompt_scripts,
)
from .story_studio import (
    STORY_STATE_PROTOCOL_PROMPT,
    STORY_STATE_PROTOCOL_PROMPT_NO_AFFINITY,
    format_story_state_for_prompt,
    normalize_compiler_config,
    normalize_story_state,
)
from .preset_engine import get_default_preset_dict, is_suspicious_system_prefill, normalize_prompts

# 分块截断步长（每次超限时按固定 8 条消息 = 4 轮对话整块丢弃，避免逐条挤出导致前缀平移击穿 KV Cache）
CHUNK_EVICTION_STRIDE = 8

STATIC_STATUS_BAR_PROTOCOL = (
    "【原生状态栏输出协议】\n"
    "在每轮角色回复所有内容（包括正文与折叠摘要）的最末尾，另起一行附加一段单行 JSON 状态块（使用 <status> 标签包裹，正文中不要提及此标签）：\n"
    '<status>{"timeText":"当前时刻与天气","location":"当前所处地点","mood":"角色当前心境","affinity":0到100之间的整数,"innerThought":"角色此刻未说出口的一句真实内心独白"}</status>'
)

STATIC_STATUS_BAR_PROTOCOL_NO_AFFINITY = (
    "【原生状态栏输出协议】\n"
    "在每轮角色回复所有内容（包括正文与折叠摘要）的最末尾，另起一行附加一段单行 JSON 状态块（使用 <status> 标签包裹，正文中不要提及此标签）：\n"
    '<status>{"timeText":"当前时刻与天气","location":"当前所处地点","mood":"角色当前心境","innerThought":"角色此刻未说出口的一句真实内心独白"}</status>'
)


def _format_lore_lines(
    entries: List[Dict[str, Any]],
    char_name: str,
    user_name: str,
    persona: str,
    dynamic: bool = False,
    macro_context=None,
    variables: Optional[Dict[str, str]] = None,
) -> str:
    lines: List[str] = []
    for e in entries:
        book_prefix = f"《{e['bookTitle']}》" if e.get("bookTitle") else ""
        title = str(e.get("title") or "设定").strip()
        body = expand_macros(
            str(e.get("content") or "").strip(),
            char_name,
            user_name,
            persona=persona,
            dynamic=dynamic,
            variables=variables,
            **(macro_context or {}),
        )
        lines.append(f"- {book_prefix}[{title}]: {body}")
    return "\n".join(lines)


def is_background_state_prompt_block(text: str) -> bool:
    """判断提示词块是否属于 NDE/世界书/记忆库等后台状态数据块（如 <current_event> / <progress>）。
    此类纯背景状态参考应置于最后一条用户发言之前，避免压在用户发言末尾导致重生成时模型直接复读或续写它。
    """
    s = str(text or "").strip()
    if not s:
        return False
    low = s.lower()
    return any(
        marker in low
        for marker in (
            "<current_event",
            "</current_event>",
            "<progress>",
            "<progress ",
            "</progress>",
            "<world_info",
            "<memory_vault",
            "<story_progress",
        )
    )


def insert_before_last_user(
    messages: List[Dict[str, str]],
    items: List[Dict[str, str]],
) -> None:
    """将动态背景参考块插入到最后一条 user 消息之前（保护静态前缀 KV-Cache，同时不抢占玩家最新发言的末尾焦点）。"""
    if not items:
        return
    last_user_idx = -1
    for i in range(len(messages) - 1, -1, -1):
        if messages[i].get("role") == "user":
            last_user_idx = i
            break
    if last_user_idx != -1:
        messages[last_user_idx:last_user_idx] = items
    else:
        messages.extend(items)


def insert_before_trailing_prefill(
    messages: List[Dict[str, str]],
    item: Dict[str, str],
) -> None:
    """将尾部系统指令插入在预设末尾 assistant 预填充之前，防止附加的避雷词/导演提示压在 prefill 后面破坏预填充生效。"""
    if not messages:
        messages.append(item)
        return
    last_user_idx = -1
    for i in range(len(messages) - 1, -1, -1):
        if messages[i].get("role") == "user":
            last_user_idx = i
            break
    # 若存在位于最后一条 user 消息之后的尾部 assistant 预填充块，插在它之前
    if last_user_idx != -1 and messages[-1].get("role") == "assistant":
        insert_at = len(messages)
        while insert_at - 1 > last_user_idx and messages[insert_at - 1].get("role") == "assistant":
            insert_at -= 1
        if insert_at < len(messages):
            messages.insert(insert_at, item)
            return
    messages.append(item)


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


def _append_or_merge_prefix(
    messages: List[Dict[str, str]],
    role: str,
    content: str,
) -> None:
    """将前缀区连续的 system 消息自动合并进 messages[0]，保证静态系统前缀单一稳定，最大化 KV-Cache 命中率。"""
    text = content.strip()
    if not text:
        return
    if (
        role == "system"
        and messages
        and messages[-1]["role"] == "system"
    ):
        messages[-1]["content"] = messages[-1]["content"] + "\n\n" + text
    else:
        messages.append({"role": role, "content": text})


def _resolve_slot_text(
    identifier: str,
    macro_context=None,
    *,
    char_name: str,
    char_title: str,
    system_persona: str,
    user_name: str,
    user_persona: str,
    enable_status_bar: bool,
    enable_affinity: bool = True,
    initial_location: str,
    current_affinity: int,
    static_entries: List[Dict[str, Any]],
    dynamic_entries: List[Dict[str, Any]],
    variables: Optional[Dict[str, str]] = None,
) -> str:
    if identifier == "char_description":
        parts = [f"角色名称：{char_name}（{char_title}）"]
        if system_persona.strip():
            parts.append(
                expand_macros(
                    system_persona.strip(),
                    char_name,
                    user_name,
                    persona=user_persona,
                    variables=variables,
                    **(macro_context or {}),
                )
            )
        return "【角色与酒馆设定】\n" + "\n".join(parts)

    if identifier == "user_persona":
        if not user_persona.strip():
            return ""
        return f"【旅人（{user_name}）人设】\n{user_persona.strip()}"

    if identifier == "world_info_before":
        if not static_entries:
            return ""
        return (
            "【静态区 · 常驻加载世界书】\n"
            + _format_lore_lines(
                static_entries,
                char_name,
                user_name,
                user_persona,
                macro_context=macro_context,
                variables=variables,
            )
        )

    if identifier == "status_bar_protocol":
        if not enable_status_bar:
            return ""
        return (
            STATIC_STATUS_BAR_PROTOCOL
            if enable_affinity
            else STATIC_STATUS_BAR_PROTOCOL_NO_AFFINITY
        )

    if identifier == "world_info_after":
        if not dynamic_entries:
            return ""
        return (
            "【动态区 · 按需触发世界书设定】\n"
            "以下设定因本轮对话命中关键词而临时唤醒，请自然融入当前剧情演绎：\n"
            + _format_lore_lines(
                dynamic_entries,
                char_name,
                user_name,
                user_persona,
                dynamic=True,
                macro_context=macro_context,
                variables=variables,
            )
        )

    if identifier == "dynamic_status":
        if not enable_status_bar:
            return ""
        if enable_affinity:
            return (
                f"【动态状态参考】当前场景：{initial_location} | 当前好感度：{current_affinity}\n"
                "【状态栏结尾提醒】请务必在整条回复所有内容（含正文、折叠块与摘要）的最末尾另起一行附上单行 "
                '<status>{"timeText":"时刻与天气","location":"地点","mood":"心境","affinity":0到100整数,"innerThought":"一句真实内心独白"}</status>，正文中不要提及此标签。'
            )
        return (
            f"【动态状态参考】当前场景：{initial_location}\n"
            "【状态栏结尾提醒】请务必在整条回复所有内容（含正文、折叠块与摘要）的最末尾另起一行附上单行 "
            '<status>{"timeText":"时刻与天气","location":"地点","mood":"心境","innerThought":"一句真实内心独白"}</status>，正文中不要提及此标签。'
        )

    return ""


def build_tavern_messages(
    *,
    char_name: str,
    char_title: str,
    system_persona: str,
    user_name: str,
    user_persona: str,
    enable_status_bar: bool,
    enable_affinity: bool = True,
    initial_location: str,
    current_affinity: int,
    candidate_lore_entries: List[Dict[str, Any]],
    history: List[Dict[str, str]],
    raw_card_json: str = "",
    memory_note: str = "",
    archived_summary: str = "",
    max_context_chars: int = 24000,
    persona_depth=-1,
    keep_status=4,
    regex_rules=(),
    archived_history=None,
    compiler_config=None,
    story_state=None,
    director_prompt: str = "",
    history_offset: int = 0,
    macro_anchor=None,
    idle_seconds=None,
    input_limit: Optional[int] = None,
    preview_only: bool = False,
    zone_usage: Optional[dict] = None,
    lore_hits_out: Optional[List[Dict[str, Any]]] = None,
    memory_hits_out: Optional[List[Dict[str, Any]]] = None,
    preset: Optional[Dict[str, Any]] = None,
    director_whisper: str = "",
    banned_phrases: Optional[List[str]] = None,
    inline_image_prompt_protocol: str = "",
    mvu_state_json: str = "",
    vault_static_memory: str = "",
    vault_dynamic_memory: str = "",
    arcadia_static_memory: str = "",
    arcadia_dynamic_memory: str = "",
    compact_keep_messages: Optional[int] = None,
    reserve_plugin_tokens: int = 0,
    agent_selected_keys: Optional[set] = None,
    agent_managed_keys: Optional[set] = None,
) -> List[Dict[str, str]]:
    """基于预设编排管道（Prompt Orchestration Pipeline）与 KV-Cache 静态前缀保护组装最终 messages：
    1. 遍历 preset.prompts：
       - 跳过 enabled == False 的条目。
       - injection_position == 1 的条目收集为深度注入队列（Depth Injection），稍后按 depth 精准插入对话流。
       - chat_history 之前的相对条目依次展开（连续 system 合并进 messages[0] 形成字节级稳定的静态前缀）。
    2. chat_history 插槽执行 Append-Only + 分块截断（Chunked Eviction）。
    3. 按 injection_depth 将动态世界书、动态状态与后置强指令（JB/CoT）精准 splice 注入到历史消息末尾倒数第 N 层。
    4. 追加 chat_history 之后的相对条目。
    """
    config = normalize_compiler_config(compiler_config)
    excluded = set(config["excludedBlockIds"])
    if "user_persona" in excluded:
        user_persona = ""
    offset = history_offset + len(archived_history or [])
    if "memory_summary" in excluded:
        memory_note = ""
        archived_summary = ""
        archived_history = []
    if excluded:
        archived_history = [
            item for i, item in enumerate(archived_history or [], start=1)
            if f"history_{history_offset + i}" not in excluded
        ]
        # 在世界书扫描及历史摘录之前排除楼层，保留最新一条。
        history = [
            item for i, item in enumerate(history, start=1)
            if i == len(history) or f"history_{offset + i}" not in excluded
        ]
    active_preset = preset if isinstance(preset, dict) else get_default_preset_dict()
    prompts = normalize_prompts(active_preset.get("prompts"))

    try:
        card = json.loads(raw_card_json or "{}")
    except (ValueError, TypeError):
        card = {}
    card_data = card.get("data", card) if isinstance(card, dict) else {}
    fields = card_data if isinstance(card_data, dict) else {}
    macro_context = dict(description=str(fields.get("description") or system_persona),
                         scenario=str(fields.get("scenario") or initial_location),
                         anchor=macro_anchor, idle_seconds=idle_seconds)
    card_post = card_data.get("post_history_instructions") if isinstance(card_data, dict) else None
    card_post = card_post.strip() if isinstance(card_post, str) else ""
    if card_post and not any(e.get("identifier") == "post_history_instructions" for e in prompts):
        prompts = [*prompts, {"identifier": "post_history_instructions", "role": "system"}]

    # 先清理历史消息中的 <details> 思维链 / 吐槽 / 规划 / 选项块，再进行世界书关键词扫描，
    # 避免旧轮 CoT 规划里顺带提及的词条把几十条无关世界书永久锁死激活、撑爆上下文导致剧情停滞。
    filters, card_scripts = split_card_prompt_scripts(raw_card_json, regex_rules)
    clean_history = clean_prompt_history(history, keep_recent=keep_status, filters=filters)
    preset_scripts = (active_preset.get("sampling") or {}).get("regex_scripts") if isinstance(active_preset.get("sampling"), dict) else None
    all_regex_scripts = [*(preset_scripts or ()), *card_scripts]
    if all_regex_scripts:
        # 预设与角色卡自带正则：清理发送给模型的历史（跳过前端美化 HTML/CSS/JS 模板）
        total_hist = len(clean_history)
        for idx, item in enumerate(clean_history):
            place = 2 if item["role"] == "assistant" else 1
            depth = total_hist - 1 - idx
            item["content"] = apply_regex_scripts(
                item["content"], all_regex_scripts, placement=place, for_prompt=True,
                depth=depth, char_name=char_name, user_name=user_name,
            ) or item["content"]

    # 专供世界书关键词扫描的纯正文历史副本（剥离所有 <status>/状态栏/MVU变量/HTML面板/代码块/<details>折叠块），
    # 彻底防止最近几轮消息末尾隐藏状态栏里的角色名、物品名或地名把无关世界书全部误唤醒；发给模型的 clean_history 保持不变。
    lore_scan_history = build_lore_scan_history(clean_history)
    max_scan_depth = 8
    for _ce in candidate_lore_entries:
        if isinstance(_ce, dict):
            for _dk in ("entryScanDepth", "scanDepth"):
                _dv = _ce.get(_dk)
                if _dv is not None:
                    try:
                        max_scan_depth = max(max_scan_depth, min(100, int(_dv)))
                    except (TypeError, ValueError):
                        pass
    recent_text = "\n".join(m.get("content", "") for m in lore_scan_history[-max_scan_depth:])
    lore_static_cap = max(24000, min(160000, int(max_context_chars * 0.25)))
    lore_dynamic_cap = max(24000, min(160000, int(max_context_chars * 0.30)))
    zones = resolve_lorebook_zones(
        all_entries=candidate_lore_entries,
        recent_messages_text=recent_text,
        max_static_chars=lore_static_cap,
        max_dynamic_chars=lore_dynamic_cap,
        history=lore_scan_history,
        agent_selected_keys=agent_selected_keys,
        agent_managed_keys=agent_managed_keys,
    )
    static_entries = [] if "worldbook_constant" in excluded else zones["static"]
    dynamic_entries = [] if "worldbook_dynamic" in excluded else zones["dynamic"]
    if lore_hits_out is not None:
        lore_hits_out.clear()
        lore_hits_out.extend(
            summarize_lorebook_hits(static_entries, dynamic_entries, recent_text)
        )

    prefix_messages: List[Dict[str, str]] = []
    suffix_messages: List[Dict[str, str]] = []
    # (depth, order_index, role, content)
    depth_injections: List[tuple[int, int, str, str]] = []

    # 若第三方导入的原生预设（如 Izumi_0923）自身的非插槽条目已定义了 <status>/summary_format/单行status 输出规范，
    # 自动跳过墨屿补齐的冲突状态栏插槽，避免双协议打架或每轮被硬塞陈旧的「当前场景/好感度」导致剧情停滞。
    non_slot_enabled_text = "\n".join(
        str(e.get("content") or "")
        for e in prompts
        if e.get("enabled", True) and not e.get("is_slot", False)
    ).lower()
    from .card_extensions import (
        card_defines_custom_status_protocol,
        expand_mvu_variable_macros,
        extract_card_depth_prompt,
        format_mvu_state_for_prompt,
    )
    card_defines_own_status = card_defines_custom_status_protocol(
        raw_card_json,
        embedded_entries=candidate_lore_entries,
    )
    preset_defines_own_status = card_defines_own_status or any(
        tok in non_slot_enabled_text
        for tok in ("<status", "summary_format", "单行status", "status_format", "</status>")
    )

    # 兼容 SillyTavern 角色卡自带 data.extensions.depth_prompt（角色深度提示词），按设定深度注入动态流
    card_depth_prompt = extract_card_depth_prompt(raw_card_json)
    if card_depth_prompt is not None:
        dp_text = expand_macros(
            card_depth_prompt["prompt"],
            char_name,
            user_name,
            persona=user_persona,
            dynamic=True,
            **macro_context,
        )
        dp_text = expand_mvu_variable_macros(dp_text, mvu_state_json)
        if dp_text.strip():
            depth_injections.append(
                (
                    int(card_depth_prompt["depth"]),
                    -10,
                    str(card_depth_prompt["role"] or "system"),
                    dp_text.strip(),
                )
            )

    seen_history_slot = False
    rendered_static_lore = False
    rendered_dynamic_lore = False
    # ST 预设的 {{setvar}}/{{getvar}} 按条目编排顺序求值，同一次组装共享变量表
    variables: Dict[str, str] = {}
    for idx, entry in enumerate(prompts):
        if str(entry.get("identifier") or "") == "chat_history":
            seen_history_slot = True  # 历史插槽不可关闭，防止前后置条目错位
            continue
        if not entry.get("enabled", True):
            continue

        ident = str(entry.get("identifier") or "")
        role = str(entry.get("role") or "system")
        is_slot = bool(entry.get("is_slot", False))
        if is_slot and preset_defines_own_status and ident in ("status_bar_protocol", "dynamic_status"):
            continue
        inj_pos = int(entry.get("injection_position", 0))
        inj_depth = max(0, int(entry.get("injection_depth", 0)))
        if ident == "user_persona" and persona_depth >= 0:
            inj_pos, inj_depth = 1, persona_depth

        if ident == "chat_history":
            seen_history_slot = True
            continue

        if is_slot:
            text = _resolve_slot_text(
                ident,
                macro_context=macro_context,
                char_name=char_name,
                char_title=char_title,
                system_persona=system_persona,
                user_name=user_name,
                user_persona=user_persona,
                enable_status_bar=enable_status_bar,
                enable_affinity=enable_affinity,
                initial_location=initial_location,
                current_affinity=current_affinity,
                static_entries=static_entries,
                dynamic_entries=dynamic_entries,
                variables=variables,
            )
            if text.strip():
                if ident == "world_info_before":
                    rendered_static_lore = True
                elif ident == "world_info_after":
                    rendered_dynamic_lore = True
        else:
            source = "" if "preset_system" in excluded else str(entry.get("content") or "").strip()
            if ident == "post_history_instructions" and card_post:
                source = card_post.replace("{{original}}", source)
            text = expand_macros(
                source,
                char_name,
                user_name,
                persona=user_persona,
                dynamic=seen_history_slot or inj_pos == 1,
                variables=variables,
                **macro_context,
            )

        if not text.strip():
            continue

        # 动态区/深度注入/后置提示中展开角色卡 MVU 变量宏（静态前缀区绝不注入动态 stat_data，确保 KV-Cache 稳定）
        if mvu_state_json and (seen_history_slot or inj_pos == 1):
            text = expand_mvu_variable_macros(text, mvu_state_json)

        if inj_pos == 1:
            stripped_t = text.strip()
            eff_depth = inj_depth
            eff_role = role
            if eff_role == "assistant" and is_suspicious_system_prefill(stripped_t):
                # 深度注入若把后台状态块误配为 assistant，强降级为 system 并至少后移至 depth=1
                eff_role = "system"
                eff_depth = max(1, eff_depth)
            elif eff_depth == 0 and eff_role == "system" and is_background_state_prompt_block(stripped_t):
                eff_depth = 1
            depth_injections.append((eff_depth, idx, eff_role, stripped_t))
        elif not seen_history_slot:
            _append_or_merge_prefix(prefix_messages, role, text)
        else:
            stripped_t = text.strip()
            if role == "assistant" and is_suspicious_system_prefill(stripped_t):
                # 防止预设尾段把 <current_event>/<progress> 等系统状态块误设成 assistant 角色，诱导模型续写预设
                depth_injections.append((1, idx, "system", stripped_t))
            elif role == "system" and is_background_state_prompt_block(stripped_t):
                depth_injections.append((1, idx, "system", stripped_t))
            else:
                suffix_messages.append({"role": role, "content": stripped_t})

    # 兼容第三方 SillyTavern 预设（如 Izumi_0923）只启用 worldInfoBefore 而关闭/省略 worldInfoAfter 的情况：
    # 在 ST 中 ↑Char 槽同时承载蓝灯常驻与绿灯按需触发条目，因此若某一区词条未被预设显式渲染且未被上下文编译器排除，
    # 自动补齐注入（静态区进 prefix_messages，动态区进 depth=1 深度注入以保持 KV-Cache 静态前缀稳定）。
    if static_entries and not rendered_static_lore:
        fallback_static = _resolve_slot_text(
            "world_info_before",
            macro_context=macro_context,
            char_name=char_name,
            char_title=char_title,
            system_persona=system_persona,
            user_name=user_name,
            user_persona=user_persona,
            enable_status_bar=enable_status_bar,
            enable_affinity=enable_affinity,
            initial_location=initial_location,
            current_affinity=current_affinity,
            static_entries=static_entries,
            dynamic_entries=dynamic_entries,
            variables=variables,
        )
        if fallback_static.strip():
            _append_or_merge_prefix(prefix_messages, "system", fallback_static)

    if dynamic_entries and not rendered_dynamic_lore:
        fallback_dynamic = _resolve_slot_text(
            "world_info_after",
            macro_context=macro_context,
            char_name=char_name,
            char_title=char_title,
            system_persona=system_persona,
            user_name=user_name,
            user_persona=user_persona,
            enable_status_bar=enable_status_bar,
            enable_affinity=enable_affinity,
            initial_location=initial_location,
            current_affinity=current_affinity,
            static_entries=static_entries,
            dynamic_entries=dynamic_entries,
            variables=variables,
        )
        if fallback_dynamic.strip():
            depth_injections.append((1, len(prompts) + 1, "system", fallback_dynamic.strip()))

    if archived_summary:
        _append_or_merge_prefix(prefix_messages, "system", "【自动分块剧情摘要】\n" + archived_summary)
    if vault_static_memory.strip() and "memory_summary" not in excluded:
        _append_or_merge_prefix(prefix_messages, "system", vault_static_memory.strip())
    if arcadia_static_memory.strip():
        _append_or_merge_prefix(prefix_messages, "system", arcadia_static_memory.strip())
    if memory_note.strip():
        _append_or_merge_prefix(prefix_messages, "system", "【本会话剧情记忆】\n" + memory_note.strip())

    # 本轮检索结果随用户输入变化，放在历史之后、预设后置指令之前（100% 保护静态前缀 KV-Cache）。
    # 注意：阿卡狄亚终端动态状态走独立参数 arcadia_dynamic_memory，绝不混入 vault_dynamic_memory，
    # 避免开启阿卡狄亚终端后令 not vault_dynamic_memory.strip() 变假而意外关闭滚动历史摘要召回！
    recalled_messages = []
    if vault_dynamic_memory.strip() and "memory_summary" not in excluded:
        recalled_messages.append({"role": "system", "content": vault_dynamic_memory.strip()})
    if arcadia_dynamic_memory.strip():
        recalled_messages.append({"role": "system", "content": arcadia_dynamic_memory.strip()})
    if archived_history and not vault_dynamic_memory.strip():
        query = next((m["content"] for m in reversed(clean_history) if m["role"] == "user"), "")
        archived = clean_prompt_history(archived_history, keep_recent=0, filters=filters)
        excerpt, mem_hits = build_history_memory_with_hits(archived, query, 750)
        if excerpt:
            recalled_messages.append({"role": "system", "content": excerpt})
        if memory_hits_out is not None and mem_hits:
            memory_hits_out.extend(mem_hits)
    fixed_overhead = (
        sum(len(m["content"]) for m in prefix_messages)
        + sum(len(m["content"]) for m in recalled_messages)
        + sum(len(m["content"]) for m in suffix_messages)
        + sum(len(item[3]) for item in depth_injections)
    )
    # 若开启紧凑正文窗口（0TK 压缩），强制只发送最近 compact_keep_messages 条完整正文，更早剧情全交记忆库按需召回
    working_history = clean_history
    if compact_keep_messages is not None and compact_keep_messages >= 2 and len(clean_history) > compact_keep_messages:
        working_history = clean_history[-compact_keep_messages:]
    plugin_reserve_chars = max(0, int(reserve_plugin_tokens or 0)) * 2
    history_budget = max(2000, max_context_chars - fixed_overhead - plugin_reserve_chars)
    selected_history = _chunked_evict_history(working_history, history_budget)

    if "memory_summary" not in excluded and not vault_dynamic_memory.strip() and len(selected_history) < len(working_history):
        # 只有实际超出窗口时才为历史摘录预留空间，短对话维持原有编排。
        reserve = min(1000, history_budget // 5)
        candidate_history = _chunked_evict_history(working_history, history_budget - reserve)
        archived = working_history[:len(working_history) - len(candidate_history)]
        query = next((m["content"] for m in reversed(candidate_history) if m["role"] == "user"), "")
        room = history_budget - sum(len(m["content"]) for m in candidate_history)
        excerpt, mem_hits = build_history_memory_with_hits(archived, query, min(room, reserve))
        if excerpt:
            selected_history = candidate_history
            recalled_messages.append({"role": "system", "content": excerpt})
            if memory_hits_out is not None and mem_hits:
                memory_hits_out.extend(mem_hits)

    # 深度注入（Depth Injection）：
    # 先合并同一 depth + 同一 role 的注入块，再按 depth 从大到小插入（避免下标偏移）
    history_stream: List[Dict[str, str]] = list(selected_history)
    if depth_injections:
        grouped_by_depth: Dict[int, List[Dict[str, str]]] = {}
        for d, _ord, role, text in depth_injections:
            bucket = grouped_by_depth.setdefault(d, [])
            if bucket and bucket[-1]["role"] == role:
                bucket[-1]["content"] = bucket[-1]["content"] + "\n\n" + text
            else:
                bucket.append({"role": role, "content": text})

        for d in sorted(grouped_by_depth.keys(), reverse=True):
            items_to_insert = grouped_by_depth[d]
            insert_at = max(0, len(history_stream) - d)
            history_stream[insert_at:insert_at] = items_to_insert

    if recalled_messages:
        insert_before_last_user(history_stream, recalled_messages)
    messages = prefix_messages + history_stream + suffix_messages
    if not messages:
        messages = [
            {
                "role": "system",
                "content": f"你正在扮演角色「{char_name}」，与「{user_name}」进行沉浸式角色扮演。",
            }
        ]
    # 工坊注入和群聊指令也要参与最终预算，预览、发送与重新生成走同一套规则。
    # 仅在用户实际配置或推进过 story_state（非空 "{}" 默认占位）时才注入，
    # 避免未启用工坊的原生酒馆预设会话每轮被硬塞「时段：初夜 / 关系阶段：初遇」导致剧情原地踏步！
    has_configured_story_state = False
    if isinstance(story_state, dict):
        has_configured_story_state = bool(story_state)
    elif isinstance(story_state, str):
        raw_ss = story_state.strip()
        if raw_ss and raw_ss != "{}":
            has_configured_story_state = True
    if has_configured_story_state and "story_state" not in excluded:
        state = normalize_story_state(
            story_state, initial_location=initial_location, initial_affinity=current_affinity,
        )
        block = format_story_state_for_prompt(state, enable_affinity=enable_affinity)
        if block:
            if state.get("autoExtract", True):
                block += "\n\n" + (
                    STORY_STATE_PROTOCOL_PROMPT
                    if enable_affinity
                    else STORY_STATE_PROTOCOL_PROMPT_NO_AFFINITY
                )
            if messages[0]["role"] == "system":
                messages[0]["content"] += "\n\n" + block
            else:
                messages.insert(0, {"role": "system", "content": block})
    if config["authorNote"] and "author_note" not in excluded:
        messages.insert(max(1, len(messages) - config["authorNoteDepth"]), {
            "role": "system", "content": "【本轮导演补充指令】\n" + config["authorNote"],
        })
    if director_prompt:
        insert_before_trailing_prefill(messages, {"role": "system", "content": director_prompt})
    if banned_phrases:
        cleaned_bans: List[str] = []
        seen_bans: set[str] = set()
        for raw_phrase in banned_phrases:
            phrase = str(raw_phrase or "").strip()[:40]
            if phrase and phrase not in seen_bans:
                seen_bans.add(phrase)
                cleaned_bans.append(phrase)
            if len(cleaned_bans) >= 24:
                break
        if cleaned_bans:
            joined_bans = "、".join(f"「{p}」" for p in cleaned_bans)
            insert_before_trailing_prefill(
                messages,
                {
                    "role": "system",
                    "content": (
                        "【防复读文风约束（本轮避雷词）】\n"
                        f"以下表达近期已高频出现，请本轮尽量避免原样复读，改用更自然细腻的细节、动作或台词表达：{joined_bans}"
                    ),
                },
            )
    clean_whisper = str(director_whisper or "").strip()[:400]
    if clean_whisper:
        insert_before_trailing_prefill(
            messages,
            {
                "role": "system",
                "content": (
                    "【导演秘密纸条（仅对本轮生效，请自然融入剧情演出，严禁在正文中提及存在纸条或导演指令）】\n"
                    + clean_whisper
                ),
            },
        )
    clean_img_proto = str(inline_image_prompt_protocol or "").strip()
    if clean_img_proto:
        insert_before_trailing_prefill(messages, {"role": "system", "content": clean_img_proto})
    # 角色卡 MVU 动态变量快照注入（严格放在末尾动态区，绝不改动 messages[0] 静态前缀，100% 保护 KV-Cache）
    mvu_block = format_mvu_state_for_prompt(mvu_state_json)
    if mvu_block:
        insert_before_trailing_prefill(messages, {"role": "system", "content": mvu_block})
    history_ids = {id(m) for m in selected_history}
    prefix_ids = {id(m) for m in prefix_messages}
    if input_limit is not None:
        effective_input_limit = max(512, input_limit - max(0, int(reserve_plugin_tokens or 0))) if reserve_plugin_tokens else input_limit
        protected = {id(m) for m in messages if id(m) not in history_ids}
        if selected_history:
            protected.add(id(selected_history[-1]))
        try:
            messages = enforce_prompt_budget(messages, effective_input_limit, protected)
        except ValueError:
            if not preview_only:
                raise
            # 仅预览最小必需输入的实际开销，生成时仍严格执行预算。
            messages = [m for m in messages if id(m) in protected]
    if zone_usage is not None:
        for m in messages:
            zone = "prefix" if id(m) in prefix_ids else "history" if id(m) in history_ids else "dynamic"
            zone_usage[zone] = zone_usage.get(zone, 0) + estimate_messages_tokens([m])
    return messages
