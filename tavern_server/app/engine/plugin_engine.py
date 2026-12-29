"""墨屿酒馆第三方插件引擎：
- 兼容 SillyTavern manifest.json + JS/CSS 扩展包（GitHub URL / ZIP / JSON）安全安装与解压；
- 提供服务端声明式钩子管线（提示词注入、正则脚本、采样与思考档位控制、自定义宏、斜杠指令）；
- 提供严格 SSRF 校验、Zip-Slip 防护与插件运行日志环形记录。
"""

from __future__ import annotations

from datetime import datetime, timezone
import hashlib
import io
import ipaddress
import json
from pathlib import Path, PurePosixPath
import re
import shutil
import socket
from typing import Any, Dict, List, Optional, Tuple
from urllib.parse import urlparse
import uuid
import zipfile

from sqlalchemy import select
from sqlalchemy.orm import Session

from ..core.config import get_settings
from ..models.entities import UserPlugin
from .macro_and_status import apply_regex_scripts, expand_macros
from .preset_engine import is_suspicious_system_prefill
from .prompt_builder import insert_before_last_user, insert_before_trailing_prefill, is_background_state_prompt_block
from .ny_bagu_engine import (
    apply_ny_bagu_cleaner,
    extract_default_ny_bagu_config_from_js,
    extract_ny_bagu_configs,
    synthesize_ny_bagu_config_from_bridged_regex,
)

_MAX_ZIP_BYTES = 25 * 1024 * 1024
_MAX_TOTAL_UNCOMPRESSED = 45 * 1024 * 1024
_MAX_SINGLE_FILE_BYTES = 8 * 1024 * 1024
_MAX_FILE_COUNT = 600
_MAX_PLUGIN_LOGS = 50

_ALLOWED_POSITIONS = (
    "system_prefix",
    "system_suffix",
    "before_last_user",
    "after_last_user",
    "depth",
)
_ALLOWED_THINKING_MODES = ("follow", "control", "disable")
_ALLOWED_REASONING_EFFORTS = ("", "none", "minimal", "low", "medium", "high")
_ALLOWED_SESSION_ID_MODES = ("off", "fixed", "random")

_SLUG_CLEAN_RE = re.compile(r"[^a-z0-9_-]+")
_GITHUB_MIRROR_PREFIX_RE = re.compile(
    r"^https://(?:ghproxy\.net|gh-proxy\.com|mirror\.ghproxy\.com|ghfast\.top|ghp\.ci|gh\.llkk\.cc)/(https://.+)$",
    re.IGNORECASE,
)
_GITHUB_URL_RE = re.compile(
    r"^https://github\.com/([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+?)(?:\.git)?(?:/(tree|blob|releases|archive)(?:/(.+))?)?/?$",
    re.IGNORECASE,
)
_SSH_GIT_URL_RE = re.compile(
    r"^git@(github\.com|gitee\.com|gitcode\.com|gitlab\.com):([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+?)(?:\.git)?/?$",
    re.IGNORECASE,
)
_BARE_GIT_HOST_RE = re.compile(
    r"^(github\.com|gitee\.com|gitcode\.com|gitlab\.com|raw\.githubusercontent\.com|codeload\.github\.com)/.+",
    re.IGNORECASE,
)
_GITEE_URL_RE = re.compile(
    r"^https://gitee\.com/([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+?)(?:\.git)?(?:/tree/([A-Za-z0-9_.-]+)(?:/(.+))?)?/?$",
    re.IGNORECASE,
)
_GITCODE_OR_GITLAB_URL_RE = re.compile(
    r"^https://(gitcode\.com|gitlab\.com)/([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+?)(?:\.git)?(?:/-/tree/([A-Za-z0-9_.-]+)(?:/(.+))?)?/?$",
    re.IGNORECASE,
)
_SETTINGS_BACKUP_NAME_RE = re.compile(
    r"(?:设置备份|配置备份|设置|配置|backup|settings|config)",
    re.IGNORECASE,
)
_JS_CODE_HINT_RE = re.compile(
    r"(?:\(\s*function\s*\(|\bfunction\s+[A-Za-z_$]|\b(?:const|let|var)\s+[A-Za-z_$]\w*\s*=|=>\s*\{|document\.|window\.|eventOn\s*\(|TavernHelper|SillyTavern|addEventListener\s*\()",
)
_SCRIPT_VERSION_HINT_RE = re.compile(
    r"""(?:VERSION|SCRIPT_VERSION|PLUGIN_VERSION)\s*=\s*['"]v?(\d+(?:\.\d+){1,3}(?:[-+][A-Za-z0-9.]+)?)['"]""",
    re.IGNORECASE,
)
_NAME_VERSION_HINT_RE = re.compile(r"\bv(\d+(?:\.\d+){1,3})\b", re.IGNORECASE)


def make_plugin_slug(raw: str, fallback: str = "plugin") -> str:
    cleaned = _SLUG_CLEAN_RE.sub("-", (raw or "").strip().lower()).strip("-_")
    return (cleaned[:64] or fallback)[:64]


def _safe_float(val: Any, min_v: float, max_v: float) -> Optional[float]:
    if val is None or val == "":
        return None
    try:
        num = float(val)
    except (TypeError, ValueError):
        return None
    return max(min_v, min(max_v, num))


def _safe_int(val: Any, min_v: int, max_v: int) -> Optional[int]:
    if val is None or val == "":
        return None
    try:
        num = int(val)
    except (TypeError, ValueError):
        return None
    return max(min_v, min(max_v, num))


def normalize_plugin_hooks(raw: Any) -> Dict[str, Any]:
    """标准化插件声明式钩子结构，拦截异常字段与越界值。"""
    src = raw if isinstance(raw, dict) else {}

    # 1. Prompt injections
    injections: List[Dict[str, Any]] = []
    raw_inj = src.get("promptInjections")
    if isinstance(raw_inj, list):
        for idx, item in enumerate(raw_inj[:30]):
            if not isinstance(item, dict):
                continue
            content = str(item.get("content") or "").strip()
            if not content:
                continue
            pos = str(item.get("position") or "system_suffix").strip().lower()
            if pos not in _ALLOWED_POSITIONS:
                pos = "system_suffix"
            role = str(item.get("role") or "system").strip().lower()
            if role not in ("system", "user", "assistant"):
                role = "system"
            depth = _safe_int(item.get("depth"), 0, 20)
            injections.append(
                {
                    "id": str(item.get("id") or f"inj_{idx + 1}")[:48],
                    "name": str(item.get("name") or f"注入规则 {idx + 1}").strip()[:80],
                    "position": pos,
                    "role": role,
                    "depth": depth if depth is not None else 1,
                    "content": content[:8000],
                    "enabled": item.get("enabled") is not False,
                }
            )

    # 2. SillyTavern-compatible Regex scripts（对齐预设正则规格，完整保留长 HTML/CSS 美化与 trimStrings）
    regex_rules: List[Dict[str, Any]] = []
    raw_rx = src.get("regexRules")
    if isinstance(raw_rx, list):
        for idx, item in enumerate(raw_rx[:160]):
            if not isinstance(item, dict):
                continue
            find_rx = str(item.get("findRegex") or "").strip()
            if not find_rx or len(find_rx) > 4000:
                continue
            places_raw = item.get("placement")
            if isinstance(places_raw, list):
                parsed_places: List[int] = []
                for p in places_raw:
                    if isinstance(p, bool):
                        continue
                    try:
                        pi = int(p)
                    except (TypeError, ValueError):
                        continue
                    if pi in (1, 2, 3) and pi not in parsed_places:
                        parsed_places.append(pi)
                    elif pi == 0 and 2 not in parsed_places:
                        # SillyTavern MD_DISPLAY(0) 对应墨屿的展示/输出管道
                        parsed_places.append(2)
                places = parsed_places or [2]
            else:
                places = [2]
            raw_trims = item.get("trimStrings")
            trim_strings = (
                [str(s)[:200] for s in raw_trims[:20] if isinstance(s, str) and s]
                if isinstance(raw_trims, list)
                else []
            )
            min_d = _safe_int(item.get("minDepth"), 0, 500)
            max_d = _safe_int(item.get("maxDepth"), 0, 500)
            entry: Dict[str, Any] = {
                "id": str(item.get("id") or f"rx_{idx + 1}")[:48],
                "scriptName": str(item.get("scriptName") or item.get("name") or f"正则 {idx + 1}").strip()[:80],
                "findRegex": find_rx,
                "replaceString": str(item.get("replaceString") or "")[:262144],
                "trimStrings": trim_strings,
                "placement": places,
                "disabled": bool(item.get("disabled", False)),
                "promptOnly": bool(item.get("promptOnly", False)),
                "markdownOnly": bool(item.get("markdownOnly", False)),
                "runOnEdit": bool(item.get("runOnEdit", False)),
                "substituteRegex": int(item.get("substituteRegex") or 0) if str(item.get("substituteRegex") or "0").isdigit() else 0,
                "minDepth": min_d,
                "maxDepth": max_d,
            }
            if item.get("candidatePool"):
                entry["candidatePool"] = True
            if item.get("applyToDialogue"):
                entry["applyToDialogue"] = True
            if item.get("keepFirst"):
                entry["keepFirst"] = True
            if item.get("category"):
                entry["category"] = str(item.get("category"))[:32]
            regex_rules.append(entry)

    # 3. Safe request / sampling / thinking overrides
    raw_ov = src.get("requestOverrides") if isinstance(src.get("requestOverrides"), dict) else {}
    thinking_mode = str(raw_ov.get("thinkingMode") or raw_ov.get("thinking_mode") or "follow").strip().lower()
    if thinking_mode not in _ALLOWED_THINKING_MODES:
        thinking_mode = "follow"
    reasoning_effort = str(
        raw_ov.get("reasoningEffort") or raw_ov.get("reasoning_effort") or ""
    ).strip().lower()
    if reasoning_effort not in _ALLOWED_REASONING_EFFORTS:
        reasoning_effort = ""
    stream_raw = raw_ov.get("stream")
    stream_val: Optional[bool] = stream_raw if isinstance(stream_raw, bool) else None
    session_id_mode = str(
        raw_ov.get("sessionIdMode") or raw_ov.get("session_id_mode") or "off"
    ).strip().lower()
    if session_id_mode not in _ALLOWED_SESSION_ID_MODES:
        session_id_mode = "off"
    assistant_prefill = str(
        raw_ov.get("assistantPrefill") or raw_ov.get("assistant_prefill") or ""
    )[:500]
    anti_truncation = bool(
        raw_ov.get("antiTruncation")
        if raw_ov.get("antiTruncation") is not None
        else raw_ov.get("anti_truncation", False)
    )
    raw_extra = raw_ov.get("extraBody") or raw_ov.get("extra_body")
    extra_body: Dict[str, Any] = {}
    if isinstance(raw_extra, dict):
        seed_val = _safe_int(raw_extra.get("seed"), 0, 2147483647)
        if seed_val is not None:
            extra_body["seed"] = seed_val
        rep_pen = _safe_float(raw_extra.get("repetition_penalty"), 0.5, 2.0)
        if rep_pen is not None:
            extra_body["repetition_penalty"] = rep_pen
        tb_val = _safe_int(raw_extra.get("thinking_budget"), 0, 65536)
        if tb_val is not None:
            extra_body["thinking_budget"] = tb_val

    has_explicit_override = (
        thinking_mode != "follow"
        or bool(reasoning_effort)
        or stream_val is not None
        or session_id_mode != "off"
        or bool(assistant_prefill.strip())
        or anti_truncation
        or bool(extra_body)
        or any(
            raw_ov.get(k) is not None
            for k in (
                "temperature",
                "top_p",
                "max_tokens",
                "frequency_penalty",
                "presence_penalty",
                "top_k",
                "min_p",
            )
        )
    )
    raw_respect = raw_ov.get("respectTavernSettings")
    if isinstance(raw_respect, bool):
        respect_tavern = raw_respect
    else:
        respect_tavern = not has_explicit_override

    overrides: Dict[str, Any] = {
        "respectTavernSettings": respect_tavern,
        "thinkingMode": thinking_mode,
        "reasoningEffort": reasoning_effort,
        "stream": stream_val,
        "sessionIdMode": session_id_mode,
        "assistantPrefill": assistant_prefill,
        "antiTruncation": anti_truncation,
        "extraBody": extra_body,
        "temperature": _safe_float(raw_ov.get("temperature"), 0.0, 2.0),
        "top_p": _safe_float(raw_ov.get("top_p"), 0.01, 1.0),
        "max_tokens": _safe_int(raw_ov.get("max_tokens"), 128, 65536),
        "frequency_penalty": _safe_float(raw_ov.get("frequency_penalty"), -2.0, 2.0),
        "presence_penalty": _safe_float(raw_ov.get("presence_penalty"), -2.0, 2.0),
        "top_k": _safe_int(raw_ov.get("top_k"), 1, 500),
        "min_p": _safe_float(raw_ov.get("min_p"), 0.0, 1.0),
    }

    # 4. Custom macros
    macros: Dict[str, str] = {}
    raw_macros = src.get("macros")
    if isinstance(raw_macros, dict):
        for k, v in list(raw_macros.items())[:40]:
            ck = re.sub(r"[^A-Za-z0-9_.-]+", "", str(k or "").strip())[:48]
            if ck:
                macros[ck] = str(v or "")[:1000]

    # 5. Custom slash commands
    slash_commands: List[Dict[str, str]] = []
    raw_cmds = src.get("slashCommands")
    if isinstance(raw_cmds, list):
        seen_cmds: set[str] = set()
        for item in raw_cmds[:20]:
            if not isinstance(item, dict):
                continue
            cname = str(item.get("name") or "").strip().lstrip("/")
            cname = re.sub(r"[^A-Za-z0-9_-]+", "", cname)[:32]
            if not cname or cname.lower() in seen_cmds:
                continue
            seen_cmds.add(cname.lower())
            slash_commands.append(
                {
                    "name": f"/{cname}",
                    "description": str(item.get("description") or "插件自定义指令").strip()[:120],
                    "template": str(item.get("template") or "").strip()[:1000],
                }
            )

    return {
        "promptInjections": injections,
        "regexRules": regex_rules,
        "requestOverrides": overrides,
        "macros": macros,
        "slashCommands": slash_commands,
    }


