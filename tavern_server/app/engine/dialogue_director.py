"""墨屿酒馆 · 剧情台词提取与情感表演导演引擎。

核心职责：
1. 深度清洗 AI 回复中的思维链、状态栏、OOC 注释、代码块与 Markdown 符号，只保留真正该被念出来的戏剧文本；
2. 精准分离「动作 / 神态旁白」与「角色台词（「」/『』/“”/""）」，支持「仅演台词 (dialogue_only)」与「旁白+台词完整演播 (full_story)」两种模式；
3. 结合每句台词紧邻的前后动作描写、语义关键词与标点节奏，自动生成 12 种表演级情感导演指令：
   - 为 Gemini 3.8 Flash TTS 生成逐句 `speech_metadata.style` + 原生内联人声标签 (`<sigh>`, `<chuckle>`, `<breath>`, `<short pause>`)；
   - 为 OpenAI `gpt-4o-mini-tts` / 兼容情感 TTS 生成综合 `instructions`；
   - 为微软神经网络 Edge-TTS 生成逐句动态 `rate` 与 `pitch` 韵律偏移。
"""

from __future__ import annotations

from dataclasses import dataclass, field
import re
from typing import Any, Dict, List, Optional, Tuple


# ───────────────────────── 清洗正则 ─────────────────────────

_DETAILS_BLOCK_RE = re.compile(
    r"<details\b[^>]*>[\s\S]*?</details>",
    re.IGNORECASE,
)
_THINK_BLOCK_RE = re.compile(
    r"<(?:think|thought|thinking|reasoning|analysis|reflection|cot|scratchpad|inner_monologue|思考|推理|思维链|内心独白|审查|合理性审查)[^>]*>[\s\S]*?</(?:think|thought|thinking|reasoning|analysis|reflection|cot|scratchpad|inner_monologue|思考|推理|思维链|内心独白|审查|合理性审查)>",
    re.IGNORECASE,
)
_UNCLOSED_THINK_RE = re.compile(
    r"^[\s\S]*?</(?:think|thought|thinking|reasoning|analysis|reflection|cot|scratchpad|思考|推理|思维链)>",
    re.IGNORECASE,
)
_STATUS_BLOCK_RE = re.compile(
    r"<(?:status|status_bar|statusbar|moyu_choices|options|choices|option_box|choice_box|next_options|next_actions|suggestions|quick_replies|状态栏|属性栏|好感栏|小剧场|记忆|系统提示|system|选项|剧情选项|行动选项|分支选项|推荐选项|小此选项)[^>]*>[\s\S]*?</(?:status|status_bar|statusbar|moyu_choices|options|choices|option_box|choice_box|next_options|next_actions|suggestions|quick_replies|状态栏|属性栏|好感栏|小剧场|记忆|系统提示|system|选项|剧情选项|行动选项|分支选项|推荐选项|小此选项)>",
    re.IGNORECASE,
)
_CODE_FENCE_RE = re.compile(r"```[\s\S]*?```")
_BOX_STATUS_LINE_RE = re.compile(r"(?m)^\s*[┌┐└┘├┤┬┴┼│─═╔╗╚╝║┃━].*$")
_OOC_RE = re.compile(r"(?:\(\(|（（)[\s\S]*?(?:\)\)|））)")
_HTML_TAG_RE = re.compile(r"</?[a-zA-Z][^>]*>")
_MD_DECOR_RE = re.compile(r"~~|[`#>_]+")

# 匹配中文书名/直角引号与双引号台词（支持跨行但不跨越双空行）
_DIALOGUE_QUOTE_RE = re.compile(
    r"「([^「」]{1,600})」|『([^『』]{1,600})』|“([^“”]{1,600})”|\"([^\"\n]{2,600})\""
)


# ───────────────────────── 12 种情感表演导演目录 ─────────────────────────


