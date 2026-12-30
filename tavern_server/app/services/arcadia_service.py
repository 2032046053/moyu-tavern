"""墨屿酒馆原生「阿卡狄亚终端」（Arcadia Terminal · 深度对齐 QingyuanSTUDIO/ArcadiaItemWorkshop-v2）核心服务层。

核心能力：
1. 上游 GitHub 仓库实时追踪与热更新（自动拉取 QingyuanSTUDIO/ArcadiaItemWorkshop-v2 main 分支的
   package.json 版本号、workshop-vocabulary.json 词库与 resident-entries.js 常驻条目，支持 raw + jsDelivr 双通道与离线基线兜底）；
2. 会话级 7 大 RPG 模块持久化与规范化（人物/物品/阿卡狄亚网络/任务/世界/档案/工具），并支持编译注入酒馆正文提示词；
3. 原生全功能「阿卡狄亚网络」：主线道具目录、创意工坊多维筛选、赞踩、收录兑换权快照、狄隆余额与作者收益流水、
   任务领奖与跨聊天 E~SSS 成就称号系统、万界频道（账号/角色/匿名三身份实时交流）、私人道具与草稿归档；
4. AI 编辑引擎：直接复用酒馆已有连接（无需额外配置），支持从最新剧情一键同步状态或按自然语言指令增删改物品/人物/世界/任务；
5. 可选外接任意官方/自建 ArcadiaItemWorkshop-v2 服务端（通过后端免 CORS 安全透传，100% 协议互通）。
"""

from __future__ import annotations

import asyncio
import copy
from datetime import datetime, timezone
import hashlib
import ipaddress
import json
import re
import socket
import time
from typing import Any, Dict, List, Optional, Tuple
import uuid

import httpx
from sqlalchemy import desc, or_, select
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session
from urllib.parse import quote, unquote, urlparse

from ..core.database import SessionLocal
from ..engine.memory_vault import extract_json_object_from_llm
from ..engine.plugin_engine import validate_public_https_url
from ..models.entities import (
    ArcadiaArchiveRecord,
    ArcadiaChannelMessage,
    ArcadiaUserAccount,
    ArcadiaWorkshopEntry,
    ArcadiaWorkshopInteraction,
    Character,
    ChatMessageEntity,
    ChatSession,
    User,
    UserWorldbookDownload,
    WorldbookPackage,
)
from ..engine.memory_vault import is_placeholder_user_name
from ..services.arcadia_hydration import (
    _canonical_person_key,
    _looks_incomplete_or_broken_text,
    _looks_like_non_person_concept_or_object,
    apply_quest_reward_effects_to_state,
    clean_card_generator_noise,
    hydrate_arcadia_state_from_database,
    infer_quest_from_task_hall,
    is_non_person_card,
    is_plausible_person_name,
    normalize_character_record,
    normalize_quest_record,
    normalize_world_record,
    resolve_protagonist_name,
)
from ..services.llm_client import format_llm_user_error, stream_llm_completion
from ..services.plugin_sandbox_extras import (
    _get_wb_import_lock,
    load_session_native_memory_bundle,
    resolve_sandbox_llm_target,
    sanitize_upstream_error_text,
)
from ..services.wallet_holds import release_hold, reserve
from ..workers.generation_hub import OfficialModelSnapshot, generation_hub

ARCADIA_UPSTREAM_REPO = "QingyuanSTUDIO/ArcadiaItemWorkshop-v2"
ARCADIA_UPSTREAM_URL = f"https://github.com/{ARCADIA_UPSTREAM_REPO}"
ARCADIA_BASELINE_VERSION = "2.24.0"

ARCADIA_QUALITIES: List[str] = [
    "普通",
    "精良",
    "非凡",
    "稀有",
    "史诗",
    "传说",
    "神话",
    "禁忌",
]

ARCADIA_QUEST_RANKS: List[str] = ["E", "D", "C", "B", "A", "S", "SS", "SSS"]

# 内置基线：直接同步自 QingyuanSTUDIO/ArcadiaItemWorkshop-v2 (v2.24.0) server/src/workshop-vocabulary.json
BASELINE_VOCABULARY: Dict[str, Any] = {
    "revision": 1,
    "itemTypeFilter": True,
    "types": {
        "道具": ["工具", "容器", "钥匙", "凭证", "书籍", "电子设备", "交通工具", "生活用品", "特殊道具", "其他道具"],
        "装备": ["头饰", "上装", "下装", "连衣装", "外套", "内衣", "内裤", "手套", "袜子", "鞋履", "披风", "全身装", "其他装备"],
        "饰品": ["项链", "吊坠", "耳饰", "戒指", "手镯", "脚链", "胸针", "腰饰", "发饰", "环饰", "其他饰品"],
        "武器": ["近战武器", "远程武器", "魔法武器", "特殊武器", "其他武器"],
        "消耗品": ["食物", "饮品", "药剂", "丹药", "卷轴", "符箓", "补给品", "其他消耗品"],
        "材料": ["矿石", "金属", "木材", "植物", "宝石", "织物", "生物材料", "能量材料", "其他材料"],
        "纪念品": ["信物", "礼物", "遗物", "收藏品", "奖章", "艺术品", "其他纪念品"],
        "改造": ["身体改造", "机械改造", "生物改造", "魔法改造", "精神改造", "其他改造"],
        "纹身": ["普通纹身", "魔法纹身", "契约印记", "诅咒印记", "祝福印记", "其他印记"],
        "生物": ["宠物", "坐骑", "使魔", "召唤物", "伴生生物", "其他生物"],
        "特殊": ["技能", "能力", "血统", "天赋", "身份", "契约", "系统权限", "其他特殊物品"],
    },
    "tagGroups": {
        "物品": ["道具", "装备", "饰品", "消耗品", "材料", "纪念品", "改造", "纹身", "生物", "药品", "武器", "服饰", "情趣用品"],
        "用途": ["恢复", "增益", "防护", "感知", "移动", "收纳", "探索", "交流", "辅助", "战斗", "生产", "召唤"],
        "特性": ["魔法", "科技", "机械", "炼金", "仙术", "自然", "元素", "精神", "记忆", "情感", "契约", "诅咒"],
        "题材": ["奇幻", "仙侠", "科幻", "现代", "古代", "末日", "日常", "收藏"],
    },
}

# 内置基线：直接同步自 server/src/resident-entries.js
BASELINE_RESIDENT_ENTRIES: List[Dict[str, Any]] = [
    {
        "id": "intro",
        "name": "阿卡狄亚终端 · 简介",
        "enabled": True,
        "order": 110,
        "revision": 1,
        "content": (
            "阿卡狄亚终端连接不同世界的旅人。旅人可以完成委托赚取狄隆，在万界交易中心收录兑换权，"
            "再从兑换中心取得实物。狄隆与当地货币分别结算。目录、兑换权和物品设定不代表当前持有，"
            "实物与穿戴状态以本世界剧情及记录为准。"
        ),
    },
    {
        "id": "slots",
        "name": "装备分类 · 栏位占位",
        "enabled": False,
        "order": 109,
        "revision": 1,
        "content": (
            "外层：头部、上装、胸衣、手臂、手部、腰部、下装、内裤、袜子、鞋履、饰品、全身、主手、副手\n"
            "私密：头部、颈部、胸部、躯干、左臂、右臂、私处、后庭、左腿、右腿、全身\n"
            "其他：无具体部位"
        ),
    },
]

_UPSTREAM_SYNC_TTL_SEC = 6 * 3600.0
_UPSTREAM_FAIL_BACKOFF_SEC = 300.0
_UPSTREAM_MAX_BYTES = 5 * 1024 * 1024
_UPSTREAM_LOCK = asyncio.Lock()
_UPSTREAM_STATE: Dict[str, Any] = {
    "repo": ARCADIA_UPSTREAM_REPO,
    "repoUrl": ARCADIA_UPSTREAM_URL,
    "version": ARCADIA_BASELINE_VERSION,
    "baselineVersion": ARCADIA_BASELINE_VERSION,
    "lastSyncAt": "",
    "lastSyncMono": 0.0,
    "nextRetryMono": 0.0,
    "source": "builtin_baseline",
    "syncError": "",
    "vocabulary": copy.deepcopy(BASELINE_VOCABULARY),
    "residentEntries": copy.deepcopy(BASELINE_RESIDENT_ENTRIES),
    "announcement": {
        "version": ARCADIA_BASELINE_VERSION,
        "title": "版本更新 · 已实时追踪上游 ArcadiaItemWorkshop-v2",
        "body": (
            "墨屿酒馆原生集成阿卡狄亚终端（协议实时跟随 QingyuanSTUDIO/ArcadiaItemWorkshop-v2）。\n"
            "支持 7 大终端模块（人物/物品/阿卡狄亚网络/任务/世界/档案/工具）、万界频道三身份交流、"
            "11 大分类词库与 arcadia-item v2 物品包编译，并支持 AI 编辑直连酒馆模型。"
        ),
    },
}

# 内置精选主线道具（首次启动自动播种，玩家可直接免费/狄隆兑换进入背包）
_DEFAULT_SEED_ITEMS: List[Dict[str, Any]] = [
    {
        "id": "main.echo-stone",
        "name": "回音石",
        "product_category": "道具",
        "item_type": "工具",
        "quality": "非凡",
        "tags": ["魔法", "记忆", "探索"],
        "redeem_price": 12,
        "world_name": "浮岛群星",
        "summary": "一枚温润的星辉留声石，可录下沿途的声音与话语并随时回放。",
        "effects": [
            "声纹留存：握在掌心默念即可录制最长 10 分钟的环境音或人声。",
            "清澈回放：轻敲两下石面，原音重现并附带微弱暖光。",
        ],
        "lore_usage": "握在手心录音，轻敲两次回放。",
        "lore_scenarios": "记录旅途誓言、保存秘密线索或留住重要之人的声音。",
        "lore_ai": "描述回放时需注明声音来源与当时情绪质感。",
        "unit": "枚",
    },
    {
        "id": "main.dimensional-pouch",
        "name": "折光空间锦囊",
        "product_category": "道具",
        "item_type": "容器",
        "quality": "稀有",
        "tags": ["魔法", "收纳", "奇幻"],
        "redeem_price": 80,
        "world_name": "圣罗兰蒂",
        "summary": "外观仅巴掌大的暗纹丝绒小袋，内部折叠着三立方米恒温静止空间。",
        "effects": [
            "恒温保鲜：放入其中的食物、花束与药剂不会腐败变质。",
            "无重承载：无论收纳多少物品，锦囊对外重量恒定为 50 克。",
        ],
        "lore_usage": "拉开金丝束口并默想所需物品，对应物件会自行浮现于袋口。",
        "lore_scenarios": "日常出行收纳贵重凭证、备换衣物与旅途补给。",
        "lore_ai": "仅持有者本人或获得授权者可顺利取出内部物品。",
        "unit": "只",
    },
    {
        "id": "main.separation-ring",
        "name": "分离环",
        "product_category": "道具",
        "item_type": "工具",
        "quality": "传说",
        "tags": ["魔法", "科技", "奇幻", "契约"],
        "redeem_price": 320,
        "world_name": "阿卡狄亚秘库",
        "summary": "一套成对共鸣的幽蓝空间折跃环，内壁可自适应贴合肌肤并构筑无损空间断面。",
        "effects": [
            "空间无损截断：启动后于环面形成稳定空间门，无痛且维持完整机能循环。",
            "感官同步回传：默认模式下两端子环保持神经与触感实时互联，可随时一键切换静音模式。",
            "跨空间隧道对接：两枚对应子环间维持稳定折叠通道，距离上限覆盖整座城区。",
        ],
        "lore_usage": "佩戴后轻触环体外侧感应键启动或关闭空间连接。",
        "lore_scenarios": "奇幻/超现实剧本中的高阶空间机关道具。",
        "lore_ai": "使用该道具时需严格尊重角色设定与剧情边界，描述幽蓝微光与空间折叠细节。",
        "unit": "件",
    },
    {
        "id": "main.traveler-seal",
        "name": "阿卡狄亚旅者印信",
        "product_category": "纪念品",
        "item_type": "信物",
        "quality": "史诗",
        "tags": ["契约", "交流", "收藏"],
        "redeem_price": 0,
        "world_name": "万界枢纽",
        "summary": "每一位接入阿卡狄亚终端的旅人均可免费领取的身份纹章，可在异世界证明万界行商身份。",
        "effects": [
            "身份铭刻：印面随佩戴者佩戴的阿卡狄亚称号实时变化徽记。",
            "免费传讯：在万界频道中亮出徽记可获得同好旅伴辨识。",
        ],
        "lore_usage": "贴身佩戴或出示给其他接入终端的旅人。",
        "lore_scenarios": "开局身份证明、异世界行商谈判凭证。",
        "lore_ai": "属于非消耗身份信物，不可被普通手段伪造。",
        "unit": "枚",
    },
]

_TITLE_CATALOG: List[Dict[str, Any]] = [
    {"id": "traveler", "name": "万界旅者", "desc": "接入阿卡狄亚终端即可佩戴的基础旅人称号", "cond": "default"},
    {"id": "chatter", "name": "星海传讯官", "desc": "在万界频道累计公开发言 3 次", "cond": "chat>=3"},
    {"id": "crafter", "name": "工坊见习匠师", "desc": "在阿卡狄亚工坊上传 1 件作品", "cond": "works>=1"},
    {"id": "merchant", "name": "万界行商", "desc": "累计收录或兑换 2 件工坊道具", "cond": "collected>=2"},
    {"id": "hunter", "name": "委托猎手", "desc": "累计完成并领取 1 次任务奖励", "cond": "quests>=1"},
    {"id": "legend", "name": "阿卡狄亚缔造者", "desc": "累计作品获赞 5 次或完成 5 次任务", "cond": "legend"},
]


def _now() -> datetime:
    return datetime.now(timezone.utc)


def _format_relative_active(dt: Optional[datetime]) -> str:
    if dt is None:
        return "刚刚活跃"
    if dt.tzinfo is None:
        dt = dt.replace(tzinfo=timezone.utc)
    delta = max(0.0, (_now() - dt).total_seconds())
    if delta < 90:
        return "刚刚活跃"
    if delta < 3600:
        return f"{int(delta // 60)}分钟前活跃"
    if delta < 86400:
        return f"{int(delta // 3600)}小时前活跃"
    if delta < 7 * 86400:
        return f"{int(delta // 86400)}天前活跃"
    return "一周前活跃"


# ─────────────────────── 1. 上游 GitHub 仓库实时同步引擎 ───────────────────────


def _safe_int(val: Any, default: int = 0, lo: Optional[int] = None, hi: Optional[int] = None) -> int:
    """容错解析 AI 或外部状态 JSON 中的整数（兼容 "300金币" / 浮点数 / None，绝不抛 ValueError）。"""
    if val is None or isinstance(val, bool):
        n = default
    elif isinstance(val, (int, float)):
        n = int(val)
    else:
        s = str(val).strip()
        m = re.search(r"-?\d+", s)
        if m:
            try:
                n = int(m.group(0))
            except Exception:
                n = default
        else:
            n = default
    if lo is not None:
        n = max(lo, n)
    if hi is not None:
        n = min(hi, n)
    return n


def _parse_resident_entries_from_js(js_text: str) -> Optional[List[Dict[str, Any]]]:
    """从上游 server/src/resident-entries.js 温和提取默认常驻条目（兼容转义单引号并限长防膨胀）。"""
    if not js_text:
        return None
    matches = re.findall(
        r"insert\.run\(\{\s*id:\s*'((?:\\'|[^'])+)'\s*,\s*name:\s*'((?:\\'|[^'])+)'\s*,\s*enabled:\s*(\d)\s*,\s*order:\s*(\d+)\s*,\s*content:\s*'((?:\\'|[^'])+)'\s*\}\)",
        js_text,
        re.DOTALL,
    )
    if not matches:
        return None
    out: List[Dict[str, Any]] = []
    for eid, name, enabled, order_s, content_raw in matches[:16]:
        content = content_raw.replace("\\n", "\n").replace("\\'", "'").replace("\\\\", "\\")[:2400]
        out.append(
            {
                "id": eid.replace("\\'", "'").strip()[:64],
                "name": name.replace("\\'", "'").strip()[:80],
                "enabled": enabled == "1",
                "order": _safe_int(order_s, 100, 0, 9999),
                "revision": 1,
                "content": content,
            }
        )
    return out if out else None


async def _fetch_limited_text(client: httpx.AsyncClient, url: str) -> Tuple[int, str]:
    """兼容常规测试桩 AsyncClient.get(...) 与生产限长校验的拉取辅助。"""
    resp = await client.get(url)
    code = int(getattr(resp, "status_code", 0) or 0)
    if code != 200:
        return code, ""
    raw_content = getattr(resp, "content", None)
    if isinstance(raw_content, (bytes, bytearray)) and len(raw_content) > _UPSTREAM_MAX_BYTES:
        raise ValueError("上游文件超出 5MB 安全限制")
    text = getattr(resp, "text", None)
    if isinstance(text, str) and text:
        if len(text.encode("utf-8", errors="ignore")) > _UPSTREAM_MAX_BYTES:
            raise ValueError("上游文本超出 5MB 安全限制")
        return code, text
    try:
        j = resp.json()
        return code, json.dumps(j, ensure_ascii=False)
    except Exception:
        return code, ""


async def sync_arcadia_upstream(*, force: bool = False) -> Dict[str, Any]:
    """实时追踪并同步 GitHub 上游 QingyuanSTUDIO/ArcadiaItemWorkshop-v2（raw + jsDelivr 双通道免限流）。"""
    now_mono = time.monotonic()
    if not force:
        if now_mono < float(_UPSTREAM_STATE.get("nextRetryMono") or 0.0):
            return get_arcadia_upstream_snapshot()
        if _UPSTREAM_STATE["lastSyncMono"] > 0 and (now_mono - _UPSTREAM_STATE["lastSyncMono"]) < _UPSTREAM_SYNC_TTL_SEC:
            return get_arcadia_upstream_snapshot()

    async with _UPSTREAM_LOCK:
        now2 = time.monotonic()
        if not force:
            if now2 < float(_UPSTREAM_STATE.get("nextRetryMono") or 0.0):
                return get_arcadia_upstream_snapshot()
            if _UPSTREAM_STATE["lastSyncMono"] > 0 and (now2 - _UPSTREAM_STATE["lastSyncMono"]) < _UPSTREAM_SYNC_TTL_SEC:
                return get_arcadia_upstream_snapshot()

        mirrors = [
            f"https://raw.githubusercontent.com/{ARCADIA_UPSTREAM_REPO}/main",
            f"https://cdn.jsdelivr.net/gh/{ARCADIA_UPSTREAM_REPO}@main",
        ]
        pkg_json: Optional[Dict[str, Any]] = None
        vocab_json: Optional[Dict[str, Any]] = None
        resident_js: str = ""
        used_source = ""
        last_err = ""

        async with httpx.AsyncClient(
            timeout=httpx.Timeout(10.0, connect=5.0),
            follow_redirects=False,
            headers={"User-Agent": "MoyuTavern-ArcadiaSync/1.0"},
        ) as client:
            for base in mirrors:
                try:
                    if pkg_json is None:
                        c_pkg, t_pkg = await _fetch_limited_text(client, f"{base}/server/package.json")
                        if c_pkg != 200 or not t_pkg:
                            last_err = f"package.json HTTP {c_pkg}"
                            continue
                        pkg_json = json.loads(t_pkg)
                        used_source = "github_raw" if "raw.githubusercontent.com" in base else "jsdelivr_mirror"
                    if vocab_json is None:
                        c_voc, t_voc = await _fetch_limited_text(client, f"{base}/server/src/workshop-vocabulary.json")
                        if c_voc == 200 and t_voc:
                            vocab_json = json.loads(t_voc)
                    if not resident_js:
                        c_res, t_res = await _fetch_limited_text(client, f"{base}/server/src/resident-entries.js")
                        if c_res == 200 and t_res:
                            resident_js = t_res
                    if pkg_json is not None and vocab_json is not None:
                        break
                except Exception as exc:
                    last_err = sanitize_upstream_error_text(exc, max_len=140)

        if isinstance(pkg_json, dict) and pkg_json.get("version"):
            new_ver = str(pkg_json["version"]).strip()[:32]
            _UPSTREAM_STATE["version"] = new_ver
            _UPSTREAM_STATE["source"] = used_source
            _UPSTREAM_STATE["syncError"] = ""
            _UPSTREAM_STATE["lastSyncAt"] = _now().isoformat()
            _UPSTREAM_STATE["lastSyncMono"] = time.monotonic()
            _UPSTREAM_STATE["nextRetryMono"] = 0.0

            if isinstance(vocab_json, dict) and isinstance(vocab_json.get("types"), dict) and isinstance(vocab_json.get("tagGroups"), dict):
                prev_voc = _UPSTREAM_STATE["vocabulary"]
                changed = (
                    prev_voc.get("types") != vocab_json["types"]
                    or prev_voc.get("tagGroups") != vocab_json["tagGroups"]
                )
                next_rev = int(prev_voc.get("revision") or 1) + (1 if changed else 0)
                _UPSTREAM_STATE["vocabulary"] = {
                    "revision": next_rev,
                    "itemTypeFilter": True,
                    "types": vocab_json["types"],
                    "tagGroups": vocab_json["tagGroups"],
                }

            parsed_res = _parse_resident_entries_from_js(resident_js)
            if parsed_res:
                _UPSTREAM_STATE["residentEntries"] = parsed_res

            _UPSTREAM_STATE["announcement"] = {
                "version": new_ver,
                "title": f"已实时同步上游 ArcadiaItemWorkshop-v2 {new_ver}",
                "body": (
                    f"已自动同步上游仓库 {ARCADIA_UPSTREAM_REPO}（当前版本 v{new_ver}，词库含 "
                    f"{len(_UPSTREAM_STATE['vocabulary']['types'])} 大商品分类与 "
                    f"{len(_UPSTREAM_STATE['vocabulary']['tagGroups'])} 组标签）。\n"
                    "所有物品包、万界频道、兑换权、常驻条目与任务成就协议均与上游保持实时一致。"
                ),
            }
        else:
            _UPSTREAM_STATE["syncError"] = f"上游同步暂不可用，已使用内置 v{ARCADIA_BASELINE_VERSION} 基线（{last_err or '网络超时'}）"
            _UPSTREAM_STATE["nextRetryMono"] = time.monotonic() + _UPSTREAM_FAIL_BACKOFF_SEC

    return get_arcadia_upstream_snapshot()


