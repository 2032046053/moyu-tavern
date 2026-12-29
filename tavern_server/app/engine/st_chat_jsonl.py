"""SillyTavern 聊天记录 (.jsonl / .json) 双向无损解析与序列化引擎。

支持格式：
1. 标准 SillyTavern `.jsonl`（首行元数据头 + 逐行消息对象，完整保留 `swipes` 多分支、`swipe_id`、`send_date`、`is_user`）；
2. 标准 JSON 数组 `[...]` 或 `{messages: [...]}` / `{chat: [...]}` 聊天备份。
"""
from __future__ import annotations

from datetime import datetime, timezone
import json
from typing import Any, Dict, List, Optional
import uuid

MAX_IMPORT_TURNS = 10000
MAX_SWIPES_PER_TURN = 32
MAX_TURN_CHARS = 80000


def _clean_text(val: Any) -> str:
    if val is None:
        return ""
    text = str(val).replace("\r\n", "\n")
    if len(text) > MAX_TURN_CHARS:
        text = text[:MAX_TURN_CHARS]
    return text


def _extract_swipes(obj: Dict[str, Any]) -> tuple[List[str], int]:
    """提取单条消息的全部分支（swipes）与当前选中分支索引（swipe_id）。"""
    mes = _clean_text(obj.get("mes") if "mes" in obj else obj.get("content"))
    raw_swipes = obj.get("swipes")
    if not isinstance(raw_swipes, list):
        raw_swipes = obj.get("branches")
    branches: List[str] = []
    if isinstance(raw_swipes, list) and raw_swipes:
        for item in raw_swipes[:MAX_SWIPES_PER_TURN]:
            branches.append(_clean_text(item))
    if not branches:
        branches = [mes]
    raw_idx = obj.get("swipe_id")
    if raw_idx is None:
        raw_idx = obj.get("activeBranchIndex")
    try:
        idx = int(raw_idx) if raw_idx is not None else 0
    except (TypeError, ValueError):
        idx = 0
    if idx < 0 or idx >= len(branches):
        idx = 0
    # 若 `mes` 非空且与当前分支不一致（如用户手动编辑过 mes 但未更新 swipes），以 mes 同步当前分支
    if mes and branches[idx] != mes:
        if mes in branches:
            idx = branches.index(mes)
        else:
            branches[idx] = mes
    return branches, idx


def _resolve_role(obj: Dict[str, Any]) -> Optional[str]:
    if obj.get("is_system") is True:
        return None
    if "is_user" in obj:
        return "user" if bool(obj.get("is_user")) else "assistant"
    raw_role = str(obj.get("role") or "").strip().lower()
    if raw_role in ("user", "human"):
        return "user"
    if raw_role in ("assistant", "model", "char", "bot", "character"):
        return "assistant"
    if raw_role == "system":
        return None
    return "assistant"


def _is_header_record(obj: Dict[str, Any]) -> bool:
    if "mes" in obj or "content" in obj or "branches" in obj or "swipes" in obj:
        return False
    return any(
        k in obj
        for k in ("user_name", "character_name", "create_date", "chat_metadata")
    )


