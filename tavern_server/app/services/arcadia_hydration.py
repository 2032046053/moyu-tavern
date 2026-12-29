"""阿卡狄亚终端数据规范化、数据库/世界书/记忆库/上下文全量提取、人物识别防误判与任务属性结算引擎。"""

from __future__ import annotations

import copy
from datetime import datetime, timezone
import json
import re
from typing import Any, Dict, Iterable, List, Optional, Set, Tuple
import uuid

from sqlalchemy import select
from sqlalchemy.orm import Session

from ..engine.memory_vault import (
    is_placeholder_user_name,
    looks_like_non_person_card_title,
)
from ..models.entities import (
    Character,
    ChatMemoryEntry,
    ChatMessageEntity,
    ChatSession,
    PlayerPersona,
    User,
    WorldbookPackage,
)

SKILL_CATEGORIES: Tuple[str, ...] = ("体术", "社交", "经营", "知识", "魔法", "生活", "特殊")
SKILL_LEVELS: Tuple[str, ...] = ("入门", "熟练", "精通", "大师", "宗师")
EFFECT_KINDS: Tuple[str, ...] = ("增益", "减益", "状态", "契约", "诅咒", "环境")
TATTOO_KINDS: Tuple[str, ...] = ("普通纹身", "魔法纹身", "契约印记", "诅咒印记", "祝福印记", "其他印记")
MOD_KINDS: Tuple[str, ...] = ("身体改造", "机械改造", "生物改造", "魔法改造", "精神改造", "其他改造")
QUEST_EFFECT_TYPES: Tuple[str, ...] = (
    "affinity",
    "currency",
    "attribute",
    "skill",
    "effect",
    "body",
    "tattoo",
    "modification",
    "item",
)
ARCADIA_QUALITIES_SET: Set[str] = {"普通", "精良", "非凡", "稀有", "史诗", "传说", "神话", "禁忌"}
ARCADIA_QUEST_RANKS_SET: Set[str] = {"E", "D", "C", "B", "A", "S", "SS", "SSS"}

# 角色卡标题非人物关键词扩展（拦截场景卡/世界卡/群像卡/拍卖会/提取器生成卡名被误认作人物）
_EXTRA_NON_PERSON_CARD_RE = re.compile(
    r"(拍卖会|直播间|俱乐部|事务所|后宫|合集|群像|全员|大乱斗|模拟器|生成器|提取器|"
    r"剧场|花店|咖啡馆|酒馆|学院|学园|都市|小镇|异世界|大陆|帝国|王国|共和国|公会|联盟|"
    r"企划|攻略|指南|系统|终端|世界观|设定集|剧本|物语|传记|编年史|冒险|日常|VTB|VTuber|"
    r"NIKKE|妮姬|胜利女神|崩坏|原神|星穹铁道|明日方舟|碧蓝档案|蔚蓝档案)",
    re.IGNORECASE,
)

# 角色卡提取器 / 搬运声明等噪音文本清理
_GENERATOR_NOISE_RE = re.compile(
    r"(由.{0,12}(角色卡|人物卡)?提取器生成|From\s+Discord\s+channel[^\n]*|https?://discord\.gg/\S+|"
    r"Generated\s+by[^\n]*|导入自[^\n]{0,30}提取器|Created\s+by\s+Card[^\n]*)",
    re.IGNORECASE,
)

_NON_ENTITY_STOPWORDS: Set[str] = {
    "主角",
    "玩家",
    "本人",
    "用户",
    "旅人",
    "系统",
    "旁白",
    "世界",
    "场景",
    "规则",
    "设定",
    "状态栏",
    "世界书",
    "阿卡狄亚",
    "阿卡狄亚终端",
    "当前场景",
    "未知",
    "无",
    "暂无",
    "角色",
    "人物",
    "NPC",
    "npc",
    "user",
    "User",
    "USER",
    "assistant",
    "char",
    "Char",
}

_WORLD_RULE_HINT_RE = re.compile(
    r"(世界观|世界背景|世界设定|核心规则|法则|力量体系|魔法体系|货币|经济|历史|纪元|时间线|"
    r"地理|地图|常识|禁忌|协议|机制|系统说明|写作指令|文风|叙事|格式|状态栏|任务系统|"
    r"world|lore|rule|system|setting|prompt|directive|instruction|guide|timeline|history)",
    re.IGNORECASE,
)
_FACTION_HINT_RE = re.compile(
    r"(势力|组织|公会|教会|教团|公司|集团|财团|家族|派系|阵营|学院|学园|军团|军队|政府|"
    r"议会|联盟|协会|帮派|商队|商会|工作室|事务所|社团|宗门|门派|皇室|官方|"
    r"faction|guild|church|order|corp|company|clan|academy|union|agency)",
    re.IGNORECASE,
)
_LOCATION_HINT_RE = re.compile(
    r"(地点|区域|地区|城市|城镇|王国|帝国|大陆|海峡|岛|森林|山脉|街道|路|广场|商业区|"
    r"城区|港|港口|车站|机场|商店|花店|酒馆|旅馆|咖啡|酒吧|餐厅|拍卖会|会场|舞台|"
    r"教室|病房|医务室|宿舍|公寓|别墅|宅邸|城堡|宫殿|基地|总部|实验室|秘境|遗迹|废墟|"
    r"房间|大厅|地下室|后巷|公园|市场|集市|关卡|城门|location|city|town|district|shop|room)",
    re.IGNORECASE,
)
_CHARACTER_CONTENT_HINT_RE = re.compile(
    r"(姓名|名字|年龄|性别|身高|体重|外貌|性格|身材|职业|身份|好感|关系|爱好|背景|发色|瞳色|服装|穿着|"
    r"三围|特征|种族|人设|角色|简介|个人档案|age|gender|personality|appearance|occupation)",
    re.IGNORECASE,
)

# 兼容角色卡自带状态栏标题：例如 ---芬琪状态栏--- / ---阿妮斯状态栏--- / 【艾琳娜状态】
_STATUS_HEADER_RE = re.compile(
    r"(?:^|\n)\s*(?:---+\s*|【|\[)([^\n\-—【】\[\]：:]{1,20}?)(?:状态栏|人物状态|角色状态|属性栏|档案)\s*(?:---+|\】|\])",
)


def _safe_int(val: Any, default: int = 0, low: Optional[int] = None, high: Optional[int] = None) -> int:
    try:
        n = int(float(val))
    except (TypeError, ValueError):
        n = default
    if low is not None and n < low:
        n = low
    if high is not None and n > high:
        n = high
    return n


def clean_card_generator_noise(text: Any) -> str:
    raw = str(text or "").strip()
    if not raw:
        return ""
    cleaned = _GENERATOR_NOISE_RE.sub("", raw)
    cleaned = re.sub(r"\s{2,}", " ", cleaned).strip(" \t\r\n·|-—:：")
    return cleaned


def is_non_person_card(
    char: Optional[Character],
    *,
    ignored_entities: Optional[Iterable[str]] = None,
    author_aliases: Optional[Iterable[str]] = None,
) -> bool:
    """判断角色卡名称是否为场景/世界观/群像/活动/提取器卡名而非单一真实人物。"""
    if char is None:
        return True
    name = str(char.name or "").strip()
    if not name:
        return True
    low = name.lower()
    if name in _NON_ENTITY_STOPWORDS or low in _NON_ENTITY_STOPWORDS:
        return True

    ignored_set = {str(x).strip().lower() for x in (ignored_entities or []) if str(x).strip()}
    author_set = {str(x).strip().lower() for x in (author_aliases or []) if str(x).strip()}
    if low in ignored_set or low in author_set:
        return True

    context_blob = "\n".join(
        [
            str(char.title or ""),
            str(char.tagline or ""),
            str(char.system_persona or "")[:1200],
        ]
    )
    if looks_like_non_person_card_title(name, context_blob):
        return True
    if _EXTRA_NON_PERSON_CARD_RE.search(name):
        return True
    # 标题自带明确提取器标记且没有单人姓氏形态
    if "提取器" in str(char.title or "") or "提取器" in str(char.tagline or ""):
        if len(name) >= 4 or re.search(r"[A-Za-z]{2,}", name) or _LOCATION_HINT_RE.search(name):
            return True
    # 含冒号/书名号/分隔符且像作品标题（如 胜利女神：妮姬 / XX物语：XX）
    if re.search(r"[：:|｜/／《》【】]", name) and len(name) >= 5:
        return True
    return False


def is_plausible_person_name(
    name: str,
    *,
    card_name: str = "",
    card_is_non_person: bool = False,
    ignored_lower: Optional[Set[str]] = None,
    location_lower: Optional[Set[str]] = None,
    faction_lower: Optional[Set[str]] = None,
) -> bool:
    s = clean_card_generator_noise(name)
    if not s or len(s) < 2 or len(s) > 28:
        return False
    low = s.lower()
    if s in _NON_ENTITY_STOPWORDS or low in _NON_ENTITY_STOPWORDS:
        return False
    if is_placeholder_user_name(s):
        return False
    if ignored_lower and low in ignored_lower:
        return False
    if card_is_non_person and card_name and low == card_name.strip().lower():
        return False
    if location_lower and low in location_lower:
        return False
    if faction_lower and low in faction_lower:
        return False
    if _EXTRA_NON_PERSON_CARD_RE.search(s):
        return False
    if _WORLD_RULE_HINT_RE.search(s):
        return False
    if _FACTION_HINT_RE.search(s):
        return False
    if _LOCATION_HINT_RE.search(s):
        return False
    if re.search(r"[。！？!?；;，,()（）\[\]【】<>《》]", s):
        return False
    if re.fullmatch(r"[\d\s\-_./:+]+", s):
        return False
    if looks_like_non_person_card_title(s, ""):
        return False
    return True


def resolve_protagonist_name(
    db: Session,
    user: User,
    sess: Optional[ChatSession],
    memory_db: Optional[Dict[str, Any]] = None,
) -> str:
    """优先使用当前会话绑定人设名 -> 记忆库主角别名 -> 非占位用户昵称 -> 旅者。"""
    if sess is not None and getattr(sess, "active_persona_id", None):
        persona = db.get(PlayerPersona, sess.active_persona_id)
        if persona is not None and str(persona.name or "").strip():
            pname = str(persona.name).strip()[:48]
            if not is_placeholder_user_name(pname):
                return pname

    if isinstance(memory_db, dict):
        ident = memory_db.get("identityProfiles") or memory_db.get("identity_profiles") or {}
        if isinstance(ident, dict):
            for key in ("playerAliases", "authorAddressUserAs"):
                vals = ident.get(key)
                if isinstance(vals, list):
                    for v in vals:
                        sv = str(v or "").strip()[:48]
                        if sv and not is_placeholder_user_name(sv) and sv not in _NON_ENTITY_STOPWORDS:
                            return sv

    nick = str(user.nickname or "").strip()[:48]
    if nick and not is_placeholder_user_name(nick):
        return nick
    return nick or "旅人"


