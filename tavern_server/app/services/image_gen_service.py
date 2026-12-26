"""墨屿酒馆 · 两段式剧情插画生图引擎（Image Prompt Writer + Multi-Protocol Image Renderer）。

支持：
1. 写词阶段（Stage 1）：
   - 独立画师写词模型（复用当前对话模型，或绑定专用便宜写词小模型）
   - 两种提示词范式：自然语言描述（适配 Flux / GPT-Image / Gemini / DALL-E）或 Danbooru 英文标签流（适配 SD WebUI / NovelAI）
   - 融合「角色外貌锚点词 + 近期剧情 + 状态栏时间/地点/心境 + 全局画风前缀/负面词」
2. 渲染阶段（Stage 2）：
   - OpenAI Images 兼容协议（/v1/images/generations，兼容 Flux / gpt-image-1 / DALL-E 3 / 硅基流动 / CogView）
   - 多模态聊天返图协议（/v1/chat/completions，兼容 Gemini / Nano Banana 等返图模型）
   - Stable Diffusion WebUI 协议（/sdapi/v1/txt2img，兼容 A1111 / Forge / ReForge）
3. 产物持久化：
   - 统一落盘到服务端 uploads 目录（cg_*.png/jpg/webp），防止上游临时图床过期裂图。
"""
from __future__ import annotations

import asyncio
import base64
import io
import ipaddress
import json
from pathlib import Path
import re
from typing import Any, Dict, List, Optional, Tuple
from urllib.parse import unquote, urlparse, urlsplit

import httpx
from fastapi import HTTPException
from sqlalchemy.orm import Session

from ..core.config import get_settings
from ..models.entities import Character, OfficialModel, User
from .llm_client import resolve_llm_credentials
from .upstream_models import query_upstream_models

_TRANSIENT_UPSTREAM_STATUSES = frozenset({429, 502, 503, 504, 520, 521, 522, 523, 524})
_PROTOCOL_FALLBACK_STATUSES = frozenset({0, 400, 404, 405, 422, 500, 501, 502, 503, 504, 520, 522, 524})
_RETRY_DELAY_SECONDS = 1.2

_DEFAULT_HTTP_HEADERS: Dict[str, str] = {
    "Accept": "application/json, text/plain;q=0.8",
    # 避免 python-httpx 默认 UA 被 Cloudflare / 第三方中转站 WAF 误拦截返回 403/502
    "User-Agent": (
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) "
        "AppleWebKit/537.36 (KHTML, like Gecko) "
        "Chrome/132.0.0.0 Safari/537.36 MoyuTavern/1.0"
    ),
}

_LOCAL_HOST_PREFIXES = ("localhost", "127.", "0.0.0.0", "[::1]")
_IMAGE_MODEL_HINT_KEYWORDS = (
    "flux",
    "image",
    "dall-e",
    "dalle",
    "imagen",
    "nano-banana",
    "banana",
    "sdxl",
    "sd3",
    "stable-diffusion",
    "midjourney",
    "mj-",
    "cogview",
    "kolors",
    "recraft",
    "ideogram",
    "seedream",
    "jimeng",
    "kling",
    "wanx",
    "qwen-image",
    "gpt-image",
    "sora_image",
    "sora-image",
    "grok-2-image",
    "playground",
    "kandinsky",
    "hidream",
    "step-1x",
    "auraflow",
    "illustrious",
    "pony",
    "animagine",
)
_CHAT_IMAGE_MODEL_KEYWORDS = (
    "gemini",
    "nano-banana",
    "banana",
    "gpt-4o-image",
    "gpt-4o-all",
    "sora_image",
    "sora-image",
)
_PROVIDER_SUGGESTED_IMAGE_MODELS: Dict[str, List[Dict[str, Any]]] = {
    "openai": [
        {"id": "gpt-image-1", "label": "gpt-image-1", "recommended": True, "suggestedProvider": "openai"},
        {"id": "dall-e-3", "label": "dall-e-3", "recommended": True, "suggestedProvider": "openai"},
        {"id": "black-forest-labs/FLUX.1-schnell", "label": "FLUX.1-schnell (硅基流动)", "recommended": True, "suggestedProvider": "openai"},
        {"id": "Kwai-Kolors/Kolors", "label": "Kolors 可图 (硅基流动)", "recommended": True, "suggestedProvider": "openai"},
    ],
    "chat_image": [
        {"id": "gemini-2.5-flash-image-preview", "label": "gemini-2.5-flash-image-preview", "recommended": True, "suggestedProvider": "chat_image"},
        {"id": "gemini-2.5-flash-image", "label": "gemini-2.5-flash-image", "recommended": True, "suggestedProvider": "chat_image"},
        {"id": "gpt-4o-image", "label": "gpt-4o-image", "recommended": True, "suggestedProvider": "chat_image"},
    ],
    "sd_webui": [
        {"id": "default", "label": "default（使用 WebUI 当前已加载底模）", "recommended": True, "suggestedProvider": "sd_webui"},
    ],
}

DEFAULT_WRITER_SYSTEM_PROMPT_NATURAL = (
    "You are an expert anime & cinematic visual novel illustrator prompt engineer.\n"
    "Read the character appearance anchor, scene context, and latest story moment, then output ONE concise, vivid English image-generation prompt (60~140 words).\n"
    "Include: subject appearance & outfit (strictly honoring the appearance anchor), pose/action, facial expression, camera framing, environment details, lighting, and atmosphere.\n"
    "Rules: Ignore any OOC notes, preset rules, chain-of-thought, summaries, or option lists; depict ONLY the visual story scene. Output ONLY the final English prompt text. No markdown, no quotes, no commentary, no Chinese explanation."
)

DEFAULT_WRITER_SYSTEM_PROMPT_TAGS = (
    "You are an expert Danbooru / Stable Diffusion / NovelAI anime prompt tagger.\n"
    "Convert the character appearance anchor, scene context, and latest story moment into a clean comma-separated English tag list (25~50 tags).\n"
    "Order: subject count & character appearance tags, outfit, expression & pose, interaction/action, background & setting, lighting & camera angle.\n"
    "Rules: Ignore any OOC notes, preset rules, chain-of-thought, summaries, or option lists; depict ONLY the visual story scene. Output ONLY comma-separated English tags. No explanations, no quotes, no markdown."
)

INLINE_IMG_PROMPT_PROTOCOL = (
    "【剧情插画提示词协议】\n"
    "在每轮角色回复正文的最末尾，另起一行附加一段单行英文生图提示词，使用 <img_prompt> 标签包裹（正文中绝不要提及此标签）：\n"
    "<img_prompt>简洁生动的英文画面描述，包含角色外貌服装、此刻动作表情、构图视角、环境光影与氛围</img_prompt>"
)

DEFAULT_STYLE_PRESETS: List[Dict[str, str]] = [
    {
        "id": "anime",
        "label": "高定二次元 CG",
        "prefix": "masterpiece, best quality, exquisite anime visual novel CG illustration, delicate cel shading, luminous eyes, cinematic lighting, rich atmospheric depth",
        "negative": "lowres, bad anatomy, bad hands, extra fingers, blurry, watermark, text, signature, deformed face, ugly, worst quality",
    },
    {
        "id": "cinematic",
        "label": "电影光影厚涂",
        "prefix": "masterpiece, semi-realistic anime painterly illustration, dramatic chiaroscuro volumetric lighting, shallow depth of field, film grain, ultra detailed background",
        "negative": "lowres, flat lighting, bad proportions, extra limbs, text, watermark, logo, blurry, deformed",
    },
    {
        "id": "watercolor",
        "label": "清透水彩绘本",
        "prefix": "masterpiece, soft dreamy anime watercolor illustration, pastel palette, translucent light petals, delicate ink lineart, ethereal atmosphere",
        "negative": "harsh shadows, dark muddy colors, lowres, bad anatomy, text, watermark, signature, blurry",
    },
    {
        "id": "cyber",
        "label": "赛博霓虹夜色",
        "prefix": "masterpiece, vibrant anime cyberpunk night illustration, neon rain reflections, glowing rim light, rich bokeh, detailed futuristic cityscape",
        "negative": "lowres, daytime, washed out, bad hands, extra fingers, text, watermark, blurry, worst quality",
    },
    {
        "id": "oil",
        "label": "古典油画绮梦",
        "prefix": "masterpiece, ornate gothic anime oil painting style, gilded candlelight, Baroque rich texture, expressive brushwork, museum quality",
        "negative": "modern UI, flat vector, lowres, bad anatomy, text, watermark, deformed hands, blurry",
    },
    {
        "id": "custom",
        "label": "完全自定义",
        "prefix": "",
        "negative": "lowres, bad anatomy, watermark, text, blurry",
    },
]

_STYLE_PRESET_MAP: Dict[str, Dict[str, str]] = {
    item["id"]: item for item in DEFAULT_STYLE_PRESETS
}

DEFAULT_IMAGE_GEN_CONFIG: Dict[str, Any] = {
    "channelMode": "official",  # official | custom
    "officialImageModelId": "",
    "customProvider": "openai",  # openai | chat_image | sd_webui
    "customBaseUrl": "",
    "customApiKey": "",
    "customModel": "",
    "size": "832x1216",  # 832x1216 | 1024x1024 | 1216x832
    "stylePreset": "anime",
    "stylePrefix": DEFAULT_STYLE_PRESETS[0]["prefix"],
    "negativePrompt": DEFAULT_STYLE_PRESETS[0]["negative"],
    "promptFormat": "natural",  # natural | tags
    "promptWriterMode": "separate",  # separate | inline_tag
    "promptWriterSystemPrompt": "",
    "promptWriterChannel": "follow_chat",  # follow_chat | custom
    "writerBaseUrl": "",
    "writerApiKey": "",
    "writerModel": "",
    "autoGenerate": False,
    "confirmBeforeGenerate": True,
    "usePortraitReference": True,
    "sdSteps": 24,
    "sdCfgScale": 7.0,
    "characterAppearances": {},
}

