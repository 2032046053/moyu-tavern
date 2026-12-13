from urllib.parse import quote, urlsplit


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
    params = sampling or {}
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
            turns[-2]["content"][-1]["cache_control"] = {"type": "ephemeral"}
        body = {"model": model, "messages": turns, "stream": True,
                "max_tokens": int(params.get("max_tokens") or 2048)}
        if temperature is not None and not model.startswith(("claude-opus-4-7", "claude-opus-4-8")):
            body["temperature"] = temperature
        if system:
            body["system"] = system
        return "claude", endpoint, {"x-api-key": key, "anthropic-version": "2023-06-01"}, body
    root = base if path.endswith(("/v1", "/v1beta")) else base + "/v1beta"
    endpoint = root + "/models/" + quote(model.removeprefix("models/"), safe="") + ":streamGenerateContent?alt=sse"
    for turn in turns:
        if turn["role"] == "assistant":
            turn["role"] = "model"
    body = {"contents": turns, "generationConfig": {"maxOutputTokens": int(params.get("max_tokens") or 2048)}}
    if temperature is not None:
        body["generationConfig"]["temperature"] = temperature
    if params.get("thinkingBudget") is not None:
        body["generationConfig"]["thinkingConfig"] = {"thinkingBudget": int(params["thinkingBudget"])}
    if system:
        body["systemInstruction"] = {"parts": system}
    return "gemini", endpoint, {"x-goog-api-key": key}, body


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
        raise RuntimeError("上游模型流式请求失败")
    _native_usage(protocol, event, usage)
    if protocol == "claude":
        delta = event.get("delta") or {}
        if delta.get("stop_reason"):
            usage["finish_reason"] = str(delta["stop_reason"])
        return delta.get("text", "") if delta.get("type") == "text_delta" else ""
    candidates = event.get("candidates") or []
    if candidates and candidates[0].get("finishReason"):
        usage["finish_reason"] = str(candidates[0]["finishReason"])
    content = candidates[0].get("content") if candidates else None
    parts = (content or {}).get("parts") or []
    return "".join(part["text"] for part in parts if isinstance(part, dict)
                   and not part.get("thought") and isinstance(part.get("text"), str))
