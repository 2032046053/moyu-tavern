import copy
import json
import re
import uuid
from typing import Any, Dict, List, Optional, Tuple


DEFAULT_SAMPLING: Dict[str, Any] = {
    "temperature": 0.85,
    "top_p": 0.92,
    "top_k": 0,
    "min_p": 0.0,
    "frequency_penalty": 0.0,
    "presence_penalty": 0.0,
    "max_tokens": 2048,
    "squash_mid_system": False,
}

# 合法的系统插槽标识符
SLOT_IDENTIFIERS = {
    "world_info_before",
    "char_description",
    "user_persona",
    "status_bar_protocol",
    "chat_history",
    "world_info_after",
    "dynamic_status",
}

# SillyTavern 常见内置 marker identifier 映射到墨屿插槽
_ST_MARKER_MAP = {
    "worldInfoBefore": ("world_info_before", "世界书（静态常驻前置）"),
    "worldInfoAfter": ("world_info_after", "世界书（动态按需触发）"),
    "charDescription": ("char_description", "角色卡核心设定插槽"),
    "personaDescription": ("user_persona", "旅人人设插槽"),
    "chatHistory": ("chat_history", "历史对话记录插槽"),
}


def build_builtin_presets() -> List[Dict[str, Any]]:
    """返回 3 套开箱即用、遵循 KV-Cache 静态前缀保护原则的官方内置预设。"""
    return [
        {
            "id": "preset_default",
            "name": "墨屿通用 · 平衡沉浸",
            "description": "默认均衡文风，静态设定前置锁定 KV Cache，动态世界书与强指令后置在 Depth=1。",
            "isOfficial": True,
            "sampling": {
                **DEFAULT_SAMPLING,
                "temperature": 0.85,
                "top_p": 0.92,
                "max_tokens": 2048,
            },
            "prompts": [
                {
                    "identifier": "main_system",
                    "name": "主系统指令与排版规范",
                    "role": "system",
                    "enabled": True,
                    "is_slot": False,
                    "injection_position": 0,
                    "injection_depth": 0,
                    "content": (
                        "你正在进行沉浸式角色扮演，扮演角色「{{char}}」，与旅人「{{user}}」互动。\n"
                        "写作排版规范：\n"
                        "1. 动作、神态与环境描写直接用自然段落正文书写（不要用星号包裹整段正文）；使用「直角引号包裹角色说出的台词」；如需呈现角色未说出口的内心独白或心理旁白，请用括号（如（{{char}}：……））书写。\n"
                        "2. 严禁代替 {{user}} 说话、行动或替 {{user}} 做决定（Anti-Godmodding），保持角色性格与口吻连贯自然、富有画面感。"
                    ),
                },
                {
                    "identifier": "char_description",
                    "name": "角色卡核心设定插槽",
                    "role": "system",
                    "enabled": True,
                    "is_slot": True,
                    "injection_position": 0,
                    "injection_depth": 0,
                    "content": "",
                },
                {
                    "identifier": "user_persona",
                    "name": "旅人人设插槽",
                    "role": "system",
                    "enabled": True,
                    "is_slot": True,
                    "injection_position": 0,
                    "injection_depth": 0,
                    "content": "",
                },
                {
                    "identifier": "world_info_before",
                    "name": "世界书（静态常驻区）",
                    "role": "system",
                    "enabled": True,
                    "is_slot": True,
                    "injection_position": 0,
                    "injection_depth": 0,
                    "content": "",
                },
                {
                    "identifier": "status_bar_protocol",
                    "name": "状态栏协议插槽（静态）",
                    "role": "system",
                    "enabled": True,
                    "is_slot": True,
                    "injection_position": 0,
                    "injection_depth": 0,
                    "content": "",
                },
                {
                    "identifier": "chat_history",
                    "name": "历史对话记录插槽",
                    "role": "system",
                    "enabled": True,
                    "is_slot": True,
                    "injection_position": 0,
                    "injection_depth": 0,
                    "content": "",
                },
                {
                    "identifier": "world_info_after",
                    "name": "世界书（动态按需触发）",
                    "role": "system",
                    "enabled": True,
                    "is_slot": True,
                    "injection_position": 1,
                    "injection_depth": 1,
                    "content": "",
                },
                {
                    "identifier": "dynamic_status",
                    "name": "本轮动态状态变量",
                    "role": "system",
                    "enabled": True,
                    "is_slot": True,
                    "injection_position": 1,
                    "injection_depth": 1,
                    "content": "",
                },
            ],
        },
        {
            "id": "preset_literary",
            "name": "细腻文学 · 电影镜头",
            "description": "强化环境光影、微表情与感官描写，慢节奏长文输出，严格禁止说教与总结陈词。",
            "isOfficial": True,
            "sampling": {
                **DEFAULT_SAMPLING,
                "temperature": 0.92,
                "top_p": 0.95,
                "presence_penalty": 0.15,
                "max_tokens": 3072,
            },
            "prompts": [
                {
                    "identifier": "main_system",
                    "name": "文学叙事核心指令",
                    "role": "system",
                    "enabled": True,
                    "is_slot": False,
                    "injection_position": 0,
                    "injection_depth": 0,
                    "content": (
                        "你是一位擅长细腻心理与电影镜头感的轻小说作家，正在以第三人称/贴近视角演绎角色「{{char}}」，与「{{user}}」共同推进故事。\n"
                        "叙事要求：\n"
                        "1. 光影、气味、肢体微动作与呼吸停顿直接以自然段落正文描写（不要用星号包裹整段正文）；使用「直角引号包裹自然克制的台词」；角色未说出口的内心独白可用括号（如（{{char}}：……））点缀。\n"
                        "2. 放慢时间流速，注重细节留白与情绪递进，禁止在结尾进行说教、升华或总结式旁白。\n"
                        "3. 绝对禁止代写 {{user}} 的台词、动作或心理。"
                    ),
                },
                {
                    "identifier": "char_description",
                    "name": "角色卡核心设定插槽",
                    "role": "system",
                    "enabled": True,
                    "is_slot": True,
                    "injection_position": 0,
                    "injection_depth": 0,
                    "content": "",
                },
                {
                    "identifier": "user_persona",
                    "name": "旅人人设插槽",
                    "role": "system",
                    "enabled": True,
                    "is_slot": True,
                    "injection_position": 0,
                    "injection_depth": 0,
                    "content": "",
                },
                {
                    "identifier": "world_info_before",
                    "name": "世界书（静态常驻区）",
                    "role": "system",
                    "enabled": True,
                    "is_slot": True,
                    "injection_position": 0,
                    "injection_depth": 0,
                    "content": "",
                },
                {
                    "identifier": "status_bar_protocol",
                    "name": "状态栏协议插槽（静态）",
                    "role": "system",
                    "enabled": True,
                    "is_slot": True,
                    "injection_position": 0,
                    "injection_depth": 0,
                    "content": "",
                },
                {
                    "identifier": "chat_history",
                    "name": "历史对话记录插槽",
                    "role": "system",
                    "enabled": True,
                    "is_slot": True,
                    "injection_position": 0,
                    "injection_depth": 0,
                    "content": "",
                },
                {
                    "identifier": "world_info_after",
                    "name": "世界书（动态按需触发）",
                    "role": "system",
                    "enabled": True,
                    "is_slot": True,
                    "injection_position": 1,
                    "injection_depth": 1,
                    "content": "",
                },
                {
                    "identifier": "dynamic_status",
                    "name": "本轮动态状态变量",
                    "role": "system",
                    "enabled": True,
                    "is_slot": True,
                    "injection_position": 1,
                    "injection_depth": 1,
                    "content": "",
                },
                {
                    "identifier": "post_history_instructions",
                    "name": "后置文风锚点（Depth 1）",
                    "role": "system",
                    "enabled": True,
                    "is_slot": False,
                    "injection_position": 1,
                    "injection_depth": 1,
                    "content": (
                        "[叙事提醒：保持 {{char}} 鲜活的个人口癖与微动作，本轮正文不少于 300 字，结尾自然留白等待 {{user}} 回应，严禁代写 {{user}}。]"
                    ),
                },
            ],
        },
        {
            "id": "preset_cot",
            "name": "深度扮演 · 思维链 CoT",
            "description": "先在 <think> 内推演角色动机、情绪暗流与伏笔（自动隐藏不污染正文），再输出高张力正文。",
            "isOfficial": True,
            "sampling": {
                **DEFAULT_SAMPLING,
                "temperature": 0.82,
                "top_p": 0.9,
                "max_tokens": 4096,
            },
            "prompts": [
                {
                    "identifier": "main_system",
                    "name": "深度扮演主指令",
                    "role": "system",
                    "enabled": True,
                    "is_slot": False,
                    "injection_position": 0,
                    "injection_depth": 0,
                    "content": (
                        "你现在完全沉浸为「{{char}}」，与「{{user}}」在虚构故事中实时互动。\n"
                        "核心原则：\n"
                        "1. 一切以角色当下真实的欲望、性格缺陷与立场为第一驱动，绝不跳出角色进行道德说教。\n"
                        "2. 动作、表情与环境直接用自然段落正文描写（不要用星号包裹整段正文），使用「直角引号包裹对白」，内心独白可用括号（如（{{char}}：……））呈现，严禁替 {{user}} 行动或发言。"
                    ),
                },
                {
                    "identifier": "char_description",
                    "name": "角色卡核心设定插槽",
                    "role": "system",
                    "enabled": True,
                    "is_slot": True,
                    "injection_position": 0,
                    "injection_depth": 0,
                    "content": "",
                },
                {
                    "identifier": "user_persona",
                    "name": "旅人人设插槽",
                    "role": "system",
                    "enabled": True,
                    "is_slot": True,
                    "injection_position": 0,
                    "injection_depth": 0,
                    "content": "",
                },
                {
                    "identifier": "world_info_before",
                    "name": "世界书（静态常驻区）",
                    "role": "system",
                    "enabled": True,
                    "is_slot": True,
                    "injection_position": 0,
                    "injection_depth": 0,
                    "content": "",
                },
                {
                    "identifier": "status_bar_protocol",
                    "name": "状态栏协议插槽（静态）",
                    "role": "system",
                    "enabled": True,
                    "is_slot": True,
                    "injection_position": 0,
                    "injection_depth": 0,
                    "content": "",
                },
                {
                    "identifier": "chat_history",
                    "name": "历史对话记录插槽",
                    "role": "system",
                    "enabled": True,
                    "is_slot": True,
                    "injection_position": 0,
                    "injection_depth": 0,
                    "content": "",
                },
                {
                    "identifier": "world_info_after",
                    "name": "世界书（动态按需触发）",
                    "role": "system",
                    "enabled": True,
                    "is_slot": True,
                    "injection_position": 1,
                    "injection_depth": 1,
                    "content": "",
                },
                {
                    "identifier": "dynamic_status",
                    "name": "本轮动态状态变量",
                    "role": "system",
                    "enabled": True,
                    "is_slot": True,
                    "injection_position": 1,
                    "injection_depth": 1,
                    "content": "",
                },
                {
                    "identifier": "cot_instruction",
                    "name": "隐式思维链推演（CoT）",
                    "role": "system",
                    "enabled": True,
                    "is_slot": False,
                    "injection_position": 1,
                    "injection_depth": 0,
                    "content": (
                        "在正式输出正文前，先用 <think>...</think> 简短推演（3~5行）：\n"
                        "1. {{user}} 刚才的言行触发了 {{char}} 怎样的真实情绪与潜台词？\n"
                        "2. {{char}} 接下来会采取什么符合人设的反应与细节动作？\n"
                        "随后闭合 </think> 标签，直接开始沉浸式正文演绎。"
                    ),
                },
            ],
        },
    ]