def validate_public_https_url(raw_url: str) -> str:
    """严格 SSRF 防护：仅允许公网 HTTPS 地址，拒绝回环/内网/链路本地/元数据 IP。"""
    url = (raw_url or "").strip()
    if not url:
        raise ValueError("请输入插件下载地址或 GitHub 仓库链接")
    parsed = urlparse(url)
    if parsed.scheme.lower() != "https" or not parsed.hostname:
        raise ValueError("出于安全隔离要求，插件仅支持 HTTPS 公开地址安装")

    host = parsed.hostname.strip().lower()
    if host in ("localhost", "localhost.localdomain") or host.endswith(".local"):
        raise ValueError("禁止从本机或内网地址安装插件")

    try:
        direct_ip = ipaddress.ip_address(host)
    except ValueError:
        direct_ip = None

    if direct_ip is not None:
        if not direct_ip.is_global:
            raise ValueError("禁止访问私有或保留 IP 网段")
        return url

    try:
        infos = socket.getaddrinfo(host, parsed.port or 443, type=socket.SOCK_STREAM)
    except OSError as exc:
        raise ValueError(f"无法解析插件主机域名：{host}") from exc

    if not infos:
        raise ValueError(f"无法解析插件主机域名：{host}")
    for info in infos:
        ip_str = info[4][0]
        ip_obj = ipaddress.ip_address(ip_str)
        if not ip_obj.is_global:
            raise ValueError("目标域名解析到非公网地址，已拦截")
    return url


def _strip_url_query_fragment(url: str) -> str:
    return (url or "").strip().split("#", 1)[0].split("?", 1)[0].rstrip("/")


def _normalize_user_repo_url(raw_url: str) -> str:
    """规范化常见仓库粘贴格式（git@github.com:owner/repo.git、省略 https:// 的主流托管地址等），不放宽 http:// 拦截。"""
    s = (raw_url or "").strip()
    if not s:
        return s
    ssh_m = _SSH_GIT_URL_RE.match(s)
    if ssh_m:
        return f"https://{ssh_m.group(1)}/{ssh_m.group(2)}/{ssh_m.group(3)}"
    if _BARE_GIT_HOST_RE.match(s):
        return f"https://{s}"
    return s


def resolve_remote_install_candidates(raw_url: str) -> List[Tuple[str, str, str]]:
    """将用户输入的 GitHub / Gitee / GitCode / GitLab / 镜像 / 直链解析为候选下载列表 [(download_url, kind, subdir)]。"""
    clean = validate_public_https_url(_normalize_user_repo_url(raw_url))
    # 若用户粘贴了常见 GitHub 镜像前缀（如 https://ghproxy.net/https://github.com/...），同时解析原仓库与镜像
    mirror_m = _GITHUB_MIRROR_PREFIX_RE.match(clean)
    mirror_prefix = ""
    canonical = clean
    if mirror_m:
        inner_url = mirror_m.group(1)
        mirror_prefix = clean[: len(clean) - len(inner_url)]
        canonical = validate_public_https_url(inner_url)

    no_qf = _strip_url_query_fragment(canonical)
    lower_no_qf = no_qf.lower()
    candidates: List[Tuple[str, str, str]] = []
    seen: set[str] = set()

    def _add(u: str, kind: str, subdir: str = "") -> None:
        if u and u not in seen:
            seen.add(u)
            candidates.append((u, kind, subdir))

    # 1. GitHub 仓库（支持根仓库、.git、/tree/branch[/subdir]、/blob/branch/path、/releases、/archive）
    gh_m = _GITHUB_URL_RE.match(no_qf)
    if gh_m:
        owner, repo, section, rest = gh_m.group(1), gh_m.group(2), (gh_m.group(3) or "").lower(), (gh_m.group(4) or "").strip("/")
        if section == "archive":
            _add(canonical, "zip", "")
            if mirror_prefix:
                _add(mirror_prefix + canonical, "zip", "")
            return candidates
        if section == "releases" and lower_no_qf.endswith(".zip"):
            if mirror_prefix:
                _add(mirror_prefix + canonical, "zip", "")
            _add(canonical, "zip", "")
            _add(f"https://codeload.github.com/{owner}/{repo}/zip/HEAD", "zip", "")
            return candidates
        if section == "blob" and rest:
            parts = rest.split("/", 1)
            branch = parts[0]
            rel_path = parts[1] if len(parts) > 1 else ""
            if rel_path.lower().endswith((".js", ".mjs", ".json")) and not rel_path.lower().endswith("manifest.json"):
                raw_direct = f"https://raw.githubusercontent.com/{owner}/{repo}/{branch}/{rel_path}"
                kind = "json" if rel_path.lower().endswith(".json") else "js"
                _add(raw_direct, kind, "")
                if mirror_prefix:
                    _add(mirror_prefix + raw_direct, kind, "")
                return candidates
            subdir = rel_path.rsplit("/", 1)[0] if "/" in rel_path else ""
            zip_u = f"https://codeload.github.com/{owner}/{repo}/zip/refs/heads/{branch}"
            _add(zip_u, "zip", subdir)
            _add(f"https://github.com/{owner}/{repo}/archive/refs/heads/{branch}.zip", "zip", subdir)
            if mirror_prefix:
                _add(mirror_prefix + f"https://github.com/{owner}/{repo}/archive/refs/heads/{branch}.zip", "zip", subdir)
            return candidates

        branch = ""
        subdir = ""
        if section == "tree" and rest:
            parts = rest.split("/", 1)
            branch = parts[0]
            subdir = parts[1] if len(parts) > 1 else ""

        if branch:
            branch_urls = [
                f"https://codeload.github.com/{owner}/{repo}/zip/refs/heads/{branch}",
                f"https://codeload.github.com/{owner}/{repo}/zip/refs/tags/{branch}",
                f"https://github.com/{owner}/{repo}/archive/refs/heads/{branch}.zip",
            ]
        else:
            # codeload /zip/HEAD 无需调用 GitHub API 即可自动拉取仓库默认分支（兼容 main / master / dev / v2 等任意默认分支）
            branch_urls = [
                f"https://codeload.github.com/{owner}/{repo}/zip/HEAD",
                f"https://codeload.github.com/{owner}/{repo}/zip/refs/heads/main",
                f"https://codeload.github.com/{owner}/{repo}/zip/refs/heads/master",
                f"https://github.com/{owner}/{repo}/archive/HEAD.zip",
            ]

        if mirror_prefix:
            for u in branch_urls:
                if u.startswith("https://github.com/"):
                    _add(mirror_prefix + u, "zip", subdir)
        for u in branch_urls:
            _add(u, "zip", subdir)
        return candidates

    # 2. Gitee 仓库
    gt_m = _GITEE_URL_RE.match(no_qf)
    if gt_m:
        owner, repo, branch, subdir = gt_m.group(1), gt_m.group(2), gt_m.group(3) or "", (gt_m.group(4) or "").strip("/")
        branches = [branch] if branch else ["master", "main"]
        for br in branches:
            _add(f"https://gitee.com/{owner}/{repo}/repository/archive/{br}.zip", "zip", subdir)
        return candidates

    # 3. GitCode / GitLab 仓库
    gl_m = _GITCODE_OR_GITLAB_URL_RE.match(no_qf)
    if gl_m:
        host, owner, repo, branch, subdir = gl_m.group(1), gl_m.group(2), gl_m.group(3), gl_m.group(4) or "", (gl_m.group(5) or "").strip("/")
        branches = [branch] if branch else ["main", "master"]
        for br in branches:
            _add(f"https://{host}/{owner}/{repo}/-/archive/{br}/{repo}-{br}.zip", "zip", subdir)
        return candidates

    # 4. 直链文件（.json / .js / .mjs / .zip）
    if lower_no_qf.endswith(".json"):
        _add(clean, "json", "")
        if canonical != clean:
            _add(canonical, "json", "")
        return candidates
    if lower_no_qf.endswith((".js", ".mjs")):
        _add(clean, "js", "")
        if canonical != clean:
            _add(canonical, "js", "")
        return candidates
    _add(clean, "zip", "")
    if canonical != clean:
        _add(canonical, "zip", "")
    return candidates


