import asyncio
import json
import random
import re
from typing import Any, AsyncGenerator, Dict, List, Optional
from urllib.parse import urlparse
import httpx
from . import chatgpt_plan, gemini_plan
from .native_llm import (
    UpstreamStreamError,
    extract_error_payload_fields,
    merge_token_usage,
    native_chunk,
    native_request,
    token_count,
)
from ..core.config import get_settings
from ..engine.model_context import estimate_messages_tokens, estimate_text_tokens
from ..engine.preset_engine import is_suspicious_system_prefill
from ..models.entities import OfficialModel, User


SAFETY_FINISH_REASONS = frozenset(
    {
        "content_filter",
        "safety",
        "prohibited_content",
        "blocklist",
        "recitation",
        "spii",
        "image_safety",
    }
)

_SAFETY_ERROR_CODES = SAFETY_FINISH_REASONS | frozenset(
    {
        "content_policy_rejected",
        "content_policy_violation",
        "policy_violation",
        "safety_block",
    }
)

_BALANCE_QUOTA_ERR_KEYWORDS = (
    "payment required",
    "insufficient_quota",
    "insufficient_balance",
    "insufficient balance",
    "credit balance",
    "额度不足",
    "余额不足",
    "安全额度上限",
)

_CONTENT_POLICY_ERR_RE = re.compile(
    r"prohibited_content|content_policy_rejected|content[_\s-]?policy|policy[_\s-]?violation"
    r"|safety[_\s-]?(?:policy|filter|block|rating|reason)|safety\s+review|\(safety\)"
    r"|blocked\s+(?:by|due\s+to)\s+(?:the\s+)?safety"
    r"|finish_?reason\s*[:=]\s*(?:safety|prohibited_content|recitation|blocklist|spii|image_safety|content_filter)"
    r"|ai\s+studio\s+rejected|the\s+prompt\s+could\s+not\s+be\s+submitted|prompt\s+contains\s+sensitive"
    r"|block_?reason|blocklist|image_safety|content_filter|recitation|\bspii\b|sensitive\s+words|moderation"
    r"|unsafe\s+content|violates?\s+(?:our\s+)?(?:usage\s+)?polic|gemini\s+prompt\s+blocked"
    r"|内容安全|安全审核|安全策略|内容审核|内容政策|敏感内容|违规内容|未通过上游安全审核",
    re.IGNORECASE,
)

_CONTEXT_LENGTH_ERR_RE = re.compile(
    r"per_call_context_exceeded|context[_\s-]?length[_\s-]?exceeded|maximum\s+context|context\s+window"
    r"|prompt\s+is\s+too\s+long|input\s+is\s+too\s+long|too\s+many\s+tokens|token\s+limit"
    r"|exceeds?\s+(?:the\s+)?(?:maximum|per[- ]call)\s+(?:limit|length|context|tokens)"
    r"|上下文(?:长度)?超(?:出|限)|按次模式上下文超限",
    re.IGNORECASE,
)

_THINKING_PARAM_ERR_RE = re.compile(
    r"reasoning_effort|thinking_budget|thinkingbudget|thinking_config|xhigh|unknown\s+parameter|unrecognized\s+request\s+argument|extra_forbidden",
    re.IGNORECASE,
)

_URL_BODY_RE_PART = r"[A-Za-z0-9\-._~:/?#\[\]@!$&'*+=%]+"

_BARE_DOMAIN_RE = re.compile(
    r"(?<![A-Za-z0-9@._\-])(?:[A-Za-z0-9](?:[A-Za-z0-9\-]{0,61}[A-Za-z0-9])?\.)+"
    r"(?:com|cn|net|org|io|cc|ai|co|dev|app|xyz|top|me|icu|gg|vip|pro|cloud|site|online|tech|shop|store|tv|info|biz|run|fun|live|uk|de|jp|sg|hk)"
    r"(?![A-Za-z0-9_\-]|\.[A-Za-z0-9])"
    r"(?::\d{2,5})?(?:/[A-Za-z0-9\-._~:/?#\[\]@!$&'*+=%]*)?",
    re.IGNORECASE,
)


