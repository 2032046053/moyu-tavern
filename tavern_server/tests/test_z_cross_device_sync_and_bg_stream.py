import asyncio
import uuid

import pytest
from httpx import ASGITransport, AsyncClient

from app.core.database import Base, SessionLocal, engine, run_lightweight_migrations
from app.core.security import create_access_token, hash_password
from app.main import app
from app.models.entities import Character, User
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
                nickname="跨端同步测试员",
                is_active=True,
                custom_llm_base_url="https://mock.upstream.invalid/v1",
                custom_llm_api_key="sk-mock-sync-test",
                custom_llm_model="mock-sync-model",
            )
            db.add(user)
            db.commit()
            db.refresh(user)
        char = db.query(Character).filter(Character.is_official.is_(True)).first()
        if not char:
            char = Character(
                owner_id=user.id,
                is_official=False,
                name="同步测试角色",
                title="跨端同步与后台流式测试",
                tagline="用于验证后台不断流与跨端同步",
                system_persona="你是酒馆里的温柔守夜人。",
                opening_message="夜色正好，欢迎回到墨屿酒馆。",
                initial_location="酒馆内室",
                initial_affinity=65,
                enable_status_bar=True,
            )
            db.add(char)
            db.commit()
            db.refresh(char)
        token = create_access_token(user.id, token_version=int(user.token_version or 0))
        return user.id, token, char.id