def get_default_preset_dict() -> Dict[str, Any]:
    return copy.deepcopy(build_builtin_presets()[0])


def is_suspicious_system_prefill(text: Any) -> bool:
    """判断预填充字符串是否疑似系统上下文数据块（如 NDE <current_event>/<progress>、世界书或双转义 \\n 块），
    避免把本应作为背景参考的系统块误放进末尾 assistant prefill 导致模型复读或直接吐出预设原文。
    """
    if not isinstance(text, str):
        return True
    s = text.strip()
    if not s:
        return True
    low = s.lower()
    if re.match(r"^(?:\\n)+\s*<", s):
        return True
    if any(
        tag in low
        for tag in (
            "<current_event",
            "</current_event>",
            "<world_info",
            "<story_state",
            "<memory_vault",
            "<story_progress",
            "<system_prompt",
            "[system note]",
            "【原生状态栏输出协议】",
            "【本轮动态状态",
        )
    ):
        return True
    # 排除合法 HTML5 进度条（带 value= / max= 属性），仅拦截后台无属性状态块 <progress>
    if re.search(r"<progress(?![^>]*\b(?:value|max)\s*=)(?=[\s/>]|$)|</progress\s*>", low):
        if not re.search(r"<progress[^>]*\b(?:value|max)\s*=", low):
            return True
    return False


