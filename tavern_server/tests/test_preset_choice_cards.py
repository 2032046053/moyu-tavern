"""预设自带互动选项卡（小此选项 / 剧情选项 / 原始选项标签）端到端回归测试。"""

from __future__ import annotations

import json
import re

from app.engine.dialogue_director import direct_roleplay_speech
from app.engine.macro_and_status import (
    apply_regex_scripts,
    clean_prompt_history,
    normalize_choice_blocks_for_display,
    strip_partial_blocks_for_display,
)
from app.engine.preset_engine import parse_imported_preset_json


def _extract_moyu_choices(text: str) -> list[dict]:
    blocks = []
    for m in re.finditer(r"<moyu_choices>([\s\S]*?)</moyu_choices>", text):
        blocks.append(json.loads(m.group(1)))
    return blocks


def test_st_preset_bom_extended_regex_paths_and_xiaoci_js_choice_card():
    """真实 SillyTavern「小此为你准备了几个选项哦~」JS iframe 选项正则 + UTF-8 BOM + RegexBinding 导入与归一化。"""
    xiaoci_html_tpl = """```html
<!DOCTYPE html>
<html>
<head>
  <style>
    .xc-card { background: #141422; border-radius: 16px; }
    .xc-btn { display: flex; cursor: pointer; }
  </style>
</head>
<body>
  <div class="xc-card">
    <div class="xc-title">✨ 小此为你准备了几个选项哦~</div>
    <div id="xc-options"></div>
  </div>
  <script>
    const raw = `$1`;
    raw.split('\\n').forEach(line => {
      const btn = document.createElement('button');
      btn.className = 'option-btn';
      btn.onclick = () => triggerSlash('/send ' + line);
      document.getElementById('xc-options').appendChild(btn);
    });
  </script>
</body>
</html>
```"""
    archive_tpl = (
        '<details class="archive-card"><summary>ARCHIVE LOG / 记录</summary>'
        '<div class="archive-body">$1</div></details>'
    )
    raw_preset = "\ufeff" + json.dumps(
        {
            "name": "小此沉浸预设",
            "prompts": [
                {"identifier": "main", "name": "主规则", "role": "system", "content": "输出正文与选项"},
                {"identifier": "chatHistory", "marker": True},
            ],
            "prompt_order": [{"character_id": 100001, "order": ["main", "chatHistory"]}],
            "extensions": {
                "RegexBinding": {
                    "regexes": [
                        {
                            "scriptName": "记录折叠",
                            "findRegex": r"/<archive>([\s\S]*?)<\/archive>/gi",
                            "replaceString": archive_tpl,
                            "placement": [2],
                            "markdownOnly": True,
                        },
                    ]
                },
                "SPreset": {
                    "RegexBinding": {
                        "regexes": [
                            {
                                "scriptName": "小此选项美化",
                                "findRegex": r"/<options>([\s\S]*?)<\/options>/gi",
                                "replaceString": xiaoci_html_tpl,
                                "placement": [2],
                                "markdownOnly": True,
                            },
                            # 重复项应自动去重
                            {
                                "scriptName": "小此选项美化",
                                "findRegex": r"/<options>([\s\S]*?)<\/options>/gi",
                                "replaceString": xiaoci_html_tpl,
                                "placement": [2],
                                "markdownOnly": True,
                            },
                        ]
                    }
                },
            },
        },
        ensure_ascii=False,
    )

    name, _, sampling, _ = parse_imported_preset_json(raw_preset)
    assert name == "小此沉浸预设"
    scripts = sampling["regex_scripts"]
    assert len(scripts) == 2

    raw_reply = (
        "舞台中央的拍卖师微微欠身，包厢内茶香与威士忌的气息交织。\n\n"
        "<archive>PG.1\n时间推进：深夜23:40 → 深夜23:48\n地点：地下拍卖场二层西侧贵宾包厢</archive>\n\n"
        "<options>\n"
        "😳 按下茶几上的银色呼叫铃，告诉拍卖师这件藏品我用双倍价格直接买断。\n"
        "🚀 拿起桌上的黄铜竞拍牌，平静地报出三十五枚硬币的价格，正式加入竞拍。\n"
        "💬 暂时不急着举牌，继续靠在真皮扶手椅上喝完剩下的威士忌。\n"
        "😈 按响呼叫铃让包厢侍者进来，等待竞拍结束。\n"
        "</options>"
    )

    out = apply_regex_scripts(raw_reply, scripts)
    # 严禁泄漏任何 HTML/CSS/JS/triggerSlash
    assert "<!DOCTYPE" not in out
    assert "<style>" not in out
    assert "<script>" not in out
    assert "triggerSlash" not in out
    assert "```" not in out

    # 记录块保持为 <details> 折叠卡
    assert "<details><summary>ARCHIVE LOG / 记录</summary>" in out
    assert "地下拍卖场二层西侧贵宾包厢" in out

    # 选项块转换为原生 <moyu_choices> 且完整保留标题、emoji 与 4 条内容
    blocks = _extract_moyu_choices(out)
    assert len(blocks) == 1
    assert blocks[0]["title"] == "小此为你准备了几个选项哦~"
    items = blocks[0]["items"]
    assert len(items) == 4
    assert items[0]["emoji"] == "😳"
    assert "双倍价格直接买断" in items[0]["text"]
    assert items[1]["emoji"] == "🚀"
    assert "三十五枚硬币" in items[1]["text"]
    assert items[2]["emoji"] == "💬"
    assert items[3]["emoji"] == "😈"

    # 流式阶段未闭合的 <options> 应隐藏不闪现原始标签
    stream_partial = "舞台中央灯光渐暗。\n<options>\n😳 按下茶几上的银色呼叫铃"
    assert apply_regex_scripts(stream_partial, scripts, streaming=True) == "舞台中央灯光渐暗。"


