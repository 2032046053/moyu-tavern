"""动态立绘媒体（WebP / GIF / MP4 / WebM）与真 Live2D Cubism（.moc3 / .model3.json）解析、存储与播放页服务。"""

from __future__ import annotations

import hashlib
import io
import json
import os
from pathlib import Path, PurePosixPath
import posixpath
import re
import struct
from typing import Any, Iterable, Optional
from urllib.parse import quote, urlparse
import uuid
import zipfile

# 支持的立绘类型枚举值
VALID_PORTRAIT_TYPES = {"image", "animated_image", "video", "live2d"}

# 上传限制
MAX_IMAGE_PORTRAIT_BYTES = 20 * 1024 * 1024  # 20 MB（含高清动态 WebP / GIF）
MAX_VIDEO_PORTRAIT_BYTES = 50 * 1024 * 1024  # 50 MB（循环 MP4 / WebM）
MAX_LIVE2D_ZIP_BYTES = 100 * 1024 * 1024  # 100 MB 压缩包上限
MAX_LIVE2D_UNCOMPRESSED_BYTES = 150 * 1024 * 1024  # 150 MB 解压后总大小上限
MAX_LIVE2D_FILE_COUNT = 200

ALLOWED_LIVE2D_EXTENSIONS = {
    ".moc3",
    ".json",
    ".png",
    ".jpg",
    ".jpeg",
    ".webp",
    ".gif",
    ".wav",
    ".mp3",
    ".ogg",
}

IMAGE_EXTENSIONS = {".png", ".jpg", ".jpeg", ".webp", ".gif"}
VIDEO_EXTENSIONS = {".mp4", ".webm", ".m4v"}

MOC3_VERSION_LABELS = {
    1: "Cubism 3.0",
    2: "Cubism 3.3",
    3: "Cubism 4.0",
    4: "Cubism 4.2",
    5: "Cubism 5.0",
}

DEFAULT_LIVE2D_CORE_CDN = (
    "https://cubism.live2d.com/sdk-web/cubismcore/live2dcubismcore.min.js"
)
DEFAULT_PIXI_CDN = (
    "https://cdn.jsdelivr.net/npm/pixi.js@6.5.10/dist/browser/pixi.min.js"
)
DEFAULT_PIXI_LIVE2D_CDN = (
    "https://cdn.jsdelivr.net/npm/pixi-live2d-display@0.4.0/dist/cubism4.min.js"
)


def is_animated_webp(data: bytes) -> bool:
    """解析 RIFF/WEBP 头，判断是否包含动画标记（VP8X 动画位或 ANIM/ANMF 块）。"""
    if len(data) < 16 or data[:4] != b"RIFF" or data[8:12] != b"WEBP":
        return False
    offset = 12
    length = len(data)
    while offset + 8 <= length:
        chunk_type = data[offset : offset + 4]
        chunk_size = struct.unpack("<I", data[offset + 4 : offset + 8])[0]
        payload_start = offset + 8
        if chunk_type == b"VP8X" and payload_start < length:
            flags = data[payload_start]
            if flags & 0x02:
                return True
        elif chunk_type in (b"ANIM", b"ANMF"):
            return True
        padded = chunk_size + (chunk_size & 1)
        next_offset = payload_start + padded
        if next_offset <= offset:
            break
        offset = next_offset
    return False


def is_animated_png(data: bytes) -> bool:
    """判断 PNG 是否为包含 acTL 块的 APNG 动图。"""
    if len(data) < 32 or data[:8] != b"\x89PNG\r\n\x1a\n":
        return False
    offset = 8
    limit = min(len(data), 64 * 1024)
    while offset + 12 <= limit:
        chunk_len = struct.unpack(">I", data[offset : offset + 4])[0]
        chunk_type = data[offset + 4 : offset + 8]
        if chunk_type == b"acTL":
            return True
        if chunk_type == b"IDAT":
            return False
        offset += 12 + chunk_len
    return False


def parse_moc3_header(data: bytes) -> tuple[bool, int, str]:
    """校验 Live2D .moc3 二进制文件头，返回 (是否合法, 版本号, 可读版本标签)。"""
    if len(data) < 8 or data[:4] != b"MOC3":
        return False, 0, ""
    version = int(data[4])
    label = MOC3_VERSION_LABELS.get(version, f"Cubism v{version}")
    return True, version, label