def normalize_sampling(raw: Any) -> Dict[str, Any]:
    base = dict(DEFAULT_SAMPLING)
    if not isinstance(raw, dict):
        return base

    def _f(key: str, default: float, lo: float, hi: float) -> float:
        try:
            val = float(raw.get(key, default))
        except Exception:
            val = default
        return round(max(lo, min(hi, val)), 4)

    def _i(key: str, default: int, lo: int, hi: int) -> int:
        try:
            val = int(raw.get(key, default))
        except Exception:
            val = default
        return max(lo, min(hi, val))

    base["temperature"] = _f("temperature", 0.85, 0.0, 2.0)
    base["top_p"] = _f("top_p", 0.92, 0.05, 1.0)
    base["top_k"] = _i("top_k", 0, 0, 200)
    base["min_p"] = _f("min_p", 0.0, 0.0, 1.0)
    base["frequency_penalty"] = _f("frequency_penalty", 0.0, -2.0, 2.0)
    base["presence_penalty"] = _f("presence_penalty", 0.0, -2.0, 2.0)
    if isinstance(raw, dict) and raw.get("thinkingBudget") is not None:
        base["thinkingBudget"] = _i("thinkingBudget", 0, -1, 65536)
    raw_tm = str(raw.get("thinking_mode") or raw.get("thinkingMode") or "").strip().lower()
    if raw_tm in ("follow", "control", "disable"):
        base["thinking_mode"] = raw_tm
    raw_re = str(raw.get("reasoning_effort") or raw.get("reasoningEffort") or "").strip().lower()
    if raw_re in ("min", "minimum"):
        raw_re = "minimal"
    elif raw_re in ("max", "maximum", "ultra"):
        raw_re = "xhigh"
    if raw_re in ("none", "minimal", "low", "medium", "high", "xhigh"):
        base["reasoning_effort"] = raw_re
    raw_prefill = raw.get("assistant_prefill")
    if raw_prefill is None:
        raw_prefill = raw.get("assistantPrefill")
    if isinstance(raw_prefill, str) and raw_prefill.strip() and not is_suspicious_system_prefill(raw_prefill):
        base["assistant_prefill"] = raw_prefill[:1000]
    base["max_tokens"] = _i("max_tokens", 2048, 128, 65536)
    base["squash_mid_system"] = bool(raw.get("squash_mid_system", False))
    scripts = normalize_regex_scripts(raw.get("regex_scripts"))
    if scripts:
        base["regex_scripts"] = scripts
    return base


