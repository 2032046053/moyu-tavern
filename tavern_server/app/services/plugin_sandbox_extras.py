"""墨屿酒馆插件沙盒增强服务：
1. 原生结构化记忆库全量投影至插件沙盒（虚拟世界书 AM0001..AMxxxx + ACU 虚拟表 + generateRaw 编年史前情）；
2. 插件第二 LLM 接口（OpenAI 兼容 /llm/v1/models 与 /llm/v1/chat/completions）渠道解析与模型清单；
3. 外部状态栏「任务大厅」（https://renwu.momoaisite.com/）代理缓存、结构化解析与一键导入世界书。
"""

from __future__ import annotations

import asyncio
import copy
from datetime import datetime, timezone
import json
import re
import threading
import time
from types import SimpleNamespace
from typing import Any, Dict, List, Optional, Tuple

import httpx
from sqlalchemy import select
from sqlalchemy.orm import Session

from ..engine.memory_vault import (
    ENTRY_KIND_WRITING_DIRECTIVE,
    normalize_entry_kind,
    normalize_memory_aux_config,
    normalize_memory_db_config,
    serialize_memory_entry,
)
from ..models.entities import (
    Character,
    ChatSession,
    OfficialModel,
    User,
    UserWorldbookDownload,
    WorldbookPackage,
)
from ..services import chatgpt_plan, gemini_plan
from ..services.llm_client import resolve_llm_credentials
from ..services.memory_service import (
    get_active_worldline_id,
    load_session_memory_entries,
    resolve_aux_llm_target,
)
from ..workers.generation_hub import OfficialModelSnapshot

NATIVE_MEMORY_WB_PREFIX = "[墨屿原生记忆库] "
NATIVE_CHRONICLE_SHEET_KEY = "sheet_moyu_chronicle"
NATIVE_DIRECTIVES_SHEET_KEY = "sheet_moyu_directives"
VIRTUAL_ACU_TABLE_NAMES = {
    "墨屿剧情纪要编年史",
    "墨屿作者写作约定",
    NATIVE_CHRONICLE_SHEET_KEY,
    NATIVE_DIRECTIVES_SHEET_KEY,
}

SANDBOX_LLM_KEY_PREFIX = "sk-moyu-sandbox-"
TASK_HALL_ORIGIN = "https://renwu.momoaisite.com"
TASK_HALL_API_URL = f"{TASK_HALL_ORIGIN}/api/tasks"
TASK_HALL_FALLBACK_URL = f"{TASK_HALL_ORIGIN}/data/tasks.json"
_TASK_HALL_CACHE_TTL_SEC = 300.0
_TASK_HALL_FORCE_MIN_INTERVAL_SEC = 30.0
_TASK_HALL_FAIL_BACKOFF_SEC = 120.0
_TASK_HALL_MAX_BYTES = 5 * 1024 * 1024
_TASK_HALL_CACHE: Dict[str, Any] = {
    "tasks": [],
    "fetched_at": 0.0,
    "fetched_iso": "",
    "next_retry_mono": 0.0,
    "last_force_mono": 0.0,
}
_TASK_HALL_LOCK = asyncio.Lock()
_WB_IMPORT_USER_LOCKS_GUARD = threading.Lock()
_WB_IMPORT_USER_LOCKS: Dict[str, threading.Lock] = {}


def _get_wb_import_lock(user_id: str) -> threading.Lock:
    with _WB_IMPORT_USER_LOCKS_GUARD:
        lk = _WB_IMPORT_USER_LOCKS.get(user_id)
        if lk is None:
            lk = threading.Lock()
            _WB_IMPORT_USER_LOCKS[user_id] = lk
            if len(_WB_IMPORT_USER_LOCKS) > 512:
                # 仅清理未持有的旧锁防止字典无限增长
                for k in list(_WB_IMPORT_USER_LOCKS.keys())[:128]:
                    if k != user_id and not _WB_IMPORT_USER_LOCKS[k].locked():
                        _WB_IMPORT_USER_LOCKS.pop(k, None)
        return lk


def sanitize_upstream_error_text(raw: Any, *, max_len: int = 240, fallback: str = "") -> str:
    """脱敏上游模型/代理异常中的潜在密钥、Bearer 令牌与查询参数敏感字段，绝不向前端或插件沙盒回显。"""
    text = str(raw or "").strip()
    if not text:
        return str(fallback or "").strip()[:max_len]
    text = re.sub(r"Bearer\s+[A-Za-z0-9._\-+=/:]+", "Bearer ***", text, flags=re.IGNORECASE)
    text = re.sub(r"\bsk-[A-Za-z0-9_\-]{8,}\b", "sk-***", text)
    text = re.sub(r"\bAIza[A-Za-z0-9_\-]{12,}\b", "AIza***", text)
    text = re.sub(r"([?&](?:api_?key|key|token|access_token)=)[^&\s'\"]+", r"\1***", text, flags=re.IGNORECASE)
    text = re.sub(r"https?://[^\s'\"<>]+", "<upstream-endpoint>", text, flags=re.IGNORECASE)
    text = re.sub(r"\s+", " ", text).strip()
    if not text:
        return str(fallback or "").strip()[:max_len]
    return text[:max_len]

TASK_HALL_KNOWN_CATEGORIES: List[str] = [
    "公共任务规则",
    "露出类任务",
    "侍奉类任务",
    "陪玩类任务",
    "宠物类任务",
    "上门类任务",
    "自我展示类任务",
    "扮演类任务",
    "隐蔽露出类任务",
    "束缚露出类任务",
    "玩乐类任务",
    "网络直播类任务",
    "受罚类任务",
    "多人执行类任务",
]


# ─────────────────────── 1. 原生记忆库 → 插件全量同步 ───────────────────────


def make_native_memory_worldbook_name(char_name: str = "") -> str:
    clean = (char_name or "").strip()
    return f"{NATIVE_MEMORY_WB_PREFIX}{clean}" if clean else f"{NATIVE_MEMORY_WB_PREFIX}当前剧情编年史"


