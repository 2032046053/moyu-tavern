"""墨屿酒馆 · 多引擎情感语音合成 (TTS) 服务、角色声线原型库与内容哈希缓存。

支持 4 大语音引擎无缝切换与优雅兜底：
1. `gemini` ：Google Gemini 3.8 Flash TTS (`gemini-3.8-flash-tts` / `gemini-3.8-flash-lite-tts`)
              通过最新 `/v1beta/interactions` 接口，支持逐句 `speech_metadata.style` 表演导演指令
              与 `<sigh>` / `<chuckle>` / `<breath>` / `<short pause>` 原生内联人声标签；
2. `openai` ：兼容 OpenAI `gpt-4o-mini-tts`（带情感 `instructions`）、硅基流动 CosyVoice2 / IndexTTS、
              MiniMax、NewAPI / OneAPI 等 `/v1/audio/speech` 标准接口；
3. `fish`   ：Fish Audio `/v1/tts` 二次元声优引擎（支持 `reference_id` 角色声优音色）；
4. `edge`   ：微软神经网络免费保底语音 (`edge-tts`)，零密钥开箱可用，按情绪分镜动态调制语速与音高。
"""

from __future__ import annotations

import base64
from dataclasses import dataclass
import hashlib
import io
import json
import os
from pathlib import Path
import time
from typing import Any, Dict, List, Optional, Tuple
from urllib.parse import urlsplit
import wave
import httpx

from ..core.config import get_settings
from ..engine.dialogue_director import SpeechScript, direct_roleplay_speech
from .llm_client import get_shared_http_client

TTS_CACHE_MAX_FILES = 240
TTS_CACHE_MAX_BYTES = 120 * 1024 * 1024  # 120MB 上限，自动按 LRU 淘汰最旧音频

VALID_TTS_PROVIDERS = ("edge", "gemini", "openai", "fish")
VALID_READ_MODES = ("dialogue_only", "full_story")


@dataclass(frozen=True)
class VoicePreset:
    id: str
    label: str
    gender: str  # "female" | "male"
    badge: str
    description: str
    sample_line: str
    style_prompt: str
    gemini_voice: str
    openai_voice: str
    edge_voice: str
    edge_pitch_offset: int = 0
    edge_rate_offset: int = 0

    def to_dict(self) -> Dict[str, Any]:
        return {
            "id": self.id,
            "label": self.label,
            "gender": self.gender,
            "badge": self.badge,
            "description": self.description,
            "sampleLine": self.sample_line,
            "stylePrompt": self.style_prompt,
            "geminiVoice": self.gemini_voice,
            "openaiVoice": self.openai_voice,
            "edgeVoice": self.edge_voice,
        }


# 微软免费 Edge-TTS 端点已下线/转付费的旧版中文神经语音自动映射表，防止历史角色自定义音色哑火
LEGACY_EDGE_VOICE_REMAP: Dict[str, str] = {
    "zh-CN-XiaoshuangNeural": "zh-TW-HsiaoChenNeural",
    "zh-CN-XiaohanNeural": "zh-TW-HsiaoYuNeural",
    "zh-CN-XiaomengNeural": "en-US-AvaMultilingualNeural",
    "zh-CN-XiaoruiNeural": "en-US-EmmaMultilingualNeural",
    "zh-CN-XiaomoNeural": "zh-CN-XiaoxiaoNeural",
    "zh-CN-XiaochenNeural": "zh-TW-HsiaoChenNeural",
    "zh-CN-XiaoqiuNeural": "zh-TW-HsiaoYuNeural",
    "zh-CN-XiaoxuanNeural": "zh-CN-XiaoxiaoNeural",
    "zh-CN-XiaoyanNeural": "en-US-AvaMultilingualNeural",
    "zh-CN-XiaoyouNeural": "zh-CN-XiaoyiNeural",
    "zh-CN-XiaozhenNeural": "en-US-EmmaMultilingualNeural",
    "zh-CN-YunzeNeural": "zh-CN-YunjianNeural",
    "zh-CN-YunyeNeural": "zh-CN-YunxiNeural",
    "zh-CN-YunfengNeural": "zh-CN-YunjianNeural",
    "zh-CN-YunhaoNeural": "zh-CN-YunyangNeural",
}

# 经过微软 Edge-TTS 免费端点实测可用的性别兜底音色链
EDGE_FALLBACK_VOICES_BY_GENDER: Dict[str, Tuple[str, ...]] = {
    "female": (
        "zh-CN-XiaoxiaoNeural",
        "zh-CN-XiaoyiNeural",
        "zh-TW-HsiaoChenNeural",
        "zh-TW-HsiaoYuNeural",
    ),
    "male": (
        "zh-CN-YunxiNeural",
        "zh-CN-YunyangNeural",
        "zh-CN-YunjianNeural",
        "zh-CN-YunxiaNeural",
    ),
}


