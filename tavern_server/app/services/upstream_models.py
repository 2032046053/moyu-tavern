"""上游大模型可用列表查询服务（统一兼容 OpenAI / Anthropic Claude / Google Gemini）。"""

from __future__ import annotations

import re
from typing import Any, Dict, List, Optional, Tuple
from urllib.parse import urlsplit

import httpx
from fastapi import HTTPException

from ..engine.model_context import infer_model_context_tokens

_DEFAULT_HEADERS: Dict[str, str] = {
    "Accept": "application/json, text/plain;q=0.8",
    # 避免 python-httpx 默认 UA 被 Cloudflare / 中转站 WAF 误拦截返回 403/502
    "User-Agent": (
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) "
        "AppleWebKit/537.36 (KHTML, like Gecko) "
        "Chrome/132.0.0.0 Safari/537.36 MoyuTavern/1.0"
    ),
}

_LOCAL_HOST_PREFIXES = ("localhost", "127.", "0.0.0.0", "[::1]")
_VERSION_SUFFIX_RE = re.compile(r"/v\d+(?:beta\d*|alpha\d*)?$", re.IGNORECASE)
_HTML_TITLE_RE = re.compile(r"<title[^>]*>(.*?)</title>", re.IGNORECASE | re.DOTALL)
_CONTEXT_KEYS = (
    "context_length",
    "max_context_length",
    "input_token_limit",
    "inputTokenLimit",
    "context_window",
)


def _normalize_base_url(raw_url: str) -> Tuple[str, str, str]:
    """规范化上游地址并识别协议。

    返回 `(query_base, return_base, protocol)`：
    - `query_base`: 用于拼接 `/models` 的基础路径（无尾部斜杠）
    - `return_base`: 写回表单的规范地址（第三方 Claude `/v1/messages` 会保留后缀以匹配 `native_llm.py`）
    - `protocol`: `'claude'` | `'gemini'` | `'openai'`
    """
    cleaned = (raw_url or "").strip()
    if not cleaned:
        raise HTTPException(status_code=400, detail="请先输入上游接口 URL")

    if "://" not in cleaned:
        lower = cleaned.lower()
        scheme = "http://" if lower.startswith(_LOCAL_HOST_PREFIXES) else "https://"
        cleaned = scheme + cleaned

    parts = urlsplit(cleaned)
    if parts.scheme.lower() not in ("http", "https") or not parts.netloc:
        raise HTTPException(
            status_code=400,
            detail="上游接口 URL 格式无效，请填写以 http:// 或 https:// 开头的完整地址",
        )

    origin = f"{parts.scheme.lower()}://{parts.netloc}"
    path = (parts.path or "").rstrip("/")
    path_lower = path.lower()
    host_lower = (parts.hostname or "").lower()

    is_claude_messages = path_lower.endswith("/v1/messages") or path_lower.endswith("/messages")
    is_claude = is_claude_messages or host_lower == "api.anthropic.com"
    is_gemini = (
        host_lower == "generativelanguage.googleapis.com" and "/openai" not in path_lower
    ) or (not is_claude and path_lower.endswith("/v1beta"))

    preserve_messages_url = (
        origin + path if (is_claude_messages and host_lower != "api.anthropic.com") else ""
    )

    path = re.sub(
        r"/models/[^/?#]+:(?:generateContent|streamGenerateContent|predict|predictLongRunning)$",
        "",
        path,
        flags=re.IGNORECASE,
    ).rstrip("/")
    path_lower = path.lower()
    for suffix in (
        "/images/generations",
        "/images/edits",
        "/images/variations",
        "/chat/completions",
        "/completions",
        "/responses",
        "/messages",
        "/models",
        "/sdapi/v1/txt2img",
        "/sdapi/v1/sd-models",
    ):
        if path_lower.endswith(suffix):
            path = path[: -len(suffix)].rstrip("/")
            path_lower = path.lower()
            break

    query_base = f"{origin}{path}".rstrip("/")
    return_base = preserve_messages_url or query_base
    protocol = "claude" if is_claude else ("gemini" if is_gemini else "openai")
    return query_base, return_base, protocol