def normalize_character_record(ch: Dict[str, Any], idx: int, *, norm_items: List[Dict[str, Any]]) -> Dict[str, Any]:
    """规范化阿卡狄亚人物记录（完整覆盖 7 大子页签：概览/技能/效果/身体/关系/纹身/改造 + 背包物品）。"""
    cid = str(ch.get("id") or f"char_{idx + 1}").strip()[:48]
    cname = clean_card_generator_noise(ch.get("name") or f"角色 {idx + 1}")[:48] or f"角色 {idx + 1}"
    role = str(ch.get("role") or ("protagonist" if idx == 0 else "major")).strip()
    if role not in ("protagonist", "favorite", "major", "minor"):
        role = "major"

    raw_overview = ch.get("overview") if isinstance(ch.get("overview"), dict) else {}
    raw_attrs = raw_overview.get("attributes") if isinstance(raw_overview.get("attributes"), list) else ch.get("attributes")
    norm_attrs: List[Dict[str, Any]] = []
    if isinstance(raw_attrs, list):
        for a_idx, attr in enumerate(raw_attrs[:32]):
            if not isinstance(attr, dict):
                continue
            aname = str(attr.get("name") or "").strip()[:32]
            if not aname:
                continue
            max_v = _safe_int(attr.get("maxValue"), 100, 1, 999999)
            val = _safe_int(attr.get("value"), 0, -999999, 999999)
            norm_attrs.append(
                {
                    "id": str(attr.get("id") or f"attr_{a_idx}_{uuid.uuid4().hex[:5]}")[:48],
                    "name": aname,
                    "value": val,
                    "maxValue": max(max_v, val if val > 0 else max_v),
                    "unit": str(attr.get("unit") or "").strip()[:12],
                    "note": str(attr.get("note") or "").strip()[:120],
                    "locked": bool(attr.get("locked", False)),
                }
            )

    overview = {
        "age": str(raw_overview.get("age") or ch.get("age") or "").strip()[:32],
        "gender": str(raw_overview.get("gender") or ch.get("gender") or "").strip()[:24],
        "race": str(raw_overview.get("race") or ch.get("race") or "").strip()[:32],
        "occupation": str(raw_overview.get("occupation") or ch.get("occupation") or "").strip()[:48],
        "attributes": norm_attrs,
    }

    # 2. 技能
    norm_skills: List[Dict[str, Any]] = []
    raw_skills = ch.get("skills") if isinstance(ch.get("skills"), list) else []
    for s_idx, sk in enumerate(raw_skills[:48]):
        if isinstance(sk, str) and sk.strip():
            sk = {"name": sk.strip()}
        if not isinstance(sk, dict):
            continue
        sname = str(sk.get("name") or "").strip()[:60]
        if not sname:
            continue
        scat = str(sk.get("category") or "特殊").strip()[:16]
        if scat not in SKILL_CATEGORIES:
            scat = scat or "特殊"
        slevel = str(sk.get("level") or "入门").strip()[:16]
        if slevel not in SKILL_LEVELS:
            slevel = "入门"
        default_prog = {"入门": 25, "熟练": 55, "精通": 78, "大师": 92, "宗师": 100}.get(slevel, 40)
        norm_skills.append(
            {
                "id": str(sk.get("id") or f"sk_{s_idx}_{uuid.uuid4().hex[:5]}")[:48],
                "name": sname,
                "category": scat,
                "level": slevel,
                "progress": _safe_int(sk.get("progress"), default_prog, 0, 100),
                "description": str(sk.get("description") or "").strip()[:400],
                "locked": bool(sk.get("locked", False)),
            }
        )

    # 3. 效果
    norm_effects: List[Dict[str, Any]] = []
    raw_effects = ch.get("effects") if isinstance(ch.get("effects"), list) else []
    for e_idx, ef in enumerate(raw_effects[:48]):
        if isinstance(ef, str) and ef.strip():
            ef = {"name": ef.strip()}
        if not isinstance(ef, dict):
            continue
        ename = str(ef.get("name") or "").strip()[:60]
        if not ename:
            continue
        ekind = str(ef.get("kind") or "状态").strip()[:16]
        if ekind not in EFFECT_KINDS:
            ekind = ekind or "状态"
        norm_effects.append(
            {
                "id": str(ef.get("id") or f"ef_{e_idx}_{uuid.uuid4().hex[:5]}")[:48],
                "name": ename,
                "kind": ekind,
                "intensity": str(ef.get("intensity") or "").strip()[:32],
                "duration": str(ef.get("duration") or "持续").strip()[:40],
                "source": str(ef.get("source") or "").strip()[:64],
                "description": str(ef.get("description") or "").strip()[:400],
                "locked": bool(ef.get("locked", False)),
            }
        )

    # 4. 身体
    raw_body = ch.get("body") if isinstance(ch.get("body"), dict) else {}
    norm_parts: List[Dict[str, Any]] = []
    for p_idx, pt in enumerate((raw_body.get("parts") or [])[:32]):
        if not isinstance(pt, dict):
            continue
        part_name = str(pt.get("part") or pt.get("name") or "").strip()[:32]
        if not part_name:
            continue
        norm_parts.append(
            {
                "id": str(pt.get("id") or f"bp_{p_idx}_{uuid.uuid4().hex[:5]}")[:48],
                "part": part_name,
                "state": str(pt.get("state") or "正常").strip()[:48],
                "description": str(pt.get("description") or "").strip()[:320],
                "locked": bool(pt.get("locked", False)),
            }
        )
    body = {
        "summary": str(raw_body.get("summary") or "").strip()[:400],
        "height": str(raw_body.get("height") or "").strip()[:32],
        "build": str(raw_body.get("build") or "").strip()[:64],
        "skin": str(raw_body.get("skin") or "").strip()[:64],
        "hair": str(raw_body.get("hair") or "").strip()[:64],
        "eyes": str(raw_body.get("eyes") or "").strip()[:64],
        "clothing": str(raw_body.get("clothing") or "").strip()[:240],
        "condition": str(raw_body.get("condition") or "").strip()[:160],
        "sensitivity": str(raw_body.get("sensitivity") or "").strip()[:160],
        "parts": norm_parts,
    }

    # 5. 关系
    norm_relations: List[Dict[str, Any]] = []
    raw_rels = ch.get("relations") if isinstance(ch.get("relations"), list) else []
    for r_idx, rel in enumerate(raw_rels[:40]):
        if not isinstance(rel, dict):
            continue
        target_name = str(rel.get("targetName") or rel.get("target") or rel.get("name") or "").strip()[:48]
        if not target_name:
            continue
        norm_relations.append(
            {
                "id": str(rel.get("id") or f"rel_{r_idx}_{uuid.uuid4().hex[:5]}")[:48],
                "targetName": target_name,
                "relationType": str(rel.get("relationType") or rel.get("type") or "相识").strip()[:32],
                "affinity": _safe_int(rel.get("affinity"), 0, -100, 999),
                "attitude": str(rel.get("attitude") or "").strip()[:64],
                "summary": str(rel.get("summary") or rel.get("description") or "").strip()[:320],
                "locked": bool(rel.get("locked", False)),
            }
        )

    # 6. 纹身
    norm_tattoos: List[Dict[str, Any]] = []
    raw_tattoos = ch.get("tattoos") if isinstance(ch.get("tattoos"), list) else []
    for t_idx, tat in enumerate(raw_tattoos[:32]):
        if not isinstance(tat, dict):
            continue
        tname = str(tat.get("name") or "").strip()[:60]
        if not tname:
            continue
        tkind = str(tat.get("kind") or "普通纹身").strip()[:20]
        norm_tattoos.append(
            {
                "id": str(tat.get("id") or f"tat_{t_idx}_{uuid.uuid4().hex[:5]}")[:48],
                "name": tname,
                "part": str(tat.get("part") or "未指定部位").strip()[:32],
                "kind": tkind or "普通纹身",
                "effect": str(tat.get("effect") or "").strip()[:200],
                "description": str(tat.get("description") or "").strip()[:360],
                "locked": bool(tat.get("locked", False)),
            }
        )

    # 7. 改造
    norm_mods: List[Dict[str, Any]] = []
    raw_mods = ch.get("modifications") if isinstance(ch.get("modifications"), list) else []
    for m_idx, mod in enumerate(raw_mods[:32]):
        if not isinstance(mod, dict):
            continue
        mname = str(mod.get("name") or "").strip()[:60]
        if not mname:
            continue
        mkind = str(mod.get("kind") or "身体改造").strip()[:20]
        norm_mods.append(
            {
                "id": str(mod.get("id") or f"mod_{m_idx}_{uuid.uuid4().hex[:5]}")[:48],
                "name": mname,
                "part": str(mod.get("part") or "全身").strip()[:32],
                "kind": mkind or "身体改造",
                "state": str(mod.get("state") or "运行正常").strip()[:40],
                "effect": str(mod.get("effect") or "").strip()[:200],
                "description": str(mod.get("description") or "").strip()[:360],
                "locked": bool(mod.get("locked", False)),
            }
        )

    clean_title = clean_card_generator_noise(ch.get("title") or "")[:48]
    clean_bio = clean_card_generator_noise(ch.get("bio") or "")[:800]
    clean_pers = clean_card_generator_noise(ch.get("personality") or "")[:300]

    return {
        "id": cid,
        "name": cname,
        "role": role,
        "title": clean_title,
        "affinity": _safe_int(ch.get("affinity"), 0, -100, 999),
        "relation": str(ch.get("relation") or "").strip()[:48],
        "location": str(ch.get("location") or "").strip()[:80],
        "appearance": str(ch.get("appearance") or "").strip()[:400],
        "personality": clean_pers,
        "statusTags": [str(t).strip()[:24] for t in (ch.get("statusTags") or []) if str(t).strip()][:12],
        "bio": clean_bio,
        "currency": _safe_int(ch.get("currency"), 0, 0, 999999999),
        "locked": bool(ch.get("locked", False)),
        "source": str(ch.get("source") or "manual").strip()[:24],
        "overview": overview,
        "skills": norm_skills,
        "effects": norm_effects,
        "body": body,
        "relations": norm_relations,
        "tattoos": norm_tattoos,
        "modifications": norm_mods,
        "items": norm_items,
    }