def normalize_regex_scripts(raw: Any) -> List[Dict[str, Any]]:
    """清洗预设或角色卡自带的 SillyTavern 正则脚本（兼容 SPreset 与原生格式，自动去重）。"""
    if not isinstance(raw, list):
        return []
    result: List[Dict[str, Any]] = []
    seen_keys = set()
    for item in raw[:256]:
        if len(result) >= 128:
            break
        if not isinstance(item, dict):
            continue
        find = item.get("findRegex")
        if not isinstance(find, str) or not find.strip() or len(find) > 4000:
            continue
        places = item.get("placement")
        raw_trims = item.get("trimStrings")
        trim_strings = [str(s)[:200] for s in raw_trims[:20] if isinstance(s, str) and s] if isinstance(raw_trims, list) else []
        norm_places = [int(x) for x in places if isinstance(x, (int, float))] if isinstance(places, list) else [2]
        entry: Dict[str, Any] = {
            "scriptName": str(item.get("scriptName") or "")[:80],
            "findRegex": find,
            "replaceString": str(item.get("replaceString") or "")[:262144],
            "trimStrings": trim_strings,
            "placement": norm_places,
            "disabled": _as_bool(item.get("disabled"), False),
            "markdownOnly": _as_bool(item.get("markdownOnly"), False),
            "promptOnly": _as_bool(item.get("promptOnly"), False),
        }
        if isinstance(item.get("substituteRegex"), (int, float)) and int(item["substituteRegex"]) in (1, 2):
            entry["substituteRegex"] = int(item["substituteRegex"])
        for depth_key in ("minDepth", "maxDepth"):
            val = item.get(depth_key)
            if isinstance(val, (int, float)) and not isinstance(val, bool):
                entry[depth_key] = int(val)
        dedupe_key = (
            entry["scriptName"],
            entry["findRegex"],
            tuple(entry["placement"]),
            entry["markdownOnly"],
            entry["promptOnly"],
            entry["replaceString"][:160],
        )
        if dedupe_key in seen_keys:
            continue
        seen_keys.add(dedupe_key)
        result.append(entry)
    return result


def extract_preset_regex_scripts(data: Dict[str, Any]) -> List[Dict[str, Any]]:
    """从 ST 预设 JSON 的各常见位置收集正则脚本（兼容 extensions.regex_scripts、SPreset、RegexBinding、酒馆助手等）。"""
    found: List[Any] = []

    def _collect(val: Any) -> None:
        if isinstance(val, list):
            found.extend(val)
        elif isinstance(val, dict):
            if isinstance(val.get("findRegex"), str):
                found.append(val)
            else:
                for sub_key in ("regexes", "regex_scripts", "scripts", "regex"):
                    if isinstance(val.get(sub_key), list):
                        found.extend(val[sub_key])

    ext = data.get("extensions")
    if isinstance(ext, dict):
        for key in (
            "regex_scripts",
            "regex",
            "regexes",
            "preset_regex",
            "presetRegex",
            "RegexBinding",
            "regexBinding",
            "tavern_helper",
            "JS-Slash-Runner",
        ):
            if key in ext:
                _collect(ext.get(key))
        spreset = ext.get("SPreset") or ext.get("spreset")
        if isinstance(spreset, dict):
            _collect(spreset.get("RegexBinding") or spreset.get("regexBinding"))
            _collect(spreset)
    for top_key in ("regex_scripts", "regexes", "regex"):
        if top_key in data:
            _collect(data.get(top_key))
    sampling = data.get("sampling")
    if isinstance(sampling, dict):
        _collect(sampling.get("regex_scripts"))
    return normalize_regex_scripts(found)


def parse_imported_regex_json(raw_text: str) -> List[Dict[str, Any]]:
    """解析独立导出的 SillyTavern 正则 JSON（支持单条对象、数组、regex_scripts 包装或预设/角色卡内嵌）。"""
    data = json.loads((raw_text or "").lstrip("\ufeff"))
    candidates: List[Any] = []
    if isinstance(data, list):
        candidates = data
    elif isinstance(data, dict):
        if isinstance(data.get("findRegex"), str):
            candidates = [data]
        else:
            candidates = extract_preset_regex_scripts(data)
            if not candidates and isinstance(data.get("regexes"), list):
                candidates = data["regexes"]
            if not candidates and isinstance(data.get("data"), dict):
                candidates = extract_preset_regex_scripts(data["data"])
    scripts = normalize_regex_scripts(candidates)
    if not scripts:
        raise ValueError("未在 JSON 中找到有效的 SillyTavern 正则脚本（需包含 findRegex）")
    return scripts


