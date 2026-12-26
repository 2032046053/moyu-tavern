"""用户全局默认预设 + 异步剧情生图任务中心 & Cloudflare 520 重试/回退回归测试。"""

import base64
import json
import os
from pathlib import Path
import tempfile
import time
import uuid

if "DATABASE_URL" not in os.environ:
    _tmp_dir = tempfile.mkdtemp(prefix="moyu_tavern_default_preset_imgtask_")
    os.environ["DATABASE_URL"] = f"sqlite:///{Path(_tmp_dir) / 'test.db'}"
    os.environ["UPLOAD_DIR"] = str(Path(_tmp_dir) / "uploads")
    os.environ["JWT_SECRET"] = "moyu-default-preset-imgtask-secret-2026"

from fastapi.testclient import TestClient  # noqa: E402
import httpx  # noqa: E402
import pytest  # noqa: E402

from app.api import image_gen_routes  # noqa: E402
from app.core.database import Base, SessionLocal, engine, run_lightweight_migrations  # noqa: E402
from app.core.security import create_access_token, hash_password  # noqa: E402
from app.main import app  # noqa: E402
from app.models.entities import User  # noqa: E402
from app.services import image_gen_service  # noqa: E402

_TINY_PNG = base64.b64decode(
    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII="
)
_TINY_PNG_B64 = base64.b64encode(_TINY_PNG).decode("ascii")


def _ensure_schema() -> None:
    Base.metadata.create_all(bind=engine)
    run_lightweight_migrations()


def _create_user(*, balance: float = 20.0) -> tuple[str, dict[str, str]]:
    _ensure_schema()
    suffix = uuid.uuid4().hex[:8]
    with SessionLocal() as db:
        u = User(
            email=f"defpreset_{suffix}@test.local",
            password_hash=hash_password("Pass123456!"),
            nickname=f"默认预设测试_{suffix}",
            is_admin=False,
            is_active=True,
            wallet_balance=balance,
        )
        db.add(u)
        db.commit()
        db.refresh(u)
        token = create_access_token(u.id, token_version=u.token_version)
        return u.id, {"Authorization": f"Bearer {token}"}