def normalize_world_record(
    raw_world: Any,
    *,
    default_region: str,
    char_count: int,
) -> Dict[str, Any]:
    """规范化阿卡狄亚全量世界观状态（当前场景切片 + 整个世界全貌/地点全图/势力/词条/事件/识别覆盖统计）。"""
    w = raw_world if isinstance(raw_world, dict) else {}
    region = str(w.get("region") or default_region or "起点城镇").strip()[:120]

    norm_factions: List[Dict[str, Any]] = []
    for idx, f in enumerate((w.get("factions") or [])[:32]):
        if not isinstance(f, dict):
            continue
        fname = str(f.get("name") or "").strip()[:60]
        if not fname:
            continue
        norm_factions.append(
            {
                "id": str(f.get("id") or f"fac_{idx}_{uuid.uuid4().hex[:5]}")[:48],
                "name": fname,
                "stance": str(f.get("stance") or "中立").strip()[:32],
                "territory": str(f.get("territory") or "").strip()[:80],
                "leader": str(f.get("leader") or "").strip()[:48],
                "desc": str(f.get("desc") or f.get("description") or "").strip()[:360],
                "locked": bool(f.get("locked", False)),
            }
        )

    norm_locations: List[Dict[str, Any]] = []
    seen_loc: Set[str] = set()
    for idx, loc in enumerate((w.get("locations") or [])[:48]):
        if not isinstance(loc, dict):
            continue
        lname = str(loc.get("name") or "").strip()[:80]
        if not lname or lname.lower() in seen_loc:
            continue
        seen_loc.add(lname.lower())
        norm_locations.append(
            {
                "id": str(loc.get("id") or f"loc_{idx}_{uuid.uuid4().hex[:5]}")[:48],
                "name": lname,
                "region": str(loc.get("region") or "").strip()[:64],
                "kind": str(loc.get("kind") or "地点").strip()[:24],
                "description": str(loc.get("description") or "").strip()[:360],
                "status": str(loc.get("status") or "已知").strip()[:32],
                "isCurrent": bool(loc.get("isCurrent", False)) or (lname == region),
                "locked": bool(loc.get("locked", False)),
            }
        )
    if region and region.lower() not in seen_loc:
        norm_locations.insert(
            0,
            {
                "id": f"loc_cur_{uuid.uuid4().hex[:6]}",
                "name": region,
                "region": "",
                "kind": "当前地点",
                "description": str(w.get("sceneDesc") or f"当前所在场景：{region}")[:240],
                "status": str(w.get("visibility") or "公开")[:24],
                "isCurrent": True,
                "locked": False,
            },
        )

    norm_lore: List[Dict[str, Any]] = []
    seen_lore: Set[str] = set()
    for idx, le in enumerate((w.get("loreEntries") or [])[:40]):
        if not isinstance(le, dict):
            continue
        ltitle = str(le.get("title") or "").strip()[:80]
        if not ltitle or ltitle.lower() in seen_lore:
            continue
        seen_lore.add(ltitle.lower())
        norm_lore.append(
            {
                "id": str(le.get("id") or f"lore_{idx}_{uuid.uuid4().hex[:5]}")[:48],
                "title": ltitle,
                "category": str(le.get("category") or "世界设定").strip()[:24],
                "summary": str(le.get("summary") or le.get("content") or "").strip()[:500],
                "source": str(le.get("source") or "worldbook").strip()[:32],
                "locked": bool(le.get("locked", False)),
            }
        )

    norm_events: List[Dict[str, Any]] = []
    for idx, ev in enumerate((w.get("worldEvents") or [])[:32]):
        if not isinstance(ev, dict):
            continue
        etitle = str(ev.get("title") or "").strip()[:80]
        if not etitle:
            continue
        norm_events.append(
            {
                "id": str(ev.get("id") or f"evt_{idx}_{uuid.uuid4().hex[:5]}")[:48],
                "timeLabel": str(ev.get("timeLabel") or "").strip()[:48],
                "title": etitle,
                "impact": str(ev.get("impact") or "").strip()[:80],
                "summary": str(ev.get("summary") or "").strip()[:400],
                "source": str(ev.get("source") or "memory").strip()[:32],
            }
        )

    raw_rules = w.get("coreRules")
    core_rules: List[str] = []
    if isinstance(raw_rules, list):
        core_rules = [str(x).strip()[:200] for x in raw_rules if str(x).strip()][:16]
    elif isinstance(raw_rules, str) and raw_rules.strip():
        core_rules = [x.strip()[:200] for x in raw_rules.splitlines() if x.strip()][:16]

    raw_cov = w.get("coverage") if isinstance(w.get("coverage"), dict) else {}
    coverage = {
        "worldbookCount": _safe_int(raw_cov.get("worldbookCount"), 0, 0, 999),
        "worldbookEntriesTotal": _safe_int(raw_cov.get("worldbookEntriesTotal"), 0, 0, 99999),
        "recognizedWorldEntries": _safe_int(raw_cov.get("recognizedWorldEntries"), len(norm_lore), 0, 99999),
        "memoryEntriesTotal": _safe_int(raw_cov.get("memoryEntriesTotal"), 0, 0, 99999),
        "acuTablesCount": _safe_int(raw_cov.get("acuTablesCount"), 0, 0, 999),
        "lastSyncedAt": str(raw_cov.get("lastSyncedAt") or "").strip()[:48],
    }

    return {
        "dayLabel": str(w.get("dayLabel") or "第1日 10:00").strip()[:48],
        "region": region,
        "visibility": str(w.get("visibility") or "公开").strip()[:24],
        "weather": str(w.get("weather") or "微风晴朗，街巷安宁").strip()[:120],
        "sceneDesc": str(w.get("sceneDesc") or f"当前位于 {region}。").strip()[:600],
        "presentCount": _safe_int(w.get("presentCount"), char_count, 0, 9999),
        "worldName": str(w.get("worldName") or "").strip()[:80],
        "era": str(w.get("era") or "").strip()[:64],
        "overview": str(w.get("overview") or "").strip()[:1200],
        "coreRules": core_rules,
        "locations": norm_locations,
        "factions": norm_factions,
        "loreEntries": norm_lore,
        "worldEvents": norm_events,
        "coverage": coverage,
    }


def normalize_quest_reward_effects(raw_effects: Any) -> List[Dict[str, Any]]:
    if not isinstance(raw_effects, list):
        return []
    out: List[Dict[str, Any]] = []
    for idx, ef in enumerate(raw_effects[:20]):
        if not isinstance(ef, dict):
            continue
        etype = str(ef.get("type") or "").strip().lower()
        if etype not in QUEST_EFFECT_TYPES:
            continue
        ename = str(ef.get("name") or "").strip()[:60]
        delta = _safe_int(ef.get("delta"), 0, -99999, 99999)
        if etype in ("attribute", "skill", "effect", "tattoo", "modification", "item") and not ename:
            continue
        if etype == "body" and not (str(ef.get("part") or "").strip() or str(ef.get("state") or "").strip() or ename):
            continue
        qual = str(ef.get("quality") or "精良").strip()
        if qual not in ARCADIA_QUALITIES_SET:
            qual = "精良"
        label = str(ef.get("label") or "").strip()[:80]
        if not label:
            sign = "+" if delta >= 0 else ""
            if etype == "affinity":
                label = f"好感度 {sign}{delta}"
            elif etype == "currency":
                label = f"金钱 {sign}{delta}"
            elif etype == "attribute":
                label = f"{ename} {sign}{delta}"
            elif etype == "skill":
                sk_tail = f"熟练度 {sign}{delta}" if delta else str(ef.get("level") or "入门")
                label = f"技能「{ename}」{sk_tail}"
            elif etype == "effect":
                label = f"效果「{ename}」"
            elif etype == "body":
                label = f"身体·{str(ef.get('part') or ename or '状态')}：{str(ef.get('state') or '更新')}"
            elif etype == "tattoo":
                label = f"纹身「{ename}」({str(ef.get('part') or '指定部位')})"
            elif etype == "modification":
                label = f"改造「{ename}」({str(ef.get('part') or '全身')})"
            elif etype == "item":
                label = f"物品「{ename}」×{_safe_int(ef.get('quantity'), 1, 1, 99)}"
        out.append(
            {
                "id": str(ef.get("id") or f"qef_{idx}_{uuid.uuid4().hex[:5]}")[:48],
                "type": etype,
                "label": label,
                "name": ename,
                "delta": delta,
                "category": str(ef.get("category") or "").strip()[:24],
                "kind": str(ef.get("kind") or "").strip()[:24],
                "part": str(ef.get("part") or "").strip()[:32],
                "level": str(ef.get("level") or "").strip()[:16],
                "state": str(ef.get("state") or "").strip()[:48],
                "duration": str(ef.get("duration") or "").strip()[:40],
                "description": str(ef.get("description") or "").strip()[:300],
                "quality": qual,
                "quantity": _safe_int(ef.get("quantity"), 1, 1, 999),
            }
        )
    return out


def normalize_quest_record(q: Dict[str, Any]) -> Optional[Dict[str, Any]]:
    qtitle = str(q.get("title") or "").strip()[:100]
    if not qtitle:
        return None
    rank = str(q.get("rank") or "E").strip().upper()
    if rank not in ARCADIA_QUEST_RANKS_SET:
        rank = "E"
    st = str(q.get("status") or "active").strip().lower()
    if st not in ("active", "completed", "claimed", "failed"):
        st = "active"
    objs = q.get("objectives") or []
    obj_list = [str(o).strip()[:160] for o in objs if str(o).strip()] if isinstance(objs, list) else []
    applied = q.get("appliedChanges") or []
    applied_list = [str(x).strip()[:200] for x in applied if str(x).strip()] if isinstance(applied, list) else []
    source = str(q.get("source") or "manual").strip()[:24]
    if source not in ("manual", "task_hall", "ai"):
        source = "manual"
    return {
        "id": str(q.get("id") or uuid.uuid4().hex)[:64],
        "title": qtitle,
        "rank": rank,
        "status": st,
        "rewardDilong": _safe_int(q.get("rewardDilong"), 0, 0, 500),
        "description": str(q.get("description") or "").strip()[:800],
        "objectives": obj_list[:10],
        "completionMode": "system" if str(q.get("completionMode") or "") == "system" else "manual",
        "source": source,
        "sourceTaskId": str(q.get("sourceTaskId") or "").strip()[:80],
        "category": str(q.get("category") or "").strip()[:40],
        "ruleContent": str(q.get("ruleContent") or "").strip()[:2000],
        "targetCharacterId": str(q.get("targetCharacterId") or "").strip()[:64],
        "targetCharacterName": str(q.get("targetCharacterName") or "").strip()[:48],
        "rewardEffects": normalize_quest_reward_effects(q.get("rewardEffects")),
        "appliedChanges": applied_list[:20],
    }


