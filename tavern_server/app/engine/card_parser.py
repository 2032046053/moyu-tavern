import base64
import io
import json
import re
import struct
from typing import Any, Dict, List, Optional, Tuple
import zipfile
import zlib

_PNG_SIGNATURE = b"\x89PNG\r\n\x1a\n"
_ZIP_SIGNATURE = b"PK\x03\x04"
_MAX_CHARX_MEMBER_BYTES = 16 * 1024 * 1024


def _safe_int(value: Any, default: int, *, min_val: Optional[int] = None, max_val: Optional[int] = None) -> int:
    try:
        parsed = int(value)
    except (TypeError, ValueError):
        return default
    if min_val is not None:
        parsed = max(min_val, parsed)
    if max_val is not None:
        parsed = min(max_val, parsed)
    return parsed


def _parse_book_container(candidate: Any) -> Tuple[Optional[Dict[str, Any]], List[Any]]:
    """将 character_book 候选节点规范为 (book_dict_or_none, raw_entries_list)。"""
    if isinstance(candidate, str):
        raw = candidate.strip()
        if not raw or raw[0] not in ("{", "["):
            return None, []
        try:
            candidate = json.loads(raw)
        except Exception:
            return None, []

    if isinstance(candidate, list):
        entries = [x for x in candidate if isinstance(x, dict)]
        return None, entries

    if isinstance(candidate, dict):
        raw_entries = candidate.get("entries")
        if isinstance(raw_entries, dict):
            entries = [x for x in raw_entries.values() if isinstance(x, dict)]
            return candidate, entries
        if isinstance(raw_entries, list):
            entries = [x for x in raw_entries if isinstance(x, dict)]
            return candidate, entries
    return None, []


def _find_character_book_source(raw_card: Dict[str, Any]) -> Tuple[Optional[Dict[str, Any]], List[Any]]:
    """按 SillyTavern V2/V3 及社区工具常见结构顺序查找内嵌世界书节点。"""
    data = raw_card.get("data") if isinstance(raw_card.get("data"), dict) else None
    candidates: List[Any] = []
    book_keys = ("character_book", "lorebook", "worldbook", "world_info")

    if data is not None:
        for k in book_keys:
            if k in data:
                candidates.append(data.get(k))
    for k in book_keys:
        if k in raw_card:
            candidates.append(raw_card.get(k))

    for parent in (data, raw_card):
        if isinstance(parent, dict) and isinstance(parent.get("extensions"), dict):
            ext = parent["extensions"]
            for k in book_keys:
                if k in ext:
                    candidates.append(ext.get(k))

    fallback_meta_dict: Optional[Dict[str, Any]] = None
    for cand in candidates:
        book_dict, entries = _parse_book_container(cand)
        if entries:
            return book_dict, entries
        if book_dict is not None and fallback_meta_dict is None:
            fallback_meta_dict = book_dict
    return fallback_meta_dict, []


DEFAULT_WORLDBOOK_TOKEN_BUDGET = 16384
MAX_WORLDBOOK_TOKEN_BUDGET = 131072


def _parse_optional_bool(item: Dict[str, Any], ext: Dict[str, Any], *names: str) -> Optional[bool]:
    for n in names:
        if n in item and item[n] is not None:
            return bool(item[n])
        if n in ext and ext[n] is not None:
            return bool(ext[n])
    return None


