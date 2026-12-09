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


def native_chunk(protocol, event, usage):
    if event.get("error") or event.get("type") == "error":
        raise RuntimeError("上游模型流式请求失败")
    if protocol == "claude":
        if event.get("type") == "message_start":
            counts = event.get("message", {}).get("usage", {})
            read = counts.get("cache_read_input_tokens", 0)
            write = counts.get("cache_creation_input_tokens", 0)
            usage.update(prompt_tokens=counts.get("input_tokens", 0) + read + write,
                         cached_tokens=read, cache_write_tokens=write)
        if "output_tokens" in event.get("usage", {}):
            usage["completion_tokens"] = event["usage"]["output_tokens"]
        delta = event.get("delta", {})
        if delta.get("stop_reason"):
            usage["finish_reason"] = str(delta["stop_reason"])
        return delta.get("text", "") if delta.get("type") == "text_delta" else ""
    counts = event.get("usageMetadata")
    if counts:
        usage.update(prompt_tokens=counts.get("promptTokenCount", 0),
                     cached_tokens=counts.get("cachedContentTokenCount", 0),
                     completion_tokens=counts.get("candidatesTokenCount", 0) + counts.get("thoughtsTokenCount", 0))
    candidates = event.get("candidates") or []
    if candidates and candidates[0].get("finishReason"):
        usage["finish_reason"] = str(candidates[0]["finishReason"])
    parts = candidates[0].get("content", {}).get("parts", []) if candidates else []
    return "".join(part.get("text", "") for part in parts if not part.get("thought"))
