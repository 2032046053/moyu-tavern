import asyncio
import json
import uuid

import pytest
from httpx import ASGITransport, AsyncClient
from sqlalchemy import select

from app.core.database import Base, SessionLocal, engine, run_lightweight_migrations
from app.core.security import create_access_token, hash_password
from app.main import app
from app.models.entities import Character, ChatMessageEntity, User
from app.services.seed_data import seed_defaults_if_empty
from app.workers import generation_hub as gen_hub_module
from app.workers.generation_hub import generation_hub


def _ensure_user_and_char(email: str) -> tuple[str, str, str]:
    Base.metadata.create_all(bind=engine)
    run_lightweight_migrations()
    with SessionLocal() as db:
        seed_defaults_if_empty(db)
        user = db.query(User).filter(User.email == email).first()
        if not user:
            user = User(
                email=email,
                password_hash=hash_password("TestPass123!"),
                nickname="中断删发测试员",
                is_active=True,
                custom_llm_base_url="https://mock.upstream.invalid/v1",
                custom_llm_api_key="sk-mock-abort-test",
                custom_llm_model="mock-abort-model",
            )
            db.add(user)
            db.commit()
            db.refresh(user)
        char = db.query(Character).filter(Character.is_official.is_(True)).first()
        if not char:
            char = Character(
                owner_id=user.id,
                is_official=False,
                name="测试守夜人",
                title="中断删发回归测试角色",
                tagline="用于验证中断生成并删除后重发不串台",
                system_persona="你是酒馆里的温柔守夜人。",
                opening_message="夜色正好，欢迎来到墨屿酒馆。",
                initial_location="酒馆内室",
                initial_affinity=65,
                enable_status_bar=False,
            )
            db.add(char)
            db.commit()
            db.refresh(char)
        token = create_access_token(user.id, token_version=int(user.token_version or 0))
        return user.id, token, char.id


async def _wait_task_finished(task_id: str, timeout: float = 4.0) -> None:
    task_state = generation_hub.get_task(task_id)
    if task_state is None:
        return
    loop = asyncio.get_running_loop()
    deadline = loop.time() + timeout
    while not task_state.finished:
        if loop.time() > deadline:
            raise TimeoutError(f"Task {task_id} did not finish within {timeout}s")
        await asyncio.sleep(0.02)