def test_static_button_multi_group_choice_regex_preserves_template_emojis():
    scripts = [
        {
            "scriptName": "快速行动选项",
            "findRegex": r"/<opt1>([\s\S]*?)<\/opt1>\s*<opt2>([\s\S]*?)<\/opt2>\s*<opt3>([\s\S]*?)<\/opt3>/gi",
            "replaceString": (
                '<div class="choice-card"><div class="card-header">接下来你会怎么做？</div>'
                '<button onclick="sendMessageAsUser(\'$1\')">🌸 $1</button>'
                '<button onclick="sendMessageAsUser(\'$2\')">⚡ $2</button>'
                '<button onclick="sendMessageAsUser(\'$3\')">🌙 $3</button></div>'
            ),
            "placement": [2],
            "markdownOnly": True,
        }
    ]
    reply = (
        "她眨了眨眼，将手中的灯笼递到你面前。\n"
        "<opt1>温柔接过灯笼，顺手替她拢紧披风</opt1>\n"
        "<opt2>反问她今晚为何独自一人来这里</opt2>\n"
        "<opt3>笑着打趣她耳尖泛红的模样</opt3>"
    )
    out = apply_regex_scripts(reply, scripts)
    assert "<button" not in out and "sendMessageAsUser" not in out
    blocks = _extract_moyu_choices(out)
    assert len(blocks) == 1
    assert blocks[0]["title"] == "接下来你会怎么做？"
    assert [i["emoji"] for i in blocks[0]["items"]] == ["🌸", "⚡", "🌙"]
    assert "温柔接过灯笼" in blocks[0]["items"][0]["text"]


