"""墨屿酒馆 · 原生结构化记忆库与五种召回模式核心引擎（P0 + P1）。

完整融合结构化分表记忆与五种召回路线，且完全原生运行于关系型数据库与 Prompt 编译器内：
- 零世界书污染、零楼层隐藏正则、100% 尊重 KV-Cache 静态前缀保护；
- 五种召回模式（按会话独立存储，支持星标设为新对话默认）：
  1. hybrid（混合算法召回 · 默认推荐）：零额外 API 费用与耗时，基于「召回标签 + 实体匹配 + BM25/IDF
     + 概念关联 + 事件共现图谱扩散 + 重要度/时效权重 + 阈值过滤(0.18) + MMR 多样性去重(0.78)」
     毫秒级筛选最相关 Top-20 纪要，并在注入正文时自动剥离「召回标签」防止污染。
  2. classic（经典表格模式 · 大小总结）：旧纪要归并进大总结 + 最近 15 条可见纪要整包注入静态前缀区。
  3. vector（向量表格模式）：支持外部 Embedding + Rerank 服务（兼本地 ONNX 回退），语义召回 Top-30。
  4. llm_logic（LLM 逻辑召回）：正文前轻量模型阅读纪要编码目录，按因果链/伏笔/人物关系精选 Top-20。
  5. crossfire（交火模式）：超长篇两段式——保底最近 50 条 + 向量/混合粗筛与重排收敛至 200 条目录 → LLM 精选 Top-20。
- 多维自定义记忆表（内置登场人物与关系、重要物品与线索、未解伏笔与约定，支持用户增删表/列与单行锁定）；
- 正文提纯（剔除思维链/状态栏，支持自定义标签提取与排除）；
- 完整记忆快照（Checkpoint）导入/导出，支持跨会话无损数据搬家。
"""

from __future__ import annotations

from collections import Counter
import copy
import json
import math
import re
from typing import Any, Dict, Iterable, List, Optional, Sequence, Set, Tuple

RECALL_MODES = ("hybrid", "classic", "vector", "llm_logic", "crossfire")

ENTRY_KIND_STORY = "story"
ENTRY_KIND_WRITING_DIRECTIVE = "writing_directive"
VALID_ENTRY_KINDS = (ENTRY_KIND_STORY, ENTRY_KIND_WRITING_DIRECTIVE)

RECALL_MODE_META: Dict[str, Dict[str, str]] = {
    "hybrid": {
        "name": "混合算法召回",
        "badge": "推荐 · 0 额外费",
        "desc": "填表时同步写入隐藏「召回标签」，发正文前本地 5 路算法 + 事件图谱扩散 + MMR 去重毫秒精选 Top-20，无需向量服务也不多花召回 API 费。",
    },
    "classic": {
        "name": "经典表格模式",
        "badge": "稳定 · 省心",
        "desc": "较早剧情压缩进大总结，最近 15 条纪要常驻注入静态区，100% 命中 KV-Cache，适合轻度或中短篇剧情。",
    },
    "vector": {
        "name": "向量表格模式",
        "badge": "语义高速",
        "desc": "使用 Embedding + Rerank（或本地语义模型）按语义相似度召回 Top-30 纪要，纪要数 < 30 时全量保留。",
    },
    "llm_logic": {
        "name": "LLM 逻辑召回",
        "badge": "因果精推",
        "desc": "正文前由轻量辅助模型通读纪要编码目录，结合因果链、人物关系与伏笔缺口精选 Top-20 纪要。",
    },
    "crossfire": {
        "name": "交火模式",
        "badge": "千楼高精",
        "desc": "保底最近 50 条 + 向量/混合粗筛与重排收敛至 200 条目录，再交由 LLM 逻辑精选 Top-20，专为超长复杂多线剧情打造。",
    },
}

_THINK_RE = re.compile(
    r"<(think|thinking|thought|reasoning|analysis|reflection|cot|scratchpad|思考|推理|思维链)\b[^>]*>[\s\S]*?</\1\s*>",
    re.IGNORECASE,
)
_UNCLOSED_THINK_RE = re.compile(
    r"<(?:think|thinking|thought|reasoning|analysis|reflection|cot|scratchpad|思考|推理|思维链)\b[^>]*>[\s\S]*$",
    re.IGNORECASE,
)
_NOISE_TAG_RE = re.compile(
    r"<(status|status_bar|statusbar|story_state|mvu_update|UpdateVariable|img_prompt|moyu_choices|details)\b[^>]*>[\s\S]*?</\1\s*>",
    re.IGNORECASE,
)
_HTML_TAG_RE = re.compile(r"</?[a-zA-Z][^>]*>")
_TERM_RE = re.compile(r"[a-z0-9_]{2,}|[\u3400-\u9fff]+", re.IGNORECASE)
_SENTENCE_SPLIT_RE = re.compile(r"[^。！？!?\n]+(?:[。！？!?]+[”」』）\)\]]*)?")
_FACT_HINT_RE = re.compile(
    r"约定|答应|承诺|秘密|身份|线索|钥匙|获得|失去|交给|前往|抵达|离开|发现|揭露|决裂|告白|背叛|任务|目标|伏笔|受伤|死亡|契约"
)
_JSON_FENCE_RE = re.compile(r"```(?:json)?\s*([\s\S]*?)```", re.IGNORECASE)

# ─────────────────────── 卡片名防误认 & 场外作者对话三态分类正则 ───────────────────────

# 明显属于场景/剧本/世界观/系统/活动而非具体人物姓名的卡片标题特征
_NON_PERSON_CARD_KEYWORD_RE = re.compile(
    r"拍卖会|酒馆|学院|学园|世界|物语|系统|模拟器|副本|剧本|大厅|都市|事务所|公司|王国|帝国|大陆|"
    r"档案|合集|群像|城市|小镇|庄园|城堡|基地|研究所|组织|公会|协会|剧场|乐园|游乐园|生存|末世|"
    r"冒险|计划|行动|事件|年代|纪元|日常|生活|攻略|养成|企划|直播间|后台|沙盒|VTB|RPG|TRPG|AVG|SLG|Beta|v\d",
    re.IGNORECASE,
)

# 明显属于占位符或乱码账号名（不应作为剧情人物实体）
_PLACEHOLDER_USER_RE = re.compile(
    r"^(?:user|player|admin|test|guest|master|anon|anonymous|旅人|玩家|用户|测试|游客|主角|我|你|"
    r"\d{3,}|([a-z0-9])\1{2,})$",
    re.IGNORECASE,
)

# ─────────────────────── 语义分析身份锚定（玩家 / NPC / 作者 / 忽略词） ───────────────────────

def default_identity_profiles() -> Dict[str, List[str]]:
    """会话级语义分析身份修正字典（支持玩家手动锚定角色身份，辅助本地语义分析与 LLM/SQL 填表）。"""
    return {
        "playerAliases": [],        # 玩家扮演的故事角色名/别称，如 ["小糖", "糖糖"]
        "npcAliases": [],           # 故事中重要 NPC 名/称呼，如 ["奶绿", "阿鬼", "猫猫店主"]
        "authorAliases": [],        # 场外作者/导演/预设名，如 ["泉此方", "小此"]
        "authorAddressUserAs": [],  # 作者在场外对现实玩家的称呼，如 ["Master", "主人"]
        "ignoredEntities": [],      # 严禁当成人物/实体的剧本卡名、测试账号名或噪音词
    }


def _clean_alias_list(raw: Any, limit: int = 32) -> List[str]:
    if isinstance(raw, str):
        parts = re.split(r"[,，、;；\n|｜/]+", raw)
    elif isinstance(raw, (list, tuple, set)):
        parts = []
        for item in raw:
            parts.extend(re.split(r"[,，、;；\n|｜/]+", str(item or "")))
    else:
        return []
    out: List[str] = []
    seen: Set[str] = set()
    for p in parts:
        s = str(p or "").strip().strip("「」『』《》【】\"'“”()（）")[:32]
        if s and s.lower() not in seen:
            seen.add(s.lower())
            out.append(s)
        if len(out) >= limit:
            break
    return out


def normalize_identity_profiles(raw: Any) -> Dict[str, List[str]]:
    """规范化身份锚定配置（兼容 JSON 字典或单段快捷文本）。"""
    base = default_identity_profiles()
    if isinstance(raw, str) and raw.strip():
        try:
            parsed = json.loads(raw)
            if isinstance(parsed, dict):
                raw = parsed
            else:
                return parse_identity_profile_text(raw)
        except Exception:
            return parse_identity_profile_text(raw)
    if not isinstance(raw, dict):
        return base
    # 若仅传入快捷文本字段 quickText，则解析合并
    if isinstance(raw.get("quickText"), str) and raw["quickText"].strip():
        parsed_q = parse_identity_profile_text(raw["quickText"])
        for k in base:
            base[k] = _clean_alias_list([*parsed_q[k], *_clean_alias_list(raw.get(k))])
        return base
    for key in base:
        base[key] = _clean_alias_list(raw.get(key))
    return base


def parse_identity_profile_text(text: str) -> Dict[str, List[str]]:
    """解析自然文本格式的身份锚定规则，例如：
    玩家：小糖，糖糖
    NPC：奶绿，阿鬼，猫猫店主
    作者：泉此方，小此
    作者称呼：Master，主人
    忽略：VTB拍卖会，sssss
    """
    base = default_identity_profiles()
    raw_text = str(text or "").strip()
    if not raw_text:
        return base
    # 支持单行混写（如 "玩家：小糖，糖糖  npc：奶绿，阿鬼  作者：小此"）与多行写法
    token_re = re.compile(
        r"(玩家角色|玩家|主角|自己|player|NPC|人物|配角|角色|作者称呼(?:我)?|称呼我|对我的称呼|称呼|author_address|"
        r"作者|导演|编剧|预设|author|忽略(?:词|实体)?|排除|屏蔽|非人物|ignore)\s*[:：]\s*",
        re.IGNORECASE,
    )
    matches = list(token_re.finditer(raw_text))
    if not matches:
        return base
    for idx, m in enumerate(matches):
        label = m.group(1).strip().lower()
        val_start = m.end()
        val_end = matches[idx + 1].start() if idx + 1 < len(matches) else len(raw_text)
        val_chunk = raw_text[val_start:val_end].strip().strip("，,；;。.")
        vals = _clean_alias_list(val_chunk)
        if not vals:
            continue
        if any(k in label for k in ("作者称呼", "称呼我", "对我的称呼", "author_address")) or label == "称呼":
            key = "authorAddressUserAs"
        elif any(k in label for k in ("作者", "导演", "编剧", "预设", "author")):
            key = "authorAliases"
        elif any(k in label for k in ("忽略", "排除", "屏蔽", "非人物", "ignore")):
            key = "ignoredEntities"
        elif any(k in label for k in ("玩家", "主角", "自己", "player")):
            key = "playerAliases"
        else:
            key = "npcAliases"
        base[key] = _clean_alias_list([*base[key], *vals])
    return base


def format_identity_profiles_for_prompt(
    identity_profiles: Optional[Dict[str, Any]],
    *,
    char_name: str = "",
) -> str:
    """将玩家手动锚定的角色身份字典渲染成高权重提示块（供填表 LLM 与 ACU SQL LLM 使用）。"""
    prof = normalize_identity_profiles(identity_profiles)
    lines: List[str] = []
    if prof["playerAliases"]:
        lines.append(f"- 玩家在故事中扮演的角色名/别称：{', '.join(prof['playerAliases'])}（属于故事内真实人物）")
    if prof["npcAliases"]:
        lines.append(f"- 故事内重要 NPC 人物：{', '.join(prof['npcAliases'])}（属于故事内真实人物）")
    if prof["authorAliases"]:
        lines.append(
            f"- 场外作者/导演/预设人格名：{', '.join(prof['authorAliases'])}"
            "（绝非故事角色！与其沟通、勘误、脑暴属于场外元叙事，严禁写入剧情纪要与人物/事件表；仅长期写作规定可标为 writing_directive）"
        )
    if prof["authorAddressUserAs"]:
        lines.append(
            f"- 作者场外称呼现实玩家的称谓：{', '.join(prof['authorAddressUserAs'])}"
            "（出现此称谓且讨论上轮/下轮/修改/方案/副本时，必定为场外元叙事，必须剥离！）"
        )
    ignored = list(prof["ignoredEntities"])
    if char_name and looks_like_non_person_card_title(char_name) and char_name not in ignored:
        ignored.insert(0, char_name)
    if ignored:
        lines.append(
            f"- 严禁识别为人物或实体的噪音词/剧本卡名：{', '.join(ignored)}"
            "（绝对禁止填入人物表、entities、recallTags 或用作发言人前缀）"
        )
    if not lines:
        return ""
    return "【玩家手动锚定的身份字典（最高优先级，严格遵守）】\n" + "\n".join(lines)


# 显式场外与作者/导演/预设人格对话（跳出角色框架）信号
_OOC_EXPLICIT_USER_RE = re.compile(
    r"(?:\bOOC\b|【\s*OOC|［\s*OOC|\[\s*OOC|\(\([\s\S]{2,}\)\)|（（[\s\S]{2,}））|"
    r"跳出(?:角色|user|扮演|剧情|框架)|"
    r"直接(?:和|跟|同|找|与)[\u4e00-\u9fffA-Za-z0-9]{1,8}(?:对话|聊(?:两句|一下|一聊|聊|天)?|沟通|讨论|商量|说(?:两句|一下|一说|几句)?)|"
    r"(?:和|跟|与)(?:作者|导演|编剧|助手|预设|系统|AI|小此|泉此方)(?:对话|聊(?:两句|一下|一聊|聊|天)?|讨论|沟通|商量|约定(?:一下)?|说(?:两句|一下|一说|几句)?)|"
    r"(?:先别写正文|不要写正文|暂停剧情|先不推进剧情|先聊聊剧情|场外(?:沟通|讨论|聊))|"
    r"与(?:作者|导演|编剧|小此|泉此方).{0,8}(?:在场外)?(?:讨论|脑暴|沟通|商量)了.{0,14}(?:副本|方案|方向|点子|剧情))",
    re.IGNORECASE,
)

# 句子级元叙事/作者勘误/导演旁白强信号（用于从混合正文中精准剥离元叙事句段）
_META_NARRATIVE_SENT_RE = re.compile(
    r"(?:(?:上轮|上一轮|上回合|前文|前面|刚才那轮)(?:正文|剧情|回复|输出)?里?.{0,16}(?:不小心|忘了|没注意|用错|写错|用了|替换|换掉|改掉|删掉|吃书|冲突)|"
    r"(?:立刻|马上|直接|顺便)?(?:换掉|替换掉|改掉|删掉|修正|勘误)[\s\"'“”‘’「」『』《》【】*]*[\u4e00-\u9fffA-Za-z0-9]{1,8}[\"'“”‘’*]*\s*[:：]|"
    r"(?:咱|咱们|我)?(?:下一轮|下轮|下回合|接下来)(?:就|会)?(?:直接|正式)?(?:把|从|将).{0,40}(?:替换掉|换掉|改掉|往下推|推进|开写|续写|展开|切入)|"
    r"(?:正式|直接)把(?:副本|剧情|主线|故事|这段)往下推|"
    r"如果\s*(?:Master|主人|老板|大大|你|您)\s*(?:觉得|看|认为)\s*(?:OK|ok|行|可以|没问题|不错)|"
    r"(?:收到啦|好的|明白啦|没问题|遵命|OK啦)\s*[!！~～，,\s]*(?:Master|主人|老板|大大|老师)|"
    r"(?:^|\s)(?:PS|P\.S\.|作者的话|作者注|导演注|编剧注|勘误说明|修改说明|吃书说明|场外说明)\s*[:：]|"
    r"(?:^|\s)(?:【\s*OOC|\[OOC|\(\(OOC|（（OOC)|"
    r"(?:-\s*)?(?:\*\*)?(?:剧情线|主线|支线|硬核动机|核心动机|为什么非去不可|核心卖点|预期爽点|新副本方向|备选副本|备选方案|剧情方向如下|暗线推进向|核心冲突|展开思路|基本身份)(?:\*\*)?\s*[:：])",
    re.IGNORECASE,
)

# 企划书编号脑暴头（如 "1. **【异世界/超现实交界...】**" 或 "方向一：" / "方案2："）
_PITCH_NUMBERED_HEADER_RE = re.compile(
    r"(?:^|\s)(?:[1-9]\s*[\.、\)）]\s*(?:\*\*)?\s*[【\[]|"
    r"(?:方案|方向|思路|切入点|选项|路线|副本)\s*[一二三四五六七八九十1-9]\s*[:：])"
)

# 未发生的脑暴/假设性提案特征（与正常已发生单次剧情本质区分，涵盖无加粗自然语言脑暴）
_HYPOTHETICAL_PITCH_RE = re.compile(
    r"(?:或者|或).{1,28}(?:认识的某个|某个小有名气|某位重要|当诱饵|作为诱饵|作为切入点|把落单的)|"
    r"(?:利用|不如|干脆).{2,30}(?:或者|或).{2,30}(?:当诱饵|引出来|设局|反钓鱼|摸过去|捞回来)|"
    r"故意在.{2,24}(?:露面|出现|钓鱼).{0,18}(?:引出来|钓出来)|"
    r"(?:或者|不如|也可以|还可以|要不)(?:咱们|我们|咱|我)?(?:可以|直接|干脆)?(?:换个思路|换个方向|换个切入点|试着让|让.{1,10}(?:突然|主动)找上门)|"
    r"(?:你看|你觉得|请问|Master觉得).{0,18}(?:这(?:几个|三个|两个|个)|哪(?:一个|个)|行不行|怎么样|喜欢吗|合胃口|OK吗)|"
    r"(?:顺便引出(?:后面|后续)的?(?:暗线|主线|剧情)|(?:本轮|这轮|今天)?(?:先)?不推(?:主线|剧情)|先把.{0,10}大纲定下来|下一章(?:的)?(?:副本|大纲|剧情))|"
    r"[（(]\s*(?:小声(?:吐槽|bb|嘀咕|提醒)?|作者(?:吐槽|注|备注|碎碎念)?|导演(?:吐槽|注)?|吐槽|备注|PS)\s*[:：]|"
    r"(?:跨次元求救|超现实暗黑滤镜|备选副本|备选方向|新副本方向|核心卖点|预期爽点)",
    re.IGNORECASE,
)

