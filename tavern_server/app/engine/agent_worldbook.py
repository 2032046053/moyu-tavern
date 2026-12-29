"""墨屿酒馆 · P2 原生 AI 语义世界书（Agent 世界书）引擎。

与第三方 SillyTavern 插件必须物理禁用用户绿灯条目、再往世界书塞隐藏配置条目的做法完全不同，
墨屿原生实现零侵入语义接管：
1. 不修改任何绿灯条目的 enabled 状态，也不向世界书写入隐藏垃圾条目；
2. 仅管辖启用中的绿灯（selective/keyword）条目，蓝灯常驻与已禁用条目不受影响；
3. 每个绿灯条目原生携带可选元数据 `skillSummary`（简介）与 `triggerWhen`（触发时机/昵称/代称），
   支持一键 AI Skill 化（自动跳过已有/手动编辑条目）与单条手动维护；
4. 运行时三档模式：
   - `off`：原生关键词触发；
   - `observe`：仍走原生关键词触发，但同步记录 Agent 语义推荐对照（用于试水评估）；
   - `takeover`：由轻量决策模型阅读「候选目录 + Skill 元数据 + 最近对话」按 Token 预算精选本轮绿灯，
     决策失败或超时自动无感降级回原生关键词触发，永不阻塞聊天。
"""

from __future__ import annotations

import asyncio
import copy
from datetime import datetime, timezone
import json
import logging
import re
from typing import Any, Dict, List, Optional, Sequence, Set, Tuple

from sqlalchemy.orm import Session

from .memory_vault import (
    clean_story_text_for_extraction,
    extract_json_object_from_llm,
)
from .model_context import estimate_text_tokens
from ..models.entities import ChatSession, User
from ..services.memory_service import resolve_aux_llm_target, run_aux_llm_completion

logger = logging.getLogger(__name__)

AGENT_WORLDBOOK_MODES = ("off", "observe", "takeover")


def _clamp_int(val: Any, default: int, lo: int, hi: int) -> int:
    try:
        return max(lo, min(hi, int(val)))
    except (TypeError, ValueError):
        return default


def default_agent_worldbook_config() -> Dict[str, Any]:
    return {
        "mode": "off",  # off | observe | takeover
        "scopeMode": "character",  # character | manual
        "selectedWorldbookIds": [],
        "recentLayers": 4,
        "maxCandidates": 60,
        "minTokenBudget": 400,
        "maxTokenBudget": 4000,
        "skillizeConcurrency": 3,
        "lastDecision": {},
    }


def normalize_agent_worldbook_config(raw: Any) -> Dict[str, Any]:
    base = default_agent_worldbook_config()
    data: Dict[str, Any] = {}
    if isinstance(raw, dict):
        data = raw
    elif isinstance(raw, str) and raw.strip():
        try:
            parsed = json.loads(raw)
            if isinstance(parsed, dict):
                data = parsed
        except Exception:
            data = {}
    if not data:
        return base
    mode = str(data.get("mode") or "off").strip().lower()
    base["mode"] = mode if mode in AGENT_WORLDBOOK_MODES else "off"
    scope = str(data.get("scopeMode") or "character").strip().lower()
    base["scopeMode"] = scope if scope in ("character", "manual") else "character"
    sel_wbs = data.get("selectedWorldbookIds")
    if isinstance(sel_wbs, list):
        base["selectedWorldbookIds"] = list(
            dict.fromkeys(str(x).strip()[:64] for x in sel_wbs if str(x).strip())
        )[:50]
    base["recentLayers"] = _clamp_int(data.get("recentLayers"), 4, 1, 16)
    base["maxCandidates"] = _clamp_int(data.get("maxCandidates"), 60, 10, 150)
    base["minTokenBudget"] = _clamp_int(data.get("minTokenBudget"), 400, 0, 16000)
    base["maxTokenBudget"] = _clamp_int(data.get("maxTokenBudget"), 4000, 300, 32000)
    if base["maxTokenBudget"] < base["minTokenBudget"]:
        base["maxTokenBudget"] = base["minTokenBudget"]
    base["skillizeConcurrency"] = _clamp_int(data.get("skillizeConcurrency"), 3, 1, 5)
    if isinstance(data.get("lastDecision"), dict):
        base["lastDecision"] = copy.deepcopy(data["lastDecision"])
    return base


