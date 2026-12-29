import asyncio
import json
import random
from typing import Any, AsyncGenerator, Dict, List, Optional
import httpx
from . import chatgpt_plan, gemini_plan
from .native_llm import merge_token_usage, native_request, native_chunk, token_count
from ..core.config import get_settings
from ..engine.model_context import estimate_messages_tokens, estimate_text_tokens
from ..engine.preset_engine import is_suspicious_system_prefill
from ..models.entities import OfficialModel, User

# 模块级上游大模型长连接池（按事件循环隔离，避免高并发反复 TCP/TLS 握手）
_shared_http_client: Optional[httpx.AsyncClient] = None
_shared_http_loop: Optional[asyncio.AbstractEventLoop] = None


def get_shared_http_client() -> httpx.AsyncClient:
    """获取当前事件循环绑定的复用 AsyncClient 连接池。"""
    global _shared_http_client, _shared_http_loop
    loop = asyncio.get_running_loop()
    if (
        _shared_http_client is None
        or _shared_http_client.is_closed
        or _shared_http_loop is not loop
    ):
        _shared_http_client = httpx.AsyncClient(
            timeout=httpx.Timeout(120.0, connect=15.0),
            limits=httpx.Limits(
                max_connections=200,
                max_keepalive_connections=60,
                keepalive_expiry=45.0,
            ),
        )
        _shared_http_loop = loop
    return _shared_http_client


async def close_shared_http_client() -> None:
    """应用关闭时优雅释放上游长连接池。"""
    global _shared_http_client, _shared_http_loop
    client = _shared_http_client
    _shared_http_client = None
    _shared_http_loop = None
    if client is not None and not client.is_closed:
        try:
            await client.aclose()
        except Exception:
            pass


def _wrap_ephemeral_cache_block(text: str) -> List[Dict[str, Any]]:
    return [
        {
            "type": "text",
            "text": text,
            "cache_control": {"type": "ephemeral"},
        }
    ]


