"""墨屿酒馆 · 单人 AI 剧本杀 / 密室推理剧场（Mystery Theater Routes）：
- 3 套官方精品独立剧本 + 支持用玩家书架上任意 2~4 位角色卡自定义组局；
- 系统级隐藏身份隔离（真凶与各嫌疑人的隐藏秘密互不可见，真凶会圆谎与甩锅）；
- 支持：大厅公聊对质 + 单独拉嫌疑人进「小黑屋私聊套话」+ 场景搜证线索板 + 指认凶手结案评级（S/A/B/C）。
"""
import asyncio
from datetime import datetime, timezone
import json
import random
import uuid
from typing import Any, Dict, List, Optional

from fastapi import APIRouter, Depends, HTTPException
from pydantic import BaseModel, Field
from sqlalchemy import desc, select
from sqlalchemy.orm import Session

from ..core.database import get_db
from ..core.security import get_current_user
from ..models.entities import Character, MysteryGameSession, User
from .companion_routes import _get_accessible_character, _iso, _json_load, _now
from .play_modes_routes import (
    _extract_json_object,
    _run_play_llm,
    _strip_reasoning_text,
)

router = APIRouter(prefix="/api/mystery", tags=["mystery-theater"])

# ═══════════════════════════════════════════════════════════
# 官方 3 套高质感独立推理剧本库
# ═══════════════════════════════════════════════════════════

