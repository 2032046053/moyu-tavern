"""回归测试：高级 SillyTavern 角色卡内置正则、酒馆助手脚本、MVU 变量引擎、原版 HTML 状态栏捕获与沙盒隔离。"""
from __future__ import annotations

import io
import json
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import uuid

from fastapi.testclient import TestClient

from app.core.database import SessionLocal
from app.core.security import create_access_token
from app.engine.card_extensions import (
    extract_and_apply_mvu_updates,
    extract_card_bundle,
    parse_json_or_yaml_object,
)
from app.engine.card_parser import embed_chara_into_png
from app.engine.macro_and_status import strip_partial_blocks_for_display
from app.engine.prompt_builder import build_tavern_messages
from app.main import app
from app.models.entities import User


def _make_minimal_png_bytes() -> bytes:
    """构造合法 1x1 PNG 原始字节供写入 SillyTavern V2 chara tEXt 块。"""
    import struct
    import zlib

    def _chunk(ctype: bytes, data: bytes) -> bytes:
        crc = zlib.crc32(ctype + data) & 0xFFFFFFFF
        return struct.pack(">I", len(data)) + ctype + data + struct.pack(">I", crc)

    ihdr = struct.pack(">IIBBBBB", 1, 1, 8, 2, 0, 0, 0)
    idat = zlib.compress(b"\x00\xff\x99\xcc")
    return b"\x89PNG\r\n\x1a\n" + _chunk(b"IHDR", ihdr) + _chunk(b"IDAT", idat) + _chunk(b"IEND", b"")


def _create_user_headers() -> tuple[str, dict[str, str]]:
    email = f"card_ext_{uuid.uuid4().hex[:8]}@example.com"
    with SessionLocal() as db:
        u = User(
            email=email,
            password_hash="test_hash",
            nickname="老酒馆旅人",
            is_active=True,
        )
        db.add(u)
        db.commit()
        db.refresh(u)
        uid = u.id
        token = create_access_token(uid, token_version=u.token_version)
    return uid, {"Authorization": f"Bearer {token}"}


def _build_advanced_st_card() -> dict:
    """构造高度还原真实中文 SillyTavern 进阶角色卡（世界书 + [InitVar] YAML + 卡内 HTML 状态栏正则 + tavern_helper 脚本按钮 + depth_prompt）。"""
    init_var_yaml = """```yaml
心里话: 他是不是又看出来我在逞强了。
好感度: [65, "范围 0 到 100"]
怀孕状态: 未怀孕
场景读数:
  日期: "2026-06-04"
  时刻: "08:30"
  地点: 星炬学院医务室
生理周期:
  阶段: 卵泡期
  天数: 第 8 天
  身体状态: 身体正在重新稳定，精神比刚醒来时轻一点
今日着装:
  上衣: 学院制式白衬衫
  外套: 略宽大的深蓝开衫
  鞋子: 白色帆布鞋
```"""
    return {
        "spec": "chara_card_v2",
        "spec_version": "2.0",
        "data": {
            "name": "达妮娅",
            "creator_notes": "若能以谎言缝补心脏 · 进阶状态栏测试卡",
            "description": "星炬学院虚质科学部在读学生，随身携带黑色手工小熊玩偶「骗术师」。",
            "first_mes": "「光有点刺眼……{{user}}？你怎么这副表情啊。」",
            "tags": ["状态栏", "MVU", "校园"],
            "character_book": {
                "name": "达妮娅 · 学院设定集",
                "entries": [
                    {
                        "id": 1,
                        "comment": "[InitVar] 达妮娅变量初始化",
                        "keys": ["initvar"],
                        "content": init_var_yaml,
                        "constant": False,
                        "enabled": True,
                    },
                    {
                        "id": 2,
                        "comment": "星炬学院医务室",
                        "keys": ["星炬学院", "医务室"],
                        "content": "星炬学院东翼二楼的阳光病房，常年弥漫淡淡消毒水与橙花味。",
                        "constant": True,
                        "enabled": True,
                    },
                ],
            },
            "extensions": {
                "depth_prompt": {
                    "prompt": "【角色内心锚点】当前心里话：{{get_message_variable::stat_data.心里话}}",
                    "depth": 2,
                    "role": "system",
                },
                "regex_scripts": [
                    {
                        "id": "dania_html_status",
                        "scriptName": "达妮娅状态栏渲染",
                        "findRegex": "/<card_status>([\\s\\S]*?)<\\/card_status>/gi",
                        "replaceString": "<div class='dania-status-card'><style>.dania-status-card{padding:12px;border-radius:14px;background:#fff5f8;}</style><h4>达妮娅状态栏</h4><p>$1</p></div>",
                        "placement": [2],
                        "disabled": False,
                        "markdownOnly": True,
                        "promptOnly": False,
                    },
                    {
                        "id": "dania_prompt_clean",
                        "scriptName": "过滤历史OOC标签",
                        "findRegex": "/\\[OOC_CLEAN\\]/g",
                        "replaceString": "",
                        "placement": [2],
                        "disabled": False,
                        "markdownOnly": False,
                        "promptOnly": True,
                    },
                ],
                # 真实 JS-Slash-Runner 导出格式：元组数组 [["scripts", [...]], ["variables", {...}]]
                "tavern_helper": [
                    [
                        "scripts",
                        [
                            {
                                "type": "script",
                                "id": "dania_hud_script",
                                "name": "达妮娅状态面板脚本",
                                "enabled": True,
                                "info": "提供底部状态栏快捷按钮与动态刷新",
                                "content": "eventOn(getButtonEvent('状态栏'), () => { const vars = getVariables(); $('#moyu_card_script_root').html('<div class=\"ok\">' + (vars.stat_data?.心里话 || '') + '</div>'); });",
                                "button": {
                                    "enabled": True,
                                    "buttons": [
                                        {"name": "状态栏", "visible": True},
                                        {"name": "隐藏调试", "visible": False},
                                    ],
                                },
                            }
                        ],
                    ],
                    [
                        "variables",
                        {"ui_theme": "sakura_pastel"},
                    ],
                ],
            },
        },
    }


