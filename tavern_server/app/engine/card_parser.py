import base64
import json
import struct
from typing import Any, Dict, List, Optional
import zlib

_PNG_SIGNATURE = b"\x89PNG\r\n\x1a\n"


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

    # 优先读取 V3 (ccv3)，其次 V2/V1 (chara)
    for key in ("ccv3", "chara"):
        payload = found_payloads.get(key)
        if not payload:
            continue
        try:
            cleaned = "".join(payload.split())
            padded = cleaned + "=" * (-len(cleaned) % 4)
            parsed = json.loads(base64.b64decode(padded).decode("utf-8-sig"))
            if not isinstance(parsed, dict):
                continue
            if key == "ccv3" and "chara" in found_payloads:
                normalize_character_card_dict(parsed)
            return parsed
        except (ValueError, RecursionError):
            continue
    return None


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
    first_mes = str(data.get("first_mes") or "").strip()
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

    # 提取内嵌世界书 character_book
    embedded_entries: List[Dict[str, Any]] = []
    char_book = data.get("character_book")
    if isinstance(char_book, dict):
        raw_entries = char_book.get("entries")
        entry_list = (
            list(raw_entries.values())
            if isinstance(raw_entries, dict)
            else (raw_entries if isinstance(raw_entries, list) else [])
        )
        for idx, item in enumerate(entry_list):
            if not isinstance(item, dict) or item.get("enabled") is False:
                continue
            content = str(item.get("content") or "").strip()
            if not content:
                continue
            keys_raw = item.get("keys") or item.get("key") or []
            keys_str = (
                ", ".join(str(k).strip() for k in keys_raw if str(k).strip())
                if isinstance(keys_raw, list)
                else str(keys_raw).strip()
            )
            embedded_entries.append(
                {
                    "id": f"emb_{idx + 1}",
                    "title": str(item.get("comment") or item.get("name") or f"设定 {idx + 1}").strip(),
                    "keywords": keys_str or "常驻设定",
                    "secondaryKeywords": item.get("secondary_keys") or item.get("keysecondary") or [],
                    "selectiveLogic": item.get("selectiveLogic", 0),
                    "order": item.get("insertion_order", item.get("order", 100)),
                    "content": content,
                    "isConstant": bool(item.get("constant", False)) or not keys_str,
                }
            )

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
        "opening_message": first_mes or f"*推开酒馆木门，{name}抬头望向你。*\n\n「欢迎光临，{{{{user}}}}。」",
        "alternate_greetings": alt_greetings,
        "embedded_entries": embedded_entries,
    }