def _safe_rel_posix(raw_name: str) -> Optional[str]:
    norm = raw_name.replace("\\", "/").lstrip("/")
    if not norm or norm.endswith("/"):
        return None
    parts = PurePosixPath(norm).parts
    if not parts or any(p in ("..", ".", "") or ":" in p for p in parts):
        return None
    return "/".join(parts)


def extract_safe_plugin_zip(
    zip_bytes: bytes,
    target_dir: Path,
    *,
    fallback_name: str = "导入插件",
    subdir: str = "",
) -> Dict[str, Any]:
    """安全解压 SillyTavern / 墨屿插件 ZIP 包并解析 manifest.json（防 Zip-Slip 与软链逃逸）。"""
    if not zip_bytes:
        raise ValueError("插件压缩包为空")
    if len(zip_bytes) > _MAX_ZIP_BYTES:
        raise ValueError(f"插件包体积超过上限（最大 {_MAX_ZIP_BYTES // (1024 * 1024)} MB）")

    try:
        zf = zipfile.ZipFile(io.BytesIO(zip_bytes))
    except zipfile.BadZipFile as exc:
        raise ValueError("不是有效的 .zip 插件压缩包（请检查链接是否为公开仓库或有效 ZIP 直链）") from exc

    members: List[Tuple[zipfile.ZipInfo, str]] = []
    total_size = 0
    with zf:
        for info in zf.infolist():
            if info.is_dir():
                continue
            # 拒绝符号链接（Unix mode 0120000）
            unix_mode = (info.external_attr >> 16) & 0o170000
            if unix_mode == 0o120000:
                continue
            rel = _safe_rel_posix(info.filename)
            if not rel:
                continue
            if rel.startswith("__MACOSX/") or "/.git/" in f"/{rel}":
                continue
            if info.file_size > _MAX_SINGLE_FILE_BYTES:
                raise ValueError(f"插件内单文件过大：{rel}")
            total_size += info.file_size
            if total_size > _MAX_TOTAL_UNCOMPRESSED:
                raise ValueError("插件解压后总大小超过 45 MB 限制")
            members.append((info, rel))
            if len(members) > _MAX_FILE_COUNT:
                raise ValueError(f"插件内文件数量过多（上限 {_MAX_FILE_COUNT} 个）")

        if not members:
            raise ValueError("压缩包中未发现有效插件文件")

        # 若所有文件都在同一个顶层目录（典型 GitHub 归档 repo-main/...），自动剥离顶层目录
        top_dirs = {rel.split("/", 1)[0] for _, rel in members if "/" in rel}
        has_root_file = any("/" not in rel for _, rel in members)
        strip_prefix = ""
        if not has_root_file and len(top_dirs) == 1:
            strip_prefix = next(iter(top_dirs)) + "/"

        normalized_files: List[Tuple[zipfile.ZipInfo, str]] = []
        for info, rel in members:
            sub = rel[len(strip_prefix) :] if strip_prefix and rel.startswith(strip_prefix) else rel
            if sub:
                normalized_files.append((info, sub))

        # 若用户指定了 GitHub /tree/branch/subdir 子目录，优先切入该子目录
        clean_subdir = (subdir or "").strip().replace("\\", "/").strip("/")
        if clean_subdir:
            sub_pfx = clean_subdir + "/"
            scoped = [
                (i, r[len(sub_pfx) :])
                for i, r in normalized_files
                if r.startswith(sub_pfx) and len(r) > len(sub_pfx)
            ]
            if scoped:
                normalized_files = scoped

        # 查找 manifest.json（优先根目录，其次最多 2 层子目录）
        manifest_entry = None
        for info, rel in normalized_files:
            if rel.lower() == "manifest.json":
                manifest_entry = (info, rel)
                break
        if manifest_entry is None:
            nested_manifests = [
                (info, rel)
                for info, rel in normalized_files
                if rel.lower().endswith("/manifest.json") and rel.count("/") <= 2
            ]
            nested_manifests.sort(key=lambda pair: pair[1].count("/"))
            if nested_manifests:
                info, rel = nested_manifests[0]
                sub_prefix = rel.rsplit("/", 1)[0] + "/"
                normalized_files = [
                    (i, r[len(sub_prefix) :])
                    for i, r in normalized_files
                    if r.startswith(sub_prefix)
                ]
                manifest_entry = (info, "manifest.json")

        manifest: Dict[str, Any] = {}
        if manifest_entry is not None:
            try:
                parsed_m = json.loads(zf.read(manifest_entry[0]).decode("utf-8-sig"))
                if isinstance(parsed_m, dict):
                    manifest = parsed_m
            except Exception as exc:
                raise ValueError(f"manifest.json 解析失败：{exc}") from exc

        # 自动定位入口 JS 与 CSS
        entry_js = str(manifest.get("js") or "").strip().lstrip("./")
        entry_css = str(manifest.get("css") or "").strip().lstrip("./")
        rel_set = {rel for _, rel in normalized_files}
        rel_lower_map = {rel.lower(): rel for _, rel in normalized_files}

        if entry_js and entry_js not in rel_set:
            entry_js = rel_lower_map.get(entry_js.lower(), "")
        if not entry_js:
            for candidate in ("index.js", "main.js", "plugin.js", "script.js", "extension.js", "index.mjs"):
                if candidate in rel_lower_map:
                    entry_js = rel_lower_map[candidate]
                    break
        if not entry_js:
            root_js = [
                rel for _, rel in normalized_files
                if "/" not in rel and rel.lower().endswith((".js", ".mjs"))
            ]
            if len(root_js) == 1:
                entry_js = root_js[0]
        if entry_css and entry_css not in rel_set:
            entry_css = rel_lower_map.get(entry_css.lower(), "")
        if not entry_css:
            for css_cand in ("style.css", "styles.css", "index.css"):
                if css_cand in rel_lower_map:
                    entry_css = rel_lower_map[css_cand]
                    break

        if not manifest and not entry_js:
            raise ValueError("压缩包缺少 SillyTavern manifest.json 或入口 JS 文件")

        # 原子写入目标目录
        if target_dir.exists():
            shutil.rmtree(target_dir, ignore_errors=True)
        target_dir.mkdir(parents=True, exist_ok=True)
        resolved_root = target_dir.resolve()
        saved_files: List[str] = []
        for info, rel in normalized_files:
            dest = (resolved_root / rel).resolve()
            if not dest.is_relative_to(resolved_root):
                continue
            dest.parent.mkdir(parents=True, exist_ok=True)
            dest.write_bytes(zf.read(info))
            saved_files.append(rel)

    display_name = str(
        manifest.get("display_name") or manifest.get("name") or fallback_name
    ).strip()[:160]
    hooks = normalize_plugin_hooks(manifest.get("moyu_hooks") or manifest.get("hooks"))
    has_hooks = bool(
        hooks["promptInjections"]
        or hooks["regexRules"]
        or hooks["macros"]
        or hooks["slashCommands"]
        or (
            not hooks["requestOverrides"].get("respectTavernSettings", True)
            and (
                hooks["requestOverrides"].get("thinkingMode") != "follow"
                or hooks["requestOverrides"].get("stream") is not None
            )
        )
    )
    runtime_type = (
        "hybrid"
        if (entry_js and has_hooks)
        else ("sillytavern_js" if entry_js else "declarative")
    )

    try:
        loading_order = int(manifest.get("loading_order", 100) or 100)
    except (TypeError, ValueError):
        loading_order = 100

    return {
        "name": display_name or fallback_name,
        "slug": make_plugin_slug(manifest.get("slug") or display_name, fallback="st-ext"),
        "version": str(manifest.get("version") or "1.0.0").strip()[:40],
        "author": str(manifest.get("author") or "第三方作者").strip()[:120],
        "description": str(manifest.get("description") or "").strip()[:1000],
        "home_page": str(manifest.get("homePage") or manifest.get("homepage") or "").strip()[:512],
        "manifest": manifest,
        "entry_js": entry_js,
        "entry_css": entry_css,
        "runtime_type": runtime_type,
        "hooks": hooks,
        "settings": manifest.get("default_settings") if isinstance(manifest.get("default_settings"), dict) else {},
        "load_order": max(0, min(9999, loading_order)),
        "files": saved_files,
    }


def extract_single_js_plugin(
    js_bytes: bytes,
    target_dir: Path,
    *,
    filename: str = "script.js",
) -> Dict[str, Any]:
    """将单文件远程或本地 .js / .mjs 脚本封装为可运行的 SillyTavern 沙盒插件。"""
    if not js_bytes or not js_bytes.strip():
        raise ValueError("脚本文件为空")
    if len(js_bytes) > _MAX_SINGLE_FILE_BYTES:
        raise ValueError("单文件脚本体积超过 8 MB 上限")
    text = js_bytes.decode("utf-8-sig", errors="replace")
    stem = Path(filename or "script.js").stem.strip() or "第三方脚本"
    if target_dir.exists():
        shutil.rmtree(target_dir, ignore_errors=True)
    target_dir.mkdir(parents=True, exist_ok=True)
    (target_dir / "index.js").write_text(text, encoding="utf-8")
    manifest = {
        "display_name": stem[:160],
        "js": "index.js",
        "version": "1.0.0",
        "author": "第三方脚本",
        "description": f"单文件脚本插件（{filename}）",
    }
    (target_dir / "manifest.json").write_text(
        json.dumps(manifest, ensure_ascii=False, indent=2),
        encoding="utf-8",
    )
    return {
        "name": stem[:160],
        "slug": make_plugin_slug(stem, fallback="js-script"),
        "version": "1.0.0",
        "author": "第三方脚本",
        "description": manifest["description"],
        "home_page": "",
        "manifest": manifest,
        "entry_js": "index.js",
        "entry_css": "",
        "runtime_type": "sillytavern_js",
        "hooks": normalize_plugin_hooks({}),
        "settings": {},
        "load_order": 100,
        "files": ["manifest.json", "index.js"],
    }