def infer_quest_from_task_hall(
    *,
    task_id: str,
    title: str,
    category: str,
    kind: str,
    content: str,
    target_char: Optional[Dict[str, Any]] = None,
) -> Dict[str, Any]:
    """将任务大厅的一条规则/详细任务智能映射为带属性结算规则的阿卡狄亚委托。"""
    clean_title = str(title or "未命名任务").strip()[:100]
    clean_cat = str(category or "任务大厅").strip()[:40]
    clean_content = str(content or "").strip()
    hay = f"{clean_title} {clean_cat} {clean_content[:1200]}"

    # 自动判定评级与狄隆
    rank = "C"
    reward_dilong = 80
    if any(k in hay for k in ("终极", "SSS", "永久", "改造", "公开处刑", "极限", "深层")):
        rank, reward_dilong = "A", 160
    elif any(k in hay for k in ("进阶", "调教", "上门", "户外", "公开", "纹身", "高难")):
        rank, reward_dilong = "B", 120
    elif any(k in hay for k in ("基础", "入门", "日常", "简单")):
        rank, reward_dilong = "D", 60

    # 提取前几条关键目标
    objectives: List[str] = []
    for line in clean_content.splitlines():
        s = re.sub(r"^[#\-\*\d\.\s]+", "", line).strip()
        if not s or s.startswith("<") or s.startswith("</"):
            continue
        if len(s) >= 8 and not s.startswith(("类别", "用途", "核心原则")):
            objectives.append(s[:140])
            if len(objectives) >= 3:
                break
    if not objectives:
        objectives = [
            f"在剧情中按「{clean_title}」规则完成阶段目标",
            "完成后在阿卡狄亚任务页点击结算，自动更新目标人物属性",
        ]

    # 按任务类别与内容自动推导默认人物属性变化（玩家接取前可自由增删微调）
    effects: List[Dict[str, Any]] = [
        {"type": "affinity", "delta": 8, "label": "好感度 +8"},
    ]
    if any(k in hay for k in ("露出", "羞耻", "公开", "展示")):
        effects.append({"type": "attribute", "name": "胆量", "delta": 8, "label": "胆量 +8"})
        effects.append({"type": "attribute", "name": "羞耻耐受", "delta": 6, "label": "羞耻耐受 +6"})
        effects.append(
            {
                "type": "effect",
                "name": "暴露余韵",
                "kind": "状态",
                "duration": "本幕剧情",
                "description": f"完成「{clean_title}」后残留的紧张与兴奋感。",
            }
        )
    elif any(k in hay for k in ("侍奉", "女仆", "服侍", "调教", "宠物", "顺从")):
        effects.append({"type": "attribute", "name": "顺从度", "delta": 10, "label": "顺从度 +10"})
        effects.append(
            {
                "type": "skill",
                "name": "侍奉与礼仪",
                "category": "社交",
                "level": "入门",
                "delta": 20,
                "description": f"通过任务「{clean_title}」积累的侍奉与照料经验。",
            }
        )
    elif any(k in hay for k in ("陪玩", "约会", "上门", "社交", "直播", "演出")):
        effects.append({"type": "attribute", "name": "魅力", "delta": 8, "label": "魅力 +8"})
        effects.append({"type": "currency", "delta": 120, "label": "金钱 +120"})
        effects.append(
            {
                "type": "skill",
                "name": "临场互动",
                "category": "社交",
                "level": "入门",
                "delta": 15,
                "description": f"在「{clean_title}」中锻炼的互动表现力。",
            }
        )
    elif any(k in hay for k in ("纹身", "印记", "淫纹")):
        effects.append(
            {
                "type": "tattoo",
                "name": f"{clean_title[:16]}印记",
                "part": "小腹/锁骨",
                "kind": "契约印记",
                "effect": "完成专属任务铭刻的纪念印记",
                "description": clean_content[:180],
            }
        )
    elif any(k in hay for k in ("改造", "强化", "植入")):
        effects.append(
            {
                "type": "modification",
                "name": f"{clean_title[:16]}改造",
                "part": "全身",
                "kind": "身体改造",
                "state": "已生效",
                "effect": "完成任务获得的身体适应性强化",
                "description": clean_content[:180],
            }
        )
    else:
        effects.append({"type": "attribute", "name": "魅力", "delta": 6, "label": "魅力 +6"})
        effects.append({"type": "currency", "delta": 80, "label": "金钱 +80"})

    desc_lines = [
        line.strip()
        for line in clean_content.splitlines()
        if line.strip() and not line.strip().startswith(("<", "</"))
    ]
    desc = " ".join(desc_lines)[:320] or f"来自任务大厅（{clean_cat}）的联动委托。"

    return {
        "id": f"thq_{uuid.uuid4().hex[:12]}",
        "title": clean_title,
        "rank": rank,
        "status": "active",
        "rewardDilong": reward_dilong,
        "description": desc,
        "objectives": objectives,
        "completionMode": "manual",
        "source": "task_hall",
        "sourceTaskId": str(task_id or "").strip()[:80],
        "category": clean_cat,
        "ruleContent": clean_content[:2000],
        "targetCharacterId": str((target_char or {}).get("id") or ""),
        "targetCharacterName": str((target_char or {}).get("name") or ""),
        "rewardEffects": normalize_quest_reward_effects(effects),
        "appliedChanges": [],
    }


def apply_quest_reward_effects_to_state(
    state: Dict[str, Any],
    quest: Dict[str, Any],
) -> Tuple[List[str], str]:
    """完成任务时，按 quest['rewardEffects'] 精确修改目标人物的各项属性（好感/金钱/概览属性/技能/效果/身体/纹身/改造/物品）。"""
    effects = normalize_quest_reward_effects(quest.get("rewardEffects"))
    if not effects:
        return [], ""

    chars = state.get("characters") if isinstance(state.get("characters"), list) else []
    if not chars:
        return [], ""

    target_id = str(quest.get("targetCharacterId") or "").strip()
    target_name_hint = str(quest.get("targetCharacterName") or "").strip()
    target_char = next((c for c in chars if isinstance(c, dict) and c.get("id") == target_id), None)
    if target_char is None and target_name_hint:
        target_char = next(
            (c for c in chars if isinstance(c, dict) and str(c.get("name") or "").strip() == target_name_hint),
            None,
        )
    if target_char is None:
        sel_id = str(state.get("selectedCharacterId") or "").strip()
        target_char = next((c for c in chars if isinstance(c, dict) and c.get("id") == sel_id), None)
    if target_char is None:
        target_char = chars[0]

    cname = str(target_char.get("name") or "目标人物").strip()
    unit = str(state.get("currencyUnit") or "加隆").strip()
    changes: List[str] = []

    for ef in effects:
        etype = ef["type"]
        delta = int(ef.get("delta") or 0)
        name = str(ef.get("name") or "").strip()

        if etype == "affinity":
            old_v = _safe_int(target_char.get("affinity"), 0, -100, 999)
            new_v = max(-100, min(999, old_v + delta))
            target_char["affinity"] = new_v
            sign = "+" if delta >= 0 else ""
            changes.append(f"{cname} 好感度 {old_v} → {new_v} ({sign}{delta})")

        elif etype == "currency":
            old_v = _safe_int(target_char.get("currency"), 0, 0, 999999999)
            new_v = max(0, min(999999999, old_v + delta))
            target_char["currency"] = new_v
            sign = "+" if delta >= 0 else ""
            changes.append(f"{cname} 金钱 {old_v} → {new_v}{unit} ({sign}{delta})")

        elif etype == "attribute" and name:
            overview = target_char.setdefault("overview", {})
            attrs = overview.setdefault("attributes", [])
            hit = next((a for a in attrs if isinstance(a, dict) and str(a.get("name") or "").strip() == name), None)
            if hit is not None:
                old_v = _safe_int(hit.get("value"), 0, -999999, 999999)
                max_v = _safe_int(hit.get("maxValue"), 100, 1, 999999)
                new_v = max(0, old_v + delta)
                if new_v > max_v:
                    hit["maxValue"] = new_v
                hit["value"] = new_v
            else:
                old_v = 0
                new_v = max(0, delta)
                attrs.append(
                    {
                        "id": f"attr_{uuid.uuid4().hex[:6]}",
                        "name": name,
                        "value": new_v,
                        "maxValue": max(100, new_v),
                        "unit": "",
                        "note": f"来自任务《{quest.get('title', '')}》",
                        "locked": False,
                    }
                )
            sign = "+" if delta >= 0 else ""
            changes.append(f"{cname} 属性「{name}」{old_v} → {new_v} ({sign}{delta})")

        elif etype == "skill" and name:
            skills = target_char.setdefault("skills", [])
            hit = next((s for s in skills if isinstance(s, dict) and str(s.get("name") or "").strip() == name), None)
            gain = delta if delta != 0 else 20
            if hit is not None:
                old_p = _safe_int(hit.get("progress"), 25, 0, 100)
                cur_lvl = str(hit.get("level") or "入门")
                lvl_idx = SKILL_LEVELS.index(cur_lvl) if cur_lvl in SKILL_LEVELS else 0
                new_p = old_p + gain
                while new_p >= 100 and lvl_idx < len(SKILL_LEVELS) - 1:
                    new_p -= 100
                    lvl_idx += 1
                new_p = max(0, min(100, new_p))
                hit["progress"] = new_p
                hit["level"] = SKILL_LEVELS[lvl_idx]
                changes.append(f"{cname} 技能「{name}」→ {hit['level']} ({new_p}%)")
            else:
                lvl = str(ef.get("level") or "入门")
                lvl_idx = SKILL_LEVELS.index(lvl) if lvl in SKILL_LEVELS else 0
                new_p = max(10, abs(gain))
                while new_p >= 100 and lvl_idx < len(SKILL_LEVELS) - 1:
                    new_p -= 100
                    lvl_idx += 1
                new_p = max(10, min(100, new_p))
                final_lvl = SKILL_LEVELS[lvl_idx]
                skills.append(
                    {
                        "id": f"sk_{uuid.uuid4().hex[:6]}",
                        "name": name,
                        "category": str(ef.get("category") or "特殊") or "特殊",
                        "level": final_lvl,
                        "progress": new_p,
                        "description": str(ef.get("description") or f"完成任务《{quest.get('title', '')}》习得。"),
                        "locked": False,
                    }
                )
                changes.append(f"{cname} 习得技能「{name}」({final_lvl} {new_p}%)")

        elif etype == "effect" and name:
            effs = target_char.setdefault("effects", [])
            hit = next((e for e in effs if isinstance(e, dict) and str(e.get("name") or "").strip() == name), None)
            payload = {
                "id": hit["id"] if hit else f"ef_{uuid.uuid4().hex[:6]}",
                "name": name,
                "kind": str(ef.get("kind") or "状态") or "状态",
                "intensity": str(ef.get("state") or "生效中"),
                "duration": str(ef.get("duration") or "持续"),
                "source": f"任务：{quest.get('title', '')}"[:64],
                "description": str(ef.get("description") or ""),
                "locked": bool(hit.get("locked", False)) if hit else False,
            }
            if hit is not None:
                hit.update(payload)
            else:
                effs.append(payload)
            # 同步一条精简状态标签便于总览可见
            tags = target_char.setdefault("statusTags", [])
            if name not in tags and len(tags) < 12:
                tags.append(name[:24])
            changes.append(f"{cname} 获得效果「{name}」({payload['kind']})")

        elif etype == "body":
            body = target_char.setdefault("body", {})
            parts = body.setdefault("parts", [])
            part_name = str(ef.get("part") or name or "整体状态").strip()
            new_state = str(ef.get("state") or ef.get("description") or "已更新").strip()
            if part_name in ("整体状态", "整体", "状态"):
                body["condition"] = new_state[:160]
            else:
                hit = next((p for p in parts if isinstance(p, dict) and str(p.get("part") or "").strip() == part_name), None)
                if hit is not None:
                    hit["state"] = new_state[:48]
                    if ef.get("description"):
                        hit["description"] = str(ef["description"])[:320]
                else:
                    parts.append(
                        {
                            "id": f"bp_{uuid.uuid4().hex[:6]}",
                            "part": part_name[:32],
                            "state": new_state[:48],
                            "description": str(ef.get("description") or f"由任务《{quest.get('title', '')}》引发的变化"),
                            "locked": False,
                        }
                    )
            changes.append(f"{cname} 身体·{part_name} → {new_state[:32]}")

        elif etype == "tattoo" and name:
            tats = target_char.setdefault("tattoos", [])
            hit = next((t for t in tats if isinstance(t, dict) and str(t.get("name") or "").strip() == name), None)
            payload = {
                "id": hit["id"] if hit else f"tat_{uuid.uuid4().hex[:6]}",
                "name": name,
                "part": str(ef.get("part") or "指定部位"),
                "kind": str(ef.get("kind") or "契约印记"),
                "effect": str(ef.get("state") or ef.get("description") or ""),
                "description": str(ef.get("description") or f"完成任务《{quest.get('title', '')}》获得"),
                "locked": bool(hit.get("locked", False)) if hit else False,
            }
            if hit is not None:
                hit.update(payload)
            else:
                tats.append(payload)
            changes.append(f"{cname} 新增纹身「{name}」({payload['part']})")

        elif etype == "modification" and name:
            mods = target_char.setdefault("modifications", [])
            hit = next((m for m in mods if isinstance(m, dict) and str(m.get("name") or "").strip() == name), None)
            payload = {
                "id": hit["id"] if hit else f"mod_{uuid.uuid4().hex[:6]}",
                "name": name,
                "part": str(ef.get("part") or "全身"),
                "kind": str(ef.get("kind") or "身体改造"),
                "state": str(ef.get("state") or "已激活"),
                "effect": str(ef.get("description") or ""),
                "description": str(ef.get("description") or f"完成任务《{quest.get('title', '')}》植入"),
                "locked": bool(hit.get("locked", False)) if hit else False,
            }
            if hit is not None:
                hit.update(payload)
            else:
                mods.append(payload)
            changes.append(f"{cname} 新增改造「{name}」({payload['part']})")

        elif etype == "item" and name:
            items = target_char.setdefault("items", [])
            qty = _safe_int(ef.get("quantity"), 1, 1, 999)
            hit = next((it for it in items if isinstance(it, dict) and str(it.get("name") or "").strip() == name), None)
            if hit is not None:
                hit["quantity"] = _safe_int(hit.get("quantity"), 1, 1, 99999) + qty
            else:
                items.append(
                    {
                        "id": f"itm_{uuid.uuid4().hex[:8]}",
                        "name": name,
                        "category": str(ef.get("category") or "道具") or "道具",
                        "itemType": "任务奖励",
                        "quality": str(ef.get("quality") or "精良"),
                        "quantity": qty,
                        "unit": "件",
                        "value": 0,
                        "state": "完美",
                        "durability": 100,
                        "maxDurability": 100,
                        "slot": "",
                        "description": str(ef.get("description") or f"完成任务《{quest.get('title', '')}》获得的奖励物品。"),
                        "effects": [],
                        "origin": f"任务奖励：{quest.get('title', '')}",
                        "locked": False,
                        "equipped": False,
                    }
                )
            changes.append(f"{cname} 获得物品「{name}」×{qty}")

    return changes, cname