_THINK_BLOCK_RE = re.compile(
    r"<(?:think|thinking|thought|reasoning|cot|scratchpad|reflection|analysis)\b[^>]*>[\s\S]*?</(?:think|thinking|thought|reasoning|cot|scratchpad|reflection|analysis)\s*>",
    re.IGNORECASE,
)
_THINK_UNCLOSED_RE = re.compile(
    r"<(?:think|thinking|thought|reasoning|cot|scratchpad|reflection)\b[^>]*>[\s\S]*$",
    re.IGNORECASE,
)
_DETAILS_BLOCK_RE = re.compile(
    r"<details\b[^>]*>[\s\S]*?</details\s*>",
    re.IGNORECASE,
)
_PRESET_META_BLOCK_RE = re.compile(
    r"<(?P<tag>[A-Za-z0-9_~-]*?(?:tucao|planning|plan|plot_guidance|advice|options|choices|moyu_choices|summary_format|summary|archive_log|archive|status_bar|moyu_status|status|memory|img_prompt|ooc|system|meta|style|script|dice|roll|calc|calculation|judge|judgment|verdict|variable|rng|seed)[A-Za-z0-9_~-]*)(?:\s[^>]*)?>[\s\S]*?</(?P=tag)\s*>",
    re.IGNORECASE,
)
_PRESET_UNCLOSED_TAIL_RE = re.compile(
    r"<(?:details|status|status_bar|moyu_status|img_prompt|moyu_choices|options|choices|summary_format|archive_log|tucao|dice_calculation|dice|calculation|[A-Za-z0-9_~-]*(?:planning|calculation|variable)[A-Za-z0-9_~-]*)(?:\s[^>]*)?>[\s\S]*$",
    re.IGNORECASE,
)
_FENCED_META_BLOCK_RE = re.compile(
    r"```(?:status|json|yaml|yml|xml|html|thinking|thought|plan|summary|archive)\b[\s\S]*?```",
    re.IGNORECASE,
)
_HTML_COMMENT_RE = re.compile(r"<!--[\s\S]*?-->")
_OOC_INLINE_RE = re.compile(
    r"(?:\(\(\s*OOC[\s\S]*?\)\)|（（\s*OOC[\s\S]*?））)",
    re.IGNORECASE,
)
_HTML_TAG_RE = re.compile(r"</?[A-Za-z][A-Za-z0-9_~:-]*(?:\s[^>\n]{0,160})?>")
_DATA_URI_IMG_RE = re.compile(
    r"data:image/([a-zA-Z0-9.+-]+);base64,([A-Za-z0-9+/=\s]+)",
    re.IGNORECASE,
)
_MD_IMG_URL_RE = re.compile(r"!\[[^\]]*\]\((https?://[^\s)]+)\)")
_RAW_IMG_URL_RE = re.compile(
    r"(https?://[^\s\"'<>()]+?\.(?:png|jpe?g|webp|gif)(?:\?[^\s\"'<>()]*)?)",
    re.IGNORECASE,
)


def _mask_secret(raw: str) -> str:
    key = (raw or "").strip()
    if len(key) >= 10:
        return f"{key[:4]}…{key[-4:]}"
    return "已配置" if key else ""


def normalize_image_gen_config(raw: Any) -> Dict[str, Any]:
    """安全规范化用户的生图与写词配置，缺省值自动补齐，绝不抛异常。"""
    src: Dict[str, Any] = {}
    if isinstance(raw, str) and raw.strip():
        try:
            decoded = json.loads(raw)
            if isinstance(decoded, dict):
                src = decoded
        except Exception:
            src = {}
    elif isinstance(raw, dict):
        src = raw

    cfg = dict(DEFAULT_IMAGE_GEN_CONFIG)

    channel_mode = str(src.get("channelMode") or cfg["channelMode"]).strip().lower()
    cfg["channelMode"] = channel_mode if channel_mode in {"official", "custom"} else "official"
    cfg["officialImageModelId"] = str(src.get("officialImageModelId") or "").strip()[:64]

    c_prov = str(src.get("customProvider") or cfg["customProvider"]).strip().lower()
    cfg["customProvider"] = c_prov if c_prov in {"openai", "chat_image", "sd_webui"} else "openai"
    cfg["customBaseUrl"] = str(src.get("customBaseUrl") or "").strip().rstrip("/")[:256]
    cfg["customApiKey"] = str(src.get("customApiKey") or "").strip()[:256]
    cfg["customModel"] = str(src.get("customModel") or "").strip()[:160]

    size = str(src.get("size") or cfg["size"]).strip()
    cfg["size"] = size if re.fullmatch(r"\d{3,4}x\d{3,4}", size) else "832x1216"

    style_preset = str(src.get("stylePreset") or cfg["stylePreset"]).strip().lower()
    if style_preset not in _STYLE_PRESET_MAP:
        style_preset = "anime"
    cfg["stylePreset"] = style_preset

    if "stylePrefix" in src:
        cfg["stylePrefix"] = str(src.get("stylePrefix") or "").strip()[:600]
    else:
        cfg["stylePrefix"] = _STYLE_PRESET_MAP[style_preset]["prefix"]

    if "negativePrompt" in src:
        cfg["negativePrompt"] = str(src.get("negativePrompt") or "").strip()[:600]
    else:
        cfg["negativePrompt"] = _STYLE_PRESET_MAP[style_preset]["negative"]

    p_fmt = str(src.get("promptFormat") or cfg["promptFormat"]).strip().lower()
    cfg["promptFormat"] = p_fmt if p_fmt in {"natural", "tags"} else "natural"

    w_mode = str(src.get("promptWriterMode") or cfg["promptWriterMode"]).strip().lower()
    cfg["promptWriterMode"] = w_mode if w_mode in {"separate", "inline_tag"} else "separate"

    cfg["promptWriterSystemPrompt"] = str(src.get("promptWriterSystemPrompt") or "").strip()[:2000]

    w_chan = str(src.get("promptWriterChannel") or cfg["promptWriterChannel"]).strip().lower()
    cfg["promptWriterChannel"] = w_chan if w_chan in {"follow_chat", "custom"} else "follow_chat"
    cfg["writerBaseUrl"] = str(src.get("writerBaseUrl") or "").strip().rstrip("/")[:256]
    cfg["writerApiKey"] = str(src.get("writerApiKey") or "").strip()[:256]
    cfg["writerModel"] = str(src.get("writerModel") or "").strip()[:160]

    cfg["autoGenerate"] = bool(src.get("autoGenerate", False))
    cfg["confirmBeforeGenerate"] = bool(src.get("confirmBeforeGenerate", True))
    cfg["usePortraitReference"] = bool(src.get("usePortraitReference", True))

    try:
        cfg["sdSteps"] = max(8, min(60, int(src.get("sdSteps", 24))))
    except (TypeError, ValueError):
        cfg["sdSteps"] = 24
    try:
        cfg["sdCfgScale"] = max(1.0, min(20.0, round(float(src.get("sdCfgScale", 7.0)), 1)))
    except (TypeError, ValueError):
        cfg["sdCfgScale"] = 7.0

    raw_apps = src.get("characterAppearances")
    apps: Dict[str, str] = {}
    if isinstance(raw_apps, dict):
        for k, v in raw_apps.items():
            cid = str(k or "").strip()[:64]
            val = str(v or "").strip()[:800]
            if cid and val:
                apps[cid] = val
    cfg["characterAppearances"] = apps
    return cfg


def public_image_gen_config(raw: Any) -> Dict[str, Any]:
    """返回可安全暴露给前端的配置视图（严禁回传原始 API Key）。"""
    cfg = normalize_image_gen_config(raw)
    custom_key = cfg.pop("customApiKey", "")
    writer_key = cfg.pop("writerApiKey", "")
    cfg["hasCustomApiKey"] = bool(custom_key)
    cfg["customApiKeyMask"] = _mask_secret(custom_key)
    cfg["hasWriterApiKey"] = bool(writer_key)
    cfg["writerApiKeyMask"] = _mask_secret(writer_key)
    return cfg


def resolve_character_appearance(
    user: User,
    character: Optional[Character],
) -> str:
    """优先取用户对该角色自定义的个人外貌锚点词，其次取角色卡默认外貌锚点词。"""
    if character is None:
        return ""
    cfg = normalize_image_gen_config(getattr(user, "image_gen_config_json", "{}"))
    override = str(cfg.get("characterAppearances", {}).get(character.id) or "").strip()
    if override:
        return override
    return str(getattr(character, "image_appearance_prompt", "") or "").strip()