@pytest.mark.asyncio
async def test_abort_delete_and_resend_never_uses_aborted_prompt(monkeypatch):
    """发送 A -> 中断生成 -> 删除 A（联动删空壳 AI）-> 发送 B：B 绝不能携带 A 或中断占位进入上下文。"""
    _, token, char_id = _ensure_user_and_char(f"abort_del_b_{uuid.uuid4().hex[:8]}@moyu.test")
    headers = {"Authorization": f"Bearer {token}"}

    captured_prompts: list[list[dict]] = []
    turn1_started = asyncio.Event()
    turn1_release = asyncio.Event()

    async def _fake_stream_llm(**kwargs):
        usage_out = kwargs.get("usage_out")
        if isinstance(usage_out, dict):
            usage_out["is_demo"] = True
        msgs = kwargs.get("messages") or []
        captured_prompts.append(msgs)
        call_idx = len(captured_prompts)
        if call_idx == 1:
            turn1_started.set()
            await asyncio.wait_for(turn1_release.wait(), timeout=5.0)
            yield "这是一段不该落库的旧回复：苹果派"
        else:
            yield "收到你的新主题：宇宙飞船已启航！"

    monkeypatch.setattr(gen_hub_module, "stream_llm_completion", _fake_stream_llm)

    transport = ASGITransport(app=app)
    async with AsyncClient(transport=transport, base_url="http://test") as client:
        init_res = await client.get(f"/api/chats/by-character/{char_id}", headers=headers)
        assert init_res.status_code == 200
        chat_id = init_res.json()["chat"]["id"]

        # 1. 发送旧消息 A，在首字吐出前挂起
        res_a = await client.post(
            f"/api/chats/{chat_id}/messages",
            headers=headers,
            json={"content": "旧消息暗语：苹果派一号"},
        )
        assert res_a.status_code == 200
        data_a = res_a.json()
        task_a = data_a["taskId"]
        user_a_id = data_a["userMessage"]["id"]
        ai_a_id = data_a["assistantMessage"]["id"]

        await asyncio.wait_for(turn1_started.wait(), timeout=4.0)

        # 2. 中断任务 A，并立即校验同步探针与会话拉取均不再暴露已中断任务
        abort_res = await client.post(f"/api/tasks/{task_a}/abort", headers=headers)
        assert abort_res.status_code == 200

        sync_res = await client.get(f"/api/chats/{chat_id}/sync-state", headers=headers)
        assert sync_res.status_code == 200
        assert sync_res.json()["activeTask"] is None

        session_res = await client.get(f"/api/chats/by-character/{char_id}", headers=headers)
        assert session_res.status_code == 200
        assert session_res.json()["activeTask"] is None

        await _wait_task_finished(task_a)
        state_a = generation_hub.get_task(task_a)
        assert state_a is not None
        assert state_a.aborted is True

        # 3. 删除用户消息 A -> 后端应联动删除紧随其后的空壳中断 AI 占位
        del_res = await client.delete(f"/api/messages/{user_a_id}", headers=headers)
        assert del_res.status_code == 200
        del_payload = del_res.json()
        assert user_a_id in del_payload.get("deletedMessageIds", [])
        assert ai_a_id in del_payload.get("deletedMessageIds", [])

        with SessionLocal() as db:
            assert db.get(ChatMessageEntity, user_a_id) is None
            assert db.get(ChatMessageEntity, ai_a_id) is None

        # 4. 重新发送全新消息 B
        res_b = await client.post(
            f"/api/chats/{chat_id}/messages",
            headers=headers,
            json={"content": "全新话题：宇宙飞船二号"},
        )
        assert res_b.status_code == 200
        task_b = res_b.json()["taskId"]
        await _wait_task_finished(task_b)

        assert len(captured_prompts) == 2
        prompt_b_text = json.dumps(captured_prompts[1], ensure_ascii=False)
        assert "宇宙飞船二号" in prompt_b_text
        assert "苹果派一号" not in prompt_b_text
        assert "（已中断生成）" not in prompt_b_text

        status_b = await client.get(f"/api/tasks/{task_b}/status", headers=headers)
        assert status_b.status_code == 200
        assert "宇宙飞船已启航" in status_b.json()["content"]


