"""墨屿酒馆 · 奶·数据库 II（ACU chatSheets v2）模板引擎与隔离 SQLite SQL 模式执行器。

核心能力：
1. 完整兼容导入/导出奶·数据库 II / AutoCardUpdater (ACU) 标准 `chatSheets` v2 JSON（如 Aphrodite 24 表模板）；
2. 完整保留每张表的 `sourceData`（note / initNode / insertNode / updateNode / deleteNode / ddl）、
   `updateConfig`（updateFrequency / contextDepth / batchSize / skipFloors / groupId）、
   `exportConfig`（injectIntoWorldbook / entryPlacement 等）与 `mate` 元信息；
3. 真内存隔离 SQLite 执行器（SQL 模式）：自动解析 DDL 列名与中文表头映射，真实校验 `CHECK` / `NOT NULL` / `UNIQUE`
   约束，强制落实「写者分离」（LLM 禁止写 `updateFrequency == 0` 的派生表，仅允许酒馆助手脚本通过 `AutoCardUpdaterAPI` 写入）；
4. 完整支持 `AutoCardUpdaterAPI` 同构读写（`exportTableAsJson` / `insertRow` / `updateRow` / `deleteRow`）与 SQL 调试控制台；
5. 正文上下文注入严格尊重 `exportConfig.injectIntoWorldbook`，隐身派生表绝不泄漏给正文模型。
"""

from __future__ import annotations

import copy
import json
import re
import sqlite3
from typing import Any, Dict, Iterable, List, Optional, Sequence, Set, Tuple

_CREATE_TABLE_RE = re.compile(
    r"CREATE\s+TABLE\s+(?:IF\s+NOT\s+EXISTS\s+)?[`\"'\[]?([A-Za-z_][A-Za-z0-9_]*)[`\"'\]]?\s*\(([\s\S]*)\)\s*;?\s*$",
    re.IGNORECASE,
)
_SQL_FENCE_RE = re.compile(r"```(?:sql|sqlite|sqlite3)?\s*([\s\S]*?)```", re.IGNORECASE)
_FORBIDDEN_SQL_HEAD_RE = re.compile(
    r"^\s*(?:ATTACH|DETACH|PRAGMA|DROP|ALTER|VACUUM|REINDEX|CREATE|REPLACE\s+VIEW|EXPLAIN)\b",
    re.IGNORECASE,
)
_DML_TARGET_TABLE_RE = re.compile(
    r"^\s*(?:INSERT\s+(?:OR\s+[A-Z]+\s+)?INTO|UPDATE\s+(?:OR\s+[A-Z]+\s+)?|DELETE\s+FROM)\s+[`\"'\[]?([A-Za-z_][A-Za-z0-9_]*)[`\"'\]]?",
    re.IGNORECASE,
)
_COL_DEF_RE = re.compile(
    r"^\s*[`\"'\[]?([A-Za-z_][A-Za-z0-9_]*)[`\"'\]]?\s+([A-Za-z]+)?",
    re.IGNORECASE,
)
_TABLE_CONSTRAINT_HEAD_RE = re.compile(
    r"^\s*(?:PRIMARY\s+KEY|FOREIGN\s+KEY|UNIQUE|CHECK|CONSTRAINT)\b",
    re.IGNORECASE,
)


def is_acu_chat_sheets_json(data: Any) -> bool:
    """判断一份已解析 JSON 对象是否为奶·数据库 / ACU `chatSheets` 模板或数据快照。"""
    if not isinstance(data, dict):
        return False
    mate = data.get("mate")
    if isinstance(mate, dict) and str(mate.get("type") or "").strip().lower() == "chatsheets":
        return True
    sheet_hits = 0
    for k, v in data.items():
        if isinstance(k, str) and k.startswith("sheet_") and isinstance(v, dict):
            if isinstance(v.get("content"), list) and isinstance(v.get("name"), str):
                sheet_hits += 1
    return sheet_hits >= 1


def _clean_cell_value(val: Any) -> Any:
    if val is None:
        return ""
    if isinstance(val, bool):
        return "是" if val else "否"
    if isinstance(val, (int, float)):
        return val
    return str(val)