@dataclass(frozen=True)
class EmotionProfile:
    code: str
    label: str  # 聊天室播放条上展示的中文情绪导演徽章
    gemini_style: str  # 传给 Gemini 3.8 TTS 的 speech_metadata.style
    openai_note: str  # 传给 OpenAI 兼容情感 TTS 的 instructions 片段
    edge_rate_delta: int  # 相对基准语速百分比偏移（如 -8 表示放慢 8%）
    edge_pitch_hz: int  # 相对基准音调偏移 Hz
    vocal_tag: str = ""  # 可选点缀在合适位置的内联标签（仅 Gemini 3.8 TTS 使用）
    keywords: Tuple[str, ...] = ()


EMOTION_PROFILES: Dict[str, EmotionProfile] = {
    "whisper_shy": EmotionProfile(
        code="whisper_shy",
        label="💕 羞怯轻语",
        gemini_style="soft, shy, slightly breathy intimate whisper, gentle blushing warmth, tender delicate pacing",
        openai_note="语气轻柔羞怯，略带耳语般的呼吸感与脸红心跳的温柔停顿",
        edge_rate_delta=-8,
        edge_pitch_hz=6,
        vocal_tag="<breath>",
        keywords=(
            "脸红", "耳根", "发烫", "红晕", "羞", "害羞", "低声", "轻声",
            "耳语", "呢喃", "细语", "咬唇", "躲闪", "不敢看",
            "小声", "压低声音", "心跳", "微微发红", "抿唇", "whisper", "blush",
        ),
    ),
    "teasing_playful": EmotionProfile(
        code="teasing_playful",
        label="✨ 戏谑轻笑",
        gemini_style="playful, teasing, warm smirk in the voice, lively expressive melody with amused charm",
        openai_note="带着含笑调侃与狡黠俏皮的语气，尾音轻扬富有戏剧挑逗感",
        edge_rate_delta=4,
        edge_pitch_hz=8,
        vocal_tag="<chuckle>",
        keywords=(
            "轻笑", "笑道", "噗嗤", "笑声", "坏笑", "戏谑", "调侃", "挑眉", "眨眼",
            "狡黠", "勾唇", "嘴角勾起", "嘴角微扬", "玩味", "打趣", "笑吟吟", "逗", "偷笑",
            "俏皮", "咯咯", "哈哈", "呵呵", "smirk", "chuckle", "teas",
        ),
    ),
    "mysterious_seductive": EmotionProfile(
        code="mysterious_seductive",
        label="🌙 慵懒魅惑",
        gemini_style="velvety, sultry, unhurried seductive murmur with playful mystery and magnetic allure",
        openai_note="慵懒低缓而充满磁性魅惑，吐字清晰从容，带着神秘与危险的吸引力",
        edge_rate_delta=-8,
        edge_pitch_hz=-4,
        vocal_tag="<short pause>",
        keywords=(
            "魅惑", "慵懒", "撩", "诱", "挑起下巴", "指尖划过", "危险", "暗夜",
            "黑玫瑰", "低哑", "沙哑", "迷离", "醉人", "吐息", "暧昧", "勾人",
            "似笑非笑", "贴着耳廓", "慢条斯理", "摇晃酒杯", "seductive", "sultry",
        ),
    ),
    "warm_affectionate": EmotionProfile(
        code="warm_affectionate",
        label="🌸 温柔深情",
        gemini_style="warm, tender, deeply affectionate and soothing, gentle loving intimacy",
        openai_note="温柔缱绻、充满疼惜与宠溺感，语调柔和舒缓而真挚动人",
        edge_rate_delta=-6,
        edge_pitch_hz=2,
        vocal_tag="",
        keywords=(
            "温柔", "柔声", "轻抚", "拥入怀", "抱紧", "宠溺", "深情", "目光柔和",
            "笑意温柔", "安抚", "摸了摸", "牵起", "掌心", "心疼", "别怕", "陪着你",
            "晚安", "喜欢你", "想你", "珍惜", "温暖", "gentle", "tender",
        ),
    ),
    "cheerful_lively": EmotionProfile(
        code="cheerful_lively",
        label="🎵 元气雀跃",
        gemini_style="bright, cheerful, lively and enthusiastic with sparkling upbeat energy",
        openai_note="明快活泼、充满元气与欣喜雀跃的情绪，节奏轻快有感染力",
        edge_rate_delta=8,
        edge_pitch_hz=10,
        vocal_tag="",
        keywords=(
            "雀跃", "兴奋", "开心", "高兴", "眼睛一亮", "欢呼", "蹦", "元气",
            "太好了", "好耶", "期待", "闪闪发亮", "挥手", "灿烂", "cheerful",
            "excited", "happy",
        ),
    ),
    "angry_tsundere": EmotionProfile(
        code="angry_tsundere",
        label="🔥 傲娇愠怒",
        gemini_style="feisty, indignant and slightly flustered, sharp expressive emphasis with dramatic fire",
        openai_note="带着娇嗔愠怒或傲娇不服气的锋芒，重音分明、情绪起伏鲜明",
        edge_rate_delta=7,
        edge_pitch_hz=5,
        vocal_tag="",
        keywords=(
            "冷哼", "哼了一声", "皱眉", "瞪", "恼", "生气", "怒", "拍桌", "喝道",
            "斥", "咬牙", "气呼呼", "别误会", "才不是", "笨蛋", "胡说", "滚",
            "放肆", "可恶", "哼！", "angry", "glare",
        ),
    ),
    "cold_commanding": EmotionProfile(
        code="cold_commanding",
        label="❄️ 清冷沉稳",
        gemini_style="cool, poised, calm and authoritative with composed aristocratic resonance",
        openai_note="清冷克制、沉稳笃定，吐字冷静优雅而自带压迫感与贵气",
        edge_rate_delta=-6,
        edge_pitch_hz=-6,
        vocal_tag="",
        keywords=(
            "冷淡", "冰冷", "清冷", "面无表情", "神色淡漠", "漠然", "居高临下",
            "平静", "淡淡地", "寒意", "威严", "审视", "沉声", "低沉", "冷静",
            "克制", "优雅", "cold", "calm",
        ),
    ),
    "sad_vulnerable": EmotionProfile(
        code="sad_vulnerable",
        label="💧 委屈低落",
        gemini_style="soft, melancholic, vulnerable and slightly trembling with fragile heartfelt emotion",
        openai_note="轻柔哽咽、带着委屈落寞与脆弱颤意，语速放缓充满怜惜感",
        edge_rate_delta=-10,
        edge_pitch_hz=-3,
        vocal_tag="<sigh>",
        keywords=(
            "眼眶", "泪", "哽咽", "颤抖", "发颤", "委屈", "难过", "失落", "寂寞",
            "孤独", "痛苦", "低头", "垂眸", "苦笑", "抱歉", "对不起", "不要走",
            "哭", "哽", "悲伤", "凄凉", "苍白", "sad", "tear",
        ),
    ),
    "surprised_flustered": EmotionProfile(
        code="surprised_flustered",
        label="⚡ 惊慌失措",
        gemini_style="surprised, startled and flustered, hurried breathless inflection",
        openai_note="略带吃惊与手足无措的急促感，语调上扬生动自然",
        edge_rate_delta=9,
        edge_pitch_hz=9,
        vocal_tag="<breath>",
        keywords=(
            "一惊", "怔住", "愣住", "瞪大眼", "吓了一跳", "惊呼", "慌忙", "结巴",
            "手足无措", "猛地抬头", "什么？！", "等等", "别——", "惊愕", "惊讶",
            "startled", "surprised",
        ),
    ),
    "intense_dramatic": EmotionProfile(
        code="intense_dramatic",
        label="⚔️ 激昂戏剧",
        gemini_style="intense, urgent, passionate dramatic theatrical delivery with strong emotional projection",
        openai_note="充满戏剧张力与紧迫感，情感浓烈饱满、铿锵有力",
        edge_rate_delta=7,
        edge_pitch_hz=2,
        vocal_tag="",
        keywords=(
            "拔剑", "冲", "决绝", "誓言", "命运", "绝不", "咆哮", "嘶吼", "紧握",
            "狂风", "雷鸣", "激昂", "宣誓", "战斗", "宿命", "危机", "剧烈",
        ),
    ),
    "sigh_weary": EmotionProfile(
        code="sigh_weary",
        label="🍃 轻叹感怀",
        gemini_style="relaxed, wistful, slightly weary gentle delivery with soft reflective pauses",
        openai_note="带着轻轻叹息与慵懒感怀，节奏舒展自然、娓娓道来",
        edge_rate_delta=-8,
        edge_pitch_hz=-4,
        vocal_tag="<sigh>",
        keywords=(
            "叹了口气", "叹息", "轻叹", "长叹", "无奈", "疲惫", "倦", "靠在",
            "望向窗外", "恍惚", "回忆", "往事", "可惜", "罢了", "sigh", "weary",
        ),
    ),
    "natural_expressive": EmotionProfile(
        code="natural_expressive",
        label="🎙️ 沉浸演绎",
        gemini_style="natural, vivid, emotionally expressive anime drama voice acting with clear cadence",
        openai_note="自然生动、富有二次元广播剧般的呼吸节奏与情感层次，拒绝机械念稿",
        edge_rate_delta=0,
        edge_pitch_hz=0,
        vocal_tag="",
        keywords=(),
    ),
}