def strip_non_story_for_image_prompt(raw: str, max_chars: int = 1600) -> str:
    """剥离预设思维链（<details>/<think>/<tucao>/<konatan_planning~> 等）、选项、摘要、状态栏、OOC 与 HTML 外壳，
    仅保留纯净剧情正文并智能裁剪到安全长度，防止生图写词超长报错或被预设指令污染画面。"""
    text = (raw or "").strip()
    if not text:
        return ""
    for _ in range(4):
        updated = _DETAILS_BLOCK_RE.sub("\n", text)
        if updated == text:
            break
        text = updated
    text = _THINK_BLOCK_RE.sub("\n", text)
    for _ in range(3):
        updated = _PRESET_META_BLOCK_RE.sub("\n", text)
        if updated == text:
            break
        text = updated
    text = _FENCED_META_BLOCK_RE.sub("\n", text)
    text = _HTML_COMMENT_RE.sub("", text)
    text = _OOC_INLINE_RE.sub("", text)
    text = _PRESET_UNCLOSED_TAIL_RE.sub("", text)
    text = _THINK_UNCLOSED_RE.sub("", text)
    text = _HTML_TAG_RE.sub("", text)
    text = re.sub(r"[ \t]+\n", "\n", text)
    text = re.sub(r"\n{3,}", "\n\n", text).strip()
    if max_chars > 0 and len(text) > max_chars:
        if max_chars >= 400:
            head_len = max_chars // 3
            tail_len = max_chars - head_len - 5
            text = f"{text[:head_len].rstrip()}\n...\n{text[-tail_len:].lstrip()}"
        else:
            text = text[-max_chars:].lstrip()
    return text.strip()


def _clean_prompt_output(raw: str) -> str:
    text = (raw or "").strip()
    if not text:
        return ""
    text = _DETAILS_BLOCK_RE.sub("", text)
    text = _THINK_BLOCK_RE.sub("", text)
    text = _PRESET_META_BLOCK_RE.sub("", text)
    text = _THINK_UNCLOSED_RE.sub("", text)
    text = text.strip()
    if text.startswith("```"):
        text = re.sub(r"^```[a-zA-Z0-9_-]*\s*", "", text)
        text = re.sub(r"\s*```$", "", text)
    text = text.strip().strip('"').strip("'").strip()
    text = re.sub(r"^(?:prompt|image prompt)\s*:\s*", "", text, flags=re.IGNORECASE)
    return re.sub(r"\s+", " ", text).strip()


def _resolve_writer_credentials(
    db: Session,
    user: User,
    cfg: Dict[str, Any],
) -> Optional[Tuple[str, str, str]]:
    """解析用于「写生图提示词」的大模型凭据：独立写词模型 -> 用户当前聊天通道 -> 服务端全局默认。"""
    if (
        cfg.get("promptWriterChannel") == "custom"
        and cfg.get("writerBaseUrl")
        and cfg.get("writerModel")
    ):
        return (
            cfg["writerBaseUrl"],
            cfg.get("writerApiKey") or "",
            cfg["writerModel"],
        )

    if (user.llm_channel_mode or "custom") == "official" and user.official_model_id:
        om = db.get(OfficialModel, user.official_model_id)
        if om and om.is_enabled and om.base_url and om.model_name:
            return (om.base_url.strip().rstrip("/"), (om.api_key or "").strip(), om.model_name.strip())

    base_url, api_key, model = resolve_llm_credentials(user)
    if base_url and model and (api_key or "127.0.0.1" in base_url or "localhost" in base_url):
        return (base_url, api_key, model)
    return None


_NON_STATIC_PORTRAIT_EXTENSIONS = (".mp4", ".webm", ".m4v", ".model3.json", ".moc3")
_OPENAI_EDIT_REFERENCE_MODEL_KEYWORDS = (
    "gpt-image",
    "seedream",
    "kontext",
    "nano-banana",
    "banana",
    "gemini",
    "qwen-image",
    "flux-2",
    "edit",
)
_MAX_REFERENCE_PORTRAIT_FETCH_BYTES = 10 * 1024 * 1024
_MAX_REFERENCE_PORTRAIT_INLINE_BYTES = 6 * 1024 * 1024


def _is_image_reference_url(raw_url: str) -> bool:
    clean = (raw_url or "").strip()
    if not clean:
        return False
    low = clean.lower()
    if low.startswith("data:image/"):
        return True
    if not (low.startswith("/uploads/") or low.startswith(("http://", "https://"))):
        return False
    path_part = low.split("?", 1)[0].split("#", 1)[0]
    return not path_part.endswith(_NON_STATIC_PORTRAIT_EXTENSIONS)


def resolve_character_reference_portrait_url(
    character: Optional[Character],
    override_url: str = "",
) -> str:
    """解析角色当前实际生效的生图参考立绘地址：
    1. 优先使用前端传入的实时参考地址（如官方角色刚更换的专属立绘/自定义立绘图）；
    2. 其次读取数据库最新的 character.portrait_url（更换动态/静态立绘后立即指向新图，绝不回退到导入时的旧图）；
    3. 若当前立绘为视频或 Live2D，则自动回退至其最新静态封面 posterUrl。
    """
    override = (override_url or "").strip()
    if _is_image_reference_url(override):
        return override
    if character is None:
        return ""

    raw_meta = getattr(character, "portrait_meta_json", "") or "{}"
    meta: Dict[str, Any] = {}
    try:
        parsed = json.loads(raw_meta)
        if isinstance(parsed, dict):
            meta = parsed
    except Exception:
        meta = {}

    p_type = str(getattr(character, "portrait_type", "image") or "image").strip().lower()
    p_url = str(getattr(character, "portrait_url", "") or "").strip()
    poster_url = str(meta.get("posterUrl") or "").strip()
    wide_poster_url = str(meta.get("widePosterUrl") or "").strip()
    media_url = str(meta.get("mediaUrl") or "").strip()

    if p_type in ("video", "live2d"):
        candidates = (poster_url, wide_poster_url, p_url)
    else:
        candidates = (p_url, media_url, poster_url)

    for cand in candidates:
        if _is_image_reference_url(cand):
            return cand
    return ""


def _detect_image_mime_from_bytes(data: bytes) -> Optional[str]:
    if data.startswith(b"\x89PNG\r\n\x1a\n"):
        return "image/png"
    if data.startswith(b"\xff\xd8\xff"):
        return "image/jpeg"
    if len(data) >= 12 and data[:4] == b"RIFF" and data[8:12] == b"WEBP":
        return "image/webp"
    if data[:6] in (b"GIF87a", b"GIF89a"):
        return "image/gif"
    return None


def _is_safe_remote_image_url(url: str) -> bool:
    try:
        parsed = urlparse(url)
    except Exception:
        return False
    if parsed.scheme not in ("http", "https") or not parsed.hostname:
        return False
    host = parsed.hostname.strip().lower()
    if host in ("localhost", "ip6-localhost") or host.endswith((".local", ".internal")):
        return False
    try:
        ip = ipaddress.ip_address(host.strip("[]"))
        if ip.is_private or ip.is_loopback or ip.is_link_local or ip.is_reserved or ip.is_multicast:
            return False
    except ValueError:
        pass
    return True


def _normalize_reference_image_bytes(data: bytes, mime: str) -> Optional[Tuple[bytes, str]]:
    """按需抽取动图首帧或压缩超大立绘（若安装了 Pillow），确保所有多模态接口都能快速稳定接收。"""
    if not data or len(data) < 32:
        return None
    try:
        from PIL import Image  # type: ignore

        needs_reencode = mime == "image/gif" or len(data) > 1_500_000
        with Image.open(io.BytesIO(data)) as img:
            is_animated = bool(getattr(img, "is_animated", False))
            max_side = max(img.size) if img.size else 0
            if is_animated or needs_reencode or max_side > 1280:
                img.seek(0)
                if img.mode in ("RGBA", "LA") or (img.mode == "P" and "transparency" in img.info):
                    frame = img.convert("RGBA")
                    out_fmt, out_mime = "PNG", "image/png"
                else:
                    frame = img.convert("RGB")
                    out_fmt, out_mime = "JPEG", "image/jpeg"
                if max_side > 1024:
                    frame.thumbnail((1024, 1024))
                buf = io.BytesIO()
                save_kwargs: Dict[str, Any] = {"quality": 88} if out_fmt == "JPEG" else {"optimize": True}
                frame.save(buf, format=out_fmt, **save_kwargs)
                encoded = buf.getvalue()
                if len(encoded) >= 32 and len(encoded) <= _MAX_REFERENCE_PORTRAIT_INLINE_BYTES:
                    return encoded, out_mime
    except Exception:
        pass

    if len(data) > _MAX_REFERENCE_PORTRAIT_INLINE_BYTES:
        return None
    return data, mime


def _resolve_local_upload_file(raw_url: str, upload_dir: Path) -> Optional[Path]:
    """将 /uploads/... 或 https://<host>/uploads/... 映射回本地托管上传目录（严格防路径穿越）。"""
    clean = (raw_url or "").strip()
    if not clean:
        return None
    rel_str = ""
    if clean.startswith("/uploads/"):
        rel_str = clean[len("/uploads/"):].split("?", 1)[0].split("#", 1)[0]
    elif clean.startswith(("http://", "https://")):
        path_part = urlsplit(clean).path or ""
        if path_part.startswith("/uploads/"):
            rel_str = path_part[len("/uploads/"):]
    if not rel_str:
        return None
    rel_clean = unquote(rel_str).lstrip("/\\")
    if not rel_clean or ".." in Path(rel_clean).parts:
        return None
    try:
        base = upload_dir.resolve()
        candidate = (base / rel_clean).resolve()
        if not candidate.is_relative_to(base) or not candidate.is_file():
            return None
        return candidate
    except Exception:
        return None