def detect_portrait_media(
    data: bytes, filename: str
) -> tuple[str, str, str, dict[str, Any]]:
    """根据文件魔数与扩展名识别立绘媒体类型。

    返回 (portrait_type, suffix, content_type, meta_fields)。
    """
    lower = (filename or "").strip().lower()
    ext = Path(lower).suffix

    # 1. GIF 动图
    if data[:6] in (b"GIF87a", b"GIF89a") or ext == ".gif":
        return (
            "animated_image",
            ".gif",
            "image/gif",
            {"format": "gif", "animated": True, "loop": True},
        )

    # 2. WebP（支持动态循环 WebP 与静态 WebP）
    if (len(data) >= 12 and data[:4] == b"RIFF" and data[8:12] == b"WEBP") or ext == ".webp":
        animated = is_animated_webp(data)
        return (
            "animated_image" if animated else "image",
            ".webp",
            "image/webp",
            {"format": "webp", "animated": animated, "loop": animated},
        )

    # 3. MP4 循环视频
    if (len(data) >= 12 and data[4:8] == b"ftyp") or ext in (".mp4", ".m4v"):
        return (
            "video",
            ".mp4",
            "video/mp4",
            {"format": "mp4", "loop": True, "muted": True},
        )

    # 4. WebM 循环视频
    if data[:4] == b"\x1a\x45\xdf\xa3" or ext == ".webm":
        return (
            "video",
            ".webm",
            "video/webm",
            {"format": "webm", "loop": True, "muted": True},
        )

    # 5. PNG / APNG
    if data[:8] == b"\x89PNG\r\n\x1a\n" or ext == ".png":
        apng = is_animated_png(data)
        return (
            "animated_image" if apng else "image",
            ".png",
            "image/png",
            {"format": "apng" if apng else "png", "animated": apng, "loop": apng},
        )

    # 6. JPEG
    if data[:3] == b"\xff\xd8\xff" or ext in (".jpg", ".jpeg"):
        return (
            "image",
            ".jpg",
            "image/jpeg",
            {"format": "jpg", "animated": False, "loop": False},
        )

    raise ValueError(
        "不支持的立绘文件格式。图片/动图支持 WebP、GIF、PNG、JPG；循环视频支持 MP4、WebM；Live2D 模型请使用 Live2D 专用导入入口"
    )


def infer_portrait_type_from_url(url: str) -> str:
    """根据 URL 路径后缀推断立绘媒体类型。"""
    clean = (url or "").strip()
    if not clean:
        return "image"
    lower = clean.lower()
    if lower.startswith("data:image/gif"):
        return "animated_image"
    if lower.startswith("data:image/webp"):
        return "animated_image"
    if lower.startswith("data:video/"):
        return "video"
    parsed_path = urlparse(clean).path.lower() if "://" in clean else clean.split("?", 1)[0].lower()
    if parsed_path.endswith(".model3.json") or parsed_path.endswith(".moc3"):
        return "live2d"
    if parsed_path.endswith((".mp4", ".webm", ".m4v")):
        return "video"
    if parsed_path.endswith((".gif", ".webp")):
        return "animated_image"
    return "image"


def normalize_portrait_fields(
    portrait_url: Optional[str],
    portrait_type: Optional[str],
    portrait_meta: Optional[dict[str, Any]],
) -> tuple[str, str, dict[str, Any]]:
    """标准化角色的 portrait_url / portrait_type / portrait_meta 字段。"""
    clean_url = (portrait_url or "").strip()
    meta: dict[str, Any] = dict(portrait_meta) if isinstance(portrait_meta, dict) else {}

    media_url = str(meta.get("mediaUrl") or meta.get("modelJsonUrl") or "").strip()
    inferred = infer_portrait_type_from_url(media_url or clean_url)

    raw_type = (portrait_type or "").strip().lower()
    if raw_type in VALID_PORTRAIT_TYPES:
        resolved_type = raw_type
    else:
        resolved_type = inferred

    # 如果只传了 URL 且为 live2d/video/animated_image，补齐常用元数据
    if resolved_type == "live2d":
        model_json_url = str(meta.get("modelJsonUrl") or media_url or clean_url).strip()
        if model_json_url:
            meta["modelJsonUrl"] = model_json_url
            meta["mediaUrl"] = model_json_url
        meta.setdefault("scale", 1.0)
        meta.setdefault("offsetX", 0.0)
        meta.setdefault("offsetY", 0.0)
        meta.setdefault("interactive", True)
        if not clean_url:
            clean_url = str(meta.get("posterUrl") or model_json_url).strip()
    elif resolved_type == "video":
        video_url = media_url or clean_url
        if video_url:
            meta["mediaUrl"] = video_url
        meta.setdefault("loop", True)
        meta.setdefault("muted", True)
        if not clean_url:
            clean_url = video_url
    elif resolved_type == "animated_image":
        anim_url = media_url or clean_url
        if anim_url:
            meta["mediaUrl"] = anim_url
        meta.setdefault("animated", True)
        meta.setdefault("loop", True)
        if not clean_url:
            clean_url = anim_url
    else:
        if clean_url:
            meta["mediaUrl"] = clean_url
            if meta.get("posterUrl") and meta.get("posterUrl") != clean_url:
                meta.pop("posterUrl", None)

    return clean_url, resolved_type, meta


