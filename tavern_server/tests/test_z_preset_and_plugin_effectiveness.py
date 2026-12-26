"""端到端回归测试：预设（Preset）与第三方插件（Plugin）全链路真实生效性验证。

覆盖修复的 10 大根因：
1. 预设末尾 assistant prefill 绝不被 Ny八股去除器避雷词 / 导演指令 / Gemini squash_mid_system 压盖；
2. 温度优先级（插件显式覆写 > 会话温度滑块 > 预设温度）与预设编辑同步会话温度；
3. 嵌套宏 {{setvar::k::{{char}}...}} 及预设与世界书共享 {{getvar::k}} 变量表；
4. 直连 Claude / Gemini 原生 API 与 OpenAI / ChatGPT 订阅透传采样、思考预算与 prefill；
5. 上下文预览 (?preview=true) 与本机订阅 prepare 完整包含插件钩子与生效诊断摘要（且预览不污染插件日志）；
6. 插件正则保留长模板（>2000 字符）、trimStrings 与 MD_DISPLAY placement；
7. 沙盒编辑官方预设自动克隆并重绑当前会话、沙盒按 ID 懒加载预设、沙盒同步 reasoningEffort/extraBody 自动解锁 respectTavernSettings；
8. 沙盒运行时支持 TavernHelper.injectPrompts/uninjectPrompts、递归配置采集、CHAT_COMPLETION_PROMPT_READY 与 oai_settings 同步。
"""

from __future__ import annotations

import json
import uuid

from fastapi.testclient import TestClient

from app.core.database import SessionLocal
from app.services.seed_data import seed_defaults_if_empty
from app.engine.macro_and_status import expand_macros
from app.engine.plugin_engine import apply_user_plugins_to_turn, normalize_plugin_hooks
from app.engine.preset_engine import parse_imported_preset_json
from app.engine.prompt_builder import build_tavern_messages
from app.main import app
from app.models.entities import ChatSession, PromptPreset, UserPlugin
from app.services import chatgpt_plan
from app.services.llm_client import prepare_cache_aware_payload
from app.services.native_llm import native_request


def _register_and_login(client: TestClient) -> tuple[dict[str, str], str]:
    with SessionLocal() as db:
        seed_defaults_if_empty(db)
    email = f"eff_{uuid.uuid4().hex[:8]}@example.com"
    res = client.post(
        "/api/auth/register",
        json={"email": email, "password": "Password123!", "nickname": "测试旅人"},
    )
    assert res.status_code == 200, res.text
    data = res.json()
    return {"Authorization": f"Bearer {data['accessToken']}"}, data["user"]["id"]


