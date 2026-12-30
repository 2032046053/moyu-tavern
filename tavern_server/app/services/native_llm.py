from urllib.parse import quote, urlsplit

from ..engine.preset_engine import is_suspicious_system_prefill

DEFAULT_GEMINI_SAFETY_SETTINGS = [
    {"category": "HARM_CATEGORY_HARASSMENT", "threshold": "BLOCK_NONE"},
    {"category": "HARM_CATEGORY_HATE_SPEECH", "threshold": "BLOCK_NONE"},
    {"category": "HARM_CATEGORY_SEXUALLY_EXPLICIT", "threshold": "BLOCK_NONE"},
    {"category": "HARM_CATEGORY_DANGEROUS_CONTENT", "threshold": "BLOCK_NONE"},
]


class UpstreamStreamError(RuntimeError):
    """上游在流式/非流式响应体中内嵌的错误（保留原始 message / tip / code / status 以便精准分类与脱敏）。"""

    def __init__(
        self,
        message: str,
        *,
        tip: str = "",
        code: str = "",
        status_code: int = 0,
    ) -> None:
        super().__init__(message or tip or "上游模型流式请求失败")
        self.error_message = (message or "").strip()
        self.tip = (tip or "").strip()
        self.code = (code or "").strip()
        self.status_code = int(status_code or 0)


def extract_error_payload_fields(payload: object) -> tuple[str, str, str, int]:
    """从上游 JSON 响应体或 SSE error 帧中提取 (message, tip, code, status_code)。"""
    if not isinstance(payload, dict):
        return (str(payload).strip() if payload is not None else "", "", "", 0)

    err = payload.get("error")
    msg = ""
    tip = ""
    code = ""
    status_code = 0

    if isinstance(err, dict):
        msg = str(err.get("message") or err.get("detail") or "").strip()
        tip = str(err.get("strawberry_tip") or err.get("tip") or "").strip()
        raw_code = err.get("code")
        if isinstance(raw_code, int) and 100 <= raw_code <= 599:
            status_code = raw_code
            code = str(err.get("reason") or err.get("status") or err.get("type") or "").strip()
        else:
            code = str(raw_code or err.get("reason") or err.get("status") or err.get("type") or "").strip()
        if not status_code:
            raw_status = err.get("status_code") or err.get("http_status")
            if isinstance(raw_status, int) and 100 <= raw_status <= 599:
                status_code = raw_status
    elif isinstance(err, str):
        msg = err.strip()

    if not tip:
        tip = str(payload.get("strawberry_tip") or payload.get("tip") or "").strip()
    if not msg:
        msg = str(payload.get("detail") or payload.get("message") or payload.get("msg") or "").strip()
    if not code:
        raw_top_code = payload.get("code") or payload.get("reason") or payload.get("type")
        if isinstance(raw_top_code, int) and 100 <= raw_top_code <= 599:
            status_code = status_code or raw_top_code
        elif raw_top_code and str(raw_top_code).strip().lower() != "error":
            code = str(raw_top_code).strip()

    return msg, tip, code, status_code


def _resolve_thinking_budget_from_params(params: dict) -> tuple[bool, int | None]:
    """从 preset/plugin sampling 字典解析思考预算，返回 (explicit_disable, budget_or_none)。"""
    mode = str(params.get("thinking_mode") or "follow").strip().lower()
    if mode == "disable":
        return True, 0
    extra = params.get("extra_body") if isinstance(params.get("extra_body"), dict) else {}
    raw_budget = extra.get("thinking_budget")
    if raw_budget is None:
        raw_budget = params.get("thinkingBudget")
    if raw_budget is not None:
        try:
            b = int(raw_budget)
            if b == 0:
                return True, 0
            if b > 0:
                return False, b
        except (TypeError, ValueError):
            pass
    effort = str(params.get("reasoning_effort") or "").strip().lower()
    if effort == "none" and mode == "control":
        return True, 0
    effort_map = {"minimal": 1024, "low": 2048, "medium": 4096, "high": 8192, "xhigh": 16384}
    if mode == "control" and effort in effort_map:
        return False, effort_map[effort]
    if mode == "follow" and effort in effort_map:
        return False, effort_map[effort]
    return False, None


