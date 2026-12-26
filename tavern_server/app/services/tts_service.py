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
from .admin_ops import record_system_error
from .llm_client import get_shared_http_client

TTS_CACHE_MAX_FILES = 240
TTS_CACHE_MAX_BYTES = 120 * 1024 * 1024  # 120MB 上限，自动按 LRU 淘汰最旧音频

VALID_TTS_PROVIDERS = ("edge", "gemini", "openai", "fish")
VALID_READ_MODES = ("dialogue_only", "full_story")

_TTS_HTTP_UA = (
    "Mozilla/5.0 (Windows NT 10.0; Win64; x64) "
    "AppleWebKit/537.36 (KHTML, like Gecko) "
    "Chrome/132.0.0.0 Safari/537.36 MoyuTavern/1.0"
)
_OPENAI_BUILTIN_VOICE_IDS = frozenset(
    {
        "alloy",
        "ash",
        "ballad",
        "coral",
        "echo",
        "fable",
        "nova",
        "onyx",
        "sage",
        "shimmer",
        "verse",
    }
)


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
    default_v = str(provider_cfg.get("defaultVoice") or "").strip()
    if provider == "gemini":
        return default_v or preset.gemini_voice or "Kore"
    if provider == "openai":
        return default_v or preset.openai_voice or "nova"
    if provider == "fish":
        return default_v
    if default_v and default_v.endswith("Neural"):
        return LEGACY_EDGE_VOICE_REMAP.get(default_v, default_v)
    return preset.edge_voice


# ───────────────────────── 多引擎音源库目录与上游拉取 ─────────────────────────

_OPENAI_VOICE_LIBRARY: List[Dict[str, Any]] = [
    {"voiceId": "nova", "name": "Nova · 清甜少女", "gender": "female", "badge": "甜美活泼", "description": "明亮清甜、自然有活力的女声，适合元气少女与日常剧情", "tags": ["少女", "甜美", "OpenAI"]},
    {"voiceId": "shimmer", "name": "Shimmer · 丝绒御姐", "gender": "female", "badge": "温柔优雅", "description": "柔和温润带丝绒质感的成熟女声，适合御姐与柔情独白", "tags": ["御姐", "温柔", "OpenAI"]},
    {"voiceId": "coral", "name": "Coral · 灵动娇俏", "gender": "female", "badge": "灵动反差", "description": "清晰明朗、情感起伏丰富的青年女声，适合傲娇与活泼角色", "tags": ["少女", "灵动", "OpenAI"]},
    {"voiceId": "sage", "name": "Sage · 清冷知性", "gender": "female", "badge": "冷艳克制", "description": "克制冷静、咬字清晰的知性女声，适合高冷学姐与冰山美人", "tags": ["清冷", "知性", "OpenAI"]},
    {"voiceId": "alloy", "name": "Alloy · 柔和治愈", "gender": "female", "badge": "柔声安抚", "description": "中性均衡、亲和安抚的轻柔声线，适合大姐姐与陪伴角色", "tags": ["治愈", "均衡", "OpenAI"]},
    {"voiceId": "ballad", "name": "Ballad · 抒情叙事", "gender": "female", "badge": "有声剧感", "description": "温柔抒情且极具讲故事氛围的细腻声线，适合长篇情感剧", "tags": ["抒情", "旁白", "OpenAI"]},
    {"voiceId": "echo", "name": "Echo · 清润公子", "gender": "male", "badge": "温雅青年", "description": "清润舒缓、文雅温和的青年男声，适合古风公子与温柔学长", "tags": ["青年", "温雅", "OpenAI"]},
    {"voiceId": "onyx", "name": "Onyx · 低沉公爵", "gender": "male", "badge": "磁性低音", "description": "低沉醇厚、自带贵族压迫与宠溺磁性的成熟男声", "tags": ["低沉", "公爵", "OpenAI"]},
    {"voiceId": "ash", "name": "Ash · 阳光少年", "gender": "male", "badge": "清爽澄澈", "description": "爽朗真诚、干净明快的少年青年男声，适合校园与热血旅伴", "tags": ["少年", "阳光", "OpenAI"]},
    {"voiceId": "fable", "name": "Fable · 戏谑反派", "gender": "male", "badge": "戏剧张力", "description": "带戏谑表现力与舞台剧张力的特色声线，适合腹黑与反派角色", "tags": ["腹黑", "戏剧", "OpenAI"]},
    {"voiceId": "verse", "name": "Verse · 沉稳朗诵", "gender": "male", "badge": "磁性旁白", "description": "自然平稳、吐字饱满的男声，适合沉浸式旁白与剧情解说", "tags": ["旁白", "沉稳", "OpenAI"]},
]

