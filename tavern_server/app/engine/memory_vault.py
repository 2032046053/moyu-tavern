"""墨屿酒馆 · 原生结构化记忆库与五种召回模式核心引擎（P0 + P1）。

完整融合结构化分表记忆与五种召回路线，且完全原生运行于关系型数据库与 Prompt 编译器内：
- 零世界书污染、零楼层隐藏正则、100% 尊重 KV-Cache 静态前缀保护；
- 五种召回模式（按会话独立存储，支持星标设为新对话默认）：
  1. hybrid（混合算法召回 · 默认推荐）：零额外 API 费用与耗时，基于「召回标签 + 实体匹配 + BM25/IDF
     + 概念关联 + 事件共现图谱扩散 + 重要度/时效权重 + 阈值过滤(0.18) + MMR 多样性去重(0.78)」
     毫秒级筛选最相关 Top-20 纪要，并在注入正文时自动剥离「召回标签」防止污染。
  2. classic（经典表格模式 · 大小总结）：旧纪要归并进大总结 + 最近 15 条可见纪要整包注入静态前缀区。
  3. vector（向量表格模式）：支持外部 Embedding + Rerank 服务（兼本地 ONNX 回退），语义召回 Top-30。
  4. llm_logic（LLM 逻辑召回）：正文前轻量模型阅读纪要编码目录，按因果链/伏笔/人物关系精选 Top-20。
  5. crossfire（交火模式）：超长篇两段式——保底最近 50 条 + 向量/混合粗筛与重排收敛至 200 条目录 → LLM 精选 Top-20。
- 多维自定义记忆表（内置登场人物与关系、重要物品与线索、未解伏笔与约定，支持用户增删表/列与单行锁定）；
- 正文提纯（剔除思维链/状态栏，支持自定义标签提取与排除）；
- 完整记忆快照（Checkpoint）导入/导出，支持跨会话无损数据搬家。
"""

from __future__ import annotations

from collections import Counter
import copy
import json
import math
import re
from typing import Any, Dict, Iterable, List, Optional, Sequence, Set, Tuple

RECALL_MODES = ("hybrid", "classic", "vector", "llm_logic", "crossfire")

RECALL_MODE_META: Dict[str, Dict[str, str]] = {
    "hybrid": {
        "name": "混合算法召回",
        "badge": "推荐 · 0 额外费",
        "desc": "填表时同步写入隐藏「召回标签」，发正文前本地 5 路算法 + 事件图谱扩散 + MMR 去重毫秒精选 Top-20，无需向量服务也不多花召回 API 费。",
    },
    "classic": {
        "name": "经典表格模式",
        "badge": "稳定 · 省心",
        "desc": "较早剧情压缩进大总结，最近 15 条纪要常驻注入静态区，100% 命中 KV-Cache，适合轻度或中短篇剧情。",
    },
    "vector": {
        "name": "向量表格模式",
        "badge": "语义高速",
        "desc": "使用 Embedding + Rerank（或本地语义模型）按语义相似度召回 Top-30 纪要，纪要数 < 30 时全量保留。",
    },
    "llm_logic": {
        "name": "LLM 逻辑召回",
        "badge": "因果精推",
        "desc": "正文前由轻量辅助模型通读纪要编码目录，结合因果链、人物关系与伏笔缺口精选 Top-20 纪要。",
    },
    "crossfire": {
        "name": "交火模式",
        "badge": "千楼高精",
        "desc": "保底最近 50 条 + 向量/混合粗筛与重排收敛至 200 条目录，再交由 LLM 逻辑精选 Top-20，专为超长复杂多线剧情打造。",
    },
}

_THINK_RE = re.compile(
    r"<(think|thinking|thought|reasoning|analysis|reflection|cot|scratchpad|思考|推理|思维链)\b[^>]*>[\s\S]*?</\1\s*>",
    re.IGNORECASE,
)
_UNCLOSED_THINK_RE = re.compile(
    r"<(?:think|thinking|thought|reasoning|analysis|reflection|cot|scratchpad|思考|推理|思维链)\b[^>]*>[\s\S]*$",
    re.IGNORECASE,
)
_NOISE_TAG_RE = re.compile(
    r"<(status|status_bar|statusbar|story_state|mvu_update|UpdateVariable|img_prompt|moyu_choices|details)\b[^>]*>[\s\S]*?</\1\s*>",
    re.IGNORECASE,
)
_HTML_TAG_RE = re.compile(r"</?[a-zA-Z][^>]*>")
_TERM_RE = re.compile(r"[a-z0-9_]{2,}|[\u3400-\u9fff]+", re.IGNORECASE)
_SENTENCE_SPLIT_RE = re.compile(r"[^。！？!?\n]+[。！？!?]?")
_FACT_HINT_RE = re.compile(
    r"约定|答应|承诺|秘密|身份|线索|钥匙|获得|失去|交给|前往|抵达|离开|发现|揭露|决裂|告白|背叛|任务|目标|伏笔|受伤|死亡|契约"
)
_JSON_FENCE_RE = re.compile(r"```(?:json)?\s*([\s\S]*?)```", re.IGNORECASE)


def default_custom_tables() -> List[Dict[str, Any]]:
    """三张开箱即用的内置核心结构化记忆表（支持自由增删列、新建自定义表与单行锁定）。"""
    return [
        {
            "id": "tbl_characters",
            "name": "登场人物与关系",
            "description": "记录重要 NPC 与角色的身份、当前位置、对主角态度与最新动态",
            "enabled": True,
            "injectMode": "dynamic",  # static | dynamic
            "updateInterval": 0,  # 0 = 跟随全局 extractInterval
            "maxSendRows": 20,  # 填表时最多发给 AI 的最近行数，0 = 全部
            "columns": [
                {"key": "name", "label": "人物名"},
                {"key": "identity", "label": "身份定位"},
                {"key": "relation", "label": "与主角关系/态度"},
                {"key": "status", "label": "近况与位置"},
            ],
            "rows": [],
        },
        {
            "id": "tbl_items",
            "name": "重要物品与线索",
            "description": "追踪关键道具、信物、证据、资产归属及当前状态",
            "enabled": True,
            "injectMode": "dynamic",
            "updateInterval": 0,
            "maxSendRows": 20,
            "columns": [
                {"key": "item", "label": "物品/线索"},
                {"key": "owner", "label": "持有者/位置"},
                {"key": "detail", "label": "来历与作用"},
                {"key": "state", "label": "状态"},
            ],
            "rows": [],
        },
        {
            "id": "tbl_foreshadowing",
            "name": "未解伏笔与约定",
            "description": "追踪尚未兑现的约定、悬而未决的冲突、长期目标与暗线伏笔",
            "enabled": True,
            "injectMode": "dynamic",
            "updateInterval": 0,
            "maxSendRows": 15,
            "columns": [
                {"key": "topic", "label": "伏笔/约定"},
                {"key": "involved", "label": "关联人物"},
                {"key": "detail", "label": "详情与触发条件"},
                {"key": "progress", "label": "进度"},
            ],
            "rows": [],
        },
    ]