def normalize_lorebook_entries_list(
    raw_entries: List[Any],
    *,
    id_prefix: str = "emb",
    title_prefix: str = "设定",
) -> List[Dict[str, Any]]:
    """将 SillyTavern character_book / World Info 原始词条列表标准化为墨屿通用结构。"""
    normalized: List[Dict[str, Any]] = []
    used_ids: set[str] = set()

    for idx, item in enumerate(raw_entries):
        if not isinstance(item, dict):
            continue
        content = str(item.get("content") or item.get("entry") or "").strip()
        if not content:
            continue

        ext = item.get("extensions") if isinstance(item.get("extensions"), dict) else {}

        keys_raw: Any = ""
        for k in ("keys", "key", "keywords"):
            if k in item and item.get(k) not in (None, "", []):
                keys_raw = item.get(k)
                break
        if isinstance(keys_raw, list):
            keys_str = ", ".join(str(k).strip() for k in keys_raw if str(k).strip())
        else:
            keys_str = str(keys_raw or "").strip()

        sec_raw: Any = ""
        for k in ("secondary_keys", "keysecondary", "secondaryKeywords"):
            if k in item and item.get(k) not in (None, "", []):
                sec_raw = item.get(k)
                break
        if isinstance(sec_raw, list):
            sec_str = ", ".join(str(k).strip() for k in sec_raw if str(k).strip())
        else:
            sec_str = str(sec_raw or "").strip()

        raw_logic = item.get("selectiveLogic")
        if raw_logic is None:
            raw_logic = ext.get("selectiveLogic", 0)
        logic_val = _safe_int(raw_logic, 0, min_val=0, max_val=3)

        raw_order = item.get("insertion_order")
        if raw_order is None:
            raw_order = item.get("order", 100)
        order_val = _safe_int(raw_order, 100)

        enabled = True
        if item.get("enabled") is False or bool(item.get("disable", False)) or bool(ext.get("disable", False)):
            enabled = False

        is_const = bool(item.get("constant") or item.get("isConstant")) or not keys_str

        title = str(
            item.get("comment")
            or item.get("title")
            or item.get("name")
            or (keys_str.split(",")[0].strip() if keys_str else f"{title_prefix} {idx + 1}")
        ).strip()

        raw_id = item.get("uid") if item.get("uid") is not None else item.get("id")
        base_id = str(raw_id).strip() if raw_id not in (None, "") else f"{id_prefix}_{idx + 1}"
        entry_id = base_id
        suffix = 2
        while entry_id in used_ids:
            entry_id = f"{base_id}_{suffix}"
            suffix += 1
        used_ids.add(entry_id)

        ignore_budget = bool(item.get("ignoreBudget") or ext.get("ignoreBudget") or False)
        exclude_recursion = bool(item.get("excludeRecursion") or ext.get("excludeRecursion") or ext.get("exclude_recursion") or False)
        prevent_recursion = bool(item.get("preventRecursion") or ext.get("preventRecursion") or ext.get("prevent_recursion") or False)
        raw_delay = item.get("delayUntilRecursion")
        if raw_delay is None:
            raw_delay = ext.get("delayUntilRecursion", ext.get("delay_until_recursion", False))
        if isinstance(raw_delay, bool):
            delay_until_recursion: Any = raw_delay
        elif raw_delay is not None:
            delay_val = _safe_int(raw_delay, 0, min_val=0, max_val=10)
            delay_until_recursion = delay_val if delay_val > 0 else False
        else:
            delay_until_recursion = False

        selective_flag = _parse_optional_bool(item, ext, "selective")
        case_sensitive = _parse_optional_bool(item, ext, "caseSensitive", "case_sensitive")
        match_whole_words = _parse_optional_bool(item, ext, "matchWholeWords", "match_whole_words")

        raw_entry_depth = item.get("entryScanDepth")
        if raw_entry_depth is None:
            raw_entry_depth = item.get("scanDepth")
        if raw_entry_depth is None:
            raw_entry_depth = ext.get("scan_depth")
        entry_scan_depth: Optional[int] = None
        if raw_entry_depth is not None and raw_entry_depth != "":
            parsed_ed = _safe_int(raw_entry_depth, 0)
            if parsed_ed > 0:
                entry_scan_depth = min(100, parsed_ed)

        use_prob = bool(item.get("useProbability") or ext.get("useProbability") or False)
        raw_prob = item.get("probability")
        if raw_prob is None:
            raw_prob = ext.get("probability", 100)
        prob_val = _safe_int(raw_prob, 100, min_val=0, max_val=100)

        entry_obj: Dict[str, Any] = {
            "id": entry_id,
            "title": title or f"{title_prefix} {idx + 1}",
            "keywords": keys_str or "常驻设定",
            "secondaryKeywords": sec_str,
            "selectiveLogic": logic_val,
            "order": order_val,
            "content": content,
            "isConstant": is_const,
            "enabled": enabled,
        }
        if ignore_budget:
            entry_obj["ignoreBudget"] = True
        if exclude_recursion:
            entry_obj["excludeRecursion"] = True
        if prevent_recursion:
            entry_obj["preventRecursion"] = True
        if delay_until_recursion:
            entry_obj["delayUntilRecursion"] = delay_until_recursion
        if selective_flag is False:
            entry_obj["selective"] = False
        if case_sensitive is not None:
            entry_obj["caseSensitive"] = case_sensitive
        if match_whole_words is not None:
            entry_obj["matchWholeWords"] = match_whole_words
        if entry_scan_depth is not None:
            entry_obj["entryScanDepth"] = entry_scan_depth
        if use_prob:
            entry_obj["useProbability"] = True
            entry_obj["probability"] = prob_val
        skill_summary = str(item.get("skillSummary") or "").strip()[:140]
        trigger_when = str(item.get("triggerWhen") or "").strip()[:220]
        skill_source = str(item.get("skillSource") or "").strip()[:16]
        if skill_summary:
            entry_obj["skillSummary"] = skill_summary
        if trigger_when:
            entry_obj["triggerWhen"] = trigger_when
        if skill_source:
            entry_obj["skillSource"] = skill_source

        normalized.append(entry_obj)
    return normalized