def is_native_memory_worldbook_name(name: str) -> bool:
    return (name or "").strip().startswith(NATIVE_MEMORY_WB_PREFIX)


def _find_session_for_memory_bundle(
    db: Session,
    user: User,
    character_id: str = "",
    virtual_wb_name_hint: str = "",
) -> Tuple[Optional[ChatSession], Optional[Character]]:
    cid = (character_id or "").strip()
    if cid:
        ch = db.get(Character, cid)
        if ch is not None and (ch.is_official or ch.owner_id == user.id):
            sess = db.scalar(
                select(ChatSession).where(
                    ChatSession.user_id == user.id,
                    ChatSession.character_id == ch.id,
                )
            )
            return sess, ch

    hint = (virtual_wb_name_hint or "").strip()
    if hint.startswith(NATIVE_MEMORY_WB_PREFIX):
        target_char_name = hint[len(NATIVE_MEMORY_WB_PREFIX) :].strip()
        if target_char_name and target_char_name != "当前剧情编年史":
            sessions = db.scalars(
                select(ChatSession)
                .where(ChatSession.user_id == user.id)
                .order_by(ChatSession.updated_at.desc())
                .limit(40)
            ).all()
            for sess in sessions:
                ch = db.get(Character, sess.character_id)
                if ch is not None and (ch.name or "").strip() == target_char_name:
                    return sess, ch

    # 兜底：取用户最近活跃的一条会话
    latest = db.scalar(
        select(ChatSession)
        .where(ChatSession.user_id == user.id)
        .order_by(ChatSession.updated_at.desc())
    )
    if latest is not None:
        return latest, db.get(Character, latest.character_id)
    return None, None


def load_session_native_memory_bundle(
    db: Session,
    user: User,
    character_id: str = "",
    *,
    virtual_wb_name_hint: str = "",
) -> Dict[str, Any]:
    """加载指定会话（当前活跃世界线）的全量原生结构化记忆库数据，绝不截断纪要条数。"""
    sess, ch = _find_session_for_memory_bundle(
        db,
        user,
        character_id=character_id,
        virtual_wb_name_hint=virtual_wb_name_hint,
    )
    char_name = (ch.name if ch is not None else "") or ""
    wb_name = make_native_memory_worldbook_name(char_name)
    if sess is None:
        return {
            "hasData": False,
            "characterId": character_id,
            "characterName": char_name,
            "worldlineId": "wl_main",
            "worldbookName": wb_name,
            "macroSummary": "",
            "storyEntries": [],
            "writingDirectives": [],
            "customTables": [],
            "totalEntries": 0,
        }

    mdb_cfg = normalize_memory_db_config(getattr(sess, "memory_db_json", "{}"))
    wl_id = get_active_worldline_id(sess)
    raw_rows = load_session_memory_entries(db, sess.id, wl_id)
    if not raw_rows and wl_id in ("main", "wl_main"):
        # 仅在默认主世界线别名（main / wl_main）下回退查另一别名，绝不把其他平行世界线记忆串台进来
        alt_wl = "wl_main" if wl_id == "main" else "main"
        raw_rows = load_session_memory_entries(db, sess.id, alt_wl)

    story_entries: List[Dict[str, Any]] = []
    writing_directives: List[Dict[str, Any]] = []
    for row in raw_rows:
        item = serialize_memory_entry(row)
        if not item.get("summary"):
            continue
        if normalize_entry_kind(item.get("entryKind")) == ENTRY_KIND_WRITING_DIRECTIVE:
            writing_directives.append(item)
        else:
            story_entries.append(item)

    macro_summary = str(mdb_cfg.get("macroSummary") or "").strip()
    raw_tables = mdb_cfg.get("customTables") or []
    custom_tables: List[Dict[str, Any]] = []
    for tbl in raw_tables:
        if not isinstance(tbl, dict) or tbl.get("enabled") is False:
            continue
        rows = tbl.get("rows") or []
        cols = tbl.get("columns") or []
        if rows and cols:
            custom_tables.append(tbl)

    has_data = bool(story_entries or writing_directives or macro_summary or custom_tables)
    return {
        "hasData": has_data,
        "characterId": ch.id if ch is not None else (character_id or ""),
        "characterName": char_name,
        "worldlineId": wl_id,
        "worldbookName": wb_name,
        "macroSummary": macro_summary,
        "storyEntries": story_entries,
        "writingDirectives": writing_directives,
        "customTables": custom_tables,
        "totalEntries": len(story_entries) + len(writing_directives),
    }


def _format_span_tag(entry: Dict[str, Any]) -> str:
    s = int(entry.get("sourceStartSeq") or 0)
    e = int(entry.get("sourceEndSeq") or 0)
    if s > 0 and e >= s:
        return f"L{s}-L{e}"
    if s > 0:
        return f"L{s}"
    return ""


def _format_custom_tables_markdown(custom_tables: List[Dict[str, Any]]) -> str:
    blocks: List[str] = []
    for tbl in custom_tables:
        name = str(tbl.get("name") or "记忆表").strip()
        cols = [c for c in (tbl.get("columns") or []) if isinstance(c, dict)]
        rows = [r for r in (tbl.get("rows") or []) if isinstance(r, dict)]
        if not cols or not rows:
            continue
        headers = [str(c.get("label") or c.get("key") or "").strip() for c in cols]
        keys = [str(c.get("key") or c.get("label") or "").strip() for c in cols]
        lines = [
            f"### {name}",
            "| " + " | ".join(headers) + " |",
            "| " + " | ".join(["---"] * len(headers)) + " |",
        ]
        for r in rows[:80]:
            vals = []
            for k in keys:
                v = str(r.get(k, "") or "").replace("\n", " ").replace("|", "/").strip()
                vals.append(v[:120])
            lines.append("| " + " | ".join(vals) + " |")
        blocks.append("\n".join(lines))
    return "\n\n".join(blocks)


