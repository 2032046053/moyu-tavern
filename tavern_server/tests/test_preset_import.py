"""SillyTavern 预设导入：prompt_order 生效范围、未编排条目、变量宏的回归测试。"""

from __future__ import annotations

import json

from app.engine.macro_and_status import expand_macros, expand_st_macros
from app.engine.preset_engine import parse_imported_preset_json
from app.engine.prompt_builder import build_tavern_messages


def _st_preset(order_blocks, extra_prompts=()):
    prompts = [
        {"identifier": "main", "name": "主规则", "role": "system", "content": "正文规则：第三人称，每次 300 字以上。"},
        {"identifier": "worldInfoBefore", "marker": True},
        {"identifier": "charDescription", "marker": True},
        {"identifier": "chatHistory", "marker": True},
        {"identifier": "jailbreak", "name": "后置规则", "role": "system", "content": "收尾规则：不要替用户发言。"},
        {"identifier": "alt_style_a", "name": "备选文风A", "role": "system", "content": "无关规则A：写成诗歌。"},
        {"identifier": "alt_style_b", "name": "备选文风B", "role": "system", "content": "无关规则B：全程英文。"},
        {"identifier": "alt_with_flag", "name": "自带 enabled", "role": "system", "enabled": True,
         "content": "无关规则C：自带 enabled=true 也不应启用。"},
        *extra_prompts,
    ]
    return json.dumps({"name": "测试预设", "prompts": prompts, "prompt_order": order_blocks}, ensure_ascii=False)


ORDER = [
    {"identifier": "main", "enabled": True},
    {"identifier": "worldInfoBefore", "enabled": True},
    {"identifier": "charDescription", "enabled": True},
    {"identifier": "chatHistory", "enabled": True},
    {"identifier": "jailbreak", "enabled": True},
]


def _assemble(preset_prompts):
    return build_tavern_messages(
        char_name="霜", char_title="", system_persona="冷淡的店主", user_name="旅人", user_persona="",
        enable_status_bar=False, initial_location="酒馆", current_affinity=50,
        candidate_lore_entries=[], history=[{"role": "user", "content": "你好"}],
        preset={"prompts": preset_prompts},
    )


def test_unlisted_prompts_are_imported_disabled_and_not_sent():
    _, _, _, prompts = parse_imported_preset_json(
        _st_preset([{"character_id": 100001, "order": ORDER}])
    )
    by_id = {p["identifier"]: p for p in prompts}
    for ident in ("alt_style_a", "alt_style_b", "alt_with_flag"):
        assert by_id[ident]["enabled"] is False
    assert by_id["main"]["enabled"] and by_id["jailbreak"]["enabled"]

    text = "\n".join(m["content"] for m in _assemble(prompts))
    assert "正文规则" in text and "收尾规则" in text
    assert "无关规则" not in text


def test_prompt_order_character_id_string_and_largest_block_fallback():
    stub = {"character_id": 100000, "order": [{"identifier": "chatHistory", "enabled": True}]}
    # 100001 以字符串形式导出
    _, _, _, prompts = parse_imported_preset_json(
        _st_preset([stub, {"character_id": "100001", "order": ORDER}])
    )
    assert {p["identifier"]: p["enabled"] for p in prompts}["alt_style_a"] is False
    # 没有 100001 时选择条目最多的编排，而不是只含占位的最后一项
    _, _, _, prompts = parse_imported_preset_json(
        _st_preset([{"character_id": 5, "order": ORDER}, stub])
    )
    assert {p["identifier"]: p["enabled"] for p in prompts}["main"] is True


def test_order_level_disable_and_chat_history_kept_enabled():
    order = [dict(o) for o in ORDER]
    order[-1]["enabled"] = False
    order[3]["enabled"] = False  # 误关闭历史插槽也不能丢对话
    _, _, _, prompts = parse_imported_preset_json(_st_preset([{"character_id": 100001, "order": order}]))
    by_id = {p["identifier"]: p for p in prompts}
    assert by_id["jailbreak"]["enabled"] is False
    assert by_id["chat_history"]["enabled"] is True
    messages = _assemble(prompts)
    assert messages[-1] == {"role": "user", "content": "你好"}
    assert "收尾规则" not in "\n".join(m["content"] for m in messages)


def test_st_variable_and_comment_macros():
    variables = {}
    assert expand_st_macros("{{// 作者备注：别发给模型}}A", variables) == "A"
    assert expand_st_macros("{{setvar::规则::第三人称}}", variables) == ""
    assert expand_st_macros("视角：{{getvar::规则}}", variables) == "视角：第三人称"
    expand_st_macros("{{setglobalvar::n::1}}{{incvar::c}}{{addglobalvar::n::2}}", variables)
    assert expand_st_macros("{{getglobalvar::n}}-{{getvar::c}}-{{getvar::缺失}}", variables) == "3-1-"
    assert expand_st_macros("甲\n{{trim}}\n乙{{newline}}丙{{noop}}", variables) == "甲乙\n丙"
    assert expand_macros("{{// 注释}}你好 {{user}}", "霜", "旅人") == "你好 旅人"


def test_setvar_entries_feed_later_getvar_rules_without_leaking():
    prompts = [
        {"identifier": "vars", "content": "{{// 变量定义}}{{setvar::style::克制细腻}}", "role": "system", "enabled": True},
        {"identifier": "main", "content": "{{trim}}文风要求：{{getvar::style}}", "role": "system", "enabled": True},
        {"identifier": "chat_history", "is_slot": True, "enabled": True},
    ]
    text = "\n".join(m["content"] for m in _assemble(prompts))
    assert "文风要求：克制细腻" in text
    assert "setvar" not in text and "变量定义" not in text and "{{" not in text


def test_non_numeric_injection_fields_do_not_break_import():
    preset = json.dumps({
        "prompts": [
            {"identifier": "x", "content": "规则", "injection_position": "abc", "injection_depth": None},
            {"identifier": "chatHistory", "marker": True},
        ],
        "prompt_order": [{"character_id": 100001, "order": ["x", "chatHistory"]}],
    })
    _, _, _, prompts = parse_imported_preset_json(preset)
    assert {p["identifier"]: p["enabled"] for p in prompts}["x"] is True
