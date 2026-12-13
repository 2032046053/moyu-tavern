import json
from types import SimpleNamespace

import pytest

from app.api.chat_routes import _resolve_context_budget
from app.services import gemini_plan as plan
from app.services.llm_client import stream_llm_completion


@pytest.fixture
def gemini_owner(monkeypatch):
    monkeypatch.setattr(plan, "_connection", None)
    plan.connect(plan.GeminiPlan("alice", "gemini-4-neon-high", "high"))
    return SimpleNamespace(id="alice", llm_channel_mode="official")


def test_isolated_gemini_budget_no_wallet(gemini_owner):
    budget = _resolve_context_budget(None, gemini_owner, SimpleNamespace(context_limit_tokens=0))
    assert budget["officialModel"] is None
    assert budget["activeModel"] == "gemini-4-neon-high"
    assert budget["contextLimitTokens"] == 1_000_000
    assert budget["channelMode"] == "gemini_plan"
    assert plan.for_user(SimpleNamespace(id="bob")) is None
    assert plan.for_user(None) is None


def test_normalize_usage_matches_agy_json():
    raw = {
        "status": "SUCCESS",
        "command": {
            "name": "usage",
            "data": {
                "groups": [
                    {
                        "name": "Gemini Models",
                        "buckets": [
                            {"id": "gemini-weekly", "name": "Weekly", "window": "weekly", "remaining_fraction": 0.8},
                            {"id": "gemini-5h", "name": "5h", "window": "5h", "remaining_fraction": 0.86},
                        ],
                    }
                ]
            },
        },
    }
    norm = plan._normalize_usage(raw)
    assert norm["remaining_5h_fraction"] == pytest.approx(0.86)
    assert norm["remaining_weekly_fraction"] == pytest.approx(0.8)
    assert len(norm["buckets"]) == 2


@pytest.mark.asyncio
async def test_list_models_parses_tab_catalog(monkeypatch):
    async def fake_run(args, stdin_text=None, timeout=60.0):
        assert args == ["models"]
        return (
            0,
            "Fetching available models...\n"
            "gemini-4-neon-high\tGemini 4 Neon (High)\n"
            "gemini-4-hydrogen-low\tGemini 4 Hydrogen (Low)\n",
            "",
        )

    monkeypatch.setattr(plan, "_run_agy", fake_run)
    models = await plan.list_models()
    assert models == [
        {"model": "gemini-4-neon-high", "name": "Gemini 4 Neon (High)", "effort": "high"},
        {"model": "gemini-4-hydrogen-low", "name": "Gemini 4 Hydrogen (Low)", "effort": "low"},
    ]


class _FakePipe:
    def __init__(self, lines):
        self._lines = list(lines)

    async def readline(self):
        return self._lines.pop(0) if self._lines else b""

    async def read(self):
        return b"".join(self._lines)


class _FakeStdin:
    def __init__(self):
        self.buf = bytearray()
        self.closed = False

    def write(self, data):
        self.buf.extend(data)

    async def drain(self):
        pass

    def close(self):
        self.closed = True


class _FakeProc:
    def __init__(self, stdout_lines, stderr_bytes=b"", returncode=0):
        self.stdin = _FakeStdin()
        self.stdout = _FakePipe(stdout_lines)
        self.stderr = _FakePipe([stderr_bytes] if stderr_bytes else [])
        self.returncode = None
        self._final_rc = returncode
        self.killed = False

    def kill(self):
        self.killed = True
        self.returncode = -9

    async def wait(self):
        if self.returncode is None:
            self.returncode = self._final_rc
        return self.returncode


@pytest.mark.asyncio
async def test_stream_safe_flags_and_deltas(gemini_owner, monkeypatch):
    captured = {}
    lines = [
        (json.dumps({"event": "step_update", "step_update": {"text_delta": "早安"}}) + "\n").encode("utf-8"),
        (json.dumps({"event": "step_update", "step_update": {"text_delta": "，旅人。"}}) + "\n").encode("utf-8"),
        (
            json.dumps({
                "event": "result",
                "result": {
                    "status": "SUCCESS",
                    "usage": {"input_tokens": 120, "output_tokens": 12, "thinking_tokens": 4, "cache_read_tokens": 30},
                },
            })
            + "\n"
        ).encode("utf-8"),
    ]
    fake_proc = _FakeProc(lines)

    async def fake_spawn(args, *, cwd=None):
        captured["args"] = list(args)
        captured["cwd"] = cwd
        return fake_proc

    monkeypatch.setattr(plan, "_spawn_agy", fake_spawn)
    usage = {}
    parts = [
        p
        async for p in stream_llm_completion(
            [{"role": "system", "content": "扮演角色"}, {"role": "user", "content": "你好"}],
            user=gemini_owner,
            usage_out=usage,
        )
    ]
    assert parts == ["早安", "，旅人。"]
    assert "--dangerously-skip-permissions" not in captured["args"]
    assert "--output-format" in captured["args"]
    assert "stream-json" in captured["args"]
    assert fake_proc.killed is False
    assert usage["prompt_tokens"] == 120
    assert usage["completion_tokens"] == 12
    assert usage["cached_tokens"] == 30


@pytest.mark.asyncio
async def test_stream_kills_process_on_early_close(gemini_owner, monkeypatch):
    lines = [
        (json.dumps({"event": "step_update", "step_update": {"text_delta": "第一段"}}) + "\n").encode("utf-8"),
        (json.dumps({"event": "step_update", "step_update": {"text_delta": "第二段"}}) + "\n").encode("utf-8"),
    ]
    fake_proc = _FakeProc(lines)

    async def fake_spawn(args, *, cwd=None):
        return fake_proc

    monkeypatch.setattr(plan, "_spawn_agy", fake_spawn)
    agen = stream_llm_completion([{"role": "user", "content": "hi"}], user=gemini_owner)
    first = await agen.__anext__()
    assert first == "第一段"
    await agen.aclose()
    assert fake_proc.killed is True


def test_local_gemini_imports_cleanly():
    import local_gemini

    assert callable(local_gemini.main)