def _make_dual_wb_entry(
    *,
    uid: int,
    name: str,
    content: str,
    keys: List[str],
    order: int,
    constant: bool = True,
    depth: int = 4,
) -> Tuple[Dict[str, Any], Dict[str, Any]]:
    clean_keys = [k.strip() for k in keys if isinstance(k, str) and k.strip()][:24]
    th_item = {
        "uid": uid,
        "name": name,
        "enabled": True,
        "strategy": {
            "type": "constant" if constant else "selective",
            "keys": clean_keys,
            "keys_secondary": {"logic": "and_any", "keys": []},
            "scan_depth": "same_as_global",
        },
        "position": {
            "type": "before_character_definition",
            "role": "system",
            "depth": depth,
            "order": order,
        },
        "content": content,
        "probability": 100,
        "recursion": {"prevent_incoming": False, "prevent_outgoing": False, "delay_until": None},
        "effect": {"sticky": None, "cooldown": None, "delay": None},
    }
    st_item = {
        "uid": uid,
        "key": clean_keys,
        "keysecondary": [],
        "comment": name,
        "content": content,
        "constant": constant,
        "selective": not constant,
        "order": order,
        "position": 0,
        "disable": False,
        "depth": depth,
        "probability": 100,
    }
    return th_item, st_item


def build_native_memory_virtual_worldbook(
    bundle: Dict[str, Any],
) -> Tuple[List[Dict[str, Any]], Dict[str, Any]]:
    """将原生结构化记忆库（含全部 80+ 条剧情纪要、写作约定、大总结与多维表）
    无损投影为 SillyTavern / TavernHelper 标准双格式世界书，自动带 AM0001..AMxxxx 外部长程编年史编号。
    """
    th_entries: List[Dict[str, Any]] = []
    st_entries: Dict[str, Any] = {}
    story_entries: List[Dict[str, Any]] = bundle.get("storyEntries") or []
    directives: List[Dict[str, Any]] = bundle.get("writingDirectives") or []
    macro_summary: str = str(bundle.get("macroSummary") or "").strip()
    custom_tables: List[Dict[str, Any]] = bundle.get("customTables") or []
    char_name = str(bundle.get("characterName") or "当前角色").strip()

    def _add(uid: int, name: str, content: str, keys: List[str], order: int, constant: bool = True) -> None:
        th_item, st_item = _make_dual_wb_entry(
            uid=uid,
            name=name,
            content=content,
            keys=keys,
            order=order,
            constant=constant,
        )
        th_entries.append(th_item)
        st_entries[str(uid)] = st_item

    # 1. AM0000 外部长程编年史全量总览（确保仅扫描总览/首条的插件一次就能看见全部 80+ 条记录！）
    overview_lines: List[str] = [
        f"【墨屿原生结构化记忆库 · {char_name} · 长程编年史总览】",
        f"共收录剧情纪要 {len(story_entries)} 条（AM0001~AM{len(story_entries):04d}）、长期写作约定 {len(directives)} 条。",
    ]
    if macro_summary:
        overview_lines.append("")
        overview_lines.append("【远期剧情大总结】")
        overview_lines.append(macro_summary)
    if story_entries:
        overview_lines.append("")
        overview_lines.append("【全量外部长程编年史目录】")
        for seq_no, entry in enumerate(story_entries, 1):
            code = f"AM{seq_no:04d}"
            span = _format_span_tag(entry)
            span_text = f" ({span})" if span else ""
            title = str(entry.get("title") or "剧情纪要").strip()
            summary_one_line = re.sub(r"\s+", " ", str(entry.get("summary") or "")).strip()
            overview_lines.append(f"- {code}{span_text} {title}：{summary_one_line[:220]}")
    _add(
        uid=0,
        name=f"AM0000 墨屿原生记忆库总览（共 {len(story_entries)} 条编年史）",
        content="\n".join(overview_lines),
        keys=["AM0000", "编年史", "剧情纪要", "原生数据库", char_name],
        order=100,
        constant=True,
    )

    # 2. 作者长期写作约定常驻词条
    if directives:
        dir_lines = ["【作者与玩家长期写作约定（请严格遵守）】"]
        for d_idx, item in enumerate(directives, 1):
            title = str(item.get("title") or f"约定 {d_idx}").strip()
            summary = str(item.get("summary") or "").strip()
            dir_lines.append(f"{d_idx}. [{title}] {summary}")
        _add(
            uid=1,
            name=f"【作者长期写作约定】（共 {len(directives)} 条）",
            content="\n".join(dir_lines),
            keys=["写作约定", "规则", "禁令", "设定约定", char_name],
            order=101,
            constant=True,
        )

    # 3. 逐条独立外部长程编年史词条 AM0001..AMxxxx（全部保留，不截断！）
    for seq_no, entry in enumerate(story_entries, 1):
        code = f"AM{seq_no:04d}"
        span = _format_span_tag(entry)
        span_part = f" {span}" if span else ""
        title = str(entry.get("title") or "剧情纪要").strip()
        summary = str(entry.get("summary") or "").strip()
        entities = [str(x).strip() for x in (entry.get("entities") or []) if str(x).strip()]
        tags = [str(x).strip() for x in (entry.get("recallTags") or []) if str(x).strip()]
        body_parts = [f"[{code}]{span_part} {title}", summary]
        if entities:
            body_parts.append("关联人物/实体：" + "、".join(entities[:16]))
        if tags:
            body_parts.append("关键线索：" + "、".join(tags[:16]))
        entry_keys = [code, title, *entities[:10], *tags[:10]]
        _add(
            uid=100 + seq_no,
            name=f"{code}{span_part} {title}"[:120],
            content="\n".join(body_parts),
            keys=entry_keys,
            order=110 + seq_no,
            constant=False,
        )

    # 4. 原生多维记忆表词条
    if custom_tables:
        md = _format_custom_tables_markdown(custom_tables)
        if md.strip():
            _add(
                uid=9000,
                name=f"【墨屿原生多维记忆表】（{len(custom_tables)} 张表）",
                content=md,
                keys=["多维表", "人物档案", "状态表", char_name],
                order=900,
                constant=True,
            )

    return th_entries, st_entries