def test_preset_trailing_assistant_prefill_preserved_with_ny_bagu_and_gemini():
    """预设尾部 assistant prefill 在开启 Ny八股避雷词、导演指令与 Gemini squash_mid_system 时必须仍位于最终末位。"""
    raw_st_preset = json.dumps(
        {
            "preset_name": "Izumi_Prefill_Test",
            "temperature": 0.95,
            "top_p": 0.93,
            "reasoning_effort": "high",
            "prompts": [
                {"identifier": "main", "name": "主指令", "role": "system", "content": "{{setvar::style::{{char}}细腻文风}}你扮演{{char}}。"},
                {"identifier": "worldInfoBefore", "marker": True, "role": "system"},
                {"identifier": "charDescription", "marker": True, "role": "system"},
                {"identifier": "chatHistory", "marker": True, "role": "system"},
                {"identifier": "prefill_tail", "name": "尾部预填充", "role": "assistant", "content": "<thinking>\n开始构思"},
            ],
            "prompt_order": [
                {
                    "character_id": 100001,
                    "order": [
                        {"identifier": "main", "enabled": True},
                        {"identifier": "worldInfoBefore", "enabled": True},
                        {"identifier": "charDescription", "enabled": True},
                        {"identifier": "chatHistory", "enabled": True},
                        {"identifier": "prefill_tail", "enabled": True},
                    ],
                }
            ],
        },
        ensure_ascii=False,
    )
    _name, _desc, sampling, prompts = parse_imported_preset_json(raw_st_preset)
    assert sampling["reasoning_effort"] == "high"

    messages = build_tavern_messages(
        char_name="星野奏",
        char_title="主唱",
        system_persona="温柔开朗",
        user_name="旅人",
        user_persona="听众",
        enable_status_bar=False,
        initial_location="排练室",
        current_affinity=70,
        candidate_lore_entries=[
            {"title": "文风设定", "content": "采用{{getvar::style}}书写", "constant": True, "enabled": True}
        ],
        history=[{"role": "user", "content": "今晚唱什么歌？"}],
        preset={"sampling": sampling, "prompts": prompts},
        director_whisper="安排一次突发停电",
        banned_phrases=["一丝不易察觉", "空气仿佛凝固"],
    )
    # 1. 嵌套 {{setvar::style::{{char}}细腻文风}} 与世界书内 {{getvar::style}} 正确共享展开
    full_blob = "\n".join(m["content"] for m in messages)
    assert "{{setvar" not in full_blob
    assert "{{getvar" not in full_blob
    assert "采用星野奏细腻文风书写" in full_blob

    # 2. 尾部 assistant prefill 必须位于最后一条（导演纸条与避雷词在其之前）
    assert messages[-1]["role"] == "assistant"
    assert messages[-1]["content"].startswith("<thinking>")

    # 3. 叠加启用的插件（含 Ny八股避雷词 + after_last_user system 注入）后，assistant prefill 依然在最后
    with TestClient(app) as client:
        _headers, uid = _register_and_login(client)
        with SessionLocal() as db:
            plg = UserPlugin(
                user_id=uid,
                slug="ny-bagu-prefill-test",
                name="Ny八股去除器",
                runtime_type="hybrid",
                is_enabled=True,
                settings_json=json.dumps({"Ny-bagu-remover": {"enabled": True, "bannedWords": ["猛地一震", "瞳孔骤缩"]}}),
                hooks_json=json.dumps(
                    normalize_plugin_hooks(
                        {
                            "promptInjections": [
                                {
                                    "id": "inj_after",
                                    "name": "后置规则",
                                    "position": "after_last_user",
                                    "role": "system",
                                    "content": "保持节奏紧凑",
                                    "enabled": True,
                                }
                            ]
                        }
                    )
                ),
            )
            db.add(plg)
            db.commit()

            out_msgs, out_samp, applied = apply_user_plugins_to_turn(
                db, uid, messages, sampling, char_name="星野奏", user_name="旅人", record_logs=False
            )
            assert applied
            assert out_msgs[-1]["role"] == "assistant"
            assert out_msgs[-1]["content"].startswith("<thinking>")

            # 4. 经过 Gemini 通道（squash_mid_system=True）转换后，末尾依然是 assistant prefill 而非 [System Note]
            payload, _hdrs = prepare_cache_aware_payload(
                messages=out_msgs,
                model="次/抗截断/gemini-4-hydrogen",
                base_url="https://proxy.example.com/v1",
                temperature=0.95,
                sampling=out_samp,
            )
            assert payload["messages"][-1]["role"] == "assistant"
            assert payload["messages"][-1]["content"].startswith("<thinking>")
            assert payload["reasoning_effort"] == "high"