def test_user_default_preset_crud_new_session_inheritance_and_delete_reset():
    with TestClient(app) as client:
        _, headers_a = _create_user()
        _, headers_b = _create_user()

        # 1) 初始全局默认预设为官方 preset_default
        list_res = client.get("/api/presets", headers=headers_a)
        assert list_res.status_code == 200, list_res.text
        assert list_res.json()["defaultPresetId"] == "preset_default"

        # 2) 新建自定义预设（含独特温度 0.42），将其设为全局默认预设
        create_res = client.post(
            "/api/presets",
            headers=headers_a,
            json={
                "name": "我的专属默认预设",
                "description": "用于回归验证新会话自动继承默认预设",
                "prompts": [
                    {
                        "identifier": "main",
                        "name": "主系统指令",
                        "role": "system",
                        "content": "You are a vivid interactive storyteller.",
                        "enabled": True,
                        "system_prompt": True,
                        "marker": False,
                        "injection_position": 0,
                        "injection_depth": 4,
                    }
                ],
                "sampling": {
                    "temperature": 0.42,
                    "top_p": 0.9,
                    "frequency_penalty": 0.0,
                    "presence_penalty": 0.0,
                    "max_tokens": 1200,
                },
            },
        )
        assert create_res.status_code == 200, create_res.text
        custom_preset_id = create_res.json()["preset"]["id"]

        # 不存在的预设返回 404
        bad_set = client.put(
            "/api/presets/default",
            headers=headers_a,
            json={"presetId": "non_existent_preset_xyz"},
        )
        assert bad_set.status_code == 404

        # 合法设置全局默认预设
        set_res = client.put(
            "/api/presets/default",
            headers=headers_a,
            json={"presetId": custom_preset_id},
        )
        assert set_res.status_code == 200, set_res.text
        assert set_res.json()["defaultPresetId"] == custom_preset_id

        # 再次拉取列表，确认持久化
        list_after = client.get("/api/presets", headers=headers_a)
        assert list_after.status_code == 200
        assert list_after.json()["defaultPresetId"] == custom_preset_id

        # 用户 B 隔离：不受用户 A 默认预设影响，且无法设置用户 A 的私有预设为默认
        list_b = client.get("/api/presets", headers=headers_b)
        assert list_b.status_code == 200
        assert list_b.json()["defaultPresetId"] == "preset_default"
        cross_set = client.put(
            "/api/presets/default",
            headers=headers_b,
            json={"presetId": custom_preset_id},
        )
        assert cross_set.status_code == 404

        # 3) 用户 A 创建全新角色并首次进入会话：自动继承自定义默认预设与温度
        char_res = client.post(
            "/api/characters",
            headers=headers_a,
            json={
                "name": "默认预设验证角色",
                "title": "测试旅伴",
                "tagline": "测试默认预设继承",
                "systemPersona": "性格温和的测试角色",
                "greeting": "你好，欢迎回到酒馆。",
                "isPublished": False,
                "isPrivate": True,
            },
        )
        assert char_res.status_code == 200, char_res.text
        char_id = char_res.json()["character"]["id"]

        chat_res = client.get(f"/api/chats/by-character/{char_id}", headers=headers_a)
        assert chat_res.status_code == 200, chat_res.text
        chat_body = chat_res.json()
        chat_obj = chat_body["chat"]
        assert chat_obj["presetId"] == custom_preset_id
        assert chat_obj["presetName"] == "我的专属默认预设"
        assert float(chat_obj["temperature"]) == pytest.approx(0.42, abs=0.01)

        # 4) 删除当前默认自定义预设：自动安全回退到 preset_default
        del_res = client.delete(f"/api/presets/{custom_preset_id}", headers=headers_a)
        assert del_res.status_code == 200, del_res.text
        assert del_res.json()["defaultPresetId"] == "preset_default"

        list_reset = client.get("/api/presets", headers=headers_a)
        assert list_reset.status_code == 200
        assert list_reset.json()["defaultPresetId"] == "preset_default"


