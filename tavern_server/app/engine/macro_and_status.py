import json
import re
from typing import Any, Dict, Optional, Tuple

_THINK_RE = re.compile(r"<think>.*?</think>", re.DOTALL | re.IGNORECASE)
_STATUS_TAG_RE = re.compile(r"<status>\s*(\{.*?\})\s*</status>", re.DOTALL | re.IGNORECASE)
_STATUS_FENCE_RE = re.compile(r"```status\s*(\{.*?\})\s*```", re.DOTALL | re.IGNORECASE)


def expand_macros(text: str, char_name: str, user_name: str) -> str:
    if not text:
        return ""
    out = re.sub(r"\{\{char\}\}", char_name, text, flags=re.IGNORECASE)
    out = re.sub(r"\{\{user\}\}", user_name, out, flags=re.IGNORECASE)
    out = re.sub(r"<BOT>", char_name, out, flags=re.IGNORECASE)
    out = re.sub(r"<USER>", user_name, out, flags=re.IGNORECASE)
    return out


def strip_partial_blocks_for_display(streaming_text: str) -> str:
    """在流式吐字阶段隐藏未闭合或已闭合的 <think> 与 <status> 块，让前端打字机只展示纯净正文。"""
    cleaned = _THINK_RE.sub("", streaming_text)
    if "<think>" in cleaned.lower():
        idx = cleaned.lower().find("<think>")
        cleaned = cleaned[:idx]

    cleaned = _STATUS_TAG_RE.sub("", cleaned)
    cleaned = _STATUS_FENCE_RE.sub("", cleaned)
    for marker in ("<status>", "```status"):
        idx = cleaned.lower().find(marker)
        if idx != -1:
            cleaned = cleaned[:idx]
    return cleaned.strip()


def extract_clean_reply_and_status(
    raw_output: str,
    default_location: str = "酒馆内室",
    fallback_affinity: int = 65,
) -> Tuple[str, Optional[Dict[str, Any]]]:
    """剥离 <think> 与 <status> 块，返回 (纯净角色回复正文, 原生状态栏字典)。"""
    without_think = _THINK_RE.sub("", raw_output)
    status_dict: Optional[Dict[str, Any]] = None

    match = _STATUS_TAG_RE.search(without_think) or _STATUS_FENCE_RE.search(without_think)
    if match:
        raw_json = match.group(1)
        try:
            parsed = json.loads(raw_json)
            if isinstance(parsed, dict):
                affinity_val = parsed.get("affinity", fallback_affinity)
                try:
                    affinity_int = max(0, min(100, int(affinity_val)))
                except Exception:
                    affinity_int = fallback_affinity
                status_dict = {
                    "timeText": str(parsed.get("timeText") or "深夜 · 灯火微明"),
                    "location": str(parsed.get("location") or default_location),
                    "mood": str(parsed.get("mood") or "专注倾听"),
                    "affinity": affinity_int,
                    "innerThought": str(parsed.get("innerThought") or ""),
                }
        except Exception:
            status_dict = None

    clean_prose = _STATUS_TAG_RE.sub("", without_think)
    clean_prose = _STATUS_FENCE_RE.sub("", clean_prose).strip()
    return clean_prose, status_dict
