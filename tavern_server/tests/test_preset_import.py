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


def test_preset_regex_scripts_imported_and_applied():
    from app.engine.macro_and_status import apply_regex_scripts
    scripts = [
        {"scriptName": "去推理", "findRegex": "/<thinking>[\\s\\S]*?<\\/thinking>/g", "replaceString": "",
         "placement": [2], "disabled": False},
        {"scriptName": "仅显示", "findRegex": "/- 距离上次正文[\\s\\S]*?(?=\\n\\n|$)/g", "replaceString": "",
         "placement": [2], "markdownOnly": True},
        {"scriptName": "停用", "findRegex": "/正文/g", "replaceString": "X", "placement": [2], "disabled": True},
        {"scriptName": "坏规则", "findRegex": "/(/g", "replaceString": "", "placement": [2]},
    ]
    raw = json.dumps({
        "prompts": [{"identifier": "main", "content": "规则"}, {"identifier": "chatHistory", "marker": True}],
        "prompt_order": [{"character_id": 100001, "order": ["main", "chatHistory"]}],
        "extensions": {"regex_scripts": scripts},
    })
    _, _, sampling, _ = parse_imported_preset_json(raw)
    stored = sampling["regex_scripts"]
    assert len(stored) == 4

    text = "<thinking>步骤1 审查</thinking>你好呀。\n\n- 距离上次正文的时空间变化"
    assert apply_regex_scripts(text, stored) == "你好呀。"
    # 发给模型的历史不执行 markdownOnly 脚本
    assert "距离上次正文" in apply_regex_scripts(text, stored, for_prompt=True)
    # 流式阶段隐藏未闭合的 <thinking>
    assert apply_regex_scripts("开头<thinking>推理中", stored, streaming=True) == "开头"
    # 替换串支持捕获组
    swap = [{"findRegex": "/(旧)(词)/g", "replaceString": "$2$1", "placement": [2]}]
    assert apply_regex_scripts("旧词", swap) == "词旧"


def test_history_sent_to_model_is_cleaned_by_preset_regex():
    prompts = [{"identifier": "chat_history", "is_slot": True, "enabled": True}]
    scripts = [{"findRegex": "/<thinking>[\\s\\S]*?<\\/thinking>/g", "replaceString": "", "placement": [2]}]
    messages = build_tavern_messages(
        char_name="霜", char_title="", system_persona="", user_name="旅人", user_persona="",
        enable_status_bar=False, initial_location="", current_affinity=0, candidate_lore_entries=[],
        history=[{"role": "assistant", "content": "<thinking>审查</thinking>欢迎。"},
                 {"role": "user", "content": "你好"}],
        preset={"prompts": prompts, "sampling": {"regex_scripts": scripts}},
    )
    assert "审查" not in "\n".join(m["content"] for m in messages)


def test_spreset_regex_binding_trim_strings_and_prefix_streaming_hide():
    from app.engine.macro_and_status import apply_regex_scripts, extract_card_regex_scripts

    raw = json.dumps({
        "prompts": [{"identifier": "main", "content": "规则"}, {"identifier": "chatHistory", "marker": True}],
        "prompt_order": [{"character_id": 100001, "order": ["main", "chatHistory"]}],
        "extensions": {
            "SPreset": {
                "RegexBinding": {
                    "regexes": [
                        {
                            "scriptName": "隐藏前置审查",
                            "findRegex": "/^[\\s\\S]*?<\\/think_check>/g",
                            "replaceString": "",
                            "placement": [2],
                            "disabled": False,
                        },
                        {
                            "scriptName": "剥离正文标签",
                            "findRegex": "/<content>[\\s\\S]*?<\\/content>/g",
                            "replaceString": "{{match}}",
                            "trimStrings": ["<content>", "</content>"],
                            "placement": [2],
                            "disabled": False,
                        },
                    ]
                }
            }
        },
    })
    _, _, sampling, _ = parse_imported_preset_json(raw)
    scripts = sampling["regex_scripts"]
    assert len(scripts) == 2

    # 流式期间尚未闭合 </think_check> 时整段隐藏，防止思考审查过程刷屏
    assert apply_regex_scripts("Step.1 合理性审查：正在思考...", scripts, streaming=True) == ""
    # 闭合后提取出纯净正文并按 trimStrings 剥除标签
    full = "Step.1 合理性审查...</think_check>\n<content>她轻轻拉住你的衣角。</content>"
    assert apply_regex_scripts(full, scripts) == "她轻轻拉住你的衣角。"

    # 角色卡自带正则同样可提取生效
    card_json = json.dumps({"data": {"extensions": {"regex_scripts": [
        {"findRegex": "/\\[OOC:.*?\\]/g", "replaceString": "", "placement": [2]}
    ]}}})
    card_scripts = extract_card_regex_scripts(card_json)
    assert apply_regex_scripts("[OOC:测试]欢迎光临。", card_scripts) == "欢迎光临。"