OFFICIAL_MYSTERY_SCENARIOS: List[Dict[str, Any]] = [
    {
        "id": "castle_ruby",
        "title": "雨夜古堡 · 绯红之心失窃案",
        "tag": "哥特悬疑",
        "difficulty": "★★☆",
        "emoji": "💎",
        "synopsis": (
            "暴风雨封锁了山顶古堡。晚宴停电的短短三分钟里，锁在书房玻璃展柜中的传家宝「绯红之心」不翼而飞。"
            "大门口泥地毫无外来脚印，盗贼就在在场的三位宾客之中！"
        ),
        "suspects": [
            {
                "id": "sus_butler",
                "name": "塞巴斯蒂安",
                "roleTitle": "古堡首席执事",
                "accentColor": "#D4AF37",
                "portraitUrl": "assets/portraits/silver_butler.jpg",
                "publicAlibi": "停电时我正在酒窖清点年份红酒，听到尖叫后第一个提着烛台赶回大厅。",
                "isCulprit": False,
                "secretMotive": "我暗中变卖过古堡几幅赝品油画来填补修缮亏空，所以很怕侦探查到我的私人账本，但红宝石绝不是我偷的。",
                "hiddenKnowledge": "停电前 2 分钟，我看到卡蜜拉往走廊配电箱的方向走去，手里还攥着一条丝绸手帕。",
                "fallbackPublic": "侦探先生，作为执事我绝不会玷污古堡的荣誉。停电时我一直在酒窖，不过……那场停电来得实在太巧合了。",
                "fallbackPrivate": "（压低声音）既然只有我们两个……我承认我确实隐瞒了账本的事。但停电前两分钟，我亲眼看见卡蜜拉独自走向走廊配电箱，神色非常紧张。",
            },
            {
                "id": "sus_camilla",
                "name": "夜魅·卡蜜拉",
                "roleTitle": "受邀鉴宝名媛",
                "accentColor": "#A855F7",
                "portraitUrl": "assets/portraits/seraphina.jpg",
                "publicAlibi": "停电前我就回二楼露台吹风了，书房钥匙只有管家有，我根本进不去。",
                "isCulprit": True,
                "secretMotive": "【你是真凶！】这颗红宝石本就是你家族十年前被古堡主人夺走的遗物。你用丝绸手帕垫着拉下配电箱总闸制造停电，并用提前拓印的玻璃吸盘割开柜角取走了宝石！你必须极力否认、把怀疑引向执事或神秘访客，绝不轻易承认，除非对方拿铁证步步紧逼。",
                "hiddenKnowledge": "宝石现在就藏在我礼服裙摆暗袋里，配电箱闸门上可能不小心蹭掉了我丝帕的一角紫边。",
                "fallbackPublic": "呵，怀疑到我头上来了？我当时一直在二楼露台赏雨呢，倒是执事先生，对书房的锁最熟悉的人可是他吧？",
                "fallbackPrivate": "（眼神微微闪烁了一下，很快扬起笑意）小黑屋单独审问我吗？真有趣……不过单凭猜测可定不了我的罪，除非你真在配电箱找到什么实质证据。",
            },
            {
                "id": "sus_ronin",
                "name": "苍月·霜刃",
                "roleTitle": "神秘古董护卫",
                "accentColor": "#EF4444",
                "portraitUrl": "assets/portraits/rain_ronin.png",
                "publicAlibi": "我一直在二楼走廊尽头抽烟守夜，没有靠近过书房。",
                "isCulprit": False,
                "secretMotive": "我是受雇主秘密委托来防止红宝石被调包的，但我失职没看住展柜，非常懊恼。",
                "hiddenKnowledge": "停电那三分钟，我闻到一阵很淡的玫瑰香水味从书房门口掠过——执事身上只有红酒味，那一定是女士香水。",
                "fallbackPublic": "我只负责看住外窗，没有人从外面翻进来。贼就在大厅里。",
                "fallbackPrivate": "（抱臂沉声）停电那一刻，书房门口掠过一阵很淡的暗玫瑰香水味。那不是酒窖的味道，也不是我的味道。",
            },
        ],
        "clues": [
            {
                "id": "clue_box",
                "spot": "走廊配电箱",
                "title": "配电箱闸柄上的紫丝线头",
                "detail": "总闸被人为拉下，闸柄金属倒刺上挂着一小缕带着玫瑰香气的紫色丝绸纤维，显然有人垫着手帕拉闸防留指纹。",
                "discovered": False,
            },
            {
                "id": "clue_glass",
                "spot": "书房玻璃展柜",
                "title": "完美的圆形玻璃切口",
                "detail": "展柜门锁完好无损，但侧面玻璃被专业钻石刀与吸盘切出一个手掌大的圆洞——小偷根本不需要书房钥匙！",
                "discovered": False,
            },
            {
                "id": "clue_ledger",
                "spot": "酒窖工作台",
                "title": "执事的修缮补账单",
                "detail": "一张夹在红酒名册里的修缮票据，记录执事卖掉一幅赝品用来修屋顶，证明他确实有小秘密，但停电时酒窖蜡烛确实刚刚点过。",
                "discovered": False,
            },
        ],
        "truthSummary": (
            "真凶正是「夜魅·卡蜜拉」！她为夺回家族旧物，先在配电箱用紫色丝帕垫手拉下总闸制造三分钟停电，"
            "再利用专业玻璃吸盘直接切开书房展柜侧壁盗走「绯红之心」，并企图用“我没有书房钥匙”制造不在场假象。"
        ),
    },
    {
        "id": "astral_express",
        "title": "星穹夜行列车 · 零点密室失踪芯片",
        "tag": "科幻推理",
        "difficulty": "★★★",
        "emoji": "🚄",
        "synopsis": (
            "穿越星云的「星穹号」夜行列车在 00:00 跃迁瞬间，1 号贵宾舱里的导航核心芯片被偷换成了假货。"
            "贵宾舱的电子门禁刷卡记录显示，零点前后只有三个人进入过连接走廊。"
        ),
        "suspects": [
            {
                "id": "sus_oracle",
                "name": "星海圣咏",
                "roleTitle": "星轨领航员",
                "accentColor": "#EC4899",
                "portraitUrl": "assets/portraits/seraphina.jpg",
                "publicAlibi": "跃迁时我在驾驶室校对星图，不可能同时出现在 1 号贵宾舱。",
                "isCulprit": False,
                "secretMotive": "我提前发现导航芯片里藏着一份被删改的旧星图坐标，正打算到站后上报，却还没来得及备份。",
                "hiddenKnowledge": "我调过门禁时间日志，发现主控时钟在 23:55 被某个懂技术的人悄悄拨慢了 4 分钟。",
                "fallbackPublic": "跃迁期间我全程都在驾驶室，星图记录仪可以作证。但……列车主控时钟好像被人动过手脚。",
                "fallbackPrivate": "（悄悄递出一张星轨打印条）你仔细看时间戳！有人在 23:55 篡改了列车本地时间，让门禁刷卡记录看起来错开了 4 分钟。",
            },
            {
                "id": "sus_gambler",
                "name": "诡牌赌徒",
                "roleTitle": "头等舱神秘旅客",
                "accentColor": "#10B981",
                "portraitUrl": "assets/portraits/velvet_gambler.jpg",
                "publicAlibi": "我一直在餐车玩扑克，23:58 才路过 1 号舱回自己房间，那时门还是锁着的。",
                "isCulprit": True,
                "secretMotive": "【你是真凶！】你受黑市高价悬赏窃取导航芯片。你提前用便携终端把门禁时钟拨慢了 4 分钟，在 23:59 进入 1 号舱掉包芯片，系统却记成了 23:55！你要用油嘴滑舌和赌徒逻辑极力狡辩，把脏水泼给列车维修师。",
                "hiddenKnowledge": "真芯片此刻就夹在我随身扑克牌盒的夹层里。",
                "fallbackPublic": "哈哈，侦探可别血口喷人，我 23:58 才离开餐车，门禁日志上清清楚楚写着 23:55 有人进过贵宾舱，那时候我正赢牌呢！",
                "fallbackPrivate": "（把玩着一张黑桃 A，笑得漫不经心）怎么，想单独套我的话？就算时钟慢了几分钟，你又怎么证明不是机械师动的手脚？",
            },
            {
                "id": "sus_neko",
                "name": "星穹幻喵",
                "roleTitle": "列车能源维护师",
                "accentColor": "#38BDF8",
                "portraitUrl": "assets/portraits/snow_fox.jpg",
                "publicAlibi": "我 23:50 在走廊检修过线路，之后就回机房喝牛奶打盹了。",
                "isCulprit": False,
                "secretMotive": "我偷偷在机房私藏了一台改装咖啡机，怕被列车长罚款，所以不太想让人翻机房。",
                "hiddenKnowledge": "我检查门禁接口时发现，有人接过一只带着淡薄荷烟草味的微型破解器——只有那位赌徒抽薄荷雪茄。",
                "fallbackPublic": "喵的，才不是我干的！我 23:50 修完门禁线就回机房了，根本没拿芯片！",
                "fallbackPrivate": "（压低耳朵）我刚才回去摸了门禁维修口，上面沾着一股薄荷雪茄味，还有扑克牌烫金碎屑！整个车厢只有诡牌赌徒抽那个！",
            },
        ],
        "clues": [
            {
                "id": "clue_clock",
                "spot": "走廊门禁终端",
                "title": "被拨慢 4 分钟的系统日志",
                "detail": "后台原始跃迁心跳比门禁显示快了整整 4 分钟，意味着记录中的 23:55 实际发生于 23:59——正好吻合赌徒经过走廊的时间！",
                "discovered": False,
            },
            {
                "id": "clue_card",
                "spot": "1号贵宾舱地毯",
                "title": "镀金黑桃牌角碎屑",
                "detail": "在存放芯片的保险槽缝隙里，卡着一小片极其微小的镀金黑桃扑克边角，还留有淡淡薄荷烟草香。",
                "discovered": False,
            },
            {
                "id": "clue_coffee",
                "spot": "能源机房角落",
                "title": "还温热的改装牛奶咖啡机",
                "detail": "机房里只有一台刚冲过热牛奶的私藏咖啡机，里面没有任何芯片踪迹，排除了维护师作案可能。",
                "discovered": False,
            },
        ],
        "truthSummary": (
            "真凶是「诡牌赌徒」！他利用微型终端将门禁时钟拨慢 4 分钟制造时间差不在场证明，"
            "在 23:59 潜入 1 号舱掉包导航芯片并藏进扑克牌盒，却在门禁口和保险槽留下了镀金牌屑与薄荷烟草味。"
        ),
    },
    {
        "id": "sakura_letter",
        "title": "樱花学园祭 · 消失的压轴蛋糕",
        "tag": "轻松校园抓内鬼",
        "difficulty": "★☆☆",
        "emoji": "🍰",
        "synopsis": (
            "学园祭开场前 15 分钟，准备献给全校票选冠军的三层草莓限定蛋糕神秘消失，料理室只剩一张写着「甜度超标，暂由本怪盗代为保管」的樱花卡片！"
        ),
        "suspects": [
            {
                "id": "sus_maid",
                "name": "甜莓女仆",
                "roleTitle": "女仆咖啡厅主厨",
                "accentColor": "#FB7299",
                "portraitUrl": "assets/portraits/sweet_maid.jpg",
                "publicAlibi": "我做好蛋糕后就去前厅迎客了，怎么可能自己偷吃辛辛苦苦裱的花！",
                "isCulprit": False,
                "secretMotive": "其实我做的时候不小心把糖多放了半勺，有点心虚，但绝对没有藏起蛋糕。",
                "hiddenKnowledge": "我去储藏室拿围裙时，看到蜜桃精灵抱着一个超大的空保温箱鬼鬼祟祟往天台跑。",
                "fallbackPublic": "呜呜那可是我凌晨五点起来烤的草莓蛋糕！侦探你一定要帮我抓到这个蛋糕怪盗！",
                "fallbackPrivate": "（拉住你的袖子小声说）其实十分钟前我路过楼梯间，看到蜜桃精灵抱着一个超级大的白色保温箱往天台跑，手里还沾着鲜奶油！",
            },
            {
                "id": "sus_peach",
                "name": "蜜桃精灵",
                "roleTitle": "温室社元气社长",
                "accentColor": "#FB923C",
                "portraitUrl": "assets/portraits/peach_sprite.jpg",
                "publicAlibi": "我一直在温室给花浇水，手上的白色印子那是花肥啦，才不是奶油！",
                "isCulprit": True,
                "secretMotive": "【你是真凶（调皮怪盗）！】你想趁大家不注意把蛋糕藏到天台凉亭，准备在烟火大会时给大家一个惊喜派对，还顺手偷偷舔了一口草莓尖！但现在被当成大盗调查，你心虚又嘴硬，企图装无辜蒙混过关。",
                "hiddenKnowledge": "蛋糕完好无损地冰在天台白色保温箱里，只是最顶上那颗大草莓被我偷吃了一半。",
                "fallbackPublic": "哎哎哎？！为什么看我呀，我刚刚一直在温室照顾小花呢！那张怪盗卡片字那么好看，说不定是学生会写的恶作剧！",
                "fallbackPrivate": "（耳尖通红、眼神乱飘）那、那个……天台风大我只是去透透气啦！保温箱里装的是冰镇蜜桃汁，才不是什么草莓蛋糕呢……大概！",
            },
            {
                "id": "sus_prince",
                "name": "圣光王子",
                "roleTitle": "学园祭执行委员",
                "accentColor": "#F59E0B",
                "portraitUrl": "assets/portraits/golden_prince.jpg",
                "publicAlibi": "我一直在广播室调试音乐，走廊监控能看到我没进过料理室。",
                "isCulprit": False,
                "secretMotive": "我提前偷偷定制了冠军皇冠想送给旅人，所以刚才一直在藏礼盒。",
                "hiddenKnowledge": "怪盗卡片用的那款樱花烫金信纸，正是温室社上周团购的限量版。",
                "fallbackPublic": "别慌，冷静分析线索。那张樱花卡片的纸质非常特别，不是学校公用信纸。",
                "fallbackPrivate": "（微笑着压低声音）我负责审批社团采购单，那张带蜜桃香气的樱花卡片，上周只有温室社采购过一盒。",
            },
        ],
        "clues": [
            {
                "id": "clue_card_scent",
                "spot": "料理室流理台",
                "title": "带着蜜桃香的樱花卡片",
                "detail": "怪盗卡片背面印着温室社限定水彩徽章，边缘还沾着一点点草莓果酱和闪粉。",
                "discovered": False,
            },
            {
                "id": "clue_stairs",
                "spot": "通往天台的楼梯",
                "title": "一串滴落的鲜奶油痕迹",
                "detail": "从料理室后门一路延伸到天台凉亭，沿途滴着新鲜奶油，与某人袖口上的“花肥”一模一样。",
                "discovered": False,
            },
        ],
        "truthSummary": (
            "蛋糕怪盗就是调皮的「蜜桃精灵」！她用温室社限定樱花卡留下预告函，把蛋糕装进保温箱搬去天台打算办惊喜派对，"
            "结果一路滴了鲜奶油，还嘴硬把袖口奶油说成花肥。"
        ),
    },
]