async def load_reference_portrait_image(
    raw_url: str,
    *,
    upload_dir: Optional[Path] = None,
) -> Optional[Tuple[bytes, str]]:
    """安全加载角色当前立绘字节流与 MIME 类型（优先直读本地 uploads 目录，其次解码 data URI，最后 SSRF 防护拉取远端图片）。"""
    clean = (raw_url or "").strip()
    if not _is_image_reference_url(clean):
        return None

    raw_bytes: Optional[bytes] = None
    if clean.lower().startswith("data:image/"):
        raw_bytes = _decode_b64_image(clean)
    else:
        base_dir = upload_dir if upload_dir is not None else Path(get_settings().upload_dir)
        local_file = _resolve_local_upload_file(clean, base_dir)
        if local_file is not None:
            try:
                if local_file.stat().st_size <= _MAX_REFERENCE_PORTRAIT_FETCH_BYTES:
                    raw_bytes = local_file.read_bytes()
            except Exception:
                raw_bytes = None
        elif clean.startswith(("http://", "https://")) and _is_safe_remote_image_url(clean):
            try:
                timeout = httpx.Timeout(connect=6.0, read=10.0, write=6.0, pool=6.0)
                async with httpx.AsyncClient(timeout=timeout, follow_redirects=True) as client:
                    resp = await client.get(clean, headers=_DEFAULT_HTTP_HEADERS)
                if resp.status_code < 400 and resp.content and len(resp.content) <= _MAX_REFERENCE_PORTRAIT_FETCH_BYTES:
                    raw_bytes = resp.content
            except Exception:
                raw_bytes = None

    if not raw_bytes:
        return None
    mime = _detect_image_mime_from_bytes(raw_bytes)
    if not mime:
        return None
    return _normalize_reference_image_bytes(raw_bytes, mime)


def _supports_openai_image_edits(model_name: str) -> bool:
    low = (model_name or "").strip().lower()
    return any(k in low for k in _OPENAI_EDIT_REFERENCE_MODEL_KEYWORDS)


def _openai_images_edits_endpoint(base_url: str) -> str:
    raw = _validate_upstream_http_url(base_url)
    if raw.lower().endswith("/images/edits"):
        return raw
    clean = _strip_endpoint_tail(raw)
    low = clean.lower()
    if re.search(r"/v\d+(?:beta\d*|alpha\d*)?$", low) or low.endswith("/openai"):
        return f"{clean}/images/edits"
    return f"{clean}/v1/images/edits"


async def compose_story_image_prompt(
    *,
    db: Session,
    user: User,
    character: Optional[Character],
    scene_excerpt: str,
    status_data: Optional[Dict[str, Any]] = None,
    extra_instruction: str = "",
    cfg_override: Optional[Dict[str, Any]] = None,
    reference_portrait_url: str = "",
    reference_image: Optional[Tuple[bytes, str]] = None,
) -> Dict[str, str]:
    """第 1 阶段：调用独立写词模块，结合角色当前生效立绘（视觉参考）+ 当前剧情 + 外貌锚点生成生图提示词。"""
    cfg = cfg_override if cfg_override is not None else normalize_image_gen_config(
        getattr(user, "image_gen_config_json", "{}")
    )
    appearance = resolve_character_appearance(user, character)
    style_prefix = str(cfg.get("stylePrefix") or "").strip()
    negative_prompt = str(cfg.get("negativePrompt") or "").strip()
    prompt_format = cfg.get("promptFormat") or "natural"
    use_portrait_ref = bool(cfg.get("usePortraitReference", True))

    resolved_ref_url = ""
    loaded_ref: Optional[Tuple[bytes, str]] = reference_image
    if use_portrait_ref:
        resolved_ref_url = resolve_character_reference_portrait_url(
            character, reference_portrait_url
        )
        if loaded_ref is None and resolved_ref_url:
            loaded_ref = await load_reference_portrait_image(resolved_ref_url)

    custom_sys = str(cfg.get("promptWriterSystemPrompt") or "").strip()
    sys_prompt = custom_sys or (
        DEFAULT_WRITER_SYSTEM_PROMPT_TAGS
        if prompt_format == "tags"
        else DEFAULT_WRITER_SYSTEM_PROMPT_NATURAL
    )

    char_name = character.name if character else "anime character"
    char_title = character.title if character else ""
    char_persona = (
        strip_non_story_for_image_prompt(character.system_persona, max_chars=360)
        if character and character.system_persona
        else ""
    )
    clean_excerpt = strip_non_story_for_image_prompt(scene_excerpt, max_chars=1600)

    status_bits: List[str] = []
    if isinstance(status_data, dict):
        if status_data.get("timeText"):
            status_bits.append(f"Time/Weather: {status_data['timeText']}")
        if status_data.get("location"):
            status_bits.append(f"Location: {status_data['location']}")
        if status_data.get("mood"):
            status_bits.append(f"Mood: {status_data['mood']}")

    user_parts: List[str] = [
        f"Character: {char_name} ({char_title})",
    ]
    if loaded_ref is not None:
        user_parts.append(
            "Current Active Character Portrait (AUTHORITATIVE VISUAL REFERENCE): "
            "The attached image is the character's LATEST active portrait (possibly replaced by the user after importing the card). "
            "Strictly extract and preserve this attached portrait's face, hairstyle, hair color, eye color, body build, and current outfit/style. "
            "If any older card text conflicts with the attached portrait image, ALWAYS follow the attached current portrait image."
        )
    if appearance:
        user_parts.append(f"User Character Appearance Notes: {appearance}")
    elif char_persona and loaded_ref is None:
        user_parts.append(f"Character Persona Reference: {char_persona}")
    elif char_persona:
        user_parts.append(
            f"Character Background Context (secondary to attached portrait appearance): {char_persona}"
        )
    if status_bits:
        user_parts.append("Scene Metadata: " + " | ".join(status_bits))
    if clean_excerpt:
        user_parts.append("Latest Story Scene:\n" + clean_excerpt)
    if extra_instruction.strip():
        user_parts.append("User Extra Visual Direction: " + extra_instruction.strip()[:300])

    user_text_block = "\n\n".join(user_parts)
    creds = _resolve_writer_credentials(db, user, cfg)
    generated = ""
    source = "fallback"

    if creds is not None:
        base_url, api_key, model = creds
        # 释放可能持有的 SQLite 读事务，防止阻塞写操作
        try:
            db.rollback()
        except Exception:
            pass
        endpoint = _openai_chat_endpoint(base_url)
        headers: Dict[str, str] = {**_DEFAULT_HTTP_HEADERS, "Content-Type": "application/json"}
        if api_key.strip():
            headers["Authorization"] = f"Bearer {api_key.strip()}"

        message_variants: List[List[Dict[str, Any]]] = []
        if loaded_ref is not None:
            ref_b64 = base64.b64encode(loaded_ref[0]).decode("ascii")
            message_variants.append(
                [
                    {"role": "system", "content": sys_prompt},
                    {
                        "role": "user",
                        "content": [
                            {
                                "type": "image_url",
                                "image_url": {"url": f"data:{loaded_ref[1]};base64,{ref_b64}"},
                            },
                            {"type": "text", "text": user_text_block},
                        ],
                    },
                ]
            )
        message_variants.append(
            [
                {"role": "system", "content": sys_prompt},
                {"role": "user", "content": user_text_block},
            ]
        )

        timeout = httpx.Timeout(connect=10.0, read=28.0, write=15.0, pool=10.0)
        async with httpx.AsyncClient(timeout=timeout, follow_redirects=True) as client:
            for variant_idx, messages in enumerate(message_variants):
                try:
                    payload: Dict[str, Any] = {
                        "model": model.strip(),
                        "messages": messages,
                        "temperature": 0.75,
                        "max_tokens": 360,
                        "stream": False,
                    }
                    resp = await client.post(endpoint, json=payload, headers=headers)
                    if resp.status_code < 400:
                        body = resp.json()
                        choices = body.get("choices") if isinstance(body, dict) else None
                        raw_text = ""
                        if isinstance(choices, list) and choices and isinstance(choices[0], dict):
                            msg = choices[0].get("message") or {}
                            content = msg.get("content")
                            if isinstance(content, str):
                                raw_text = content
                            elif isinstance(content, list):
                                raw_text = " ".join(
                                    str(p.get("text") or "")
                                    for p in content
                                    if isinstance(p, dict) and p.get("text")
                                )
                        generated = _clean_prompt_output(raw_text)
                        if generated:
                            source = f"llm_vision:{model}" if (loaded_ref is not None and variant_idx == 0) else f"llm:{model}"
                            break
                except Exception:
                    generated = ""
                    continue

    if not generated:
        # 离线/未配写词模型时确定性构建高可用英文场景词
        fallback_parts: List[str] = []
        if appearance:
            fallback_parts.append(appearance)
        else:
            fallback_parts.append(f"expressive anime portrait of {char_name}")
        if status_bits:
            fallback_parts.append(", ".join(status_bits))
        if extra_instruction.strip():
            fallback_parts.append(extra_instruction.strip()[:160])
        fallback_parts.append("emotional storytelling visual novel scene, detailed atmospheric lighting")
        generated = ", ".join(p for p in fallback_parts if p)

    # 拼装画风前缀（避免重复）
    final_prompt = generated
    if style_prefix:
        prefix_head = style_prefix.split(",")[0].strip().lower()
        if not prefix_head or prefix_head not in final_prompt.lower():
            final_prompt = f"{style_prefix}, {final_prompt}"

    return {
        "prompt": final_prompt[:1800],
        "negativePrompt": negative_prompt[:600],
        "appearanceTag": appearance,
        "stylePreset": str(cfg.get("stylePreset") or "anime"),
        "source": source,
        "referencePortraitUrl": resolved_ref_url if loaded_ref is not None else "",
    }


def _detect_image_suffix(data: bytes) -> str:
    if data.startswith(b"\x89PNG\r\n\x1a\n"):
        return ".png"
    if data.startswith(b"\xff\xd8\xff"):
        return ".jpg"
    if data[:4] == b"RIFF" and data[8:12] == b"WEBP":
        return ".webp"
    if data[:6] in (b"GIF87a", b"GIF89a"):
        return ".gif"
    return ".png"