def test_parse_standalone_regex_json_formats():
    from app.engine.preset_engine import parse_imported_regex_json

    # 1. SillyTavern 单条 regex-*.json 对象
    single = json.dumps({
        "id": "r1",
        "scriptName": "去思维链",
        "findRegex": "/<thinking>[\\s\\S]*?<\\/thinking>/g",
        "replaceString": "",
        "placement": [2],
    })
    parsed_single = parse_imported_regex_json(single)
    assert len(parsed_single) == 1
    assert parsed_single[0]["scriptName"] == "去思维链"

    # 2. 批量正则数组
    batch = json.dumps([
        {"scriptName": "规则A", "findRegex": "/A/g", "replaceString": ""},
        {"scriptName": "规则B", "findRegex": "/B/g", "replaceString": ""},
    ])
    assert len(parse_imported_regex_json(batch)) == 2


def test_long_css_beautify_regex_not_truncated_and_style_stripped():
    from app.engine.macro_and_status import apply_regex_scripts
    from app.engine.preset_engine import parse_imported_regex_json

    long_css = ".stthink{color:red;}" * 300  # 6000 字符，远超旧 4000 截断上限
    template = (
        f'<div class="stthink-root"><style>{long_css}</style>'
        '<details class="stthink"><summary>思维链</summary>$1</details></div>'
    )
    raw = json.dumps({
        "scriptName": "思考美化",
        "findRegex": "/<thinking>([\\s\\S]*?)<\\/thinking>/g",
        "replaceString": template,
        "placement": [2],
    })
    scripts = parse_imported_regex_json(raw)
    assert "</details>" in scripts[0]["replaceString"]

    output = apply_regex_scripts(
        "<thinking>内部推演</thinking><now_plot>她轻声笑了笑。</now_plot>",
        scripts,
    )
    assert "<style>" not in output and ".stthink{" not in output
    assert "<div" not in output and "<now_plot>" not in output
    assert "<details" in output and "内部推演" in output
    assert "她轻声笑了笑。" in output


def test_web_iframe_body_beautifier_preserves_clean_prose():
    from app.engine.macro_and_status import apply_regex_scripts

    scripts = [
        {
            "scriptName": "思考折叠",
            "findRegex": "/<draft>([\\s\\S]*?)<\\/draft>/g",
            "replaceString": '<div class="stthink-root"><style>.stthink{}</style><details><summary>思维链</summary>$1</details></div>',
            "placement": [2],
        },
        {
            "scriptName": "正文美化",
            "findRegex": "/<now_plot>([\\s\\S]*?)<\\/now_plot>/g",
            "replaceString": (
                "```html\n"
                "<!-- 本文件由 scripts/build-reading-external.mjs 从 外部部署/V20260826/正文美化.html 生成 -->\n"
                "<!DOCTYPE html><html><head><style>body{}</style></head>"
                "<body><div id='app'></div><script>render(`$1`);</script></body></html>\n"
                "```"
            ),
            "placement": [2],
            "markdownOnly": True,
        },
    ]
    raw_reply = (
        "<draft>内部检查步骤</draft>\n"
        "<now_plot>*窗外雨声渐大，陆星辞抬眼看向你。*\n「今天晚上大概会一直下雨吧。」</now_plot>\n"
        "</details>"
    )
    cleaned = apply_regex_scripts(raw_reply, scripts)
    assert "<details><summary>思维链</summary>\n内部检查步骤\n</details>" in cleaned
    assert "今天晚上大概会一直下雨吧。" in cleaned
    assert "build-reading-external" not in cleaned
    assert "<!DOCTYPE" not in cleaned
    assert "```" not in cleaned
    assert cleaned.count("<details") == cleaned.count("</details>")