def save_portrait_media_file(
    upload_dir: Path,
    data: bytes,
    filename: str,
    poster_data: Optional[bytes] = None,
    poster_filename: Optional[str] = None,
) -> dict[str, Any]:
    """校验并保存单文件立绘（静态图 / 动态 WebP / GIF / 循环 MP4 / WebM），可选保存静态封面图。"""
    if not data:
        raise ValueError("上传文件为空")

    portrait_type, suffix, content_type, meta = detect_portrait_media(data, filename)
    limit = MAX_VIDEO_PORTRAIT_BYTES if portrait_type == "video" else MAX_IMAGE_PORTRAIT_BYTES
    if len(data) > limit:
        limit_mb = limit // (1024 * 1024)
        raise ValueError(f"文件大小不能超过 {limit_mb}MB")

    portraits_dir = upload_dir / "portraits"
    portraits_dir.mkdir(parents=True, exist_ok=True)
    # 按内容 SHA-256 去重原子落盘：多名玩家重复上传同一张立绘/视频只存 1 份
    digest = hashlib.sha256(data).hexdigest()[:20]
    out_name = f"prt_{digest}{suffix}"
    target_path = portraits_dir / out_name
    if not (target_path.is_file() and target_path.stat().st_size == len(data)):
        tmp_path = portraits_dir / f".tmp_{uuid.uuid4().hex[:10]}_{out_name}"
        try:
            tmp_path.write_bytes(data)
            os.replace(tmp_path, target_path)
        finally:
            if tmp_path.exists():
                try:
                    tmp_path.unlink()
                except OSError:
                    pass
    media_url = f"/uploads/portraits/{out_name}"

    poster_url = ""
    if poster_data:
        poster_url = _save_poster_bytes(
            portraits_dir, poster_data, poster_filename or "poster.png"
        )

    meta["mediaUrl"] = media_url
    meta["contentType"] = content_type
    meta["sizeBytes"] = len(data)
    if poster_url:
        meta["posterUrl"] = poster_url

    return {
        "portraitType": portrait_type,
        "portraitUrl": media_url,
        "mediaUrl": media_url,
        "posterUrl": poster_url,
        "portraitMeta": meta,
    }


def _save_poster_bytes(target_dir: Path, data: bytes, filename: str) -> str:
    if len(data) > MAX_IMAGE_PORTRAIT_BYTES:
        raise ValueError("封面图片大小不能超过 20MB")
    p_type, suffix, _, _ = detect_portrait_media(data, filename)
    if p_type == "video":
        raise ValueError("封面图必须为 PNG / JPG / WebP / GIF 图片")
    digest = hashlib.sha256(data).hexdigest()[:20]
    out_name = f"poster_{digest}{suffix}"
    target_path = target_dir / out_name
    if not (target_path.is_file() and target_path.stat().st_size == len(data)):
        tmp_path = target_dir / f".tmp_{uuid.uuid4().hex[:10]}_{out_name}"
        try:
            tmp_path.write_bytes(data)
            os.replace(tmp_path, target_path)
        finally:
            if tmp_path.exists():
                try:
                    tmp_path.unlink()
                except OSError:
                    pass
    return f"/uploads/portraits/{out_name}"


def _sanitize_rel_path(raw_name: str) -> Optional[str]:
    """清洗并校验压缩包内或上传文件的相对路径，严防 Zip Slip 路径穿越。"""
    normalized = raw_name.replace("\\", "/").strip()
    if not normalized or normalized.endswith("/"):
        return None
    if normalized.startswith("/") or re.match(r"^[A-Za-z]:", normalized):
        return None
    parts = [p for p in PurePosixPath(normalized).parts if p not in ("", ".")]
    if not parts or any(p == ".." for p in parts):
        return None
    # 跳过 macOS 打包垃圾目录与隐藏元数据文件
    if any(p == "__MACOSX" or p.startswith("._") for p in parts):
        return None
    clean_rel = "/".join(parts)
    ext = Path(clean_rel).suffix.lower()
    if ext not in ALLOWED_LIVE2D_EXTENSIONS:
        return None
    return clean_rel


def _looks_like_preview_image(rel_path: str) -> bool:
    name = Path(rel_path).name.lower()
    stem = Path(rel_path).stem.lower()
    if Path(rel_path).suffix.lower() not in IMAGE_EXTENSIONS:
        return False
    return any(
        kw in stem or kw in name
        for kw in ("preview", "poster", "cover", "thumb", "thumbnail", "icon", "avatar")
    )