def _extract_all_tavern_helper_script_objs(decoded: Any) -> List[Dict[str, Any]]:
    """提取酒馆助手（JS-Slash-Runner / TavernHelper）导出的全部有效脚本对象（支持单脚本、folder 多脚本包与数组）。"""
    candidates: List[Dict[str, Any]] = []
    if isinstance(decoded, dict):
        if isinstance(decoded.get("content"), str):
            candidates.append(decoded)
        for list_key in ("scripts", "items"):
            val = decoded.get(list_key)
            if isinstance(val, list):
                candidates.extend(x for x in val if isinstance(x, dict))
    elif isinstance(decoded, list):
        candidates.extend(x for x in decoded if isinstance(x, dict))

    valid: List[Dict[str, Any]] = []
    for obj in candidates:
        content = obj.get("content")
        if not isinstance(content, str) or len(content.strip()) < 24:
            continue
        obj_type = str(obj.get("type") or "").strip().lower()
        has_script_shape = (
            obj_type == "script"
            or "button" in obj
            or "info" in obj
            or ("id" in obj and "name" in obj)
        )
        if (has_script_shape and _JS_CODE_HINT_RE.search(content)) or (
            obj_type == "script" and len(content.strip()) >= 40
        ):
            valid.append(obj)
    return valid


def _extract_single_tavern_helper_script_obj(decoded: Any) -> Optional[Dict[str, Any]]:
    """识别酒馆助手（JS-Slash-Runner / TavernHelper）导出的脚本 JSON（单个对象、数组或 scripts 包装）。"""
    objs = _extract_all_tavern_helper_script_objs(decoded)
    return objs[0] if objs else None


def is_tavern_helper_script_json(decoded: Any) -> bool:
    """判断一份 JSON 是否为酒馆助手 / JS-Slash-Runner 可执行脚本包（如双马尾插件 v5.5.22.json）。"""
    return _extract_single_tavern_helper_script_obj(decoded) is not None


def _normalize_tavern_helper_buttons(raw_button: Any) -> List[Dict[str, Any]]:
    """提取酒馆助手脚本的自定义按钮列表（支持 button.buttons 或直接数组）。"""
    buttons_src: List[Any] = []
    if isinstance(raw_button, dict):
        if raw_button.get("enabled") is False:
            return []
        if isinstance(raw_button.get("buttons"), list):
            buttons_src = raw_button["buttons"]
    elif isinstance(raw_button, list):
        buttons_src = raw_button

    out: List[Dict[str, Any]] = []
    seen: set[str] = set()
    for item in buttons_src[:24]:
        if isinstance(item, str):
            name = item.strip()[:80]
            visible = True
        elif isinstance(item, dict):
            name = str(item.get("name") or item.get("label") or "").strip()[:80]
            visible = item.get("visible") is not False
        else:
            continue
        if not name or not visible or name in seen:
            continue
        seen.add(name)
        out.append({"name": name, "visible": True})
    return out


def extract_tavern_helper_script_plugin(
    decoded: Any,
    target_dir: Path,
    *,
    filename: str = "script.json",
) -> Dict[str, Any]:
    """将酒馆助手（JS-Slash-Runner / TavernHelper）单脚本或 folder 多脚本包 JSON 提取为完整可运行的沙盒插件。"""
    all_objs = _extract_all_tavern_helper_script_objs(decoded)
    if not all_objs:
        raise ValueError("未找到有效的酒馆助手脚本内容")

    # 优先保留全部 enabled != False 的脚本；若全部被禁用则回退全部保留
    active_objs = [o for o in all_objs if o.get("enabled") is not False] or all_objs
    is_folder = isinstance(decoded, dict) and str(decoded.get("type") or "").strip().lower() == "folder"
    primary = active_objs[0]

    total_bytes = sum(len(str(o.get("content") or "").encode("utf-8", errors="ignore")) for o in active_objs)
    if total_bytes > _MAX_SINGLE_FILE_BYTES * 2:
        raise ValueError("脚本包总大小超过 16 MB 上限")

    stem = Path(filename or "script.json").stem.strip() or "酒馆助手脚本"
    if is_folder and str(decoded.get("name") or "").strip():
        name = str(decoded.get("name") or "").strip()[:160]
        script_id = str(decoded.get("id") or make_plugin_slug(name, fallback="th-folder"))[:96]
    else:
        name = str(primary.get("name") or primary.get("display_name") or stem).strip()[:160] or stem
        script_id = str(primary.get("id") or make_plugin_slug(name, fallback="th-script"))[:96]

    first_js = str(primary.get("content") or "")
    version = str((decoded.get("version") if isinstance(decoded, dict) else "") or primary.get("version") or "").strip()
    if not version:
        vm = _SCRIPT_VERSION_HINT_RE.search(first_js[:12000])
        if vm:
            version = vm.group(1)
    if not version:
        nm = _NAME_VERSION_HINT_RE.search(name) or _NAME_VERSION_HINT_RE.search(stem)
        if nm:
            version = nm.group(1)
    version = (version or "1.0.0")[:40]

    # 聚合简介、按钮与初始配置
    desc_parts: List[str] = []
    merged_buttons: List[Dict[str, Any]] = []
    seen_btn: set[str] = set()
    settings: Dict[str, Any] = {}
    bundle_meta: List[Dict[str, Any]] = []
    for idx, obj in enumerate(active_objs):
        info_text = str(obj.get("info") or obj.get("description") or "").strip()
        if info_text:
            clean_i = re.sub(r"\s+", " ", re.sub(r"<[^>]+>", " ", info_text)).strip()
            if clean_i:
                desc_parts.append(f"[{obj.get('name') or f'脚本{idx + 1}'}] {clean_i[:240]}")
        for b in _normalize_tavern_helper_buttons(obj.get("button")):
            if b["name"] not in seen_btn:
                seen_btn.add(b["name"])
                merged_buttons.append(b)
        raw_data = obj.get("data")
        if isinstance(raw_data, dict):
            settings.update(raw_data)

    plain_desc = "；".join(desc_parts)[:1000]
    if not plain_desc:
        if len(active_objs) > 1:
            names_joined = "、".join(str(o.get("name") or f"脚本{i + 1}") for i, o in enumerate(active_objs[:6]))
            plain_desc = f"酒馆助手多脚本组合包（共 {len(active_objs)} 个协同脚本：{names_joined}），支持 AutoCardUpdaterAPI 联动与常驻面板。"
        else:
            plain_desc = f"酒馆助手（TavernHelper）兼容脚本（{name}），已在沙盒内激活原生面板与设置。"

    if target_dir.exists():
        shutil.rmtree(target_dir, ignore_errors=True)
    target_dir.mkdir(parents=True, exist_ok=True)

    written_files: List[str] = ["manifest.json", "index.js"]
    if len(active_objs) == 1:
        (target_dir / "index.js").write_text(first_js, encoding="utf-8")
        bundle_meta.append(
            {
                "id": str(primary.get("id") or script_id),
                "name": str(primary.get("name") or name),
                "file": "index.js",
            }
        )
    else:
        # 多脚本包：拆分为独立 ES Module 子文件（各自隔离局部作用域防 const/function 重名，共享同一沙盒 window/事件/AutoCardUpdaterAPI）
        import_lines: List[str] = [
            f"// 墨屿酒馆 · 酒馆助手多脚本组合包协调入口（{name}，共 {len(active_objs)} 个协同脚本）",
        ]
        for idx, obj in enumerate(active_objs):
            sub_file = f"script_{idx}.js"
            sub_code = str(obj.get("content") or "")
            (target_dir / sub_file).write_text(sub_code, encoding="utf-8")
            written_files.append(sub_file)
            sub_name = str(obj.get("name") or f"脚本{idx + 1}").strip()[:80]
            bundle_meta.append(
                {
                    "id": str(obj.get("id") or f"{script_id}_{idx}"),
                    "name": sub_name,
                    "file": sub_file,
                }
            )
            import_lines.append(f"import './{sub_file}';")
        (target_dir / "index.js").write_text("\n".join(import_lines) + "\n", encoding="utf-8")

    manifest = {
        "display_name": name,
        "js": "index.js",
        "version": version,
        "author": str(primary.get("author") or "酒馆助手脚本包").strip()[:120] or "酒馆助手脚本包",
        "description": plain_desc,
        "scriptKind": "tavern_helper_folder" if len(active_objs) > 1 else "tavern_helper",
        "scriptId": script_id,
        "scriptButtons": merged_buttons,
        "bundleScripts": bundle_meta,
    }
    (target_dir / "manifest.json").write_text(
        json.dumps(manifest, ensure_ascii=False, indent=2),
        encoding="utf-8",
    )

    return {
        "name": name,
        "slug": make_plugin_slug(primary.get("slug") or name, fallback="th-script"),
        "version": version,
        "author": manifest["author"],
        "description": plain_desc,
        "home_page": str(primary.get("homePage") or primary.get("homepage") or "").strip()[:512],
        "manifest": manifest,
        "entry_js": "index.js",
        "entry_css": "",
        "runtime_type": "sillytavern_js",
        "hooks": normalize_plugin_hooks(primary.get("hooks") or primary.get("moyu_hooks") or {}),
        "settings": settings,
        "load_order": 100,
        "is_settings_backup": False,
        "files": written_files,
    }


def is_settings_backup_json(decoded: Any, filename: str = "") -> bool:
    """判断一份 JSON 是否为某个插件导出的设置备份文件（而非独立规则/脚本/插件包）。"""
    if not isinstance(decoded, dict):
        return False
    if is_tavern_helper_script_json(decoded):
        return False
    # 明确包含插件包/正则脚本关键结构字段的，不视为纯设置备份
    plugin_structural_keys = {
        "findRegex",
        "promptInjections",
        "regexRules",
        "slashCommands",
        "moyu_hooks",
        "hooks",
        "js",
        "loading_order",
    }
    if any(k in decoded for k in plugin_structural_keys):
        return False
    if _SETTINGS_BACKUP_NAME_RE.search(filename or ""):
        return True
    # 常见插件配置备份不含 display_name / entry_js，而是直接存放配置项键值
    if "display_name" not in decoded and "prompts" not in decoded:
        return True
    return False