def get_arcadia_upstream_snapshot() -> Dict[str, Any]:
    return {
        "repo": _UPSTREAM_STATE["repo"],
        "repoUrl": _UPSTREAM_STATE["repoUrl"],
        "version": _UPSTREAM_STATE["version"],
        "baselineVersion": _UPSTREAM_STATE["baselineVersion"],
        "lastSyncAt": _UPSTREAM_STATE["lastSyncAt"],
        "source": _UPSTREAM_STATE["source"],
        "syncError": _UPSTREAM_STATE["syncError"],
        "vocabulary": copy.deepcopy(_UPSTREAM_STATE["vocabulary"]),
        "residentEntries": copy.deepcopy(_UPSTREAM_STATE["residentEntries"]),
        "announcement": copy.deepcopy(_UPSTREAM_STATE["announcement"]),
        "qualities": list(ARCADIA_QUALITIES),
        "questRanks": list(ARCADIA_QUEST_RANKS),
    }


# ─────────────────────── 2. 账户、种子数据与称号计算 ───────────────────────


def _build_v2_item_package(
    *,
    item_id: str,
    name: str,
    category: str,
    item_type: str,
    quality: str,
    tags: List[str],
    point_price: int,
    redeem_price: int,
    world_name: str,
    author_name: str,
    summary: str,
    effects: List[str],
    unit: str = "件",
    quantity: int = 1,
    slot: str = "",
    lore_usage: str = "",
    lore_scenarios: str = "",
    lore_safety: str = "",
    lore_ai: str = "",
    keywords: Optional[List[str]] = None,
    revision: int = 1,
) -> Dict[str, Any]:
    clean_kw = [str(k).strip()[:40] for k in (keywords or [name, item_type]) if str(k).strip() and not str(k).strip().startswith("/")][:12]
    clean_eff = [str(e).strip()[:220] for e in effects if str(e).strip()][:12]
    return {
        "format": "arcadia-item",
        "version": 2,
        "meta": {
            "id": item_id,
            "revision": revision,
            "author": author_name,
            "world": world_name or "阿卡狄亚",
            "category": category or "道具",
            "tags": tags[:20],
            "point_price": max(0, int(point_price or 0)),
            "redeem_price": max(0, int(redeem_price or 0)),
        },
        "item": {
            "item_name": name,
            "item_type": item_type or "特殊道具",
            "quantity": max(1, min(9999, int(quantity or 1))),
            "unit": (unit or "件")[:12],
            "quality": quality if quality in ARCADIA_QUALITIES else "普通",
            "slot": slot[:32],
            "effect": clean_eff,
        },
        "lore": {
            "keywords": clean_kw,
            "mechanism_usage": lore_usage[:1850],
            "scenarios": lore_scenarios[:800],
            "safety_override": lore_safety[:800],
            "ai_directive": lore_ai[:1000],
        },
        "display": {
            "summary": summary[:200],
            "cover": "",
            "author_note": "",
        },
    }


def ensure_default_workshop_seeded(db: Session) -> None:
    """首次访问时自动播种内置主线道具（并发安全 savepoint 捕获 IntegrityError，绝不抛 500）。"""
    existing = db.scalar(
        select(ArcadiaWorkshopEntry.id).where(ArcadiaWorkshopEntry.entry_scope == "default_item").limit(1)
    )
    if existing is None:
        for seed in _DEFAULT_SEED_ITEMS:
            pkg = _build_v2_item_package(
                item_id=seed["id"],
                name=seed["name"],
                category=seed["product_category"],
                item_type=seed["item_type"],
                quality=seed["quality"],
                tags=seed["tags"],
                point_price=0,
                redeem_price=seed["redeem_price"],
                world_name=seed["world_name"],
                author_name="阿卡狄亚主线目录",
                summary=seed["summary"],
                effects=seed["effects"],
                unit=seed.get("unit", "件"),
                lore_usage=seed.get("lore_usage", ""),
                lore_scenarios=seed.get("lore_scenarios", ""),
                lore_ai=seed.get("lore_ai", ""),
            )
            try:
                with db.begin_nested():
                    db.add(
                        ArcadiaWorkshopEntry(
                            id=seed["id"],
                            author_user_id=None,
                            author_name="阿卡狄亚主线目录",
                            entry_scope="default_item",
                            name=seed["name"],
                            product_category=seed["product_category"],
                            item_type=seed["item_type"],
                            quality=seed["quality"],
                            tags_json=json.dumps(seed["tags"], ensure_ascii=False),
                            point_price=0,
                            redeem_price=seed["redeem_price"],
                            world_name=seed["world_name"],
                            summary=seed["summary"],
                            package_json=json.dumps(pkg, ensure_ascii=False),
                            likes_count=12,
                            downloads_count=36,
                            collections_count=18,
                            status="published",
                            revision=1,
                        )
                    )
                    db.flush()
            except IntegrityError:
                pass
        db.commit()


def ensure_arcadia_user_account(
    db: Session,
    user: User,
    *,
    commit: bool = True,
) -> ArcadiaUserAccount:
    """获取或并发安全创建阿卡狄亚玩家账户。在外部写事务内部调用时务必传 commit=False，绝不提前提交外层扣款！"""
    acc = db.get(ArcadiaUserAccount, user.id)
    if acc is None:
        digest = int(hashlib.sha1(user.id.encode("utf-8")).hexdigest()[:6], 16) % 900000 + 100000
        new_acc = ArcadiaUserAccount(
            user_id=user.id,
            short_code=f"#{digest}",
            dilong_points=1000,
            active_title_id="traveler",
            custom_title="",
            quest_stats_json=json.dumps(
                {
                    "total": 0,
                    "unranked": 0,
                    "byRank": {r: 0 for r in ARCADIA_QUEST_RANKS},
                },
                ensure_ascii=False,
            ),
            chat_messages_count=0,
            last_active_at=_now(),
        )
        try:
            with db.begin_nested():
                db.add(new_acc)
                db.flush()
            acc = new_acc
        except IntegrityError:
            acc = db.get(ArcadiaUserAccount, user.id)
            if acc is None:
                raise
        if commit:
            db.commit()
            db.refresh(acc)
    return acc


def compute_creator_profile(db: Session, user: User, acc: ArcadiaUserAccount) -> Dict[str, Any]:
    try:
        qstats = json.loads(acc.quest_stats_json or "{}")
        if not isinstance(qstats, dict):
            qstats = {}
    except Exception:
        qstats = {}
    by_rank = {r: int((qstats.get("byRank") or {}).get(r, 0) or 0) for r in ARCADIA_QUEST_RANKS}
    q_total = int(qstats.get("total") or 0)
    q_unranked = int(qstats.get("unranked") or 0)

    works = db.scalars(
        select(ArcadiaWorkshopEntry).where(
            ArcadiaWorkshopEntry.author_user_id == user.id,
            ArcadiaWorkshopEntry.status == "published",
        )
    ).all()
    works_count = len(works)
    total_likes = sum(int(w.likes_count or 0) for w in works)
    total_downloads = sum(int(w.downloads_count or 0) for w in works)
    local_collected_count = len(
        db.scalars(
            select(ArcadiaWorkshopInteraction.id).where(
                ArcadiaWorkshopInteraction.user_id == user.id,
                ArcadiaWorkshopInteraction.collected.is_(True),
            )
        ).all()
    )
    ext_collected_rows = db.scalars(
        select(ArcadiaArchiveRecord).where(
            ArcadiaArchiveRecord.user_id == user.id,
            ArcadiaArchiveRecord.kind == "ext_license",
        )
    ).all()
    ext_collected_eids: set[str] = set()
    for er in ext_collected_rows:
        try:
            ed = json.loads(er.data_json or "{}")
            eid = str(ed.get("entryId") or "").strip() if isinstance(ed, dict) else ""
        except Exception:
            eid = ""
        ext_collected_eids.add(eid or er.record_key)
    collected_count = local_collected_count + len(ext_collected_eids)

    unlocked_titles: List[Dict[str, Any]] = []
    for t in _TITLE_CATALOG:
        cond = t["cond"]
        unlocked = False
        if cond == "default":
            unlocked = True
        elif cond == "chat>=3":
            unlocked = int(acc.chat_messages_count or 0) >= 3
        elif cond == "works>=1":
            unlocked = works_count >= 1
        elif cond == "collected>=2":
            unlocked = collected_count >= 2
        elif cond == "quests>=1":
            unlocked = q_total >= 1
        elif cond == "legend":
            unlocked = total_likes >= 5 or q_total >= 5
        unlocked_titles.append(
            {
                "id": t["id"],
                "name": t["name"],
                "desc": t["desc"],
                "unlocked": unlocked,
            }
        )
    if acc.custom_title.strip():
        unlocked_titles.insert(
            0,
            {
                "id": "custom",
                "name": acc.custom_title.strip(),
                "desc": "定制专属称号",
                "unlocked": True,
            },
        )

    active_obj = next(
        (x for x in unlocked_titles if x["id"] == acc.active_title_id and x["unlocked"]),
        unlocked_titles[0],
    )
    ext_profile: Dict[str, Any] = {}
    try:
        raw_ep = json.loads(getattr(acc, "external_profile_json", "{}") or "{}")
        if isinstance(raw_ep, dict):
            ext_profile = raw_ep
    except Exception:
        ext_profile = {}

    ext_url = str(acc.external_server_url or "").strip()
    ext_token = str(acc.external_token or "").strip()
    ext_username = str(getattr(acc, "external_username", "") or ext_profile.get("username") or "").strip()
    ext_connected = bool(ext_url and ext_token)
    ext_points = _safe_int(ext_profile.get("points"), 0, 0, 999999999) if ext_connected else 0
    ext_short_code = str(ext_profile.get("shortCode") or "").strip()
    ext_title = str(
        ext_profile.get("activeTitleName")
        or (ext_profile.get("activeTitle") or {}).get("name", "")
        if isinstance(ext_profile.get("activeTitle"), dict)
        else ext_profile.get("activeTitle") or ""
    ).strip()

    return {
        "userId": user.id,
        "nickname": user.nickname or "旅人",
        "shortCode": acc.short_code or "#100001",
        "points": int(acc.dilong_points or 0),
        "activeTitleId": active_obj["id"],
        "activeTitleName": active_obj["name"],
        "titles": unlocked_titles,
        "worksCount": works_count,
        "likesReceived": total_likes,
        "downloadsReceived": total_downloads,
        "collectedCount": collected_count,
        "chatMessagesCount": int(acc.chat_messages_count or 0),
        "questStats": {
            "total": q_total,
            "unranked": q_unranked,
            "byRank": by_rank,
        },
        "externalServerUrl": ext_url,
        "hasExternalToken": bool(ext_token),
        "externalUsername": ext_username,
        "externalConnected": ext_connected,
        "externalPoints": ext_points,
        "externalShortCode": ext_short_code,
        "externalTitleName": ext_title,
    }


def _append_ledger(
    db: Session,
    *,
    user_id: str,
    kind: str,
    amount: int,
    balance_after: int,
    label: str,
    extra: Optional[Dict[str, Any]] = None,
) -> None:
    db.add(
        ArcadiaArchiveRecord(
            user_id=user_id,
            kind="ledger",
            record_key=kind,
            title=(label or kind)[:140],
            amount=int(amount),
            balance_after=int(balance_after),
            data_json=json.dumps(extra or {}, ensure_ascii=False),
            revision=1,
        )
    )


# ─────────────────────── 3. 会话级 7 大模块状态管理与提示词编译 ───────────────────────


def _make_default_session_state(char: Optional[Character], user: User) -> Dict[str, Any]:
    char_name = clean_card_generator_noise(char.name if char is not None else "") or "主角"
    char_title = clean_card_generator_noise(char.title if char is not None else "")
    char_tagline = clean_card_generator_noise(char.tagline if char is not None else "")
    char_loc = (char.initial_location if char is not None else "") or "起点城镇"
    char_aff = int(getattr(char, "initial_affinity", 50) or 50) if char is not None else 50
    player_name = (user.nickname or "旅人").strip()
    card_non_person = is_non_person_card(char)

    protagonist_id = "char_protagonist"
    companion_id = "char_companion"

    protagonist_items = [
        {
            "id": f"itm_{uuid.uuid4().hex[:8]}",
            "name": "阿卡狄亚旅者印信",
            "category": "纪念品",
            "itemType": "信物",
            "quality": "史诗",
            "quantity": 1,
            "unit": "枚",
            "value": 0,
            "state": "完美",
            "durability": 100,
            "maxDurability": 100,
            "slot": "饰品",
            "description": "刻有微光星环的随身纹章，记录着旅者在万界穿梭的身份与徽记。",
            "effects": [
                "终端认证：随时唤醒阿卡狄亚终端与万界频道。",
                "身份信物：非消耗物品，可证明万界行商资格。",
            ],
            "origin": "阿卡狄亚终端初始配发",
            "locked": True,
            "equipped": False,
        },
    ]

    characters: List[Dict[str, Any]] = [
        normalize_character_record(
            {
                "id": protagonist_id,
                "name": player_name,
                "role": "protagonist",
                "title": "主角",
                "affinity": 100,
                "relation": "本人",
                "location": char_loc,
                "appearance": "",
                "personality": "",
                "statusTags": ["状态良好"],
                "bio": "接入阿卡狄亚终端的万界旅者。",
                "currency": 300,
                "source": "default",
                "overview": {
                    "occupation": "万界旅者",
                    "attributes": [
                        {"id": "attr_hp", "name": "体力", "value": 100, "maxValue": 100},
                        {"id": "attr_mp", "name": "精力", "value": 100, "maxValue": 100},
                        {"id": "attr_charm", "name": "魅力", "value": 50, "maxValue": 100},
                    ],
                },
                "skills": [
                    {
                        "id": "sk_terminal",
                        "name": "阿卡狄亚终端操作",
                        "category": "特殊",
                        "level": "入门",
                        "progress": 30,
                        "description": "与阿卡狄亚控制终端建立稳定联系，可随时检索角色档案、世界全貌与随身行囊。",
                        "locked": False,
                    }
                ],
                "effects": [],
                "body": {"condition": "状态良好", "parts": []},
                "relations": [],
                "tattoos": [],
                "modifications": [],
            },
            0,
            norm_items=protagonist_items,
        )
    ]

    # 只有当角色卡本身是单一真实人物卡（而非“VTB拍卖会”等场景/群像/提取器卡名）时才自动登记为同行角色
    if char is not None and not card_non_person and char_name != player_name:
        characters.append(
            normalize_character_record(
                {
                    "id": companion_id,
                    "name": char_name,
                    "role": "favorite",
                    "title": char_title or "同行伙伴",
                    "affinity": char_aff,
                    "relation": "同行角色",
                    "location": char_loc,
                    "appearance": "",
                    "personality": char_tagline[:180],
                    "statusTags": ["在场"],
                    "bio": (char_tagline or char_title)[:300],
                    "currency": 200,
                    "source": "card",
                },
                1,
                norm_items=[],
            )
        )

    default_world = normalize_world_record(
        {
            "dayLabel": "第1日 10:00",
            "region": char_loc,
            "visibility": "公开",
            "weather": "微风晴朗，街巷安宁",
            "sceneDesc": f"当前位于 {char_loc}。",
            "presentCount": len(characters),
            "worldName": clean_card_generator_noise(char.name) if (char is not None and card_non_person) else "",
            "factions": [],
            "locations": [],
            "loreEntries": [],
            "worldEvents": [],
        },
        default_region=char_loc,
        char_count=len(characters),
    )

    default_quest = normalize_quest_record(
        {
            "id": uuid.uuid4().hex,
            "title": "初次接入阿卡狄亚终端",
            "rank": "E",
            "status": "active",
            "rewardDilong": 50,
            "description": "整理随身物品并在阿卡狄亚网络探索一件感兴趣的工具或信物。",
            "objectives": ["检查随身背包与装备栏位", "在阿卡狄亚网络查看兑换中心或万界频道"],
            "completionMode": "manual",
            "source": "manual",
            "targetCharacterId": protagonist_id,
            "targetCharacterName": player_name,
            "rewardEffects": [
                {"type": "attribute", "name": "魅力", "delta": 2, "label": "魅力 +2"},
            ],
        }
    )

    return {
        "enabled": False,
        "injectToPrompt": True,
        "injectResidentEntries": True,
        "currencyUnit": "加隆",
        "selectedCharacterId": protagonist_id,
        "world": default_world,
        "characters": characters,
        "quests": [default_quest] if default_quest is not None else [],
        "notes": "",
    }


def normalize_arcadia_session_state(raw: Any, char: Optional[Character], user: User) -> Dict[str, Any]:
    default_st = _make_default_session_state(char, user)
    if isinstance(raw, str):
        try:
            raw = json.loads(raw or "{}")
        except Exception:
            raw = {}
    if not isinstance(raw, dict) or not raw:
        return default_st

    out = copy.deepcopy(default_st)
    out["enabled"] = bool(raw.get("enabled", False))
    out["injectToPrompt"] = bool(raw.get("injectToPrompt", True))
    out["injectResidentEntries"] = bool(raw.get("injectResidentEntries", True))
    out["currencyUnit"] = str(raw.get("currencyUnit") or "加隆").strip()[:16] or "加隆"
    out["notes"] = str(raw.get("notes") or "")[:8000]

    if isinstance(raw.get("characters"), list) and raw["characters"]:
        norm_chars: List[Dict[str, Any]] = []
        for idx, ch in enumerate(raw["characters"][:120]):
            if not isinstance(ch, dict):
                continue
            norm_items: List[Dict[str, Any]] = []
            for j, it in enumerate((ch.get("items") or [])[:200]):
                if not isinstance(it, dict):
                    continue
                iname = str(it.get("name") or "").strip()[:80]
                if not iname:
                    continue
                qual = str(it.get("quality") or "普通").strip()
                if qual not in ARCADIA_QUALITIES:
                    qual = "普通"
                effs = it.get("effects")
                if isinstance(effs, str):
                    eff_list = [x.strip() for x in effs.splitlines() if x.strip()]
                elif isinstance(effs, list):
                    eff_list = [str(x).strip()[:240] for x in effs if str(x).strip()]
                else:
                    eff_list = []
                max_dur = _safe_int(it.get("maxDurability"), 100, 1, 9999)
                dur = _safe_int(it.get("durability"), max_dur, 0, max_dur)
                norm_items.append(
                    {
                        "id": str(it.get("id") or f"itm_{idx}_{j}_{uuid.uuid4().hex[:6]}")[:64],
                        "name": iname,
                        "category": str(it.get("category") or "道具").strip()[:24],
                        "itemType": str(it.get("itemType") or "特殊道具").strip()[:24],
                        "quality": qual,
                        "quantity": _safe_int(it.get("quantity"), 1, 1, 99999),
                        "unit": str(it.get("unit") or "件").strip()[:12],
                        "value": _safe_int(it.get("value"), 0, 0, 999999999),
                        "state": str(it.get("state") or "完美").strip()[:24],
                        "durability": dur,
                        "maxDurability": max_dur,
                        "slot": str(it.get("slot") or "").strip()[:24],
                        "description": str(it.get("description") or "").strip()[:1200],
                        "effects": eff_list[:12],
                        "origin": str(it.get("origin") or "").strip()[:200],
                        "locked": bool(it.get("locked", False)),
                        "equipped": bool(it.get("equipped", False)),
                    }
                )
            norm_chars.append(normalize_character_record(ch, idx, norm_items=norm_items))
        if norm_chars:
            out["characters"] = norm_chars

    if isinstance(raw.get("world"), dict):
        out["world"] = normalize_world_record(
            raw["world"],
            default_region=out["world"]["region"],
            char_count=len(out["characters"]),
        )

    sel_cid = str(raw.get("selectedCharacterId") or "").strip()
    valid_cids = {c["id"] for c in out["characters"]}
    out["selectedCharacterId"] = sel_cid if sel_cid in valid_cids else out["characters"][0]["id"]

    if isinstance(raw.get("quests"), list):
        norm_quests: List[Dict[str, Any]] = []
        for q in raw["quests"][:120]:
            if not isinstance(q, dict):
                continue
            nq = normalize_quest_record(q)
            if nq is not None:
                norm_quests.append(nq)
        out["quests"] = norm_quests

    return out