def prepare_cache_aware_payload(
    *,
    messages: List[Dict[str, str]],
    model: str,
    base_url: str,
    temperature: float,
    sampling: Optional[Dict[str, Any]] = None,
) -> tuple[Dict[str, Any], Dict[str, str]]:
    """根据上游模型与 API 协议自动注入厂商级 KV-Cache 优化参数与预设采样参数：
    - Anthropic / Claude（含 OpenRouter 透传）：
      断点 1 置于 messages[0] 静态系统前缀结尾；
      断点 2 置于动态区之前的倒数第 2 条历史消息，锁定整段 Append-Only 对话历史。
    - 角色映射兼容：若开启 squash_mid_system 或上游模型不支持对话中间插 system（如部分 Gemini 接口），
      自动将非首条 system 降级为 user 并包裹 [System Note] 标签。
    - OpenRouter：附带站点标识与路由粘性兼容参数，避免多节点漂移丢失缓存。
    - OpenAI / DeepSeek / Moonshot / Gemini：保持标准稳定前缀，原生触发自动前缀缓存。
    """
    m_lower = (model or "").lower()
    url_lower = (base_url or "").lower()
    is_claude = "claude" in m_lower
    is_gemini = "gemini" in m_lower
    is_openrouter = "openrouter.ai" in url_lower
    samp = sampling if isinstance(sampling, dict) else {}
    squash_mid_system = bool(samp.get("squash_mid_system", False)) or is_gemini

    out_messages: List[Dict[str, Any]] = []
    for idx, m in enumerate(messages):
        item = dict(m)
        if idx > 0 and squash_mid_system and item.get("role") == "system":
            note_body = str(item.get("content") or "").strip()
            if not note_body:
                continue
            # 合并相邻被降级的 [System Note]（以及相邻重复系统提示），避免给 Gemini/反代发出连续 4~8 条孤立 user 轮次破坏对话节奏
            if (
                out_messages
                and out_messages[-1].get("role") == "user"
                and str(out_messages[-1].get("content") or "").startswith("[System Note]\n")
            ):
                prev_content = str(out_messages[-1]["content"])
                if note_body not in prev_content:
                    out_messages[-1]["content"] = f"{prev_content}\n\n{note_body}"
                continue
            item["role"] = "user"
            item["content"] = f"[System Note]\n{note_body}"
        out_messages.append(item)
    extra_headers: Dict[str, str] = {}

    if is_claude and out_messages:
        # 断点 1：静态系统前缀（人设 + 静态常驻世界书 + 固定输出协议）
        if out_messages[0].get("role") == "system":
            out_messages[0]["content"] = _wrap_ephemeral_cache_block(
                str(out_messages[0].get("content") or "")
            )

        # 断点 2：锁定历史对话稳定尾部（跳过末尾动态 system / 降级 [System Note]、末尾 prefill 与最新用户消息）
        def _is_sys_or_note(msg: Dict[str, Any]) -> bool:
            r = msg.get("role")
            if r == "system":
                return True
            if r == "user":
                c = msg.get("content")
                return isinstance(c, str) and c.startswith("[System Note]\n")
            return False

        hist_tail_idx = len(out_messages) - 1
        while hist_tail_idx >= 1 and out_messages[hist_tail_idx].get("role") == "assistant":
            # 若末尾为尾部 assistant prefill（后面没有 user），先跳过它
            if any(m.get("role") == "user" for m in out_messages[:hist_tail_idx]):
                hist_tail_idx -= 1
            else:
                break
        while hist_tail_idx >= 1 and _is_sys_or_note(out_messages[hist_tail_idx]):
            hist_tail_idx -= 1
        # 再退回一条（跳过最新真实 user 发言，落到上一轮稳定历史消息上）
        hist_tail_idx -= 1
        while hist_tail_idx >= 1 and _is_sys_or_note(out_messages[hist_tail_idx]):
            hist_tail_idx -= 1
        if hist_tail_idx >= 2:
            out_messages[hist_tail_idx]["content"] = _wrap_ephemeral_cache_block(
                str(out_messages[hist_tail_idx].get("content") or "")
            )

    use_stream = samp.get("stream") is not False
    payload: Dict[str, Any] = {
        "model": model,
        "messages": out_messages,
        "temperature": temperature,
        "stream": use_stream,
    }
    if use_stream:
        payload["stream_options"] = {"include_usage": True}

    # 注入原生思考档位控制（遵循标准 reasoning_effort 协议，自动清理冲突值）
    thinking_mode = str(samp.get("thinking_mode") or "follow").strip().lower()
    reasoning_effort = str(samp.get("reasoning_effort") or "").strip().lower()
    if thinking_mode == "disable":
        payload["reasoning_effort"] = "none"
    elif thinking_mode == "control" and reasoning_effort in ("none", "minimal", "low", "medium", "high", "xhigh"):
        payload["reasoning_effort"] = reasoning_effort
    elif thinking_mode == "follow" and reasoning_effort in ("minimal", "low", "medium", "high", "xhigh"):
        payload["reasoning_effort"] = reasoning_effort

    # 注入预设采样参数包（仅透传有效非默认值，避免部分中转/上游拒绝未知字段）
    if samp.get("top_p") is not None and 0 < float(samp["top_p"]) < 1.0:
        payload["top_p"] = float(samp["top_p"])
    if samp.get("max_tokens") is not None and int(samp["max_tokens"]) >= 128:
        payload["max_tokens"] = int(samp["max_tokens"])
    if samp.get("frequency_penalty") is not None and float(samp["frequency_penalty"]) != 0.0:
        payload["frequency_penalty"] = float(samp["frequency_penalty"])
    if samp.get("presence_penalty") is not None and float(samp["presence_penalty"]) != 0.0:
        payload["presence_penalty"] = float(samp["presence_penalty"])
    if samp.get("top_k") is not None and int(samp["top_k"]) > 0:
        payload["top_k"] = int(samp["top_k"])
    if samp.get("min_p") is not None and float(samp["min_p"]) > 0.0:
        payload["min_p"] = float(samp["min_p"])

    # 插件安全扩展参数（仅透传白名单字段，兼容预设 thinkingBudget 与插件 extra_body.thinking_budget）
    is_regenerate = bool(samp.get("_is_regenerate", False))
    extra_body = samp.get("extra_body")
    if isinstance(extra_body, dict):
        if extra_body.get("seed") is not None and not is_regenerate:
            payload["seed"] = int(extra_body["seed"])
        if extra_body.get("repetition_penalty") is not None:
            payload["repetition_penalty"] = float(extra_body["repetition_penalty"])
        if extra_body.get("thinking_budget") is not None:
            payload["thinking_budget"] = int(extra_body["thinking_budget"])
    if "thinking_budget" not in payload and samp.get("thinkingBudget") is not None:
        try:
            tb_val = int(samp["thinkingBudget"])
            if tb_val >= 0:
                payload["thinking_budget"] = tb_val
        except (TypeError, ValueError):
            pass

    # 插件尾部预填充（Assistant Prefill）：在末位不是 assistant 时自动追加预填充引导句（过滤误抓的系统状态块）
    prefill_text = str(samp.get("assistant_prefill") or "")
    if (
        prefill_text.strip()
        and not is_suspicious_system_prefill(prefill_text)
        and (not out_messages or out_messages[-1].get("role") != "assistant")
    ):
        out_messages.append({"role": "assistant", "content": prefill_text})

    # 插件会话编号（SESSION-ID：固定保留前缀缓存 / 每轮随机防粘性路由）
    session_id = str(samp.get("session_id") or "").strip()
    if session_id:
        extra_headers["X-Session-Id"] = session_id
    if is_regenerate:
        # 连续重生成时告知中间代理/CDN 禁用响应缓存，防止命中上一分支的思考与输出缓存
        extra_headers["Cache-Control"] = "no-cache"

    if is_openrouter:
        extra_headers["HTTP-Referer"] = "https://tavern.moyubooks.icu"
        extra_headers["X-Title"] = "Moyu Tavern"
        payload["provider"] = {"allow_fallbacks": True}

    return payload, extra_headers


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