@pytest.mark.asyncio
async def test_delete_message_without_prior_abort_cancels_active_task_and_isolates_next_turn(
    monkeypatch,
):
    """即使客户端 /abort 丢包或延迟，直接 DELETE 旧消息也必须立即取消旧任务且不污染下一条。"""
    _, token, char_id = _ensure_user_and_char(f"del_no_abort_{uuid.uuid4().hex[:8]}@moyu.test")
    headers = {"Authorization": f"Bearer {token}"}

    captured_prompts: list[list[dict]] = []
    turn1_started = asyncio.Event()
    turn1_release = asyncio.Event()

    async def _fake_stream_llm(**kwargs):
        usage_out = kwargs.get("usage_out")
        if isinstance(usage_out, dict):
            usage_out["is_demo"] = True
        msgs = kwargs.get("messages") or []
        captured_prompts.append(msgs)
        if len(captured_prompts) == 1:
            turn1_started.set()
            await asyncio.wait_for(turn1_release.wait(), timeout=5.0)
            yield "残留的红玫瑰内容"
        else:
            yield "深海中的蓝鲸鱼回应了你。"

    monkeypatch.setattr(gen_hub_module, "stream_llm_completion", _fake_stream_llm)

    transport = ASGITransport(app=app)
    async with AsyncClient(transport=transport, base_url="http://test") as client:
        init_res = await client.get(f"/api/chats/by-character/{char_id}", headers=headers)
        chat_id = init_res.json()["chat"]["id"]

        res_a = await client.post(
            f"/api/chats/{chat_id}/messages",
            headers=headers,
            json={"content": "旧指令：红玫瑰花园"},
        )
        assert res_a.status_code == 200
        data_a = res_a.json()
        task_a = data_a["taskId"]
        user_a_id = data_a["userMessage"]["id"]
        ai_a_id = data_a["assistantMessage"]["id"]

        await asyncio.wait_for(turn1_started.wait(), timeout=4.0)

        # 未先调 /abort，直接 DELETE 旧用户消息
        del_res = await client.delete(f"/api/messages/{user_a_id}", headers=headers)
        assert del_res.status_code == 200
        assert ai_a_id in del_res.json().get("deletedMessageIds", [])

        # 即使放行上游流，任务 A 已被中止，绝不能重新写回 DB
        turn1_release.set()
        await _wait_task_finished(task_a)
        state_a = generation_hub.get_task(task_a)
        assert state_a is not None and state_a.aborted is True

        with SessionLocal() as db:
            assert db.get(ChatMessageEntity, user_a_id) is None
            assert db.get(ChatMessageEntity, ai_a_id) is None

        # 发送新消息 B
        res_b = await client.post(
            f"/api/chats/{chat_id}/messages",
            headers=headers,
            json={"content": "新指令：深海蓝鲸鱼"},
        )
        assert res_b.status_code == 200
        await _wait_task_finished(res_b.json()["taskId"])

        assert len(captured_prompts) == 2
        prompt_b_text = json.dumps(captured_prompts[1], ensure_ascii=False)
        assert "深海蓝鲸鱼" in prompt_b_text
        assert "红玫瑰花园" not in prompt_b_text
        assert "残留的红玫瑰内容" not in prompt_b_text


@pytest.mark.asyncio
async def test_local_prepare_delete_late_aborted_commit_and_empty_placeholder_skipped():
    """本机订阅模式下删除旧消息、滞后 commit-local(aborted) 幂等不报错，且空壳中断 AI 不进入 prompt。"""
    _, token, char_id = _ensure_user_and_char(f"local_abort_{uuid.uuid4().hex[:8]}@moyu.test")
    headers = {"Authorization": f"Bearer {token}"}

    transport = ASGITransport(app=app)
    async with AsyncClient(transport=transport, base_url="http://test") as client:
        init_res = await client.get(f"/api/chats/by-character/{char_id}", headers=headers)
        chat_id = init_res.json()["chat"]["id"]

        # 1. prepare 旧消息 A，然后立即删除用户消息 A（联动清理 generating 状态的 ai_a）
        prep_a = await client.post(
            f"/api/chats/{chat_id}/messages/prepare",
            headers=headers,
            json={"content": "本机旧消息：草莓蛋糕", "localModel": "gpt-5"},
        )
        assert prep_a.status_code == 200
        user_a_id = prep_a.json()["userMessage"]["id"]
        ai_a_id = prep_a.json()["assistantMessage"]["id"]

        del_res = await client.delete(f"/api/messages/{user_a_id}", headers=headers)
        assert del_res.status_code == 200
        assert ai_a_id in del_res.json().get("deletedMessageIds", [])

        # 2. 滞后到达的 commit-local(status=aborted) 应优雅返回 200 {deleted: True}
        late_commit = await client.post(
            f"/api/chats/{chat_id}/messages/{ai_a_id}/commit-local",
            headers=headers,
            json={"branchIndex": 0, "rawContent": "", "status": "aborted"},
        )
        assert late_commit.status_code == 200
        assert late_commit.json().get("deleted") is True

        # 3. 准备新消息 B，验证 promptMessages 完全不含草莓蛋糕
        prep_b = await client.post(
            f"/api/chats/{chat_id}/messages/prepare",
            headers=headers,
            json={"content": "本机新消息：抹茶拿铁", "localModel": "gpt-5"},
        )
        assert prep_b.status_code == 200
        prompt_b = json.dumps(prep_b.json()["promptMessages"], ensure_ascii=False)
        assert "抹茶拿铁" in prompt_b
        assert "草莓蛋糕" not in prompt_b

        # 4. 模拟 B 也中断且用户未删空壳占位，再发 C：空壳「（已中断生成）」不得进入 prompt
        ai_b_id = prep_b.json()["assistantMessage"]["id"]
        abort_b = await client.post(
            f"/api/chats/{chat_id}/messages/{ai_b_id}/commit-local",
            headers=headers,
            json={"branchIndex": 0, "rawContent": "", "status": "aborted"},
        )
        assert abort_b.status_code == 200

        prep_c = await client.post(
            f"/api/chats/{chat_id}/messages/prepare",
            headers=headers,
            json={"content": "继续聊聊焦糖布丁", "localModel": "gpt-5"},
        )
        assert prep_c.status_code == 200
        prompt_c = json.dumps(prep_c.json()["promptMessages"], ensure_ascii=False)
        assert "焦糖布丁" in prompt_c
        assert "（已中断生成）" not in prompt_c