def normalize_acu_chat_sheets(raw: Any) -> Dict[str, Any]:
    """将任意 ACU `chatSheets` v2 模板或快照规范化为干净稳定的字典结构。"""
    if isinstance(raw, str):
        try:
            raw = json.loads(raw or "{}")
        except Exception:
            raw = {}
    if not isinstance(raw, dict):
        return {}

    raw_mate = raw.get("mate") if isinstance(raw.get("mate"), dict) else {}
    mate: Dict[str, Any] = {
        "type": "chatSheets",
        "version": int(raw_mate.get("version") or 2),
        "updateConfigUiSentinel": int(raw_mate.get("updateConfigUiSentinel") if raw_mate.get("updateConfigUiSentinel") is not None else -1),
    }
    if isinstance(raw_mate.get("globalInjectionConfig"), dict):
        mate["globalInjectionConfig"] = copy.deepcopy(raw_mate["globalInjectionConfig"])

    sheets_list: List[Tuple[int, str, Dict[str, Any]]] = []
    idx_fallback = 0
    for key, val in raw.items():
        if not isinstance(key, str) or not key.startswith("sheet_") or not isinstance(val, dict):
            continue
        uid = str(val.get("uid") or key).strip()[:80] or key
        name = str(val.get("name") or uid.replace("sheet_", "")).strip()[:80]
        if not name:
            continue
        try:
            order_no = int(val.get("orderNo") if val.get("orderNo") is not None else idx_fallback)
        except (TypeError, ValueError):
            order_no = idx_fallback
        idx_fallback += 1

        raw_sd = val.get("sourceData") if isinstance(val.get("sourceData"), dict) else {}
        source_data = {
            "note": str(raw_sd.get("note") or "")[:16000],
            "initNode": str(raw_sd.get("initNode") or "")[:6000],
            "insertNode": str(raw_sd.get("insertNode") or "")[:6000],
            "updateNode": str(raw_sd.get("updateNode") or "")[:6000],
            "deleteNode": str(raw_sd.get("deleteNode") or "")[:4000],
            "ddl": str(raw_sd.get("ddl") or "").strip()[:12000],
        }

        raw_uc = val.get("updateConfig") if isinstance(val.get("updateConfig"), dict) else {}
        def _uc_int(k: str, default: int = -1) -> int:
            try:
                return int(raw_uc.get(k) if raw_uc.get(k) is not None else default)
            except (TypeError, ValueError):
                return default

        update_config = {
            "uiSentinel": _uc_int("uiSentinel", -1),
            "contextDepth": _uc_int("contextDepth", -1),
            "updateFrequency": _uc_int("updateFrequency", -1),
            "batchSize": _uc_int("batchSize", -1),
            "skipFloors": _uc_int("skipFloors", -1),
            "groupId": _uc_int("groupId", -1),
        }

        raw_ec = val.get("exportConfig") if isinstance(val.get("exportConfig"), dict) else {}
        export_config = copy.deepcopy(raw_ec)
        export_config.setdefault("enabled", False)
        export_config.setdefault("splitByRow", False)
        export_config.setdefault("entryName", name)
        export_config.setdefault("entryType", "constant")
        if "injectIntoWorldbook" not in export_config:
            export_config["injectIntoWorldbook"] = True
        else:
            export_config["injectIntoWorldbook"] = bool(export_config["injectIntoWorldbook"])

        raw_content = val.get("content") if isinstance(val.get("content"), list) else []
        headers: List[str] = []
        if raw_content and isinstance(raw_content[0], list):
            headers = [str(c or "").strip() for c in raw_content[0]]
        if not headers:
            headers = ["row_id", "名称", "内容"]
        if headers[0].lower() != "row_id":
            headers = ["row_id", *headers]
            padded_rows = []
            for r_i, row in enumerate(raw_content[1:], 1):
                if isinstance(row, list):
                    padded_rows.append([str(r_i), *[_clean_cell_value(x) for x in row]])
            content_rows = padded_rows
        else:
            headers[0] = "row_id"
            content_rows = []
            for row in raw_content[1:]:
                if not isinstance(row, list):
                    continue
                if not any(str(x if x is not None else "").strip() for x in row):
                    continue
                norm_row = [_clean_cell_value(row[i] if i < len(row) else "") for i in range(len(headers))]
                content_rows.append(norm_row)

        sheet_obj: Dict[str, Any] = {
            "uid": uid,
            "name": name,
            "sourceData": source_data,
            "content": [headers, *content_rows[:300]],
            "updateConfig": update_config,
            "exportConfig": export_config,
            "orderNo": order_no,
        }
        sheets_list.append((order_no, uid, sheet_obj))

    if not sheets_list:
        return {}

    sheets_list.sort(key=lambda item: (item[0], item[1]))
    out: Dict[str, Any] = {"mate": mate}
    for _, uid, sheet_obj in sheets_list:
        out[uid] = sheet_obj
    return out


def build_default_acu_sheets_from_custom_tables(custom_tables: Sequence[Dict[str, Any]]) -> Dict[str, Any]:
    """当会话尚未导入专用 ACU 模板时，将原生自定义多维表实时投影为兼容 `chatSheets` v2 视图。"""
    out: Dict[str, Any] = {
        "mate": {
            "type": "chatSheets",
            "version": 2,
            "updateConfigUiSentinel": -1,
        }
    }
    for idx, tbl in enumerate(custom_tables or []):
        if not isinstance(tbl, dict):
            continue
        raw_id = re.sub(r"[^a-zA-Z0-9_]+", "_", str(tbl.get("id") or f"tbl_{idx}")).strip("_") or f"tbl_{idx}"
        uid = raw_id if raw_id.startswith("sheet_") else f"sheet_{raw_id}"
        name = str(tbl.get("name") or uid)[:80]
        cols = [c for c in (tbl.get("columns") or []) if isinstance(c, dict)]
        headers = ["row_id"] + [str(c.get("label") or c.get("key") or f"列{i}") for i, c in enumerate(cols, 1)]
        col_keys = [str(c.get("key") or f"col_{i}") for i, c in enumerate(cols, 1)]
        rows = []
        for r_i, row in enumerate(tbl.get("rows") or [], 1):
            if not isinstance(row, dict):
                continue
            vals = row.get("values") if isinstance(row.get("values"), dict) else {}
            rows.append([str(r_i)] + [str(vals.get(k, "") or "") for k in col_keys])
        out[uid] = {
            "uid": uid,
            "name": name,
            "sourceData": {
                "note": str(tbl.get("description") or ""),
                "initNode": "",
                "insertNode": "",
                "updateNode": "",
                "deleteNode": "",
                "ddl": "",
            },
            "content": [headers, *rows],
            "updateConfig": {
                "uiSentinel": -1,
                "contextDepth": -1,
                "updateFrequency": 0 if not tbl.get("enabled", True) else -1,
                "batchSize": -1,
                "skipFloors": -1,
                "groupId": -1,
            },
            "exportConfig": {
                "enabled": False,
                "entryName": name,
                "injectIntoWorldbook": bool(tbl.get("enabled", True)),
            },
            "orderNo": idx,
        }
    return out


def iter_sheets(sheets: Dict[str, Any]) -> List[Tuple[str, Dict[str, Any]]]:
    """按 orderNo 顺序返回全部 `(sheet_key, sheet_obj)` 列表。"""
    if not isinstance(sheets, dict):
        return []
    items: List[Tuple[int, str, Dict[str, Any]]] = []
    for k, v in sheets.items():
        if isinstance(k, str) and k.startswith("sheet_") and isinstance(v, dict):
            try:
                order_no = int(v.get("orderNo") if v.get("orderNo") is not None else 999)
            except (TypeError, ValueError):
                order_no = 999
            items.append((order_no, k, v))
    items.sort(key=lambda x: (x[0], x[1]))
    return [(k, v) for _, k, v in items]