def augment_acu_tables_with_native_memory(
    acu_tables: Dict[str, Any],
    bundle: Dict[str, Any],
) -> Dict[str, Any]:
    """在不污染持久化 memory_db_json 的前提下，将原生剧情纪要与写作约定以只读虚拟表形式暴露给 AutoCardUpdaterAPI。"""
    base = copy.deepcopy(acu_tables) if isinstance(acu_tables, dict) else {"mate": {"type": "chatSheets", "version": 2}}
    if "mate" not in base or not isinstance(base.get("mate"), dict):
        base["mate"] = {"type": "chatSheets", "version": 2}

    story_entries: List[Dict[str, Any]] = bundle.get("storyEntries") or []
    directives: List[Dict[str, Any]] = bundle.get("writingDirectives") or []

    if story_entries and NATIVE_CHRONICLE_SHEET_KEY not in base:
        rows: List[List[Any]] = [[None, "编号", "楼层", "标题", "剧情纪要", "关联实体"]]
        for seq_no, entry in enumerate(story_entries, 1):
            code = f"AM{seq_no:04d}"
            span = _format_span_tag(entry) or f"#{entry.get('entryIndex', seq_no)}"
            title = str(entry.get("title") or "剧情纪要").strip()
            summary = str(entry.get("summary") or "").strip()
            ents = "、".join(str(x).strip() for x in (entry.get("entities") or []) if str(x).strip())[:160]
            rows.append([None, code, span, title, summary, ents])
        base[NATIVE_CHRONICLE_SHEET_KEY] = {
            "uid": NATIVE_CHRONICLE_SHEET_KEY,
            "name": "墨屿剧情纪要编年史",
            "domain": "chat",
            "type": "dynamic",
            "enable": True,
            "required": False,
            "readOnly": True,
            "orderNo": 990,
            "content": rows,
            "sourceData": {
                "note": "由墨屿酒馆原生结构化记忆库自动同步（只读），包含全部 AM0001..AMxxxx 剧情纪要。",
            },
        }

    if directives and NATIVE_DIRECTIVES_SHEET_KEY not in base:
        d_rows: List[List[Any]] = [[None, "编号", "标题", "长期写作约定"]]
        for d_idx, item in enumerate(directives, 1):
            d_rows.append(
                [
                    None,
                    f"WD{d_idx:03d}",
                    str(item.get("title") or f"约定 {d_idx}").strip(),
                    str(item.get("summary") or "").strip(),
                ]
            )
        base[NATIVE_DIRECTIVES_SHEET_KEY] = {
            "uid": NATIVE_DIRECTIVES_SHEET_KEY,
            "name": "墨屿作者写作约定",
            "domain": "chat",
            "type": "static",
            "enable": True,
            "required": False,
            "readOnly": True,
            "orderNo": 991,
            "content": d_rows,
            "sourceData": {
                "note": "由墨屿酒馆原生记忆库同步的长期写作约定（只读）。",
            },
        }

    return base


def build_full_memory_preface_for_plugin(
    bundle: Dict[str, Any],
    *,
    max_chars: int = 36000,
) -> str:
    """为插件 generateRaw(includeHistory=True) 生成覆盖全部 80+ 条原生记录的编年史前情文本。"""
    if not bundle.get("hasData"):
        return ""
    sections: List[str] = []
    directives: List[Dict[str, Any]] = bundle.get("writingDirectives") or []
    macro_summary: str = str(bundle.get("macroSummary") or "").strip()
    story_entries: List[Dict[str, Any]] = bundle.get("storyEntries") or []
    custom_tables: List[Dict[str, Any]] = bundle.get("customTables") or []

    if directives:
        d_lines = [f"【作者长期写作约定（共 {len(directives)} 条）】"]
        for i, item in enumerate(directives, 1):
            d_lines.append(f"{i}. [{item.get('title', '约定')}] {item.get('summary', '')}")
        sections.append("\n".join(d_lines))

    if macro_summary:
        sections.append(f"【远期剧情大总结】\n{macro_summary[:4500]}")

    if story_entries:
        total = len(story_entries)
        s_lines = [f"【外部长程编年史 · 墨屿原生数据库全量同步（共 {total} 条，AM0001~AM{total:04d}）】"]
        # 为每条编年史动态计算单条字符上限，确保 80~150 条也能全部出现而不被腰斩
        used_so_far = sum(len(s) for s in sections)
        budget_for_stories = max(6000, max_chars - used_so_far - 2500)
        per_entry_cap = max(120, min(420, int(budget_for_stories / max(1, total)) - 24))
        for seq_no, entry in enumerate(story_entries, 1):
            code = f"AM{seq_no:04d}"
            span = _format_span_tag(entry)
            span_txt = f" ({span})" if span else ""
            title = str(entry.get("title") or "剧情纪要").strip()[:48]
            summary = re.sub(r"\s+", " ", str(entry.get("summary") or "")).strip()
            if len(summary) > per_entry_cap:
                summary = summary[: per_entry_cap - 1] + "…"
            s_lines.append(f"- [{code}{span_txt} {title}] {summary}")
        sections.append("\n".join(s_lines))

    if custom_tables:
        md = _format_custom_tables_markdown(custom_tables)
        if md:
            sections.append("【原生多维记忆表】\n" + md[:4000])

    joined = "\n\n".join(sections)
    if len(joined) > max_chars:
        return joined[: max_chars - 1] + "…"
    return joined


# ─────────────────────── 2. 插件第二 LLM 接口代理与模型清单 ───────────────────────