def _unwrap_nested_error_text(raw: str, *, allow_tip: bool = False) -> str:
    """剥离中转站/上游二次嵌套甚至被截断的 JSON 错误外壳（含中文前缀与双层转义截断 JSON）。
    当 allow_tip=False 时严禁把 strawberry_tip/tip 混入 message 字段，防止官方渠道脱敏边界被绕过。
    """
    text = str(raw or "").strip()
    if not text:
        return ""
    field_pattern = (
        r'"(?:message|detail|tip|strawberry_tip)"\s*:\s*"((?:\\.|[^"\\])+)'
        if allow_tip
        else r'"(?:message|detail)"\s*:\s*"((?:\\.|[^"\\])+)'
    )
    for _ in range(4):
        candidate = text
        prefix = ""
        if not candidate.startswith("{"):
            brace = candidate.find("{")
            if brace > 0:
                lead = candidate[:brace].strip()
                if lead.lower().startswith(("upstream http", "http ")):
                    candidate = candidate[brace:]
                elif any(tok in candidate[brace:] for tok in ('"error"', '"message"', '"detail"')):
                    prefix = lead
                    candidate = candidate[brace:]
                else:
                    break
            else:
                break
        extracted = ""
        try:
            parsed = json.loads(candidate)
            if isinstance(parsed, dict):
                inner_msg, inner_tip, _, _ = extract_error_payload_fields(parsed)
                extracted = (inner_msg or (inner_tip if allow_tip else "") or "").strip()
        except Exception:
            # 上游截断导致 JSON 不完整时，安全跨越转义引号 `\"` 提取内层纯文本
            m = re.search(field_pattern, candidate)
            if m:
                extracted = (
                    m.group(1)
                    .replace('\\"', '"')
                    .replace("\\\\", "\\")
                    .replace("\\n", " ")
                    .replace("\\r", " ")
                    .rstrip("\\")
                    .strip()
                )
        if not extracted or extracted == candidate:
            break
        if prefix:
            sep = "" if prefix.endswith(("：", ":")) else "："
            text = f"{prefix}{sep}{extracted}"
        else:
            text = extracted
    return re.sub(r"\s+", " ", text).strip()


def is_content_policy_error_text(text: str, code: str = "") -> bool:
    """识别上游内容安全审核/敏感词拦截（如 Google AI Studio prohibited_content / SAFETY / SPII / 422 拒答）。"""
    norm_code = (code or "").strip().lower()
    if norm_code in _SAFETY_ERROR_CODES:
        return True
    blob = f"{code or ''} {text or ''}".strip()
    if not blob:
        return False
    return bool(_CONTENT_POLICY_ERR_RE.search(blob))


def _is_context_length_error_text(text: str, code: str = "") -> bool:
    """识别上下文长度超限错误（排除思考预算参数报错误判）。"""
    blob = f"{code or ''} {text or ''}".strip()
    if not blob:
        return False
    if _THINKING_PARAM_ERR_RE.search(blob):
        return False
    return bool(_CONTEXT_LENGTH_ERR_RE.search(blob))


def _should_retry_without_thinking(code: int, err_msg: str, err_tip: str, err_code: str) -> bool:
    """判断 400/422 异常是否适合降级移除 reasoning_effort / thinking_budget 重试。
    对内容安全审核拦截（prohibited_content / safety）、上下文超限与余额/配额拒绝绝不盲目重试。
    """
    if code not in (400, 422):
        return False
    combined = f"{err_code} {err_msg} {err_tip}".strip()
    if not combined:
        return True
    if is_content_policy_error_text(combined, err_code):
        return False
    if _is_context_length_error_text(combined, err_code):
        return False
    low = combined.lower()
    if any(k in low for k in _BALANCE_QUOTA_ERR_KEYWORDS):
        return False
    return True


def _extract_http_error_parts(resp: Optional[httpx.Response]) -> tuple[str, str, str]:
    """安全提取上游 HTTP 异常响应体中的 (message, tip, code) 三元组（绝不触发未读流异常）。"""
    if resp is None:
        return "", "", ""
    msg = ""
    tip = ""
    code = ""
    try:
        body = resp.json()
        if isinstance(body, dict):
            msg, tip, code, _ = extract_error_payload_fields(body)
    except Exception:
        try:
            raw_text = (resp.text or "").strip()
        except Exception:
            raw_text = ""
        msg = raw_text
        # 若响应体是被截断的非合法 JSON，单独尝试提取其中的 strawberry_tip / tip，但严禁污染 msg
        if raw_text.startswith("{"):
            m_tip = re.search(r'"(?:strawberry_tip|tip)"\s*:\s*"((?:\\.|[^"\\])+)', raw_text)
            if m_tip:
                tip = (
                    m_tip.group(1)
                    .replace('\\"', '"')
                    .replace("\\\\", "\\")
                    .replace("\\n", " ")
                    .rstrip("\\")
                    .strip()
                )
    msg = _unwrap_nested_error_text(msg, allow_tip=False)[:360]
    tip = _unwrap_nested_error_text(tip, allow_tip=True)[:360]
    code = re.sub(r"\s+", " ", str(code or "")).strip()[:80]
    return msg, tip, code