def _extract_bundle_entries(
    uploaded_files: Iterable[tuple[str, bytes]],
) -> dict[str, bytes]:
    """将上传的 .zip 压缩包或散文件统一展开为安全相对路径映射。"""
    entries: dict[str, bytes] = {}
    total_size = 0

    file_list = [(name or "", raw) for name, raw in uploaded_files if raw]
    if not file_list:
        raise ValueError("未检测到有效的 Live2D 模型文件")

    for filename, raw in file_list:
        lower = filename.lower()
        is_zip = lower.endswith(".zip") or raw[:4] == b"PK\x03\x04"
        if is_zip:
            if len(raw) > MAX_LIVE2D_ZIP_BYTES:
                raise ValueError("Live2D 压缩包大小不能超过 100MB")
            try:
                zf = zipfile.ZipFile(io.BytesIO(raw))
            except zipfile.BadZipFile as exc:
                raise ValueError("无法解压所选 .zip 文件，请确认压缩包完整未损坏") from exc

            with zf:
                for info in zf.infolist():
                    if info.is_dir():
                        continue
                    rel = _sanitize_rel_path(info.filename)
                    if not rel:
                        continue
                    if len(entries) >= MAX_LIVE2D_FILE_COUNT:
                        raise ValueError(
                            f"Live2D 模型包内文件数量超过上限（最多 {MAX_LIVE2D_FILE_COUNT} 个文件）"
                        )
                    content = zf.read(info)
                    total_size += len(content)
                    if total_size > MAX_LIVE2D_UNCOMPRESSED_BYTES:
                        raise ValueError("Live2D 模型包解压后总大小不能超过 150MB")
                    entries[rel] = content
        else:
            rel = _sanitize_rel_path(filename)
            if not rel:
                raise ValueError(
                    f"不支持的 Live2D 资源文件「{filename}」（仅允许 .zip、.moc3、.json 与常见贴图/音频格式）"
                )
            total_size += len(raw)
            if total_size > MAX_LIVE2D_UNCOMPRESSED_BYTES:
                raise ValueError("Live2D 模型资源总大小不能超过 150MB")
            entries[rel] = raw

    if not entries:
        raise ValueError("未在上传内容中找到有效的 Live2D 模型文件（.moc3 / .model3.json）")

    # 如果所有文件都包在同一个顶层文件夹下，剥离该冗余顶层目录让 URL 更整洁
    split_parts = [PurePosixPath(k).parts for k in entries]
    if all(len(p) > 1 for p in split_parts):
        first_dirs = {p[0] for p in split_parts}
        if len(first_dirs) == 1:
            prefix = next(iter(first_dirs)) + "/"
            entries = {k[len(prefix) :]: v for k, v in entries.items()}

    return entries


def _build_synthesized_model3_json(
    moc3_rel: str,
    entries: dict[str, bytes],
) -> tuple[str, dict[str, Any]]:
    """当用户仅上传 .moc3 + 贴图/动作/物理等文件但缺少 .model3.json 时，自动生成标准 model3.json。"""
    base_dir = posixpath.dirname(moc3_rel)

    def _rel_from_base(path: str) -> str:
        if not base_dir:
            return path
        return posixpath.relpath(path, base_dir)

    textures: list[str] = []
    physics_file = ""
    pose_file = ""
    display_info = ""
    expressions: list[dict[str, str]] = []
    motions: dict[str, list[dict[str, str]]] = {}

    for rel in sorted(entries.keys()):
        lower = rel.lower()
        if lower == moc3_rel.lower():
            continue
        if lower.endswith(".physics3.json") and not physics_file:
            physics_file = _rel_from_base(rel)
        elif lower.endswith(".pose3.json") and not pose_file:
            pose_file = _rel_from_base(rel)
        elif lower.endswith(".cdi3.json") and not display_info:
            display_info = _rel_from_base(rel)
        elif lower.endswith(".exp3.json"):
            exp_name = Path(rel).name[:-len(".exp3.json")]
            expressions.append({"Name": exp_name, "File": _rel_from_base(rel)})
        elif lower.endswith(".motion3.json"):
            stem = Path(rel).name[:-len(".motion3.json")].lower()
            group = "Idle" if "idle" in stem else "TapBody"
            motions.setdefault(group, []).append({"File": _rel_from_base(rel)})
        elif Path(lower).suffix in IMAGE_EXTENSIONS and not _looks_like_preview_image(rel):
            textures.append(_rel_from_base(rel))

    file_refs: dict[str, Any] = {
        "Moc": _rel_from_base(moc3_rel),
        "Textures": textures,
    }
    if physics_file:
        file_refs["Physics"] = physics_file
    if pose_file:
        file_refs["Pose"] = pose_file
    if display_info:
        file_refs["DisplayInfo"] = display_info
    if expressions:
        file_refs["Expressions"] = expressions
    if motions:
        file_refs["Motions"] = motions

    model_doc: dict[str, Any] = {
        "Version": 3,
        "FileReferences": file_refs,
        "Groups": [
            {"Target": "Parameter", "Name": "EyeBlink", "Ids": []},
            {"Target": "Parameter", "Name": "LipSync", "Ids": []},
        ],
    }

    stem = Path(moc3_rel).stem
    model_json_rel = (
        posixpath.join(base_dir, f"{stem}.model3.json")
        if base_dir
        else f"{stem}.model3.json"
    )
    return model_json_rel, model_doc


def _resolve_relative_ref(model_dir: str, ref_path: str) -> str:
    clean_ref = ref_path.replace("\\", "/").lstrip("./")
    if model_dir:
        return posixpath.normpath(posixpath.join(model_dir, clean_ref))
    return posixpath.normpath(clean_ref)


def _url_join_bundle(bundle_id: str, rel_path: str) -> str:
    encoded = "/".join(quote(seg) for seg in rel_path.split("/"))
    return f"/uploads/live2d/{bundle_id}/{encoded}"