# 10 大精选二次元角色声线原型（覆盖少女/御姐/清冷/甜娇/治愈/魅惑 + 古风公子/低沉公爵/阳光少年/腹黑公子）
# 所有 edge_voice 均选用微软免费 Edge-TTS 公开端点实测可用的神经语音（6 女 + 4 男独立声线，无已下线 Azure 付费独占音色）
VOICE_PRESETS: List[VoicePreset] = [
    VoicePreset(
        id="sakura_genki",
        label="元气樱音少女",
        gender="female",
        badge="甜美活泼",
        description="清甜明亮的少女声线，带着笑意与元气尾音，适合校园、主唱与活泼旅伴",
        sample_line="*她歪了歪头，眼睛亮晶晶地看着你* 「喂，今晚的位置我可一直帮你留着呢，快坐下来听我说说今天的新发现吧！」",
        style_prompt="bright youthful anime girl voice, sweet melodic inflection, expressive and lively",
        gemini_voice="Zephyr",
        openai_voice="nova",
        edge_voice="zh-CN-XiaoyiNeural",
        edge_pitch_offset=4,
        edge_rate_offset=4,
    ),
    VoicePreset(
        id="velvet_queen",
        label="魅惑御姐女王",
        gender="female",
        badge="慵懒撩人",
        description="丝绒般优雅低缓的御姐声线，吐字从容带笑，适合怪盗女王、老板娘与神秘御姐",
        sample_line="*她轻摇着手中的红酒杯，勾唇贴近你的耳畔* 「给你一个机会，今晚……你是想带走这颗宝石，还是带走我呢？」",
        style_prompt="velvety mature anime femme fatale voice, playful sultry poise, unhurried elegance",
        gemini_voice="Kore",
        openai_voice="shimmer",
        edge_voice="zh-CN-XiaoxiaoNeural",
        edge_pitch_offset=-4,
        edge_rate_offset=-4,
    ),
    VoicePreset(
        id="sweet_tsundere",
        label="反差傲娇学妹",
        gender="female",
        badge="娇嗔反差",
        description="清脆灵动又容易害羞结巴的少女声线，嘴硬心软反差感拉满",
        sample_line="*她耳根泛红，别过脸去小声嘀咕* 「哼、才不是专门在天台等你呢！只是刚好顺路……你别笑啊！」",
        style_prompt="youthful expressive tsundere anime girl voice, quick playful shifts between feisty and shy",
        gemini_voice="Leda",
        openai_voice="coral",
        edge_voice="zh-TW-HsiaoChenNeural",
        edge_pitch_offset=5,
        edge_rate_offset=6,
    ),
    VoicePreset(
        id="cool_ice_maiden",
        label="清冷白月光",
        gender="female",
        badge="冷艳优雅",
        description="清冽克制、吐字如玉石轻叩的高冷女声，偶尔流露的温柔格外动人",
        sample_line="*雪光映在她微垂的睫毛上，她声音很轻却异常清晰* 「夜深了，披上这件斗篷。我只说一遍，别冻着自己。」",
        style_prompt="cool poised serene young woman voice, crystal clear diction, understated tender warmth",
        gemini_voice="Vindemiatrix",
        openai_voice="sage",
        edge_voice="zh-TW-HsiaoYuNeural",
        edge_pitch_offset=-3,
        edge_rate_offset=-4,
    ),
    VoicePreset(
        id="gentle_healer",
        label="温柔治愈大姐姐",
        gender="female",
        badge="柔声安抚",
        description="如深夜暖茶般绵软亲切的大姐姐声线，极富安抚力与陪伴感",
        sample_line="*她递来一杯温热的蜂蜜柚子茶，目光柔和得像月光* 「今天一定很累了吧？没关系的，在这里可以慢慢歇一会儿。」",
        style_prompt="warm gentle soothing older-sister anime voice, affectionate and comforting",
        gemini_voice="Achernar",
        openai_voice="alloy",
        edge_voice="en-US-AvaMultilingualNeural",
        edge_pitch_offset=-1,
        edge_rate_offset=-4,
    ),
    VoicePreset(
        id="mysterious_whisper",
        label="幽夜耳语魔女",
        gender="female",
        badge="气声神秘",
        description="轻柔带气声、充满秘境幻想与微病娇张力的空灵少女声线",
        sample_line="*烛火轻轻晃动，她指尖搭在占卜水晶球上低喃* 「命运的丝线已经把你带到我身边了……这次，可不许偷偷逃走哦。」",
        style_prompt="ethereal breathy mysterious young woman voice, intimate hushed drama",
        gemini_voice="Despina",
        openai_voice="shimmer",
        edge_voice="en-US-EmmaMultilingualNeural",
        edge_pitch_offset=-4,
        edge_rate_offset=-6,
    ),
    VoicePreset(
        id="ancient_noble_male",
        label="清润古风公子",
        gender="male",
        badge="温雅病弱",
        description="温润如玉、略带书卷气与清雅病弱美感的青年男声，适合古风世子与谋士",
        sample_line="*他轻摇折扇，眉眼染上三分淡笑* 「秋雨微凉，你既踏入这王府小轩，便陪我下完这局残棋再走吧。」",
        style_prompt="refined poetic young Chinese nobleman voice, smooth warm elegance with subtle fragility",
        gemini_voice="Algieba",
        openai_voice="echo",
        edge_voice="zh-CN-YunxiNeural",
        edge_pitch_offset=-1,
        edge_rate_offset=-2,
    ),
    VoicePreset(
        id="deep_duke_male",
        label="低沉禁欲公爵",
        gender="male",
        badge="磁性低音",
        description="低沉醇厚、自带贵族压迫与护短宠溺感的大提琴般男声",
        sample_line="*他摘下白手套，声音低沉而缓慢地落在你耳侧* 「不必向任何人低头。在我的领地里，你只需站在我身后。」",
        style_prompt="deep resonant aristocratic male voice, calm magnetic authority and quiet devotion",
        gemini_voice="Charon",
        openai_voice="onyx",
        edge_voice="zh-CN-YunjianNeural",
        edge_pitch_offset=-5,
        edge_rate_offset=-5,
    ),
    VoicePreset(
        id="sunny_boy_male",
        label="阳光清爽少年",
        gender="male",
        badge="少年澄澈",
        description="干净爽朗、笑声明快的青年少年声线，适合圣光王子、校园学长与热血旅伴",
        sample_line="*他笑着朝你伸出手，眼底满是藏不住的暖意* 「等你好久啦！走吧，趁着晚霞还没散，我们去海边走走！」",
        style_prompt="bright friendly youthful male voice, warm upbeat sincerity and cheerful energy",
        gemini_voice="Puck",
        openai_voice="ash",
        edge_voice="zh-CN-YunyangNeural",
        edge_pitch_offset=3,
        edge_rate_offset=4,
    ),
    VoicePreset(
        id="playful_rogue_male",
        label="腹黑戏谑公子",
        gender="male",
        badge="慵懒毒舌",
        description="漫不经心又带着危险笑意的青年男声，适合赌徒、吸血鬼与腹黑反派",
        sample_line="*他指间翻飞着一张黑桃王牌，轻笑一声抬眼望你* 「哟，这就想认输了？真正的赌局……现在才刚刚开始呢。」",
        style_prompt="playful charismatic roguish young male voice, teasing smirk and theatrical flair",
        gemini_voice="Fenrir",
        openai_voice="fable",
        edge_voice="zh-CN-YunxiaNeural",
        edge_pitch_offset=-2,
        edge_rate_offset=2,
    ),
]