def test_stthink_with_script_and_truncated_weather_never_unfold_or_eat_prose():
    from app.engine.macro_and_status import apply_regex_scripts

    scripts = [
        # 1. stthink 含 <script> 与 "正文美化" 注释，绝不能误判成正文模板而展开成裸文本
        {
            "scriptName": "思维链",
            "findRegex": "/<draft>([\\s\\S]*?)<\\/draft>/g",
            "replaceString": (
                '<div class="stthink-root"><style>/* borrowed from 正文美化 */ .stthink{}</style>'
                '<details class="stthink"><summary><span class="stthink-title">思维链</span></summary>'
                '<div class="stthink-body">$1</div></details>'
                '<script>document.querySelector(".stthink");</script></div>'
            ),
            "placement": [2],
        },
        # 2. 旧版截断残留未闭合 <style> 的天气卡，绝不能跨界吞掉后面的正文
        {
            "scriptName": "天气卡",
            "findRegex": "/<weather>([\\s\\S]*?)<\\/weather>/g",
            "replaceString": '<div class="stw2"><style>.stw2{color:#fff;}' + (".x{}" * 40),
            "placement": [2],
        },
        # 3. 带嵌套捕获组的网页 iframe 正文美化，正文必须完整保留且不重复
        {
            "scriptName": "正文美化",
            "findRegex": "/(<now_plot>)([\\s\\S]*?)(<\\/now_plot>)/g",
            "replaceString": "```html\n<!DOCTYPE html><html><body><script>render(`$2`);</script></body></html>\n```",
            "placement": [2],
            "markdownOnly": True,
        },
        # 4. 摘要折叠（含多余 </details> 与 HTML 注释）
        {
            "scriptName": "摘要",
            "findRegex": "/<sum>([\\s\\S]*?)<\\/sum>/g",
            "replaceString": "<!-- c --><details><summary>摘要</summary>$1</details></details>",
            "placement": [2],
        },
    ]

    raw = (
        "<draft>特图大人检查步骤 Step.1~6</draft>\n"
        "<weather>雨/夜 20:42</weather>\n"
        "<now_plot>窗外的雨越下越大。\n「别发呆了，快过来。」</now_plot>\n"
        "<sum>【20:42】雨夜对话摘要。</sum>"
    )
    out = apply_regex_scripts(raw, scripts)
    assert "<details><summary>思维链</summary>\n特图大人检查步骤 Step.1~6\n</details>" in out
    assert "雨/夜 20:42" in out
    assert "窗外的雨越下越大。" in out
    assert "「别发呆了，快过来。」" in out
    assert out.count("窗外的雨越下越大。") == 1
    assert "<details><summary>摘要</summary>\n【20:42】雨夜对话摘要。\n</details>" in out
    assert "<style>" not in out and "<script>" not in out and "<!DOCTYPE" not in out
    assert out.count("<details>") == 2 and out.count("</details>") == 2

    # 旧版 4KB 截断得连 <details> 都被砍掉的 stthink 思考正则，仍按语义兜底折叠
    truncated_think = [{
        "scriptName": "思考折叠",
        "findRegex": "/<draft>([\\s\\S]*?)<\\/draft>/g",
        "replaceString": '<div class="stthink-root"><style>.stthink{margin:0;}' + (".a{}" * 40),
        "placement": [2],
    }]
    folded = apply_regex_scripts("<draft>秘密推理</draft>\n正常正文。", truncated_think)
    assert "<details><summary>思考折叠</summary>" in folded
    assert "正常正文。" in folded

    # 流式阶段：未闭合的 <draft> 隐藏，但未闭合的 <now_plot> 正文必须实时吐字可见
    assert apply_regex_scripts("<draft>还在思考", scripts, streaming=True) == ""
    stream_prose = apply_regex_scripts(
        "<draft>思考完毕</draft>\n<now_plot>她轻轻抬起头", scripts, streaming=True
    )
    assert "她轻轻抬起头" in stream_prose
    assert "<now_plot>" not in stream_prose