def default_memory_aux_config() -> Dict[str, Any]:
    """用户级记忆辅助模型与向量/重排配置。"""
    return {
        "defaultRecallMode": "hybrid",
        "extractModel": {
            "channelMode": "follow",  # follow | saved | official | custom
            "savedModelId": "",
            "officialModelId": "",
            "baseUrl": "",
            "apiKey": "",
            "model": "",
        },
        "recallModel": {
            "channelMode": "follow",  # follow | same_as_extract | saved | official | custom
            "savedModelId": "",
            "officialModelId": "",
            "baseUrl": "",
            "apiKey": "",
            "model": "",
        },
        "embedding": {
            "enabled": False,
            "baseUrl": "https://api.siliconflow.cn/v1/embeddings",
            "apiKey": "",
            "model": "Qwen/Qwen3-Embedding-8B",
        },
        "rerank": {
            "enabled": False,
            "baseUrl": "https://api.siliconflow.cn/v1/rerank",
            "apiKey": "",
            "model": "Qwen/Qwen3-Reranker-8B",
        },
    }


def _safe_json_loads(raw: Any, fallback: Any) -> Any:
    if isinstance(raw, type(fallback)):
        return copy.deepcopy(raw)
    if isinstance(raw, str) and raw.strip():
        try:
            parsed = json.loads(raw)
            if isinstance(parsed, type(fallback)):
                return parsed
        except Exception:
            pass
    return copy.deepcopy(fallback)


def _clamp_int(val: Any, default: int, lo: int, hi: int) -> int:
    try:
        return max(lo, min(hi, int(val)))
    except (TypeError, ValueError):
        return default


def _clamp_float(val: Any, default: float, lo: float, hi: float) -> float:
    try:
        return max(lo, min(hi, float(val)))
    except (TypeError, ValueError):
        return default


def normalize_memory_aux_config(raw: Any) -> Dict[str, Any]:
    data = _safe_json_loads(raw, {})
    base = default_memory_aux_config()
    mode = str(data.get("defaultRecallMode") or base["defaultRecallMode"]).strip().lower()
    base["defaultRecallMode"] = mode if mode in RECALL_MODES else "hybrid"

    for key, valid_modes in (
        ("extractModel", ("follow", "saved", "official", "custom")),
        ("recallModel", ("follow", "same_as_extract", "saved", "official", "custom")),
    ):
        src = data.get(key) if isinstance(data.get(key), dict) else {}
        cm = str(src.get("channelMode") or base[key]["channelMode"]).strip().lower()
        base[key] = {
            "channelMode": cm if cm in valid_modes else "follow",
            "savedModelId": str(src.get("savedModelId") or "").strip()[:64],
            "officialModelId": str(src.get("officialModelId") or "").strip()[:64],
            "baseUrl": str(src.get("baseUrl") or "").strip().rstrip("/")[:300],
            "apiKey": str(src.get("apiKey") or "").strip()[:300],
            "model": str(src.get("model") or "").strip()[:160],
        }

    for key in ("embedding", "rerank"):
        src = data.get(key) if isinstance(data.get(key), dict) else {}
        base[key] = {
            "enabled": bool(src.get("enabled", False)),
            "baseUrl": str(src.get("baseUrl") or base[key]["baseUrl"]).strip()[:300],
            "apiKey": str(src.get("apiKey") or "").strip()[:300],
            "model": str(src.get("model") or base[key]["model"]).strip()[:160],
        }
    return base


def mask_memory_aux_config(cfg: Dict[str, Any]) -> Dict[str, Any]:
    """下发前端时掩码 API Key，同时保留 hasApiKey 标识便于回显与无损更新。"""
    out = copy.deepcopy(cfg)
    for section in ("extractModel", "recallModel", "embedding", "rerank"):
        node = out.get(section)
        if not isinstance(node, dict):
            continue
        raw_key = str(node.get("apiKey") or "").strip()
        node["hasApiKey"] = bool(raw_key)
        if len(raw_key) > 8:
            node["apiKeyMasked"] = f"{raw_key[:4]}****{raw_key[-4:]}"
        elif raw_key:
            node["apiKeyMasked"] = "****"
        else:
            node["apiKeyMasked"] = ""
        node["apiKey"] = ""
    return out


def merge_memory_aux_config(existing_raw: Any, patch: Dict[str, Any]) -> Dict[str, Any]:
    """合并更新用户辅助配置：前端未重填 apiKey（为空且未显式 clearApiKey）时保留原密钥。"""
    current = normalize_memory_aux_config(existing_raw)
    merged = copy.deepcopy(current)
    if "defaultRecallMode" in patch:
        m = str(patch.get("defaultRecallMode") or "").strip().lower()
        if m in RECALL_MODES:
            merged["defaultRecallMode"] = m
    for section in ("extractModel", "recallModel", "embedding", "rerank"):
        sub = patch.get(section)
        if not isinstance(sub, dict):
            continue
        cur_sub = merged[section]
        for k, v in sub.items():
            if k in ("apiKeyMasked", "hasApiKey", "clearApiKey"):
                continue
            if k == "apiKey":
                if sub.get("clearApiKey") is True:
                    cur_sub["apiKey"] = ""
                elif isinstance(v, str) and v.strip():
                    cur_sub["apiKey"] = v.strip()
            else:
                cur_sub[k] = v
        if sub.get("clearApiKey") is True:
            cur_sub["apiKey"] = ""
    return normalize_memory_aux_config(merged)


def normalize_custom_tables(raw_tables: Any) -> List[Dict[str, Any]]:
    if not isinstance(raw_tables, list) or not raw_tables:
        return default_custom_tables()
    cleaned: List[Dict[str, Any]] = []
    seen_ids: Set[str] = set()
    for idx, tbl in enumerate(raw_tables[:12]):
        if not isinstance(tbl, dict):
            continue
        tid = str(tbl.get("id") or f"tbl_{idx + 1}").strip()[:48]
        if not tid or tid in seen_ids:
            tid = f"tbl_{idx + 1}"
        seen_ids.add(tid)
        name = str(tbl.get("name") or f"自定义表 {idx + 1}").strip()[:60]
        raw_cols = tbl.get("columns")
        cols: List[Dict[str, str]] = []
        seen_ck: Set[str] = set()
        if isinstance(raw_cols, list):
            for cidx, col in enumerate(raw_cols[:10]):
                if isinstance(col, dict):
                    ck = str(col.get("key") or f"col_{cidx + 1}").strip()[:32]
                    cl = str(col.get("label") or ck).strip()[:40]
                else:
                    ck = f"col_{cidx + 1}"
                    cl = str(col).strip()[:40]
                if not ck or ck in seen_ck:
                    continue
                seen_ck.add(ck)
                cols.append({"key": ck, "label": cl or ck})
        if not cols:
            cols = [{"key": "name", "label": "名称"}, {"key": "detail", "label": "内容"}]
        col_keys = [c["key"] for c in cols]
        raw_rows = tbl.get("rows") if isinstance(tbl.get("rows"), list) else []
        rows: List[Dict[str, Any]] = []
        for ridx, row in enumerate(raw_rows[:120]):
            if not isinstance(row, dict):
                continue
            rid = str(row.get("id") or f"r_{tid}_{ridx + 1}").strip()[:48]
            raw_cells = row.get("cells") if isinstance(row.get("cells"), dict) else row
            cells = {
                ck: str(raw_cells.get(ck) or "").strip()[:320]
                for ck in col_keys
            }
            if not any(cells.values()):
                continue
            rows.append(
                {
                    "id": rid,
                    "locked": bool(row.get("locked", False)),
                    "sourceSeq": _clamp_int(row.get("sourceSeq"), 0, 0, 1000000),
                    "cells": cells,
                }
            )
        inject_mode = str(tbl.get("injectMode") or "dynamic").strip().lower()
        if inject_mode not in ("static", "dynamic"):
            inject_mode = "dynamic"
        cleaned.append(
            {
                "id": tid,
                "name": name,
                "description": str(tbl.get("description") or "").strip()[:240],
                "enabled": tbl.get("enabled") is not False,
                "injectMode": inject_mode,
                "updateInterval": _clamp_int(tbl.get("updateInterval"), 0, 0, 20),
                "maxSendRows": _clamp_int(tbl.get("maxSendRows"), 20, 0, 120),
                "columns": cols,
                "rows": rows,
            }
        )
    return cleaned if cleaned else default_custom_tables()