VOICE_PRESET_MAP: Dict[str, VoicePreset] = {p.id: p for p in VOICE_PRESETS}


def list_voice_presets() -> List[Dict[str, Any]]:
    return [p.to_dict() for p in VOICE_PRESETS]


def infer_default_voice_preset(
    name: str = "",
    title: str = "",
    tags: Optional[List[str]] = None,
    persona: str = "",
) -> str:
    """根据角色名、头衔、标签与人设自动推荐最贴脸的声线原型 ID。"""
    blob = " ".join([name or "", title or "", " ".join(tags or []), persona or ""]).lower()
    if any(k in blob for k in ("世子", "公子", "古风", "王爷", "裴玄衣", "病弱美人", "剑仙", "仙尊")):
        if any(k in blob for k in ("女", "公主", "小姐", "娘子", "她")):
            return "cool_ice_maiden"
        return "ancient_noble_male"
    if any(k in blob for k in ("公爵", "执事", "少将", "总裁", "教官", "骑士", "男神", "低沉", "禁欲")):
        return "deep_duke_male"
    if any(k in blob for k in ("王子", "学长", "少年", "阳光", "男主")):
        return "sunny_boy_male"
    if any(k in blob for k in ("赌徒", "毒舌", "腹黑", "吸血鬼", "坏笑")):
        if not any(k in blob for k in ("女王", "少女", "她")):
            return "playful_rogue_male"
    if any(k in blob for k in ("怪盗", "女王", "卡蜜拉", "夜魅", "御姐", "老板娘", "魅惑")):
        return "velvet_queen"
    if any(k in blob for k in ("傲娇", "反差", "同桌", "陆星辞", "学妹", "娇蛮")):
        return "sweet_tsundere"
    if any(k in blob for k in ("魔女", "占卜", "克苏鲁", "病娇", "维多利亚", "神秘", "幽灵")):
        return "mysterious_whisper"
    if any(k in blob for k in ("清冷", "冷艳", "白月光", "冰山", "剑客", "圣女")):
        return "cool_ice_maiden"
    if any(k in blob for k in ("治愈", "温柔", "姐姐", "女仆", "茶馆", "医生")):
        return "gentle_healer"
    if any(k in blob for k in ("主唱", "星野", "樱", "元气", "汽水", "少女", "偶像")):
        return "sakura_genki"
    return "sakura_genki"


def infer_default_traveler_voice_preset(
    gender: str = "",
    character_preset_id: str = "",
) -> str:
    """根据旅人性别与角色声线自动推断默认旅人声线（默认选男声，避免与女角色撞声）。"""
    g = (gender or "").strip().lower()
    if g in ("female", "f", "女"):
        return "gentle_healer" if character_preset_id != "gentle_healer" else "cool_ice_maiden"
    if g in ("male", "m", "男"):
        return "sunny_boy_male" if character_preset_id != "sunny_boy_male" else "deep_duke_male"
    char_preset = VOICE_PRESET_MAP.get(character_preset_id)
    if char_preset and char_preset.gender == "male":
        return "gentle_healer"
    return "sunny_boy_male"


def normalize_voice_config(
    raw: Optional[Dict[str, Any]],
    *,
    name: str = "",
    title: str = "",
    tags: Optional[List[str]] = None,
    persona: str = "",
) -> Dict[str, Any]:
    """标准化角色声线配置，保证所有字段合法且带智能默认声线。"""
    data = raw if isinstance(raw, dict) else {}
    preset_id = str(data.get("voicePresetId") or data.get("voice_preset_id") or "").strip()
    if preset_id not in VOICE_PRESET_MAP:
        preset_id = infer_default_voice_preset(name, title, tags, persona)
    traveler_preset_id = str(
        data.get("travelerVoicePresetId") or data.get("traveler_voice_preset_id") or ""
    ).strip()
    if traveler_preset_id and traveler_preset_id not in VOICE_PRESET_MAP:
        traveler_preset_id = ""
    custom_voice_id = str(data.get("customVoiceId") or data.get("custom_voice_id") or "").strip()[:160]
    acting_style = str(data.get("actingStyle") or data.get("acting_style") or "").strip()[:240]
    read_mode = str(data.get("readMode") or data.get("read_mode") or "dialogue_only").strip()
    if read_mode not in VALID_READ_MODES:
        read_mode = "dialogue_only"
    try:
        speed = float(data.get("speed", 1.0))
    except (TypeError, ValueError):
        speed = 1.0
    speed = round(max(0.75, min(1.35, speed)), 2)
    return {
        "voicePresetId": preset_id,
        "travelerVoicePresetId": traveler_preset_id,
        "customVoiceId": custom_voice_id,
        "actingStyle": acting_style,
        "readMode": read_mode,
        "speed": speed,
    }


