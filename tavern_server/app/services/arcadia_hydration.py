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
    ArchivedMemoryBlock,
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
# 非人物概念 / 道具 / 器具 / 设施 / 机制 / 流程 / 药剂 / 装备 标题拦截（精确多字词与安全后缀，绝不误伤人名）
_NON_PERSON_OBJECT_OR_CONCEPT_TITLE_RE = re.compile(
    r"(展台|刑架|刑台|刑椅|拘束|束缚|铁链|锁链|手铐|脚镣|镣铐|项圈|颈环|口球|眼罩|皮鞭|鞭子|绳索|"
    r"铁笼|牢笼|笼子|束缚椅|电动椅|调教台|调教椅|展示架|展示柜|保险柜|操作台|工作台|手术台|"
    r"装置|仪器|器械|器具|道具|工具|设备|设施|机器|机械臂|芯片|摄像头|监控器|传感器|门锁|密码锁|指纹锁|"
    r"药剂|药水|魔药|丹药|药丸|试剂|毒素|血清|毒药|春药|解药|麻醉剂|迷药|"
    r"服饰|服装|礼服|制服|泳装|内衣|丝袜|cos服|盔甲|铠甲|护甲|武器|法杖|盾牌|匕首|手枪|步枪|"
    r"项链|手镯|手环|戒指|耳环|徽章|凭证|门票|卡片|证书|合同|契约书|协议书|手册|说明书|清单|目录|表格|榜单|"
    r"概念|设定|机制|原理|流程|步骤|阶段|制度|法案|条例|规章|守则|公约|律法|禁忌|条款|规则|协议|体系|架构|"
    r"模式|玩法|仪式|术式|法术|魔法|咒语|词条|术语|名词|定义|百科|说明|豁免权|特权|权限|等级|评级|分级|排名|"
    r"经济|市场|贸易|交易|拍卖|活动|任务|委托|剧情线|事件|现象|病症|症状|药物|毒理|姿态|姿势|体位|"
    r"调教法|洗脑|催眠|改造方案|手术|计划|企划|项目|方案|策略|情报|线索|传闻|年表|时间线|地图|指南|攻略|"
    r"注意事项|免责声明|提示词|指令|格式|模板|样式|美化|状态栏|面板|界面|"
    r"\b(?:item|prop|device|tool|weapon|armor|potion|drug|outfit|costume|concept|mechanic|rule|protocol|ritual|spell|term|glossary|guide|manual)\b)",
    re.IGNORECASE,
)

# 正文出现道具/设施/物品/概念/机制结构化字段（命中即说明该词条在定义“物/概念”，而非具体人物）
_NON_PERSON_OBJECT_FIELD_RE = re.compile(
    r"(?:^|\n|\s)(?:道具主体材质|道具形状构造|道具名称|道具说明|道具效果|道具描述|道具功能|道具用途|"
    r"物品名称|物品描述|物品效果|物品属性|物品来源|器具构造|器具材质|束缚锁扣分布|锁扣分布|强制姿态描述|"
    r"主体材质|形状构造|外形构造|结构构造|材质|构造|规格|尺寸|耐久|售价|价格|造价|获取途径|获取方式|"
    r"使用方法|使用说明|使用方式|使用效果|操作方法|操作方式|操作流程|适用对象|适用场景|触发条件|"
    r"生效条件|核心机制|核心原则|工作原理|运作原理|运转机制|规则说明|制度说明|概念定义|术语定义|"
    r"持续效果|主要功效|功效|用途|副作用|注意事项|免责声明|禁忌事项|"
    r"Item_Name|Item_Data|Core_Effects|Price|Material|Structure|Usage|Mechanism|Protocol)\s*[：:]",
    re.IGNORECASE,
)

# 正文首段显式物/概念定义语句（避免纯散文描述道具/概念被误认作人物）
_NON_PERSON_PROSE_LEAD_RE = re.compile(
    r"(?:是一件|是一种|是一套|是一座|是一台|是一个(?:装置|道具|器具|机制|概念|制度|系统|流程|仪式|设施|展台|平台)|"
    r"该道具|此道具|本道具|该装置|此装置|该器具|该设施|该机制|本机制|该制度|本制度|该规则|本规则|该概念|本概念|"
    r"用于(?:固定|束缚|捆绑|拘束|展示|惩罚|调教|控制|麻醉|治疗|交易|拍卖|约束|限制)|"
    r"底座呈|金属框架|金属刑架|高强度皮革|可锁死的滚轮)",
    re.IGNORECASE,
)

# 强人物档案结构特征（至少命中 2 项独立人物属性键，且排除单独的通用 name: 键）
_STRONG_CHAR_FIELD_RE = re.compile(
    r"(?:^|\n|[ \t])(?:Chinese\s*name|English\s*name|Nickname|age|gender|sex|height|weight|race|species|"
    r"identity|occupation|personality|coretraits|core_traits|appearance|background_story|hair|eyes|skin|clothing|"
    r"姓名|中文名|真名|昵称|年龄|外表年龄|性别|身高|体重|种族|外貌|容貌|性格|性情|身份|职业|背景故事|人物简介|个人档案|三围|发色|瞳色|爱好|好感度)\s*[：:]",
    re.IGNORECASE,
)

# 自然散文人物词条多维度检测（至少命中 3 个独立维度且无道具/概念特征，才按人物识别）
_PERSON_PROSE_DIMENSIONS: Tuple[re.Pattern[str], ...] = (
    re.compile(r"(?:\d{1,2}\s*岁|年龄|年纪|芳龄|成年女性|少女|青年|大叔|少年)"),
    re.compile(r"(?:性格|性情|脾气|为人|内心|表面上|骨子里|温柔|冷淡|傲娇|腹黑|活泼|害羞|坚韧)"),
    re.compile(r"(?:发色|长发|短发|双马尾|黑发|白发|金发|栗色|瞳色|眼眸|大眼睛|身高\s*\d|身材|容貌|面容|皮肤白皙)"),
    re.compile(r"(?:职业|身份|出身|毕业于|就读于|担任|身为|是一名|是一位|原本是|曾是|老板娘|偶像|主播|学生|医生|骑士|管家)"),
    re.compile(r"(?:喜欢|讨厌|爱好|习惯|口头禅|梦想|过去曾|幼年|童年|从小)"),
)

# 人物词条标题常见前缀清理（如 [人物] 奶绿 / 角色：小琳 / 嘉然（然然）），注意保留 V-嘉然 这类专有艺名
_CHAR_TITLE_PREFIX_RE = re.compile(
    r"^(?:[\[\【\(（]?(?:人物|角色|NPC|npc|重要角色|次要角色|配角|同伴|角色档案|人物设定)[\]\】\)）]?\s*[-—:：·\s]+)",
    re.IGNORECASE,
)

# 人物资料常见英文 YAML 子键中文化映射（展示更清晰，彻底告别裸 coretraits:）
_YAML_SUBKEY_LABELS: Dict[str, str] = {
    "coretraits": "核心特质",
    "core_traits": "核心特质",
    "traits": "特质",
    "surface": "表层表现",
    "inner": "内在性格",
    "quirks": "习惯癖好",
    "habits": "习惯",
    "likes": "喜好",
    "dislikes": "厌恶",
    "speech": "说话风格",
    "speech_style": "说话风格",
    "hair": "发色发型",
    "hair_color": "发色",
    "hairstyle": "发型",
    "eyes": "眼眸瞳色",
    "eye_color": "瞳色",
    "face": "面容",
    "skin": "肤色肌肤",
    "body": "身材体态",
    "build": "体型",
    "figure": "身材",
    "height": "身高",
    "weight": "体重",
    "bust": "胸围",
    "measurements": "三围",
    "clothing": "着装",
    "outfit": "服饰",
    "attire": "衣着",
    "accessories": "配饰",
    "features": "显著特征",
    "voice": "声线",
}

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


def clean_card_generator_noise(text: Any, *, preserve_newlines: bool = False) -> str:
    raw = str(text or "").strip()
    if not raw:
        return ""
    cleaned = _GENERATOR_NOISE_RE.sub("", raw)
    if preserve_newlines:
        lines = [re.sub(r"[ \t]{2,}", " ", ln).rstrip() for ln in cleaned.replace("\r\n", "\n").replace("\r", "\n").split("\n")]
        out_lines: List[str] = []
        blank_run = 0
        for ln in lines:
            if not ln.strip():
                blank_run += 1
                if blank_run <= 1 and out_lines:
                    out_lines.append("")
            else:
                blank_run = 0
                out_lines.append(ln)
        return "\n".join(out_lines).strip()
    cleaned = re.sub(r"\s{2,}", " ", cleaned).strip(" \t\r\n·|-—:：")
    return cleaned


def _normalize_candidate_person_name(raw_name: str) -> str:
    """清理人物词条标题中的分类前缀与括号别称（保留 V-嘉然 这类艺名前缀）。"""
    s = clean_card_generator_noise(raw_name)
    if not s:
        return ""
    s = _CHAR_TITLE_PREFIX_RE.sub("", s).strip()
    # 剥离尾随括号备注，如 "嘉然（然然）" -> "嘉然"，保留正文人名
    m_paren = re.match(r"^([^()（）\[\]【】]{2,20})\s*[（(\[【][^）)\]】]{1,24}[）)\]】]$", s)
    if m_paren:
        s = m_paren.group(1).strip()
    return s[:48]


def _canonical_person_key(name: str) -> str:
    """生成用于合并同一人物的归一化匹配键（如 V-嘉然 与 嘉然 可关联比对）。"""
    s = _normalize_candidate_person_name(name).lower()
    s = re.sub(r"^(?:v[-_·\s]+|npc[-_·\s]+)", "", s).strip()
    return re.sub(r"[\s·•\-_]+", "", s)


def _looks_incomplete_or_broken_text(val: str) -> bool:
    """判断旧存档中拉取出的字段是否明显残缺/坏值（如裸 YAML 键 'coretraits:' 或旧版 320 字硬截断半句）。"""
    s = str(val or "").strip()
    if not s:
        return True
    # 裸子键，例如 "coretraits:" / "hair:" / "traits："
    if re.fullmatch(r"[A-Za-z0-9_\u4e00-\u9fff\s]{1,24}[：:]", s):
        return True
    # 旧版单行正则只抓了第一条子键（如 "hair: 栗色柔软发丝..."）
    if re.match(r"^[A-Za-z_]{2,20}\s*:\s*\S", s) and "\n" not in s and len(s) < 90:
        return True
    # 旧版 bio 硬截断在 320 字（或 280~320 且不以句末标点结尾）
    if 260 <= len(s) <= 325 and s[-1] not in "。！？!?….”」』\"'）)]":
        return True
    return False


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


def _looks_like_non_person_concept_or_object(title: str, content: str) -> Tuple[bool, str]:
    """判定世界书词条或历史档案是否为非人物概念/道具/设施/机制，并返回建议的世界词条分类。"""
    t = str(title or "").strip()
    c = str(content or "").strip()
    title_obj_hit = bool(_NON_PERSON_OBJECT_OR_CONCEPT_TITLE_RE.search(t))
    obj_field_hits = len(_NON_PERSON_OBJECT_FIELD_RE.findall(c))
    prose_lead_hit = bool(_NON_PERSON_PROSE_LEAD_RE.search(c[:500]))
    char_field_hits = len(_STRONG_CHAR_FIELD_RE.findall(c))

    is_item_flavor = bool(
        re.search(
            r"(道具|物品|器具|装置|器械|设施|展台|刑架|拘束|束缚|锁扣|材质|形状构造|药剂|装备|武器|服饰|Item_Name)",
            f"{t}\n{c[:400]}",
            re.IGNORECASE,
        )
    )
    suggested_cat = "道具设定" if is_item_flavor else "世界概念"

    # 1. 正文出现明确道具/设施/机制结构化字段，且缺乏足够人物生物属性键 -> 绝对是非人物
    if obj_field_hits >= 1 and char_field_hits < 2:
        return True, suggested_cat
    # 2. 道具字段显著压过人物字段（例如道具说明里顺带写了适用身高/服装要求） -> 绝对是非人物
    if obj_field_hits >= 2 and obj_field_hits >= char_field_hits:
        return True, suggested_cat
    # 3. 标题明确命中非人物概念/道具/机制词，且正文不是完整人物档案 -> 拦截
    if title_obj_hit and char_field_hits < 3:
        return True, suggested_cat
    # 4. 正文首段显式以“是一件/是一种/该道具/金属框架/用于束缚”等物或概念定义开头，且缺乏人物结构键 -> 拦截
    if prose_lead_hit and char_field_hits < 2:
        return True, suggested_cat
    return False, ""