def extract_embedded_worldbook(raw_card: Dict[str, Any]) -> Tuple[List[Dict[str, Any]], Dict[str, Any]]:
    """从角色卡 JSON（V1/V2/V3 及社区扩展变体）提取标准化配套世界书词条与元数据。"""
    if not isinstance(raw_card, dict):
        return [], {"name": "", "description": "", "scanDepth": 8, "tokenBudget": DEFAULT_WORLDBOOK_TOKEN_BUDGET, "recursive": True}

    book_dict, raw_entries = _find_character_book_source(raw_card)
    entries = normalize_lorebook_entries_list(raw_entries)

    meta: Dict[str, Any] = {
        "name": "",
        "description": "",
        "scanDepth": 8,
        "tokenBudget": DEFAULT_WORLDBOOK_TOKEN_BUDGET,
        "recursive": True,
    }
    if isinstance(book_dict, dict):
        meta["name"] = str(book_dict.get("name") or book_dict.get("title") or "").strip()[:160]
        meta["description"] = str(book_dict.get("description") or book_dict.get("summary") or "").strip()[:500]
        raw_depth = book_dict.get("scan_depth")
        if raw_depth is None:
            raw_depth = book_dict.get("scanDepth")
        if raw_depth is not None and raw_depth != "":
            # SillyTavern 中 scan_depth == 0 表示跟随全局默认（8），切勿强压为 1
            parsed_depth = _safe_int(raw_depth, 0)
            if parsed_depth > 0:
                meta["scanDepth"] = max(1, min(100, parsed_depth))
        raw_budget = book_dict.get("token_budget")
        if raw_budget is None:
            raw_budget = book_dict.get("tokenBudget")
        if raw_budget is not None and raw_budget != "":
            # SillyTavern 中 token_budget == 0 表示不限制，切勿强压为 128
            parsed_budget = _safe_int(raw_budget, -1)
            if parsed_budget == 0:
                meta["tokenBudget"] = 0
            elif parsed_budget > 0:
                meta["tokenBudget"] = max(128, min(MAX_WORLDBOOK_TOKEN_BUDGET, parsed_budget))
        raw_rec = book_dict.get("recursive_scanning")
        if raw_rec is None:
            raw_rec = book_dict.get("recursive")
        if raw_rec is False:
            meta["recursive"] = False
    return entries, meta