@dataclass
class DirectedSegment:
    """单个待表演的语音分镜（一段台词或一段旁白）。"""

    text: str  # 干净可读正文
    is_dialogue: bool  # True=角色台词, False=动作/环境旁白
    emotion_code: str
    emotion_label: str
    gemini_style: str
    gemini_text: str  # 允许含 Gemini 3.8 TTS 原生内联标签（<sigh> / <chuckle> / <short pause>）
    edge_rate_delta: int
    edge_pitch_hz: int
    stage_cue: str = ""  # 触发情绪判断的相邻动作线索
    speaker_role: str = "character"  # "character" | "traveler"
    speaker_name: str = ""


@dataclass
class SpeechScript:
    """整条剧情消息解析完成的完整导演演出脚本。"""

    mode: str  # "dialogue_only" | "full_story"
    segments: List[DirectedSegment] = field(default_factory=list)
    primary_emotion_code: str = "natural_expressive"
    primary_emotion_label: str = "🎙️ 沉浸演绎"
    spoken_text: str = ""  # 合并后的纯净朗读台词摘要（用于展示与非分镜引擎输入）
    openai_instructions: str = ""
    dialogue_count: int = 0
    fallback_to_full: bool = False


def clean_roleplay_text(raw_text: str) -> str:
    """剥离思考过程、折叠块、状态栏、OOC 注释、代码块与装饰符，只保留干净剧情正文。"""
    text = (raw_text or "").replace("\r\n", "\n").replace("\r", "\n")
    text = _DETAILS_BLOCK_RE.sub("", text)
    text = _THINK_BLOCK_RE.sub("", text)
    if re.search(r"</(?:think|thought|thinking|reasoning|cot|scratchpad|思考|推理|思维链)>", text, re.IGNORECASE):
        text = _UNCLOSED_THINK_RE.sub("", text)
    text = _STATUS_BLOCK_RE.sub("", text)
    text = _CODE_FENCE_RE.sub("", text)
    text = _BOX_STATUS_LINE_RE.sub("", text)
    text = _OOC_RE.sub("", text)
    text = _HTML_TAG_RE.sub("", text)
    # 去掉单独一行纯分隔符（--- / *** / ===）
    text = re.sub(r"(?m)^\s*[-=*·—─]{3,}\s*$", "", text)
    text = re.sub(r"\n{3,}", "\n\n", text)
    return text.strip()