def _extract_http_error_detail(resp: Optional[httpx.Response]) -> str:
    """安全提取上游 HTTP 异常响应体中的人类可读错误原因（绝不触发未读流异常）。"""
    msg, tip, code = _extract_http_error_parts(resp)
    detail = msg or tip or code
    detail = re.sub(r"\s+", " ", detail).strip()
    return detail[:280]


def _scrub_sensitive_error_fragments(raw: Any, *, max_len: int = 220) -> str:
    """彻底剥离异常文本中的上游中转站 URL、裸域名、API 密钥、Bearer 令牌与英文 MDN 链接。"""
    text = str(raw or "").strip()
    if not text:
        return ""
    text = re.sub(rf"For more information check:\s*https?://{_URL_BODY_RE_PART}", "", text, flags=re.IGNORECASE)
    text = re.sub(rf"\s*for url\s+['\"]?https?://{_URL_BODY_RE_PART}['\"]?", "", text, flags=re.IGNORECASE)
    text = re.sub(r"Bearer\s+[A-Za-z0-9._\-+=/:]+", "Bearer ***", text, flags=re.IGNORECASE)
    text = re.sub(r"(?<![A-Za-z0-9_\-])sk-[A-Za-z0-9_\-]{8,}(?![A-Za-z0-9_\-])", "sk-***", text)
    text = re.sub(r"(?<![A-Za-z0-9_\-])AIza[A-Za-z0-9_\-]{12,}(?![A-Za-z0-9_\-])", "AIza***", text)
    text = re.sub(r"([?&](?:api_?key|key|token|access_token)=)[^&\s'\"<>]+", r"\1***", text, flags=re.IGNORECASE)
    text = re.sub(rf"https?://{_URL_BODY_RE_PART}", "", text, flags=re.IGNORECASE)
    text = _BARE_DOMAIN_RE.sub("", text)
    text = re.sub(r"\s+", " ", text).strip(" ;:,.-")
    return text[:max_len]


def extract_llm_http_status_code(exc: Exception) -> int:
    if isinstance(exc, httpx.HTTPStatusError) and exc.response is not None:
        try:
            return int(exc.response.status_code or 0)
        except Exception:
            return 0
    if isinstance(exc, UpstreamStreamError) and exc.status_code:
        return int(exc.status_code)
    m = re.search(r"\b(400|401|402|403|404|408|413|422|429|451|500|502|503|504|520|522|524|529)\b", str(exc or ""))
    return int(m.group(1)) if m else 0


def format_llm_admin_error(exc: Exception) -> str:
    """仅供管理员后台 SystemErrorLog 使用的脱敏诊断文本（保留状态码、主机名与上游 JSON 错误摘要，隐藏密钥）。"""
    if isinstance(exc, httpx.HTTPStatusError) and exc.response is not None:
        code = exc.response.status_code
        host = ""
        try:
            req_url = str(exc.request.url) if exc.request is not None else str(exc.response.url)
            host = (urlparse(req_url).hostname or "").strip()
        except Exception:
            host = ""
        err_msg, err_tip, err_code = _extract_http_error_parts(exc.response)
        joined = err_msg
        if err_tip and err_tip not in joined:
            joined = f"{joined} | {err_tip}" if joined else err_tip
        if not joined:
            joined = err_code
        detail = _scrub_sensitive_error_fragments(joined, max_len=260)
        prefix = f"HTTP {code}" + (f" [{host}]" if host else "")
        return f"{prefix}: {detail}" if detail else prefix
    if isinstance(exc, UpstreamStreamError):
        joined = exc.error_message
        if exc.tip and exc.tip not in joined:
            joined = f"{joined} | {exc.tip}" if joined else exc.tip
        detail = _scrub_sensitive_error_fragments(joined or exc.code, max_len=260)
        prefix = f"HTTP {exc.status_code}" if exc.status_code else "StreamError"
        return f"{prefix}: {detail}" if detail else prefix
    safe = _scrub_sensitive_error_fragments(exc, max_len=260)
    return safe or exc.__class__.__name__