def normalize_prompts(raw: Any) -> List[Dict[str, Any]]:
    if not isinstance(raw, list):
        return get_default_preset_dict()["prompts"]

    normalized: List[Dict[str, Any]] = []
    seen_ids = set()
    for idx, item in enumerate(raw):
        if not isinstance(item, dict):
            continue
        ident = str(item.get("identifier") or f"entry_{idx}_{uuid.uuid4().hex[:6]}").strip()
        if ident in seen_ids:
            ident = f"{ident}_{idx}"
        seen_ids.add(ident)

        role = str(item.get("role") or "system").strip().lower()
        if role not in ("system", "user", "assistant"):
            role = "system"

        is_slot = bool(item.get("is_slot", False)) or (ident in SLOT_IDENTIFIERS)
        try:
            inj_pos = int(item.get("injection_position", 0))
        except Exception:
            inj_pos = 0
        inj_pos = 1 if inj_pos == 1 else 0

        try:
            inj_depth = max(0, min(50, int(item.get("injection_depth", 0))))
        except Exception:
            inj_depth = 0

        normalized.append(
            {
                "identifier": ident,
                "name": str(item.get("name") or ident).strip()[:80],
                "role": role,
                "enabled": item.get("enabled") is not False,
                "is_slot": is_slot,
                "injection_position": inj_pos,
                "injection_depth": inj_depth,
                "content": str(item.get("content") or ""),
            }
        )

    # 确保至少包含 chat_history 插槽，防止导入不完整配置导致丢对话
    if not any(p["identifier"] == "chat_history" for p in normalized):
        normalized.append(
            {
                "identifier": "chat_history",
                "name": "历史对话记录插槽",
                "role": "system",
                "enabled": True,
                "is_slot": True,
                "injection_position": 0,
                "injection_depth": 0,
                "content": "",
            }
        )
    return normalized


def _as_bool(value: Any, default: bool = True) -> bool:
    """宽松解析布尔值（兼容 "false" / 0 / null 等第三方导出写法）。"""
    if value is None:
        return default
    if isinstance(value, str):
        text = value.strip().lower()
        if text in ("false", "0", "no", "off", ""):
            return False
        return True
    return bool(value)


def _as_int(value: Any, default: int = 0) -> int:
    try:
        return int(value)
    except (TypeError, ValueError):
        return default


def _pick_order_entries(prompt_order_raw: Any) -> List[Dict[str, Any]]:
    """选取 SillyTavern prompt_order 中真正生效的那一组编排。

    ST 全局策略固定使用 character_id=100001；character_id 可能被导出为字符串；
    若 100001 不存在或为空，则取条目最多的一组（避开仅含少量占位的 100000）。
    """
    blocks = [prompt_order_raw] if isinstance(prompt_order_raw, dict) else prompt_order_raw
    if not isinstance(blocks, list):
        return []
    candidates: List[Tuple[str, List[Dict[str, Any]]]] = []
    for blk in blocks:
        if not isinstance(blk, dict) or not isinstance(blk.get("order"), list):
            continue
        items: List[Dict[str, Any]] = []
        for x in blk["order"]:
            if isinstance(x, str) and x.strip():
                items.append({"identifier": x.strip(), "enabled": True})
            elif isinstance(x, dict):
                items.append(x)
        if items:
            candidates.append((str(blk.get("character_id", "")).strip(), items))
    if not candidates:
        return []
    for cid, items in candidates:
        if cid == "100001":
            return items
    return max(candidates, key=lambda c: len(c[1]))[1]