def normalize_tts_provider_config(raw: Optional[Dict[str, Any]]) -> Dict[str, Any]:
    """标准化后台官方 / 用户私有 TTS 引擎渠道配置。"""
    data = raw if isinstance(raw, dict) else {}
    provider = str(data.get("provider") or "edge").strip().lower()
    if provider not in VALID_TTS_PROVIDERS:
        provider = "edge"
    base_url = str(data.get("baseUrl") or data.get("base_url") or "").strip().rstrip("/")
    api_key = str(data.get("apiKey") or data.get("api_key") or "").strip()
    model = str(data.get("model") or "").strip()
    default_voice = str(data.get("defaultVoice") or data.get("default_voice") or "").strip()
    fallback_to_edge = bool(data.get("fallbackToEdge", True))

    if provider == "gemini":
        if not base_url:
            base_url = "https://generativelanguage.googleapis.com"
        if not model:
            model = "gemini-3.8-flash-tts"
    elif provider == "openai":
        if not base_url:
            base_url = "https://api.openai.com/v1"
        if not model:
            model = "gpt-4o-mini-tts"
    elif provider == "fish":
        if not base_url:
            base_url = "https://api.fish.audio"
        if not model:
            model = "speech-1.6"

    return {
        "provider": provider,
        "baseUrl": base_url,
        "apiKey": api_key,
        "model": model,
        "defaultVoice": default_voice,
        "fallbackToEdge": fallback_to_edge,
    }


def mask_tts_config_for_client(cfg: Dict[str, Any]) -> Dict[str, Any]:
    """向前端 / 后台展示配置时自动隐藏明文 API Key。"""
    key = str(cfg.get("apiKey") or "").strip()
    masked = ""
    if len(key) >= 10:
        masked = f"{key[:4]}…{key[-4:]}"
    elif key:
        masked = "已配置"
    return {
        "provider": cfg.get("provider", "edge"),
        "baseUrl": cfg.get("baseUrl", ""),
        "model": cfg.get("model", ""),
        "defaultVoice": cfg.get("defaultVoice", ""),
        "fallbackToEdge": bool(cfg.get("fallbackToEdge", True)),
        "hasApiKey": bool(key),
        "apiKeyMasked": masked,
    }


def resolve_effective_tts_config(
    official_cfg: Optional[Dict[str, Any]] = None,
    user_cfg: Optional[Dict[str, Any]] = None,
) -> Tuple[Dict[str, Any], str]:
    """按优先级解析当前生效的 TTS 渠道：用户私有配置 > 后台官方配置 > 环境变量 > 免费 Edge-TTS 保底。"""
    # 1. 用户自定义私有 TTS 渠道（仅在用户明确启用非 edge 且填了 key 时优先）
    if isinstance(user_cfg, dict) and user_cfg.get("enabled"):
        norm_user = normalize_tts_provider_config(user_cfg)
        if norm_user["provider"] == "edge" or norm_user["apiKey"]:
            return norm_user, "user_custom"

    # 2. 站长管理后台官方 TTS 配置
    if isinstance(official_cfg, dict) and official_cfg:
        norm_off = normalize_tts_provider_config(official_cfg)
        if norm_off["provider"] == "edge" or norm_off["apiKey"]:
            return norm_off, "official"

    # 3. 环境变量回退（可选在 .env 中设置 TTS_PROVIDER / TTS_API_KEY / TTS_BASE_URL / TTS_MODEL）
    env_provider = (os.getenv("TTS_PROVIDER") or "").strip().lower()
    env_key = (os.getenv("TTS_API_KEY") or "").strip()
    if env_provider in VALID_TTS_PROVIDERS and (env_provider == "edge" or env_key):
        return (
            normalize_tts_provider_config(
                {
                    "provider": env_provider,
                    "baseUrl": os.getenv("TTS_BASE_URL", ""),
                    "apiKey": env_key,
                    "model": os.getenv("TTS_MODEL", ""),
                    "defaultVoice": os.getenv("TTS_DEFAULT_VOICE", ""),
                    "fallbackToEdge": True,
                }
            ),
            "env",
        )

    # 4. 零配置免费开箱保底：微软神经网络语音 Edge-TTS
    return normalize_tts_provider_config({"provider": "edge", "fallbackToEdge": True}), "edge_free"


# ───────────────────────── 磁盘内容哈希缓存 ─────────────────────────


def get_tts_cache_dir() -> Path:
    cache_dir = Path(get_settings().upload_dir) / "tts_cache"
    cache_dir.mkdir(parents=True, exist_ok=True)
    return cache_dir


def _build_cache_key(payload: Dict[str, Any]) -> str:
    raw = json.dumps(payload, sort_keys=True, ensure_ascii=False)
    return hashlib.sha256(raw.encode("utf-8")).hexdigest()[:32]


def _prune_tts_cache(cache_dir: Path) -> None:
    """按修改时间 LRU 清理超额缓存文件，避免长期运行占满服务器存储。"""
    try:
        files = [p for p in cache_dir.iterdir() if p.is_file() and p.suffix in (".mp3", ".wav")]
        if len(files) <= TTS_CACHE_MAX_FILES:
            total_bytes = sum(p.stat().st_size for p in files)
            if total_bytes <= TTS_CACHE_MAX_BYTES:
                return
        files.sort(key=lambda p: p.stat().st_mtime)
        total_bytes = sum(p.stat().st_size for p in files)
        while files and (len(files) > TTS_CACHE_MAX_FILES or total_bytes > TTS_CACHE_MAX_BYTES):
            victim = files.pop(0)
            try:
                sz = victim.stat().st_size
                victim.unlink(missing_ok=True)
                total_bytes = max(0, total_bytes - sz)
            except OSError:
                pass
    except OSError:
        pass