def format_arcadia_for_prompt(arcadia_state_json: str) -> Tuple[str, str]:
    """将已启用阿卡狄亚终端的会话状态编译为 (静态常驻块, 动态实况块) 供主聊天上下文注入。
    未启用或关闭注入时返回 ("", "")，零额外开销。
    """
    if not arcadia_state_json or arcadia_state_json.strip() in ("", "{}"):
        return "", ""
    try:
        st = json.loads(arcadia_state_json)
    except Exception:
        return "", ""
    if not isinstance(st, dict) or not st.get("enabled") or not st.get("injectToPrompt", True):
        return "", ""

    static_parts: List[str] = []
    if st.get("injectResidentEntries", True):
        for entry in _UPSTREAM_STATE.get("residentEntries") or BASELINE_RESIDENT_ENTRIES:
            if entry.get("enabled"):
                static_parts.append(f"【{entry['name']}】\n{entry['content']}")

    world = st.get("world") if isinstance(st.get("world"), dict) else {}
    # 全量世界观概览/法则放入静态块，避免破坏 KV-Cache 并确保模型认知整个世界而不仅当前切片
    if world:
        w_static_lines: List[str] = []
        if str(world.get("worldName") or "").strip():
            era_s = f"（{str(world.get('era') or '').strip()}）" if str(world.get("era") or "").strip() else ""
            w_static_lines.append(f"世界名：{str(world['worldName']).strip()[:60]}{era_s}")
        if str(world.get("overview") or "").strip():
            w_static_lines.append(f"世界全貌：{str(world['overview']).strip()[:320]}")
        rules = [str(r).strip() for r in (world.get("coreRules") or []) if str(r).strip()]
        if rules:
            w_static_lines.append("核心规则：" + "；".join(r[:80] for r in rules[:4]))
        factions = [f for f in (world.get("factions") or []) if isinstance(f, dict) and str(f.get("name") or "").strip()]
        if factions:
            fac_s = "；".join(
                f"{str(f['name'])[:24]}({str(f.get('stance') or '中立')[:12]})"
                for f in factions[:6]
            )
            w_static_lines.append(f"主要势力：{fac_s}")
        if w_static_lines:
            static_parts.append("【阿卡狄亚世界全貌】\n" + "\n".join(w_static_lines))

    dyn_lines: List[str] = ["【阿卡狄亚终端 · 当前世界、人物与随身状态（权威记录）】"]
    if world:
        w_summary = " / ".join(
            x
            for x in [
                str(world.get("dayLabel") or "").strip(),
                str(world.get("region") or "").strip(),
                str(world.get("visibility") or "").strip(),
                str(world.get("weather") or "").strip(),
            ]
            if x
        )
        if w_summary:
            dyn_lines.append(f"- 当前场景：{w_summary}")
        if str(world.get("sceneDesc") or "").strip():
            dyn_lines.append(f"- 场景实况：{str(world['sceneDesc']).strip()[:200]}")
        locs = [l for l in (world.get("locations") or []) if isinstance(l, dict) and str(l.get("name") or "").strip()]
        if len(locs) > 1:
            loc_names = "、".join(
                f"{str(l['name'])[:24]}{'(当前)' if l.get('isCurrent') else ''}"
                for l in locs[:10]
            )
            dyn_lines.append(f"- 已知世界区域（共{len(locs)}处）：{loc_names}")

    unit = str(st.get("currencyUnit") or "加隆").strip()
    chars = st.get("characters") if isinstance(st.get("characters"), list) else []
    for ch in chars[:8]:
        if not isinstance(ch, dict):
            continue
        cname = str(ch.get("name") or "").strip()
        role_label = {"protagonist": "主角", "favorite": "收藏", "major": "重要", "minor": "次要"}.get(
            str(ch.get("role") or ""), ""
        )
        rel = str(ch.get("relation") or "").strip()
        aff = ch.get("affinity")
        money = _safe_int(ch.get("currency"), 0, 0, 999999999)
        head = f"- {cname[:40]}（{role_label}"
        if rel and rel != "本人":
            head += f"/{rel[:24]}"
        if role_label != "主角" and aff is not None:
            head += f"/好感{_safe_int(aff, 0, -100, 999)}"
        head += f"）｜金钱：{money}{unit[:12]}"
        tags = ch.get("statusTags") or []
        if tags:
            head += "｜状态：" + "、".join(str(t)[:20] for t in tags[:5])
        dyn_lines.append(head)

        ov = ch.get("overview") if isinstance(ch.get("overview"), dict) else {}
        attrs = [a for a in (ov.get("attributes") or []) if isinstance(a, dict) and str(a.get("name") or "").strip()]
        if attrs:
            attr_s = "，".join(f"{str(a['name'])[:16]}:{a.get('value', 0)}/{a.get('maxValue', 100)}" for a in attrs[:6])
            dyn_lines.append(f"  - 属性：{attr_s}")

        skills = [s for s in (ch.get("skills") or []) if isinstance(s, dict) and str(s.get("name") or "").strip()]
        if skills:
            sk_s = "；".join(f"{str(s['name'])[:20]}({str(s.get('level') or '入门')[:8]})" for s in skills[:6])
            dyn_lines.append(f"  - 技能：{sk_s}")

        effs = [e for e in (ch.get("effects") or []) if isinstance(e, dict) and str(e.get("name") or "").strip()]
        if effs:
            ef_s = "；".join(f"{str(e['name'])[:20]}[{str(e.get('kind') or '状态')[:8]}]" for e in effs[:6])
            dyn_lines.append(f"  - 效果：{ef_s}")

        body = ch.get("body") if isinstance(ch.get("body"), dict) else {}
        body_bits = [
            f"着装:{str(body['clothing'])[:60]}" if str(body.get("clothing") or "").strip() else "",
            f"体况:{str(body['condition'])[:50]}" if str(body.get("condition") or "").strip() else "",
        ]
        body_bits = [b for b in body_bits if b]
        if body_bits:
            dyn_lines.append("  - 身体：" + "｜".join(body_bits))

        tats = [t for t in (ch.get("tattoos") or []) if isinstance(t, dict) and str(t.get("name") or "").strip()]
        if tats:
            dyn_lines.append("  - 纹身：" + "；".join(f"{str(t['name'])[:20]}({str(t.get('part') or '')[:12]})" for t in tats[:4]))

        mods = [m for m in (ch.get("modifications") or []) if isinstance(m, dict) and str(m.get("name") or "").strip()]
        if mods:
            dyn_lines.append("  - 改造：" + "；".join(f"{str(m['name'])[:20]}({str(m.get('part') or '')[:12]})" for m in mods[:4]))

        items = ch.get("items") if isinstance(ch.get("items"), list) else []
        equipped = [it for it in items if isinstance(it, dict) and it.get("equipped")]
        carried = [it for it in items if isinstance(it, dict) and not it.get("equipped")]
        if equipped:
            eq_str = "；".join(
                f"{str(it.get('name') or '')[:32]}({str(it.get('slot') or it.get('itemType') or '')[:16]},{str(it.get('quality') or '普通')[:8]})"
                for it in equipped[:8]
            )
            dyn_lines.append(f"  - 已装备：{eq_str}")
        if carried:
            bag_parts = []
            for it in carried[:12]:
                eff_brief = ""
                eff_l = it.get("effects") or []
                if eff_l:
                    eff_brief = f"-{str(eff_l[0])[:36]}"
                bag_parts.append(
                    f"{str(it.get('name') or '')[:32]}×{_safe_int(it.get('quantity'), 1, 1, 99999)}{str(it.get('unit') or '')[:8]}[{str(it.get('quality') or '普通')[:8]}{eff_brief}]"
                )
            dyn_lines.append("  - 随身物品：" + "；".join(bag_parts))

    quests = [q for q in (st.get("quests") or []) if isinstance(q, dict) and q.get("status") == "active"]
    if quests:
        dyn_lines.append("- 进行中委托任务：")
        for q in quests[:5]:
            t_char = f"[对象:{str(q.get('targetCharacterName') or '')[:20]}]" if str(q.get("targetCharacterName") or "").strip() else ""
            objs = q.get("objectives") or []
            obj_brief = f" 目标:{str(objs[0])[:60]}" if objs else ""
            rule_brief = f" 规则:{str(q.get('ruleContent') or '')[:100]}" if str(q.get("ruleContent") or "").strip() else ""
            dyn_lines.append(f"  * [{str(q.get('rank') or 'E')[:4]}级]{str(q.get('title') or '')[:44]}{t_char}{obj_brief}{rule_brief}")

    static_out = "\n\n".join(static_parts)[:2200]
    dyn_out = "\n".join(dyn_lines)[:4200]
    return static_out, dyn_out


def serialize_workshop_entry(
    entry: ArcadiaWorkshopEntry,
    *,
    interaction: Optional[ArcadiaWorkshopInteraction] = None,
    current_user_id: str = "",
) -> Dict[str, Any]:
    try:
        tags = json.loads(entry.tags_json or "[]")
        if not isinstance(tags, list):
            tags = []
    except Exception:
        tags = []
    try:
        pkg = json.loads(entry.package_json or "{}")
        if not isinstance(pkg, dict):
            pkg = {}
    except Exception:
        pkg = {}
    lore_blk = pkg.get("lore") if isinstance(pkg.get("lore"), dict) else {}
    raw_content = str(lore_blk.get("raw_content") or "").strip()[:16000]
    return {
        "id": entry.id,
        "scope": entry.entry_scope,
        "source": "local",
        "authorUserId": entry.author_user_id or "",
        "authorName": entry.author_name or "阿卡狄亚工坊",
        "isMine": bool(current_user_id and entry.author_user_id == current_user_id),
        "name": entry.name,
        "productCategory": entry.product_category,
        "itemType": entry.item_type,
        "quality": entry.quality,
        "tags": tags,
        "pointPrice": int(entry.point_price or 0),
        "redeemPrice": int(entry.redeem_price or 0),
        "worldName": entry.world_name or "阿卡狄亚",
        "summary": entry.summary or "",
        "rawContent": raw_content,
        "package": pkg,
        "likesCount": int(entry.likes_count or 0),
        "dislikesCount": int(entry.dislikes_count or 0),
        "downloadsCount": int(entry.downloads_count or 0),
        "collectionsCount": int(entry.collections_count or 0),
        "status": entry.status,
        "revision": int(entry.revision or 1),
        "myVote": interaction.vote if interaction is not None else "",
        "owned": bool(interaction.collected) if interaction is not None else False,
        "favorite": bool(interaction.favorite) if interaction is not None else False,
        "createdAt": entry.created_at.isoformat() if entry.created_at else "",
        "updatedAt": entry.updated_at.isoformat() if entry.updated_at else "",
    }


def export_arcadia_item_to_worldbook(
    db: Session,
    user: User,
    *,
    item_data: Dict[str, Any],
    character_id: str = "",
    worldbook_title: str = "阿卡狄亚终端 · 物品设定集",
    commit: bool = True,
) -> Dict[str, Any]:
    """将阿卡狄亚物品或 v2/v1 工坊商品包编译为标准酒馆世界书词条并自动绑定到当前角色会话。"""
    name = str(item_data.get("name") or item_data.get("item_name") or "").strip()[:100]
    if not name:
        raise ValueError("物品名称不能为空")

    quality = str(item_data.get("quality") or "普通").strip()
    category = str(item_data.get("category") or item_data.get("productCategory") or "道具").strip()
    item_type = str(item_data.get("itemType") or item_data.get("item_type") or "特殊道具").strip()
    desc_txt = str(item_data.get("description") or item_data.get("summary") or "").strip()
    origin = str(item_data.get("origin") or "").strip()
    mechanism = str(item_data.get("mechanismUsage") or item_data.get("mechanism_usage") or "").strip()
    scenarios = str(item_data.get("roleplayScenarios") or item_data.get("roleplay_scenarios") or "").strip()
    raw_content = str(item_data.get("rawContent") or item_data.get("raw_content") or "").strip()
    effects = item_data.get("effects") or item_data.get("effect") or []
    if isinstance(effects, str):
        effects = [x.strip() for x in effects.splitlines() if x.strip()]

    lines = [
        f"【阿卡狄亚物品档案：{name}】",
        f"分类：{category} / {item_type}｜品质：{quality}",
    ]
    if desc_txt:
        lines.append(f"外观与描述：{desc_txt[:2000]}")
    if effects:
        lines.append("效果特性：")
        for ef in effects[:16]:
            lines.append(f"- {ef}")
    if mechanism:
        lines.append(f"使用机制：{mechanism[:2500]}")
    if scenarios:
        lines.append(f"剧情参考：{scenarios[:1500]}")
    if origin:
        lines.append(f"来历：{origin[:800]}")
    if raw_content and not desc_txt and not effects and not mechanism:
        lines.append(f"原始设定：\n{raw_content[:4000]}")
    content = "\n".join(lines)

    # 汇总触发关键词（商品名、去除分类前缀的短名、物品真实名、触发关键词与分类）
    kw_candidates: List[str] = [name]
    short_name = re.sub(r"^(?:商品|道具|装备|饰品|武器|消耗品|药品|材料|纪念品|改造|纹身|生物|特殊)\s*[:：]\s*", "", name).strip()
    if short_name and short_name != name:
        kw_candidates.append(short_name)
    alt_item_name = str(item_data.get("altName") or item_data.get("item_name") or "").strip()
    if alt_item_name:
        kw_candidates.append(alt_item_name)
    extra_kws = item_data.get("keywords") or []
    if isinstance(extra_kws, str):
        extra_kws = [x.strip() for x in re.split(r"[,，、;；\s]+", extra_kws) if x.strip()]
    if isinstance(extra_kws, list):
        kw_candidates.extend(str(k).strip() for k in extra_kws if str(k).strip())
    trig_kw_str = str(item_data.get("triggerKeywords") or item_data.get("trigger_keywords") or "").strip()
    if trig_kw_str:
        kw_candidates.extend(x.strip() for x in re.split(r"[,，、;；\s]+", trig_kw_str) if x.strip())
    if item_type and item_type != "特殊道具":
        kw_candidates.append(item_type)
    seen_kw: set[str] = set()
    kws: List[str] = []
    for k in kw_candidates:
        ck = k.strip()[:48]
        if ck and ck.lower() not in seen_kw:
            seen_kw.add(ck.lower())
            kws.append(ck)
            if len(kws) >= 16:
                break

    with _get_wb_import_lock(user.id):
        wb = db.scalar(
            select(WorldbookPackage).where(
                WorldbookPackage.creator_id == user.id,
                WorldbookPackage.title == worldbook_title,
            )
        )
        entries: List[Dict[str, Any]] = []
        if wb is not None:
            try:
                raw_e = json.loads(wb.entries_json or "[]")
                if isinstance(raw_e, list):
                    entries = [x for x in raw_e if isinstance(x, dict)]
            except Exception:
                entries = []

        updated = False
        for e in entries:
            if str(e.get("title") or "").strip() == name:
                e["content"] = content
                e["keywords"] = kws
                e["enabled"] = True
                updated = True
                break
        if not updated:
            if len(entries) >= 300:
                raise ValueError(f"世界书「{worldbook_title}」条目数已达上限（300 条），请先清理旧条目后再导出")
            next_uid = max((_safe_int(x.get("uid"), 0, 0) for x in entries), default=0) + 1
            entries.append(
                {
                    "uid": next_uid,
                    "title": name,
                    "keywords": kws,
                    "secondaryKeywords": [],
                    "content": content,
                    "constant": False,
                    "enabled": True,
                    "order": 115,
                    "depth": 4,
                    "probability": 100,
                }
            )

        if wb is None:
            wb = WorldbookPackage(
                creator_id=user.id,
                title=worldbook_title,
                author_name=user.nickname or "阿卡狄亚终端",
                summary="由墨屿原生阿卡狄亚终端自动编译同步的物品世界书",
                entries_json=json.dumps(entries, ensure_ascii=False),
                is_official=False,
                is_published=False,
                is_private=True,
            )
            db.add(wb)
            db.flush()
            db.add(UserWorldbookDownload(user_id=user.id, worldbook_id=wb.id))
        else:
            wb.entries_json = json.dumps(entries, ensure_ascii=False)
            existing_dl = db.scalar(
                select(UserWorldbookDownload).where(
                    UserWorldbookDownload.user_id == user.id,
                    UserWorldbookDownload.worldbook_id == wb.id,
                )
            )
            if existing_dl is None:
                db.add(UserWorldbookDownload(user_id=user.id, worldbook_id=wb.id))

        bound = False
        if character_id.strip():
            sess = db.scalar(
                select(ChatSession).where(
                    ChatSession.user_id == user.id,
                    ChatSession.character_id == character_id.strip(),
                )
            )
            if sess is not None:
                try:
                    bl = json.loads(sess.bound_worldbooks_json or "[]")
                    if not isinstance(bl, list):
                        bl = []
                except Exception:
                    bl = []
                hit = next((b for b in bl if isinstance(b, dict) and b.get("worldbookId") == wb.id), None)
                if hit is not None:
                    hit["enabled"] = True
                else:
                    bl.append({"worldbookId": wb.id, "enabled": True})
                sess.bound_worldbooks_json = json.dumps(bl, ensure_ascii=False)
                bound = True

        if commit:
            db.commit()
        else:
            db.flush()
        return {
            "ok": True,
            "worldbookId": wb.id,
            "worldbookTitle": wb.title,
            "entryTitle": name,
            "entryCount": len(entries),
            "updatedExisting": updated,
            "updated": updated,
            "boundToSession": bound,
            "totalEntries": len(entries),
        }


def build_workshop_item_worldbook_payload(
    *,
    name: str,
    item_meta: Optional[Dict[str, Any]] = None,
    package: Optional[Dict[str, Any]] = None,
    raw_content: str = "",
    origin_label: str = "",
) -> Dict[str, Any]:
    """从工坊商品快照/v2 package/v1 XML 构造完整的世界书与词条导出字典。"""
    meta_in = item_meta if isinstance(item_meta, dict) else {}
    pkg = package if isinstance(package, dict) else (
        meta_in.get("package") if isinstance(meta_in.get("package"), dict) else {}
    )
    raw_txt = (raw_content or str(meta_in.get("rawContent") or "")).strip()
    if not pkg and raw_txt:
        pkg = _parse_upstream_item_package({"content": raw_txt})
    v1_xml = _parse_v1_xml_entry(raw_txt) if (not pkg and raw_txt) else {}

    pkg_meta = pkg.get("meta") if isinstance(pkg.get("meta"), dict) else {}
    pkg_item = pkg.get("item") if isinstance(pkg.get("item"), dict) else {}
    pkg_disp = pkg.get("display") if isinstance(pkg.get("display"), dict) else {}
    pkg_lore = pkg.get("lore") if isinstance(pkg.get("lore"), dict) else {}

    alt_name = str(pkg_item.get("item_name") or "").strip()
    if not alt_name and v1_xml.get("item_name"):
        first_line = v1_xml["item_name"].splitlines()[0].strip()
        alt_name = re.sub(r"^(?:物品名称|名称|道具名称)\s*[:：]\s*", "", first_line).strip()

    effects = pkg_item.get("effect") or pkg_item.get("effects") or []
    if not effects and v1_xml.get("core_effects"):
        effects = [
            ln.strip().lstrip("-•·* ")
            for ln in v1_xml["core_effects"].splitlines()
            if ln.strip()
        ][:16]

    desc = str(
        pkg_disp.get("description")
        or pkg_disp.get("summary")
        or v1_xml.get("item_data")
        or meta_in.get("summary")
        or ""
    ).strip()
    mechanism = str(
        pkg_lore.get("mechanism_usage")
        or v1_xml.get("mechanism_usage")
        or ""
    ).strip()
    scenarios = str(
        pkg_lore.get("roleplay_scenarios")
        or v1_xml.get("roleplay_scenarios")
        or ""
    ).strip()
    origin = str(
        pkg_lore.get("origin")
        or v1_xml.get("origin")
        or origin_label
        or f"收录自阿卡狄亚兑换中心 · {meta_in.get('worldName') or pkg_meta.get('world_name') or '阿卡狄亚'}"
    ).strip()
    trigger_kws = str(
        pkg_lore.get("trigger_keywords")
        or v1_xml.get("trigger_keywords")
        or ""
    ).strip()
    raw_tags = meta_in.get("tags") or pkg_meta.get("tags") or []
    kw_list = [str(t).strip() for t in raw_tags if str(t).strip()] if isinstance(raw_tags, list) else []

    return {
        "name": (name or alt_name or "已收录道具").strip()[:100],
        "altName": alt_name[:100],
        "category": str(meta_in.get("productCategory") or pkg_meta.get("product_category") or pkg_item.get("category") or "道具").strip(),
        "itemType": str(meta_in.get("itemType") or pkg_item.get("item_type") or pkg_meta.get("item_type") or "特殊道具").strip(),
        "quality": str(meta_in.get("quality") or pkg_item.get("quality") or pkg_meta.get("quality") or "普通").strip(),
        "description": desc,
        "effects": effects,
        "mechanismUsage": mechanism,
        "roleplayScenarios": scenarios,
        "origin": origin,
        "triggerKeywords": trigger_kws,
        "keywords": kw_list,
        "rawContent": raw_txt or str(pkg_lore.get("raw_content") or ""),
    }