_COSYVOICE_PRESET_VOICES: List[Dict[str, Any]] = [
    {"shortId": "anna", "name": "Anna · 沉稳御姐", "gender": "female", "badge": "CosyVoice", "description": "硅基流动 CosyVoice2 官方沉稳知性中文女声，自然流畅", "tags": ["中文", "御姐", "CosyVoice"]},
    {"shortId": "bella", "name": "Bella · 元气少女", "gender": "female", "badge": "CosyVoice", "description": "硅基流动 CosyVoice2 官方灵动激情中文少女声线", "tags": ["中文", "少女", "CosyVoice"]},
    {"shortId": "claire", "name": "Claire · 温柔治愈", "gender": "female", "badge": "CosyVoice", "description": "硅基流动 CosyVoice2 官方温柔绵软中文大姐姐声线", "tags": ["中文", "温柔", "CosyVoice"]},
    {"shortId": "diana", "name": "Diana · 欢快甜妹", "gender": "female", "badge": "CosyVoice", "description": "硅基流动 CosyVoice2 官方欢快甜美中文女声，元气十足", "tags": ["中文", "甜美", "CosyVoice"]},
    {"shortId": "alex", "name": "Alex · 沉稳青年", "gender": "male", "badge": "CosyVoice", "description": "硅基流动 CosyVoice2 官方沉稳干净中文男声", "tags": ["中文", "青年", "CosyVoice"]},
    {"shortId": "benjamin", "name": "Benjamin · 低沉磁性", "gender": "male", "badge": "CosyVoice", "description": "硅基流动 CosyVoice2 官方低沉深邃中文公爵男声", "tags": ["中文", "低沉", "CosyVoice"]},
    {"shortId": "charles", "name": "Charles · 磁雅公子", "gender": "male", "badge": "CosyVoice", "description": "硅基流动 CosyVoice2 官方磁性清雅中文青年男声", "tags": ["中文", "温雅", "CosyVoice"]},
    {"shortId": "david", "name": "David · 阳光少年", "gender": "male", "badge": "CosyVoice", "description": "硅基流动 CosyVoice2 官方欢快爽朗中文少年男声", "tags": ["中文", "少年", "CosyVoice"]},
]

_GEMINI_VOICE_LIBRARY: List[Dict[str, Any]] = [
    {"voiceId": "Aoede", "name": "Aoede · 清亮乐音少女", "gender": "female", "badge": "明澈动听", "description": "Gemini 热门首选女声，音色明快自然且情感细腻", "tags": ["少女", "推荐", "Gemini"]},
    {"voiceId": "Zephyr", "name": "Zephyr · 元气微风少女", "gender": "female", "badge": "元气甜美", "description": "轻快充满活力的少女声线，笑意与尾音极有感染力", "tags": ["元气", "少女", "Gemini"]},
    {"voiceId": "Kore", "name": "Kore · 魅惑坚定御姐", "gender": "female", "badge": "御姐质感", "description": "从容有气场的成熟女声，适合女王、老板娘与神秘角色", "tags": ["御姐", "魅惑", "Gemini"]},
    {"voiceId": "Leda", "name": "Leda · 娇俏傲娇学妹", "gender": "female", "badge": "青春灵动", "description": "青春清脆、带娇嗔反差感的动漫少女声线", "tags": ["傲娇", "青春", "Gemini"]},
    {"voiceId": "Vindemiatrix", "name": "Vindemiatrix · 清冷白月光", "gender": "female", "badge": "清冽优雅", "description": "温柔而克制的清冷女声，高贵优雅富有距离美", "tags": ["清冷", "优雅", "Gemini"]},
    {"voiceId": "Achernar", "name": "Achernar · 温柔治愈姐姐", "gender": "female", "badge": "柔声安抚", "description": "软糯柔和的大姐姐声线，安抚力与陪伴感极强", "tags": ["治愈", "温柔", "Gemini"]},
    {"voiceId": "Despina", "name": "Despina · 幽夜空灵魔女", "gender": "female", "badge": "神秘气声", "description": "顺滑带气声张力的神秘空灵声线，适合奇幻与秘境角色", "tags": ["神秘", "气声", "Gemini"]},
    {"voiceId": "Callirrhoe", "name": "Callirrhoe · 随和温婉女声", "gender": "female", "badge": "自然亲切", "description": "轻松随和、仿佛邻家伙伴般自然舒适的青年女声", "tags": ["自然", "温婉", "Gemini"]},
    {"voiceId": "Autonoe", "name": "Autonoe · 明媚阳光女声", "gender": "female", "badge": "明亮开朗", "description": "清亮阳光、正能量满满的活力女声", "tags": ["阳光", "活力", "Gemini"]},
    {"voiceId": "Laomedeia", "name": "Laomedeia · 俏皮活泼女声", "gender": "female", "badge": "俏皮轻快", "description": "语调上扬俏皮，适合古灵精怪与轻喜剧角色", "tags": ["俏皮", "轻快", "Gemini"]},
    {"voiceId": "Erinome", "name": "Erinome · 清澈叙事女声", "gender": "female", "badge": "吐字清晰", "description": "字正腔圆、清澈稳定的女声，适合长文朗读与旁白", "tags": ["清晰", "旁白", "Gemini"]},
    {"voiceId": "Sulafat", "name": "Sulafat · 暖心温柔大姐", "gender": "female", "badge": "温暖厚实", "description": "温暖松弛、极具包容感的成熟温柔女声", "tags": ["温暖", "治愈", "Gemini"]},
    {"voiceId": "Puck", "name": "Puck · 阳光爽朗少年", "gender": "male", "badge": "明快少年", "description": "充满少年气与笑意的活力男声，适合校园学长与冒险旅伴", "tags": ["少年", "阳光", "Gemini"]},
    {"voiceId": "Charon", "name": "Charon · 低沉禁欲公爵", "gender": "male", "badge": "磁性低沉", "description": "低沉稳重、极具贵族磁性的成熟男声", "tags": ["低沉", "公爵", "Gemini"]},
    {"voiceId": "Algieba", "name": "Algieba · 清润古风公子", "gender": "male", "badge": "温润清雅", "description": "顺滑温雅、带书卷清润感与温柔气韵的青年男声", "tags": ["公子", "温雅", "Gemini"]},
    {"voiceId": "Fenrir", "name": "Fenrir · 腹黑戏谑男声", "gender": "male", "badge": "张力十足", "description": "富有激情与戏谑锋芒的男声，适合反派与危险迷人角色", "tags": ["腹黑", "张力", "Gemini"]},
    {"voiceId": "Orus", "name": "Orus · 沉稳果断青年", "gender": "male", "badge": "冷静可靠", "description": "坚定干练、充满安全感的骑士/教官风男声", "tags": ["沉稳", "可靠", "Gemini"]},
    {"voiceId": "Enceladus", "name": "Enceladus · 气声低语男声", "gender": "male", "badge": "轻柔气声", "description": "贴耳气声感强的温柔低语男声，沉浸陪伴体验极佳", "tags": ["气声", "耳语", "Gemini"]},
    {"voiceId": "Iapetus", "name": "Iapetus · 清朗播音男声", "gender": "male", "badge": "清朗标准", "description": "干净通透、吐字清晰的青年男声，适合旁白与正剧", "tags": ["清朗", "旁白", "Gemini"]},
    {"voiceId": "Umbriel", "name": "Umbriel · 慵懒随性男声", "gender": "male", "badge": "慵懒松弛", "description": "漫不经心又柔和松弛的慵懒青年男声", "tags": ["慵懒", "随性", "Gemini"]},
]