def _scenario_by_id(scenario_id: str) -> Optional[Dict[str, Any]]:
    for sc in OFFICIAL_MYSTERY_SCENARIOS:
        if sc["id"] == scenario_id:
            return sc
    return None


def _serialize_session(session: MysteryGameSession, *, reveal_secrets: bool = False) -> Dict[str, Any]:
    solved = session.status == "solved" or reveal_secrets
    raw_suspects = _json_load(session.suspects_json, [])
    suspects: List[Dict[str, Any]] = []
    for s in raw_suspects:
        if not isinstance(s, dict):
            continue
        item = {
            "id": s.get("id", ""),
            "name": s.get("name", ""),
            "roleTitle": s.get("roleTitle", ""),
            "accentColor": s.get("accentColor", "#FB7299"),
            "portraitUrl": s.get("portraitUrl", ""),
            "publicAlibi": s.get("publicAlibi", ""),
        }
        if solved:
            item["isCulprit"] = bool(s.get("isCulprit"))
            item["secretMotive"] = s.get("secretMotive", "")
        suspects.append(item)

    raw_clues = _json_load(session.clues_json, [])
    clues = [
        {
            "id": c.get("id", ""),
            "spot": c.get("spot", ""),
            "title": c.get("title", "") if (c.get("discovered") or solved) else "未搜查区域",
            "detail": c.get("detail", "") if (c.get("discovered") or solved) else "点击「搜证」探索此处线索",
            "discovered": bool(c.get("discovered")),
        }
        for c in raw_clues
        if isinstance(c, dict)
    ]

    public_msgs = _json_load(session.public_messages_json, [])
    private_chats = _json_load(session.private_chats_json, {})
    verdict = _json_load(session.verdict_json, {}) if solved else {}

    return {
        "id": session.id,
        "scenarioId": session.scenario_id,
        "title": session.title,
        "synopsis": session.synopsis,
        "status": session.status,
        "suspects": suspects,
        "clues": clues,
        "discoveredClueCount": sum(1 for c in clues if c["discovered"]),
        "totalClueCount": len(clues),
        "publicMessages": public_msgs if isinstance(public_msgs, list) else [],
        "privateChats": private_chats if isinstance(private_chats, dict) else {},
        "verdict": verdict if isinstance(verdict, dict) else {},
        "createdAt": _iso(session.created_at),
        "updatedAt": _iso(session.updated_at),
    }