def _decode_chara_payload(payload: str) -> Optional[Dict[str, Any]]:
    text = (payload or "").strip()
    if not text:
        return None
    if text.startswith("{"):
        try:
            parsed = json.loads(text)
            if isinstance(parsed, dict):
                return parsed
        except (ValueError, RecursionError):
            pass
    try:
        cleaned = "".join(text.split())
        padded = cleaned + "=" * (-len(cleaned) % 4)
        parsed = json.loads(base64.b64decode(padded).decode("utf-8-sig"))
        if isinstance(parsed, dict):
            return parsed
    except (ValueError, RecursionError):
        return None
    return None


def extract_charx_card(raw_bytes: bytes) -> Tuple[Optional[Dict[str, Any]], Optional[Tuple[bytes, str]]]:
    """解析 Character Card V3 (.charx) ZIP 容器中的 card.json 与可选封面立绘。"""
    if len(raw_bytes) < 4 or raw_bytes[:4] != _ZIP_SIGNATURE:
        return None, None
    try:
        with zipfile.ZipFile(io.BytesIO(raw_bytes)) as zf:
            card_info = None
            for info in zf.infolist():
                norm_name = info.filename.replace("\\", "/").lstrip("/").lower()
                if norm_name == "card.json":
                    card_info = info
                    break
            if card_info is None or card_info.file_size > _MAX_CHARX_MEMBER_BYTES:
                return None, None
            card_raw = zf.read(card_info)
            card_dict = json.loads(card_raw.decode("utf-8-sig"))
            if not isinstance(card_dict, dict):
                return None, None

            portrait: Optional[Tuple[bytes, str]] = None
            img_candidates: List[Tuple[int, zipfile.ZipInfo, str]] = []
            for info in zf.infolist():
                if info.is_dir() or info.file_size <= 0 or info.file_size > _MAX_CHARX_MEMBER_BYTES:
                    continue
                norm = info.filename.replace("\\", "/").lstrip("/").lower()
                ext = ""
                for candidate_ext in (".png", ".webp", ".jpg", ".jpeg"):
                    if norm.endswith(candidate_ext):
                        ext = ".jpg" if candidate_ext == ".jpeg" else candidate_ext
                        break
                if not ext:
                    continue
                priority = 10
                if "assets/icon/" in norm and "main" in norm:
                    priority = 0
                elif "assets/icon/" in norm:
                    priority = 1
                elif "/" not in norm:
                    priority = 2
                img_candidates.append((priority, info, ext))
            if img_candidates:
                img_candidates.sort(key=lambda pair: pair[0])
                _, best_info, best_ext = img_candidates[0]
                portrait = (zf.read(best_info), best_ext)
            return card_dict, portrait
    except Exception:
        return None, None