def extract_sandbox_token_from_auth(
    authorization: Optional[str],
    x_api_key: Optional[str],
) -> Optional[str]:
    """从标准 OpenAI 客户端的 Authorization: Bearer sk-moyu-sandbox-<stoken> 或 x-api-key 中提取沙盒令牌。"""
    candidates: List[str] = []
    if authorization:
        raw = authorization.strip()
        if raw.lower().startswith("bearer "):
            candidates.append(raw[7:].strip())
        else:
            candidates.append(raw)
    if x_api_key:
        candidates.append(x_api_key.strip())
    for cand in candidates:
        if not cand:
            continue
        if cand.startswith(SANDBOX_LLM_KEY_PREFIX):
            tok = cand[len(SANDBOX_LLM_KEY_PREFIX) :].strip()
            if tok:
                return tok
        # 兼容直接把 stoken 填在 Key 框里
        if cand.count(".") == 2 and len(cand) >= 40:
            return cand
    return None


def _load_user_saved_models(user: User) -> List[Dict[str, Any]]:
    try:
        raw = json.loads(getattr(user, "saved_llm_models_json", "[]") or "[]")
        if isinstance(raw, list):
            return [x for x in raw if isinstance(x, dict)]
    except Exception:
        pass
    return []


def _resolve_main_connection_detail(
    db: Session,
    user: User,
) -> Tuple[str, str, Optional[SimpleNamespace], Optional[OfficialModelSnapshot]]:
    """解析酒馆当前主连接：(channel, model_id, user_snapshot, official_snapshot)。"""
    user_snap = SimpleNamespace(
        id=user.id,
        custom_llm_base_url=getattr(user, "custom_llm_base_url", "") or "",
        custom_llm_api_key=getattr(user, "custom_llm_api_key", "") or "",
        custom_llm_model=getattr(user, "custom_llm_model", "") or "",
    )
    cg = chatgpt_plan.for_user(user)
    if cg:
        return "chatgpt_plan", str(getattr(cg, "model", "") or "gpt-5.4"), user_snap, None
    gm = gemini_plan.for_user(user)
    if gm:
        return "gemini_plan", str(getattr(gm, "model", "") or "gemini-2.5-pro"), user_snap, None
    if (user.llm_channel_mode or "").strip().lower() == "official":
        om: Optional[OfficialModel] = None
        if user.official_model_id:
            cand = db.get(OfficialModel, user.official_model_id)
            if cand is not None and bool(getattr(cand, "is_enabled", True)):
                om = cand
        if om is None:
            candidates = db.scalars(
                select(OfficialModel)
                .where(OfficialModel.is_enabled.is_(True))
                .order_by(OfficialModel.sort_order.asc(), OfficialModel.id.asc())
            ).all()
            for cand in candidates:
                if OfficialModelSnapshot.from_model(cand).has_api_key:
                    om = cand
                    break
        if om is not None:
            snap = OfficialModelSnapshot.from_model(om)
            if snap.has_api_key:
                model_id = (om.model_name or om.display_name or om.id).strip()
                # 官方付费模型必须使用 id="" 隔离快照，防止与本机订阅通道冲突报错
                isolated_user_snap = SimpleNamespace(
                    id="",
                    custom_llm_base_url="",
                    custom_llm_api_key="",
                    custom_llm_model="",
                )
                return "official", model_id, isolated_user_snap, snap
        # 用户明确选择官方渠道但当前无可用官方模型，不静默回退到旧自定义 Key 或演示密钥
        return "none", "", user_snap, None

    base_url, api_key, custom_model = resolve_llm_credentials(user)
    if api_key and base_url:
        return "custom", (custom_model or "default-model").strip(), user_snap, None
    return "none", (custom_model or "").strip(), user_snap, None


def list_sandbox_available_llm_models(
    db: Session,
    user: User,
) -> Tuple[str, List[Dict[str, Any]]]:
    """收集当前用户酒馆内全部可用于插件第二 LLM 接口的模型列表（绝不暴露服务端官方 API Key）。"""
    models: List[Dict[str, Any]] = []
    seen_ids: set[str] = set()

    def _push(model_id: str, label: str, channel: str, extra: Optional[Dict[str, Any]] = None) -> None:
        mid = (model_id or "").strip()
        if not mid or mid in seen_ids:
            return
        seen_ids.add(mid)
        item: Dict[str, Any] = {
            "id": mid,
            "object": "model",
            "created": int(time.time()),
            "owned_by": f"moyu-{channel}",
            "display_name": (label or mid).strip(),
            "channel": channel,
        }
        if extra:
            item.update(extra)
        models.append(item)

    # 1. 酒馆当前生效主连接（排在最前，作为默认推荐）
    main_ch, main_model, _, main_official = _resolve_main_connection_detail(db, user)
    if main_ch != "none" and main_model:
        main_label = main_official.display_name if main_official is not None else main_model
        _push(main_model, f"{main_label}（酒馆当前主连接）", main_ch, {"is_default": True})

    # 2. 记忆工坊填表辅助模型（若有独立配置，极适合做状态栏第二模型）
    try:
        aux_cfg = normalize_memory_aux_config(getattr(user, "memory_aux_config_json", "{}"))
        ext_slot = aux_cfg.get("extractModel") or {}
        if str(ext_slot.get("channelMode") or "follow") != "follow":
            aux_user, aux_off, aux_label = resolve_aux_llm_target(db, user, purpose="extract")
            if aux_off is not None:
                _push(aux_off.model_name or aux_off.id, f"{aux_label}（填表辅助模型）", "aux_official")
            elif aux_user is not None and getattr(aux_user, "custom_llm_model", ""):
                _push(str(aux_user.custom_llm_model), f"{aux_label}（填表辅助模型）", "aux_custom")
    except Exception:
        pass

    # 3. 用户自定义多模型库（saved_llm_models_json）
    for saved in _load_user_saved_models(user):
        if saved.get("enabled", True) is False:
            continue
        sm_model = str(saved.get("model") or "").strip()
        sm_base = str(saved.get("baseUrl") or saved.get("base_url") or "").strip()
        sm_key = str(saved.get("apiKey") or saved.get("api_key") or "").strip()
        sm_name = str(saved.get("name") or sm_model).strip()
        if sm_model and sm_base and sm_key:
            _push(sm_model, sm_name, "saved_custom", {"saved_id": str(saved.get("id") or "")})

    # 4. 平台已启用的官方托管模型（安全计费）
    official_rows = db.scalars(
        select(OfficialModel)
        .where(OfficialModel.is_enabled.is_(True))
        .order_by(OfficialModel.sort_order.asc(), OfficialModel.id.asc())
    ).all()
    for om in official_rows:
        snap = OfficialModelSnapshot.from_model(om)
        if not snap.has_api_key:
            continue
        mid = (om.model_name or om.display_name or om.id).strip()
        _push(mid, om.display_name or mid, "official", {"official_id": om.id})

    default_model = models[0]["id"] if models else (main_model or "moyu-main")
    return default_model, models