def parse_plugin_json_package(raw_bytes: bytes, filename: str = "plugin.json") -> Dict[str, Any]:
    """解析墨屿声明式插件 JSON、SillyTavern 正则脚本包 JSON 或插件设置备份 JSON。"""
    try:
        decoded = json.loads(raw_bytes.decode("utf-8-sig"))
    except Exception as exc:
        raise ValueError(f"无法解析插件 JSON：{exc}") from exc

    stem = Path(filename or "plugin.json").stem.strip() or "导入插件"

    # 1. SillyTavern 单个正则脚本或正则脚本数组 -> 自动封装为插件
    if isinstance(decoded, list) and any(isinstance(x, dict) and "findRegex" in x for x in decoded):
        hooks = normalize_plugin_hooks({"regexRules": decoded})
        return {
            "name": f"{stem}（正则扩展）"[:160],
            "slug": make_plugin_slug(stem, fallback="regex-pack"),
            "version": "1.0.0",
            "author": "SillyTavern 正则包",
            "description": f"自动兼容导入的 SillyTavern 正则脚本插件，共 {len(hooks['regexRules'])} 条规则。",
            "home_page": "",
            "manifest": {"display_name": f"{stem}（正则扩展）", "type": "st_regex_pack"},
            "entry_js": "",
            "entry_css": "",
            "runtime_type": "declarative",
            "hooks": hooks,
            "settings": {},
            "load_order": 100,
            "is_settings_backup": False,
        }

    if isinstance(decoded, dict) and "findRegex" in decoded:
        name = str(decoded.get("scriptName") or stem).strip()[:160]
        hooks = normalize_plugin_hooks({"regexRules": [decoded]})
        return {
            "name": name,
            "slug": make_plugin_slug(name, fallback="regex-plugin"),
            "version": "1.0.0",
            "author": "SillyTavern 正则脚本",
            "description": "兼容导入的单条 SillyTavern 正则脚本扩展。",
            "home_page": "",
            "manifest": decoded,
            "entry_js": "",
            "entry_css": "",
            "runtime_type": "declarative",
            "hooks": hooks,
            "settings": {},
            "load_order": 100,
            "is_settings_backup": False,
        }

    if not isinstance(decoded, dict):
        raise ValueError("不支持的插件 JSON 结构")

    from .acu_sheets import is_acu_chat_sheets_json

    if is_acu_chat_sheets_json(decoded):
        raise ValueError(
            "检测到这是「奶·数据库（ACU chatSheets）」表格模板 JSON，请进入角色聊天 → 工具箱 → 记忆与数据库工坊 → 填表工作台 一键导入使用。"
        )

    backup_flag = is_settings_backup_json(decoded, filename=filename)
    name = str(decoded.get("display_name") or decoded.get("name") or stem).strip()[:160]
    raw_hooks = decoded.get("hooks") or decoded.get("moyu_hooks") or ({} if backup_flag else decoded)
    hooks = normalize_plugin_hooks(raw_hooks)
    if backup_flag:
        settings = dict(decoded)
        manifest_obj = {
            "display_name": name,
            "type": "settings_backup",
            "_isSettingsBackup": True,
            "sourceFilename": filename,
        }
        desc = f"插件配置备份（共 {len(settings)} 项配置键），可在详情页一键导入至对应已安装插件。"
    else:
        settings = decoded.get("settings") or decoded.get("default_settings") or {}
        if not isinstance(settings, dict):
            settings = {}
        manifest_obj = decoded
        desc = str(decoded.get("description") or "").strip()[:1000]
    try:
        order = int(decoded.get("loading_order") or decoded.get("loadOrder") or 100)
    except (TypeError, ValueError):
        order = 100

    return {
        "name": name,
        "slug": make_plugin_slug(decoded.get("slug") or name, fallback="json-plugin"),
        "version": str(decoded.get("version") or "1.0.0").strip()[:40],
        "author": str(decoded.get("author") or ("配置备份" if backup_flag else "第三方作者")).strip()[:120],
        "description": desc,
        "home_page": str(decoded.get("homePage") or decoded.get("homepage") or "").strip()[:512],
        "manifest": manifest_obj,
        "entry_js": "",
        "entry_css": "",
        "runtime_type": "declarative",
        "hooks": hooks,
        "settings": settings,
        "load_order": max(0, min(9999, order)),
        "is_settings_backup": backup_flag,
    }


# ─────────────────────── 官方内置兼容模板（100% 合法安全） ───────────────────────

_ST_COMPAT_INSPECTOR_JS = """import { eventSource, event_types, saveSettingsDebounced } from '../../../../script.js';
import { extension_settings, getContext } from '../../../extensions.js';

const EXT_KEY = 'st_compat_inspector';

function ensureSettings() {
  extension_settings[EXT_KEY] = Object.assign(
    { enabled: true, customTag: '✨ 墨屿沙盒就绪', syncedCount: 0 },
    extension_settings[EXT_KEY] || {},
  );
  return extension_settings[EXT_KEY];
}

function renderPanel() {
  const ctx = getContext();
  const s = ensureSettings();
  const host = $('#extensions_settings');
  host.empty();
  const html = `
    <div class="moyu-st-card">
      <div class="moyu-st-header">
        <div>
          <div class="moyu-st-title">SillyTavern 兼容桥自检工具</div>
          <div class="moyu-st-sub">验证 SillyTavern.getContext()、jQuery DOM、设置持久化与规则同步</div>
        </div>
        <span class="moyu-st-badge">运行中</span>
      </div>
      <div class="moyu-st-row">
        <span>当前识别模型</span>
        <strong id="st_insp_model">${ctx.oai_settings?.openai_model || '未读取'}</strong>
      </div>
      <div class="moyu-st-row">
        <span>当前角色 / 玩家</span>
        <strong>${ctx.name2 || '未进房'} / ${ctx.name1 || '旅人'}</strong>
      </div>
      <div class="moyu-st-field">
        <label>自定义宏 {{plugin_badge}} 内容</label>
        <input id="st_insp_tag" type="text" value="${String(s.customTag || '').replace(/"/g, '&quot;')}" />
      </div>
      <div class="moyu-st-actions">
        <button id="st_insp_refresh" class="moyu-btn secondary">重新读取模型</button>
        <button id="st_insp_save" class="moyu-btn primary">保存并同步至酒馆</button>
      </div>
    </div>
  `;
  host.append(html);

  $('#st_insp_refresh').on('click', async () => {
    if (window.MoyuPluginBridge?.refreshContext) {
      const fresh = await window.MoyuPluginBridge.refreshContext();
      $('#st_insp_model').text(fresh?.activeModel || '未配置');
      window.toastr?.info('已重新读取当前酒馆模型与会话上下文');
    }
  });

  $('#st_insp_save').on('click', async () => {
    s.customTag = String($('#st_insp_tag').val() || '').trim() || '✨ 墨屿沙盒就绪';
    s.syncedCount = Number(s.syncedCount || 0) + 1;
    saveSettingsDebounced();
    if (window.MoyuPluginBridge?.syncRuntimeHooks) {
      await window.MoyuPluginBridge.syncRuntimeHooks({
        macros: { plugin_badge: s.customTag },
        slashCommands: [
          {
            name: '/plugin-ping',
            description: '测试 SillyTavern 扩展沙盒与酒馆通信',
            template: '（插件连通测试：' + s.customTag + '）',
          },
        ],
      });
    }
    window.toastr?.success('已保存设置并同步宏与斜杠指令');
  });
}

eventSource.on(event_types.APP_READY, renderPanel);
if (document.readyState !== 'loading') {
  renderPanel();
}
"""

_ST_COMPAT_INSPECTOR_CSS = """
.moyu-st-card {
  background: rgba(255, 255, 255, 0.05);
  border: 1px solid rgba(255, 255, 255, 0.14);
  border-radius: 14px;
  padding: 16px;
}
.moyu-st-header {
  display: flex;
  justify-content: space-between;
  align-items: center;
  gap: 10px;
  margin-bottom: 14px;
}
.moyu-st-title { font-size: 16px; font-weight: 700; }
.moyu-st-sub { font-size: 12px; opacity: 0.72; margin-top: 2px; }
.moyu-st-badge {
  background: rgba(16, 185, 129, 0.18);
  color: #34d399;
  border: 1px solid rgba(52, 211, 153, 0.35);
  border-radius: 999px;
  padding: 3px 10px;
  font-size: 12px;
  font-weight: 600;
}
.moyu-st-row {
  display: flex;
  justify-content: space-between;
  padding: 8px 10px;
  margin-bottom: 8px;
  border-radius: 10px;
  background: rgba(0, 0, 0, 0.18);
  font-size: 13px;
}
.moyu-st-field { margin: 12px 0; display: flex; flex-direction: column; gap: 6px; font-size: 13px; }
.moyu-st-field input {
  padding: 8px 10px;
  border-radius: 8px;
  border: 1px solid rgba(255, 255, 255, 0.2);
  background: rgba(0, 0, 0, 0.25);
  color: inherit;
}
.moyu-st-actions { display: flex; gap: 8px; justify-content: flex-end; margin-top: 12px; }
.moyu-btn {
  border: none;
  border-radius: 9px;
  padding: 8px 14px;
  cursor: pointer;
  font-weight: 600;
  font-size: 13px;
}
.moyu-btn.primary { background: #10b981; color: #052e16; }
.moyu-btn.secondary { background: rgba(255, 255, 255, 0.12); color: inherit; }
"""


