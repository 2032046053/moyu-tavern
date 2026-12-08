import re
from typing import Dict, Iterable


def infer_model_context_tokens(model_name: str) -> int:
    """根据当前生效的模型名称自动推断其上下文窗口上限（Tokens）。
    优先识别模型名中显式标注的长度后缀（如 1m / 512k / 256k / 200k / 128k / 64k / 32k），
    其次按主流模型家族映射真实窗口大小。
    """
    m = (model_name or "").strip().lower()
    if not m:
        return 131072  # 默认 128K

    # 1. 显式长度后缀匹配（例如 qwen2.5-1m / llama-512k / claude-sonnet-4-1m / model-256k）
    m_match = re.search(r"(?:^|[-_/:@])(\d+)\s*m(?:$|[-_/:@])", m)
    if m_match:
        val = int(m_match.group(1))
        if 1 <= val <= 10:
            return val * 1048576

    k_match = re.search(r"(?:^|[-_/:@])(\d+)\s*k(?:$|[-_/:@])", m)
    if k_match:
        val = int(k_match.group(1))
        if val >= 1000:
            return (val // 1000) * 1048576
        if val in (512, 256, 128, 64, 32, 16, 8, 4):
            return val * 1024
        if 4 <= val <= 2048:
            return val * 1000

    # 2. 主流模型家族自动映射
    if "gemini" in m:
        if "1.5-pro" in m and "2m" in m:
            return 2097152
        return 1048576  # Gemini 1.5 / 2.0 / 2.5 / 3.x 默认 1M

    if "gpt-4.1" in m or "gpt-5" in m:
        return 1048576  # 1M

    if "claude" in m:
        return 200000  # Claude 3 / 3.5 / 3.7 / 4 默认 200K

    if "qwen-long" in m or "minimax" in m:
        return 1048576  # 1M

    if "grok-4" in m or "doubao-1.5" in m:
        return 262144  # 256K

    if (
        "o1" in m
        or "o3" in m
        or "o4" in m
        or "kimi" in m
        or "moonshot" in m
    ):
        return 200000  # 200K

    if (
        "deepseek" in m
        or "gpt-4o" in m
        or "gpt-4-turbo" in m
        or "qwen" in m
        or "glm-4" in m
        or "grok" in m
        or "llama-3" in m
        or "mistral" in m
    ):
        return 131072  # 128K

    if "gpt-3.5" in m:
        return 16384

    return 131072


def estimate_text_tokens(text: str) -> int:
    """轻量级中英混合 Token 估算器（中文/CJK 约 1.5 字/token，ASCII 约 4 字符/token）。"""
    if not text:
        return 0
    cjk_chars = 0
    for ch in text:
        if "\u4e00" <= ch <= "\u9fff" or "\u3000" <= ch <= "\u303f":
            cjk_chars += 1
    other_chars = len(text) - cjk_chars
    return int(cjk_chars / 1.45 + other_chars / 3.8) + 1


def estimate_messages_tokens(messages: Iterable[Dict[str, str]]) -> int:
    total = 0
    for msg in messages:
        total += 6 + estimate_text_tokens(str(msg.get("content") or ""))
    return total



def enforce_prompt_budget(messages, limit, protected):
    """按现用估算器约束总输入长度；保留本轮消息，超大输入显式报错。"""
    total = estimate_messages_tokens(messages)
    if total <= limit:
        return messages
    fixed = [m for m in messages if id(m) in protected]
    if estimate_messages_tokens(fixed) > limit:
        raise ValueError("角色设定、世界书和最新发言已超过上下文预算，请缩短内容或调整上限")
    start = 0
    while total > limit and start < len(messages):
        msg = messages[start]
        if id(msg) not in protected:
            total -= estimate_messages_tokens([msg])
        start += 1
    while start < len(messages) and messages[start]["role"] == "assistant" and id(messages[start]) not in protected:
        start += 1
    return [m for m in messages[:start] if id(m) in protected] + messages[start:]