def resolve_sandbox_llm_target(
    db: Session,
    user: User,
    requested_model: str = "",
) -> Tuple[str, str, Optional[SimpleNamespace], Optional[OfficialModelSnapshot]]:
    """根据插件第二模型请求中传入的 model 名称，解析实际执行目标连接。
    返回 (channel, resolved_model_label, user_snapshot, official_snapshot)。
    """
    req_m = (requested_model or "").strip()
    req_low = req_m.lower()

    # 若未指定或使用通用别名，直接走当前酒馆主连接
    if not req_m or req_low in ("default", "moyu-main", "auto", "酒馆主连接"):
        return _resolve_main_connection_detail(db, user)

    # 1. 优先检查是否命中当前主连接模型名
    main_ch, main_model, main_user_snap, main_off_snap = _resolve_main_connection_detail(db, user)
    if main_ch != "none" and req_low in (
        main_model.lower(),
        (main_off_snap.display_name.lower() if main_off_snap is not None else ""),
    ):
        return main_ch, main_model, main_user_snap, main_off_snap

    # 2. 检查用户已保存自定义模型库
    for saved in _load_user_saved_models(user):
        if saved.get("enabled", True) is False:
            continue
        sm_id = str(saved.get("id") or "").strip()
        sm_model = str(saved.get("model") or "").strip()
        sm_name = str(saved.get("name") or "").strip()
        sm_base = str(saved.get("baseUrl") or saved.get("base_url") or "").strip()
        sm_key = str(saved.get("apiKey") or saved.get("api_key") or "").strip()
        if not (sm_model and sm_base and sm_key):
            continue
        if req_low in (sm_model.lower(), sm_name.lower(), sm_id.lower()):
            # 独立自定义模型必须使用 id="" 隔离快照，防止订阅通道用户被静默劫持回主订阅额度
            snap = SimpleNamespace(
                id="",
                custom_llm_base_url=sm_base,
                custom_llm_api_key=sm_key,
                custom_llm_model=sm_model,
            )
            return "saved_custom", sm_model, snap, None

    # 3. 检查记忆工坊填表辅助模型（仅在显式配置为非 follow 独立槽位时才匹配，防止订阅用户残留 custom_llm_model 误拦截官方模型）
    try:
        aux_cfg = normalize_memory_aux_config(getattr(user, "memory_aux_config_json", "{}"))
        ext_slot = aux_cfg.get("extractModel") or {}
        if str(ext_slot.get("channelMode") or "follow") != "follow":
            aux_user, aux_off, aux_label = resolve_aux_llm_target(db, user, purpose="extract")
            if aux_off is not None and req_low in (
                aux_off.model_name.lower(),
                aux_off.display_name.lower(),
                aux_off.id.lower(),
            ):
                isolated_aux = SimpleNamespace(
                    id="",
                    custom_llm_base_url="",
                    custom_llm_api_key="",
                    custom_llm_model="",
                )
                return "aux_official", aux_off.model_name or aux_off.display_name, isolated_aux, aux_off
            if aux_user is not None:
                aux_m = str(getattr(aux_user, "custom_llm_model", "") or "").strip()
                if aux_m and req_low in (aux_m.lower(), (aux_label or "").lower()):
                    isolated_custom = SimpleNamespace(
                        id="",
                        custom_llm_base_url=str(getattr(aux_user, "custom_llm_base_url", "") or ""),
                        custom_llm_api_key=str(getattr(aux_user, "custom_llm_api_key", "") or ""),
                        custom_llm_model=aux_m,
                    )
                    return "aux_custom", aux_m, isolated_custom, None
    except Exception:
        pass

    # 4. 检查平台已启用官方模型
    official_rows = db.scalars(
        select(OfficialModel)
        .where(OfficialModel.is_enabled.is_(True))
        .order_by(OfficialModel.sort_order.asc(), OfficialModel.id.asc())
    ).all()
    for om in official_rows:
        snap = OfficialModelSnapshot.from_model(om)
        if not snap.has_api_key:
            continue
        if req_low in (
            (om.model_name or "").strip().lower(),
            (om.display_name or "").strip().lower(),
            (om.id or "").strip().lower(),
        ):
            isolated_off_user = SimpleNamespace(
                id="",
                custom_llm_base_url="",
                custom_llm_api_key="",
                custom_llm_model="",
            )
            return "official", (om.model_name or om.display_name or om.id).strip(), isolated_off_user, snap

    # 5. 若用户配置了自定义主渠道，直接用该渠道转发请求（若与主连接通道一致则保留模型名或回退主连接）
    if main_ch != "none":
        return main_ch, main_model, main_user_snap, main_off_snap
    return "none", req_m, main_user_snap, None


# ─────────────────────── 3. 外部任务大厅代理与导入世界书 ───────────────────────


def _parse_detail_task_summary(raw_content: str) -> Dict[str, Any]:
    """解析 [DETAIL_TASK_JSON] 详细任务中的关键预览字段，便于任务大厅卡片直览。"""
    text = (raw_content or "").strip()
    if text.startswith("[DETAIL_TASK_JSON]"):
        text = text[len("[DETAIL_TASK_JSON]") :].strip()
    try:
        parsed = json.loads(text)
    except Exception:
        return {}
    if not isinstance(parsed, dict) or not parsed:
        return {}
    first_val = next(iter(parsed.values()))
    body = first_val if isinstance(first_val, dict) else parsed
    extra_obj = body.get("额外任务内容")
    extra_count = len(extra_obj) if isinstance(extra_obj, dict) else 0
    return {
        "taskType": str(body.get("任务类型") or "").strip(),
        "location": str(body.get("任务地点") or "").strip(),
        "outfit": str(body.get("任务服装要求") or "").strip(),
        "goal": str(body.get("基础任务目标") or "").strip(),
        "duration": bool(body.get("时长任务", False)),
        "extraCount": extra_count,
    }


