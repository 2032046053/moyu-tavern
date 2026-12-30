import asyncio
import json
import uuid

import pytest
from httpx import ASGITransport, AsyncClient
from sqlalchemy import select

from app.api.chat_routes import _prompt_input_limit
from app.api import plugin_routes as plugin_routes_module
from app.core.database import Base, SessionLocal, engine, run_lightweight_migrations
from app.core.security import create_access_token, hash_password
from app.engine.macro_and_status import clean_prompt_history
from app.engine.preset_engine import normalize_sampling, parse_imported_preset_json
from app.main import app
from app.models.entities import (
    Character,
    ChatMessageEntity,
    ChatSession,
    User,
    UserPlugin,
)
from app.services import llm_client as llm_client_module
from app.services.llm_client import prepare_cache_aware_payload, stream_llm_completion
from app.services.native_llm import native_request
from app.services.seed_data import seed_defaults_if_empty
from app.workers import generation_hub as gen_hub_module
from app.workers.generation_hub import generation_hub


def _ensure_user_and_char(
    email: str,
    *,
    raw_card_json: str = "",
) -> tuple[str, str, str]:
    Base.metadata.create_all(bind=engine)
    run_lightweight_migrations()
    with SessionLocal() as db:
        seed_defaults_if_empty(db)
        user = db.query(User).filter(User.email == email).first()
        if not user:
            user = User(
                email=email,
                password_hash=hash_password("TestPass123!"),
                nickname="重生成隔离测试员",
                is_active=True,
                custom_llm_base_url="https://mock.upstream.invalid/v1",
                custom_llm_api_key="sk-mock-regen-test",
                custom_llm_model="mock-regen-model",
            )
            db.add(user)
            db.commit()
            db.refresh(user)
        char = Character(
            owner_id=user.id,
            is_official=False,
            name="泉此方",
            title="重生成隔离测试角色",
            tagline="验证 Max Tokens 65536 与连续重生成思考隔离",
            system_persona="你是沉稳细腻的旅馆老板娘。",
            opening_message="夜灯初亮，旅馆内茶香袅袅。",
            initial_location="旅馆大堂",
            initial_affinity=60,
            enable_status_bar=False,
            raw_card_json=raw_card_json,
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


def test_max_tokens_30000_and_65536_preserved_across_preset_and_native_llm():
    """验证导入/归一化 30000 与 65536 Max Tokens、思考预算与小窗口预算保护不再被截断到 16384/32768。"""
    st_preset = json.dumps(
        {
            "preset_name": "Izumi_0923",
            "openai_max_tokens": 30000,
            "temperature": 1.0,
            "top_p": 1.0,
            "thinkingBudget": 32768,
            "prompts": [
                {
                    "identifier": "main",
                    "name": "主系统指令",
                    "role": "system",
                    "content": "你是剧情推演大师。",
                    "enabled": True,
                },
                {
                    "identifier": "chatHistory",
                    "name": "Chat History",
                    "marker": True,
                    "enabled": True,
                },
            ],
            "prompt_order": [
                {
                    "character_id": 100001,
                    "order": [
                        {"identifier": "main", "enabled": True},
                        {"identifier": "chatHistory", "enabled": True},
                    ],
                }
            ],
        },
        ensure_ascii=False,
    )
    name, _desc, sampling, _prompts = parse_imported_preset_json(st_preset)
    assert name == "Izumi_0923"
    assert sampling["max_tokens"] == 30000
    assert sampling["thinkingBudget"] == 32768

    hi = normalize_sampling({"max_tokens": 65536, "thinkingBudget": 65536})
    assert hi["max_tokens"] == 65536
    assert hi["thinkingBudget"] == 65536

    # 小窗口模型（32K）搭配 30000/65536 max_tokens 不得把输入预算压到 0 触发 422
    small_budget = {"contextLimitTokens": 32768, "modelContextLimit": 32768}
    assert _prompt_input_limit(small_budget, {"sampling": {"max_tokens": 30000}}) >= 16384
    assert _prompt_input_limit(small_budget, {"sampling": {"max_tokens": 65536}}) >= 16384

    # 大窗口模型（128K）仍保持精确差值 128000 - 30000 = 98000
    large_budget = {"contextLimitTokens": 128000, "modelContextLimit": 128000}
    assert _prompt_input_limit(large_budget, {"sampling": {"max_tokens": 30000}}) == 98000

    # 原生 Claude / Gemini 放宽到 65536 且支持重生成 no-cache 头
    claude_req = native_request(
        "https://api.anthropic.com/v1/messages",
        "claude-sonnet-4-5",
        "sk-ant-test",
        [{"role": "user", "content": "你好"}],
        {"max_tokens": 30000, "thinking_mode": "control", "thinkingBudget": 40000, "_is_regenerate": True},
        0.9,
    )
    assert claude_req is not None
    _, _, c_headers, c_body = claude_req
    assert c_body["max_tokens"] == 41024
    assert c_headers.get("Cache-Control") == "no-cache"

    gemini_req = native_request(
        "https://generativelanguage.googleapis.com",
        "gemini-2.5-pro",
        "AIza-test",
        [{"role": "user", "content": "你好"}],
        {"max_tokens": 30000, "_is_regenerate": True},
        1.0,
    )
    assert gemini_req is not None
    _, _, g_headers, g_body = gemini_req
    assert g_body["generationConfig"]["maxOutputTokens"] == 30000
    assert g_headers.get("Cache-Control") == "no-cache"


@pytest.mark.asyncio
async def test_preset_api_and_sandbox_generate_raw_accept_30000_max_tokens(monkeypatch):
    """验证预设保存接口、费用预估接口与插件沙盒 generate-raw 均放行 30000 Max Tokens（不再被 16384 截断）。"""
    uid, token, char_id = _ensure_user_and_char(f"maxtok_{uuid.uuid4().hex[:8]}@moyu.test")
    headers = {"Authorization": f"Bearer {token}"}

    captured_sampling: list[dict] = []

    async def _fake_sandbox_stream(**kwargs):
        captured_sampling.append(dict(kwargs.get("sampling") or {}))
        yield "沙盒高令牌回复正常"

    monkeypatch.setattr(plugin_routes_module, "stream_llm_completion", _fake_sandbox_stream)

    transport = ASGITransport(app=app)
    async with AsyncClient(transport=transport, base_url="http://test") as client:
        # 1. 导入 30000 max_tokens 预设并校验接口返回与二次更新保留 65536
        imp = await client.post(
            "/api/presets/import",
            headers=headers,
            json={
                "filename": "Izumi_0923.json",
                "rawJson": json.dumps(
                    {
                        "name": "Izumi_0923",
                        "openai_max_tokens": 30000,
                        "prompts": [
                            {"identifier": "main", "role": "system", "content": "主指令", "enabled": True},
                            {"identifier": "chatHistory", "marker": True, "enabled": True},
                        ],
                    },
                    ensure_ascii=False,
                ),
            },
        )
        assert imp.status_code == 200
        preset_id = imp.json()["preset"]["id"]
        assert imp.json()["preset"]["sampling"]["max_tokens"] == 30000

        upd = await client.patch(
            f"/api/presets/{preset_id}",
            headers=headers,
            json={
                "sampling": {
                    **imp.json()["preset"]["sampling"],
                    "max_tokens": 65536,
                }
            },
        )
        assert upd.status_code == 200
        assert upd.json()["preset"]["sampling"]["max_tokens"] == 65536

        # 2. 会话预估接口接受 maxOutputTokens=65536
        init_res = await client.get(f"/api/chats/by-character/{char_id}", headers=headers)
        assert init_res.status_code == 200
        chat_id = init_res.json()["chat"]["id"]

        est = await client.post(
            f"/api/chats/{chat_id}/estimate",
            headers=headers,
            json={"draftText": "你好", "maxOutputTokens": 65536},
        )
        assert est.status_code == 200
        assert est.json()["estimatedMaxOutputTokens"] == 65536

        # 3. 插件沙盒 generate-raw 透传 maxTokens=30000（修复前会被截到 16384）
        with SessionLocal() as db:
            plugin = UserPlugin(
                user_id=uid,
                name="测试沙盒插件",
                slug=f"test-sb-{uuid.uuid4().hex[:6]}",
                version="1.0.0",
                source_type="manual",
                is_enabled=True,
                hooks_json="{}",
                settings_json="{}",
                manifest_json="{}",
            )
            db.add(plugin)
            db.commit()
            db.refresh(plugin)
            pid = plugin.id

        stoken = plugin_routes_module.create_plugin_sandbox_token(uid, pid)
        raw_res = await client.post(
            f"/api/plugins/sandbox/{pid}/generate-raw",
            params={"stoken": stoken},
            json={"prompt": "请推演剧情", "maxTokens": 30000},
        )
        assert raw_res.status_code == 200
        assert captured_sampling and captured_sampling[-1]["max_tokens"] == 30000


@pytest.mark.asyncio
async def test_continuous_regenerate_isolates_story_state_mvu_dynamic_plugin_and_session_cache(
    monkeypatch,
):
    """验证连续重新生成 3 次时：
    1) 不沿用上一次/前几次分支写入的 story_state 与 mvu_state；
    2) 不沿用插件（如 NDE）在旧分支完成后异步覆盖的动态 st_prompt_* 思考规划；
    3) 自动派生独立 X-Session-Id、移除固定 seed 并标记 _is_regenerate；
    4) 切换分支时自动同步该分支对应的会话状态快照；
    5) 满意后发下一轮新消息时正常采用最新插件动态规划。
    """
    mvu_card = json.dumps(
        {
            "spec": "chara_card_v2",
            "data": {
                "name": "泉此方",
                "extensions": {
                    "world": "mvu_test",
                },
                "character_book": {
                    "entries": [
                        {
                            "id": 1,
                            "comment": "[InitVar] 初始变量",
                            "content": '{"心情":"平静","线索":"空白"}',
                            "constant": True,
                            "enabled": True,
                        }
                    ]
                },
            },
        },
        ensure_ascii=False,
    )
    uid, token, char_id = _ensure_user_and_char(
        f"regen_iso_{uuid.uuid4().hex[:8]}@moyu.test",
        raw_card_json=mvu_card,
    )
    headers = {"Authorization": f"Bearer {token}"}

    # 创建一个带有动态导演规划（st_prompt_*）+ 静态规则 + fixed sessionId + seed 的测试插件
    with SessionLocal() as db:
        plugin = UserPlugin(
            user_id=uid,
            name="NDE 导演测试插件",
            slug=f"nde-test-{uuid.uuid4().hex[:6]}",
            version="1.0.0",
            source_type="manual",
            is_enabled=True,
            manifest_json="{}",
            settings_json="{}",
            hooks_json=json.dumps(
                {
                    "promptInjections": [
                        {
                            "id": "manual_static_rule",
                            "name": "静态文风约束",
                            "position": "system_suffix",
                            "role": "system",
                            "depth": 0,
                            "content": "【静态约束：保持古雅叙事】",
                            "enabled": True,
                        },
                        {
                            "id": "st_prompt_nde_director",
                            "name": "NDE 动态导演规划",
                            "position": "depth",
                            "role": "system",
                            "depth": 0,
                            "content": "【第1轮基线导演规划：平静夜谈】",
                            "enabled": True,
                        },
                    ],
                    "requestOverrides": {
                        "sessionIdMode": "fixed",
                        "extraBody": {"seed": 2026},
                    },
                },
                ensure_ascii=False,
            ),
        )
        db.add(plugin)
        db.commit()
        db.refresh(plugin)
        plugin_id = plugin.id

    def _update_plugin_dynamic_thought(new_plan: str) -> None:
        with SessionLocal() as db:
            plg = db.get(UserPlugin, plugin_id)
            assert plg is not None
            hooks = json.loads(plg.hooks_json or "{}")
            for item in hooks.get("promptInjections") or []:
                if item.get("id") == "st_prompt_nde_director":
                    item["content"] = new_plan
            plg.hooks_json = json.dumps(hooks, ensure_ascii=False)
            db.commit()

    recorded_calls: list[dict] = []

    async def _fake_stream_llm(**kwargs):
        usage_out = kwargs.get("usage_out")
        if isinstance(usage_out, dict):
            usage_out["is_demo"] = True
        msgs = list(kwargs.get("messages") or [])
        samp = dict(kwargs.get("sampling") or {})
        call_no = len(recorded_calls) + 1
        recorded_calls.append({"messages": msgs, "sampling": samp})

        if call_no == 1:
            # Branch 0：写入 B0 专属剧情状态与 MVU 状态
            yield (
                "<think>Branch0内部思考：决定去密室</think>"
                "她轻声带你走进了密室。\n"
                '<story_state>{"location":"B0秘密地下室","timeOfDay":"子时","relationshipStage":"B0密室线"}</story_state>\n'
                '<UpdateVariable><Analysis>B0思考结论：情绪转紧张</Analysis>'
                '_.set("心情", "紧张_B0"); _.set("线索", "铜钥匙_B0");</UpdateVariable>'
            )
        elif call_no == 2:
            # Branch 1：写入 B1 专属剧情状态与 MVU 状态
            yield (
                "<think>Branch1内部思考：决定去屋顶看星</think>"
                "她微笑着拉你登上屋顶看星。\n"
                '<story_state>{"location":"B1星空屋顶","timeOfDay":"丑时","relationshipStage":"B1星空线"}</story_state>\n'
                '<UpdateVariable><Analysis>B1思考结论：情绪转欣喜</Analysis>'
                '_.set("心情", "欣喜_B1"); _.set("线索", "星图_B1");</UpdateVariable>'
            )
        elif call_no == 3:
            # Branch 2：纯文本无状态变更，验证会话状态回落至本轮基线而不残留 B0/B1
            yield "<think>Branch2内部思考：留在吧台泡茶</think>她留在吧台为你沏了一壶热茶。"
        else:
            yield "第二轮正式回复：承接新导演规划。"

    monkeypatch.setattr(gen_hub_module, "stream_llm_completion", _fake_stream_llm)

    transport = ASGITransport(app=app)
    async with AsyncClient(transport=transport, base_url="http://test") as client:
        init_res = await client.get(f"/api/chats/by-character/{char_id}", headers=headers)
        assert init_res.status_code == 200
        chat_id = init_res.json()["chat"]["id"]

        # 开启初始 story_state，确保会话存在明确基线
        with SessionLocal() as db:
            sess = db.get(ChatSession, chat_id)
            assert sess is not None
            sess.story_state_json = json.dumps(
                {
                    "enabled": True,
                    "autoExtract": True,
                    "version": 1,
                    "variables": {
                        "location": "旅馆大堂基线",
                        "timeOfDay": "初夜",
                        "relationshipStage": "基线篇章",
                    },
                },
                ensure_ascii=False,
            )
            db.commit()

        # 1. 发送第 1 轮消息 -> 生成 Branch 0
        r0 = await client.post(
            f"/api/chats/{chat_id}/messages",
            headers=headers,
            json={"content": "今晚去哪儿聊聊？"},
        )
        assert r0.status_code == 200
        msg_id = r0.json()["assistantMessage"]["id"]
        await _wait_task_finished(r0.json()["taskId"])

        # 确认 Branch 0 落库后已更新 story_state 与 mvu_state
        with SessionLocal() as db:
            sess = db.get(ChatSession, chat_id)
            assert "B0秘密地下室" in (sess.story_state_json or "")
            assert "紧张_B0" in (sess.mvu_state_json or "")

        # 模拟 NDE 故事生态监听到 Branch 0 完成后，异步把导演思考改写为基于 B0 的下一轮规划
        _update_plugin_dynamic_thought("【被B0污染的导演思考：下一幕在B0密室继续搜查】")

        # 2. 第一次重生成 -> Branch 1
        r1 = await client.post(f"/api/chats/{chat_id}/regenerate", headers=headers)
        assert r1.status_code == 200
        await _wait_task_finished(r1.json()["taskId"])

        # 模拟 NDE 再次响应 Branch 1 异步覆写导演规划
        _update_plugin_dynamic_thought("【被B1污染的导演思考：下一幕在B1屋顶表白】")

        # 3. 第二次连续重生成 -> Branch 2
        r2 = await client.post(f"/api/chats/{chat_id}/regenerate", headers=headers)
        assert r2.status_code == 200
        await _wait_task_finished(r2.json()["taskId"])

        # 校验第 1、2、3 次调用的 prompt 与采样参数隔离
        assert len(recorded_calls) == 3
        prompt_b0 = "\n".join(m["content"] for m in recorded_calls[0]["messages"])
        prompt_b1 = "\n".join(m["content"] for m in recorded_calls[1]["messages"])
        prompt_b2 = "\n".join(m["content"] for m in recorded_calls[2]["messages"])

        # B0 首次发送应收到基线状态、基线规划、固定 session_id 与 seed=2026
        assert "旅馆大堂基线" in prompt_b0
        assert "【第1轮基线导演规划：平静夜谈】" in prompt_b0
        assert "【静态约束：保持古雅叙事】" in prompt_b0
        assert recorded_calls[0]["sampling"].get("extra_body", {}).get("seed") == 2026
        sid0 = recorded_calls[0]["sampling"].get("session_id")
        assert sid0 and sid0.startswith("moyu_")

        # B1 重生成绝不能包含 B0 的密室状态、B0 的 MVU 分析或 B0 污染的导演思考！
        for forbidden in ("B0秘密地下室", "B0密室线", "紧张_B0", "铜钥匙_B0", "B0思考结论", "被B0污染的导演思考"):
            assert forbidden not in prompt_b1, f"Branch 1 prompt leaked {forbidden}"
        assert "旅馆大堂基线" in prompt_b1
        assert "【第1轮基线导演规划：平静夜谈】" in prompt_b1
        assert "【静态约束：保持古雅叙事】" in prompt_b1

        # B2 连续重生成绝不能包含 B0 或 B1 的任何状态、MVU 或污染导演思考！
        for forbidden in (
            "B0秘密地下室",
            "B1星空屋顶",
            "B1星空线",
            "紧张_B0",
            "欣喜_B1",
            "星图_B1",
            "B1思考结论",
            "被B0污染的导演思考",
            "被B1污染的导演思考",
        ):
            assert forbidden not in prompt_b2, f"Branch 2 prompt leaked {forbidden}"
        assert "旅馆大堂基线" in prompt_b2
        assert "【第1轮基线导演规划：平静夜谈】" in prompt_b2

        # 重生成必须打破固定 session_id 粘性并去掉固定 seed，且 prepare_cache_aware_payload 附带 no-cache
        sid1 = recorded_calls[1]["sampling"].get("session_id")
        sid2 = recorded_calls[2]["sampling"].get("session_id")
        assert sid1 != sid0 and sid2 != sid0 and sid1 != sid2
        assert "seed" not in (recorded_calls[1]["sampling"].get("extra_body") or {})
        assert "seed" not in (recorded_calls[2]["sampling"].get("extra_body") or {})
        assert recorded_calls[1]["sampling"].get("_is_regenerate") is True

        p_regen, h_regen = prepare_cache_aware_payload(
            messages=recorded_calls[1]["messages"],
            model="gpt-4o",
            base_url="https://api.openai.com/v1",
            temperature=0.9,
            sampling=recorded_calls[1]["sampling"],
        )
        assert "seed" not in p_regen
        assert h_regen.get("Cache-Control") == "no-cache"
        assert h_regen.get("X-Session-Id") == sid1

        # Branch 2 没有输出状态变更，会话应停留在干净基线（而非残留 B1 状态）
        with SessionLocal() as db:
            sess = db.get(ChatSession, chat_id)
            assert "B1星空屋顶" not in (sess.story_state_json or "")
            assert "旅馆大堂基线" in (sess.story_state_json or "")

        # 4. 切换分支回到 Branch 1（index=1）时，会话状态同步切到 B1 快照
        sw = await client.patch(
            f"/api/messages/{msg_id}",
            headers=headers,
            json={"activeBranchIndex": 1},
        )
        assert sw.status_code == 200
        with SessionLocal() as db:
            sess = db.get(ChatSession, chat_id)
            assert "B1星空屋顶" in (sess.story_state_json or "")
            assert "欣喜_B1" in (sess.mvu_state_json or "")

        # 5. 玩家满意 Branch 1 后发送下一轮新消息 -> 正常采用 NDE 最新动态规划
        r_next = await client.post(
            f"/api/chats/{chat_id}/messages",
            headers=headers,
            json={"content": "屋顶的星星真亮啊。"},
        )
        assert r_next.status_code == 200
        await _wait_task_finished(r_next.json()["taskId"])
        prompt_turn2 = "\n".join(m["content"] for m in recorded_calls[3]["messages"])
        assert "【被B1污染的导演思考：下一幕在B1屋顶表白】" in prompt_turn2
        assert "B1星空屋顶" in prompt_turn2


def test_clean_prompt_history_strips_extended_and_unclosed_thinking_blocks():
    """验证历史清洗彻底剔除扩展思考标签与因截断未闭合的 <think>/<thinking> 残块。"""
    history = [
        {"role": "user", "content": "继续讲故事"},
        {
            "role": "assistant",
            "content": (
                "<thoughts>旧英文思考</thoughts>\n"
                "<思考过程>旧中文思考</思考过程>\n"
                "她轻轻推开了木门。\n"
                "<thinking>这是一段因 16384 截断而未闭合的旧思考尾巴，绝对不能泄露进下一轮"
            ),
        },
        {
            "role": "assistant",
            "content": "<think>只生成了半截思考就被中断，没有正文",
        },
        {"role": "user", "content": "门后有什么？"},
    ]
    cleaned = clean_prompt_history(history, keep_recent=4)
    assert len(cleaned) == 3  # 纯未闭合思考的消息会被彻底过滤掉
    assistant_text = cleaned[1]["content"]
    assert "她轻轻推开了木门。" in assistant_text
    for leaked in ("旧英文思考", "旧中文思考", "未闭合的旧思考尾巴", "只生成了半截思考"):
        assert leaked not in assistant_text


@pytest.mark.asyncio
async def test_stream_llm_completion_merges_reasoning_content_into_single_think_block(
    monkeypatch,
):
    """验证上游逐片推送 reasoning_content 时合并为单对完整 <think>...</think>，不再每片碎裂包裹。"""

    class _FakeStreamResp:
        status_code = 200

        async def __aenter__(self):
            return self

        async def __aexit__(self, exc_type, exc, tb):
            return False

        def raise_for_status(self):
            return None

        async def aiter_lines(self):
            lines = [
                'data: {"choices":[{"delta":{"reasoning_content":"第一"}}]}',
                'data: {"choices":[{"delta":{"reasoning_content":"步思考"}}]}',
                'data: {"choices":[{"delta":{"content":"正式"}}]}',
                'data: {"choices":[{"delta":{"content":"回复"}}]}',
                "data: [DONE]",
            ]
            for line in lines:
                yield line

    class _FakeClient:
        def stream(self, *args, **kwargs):
            return _FakeStreamResp()

    monkeypatch.setattr(llm_client_module, "get_shared_http_client", lambda: _FakeClient())
    monkeypatch.setattr(
        llm_client_module,
        "resolve_llm_credentials",
        lambda user=None: ("https://mock.openai.invalid/v1", "sk-test", "deepseek-reasoner"),
    )

    chunks = [
        part
        async for part in stream_llm_completion(
            [{"role": "user", "content": "测试"}],
            temperature=0.7,
        )
    ]
    joined = "".join(chunks)
    assert joined == "<think>第一步思考</think>正式回复"
    assert joined.count("<think>") == 1
    assert joined.count("</think>") == 1


@pytest.mark.asyncio
async def test_regenerate_blocks_preset_and_nde_context_leak_with_auto_retry(monkeypatch):
    """验证重新生成防预设/后台上下文块当正文输出的完整闭环：
    1) NDE <current_event>/<progress> 等后台状态块自动退居最后一条 user 之前，且绝不被误识别为 assistant_prefill；
    2) 重生成开场白（无前置 user）自动补齐 user 触发锚点并注入重生成防复读护栏；
    3) 上游模型若在重生成时抽风吐出 \\n\\n\\n\\n<current_event>\\n...<progress>... 或逐字复读预设原文，
       流式预览全程遮罩不闪烁，generation_hub 自动无感纠偏重生成 1 次并落库纯净正文！
    """
    from app.engine.macro_and_status import (
        detect_preset_or_prompt_leak,
        sanitize_leaked_preset_blocks_for_display,
        strip_partial_blocks_for_display,
    )
    from app.engine.preset_engine import parse_imported_preset_json
    from app.engine.prompt_builder import build_tavern_messages

    # 1. 校验字面量 \n + <current_event>/<progress> 泄漏检测与流式遮罩（1:1 复现线上截图场景）
    screenshot_leak = (
        r"\n\n\n\n<current_event>\n当前主线任务: MQ.Ⅱ_脱离风俗业与新生活 (进行中) \n"
        r"当前支线事件:\n SQ.14_赏金变现与花店重启 (已完成) \n"
        r"最新使用支线事件编号: SQ.14\n</current_event>\n"
        r"<progress>\nPG.183\n时间推进: 2024-04-06 09:45 → 2024-04-06 09:55\n地"
    )
    assert strip_partial_blocks_for_display(screenshot_leak) == ""
    assert detect_preset_or_prompt_leak(screenshot_leak) == "escaped_system_tag_leak"

    # 1b. 带 <thinking> 扩展思考前缀的泄漏同样必须被捕获；合法 HTML5 <progress value="60" max="100"> 绝不误杀
    thinking_wrapped_leak = "<thinking>让我整理一下状态</thinking>\n" + screenshot_leak
    assert detect_preset_or_prompt_leak(thinking_wrapped_leak) == "escaped_system_tag_leak"
    html5_progress_prose = '她看着终端屏幕上跳动的进度条：<progress value="60" max="100">60%</progress>，轻轻呼了口气。'
    assert detect_preset_or_prompt_leak(html5_progress_prose) is None
    assert '<progress value="60" max="100">' in sanitize_leaked_preset_blocks_for_display(html5_progress_prose)

    # 正常正文夹带已闭合后台状态块时不误判为整段泄漏，仅优雅剥离后台块保留正文
    mixed_normal = (
        "奶绿姐把剪好的白百合放进温水桶里，抬头朝小糖微微一笑。\n\n"
        "<current_event>\n当前主线任务: MQ.Ⅱ_脱离风俗业与新生活 (进行中)\n</current_event>"
    )
    assert detect_preset_or_prompt_leak(mixed_normal) is None
    assert "奶绿姐把剪好的白百合放进温水桶里" in sanitize_leaked_preset_blocks_for_display(mixed_normal)
    assert "<current_event>" not in sanitize_leaked_preset_blocks_for_display(mixed_normal)

    # 逐字复读 system 预设原文必须命中 system_prompt_verbatim_echo
    long_preset_rule = (
        "【核心叙事准则】所有角色行动必须严格遵循现实物理逻辑与人物心理连贯性，"
        "禁止跳出剧情进行场外说教，禁止在未触发事件时提前剧透后续主线伏笔与秘密组织名单。"
    )
    assert (
        detect_preset_or_prompt_leak(
            long_preset_rule,
            [{"role": "system", "content": long_preset_rule}, {"role": "user", "content": "继续"}],
        )
        == "system_prompt_verbatim_echo"
    )

    # 2. 校验预设导入过滤布尔 continue_prefill 与伪系统状态 prefill，并将后台块排在最后一条 user 之前
    raw_preset = json.dumps(
        {
            "preset_name": "NDE_Guard_Preset",
            "continue_prefill": True,
            "prompts": [
                {"identifier": "main", "name": "主规则", "role": "system", "content": long_preset_rule},
                {"identifier": "chatHistory", "marker": True, "role": "system"},
                {
                    "identifier": "nde_state_tail",
                    "name": "NDE当前事件",
                    "role": "assistant",
                    "content": "<current_event>\n当前主线任务: MQ.Ⅱ\n</current_event>\n<progress>\nPG.183\n</progress>",
                },
            ],
            "prompt_order": [
                {
                    "character_id": 100001,
                    "order": [
                        {"identifier": "main", "enabled": True},
                        {"identifier": "chatHistory", "enabled": True},
                        {"identifier": "nde_state_tail", "enabled": True},
                    ],
                }
            ],
        },
        ensure_ascii=False,
    )
    _pn, _pd, samp_norm, prompts_norm = parse_imported_preset_json(raw_preset)
    assert "assistant_prefill" not in samp_norm
    built = build_tavern_messages(
        char_name="奶绿",
        char_title="花店老板",
        system_persona="温柔细心",
        user_name="小糖",
        user_persona="搭档",
        enable_status_bar=False,
        initial_location="永安路花店",
        current_affinity=80,
        candidate_lore_entries=[],
        history=[{"role": "user", "content": "我们先把门打开醒花吧。"}],
        preset={"sampling": samp_norm, "prompts": prompts_norm},
    )
    # 后台 <current_event> 被自动降为 system 并放到最后一条 user 之前，确保用户发言居末
    assert built[-1]["role"] == "user"
    assert built[-1]["content"] == "我们先把门打开醒花吧。"
    assert any("<current_event>" in m["content"] and m["role"] == "system" for m in built[:-1])

    # 3. 端到端重生成：模型第 1 次抽风输出截图同款泄漏，generation_hub 自动无感纠偏重生成 1 次并返回纯净正文
    uid, token, char_id = _ensure_user_and_char(f"regen_leak_{uuid.uuid4().hex[:8]}@moyu.test")
    headers = {"Authorization": f"Bearer {token}"}
    with SessionLocal() as db:
        plg = UserPlugin(
            user_id=uid,
            name="NDE 测试插件",
            slug=f"nde-leak-{uuid.uuid4().hex[:6]}",
            version="5.4.0",
            source_type="manual",
            is_enabled=True,
            manifest_json="{}",
            settings_json="{}",
            hooks_json=json.dumps(
                {
                    "promptInjections": [
                        {
                            "id": "st_prompt_nde_state",
                            "name": "NDE 状态",
                            "position": "after_last_user",
                            "role": "system",
                            "depth": 0,
                            "content": "<current_event>\n当前主线任务: MQ.Ⅱ_脱离风俗业与新生活 (进行中)\n</current_event>",
                            "enabled": True,
                        }
                    ]
                },
                ensure_ascii=False,
            ),
        )
        db.add(plg)
        db.commit()

    calls: list[dict] = []

    async def _fake_stream_with_leak(**kwargs):
        usage_out = kwargs.get("usage_out")
        if isinstance(usage_out, dict):
            usage_out["prompt_tokens"] = 100
            usage_out["completion_tokens"] = 50
        calls.append(
            {
                "messages": list(kwargs.get("messages") or []),
                "sampling": dict(kwargs.get("sampling") or {}),
            }
        )
        if len(calls) == 1:
            # 正常第 1 轮生成
            yield "早春的阳光照进花店橱窗，奶绿姐系好围裙微笑着迎接新的一天。"
        elif len(calls) == 2:
            # 重生成第 1 次尝试：模拟上游抽风吐出带字面量 \n 的预设/NDE 状态块
            yield screenshot_leak
        else:
            # 自动纠偏重生成：返回纯净剧情正文
            yield "她拧干手里的毛巾，转身把一束还沾着露珠的白百合递到小糖手边。"

    monkeypatch.setattr(gen_hub_module, "stream_llm_completion", _fake_stream_with_leak)

    transport = ASGITransport(app=app)
    async with AsyncClient(transport=transport, base_url="http://test") as client:
        init_res = await client.get(f"/api/chats/by-character/{char_id}", headers=headers)
        assert init_res.status_code == 200
        chat_id = init_res.json()["chat"]["id"]

        r0 = await client.post(
            f"/api/chats/{chat_id}/messages",
            headers=headers,
            json={"content": "早上好，今天生意怎么样？"},
        )
        assert r0.status_code == 200
        await _wait_task_finished(r0.json()["taskId"])

        # 点击重新生成
        r_reg = await client.post(f"/api/chats/{chat_id}/regenerate", headers=headers)
        assert r_reg.status_code == 200
        regen_task_id = r_reg.json()["taskId"]
        await _wait_task_finished(regen_task_id)
        task_state = gen_hub_module.generation_hub.get_task(regen_task_id)
        assert task_state is not None

        # 确认第 2 次调用（重生成首次）包含防泄漏护栏且 NDE <current_event> 在最后一条 user 之前
        assert len(calls) == 3
        regen_msgs = calls[1]["messages"]
        last_user_i = max(i for i, m in enumerate(regen_msgs) if m["role"] == "user")
        nde_i = next(i for i, m in enumerate(regen_msgs) if "<current_event>" in m["content"])
        assert nde_i < last_user_i
        assert any("【重生成正文锚点】" in m["content"] for m in regen_msgs)

        # 确认第 3 次调用为自动纠偏重试（带【正文纠偏指令】且插在最后一条 user 之前 + 独立 moyu_fix_ session_id）
        retry_msgs = calls[2]["messages"]
        retry_last_u = max(i for i, m in enumerate(retry_msgs) if m["role"] == "user")
        fix_i = next(i for i, m in enumerate(retry_msgs) if "【正文纠偏指令】" in m["content"])
        assert fix_i < retry_last_u
        assert str(calls[2]["sampling"].get("session_id") or "").startswith("moyu_fix_")

        # 最终展示与数据库落库均为纯净正文，绝不包含 <current_event> 或字面量 \n
        assert "白百合递到小糖手边" in task_state.display_text
        assert "<current_event>" not in task_state.display_text
        assert r"\n" not in task_state.display_text
        hist_res = await client.get(f"/api/chats/{chat_id}/messages", headers=headers)
        assert hist_res.status_code == 200
        last_ai = hist_res.json()["messages"][-1]
        active_text = last_ai["branches"][last_ai["activeBranchIndex"]]
        assert "白百合递到小糖手边" in active_text
        assert "<current_event>" not in active_text
        assert r"\n" not in active_text

        # 4. 极端兜底：若连续两次均返回脏预设泄漏，必须走报错中断流且绝不把脏预设写入数据库
        async def _always_leak_stream(**kwargs):
            yield screenshot_leak

        monkeypatch.setattr(gen_hub_module, "stream_llm_completion", _always_leak_stream)
        r_reg2 = await client.post(f"/api/chats/{chat_id}/regenerate", headers=headers)
        assert r_reg2.status_code == 200
        regen_task_id2 = r_reg2.json()["taskId"]
        await _wait_task_finished(regen_task_id2)
        ts2 = gen_hub_module.generation_hub.get_task(regen_task_id2)
        assert ts2 is not None
        assert ts2.error is not None and "拦截" in ts2.error
        hist_res2 = await client.get(f"/api/chats/{chat_id}/messages", headers=headers)
        last_ai2 = hist_res2.json()["messages"][-1]
        assert "<current_event>" not in last_ai2["branches"][last_ai2["activeBranchIndex"]]

    # 5. 非流式截断未闭合 <current_event>（无前置字面量 \n）也必须被干净剥离，同时不误伤 HTML5 <progress value=50 max=100>
    unclosed_trunc = "她轻推开木门。\n<current_event>\n当前主线任务: 被截断的后台状态"
    assert sanitize_leaked_preset_blocks_for_display(unclosed_trunc, streaming=False) == "她轻推开木门。"
    html5_bar = '加载中：<progress value="50" max="100"></progress> 继续剧情。'
    assert sanitize_leaked_preset_blocks_for_display(html5_bar, streaming=False) == html5_bar

    # 6. 无插件用户的重生成正文锚点同样插入在最后一条 user 之前且不含反面标签关键词
    from app.engine.plugin_engine import apply_user_plugins_to_turn

    with SessionLocal() as db:
        out_msgs, _, _ = apply_user_plugins_to_turn(
            db=db,
            user_id="nonexistent_user_no_plugins",
            messages=[
                {"role": "system", "content": "角色设定"},
                {"role": "user", "content": "你好"},
            ],
            sampling={},
            char_name="测试角色",
            user_name="玩家",
            is_regenerate=True,
        )
    assert out_msgs[-1]["role"] == "user"
    guard_msgs = [m for m in out_msgs if "【重生成正文锚点】" in m["content"]]
    assert len(guard_msgs) == 1
    assert "<current_event>" not in guard_msgs[0]["content"]


@pytest.mark.asyncio
async def test_upstream_402_failover_sanitization_and_no_history_pollution(monkeypatch):
    """回归：上游返回 402 Payment Required（如 https://sugarberry.cc/v1/chat/completions）时：
    1. 官方模型若已配置备用上游，402 必须自动无缝切至备用上游成功生成；
    2. 未配备用上游或备用也失败时，返回给前端与气泡的提示必须为清晰中文、严禁泄露上游 URL/MDN 链接/API Key，且 100% 释放预占余额；
    3. 产生的 status='error' 报错占位消息，在下一轮发送消息时绝不污染上下文历史发给模型。
    """
    import httpx
    from sqlalchemy import desc, select
    from app.models.entities import OfficialModel, SystemErrorLog, User
    from app.services.llm_client import format_llm_user_error

    # 1. 单元测试：无论官方还是自定义渠道，402 报错均绝不泄露中转站 URL 与 MDN 英文链接
    fake_req = httpx.Request("POST", "https://sugarberry.cc/v1/chat/completions")
    fake_resp = httpx.Response(
        402,
        request=fake_req,
        json={"error": {"message": "Insufficient balance for sk-secret1234567890"}},
    )
    exc_402 = httpx.HTTPStatusError(
        "Client error '402 Payment Required' for url 'https://sugarberry.cc/v1/chat/completions'\n"
        "For more information check: https://developer.mozilla.org/en-US/docs/Web/HTTP/Status/402",
        request=fake_req,
        response=fake_resp,
    )
    msg_off = format_llm_user_error(exc_402, is_official=True, model_label="云端主力")
    assert "402" in msg_off and "未扣费" in msg_off
    assert "sugarberry.cc" not in msg_off
    assert "developer.mozilla.org" not in msg_off
    assert "sk-secret" not in msg_off

    msg_cus = format_llm_user_error(exc_402, is_official=False)
    assert "自定义模型接口" in msg_cus and "402" in msg_cus
    assert "sugarberry.cc" not in msg_cus

    # 2. 端到端测试：先不配备用上游 -> 触发 402 -> 验证脱敏气泡/零扣费/后台记 402 日志/下一轮历史无报错污染
    user_id, token, char_id = _ensure_user_and_char(f"err402_{uuid.uuid4().hex[:8]}@example.com")
    headers = {"Authorization": f"Bearer {token}"}
    with SessionLocal() as db:
        om_no_fb = OfficialModel(
            display_name="测试官方402无备",
            model_name="claude-test-402",
            base_url="https://sugarberry.cc/v1",
            api_key="sk-official-primary-key",
            input_price_per_m=1.0,
            output_price_per_m=2.0,
            is_enabled=True,
        )
        om_with_fb = OfficialModel(
            display_name="测试官方402有备",
            model_name="claude-test-402-fb",
            base_url="https://sugarberry.cc/v1",
            api_key="sk-official-primary-key",
            fallback_base_url="https://backup.example.com/v1",
            fallback_api_key="sk-official-backup-key",
            fallback_model_name="claude-backup-ok",
            input_price_per_m=1.0,
            output_price_per_m=2.0,
            is_enabled=True,
        )
        db.add(om_no_fb)
        db.add(om_with_fb)
        db.flush()
        u = db.get(User, user_id)
        assert u is not None
        u.wallet_balance = 10.0
        u.llm_channel_mode = "official"
        u.official_model_id = om_no_fb.id
        db.commit()
        om_with_fb_id = om_with_fb.id

    seen_histories: list[list[dict]] = []

    async def _fake_stream_402(**kwargs):
        om = kwargs.get("official_model")
        seen_histories.append(list(kwargs.get("messages") or []))
        if om is not None and "sugarberry.cc" in (om.base_url or ""):
            raise exc_402
        yield "备用上游无缝接管，正常演绎本轮剧情正文！"

    monkeypatch.setattr(gen_hub_module, "stream_llm_completion", _fake_stream_402)

    transport = ASGITransport(app=app)
    async with AsyncClient(transport=transport, base_url="http://test") as client:
        init_res = await client.get(f"/api/chats/by-character/{char_id}", headers=headers)
        assert init_res.status_code == 200
        chat_id = init_res.json()["chat"]["id"]

        # 2a. 主渠道 402 且无备用：报错脱敏、未扣费
        r1 = await client.post(
            f"/api/chats/{chat_id}/messages",
            headers=headers,
            json={"content": "第一轮测试 402 脱敏"},
        )
        assert r1.status_code == 200, r1.text
        t1_id = r1.json()["taskId"]
        await _wait_task_finished(t1_id)
        ts1 = gen_hub_module.generation_hub.get_task(t1_id)
        assert ts1 is not None and ts1.error is not None
        assert "sugarberry.cc" not in ts1.error
        assert "developer.mozilla.org" not in ts1.error
        assert "HTTP 402" in ts1.error

        with SessionLocal() as db:
            u = db.get(User, user_id)
            assert u is not None and abs(float(u.wallet_balance) - 10.0) < 1e-6
            latest_err = db.scalar(
                select(SystemErrorLog)
                .where(SystemErrorLog.user_id == user_id)
                .order_by(desc(SystemErrorLog.created_at))
            )
            assert latest_err is not None
            assert latest_err.status_code == 402
            assert "sk-secret" not in (latest_err.message or "")

        # 2b. 切换为带备用上游的官方模型，再发第二轮消息：
        #     (1) 主上游 402 自动无缝切到备用上游成功生成；
        #     (2) 第一轮报错占位消息 `*生成异常：...*` 绝不能出现在第二轮发给模型的历史上下文中！
        with SessionLocal() as db:
            u = db.get(User, user_id)
            assert u is not None
            u.official_model_id = om_with_fb_id
            db.commit()

        r2 = await client.post(
            f"/api/chats/{chat_id}/messages",
            headers=headers,
            json={"content": "第二轮验证402自动故障转移与历史洁净"},
        )
        assert r2.status_code == 200, r2.text
        t2_id = r2.json()["taskId"]
        await _wait_task_finished(t2_id)
        ts2 = gen_hub_module.generation_hub.get_task(t2_id)
        assert ts2 is not None and ts2.error is None
        assert "备用上游无缝接管" in ts2.display_text
        # seen_histories[-1] 是第二轮切备用上游时发给模型的消息，绝不能包含第一轮的“生成异常”
        last_prompt_blob = "\n".join(str(m.get("content") or "") for m in seen_histories[-1])
        assert "生成异常" not in last_prompt_blob
        assert "HTTP 402" not in last_prompt_blob