def lookup_cached_audio(cache_key: str) -> Optional[Tuple[Path, str]]:
    cache_dir = get_tts_cache_dir()
    for ext, mime in ((".mp3", "audio/mpeg"), (".wav", "audio/wav")):
        fp = cache_dir / f"{cache_key}{ext}"
        if fp.is_file() and fp.stat().st_size > 128:
            try:
                os.utime(fp, None)
            except OSError:
                pass
            return fp, mime
    return None


def _save_cached_audio(cache_key: str, audio_bytes: bytes, mime_type: str) -> Path:
    cache_dir = get_tts_cache_dir()
    ext = ".wav" if "wav" in mime_type.lower() else ".mp3"
    target = cache_dir / f"{cache_key}{ext}"
    tmp = cache_dir / f".{cache_key}.{os.getpid()}.{time.time_ns()}.tmp"
    tmp.write_bytes(audio_bytes)
    tmp.replace(target)
    _prune_tts_cache(cache_dir)
    return target


# ───────────────────────── 4 大底层 TTS 引擎实现 ─────────────────────────


def _resolve_voice_id_for_provider(
    provider: str,
    preset: VoicePreset,
    voice_cfg: Dict[str, Any],
    provider_cfg: Dict[str, Any],
) -> str:
    custom = str(voice_cfg.get("customVoiceId") or "").strip()
    if custom:
        return custom
    if provider == "gemini":
        return preset.gemini_voice or provider_cfg.get("defaultVoice") or "Kore"
    if provider == "openai":
        # 如果中转站配置了全局默认音色（例如硅基流动 CosyVoice 的特定参考音色名），
        # 在未指定角色自定义音色时：如果全局默认音色含 ":"（如 FunAudioLLM/CosyVoice2-0.5B:anna）优先按中转格式组装
        default_v = str(provider_cfg.get("defaultVoice") or "").strip()
        if default_v and ":" in default_v:
            return default_v
        return preset.openai_voice or default_v or "nova"
    if provider == "fish":
        return str(provider_cfg.get("defaultVoice") or "").strip()
    return preset.edge_voice


async def _synthesize_gemini_tts(
    script: SpeechScript,
    preset: VoicePreset,
    voice_cfg: Dict[str, Any],
    provider_cfg: Dict[str, Any],
) -> Tuple[bytes, str]:
    """调用 Google Gemini 3.8 Flash TTS (`/v1beta/interactions`) 生成情感演艺级 WAV 音频。"""
    base = (provider_cfg.get("baseUrl") or "https://generativelanguage.googleapis.com").rstrip("/")
    parsed = urlsplit(base)
    path = parsed.path.rstrip("/")
    if path.endswith("/v1beta/interactions") or path.endswith("/v1/interactions"):
        endpoint = base
    elif path.endswith("/v1beta") or path.endswith("/v1"):
        endpoint = f"{base}/interactions"
    else:
        endpoint = f"{base}/v1beta/interactions"

    model = (provider_cfg.get("model") or "gemini-3.8-flash-tts").strip()
    api_key = (provider_cfg.get("apiKey") or "").strip()
    voice_name = _resolve_voice_id_for_provider("gemini", preset, voice_cfg, provider_cfg)
    speed = float(voice_cfg.get("speed") or 1.0)
    pace_hint = ""
    if speed <= 0.88:
        pace_hint = ", speaking slowly and gently"
    elif speed >= 1.12:
        pace_hint = ", speaking briskly and energetically"

    content_items: List[Dict[str, Any]] = []
    for seg in script.segments:
        style_text = f"{preset.style_prompt}, {seg.gemini_style}{pace_hint}".strip(", ")
        content_items.append(
            {
                "type": "text",
                "text": seg.gemini_text,
                "annotations": [
                    {
                        "type": "speech_metadata",
                        "style": style_text,
                    }
                ],
            }
        )

    body = {
        "model": model,
        "input": [
            {
                "type": "user_input",
                "content": content_items,
            }
        ],
        "response_format": {
            "type": "audio",
            "mime_type": "audio/wav",
            "sample_rate": 24000,
        },
        "generation_config": {
            "speech_config": [{"voice": voice_name}],
        },
    }

    client = get_shared_http_client()
    resp = await client.post(
        endpoint,
        headers={
            "x-goog-api-key": api_key,
            "Content-Type": "application/json",
        },
        json=body,
        timeout=httpx.Timeout(connect=12.0, read=60.0, write=15.0, pool=10.0),
    )
    if resp.status_code >= 400:
        detail = resp.text[:240].strip()
        raise RuntimeError(f"Gemini TTS 接口返回 {resp.status_code}: {detail}")

    data = resp.json()
    audio_b64 = ""
    mime_type = "audio/wav"
    for step in data.get("steps") or []:
        if not isinstance(step, dict):
            continue
        for part in step.get("content") or []:
            if isinstance(part, dict) and part.get("type") == "audio" and part.get("data"):
                audio_b64 = str(part["data"])
                mime_type = str(part.get("mime_type") or "audio/wav")
    if not audio_b64:
        # 兼容部分返回 outputs 结构的代理实现
        for part in data.get("outputs") or []:
            if isinstance(part, dict) and part.get("type") == "audio" and part.get("data"):
                audio_b64 = str(part["data"])
                mime_type = str(part.get("mime_type") or "audio/wav")

    if not audio_b64:
        raise RuntimeError("Gemini TTS 未返回有效音频数据")
    return base64.b64decode(audio_b64), mime_type


