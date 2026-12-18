"""墨屿酒馆 · 5 大趣味娱乐与情感仪式感新玩法后端端到端验收测试。"""
import uuid
import httpx
import pytest

from app.core.database import Base, SessionLocal, engine, run_lightweight_migrations
from app.main import app
from app.models.entities import Character


async def _seed_user_and_two_chars(client: httpx.AsyncClient):
    email = f"fun_{uuid.uuid4().hex[:10]}@example.com"
    reg = await client.post(
        "/api/auth/register",
        json={"email": email, "password": "Password123!", "nickname": "星穹旅人"},
    )
    assert reg.status_code == 200, reg.text
    token = reg.json()["accessToken"]
    user_id = reg.json()["user"]["id"]
    headers = {"Authorization": f"Bearer {token}"}

    c1_id = f"char_f1_{uuid.uuid4().hex[:8]}"
    c2_id = f"char_f2_{uuid.uuid4().hex[:8]}"
    with SessionLocal() as db:
        db.add(
            Character(
                id=c1_id,
                owner_id=user_id,
                name="星野 奏",
                title="回声地下室主唱",
                tagline="深夜写歌与草莓汽水",
                system_persona="表面酷酷的，私下超护短爱吃醋。",
                opening_message="「今晚前排只留给你。」",
                accent_hex="#FB7299",
                is_official=False,
            )
        )
        db.add(
            Character(
                id=c2_id,
                owner_id=user_id,
                name="夜魅·卡蜜拉",
                title="暗夜怪盗女王",
                tagline="月色下的危险美人",
                system_persona="优雅神秘，喜欢捉弄旅人。",
                opening_message="「今晚跟我逃跑吗？」",
                accent_hex="#A855F7",
                is_official=False,
            )
        )
        db.commit()

    return headers, c1_id, c2_id


@pytest.mark.asyncio
async def test_mini_games_tarot_and_crossover_arena():
    Base.metadata.create_all(bind=engine)
    run_lightweight_migrations()
    transport = httpx.ASGITransport(app=app)
    async with httpx.AsyncClient(transport=transport, base_url="http://test") as client:
        headers, c1_id, c2_id = await _seed_user_and_two_chars(client)

        # 1. 真心话大冒险（角色接招 + 玩家答完角色打分）
        tod_char = await client.post(
            "/api/fun/truth-or-dare",
            headers=headers,
            json={
                "characterId": c1_id,
                "mode": "truth",
                "spice": "flirty",
                "turn": "character",
            },
        )
        assert tod_char.status_code == 200, tod_char.text
        assert tod_char.json()["reply"]
        assert 60 <= tod_char.json()["score"] <= 100

        tod_user = await client.post(
            "/api/fun/truth-or-dare",
            headers=headers,
            json={
                "characterId": c1_id,
                "mode": "dare",
                "spice": "spicy",
                "turn": "user",
                "customPrompt": "对角色说一句最直球的话",
                "userAnswer": "今晚只想听你一个人唱歌！",
            },
        )
        assert tod_user.status_code == 200, tod_user.text
        assert tod_user.json()["reply"]

        # 2. 心有灵犀默契大考验
        quiz = await client.post(
            "/api/fun/quiz/generate",
            headers=headers,
            json={"characterId": c1_id},
        )
        assert quiz.status_code == 200, quiz.text
        qs = quiz.json()["questions"]
        assert len(qs) == 3
        for q in qs:
            assert q["correctOption"] in ("A", "B")
            assert q["characterReason"]

        # 3. 角色塔罗占卜师
        tarot = await client.post(
            "/api/fun/tarot/draw",
            headers=headers,
            json={"characterId": c1_id, "question": "今天抽卡和桃花运如何？"},
        )
        assert tarot.status_code == 200, tarot.text
        td = tarot.json()
        assert td["cardName"]
        assert td["orientation"] in ("正位", "逆位")
        assert td["reading"]
        assert 66 <= td["luckScore"] <= 100

        # 4. 跨次元吃瓜小剧场 / 角色大乱斗（模板 + 开演 + 弹幕拱火 + 颁发 MVP）
        tpls = await client.get("/api/fun/arena/templates", headers=headers)
        assert tpls.status_code == 200
        assert len(tpls.json()["items"]) == 4

        arena = await client.post(
            "/api/fun/arena/play",
            headers=headers,
            json={
                "characterIds": [c1_id, c2_id],
                "templateId": "jealous_war",
                "danmaku": "别吵啦，你们俩一起夸夸我！",
            },
        )
        assert arena.status_code == 200, arena.text
        assert len(arena.json()["lines"]) >= 2

        mvp = await client.post(
            "/api/fun/arena/play",
            headers=headers,
            json={
                "characterIds": [c1_id, c2_id],
                "templateId": "jealous_war",
                "mvpCharacterId": c1_id,
            },
        )
        assert mvp.status_code == 200, mvp.text
        assert len(mvp.json()["lines"]) >= 2