# ─────────────────────── 数据库 + 世界书 + 记忆库 + MVU + 上下文全量拉取引擎 ───────────────────────


def _collect_all_worldbook_entries(
    db: Session,
    char: Optional[Character],
    sess: Optional[ChatSession],
) -> Tuple[List[Dict[str, Any]], int]:
    """收集当前角色卡内置世界书与会话绑定的所有世界书包词条（返回 entries, worldbook_count）。"""
    all_entries: List[Dict[str, Any]] = []
    wb_count = 0

    if char is not None and getattr(char, "embedded_lorebook_json", ""):
        try:
            raw_emb = json.loads(char.embedded_lorebook_json or "[]")
            if isinstance(raw_emb, dict):
                raw_emb = list(raw_emb.values()) if not isinstance(raw_emb.get("entries"), list) else raw_emb["entries"]
            if isinstance(raw_emb, list) and raw_emb:
                wb_count += 1
                for e in raw_emb:
                    if isinstance(e, dict) and e.get("enabled", True) is not False:
                        all_entries.append({**e, "_wbSource": "角色卡内置世界书"})
        except Exception:
            pass

    if sess is not None and getattr(sess, "bound_worldbooks_json", ""):
        try:
            raw_bound = json.loads(sess.bound_worldbooks_json or "[]")
        except Exception:
            raw_bound = []
        wb_ids: List[str] = []
        if isinstance(raw_bound, list):
            for b in raw_bound:
                if isinstance(b, dict) and b.get("enabled", True) and b.get("worldbookId"):
                    wb_ids.append(str(b["worldbookId"]))
                elif isinstance(b, str) and b.strip():
                    wb_ids.append(b.strip())
        if wb_ids:
            pkgs = db.scalars(select(WorldbookPackage).where(WorldbookPackage.id.in_(wb_ids))).all()
            for pkg in pkgs:
                try:
                    pkg_entries = json.loads(pkg.entries_json or "[]")
                except Exception:
                    pkg_entries = []
                if isinstance(pkg_entries, list) and pkg_entries:
                    wb_count += 1
                    for e in pkg_entries:
                        if isinstance(e, dict) and e.get("enabled", True) is not False:
                            all_entries.append({**e, "_wbSource": f"世界书·{pkg.title}"})

    return all_entries, wb_count


def _extract_kv_field(text: str, patterns: Iterable[str], max_len: int = 160) -> str:
    for pat in patterns:
        m = re.search(rf"(?:^|\n|[\s|｜•·])(?:[^\n：:]*?{pat})\s*[：:]\s*([^\n]+)", text, re.IGNORECASE)
        if m:
            val = re.sub(r"[*_`]+", "", m.group(1)).strip()
            if val:
                return val[:max_len]
    return ""


def _enrich_character_from_text_blob(char_obj: Dict[str, Any], text: str, *, source: str) -> None:
    """从世界书段落或剧情状态栏文本中提取 7 大模块字段（绝不覆写已锁定条目或已有丰富手填内容）。"""
    if not text or not text.strip():
        return
    ov = char_obj.setdefault("overview", {})
    body = char_obj.setdefault("body", {})

    if not ov.get("age"):
        ov["age"] = _extract_kv_field(text, ("年龄", "外表年龄", "岁数", "age"), 32)
    if not ov.get("gender"):
        ov["gender"] = _extract_kv_field(text, ("性别", "gender"), 24)
    if not ov.get("race"):
        ov["race"] = _extract_kv_field(text, ("种族", "血统", "race"), 32)
    if not ov.get("occupation"):
        ov["occupation"] = _extract_kv_field(text, ("职业", "身份", "职务", "头衔", "occupation"), 48)
    if not char_obj.get("personality"):
        char_obj["personality"] = _extract_kv_field(text, ("性格", "性情", "气质", "personality"), 240)
    if not char_obj.get("appearance"):
        char_obj["appearance"] = _extract_kv_field(text, ("外貌", "外观", "相貌", "容貌", "appearance"), 280)
    if not char_obj.get("relation") and char_obj.get("role") != "protagonist":
        rel = _extract_kv_field(text, ("关系", "立场", "与主角关系"), 48)
        if rel:
            char_obj["relation"] = rel
    if not char_obj.get("location"):
        loc = _extract_kv_field(text, ("地点", "位置", "所在地", "常驻"), 64)
        if loc:
            char_obj["location"] = loc

    # 好感值解析
    aff_str = _extract_kv_field(text, ("好感值", "好感度", "好感", "亲密度"), 40)
    if aff_str and char_obj.get("role") != "protagonist":
        m_num = re.search(r"(-?\d{1,3})", aff_str)
        if m_num:
            parsed_aff = _safe_int(m_num.group(1), 0, -100, 999)
            if char_obj.get("affinity", 0) == 0 or source == "context_status":
                char_obj["affinity"] = parsed_aff

    # 身体字段
    if not body.get("height"):
        body["height"] = _extract_kv_field(text, ("身高", "height"), 32)
    if not body.get("build"):
        body["build"] = _extract_kv_field(text, ("身材", "体型", "体态", "三围"), 64)
    if not body.get("hair"):
        body["hair"] = _extract_kv_field(text, ("发色", "发型", "头发"), 64)
    if not body.get("eyes"):
        body["eyes"] = _extract_kv_field(text, ("瞳色", "眼眸", "眼睛"), 64)
    if not body.get("skin"):
        body["skin"] = _extract_kv_field(text, ("肤色", "皮肤", "肌肤"), 64)
    clothing = _extract_kv_field(text, ("服装", "穿着", "着装", "衣装", "服饰", "今日着装"), 220)
    if clothing and (not body.get("clothing") or source == "context_status"):
        body["clothing"] = clothing
    cond = _extract_kv_field(text, ("身体状态", "生理状态", "健康", "行为和姿势", "体况"), 160)
    if cond and (not body.get("condition") or source == "context_status"):
        body["condition"] = cond
    sens = _extract_kv_field(text, ("敏感", "身体反应", "性器官反应", "敏感度"), 160)
    if sens and (not body.get("sensitivity") or source == "context_status"):
        body["sensitivity"] = sens

    # 数值属性（如 性欲值: 20/100 / 理智: 80/100 / 体力: 90）
    attrs = ov.setdefault("attributes", [])
    existing_attr_names = {str(a.get("name") or "").strip() for a in attrs if isinstance(a, dict)}
    for m in re.finditer(
        r"(?:^|\n|[\s|｜•·])[^\n：:]{0,4}(体力|精力|理智|魔力|灵力|魅力|性欲值|羞耻度|顺从度|信任度|压力值|疲劳度|饱腹度)\s*[：:]\s*(\d{1,4})(?:\s*/\s*(\d{1,4}))?",
        text,
    ):
        aname = m.group(1).strip()
        val = _safe_int(m.group(2), 0, 0, 9999)
        max_v = _safe_int(m.group(3), 100, 1, 9999) if m.group(3) else max(100, val)
        if aname in existing_attr_names:
            if source == "context_status":
                for a in attrs:
                    if isinstance(a, dict) and a.get("name") == aname and not a.get("locked"):
                        a["value"] = val
                        a["maxValue"] = max(max_v, val)
        else:
            attrs.append(
                {
                    "id": f"attr_{uuid.uuid4().hex[:6]}",
                    "name": aname,
                    "value": val,
                    "maxValue": max_v,
                    "unit": "",
                    "note": f"来自{source}",
                    "locked": False,
                }
            )
            existing_attr_names.add(aname)

    # 技能提取（如 技能：剑术、魔法鉴定、交涉）
    skill_line = _extract_kv_field(text, ("技能", "专长", "擅长", "能力", "天赋", "特长"), 240)
    if skill_line:
        skills = char_obj.setdefault("skills", [])
        existing_sk = {str(s.get("name") or "").strip().lower() for s in skills if isinstance(s, dict)}
        for token in re.split(r"[、，,；;|/]+", skill_line):
            sk_name = re.sub(r"[（(].*?[）)]", "", token).strip()[:40]
            if sk_name and len(sk_name) >= 2 and sk_name.lower() not in existing_sk:
                skills.append(
                    {
                        "id": f"sk_{uuid.uuid4().hex[:6]}",
                        "name": sk_name,
                        "category": "特殊",
                        "level": "熟练",
                        "progress": 55,
                        "description": token.strip()[:200],
                        "locked": False,
                    }
                )
                existing_sk.add(sk_name.lower())
                if len(skills) >= 24:
                    break

    # 效果 / 纹身 / 改造提取
    effect_line = _extract_kv_field(text, ("效果", "状态效果", "Buff", "Debuff", "异常状态", "祝福", "诅咒"), 200)
    if effect_line:
        effs = char_obj.setdefault("effects", [])
        existing_ef = {str(e.get("name") or "").strip().lower() for e in effs if isinstance(e, dict)}
        for tok in re.split(r"[、，,；;|]+", effect_line):
            en = tok.strip()[:40]
            if en and len(en) >= 2 and en.lower() not in existing_ef and en not in ("无", "正常", "暂无"):
                effs.append(
                    {
                        "id": f"ef_{uuid.uuid4().hex[:6]}",
                        "name": en,
                        "kind": "状态",
                        "intensity": "",
                        "duration": "持续",
                        "source": source,
                        "description": en,
                        "locked": False,
                    }
                )
                existing_ef.add(en.lower())

    tat_line = _extract_kv_field(text, ("纹身", "印记", "魔纹", "淫纹", "奴纹", "契约纹"), 200)
    if tat_line and tat_line not in ("无", "暂无", "没有"):
        tats = char_obj.setdefault("tattoos", [])
        existing_tat = {str(t.get("name") or "").strip().lower() for t in tats if isinstance(t, dict)}
        for tok in re.split(r"[、，,；;|]+", tat_line):
            tn = tok.strip()[:48]
            if tn and len(tn) >= 2 and tn.lower() not in existing_tat:
                tats.append(
                    {
                        "id": f"tat_{uuid.uuid4().hex[:6]}",
                        "name": tn,
                        "part": "躯体",
                        "kind": "魔法纹身" if any(k in tn for k in ("魔", "契约", "印", "诅咒")) else "普通纹身",
                        "effect": "",
                        "description": tn,
                        "locked": False,
                    }
                )
                existing_tat.add(tn.lower())

    mod_line = _extract_kv_field(text, ("改造", "义体", "植入", "身体改造", "强化"), 200)
    if mod_line and mod_line not in ("无", "暂无", "没有"):
        mods = char_obj.setdefault("modifications", [])
        existing_mod = {str(m.get("name") or "").strip().lower() for m in mods if isinstance(m, dict)}
        for tok in re.split(r"[、，,；;|]+", mod_line):
            mn = tok.strip()[:48]
            if mn and len(mn) >= 2 and mn.lower() not in existing_mod:
                mods.append(
                    {
                        "id": f"mod_{uuid.uuid4().hex[:6]}",
                        "name": mn,
                        "part": "全身",
                        "kind": "机械改造" if any(k in mn for k in ("机械", "义体", "芯片", "赛博")) else "身体改造",
                        "state": "运行正常",
                        "effect": "",
                        "description": mn,
                        "locked": False,
                    }
                )
                existing_mod.add(mn.lower())

    if not char_obj.get("bio"):
        clean_summary = clean_card_generator_noise(re.sub(r"\s+", " ", text).strip())
        if clean_summary:
            char_obj["bio"] = clean_summary[:320]


