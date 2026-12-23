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

import base64
import json
import re
from typing import Any, Dict, List, Optional, Tuple
from urllib.parse import urlparse

import httpx
from sqlalchemy.orm import Session

from ..core.config import get_settings
from ..models.entities import Character, OfficialModel, User
from .llm_client import resolve_llm_credentials

DEFAULT_WRITER_SYSTEM_PROMPT_NATURAL = (
    "You are an expert anime & cinematic visual novel illustrator prompt engineer.\n"
    "Read the character appearance anchor, scene context, and latest story moment, then output ONE concise, vivid English image-generation prompt (60~140 words).\n"
    "Include: subject appearance & outfit (strictly honoring the appearance anchor), pose/action, facial expression, camera framing, environment details, lighting, and atmosphere.\n"
    "Rules: Output ONLY the final English prompt text. No markdown, no quotes, no commentary, no Chinese explanation."
)

DEFAULT_WRITER_SYSTEM_PROMPT_TAGS = (
    "You are an expert Danbooru / Stable Diffusion / NovelAI anime prompt tagger.\n"
    "Convert the character appearance anchor, scene context, and latest story moment into a clean comma-separated English tag list (25~50 tags).\n"
    "Order: subject count & character appearance tags, outfit, expression & pose, interaction/action, background & setting, lighting & camera angle.\n"
    "Rules: Output ONLY comma-separated English tags. No explanations, no quotes, no markdown."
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
    "sdSteps": 24,
    "sdCfgScale": 7.0,
    "characterAppearances": {},
}

_THINK_BLOCK_RE = re.compile(
    r"<(?:think|thinking|thought|reasoning)\b[^>]*>[\s\S]*?</(?:think|thinking|thought|reasoning)>",
    re.IGNORECASE,
)
_THINK_UNCLOSED_RE = re.compile(
    r"<(?:think|thinking|thought|reasoning)\b[^>]*>[\s\S]*$",
    re.IGNORECASE,
)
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


def _clean_prompt_output(raw: str) -> str:
    text = (raw or "").strip()
    if not text:
        return ""
    text = _THINK_BLOCK_RE.sub("", text)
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


async def compose_story_image_prompt(
    *,
    db: Session,
    user: User,
    character: Optional[Character],
    scene_excerpt: str,
    status_data: Optional[Dict[str, Any]] = None,
    extra_instruction: str = "",
    cfg_override: Optional[Dict[str, Any]] = None,
) -> Dict[str, str]:
    """第 1 阶段：调用独立写词模块，根据当前剧情 + 角色外貌锚点生成可直接喂给生图模型的提示词。"""
    cfg = cfg_override if cfg_override is not None else normalize_image_gen_config(
        getattr(user, "image_gen_config_json", "{}")
    )
    appearance = resolve_character_appearance(user, character)
    style_prefix = str(cfg.get("stylePrefix") or "").strip()
    negative_prompt = str(cfg.get("negativePrompt") or "").strip()
    prompt_format = cfg.get("promptFormat") or "natural"

    custom_sys = str(cfg.get("promptWriterSystemPrompt") or "").strip()
    sys_prompt = custom_sys or (
        DEFAULT_WRITER_SYSTEM_PROMPT_TAGS
        if prompt_format == "tags"
        else DEFAULT_WRITER_SYSTEM_PROMPT_NATURAL
    )

    char_name = character.name if character else "anime character"
    char_title = character.title if character else ""
    char_persona = (character.system_persona[:360] if character and character.system_persona else "")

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
    if appearance:
        user_parts.append(f"Fixed Character Appearance Anchor (MUST preserve): {appearance}")
    elif char_persona:
        user_parts.append(f"Character Persona Reference: {char_persona}")
    if status_bits:
        user_parts.append("Scene Metadata: " + " | ".join(status_bits))
    if scene_excerpt.strip():
        user_parts.append("Latest Story Scene:\n" + scene_excerpt.strip()[:1400])
    if extra_instruction.strip():
        user_parts.append("User Extra Visual Direction: " + extra_instruction.strip()[:300])

    creds = _resolve_writer_credentials(db, user, cfg)
    generated = ""
    source = "fallback"

    if creds is not None:
        base_url, api_key, model = creds
        messages = [
            {"role": "system", "content": sys_prompt},
            {"role": "user", "content": "\n\n".join(user_parts)},
        ]
        # 释放可能持有的 SQLite 读事务，防止阻塞写操作
        try:
            db.rollback()
        except Exception:
            pass
        try:
            endpoint = _openai_chat_endpoint(base_url)
            headers: Dict[str, str] = {"Content-Type": "application/json"}
            if api_key.strip():
                headers["Authorization"] = f"Bearer {api_key.strip()}"
            payload: Dict[str, Any] = {
                "model": model.strip(),
                "messages": messages,
                "temperature": 0.75,
                "max_tokens": 360,
                "stream": False,
            }
            timeout = httpx.Timeout(connect=12.0, read=45.0, write=15.0, pool=10.0)
            async with httpx.AsyncClient(timeout=timeout, follow_redirects=True) as client:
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
                    source = f"llm:{model}"
        except Exception:
            generated = ""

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
    parsed = urlparse(clean)
    if parsed.scheme not in ("http", "https") or not parsed.netloc:
        raise ValueError("无效的生图接口地址，请填写以 http:// 或 https:// 开头的 URL")
    return clean


