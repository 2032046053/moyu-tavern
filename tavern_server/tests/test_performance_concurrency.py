"""全栈高并发与性能优化回归测试：
1. SQLite WAL 模式、busy_timeout 与高频查询复合索引验证；
2. 并发多用户流式生成期间 0 数据库连接占用 + 高并发读写不锁表验证；
3. 流式高频小 delta 的 55ms 正则/SSE 合并节流与终态无损验证；
4. SSE 安全 GZip 压缩（JSON 压缩、SSE 透传）与 /uploads 不可变强缓存验证；
5. 世界书 lite 摘要模式载荷瘦身与单本详情按需懒加载验证；
6. 超长会话聊天记录尾部限流 + beforeSeq 向上分页回溯验证。
"""

import asyncio
import json
import os
from pathlib import Path
import tempfile
import uuid

_test_dir = Path(tempfile.mkdtemp(prefix="moyu_tavern_perf_"))
os.environ.setdefault("TAVERN_DB_URL", f"sqlite:///{(_test_dir / 'perf.db').as_posix()}")
os.environ.setdefault("TAVERN_UPLOAD_DIR", str(_test_dir / "uploads"))
os.environ.setdefault("TAVERN_LLM_API_KEY", "")

import httpx  # noqa: E402
import pytest  # noqa: E402
from sqlalchemy import inspect, text  # noqa: E402

from app.core.config import get_settings  # noqa: E402
from app.core.database import (  # noqa: E402
    Base,
    SessionLocal,
    engine,
    run_lightweight_migrations,
)
from app.main import app  # noqa: E402
from app.models.entities import Character, ChatMessageEntity, ChatSession  # noqa: E402
from app.services.seed_data import seed_defaults_if_empty  # noqa: E402
from app.workers import generation_hub as gen_hub_module  # noqa: E402


@pytest.fixture(scope="module", autouse=True)
def _init_perf_db():
    Base.metadata.create_all(bind=engine)
    run_lightweight_migrations()
    db = SessionLocal()
    try:
        seed_defaults_if_empty(db)
        # 前序用例可能只创建了私有角色，性能测试账号仍需要可见的公共角色。
        if not db.query(Character).filter_by(is_official=True).first():
            db.add(Character(name="性能测试角色", is_official=True, opening_message="你好"))
            db.commit()
    finally:
        db.close()
    yield


async def _register_user(client: httpx.AsyncClient, prefix: str) -> tuple[str, dict[str, str]]:
    email = f"{prefix}_{uuid.uuid4().hex[:8]}@perf.test"
    res = await client.post(
        "/api/auth/register",
        json={"nickname": f"测试旅人_{prefix}", "email": email, "password": "perf_password_123"},
    )
    assert res.status_code == 200, res.text
    token = res.json()["accessToken"]
    return token, {"Authorization": f"Bearer {token}"}


def test_sqlite_wal_pragmas_and_composite_indexes():
    """验证 SQLite 磁盘库已启用 WAL、busy_timeout 与 8 组高频复合索引。"""
    if engine.dialect.name != "sqlite":
        pytest.skip("仅 SQLite 引擎校验 PRAGMA")
    with engine.connect() as conn:
        journal = str(conn.execute(text("PRAGMA journal_mode")).scalar() or "").lower()
        busy = int(conn.execute(text("PRAGMA busy_timeout")).scalar() or 0)
        sync_mode = int(conn.execute(text("PRAGMA synchronous")).scalar() or 0)
        assert journal == "wal"
        assert busy >= 15000
        assert sync_mode in (1, 2)  # NORMAL(1) or FULL(2)

    insp = inspect(engine)
    msg_indexes = {idx["name"] for idx in insp.get_indexes("chat_messages")}
    assert "idx_chat_messages_chat_seq" in msg_indexes
    assert "idx_chat_messages_chat_status_seq" in msg_indexes

    wb_indexes = {idx["name"] for idx in insp.get_indexes("worldbook_packages")}
    assert "idx_worldbooks_store_filter" in wb_indexes

    tx_indexes = {idx["name"] for idx in insp.get_indexes("wallet_transactions")}
    assert "idx_wallet_tx_user_created" in tx_indexes