def build_entry_composite_key(entry: Dict[str, Any]) -> str:
    book_id = str(entry.get("bookId") or "embedded").strip() or "embedded"
    entry_id = str(entry.get("id") or entry.get("title") or "").strip()
    return f"{book_id}::{entry_id}"


def is_green_light_entry(entry: Dict[str, Any]) -> bool:
    """严格判定是否属于 Agent 管辖的绿灯条目（已启用、非禁用、非蓝灯常驻）。"""
    if not isinstance(entry, dict):
        return False
    if entry.get("enabled") is False or entry.get("disable") is True:
        return False
    if not str(entry.get("content") or "").strip():
        return False
    book_mode = str(entry.get("bookLoadMode") or "hybrid").strip().lower()
    if book_mode == "constant":
        return False
    if book_mode == "selective":
        return True
    return not bool(entry.get("isConstant") or entry.get("constant"))


def filter_agent_candidates(
    all_entries: Sequence[Dict[str, Any]],
    cfg: Dict[str, Any],
) -> List[Dict[str, Any]]:
    """按作用范围筛选可被 Agent 管理的绿灯条目列表。"""
    scope_mode = cfg.get("scopeMode", "character")
    selected_books = set(cfg.get("selectedWorldbookIds") or [])
    result: List[Dict[str, Any]] = []
    for entry in all_entries:
        if not is_green_light_entry(entry):
            continue
        if scope_mode == "manual" and selected_books:
            book_id = str(entry.get("bookId") or "").strip()
            if book_id not in selected_books:
                continue
        result.append(entry)
    return result


def build_offline_skill_metadata(entry: Dict[str, Any]) -> Dict[str, str]:
    """无可用 AI 接口时的确定性本地 Skill 元数据抽取（兜底可用）。"""
    title = str(entry.get("title") or "未命名设定").strip()
    keywords = str(entry.get("keywords") or "").strip()
    content = clean_story_text_for_extraction(str(entry.get("content") or ""))
    first_line = next((ln.strip() for ln in content.splitlines() if ln.strip()), content)
    summary = f"{title}：{first_line[:68]}".strip("：")[:90]
    kw_list = [k.strip() for k in keywords.replace("，", ",").split(",") if k.strip()][:6]
    if kw_list:
        trigger = f"当对话提及「{' / '.join(kw_list)}」及其昵称、简称、代称或相关背景事件时激活"
    else:
        trigger = f"当对话涉及「{title}」相关的剧情、人物或设定概念时激活"
    return {
        "skillSummary": summary[:120],
        "triggerWhen": trigger[:180],
        "skillSource": "ai",
    }


def _build_skillize_prompt(entry: Dict[str, Any]) -> List[Dict[str, str]]:
    title = str(entry.get("title") or "未命名设定").strip()
    keywords = str(entry.get("keywords") or "").strip()
    content = str(entry.get("content") or "").strip()[:1800]
    sys_msg = (
        "你是角色扮演世界书「Skill 元数据提炼器」。请根据给定世界书条目，提炼极简的语义路由卡片，"
        "帮助后续轻量 Agent 仅看元数据即可判断何时该激活该设定（包括昵称、外号、缩写、代称或隐喻场景）。\n"
        '仅输出合法 JSON：{"skillSummary": "30~70字核心内容简介", "triggerWhen": "40~100字触发时机，列出别名/昵称/暗指语境"}'
    )
    user_msg = f"条目标题：{title}\n原始关键词：{keywords}\n条目正文：\n{content}"
    return [{"role": "system", "content": sys_msg}, {"role": "user", "content": user_msg}]