def sync_collected_workshop_item_to_session(
    db: Session,
    user: User,
    *,
    entry_id: str,
    item_payload: Dict[str, Any],
    character_id: str = "",
    source: str = "external",
) -> Tuple[Optional[Dict[str, Any]], Dict[str, Any]]:
    """收录或兑换工坊道具后立即落地生效：
    1. 编译写入「阿卡狄亚终端 · 物品设定集」世界书并自动绑定启用到当前角色会话；
    2. 若处于角色会话中，同步幂等写入阿卡狄亚「世界」词条（loreEntries）并启用终端，确保玩家可见且剧情立即可用。
    """
    wb_res: Dict[str, Any] = {"ok": False, "worldbookTitle": "阿卡狄亚终端 · 物品设定集", "boundToSession": False}
    try:
        wb_res = export_arcadia_item_to_worldbook(
            db,
            user,
            item_data=item_payload,
            character_id=character_id,
            commit=False,
        )
    except Exception as exc:
        wb_res["warning"] = str(exc)[:160]

    updated_state: Optional[Dict[str, Any]] = None
    clean_cid = (character_id or "").strip()
    if clean_cid:
        ch = db.get(Character, clean_cid)
        if ch is not None and (ch.is_official or ch.owner_id == user.id):
            sess = db.scalar(
                select(ChatSession).where(
                    ChatSession.user_id == user.id,
                    ChatSession.character_id == ch.id,
                )
            )
            if sess is not None:
                st = normalize_arcadia_session_state(getattr(sess, "arcadia_state_json", "{}"), ch, user)
                world = st.get("world") if isinstance(st.get("world"), dict) else {}
                lore_list = list(world.get("loreEntries") or [])
                title = str(item_payload.get("name") or "已收录道具").strip()[:120]
                lore_id = f"lore_wks_{re.sub(r'[^A-Za-z0-9_-]', '', str(entry_id or ''))[:28] or uuid.uuid4().hex[:8]}"
                summary_lines = [
                    f"【{item_payload.get('quality') or '普通'} · {item_payload.get('category') or '道具'}/{item_payload.get('itemType') or '特殊道具'}】",
                ]
                if str(item_payload.get("description") or "").strip():
                    summary_lines.append(str(item_payload["description"]).strip()[:800])
                effs = item_payload.get("effects") or []
                if isinstance(effs, list) and effs:
                    summary_lines.append("核心效果：" + "；".join(str(x).strip() for x in effs[:8] if str(x).strip()))
                if str(item_payload.get("mechanismUsage") or "").strip():
                    summary_lines.append("使用机制：" + str(item_payload["mechanismUsage"]).strip()[:800])
                if str(item_payload.get("origin") or "").strip():
                    summary_lines.append("来源：" + str(item_payload["origin"]).strip()[:200])
                lore_entry = {
                    "id": lore_id,
                    "title": title,
                    "category": "已收录道具",
                    "summary": "\n".join(summary_lines)[:3000],
                    "source": "workshop_external" if source == "external" else "workshop_local",
                }
                replaced = False
                for idx, existing in enumerate(lore_list):
                    if not isinstance(existing, dict):
                        continue
                    if str(existing.get("id") or "") == lore_id or str(existing.get("title") or "").strip().lower() == title.lower():
                        lore_list[idx] = lore_entry
                        replaced = True
                        break
                if not replaced:
                    lore_list.insert(0, lore_entry)
                world["loreEntries"] = lore_list[:200]
                st["world"] = world
                st["enabled"] = True
                sess.arcadia_state_json = json.dumps(st, ensure_ascii=False)
                updated_state = st

    return updated_state, wb_res


# ─────────────────────── 4. AI 编辑引擎（直连酒馆已有模型 · 唯一主角铁律 + 无损增量合并） ───────────────────────

_GENERIC_CHAR_PLACEHOLDER_RE = re.compile(
    r"^(?:角色\s*\d+|人物\s*\d+|npc\s*\d*|char(?:acter)?[_\s]*\d+|主角|玩家|本人|旅人|旅者|未知|未命名|未设定|无名|测试角色)$",
    re.IGNORECASE,
)

_EMPTY_OR_UNKNOWN_VALS = {"", "未知", "未设定", "未记录", "无", "暂无", "none", "null", "n/a", "unknown"}


def _is_generic_placeholder_char_name(name: Any) -> bool:
    s = str(name or "").strip()
    if not s:
        return True
    if _GENERIC_CHAR_PLACEHOLDER_RE.fullmatch(s):
        return True
    if is_placeholder_user_name(s):
        return True
    return False


def _extract_explicit_protagonist_from_instruction(instruction: str) -> str:
    """从玩家在 AI 编辑输入框中写下的备注/指令里精确提取显式指定的主角名。
    支持：
    - 小糖是主角 / 小糖才是主角 / 小糖为主角
    - 主角是小糖 / 唯一主角是小糖 / 主角叫小糖 / 主角：小糖 / 主角=小糖
    - 把小糖设为主角 / 将「小糖」指定为主角 / 指定小糖为主角
    - 玩家是小糖 / 玩家角色是小糖 / 我扮演小糖
    """
    text = str(instruction or "").strip()
    if not text:
        return ""
    patterns = (
        r"(?:把|将|指定|设置|设定|锁定|锚定)\s*[「『“\"‘']?([^\s，,。！？!?;；：:「」『』“”\"'()（）]{1,18}?)[」』”\"’']?\s*(?:设为|作为|定为|指定为|改回|改为|当成|当做)\s*(?:唯一)?主角",
        r"[【\[]?(?:唯一)?(?:主角|玩家角色|玩家扮演(?:的角色)?|玩家名)[】\]]?\s*(?:是|为|叫|名叫|就是|应为|必须是|固定为|锁定为|[：:=])\s*[「『“\"‘']?([^\s，,。！？!?;；：:「」『』“”\"'()（）]{1,18})[」』”\"’']?",
        r"【(?:唯一)?主角】\s*[「『“\"‘']?([^\s，,。！？!?;；：:「」『』“”\"'()（）]{1,18})[」』”\"’']?",
        r"(?:^|[，,。！？!?;；：:\s])[「『“\"‘']?([^\s，,。！？!?;；：:「」『』“”\"'()（）]{1,16}?)[」』”\"’']?\s*(?:才是|就是|是|为)\s*(?:唯一)?(?:主角|玩家角色)",
        r"(?:^|[，,。！？!?;；：:\s])[「『“\"‘']?([^\s，,。！？!?;；：:「」『』“”\"'()（）]{1,16}?)[」』”\"’']?\s*[（(](?:唯一)?主角[）)]",
        r"(?:我扮演|玩家是|本人是)\s*[「『“\"‘']?([^\s，,。！？!?;；：:「」『』“”\"'()（）]{1,16})[」』”\"’']?",
    )
    bad_tokens = {"谁", "他", "她", "它", "我", "你", "别人", "其他人", "其他角色", "角色", "人物", "主角", "玩家", "不是", "并非", "别把", "不要"}
    for pat in patterns:
        m = re.search(pat, text, re.IGNORECASE)
        if not m:
            continue
        cand = clean_card_generator_noise(m.group(1)).strip("「」『』“”\"'()（）[]【】")
        # 剥离句首常见副词（如 "备注小糖" / "其实小糖" / "只有小糖"）
        cand = re.sub(r"^(?:备注|注意|说明|其实|只有|真正|应该|必须|请让|让|记住|这里|本局|当前)", "", cand).strip()
        if (
            cand
            and 1 <= len(cand) <= 20
            and cand not in bad_tokens
            and not _is_generic_placeholder_char_name(cand)
            and not any(w in cand for w in ("不是", "并非", "不要", "禁止", "不能"))
        ):
            return cand
    return ""


def _build_ai_edit_state_digest(
    state: Dict[str, Any],
    *,
    anchored_protag_id: str,
    anchored_protag_name: str,
    identity_profiles: Dict[str, Any],
) -> str:
    """构建永不截断破 JSON 的结构化紧凑状态摘要喂给 AI，让 AI 清楚看到全部角色/背包/锚定主角而不超上下文。"""
    world = state.get("world") if isinstance(state.get("world"), dict) else {}
    chars = state.get("characters") if isinstance(state.get("characters"), list) else []
    quests = state.get("quests") if isinstance(state.get("quests"), list) else []

    digest_chars: List[Dict[str, Any]] = []
    for c in chars[:60]:
        if not isinstance(c, dict):
            continue
        ov = c.get("overview") if isinstance(c.get("overview"), dict) else {}
        body = c.get("body") if isinstance(c.get("body"), dict) else {}
        digest_chars.append(
            {
                "id": str(c.get("id") or ""),
                "name": str(c.get("name") or ""),
                "role": str(c.get("role") or "major"),
                "locked": bool(c.get("locked", False)),
                "title": str(c.get("title") or "")[:40],
                "relation": str(c.get("relation") or "")[:40],
                "affinity": c.get("affinity", 0),
                "currency": c.get("currency", 0),
                "location": str(c.get("location") or "")[:60],
                "overview": {
                    "age": str(ov.get("age") or "")[:24],
                    "gender": str(ov.get("gender") or "")[:16],
                    "race": str(ov.get("race") or "")[:24],
                    "occupation": str(ov.get("occupation") or "")[:60],
                    "attributes": [
                        f"{a.get('name')}:{a.get('value')}/{a.get('maxValue')}"
                        for a in (ov.get("attributes") or [])[:12]
                        if isinstance(a, dict) and a.get("name")
                    ],
                },
                "clothing": str(body.get("clothing") or "")[:80],
                "condition": str(body.get("condition") or "")[:80],
                "items": [
                    f"{it.get('name')}×{it.get('quantity', 1)}({it.get('quality', '普通')})"
                    for it in (c.get("items") or [])[:20]
                    if isinstance(it, dict) and it.get("name")
                ],
                "skills": [
                    str(s.get("name") or "")
                    for s in (c.get("skills") or [])[:12]
                    if isinstance(s, dict) and s.get("name")
                ],
                "effects": [
                    str(e.get("name") or "")
                    for e in (c.get("effects") or [])[:12]
                    if isinstance(e, dict) and e.get("name")
                ],
                "bioBrief": str(c.get("bio") or "")[:140],
            }
        )

    digest = {
        "anchoredProtagonist": {"id": anchored_protag_id, "name": anchored_protag_name},
        "identityAnchors": {
            "playerAliases": list(identity_profiles.get("playerAliases") or [])[:8],
            "npcAliases": list(identity_profiles.get("npcAliases") or [])[:16],
            "forbiddenAuthorNames": list(identity_profiles.get("authorAliases") or [])[:8],
            "ignoredNonPersonNames": list(identity_profiles.get("ignoredEntities") or [])[:12],
        },
        "world": {
            "worldName": str(world.get("worldName") or "")[:80],
            "dayLabel": str(world.get("dayLabel") or "")[:48],
            "region": str(world.get("region") or "")[:80],
            "visibility": str(world.get("visibility") or "")[:24],
            "weather": str(world.get("weather") or "")[:80],
            "sceneDesc": str(world.get("sceneDesc") or "")[:240],
            "locations": [str(l.get("name") or "") for l in (world.get("locations") or [])[:24] if isinstance(l, dict)],
            "factions": [str(f.get("name") or "") for f in (world.get("factions") or [])[:16] if isinstance(f, dict)],
        },
        "characters": digest_chars,
        "quests": [
            {
                "id": str(q.get("id") or ""),
                "title": str(q.get("title") or "")[:60],
                "status": str(q.get("status") or "active"),
                "targetCharacterName": str(q.get("targetCharacterName") or "")[:40],
            }
            for q in quests[:24]
            if isinstance(q, dict)
        ],
    }
    return json.dumps(digest, ensure_ascii=False)


def _merge_sublist_non_destructive(
    old_list: Any,
    new_list: Any,
    *,
    key_field: str = "name",
    max_items: int = 120,
) -> List[Dict[str, Any]]:
    """无损合并子数组（items/skills/effects/parts/relations/tattoos/modifications/attributes）：
    - 保留全部既有条目（绝不因 AI 省略没写就清空背包/技能/部位）；
    - 同 id 或同 key_field 命中且未锁定时，做非空字段增量补全；
    - 新条目直接追加。
    """
    out: List[Dict[str, Any]] = [copy.deepcopy(x) for x in (old_list or []) if isinstance(x, dict)]
    if not isinstance(new_list, list) or not new_list:
        return out[:max_items]

    by_id: Dict[str, int] = {}
    by_key: Dict[str, int] = {}
    for idx, item in enumerate(out):
        iid = str(item.get("id") or "").strip()
        if iid:
            by_id[iid] = idx
        kv = str(item.get(key_field) or "").strip().lower()
        if kv:
            by_key[kv] = idx

    for cand in new_list:
        if isinstance(cand, str) and cand.strip():
            cand = {key_field: cand.strip()}
        if not isinstance(cand, dict):
            continue
        cid = str(cand.get("id") or "").strip()
        ckey = str(cand.get(key_field) or cand.get("name") or "").strip()
        ckey_low = ckey.lower()
        if not ckey_low:
            continue
        hit_idx = by_id.get(cid) if cid in by_id else by_key.get(ckey_low)
        if hit_idx is not None:
            existing = out[hit_idx]
            if existing.get("locked"):
                continue
            for fk, fv in cand.items():
                if fk in ("id", "locked"):
                    continue
                if isinstance(fv, str):
                    sv = fv.strip()
                    if sv and sv.lower() not in _EMPTY_OR_UNKNOWN_VALS:
                        # 保护已有更详尽描述不被缩水短句覆盖
                        old_sv = str(existing.get(fk) or "").strip()
                        if not old_sv or len(sv) >= len(old_sv) * 0.6 or fk in ("state", "level", "duration", "intensity", "relationType", "attitude"):
                            existing[fk] = sv
                elif isinstance(fv, list):
                    if fv:
                        existing[fk] = fv
                elif fv is not None:
                    existing[fk] = fv
        elif len(out) < max_items:
            cloned = copy.deepcopy(cand)
            out.append(cloned)
            new_idx = len(out) - 1
            if cid:
                by_id[cid] = new_idx
            by_key[ckey_low] = new_idx
    return out[:max_items]