def _split_ddl_column_defs(body: str) -> List[str]:
    """安全按顶层逗号拆分 CREATE TABLE 列定义，保留括号与单引号内逗号，并附带行尾注释。"""
    parts: List[str] = []
    buf: List[str] = []
    depth = 0
    in_sq = False
    in_dq = False
    in_comment = False
    i = 0
    n = len(body)
    while i < n:
        ch = body[i]
        nxt = body[i + 1] if i + 1 < n else ""
        if in_comment:
            buf.append(ch)
            if ch == "\n":
                in_comment = False
            i += 1
            continue
        if in_sq:
            buf.append(ch)
            if ch == "'" and nxt == "'":
                buf.append(nxt)
                i += 2
                continue
            if ch == "'":
                in_sq = False
            i += 1
            continue
        if in_dq:
            buf.append(ch)
            if ch == '"':
                in_dq = False
            i += 1
            continue
        if ch == "-" and nxt == "-":
            in_comment = True
            buf.append(ch)
            buf.append(nxt)
            i += 2
            continue
        if ch == "'":
            in_sq = True
            buf.append(ch)
            i += 1
            continue
        if ch == '"':
            in_dq = True
            buf.append(ch)
            i += 1
            continue
        if ch == "(":
            depth += 1
            buf.append(ch)
            i += 1
            continue
        if ch == ")":
            depth = max(0, depth - 1)
            buf.append(ch)
            i += 1
            continue
        if ch == "," and depth == 0:
            # 吸收同一行逗号后的 `-- 注释`（很多模板把注释写在逗号后！）
            j = i + 1
            comment_tail = ""
            while j < n and body[j] in (" ", "\t"):
                j += 1
            if j + 1 < n and body[j] == "-" and body[j + 1] == "-":
                nl = body.find("\n", j)
                if nl == -1:
                    comment_tail = body[j:]
                    i = n
                else:
                    comment_tail = body[j:nl]
                    i = nl + 1
            else:
                i += 1
            seg = ("".join(buf) + (" " + comment_tail if comment_tail else "")).strip()
            if seg:
                parts.append(seg)
            buf = []
            continue
        buf.append(ch)
        i += 1
    tail = "".join(buf).strip()
    if tail:
        parts.append(tail)
    return parts


def parse_ddl_schema(ddl: str, headers: Sequence[str], fallback_key: str = "tbl") -> Dict[str, Any]:
    """解析单张表的 DDL，得到 SQL 表名、列顺序、类型以及 SQL列名 <-> 中文表头 双向映射。"""
    clean_headers = [str(h or "").strip() for h in headers] if headers else ["row_id"]
    clean_ddl = (ddl or "").strip()
    m = _CREATE_TABLE_RE.search(clean_ddl) if clean_ddl else None

    if not m:
        # 无 DDL 时自动生成一个安全的 SQLite 视图结构
        safe_tbl = re.sub(r"[^a-zA-Z0-9_]+", "_", fallback_key.replace("sheet_", "")).strip("_") or "sheet_tbl"
        if safe_tbl[0].isdigit():
            safe_tbl = f"t_{safe_tbl}"
        sql_cols: List[str] = []
        col_types: Dict[str, str] = {}
        cn_to_sql: Dict[str, str] = {}
        sql_to_cn: Dict[str, str] = {}
        defs: List[str] = []
        for idx, h in enumerate(clean_headers):
            sc = "row_id" if idx == 0 else f"col_{idx}"
            sql_cols.append(sc)
            col_types[sc] = "INTEGER" if idx == 0 else "TEXT"
            cn_to_sql[h] = sc
            sql_to_cn[sc] = h
            defs.append(f'"{sc}" INTEGER PRIMARY KEY' if idx == 0 else f'"{sc}" TEXT')
        synth_ddl = f'CREATE TABLE "{safe_tbl}" ({", ".join(defs)});'
        return {
            "sqlTable": safe_tbl,
            "hasNativeDdl": False,
            "ddl": synth_ddl,
            "sqlCols": sql_cols,
            "colTypes": col_types,
            "headers": clean_headers,
            "cnToSql": cn_to_sql,
            "sqlToCn": sql_to_cn,
        }

    sql_table = m.group(1)
    body = m.group(2)
    # 剥离表体开头的单行注释（例如 `CREATE TABLE shijie ( -- 全局数据表\n  row_id ...`）
    body_lines = body.splitlines()
    if body_lines and body_lines[0].strip().startswith("--"):
        body = "\n".join(body_lines[1:])

    sql_cols = []
    col_types = {}
    col_comments: Dict[str, str] = {}
    for seg in _split_ddl_column_defs(body):
        # 去除段内前导注释行
        cleaned_lines = [ln for ln in seg.splitlines() if not ln.strip().startswith("--")]
        code_part = "\n".join(cleaned_lines).strip()
        if not code_part or _TABLE_CONSTRAINT_HEAD_RE.match(code_part):
            continue
        cm = _COL_DEF_RE.match(code_part)
        if not cm:
            continue
        cname = cm.group(1)
        ctype = (cm.group(2) or "TEXT").upper()
        sql_cols.append(cname)
        col_types[cname] = ctype
        cmt_m = re.search(r"--\s*(.+)$", seg, re.MULTILINE)
        if cmt_m:
            col_comments[cname] = cmt_m.group(1).strip()

    # 建立 SQL 列 <-> 中文表头 双向映射（优先按顺序精确对齐，同时支持注释别名匹配）
    cn_to_sql: Dict[str, str] = {}
    sql_to_cn: Dict[str, str] = {}
    for idx, sc in enumerate(sql_cols):
        if idx < len(clean_headers):
            cn = clean_headers[idx]
        else:
            cn = col_comments.get(sc, sc)
        cn_to_sql[cn] = sc
        sql_to_cn[sc] = cn
        # 也把注释中精简名称作为别称
        cmt = col_comments.get(sc, "")
        if cmt and cmt not in cn_to_sql:
            cn_to_sql[cmt] = sc
            short_cmt = re.split(r"[（(：:，,\s]", cmt, maxsplit=1)[0].strip()
            if short_cmt and short_cmt not in cn_to_sql:
                cn_to_sql[short_cmt] = sc

    return {
        "sqlTable": sql_table,
        "hasNativeDdl": True,
        "ddl": clean_ddl,
        "sqlCols": sql_cols,
        "colTypes": col_types,
        "headers": clean_headers,
        "cnToSql": cn_to_sql,
        "sqlToCn": sql_to_cn,
    }