def hydrate_arcadia_state_from_database(
    db: Session,
    user: User,
    char: Optional[Character],
    sess: Optional[ChatSession],
    state: Dict[str, Any],
    *,
    force_refresh: bool = False,
) -> Tuple[Dict[str, Any], Dict[str, Any]]:
    """从数据库（记忆库、ACU表、MVU、世界书、剧情状态）与近期聊天上下文全量同步阿卡狄亚人物与整个世界。
    核心保证：
    1. 拦截/清理被误识别为人物的非人物卡名（如 `VTB拍卖会` / `由小说角色卡提取器生成`）；
    2. 真实剧情人物从数据库（记忆库表格/ACU表/身份档案/MVU/世界书/状态栏）完整拉取并填充 7 大人物模块；
    3. 全量识别整个世界（所有世界书词条、地点全图、势力组织、世界观规则、世界事件时间线），而不仅限于当前场景切片；
    4. 严格保护所有 `locked=True` 的条目与玩家手工记录。
    """
    out = copy.deepcopy(state)
    card_name = str(char.name if char is not None else "").strip()

    # 读取记忆库配置、ACU 表、身份档案
    memory_db: Dict[str, Any] = {}
    if sess is not None and getattr(sess, "memory_db_json", ""):
        try:
            parsed_mdb = json.loads(sess.memory_db_json or "{}")
            if isinstance(parsed_mdb, dict):
                memory_db = parsed_mdb
        except Exception:
            memory_db = {}

    ident = memory_db.get("identityProfiles") or memory_db.get("identity_profiles") or {}
    if not isinstance(ident, dict):
        ident = {}
    ignored_entities = [str(x).strip() for x in (ident.get("ignoredEntities") or []) if str(x).strip()]
    author_aliases = [str(x).strip() for x in (ident.get("authorAliases") or []) if str(x).strip()]
    npc_aliases = [str(x).strip() for x in (ident.get("npcAliases") or []) if str(x).strip()]
    ignored_lower = {x.lower() for x in ignored_entities + author_aliases}

    card_non_person = is_non_person_card(
        char,
        ignored_entities=ignored_entities,
        author_aliases=author_aliases,
    )

    # 1. 修正主角名（把 sssss 之类的占位昵称替换为人设/真实主角名）
    protagonist_name = resolve_protagonist_name(db, user, sess, memory_db)
    chars: List[Dict[str, Any]] = [c for c in (out.get("characters") or []) if isinstance(c, dict)]

    # 2. 清理历史遗留的非人物卡名角色（如 VTB拍卖会 由小说角色卡提取器生成），保留用户锁定项
    cleaned_chars: List[Dict[str, Any]] = []
    removed_card_title_count = 0
    for c in chars:
        cname = str(c.get("name") or "").strip()
        is_protag = c.get("role") == "protagonist" or c.get("id") == "char_protagonist"
        if is_protag:
            if is_placeholder_user_name(cname) and protagonist_name and not is_placeholder_user_name(protagonist_name):
                c["name"] = protagonist_name
            c["title"] = clean_card_generator_noise(c.get("title") or "") or "主角"
            c["bio"] = clean_card_generator_noise(c.get("bio") or "")
            cleaned_chars.append(c)
            continue

        if card_non_person and not c.get("locked"):
            # 检查是否是自动生成的卡片名或包含提取器噪音
            if (
                (card_name and cname.lower() == card_name.lower())
                or "提取器" in str(c.get("title") or "")
                or "提取器" in str(c.get("bio") or "")
                or (c.get("id") == "char_companion" and looks_like_non_person_card_title(cname, ""))
            ):
                removed_card_title_count += 1
                continue
        c["title"] = clean_card_generator_noise(c.get("title") or "")
        c["bio"] = clean_card_generator_noise(c.get("bio") or "")
        cleaned_chars.append(c)
    chars = cleaned_chars

    # 字符查找与合并工具
    def _find_or_add_char(
        name: str,
        *,
        role: str = "major",
        relation: str = "",
        title: str = "",
        location: str = "",
        source: str = "database",
    ) -> Optional[Dict[str, Any]]:
        clean_n = clean_card_generator_noise(name)[:48]
        if not clean_n:
            return None
        for existing in chars:
            if str(existing.get("name") or "").strip().lower() == clean_n.lower():
                if relation and not existing.get("relation"):
                    existing["relation"] = relation[:48]
                if title and not existing.get("title"):
                    existing["title"] = clean_card_generator_noise(title)[:48]
                if location and not existing.get("location"):
                    existing["location"] = location[:80]
                return existing
        if len(chars) >= 36:
            return None
        new_char = normalize_character_record(
            {
                "id": f"char_{uuid.uuid4().hex[:8]}",
                "name": clean_n,
                "role": role,
                "title": clean_card_generator_noise(title),
                "affinity": 0,
                "relation": relation or "剧情人物",
                "location": location or str((out.get("world") or {}).get("region") or ""),
                "statusTags": ["剧情已识别"],
                "bio": "",
                "currency": 0,
                "source": source,
            },
            len(chars),
            norm_items=[],
        )
        chars.append(new_char)
        return new_char

    # 3. 加载所有数据库数据源：世界书、记忆库条目、ACU表、MVU、story_state、近期聊天记录
    wb_entries, wb_count = _collect_all_worldbook_entries(db, char, sess)
    mem_entries: List[ChatMemoryEntry] = []
    recent_msgs: List[ChatMessageEntity] = []
    if sess is not None:
        mem_entries = list(
            db.scalars(
                select(ChatMemoryEntry)
                .where(ChatMemoryEntry.chat_id == sess.id)
                .order_by(ChatMemoryEntry.entry_index.asc())
                .limit(120)
            ).all()
        )
        recent_msgs = list(
            db.scalars(
                select(ChatMessageEntity)
                .where(ChatMessageEntity.chat_id == sess.id)
                .order_by(ChatMessageEntity.seq.desc())
                .limit(20)
            ).all()
        )
        recent_msgs.reverse()

    # 解析世界结构准备填充
    world = normalize_world_record(
        out.get("world"),
        default_region=(char.initial_location if char is not None else "") or "起点城镇",
        char_count=len(chars),
    )
    loc_names_lower = {str(x.get("name") or "").strip().lower() for x in world["locations"]}
    fac_names_lower = {str(x.get("name") or "").strip().lower() for x in world["factions"]}
    lore_titles_lower = {str(x.get("title") or "").strip().lower() for x in world["loreEntries"]}
    event_titles_lower = {str(x.get("title") or "").strip().lower() for x in world["worldEvents"]}

    def _add_location(name: str, *, region: str = "", kind: str = "地点", desc: str = "", status: str = "已知", is_current: bool = False) -> None:
        clean = clean_card_generator_noise(name)[:80]
        if not clean or len(clean) < 2 or clean.lower() in loc_names_lower or len(world["locations"]) >= 48:
            return
        world["locations"].append(
            {
                "id": f"loc_{uuid.uuid4().hex[:6]}",
                "name": clean,
                "region": region[:64],
                "kind": kind[:24],
                "description": clean_card_generator_noise(desc)[:360],
                "status": status[:32],
                "isCurrent": is_current or (clean == world["region"]),
                "locked": False,
            }
        )
        loc_names_lower.add(clean.lower())

    def _add_faction(name: str, *, stance: str = "中立", territory: str = "", leader: str = "", desc: str = "") -> None:
        clean = clean_card_generator_noise(name)[:60]
        if not clean or len(clean) < 2 or clean.lower() in fac_names_lower or len(world["factions"]) >= 32:
            return
        world["factions"].append(
            {
                "id": f"fac_{uuid.uuid4().hex[:6]}",
                "name": clean,
                "stance": stance[:32] or "中立",
                "territory": territory[:80],
                "leader": leader[:48],
                "desc": clean_card_generator_noise(desc)[:360],
                "locked": False,
            }
        )
        fac_names_lower.add(clean.lower())

    def _add_lore(title: str, *, category: str = "世界设定", summary: str = "", source: str = "worldbook") -> None:
        clean = clean_card_generator_noise(title)[:80]
        if not clean or clean.lower() in lore_titles_lower or len(world["loreEntries"]) >= 40:
            return
        world["loreEntries"].append(
            {
                "id": f"lore_{uuid.uuid4().hex[:6]}",
                "title": clean,
                "category": category[:24],
                "summary": clean_card_generator_noise(summary)[:500],
                "source": source[:32],
                "locked": False,
            }
        )
        lore_titles_lower.add(clean.lower())

    def _add_world_event(time_label: str, title: str, *, impact: str = "", summary: str = "", source: str = "memory") -> None:
        clean = clean_card_generator_noise(title)[:80]
        if not clean or clean.lower() in event_titles_lower or len(world["worldEvents"]) >= 32:
            return
        world["worldEvents"].append(
            {
                "id": f"evt_{uuid.uuid4().hex[:6]}",
                "timeLabel": str(time_label or "").strip()[:48],
                "title": clean,
                "impact": str(impact or "").strip()[:80],
                "summary": clean_card_generator_noise(summary)[:400],
                "source": source[:32],
            }
        )
        event_titles_lower.add(clean.lower())

    # 3A. 扫描所有世界书词条 -> 分流识别「世界全貌/规则/地点/势力」与「人物档案」
    if not world["worldName"] and card_name:
        world["worldName"] = clean_card_generator_noise(card_name)[:80] if card_non_person else f"{card_name}的世界"

    recognized_world_entries = 0
    for entry in wb_entries:
        etitle = str(entry.get("title") or entry.get("comment") or "").strip()
        econtent = str(entry.get("content") or "").strip()
        ekeys = entry.get("keywords") or entry.get("key") or []
        if isinstance(ekeys, str):
            ekeys = [x.strip() for x in ekeys.split(",") if x.strip()]
        esource = str(entry.get("_wbSource") or "worldbook")
        if not etitle and ekeys:
            etitle = str(ekeys[0]).strip()
        if not etitle or not econtent:
            continue

        # 优先识别世界观/核心规则（避免“地下拍卖会核心规则”“学院校规”等规则词条被地点/势力关键词抢先截走）
        if _WORLD_RULE_HINT_RE.search(etitle) or (
            bool(entry.get("constant")) and not _FACTION_HINT_RE.search(etitle) and not _LOCATION_HINT_RE.search(etitle)
        ):
            _add_lore(etitle, category="世界规则", summary=econtent[:460], source=esource)
            recognized_world_entries += 1
            if not world["overview"] and any(k in etitle for k in ("世界观", "背景", "简介", "总览", "世界")):
                world["overview"] = clean_card_generator_noise(econtent)[:900]
            if any(k in etitle for k in ("规则", "法则", "体系", "货币", "禁忌", "协议", "条例")):
                compact_rule = re.sub(r"\s+", " ", econtent).strip()[:140]
                rule_line = f"{etitle}：{compact_rule}"
                if rule_line not in world["coreRules"] and len(world["coreRules"]) < 16:
                    world["coreRules"].append(rule_line)
            continue
        if _FACTION_HINT_RE.search(etitle):
            _add_faction(etitle, desc=econtent[:320])
            _add_lore(etitle, category="势力组织", summary=econtent[:420], source=esource)
            recognized_world_entries += 1
            continue
        if _LOCATION_HINT_RE.search(etitle):
            _add_location(etitle, kind="世界地点", desc=econtent[:320])
            _add_lore(etitle, category="地理地点", summary=econtent[:420], source=esource)
            recognized_world_entries += 1
            continue

        # 判断是否为单独的人物词条
        if _CHARACTER_CONTENT_HINT_RE.search(econtent) and is_plausible_person_name(
            etitle,
            card_name=card_name,
            card_is_non_person=card_non_person,
            ignored_lower=ignored_lower,
            location_lower=loc_names_lower,
            faction_lower=fac_names_lower,
        ):
            c_obj = _find_or_add_char(etitle, role="major", source="worldbook")
            if c_obj is not None:
                _enrich_character_from_text_blob(c_obj, econtent, source="worldbook")
        else:
            # 其他世界书词条归入世界词条总览，确保不漏任何设定
            _add_lore(etitle, category="世界词条", summary=econtent[:420], source=esource)
            recognized_world_entries += 1

    # 如果角色卡本身描述包含丰富世界观，补充到 world.overview
    if char is not None and not world["overview"] and char.system_persona:
        persona_txt = clean_card_generator_noise(char.system_persona)
        if persona_txt:
            world["overview"] = persona_txt[:700]

    # 3B. 扫描记忆库自定义表格（customTables）与 ACU 动态表格（acuSheets）
    acu_tables_count = 0
    all_tables: List[Tuple[str, List[str], List[Any]]] = []

    raw_custom_tables = memory_db.get("customTables") or []
    if isinstance(raw_custom_tables, list):
        for tbl in raw_custom_tables:
            if isinstance(tbl, dict):
                tname = str(tbl.get("name") or tbl.get("title") or "").strip()
                cols = [str(c).strip() for c in (tbl.get("columns") or [])]
                rows = tbl.get("rows") or []
                if isinstance(rows, list):
                    all_tables.append((tname, cols, rows))

    raw_acu = memory_db.get("acuSheets") or memory_db.get("acu_sheets") or {}
    if isinstance(raw_acu, dict):
        sheets_iter = raw_acu.values() if not isinstance(raw_acu.get("sheets"), list) else raw_acu["sheets"]
        for sh in sheets_iter:
            if not isinstance(sh, dict):
                continue
            tname = str(sh.get("name") or sh.get("title") or "").strip()
            content = sh.get("content")
            if isinstance(content, list) and len(content) >= 2 and isinstance(content[0], list):
                cols = [str(c).strip() for c in content[0]]
                rows = content[1:]
                all_tables.append((tname, cols, rows))
                acu_tables_count += 1

    def _row_to_dict(cols: List[str], row: Any) -> Dict[str, str]:
        if isinstance(row, dict):
            return {str(k).strip(): str(v).strip() for k, v in row.items() if str(v or "").strip()}
        if isinstance(row, list):
            # ACU 表的第 0 列往往是行号，若 len(row) == len(cols) 直接配对；若 row 多 1 列跳过 row[0]
            vals = row[1:] if len(row) == len(cols) + 1 else row
            return {
                cols[i]: str(vals[i]).strip()
                for i in range(min(len(cols), len(vals)))
                if cols[i] and str(vals[i] or "").strip()
            }
        return {}

    for tname, cols, rows in all_tables:
        tlow = tname.lower()
        is_char_tbl = any(k in tname for k in ("人物", "角色", "NPC", "登场", "伙伴", "关系", "好感")) or "char" in tlow
        is_skill_tbl = any(k in tname for k in ("技能", "能力", "天赋"))
        is_effect_tbl = any(k in tname for k in ("效果", "状态", "Buff", "诅咒", "祝福"))
        is_body_tbl = any(k in tname for k in ("身体", "外貌", "着装", "服装"))
        is_tat_tbl = any(k in tname for k in ("纹身", "印记"))
        is_mod_tbl = any(k in tname for k in ("改造", "义体", "植入"))
        is_loc_tbl = any(k in tname for k in ("地点", "地图", "区域", "场景", "世界"))
        is_fac_tbl = any(k in tname for k in ("势力", "组织", "阵营", "公会"))
        is_evt_tbl = any(k in tname for k in ("事件", "大事", "时间线", "纪要", "任务"))

        for row in rows[:80]:
            rd = _row_to_dict(cols, row)
            if not rd:
                continue
            joined_kv = "\n".join(f"{k}：{v}" for k, v in rd.items())

            if is_loc_tbl and not is_char_tbl:
                loc_name = next((v for k, v in rd.items() if any(w in k for w in ("地点", "名称", "区域", "地名", "场所"))), "")
                if loc_name:
                    _add_location(
                        loc_name,
                        region=next((v for k, v in rd.items() if "所属" in k or "大区" in k), ""),
                        desc=joined_kv[:300],
                    )
                continue

            if is_fac_tbl and not is_char_tbl:
                fac_name = next((v for k, v in rd.items() if any(w in k for w in ("势力", "组织", "名称", "阵营"))), "")
                if fac_name:
                    _add_faction(
                        fac_name,
                        stance=next((v for k, v in rd.items() if any(w in k for w in ("立场", "态度", "关系"))), "中立"),
                        desc=joined_kv[:300],
                    )
                continue

            if is_evt_tbl and not is_char_tbl:
                ev_title = next((v for k, v in rd.items() if any(w in k for w in ("事件", "标题", "名称", "概要"))), "")
                if ev_title:
                    _add_world_event(
                        next((v for k, v in rd.items() if any(w in k for w in ("时间", "日期", "第"))), ""),
                        ev_title,
                        summary=joined_kv[:320],
                        source=f"表格·{tname}",
                    )
                continue

            if is_char_tbl or is_skill_tbl or is_effect_tbl or is_body_tbl or is_tat_tbl or is_mod_tbl:
                person_name = next(
                    (
                        v
                        for k, v in rd.items()
                        if any(w in k for w in ("姓名", "角色名", "人物", "角色", "名字", "名称", "对象", "归属"))
                    ),
                    "",
                )
                if not person_name:
                    continue
                # 若命中主角名则更新主角，否则检查是否为合法剧情人物
                if person_name.strip().lower() == protagonist_name.lower() or person_name.strip() in ("主角", "玩家"):
                    c_obj = chars[0] if chars else None
                elif is_plausible_person_name(
                    person_name,
                    card_name=card_name,
                    card_is_non_person=card_non_person,
                    ignored_lower=ignored_lower,
                    location_lower=loc_names_lower,
                    faction_lower=fac_names_lower,
                ):
                    rel_val = next((v for k, v in rd.items() if any(w in k for w in ("关系", "立场", "身份"))), "")
                    loc_val = next((v for k, v in rd.items() if any(w in k for w in ("地点", "位置", "所在"))), "")
                    c_obj = _find_or_add_char(
                        person_name,
                        role="major",
                        relation=rel_val,
                        location=loc_val,
                        source="database",
                    )
                else:
                    c_obj = None

                if c_obj is not None:
                    _enrich_character_from_text_blob(c_obj, joined_kv, source="database")
                    # 关系表定向写入 relations
                    rel_target = next((v for k, v in rd.items() if any(w in k for w in ("关系对象", "目标", "关联人物"))), "")
                    rel_type = next((v for k, v in rd.items() if any(w in k for w in ("关系类型", "关系", "态度"))), "")
                    if rel_target and rel_target != c_obj["name"]:
                        rels = c_obj.setdefault("relations", [])
                        if not any(r.get("targetName") == rel_target for r in rels):
                            rels.append(
                                {
                                    "id": f"rel_{uuid.uuid4().hex[:6]}",
                                    "targetName": rel_target[:48],
                                    "relationType": (rel_type or "相识")[:32],
                                    "affinity": _safe_int(c_obj.get("affinity"), 0, -100, 999),
                                    "attitude": "",
                                    "summary": joined_kv[:240],
                                    "locked": False,
                                }
                            )

    # 3C. 记忆库身份档案里的 npcAliases
    for alias in npc_aliases[:24]:
        if is_plausible_person_name(
            alias,
            card_name=card_name,
            card_is_non_person=card_non_person,
            ignored_lower=ignored_lower,
            location_lower=loc_names_lower,
            faction_lower=fac_names_lower,
        ):
            _find_or_add_char(alias, role="major", relation="剧情人物", source="database")

    # 3D. 记忆库剧情纪要（ChatMemoryEntry） -> 世界事件时间线 / 写作世界指令 + 人物共现识别
    for me in mem_entries:
        me_kind = str(getattr(me, "entry_kind", "story") or "story").strip()
        me_summary = str(getattr(me, "summary", "") or "").strip()
        if me_kind == "writing_directive":
            if me.title and me_summary:
                _add_lore(me.title, category="世界指令", summary=me_summary[:420], source="memory")
            continue
        imp_val = getattr(me, "importance", 3)
        _add_world_event(
            f"第{me.source_start_seq}~{me.source_end_seq}楼" if me.source_end_seq else "",
            me.title or f"剧情纪要 #{me.entry_index}",
            impact=f"重要度 {imp_val}" if imp_val else "",
            summary=me_summary[:320],
            source="memory",
        )
        try:
            ents = json.loads(me.entities_json or "[]")
        except Exception:
            ents = []
        if isinstance(ents, list):
            for ent in ents[:12]:
                ent_name = str(ent or "").strip()
                if is_plausible_person_name(
                    ent_name,
                    card_name=card_name,
                    card_is_non_person=card_non_person,
                    ignored_lower=ignored_lower,
                    location_lower=loc_names_lower,
                    faction_lower=fac_names_lower,
                ):
                    c_obj = _find_or_add_char(ent_name, role="minor", relation="剧情登场人物", source="database")
                    if c_obj is not None and not c_obj.get("bio") and me_summary:
                        c_obj["bio"] = f"曾在「{me.title}」中登场：{me_summary[:180]}"

    # 宏观摘要与写作指令同步到世界词条
    macro_summary = str(memory_db.get("macroSummary") or "").strip()
    if macro_summary:
        _add_world_event("宏观脉络", "剧情宏观总览", summary=macro_summary[:400], source="memory")
        if not world["overview"]:
            world["overview"] = macro_summary[:800]

    for wd in (memory_db.get("writingDirectives") or [])[:12]:
        if isinstance(wd, dict) and wd.get("enabled", True):
            wtitle = str(wd.get("title") or wd.get("name") or "").strip()
            wbody = str(wd.get("content") or "").strip()
            if wtitle and wbody:
                _add_lore(wtitle, category="世界指令", summary=wbody[:420], source="memory")

    # 3E. MVU 状态变量（sess.mvu_state_json）同步人物与世界
    if sess is not None and getattr(sess, "mvu_state_json", ""):
        try:
            mvu = json.loads(sess.mvu_state_json or "{}")
        except Exception:
            mvu = {}
        stat_data = mvu.get("stat_data") if isinstance(mvu, dict) else None
        if isinstance(stat_data, dict):
            for k, v in stat_data.items():
                ks = str(k).strip()
                if not isinstance(v, dict):
                    continue
                if any(w in ks for w in ("世界", "场景", "环境", "时间", "world", "scene")):
                    loc = str(v.get("地点") or v.get("位置") or v.get("location") or "").strip()
                    if loc:
                        _add_location(loc, kind="场景节点", desc=json.dumps(v, ensure_ascii=False)[:240])
                        if force_refresh or world["region"] in ("", "起点城镇"):
                            world["region"] = loc[:120]
                    tlabel = str(v.get("时间") or v.get("日期") or v.get("time") or "").strip()
                    if tlabel and (force_refresh or world["dayLabel"] == "第1日 10:00"):
                        world["dayLabel"] = tlabel[:48]
                elif is_plausible_person_name(
                    ks,
                    card_name=card_name,
                    card_is_non_person=card_non_person,
                    ignored_lower=ignored_lower,
                    location_lower=loc_names_lower,
                    faction_lower=fac_names_lower,
                ):
                    c_obj = _find_or_add_char(ks, role="major", source="mvu")
                    if c_obj is not None:
                        flat_lines = []
                        for sub_k, sub_v in v.items():
                            if isinstance(sub_v, (str, int, float)):
                                flat_lines.append(f"{sub_k}：{sub_v}")
                        _enrich_character_from_text_blob(c_obj, "\n".join(flat_lines), source="mvu")

    # 3F. story_state_json 当前场景与地点同步
    if sess is not None and getattr(sess, "story_state_json", ""):
        try:
            sst = json.loads(sess.story_state_json or "{}")
        except Exception:
            sst = {}
        if isinstance(sst, dict):
            loc = str(sst.get("location") or "").strip()
            if loc:
                _add_location(loc, kind="当前地点", is_current=True)
                if force_refresh or world["region"] in ("", "起点城镇"):
                    world["region"] = loc[:120]
            if sst.get("time") and (force_refresh or world["dayLabel"] == "第1日 10:00"):
                world["dayLabel"] = str(sst["time"])[:48]
            if sst.get("weather") and (force_refresh or world["weather"] == "微风晴朗，街巷安宁"):
                world["weather"] = str(sst["weather"])[:120]

    # 3G. 近期聊天上下文状态栏提取（兼容 ---芬琪状态栏--- / <StatusBlock> 等剧情内嵌状态栏）
    for msg in recent_msgs:
        try:
            branches = json.loads(msg.branches_json or '[""]')
            idx = max(0, min(int(msg.active_branch_index or 0), len(branches) - 1))
            txt = str(branches[idx] or "")
        except Exception:
            txt = ""
        if not txt.strip():
            continue
        matches = list(_STATUS_HEADER_RE.finditer(txt))
        for m_idx, match in enumerate(matches):
            pname = match.group(1).strip()
            start_pos = match.end()
            end_pos = matches[m_idx + 1].start() if m_idx + 1 < len(matches) else min(len(txt), start_pos + 1600)
            block_txt = txt[start_pos:end_pos]
            if is_plausible_person_name(
                pname,
                card_name=card_name,
                card_is_non_person=card_non_person,
                ignored_lower=ignored_lower,
                location_lower=loc_names_lower,
                faction_lower=fac_names_lower,
            ):
                c_obj = _find_or_add_char(pname, role="favorite", relation="剧情人物", source="context")
                if c_obj is not None:
                    _enrich_character_from_text_blob(c_obj, block_txt, source="context_status")
            # 从状态栏头部提取地点，如 『外缘区上空·圣诞飞船』 / 『前哨基地指挥中心』
            loc_hits = re.findall(r"『([^』]{2,28})』", block_txt[:220])
            if loc_hits:
                cand_loc = loc_hits[-1].strip()
                if not re.fullmatch(r"[\d/:\-\s]+", cand_loc) and cand_loc != pname:
                    _add_location(cand_loc, kind="剧情地点", desc="从剧情状态栏自动识别")

    # 3H. 自动补全主角与已识别 NPC 之间的双向关系索引（当关系为空时）
    if len(chars) >= 2:
        protag = chars[0]
        p_rels = protag.setdefault("relations", [])
        p_rel_targets = {str(r.get("targetName") or "").strip().lower() for r in p_rels if isinstance(r, dict)}
        for npc in chars[1:]:
            nname = str(npc.get("name") or "").strip()
            if nname and nname.lower() not in p_rel_targets:
                p_rels.append(
                    {
                        "id": f"rel_{uuid.uuid4().hex[:6]}",
                        "targetName": nname,
                        "relationType": str(npc.get("relation") or "同行角色")[:32],
                        "affinity": _safe_int(npc.get("affinity"), 0, -100, 999),
                        "attitude": str(npc.get("title") or "")[:48],
                        "summary": str(npc.get("bio") or "")[:180],
                        "locked": False,
                    }
                )
                p_rel_targets.add(nname.lower())

    # 更新世界识别覆盖率统计（直观回答玩家“是否识别整个世界”）
    world["presentCount"] = len(chars)
    world["coverage"] = {
        "worldbookCount": wb_count,
        "worldbookEntriesTotal": len(wb_entries),
        "recognizedWorldEntries": max(recognized_world_entries, len(world["loreEntries"])),
        "memoryEntriesTotal": len(mem_entries),
        "acuTablesCount": acu_tables_count,
        "lastSyncedAt": datetime.now(timezone.utc).isoformat(),
    }

    out["characters"] = chars
    out["world"] = world
    valid_ids = {str(c.get("id") or "") for c in chars}
    if str(out.get("selectedCharacterId") or "") not in valid_ids and chars:
        out["selectedCharacterId"] = chars[0]["id"]

    stats = {
        "charactersTotal": len(chars),
        "removedCardTitleCharacters": removed_card_title_count,
        "worldbookCount": wb_count,
        "worldbookEntriesTotal": len(wb_entries),
        "locationsTotal": len(world["locations"]),
        "factionsTotal": len(world["factions"]),
        "loreEntriesTotal": len(world["loreEntries"]),
        "worldEventsTotal": len(world["worldEvents"]),
        "memoryEntriesTotal": len(mem_entries),
        "acuTablesCount": acu_tables_count,
    }
    return out, stats