# 作者复述/确认的长期写作规则 & 世界观设定铁律（应独立归类为 writing_directive，绝不混入 story）
_AUTHOR_RULE_NUMBERED_HEAD_RE = re.compile(
    r"^\s*(?:[1-9]\s*[\.、\)）]|[-*•])\s*\*\*([^*【\[\n]{2,24})\*\*\s*[:：]"
)
_AUTHOR_RULE_CONFIRM_RE = re.compile(
    r"(?:(?:这次|以后|下次)?咱(?:们)?(?:记住|记住了|牢记|遵守).{0,18}(?:设定|规矩|规则|铁律|底线|原则)|"
    r"绝不让.{1,26}违背设定|"
    r"无论是(?:后面|以后|之后|接下来).{2,40}还是(?:后面|以后|之后|接下来).{2,40}(?:只要|绝不|绝对不会|更不会|必须|一律|不会暴露|不会吐露)|"
    r"(?:关于(?:你)?刚才(?:说的|提的)|按照(?:你|Master)的(?:要求|规定)|遵照(?:你|Master)的(?:要求|规定)|已牢记.{0,10}(?:要求|设定|规矩|原则)).{0,28}(?:人设|文风|设定|规矩|规则|要求|底线|禁忌|原则|日常|保持|绝不)|"
    r"(?:后续|以后|往后|接下来).{0,20}(?:我会|咱会|我将|我一定|我就)(?:一直|严格|始终|绝)?(?:保持|遵守|避免|不写(?:无聊)?日常|不再写流水账|绝不降智|绝不圣母|不露破绽|绝不露馅))",
    re.IGNORECASE,
)
_RULE_CONSTRAINT_WORD_RE = re.compile(
    r"(?:无论|以后|后面|只要|绝不|绝对不会|更不会|必须|一律|禁止|不准|底线|铁律|设定|不会暴露|不会吐露|保持|稳稳的|不露破绽|绝不降智|不写.*日常)"
)

# 说话动词引导的真实对话引号（区别于术语强调引号如 “卖人” / “捕猎员” / “跨次元求救”）
_SPEECH_LEAD_QUOTE_RE = re.compile(
    r"(?:说道|问道|答道|笑道|冷笑道|轻笑道|低声道|沉声道|保证道|叮嘱道|提醒道|警告道|开口道|喊道|叹道|说|问|答|道|喊|吼|笑|喃喃|低语|轻声|沉声)\s*[:：，,]?\s*[“「『]"
)
_SHORT_TERM_QUOTE_RE = re.compile(r"[“「『]([^”」』，,。！？!?；;：:…\n]{1,8})[”」』]")


def _has_dialogue_speech_quote(sentence: str) -> bool:
    """精准判断句子是否包含「故事内真实人物说话的对白引号」，排除术语强调引号（如“捕猎员”“卖人”“跨次元求救”）。"""
    s = str(sentence or "").strip()
    if not s or not any(ch in s for ch in ("“", "「", "『")):
        return False
    # 1) 句首直接开引号且后续有完整句长（例如 “阿鬼，怎么带了个熟女回来？）
    if s[0] in ("“", "「", "『") and len(s) >= 8:
        return True
    # 2) 说话动词明确引导的对白
    if _SPEECH_LEAD_QUOTE_RE.search(s):
        return True
    # 3) 剥离所有短术语强调引号（无句内标点且 <=8 字）后，若仍残留长对白引号或含句内标点的引号，则为真实人物对白
    without_terms = _SHORT_TERM_QUOTE_RE.sub("", s)
    return any(ch in without_terms for ch in ("“", "「", "『"))

# 含作者称呼/作者名时，辅助判定该句属于创作元叙事而非故事对白的词集合
_META_CONTEXT_CUES_RE = re.compile(
    r"(?:上轮|上一轮|下一轮|下轮|本轮|正文|副本|剧情|剧本|设定|人设|吃书|勘误|替换|换掉|改掉|删掉|"
    r"往下推|推进|方案|方向|动机|日常|觉得OK|觉得行|没问题|收到啦|给你换|再换几个|重来|重写|OOC|场外|作者|导演|编剧|剧情线|滤镜)",
    re.IGNORECASE,
)

# 用户与作者脑暴/挑方案/换副本的草案讨论信号
_BRAINSTORM_USER_RE = re.compile(
    r"(?:再换几个|换几个|再给(?:我)?几个|给(?:我)?(?:换|来|提供|列)几个|多给几个).{0,12}(?:副本|方案|方向|点子|剧情|剧本|设定|选项|动机|思路|大纲)|"
    r"(?:这几个|这三个|这两个|前面那几个|上面那几个).{0,14}(?:有动机|不错|不太行|不行|换|再给|方案|方向|副本|点子)|"
    r"(?:讨论(?:一下)?剧情|头脑风暴|构思(?:一下)?(?:副本|剧情|大纲|走向)|备选(?:副本|方案|方向|剧情))",
    re.IGNORECASE,
)

# AI 以作者/导演/预设身份跳出故事回应的强信号
_OOC_ASSISTANT_VOICE_RE = re.compile(
    r"(?:收到啦|好的|明白啦|没问题|遵命|OK啦)\s*[!！~～，,\s]*(?:Master|主人|老板|大大|亲|老师)|"
    r"(?:那咱|咱|我)再给\s*(?:Master|主人|你|您)\s*(?:换几个|列几个|提供几个|整几个)|"
    r"(?:新副本方向|备选副本|备选方案|剧情方向如下|以下(?:是|为你提供).{0,14}(?:副本|方案|方向|点子|备选|选项))|"
    r"(?:^|\n)\s*(?:【\s*OOC|\[OOC|\(\(OOC)",
    re.IGNORECASE,
)

# AI 脑暴提案列表骨架（如 "1. 【...】 ... 2. 【...】" 或 "- 硬核动机 / - 为什么非去不可"）
_BRAINSTORM_LIST_HEADER_RE = re.compile(
    r"(?:^|\n)\s*(?:[1-9]\s*[\.、\)）]\s*(?:【|\[|\*\*)|方案\s*[一二三四五1-5]|方向\s*[一二三四五1-5]|副本\s*[一二三四五1-5])"
)
_BRAINSTORM_META_FIELD_RE = re.compile(
    r"(?:硬核动机|为什么非去不可|核心卖点|预期爽点|备选方向|暗线推进向|副本方向|剧情走向提案|备选剧情)"
)

# 玩家对作者/导演下达的「长期写作规定 / 创作约束 / 已敲定设定」信号
_WRITING_DIRECTIVE_RULE_RE = re.compile(
    r"(?:以后|之后|往后|从现在起|接下来(?:都|全部|统一|不要|别|必须|保持|一律)|后续(?:都|剧情|写作|创作|一律|必须|不要|禁止|保持)|长期(?:遵守|保持))|"
    r"(?:规定(?:一下)?|定(?:个|下)规矩|记住(?:以后|之后|这点|规矩|规则)|一律|严禁|禁止|不准|不要再写|别再写|绝不要写|绝不写|"
    r"完全不走|不要走(?:无聊)?日常|必须(?:保持|做到|写|有|走)|统一(?:设定|采用|改为|保持)|"
    r"(?:文风|笔风|画风|叙事|节奏|视角|字数|格式|人设)(?:要求|保持|改成|改为|偏向|约束|铁律|不能崩|统一)|"
    r"就按(?:这个|这套|第[一二三四五1-5]个)(?:方案|方向|副本|设定)?(?:来|写|走|定下)|拍板|敲定(?:了|下来)?)",
    re.IGNORECASE,
)

# 指向「写作/创作/作者层」而非故事内角色对话的元目标词
_META_WRITING_TARGET_RE = re.compile(
    r"(?:写|剧情|故事|副本|文风|画风|笔风|人设|视角|节奏|描写|细节|字数|格式|日常|流水账|推进|主线|暗线|"
    r"动机|冲突|伏笔|设定|大纲|导演|作者|编剧|小此|泉此方|预设|AI|回复|输出|口癖|称呼|禁忌|雷区|风格|叙事|段落)",
    re.IGNORECASE,
)

# 剥离用户发言中的场外开场壳子（提取纯净写作规定正文时使用）
_OOC_SHELL_PREFIX_RE = re.compile(
    r"^(?:[\(（]{2}\s*OOC[:：\s]*|【\s*OOC\s*】\s*|\[OOC\]\s*|"
    r"直接(?:和|跟|同|找|与)[\u4e00-\u9fffA-Za-z0-9]{1,8}(?:对话|聊|聊聊|沟通|讨论|商量|说(?:一下|一说)?)[，,、：:\s]*|"
    r"(?:跳出(?:角色|user|扮演|框架))[，,、：:\s]*|"
    r"(?:(?:和|跟|与)(?:作者|导演|编剧|小此|泉此方)(?:说一下|对话|沟通))[，,、：:\s]*)",
    re.IGNORECASE,
)

# 实体黑名单（常见代词/功能词/非实体高频片段/口语对白）
_ENTITY_STOPWORDS = frozenset({
    "自己", "他们", "她们", "它们", "我们", "你们", "大家", "众人", "别人", "他人", "对方", "两人", "三人", "几人",
    "有人", "无人", "没人", "这里", "那里", "哪里", "什么", "怎么", "为什么", "因为", "所以", "但是", "不过", "虽然",
    "如果", "已经", "正在", "刚刚", "刚才", "现在", "以后", "之后", "之前", "今天", "明天", "昨天", "晚上", "白天",
    "时候", "地方", "事情", "东西", "问题", "办法", "机会", "结果", "情况", "方向", "方案", "动机", "副本", "剧情",
    "故事", "日常", "作者", "导演", "编剧", "预设", "系统", "玩家", "角色", "主角", "对话", "回复", "纪要", "内容",
    "一点", "一些", "一下", "一边", "一面", "一起", "一直", "一定", "于是", "接着", "随后", "突然", "忽然", "立刻",
    "马上", "似乎", "好像", "大概", "可能", "应该", "必须", "需要", "觉得", "认为", "知道", "明白", "发现", "看到",
    "听到", "想到", "说道", "问道", "笑道", "点头", "摇头", "起身", "转身", "抬头", "低头", "伸手", "看着", "盯着",
    "管事的", "懂规矩", "没问题", "不用了", "我知道", "我明白", "怎么了", "熟女", "新货", "名字", "正文", "上轮", "下轮",
})

# 绝不能被动作主语误识别为「人物:」的常见物体/身体部位/环境/泛称名词
_NON_PERSON_NOUNS = frozenset({
    "手机", "电脑", "屏幕", "房门", "铁门", "大门", "窗户", "窗外", "屋内", "房间", "电梯", "汽车", "车辆", "车灯",
    "胸口", "心跳", "目光", "眼神", "眉头", "手指", "掌心", "嘴角", "脸色", "背影", "声音", "脚步", "气息", "呼吸",
    "空气", "雨水", "夜风", "微风", "灯光", "阳光", "月光", "阴影", "天空", "夜晚", "午后", "清晨", "深夜",
    "钥匙", "钱包", "背包", "拉链", "硬盘", "环保袋", "栀子花", "阳台", "玄关", "地下", "冷库", "车库", "花店",
    "酒店", "大堂", "仓库", "据点", "组织", "论坛", "暗网", "外人", "家里", "底细", "关系", "街坊", "邻居", "破绽",
    "时间", "空间", "气氛", "环境", "现场", "局势", "计划", "线索", "秘密", "规矩", "设定", "秩序", "危机", "悬赏",
})

# 严禁单独作为「线索:xxx」的孤立动词/空泛抽象词（必须带具体对象组成动宾/语义短语）
_BARE_CLUE_STOPWORDS = frozenset({
    "失去", "获得", "发现", "前往", "抵达", "离开", "交给", "答应", "约定", "承诺", "决定", "身份", "秘密", "线索",
    "任务", "目标", "伏笔", "受伤", "死亡", "契约", "背叛", "告白", "决裂", "揭露", "调查", "跟踪", "替换", "看管",
    "带进", "拿了", "拿到", "找到", "带着", "跟着", "知道", "明白", "发生", "推进", "开始", "结束", "改变", "联系",
    "钥匙", "物品", "东西", "地方", "事情", "情况", "关系", "变化", "状态", "结果",
})

# 伪线索感官/情绪废话过滤（如 “失去耐心地叹了口气”、“发现自己胸口闷”）
_CLUE_EMOTION_NOISE_RE = re.compile(
    r"(?:耐心|叹了口气|叹气|胸口|闷得慌|不对劲|眼泪|笑容|微笑|呼吸|心跳|表情|神色|目光|眼神|自己(?:怎么|好像|有点|觉得))"
)
_CLUE_BREAK_RE = re.compile(
    r"(?:然后|并且|而且|但是|不过|于是|随后|所以|因为|的时候|之后|以后|以前|一边|一面|同时|顺便|并|且|地|得).*$"
)

# 口语对白/情绪短句拦截（严禁冒充实体）
_DIALOGUE_PHRASE_RE = re.compile(
    r"^(?:我明白|我知道|我懂|我觉得|我以为|我没有|我不是|怎么了|没事|没关系|不用|好的|行吧|算了|收到|明白|知道|"
    r"管事的|人带过来|带过来|懂规矩|太好了|不好意思|对不起|谢谢|辛苦了|加油|真的吗|不会吧|别担心|放心吧|快点)",
    re.IGNORECASE,
)

# 从正文中提取真实出场人物姓名的动作/称呼主语模式
_PERSON_ACTION_RE = re.compile(
    r"(?:^|[，,。！？!?\s“”「」『』：:\n]|跟着|带着|陪着|拉着|和|跟|与|向|对|把|被|让|给|替)"
    r"([\u4e00-\u9fff]{2,3})"
    r"(?:没有|抬起|低下|转身|起身|皱眉|皱起|笑了|微笑|轻笑|冷笑|苦笑|点头|摇头|叹了|叹气|盯着|看着|望向|看向|"
    r"说道|问道|答道|开口|低声|轻声|沉声|连忙|赶紧|立刻|马上|伸手|拿出|取出|掏出|递给|接过|握住|拉住|抱住|"
    r"觉得|认为|决定|答应|承诺|告诉|提醒|警告|拦住|拉着|跟着|带着|陪着|帮着|站在|坐在|躺在|走到|走进|走出|回到|"
    r"来到|离开|冲向|跑向|挥手|摆手|咬牙|愣了|怔了|挑眉|眨眼|撇嘴|哼了|顿了|迟疑|犹豫|沉默|发动|一起|一同)"
)
_PERSON_TITLE_SUFFIX_RE = re.compile(
    r"(?:^|[，,。！？!?\s“”「」『』：:\n]|跟着|带着|陪着|拉着|和|跟|与|向|对|把|被|让|给|替)"
    r"(小[\u4e00-\u9fff]|老[\u4e00-\u9fff]|阿[\u4e00-\u9fff]|"
    r"[\u4e00-\u9fff]{1,3}(?:姐|哥|大叔|阿姨|爷爷|奶奶|店主|老板|老板娘|小姐|先生|医生|护士|教授|警官|队长|会长|部长|修女|女仆|管家|骑士|公主|王子|殿下))"
)
_LEADING_VERB_PREFIX_RE = re.compile(r"^(?:跟着|带着|陪着|拉着|看着|盯着|问|对|向|和|跟|与|把|被|让|给|替)")
_BOOK_OR_PROPER_NOUN_RE = re.compile(r"[《]([^》]{2,12})[》]")

# 地点 / 组织 / 具象物品 / 有语义的动宾线索抽取模式
_LOCATION_ENTITY_RE = re.compile(
    r"([\u4e00-\u9fff0-9一二三四五六七八九十]{1,7}"
    r"(?:冷库|车库|花店|仓库|酒馆|教堂|地下室|监牢|据点|荒草地|钟楼|密室|码头|医院|学院|学园|大厦|公寓|别墅|港口|机场|车站|废墟|旅馆|基地|研究所))"
)
_ORG_ENTITY_RE = re.compile(
    r"([\u4e00-\u9fffA-Za-z0-9]{2,7}"
    r"(?:娱乐|集团|公司|公会|协会|组织|帮派|商行|事务所|俱乐部|工作室|论坛|交易所|财团|联盟|教会))"
)
_ITEM_ENTITY_RE = re.compile(
    r"((?:[\u4e00-\u9fffA-Za-z0-9]{1,5})?"
    r"(?:车钥匙|银钥匙|钥匙|加密硬盘|硬盘|环保袋|怀表|密信|遗书|合同|档案|地图|信物|悬赏令|寻人启事|U盘|芯片|账本|证据|证件|通行证|手枪|匕首|药剂|粉雾|录音笔|手机|项链|戒指|照片))"
)
# 右对齐语义边界：切掉专有名词左侧粘连的介词/动词/量词/助词（如“以前在七星娱乐”->“七星娱乐”，“随即握紧车钥匙”->“车钥匙”）
_NOUN_LEFT_BOUNDARY_RE = re.compile(
    r"^.*?(?:以前在|曾经在|刚才在|下到|来到|回到|走进|带进|潜入|前往|抵达|离开|找到|拿了|拿到|拿出|取出|掏出|递来|递给|发现|看到|位于|沿着|通过|"
    r"随即|立刻|马上|赶紧|连忙|握紧|攥紧|拿起|拿着|提着|抓着|举起|放下|收起|收进|塞进|装进|打开|拉开|检查|调查|藏着|盯着|看着|戴着|"
    r"在|到|进|从|去|往|于|把|被|让|给|和|与|跟|的|了|着|过|是|有|向|对|一?枚|一?把|一?个|一?张|一?份|一?封|一?只|一?条|那|这)(?=[\u4e00-\u9fffA-Za-z0-9]{2,})"
)
_CLUE_VERBS = (
    r"看管|带进|潜入|前往|抵达|撤离|调查|查到|锁定|盯梢|埋伏|反钓鱼|截胡|接应|"
    r"拿了|拿到|夺走|交出|藏起|发现|揭露|失去|获得|追踪|监听|威胁|背叛|约定|答应|交易|干过|扫描"
)
# 动宾线索遇下一个动作动词时自动断开，防止“潜入三号冷库调查加密硬盘”粘连截断成半个词
_CLUE_PHRASE_RE = re.compile(
    rf"((?:{_CLUE_VERBS})(?:(?!(?:{_CLUE_VERBS}))[\u4e00-\u9fffA-Za-z0-9]){{2,8}})"
)
_CLUE_PREFIX_TRIM_RE = re.compile(r"^(?:了|着|过|到|去|来|进|出|起|住|掉)+")
_CLUE_SUFFIX_TRIM_RE = re.compile(r"(?:的|了|着|呢|吧|吗|啊|哦|呀|嘛|之后|以后|以前|时候|这里|那里)+$")