def test_native_claude_gemini_and_chatgpt_plan_forward_sampling_thinking_and_prefill():
    """原生 Claude / Gemini 直连与 ChatGPT 订阅均须正确透传采样、思考档位与 prefill。"""
    msgs = [
        {"role": "system", "content": "你是角色扮演导演"},
        {"role": "user", "content": "继续推进剧情"},
    ]
    sampling = {
        "max_tokens": 3072,
        "top_p": 0.88,
        "top_k": 40,
        "frequency_penalty": 0.25,
        "presence_penalty": 0.15,
        "thinking_mode": "control",
        "reasoning_effort": "high",
        "assistant_prefill": "好的，故事继续：",
        "session_id": "moyu_fixed_123",
    }

    # Claude native
    proto_c, _url_c, hdrs_c, body_c = native_request(
        "https://api.anthropic.com/v1", "claude-sonnet-4-5", "sk-test", msgs, sampling, temperature=0.9
    )
    assert proto_c == "claude"
    assert hdrs_c["X-Session-Id"] == "moyu_fixed_123"
    assert body_c["thinking"] == {"type": "enabled", "budget_tokens": 8192}
    assert body_c["max_tokens"] > 8192
    assert "temperature" not in body_c  # Anthropic extended thinking 禁用自定义 temperature
    assert body_c["messages"][-1]["role"] == "assistant"
    assert body_c["messages"][-1]["content"][0]["text"] == "好的，故事继续："

    # Claude without thinking -> forwards temperature and top_k
    _p2, _u2, _h2, body_c_plain = native_request(
        "https://api.anthropic.com/v1",
        "claude-sonnet-4-5",
        "sk-test",
        msgs,
        {"max_tokens": 2048, "top_k": 32, "thinking_mode": "disable"},
        temperature=0.72,
    )
    assert body_c_plain["temperature"] == 0.72
    assert body_c_plain["top_k"] == 32
    assert "thinking" not in body_c_plain

    # Gemini native (control + high effort)
    proto_g, _url_g, hdrs_g, body_g = native_request(
        "https://generativelanguage.googleapis.com/v1beta", "gemini-2.5-pro", "gm-test", msgs, sampling, temperature=1.05
    )
    assert proto_g == "gemini"
    assert hdrs_g["X-Session-Id"] == "moyu_fixed_123"
    gcfg = body_g["generationConfig"]
    assert gcfg["temperature"] == 1.05
    assert gcfg["topP"] == 0.88
    assert gcfg["topK"] == 40
    assert gcfg["frequencyPenalty"] == 0.25
    assert gcfg["presencePenalty"] == 0.15
    assert gcfg["thinkingConfig"] == {"thinkingBudget": 8192}
    assert body_g["contents"][-1]["role"] == "model"
    assert body_g["contents"][-1]["parts"][0]["text"] == "好的，故事继续："

    # Gemini native (disable thinking)
    _pg2, _ug2, _hg2, body_g_off = native_request(
        "https://generativelanguage.googleapis.com/v1beta",
        "gemini-2.5-flash",
        "gm-test",
        msgs,
        {"thinking_mode": "disable"},
        temperature=0.8,
    )
    assert body_g_off["generationConfig"]["thinkingConfig"] == {"thinkingBudget": 0}

    # ChatGPT plan forwards prefill & reasoning.effort while omitting temperature
    gpt_body = chatgpt_plan.request_body("gpt-5", msgs, sampling=sampling)
    assert "temperature" not in gpt_body
    assert gpt_body["reasoning"] == {"effort": "high"}
    assert gpt_body["input"][-1] == {"role": "assistant", "content": "好的，故事继续："}