@pytest.mark.asyncio
async def test_background_generation_survives_disconnect_and_syncs_to_pc(monkeypatch):
    """手机端切后台断开 SSE 后，后端继续流式生成并落库；手机唤醒与电脑端都能实时同步完整回复。"""
    _, token, char_id = _ensure_user_and_char(f"sync_bg_{uuid.uuid4().hex[:8]}@moyu.test")
    headers = {"Authorization": f"Bearer {token}"}

    first_chunk_sent = asyncio.Event()
    allow_finish = asyncio.Event()

    async def _fake_stream_llm(**kwargs):
        usage_out = kwargs.get("usage_out")
        if isinstance(usage_out, dict):
            usage_out["is_demo"] = True
        yield "夜风拂过灯笼，"
        first_chunk_sent.set()
        await asyncio.wait_for(allow_finish.wait(), timeout=5.0)
        yield "她轻声道：「我一直都在等你回来。」\n"
        yield '<img_prompt>lantern glowing warm tavern night portrait</img_prompt>\n'
        yield '<status>{"timeText":"23:30","location":"酒馆二楼露台","mood":"温柔","affinity":72,"innerThought":"终于回来了"}</status>'

    monkeypatch.setattr(gen_hub_module, "stream_llm_completion", _fake_stream_llm)

    transport = ASGITransport(app=app)
    async with AsyncClient(transport=transport, base_url="http://test") as client:
        # 1. 手机端与电脑端各自打开角色会话
        init_res = await client.get(f"/api/chats/by-character/{char_id}", headers=headers)
        assert init_res.status_code == 200
        init_data = init_res.json()
        chat_id = init_data["chat"]["id"]
        fp_before = init_data["chat"]["syncFingerprint"]
        assert fp_before
        assert init_data["chat"]["activeWorldlineName"] == "当前主线"
        assert init_data["activeTask"] is None

        # 2. 手机端发消息启动后台异步生成
        send_res = await client.post(
            f"/api/chats/{chat_id}/messages",
            headers=headers,
            json={"content": "手机端测试切后台不断流"},
        )
        assert send_res.status_code == 200
        send_data = send_res.json()
        task_id = send_data["taskId"]
        ai_msg_id = send_data["assistantMessage"]["id"]

        await asyncio.wait_for(first_chunk_sent.wait(), timeout=5.0)

        # 3. 手机端订阅 SSE 收到首段后主动断开（模拟切后台系统杀连接）
        sse_gen = generation_hub.subscribe_sse(task_id)
        first_frame = await asyncio.wait_for(sse_gen.__anext__(), timeout=5.0)
        assert "夜风拂过灯笼" in first_frame
        await sse_gen.aclose()

        # 4. 后台仍在生成期间：电脑端调用 sync-state 与 by-character 可立即感知活跃任务与实时进度
        mid_probe = await client.get(f"/api/chats/{chat_id}/sync-state", headers=headers)
        assert mid_probe.status_code == 200
        mid_probe_data = mid_probe.json()
        assert mid_probe_data["syncFingerprint"] != fp_before
        assert mid_probe_data["activeTask"] is not None
        assert mid_probe_data["activeTask"]["taskId"] == task_id
        assert "夜风拂过灯笼" in mid_probe_data["activeTask"]["content"]

        pc_mid_res = await client.get(f"/api/chats/by-character/{char_id}", headers=headers)
        assert pc_mid_res.status_code == 200
        pc_mid = pc_mid_res.json()
        assert pc_mid["activeTask"]["taskId"] == task_id
        mid_ai = next(m for m in pc_mid["messages"] if m["id"] == ai_msg_id)
        assert mid_ai["isStreaming"] is True
        assert "夜风拂过灯笼" in mid_ai["branches"][0]

        # 5. 放行上游生成完成（此时没有任何客户端挂着 SSE）
        allow_finish.set()
        task_state = generation_hub.get_task(task_id)
        assert task_state is not None
        for _ in range(100):
            if task_state.finished:
                break
            await asyncio.sleep(0.02)
        assert task_state.finished is True

        # 6. 手机端切回前台：查询 /api/tasks/{task_id}/status 拿到完整终态（含状态栏与插画提示词）
        status_res = await client.get(f"/api/tasks/{task_id}/status", headers=headers)
        assert status_res.status_code == 200
        st = status_res.json()
        assert st["finished"] is True
        assert st["error"] is None
        assert "我一直都在等你回来" in st["content"]
        assert st["inlineImagePrompt"] == "lantern glowing warm tavern night portrait"
        if st["statusData"] is not None:
            assert st["statusData"]["location"] == "酒馆二楼露台"

        # 7. 重新订阅 SSE 也能完整重放 done（含 inlineImagePrompt）
        replay_frames = []
        async for frame in generation_hub.subscribe_sse(task_id):
            replay_frames.append(frame)
        joined_replay = "".join(replay_frames)
        assert "event: done" in joined_replay
        assert "lantern glowing warm tavern night portrait" in joined_replay

        # 8. 电脑端同步探针发现变化，拉取会话直接获得完整持久化的最终回复
        final_probe = await client.get(f"/api/chats/{chat_id}/sync-state", headers=headers)
        assert final_probe.status_code == 200
        fp_final = final_probe.json()["syncFingerprint"]
        assert fp_final != mid_probe_data["syncFingerprint"]
        assert final_probe.json()["activeTask"] is None

        pc_final_res = await client.get(f"/api/chats/by-character/{char_id}", headers=headers)
        assert pc_final_res.status_code == 200
        pc_final = pc_final_res.json()
        assert pc_final["activeTask"] is None
        final_ai = next(m for m in pc_final["messages"] if m["id"] == ai_msg_id)
        assert final_ai["isStreaming"] is False
        assert "我一直都在等你回来" in final_ai["branches"][0]
        assert final_ai["inlineImagePrompt"] == "lantern glowing warm tavern night portrait"