# 严苛非法实体标点检测（覆盖中英文省略号、引号、括号、问叹句号、破折号等）
_BAD_ENTITY_PUNCT_RE = re.compile(
    r"[，,。！？!?；;：:“”\"'‘’…\.、~～\(\)（）\[\]【】《》/\\—–_*#•·\n\r\t]"
)
_MD_DECOR_RE = re.compile(r"\*\*([^*]+)\*\*")


def normalize_entry_kind(raw: Any) -> str:
    """规范化记忆条目类型：story（实际发生剧情）| writing_directive（与作者约定的长期写作规则）。"""
    val = str(raw or "").strip().lower()
    if val in ("writing_directive", "directive", "writing_rule", "author_rule", "rule", "ooc_rule"):
        return ENTRY_KIND_WRITING_DIRECTIVE
    return ENTRY_KIND_STORY


def is_placeholder_user_name(name: str) -> bool:
    s = str(name or "").strip()
    if not s or len(s) > 24:
        return True
    if _PLACEHOLDER_USER_RE.match(s):
        return True
    # 纯 ASCII 且重复字符极多或无元音测试串（如 sssss / asdfg / qwert / xxxxx）
    if s.isascii():
        lower = s.lower()
        if len(set(lower)) <= 2 and len(lower) >= 3:
            return True
    return False


def looks_like_non_person_card_title(card_name: str, context_text: str = "") -> bool:
    """判断角色卡标题是否更像剧本/场景/世界观/活动名称（而非具体出场人物姓名）。"""
    cname = str(card_name or "").strip()
    if not cname:
        return True
    if _NON_PERSON_CARD_KEYWORD_RE.search(cname):
        return True
    # 含斜杠、竖线、破折号、括号或过长（>6汉字）通常是剧本标题/合集名
    if len(cname) > 10 or any(ch in cname for ch in ("/", "|", "｜", "—", "【", "】", "《", "》", "·", "：", ":")):
        return True
    if context_text:
        # 若卡片名带有上下文，且在上下文中完全未作为正文内容出现，极大概率是场景/剧本卡名
        if cname not in context_text:
            return True
    return False


def _strip_card_speaker_prefix(text: str, char_name: str) -> str:
    """剥离旧版压缩逻辑机械拼接的「卡片名: 」前缀（例如 `VTB拍卖会: 小糖...`）。"""
    cleaned = str(text or "").strip()
    cname = str(char_name or "").strip()
    if not cleaned or not cname:
        return cleaned
    escaped = re.escape(cname)
    # 去除句首以及句间被拼进去的 `卡片名:` / `卡片名：`
    cleaned = re.sub(rf"(?:^|(?<=[\s。！？!?」』”]))\s*{escaped}\s*[:：]\s*", "", cleaned)
    cleaned = re.sub(r"\s{2,}", " ", cleaned).strip()
    return cleaned


def _build_identity_sets(
    identity_profiles: Optional[Dict[str, Any]],
) -> Tuple[List[str], List[str], List[str], List[str], Set[str]]:
    prof = normalize_identity_profiles(identity_profiles)
    story_names = [*prof["playerAliases"], *prof["npcAliases"]]
    authors = prof["authorAliases"]
    addresses = prof["authorAddressUserAs"]
    ignored = prof["ignoredEntities"]
    forbidden_lower = {
        x.lower()
        for x in [*authors, *addresses, *ignored]
        if x.strip()
    }
    return prof["playerAliases"], prof["npcAliases"], authors, addresses, forbidden_lower


def _contains_any_alias(text: str, aliases: Sequence[str]) -> bool:
    if not text or not aliases:
        return False
    low = text.lower()
    for a in aliases:
        s = str(a or "").strip()
        if not s:
            continue
        if s.isascii() and len(s) <= 3:
            if re.search(rf"(?<![A-Za-z0-9]){re.escape(s)}(?![A-Za-z0-9])", text, re.IGNORECASE):
                return True
        elif s.lower() in low:
            return True
    return False


def _split_into_analysis_sentences(text: str) -> List[str]:
    """将文本稳健切分为分析句段：在编号策划头、Markdown 字段头前强制断句，防止拼接旧纪要粘连。"""
    s = str(text or "").strip()
    if not s:
        return []
    # 剥离尾随孤立标点（如多余顿号）
    s = re.sub(r"\s+(?=(?:[1-9]\s*[\.、\)）]\s*(?:\*\*|【|\[)|-\s*\*\*))", "\n", s)
    out: List[str] = []
    for raw in _SENTENCE_SPLIT_RE.findall(s):
        part = raw.strip().strip("、")
        if part and re.search(r"[\u4e00-\u9fffA-Za-z0-9]", part):
            out.append(part)
    return out


def _looks_like_immersive_story_sentence(sentence: str) -> bool:
    """正向判断：句子是否具备正常小说沉浸叙事特征（用于保护正常内容不被误伤，以及检测脑暴块后的正文回切）。"""
    s = str(sentence or "").strip()
    if len(s) < 6:
        return False
    # 含 Markdown 企划加粗、编号头或明显元设定词，则非纯小说正文
    if "**" in s or _PITCH_NUMBERED_HEADER_RE.search(s) or _AUTHOR_RULE_NUMBERED_HEAD_RE.search(s):
        return False
    if re.search(r"(?:违背设定|豁免权设定|暗黑滤镜|跨次元|剧情线|硬核动机|为什么非去不可|上轮正文|下一轮|咱记住|咱们小|换个思路|副本大纲|不推主线)", s):
        return False
    if _HYPOTHETICAL_PITCH_RE.search(s):
        return False
    # 真实人物说话的对白引号（非“捕猎员”等术语引号）或明确人物动作叙述
    if _has_dialogue_speech_quote(s) or _PERSON_ACTION_RE.search(s):
        return True
    return False


def classify_sentence_meta_kind(
    sentence: str,
    *,
    identity_profiles: Optional[Dict[str, Any]] = None,
) -> str:
    """句子级三态语义分类（正向保护正常小说内容 + 负向精准识别脑暴提案与作者规则确认）：
    返回值：
    - "meta_brainstorm"：作者脑暴提案 / 企划大纲 / 勘误说明 / 场外闲聊 → 彻底剥离；
    - "meta_rule"：作者复述或确认的长期写作规则 / 世界观设定约束 → 独立归入 writing_directive；
    - "story"：正常小说剧情正文 → 保留入剧情纪要。
    """
    s = str(sentence or "").strip()
    if not s:
        return "meta_brainstorm"
    plain = _MD_DECOR_RE.sub(r"\1", s)
    bold_count = len(_MD_DECOR_RE.findall(s))
    has_speech_quote = _has_dialogue_speech_quote(s)

    # 1) 优先识别「作者编号确认的长期规则 / 世界观设定铁律 / 玩家在场外下达的长期写作规定」（避免被粗暴删掉或混进剧情！）
    #    - 例如：1. **有外人在场绝不露馅**：无论是后面在酒店大堂...还是以后在花店...只要有外人在场，奶绿姐和咱们小糖就绝对不会...
    #    - 例如：这次咱记住**豁免权设定**了，绝不让王经理...违背设定的事...
    #    - 例如：关于你刚才说的人设问题，后续小糖这边我会一直保持冷静果断，绝不降智圣母
    #    - 例如：直接和小此对话，规定一下：以后不要写无聊日常，保持强动机高冲突。
    _players, _npcs, authors, addresses, _forbid = _build_identity_sets(identity_profiles)
    if _AUTHOR_RULE_NUMBERED_HEAD_RE.match(s) and _RULE_CONSTRAINT_WORD_RE.search(plain):
        # 排除勘误类编号（如 "1. **立刻换掉老彪**:"）和脑暴类编号（如 "1. **【异世界...】**"）
        if not _META_NARRATIVE_SENT_RE.search(s) and not _PITCH_NUMBERED_HEADER_RE.search(s):
            return "meta_rule"
    if _AUTHOR_RULE_CONFIRM_RE.search(plain) and not _PITCH_NUMBERED_HEADER_RE.search(s) and not _META_NARRATIVE_SENT_RE.search(s):
        # 保护正常小说里角色自己说的话（真实对话引号且不含 ** / 设定 / 咱记住 / 咱们XX / 人设 / 流水账）
        if not (has_speech_quote and bold_count == 0 and not re.search(r"设定|人设|文风|流水账|日常|降智|咱", plain)):
            return "meta_rule"
    if (
        (_OOC_EXPLICIT_USER_RE.search(plain) or (authors and _contains_any_alias(plain, authors)))
        and _WRITING_DIRECTIVE_RULE_RE.search(plain)
        and not _PITCH_NUMBERED_HEADER_RE.search(s)
        and not _OOC_ASSISTANT_VOICE_RE.search(plain)
        and not _META_NARRATIVE_SENT_RE.search(s)
    ):
        return "meta_rule"

    # 2) 强企划书/脑暴提案/勘误旁白直接判 meta_brainstorm
    if _PITCH_NUMBERED_HEADER_RE.search(s):
        return "meta_brainstorm"
    if _META_NARRATIVE_SENT_RE.search(s) or _META_NARRATIVE_SENT_RE.search(plain):
        return "meta_brainstorm"
    if _OOC_EXPLICIT_USER_RE.search(plain) or _OOC_ASSISTANT_VOICE_RE.search(plain):
        return "meta_brainstorm"
    if _HYPOTHETICAL_PITCH_RE.search(plain):
        # 再次保护：若只是普通角色说话对白且不含 ** 加粗与企划词，不误伤
        if not (has_speech_quote and bold_count == 0 and not re.search(r"跨次元|滤镜|剧情线|副本|备选|认识的某个|大纲|暗线|主线|吐槽", plain)):
            return "meta_brainstorm"

    # 3) 身份锚定增强：含作者称呼(Master等)或用户配置的作者名 + 元创作语境
    effective_addresses = list(dict.fromkeys([*addresses, "Master"]))
    has_meta_cue = bool(_META_CONTEXT_CUES_RE.search(plain))

    if _contains_any_alias(plain, effective_addresses) and (has_meta_cue or "如果" in plain or "觉得" in plain or "咱" in plain):
        return "meta_brainstorm"
    if authors and _contains_any_alias(plain, authors) and (has_meta_cue or "对话" in plain or "说" in plain or "换" in plain or "改" in plain):
        return "meta_brainstorm"

    # 4) 编号条目式修改/设定解释（如 "1. 立刻换掉..." / "- 暗线推进向: ..."）
    if re.match(r"^(?:[1-9]\s*[\.、\)）]|[-*•])\s*(?:\*\*)?(?:立刻|马上|暗线|硬核动机|为什么非去不可|基本身份|修改|修正|勘误|替换|设定|注意|剧情线)", s):
        return "meta_brainstorm"

    # 5) PPT 式高频加粗术语密度检测：单句非真实对白出现 >=2 个 **加粗词** 且带元/策划语气或备选词
    if bold_count >= 2 and not has_speech_quote:
        if re.search(r"(?:或者|利用|故意|设定|组织|监牢|捕猎员|副本|路线|方向|诱饵|滤镜|专挑|而且)", plain):
            return "meta_brainstorm"

    return "story"


def is_meta_narrative_sentence(
    sentence: str,
    *,
    identity_profiles: Optional[Dict[str, Any]] = None,
) -> bool:
    """句子级元叙事检测：返回 True 表示该句不属于已发生剧情（为脑暴/勘误或作者规则确认）。"""
    return classify_sentence_meta_kind(sentence, identity_profiles=identity_profiles) != "story"


def _clean_directive_sentence(sentence: str) -> str:
    """清理作者规则确认句的编号、OOC开场壳子、附带脑暴请求与 Markdown 加粗符号，保留整洁可读的长期写作约定。"""
    s = _MD_DECOR_RE.sub(r"\1", str(sentence or "").strip())
    s = re.sub(r"^\s*(?:[1-9]\s*[\.、\)）]|[-*•])\s*", "", s).strip()
    s = _OOC_SHELL_PREFIX_RE.sub("", s).strip()
    s = re.sub(r"[，,、\s]*(?:再给我|再换|换几个|给我换|多给几个)[^。！？!?]*$", "", s).strip()
    return s


def split_text_into_story_and_directives(
    text: str,
    *,
    char_name: str = "",
    user_name: str = "",
    identity_profiles: Optional[Dict[str, Any]] = None,
) -> Tuple[str, List[str], bool]:
    """块级状态机剥离器：将混合文本精准拆分为「纯净剧情正文」与「作者确认的长期写作约定」，并彻底剔除脑暴提案块。

    返回值：(story_text, directive_sentences, had_brainstorm)
    """
    cleaned = _strip_card_speaker_prefix(str(text or ""), char_name)
    uname = str(user_name or "").strip()
    if uname and is_placeholder_user_name(uname):
        u_esc = re.escape(uname)
        cleaned = re.sub(rf"(?:^|(?<=[\s。！？!?」』”]))\s*{u_esc}\s*[:：]\s*", "", cleaned).strip()
    if not cleaned:
        return "", [], False

    prof = normalize_identity_profiles(identity_profiles)
    for ign in prof["ignoredEntities"]:
        if len(ign) >= 2:
            i_esc = re.escape(ign)
            cleaned = re.sub(rf"(?:^|(?<=[\s。！？!?」』”]))\s*{i_esc}\s*[:：]\s*", "", cleaned).strip()

    sentences = _split_into_analysis_sentences(cleaned)
    story_sents: List[str] = []
    directive_sents: List[str] = []
    had_brainstorm = False
    in_brainstorm_block = False

    for s in sentences:
        kind = classify_sentence_meta_kind(s, identity_profiles=identity_profiles)
        if kind == "meta_brainstorm":
            had_brainstorm = True
            in_brainstorm_block = True
            continue
        if kind == "meta_rule":
            in_brainstorm_block = False
            rule_clean = _clean_directive_sentence(s)
            if rule_clean:
                directive_sents.append(rule_clean)
            continue

        # kind == "story"
        if in_brainstorm_block:
            # 块级传染防护：处于脑暴提案块内部时，仅当出现明确回切至正常沉浸小说叙事的句子才解除状态；
            # 否则（例如跟在提案后面的“利用XX或者YY当诱饵，故意...引出来”）视为当前提案尾巴一并剥离！
            if _looks_like_immersive_story_sentence(s):
                in_brainstorm_block = False
                story_sents.append(s)
            else:
                had_brainstorm = True
                continue
        else:
            story_sents.append(s)

    return " ".join(story_sents).strip(), directive_sents, had_brainstorm


def strip_meta_narrative_from_text(
    text: str,
    *,
    char_name: str = "",
    user_name: str = "",
    identity_profiles: Optional[Dict[str, Any]] = None,
) -> str:
    """从单条消息或旧纪要文本中按块剥离元叙事勘误/脑暴提案/作者规则确认，完整保留故事内真实剧情句子。"""
    story_text, _directives, _had_bs = split_text_into_story_and_directives(
        text,
        char_name=char_name,
        user_name=user_name,
        identity_profiles=identity_profiles,
    )
    return story_text


def _is_valid_entity_term(
    term: str,
    *,
    char_name: str = "",
    user_name: str = "",
    card_is_non_person: bool = False,
    identity_profiles: Optional[Dict[str, Any]] = None,
) -> bool:
    s = str(term or "").strip()
    if not s or len(s) > 16:
        return False
    players, npcs, _authors, _addrs, forbidden_lower = _build_identity_sets(identity_profiles)
    known_story_lower = {x.lower() for x in [*players, *npcs]}

    # 玩家明确标为作者/作者称呼/忽略词的，无条件拦掉
    if s.lower() in forbidden_lower:
        return False
    # 玩家明确锚定的故事人物名（包括单字/英文短名如 K / V），优先放行
    if s.lower() in known_story_lower:
        return True

    if len(s) < 2:
        return False
    if _BAD_ENTITY_PUNCT_RE.search(s):
        return False
    if _DIALOGUE_PHRASE_RE.search(s):
        return False
    if s in _ENTITY_STOPWORDS:
        return False
    if is_placeholder_user_name(s):
        return False
    if user_name and s.lower() == user_name.strip().lower() and is_placeholder_user_name(user_name):
        return False
    if char_name:
        cn = char_name.strip()
        if card_is_non_person and (s.lower() == cn.lower() or (len(cn) >= 3 and s in cn and len(s) >= len(cn) - 1)):
            return False
    return True


def _is_valid_clue_phrase(
    clue: str,
    *,
    identity_profiles: Optional[Dict[str, Any]] = None,
) -> bool:
    s = str(clue or "").strip()
    if len(s) < 3 or len(s) > 14:
        return False
    if s in _BARE_CLUE_STOPWORDS or s in _ENTITY_STOPWORDS:
        return False
    if _BAD_ENTITY_PUNCT_RE.search(s):
        return False
    if _DIALOGUE_PHRASE_RE.search(s):
        return False
    if _CLUE_EMOTION_NOISE_RE.search(s):
        return False
    _p, _n, _a, _addr, forbidden_lower = _build_identity_sets(identity_profiles)
    if s.lower() in forbidden_lower:
        return False
    return True


