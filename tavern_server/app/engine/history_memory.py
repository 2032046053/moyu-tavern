"""从实际被裁剪的历史分支提取剧情片段，所有结果只用于当前请求。"""
from collections import Counter
import math
import re
from .semantic_memory import rank_semantic_with_scores

_SENTENCES = re.compile(r"[^。！？!?\n]+[。！？!?]?")
_FACTS = re.compile(r"约定|答应|承诺|欠|归还|钥匙|获得|失去|交给|前往|抵达|离开|决定|身份|秘密")
_TERMS = re.compile(r"[a-z0-9_]+|[\u3400-\u9fff]+", re.I)


def _terms(text):
    terms = set()
    for token in _TERMS.findall(text.lower()):
        if token.isascii() or len(token) == 1:
            terms.add(token)
        else:
            terms.update(token[i:i + 2] for i in range(len(token) - 1))
    return terms


def _render(rows, budget):
    lines = []
    seen = set()
    for index, role, sentence in sorted(rows):
        if sentence in seen:
            continue
        seen.add(sentence)
        line = ("玩家" if role == "user" else "角色") + "：「" + sentence + "」"
        if len(line) + 1 > budget:
            continue
        budget -= len(line) + 1
        lines.append(line)
    return lines


def build_history_memory_with_hits(archived, query, budget):
    """按时间保留阶段性事实，并用语义/逆文档频率检索相关旧片段，同时返回命中的结构化摘要列表。"""
    if budget < 100 or not archived:
        return "", []
    rows = []
    for message in archived:
        for sentence in _SENTENCES.findall(message["content"]):
            sentence = sentence.strip()
            if 3 <= len(sentence) <= 220:
                rows.append((len(rows), message["role"], sentence))
    if not rows:
        return "", []
    query_terms = _terms(query)
    matches = [query_terms.intersection(_terms(row[2])) for row in rows]
    frequencies = Counter(term for terms in matches for term in terms)
    relevant = sorted(range(len(rows)), key=lambda i: (
        sum(math.log1p(len(rows) / frequencies[t]) for t in matches[i]), i), reverse=True)
    header = "【较早剧情摘录】"
    recall_header = "【与当前发言相关的旧对话】"
    available = budget - len(header) - len(recall_header) - 4
    # 大档案控制单次推理量，保留词面命中候选并均匀覆盖旧时间线。
    candidates = list(range(len(rows)))
    if len(candidates) > 96:
        candidates = sorted(set(relevant[:32]) | {i * (len(rows) - 1) // 63 for i in range(64)})
    semantic_pairs = rank_semantic_with_scores(query, [rows[i][2] for i in candidates])
    semantic_scores = {candidates[i]: score for i, score in semantic_pairs}
    ranked = [candidates[i] for i, _ in semantic_pairs] + [i for i in relevant if matches[i]]
    recalled_indices = list(dict.fromkeys(ranked))[:3]
    recalled = [rows[i] for i in recalled_indices]
    recall_lines = _render(recalled, available // 2)
    old_budget = available - sum(len(line) + 1 for line in recall_lines)
    # 固定分块选取剧情事实，避免只截取长对话最后一段。
    facts = []
    for start in range(0, len(rows), 20):
        block = rows[start:start + 20]
        facts.append(max(block, key=lambda row: (len(_FACTS.findall(row[2])), row[0])))
    selected = []
    for row in reversed(facts):
        if any(line.endswith("「" + row[2] + "」") for line in recall_lines):
            continue
        cost = len(row[2]) + 6
        if cost <= old_budget:
            selected.append(row)
            old_budget -= cost
    sections = []
    if selected:
        sections.append(header + "\n" + "\n".join(_render(selected, available)))
    if recall_lines:
        sections.append(recall_header + "\n" + "\n".join(recall_lines))

    hits = []
    seen_excerpts = set()
    for idx in recalled_indices:
        _, role, sentence = rows[idx]
        if sentence in seen_excerpts:
            continue
        seen_excerpts.add(sentence)
        score = semantic_scores.get(idx)
        hits.append({
            "source": "semantic" if score is not None else "keyword",
            "role": role,
            "excerpt": sentence[:160],
            "score": score,
        })
    for _, role, sentence in selected:
        if sentence in seen_excerpts:
            continue
        seen_excerpts.add(sentence)
        hits.append({
            "source": "timeline",
            "role": role,
            "excerpt": sentence[:160],
            "score": None,
        })
    return "\n\n".join(sections), hits[:12]


def build_history_memory(archived, query, budget):
    text, _ = build_history_memory_with_hits(archived, query, budget)
    return text
