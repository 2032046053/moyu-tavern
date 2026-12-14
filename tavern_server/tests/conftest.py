"""Pytest 共享夹具：按用例隔离内存限流窗口，确保单用例内仍严格验证 429 防爆破行为。"""

import pytest

from app.core.rate_limit import reset_all_rate_limits


@pytest.fixture(autouse=True)
def _isolate_rate_limit_buckets():
    reset_all_rate_limits()
    yield
    reset_all_rate_limits()
