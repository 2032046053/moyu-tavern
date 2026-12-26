"""Ny八股去除器原生语义与多候选同义词随机抽选回归测试。"""

import json
import os
from pathlib import Path
import tempfile
import uuid

if "DATABASE_URL" not in os.environ:
    _tmp_dir = tempfile.mkdtemp(prefix="moyu_tavern_ny_bagu_engine_")
    os.environ["DATABASE_URL"] = f"sqlite:///{Path(_tmp_dir) / 'test.db'}"
    os.environ["UPLOAD_DIR"] = str(Path(_tmp_dir) / "uploads")
    os.environ["JWT_SECRET"] = "moyu-ny-bagu-engine-secret-2026"

from app.core.database import Base, SessionLocal, engine, run_lightweight_migrations  # noqa: E402
from app.core.security import hash_password  # noqa: E402
from app.engine.macro_and_status import apply_regex_scripts  # noqa: E402
from app.engine.ny_bagu_engine import (  # noqa: E402
    apply_ny_bagu_cleaner,
    extract_ny_bagu_configs,
)
from app.engine.plugin_engine import (  # noqa: E402
    apply_user_plugins_to_turn,
    collect_user_plugin_postprocessors,
)
from app.models.entities import User, UserPlugin  # noqa: E402


def _create_user_with_ny_plugin(*, mode: str = "silent", enabled: bool = True) -> str:
    Base.metadata.create_all(bind=engine)
    run_lightweight_migrations()
    suffix = uuid.uuid4().hex[:8]
    with SessionLocal() as db:
        u = User(
            email=f"nybagu_{suffix}@test.local",
            password_hash=hash_password("Pass123456!"),
            nickname=f"八股测试_{suffix}",
            is_admin=False,
            is_active=True,
            wallet_balance=10.0,
        )
        db.add(u)
        db.flush()
        settings = {
            "ny_bagu_remover": {
                "enabled": enabled,
                "mode": mode,
                "protectDetails": True,
                "protectDoubleCorner": True,
                "protectDialogue": True,
                "protectXml": True,
                "customXmlTags": "thinking, think, status, summary",
                "nsfwStyle": "anatomical",
                "syntaxRules": {
                    "negativeParallelism": {"enabled": True},
                    "densityQuota": {"enabled": True, "maxPerMessage": 2, "words": "微微,轻轻"},
                    "telegraphicMerge": {"enabled": True, "maxChars": 8, "minConsecutive": 2},
                    "echoFinaleTrim": {"enabled": True},
                },
                "regexRules": [
                    {
                        "id": "nsfw_vagina_metaphor",
                        "category": "nsfw",
                        "name": "女性器官代称（蜜穴/幽谷）",
                        "pattern": "(双腿间的|腿间的)?(?:蜜穴|幽谷)",
                        "flags": "g",
                        "replacement": "$1阴道 / 穴口 / 甬道 / 肉壁",
                        "enabled": True,
                        "applyToDialogue": False,
                    },
                    {
                        "id": "nsfw_fluid_metaphor",
                        "category": "nsfw",
                        "name": "体液代称（琼浆/蜜露）",
                        "pattern": "(透明的)?(?:琼浆|蜜露)",
                        "flags": "g",
                        "replacement": "$1爱液 / 水液 / 津液 / 湿意",
                        "enabled": True,
                        "applyToDialogue": False,
                    },
                    {
                        "id": "phys_pupil_quake",
                        "category": "physiological",
                        "name": "眼神地震",
                        "pattern": "瞳孔地震",
                        "flags": "g",
                        "replacement": "神色微怔 / 目光微动 / 怔了怔 / 眼神微敛",
                        "enabled": True,
                        "applyToDialogue": False,
                    },
                ],
            }
        }
        # 故意同时写入旧版 Build 165 残留的 st_ext_rx_* 桥接规则，验证不会把整串 ` / ` 塞进正文且不重复执行
        stale_hooks = {
            "regexRules": [
                {
                    "id": "st_ext_rx_1",
                    "scriptName": "女性器官代称（蜜穴/幽谷）",
                    "findRegex": "/(双腿间的|腿间的)?(?:蜜穴|幽谷)/g",
                    "replaceString": "$1阴道 / 穴口 / 甬道 / 肉壁",
                    "placement": [2],
                    "disabled": False,
                }
            ]
        }
        plg = UserPlugin(
            id=f"plg_ny_{suffix}",
            user_id=u.id,
            slug=f"ny-bagu-{suffix}",
            name="Ny八股去除器",
            version="1.0.5",
            is_enabled=True,
            settings_json=json.dumps(settings, ensure_ascii=False),
            hooks_json=json.dumps(stale_hooks, ensure_ascii=False),
        )
        db.add(plg)
        db.commit()
        return u.id