def _sanitize_spoken_line(line: str) -> str:
    """清理单段朗读文本里的 Markdown 粗体/斜体星号与多余空白。"""
    cleaned = line.replace("*", "").replace("＊", "")
    cleaned = _MD_DECOR_RE.sub("", cleaned)
    # 折叠连续空白但保留标点
    cleaned = re.sub(r"[ \t]+", " ", cleaned)
    cleaned = re.sub(r"\n+", "，", cleaned)
    cleaned = re.sub(r"[，,]{2,}", "，", cleaned)
    return cleaned.strip(" \t\n")


def _detect_emotion(
    spoken_text: str,
    stage_cue: str,
    character_persona: str = "",
    trailing_cue: str = "",
) -> EmotionProfile:
    """结合「前置紧邻动作描写 + 后置简短回指收尾 + 台词语义与标点 + 角色人设气质」综合打分选出最佳情绪导演。"""
    scores: Dict[str, float] = {k: 0.0 for k in EMOTION_PROFILES}
    cue_lower = (stage_cue or "").lower()
    trailing_lower = (trailing_cue or "").lower()
    line_lower = (spoken_text or "").lower()
    persona_lower = (character_persona or "").lower()

    for code, profile in EMOTION_PROFILES.items():
        if not profile.keywords:
            continue
        for kw in profile.keywords:
            if kw in cue_lower:
                # 紧邻台词之前的动作/神态描写最直接反映当下表演情绪，权重最高
                scores[code] += 3.2
            if trailing_lower and kw in trailing_lower:
                # 台词之后简短回指收尾动作（如「她轻笑道」）权重适中，不喧宾夺主
                scores[code] += 1.4
            if kw in line_lower:
                scores[code] += 2.0
            if persona_lower and kw in persona_lower:
                # 角色长期气质只给微弱先验加分，不覆盖具体情境情绪
                scores[code] += 0.35

    # 标点与语气词微调
    if any(t in spoken_text for t in ("……", "...", "——")):
        scores["whisper_shy"] += 0.8
        scores["sad_vulnerable"] += 0.7
        scores["sigh_weary"] += 0.5
    if any(t in spoken_text for t in ("~", "～", "嘛", "呀", "呢~", "咯")):
        scores["teasing_playful"] += 1.2
        scores["cheerful_lively"] += 0.9
    if spoken_text.count("！") + spoken_text.count("!") >= 2:
        scores["intense_dramatic"] += 1.0
        scores["angry_tsundere"] += 0.9
        scores["cheerful_lively"] += 0.6
    if any(t in spoken_text for t in ("？！", "?!", "！？", "!?")):
        scores["surprised_flustered"] += 1.6
    if any(t in spoken_text for t in ("唔", "嗯…", "啊…", "呜")):
        scores["whisper_shy"] += 1.0

    best_code = max(scores, key=lambda c: scores[c])
    if scores[best_code] < 1.2:
        return EMOTION_PROFILES["natural_expressive"]
    return EMOTION_PROFILES[best_code]