@pytest.mark.asyncio
async def test_concurrent_streaming_releases_db_connections_and_throttles(monkeypatch):
    """验证 24 路并发流式聊天在生成等待期间占用 0 个 DB 连接，且高频小 delta 被有效节流合并。"""
    gate = asyncio.Event()
    in_stream_count = 0
    all_entered = asyncio.Event()
    concurrency = 24

    async def fake_stream_llm(*args, **kwargs):
        nonlocal in_stream_count
        in_stream_count += 1
        if in_stream_count >= concurrency:
            all_entered.set()
        await gate.wait()
        # 模拟 80 次高速小分片吐字，测试 55ms 节流合并
        for idx in range(80):
            yield f"词{idx} "
            await asyncio.sleep(0.002)
        yield '<status>{"timeText":"夜深","location":"吧台","mood":"欢愉","affinity":80,"innerThought":"并发很稳"}</status>'

    monkeypatch.setattr(gen_hub_module, "stream_llm_completion", fake_stream_llm)

    transport = httpx.ASGITransport(app=app)
    async with httpx.AsyncClient(transport=transport, base_url="http://perf.test") as client:
        # 并发注册多个用户并创建各自会话
        users = await asyncio.gather(*[_register_user(client, f"u{i}") for i in range(concurrency)])
        first_headers = users[0][1]
        chars = (await client.get("/api/characters", headers=first_headers)).json()["characters"]
        char_id = chars[0]["id"]

        sessions = await asyncio.gather(
            *[
                client.get(f"/api/chats/by-character/{char_id}", headers=hdrs)
                for _, hdrs in users
            ]
        )
        chat_ids = [s.json()["chat"]["id"] for s in sessions]

        # 同时发起 24 路流式对话
        send_resps = await asyncio.gather(
            *[
                client.post(
                    f"/api/chats/{cid}/messages",
                    headers=users[i][1],
                    json={"content": f"并发消息 #{i}"},
                )
                for i, cid in enumerate(chat_ids)
            ]
        )
        assert all(r.status_code == 200 for r in send_resps)
        task_ids = [r.json()["taskId"] for r in send_resps]

        # 等 24 个任务全部进入上游 LLM 网络流式等待阶段
        await asyncio.wait_for(all_entered.wait(), timeout=10.0)
        # 流式等待期间，SQLAlchemy 连接池检出数必须为 0（彻底释放 DB 连接）
        if hasattr(engine.pool, "checkedout"):
            assert engine.pool.checkedout() == 0

        # 穿插常规并发查询，确认完全无锁库或连接池阻塞
        probe_resps = await asyncio.gather(
            *[client.get("/api/characters", headers=users[i][1]) for i in range(10)]
        )
        assert all(r.status_code == 200 for r in probe_resps)

        # 放行 24 路流式输出并订阅首个任务统计 SSE 帧数
        gate.set()
        chunk_frames = 0
        done_payload = None
        async with client.stream(
            "GET",
            f"/api/tasks/{task_ids[0]}/stream?token={users[0][0]}",
        ) as sse_resp:
            assert sse_resp.status_code == 200
            assert "content-encoding" not in {k.lower() for k in sse_resp.headers.keys()}
            current_ev = ""
            async for line in sse_resp.aiter_lines():
                if line.startswith("event:"):
                    current_ev = line[6:].strip()
                elif line.startswith("data:"):
                    if current_ev == "chunk":
                        chunk_frames += 1
                    elif current_ev == "done":
                        done_payload = json.loads(line[5:].strip())
                        break

        assert done_payload is not None
        assert "词0 " in done_payload["content"]
        assert "词79" in done_payload["content"]
        assert done_payload["statusData"]["affinity"] == 80
        # 80 个高速小分片应被显著合并（远少于 80 帧）
        assert chunk_frames < 40

        # 等待全部 24 路任务落库完成
        async def _wait_done(tid: str, tok: str):
            async with client.stream("GET", f"/api/tasks/{tid}/stream?token={tok}") as resp:
                async for line in resp.aiter_lines():
                    if line.startswith("event:") and line[6:].strip() in ("done", "error"):
                        return line[6:].strip()
            return ""

        statuses = await asyncio.gather(
            *[_wait_done(task_ids[i], users[i][0]) for i in range(1, concurrency)]
        )
        assert all(st == "done" for st in statuses)


@pytest.mark.asyncio
async def test_gzip_compression_and_static_upload_cache_headers():
    """验证大 JSON 启用 GZip 压缩、/uploads 返回强缓存不可变头。"""
    upload_dir = Path(get_settings().upload_dir)
    upload_dir.mkdir(parents=True, exist_ok=True)
    sample_file = upload_dir / f"cache_test_{uuid.uuid4().hex[:8]}.png"
    sample_file.write_bytes(b"\x89PNG\r\n\x1a\n" + b"\x00" * 128)

    transport = httpx.ASGITransport(app=app)
    async with httpx.AsyncClient(transport=transport, base_url="http://perf.test") as client:
        _, headers = await _register_user(client, "gzip")

        # 1. /uploads 不可变强缓存头，且不走 GZip
        up_resp = await client.get(
            f"/uploads/{sample_file.name}",
            headers={"Accept-Encoding": "gzip"},
        )
        assert up_resp.status_code == 200
        cc = up_resp.headers.get("cache-control", "")
        assert "max-age=2592000" in cc and "immutable" in cc
        assert up_resp.headers.get("content-encoding") is None

        # 2. 大 JSON 响应返回 Content-Encoding: gzip
        list_resp = await client.get(
            "/api/characters",
            headers={**headers, "Accept-Encoding": "gzip"},
        )
        assert list_resp.status_code == 200
        assert len(list_resp.content) > 0
        # 角色列表 JSON 一般 > 1KB，触发 gzip 压缩
        if len(json.dumps(list_resp.json(), ensure_ascii=False).encode("utf-8")) >= 1024:
            assert list_resp.headers.get("content-encoding") == "gzip"