def _safe_merge_arcadia_ai_patch(
    *,
    latest_base: Dict[str, Any],
    patch: Dict[str, Any],
    mode: str,
    instruction: str,
    anchored_protag_id: str,
    anchored_protag_name: str,
    explicit_protag_requested: bool,
    fresh_ch: Optional[Character],
    identity_profiles: Dict[str, Any],
) -> Dict[str, Any]:
    """后端代码级确定性合并守卫：
    1. 唯一主角铁律：严禁 AI 把其他角色篡位成主角、严禁出现多个主角、严禁把主角改名为“角色 1”；
    2. 人物防随机篡改：未提及角色 100% 保留；sync_from_chat 下稳定基础属性不覆写已有值；任何模式拒绝空/未知值覆盖；
    3. 背包与 7 大子模块无损增量并集，彻底杜绝 AI 清空已有道具（如分离环）与属性；
    4. 拦截非人物卡名、场外作者名（authorAliases）、忽略实体与概念道具（如 拘束展台）进入人物列表。
    """
    merged = copy.deepcopy(latest_base)
    inst_text = str(instruction or "").strip()
    inst_low = inst_text.lower()
    is_sync_mode = mode == "sync_from_chat"

    ignored_lower = {
        str(x).strip().lower()
        for x in [
            *(identity_profiles.get("ignoredEntities") or []),
            *(identity_profiles.get("authorAliases") or []),
        ]
        if str(x).strip()
    }
    card_non_person = is_non_person_card(
        fresh_ch,
        ignored_entities=identity_profiles.get("ignoredEntities") or [],
        author_aliases=identity_profiles.get("authorAliases") or [],
    )
    card_name = str(fresh_ch.name if fresh_ch is not None else "").strip()
    card_name_low = card_name.lower()

    # 1. 世界状态无损合并（禁止空值覆写已有非空世界概览，保留所有既有地点/势力/词条/事件）
    if isinstance(patch.get("world"), dict):
        base_world = merged.get("world") if isinstance(merged.get("world"), dict) else {}
        next_world = copy.deepcopy(base_world)
        pw = patch["world"]
        for scalar_k in ("dayLabel", "region", "visibility", "weather", "sceneDesc", "worldName", "era", "overview"):
            val = pw.get(scalar_k)
            if isinstance(val, str):
                sv = val.strip()
                if sv and sv.lower() not in _EMPTY_OR_UNKNOWN_VALS:
                    old_v = str(next_world.get(scalar_k) or "").strip()
                    if scalar_k == "overview" and old_v and is_sync_mode and len(sv) < len(old_v):
                        continue
                    next_world[scalar_k] = sv
        if isinstance(pw.get("coreRules"), list) and pw["coreRules"]:
            old_rules = [str(r).strip() for r in (next_world.get("coreRules") or []) if str(r).strip()]
            seen_r = {r.lower() for r in old_rules}
            for r in pw["coreRules"]:
                sr = str(r or "").strip()
                if sr and sr.lower() not in seen_r:
                    old_rules.append(sr)
                    seen_r.add(sr.lower())
            next_world["coreRules"] = old_rules[:48]
        for list_key, name_key, cap in (
            ("locations", "name", 150),
            ("factions", "name", 100),
            ("loreEntries", "title", 200),
            ("worldEvents", "title", 150),
        ):
            if isinstance(pw.get(list_key), list):
                next_world[list_key] = _merge_sublist_non_destructive(
                    next_world.get(list_key),
                    pw[list_key],
                    key_field=name_key,
                    max_items=cap,
                )
        merged["world"] = next_world

    # 2. 人物列表无损增量合并 + 防随机篡改 + 防主角篡位
    base_chars: List[Dict[str, Any]] = [copy.deepcopy(c) for c in (latest_base.get("characters") or []) if isinstance(c, dict)]

    # 预先建立既有角色索引（id / 精确名 / 规范别名）
    def _find_char_idx(cid: str, cname: str) -> Optional[int]:
        if cid:
            for i, c in enumerate(base_chars):
                if str(c.get("id") or "") == cid:
                    return i
        cn_low = cname.strip().lower()
        if cn_low:
            for i, c in enumerate(base_chars):
                if str(c.get("name") or "").strip().lower() == cn_low:
                    return i
            ckey = _canonical_person_key(cname)
            if ckey and len(ckey) >= 2:
                for i, c in enumerate(base_chars):
                    if _canonical_person_key(str(c.get("name") or "")) == ckey:
                        return i
        return None

    def _merge_single_char_fields(old_c: Dict[str, Any], raw_c: Dict[str, Any]) -> None:
        if old_c.get("locked"):
            return
        old_name = str(old_c.get("name") or "").strip()
        # 判断玩家指令是否显式点名了该角色（按指令编辑时，仅对点名角色放开基础档案修改，旁观角色保持稳定不被乱改）
        char_mentioned = (
            not is_sync_mode
            and bool(inst_low)
            and (
                (old_name and old_name.lower() in inst_low)
                or (old_c.get("role") == "protagonist" and any(w in inst_text for w in ("主角", "玩家", "我")))
            )
        )
        allow_overwrite_stable = char_mentioned

        # 姓名保护：禁止改成“角色 1”等泛称；仅在原名是占位符时才允许用真名补齐
        new_name = clean_card_generator_noise(raw_c.get("name") or "")[:48]
        if new_name and not _is_generic_placeholder_char_name(new_name):
            if _is_generic_placeholder_char_name(old_name):
                old_c["name"] = new_name

        # 角色分组 role 保护：绝不允许 AI 私自把非主角改成 protagonist，也绝不允许把主角降级
        raw_role = str(raw_c.get("role") or "").strip()
        if old_c.get("role") != "protagonist" and raw_role in ("favorite", "major", "minor") and allow_overwrite_stable:
            old_c["role"] = raw_role

        # 稳定文字档案字段：同步模式下已有有效值绝不乱改；指令模式下同样禁止空/未知值覆写
        for fk in ("title", "relation", "personality", "appearance", "bio"):
            nv = raw_c.get(fk)
            if not isinstance(nv, str):
                continue
            sv = clean_card_generator_noise(nv, preserve_newlines=(fk in ("personality", "appearance", "bio"))).strip()
            if not sv or sv.lower() in _EMPTY_OR_UNKNOWN_VALS:
                continue
            ov = str(old_c.get(fk) or "").strip()
            if not ov or ov.lower() in _EMPTY_OR_UNKNOWN_VALS or _looks_incomplete_or_broken_text(ov):
                old_c[fk] = sv
            elif allow_overwrite_stable:
                # 即使在指令模式下，也避免 AI 用一句话把 1000 字完整人设 bio 意外缩水覆写掉
                if fk == "bio" and len(ov) >= 240 and len(sv) < len(ov) * 0.5 and "重写" not in inst_text and "简介" not in inst_text:
                    continue
                old_c[fk] = sv

        # 动态字段：位置 / 状态标签 / 好感 / 金钱
        new_loc = str(raw_c.get("location") or "").strip()
        if new_loc and new_loc.lower() not in _EMPTY_OR_UNKNOWN_VALS:
            old_c["location"] = new_loc[:120]

        if isinstance(raw_c.get("statusTags"), list) and raw_c["statusTags"]:
            old_tags = [str(t).strip() for t in (old_c.get("statusTags") or []) if str(t).strip()]
            seen_t = {t.lower() for t in old_tags}
            for t in raw_c["statusTags"]:
                st = str(t or "").strip()[:32]
                if st and st.lower() not in seen_t and st.lower() not in _EMPTY_OR_UNKNOWN_VALS:
                    old_tags.append(st)
                    seen_t.add(st.lower())
            old_c["statusTags"] = old_tags[:20]

        if old_c.get("role") != "protagonist" and raw_c.get("affinity") is not None:
            try:
                new_aff = int(float(raw_c["affinity"]))
                old_aff = int(float(old_c.get("affinity") or 0))
                # 防止 AI 偷懒填 0 把已有非零好感清零
                if new_aff != 0 or old_aff == 0 or allow_overwrite_stable:
                    old_c["affinity"] = max(-100, min(999, new_aff))
            except (TypeError, ValueError):
                pass

        if raw_c.get("currency") is not None:
            try:
                new_cur = int(float(raw_c["currency"]))
                old_cur = int(float(old_c.get("currency") or 0))
                # 防止 AI 未提及余额时填 0 意外清零金钱
                if new_cur > 0 or old_cur == 0 or (allow_overwrite_stable and any(w in inst_text for w in ("钱", "加隆", "余额", "清空", "扣"))):
                    old_c["currency"] = max(0, min(999999999, new_cur))
            except (TypeError, ValueError):
                pass

        # overview 深度保守合并
        raw_ov = raw_c.get("overview") if isinstance(raw_c.get("overview"), dict) else {}
        old_ov = old_c.setdefault("overview", {})
        for ok in ("age", "gender", "race", "occupation"):
            nv = raw_ov.get(ok) if raw_ov.get(ok) is not None else raw_c.get(ok)
            if not isinstance(nv, (str, int, float)):
                continue
            sv = str(nv).strip()
            if not sv or sv.lower() in _EMPTY_OR_UNKNOWN_VALS:
                continue
            cur_v = str(old_ov.get(ok) or "").strip()
            if not cur_v or cur_v.lower() in _EMPTY_OR_UNKNOWN_VALS:
                old_ov[ok] = sv
            elif allow_overwrite_stable:
                old_ov[ok] = sv
        raw_attrs = raw_ov.get("attributes") if isinstance(raw_ov.get("attributes"), list) else raw_c.get("attributes")
        if isinstance(raw_attrs, list):
            old_ov["attributes"] = _merge_sublist_non_destructive(old_ov.get("attributes"), raw_attrs, key_field="name", max_items=64)

        # body 深度保守合并（稳定生理特征防乱改，着装/状态/敏感度随剧情更新）
        raw_body = raw_c.get("body") if isinstance(raw_c.get("body"), dict) else {}
        old_body = old_c.setdefault("body", {})
        for bk in ("height", "build", "skin", "hair", "eyes", "summary"):
            nv = raw_body.get(bk)
            if not isinstance(nv, str):
                continue
            sv = nv.strip()
            if not sv or sv.lower() in _EMPTY_OR_UNKNOWN_VALS:
                continue
            cur_v = str(old_body.get(bk) or "").strip()
            if not cur_v or cur_v.lower() in _EMPTY_OR_UNKNOWN_VALS or allow_overwrite_stable:
                old_body[bk] = sv
        for bk in ("clothing", "condition", "sensitivity"):
            nv = raw_body.get(bk)
            if not isinstance(nv, str):
                continue
            sv = nv.strip()
            if sv and sv.lower() not in _EMPTY_OR_UNKNOWN_VALS:
                old_body[bk] = sv
        if isinstance(raw_body.get("parts"), list):
            old_body["parts"] = _merge_sublist_non_destructive(old_body.get("parts"), raw_body["parts"], key_field="part", max_items=64)

        # 6 大集合 + 背包物品：全部无损并集合并，绝不清空原有物品（如分离环）与技能
        for sub_k, kf, cap in (
            ("items", "name", 200),
            ("skills", "name", 64),
            ("effects", "name", 64),
            ("relations", "targetName", 64),
            ("tattoos", "name", 64),
            ("modifications", "name", 64),
        ):
            if isinstance(raw_c.get(sub_k), list):
                old_c[sub_k] = _merge_sublist_non_destructive(old_c.get(sub_k), raw_c[sub_k], key_field=kf, max_items=cap)

    if isinstance(patch.get("characters"), list):
        for raw_c in patch["characters"]:
            if not isinstance(raw_c, dict):
                continue
            raw_id = str(raw_c.get("id") or "").strip()
            raw_name = clean_card_generator_noise(raw_c.get("name") or "")[:48]
            raw_role = str(raw_c.get("role") or "").strip()

            # 如果 AI 返回了无名/泛称对象（如 "角色 1"）且标记为 protagonist 或匹配主角 id，精准映射回已锚定主角而不是乱建“角色 1”
            if _is_generic_placeholder_char_name(raw_name):
                if raw_id == anchored_protag_id or raw_role == "protagonist":
                    hit_p = _find_char_idx(anchored_protag_id, anchored_protag_name)
                    if hit_p is not None:
                        safe_raw = copy.deepcopy(raw_c)
                        safe_raw.pop("name", None)
                        _merge_single_char_fields(base_chars[hit_p], safe_raw)
                continue

            # 拦阻非人物卡名、场外作者名（如 小此）、忽略实体与概念道具（如 拘束展台）
            if raw_name.lower() in ignored_lower:
                continue
            if card_non_person and card_name_low and raw_name.lower() == card_name_low and not raw_c.get("locked"):
                continue

            hit_idx = _find_char_idx(raw_id, raw_name)
            if hit_idx is not None:
                _merge_single_char_fields(base_chars[hit_idx], raw_c)
            else:
                # 仅对真正合理的新增人物放行（拦截道具/概念/作者/泛称）
                is_non_p, _ = _looks_like_non_person_concept_or_object(raw_name, str(raw_c.get("bio") or ""))
                if is_non_p:
                    continue
                is_anchored_name = (
                    anchored_protag_name
                    and _canonical_person_key(raw_name) == _canonical_person_key(anchored_protag_name)
                )
                if not is_anchored_name and not is_plausible_person_name(
                    raw_name,
                    card_name=card_name,
                    card_is_non_person=card_non_person,
                    ignored_lower=ignored_lower,
                    allow_prefixed_title=True,
                ):
                    continue
                if len(base_chars) < 120:
                    new_c = copy.deepcopy(raw_c)
                    # 新增角色默认严禁擅自抢占 protagonist 位置（除非它正是锚定主角名）
                    if not is_anchored_name and str(new_c.get("role") or "") == "protagonist":
                        new_c["role"] = "major"
                    if not str(new_c.get("id") or "").strip():
                        new_c["id"] = f"char_{uuid.uuid4().hex[:8]}"
                    base_chars.append(new_c)

    # 3. 唯一主角铁律最终裁决（无论 AI 返回了什么顺序或 role，这里保证绝对且唯一正确）
    if base_chars:
        target_p_idx: Optional[int] = None
        if anchored_protag_name and not _is_generic_placeholder_char_name(anchored_protag_name):
            # 若用户明确指定了谁是主角，或列表里存在该真名角色，直接定位到它
            target_p_idx = _find_char_idx("", anchored_protag_name)
        if target_p_idx is None and anchored_protag_id:
            target_p_idx = _find_char_idx(anchored_protag_id, "")
        if target_p_idx is None:
            for i, c in enumerate(base_chars):
                if c.get("role") == "protagonist":
                    target_p_idx = i
                    break
        if target_p_idx is None:
            target_p_idx = 0

        # 如果用户显式指定了新主角（如「小糖是主角」），且之前原主角是占位名（如「角色 1」/「sssss」），
        # 先把占位原主角的背包物品与金钱无损转移给新主角，并清理掉空壳占位主角！
        if explicit_protag_requested and anchored_protag_name and not _is_generic_placeholder_char_name(anchored_protag_name):
            if target_p_idx is not None:
                p_cur = base_chars[target_p_idx]
                if _is_generic_placeholder_char_name(p_cur.get("name")):
                    p_cur["name"] = anchored_protag_name
                else:
                    # 找到可能残余的占位原主角，迁移其物品后移除
                    new_base: List[Dict[str, Any]] = []
                    for i, c in enumerate(base_chars):
                        if i != target_p_idx and c.get("role") == "protagonist" and _is_generic_placeholder_char_name(c.get("name")) and not c.get("locked"):
                            p_cur["items"] = _merge_sublist_non_destructive(p_cur.get("items"), c.get("items"), key_field="name", max_items=200)
                            if int(p_cur.get("currency") or 0) == 0 and int(c.get("currency") or 0) > 0:
                                p_cur["currency"] = c["currency"]
                            continue
                        new_base.append(c)
                    base_chars = new_base
                    target_p_idx = _find_char_idx(str(p_cur.get("id") or ""), anchored_protag_name) or 0
            else:
                # 找不到时，若原 0 号是占位主角则原地更名，否则新建唯一主角放首位
                if _is_generic_placeholder_char_name(base_chars[0].get("name")):
                    base_chars[0]["name"] = anchored_protag_name
                    target_p_idx = 0
                else:
                    base_chars.insert(
                        0,
                        normalize_character_record(
                            {
                                "id": f"char_protag_{uuid.uuid4().hex[:6]}",
                                "name": anchored_protag_name,
                                "role": "protagonist",
                                "title": "主角",
                                "relation": "本人",
                                "bio": "当前剧情唯一主角。",
                                "source": "manual",
                            },
                            0,
                            norm_items=[],
                        ),
                    )
                    target_p_idx = 0

        # 将唯一主角固定在索引 0，确保其 role="protagonist" 且名字不是“角色 1”
        protag_obj = base_chars.pop(target_p_idx)
        protag_obj["role"] = "protagonist"
        if anchored_protag_name and not _is_generic_placeholder_char_name(anchored_protag_name):
            if explicit_protag_requested or _is_generic_placeholder_char_name(protag_obj.get("name")):
                protag_obj["name"] = anchored_protag_name
        # 其余所有角色严禁拥有 role="protagonist"
        orig_roles_by_id = {
            str(c.get("id") or ""): str(c.get("role") or "major")
            for c in (latest_base.get("characters") or [])
            if isinstance(c, dict)
        }
        for other in base_chars:
            if other.get("role") == "protagonist":
                prev_r = orig_roles_by_id.get(str(other.get("id") or ""), "major")
                other["role"] = prev_r if prev_r in ("favorite", "major", "minor") else "major"
        base_chars.insert(0, protag_obj)

    if base_chars:
        merged["characters"] = base_chars

    # 4. 任务列表无损增量合并（绝不因 AI 省略没写而清空既有任务）
    if isinstance(patch.get("quests"), list):
        merged["quests"] = _merge_sublist_non_destructive(
            merged.get("quests"),
            patch["quests"],
            key_field="title",
            max_items=120,
        )
    return merged


async def run_arcadia_ai_edit(
    *,
    user_id: str,
    character_id: str,
    mode: str,
    instruction: str = "",
    requested_model: str = "",
    protagonist_name: str = "",
) -> Dict[str, Any]:
    """使用酒馆当前已有 LLM 连接执行阿卡狄亚终端「AI 编辑」：
    - mode="sync_from_chat"：读取当前会话最近剧情，增量补全人物动态状态、背包物品、任务进度与世界实况（严禁篡改已有稳定属性与唯一主角）；
    - mode="instruction"：根据玩家一句自然语言要求（如指定主角、生成传说道具、新建NPC、修改属性）精准增量更新终端 JSON 状态。
    """
    with SessionLocal() as db:
        user = db.get(User, user_id)
        ch = db.get(Character, character_id)
        if user is None or ch is None or (not ch.is_official and ch.owner_id != user.id):
            raise LookupError("角色不存在或无权访问")
        sess = db.scalar(
            select(ChatSession).where(
                ChatSession.user_id == user.id,
                ChatSession.character_id == ch.id,
            )
        )
        if sess is None:
            try:
                with db.begin_nested():
                    sess = ChatSession(user_id=user.id, character_id=ch.id)
                    db.add(sess)
                    db.flush()
                db.commit()
                db.refresh(sess)
            except IntegrityError:
                db.rollback()
                sess = db.scalar(
                    select(ChatSession).where(
                        ChatSession.user_id == user.id,
                        ChatSession.character_id == ch.id,
                    )
                )
                if sess is None:
                    raise ValueError("初始化角色会话失败，请稍后重试")

        current_state = normalize_arcadia_session_state(
            getattr(sess, "arcadia_state_json", "{}"),
            ch,
            user,
        )
        # AI 编辑前先从记忆库/世界书做一次轻量补全，确保 AI 拥有完整世界与真实剧情人物上下文
        current_state, _ = hydrate_arcadia_state_from_database(
            db, user, ch, sess, current_state, force_refresh=False
        )

        # 读取会话身份锚定配置（玩家别名/NPC别名/场外作者名/忽略实体）
        memory_db: Dict[str, Any] = {}
        try:
            parsed_mdb = json.loads(getattr(sess, "memory_db_json", "{}") or "{}")
            if isinstance(parsed_mdb, dict):
                memory_db = parsed_mdb
        except Exception:
            memory_db = {}
        identity_profiles = memory_db.get("identityProfiles") or memory_db.get("identity_profiles") or {}
        if not isinstance(identity_profiles, dict):
            identity_profiles = {}

        # 解析唯一主角锚点：前端显式框 > 指令里备注“谁是主角” > 当前已有非占位主角 > 人设/记忆库主角名
        explicit_protag_name = clean_card_generator_noise(protagonist_name)[:48]
        if _is_generic_placeholder_char_name(explicit_protag_name):
            explicit_protag_name = _extract_explicit_protagonist_from_instruction(instruction)
        explicit_protag_requested = bool(explicit_protag_name and not _is_generic_placeholder_char_name(explicit_protag_name))

        cur_chars = current_state.get("characters") if isinstance(current_state.get("characters"), list) else []
        existing_protag = next((c for c in cur_chars if isinstance(c, dict) and c.get("role") == "protagonist"), None)
        if existing_protag is None and cur_chars and isinstance(cur_chars[0], dict):
            existing_protag = cur_chars[0]

        resolved_default_protag = resolve_protagonist_name(db, user, sess, memory_db)
        if explicit_protag_requested:
            anchored_protag_name = explicit_protag_name
        elif existing_protag is not None and not _is_generic_placeholder_char_name(existing_protag.get("name")):
            anchored_protag_name = str(existing_protag.get("name") or "").strip()
        else:
            anchored_protag_name = resolved_default_protag

        # 若列表中已有对应主角名则锁定其 id，否则沿用原主角 id
        matched_anchor_char = next(
            (
                c
                for c in cur_chars
                if isinstance(c, dict)
                and anchored_protag_name
                and _canonical_person_key(str(c.get("name") or "")) == _canonical_person_key(anchored_protag_name)
            ),
            existing_protag,
        )
        anchored_protag_id = str((matched_anchor_char or {}).get("id") or "char_protagonist")

        recent_rows = db.scalars(
            select(ChatMessageEntity)
            .where(ChatMessageEntity.chat_id == sess.id)
            .order_by(ChatMessageEntity.seq.desc())
            .limit(14)
        ).all()
        recent_lines: List[str] = []
        for r in reversed(recent_rows):
            try:
                branches = json.loads(r.branches_json or '[""]')
                idx = max(0, min(int(r.active_branch_index or 0), len(branches) - 1))
                txt = str(branches[idx] or "").strip()
            except Exception:
                txt = ""
            if txt and not txt.startswith(("*生成异常", "生成异常：")):
                speaker = (anchored_protag_name or user.nickname) if r.role == "user" else ch.name
                recent_lines.append(f"{speaker}: {txt[:900]}")

        memory_bundle = load_session_native_memory_bundle(db, user, character_id=ch.id)
        conn_channel, model_label, user_snap, off_snap = resolve_sandbox_llm_target(
            db,
            user,
            requested_model=requested_model,
        )
        if conn_channel == "none" or user_snap is None:
            raise ValueError("当前酒馆尚未配置可用的云端模型，请先在「模型与语音」中启用官方模型或配置自定义 API。")

        sys_prompt = (
            "你是墨屿酒馆「阿卡狄亚终端」高精度增量数据编辑助手。你必须只返回一个合法 JSON 对象，不要包含 Markdown 代码块或任何解释。\n"
            "返回的 JSON 格式必须严格为：\n"
            '{"summary": "本次修改说明(中文)", "patch": {"world": {...可选增量}, "characters": [...仅放需要新增或更新的角色对象], "quests": [...可选增量]}}\n'
            "【绝对铁律（违反任何一条均为严重错误）】\n"
            f"1. 唯一主角锁定：本会话唯一主角是「{anchored_protag_name}」（id=\"{anchored_protag_id}\", role=\"protagonist\"）。"
            "严禁将任何其他角色设为 role=\"protagonist\"！严禁更改主角的真实姓名！严禁输出“角色 1”“未知”“主角”等泛称占位名！\n"
            "2. 严禁随机乱改属性：已存在角色的性别、年龄、种族、职业、性格、外貌、背景简介、金钱、好感、背包物品，凡剧情/指令未明确要求变动的，禁止篡改、禁止编造、禁止填 0 或“未知”覆盖！未变动角色直接在 patch.characters 中省略即可，服务端会自动无损保留。\n"
            "3. 增量补全原则：更新已有角色时必须带上其原始 id 与 name，仅填入需要新增或明确变化的字段/物品/技能/效果/部位；绝不要把已有背包物品（如分离环等）删除。\n"
            "4. 严格过滤非人物：严禁把场外作者/导演（forbiddenAuthorNames）、场景/群像卡名（ignoredNonPersonNames）、以及道具/设施/概念（如 拘束展台、分离环、豁免权）当作人物放进 characters！\n"
            "5. 每个人物 7 大模块：overview(age/gender/race/occupation/attributes)、skills、effects、body(summary/height/build/hair/eyes/clothing/condition/sensitivity/parts)、relations、tattoos、modifications 以及 items；"
            "品质 quality 只能取：普通/精良/非凡/稀有/史诗/传说/神话/禁忌。"
        )
        state_digest_json = _build_ai_edit_state_digest(
            current_state,
            anchored_protag_id=anchored_protag_id,
            anchored_protag_name=anchored_protag_name,
            identity_profiles=identity_profiles,
        )
        user_content_parts = [
            f"【唯一主角铁律】唯一主角 = 「{anchored_protag_name}」(id={anchored_protag_id})，其余所有人均为非主角（favorite/major/minor）。",
            "【当前阿卡狄亚终端精简状态（未提及角色与未提及字段由服务端自动完整保留）】\n" + state_digest_json,
        ]
        if memory_bundle.get("macroSummary"):
            user_content_parts.append("【记忆库宏观摘要】\n" + str(memory_bundle["macroSummary"])[:1800])
        if memory_bundle.get("storyEntries"):
            mem_brief = "\n".join(
                f"- {e.get('title', '')}: {str(e.get('summary') or '')[:140]}"
                for e in (memory_bundle["storyEntries"] or [])[-12:]
                if isinstance(e, dict)
            )
            if mem_brief:
                user_content_parts.append("【记忆库剧情纪要】\n" + mem_brief[:2400])
        if recent_lines:
            user_content_parts.append("【近期对话剧情】\n" + "\n".join(recent_lines)[-8000:])
        if mode == "sync_from_chat":
            user_content_parts.append(
                "【任务】请严格只根据上面的记忆库与近期对话剧情，做保守增量更新：补充剧情中新获得的随身物品/装备、新状态/着装变化、任务进展与当前场景实况。"
                "不要改动已有角色未发生变化的年龄/性别/性格/背景/金钱/好感，也不要改动唯一主角归属。"
                + (f"\n【玩家补充备注（必须严格遵守）】{instruction.strip()}" if instruction.strip() else "")
            )
        else:
            user_content_parts.append(
                f"【玩家编辑指令（只执行以下明确改动，不要擅自改动无关角色与属性）】\n{instruction.strip() or '检查并补充当前缺失的人物物品与世界状态描述'}"
            )

        prompt_messages = [
            {"role": "system", "content": sys_prompt},
            {"role": "user", "content": "\n\n".join(user_content_parts)},
        ]

        request_id = f"arcai_{uuid.uuid4().hex[:14]}"
        held = False
        if off_snap is not None:
            try:
                held = reserve(db, user.id, request_id, off_snap, prompt_messages, 6000)
            except ValueError as exc:
                raise PermissionError(str(exc)) from exc

    usage_out: Dict[str, Any] = {}
    chunks: List[str] = []
    settled = False
    try:
        try:
            async with asyncio.timeout(90.0):
                async for delta in stream_llm_completion(
                    messages=prompt_messages,
                    temperature=0.12,
                    sampling={"max_tokens": 6000},
                    user=user_snap,
                    official_model=off_snap,
                    usage_out=usage_out,
                ):
                    if delta:
                        chunks.append(delta)
        except Exception as exc:
            friendly = format_llm_user_error(
                exc,
                is_official=(off_snap is not None),
                model_label=(off_snap.display_name if off_snap is not None else ""),
            )
            raise ValueError(f"AI 编辑模型调用失败：{friendly}") from exc

        raw_out = "".join(chunks)
        if not raw_out.strip() or usage_out.get("is_demo"):
            raise ValueError("AI 编辑未返回有效结果，请检查当前模型配置后重试。")

        parsed = extract_json_object_from_llm(raw_out)
        if not isinstance(parsed, dict):
            raise ValueError("AI 编辑返回格式无法解析为结构化 JSON，请重试。")

        patch = parsed.get("patch") if isinstance(parsed.get("patch"), dict) else parsed
        summary = str(parsed.get("summary") or "已完成 AI 结构化编辑").strip()[:240]

        with SessionLocal.begin() as save_db:
            fresh_user = save_db.get(User, user_id)
            if off_snap is not None and fresh_user is not None:
                generation_hub.charge_official_usage(
                    request_id=request_id,
                    held=held,
                    db=save_db,
                    user=fresh_user,
                    official_model=off_snap,
                    prompt_messages=prompt_messages,
                    raw_completion=raw_out,
                    usage_out=usage_out,
                    commit=False,
                )
            fresh_ch = save_db.get(Character, character_id)
            fresh_sess = save_db.scalar(
                select(ChatSession).where(
                    ChatSession.user_id == user_id,
                    ChatSession.character_id == character_id,
                )
            )
            latest_base = normalize_arcadia_session_state(
                getattr(fresh_sess, "arcadia_state_json", "{}") if fresh_sess is not None else current_state,
                fresh_ch,
                fresh_user if fresh_user is not None else user_snap,  # type: ignore[arg-type]
            )
            # 代码级确定性无损增量合并（保护所有未改动角色、属性与背包，且强裁决唯一主角）
            merged = _safe_merge_arcadia_ai_patch(
                latest_base=latest_base,
                patch=patch,
                mode=mode,
                instruction=instruction,
                anchored_protag_id=anchored_protag_id,
                anchored_protag_name=anchored_protag_name,
                explicit_protag_requested=explicit_protag_requested,
                fresh_ch=fresh_ch,
                identity_profiles=identity_profiles,
            )
            merged["enabled"] = True
            norm_final = normalize_arcadia_session_state(
                merged,
                fresh_ch,
                fresh_user if fresh_user is not None else user_snap,  # type: ignore[arg-type]
            )
            if fresh_sess is not None:
                fresh_sess.arcadia_state_json = json.dumps(norm_final, ensure_ascii=False)
                # 若本次用户明确备注/指定了主角，自动持久化写入记忆库 identityProfiles.playerAliases，永久记住唯一主角
                if explicit_protag_requested and anchored_protag_name:
                    try:
                        mdb_save = json.loads(getattr(fresh_sess, "memory_db_json", "{}") or "{}")
                        if not isinstance(mdb_save, dict):
                            mdb_save = {}
                        id_prof = mdb_save.get("identityProfiles")
                        if not isinstance(id_prof, dict):
                            id_prof = {}
                        p_aliases = [str(x).strip() for x in (id_prof.get("playerAliases") or []) if str(x).strip()]
                        p_aliases = [anchored_protag_name] + [x for x in p_aliases if x.lower() != anchored_protag_name.lower()]
                        id_prof["playerAliases"] = p_aliases[:16]
                        # 同步将该名从 npcAliases 移除，避免冲突
                        n_aliases = [
                            str(x).strip()
                            for x in (id_prof.get("npcAliases") or [])
                            if str(x).strip() and str(x).strip().lower() != anchored_protag_name.lower()
                        ]
                        id_prof["npcAliases"] = n_aliases[:32]
                        mdb_save["identityProfiles"] = id_prof
                        fresh_sess.memory_db_json = json.dumps(mdb_save, ensure_ascii=False)
                    except Exception:
                        pass
        settled = True
        return {
            "ok": True,
            "summary": summary,
            "model": model_label,
            "state": norm_final,
        }
    finally:
        if held and not settled:
            try:
                with SessionLocal() as rel_db:
                    release_hold(rel_db, user_id, request_id, record=True)
                    rel_db.commit()
            except Exception:
                pass