def _coerce_value_for_sqlite(val: Any, col_type: str) -> Any:
    """将表格单元格值转换为 SQLite 列期望的原生类型（避免 INTEGER CHECK 因字符串比较失败）。"""
    if val is None:
        return None
    ctype = (col_type or "TEXT").upper()
    if isinstance(val, str):
        s = val.strip()
        if s.upper() == "NULL":
            return None
        if "INT" in ctype:
            if s == "":
                return 0
            try:
                return int(float(s))
            except ValueError:
                return s
        if any(t in ctype for t in ("REAL", "FLOA", "DOUB", "NUM")):
            if s == "":
                return 0.0
            try:
                return float(s)
            except ValueError:
                return s
        return val
    return val


def _cell_from_sqlite(val: Any) -> Any:
    if val is None:
        return ""
    return val


def _build_sqlite_workspace(
    sheets: Dict[str, Any],
) -> Tuple[sqlite3.Connection, Dict[str, Dict[str, Any]], Dict[str, str], List[str]]:
    """把全部 `chatSheets` 灌入隔离的内存 SQLite 数据库。

    返回 `(conn, schema_by_uid, sql_table_to_uid, init_errors)`。
    """
    conn = sqlite3.connect(":memory:")
    conn.row_factory = sqlite3.Row
    schema_by_uid: Dict[str, Dict[str, Any]] = {}
    sql_to_uid: Dict[str, str] = {}
    init_errors: List[str] = []

    for uid, sheet in iter_sheets(sheets):
        content = sheet.get("content") or []
        headers = content[0] if content and isinstance(content[0], list) else ["row_id"]
        ddl = str((sheet.get("sourceData") or {}).get("ddl") or "")
        schema = parse_ddl_schema(ddl, headers, fallback_key=uid)
        schema_by_uid[uid] = schema
        sql_to_uid[schema["sqlTable"].lower()] = uid

        try:
            conn.execute(schema["ddl"])
        except sqlite3.Error as exc:
            init_errors.append(f"建表 {sheet.get('name', uid)}({schema['sqlTable']}) 失败: {exc}")
            # 回退到无约束建表以便不阻断其他表读取
            fallback_schema = parse_ddl_schema("", headers, fallback_key=uid)
            fallback_schema["sqlTable"] = schema["sqlTable"]
            defs = [
                f'"{c}" INTEGER PRIMARY KEY' if i == 0 else f'"{c}" TEXT'
                for i, c in enumerate(schema["sqlCols"] or fallback_schema["sqlCols"])
            ]
            try:
                conn.execute(f'CREATE TABLE IF NOT EXISTS "{schema["sqlTable"]}" ({", ".join(defs)});')
            except sqlite3.Error:
                continue

        # 灌入现有行数据
        sql_cols = schema["sqlCols"]
        if not sql_cols:
            continue
        col_list = ", ".join(f'"{c}"' for c in sql_cols)
        placeholders = ", ".join("?" for _ in sql_cols)
        insert_sql = f'INSERT OR REPLACE INTO "{schema["sqlTable"]}" ({col_list}) VALUES ({placeholders})'
        for r_idx, row in enumerate(content[1:], 1):
            if not isinstance(row, list):
                continue
            vals = []
            for c_i, sc in enumerate(sql_cols):
                raw_v = row[c_i] if c_i < len(row) else None
                if c_i == 0 and (raw_v is None or str(raw_v).strip() == ""):
                    raw_v = r_idx
                # 可空列空串尽量视为空串，但在 GLOB/CHECK 允许 NULL 时如果原值为空且列含 prev_scene_time 兼容 NULL
                coerced = _coerce_value_for_sqlite(raw_v, schema["colTypes"].get(sc, "TEXT"))
                vals.append(coerced)
            try:
                conn.execute(insert_sql, vals)
            except sqlite3.Error:
                # 尝试将空串转为 NULL 再试一次（处理可空时间列 CHECK(x IS NULL OR x GLOB ...)）
                null_vals = [
                    None if (c_i > 0 and isinstance(v, str) and v == "") else v
                    for c_i, v in enumerate(vals)
                ]
                try:
                    conn.execute(insert_sql, null_vals)
                except sqlite3.Error as exc2:
                    init_errors.append(f"灌入 {sheet.get('name', uid)} 第{r_idx}行跳过: {exc2}")

    conn.commit()
    return conn, schema_by_uid, sql_to_uid, init_errors


def _sync_sqlite_back_to_sheets(
    conn: sqlite3.Connection,
    sheets: Dict[str, Any],
    schema_by_uid: Dict[str, Dict[str, Any]],
    only_uids: Optional[Set[str]] = None,
) -> Dict[str, Any]:
    """将内存 SQLite 中各表的最新数据回写进 `chatSheets` 字典。"""
    updated = copy.deepcopy(sheets)
    for uid, sheet in iter_sheets(updated):
        if only_uids is not None and uid not in only_uids:
            continue
        schema = schema_by_uid.get(uid)
        if not schema or not schema["sqlCols"]:
            continue
        sql_table = schema["sqlTable"]
        sql_cols = schema["sqlCols"]
        order_col = sql_cols[0]
        select_cols = ", ".join(f'"{c}"' for c in sql_cols)
        try:
            cur = conn.execute(f'SELECT {select_cols} FROM "{sql_table}" ORDER BY "{order_col}" ASC')
            db_rows = cur.fetchall()
        except sqlite3.Error:
            continue
        headers = list(sheet.get("content", [schema["headers"]])[0])
        new_content: List[List[Any]] = [headers]
        for r in db_rows:
            row_vals: List[Any] = []
            for idx in range(len(headers)):
                if idx < len(sql_cols):
                    row_vals.append(_cell_from_sqlite(r[idx]))
                else:
                    row_vals.append("")
            new_content.append(row_vals)
        updated[uid]["content"] = new_content
    return updated