def extract_structured_story_tags(
    text: str,
    *,
    char_name: str = "",
    user_name: str = "",
    identity_profiles: Optional[Dict[str, Any]] = None,
    entity_limit: int = 8,
    tag_limit: int = 10,
) -> Tuple[List[str], List[str]]:
    """高质量结构化抽取：分别提取「真实出场人物 / 地点 / 组织 / 具象物品 / 有语义动宾线索」。

    彻底杜绝：
    - 剧本卡名、乱码用户名、场外作者名/Master 混入实体；
    - 带省略号或标点的对话碎句（如「我明白了……」「管事的，人带过来了。」）；
    - 无检索价值的孤立动词线索（如「线索:失去」「线索:获得」）。
    """
    body = _MD_DECOR_RE.sub(r"\1", str(text or ""))
    if not body.strip():
        return [], []
    card_non_person = looks_like_non_person_card_title(char_name, body)
    players, npcs, _authors, _addrs, forbidden_lower = _build_identity_sets(identity_profiles)

    person_scores: Counter = Counter()
    loc_scores: Counter = Counter()
    org_scores: Counter = Counter()
    item_scores: Counter = Counter()
    clue_phrases: List[str] = []

    # 1) 玩家手动锚定的角色名（最高置信度、零遗漏）
    for alias in [*players, *npcs]:
        if _contains_any_alias(body, [alias]):
            cnt = max(1, body.lower().count(alias.lower()))
            person_scores[alias] += 6 + cnt

    # 2) 正文人物称呼（小糖、奶绿姐、阿鬼、猫猫店主）
    known_story_lower = {x.lower() for x in [*players, *npcs]}
    for m in _PERSON_TITLE_SUFFIX_RE.finditer(body):
        cand = _LEADING_VERB_PREFIX_RE.sub("", m.group(1).strip())
        if cand in _NON_PERSON_NOUNS and cand.lower() not in known_story_lower:
            continue
        if _is_valid_entity_term(
            cand,
            char_name=char_name,
            user_name=user_name,
            card_is_non_person=card_non_person,
            identity_profiles=identity_profiles,
        ):
            person_scores[cand] += 3

    # 3) 正文动作/伴随主语（奶绿抬起头、小糖没有再反对；严格排除物体/身体部位/景物名词）
    for m in _PERSON_ACTION_RE.finditer(body):
        cand = _LEADING_VERB_PREFIX_RE.sub("", m.group(1).strip())
        if len(cand) >= 3 and cand[0] in ("但", "可", "而", "却", "正", "又", "也", "都", "才", "就", "只", "连", "那", "这", "她", "他", "我", "你"):
            cand = cand[1:]
        if cand in _NON_PERSON_NOUNS and cand.lower() not in known_story_lower:
            continue
        if _is_valid_entity_term(
            cand,
            char_name=char_name,
            user_name=user_name,
            card_is_non_person=card_non_person,
            identity_profiles=identity_profiles,
        ):
            person_scores[cand] += 2

    # 4) 单人真实人名角色卡（非剧本名且正文真实出现）
    cname = str(char_name or "").strip()
    if cname and not card_non_person and cname in body and cname.lower() not in forbidden_lower:
        person_scores[cname] += 2

    # 5) 组织/机构（如 七星娱乐、暗网论坛）
    def _clean_noun_span(raw_span: str) -> str:
        s = str(raw_span or "").strip()
        for _ in range(3):
            nxt = _NOUN_LEFT_BOUNDARY_RE.sub("", s).strip()
            if not nxt or nxt == s:
                break
            s = nxt
        return s

    for m in _ORG_ENTITY_RE.finditer(body):
        cand = _clean_noun_span(m.group(1))
        if _is_valid_entity_term(
            cand,
            char_name=char_name,
            user_name=user_name,
            card_is_non_person=card_non_person,
            identity_profiles=identity_profiles,
        ):
            org_scores[cand] += 3

    # 6) 具体地点（如 三号冷库、地下车库、拉普拉斯花店、荒草地）
    for m in _LOCATION_ENTITY_RE.finditer(body):
        cand = _clean_noun_span(m.group(1))
        if _is_valid_entity_term(
            cand,
            char_name=char_name,
            user_name=user_name,
            card_is_non_person=card_non_person,
            identity_profiles=identity_profiles,
        ):
            loc_scores[cand] += 3

    # 7) 具象关键物品（如 车钥匙、加密硬盘、环保袋；复合专有物件权重高于普通双字词）
    for m in _ITEM_ENTITY_RE.finditer(body):
        cand = _clean_noun_span(m.group(1))
        if _is_valid_entity_term(
            cand,
            char_name=char_name,
            user_name=user_name,
            card_is_non_person=card_non_person,
            identity_profiles=identity_profiles,
        ):
            item_scores[cand] += 3 if len(cand) >= 3 else 2

    # 8) 《专有名词/书名》
    for m in _BOOK_OR_PROPER_NOUN_RE.finditer(body):
        cand = m.group(1).strip()
        if _is_valid_entity_term(
            cand,
            char_name=char_name,
            user_name=user_name,
            card_is_non_person=card_non_person,
            identity_profiles=identity_profiles,
        ):
            item_scores[cand] += 2

    # 9) 有信息量的动宾线索短语（如 看管新货、带进三号冷库、拿了车钥匙、前往拉普拉斯花店）
    seen_clue: Set[str] = set()
    for m in _CLUE_PHRASE_RE.finditer(body):
        raw_c = _CLUE_BREAK_RE.sub("", m.group(1).strip())
        raw_c = _CLUE_SUFFIX_TRIM_RE.sub("", raw_c.strip())
        raw_c = re.sub(r"(?:以前|以后|这里|那里|一下|一点|立刻|马上|赶紧|突然)$", "", raw_c).strip()
        if _is_valid_clue_phrase(raw_c, identity_profiles=identity_profiles):
            low = raw_c.lower()
            if low not in seen_clue:
                seen_clue.add(low)
                clue_phrases.append(raw_c)

    # 归并 entities（人物优先，其次组织/地点/关键物品），防交叉重复
    persons = [k for k, _ in person_scores.most_common(5)]
    orgs = [k for k, _ in org_scores.most_common(3) if k not in persons]
    locs = [k for k, _ in loc_scores.most_common(3) if k not in persons and k not in orgs]
    items = [k for k, _ in item_scores.most_common(3) if k not in persons and k not in orgs and k not in locs]

    entities = _normalize_tag_list([*persons, *orgs, *locs, *items], limit=entity_limit)
    recall_tags = _normalize_tag_list(
        [
            *(f"人物:{x}" for x in persons[:4]),
            *(f"组织:{x}" for x in orgs[:2]),
            *(f"地点:{x}" for x in locs[:2]),
            *(f"物品:{x}" for x in items[:3]),
            *(f"线索:{x}" for x in clue_phrases[:3]),
        ],
        limit=tag_limit,
    )
    return entities, recall_tags


def extract_clean_entities_from_story(
    text: str,
    *,
    char_name: str = "",
    user_name: str = "",
    identity_profiles: Optional[Dict[str, Any]] = None,
    limit: int = 8,
) -> List[str]:
    """从故事正文中稳健抽取真实出场人物与核心专有名词（绝不把剧本卡名、乱码用户名、作者名或整句台词当实体）。"""
    entities, _tags = extract_structured_story_tags(
        text,
        char_name=char_name,
        user_name=user_name,
        identity_profiles=identity_profiles,
        entity_limit=limit,
        tag_limit=limit,
    )
    return entities


def classify_meta_dialogue_turn(
    user_text: str,
    assistant_text: str = "",
    *,
    char_name: str = "",
    identity_profiles: Optional[Dict[str, Any]] = None,
) -> str:
    """三态语义分流：识别本轮对话属于实际剧情、纯场外作者讨论，还是长期写作约定。

    返回值：
    - "story"：实际在故事世界里发生的剧情事件 → 写入剧情纪要与多维表/ACU 表格；
    - "ooc_chat"：玩家跳出角色与作者/导演闲聊、勘误或头脑风暴备选副本草案 → 严禁写入剧情纪要与表格；
    - "writing_directive"：玩家向作者/导演明确规定后续长期写作要求/文风/人设禁区/拍板设定 → 独立归类入库统计并长期生效。
    """
    u = str(user_text or "").strip()
    a = str(assistant_text or "").strip()
    if not u and not a:
        return "ooc_chat"

    _players, _npcs, authors, addresses, _forbid = _build_identity_sets(identity_profiles)
    effective_addresses = list(dict.fromkeys([*addresses, "Master"]))

    # 若用户或 AI 显式调用了玩家配置的作者名/作者称呼，即自动增强场外语境判定
    user_calls_author = bool(
        authors
        and _contains_any_alias(u, authors)
        and (
            _META_CONTEXT_CUES_RE.search(u)
            or re.search(r"(?:对话|聊聊|商量|讨论|问一下|说一下|换掉|改掉|别写|不要写|规定|注意|帮忙)", u)
        )
    )
    asst_calls_master = bool(
        _contains_any_alias(a, effective_addresses)
        and (_META_CONTEXT_CUES_RE.search(a) or _META_NARRATIVE_SENT_RE.search(a))
    )

    user_explicit_ooc = bool(_OOC_EXPLICIT_USER_RE.search(u)) or user_calls_author
    user_brainstorm = bool(_BRAINSTORM_USER_RE.search(u))
    asst_ooc_voice = bool(_OOC_ASSISTANT_VOICE_RE.search(a)) or asst_calls_master
    asst_list_cnt = len(_BRAINSTORM_LIST_HEADER_RE.findall(a))
    asst_meta_fields = len(_BRAINSTORM_META_FIELD_RE.findall(a))
    asst_looks_brainstorm = asst_ooc_voice or (asst_list_cnt >= 2 and asst_meta_fields >= 1) or (asst_meta_fields >= 2)

    is_ooc_context = (
        user_explicit_ooc
        or (user_brainstorm and (not a or asst_looks_brainstorm))
        or (asst_ooc_voice and (asst_list_cnt >= 1 or asst_meta_fields >= 1 or not u))
        or (asst_list_cnt >= 2 and asst_meta_fields >= 2)
    )

    user_has_rule = bool(_WRITING_DIRECTIVE_RULE_RE.search(u))
    user_has_meta_target = bool(_META_WRITING_TARGET_RE.search(u)) or bool(authors and _contains_any_alias(u, authors))

    # 情形 1：处于场外/作者对话语境，同时用户下达了明确的长期写作规范或拍板设定 → writing_directive
    if is_ooc_context and user_has_rule and (user_has_meta_target or user_explicit_ooc):
        return ENTRY_KIND_WRITING_DIRECTIVE

    # 情形 2：虽未写“直接和XX对话”，但用户直接对 AI/作者下达了清晰的元写作指令（如“以后不要再写无聊日常，文风保持冷峻”）
    if (
        not is_ooc_context
        and u
        and user_has_rule
        and user_has_meta_target
        and len(u) <= 320
        and not any(q in u for q in ("「", "『", "“", '"'))
        and re.search(r"(?:以后|之后|往后|后续|规定|严禁|禁止|不要再写|别再写|文风|人设|视角|节奏|作者|导演|小此|泉此方|AI)", u, re.IGNORECASE)
        and re.search(r"(?:文风|笔风|画风|视角|字数|格式|人设|无聊日常|流水账|不要再写|别再写|绝不要写|规定.*写|以后.*写|作者|导演|预设|AI)", u, re.IGNORECASE)
    ):
        return ENTRY_KIND_WRITING_DIRECTIVE

    # 情形 3：纯场外作者闲聊 / 剧情脑暴 / 备选方案草案 → 跳过不计入剧情
    # 关键修补（Bug C）：
    # 1) 若 AI 回复本身既包含前半段元叙事勘误又包含后半段实质剧情正文（例如玩家喊作者换掉老彪后接着写正文），
    #    只要非纯脑暴提问且经块级剥离后保留了实质故事正文，归为 story 交给块级剥离器分别产出真剧情与写作规则，不吞剧情！
    # 2) 若 AI 回复里包含明确的作者规则确认条款（如 1. **有外人在场绝不露馅**：...），即使玩家只发了“直接和小此对话，按这个来”，
    #    也归为 writing_directive 避免丢失重要约定！
    if is_ooc_context:
        if a:
            stripped_a, a_rules, _had_bs = split_text_into_story_and_directives(
                a,
                char_name=char_name,
                identity_profiles=identity_profiles,
            )
            if not user_brainstorm and len(stripped_a) >= 24 and not _BRAINSTORM_LIST_HEADER_RE.search(stripped_a):
                return ENTRY_KIND_STORY
            if a_rules:
                return ENTRY_KIND_WRITING_DIRECTIVE
        return "ooc_chat"

    # 情形 4：兜底检查单条文本（无 user 配对，例如清洗旧纪要时仅传 summary）
    if not u and a:
        if (_OOC_EXPLICIT_USER_RE.search(a) or (authors and _contains_any_alias(a, authors))) and _WRITING_DIRECTIVE_RULE_RE.search(a):
            return ENTRY_KIND_WRITING_DIRECTIVE
        if _OOC_EXPLICIT_USER_RE.search(a) or asst_looks_brainstorm:
            return "ooc_chat"

    return ENTRY_KIND_STORY


def _extract_clean_directive_text(
    user_text: str,
    *,
    char_name: str = "",
    identity_profiles: Optional[Dict[str, Any]] = None,
) -> str:
    """从玩家对作者的场外指令中提纯出核心长期写作规定（去掉 OOC 壳子、附带脑暴请求与脑暴方案块）。"""
    raw = str(user_text or "").strip()
    if not raw:
        return ""
    # 先按句切分，剔除附带混在里面的脑暴提案块（如 "收到啦Master！1. 【意外截胡】..."）
    kept: List[str] = []
    for sent in _split_into_analysis_sentences(raw):
        kind = classify_sentence_meta_kind(sent, identity_profiles=identity_profiles)
        if kind == "meta_brainstorm":
            # 若该句同时包含玩家明确下达的写作规定（例如“直接和小此对话，规定一下：以后不要写日常，再给我换两个方向”），保留纯净规定前半句
            if _WRITING_DIRECTIVE_RULE_RE.search(sent) and not _PITCH_NUMBERED_HEADER_RE.search(sent) and not _OOC_ASSISTANT_VOICE_RE.search(sent):
                s_clean = _OOC_SHELL_PREFIX_RE.sub("", sent).strip()
                s_clean = re.sub(r"[，,、\s]*(?:再给我|再换|换几个|给我换|多给几个)[^。！？!?]*$", "", s_clean).strip()
                if s_clean:
                    kept.append(s_clean)
            continue
        if kind == "meta_rule":
            kept.append(_clean_directive_sentence(sent))
            continue
        s_clean = _OOC_SHELL_PREFIX_RE.sub("", sent).strip()
        s_clean = re.sub(r"[\)）]{2}\s*$", "", s_clean).strip()
        s_clean = re.sub(r"[，,、\s]*(?:再给我|再换|换几个|给我换|多给几个)[^。！？!?]*$", "", s_clean).strip()
        if s_clean:
            kept.append(s_clean)

    txt = " ".join(kept).strip()
    txt = _MD_DECOR_RE.sub(r"\1", txt)
    txt = re.sub(r"\s+", " ", txt).strip("，,：:;； ")
    return txt[:420]


def filter_story_dialogue_for_tables(
    dialogue_slice: Sequence[Dict[str, Any]],
    *,
    char_name: str = "",
    identity_profiles: Optional[Dict[str, Any]] = None,
) -> List[Dict[str, Any]]:
    """过滤掉纯场外作者讨论/脑暴草案与纯写作规定轮次，并对保留轮次做句子级元叙事剥离，仅输出真实剧情供多维表/ACU 填表。"""
    items = list(dialogue_slice)
    if not items:
        return []
    kept: List[Dict[str, Any]] = []
    i = 0
    n = len(items)
    while i < n:
        cur = items[i]
        role = str(cur.get("role") or "")
        if role == "user" and i + 1 < n and str(items[i + 1].get("role") or "") == "assistant":
            nxt = items[i + 1]
            kind = classify_meta_dialogue_turn(
                str(cur.get("content") or ""),
                str(nxt.get("content") or ""),
                char_name=char_name,
                identity_profiles=identity_profiles,
            )
            if kind == ENTRY_KIND_STORY:
                clean_u = strip_meta_narrative_from_text(
                    str(cur.get("content") or ""),
                    char_name=char_name,
                    identity_profiles=identity_profiles,
                )
                clean_a = strip_meta_narrative_from_text(
                    str(nxt.get("content") or ""),
                    char_name=char_name,
                    identity_profiles=identity_profiles,
                )
                if clean_u:
                    kept.append({**cur, "content": clean_u})
                if clean_a:
                    kept.append({**nxt, "content": clean_a})
            i += 2
            continue
        # 孤立消息（如开场白或单条 assistant/user）
        if role == "user":
            kind = classify_meta_dialogue_turn(
                str(cur.get("content") or ""),
                "",
                char_name=char_name,
                identity_profiles=identity_profiles,
            )
        else:
            kind = classify_meta_dialogue_turn(
                "",
                str(cur.get("content") or ""),
                char_name=char_name,
                identity_profiles=identity_profiles,
            )
        if kind == ENTRY_KIND_STORY:
            clean_body = strip_meta_narrative_from_text(
                str(cur.get("content") or ""),
                char_name=char_name,
                identity_profiles=identity_profiles,
            )
            if clean_body:
                kept.append({**cur, "content": clean_body})
        i += 1
    return kept