@router.get("/scenarios")
def list_scenarios(current_user: User = Depends(get_current_user)):
    del current_user
    return {
        "items": [
            {
                "id": sc["id"],
                "title": sc["title"],
                "tag": sc["tag"],
                "difficulty": sc["difficulty"],
                "emoji": sc["emoji"],
                "synopsis": sc["synopsis"],
                "suspectNames": [s["name"] for s in sc["suspects"]],
            }
            for sc in OFFICIAL_MYSTERY_SCENARIOS
        ]
    }


@router.get("/sessions")
def list_mystery_sessions(
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    rows = list(
        db.scalars(
            select(MysteryGameSession)
            .where(MysteryGameSession.user_id == current_user.id)
            .order_by(desc(MysteryGameSession.updated_at))
            .limit(20)
        ).all()
    )
    return {"items": [_serialize_session(r) for r in rows]}


class CreateMysterySessionRequest(BaseModel):
    scenarioId: str = "castle_ruby"
    customCharacterIds: List[str] = Field(default_factory=list)
    customTheme: str = Field(default="", max_length=120)


@router.post("/sessions")
def create_mystery_session(
    body: CreateMysterySessionRequest,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    if body.scenarioId == "custom":
        chars: List[Character] = []
        seen_cids = set()
        for cid in body.customCharacterIds:
            if cid in seen_cids:
                continue
            seen_cids.add(cid)
            chars.append(_get_accessible_character(db, current_user, cid))
            if len(chars) >= 4:
                break
        if len(chars) < 2:
            raise HTTPException(status_code=400, detail="自选剧场请至少选择 2 位不同的角色作为嫌疑人")
        culprit_idx = random.randrange(len(chars))
        theme_label = body.customTheme.strip() or "墨屿酒馆深夜秘宝失窃案"
        suspects = []
        for idx, ch in enumerate(chars):
            is_c = idx == culprit_idx
            suspects.append(
                {
                    "id": f"sus_{ch.id}",
                    "characterId": ch.id,
                    "name": ch.name,
                    "roleTitle": ch.title or "酒馆访客",
                    "accentColor": ch.accent_hex or "#FB7299",
                    "portraitUrl": ch.portrait_url or "",
                    "publicAlibi": "案发当时我正在酒馆露台吹风，并没靠近过吧台暗格。",
                    "isCulprit": is_c,
                    "secretMotive": (
                        f"【你是真凶！】你悄悄拿走了酒馆密室里的星穹怀表，准备藏起来逗旅人玩或掩盖一段往事。面对盘问请巧妙周旋、转移怀疑。"
                        if is_c
                        else "你并非真凶，但你刚才偷偷在走廊见过真凶匆忙离开的背影，若被单独问起可以透露这条线索。"
                    ),
                    "hiddenKnowledge": (
                        f"真凶其实是我，怀表就藏在我外套口袋里。"
                        if is_c
                        else f"我在案发前两分钟看见「{chars[culprit_idx].name}」鬼鬼祟祟从吧台暗门走出来。"
                    ),
                    "fallbackPublic": f"这事跟我可没关系呀，侦探不如先查查吧台暗格留下的痕迹？",
                    "fallbackPrivate": (
                        "（神色微僵，强装镇定）单独把我叫来审问吗？没有确凿物证我可不会认哦。"
                        if is_c
                        else f"（压低声音）既然只有我们俩，我刚才确实看见「{chars[culprit_idx].name}」在案发前独自从吧台暗门出来，神色慌张。"
                    ),
                }
            )
        culprit_name = chars[culprit_idx].name
        clues = [
            {
                "id": "clue_custom_1",
                "spot": "吧台暗格门口",
                "title": "散落的随身饰物碎片",
                "detail": f"暗格门锁旁遗落了一枚带有「{culprit_name}」常用色系与气息的精致扣饰。",
                "discovered": False,
            },
            {
                "id": "clue_custom_2",
                "spot": "酒馆走廊地毯",
                "title": "匆忙留下的鞋印方向",
                "detail": "地毯上有一串从吧台急匆匆通往露台的脚印，时间正好在停电前后。",
                "discovered": False,
            },
        ]
        title = f"自选剧场 · {theme_label}"
        synopsis = (
            f"暴风雨夜，墨屿酒馆吧台暗格中珍藏的「星穹怀表」离奇失踪！在场的 "
            f"{'、'.join(c.name for c in chars)} 各执一词，请你通过公聊对质、小黑屋私聊与场景搜证找出真凶！"
        )
        truth = f"真凶正是「{culprit_name}」！他在暗格门口遗落了随身饰物，且被同伴目击在案发前匆忙离开暗门。"
    else:
        sc = _scenario_by_id(body.scenarioId) or OFFICIAL_MYSTERY_SCENARIOS[0]
        title = sc["title"]
        synopsis = sc["synopsis"]
        suspects = [dict(s) for s in sc["suspects"]]
        clues = [dict(c) for c in sc["clues"]]
        truth = sc["truthSummary"]

    opening = [
        {
            "id": f"mp_{uuid.uuid4().hex[:10]}",
            "role": "system",
            "speakerId": "dm",
            "speakerName": "剧场主持人 DM",
            "accentColor": "#F59E0B",
            "content": f"【案件开启】{synopsis}\n你可以直接在下方大厅公聊盘问，也可以点击上方嫌疑人头像拉进「小黑屋私聊套话」，别忘了点击「搜证」解锁物证！",
            "createdAt": _iso(_now()),
        }
    ]
    verdict_seed = {"truthSummary": truth}

    session = MysteryGameSession(
        user_id=current_user.id,
        scenario_id=body.scenarioId,
        title=title,
        synopsis=synopsis,
        status="active",
        suspects_json=json.dumps(suspects, ensure_ascii=False),
        clues_json=json.dumps(clues, ensure_ascii=False),
        public_messages_json=json.dumps(opening, ensure_ascii=False),
        private_chats_json=json.dumps({}, ensure_ascii=False),
        verdict_json=json.dumps(verdict_seed, ensure_ascii=False),
        updated_at=_now(),
    )
    db.add(session)
    db.commit()
    db.refresh(session)
    return {"session": _serialize_session(session)}


@router.get("/sessions/{session_id}")
def get_mystery_session(
    session_id: str,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    session = db.get(MysteryGameSession, session_id)
    if not session or session.user_id != current_user.id:
        raise HTTPException(status_code=404, detail="剧本杀房间不存在")
    return {"session": _serialize_session(session)}


class MysteryPublicChatRequest(BaseModel):
    content: str = Field(min_length=1, max_length=600)
    targetSuspectId: Optional[str] = None


@router.post("/sessions/{session_id}/public-chat")
async def mystery_public_chat(
    session_id: str,
    body: MysteryPublicChatRequest,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    session = db.get(MysteryGameSession, session_id)
    if not session or session.user_id != current_user.id:
        raise HTTPException(status_code=404, detail="剧本杀房间不存在")

    suspects = _json_load(session.suspects_json, [])
    clues = _json_load(session.clues_json, [])
    public_msgs = _json_load(session.public_messages_json, [])
    discovered_text = "；".join(
        f"{c['title']}（{c['detail']}）" for c in clues if c.get("discovered")
    ) or "暂无已公开物证"

    user_name = (current_user.nickname or "侦探").strip()
    public_msgs.append(
        {
            "id": f"mp_{uuid.uuid4().hex[:10]}",
            "role": "user",
            "speakerId": current_user.id,
            "speakerName": user_name,
            "accentColor": "#38BDF8",
            "content": body.content.strip(),
            "createdAt": _iso(_now()),
        }
    )

    # 选定 1~2 名嫌疑人回应（若 @ 指定某人，优先由 TA + 一名插话者回应）
    responders: List[Dict[str, Any]] = []
    if body.targetSuspectId:
        target = next((s for s in suspects if s.get("id") == body.targetSuspectId), None)
        if target:
            responders.append(target)
    if not responders and suspects:
        for s in suspects:
            if s.get("name") and s["name"] in body.content:
                responders.append(s)
                break
    if not responders and suspects:
        responders = suspects[: min(2, len(suspects))]
    elif len(responders) == 1 and len(suspects) > 1:
        others = [s for s in suspects if s.get("id") != responders[0].get("id")]
        responders.append(random.choice(others))

    recent_pub = "\n".join(
        f"{m.get('speakerName')}：{m.get('content', '')[:120]}"
        for m in public_msgs[-8:]
    )

    session_title = session.title
    session_synopsis = session.synopsis
    user_query = body.content.strip()
    # 释放只读事务后再并发请求上游，避免长等待期间占锁
    db.rollback()

    async def _ask_suspect(sp: Dict[str, Any]) -> Dict[str, Any]:
        sys_prompt = (
            f"你正在参加一场单人 AI 剧本杀《{session_title}》。\n"
            f"案情：{session_synopsis}\n"
            f"你扮演嫌疑人「{sp['name']}」（{sp['roleTitle']}）。\n"
            f"你的公开不在场证明：{sp['publicAlibi']}\n"
            f"【仅你可见的绝密底牌，绝不可直接朗读标签】：{sp['secretMotive']}\n"
            f"你私下知道的线索：{sp['hiddenKnowledge']}\n"
            f"当前已曝光物证：{discovered_text}\n"
            f"最近大厅公聊：\n{recent_pub}\n"
            "请以角色口吻在大厅公聊中回复侦探的盘问（30~95字）。如果你是真凶，要巧妙圆谎或转移怀疑；如果不是真凶，要护住自己的小秘密同时给出合理怀疑。只输出发言正文。"
        )
        raw = await _run_play_llm(
            db,
            current_user,
            [
                {"role": "system", "content": sys_prompt},
                {"role": "user", "content": f"侦探「{user_name}」在公聊问：{user_query}"},
            ],
            temperature=0.88,
            max_tokens=200,
        )
        reply_text = _strip_reasoning_text(raw)[:260] or sp.get(
            "fallbackPublic", "我当时真的不在现场，侦探不如再去查查线索。"
        )
        return {
            "id": f"mp_{uuid.uuid4().hex[:10]}",
            "role": "assistant",
            "speakerId": sp["id"],
            "speakerName": sp["name"],
            "accentColor": sp.get("accentColor", "#FB7299"),
            "content": reply_text,
            "createdAt": _iso(_now()),
        }

    new_replies = list(await asyncio.gather(*(_ask_suspect(sp) for sp in responders)))

    session = db.get(MysteryGameSession, session_id)
    if not session:
        raise HTTPException(status_code=404, detail="房间已删除")
    public_msgs.extend(new_replies)
    session.public_messages_json = json.dumps(public_msgs[-80:], ensure_ascii=False)
    session.updated_at = _now()
    db.commit()
    return {
        "session": _serialize_session(session),
        "replies": new_replies,
    }


class MysteryPrivateChatRequest(BaseModel):
    suspectId: str
    content: str = Field(min_length=1, max_length=600)


@router.post("/sessions/{session_id}/private-chat")
async def mystery_private_chat(
    session_id: str,
    body: MysteryPrivateChatRequest,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    session = db.get(MysteryGameSession, session_id)
    if not session or session.user_id != current_user.id:
        raise HTTPException(status_code=404, detail="剧本杀房间不存在")

    suspects = _json_load(session.suspects_json, [])
    sp = next((s for s in suspects if s.get("id") == body.suspectId), None)
    if not sp:
        raise HTTPException(status_code=404, detail="嫌疑人不存在")

    clues = _json_load(session.clues_json, [])
    discovered_text = "；".join(
        f"{c['title']}（{c['detail']}）" for c in clues if c.get("discovered")
    ) or "暂无已公开物证"

    private_chats = _json_load(session.private_chats_json, {})
    if not isinstance(private_chats, dict):
        private_chats = {}
    thread = private_chats.get(sp["id"], [])
    if not isinstance(thread, list):
        thread = []

    user_name = (current_user.nickname or "侦探").strip()
    thread.append(
        {
            "id": f"mpr_{uuid.uuid4().hex[:10]}",
            "role": "user",
            "speakerName": user_name,
            "content": body.content.strip(),
            "createdAt": _iso(_now()),
        }
    )

    hist_text = "\n".join(
        f"{m.get('speakerName')}：{m.get('content', '')[:120]}" for m in thread[-8:]
    )
    sys_prompt = (
        f"现在是《{session.title}》的【一对一小黑屋秘密私聊】，只有你「{sp['name']}」和侦探「{user_name}」两人在场。\n"
        f"你的公开证词：{sp['publicAlibi']}\n"
        f"你的秘密动机：{sp['secretMotive']}\n"
        f"你知道的隐藏目击/关键内幕：{sp['hiddenKnowledge']}\n"
        f"已曝光物证：{discovered_text}\n"
        f"私聊记录：\n{hist_text}\n"
        "因为没有旁人，你可以比公聊更坦诚一点：\n"
        "- 若你是无辜者，被耐心套话时可以透露你目击到的他人可疑细节；\n"
        "- 若你是真凶，要表现出一丝紧张或强装镇定，继续圆谎，绝不能直接自爆「我是凶手」。\n"
        "请用 35~100 字角色口语回复，只输出正文。"
    )
    db.rollback()
    raw = await _run_play_llm(
        db,
        current_user,
        [
            {"role": "system", "content": sys_prompt},
            {"role": "user", "content": body.content.strip()},
        ],
        temperature=0.88,
        max_tokens=220,
    )
    reply_text = _strip_reasoning_text(raw)[:280] or sp.get(
        "fallbackPrivate", "（压低声音）这里只有我们两个，我只能说，真正有问题的人绝不是我。"
    )
    reply_msg = {
        "id": f"mpr_{uuid.uuid4().hex[:10]}",
        "role": "assistant",
        "speakerName": sp["name"],
        "content": reply_text,
        "createdAt": _iso(_now()),
    }
    thread.append(reply_msg)
    private_chats[sp["id"]] = thread[-40:]

    session = db.get(MysteryGameSession, session_id)
    if not session:
        raise HTTPException(status_code=404, detail="房间已删除")
    session.private_chats_json = json.dumps(private_chats, ensure_ascii=False)
    session.updated_at = _now()
    db.commit()
    return {
        "session": _serialize_session(session),
        "reply": reply_msg,
    }


class InvestigateClueRequest(BaseModel):
    clueId: Optional[str] = None


@router.post("/sessions/{session_id}/investigate")
def investigate_clue(
    session_id: str,
    body: InvestigateClueRequest,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    session = db.get(MysteryGameSession, session_id)
    if not session or session.user_id != current_user.id:
        raise HTTPException(status_code=404, detail="剧本杀房间不存在")

    clues = _json_load(session.clues_json, [])
    target = None
    if body.clueId:
        target = next((c for c in clues if c.get("id") == body.clueId), None)
    if target is None:
        target = next((c for c in clues if not c.get("discovered")), None)
    if target is None:
        return {"unlockedClue": None, "session": _serialize_session(session)}

    newly = not bool(target.get("discovered"))
    target["discovered"] = True
    public_msgs = _json_load(session.public_messages_json, [])
    if newly:
        public_msgs.append(
            {
                "id": f"mp_{uuid.uuid4().hex[:10]}",
                "role": "system",
                "speakerId": "clue",
                "speakerName": "🔍 现场搜证发现",
                "accentColor": "#10B981",
                "content": f"在【{target['spot']}】发现关键物证「{target['title']}」：{target['detail']}",
                "createdAt": _iso(_now()),
            }
        )
    session.clues_json = json.dumps(clues, ensure_ascii=False)
    session.public_messages_json = json.dumps(public_msgs[-80:], ensure_ascii=False)
    session.updated_at = _now()
    db.commit()
    return {
        "unlockedClue": target,
        "session": _serialize_session(session),
    }


class AccuseRequest(BaseModel):
    suspectId: str
    reasoning: str = Field(default="", max_length=600)


@router.post("/sessions/{session_id}/accuse")
def accuse_suspect(
    session_id: str,
    body: AccuseRequest,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    session = db.get(MysteryGameSession, session_id)
    if not session or session.user_id != current_user.id:
        raise HTTPException(status_code=404, detail="剧本杀房间不存在")
    if session.status == "solved":
        return {
            "session": _serialize_session(session, reveal_secrets=True),
            "alreadySolved": True,
        }

    suspects = _json_load(session.suspects_json, [])
    clues = _json_load(session.clues_json, [])
    verdict_seed = _json_load(session.verdict_json, {})
    accused = next((s for s in suspects if s.get("id") == body.suspectId), None)
    culprit = next((s for s in suspects if s.get("isCulprit")), None)
    if not accused or not culprit:
        raise HTTPException(status_code=400, detail="无效的指认对象")

    is_correct = accused.get("id") == culprit.get("id")
    discovered_count = sum(1 for c in clues if c.get("discovered"))
    total_clues = max(1, len(clues))
    if is_correct and discovered_count >= total_clues and len(body.reasoning.strip()) >= 8:
        rank = "S"
        rank_title = "传奇神探 · 完美破案"
    elif is_correct and discovered_count >= 1:
        rank = "A"
        rank_title = "敏锐侦探 · 锁定真凶"
    elif is_correct:
        rank = "B"
        rank_title = "直觉大师 · 险胜破案"
    else:
        rank = "C"
        rank_title = "遗憾错判 · 真凶逃脱"

    verdict = {
        "accusedId": accused.get("id"),
        "accusedName": accused.get("name"),
        "culpritId": culprit.get("id"),
        "culpritName": culprit.get("name"),
        "isCorrect": is_correct,
        "rank": rank,
        "rankTitle": rank_title,
        "reasoning": body.reasoning.strip(),
        "truthSummary": verdict_seed.get("truthSummary")
        or f"真凶是「{culprit.get('name')}」：{culprit.get('secretMotive')}",
        "solvedAt": _iso(_now()),
    }
    for c in clues:
        c["discovered"] = True
    session.status = "solved"
    session.clues_json = json.dumps(clues, ensure_ascii=False)
    session.verdict_json = json.dumps(verdict, ensure_ascii=False)
    session.updated_at = _now()
    db.commit()
    return {"session": _serialize_session(session, reveal_secrets=True)}


@router.delete("/sessions/{session_id}")
def delete_mystery_session(
    session_id: str,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    session = db.get(MysteryGameSession, session_id)
    if not session or session.user_id != current_user.id:
        raise HTTPException(status_code=404, detail="剧本杀房间不存在")
    db.delete(session)
    db.commit()
    return {"deleted": True, "id": session_id}
