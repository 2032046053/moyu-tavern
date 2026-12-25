"""<dice_calculation> 及自定义预设/世界书检定、变量、思维链折叠标签回归测试。"""

from app.engine.macro_and_status import (
    apply_regex_scripts,
    clean_prompt_history,
    strip_partial_blocks_for_display,
)
from app.services.image_gen_service import strip_non_story_for_image_prompt


def test_dice_calculation_streaming_regex_history_and_image_prompt_cleaning():
    sample = (
        "窗外夜雨渐歇，灯火微明。\n"
        "<dice_calculation>\n"
        "本轮虚拟推演检定：角色定力检定。\n\n"
        "获取外部熵：时间戳后六位是145656。\n"
        "更新状态：“当前种子”更新为974723624。\n"
        "获取d100结果：(974723624%100)+1=25。\n"
        "</dice_calculation>\n"
        "她轻轻吐出一口气，稳住了心神。"
    )

    # 1) 流式未闭合 <dice_calculation> 实时隐藏，绝不裸露在正文气泡中
    streaming_partial = (
        "窗外夜雨渐歇，灯火微明。\n"
        "<dice_calculation>\n"
        "本轮虚拟推演检定：角色定力检定。\n\n"
        "获取外部熵：145656"
    )
    assert strip_partial_blocks_for_display(streaming_partial) == "窗外夜雨渐歇，灯火微明。"

    # 2) 当外部角色卡/预设携带网页模板正则美化 <dice_calculation> 时，自动识别为折叠意图并转为标准 <details>
    scripts = [
        {
            "scriptName": "骰子检定美化",
            "findRegex": r"/<dice_calculation>([\s\S]*?)<\/dice_calculation>/gi",
            "replaceString": "<!doctype html><html><script>renderDice()</script><div>$1</div></html>",
            "placement": [2],
        }
    ]
    rendered = apply_regex_scripts(sample, scripts, placement=2, for_prompt=False)
    assert "<details><summary>骰子检定美化</summary>" in rendered
    assert "获取d100结果" in rendered
    assert "窗外夜雨渐歇，灯火微明。" in rendered
    assert "她轻轻吐出一口气，稳住了心神。" in rendered

    # 3) 历史上下文：保留最近 keep_recent 窗口内的骰子种子状态，清理更早历史中的陈旧计算过程防上下文膨胀
    history = [
        {"role": "user", "content": "第1轮"},
        {"role": "assistant", "content": sample},
        {"role": "user", "content": "第2轮"},
        {"role": "assistant", "content": "第二轮回复"},
        {"role": "user", "content": "第3轮"},
        {"role": "assistant", "content": sample},
    ]
    cleaned_hist = clean_prompt_history(history, keep_recent=2)
    # 较早的 assistant[1] 被清理掉 <dice_calculation>，但保留正文
    assert "<dice_calculation>" not in cleaned_hist[1]["content"]
    assert "窗外夜雨渐歇" in cleaned_hist[1]["content"]
    # 最近窗口内的 assistant[-1] 保留种子计算结果供下一轮 LCG 连续性
    assert "<dice_calculation>" in cleaned_hist[-1]["content"]

    # 4) 生图提示词清洗：彻底剥离 <dice_calculation> 数值算式，只留画面正文
    img_clean = strip_non_story_for_image_prompt(sample)
    assert "dice_calculation" not in img_clean
    assert "974723624" not in img_clean
    assert "窗外夜雨渐歇" in img_clean