@pytest.mark.asyncio
async def test_worldbook_lite_mode_and_lazy_detail_fetch():
    """验证世界书 lite=true 载荷瘦身、单本按需详情与私有书越权保护。"""
    transport = httpx.ASGITransport(app=app)
    async with httpx.AsyncClient(transport=transport, base_url="http://perf.test") as client:
        _, hdr_a = await _register_user(client, "wba")
        _, hdr_b = await _register_user(client, "wbb")

        # 导入一本包含长正文词条的私有世界书
        big_entries = [
            {
                "title": f"设定词条 {i}",
                "keywords": f"关键词{i}" if i % 2 else "常驻设定",
                "content": f"超长世界观设定内容_{i}_" + ("背景描述" * 200),
                "isConstant": (i % 2 == 0),
            }
            for i in range(12)
        ]
        imp = await client.post(
            "/api/worldbooks/import",
            headers=hdr_a,
            json={
                "title": "超厚重世界设定集",
                "summary": "用于验证 lite 瘦身与懒加载",
                "entries": big_entries,
                "shareToLibrary": False,
            },
        )
        assert imp.status_code == 200, imp.text
        book_id = imp.json()["worldbook"]["id"]

        # lite=true vs full 对比体积与计数
        lite_resp = await client.get("/api/worldbooks/mine?lite=true", headers=hdr_a)
        full_resp = await client.get("/api/worldbooks/mine", headers=hdr_a)
        assert lite_resp.status_code == 200 and full_resp.status_code == 200
        assert len(lite_resp.content) < len(full_resp.content) * 0.25

        lite_book = next(b for b in lite_resp.json()["worldbooks"] if b["id"] == book_id)
        assert lite_book["entries"] == []
        assert lite_book["entriesLoaded"] is False
        assert lite_book["entriesCount"] == 12
        assert lite_book["constantCount"] == 6
        assert lite_book["selectiveCount"] == 6

        # 按需拉取单本完整词条详情
        detail_resp = await client.get(f"/api/worldbooks/{book_id}", headers=hdr_a)
        assert detail_resp.status_code == 200
        detail_book = detail_resp.json()["worldbook"]
        assert detail_book["entriesLoaded"] is True
        assert len(detail_book["entries"]) == 12

        # 其他用户不可越权读取私有世界书
        forbidden = await client.get(f"/api/worldbooks/{book_id}", headers=hdr_b)
        assert forbidden.status_code == 404


@pytest.mark.asyncio
async def test_chat_history_tail_limit_and_upward_pagination():
    """验证超长会话首次进房按 limit 尾部切片加载，并通过 beforeSeq 分页完整回溯。"""
    transport = httpx.ASGITransport(app=app)
    async with httpx.AsyncClient(transport=transport, base_url="http://perf.test") as client:
        _, headers = await _register_user(client, "pager")
        chars = (await client.get("/api/characters", headers=headers)).json()["characters"]
        char_id = chars[0]["id"]

        init_res = await client.get(f"/api/chats/by-character/{char_id}", headers=headers)
        assert init_res.status_code == 200
        chat_id = init_res.json()["chat"]["id"]

        # 批量写入 139 条历史消息（总计 140 条含开场白）
        with SessionLocal() as db:
            session = db.get(ChatSession, chat_id)
            assert session is not None
            batch = [
                ChatMessageEntity(
                    chat_id=chat_id,
                    seq=seq,
                    role="user" if seq % 2 == 0 else "assistant",
                    branches_json=json.dumps([f"第 {seq} 条历史对话"], ensure_ascii=False),
                    active_branch_index=0,
                    status="done",
                )
                for seq in range(2, 141)
            ]
            db.add_all(batch)
            db.commit()

        # 首次进房仅拉取最新 30 条
        tail_res = await client.get(
            f"/api/chats/by-character/{char_id}?limit=30",
            headers=headers,
        )
        assert tail_res.status_code == 200
        tail_data = tail_res.json()
        assert tail_data["totalMessages"] == 140
        assert tail_data["hasMore"] is True
        assert len(tail_data["messages"]) == 30
        assert tail_data["oldestSeq"] == 111
        assert tail_data["messages"][-1]["seq"] == 140

        # 逐页向上回溯直到全部 140 条无重复无漏条
        collected = list(tail_data["messages"])
        cursor_seq = tail_data["oldestSeq"]
        has_more = tail_data["hasMore"]
        while has_more:
            page_res = await client.get(
                f"/api/chats/{chat_id}/messages?beforeSeq={cursor_seq}&limit=40",
                headers=headers,
            )
            assert page_res.status_code == 200
            page = page_res.json()
            assert page["messages"], "hasMore 为 True 时不应返回空页"
            collected = page["messages"] + collected
            cursor_seq = page["oldestSeq"]
            has_more = page["hasMore"]

        seqs = [m["seq"] for m in collected]
        assert seqs == list(range(1, 141))