def _parse_size_wh(size: str) -> Tuple[int, int]:
    m = re.fullmatch(r"(\d{3,4})x(\d{3,4})", (size or "").strip())
    if not m:
        return 832, 1216
    w = max(256, min(2048, int(m.group(1))))
    h = max(256, min(2048, int(m.group(2))))
    return w, h


def _validate_upstream_http_url(url: str) -> str:
    clean = (url or "").strip().rstrip("/")
    if not clean:
        raise ValueError("无效的生图接口地址，请填写以 http:// 或 https:// 开头的 URL")
    if "://" not in clean:
        lower = clean.lower()
        scheme = "http://" if lower.startswith(_LOCAL_HOST_PREFIXES) else "https://"
        clean = scheme + clean
    parsed = urlparse(clean)
    if parsed.scheme not in ("http", "https") or not parsed.netloc:
        raise ValueError("无效的生图接口地址，请填写以 http:// 或 https:// 开头的 URL")
    return clean


def _strip_endpoint_tail(clean: str) -> str:
    """剥离用户误粘入的具体接口后缀，还原为干净的 Base URL。"""
    lower = clean.lower()
    for suffix in (
        "/images/generations",
        "/chat/completions",
        "/completions",
        "/responses",
        "/messages",
        "/models",
        "/sdapi/v1/txt2img",
        "/sdapi/v1/sd-models",
    ):
        if lower.endswith(suffix):
            return clean[: -len(suffix)].rstrip("/")
    return clean


def _is_native_gemini_base(base_url: str) -> bool:
    clean = _validate_upstream_http_url(base_url)
    parts = urlsplit(clean)
    host = (parts.hostname or "").lower()
    path = (parts.path or "").rstrip("/").lower()
    if "/openai" in path:
        return False
    return host == "generativelanguage.googleapis.com" or path.endswith(("/v1beta", "/v1alpha"))


def _openai_images_endpoint(base_url: str) -> str:
    raw = _validate_upstream_http_url(base_url)
    if raw.lower().endswith("/images/generations"):
        return raw
    clean = _strip_endpoint_tail(raw)
    low = clean.lower()
    if re.search(r"/v\d+(?:beta\d*|alpha\d*)?$", low) or low.endswith("/openai"):
        return f"{clean}/images/generations"
    return f"{clean}/v1/images/generations"


def _openai_chat_endpoint(base_url: str) -> str:
    raw = _validate_upstream_http_url(base_url)
    if raw.lower().endswith("/chat/completions"):
        return raw
    clean = _strip_endpoint_tail(raw)
    low = clean.lower()
    if re.search(r"/v\d+(?:beta\d*|alpha\d*)?$", low) or low.endswith("/openai"):
        return f"{clean}/chat/completions"
    return f"{clean}/v1/chat/completions"


def _gemini_native_generate_endpoint(base_url: str, model_name: str) -> str:
    clean = _strip_endpoint_tail(_validate_upstream_http_url(base_url))
    low = clean.lower()
    if not re.search(r"/v\d+(?:beta\d*|alpha\d*)?$", low):
        clean = f"{clean}/v1beta"
    clean_model = (model_name or "").strip()
    if clean_model.startswith("models/"):
        clean_model = clean_model[len("models/"):]
    return f"{clean}/models/{clean_model}:generateContent"


def _sd_txt2img_endpoint(base_url: str) -> str:
    raw = _validate_upstream_http_url(base_url)
    if raw.lower().endswith("/sdapi/v1/txt2img"):
        return raw
    clean = _strip_endpoint_tail(raw)
    return f"{clean}/sdapi/v1/txt2img"


def _sd_models_endpoint(base_url: str) -> str:
    raw = _validate_upstream_http_url(base_url)
    if raw.lower().endswith("/sdapi/v1/sd-models"):
        return raw
    clean = _strip_endpoint_tail(raw)
    return f"{clean}/sdapi/v1/sd-models"


def _suggest_provider_for_model(model_id: str, fallback: str = "openai") -> str:
    low = (model_id or "").strip().lower()
    if any(k in low for k in _CHAT_IMAGE_MODEL_KEYWORDS):
        return "chat_image"
    return fallback if fallback in {"openai", "chat_image", "sd_webui"} else "openai"


def _is_likely_image_model(model_id: str) -> bool:
    low = (model_id or "").strip().lower()
    return any(k in low for k in _IMAGE_MODEL_HINT_KEYWORDS)


async def query_image_gen_models(
    *,
    provider: str = "openai",
    base_url: str = "",
    api_key: str = "",
    target: str = "image",
) -> Dict[str, Any]:
    """根据用户/管理员填写的生图或写词 API 地址与 Key，直连上游读取可用模型列表。

    - sd_webui：调用 GET /sdapi/v1/sd-models 读取本地已安装底模 Checkpoint
    - openai / chat_image / writer：复用 query_upstream_models 兼容 OpenAI/Gemini/Claude/各类中转站，
      并在 target == 'image' 时自动将生图相关模型置顶且标注推荐协议（openai vs chat_image）。
    """
    prov = (provider or "openai").strip().lower()
    if prov not in {"openai", "chat_image", "sd_webui"}:
        prov = "openai"
    raw_url = (base_url or "").strip()
    if not raw_url:
        raise HTTPException(status_code=400, detail="请先填写接口地址 (Base URL)")

    if target == "image" and prov == "sd_webui":
        try:
            endpoint = _sd_models_endpoint(raw_url)
        except ValueError as exc:
            raise HTTPException(status_code=400, detail=str(exc)) from exc
        headers = dict(_DEFAULT_HTTP_HEADERS)
        if (api_key or "").strip():
            headers["Authorization"] = f"Bearer {api_key.strip()}"
        try:
            timeout = httpx.Timeout(connect=8.0, read=15.0, write=10.0, pool=8.0)
            async with httpx.AsyncClient(timeout=timeout, follow_redirects=True) as client:
                resp = await client.get(endpoint, headers=headers)
        except httpx.RequestError as exc:
            raise HTTPException(
                status_code=502,
                detail=f"无法连接本地 SD WebUI（{endpoint}），请确认已带 --api 参数启动：{exc}",
            ) from exc
        if resp.status_code >= 400:
            raise HTTPException(
                status_code=502,
                detail=f"SD WebUI 模型读取失败 (HTTP {resp.status_code}): {resp.text[:160]}",
            )
        try:
            items = resp.json()
        except Exception as exc:
            raise HTTPException(status_code=502, detail="SD WebUI 返回了非 JSON 数据") from exc
        models: List[Dict[str, Any]] = [
            {
                "id": "default",
                "label": "default（跟随 WebUI 当前已加载底模）",
                "recommended": True,
                "suggestedProvider": "sd_webui",
            }
        ]
        seen = {"default"}
        if isinstance(items, list):
            for it in items:
                if not isinstance(it, dict):
                    continue
                mid = str(it.get("model_name") or it.get("title") or "").strip()
                title = str(it.get("title") or mid).strip()
                if not mid or mid in seen:
                    continue
                seen.add(mid)
                models.append(
                    {
                        "id": mid,
                        "label": title,
                        "recommended": True,
                        "suggestedProvider": "sd_webui",
                    }
                )
        return {
            "provider": "sd_webui",
            "baseUrl": _strip_endpoint_tail(_validate_upstream_http_url(raw_url)),
            "models": models[:200],
            "notice": f"已从 SD WebUI 读取到 {max(0, len(models) - 1)} 个本地底模 Checkpoint。",
        }

    # OpenAI / Gemini / 多模态中转站通用模型列表读取
    suggested = [dict(x) for x in _PROVIDER_SUGGESTED_IMAGE_MODELS.get(prov, [])]
    try:
        clean_for_query = _strip_endpoint_tail(_validate_upstream_http_url(raw_url))
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc

    try:
        res = await query_upstream_models(clean_for_query, api_key, require_non_empty=False)
        raw_models = res.get("models") or []
        resolved_base = res.get("baseUrl") or clean_for_query
        out: List[Dict[str, Any]] = []
        seen_ids = set()
        for m in raw_models:
            mid = str(m.get("id") or "").strip()
            if not mid or mid in seen_ids:
                continue
            seen_ids.add(mid)
            if target == "image":
                rec = _is_likely_image_model(mid)
                sug_prov = _suggest_provider_for_model(mid, fallback=prov)
            else:
                rec = not _is_likely_image_model(mid)
                sug_prov = "openai"
            out.append(
                {
                    "id": mid,
                    "label": mid,
                    "recommended": rec,
                    "suggestedProvider": sug_prov,
                }
            )
        out.sort(key=lambda x: (not x["recommended"], x["id"].lower()))
        if not out:
            if target == "image" and suggested:
                return {
                    "provider": prov,
                    "baseUrl": resolved_base,
                    "models": suggested,
                    "notice": "上游接口已连通但未返回模型清单，已提供该协议常用生图模型供快捷选取。",
                }
            return {
                "provider": prov,
                "baseUrl": resolved_base,
                "models": [],
                "notice": "上游接口已连通，但返回的模型列表为空，请手动输入模型 ID。",
            }
        rec_count = sum(1 for x in out if x["recommended"])
        notice = (
            f"已读取到 {len(out)} 个可用模型（其中 {rec_count} 个疑似生图专用模型已自动置顶）。"
            if target == "image"
            else f"已读取到 {len(out)} 个可用写词模型，点击即可一键填入。"
        )
        return {
            "provider": prov,
            "baseUrl": resolved_base,
            "models": out[:300],
            "notice": notice,
        }
    except HTTPException as exc:
        if target == "image" and suggested and (api_key or "").strip():
            return {
                "provider": prov,
                "baseUrl": clean_for_query,
                "models": suggested,
                "notice": f"该网关暂不支持自动枚举 /models（{exc.detail}），已提供常用生图模型快捷选择，也可直接手动填写模型 ID。",
            }
        raise


