"""生成失败、重复提交、群聊和切线的跨接口回归。"""

import asyncio
import json
import uuid

import httpx
import pytest
from fastapi import Depends
from sqlalchemy import create_engine, event, text
from sqlalchemy.orm import sessionmaker
from sqlalchemy.exc import IntegrityError

from app.api import chat_routes, companion_routes
from app.core import database
from app.core.database import Base, get_db
from app.core.security import get_current_user
from app.main import app
from app.models.entities import (
    Character, ChatMessageEntity, ChatSession, CompanionMessage,
    OfficialModel, User, WalletHold, WalletTransaction,
)


SessionLocal = sessionmaker(autoflush=False)


@pytest.fixture
def account(monkeypatch, tmp_path):
    engine = create_engine(f"sqlite:///{tmp_path / 'turns.db'}", connect_args={"check_same_thread": False})
    SessionLocal.configure(bind=engine)
    Base.metadata.create_all(bind=engine)
    monkeypatch.setattr(database, "SessionLocal", SessionLocal)
    monkeypatch.setattr(chat_routes, "SessionLocal", SessionLocal)
    uid = uuid.uuid4().hex
    with SessionLocal.begin() as db:
        user = User(id=uid, email=f"{uid}@example.invalid", nickname="测试旅人",
                    password_hash="unused", llm_channel_mode="official",
                    official_model_id=uid, wallet_balance=10)
        db.add(user)
        db.add(OfficialModel(id=uid, display_name="测试模型", model_name="mock",
                             base_url="https://example.invalid", api_key="fixture",
                             input_price_per_m=100, output_price_per_m=100))
        for name in ("A", "B"):
            db.add(Character(id=uid + name, owner_id=uid, name=name,
                             opening_message="初次见面", system_persona="角色设定" + name))

    def current_user(db=Depends(get_db)):
        return db.get(User, uid)

    monkeypatch.setitem(app.dependency_overrides, get_current_user, current_user)
    yield uid
    engine.dispose()


def client():
    return httpx.AsyncClient(transport=httpx.ASGITransport(app=app), base_url="http://test")


def assert_wallet(uid, charges):
    with SessionLocal() as db:
        assert db.get(User, uid).wallet_balance == pytest.approx(10 - charges * 0.014)
        assert db.query(WalletHold).filter_by(user_id=uid).count() == 0
        assert db.query(WalletTransaction).filter_by(user_id=uid, tx_type="usage").count() == charges


@pytest.mark.asyncio
async def test_companion_charge_replay_and_daily_limit(account, monkeypatch):
    calls = []

    async def model(messages, **kwargs):
        calls.append(messages)
        # 请求在途时修改价格，本次仍按发起时的单价结算。
        with SessionLocal.begin() as db:
            db.get(OfficialModel, account).output_price_per_m = 200
        kwargs["usage_out"].update(prompt_tokens=100, completion_tokens=40)
        yield "你好|||好久不见"

    monkeypatch.setattr(companion_routes, "stream_llm_completion", model)
    monkeypatch.setattr(chat_routes, "stream_llm_completion", model)
    base = f"/api/companions/{account}A"
    async with client() as api:
        key = {"Idempotency-Key": "same"}
        response = await api.post(base + "/send", json={"content": "你好"}, headers=key)
        assert response.status_code == 200
        data = response.json()
        assert [m["content"] for m in data["assistantMessages"]] == ["你好", "好久不见"]
        assert data["billing"]["cost"] == 0.014
        retry = await api.post(base + "/send", json={"content": "你好"}, headers=key)
        assert retry.json()["assistantMessages"] == data["assistantMessages"]
        conflict = await api.post(base + "/send", json={"content": "其他内容"}, headers=key)
        assert conflict.status_code == 409
        assert_wallet(account, 1)
        chat = (await api.get(f"/api/chats/by-character/{account}A")).json()["chat"]
        with SessionLocal.begin() as db:
            db.get(User, account).daily_spend_limit = 0.014
        for url in (base + "/send", base + "/phone/refresh", f"/api/chats/{chat['id']}/memory/draft"):
            blocked = await api.post(url, json={"content": "测试"})
            assert blocked.status_code == 402 and "上限" in blocked.json()["detail"]
        assert len(calls) == 1
        assert_wallet(account, 1)


