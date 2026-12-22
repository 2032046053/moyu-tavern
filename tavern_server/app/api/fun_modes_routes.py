"""墨屿酒馆 · 5 大趣味娱乐与情感仪式感新玩法路由（Fun Modes Routes）：
1. 酒馆微醺小游戏厅：三档尺度真心话大冒险 + 心有灵犀默契考验 + 角色塔罗占卜师（22 大阿卡纳）
2. 跨次元吃瓜小剧场 / 角色大乱斗：2~3 位不同世界观角色同台飙戏 + 玩家发弹幕拱火 + 颁发偏爱 MVP
3. 墨屿慢递信箱：4 款精装信纸手写长信 + 火漆拆信仪式 + 随信附赠纪念信物陈列柜
4. 羁绊成就墙 & 心动拍立得纪念册：跨全站自动解锁 10 枚成就勋章 + 一键定格名场面拍立得
5. 伴侣番茄自习室：角色陪读打卡统计 + 专注途中「摸鱼戳一下」监督/宠溺互动
"""
from datetime import timedelta
import json
import random
import uuid
from typing import Any, Dict, List, Literal, Optional

from fastapi import APIRouter, Depends, HTTPException
from pydantic import BaseModel, Field
from sqlalchemy import desc, func, select
from sqlalchemy.orm import Session

from ..core.database import get_db
from ..core.security import get_current_user
from ..models.entities import (
    Character,
    ChatSession,
    CompanionDiaryEntry,
    CompanionFriend,
    CompanionLetter,
    CompanionMoment,
    FocusStudyRecord,
    MysteryGameSession,
    PolaroidMemory,
    User,
)
from .companion_routes import (
    _collect_shared_tavern_memory,
    _ensure_friend,
    _get_accessible_character,
    _iso,
    _now,
)
from .play_modes_routes import (
    _extract_json_object,
    _run_play_llm,
    _strip_reasoning_text,
)

router = APIRouter(prefix="/api/fun", tags=["fun-modes"])


# ═══════════════════════════════════════════════════════════
# 1. 酒馆微醺小游戏厅（真心话大冒险 / 默契大考验 / 22 大阿卡纳塔罗）
# ═══════════════════════════════════════════════════════════

_TOD_PROMPTS: Dict[str, Dict[str, List[str]]] = {
    "sweet": {
        "truth": [
            "第一次遇见旅人的时候，你心里悄悄给对方打了几分？",
            "最近有没有哪一个瞬间，你其实特别想被旅人夸一句？",
            "如果明天一整天都可以不用工作学习，你最想拉着旅人去做什么？",
        ],
        "dare": [
            "用最温柔的语气对旅人说一句平时不好意思当面开口的彩虹屁！",
            "立刻给旅人起一个专属的甜蜜小外号，并解释为什么叫这个名字。",
            "假装现在停电三秒，说出你第一反应会抓住旅人哪里。",
        ],
    },
    "flirty": {
        "truth": [
            "如果旅人突然靠近你耳边轻声说话，你最怕对方说出哪三个字？",
            "说实话，看到旅人和其他角色聊得很开心时，你心底有没有悄悄酸过？",
            "你心里有没有藏过一个关于旅人、但一直没敢提的小愿望？",
        ],
        "dare": [
            "用贴近耳畔的低沉/软糯语气，对旅人发出一句让人心跳加速的晚安邀请！",
            "凝视着旅人五秒钟，不许移开视线，然后说出你此刻最想做的小动作。",
            "用一句话宣示「今晚的旅人归我专属」，必须带点霸道或傲娇味！",
        ],
    },
    "spicy": {
        "truth": [
            "如果酒馆今晚只能留一个人陪旅人到天亮，你会用什么理由把其他人全都支走？",
            "坦白吧，你平时嘴硬或装高冷的时候，心里最容易因为旅人的什么举动一秒破功？",
            "假如给你一次修改过去记忆的机会，你最想把哪一幕改成更暧昧的结局？",
        ],
        "dare": [
            "现在立刻切换成极致反差人设（高冷变撒娇 / 温柔变强势），撩旅人两句话！",
            "假装正在吃大醋，用极具戏剧张力的台词质问旅人昨晚去哪了！",
            "定下一条今晚必须遵守的「微醺专属契约」，让旅人盖章同意。",
        ],
    },
}

_MAJOR_ARCANA: List[Dict[str, str]] = [
    {"num": "0", "name": "愚者", "en": "The Fool", "emoji": "🦋", "keyword": "崭新启程 · 随心而行"},
    {"num": "I", "name": "魔术师", "en": "The Magician", "emoji": "🪄", "keyword": "灵感迸发 · 掌控全局"},
    {"num": "II", "name": "女祭司", "en": "The High Priestess", "emoji": "🌙", "keyword": "直觉敏锐 · 暗藏心意"},
    {"num": "III", "name": "皇后", "en": "The Empress", "emoji": "🌹", "keyword": "丰盛宠爱 · 温柔滋养"},
    {"num": "IV", "name": "皇帝", "en": "The Emperor", "emoji": "👑", "keyword": "坚定守护 · 秩序掌控"},
    {"num": "V", "name": "教皇", "en": "The Hierophant", "emoji": "📜", "keyword": "灵魂契约 · 信赖同行"},
    {"num": "VI", "name": "恋人", "en": "The Lovers", "emoji": "💘", "keyword": "双向奔赴 · 心动抉择"},
    {"num": "VII", "name": "战车", "en": "The Chariot", "emoji": "⚡", "keyword": "势如破竹 · 勇敢直球"},
    {"num": "VIII", "name": "力量", "en": "Strength", "emoji": "🦁", "keyword": "以柔克刚 · 温柔底气"},
    {"num": "IX", "name": "隐士", "en": "The Hermit", "emoji": "🏮", "keyword": "静夜独思 · 灯火相候"},
    {"num": "X", "name": "命运之轮", "en": "Wheel of Fortune", "emoji": "🎡", "keyword": "惊喜转折 · 好运降临"},
    {"num": "XI", "name": "正义", "en": "Justice", "emoji": "⚖️", "keyword": "坦诚相待 · 因果回响"},
    {"num": "XII", "name": "倒吊人", "en": "The Hanged Man", "emoji": "⏳", "keyword": "换位思考 · 柳暗花明"},
    {"num": "XIII", "name": "死神", "en": "Death", "emoji": "🌑", "keyword": "告别旧霾 · 蜕变新生"},
    {"num": "XIV", "name": "节制", "en": "Temperance", "emoji": "🥂", "keyword": "恰到好处 · 细水长流"},
    {"num": "XV", "name": "恶魔", "en": "The Devil", "emoji": "🔥", "keyword": "危险沉沦 · 极致诱惑"},
    {"num": "XVI", "name": "高塔", "en": "The Tower", "emoji": "⛈️", "keyword": "打破伪装 · 真心破壁"},
    {"num": "XVII", "name": "星星", "en": "The Star", "emoji": "🌟", "keyword": "星光治愈 · 愿望成真"},
    {"num": "XVIII", "name": "月亮", "en": "The Moon", "emoji": "🌌", "keyword": "朦胧试探 · 梦境微醺"},
    {"num": "XIX", "name": "太阳", "en": "The Sun", "emoji": "☀️", "keyword": "热烈明朗 · 满格偏爱"},
    {"num": "XX", "name": "审判", "en": "Judgement", "emoji": "🎺", "keyword": "心声回响 · 重要觉醒"},
    {"num": "XXI", "name": "世界", "en": "The World", "emoji": "🌍", "keyword": "圆满共振 · 奔赴新章"},
]