BUILTIN_PLUGIN_TEMPLATES: Dict[str, Dict[str, Any]] = {
    "thinking-effort-studio": {
        "templateId": "thinking-effort-studio",
        "slug": "thinking-effort-studio",
        "name": "原生思考与流式档位控制",
        "version": "1.0.0",
        "author": "墨屿官方扩展模板",
        "description": "提供原生思考模式（跟随预设 / 档位控制 / 关闭）、Effort Level（minimal / low / medium / high）、流式/非流式切换与快捷自定义槽位，跨端原生生效。",
        "runtimeType": "declarative",
        "tags": ["原生思考", "Effort Level", "流式切换", "槽位管理"],
        "defaultSettings": {
            "activeSlot": "slot_stream_medium",
            "customSlots": [],
        },
        "defaultHooks": normalize_plugin_hooks(
            {
                "requestOverrides": {
                    "respectTavernSettings": False,
                    "thinkingMode": "control",
                    "reasoningEffort": "medium",
                    "stream": True,
                },
                "slashCommands": [
                    {
                        "name": "/effort-high",
                        "description": "提醒本轮采用深度推理思考节奏",
                        "template": "((OOC: 本轮请更深入细致地展开心理与剧情细节描写))",
                    }
                ],
            }
        ),
        "files": {},
    },
    "typography-and-regex-kit": {
        "templateId": "typography-and-regex-kit",
        "slug": "typography-and-regex-kit",
        "name": "剧情排版与正则净化工具箱",
        "version": "1.0.0",
        "author": "墨屿官方扩展模板",
        "description": "兼容 SillyTavern 正则管道：自动收敛多余空行、清理残留 HTML 注释标签，并提供自定义排版宏与快捷斜杠指令。",
        "runtimeType": "declarative",
        "tags": ["SillyTavern 正则", "正文净化", "宏与指令"],
        "defaultSettings": {},
        "defaultHooks": normalize_plugin_hooks(
            {
                "regexRules": [
                    {
                        "id": "rx_trim_blank_lines",
                        "scriptName": "收敛多余连续空行",
                        "findRegex": "/\\n{3,}/g",
                        "replaceString": "\n\n",
                        "placement": [2],
                        "disabled": False,
                    },
                    {
                        "id": "rx_strip_html_comments",
                        "scriptName": "隐藏模型输出 HTML 注释",
                        "findRegex": "/<!--[\\s\\S]*?-->/g",
                        "replaceString": "",
                        "placement": [2],
                        "disabled": False,
                    },
                ],
                "macros": {
                    "story_pacing": "细腻克制、注重环境氛围与情绪留白",
                },
                "slashCommands": [
                    {
                        "name": "/pacing-slow",
                        "description": "插入慢节奏细腻描写导演提示",
                        "template": "((OOC: 请放慢当前场景节奏，着重刻画微表情与环境声光细节))",
                    }
                ],
            }
        ),
        "files": {},
    },
    "st-compat-inspector": {
        "templateId": "st-compat-inspector",
        "slug": "st-compat-inspector",
        "name": "SillyTavern 兼容桥自检工具",
        "version": "1.0.0",
        "author": "墨屿官方扩展模板",
        "description": "标准 SillyTavern manifest.json + index.js + style.css 扩展包示例，在隔离沙盒中演示 SillyTavern.getContext()、jQuery DOM、模型读取与双向钩子同步。",
        "runtimeType": "hybrid",
        "tags": ["SillyTavern JS 沙盒", "开发者示例", "双向桥接"],
        "defaultSettings": {"st_compat_inspector": {"customTag": "✨ 墨屿沙盒就绪"}},
        "defaultHooks": normalize_plugin_hooks(
            {
                "macros": {"plugin_badge": "✨ 墨屿沙盒就绪"},
                "slashCommands": [
                    {
                        "name": "/plugin-ping",
                        "description": "测试 SillyTavern 扩展沙盒与酒馆通信",
                        "template": "（插件连通测试：✨ 墨屿沙盒就绪）",
                    }
                ],
            }
        ),
        "files": {
            "manifest.json": json.dumps(
                {
                    "display_name": "SillyTavern 兼容桥自检工具",
                    "loading_order": 100,
                    "js": "index.js",
                    "css": "style.css",
                    "author": "墨屿官方扩展模板",
                    "version": "1.0.0",
                    "description": "演示 SillyTavern ES Module 导入与沙盒面板双向同步",
                },
                ensure_ascii=False,
                indent=2,
            ),
            "index.js": _ST_COMPAT_INSPECTOR_JS,
            "style.css": _ST_COMPAT_INSPECTOR_CSS,
        },
    },
}


def append_plugin_log_entry(
    existing_logs_json: str,
    *,
    level: str = "info",
    stage: str = "runtime",
    message: str,
) -> str:
    try:
        logs = json.loads(existing_logs_json or "[]")
        if not isinstance(logs, list):
            logs = []
    except Exception:
        logs = []
    logs.append(
        {
            "ts": datetime.now(timezone.utc).isoformat(),
            "level": level if level in ("info", "warn", "error") else "info",
            "stage": str(stage or "runtime")[:32],
            "message": str(message or "")[:400],
        }
    )
    if len(logs) > _MAX_PLUGIN_LOGS:
        logs = logs[-_MAX_PLUGIN_LOGS:]
    return json.dumps(logs, ensure_ascii=False)


def _extract_plugin_banned_words(settings_obj: Any) -> List[str]:
    """从第三方去八股/禁词类插件（如 Ny八股去除器）的 extension_settings 中提取已启用的避雷词。"""
    if not isinstance(settings_obj, dict):
        return []
    words: List[str] = []
    seen: set[str] = set()

    def _add_word(raw: Any) -> None:
        if len(words) >= 36:
            return
        if isinstance(raw, str):
            for seg in re.split(r"[,，、\n;；]+", raw):
                w = seg.strip()[:36]
                if len(w) >= 2 and w not in seen:
                    seen.add(w)
                    words.append(w)
                    if len(words) >= 36:
                        return
        elif isinstance(raw, dict):
            if raw.get("enabled") is False or raw.get("disabled") is True:
                return
            candidate = raw.get("word") or raw.get("text") or raw.get("phrase") or raw.get("pattern")
            if isinstance(candidate, str):
                _add_word(candidate)

    def _walk(node: Any, depth: int = 0) -> None:
        if depth > 4 or len(words) >= 36 or not isinstance(node, dict):
            return
        if node.get("enabled") is False or node.get("masterSwitch") is False:
            return
        for key, val in node.items():
            if key == "__localStorage":
                continue
            low = str(key).lower()
            if low in (
                "baguwords",
                "bagu_words",
                "bannedwords",
                "banned_words",
                "banwords",
                "ban_list",
                "banlist",
                "clichewords",
                "forbiddenwords",
                "customwords",
                "custom_words",
                "words",
            ):
                if isinstance(val, list):
                    for item in val:
                        _add_word(item)
                elif isinstance(val, str):
                    _add_word(val)
            elif low in ("categories", "groups", "rules", "presets") and isinstance(val, list):
                for item in val:
                    if isinstance(item, dict) and item.get("enabled") is not False:
                        _walk(item, depth + 1)
            elif low in ("regexrules", "regex_rules") and isinstance(val, list):
                for item in val:
                    if not isinstance(item, dict) or item.get("enabled") is False or item.get("disabled") is True:
                        continue
                    label = str(item.get("name") or item.get("label") or "").strip()
                    # 排除带分类说明括号或斜杠的 UI 标题（如「男性器官代称（肉刃/龙根）」），仅提取纯短词标签
                    if 2 <= len(label) <= 24 and not re.search(r"[\[\]\\^$*+?(){}|/（）]", label):
                        _add_word(label)
            elif isinstance(val, dict):
                _walk(val, depth + 1)

    _walk(settings_obj)
    return words


def _read_plugin_entry_js_text(plugin: UserPlugin) -> str:
    rel_dir = (getattr(plugin, "storage_dir", "") or "").strip().replace("\\", "/").lstrip("/")
    entry_js = (getattr(plugin, "entry_js", "") or "").strip().replace("\\", "/").lstrip("/")
    if not rel_dir or not entry_js or ".." in Path(rel_dir).parts or ".." in Path(entry_js).parts:
        return ""
    try:
        root = (Path(get_settings().upload_dir).resolve().parent / "plugins").resolve()
        target = (root / rel_dir / entry_js).resolve()
        if not target.is_relative_to(root) or not target.is_file():
            return ""
        if target.stat().st_size > 2 * 1024 * 1024:
            return ""
        return target.read_text(encoding="utf-8", errors="ignore")
    except Exception:
        return ""


def _resolve_plugin_ny_bagu_configs(
    plugin: UserPlugin,
    settings_obj: Dict[str, Any],
    hooks: Dict[str, Any],
) -> List[Dict[str, Any]]:
    """解析单个启用插件的 Ny八股配置（优先用户已保存 settings_json，尚未保存时自动从 index.js 或桥接正则兜底）。"""
    cfgs = extract_ny_bagu_configs(
        settings_obj,
        plugin_id=plugin.id,
        plugin_name=plugin.name,
    )
    if cfgs:
        return cfgs
    # 若用户仅停用了插件内的主开关（存在 Ny-bagu-remover 槽位但尚未含 regexRules），尊重其 enabled=False
    for key, val in (settings_obj or {}).items():
        if key != "__localStorage" and isinstance(val, dict):
            if val.get("enabled") is False or val.get("masterSwitch") is False:
                if "ny" in str(key).lower() or "bagu" in str(key).lower():
                    return []
    js_text = _read_plugin_entry_js_text(plugin)
    if js_text:
        fallback_js = extract_default_ny_bagu_config_from_js(
            js_text,
            plugin_id=plugin.id,
            plugin_name=plugin.name,
        )
        if fallback_js is not None:
            return [fallback_js]
    fallback_br = synthesize_ny_bagu_config_from_bridged_regex(
        hooks.get("regexRules") or (),
        plugin_id=plugin.id,
        plugin_name=plugin.name,
    )
    if fallback_br is not None:
        return [fallback_br]
    return []


def has_active_request_overrides(raw_ov: Any) -> bool:
    """判断一份 requestOverrides 字典中是否包含任意明确生效的请求覆盖项。"""
    if not isinstance(raw_ov, dict):
        return False
    tm = str(raw_ov.get("thinkingMode") or raw_ov.get("thinking_mode") or "follow").strip().lower()
    re_val = str(raw_ov.get("reasoningEffort") or raw_ov.get("reasoning_effort") or "").strip().lower()
    stream_val = raw_ov.get("stream")
    sid = str(raw_ov.get("sessionIdMode") or raw_ov.get("session_id_mode") or "off").strip().lower()
    prefill = str(raw_ov.get("assistantPrefill") or raw_ov.get("assistant_prefill") or "").strip()
    anti = bool(
        raw_ov.get("antiTruncation")
        if raw_ov.get("antiTruncation") is not None
        else raw_ov.get("anti_truncation", False)
    )
    extra = raw_ov.get("extraBody") or raw_ov.get("extra_body")
    has_extra = isinstance(extra, dict) and any(v is not None for v in extra.values())
    return (
        tm in ("control", "disable")
        or bool(re_val)
        or isinstance(stream_val, bool)
        or sid in ("fixed", "random")
        or bool(prefill)
        or anti
        or has_extra
        or any(
            raw_ov.get(k) is not None
            for k in (
                "temperature",
                "top_p",
                "max_tokens",
                "frequency_penalty",
                "presence_penalty",
                "top_k",
                "min_p",
            )
        )
    )


_DYNAMIC_RUNTIME_INJECTION_PREFIXES = ("st_prompt_", "th_inj_", "st_ready_")


def is_dynamic_runtime_plugin_injection(inj: Any) -> bool:
    """判断提示词注入条目是否属于沙盒插件运行时动态写入（如 NDE 导演规划 setExtensionPrompt / TavernHelper injectPrompts）。"""
    if not isinstance(inj, dict):
        return False
    inj_id = str(inj.get("id") or "").strip()
    return any(inj_id.startswith(prefix) for prefix in _DYNAMIC_RUNTIME_INJECTION_PREFIXES)