def test_temperature_precedence_preview_parity_and_sandbox_bridge():
    """验证会话温度滑块生效、预设更新同步温度、preview 包含插件且不写脏日志、沙盒官方预设克隆自动重绑会话。"""
    with TestClient(app) as client:
        headers, uid = _register_and_login(client)

        # 创建一个独立测试角色（保证隔离测试下零外部依赖）
        char_res = client.post(
            "/api/characters",
            headers=headers,
            json={
                "name": "星野奏测试卡",
                "title": "主唱",
                "systemPersona": "温柔开朗的乐队主唱",
                "openingMessage": "欢迎来到排练室，{{user}}。",
                "initialLocation": "排练室",
            },
        )
        assert char_res.status_code == 200, char_res.text
        char_id = char_res.json()["character"]["id"]

        # 1. 进入会话并拖动会话温度滑块到 1.25
        chat_res = client.get(f"/api/chats/by-character/{char_id}", headers=headers)
        assert chat_res.status_code == 200
        chat_id = chat_res.json()["chat"]["id"]

        upd = client.patch(f"/api/chats/{chat_id}/settings", headers=headers, json={"temperature": 1.25})
        assert upd.status_code == 200

        # 2. 验证 ?preview=true 返回生效温度 = 1.25（不再被默认预设 0.85 覆盖！）
        prev1 = client.get(f"/api/chats/by-character/{char_id}?preview=true", headers=headers)
        assert prev1.status_code == 200
        p1_data = prev1.json()
        assert abs(p1_data["effectiveTemperature"] - 1.25) < 1e-4
        assert p1_data["activePreset"]["id"] == "preset_default"

        # 3. 安装一个带提示词注入 + prefill + 长正则的插件，验证 preview 与 local prepare 都立即生效且 preview 不刷日志
        long_html = "<div>" + ("A" * 4500) + "$1</div>"
        plg_pkg = {
            "name": "测试全功能插件",
            "version": "1.0.0",
            "hooks": {
                "promptInjections": [
                    {
                        "id": "inj_test_1",
                        "name": "测试注入",
                        "position": "system_suffix",
                        "role": "system",
                        "content": "PLUGIN_SENTINEL_MARKER_{{char}}",
                        "enabled": True,
                    }
                ],
                "regexRules": [
                    {
                        "id": "rx_long_1",
                        "scriptName": "超长美化模板",
                        "findRegex": "/<tag>([\\s\\S]*?)<\\/tag>/g",
                        "replaceString": long_html,
                        "trimStrings": ["TRIM_ME"],
                        "placement": [0],
                    }
                ],
                "requestOverrides": {
                    "respectTavernSettings": False,
                    "temperature": 0.45,
                    "assistantPrefill": "PLUGIN_PREFILL_START:",
                    "thinkingMode": "control",
                    "reasoningEffort": "medium",
                },
            },
        }
        inst = client.post(
            "/api/plugins/install-file",
            headers=headers,
            files={"file": ("full_plugin.json", json.dumps(plg_pkg, ensure_ascii=False).encode("utf-8"), "application/json")},
        )
        assert inst.status_code == 200, inst.text
        plugin = inst.json()["plugin"]
        plugin_id = plugin["id"]
        # 验证超长正则与 trimStrings 与 placement=[0]->[2] 未被截断丢弃
        saved_rx = plugin["hooks"]["regexRules"][0]
        assert len(saved_rx["replaceString"]) > 4000
        assert saved_rx["trimStrings"] == ["TRIM_ME"]
        assert 2 in saved_rx["placement"]

        # preview=true 必须包含插件注入、插件温度覆写 0.45、has_prefill=True，且不给插件刷运行日志
        logs_before = len(client.get(f"/api/plugins/{plugin_id}", headers=headers).json()["plugin"]["logs"])
        prev2 = client.get(f"/api/chats/by-character/{char_id}?preview=true", headers=headers).json()
        assert abs(prev2["effectiveTemperature"] - 0.45) < 1e-4
        assert prev2["effectiveSampling"]["thinking_mode"] == "control"
        assert prev2["effectiveSampling"]["reasoning_effort"] == "medium"
        assert prev2["effectiveSampling"]["has_prefill"] is True
        assert any(p["pluginId"] == plugin_id for p in prev2["appliedPlugins"])
        assert any("PLUGIN_SENTINEL_MARKER_" in m["content"] for m in prev2["messages"])
        logs_after = len(client.get(f"/api/plugins/{plugin_id}", headers=headers).json()["plugin"]["logs"])
        assert logs_after == logs_before

        # local subscription prepare 写入用户消息后，promptMessages[-1] 与后续 preview 均自动附带 assistant prefill
        prep = client.post(
            f"/api/chats/{chat_id}/messages/prepare",
            headers=headers,
            json={"content": "测试本地订阅预设插件", "localModel": "gemini-4-neon-high"},
        )
        assert prep.status_code == 200, prep.text
        prep_data = prep.json()
        assert prep_data["promptMessages"][-1] == {"role": "assistant", "content": "PLUGIN_PREFILL_START:"}
        assert abs(prep_data["effectiveTemperature"] - 0.45) < 1e-4
        assert prep_data["sampling"]["thinking_mode"] == "control"

        # 4. 测试沙盒桥接：同步 extraBody.thinking_budget 自动解锁 respectTavernSettings；编辑官方预设自动克隆并重绑会话
        st_plugin = client.post(
            "/api/plugins/install-file",
            headers=headers,
            files={"file": ("twintail_bridge.js", b"console.log('ready');", "application/javascript")},
        ).json()["plugin"]
        st_pid = st_plugin["id"]
        stoken = st_plugin["sandboxUrl"].split("stoken=")[1].split("&")[0]

        # 4a. 同步 reasoningEffort + extraBody.thinking_budget 自动解锁 respectTavernSettings=False
        sync_res = client.put(
            f"/api/plugins/sandbox/{st_pid}/state?stoken={stoken}",
            json={
                "hooks": {
                    "requestOverrides": {
                        "reasoningEffort": "high",
                        "extraBody": {"thinking_budget": 4096},
                    }
                },
                "mergeHooks": True,
            },
        )
        assert sync_res.status_code == 200, sync_res.text
        synced_ov = sync_res.json()["state"]["hooks"]["requestOverrides"]
        assert synced_ov["respectTavernSettings"] is False
        assert synced_ov["reasoningEffort"] == "high"
        assert synced_ov["extraBody"]["thinking_budget"] == 4096

        # 4b. 沙盒编辑官方预设 preset_default（传入 characterId） -> 克隆并自动重绑当前会话
        preset_upd = client.put(
            f"/api/plugins/sandbox/{st_pid}/presets/preset_default?stoken={stoken}",
            json={
                "characterId": char_id,
                "sampling": {"temperature": 1.12, "max_tokens": 3072},
                "prompts": [
                    {"identifier": "main_system", "name": "主指令", "role": "system", "enabled": True, "content": "SANDBOX_EDITED_PRESET"},
                    {"identifier": "chatHistory", "marker": True, "role": "system", "enabled": True},
                ],
            },
        )
        assert preset_upd.status_code == 200, preset_upd.text
        pu_data = preset_upd.json()
        assert pu_data["clonedFromOfficial"] is True
        cloned_id = pu_data["preset"]["id"]
        assert cloned_id != "preset_default"

        # 确认当前会话已自动切换到克隆副本
        with SessionLocal() as db:
            sess = db.get(ChatSession, chat_id)
            assert sess is not None
            assert sess.preset_id == cloned_id
            assert abs(sess.temperature - 1.12) < 1e-4

        # 4c. 单条预设懒加载接口正常返回 promptsLoaded=True
        single_p = client.get(f"/api/plugins/sandbox/{st_pid}/presets/{cloned_id}?stoken={stoken}")
        assert single_p.status_code == 200
        assert single_p.json()["preset"]["promptsLoaded"] is True
        assert any("SANDBOX_EDITED_PRESET" in p.get("content", "") for p in single_p.json()["preset"]["prompts"])

        # 4d. 沙盒 host.html 包含 TavernHelper.injectPrompts / uninjectPrompts / _collectConfigBlobs / CHAT_COMPLETION_PROMPT_READY
        host_html = client.get(f"/api/plugins/sandbox/{st_pid}/host.html?stoken={stoken}&characterId={char_id}").text
        assert "injectPrompts:" in host_html
        assert "uninjectPrompts:" in host_html
        assert "_collectConfigBlobs" in host_html
        assert "CHAT_COMPLETION_PROMPT_READY" in host_html

        # 5. 编辑自定义预设温度 -> 自动同步到跟随该预设旧温度的会话，同时保留 thinkingBudget 不被清空
        with SessionLocal() as db:
            p_ent = db.get(PromptPreset, cloned_id)
            assert p_ent is not None
            s_obj = json.loads(p_ent.sampling_json)
            s_obj["thinkingBudget"] = 2048
            p_ent.sampling_json = json.dumps(s_obj)
            db.commit()

        patch_p = client.patch(
            f"/api/presets/{cloned_id}",
            headers=headers,
            json={"sampling": {"temperature": 0.66, "top_p": 0.9, "max_tokens": 3072}},
        )
        assert patch_p.status_code == 200
        assert patch_p.json()["preset"]["sampling"]["thinkingBudget"] == 2048
        with SessionLocal() as db:
            sess2 = db.get(ChatSession, chat_id)
            assert abs(sess2.temperature - 0.66) < 1e-4


def test_nested_st_macro_setvar_with_char_expands_cleanly():
    variables: dict[str, str] = {}
    out1 = expand_macros("{{setvar::greet::你好，{{char}}}}{{getvar::greet}}", "星野奏", "旅人", variables=variables)
    assert out1 == "你好，星野奏"
    assert "{{setvar" not in out1