def _is_worldbook_entry_person(
    title: str,
    content: str,
    *,
    card_name: str = "",
    card_is_non_person: bool = False,
    ignored_lower: Optional[Set[str]] = None,
    location_lower: Optional[Set[str]] = None,
    faction_lower: Optional[Set[str]] = None,
) -> Tuple[bool, str]:
    """严格判定一条世界书词条是否真正描述具体人物（返回 (是否人物, 若非人物的推荐分类)）。"""
    is_non_person, suggested_cat = _looks_like_non_person_concept_or_object(title, content)
    if is_non_person:
        return False, suggested_cat

    has_explicit_prefix = bool(_CHAR_TITLE_PREFIX_RE.match(str(title or "").strip()))
    cand_name = _normalize_candidate_person_name(title)
    if not is_plausible_person_name(
        cand_name,
        card_name=card_name,
        card_is_non_person=card_is_non_person,
        ignored_lower=ignored_lower,
        location_lower=location_lower,
        faction_lower=faction_lower,
        allow_prefixed_title=True,
    ):
        return False, "世界词条"

    char_field_hits = len(_STRONG_CHAR_FIELD_RE.findall(content))
    if char_field_hits >= 2:
        return True, ""
    if has_explicit_prefix and char_field_hits >= 1:
        return True, ""

    # 兼容自然语言散文式人物设定：必须同时命中至少 3 个独立人物维度，绝不因顺嘴提及“角色/特征/穿着”误判
    dim_hits = sum(1 for pat in _PERSON_PROSE_DIMENSIONS if pat.search(content))
    if dim_hits >= 3 and len(content) >= 35:
        return True, ""
    return False, "世界概念"