_EDGE_VOICE_LIBRARY: List[Dict[str, Any]] = [
    {"voiceId": "zh-CN-XiaoyiNeural", "name": "晓伊 · 元气樱音少女", "gender": "female", "badge": "免费神经语音", "description": "清甜活泼的普通话少女声线，演绎二次元萌系角色自然讨喜", "tags": ["中文", "少女", "免费"]},
    {"voiceId": "zh-CN-XiaoxiaoNeural", "name": "晓晓 · 温润自然女声", "gender": "female", "badge": "免费神经语音", "description": "微软经典高表现力中文女声，适配御姐、温柔与长文朗读", "tags": ["中文", "通用", "免费"]},
    {"voiceId": "zh-TW-HsiaoChenNeural", "name": "晓臻 · 娇俏软萌女声", "gender": "female", "badge": "湾湾甜声", "description": "软糯灵动带点娇嗔尾音的台湾腔少女声线，傲娇反差感强", "tags": ["台湾腔", "娇俏", "免费"]},
    {"voiceId": "zh-TW-HsiaoYuNeural", "name": "晓雨 · 清冷雅致女声", "gender": "female", "badge": "清冽优雅", "description": "语调克制淡雅、吐字轻柔的清冷白月光女声", "tags": ["台湾腔", "清冷", "免费"]},
    {"voiceId": "zh-HK-HiuGaaiNeural", "name": "晓佳 · 清脆粤语女声", "gender": "female", "badge": "粤语声线", "description": "清脆明快的港风粤语女声", "tags": ["粤语", "清脆", "免费"]},
    {"voiceId": "zh-HK-HiuMaanNeural", "name": "晓曼 · 温婉粤语女声", "gender": "female", "badge": "粤语声线", "description": "温柔知性的港风粤语女声", "tags": ["粤语", "温柔", "免费"]},
    {"voiceId": "zh-CN-liaoning-XiaobeiNeural", "name": "晓北 · 东北爽朗女声", "gender": "female", "badge": "特色方言", "description": "接地气、幽默爽朗的东北口音中文女声", "tags": ["东北话", "趣味", "免费"]},
    {"voiceId": "zh-CN-shaanxi-XiaoniNeural", "name": "晓妮 · 陕北清脆女声", "gender": "female", "badge": "特色方言", "description": "清亮独特的陕西特色风味中文女声", "tags": ["陕西话", "趣味", "免费"]},
    {"voiceId": "en-US-AvaMultilingualNeural", "name": "Ava · 温柔多语大姐姐", "gender": "female", "badge": "中英多语", "description": "流利自然的跨语种温柔大姐姐声线，中英文混读极顺滑", "tags": ["多语", "温柔", "免费"]},
    {"voiceId": "en-US-EmmaMultilingualNeural", "name": "Emma · 空灵轻柔女声", "gender": "female", "badge": "中英多语", "description": "轻柔空灵的多语女声，适合奇幻秘境与轻声低语", "tags": ["多语", "空灵", "免费"]},
    {"voiceId": "zh-CN-YunxiNeural", "name": "云希 · 清润古风公子", "gender": "male", "badge": "免费神经语音", "description": "人气超高的温润清朗青年男声，古风公子与温柔男主首选", "tags": ["中文", "公子", "免费"]},
    {"voiceId": "zh-CN-YunjianNeural", "name": "云健 · 低沉磁性公爵", "gender": "male", "badge": "免费神经语音", "description": "低沉浑厚、磁性十足的成熟男声，霸总/公爵/旁白极佳", "tags": ["中文", "低沉", "免费"]},
    {"voiceId": "zh-CN-YunyangNeural", "name": "云扬 · 阳光清朗青年", "gender": "male", "badge": "免费神经语音", "description": "干净大气、吐字标准的阳光播音男声", "tags": ["中文", "阳光", "免费"]},
    {"voiceId": "zh-CN-YunxiaNeural", "name": "云夏 · 俏皮灵动少年", "gender": "male", "badge": "免费神经语音", "description": "清脆灵动、带点顽皮少年感的轻快男声", "tags": ["中文", "少年", "免费"]},
    {"voiceId": "zh-TW-YunJheNeural", "name": "云哲 · 温柔湾湾男声", "gender": "male", "badge": "湾湾暖男", "description": "语气温柔体贴的台湾腔青年男声", "tags": ["台湾腔", "温柔", "免费"]},
    {"voiceId": "zh-HK-WanLungNeural", "name": "云龙 · 磁性粤语男声", "gender": "male", "badge": "粤语声线", "description": "沉稳磁性的港风粤语男声", "tags": ["粤语", "磁性", "免费"]},
]