def _build_candidates(
    query_base: str, protocol: str
) -> List[Tuple[str, Optional[str]]]:
    """构造候选 `(endpoint_url, suggested_return_base_if_hit)` 列表。"""
    path_lower = (urlsplit(query_base).path or "").rstrip("/").lower()

    if protocol == "claude":
        if path_lower.endswith("/v1"):
            return [(f"{query_base}/models", None)]
        return [
            (f"{query_base}/v1/models", f"{query_base}/v1"),
            (f"{query_base}/models", None),
        ]

    if protocol == "gemini":
        if _VERSION_SUFFIX_RE.search(path_lower):
            return [(f"{query_base}/models", None)]
        return [
            (f"{query_base}/v1beta/models", f"{query_base}/v1beta"),
            (f"{query_base}/v1/models", f"{query_base}/v1"),
            (f"{query_base}/models", None),
        ]

    # OpenAI 兼容：无版本后缀时优先尝试 /v1/models（避免命中中转站前端 SPA 路由的 /models）
    if _VERSION_SUFFIX_RE.search(path_lower) or path_lower.endswith("/openai"):
        return [(f"{query_base}/models", None)]
    return [
        (f"{query_base}/v1/models", f"{query_base}/v1"),
        (f"{query_base}/models", None),
    ]


def _build_header_variants(
    query_base: str, api_key: str, protocol: str
) -> List[Dict[str, str]]:
    """按协议生成请求头；非官方中转站鉴权失败时自动尝试回退另一种常见鉴权头。"""
    key = (api_key or "").strip()
    if not key:
        base_headers = dict(_DEFAULT_HEADERS)
        if protocol == "claude":
            base_headers["anthropic-version"] = "2023-06-01"
        return [base_headers]

    host_lower = (urlsplit(query_base).hostname or "").lower()
    bearer_headers = {**_DEFAULT_HEADERS, "Authorization": f"Bearer {key}"}

    if protocol == "claude":
        claude_headers = {
            **_DEFAULT_HEADERS,
            "x-api-key": key,
            "anthropic-version": "2023-06-01",
        }
        if host_lower == "api.anthropic.com":
            return [claude_headers]
        return [claude_headers, {**bearer_headers, "anthropic-version": "2023-06-01"}]

    if protocol == "gemini":
        gemini_headers = {**_DEFAULT_HEADERS, "x-goog-api-key": key}
        if host_lower == "generativelanguage.googleapis.com":
            return [gemini_headers]
        return [gemini_headers, bearer_headers]

    return [bearer_headers]


def _extract_error_message(resp: httpx.Response) -> str:
    """从上游错误响应（JSON / HTML / 纯文本）中提取可读摘要。"""
    status_label = f"HTTP {resp.status_code}"
    detail = ""

    try:
        body = resp.json()
        if isinstance(body, dict):
            err = body.get("error")
            if isinstance(err, dict):
                detail = str(err.get("message") or err.get("detail") or err.get("type") or "").strip()
            elif isinstance(err, str):
                detail = err.strip()
            if not detail:
                detail = str(body.get("detail") or body.get("message") or body.get("msg") or "").strip()
    except Exception:
        text = (resp.text or "").strip()
        if text:
            m = _HTML_TITLE_RE.search(text)
            if m:
                title = re.sub(r"\s+", " ", m.group(1)).strip()
                if "just a moment" in title.lower():
                    detail = "命中 Cloudflare 人机/WAF 校验"
                else:
                    detail = title
            elif not text.startswith("<"):
                detail = re.sub(r"\s+", " ", text)

    if detail:
        if len(detail) > 120:
            detail = detail[:117] + "..."
        return f"{status_label}: {detail}"
    return status_label


def _extract_model_items(payload: Any) -> Tuple[Optional[List[Any]], str]:
    """校验并提取模型数组；若 200 响应实为业务错误对象则返回可读错误说明。"""
    if isinstance(payload, list):
        return payload, ""
    if isinstance(payload, dict):
        if isinstance(payload.get("data"), list):
            return payload["data"], ""
        if isinstance(payload.get("models"), list):
            return payload["models"], ""
        err = payload.get("error")
        if isinstance(err, dict):
            msg = str(err.get("message") or err.get("detail") or "").strip()
            if msg:
                return None, f"上游返回错误: {msg[:120]}"
        elif isinstance(err, str) and err.strip():
            return None, f"上游返回错误: {err.strip()[:120]}"
        for key in ("message", "msg", "detail"):
            val = payload.get(key)
            if isinstance(val, str) and val.strip():
                return None, f"上游返回非模型列表: {val.strip()[:120]}"
    return None, "返回 JSON 不含 data/models 列表"


def _format_exception(exc: Exception) -> str:
    if isinstance(exc, httpx.ConnectTimeout):
        return "连接超时（>10s）"
    if isinstance(exc, httpx.ReadTimeout):
        return "上游响应超时（>25s）"
    if isinstance(exc, httpx.TimeoutException):
        return "请求超时"
    if isinstance(exc, httpx.TooManyRedirects):
        return "重定向次数过多"
    if isinstance(exc, httpx.ConnectError):
        msg = str(exc).strip()
        return f"无法连接上游（{msg[:100]}）" if msg else "无法连接上游服务器"
    msg = str(exc).strip()
    return msg[:120] if msg else exc.__class__.__name__