def sanitize_entry_payload(
    *,
    title: str,
    summary: str,
    recall_tags: Sequence[str],
    entities: Sequence[str],
    entry_kind: str = ENTRY_KIND_STORY,
    char_name: str = "",
    user_name: str = "",
    identity_profiles: Optional[Dict[str, Any]] = None,
) -> Dict[str, Any]:
    """统一净化记忆条目（兼用于 LLM 输出后处理与历史脏纪要一键清洗）：
    1. 剥离旧版机械拼接的「卡片名:」/「乱码用户名:」/「忽略词:」前缀；
    2. 对 story 条目执行句子级元叙事勘误剥离（如剥离“立刻换掉老彪 / 如果Master觉得OK…”同时保留后半段真剧情！）；
    3. 彻底清除带省略号/标点的台词垃圾实体（如 实体:我明白了……）与孤立空洞动词线索（如 线索:失去）；
    4. 结合玩家「身份锚定字典」重新高质量抽取 人物 / 组织 / 地点 / 物品 / 动宾线索。
    """
    norm_kind = normalize_entry_kind(entry_kind)
    orig_title = str(title or "剧情纪要").strip()[:160]
    orig_summary = str(summary or "").strip()
    orig_tags = _normalize_tag_list(list(recall_tags or []), limit=16)
    orig_ents = _normalize_tag_list(list(entities or []), limit=16)

    clean_title = _strip_card_speaker_prefix(orig_title, char_name)
    prefixed_summary = _strip_card_speaker_prefix(orig_summary, char_name)
    uname = str(user_name or "").strip()
    if uname and is_placeholder_user_name(uname):
        u_esc = re.escape(uname)
        prefixed_summary = re.sub(
            rf"(?:^|(?<=[\s。！？!?」』”]))\s*{u_esc}\s*[:：]\s*",
            "",
            prefixed_summary,
        ).strip()

    action = "keep"
    final_kind = norm_kind
    clean_summary = prefixed_summary

    if norm_kind == ENTRY_KIND_STORY:
        # 始终先用块级状态机拆分：剥离所有附带脑暴提案块，分离出「纯净剧情」与「作者规则确认」
        story_part, directive_parts, had_bs = split_text_into_story_and_directives(
            prefixed_summary,
            char_name=char_name,
            user_name=user_name,
            identity_profiles=identity_profiles,
        )
        recheck_raw = classify_meta_dialogue_turn(
            "",
            prefixed_summary,
            char_name=char_name,
            identity_profiles=identity_profiles,
        )
        if recheck_raw == ENTRY_KIND_WRITING_DIRECTIVE and not (story_part and len(story_part) >= 24 and not had_bs):
            action = "reclassify_directive"
            final_kind = ENTRY_KIND_WRITING_DIRECTIVE
            if directive_parts:
                clean_summary = "；".join(dict.fromkeys(directive_parts))[:1000]
            else:
                clean_summary = (
                    _extract_clean_directive_text(
                        prefixed_summary,
                        char_name=char_name,
                        identity_profiles=identity_profiles,
                    )
                    or prefixed_summary
                )
        elif story_part and not (recheck_raw == "ooc_chat" and len(story_part) < 16):
            clean_summary = story_part
        elif directive_parts:
            # 原条目没有真实剧情，但包含作者确认的长期写作规则/世界观设定约束（如豁免权设定、有外人在场绝不露馅）
            # 自动剔除附带脑暴提案，并将纯净规则转归为 writing_directive！
            action = "reclassify_directive"
            final_kind = ENTRY_KIND_WRITING_DIRECTIVE
            clean_summary = "；".join(dict.fromkeys(directive_parts))[:1000]
        else:
            action = "drop_ooc"
            clean_summary = ""

    card_non_person = looks_like_non_person_card_title(char_name, clean_summary)

    # 净化原有 entities：剔除剧本卡名、占位用户名、作者名、省略号/标点对白，且必须真实出现在清洗后的正文中（避免已被剥离的“老彪”残留！）
    clean_ents: List[str] = []
    seen_ent: Set[str] = set()
    for ent in orig_ents:
        e = str(ent or "").strip()
        if not _is_valid_entity_term(
            e,
            char_name=char_name,
            user_name=user_name,
            card_is_non_person=card_non_person,
            identity_profiles=identity_profiles,
        ):
            continue
        if final_kind == ENTRY_KIND_STORY and clean_summary and not _contains_any_alias(clean_summary, [e]):
            continue
        if e.lower() not in seen_ent:
            seen_ent.add(e.lower())
            clean_ents.append(e)

    # 净化原有 recallTags：解析前缀，严格剔除孤立空洞动词（线索:失去/获得）及垃圾实体
    clean_tags: List[str] = []
    seen_tag: Set[str] = set()
    for tag in orig_tags:
        t = str(tag or "").strip()
        if not t:
            continue
        prefix = ""
        if ":" in t:
            prefix, core = t.split(":", 1)
        elif "：" in t:
            prefix, core = t.split("：", 1)
        else:
            core = t
        prefix = prefix.strip()
        core = core.strip()
        if prefix == "线索":
            if not _is_valid_clue_phrase(core, identity_profiles=identity_profiles):
                continue
        else:
            if not _is_valid_entity_term(
                core,
                char_name=char_name,
                user_name=user_name,
                card_is_non_person=card_non_person,
                identity_profiles=identity_profiles,
            ):
                continue
            if final_kind == ENTRY_KIND_STORY and clean_summary and not _contains_any_alias(clean_summary, [core]):
                continue
        norm_t = f"{prefix}:{core}" if prefix else core
        if norm_t.lower() not in seen_tag:
            seen_tag.add(norm_t.lower())
            clean_tags.append(norm_t)

    # 对有效剧情条目用新版高质量抽取器补齐人物/组织/地点/物品/语义线索（并确保身份字典 100% 命中）
    if action != "drop_ooc" and final_kind == ENTRY_KIND_STORY and clean_summary:
        fresh_ents, fresh_tags = extract_structured_story_tags(
            clean_summary,
            char_name=char_name,
            user_name=user_name,
            identity_profiles=identity_profiles,
            entity_limit=8,
            tag_limit=10,
        )
        for fe in fresh_ents:
            if fe.lower() not in seen_ent:
                seen_ent.add(fe.lower())
                clean_ents.append(fe)
        for ft in fresh_tags:
            if ft.lower() not in seen_tag:
                seen_tag.add(ft.lower())
                clean_tags.append(ft)
    elif final_kind == ENTRY_KIND_WRITING_DIRECTIVE:
        if action == "reclassify_directive" and clean_title:
            clean_title = re.sub(r"(?:压缩)?剧情纪要", "作者写作约定", clean_title)
        if not any("写作" in t or "约定" in t or "规则" in t for t in clean_tags):
            clean_tags.insert(0, "约定:写作规则")
        clean_tags = clean_tags[:12]

    changed = (
        action != "keep"
        or clean_title != orig_title
        or clean_summary != orig_summary
        or clean_tags != orig_tags
        or clean_ents != orig_ents
        or final_kind != norm_kind
    )
    return {
        "action": action,
        "title": clean_title or orig_title or "剧情纪要",
        "summary": clean_summary if action != "drop_ooc" else "",
        "recallTags": clean_tags[:12],
        "entities": clean_ents[:10],
        "entryKind": final_kind,
        "changed": changed,
    }


def default_custom_tables() -> List[Dict[str, Any]]:
    """三张开箱即用的内置核心结构化记忆表（支持自由增删列、新建自定义表与单行锁定）。"""
    return [
        {
            "id": "tbl_characters",
            "name": "登场人物与关系",
            "description": "记录重要 NPC 与角色的身份、当前位置、对主角态度与最新动态",
            "enabled": True,
            "injectMode": "dynamic",  # static | dynamic
            "updateInterval": 0,  # 0 = 跟随全局 extractInterval
            "maxSendRows": 20,  # 填表时最多发给 AI 的最近行数，0 = 全部
            "columns": [
                {"key": "name", "label": "人物名"},
                {"key": "identity", "label": "身份定位"},
                {"key": "relation", "label": "与主角关系/态度"},
                {"key": "status", "label": "近况与位置"},
            ],
            "rows": [],
        },
        {
            "id": "tbl_items",
            "name": "重要物品与线索",
            "description": "追踪关键道具、信物、证据、资产归属及当前状态",
            "enabled": True,
            "injectMode": "dynamic",
            "updateInterval": 0,
            "maxSendRows": 20,
            "columns": [
                {"key": "item", "label": "物品/线索"},
                {"key": "owner", "label": "持有者/位置"},
                {"key": "detail", "label": "来历与作用"},
                {"key": "state", "label": "状态"},
            ],
            "rows": [],
        },
        {
            "id": "tbl_foreshadowing",
            "name": "未解伏笔与约定",
            "description": "追踪尚未兑现的约定、悬而未决的冲突、长期目标与暗线伏笔",
            "enabled": True,
            "injectMode": "dynamic",
            "updateInterval": 0,
            "maxSendRows": 15,
            "columns": [
                {"key": "topic", "label": "伏笔/约定"},
                {"key": "involved", "label": "关联人物"},
                {"key": "detail", "label": "详情与触发条件"},
                {"key": "progress", "label": "进度"},
            ],
            "rows": [],
        },
    ]


def default_memory_aux_config() -> Dict[str, Any]:
    """用户级记忆辅助模型与向量/重排配置。"""
    return {
        "defaultRecallMode": "hybrid",
        "extractModel": {
            "channelMode": "follow",  # follow | saved | official | custom
            "savedModelId": "",
            "officialModelId": "",
            "baseUrl": "",
            "apiKey": "",
            "model": "",
        },
        "recallModel": {
            "channelMode": "follow",  # follow | same_as_extract | saved | official | custom
            "savedModelId": "",
            "officialModelId": "",
            "baseUrl": "",
            "apiKey": "",
            "model": "",
        },
        "embedding": {
            "enabled": False,
            "baseUrl": "https://api.siliconflow.cn/v1/embeddings",
            "apiKey": "",
            "model": "Qwen/Qwen3-Embedding-8B",
        },
        "rerank": {
            "enabled": False,
            "baseUrl": "https://api.siliconflow.cn/v1/rerank",
            "apiKey": "",
            "model": "Qwen/Qwen3-Reranker-8B",
        },
    }


def _safe_json_loads(raw: Any, fallback: Any) -> Any:
    if isinstance(raw, type(fallback)):
        return copy.deepcopy(raw)
    if isinstance(raw, str) and raw.strip():
        try:
            parsed = json.loads(raw)
            if isinstance(parsed, type(fallback)):
                return parsed
        except Exception:
            pass
    return copy.deepcopy(fallback)


def _clamp_int(val: Any, default: int, lo: int, hi: int) -> int:
    try:
        return max(lo, min(hi, int(val)))
    except (TypeError, ValueError):
        return default


def _clamp_float(val: Any, default: float, lo: float, hi: float) -> float:
    try:
        return max(lo, min(hi, float(val)))
    except (TypeError, ValueError):
        return default


def normalize_memory_aux_config(raw: Any) -> Dict[str, Any]:
    data = _safe_json_loads(raw, {})
    base = default_memory_aux_config()
    mode = str(data.get("defaultRecallMode") or base["defaultRecallMode"]).strip().lower()
    base["defaultRecallMode"] = mode if mode in RECALL_MODES else "hybrid"

    for key, valid_modes in (
        ("extractModel", ("follow", "saved", "official", "custom")),
        ("recallModel", ("follow", "same_as_extract", "saved", "official", "custom")),
    ):
        src = data.get(key) if isinstance(data.get(key), dict) else {}
        cm = str(src.get("channelMode") or base[key]["channelMode"]).strip().lower()
        base[key] = {
            "channelMode": cm if cm in valid_modes else "follow",
            "savedModelId": str(src.get("savedModelId") or "").strip()[:64],
            "officialModelId": str(src.get("officialModelId") or "").strip()[:64],
            "baseUrl": str(src.get("baseUrl") or "").strip().rstrip("/")[:300],
            "apiKey": str(src.get("apiKey") or "").strip()[:300],
            "model": str(src.get("model") or "").strip()[:160],
        }

    for key in ("embedding", "rerank"):
        src = data.get(key) if isinstance(data.get(key), dict) else {}
        base[key] = {
            "enabled": bool(src.get("enabled", False)),
            "baseUrl": str(src.get("baseUrl") or base[key]["baseUrl"]).strip()[:300],
            "apiKey": str(src.get("apiKey") or "").strip()[:300],
            "model": str(src.get("model") or base[key]["model"]).strip()[:160],
        }
    return base


def mask_memory_aux_config(cfg: Dict[str, Any]) -> Dict[str, Any]:
    """下发前端时掩码 API Key，同时保留 hasApiKey 标识便于回显与无损更新。"""
    out = copy.deepcopy(cfg)
    for section in ("extractModel", "recallModel", "embedding", "rerank"):
        node = out.get(section)
        if not isinstance(node, dict):
            continue
        raw_key = str(node.get("apiKey") or "").strip()
        node["hasApiKey"] = bool(raw_key)
        if len(raw_key) > 8:
            node["apiKeyMasked"] = f"{raw_key[:4]}****{raw_key[-4:]}"
        elif raw_key:
            node["apiKeyMasked"] = "****"
        else:
            node["apiKeyMasked"] = ""
        node["apiKey"] = ""
    return out


def merge_memory_aux_config(existing_raw: Any, patch: Dict[str, Any]) -> Dict[str, Any]:
    """合并更新用户辅助配置：前端未重填 apiKey（为空且未显式 clearApiKey）时保留原密钥。"""
    current = normalize_memory_aux_config(existing_raw)
    merged = copy.deepcopy(current)
    if "defaultRecallMode" in patch:
        m = str(patch.get("defaultRecallMode") or "").strip().lower()
        if m in RECALL_MODES:
            merged["defaultRecallMode"] = m
    for section in ("extractModel", "recallModel", "embedding", "rerank"):
        sub = patch.get(section)
        if not isinstance(sub, dict):
            continue
        cur_sub = merged[section]
        for k, v in sub.items():
            if k in ("apiKeyMasked", "hasApiKey", "clearApiKey"):
                continue
            if k == "apiKey":
                if sub.get("clearApiKey") is True:
                    cur_sub["apiKey"] = ""
                elif isinstance(v, str) and v.strip():
                    cur_sub["apiKey"] = v.strip()
            else:
                cur_sub[k] = v
        if sub.get("clearApiKey") is True:
            cur_sub["apiKey"] = ""
    return normalize_memory_aux_config(merged)


def normalize_custom_tables(raw_tables: Any) -> List[Dict[str, Any]]:
    if not isinstance(raw_tables, list) or not raw_tables:
        return default_custom_tables()
    cleaned: List[Dict[str, Any]] = []
    seen_ids: Set[str] = set()
    for idx, tbl in enumerate(raw_tables[:12]):
        if not isinstance(tbl, dict):
            continue
        tid = str(tbl.get("id") or f"tbl_{idx + 1}").strip()[:48]
        if not tid or tid in seen_ids:
            tid = f"tbl_{idx + 1}"
        seen_ids.add(tid)
        name = str(tbl.get("name") or f"自定义表 {idx + 1}").strip()[:60]
        raw_cols = tbl.get("columns")
        cols: List[Dict[str, str]] = []
        seen_ck: Set[str] = set()
        if isinstance(raw_cols, list):
            for cidx, col in enumerate(raw_cols[:10]):
                if isinstance(col, dict):
                    ck = str(col.get("key") or f"col_{cidx + 1}").strip()[:32]
                    cl = str(col.get("label") or ck).strip()[:40]
                else:
                    ck = f"col_{cidx + 1}"
                    cl = str(col).strip()[:40]
                if not ck or ck in seen_ck:
                    continue
                seen_ck.add(ck)
                cols.append({"key": ck, "label": cl or ck})
        if not cols:
            cols = [{"key": "name", "label": "名称"}, {"key": "detail", "label": "内容"}]
        col_keys = [c["key"] for c in cols]
        raw_rows = tbl.get("rows") if isinstance(tbl.get("rows"), list) else []
        rows: List[Dict[str, Any]] = []
        for ridx, row in enumerate(raw_rows[:120]):
            if not isinstance(row, dict):
                continue
            rid = str(row.get("id") or f"r_{tid}_{ridx + 1}").strip()[:48]
            raw_cells = row.get("cells") if isinstance(row.get("cells"), dict) else row
            cells = {
                ck: str(raw_cells.get(ck) or "").strip()[:320]
                for ck in col_keys
            }
            if not any(cells.values()):
                continue
            rows.append(
                {
                    "id": rid,
                    "locked": bool(row.get("locked", False)),
                    "sourceSeq": _clamp_int(row.get("sourceSeq"), 0, 0, 1000000),
                    "cells": cells,
                }
            )
        inject_mode = str(tbl.get("injectMode") or "dynamic").strip().lower()
        if inject_mode not in ("static", "dynamic"):
            inject_mode = "dynamic"
        cleaned.append(
            {
                "id": tid,
                "name": name,
                "description": str(tbl.get("description") or "").strip()[:240],
                "enabled": tbl.get("enabled") is not False,
                "injectMode": inject_mode,
                "updateInterval": _clamp_int(tbl.get("updateInterval"), 0, 0, 20),
                "maxSendRows": _clamp_int(tbl.get("maxSendRows"), 20, 0, 120),
                "columns": cols,
                "rows": rows,
            }
        )
    return cleaned if cleaned else default_custom_tables()


