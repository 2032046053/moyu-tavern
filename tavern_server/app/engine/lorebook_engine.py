from typing import Any, Dict, List, Set


def activate_lorebook_entries(
    all_entries: List[Dict[str, Any]],
    recent_messages_text: str,
    max_recursion_depth: int = 2,
    max_total_chars: int = 6000,
) -> List[Dict[str, Any]]:
    """世界书关键词匹配与递归激活引擎。
    - 常驻词条 (isConstant=True) 直接激活
    - 关键词词条在最近对话文本命中时激活，并支持最多 2 层递归连锁触发
    """
    if not all_entries:
        return []

    activated_indices: Set[int] = set()
    scan_buffer = recent_messages_text.lower()

    # 1. 先激活所有常驻词条
    for idx, entry in enumerate(all_entries):
        if entry.get("isConstant") is True:
            activated_indices.add(idx)
            scan_buffer += "\n" + str(entry.get("content") or "").lower()

    # 2. 关键词扫描 + 递归触发
    for _ in range(max_recursion_depth + 1):
        newly_added = False
        for idx, entry in enumerate(all_entries):
            if idx in activated_indices:
                continue
            raw_keys = str(entry.get("keywords") or "")
            keywords = [
                k.strip().lower()
                for k in raw_keys.replace("，", ",").split(",")
                if k.strip() and k.strip() not in ("常驻", "常驻设定", "常驻激活")
            ]
            if not keywords:
                continue
            if any(kw in scan_buffer for kw in keywords):
                activated_indices.add(idx)
                scan_buffer += "\n" + str(entry.get("content") or "").lower()
                newly_added = True
        if not newly_added:
            break

    # 3. 按原顺序输出并裁剪预算上限
    selected: List[Dict[str, Any]] = []
    used_chars = 0
    for idx in sorted(activated_indices):
        entry = all_entries[idx]
        content = str(entry.get("content") or "").strip()
        if not content:
            continue
        if used_chars + len(content) > max_total_chars:
            break
        selected.append(entry)
        used_chars += len(content)

    return selected