def _extract_usage_from_chunk(chunk_obj: Dict[str, Any], counters=None) -> Optional[Dict[str, Any]]:
    usage = chunk_obj.get("usage")
    if not isinstance(usage, dict):
        return None
    result = counters if counters is not None else {}
    details = usage.get("prompt_tokens_details")
    merge_token_usage(
        result,
        prompt=token_count(usage.get("prompt_tokens"), usage.get("input_tokens")),
        completion=token_count(usage.get("completion_tokens"), usage.get("output_tokens")),
        cached=token_count(usage.get("prompt_cache_hit_tokens"), usage.get("cache_read_input_tokens"),
                           usage.get("cached_tokens"), details.get("cached_tokens") if isinstance(details, dict) else None),
    )
    return result or None


async def stream_llm_completion(
    messages: List[Dict[str, str]],
    temperature: float = 0.85,
    sampling: Optional[Dict[str, Any]] = None,
    user: Optional[User] = None,
    official_model: Optional[OfficialModel] = None,
    usage_out: Optional[Dict[str, Any]] = None,
    on_payload=None,
    char_name: str = "酒馆主理人",
    default_location: str = "酒馆吧台前",
) -> AsyncGenerator[str, None]:
    """调用任何 OpenAI 兼容 /chat/completions 流式接口；支持官方自带模型与实时缓存命中 Token 统计。"""
    plan = chatgpt_plan.for_user(user)
    if plan:
        if official_model is not None:
            raise RuntimeError("订阅通道与付费模型冲突，已停止生成")
        inner = chatgpt_plan.stream(plan, messages, usage_out, on_payload, sampling=sampling)
        try:
            async for delta in inner:
                yield delta
        finally:
            await inner.aclose()
        return
    gemini = gemini_plan.for_user(user)
    if gemini:
        if official_model is not None:
            raise RuntimeError("订阅通道与付费模型冲突，已停止生成")
        inner = gemini_plan.stream(gemini, messages, usage_out, on_payload, sampling=sampling)
        try:
            async for delta in inner:
                yield delta
        finally:
            await inner.aclose()
        return
    if official_model is not None:
        base_url = (official_model.base_url or "").strip().rstrip("/")
        api_key = (official_model.api_key or "").strip()
        model = (official_model.model_name or "").strip()
    else:
        base_url, api_key, model = resolve_llm_credentials(user)

    if not api_key:
        fallback_text = (
            f"*{char_name}轻轻放下手中的杯盏，迎着柔和的灯光望向你，嘴角浮现一抹温和的笑意。*\n\n"
            "「我已经连上你的独立酒馆后端啦！目前尚未填写上游大模型 API Key，所以这是后端引擎自动生成的联调演示回复。」\n\n"
            "*她指了指设置面板的方向，眼神里带着几分期待。*\n\n"
            "「只要在管理后台或个人模型设置里填入兼容接口密钥，我就能真正开始推演我们的故事了。」\n"
            f'<status>{{"timeText":"深夜 · 联调就绪","location":"{default_location}","mood":"期待 · 愉悦","affinity":72,"innerThought":"“独立后端通道已经畅通无阻了呢。”"}}</status>'
        )
        if usage_out is not None:
            usage_out["is_demo"] = True
            est_prompt = estimate_messages_tokens(messages)
            est_comp = estimate_text_tokens(fallback_text)
            # 当存在多轮对话时模拟静态前缀缓存命中，便于端到端核验账单展示
            est_cached = int(est_prompt * 0.6) if len(messages) >= 3 else 0
            usage_out.update(
                {
                    "prompt_tokens": est_prompt,
                    "cached_tokens": est_cached,
                    "completion_tokens": est_comp,
                }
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
    payload, extra_headers = prepare_cache_aware_payload(
        messages=messages,
        model=model,
        base_url=base_url,
        temperature=temperature,
        sampling=sampling,
    )
    headers = {
        "Authorization": f"Bearer {api_key}",
        "Content-Type": "application/json",
        **extra_headers,
    }

    native = native_request(base_url, model, api_key, messages, sampling, temperature)
    if native:
        protocol, endpoint, headers, payload = native
    if on_payload is not None:
        on_payload(payload)
    counters = usage_out if usage_out is not None else {}

    client = get_shared_http_client()
    max_connect_attempts = 3
    thinking_fallback_step = 0
    for attempt in range(max_connect_attempts):
        emitted_any = False
        try:
            if not native and payload.get("stream") is False:
                resp = await client.post(endpoint, headers=headers, json=payload)
                resp.raise_for_status()
                body_obj = resp.json()
                if not isinstance(body_obj, dict):
                    raise RuntimeError("上游模型非流式响应格式无效")
                if body_obj.get("error") is not None:
                    raise RuntimeError("上游模型非流式请求失败")
                _extract_usage_from_chunk(body_obj, counters)
                choices = body_obj.get("choices") or []
                if choices and isinstance(choices[0], dict):
                    choice0 = choices[0]
                    finish_reason = choice0.get("finish_reason")
                    if finish_reason:
                        counters["finish_reason"] = str(finish_reason)
                    msg = choice0.get("message")
                    if isinstance(msg, dict):
                        reasoning = msg.get("reasoning_content")
                        if reasoning:
                            emitted_any = True
                            yield f"<think>{reasoning}</think>"
                        content = msg.get("content")
                        if content:
                            emitted_any = True
                            yield str(content)
                return

            async with client.stream("POST", endpoint, headers=headers, json=payload) as resp:
                resp.raise_for_status()
                in_reasoning = False
                async for line in resp.aiter_lines():
                    if not line or not line.startswith("data:"):
                        continue
                    data_str = line[5:].strip()
                    if data_str == "[DONE]":
                        break
                    if native:
                        try:
                            native_obj = json.loads(data_str)
                        except json.JSONDecodeError:
                            continue
                        content = native_chunk(protocol, native_obj, counters)
                        if content:
                            emitted_any = True
                            yield content
                        continue
                    try:
                        chunk_obj = json.loads(data_str)
                    except json.JSONDecodeError:
                        continue
                    if not isinstance(chunk_obj, dict):
                        continue
                    choices = chunk_obj.get("choices") or []
                    if chunk_obj.get("error") is not None or any(
                        str(choice.get("finish_reason")).strip().lower() == "error"
                        for choice in (chunk_obj, *choices) if isinstance(choice, dict)
                    ):
                        raise RuntimeError("上游模型流式请求失败")
                    _extract_usage_from_chunk(chunk_obj, counters)
                    if not choices or not isinstance(choices[0], dict):
                        continue
                    choice0 = choices[0]
                    finish_reason = choice0.get("finish_reason")
                    if finish_reason:
                        counters["finish_reason"] = str(finish_reason)
                    delta = choice0.get("delta")
                    if not isinstance(delta, dict):
                        continue
                    # 兼容 DeepSeek R1 / 思考模型 reasoning_content：合并为单对完整 <think>...</think>，杜绝逐字碎片标签
                    reasoning = delta.get("reasoning_content")
                    if reasoning:
                        emitted_any = True
                        if not in_reasoning:
                            in_reasoning = True
                            yield "<think>"
                        yield str(reasoning)
                    content = delta.get("content")
                    if content:
                        emitted_any = True
                        if in_reasoning:
                            in_reasoning = False
                            yield "</think>"
                        yield str(content)
                if in_reasoning:
                    in_reasoning = False
                    yield "</think>"
            return
        except httpx.HTTPStatusError as exc:
            # 兼容不支持 xhigh / reasoning_effort / thinking_budget 的上游模型或中转站：零输出前平滑降级重试
            code = exc.response.status_code if exc.response is not None else 0
            has_thinking_fields = (
                "reasoning_effort" in payload or "thinking_budget" in payload
            )
            if (
                not emitted_any
                and not native
                and code in (400, 422)
                and has_thinking_fields
                and thinking_fallback_step < 2
                and attempt < max_connect_attempts - 1
            ):
                thinking_fallback_step += 1
                if payload.get("reasoning_effort") == "xhigh" and thinking_fallback_step == 1:
                    payload = {**payload, "reasoning_effort": "high"}
                else:
                    payload = {
                        k: v
                        for k, v in payload.items()
                        if k not in ("reasoning_effort", "thinking_budget")
                    }
                if on_payload is not None:
                    on_payload(payload)
                continue
            raise
        except (httpx.ConnectError, httpx.ConnectTimeout):
            if emitted_any or attempt >= max_connect_attempts - 1:
                raise
            await asyncio.sleep(0.25 * (2 ** attempt) + random.uniform(0.0, 0.15))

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

    client = get_shared_http_client()
    resp = await client.post(endpoint, headers=headers, data=data, files=files, timeout=45.0)
    resp.raise_for_status()
    body = resp.json()
    return str(body.get("text") or "").strip() or "（未识别出清晰语音内容）"