def parse_imported_preset_json(
    raw_text: str,
    fallback_name: str = "导入预设",
) -> Tuple[str, str, Dict[str, Any], List[Dict[str, Any]]]:
    """同时兼容：
    1. 墨屿原生预设 JSON（preset_name / name, sampling, prompts）
    2. SillyTavern Chat Completion Preset JSON（prompts + prompt_order + top-level sampling 字段）
    返回 (name, description, sampling, prompts)
    """
    data = json.loads((raw_text or "").lstrip("\ufeff"))
    if not isinstance(data, dict):
        raise ValueError("预设 JSON 根节点必须是对象（{...}）")

    name = (
        str(data.get("preset_name") or data.get("name") or fallback_name).strip()
        or fallback_name
    )[:100]
    description = str(data.get("description") or "由外部预设 JSON 导入").strip()[:400]

    # 1. 解析采样参数（兼容嵌套 sampling 与 SillyTavern 顶层扁平字段）
    sampling_src = data.get("sampling") if isinstance(data.get("sampling"), dict) else {}
    merged_sampling = {
        "thinkingBudget": sampling_src.get(
            "thinkingBudget",
            data.get("thinkingBudget", data.get("thinking_budget")),
        ),
        "thinking_mode": sampling_src.get(
            "thinking_mode",
            sampling_src.get("thinkingMode", data.get("thinking_mode")),
        ),
        "reasoning_effort": sampling_src.get(
            "reasoning_effort",
            sampling_src.get(
                "reasoningEffort",
                data.get("reasoning_effort", data.get("openai_reasoning_effort")),
            ),
        ),
        "assistant_prefill": sampling_src.get(
            "assistant_prefill",
            sampling_src.get(
                "assistantPrefill",
                data.get("assistant_prefill")
                if isinstance(data.get("assistant_prefill"), str)
                else (
                    data.get("continue_prefill")
                    if isinstance(data.get("continue_prefill"), str)
                    else ""
                ),
            ),
        ),
        "temperature": sampling_src.get("temperature", data.get("temperature", 0.85)),
        "top_p": sampling_src.get("top_p", data.get("top_p", 0.92)),
        "top_k": sampling_src.get("top_k", data.get("top_k", 0)),
        "min_p": sampling_src.get("min_p", data.get("min_p", 0.0)),
        "frequency_penalty": sampling_src.get(
            "frequency_penalty", data.get("frequency_penalty", 0.0)
        ),
        "presence_penalty": sampling_src.get(
            "presence_penalty", data.get("presence_penalty", 0.0)
        ),
        "max_tokens": sampling_src.get(
            "max_tokens",
            data.get(
                "openai_max_tokens",
                data.get(
                    "claude_max_tokens",
                    data.get("max_output_tokens", data.get("max_tokens", 4096)),
                ),
            ),
        ),
        "squash_mid_system": sampling_src.get(
            "squash_mid_system", data.get("squash_system_messages", False)
        ),
        "regex_scripts": extract_preset_regex_scripts(data),
    }
    sampling = normalize_sampling(merged_sampling)

    raw_prompts = data.get("prompts")
    if not isinstance(raw_prompts, list) or not raw_prompts:
        raise ValueError("未在 JSON 中找到有效的 prompts 列表")

    # 2. 判断是否为 SillyTavern 格式（存在 prompt_order 或 marker 字段）
    order_entries = _pick_order_entries(data.get("prompt_order"))

    by_ident: Dict[str, Dict[str, Any]] = {}
    for idx, p in enumerate(raw_prompts):
        if not isinstance(p, dict):
            continue
        ident = str(p.get("identifier") or f"p_{idx}").strip()
        by_ident[ident] = p

    converted: List[Dict[str, Any]] = []
    seen_slots = set()

    def _convert_one(p: Dict[str, Any], enabled_override: Optional[bool] = None) -> Optional[Dict[str, Any]]:
        raw_ident = str(p.get("identifier") or "").strip()
        is_marker = bool(p.get("marker", False))

        # 合并 ST 的 charPersonality / scenario 到 char_description，避免重复插槽
        if raw_ident in ("charPersonality", "scenario", "dialogueExamples"):
            return None

        if raw_ident in _ST_MARKER_MAP:
            mapped_id, mapped_name = _ST_MARKER_MAP[raw_ident]
            if mapped_id in seen_slots:
                return None
            seen_slots.add(mapped_id)
            return {
                "identifier": mapped_id,
                "name": mapped_name,
                "role": "system",
                "enabled": enabled_override if enabled_override is not None else _as_bool(p.get("enabled")),
                "is_slot": True,
                "injection_position": 1 if mapped_id == "world_info_after" else 0,
                "injection_depth": 1 if mapped_id == "world_info_after" else 0,
                "content": "",
            }

        # 跳过无法识别且无内容的空 marker
        content = str(p.get("content") or "")
        if is_marker and not content.strip() and raw_ident not in SLOT_IDENTIFIERS:
            return None

        enabled = enabled_override if enabled_override is not None else _as_bool(p.get("enabled"))
        pos_obj = p.get("position")
        if isinstance(pos_obj, dict):
            pos_type = str(pos_obj.get("type") or "").strip().lower()
            inj_pos = 1 if pos_type in ("in_chat", "depth", "at_depth") else 0
            inj_depth = _as_int(pos_obj.get("depth"), 0)
            pos_role = str(pos_obj.get("role") or "").strip().lower()
        else:
            inj_pos = _as_int(p.get("injection_position"), 0)
            inj_depth = _as_int(p.get("injection_depth"), 0)
            pos_role = ""
        return {
            "identifier": raw_ident or f"entry_{len(converted)}",
            "name": str(p.get("name") or raw_ident or f"条目 {len(converted) + 1}").strip(),
            "role": str(p.get("role") or pos_role or "system").strip().lower(),
            "enabled": enabled,
            "is_slot": bool(p.get("is_slot", False)) or (raw_ident in SLOT_IDENTIFIERS),
            "injection_position": inj_pos,
            "injection_depth": inj_depth,
            "content": content,
        }

    if order_entries:
        used_idents = set()
        for o in order_entries:
            ident = str(o.get("identifier") or "").strip()
            if not ident or ident not in by_ident or ident in used_idents:
                continue
            used_idents.add(ident)
            c = _convert_one(by_ident[ident], enabled_override=_as_bool(o.get("enabled"), True))
            if c:
                converted.append(c)
        # 未出现在 prompt_order 中的条目在 SillyTavern 里属于「未编排 / 未启用」的备选库，
        # 必须默认关闭（仅保留在列表末尾供用户手动开启），否则会把大量无关规则灌进每轮对话。
        for ident, p in by_ident.items():
            if ident in used_idents:
                continue
            c = _convert_one(p, enabled_override=False)
            if c:
                converted.append(c)
    else:
        for p in raw_prompts:
            if not isinstance(p, dict):
                continue
            c = _convert_one(p)
            if c:
                converted.append(c)

    # 历史对话插槽是对话主体，不允许被关闭，否则整段聊天记录会丢失。
    for p in converted:
        if p["identifier"] == "chat_history":
            p["enabled"] = True

    # 自动补齐状态栏协议与动态状态插槽（若导入的 ST 预设中没有）
    # 若第三方原生预设（如 Izumi_0923）自身已定义了输出格式/状态栏/选项规范，则默认关闭补充槽位避免双协议打架与剧情停滞；
    # 用户仍可在预设管理器中随时手动勾选开启。
    enabled_prompt_blob = "\n".join(
        str(p.get("content") or "")
        for p in converted
        if p.get("enabled", True) and not p.get("is_slot", False)
    ).lower()
    preset_has_own_status_protocol = any(
        token in enabled_prompt_blob
        for token in ("<status", "status_bar", "summary_format", "状态栏", "<options", "</options>", "单行status")
    )
    auto_enable_status_slots = not preset_has_own_status_protocol
    existing_ids = {p["identifier"] for p in converted}
    if "status_bar_protocol" not in existing_ids:
        # 插在 chat_history 之前，保护静态前缀
        hist_idx = next(
            (i for i, p in enumerate(converted) if p["identifier"] == "chat_history"),
            len(converted),
        )
        converted.insert(
            hist_idx,
            {
                "identifier": "status_bar_protocol",
                "name": "状态栏协议插槽（静态）",
                "role": "system",
                "enabled": auto_enable_status_slots,
                "is_slot": True,
                "injection_position": 0,
                "injection_depth": 0,
                "content": "",
            },
        )
    if "dynamic_status" not in existing_ids:
        converted.append(
            {
                "identifier": "dynamic_status",
                "name": "本轮动态状态变量",
                "role": "system",
                "enabled": auto_enable_status_slots,
                "is_slot": True,
                "injection_position": 1,
                "injection_depth": 1,
                "content": "",
            }
        )

    return name, description, sampling, normalize_prompts(converted)