def extract_png_chara_json(png_bytes: bytes) -> Optional[Dict[str, Any]]:
    """从标准 SillyTavern / TavernAI PNG 角色卡二进制流中提取 ccv3 或 chara JSON。"""
    if len(png_bytes) < 8 or png_bytes[:8] != _PNG_SIGNATURE:
        return None

    offset = 8
    found_payloads: Dict[str, str] = {}

    while offset + 8 <= len(png_bytes):
        length = struct.unpack(">I", png_bytes[offset : offset + 4])[0]
        chunk_type = png_bytes[offset + 4 : offset + 8]
        data_start = offset + 8
        data_end = data_start + length
        if data_end + 4 > len(png_bytes):
            break
        chunk_data = png_bytes[data_start:data_end]
        offset = data_end + 4

        try:
            if chunk_type == b"tEXt" and b"\x00" in chunk_data:
                keyword_raw, text_raw = chunk_data.split(b"\x00", 1)
                key = keyword_raw.decode("latin-1").lower()
                if key in ("chara", "ccv3"):
                    found_payloads[key] = text_raw.decode("latin-1")
            elif chunk_type == b"zTXt" and b"\x00" in chunk_data:
                keyword_raw, rest = chunk_data.split(b"\x00", 1)
                key = keyword_raw.decode("latin-1").lower()
                if key in ("chara", "ccv3") and len(rest) > 1:
                    decompressed = zlib.decompress(rest[1:])
                    found_payloads[key] = decompressed.decode("utf-8")
            elif chunk_type == b"iTXt" and b"\x00" in chunk_data:
                # 严格遵循 PNG RFC 2083 iTXt 结构：
                # keyword\0 + compression_flag(1B) + compression_method(1B) + language\0 + translated_keyword\0 + text
                null1 = chunk_data.index(b"\x00")
                key = chunk_data[:null1].decode("latin-1").lower()
                if key in ("chara", "ccv3") and null1 + 3 <= len(chunk_data):
                    comp_flag = chunk_data[null1 + 1]
                    rest = chunk_data[null1 + 3 :]
                    lang_end = rest.index(b"\x00")
                    rest2 = rest[lang_end + 1 :]
                    trans_end = rest2.index(b"\x00")
                    raw_text = rest2[trans_end + 1 :]
                    if comp_flag == 1:
                        raw_text = zlib.decompress(raw_text)
                    found_payloads[key] = raw_text.decode("utf-8", errors="replace")
        except Exception:
            continue

        if chunk_type == b"IEND":
            break

    # 优先读取 V3 (ccv3)，其次 V2/V1 (chara)；若双块并存且 ccv3 缺失内嵌世界书而 chara 含有，则自动补全
    parsed_by_key: Dict[str, Dict[str, Any]] = {}
    for key in ("ccv3", "chara"):
        payload = found_payloads.get(key)
        if not payload:
            continue
        parsed = _decode_chara_payload(payload)
        if parsed is not None:
            parsed_by_key[key] = parsed

    primary: Optional[Dict[str, Any]] = None
    secondary: Optional[Dict[str, Any]] = None
    if "ccv3" in parsed_by_key:
        try:
            normalize_character_card_dict(parsed_by_key["ccv3"])
            primary = parsed_by_key["ccv3"]
            secondary = parsed_by_key.get("chara")
        except ValueError:
            primary = parsed_by_key.get("chara")
    elif "chara" in parsed_by_key:
        primary = parsed_by_key["chara"]

    if primary is not None and secondary is not None:
        prim_entries, _ = extract_embedded_worldbook(primary)
        if not prim_entries:
            sec_book_dict, sec_raw_entries = _find_character_book_source(secondary)
            if sec_raw_entries:
                sec_book_payload: Any = (
                    sec_book_dict
                    if isinstance(sec_book_dict, dict)
                    else {"entries": sec_raw_entries}
                )
                if isinstance(primary.get("data"), dict):
                    primary["data"]["character_book"] = sec_book_payload
                else:
                    primary["character_book"] = sec_book_payload
    return primary


def embed_chara_into_png(png_bytes: bytes, card_dict: Dict[str, Any]) -> bytes:
    """将角色卡字典编码为 tEXt(chara) 块写入 PNG（用于导出与测试验证）。"""
    if len(png_bytes) < 12 or png_bytes[:8] != _PNG_SIGNATURE:
        raise ValueError("Invalid PNG binary")

    b64_payload = base64.b64encode(
        json.dumps(card_dict, ensure_ascii=False).encode("utf-8")
    )
    chunk_data = b"chara\x00" + b64_payload
    chunk_type = b"tEXt"
    crc = zlib.crc32(chunk_type + chunk_data) & 0xFFFFFFFF
    text_chunk = (
        struct.pack(">I", len(chunk_data))
        + chunk_type
        + chunk_data
        + struct.pack(">I", crc)
    )

    # 按真实块边界遍历，同时移除旧版角色数据和优先级更高的 V3 数据。
    result = bytearray(_PNG_SIGNATURE)
    offset = len(_PNG_SIGNATURE)
    while offset + 12 <= len(png_bytes):
        length = struct.unpack_from(">I", png_bytes, offset)[0]
        end = offset + 12 + length
        if end > len(png_bytes):
            break
        kind = png_bytes[offset + 4:offset + 8]
        if kind == b"IEND":
            if length:
                break
            result.extend(text_chunk)
            result.extend(png_bytes[offset:end])
            return bytes(result)
        metadata = kind in (b"tEXt", b"zTXt", b"iTXt")
        keyword = png_bytes[offset + 8:end - 4].partition(b"\x00")[0] if metadata else b""
        if keyword not in (b"ccv3", b"chara"):
            result.extend(png_bytes[offset:end])
        offset = end
    raise ValueError("PNG 角色卡缺少完整的结束块")