def validate_acu_sheets_ddl(sheets: Dict[str, Any]) -> Dict[str, Any]:
    """全面检验当前 `chatSheets` 模板对 SQLite SQL 模式的适配度。"""
    all_sheets = iter_sheets(sheets)
    if not all_sheets:
        return {
            "ready": False,
            "totalTables": 0,
            "ddlTables": 0,
            "validDdlTables": 0,
            "scriptManagedTables": 0,
            "hiddenTables": 0,
            "errors": [],
        }

    ddl_tables = 0
    valid_ddl = 0
    script_managed = 0
    hidden_tables = 0
    errors: List[str] = []

    conn = sqlite3.connect(":memory:")
    try:
        for uid, sheet in all_sheets:
            uc = sheet.get("updateConfig") or {}
            ec = sheet.get("exportConfig") or {}
            if int(uc.get("updateFrequency", -1)) == 0:
                script_managed += 1
            if ec.get("injectIntoWorldbook") is False:
                hidden_tables += 1
            ddl = str((sheet.get("sourceData") or {}).get("ddl") or "").strip()
            if ddl:
                ddl_tables += 1
                try:
                    conn.execute(ddl)
                    valid_ddl += 1
                except sqlite3.Error as exc:
                    errors.append(f"{sheet.get('name', uid)}: {exc}")
    finally:
        conn.close()

    return {
        "ready": ddl_tables > 0 and valid_ddl == ddl_tables and not errors,
        "totalTables": len(all_sheets),
        "ddlTables": ddl_tables,
        "validDdlTables": valid_ddl,
        "scriptManagedTables": script_managed,
        "hiddenTables": hidden_tables,
        "errors": errors[:20],
    }


def find_sheet_by_identifier(sheets: Dict[str, Any], table_name: str) -> Optional[Tuple[str, Dict[str, Any]]]:
    """按中文表名、sheetKey (`sheet_xxx`) 或 DDL 英文表名精准查找目标表。"""
    target = str(table_name or "").strip()
    if not target or not isinstance(sheets, dict):
        return None
    low = target.lower()
    for uid, sheet in iter_sheets(sheets):
        if uid == target or uid.lower() == low:
            return uid, sheet
        if str(sheet.get("name") or "").strip() == target:
            return uid, sheet
    for uid, sheet in iter_sheets(sheets):
        ddl = str((sheet.get("sourceData") or {}).get("ddl") or "")
        m = _CREATE_TABLE_RE.search(ddl)
        if m and m.group(1).lower() == low:
            return uid, sheet
        if uid.replace("sheet_", "").lower() == low:
            return uid, sheet
    return None


def apply_acu_row_mutation(
    sheets: Dict[str, Any],
    *,
    table_name: str,
    op: str,
    row_index: Optional[int] = None,
    data: Any = None,
    enforce_sqlite: bool = True,
) -> Dict[str, Any]:
    """执行单行增/改/删（完全兼容 `AutoCardUpdaterAPI.insertRow / updateRow / deleteRow` 语义）。

    - `row_index` 为 1-based `content` 下标（1 表示第 1 条数据行 `content[1]`）；
    - `data` 支持 `{ 中文列名: 值 }`、`{ sql列名: 值 }` 或列值列表；
    - 返回 `{ ok, rowIndex, sheets, tableUid, tableName, error }`。
    """
    found = find_sheet_by_identifier(sheets, table_name)
    if found is None:
        return {"ok": False, "rowIndex": -1, "sheets": sheets, "error": f"未找到表格：{table_name}"}
    uid, sheet = found
    content = sheet.get("content") or []
    headers = list(content[0]) if content else ["row_id"]
    rows = [list(r) for r in content[1:]] if len(content) > 1 else []
    schema = parse_ddl_schema(str((sheet.get("sourceData") or {}).get("ddl") or ""), headers, fallback_key=uid)
    op_clean = str(op or "").strip().lower()

    def _map_data_to_row(base_row: List[Any], payload: Any, fallback_row_id: int) -> List[Any]:
        out_row = [base_row[i] if i < len(base_row) else "" for i in range(len(headers))]
        if isinstance(payload, list):
            if len(payload) == len(headers):
                for i, v in enumerate(payload):
                    out_row[i] = _clean_cell_value(v)
            elif len(payload) == len(headers) - 1:
                for i, v in enumerate(payload):
                    out_row[i + 1] = _clean_cell_value(v)
        elif isinstance(payload, dict):
            header_idx = {h: i for i, h in enumerate(headers)}
            sql_idx = {sc.lower(): i for i, sc in enumerate(schema["sqlCols"]) if i < len(headers)}
            for k, v in payload.items():
                ks = str(k or "").strip()
                if ks in header_idx:
                    out_row[header_idx[ks]] = _clean_cell_value(v)
                elif ks.lower() in sql_idx:
                    out_row[sql_idx[ks.lower()]] = _clean_cell_value(v)
                elif ks in schema["cnToSql"]:
                    sc = schema["cnToSql"][ks].lower()
                    if sc in sql_idx:
                        out_row[sql_idx[sc]] = _clean_cell_value(v)
                elif ks.isdigit():
                    idx_n = int(ks)
                    if 0 <= idx_n < len(headers):
                        out_row[idx_n] = _clean_cell_value(v)
        if str(out_row[0]).strip() == "":
            out_row[0] = fallback_row_id
        return out_row

    next_sheets = copy.deepcopy(sheets)
    target_row_index = -1

    if op_clean == "insert":
        max_id = 0
        for r in rows:
            try:
                max_id = max(max_id, int(float(r[0])))
            except Exception:
                pass
        new_id = max_id + 1
        new_row = _map_data_to_row(["" for _ in headers], data, new_id)
        rows.append(new_row)
        target_row_index = len(rows)
    elif op_clean == "update":
        if row_index is None or row_index < 1 or row_index > len(rows):
            return {
                "ok": False,
                "rowIndex": -1,
                "sheets": sheets,
                "error": f"行号越界：rowIndex={row_index}（当前共 {len(rows)} 行）",
            }
        existing = rows[row_index - 1]
        rows[row_index - 1] = _map_data_to_row(existing, data, row_index)
        target_row_index = row_index
    elif op_clean == "delete":
        if row_index is None or row_index < 1 or row_index > len(rows):
            return {
                "ok": False,
                "rowIndex": -1,
                "sheets": sheets,
                "error": f"删除行号越界：rowIndex={row_index}（当前共 {len(rows)} 行）",
            }
        rows.pop(row_index - 1)
        target_row_index = row_index
    else:
        return {"ok": False, "rowIndex": -1, "sheets": sheets, "error": f"不支持的行操作：{op}"}

    next_sheets[uid]["content"] = [headers, *rows]

    # 如果启用了 SQLite 校验且该表带有原生 DDL，做一次真实约束校验（不合法则拒绝并给出明确原因）
    if enforce_sqlite and schema["hasNativeDdl"]:
        conn = sqlite3.connect(":memory:")
        try:
            conn.execute(schema["ddl"])
            sql_cols = schema["sqlCols"]
            col_list = ", ".join(f'"{c}"' for c in sql_cols)
            placeholders = ", ".join("?" for _ in sql_cols)
            ins_sql = f'INSERT INTO "{schema["sqlTable"]}" ({col_list}) VALUES ({placeholders})'
            for r_i, row in enumerate(rows, 1):
                vals = []
                for c_i, sc in enumerate(sql_cols):
                    raw_v = row[c_i] if c_i < len(row) else None
                    if c_i == 0 and (raw_v is None or str(raw_v).strip() == ""):
                        raw_v = r_i
                    vals.append(_coerce_value_for_sqlite(raw_v, schema["colTypes"].get(sc, "TEXT")))
                try:
                    conn.execute(ins_sql, vals)
                except sqlite3.Error as exc:
                    # 尝试把空串当 NULL（兼容可空时间字段等）
                    null_vals = [
                        None if (c_i > 0 and isinstance(v, str) and v == "") else v
                        for c_i, v in enumerate(vals)
                    ]
                    try:
                        conn.execute(ins_sql, null_vals)
                    except sqlite3.Error as exc2:
                        return {
                            "ok": False,
                            "rowIndex": -1,
                            "sheets": sheets,
                            "error": f"SQLite DDL 约束校验失败（{sheet.get('name', uid)} 第{r_i}行）: {exc2}",
                        }
        except sqlite3.Error as exc:
            # DDL 本身异常时不阻断
            _ = exc
        finally:
            conn.close()

    return {
        "ok": True,
        "rowIndex": target_row_index,
        "sheets": next_sheets,
        "tableUid": uid,
        "tableName": str(sheet.get("name") or uid),
        "error": "",
    }