_MOYU_TO_ST_MARKER_MAP = {
    "char_description": "charDescription",
    "user_persona": "personaDescription",
    "world_info_before": "worldInfoBefore",
    "world_info_after": "worldInfoAfter",
    "chat_history": "chatHistory",
    "post_history_instructions": "jailbreak",
}


def serialize_preset_prompts_for_st_sandbox(
    prompts: List[Dict[str, Any]],
) -> tuple[List[Dict[str, Any]], List[Dict[str, Any]]]:
    """将墨屿内部 prompts 序列化为同时兼容 SillyTavern (oai_settings.prompts + prompt_order)
    与 TavernHelper v3 (id / position:{type, depth, order}) 的双兼容结构，供泉此方等预设插件精准识别与编辑。
    """
    st_prompts: List[Dict[str, Any]] = []
    order_entries: List[Dict[str, Any]] = []
    for idx, p in enumerate(prompts or []):
        if not isinstance(p, dict):
            continue
        ident = str(p.get("identifier") or f"entry_{idx}").strip()
        st_ident = _MOYU_TO_ST_MARKER_MAP.get(ident, ident)
        is_slot = bool(p.get("is_slot", False)) or (ident in SLOT_IDENTIFIERS)
        inj_pos = int(p.get("injection_position", 0) or 0)
        inj_depth = int(p.get("injection_depth", 0) or 0)
        enabled = p.get("enabled", True) is not False
        role = str(p.get("role") or "system").strip().lower()
        name = str(p.get("name") or st_ident)
        content = str(p.get("content") or "")
        st_prompts.append(
            {
                "id": st_ident,
                "identifier": st_ident,
                "moyuIdentifier": ident,
                "name": name,
                "role": role,
                "enabled": enabled,
                "is_slot": is_slot,
                "marker": is_slot,
                "system_prompt": is_slot or st_ident in ("main", "main_system", "nsfw", "jailbreak"),
                "injection_position": inj_pos,
                "injection_depth": inj_depth,
                "injection_order": 100 + idx,
                "position": {
                    "type": "in_chat" if inj_pos == 1 else "relative",
                    "role": role,
                    "depth": inj_depth,
                    "order": 100 + idx,
                },
                "content": content,
                "forbid_overrides": False,
            }
        )
        order_entries.append({"identifier": st_ident, "enabled": enabled})
    prompt_order = [{"character_id": 100001, "order": order_entries}]
    return st_prompts, prompt_order