def _short_path(endpoint: str) -> str:
    path = urlsplit(endpoint).path or "/"
    return path


def _parse_models(items: List[Any], protocol: str) -> List[Dict[str, Any]]:
    models: List[Dict[str, Any]] = []
    seen = set()
    for item in items:
        if isinstance(item, str):
            mid = item.strip()
            explicit_ctx = 0
        elif isinstance(item, dict):
            raw_id = str(item.get("id") or item.get("name") or "").strip()
            mid = raw_id.removeprefix("models/") if (protocol == "gemini" or raw_id.startswith("models/")) else raw_id
            explicit_ctx = 0
            for k in _CONTEXT_KEYS:
                v = item.get(k)
                if isinstance(v, (int, float)) and int(v) >= 4096:
                    explicit_ctx = int(v)
                    break
        else:
            continue
        if not mid or mid in seen:
            continue
        seen.add(mid)
        models.append(
            {
                "id": mid,
                "contextTokens": explicit_ctx or infer_model_context_tokens(mid),
            }
        )
    models.sort(key=lambda x: x["id"].lower())
    return models


async def query_upstream_models(
    raw_url: str,
    api_key: str,
    *,
    client: Optional[httpx.AsyncClient] = None,
    require_non_empty: bool = False,
) -> Dict[str, Any]:
    """查询上游可用模型列表并返回 `{"models": [...], "baseUrl": "..."}`。"""
    query_base, return_base, protocol = _normalize_base_url(raw_url)
    candidates = _build_candidates(query_base, protocol)
    header_variants = _build_header_variants(query_base, api_key, protocol)
    keep_messages_suffix = return_base.lower().endswith("/messages")

    errors: List[str] = []
    matched_items: Optional[List[Any]] = None
    final_base_url = return_base

    async def _run(http_client: httpx.AsyncClient) -> None:
        nonlocal matched_items, final_base_url
        for endpoint, suggested_base in candidates:
            ep_label = _short_path(endpoint)
            for idx, headers in enumerate(header_variants):
                try:
                    resp = await http_client.get(endpoint, headers=headers)
                except Exception as exc:
                    entry = f"{ep_label} -> {_format_exception(exc)}"
                    if entry not in errors:
                        errors.append(entry)
                    break  # 网络级错误无需重复换鉴权头

                if resp.status_code == 200:
                    try:
                        payload = resp.json()
                    except Exception:
                        ct = (resp.headers.get("content-type") or "").split(";")[0].strip()
                        hint = f"返回非 JSON 内容（{ct or '未知类型'}）"
                        title_m = _HTML_TITLE_RE.search(resp.text or "")
                        if title_m and "just a moment" in title_m.group(1).lower():
                            hint = "命中 Cloudflare 人机/WAF 校验"
                        entry = f"{ep_label} -> {hint}"
                        if entry not in errors:
                            errors.append(entry)
                        break

                    items, err_msg = _extract_model_items(payload)
                    if items is not None:
                        matched_items = items
                        if suggested_base and not keep_messages_suffix:
                            final_base_url = suggested_base
                        return

                    entry = f"{ep_label} -> {err_msg}"
                    if entry not in errors:
                        errors.append(entry)
                    break

                err_summary = _extract_error_message(resp)
                # 仅在鉴权失败且存在备用鉴权头时重试一次
                if resp.status_code in (401, 403) and idx + 1 < len(header_variants):
                    continue
                entry = f"{ep_label} -> {err_summary}"
                if entry not in errors:
                    errors.append(entry)
                break

    if client is not None:
        await _run(client)
    else:
        timeout = httpx.Timeout(connect=10.0, read=25.0, write=10.0, pool=10.0)
        async with httpx.AsyncClient(timeout=timeout, follow_redirects=True) as owned:
            await _run(owned)

    if matched_items is None:
        summary = "；".join(errors[:2]) if errors else "无法连接上游接口"
        raise HTTPException(
            status_code=502,
            detail=f"查询上游模型失败（{summary}），请检查 URL 与 API Key（或直接手动填写模型 ID 保存）",
        )

    models = _parse_models(matched_items, protocol)
    if require_non_empty and not models:
        raise HTTPException(status_code=404, detail="接口已连通，但未返回任何可用模型")

    return {"models": models, "baseUrl": final_base_url}
