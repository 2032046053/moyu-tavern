"""轻量级内存滑动窗口限流与防爆破守卫（零外部依赖）。"""

from __future__ import annotations

import os
import threading
import time
from collections import defaultdict, deque
from typing import Deque, Dict, Tuple

from fastapi import HTTPException, Request, status


_LOCK = threading.Lock()
_BUCKETS: Dict[str, Deque[float]] = defaultdict(deque)


def _is_disabled() -> bool:
    return os.getenv("TAVERN_RATE_LIMIT_DISABLED", "").strip().lower() in (
        "1",
        "true",
        "yes",
    )


def get_client_ip(request: Request | None) -> str:
    if request is None:
        return "local"
    xff = (request.headers.get("x-forwarded-for") or "").strip()
    if xff:
        first = xff.split(",")[0].strip()
        if first:
            return first[:64]
    xri = (request.headers.get("x-real-ip") or "").strip()
    if xri:
        return xri[:64]
    if request.client and request.client.host:
        return str(request.client.host)[:64]
    return "unknown"


def _prune(dq: Deque[float], now: float, window_seconds: int) -> None:
    cutoff = now - float(window_seconds)
    while dq and dq[0] <= cutoff:
        dq.popleft()


def check_rate_limit(
    bucket: str,
    key: str,
    *,
    max_attempts: int,
    window_seconds: int,
) -> Tuple[bool, int]:
    """检查当前 key 是否超限（不写入记录），返回 (是否允许, 剩余等待秒数)。"""
    if _is_disabled():
        return True, 0
    full_key = f"{bucket}:{key}"
    now = time.monotonic()
    with _LOCK:
        dq = _BUCKETS.get(full_key)
        if not dq:
            return True, 0
        _prune(dq, now, window_seconds)
        if len(dq) >= max_attempts:
            retry_after = max(1, int(window_seconds - (now - dq[0])) + 1)
            return False, retry_after
        return True, 0


def record_attempt(bucket: str, key: str, *, window_seconds: int) -> int:
    """记录一次触发（如登录失败、兑换码猜错或注册请求），返回窗口内当前次数。"""
    if _is_disabled():
        return 0
    full_key = f"{bucket}:{key}"
    now = time.monotonic()
    with _LOCK:
        dq = _BUCKETS[full_key]
        _prune(dq, now, window_seconds)
        dq.append(now)
        # 轻量清理空桶，防止长时间运行内存缓慢增长
        if len(_BUCKETS) > 10000:
            stale = [k for k, v in _BUCKETS.items() if not v or (now - v[-1]) > 3600]
            for k in stale[:2000]:
                _BUCKETS.pop(k, None)
        return len(dq)


def clear_attempts(bucket: str, key: str) -> None:
    full_key = f"{bucket}:{key}"
    with _LOCK:
        _BUCKETS.pop(full_key, None)


def reset_all_rate_limits() -> None:
    """供自动化测试与运维重置使用。"""
    with _LOCK:
        _BUCKETS.clear()


def enforce_rate_limit(
    bucket: str,
    key: str,
    *,
    max_attempts: int,
    window_seconds: int,
    detail: str = "操作过于频繁，请稍后再试",
    record_error_source: str = "security",
) -> None:
    allowed, retry_after = check_rate_limit(
        bucket, key, max_attempts=max_attempts, window_seconds=window_seconds
    )
    if not allowed:
        try:
            from ..services.admin_ops import record_system_error

            record_system_error(
                message=f"触发防爆破限流 [{bucket}] key={key[:48]} retry_after={retry_after}s",
                source=record_error_source,
                category="rate_limit",
                status_code=429,
            )
        except Exception:
            pass
        raise HTTPException(
            status_code=status.HTTP_429_TOO_MANY_REQUESTS,
            detail=f"{detail}（约 {retry_after} 秒后再试）",
            headers={"Retry-After": str(retry_after)},
        )