def test_async_image_gen_task_lifecycle_and_user_isolation(monkeypatch: pytest.MonkeyPatch):
    with TestClient(app) as client:
        _, headers_a = _create_user()
        _, headers_b = _create_user()

        # 配置自定义生图 API（免去官方模型配置依赖）
        cfg_res = client.put(
            "/api/image-gen/config",
            headers=headers_a,
            json={
                "channelMode": "custom",
                "customProvider": "openai",
                "customBaseUrl": "https://img-relay.example.com/v1",
                "customApiKey": "sk-async-img-test-1234",
                "customModel": "gpt-image-2.6",
            },
        )
        assert cfg_res.status_code == 200, cfg_res.text

        # 创建测试角色与会话
        char_res = client.post(
            "/api/characters",
            headers=headers_a,
            json={
                "name": "异步生图测试角色",
                "title": "画廊少女",
                "tagline": "测试异步生图任务中心",
                "systemPersona": "温柔的画师少女",
                "openingMessage": "窗外的雨停了，画布上泛起柔和的暮色。",
                "isPublished": False,
                "isPrivate": True,
            },
        )
        assert char_res.status_code == 200, char_res.text
        char_id = char_res.json()["character"]["id"]
        chat_res = client.get(f"/api/chats/by-character/{char_id}", headers=headers_a)
        assert chat_res.status_code == 200, chat_res.text
        chat_body = chat_res.json()
        chat_obj = chat_body["chat"]
        chat_id = chat_obj["id"]
        msgs = chat_body.get("messages") or chat_obj.get("messages") or []
        assert msgs, f"unexpected chat payload: {chat_body}"
        msg_id = msgs[0]["id"]

        async def _fake_render_ok(**kwargs):
            return _TINY_PNG, ".png"

        monkeypatch.setattr(image_gen_routes, "render_image_bytes", _fake_render_ok)

        # 1) 异步创建生图任务（立即返回 taskId）
        submit_res = client.post(
            "/api/image-gen/tasks",
            headers=headers_a,
            json={
                "chatId": chat_id,
                "messageId": msg_id,
                "characterId": char_id,
                "prompt": "1girl, silver hair, moonlit tavern window, anime CG",
                "size": "832x1216",
            },
        )
        assert submit_res.status_code == 200, submit_res.text
        submit_body = submit_res.json()
        task_id = submit_body["taskId"]
        assert task_id.startswith("imgtask_")

        # 2) 其他用户无权查询该任务（严格隔离返回 404）
        forbid_res = client.get(f"/api/image-gen/tasks/{task_id}", headers=headers_b)
        assert forbid_res.status_code == 404

        # 3) 轮询直到任务完成
        final_body = None
        for _ in range(40):
            poll_res = client.get(f"/api/image-gen/tasks/{task_id}", headers=headers_a)
            assert poll_res.status_code == 200, poll_res.text
            assert poll_res.headers.get("cache-control") == "no-store"
            body = poll_res.json()
            if body["status"] in ("done", "failed"):
                final_body = body
                break
            time.sleep(0.05)

        assert final_body is not None, "async image-gen task timed out in test"
        assert final_body["status"] == "done", final_body
        ill = final_body["illustration"]
        assert isinstance(ill, dict)
        assert str(ill.get("url") or "").startswith("/uploads/cg_")
        assert ill.get("model") == "gpt-image-2.6"

        # 验证已落库挂载到对应剧情消息
        reload_chat = client.get(f"/api/chats/by-character/{char_id}", headers=headers_a)
        assert reload_chat.status_code == 200
        reload_body = reload_chat.json()
        reloaded_msgs = reload_body.get("messages") or reload_body["chat"].get("messages") or []
        reloaded_msg = reloaded_msgs[0]
        assert any(it.get("id") == ill["id"] for it in reloaded_msg.get("illustrations", []))

        # 4) 验证上游异常时任务干净转为 failed 并返回中文报错
        async def _fake_render_fail(**kwargs):
            raise RuntimeError("模拟上游生图网关异常")

        monkeypatch.setattr(image_gen_routes, "render_image_bytes", _fake_render_fail)
        fail_submit = client.post(
            "/api/image-gen/tasks",
            headers=headers_a,
            json={
                "chatId": chat_id,
                "messageId": msg_id,
                "characterId": char_id,
                "prompt": "1girl, rainy alley",
            },
        )
        assert fail_submit.status_code == 200
        fail_tid = fail_submit.json()["taskId"]
        fail_final = None
        for _ in range(40):
            r = client.get(f"/api/image-gen/tasks/{fail_tid}", headers=headers_a)
            assert r.status_code == 200
            b = r.json()
            if b["status"] in ("done", "failed"):
                fail_final = b
                break
            time.sleep(0.05)
        assert fail_final is not None
        assert fail_final["status"] == "failed"
        assert "模拟上游生图网关异常" in (fail_final.get("error") or "")
        assert fail_final["statusCode"] == 502
        assert fail_final["prompt"] == "1girl, rainy alley"

        # 5) 验证自动写词成功但第 2 阶段生图失败时，failed 任务依然保留第 1 阶段生成的 prompt/negativePrompt 以便前端一键「改词重试」
        async def _fake_compose_prompt(**kwargs):
            return {
                "prompt": "masterpiece, 1girl, silver hair, neon rain tavern window",
                "negativePrompt": "lowres, blurry",
                "appearanceTag": "silver hair",
                "stylePreset": "anime",
                "source": "llm:writer-mock",
            }

        monkeypatch.setattr(
            image_gen_routes, "compose_story_image_prompt", _fake_compose_prompt
        )
        auto_fail_submit = client.post(
            "/api/image-gen/tasks",
            headers=headers_a,
            json={
                "chatId": chat_id,
                "messageId": msg_id,
                "characterId": char_id,
                "sceneText": "窗外细雨落下，她把温热的茶盏推到你面前。",
            },
        )
        assert auto_fail_submit.status_code == 200
        auto_fail_tid = auto_fail_submit.json()["taskId"]
        auto_fail_final = None
        for _ in range(40):
            r = client.get(f"/api/image-gen/tasks/{auto_fail_tid}", headers=headers_a)
            assert r.status_code == 200
            b = r.json()
            if b["status"] in ("done", "failed"):
                auto_fail_final = b
                break
            time.sleep(0.05)
        assert auto_fail_final is not None
        assert auto_fail_final["status"] == "failed"
        assert (
            auto_fail_final["prompt"]
            == "masterpiece, 1girl, silver hair, neon rain tavern window"
        )
        assert auto_fail_final["negativePrompt"] == "lowres, blurry"