def _decorate_gemini_transcript(
    text: str,
    profile: EmotionProfile,
    stage_cue: str,
) -> str:
    """按 Gemini 3.8 TTS 规范，在贴切处点缀 `<sigh>` / `<chuckle>` / `<breath>` / `<short pause>`。"""
    out = text
    # 省略号转自然停顿（避免塞太多标签导致失真，最多 2 处）
    pause_count = 0

    def _replace_ellipsis(match: re.Match[str]) -> str:
        nonlocal pause_count
        pause_count += 1
        if pause_count <= 2:
            return "... <short pause> "
        return "…"

    out = re.sub(r"……|\.{3,}", _replace_ellipsis, out)

    cue = stage_cue or ""
    if any(k in cue for k in ("轻笑", "噗嗤", "笑了一声", "坏笑", "偷笑", "咯咯")):
        if "<chuckle>" not in out:
            out = f"<chuckle> {out}"
    elif any(k in cue for k in ("叹了口气", "轻叹", "长叹", "叹息")):
        if "<sigh>" not in out:
            out = f"<sigh> {out}"
    elif any(k in cue for k in ("轻咳", "咳嗽", "清了清嗓子")):
        out = f"<cough> {out}"
    elif profile.vocal_tag and profile.vocal_tag not in out and len(out) >= 8:
        if profile.code in ("whisper_shy", "sad_vulnerable"):
            out = f"{profile.vocal_tag} {out}"
    return out.strip()


def _extract_trailing_attribution(after_segment: str, has_next_dialogue: bool) -> str:
    """提取引号之后的简短回指动作（避免把引出下一句台词的动作误算给前一句）。"""
    text = (after_segment or "").strip(" \t\n*＊")
    if not text:
        return ""
    first_sentence = re.split(r"[。\n!?！？]", text, maxsplit=1)[0].strip(" \t*＊")
    if not first_sentence:
        return ""
    if has_next_dialogue:
        # 两句台词之间的描写若明显是引出下一句（如「说完她…」「接着…」「补充了一句」），归属下一句
        if any(k in first_sentence for k in ("说完", "接着", "随即", "随后", "又", "补充", "继续", "顿了顿", "话音刚落")):
            return ""
        # 仅当是紧随引号后的简短回指（如「她轻笑道」「他低声问」）才归属前一句
        if len(first_sentence) <= 24 and any(k in first_sentence for k in ("道", "说", "问", "答", "笑", "叹", "呢喃", "低语")):
            return first_sentence
        return ""
    return first_sentence[:50]