async def _synthesize_openai_compatible_tts(
    script: SpeechScript,
    preset: VoicePreset,
    voice_cfg: Dict[str, Any],
    provider_cfg: Dict[str, Any],
) -> Tuple[bytes, str]:
    """调用 OpenAI / 硅基流动 CosyVoice2 / MiniMax / 中转站 `/v1/audio/speech` 接口。"""
    base = (provider_cfg.get("baseUrl") or "https://api.openai.com/v1").rstrip("/")
    endpoint = base if base.endswith("/audio/speech") else f"{base}/audio/speech"
    model = (provider_cfg.get("model") or "gpt-4o-mini-tts").strip()
    api_key = (provider_cfg.get("apiKey") or "").strip()
    voice_id = _resolve_voice_id_for_provider("openai", preset, voice_cfg, provider_cfg)
    speed = float(voice_cfg.get("speed") or 1.0)

    payload: Dict[str, Any] = {
        "model": model,
        "input": script.spoken_text,
        "voice": voice_id,
        "response_format": "mp3",
        "speed": speed,
    }
    if script.openai_instructions:
        payload["instructions"] = script.openai_instructions

    headers = {
        "Authorization": f"Bearer {api_key}",
        "Content-Type": "application/json",
    }
    client = get_shared_http_client()
    resp = await client.post(
        endpoint,
        headers=headers,
        json=payload,
        timeout=httpx.Timeout(connect=12.0, read=60.0, write=15.0, pool=10.0),
    )
    # 若部分第三方中转不支持 instructions 字段（报 400/422），自动去掉 instructions 立即重试一次
    if resp.status_code in (400, 422) and "instructions" in payload:
        retry_payload = {k: v for k, v in payload.items() if k != "instructions"}
        resp = await client.post(
            endpoint,
            headers=headers,
            json=retry_payload,
            timeout=httpx.Timeout(connect=12.0, read=60.0, write=15.0, pool=10.0),
        )
    if resp.status_code >= 400:
        raise RuntimeError(f"OpenAI 兼容 TTS 返回 {resp.status_code}: {resp.text[:220]}")

    content_type = (resp.headers.get("content-type") or "audio/mpeg").split(";")[0].strip()
    if "json" in content_type.lower():
        raise RuntimeError(f"TTS 上游返回了非音频内容: {resp.text[:200]}")
    if len(resp.content) < 128:
        raise RuntimeError("TTS 上游返回的音频数据过短")
    return resp.content, content_type or "audio/mpeg"


async def _synthesize_fish_audio_tts(
    script: SpeechScript,
    preset: VoicePreset,
    voice_cfg: Dict[str, Any],
    provider_cfg: Dict[str, Any],
) -> Tuple[bytes, str]:
    """调用 Fish Audio `/v1/tts` 合成二次元角色声优语音。"""
    base = (provider_cfg.get("baseUrl") or "https://api.fish.audio").rstrip("/")
    endpoint = base if base.endswith("/tts") else f"{base}/v1/tts"
    api_key = (provider_cfg.get("apiKey") or "").strip()
    ref_id = _resolve_voice_id_for_provider("fish", preset, voice_cfg, provider_cfg)

    body: Dict[str, Any] = {
        "text": script.spoken_text,
        "format": "mp3",
        "mp3_bitrate": 128,
        "normalize": True,
    }
    if ref_id:
        body["reference_id"] = ref_id

    headers = {
        "Authorization": f"Bearer {api_key}",
        "Content-Type": "application/json",
    }
    model_hdr = (provider_cfg.get("model") or "").strip()
    if model_hdr:
        headers["model"] = model_hdr

    client = get_shared_http_client()
    resp = await client.post(
        endpoint,
        headers=headers,
        json=body,
        timeout=httpx.Timeout(connect=12.0, read=60.0, write=15.0, pool=10.0),
    )
    if resp.status_code >= 400:
        raise RuntimeError(f"Fish Audio TTS 返回 {resp.status_code}: {resp.text[:220]}")
    if len(resp.content) < 128:
        raise RuntimeError("Fish Audio 返回音频为空")
    return resp.content, "audio/mpeg"


def _resolve_edge_voice_name(preset: VoicePreset, voice_cfg: Dict[str, Any]) -> str:
    custom_v = str(voice_cfg.get("customVoiceId") or "").strip()
    raw_voice = custom_v if custom_v.endswith("Neural") else preset.edge_voice
    return LEGACY_EDGE_VOICE_REMAP.get(raw_voice, raw_voice)


async def _run_edge_tts_stream(
    edge_tts_mod: Any,
    grouped: List[Tuple[str, int, int]],
    voice_name: str,
    *,
    neutral_prosody: bool = False,
) -> bytes:
    audio_chunks: List[bytes] = []
    for text_part, rate_val, pitch_val in grouped:
        rate_str = "+0%" if neutral_prosody else f"{rate_val:+d}%"
        pitch_str = "+0Hz" if neutral_prosody else f"{pitch_val:+d}Hz"
        comm = edge_tts_mod.Communicate(
            text=text_part,
            voice=voice_name,
            rate=rate_str,
            pitch=pitch_str,
        )
        part_buf = bytearray()
        async for chunk in comm.stream():
            if chunk.get("type") == "audio":
                part_buf.extend(chunk.get("data") or b"")
        if part_buf:
            audio_chunks.append(bytes(part_buf))
    merged = b"".join(audio_chunks)
    if len(merged) < 128:
        raise RuntimeError(f"Edge-TTS 音色 {voice_name} 未返回有效音频")
    return merged