async def skillize_entries_batch(
    db: Session,
    user: User,
    entries: List[Dict[str, Any]],
    *,
    concurrency: int = 3,
    force_overwrite: bool = False,
) -> Tuple[Dict[str, Dict[str, str]], Dict[str, int]]:
    """对一批绿灯条目执行 Skill 化，返回 ({compositeKey: {skillSummary, triggerWhen, skillSource}}, stats)。
    默认跳过已有 skillSummary 的条目（严格保护用户手动编辑过的 Skill 元数据）。
    """
    stats = {"updated": 0, "skipped": 0, "failed": 0, "usedLlm": 0}
    results: Dict[str, Dict[str, str]] = {}
    targets: List[Dict[str, Any]] = []
    for e in entries:
        if not is_green_light_entry(e):
            stats["skipped"] += 1
            continue
        existing_summary = str(e.get("skillSummary") or "").strip()
        if existing_summary and not force_overwrite:
            stats["skipped"] += 1
            continue
        targets.append(e)

    if not targets:
        return results, stats

    user_snap, model_snap, _label = resolve_aux_llm_target(db, user, purpose="extract")
    sem = asyncio.Semaphore(max(1, min(5, int(concurrency))))

    async def _worker(entry: Dict[str, Any]) -> None:
        key = build_entry_composite_key(entry)
        async with sem:
            if user_snap is not None:
                try:
                    raw, _ = await run_aux_llm_completion(
                        user_id=user.id,
                        user_snapshot=user_snap,
                        model_snapshot=model_snap,
                        messages=_build_skillize_prompt(entry),
                        temperature=0.2,
                        max_tokens=320,
                        timeout_sec=40.0,
                    )
                    parsed = extract_json_object_from_llm(raw)
                    if isinstance(parsed, dict):
                        s_sum = str(parsed.get("skillSummary") or "").strip()[:140]
                        t_when = str(parsed.get("triggerWhen") or "").strip()[:220]
                        if s_sum:
                            results[key] = {
                                "skillSummary": s_sum,
                                "triggerWhen": t_when or f"涉及「{entry.get('title') or ''}」相关语境时激活",
                                "skillSource": "ai",
                            }
                            stats["updated"] += 1
                            stats["usedLlm"] += 1
                            return
                except Exception as exc:
                    logger.warning("Skill 化条目失败，自动退回本地摘要(%s)：%s", key, exc)
            # 无可用模型或单条超时时用本地元数据兜底，避免用户一键卡死
            results[key] = build_offline_skill_metadata(entry)
            stats["updated"] += 1

    await asyncio.gather(*(_worker(e) for e in targets))
    return results, stats