# ─────────────────────── 5. 外接原插件官方/自建 ArcadiaItemWorkshop-v2 服务端直连与登录 ───────────────────────


def _is_public_ip_obj(ip_obj: Any) -> bool:
    if ip_obj.is_private or ip_obj.is_loopback or ip_obj.is_link_local:
        return False
    if ip_obj.is_multicast or ip_obj.is_reserved or ip_obj.is_unspecified:
        return False
    if hasattr(ip_obj, "is_global") and not ip_obj.is_global:
        return False
    return True


def validate_public_arcadia_server_url(raw_url: str) -> str:
    """校验外接阿卡狄亚原插件服务器地址：支持公网 HTTPS 与公网 HTTP（兼容原插件 v1/v2 社区服），严格拦截内网/回环 SSRF。"""
    clean = (raw_url or "").strip().rstrip("/")
    if not clean:
        raise ValueError("服务器地址不能为空")
    parsed = urlparse(clean)
    scheme = (parsed.scheme or "").lower()
    if scheme not in ("https", "http"):
        raise ValueError("服务器地址必须以 https:// 或 http:// 开头")
    if parsed.username or parsed.password:
        raise ValueError("服务器地址不允许携带嵌入凭据")
    host = (parsed.hostname or "").strip().lower()
    if not host:
        raise ValueError("服务器地址缺少合法主机名")
    if host in ("localhost", "localhost.localdomain", "ip6-localhost") or host.endswith(
        (".local", ".internal", ".localhost", ".lan", ".home")
    ):
        raise ValueError("禁止连接本地或内网地址")

    try:
        port = parsed.port
    except ValueError as exc:
        raise ValueError("服务器端口号无效") from exc
    if port is not None and (port < 1 or port > 65535):
        raise ValueError("服务器端口号超出合法范围")

    # 若主机是 IP 字面量直接判断公网性；若是域名则解析校验全部解析出的 IP 均为公网
    try:
        ip_lit = ipaddress.ip_address(host.strip("[]"))
    except ValueError:
        ip_lit = None

    if ip_lit is not None:
        if not _is_public_ip_obj(ip_lit):
            raise ValueError("禁止连接私网、回环或保留 IP 地址")
    else:
        if scheme == "https":
            # 复用原有公网 HTTPS 解析校验
            validate_public_https_url(clean)
        else:
            try:
                infos = socket.getaddrinfo(host, port or 80, type=socket.SOCK_STREAM)
            except OSError as exc:
                raise ValueError(f"无法解析外部服务器域名：{host}") from exc
            if not infos:
                raise ValueError(f"外部服务器域名无有效解析记录：{host}")
            for info in infos:
                addr_str = info[4][0]
                try:
                    ip_obj = ipaddress.ip_address(addr_str)
                except ValueError as exc:
                    raise ValueError(f"外部服务器解析结果异常：{addr_str}") from exc
                if not _is_public_ip_obj(ip_obj):
                    raise ValueError("禁止连接解析到内网或回环 IP 的域名")

    return f"{scheme}://{parsed.netloc}"


async def proxy_external_arcadia_request(
    *,
    base_url: str,
    path: str,
    method: str = "GET",
    token: str = "",
    body: Optional[Dict[str, Any]] = None,
) -> Dict[str, Any]:
    """免 CORS 安全透传至玩家配置的外部 ArcadiaItemWorkshop-v2/v1 服务端（公网 HTTP/HTTPS SSRF 校验 + 严格路径白名单 + 限长）。"""
    raw_base = (base_url or "").strip().rstrip("/")
    clean_base = await asyncio.to_thread(validate_public_arcadia_server_url, raw_base)

    clean_method = (method or "GET").strip().upper()
    if clean_method not in {"GET", "POST", "PUT", "PATCH", "DELETE"}:
        raise ValueError(f"不支持的请求方法：{clean_method}")
    raw_path = (path or "").strip()
    if any(ch in raw_path for ch in ("\r", "\n", "\x00", "\\", "#")):
        raise ValueError("接口路径包含非法控制字符")
    clean_path = "/" + raw_path.lstrip("/")
    decoded_path = clean_path
    for _ in range(4):
        nxt = unquote(decoded_path)
        if nxt == decoded_path:
            break
        decoded_path = nxt
    if (
        not clean_path.startswith("/api/")
        or not decoded_path.startswith("/api/")
        or ".." in clean_path
        or ".." in decoded_path
        or "//" in decoded_path
        or "\\" in decoded_path
        or "\x00" in decoded_path
        or "://" in clean_path
        or "://" in decoded_path
        or "@" in clean_path
        or "@" in decoded_path
    ):
        raise ValueError("仅允许转发合法的 /api/ 相对接口路径")
    headers = {"Accept": "application/json", "User-Agent": "MoyuTavern-ArcadiaClient/2.24"}
    if token.strip():
        headers["Authorization"] = f"Bearer {token.strip()}"
    async with httpx.AsyncClient(timeout=httpx.Timeout(15.0, connect=6.0), follow_redirects=False) as client:
        async with client.stream(
            method=clean_method,
            url=f"{clean_base}{clean_path}",
            headers=headers,
            json=body if clean_method in ("POST", "PUT", "PATCH") else None,
        ) as resp:
            raw_buf = bytearray()
            async for chunk in resp.aiter_bytes():
                raw_buf.extend(chunk)
                if len(raw_buf) > _UPSTREAM_MAX_BYTES:
                    raise ValueError("外部服务端响应超出 5MB 安全上限")
            raw_text = raw_buf.decode("utf-8", errors="replace")
            try:
                payload = json.loads(raw_text) if raw_text else {}
            except Exception:
                payload = {"raw": raw_text[:1000]}
            return {"ok": 200 <= resp.status_code < 300, "status": resp.status_code, "data": payload}


def _extract_upstream_error(payload: Any, fallback: str = "上游服务器返回异常") -> str:
    if isinstance(payload, dict):
        for k in ("error", "detail", "message"):
            v = str(payload.get(k) or "").strip()
            if v:
                return v[:200]
    return fallback


_EXTERNAL_PROTOCOL_CACHE: Dict[str, Tuple[float, str, Dict[str, Any]]] = {}
_EXTERNAL_PROTOCOL_TTL_SEC = 600.0


def classify_external_arcadia_protocol(health_data: Any) -> str:
    """根据原插件服务器 `/api/health` 载荷保守判定协议版本（v2 才支持 /collect、/dislike、/api/auth/redeem）。
    未明确声明 `arcadia-item-workshop-v2` 或主版本 >= 2 时一律按 v1 处理，严禁向 v1 盲发子路由触发建单 Bug！
    """
    if not isinstance(health_data, dict):
        return "v1"
    svc = str(health_data.get("service") or "").strip().lower()
    ver = str(health_data.get("version") or "").strip()
    if svc == "arcadia-item-workshop-v2" or svc.endswith("-v2"):
        return "v2"
    m = re.match(r"^v?(\d+)(?:\.(\d+))?", ver)
    if m and int(m.group(1)) >= 2:
        return "v2"
    return "v1"


def _extract_cached_origin(server_url: str) -> str:
    raw = (server_url or "").strip().rstrip("/")
    parsed = urlparse(raw)
    if parsed.scheme and parsed.netloc:
        return f"{parsed.scheme.lower()}://{parsed.netloc.lower()}"
    return raw.lower()


def _set_external_protocol_cache(server_url: str, proto: str, health_data: Optional[Dict[str, Any]] = None) -> None:
    origin = _extract_cached_origin(server_url)
    if not origin:
        return
    _EXTERNAL_PROTOCOL_CACHE[origin] = (
        time.monotonic(),
        "v2" if proto == "v2" else "v1",
        dict(health_data) if isinstance(health_data, dict) else {},
    )


async def detect_external_arcadia_protocol(
    db: Session,
    acc: ArcadiaUserAccount,
    *,
    force_probe: bool = False,
) -> str:
    """探测并缓存当前已连接原插件服务器的协议代际（'v2' | 'v1'），防止向 v1 (0.1.0) 发送 /collect 或 /dislike 触发空商品误上架。"""
    ext_base = (getattr(acc, "external_server_url", "") or "").strip().rstrip("/")
    if not ext_base:
        return "v1"
    origin = _extract_cached_origin(ext_base)

    # 1. 优先查进程内短 TTL 缓存
    if not force_probe:
        cached = _EXTERNAL_PROTOCOL_CACHE.get(origin)
        if cached is not None and (time.monotonic() - cached[0]) < _EXTERNAL_PROTOCOL_TTL_SEC:
            return cached[1]

    # 2. 次查账户快照中已持久化的协议代际（与当前 origin 匹配）
    prof_obj: Dict[str, Any] = {}
    try:
        parsed_prof = json.loads(getattr(acc, "external_profile_json", "{}") or "{}")
        if isinstance(parsed_prof, dict):
            prof_obj = parsed_prof
    except Exception:
        prof_obj = {}
    if not force_probe and prof_obj.get("serverOrigin") == origin and prof_obj.get("serverProtocol") in ("v1", "v2"):
        proto = str(prof_obj["serverProtocol"])
        _set_external_protocol_cache(ext_base, proto, prof_obj.get("serverHealth"))
        return proto

    # 3. 实时探测只读 GET /api/health（绝不产生任何写副作用），失败时保守回落 v1
    health_data: Dict[str, Any] = {}
    proto = "v1"
    try:
        h_res = await proxy_external_arcadia_request(base_url=ext_base, path="/api/health", method="GET")
        if h_res.get("ok") and isinstance(h_res.get("data"), dict):
            health_data = h_res["data"]
            proto = classify_external_arcadia_protocol(health_data)
    except Exception:
        proto = "v1"

    _set_external_protocol_cache(ext_base, proto, health_data)
    try:
        prof_obj["serverOrigin"] = origin
        prof_obj["serverProtocol"] = proto
        if health_data:
            prof_obj["serverService"] = str(health_data.get("service") or "")[:64]
            prof_obj["serverVersion"] = str(health_data.get("version") or "")[:32]
            prof_obj["serverHealth"] = {
                "service": prof_obj["serverService"],
                "version": prof_obj["serverVersion"],
            }
        acc.external_profile_json = json.dumps(prof_obj, ensure_ascii=False)
        db.flush()
    except Exception:
        pass
    return proto


def _is_accidental_v1_empty_creation(res: Dict[str, Any], target_entry_id: str) -> Optional[str]:
    """检测 v1 原服把未知子路由 POST 误当建单的铁证特征（HTTP 201 且新建空名条目，ID != 目标条目 ID），返回误建 ID 以便立刻清理。"""
    if int(res.get("status") or 0) != 201:
        return None
    data = res.get("data")
    if not isinstance(data, dict):
        return None
    item = data.get("item")
    if not isinstance(item, dict):
        return None
    created_id = str(item.get("id") or "").strip()
    created_name = str(item.get("name") or "").strip()
    created_content = str(item.get("content") or "").strip()
    if created_id and created_id != (target_entry_id or "").strip() and not created_name and not created_content:
        return created_id
    return None


async def cleanup_accidental_external_entry(
    *,
    base_url: str,
    token: str,
    accidental_id: str,
) -> None:
    """若上游异常把互动 POST 误建成空壳条目，立即静默 DELETE 清理，绝不污染公服工坊。"""
    if not accidental_id or not base_url or not token:
        return
    try:
        await proxy_external_arcadia_request(
            base_url=base_url,
            path=f"/api/worldbook/workshop/{quote(accidental_id, safe='')}",
            method="DELETE",
            token=token,
        )
    except Exception:
        pass


async def login_external_arcadia_server(
    *,
    server_url: str,
    username: str,
    password: str,
) -> Dict[str, Any]:
    """使用原插件服务器账号密码登录 ArcadiaItemWorkshop-v2/v1 服务端并换取 Bearer 会话令牌。"""
    clean_base = await asyncio.to_thread(validate_public_arcadia_server_url, server_url)
    uname = username.strip()
    if not uname or not password:
        raise ValueError("请输入原插件服务器账号与密码")
    res = await proxy_external_arcadia_request(
        base_url=clean_base,
        path="/api/auth/login",
        method="POST",
        body={"username": uname, "password": password},
    )
    data = res.get("data") if isinstance(res.get("data"), dict) else {}
    if not res.get("ok"):
        raise PermissionError(_extract_upstream_error(data, f"登录失败（HTTP {res.get('status')}）"))
    token = str(data.get("token") or data.get("accessToken") or "").strip()
    if not token:
        raise PermissionError("原插件服务器登录成功但未返回访问令牌")
    user_obj = data.get("user") if isinstance(data.get("user"), dict) else {}
    if not user_obj.get("username"):
        user_obj["username"] = uname
    # 顺带探测一次 /api/health（失败不影响登录结果，同时实时刷新协议代际缓存防止误发 v2 路由给 v1 原服）
    health: Dict[str, Any] = {}
    try:
        h_res = await proxy_external_arcadia_request(base_url=clean_base, path="/api/health", method="GET")
        if h_res.get("ok") and isinstance(h_res.get("data"), dict):
            health = h_res["data"]
    except Exception:
        pass
    _set_external_protocol_cache(clean_base, classify_external_arcadia_protocol(health), health)
    return {"ok": True, "serverUrl": clean_base, "token": token, "user": user_obj, "health": health}


async def register_external_arcadia_server(
    *,
    server_url: str,
    username: str,
    password: str,
) -> Dict[str, Any]:
    """在原插件服务器注册账号；若服务端如 ArcadiaItemWorkshop-v2 返回 201 但未带 token，则自动再登录一次拿令牌。"""
    clean_base = await asyncio.to_thread(validate_public_arcadia_server_url, server_url)
    uname = username.strip()
    if not uname or len(password) < 8:
        raise ValueError("原插件服务器要求用户名 3-32 位且密码不少于 8 位")
    res = await proxy_external_arcadia_request(
        base_url=clean_base,
        path="/api/auth/register",
        method="POST",
        body={"username": uname, "password": password},
    )
    data = res.get("data") if isinstance(res.get("data"), dict) else {}
    if not res.get("ok"):
        raise PermissionError(_extract_upstream_error(data, f"注册失败（HTTP {res.get('status')}）"))
    token = str(data.get("token") or data.get("accessToken") or "").strip()
    if token:
        user_obj = data.get("user") if isinstance(data.get("user"), dict) else {"username": uname}
        return {"ok": True, "serverUrl": clean_base, "token": token, "user": user_obj, "health": {}}
    # v2 register 返回 201 {user} 不含 token，立刻自动登录换取 token
    return await login_external_arcadia_server(server_url=clean_base, username=uname, password=password)


def normalize_upstream_chat_messages(raw_payload: Dict[str, Any], *, current_username: str = "") -> Dict[str, Any]:
    """将上游 ArcadiaItemWorkshop-v2/v1 的 /api/chat/messages 响应统一适配为墨屿终端格式。"""
    raw_list = raw_payload.get("messages")
    if not isinstance(raw_list, list):
        raw_list = raw_payload.get("items")
    if not isinstance(raw_list, list):
        raw_list = []

    messages: List[Dict[str, Any]] = []
    for m in raw_list:
        if not isinstance(m, dict):
            continue
        is_anon = bool(m.get("anonymous"))
        persona = str(m.get("persona") or "").strip()
        author = str(m.get("authorName") or m.get("username") or m.get("displayName") or "").strip()
        if is_anon:
            disp_name = "匿名旅人"
            ident_mode = "anonymous"
        elif persona:
            disp_name = persona
            ident_mode = "character"
        else:
            disp_name = author or "万界旅人"
            ident_mode = "account"

        title_obj = m.get("title") or m.get("titleBadge") or m.get("equippedTitle")
        if isinstance(title_obj, dict):
            title_badge = str(title_obj.get("name") or title_obj.get("label") or "").strip()
        else:
            title_badge = str(title_obj or "").strip()

        short_code = str(m.get("shortCode") or m.get("authorShortCode") or m.get("code") or "").strip()
        if short_code and not short_code.startswith("#"):
            short_code = f"#{short_code}"

        active_lbl = str(m.get("activeLabel") or "").strip()
        if not active_lbl and not is_anon and m.get("lastActiveAt"):
            try:
                dt = datetime.fromisoformat(str(m["lastActiveAt"]).replace("Z", "+00:00"))
                active_lbl = _format_relative_active(dt)
            except Exception:
                active_lbl = ""

        messages.append(
            {
                "id": str(m.get("id") or uuid.uuid4().hex),
                "identityMode": ident_mode,
                "displayName": disp_name,
                "worldLabel": "" if is_anon else str(m.get("world") or m.get("worldLabel") or "").strip(),
                "titleBadge": "" if is_anon else title_badge,
                "shortCode": "" if is_anon else short_code,
                "activeLabel": "" if is_anon else active_lbl,
                "content": str(m.get("content") or "").strip(),
                "isMine": bool(m.get("isMine")) or (bool(current_username) and author.lower() == current_username.lower()),
                "createdAt": str(m.get("createdAt") or m.get("created_at") or ""),
            }
        )

    # 上游消息若按时间倒序返回则统一翻转为时间正序（最新在底部）
    if len(messages) >= 2 and messages[0].get("createdAt") and messages[-1].get("createdAt"):
        if str(messages[0]["createdAt"]) > str(messages[-1]["createdAt"]):
            messages.reverse()

    ann_raw = raw_payload.get("announcement")
    announcement = None
    if isinstance(ann_raw, dict) and (ann_raw.get("title") or ann_raw.get("content") or ann_raw.get("body")):
        announcement = {
            "version": str(ann_raw.get("version") or "原服公告"),
            "title": str(ann_raw.get("title") or "原插件服务器公告"),
            "body": str(ann_raw.get("content") or ann_raw.get("body") or ""),
            "updatedAt": str(ann_raw.get("updatedAt") or ""),
        }

    creator = raw_payload.get("creator") if isinstance(raw_payload.get("creator"), dict) else {}
    points = _safe_int(creator.get("points"), -1, -1, 999999999)
    return {
        "messages": messages,
        "announcement": announcement,
        "creator": creator,
        "points": points if points >= 0 else None,
        "mutedUntil": raw_payload.get("mutedUntil"),
        "cooldownUntil": raw_payload.get("cooldownUntil"),
    }