def native_request(base, model, key, messages, sampling, temperature=None):
    url = urlsplit(base)
    path = url.path.rstrip("/")
    claude = path.endswith("/v1/messages") or url.hostname == "api.anthropic.com"
    gemini = url.hostname == "generativelanguage.googleapis.com" and "/openai" not in path
    if not claude and not gemini:
        return None
    system = []
    turns = []
    for msg in messages:
        role, content = msg["role"], msg["content"]
        if role == "system" and not turns:
            system.append({"text": content})
            continue
        if role == "system":
            role, content = "user", "[System Note]\n" + content
        part = {"text": content}
        if turns and turns[-1]["role"] == role:
            turns[-1]["parts"].append(part)
        else:
            turns.append({"role": role, "parts": [part]})
    params = sampling if isinstance(sampling, dict) else {}
    prefill_text = str(params.get("assistant_prefill") or "")
    if (
        prefill_text.strip()
        and not is_suspicious_system_prefill(prefill_text)
        and (not turns or turns[-1]["role"] != "assistant")
    ):
        turns.append({"role": "assistant", "parts": [{"text": prefill_text}]})
    disable_thinking, thinking_budget = _resolve_thinking_budget_from_params(params)
    session_id = str(params.get("session_id") or "").strip()

    if claude:
        endpoint = base if path.endswith("/messages") else base.removesuffix("/v1") + "/v1/messages"
        for part in system:
            part["type"] = "text"
        if system:
            system[-1]["cache_control"] = {"type": "ephemeral"}
        for turn in turns:
            turn["content"] = turn.pop("parts")
            for part in turn["content"]:
                part["type"] = "text"
        if len(turns) > 1:
            def _is_sys_note_turn(t: dict) -> bool:
                if t.get("role") != "user":
                    return False
                parts = t.get("content") or []
                return bool(parts) and all(str(p.get("text") or "").startswith("[System Note]\n") for p in parts)

            cache_idx = len(turns) - 1
            while cache_idx >= 1 and turns[cache_idx]["role"] == "assistant":
                if any(t["role"] == "user" for t in turns[:cache_idx]):
                    cache_idx -= 1
                else:
                    break
            while cache_idx >= 1 and _is_sys_note_turn(turns[cache_idx]):
                cache_idx -= 1
            cache_idx -= 1
            while cache_idx >= 1 and _is_sys_note_turn(turns[cache_idx]):
                cache_idx -= 1
            if cache_idx >= 0 and turns[cache_idx].get("content"):
                turns[cache_idx]["content"][-1]["cache_control"] = {"type": "ephemeral"}
        max_tokens = int(params.get("max_tokens") or 2048)
        body = {"model": model, "messages": turns, "stream": True, "max_tokens": max_tokens}
        thinking_enabled = False
        if not disable_thinking and thinking_budget is not None and thinking_budget >= 1024:
            # Anthropic extended thinking 要求 max_tokens > budget_tokens 且不可附带自定义 temperature/top_p/top_k
            if max_tokens <= thinking_budget:
                body["max_tokens"] = min(65536, thinking_budget + 1024)
            body["thinking"] = {"type": "enabled", "budget_tokens": thinking_budget}
            thinking_enabled = True
        if not thinking_enabled:
            if temperature is not None and not model.startswith(("claude-opus-4-7", "claude-opus-4-8")):
                body["temperature"] = temperature
            elif params.get("top_p") is not None and 0 < float(params["top_p"]) < 1.0 and not model.startswith(("claude-opus-4-7", "claude-opus-4-8")):
                body["top_p"] = float(params["top_p"])
            if params.get("top_k") is not None and int(params["top_k"]) > 0:
                body["top_k"] = int(params["top_k"])
        if system:
            body["system"] = system
        headers = {"x-api-key": key, "anthropic-version": "2023-06-01"}
        if session_id:
            headers["X-Session-Id"] = session_id
        if params.get("_is_regenerate"):
            headers["Cache-Control"] = "no-cache"
        return "claude", endpoint, headers, body
    root = base if path.endswith(("/v1", "/v1beta")) else base + "/v1beta"
    endpoint = root + "/models/" + quote(model.removeprefix("models/"), safe="") + ":streamGenerateContent?alt=sse"
    for turn in turns:
        if turn["role"] == "assistant":
            turn["role"] = "model"
    gen_cfg = {"maxOutputTokens": int(params.get("max_tokens") or 2048)}
    if temperature is not None:
        gen_cfg["temperature"] = temperature
    if params.get("top_p") is not None and 0 < float(params["top_p"]) < 1.0:
        gen_cfg["topP"] = float(params["top_p"])
    if params.get("top_k") is not None and int(params["top_k"]) > 0:
        gen_cfg["topK"] = int(params["top_k"])
    if params.get("frequency_penalty") is not None and float(params["frequency_penalty"]) != 0.0:
        gen_cfg["frequencyPenalty"] = float(params["frequency_penalty"])
    if params.get("presence_penalty") is not None and float(params["presence_penalty"]) != 0.0:
        gen_cfg["presencePenalty"] = float(params["presence_penalty"])
    if disable_thinking:
        gen_cfg["thinkingConfig"] = {"thinkingBudget": 0}
    elif thinking_budget is not None:
        gen_cfg["thinkingConfig"] = {"thinkingBudget": int(thinking_budget)}
    elif params.get("thinkingBudget") is not None:
        gen_cfg["thinkingConfig"] = {"thinkingBudget": int(params["thinkingBudget"])}
    body = {"contents": turns, "generationConfig": gen_cfg}
    custom_safety = params.get("safetySettings")
    if isinstance(custom_safety, list) and custom_safety:
        body["safetySettings"] = custom_safety
    else:
        body["safetySettings"] = [dict(item) for item in DEFAULT_GEMINI_SAFETY_SETTINGS]
    if system:
        body["systemInstruction"] = {"parts": system}
    headers = {"x-goog-api-key": key}
    if session_id:
        headers["X-Session-Id"] = session_id
    if params.get("_is_regenerate"):
        headers["Cache-Control"] = "no-cache"
    return "gemini", endpoint, headers, body