async def _synthesize_edge_tts(
    script: SpeechScript,
    preset: VoicePreset,
    voice_cfg: Dict[str, Any],
) -> Tuple[bytes, str]:
    """免费开箱保底：调用微软神经网络 Edge-TTS，按情绪分镜动态调节语速与音调，并内置参数与音色双层容错。"""
    try:
        import edge_tts  # type: ignore
    except ImportError as exc:
        raise RuntimeError("服务器未安装 edge-tts 依赖，请联系站长安装或配置云端 TTS 密钥") from exc

    primary_voice = _resolve_edge_voice_name(preset, voice_cfg)
    base_speed = float(voice_cfg.get("speed") or 1.0)
    base_rate_pct = int(round((base_speed - 1.0) * 100)) + preset.edge_rate_offset

    # 合并相邻同情绪段落以降低往返次数并保持断句自然（最多 4 段合成，延迟极低）
    grouped: List[Tuple[str, int, int]] = []
    for seg in script.segments:
        rate_val = max(-35, min(45, base_rate_pct + seg.edge_rate_delta))
        pitch_val = max(-18, min(18, preset.edge_pitch_offset + seg.edge_pitch_hz))
        if grouped and grouped[-1][1] == rate_val and grouped[-1][2] == pitch_val and len(grouped[-1][0]) < 260:
            prev_text, prev_r, prev_p = grouped[-1]
            grouped[-1] = (f"{prev_text} {seg.text}", prev_r, prev_p)
        elif len(grouped) >= 4:
            prev_text, prev_r, prev_p = grouped[-1]
            grouped[-1] = (f"{prev_text} {seg.text}", prev_r, prev_p)
        else:
            grouped.append((seg.text, rate_val, pitch_val))

    # 1. 首选目标音色（带动态情感语速/音高 -> 失败时自动回退中性语调重试）
    last_err: Optional[Exception] = None
    attempts: List[Tuple[str, bool]] = [(primary_voice, False), (primary_voice, True)]
    fallback_chain = EDGE_FALLBACK_VOICES_BY_GENDER.get(
        preset.gender, EDGE_FALLBACK_VOICES_BY_GENDER["female"]
    )
    for fb_voice in fallback_chain:
        if fb_voice != primary_voice:
            attempts.append((fb_voice, False))
            attempts.append((fb_voice, True))

    for voice_name, neutral in attempts:
        try:
            merged = await _run_edge_tts_stream(
                edge_tts, grouped, voice_name, neutral_prosody=neutral
            )
            return merged, "audio/mpeg"
        except Exception as exc:
            last_err = exc
            continue

    raise RuntimeError(
        f"微软神经语音未能生成有效音频，请检查网络或切换其他 TTS 引擎（{last_err}）"
    ) from last_err


def _concat_audio_segments(parts: List[Tuple[bytes, str]]) -> Tuple[bytes, str]:
    """拼接多段音频（支持 MP3 直接帧拼接与 WAV 无损 PCM 合并）。"""
    valid = [(b, m) for b, m in parts if b and len(b) >= 64]
    if not valid:
        raise RuntimeError("未能生成有效音频分段")
    if len(valid) == 1:
        return valid[0]
    first_mime = (valid[0][1] or "audio/mpeg").lower()
    if "wav" in first_mime and all("wav" in (m or "").lower() for _, m in valid):
        try:
            out_buf = io.BytesIO()
            params = None
            with wave.open(out_buf, "wb") as w_out:
                for raw_bytes, _ in valid:
                    with wave.open(io.BytesIO(raw_bytes), "rb") as w_in:
                        if params is None:
                            params = w_in.getparams()
                            w_out.setparams(params)
                        w_out.writeframes(w_in.readframes(w_in.getnframes()))
            return out_buf.getvalue(), "audio/wav"
        except Exception:
            pass
    return b"".join(b for b, _ in valid), "audio/mpeg"


def _split_script_by_speaker(script: SpeechScript) -> List[Tuple[str, SpeechScript]]:
    """将连续相同 speaker_role 的分镜合并为子脚本，供双声线交替合成。"""
    groups: List[Tuple[str, List[Any]]] = []
    for seg in script.segments:
        role = getattr(seg, "speaker_role", "character") or "character"
        if groups and groups[-1][0] == role:
            groups[-1][1].append(seg)
        else:
            groups.append((role, [seg]))

    result: List[Tuple[str, SpeechScript]] = []
    for role, segs in groups:
        sub = SpeechScript(
            mode=script.mode,
            segments=segs,
            primary_emotion_code=segs[0].emotion_code,
            primary_emotion_label=segs[0].emotion_label,
            spoken_text="\n".join(s.text for s in segs),
            openai_instructions=script.openai_instructions,
            dialogue_count=sum(1 for s in segs if s.is_dialogue),
            fallback_to_full=script.fallback_to_full,
        )
        result.append((role, sub))
    return result