def _is_siliconflow_or_cosyvoice(base_url: str, model: str) -> bool:
    b = (base_url or "").lower()
    m = (model or "").lower()
    return (
        "siliconflow" in b
        or "cosyvoice" in m
        or "indextts" in m
        or "moss-ttsd" in m
        or "fish-speech" in m
    )


def list_builtin_voice_library(
    provider: str,
    *,
    model: str = "",
    base_url: str = "",
) -> List[Dict[str, Any]]:
    """返回指定 TTS 渠道与模型族对应的官方/预置音源库清单（零延迟开箱可用）。"""
    p = (provider or "edge").strip().lower()
    m = (model or "").strip()
    out: List[Dict[str, Any]] = []

    if p == "gemini":
        for item in _GEMINI_VOICE_LIBRARY:
            out.append({**item, "provider": "gemini", "source": "builtin", "modelHint": m or "gemini-3.8-flash-tts"})
        return out

    if p == "edge":
        for item in _EDGE_VOICE_LIBRARY:
            out.append({**item, "provider": "edge", "source": "builtin", "modelHint": "edge-neural"})
        return out

    if p == "openai":
        if _is_siliconflow_or_cosyvoice(base_url, m):
            prefix_model = m if ("cosyvoice" in m.lower() or "indextts" in m.lower() or "moss" in m.lower()) else "FunAudioLLM/CosyVoice2-0.5B"
            for item in _COSYVOICE_PRESET_VOICES:
                out.append(
                    {
                        "voiceId": f"{prefix_model}:{item['shortId']}",
                        "name": item["name"],
                        "gender": item["gender"],
                        "badge": item["badge"],
                        "description": item["description"],
                        "tags": list(item["tags"]),
                        "provider": "openai",
                        "source": "builtin",
                        "modelHint": prefix_model,
                    }
                )
        for item in _OPENAI_VOICE_LIBRARY:
            out.append({**item, "provider": "openai", "source": "builtin", "modelHint": m or "gpt-4o-mini-tts"})
        return out

    # Fish Audio 的音色来自上游社区与个人声音模型库（实时查询 + 个人收藏）
    return out


def _infer_voice_gender(name: str, desc: str = "", tags: Optional[List[str]] = None) -> str:
    blob = " ".join([name or "", desc or "", " ".join(tags or [])]).lower()
    if any(k in blob for k in ("男", "公子", "少年", "大叔", "公爵", "male", "boy", "man", "baritone", "bass")):
        if not any(k in blob for k in ("女", "少女", "御姐", "萝莉", "female", "girl", "woman")):
            return "male"
    if any(k in blob for k in ("女", "少女", "御姐", "萝莉", "甜妹", "姐姐", "萌妹", "female", "girl", "woman")):
        return "female"
    return "all"