def test_png_card_import_extracts_regex_scripts_mvu_and_sandbox_roundtrip():
    _, headers = _create_user_headers()
    card_dict = _build_advanced_st_card()
    png_bytes = embed_chara_into_png(_make_minimal_png_bytes(), card_dict)

    with TestClient(app) as client:
        # 1. 上传 PNG 角色卡：世界书 + 正则 + 酒馆助手脚本 + MVU InitVar 一次全部提取入库
        imp = client.post(
            "/api/characters/import-card",
            headers=headers,
            files={"file": ("dania.png", io.BytesIO(png_bytes), "image/png")},
        )
        assert imp.status_code == 200, imp.text
        data = imp.json()
        char_id = data["character"]["id"]
        assert data["importedWorldbookEntries"] == 2
        assert data["importedRegexCount"] == 2
        assert data["importedScriptCount"] == 1
        assert data["hasMvu"] is True
        assert data["hasFrontendStatusBar"] is True
        assert [b["name"] for b in data["scriptButtons"]] == ["状态栏"]

        # 2. 验证卡内正则已自动进入用户「正则工坊」并标记 source=card / isHtmlStatusWidget=True
        rx_res = client.get(f"/api/regex-scripts?characterId={char_id}", headers=headers)
        assert rx_res.status_code == 200, rx_res.text
        rx_list = rx_res.json()["scripts"]
        char_rx = [r for r in rx_list if r["scope"] == "character" and r["characterId"] == char_id]
        assert len(char_rx) == 2
        html_rule = next(r for r in char_rx if r["scriptName"] == "达妮娅状态栏渲染")
        assert html_rule["source"] == "card"
        assert html_rule["isHtmlStatusWidget"] is True

        # 幂等再同步一次不应产生重复规则
        sync_again = client.post(f"/api/characters/{char_id}/sync-card-regex", headers=headers)
        assert sync_again.status_code == 200
        assert sync_again.json()["addedCount"] == 0

        # 3. 验证角色卡扩展总览接口
        bundle_res = client.get(f"/api/characters/{char_id}/bundle", headers=headers)
        assert bundle_res.status_code == 200, bundle_res.text
        bundle = bundle_res.json()
        assert bundle["summary"]["regexCount"] == 2
        assert bundle["summary"]["syncedRegexCount"] == 2
        assert bundle["summary"]["scriptCount"] == 1
        assert bundle["summary"]["hasDepthPrompt"] is True
        assert bundle["mvuInitData"]["场景读数"]["地点"] == "星炬学院医务室"
        assert bundle["mvuInitData"]["好感度"] == [65, "范围 0 到 100"]

        # 4. 进入会话 -> 自动从 [InitVar] 初始化 MVU stat_data
        chat_res = client.get(
            f"/api/chats/by-character/{char_id}",
            headers=headers,
        )
        assert chat_res.status_code == 200, chat_res.text
        chat_id = chat_res.json()["chat"]["id"]

        st_res = client.get(f"/api/chats/{chat_id}/card-status", headers=headers)
        assert st_res.status_code == 200, st_res.text
        st_payload = st_res.json()
        assert st_payload["hasCardHud"] is True
        assert st_payload["statData"]["心里话"] == "他是不是又看出来我在逞强了。"
        assert st_payload["statData"]["场景读数"]["日期"] == "2026-06-04"
        assert st_payload["statData"]["今日着装"]["上衣"] == "学院制式白衬衫"

        # 5. 模拟一轮本地订阅回写：同时包含 <UpdateVariable>(JSONPatch + _.add) 与卡内 HTML 状态栏正则标签
        prep = client.post(
            f"/api/chats/{chat_id}/messages/prepare",
            headers=headers,
            json={"content": "陪你去花园透透气吧。"},
        )
        assert prep.status_code == 200, prep.text
        assistant_msg_id = prep.json()["assistantMessage"]["id"]

        raw_ai_reply = (
            "达妮娅轻轻捏住衣角，唇角浮现出一点松弛的笑意。\n\n"
            "<card_status>阳光正好，微风拂过院子里的橘子树。</card_status>\n"
            "<UpdateVariable>\n"
            "<Analysis>玩家主动邀请外出散步，达妮娅情绪回暖并转移到天台花园。</Analysis>\n"
            "<JSONPatch>\n"
            "[\n"
            '  {"op": "replace", "path": "/心里话", "value": "其实被他牵着手走出来，感觉没那么冷了。"},\n'
            '  {"op": "replace", "path": "/场景读数/地点", "value": "星炬学院天台花园"}\n'
            "]\n"
            "</JSONPatch>\n"
            "_.add('好感度', 7); // 温柔陪伴 +7\n"
            "</UpdateVariable>"
        )
        commit_res = client.post(
            f"/api/chats/{chat_id}/messages/{assistant_msg_id}/commit-local",
            headers=headers,
            json={"rawContent": raw_ai_reply, "branchIndex": 0, "status": "done"},
        )
        assert commit_res.status_code == 200, commit_res.text
        commit_data = commit_res.json()
        # 正文彻底隐藏协议 XML 与原始状态标签
        assert "<UpdateVariable>" not in commit_data["content"]
        assert "<JSONPatch>" not in commit_data["content"]
        assert "<card_status>" not in commit_data["content"]
        assert "达妮娅轻轻捏住衣角" in commit_data["content"]
        # 成功捕获了卡内 HTML 前端状态栏片段与 3 条 MVU 变动
        assert len(commit_data["cardHtmlWidgets"]) == 1
        assert "dania-status-card" in commit_data["cardHtmlWidgets"][0]["html"]
        assert len(commit_data["mvuDiff"]) == 3

        # 6. 验证持久化状态与 MVU [value, description] 元组保留
        st_after = client.get(f"/api/chats/{chat_id}/card-status", headers=headers).json()
        assert st_after["statData"]["心里话"] == "其实被他牵着手走出来，感觉没那么冷了。"
        assert st_after["statData"]["场景读数"]["地点"] == "星炬学院天台花园"
        assert st_after["statData"]["好感度"] == [72, "范围 0 到 100"]
        assert st_after["hasHtmlWidget"] is True
        assert "情绪回暖" in st_after["lastAnalysis"]

        # 7. 验证角色卡前端沙盒 host.html（widget 与 script 双模式）+ JS 语法检查 + 双向变量写回 + 越权拦截
        sandbox_base = st_after["sandboxBaseUrl"]
        widget_html_res = client.get(f"{sandbox_base}&mode=widget&theme=light")
        assert widget_html_res.status_code == 200
        assert widget_html_res.headers.get("X-Frame-Options") == "SAMEORIGIN"
        assert "dania-status-card" in widget_html_res.text
        assert "TavernHelper" in widget_html_res.text

        script_html_res = client.get(
            f"{sandbox_base}&mode=script&scriptId=dania_hud_script&button=%E7%8A%B6%E6%80%81%E6%A0%8F"
        )
        assert script_html_res.status_code == 200
        assert "dania_hud_script" in script_html_res.text

        # 若本机装有 node，对沙盒注入的完整桥接脚本做严格语法校验
        node_bin = shutil.which("node")
        if node_bin:
            scripts_in_html = re.findall(r"<script>([\s\S]*?)</script>", script_html_res.text)
            assert scripts_in_html
            for idx, js_src in enumerate(scripts_in_html):
                with tempfile.NamedTemporaryFile("w", suffix=f"_{idx}.js", delete=False, encoding="utf-8") as tf:
                    tf.write(js_src)
                    tmp_path = Path(tf.name)
                try:
                    proc = subprocess.run([node_bin, "--check", str(tmp_path)], capture_output=True, text=True)
                    assert proc.returncode == 0, f"Sandbox JS syntax error: {proc.stderr}"
                finally:
                    tmp_path.unlink(missing_ok=True)

        # 提取 stoken 验证沙盒双向写回与跨会话令牌拦截
        stoken_match = re.search(r"stoken=([^&]+)", sandbox_base)
        assert stoken_match is not None
        stoken = stoken_match.group(1)

        var_put = client.put(
            f"/api/chats/{chat_id}/card-sandbox/variables?stoken={stoken}",
            json={"statData": {"怀孕状态": "未怀孕（刚做完检查）"}, "merge": True},
        )
        assert var_put.status_code == 200, var_put.text
        assert var_put.json()["statData"]["怀孕状态"] == "未怀孕（刚做完检查）"

        # 错误会话 ID 必须被 403 拦截
        wrong_put = client.put(
            f"/api/chats/chat_other_999/card-sandbox/variables?stoken={stoken}",
            json={"statData": {"x": 1}},
        )
        assert wrong_put.status_code == 403

        # 8. 手动重置为 [InitVar] 初始值
        reset_res = client.put(
            f"/api/chats/{chat_id}/card-status",
            headers=headers,
            json={"resetToInit": True},
        )
        assert reset_res.status_code == 200
        assert reset_res.json()["statData"]["心里话"] == "他是不是又看出来我在逞强了。"
        assert reset_res.json()["statData"]["好感度"] == [65, "范围 0 到 100"]

        # 9. 在正则工坊中禁用卡内 HTML 状态栏正则 -> 不得再静默回退执行原卡旧副本
        disabled_rules = [
            {**r, "disabled": True} if r["scriptName"] == "达妮娅状态栏渲染" else r
            for r in rx_list
        ]
        put_rx = client.put("/api/regex-scripts", headers=headers, json={"scripts": disabled_rules})
        assert put_rx.status_code == 200

        prep2 = client.post(
            f"/api/chats/{chat_id}/messages/prepare",
            headers=headers,
            json={"content": "继续聊聊吧。"},
        )
        msg2_id = prep2.json()["assistantMessage"]["id"]
        commit2 = client.post(
            f"/api/chats/{chat_id}/messages/{msg2_id}/commit-local",
            headers=headers,
            json={
                "rawContent": "风轻轻吹着。<card_status>禁用后不应再被捕获</card_status>",
                "branchIndex": 0,
                "status": "done",
            },
        )
        assert commit2.status_code == 200
        assert commit2.json()["cardHtmlWidgets"] == []