def is_plausible_person_name(
    name: str,
    *,
    card_name: str = "",
    card_is_non_person: bool = False,
    ignored_lower: Optional[Set[str]] = None,
    location_lower: Optional[Set[str]] = None,
    faction_lower: Optional[Set[str]] = None,
    allow_prefixed_title: bool = False,
) -> bool:
    s = _normalize_candidate_person_name(name) if allow_prefixed_title else clean_card_generator_noise(name)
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
    if _NON_PERSON_OBJECT_OR_CONCEPT_TITLE_RE.search(s):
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
        for a_idx, attr in enumerate(raw_attrs[:64]):
            if not isinstance(attr, dict):
                continue
            aname = str(attr.get("name") or "").strip()[:48]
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
                    "unit": str(attr.get("unit") or "").strip()[:16],
                    "note": str(attr.get("note") or "").strip()[:240],
                    "locked": bool(attr.get("locked", False)),
                }
            )

    overview = {
        "age": str(raw_overview.get("age") or ch.get("age") or "").strip()[:48],
        "gender": str(raw_overview.get("gender") or ch.get("gender") or "").strip()[:32],
        "race": str(raw_overview.get("race") or ch.get("race") or "").strip()[:64],
        "occupation": str(raw_overview.get("occupation") or ch.get("occupation") or "").strip()[:160],
        "attributes": norm_attrs,
    }

    # 2. 技能
    norm_skills: List[Dict[str, Any]] = []
    raw_skills = ch.get("skills") if isinstance(ch.get("skills"), list) else []
    for s_idx, sk in enumerate(raw_skills[:64]):
        if isinstance(sk, str) and sk.strip():
            sk = {"name": sk.strip()}
        if not isinstance(sk, dict):
            continue
        sname = str(sk.get("name") or "").strip()[:80]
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
                "description": str(sk.get("description") or "").strip()[:1000],
                "locked": bool(sk.get("locked", False)),
            }
        )

    # 3. 效果
    norm_effects: List[Dict[str, Any]] = []
    raw_effects = ch.get("effects") if isinstance(ch.get("effects"), list) else []
    for e_idx, ef in enumerate(raw_effects[:64]):
        if isinstance(ef, str) and ef.strip():
            ef = {"name": ef.strip()}
        if not isinstance(ef, dict):
            continue
        ename = str(ef.get("name") or "").strip()[:80]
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
                "intensity": str(ef.get("intensity") or "").strip()[:48],
                "duration": str(ef.get("duration") or "持续").strip()[:64],
                "source": str(ef.get("source") or "").strip()[:80],
                "description": str(ef.get("description") or "").strip()[:1000],
                "locked": bool(ef.get("locked", False)),
            }
        )

    # 4. 身体
    raw_body = ch.get("body") if isinstance(ch.get("body"), dict) else {}
    norm_parts: List[Dict[str, Any]] = []
    for p_idx, pt in enumerate((raw_body.get("parts") or [])[:64]):
        if not isinstance(pt, dict):
            continue
        part_name = str(pt.get("part") or pt.get("name") or "").strip()[:48]
        if not part_name:
            continue
        norm_parts.append(
            {
                "id": str(pt.get("id") or f"bp_{p_idx}_{uuid.uuid4().hex[:5]}")[:48],
                "part": part_name,
                "state": str(pt.get("state") or "正常").strip()[:120],
                "description": str(pt.get("description") or "").strip()[:1000],
                "locked": bool(pt.get("locked", False)),
            }
        )
    body = {
        "summary": clean_card_generator_noise(raw_body.get("summary") or "", preserve_newlines=True)[:2000],
        "height": str(raw_body.get("height") or "").strip()[:64],
        "build": str(raw_body.get("build") or "").strip()[:300],
        "skin": str(raw_body.get("skin") or "").strip()[:300],
        "hair": str(raw_body.get("hair") or "").strip()[:300],
        "eyes": str(raw_body.get("eyes") or "").strip()[:300],
        "clothing": clean_card_generator_noise(raw_body.get("clothing") or "", preserve_newlines=True)[:1000],
        "condition": clean_card_generator_noise(raw_body.get("condition") or "", preserve_newlines=True)[:800],
        "sensitivity": clean_card_generator_noise(raw_body.get("sensitivity") or "", preserve_newlines=True)[:800],
        "parts": norm_parts,
    }

    # 5. 关系
    norm_relations: List[Dict[str, Any]] = []
    raw_rels = ch.get("relations") if isinstance(ch.get("relations"), list) else []
    for r_idx, rel in enumerate(raw_rels[:64]):
        if not isinstance(rel, dict):
            continue
        target_name = str(rel.get("targetName") or rel.get("target") or rel.get("name") or "").strip()[:64]
        if not target_name:
            continue
        norm_relations.append(
            {
                "id": str(rel.get("id") or f"rel_{r_idx}_{uuid.uuid4().hex[:5]}")[:48],
                "targetName": target_name,
                "relationType": str(rel.get("relationType") or rel.get("type") or "相识").strip()[:64],
                "affinity": _safe_int(rel.get("affinity"), 0, -100, 999),
                "attitude": str(rel.get("attitude") or "").strip()[:120],
                "summary": str(rel.get("summary") or rel.get("description") or "").strip()[:1000],
                "locked": bool(rel.get("locked", False)),
            }
        )

    # 6. 纹身
    norm_tattoos: List[Dict[str, Any]] = []
    raw_tattoos = ch.get("tattoos") if isinstance(ch.get("tattoos"), list) else []
    for t_idx, tat in enumerate(raw_tattoos[:64]):
        if not isinstance(tat, dict):
            continue
        tname = str(tat.get("name") or "").strip()[:80]
        if not tname:
            continue
        tkind = str(tat.get("kind") or "普通纹身").strip()[:24]
        norm_tattoos.append(
            {
                "id": str(tat.get("id") or f"tat_{t_idx}_{uuid.uuid4().hex[:5]}")[:48],
                "name": tname,
                "part": str(tat.get("part") or "未指定部位").strip()[:48],
                "kind": tkind or "普通纹身",
                "effect": str(tat.get("effect") or "").strip()[:400],
                "description": str(tat.get("description") or "").strip()[:1000],
                "locked": bool(tat.get("locked", False)),
            }
        )

    # 7. 改造
    norm_mods: List[Dict[str, Any]] = []
    raw_mods = ch.get("modifications") if isinstance(ch.get("modifications"), list) else []
    for m_idx, mod in enumerate(raw_mods[:64]):
        if not isinstance(mod, dict):
            continue
        mname = str(mod.get("name") or "").strip()[:80]
        if not mname:
            continue
        mkind = str(mod.get("kind") or "身体改造").strip()[:24]
        norm_mods.append(
            {
                "id": str(mod.get("id") or f"mod_{m_idx}_{uuid.uuid4().hex[:5]}")[:48],
                "name": mname,
                "part": str(mod.get("part") or "全身").strip()[:48],
                "kind": mkind or "身体改造",
                "state": str(mod.get("state") or "运行正常").strip()[:64],
                "effect": str(mod.get("effect") or "").strip()[:400],
                "description": str(mod.get("description") or "").strip()[:1000],
                "locked": bool(mod.get("locked", False)),
            }
        )

    clean_title = clean_card_generator_noise(ch.get("title") or "")[:80]
    clean_bio = clean_card_generator_noise(ch.get("bio") or "", preserve_newlines=True)[:8000]
    clean_pers = clean_card_generator_noise(ch.get("personality") or "", preserve_newlines=True)[:1500]
    clean_app = clean_card_generator_noise(ch.get("appearance") or "", preserve_newlines=True)[:2000]

    return {
        "id": cid,
        "name": cname,
        "role": role,
        "title": clean_title,
        "affinity": _safe_int(ch.get("affinity"), 0, -100, 999),
        "relation": str(ch.get("relation") or "").strip()[:80],
        "location": str(ch.get("location") or "").strip()[:120],
        "appearance": clean_app,
        "personality": clean_pers,
        "statusTags": [str(t).strip()[:32] for t in (ch.get("statusTags") or []) if str(t).strip()][:20],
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
    for idx, f in enumerate((w.get("factions") or [])[:100]):
        if not isinstance(f, dict):
            continue
        fname = str(f.get("name") or "").strip()[:80]
        if not fname:
            continue
        norm_factions.append(
            {
                "id": str(f.get("id") or f"fac_{idx}_{uuid.uuid4().hex[:5]}")[:48],
                "name": fname,
                "stance": str(f.get("stance") or "中立").strip()[:48],
                "territory": str(f.get("territory") or "").strip()[:120],
                "leader": str(f.get("leader") or "").strip()[:64],
                "desc": clean_card_generator_noise(f.get("desc") or f.get("description") or "", preserve_newlines=True)[:1500],
                "locked": bool(f.get("locked", False)),
            }
        )

    norm_locations: List[Dict[str, Any]] = []
    seen_loc: Set[str] = set()
    for idx, loc in enumerate((w.get("locations") or [])[:150]):
        if not isinstance(loc, dict):
            continue
        lname = str(loc.get("name") or "").strip()[:100]
        if not lname or lname.lower() in seen_loc:
            continue
        seen_loc.add(lname.lower())
        norm_locations.append(
            {
                "id": str(loc.get("id") or f"loc_{idx}_{uuid.uuid4().hex[:5]}")[:48],
                "name": lname,
                "region": str(loc.get("region") or "").strip()[:80],
                "kind": str(loc.get("kind") or "地点").strip()[:24],
                "description": clean_card_generator_noise(loc.get("description") or "", preserve_newlines=True)[:1500],
                "status": str(loc.get("status") or "已知").strip()[:48],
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
                "description": str(w.get("sceneDesc") or f"当前所在场景：{region}")[:600],
                "status": str(w.get("visibility") or "公开")[:24],
                "isCurrent": True,
                "locked": False,
            },
        )

    norm_lore: List[Dict[str, Any]] = []
    seen_lore: Set[str] = set()
    for idx, le in enumerate((w.get("loreEntries") or [])[:200]):
        if not isinstance(le, dict):
            continue
        ltitle = str(le.get("title") or "").strip()[:120]
        if not ltitle or ltitle.lower() in seen_lore:
            continue
        seen_lore.add(ltitle.lower())
        norm_lore.append(
            {
                "id": str(le.get("id") or f"lore_{idx}_{uuid.uuid4().hex[:5]}")[:48],
                "title": ltitle,
                "category": str(le.get("category") or "世界设定").strip()[:24],
                "summary": clean_card_generator_noise(le.get("summary") or le.get("content") or "", preserve_newlines=True)[:3000],
                "source": str(le.get("source") or "worldbook").strip()[:48],
                "locked": bool(le.get("locked", False)),
            }
        )

    norm_events: List[Dict[str, Any]] = []
    for idx, ev in enumerate((w.get("worldEvents") or [])[:150]):
        if not isinstance(ev, dict):
            continue
        etitle = str(ev.get("title") or "").strip()[:120]
        if not etitle:
            continue
        norm_events.append(
            {
                "id": str(ev.get("id") or f"evt_{idx}_{uuid.uuid4().hex[:5]}")[:48],
                "timeLabel": str(ev.get("timeLabel") or "").strip()[:48],
                "title": etitle,
                "impact": str(ev.get("impact") or "").strip()[:80],
                "summary": clean_card_generator_noise(ev.get("summary") or "", preserve_newlines=True)[:1500],
                "source": str(ev.get("source") or "memory").strip()[:48],
            }
        )

    raw_rules = w.get("coreRules")
    core_rules: List[str] = []
    if isinstance(raw_rules, list):
        core_rules = [str(x).strip()[:500] for x in raw_rules if str(x).strip()][:48]
    elif isinstance(raw_rules, str) and raw_rules.strip():
        core_rules = [x.strip()[:500] for x in raw_rules.splitlines() if x.strip()][:48]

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
        "weather": str(w.get("weather") or "微风晴朗，街巷安宁").strip()[:160],
        "sceneDesc": clean_card_generator_noise(w.get("sceneDesc") or f"当前位于 {region}。", preserve_newlines=True)[:1500],
        "presentCount": _safe_int(w.get("presentCount"), char_count, 0, 9999),
        "worldName": str(w.get("worldName") or "").strip()[:100],
        "era": str(w.get("era") or "").strip()[:80],
        "overview": clean_card_generator_noise(w.get("overview") or "", preserve_newlines=True)[:6000],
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
    """收集当前角色卡内置世界书（含 raw_card_json.character_book 兜底）与会话绑定的所有世界书包词条。"""
    all_entries: List[Dict[str, Any]] = []
    wb_count = 0
    seen_entry_sigs: Set[str] = set()

    def _append_entries(raw_list: Any, source_label: str) -> int:
        added = 0
        if isinstance(raw_list, dict):
            raw_list = list(raw_list.values()) if not isinstance(raw_list.get("entries"), list) else raw_list["entries"]
        if not isinstance(raw_list, list):
            return 0
        for e in raw_list:
            if not isinstance(e, dict):
                continue
            if e.get("enabled", True) is False or e.get("disable") is True:
                continue
            title_s = str(e.get("title") or e.get("comment") or "").strip()
            content_s = str(e.get("content") or "").strip()
            if not content_s:
                continue
            sig = f"{title_s.lower()}::{content_s[:160]}"
            if sig in seen_entry_sigs:
                continue
            seen_entry_sigs.add(sig)
            all_entries.append({**e, "_wbSource": source_label})
            added += 1
        return added

    if char is not None and getattr(char, "embedded_lorebook_json", ""):
        try:
            raw_emb = json.loads(char.embedded_lorebook_json or "[]")
            if _append_entries(raw_emb, "角色卡内置世界书") > 0:
                wb_count += 1
        except Exception:
            pass

    # 兜底：部分角色卡 raw_card_json 中自带 character_book 但 embedded_lorebook_json 未完全展开
    if char is not None and getattr(char, "raw_card_json", ""):
        try:
            raw_card = json.loads(char.raw_card_json or "{}")
            if isinstance(raw_card, dict):
                cbook = (
                    (raw_card.get("data") or {}).get("character_book")
                    if isinstance(raw_card.get("data"), dict)
                    else None
                ) or raw_card.get("character_book")
                if isinstance(cbook, dict):
                    if _append_entries(cbook.get("entries"), "角色卡内置世界书") > 0 and wb_count == 0:
                        wb_count += 1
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
                if _append_entries(pkg_entries, f"世界书·{pkg.title}") > 0:
                    wb_count += 1

    return all_entries, wb_count


# 常见单行混合 YAML/档案中的字段边界（用于在单行拼写如 "age: 22 gender: 女 height: 152" 中切出准确单值）
_INLINE_NEXT_KEY_RE = re.compile(
    r"\s+(?=(?:Chinese\s*name|English\s*name|Nickname|alias(?:es)?|age|gender|sex|height|weight|"
    r"race|species|identity|occupation|job|role|personality|coretraits|core_traits|traits|appearance|"
    r"background_story|background|story|hair|eyes|skin|body|build|figure|bust|measurements|clothing|"
    r"outfit|skills?|abilities|relations?(?:hips?)?|tattoos?|modifications?|items?|inventory|"
    r"姓名|名字|昵称|别称|年龄|性别|身高|体重|种族|职业|身份|性格|外貌|发色|瞳色|肤色|身材|三围|"
    r"服装|穿着|关系|好感|地点|位置|技能|效果|纹身|改造|背景)\s*[：:])",
    re.IGNORECASE,
)


def _compile_key_pattern(pat: str) -> str:
    """为英文键添加词边界，避免 'age' 误匹配 'stage'/'page'，中文键则直接精确匹配。"""
    if re.fullmatch(r"[A-Za-z0-9_\s]+", pat):
        escaped = re.escape(pat).replace(r"\ ", r"\s+")
        return rf"(?<![A-Za-z0-9_]){escaped}(?![A-Za-z0-9_])"
    return re.escape(pat)


def _format_yaml_block_lines(raw_lines: List[str], *, max_len: int, single_line: bool = False) -> str:
    """将收集到的 YAML 缩进块或列表项规整为自然易读文本（子键自动中文化，杜绝孤立 'coretraits:' 残渣）。"""
    out_items: List[str] = []
    idx = 0
    total = len(raw_lines)
    while idx < total:
        ln = raw_lines[idx]
        stripped = re.sub(r"[*_`]+", "", ln).strip()
        if not stripped:
            idx += 1
            continue
        # 检查是否为子键行（如 "coretraits:" 或 "hair: 栗色柔软发丝"）
        m_sub = re.match(r"^(?:[-*•]\s+)?([A-Za-z][A-Za-z0-9_\s]{0,24}|[\u4e00-\u9fff]{1,12})\s*[：:][ \t]*(.*)$", stripped)
        if m_sub:
            raw_k = m_sub.group(1).strip()
            val_part = m_sub.group(2).strip()
            label_k = _YAML_SUBKEY_LABELS.get(raw_k.lower().replace(" ", "_"), _YAML_SUBKEY_LABELS.get(raw_k.lower(), raw_k))
            if val_part:
                out_items.append(f"{label_k}：{val_part}")
                idx += 1
                continue
            # 无同行值：向下收拢它下面的列表/子项
            cur_indent = len(ln) - len(ln.lstrip(" \t"))
            sub_vals: List[str] = []
            j = idx + 1
            while j < total:
                nxt = raw_lines[j]
                nxt_s = re.sub(r"[*_`]+", "", nxt).strip()
                if not nxt_s:
                    j += 1
                    continue
                nxt_indent = len(nxt) - len(nxt.lstrip(" \t"))
                if nxt_indent <= cur_indent and not nxt_s.startswith(("-", "*", "•")):
                    break
                if nxt_indent <= cur_indent and re.match(r"^[A-Za-z\u4e00-\u9fff][^：:]{0,20}[：:]", nxt_s):
                    break
                item_clean = re.sub(r"^[-*•]\s+", "", nxt_s).strip()
                if item_clean and not item_clean.endswith((":", "：")):
                    sub_vals.append(item_clean)
                j += 1
            if sub_vals:
                joined_sub = "；".join(sub_vals) if single_line else ("\n  - " + "\n  - ".join(sub_vals) if len(sub_vals) > 1 else sub_vals[0])
                out_items.append(f"{label_k}：{joined_sub}")
            idx = j
            continue
        item_clean = re.sub(r"^[-*•]\s+", "", stripped).strip()
        if item_clean:
            out_items.append(item_clean if single_line else f"- {item_clean}")
        idx += 1

    if not out_items:
        return ""
    sep = "；" if single_line else "\n"
    res = sep.join(out_items).strip()
    return res[:max_len]


def _extract_yaml_block_items(text: str, patterns: Iterable[str]) -> List[str]:
    """提取指定键下的多行 YAML 列表或子项原文列表（供技能/身份/关系/物品/纹身/改造等列表型字段使用）。"""
    lines = str(text or "").replace("\r\n", "\n").replace("\r", "\n").split("\n")
    pat_list = [_compile_key_pattern(p) for p in patterns]
    for pat_re in pat_list:
        line_re = re.compile(
            rf"^([ \t]*)(?:[-*•#【\[]\s*)?(?:[*_`]*){pat_re}(?:[*_`]*)(?:[】\]])?[ \t]*[：:][ \t]*(.*)$",
            re.IGNORECASE,
        )
        for i, ln in enumerate(lines):
            m = line_re.match(ln)
            if not m:
                continue
            base_indent = len(m.group(1).expandtabs(2))
            inline_val = re.sub(r"[*_`]+", "", m.group(2)).strip()
            collected: List[str] = []
            if inline_val and not inline_val.endswith((":", "：")):
                # 处理单行多字段混合（如 "identity: - A - B background_story: ..."）
                trimmed_inline = _INLINE_NEXT_KEY_RE.split(inline_val, maxsplit=1)[0].strip()
                if trimmed_inline.startswith(("- ", "• ")):
                    for part in re.split(r"\s+[-•]\s+", trimmed_inline.lstrip("-• ").strip()):
                        if part.strip():
                            collected.append(part.strip())
                elif trimmed_inline:
                    collected.append(trimmed_inline)
            # 继续检查后续缩进块或无缩进的紧邻列表项
            j = i + 1
            blank_seen = 0
            while j < len(lines):
                nxt = lines[j]
                nxt_stripped = nxt.strip()
                if not nxt_stripped:
                    blank_seen += 1
                    if blank_seen > 1:
                        break
                    j += 1
                    continue
                blank_seen = 0
                nxt_indent = len(nxt.expandtabs(2)) - len(nxt.expandtabs(2).lstrip(" "))
                is_list_item = bool(re.match(r"^[-*•]\s+", nxt_stripped))
                if nxt_indent > base_indent or (not inline_val and nxt_indent == base_indent and is_list_item):
                    collected.append(nxt)
                    j += 1
                    continue
                break
            if collected:
                return collected
    return []


def _extract_kv_field(
    text: str,
    patterns: Iterable[str],
    max_len: int = 160,
    *,
    multiline: bool = False,
) -> str:
    """智能提取字段值：同时支持 YAML 多行缩进块、Markdown 节标题、单行多字段混合与中文冒号键值对，绝不误吞下一行空子键。"""
    if not text:
        return ""
    lines = str(text).replace("\r\n", "\n").replace("\r", "\n").split("\n")
    pat_res = [_compile_key_pattern(p) for p in patterns]

    # 1. 优先按行与 YAML 缩进块精准匹配
    for pat_re in pat_res:
        key_line_re = re.compile(
            rf"^([ \t]*)(?:[-*•#【\[]\s*)?(?:[*_`]*)(?:[^\n：:]{{0,6}}?{pat_re})(?:[*_`]*)(?:[】\]])?[ \t]*[：:][ \t]*(.*)$",
            re.IGNORECASE,
        )
        heading_re = re.compile(
            rf"^([ \t]*)(?:#{{1,4}}\s*|【){pat_re}(?:】)?[ \t]*$",
            re.IGNORECASE,
        )
        for i, ln in enumerate(lines):
            m = key_line_re.match(ln)
            is_heading = False
            if not m:
                m = heading_re.match(ln)
                is_heading = m is not None
            if not m:
                continue
            base_indent = len(m.group(1).expandtabs(2))
            inline_val = "" if is_heading else re.sub(r"[*_`]+", "", m.group(2)).strip()

            # 收集后续缩进子块（或标题下方段落）
            block_lines: List[str] = []
            j = i + 1
            blank_seen = 0
            while j < len(lines):
                nxt = lines[j]
                nxt_s = nxt.strip()
                if not nxt_s:
                    blank_seen += 1
                    if blank_seen > 1 or (not multiline and block_lines):
                        break
                    j += 1
                    continue
                blank_seen = 0
                nxt_indent = len(nxt.expandtabs(2)) - len(nxt.expandtabs(2).lstrip(" "))
                if is_heading:
                    if re.match(r"^(?:#{1,4}\s+|【[^】]{1,20}】)", nxt_s):
                        break
                    block_lines.append(nxt)
                    j += 1
                    if len(block_lines) >= 24:
                        break
                    continue
                is_list_item = bool(re.match(r"^[-*•]\s+", nxt_s))
                if nxt_indent > base_indent or (not inline_val and nxt_indent == base_indent and is_list_item):
                    block_lines.append(nxt)
                    j += 1
                    if len(block_lines) >= 48:
                        break
                    continue
                break

            if inline_val and not inline_val.endswith((":", "：")):
                # 若同行包含多个连续键（如 "age: 22 gender: 女 height: 152"），切出当前键的准确值
                clean_inline = _INLINE_NEXT_KEY_RE.split(inline_val, maxsplit=1)[0].strip()
                if block_lines and multiline:
                    sub_fmt = _format_yaml_block_lines(block_lines, max_len=max_len, single_line=False)
                    combined = f"{clean_inline}\n{sub_fmt}" if sub_fmt else clean_inline
                    return combined[:max_len]
                if clean_inline:
                    return clean_inline[:max_len]

            if block_lines:
                fmt = _format_yaml_block_lines(block_lines, max_len=max_len, single_line=(not multiline))
                if fmt:
                    return fmt[:max_len]

    # 2. 兜底：单行内联多键格式（如 "地点：花店 | 性别：女 | 好感：60" 或单行压平 YAML）
    for pat_re in pat_res:
        m = re.search(
            rf"(?:^|\n|[ \t|｜•·;；])(?:[*_`]*){pat_re}(?:[*_`]*)[ \t]*[：:][ \t]*([^\n]+)",
            text,
            re.IGNORECASE,
        )
        if m:
            raw_val = re.sub(r"[*_`]+", "", m.group(1)).strip()
            raw_val = _INLINE_NEXT_KEY_RE.split(raw_val, maxsplit=1)[0].strip()
            raw_val = re.split(r"\s*[|｜]\s*", raw_val, maxsplit=1)[0].strip()
            if raw_val and not raw_val.endswith((":", "：")):
                return raw_val[:max_len]
    return ""


def _enrich_character_from_text_blob(
    char_obj: Dict[str, Any],
    text: str,
    *,
    source: str,
    force_refresh: bool = False,
) -> None:
    """从世界书段落、YAML 人设、数据库表或剧情状态栏完整提取 7 大模块与背包（严守 locked 保护，且可自动修复旧截断残缺字段）。"""
    if not text or not text.strip():
        return
    is_locked = bool(char_obj.get("locked", False))
    ov = char_obj.setdefault("overview", {})
    body = char_obj.setdefault("body", {})

    def _should_set(cur_val: Any, new_val: str, *, live_field: bool = False) -> bool:
        nv = str(new_val or "").strip()
        if not nv:
            return False
        cv = str(cur_val or "").strip()
        if not cv:
            return True
        if is_locked:
            return False
        if live_field and source == "context_status":
            return True
        if _looks_incomplete_or_broken_text(cv) and len(nv) > len(cv):
            return True
        if force_refresh and len(nv) > len(cv) + 8:
            return True
        return False

    def _set_if_better(container: Dict[str, Any], key: str, new_val: str, *, live_field: bool = False) -> None:
        if _should_set(container.get(key), new_val, live_field=live_field):
            container[key] = new_val.strip()

    # 1. 基础概览（年龄/性别/种族/职业身份/称号别称）
    _set_if_better(ov, "age", _extract_kv_field(text, ("年龄", "外表年龄", "岁数", "age"), 48))
    _set_if_better(ov, "gender", _extract_kv_field(text, ("性别", "gender", "sex"), 32))
    _set_if_better(ov, "race", _extract_kv_field(text, ("种族", "血统", "race", "species"), 64))

    occ_val = _extract_kv_field(text, ("职业", "身份", "职务", "occupation", "identity", "job", "role"), 160, multiline=False)
    if occ_val:
        # 仅清理作为列表分隔符的 " - " / " • "（绝不破坏 A-SOUL / V-嘉然 等词内连字符）
        occ_clean = re.sub(r"(?:^|[；;]\s*|\s+)[-•]\s+", "；", occ_val).strip(" /；;")
        _set_if_better(ov, "occupation", occ_clean[:160])

    # 称号 / 别称补充
    title_val = _extract_kv_field(text, ("称号", "头衔", "别称", "昵称", "Nickname", "title", "alias"), 80)
    if not title_val and occ_val:
        first_occ = re.split(r"[/；;、\n]", occ_val.lstrip("-• "))[0].strip()
        if 2 <= len(first_occ) <= 24:
            title_val = first_occ
    _set_if_better(char_obj, "title", clean_card_generator_noise(title_val)[:80])

    # 2. 性格（完整提取多行 YAML 性格块，彻底告别 "性格: coretraits:"）
    pers_val = _extract_kv_field(
        text,
        ("性格", "性情", "气质", "personality", "coretraits", "core_traits", "traits", "性格特征"),
        1500,
        multiline=True,
    )
    _set_if_better(char_obj, "personality", clean_card_generator_noise(pers_val, preserve_newlines=True)[:1500])

    # 3. 外貌（完整提取整个外貌 YAML 块，而不是只抓第一行 hair）
    app_val = _extract_kv_field(
        text,
        ("外貌", "外观", "相貌", "容貌", "外貌特征", "appearance", "looks"),
        2000,
        multiline=True,
    )
    _set_if_better(char_obj, "appearance", clean_card_generator_noise(app_val, preserve_newlines=True)[:2000])

    if char_obj.get("role") != "protagonist":
        rel = _extract_kv_field(text, ("与主角关系", "关系", "立场", "relation"), 80)
        if rel and rel not in ("剧情人物",):
            _set_if_better(char_obj, "relation", rel)
    loc = _extract_kv_field(text, ("当前位置", "地点", "位置", "所在地", "常驻", "location"), 120)
    _set_if_better(char_obj, "location", loc, live_field=True)

    # 好感值解析
    aff_str = _extract_kv_field(text, ("好感值", "好感度", "好感", "亲密度", "affinity"), 40)
    if aff_str and char_obj.get("role") != "protagonist":
        m_num = re.search(r"(-?\d{1,3})", aff_str)
        if m_num:
            parsed_aff = _safe_int(m_num.group(1), 0, -100, 999)
            if char_obj.get("affinity", 0) == 0 or source == "context_status" or (force_refresh and not is_locked):
                char_obj["affinity"] = parsed_aff

    # 4. 身体档案（中英文 YAML 全键名支持）
    height_v = _extract_kv_field(text, ("身高", "height"), 64)
    if height_v and re.fullmatch(r"\d{2,3}(?:\.\d+)?", height_v):
        height_v = f"{height_v}cm"
    _set_if_better(body, "height", height_v)
    build_val = _extract_kv_field(
        text,
        ("身材", "体型", "体态", "三围", "build", "figure", "body_type", "measurements", "bust", "weight"),
        300,
    )
    if not build_val:
        inline_body = _extract_kv_field(text, ("body",), 160, multiline=False)
        if inline_body and "：" not in inline_body[:16]:
            build_val = inline_body
    _set_if_better(body, "build", build_val)
    _set_if_better(body, "hair", _extract_kv_field(text, ("发色", "发型", "头发", "hair", "hair_color", "hairstyle"), 300))
    _set_if_better(body, "eyes", _extract_kv_field(text, ("瞳色", "眼眸", "眼睛", "eyes", "eye_color"), 300))
    _set_if_better(body, "skin", _extract_kv_field(text, ("肤色", "皮肤", "肌肤", "skin", "complexion"), 300))
    _set_if_better(
        body,
        "clothing",
        _extract_kv_field(text, ("服装", "穿着", "着装", "衣装", "服饰", "今日着装", "clothing", "outfit", "attire"), 1000, multiline=True),
        live_field=True,
    )
    _set_if_better(
        body,
        "condition",
        _extract_kv_field(text, ("身体状态", "生理状态", "健康", "行为和姿势", "体况", "condition", "physical_state"), 800, multiline=True),
        live_field=True,
    )
    _set_if_better(
        body,
        "sensitivity",
        _extract_kv_field(text, ("敏感", "敏感带", "身体反应", "性器官反应", "敏感度", "sensitivity", "erogenous"), 800, multiline=True),
        live_field=True,
    )
    # 若有完整外貌块但 body.summary 仍空，同步填充身体综述
    body_block = _extract_kv_field(text, ("身体特征", "身体档案", "身体", "body"), 2000, multiline=True)
    _set_if_better(body, "summary", body_block or app_val)

    # 细分身体部位提取（如 胸部 / 腰部 / 双腿 / 私处 / 口腔 / 乳房 / 肌肤特征 等）
    parts_list = body.setdefault("parts", [])
    existing_parts = {str(p.get("part") or "").strip().lower() for p in parts_list if isinstance(p, dict)}
    for p_label, p_keys in (
        ("面容", ("面容", "脸庞", "五官", "face")),
        ("胸部", ("胸部", "乳房", "胸围", "breast", "breasts", "chest", "bust")),
        ("腰腹", ("腰部", "腰肢", "小腹", "腹部", "waist", "abdomen")),
        ("臀腿", ("臀部", "双腿", "腿部", "legs", "hips", "thighs")),
        ("私处", ("私处", "下体", "蜜穴", "后庭", "private_parts", "genitals")),
        ("声线", ("声线", "声音", "嗓音", "voice")),
    ):
        pval = _extract_kv_field(text, p_keys, 600)
        if pval and p_label.lower() not in existing_parts and len(parts_list) < 64:
            parts_list.append(
                {
                    "id": f"bp_{uuid.uuid4().hex[:6]}",
                    "part": p_label,
                    "state": "已记录",
                    "description": pval,
                    "locked": False,
                }
            )
            existing_parts.add(p_label.lower())

    # 5. 数值属性（如 性欲值: 20/100 / 理智: 80/100 / 体力: 90）
    attrs = ov.setdefault("attributes", [])
    existing_attr_names = {str(a.get("name") or "").strip() for a in attrs if isinstance(a, dict)}
    for m in re.finditer(
        r"(?:^|\n|[\s|｜•·])[^\n：:]{0,6}(体力|精力|理智|魔力|灵力|魅力|性欲值|性欲|羞耻度|羞耻|顺从度|顺从|信任度|信任|压力值|压力|疲劳度|饱腹度|堕落度|淫乱度|开发度|兴奋度|好感度)\s*[：:]\s*(\d{1,4})(?:\s*/\s*(\d{1,4}))?",
        text,
    ):
        aname = m.group(1).strip()
        if aname == "好感度":
            continue
        val = _safe_int(m.group(2), 0, 0, 9999)
        max_v = _safe_int(m.group(3), 100, 1, 9999) if m.group(3) else max(100, val)
        if aname in existing_attr_names:
            if source == "context_status" or force_refresh:
                for a in attrs:
                    if isinstance(a, dict) and a.get("name") == aname and not a.get("locked"):
                        a["value"] = val
                        a["maxValue"] = max(max_v, val)
        elif len(attrs) < 64:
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

    # 6. 技能提取（兼容 YAML 多行列表 + 中文顿号单行）
    raw_skill_items = _extract_yaml_block_items(
        text, ("技能", "专长", "擅长", "能力", "天赋", "特长", "skills", "abilities", "talents", "specialties")
    )
    if raw_skill_items:
        skills = char_obj.setdefault("skills", [])
        existing_sk = {str(s.get("name") or "").strip().lower() for s in skills if isinstance(s, dict)}
        expanded_sk: List[str] = []
        for item in raw_skill_items:
            clean_it = re.sub(r"^[-*•]\s+", "", re.sub(r"[*_`]+", "", item).strip()).strip()
            if not clean_it or clean_it.endswith((":", "：")):
                continue
            if len(raw_skill_items) == 1 and re.search(r"[、，,；;|/]", clean_it) and "：" not in clean_it and ":" not in clean_it:
                expanded_sk.extend(re.split(r"[、，,；;|/]+", clean_it))
            else:
                expanded_sk.append(clean_it)
        for token in expanded_sk:
            tok = token.strip()
            if not tok or tok in ("无", "暂无", "没有"):
                continue
            if "：" in tok or ":" in tok:
                parts_kv = re.split(r"[：:]", tok, maxsplit=1)
                sk_name = re.sub(r"[（(].*?[）)]", "", parts_kv[0]).strip()[:60]
                sk_desc = parts_kv[1].strip()[:800] or tok[:800]
            else:
                sk_name = re.sub(r"[（(].*?[）)]", "", tok).strip()[:60]
                sk_desc = tok[:800]
            if sk_name and len(sk_name) >= 2 and sk_name.lower() not in existing_sk and len(skills) < 64:
                skills.append(
                    {
                        "id": f"sk_{uuid.uuid4().hex[:6]}",
                        "name": sk_name,
                        "category": "特殊",
                        "level": "熟练",
                        "progress": 55,
                        "description": sk_desc,
                        "locked": False,
                    }
                )
                existing_sk.add(sk_name.lower())

    # 7. 效果提取（兼容 YAML 多行与单行）
    raw_eff_items = _extract_yaml_block_items(
        text, ("效果", "状态效果", "Buff", "Debuff", "异常状态", "祝福", "诅咒", "effects", "buffs", "debuffs")
    )
    if raw_eff_items:
        effs = char_obj.setdefault("effects", [])
        existing_ef = {str(e.get("name") or "").strip().lower() for e in effs if isinstance(e, dict)}
        expanded_ef: List[str] = []
        for item in raw_eff_items:
            clean_it = re.sub(r"^[-*•]\s+", "", re.sub(r"[*_`]+", "", item).strip()).strip()
            if not clean_it or clean_it.endswith((":", "：")):
                continue
            if len(raw_eff_items) == 1 and "：" not in clean_it and ":" not in clean_it:
                expanded_ef.extend(re.split(r"[、，,；;|]+", clean_it))
            else:
                expanded_ef.append(clean_it)
        for tok in expanded_ef:
            s_tok = tok.strip()
            if not s_tok or s_tok in ("无", "正常", "暂无"):
                continue
            if "：" in s_tok or ":" in s_tok:
                p_kv = re.split(r"[：:]", s_tok, maxsplit=1)
                en = p_kv[0].strip()[:60]
                ed = p_kv[1].strip()[:800] or s_tok[:800]
            else:
                en = s_tok[:60]
                ed = s_tok[:800]
            if en and len(en) >= 2 and en.lower() not in existing_ef and len(effs) < 64:
                effs.append(
                    {
                        "id": f"ef_{uuid.uuid4().hex[:6]}",
                        "name": en,
                        "kind": "状态",
                        "intensity": "",
                        "duration": "持续",
                        "source": source,
                        "description": ed,
                        "locked": False,
                    }
                )
                existing_ef.add(en.lower())

    # 8. 关系提取（支持 YAML 块 relationships: - 对象：描述）
    raw_rel_items = _extract_yaml_block_items(text, ("人际关系", "人物关系", "relationships", "relations"))
    if raw_rel_items:
        rels = char_obj.setdefault("relations", [])
        existing_rel = {str(r.get("targetName") or "").strip().lower() for r in rels if isinstance(r, dict)}
        for item in raw_rel_items:
            clean_it = re.sub(r"^[-*•]\s+", "", re.sub(r"[*_`]+", "", item).strip()).strip()
            if not clean_it or clean_it.endswith((":", "：")):
                continue
            if "：" in clean_it or ":" in clean_it:
                rk, rv = re.split(r"[：:]", clean_it, maxsplit=1)
                t_name = rk.strip()[:48]
                r_desc = rv.strip()[:800]
                if t_name and len(t_name) >= 2 and t_name.lower() not in existing_rel and t_name != char_obj.get("name") and len(rels) < 64:
                    rels.append(
                        {
                            "id": f"rel_{uuid.uuid4().hex[:6]}",
                            "targetName": t_name,
                            "relationType": "剧情关系",
                            "affinity": 0,
                            "attitude": "",
                            "summary": r_desc,
                            "locked": False,
                        }
                    )
                    existing_rel.add(t_name.lower())

    # 9. 纹身 / 改造提取
    raw_tat_items = _extract_yaml_block_items(text, ("纹身", "印记", "魔纹", "淫纹", "奴纹", "契约纹", "tattoos", "tattoo", "marks"))
    if raw_tat_items:
        tats = char_obj.setdefault("tattoos", [])
        existing_tat = {str(t.get("name") or "").strip().lower() for t in tats if isinstance(t, dict)}
        expanded_tat: List[str] = []
        for item in raw_tat_items:
            clean_it = re.sub(r"^[-*•]\s+", "", re.sub(r"[*_`]+", "", item).strip()).strip()
            if not clean_it or clean_it.endswith((":", "：")) or clean_it in ("无", "暂无", "没有"):
                continue
            if len(raw_tat_items) == 1 and "：" not in clean_it and ":" not in clean_it:
                expanded_tat.extend(re.split(r"[、，,；;|]+", clean_it))
            else:
                expanded_tat.append(clean_it)
        for tok in expanded_tat:
            s_tok = tok.strip()
            if not s_tok or s_tok in ("无", "暂无", "没有"):
                continue
            if "：" in s_tok or ":" in s_tok:
                pk, pv = re.split(r"[：:]", s_tok, maxsplit=1)
                tn = pk.strip()[:60]
                td = pv.strip()[:800] or s_tok[:800]
            else:
                tn = s_tok[:60]
                td = s_tok[:800]
            if tn and len(tn) >= 2 and tn.lower() not in existing_tat and len(tats) < 64:
                tats.append(
                    {
                        "id": f"tat_{uuid.uuid4().hex[:6]}",
                        "name": tn,
                        "part": "躯体",
                        "kind": "魔法纹身" if any(k in tn for k in ("魔", "契约", "印", "诅咒")) else "普通纹身",
                        "effect": "",
                        "description": td,
                        "locked": False,
                    }
                )
                existing_tat.add(tn.lower())

    raw_mod_items = _extract_yaml_block_items(text, ("改造", "义体", "植入", "身体改造", "强化", "modifications", "implants"))
    if raw_mod_items:
        mods = char_obj.setdefault("modifications", [])
        existing_mod = {str(m.get("name") or "").strip().lower() for m in mods if isinstance(m, dict)}
        expanded_mod: List[str] = []
        for item in raw_mod_items:
            clean_it = re.sub(r"^[-*•]\s+", "", re.sub(r"[*_`]+", "", item).strip()).strip()
            if not clean_it or clean_it.endswith((":", "：")) or clean_it in ("无", "暂无", "没有"):
                continue
            if len(raw_mod_items) == 1 and "：" not in clean_it and ":" not in clean_it:
                expanded_mod.extend(re.split(r"[、，,；;|]+", clean_it))
            else:
                expanded_mod.append(clean_it)
        for tok in expanded_mod:
            s_tok = tok.strip()
            if not s_tok or s_tok in ("无", "暂无", "没有"):
                continue
            if "：" in s_tok or ":" in s_tok:
                pk, pv = re.split(r"[：:]", s_tok, maxsplit=1)
                mn = pk.strip()[:60]
                md = pv.strip()[:800] or s_tok[:800]
            else:
                mn = s_tok[:60]
                md = s_tok[:800]
            if mn and len(mn) >= 2 and mn.lower() not in existing_mod and len(mods) < 64:
                mods.append(
                    {
                        "id": f"mod_{uuid.uuid4().hex[:6]}",
                        "name": mn,
                        "part": "全身",
                        "kind": "机械改造" if any(k in mn for k in ("机械", "义体", "芯片", "赛博")) else "身体改造",
                        "state": "运行正常",
                        "effect": "",
                        "description": md,
                        "locked": False,
                    }
                )
                existing_mod.add(mn.lower())

    # 10. 随身物品 / 装备提取
    raw_bag_items = _extract_yaml_block_items(text, ("随身物品", "物品", "道具", "装备", "持有物", "items", "inventory", "equipment", "belongings"))
    if raw_bag_items:
        items_list = char_obj.setdefault("items", [])
        existing_itm = {str(it.get("name") or "").strip().lower() for it in items_list if isinstance(it, dict)}
        expanded_itm: List[str] = []
        for item in raw_bag_items:
            clean_it = re.sub(r"^[-*•]\s+", "", re.sub(r"[*_`]+", "", item).strip()).strip()
            if not clean_it or clean_it.endswith((":", "：")) or clean_it in ("无", "暂无", "没有"):
                continue
            if len(raw_bag_items) == 1 and "：" not in clean_it and ":" not in clean_it:
                expanded_itm.extend(re.split(r"[、，,；;|]+", clean_it))
            else:
                expanded_itm.append(clean_it)
        for tok in expanded_itm:
            s_tok = tok.strip()
            if not s_tok or s_tok in ("无", "暂无", "没有"):
                continue
            if "：" in s_tok or ":" in s_tok:
                ik, iv = re.split(r"[：:]", s_tok, maxsplit=1)
                inm = ik.strip()[:60]
                idesc = iv.strip()[:800] or s_tok[:800]
            else:
                inm = s_tok[:60]
                idesc = s_tok[:800]
            if inm and len(inm) >= 2 and inm.lower() not in existing_itm and len(items_list) < 200:
                items_list.append(
                    {
                        "id": f"itm_{uuid.uuid4().hex[:8]}",
                        "name": inm,
                        "category": "道具",
                        "itemType": "特殊道具",
                        "quality": "普通",
                        "quantity": 1,
                        "unit": "件",
                        "value": 0,
                        "state": "完美",
                        "durability": 100,
                        "maxDurability": 100,
                        "slot": "",
                        "description": idesc,
                        "effects": [],
                        "origin": f"来自{source}",
                        "locked": False,
                        "equipped": False,
                    }
                )
                existing_itm.add(inm.lower())

    # 11. 完整人物档案（保留清晰段落换行，上限 8000 字，绝不再于 320 字腰斩！）
    clean_full = clean_card_generator_noise(text, preserve_newlines=True)[:8000]
    if clean_full:
        cur_bio = str(char_obj.get("bio") or "").strip()
        if (
            not cur_bio
            or (not is_locked and _looks_incomplete_or_broken_text(cur_bio) and len(clean_full) > len(cur_bio))
            or (not is_locked and force_refresh and len(clean_full) > len(cur_bio) + 20)
            or (not is_locked and source == "worldbook" and len(clean_full) > len(cur_bio) + 40)
        ):
            char_obj["bio"] = clean_full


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

    # 2. 清理历史遗留的非人物卡名角色（如 VTB拍卖会）及被旧逻辑误认的世界书概念/道具（如 拘束展台），严格保留用户锁定项
    cleaned_chars: List[Dict[str, Any]] = []
    removed_card_title_count = 0
    removed_non_person_count = 0
    removed_non_person_names_lower: Set[str] = set()
    demoted_to_lore: List[Tuple[str, str, str]] = []
    # 若玩家已明确指定某个角色为 role="protagonist"（例如手动将配角提为主角、原 char_protagonist 降为配角），
    # 严格以显式 role="protagonist" 为准（优先锁定项），绝不再因为旧 id=="char_protagonist" 强行翻盘！
    explicit_protag_idx: Optional[int] = None
    for i, c in enumerate(chars):
        if c.get("role") == "protagonist" and c.get("locked"):
            explicit_protag_idx = i
            break
    if explicit_protag_idx is None:
        for i, c in enumerate(chars):
            if c.get("role") == "protagonist":
                explicit_protag_idx = i
                break
    if explicit_protag_idx is None:
        for i, c in enumerate(chars):
            if c.get("id") == "char_protagonist":
                explicit_protag_idx = i
                break

    for i, c in enumerate(chars):
        cname = str(c.get("name") or "").strip()
        is_protag = explicit_protag_idx is not None and i == explicit_protag_idx
        if is_protag:
            c["role"] = "protagonist"
            is_generic_slot = bool(re.fullmatch(r"(?:角色|人物|NPC|char(?:acter)?)\s*\d+", cname, re.IGNORECASE))
            if (is_placeholder_user_name(cname) or is_generic_slot) and not c.get("locked") and protagonist_name and not is_placeholder_user_name(protagonist_name):
                c["name"] = protagonist_name
            c["title"] = clean_card_generator_noise(c.get("title") or "") or "主角"
            c["bio"] = clean_card_generator_noise(c.get("bio") or "", preserve_newlines=True)
            cleaned_chars.insert(0, c)
            continue
        elif c.get("role") == "protagonist":
            # 防止老存档中残留多个 protagonist 互相冲突
            c["role"] = "major"

        if not c.get("locked"):
            if card_non_person and (
                (card_name and cname.lower() == card_name.lower())
                or "提取器" in str(c.get("title") or "")
                or "提取器" in str(c.get("bio") or "")
                or (c.get("id") == "char_companion" and looks_like_non_person_card_title(cname, ""))
            ):
                removed_card_title_count += 1
                removed_non_person_names_lower.add(cname.lower())
                continue

            # 清理历史误拉进人物列表的非人物道具/概念/设施/规则条目（仅针对自动识别来源，保护玩家手动新建角色）
            c_source = str(c.get("source") or "").strip().lower()
            c_tags = c.get("statusTags") or []
            is_auto_recognized = c_source in ("worldbook", "database", "context", "mvu") or (
                isinstance(c_tags, list) and "剧情已识别" in c_tags
            )
            c_bio_raw = str(c.get("bio") or "")
            if is_auto_recognized:
                is_non_p, demote_cat = _looks_like_non_person_concept_or_object(cname, c_bio_raw)
                # 如果既不是合法人物名（或命中概念/道具特征），又没有已确认的人物生物属性（年龄/性别）
                ov_ex = c.get("overview") if isinstance(c.get("overview"), dict) else {}
                has_bio_identity = bool(str(ov_ex.get("age") or "").strip() and str(ov_ex.get("gender") or "").strip())
                if is_non_p or (
                    not has_bio_identity
                    and not is_plausible_person_name(
                        cname,
                        card_name=card_name,
                        card_is_non_person=card_non_person,
                        ignored_lower=ignored_lower,
                        allow_prefixed_title=True,
                    )
                ):
                    removed_non_person_count += 1
                    removed_non_person_names_lower.add(cname.lower())
                    if cname and c_bio_raw.strip():
                        demoted_to_lore.append((cname, demote_cat or "世界概念", c_bio_raw.strip()))
                    continue

        c["title"] = clean_card_generator_noise(c.get("title") or "")
        c["bio"] = clean_card_generator_noise(c.get("bio") or "", preserve_newlines=True)
        cleaned_chars.append(c)
    chars = cleaned_chars
    if removed_non_person_names_lower and chars:
        # 同步清理主角与其他角色关系中指向已被清扫非人物的残余关系项
        for ch_keep in chars:
            rels_keep = ch_keep.get("relations")
            if isinstance(rels_keep, list):
                ch_keep["relations"] = [
                    r
                    for r in rels_keep
                    if isinstance(r, dict)
                    and (
                        r.get("locked")
                        or str(r.get("targetName") or "").strip().lower() not in removed_non_person_names_lower
                    )
                ]

    # 人物别名索引（用于在世界书 V-嘉然 与数据库表 嘉然 之间无缝合并，避免拆分成两个残缺人物）
    char_alias_to_obj: Dict[str, Dict[str, Any]] = {}
    for existing in chars:
        ekey = _canonical_person_key(str(existing.get("name") or ""))
        if ekey:
            char_alias_to_obj[ekey] = existing

    def _register_char_aliases(c_obj: Dict[str, Any], *aliases: str) -> None:
        for al in aliases:
            ak = _canonical_person_key(al)
            if ak and len(ak) >= 2:
                char_alias_to_obj.setdefault(ak, c_obj)

    # 字符查找与合并工具
    def _find_or_add_char(
        name: str,
        *,
        role: str = "major",
        relation: str = "",
        title: str = "",
        location: str = "",
        source: str = "database",
        aliases: Optional[Iterable[str]] = None,
    ) -> Optional[Dict[str, Any]]:
        clean_n = _normalize_candidate_person_name(name)[:48]
        if not clean_n:
            return None
        ckey = _canonical_person_key(clean_n)
        matched: Optional[Dict[str, Any]] = None
        for existing in chars:
            ex_name = str(existing.get("name") or "").strip()
            if ex_name.lower() == clean_n.lower():
                matched = existing
                break
        if matched is None and ckey and ckey in char_alias_to_obj:
            matched = char_alias_to_obj[ckey]
        if matched is None and aliases:
            for al in aliases:
                ak = _canonical_person_key(al)
                if ak and ak in char_alias_to_obj:
                    matched = char_alias_to_obj[ak]
                    break
        if matched is not None:
            if relation and (not matched.get("relation") or matched.get("relation") in ("剧情人物", "剧情登场人物")):
                matched["relation"] = relation[:80]
            if title and not matched.get("title"):
                matched["title"] = clean_card_generator_noise(title)[:80]
            if location and not matched.get("location"):
                matched["location"] = location[:120]
            _register_char_aliases(matched, clean_n, *(aliases or ()))
            return matched
        if len(chars) >= 120:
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
        _register_char_aliases(new_char, clean_n, *(aliases or ()))
        return new_char

    # 3. 加载所有数据库数据源：世界书、记忆库条目、压缩记忆块、ACU表、MVU、story_state、近期聊天记录
    wb_entries, wb_count = _collect_all_worldbook_entries(db, char, sess)
    mem_entries: List[ChatMemoryEntry] = []
    archived_blocks: List[ArchivedMemoryBlock] = []
    recent_msgs: List[ChatMessageEntity] = []
    if sess is not None:
        mem_entries = list(
            db.scalars(
                select(ChatMemoryEntry)
                .where(ChatMemoryEntry.chat_id == sess.id)
                .order_by(ChatMemoryEntry.entry_index.asc())
                .limit(500)
            ).all()
        )
        archived_blocks = list(
            db.scalars(
                select(ArchivedMemoryBlock)
                .where(ArchivedMemoryBlock.chat_id == sess.id)
                .order_by(ArchivedMemoryBlock.block_index.asc())
                .limit(120)
            ).all()
        )
        recent_msgs = list(
            db.scalars(
                select(ChatMessageEntity)
                .where(ChatMessageEntity.chat_id == sess.id)
                .order_by(ChatMessageEntity.seq.desc())
                .limit(80)
            ).all()
        )
        recent_msgs.reverse()

    # 解析世界结构准备填充
    world = normalize_world_record(
        out.get("world"),
        default_region=(char.initial_location if char is not None else "") or "起点城镇",
        char_count=len(chars),
    )
    loc_by_lower: Dict[str, Dict[str, Any]] = {str(x.get("name") or "").strip().lower(): x for x in world["locations"]}
    fac_by_lower: Dict[str, Dict[str, Any]] = {str(x.get("name") or "").strip().lower(): x for x in world["factions"]}
    lore_by_lower: Dict[str, Dict[str, Any]] = {str(x.get("title") or "").strip().lower(): x for x in world["loreEntries"]}
    event_by_lower: Dict[str, Dict[str, Any]] = {str(x.get("title") or "").strip().lower(): x for x in world["worldEvents"]}
    loc_names_lower = set(loc_by_lower.keys())
    fac_names_lower = set(fac_by_lower.keys())

    def _add_location(name: str, *, region: str = "", kind: str = "地点", desc: str = "", status: str = "已知", is_current: bool = False) -> None:
        clean = clean_card_generator_noise(name)[:100]
        if not clean or len(clean) < 2:
            return
        k_low = clean.lower()
        clean_desc = clean_card_generator_noise(desc, preserve_newlines=True)[:1500]
        if k_low in loc_by_lower:
            ex = loc_by_lower[k_low]
            if not ex.get("locked"):
                if clean_desc and (not ex.get("description") or (force_refresh and len(clean_desc) > len(str(ex.get("description") or "")) + 10)):
                    ex["description"] = clean_desc
                if region and not ex.get("region"):
                    ex["region"] = region[:80]
                if is_current:
                    ex["isCurrent"] = True
            return
        if len(world["locations"]) >= 150:
            return
        item = {
            "id": f"loc_{uuid.uuid4().hex[:6]}",
            "name": clean,
            "region": region[:80],
            "kind": kind[:24],
            "description": clean_desc,
            "status": status[:48],
            "isCurrent": is_current or (clean == world["region"]),
            "locked": False,
        }
        world["locations"].append(item)
        loc_by_lower[k_low] = item
        loc_names_lower.add(k_low)

    def _add_faction(name: str, *, stance: str = "中立", territory: str = "", leader: str = "", desc: str = "") -> None:
        clean = clean_card_generator_noise(name)[:80]
        if not clean or len(clean) < 2:
            return
        k_low = clean.lower()
        clean_desc = clean_card_generator_noise(desc, preserve_newlines=True)[:1500]
        if k_low in fac_by_lower:
            ex = fac_by_lower[k_low]
            if not ex.get("locked") and clean_desc and (not ex.get("desc") or (force_refresh and len(clean_desc) > len(str(ex.get("desc") or "")) + 10)):
                ex["desc"] = clean_desc
            return
        if len(world["factions"]) >= 100:
            return
        item = {
            "id": f"fac_{uuid.uuid4().hex[:6]}",
            "name": clean,
            "stance": stance[:48] or "中立",
            "territory": territory[:120],
            "leader": leader[:64],
            "desc": clean_desc,
            "locked": False,
        }
        world["factions"].append(item)
        fac_by_lower[k_low] = item
        fac_names_lower.add(k_low)

    def _add_lore(title: str, *, category: str = "世界设定", summary: str = "", source: str = "worldbook") -> None:
        clean = clean_card_generator_noise(title)[:120]
        if not clean:
            return
        k_low = clean.lower()
        clean_sum = clean_card_generator_noise(summary, preserve_newlines=True)[:3000]
        if k_low in lore_by_lower:
            ex = lore_by_lower[k_low]
            if not ex.get("locked") and clean_sum and (not ex.get("summary") or (force_refresh and len(clean_sum) > len(str(ex.get("summary") or "")) + 10)):
                ex["summary"] = clean_sum
            return
        if len(world["loreEntries"]) >= 200:
            return
        item = {
            "id": f"lore_{uuid.uuid4().hex[:6]}",
            "title": clean,
            "category": category[:24],
            "summary": clean_sum,
            "source": source[:48],
            "locked": False,
        }
        world["loreEntries"].append(item)
        lore_by_lower[k_low] = item

    def _add_world_event(time_label: str, title: str, *, impact: str = "", summary: str = "", source: str = "memory") -> None:
        clean = clean_card_generator_noise(title)[:120]
        if not clean:
            return
        k_low = clean.lower()
        clean_sum = clean_card_generator_noise(summary, preserve_newlines=True)[:1500]
        if k_low in event_by_lower:
            ex = event_by_lower[k_low]
            if clean_sum and (not ex.get("summary") or (force_refresh and len(clean_sum) > len(str(ex.get("summary") or "")) + 10)):
                ex["summary"] = clean_sum
            return
        if len(world["worldEvents"]) >= 150:
            return
        item = {
            "id": f"evt_{uuid.uuid4().hex[:6]}",
            "timeLabel": str(time_label or "").strip()[:48],
            "title": clean,
            "impact": str(impact or "").strip()[:80],
            "summary": clean_sum,
            "source": source[:48],
        }
        world["worldEvents"].append(item)
        event_by_lower[k_low] = item

    # 3A. 扫描所有世界书词条 -> 精准分流「道具/概念」「世界规则/全貌」「势力」「地点」「真实人物档案」「世界词条」
    if not world["worldName"] and card_name:
        world["worldName"] = clean_card_generator_noise(card_name)[:100] if card_non_person else f"{card_name}的世界"

    # 先把第 2 步从人物列表降级归位的历史误判词条无损收入世界词条
    for d_title, d_cat, d_summary in demoted_to_lore:
        _add_lore(d_title, category=d_cat, summary=d_summary[:3000], source="worldbook")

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

        # 先拦截显式道具/器具/设施/机制/概念词条（如 拘束展台、豁免权设定、药剂说明），绝不误认作人物
        is_obj_or_concept, non_person_cat = _looks_like_non_person_concept_or_object(etitle, econtent)
        if is_obj_or_concept and not _WORLD_RULE_HINT_RE.search(etitle) and not _FACTION_HINT_RE.search(etitle) and not _LOCATION_HINT_RE.search(etitle):
            _add_lore(etitle, category=non_person_cat or "世界概念", summary=econtent[:3000], source=esource)
            recognized_world_entries += 1
            continue

        # 检测是否为强结构化人物词条（如含 Chinese name / age / gender / personality / appearance / background_story 等 >= 2 项且非概念道具）
        strong_char_hits = len(_STRONG_CHAR_FIELD_RE.findall(econtent))
        cand_person_name = _normalize_candidate_person_name(etitle)
        is_strong_person_entry = (
            not is_obj_or_concept
            and strong_char_hits >= 2
            and not _WORLD_RULE_HINT_RE.search(etitle)
            and is_plausible_person_name(
                cand_person_name,
                card_name=card_name,
                card_is_non_person=card_non_person,
                ignored_lower=ignored_lower,
                location_lower=loc_names_lower,
                faction_lower=fac_names_lower,
                allow_prefixed_title=True,
            )
        )
        if is_strong_person_entry:
            cn_name_hint = _extract_kv_field(econtent, ("Chinese name", "中文名", "真名", "姓名"), 48)
            aliases_hint = [x for x in (cn_name_hint, etitle) if x]
            c_obj = _find_or_add_char(
                cand_person_name,
                role="major",
                source="worldbook",
                aliases=aliases_hint,
            )
            if c_obj is not None:
                _enrich_character_from_text_blob(c_obj, econtent, source="worldbook", force_refresh=force_refresh)
            continue

        # 优先识别世界观/核心规则（避免“地下拍卖会核心规则”“学院校规”等规则词条被地点/势力关键词抢先截走）
        if _WORLD_RULE_HINT_RE.search(etitle) or (
            bool(entry.get("constant")) and not _FACTION_HINT_RE.search(etitle) and not _LOCATION_HINT_RE.search(etitle)
        ):
            _add_lore(etitle, category="世界规则", summary=econtent[:3000], source=esource)
            recognized_world_entries += 1
            clean_ec = clean_card_generator_noise(econtent, preserve_newlines=True)
            if (not world["overview"] or (force_refresh and len(clean_ec) > len(world["overview"]) + 20)) and any(
                k in etitle for k in ("世界观", "背景", "简介", "总览", "世界")
            ):
                world["overview"] = clean_ec[:6000]
            if any(k in etitle for k in ("规则", "法则", "体系", "货币", "禁忌", "协议", "条例")):
                compact_rule = re.sub(r"\s+", " ", econtent).strip()[:360]
                rule_line = f"{etitle}：{compact_rule}"
                if rule_line not in world["coreRules"] and len(world["coreRules"]) < 48:
                    world["coreRules"].append(rule_line)
            continue
        if _FACTION_HINT_RE.search(etitle):
            _add_faction(etitle, desc=econtent[:1500])
            _add_lore(etitle, category="势力组织", summary=econtent[:3000], source=esource)
            recognized_world_entries += 1
            continue
        if _LOCATION_HINT_RE.search(etitle):
            _add_location(etitle, kind="世界地点", desc=econtent[:1500])
            _add_lore(etitle, category="地理地点", summary=econtent[:3000], source=esource)
            recognized_world_entries += 1
            continue

        # 严格判定是否为单独的人物词条（必须满足硬人物证据门槛，不再因正文中顺嘴提及“角色/特征/穿着”误判概念为人物）
        is_person_wb, fallback_lore_cat = _is_worldbook_entry_person(
            etitle,
            econtent,
            card_name=card_name,
            card_is_non_person=card_non_person,
            ignored_lower=ignored_lower,
            location_lower=loc_names_lower,
            faction_lower=fac_names_lower,
        )
        if is_person_wb:
            cn_name_hint = _extract_kv_field(econtent, ("Chinese name", "中文名", "真名", "姓名"), 48)
            c_obj = _find_or_add_char(
                cand_person_name or etitle,
                role="major",
                source="worldbook",
                aliases=[x for x in (cn_name_hint, etitle) if x],
            )
            if c_obj is not None:
                _enrich_character_from_text_blob(c_obj, econtent, source="worldbook", force_refresh=force_refresh)
        else:
            # 概念、道具、设定等统一归入世界词条总览，绝不污染人物列表且完整保留设定
            _add_lore(etitle, category=fallback_lore_cat or "世界词条", summary=econtent[:3000], source=esource)
            recognized_world_entries += 1

    # 如果角色卡本身描述包含丰富世界观，补充到 world.overview
    if char is not None and not world["overview"] and char.system_persona:
        persona_txt = clean_card_generator_noise(char.system_persona, preserve_newlines=True)
        if persona_txt:
            world["overview"] = persona_txt[:4000]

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

    def _match_col_val(rd: Dict[str, str], keywords: Tuple[str, ...]) -> str:
        for k, v in rd.items():
            kl = k.lower()
            if any(w in k or w in kl for w in keywords):
                return v
        return ""

    for tname, cols, rows in all_tables:
        tlow = tname.lower()
        is_char_tbl = any(k in tname for k in ("人物", "角色", "NPC", "登场", "伙伴", "关系", "好感", "档案")) or any(
            k in tlow for k in ("char", "npc", "person", "relation")
        )
        is_skill_tbl = any(k in tname for k in ("技能", "能力", "天赋")) or "skill" in tlow
        is_effect_tbl = any(k in tname for k in ("效果", "状态", "Buff", "诅咒", "祝福")) or any(k in tlow for k in ("effect", "status", "buff"))
        is_body_tbl = any(k in tname for k in ("身体", "部位", "外貌", "着装", "服装", "生理", "敏感", "女性")) or any(
            k in tlow for k in ("body", "aphrodite", "anatomy", "part")
        )
        is_tat_tbl = any(k in tname for k in ("纹身", "印记")) or "tattoo" in tlow
        is_mod_tbl = any(k in tname for k in ("改造", "义体", "植入")) or "mod" in tlow
        is_item_tbl = any(k in tname for k in ("物品", "道具", "背包", "装备", "持有", "资产", "线索")) or any(
            k in tlow for k in ("item", "inventory", "bag", "equip")
        )
        is_loc_tbl = any(k in tname for k in ("地点", "地图", "区域", "场景", "世界")) or any(k in tlow for k in ("loc", "map", "world", "scene"))
        is_fac_tbl = any(k in tname for k in ("势力", "组织", "阵营", "公会")) or any(k in tlow for k in ("faction", "guild", "org"))
        is_evt_tbl = any(k in tname for k in ("事件", "大事", "时间线", "纪要", "任务", "伏笔", "约定")) or any(
            k in tlow for k in ("event", "timeline", "quest", "story")
        )

        for row in rows[:500]:
            rd = _row_to_dict(cols, row)
            if not rd:
                continue
            joined_kv = "\n".join(f"{k}：{v}" for k, v in rd.items())

            if is_loc_tbl and not is_char_tbl and not is_item_tbl:
                loc_name = _match_col_val(rd, ("地点", "名称", "区域", "地名", "场所", "location", "name"))
                if loc_name:
                    _add_location(
                        loc_name,
                        region=_match_col_val(rd, ("所属", "大区", "region")),
                        desc=joined_kv[:1500],
                    )
                continue

            if is_fac_tbl and not is_char_tbl:
                fac_name = _match_col_val(rd, ("势力", "组织", "名称", "阵营", "faction", "name"))
                if fac_name:
                    _add_faction(
                        fac_name,
                        stance=_match_col_val(rd, ("立场", "态度", "关系", "stance")) or "中立",
                        desc=joined_kv[:1500],
                    )
                continue

            if is_evt_tbl and not is_char_tbl and not is_item_tbl:
                ev_title = _match_col_val(rd, ("事件", "标题", "名称", "概要", "伏笔", "约定", "title", "name"))
                if ev_title:
                    _add_world_event(
                        _match_col_val(rd, ("时间", "日期", "第", "time", "date")),
                        ev_title,
                        summary=joined_kv[:1500],
                        source=f"表格·{tname}",
                    )
                continue

            # 物品/背包/装备表 -> 同步到对应人物（默认归入主角）的背包 items
            if is_item_tbl and not is_char_tbl:
                item_name = _match_col_val(rd, ("物品", "道具", "装备", "名称", "线索", "item", "name"))
                if not item_name:
                    continue
                owner_name = _match_col_val(rd, ("归属", "持有者", "所有者", "角色", "人物", "owner", "holder"))
                target_char: Optional[Dict[str, Any]] = None
                if owner_name:
                    if owner_name.strip().lower() == protagonist_name.lower() or owner_name.strip() in ("主角", "玩家"):
                        target_char = chars[0] if chars else None
                    else:
                        target_char = _find_or_add_char(owner_name, role="major", source="database")
                if target_char is None and chars:
                    target_char = chars[0]
                if target_char is not None:
                    t_items = target_char.setdefault("items", [])
                    ex_names = {str(it.get("name") or "").strip().lower() for it in t_items if isinstance(it, dict)}
                    clean_in = clean_card_generator_noise(item_name)[:80]
                    if clean_in and clean_in.lower() not in ex_names and len(t_items) < 200:
                        qty_str = _match_col_val(rd, ("数量", "个数", "qty", "count", "quantity"))
                        qty_v = _safe_int(re.sub(r"[^\d]", "", qty_str) or "1", 1, 1, 9999)
                        qual_v = _match_col_val(rd, ("品质", "稀有度", "等级", "quality"))
                        if qual_v not in ARCADIA_QUALITIES_SET:
                            qual_v = "普通"
                        t_items.append(
                            {
                                "id": f"itm_{uuid.uuid4().hex[:8]}",
                                "name": clean_in,
                                "category": _match_col_val(rd, ("分类", "类别", "category"))[:24] or "道具",
                                "itemType": _match_col_val(rd, ("类型", "type"))[:24] or "数据库物品",
                                "quality": qual_v,
                                "quantity": qty_v,
                                "unit": "件",
                                "value": _safe_int(re.sub(r"[^\d]", "", _match_col_val(rd, ("价值", "价格", "value")) or "0"), 0, 0, 999999999),
                                "state": _match_col_val(rd, ("状态", "state"))[:24] or "完美",
                                "durability": 100,
                                "maxDurability": 100,
                                "slot": _match_col_val(rd, ("部位", "槽位", "slot"))[:24],
                                "description": joined_kv[:1200],
                                "effects": [],
                                "origin": f"数据库表·{tname}"[:200],
                                "locked": False,
                                "equipped": False,
                            }
                        )
                continue

            if is_char_tbl or is_skill_tbl or is_effect_tbl or is_body_tbl or is_tat_tbl or is_mod_tbl:
                person_name = _match_col_val(
                    rd,
                    ("姓名", "角色名", "人物", "角色", "名字", "名称", "对象", "归属", "char_name", "character", "name"),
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
                    allow_prefixed_title=True,
                ):
                    rel_val = _match_col_val(rd, ("关系", "立场", "身份", "relation"))
                    loc_val = _match_col_val(rd, ("地点", "位置", "所在", "location"))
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
                    _enrich_character_from_text_blob(c_obj, joined_kv, source="database", force_refresh=force_refresh)
                    # 身体/部位专项表定向写入 body.parts（如 Aphrodite 女性身体状态表）
                    if is_body_tbl:
                        part_name = _match_col_val(rd, ("部位", "器官", "项目", "part", "organ"))
                        part_state = _match_col_val(rd, ("状态", "阶段", "开发度", "程度", "state", "status"))
                        if part_name and part_name != c_obj["name"]:
                            b_parts = c_obj.setdefault("body", {}).setdefault("parts", [])
                            hit_pt = next(
                                (p for p in b_parts if isinstance(p, dict) and str(p.get("part") or "").strip().lower() == part_name.lower()),
                                None,
                            )
                            if hit_pt is not None:
                                if not hit_pt.get("locked"):
                                    if part_state:
                                        hit_pt["state"] = part_state[:120]
                                    if len(joined_kv) > len(str(hit_pt.get("description") or "")):
                                        hit_pt["description"] = joined_kv[:1000]
                            elif len(b_parts) < 64:
                                b_parts.append(
                                    {
                                        "id": f"bp_{uuid.uuid4().hex[:6]}",
                                        "part": part_name[:48],
                                        "state": (part_state or "已记录")[:120],
                                        "description": joined_kv[:1000],
                                        "locked": False,
                                    }
                                )
                    # 关系表定向写入 relations
                    rel_target = _match_col_val(rd, ("关系对象", "目标", "关联人物", "target"))
                    rel_type = _match_col_val(rd, ("关系类型", "关系", "态度", "relation_type"))
                    if rel_target and rel_target != c_obj["name"]:
                        rels = c_obj.setdefault("relations", [])
                        if not any(r.get("targetName") == rel_target for r in rels) and len(rels) < 64:
                            rels.append(
                                {
                                    "id": f"rel_{uuid.uuid4().hex[:6]}",
                                    "targetName": rel_target[:64],
                                    "relationType": (rel_type or "相识")[:64],
                                    "affinity": _safe_int(c_obj.get("affinity"), 0, -100, 999),
                                    "attitude": "",
                                    "summary": joined_kv[:1000],
                                    "locked": False,
                                }
                            )

    # 3C. 记忆库身份档案里的 npcAliases
    for alias in npc_aliases[:64]:
        if is_plausible_person_name(
            alias,
            card_name=card_name,
            card_is_non_person=card_non_person,
            ignored_lower=ignored_lower,
            location_lower=loc_names_lower,
            faction_lower=fac_names_lower,
            allow_prefixed_title=True,
        ):
            _find_or_add_char(alias, role="major", relation="剧情人物", source="database")

    # 3D. 记忆库剧情纪要（ChatMemoryEntry）+ 远古压缩记忆块（ArchivedMemoryBlock）
    for me in mem_entries:
        me_kind = str(getattr(me, "entry_kind", "story") or "story").strip()
        me_summary = str(getattr(me, "summary", "") or "").strip()
        if me_kind == "writing_directive":
            if me.title and me_summary:
                _add_lore(me.title, category="世界指令", summary=me_summary[:3000], source="memory")
            continue
        imp_val = getattr(me, "importance", 3)
        _add_world_event(
            f"第{me.source_start_seq}~{me.source_end_seq}楼" if me.source_end_seq else "",
            me.title or f"剧情纪要 #{me.entry_index}",
            impact=f"重要度 {imp_val}" if imp_val else "",
            summary=me_summary[:1500],
            source="memory",
        )
        try:
            ents = json.loads(me.entities_json or "[]")
        except Exception:
            ents = []
        if isinstance(ents, list):
            for ent in ents[:24]:
                ent_name = str(ent or "").strip()
                if is_plausible_person_name(
                    ent_name,
                    card_name=card_name,
                    card_is_non_person=card_non_person,
                    ignored_lower=ignored_lower,
                    location_lower=loc_names_lower,
                    faction_lower=fac_names_lower,
                    allow_prefixed_title=True,
                ):
                    c_obj = _find_or_add_char(ent_name, role="minor", relation="剧情登场人物", source="database")
                    if c_obj is not None and not c_obj.get("bio") and me_summary:
                        c_obj["bio"] = f"曾在「{me.title}」中登场：{me_summary[:800]}"

    for blk in archived_blocks:
        blk_sum = str(getattr(blk, "summary", "") or "").strip()
        if blk_sum:
            _add_world_event(
                f"归档纪元 #{blk.block_index}",
                f"长期归档记忆块 #{blk.block_index}",
                impact="长期归档",
                summary=blk_sum[:1500],
                source="archived_memory",
            )

    # 宏观摘要与写作指令同步到世界词条
    macro_summary = str(memory_db.get("macroSummary") or "").strip()
    if macro_summary:
        _add_world_event("宏观脉络", "剧情宏观总览", summary=macro_summary[:1500], source="memory")
        if not world["overview"] or (force_refresh and len(macro_summary) > len(world["overview"]) + 20):
            world["overview"] = macro_summary[:6000]

    for wd in (memory_db.get("writingDirectives") or [])[:32]:
        if isinstance(wd, dict) and wd.get("enabled", True):
            wtitle = str(wd.get("title") or wd.get("name") or "").strip()
            wbody = str(wd.get("content") or "").strip()
            if wtitle and wbody:
                _add_lore(wtitle, category="世界指令", summary=wbody[:3000], source="memory")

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
                        _add_location(loc, kind="场景节点", desc=json.dumps(v, ensure_ascii=False)[:1000])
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
                    allow_prefixed_title=True,
                ):
                    c_obj = _find_or_add_char(ks, role="major", source="mvu")
                    if c_obj is not None:
                        flat_lines = []
                        for sub_k, sub_v in v.items():
                            if isinstance(sub_v, (str, int, float)):
                                flat_lines.append(f"{sub_k}：{sub_v}")
                            elif isinstance(sub_v, (list, dict)):
                                flat_lines.append(f"{sub_k}：{json.dumps(sub_v, ensure_ascii=False)}")
                        _enrich_character_from_text_blob(c_obj, "\n".join(flat_lines), source="mvu", force_refresh=force_refresh)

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
                world["weather"] = str(sst["weather"])[:160]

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
            end_pos = matches[m_idx + 1].start() if m_idx + 1 < len(matches) else min(len(txt), start_pos + 3200)
            block_txt = txt[start_pos:end_pos]
            if is_plausible_person_name(
                pname,
                card_name=card_name,
                card_is_non_person=card_non_person,
                ignored_lower=ignored_lower,
                location_lower=loc_names_lower,
                faction_lower=fac_names_lower,
                allow_prefixed_title=True,
            ):
                c_obj = _find_or_add_char(pname, role="favorite", relation="剧情人物", source="context")
                if c_obj is not None:
                    _enrich_character_from_text_blob(c_obj, block_txt, source="context_status", force_refresh=force_refresh)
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
            if nname and nname.lower() not in p_rel_targets and len(p_rels) < 64:
                p_rels.append(
                    {
                        "id": f"rel_{uuid.uuid4().hex[:6]}",
                        "targetName": nname,
                        "relationType": str(npc.get("relation") or "同行角色")[:64],
                        "affinity": _safe_int(npc.get("affinity"), 0, -100, 999),
                        "attitude": str(npc.get("title") or "")[:80],
                        "summary": str(npc.get("bio") or "")[:600],
                        "locked": False,
                    }
                )
                p_rel_targets.add(nname.lower())

    # 更新世界识别覆盖率统计（直观回答玩家“是否识别整个世界”）
    total_mem_count = len(mem_entries) + len(archived_blocks)
    world["presentCount"] = len(chars)
    world["coverage"] = {
        "worldbookCount": wb_count,
        "worldbookEntriesTotal": len(wb_entries),
        "recognizedWorldEntries": max(recognized_world_entries, len(world["loreEntries"])),
        "memoryEntriesTotal": total_mem_count,
        "acuTablesCount": acu_tables_count + len(raw_custom_tables if isinstance(raw_custom_tables, list) else []),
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
        "removedNonPersonCharacters": removed_non_person_count,
        "worldbookCount": wb_count,
        "worldbookEntriesTotal": len(wb_entries),
        "locationsTotal": len(world["locations"]),
        "factionsTotal": len(world["factions"]),
        "loreEntriesTotal": len(world["loreEntries"]),
        "worldEventsTotal": len(world["worldEvents"]),
        "memoryEntriesTotal": total_mem_count,
        "acuTablesCount": world["coverage"]["acuTablesCount"],
    }
    return out, stats