def default_memory_db_config(default_recall_mode: str = "hybrid") -> Dict[str, Any]:
    mode = default_recall_mode if default_recall_mode in RECALL_MODES else "hybrid"
    return {
        # ── 奶·数据库 II 仪表盘核心开关 ──
        "masterEnabled": True,  # 启用数据库接管总开关（关闭时暂停填表与注入但保留全部配置）
        "autoExtract": False,  # 自动更新表格与纪要
        "silentMode": False,  # 静默模式（不再弹窗提示，异常仅写入运行日志）
        "showStatusHud": True,  # 状态悬浮提示/桌宠反馈
        "showRealWorkDetail": False,  # 显示真实工作内容（具体填表名/召回进度）
        "zeroTkMode": False,  # 0TK 占用模式（开启后纪要与状态表尽量零占用原文上下文）
        "streamFill": True,  # 开启辅助模型流式输出
        "plotAdvanceEnabled": True,  # 启用剧情推进（记忆召回）
        # ── 填表模式与存储引擎 ──
        "recallMode": mode,
        "storageEngine": "json",  # json | sqlite（导入带 DDL 模板如 Aphrodite 自动切 sqlite）
        "extractInterval": 2,  # 每 N 轮 AI 回复提取一次
        "skipLatestTurns": 1,  # 跳过最新 N 轮防重 Roll
        "batchTurns": 3,  # 单批最多合并提取轮数
        "contextDepth": 6,  # 填表时参考的上下文楼层深度
        "recallTopK": 20,
        "classicKeepRecent": 15,
        "hybridMinScore": 0.18,
        "hybridMmrLambda": 0.78,
        "crossfireThreshold": 200,
        "crossfireRecentKeep": 50,
        # ── 上下文压缩与导演插件协同 ──
        "compactContextEnabled": False,  # 紧凑上下文压缩模式
        "compactKeepRecentMessages": 10,  # 紧凑模式保留最近完整正文消息条数
        "reservePluginTokens": 0,  # 为导演/沙盒插件预留上下文 Token 空间
        # ── 剧情推进与数据隔离 ──
        "plotAdvancePrompt": "",  # 可选：自定义剧情推进/节奏规划指导词
        "plotAdvanceDepth": 2,
        "isolationTag": "",  # 数据隔离标识（如 Aphrodite -> [ACU-Aphrodite]）
        # ── 数据与表格存储 ──
        "macroSummary": "",
        "lastExtractedSeq": 0,
        "extractTagsInclude": [],  # 可选：仅提取包裹标签内正文（如 ["content", "maintext"]）
        "extractTagsExclude": [],  # 可选：额外排除标签
        "customTables": default_custom_tables(),
        "acuTemplateName": "",  # 当前加载的奶·数据库模板名
        "acuSheets": {},  # 完整 ACU chatSheets v2 字典（含 mate + sheet_*）
        "runtimeLogs": [],  # 最近 80 条运行日志 [{ts, level, stage, message}]
        "lastRecallMeta": {},
    }


def append_memory_runtime_log(
    config: Dict[str, Any],
    *,
    level: str = "info",
    stage: str = "system",
    message: str = "",
) -> None:
    """向会话记忆库运行日志追加一条记录（最多保留最近 80 条，供仪表盘与高级工具展示）。"""
    from datetime import datetime, timezone

    msg = str(message or "").strip()[:500]
    if not msg:
        return
    lv = str(level or "info").strip().lower()
    if lv not in ("info", "warn", "error"):
        lv = "info"
    logs = config.get("runtimeLogs")
    if not isinstance(logs, list):
        logs = []
    logs.append(
        {
            "ts": datetime.now(timezone.utc).isoformat(),
            "level": lv,
            "stage": str(stage or "system")[:32],
            "message": msg,
        }
    )
    config["runtimeLogs"] = logs[-80:]