@pytest.mark.asyncio
async def test_letters_polaroids_achievements_and_focus_room():
    Base.metadata.create_all(bind=engine)
    run_lightweight_migrations()
    transport = httpx.ASGITransport(app=app)
    async with httpx.AsyncClient(transport=transport, base_url="http://test") as client:
        headers, c1_id, _ = await _seed_user_and_two_chars(client)

        # 1. 墨屿慢递信箱：写信 + 收到附赠信物的未拆封火漆长信 + 拆封 + 删除
        send_ltr = await client.post(
            "/api/fun/letters/send",
            headers=headers,
            json={
                "characterId": c1_id,
                "paperStyle": "starlight",
                "title": "写给深夜主唱的信",
                "content": "最近工作有点累，但想到酒馆里还有你陪我聊天就觉得很治愈。",
            },
        )
        assert send_ltr.status_code == 200, send_ltr.text
        reply_ltr = send_ltr.json()["replyLetter"]
        assert reply_ltr["isOpened"] is False
        assert reply_ltr["keepsakeName"]

        opened = await client.post(
            f"/api/fun/letters/{reply_ltr['id']}/open",
            headers=headers,
        )
        assert opened.status_code == 200
        assert opened.json()["letter"]["isOpened"] is True

        ltr_list = await client.get("/api/fun/letters", headers=headers)
        assert ltr_list.status_code == 200
        assert len(ltr_list.json()["keepsakes"]) >= 1

        # 2. 心动拍立得纪念册
        plr = await client.post(
            "/api/fun/polaroids",
            headers=headers,
            json={
                "characterId": c1_id,
                "quote": "「今晚前排永远只留给你一个人。」",
                "frameStyle": "sakura",
                "source": "tavern",
            },
        )
        assert plr.status_code == 200, plr.text
        pid = plr.json()["polaroid"]["id"]
        assert plr.json()["polaroid"]["handwrittenNote"]

        # 3. 伴侣番茄自习室（摸鱼戳一下 + 完成 25 分钟打卡）
        poke = await client.post(
            "/api/fun/focus/poke",
            headers=headers,
            json={
                "characterId": c1_id,
                "remainingMinutes": 12,
                "taskTitle": "写代码冲刺",
            },
        )
        assert poke.status_code == 200, poke.text
        assert poke.json()["reply"]

        done = await client.post(
            "/api/fun/focus/complete",
            headers=headers,
            json={
                "characterId": c1_id,
                "durationMinutes": 25,
                "ambience": "rain",
                "taskTitle": "写代码冲刺",
            },
        )
        assert done.status_code == 200, done.text
        assert done.json()["totalMinutes"] >= 25
        assert done.json()["record"]["companionPraise"]

        # 4. 聚合羁绊成就墙：确认「见字如晤」「名场面摄影师」「静谧陪读官」均自动解锁！
        mem = await client.get("/api/fun/memories", headers=headers)
        assert mem.status_code == 200, mem.text
        achs = {a["id"]: a["unlocked"] for a in mem.json()["achievements"]}
        assert achs["ach_penpal"] is True
        assert achs["ach_polaroid_collector"] is True
        assert achs["ach_focus_partner"] is True
        assert mem.json()["unlockedCount"] >= 3

        # 清理拍立得与信件
        assert (await client.delete(f"/api/fun/polaroids/{pid}", headers=headers)).status_code == 200
        assert (await client.delete(f"/api/fun/letters/{reply_ltr['id']}", headers=headers)).status_code == 200


def test_all_backend_files_compatible_with_python_311_syntax():
    """防止在 Python 3.12 CI 环境下混入 Python 3.11 生产服不支持的语法（如 f-string 内含反斜杠）。"""
    import ast
    from pathlib import Path

    app_dir = Path(__file__).resolve().parents[1] / "app"
    for py_file in app_dir.rglob("*.py"):
        src = py_file.read_text(encoding="utf-8")
        ast.parse(src, filename=str(py_file), feature_version=(3, 11))