def test_ny_bagu_candidate_pool_picks_single_word_without_dumping_slashes():
    cfg = {
        "enabled": True,
        "mode": "silent",
        "autoRewrite": True,
        "protectDetails": True,
        "protectDoubleCorner": True,
        "protectDialogue": True,
        "protectXml": True,
        "customXmlTags": "thinking, status",
        "regexRules": [
            {
                "id": "nsfw_vagina_metaphor",
                "category": "nsfw",
                "pattern": "(双腿间的)?(?:蜜穴|幽谷)",
                "flags": "g",
                "replacement": "$1阴道 / 穴口 / 甬道 / 肉壁",
                "applyToDialogue": False,
            },
            {
                "id": "nsfw_fluid_metaphor",
                "category": "nsfw",
                "pattern": "(透明的)?(?:琼浆|蜜露)",
                "flags": "g",
                "replacement": "$1爱液 / 水液 / 津液 / 湿意",
                "applyToDialogue": False,
            },
        ],
    }

    sample = "她的双腿间的蜜穴变得湿热无比，一股股透明的蜜露顺着腿根滑落。"
    cleaned = apply_ny_bagu_cleaner(sample, cfg, streaming=False, seed_key="msg_001")

    assert "/" not in cleaned, f"候选池不应原样拼入正文: {cleaned}"
    assert "蜜穴" not in cleaned
    assert "蜜露" not in cleaned
    assert any(f"双腿间的{w}" in cleaned for w in ("阴道", "穴口", "甬道", "肉壁")), cleaned
    assert any(f"透明的{w}" in cleaned for w in ("爱液", "水液", "津液", "湿意")), cleaned

    # 流式多帧重复调用（相同 seed_key）必须输出 100% 一致，绝不闪烁跳词
    stream_frame_1 = apply_ny_bagu_cleaner(sample, cfg, streaming=True, seed_key="msg_001")
    stream_frame_2 = apply_ny_bagu_cleaner(sample, cfg, streaming=True, seed_key="msg_001")
    assert stream_frame_1 == stream_frame_2 == cleaned


def test_ny_bagu_shuffle_bag_no_consecutive_repeats_and_protection_zones():
    cfg = {
        "enabled": True,
        "mode": "silent",
        "autoRewrite": True,
        "protectDetails": True,
        "protectDoubleCorner": True,
        "protectDialogue": True,
        "protectXml": True,
        "customXmlTags": "thinking, status",
        "regexRules": [
            {
                "id": "phys_pupil_quake",
                "category": "physiological",
                "pattern": "瞳孔地震",
                "flags": "g",
                "replacement": "神色微怔 / 目光微动 / 怔了怔 / 眼神微敛",
                "applyToDialogue": False,
            },
            {
                "id": "delete_filler",
                "category": "custom",
                "pattern": "鬼使神差地",
                "flags": "g",
                "replacement": "[删除]",
                "applyToDialogue": False,
            },
            {
                "id": "keep_first_rule",
                "category": "custom",
                "pattern": "微微一笑",
                "flags": "g",
                "replacement": "轻笑了一声 / 唇角微扬",
                "applyToDialogue": False,
                "keepFirst": True,
            },
        ],
    }

    text = (
        "<details><summary>思考</summary>瞳孔地震</details>\n"
        "<thinking>瞳孔地震</thinking>\n"
        "『瞳孔地震』\n"
        "她惊呼道：「我简直瞳孔地震！」\n"
        "第一次瞳孔地震，第二次瞳孔地震，第三次瞳孔地震，第四次瞳孔地震。\n"
        "她鬼使神差地伸出手，先是微微一笑，接着又微微一笑。"
    )
    out = apply_ny_bagu_cleaner(text, cfg, streaming=False, seed_key="msg_bag_42")

    # 保护区（details / thinking / 『』 / 对话引号）一律不被误改
    assert "<details><summary>思考</summary>瞳孔地震</details>" in out
    assert "<thinking>瞳孔地震</thinking>" in out
    assert "『瞳孔地震』" in out
    assert "「我简直瞳孔地震！」" in out

    # 正文 4 次命中应抽取全部 4 个不同候选词且不含 `/`
    body_line = [ln for ln in out.splitlines() if ln.startswith("第一次")][0]
    assert "/" not in body_line
    for cand in ("神色微怔", "目光微动", "怔了怔", "眼神微敛"):
        assert cand in body_line, f"洗牌袋 4 次抽取应覆盖全部 4 个候选词: {body_line}"

    # [删除] 哨兵应彻底删掉八股词且不留下字面 "[删除]"
    assert "鬼使神差地" not in out
    assert "[删除]" not in out

    # keepFirst 应保留首次「微微一笑」，仅替换第二次
    assert "先是微微一笑，接着又" in out
    assert out.count("微微一笑") == 1