def default_memory_db_config(default_recall_mode: str = "hybrid") -> Dict[str, Any]:
    mode = default_recall_mode if default_recall_mode in RECALL_MODES else "hybrid"
    return {
        # ── 奶·数据库 II 仪表盘核心开关 ──
        "masterEnabled": True,  # 启用数据库接管总开关（关闭时暂停填表与注入但保留全部配置）
        "autoExtract": False,  # 自动更新表格与纪要
        "silentMode": False,  # 静默模式（不再弹窗提示，异常仅写入运行日志）
        "showStatusHud": True,  # 状态悬浮提示/桌宠反馈
        "showRealWorkDetail": False,  # 显示真实工作内容（具体填表名/召回进度）
        "zeroTkMode": False,  # 0TK 占用模式（开启后纪要与状态表尽量零占用原文上下文）
        "streamFill": True,  # 开启辅助模型流式输出
        "plotAdvanceEnabled": True,  # 启用剧情推进（记忆召回）
        # ── 填表模式与存储引擎 ──
        "recallMode": mode,
        "storageEngine": "json",  # json | sqlite（导入带 DDL 模板如 Aphrodite 自动切 sqlite）
        "extractInterval": 2,  # 每 N 轮 AI 回复提取一次
        "skipLatestTurns": 1,  # 跳过最新 N 轮防重 Roll
        "batchTurns": 3,  # 单批最多合并提取轮数
        "contextDepth": 6,  # 填表时参考的上下文楼层深度
        "recallTopK": 20,
        "classicKeepRecent": 15,
        "hybridMinScore": 0.18,
        "hybridMmrLambda": 0.78,
        "crossfireThreshold": 200,
        "crossfireRecentKeep": 50,
        # ── 上下文压缩与导演插件协同 ──
        "compactContextEnabled": False,  # 紧凑上下文压缩模式
        "compactKeepRecentMessages": 10,  # 紧凑模式保留最近完整正文消息条数
        "reservePluginTokens": 0,  # 为导演/沙盒插件预留上下文 Token 空间
        # ── 剧情推进与数据隔离 ──
        "plotAdvancePrompt": "",  # 可选：自定义剧情推进/节奏规划指导词
        "plotAdvanceDepth": 2,
        "isolationTag": "",  # 数据隔离标识（如 Aphrodite -> [ACU-Aphrodite]）
        # ── 数据与表格存储 ──
        "macroSummary": "",
        "lastExtractedSeq": 0,
        "extractTagsInclude": [],  # 可选：仅提取包裹标签内正文（如 ["content", "maintext"]）
        "extractTagsExclude": [],  # 可选：额外排除标签
        "identityProfiles": default_identity_profiles(),  # 玩家手动身份锚定（玩家/NPC/作者/称呼/忽略词）
        "customTables": default_custom_tables(),
        "acuTemplateName": "",  # 当前加载的奶·数据库模板名
        "acuSheets": {},  # 完整 ACU chatSheets v2 字典（含 mate + sheet_*）
        "runtimeLogs": [],  # 最近 80 条运行日志 [{ts, level, stage, message}]
        "lastRecallMeta": {},
    }


def append_memory_runtime_log(
    config: Dict[str, Any],
    *,
    level: str = "info",
    stage: str = "system",
    message: str = "",
) -> None:
    """向会话记忆库运行日志追加一条记录（最多保留最近 80 条，供仪表盘与高级工具展示）。"""
    from datetime import datetime, timezone

    msg = str(message or "").strip()[:500]
    if not msg:
        return
    lv = str(level or "info").strip().lower()
    if lv not in ("info", "warn", "error"):
        lv = "info"
    logs = config.get("runtimeLogs")
    if not isinstance(logs, list):
        logs = []
    logs.append(
        {
            "ts": datetime.now(timezone.utc).isoformat(),
            "level": lv,
            "stage": str(stage or "system")[:32],
            "message": msg,
        }
    )
    config["runtimeLogs"] = logs[-80:]


def normalize_memory_db_config(
    raw: Any,
    *,
    default_recall_mode: str = "hybrid",
) -> Dict[str, Any]:
    from .acu_sheets import is_acu_chat_sheets_json, normalize_acu_chat_sheets

    data = _safe_json_loads(raw, {})
    base = default_memory_db_config(default_recall_mode=default_recall_mode)
    if not data:
        return base
    base["masterEnabled"] = data.get("masterEnabled") is not False
    base["autoExtract"] = bool(data.get("autoExtract", False))
    base["silentMode"] = bool(data.get("silentMode", False))
    base["showStatusHud"] = data.get("showStatusHud") is not False
    base["showRealWorkDetail"] = bool(data.get("showRealWorkDetail", False))
    base["zeroTkMode"] = bool(data.get("zeroTkMode", False))
    base["streamFill"] = data.get("streamFill") is not False
    base["plotAdvanceEnabled"] = data.get("plotAdvanceEnabled") is not False

    mode = str(data.get("recallMode") or base["recallMode"]).strip().lower()
    base["recallMode"] = mode if mode in RECALL_MODES else base["recallMode"]
    eng = str(data.get("storageEngine") or "json").strip().lower()
    base["storageEngine"] = eng if eng in ("json", "sqlite") else "json"
    base["extractInterval"] = _clamp_int(data.get("extractInterval"), 2, 1, 20)
    base["skipLatestTurns"] = _clamp_int(data.get("skipLatestTurns"), 1, 0, 5)
    base["batchTurns"] = _clamp_int(data.get("batchTurns"), 3, 1, 10)
    base["contextDepth"] = _clamp_int(data.get("contextDepth"), 6, 1, 40)
    base["recallTopK"] = _clamp_int(data.get("recallTopK"), 20, 5, 40)
    base["classicKeepRecent"] = _clamp_int(data.get("classicKeepRecent"), 15, 5, 40)
    base["hybridMinScore"] = round(_clamp_float(data.get("hybridMinScore"), 0.18, 0.0, 0.9), 3)
    base["hybridMmrLambda"] = round(_clamp_float(data.get("hybridMmrLambda"), 0.78, 0.2, 1.0), 3)
    base["crossfireThreshold"] = _clamp_int(data.get("crossfireThreshold"), 200, 30, 1000)
    base["crossfireRecentKeep"] = _clamp_int(data.get("crossfireRecentKeep"), 50, 10, 120)
    base["compactContextEnabled"] = bool(data.get("compactContextEnabled", False))
    base["compactKeepRecentMessages"] = _clamp_int(data.get("compactKeepRecentMessages"), 10, 0, 60)
    base["reservePluginTokens"] = _clamp_int(data.get("reservePluginTokens"), 0, 0, 64000)
    base["plotAdvancePrompt"] = str(data.get("plotAdvancePrompt") or "").strip()[:4000]
    base["plotAdvanceDepth"] = _clamp_int(data.get("plotAdvanceDepth"), 2, 0, 10)
    base["isolationTag"] = re.sub(r"[^a-zA-Z0-9_\-\u4e00-\u9fff]", "", str(data.get("isolationTag") or "").strip())[:32]
    base["macroSummary"] = str(data.get("macroSummary") or "").strip()[:8000]
    base["lastExtractedSeq"] = _clamp_int(data.get("lastExtractedSeq"), 0, 0, 10000000)
    base["acuTemplateName"] = str(data.get("acuTemplateName") or "").strip()[:120]

    for tag_key in ("extractTagsInclude", "extractTagsExclude"):
        raw_tags = data.get(tag_key)
        if isinstance(raw_tags, str):
            raw_tags = [x.strip() for x in raw_tags.replace("，", ",").split(",")]
        if isinstance(raw_tags, list):
            base[tag_key] = [
                re.sub(r"[^a-zA-Z0-9_\-\u4e00-\u9fff]", "", str(t or "").strip())[:32]
                for t in raw_tags[:12]
                if str(t or "").strip()
            ]
    base["identityProfiles"] = normalize_identity_profiles(data.get("identityProfiles"))
    base["customTables"] = normalize_custom_tables(data.get("customTables"))
    raw_acu = data.get("acuSheets")
    if isinstance(raw_acu, dict) and is_acu_chat_sheets_json(raw_acu):
        base["acuSheets"] = normalize_acu_chat_sheets(raw_acu)
    raw_logs = data.get("runtimeLogs")
    if isinstance(raw_logs, list):
        clean_logs = []
        for item in raw_logs[-80:]:
            if isinstance(item, dict) and item.get("message"):
                clean_logs.append(
                    {
                        "ts": str(item.get("ts") or "")[:40],
                        "level": str(item.get("level") or "info")[:12],
                        "stage": str(item.get("stage") or "system")[:32],
                        "message": str(item.get("message") or "")[:500],
                    }
                )
        base["runtimeLogs"] = clean_logs
    if isinstance(data.get("lastRecallMeta"), dict):
        base["lastRecallMeta"] = copy.deepcopy(data["lastRecallMeta"])
    return base


def clean_story_text_for_extraction(
    text: str,
    *,
    include_tags: Sequence[str] = (),
    exclude_tags: Sequence[str] = (),
) -> str:
    """提纯对话正文：默认剥离思维链、状态栏与系统块；可选按标签提取/排除。"""
    cleaned = str(text or "")
    cleaned = _THINK_RE.sub("", cleaned)
    cleaned = _UNCLOSED_THINK_RE.sub("", cleaned)
    cleaned = _NOISE_TAG_RE.sub("", cleaned)

    for tag in exclude_tags:
        safe_tag = re.escape(str(tag or "").strip())
        if safe_tag:
            cleaned = re.sub(
                rf"<{safe_tag}\b[^>]*>[\s\S]*?</{safe_tag}\s*>",
                "",
                cleaned,
                flags=re.IGNORECASE,
            )

    if include_tags:
        extracted_parts: List[str] = []
        for tag in include_tags:
            safe_tag = re.escape(str(tag or "").strip())
            if not safe_tag:
                continue
            for m in re.finditer(
                rf"<{safe_tag}\b[^>]*>([\s\S]*?)</{safe_tag}\s*>",
                cleaned,
                flags=re.IGNORECASE,
            ):
                part = m.group(1).strip()
                if part:
                    extracted_parts.append(part)
        if extracted_parts:
            cleaned = "\n".join(extracted_parts)

    cleaned = _HTML_TAG_RE.sub(" ", cleaned)
    cleaned = re.sub(r"\n{3,}", "\n\n", cleaned).strip()
    return cleaned


def _extract_terms(text: str) -> Counter:
    """中英混合词元提取（英文词 + 中文单字/双字/三字 n-gram），用于 BM25 与实体/概念重叠。"""
    counts: Counter = Counter()
    for token in _TERM_RE.findall(str(text or "").lower()):
        if token.isascii():
            counts[token] += 1
        else:
            n = len(token)
            if n == 1:
                counts[token] += 1
            else:
                if n <= 6:
                    counts[token] += 1
                for i in range(n - 1):
                    counts[token[i : i + 2]] += 1
                if n >= 3:
                    for i in range(n - 2):
                        counts[token[i : i + 3]] += 1
    return counts


def _normalize_tag_list(raw: Any, limit: int = 16) -> List[str]:
    if isinstance(raw, str):
        try:
            parsed = json.loads(raw)
            raw = parsed if isinstance(parsed, list) else [x.strip() for x in raw.replace("，", ",").split(",")]
        except Exception:
            raw = [x.strip() for x in raw.replace("，", ",").split(",")]
    if not isinstance(raw, list):
        return []
    out: List[str] = []
    seen: Set[str] = set()
    for item in raw:
        s = str(item or "").strip()[:48]
        if s and s.lower() not in seen:
            seen.add(s.lower())
            out.append(s)
        if len(out) >= limit:
            break
    return out


def serialize_memory_entry(row: Any) -> Dict[str, Any]:
    """将 ChatMemoryEntry ORM 对象或字典统一序列化为结构化字典。"""
    if isinstance(row, dict):
        return {
            "id": str(row.get("id") or ""),
            "worldlineId": str(row.get("worldlineId") or row.get("worldline_id") or "wl_main"),
            "entryIndex": int(row.get("entryIndex") or row.get("entry_index") or 1),
            "sourceStartSeq": int(row.get("sourceStartSeq") or row.get("source_start_seq") or 0),
            "sourceEndSeq": int(row.get("sourceEndSeq") or row.get("source_end_seq") or 0),
            "title": str(row.get("title") or "剧情纪要").strip()[:160],
            "summary": str(row.get("summary") or "").strip(),
            "entryKind": normalize_entry_kind(row.get("entryKind") or row.get("entry_kind")),
            "recallTags": _normalize_tag_list(row.get("recallTags") or row.get("recall_tags_json") or []),
            "entities": _normalize_tag_list(row.get("entities") or row.get("entities_json") or []),
            "importance": _clamp_int(row.get("importance"), 3, 1, 5),
            "locked": bool(row.get("locked", False)),
            "archivedInMacro": bool(row.get("archivedInMacro", row.get("archived_in_macro", False))),
            "hasEmbedding": bool(row.get("hasEmbedding") or row.get("embedding_json")),
            "embeddingModel": str(row.get("embeddingModel") or row.get("embedding_model") or ""),
        }
    return {
        "id": row.id,
        "worldlineId": row.worldline_id or "wl_main",
        "entryIndex": int(row.entry_index or 1),
        "sourceStartSeq": int(row.source_start_seq or 0),
        "sourceEndSeq": int(row.source_end_seq or 0),
        "title": (row.title or "剧情纪要").strip(),
        "summary": (row.summary or "").strip(),
        "entryKind": normalize_entry_kind(getattr(row, "entry_kind", ENTRY_KIND_STORY)),
        "recallTags": _normalize_tag_list(row.recall_tags_json),
        "entities": _normalize_tag_list(row.entities_json),
        "importance": _clamp_int(row.importance, 3, 1, 5),
        "locked": bool(row.locked),
        "archivedInMacro": bool(row.archived_in_macro),
        "hasEmbedding": bool((row.embedding_json or "").strip()),
        "embeddingModel": row.embedding_model or "",
        "updatedAt": row.updated_at.isoformat() if getattr(row, "updated_at", None) else "",
    }


def _strip_tag_prefix(tag: str) -> str:
    """将「人物:卡蜜拉」「地点：钟楼」拆出纯核心词「卡蜜拉」「钟楼」。"""
    cleaned = str(tag or "").strip()
    if ":" in cleaned:
        cleaned = cleaned.split(":", 1)[1].strip()
    elif "：" in cleaned:
        cleaned = cleaned.split("：", 1)[1].strip()
    return cleaned


def _jaccard_terms(a: Set[str], b: Set[str]) -> float:
    if not a or not b:
        return 0.0
    inter = len(a & b)
    if inter == 0:
        return 0.0
    return inter / float(len(a | b))