_SPEAKER_TAG_END_RE = re.compile(r"(?:^|\n)\s*[\{｛]([^\}｝\n]{1,24})[\}｝]\s*$")


def _normalize_speaker_key(name: str) -> str:
    return re.sub(r"\s+", "", (name or "")).strip().lower()


def _extract_trailing_speaker_tag(before_text: str) -> Tuple[str, str]:
    """提取紧邻台词引号前的 `{说话人}` 标签，并从前置旁白中剥离。"""
    m = _SPEAKER_TAG_END_RE.search(before_text or "")
    if not m:
        return (before_text or "").strip(), ""
    speaker_name = m.group(1).strip()
    cleaned_before = (before_text[: m.start()] or "").strip()
    return cleaned_before, speaker_name


def _resolve_speaker_role(
    speaker_name: str,
    *,
    character_name: str = "",
    traveler_name: str = "",
) -> str:
    tag_key = _normalize_speaker_key(speaker_name)
    if not tag_key:
        return "character"
    char_key = _normalize_speaker_key(character_name)
    trav_key = _normalize_speaker_key(traveler_name)
    if trav_key and (tag_key == trav_key or trav_key in tag_key or tag_key in trav_key):
        return "traveler"
    if char_key and (tag_key == char_key or char_key in tag_key or tag_key in char_key):
        return "character"
    if tag_key in {"旅人", "玩家", "用户", "user", "traveler", "你"}:
        return "traveler"
    return "character"


