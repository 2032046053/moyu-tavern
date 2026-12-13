import asyncio
import json
from types import SimpleNamespace

import pytest
from fastapi import HTTPException

from app.api.chat_routes import _resolve_context_budget
from app.services import gemini_plan as plan
from app.services.llm_client import stream_llm_completion


@pytest.fixture
def gemini_owner(monkeypatch):
    monkeypatch.setattr(plan, "_safe_agy_cwd", lambda: ".")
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


def test_prompt_keeps_depth_and_tail_instructions_in_order():
    messages = [
        {"role": role, "content": value} for role, value in (
            ("system", "角色"), ("system", "语气"), ("user", "问候"),
            ("system", "深度指令"), ("assistant", "欢迎"), ("user", "再问"),
            ("system", "本轮指令"), ("assistant", "续写开头"),
        )
    ]
    prompt = plan.build_prompt(messages)
    positions = [prompt.index(m["content"]) for m in messages]
    assert positions == sorted(positions)
    assert prompt.startswith("[System Instructions]\n角色\n\n语气\n\n[Chat History]")
    assert prompt.endswith("Assistant: 续写开头")


def _mock_stream(monkeypatch, owner, proc):
    async def spawn(*args, **kwargs):
        return proc

    monkeypatch.setattr(plan, "_spawn_agy", spawn)
    return stream_llm_completion([{"role": "user", "content": "hi"}], user=owner)


_DELTA = b'{"event":"step_update","step_update":{"text_delta":"hi"}}\n'
_SUCCESS = b'{"event":"result","result":{"status":"SUCCESS"}}\n'


@pytest.mark.asyncio
@pytest.mark.parametrize("tail,code,reason", [
    ([], 0, "成功终态"),
    ([_SUCCESS], 3, "退出码 3"),
    ([b'{"event":"result","result":{"status":"CANCELLED"}}'], 0, "中断"),
])
async def test_partial_stream_is_not_success(gemini_owner, monkeypatch, tail, code, reason):
    proc = _FakeProc([_DELTA, *tail], returncode=code)
    stream = _mock_stream(monkeypatch, gemini_owner, proc)
    assert await anext(stream) == "hi"
    with pytest.raises(RuntimeError, match=reason):
        await anext(stream)
    assert proc.returncode is not None


@pytest.mark.asyncio
async def test_stdout_can_progress_while_stdin_is_blocked(gemini_owner, monkeypatch):
    proc = _FakeProc([_DELTA, _SUCCESS])
    drained = asyncio.Event()
    proc.stdin.drain = drained.wait
    stream = _mock_stream(monkeypatch, gemini_owner, proc)
    assert await asyncio.wait_for(anext(stream), 1) == "hi"
    drained.set()
    assert [text async for text in stream] == []
    assert proc.stdin.closed and not proc.killed


@pytest.mark.asyncio
@pytest.mark.parametrize("blocked", ["read", "exit"])
async def test_stream_timeout_and_bounded_shutdown(gemini_owner, monkeypatch, blocked):
    proc = _FakeProc([_DELTA, _SUCCESS])
    never = asyncio.Event()
    if blocked == "read":
        proc.stdout.readline = never.wait
    else:
        proc.wait = never.wait
    monkeypatch.setattr(plan, "_STREAM_TIMEOUT", 0.1)
    monkeypatch.setattr(plan, "_EXIT_TIMEOUT", 0.02)
    stream = _mock_stream(monkeypatch, gemini_owner, proc)
    with pytest.raises(RuntimeError, match="超时"):
        await asyncio.wait_for(_consume(stream), 1)
    assert proc.killed and proc.stdin.closed


async def _consume(stream):
    return [text async for text in stream]


def test_local_gemini_imports_cleanly():
    import local_gemini

    assert callable(local_gemini.main)


@pytest.mark.asyncio
async def test_hybrid_prepare_commit_and_regenerate_preserve_cloud_session_no_wallet():
    from sqlalchemy import create_engine
    from sqlalchemy.orm import Session
    from app.api.chat_routes import (
        CommitLocalReplyRequest,
        PrepareLocalMessageRequest,
        PrepareLocalRegenerateRequest,
        commit_local_chat_reply,
        prepare_local_chat_message,
        prepare_local_regenerate,
    )
    from app.core.database import Base
    from app.models.entities import Character, ChatMessageEntity, ChatSession, User
    from app.services.seed_data import seed_defaults_if_empty

    engine = create_engine("sqlite:///:memory:")
    Base.metadata.create_all(engine)
    with Session(engine) as db:
        seed_defaults_if_empty(db)
        user = User(
            id="u_hybrid",
            email="hybrid@example.com",
            nickname="原客户端旅人",
            password_hash="x",
            llm_channel_mode="official",
            wallet_balance=0.0,
        )
        char = db.get(Character, "char_seraphina")
        assert char is not None
        sess = ChatSession(
            id="chat_hybrid",
            user_id=user.id,
            character_id=char.id,
            preset_id="preset_default",
        )
        db.add_all([user, sess])
        db.commit()

        # 1. prepare：即便余额 0 且选择官方通道，混合本机订阅也绝不报 402，直接组装完整 promptMessages
        prep = await prepare_local_chat_message(
            "chat_hybrid",
            PrepareLocalMessageRequest(
                content="今晚的星象如何？",
                localModel="gemini-4-neon-high",
                localContextLimit=1000000,
            ),
            current_user=user,
            db=db,
        )
        assert prep["branchIndex"] == 0
        assert prep["contextLimitTokens"] == 1000000
        assert len(prep["promptMessages"]) >= 2
        assert any("今晚的星象如何" in m["content"] for m in prep["promptMessages"])
        ai_id = prep["assistantMessage"]["id"]

        # 2. commit-local：解析 <status> 并回写到云端会话消息
        committed = commit_local_chat_reply(
            "chat_hybrid",
            ai_id,
            CommitLocalReplyRequest(
                branchIndex=0,
                rawContent=(
                    '她抬眸望向夜空。「星轨今夜格外清澈。」\n'
                    '<status>{"timeText":"23:10 晴","location":"观测塔顶","mood":"欣喜","affinity":68,"innerThought":"他果然来了。"}</status>'
                ),
                status="done",
            ),
            current_user=user,
            db=db,
        )
        assert committed["content"] == "她抬眸望向夜空。「星轨今夜格外清澈。」"
        assert committed["statusData"] is not None
        assert committed["statusData"]["affinity"] == 68
        assert committed["statusData"]["innerThought"] == "他果然来了。"

        stored = db.get(ChatMessageEntity, ai_id)
        assert stored is not None
        assert stored.status == "done"
        db.expire_all()
        assert json.loads(stored.status_data_json) == committed["message"]["statusData"] == committed["statusData"]
        assert user.wallet_balance == 0.0

        # 3. regenerate/prepare：追加新分支并返回完整历史 promptMessages
        regen = await prepare_local_regenerate(
            "chat_hybrid",
            PrepareLocalRegenerateRequest(
                localModel="gemini-4-neon-high",
                localContextLimit=1000000,
            ),
            current_user=user,
            db=db,
        )
        assert regen["branchIndex"] == 1
        assert len(regen["assistantMessage"]["branches"]) == 2
        assert any("今晚的星象如何" in m["content"] for m in regen["promptMessages"])

        failed = commit_local_chat_reply(
            sess.id, ai_id, CommitLocalReplyRequest(branchIndex=1, rawContent="   "), user, db
        )["message"]
        assert failed["status"] == "error"
        assert failed["activeBranchIndex"] == 0
        assert failed["branches"][0] == committed["content"]
        assert failed["statusData"] == committed["statusData"]