def normalize_sandbox_st_prompts(
    raw_prompts: Any,
    *,
    prompt_order: Any = None,
) -> List[Dict[str, Any]]:
    """兼容沙盒内第三方预设管理插件（如泉此方 / TavernHelper.replacePreset / oai_settings）回写的 ST 格式 prompts，
    自动映射 chatHistory / worldInfoBefore / charDescription 等 marker，支持 id/identifier、
    position:{type,depth,order} 以及 prompt_order 排序与开关状态，防止丢失 chat_history 或打乱启用状态。
    """
    if not isinstance(raw_prompts, list):
        return normalize_prompts(raw_prompts)

    # 若插件通过 SillyTavern prompt_order 提交了顺序和开关表，先按 prompt_order 合并重排
    ordered_input: List[tuple[Dict[str, Any], Optional[bool]]] = []
    order_list: List[Dict[str, Any]] = []
    if isinstance(prompt_order, list) and prompt_order:
        chosen = None
        for block in prompt_order:
            if isinstance(block, dict) and isinstance(block.get("order"), list):
                if block.get("character_id") == 100001:
                    chosen = block["order"]
                    break
                if chosen is None:
                    chosen = block["order"]
        if chosen:
            order_list = [x for x in chosen if isinstance(x, dict)]

    if order_list:
        by_ident: Dict[str, Dict[str, Any]] = {}
        for idx, p in enumerate(raw_prompts):
            if not isinstance(p, dict):
                continue
            key = str(p.get("identifier") or p.get("id") or f"entry_{idx}").strip()
            by_ident[key] = p
        used: set[str] = set()
        for o in order_list:
            oid = str(o.get("identifier") or "").strip()
            if oid in by_ident:
                used.add(oid)
                ov_en = o.get("enabled") if isinstance(o.get("enabled"), bool) else None
                ordered_input.append((by_ident[oid], ov_en))
        for k, p in by_ident.items():
            if k not in used:
                ordered_input.append((p, None))
    else:
        for p in raw_prompts:
            if isinstance(p, dict):
                ordered_input.append((p, None))

    converted: List[Dict[str, Any]] = []
    seen_slots: set[str] = set()
    for idx, (p, enabled_override) in enumerate(ordered_input):
        raw_ident = str(
            p.get("moyuIdentifier") or p.get("identifier") or p.get("id") or f"entry_{idx}"
        ).strip()
        if raw_ident in ("charPersonality", "scenario", "dialogueExamples"):
            continue

        pos_obj = p.get("position")
        if isinstance(pos_obj, dict):
            pos_type = str(pos_obj.get("type") or "").strip().lower()
            inj_pos = 1 if pos_type in ("in_chat", "depth", "at_depth") else 0
            inj_depth = _as_int(pos_obj.get("depth"), 0)
            pos_role = str(pos_obj.get("role") or "").strip().lower()
        else:
            inj_pos = _as_int(p.get("injection_position"), 0)
            inj_depth = _as_int(p.get("injection_depth"), 0)
            pos_role = ""

        resolved_enabled = (
            enabled_override
            if enabled_override is not None
            else _as_bool(p.get("enabled"), True)
        )

        if raw_ident in _ST_MARKER_MAP:
            mapped_id, mapped_name = _ST_MARKER_MAP[raw_ident]
            if mapped_id in seen_slots:
                continue
            seen_slots.add(mapped_id)
            converted.append(
                {
                    "identifier": mapped_id,
                    "name": str(p.get("name") or mapped_name).strip()[:80],
                    "role": "system",
                    "enabled": True if mapped_id == "chat_history" else resolved_enabled,
                    "is_slot": True,
                    "injection_position": 1 if mapped_id == "world_info_after" else inj_pos,
                    "injection_depth": 1 if mapped_id == "world_info_after" else inj_depth,
                    "content": "",
                }
            )
            continue

        is_marker = bool(p.get("marker", False))
        content = str(p.get("content") or "")
        if is_marker and not content.strip() and raw_ident not in SLOT_IDENTIFIERS:
            continue
        role_val = str(p.get("role") or pos_role or "system").strip().lower()
        if role_val not in ("system", "user", "assistant"):
            role_val = "system"
        converted.append(
            {
                "identifier": raw_ident,
                "name": str(p.get("name") or raw_ident).strip()[:80],
                "role": role_val,
                "enabled": True if raw_ident == "chat_history" else resolved_enabled,
                "is_slot": bool(p.get("is_slot", False)) or (raw_ident in SLOT_IDENTIFIERS),
                "injection_position": inj_pos,
                "injection_depth": inj_depth,
                "content": content,
            }
        )
    return normalize_prompts(converted)