def test_raw_choice_tags_without_regex_scripts_auto_normalize():
    """用户仅导入预设主体而未附带美化正则时，原始选项标签也应自动弹出原生选项卡。"""
    # 1. 中文 XML 标签 <剧情选项>
    raw_cn = (
        "她轻轻叹了口气，转身望向雨幕。\n\n"
        "<剧情选项>\n"
        "1. 😳 走上前从背后轻轻抱住她\n"
        "2. 💬 递上一杯温热的红茶，静静陪在身旁\n"
        "3. 🚀 询问她刚才藏在袖中的信件\n"
        "</剧情选项>"
    )
    out_cn = normalize_choice_blocks_for_display(raw_cn)
    blocks_cn = _extract_moyu_choices(out_cn)
    assert len(blocks_cn) == 1
    assert blocks_cn[0]["title"] == "剧情选项"
    assert len(blocks_cn[0]["items"]) == 3
    assert blocks_cn[0]["items"][0]["emoji"] == "😳"
    assert blocks_cn[0]["items"][0]["text"] == "走上前从背后轻轻抱住她"
    assert "<剧情选项>" not in out_cn

    # 2. ```options 代码块
    raw_fence = "她低头看着杯中茶雾。\n```options\n- [温柔] 轻声安慰她\n- [试探] 追问旧案细节\n```"
    out_fence = normalize_choice_blocks_for_display(raw_fence)
    blocks_fence = _extract_moyu_choices(out_fence)
    assert len(blocks_fence) == 1
    assert blocks_fence[0]["items"][0]["label"] == "温柔"
    assert blocks_fence[0]["items"][0]["text"] == "轻声安慰她"

    # 3. 连续 <option> 子标签
    raw_opts = "夜风吹过回廊。\n<option>推开左边的木门</option>\n<option>沿石阶走上钟楼</option>"
    out_opts = normalize_choice_blocks_for_display(raw_opts)
    blocks_opts = _extract_moyu_choices(out_opts)
    assert len(blocks_opts) == 1
    assert len(blocks_opts[0]["items"]) == 2

    # 4. 回复最末尾纯文本显式标题 + emoji 列表（无 XML 标签）
    raw_tail = (
        "夜色沉沉，茶馆的铜铃轻响。\n\n"
        "✨ 小此为你准备了几个选项哦~\n"
        "😳 立刻掀开帘子走进雅间\n"
        "🚀 留在廊下继续偷听动静\n"
        "💬 向掌柜打听楼上客人的来历\n"
    )
    out_tail = normalize_choice_blocks_for_display(raw_tail)
    blocks_tail = _extract_moyu_choices(out_tail)
    assert len(blocks_tail) == 1
    assert blocks_tail[0]["title"] == "小此为你准备了几个选项哦~"
    assert len(blocks_tail[0]["items"]) == 3

    # 5. 普通 <details><summary>摘要</summary> 不得被误转为选项卡
    normal_det = "正文内容。\n<details><summary>摘要</summary>\n1. 时间：深夜\n2. 地点：包厢\n</details>"
    assert "<moyu_choices>" not in normalize_choice_blocks_for_display(normal_det)

    # 6. <details><summary>小此为你准备了几个选项哦~</summary> 可升级为互动选项卡
    det_choices = (
        "正文内容。\n"
        "<details><summary>小此为你准备了几个选项哦~</summary>\n"
        "😳 直接买断\n"
        "🚀 举牌竞拍\n"
        "</details>"
    )
    out_det = normalize_choice_blocks_for_display(det_choices)
    blocks_det = _extract_moyu_choices(out_det)
    assert len(blocks_det) == 1
    assert blocks_det[0]["title"] == "小此为你准备了几个选项哦~"


def test_streaming_hide_history_cleanup_and_tts_isolation():
    # 1. 流式阶段未闭合的原始选项标签应隐藏不闪现
    assert (
        strip_partial_blocks_for_display("她望向窗外。\n<options>\n1. 牵住她的手")
        == "她望向窗外。"
    )
    assert (
        strip_partial_blocks_for_display("她望向窗外。\n<剧情选项>\n1. 牵住她的手")
        == "她望向窗外。"
    )

    # 2. 发给模型的历史必须剥离 <moyu_choices>（即使是最近一轮 assistant 消息也不能污染上游）
    history = [
        {"role": "user", "content": "开始剧情"},
        {
            "role": "assistant",
            "content": (
                "她微笑着看向你。\n"
                '<moyu_choices>{"title":"小此为你准备了几个选项哦~","items":[{"emoji":"😳","text":"选项一"},{"emoji":"🚀","text":"选项二"}]}</moyu_choices>'
            ),
        },
        {"role": "user", "content": "选项一"},
    ]
    cleaned = clean_prompt_history(history, keep_recent=4)
    assert "<moyu_choices>" not in cleaned[1]["content"]
    assert "选项一" not in cleaned[1]["content"]
    assert "她微笑着看向你。" in cleaned[1]["content"]

    # 3. TTS 台词导演引擎不得朗读选项卡内容
    msg_with_choices = (
        "她轻轻挑起眉梢。「今晚就听你的安排吧。」\n"
        '<moyu_choices>{"title":"小此为你准备了几个选项哦~","items":[{"emoji":"😳","text":"「这是选项卡里的台词不该被念出来」"}]}</moyu_choices>'
    )
    script = direct_roleplay_speech(msg_with_choices, mode="full_story")
    spoken = " ".join(seg.text for seg in script.segments)
    assert "今晚就听你的安排吧" in spoken
    assert "选项卡里的台词" not in spoken
    assert "moyu_choices" not in spoken