_LEGACY_AUTO_OPENING_PATTERNS = (
    re.compile(
        r"^\*推开酒馆木门，.{1,160}?抬头望向你。\*\s*「欢迎光临，.{1,80}?。」$",
        re.DOTALL,
    ),
    re.compile(
        r"^\*木门上的风铃轻响，(?:灯火映出温暖的轮廓。)?\s*.{1,160}?抬起头看向刚进门的你，微微一笑。\*\s*「欢迎来到我的酒馆，.{1,80}?。今晚想喝点什么，还是直接聊聊你的故事？」$",
        re.DOTALL,
    ),
    re.compile(r"^「你好，欢迎光临墨屿酒馆。」$"),
    re.compile(r"^欢迎光临，[^。\n]{1,60}。$"),
)


def is_legacy_auto_generated_opening(text: str) -> bool:
    """识别历史版本在卡片缺少 first_mes 时自动拼接的默认酒馆迎宾词（便于无痛清理旧库数据）。"""
    s = (text or "").strip()
    if not s:
        return False
    return any(p.fullmatch(s) for p in _LEGACY_AUTO_OPENING_PATTERNS)


def normalize_character_card_dict(raw_card: Dict[str, Any]) -> Dict[str, Any]:
    """统一解析 Character Card V1 / V2 / V3 JSON 结构为标准内部字段。"""
    data = raw_card.get("data") if isinstance(raw_card.get("data"), dict) else raw_card
    name = str(data.get("name") or "").strip()
    if not name:
        raise ValueError("角色卡缺少有效的 name 字段")

    description = str(data.get("description") or "").strip()
    personality = str(data.get("personality") or "").strip()
    scenario = str(data.get("scenario") or "").strip()
    mes_example = str(data.get("mes_example") or "").strip()
    system_prompt = str(data.get("system_prompt") or "").strip()
    creator_notes = str(data.get("creator_notes") or "").strip()
    first_mes = str(data.get("first_mes") or data.get("firstMessage") or "").strip()
    raw_alts = data.get("alternate_greetings")
    alt_greetings: List[str] = (
        [str(x).strip() for x in raw_alts if str(x or "").strip()][:20]
        if isinstance(raw_alts, list)
        else []
    )

    raw_tags = data.get("tags")
    tags: List[str] = (
        [str(t).strip() for t in raw_tags if str(t).strip()][:8]
        if isinstance(raw_tags, list)
        else []
    )

    persona_sections = [
        s
        for s in [
            system_prompt,
            description,
            f"性格特征：{personality}" if personality else "",
            f"当前场景：{scenario}" if scenario else "",
            f"对话示例：\n{mes_example}" if mes_example else "",
        ]
        if s
    ]

    # 提取内嵌世界书 character_book（兼容 V2/V3 data.character_book、顶层 character_book、extensions 等变体）
    embedded_entries, embedded_book_meta = extract_embedded_worldbook(raw_card)

    tagline = (
        creator_notes.splitlines()[0][:80]
        if creator_notes
        else (first_mes.replace("\n", " ")[:80] if first_mes else f"与{name}的专属酒馆故事")
    )

    return {
        "name": name,
        "title": creator_notes[:48] if creator_notes else "导入酒馆角色",
        "tagline": tagline,
        "tags": tags or ["导入角色"],
        "system_persona": "\n\n".join(persona_sections),
        "opening_message": first_mes,
        "alternate_greetings": alt_greetings,
        "embedded_entries": embedded_entries,
        "embedded_book_meta": embedded_book_meta,
    }