def save_live2d_bundle(
    upload_dir: Path,
    uploaded_files: Iterable[tuple[str, bytes]],
    poster_data: Optional[bytes] = None,
    poster_filename: Optional[str] = None,
) -> dict[str, Any]:
    """解析、校验并保存 Live2D Cubism（.moc3 / .model3.json）模型包。"""
    entries = _extract_bundle_entries(uploaded_files)
    lower_lookup = {k.lower(): k for k in entries}
    warnings: list[str] = []

    # 寻找 .model3.json（按路径深度最浅优先）
    model3_candidates = sorted(
        [k for k in entries if k.lower().endswith(".model3.json")],
        key=lambda p: (p.count("/"), len(p)),
    )
    moc3_candidates = sorted(
        [k for k in entries if k.lower().endswith(".moc3")],
        key=lambda p: (p.count("/"), len(p)),
    )

    if not model3_candidates and not moc3_candidates:
        raise ValueError(
            "未检测到 .moc3 或 .model3.json 文件。请上传包含 Live2D Cubism 导出文件（.model3.json、.moc3 及贴图）的 .zip 压缩包或直接选择 .moc3 文件"
        )

    model3_rel = ""
    model_doc: dict[str, Any] = {}
    synthesized_model3 = False

    if model3_candidates:
        model3_rel = model3_candidates[0]
        try:
            decoded = json.loads(entries[model3_rel].decode("utf-8-sig"))
            if not isinstance(decoded, dict):
                raise ValueError("JSON 根节点不是对象")
            model_doc = decoded
        except Exception as exc:
            raise ValueError(f"Live2D 配置文件 {model3_rel} 解析失败：{exc}") from exc
    else:
        # 自动根据 .moc3 及同批资源合成标准 .model3.json
        synthesized_model3 = True
        model3_rel, model_doc = _build_synthesized_model3_json(
            moc3_candidates[0], entries
        )
        entries[model3_rel] = json.dumps(
            model_doc, ensure_ascii=False, indent=2
        ).encode("utf-8")
        warnings.append("未找到 .model3.json，已根据 .moc3 与附属资源自动生成配置")

    model_dir = posixpath.dirname(model3_rel)
    file_refs = model_doc.get("FileReferences")
    if not isinstance(file_refs, dict):
        raise ValueError(f"{model3_rel} 缺少 FileReferences 字段，不符合 Cubism 3/4/5 规范")

    # 定位并校验 .moc3 二进制文件头
    moc_ref = str(file_refs.get("Moc") or "").strip()
    moc3_rel = ""
    if moc_ref:
        resolved_moc = _resolve_relative_ref(model_dir, moc_ref)
        moc3_rel = lower_lookup.get(resolved_moc.lower(), "")
    if not moc3_rel and moc3_candidates:
        moc3_rel = moc3_candidates[0]
        # 修正 model3.json 中缺失或不匹配的 Moc 相对路径
        file_refs["Moc"] = (
            posixpath.relpath(moc3_rel, model_dir) if model_dir else moc3_rel
        )
        entries[model3_rel] = json.dumps(
            model_doc, ensure_ascii=False, indent=2
        ).encode("utf-8")
        warnings.append("已自动修正 .model3.json 中的 .moc3 引用路径")

    if not moc3_rel or moc3_rel not in entries:
        raise ValueError(
            f"模型包中缺少 .model3.json 引用的核心骨骼文件「{moc_ref or '*.moc3'}」"
        )

    valid_moc, moc_version, moc_version_label = parse_moc3_header(entries[moc3_rel])
    if not valid_moc:
        raise ValueError(
            f"文件「{moc3_rel}」不是有效的 Live2D Cubism .moc3 二进制文件（缺少 MOC3 文件头）"
        )

    # 校验贴图、物理、动作、表情元数据
    raw_textures = file_refs.get("Textures")
    textures_list = [str(t).strip() for t in raw_textures] if isinstance(raw_textures, list) else []
    present_textures = 0
    missing_textures: list[str] = []
    for tex in textures_list:
        if not tex:
            continue
        resolved_tex = _resolve_relative_ref(model_dir, tex)
        if resolved_tex.lower() in lower_lookup:
            present_textures += 1
        else:
            missing_textures.append(tex)

    if not textures_list:
        warnings.append(
            "检测到仅包含 .moc3 骨骼文件，缺少贴图纹理（textures/*.png）。完整渲染请上传包含 .model3.json、.moc3 与贴图的 .zip 压缩包"
        )
    elif missing_textures:
        warnings.append(
            f"缺少 {len(missing_textures)} 张引用贴图（例如 {missing_textures[0]}），渲染可能出现空白区域"
        )

    motion_groups: list[str] = []
    raw_motions = file_refs.get("Motions")
    if isinstance(raw_motions, dict):
        for group_name, items in raw_motions.items():
            if isinstance(items, list) and items:
                motion_groups.append(str(group_name))

    expression_names: list[str] = []
    raw_expressions = file_refs.get("Expressions")
    if isinstance(raw_expressions, list):
        for exp in raw_expressions:
            if isinstance(exp, dict):
                ename = str(exp.get("Name") or exp.get("File") or "").strip()
                if ename:
                    expression_names.append(ename)

    hit_areas: list[str] = []
    raw_hits = model_doc.get("HitAreas")
    if isinstance(raw_hits, list):
        for hit in raw_hits:
            if isinstance(hit, dict) and hit.get("Name"):
                hit_areas.append(str(hit["Name"]))

    has_physics = bool(str(file_refs.get("Physics") or "").strip())

    # 按包内全量文件指纹去重落盘到 <upload_dir>/live2d/<bundle_id>/（相同模型包只占 1 份磁盘）
    bundle_hasher = hashlib.sha256()
    for rel in sorted(entries.keys()):
        bundle_hasher.update(rel.encode("utf-8"))
        bundle_hasher.update(b"\x00")
        bundle_hasher.update(hashlib.sha256(entries[rel]).digest())
    bundle_id = f"l2d_{bundle_hasher.hexdigest()[:18]}"
    bundle_root = (upload_dir / "live2d" / bundle_id).resolve()
    bundle_root.mkdir(parents=True, exist_ok=True)

    for rel, content in entries.items():
        target = (bundle_root / rel).resolve()
        if not str(target).startswith(str(bundle_root)):
            raise ValueError("检测到非法文件路径，已中止导入")
        if target.is_file() and target.stat().st_size == len(content):
            continue
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(content)

    # 封面图：优先使用用户显式上传的 poster，其次取包内 preview/cover/icon 图片
    poster_url = ""
    if poster_data:
        portraits_dir = upload_dir / "portraits"
        portraits_dir.mkdir(parents=True, exist_ok=True)
        poster_url = _save_poster_bytes(
            portraits_dir, poster_data, poster_filename or "poster.png"
        )
    else:
        preview_candidates = sorted(
            [k for k in entries if _looks_like_preview_image(k)],
            key=lambda p: (p.count("/"), len(p)),
        )
        if preview_candidates:
            poster_url = _url_join_bundle(bundle_id, preview_candidates[0])

    model_json_url = _url_join_bundle(bundle_id, model3_rel)
    moc3_url = _url_join_bundle(bundle_id, moc3_rel)

    meta: dict[str, Any] = {
        "bundleId": bundle_id,
        "mediaUrl": model_json_url,
        "modelJsonUrl": model_json_url,
        "moc3Url": moc3_url,
        "moc3Version": moc_version,
        "moc3VersionLabel": moc_version_label,
        "synthesizedModelJson": synthesized_model3,
        "posterUrl": poster_url,
        "motions": motion_groups,
        "expressions": expression_names,
        "hitAreas": hit_areas,
        "hasPhysics": has_physics,
        "textureCount": present_textures,
        "scale": 1.0,
        "offsetX": 0.0,
        "offsetY": 0.0,
        "interactive": True,
        "warnings": warnings,
    }

    return {
        "portraitType": "live2d",
        "portraitUrl": poster_url or model_json_url,
        "bundleId": bundle_id,
        "modelJsonUrl": model_json_url,
        "moc3Url": moc3_url,
        "posterUrl": poster_url,
        "portraitMeta": meta,
    }