async def fetch_upstream_voice_library(
    provider: str,
    *,
    base_url: str = "",
    api_key: str = "",
    model: str = "",
    search: str = "",
    only_mine: bool = False,
) -> Tuple[List[Dict[str, Any]], str]:
    """实时拉取上游 TTS 音源库（支持 Fish Audio 社区/个人模型、硅基流动复刻音色与标准 /audio/voices 接口）。"""
    p = (provider or "edge").strip().lower()
    clean_base = (base_url or "").strip().rstrip("/")
    clean_key = (api_key or "").strip()
    clean_search = (search or "").strip()

    if p in ("edge", "gemini"):
        return [], ""

    client = get_shared_http_client()
    timeout = httpx.Timeout(connect=5.0, read=10.0, write=8.0, pool=5.0)
    headers: Dict[str, str] = {
        "Accept": "application/json",
        "User-Agent": _TTS_HTTP_UA,
    }
    if clean_key:
        headers["Authorization"] = f"Bearer {clean_key}"
        if "breeze" in clean_base.lower() or "breeze" in (model or "").lower() or "elevenlabs" in clean_base.lower():
            headers["xi-api-key"] = clean_key

    # 1. Fish Audio 实时拉取个人声音模型 & 热门社区音源库
    if p == "fish":
        fish_base = clean_base or "https://api.fish.audio"
        if fish_base.endswith("/v1/tts"):
            fish_base = fish_base[:-7]
        elif fish_base.endswith("/tts"):
            fish_base = fish_base[:-4]
        if not clean_key:
            return [], "填写 Fish Audio API Key 后，可直接在此搜索并一键选取官方社区及个人声优音源库。"

        voices: List[Dict[str, Any]] = []
        seen_ids: set[str] = set()

        async def _query_fish(params: Dict[str, Any], source_tag: str, default_badge: str) -> None:
            resp = await client.get(
                f"{fish_base}/model",
                headers=headers,
                params=params,
                timeout=timeout,
            )
            if resp.status_code >= 400:
                raise RuntimeError(f"Fish Audio 音源库返回 {resp.status_code}")
            payload = resp.json()
            items = payload.get("items") if isinstance(payload, dict) else (payload if isinstance(payload, list) else [])
            for raw in items:
                if not isinstance(raw, dict):
                    continue
                vid = str(raw.get("_id") or raw.get("id") or "").strip()
                if not vid or vid in seen_ids:
                    continue
                seen_ids.add(vid)
                title = str(raw.get("title") or raw.get("name") or vid).strip()[:80]
                desc = str(raw.get("description") or "").strip()[:160]
                raw_tags = raw.get("tags") if isinstance(raw.get("tags"), list) else []
                tag_list = [str(t).strip()[:20] for t in raw_tags if str(t or "").strip()][:4]
                author_obj = raw.get("author")
                author_name = str(author_obj.get("nickname") or author_obj.get("name") or "").strip() if isinstance(author_obj, dict) else ""
                if not desc and author_name:
                    desc = f"作者：{author_name}"
                voices.append(
                    {
                        "voiceId": vid,
                        "name": title,
                        "gender": _infer_voice_gender(title, desc, tag_list),
                        "badge": default_badge,
                        "description": desc or "Fish Audio 社区声优音色",
                        "tags": tag_list or ["Fish Audio"],
                        "provider": "fish",
                        "source": source_tag,
                        "modelHint": model or "speech-1.6",
                    }
                )

        try:
            mine_params: Dict[str, Any] = {"self": "true", "page_size": 20, "type": "tts"}
            if clean_search:
                mine_params["title"] = clean_search
            await _query_fish(mine_params, "upstream_mine", "我的 Fish 音色")
        except Exception:
            pass

        if not only_mine:
            try:
                pub_params: Dict[str, Any] = {
                    "page_size": 24,
                    "sort_by": "task_count",
                    "type": "tts",
                }
                if clean_search:
                    pub_params["title"] = clean_search
                else:
                    pub_params["language"] = "zh"
                await _query_fish(pub_params, "upstream_community", "Fish 热门声优")
            except Exception as exc:
                if not voices:
                    return [], f"暂时无法连上 Fish Audio 音源库（{exc}），您可直接粘贴 Reference ID 或从「我的收藏」选取。"
        if voices:
            return voices, f"已从 Fish Audio 拉取 {len(voices)} 条可用音色，点击即可一键选用或试听。"
        return [], "未搜到匹配的 Fish Audio 音色，可换个关键词重试，或在底部手动收藏 Reference ID。"

    # 2. OpenAI 兼容网关（硅基流动复刻音色 / 自建 TTS 网关 /audio/voices）
    if p == "openai" and clean_base:
        voices_out: List[Dict[str, Any]] = []
        seen: set[str] = set()
        probe_urls: List[Tuple[str, str, str]] = []
        if "siliconflow" in clean_base.lower():
            base_v1 = clean_base[:-13] if clean_base.endswith("/audio/speech") else clean_base
            probe_urls.append((f"{base_v1}/audio/voice/list", "upstream_mine", "我的复刻音色"))
        else:
            base_v1 = clean_base[:-13] if clean_base.endswith("/audio/speech") else clean_base
            probe_urls.append((f"{base_v1}/audio/voices", "upstream", "网关音源"))
            probe_urls.append((f"{base_v1}/voices", "upstream", "网关音源"))

        for url, src_tag, badge in probe_urls:
            if not clean_key and "siliconflow" in clean_base.lower():
                continue
            try:
                resp = await client.get(url, headers=headers, timeout=timeout)
                if resp.status_code >= 400:
                    continue
                data = resp.json()
                raw_list: List[Any] = []
                if isinstance(data, list):
                    raw_list = data
                elif isinstance(data, dict):
                    for key in ("results", "voices", "data", "items"):
                        if isinstance(data.get(key), list):
                            raw_list = data[key]
                            break
                for item in raw_list:
                    if isinstance(item, str) and item.strip():
                        vid = item.strip()
                        if vid in seen:
                            continue
                        seen.add(vid)
                        voices_out.append(
                            {
                                "voiceId": vid,
                                "name": vid,
                                "gender": _infer_voice_gender(vid),
                                "badge": badge,
                                "description": "上游接口实时返回的可用音色",
                                "tags": ["上游音色"],
                                "provider": "openai",
                                "source": src_tag,
                                "modelHint": model or "",
                            }
                        )
                    elif isinstance(item, dict):
                        vid = str(item.get("uri") or item.get("voice_id") or item.get("id") or item.get("name") or "").strip()
                        if not vid or vid in seen:
                            continue
                        seen.add(vid)
                        vname = str(item.get("customName") or item.get("displayName") or item.get("name") or vid).strip()[:80]
                        vdesc = str(item.get("description") or item.get("text") or "").strip()[:140]
                        vmodel = str(item.get("model") or model or "").strip()
                        voices_out.append(
                            {
                                "voiceId": vid,
                                "name": vname,
                                "gender": str(item.get("gender") or "").strip().lower() or _infer_voice_gender(vname, vdesc),
                                "badge": badge,
                                "description": vdesc or (f"模型：{vmodel}" if vmodel else "上游接口实时返回的可用音色"),
                                "tags": [t for t in [vmodel.split("/")[-1][:18] if vmodel else "", badge] if t],
                                "provider": "openai",
                                "source": src_tag,
                                "modelHint": vmodel,
                            }
                        )
                if voices_out:
                    return voices_out[:80], f"已实时同步 {len(voices_out)} 条上游音源库音色，并合并官方预置音色供快捷选取。"
            except Exception:
                continue

    return [], ""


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