@pytest.mark.asyncio
async def test_companion_rollback_and_retry(account, monkeypatch):
    async def model(messages, **kwargs):
        kwargs["usage_out"].update(prompt_tokens=100, completion_tokens=40)
        yield "已收到"

    def reject_usage(mapper, connection, row):
        if row.tx_type == "usage":
            raise RuntimeError("模拟提交失败")

    monkeypatch.setattr(companion_routes, "stream_llm_completion", model)
    base = f"/api/companions/{account}A"
    async with client() as api:
        args = dict(json={"content": "你好"}, headers={"Idempotency-Key": "retry"})
        event.listen(WalletTransaction, "before_insert", reject_usage)
        try:
            with pytest.raises(RuntimeError, match="模拟提交失败"):
                await api.post(base + "/send", **args)
        finally:
            event.remove(WalletTransaction, "before_insert", reject_usage)
        assert_wallet(account, 0)
        assert len((await api.get(base + "/chat")).json()["messages"]) == 1
        assert (await api.post(base + "/send", **args)).status_code == 200
        assert_wallet(account, 1)


@pytest.mark.asyncio
async def test_phone_malformed_and_percentage(account, monkeypatch):
    replies = iter(['{"memoNotes":42,"battery":"?"}', '{"battery":"87%"}'])

    async def model(messages, **kwargs):
        kwargs["usage_out"].update(prompt_tokens=100, completion_tokens=40)
        yield next(replies)

    monkeypatch.setattr(companion_routes, "stream_llm_completion", model)
    url = f"/api/companions/{account}A/phone"
    async with client() as api:
        original = (await api.get(url)).json()["phone"]
        invalid = (await api.post(url + "/refresh")).json()
        assert invalid["phone"] == original and invalid["fallbackUsed"]
        assert_wallet(account, 0)
        result = (await api.post(url + "/refresh")).json()
        assert result["phone"]["battery"] == 87
        assert (await api.get(url)).json()["phone"] == result["phone"]
        assert_wallet(account, 1)


@pytest.mark.asyncio
async def test_interleaved_companion_messages_and_cancellation(account, monkeypatch):
    ready, resume = asyncio.Event(), asyncio.Event()

    async def model(messages, **kwargs):
        if messages[-1]["content"] != "second":
            ready.set()
            await resume.wait()
        kwargs["usage_out"].update(prompt_tokens=100, completion_tokens=40)
        yield "回复一|||回复二"

    monkeypatch.setattr(companion_routes, "stream_llm_completion", model)
    base = f"/api/companions/{account}A"
    async with client() as api:
        first = asyncio.create_task(api.post(base + "/send", json={"content": "first"}))
        await asyncio.wait_for(ready.wait(), 5)
        second = await api.post(base + "/send", json={"content": "second"})
        resume.set()
        assert second.status_code == (await first).status_code == 200
        friend = second.json()["companion"]["id"]
        with SessionLocal() as db:
            rows = db.query(CompanionMessage).filter_by(friend_id=friend).order_by(CompanionMessage.seq)
            assert [m.seq for m in rows] == list(range(1, 8))
        ready.clear()
        resume.clear()
        task = asyncio.create_task(api.post(base + "/send", json={"content": "cancel"}))
        await asyncio.wait_for(ready.wait(), 5)
        task.cancel()
        with pytest.raises(asyncio.CancelledError):
            await task
        assert_wallet(account, 2)


@pytest.mark.asyncio
async def test_memory_sync_initializes_opening_and_rejects_overflow(account):
    url = f"/api/companions/{account}A/memory"
    async with client() as api:
        await api.put(url, json={"companionMemoryNote": "约好周末见面"})
        assert (await api.post(url + "/sync-to-tavern")).json()["synced"]
        room = (await api.get(f"/api/chats/by-character/{account}A")).json()
        assert room["messages"][0]["branches"] == ["初次见面"]
        cid = room["chat"]["id"]
        with SessionLocal.begin() as db:
            session = db.get(ChatSession, cid)
            assert "约好周末见面" in session.memory_note
            session.memory_note = "旧" * 3999
            version = session.memory_version
        assert (await api.post(url + "/sync-to-tavern")).status_code == 409
        with SessionLocal() as db:
            session = db.get(ChatSession, cid)
            assert session.memory_note == "旧" * 3999 and session.memory_version == version


