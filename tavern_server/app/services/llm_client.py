import asyncio
import json
from typing import AsyncGenerator, Dict, List, Optional
import httpx
from ..core.config import get_settings
from ..models.entities import User


def resolve_llm_credentials(user: Optional[User] = None) -> tuple[str, str, str]:
    settings = get_settings()
    base_url = (
        (user.custom_llm_base_url.strip() if user and user.custom_llm_base_url else "")
        or settings.llm_base_url.strip()
    ).rstrip("/")
    api_key = (
        (user.custom_llm_api_key.strip() if user and user.custom_llm_api_key else "")
        or settings.llm_api_key.strip()
    )
    model = (
        (user.custom_llm_model.strip() if user and user.custom_llm_model else "")
        or settings.llm_model.strip()
    )
    return base_url, api_key, model


async def stream_llm_completion(
    messages: List[Dict[str, str]],
    temperature: float = 0.85,
    user: Optional[User] = None,
    char_name: str = "酒馆主理人",
    default_location: str = "酒馆吧台前",
) -> AsyncGenerator[str, None]:
    """调用任何 OpenAI 兼容 /chat/completions 流式接口；若尚未配置 API Key，则提供平滑内置演练回复。"""
    base_url, api_key, model = resolve_llm_credentials(user)

    if not api_key:
        fallback_text = (
            f"*{char_name}轻轻放下手中的杯盏，迎着柔和的灯光望向你，嘴角浮现一抹温和的笑意。*\n\n"
            "「我已经连上你的独立酒馆后端啦！目前服务器尚未填写大模型 API Key，所以这是后端引擎自动生成的联调演示回复。」\n\n"
            "*她指了指设置面板的方向，眼神里带着几分期待。*\n\n"
            "「只要在服务端 `.env` 或个人模型设置里填入 DeepSeek / OpenAI 兼容接口密钥，我就能真正开始推演我们的故事了。」\n"
            f'<status>{{"timeText":"深夜 · 联调就绪","location":"{default_location}","mood":"期待 · 愉悦","affinity":72,"innerThought":"“独立后端通道已经畅通无阻了呢。”"}}</status>'
        )
        for i in range(0, len(fallback_text), 4):
            await asyncio.sleep(0.015)
            yield fallback_text[i : i + 4]
        return

    endpoint = (
        base_url
        if base_url.endswith("/chat/completions")
        else f"{base_url}/chat/completions"
    )
    headers = {
        "Authorization": f"Bearer {api_key}",
        "Content-Type": "application/json",
    }
    payload = {
        "model": model,
        "messages": messages,
        "temperature": temperature,
        "stream": True,
    }

    async with httpx.AsyncClient(timeout=httpx.Timeout(120.0, connect=15.0)) as client:
        async with client.stream("POST", endpoint, headers=headers, json=payload) as resp:
            resp.raise_for_status()
            async for line in resp.aiter_lines():
                if not line or not line.startswith("data:"):
                    continue
                data_str = line[5:].strip()
                if data_str == "[DONE]":
                    break
                try:
                    chunk_obj = json.loads(data_str)
                    choices = chunk_obj.get("choices") or []
                    if not choices:
                        continue
                    delta = choices[0].get("delta") or {}
                    # 兼容 DeepSeek R1 reasoning_content 包裹进 <think>
                    reasoning = delta.get("reasoning_content")
                    if reasoning:
                        yield f"<think>{reasoning}</think>"
                    content = delta.get("content")
                    if content:
                        yield str(content)
                except Exception:
                    continue


async def transcribe_voice_bytes(
    audio_bytes: bytes,
    filename: str = "voice.m4a",
    user: Optional[User] = None,
) -> str:
    """调用 OpenAI 兼容 /audio/transcriptions 接口将用户录音转为文本。"""
    settings = get_settings()
    base_url = (settings.asr_base_url.strip() or settings.llm_base_url.strip()).rstrip("/")
    api_key = (
        settings.asr_api_key.strip()
        or (user.custom_llm_api_key.strip() if user and user.custom_llm_api_key else "")
        or settings.llm_api_key.strip()
    )
    if not api_key:
        return "（语音消息：后端尚未配置 ASR 密钥，已按语音互动送达）"

    endpoint = (
        base_url
        if base_url.endswith("/audio/transcriptions")
        else f"{base_url}/audio/transcriptions"
    )
    headers = {"Authorization": f"Bearer {api_key}"}
    files = {"file": (filename, audio_bytes, "audio/mp4")}
    data = {"model": settings.asr_model}

    async with httpx.AsyncClient(timeout=45.0) as client:
        resp = await client.post(endpoint, headers=headers, data=data, files=files)
        resp.raise_for_status()
        body = resp.json()
        return str(body.get("text") or "").strip() or "（未识别出清晰语音内容）"