def resolve_live2d_runtime_urls(upload_dir: Path) -> dict[str, Any]:
    """解析 Live2D Cubism 运行时脚本地址（优先使用服务器本地 live2d_runtime 目录，否则回退 CDN）。"""
    runtime_dir = upload_dir / "live2d_runtime"
    local_core = runtime_dir / "live2dcubismcore.min.js"
    local_pixi = runtime_dir / "pixi.min.js"
    local_display = runtime_dir / "cubism4.min.js"

    env_core = os.environ.get("LIVE2D_CORE_URL", "").strip()
    env_pixi = os.environ.get("LIVE2D_PIXI_URL", "").strip()
    env_display = os.environ.get("LIVE2D_DISPLAY_URL", "").strip()

    core_url = (
        "/uploads/live2d_runtime/live2dcubismcore.min.js"
        if local_core.is_file()
        else (env_core or DEFAULT_LIVE2D_CORE_CDN)
    )
    pixi_url = (
        "/uploads/live2d_runtime/pixi.min.js"
        if local_pixi.is_file()
        else (env_pixi or DEFAULT_PIXI_CDN)
    )
    display_url = (
        "/uploads/live2d_runtime/cubism4.min.js"
        if local_display.is_file()
        else (env_display or DEFAULT_PIXI_LIVE2D_CDN)
    )

    return {
        "hasLocalCore": local_core.is_file(),
        "hasLocalPixi": local_pixi.is_file(),
        "hasLocalDisplay": local_display.is_file(),
        "coreUrl": core_url,
        "pixiUrl": pixi_url,
        "displayUrl": display_url,
    }