@pytest.mark.asyncio
async def test_worldline_roundtrip_and_stale_edit(account):
    async with client() as api:
        cid = (await api.get(f"/api/chats/by-character/{account}A")).json()["chat"]["id"]
        url = f"/api/chats/{cid}"
        with SessionLocal.begin() as db:
            session = db.get(ChatSession, cid)
            session.memory_note, session.merged_summary = "主线", "主线摘要"
            version = session.memory_version
        await api.put(url + "/story-state", json={"location": "海边"})
        fork = (await api.post(url + "/worldlines/fork", json={"name": "支线"})).json()
        assert "snapshotMemory" not in str(fork["worldlines"])
        await api.put(url + "/story-state", json={"location": "山顶"})
        with SessionLocal.begin() as db:
            session = db.get(ChatSession, cid)
            session.memory_note, session.merged_summary = "支线", "支线摘要"
        for line, name, location in [("main", "主线", "海边"), (fork["createdWorldlineId"], "支线", "山顶")]:
            assert (await api.post(f"{url}/worldlines/{line}/switch")).status_code == 200
            with SessionLocal() as db:
                session = db.get(ChatSession, cid)
                assert session.memory_note == name and session.merged_summary == name + "摘要"
                assert json.loads(session.story_state_json)["variables"]["location"] == location
                assert session.memory_version > version
                version = session.memory_version
            stale = await api.put(url + "/memory", json={"expectedVersion": version - 1, "note": "旧编辑"})
            assert stale.status_code == 409


@pytest.mark.asyncio
async def test_prompt_exclusion_and_group_regeneration(account, monkeypatch):
    calls = []
    monkeypatch.setattr(chat_routes.generation_hub, "start_generation", lambda **kw: calls.append(kw))
    async with client() as api:
        cid = (await api.get(f"/api/chats/by-character/{account}A")).json()["chat"]["id"]
        url = f"/api/chats/{cid}"
        with SessionLocal.begin() as db:
            db.get(ChatSession, cid).memory_note = "记忆标记"
        cfg = {"excludedBlockIds": ["memory_summary", "history_1"], "authorNote": "导演标记"}
        await api.put(url + "/context-compiler/config", json=cfg)
        await api.put(url + "/group", json={"enabled": True, "memberCharacterIds": [account + "A", account + "B"]})
        group = {"content": "继续", "mentionedCharacterIds": [account + "B"], "directorInstruction": "保持轻快"}
        for route, payload, speaker in [
            ("messages", {"content": "你好"}, "A"), ("regenerate", {}, "A"),
            ("group/turn", group, "B"), ("regenerate", {}, "B"), ("regenerate/prepare", {}, "B"),
        ]:
            response = await api.post(f"{url}/{route}", json=payload)
            assert response.status_code == 200, response.text
            msg = response.json()["assistantMessage"]
            if route.endswith("prepare"):
                prompt = str(response.json()["promptMessages"])
            else:
                call = calls.pop()
                assert call["char_name"] == speaker
                prompt = str(call["prompt_messages"])
            assert "记忆标记" not in prompt and "初次见面" not in prompt
            assert "导演标记" in prompt and "角色设定" + speaker in prompt
            if speaker == "B":
                assert msg["speakerName"] == "B" and "保持轻快" in prompt
            with SessionLocal.begin() as db:
                row = db.get(ChatMessageEntity, msg["id"])
                row.status = "done"
                row.branches_json = json.dumps(["已收到"] * len(msg["branches"]))


def test_companion_sequence_migration_preserves_old_rows(monkeypatch):
    legacy = create_engine("sqlite://")
    monkeypatch.setattr(database, "engine", legacy)
    with legacy.begin() as conn:
        conn.execute(text("CREATE TABLE users (id TEXT PRIMARY KEY, custom_llm_model TEXT)"))
        conn.execute(text("INSERT INTO users VALUES ('u', 'story')"))
        conn.execute(text("CREATE TABLE companion_messages (id TEXT PRIMARY KEY, friend_id TEXT, seq INT, created_at INT)"))
        conn.execute(text("INSERT INTO companion_messages VALUES ('a','x',1,1), ('b','x',1,2), ('c','y',9,1)"))
    database.run_lightweight_migrations()
    database.run_lightweight_migrations()
    with legacy.connect() as conn:
        assert conn.execute(text("SELECT custom_llm_model, companion_llm_json FROM users")).one() == ("story", "{}")
        rows = conn.execute(text("SELECT id, seq FROM companion_messages ORDER BY id")).all()
        assert rows == [("a", 1), ("b", 2), ("c", 9)]
        with pytest.raises(IntegrityError):
            conn.execute(text("INSERT INTO companion_messages VALUES ('d','x',2,3)"))
    legacy.dispose()