def split_sql_statements(sql_text: str) -> List[str]:
    """安全拆分多条 SQL 语句（保留引号字符串内部的分号与换行，自动忽略纯注释段）。"""
    stmts: List[str] = []
    buf: List[str] = []
    in_sq = False
    in_dq = False
    in_line_comment = False
    in_block_comment = False
    i = 0
    n = len(sql_text or "")
    while i < n:
        ch = sql_text[i]
        nxt = sql_text[i + 1] if i + 1 < n else ""
        if in_line_comment:
            if ch == "\n":
                in_line_comment = False
                buf.append("\n")
            i += 1
            continue
        if in_block_comment:
            if ch == "*" and nxt == "/":
                in_block_comment = False
                i += 2
                continue
            i += 1
            continue
        if in_sq:
            buf.append(ch)
            if ch == "'" and nxt == "'":
                buf.append(nxt)
                i += 2
                continue
            if ch == "'":
                in_sq = False
            i += 1
            continue
        if in_dq:
            buf.append(ch)
            if ch == '"':
                in_dq = False
            i += 1
            continue
        if ch == "-" and nxt == "-":
            in_line_comment = True
            i += 2
            continue
        if ch == "/" and nxt == "*":
            in_block_comment = True
            i += 2
            continue
        if ch == "'":
            in_sq = True
            buf.append(ch)
            i += 1
            continue
        if ch == '"':
            in_dq = True
            buf.append(ch)
            i += 1
            continue
        if ch == ";":
            s = "".join(buf).strip()
            if s:
                stmts.append(s)
            buf = []
            i += 1
            continue
        buf.append(ch)
        i += 1
    tail = "".join(buf).strip()
    if tail:
        stmts.append(tail)
    return stmts


def extract_sql_from_llm(raw_text: str) -> str:
    """从 LLM 回复中提取 SQL 语句块（支持 ```sql ... ``` 或裸 SQL 行）。"""
    text = (raw_text or "").strip()
    if not text:
        return ""
    blocks = _SQL_FENCE_RE.findall(text)
    if blocks:
        return "\n;\n".join(b.strip() for b in blocks if b.strip())
    # 回退：收集以 INSERT/UPDATE/DELETE 开头的语句
    lines = []
    for ln in text.splitlines():
        s = ln.strip()
        if re.match(r"^(?:INSERT|UPDATE|DELETE)\b", s, re.IGNORECASE) or lines:
            if s.startswith("```"):
                continue
            lines.append(ln)
    return "\n".join(lines).strip()