def test_import_default_max_tokens_and_native_finish_reason():
    from app.services.native_llm import native_chunk

    raw = json.dumps({
        "prompts": [{"identifier": "main", "content": "规则"}, {"identifier": "chatHistory", "marker": True}],
        "prompt_order": [{"character_id": 100001, "order": ["main", "chatHistory"]}],
    })
    _, _, sampling, _ = parse_imported_preset_json(raw)
    assert sampling["max_tokens"] == 4096

    usage = {}
    native_chunk("claude", {"delta": {"type": "message_delta", "stop_reason": "max_tokens"}}, usage)
    assert usage["finish_reason"] == "max_tokens"

    g_usage = {}
    native_chunk("gemini", {"candidates": [{"finishReason": "MAX_TOKENS", "content": {"parts": []}}]}, g_usage)
    assert g_usage["finish_reason"] == "MAX_TOKENS"


def test_stthink_textarea_source_and_duplicate_details_summary_never_leak_or_nest():
    from app.engine.macro_and_status import apply_regex_scripts

    scripts = [
        # 1. 真实 stthink 模板：$1 放在 </details> 外的 <textarea class="stthink-source" aria-hidden="true">
        {
            "scriptName": "思维链",
            "findRegex": "/<draft>([\\s\\S]*?)<\\/draft>/g",
            "replaceString": (
                '<div class="stthink-root"><style>.stthink{}</style>'
                '<details class="stthink"><summary>思维链 / THOUGHT PROCESS</summary>'
                '<div class="stthink-body"></div></details>'
                '<textarea class="stthink-source" aria-hidden="true">$1</textarea>'
                '<script>/* hydrate */</script></div>'
            ),
            "placement": [2],
        },
        # 2. 泛匹配 <details> 的摘要美化正则（即使重复 2 条也不能嵌套或误伤前面的思维链）
        {
            "scriptName": "摘要",
            "findRegex": "/<details>([\\s\\S]*?)<\\/details>/g",
            "replaceString": '<details><summary>摘要</summary><div class="sum">$1</div></details>',
            "placement": [2],
        },
        {
            "scriptName": "摘要副本",
            "findRegex": "/<details>([\\s\\S]*?)<\\/details>/g",
            "replaceString": '<details><summary>摘要</summary>$1</details>',
            "placement": [2],
        },
    ]

    raw = (
        "<draft>特图大人今天也是状态满分！Step.1 合理性审查...</draft>\n"
        "<now_plot>{陆星辞}「别光看，挑一套，然后帮我看看这个搭扣是不是又松了。」</now_plot>\n"
        "<details><summary>摘要</summary>【2026-09-17T21:07】雨势变大，陆星辞捏着细银项链……</details>"
    )
    out = apply_regex_scripts(raw, scripts)

    # 绝不能出现 <textarea>、嵌套 <details> 或裸露在折叠块外的思维链
    assert "<textarea" not in out
    assert out.count("<details>") == 2
    assert out.count("</details>") == 2
    assert "<details><summary>思维链 / THOUGHT PROCESS</summary>\n特图大人今天也是状态满分！Step.1 合理性审查...\n</details>" in out
    assert "{陆星辞}「别光看，挑一套，然后帮我看看这个搭扣是不是又松了。」" in out
    assert "<details><summary>摘要</summary>\n【2026-09-17T21:07】雨势变大，陆星辞捏着细银项链……\n</details>" in out
    # 确认思维链文本只出现 1 次（仅在折叠块内，未泄漏到外面）
    assert out.count("特图大人今天也是状态满分") == 1


def test_status_extraction_prefers_last_valid_and_tolerates_quirks():
    from app.engine.macro_and_status import extract_clean_reply_and_status

    # 1. 草稿中含不合法示例 <status>，末尾为合法带尾逗号与代码块包裹的 <status>
    raw = (
        "<draft>待会输出 <status>{affinity: 76->79}</status></draft>\n"
        "她微笑着把袜子递给你。\n"
        "<details><summary>摘要</summary>选袜子。</details>\n"
        '<status>```json\n{"timeText":"21:05 小雨","location":"陆星辞的卧室","mood":"安心","affinity":80,"innerThought":"好暖和",}\n```</status>'
    )
    prose, status = extract_clean_reply_and_status(raw)
    assert status is not None
    assert status["timeText"] == "21:05 小雨"
    assert status["affinity"] == 80
    assert status["innerThought"] == "好暖和"
    assert "<status" not in prose

    # 2. 末尾漏写闭合 </status> 时也能容错提取并剥除
    raw_unclosed = '她点了点头。\n<status>{"timeText":"21:10 小雨","location":"卧室","mood":"开心","affinity":81,"innerThought":"明天一起出门"}'
    prose2, status2 = extract_clean_reply_and_status(raw_unclosed)
    assert status2 is not None and status2["affinity"] == 81
    assert prose2 == "她点了点头。"