def _decode_b64_image(raw_b64: str) -> Optional[bytes]:
    clean = (raw_b64 or "").strip()
    if not clean:
        return None
    if "," in clean and clean.lower().startswith("data:image"):
        clean = clean.split(",", 1)[1]
    clean = re.sub(r"\s+", "", clean)
    try:
        data = base64.b64decode(clean)
        return data if len(data) >= 32 else None
    except Exception:
        return None


def _extract_image_from_any_payload(body: Any) -> Tuple[Optional[bytes], Optional[str]]:
    """统一兼容提取 OpenAI Images / 多模态聊天返图 / Gemini 原生 / 第三方中转站返回的图片字节或 URL。"""
    if not isinstance(body, dict):
        return None, None

    # 1) OpenAI Images 标准结构: { data: [{ b64_json | url }] }
    data_list = body.get("data")
    if isinstance(data_list, list) and data_list:
        first = data_list[0]
        if isinstance(first, dict):
            b64_val = first.get("b64_json") or first.get("base64") or first.get("image")
            if isinstance(b64_val, str) and b64_val.strip():
                decoded = _decode_b64_image(b64_val)
                if decoded:
                    return decoded, None
            u = str(first.get("url") or first.get("image_url") or "").strip()
            if u.startswith("data:image/"):
                decoded = _decode_b64_image(u)
                if decoded:
                    return decoded, None
            if u.startswith(("http://", "https://")):
                return None, u

    # 2) Gemini 原生结构: { candidates: [{ content: { parts: [{ inlineData | inline_data }] } }] }
    candidates = body.get("candidates")
    if isinstance(candidates, list):
        for cand in candidates:
            if not isinstance(cand, dict):
                continue
            parts = ((cand.get("content") or {}).get("parts")) if isinstance(cand.get("content"), dict) else None
            if isinstance(parts, list):
                for part in parts:
                    if not isinstance(part, dict):
                        continue
                    inline = part.get("inlineData") or part.get("inline_data")
                    if isinstance(inline, dict) and isinstance(inline.get("data"), str):
                        decoded = _decode_b64_image(inline["data"])
                        if decoded:
                            return decoded, None

    # 3) OpenAI Chat Completions 多模态返图结构
    choices = body.get("choices")
    if not isinstance(choices, list) or not choices:
        return None, None
    msg = choices[0].get("message") if isinstance(choices[0], dict) else None
    if not isinstance(msg, dict):
        return None, None

    # 3a) OpenRouter / Gemini 兼容的 message.images 数组
    images = msg.get("images")
    if isinstance(images, list):
        for item in images:
            if isinstance(item, str):
                if item.startswith("data:image/"):
                    decoded = _decode_b64_image(item)
                    if decoded:
                        return decoded, None
                elif item.startswith(("http://", "https://")):
                    return None, item
            elif isinstance(item, dict):
                b64_v = item.get("b64_json") or item.get("data")
                if isinstance(b64_v, str) and b64_v.strip():
                    decoded = _decode_b64_image(b64_v)
                    if decoded:
                        return decoded, None
                url_obj = item.get("image_url") or item
                url_val = str(url_obj.get("url") or "").strip() if isinstance(url_obj, dict) else ""
                if url_val.startswith("data:image/"):
                    decoded = _decode_b64_image(url_val)
                    if decoded:
                        return decoded, None
                elif url_val.startswith(("http://", "https://")):
                    return None, url_val

    content = msg.get("content")
    text_blobs: List[str] = []
    if isinstance(content, str):
        text_blobs.append(content)
    elif isinstance(content, list):
        for part in content:
            if not isinstance(part, dict):
                continue
            ptype = str(part.get("type") or "").lower()
            if ptype in ("image_url", "image", "output_image"):
                url_obj = part.get("image_url") if isinstance(part.get("image_url"), dict) else part
                u = str(url_obj.get("url") or "").strip()
                if u.startswith("data:image/"):
                    decoded = _decode_b64_image(u)
                    if decoded:
                        return decoded, None
                elif u.startswith(("http://", "https://")):
                    return None, u
                b64_part = part.get("b64_json") or part.get("data") or (
                    (part.get("source") or {}).get("data") if isinstance(part.get("source"), dict) else ""
                )
                if isinstance(b64_part, str) and b64_part.strip():
                    decoded = _decode_b64_image(b64_part)
                    if decoded:
                        return decoded, None
            inline = part.get("inline_data") or part.get("inlineData")
            if isinstance(inline, dict) and isinstance(inline.get("data"), str):
                decoded = _decode_b64_image(inline["data"])
                if decoded:
                    return decoded, None
            if isinstance(part.get("text"), str):
                text_blobs.append(part["text"])

    joined = "\n".join(text_blobs)
    return _extract_image_from_text_blob(joined)


def _extract_image_from_text_blob(joined: str) -> Tuple[Optional[bytes], Optional[str]]:
    if not joined:
        return None, None
    m_data = _DATA_URI_IMG_RE.search(joined)
    if m_data:
        decoded = _decode_b64_image(m_data.group(2))
        if decoded:
            return decoded, None
    m_md = _MD_IMG_URL_RE.search(joined)
    if m_md:
        return None, m_md.group(1)
    m_html = re.search(r'<img[^>]+src=["\'](https?://[^"\']+)["\']', joined, re.IGNORECASE)
    if m_html:
        return None, m_html.group(1)
    m_raw = _RAW_IMG_URL_RE.search(joined)
    if m_raw:
        return None, m_raw.group(1)
    return None, None


def _extract_image_from_sse_text(raw_text: str) -> Tuple[Optional[bytes], Optional[str]]:
    """兼容忽略 stream=false、强制返回 SSE 事件流的中转站。"""
    chunks: List[str] = []
    for line in (raw_text or "").splitlines():
        s = line.strip()
        if not s.startswith("data:"):
            continue
        payload = s[5:].strip()
        if not payload or payload == "[DONE]":
            continue
        try:
            obj = json.loads(payload)
        except Exception:
            continue
        raw_b, remote_u = _extract_image_from_any_payload(obj)
        if raw_b is not None or remote_u:
            return raw_b, remote_u
        choices = obj.get("choices") if isinstance(obj, dict) else None
        if isinstance(choices, list) and choices and isinstance(choices[0], dict):
            delta = choices[0].get("delta") or {}
            if isinstance(delta, dict):
                c = delta.get("content")
                if isinstance(c, str):
                    chunks.append(c)
                imgs = delta.get("images")
                if isinstance(imgs, list) and imgs:
                    raw_b, remote_u = _extract_image_from_any_payload({"choices": [{"message": {"images": imgs}}]})
                    if raw_b is not None or remote_u:
                        return raw_b, remote_u
    return _extract_image_from_text_blob("".join(chunks))


def _resolve_openai_size_for_model(model_name: str, requested_size: str) -> str:
    """将通用画幅自动映射为目标模型支持的合法尺寸，避免 OpenAI/中转站因 832x1216 直接报 400。"""
    w, h = _parse_size_wh(requested_size)
    orientation = "portrait" if h > w else ("landscape" if w > h else "square")
    low = (model_name or "").strip().lower()
    if "dall-e-3" in low or "dalle-3" in low:
        return {"portrait": "1024x1792", "landscape": "1792x1024", "square": "1024x1024"}[orientation]
    if "dall-e-2" in low or "dalle-2" in low:
        return "1024x1024"
    if "gpt-image" in low:
        return {"portrait": "1024x1536", "landscape": "1536x1024", "square": "1024x1024"}[orientation]
    return f"{w}x{h}"


def _format_upstream_err(resp: httpx.Response) -> str:
    raw_text = (resp.text or "").strip()
    low_raw = raw_text.lower()
    if resp.status_code in (520, 521, 522, 523, 524) or "invalid or incomplete response to cloudflare" in low_raw:
        if resp.status_code == 524 or "timeout" in low_raw:
            return (
                f"HTTP {resp.status_code}: 上游生图网关响应超时（Cloudflare {resp.status_code}），"
                "请稍后重试或切换更快的生图模型"
            )
        return (
            f"HTTP {resp.status_code}: 上游生图网关连接异常或响应不完整（Cloudflare {resp.status_code}），"
            "请稍后重试或在生图设置中核对接口地址与协议"
        )
    try:
        body = resp.json()
        if isinstance(body, dict):
            err = body.get("error")
            if isinstance(err, dict):
                msg = str(err.get("message") or err.get("detail") or "").strip()
                if msg:
                    return f"HTTP {resp.status_code}: {msg[:240]}"
            elif isinstance(err, str) and err.strip():
                return f"HTTP {resp.status_code}: {err.strip()[:240]}"
            detail = str(body.get("detail") or body.get("message") or "").strip()
            if detail:
                return f"HTTP {resp.status_code}: {detail[:240]}"
    except Exception:
        pass
    if low_raw.startswith(("<!doctype html", "<html")):
        title_m = re.search(r"<title[^>]*>(.*?)</title>", raw_text, re.IGNORECASE | re.DOTALL)
        title = re.sub(r"\s+", " ", title_m.group(1)).strip() if title_m else ""
        if title:
            return f"HTTP {resp.status_code}: 上游返回错误页（{title[:120]}）"
        return f"HTTP {resp.status_code}: 上游返回异常 HTML 页面，请核对生图接口地址与服务状态"
    snippet = re.sub(r"\s+", " ", raw_text)[:220]
    return f"HTTP {resp.status_code}: {snippet}" if snippet else f"HTTP {resp.status_code}"