@pytest.mark.asyncio
async def test_image_gen_upstream_cloudflare_520_retry_and_chat_image_fallback(
    monkeypatch: pytest.MonkeyPatch,
):
    monkeypatch.setattr(image_gen_service, "_RETRY_DELAY_SECONDS", 0.0)

    # 1) 验证 Cloudflare 520 JSON & 524 HTML 格式化为友好中文提示（绝不泄漏原始 HTML）
    cf_520_resp = httpx.Response(
        520,
        json={
            "message": "The origin web server returned an invalid or incomplete response to Cloudflare. This typically indicates the origin is overloaded or misconfigured."
        },
    )
    msg_520 = image_gen_service._format_upstream_err(cf_520_resp)
    assert "Cloudflare 520" in msg_520
    assert "上游生图网关" in msg_520

    cf_524_html = httpx.Response(
        524,
        text="<!DOCTYPE html><html><head><title>524: A timeout occurred</title></head><body>Cloudflare</body></html>",
    )
    msg_524 = image_gen_service._format_upstream_err(cf_524_html)
    assert "Cloudflare 524" in msg_524
    assert "<html>" not in msg_524.lower()

    # 2) Case A: /v1/images/generations 首次 520，自动重试一次后成功出图
    calls_retry: list[str] = []

    async def _fake_post_retry(self, url, **kwargs):
        calls_retry.append(str(url))
        if len(calls_retry) == 1:
            return httpx.Response(
                520,
                json={"message": "The origin web server returned an invalid or incomplete response to Cloudflare."},
            )
        return httpx.Response(200, json={"data": [{"b64_json": _TINY_PNG_B64}]})

    monkeypatch.setattr(httpx.AsyncClient, "post", _fake_post_retry)
    img_bytes, suffix = await image_gen_service.render_image_bytes(
        provider="openai",
        base_url="https://relay.example.com/v1",
        api_key="sk-test",
        model_name="gpt-image-2.6",
        prompt="1girl, lantern night",
        size="832x1216",
    )
    assert img_bytes == _TINY_PNG
    assert suffix == ".png"
    assert len(calls_retry) == 2
    assert all(u.endswith("/v1/images/generations") for u in calls_retry)

    # 3) Case B: /v1/images/generations 连续 520 -> 自动跨协议回退到 /v1/chat/completions 并成功出图
    calls_fallback: list[str] = []

    async def _fake_post_fallback(self, url, **kwargs):
        u = str(url)
        calls_fallback.append(u)
        if u.endswith("/images/generations"):
            return httpx.Response(
                520,
                json={"message": "The origin web server returned an invalid or incomplete response to Cloudflare."},
            )
        return httpx.Response(
            200,
            json={
                "choices": [
                    {
                        "message": {
                            "content": "Here is your illustration.",
                            "images": [{"b64_json": _TINY_PNG_B64}],
                        }
                    }
                ]
            },
        )

    monkeypatch.setattr(httpx.AsyncClient, "post", _fake_post_fallback)
    fb_bytes, fb_suffix = await image_gen_service.render_image_bytes(
        provider="openai",
        base_url="https://relay.example.com/v1",
        api_key="sk-test",
        model_name="gpt-image-2.6",
        prompt="1girl, cherry blossom courtyard",
        size="832x1216",
    )
    assert fb_bytes == _TINY_PNG
    assert fb_suffix == ".png"
    assert any(u.endswith("/images/generations") for u in calls_fallback)
    assert any(u.endswith("/chat/completions") for u in calls_fallback)