@pytest.mark.asyncio
async def test_deleting_later_message_does_not_abort_earlier_active_task(monkeypatch):
    """删除 seq 晚于当前活跃任务的消息时，不得误杀正在正常生成的任务。"""
    _, token, char_id = _ensure_user_and_char(f"seq_guard_{uuid.uuid4().hex[:8]}@moyu.test")
    headers = {"Authorization": f"Bearer {token}"}

    turn_started = asyncio.Event()
    turn_release = asyncio.Event()

    async def _fake_stream_llm(**kwargs):
        usage_out = kwargs.get("usage_out")
        if isinstance(usage_out, dict):
            usage_out["is_demo"] = True
        turn_started.set()
        await asyncio.wait_for(turn_release.wait(), timeout=5.0)
        yield "当前任务完整回复不受后置删除影响。"

    monkeypatch.setattr(gen_hub_module, "stream_llm_completion", _fake_stream_llm)

    transport = ASGITransport(app=app)
    async with AsyncClient(transport=transport, base_url="http://test") as client:
        init_res = await client.get(f"/api/chats/by-character/{char_id}", headers=headers)
        chat_id = init_res.json()["chat"]["id"]

        res_b = await client.post(
            f"/api/chats/{chat_id}/messages",
            headers=headers,
            json={"content": "正常进行中的消息"},
        )
        assert res_b.status_code == 200
        task_b = res_b.json()["taskId"]
        ai_b_id = res_b.json()["assistantMessage"]["id"]
        await asyncio.wait_for(turn_started.wait(), timeout=4.0)

        # 在数据库中构造一条 seq 严格大于当前活跃任务的后置消息
        with SessionLocal() as db:
            ai_b_row = db.get(ChatMessageEntity, ai_b_id)
            assert ai_b_row is not None
            later_msg = ChatMessageEntity(
                chat_id=chat_id,
                seq=int(ai_b_row.seq) + 10,
                role="assistant",
                branches_json=json.dumps(["后置孤儿占位"], ensure_ascii=False),
                active_branch_index=0,
                status="aborted",
            )
            db.add(later_msg)
            db.commit()
            later_id = later_msg.id

        del_res = await client.delete(f"/api/messages/{later_id}", headers=headers)
        assert del_res.status_code == 200

        state_b = generation_hub.get_task(task_b)
        assert state_b is not None
        assert state_b.aborted is False

        turn_release.set()
        await _wait_task_finished(task_b)
        assert state_b.aborted is False
        status_b = await client.get(f"/api/tasks/{task_b}/status", headers=headers)
        assert status_b.status_code == 200
        assert "不受后置删除影响" in status_b.json()["content"]

        with SessionLocal() as db:
            rows = db.scalars(
                select(ChatMessageEntity)
                .where(ChatMessageEntity.chat_id == chat_id)
                .order_by(ChatMessageEntity.seq.asc())
            ).all()
            assert any("不受后置删除影响" in (r.branches_json or "") for r in rows)