_V1_XML_TAG_RE = re.compile(
    r"<(Item_Name|Item_Data|Origin|Price|Trigger_Keywords|Mechanism_Usage|Core_Effects|Roleplay_Scenarios|Safety_Override|AI_Directive|Quality|Category)\s*>",
    re.IGNORECASE,
)

_STANDARD_WORKSHOP_CATEGORIES = frozenset(BASELINE_VOCABULARY["types"].keys())

# v2 11 大分类 -> v1 原服合法 category 白名单（['商品','综合商品','生物','药品','改造','特殊改造','装备','武器']）
V2_TO_V1_LEGACY_CATEGORY: Dict[str, str] = {
    "装备": "装备",
    "武器": "武器",
    "改造": "改造",
    "生物": "生物",
    "消耗品": "药品",
}


def _parse_v1_xml_entry(raw_content: Any) -> Dict[str, str]:
    """解析原插件服 v1 常见的 `<Item_Name>\\n...` 文本结构（同时兼容闭合标签与仅开标签分段格式）。"""
    if not isinstance(raw_content, str):
        return {}
    s = raw_content.strip()
    if "<" not in s:
        return {}
    matches = list(_V1_XML_TAG_RE.finditer(s))
    if not matches:
        return {}
    out: Dict[str, str] = {}
    for idx, m in enumerate(matches):
        tag_key = m.group(1).lower()
        val_start = m.end()
        val_end = matches[idx + 1].start() if idx + 1 < len(matches) else len(s)
        seg = s[val_start:val_end]
        # 剥离可能存在的对应闭合标签 </Item_Name>
        seg = re.sub(rf"</\s*{re.escape(m.group(1))}\s*>[\s\S]*$", "", seg, flags=re.IGNORECASE).strip()
        if seg and tag_key not in out:
            out[tag_key] = seg
    return out


def _infer_standard_product_category(raw_cat: str, name: str, text_blob: str = "") -> str:
    """将上游商品分类（含 v1 的 商品/综合商品/药品/特殊改造 等）归一化到 11 大标准分类，便于准确筛选。"""
    c = (raw_cat or "").strip()
    if c in _STANDARD_WORKSHOP_CATEGORIES:
        return c
    if c == "药品":
        return "消耗品"
    if c == "特殊改造":
        return "改造"

    # 优先检查标题显式前缀，如「改造: 完美身材药剂」「纹身：星环刻印」「装备: ...」
    clean_name = (name or "").strip()
    prefix_m = re.match(r"^\s*([^\s:：/]{1,6})\s*[:：]", clean_name)
    if prefix_m:
        pref = prefix_m.group(1).strip()
        if pref in _STANDARD_WORKSHOP_CATEGORIES:
            return pref
        if pref in ("药品", "药剂", "药水"):
            return "消耗品"
        if pref == "特殊改造":
            return "改造"

    # 针对「商品 / 综合商品 / 空值」优先依据名称匹配分类，未命中再结合简要文本推断，兜底归入「道具」
    name_low = clean_name.lower()
    blob_low = (text_blob or "")[:160].lower()
    keyword_rules = (
        ("纹身", ("纹身", "刺青", "淫纹", "刻印", "契约印", "灵纹", "魔纹", "tattoo")),
        ("改造", ("改造", "义体", "植入", "血清", "基因编辑", "身体改造", "潜能塑态", "cyberware")),
        ("饰品", ("项链", "手镯", "手链", "戒指", "指环", "耳环", "耳钉", "项圈", "胸针", "发卡", "发饰", "挂坠", "吊坠", "饰品")),
        ("装备", ("cos服", "礼服", "服装", "衣橱", "战甲", "盔甲", "护甲", "制服", "外套", "披风", "斗篷", "靴子", "手套", "幻形衣", "装备", "服装套装")),
        ("武器", ("长剑", "短剑", "匕首", "太刀", "步枪", "手枪", "狙击", "法杖", "魔杖", "长矛", "弓箭", "镰刀", "武器", "光刃")),
        ("消耗品", ("药剂", "药水", "丹药", "胶囊", "药丸", "食物", "饮料", "试剂", "药膏", "卷轴", "消耗品", "一次性")),
        ("生物", ("宠物", "魔宠", "使魔", "召唤兽", "史莱姆", "幼龙", "生物", "活体", "坐骑")),
        ("材料", ("矿石", "结晶", "晶核", "原材料", "素材", "合金", "布料", "草药")),
        ("纪念品", ("纪念", "徽章", "笔记", "日记", "手札", "相片", "明信片", "信物", "印信")),
    )
    for target_cat, kws in keyword_rules:
        if any(k in name_low for k in kws):
            return target_cat
    for target_cat, kws in keyword_rules:
        if any(k in blob_low for k in kws):
            return target_cat
    return "道具"


def filter_workshop_items(
    items: List[Dict[str, Any]],
    *,
    product_category: str = "",
    item_type: str = "",
    quality: str = "",
    tag: str = "",
    q: str = "",
    mine: bool = False,
    current_username: str = "",
) -> List[Dict[str, Any]]:
    """统一兜底筛选器：无论上游原插件服是 v2 还是不认 productCategory/quality 的 v1，
    返回给前端的每一条工坊商品都 100% 严格符合所选分类、品质、标签与关键词条件。"""
    cat_f = (product_category or "").strip()
    if cat_f == "全部":
        cat_f = ""
    type_f = (item_type or "").strip()
    if type_f == "全部":
        type_f = ""
    qual_f = (quality or "").strip()
    if qual_f == "全部":
        qual_f = ""
    tag_f = (tag or "").strip().lower()
    q_low = (q or "").strip().lower()
    cur_u = (current_username or "").strip().lower()

    out: List[Dict[str, Any]] = []
    for it in items:
        if not isinstance(it, dict):
            continue
        if mine:
            is_mine_flag = bool(it.get("isMine")) or (
                bool(cur_u) and str(it.get("authorName") or "").strip().lower() == cur_u
            )
            if not is_mine_flag:
                continue
        if cat_f and str(it.get("productCategory") or "").strip() != cat_f:
            continue
        if type_f and str(it.get("itemType") or "").strip() != type_f:
            continue
        if qual_f and str(it.get("quality") or "").strip() != qual_f:
            continue
        if tag_f:
            tags_low = [str(t).strip().lower() for t in (it.get("tags") or []) if str(t).strip()]
            if tag_f not in tags_low:
                continue
        if q_low:
            hay = " ".join(
                [
                    str(it.get("name") or ""),
                    str(it.get("authorName") or ""),
                    str(it.get("summary") or ""),
                    str(it.get("worldName") or ""),
                    str(it.get("productCategory") or ""),
                    str(it.get("itemType") or ""),
                    " ".join(str(t) for t in (it.get("tags") or [])),
                ]
            ).lower()
            if q_low not in hay:
                continue
        out.append(it)
    return out


def _parse_upstream_item_package(raw_entry: Dict[str, Any]) -> Dict[str, Any]:
    """从上游 v2 worldbook/default-item 记录里解析出结构化 package（兼容 JSON content 与已展开字段）。"""
    content = raw_entry.get("content")
    if isinstance(content, dict):
        return content
    if isinstance(content, str) and content.strip():
        s = content.strip()
        # 尝试直接解析 JSON，或提取文本里的 JSON 块
        try:
            obj = json.loads(s)
            if isinstance(obj, dict):
                return obj
        except Exception:
            pass
        m = re.search(r"\{[\s\S]*\}", s)
        if m:
            try:
                obj = json.loads(m.group(0))
                if isinstance(obj, dict):
                    return obj
            except Exception:
                pass
    return {}


def make_external_scope_key(server_url: str, external_username: str = "") -> str:
    """生成「原插件服务器 origin + 原服用户名」的稳定隔离指纹，防止跨服或切换账号时已收录状态串台。"""
    raw_url = (server_url or "").strip().rstrip("/")
    parsed = urlparse(raw_url)
    origin = f"{(parsed.scheme or 'http').lower()}://{(parsed.netloc or raw_url).lower()}"
    uname = (external_username or "").strip().lower()
    raw_key = f"{origin}|{uname}"
    return hashlib.sha256(raw_key.encode("utf-8")).hexdigest()[:12]


def extract_upstream_license_items(raw_payload: Any) -> List[Dict[str, Any]]:
    """从原插件服务器 `/api/archive?kind=license` 响应中提取标准化已收录授权记录列表。"""
    if not isinstance(raw_payload, dict):
        return []
    raw_list = raw_payload.get("items")
    if not isinstance(raw_list, list):
        raw_list = raw_payload.get("licenses")
    if not isinstance(raw_list, list):
        raw_list = raw_payload.get("entries")
    if not isinstance(raw_list, list):
        raw_list = raw_payload.get("data") if isinstance(raw_payload.get("data"), list) else []

    out: List[Dict[str, Any]] = []
    for row in raw_list:
        if not isinstance(row, dict):
            continue
        eid = str(row.get("entryId") or row.get("entry_id") or row.get("id") or "").strip()
        if not eid:
            continue
        pkg = _parse_upstream_item_package(row)
        meta = pkg.get("meta") if isinstance(pkg.get("meta"), dict) else {}
        item_blk = pkg.get("item") if isinstance(pkg.get("item"), dict) else {}
        out.append(
            {
                "entryId": eid,
                "name": str(
                    row.get("name")
                    or item_blk.get("item_name")
                    or item_blk.get("name")
                    or meta.get("name")
                    or "原服已收录道具"
                ).strip(),
                "authorName": str(row.get("authorName") or row.get("author_name") or meta.get("author") or "").strip(),
                "category": str(
                    row.get("productCategory")
                    or meta.get("product_category")
                    or row.get("category")
                    or item_blk.get("category")
                    or ""
                ).strip(),
                "quality": str(row.get("quality") or item_blk.get("quality") or meta.get("quality") or "普通").strip(),
                "redeemPrice": _safe_int(
                    row.get("redeemPrice")
                    if row.get("redeemPrice") is not None
                    else meta.get("redeem_price", 0),
                    0,
                    0,
                    999999999,
                ),
                "hasNewVersion": False,
                "snapshot": pkg,
                "collectedAt": str(row.get("collectedAt") or row.get("createdAt") or row.get("updatedAt") or ""),
                "source": "external",
            }
        )
    return out


def record_external_workshop_collection(
    db: Session,
    user_id: str,
    *,
    server_url: str,
    external_username: str,
    entry_id: str,
    item_meta: Optional[Dict[str, Any]] = None,
    raw_upstream: Optional[Dict[str, Any]] = None,
) -> ArcadiaArchiveRecord:
    """将原插件服已成功收录的条目幂等持久化到墨屿归档表（kind='ext_license'），
    确保切换页签、刷新或上游列表未回传 owned 时依然永久保持「已收录」并在档案页可见。"""
    clean_eid = (entry_id or "").strip()
    scope_hash = make_external_scope_key(server_url, external_username)
    rec_key = f"{scope_hash}:{clean_eid}"[:96]
    meta_in = item_meta if isinstance(item_meta, dict) else {}
    up_in = raw_upstream if isinstance(raw_upstream, dict) else {}
    up_item = up_in.get("item") if isinstance(up_in.get("item"), dict) else {}
    pkg = meta_in.get("package") if isinstance(meta_in.get("package"), dict) else {}
    if not pkg and up_item:
        pkg = _parse_upstream_item_package(up_item)
    pkg_meta = pkg.get("meta") if isinstance(pkg.get("meta"), dict) else {}
    pkg_item = pkg.get("item") if isinstance(pkg.get("item"), dict) else {}

    title = str(
        meta_in.get("name")
        or up_item.get("name")
        or pkg_item.get("item_name")
        or pkg_meta.get("name")
        or clean_eid
    ).strip()[:160]
    author_name = str(
        meta_in.get("authorName")
        or up_item.get("authorName")
        or pkg_meta.get("author")
        or ""
    ).strip()[:80]
    raw_content_text = str(meta_in.get("rawContent") or up_item.get("content") or "").strip()[:16000]
    v1_xml = _parse_v1_xml_entry(raw_content_text) if (not pkg and raw_content_text) else {}
    raw_cat = str(
        meta_in.get("productCategory")
        or pkg_meta.get("product_category")
        or v1_xml.get("category")
        or meta_in.get("category")
        or ""
    ).strip()
    category = _infer_standard_product_category(
        raw_cat,
        title,
        f"{v1_xml.get('item_data', '')} {v1_xml.get('trigger_keywords', '')}",
    )[:32]
    quality = str(
        meta_in.get("quality")
        or pkg_item.get("quality")
        or pkg_meta.get("quality")
        or v1_xml.get("quality")
        or "普通"
    ).strip()[:24]
    if quality not in ARCADIA_QUALITIES:
        quality = "普通"
    raw_tags = meta_in.get("tags") or pkg_meta.get("tags") or []
    tags_list = [str(t).strip()[:32] for t in raw_tags if str(t).strip()][:16] if isinstance(raw_tags, list) else []
    if not tags_list and v1_xml.get("trigger_keywords"):
        tags_list = [
            t.strip()[:32]
            for t in re.split(r"[,，、;；\s]+", v1_xml["trigger_keywords"])
            if t.strip()
        ][:12]
    scope_val = str(meta_in.get("scope") or "workshop").strip()
    if scope_val not in ("workshop", "default_item"):
        scope_val = "workshop"
    redeem_price = _safe_int(
        meta_in.get("redeemPrice")
        if meta_in.get("redeemPrice") is not None
        else pkg_meta.get("redeem_price", 0),
        0,
        0,
        999999999,
    )
    summary_text = str(
        meta_in.get("summary")
        or (pkg.get("display") or {}).get("summary")
        or v1_xml.get("item_data")
        or v1_xml.get("core_effects")
        or (raw_content_text[:220] if raw_content_text else "")
    ).strip()[:240]
    now_iso = datetime.now(timezone.utc).isoformat()
    payload = {
        "entryId": clean_eid,
        "scope": scope_val,
        "scopeHash": scope_hash,
        "serverUrl": (server_url or "").strip().rstrip("/"),
        "externalUsername": (external_username or "").strip(),
        "name": title,
        "authorName": author_name,
        "category": category,
        "itemType": str(meta_in.get("itemType") or pkg_item.get("item_type") or "特殊道具").strip()[:32],
        "quality": quality,
        "tags": tags_list,
        "pointPrice": _safe_int(meta_in.get("pointPrice"), 0, 0, 999999999),
        "redeemPrice": redeem_price,
        "worldName": str(meta_in.get("worldName") or pkg_meta.get("world_name") or "阿卡狄亚原服").strip()[:80],
        "summary": summary_text,
        "rawContent": raw_content_text,
        "likesCount": _safe_int(meta_in.get("likesCount"), 0, 0, 999999999),
        "downloadsCount": _safe_int(meta_in.get("downloadsCount"), 0, 0, 999999999),
        "snapshot": pkg,
        "collectedAt": now_iso,
        "source": "external",
    }

    existing = db.scalar(
        select(ArcadiaArchiveRecord).where(
            ArcadiaArchiveRecord.user_id == user_id,
            ArcadiaArchiveRecord.kind == "ext_license",
            ArcadiaArchiveRecord.record_key == rec_key,
        )
    )
    if existing is not None:
        existing.title = title
        existing.data_json = json.dumps(payload, ensure_ascii=False)
        existing.revision = int(existing.revision or 1) + 1
        existing.updated_at = datetime.now(timezone.utc)
        return existing
    rec = ArcadiaArchiveRecord(
        user_id=user_id,
        kind="ext_license",
        record_key=rec_key,
        title=title,
        data_json=json.dumps(payload, ensure_ascii=False),
        revision=1,
    )
    db.add(rec)
    return rec


def load_external_collected_ids(
    db: Session,
    user_id: str,
    *,
    server_url: str,
    external_username: str = "",
) -> set[str]:
    """加载当前用户在指定原插件服务器账号下已收录的全部条目 ID 集合（同时兼容首次未补齐用户名时的历史记录）。"""
    prefixes = [f"{make_external_scope_key(server_url, external_username)}:"]
    if (external_username or "").strip():
        anon_prefix = f"{make_external_scope_key(server_url, '')}:"
        if anon_prefix not in prefixes:
            prefixes.append(anon_prefix)
    cond = (
        or_(*(ArcadiaArchiveRecord.record_key.like(f"{p}%") for p in prefixes))
        if len(prefixes) > 1
        else ArcadiaArchiveRecord.record_key.like(f"{prefixes[0]}%")
    )
    rows = db.scalars(
        select(ArcadiaArchiveRecord).where(
            ArcadiaArchiveRecord.user_id == user_id,
            ArcadiaArchiveRecord.kind == "ext_license",
            cond,
        )
    ).all()
    ids: set[str] = set()
    for r in rows:
        try:
            d = json.loads(r.data_json or "{}")
            eid = str(d.get("entryId") or "").strip()
            if eid:
                ids.add(eid)
                continue
        except Exception:
            pass
        for p in prefixes:
            if r.record_key.startswith(p):
                tail = r.record_key[len(p) :].strip()
                if tail:
                    ids.add(tail)
                break
    return ids