def test_ny_bagu_syntax_rules_and_streaming_safety():
    cfg = {
        "enabled": True,
        "mode": "silent",
        "autoRewrite": True,
        "protectDetails": True,
        "protectDoubleCorner": True,
        "protectDialogue": True,
        "protectXml": True,
        "customXmlTags": "thinking, status",
        "syntaxRules": {
            "negativeParallelism": {"enabled": True},
            "densityQuota": {"enabled": True, "maxPerMessage": 2, "words": "微微"},
            "telegraphicMerge": {"enabled": True, "maxChars": 8, "minConsecutive": 2},
            "echoFinaleTrim": {"enabled": True},
        },
        "regexRules": [],
    }
    text = (
        "那不是愤怒，而是执念。\n"
        "她微微抬头，微微皱眉，又微微叹气。\n"
        "七步。\n"
        "五步。\n"
        "三步。\n"
        "门缓缓合上。一切才刚刚开始。"
    )

    # 流式阶段不应提前裁切句末或合并断行
    mid = apply_ny_bagu_cleaner(text, cfg, streaming=True, seed_key="s1")
    assert "那是执念。" in mid
    assert "一切才刚刚开始" in mid

    # 最终完成阶段：4 项句式去味全部精准生效
    done = apply_ny_bagu_cleaner(text, cfg, streaming=False, seed_key="s1")
    assert "那是执念。" in done
    assert done.count("微微") == 2
    assert "七步，五步，三步。" in done
    assert "一切才刚刚开始" not in done


def test_legacy_bridged_st_ext_rx_in_apply_regex_scripts_never_dumps_pool_and_preserves_normal_regex():
    # 模拟旧版 Build 165 已落库的 st_ext_rx_* 规则（无 candidatePool 标记），验证升级后立即可修复
    legacy_scripts = [
        {
            "id": "st_ext_rx_1",
            "scriptName": "女性器官代称",
            "findRegex": "/(双腿间的)蜜穴/g",
            "replaceString": "$1阴道 / 穴口 / 甬道 / 肉壁",
            "placement": [2],
            "disabled": False,
        },
        {
            # 普通非扩展预设状态卡正则含 " / "，不应被误当同义词池拆开
            "id": "preset_status_bar",
            "scriptName": "状态格式",
            "findRegex": "/\\[META\\]/g",
            "replaceString": "时间 / 地点",
            "placement": [2],
            "disabled": False,
        },
    ]
    raw = "「双腿间的蜜穴」不要动；旁白里的双腿间的蜜穴变热了。[META]"
    out = apply_regex_scripts(raw, legacy_scripts, placement=2, seed_key="legacy_msg_1")
    assert "「双腿间的蜜穴」" in out  # 保护对话不被误改
    assert "阴道 / 穴口" not in out
    assert any(f"旁白里的双腿间的{w}变热了" in out for w in ("阴道", "穴口", "甬道", "肉壁")), out
    assert "时间 / 地点" in out


def test_plugin_pipeline_uses_native_ny_bagu_and_respects_review_mode():
    # 1) silent 模式：原生引擎自动接管，不重复跑旧版 st_ext_rx_*，且 UI 分类标题不污染 system prompt
    uid_silent = _create_user_with_ny_plugin(mode="silent", enabled=True)
    with SessionLocal() as db:
        msgs, samp, applied = apply_user_plugins_to_turn(
            db,
            uid_silent,
            [
                {"role": "system", "content": "你是剧场导演。"},
                {"role": "assistant", "content": "双腿间的蜜穴湿了，透明的蜜露落下。那不是错觉，而是本能。"},
                {"role": "user", "content": "继续。"},
            ],
            {"temperature": 0.8},
            char_name="奏",
            user_name="兽兽",
            chat_id="chat_ny_silent",
        )
        local_rx, local_ny = collect_user_plugin_postprocessors(db, uid_silent)

    assert len(applied) == 1
    assert samp.get("ny_bagu_configs") and len(samp["ny_bagu_configs"]) == 1
    assert not any(str(r.get("id") or "").startswith("st_ext_rx_") for r in samp.get("regex_scripts") or ())
    assert len(local_ny) == 1
    assert not any(str(r.get("id") or "").startswith("st_ext_rx_") for r in local_rx)

    cleaned_hist = msgs[1]["content"]
    assert "/" not in cleaned_hist
    assert "蜜穴" not in cleaned_hist
    assert "蜜露" not in cleaned_hist
    assert "那是本能。" in cleaned_hist
    # UI 分类名「女性器官代称（蜜穴/幽谷）」不应被当成避雷词注入 system prompt
    assert not any("女性器官代称" in m["content"] for m in msgs if m["role"] == "system")

    # 2) review 模式（「只标出来，我自己点」）：绝不静默改写正文，也不回退执行旧版 st_ext_rx_*
    uid_review = _create_user_with_ny_plugin(mode="review", enabled=True)
    with SessionLocal() as db:
        msgs_r, samp_r, _ = apply_user_plugins_to_turn(
            db,
            uid_review,
            [
                {"role": "system", "content": "你是剧场导演。"},
                {"role": "assistant", "content": "双腿间的蜜穴与透明的蜜露。"},
                {"role": "user", "content": "继续。"},
            ],
            {"temperature": 0.8},
            char_name="奏",
            user_name="兽兽",
            chat_id="chat_ny_review",
        )
    assert not samp_r.get("ny_bagu_configs")
    assert not any(str(r.get("id") or "").startswith("st_ext_rx_") for r in samp_r.get("regex_scripts") or ())
    assert msgs_r[1]["content"] == "双腿间的蜜穴与透明的蜜露。"
    assert extract_ny_bagu_configs({"regexRules": [{"pattern": "a", "replacement": "b / c"}], "mode": "review"})[0]["autoRewrite"] is False