async def _post_with_retry(
    client: httpx.AsyncClient,
    endpoint: str,
    *,
    json_payload: Dict[str, Any],
    headers: Dict[str, str],
    max_attempts: int = 2,
) -> Tuple[Optional[httpx.Response], Optional[str]]:
    """对上游临时网关抖动（502/503/504/520~524/429 及网络断连）自动退避重试一次。"""
    last_exc_msg = ""
    attempts = max(1, int(max_attempts))
    for attempt in range(attempts):
        try:
            resp = await client.post(endpoint, json=json_payload, headers=headers)
        except (httpx.TimeoutException, httpx.RemoteProtocolError, httpx.ConnectError, httpx.ReadError) as exc:
            last_exc_msg = f"上游生图接口连接超时或中断（{type(exc).__name__}）"
            if attempt < attempts - 1:
                if _RETRY_DELAY_SECONDS > 0:
                    await asyncio.sleep(_RETRY_DELAY_SECONDS)
                continue
            return None, last_exc_msg
        except httpx.RequestError as exc:
            return None, f"上游生图接口请求失败（{exc}）"

        if resp.status_code in _TRANSIENT_UPSTREAM_STATUSES and attempt < attempts - 1:
            if _RETRY_DELAY_SECONDS > 0:
                await asyncio.sleep(_RETRY_DELAY_SECONDS)
            continue
        return resp, None
    return None, last_exc_msg or "上游生图接口请求失败"


async def _call_openai_images(
    client: httpx.AsyncClient,
    *,
    base_url: str,
    headers: Dict[str, str],
    model_name: str,
    prompt: str,
    size: str,
    reference_image: Optional[Tuple[bytes, str]] = None,
) -> Tuple[Optional[bytes], Optional[str], Optional[str], int]:
    """调用 OpenAI /v1/images/generations（支持图生图参考模型优先走 /v1/images/edits 携带当前角色立绘，失败平滑回退），返回 (bytes, url, err_msg, status_code)。"""
    mapped_size = _resolve_openai_size_for_model(model_name, size)

    if reference_image is not None and _supports_openai_image_edits(model_name):
        edit_endpoint = _openai_images_edits_endpoint(base_url)
        ref_bytes, ref_mime = reference_image
        ref_ext = _detect_image_suffix(ref_bytes)
        multipart_headers = {k: v for k, v in headers.items() if k.lower() != "content-type"}
        ref_prompt = (
            "Strictly preserve the exact character identity, face, hairstyle, hair color, eye color, "
            "and current visual design from the provided reference character portrait, and depict them in this new story scene: "
            + prompt
        )
        try:
            edit_resp = await client.post(
                edit_endpoint,
                headers=multipart_headers,
                data={
                    "model": model_name.strip(),
                    "prompt": ref_prompt[:3800],
                    "n": "1",
                    "size": mapped_size,
                },
                files={"image": (f"reference_portrait{ref_ext}", ref_bytes, ref_mime)},
            )
            if edit_resp.status_code < 400:
                try:
                    edit_body = edit_resp.json()
                    raw_b, remote_u = _extract_image_from_any_payload(edit_body)
                except Exception:
                    raw_b, remote_u = _extract_image_from_text_blob(edit_resp.text or "")
                if raw_b is not None or remote_u:
                    return raw_b, remote_u, None, edit_resp.status_code
            elif edit_resp.status_code in (401, 402, 403):
                return None, None, f"生图接口调用失败 ({_format_upstream_err(edit_resp)})", edit_resp.status_code
        except httpx.RequestError:
            pass

    endpoint = _openai_images_endpoint(base_url)
    size_candidates: List[Optional[str]] = [mapped_size]
    if mapped_size != "1024x1024":
        size_candidates.append("1024x1024")
    size_candidates.append(None)

    last_err = ""
    last_status = 0
    for idx, sz in enumerate(size_candidates):
        payload: Dict[str, Any] = {
            "model": model_name.strip(),
            "prompt": prompt,
            "n": 1,
        }
        if sz is not None:
            payload["size"] = sz
        resp, net_err = await _post_with_retry(
            client,
            endpoint,
            json_payload=payload,
            headers=headers,
            max_attempts=2,
        )
        if resp is None:
            return None, None, f"生图接口调用失败 ({net_err or '网络异常'})", 0
        last_status = resp.status_code
        if resp.status_code >= 400:
            last_err = _format_upstream_err(resp)
            err_low = last_err.lower()
            is_size_err = resp.status_code in (400, 422) and any(
                k in err_low for k in ("size", "resolution", "dimension", "width", "height", "aspect")
            )
            if is_size_err and idx < len(size_candidates) - 1:
                continue
            return None, None, f"生图接口调用失败 ({last_err})", last_status

        try:
            body = resp.json()
        except Exception:
            raw_b, remote_u = _extract_image_from_text_blob(resp.text or "")
            if raw_b is not None or remote_u:
                return raw_b, remote_u, None, last_status
            return None, None, "生图接口返回了非 JSON 响应（请检查 Base URL 是否填写正确）", last_status

        raw_b, remote_u = _extract_image_from_any_payload(body)
        if raw_b is not None or remote_u:
            return raw_b, remote_u, None, last_status
        return None, None, "生图接口返回格式异常，未包含有效图片数据", last_status

    return None, None, f"生图接口调用失败 ({last_err})", last_status


async def _call_chat_image(
    client: httpx.AsyncClient,
    *,
    base_url: str,
    api_key: str,
    headers: Dict[str, str],
    model_name: str,
    prompt: str,
    negative_prompt: str,
    size: str,
    reference_image: Optional[Tuple[bytes, str]] = None,
) -> Tuple[Optional[bytes], Optional[str], Optional[str], int]:
    """调用多模态聊天返图接口（支持原生 Gemini :generateContent 与 OpenAI 兼容 /chat/completions，携带当前角色立绘作为视觉参考并自动降级）。"""
    full_prompt = prompt
    if negative_prompt.strip():
        full_prompt = f"{prompt}\nAvoid: {negative_prompt.strip()}"

    ref_b64 = base64.b64encode(reference_image[0]).decode("ascii") if reference_image is not None else ""
    ref_mime = reference_image[1] if reference_image is not None else ""
    ref_instruction = (
        f"Use the attached image as the strict visual identity reference for the character's CURRENT appearance "
        f"(preserve this exact character's face, hairstyle, hair color, eye color, and design from this current portrait, "
        f"while rendering them in a new composition/pose for the story scene below). "
        f"Generate a high-quality illustration (aspect {size}):\n{full_prompt}"
    )
    text_only_instruction = f"Generate a high-quality illustration (aspect {size}) matching this prompt:\n{full_prompt}"

    # 原生 Google Gemini REST 地址直连
    if _is_native_gemini_base(base_url):
        endpoint = _gemini_native_generate_endpoint(base_url, model_name)
        gem_headers = {**_DEFAULT_HTTP_HEADERS, "Content-Type": "application/json"}
        if api_key.strip():
            gem_headers["x-goog-api-key"] = api_key.strip()
        gem_attempts: List[Dict[str, Any]] = []
        if reference_image is not None:
            gem_attempts.append(
                {
                    "contents": [
                        {
                            "role": "user",
                            "parts": [
                                {"inlineData": {"mimeType": ref_mime, "data": ref_b64}},
                                {"text": ref_instruction},
                            ],
                        }
                    ],
                    "generationConfig": {"responseModalities": ["IMAGE", "TEXT"]},
                }
            )
        gem_attempts.append(
            {
                "contents": [
                    {
                        "role": "user",
                        "parts": [{"text": text_only_instruction}],
                    }
                ],
                "generationConfig": {"responseModalities": ["IMAGE", "TEXT"]},
            }
        )
        last_gem_err = ""
        last_gem_status = 0
        for g_idx, gem_payload in enumerate(gem_attempts):
            resp, net_err = await _post_with_retry(
                client,
                endpoint,
                json_payload=gem_payload,
                headers=gem_headers,
                max_attempts=2,
            )
            if resp is None:
                return None, None, f"Gemini 原生生图接口失败 ({net_err or '网络异常'})", 0
            last_gem_status = resp.status_code
            if resp.status_code >= 400:
                last_gem_err = _format_upstream_err(resp)
                if g_idx < len(gem_attempts) - 1 and resp.status_code in (400, 415, 422):
                    continue
                return None, None, f"Gemini 原生生图接口失败 ({last_gem_err})", resp.status_code
            try:
                raw_b, remote_u = _extract_image_from_any_payload(resp.json())
            except Exception:
                raw_b, remote_u = None, None
            if raw_b is not None or remote_u:
                return raw_b, remote_u, None, resp.status_code
            if g_idx < len(gem_attempts) - 1:
                continue
            return None, None, "Gemini 模型未返回图片数据，请确认所选模型支持图像输出", resp.status_code
        return None, None, f"Gemini 原生生图接口失败 ({last_gem_err})", last_gem_status

    endpoint = _openai_chat_endpoint(base_url)
    text_payload: Dict[str, Any] = {
        "model": model_name.strip(),
        "messages": [
            {
                "role": "user",
                "content": f"Generate an illustration matching this prompt (aspect {size}): {full_prompt}",
            }
        ],
        "stream": False,
    }
    multimodal_payload: Optional[Dict[str, Any]] = None
    if reference_image is not None:
        multimodal_payload = {
            "model": model_name.strip(),
            "messages": [
                {
                    "role": "user",
                    "content": [
                        {"type": "image_url", "image_url": {"url": f"data:{ref_mime};base64,{ref_b64}"}},
                        {"type": "text", "text": ref_instruction},
                    ],
                }
            ],
            "stream": False,
        }

    low_m = model_name.strip().lower()
    use_modalities = "gemini" in low_m or "openrouter" in base_url.lower()
    # 优先携带当前立绘多模态请求；若上游拒绝 modalities 或不支持多模态输入则逐级优雅回退
    attempts: List[Dict[str, Any]] = []
    if multimodal_payload is not None:
        if use_modalities:
            attempts.append({**multimodal_payload, "modalities": ["image", "text"]})
        attempts.append(multimodal_payload)
    if use_modalities:
        attempts.append({**text_payload, "modalities": ["image", "text"]})
    attempts.append(text_payload)

    last_err = ""
    last_status = 0
    for idx, payload in enumerate(attempts):
        resp, net_err = await _post_with_retry(
            client,
            endpoint,
            json_payload=payload,
            headers=headers,
            max_attempts=2,
        )
        if resp is None:
            return None, None, f"多模态生图接口失败 ({net_err or '网络异常'})", 0
        last_status = resp.status_code
        if resp.status_code >= 400:
            last_err = _format_upstream_err(resp)
            if idx < len(attempts) - 1 and resp.status_code in (400, 415, 422):
                continue
            return None, None, f"多模态生图接口失败 ({last_err})", last_status

        ctype = (resp.headers.get("content-type") or "").lower()
        if "text/event-stream" in ctype or (resp.text or "").lstrip().startswith("data:"):
            raw_b, remote_u = _extract_image_from_sse_text(resp.text or "")
        else:
            try:
                raw_b, remote_u = _extract_image_from_any_payload(resp.json())
            except Exception:
                raw_b, remote_u = _extract_image_from_text_blob(resp.text or "")

        if raw_b is not None or remote_u:
            return raw_b, remote_u, None, last_status
        if idx < len(attempts) - 1:
            continue
        return (
            None,
            None,
            "多模态生图模型未返回有效图片（请确认所选模型支持出图，或切换协议后重试）",
            last_status,
        )

    return None, None, f"多模态生图接口失败 ({last_err})", last_status