def serialize_external_license_as_local_workshop_item(rec: ArcadiaArchiveRecord) -> Optional[Dict[str, Any]]:
    """将用户持久化的原插件服已收录归档记录（kind='ext_license'）还原为本地市场完整商品对象，
    确保切换至墨屿本地服或退出原服离线后，已收录道具依然保存在本地市场中、支持筛选/看详情/兑换入袋。"""
    try:
        d = json.loads(rec.data_json or "{}")
        if not isinstance(d, dict):
            return None
    except Exception:
        return None
    eid = str(d.get("entryId") or "").strip()
    if not eid:
        return None
    name = str(d.get("name") or rec.title or "已收录道具").strip()[:160]
    if not name:
        return None

    raw_content_text = str(d.get("rawContent") or "").strip()[:16000]
    pkg = d.get("snapshot") if isinstance(d.get("snapshot"), dict) else {}
    pkg_meta = pkg.get("meta") if isinstance(pkg.get("meta"), dict) else {}
    pkg_item = pkg.get("item") if isinstance(pkg.get("item"), dict) else {}
    pkg_disp = pkg.get("display") if isinstance(pkg.get("display"), dict) else {}
    pkg_lore = pkg.get("lore") if isinstance(pkg.get("lore"), dict) else {}
    if not raw_content_text:
        raw_content_text = str(pkg_lore.get("raw_content") or "").strip()[:16000]

    v1_xml = _parse_v1_xml_entry(raw_content_text) if raw_content_text else {}
    raw_cat = str(
        d.get("category")
        or pkg_meta.get("product_category")
        or v1_xml.get("category")
        or pkg_item.get("category")
        or ""
    ).strip()
    cat = _infer_standard_product_category(
        raw_cat,
        name,
        f"{v1_xml.get('item_data', '')} {v1_xml.get('trigger_keywords', '')}",
    )
    item_type = str(
        d.get("itemType")
        or pkg_item.get("item_type")
        or pkg_meta.get("item_type")
        or "特殊道具"
    ).strip()[:32] or "特殊道具"
    quality = str(
        d.get("quality")
        or pkg_item.get("quality")
        or pkg_meta.get("quality")
        or v1_xml.get("quality")
        or "普通"
    ).strip()
    if quality not in ARCADIA_QUALITIES:
        quality = "普通"

    raw_tags = d.get("tags") or pkg_meta.get("tags") or []
    tags = [str(t).strip() for t in raw_tags if str(t).strip()][:16] if isinstance(raw_tags, list) else []
    if not tags and v1_xml.get("trigger_keywords"):
        tags = [
            t.strip()
            for t in re.split(r"[,，、;；\s]+", v1_xml["trigger_keywords"])
            if t.strip()
        ][:12]

    author_name = str(d.get("authorName") or pkg_meta.get("author") or "原服作者").strip()
    point_price = _safe_int(d.get("pointPrice"), 0, 0, 999999999)
    redeem_price = _safe_int(
        d.get("redeemPrice") if d.get("redeemPrice") is not None else pkg_meta.get("redeem_price", 0),
        0,
        0,
        999999999,
    )
    summary = str(
        d.get("summary")
        or pkg_disp.get("summary")
        or pkg_lore.get("mechanism_usage")
        or v1_xml.get("item_data")
        or v1_xml.get("core_effects")
        or (raw_content_text[:220] if raw_content_text else "")
    ).strip()[:240]

    # 老记录如果 snapshot 为空但有 rawContent，自动还原结构化 package 供详情弹窗和离线兑换完整读取
    if not pkg and v1_xml:
        v1_effs = [
            ln.strip().lstrip("-•·* ")
            for ln in (v1_xml.get("core_effects") or "").splitlines()
            if ln.strip()
        ][:32]
        pkg = {
            "meta": {
                "author": author_name,
                "product_category": cat,
                "redeem_price": redeem_price,
                "point_price": point_price,
                "tags": tags,
            },
            "item": {
                "item_name": name,
                "category": cat,
                "item_type": item_type,
                "quality": quality,
                "effect": v1_effs,
            },
            "display": {
                "summary": summary,
                "description": (v1_xml.get("item_data") or summary).strip()[:4000],
            },
            "lore": {
                "origin": (v1_xml.get("origin") or "").strip()[:1000],
                "mechanism_usage": (v1_xml.get("mechanism_usage") or "").strip()[:4000],
                "roleplay_scenarios": (v1_xml.get("roleplay_scenarios") or "").strip()[:3000],
                "trigger_keywords": (v1_xml.get("trigger_keywords") or "").strip()[:600],
                "ai_directive": (v1_xml.get("ai_directive") or "").strip()[:1500],
                "raw_content": raw_content_text,
            },
        }
    elif not pkg and raw_content_text:
        pkg = {
            "meta": {
                "author": author_name,
                "product_category": cat,
                "redeem_price": redeem_price,
                "point_price": point_price,
                "tags": tags,
            },
            "item": {
                "item_name": name,
                "category": cat,
                "item_type": item_type,
                "quality": quality,
                "effect": [],
            },
            "display": {"summary": summary, "description": raw_content_text[:4000]},
            "lore": {"raw_content": raw_content_text},
        }
    elif pkg and raw_content_text and not pkg_lore.get("raw_content"):
        pkg = {**pkg, "lore": {**pkg_lore, "raw_content": raw_content_text}}

    scope_val = str(d.get("scope") or "workshop").strip()
    if scope_val not in ("workshop", "default_item"):
        scope_val = "workshop"
    collected_at = str(
        d.get("collectedAt")
        or (rec.updated_at.isoformat() if rec.updated_at else "")
        or (rec.created_at.isoformat() if rec.created_at else "")
    )
    return {
        "id": eid,
        "scope": scope_val,
        "source": "local_cached",
        "offlineCached": True,
        "archiveRecordId": rec.id,
        "externalServerUrl": str(d.get("serverUrl") or ""),
        "externalUsername": str(d.get("externalUsername") or ""),
        "authorUserId": "",
        "authorName": author_name,
        "isMine": False,
        "name": name,
        "productCategory": cat,
        "itemType": item_type,
        "quality": quality,
        "tags": tags,
        "pointPrice": point_price,
        "redeemPrice": redeem_price,
        "worldName": str(d.get("worldName") or pkg_meta.get("world_name") or "阿卡狄亚原服"),
        "summary": summary,
        "rawContent": raw_content_text,
        "package": pkg,
        "likesCount": _safe_int(d.get("likesCount"), 0, 0),
        "dislikesCount": 0,
        "downloadsCount": _safe_int(d.get("downloadsCount"), 0, 0),
        "collectionsCount": 1,
        "status": "published",
        "revision": int(rec.revision or 1),
        "myVote": "",
        "owned": True,
        "favorite": False,
        "createdAt": collected_at,
        "updatedAt": collected_at,
    }


def load_user_collected_external_workshop_items(
    db: Session,
    user_id: str,
    *,
    limit: int = 300,
) -> List[Dict[str, Any]]:
    """加载当前用户从任意原插件服务器收录并落盘本地的全部离线商品（离线/退出原服后依然永久保留）。"""
    rows = list(
        db.scalars(
            select(ArcadiaArchiveRecord)
            .where(
                ArcadiaArchiveRecord.user_id == user_id,
                ArcadiaArchiveRecord.kind == "ext_license",
            )
            .order_by(desc(ArcadiaArchiveRecord.updated_at))
            .limit(max(1, min(500, int(limit or 300))))
        ).all()
    )
    out: List[Dict[str, Any]] = []
    seen_eids: set[str] = set()
    for rec in rows:
        item = serialize_external_license_as_local_workshop_item(rec)
        if item is None:
            continue
        eid = item["id"]
        if eid in seen_eids:
            continue
        seen_eids.add(eid)
        out.append(item)
    return out


def find_user_collected_external_workshop_item(
    db: Session,
    user_id: str,
    entry_id: str,
) -> Optional[Dict[str, Any]]:
    """按 entryId（或 archiveRecordId）精确查找用户已离线落盘的原服收录商品。"""
    clean_id = (entry_id or "").strip()
    if not clean_id:
        return None
    for item in load_user_collected_external_workshop_items(db, user_id, limit=500):
        if item["id"] == clean_id or item.get("archiveRecordId") == clean_id:
            return item
    return None


def delete_user_collected_external_workshop_item(
    db: Session,
    user_id: str,
    entry_id: str,
) -> int:
    """将指定原服收录商品从当前用户的本地市场缓存中移出（不影响原插件服务器上的数据）。"""
    clean_id = (entry_id or "").strip()
    if not clean_id:
        return 0
    rows = list(
        db.scalars(
            select(ArcadiaArchiveRecord).where(
                ArcadiaArchiveRecord.user_id == user_id,
                ArcadiaArchiveRecord.kind == "ext_license",
            )
        ).all()
    )
    removed = 0
    for rec in rows:
        matched = rec.id == clean_id or rec.record_key.endswith(f":{clean_id}")
        if not matched:
            try:
                d = json.loads(rec.data_json or "{}")
                if isinstance(d, dict) and str(d.get("entryId") or "").strip() == clean_id:
                    matched = True
            except Exception:
                pass
        if matched:
            db.delete(rec)
            removed += 1
    return removed


def normalize_upstream_workshop_items(
    raw_payload: Dict[str, Any],
    *,
    scope: str = "workshop",
    current_username: str = "",
    owned_ids: Optional[set[str]] = None,
) -> List[Dict[str, Any]]:
    """将上游 /api/worldbook/workshop 或 /api/default-items 的条目标准化为墨屿兑换中心商品格式。"""
    raw_items = raw_payload.get("items")
    if not isinstance(raw_items, list):
        raw_items = raw_payload.get("entries")
    if not isinstance(raw_items, list):
        raw_items = raw_payload.get("data") if isinstance(raw_payload.get("data"), list) else []

    out: List[Dict[str, Any]] = []
    for row in raw_items:
        if not isinstance(row, dict):
            continue
        pkg = _parse_upstream_item_package(row)
        v1_xml = _parse_v1_xml_entry(row.get("content")) if not pkg else {}
        meta = pkg.get("meta") if isinstance(pkg.get("meta"), dict) else {}
        item_blk = pkg.get("item") if isinstance(pkg.get("item"), dict) else {}
        disp = pkg.get("display") if isinstance(pkg.get("display"), dict) else {}
        lore = pkg.get("lore") if isinstance(pkg.get("lore"), dict) else {}

        eid = str(row.get("id") or row.get("defaultItemId") or row.get("entryId") or "").strip()
        v1_name = ""
        if v1_xml.get("item_name"):
            first_line = v1_xml["item_name"].splitlines()[0].strip()
            v1_name = re.sub(r"^(?:物品名称|名称|道具名称)\s*[:：]\s*", "", first_line).strip()
        name = str(
            row.get("name")
            or item_blk.get("item_name")
            or item_blk.get("name")
            or meta.get("name")
            or v1_name
            or "未命名道具"
        ).strip()
        if not eid or not name:
            continue

        author_name = str(
            row.get("authorName")
            or row.get("author")
            or meta.get("author")
            or ("主线工坊" if scope == "default_item" else "原服作者")
        ).strip()
        raw_cat = str(
            row.get("productCategory")
            or meta.get("product_category")
            or v1_xml.get("category")
            or row.get("category")
            or item_blk.get("category")
            or ""
        ).strip()
        v1_hint_text = " ".join(
            part for part in (v1_name, v1_xml.get("item_data", ""), v1_xml.get("trigger_keywords", "")) if part
        )
        cat = _infer_standard_product_category(raw_cat, name, v1_hint_text)
        item_type = str(
            row.get("itemType")
            or item_blk.get("item_type")
            or meta.get("item_type")
            or "特殊道具"
        ).strip()
        quality = str(
            row.get("quality")
            or item_blk.get("quality")
            or meta.get("quality")
            or v1_xml.get("quality")
            or ""
        ).strip()
        if quality not in ARCADIA_QUALITIES and v1_xml:
            q_hay = f"{v1_xml.get('item_data', '')} {v1_name}"
            for q_cand in ("禁忌", "神话", "传说", "史诗", "稀有", "非凡", "精良", "普通"):
                if f"品质：{q_cand}" in q_hay or f"品质:{q_cand}" in q_hay or f"[{q_cand}]" in q_hay or f"【{q_cand}】" in q_hay:
                    quality = q_cand
                    break
        if quality not in ARCADIA_QUALITIES:
            quality = "普通"

        raw_tags = row.get("tags") or meta.get("tags") or []
        tags = [str(t).strip() for t in raw_tags if str(t).strip()][:16] if isinstance(raw_tags, list) else []
        if not tags and v1_xml.get("trigger_keywords"):
            tags = [
                t.strip()
                for t in re.split(r"[,，、;；\s]+", v1_xml["trigger_keywords"])
                if t.strip()
            ][:12]

        point_price = _safe_int(
            row.get("pointPrice") if row.get("pointPrice") is not None else meta.get("point_price"),
            0,
            0,
            999999999,
        )
        v1_price = 0
        if v1_xml.get("price"):
            pm = re.search(r"\d+", v1_xml["price"])
            if pm:
                v1_price = _safe_int(pm.group(0), 0, 0, 999999999)
        redeem_price = _safe_int(
            row.get("redeemPrice")
            if row.get("redeemPrice") is not None
            else (
                row.get("price")
                if row.get("price") is not None
                else meta.get("redeem_price", v1_price if v1_xml else point_price)
            ),
            0,
            0,
            999999999,
        )
        raw_content_text = str(row.get("content") or row.get("rawContent") or "").strip()[:16000]
        v1_summary = ""
        if v1_xml:
            v1_summary = (
                v1_xml.get("item_data")
                or v1_xml.get("core_effects")
                or v1_xml.get("mechanism_usage")
                or v1_name
                or ""
            ).strip()
        summary = str(
            row.get("summary")
            or disp.get("summary")
            or lore.get("mechanism_usage")
            or v1_summary
            or (raw_content_text[:220] if not pkg else "")
        ).strip()[:240]
        if not pkg and v1_xml:
            v1_effs = [
                ln.strip().lstrip("-•·* ")
                for ln in (v1_xml.get("core_effects") or "").splitlines()
                if ln.strip()
            ][:32]
            pkg = {
                "meta": {
                    "author": author_name,
                    "product_category": cat,
                    "redeem_price": redeem_price,
                    "point_price": point_price,
                    "tags": tags,
                },
                "item": {
                    "item_name": v1_name or name,
                    "category": cat,
                    "item_type": item_type,
                    "quality": quality,
                    "effect": v1_effs,
                },
                "display": {
                    "summary": summary,
                    "description": (v1_xml.get("item_data") or summary).strip()[:4000],
                },
                "lore": {
                    "origin": (v1_xml.get("origin") or "").strip()[:1000],
                    "mechanism_usage": (v1_xml.get("mechanism_usage") or "").strip()[:4000],
                    "roleplay_scenarios": (v1_xml.get("roleplay_scenarios") or "").strip()[:3000],
                    "trigger_keywords": (v1_xml.get("trigger_keywords") or "").strip()[:600],
                    "ai_directive": (v1_xml.get("ai_directive") or "").strip()[:1500],
                    "raw_content": raw_content_text,
                },
            }
        elif pkg and raw_content_text:
            pkg_lore = pkg.get("lore") if isinstance(pkg.get("lore"), dict) else {}
            if not pkg_lore.get("raw_content"):
                pkg = {**pkg, "lore": {**pkg_lore, "raw_content": raw_content_text}}
        elif not pkg and raw_content_text:
            pkg = {
                "meta": {"author": author_name, "product_category": cat, "redeem_price": redeem_price, "point_price": point_price},
                "item": {"item_name": name, "category": cat, "item_type": item_type, "quality": quality, "effect": []},
                "display": {"summary": summary, "description": raw_content_text[:4000]},
                "lore": {"raw_content": raw_content_text},
            }

        my_vote = str(row.get("myVote") or row.get("viewerReaction") or "").strip()
        if not my_vote:
            if row.get("liked"):
                my_vote = "like"
            elif row.get("disliked"):
                my_vote = "dislike"

        is_owned_upstream = any(
            bool(row.get(k))
            for k in (
                "collected",
                "owned",
                "isOwned",
                "isCollected",
                "hasCollected",
                "viewerOwned",
                "viewerCollected",
                "userCollected",
                "licensed",
            )
        )
        out.append(
            {
                "id": eid,
                "scope": scope,
                "source": "external",
                "authorUserId": str(row.get("authorId") or ""),
                "authorName": author_name,
                "isMine": bool(row.get("isMine")) or (bool(current_username) and author_name.lower() == current_username.lower()),
                "name": name,
                "productCategory": cat,
                "itemType": item_type,
                "quality": quality,
                "tags": tags,
                "pointPrice": point_price,
                "redeemPrice": redeem_price,
                "worldName": str(row.get("worldName") or meta.get("world_name") or "阿卡狄亚原服"),
                "summary": summary,
                "rawContent": raw_content_text,
                "package": pkg,
                "likesCount": _safe_int(row.get("likeCount") if row.get("likeCount") is not None else row.get("likesCount"), 0, 0),
                "dislikesCount": _safe_int(row.get("dislikeCount") if row.get("dislikeCount") is not None else row.get("dislikesCount"), 0, 0),
                "downloadsCount": _safe_int(row.get("downloadCount") if row.get("downloadCount") is not None else row.get("downloadsCount"), 0, 0),
                "collectionsCount": _safe_int(row.get("collectCount") if row.get("collectCount") is not None else row.get("collectionsCount"), 0, 0),
                "status": str(row.get("moderationStatus") or row.get("status") or "published"),
                "revision": _safe_int(row.get("revision"), 1, 1),
                "myVote": my_vote,
                "owned": bool(is_owned_upstream or (owned_ids is not None and eid in owned_ids) or scope == "default_item"),
                "favorite": bool(row.get("favorite")),
                "createdAt": str(row.get("createdAt") or ""),
                "updatedAt": str(row.get("updatedAt") or ""),
            }
        )
    return out


def load_arcadia_archive_bundle(
    db: Session,
    user: User,
    character_id: str = "",
    *,
    external_licenses: Optional[List[Dict[str, Any]]] = None,
) -> Dict[str, Any]:
    """汇总「档案」标签页数据：按 kind 独立分页查询，杜绝流水挤出私人道具与草稿。"""
    memory_bundle = load_session_native_memory_bundle(db, user, character_id=character_id)

    def _serialize_recs(recs: List[ArcadiaArchiveRecord]) -> List[Dict[str, Any]]:
        out_list: List[Dict[str, Any]] = []
        for rec in recs:
            try:
                data_obj = json.loads(rec.data_json or "{}")
            except Exception:
                data_obj = {}
            out_list.append(
                {
                    "id": rec.id,
                    "key": rec.record_key,
                    "title": rec.title,
                    "amount": int(rec.amount or 0),
                    "balance": int(rec.balance_after or 0),
                    "data": data_obj,
                    "revision": int(rec.revision or 1),
                    "createdAt": rec.created_at.isoformat() if rec.created_at else "",
                    "updatedAt": rec.updated_at.isoformat() if rec.updated_at else "",
                }
            )
        return out_list

    private_rows = list(
        db.scalars(
            select(ArcadiaArchiveRecord)
            .where(ArcadiaArchiveRecord.user_id == user.id, ArcadiaArchiveRecord.kind == "private")
            .order_by(desc(ArcadiaArchiveRecord.updated_at))
            .limit(80)
        ).all()
    )
    draft_rows = list(
        db.scalars(
            select(ArcadiaArchiveRecord)
            .where(ArcadiaArchiveRecord.user_id == user.id, ArcadiaArchiveRecord.kind == "draft")
            .order_by(desc(ArcadiaArchiveRecord.updated_at))
            .limit(80)
        ).all()
    )
    ledger_rows = list(
        db.scalars(
            select(ArcadiaArchiveRecord)
            .where(ArcadiaArchiveRecord.user_id == user.id, ArcadiaArchiveRecord.kind == "ledger")
            .order_by(desc(ArcadiaArchiveRecord.created_at))
            .limit(50)
        ).all()
    )
    private_items = _serialize_recs(private_rows)
    drafts = _serialize_recs(draft_rows)
    ledger = _serialize_recs(ledger_rows)

    inters = db.scalars(
        select(ArcadiaWorkshopInteraction)
        .where(
            ArcadiaWorkshopInteraction.user_id == user.id,
            or_(
                ArcadiaWorkshopInteraction.collected.is_(True),
                ArcadiaWorkshopInteraction.favorite.is_(True),
            ),
        )
        .order_by(desc(ArcadiaWorkshopInteraction.updated_at))
        .limit(100)
    ).all()
    licenses: List[Dict[str, Any]] = []
    favorites: List[Dict[str, Any]] = []
    for inter in inters:
        ent = db.get(ArcadiaWorkshopEntry, inter.entry_id)
        if inter.collected:
            try:
                snap = json.loads(inter.snapshot_json or "{}")
            except Exception:
                snap = {}
            licenses.append(
                {
                    "entryId": inter.entry_id,
                    "name": ent.name if ent else str((snap.get("item") or {}).get("item_name") or "已收录道具"),
                    "authorName": ent.author_name if ent else str((snap.get("meta") or {}).get("author") or ""),
                    "category": ent.product_category if ent else str((snap.get("meta") or {}).get("product_category") or ""),
                    "quality": ent.quality if ent else str((snap.get("item") or {}).get("quality") or "普通"),
                    "redeemPrice": int((snap.get("meta") or {}).get("redeem_price", ent.redeem_price if ent else 0) or 0),
                    "hasNewVersion": bool(ent and ent.status == "published" and hashlib.sha256((ent.package_json or "").encode("utf-8")).hexdigest() != (inter.snapshot_hash or "")),
                    "snapshot": snap,
                    "collectedAt": inter.collected_at.isoformat() if inter.collected_at else "",
                }
            )
        if inter.favorite and ent is not None and ent.status == "published":
            favorites.append(serialize_workshop_entry(ent, interaction=inter, current_user_id=user.id))

    # 合并原插件服务器已收录兑换权（优先实时上游列表 + 本地 ext_license 持久化快照，按 entryId 去重）
    seen_ext_ids: set[str] = set()
    if external_licenses:
        for ext_lic in external_licenses:
            if not isinstance(ext_lic, dict):
                continue
            eid = str(ext_lic.get("entryId") or "").strip()
            if not eid or eid in seen_ext_ids:
                continue
            seen_ext_ids.add(eid)
            licenses.append(ext_lic)

    # 无论当前是否登录或已退出原插件服，始终加载该用户全部本地落盘的 ext_license 记录（绝不因离线/退出清空账号而丢失）
    ext_rows = list(
        db.scalars(
            select(ArcadiaArchiveRecord)
            .where(
                ArcadiaArchiveRecord.user_id == user.id,
                ArcadiaArchiveRecord.kind == "ext_license",
            )
            .order_by(desc(ArcadiaArchiveRecord.updated_at))
            .limit(200)
        ).all()
    )
    for rec in ext_rows:
        cached_item = serialize_external_license_as_local_workshop_item(rec)
        if cached_item is None:
            continue
        eid = cached_item["id"]
        if eid in seen_ext_ids:
            continue
        seen_ext_ids.add(eid)
        licenses.append(
            {
                "entryId": eid,
                "name": cached_item["name"],
                "authorName": cached_item["authorName"],
                "category": cached_item["productCategory"],
                "itemType": cached_item["itemType"],
                "quality": cached_item["quality"],
                "pointPrice": cached_item["pointPrice"],
                "redeemPrice": cached_item["redeemPrice"],
                "worldName": cached_item["worldName"],
                "summary": cached_item["summary"],
                "rawContent": cached_item["rawContent"],
                "hasNewVersion": False,
                "snapshot": cached_item["package"],
                "collectedAt": cached_item["updatedAt"],
                "source": "local_cached",
                "offlineCached": True,
            }
        )

    return {
        "chronicleCount": len(memory_bundle.get("storyEntries") or []),
        "chronicle": (memory_bundle.get("storyEntries") or [])[-60:],
        "directives": memory_bundle.get("writingDirectives") or [],
        "macroSummary": memory_bundle.get("macroSummary") or "",
        "privateItems": private_items,
        "drafts": drafts,
        "favorites": favorites,
        "licenses": licenses,
        "ledger": ledger[:50],
    }