@pytest.mark.asyncio
async def test_worldline_switch_and_checkpoint_sync_across_devices():
    """手机端创建存档、切换世界线、读档后，电脑端通过 sync-state 与 by-character 能精确同步进度与当前世界线名称。"""
    _, token, char_id = _ensure_user_and_char(f"sync_wl_{uuid.uuid4().hex[:8]}@moyu.test")
    headers = {"Authorization": f"Bearer {token}"}

    transport = ASGITransport(app=app)
    async with AsyncClient(transport=transport, base_url="http://test") as client:
        init_res = await client.get(f"/api/chats/by-character/{char_id}", headers=headers)
        assert init_res.status_code == 200
        chat_id = init_res.json()["chat"]["id"]
        fp0 = init_res.json()["chat"]["syncFingerprint"]

        # 手机端通过本机准备+提交保存一条进度
        prep = await client.post(
            f"/api/chats/{chat_id}/messages/prepare",
            headers=headers,
            json={"content": "手机端推进剧情第一幕", "localModel": "gpt-4o"},
        )
        assert prep.status_code == 200
        ai_id = prep.json()["assistantMessage"]["id"]

        commit_res = await client.post(
            f"/api/chats/{chat_id}/messages/{ai_id}/commit-local",
            headers=headers,
            json={
                "branchIndex": 0,
                "rawContent": "云端落库确认：第一幕已保存。",
                "status": "done",
            },
        )
        assert commit_res.status_code == 200

        # 手机端创建存档点
        cp_res = await client.post(
            f"/api/chats/{chat_id}/checkpoints",
            headers=headers,
            json={"title": "手机存档一", "note": "进海边线前"},
        )
        assert cp_res.status_code == 200
        cp_id = cp_res.json()["checkpoint"]["id"]

        # 手机端分叉并切换到新世界线
        fork_res = await client.post(
            f"/api/chats/{chat_id}/worldlines/fork",
            headers=headers,
            json={
                "name": "海边夜话支线",
                "tag": "支线",
                "summary": "手机端开启的新分支",
                "switchImmediately": True,
            },
        )
        assert fork_res.status_code == 200

        # 电脑端探针立即可见新世界线名称与新指纹
        probe = await client.get(f"/api/chats/{chat_id}/sync-state", headers=headers)
        assert probe.status_code == 200
        probe_data = probe.json()
        assert probe_data["syncFingerprint"] != fp0
        assert probe_data["activeWorldlineName"] == "海边夜话支线"

        # 电脑端拉取完整会话，消息进度 + 世界线名称 + 存档列表 100% 同步
        pc_res = await client.get(f"/api/chats/by-character/{char_id}", headers=headers)
        assert pc_res.status_code == 200
        pc_data = pc_res.json()
        assert pc_data["chat"]["activeWorldlineName"] == "海边夜话支线"
        assert any("第一幕已保存" in (m["branches"][0] or "") for m in pc_data["messages"])

        cp_list = await client.get(f"/api/chats/{chat_id}/checkpoints", headers=headers)
        assert cp_list.status_code == 200
        assert any(c["id"] == cp_id and c["title"] == "手机存档一" for c in cp_list.json()["checkpoints"])


@pytest.mark.asyncio
async def test_sse_keepalive_comment_sent_during_quiet_reasoning_pause(monkeypatch):
    """长思考首字延迟期间，SSE 应周期发送 `: keepalive` 注释心跳防止移动网络/代理掐断连接。"""
    _, token, char_id = _ensure_user_and_char(f"sync_ka_{uuid.uuid4().hex[:8]}@moyu.test")
    headers = {"Authorization": f"Bearer {token}"}

    monkeypatch.setattr(generation_hub, "_sse_keepalive_seconds", 0.04)

    async def _slow_thinking_stream(**kwargs):
        usage_out = kwargs.get("usage_out")
        if isinstance(usage_out, dict):
            usage_out["is_demo"] = True
        await asyncio.sleep(0.13)
        yield "沉思片刻后，她缓缓抬眸。"

    monkeypatch.setattr(gen_hub_module, "stream_llm_completion", _slow_thinking_stream)

    transport = ASGITransport(app=app)
    async with AsyncClient(transport=transport, base_url="http://test") as client:
        init_res = await client.get(f"/api/chats/by-character/{char_id}", headers=headers)
        chat_id = init_res.json()["chat"]["id"]

        send_res = await client.post(
            f"/api/chats/{chat_id}/messages",
            headers=headers,
            json={"content": "深度思考测试"},
        )
        assert send_res.status_code == 200
        task_id = send_res.json()["taskId"]

        frames = []
        async for frame in generation_hub.subscribe_sse(task_id):
            frames.append(frame)

        assert any(f.startswith(": keepalive") for f in frames), f"Expected keepalive frame, got: {frames}"
        assert any("event: done" in f and "她缓缓抬眸" in f for f in frames)