def normalize_memory_db_config(
    raw: Any,
    *,
    default_recall_mode: str = "hybrid",
) -> Dict[str, Any]:
    from .acu_sheets import is_acu_chat_sheets_json, normalize_acu_chat_sheets

    data = _safe_json_loads(raw, {})
    base = default_memory_db_config(default_recall_mode=default_recall_mode)
    if not data:
        return base
    base["masterEnabled"] = data.get("masterEnabled") is not False
    base["autoExtract"] = bool(data.get("autoExtract", False))
    base["silentMode"] = bool(data.get("silentMode", False))
    base["showStatusHud"] = data.get("showStatusHud") is not False
    base["showRealWorkDetail"] = bool(data.get("showRealWorkDetail", False))
    base["zeroTkMode"] = bool(data.get("zeroTkMode", False))
    base["streamFill"] = data.get("streamFill") is not False
    base["plotAdvanceEnabled"] = data.get("plotAdvanceEnabled") is not False

    mode = str(data.get("recallMode") or base["recallMode"]).strip().lower()
    base["recallMode"] = mode if mode in RECALL_MODES else base["recallMode"]
    eng = str(data.get("storageEngine") or "json").strip().lower()
    base["storageEngine"] = eng if eng in ("json", "sqlite") else "json"
    base["extractInterval"] = _clamp_int(data.get("extractInterval"), 2, 1, 20)
    base["skipLatestTurns"] = _clamp_int(data.get("skipLatestTurns"), 1, 0, 5)
    base["batchTurns"] = _clamp_int(data.get("batchTurns"), 3, 1, 10)
    base["contextDepth"] = _clamp_int(data.get("contextDepth"), 6, 1, 40)
    base["recallTopK"] = _clamp_int(data.get("recallTopK"), 20, 5, 40)
    base["classicKeepRecent"] = _clamp_int(data.get("classicKeepRecent"), 15, 5, 40)
    base["hybridMinScore"] = round(_clamp_float(data.get("hybridMinScore"), 0.18, 0.0, 0.9), 3)
    base["hybridMmrLambda"] = round(_clamp_float(data.get("hybridMmrLambda"), 0.78, 0.2, 1.0), 3)
    base["crossfireThreshold"] = _clamp_int(data.get("crossfireThreshold"), 200, 30, 1000)
    base["crossfireRecentKeep"] = _clamp_int(data.get("crossfireRecentKeep"), 50, 10, 120)
    base["compactContextEnabled"] = bool(data.get("compactContextEnabled", False))
    base["compactKeepRecentMessages"] = _clamp_int(data.get("compactKeepRecentMessages"), 10, 0, 60)
    base["reservePluginTokens"] = _clamp_int(data.get("reservePluginTokens"), 0, 0, 64000)
    base["plotAdvancePrompt"] = str(data.get("plotAdvancePrompt") or "").strip()[:4000]
    base["plotAdvanceDepth"] = _clamp_int(data.get("plotAdvanceDepth"), 2, 0, 10)
    base["isolationTag"] = re.sub(r"[^a-zA-Z0-9_\-\u4e00-\u9fff]", "", str(data.get("isolationTag") or "").strip())[:32]
    base["macroSummary"] = str(data.get("macroSummary") or "").strip()[:8000]
    base["lastExtractedSeq"] = _clamp_int(data.get("lastExtractedSeq"), 0, 0, 10000000)
    base["acuTemplateName"] = str(data.get("acuTemplateName") or "").strip()[:120]

    for tag_key in ("extractTagsInclude", "extractTagsExclude"):
        raw_tags = data.get(tag_key)
        if isinstance(raw_tags, str):
            raw_tags = [x.strip() for x in raw_tags.replace("，", ",").split(",")]
        if isinstance(raw_tags, list):
            base[tag_key] = [
                re.sub(r"[^a-zA-Z0-9_\-\u4e00-\u9fff]", "", str(t or "").strip())[:32]
                for t in raw_tags[:12]
                if str(t or "").strip()
            ]
    base["customTables"] = normalize_custom_tables(data.get("customTables"))
    raw_acu = data.get("acuSheets")
    if isinstance(raw_acu, dict) and is_acu_chat_sheets_json(raw_acu):
        base["acuSheets"] = normalize_acu_chat_sheets(raw_acu)
    raw_logs = data.get("runtimeLogs")
    if isinstance(raw_logs, list):
        clean_logs = []
        for item in raw_logs[-80:]:
            if isinstance(item, dict) and item.get("message"):
                clean_logs.append(
                    {
                        "ts": str(item.get("ts") or "")[:40],
                        "level": str(item.get("level") or "info")[:12],
                        "stage": str(item.get("stage") or "system")[:32],
                        "message": str(item.get("message") or "")[:500],
                    }
                )
        base["runtimeLogs"] = clean_logs
    if isinstance(data.get("lastRecallMeta"), dict):
        base["lastRecallMeta"] = copy.deepcopy(data["lastRecallMeta"])
    return base


def clean_story_text_for_extraction(
    text: str,
    *,
    include_tags: Sequence[str] = (),
    exclude_tags: Sequence[str] = (),
) -> str:
    """提纯对话正文：默认剥离思维链、状态栏与系统块；可选按标签提取/排除。"""
    cleaned = str(text or "")
    cleaned = _THINK_RE.sub("", cleaned)
    cleaned = _UNCLOSED_THINK_RE.sub("", cleaned)
    cleaned = _NOISE_TAG_RE.sub("", cleaned)

    for tag in exclude_tags:
        safe_tag = re.escape(str(tag or "").strip())
        if safe_tag:
            cleaned = re.sub(
                rf"<{safe_tag}\b[^>]*>[\s\S]*?</{safe_tag}\s*>",
                "",
                cleaned,
                flags=re.IGNORECASE,
            )

    if include_tags:
        extracted_parts: List[str] = []
        for tag in include_tags:
            safe_tag = re.escape(str(tag or "").strip())
            if not safe_tag:
                continue
            for m in re.finditer(
                rf"<{safe_tag}\b[^>]*>([\s\S]*?)</{safe_tag}\s*>",
                cleaned,
                flags=re.IGNORECASE,
            ):
                part = m.group(1).strip()
                if part:
                    extracted_parts.append(part)
        if extracted_parts:
            cleaned = "\n".join(extracted_parts)

    cleaned = _HTML_TAG_RE.sub(" ", cleaned)
    cleaned = re.sub(r"\n{3,}", "\n\n", cleaned).strip()
    return cleaned


def _extract_terms(text: str) -> Counter:
    """中英混合词元提取（英文词 + 中文单字/双字/三字 n-gram），用于 BM25 与实体/概念重叠。"""
    counts: Counter = Counter()
    for token in _TERM_RE.findall(str(text or "").lower()):
        if token.isascii():
            counts[token] += 1
        else:
            n = len(token)
            if n == 1:
                counts[token] += 1
            else:
                if n <= 6:
                    counts[token] += 1
                for i in range(n - 1):
                    counts[token[i : i + 2]] += 1
                if n >= 3:
                    for i in range(n - 2):
                        counts[token[i : i + 3]] += 1
    return counts


def _normalize_tag_list(raw: Any, limit: int = 16) -> List[str]:
    if isinstance(raw, str):
        try:
            parsed = json.loads(raw)
            raw = parsed if isinstance(parsed, list) else [x.strip() for x in raw.replace("，", ",").split(",")]
        except Exception:
            raw = [x.strip() for x in raw.replace("，", ",").split(",")]
    if not isinstance(raw, list):
        return []
    out: List[str] = []
    seen: Set[str] = set()
    for item in raw:
        s = str(item or "").strip()[:48]
        if s and s.lower() not in seen:
            seen.add(s.lower())
            out.append(s)
        if len(out) >= limit:
            break
    return out


def serialize_memory_entry(row: Any) -> Dict[str, Any]:
    """将 ChatMemoryEntry ORM 对象或字典统一序列化为结构化字典。"""
    if isinstance(row, dict):
        return {
            "id": str(row.get("id") or ""),
            "worldlineId": str(row.get("worldlineId") or row.get("worldline_id") or "wl_main"),
            "entryIndex": int(row.get("entryIndex") or row.get("entry_index") or 1),
            "sourceStartSeq": int(row.get("sourceStartSeq") or row.get("source_start_seq") or 0),
            "sourceEndSeq": int(row.get("sourceEndSeq") or row.get("source_end_seq") or 0),
            "title": str(row.get("title") or "剧情纪要").strip()[:160],
            "summary": str(row.get("summary") or "").strip(),
            "recallTags": _normalize_tag_list(row.get("recallTags") or row.get("recall_tags_json") or []),
            "entities": _normalize_tag_list(row.get("entities") or row.get("entities_json") or []),
            "importance": _clamp_int(row.get("importance"), 3, 1, 5),
            "locked": bool(row.get("locked", False)),
            "archivedInMacro": bool(row.get("archivedInMacro", row.get("archived_in_macro", False))),
            "hasEmbedding": bool(row.get("hasEmbedding") or row.get("embedding_json")),
            "embeddingModel": str(row.get("embeddingModel") or row.get("embedding_model") or ""),
        }
    return {
        "id": row.id,
        "worldlineId": row.worldline_id or "wl_main",
        "entryIndex": int(row.entry_index or 1),
        "sourceStartSeq": int(row.source_start_seq or 0),
        "sourceEndSeq": int(row.source_end_seq or 0),
        "title": (row.title or "剧情纪要").strip(),
        "summary": (row.summary or "").strip(),
        "recallTags": _normalize_tag_list(row.recall_tags_json),
        "entities": _normalize_tag_list(row.entities_json),
        "importance": _clamp_int(row.importance, 3, 1, 5),
        "locked": bool(row.locked),
        "archivedInMacro": bool(row.archived_in_macro),
        "hasEmbedding": bool((row.embedding_json or "").strip()),
        "embeddingModel": row.embedding_model or "",
        "updatedAt": row.updated_at.isoformat() if getattr(row, "updated_at", None) else "",
    }