async def render_image_bytes(
    *,
    provider: str,
    base_url: str,
    api_key: str,
    model_name: str,
    prompt: str,
    negative_prompt: str = "",
    size: str = "832x1216",
    sd_steps: int = 24,
    sd_cfg_scale: float = 7.0,
    reference_image: Optional[Tuple[bytes, str]] = None,
) -> Tuple[bytes, str]:
    """第 2 阶段：调用指定协议的生图模型接口，内置当前立绘视觉参考、尺寸自适应、临时错误重试与跨协议容错回退，返回 (图片 bytes, 文件后缀)。"""
    clean_prompt = (prompt or "").strip()
    if not clean_prompt:
        raise ValueError("生图提示词不能为空")

    prov = (provider or "openai").strip().lower()
    headers: Dict[str, str] = {**_DEFAULT_HTTP_HEADERS, "Content-Type": "application/json"}
    if (api_key or "").strip():
        headers["Authorization"] = f"Bearer {api_key.strip()}"

    timeout = httpx.Timeout(connect=15.0, read=180.0, write=30.0, pool=15.0)
    async with httpx.AsyncClient(timeout=timeout, follow_redirects=True) as client:
        raw_bytes: Optional[bytes] = None
        remote_url: Optional[str] = None

        if prov == "sd_webui":
            endpoint = _sd_txt2img_endpoint(base_url)
            w, h = _parse_size_wh(size)
            payload: Dict[str, Any] = {
                "prompt": clean_prompt,
                "negative_prompt": (negative_prompt or "").strip(),
                "width": w,
                "height": h,
                "steps": max(8, min(60, int(sd_steps or 24))),
                "cfg_scale": max(1.0, min(20.0, float(sd_cfg_scale or 7.0))),
            }
            if (model_name or "").strip() and model_name.strip().lower() != "default":
                payload["override_settings"] = {"sd_model_checkpoint": model_name.strip()}
            resp, net_err = await _post_with_retry(
                client,
                endpoint,
                json_payload=payload,
                headers=headers,
                max_attempts=2,
            )
            if resp is None:
                raise RuntimeError(f"SD WebUI 生图失败 ({net_err or '网络异常'})")
            if resp.status_code >= 400:
                raise RuntimeError(f"SD WebUI 生图失败 ({_format_upstream_err(resp)})")
            data = resp.json()
            imgs = data.get("images")
            if not isinstance(imgs, list) or not imgs:
                raise RuntimeError("SD WebUI 未返回图片数据")
            raw_bytes = _decode_b64_image(str(imgs[0]))

        elif prov == "chat_image" or _is_native_gemini_base(base_url):
            raw_bytes, remote_url, err_msg, status_code = await _call_chat_image(
                client,
                base_url=base_url,
                api_key=api_key,
                headers=headers,
                model_name=model_name,
                prompt=clean_prompt,
                negative_prompt=negative_prompt,
                size=size,
                reference_image=reference_image,
            )
            if raw_bytes is None and not remote_url:
                # 若非原生 Gemini 地址且非鉴权/余额错误，自动尝试回退到 /v1/images/generations
                if not _is_native_gemini_base(base_url) and status_code not in (401, 402, 403):
                    fb_bytes, fb_url, _, _ = await _call_openai_images(
                        client,
                        base_url=base_url,
                        headers=headers,
                        model_name=model_name,
                        prompt=clean_prompt,
                        size=size,
                        reference_image=reference_image,
                    )
                    if fb_bytes is not None or fb_url:
                        raw_bytes, remote_url = fb_bytes, fb_url
                if raw_bytes is None and not remote_url:
                    raise RuntimeError(err_msg or "多模态生图模型未返回有效图片")

        else:
            # OpenAI /v1/images/generations 兼容协议（若模型本身是聊天返图模型或接口不支持，则自动容错回退到 chat_image）
            prefers_chat = _suggest_provider_for_model(model_name, fallback="openai") == "chat_image"
            if prefers_chat:
                raw_bytes, remote_url, err_msg, status_code = await _call_chat_image(
                    client,
                    base_url=base_url,
                    api_key=api_key,
                    headers=headers,
                    model_name=model_name,
                    prompt=clean_prompt,
                    negative_prompt=negative_prompt,
                    size=size,
                    reference_image=reference_image,
                )
                if raw_bytes is None and not remote_url and status_code not in (401, 402, 403):
                    raw_bytes, remote_url, err2, _ = await _call_openai_images(
                        client,
                        base_url=base_url,
                        headers=headers,
                        model_name=model_name,
                        prompt=clean_prompt,
                        size=size,
                        reference_image=reference_image,
                    )
                    if raw_bytes is None and not remote_url:
                        raise RuntimeError(err_msg or err2 or "生图接口调用失败")
                elif raw_bytes is None and not remote_url:
                    raise RuntimeError(err_msg or "生图接口调用失败")
            else:
                raw_bytes, remote_url, err_msg, status_code = await _call_openai_images(
                    client,
                    base_url=base_url,
                    headers=headers,
                    model_name=model_name,
                    prompt=clean_prompt,
                    size=size,
                    reference_image=reference_image,
                )
                if raw_bytes is None and not remote_url:
                    if status_code in _PROTOCOL_FALLBACK_STATUSES:
                        fb_bytes, fb_url, _, _ = await _call_chat_image(
                            client,
                            base_url=base_url,
                            api_key=api_key,
                            headers=headers,
                            model_name=model_name,
                            prompt=clean_prompt,
                            negative_prompt=negative_prompt,
                            size=size,
                            reference_image=reference_image,
                        )
                        if fb_bytes is not None or fb_url:
                            raw_bytes, remote_url = fb_bytes, fb_url
                    if raw_bytes is None and not remote_url:
                        raise RuntimeError(err_msg or "生图接口调用失败")

        if raw_bytes is None and remote_url:
            img_resp: Optional[httpx.Response] = None
            last_dl_err = ""
            for dl_attempt in range(2):
                try:
                    img_resp = await client.get(remote_url, headers=_DEFAULT_HTTP_HEADERS)
                    if img_resp.status_code in _TRANSIENT_UPSTREAM_STATUSES and dl_attempt == 0:
                        if _RETRY_DELAY_SECONDS > 0:
                            await asyncio.sleep(_RETRY_DELAY_SECONDS)
                        continue
                    break
                except httpx.RequestError as exc:
                    last_dl_err = str(exc)
                    if dl_attempt == 0 and _RETRY_DELAY_SECONDS > 0:
                        await asyncio.sleep(_RETRY_DELAY_SECONDS)
            if img_resp is None:
                raise RuntimeError(f"拉取生成图片失败（{last_dl_err or '网络中断'}）")
            if img_resp.status_code >= 400 or not img_resp.content:
                raise RuntimeError(f"拉取生成图片失败 (HTTP {img_resp.status_code})")
            raw_bytes = img_resp.content

    if not raw_bytes or len(raw_bytes) < 32:
        raise RuntimeError("生图返回了空图片数据")
    if len(raw_bytes) > 25 * 1024 * 1024:
        raise RuntimeError("生成图片体积超过 25MB 限制")

    suffix = _detect_image_suffix(raw_bytes)
    return raw_bytes, suffix