def test_mvu_streaming_hiding_kv_cache_prefix_protection_and_rich_status_panel():
    # 1. 流式隐藏未闭合 <UpdateVariable> / <JSONPatch> / <状态栏>
    partial = "她抬头望向你。<UpdateVariable><Analysis>正在推演好感变动"
    assert strip_partial_blocks_for_display(partial) == "她抬头望向你。"
    partial_panel = "夜雨落下。<状态栏>\n地点: 古书店"
    assert strip_partial_blocks_for_display(partial_panel) == "夜雨落下。"

    # 2. 非 MVU 卡片输出的多段式 <状态栏> 也能自动解析成结构化状态对象
    raw_panel_reply = (
        "她端来一杯热可可。\n"
        "<状态栏>\n"
        "心里话: 今晚别走太早。\n"
        "场景读数:\n"
        "  时间: 21:40\n"
        "  地点: 旧书店二楼\n"
        "</状态栏>"
    )
    cleaned, next_stat, diff, _ = extract_and_apply_mvu_updates(raw_panel_reply, {})
    assert cleaned == "她端来一杯热可可。"
    assert next_stat["心里话"] == "今晚别走太早。"
    assert next_stat["场景读数"]["地点"] == "旧书店二楼"
    assert len(diff) >= 2

    # 3. 兼容对象字典格式的 tavern_helper
    dict_card = json.dumps(
        {
            "spec": "chara_card_v2",
            "data": {
                "name": "测试角色",
                "extensions": {
                    "tavern_helper": {
                        "scripts": [
                            {
                                "id": "s1",
                                "name": "状态面板",
                                "content": "console.log('ok');",
                                "button": {"enabled": True, "buttons": [{"name": "状态栏"}]},
                            }
                        ],
                        "variables": {"stat_data": {"体力": 88}},
                    }
                },
            },
        },
        ensure_ascii=False,
    )
    bundle = extract_card_bundle(dict_card)
    assert bundle["summary"]["scriptCount"] == 1
    assert bundle["mvuInitData"]["体力"] == 88

    # 4. KV-Cache 静态前缀保护：MVU stat_data 与 depth_prompt 绝不得污染 messages[0] 静态前缀
    card_json = json.dumps(_build_advanced_st_card(), ensure_ascii=False)
    mvu_v1 = json.dumps({"enabled": True, "stat_data": {"心里话": "第一轮想法", "好感度": 65}}, ensure_ascii=False)
    mvu_v2 = json.dumps({"enabled": True, "stat_data": {"心里话": "第二轮更新后的想法", "好感度": 82}}, ensure_ascii=False)
    history = [
        {"role": "assistant", "content": "欢迎来到医务室。"},
        {"role": "user", "content": "感觉好些了吗？"},
    ]
    msgs_v1 = build_tavern_messages(
        char_name="达妮娅",
        char_title="星炬学院学生",
        system_persona="星炬学院虚质科学部在读学生。",
        user_name="旅人",
        user_persona="温和可靠的朋友",
        enable_status_bar=True,
        initial_location="医务室",
        current_affinity=65,
        candidate_lore_entries=[],
        history=history,
        raw_card_json=card_json,
        mvu_state_json=mvu_v1,
    )
    msgs_v2 = build_tavern_messages(
        char_name="达妮娅",
        char_title="星炬学院学生",
        system_persona="星炬学院虚质科学部在读学生。",
        user_name="旅人",
        user_persona="温和可靠的朋友",
        enable_status_bar=True,
        initial_location="医务室",
        current_affinity=65,
        candidate_lore_entries=[],
        history=history,
        raw_card_json=card_json,
        mvu_state_json=mvu_v2,
    )
    assert msgs_v1[0]["role"] == "system"
    # 核心断言：messages[0] 静态前缀字节级完全一致，KV-Cache 100% 命中！
    assert msgs_v1[0]["content"] == msgs_v2[0]["content"]
    assert "第二轮更新后的想法" not in msgs_v2[0]["content"]
    # 动态区已正确注入最新 stat_data 与展开了变量宏的 depth_prompt，且未注入冲突的默认 <status> 协议
    dynamic_blob = "\n".join(m["content"] for m in msgs_v2[1:])
    assert "第二轮更新后的想法" in dynamic_blob
    assert "【角色内心锚点】当前心里话：第二轮更新后的想法" in dynamic_blob
    assert "<status>{" not in msgs_v2[0]["content"]

    # 5. 验证嵌套 YAML 列表与键值解析容错
    parsed_yaml = parse_json_or_yaml_object(
        "属性:\n  体力: 90\n  状态: 良好\n背包:\n  - 橘子蛋糕\n  - 黑色小熊玩偶\n"
    )
    assert parsed_yaml is not None
    assert parsed_yaml["属性"]["体力"] == 90
    assert parsed_yaml["背包"] == ["橘子蛋糕", "黑色小熊玩偶"]