def test_builtin_presets_use_plain_prose_and_upgrade_legacy_seed():
    import json
    from sqlalchemy import create_engine
    from sqlalchemy.orm import Session
    from app.core.database import Base
    from app.engine.preset_engine import build_builtin_presets
    from app.models.entities import PromptPreset
    from app.services.seed_data import seed_defaults_if_empty

    builtins = build_builtin_presets()
    assert len(builtins) == 3
    for preset in builtins:
        main = next(p for p in preset["prompts"] if p["identifier"] == "main_system")
        assert "*星号包裹" not in main["content"]
        assert "*星号描写" not in main["content"]
        assert "不要用星号包裹整段正文" in main["content"]
        assert "括号" in main["content"]

    # 模拟旧库已存在含老版本星号指令的官方预设，确认 seed_defaults_if_empty 平滑升级
    engine = create_engine("sqlite:///:memory:")
    Base.metadata.create_all(engine)
    with Session(engine) as db:
        legacy_prompts = [
            {
                "identifier": "main_system",
                "name": "主系统指令与排版规范",
                "role": "system",
                "enabled": True,
                "is_slot": False,
                "injection_position": 0,
                "injection_depth": 0,
                "content": "1. 使用 *星号包裹动作、神态、环境与心理描写*，使用「直角引号包裹角色说出的台词」。",
            }
        ]
        db.add(
            PromptPreset(
                id="preset_default",
                owner_id=None,
                name="墨屿通用 · 平衡沉浸",
                description="旧版",
                sampling_json="{}",
                prompts_json=json.dumps(legacy_prompts, ensure_ascii=False),
                is_official=True,
            )
        )
        db.commit()

        seed_defaults_if_empty(db)

        upgraded = db.get(PromptPreset, "preset_default")
        assert upgraded is not None
        assert "*星号包裹" not in upgraded.prompts_json
        assert "不要用星号包裹整段正文" in upgraded.prompts_json



def test_streaming_partial_cot_stripping_and_prose_wrapper_passthrough():
    from app.engine.macro_and_status import (
        apply_regex_scripts,
        strip_partial_blocks_for_display,
    )

    # 未闭合的常见 CoT 标签在流式阶段不应泄露出思考正文
    for tag in ("thinking", "thought", "cot", "analysis", "reasoning", "draft", "scratchpad"):
        assert strip_partial_blocks_for_display(f"前文。\n<{tag}>正在推理中...") == "前文。"

    # 已闭合的 <thinking> 保留给后续正则或前端折叠卡片处理，而 <think> 仍直接剥离
    assert strip_partial_blocks_for_display("<think>内部</think>正文") == "正文"
    assert strip_partial_blocks_for_display("<thinking>推理</thinking>正文") == "<thinking>推理</thinking>正文"

    # 非 CoT 正文包裹标签（如 <output> / <narrative> / 自定义卡片样式）在流式阶段不应憋住正文直到闭合
    scripts = [
        {
            "scriptName": "正文包裹美化",
            "findRegex": "/<output>([\\s\\S]*?)<\\/output>/g",
            "replaceString": "<details><summary>正文</summary>$1</details>",
            "placement": [2],
        },
        {
            "scriptName": "隐藏思考",
            "findRegex": "/<cot>([\\s\\S]*?)<\\/cot>/g",
            "replaceString": "<details><summary>思考</summary>$1</details>",
            "placement": [2],
        },
    ]
    partial_prose = apply_regex_scripts("<output>她推开木门走了进来", scripts, streaming=True)
    assert "她推开木门走了进来" in partial_prose
    assert apply_regex_scripts("前文<cot>秘密思考", scripts, streaming=True) == "前文"