def _is_breeze_like_tts(base_url: str, model: str, voice_id: str) -> bool:
    b = (base_url or "").lower()
    m = (model or "").lower()
    v = (voice_id or "").lower()
    return (
        "breeze" in b
        or "breeze" in m
        or v.startswith("voc_")
    )


def _is_openai_instruction_model(model: str) -> bool:
    m = (model or "").lower()
    return (
        "gpt-4o-mini-tts" in m
        or "4o-mini-tts" in m
        or "gpt-audio" in m
    )


def _extract_audio_from_json_response(payload: Any) -> Optional[Tuple[bytes, str]]:
    """兼容部分第三方中转将音频以 JSON Base64 / Hex 包装返回的情况。"""
    if not isinstance(payload, dict):
        return None
    candidates: List[str] = []
    for k in ("audio", "audio_base64", "audioBase64", "audio_content", "audioContent", "data"):
        val = payload.get(k)
        if isinstance(val, str) and len(val.strip()) > 128:
            candidates.append(val.strip())
        elif isinstance(val, dict):
            for nk in ("audio", "audio_base64", "audioBase64", "audio_content", "content"):
                nv = val.get(nk)
                if isinstance(nv, str) and len(nv.strip()) > 128:
                    candidates.append(nv.strip())
    for raw in candidates:
        s = raw
        if s.startswith("data:") and "," in s:
            header, s = s.split(",", 1)
            mime = header[5:].split(";")[0].strip() or "audio/mpeg"
            try:
                decoded = base64.b64decode(s)
                if len(decoded) >= 128:
                    return decoded, mime
            except Exception:
                pass
            continue
        if len(s) % 2 == 0 and all(c in "0123456789abcdefABCDEF" for c in s[:64]):
            try:
                decoded = bytes.fromhex(s)
                if len(decoded) >= 128:
                    mime = "audio/wav" if decoded[:4] == b"RIFF" else "audio/mpeg"
                    return decoded, mime
            except Exception:
                pass
        try:
            decoded = base64.b64decode(s, validate=False)
            if len(decoded) >= 128:
                mime = "audio/wav" if decoded[:4] == b"RIFF" else "audio/mpeg"
                return decoded, mime
        except Exception:
            continue
    return None


def _is_valid_audio_http_response(resp: httpx.Response) -> Optional[Tuple[bytes, str]]:
    if resp.status_code >= 400:
        return None
    content_type = (resp.headers.get("content-type") or "audio/mpeg").split(";")[0].strip()
    ct_lower = content_type.lower()
    if "json" in ct_lower:
        try:
            extracted = _extract_audio_from_json_response(resp.json())
            if extracted is not None:
                return extracted
        except Exception:
            pass
        return None
    if "text/html" in ct_lower or "text/plain" in ct_lower:
        return None
    if len(resp.content) < 128:
        return None
    if not ct_lower.startswith("audio/") and ct_lower != "application/octet-stream":
        head = resp.content[:12]
        if head.startswith(b"RIFF"):
            return resp.content, "audio/wav"
        if head.startswith(b"ID3") or (len(head) >= 2 and head[0] == 0xFF and (head[1] & 0xE0) == 0xE0):
            return resp.content, "audio/mpeg"
        return None
    mime = "audio/wav" if ("wav" in ct_lower or resp.content[:4] == b"RIFF") else (content_type or "audio/mpeg")
    return resp.content, mime