def execute_sql_statements_on_sheets(
    sheets: Dict[str, Any],
    sql_text: str,
    *,
    allow_write: bool = True,
    writable_uids: Optional[Set[str]] = None,
) -> Dict[str, Any]:
    """在内存隔离 SQLite 沙箱中安全执行 SQL 语句并将变更回写到 `chatSheets`。

    - 自动拦截 `ATTACH`/`PRAGMA`/`DROP`/`ALTER`/`CREATE` 等危险 DDL/系统指令；
    - 当 `writable_uids` 不为 None 时，严格实施「写者分离」（拒绝 LLM 写入脚本维护表如 `updateFrequency == 0`）；
    - 返回 `{ ok, executed, failed, errors, selectResults, changedTables, sheets }`。
    """
    stmts = split_sql_statements(sql_text)
    if not stmts:
        return {
            "ok": True,
            "executed": 0,
            "failed": 0,
            "errors": [],
            "selectResults": [],
            "changedTables": [],
            "sheets": sheets,
        }

    conn, schema_by_uid, sql_to_uid, init_errors = _build_sqlite_workspace(sheets)
    executed = 0
    failed = 0
    errors: List[str] = []
    select_results: List[Dict[str, Any]] = []
    changed_uids: Set[str] = set()

    try:
        for stmt in stmts[:120]:
            if _FORBIDDEN_SQL_HEAD_RE.match(stmt):
                failed += 1
                errors.append(f"安全拦截：禁止执行系统/破坏性语句 ({stmt[:48]})")
                continue

            is_select = bool(re.match(r"^\s*(?:SELECT|WITH)\b", stmt, re.IGNORECASE))
            if not is_select:
                if not allow_write:
                    failed += 1
                    errors.append("只读模式下禁止写操作")
                    continue
                tm = _DML_TARGET_TABLE_RE.match(stmt)
                if not tm:
                    failed += 1
                    errors.append(f"仅允许标准 SELECT/INSERT/UPDATE/DELETE 语句：{stmt[:60]}")
                    continue
                target_sql_table = tm.group(1).lower()
                target_uid = sql_to_uid.get(target_sql_table)
                if target_uid is None:
                    failed += 1
                    errors.append(f"未知表名：{tm.group(1)}")
                    continue
                if writable_uids is not None and target_uid not in writable_uids:
                    tname = sheets.get(target_uid, {}).get("name", target_uid)
                    failed += 1
                    errors.append(f"写者分离拦截：表「{tname}」({tm.group(1)}) 由脚本维护，禁止 LLM 写入")
                    continue

            try:
                cur = conn.execute(stmt)
                if is_select:
                    cols = [d[0] for d in (cur.description or [])]
                    rows_raw = cur.fetchmany(200)
                    select_results.append(
                        {
                            "sql": stmt,
                            "columns": cols,
                            "rows": [[_cell_from_sqlite(x) for x in r] for r in rows_raw],
                            "rowCount": len(rows_raw),
                        }
                    )
                else:
                    tm = _DML_TARGET_TABLE_RE.match(stmt)
                    if tm:
                        uid = sql_to_uid.get(tm.group(1).lower())
                        if uid:
                            changed_uids.add(uid)
                executed += 1
            except sqlite3.Error as exc:
                failed += 1
                errors.append(f"SQL 执行失败：{exc} | 语句: {stmt[:120]}")

        conn.commit()
        next_sheets = (
            _sync_sqlite_back_to_sheets(conn, sheets, schema_by_uid, only_uids=changed_uids)
            if changed_uids
            else sheets
        )
    finally:
        conn.close()

    changed_names = [
        str(next_sheets.get(uid, {}).get("name") or uid) for uid in sorted(changed_uids)
    ]
    return {
        "ok": failed == 0,
        "executed": executed,
        "failed": failed,
        "errors": errors[:30],
        "initWarnings": init_errors[:10],
        "selectResults": select_results,
        "changedTables": changed_names,
        "sheets": next_sheets,
    }


def get_llm_writable_sheet_uids(
    sheets: Dict[str, Any],
    *,
    turn_number: int = 1,
    ignore_frequency: bool = False,
    target_uids: Optional[Sequence[str]] = None,
) -> Set[str]:
    """筛选本轮允许 LLM 填表的 sheet_uid（严格排除 `updateFrequency == 0` 的脚本维护表）。"""
    allow: Set[str] = set()
    target_set = set(target_uids) if target_uids else None
    for uid, sheet in iter_sheets(sheets):
        if target_set is not None and uid not in target_set:
            continue
        uc = sheet.get("updateConfig") or {}
        freq = int(uc.get("updateFrequency", -1))
        if freq == 0:
            # 写者分离：updateFrequency=0 代表仅脚本维护，LLM 永不可写
            continue
        if not ignore_frequency and freq > 1 and turn_number > 0 and (turn_number % freq != 0):
            continue
        allow.add(uid)
    return allow