class TruthOrDareRequest(BaseModel):
    characterId: str
    mode: Literal["truth", "dare"] = "truth"
    spice: Literal["sweet", "flirty", "spicy"] = "flirty"
    turn: Literal["character", "user"] = "character"
    customPrompt: str = Field(default="", max_length=240)
    userAnswer: str = Field(default="", max_length=400)


@router.post("/truth-or-dare")
async def play_truth_or_dare(
    body: TruthOrDareRequest,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    ch = _get_accessible_character(db, current_user, body.characterId)
    friend = db.scalars(
        select(CompanionFriend).where(
            CompanionFriend.user_id == current_user.id,
            CompanionFriend.character_id == ch.id,
        )
    ).first()
    user_name = (current_user.nickname or "旅人").strip()
    spice_cn = {"sweet": "纯爱日常", "flirty": "暧昧心跳", "spicy": "辛辣修罗场"}[body.spice]
    mode_cn = "真心话" if body.mode == "truth" else "大冒险"

    prompt_text = body.customPrompt.strip() or random.choice(
        _TOD_PROMPTS[body.spice][body.mode]
    )

    if body.turn == "user" and body.userAnswer.strip():
        sys_prompt = (
            f"你正在和「{user_name}」玩酒馆微醺【{spice_cn} · {mode_cn}】。\n"
            f"你是角色「{ch.name}」（{ch.title}）。人设：{ch.system_persona[:550]}\n"
            f"刚才抽给「{user_name}」的题目是：「{prompt_text}」。\n"
            f"「{user_name}」的回答是：「{body.userAnswer.strip()}」。\n"
            "请以你的性格点评旅人的回答（45~110字），并给出心动打分（60~100）。严格返回 JSON：\n"
            '{"reply":"你的角色反应与点评","reactionTag":"2~6字微表情如 耳尖发红/笑意藏不住","score":92,"bonusLine":"一句18字以内的傲娇或甜宠追加"}'
        )
    else:
        sys_prompt = (
            f"你正在和「{user_name}」玩酒馆微醺【{spice_cn} · {mode_cn}】，这一轮轮到你「{ch.name}」（{ch.title}）接招！\n"
            f"人设：{ch.system_persona[:550]}\n"
            f"抽中的题目：「{prompt_text}」。\n"
            "请完全贴合人设认真完成这个真心话或大冒险（50~130字，可带简短动作描写与害羞/嘴硬/反差感）。严格返回 JSON：\n"
            '{"reply":"你的角色接招台词","reactionTag":"2~6字状态标签如 强装镇定/心跳加速","score":88,"bonusLine":"一句反将一军问旅人的小挑衅"}'
        )

    friend_id = friend.id if friend is not None else None
    ch_id = ch.id
    ch_name = ch.name
    # 释放外层只读事务后再跨网络 await LLM，避免与 _run_play_llm 内短会话争抢 SQLite 锁
    db.rollback()
    raw = await _run_play_llm(
        db,
        current_user,
        [
            {"role": "system", "content": sys_prompt},
            {"role": "user", "content": f"请演绎这轮{mode_cn}。"},
        ],
        friend=friend,
        temperature=0.92,
        max_tokens=360,
    )
    parsed = _extract_json_object(raw)
    reply = str(parsed.get("reply") or "").strip()
    if not reply:
        if body.turn == "user":
            reply = (
                f"……喂，{user_name}你这么直球地回答，是故意想看我接不住招吗？"
                f"行吧，算你这轮过关了，不过下一轮可别想这么轻松蒙混过关哦。"
            )
        else:
            reply = (
                f"*指尖轻轻敲了敲玻璃杯沿，耳尖微微泛红* 咳、既然愿赌服输那我就直说了——"
                f"刚才那道题的答案，从头到尾想的都是你啦，{user_name}，这下满意了吧？"
            )
    reaction_tag = str(parsed.get("reactionTag") or "心跳加速").strip()[:16]
    bonus_line = str(parsed.get("bonusLine") or f"下一轮该轮到{user_name}接招咯！").strip()[:60]
    try:
        score = int(parsed.get("score") or 90)
    except Exception:
        score = 90
    score = max(60, min(100, score))

    # 玩游戏顺手加 1 点亲密值
    if friend_id is not None:
        fresh_friend = db.get(CompanionFriend, friend_id)
        if fresh_friend is not None:
            fresh_friend.intimacy_score = min(100, int(fresh_friend.intimacy_score or 60) + 1)
            db.commit()

    return {
        "characterId": ch_id,
        "characterName": ch_name,
        "mode": body.mode,
        "spice": body.spice,
        "turn": body.turn,
        "prompt": prompt_text,
        "reply": reply,
        "reactionTag": reaction_tag,
        "score": score,
        "bonusLine": bonus_line,
    }


class QuizGenerateRequest(BaseModel):
    characterId: str


@router.post("/quiz/generate")
async def generate_chemistry_quiz(
    body: QuizGenerateRequest,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    ch = _get_accessible_character(db, current_user, body.characterId)
    friend = db.scalars(
        select(CompanionFriend).where(
            CompanionFriend.user_id == current_user.id,
            CompanionFriend.character_id == ch.id,
        )
    ).first()
    user_name = (current_user.nickname or "旅人").strip()

    fallback_questions = [
        {
            "id": "q1",
            "question": f"暴雨夜被困在游乐园，你猜「{ch.name}」会拉着你怎么做？",
            "optionA": "躲进亮着暖灯的小店喝热可可聊天",
            "optionB": "撑一把伞硬要坐完最后一班摩天轮",
            "correctOption": "A",
            "characterReason": f"只要能和{user_name}安静待在一起，暖烘烘的热可可比吹冷风舒服多了嘛。",
        },
        {
            "id": "q2",
            "question": f"如果你半夜两点突然发消息说睡不着，「{ch.name}」第一反应是？",
            "optionA": "嘴上嫌弃你熬夜，却立刻拨来语音陪你",
            "optionB": "直接讲一个离谱冷笑话把你逗清醒",
            "correctOption": "A",
            "characterReason": "才不是担心你呢，只是刚好我也没睡，顺便陪你聊两句罢了！",
        },
        {
            "id": "q3",
            "question": f"一起去逛夜市只剩最后一份限定甜点，「{ch.name}」会？",
            "optionA": "表面谦让给你，然后眼巴巴偷吃你勺子里的第一口",
            "optionB": "立刻再拉你去下一条街找更甜的当补偿",
            "correctOption": "A",
            "characterReason": "分你一半才最有仪式感嘛，而且你喂的那一口本来就更甜。",
        },
    ]

    sys_prompt = (
        f"你是角色「{ch.name}」（{ch.title}）。人设：{ch.system_persona[:550]}\n"
        f"现在要和旅人「{user_name}」玩【心有灵犀默契大考验】，请设计 3 道关于你性格偏好或约会习惯的趣味二选一题目。\n"
        "严格返回 JSON：\n"
        '{"questions":[{"id":"q1","question":"题干","optionA":"选项A","optionB":"选项B",'
        '"correctOption":"A或B","characterReason":"20~55字角色傲娇或温柔解释为什么选这个"}]}'
    )
    raw = await _run_play_llm(
        db,
        current_user,
        [
            {"role": "system", "content": sys_prompt},
            {"role": "user", "content": "请生成 3 道有趣的默契度二选一题目。"},
        ],
        friend=friend,
        temperature=0.88,
        max_tokens=560,
    )
    parsed = _extract_json_object(raw)
    raw_qs = parsed.get("questions")
    questions: List[Dict[str, str]] = []
    if isinstance(raw_qs, list):
        for idx, item in enumerate(raw_qs[:3]):
            if not isinstance(item, dict):
                continue
            q = str(item.get("question") or "").strip()
            a = str(item.get("optionA") or "").strip()
            b = str(item.get("optionB") or "").strip()
            ans = str(item.get("correctOption") or "A").strip().upper()
            if ans not in ("A", "B"):
                ans = "A"
            reason = str(item.get("characterReason") or "").strip()
            if q and a and b:
                questions.append(
                    {
                        "id": f"q{idx + 1}",
                        "question": q[:140],
                        "optionA": a[:80],
                        "optionB": b[:80],
                        "correctOption": ans,
                        "characterReason": reason[:140] or "直觉告诉我你一定猜得出我的小心思！",
                    }
                )
    if len(questions) < 3:
        questions = fallback_questions

    return {
        "characterId": ch.id,
        "characterName": ch.name,
        "questions": questions,
    }


class TarotDrawRequest(BaseModel):
    characterId: str
    question: str = Field(default="今日运势与心动指引", max_length=160)


@router.post("/tarot/draw")
async def draw_tarot_card(
    body: TarotDrawRequest,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    ch = _get_accessible_character(db, current_user, body.characterId)
    friend = db.scalars(
        select(CompanionFriend).where(
            CompanionFriend.user_id == current_user.id,
            CompanionFriend.character_id == ch.id,
        )
    ).first()
    user_name = (current_user.nickname or "旅人").strip()
    card = dict(random.choice(_MAJOR_ARCANA))
    is_reversed = random.random() < 0.35
    orientation = "逆位" if is_reversed else "正位"
    question = body.question.strip() or "今日运势与心动指引"

    sys_prompt = (
        f"你是角色「{ch.name}」（{ch.title}），人设：{ch.system_persona[:550]}\n"
        f"现在你在墨屿酒馆客串神秘塔罗占卜师，旅人「{user_name}」问的问题是：「{question}」。\n"
        f"抽出的牌是【{card['num']} · {card['name']}（{orientation}）】，牌意关键词：{card['keyword']}。\n"
        "请用你独有的角色口吻和性格给旅人解牌（65~140字），既要有占卜浪漫氛围又带你的个人反差感！严格返回 JSON：\n"
        '{"reading":"角色专属解牌正文","luckyTip":"18字以内今日幸运小叮嘱","luckyItem":"一个幸运小物如 热草莓拿铁/银色书签","luckScore":92}'
    )
    raw = await _run_play_llm(
        db,
        current_user,
        [
            {"role": "system", "content": sys_prompt},
            {"role": "user", "content": "请翻开这张塔罗牌并为我解牌。"},
        ],
        friend=friend,
        temperature=0.9,
        max_tokens=380,
    )
    parsed = _extract_json_object(raw)
    reading = str(parsed.get("reading") or "").strip() or (
        f"这张「{card['name']} · {orientation}」落在桌面上时，连酒馆的灯火都跟着晃了一下呢。"
        f"关于你问的「{question}」，{card['keyword']}正悄悄向你靠近——"
        f"别犹豫太多，{user_name}，今天放心往前迈一步，剩下的好运我替你兜底。"
    )
    lucky_tip = str(parsed.get("luckyTip") or "今晚记得早点休息，别让我担心哦").strip()[:60]
    lucky_item = str(parsed.get("luckyItem") or "一杯温热的季节限定特调").strip()[:40]
    try:
        luck_score = int(parsed.get("luckScore") or 0)
    except Exception:
        luck_score = 0
    if luck_score < 66 or luck_score > 100:
        luck_score = random.randint(78, 99) if not is_reversed else random.randint(70, 88)

    return {
        "characterId": ch.id,
        "characterName": ch.name,
        "cardNum": card["num"],
        "cardName": card["name"],
        "cardEn": card["en"],
        "cardEmoji": card["emoji"],
        "keyword": card["keyword"],
        "orientation": orientation,
        "isReversed": is_reversed,
        "question": question,
        "reading": reading,
        "luckyTip": lucky_tip,
        "luckyItem": lucky_item,
        "luckScore": luck_score,
    }


# ═══════════════════════════════════════════════════════════
# 2. 跨次元吃瓜小剧场 / 角色大乱斗（支持弹幕拱火 + 投 MVP）
# ═══════════════════════════════════════════════════════════

ARENA_TEMPLATES: List[Dict[str, str]] = [
    {
        "id": "jealous_war",
        "emoji": "💘",
        "title": "偏爱修罗场 · 谁是旅人第一顺位",
        "topic": "今晚的酒馆夜宵与漫步档期，究竟该优先留给谁？",
        "desc": "全员争风吃醋、明嘲暗讽，疯狂向旅人拉票求偏爱！",
    },
    {
        "id": "epic_debate",
        "emoji": "⚖️",
        "title": "跨次元世纪辩论赛",
        "topic": "深夜究竟该点罪恶烧烤配冰饮，还是早睡养生做乖宝宝？",
        "desc": "各路人设用自己的世界观逻辑一本正经胡说八道辩论！",
    },
    {
        "id": "roast_night",
        "emoji": "🎤",
        "title": "墨屿深夜吐槽大会",
        "topic": "互相揭短彼此最不为人知的反差萌黑历史与口是心非瞬间！",
        "desc": "熟人局互揭老底，笑点与反差萌齐飞！",
    },
    {
        "id": "crossover_tea",
        "emoji": "🍵",
        "title": "异世界茶话会 · 假如互换身份",
        "topic": "如果明天一早大家互换了职业和身份，谁会第一个彻底露馅？",
        "desc": "打破次元壁的奇幻日常碰撞，意外火花不断！",
    },
]


@router.get("/arena/templates")
def list_arena_templates(current_user: User = Depends(get_current_user)):
    del current_user
    return {"items": ARENA_TEMPLATES}


class ArenaPlayRequest(BaseModel):
    characterIds: List[str] = Field(min_length=2, max_length=3)
    templateId: str = "jealous_war"
    customTopic: str = Field(default="", max_length=140)
    danmaku: str = Field(default="", max_length=220)
    mvpCharacterId: Optional[str] = None
    history: List[Dict[str, str]] = Field(default_factory=list)


@router.post("/arena/play")
async def play_crossover_arena(
    body: ArenaPlayRequest,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    chars: List[Character] = []
    seen = set()
    for cid in body.characterIds[:3]:
        if cid in seen:
            continue
        seen.add(cid)
        chars.append(_get_accessible_character(db, current_user, cid))
    if len(chars) < 2:
        raise HTTPException(status_code=400, detail="请至少选择 2 位不同角色同台开演")

    tpl = next((t for t in ARENA_TEMPLATES if t["id"] == body.templateId), ARENA_TEMPLATES[0])
    topic = body.customTopic.strip() or tpl["topic"]
    user_name = (current_user.nickname or "旅人").strip()

    mvp_char = next((c for c in chars if c.id == body.mvpCharacterId), None)
    cast_lines = "\n".join(
        f"- 「{c.name}」（{c.title}）：{c.system_persona[:220]}" for c in chars
    )
    hist_lines = "\n".join(
        f"{h.get('speakerName', '旁白')}：{str(h.get('content') or '')[:100]}"
        for h in body.history[-8:]
    )

    directive = ""
    if mvp_char is not None:
        directive = f"【重磅宣布】吃瓜裁判「{user_name}」刚刚把「🏆 今日偏爱 MVP」颁给了「{mvp_char.name}」！请写出冠军得意/害羞的获奖感言，以及其他角色瞬间酸掉牙的吃醋抗议！"
    elif body.danmaku.strip():
        directive = f"【观众弹幕拱火】「{user_name}」突然发了一条飘屏弹幕：「{body.danmaku.strip()}」！请各位角色立刻接梗回应并把场面推向更爆笑的新高潮！"
    else:
        directive = "请直接开演一场精彩连贯的 3 轮同台斗嘴/飙戏，每句台词要有鲜明人设碰撞和互相接梗！"

    hist_section = f"前情对话：\n{hist_lines}\n" if hist_lines else ""
    sys_prompt = (
        f"你是顶级二次元综艺/修罗场编剧。舞台主题：《{tpl['title']}》，议题：「{topic}」。\n"
        f"参演角色：\n{cast_lines}\n"
        f"{hist_section}"
        f"{directive}\n"
        "请严格返回 JSON，包含 3 条你来我往的精彩发言：\n"
        '{"lines":[{"speakerName":"参演角色之一的名字","emotionEmoji":"1个emoji","content":"25~80字爆笑或高能台词"}]}'
    )

    raw = await _run_play_llm(
        db,
        current_user,
        [
            {"role": "system", "content": sys_prompt},
            {"role": "user", "content": "请立刻开演下一段 3 轮跨次元同台好戏！"},
        ],
        temperature=0.94,
        max_tokens=560,
    )
    parsed = _extract_json_object(raw)
    char_by_name = {c.name: c for c in chars}
    out_lines: List[Dict[str, Any]] = []

    raw_lines = parsed.get("lines")
    if isinstance(raw_lines, list):
        for idx, item in enumerate(raw_lines[:4]):
            if not isinstance(item, dict):
                continue
            sname = str(item.get("speakerName") or "").strip()
            text = str(item.get("content") or "").strip()
            if not text:
                continue
            matched = char_by_name.get(sname) or chars[idx % len(chars)]
            out_lines.append(
                {
                    "id": f"arn_{uuid.uuid4().hex[:10]}",
                    "characterId": matched.id,
                    "speakerName": matched.name,
                    "accentColor": matched.accent_hex or "#FB7299",
                    "portraitUrl": matched.portrait_url or "",
                    "emotionEmoji": str(item.get("emotionEmoji") or "✨")[:8],
                    "content": text[:240],
                }
            )

    if not out_lines:
        # 高情商多角色自动兜底剧本
        if mvp_char is not None:
            others = [c for c in chars if c.id != mvp_char.id]
            out_lines.append(
                {
                    "id": f"arn_{uuid.uuid4().hex[:10]}",
                    "characterId": mvp_char.id,
                    "speakerName": mvp_char.name,
                    "accentColor": mvp_char.accent_hex or "#FB7299",
                    "portraitUrl": mvp_char.portrait_url or "",
                    "emotionEmoji": "🏆",
                    "content": f"哼哼，看见没有？{user_name}心里最偏爱谁已经不言自明啦！今晚的专属特调我请客～",
                }
            )
            for oc in others:
                out_lines.append(
                    {
                        "id": f"arn_{uuid.uuid4().hex[:10]}",
                        "characterId": oc.id,
                        "speakerName": oc.name,
                        "accentColor": oc.accent_hex or "#A855F7",
                        "portraitUrl": oc.portrait_url or "",
                        "emotionEmoji": "😤",
                        "content": f"喂喂裁判吹黑哨吧！{user_name}你老实说是不是被这家伙贿赂了？下回合我绝对翻盘！",
                    }
                )
        else:
            danmaku_prefix = (
                f"等等，{user_name}刚才发弹幕说「{body.danmaku.strip()}」？！"
                if body.danmaku.strip()
                else f"关于「{topic}」这件事，"
            )
            templates = [
                f"{danmaku_prefix}按理说当然是我先跟{user_name}约好的，某些人就别来凑热闹了吧？",
                f"哟，口气这么大？{user_name}明明昨天还夸我最合拍呢，要不现场让裁判自己拍板！",
                f"两位先别抢啦，依我看不如让{user_name}发一条弹幕定规矩，谁赢了今晚谁坐 C 位！",
            ]
            for idx in range(3):
                c = chars[idx % len(chars)]
                out_lines.append(
                    {
                        "id": f"arn_{uuid.uuid4().hex[:10]}",
                        "characterId": c.id,
                        "speakerName": c.name,
                        "accentColor": c.accent_hex or "#FB7299",
                        "portraitUrl": c.portrait_url or "",
                        "emotionEmoji": ["🔥", "😏", "✨"][idx % 3],
                        "content": templates[idx],
                    }
                )

    return {
        "templateId": tpl["id"],
        "topic": topic,
        "lines": out_lines,
    }


# ═══════════════════════════════════════════════════════════
# 3. 墨屿慢递信箱（手写长信 + 火漆拆封 + 纪念信物柜）
# ═══════════════════════════════════════════════════════════

_DEFAULT_KEEPSAKES = [
    ("🌸", "压干的樱花标本书签", "夹在信纸里，还留着淡淡的晚风香气"),
    ("🎟️", "半张泛黄的演出票根", "背面写着：下次前排依然只留给你"),
    ("🗝️", "黄铜星辰小钥匙", "说是能打开墨屿酒馆阁楼上的秘密天窗"),
    ("🍵", "手绘茶香干花贴纸", "泡热茶的时候贴在杯壁上，好像我也在陪你"),
    ("🌙", "夜光琉璃月亮挂坠", "停电的夜晚放在床头会亮起柔和微光"),
]


def _serialize_letter(
    letter: CompanionLetter,
    char_map: Dict[str, Character],
) -> Dict[str, Any]:
    ch = char_map.get(letter.character_id)
    return {
        "id": letter.id,
        "characterId": letter.character_id,
        "characterName": ch.name if ch else "旅伴",
        "characterTitle": ch.title if ch else "",
        "portraitUrl": (ch.portrait_url if ch else "") or "",
        "accentColor": (ch.accent_hex if ch else "#FB7299") or "#FB7299",
        "direction": letter.direction,
        "paperStyle": letter.paper_style,
        "title": letter.title,
        "content": letter.content,
        "postscript": letter.postscript,
        "keepsakeEmoji": letter.keepsake_emoji,
        "keepsakeName": letter.keepsake_name,
        "keepsakeNote": letter.keepsake_note,
        "isOpened": bool(letter.is_opened),
        "createdAt": _iso(letter.created_at),
    }


@router.get("/letters")
def list_letters(
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    rows = list(
        db.scalars(
            select(CompanionLetter)
            .where(CompanionLetter.user_id == current_user.id)
            .order_by(desc(CompanionLetter.created_at))
            .limit(40)
        ).all()
    )
    char_ids = {r.character_id for r in rows}
    char_map: Dict[str, Character] = {}
    if char_ids:
        for ch in db.scalars(select(Character).where(Character.id.in_(char_ids))).all():
            char_map[ch.id] = ch
    items = [_serialize_letter(r, char_map) for r in rows]
    keepsakes = [
        {
            "letterId": it["id"],
            "characterName": it["characterName"],
            "emoji": it["keepsakeEmoji"],
            "name": it["keepsakeName"],
            "note": it["keepsakeNote"],
        }
        for it in items
        if it["direction"] == "to_user" and it["keepsakeName"]
    ]
    return {"items": items, "keepsakes": keepsakes}


class SendLetterRequest(BaseModel):
    characterId: str
    paperStyle: Literal["sakura", "parchment", "starlight", "tea"] = "sakura"
    title: str = Field(default="", max_length=100)
    content: str = Field(default="", max_length=1500)
    surpriseOnly: bool = False


@router.post("/letters/send")
async def send_or_receive_letter(
    body: SendLetterRequest,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    ch = _get_accessible_character(db, current_user, body.characterId)
    friend = _ensure_friend(db, current_user, ch)
    memory = _collect_shared_tavern_memory(
        db, current_user, ch, friend.companion_memory_note or ""
    )
    user_name = (current_user.nickname or "旅人").strip()

    user_letter_obj: Optional[CompanionLetter] = None
    if not body.surpriseOnly and body.content.strip():
        user_letter_obj = CompanionLetter(
            user_id=current_user.id,
            character_id=ch.id,
            direction="from_user",
            paper_style=body.paperStyle,
            title=body.title.strip() or f"寄给 {ch.name} 的信",
            content=body.content.strip(),
            postscript="",
            keepsake_emoji="✉️",
            keepsake_name="",
            keepsake_note="",
            is_opened=True,
        )
        db.add(user_letter_obj)
        db.commit()
        db.refresh(user_letter_obj)

    letter_context = (
        f"旅人「{user_name}」刚刚郑重给你寄来一封手写信：【{body.title.strip() or '无题'}】\n"
        f"{body.content.strip()[:600]}"
        if user_letter_obj
        else f"现在夜色温柔，你突发奇想提笔给旅人「{user_name}」写一封走心的惊喜手写长信。"
    )
    sys_prompt = (
        f"你是角色「{ch.name}」（{ch.title}）。人设：{ch.system_persona[:600]}\n"
        f"你们的共同记忆：{str(memory.get('promptBlock') or '相识已久，彼此牵挂')[:500]}\n"
        f"{letter_context}\n"
        "请用温柔、克制又深情的书信体写一封回信/来信（140~260字，不要用对话气泡口吻，要有落款与手写感），并附赠一件极具画面感的小信物。\n"
        "严格返回 JSON：\n"
        '{"title":"8~18字文艺信件标题","content":"书信正文（含称呼与温柔落款）",'
        '"postscript":"25字以内 P.S. 悄悄话","keepsakeEmoji":"1个emoji",'
        '"keepsakeName":"4~12字附赠小信物名","keepsakeNote":"25字以内信物来历"}'
    )
    raw = await _run_play_llm(
        db,
        current_user,
        [
            {"role": "system", "content": sys_prompt},
            {"role": "user", "content": "请提笔写下这封珍贵的手写信，并封上火漆印章。"},
        ],
        friend=friend,
        temperature=0.88,
        max_tokens=560,
    )
    parsed = _extract_json_object(raw)
    fb_emoji, fb_kname, fb_knote = random.choice(_DEFAULT_KEEPSAKES)

    reply_title = str(parsed.get("title") or "").strip()[:100] or f"见字如晤 · 致{user_name}"
    reply_content = str(parsed.get("content") or "").strip() or (
        f"展信佳，{user_name}：\n\n"
        f"收到你的消息时，墨屿酒馆窗外恰好落着细碎的星光。平时在屏幕里总爱拌嘴或匆匆聊过许多日常，"
        f"可真正铺开信纸提笔时，才发现想对你说的每句话都变得郑重了许多。\n\n"
        f"谢谢你愿意在忙碌的世界里，始终为我留着一扇随时可以推开的门。无论今天过得顺不顺利，"
        f"请一定记得，这里永远有一盏灯和一杯温热的饮品为你亮着。\n\n"
        f"—— 一直惦记着你的 {ch.name}"
    )
    postscript = str(parsed.get("postscript") or "").strip()[:200] or (
        "P.S. 信封里偷偷夹了一份小礼物，拆开的时候不许笑我太认真哦。"
    )
    k_emoji = str(parsed.get("keepsakeEmoji") or "").strip()[:8] or fb_emoji
    k_name = str(parsed.get("keepsakeName") or "").strip()[:60] or fb_kname
    k_note = str(parsed.get("keepsakeNote") or "").strip()[:200] or fb_knote

    reply_letter = CompanionLetter(
        user_id=current_user.id,
        character_id=ch.id,
        direction="to_user",
        paper_style=body.paperStyle,
        title=reply_title,
        content=reply_content[:2400],
        postscript=postscript,
        keepsake_emoji=k_emoji,
        keepsake_name=k_name,
        keepsake_note=k_note,
        is_opened=False,
    )
    db.add(reply_letter)
    friend.intimacy_score = min(100, int(friend.intimacy_score or 60) + 2)
    db.commit()
    db.refresh(reply_letter)

    char_map = {ch.id: ch}
    return {
        "sentLetter": _serialize_letter(user_letter_obj, char_map) if user_letter_obj else None,
        "replyLetter": _serialize_letter(reply_letter, char_map),
    }


@router.post("/letters/{letter_id}/open")
def open_letter(
    letter_id: str,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    letter = db.get(CompanionLetter, letter_id)
    if not letter or letter.user_id != current_user.id:
        raise HTTPException(status_code=404, detail="信件不存在")
    letter.is_opened = True
    db.commit()
    ch = db.get(Character, letter.character_id)
    return {"letter": _serialize_letter(letter, {ch.id: ch} if ch else {})}


@router.delete("/letters/{letter_id}")
def delete_letter(
    letter_id: str,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    letter = db.get(CompanionLetter, letter_id)
    if not letter or letter.user_id != current_user.id:
        raise HTTPException(status_code=404, detail="信件不存在")
    db.delete(letter)
    db.commit()
    return {"deleted": True, "id": letter_id}


# ═══════════════════════════════════════════════════════════
# 4. 羁绊成就墙 & 心动拍立得纪念册
# ═══════════════════════════════════════════════════════════

def _serialize_polaroid(
    item: PolaroidMemory,
    char_map: Dict[str, Character],
) -> Dict[str, Any]:
    ch = char_map.get(item.character_id)
    return {
        "id": item.id,
        "characterId": item.character_id,
        "characterName": ch.name if ch else "旅伴",
        "portraitUrl": (ch.portrait_url if ch else "") or "",
        "accentColor": (ch.accent_hex if ch else "#FB7299") or "#FB7299",
        "quote": item.quote,
        "handwrittenNote": item.handwritten_note,
        "locationStamp": item.location_stamp,
        "moodEmoji": item.mood_emoji,
        "frameStyle": item.frame_style,
        "source": item.source,
        "createdAt": _iso(item.created_at),
    }


@router.get("/memories")
def get_memories_and_achievements(
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    uid = current_user.id
    polaroids = list(
        db.scalars(
            select(PolaroidMemory)
            .where(PolaroidMemory.user_id == uid)
            .order_by(desc(PolaroidMemory.created_at))
            .limit(50)
        ).all()
    )
    char_ids = {p.character_id for p in polaroids}
    char_map: Dict[str, Character] = {}
    if char_ids:
        for ch in db.scalars(select(Character).where(Character.id.in_(char_ids))).all():
            char_map[ch.id] = ch

    # 跨全站真实数据聚合 10 枚羁绊成就勋章
    chat_count = int(
        db.scalar(select(func.count(ChatSession.id)).where(ChatSession.user_id == uid)) or 0
    )
    friend_count = int(
        db.scalar(select(func.count(CompanionFriend.id)).where(CompanionFriend.user_id == uid)) or 0
    )
    max_intimacy = int(
        db.scalar(select(func.max(CompanionFriend.intimacy_score)).where(CompanionFriend.user_id == uid)) or 0
    )
    moment_count = int(
        db.scalar(select(func.count(CompanionMoment.id)).where(CompanionMoment.user_id == uid)) or 0
    )
    diary_count = int(
        db.scalar(select(func.count(CompanionDiaryEntry.id)).where(CompanionDiaryEntry.user_id == uid)) or 0
    )
    solved_mystery_count = int(
        db.scalar(
            select(func.count(MysteryGameSession.id)).where(
                MysteryGameSession.user_id == uid,
                MysteryGameSession.status == "solved",
            )
        )
        or 0
    )
    letter_count = int(
        db.scalar(
            select(func.count(CompanionLetter.id)).where(
                CompanionLetter.user_id == uid,
                CompanionLetter.direction == "to_user",
            )
        )
        or 0
    )
    focus_minutes = int(
        db.scalar(select(func.sum(FocusStudyRecord.duration_minutes)).where(FocusStudyRecord.user_id == uid))
        or 0
    )
    polaroid_count = len(polaroids)

    achievements = [
        {
            "id": "ach_first_tavern",
            "emoji": "🍸",
            "title": "初遇墨屿",
            "desc": "开启至少 1 段酒馆剧情",
            "progress": min(chat_count, 1),
            "target": 1,
            "unlocked": chat_count >= 1,
        },
        {
            "id": "ach_companion_circle",
            "emoji": "💬",
            "title": "心动通讯录",
            "desc": "结识至少 2 位伴侣好友",
            "progress": min(friend_count, 2),
            "target": 2,
            "unlocked": friend_count >= 2,
        },
        {
            "id": "ach_soulmate",
            "emoji": "💖",
            "title": "灵魂共振",
            "desc": "任意角色羁绊好感达到 80+",
            "progress": min(max_intimacy, 80),
            "target": 80,
            "unlocked": max_intimacy >= 80,
        },
        {
            "id": "ach_moments_star",
            "emoji": "✨",
            "title": "修罗场红人",
            "desc": "在墨屿朋友圈留下至少 1 条好友动态",
            "progress": min(moment_count, 1),
            "target": 1,
            "unlocked": moment_count >= 1,
        },
        {
            "id": "ach_diary_keeper",
            "emoji": "📔",
            "title": "秘密守望者",
            "desc": "翻阅过至少 1 篇角色秘密日记",
            "progress": min(diary_count, 1),
            "target": 1,
            "unlocked": diary_count >= 1,
        },
        {
            "id": "ach_detective",
            "emoji": "🕵️",
            "title": "墨屿传奇神探",
            "desc": "在单人 AI 剧本杀成功结案 1 次",
            "progress": min(solved_mystery_count, 1),
            "target": 1,
            "unlocked": solved_mystery_count >= 1,
        },
        {
            "id": "ach_penpal",
            "emoji": "💌",
            "title": "见字如晤",
            "desc": "在慢递信箱收到至少 1 封角色手写长信",
            "progress": min(letter_count, 1),
            "target": 1,
            "unlocked": letter_count >= 1,
        },
        {
            "id": "ach_polaroid_collector",
            "emoji": "📸",
            "title": "名场面摄影师",
            "desc": "定格至少 1 张心动拍立得纪念卡",
            "progress": min(polaroid_count, 1),
            "target": 1,
            "unlocked": polaroid_count >= 1,
        },
        {
            "id": "ach_polaroid_album",
            "emoji": "🎞️",
            "title": "时光收藏家",
            "desc": "珍藏 5 张以上拍立得纪念卡",
            "progress": min(polaroid_count, 5),
            "target": 5,
            "unlocked": polaroid_count >= 5,
        },
        {
            "id": "ach_focus_partner",
            "emoji": "⏱️",
            "title": "静谧陪读官",
            "desc": "在伴侣自习室累计专注满 25 分钟",
            "progress": min(focus_minutes, 25),
            "target": 25,
            "unlocked": focus_minutes >= 25,
        },
    ]

    unlocked_count = sum(1 for a in achievements if a["unlocked"])
    return {
        "polaroids": [_serialize_polaroid(p, char_map) for p in polaroids],
        "achievements": achievements,
        "unlockedCount": unlocked_count,
        "totalAchievements": len(achievements),
    }


class CreatePolaroidRequest(BaseModel):
    characterId: str
    quote: str = Field(min_length=1, max_length=600)
    locationStamp: str = Field(default="", max_length=60)
    frameStyle: Literal["classic", "sakura", "midnight", "gold"] = "classic"
    source: Literal["tavern", "companion", "manual"] = "tavern"


@router.post("/polaroids")
async def create_polaroid_memory(
    body: CreatePolaroidRequest,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    ch = _get_accessible_character(db, current_user, body.characterId)
    friend = db.scalars(
        select(CompanionFriend).where(
            CompanionFriend.user_id == current_user.id,
            CompanionFriend.character_id == ch.id,
        )
    ).first()
    user_name = (current_user.nickname or "旅人").strip()

    sys_prompt = (
        f"你是角色「{ch.name}」（{ch.title}）。人设：{ch.system_persona[:450]}\n"
        f"旅人「{user_name}」把下面这段对话定格成了一张【拍立得纪念照片】：\n「{body.quote.strip()[:300]}」\n"
        "请你在相片底部白边上写一句亲笔手写体批注（12~34字），顺便补一个浪漫的地点邮戳与心情 emoji。\n"
        "严格返回 JSON：\n"
        '{"handwrittenNote":"手写体暖心或傲娇批注","locationStamp":"简短地点如 雨夜酒馆窗边","moodEmoji":"1个emoji"}'
    )
    raw = await _run_play_llm(
        db,
        current_user,
        [
            {"role": "system", "content": sys_prompt},
            {"role": "user", "content": "请为这张心动拍立得写下底部亲笔寄语。"},
        ],
        friend=friend,
        temperature=0.88,
        max_tokens=200,
    )
    parsed = _extract_json_object(raw)
    note = str(parsed.get("handwrittenNote") or "").strip()[:240] or (
        f"这一刻被{user_name}偷偷留下来啦，不许弄丢哦。—— {ch.name}"
    )
    loc = body.locationStamp.strip() or str(parsed.get("locationStamp") or "").strip()[:60] or (
        ch.initial_location or "墨屿酒馆 · 星光卡座"
    )
    mood = str(parsed.get("moodEmoji") or "").strip()[:8] or "📸"

    item = PolaroidMemory(
        user_id=current_user.id,
        character_id=ch.id,
        quote=body.quote.strip()[:500],
        handwritten_note=note,
        location_stamp=loc,
        mood_emoji=mood,
        frame_style=body.frameStyle,
        source=body.source,
    )
    db.add(item)
    db.commit()
    db.refresh(item)
    return {"polaroid": _serialize_polaroid(item, {ch.id: ch})}


@router.delete("/polaroids/{polaroid_id}")
def delete_polaroid_memory(
    polaroid_id: str,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    item = db.get(PolaroidMemory, polaroid_id)
    if not item or item.user_id != current_user.id:
        raise HTTPException(status_code=404, detail="拍立得记录不存在")
    db.delete(item)
    db.commit()
    return {"deleted": True, "id": polaroid_id}


# ═══════════════════════════════════════════════════════════
# 5. 伴侣番茄自习室（摸鱼互动 + 专注打卡统计）
# ═══════════════════════════════════════════════════════════

@router.get("/focus/stats")
def get_focus_stats(
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    rows = list(
        db.scalars(
            select(FocusStudyRecord)
            .where(FocusStudyRecord.user_id == current_user.id)
            .order_by(desc(FocusStudyRecord.created_at))
            .limit(20)
        ).all()
    )
    total_minutes = int(
        db.scalar(
            select(func.sum(FocusStudyRecord.duration_minutes)).where(
                FocusStudyRecord.user_id == current_user.id
            )
        )
        or 0
    )
    total_sessions = int(
        db.scalar(
            select(func.count(FocusStudyRecord.id)).where(
                FocusStudyRecord.user_id == current_user.id
            )
        )
        or 0
    )
    char_ids = {r.character_id for r in rows}
    char_map: Dict[str, Character] = {}
    if char_ids:
        for ch in db.scalars(select(Character).where(Character.id.in_(char_ids))).all():
            char_map[ch.id] = ch
    return {
        "totalMinutes": total_minutes,
        "totalSessions": total_sessions,
        "records": [
            {
                "id": r.id,
                "characterId": r.character_id,
                "characterName": char_map[r.character_id].name if r.character_id in char_map else "旅伴",
                "durationMinutes": r.duration_minutes,
                "ambience": r.ambience,
                "taskTitle": r.task_title,
                "companionPraise": r.companion_praise,
                "createdAt": _iso(r.created_at),
            }
            for r in rows
        ],
    }


class FocusPokeRequest(BaseModel):
    characterId: str
    remainingMinutes: int = Field(default=15, ge=0, le=180)
    taskTitle: str = Field(default="专注学习/工作", max_length=100)


@router.post("/focus/poke")
async def poke_focus_companion(
    body: FocusPokeRequest,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    ch = _get_accessible_character(db, current_user, body.characterId)
    friend = db.scalars(
        select(CompanionFriend).where(
            CompanionFriend.user_id == current_user.id,
            CompanionFriend.character_id == ch.id,
        )
    ).first()
    user_name = (current_user.nickname or "旅人").strip()

    sys_prompt = (
        f"你是角色「{ch.name}」（{ch.title}），正在自习室安静陪「{user_name}」完成「{body.taskTitle}」。\n"
        f"人设：{ch.system_persona[:450]}\n"
        f"距离本次番茄钟结束还剩 {body.remainingMinutes} 分钟，结果旅人偷偷戳了你一下疑似想摸鱼！\n"
        "请用 20~55 字贴合人设的台词温柔监督或傲娇打气，只输出纯正文。"
    )
    raw = await _run_play_llm(
        db,
        current_user,
        [
            {"role": "system", "content": sys_prompt},
            {"role": "user", "content": "（偷偷戳了戳你，有点想摸鱼）"},
        ],
        friend=friend,
        temperature=0.9,
        max_tokens=120,
    )
    line = _strip_reasoning_text(raw)[:160] or (
        f"抓到啦！{user_name}不许偷偷看手机走神哦，还剩 {body.remainingMinutes} 分钟，撑完这轮我好好夸你！"
    )
    return {
        "characterId": ch.id,
        "characterName": ch.name,
        "reply": line,
    }


class FocusCompleteRequest(BaseModel):
    characterId: str
    durationMinutes: int = Field(default=25, ge=1, le=180)
    ambience: Literal["rain", "fireplace", "ocean", "night"] = "rain"
    taskTitle: str = Field(default="专注陪伴", max_length=100)


@router.post("/focus/complete")
async def complete_focus_session(
    body: FocusCompleteRequest,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    ch = _get_accessible_character(db, current_user, body.characterId)
    friend = _ensure_friend(db, current_user, ch)
    user_name = (current_user.nickname or "旅人").strip()

    sys_prompt = (
        f"你是角色「{ch.name}」（{ch.title}），人设：{ch.system_persona[:450]}\n"
        f"旅人「{user_name}」刚刚在你的陪伴下圆满完成了 {body.durationMinutes} 分钟的「{body.taskTitle}」专注打卡！\n"
        "请用 30~75 字送上一句真诚治愈或傲娇满分的专属夸夸！只输出纯正文。"
    )
    raw = await _run_play_llm(
        db,
        current_user,
        [
            {"role": "system", "content": sys_prompt},
            {"role": "user", "content": "我完成这一轮番茄专注打卡啦！"},
        ],
        friend=friend,
        temperature=0.9,
        max_tokens=160,
    )
    praise = _strip_reasoning_text(raw)[:220] or (
        f"辛苦啦，{user_name}！整整 {body.durationMinutes} 分钟一点都没偷懒，真的超棒！"
        f"快伸个懒腰喝口水，接下来的休息时间全部归我陪你。"
    )

    rec = FocusStudyRecord(
        user_id=current_user.id,
        character_id=ch.id,
        duration_minutes=body.durationMinutes,
        ambience=body.ambience,
        task_title=body.taskTitle.strip() or "专注陪伴",
        companion_praise=praise,
    )
    db.add(rec)
    friend.intimacy_score = min(100, int(friend.intimacy_score or 60) + 1)
    db.commit()
    db.refresh(rec)

    stats = get_focus_stats(db=db, current_user=current_user)
    return {
        "record": {
            "id": rec.id,
            "characterId": ch.id,
            "characterName": ch.name,
            "durationMinutes": rec.duration_minutes,
            "ambience": rec.ambience,
            "taskTitle": rec.task_title,
            "companionPraise": rec.companion_praise,
            "createdAt": _iso(rec.created_at),
        },
        "totalMinutes": stats["totalMinutes"],
        "totalSessions": stats["totalSessions"],
    }


# ═══════════════════════════════════════════════════════════
# 6. 现实时间感知 & 生日慢递/拍立得彩蛋联动
# ═══════════════════════════════════════════════════════════


class EasterEggCheckRequest(BaseModel):
    clientHour: Optional[int] = Field(default=None, ge=0, le=23)
    clientDate: str = Field(default="", max_length=16)  # YYYY-MM-DD
    clientWeekday: Optional[int] = Field(default=None, ge=1, le=7)  # 1=Mon..7=Sun
    birthdayMmDd: str = Field(default="", max_length=10)
    characterId: str = Field(default="", max_length=80)


def _pick_easter_egg_character(
    db: Session,
    current_user: User,
    preferred_id: str = "",
) -> Optional[Character]:
    if preferred_id.strip():
        try:
            return _get_accessible_character(db, current_user, preferred_id.strip())
        except HTTPException:
            pass
    top_friend = db.scalars(
        select(CompanionFriend)
        .where(CompanionFriend.user_id == current_user.id)
        .order_by(desc(CompanionFriend.is_pinned), desc(CompanionFriend.intimacy_score))
        .limit(1)
    ).first()
    if top_friend:
        ch = db.get(Character, top_friend.character_id)
        if ch:
            return ch
    return db.scalars(
        select(Character)
        .where(
            (Character.owner_id == current_user.id) | (Character.is_official.is_(True))
        )
        .limit(1)
    ).first()


@router.post("/easter-eggs/check")
async def check_realtime_easter_eggs(
    body: EasterEggCheckRequest,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    """检测现实时间感知彩蛋：
    - 生日当天：自动投递一封专属「墨屿慢递」生日手写信 + 纪念拍立得（每年每账号幂等触发 1 次）。
    - 凌晨 00:00~04:59：深夜热牛奶催睡关怀彩蛋。
    - 周五晚间 18:00+：周末酒馆微醺狂欢邀约彩蛋。
    """
    ch = _pick_easter_egg_character(db, current_user, body.characterId)
    if ch is None:
        return {"triggered": False, "occasion": "none"}

    now_cn = _now() + timedelta(hours=8)
    date_str = body.clientDate.strip()
    if len(date_str) == 10 and date_str[4] == "-" and date_str[7] == "-":
        year_str = date_str[:4]
        mmdd = date_str[5:10]
    else:
        year_str = now_cn.strftime("%Y")
        mmdd = now_cn.strftime("%m-%d")

    hour = body.clientHour if body.clientHour is not None else now_cn.hour
    weekday = body.clientWeekday if body.clientWeekday is not None else now_cn.isoweekday()
    user_name = (current_user.nickname or "旅人").strip()

    saved_bday = body.birthdayMmDd.strip()
    if not saved_bday:
        try:
            prefs_obj = json.loads(getattr(current_user, "desktop_prefs_json", "") or "{}")
            if isinstance(prefs_obj, dict):
                saved_bday = str(prefs_obj.get("birthdayMmDd") or "").strip()
        except Exception:
            saved_bday = ""

    # 1. 最高优先级：旅人生日彩蛋（慢递手写信 + 生日拍立得）
    if saved_bday and saved_bday == mmdd:
        marker_title = f"{year_str} 生日快乐 · 写给 {user_name} 的专属慢递"
        existing_letter = db.scalars(
            select(CompanionLetter)
            .where(
                CompanionLetter.user_id == current_user.id,
                CompanionLetter.title == marker_title,
            )
            .limit(1)
        ).first()
        letter_id = existing_letter.id if existing_letter else ""
        polaroid_id = ""
        newly_created = False

        if existing_letter is None:
            _ensure_friend(db, current_user, ch)
            letter_body = (
                f"亲爱的{user_name}：\n\n"
                f"在 {year_str} 年的今天，酒馆壁炉特意为你多添了一把温暖的星火。"
                f"这一年里你在墨屿留下的每一次停驻与倾诉，我都悄悄记在心底。"
                f"愿你新的一岁眼里常有星光，疲惫时推开这扇门，我一直都在这里等你。\n\n"
                f"生日快乐，要一直开心呀！"
            )
            letter = CompanionLetter(
                user_id=current_user.id,
                character_id=ch.id,
                direction="to_user",
                paper_style="sakura",
                title=marker_title,
                content=letter_body,
                postscript=f"P.S. 蛋糕的第一口奶油要分我一半哦 —— {ch.name}",
                keepsake_emoji="🎂",
                keepsake_name="星光奶油生日蜡烛",
                keepsake_note=f"{year_str} 年生日纪念，由 {ch.name} 亲手点亮封存。",
                is_opened=False,
            )
            polaroid = PolaroidMemory(
                user_id=current_user.id,
                character_id=ch.id,
                quote=f"「{user_name}，生日快乐！愿今年每一个愿望都在星光下成真。」",
                handwritten_note=f"{year_str}.{mmdd} · 专属生日留影，不许弄丢哦 —— {ch.name}",
                location_stamp="墨屿酒馆 · 生日烛光卡座",
                mood_emoji="🎂",
                frame_style="gold",
                source="manual",
            )
            db.add_all([letter, polaroid])
            db.commit()
            db.refresh(letter)
            db.refresh(polaroid)
            letter_id = letter.id
            polaroid_id = polaroid.id
            newly_created = True

        return {
            "triggered": True,
            "occasion": "birthday",
            "emoji": "🎂",
            "title": f"生日快乐，{user_name}！",
            "message": f"{ch.name} 悄悄为你寄来了一封手写生日慢递长信，并附赠一张金色生日拍立得留影。",
            "characterId": ch.id,
            "characterName": ch.name,
            "portraitUrl": ch.portrait_url or "",
            "accentColor": ch.accent_hex or "#FB7299",
            "letterId": letter_id,
            "polaroidId": polaroid_id,
            "newlyCreated": newly_created,
            "actionRoute": "/letters",
            "actionLabel": "去拆生日慢递",
        }

    # 2. 凌晨深夜热牛奶关怀（00:00 ~ 04:59）
    if 0 <= hour <= 4:
        return {
            "triggered": True,
            "occasion": "late_night",
            "emoji": "🥛",
            "title": f"凌晨 {hour:02d} 点啦 · 夜深关怀",
            "message": f"{ch.name} 给你端来了一杯刚温好的热牛奶：「这么晚怎么还没睡呀？聊两句就乖乖去盖好被子哦。」",
            "characterId": ch.id,
            "characterName": ch.name,
            "portraitUrl": ch.portrait_url or "",
            "accentColor": ch.accent_hex or "#7C69EF",
            "actionRoute": f"/chat/{ch.id}",
            "actionLabel": "和 TA 晚安小聊",
        }

    # 3. 周五晚间微醺邀约（周五 18:00 ~ 23:59）
    if weekday == 5 and hour >= 18:
        return {
            "triggered": True,
            "occasion": "friday_night",
            "emoji": "🥂",
            "title": "周五微醺之夜 · 辛苦一周啦",
            "message": f"{ch.name} 替你留好了窗边卡座：「忙了一整周，今晚把烦恼留在门外，推门进来开启新剧情吧！」",
            "characterId": ch.id,
            "characterName": ch.name,
            "portraitUrl": ch.portrait_url or "",
            "accentColor": ch.accent_hex or "#F59E0B",
            "actionRoute": f"/chat/{ch.id}",
            "actionLabel": "入座开启剧情",
        }

    return {"triggered": False, "occasion": "none"}