async def synthesize_character_speech(
    *,
    raw_text: str,
    character_name: str = "",
    character_persona: str = "",
    traveler_name: str = "",
    traveler_gender: str = "",
    voice_config: Optional[Dict[str, Any]] = None,
    read_mode: Optional[str] = None,
    official_tts_cfg: Optional[Dict[str, Any]] = None,
    user_tts_cfg: Optional[Dict[str, Any]] = None,
) -> Dict[str, Any]:
    """统一执行「台词导演 → 缓存命中检查 → 多引擎情感合成（支持角色/旅人双声线） → 落盘返回元数据」。"""
    norm_voice = normalize_voice_config(
        voice_config,
        name=character_name,
        persona=character_persona,
    )
    effective_mode = read_mode if read_mode in VALID_READ_MODES else norm_voice["readMode"]
    preset = VOICE_PRESET_MAP.get(norm_voice["voicePresetId"], VOICE_PRESETS[0])
    traveler_preset_id = norm_voice.get("travelerVoicePresetId") or infer_default_traveler_voice_preset(
        gender=traveler_gender,
        character_preset_id=preset.id,
    )
    traveler_preset = VOICE_PRESET_MAP.get(traveler_preset_id, VOICE_PRESET_MAP["sunny_boy_male"])

    script = direct_roleplay_speech(
        raw_text,
        mode=effective_mode,
        character_name=character_name,
        character_persona=character_persona,
        traveler_name=traveler_name,
        acting_style=norm_voice["actingStyle"],
    )
    if not script.segments or not script.spoken_text.strip():
        raise ValueError("当前消息中没有可供朗读的有效台词内容")

    has_traveler_lines = any(
        getattr(s, "speaker_role", "character") == "traveler" for s in script.segments
    )

    provider_cfg, cfg_source = resolve_effective_tts_config(official_tts_cfg, user_tts_cfg)
    requested_provider = provider_cfg["provider"]

    cache_key = _build_cache_key(
        {
            "v": 3,
            "provider": requested_provider,
            "model": provider_cfg.get("model", ""),
            "voicePresetId": preset.id,
            "edgeVoice": _resolve_edge_voice_name(preset, norm_voice) if requested_provider == "edge" else "",
            "travelerVoicePresetId": traveler_preset.id if has_traveler_lines else "",
            "customVoiceId": norm_voice["customVoiceId"],
            "actingStyle": norm_voice["actingStyle"],
            "speed": norm_voice["speed"],
            "mode": effective_mode,
            "segments": [
                (s.text, s.emotion_code, s.gemini_style, getattr(s, "speaker_role", "character"))
                for s in script.segments
            ],
        }
    )

    cached_hit = lookup_cached_audio(cache_key)
    duration_est = max(1, int(round(len(script.spoken_text) / (4.4 * norm_voice["speed"]))))
    if cached_hit is not None:
        fp, mime = cached_hit
        return {
            "cacheKey": cache_key,
            "audioUrl": f"/api/tts/audio/{fp.name}",
            "mimeType": mime,
            "durationEstimateSec": duration_est,
            "emotionCode": script.primary_emotion_code,
            "emotionLabel": script.primary_emotion_label,
            "spokenText": script.spoken_text,
            "dialogueCount": script.dialogue_count,
            "fallbackToFull": script.fallback_to_full,
            "provider": requested_provider,
            "configSource": cfg_source,
            "voicePresetId": preset.id,
            "voiceLabel": preset.label,
            "travelerVoicePresetId": traveler_preset.id,
            "travelerVoiceLabel": traveler_preset.label,
            "cached": True,
            "fallbackNotice": "",
        }

    actual_provider = requested_provider
    fallback_notice = ""
    traveler_voice_cfg = {
        **norm_voice,
        "voicePresetId": traveler_preset.id,
        "customVoiceId": "",
        "actingStyle": "",
    }

    async def _run_single(
        p: str,
        sub_script: SpeechScript,
        seg_preset: VoicePreset,
        seg_voice_cfg: Dict[str, Any],
    ) -> Tuple[bytes, str]:
        if p == "gemini":
            return await _synthesize_gemini_tts(sub_script, seg_preset, seg_voice_cfg, provider_cfg)
        if p == "openai":
            return await _synthesize_openai_compatible_tts(sub_script, seg_preset, seg_voice_cfg, provider_cfg)
        if p == "fish":
            return await _synthesize_fish_audio_tts(sub_script, seg_preset, seg_voice_cfg, provider_cfg)
        return await _synthesize_edge_tts(sub_script, seg_preset, seg_voice_cfg)

    async def _run_provider(p: str) -> Tuple[bytes, str]:
        if not has_traveler_lines:
            return await _run_single(p, script, preset, norm_voice)
        chunks: List[Tuple[bytes, str]] = []
        for role, sub_script in _split_script_by_speaker(script):
            if role == "traveler":
                chunks.append(await _run_single(p, sub_script, traveler_preset, traveler_voice_cfg))
            else:
                chunks.append(await _run_single(p, sub_script, preset, norm_voice))
        return _concat_audio_segments(chunks)

    try:
        audio_bytes, mime_type = await _run_provider(requested_provider)
    except Exception as primary_err:
        if requested_provider != "edge" and provider_cfg.get("fallbackToEdge", True):
            # 高级云端 TTS 异常时自动回退免费微软神经语音，保证玩家绝不“哑巴”
            try:
                audio_bytes, mime_type = await _run_provider("edge")
                actual_provider = "edge"
                fallback_notice = f"云端 {requested_provider} 语音暂时不可用，已自动切换为内置神经语音演播"
            except Exception:
                raise RuntimeError(f"语音合成失败：{primary_err}") from primary_err
        else:
            raise RuntimeError(f"语音合成失败：{primary_err}") from primary_err

    saved_path = _save_cached_audio(cache_key, audio_bytes, mime_type)
    return {
        "cacheKey": cache_key,
        "audioUrl": f"/api/tts/audio/{saved_path.name}",
        "mimeType": mime_type,
        "durationEstimateSec": duration_est,
        "emotionCode": script.primary_emotion_code,
        "emotionLabel": script.primary_emotion_label,
        "spokenText": script.spoken_text,
        "dialogueCount": script.dialogue_count,
        "fallbackToFull": script.fallback_to_full,
        "provider": actual_provider,
        "configSource": cfg_source,
        "voicePresetId": preset.id,
        "voiceLabel": preset.label,
        "travelerVoicePresetId": traveler_preset.id,
        "travelerVoiceLabel": traveler_preset.label,
        "cached": False,
        "fallbackNotice": fallback_notice,
    }