def build_acu_sql_fill_prompt(
    sheets: Dict[str, Any],
    *,
    recent_messages: Sequence[Dict[str, Any]],
    character_name: str,
    user_name: str,
    writable_uids: Set[str],
    init_only: bool = False,
    retry_errors: Optional[Sequence[str]] = None,
    identity_profiles: Optional[Dict[str, Any]] = None,
) -> List[Dict[str, str]]:
    """构造奶·数据库 SQL 模式填表提示词（支持多表紧凑化压缩、身份锚定注入与写者分离约束）。"""
    from .memory_vault import format_identity_profiles_for_prompt

    compact = len(writable_uids) > 4
    note_limit = 950 if compact else 2000
    init_limit = 550 if compact else 1100
    rule_limit = 420 if compact else 800
    preview_limit = 12 if compact else 22

    table_sections: List[str] = []
    for uid, sheet in iter_sheets(sheets):
        if uid not in writable_uids:
            continue
        content = sheet.get("content") or []
        headers = content[0] if content else ["row_id"]
        data_rows = content[1:] if len(content) > 1 else []
        if init_only and data_rows:
            continue
        sd = sheet.get("sourceData") or {}
        schema = parse_ddl_schema(str(sd.get("ddl") or ""), headers, fallback_key=uid)
        compact_ddl = re.sub(r"\n{2,}", "\n", schema["ddl"].strip())

        sql_to_cn = schema["sqlToCn"]
        col_map_str = " | ".join(f"{sc}={sql_to_cn.get(sc, sc)}" for sc in schema["sqlCols"])
        sec_lines = [
            f"### 表：{sheet.get('name', uid)} (SQL 表名: `{schema['sqlTable']}`)",
            "```sql",
            compact_ddl,
            "```",
            f"列映射：{col_map_str}",
        ]
        note = str(sd.get("note") or "").strip()
        if note:
            sec_lines.append(f"【表规则】\n{note[:note_limit]}")
        if not data_rows:
            init_node = str(sd.get("initNode") or "").strip()
            if init_node:
                sec_lines.append(f"【首次初始化指令】\n{init_node[:init_limit]}")
            sec_lines.append("【当前数据】（空表）")
        else:
            for label, key in (("更新规则", "updateNode"), ("新增规则", "insertNode"), ("删除规则", "deleteNode")):
                val = str(sd.get(key) or "").strip()
                if val:
                    sec_lines.append(f"【{label}】{val[:rule_limit]}")
            preview_rows = data_rows[-preview_limit:]
            row_strs = []
            for r in preview_rows:
                pairs = [f"{headers[i]}={r[i]}" for i in range(min(len(headers), len(r)))]
                row_strs.append("  - " + " | ".join(pairs))
            sec_lines.append("【当前数据】\n" + "\n".join(row_strs))
        table_sections.append("\n".join(sec_lines))

    story_lines: List[str] = []
    msg_limit = 1800 if compact else 2600
    for m in recent_messages:
        role = m.get("role", "")
        speaker = "玩家输入" if role == "user" else ("AI输出" if role == "assistant" else "系统")
        txt = str(m.get("content") or "").strip()
        if txt:
            story_lines.append(f"[楼层#{m.get('seq', 0)} · {speaker}]：\n{txt[:msg_limit]}")

    card_hint = (
        f"当前角色卡标题为「{character_name}」（注意：卡片标题常为剧本/场景/世界观名，不一定是具体人物姓名）。"
        if character_name
        else "请从正文中识别真实出场人物姓名。"
    )
    identity_block = format_identity_profiles_for_prompt(identity_profiles, char_name=character_name)
    identity_section = f"\n{identity_block}\n" if identity_block else "\n"
    sys_prompt = (
        "你是墨屿酒馆内置的 SQLite 结构化剧情数据库维护员（奶·数据库 SQL 模式）。\n"
        f"{card_hint}{identity_section}"
        "严格根据提供的 DDL、表规则与最新剧情对话，仅输出合法的 SQLite `INSERT` / `UPDATE` / `DELETE` 语句来更新需要变动的表格。\n"
        "硬性约束：\n"
        "1. 所有语句必须严格遵守各表 DDL 中的 `NOT NULL`、`CHECK(...)`、`GLOB` 格式与长度上限；\n"
        "2. 仅操作下方列出的可写表，禁止凭空编造表名或列名，禁止输出 `CREATE`/`DROP`/`ALTER`/`PRAGMA`；\n"
        "3. 字符串内部若有英文单引号请写为 `''`；无变动的表不需要输出 SQL；\n"
        "4. 【严禁以卡代人】严禁将角色卡标题（如剧本/场景名）、乱码账号名或场外作者名当作具体人物写入人物/主角/NPC/关系/事件表，必须填写正文真实人物名；\n"
        "5. 【严禁将场外作者讨论与元叙事勘误写入剧情表】若对话或其部分段落是玩家/作者跳出角色（OOC、Master、勘误换掉旧名、复盘“这次咱记住XX设定了”、企划编号 `1. **【...】** - **剧情线**：`、假设性脑暴“或者A或者B当诱饵”，或编号复述写作铁律“1. **有外人在场绝不露馅**：无论是后面…还是以后…”），均未在故事世界实际发生，严禁将其或被作废的旧名写入任何剧情/事件/人物状态表（若近期楼层均无实际发生剧情，请勿输出任何 SQL）；\n"
        "6. 将全部 SQL 语句放在一个 ```sql ... ``` 代码块中输出，不要夹杂多余解释。"
    )

    user_parts = [
        "【可写数据库表定义与当前状态】\n" + ("\n\n".join(table_sections) if table_sections else "（暂无需要更新的表）"),
        "【待分析的剧情对话】\n" + ("\n\n".join(story_lines) if story_lines else "（开篇初始化）"),
    ]
    if retry_errors:
        user_parts.append(
            "【上一轮 SQL 校验报错，请仅修正报错语句并重新输出完整有效 SQL】\n"
            + "\n".join(f"- {e}" for e in retry_errors[:10])
        )

    return [
        {"role": "system", "content": sys_prompt},
        {"role": "user", "content": "\n\n".join(user_parts)},
    ]


def format_acu_sheets_for_prompt(
    sheets: Dict[str, Any],
    *,
    isolation_tag: str = "",
    max_chars: int = 7000,
) -> str:
    """将允许注入正文（`injectIntoWorldbook != False`）的 ACU 表格渲染为紧凑结构化上下文。

    严格跳过 `injectIntoWorldbook == False` 的隐身表（例如脚本维护的生理/快感派生表、任务归档等），防止剧透与写者越权。
    """
    blocks: List[str] = []
    used = 0
    for uid, sheet in iter_sheets(sheets):
        ec = sheet.get("exportConfig") or {}
        if ec.get("injectIntoWorldbook") is False:
            continue
        content = sheet.get("content") or []
        if len(content) < 2:
            continue
        headers = content[0]
        data_rows = content[1:]
        lines = [f"【{sheet.get('name', uid)}】"]
        # 表头省略纯内部 row_id 列以节省 Token（多行表保留行号）
        show_row_id = len(data_rows) > 1
        start_c = 0 if show_row_id else 1
        visible_headers = headers[start_c:]
        lines.append("| " + " | ".join(str(h) for h in visible_headers) + " |")
        for row in data_rows[-25:]:
            cells = [str(row[i] if i < len(row) else "").replace("\n", " ").strip() for i in range(start_c, len(headers))]
            lines.append("| " + " | ".join(cells) + " |")
        blk = "\n".join(lines)
        if used + len(blk) > max_chars and blocks:
            break
        blocks.append(blk)
        used += len(blk) + 2

    if not blocks:
        return ""
    tag_prefix = f"[ACU-{isolation_tag.strip()}] " if isolation_tag and isolation_tag.strip() else ""
    return f"{tag_prefix}【结构化状态数据库】\n" + "\n\n".join(blocks)


def summarize_acu_sheets(sheets: Dict[str, Any]) -> List[Dict[str, Any]]:
    """生成前端填表工作台与仪表盘用的轻量化表格摘要清单。"""
    out: List[Dict[str, Any]] = []
    for uid, sheet in iter_sheets(sheets):
        content = sheet.get("content") or []
        headers = list(content[0]) if content else ["row_id"]
        rows = content[1:] if len(content) > 1 else []
        sd = sheet.get("sourceData") or {}
        uc = sheet.get("updateConfig") or {}
        ec = sheet.get("exportConfig") or {}
        ddl = str(sd.get("ddl") or "").strip()
        schema = parse_ddl_schema(ddl, headers, fallback_key=uid)
        out.append(
            {
                "uid": uid,
                "name": str(sheet.get("name") or uid),
                "orderNo": int(sheet.get("orderNo") or 0),
                "sqlTable": schema["sqlTable"],
                "hasDdl": bool(ddl),
                "columns": headers,
                "rowCount": len(rows),
                "updateFrequency": int(uc.get("updateFrequency", -1)),
                "scriptManaged": int(uc.get("updateFrequency", -1)) == 0,
                "injectIntoWorldbook": ec.get("injectIntoWorldbook") is not False,
            }
        )
    return out