def capture_dynamic_plugin_injections_snapshot(
    db: Session,
    user_id: str,
) -> Dict[str, List[Dict[str, Any]]]:
    """冻结当前用户各启用插件的运行时动态提示词注入基线（供同一楼层连续重生成时隔离后续被放弃分支的异步插件回写）。"""
    plugins = db.scalars(
        select(UserPlugin)
        .where(UserPlugin.user_id == user_id, UserPlugin.is_enabled.is_(True))
        .order_by(UserPlugin.load_order.asc(), UserPlugin.created_at.asc())
    ).all()
    snapshot: Dict[str, List[Dict[str, Any]]] = {}
    for plugin in plugins:
        try:
            manifest_obj = json.loads(plugin.manifest_json or "{}")
            if isinstance(manifest_obj, dict) and (
                manifest_obj.get("_isSettingsBackup") is True
                or manifest_obj.get("type") == "settings_backup"
            ):
                continue
        except Exception:
            pass
        try:
            hooks = normalize_plugin_hooks(json.loads(plugin.hooks_json or "{}"))
        except Exception:
            continue
        dyn_items: List[Dict[str, Any]] = []
        for inj in hooks["promptInjections"]:
            if not is_dynamic_runtime_plugin_injection(inj):
                continue
            item_copy = dict(inj)
            if isinstance(item_copy.get("content"), str) and len(item_copy["content"]) > 16000:
                item_copy["content"] = item_copy["content"][:16000]
            dyn_items.append(item_copy)
            if len(dyn_items) >= 32:
                break
        # 即使当前为空也记录 []：若本轮 Branch 0 结束后插件才首次写入动态思考规划，重生成本轮时可准确回退为空
        snapshot[plugin.id] = dyn_items
    return snapshot


def apply_user_plugins_to_turn(
    db: Session,
    user_id: str,
    messages: List[Dict[str, str]],
    sampling: Optional[Dict[str, Any]],
    *,
    char_name: str,
    user_name: str,
    chat_id: str = "",
    record_logs: bool = True,
    is_regenerate: bool = False,
    regen_branch_index: int = 0,
    dynamic_plugin_injections_override: Optional[Dict[str, List[Dict[str, Any]]]] = None,
) -> Tuple[List[Dict[str, str]], Dict[str, Any], List[Dict[str, Any]]]:
    """将当前用户已启用的全部插件钩子按 load_order 顺序应用到本轮对话请求中。

    返回 (updated_messages, updated_sampling, applied_summary_list)。
    """
    plugins = db.scalars(
        select(UserPlugin)
        .where(UserPlugin.user_id == user_id, UserPlugin.is_enabled.is_(True))
        .order_by(UserPlugin.load_order.asc(), UserPlugin.created_at.asc())
    ).all()
    if not plugins:
        out_samp = dict(sampling or {})
        out_msgs = [dict(m) for m in messages]
        if is_regenerate:
            out_samp["_is_regenerate"] = True
            out_samp["_regen_branch_index"] = int(regen_branch_index)
            if isinstance(out_samp.get("extra_body"), dict) and "seed" in out_samp["extra_body"]:
                eb = dict(out_samp["extra_body"])
                eb.pop("seed", None)
                out_samp["extra_body"] = eb
            regen_guard = (
                "【重生成正文锚点】当前正在重新构思并撰写本轮剧情的新一版回复。"
                "请直接以角色视角用自然流畅的中文叙事与对白回应最后一条用户发言，只输出故事正文与协议允许的结尾格式，"
                "不要复述任何系统提示、世界观设定原文或转义控制符。"
            )
            if not any("【重生成正文锚点】" in str(m.get("content") or "") for m in out_msgs):
                insert_before_last_user(out_msgs, [{"role": "system", "content": regen_guard}])
        return out_msgs, out_samp, []

    out_messages = [dict(m) for m in messages]
    out_sampling = dict(sampling or {})
    merged_regex: List[Dict[str, Any]] = list(out_sampling.get("regex_scripts") or [])
    merged_ny_bagu: List[Dict[str, Any]] = list(out_sampling.get("ny_bagu_configs") or [])
    merged_macros: Dict[str, str] = {}
    applied_summary: List[Dict[str, Any]] = []

    for plugin in plugins:
        try:
            manifest_obj = json.loads(plugin.manifest_json or "{}")
            if isinstance(manifest_obj, dict) and (
                manifest_obj.get("_isSettingsBackup") is True
                or manifest_obj.get("type") == "settings_backup"
            ):
                # 纯设置备份条目本身不参与每轮提示词/采样改写，避免意外污染上下文或参数
                continue
        except Exception:
            pass
        try:
            hooks = normalize_plugin_hooks(json.loads(plugin.hooks_json or "{}"))
        except Exception:
            continue

        changes: List[str] = []

        # 1. Macros
        if hooks["macros"]:
            merged_macros.update(hooks["macros"])
            changes.append(f"宏 {len(hooks['macros'])} 项")

        # 2. Prompt injections（带严格内容去重；连续重生成时将运行时动态注入冻结至本轮前基线，防止上一次被放弃分支的异步导演思考串台）
        inj_count = 0
        existing_texts = [str(m.get("content") or "") for m in out_messages]
        raw_injections = hooks["promptInjections"]
        if (
            dynamic_plugin_injections_override is not None
            and plugin.id in dynamic_plugin_injections_override
        ):
            static_injs = [
                inj for inj in raw_injections if not is_dynamic_runtime_plugin_injection(inj)
            ]
            frozen_dyn_injs = normalize_plugin_hooks(
                {"promptInjections": dynamic_plugin_injections_override.get(plugin.id) or []}
            )["promptInjections"]
            effective_injections = [*static_injs, *frozen_dyn_injs]
        else:
            effective_injections = raw_injections
        for inj in effective_injections:
            if not inj.get("enabled", True):
                continue
            text = expand_macros(inj["content"], char_name, user_name)
            for mk, mv in merged_macros.items():
                text = text.replace(f"{{{{{mk}}}}}", mv)
            text = text.strip()
            if not text:
                continue
            if any(text in ex for ex in existing_texts):
                continue
            role = inj["role"]
            pos = inj["position"]
            if pos == "system_prefix":
                if out_messages and out_messages[0].get("role") == "system":
                    out_messages[0]["content"] = f"{text}\n\n{out_messages[0].get('content', '')}".strip()
                else:
                    out_messages.insert(0, {"role": role, "content": text})
            elif pos == "system_suffix":
                if out_messages and out_messages[0].get("role") == "system":
                    out_messages[0]["content"] = f"{out_messages[0].get('content', '')}\n\n{text}".strip()
                else:
                    out_messages.insert(0, {"role": role, "content": text})
            elif pos == "before_last_user":
                insert_idx = len(out_messages)
                for idx in range(len(out_messages) - 1, -1, -1):
                    if out_messages[idx].get("role") == "user":
                        insert_idx = idx
                        break
                out_messages.insert(insert_idx, {"role": role, "content": text})
            elif pos == "after_last_user":
                if is_background_state_prompt_block(text) or (
                    role == "assistant" and is_suspicious_system_prefill(text)
                ):
                    # 后台状态参考块与可疑系统块绝不压在最后一条 user 后面或冒充 assistant prefill
                    insert_before_last_user(out_messages, [{"role": "system", "content": text}])
                elif role == "assistant":
                    out_messages.append({"role": role, "content": text})
                else:
                    insert_before_trailing_prefill(out_messages, {"role": role, "content": text})
            elif pos == "depth":
                depth = max(0, int(inj.get("depth") or 0))
                if depth == 0 and (
                    is_background_state_prompt_block(text)
                    or (role == "assistant" and is_suspicious_system_prefill(text))
                ):
                    insert_before_last_user(out_messages, [{"role": "system", "content": text}])
                elif depth == 0 and role != "assistant":
                    insert_before_trailing_prefill(out_messages, {"role": role, "content": text})
                else:
                    insert_idx = max(0, len(out_messages) - depth)
                    out_messages.insert(insert_idx, {"role": role, "content": text})
            existing_texts.append(text)
            inj_count += 1
        if inj_count:
            changes.append(f"提示词注入 {inj_count} 条")

        try:
            plugin_settings_obj = json.loads(plugin.settings_json or "{}")
            if not isinstance(plugin_settings_obj, dict):
                plugin_settings_obj = {}
        except Exception:
            plugin_settings_obj = {}
        ny_bagu_cfgs = _resolve_plugin_ny_bagu_configs(plugin, plugin_settings_obj, hooks)

        # 3. Regex rules (applied to prompt history AND forwarded to generation_hub for streaming/final display)
        # 若该插件已识别出完整 Ny八股去除器原生设置，跳过其重复桥接的 st_ext_rx_* 副本，改由原生引擎完整执行（含保护区、对话隔离、句式优化与洗牌袋随机替换）
        active_rx = [
            r
            for r in hooks["regexRules"]
            if not r.get("disabled")
            and not (ny_bagu_cfgs and str(r.get("id") or "").startswith("st_ext_rx_"))
        ]
        if active_rx:
            merged_regex.extend(active_rx)
            total_m = len(out_messages)
            for idx, item in enumerate(out_messages):
                role = item.get("role")
                place = 2 if role == "assistant" else (1 if role == "user" else 3)
                depth = total_m - 1 - idx
                transformed = apply_regex_scripts(
                    str(item.get("content") or ""),
                    active_rx,
                    placement=place,
                    for_prompt=True,
                    depth=depth,
                    char_name=char_name,
                    user_name=user_name,
                    seed_key=f"{chat_id or char_name}:msg_{idx}",
                )
                if transformed:
                    item["content"] = transformed
            changes.append(f"正则 {len(active_rx)} 条")

        # 3B. 原生 Ny八股去除器后处理引擎（同时支持 silent 自动改写与 review 标注预览，尊重保护区、句式去味与洗牌袋随机选词）
        enabled_ny_cfgs = [c for c in ny_bagu_cfgs if c.get("enabled")]
        if enabled_ny_cfgs:
            merged_ny_bagu.extend(enabled_ny_cfgs)
            auto_ny_cfgs = [c for c in enabled_ny_cfgs if c.get("autoRewrite")]
            total_ny_rules = sum(len(c.get("regexRules") or ()) for c in enabled_ny_cfgs)
            if auto_ny_cfgs:
                for idx, item in enumerate(out_messages):
                    if item.get("role") != "assistant":
                        continue
                    content_str = str(item.get("content") or "")
                    if not content_str:
                        continue
                    for cfg in auto_ny_cfgs:
                        content_str = apply_ny_bagu_cleaner(
                            content_str,
                            cfg,
                            streaming=False,
                            seed_key=f"{chat_id or char_name}:hist_{idx}",
                        )
                    item["content"] = content_str
            changes.append(f"去八股净化 {total_ny_rules} 条")

        # 4. Request / thinking / stream / prefill / session-id / anti-truncation overrides
        ov = hooks["requestOverrides"]
        ov_applied: List[str] = []
        if not ov.get("respectTavernSettings", False):
            if ov.get("thinkingMode") in ("control", "disable"):
                out_sampling["thinking_mode"] = ov["thinkingMode"]
                ov_applied.append(f"思考={ov['thinkingMode']}")
            if ov.get("reasoningEffort"):
                out_sampling["reasoning_effort"] = ov["reasoningEffort"]
                ov_applied.append(f"effort={ov['reasoningEffort']}")
            if ov.get("stream") is not None:
                out_sampling["stream"] = ov["stream"]
                ov_applied.append("流式" if ov["stream"] else "非流式")
            if ov.get("sessionIdMode") in ("fixed", "random"):
                mode = ov["sessionIdMode"]
                out_sampling["session_id_mode"] = mode
                if mode == "fixed" and not is_regenerate:
                    seed_src = f"{user_id}:{chat_id or char_name}"
                    out_sampling["session_id"] = "moyu_" + hashlib.sha256(seed_src.encode("utf-8")).hexdigest()[:24]
                else:
                    # 连续重生成或 random 模式下强制派生本次独立 session_id，避免中转/反代按固定 X-Session-Id 粘性复用上一分支思考缓存
                    salt = f"{user_id}:{chat_id or char_name}:b{regen_branch_index}:{uuid.uuid4().hex}:{plugin.id}"
                    prefix = "moyu_rg_" if is_regenerate else "moyu_rnd_"
                    out_sampling["session_id"] = prefix + hashlib.sha256(salt.encode("utf-8")).hexdigest()[:24]
                ov_applied.append(f"session={mode}{'(regen-fresh)' if (mode == 'fixed' and is_regenerate) else ''}")
            if str(ov.get("assistantPrefill") or "").strip():
                prefill_text = expand_macros(str(ov["assistantPrefill"]), char_name, user_name)
                for mk, mv in merged_macros.items():
                    prefill_text = prefill_text.replace(f"{{{{{mk}}}}}", mv)
                if not is_suspicious_system_prefill(prefill_text):
                    out_sampling["assistant_prefill"] = prefill_text
                    ov_applied.append("尾部预填充")
            if ov.get("antiTruncation"):
                out_sampling["anti_truncation"] = True
                ov_applied.append("自动抗截断")
            if isinstance(ov.get("extraBody"), dict) and ov["extraBody"]:
                merged_extra = dict(out_sampling.get("extra_body") or {})
                merged_extra.update(ov["extraBody"])
                out_sampling["extra_body"] = merged_extra
                ov_applied.append(f"扩展参数({','.join(ov['extraBody'].keys())})")
            for key in ("temperature", "top_p", "max_tokens", "frequency_penalty", "presence_penalty", "top_k", "min_p"):
                if ov.get(key) is not None:
                    out_sampling[key] = ov[key]
                    if key == "temperature":
                        out_sampling["_plugin_temperature_override"] = True
                    ov_applied.append(f"{key}={ov[key]}")
        if ov_applied:
            changes.append("参数(" + ", ".join(ov_applied) + ")")

        # 5. 去八股/禁用词类插件设置自动联动（插入在尾部 assistant prefill 之前，绝不覆盖预设预填充！）
        plugin_banned = _extract_plugin_banned_words(plugin_settings_obj)
        if plugin_banned:
            ban_line = "、".join(f"「{w}」" for w in plugin_banned[:24])
            ban_block = (
                f"【插件文风净化（{plugin.name}）】\n"
                f"本轮请严格避免使用以下八股套话或高频模板词，改用具体感官与动作细节替代：{ban_line}"
            )
            if not any(ban_line in str(m.get("content") or "") for m in out_messages):
                insert_before_trailing_prefill(out_messages, {"role": "system", "content": ban_block})
                changes.append(f"去八股词 {len(plugin_banned)} 项")

        if changes:
            applied_summary.append(
                {
                    "pluginId": plugin.id,
                    "name": plugin.name,
                    "summary": " / ".join(changes),
                }
            )
            if record_logs:
                plugin.logs_json = append_plugin_log_entry(
                    plugin.logs_json,
                    level="info",
                    stage="prompt",
                    message=f"已对「{char_name}」生效：{'；'.join(changes)}",
                )

    # Expand custom plugin macros across all messages
    if merged_macros:
        for item in out_messages:
            text = str(item.get("content") or "")
            if "{{" in text:
                for mk, mv in merged_macros.items():
                    text = text.replace(f"{{{{{mk}}}}}", mv)
                item["content"] = text

    if merged_regex:
        out_sampling["regex_scripts"] = merged_regex
    if merged_ny_bagu:
        out_sampling["ny_bagu_configs"] = merged_ny_bagu
    if is_regenerate:
        out_sampling["_is_regenerate"] = True
        out_sampling["_regen_branch_index"] = int(regen_branch_index)
        # 重生成时移除固定 seed，避免确定性采样反复复读上一次思考链
        if isinstance(out_sampling.get("extra_body"), dict) and "seed" in out_sampling["extra_body"]:
            eb = dict(out_sampling["extra_body"])
            eb.pop("seed", None)
            out_sampling["extra_body"] = eb
        # 注入轻量化重生成正文锚点（插入在最后一条 user 之前，确保最后一条消息仍是用户真实发言；采用纯正向演绎措辞避免反向激活后台标签）
        regen_guard = (
            "【重生成正文锚点】当前正在重新构思并撰写本轮剧情的新一版回复。"
            "请紧扣最新一条玩家输入，以角色「" + str(char_name or "角色") + "」的视角直接用自然流畅的中文叙事与对白推进故事正文，"
            "勿输出任何系统说明、幕后设定原文或未转义控制字符。"
        )
        if not any("【重生成正文锚点】" in str(m.get("content") or "") for m in out_messages):
            insert_before_last_user(out_messages, [{"role": "system", "content": regen_guard}])

    return out_messages, out_sampling, applied_summary