def render_live2d_player_html(
    *,
    model_url: str,
    runtime: dict[str, Any],
    scale: float = 1.0,
    offset_x: float = 0.0,
    offset_y: float = 0.0,
    interactive: bool = True,
    poster_url: str = "",
    player_id: str = "",
) -> str:
    """渲染透明背景的 HTML5 WebGL Live2D Cubism（.moc3）播放器页面。"""
    config_json = json.dumps(
        {
            "modelUrl": model_url,
            "scale": max(0.3, min(3.0, float(scale))),
            "offsetX": max(-1.0, min(1.0, float(offset_x))),
            "offsetY": max(-1.0, min(1.0, float(offset_y))),
            "interactive": bool(interactive),
            "posterUrl": poster_url,
            "playerId": player_id,
            "coreUrl": runtime["coreUrl"],
            "pixiUrl": runtime["pixiUrl"],
            "displayUrl": runtime["displayUrl"],
        },
        ensure_ascii=False,
    ).replace("</", "<\\/")

    return f"""<!DOCTYPE html>
<html lang="zh-CN">
<head>
  <meta charset="UTF-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no" />
  <title>墨屿酒馆 Live2D 舞台</title>
  <style>
    html, body {{
      margin: 0;
      padding: 0;
      width: 100%;
      height: 100%;
      overflow: hidden;
      background: transparent;
      user-select: none;
      -webkit-user-select: none;
      touch-action: manipulation;
      font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", "PingFang SC", "Microsoft YaHei", sans-serif;
    }}
    #stage-wrap {{
      position: relative;
      width: 100%;
      height: 100%;
      overflow: hidden;
      background: transparent;
    }}
    #poster-bg {{
      position: absolute;
      inset: 0;
      width: 100%;
      height: 100%;
      object-fit: cover;
      object-position: center 22%;
      opacity: 0;
      transition: opacity 0.25s ease;
      pointer-events: none;
    }}
    #poster-bg.visible {{
      opacity: 1;
    }}
    #live2d-canvas {{
      position: absolute;
      inset: 0;
      width: 100%;
      height: 100%;
      display: block;
      background: transparent;
    }}
    #status-pill {{
      position: absolute;
      left: 50%;
      bottom: 14px;
      transform: translateX(-50%);
      max-width: 88%;
      padding: 6px 12px;
      border-radius: 999px;
      font-size: 12px;
      line-height: 1.35;
      color: rgba(255, 255, 255, 0.94);
      background: rgba(15, 16, 28, 0.72);
      border: 1px solid rgba(255, 255, 255, 0.2);
      backdrop-filter: blur(8px);
      -webkit-backdrop-filter: blur(8px);
      text-align: center;
      pointer-events: none;
      transition: opacity 0.25s ease;
    }}
    #status-pill.hidden {{
      opacity: 0;
    }}
  </style>
</head>
<body>
  <div id="stage-wrap">
    <img id="poster-bg" alt="" />
    <canvas id="live2d-canvas"></canvas>
    <div id="status-pill">正在加载 Live2D 模型…</div>
  </div>
  <script>
    (function () {{
      const CFG = {config_json};
      const canvas = document.getElementById("live2d-canvas");
      const statusEl = document.getElementById("status-pill");
      const posterEl = document.getElementById("poster-bg");

      if (CFG.posterUrl) {{
        posterEl.src = CFG.posterUrl;
        posterEl.classList.add("visible");
      }}

      let app = null;
      let model = null;
      let currentScale = CFG.scale || 1.0;
      let currentOffsetX = CFG.offsetX || 0.0;
      let currentOffsetY = CFG.offsetY || 0.0;
      let interactive = !!CFG.interactive;

      function emitEvent(type, payload) {{
        const msg = Object.assign({{ source: "moyu-live2d", type: type, playerId: CFG.playerId }}, payload || {{}});
        try {{
          if (window.parent && window.parent !== window) {{
            window.parent.postMessage(msg, "*");
          }}
        }} catch (_) {{}}
        try {{
          if (window.MoyuNativeHost && typeof window.MoyuNativeHost.postEvent === "function") {{
            window.MoyuNativeHost.postEvent(JSON.stringify(msg));
          }}
        }} catch (_) {{}}
      }}

      function showStatus(text, isError) {{
        if (!text) {{
          statusEl.classList.add("hidden");
          return;
        }}
        statusEl.textContent = text;
        statusEl.style.borderColor = isError ? "rgba(255,110,127,0.65)" : "rgba(255,255,255,0.22)";
        statusEl.classList.remove("hidden");
      }}

      function loadScript(src) {{
        return new Promise(function (resolve, reject) {{
          const s = document.createElement("script");
          s.src = src;
          s.async = false;
          s.onload = function () {{ resolve(); }};
          s.onerror = function () {{ reject(new Error("脚本加载失败: " + src)); }};
          document.head.appendChild(s);
        }});
      }}

      function layoutModel() {{
        if (!app || !model) return;
        const w = Math.max(window.innerWidth || 1, 1);
        const h = Math.max(window.innerHeight || 1, 1);
        app.renderer.resize(w, h);
        const origW = (model.internalModel && model.internalModel.originalWidth) || model.width || 1000;
        const origH = (model.internalModel && model.internalModel.originalHeight) || model.height || 1000;
        const baseScale = Math.min(w / origW, (h * 0.96) / origH);
        const finalScale = Math.max(0.02, baseScale * currentScale);
        model.anchor.set(0.5, 0.5);
        model.scale.set(finalScale, finalScale);
        model.x = w * (0.5 + currentOffsetX * 0.45);
        model.y = h * (0.54 + currentOffsetY * 0.45);
      }}

      function triggerMotion(group) {{
        if (!model) return false;
        try {{
          const target = group || "Idle";
          model.motion(target);
          return true;
        }} catch (_) {{
          return false;
        }}
      }}

      function setExpression(name) {{
        if (!model) return false;
        try {{
          model.expression(name);
          return true;
        }} catch (_) {{
          return false;
        }}
      }}

      function lookAt(nx, ny) {{
        if (!model || !interactive) return;
        try {{
          const w = window.innerWidth || 1;
          const h = window.innerHeight || 1;
          model.focus((nx * 0.5 + 0.5) * w, (ny * 0.5 + 0.5) * h);
        }} catch (_) {{}}
      }}

      function setTransform(scale, offsetX, offsetY) {{
        if (typeof scale === "number" && !Number.isNaN(scale)) {{
          currentScale = Math.max(0.3, Math.min(3.0, scale));
        }}
        if (typeof offsetX === "number" && !Number.isNaN(offsetX)) {{
          currentOffsetX = Math.max(-1.0, Math.min(1.0, offsetX));
        }}
        if (typeof offsetY === "number" && !Number.isNaN(offsetY)) {{
          currentOffsetY = Math.max(-1.0, Math.min(1.0, offsetY));
        }}
        layoutModel();
      }}

      function setInteractive(flag) {{
        interactive = !!flag;
      }}

      window.MoyuLive2D = {{
        triggerMotion: triggerMotion,
        setExpression: setExpression,
        lookAt: lookAt,
        setTransform: setTransform,
        setInteractive: setInteractive,
      }};

      window.addEventListener("message", function (ev) {{
        const data = ev && ev.data;
        if (!data || data.target !== "moyu-live2d") return;
        if (CFG.playerId && data.playerId && data.playerId !== CFG.playerId) return;
        switch (data.action) {{
          case "triggerMotion":
            triggerMotion(data.group);
            break;
          case "setExpression":
            setExpression(data.name);
            break;
          case "lookAt":
            lookAt(data.x, data.y);
            break;
          case "setTransform":
            setTransform(data.scale, data.offsetX, data.offsetY);
            break;
          case "setInteractive":
            setInteractive(data.interactive);
            break;
        }}
      }});

      window.addEventListener("pointermove", function (e) {{
        if (!interactive || !model) return;
        try {{
          model.focus(e.clientX, e.clientY);
        }} catch (_) {{}}
      }});

      window.addEventListener("pointerdown", function (e) {{
        if (!interactive || !model) return;
        try {{
          model.tap(e.clientX, e.clientY);
        }} catch (_) {{}}
      }});

      window.addEventListener("resize", layoutModel);

      async function boot() {{
        if (!CFG.modelUrl) {{
          showStatus("未配置 Live2D 模型地址", true);
          emitEvent("error", {{ message: "未配置 Live2D 模型地址" }});
          return;
        }}
        try {{
          await loadScript(CFG.coreUrl);
          await loadScript(CFG.pixiUrl);
          await loadScript(CFG.displayUrl);

          if (!window.PIXI || !window.PIXI.live2d || !window.PIXI.live2d.Live2DModel) {{
            throw new Error("Live2D 运行时初始化失败");
          }}

          app = new window.PIXI.Application({{
            view: canvas,
            autoStart: true,
            resizeTo: window,
            transparent: true,
            backgroundAlpha: 0,
            antialias: true,
            resolution: Math.min(window.devicePixelRatio || 1, 2),
            autoDensity: true,
          }});

          model = await window.PIXI.live2d.Live2DModel.from(CFG.modelUrl, {{
            autoInteract: false,
            autoUpdate: true,
          }});
          app.stage.addChild(model);
          layoutModel();

          posterEl.classList.remove("visible");
          showStatus("", false);

          const settings = (model.internalModel && model.internalModel.settings) || {{}};
          const motions = settings.motions ? Object.keys(settings.motions) : [];
          const expressions = Array.isArray(settings.expressions)
            ? settings.expressions.map(function (item) {{ return item.Name || item.name || item.File || ""; }}).filter(Boolean)
            : [];

          model.on("hit", function (hitAreas) {{
            if (Array.isArray(hitAreas) && hitAreas.length > 0) {{
              triggerMotion("Tap" + hitAreas[0]) || triggerMotion("TapBody");
            }}
          }});

          emitEvent("ready", {{
            motions: motions,
            expressions: expressions,
          }});
        }} catch (err) {{
          const message = (err && err.message) ? String(err.message) : "Live2D 模型加载失败";
          showStatus("Live2D 加载失败：" + message, true);
          emitEvent("error", {{ message: message }});
        }}
      }}

      boot();
    }})();
  </script>
</body>
</html>"""