def parse_sillytavern_jsonl(raw_text: str) -> Dict[str, Any]:
    """解析 SillyTavern `.jsonl` 或 JSON 聊天记录，返回规范化快照消息列表与统计元数据。"""
    text = (raw_text or "").lstrip("\ufeff").strip()
    if not text:
        raise ValueError("导入内容为空，请选择包含对话记录的 .jsonl 或 .json 文件")

    records: List[Dict[str, Any]] = []
    skipped_lines = 0

    # 优先尝试整体 JSON（兼容 JSON 数组或 {messages: [...]}）
    parsed_whole: Any = None
    if text.startswith("[") or (text.startswith("{") and "\n" not in text):
        try:
            parsed_whole = json.loads(text)
        except Exception:
            parsed_whole = None
    elif text.startswith("{"):
        # 若整段是美化缩进的单个 JSON 对象（而非多行 JSONL），同样兼容
        first_line = text.splitlines()[0].strip()
        try:
            json.loads(first_line)
        except Exception:
            try:
                parsed_whole = json.loads(text)
            except Exception:
                parsed_whole = None

    if isinstance(parsed_whole, list):
        for item in parsed_whole:
            if isinstance(item, dict):
                records.append(item)
            else:
                skipped_lines += 1
    elif isinstance(parsed_whole, dict):
        if isinstance(parsed_whole.get("messages"), list):
            for item in parsed_whole["messages"]:
                if isinstance(item, dict):
                    records.append(item)
        elif isinstance(parsed_whole.get("chat"), list):
            for item in parsed_whole["chat"]:
                if isinstance(item, dict):
                    records.append(item)
        else:
            records.append(parsed_whole)
    else:
        for raw_line in text.splitlines():
            line = raw_line.strip()
            if not line:
                continue
            try:
                obj = json.loads(line)
            except Exception:
                skipped_lines += 1
                continue
            if isinstance(obj, dict):
                records.append(obj)
            else:
                skipped_lines += 1

    character_name = ""
    user_name = ""
    create_date = ""
    messages: List[Dict[str, Any]] = []
    total_swipes = 0
    truncated = False

    for obj in records:
        if _is_header_record(obj):
            if not character_name and obj.get("character_name"):
                character_name = str(obj.get("character_name") or "").strip()[:80]
            if not user_name and obj.get("user_name"):
                user_name = str(obj.get("user_name") or "").strip()[:80]
            if not create_date and obj.get("create_date"):
                create_date = str(obj.get("create_date") or "").strip()[:80]
            continue

        role = _resolve_role(obj)
        if role is None:
            skipped_lines += 1
            continue

        branches, active_idx = _extract_swipes(obj)
        if not any(b.strip() for b in branches):
            skipped_lines += 1
            continue

        if len(messages) >= MAX_IMPORT_TURNS:
            truncated = True
            break

        speaker_name = str(obj.get("name") or "").strip()[:80]
        if role == "assistant" and not character_name and speaker_name:
            character_name = speaker_name
        elif role == "user" and not user_name and speaker_name:
            user_name = speaker_name

        send_date = str(obj.get("send_date") or "").strip()[:80]
        meta: Dict[str, Any] = {}
        if send_date:
            meta["importedSendDate"] = send_date
        if speaker_name and role == "assistant":
            meta["importedSpeaker"] = speaker_name

        messages.append(
            {
                "id": f"imp_{uuid.uuid4().hex[:10]}",
                "seq": len(messages) + 1,
                "role": role,
                "branches": branches,
                "activeBranchIndex": active_idx,
                "status": "done",
                "statusDataJson": "",
                "metaJson": json.dumps(meta, ensure_ascii=False) if meta else "{}",
                "voiceDurationSec": None,
            }
        )
        total_swipes += len(branches)

    if not messages:
        raise ValueError("未能从文件中解析出有效对话楼层，请确认是 SillyTavern .jsonl 或标准聊天 JSON 存档")

    return {
        "messages": messages,
        "characterName": character_name,
        "userName": user_name,
        "createDate": create_date,
        "importedCount": len(messages),
        "swipeCount": total_swipes,
        "skippedLines": skipped_lines,
        "truncated": truncated,
    }


def serialize_sillytavern_jsonl(
    *,
    character_name: str,
    user_name: str,
    messages: List[Dict[str, Any]],
) -> str:
    """将酒馆会话消息列表无损序列化为标准 SillyTavern `.jsonl`（完整保留多分支 swipes 与时间戳）。"""
    now_iso = datetime.now(timezone.utc).strftime("%Y-%m-%d@%Hh%Mm%Ss")
    header = {
        "user_name": user_name or "旅人",
        "character_name": character_name or "角色",
        "create_date": now_iso,
        "chat_metadata": {
            "moyu_tavern_export": True,
            "exported_at": datetime.now(timezone.utc).isoformat(),
        },
    }
    lines = [json.dumps(header, ensure_ascii=False)]

    for msg in messages:
        role = str(msg.get("role") or "assistant")
        is_user = role == "user"
        raw_branches = msg.get("branches")
        if isinstance(raw_branches, list) and raw_branches:
            swipes = [str(b or "") for b in raw_branches]
        else:
            swipes = [str(msg.get("content") or "")]
        try:
            swipe_id = int(msg.get("activeBranchIndex") or 0)
        except (TypeError, ValueError):
            swipe_id = 0
        swipe_id = max(0, min(len(swipes) - 1, swipe_id))
        active_mes = swipes[swipe_id]
        speaker = (
            (user_name or "旅人")
            if is_user
            else (str(msg.get("speakerName") or "").strip() or character_name or "角色")
        )
        send_date = str(msg.get("createdAt") or "").strip() or datetime.now(
            timezone.utc
        ).isoformat()
        row: Dict[str, Any] = {
            "name": speaker,
            "is_user": is_user,
            "is_system": False,
            "send_date": send_date,
            "mes": active_mes,
            "extra": {},
        }
        if not is_user or len(swipes) > 1:
            row["swipes"] = swipes
            row["swipe_id"] = swipe_id
        lines.append(json.dumps(row, ensure_ascii=False))

    return "\n".join(lines) + "\n"