def _strip_tag_prefix(tag: str) -> str:
    """将「人物:卡蜜拉」「地点：钟楼」拆出纯核心词「卡蜜拉」「钟楼」。"""
    cleaned = str(tag or "").strip()
    if ":" in cleaned:
        cleaned = cleaned.split(":", 1)[1].strip()
    elif "：" in cleaned:
        cleaned = cleaned.split("：", 1)[1].strip()
    return cleaned


def _jaccard_terms(a: Set[str], b: Set[str]) -> float:
    if not a or not b:
        return 0.0
    inter = len(a & b)
    if inter == 0:
        return 0.0
    return inter / float(len(a | b))


def recall_entries_hybrid(
    entries: List[Dict[str, Any]],
    query_text: str,
    *,
    top_k: int = 20,
    min_score: float = 0.18,
    mmr_lambda: float = 0.78,
) -> Tuple[List[Dict[str, Any]], List[Dict[str, Any]]]:
    """混合算法召回（纯本地零 API 费用）：
    5 路融合打分：
      1) 实体精确/子串命中（entities + 去掉前缀的 recallTags）
      2) BM25/IDF 词面检索（title + summary + recallTags）
      3) 概念/线索标签匹配（recallTags 整体与词元重叠）
      4) 事件共现图谱 1 跳扩散（与高分直击纪要共享核心实体/线索的因果关联纪要自动提权）
      5) 重要度(1~5) + 温和时效先验
    经相关性最低门槛过滤 + MMR 多样性去重后，返回按时间序排列的选中纪要及打分明细。
    """
    valid = [e for e in entries if (e.get("summary") or "").strip()]
    if not valid:
        return [], []
    if len(valid) <= top_k:
        ordered = sorted(valid, key=lambda x: (x.get("entryIndex", 0), x.get("sourceEndSeq", 0)))
        hits = [
            {
                "id": e["id"],
                "entryIndex": e["entryIndex"],
                "title": e["title"],
                "score": 1.0,
                "reason": "纪要总数未超上限，全部保留",
            }
            for e in ordered
        ]
        return ordered, hits

    query_lower = str(query_text or "").lower()
    q_terms = _extract_terms(query_lower)
    q_term_set = set(q_terms.keys())
    n_docs = len(valid)

    doc_terms_list: List[Counter] = []
    doc_term_sets: List[Set[str]] = []
    doc_entities: List[Set[str]] = []
    doc_tags: List[List[str]] = []
    df: Counter = Counter()

    for e in valid:
        tags = _normalize_tag_list(e.get("recallTags") or [])
        ents = _normalize_tag_list(e.get("entities") or [])
        tag_cores = [_strip_tag_prefix(t) for t in tags]
        ent_set = {x.lower() for x in [*ents, *tag_cores] if len(x.strip()) >= 2}
        full_text = f"{e.get('title', '')} {e.get('summary', '')} {' '.join(tags)} {' '.join(ents)}"
        t_counts = _extract_terms(full_text)
        t_set = set(t_counts.keys())
        doc_terms_list.append(t_counts)
        doc_term_sets.append(t_set)
        doc_entities.append(ent_set)
        doc_tags.append(tags)
        for t in t_set:
            df[t] += 1

    avgdl = max(1.0, sum(sum(c.values()) for c in doc_terms_list) / float(n_docs))
    k1, b = 1.4, 0.75

    raw_bm25: List[float] = []
    entity_scores: List[float] = []
    concept_scores: List[float] = []
    prior_scores: List[float] = []

    for i, e in enumerate(valid):
        t_counts = doc_terms_list[i]
        dl = max(1, sum(t_counts.values()))
        # 1) BM25
        bm25 = 0.0
        for qt in q_term_set:
            tf = t_counts.get(qt, 0)
            if tf <= 0:
                continue
            idf = math.log(1.0 + (n_docs - df[qt] + 0.5) / (df[qt] + 0.5))
            bm25 += idf * (tf * (k1 + 1.0)) / (tf + k1 * (1.0 - b + b * dl / avgdl))
        raw_bm25.append(bm25)

        # 2) 实体精确命中
        ents = doc_entities[i]
        ent_hit = 0.0
        if ents and query_lower:
            hits_cnt = sum(1 for ent in ents if ent in query_lower)
            if hits_cnt > 0:
                ent_hit = min(1.0, 0.55 + 0.22 * (hits_cnt - 1))
        entity_scores.append(ent_hit)

        # 3) 召回标签概念重叠
        tags = doc_tags[i]
        c_score = 0.0
        if tags and q_term_set:
            tag_hits = 0.0
            for t in tags:
                core = _strip_tag_prefix(t).lower()
                if core and len(core) >= 2 and core in query_lower:
                    tag_hits += 1.0
                else:
                    tt = set(_extract_terms(core).keys())
                    if tt and (tt & q_term_set):
                        tag_hits += 0.5 * (len(tt & q_term_set) / float(len(tt)))
            c_score = min(1.0, tag_hits / max(1.0, min(3.0, len(tags) * 0.6)))
        concept_scores.append(c_score)

        # 4) 重要度 (1~5) + 温和时效先验
        imp = _clamp_int(e.get("importance"), 3, 1, 5) / 5.0
        recency = (i + 1) / float(n_docs)
        prior_scores.append(0.65 * imp + 0.35 * recency)

    max_bm25 = max(raw_bm25) if raw_bm25 else 0.0
    bm25_norm = [x / max_bm25 if max_bm25 > 0 else 0.0 for x in raw_bm25]

    # 基础相关性分（不含图谱扩散）
    base_rel: List[float] = [
        0.34 * entity_scores[i]
        + 0.32 * bm25_norm[i]
        + 0.22 * concept_scores[i]
        + 0.12 * prior_scores[i]
        for i in range(n_docs)
    ]

    # 5) 事件共现图谱 1 跳扩散：共享核心实体的关联事件获得因果扩散加权
    entity_to_docs: Dict[str, List[int]] = {}
    for i, ents in enumerate(doc_entities):
        for ent in ents:
            entity_to_docs.setdefault(ent, []).append(i)

    graph_boost = [0.0] * n_docs
    # 取基础分最高的种子节点向外扩散
    seed_order = sorted(range(n_docs), key=lambda idx: base_rel[idx], reverse=True)[: min(8, n_docs)]
    for seed in seed_order:
        seed_score = base_rel[seed]
        if seed_score < 0.22:
            continue
        for ent in doc_entities[seed]:
            neighbors = entity_to_docs.get(ent, [])
            # 过于高频的泛化词（如主角名出现在 >75% 纪要中）降低扩散权重防止刷屏
            if len(neighbors) > max(4, int(n_docs * 0.75)):
                continue
            for nb in neighbors:
                if nb == seed:
                    continue
                boost = seed_score * 0.36 / math.sqrt(max(1, len(neighbors) - 1))
                if boost > graph_boost[nb]:
                    graph_boost[nb] = boost

    final_scores = [min(1.0, base_rel[i] + graph_boost[i]) for i in range(n_docs)]

    # 相关性门槛过滤（若全部被筛掉则保底取最高分的若干条 + 最新 3 条避免失忆）
    candidate_indices = [i for i in range(n_docs) if final_scores[i] >= min_score]
    if len(candidate_indices) < min(4, n_docs):
        fallback_order = sorted(range(n_docs), key=lambda i: final_scores[i], reverse=True)
        candidate_indices = sorted(set(fallback_order[: min(top_k, max(6, top_k // 2))] + list(range(max(0, n_docs - 3), n_docs))))

    # MMR 多样性去重选择 Top-K
    selected_indices: List[int] = []
    remaining = set(candidate_indices)
    while remaining and len(selected_indices) < top_k:
        best_idx = -1
        best_mmr = -1e9
        for idx in remaining:
            rel = final_scores[idx]
            if not selected_indices:
                mmr_val = rel
            else:
                max_sim = max(
                    _jaccard_terms(doc_term_sets[idx], doc_term_sets[s])
                    for s in selected_indices
                )
                mmr_val = mmr_lambda * rel - (1.0 - mmr_lambda) * max_sim
            if mmr_val > best_mmr:
                best_mmr = mmr_val
                best_idx = idx
        if best_idx < 0:
            break
        selected_indices.append(best_idx)
        remaining.remove(best_idx)

    # 输出给正文模型前按剧情时间线（entryIndex）恢复先后顺序，确保因果通顺
    selected_indices.sort(key=lambda idx: (valid[idx].get("entryIndex", 0), valid[idx].get("sourceEndSeq", 0)))
    selected_entries = [valid[i] for i in selected_indices]
    hit_details = [
        {
            "id": valid[i]["id"],
            "entryIndex": valid[i]["entryIndex"],
            "title": valid[i]["title"],
            "score": round(final_scores[i], 3),
            "entity": round(entity_scores[i], 2),
            "bm25": round(bm25_norm[i], 2),
            "graph": round(graph_boost[i], 2),
            "reason": (
                "图谱因果扩散" if graph_boost[i] >= 0.12 and entity_scores[i] < 0.2
                else "实体+标签高相关" if entity_scores[i] >= 0.5
                else "多路混合召回"
            ),
        }
        for i in selected_indices
    ]
    return selected_entries, hit_details


def recall_entries_classic(
    entries: List[Dict[str, Any]],
    *,
    macro_summary: str = "",
    keep_recent: int = 15,
) -> Tuple[str, List[Dict[str, Any]], List[Dict[str, Any]]]:
    """经典表格模式（大小总结）：大总结 + 最近 keep_recent 条未归并纪要。"""
    valid = [e for e in entries if (e.get("summary") or "").strip()]
    unarchived = [e for e in valid if not e.get("archivedInMacro")]
    source = unarchived if unarchived else valid
    ordered = sorted(source, key=lambda x: (x.get("entryIndex", 0), x.get("sourceEndSeq", 0)))
    recent = ordered[-keep_recent:] if len(ordered) > keep_recent else ordered
    hits = [
        {
            "id": e["id"],
            "entryIndex": e["entryIndex"],
            "title": e["title"],
            "score": 1.0,
            "reason": "经典模式最近纪要",
        }
        for e in recent
    ]
    return macro_summary.strip(), recent, hits


def cosine_similarity(vec_a: Sequence[float], vec_b: Sequence[float]) -> float:
    if not vec_a or not vec_b or len(vec_a) != len(vec_b):
        return 0.0
    dot = 0.0
    na = 0.0
    nb = 0.0
    for a, b in zip(vec_a, vec_b):
        fa = float(a)
        fb = float(b)
        dot += fa * fb
        na += fa * fa
        nb += fb * fb
    denom = math.sqrt(na) * math.sqrt(nb)
    return dot / denom if denom > 1e-12 else 0.0


def format_memory_entries_for_prompt(
    entries: List[Dict[str, Any]],
    *,
    macro_summary: str = "",
    mode_label: str = "混合算法召回",
) -> str:
    """格式化纪要文本供正文模型注入：自动严格隐藏 recallTags，绝不污染正文上下文。"""
    sections: List[str] = []
    if macro_summary.strip():
        sections.append(f"【远期剧情大总结】\n{macro_summary.strip()}")
    if entries:
        lines: List[str] = []
        for e in entries:
            idx = e.get("entryIndex", 0)
            title = str(e.get("title") or "剧情纪要").strip()
            summary = str(e.get("summary") or "").strip()
            if not summary:
                continue
            seq_s = int(e.get("sourceStartSeq") or 0)
            seq_e = int(e.get("sourceEndSeq") or 0)
            span = f" (L{seq_s}-{seq_e})" if seq_s > 0 and seq_e >= seq_s else ""
            lines.append(f"- [#{idx}{span} {title}] {summary}")
        if lines:
            sections.append(f"【剧情纪要记忆（{mode_label} · 共 {len(lines)} 条）】\n" + "\n".join(lines))
    return "\n\n".join(sections)


def format_custom_tables_for_prompt(
    tables: List[Dict[str, Any]],
    *,
    inject_mode: str = "dynamic",
) -> str:
    """将自定义结构化记忆表渲染为紧凑 Markdown 表格块（按 static/dynamic 区分，保护 KV-Cache）。"""
    blocks: List[str] = []
    for tbl in tables:
        if not isinstance(tbl, dict) or tbl.get("enabled") is False:
            continue
        if str(tbl.get("injectMode") or "dynamic") != inject_mode:
            continue
        rows = tbl.get("rows") or []
        cols = tbl.get("columns") or []
        if not rows or not cols:
            continue
        name = str(tbl.get("name") or "记忆表").strip()
        col_headers = " | ".join(str(c.get("label") or c.get("key") or "") for c in cols)
        lines = [f"### {name}", f"| {col_headers} |", "| " + " | ".join("---" for _ in cols) + " |"]
        for row in rows:
            cells = row.get("cells") if isinstance(row.get("cells"), dict) else {}
            vals = [str(cells.get(c["key"]) or "-").replace("|", "/").replace("\n", " ") for c in cols]
            lines.append("| " + " | ".join(vals) + " |")
        blocks.append("\n".join(lines))
    if not blocks:
        return ""
    return "【结构化剧情档案表】\n" + "\n\n".join(blocks)


def build_extraction_prompt(
    *,
    char_name: str,
    user_name: str,
    dialogue_slice: List[Dict[str, Any]],
    existing_entries: List[Dict[str, Any]],
    custom_tables: List[Dict[str, Any]],
    include_recall_tags: bool = True,
    include_tags: Sequence[str] = (),
    exclude_tags: Sequence[str] = (),
) -> List[Dict[str, str]]:
    """构造后台填表 AI 的结构化提取 Prompt（一次性产出纪要 + 召回标签 + 多维表更新）。"""
    convo_lines: List[str] = []
    for item in dialogue_slice:
        role_label = user_name if item.get("role") == "user" else char_name
        seq = item.get("seq", 0)
        body = clean_story_text_for_extraction(
            item.get("content", ""),
            include_tags=include_tags,
            exclude_tags=exclude_tags,
        )
        if body:
            convo_lines.append(f"[楼层#{seq}] {role_label}：{body[:1600]}")

    recent_entries_text = "\n".join(
        f"- #{e['entryIndex']} [{e['title']}] {e['summary'][:160]}"
        for e in existing_entries[-8:]
    ) or "（尚无历史纪要）"

    table_specs: List[str] = []
    for tbl in custom_tables:
        if tbl.get("enabled") is False:
            continue
        max_rows = int(tbl.get("maxSendRows") or 0)
        rows = tbl.get("rows") or []
        shown = rows[-max_rows:] if max_rows > 0 and len(rows) > max_rows else rows
        col_desc = ", ".join(f"{c['key']}({c['label']})" for c in tbl.get("columns", []))
        row_json = json.dumps(
            [{"id": r["id"], "locked": bool(r.get("locked")), "cells": r.get("cells", {})} for r in shown],
            ensure_ascii=False,
        )
        truncated_note = f"（共 {len(rows)} 行，仅展示最后 {len(shown)} 行）" if len(shown) < len(rows) else ""
        table_specs.append(
            f"- 表ID `{tbl['id']}`《{tbl['name']}》{truncated_note}：列 [{col_desc}]；现有行：{row_json}"
        )

    tag_rule = (
        '"recallTags": ["人物:xxx", "地点:xxx", "物品:xxx", "线索:xxx"], '
        '"entities": ["人物或地点或核心实体名"], '
        if include_recall_tags
        else '"recallTags": [], "entities": ["核心实体名"], '
    )

    system_msg = (
        "你是墨屿酒馆的后台「剧情记忆数据库填表引擎」。请严格根据新增对话，提炼客观事实，绝不杜撰、不续写剧情。\n"
        "请只输出一个合法 JSON 对象（不要用 Markdown 说明包裹以外的多余废话），结构如下：\n"
        "{\n"
        '  "entries": [\n'
        "    {\n"
        '      "title": "6~18字事件短标题",\n'
        '      "summary": "60~180字精炼事件纪要，保留时间/地点/因果/人物关系变化/获得物品与约定",\n'
        f"      {tag_rule}"
        '      "importance": 3\n'
        "    }\n"
        "  ],\n"
        '  "tableUpdates": {\n'
        '    "表ID": {\n'
        '      "upsert": [{"id": "已有行id或留空新建", "cells": {"列key": "新值"}}],\n'
        '      "deleteIds": ["确实已失效且未锁定的旧行id"]\n'
        "    }\n"
        "  }\n"
        "}\n"
        "重要约束：\n"
        "1. importance 为 1~5 整数（1=日常过渡，3=正常剧情推进，5=重大转折/核心秘密/生死契约）。\n"
        "2. recallTags 请覆盖该事件的关键人物名/外号、地点、物品、冲突主题与伏笔词（4~10个）。\n"
        "3. locked=true 的表格行严禁修改或删除；无实质变动的表可省略。"
    )
    user_msg = (
        f"【最近已有纪要参考】\n{recent_entries_text}\n\n"
        f"【当前结构化表格】\n" + ("\n".join(table_specs) if table_specs else "（无启用表）") + "\n\n"
        f"【本次待提取的新增对话】\n" + "\n".join(convo_lines)
    )
    return [{"role": "system", "content": system_msg}, {"role": "user", "content": user_msg}]


def build_llm_logic_recall_prompt(
    *,
    candidates: List[Dict[str, Any]],
    user_input: str,
    recent_dialogue: str,
    top_k: int = 20,
) -> List[Dict[str, str]]:
    """构造 LLM 逻辑召回 / 交火二阶段精选 Prompt：只发送编码目录，不发送长正文。"""
    catalog_lines = [
        f"#{e['entryIndex']} [{e['title']}] {e['summary'][:120]}"
        for e in candidates
    ]
    sys_msg = (
        "你是剧情记忆逻辑召回引擎。请根据用户本轮发言与上轮剧情上下文，"
        "从下方纪要编码目录中挑选出对续写本轮剧情最有因果价值、人物关系依据、物品线索或未解伏笔关联的纪要。\n"
        f"最多选择 {top_k} 条。仅输出合法 JSON："
        '{"selectedIndices": [1, 5, 12], "reason": "简短说明挑选依据"}'
    )
    user_msg = (
        f"【上轮剧情上下文】\n{recent_dialogue[:1600]}\n\n"
        f"【本轮用户输入】\n{user_input[:1000]}\n\n"
        f"【纪要编码目录（共 {len(catalog_lines)} 条）】\n" + "\n".join(catalog_lines)
    )
    return [{"role": "system", "content": sys_msg}, {"role": "user", "content": user_msg}]


def build_tag_backfill_prompt(entries: List[Dict[str, Any]]) -> List[Dict[str, str]]:
    """旧对话切入混合算法模式时，仅基于已有纪要行数据批量补齐缺失的 recallTags 与 entities。"""
    lines = [
        f"#{e['entryIndex']} [{e['title']}] {e['summary']}"
        for e in entries
    ]
    sys_msg = (
        "请为下方每条剧情纪要生成用于本地检索的「召回标签(recallTags)」与「核心实体(entities)」。\n"
        "仅输出合法 JSON："
        '{"items": [{"entryIndex": 1, "recallTags": ["人物:xxx", "地点:xxx", "线索:xxx"], "entities": ["xxx"]}]}'
    )
    return [{"role": "system", "content": sys_msg}, {"role": "user", "content": "\n".join(lines)}]


def build_macro_summary_prompt(existing_macro: str, entries: List[Dict[str, Any]]) -> List[Dict[str, str]]:
    """经典表格模式：将较早纪要压缩归并进大总结。"""
    lines = [f"#{e['entryIndex']} [{e['title']}] {e['summary']}" for e in entries]
    sys_msg = (
        "你是剧情大总结编纂器。请将已有远期大总结与待归档的旧纪要合并为一段条理清晰的中文大总结（限 1200 字以内），"
        "完整保留主线推进、关键人物关系变化、重要道具归属与未解伏笔。直接输出大总结文本，不要客套。"
    )
    user_msg = f"【已有大总结】\n{existing_macro or '（无）'}\n\n【待归档旧纪要】\n" + "\n".join(lines)
    return [{"role": "system", "content": sys_msg}, {"role": "user", "content": user_msg}]


def extract_json_object_from_llm(raw_text: str) -> Optional[Dict[str, Any]]:
    """从模型输出中稳健剥离思维链与 Markdown 代码块并解析首个 JSON 对象。"""
    cleaned = _THINK_RE.sub("", str(raw_text or ""))
    cleaned = _UNCLOSED_THINK_RE.sub("", cleaned).strip()
    if not cleaned:
        return None
    for candidate in [
        *(m.group(1).strip() for m in _JSON_FENCE_RE.finditer(cleaned)),
        cleaned,
    ]:
        if not candidate:
            continue
        try:
            obj = json.loads(candidate)
            if isinstance(obj, dict):
                return obj
        except Exception:
            pass
        start = candidate.find("{")
        end = candidate.rfind("}")
        if start != -1 and end > start:
            try:
                obj = json.loads(candidate[start : end + 1])
                if isinstance(obj, dict):
                    return obj
            except Exception:
                pass
    return None


def apply_table_updates(
    custom_tables: List[Dict[str, Any]],
    table_updates: Dict[str, Any],
    *,
    source_seq: int = 0,
) -> List[Dict[str, Any]]:
    """将填表 AI 输出的增量更新安全合入多维表，严格保护 locked=True 行不被篡改或删除。"""
    tables = normalize_custom_tables(custom_tables)
    if not isinstance(table_updates, dict):
        return tables
    by_id = {t["id"]: t for t in tables}
    by_name = {t["name"]: t for t in tables}

    for key, patch in table_updates.items():
        if not isinstance(patch, dict):
            continue
        tbl = by_id.get(str(key)) or by_name.get(str(key))
        if tbl is None or tbl.get("enabled") is False:
            continue
        col_keys = [c["key"] for c in tbl["columns"]]
        rows: List[Dict[str, Any]] = tbl["rows"]
        row_map = {r["id"]: r for r in rows}

        delete_ids = {str(x).strip() for x in (patch.get("deleteIds") or []) if str(x).strip()}
        if delete_ids:
            rows[:] = [r for r in rows if r["id"] not in delete_ids or r.get("locked")]
            row_map = {r["id"]: r for r in rows}

        upserts = patch.get("upsert") if isinstance(patch.get("upsert"), list) else []
        first_col = col_keys[0] if col_keys else ""
        for item in upserts[:25]:
            if not isinstance(item, dict):
                continue
            raw_cells = item.get("cells") if isinstance(item.get("cells"), dict) else item
            new_cells = {ck: str(raw_cells.get(ck) or "").strip()[:320] for ck in col_keys}
            if not any(new_cells.values()):
                continue
            rid = str(item.get("id") or "").strip()
            target = row_map.get(rid) if rid else None
            # 若未带 id 但首列主键（如人物名/物品名）同名，自动归并避免重复行
            if target is None and first_col and new_cells.get(first_col):
                pk_val = new_cells[first_col].lower()
                target = next(
                    (r for r in rows if str(r.get("cells", {}).get(first_col) or "").strip().lower() == pk_val),
                    None,
                )
            if target is not None:
                if target.get("locked"):
                    continue
                for ck, val in new_cells.items():
                    if val:
                        target["cells"][ck] = val
                if source_seq > 0:
                    target["sourceSeq"] = source_seq
            else:
                new_id = f"r_{tbl['id']}_{len(rows) + 1}_{source_seq}"
                rec = {
                    "id": new_id[:48],
                    "locked": False,
                    "sourceSeq": source_seq,
                    "cells": new_cells,
                }
                rows.append(rec)
                row_map[rec["id"]] = rec
        if len(rows) > 120:
            locked_rows = [r for r in rows if r.get("locked")]
            unlocked_rows = [r for r in rows if not r.get("locked")]
            keep_n = max(0, 120 - len(locked_rows))
            rows[:] = locked_rows + unlocked_rows[-keep_n:]
    return tables


def build_offline_heuristic_entry(
    dialogue_slice: List[Dict[str, Any]],
    *,
    char_name: str,
    user_name: str,
    include_tags: Sequence[str] = (),
    exclude_tags: Sequence[str] = (),
) -> Optional[Dict[str, Any]]:
    """无 LLM 辅助模型或网络离线时的确定性本地压缩兜底：提炼高信息量事实句与标签。"""
    cleaned_msgs: List[Tuple[int, str, str]] = []
    for item in dialogue_slice:
        seq = int(item.get("seq") or 0)
        speaker = user_name if item.get("role") == "user" else char_name
        body = clean_story_text_for_extraction(
            item.get("content", ""),
            include_tags=include_tags,
            exclude_tags=exclude_tags,
        )
        if body:
            cleaned_msgs.append((seq, speaker, body))
    if not cleaned_msgs:
        return None

    scored_sents: List[Tuple[int, int, str, str]] = []
    for order_idx, (seq, speaker, body) in enumerate(cleaned_msgs):
        for sent in _SENTENCE_SPLIT_RE.findall(body):
            s = sent.strip()
            if 6 <= len(s) <= 180:
                fact_hits = len(_FACT_HINT_RE.findall(s))
                quote_bonus = 1 if ("「" in s or "“" in s or "『" in s) else 0
                scored_sents.append((fact_hits * 3 + quote_bonus, order_idx, speaker, s))

    if not scored_sents:
        first_s = cleaned_msgs[0][2][:120]
        summary_text = f"{cleaned_msgs[0][1]}：{first_s}"
    else:
        top = sorted(scored_sents, key=lambda x: (x[0], -x[1]), reverse=True)[:4]
        top.sort(key=lambda x: x[1])
        summary_text = " ".join(f"{spk}：{s}" for _, _, spk, s in top)[:420]

    seq_start = cleaned_msgs[0][0]
    seq_end = cleaned_msgs[-1][0]
    # 从高频实词抽取轻量本地召回标签
    all_body = " ".join(b for _, _, b in cleaned_msgs)
    quote_terms = re.findall(r"[「『《“]([^」』》”]{2,12})[」』》”]", all_body)
    entities = _normalize_tag_list([char_name, user_name, *quote_terms[:6]], limit=8)
    fact_words = list(dict.fromkeys(_FACT_HINT_RE.findall(all_body)))[:6]
    tags = _normalize_tag_list(
        [*(f"实体:{e}" for e in entities[:4]), *(f"线索:{w}" for w in fact_words[:4])],
        limit=10,
    )
    title = f"L{seq_start}-L{seq_end} 压缩剧情纪要" if seq_start else "压缩剧情纪要"
    return {
        "title": title[:160],
        "summary": summary_text,
        "recallTags": tags,
        "entities": entities,
        "importance": 3,
    }


def export_memory_checkpoint(
    *,
    chat_id: str,
    character_name: str,
    worldline_id: str,
    config: Dict[str, Any],
    entries: List[Dict[str, Any]],
) -> Dict[str, Any]:
    """导出完整记忆快照（Checkpoint），用于换卡、重开对话或跨会话无损数据搬家。"""
    return {
        "format": "moyu_tavern_memory_checkpoint_v1",
        "sourceChatId": chat_id,
        "characterName": character_name,
        "worldlineId": worldline_id,
        "config": {
            k: v
            for k, v in config.items()
            if k not in ("lastRecallMeta",)
        },
        "entries": [
            {
                "entryIndex": e["entryIndex"],
                "sourceStartSeq": e["sourceStartSeq"],
                "sourceEndSeq": e["sourceEndSeq"],
                "title": e["title"],
                "summary": e["summary"],
                "recallTags": e["recallTags"],
                "entities": e["entities"],
                "importance": e["importance"],
                "locked": e["locked"],
                "archivedInMacro": e["archivedInMacro"],
            }
            for e in entries
        ],
    }