def _openai_images_endpoint(base_url: str) -> str:
    clean = _validate_upstream_http_url(base_url)
    if clean.endswith("/images/generations"):
        return clean
    if clean.endswith("/v1") or clean.endswith("/v1beta/openai"):
        return f"{clean}/images/generations"
    return f"{clean}/v1/images/generations"


def _openai_chat_endpoint(base_url: str) -> str:
    clean = _validate_upstream_http_url(base_url)
    if clean.endswith("/chat/completions"):
        return clean
    if clean.endswith("/v1") or clean.endswith("/v1beta/openai"):
        return f"{clean}/chat/completions"
    return f"{clean}/v1/chat/completions"


def _sd_txt2img_endpoint(base_url: str) -> str:
    clean = _validate_upstream_http_url(base_url)
    if clean.endswith("/sdapi/v1/txt2img"):
        return clean
    return f"{clean}/sdapi/v1/txt2img"


def _extract_chat_image_payload(body: Dict[str, Any]) -> Tuple[Optional[bytes], Optional[str]]:
    """兼容从 /v1/chat/completions 多模态返回中提取 base64 或图片 URL。"""
    choices = body.get("choices")
    if not isinstance(choices, list) or not choices:
        return None, None
    msg = choices[0].get("message") if isinstance(choices[0], dict) else None
    if not isinstance(msg, dict):
        return None, None

    # 1) OpenRouter / Gemini 兼容的 message.images 数组
    images = msg.get("images")
    if isinstance(images, list):
        for item in images:
            if isinstance(item, dict):
                url_obj = item.get("image_url") or item
                url_val = str(url_obj.get("url") or "").strip() if isinstance(url_obj, dict) else ""
                if url_val.startswith("data:image/"):
                    m = _DATA_URI_IMG_RE.search(url_val)
                    if m:
                        return base64.b64decode(re.sub(r"\s+", "", m.group(2))), None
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
            if part.get("type") == "image_url":
                u = str((part.get("image_url") or {}).get("url") or "").strip()
                if u.startswith("data:image/"):
                    m = _DATA_URI_IMG_RE.search(u)
                    if m:
                        return base64.b64decode(re.sub(r"\s+", "", m.group(2))), None
                elif u.startswith(("http://", "https://")):
                    return None, u
            if isinstance(part.get("text"), str):
                text_blobs.append(part["text"])

    joined = "\n".join(text_blobs)
    m_data = _DATA_URI_IMG_RE.search(joined)
    if m_data:
        return base64.b64decode(re.sub(r"\s+", "", m_data.group(2))), None
    m_md = _MD_IMG_URL_RE.search(joined)
    if m_md:
        return None, m_md.group(1)
    m_raw = _RAW_IMG_URL_RE.search(joined)
    if m_raw:
        return None, m_raw.group(1)
    return None, None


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
) -> Tuple[bytes, str]:
    """第 2 阶段：调用指定协议的生图模型接口，返回 (图片二进制 bytes, 文件后缀)。"""
    clean_prompt = (prompt or "").strip()
    if not clean_prompt:
        raise ValueError("生图提示词不能为空")

    prov = (provider or "openai").strip().lower()
    headers: Dict[str, str] = {"Content-Type": "application/json"}
    if (api_key or "").strip():
        headers["Authorization"] = f"Bearer {api_key.strip()}"

    timeout = httpx.Timeout(connect=15.0, read=120.0, write=30.0, pool=15.0)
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
            resp = await client.post(endpoint, json=payload, headers=headers)
            if resp.status_code >= 400:
                raise RuntimeError(f"SD WebUI 生图失败 ({resp.status_code}): {resp.text[:240]}")
            data = resp.json()
            imgs = data.get("images")
            if not isinstance(imgs, list) or not imgs:
                raise RuntimeError("SD WebUI 未返回图片数据")
            b64_str = str(imgs[0]).split(",", 1)[-1]
            raw_bytes = base64.b64decode(b64_str)

        elif prov == "chat_image":
            endpoint = _openai_chat_endpoint(base_url)
            full_prompt = clean_prompt
            if negative_prompt.strip():
                full_prompt = f"{clean_prompt}\nAvoid: {negative_prompt.strip()}"
            payload = {
                "model": model_name.strip(),
                "messages": [
                    {
                        "role": "user",
                        "content": f"Generate an illustration matching this prompt (aspect {size}): {full_prompt}",
                    }
                ],
                "stream": False,
            }
            resp = await client.post(endpoint, json=payload, headers=headers)
            if resp.status_code >= 400:
                raise RuntimeError(f"多模态生图接口失败 ({resp.status_code}): {resp.text[:240]}")
            raw_bytes, remote_url = _extract_chat_image_payload(resp.json())
            if raw_bytes is None and not remote_url:
                raise RuntimeError("多模态生图模型未返回有效图片（请确认该模型支持出图或切换为 OpenAI Images 协议）")

        else:
            # 默认 OpenAI /v1/images/generations 兼容协议（Flux / gpt-image-1 / DALL-E 3 / 硅基流动 / CogView）
            endpoint = _openai_images_endpoint(base_url)
            payload = {
                "model": model_name.strip(),
                "prompt": clean_prompt,
                "n": 1,
                "size": size or "1024x1024",
            }
            # 某些模型支持 response_format=b64_json，但也兼容直接返回 url
            resp = await client.post(endpoint, json=payload, headers=headers)
            if resp.status_code >= 400:
                raise RuntimeError(f"生图接口调用失败 ({resp.status_code}): {resp.text[:240]}")
            body = resp.json()
            items = body.get("data")
            if not isinstance(items, list) or not items or not isinstance(items[0], dict):
                raise RuntimeError("生图接口返回格式异常，缺少 data 图片条目")
            first = items[0]
            if first.get("b64_json"):
                raw_bytes = base64.b64decode(str(first["b64_json"]))
            elif first.get("url"):
                remote_url = str(first["url"]).strip()
            else:
                raise RuntimeError("生图接口未返回 b64_json 或 url")

        if raw_bytes is None and remote_url:
            img_resp = await client.get(remote_url)
            if img_resp.status_code >= 400 or not img_resp.content:
                raise RuntimeError(f"拉取生成图片失败 ({img_resp.status_code})")
            raw_bytes = img_resp.content

    if not raw_bytes or len(raw_bytes) < 32:
        raise RuntimeError("生图返回了空图片数据")
    if len(raw_bytes) > 25 * 1024 * 1024:
        raise RuntimeError("生成图片体积超过 25MB 限制")

    suffix = _detect_image_suffix(raw_bytes)
    return raw_bytes, suffix