async def _synthesize_openai_compatible_tts(
    script: SpeechScript,
    preset: VoicePreset,
    voice_cfg: Dict[str, Any],
    provider_cfg: Dict[str, Any],
) -> Tuple[bytes, str]:
    """调用 OpenAI / Breeze TTS / 硅基流动 CosyVoice2 / MiniMax / 中转站 `/v1/audio/speech` 接口。"""
    base = (provider_cfg.get("baseUrl") or "https://api.openai.com/v1").rstrip("/")
    model = (provider_cfg.get("model") or "gpt-4o-mini-tts").strip()
    api_key = (provider_cfg.get("apiKey") or "").strip()
    voice_id = _resolve_voice_id_for_provider("openai", preset, voice_cfg, provider_cfg)
    speed = float(voice_cfg.get("speed") or 1.0)
    acting_style = str(voice_cfg.get("actingStyle") or "").strip()
    breeze_like = _is_breeze_like_tts(base, model, voice_id)

    headers: Dict[str, str] = {
        "Authorization": f"Bearer {api_key}",
        "Content-Type": "application/json",
        "User-Agent": _TTS_HTTP_UA,
    }
    if breeze_like and api_key:
        headers["xi-api-key"] = api_key

    client = get_shared_http_client()
    timeout = httpx.Timeout(connect=12.0, read=60.0, write=15.0, pool=10.0)

    parsed_base = urlsplit(base)
    base_path = (parsed_base.path or "").rstrip("/")
    has_version_seg = any(
        seg.lower().startswith("v") and len(seg) >= 2 and seg[1].isdigit()
        for seg in base_path.split("/")
        if seg
    )
    v1_base = base[:-13] if base.endswith("/audio/speech") else (base if has_version_seg else f"{base}/v1")

    async def _try_breeze_native_endpoint() -> Tuple[Optional[Tuple[bytes, str]], str]:
        if not voice_id:
            return None, ""
        clean_model = model
        if clean_model.startswith("[") and "]" in clean_model:
            clean_model = clean_model.split("]", 1)[1].strip() or model
        native_url = f"{v1_base}/text-to-speech/{voice_id}?output_format=mp3"
        native_body: Dict[str, Any] = {
            "text": script.spoken_text,
            "model_id": clean_model or "breeze-tts-2",
        }
        if acting_style:
            native_body["instruction"] = acting_style
        native_resp = await client.post(
            native_url,
            headers=headers,
            json=native_body,
            timeout=timeout,
        )
        ok_audio = _is_valid_audio_http_response(native_resp)
        if ok_audio is not None:
            return ok_audio, ""
        return None, f"Breeze 原生端点返回 {native_resp.status_code}: {native_resp.text[:180]}"

    # 直连 BreezeBlue 官方云端 (`api.breeze.blue`) 优先走原生 /v1/text-to-speech/{voice_id}
    if "api.breeze.blue" in (parsed_base.hostname or "").lower() and not base.endswith("/audio/speech"):
        ok_native, err_native = await _try_breeze_native_endpoint()
        if ok_native is not None:
            return ok_native
        if err_native:
            raise RuntimeError(err_native)

    # 构造 /audio/speech 候选地址（兼容未填 /v1 后缀的第三方中转）
    speech_endpoints: List[str] = []
    if base.endswith("/audio/speech"):
        speech_endpoints.append(base)
    else:
        speech_endpoints.append(f"{base}/audio/speech")
        if not has_version_seg:
            speech_endpoints.append(f"{base}/v1/audio/speech")

    # 构造渐进兼容请求体：
    # 1) Breeze 类模型/voc_ 音色同时携带 voice 与 voice_id，避免中转/适配器只认 voice_id 而回落到默认旁白声；
    # 2) 仅对明确支持 instructions 的 OpenAI 情感模型（或用户手写了表演指令）发送 instructions，防止中转因未知字段报 400/500；
    # 3) 若首选体返回 400/422/500，依次自动降级为标准精简 OpenAI 体与 Breeze 原生体。
    primary_payload: Dict[str, Any] = {
        "model": model,
        "input": script.spoken_text,
        "voice": voice_id,
        "response_format": "mp3",
    }
    if abs(speed - 1.0) >= 0.01 or not breeze_like:
        primary_payload["speed"] = speed
    if breeze_like and voice_id:
        primary_payload["voice_id"] = voice_id
        if acting_style:
            primary_payload["instruction"] = acting_style
    elif _is_openai_instruction_model(model) or acting_style:
        if script.openai_instructions:
            primary_payload["instructions"] = script.openai_instructions

    minimal_openai_payload: Dict[str, Any] = {
        "model": model,
        "input": script.spoken_text,
        "voice": voice_id,
        "response_format": "mp3",
    }
    payload_candidates: List[Dict[str, Any]] = [primary_payload]
    if minimal_openai_payload != primary_payload:
        payload_candidates.append(minimal_openai_payload)
    if breeze_like and voice_id:
        payload_candidates.append(
            {
                "model": model,
                "text": script.spoken_text,
                "voice_id": voice_id,
                "voice": voice_id,
                "response_format": "mp3",
            }
        )

    last_err_detail = ""
    saw_not_found = False

    for endpoint in speech_endpoints:
        endpoint_404 = False
        for idx_p, body in enumerate(payload_candidates):
            resp = await client.post(
                endpoint,
                headers=headers,
                json=body,
                timeout=timeout,
            )
            ok_audio = _is_valid_audio_http_response(resp)
            if ok_audio is not None:
                return ok_audio

            ct_raw = (resp.headers.get("content-type") or "").lower()
            if resp.status_code in (404, 405):
                saw_not_found = True
                endpoint_404 = True
                last_err_detail = f"OpenAI 兼容 TTS 返回 {resp.status_code}: {resp.text[:180]}"
                break

            if resp.status_code < 400:
                last_err_detail = (
                    f"TTS 上游返回了非音频内容 ({ct_raw or 'unknown'}): {resp.text[:180]}"
                    if ("json" in ct_raw or "text/" in ct_raw)
                    else "TTS 上游返回的音频数据过短"
                )
                break

            last_err_detail = f"OpenAI 兼容 TTS 返回 {resp.status_code}: {resp.text[:220]}"
            if resp.status_code in (401, 402, 403, 429):
                raise RuntimeError(last_err_detail)
            if resp.status_code not in (400, 422, 500) or idx_p == len(payload_candidates) - 1:
                break
        if not endpoint_404:
            break

    if saw_not_found and breeze_like and voice_id:
        ok_native, err_native = await _try_breeze_native_endpoint()
        if ok_native is not None:
            return ok_native
        if err_native:
            last_err_detail = f"{last_err_detail} | {err_native}"

    raise RuntimeError(last_err_detail or "OpenAI 兼容 TTS 调用失败")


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
        "User-Agent": _TTS_HTTP_UA,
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
    resolved_voice_id = _resolve_voice_id_for_provider(
        requested_provider, preset, norm_voice, provider_cfg
    )

    cache_key = _build_cache_key(
        {
            "v": 5,
            "provider": requested_provider,
            "baseUrl": provider_cfg.get("baseUrl", ""),
            "model": provider_cfg.get("model", ""),
            "voicePresetId": preset.id,
            "resolvedVoiceId": resolved_voice_id,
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
            "requestedProvider": requested_provider,
            "model": provider_cfg.get("model", ""),
            "resolvedVoiceId": resolved_voice_id,
            "usedFallback": False,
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
    used_fallback = False
    has_external_custom_voice = bool(
        norm_voice["customVoiceId"]
        and (
            requested_provider == "fish"
            or (
                requested_provider == "openai"
                and norm_voice["customVoiceId"].lower() not in _OPENAI_BUILTIN_VOICE_IDS
            )
        )
    )
    traveler_voice_cfg = {
        **norm_voice,
        "voicePresetId": traveler_preset.id,
        # 若当前角色使用了外部专有音色（如 Breeze voc_... / 复刻 URI / Fish ID），
        # 旅人段切勿硬传 OpenAI 内置名（如 ash）导致整个外部请求报错回退到 Edge-TTS。
        "customVoiceId": norm_voice["customVoiceId"] if has_external_custom_voice else "",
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
                try:
                    chunks.append(await _run_single(p, sub_script, traveler_preset, traveler_voice_cfg))
                except Exception:
                    if p != "edge" and norm_voice["customVoiceId"]:
                        chunks.append(await _run_single(p, sub_script, preset, norm_voice))
                    else:
                        raise
            else:
                chunks.append(await _run_single(p, sub_script, preset, norm_voice))
        return _concat_audio_segments(chunks)

    try:
        audio_bytes, mime_type = await _run_provider(requested_provider)
    except Exception as primary_err:
        err_compact = " ".join(str(primary_err or "").split())[:140]
        try:
            record_system_error(
                message=f"[TTS:{requested_provider}] model={provider_cfg.get('model', '')} voice={resolved_voice_id} err={err_compact}",
                source="tts",
                model_name=str(provider_cfg.get("model") or requested_provider),
            )
        except Exception:
            pass
        if requested_provider != "edge" and provider_cfg.get("fallbackToEdge", True):
            # 高级云端 TTS 异常时临时回退微软神经语音，但不污染主引擎缓存，并明确透传真实原因
            try:
                audio_bytes, mime_type = await _run_provider("edge")
                actual_provider = "edge"
                used_fallback = True
                model_disp = (provider_cfg.get("model") or requested_provider).strip()
                voice_disp = resolved_voice_id or preset.label
                fallback_notice = (
                    f"外部配音（{model_disp} / 音色 {voice_disp}）调用失败"
                    f"（{err_compact or '上游未返回有效音频'}），已临时回退为系统默认微软语音"
                )
            except Exception:
                raise RuntimeError(f"语音合成失败：{primary_err}") from primary_err
        else:
            raise RuntimeError(f"语音合成失败：{primary_err}") from primary_err

    # 关键防污染：降级回退生成的微软语音绝不写入主云端引擎 cache_key，防止永久锁死在系统默认音色
    storage_key = (
        hashlib.sha256(f"{cache_key}:edge_fallback".encode("utf-8")).hexdigest()[:32]
        if used_fallback
        else cache_key
    )
    saved_path = _save_cached_audio(storage_key, audio_bytes, mime_type)
    return {
        "cacheKey": storage_key,
        "audioUrl": f"/api/tts/audio/{saved_path.name}",
        "mimeType": mime_type,
        "durationEstimateSec": duration_est,
        "emotionCode": script.primary_emotion_code,
        "emotionLabel": script.primary_emotion_label,
        "spokenText": script.spoken_text,
        "dialogueCount": script.dialogue_count,
        "fallbackToFull": script.fallback_to_full,
        "provider": actual_provider,
        "requestedProvider": requested_provider,
        "model": provider_cfg.get("model", ""),
        "resolvedVoiceId": resolved_voice_id,
        "usedFallback": used_fallback,
        "configSource": cfg_source,
        "voicePresetId": preset.id,
        "voiceLabel": preset.label,
        "travelerVoicePresetId": traveler_preset.id,
        "travelerVoiceLabel": traveler_preset.label,
        "cached": False,
        "fallbackNotice": fallback_notice,
    }