@pytest.mark.asyncio
async def test_concurrent_settlement_respects_remaining_limit(account, monkeypatch):
    ready, resume = asyncio.Event(), asyncio.Event()

    async def model(messages, **kwargs):
        if messages[-1]["content"] == "slow":
            ready.set()
            await resume.wait()
        kwargs["usage_out"].update(prompt_tokens=100, completion_tokens=40)
        yield "已收到"

    monkeypatch.setattr(companion_routes, "stream_llm_completion", model)
    with SessionLocal.begin() as db:
        db.get(User, account).daily_spend_limit = 0.02
    async with client() as api:
        url = f"/api/companions/{account}A/send"
        pending = asyncio.create_task(api.post(url, json={"content": "slow"}))
        await asyncio.wait_for(ready.wait(), 5)
        assert (await api.post(url, json={"content": "fast"})).status_code == 200
        resume.set()
        assert (await pending).status_code == 402
        assert_wallet(account, 1)


@pytest.mark.asyncio
async def test_background_summary_skips_charge_after_worldline_change(account, monkeypatch):
    async with client() as api:
        cid = (await api.get(f"/api/chats/by-character/{account}A")).json()["chat"]["id"]
        with SessionLocal.begin() as db:
            db.get(ChatSession, cid).memory_options_json = json.dumps({
                "autoSummarize": True, "chunkSize": 2, "activeWindow": 4,
            })
            for seq in range(2, 7):
                db.add(ChatMessageEntity(chat_id=cid, seq=seq, role="user", status="done",
                                         branches_json=json.dumps([f"第{seq}条"])))

        switches = []

        async def model(messages, **kwargs):
            response = await api.post(f"/api/chats/{cid}/worldlines/fork", json={"name": "新线"})
            switches.append(response.status_code)
            kwargs["usage_out"].update(prompt_tokens=100, completion_tokens=40)
            yield "旧线摘要"

        monkeypatch.setattr(chat_routes, "stream_llm_completion", model)
        await chat_routes._merge_archived(cid, account)
        assert switches == [200]
        assert_wallet(account, 0)
        with SessionLocal() as db:
            assert not db.get(ChatSession, cid).merged_summary


@pytest.mark.asyncio
async def test_excluded_history_stays_out_of_archive_and_recall(account):
    async with client() as api:
        url = f"/api/chats/by-character/{account}A"
        cid = (await api.get(url)).json()["chat"]["id"]
        with SessionLocal.begin() as db:
            session = db.get(ChatSession, cid)
            session.memory_options_json = json.dumps({"chunkSize": 2, "activeWindow": 4})
            for seq in range(2, 7):
                db.add(ChatMessageEntity(chat_id=cid, seq=seq, role="user", status="done",
                                         branches_json=json.dumps([f"秘密约定第{seq}楼"])))
        preview = (await api.get(url + "?preview=true")).json()
        assert "秘密约定第2楼" in str(preview["messages"])
        cfg = {"excludedBlockIds": ["history_2"]}
        await api.put(f"/api/chats/{cid}/context-compiler/config", json=cfg)
        preview = (await api.get(url + "?preview=true")).json()
        assert "秘密约定第2楼" not in str(preview["messages"])
        assert "秘密约定第6楼" in str(preview["messages"])