def collect_user_plugin_postprocessors(
    db: Session,
    user_id: str,
) -> Tuple[List[Dict[str, Any]], List[Dict[str, Any]]]:
    """收集当前用户全部启用插件的展示阶段正则与原生 Ny八股去除器配置（供本地订阅 commit-local 复用）。"""
    plugins = db.scalars(
        select(UserPlugin)
        .where(UserPlugin.user_id == user_id, UserPlugin.is_enabled.is_(True))
        .order_by(UserPlugin.load_order.asc(), UserPlugin.created_at.asc())
    ).all()
    regex_rules: List[Dict[str, Any]] = []
    ny_bagu_cfgs: List[Dict[str, Any]] = []
    for plugin in plugins:
        try:
            manifest_obj = json.loads(plugin.manifest_json or "{}")
            if isinstance(manifest_obj, dict) and (
                manifest_obj.get("_isSettingsBackup") is True
                or manifest_obj.get("type") == "settings_backup"
            ):
                continue
        except Exception:
            pass
        try:
            settings_obj = json.loads(plugin.settings_json or "{}")
            if not isinstance(settings_obj, dict):
                settings_obj = {}
        except Exception:
            settings_obj = {}
        try:
            hooks = normalize_plugin_hooks(json.loads(plugin.hooks_json or "{}"))
        except Exception:
            continue
        cfgs = _resolve_plugin_ny_bagu_configs(plugin, settings_obj, hooks)
        for cfg in cfgs:
            if cfg.get("enabled"):
                ny_bagu_cfgs.append(cfg)
        for r in hooks["regexRules"]:
            if r.get("disabled"):
                continue
            if cfgs and str(r.get("id") or "").startswith("st_ext_rx_"):
                continue
            regex_rules.append(r)
    return regex_rules, ny_bagu_cfgs


def collect_user_plugin_slash_commands(db: Session, user_id: str) -> List[Dict[str, Any]]:
    plugins = db.scalars(
        select(UserPlugin)
        .where(UserPlugin.user_id == user_id, UserPlugin.is_enabled.is_(True))
        .order_by(UserPlugin.load_order.asc(), UserPlugin.created_at.asc())
    ).all()
    commands: List[Dict[str, Any]] = []
    seen: set[str] = set()
    for p in plugins:
        try:
            hooks = normalize_plugin_hooks(json.loads(p.hooks_json or "{}"))
        except Exception:
            continue
        for cmd in hooks["slashCommands"]:
            key = cmd["name"].lower()
            if key in seen:
                continue
            seen.add(key)
            commands.append(
                {
                    "pluginId": p.id,
                    "pluginName": p.name,
                    "name": cmd["name"],
                    "description": cmd["description"],
                    "template": cmd["template"],
                }
            )
    return commands


def compute_plugin_dir_hash(plugin_dir: Path, *, full: bool = False) -> str:
    if not plugin_dir.is_dir():
        return ""
    h = hashlib.sha256()
    for path in sorted(plugin_dir.rglob("*")):
        if path.is_file():
            rel = path.relative_to(plugin_dir).as_posix()
            h.update(rel.encode("utf-8"))
            h.update(b"\x00")
            h.update(path.read_bytes())
    digest = h.hexdigest()
    return digest if full else digest[:16]


def compute_declarative_plugin_hash(
    *,
    runtime_type: str,
    hooks: Dict[str, Any],
    manifest: Dict[str, Any],
) -> str:
    """为纯 JSON 声明式规则/正则插件计算确定性 64 位 SHA-256 指纹用于全站去重。"""
    canonical = {
        "runtime_type": runtime_type,
        "hooks": normalize_plugin_hooks(hooks),
        "type": str(manifest.get("type") or ""),
        "name": str(manifest.get("display_name") or manifest.get("name") or ""),
    }
    raw = json.dumps(canonical, ensure_ascii=False, sort_keys=True, separators=(",", ":")).encode("utf-8")
    return hashlib.sha256(raw).hexdigest()


_SENSITIVE_SETTING_KEY_RE = re.compile(
    r"(?:api[_-]?key|secret|token|password|passwd|cookie|auth|credential|__localstorage)",
    re.IGNORECASE,
)


def sanitize_shared_default_settings(settings_obj: Any) -> Dict[str, Any]:
    """清理共享插件库中存储的默认配置，剔除个人 localStorage 镜像与任何疑似密钥/令牌字段。"""
    if not isinstance(settings_obj, dict):
        return {}
    out: Dict[str, Any] = {}
    for k, v in settings_obj.items():
        ks = str(k or "")
        if not ks or _SENSITIVE_SETTING_KEY_RE.search(ks):
            continue
        if isinstance(v, dict):
            out[ks] = sanitize_shared_default_settings(v)
        elif isinstance(v, (bool, int, float, str, list)):
            out[ks] = v
    return out


def derive_plugin_tags(
    *,
    runtime_type: str,
    manifest: Dict[str, Any],
    hooks: Dict[str, Any],
    entry_js: str = "",
) -> List[str]:
    tags: List[str] = []
    if manifest.get("scriptKind") == "tavern_helper":
        tags.append("酒馆助手脚本")
    elif entry_js:
        tags.append("ST JS 沙盒")
    else:
        tags.append("规则插件")
    if hooks.get("regexRules"):
        tags.append(f"正则 {len(hooks['regexRules'])} 条")
    if hooks.get("promptInjections"):
        tags.append(f"提示词注入 {len(hooks['promptInjections'])} 条")
    if hooks.get("slashCommands"):
        tags.append(f"斜杠指令 {len(hooks['slashCommands'])} 条")
    if manifest.get("scriptButtons"):
        tags.append("快捷按钮")
    if runtime_type == "hybrid" and "ST 混合引擎" not in tags:
        tags.append("ST 混合引擎")
    return tags[:5]