async def decide_agent_worldbook_for_turn(
    db: Session,
    user: User,
    session: ChatSession,
    *,
    all_entries: Sequence[Dict[str, Any]],
    history_messages: Sequence[Dict[str, str]],
    allow_remote_calls: bool = True,
) -> Dict[str, Any]:
    """在对话生成前执行原生 AI 语义世界书决策。

    返回：
    - mode: off | observe | takeover
    - selectedKeys: Optional[Set[str]]（仅 mode == 'takeover' 且决策成功时非 None；为 None 表示沿用原生关键词）
    - managedKeys: Set[str]（被接管的候选绿灯 key 集合，仅范围内的条目交由 Agent 决定，其余世界书仍走原生）
    - decision: 记录选中条目、原因、Token 估算与降级信息，供前端观察面板展示
    """
    cfg = normalize_agent_worldbook_config(getattr(session, "agent_worldbook_json", "{}"))
    mode = cfg["mode"]
    if mode == "off" or not allow_remote_calls:
        return {"mode": mode, "selectedKeys": None, "managedKeys": set(), "decision": {}}

    candidates = filter_agent_candidates(all_entries, cfg)
    # 仅已具备 Skill 元数据（或全部绿灯条目自动补轻量简介）进入候选池；优先已 Skill 化的条目
    skillized = [e for e in candidates if str(e.get("skillSummary") or "").strip()]
    pool = skillized if skillized else candidates
    pool = pool[: int(cfg.get("maxCandidates", 60))]
    if not pool:
        return {
            "mode": mode,
            "selectedKeys": None,
            "managedKeys": set(),
            "decision": {
                "mode": mode,
                "candidateCount": 0,
                "selectedIds": [],
                "reason": "当前范围内无可用绿灯条目",
                "fallback": True,
                "at": datetime.now(timezone.utc).isoformat(),
            },
        }

    managed_keys = {build_entry_composite_key(e) for e in pool}
    recent_n = max(2, int(cfg.get("recentLayers", 4)) * 2)
    recent_slice = history_messages[-recent_n:]
    dialogue_text = "\n".join(
        f"{'玩家' if m.get('role') == 'user' else '角色'}：{clean_story_text_for_extraction(m.get('content', ''))[:500]}"
        for m in recent_slice
        if (m.get("content") or "").strip()
    )

    user_snap, model_snap, model_label = resolve_aux_llm_target(db, user, purpose="agent")
    if user_snap is None:
        return {
            "mode": mode,
            "selectedKeys": None,
            "managedKeys": set(),
            "decision": {
                "mode": mode,
                "candidateCount": len(pool),
                "selectedIds": [],
                "reason": "尚未配置可用的语义决策模型，已自动沿用原生关键词触发",
                "fallback": True,
                "at": datetime.now(timezone.utc).isoformat(),
            },
        }

    catalog_lines: List[str] = []
    idx_to_entry: Dict[int, Dict[str, Any]] = {}
    for i, entry in enumerate(pool, start=1):
        idx_to_entry[i] = entry
        title = str(entry.get("title") or "设定").strip()[:60]
        kws = str(entry.get("keywords") or "").strip()[:80]
        s_sum = str(entry.get("skillSummary") or "").strip() or title
        t_when = str(entry.get("triggerWhen") or "").strip() or f"关键词：{kws}"
        est_tok = estimate_text_tokens(str(entry.get("content") or ""))
        catalog_lines.append(f"[{i}] {title} (~{est_tok} tok) | 简介:{s_sum} | 触发时机:{t_when}")

    min_tok = int(cfg.get("minTokenBudget", 400))
    max_tok = int(cfg.get("maxTokenBudget", 4000))
    sys_msg = (
        "你是墨屿酒馆的「AI 语义世界书决策代理」。请根据最近对话的语义、人物昵称/代称、隐喻与当下场景，"
        "判断应唤醒哪些世界书条目（不必局限于字面关键词匹配，但绝不强行塞入无关设定）。\n"
        f"Token 预算参考：建议不少于 {min_tok} tok（若确实无需设定可返回空数组），总计不超过 {max_tok} tok。\n"
        '仅输出合法 JSON：{"selected": [1, 3], "reason": "简短说明为什么激活这些条目（按相关度降序）"}'
    )
    user_msg = f"【最近对话】\n{dialogue_text[:2400]}\n\n【候选绿灯世界书目录】\n" + "\n".join(catalog_lines)

    try:
        raw, _ = await run_aux_llm_completion(
            user_id=user.id,
            user_snapshot=user_snap,
            model_snapshot=model_snap,
            messages=[{"role": "system", "content": sys_msg}, {"role": "user", "content": user_msg}],
            temperature=0.1,
            max_tokens=400,
            timeout_sec=30.0,
        )
        parsed = extract_json_object_from_llm(raw)
        if not isinstance(parsed, dict) or not isinstance(parsed.get("selected"), list):
            raise ValueError("语义决策模型未返回有效 selected 数组")

        selected_keys: Set[str] = set()
        selected_titles: List[str] = []
        used_tokens = 0
        for raw_idx in parsed["selected"]:
            try:
                num = int(str(raw_idx).strip("[]# "))
            except (TypeError, ValueError):
                continue
            entry = idx_to_entry.get(num)
            if entry is None:
                continue
            key = build_entry_composite_key(entry)
            if key in selected_keys:
                continue
            est = estimate_text_tokens(str(entry.get("content") or ""))
            if used_tokens > 0 and used_tokens + est > max_tok:
                continue
            selected_keys.add(key)
            selected_titles.append(str(entry.get("title") or key))
            used_tokens += est

        decision = {
            "mode": mode,
            "model": model_label,
            "candidateCount": len(pool),
            "selectedCount": len(selected_keys),
            "selectedKeys": sorted(selected_keys),
            "selectedTitles": selected_titles[:20],
            "usedTokens": used_tokens,
            "reason": str(parsed.get("reason") or "语义决策完成")[:220],
            "fallback": False,
            "at": datetime.now(timezone.utc).isoformat(),
        }
        # 仅在 takeover 模式真正接管；observe 模式只记录对照日志，selectedKeys=None 让正文继续走原生关键词
        return {
            "mode": mode,
            "selectedKeys": selected_keys if mode == "takeover" else None,
            "managedKeys": managed_keys if mode == "takeover" else set(),
            "decision": decision,
        }
    except Exception as exc:
        logger.warning("Agent 世界书语义决策异常，平滑降级原生关键词：%s", exc)
        return {
            "mode": mode,
            "selectedKeys": None,
            "managedKeys": set(),
            "decision": {
                "mode": mode,
                "candidateCount": len(pool),
                "selectedCount": 0,
                "selectedKeys": [],
                "selectedTitles": [],
                "reason": f"语义决策异常({type(exc).__name__})，已平滑降级原生关键词触发",
                "fallback": True,
                "at": datetime.now(timezone.utc).isoformat(),
            },
        }