@pytest.mark.asyncio
async def test_companion_model_selection_is_independent(account, monkeypatch):
    calls = []
    settings = companion_routes.get_settings()
    monkeypatch.setattr(settings, "llm_api_key", "global-test")
    monkeypatch.setattr(settings, "llm_models", "global-chat")
    with SessionLocal.begin() as db:
        user = db.get(User, account)
        user.saved_llm_models_json = json.dumps([
            dict(id="mine", label="私人", model="private", baseUrl="https://saved.invalid/v1", apiKey="saved-test"),
            dict(id="disabled", model="hidden", enabled=False, apiKey="disabled-test"),
        ])
        db.add(OfficialModel(id=account + "2", display_name="伴侣官方", model_name="paid",
                             base_url="https://example.invalid", api_key="paid-test",
                             input_price_per_m=100, output_price_per_m=100))

    async def model(messages, **kwargs):
        official = kwargs["official_model"]
        snapshot = kwargs["user"]
        calls.append((official.model_name if official else snapshot.custom_llm_model,
                      official.api_key if official else snapshot.custom_llm_api_key))
        kwargs["usage_out"].update(prompt_tokens=100, completion_tokens=40)
        yield '{"battery":"89%"}' if len(calls) == 2 else "你好"

    monkeypatch.setattr(companion_routes, "stream_llm_completion", model)
    base = f"/api/companions/{account}A"
    url = "/api/companion-model"
    async with client() as api:
        options = await api.get(url)
        assert options.json()["channel"] == "follow"
        assert [m["id"] for m in options.json()["saved"]] == ["mine"]
        assert "saved-test" not in options.text and "paid-test" not in options.text
        for channel, mid in [("saved", "other"), ("saved", "disabled"), ("global", "unknown"),
                             ("official", "unknown")]:
            assert (await api.put(url, json=dict(channel=channel, modelId=mid))).status_code == 409
        custom = dict(channel="custom", modelId="solo", baseUrl="https://custom.invalid/v1/chat/completions")
        assert (await api.put(url, json=custom)).status_code == 400
        res = await api.put(url, json=dict(**custom, apiKey="custom-test"))
        assert res.json()["baseUrl"] == "https://custom.invalid/v1"
        assert "custom-test" not in res.text and "custom-test" not in (await api.get(url)).text
        assert (await api.post(base + "/send", json={"content": "早"})).status_code == 200
        assert (await api.post(base + "/phone/refresh")).json()["phone"]["battery"] == 89
        for channel, mid in [("global", "global-chat"), ("saved", "mine"), ("official", account + "2")]:
            assert (await api.put(url, json=dict(channel=channel, modelId=mid))).status_code == 200
            assert (await api.post(base + "/send", json={"content": "晚安"})).status_code == 200
        assert_wallet(account, 1)
        with SessionLocal.begin() as db:
            user = db.get(User, account)
            assert user.llm_channel_mode == "official" and user.official_model_id == account
            assert not user.custom_llm_api_key and not user.custom_llm_model
            db.get(OfficialModel, account + "2").is_enabled = False
        assert (await api.post(base + "/send", json={"content": "停用"})).status_code == 409
        assert (await api.put(url, json={"channel": "follow"})).status_code == 200
        assert (await api.post(base + "/send", json={"content": "跟随"})).status_code == 200
    assert calls == [("solo", "custom-test"), ("solo", "custom-test"), ("global-chat", "global-test"),
                     ("private", "saved-test"), ("paid", "paid-test"), ("mock", "fixture")]
    assert_wallet(account, 2)


@pytest.mark.asyncio
async def test_companion_custom_endpoint_and_failed_retry(account, monkeypatch):
    from app.services import llm_client

    calls = []

    def upstream(request):
        calls.append((str(request.url), json.loads(request.content)["model"], request.headers["authorization"]))
        if len(calls) == 1:
            return httpx.Response(503)
        return httpx.Response(200, text='data: {"choices":[{"delta":{"content":"早安"}}]}\n\ndata: [DONE]\n')

    async with httpx.AsyncClient(transport=httpx.MockTransport(upstream)) as mock, client() as api:
        monkeypatch.setattr(llm_client, "get_shared_http_client", lambda: mock)
        config = dict(channel="custom", modelId="solo", baseUrl="https://custom.invalid/v1", apiKey="custom-test")
        assert (await api.put("/api/companion-model", json=config)).status_code == 200
        url = f"/api/companions/{account}A/send"
        request = dict(json={"content": "早"}, headers={"Idempotency-Key": "retry"})
        failed = await api.post(url, **request)
        assert failed.status_code == 502
        with SessionLocal() as db:
            greeting = db.query(CompanionMessage).one()
            assert greeting.seq == 1 and greeting.role == "assistant"
        success = await api.post(url, **request)
        assert success.json()["assistantMessages"][0]["content"] == "早安"
        assert (await api.put("/api/companion-model", json={"channel": "follow"})).status_code == 200
        replay = await api.post(url, **request)
        assert replay.json()["assistantMessages"] == success.json()["assistantMessages"]
        assert calls == [("https://custom.invalid/v1/chat/completions", "solo", "Bearer custom-test")] * 2
        assert_wallet(account, 0)