def normalize_task_hall_items(raw_tasks: List[Any]) -> List[Dict[str, Any]]:
    """规范化任务大厅返回条目，自动区分任务规则（rule）与详细任务（detail）。"""
    out: List[Dict[str, Any]] = []
    for idx, item in enumerate(raw_tasks):
        if not isinstance(item, dict):
            continue
        title = str(item.get("title") or "").strip()
        content = str(item.get("content") or "").strip()
        if not title or not content:
            continue
        raw_kind = str(item.get("kind") or "").strip().lower()
        is_detail = raw_kind == "detail" or content.startswith("[DETAIL_TASK_JSON]")
        kind = "detail" if is_detail else "rule"
        category = str(item.get("category") or "").strip() or "其他任务"
        detail_meta = _parse_detail_task_summary(content) if is_detail else {}
        preview_src = detail_meta.get("goal") or content
        preview = re.sub(r"\s+", " ", str(preview_src)).strip()[:160]
        out.append(
            {
                "id": str(item.get("id") or f"task-{idx + 1}"),
                "title": title,
                "category": category,
                "kind": kind,
                "content": content,
                "preview": preview,
                "detailMeta": detail_meta,
                "updatedAt": str(item.get("updatedAt") or ""),
            }
        )
    return out


async def fetch_task_hall_tasks(
    *,
    kind: str = "all",
    category: str = "",
    query: str = "",
    force_refresh: bool = False,
) -> Dict[str, Any]:
    """代理拉取并缓存任务大厅（https://renwu.momoaisite.com/）公开任务列表，带降级容错。"""
    now = time.monotonic()
    stale = False
    error_note = ""
    tasks_all: List[Dict[str, Any]] = list(_TASK_HALL_CACHE.get("tasks") or [])
    fetched_iso = str(_TASK_HALL_CACHE.get("fetched_iso") or "")

    next_retry = float(_TASK_HALL_CACHE.get("next_retry_mono") or 0.0)
    last_force = float(_TASK_HALL_CACHE.get("last_force_mono") or 0.0)
    allow_force = bool(force_refresh and (now - last_force) >= _TASK_HALL_FORCE_MIN_INTERVAL_SEC)
    need_fetch = (
        allow_force
        or (
            now >= next_retry
            and (
                not tasks_all
                or (now - float(_TASK_HALL_CACHE.get("fetched_at") or 0.0)) >= _TASK_HALL_CACHE_TTL_SEC
            )
        )
    )
    if need_fetch:
        async with _TASK_HALL_LOCK:
            now2 = time.monotonic()
            cached2 = list(_TASK_HALL_CACHE.get("tasks") or [])
            next_retry2 = float(_TASK_HALL_CACHE.get("next_retry_mono") or 0.0)
            last_force2 = float(_TASK_HALL_CACHE.get("last_force_mono") or 0.0)
            allow_force2 = bool(force_refresh and (now2 - last_force2) >= _TASK_HALL_FORCE_MIN_INTERVAL_SEC)
            still_need = (
                allow_force2
                or (
                    now2 >= next_retry2
                    and (
                        not cached2
                        or (now2 - float(_TASK_HALL_CACHE.get("fetched_at") or 0.0)) >= _TASK_HALL_CACHE_TTL_SEC
                    )
                )
            )
            if still_need:
                if allow_force2:
                    _TASK_HALL_CACHE["last_force_mono"] = now2
                fetched_raw: Optional[List[Any]] = None
                last_err = ""
                async with httpx.AsyncClient(
                    timeout=httpx.Timeout(12.0, connect=6.0),
                    follow_redirects=False,
                    headers={"User-Agent": "MoyuTavern/1.0 TaskHallBridge"},
                ) as client:
                    for url in (TASK_HALL_API_URL, TASK_HALL_FALLBACK_URL):
                        try:
                            async with client.stream("GET", url) as resp:
                                if resp.status_code != 200:
                                    last_err = f"HTTP {resp.status_code}"
                                    continue
                                raw_buf = bytearray()
                                async for chunk in resp.aiter_bytes():
                                    raw_buf.extend(chunk)
                                    if len(raw_buf) > _TASK_HALL_MAX_BYTES:
                                        raise ValueError("源站响应超出 5MB 安全上限")
                                data = json.loads(raw_buf.decode("utf-8"))
                                arr = data.get("tasks") if isinstance(data, dict) else (data if isinstance(data, list) else None)
                                if isinstance(arr, list):
                                    fetched_raw = arr
                                    break
                        except Exception as exc:
                            last_err = sanitize_upstream_error_text(exc, max_len=140)
                if fetched_raw is not None:
                    tasks_all = normalize_task_hall_items(fetched_raw)
                    fetched_iso = datetime.now(timezone.utc).isoformat()
                    _TASK_HALL_CACHE["tasks"] = tasks_all
                    _TASK_HALL_CACHE["fetched_at"] = time.monotonic()
                    _TASK_HALL_CACHE["fetched_iso"] = fetched_iso
                    _TASK_HALL_CACHE["next_retry_mono"] = 0.0
                else:
                    tasks_all = cached2
                    fetched_iso = str(_TASK_HALL_CACHE.get("fetched_iso") or "")
                    _TASK_HALL_CACHE["next_retry_mono"] = time.monotonic() + _TASK_HALL_FAIL_BACKOFF_SEC
                    stale = True
                    error_note = f"暂时无法连接任务大厅源站（{last_err or '网络超时'}）"
            else:
                tasks_all = cached2
                fetched_iso = str(_TASK_HALL_CACHE.get("fetched_iso") or "")
                if not tasks_all and now2 < next_retry2:
                    stale = True
                    error_note = "任务大厅源站暂时不可达，稍后自动重试或点击刷新。"

    # 统计全部条目分类与双榜计数（在筛选前计算，方便前端展示精准徽章）
    rule_count = sum(1 for t in tasks_all if t["kind"] == "rule")
    detail_count = sum(1 for t in tasks_all if t["kind"] == "detail")

    kind_norm = (kind or "all").strip().lower()
    if kind_norm in ("rule", "detail"):
        scoped = [t for t in tasks_all if t["kind"] == kind_norm]
    else:
        scoped = list(tasks_all)

    cat_counts: Dict[str, int] = {}
    for t in scoped:
        c = t["category"]
        cat_counts[c] = cat_counts.get(c, 0) + 1
    ordered_cats = [c for c in TASK_HALL_KNOWN_CATEGORIES if c in cat_counts]
    for c in sorted(cat_counts.keys()):
        if c not in ordered_cats:
            ordered_cats.append(c)

    cat_filter = (category or "").strip()
    if cat_filter and cat_filter != "全部":
        scoped = [t for t in scoped if t["category"] == cat_filter]

    q = (query or "").strip().lower()
    if q:
        scoped = [
            t
            for t in scoped
            if q in t["title"].lower()
            or q in t["category"].lower()
            or q in t["content"].lower()
        ]

    return {
        "ok": True,
        "sourceUrl": TASK_HALL_ORIGIN,
        "fetchedAt": fetched_iso,
        "stale": stale,
        "warning": error_note,
        "totalAll": len(tasks_all),
        "ruleCount": rule_count,
        "detailCount": detail_count,
        "total": len(scoped),
        "categories": [{"name": c, "count": cat_counts[c]} for c in ordered_cats],
        "tasks": scoped,
    }