def _has_cjk(text: str) -> bool:
    return bool(re.search(r"[\u4e00-\u9fff]", text or ""))


def format_llm_user_error(
    exc: Exception,
    *,
    is_official: bool = False,
    model_label: str = "",
) -> str:
    """面向终端玩家的安全、易懂、脱敏中文错误提示：严禁暴露官方/自定义上游中转站域名、URL、密钥或 MDN 英文链接。"""
    if isinstance(exc, (TimeoutError, asyncio.TimeoutError, httpx.TimeoutException)):
        return "模型响应超时，本次未扣费，请稍后点击重新生成或切换其他模型。"
    if isinstance(exc, (httpx.ConnectError, httpx.RemoteProtocolError, httpx.ReadError)):
        return "模型通道连接临时中断，本次未扣费，请稍后点击重新生成。"

    code = extract_llm_http_status_code(exc)
    raw_msg = ""
    raw_tip = ""
    raw_code = ""
    if isinstance(exc, httpx.HTTPStatusError):
        raw_msg, raw_tip, raw_code = _extract_http_error_parts(exc.response)
    elif isinstance(exc, UpstreamStreamError):
        raw_msg = _unwrap_nested_error_text(exc.error_message, allow_tip=False)
        raw_tip = _unwrap_nested_error_text(exc.tip, allow_tip=True)
        raw_code = exc.code
    else:
        raw_msg = _unwrap_nested_error_text(str(exc or ""), allow_tip=False)

    combined_raw = " ".join(part for part in (raw_code, raw_msg, raw_tip) if part).strip()
    low_detail = combined_raw.lower()
    safe_tip = _scrub_sensitive_error_fragments(raw_tip, max_len=180)
    safe_msg = _scrub_sensitive_error_fragments(raw_msg, max_len=150)
    model_hint = f"「{model_label.strip()}」" if (model_label or "").strip() else ""

    if code == 402 or any(k in low_detail for k in _BALANCE_QUOTA_ERR_KEYWORDS):
        if is_official:
            return (
                f"官方模型{model_hint}上游通道额度暂时告急（HTTP 402），本次请求未扣费。"
                "请先临时切换其他官方模型，或联系管理员补充该通道额度。"
            )
        if safe_tip:
            return f"你配置的自定义模型接口返回 402：{safe_tip}"
        if safe_msg and _has_cjk(safe_msg) and "sk-***" not in safe_msg:
            return f"你配置的自定义模型接口返回 402：{safe_msg}"
        return (
            "你配置的自定义模型接口返回 402（余额不足、单密钥安全额度已满，或当前长上下文预扣超过可用余额），"
            "请检查对应 API 服务商余额与单密钥额度上限，或在「记忆库」压缩上下文后重试。"
        )

    if code in (401, 403):
        if is_official:
            return (
                f"官方模型{model_hint}上游鉴权暂时异常（HTTP {code}），本次请求未扣费。"
                "请先切换其他官方模型，或通知管理员检查渠道配置。"
            )
        if safe_tip:
            return f"自定义模型接口鉴权或权限异常（HTTP {code}）：{safe_tip}"
        return (
            f"自定义模型接口鉴权失败或无权限调用该模型（HTTP {code}），"
            "请检查「模型与语音」中的 API Key 与模型名设置。"
        )

    if code in (429, 529) or any(k in low_detail for k in ("rate limit", "too many requests", "overloaded", "at capacity")):
        if is_official:
            return (
                f"官方模型{model_hint}当前高峰期触发限流（HTTP {code or 429}），本次未扣费。"
                "请稍等几秒后点击重新生成，或临时切换其他官方模型。"
            )
        if safe_tip:
            return f"自定义模型接口触发频率或并发限制（HTTP {code or 429}）：{safe_tip}"
        return f"自定义模型接口触发频率限制或并发上限（HTTP {code or 429}），请稍后重试。"

    # 优先识别内容安全审核拦截（涵盖 Google AI Studio 422 prohibited_content / 451 / SSE 安全中断），
    # 避免误导为“模型请求参数不被当前通道支持”！
    if code == 451 or is_content_policy_error_text(combined_raw, raw_code):
        code_tag = f"（HTTP {code}）" if code else ""
        if is_official:
            return (
                f"本次对话内容触发了官方模型{model_hint}上游内容安全审核拦截{code_tag}，本次未扣费。"
                "建议微调敏感表述、在「记忆库」压缩旧楼层上下文，或临时切换其他官方模型重试。"
            )
        detail_hint = (safe_tip or safe_msg).rstrip("。.!！~～")
        if detail_hint:
            return (
                f"本次对话内容触发了上游模型内容安全审核拦截{code_tag}：{detail_hint}。"
                "可微调敏感表述、在「记忆库」压缩旧楼层减少敏感设定召回，或在服务商切换其他非受限通道/模型重试。"
            )
        return (
            f"本次对话内容触发了上游模型内容安全审核拦截{code_tag}，"
            "可微调敏感表述、在「记忆库」压缩旧楼层上下文，或在服务商切换其他通道/模型重试。"
        )

    if code in (400, 413, 422):
        if _is_context_length_error_text(combined_raw, raw_code) or any(
            k in low_detail for k in ("context", "too long", "上下文")
        ):
            if not is_official and safe_tip:
                return f"当前对话上下文超出模型单次长度上限（HTTP {code}）：{safe_tip}"
            return f"当前对话上下文超出模型单次长度上限（HTTP {code}），请适当缩小上下文窗口或在「记忆库」一键压缩上下文后重试。"
        if is_official:
            return f"官方模型{model_hint}当前请求参数暂不被该通道支持（HTTP {code}），本次未扣费，请调整思考档位/采样参数或切换其他官方模型。"
        detail_hint = safe_tip or safe_msg
        return f"模型请求参数不被当前通道支持（HTTP {code}）" + (f"：{detail_hint}" if detail_hint else "，请检查模型参数或切换模型。")

    if code == 404:
        if is_official:
            return f"官方模型{model_hint}当前通道模型标识不可用（HTTP 404），本次未扣费，请切换其他官方模型或联系管理员。"
        return "自定义接口返回 404（模型名不存在或接口地址缺少 /v1），请检查「模型与语音」配置。"

    if code >= 500:
        if not is_official and safe_tip:
            return f"自定义模型接口上游服务临时异常（HTTP {code}）：{safe_tip}"
        return f"模型上游服务临时波动（HTTP {code}），本次未扣费，请稍后点击重新生成或切换其他模型。"

    if is_official and isinstance(exc, (httpx.HTTPError, UpstreamStreamError)):
        code_tag = f"（HTTP {code}）" if code else ""
        return f"官方模型{model_hint}上游服务暂时不可用{code_tag}，本次未扣费，请稍后点击重新生成或切换其他官方模型。"
    safe = (safe_tip if not is_official else "") or safe_msg or _scrub_sensitive_error_fragments(exc, max_len=180)
    return safe or "上游模型服务暂时不可用，请稍后点击重新生成。"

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
                    err_msg, err_tip, err_code, err_status = extract_error_payload_fields(body_obj)
                    raise UpstreamStreamError(
                        err_msg or "上游模型非流式请求失败",
                        tip=err_tip,
                        code=err_code,
                        status_code=err_status,
                    )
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
                if resp.status_code >= 400:
                    try:
                        await resp.aread()
                    except Exception:
                        pass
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
                    err_choice = next(
                        (
                            choice
                            for choice in choices
                            if isinstance(choice, dict)
                            and (
                                choice.get("error") is not None
                                or str(choice.get("finish_reason")).strip().lower() == "error"
                            )
                        ),
                        None,
                    )
                    if chunk_obj.get("error") is not None or err_choice is not None:
                        err_src = chunk_obj if chunk_obj.get("error") is not None else err_choice
                        err_msg, err_tip, err_code, err_status = extract_error_payload_fields(err_src)
                        raise UpstreamStreamError(
                            err_msg or "上游模型流式请求失败",
                            tip=err_tip,
                            code=err_code,
                            status_code=err_status,
                        )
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
            # 严禁对内容安全审核拦截（422 prohibited_content / safety）、上下文超限或额度不足盲目重发！
            code = exc.response.status_code if exc.response is not None else 0
            err_msg, err_tip, err_code = _extract_http_error_parts(exc.response)
            has_thinking_fields = (
                "reasoning_effort" in payload or "thinking_budget" in payload
            )
            if (
                not emitted_any
                and not native
                and has_thinking_fields
                and _should_retry_without_thinking(code, err_msg, err_tip, err_code)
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