def direct_roleplay_speech(
    raw_text: str,
    *,
    mode: str = "dialogue_only",
    character_name: str = "",
    character_persona: str = "",
    traveler_name: str = "",
    acting_style: str = "",
    max_chars: int = 1200,
) -> SpeechScript:
    """将酒馆剧情文本编排为带情感导演指令的分镜脚本。"""
    normalized_mode = "full_story" if mode == "full_story" else "dialogue_only"
    cleaned = clean_roleplay_text(raw_text)
    if not cleaned:
        return SpeechScript(mode=normalized_mode)

    raw_chunks: List[Tuple[bool, str, str, str, str, str]] = []  # (is_dialogue, content, before_cue, trailing_cue, speaker_role, speaker_name)
    matches = list(_DIALOGUE_QUOTE_RE.finditer(cleaned))

    if matches:
        cursor = 0
        for idx, m in enumerate(matches):
            raw_before = cleaned[cursor : m.start()].strip()
            before, speaker_name = _extract_trailing_speaker_tag(raw_before)
            speaker_role = _resolve_speaker_role(
                speaker_name,
                character_name=character_name,
                traveler_name=traveler_name,
            )
            quote_text = next((g for g in m.groups() if g is not None), "").strip()
            has_next = idx + 1 < len(matches)
            next_start = matches[idx + 1].start() if has_next else len(cleaned)
            after_segment = cleaned[m.end() : next_start].strip()
            trailing_cue = _extract_trailing_attribution(after_segment, has_next_dialogue=has_next)
            if before:
                raw_chunks.append((False, before, before, "", "character", ""))
            if quote_text:
                # 前置紧邻动作描写作为主导演出线索，后置仅在明确回指本句时作为补充线索，杜绝相邻台词串戏
                raw_chunks.append((True, quote_text, before[-160:], trailing_cue, speaker_role, speaker_name))
            cursor = m.end()
        tail = cleaned[cursor:].strip()
        if tail:
            raw_chunks.append((False, tail, tail, "", "character", ""))
    else:
        # 没有引号（例如纯第一人称独白或直接口语回复）
        raw_chunks.append((True, cleaned, cleaned, "", "character", ""))

    dialogue_items = [c for c in raw_chunks if c[0]]
    fallback_to_full = False

    if normalized_mode == "dialogue_only" and dialogue_items:
        selected = dialogue_items
    else:
        if normalized_mode == "dialogue_only" and not dialogue_items:
            fallback_to_full = True
        selected = raw_chunks

    segments: List[DirectedSegment] = []
    emotion_weight: Dict[str, int] = {}
    total_chars = 0
    acting_hint = (acting_style or "").strip()

    for is_dialogue, raw_seg, cue, trailing_cue, speaker_role, speaker_name in selected:
        spoken = _sanitize_spoken_line(raw_seg)
        if not spoken:
            continue
        if total_chars >= max_chars:
            break
        remaining = max_chars - total_chars
        if len(spoken) > remaining:
            spoken = spoken[:remaining].rstrip("，,、 ") + "。"
        total_chars += len(spoken)

        if is_dialogue:
            profile = _detect_emotion(
                spoken,
                cue,
                character_persona,
                trailing_cue=trailing_cue,
            )
            style_parts = [profile.gemini_style]
            if acting_hint:
                style_parts.insert(0, acting_hint)
            gemini_style = ", ".join(style_parts)
            combined_cue = f"{cue} {trailing_cue}".strip()
            gemini_text = _decorate_gemini_transcript(spoken, profile, combined_cue)
            edge_rate = profile.edge_rate_delta
            edge_pitch = profile.edge_pitch_hz
        else:
            # 旁白描写用温柔克制的戏剧叙述腔，和角色台词形成鲜明听觉层次
            profile = EMOTION_PROFILES["natural_expressive"]
            gemini_style = (
                "calm, evocative audiobook narration, soft intimate storytelling tone"
            )
            gemini_text = spoken
            edge_rate = -4
            edge_pitch = -2

        segments.append(
            DirectedSegment(
                text=spoken,
                is_dialogue=is_dialogue,
                emotion_code=profile.code,
                emotion_label=profile.label,
                gemini_style=gemini_style,
                gemini_text=gemini_text,
                edge_rate_delta=edge_rate,
                edge_pitch_hz=edge_pitch,
                stage_cue=cue[:120],
                speaker_role=speaker_role,
                speaker_name=speaker_name,
            )
        )
        if is_dialogue:
            emotion_weight[profile.code] = emotion_weight.get(profile.code, 0) + len(spoken)

    if not segments:
        return SpeechScript(mode=normalized_mode)

    # 选出整段演出的主导情绪徽章（优先非默认情绪，让情绪标签更有代入感）
    non_default = {k: v for k, v in emotion_weight.items() if k != "natural_expressive"}
    if non_default:
        primary_code = max(non_default, key=lambda c: non_default[c])
    elif emotion_weight:
        primary_code = max(emotion_weight, key=lambda c: emotion_weight[c])
    else:
        primary_code = "natural_expressive"

    primary_profile = EMOTION_PROFILES.get(primary_code, EMOTION_PROFILES["natural_expressive"])
    spoken_text = "\n".join(seg.text for seg in segments)

    # 生成给 OpenAI 兼容情感模型（如 gpt-4o-mini-tts / CosyVoice / MiniMax）的完整中文导演指令
    inst_parts = [
        f"你正在扮演二次元角色「{character_name or '角色'}」进行沉浸式有声配音演出，绝对不要用机械播报腔，请像顶级动画声优一样富有感情和呼吸感地念出台词。",
        f"核心表演情绪：{primary_profile.openai_note}。",
    ]
    if acting_hint:
        inst_parts.append(f"角色专属声线与演戏风格：{acting_hint}。")
    if normalized_mode == "full_story" and any(not s.is_dialogue for s in segments):
        inst_parts.append("旁白描写请温柔舒缓，进入角色台词时立刻切换为鲜活饱满的人物语气。")

    return SpeechScript(
        mode=normalized_mode,
        segments=segments,
        primary_emotion_code=primary_profile.code,
        primary_emotion_label=primary_profile.label,
        spoken_text=spoken_text,
        openai_instructions=" ".join(inst_parts),
        dialogue_count=sum(1 for s in segments if s.is_dialogue),
        fallback_to_full=fallback_to_full,
    )