def import_task_hall_item_to_worldbook(
    db: Session,
    user: User,
    *,
    title: str,
    category: str,
    content: str,
    character_id: str = "",
    worldbook_title: str = "任务大厅规则库",
) -> Dict[str, Any]:
    """将任务大厅中的单条规则或详细任务一键导入用户私有世界书，并自动绑定启用到当前角色会话。"""
    clean_title = (title or "").strip()[:120]
    clean_content = (content or "").strip()
    clean_cat = (category or "任务规则").strip()[:48]
    wb_title = (worldbook_title or "任务大厅规则库").strip()[:120] or "任务大厅规则库"
    if not clean_title or not clean_content:
        raise ValueError("任务标题或内容不能为空")

    with _get_wb_import_lock(user.id):
        wb = db.scalar(
            select(WorldbookPackage).where(
                WorldbookPackage.creator_id == user.id,
                WorldbookPackage.title == wb_title,
            )
        )
        entries: List[Dict[str, Any]] = []
        if wb is not None:
            try:
                raw_entries = json.loads(wb.entries_json or "[]")
                if isinstance(raw_entries, list):
                    entries = [x for x in raw_entries if isinstance(x, dict)]
            except Exception:
                entries = []

        entry_keywords = [k for k in [clean_title, clean_cat, "任务", "状态栏任务"] if k]
        updated_existing = False
        for item in entries:
            if str(item.get("title") or "").strip() == clean_title:
                item["content"] = clean_content
                item["keywords"] = entry_keywords
                item["enabled"] = True
                updated_existing = True
                break

        if not updated_existing:
            if len(entries) >= 300:
                raise ValueError(f"世界书「{wb_title}」条目数已达上限（300 条），请先清理旧条目后再导入")
            next_uid = max((int(x.get("uid", 0) or 0) for x in entries), default=0) + 1
            entries.append(
                {
                    "uid": next_uid,
                    "title": clean_title,
                    "keywords": entry_keywords,
                    "secondaryKeywords": [],
                    "content": clean_content,
                    "constant": False,
                    "enabled": True,
                    "order": 120,
                    "depth": 4,
                    "probability": 100,
                }
            )

        if wb is None:
            wb = WorldbookPackage(
                creator_id=user.id,
                title=wb_title,
                author_name=user.nickname or "任务大厅导入",
                summary="从任务大厅一键导入的状态栏任务规则与详细任务库",
                entries_json=json.dumps(entries, ensure_ascii=False),
                is_official=False,
                is_published=False,
                is_private=True,
            )
            db.add(wb)
            db.flush()
            db.add(UserWorldbookDownload(user_id=user.id, worldbook_id=wb.id))
        else:
            wb.entries_json = json.dumps(entries, ensure_ascii=False)
            existing_dl = db.scalar(
                select(UserWorldbookDownload).where(
                    UserWorldbookDownload.user_id == user.id,
                    UserWorldbookDownload.worldbook_id == wb.id,
                )
            )
            if existing_dl is None:
                db.add(UserWorldbookDownload(user_id=user.id, worldbook_id=wb.id))

        bound_to_session = False
        cid = (character_id or "").strip()
        if cid:
            sess = db.scalar(
                select(ChatSession).where(
                    ChatSession.user_id == user.id,
                    ChatSession.character_id == cid,
                )
            )
            if sess is not None:
                try:
                    bound_list = json.loads(sess.bound_worldbooks_json or "[]")
                    if not isinstance(bound_list, list):
                        bound_list = []
                except Exception:
                    bound_list = []
                hit = next(
                    (b for b in bound_list if isinstance(b, dict) and str(b.get("worldbookId") or "") == wb.id),
                    None,
                )
                if hit is not None:
                    hit["enabled"] = True
                else:
                    bound_list.append({"worldbookId": wb.id, "enabled": True})
                sess.bound_worldbooks_json = json.dumps(bound_list, ensure_ascii=False)
                bound_to_session = True

        db.commit()
        db.refresh(wb)
        return {
            "ok": True,
            "worldbookId": wb.id,
            "worldbookTitle": wb.title,
            "entryTitle": clean_title,
            "entryCount": len(entries),
            "updatedExisting": updated_existing,
            "boundToSession": bound_to_session,
        }