def token_count(*values):
    """取第一个有效计数。缺失或异常时保留 None，允许调用方继续估算。"""
    for value in values:
        if isinstance(value, bool):
            continue
        if isinstance(value, str):
            value = value.strip()
            if not value.isdecimal() or len(value) > 19:
                continue
            value = int(value)
        elif isinstance(value, float) and value.is_integer():
            value = int(value)
        if isinstance(value, int) and 0 <= value <= 2**63 - 1:
            return value
    return None


def merge_token_usage(usage, *, prompt=None, completion=None, cached=None, cache_write=None):
    """合并分片中的累计值，省略未报告的计数，并以已知输入量限制缓存命中。"""
    for name, value in (("prompt_tokens", prompt), ("completion_tokens", completion),
                        ("cache_write_tokens", cache_write)):
        count = token_count(value)
        if count is not None:
            usage[name] = count
    prompt = token_count(usage.get("prompt_tokens"))
    cached = token_count(cached, usage.get("cached_tokens"))
    if prompt is not None and cached is not None:
        usage["cached_tokens"] = min(prompt, cached)


def _native_usage(protocol, event, usage):
    if protocol == "claude":
        message = event.get("message")
        counts = message.get("usage") if isinstance(message, dict) else None
        if isinstance(counts, dict):
            base = token_count(counts.get("input_tokens"))
            read = token_count(counts.get("cache_read_input_tokens"))
            write = token_count(counts.get("cache_creation_input_tokens"))
            # Claude 的 input_tokens 不含缓存读写部分。
            prompt = base + (read or 0) + (write or 0) if base is not None else None
            merge_token_usage(usage, prompt=prompt, cached=read, cache_write=write)
        counts = event.get("usage")
        if isinstance(counts, dict):
            merge_token_usage(usage, completion=counts.get("output_tokens"))
    else:
        counts = event.get("usageMetadata")
        if isinstance(counts, dict):
            output = token_count(counts.get("candidatesTokenCount"))
            thoughts = token_count(counts.get("thoughtsTokenCount"))
            completion = output + (thoughts or 0) if output is not None else None
            merge_token_usage(usage, prompt=counts.get("promptTokenCount"),
                              cached=counts.get("cachedContentTokenCount"), completion=completion)


def native_chunk(protocol, event, usage):
    if event.get("error") is not None or event.get("type") == "error":
        msg, tip, code, status_code = extract_error_payload_fields(event)
        raise UpstreamStreamError(
            msg or "上游模型流式请求失败",
            tip=tip,
            code=code,
            status_code=status_code,
        )
    _native_usage(protocol, event, usage)
    if protocol == "claude":
        delta = event.get("delta") or {}
        if delta.get("stop_reason"):
            usage["finish_reason"] = str(delta["stop_reason"])
        return delta.get("text", "") if delta.get("type") == "text_delta" else ""
    candidates = event.get("candidates") or []
    prompt_feedback = event.get("promptFeedback")
    if isinstance(prompt_feedback, dict):
        block_reason = str(prompt_feedback.get("blockReason") or "").strip()
        if (
            block_reason
            and block_reason.upper() != "BLOCK_REASON_UNSPECIFIED"
            and not candidates
        ):
            usage["finish_reason"] = block_reason
            block_msg = str(prompt_feedback.get("blockReasonMessage") or "").strip()
            raise UpstreamStreamError(
                block_msg or f"Gemini prompt blocked: {block_reason}",
                code=block_reason.lower(),
                status_code=422,
            )
    if candidates and candidates[0].get("finishReason"):
        usage["finish_reason"] = str(candidates[0]["finishReason"])
    content = candidates[0].get("content") if candidates else None
    parts = (content or {}).get("parts") or []
    return "".join(part["text"] for part in parts if isinstance(part, dict)
                   and not part.get("thought") and isinstance(part.get("text"), str))
