import hashlib
import json

from sqlalchemy import select
from sqlalchemy.dialects.sqlite import insert
from sqlalchemy.dialects.postgresql import insert as pg_insert

from ..engine.history_memory import build_history_memory
from ..models.entities import ArchivedMemoryBlock


def rolling_memory(db, chat_id, history, *, commit=True, window=40, chunk=20):
    """保留最近 40 条消息，将更早的完整 20 条消息分块摘要。摘要始终绑定原文指纹。"""
    count = max(0, (len(history) - window) // chunk)
    if not count:
        return ""
    cached = {row.block_index: row for row in db.scalars(select(ArchivedMemoryBlock).where(
        ArchivedMemoryBlock.chat_id == chat_id, ArchivedMemoryBlock.block_index < count)).all()}
    summaries = []
    changed = False
    for index in range(count):
        block = history[index * chunk:(index + 1) * chunk]
        source = json.dumps(block, ensure_ascii=False, separators=(",", ":")).encode()
        digest = hashlib.sha256(source).hexdigest()
        previous = cached.get(index)
        if previous and previous.source_digest == digest:
            summary = previous.summary
        else:
            summary = build_history_memory(block, "", 500).removeprefix("【较早剧情摘录】\n")
            factory = pg_insert if db.bind.dialect.name == "postgresql" else insert
            stmt = factory(ArchivedMemoryBlock).values(chat_id=chat_id, block_index=index,
                                                       source_digest=digest, summary=summary)
            db.execute(stmt.on_conflict_do_update(index_elements=["chat_id", "block_index"],
                       set_={"source_digest": digest, "summary": summary}))
            changed = True
        if summary:
            summaries.append(summary)
    if changed and commit:
        db.commit()
    selected = []
    budget = 1200
    for summary in reversed(summaries):
        if len(summary) + 1 > budget:
            break
        selected.append(summary)
        budget -= len(summary) + 1
    return "\n".join(reversed(selected))