def recall_entries_hybrid(
    entries: List[Dict[str, Any]],
    query_text: str,
    *,
    top_k: int = 20,
    min_score: float = 0.18,
    mmr_lambda: float = 0.78,
) -> Tuple[List[Dict[str, Any]], List[Dict[str, Any]]]:
    """混合算法召回（纯本地零 API 费用）：
    5 路融合打分：
      1) 实体精确/子串命中（entities + 去掉前缀的 recallTags）
      2) BM25/IDF 词面检索（title + summary + recallTags）
      3) 概念/线索标签匹配（recallTags 整体与词元重叠）
      4) 事件共现图谱 1 跳扩散（与高分直击纪要共享核心实体/线索的因果关联纪要自动提权）
      5) 重要度(1~5) + 温和时效先验
    经相关性最低门槛过滤 + MMR 多样性去重后，返回按时间序排列的选中纪要及打分明细。
    """
    valid = [e for e in entries if (e.get("summary") or "").strip()]
    if not valid:
        return [], []
    if len(valid) <= top_k:
        ordered = sorted(valid, key=lambda x: (x.get("entryIndex", 0), x.get("sourceEndSeq", 0)))
        hits = [
            {
                "id": e["id"],
                "entryIndex": e["entryIndex"],
                "title": e["title"],
                "score": 1.0,
                "reason": "纪要总数未超上限，全部保留",
            }
            for e in ordered
        ]
        return ordered, hits

    query_lower = str(query_text or "").lower()
    q_terms = _extract_terms(query_lower)
    q_term_set = set(q_terms.keys())
    n_docs = len(valid)

    doc_terms_list: List[Counter] = []
    doc_term_sets: List[Set[str]] = []
    doc_entities: List[Set[str]] = []
    doc_tags: List[List[str]] = []
    df: Counter = Counter()

    for e in valid:
        tags = _normalize_tag_list(e.get("recallTags") or [])
        ents = _normalize_tag_list(e.get("entities") or [])
        tag_cores = [_strip_tag_prefix(t) for t in tags]
        ent_set = {x.lower() for x in [*ents, *tag_cores] if len(x.strip()) >= 2}
        full_text = f"{e.get('title', '')} {e.get('summary', '')} {' '.join(tags)} {' '.join(ents)}"
        t_counts = _extract_terms(full_text)
        t_set = set(t_counts.keys())
        doc_terms_list.append(t_counts)
        doc_term_sets.append(t_set)
        doc_entities.append(ent_set)
        doc_tags.append(tags)
        for t in t_set:
            df[t] += 1

    avgdl = max(1.0, sum(sum(c.values()) for c in doc_terms_list) / float(n_docs))
    k1, b = 1.4, 0.75

    raw_bm25: List[float] = []
    entity_scores: List[float] = []
    concept_scores: List[float] = []
    prior_scores: List[float] = []

    for i, e in enumerate(valid):
        t_counts = doc_terms_list[i]
        dl = max(1, sum(t_counts.values()))
        # 1) BM25
        bm25 = 0.0
        for qt in q_term_set:
            tf = t_counts.get(qt, 0)
            if tf <= 0:
                continue
            idf = math.log(1.0 + (n_docs - df[qt] + 0.5) / (df[qt] + 0.5))
            bm25 += idf * (tf * (k1 + 1.0)) / (tf + k1 * (1.0 - b + b * dl / avgdl))
        raw_bm25.append(bm25)

        # 2) 实体精确命中
        ents = doc_entities[i]
        ent_hit = 0.0
        if ents and query_lower:
            hits_cnt = sum(1 for ent in ents if ent in query_lower)
            if hits_cnt > 0:
                ent_hit = min(1.0, 0.55 + 0.22 * (hits_cnt - 1))
        entity_scores.append(ent_hit)

        # 3) 召回标签概念重叠
        tags = doc_tags[i]
        c_score = 0.0
        if tags and q_term_set:
            tag_hits = 0.0
            for t in tags:
                core = _strip_tag_prefix(t).lower()
                if core and len(core) >= 2 and core in query_lower:
                    tag_hits += 1.0
                else:
                    tt = set(_extract_terms(core).keys())
                    if tt and (tt & q_term_set):
                        tag_hits += 0.5 * (len(tt & q_term_set) / float(len(tt)))
            c_score = min(1.0, tag_hits / max(1.0, min(3.0, len(tags) * 0.6)))
        concept_scores.append(c_score)

        # 4) 重要度 (1~5) + 温和时效先验
        imp = _clamp_int(e.get("importance"), 3, 1, 5) / 5.0
        recency = (i + 1) / float(n_docs)
        prior_scores.append(0.65 * imp + 0.35 * recency)

    max_bm25 = max(raw_bm25) if raw_bm25 else 0.0
    bm25_norm = [x / max_bm25 if max_bm25 > 0 else 0.0 for x in raw_bm25]

    # 基础相关性分（不含图谱扩散）
    base_rel: List[float] = [
        0.34 * entity_scores[i]
        + 0.32 * bm25_norm[i]
        + 0.22 * concept_scores[i]
        + 0.12 * prior_scores[i]
        for i in range(n_docs)
    ]

    # 5) 事件共现图谱 1 跳扩散：共享核心实体的关联事件获得因果扩散加权
    entity_to_docs: Dict[str, List[int]] = {}
    for i, ents in enumerate(doc_entities):
        for ent in ents:
            entity_to_docs.setdefault(ent, []).append(i)

    graph_boost = [0.0] * n_docs
    # 取基础分最高的种子节点向外扩散
    seed_order = sorted(range(n_docs), key=lambda idx: base_rel[idx], reverse=True)[: min(8, n_docs)]
    for seed in seed_order:
        seed_score = base_rel[seed]
        if seed_score < 0.22:
            continue
        for ent in doc_entities[seed]:
            neighbors = entity_to_docs.get(ent, [])
            # 过于高频的泛化词（如主角名出现在 >75% 纪要中）降低扩散权重防止刷屏
            if len(neighbors) > max(4, int(n_docs * 0.75)):
                continue
            for nb in neighbors:
                if nb == seed:
                    continue
                boost = seed_score * 0.36 / math.sqrt(max(1, len(neighbors) - 1))
                if boost > graph_boost[nb]:
                    graph_boost[nb] = boost

    final_scores = [min(1.0, base_rel[i] + graph_boost[i]) for i in range(n_docs)]

    # 相关性门槛过滤（若全部被筛掉则保底取最高分的若干条 + 最新 3 条避免失忆）
    candidate_indices = [i for i in range(n_docs) if final_scores[i] >= min_score]
    if len(candidate_indices) < min(4, n_docs):
        fallback_order = sorted(range(n_docs), key=lambda i: final_scores[i], reverse=True)
        candidate_indices = sorted(set(fallback_order[: min(top_k, max(6, top_k // 2))] + list(range(max(0, n_docs - 3), n_docs))))

    # MMR 多样性去重选择 Top-K
    selected_indices: List[int] = []
    remaining = set(candidate_indices)
    while remaining and len(selected_indices) < top_k:
        best_idx = -1
        best_mmr = -1e9
        for idx in remaining:
            rel = final_scores[idx]
            if not selected_indices:
                mmr_val = rel
            else:
                max_sim = max(
                    _jaccard_terms(doc_term_sets[idx], doc_term_sets[s])
                    for s in selected_indices
                )
                mmr_val = mmr_lambda * rel - (1.0 - mmr_lambda) * max_sim
            if mmr_val > best_mmr:
                best_mmr = mmr_val
                best_idx = idx
        if best_idx < 0:
            break
        selected_indices.append(best_idx)
        remaining.remove(best_idx)

    # 输出给正文模型前按剧情时间线（entryIndex）恢复先后顺序，确保因果通顺
    selected_indices.sort(key=lambda idx: (valid[idx].get("entryIndex", 0), valid[idx].get("sourceEndSeq", 0)))
    selected_entries = [valid[i] for i in selected_indices]
    hit_details = [
        {
            "id": valid[i]["id"],
            "entryIndex": valid[i]["entryIndex"],
            "title": valid[i]["title"],
            "score": round(final_scores[i], 3),
            "entity": round(entity_scores[i], 2),
            "bm25": round(bm25_norm[i], 2),
            "graph": round(graph_boost[i], 2),
            "reason": (
                "图谱因果扩散" if graph_boost[i] >= 0.12 and entity_scores[i] < 0.2
                else "实体+标签高相关" if entity_scores[i] >= 0.5
                else "多路混合召回"
            ),
        }
        for i in selected_indices
    ]
    return selected_entries, hit_details


def recall_entries_classic(
    entries: List[Dict[str, Any]],
    *,
    macro_summary: str = "",
    keep_recent: int = 15,
) -> Tuple[str, List[Dict[str, Any]], List[Dict[str, Any]]]:
    """经典表格模式（大小总结）：大总结 + 最近 keep_recent 条未归并纪要。"""
    valid = [e for e in entries if (e.get("summary") or "").strip()]
    unarchived = [e for e in valid if not e.get("archivedInMacro")]
    source = unarchived if unarchived else valid
    ordered = sorted(source, key=lambda x: (x.get("entryIndex", 0), x.get("sourceEndSeq", 0)))
    recent = ordered[-keep_recent:] if len(ordered) > keep_recent else ordered
    hits = [
        {
            "id": e["id"],
            "entryIndex": e["entryIndex"],
            "title": e["title"],
            "score": 1.0,
            "reason": "经典模式最近纪要",
        }
        for e in recent
    ]
    return macro_summary.strip(), recent, hits


def cosine_similarity(vec_a: Sequence[float], vec_b: Sequence[float]) -> float:
    if not vec_a or not vec_b or len(vec_a) != len(vec_b):
        return 0.0
    dot = 0.0
    na = 0.0
    nb = 0.0
    for a, b in zip(vec_a, vec_b):
        fa = float(a)
        fb = float(b)
        dot += fa * fb
        na += fa * fa
        nb += fb * fb
    denom = math.sqrt(na) * math.sqrt(nb)
    return dot / denom if denom > 1e-12 else 0.0


def format_writing_directives_for_prompt(
    directives: Sequence[Dict[str, Any]],
    *,
    max_chars: int = 2400,
) -> str:
    """将「与作者/导演商定的长期写作约定」独立渲染为规则块（持续生效，绝不混入已发生剧情时间线）。"""
    valid = [
        d
        for d in directives
        if normalize_entry_kind(d.get("entryKind")) == ENTRY_KIND_WRITING_DIRECTIVE
        and str(d.get("summary") or "").strip()
    ]
    if not valid:
        return ""
    ordered = sorted(valid, key=lambda x: (int(x.get("entryIndex") or 0), int(x.get("sourceEndSeq") or 0)))
    lines: List[str] = []
    used = 0
    for idx_i, d in enumerate(ordered, start=1):
        title = str(d.get("title") or "写作约定").strip()
        summary = str(d.get("summary") or "").strip()
        line = f"- [约定#{idx_i} · {title}] {summary}"
        if used + len(line) > max_chars and lines:
            break
        lines.append(line)
        used += len(line) + 1
    if not lines:
        return ""
    return (
        "【与作者/导演商定的长期写作约定（持续生效 · 属于创作规范而非已发生剧情，后续写作务必严格遵守）】\n"
        + "\n".join(lines)
    )


def format_memory_entries_for_prompt(
    entries: List[Dict[str, Any]],
    *,
    macro_summary: str = "",
    mode_label: str = "混合算法召回",
) -> str:
    """格式化纪要文本供正文模型注入：自动严格隐藏 recallTags，绝不污染正文上下文。"""
    sections: List[str] = []
    if macro_summary.strip():
        sections.append(f"【远期剧情大总结】\n{macro_summary.strip()}")
    if entries:
        lines: List[str] = []
        for e in entries:
            if normalize_entry_kind(e.get("entryKind")) == ENTRY_KIND_WRITING_DIRECTIVE:
                continue
            idx = e.get("entryIndex", 0)
            title = str(e.get("title") or "剧情纪要").strip()
            summary = str(e.get("summary") or "").strip()
            if not summary:
                continue
            seq_s = int(e.get("sourceStartSeq") or 0)
            seq_e = int(e.get("sourceEndSeq") or 0)
            span = f" (L{seq_s}-{seq_e})" if seq_s > 0 and seq_e >= seq_s else ""
            lines.append(f"- [#{idx}{span} {title}] {summary}")
        if lines:
            sections.append(f"【剧情纪要记忆（{mode_label} · 共 {len(lines)} 条）】\n" + "\n".join(lines))
    return "\n\n".join(sections)


def format_custom_tables_for_prompt(
    tables: List[Dict[str, Any]],
    *,
    inject_mode: str = "dynamic",
) -> str:
    """将自定义结构化记忆表渲染为紧凑 Markdown 表格块（按 static/dynamic 区分，保护 KV-Cache）。"""
    blocks: List[str] = []
    for tbl in tables:
        if not isinstance(tbl, dict) or tbl.get("enabled") is False:
            continue
        if str(tbl.get("injectMode") or "dynamic") != inject_mode:
            continue
        rows = tbl.get("rows") or []
        cols = tbl.get("columns") or []
        if not rows or not cols:
            continue
        name = str(tbl.get("name") or "记忆表").strip()
        col_headers = " | ".join(str(c.get("label") or c.get("key") or "") for c in cols)
        lines = [f"### {name}", f"| {col_headers} |", "| " + " | ".join("---" for _ in cols) + " |"]
        for row in rows:
            cells = row.get("cells") if isinstance(row.get("cells"), dict) else {}
            vals = [str(cells.get(c["key"]) or "-").replace("|", "/").replace("\n", " ") for c in cols]
            lines.append("| " + " | ".join(vals) + " |")
        blocks.append("\n".join(lines))
    if not blocks:
        return ""
    return "【结构化剧情档案表】\n" + "\n\n".join(blocks)


def build_extraction_prompt(
    *,
    char_name: str,
    user_name: str,
    dialogue_slice: List[Dict[str, Any]],
    existing_entries: List[Dict[str, Any]],
    custom_tables: List[Dict[str, Any]],
    include_recall_tags: bool = True,
    include_tags: Sequence[str] = (),
    exclude_tags: Sequence[str] = (),
    identity_profiles: Optional[Dict[str, Any]] = None,
) -> List[Dict[str, str]]:
    """构造后台填表 AI 的结构化提取 Prompt（一次性产出剧情纪要/写作约定三态分流 + 召回标签 + 多维表更新）。"""
    prof = normalize_identity_profiles(identity_profiles)
    convo_lines: List[str] = []
    if prof["playerAliases"]:
        clean_user_label = f"玩家输入(角色:{prof['playerAliases'][0]})"
    elif user_name and not is_placeholder_user_name(user_name):
        clean_user_label = f"玩家输入({user_name})"
    else:
        clean_user_label = "玩家输入"
    for item in dialogue_slice:
        role_label = clean_user_label if item.get("role") == "user" else "AI输出"
        seq = item.get("seq", 0)
        body = clean_story_text_for_extraction(
            item.get("content", ""),
            include_tags=include_tags,
            exclude_tags=exclude_tags,
        )
        if body:
            convo_lines.append(f"[楼层#{seq} · {role_label}]：\n{body[:1600]}")

    recent_story = [e for e in existing_entries if normalize_entry_kind(e.get("entryKind")) == ENTRY_KIND_STORY]
    recent_directives = [
        e for e in existing_entries if normalize_entry_kind(e.get("entryKind")) == ENTRY_KIND_WRITING_DIRECTIVE
    ]
    recent_entries_text = "\n".join(
        f"- #{e['entryIndex']} [{e['title']}] {e['summary'][:160]}"
        for e in recent_story[-8:]
    ) or "（尚无历史剧情纪要）"
    recent_directives_text = "\n".join(
        f"- #{e['entryIndex']} [{e['title']}] {e['summary'][:160]}"
        for e in recent_directives[-6:]
    ) or "（尚无已记录的作者写作约定）"

    table_specs: List[str] = []
    for tbl in custom_tables:
        if tbl.get("enabled") is False:
            continue
        max_rows = int(tbl.get("maxSendRows") or 0)
        rows = tbl.get("rows") or []
        shown = rows[-max_rows:] if max_rows > 0 and len(rows) > max_rows else rows
        col_desc = ", ".join(f"{c['key']}({c['label']})" for c in tbl.get("columns", []))
        row_json = json.dumps(
            [{"id": r["id"], "locked": bool(r.get("locked")), "cells": r.get("cells", {})} for r in shown],
            ensure_ascii=False,
        )
        truncated_note = f"（共 {len(rows)} 行，仅展示最后 {len(shown)} 行）" if len(shown) < len(rows) else ""
        table_specs.append(
            f"- 表ID `{tbl['id']}`《{tbl['name']}》{truncated_note}：列 [{col_desc}]；现有行：{row_json}"
        )

    tag_rule = (
        '"recallTags": ["人物:xxx", "地点:xxx", "组织:xxx", "物品:xxx", "线索:具体动宾短语"], '
        '"entities": ["正文真实出场人物/地点/组织/物品名"], '
        if include_recall_tags
        else '"recallTags": [], "entities": ["正文真实出场人物或核心专有名词"], '
    )

    card_hint = (
        f"当前角色卡标题为「{char_name}」。注意：卡片标题经常是剧本名、场景名、活动名或世界观合集名"
        "（例如「VTB拍卖会」「末世求生」），并非故事中具体说话或行动的人物！"
        if char_name
        else "请注意从正文中准确识别故事里的真实出场人物姓名。"
    )
    identity_block = format_identity_profiles_for_prompt(prof, char_name=char_name)
    identity_section = f"\n{identity_block}\n" if identity_block else "\n"

    system_msg = (
        "你是墨屿酒馆的后台「剧情记忆数据库填表引擎」。请严格根据新增对话，提炼客观事实，绝不杜撰、不续写剧情。\n"
        f"{card_hint}{identity_section}"
        "请只输出一个合法 JSON 对象（不要输出除 JSON 外的多余解释），结构如下：\n"
        "{\n"
        '  "entries": [\n'
        "    {\n"
        '      "entryKind": "story 或 writing_directive",\n'
        '      "title": "6~18字事件或约定短标题",\n'
        '      "summary": "60~180字精炼内容",\n'
        f"      {tag_rule}"
        '      "importance": 3\n'
        "    }\n"
        "  ],\n"
        '  "tableUpdates": {\n'
        '    "表ID": {\n'
        '      "upsert": [{"id": "已有行id或留空新建", "cells": {"列key": "新值"}}],\n'
        '      "deleteIds": ["确实已失效且未锁定的旧行id"]\n'
        "    }\n"
        "  },\n"
        '  "skippedReason": "若本批包含被忽略的纯场外作者讨论/脑暴草案/元叙事勘误，在此简述原因，否则留空字符串"\n'
        "}\n"
        "必须严格遵守以下六条铁律：\n"
        "1. 【严禁以卡代人】绝对禁止把角色卡标题（如剧本名/场景名）、无意义账号名或场外作者名当作故事人物名、"
        "机械发言人前缀（绝不要写「卡片名: ...」）或填入人物表/entities/recallTags。\n"
        "2. 【元叙事勘误、作者复盘与场外脑暴必须彻底剥离】若某几楼或某条消息包含作者/导演视角旁白（如 OOC、称呼 Master、谈论上轮正文/下轮替换/吃书勘误、复盘“这次咱记住XX设定了”、列举 `1. **【...】** - **剧情线**：` 或“或者A或者B认识的某个…/利用…当诱饵”等尚未实际发生的假设提案），"
        "严禁将元叙事、未被采用脑暴方案或已被作废替换的旧名字记入剧情纪要与表格！若同一条消息后半段有真实发生的剧情正文，仅提取后半段真实剧情；若整批均为纯场外讨论，必须输出 `\"entries\": [], \"tableUpdates\": {}`。\n"
        "3. 【作者写作规定与确认的铁律必须独立入库】无论是玩家直接下达的写作规定，还是作者以编号清单复述确认的长期创作铁律/世界观设定约束（例如 `1. **有外人在场绝不露馅**：无论是后面…还是以后…只要…就绝对不会…`、`豁免权设定：绝不让国内普通人干违背设定的事`），"
        "都必须单独提取为 `\"entryKind\": \"writing_directive\"`（importance 4~5），绝不可混入已发生剧情（`story`）或未采用脑暴方案！\n"
        "4. 【高价值标签规范】recallTags 必须具体有语义（如 `人物:阿鬼`、`组织:七星娱乐`、`地点:三号冷库`、`物品:加密硬盘`、`线索:看管新货`）；"
        "严禁输出孤立空泛动词（如 `线索:失去`、`线索:获得`、`线索:身份`），严禁把带标点或省略号的口语对白放进 entities（如 `我明白了……`、`管事的，人带过来了。`）。\n"
        "5. 【已发生剧情正常提取】故事世界内真正发生的行动、对话、因果、关系变化、物品得失与伏笔，使用 `\"entryKind\": \"story\"`，importance 为 1~5 整数。\n"
        "6. locked=true 的表格行严禁修改或删除；无实质变动的表可省略。"
    )
    user_msg = (
        f"【最近已有剧情纪要参考】\n{recent_entries_text}\n\n"
        f"【已记录的作者写作约定参考】\n{recent_directives_text}\n\n"
        f"【当前结构化表格】\n" + ("\n".join(table_specs) if table_specs else "（无启用表）") + "\n\n"
        f"【本次待提取的新增对话】\n" + "\n".join(convo_lines)
    )
    return [{"role": "system", "content": system_msg}, {"role": "user", "content": user_msg}]


def build_llm_logic_recall_prompt(
    *,
    candidates: List[Dict[str, Any]],
    user_input: str,
    recent_dialogue: str,
    top_k: int = 20,
) -> List[Dict[str, str]]:
    """构造 LLM 逻辑召回 / 交火二阶段精选 Prompt：只发送编码目录，不发送长正文。"""
    catalog_lines = [
        f"#{e['entryIndex']} [{e['title']}] {e['summary'][:120]}"
        for e in candidates
    ]
    sys_msg = (
        "你是剧情记忆逻辑召回引擎。请根据用户本轮发言与上轮剧情上下文，"
        "从下方纪要编码目录中挑选出对续写本轮剧情最有因果价值、人物关系依据、物品线索或未解伏笔关联的纪要。\n"
        f"最多选择 {top_k} 条。仅输出合法 JSON："
        '{"selectedIndices": [1, 5, 12], "reason": "简短说明挑选依据"}'
    )
    user_msg = (
        f"【上轮剧情上下文】\n{recent_dialogue[:1600]}\n\n"
        f"【本轮用户输入】\n{user_input[:1000]}\n\n"
        f"【纪要编码目录（共 {len(catalog_lines)} 条）】\n" + "\n".join(catalog_lines)
    )
    return [{"role": "system", "content": sys_msg}, {"role": "user", "content": user_msg}]


def build_tag_backfill_prompt(
    entries: List[Dict[str, Any]],
    *,
    identity_profiles: Optional[Dict[str, Any]] = None,
    char_name: str = "",
) -> List[Dict[str, str]]:
    """旧对话切入混合算法模式时，仅基于已有纪要行数据批量补齐缺失的 recallTags 与 entities。"""
    lines = [
        f"#{e['entryIndex']} [{e['title']}] {e['summary']}"
        for e in entries
    ]
    id_block = format_identity_profiles_for_prompt(identity_profiles, char_name=char_name)
    id_note = f"\n{id_block}\n" if id_block else "\n"
    sys_msg = (
        "请为下方每条剧情纪要生成用于本地检索的高质量「召回标签(recallTags)」与「核心实体(entities)」。"
        f"{id_note}"
        "严禁将剧本卡名、作者名、带省略号或标点的口语台词放进 entities；严禁输出孤立动词作为线索（如 线索:失去、线索:获得），线索必须是具体动宾短语。\n"
        "仅输出合法 JSON："
        '{"items": [{"entryIndex": 1, "recallTags": ["人物:xxx", "地点:xxx", "组织:xxx", "物品:xxx", "线索:具体短语"], "entities": ["xxx"]}]}'
    )
    return [{"role": "system", "content": sys_msg}, {"role": "user", "content": "\n".join(lines)}]


def build_macro_summary_prompt(existing_macro: str, entries: List[Dict[str, Any]]) -> List[Dict[str, str]]:
    """经典表格模式：将较早纪要压缩归并进大总结。"""
    lines = [f"#{e['entryIndex']} [{e['title']}] {e['summary']}" for e in entries]
    sys_msg = (
        "你是剧情大总结编纂器。请将已有远期大总结与待归档的旧纪要合并为一段条理清晰的中文大总结（限 1200 字以内），"
        "完整保留主线推进、关键人物关系变化、重要道具归属与未解伏笔。直接输出大总结文本，不要客套。"
    )
    user_msg = f"【已有大总结】\n{existing_macro or '（无）'}\n\n【待归档旧纪要】\n" + "\n".join(lines)
    return [{"role": "system", "content": sys_msg}, {"role": "user", "content": user_msg}]


def extract_json_object_from_llm(raw_text: str) -> Optional[Dict[str, Any]]:
    """从模型输出中稳健剥离思维链与 Markdown 代码块并解析首个 JSON 对象。"""
    cleaned = _THINK_RE.sub("", str(raw_text or ""))
    cleaned = _UNCLOSED_THINK_RE.sub("", cleaned).strip()
    if not cleaned:
        return None
    for candidate in [
        *(m.group(1).strip() for m in _JSON_FENCE_RE.finditer(cleaned)),
        cleaned,
    ]:
        if not candidate:
            continue
        try:
            obj = json.loads(candidate)
            if isinstance(obj, dict):
                return obj
        except Exception:
            pass
        start = candidate.find("{")
        end = candidate.rfind("}")
        if start != -1 and end > start:
            try:
                obj = json.loads(candidate[start : end + 1])
                if isinstance(obj, dict):
                    return obj
            except Exception:
                pass
    return None


def apply_table_updates(
    custom_tables: List[Dict[str, Any]],
    table_updates: Dict[str, Any],
    *,
    source_seq: int = 0,
) -> List[Dict[str, Any]]:
    """将填表 AI 输出的增量更新安全合入多维表，严格保护 locked=True 行不被篡改或删除。"""
    tables = normalize_custom_tables(custom_tables)
    if not isinstance(table_updates, dict):
        return tables
    by_id = {t["id"]: t for t in tables}
    by_name = {t["name"]: t for t in tables}

    for key, patch in table_updates.items():
        if not isinstance(patch, dict):
            continue
        tbl = by_id.get(str(key)) or by_name.get(str(key))
        if tbl is None or tbl.get("enabled") is False:
            continue
        col_keys = [c["key"] for c in tbl["columns"]]
        rows: List[Dict[str, Any]] = tbl["rows"]
        row_map = {r["id"]: r for r in rows}

        delete_ids = {str(x).strip() for x in (patch.get("deleteIds") or []) if str(x).strip()}
        if delete_ids:
            rows[:] = [r for r in rows if r["id"] not in delete_ids or r.get("locked")]
            row_map = {r["id"]: r for r in rows}

        upserts = patch.get("upsert") if isinstance(patch.get("upsert"), list) else []
        first_col = col_keys[0] if col_keys else ""
        for item in upserts[:25]:
            if not isinstance(item, dict):
                continue
            raw_cells = item.get("cells") if isinstance(item.get("cells"), dict) else item
            new_cells = {ck: str(raw_cells.get(ck) or "").strip()[:320] for ck in col_keys}
            if not any(new_cells.values()):
                continue
            rid = str(item.get("id") or "").strip()
            target = row_map.get(rid) if rid else None
            # 若未带 id 但首列主键（如人物名/物品名）同名，自动归并避免重复行
            if target is None and first_col and new_cells.get(first_col):
                pk_val = new_cells[first_col].lower()
                target = next(
                    (r for r in rows if str(r.get("cells", {}).get(first_col) or "").strip().lower() == pk_val),
                    None,
                )
            if target is not None:
                if target.get("locked"):
                    continue
                for ck, val in new_cells.items():
                    if val:
                        target["cells"][ck] = val
                if source_seq > 0:
                    target["sourceSeq"] = source_seq
            else:
                new_id = f"r_{tbl['id']}_{len(rows) + 1}_{source_seq}"
                rec = {
                    "id": new_id[:48],
                    "locked": False,
                    "sourceSeq": source_seq,
                    "cells": new_cells,
                }
                rows.append(rec)
                row_map[rec["id"]] = rec
        if len(rows) > 120:
            locked_rows = [r for r in rows if r.get("locked")]
            unlocked_rows = [r for r in rows if not r.get("locked")]
            keep_n = max(0, 120 - len(locked_rows))
            rows[:] = locked_rows + unlocked_rows[-keep_n:]
    return tables


def build_offline_heuristic_entries(
    dialogue_slice: List[Dict[str, Any]],
    *,
    char_name: str,
    user_name: str,
    include_tags: Sequence[str] = (),
    exclude_tags: Sequence[str] = (),
    identity_profiles: Optional[Dict[str, Any]] = None,
) -> List[Dict[str, Any]]:
    """无 LLM 辅助模型或网络离线时的三态本地提取兜底：
    - 结合玩家「身份锚定字典」，精准区分玩家角色、NPC、场外作者与忽略噪音词；
    - 实际剧情轮（story）：先做句子级元叙事勘误剥离，再提炼高信息量事实句与高质量 人物/组织/地点/物品/语义线索标签；
    - 纯场外作者讨论/脑暴草案（ooc_chat）：直接跳过，绝不写入剧情纪要；
    - 长期写作约定（writing_directive）：独立提取玩家下达的写作规范，标记 entryKind='writing_directive' 持久化生效。
    """
    prof = normalize_identity_profiles(identity_profiles)
    cleaned_raw: List[Dict[str, Any]] = []
    for item in dialogue_slice:
        seq = int(item.get("seq") or 0)
        role = str(item.get("role") or "")
        body = clean_story_text_for_extraction(
            item.get("content", ""),
            include_tags=include_tags,
            exclude_tags=exclude_tags,
        )
        if body:
            cleaned_raw.append({"seq": seq, "role": role, "content": body})
    if not cleaned_raw:
        return []

    story_msgs: List[Tuple[int, str, str]] = []
    directive_turns: List[Tuple[int, int, str]] = []

    i = 0
    n = len(cleaned_raw)
    while i < n:
        cur = cleaned_raw[i]
        if cur["role"] == "user" and i + 1 < n and cleaned_raw[i + 1]["role"] == "assistant":
            nxt = cleaned_raw[i + 1]
            kind = classify_meta_dialogue_turn(
                cur["content"],
                nxt["content"],
                char_name=char_name,
                identity_profiles=prof,
            )
            if kind == ENTRY_KIND_WRITING_DIRECTIVE:
                u_rule_txt = _extract_clean_directive_text(
                    cur["content"],
                    char_name=char_name,
                    identity_profiles=prof,
                )
                _sa, a_rules, _ = split_text_into_story_and_directives(
                    nxt["content"],
                    char_name=char_name,
                    user_name=user_name,
                    identity_profiles=prof,
                )
                # 若 AI 明确复述了详细规则条款而玩家发言偏简短笼统（如“就按刚才说的记下来”），优先采信详细条款！
                if a_rules and (not u_rule_txt or len(u_rule_txt) <= 18 or not _META_WRITING_TARGET_RE.search(u_rule_txt)):
                    for r_txt in a_rules:
                        directive_turns.append((cur["seq"], nxt["seq"], r_txt))
                else:
                    if u_rule_txt:
                        directive_turns.append((cur["seq"], nxt["seq"], u_rule_txt))
                    for r_txt in a_rules:
                        if r_txt not in (u_rule_txt or ""):
                            directive_turns.append((cur["seq"], nxt["seq"], r_txt))
            elif kind == ENTRY_KIND_STORY:
                clean_u, u_rules, _ = split_text_into_story_and_directives(
                    cur["content"],
                    char_name=char_name,
                    user_name=user_name,
                    identity_profiles=prof,
                )
                clean_a, a_rules, _ = split_text_into_story_and_directives(
                    nxt["content"],
                    char_name=char_name,
                    user_name=user_name,
                    identity_profiles=prof,
                )
                for r_txt in (*u_rules, *a_rules):
                    directive_turns.append((cur["seq"], nxt["seq"], r_txt))
                if clean_u and clean_a:
                    story_msgs.append((cur["seq"], "user", clean_u))
                    story_msgs.append((nxt["seq"], "assistant", clean_a))
                elif clean_a:
                    story_msgs.append((nxt["seq"], "assistant", clean_a))
                elif clean_u and not a_rules:
                    story_msgs.append((cur["seq"], "user", clean_u))
            # ooc_chat 直接跳过
            i += 2
            continue

        # 孤立消息处理
        if cur["role"] == "user":
            kind = classify_meta_dialogue_turn(
                cur["content"],
                "",
                char_name=char_name,
                identity_profiles=prof,
            )
        else:
            kind = classify_meta_dialogue_turn(
                "",
                cur["content"],
                char_name=char_name,
                identity_profiles=prof,
            )
        if kind == ENTRY_KIND_WRITING_DIRECTIVE:
            rule_txt = _extract_clean_directive_text(
                cur["content"],
                char_name=char_name,
                identity_profiles=prof,
            )
            if rule_txt:
                directive_turns.append((cur["seq"], cur["seq"], rule_txt))
        elif kind == ENTRY_KIND_STORY:
            clean_body, c_rules, _ = split_text_into_story_and_directives(
                cur["content"],
                char_name=char_name,
                user_name=user_name,
                identity_profiles=prof,
            )
            for r_txt in c_rules:
                directive_turns.append((cur["seq"], cur["seq"], r_txt))
            if clean_body:
                story_msgs.append((cur["seq"], cur["role"], clean_body))
        i += 1

    results: List[Dict[str, Any]] = []
    preferred_player_name = (
        prof["playerAliases"][0]
        if prof["playerAliases"]
        else (user_name if user_name and not is_placeholder_user_name(user_name) else "")
    )

    # 1) 生成实际发生的剧情纪要（仅当存在真实剧情轮时）
    if story_msgs:
        scored_sents: List[Tuple[int, int, str, str]] = []
        for order_idx, (seq, role, body) in enumerate(story_msgs):
            plain_body = _MD_DECOR_RE.sub(r"\1", body)
            for sent in _SENTENCE_SPLIT_RE.findall(plain_body):
                s = re.sub(r"^\s*[-*•]+\s*", "", sent.strip())
                s = _strip_card_speaker_prefix(s, char_name)
                if not s or is_meta_narrative_sentence(s, identity_profiles=prof):
                    continue
                if 6 <= len(s) <= 180:
                    fact_hits = len(_FACT_HINT_RE.findall(s)) + len(_CLUE_PHRASE_RE.findall(s))
                    action_bonus = 2 if _PERSON_ACTION_RE.search(s) else 0
                    known_bonus = 2 if _contains_any_alias(s, [*prof["playerAliases"], *prof["npcAliases"]]) else 0
                    quote_bonus = 1 if ("「" in s or "“" in s or "『" in s) else 0
                    scored_sents.append((fact_hits * 3 + action_bonus + known_bonus + quote_bonus, order_idx, role, s))

        if not scored_sents:
            first_s = _strip_card_speaker_prefix(_MD_DECOR_RE.sub(r"\1", story_msgs[0][2]), char_name)[:160]
            summary_text = first_s
        else:
            top = sorted(scored_sents, key=lambda x: (x[0], -x[1]), reverse=True)[:4]
            top.sort(key=lambda x: x[1])
            parts: List[str] = []
            for _, _, role, s in top:
                if role == "user":
                    if preferred_player_name and preferred_player_name not in s:
                        parts.append(f"{preferred_player_name}：{s}")
                    else:
                        parts.append(s)
                else:
                    # 绝不机械拼接 f"{char_name}："！保留正文真实人物主语
                    parts.append(s)
            summary_text = " ".join(parts)[:420]

        if summary_text.strip():
            seq_start = story_msgs[0][0]
            seq_end = story_msgs[-1][0]
            all_story_body = " ".join(b for _, _, b in story_msgs)
            entities, tags = extract_structured_story_tags(
                all_story_body,
                char_name=char_name,
                user_name=user_name,
                identity_profiles=prof,
                entity_limit=8,
                tag_limit=10,
            )
            title = f"L{seq_start}-L{seq_end} 压缩剧情纪要" if seq_start else "压缩剧情纪要"
            results.append(
                {
                    "entryKind": ENTRY_KIND_STORY,
                    "sourceStartSeq": seq_start,
                    "sourceEndSeq": seq_end,
                    "title": title[:160],
                    "summary": summary_text,
                    "recallTags": tags,
                    "entities": entities,
                    "importance": 3,
                }
            )

    # 2) 生成作者写作约定条目（合并同批内连续的写作规范，独立入库）
    if directive_turns:
        d_start = directive_turns[0][0]
        d_end = directive_turns[-1][1]
        merged_rules = "；".join(dict.fromkeys(r for _, _, r in directive_turns))[:420]
        rule_entities = extract_clean_entities_from_story(
            merged_rules,
            char_name=char_name,
            user_name=user_name,
            identity_profiles=prof,
            limit=4,
        )
        d_tags = _normalize_tag_list(["约定:写作规则", *(f"关联:{e}" for e in rule_entities)], limit=8)
        d_title = f"L{d_start}-L{d_end} 作者写作约定" if d_start else "作者写作约定"
        results.append(
            {
                "entryKind": ENTRY_KIND_WRITING_DIRECTIVE,
                "sourceStartSeq": d_start,
                "sourceEndSeq": d_end,
                "title": d_title[:160],
                "summary": merged_rules,
                "recallTags": d_tags,
                "entities": rule_entities,
                "importance": 5,
            }
        )

    return results


def build_offline_heuristic_entry(
    dialogue_slice: List[Dict[str, Any]],
    *,
    char_name: str,
    user_name: str,
    include_tags: Sequence[str] = (),
    exclude_tags: Sequence[str] = (),
    identity_profiles: Optional[Dict[str, Any]] = None,
) -> Optional[Dict[str, Any]]:
    """向后兼容单条本地兜底接口：返回三态本地提取的首条结果（若全为纯场外讨论则返回 None）。"""
    items = build_offline_heuristic_entries(
        dialogue_slice,
        char_name=char_name,
        user_name=user_name,
        include_tags=include_tags,
        exclude_tags=exclude_tags,
        identity_profiles=identity_profiles,
    )
    return items[0] if items else None


def export_memory_checkpoint(
    *,
    chat_id: str,
    character_name: str,
    worldline_id: str,
    config: Dict[str, Any],
    entries: List[Dict[str, Any]],
) -> Dict[str, Any]:
    """导出完整记忆快照（Checkpoint），用于换卡、重开对话或跨会话无损数据搬家。"""
    return {
        "format": "moyu_tavern_memory_checkpoint_v1",
        "sourceChatId": chat_id,
        "characterName": character_name,
        "worldlineId": worldline_id,
        "config": {
            k: v
            for k, v in config.items()
            if k not in ("lastRecallMeta",)
        },
        "entries": [
            {
                "entryIndex": e["entryIndex"],
                "sourceStartSeq": e["sourceStartSeq"],
                "sourceEndSeq": e["sourceEndSeq"],
                "title": e["title"],
                "summary": e["summary"],
                "entryKind": normalize_entry_kind(e.get("entryKind")),
                "recallTags": e["recallTags"],
                "entities": e["entities"],
                "importance": e["importance"],
                "locked": e["locked"],
                "archivedInMacro": e["archivedInMacro"],
            }
            for e in entries
        ],
    }
