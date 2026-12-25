"""墨屿酒馆第三方插件管理与 SillyTavern 兼容沙盒路由。

安全隔离边界：
- 插件静态包存于独立私有目录（uploads 同级目录 plugins/），不暴露在公共 /uploads/ 路径；
- 所有第三方 JS 仅在客户端隔离沙盒（WebView2 / Android WebView / 同源 iframe）内执行，服务端绝不执行第三方代码；
- 沙盒仅获发单一插件作用域令牌（typ=plugin_sandbox, pid=plugin_id），通过路径隔离 HttpOnly Cookie 下发，
  无法访问钱包、模型 API Key、账号密码、管理员或其它插件接口；
- 远程安装严格校验 HTTPS 公网域名与解析 IP，防止 SSRF 与 Zip-Slip。
"""

from __future__ import annotations

from datetime import datetime, timezone
import html
import json
import mimetypes
from pathlib import Path
import re
import shutil
from typing import Any, Dict, List, Optional
from urllib.parse import quote, urljoin

from fastapi import APIRouter, Cookie, Depends, File, Header, HTTPException, Query, Request, UploadFile
from fastapi.responses import HTMLResponse, Response
import httpx
from pydantic import BaseModel, Field
from sqlalchemy import or_, select
from sqlalchemy.orm import Session

from ..core.config import get_settings
from ..core.database import get_db
from ..core.security import (
    create_plugin_sandbox_token,
    decode_plugin_sandbox_token,
    get_current_user,
)
from ..engine.plugin_engine import (
    BUILTIN_PLUGIN_TEMPLATES,
    append_plugin_log_entry,
    collect_user_plugin_slash_commands,
    compute_plugin_dir_hash,
    extract_safe_plugin_zip,
    extract_single_js_plugin,
    extract_tavern_helper_script_plugin,
    is_tavern_helper_script_json,
    make_plugin_slug,
    normalize_plugin_hooks,
    parse_plugin_json_package,
    resolve_remote_install_candidates,
    validate_public_https_url,
)
from ..engine.preset_engine import normalize_prompts, normalize_sampling, normalize_sandbox_st_prompts
from ..models.entities import (
    Character,
    ChatMessageEntity,
    ChatSession,
    OfficialModel,
    PromptPreset,
    User,
    UserPlugin,
    UserWorldbookDownload,
    WorldbookPackage,
)
from ..services.llm_client import resolve_llm_credentials

router = APIRouter(prefix="/api/plugins", tags=["plugins"])

_SANDBOX_COOKIE_NAME = "moyu_plg_stoken"
_MAX_REMOTE_DOWNLOAD_BYTES = 25 * 1024 * 1024
_ABS_ST_IMPORT_RE = re.compile(
    r"""((?:from|import)\s*\(?\s*['"])/(script\.js|scripts/[^'"]+)(['"])""",
)
_ES_MODULE_SYNTAX_RE = re.compile(
    r"""(?:^|[\r\n;])\s*(?:import\s+(?:[\w*{}\s,]+\s+from\s+)?['"][^'"]+['"]|export\s+(?:default\b|const\b|let\b|var\b|function\b|async\s+function\b|class\b|\{|\*))""",
)
_PARENT_HOST_PROP_RE = re.compile(
    r"""(?<![.\w$])(?:window\.(?:parent|top)|globalThis\.(?:parent|top)|self\.(?:parent|top))(?=\s*[.\[])""",
)
_BARE_PARENT_ST_RE = re.compile(
    r"""(?<![.\w$])parent\.(document|SillyTavern|TavernHelper|\$|jQuery|toastr|fetch|localStorage|sessionStorage|addEventListener|removeEventListener|dispatchEvent|getComputedStyle|MutationObserver|location|innerWidth|innerHeight)""",
)


class InstallPluginUrlRequest(BaseModel):
    url: str = Field(min_length=8, max_length=1024)


class ImportPluginSettingsRequest(BaseModel):
    rawJson: Optional[str] = None
    settings: Optional[Dict[str, Any]] = None
    merge: bool = True


class SandboxPresetUpdateRequest(BaseModel):
    name: Optional[str] = None
    sampling: Optional[Dict[str, Any]] = None
    prompts: Optional[List[Dict[str, Any]]] = None


class InstallPluginTemplateRequest(BaseModel):
    templateId: str = Field(min_length=1, max_length=80)


class UpdatePluginRequest(BaseModel):
    isEnabled: Optional[bool] = None
    loadOrder: Optional[int] = Field(default=None, ge=0, le=9999)
    name: Optional[str] = Field(default=None, min_length=1, max_length=160)
    settings: Optional[Dict[str, Any]] = None
    hooks: Optional[Dict[str, Any]] = None
    clearLogs: bool = False


class SandboxStateSyncRequest(BaseModel):
    settings: Optional[Dict[str, Any]] = None
    hooks: Optional[Dict[str, Any]] = None
    mergeHooks: bool = True
    logMessage: Optional[str] = None
    logLevel: str = "info"
    logStage: str = "sandbox"


def _plugins_root_dir() -> Path:
    """私有插件存储根目录（位于 upload_dir 同级 plugins/，绝不挂载到公共 /uploads）。"""
    upload_dir = Path(get_settings().upload_dir).resolve()
    root = upload_dir.parent / "plugins"
    root.mkdir(parents=True, exist_ok=True)
    return root


def _plugin_storage_path(plugin: UserPlugin) -> Optional[Path]:
    rel = (plugin.storage_dir or "").strip().replace("\\", "/").lstrip("/")
    if not rel or ".." in Path(rel).parts:
        return None
    root = _plugins_root_dir().resolve()
    target = (root / rel).resolve()
    if not str(target).startswith(str(root)):
        return None
    return target


def _resolve_active_model_label(db: Session, user: User) -> str:
    if (user.llm_channel_mode or "").strip().lower() == "official" and user.official_model_id:
        om = db.get(OfficialModel, user.official_model_id)
        if om is not None:
            return om.display_name or om.model_name
    _, _, custom_model = resolve_llm_credentials(user)
    return custom_model or "未配置模型"


def _list_plugin_files(plugin: UserPlugin) -> List[str]:
    base = _plugin_storage_path(plugin)
    if base is None or not base.is_dir():
        return []
    files: List[str] = []
    for p in sorted(base.rglob("*")):
        if p.is_file():
            files.append(p.relative_to(base).as_posix())
            if len(files) >= 80:
                break
    return files


def _serialize_plugin(
    plugin: UserPlugin,
    *,
    include_detail: bool = False,
    include_sandbox_url: bool = False,
) -> Dict[str, Any]:
    try:
        settings_obj = json.loads(plugin.settings_json or "{}")
        if not isinstance(settings_obj, dict):
            settings_obj = {}
    except Exception:
        settings_obj = {}
    try:
        hooks_obj = normalize_plugin_hooks(json.loads(plugin.hooks_json or "{}"))
    except Exception:
        hooks_obj = normalize_plugin_hooks({})
    try:
        logs_list = json.loads(plugin.logs_json or "[]")
        if not isinstance(logs_list, list):
            logs_list = []
    except Exception:
        logs_list = []
    try:
        manifest_obj = json.loads(plugin.manifest_json or "{}")
        if not isinstance(manifest_obj, dict):
            manifest_obj = {}
    except Exception:
        manifest_obj = {}

    ov = hooks_obj.get("requestOverrides") if isinstance(hooks_obj.get("requestOverrides"), dict) else {}
    raw_caps = manifest_obj.get("capabilities") if isinstance(manifest_obj.get("capabilities"), list) else []
    supports_req_overrides = bool(
        plugin.slug == "thinking-effort-studio"
        or manifest_obj.get("templateId") == "thinking-effort-studio"
        or any(str(c).lower() in ("request_overrides", "thinking_control", "stream_control") for c in raw_caps)
        or (
            not ov.get("respectTavernSettings", True)
            and (
                ov.get("thinkingMode") in ("control", "disable")
                or ov.get("stream") is not None
                or bool(ov.get("reasoningEffort"))
            )
        )
    )
    is_settings_backup = bool(
        manifest_obj.get("_isSettingsBackup") is True
        or manifest_obj.get("type") == "settings_backup"
    )

    data: Dict[str, Any] = {
        "id": plugin.id,
        "slug": plugin.slug,
        "name": plugin.name,
        "version": plugin.version,
        "author": plugin.author,
        "description": plugin.description,
        "homePage": plugin.home_page,
        "sourceType": plugin.source_type,
        "sourceUrl": plugin.source_url,
        "runtimeType": plugin.runtime_type,
        "entryJs": plugin.entry_js,
        "entryCss": plugin.entry_css,
        "hasSandboxUi": bool(plugin.entry_js),
        "supportsRequestOverrides": supports_req_overrides,
        "isSettingsBackup": is_settings_backup,
        "isEnabled": bool(plugin.is_enabled),
        "loadOrder": int(plugin.load_order or 100),
        "hooks": hooks_obj,
        "settings": settings_obj,
        "logsCount": len(logs_list),
        "createdAt": plugin.created_at.isoformat() if plugin.created_at else "",
        "updatedAt": plugin.updated_at.isoformat() if plugin.updated_at else "",
    }
    if include_detail:
        data["manifest"] = manifest_obj
        data["logs"] = logs_list[-50:]
        data["files"] = _list_plugin_files(plugin)
    if include_sandbox_url and plugin.entry_js:
        stoken = create_plugin_sandbox_token(plugin.user_id, plugin.id)
        data["sandboxUrl"] = f"/api/plugins/sandbox/{plugin.id}/host.html?stoken={quote(stoken, safe='')}"
    else:
        data["sandboxUrl"] = ""
    return data


def _maybe_upgrade_misclassified_script_plugin(db: Session, plugin: UserPlugin) -> bool:
    """自动原地修复旧版本误判为「配置备份包」的酒馆助手脚本插件（如双马尾插件 v5.5.22.json），
    无需用户手动卸载重装，直接提取其中的 JS 脚本并激活沙盒原生设置面板。
    """
    if plugin.entry_js:
        return False
    try:
        settings_obj = json.loads(plugin.settings_json or "{}")
    except Exception:
        settings_obj = {}
    try:
        manifest_obj = json.loads(plugin.manifest_json or "{}")
    except Exception:
        manifest_obj = {}

    script_src: Any = None
    if is_tavern_helper_script_json(settings_obj):
        script_src = settings_obj
    elif is_tavern_helper_script_json(manifest_obj):
        script_src = manifest_obj
    if script_src is None:
        return False

    rel_dir = plugin.storage_dir or f"{plugin.user_id}/{plugin.id}"
    target_dir = _plugins_root_dir() / rel_dir
    src_filename = (
        str(manifest_obj.get("sourceFilename") or "").strip()
        if isinstance(manifest_obj, dict)
        else ""
    ) or f"{plugin.name}.json"
    try:
        parsed = extract_tavern_helper_script_plugin(
            script_src,
            target_dir,
            filename=src_filename,
        )
    except Exception:
        return False

    plugin.storage_dir = rel_dir
    plugin.name = parsed["name"] or plugin.name
    plugin.slug = parsed["slug"] or plugin.slug
    plugin.version = parsed["version"]
    plugin.author = parsed["author"]
    plugin.description = parsed["description"]
    plugin.runtime_type = parsed["runtime_type"]
    plugin.entry_js = parsed["entry_js"]
    plugin.entry_css = parsed["entry_css"]
    plugin.manifest_json = json.dumps(parsed["manifest"], ensure_ascii=False)
    plugin.settings_json = json.dumps(parsed["settings"], ensure_ascii=False)
    try:
        cur_hooks = normalize_plugin_hooks(json.loads(plugin.hooks_json or "{}"))
    except Exception:
        cur_hooks = normalize_plugin_hooks({})
    # 旧版误判时默认留下的空覆盖重置为尊重酒馆参数，避免静默篡改酒馆采样设置
    if not (cur_hooks["promptInjections"] or cur_hooks["regexRules"] or cur_hooks["macros"] or cur_hooks["slashCommands"]):
        cur_hooks["requestOverrides"]["respectTavernSettings"] = True
        plugin.hooks_json = json.dumps(cur_hooks, ensure_ascii=False)
    plugin.logs_json = append_plugin_log_entry(
        plugin.logs_json,
        stage="upgrade",
        message=f"已自动识别为酒馆助手可执行脚本（v{plugin.version}）并激活完整沙盒设置面板",
    )
    plugin.updated_at = datetime.now(timezone.utc)
    db.commit()
    db.refresh(plugin)
    return True


def _require_sandbox_plugin(
    db: Session,
    plugin_id: str,
    *,
    stoken_query: Optional[str],
    stoken_header: Optional[str],
    stoken_cookie: Optional[str],
) -> tuple[UserPlugin, User, str]:
    token = (stoken_query or stoken_header or stoken_cookie or "").strip()
    if not token:
        raise HTTPException(status_code=401, detail="缺少插件沙盒隔离凭证")
    user_id = decode_plugin_sandbox_token(token, plugin_id)
    if not user_id:
        raise HTTPException(status_code=401, detail="插件沙盒凭证已过期或无权访问此插件")
    plugin = db.get(UserPlugin, plugin_id)
    if plugin is None or plugin.user_id != user_id:
        raise HTTPException(status_code=404, detail="插件不存在")
    _maybe_upgrade_misclassified_script_plugin(db, plugin)
    user = db.get(User, user_id)
    if user is None or not user.is_active:
        raise HTTPException(status_code=401, detail="账号不可用")
    return plugin, user, token


# ─────────────────────── 1. 插件管理 REST API ───────────────────────


@router.get("")
def list_user_plugins(
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    rows = db.scalars(
        select(UserPlugin)
        .where(UserPlugin.user_id == current_user.id)
        .order_by(UserPlugin.load_order.asc(), UserPlugin.created_at.desc())
    ).all()
    for p in rows:
        _maybe_upgrade_misclassified_script_plugin(db, p)
    installed_slugs = {p.slug for p in rows}
    templates = [
        {
            "templateId": t["templateId"],
            "slug": t["slug"],
            "name": t["name"],
            "version": t["version"],
            "author": t["author"],
            "description": t["description"],
            "runtimeType": t["runtimeType"],
            "tags": t["tags"],
            "installed": t["slug"] in installed_slugs,
        }
        for t in BUILTIN_PLUGIN_TEMPLATES.values()
    ]
    return {
        "plugins": [_serialize_plugin(p, include_sandbox_url=True) for p in rows],
        "templates": templates,
        "activeModel": _resolve_active_model_label(db, current_user),
        "slashCommands": collect_user_plugin_slash_commands(db, current_user.id),
    }


@router.get("/slash-commands")
def list_plugin_slash_commands(
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    return {"commands": collect_user_plugin_slash_commands(db, current_user.id)}


@router.post("/install-template")
def install_builtin_plugin_template(
    req: InstallPluginTemplateRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    tpl = BUILTIN_PLUGIN_TEMPLATES.get(req.templateId.strip())
    if tpl is None:
        raise HTTPException(status_code=404, detail="未找到指定的官方插件模板")

    existing = db.scalar(
        select(UserPlugin).where(
            UserPlugin.user_id == current_user.id,
            UserPlugin.slug == tpl["slug"],
        )
    )
    if existing is not None:
        existing.is_enabled = True
        existing.updated_at = datetime.now(timezone.utc)
        db.commit()
        db.refresh(existing)
        return {
            "plugin": _serialize_plugin(existing, include_detail=True, include_sandbox_url=True),
            "alreadyInstalled": True,
        }

    plugin = UserPlugin(
        user_id=current_user.id,
        slug=tpl["slug"],
        name=tpl["name"],
        version=tpl["version"],
        author=tpl["author"],
        description=tpl["description"],
        home_page="",
        source_type="builtin_template",
        source_url=tpl["templateId"],
        runtime_type=tpl["runtimeType"],
        manifest_json=json.dumps(
            {
                "display_name": tpl["name"],
                "version": tpl["version"],
                "author": tpl["author"],
                "description": tpl["description"],
                "templateId": tpl["templateId"],
            },
            ensure_ascii=False,
        ),
        entry_js="index.js" if "index.js" in tpl["files"] else "",
        entry_css="style.css" if "style.css" in tpl["files"] else "",
        settings_json=json.dumps(tpl["defaultSettings"], ensure_ascii=False),
        hooks_json=json.dumps(tpl["defaultHooks"], ensure_ascii=False),
        logs_json=append_plugin_log_entry("[]", stage="install", message=f"已安装官方兼容模板「{tpl['name']}」"),
        is_enabled=True,
        load_order=100,
    )
    db.add(plugin)
    db.flush()

    if tpl["files"]:
        rel_dir = f"{current_user.id}/{plugin.id}"
        target_dir = _plugins_root_dir() / rel_dir
        target_dir.mkdir(parents=True, exist_ok=True)
        for fname, content in tpl["files"].items():
            (target_dir / fname).write_text(content, encoding="utf-8")
        plugin.storage_dir = rel_dir

    db.commit()
    db.refresh(plugin)
    return {
        "plugin": _serialize_plugin(plugin, include_detail=True, include_sandbox_url=True),
        "alreadyInstalled": False,
    }


def _find_matching_plugin_for_backup(
    db: Session,
    user_id: str,
    filename: str,
    backup_name: str,
) -> Optional[UserPlugin]:
    """根据设置备份文件名（如 Ny八股去除器-设置备份.json）智能匹配用户已安装的对应插件。"""
    candidates = db.scalars(
        select(UserPlugin)
        .where(UserPlugin.user_id == user_id)
        .order_by(UserPlugin.updated_at.desc())
    ).all()
    if not candidates:
        return None
    raw_label = Path(filename or backup_name or "").stem
    stripped = re.sub(
        r"[-_\s·]*(?:设置备份|配置备份|设置|配置|backup|settings|config).*$",
        "",
        raw_label,
        flags=re.IGNORECASE,
    ).strip()
    if not stripped or len(stripped) < 2:
        return None
    low_target = stripped.lower()
    slug_target = make_plugin_slug(stripped, fallback="")
    # 优先匹配带 JS 沙盒的已安装插件
    ranked = sorted(candidates, key=lambda p: (0 if p.entry_js else 1, p.load_order or 100))
    for p in ranked:
        pname = (p.name or "").strip().lower()
        pslug = (p.slug or "").strip().lower()
        if pname == low_target or (slug_target and pslug == slug_target):
            return p
    for p in ranked:
        pname = (p.name or "").strip().lower()
        pslug = (p.slug or "").strip().lower()
        if (low_target in pname or pname in low_target) and len(pname) >= 2:
            return p
        if slug_target and len(slug_target) >= 3 and (slug_target in pslug or pslug in slug_target):
            return p
    return None


@router.post("/install-file")
async def install_plugin_from_file(
    file: UploadFile = File(...),
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """上传 .zip（标准 SillyTavern 插件压缩包）、.js（单文件脚本）或 .json（墨屿插件 / ST 正则 / 插件设置备份）并安全安装。"""
    raw_bytes = await file.read()
    if not raw_bytes:
        raise HTTPException(status_code=400, detail="上传的插件文件为空")
    if len(raw_bytes) > _MAX_REMOTE_DOWNLOAD_BYTES:
        raise HTTPException(status_code=400, detail="插件包体积超过 25 MB 上限")

    filename = file.filename or "plugin.zip"
    lower = filename.lower()
    is_zip = lower.endswith(".zip") or raw_bytes[:4] == b"PK\x03\x04"
    is_js = lower.endswith((".js", ".mjs"))

    # 若上传的是 JSON，先区分：酒馆助手可执行脚本 JSON（如双马尾插件） vs 已有插件的设置备份 JSON
    decoded_json_obj: Any = None
    is_tavern_helper_script = False
    if not is_zip and not is_js:
        try:
            decoded_json_obj = json.loads(raw_bytes.decode("utf-8-sig"))
        except Exception as exc:
            raise HTTPException(status_code=400, detail=f"无法解析插件 JSON：{exc}") from exc
        is_tavern_helper_script = is_tavern_helper_script_json(decoded_json_obj)
        if not is_tavern_helper_script:
            try:
                preview = parse_plugin_json_package(raw_bytes, filename=filename)
            except ValueError as exc:
                raise HTTPException(status_code=400, detail=str(exc)) from exc
            if preview.get("is_settings_backup"):
                matched = _find_matching_plugin_for_backup(
                    db, current_user.id, filename, preview.get("name", "")
                )
                if matched is not None:
                    try:
                        existing_settings = json.loads(matched.settings_json or "{}")
                        if not isinstance(existing_settings, dict):
                            existing_settings = {}
                    except Exception:
                        existing_settings = {}
                    incoming = preview.get("settings") or {}
                    merged = {**existing_settings, **incoming}
                    matched.settings_json = json.dumps(merged, ensure_ascii=False)
                    matched.logs_json = append_plugin_log_entry(
                        matched.logs_json,
                        stage="settings_import",
                        message=f"已从「{filename}」自动合并 {len(incoming)} 项配置备份",
                    )
                    matched.updated_at = datetime.now(timezone.utc)
                    db.commit()
                    db.refresh(matched)
                    return {
                        "plugin": _serialize_plugin(matched, include_detail=True, include_sandbox_url=True),
                        "mergedIntoPlugin": True,
                        "mergedPluginName": matched.name,
                    }

    plugin = UserPlugin(
        user_id=current_user.id,
        slug="pending",
        name="pending",
        source_type="zip" if is_zip else ("js" if is_js else "json"),
    )
    db.add(plugin)
    db.flush()

    rel_dir = f"{current_user.id}/{plugin.id}"
    target_dir = _plugins_root_dir() / rel_dir

    try:
        if is_zip:
            parsed = extract_safe_plugin_zip(
                raw_bytes,
                target_dir,
                fallback_name=Path(filename).stem or "第三方插件",
            )
            plugin.storage_dir = rel_dir
        elif is_js:
            parsed = extract_single_js_plugin(
                raw_bytes,
                target_dir,
                filename=filename,
            )
            plugin.storage_dir = rel_dir
        elif is_tavern_helper_script:
            parsed = extract_tavern_helper_script_plugin(
                decoded_json_obj,
                target_dir,
                filename=filename,
            )
            plugin.storage_dir = rel_dir
        else:
            parsed = parse_plugin_json_package(raw_bytes, filename=filename)
    except ValueError as exc:
        db.rollback()
        if target_dir.exists():
            shutil.rmtree(target_dir, ignore_errors=True)
        raise HTTPException(status_code=400, detail=str(exc)) from exc

    plugin.slug = parsed["slug"]
    plugin.name = parsed["name"]
    plugin.version = parsed["version"]
    plugin.author = parsed["author"]
    plugin.description = parsed["description"]
    plugin.home_page = parsed["home_page"]
    plugin.runtime_type = parsed["runtime_type"]
    plugin.manifest_json = json.dumps(parsed["manifest"], ensure_ascii=False)
    plugin.entry_js = parsed["entry_js"]
    plugin.entry_css = parsed["entry_css"]
    plugin.settings_json = json.dumps(parsed["settings"], ensure_ascii=False)
    plugin.hooks_json = json.dumps(parsed["hooks"], ensure_ascii=False)
    plugin.load_order = parsed["load_order"]
    plugin.logs_json = append_plugin_log_entry(
        "[]",
        stage="install",
        message=f"已从本地文件「{filename}」安装插件（{parsed['runtime_type']}）",
    )
    plugin.is_enabled = True
    db.commit()
    db.refresh(plugin)
    return {
        "plugin": _serialize_plugin(plugin, include_detail=True, include_sandbox_url=True),
        "mergedIntoPlugin": False,
    }


async def _fetch_remote_plugin_bytes(url: str) -> tuple[bytes, str, str, str]:
    """按 SSRF 校验后的候选链接下载插件包（含重定向逐跳公网校验与瞬断自动重试），返回 (bytes, kind, effective_url, subdir)。"""
    try:
        candidates = resolve_remote_install_candidates(url)
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc

    errors: List[str] = []
    timeout_cfg = httpx.Timeout(45.0, connect=15.0, read=45.0, write=15.0)
    headers = {
        "User-Agent": "Mozilla/5.0 (compatible; MoyuTavern-PluginInstaller/2.0)",
        "Accept": "application/zip, application/octet-stream, application/json, text/javascript, */*;q=0.8",
    }

    async with httpx.AsyncClient(
        timeout=timeout_cfg,
        follow_redirects=False,
        headers=headers,
    ) as client:
        for candidate_url, kind, subdir in candidates:
            for attempt in range(2):
                try:
                    cur_url = candidate_url
                    resp_data: Optional[bytes] = None
                    final_url = cur_url
                    status_code = 0

                    for _hop in range(7):
                        validate_public_https_url(cur_url)
                        async with client.stream("GET", cur_url) as resp:
                            status_code = resp.status_code
                            if status_code in (301, 302, 303, 307, 308):
                                loc = resp.headers.get("location", "").strip()
                                if not loc:
                                    break
                                cur_url = urljoin(cur_url, loc)
                                final_url = cur_url
                                continue
                            if status_code != 200:
                                break
                            content_type = (resp.headers.get("content-type") or "").lower()
                            chunks: List[bytes] = []
                            total = 0
                            async for chunk in resp.aiter_bytes():
                                total += len(chunk)
                                if total > _MAX_REMOTE_DOWNLOAD_BYTES:
                                    raise HTTPException(status_code=400, detail="远程插件包超过 25 MB 上限")
                                chunks.append(chunk)
                            raw = b"".join(chunks)
                            # 过滤误下载到的 GitHub/网页 HTML 登录页或 404 页
                            if raw and kind == "zip" and raw[:4] != b"PK\x03\x04":
                                head_sniff = raw[:256].lstrip().lower()
                                if head_sniff.startswith((b"<!doctype html", b"<html")) or "text/html" in content_type:
                                    status_code = 422
                                    break
                            resp_data = raw
                            break

                    if resp_data:
                        if resp_data[:4] == b"PK\x03\x04":
                            effective_kind = "zip"
                        else:
                            effective_kind = kind
                        return resp_data, effective_kind, final_url, subdir

                    if status_code == 404:
                        errors.append(f"{candidate_url} -> HTTP 404")
                        break  # 404 无需原地重试，直接切换下一个候选分支
                    if status_code == 422:
                        errors.append(f"{candidate_url} -> 返回了 HTML 网页而非插件包")
                        break
                    errors.append(f"{candidate_url} -> HTTP {status_code or '无响应'}")
                    if status_code in (401, 403):
                        break
                except HTTPException:
                    raise
                except ValueError as exc:
                    errors.append(f"{candidate_url} -> {exc}")
                    break
                except Exception as exc:
                    errors.append(f"{candidate_url} -> {type(exc).__name__}: {exc}")
                    if attempt == 0:
                        continue

    detail_hint = errors[-1] if errors else "所有候选地址均无法连通"
    raise HTTPException(
        status_code=502,
        detail=f"拉取远程仓库失败（{detail_hint}）。请确认仓库为公开可访问状态，或尝试下载源码 .zip 后改用「本地上传 .zip」安装。",
    )


@router.post("/install-url")
async def install_plugin_from_url(
    req: InstallPluginUrlRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """通过 GitHub / Gitee / GitCode / GitLab 仓库链接或 HTTPS .zip/.js/.json 直链安装第三方插件。"""
    clean_url = req.url.strip()
    data, kind, effective_url, subdir = await _fetch_remote_plugin_bytes(clean_url)

    plugin = UserPlugin(
        user_id=current_user.id,
        slug="pending",
        name="pending",
        source_type="git_url",
        source_url=clean_url,
    )
    db.add(plugin)
    db.flush()

    rel_dir = f"{current_user.id}/{plugin.id}"
    target_dir = _plugins_root_dir() / rel_dir
    clean_path_name = Path(clean_url.split("?", 1)[0].split("#", 1)[0].rstrip("/")).stem
    if clean_path_name.lower() in ("main", "master", "head", "latest", "releases", ""):
        parts = [p for p in clean_url.split("?", 1)[0].split("/") if p]
        clean_path_name = parts[-2] if len(parts) >= 2 else "远程插件"
    fallback_name = clean_path_name or "远程插件"

    try:
        if kind == "zip":
            parsed = extract_safe_plugin_zip(
                data,
                target_dir,
                fallback_name=fallback_name,
                subdir=subdir,
            )
            plugin.storage_dir = rel_dir
        elif kind == "js":
            parsed = extract_single_js_plugin(
                data,
                target_dir,
                filename=f"{fallback_name}.js",
            )
            plugin.storage_dir = rel_dir
        else:
            try:
                decoded_remote = json.loads(data.decode("utf-8-sig"))
            except Exception:
                decoded_remote = None
            if is_tavern_helper_script_json(decoded_remote):
                parsed = extract_tavern_helper_script_plugin(
                    decoded_remote,
                    target_dir,
                    filename=f"{fallback_name}.json",
                )
                plugin.storage_dir = rel_dir
            else:
                parsed = parse_plugin_json_package(data, filename=f"{fallback_name}.json")
    except ValueError as exc:
        db.rollback()
        if target_dir.exists():
            shutil.rmtree(target_dir, ignore_errors=True)
        raise HTTPException(status_code=400, detail=str(exc)) from exc

    plugin.slug = parsed["slug"]
    plugin.name = parsed["name"]
    plugin.version = parsed["version"]
    plugin.author = parsed["author"]
    plugin.description = parsed["description"]
    plugin.home_page = parsed["home_page"] or clean_url
    plugin.runtime_type = parsed["runtime_type"]
    plugin.manifest_json = json.dumps(parsed["manifest"], ensure_ascii=False)
    plugin.entry_js = parsed["entry_js"]
    plugin.entry_css = parsed["entry_css"]
    plugin.settings_json = json.dumps(parsed["settings"], ensure_ascii=False)
    plugin.hooks_json = json.dumps(parsed["hooks"], ensure_ascii=False)
    plugin.load_order = parsed["load_order"]
    plugin.logs_json = append_plugin_log_entry(
        "[]",
        stage="install",
        message=f"已从远程地址安装（{effective_url}）",
    )
    plugin.is_enabled = True
    db.commit()
    db.refresh(plugin)
    return {"plugin": _serialize_plugin(plugin, include_detail=True, include_sandbox_url=True)}


@router.get("/{plugin_id}")
def get_plugin_detail(
    plugin_id: str,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    plugin = db.get(UserPlugin, plugin_id)
    if plugin is None or plugin.user_id != current_user.id:
        raise HTTPException(status_code=404, detail="插件不存在")
    _maybe_upgrade_misclassified_script_plugin(db, plugin)
    return {
        "plugin": _serialize_plugin(plugin, include_detail=True, include_sandbox_url=True),
        "activeModel": _resolve_active_model_label(db, current_user),
    }


@router.patch("/{plugin_id}")
def update_user_plugin(
    plugin_id: str,
    req: UpdatePluginRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    plugin = db.get(UserPlugin, plugin_id)
    if plugin is None or plugin.user_id != current_user.id:
        raise HTTPException(status_code=404, detail="插件不存在")

    if req.isEnabled is not None:
        plugin.is_enabled = bool(req.isEnabled)
        plugin.logs_json = append_plugin_log_entry(
            plugin.logs_json,
            stage="toggle",
            message="插件总开关已开启" if plugin.is_enabled else "插件总开关已关闭",
        )
    if req.loadOrder is not None:
        plugin.load_order = req.loadOrder
    if req.name is not None and req.name.strip():
        plugin.name = req.name.strip()[:160]
    if req.settings is not None:
        plugin.settings_json = json.dumps(req.settings, ensure_ascii=False)
    if req.hooks is not None:
        normalized_hooks = normalize_plugin_hooks(req.hooks)
        plugin.hooks_json = json.dumps(normalized_hooks, ensure_ascii=False)
        if plugin.entry_js:
            ov_norm = normalized_hooks["requestOverrides"]
            has_active_ov = (
                not ov_norm.get("respectTavernSettings", True)
                and (
                    ov_norm.get("thinkingMode") != "follow"
                    or ov_norm.get("stream") is not None
                )
            )
            has_hooks = bool(
                normalized_hooks["promptInjections"]
                or normalized_hooks["regexRules"]
                or normalized_hooks["macros"]
                or normalized_hooks["slashCommands"]
                or has_active_ov
            )
            plugin.runtime_type = "hybrid" if has_hooks else "sillytavern_js"
        plugin.logs_json = append_plugin_log_entry(
            plugin.logs_json,
            stage="config",
            message="已更新插件规则与请求钩子配置",
        )
    if req.clearLogs:
        plugin.logs_json = "[]"

    plugin.updated_at = datetime.now(timezone.utc)
    db.commit()
    db.refresh(plugin)
    return {"plugin": _serialize_plugin(plugin, include_detail=True, include_sandbox_url=True)}


@router.post("/{plugin_id}/check-update")
async def check_and_update_remote_plugin(
    plugin_id: str,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """对远程 URL 安装的插件拉取最新版本并保留用户既有设置。"""
    plugin = db.get(UserPlugin, plugin_id)
    if plugin is None or plugin.user_id != current_user.id:
        raise HTTPException(status_code=404, detail="插件不存在")
    if plugin.source_type != "git_url" or not plugin.source_url:
        return {
            "updated": False,
            "message": "该插件为本地包或内置模板，无需远程拉取更新",
            "plugin": _serialize_plugin(plugin, include_detail=True, include_sandbox_url=True),
        }

    old_dir = _plugin_storage_path(plugin)
    old_hash = compute_plugin_dir_hash(old_dir) if old_dir else ""
    old_version = plugin.version

    data, kind, _, subdir = await _fetch_remote_plugin_bytes(plugin.source_url)
    rel_dir = plugin.storage_dir or f"{current_user.id}/{plugin.id}"
    target_dir = _plugins_root_dir() / rel_dir

    try:
        if kind == "zip":
            parsed = extract_safe_plugin_zip(data, target_dir, fallback_name=plugin.name, subdir=subdir)
            plugin.storage_dir = rel_dir
        elif kind == "js":
            parsed = extract_single_js_plugin(data, target_dir, filename=f"{plugin.slug}.js")
            plugin.storage_dir = rel_dir
        else:
            try:
                decoded_upd = json.loads(data.decode("utf-8-sig"))
            except Exception:
                decoded_upd = None
            if is_tavern_helper_script_json(decoded_upd):
                parsed = extract_tavern_helper_script_plugin(
                    decoded_upd,
                    target_dir,
                    filename=f"{plugin.slug}.json",
                )
                plugin.storage_dir = rel_dir
            else:
                parsed = parse_plugin_json_package(data, filename=f"{plugin.slug}.json")
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc

    new_hash = compute_plugin_dir_hash(target_dir) if kind in ("zip", "js") else ""
    changed = (parsed["version"] != old_version) or (bool(new_hash) and new_hash != old_hash)

    plugin.version = parsed["version"]
    plugin.author = parsed["author"]
    plugin.description = parsed["description"] or plugin.description
    plugin.manifest_json = json.dumps(parsed["manifest"], ensure_ascii=False)
    plugin.entry_js = parsed["entry_js"]
    plugin.entry_css = parsed["entry_css"]
    plugin.logs_json = append_plugin_log_entry(
        plugin.logs_json,
        stage="update",
        message=f"检查更新完成：v{old_version} -> v{plugin.version}" if changed else f"已是最新版本 v{plugin.version}",
    )
    plugin.updated_at = datetime.now(timezone.utc)
    db.commit()
    db.refresh(plugin)
    return {
        "updated": changed,
        "message": f"已更新至 v{plugin.version}" if changed else f"当前已是最新版本 v{plugin.version}",
        "plugin": _serialize_plugin(plugin, include_detail=True, include_sandbox_url=True),
    }


@router.post("/{plugin_id}/import-settings")
def import_plugin_settings_backup(
    plugin_id: str,
    req: ImportPluginSettingsRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """将插件设置备份 JSON 导入并合并至指定已安装插件的 extension_settings 中。"""
    plugin = db.get(UserPlugin, plugin_id)
    if plugin is None or plugin.user_id != current_user.id:
        raise HTTPException(status_code=404, detail="插件不存在")

    incoming: Optional[Dict[str, Any]] = None
    if req.settings is not None:
        incoming = dict(req.settings)
    elif req.rawJson and req.rawJson.strip():
        try:
            decoded = json.loads(req.rawJson.lstrip("\ufeff"))
        except Exception as exc:
            raise HTTPException(status_code=400, detail=f"设置备份 JSON 解析失败：{exc}") from exc
        if not isinstance(decoded, dict):
            raise HTTPException(status_code=400, detail="设置备份 JSON 顶层必须是对象（{...}）")
        incoming = decoded
    if not incoming:
        raise HTTPException(status_code=400, detail="未提供有效的配置内容")

    try:
        existing = json.loads(plugin.settings_json or "{}")
        if not isinstance(existing, dict):
            existing = {}
    except Exception:
        existing = {}

    merged = {**existing, **incoming} if req.merge else incoming
    plugin.settings_json = json.dumps(merged, ensure_ascii=False)
    plugin.logs_json = append_plugin_log_entry(
        plugin.logs_json,
        stage="settings_import",
        message=f"已导入配置备份（{len(incoming)} 项配置键）",
    )
    plugin.updated_at = datetime.now(timezone.utc)
    db.commit()
    db.refresh(plugin)
    return {"plugin": _serialize_plugin(plugin, include_detail=True, include_sandbox_url=True)}


@router.get("/{plugin_id}/export-settings")
def export_plugin_settings_backup(
    plugin_id: str,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    plugin = db.get(UserPlugin, plugin_id)
    if plugin is None or plugin.user_id != current_user.id:
        raise HTTPException(status_code=404, detail="插件不存在")
    try:
        settings_obj = json.loads(plugin.settings_json or "{}")
        if not isinstance(settings_obj, dict):
            settings_obj = {}
    except Exception:
        settings_obj = {}
    return {
        "filename": f"{plugin.name}-设置备份.json",
        "exportJson": json.dumps(settings_obj, ensure_ascii=False, indent=2),
    }


@router.delete("/{plugin_id}")
def uninstall_user_plugin(
    plugin_id: str,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    plugin = db.get(UserPlugin, plugin_id)
    if plugin is None or plugin.user_id != current_user.id:
        raise HTTPException(status_code=404, detail="插件不存在")

    storage = _plugin_storage_path(plugin)
    db.delete(plugin)
    db.commit()
    if storage is not None and storage.exists():
        shutil.rmtree(storage, ignore_errors=True)
    return {"ok": True, "deletedId": plugin_id}


# ─────────────────── 2. SillyTavern 兼容沙盒运行时 ───────────────────


def _build_sandbox_state_payload(
    db: Session,
    plugin: UserPlugin,
    user: User,
    character_id: str = "",
) -> Dict[str, Any]:
    active_model = _resolve_active_model_label(db, user)
    char_name = ""
    active_preset_id = "preset_default"
    recent_chat: List[Dict[str, Any]] = []
    if character_id:
        ch = db.get(Character, character_id)
        if ch is not None and (ch.is_official or ch.owner_id == user.id):
            char_name = ch.name
            sess = db.scalar(
                select(ChatSession).where(
                    ChatSession.user_id == user.id,
                    ChatSession.character_id == ch.id,
                )
            )
            if sess is not None:
                if (sess.preset_id or "").strip():
                    active_preset_id = sess.preset_id.strip()
                rows = db.scalars(
                    select(ChatMessageEntity)
                    .where(ChatMessageEntity.chat_id == sess.id)
                    .order_by(ChatMessageEntity.seq.desc())
                    .limit(12)
                ).all()
                for row in reversed(rows):
                    try:
                        branches = json.loads(row.branches_json or '[""]')
                        idx = max(0, min(int(row.active_branch_index or 0), len(branches) - 1))
                        text = str(branches[idx] or "")
                    except Exception:
                        text = ""
                    recent_chat.append(
                        {
                            "name": user.nickname if row.role == "user" else char_name,
                            "is_user": row.role == "user",
                            "is_system": False,
                            "mes": text,
                            "send_date": row.created_at.isoformat() if row.created_at else "",
                        }
                    )

    preset_rows = db.scalars(
        select(PromptPreset)
        .where(
            or_(
                PromptPreset.is_official.is_(True),
                PromptPreset.owner_id == user.id,
            )
        )
        .order_by(PromptPreset.is_official.desc(), PromptPreset.updated_at.desc())
        .limit(40)
    ).all()
    preset_summaries: List[Dict[str, Any]] = []
    active_preset_name = ""
    for pr in preset_rows:
        try:
            p_sampling = normalize_sampling(json.loads(pr.sampling_json or "{}"))
        except Exception:
            p_sampling = normalize_sampling({})
        try:
            p_prompts = normalize_prompts(json.loads(pr.prompts_json or "[]"))
        except Exception:
            p_prompts = normalize_prompts([])
        if pr.id == active_preset_id:
            active_preset_name = pr.name
        preset_summaries.append(
            {
                "id": pr.id,
                "name": pr.name,
                "isOfficial": bool(pr.is_official),
                "sampling": p_sampling,
                "prompts": p_prompts,
            }
        )
    if not active_preset_name and preset_summaries:
        active_preset_name = preset_summaries[0]["name"]
        active_preset_id = preset_summaries[0]["id"]

    try:
        settings_obj = json.loads(plugin.settings_json or "{}")
        if not isinstance(settings_obj, dict):
            settings_obj = {}
    except Exception:
        settings_obj = {}
    try:
        hooks_obj = normalize_plugin_hooks(json.loads(plugin.hooks_json or "{}"))
    except Exception:
        hooks_obj = normalize_plugin_hooks({})

    try:
        manifest_obj = json.loads(plugin.manifest_json or "{}")
        if not isinstance(manifest_obj, dict):
            manifest_obj = {}
    except Exception:
        manifest_obj = {}

    wb_names = [
        wb.title
        for wb in db.scalars(
            select(WorldbookPackage)
            .join(
                UserWorldbookDownload,
                UserWorldbookDownload.worldbook_id == WorldbookPackage.id,
            )
            .where(UserWorldbookDownload.user_id == user.id)
            .limit(40)
        ).all()
        if (wb.title or "").strip()
    ]

    return {
        "pluginId": plugin.id,
        "slug": plugin.slug,
        "pluginName": plugin.name,
        "version": plugin.version,
        "scriptId": str(manifest_obj.get("scriptId") or plugin.id),
        "scriptKind": str(manifest_obj.get("scriptKind") or ""),
        "scriptButtons": manifest_obj.get("scriptButtons") if isinstance(manifest_obj.get("scriptButtons"), list) else [],
        "activeModel": active_model,
        "userName": user.nickname or "旅人",
        "characterId": character_id,
        "characterName": char_name,
        "activePresetId": active_preset_id,
        "activePresetName": active_preset_name,
        "presets": preset_summaries,
        "worldbookNames": wb_names,
        "settings": settings_obj,
        "hooks": hooks_obj,
        "chat": recent_chat,
    }


@router.get("/sandbox/{plugin_id}/state")
def get_sandbox_plugin_state(
    plugin_id: str,
    characterId: str = Query(default=""),
    stoken: Optional[str] = Query(default=None),
    x_plugin_sandbox_token: Optional[str] = Header(default=None, alias="X-Plugin-Sandbox-Token"),
    moyu_plg_stoken: Optional[str] = Cookie(default=None, alias=_SANDBOX_COOKIE_NAME),
    db: Session = Depends(get_db),
):
    plugin, user, _ = _require_sandbox_plugin(
        db,
        plugin_id,
        stoken_query=stoken,
        stoken_header=x_plugin_sandbox_token,
        stoken_cookie=moyu_plg_stoken,
    )
    return _build_sandbox_state_payload(db, plugin, user, character_id=characterId)


@router.put("/sandbox/{plugin_id}/state")
def sync_sandbox_plugin_state(
    plugin_id: str,
    req: SandboxStateSyncRequest,
    stoken: Optional[str] = Query(default=None),
    x_plugin_sandbox_token: Optional[str] = Header(default=None, alias="X-Plugin-Sandbox-Token"),
    moyu_plg_stoken: Optional[str] = Cookie(default=None, alias=_SANDBOX_COOKIE_NAME),
    db: Session = Depends(get_db),
):
    plugin, user, _ = _require_sandbox_plugin(
        db,
        plugin_id,
        stoken_query=stoken,
        stoken_header=x_plugin_sandbox_token,
        stoken_cookie=moyu_plg_stoken,
    )
    if req.settings is not None:
        plugin.settings_json = json.dumps(req.settings, ensure_ascii=False)
    if req.hooks is not None:
        if req.mergeHooks:
            try:
                current = normalize_plugin_hooks(json.loads(plugin.hooks_json or "{}"))
            except Exception:
                current = normalize_plugin_hooks({})
            merged = {**current}
            for key in ("promptInjections", "regexRules", "slashCommands"):
                if key in req.hooks and isinstance(req.hooks[key], list):
                    merged[key] = req.hooks[key]
            if isinstance(req.hooks.get("macros"), dict):
                merged["macros"] = {**current.get("macros", {}), **req.hooks["macros"]}
            if isinstance(req.hooks.get("requestOverrides"), dict):
                merged["requestOverrides"] = {
                    **current.get("requestOverrides", {}),
                    **req.hooks["requestOverrides"],
                }
            normalized = normalize_plugin_hooks(merged)
        else:
            normalized = normalize_plugin_hooks(req.hooks)
        plugin.hooks_json = json.dumps(normalized, ensure_ascii=False)
        if plugin.entry_js:
            plugin.runtime_type = "hybrid"
    if req.logMessage and req.logMessage.strip():
        plugin.logs_json = append_plugin_log_entry(
            plugin.logs_json,
            level=req.logLevel,
            stage=req.logStage,
            message=req.logMessage.strip(),
        )
    plugin.updated_at = datetime.now(timezone.utc)
    db.commit()
    db.refresh(plugin)
    return {"ok": True, "state": _build_sandbox_state_payload(db, plugin, user)}


def _render_sandbox_host_html(
    *,
    plugin: UserPlugin,
    initial_state: Dict[str, Any],
    stoken: str,
    theme: str,
    floating: bool = False,
) -> str:
    is_light = theme.strip().lower() == "light"
    safe_title = html.escape(plugin.name)
    safe_slug = quote(plugin.slug, safe="-_")
    entry_js_rel = plugin.entry_js.lstrip("/")
    entry_css_rel = plugin.entry_css.lstrip("/")
    css_tag = (
        f'<link rel="stylesheet" href="./scripts/extensions/third-party/{safe_slug}/{quote(entry_css_rel, safe="/-_.")}" />'
        if entry_css_rel
        else ""
    )
    use_es_module = True
    if entry_js_rel:
        base_dir = _plugin_storage_path(plugin)
        if base_dir is not None:
            entry_file = (base_dir / entry_js_rel).resolve()
            if str(entry_file).startswith(str(base_dir.resolve())) and entry_file.is_file():
                try:
                    sample_js = entry_file.read_text(encoding="utf-8-sig", errors="ignore")[:65536]
                    use_es_module = bool(_ES_MODULE_SYNTAX_RE.search(sample_js))
                except Exception:
                    use_es_module = True
    script_type_attr = ' type="module"' if use_es_module else ""
    js_tag = (
        f'<script{script_type_attr} src="./scripts/extensions/third-party/{safe_slug}/{quote(entry_js_rel, safe="/-_.")}"></script>'
        if entry_js_rel
        else ""
    )
    state_json = json.dumps(initial_state, ensure_ascii=False).replace("</", "<\\/")
    token_json = json.dumps(stoken)

    bg_color = "#f6f7fb" if is_light else "#12151f"
    fg_color = "#1f2430" if is_light else "#e8ecf5"
    panel_bg = "#ffffff" if is_light else "#1a1f2e"
    border_color = "rgba(31,36,48,0.12)" if is_light else "rgba(255,255,255,0.12)"
    banner_display = "none" if floating else "flex"
    body_pad = "10px" if floating else "14px"

    return f"""<!DOCTYPE html>
<html lang="zh-CN">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1.0" />
  <title>{safe_title} - 墨屿沙盒</title>
  <style>
    :root {{
      --SmartThemeBodyColor: {fg_color};
      --SmartThemeEmColor: #fb7299;
      --SmartThemeUnderlineColor: #60a5fa;
      --SmartThemeQuoteColor: #34d399;
      --SmartThemeBlurTintColor: {panel_bg};
      --SmartThemeChatTintColor: {bg_color};
      --SmartThemeBorderColor: {border_color};
      color-scheme: {"light" if is_light else "dark"};
    }}
    * {{ box-sizing: border-box; }}
    html, body {{
      min-height: 100%;
      overflow-x: hidden;
    }}
    body {{
      margin: 0;
      padding: {body_pad};
      background: {bg_color};
      color: {fg_color};
      font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", "PingFang SC", "Microsoft YaHei", sans-serif;
      font-size: 13.5px;
      line-height: 1.5;
    }}
    .moyu-sandbox-banner {{
      display: {banner_display};
      align-items: center;
      justify-content: space-between;
      gap: 10px;
      padding: 8px 12px;
      margin-bottom: 10px;
      border-radius: 12px;
      background: {panel_bg};
      border: 1px solid {border_color};
      font-size: 12px;
    }}
    .moyu-sandbox-pill {{
      display: inline-flex;
      align-items: center;
      gap: 6px;
      padding: 2px 9px;
      border-radius: 999px;
      background: rgba(16, 185, 129, 0.16);
      color: #10b981;
      font-weight: 600;
    }}
    #moyu_float_helper:empty, #moyu_script_buttons_bar:empty {{ display: none; }}
    #moyu_script_buttons_bar {{
      display: flex;
      align-items: center;
      flex-wrap: wrap;
      gap: 8px;
      margin-bottom: 10px;
      padding: 8px 10px;
      border-radius: 10px;
      background: rgba(16, 185, 129, 0.10);
      border: 1px solid rgba(16, 185, 129, 0.30);
      font-size: 12px;
    }}
    #moyu_script_buttons_bar button {{
      border: none;
      border-radius: 8px;
      padding: 5px 12px;
      background: #10b981;
      color: #052e16;
      font-size: 12.2px;
      font-weight: 700;
      cursor: pointer;
    }}
    #moyu_float_helper {{
      display: flex;
      align-items: center;
      flex-wrap: wrap;
      gap: 8px;
      margin-bottom: 10px;
      padding: 8px 10px;
      border-radius: 10px;
      background: rgba(251, 114, 153, 0.10);
      border: 1px solid rgba(251, 114, 153, 0.30);
      font-size: 12px;
    }}
    #moyu_float_helper button {{
      border: none;
      border-radius: 8px;
      padding: 4px 10px;
      background: #fb7299;
      color: #fff;
      font-size: 12px;
      font-weight: 600;
      cursor: pointer;
    }}
    /* SillyTavern 插件常见挂载区全部保持可见（为空时自动折叠，绝不用 display:none 屏蔽插件自带浮窗与按钮！） */
    #top-bar:empty, #top-settings-holder:empty, #extensionsMenu:empty,
    #send_form:empty, #nonQRFormItems:empty, #qr--bar:empty,
    #form_sheld:empty, #chat:empty, #sheld:empty, #right-nav-panel:empty, #left-nav-panel:empty {{
      display: none;
    }}
    #top-bar, #top-settings-holder, #extensionsMenu, #send_form, #nonQRFormItems, #qr--bar {{
      display: flex;
      flex-wrap: wrap;
      align-items: center;
      gap: 8px;
      margin-bottom: 8px;
      padding: 8px;
      border-radius: 10px;
      background: {panel_bg};
      border: 1px solid {border_color};
    }}
    #extensions_settings, #extensions_settings2, #form_sheld, #sheld, #chat, #right-nav-panel, #left-nav-panel {{
      display: flex;
      flex-direction: column;
      gap: 10px;
    }}
    #moyu_hidden_st_inputs {{ display: none !important; }}
    #moyu_toast_stack {{
      position: fixed;
      right: 12px;
      bottom: 12px;
      display: flex;
      flex-direction: column;
      gap: 6px;
      z-index: 2147483640;
      pointer-events: none;
    }}
    .moyu-toast {{
      padding: 8px 12px;
      border-radius: 10px;
      font-size: 12.5px;
      color: #fff;
      background: rgba(20, 26, 38, 0.94);
      border: 1px solid rgba(255,255,255,0.16);
      box-shadow: 0 8px 24px rgba(0,0,0,0.3);
    }}
    .moyu-toast.success {{ border-color: rgba(16,185,129,0.6); }}
    .moyu-toast.error {{ border-color: rgba(239,68,68,0.6); }}
    .moyu-popup-backdrop {{
      position: fixed;
      inset: 0;
      background: rgba(0,0,0,0.55);
      display: flex;
      align-items: center;
      justify-content: center;
      z-index: 2147483630;
      padding: 16px;
    }}
    .moyu-popup-box {{
      width: min(560px, 100%);
      max-height: 85vh;
      overflow: auto;
      background: {panel_bg};
      color: {fg_color};
      border: 1px solid {border_color};
      border-radius: 14px;
      padding: 16px;
    }}
  </style>
  {css_tag}
</head>
<body>
  <div class="moyu-sandbox-banner">
    <div style="display:flex;align-items:center;gap:8px;flex-wrap:wrap;">
      <span class="moyu-sandbox-pill">● SillyTavern 沙盒运行中</span>
      <span>模型：<strong id="moyu_banner_model"></strong></span>
    </div>
    <span style="opacity:0.7;">权限隔离：仅可访问当前插件状态</span>
  </div>

  <div id="moyu_script_buttons_bar"></div>
  <div id="moyu_float_helper"></div>
  <div id="top-bar"></div>
  <div id="top-settings-holder"></div>
  <div id="extensionsMenu"></div>
  <div id="extensions_settings"></div>
  <div id="extensions_settings2"></div>
  <div id="qr--bar"></div>
  <div id="nonQRFormItems"></div>
  <div id="send_form"></div>
  <div id="form_sheld"></div>
  <div id="sheld"></div>
  <div id="chat"></div>
  <div id="right-nav-panel"></div>
  <div id="left-nav-panel"></div>
  <div id="moyu_toast_stack"></div>

  <!-- 隐藏的虚拟 SillyTavern 表单字段（仅用于脚本读取模型与参数，绝不包裹插件 UI 挂载区） -->
  <div id="moyu_hidden_st_inputs">
    <select id="main_api"><option value="openai" selected>openai</option></select>
    <select id="chat_completion_source"><option value="custom" selected>custom</option></select>
    <select id="model_openai_select"></select>
    <select id="settings_preset_openai"></select>
    <input id="temp_openai" value="0.85" />
    <input id="openai_max_tokens" value="2048" />
    <textarea id="send_textarea"></textarea>
    <button id="send_but" type="button"></button>
    <select id="openai_reasoning_effort"><option value="" selected></option><option value="low">low</option><option value="medium">medium</option><option value="high">high</option></select>
  </div>

  <script>
  (function() {{
    const INITIAL = {state_json};
    const STOKEN = {token_json};
    const PLUGIN_SLUG = INITIAL.slug || 'plugin';
    const SANDBOX_BASE = './';

    // 0. 拦截并重写插件使用根路径 (/scripts/... 或 /script.js) 发起的 fetch，确保在沙盒内 100% 命中
    const _origFetch = window.fetch.bind(window);
    window.fetch = function(input, init) {{
      try {{
        let urlStr = typeof input === 'string' ? input : (input && input.url ? input.url : '');
        if (urlStr && (urlStr.startsWith('/scripts/') || urlStr === '/script.js')) {{
          urlStr = SANDBOX_BASE + urlStr.replace(/^\\/+/, '');
          const nextInit = Object.assign({{}}, init || {{}});
          const hdrs = new Headers(nextInit.headers || (typeof input !== 'string' ? input.headers : undefined) || {{}});
          if (!hdrs.has('X-Plugin-Sandbox-Token')) hdrs.set('X-Plugin-Sandbox-Token', STOKEN);
          nextInit.headers = hdrs;
          return _origFetch(urlStr, nextInit);
        }}
      }} catch (_) {{}}
      return _origFetch(input, init);
    }};

    // 1. 完整轻量 jQuery 兼容层（覆盖 SillyTavern 浮窗拖拽、appendTo、尺寸坐标、伪选择器与 AJAX）
    function matchesSafe(el, sel) {{
      if (!el || !sel) return false;
      if (sel === ':visible') {{
        if (!el.getBoundingClientRect) return false;
        const cs = getComputedStyle(el);
        return cs.display !== 'none' && cs.visibility !== 'hidden' && cs.opacity !== '0';
      }}
      if (sel === ':hidden') return !matchesSafe(el, ':visible');
      if (sel === ':checked') return Boolean(el.checked);
      if (sel === ':selected') return Boolean(el.selected);
      if (sel === ':disabled') return Boolean(el.disabled);
      try {{ return Boolean(el.matches && el.matches(sel)); }} catch (_) {{ return false; }}
    }}

    function querySafe(root, sel) {{
      if (!root || !sel || typeof sel !== 'string') return [];
      const cleanSel = sel.replace(/:(?:visible|hidden|first|last|eq\\(\\d+\\))/g, '').trim() || '*';
      try {{
        let list = Array.from((root.querySelectorAll ? root : document).querySelectorAll(cleanSel));
        if (sel.includes(':visible')) list = list.filter(e => matchesSafe(e, ':visible'));
        if (sel.includes(':hidden')) list = list.filter(e => matchesSafe(e, ':hidden'));
        if (sel.includes(':first')) list = list.slice(0, 1);
        if (sel.includes(':last')) list = list.slice(-1);
        return list;
      }} catch (_) {{ return []; }}
    }}

    function toElements(sel, ctx) {{
      if (!sel) return [];
      if (sel._isMoyuJq) return sel.els;
      if (sel === window || sel === document || sel.nodeType) return [sel];
      if (Array.isArray(sel) || sel instanceof NodeList || sel instanceof HTMLCollection) return Array.from(sel);
      if (typeof sel === 'string') {{
        const trimmed = sel.trim();
        if (trimmed.startsWith('<')) {{
          const tpl = document.createElement('template');
          tpl.innerHTML = trimmed;
          return Array.from(tpl.content.childNodes).filter(n => n.nodeType === 1 || (n.nodeType === 3 && n.textContent.trim()));
        }}
        return querySafe(ctx || document, trimmed);
      }}
      return [];
    }}

    function attachJqPromise(p) {{
      p.done = (fn) => attachJqPromise(p.then(v => {{ fn && fn(v); return v; }}));
      p.fail = (fn) => attachJqPromise(p.catch(e => {{ fn && fn(e); throw e; }}));
      p.always = (fn) => attachJqPromise(p.finally(() => {{ fn && fn(); }}));
      return p;
    }}

    class MoyuJq {{
      constructor(els) {{
        this.els = els || [];
        this.length = this.els.length;
        this._isMoyuJq = true;
        for (let i = 0; i < this.els.length; i++) this[i] = this.els[i];
      }}
      [Symbol.iterator]() {{ return this.els[Symbol.iterator](); }}
      get(idx) {{ return idx === undefined ? this.els : this.els[idx]; }}
      eq(idx) {{
        const i = idx < 0 ? this.els.length + idx : idx;
        return new MoyuJq(this.els[i] ? [this.els[i]] : []);
      }}
      first() {{ return this.eq(0); }}
      last() {{ return this.eq(this.els.length - 1); }}
      each(fn) {{
        for (let i = 0; i < this.els.length; i++) {{
          if (fn.call(this.els[i], i, this.els[i]) === false) break;
        }}
        return this;
      }}
      map(fn) {{ return new MoyuJq(this.els.map((el, i) => fn.call(el, i, el)).filter(Boolean)); }}
      find(sel) {{
        const out = [];
        this.els.forEach(el => {{ out.push(...querySafe(el, sel)); }});
        return new MoyuJq(Array.from(new Set(out)));
      }}
      children(sel) {{
        const out = [];
        this.els.forEach(el => {{
          if (!el.children) return;
          Array.from(el.children).forEach(c => {{ if (!sel || matchesSafe(c, sel)) out.push(c); }});
        }});
        return new MoyuJq(out);
      }}
      parent(sel) {{
        const out = this.els.map(e => e.parentElement).filter(p => p && (!sel || matchesSafe(p, sel)));
        return new MoyuJq(Array.from(new Set(out)));
      }}
      parents(sel) {{
        const out = [];
        this.els.forEach(el => {{
          let p = el.parentElement;
          while (p) {{
            if (!sel || matchesSafe(p, sel)) out.push(p);
            p = p.parentElement;
          }}
        }});
        return new MoyuJq(Array.from(new Set(out)));
      }}
      closest(sel) {{
        const out = [];
        this.els.forEach(e => {{
          try {{ const c = e.closest ? e.closest(sel) : null; if (c) out.push(c); }} catch (_) {{}}
        }});
        return new MoyuJq(Array.from(new Set(out)));
      }}
      siblings(sel) {{
        const out = [];
        this.els.forEach(el => {{
          if (!el.parentElement) return;
          Array.from(el.parentElement.children).forEach(c => {{
            if (c !== el && (!sel || matchesSafe(c, sel))) out.push(c);
          }});
        }});
        return new MoyuJq(Array.from(new Set(out)));
      }}
      next(sel) {{
        const out = this.els.map(e => e.nextElementSibling).filter(n => n && (!sel || matchesSafe(n, sel)));
        return new MoyuJq(out);
      }}
      prev(sel) {{
        const out = this.els.map(e => e.previousElementSibling).filter(n => n && (!sel || matchesSafe(n, sel)));
        return new MoyuJq(out);
      }}
      filter(sel) {{
        if (typeof sel === 'function') return new MoyuJq(this.els.filter((el, i) => sel.call(el, i, el)));
        return new MoyuJq(this.els.filter(el => matchesSafe(el, sel)));
      }}
      not(sel) {{
        if (typeof sel === 'function') return new MoyuJq(this.els.filter((el, i) => !sel.call(el, i, el)));
        const excl = typeof sel === 'string' ? null : toElements(sel);
        return new MoyuJq(this.els.filter(el => excl ? !excl.includes(el) : !matchesSafe(el, sel)));
      }}
      has(sel) {{
        return new MoyuJq(this.els.filter(el => querySafe(el, sel).length > 0));
      }}
      index() {{
        const el = this.els[0];
        if (!el || !el.parentElement) return -1;
        return Array.from(el.parentElement.children).indexOf(el);
      }}
      is(sel) {{ return this.els.some(el => matchesSafe(el, sel)); }}
      html(val) {{
        if (val === undefined) return this.els[0]?.innerHTML ?? '';
        this.els.forEach(el => {{ el.innerHTML = String(val); }});
        return this;
      }}
      text(val) {{
        if (val === undefined) return this.els.map(e => e.textContent || '').join('');
        this.els.forEach(el => {{ el.textContent = String(val); }});
        return this;
      }}
      val(v) {{
        if (v === undefined) return this.els[0]?.value ?? '';
        this.els.forEach(el => {{ if ('value' in el) el.value = String(v); }});
        return this;
      }}
      attr(k, v) {{
        if (typeof k === 'object' && k !== null) {{
          Object.entries(k).forEach(([ak, av]) => this.attr(ak, av));
          return this;
        }}
        if (v === undefined) return this.els[0]?.getAttribute ? this.els[0].getAttribute(k) : undefined;
        this.els.forEach(el => {{ if (el.setAttribute) el.setAttribute(k, String(v)); }});
        return this;
      }}
      removeAttr(k) {{ this.els.forEach(el => el.removeAttribute && el.removeAttribute(k)); return this; }}
      prop(k, v) {{
        if (v === undefined) return this.els[0] ? this.els[0][k] : undefined;
        this.els.forEach(el => {{ el[k] = v; }});
        return this;
      }}
      data(k, v) {{
        if (k === undefined) return this.els[0]?.dataset ? Object.assign({{}}, this.els[0].dataset) : {{}};
        const camel = String(k).replace(/-([a-z])/g, (_, c) => c.toUpperCase());
        if (v === undefined) return this.els[0]?.dataset ? this.els[0].dataset[camel] : undefined;
        this.els.forEach(el => {{ if (el.dataset) el.dataset[camel] = String(v); }});
        return this;
      }}
      css(k, v) {{
        if (typeof k === 'object' && k !== null) {{
          Object.entries(k).forEach(([pk, pv]) => this.css(pk, pv));
          return this;
        }}
        if (v === undefined) return this.els[0] ? getComputedStyle(this.els[0])[k] : '';
        const valStr = typeof v === 'number' && !/^(opacity|z-index|zIndex|font-weight|fontWeight|line-height|lineHeight|flex|order|zoom)$/i.test(k) ? (v + 'px') : String(v);
        this.els.forEach(el => {{ if (el.style) el.style[k] = valStr; }});
        return this;
      }}
      offset(coords) {{
        const el = this.els[0];
        if (!coords) {{
          if (!el || !el.getBoundingClientRect) return {{ top: 0, left: 0 }};
          const r = el.getBoundingClientRect();
          return {{ top: r.top + window.scrollY, left: r.left + window.scrollX }};
        }}
        this.els.forEach(node => {{
          if (!node.style) return;
          if (coords.top !== undefined) node.style.top = coords.top + 'px';
          if (coords.left !== undefined) node.style.left = coords.left + 'px';
        }});
        return this;
      }}
      position() {{
        const el = this.els[0];
        if (!el) return {{ top: 0, left: 0 }};
        return {{ top: el.offsetTop || 0, left: el.offsetLeft || 0 }};
      }}
      width(v) {{
        if (v !== undefined) return this.css('width', v);
        const el = this.els[0];
        if (!el) return 0;
        if (el === window) return window.innerWidth;
        if (el === document) return document.documentElement.scrollWidth;
        return el.getBoundingClientRect ? el.getBoundingClientRect().width : 0;
      }}
      height(v) {{
        if (v !== undefined) return this.css('height', v);
        const el = this.els[0];
        if (!el) return 0;
        if (el === window) return window.innerHeight;
        if (el === document) return document.documentElement.scrollHeight;
        return el.getBoundingClientRect ? el.getBoundingClientRect().height : 0;
      }}
      outerWidth() {{ return this.width(); }}
      outerHeight() {{ return this.height(); }}
      innerWidth() {{ return this.width(); }}
      innerHeight() {{ return this.height(); }}
      scrollTop(v) {{
        const el = this.els[0];
        if (v === undefined) return el === window ? window.scrollY : (el ? el.scrollTop : 0);
        this.els.forEach(node => {{ if (node === window) window.scrollTo(window.scrollX, v); else node.scrollTop = v; }});
        return this;
      }}
      scrollLeft(v) {{
        const el = this.els[0];
        if (v === undefined) return el === window ? window.scrollX : (el ? el.scrollLeft : 0);
        this.els.forEach(node => {{ if (node === window) window.scrollTo(v, window.scrollY); else node.scrollLeft = v; }});
        return this;
      }}
      addClass(cls) {{
        const parts = String(cls || '').split(/\\s+/).filter(Boolean);
        this.els.forEach(el => el.classList && el.classList.add(...parts));
        return this;
      }}
      removeClass(cls) {{
        const parts = String(cls || '').split(/\\s+/).filter(Boolean);
        this.els.forEach(el => el.classList && el.classList.remove(...parts));
        return this;
      }}
      toggleClass(cls, force) {{
        const parts = String(cls || '').split(/\\s+/).filter(Boolean);
        this.els.forEach(el => el.classList && parts.forEach(c => el.classList.toggle(c, force)));
        return this;
      }}
      hasClass(cls) {{ return this.els.some(el => el.classList && el.classList.contains(cls)); }}
      show() {{ this.els.forEach(el => {{ if (el.style) el.style.display = el.dataset?.moyuOrigDisplay || ''; }}); return this; }}
      hide() {{
        this.els.forEach(el => {{
          if (!el.style) return;
          if (el.style.display && el.style.display !== 'none' && el.dataset) el.dataset.moyuOrigDisplay = el.style.display;
          el.style.display = 'none';
        }});
        return this;
      }}
      toggle(force) {{
        this.els.forEach(el => {{
          if (!el.style) return;
          const isHidden = getComputedStyle(el).display === 'none' || el.style.display === 'none';
          const showNow = force === undefined ? isHidden : Boolean(force);
          el.style.display = showNow ? (el.dataset?.moyuOrigDisplay || '') : 'none';
        }});
        return this;
      }}
      slideToggle(d, cb) {{ this.toggle(); if (typeof d === 'function') d(); if (typeof cb === 'function') cb(); return this; }}
      slideDown(d, cb) {{ this.show(); if (typeof d === 'function') d(); if (typeof cb === 'function') cb(); return this; }}
      slideUp(d, cb) {{ this.hide(); if (typeof d === 'function') d(); if (typeof cb === 'function') cb(); return this; }}
      fadeIn(d, cb) {{ this.show(); if (typeof d === 'function') d(); if (typeof cb === 'function') cb(); return this; }}
      fadeOut(d, cb) {{ this.hide(); if (typeof d === 'function') d(); if (typeof cb === 'function') cb(); return this; }}
      animate(props, dur, cb) {{ this.css(props); if (typeof dur === 'function') dur(); if (typeof cb === 'function') cb(); return this; }}
      stop() {{ return this; }}
      empty() {{ this.els.forEach(el => {{ el.innerHTML = ''; }}); return this; }}
      remove() {{ this.els.forEach(el => el.remove && el.remove()); return this; }}
      detach() {{ this.els.forEach(el => el.parentNode && el.parentNode.removeChild(el)); return this; }}
      replaceWith(content) {{
        const nodes = toElements(content);
        this.els.forEach((el, idx) => {{
          if (!el.parentNode) return;
          nodes.forEach(n => el.parentNode.insertBefore(idx === 0 ? n : n.cloneNode(true), el));
          el.remove();
        }});
        return this;
      }}
      wrap(htmlOrEl) {{
        this.els.forEach(el => {{
          const wrapper = toElements(htmlOrEl)[0];
          if (wrapper && el.parentNode) {{
            el.parentNode.insertBefore(wrapper, el);
            wrapper.appendChild(el);
          }}
        }});
        return this;
      }}
      clone() {{ return new MoyuJq(this.els.map(e => e.cloneNode(true))); }}
      append(...items) {{
        this.els.forEach((el, idx) => {{
          items.forEach(item => {{
            toElements(item).forEach(node => el.appendChild && el.appendChild(idx === 0 ? node : node.cloneNode(true)));
          }});
        }});
        return this;
      }}
      appendTo(target) {{
        const targets = toElements(target);
        targets.forEach((t, idx) => {{
          this.els.forEach(node => t.appendChild && t.appendChild(idx === 0 ? node : node.cloneNode(true)));
        }});
        return this;
      }}
      prepend(...items) {{
        this.els.forEach((el, idx) => {{
          items.forEach(item => {{
            toElements(item).reverse().forEach(node => el.insertBefore && el.insertBefore(idx === 0 ? node : node.cloneNode(true), el.firstChild));
          }});
        }});
        return this;
      }}
      prependTo(target) {{
        const targets = toElements(target);
        targets.forEach((t, idx) => {{
          [...this.els].reverse().forEach(node => t.insertBefore && t.insertBefore(idx === 0 ? node : node.cloneNode(true), t.firstChild));
        }});
        return this;
      }}
      after(...items) {{
        this.els.forEach(el => {{
          items.forEach(item => toElements(item).forEach(node => el.after && el.after(node)));
        }});
        return this;
      }}
      insertAfter(target) {{
        const targets = toElements(target);
        targets.forEach((t, idx) => {{
          this.els.forEach(node => t.after && t.after(idx === 0 ? node : node.cloneNode(true)));
        }});
        return this;
      }}
      before(...items) {{
        this.els.forEach(el => {{
          items.forEach(item => toElements(item).forEach(node => el.before && el.before(node)));
        }});
        return this;
      }}
      insertBefore(target) {{
        const targets = toElements(target);
        targets.forEach((t, idx) => {{
          this.els.forEach(node => t.before && t.before(idx === 0 ? node : node.cloneNode(true)));
        }});
        return this;
      }}
      on(events, selectorOrFn, maybeFn) {{
        const evList = String(events || '').split(/\\s+/).filter(Boolean);
        const delegated = typeof selectorOrFn === 'string' && typeof maybeFn === 'function';
        const handler = delegated ? maybeFn : selectorOrFn;
        if (typeof handler !== 'function') return this;
        this.els.forEach(el => {{
          el.__moyuHandlers = el.__moyuHandlers || [];
          evList.forEach(rawEv => {{
            const evName = rawEv.split('.')[0];
            const wrapped = (e) => {{
              if (!delegated) return handler.call(el, e);
              const matched = e.target?.closest ? e.target.closest(selectorOrFn) : null;
              if (matched && (el === document || el === window || (el.contains && el.contains(matched)))) return handler.call(matched, e);
            }};
            el.addEventListener && el.addEventListener(evName, wrapped);
            el.__moyuHandlers.push({{ rawEv, evName, handler, wrapped }});
          }});
        }});
        return this;
      }}
      off(events, handler) {{
        const evList = events ? String(events).split(/\\s+/).filter(Boolean) : null;
        this.els.forEach(el => {{
          if (!el.__moyuHandlers) return;
          el.__moyuHandlers = el.__moyuHandlers.filter(rec => {{
            const evMatch = !evList || evList.some(ev => rec.rawEv === ev || rec.evName === ev);
            const fnMatch = !handler || rec.handler === handler;
            if (evMatch && fnMatch) {{
              el.removeEventListener && el.removeEventListener(rec.evName, rec.wrapped);
              return false;
            }}
            return true;
          }});
        }});
        return this;
      }}
      one(events, fn) {{
        const onceFn = function(e) {{ $(this).off(events, onceFn); return fn.call(this, e); }};
        return this.on(events, onceFn);
      }}
      trigger(evName) {{
        const name = String(evName || '').split('.')[0];
        this.els.forEach(el => el.dispatchEvent && el.dispatchEvent(new Event(name, {{ bubbles: true, cancelable: true }})));
        return this;
      }}
      ready(fn) {{
        if (typeof fn === 'function') {{
          if (document.readyState !== 'loading') fn($);
          else document.addEventListener('DOMContentLoaded', () => fn($));
        }}
        return this;
      }}
      click(fn) {{ return fn ? this.on('click', fn) : this.trigger('click'); }}
      dblclick(fn) {{ return fn ? this.on('dblclick', fn) : this.trigger('dblclick'); }}
      change(fn) {{ return fn ? this.on('change', fn) : this.trigger('change'); }}
      input(fn) {{ return fn ? this.on('input', fn) : this.trigger('input'); }}
      submit(fn) {{ return fn ? this.on('submit', fn) : this.trigger('submit'); }}
      keydown(fn) {{ return fn ? this.on('keydown', fn) : this.trigger('keydown'); }}
      keyup(fn) {{ return fn ? this.on('keyup', fn) : this.trigger('keyup'); }}
      keypress(fn) {{ return fn ? this.on('keypress', fn) : this.trigger('keypress'); }}
      mousedown(fn) {{ return fn ? this.on('mousedown', fn) : this.trigger('mousedown'); }}
      mousemove(fn) {{ return fn ? this.on('mousemove', fn) : this.trigger('mousemove'); }}
      mouseup(fn) {{ return fn ? this.on('mouseup', fn) : this.trigger('mouseup'); }}
      touchstart(fn) {{ return fn ? this.on('touchstart', fn) : this.trigger('touchstart'); }}
      touchmove(fn) {{ return fn ? this.on('touchmove', fn) : this.trigger('touchmove'); }}
      touchend(fn) {{ return fn ? this.on('touchend', fn) : this.trigger('touchend'); }}
      hover(fnIn, fnOut) {{ if (fnIn) this.on('mouseenter', fnIn); if (fnOut) this.on('mouseleave', fnOut); return this; }}
      focus() {{ this.els[0]?.focus && this.els[0].focus(); return this; }}
      blur() {{ this.els[0]?.blur && this.els[0].blur(); return this; }}
    }}

    function $(sel, ctx) {{
      if (typeof sel === 'function') {{
        if (document.readyState !== 'loading') sel($);
        else document.addEventListener('DOMContentLoaded', () => sel($));
        return new MoyuJq([document]);
      }}
      return new MoyuJq(toElements(sel, ctx));
    }}
    $.fn = MoyuJq.prototype;
    $.extend = function(...args) {{
      let deep = false, idx = 0;
      if (typeof args[0] === 'boolean') {{ deep = args[0]; idx = 1; }}
      const target = args[idx] || {{}};
      for (let i = idx + 1; i < args.length; i++) {{
        const src = args[i];
        if (!src || typeof src !== 'object') continue;
        for (const [k, v] of Object.entries(src)) {{
          if (deep && v && typeof v === 'object' && !Array.isArray(v)) {{
            target[k] = $.extend(true, target[k] && typeof target[k] === 'object' ? target[k] : {{}}, v);
          }} else if (v !== undefined) {{
            target[k] = v;
          }}
        }}
      }}
      return target;
    }};
    $.each = (obj, fn) => {{
      if (Array.isArray(obj)) obj.forEach((v, i) => fn.call(v, i, v));
      else if (obj && typeof obj === 'object') Object.entries(obj).forEach(([k, v]) => fn.call(v, k, v));
      return obj;
    }};
    $.isArray = Array.isArray;
    $.trim = (s) => String(s || '').trim();
    $.parseHTML = (str) => toElements(String(str || ''));
    $.grep = (arr, fn) => (Array.isArray(arr) ? arr.filter((v, i) => fn(v, i)) : []);
    $.map = (arr, fn) => (Array.isArray(arr) ? arr.map((v, i) => fn(v, i)).filter(v => v != null) : []);
    $.get = (url) => attachJqPromise(fetch(url).then(r => r.text()));
    $.getJSON = (url) => attachJqPromise(fetch(url).then(r => r.json()));
    $.post = (url, data) => attachJqPromise(fetch(url, {{
      method: 'POST',
      headers: {{ 'Content-Type': 'application/json' }},
      body: typeof data === 'string' ? data : JSON.stringify(data || {{}}),
    }}).then(r => r.json().catch(() => r.text())));
    $.ajax = (opts) => attachJqPromise(fetch(opts.url, {{
      method: opts.type || opts.method || 'GET',
      headers: opts.headers || {{}},
      body: opts.data ? (typeof opts.data === 'string' ? opts.data : JSON.stringify(opts.data)) : undefined,
    }}).then(r => (opts.dataType === 'json' ? r.json() : r.text())));
    window.$ = window.jQuery = $;

    // 轻量 lodash 与 DOMPurify 兜底（防止常见社区扩展引用 _ 或 DOMPurify 报错）
    if (!window._) {{
      window._ = {{
        debounce(fn, wait = 250) {{ let t; return (...a) => {{ clearTimeout(t); t = setTimeout(() => fn(...a), wait); }}; }},
        throttle(fn, wait = 250) {{ let last = 0; return (...a) => {{ const now = Date.now(); if (now - last >= wait) {{ last = now; return fn(...a); }} }}; }},
        cloneDeep(v) {{ try {{ return structuredClone(v); }} catch (_) {{ return JSON.parse(JSON.stringify(v ?? null)); }} }},
        merge(t, ...s) {{ return $.extend(true, t || {{}}, ...s); }},
        isEqual(a, b) {{ try {{ return JSON.stringify(a) === JSON.stringify(b); }} catch (_) {{ return a === b; }} }},
        get(obj, path, def) {{
          const keys = Array.isArray(path) ? path : String(path || '').split('.').filter(Boolean);
          let cur = obj;
          for (const k of keys) {{ if (cur == null) return def; cur = cur[k]; }}
          return cur === undefined ? def : cur;
        }},
        set(obj, path, val) {{
          const keys = Array.isArray(path) ? path : String(path || '').split('.').filter(Boolean);
          let cur = obj;
          for (let i = 0; i < keys.length - 1; i++) {{
            if (!cur[keys[i]] || typeof cur[keys[i]] !== 'object') cur[keys[i]] = {{}};
            cur = cur[keys[i]];
          }}
          if (keys.length) cur[keys[keys.length - 1]] = val;
          return obj;
        }},
      }};
    }}
    if (!window.DOMPurify) {{
      window.DOMPurify = {{
        sanitize: (s) => String(s || '').replace(/<script\\b[^>]*>[\\s\\S]*?<\\/script>/gi, ''),
      }};
    }}

    // 2. Toast & Popup
    function showToast(msg, cls) {{
      const stack = document.getElementById('moyu_toast_stack');
      const el = document.createElement('div');
      el.className = 'moyu-toast ' + (cls || '');
      el.textContent = String(msg || '');
      stack.appendChild(el);
      setTimeout(() => el.remove(), 3200);
    }}
    window.toastr = {{
      success: (m) => showToast(m, 'success'),
      info: (m) => showToast(m, 'info'),
      warning: (m) => showToast(m, 'warning'),
      error: (m) => showToast(m, 'error'),
      clear: () => {{ const s = document.getElementById('moyu_toast_stack'); if (s) s.innerHTML = ''; }},
    }};

    // 3. SillyTavern Event Bus & Context
    const listeners = new Map();
    const eventSource = {{
      on(ev, fn) {{
        if (!listeners.has(ev)) listeners.set(ev, []);
        listeners.get(ev).push(fn);
      }},
      once(ev, fn) {{
        const wrap = (...args) => {{ eventSource.off(ev, wrap); return fn(...args); }};
        eventSource.on(ev, wrap);
      }},
      off(ev, fn) {{
        const arr = listeners.get(ev);
        if (!arr) return;
        listeners.set(ev, arr.filter(f => f !== fn));
      }},
      makeFirst(ev, fn) {{
        if (!listeners.has(ev)) listeners.set(ev, []);
        listeners.get(ev).unshift(fn);
      }},
      makeLast(ev, fn) {{ eventSource.on(ev, fn); }},
      async emit(ev, ...args) {{
        const arr = [...(listeners.get(ev) || [])];
        for (const fn of arr) {{
          try {{ await fn(...args); }} catch (err) {{ console.error('[MoyuST Event Error]', ev, err); }}
        }}
      }},
    }};

    const event_types = {{
      APP_READY: 'app_ready',
      EXTRAS_CONNECTED: 'extras_connected',
      CHAT_CHANGED: 'chat_id_changed',
      MESSAGE_SENT: 'message_sent',
      MESSAGE_RECEIVED: 'message_received',
      MESSAGE_EDITED: 'message_edited',
      MESSAGE_DELETED: 'message_deleted',
      MESSAGE_SWIPED: 'message_swiped',
      GENERATION_STARTED: 'generation_started',
      GENERATION_STOPPED: 'generation_stopped',
      GENERATION_ENDED: 'generation_ended',
      GENERATION_AFTER_COMMANDS: 'generation_after_commands',
      CHAT_COMPLETION_PROMPT_READY: 'chat_completion_prompt_ready',
      CHAT_COMPLETION_SETTINGS_READY: 'chat_completion_settings_ready',
      SETTINGS_LOADED: 'settings_loaded',
      SETTINGS_UPDATED: 'settings_updated',
      WORLDINFO_SETTINGS_UPDATED: 'worldinfo_settings_updated',
      CHARACTER_MESSAGE_RENDERED: 'character_message_rendered',
      USER_MESSAGE_RENDERED: 'user_message_rendered',
      GENERATE_BEFORE_COMBINE_PROMPTS: 'generate_before_combine_prompts',
      GENERATE_AFTER_COMBINE_PROMPTS: 'generate_after_combine_prompts',
      PRESET_CHANGED: 'preset_changed',
    }};

    const extension_settings = Object.assign({{}}, INITIAL.settings || {{}});
    const localPresets = Array.isArray(INITIAL.presets) ? INITIAL.presets : [];
    const presetState = {{
      activeId: INITIAL.activePresetId || (localPresets[0]?.id || ''),
      activeName: INITIAL.activePresetName || (localPresets[0]?.name || ''),
      list: localPresets,
    }};
    const oai_settings = {{
      openai_model: INITIAL.activeModel || '未配置模型',
      chat_completion_source: 'custom',
      temp_openai: 0.85,
      openai_max_tokens: 2048,
      preset_settings_openai: presetState.activeName,
      prompts: (localPresets.find(p => p.id === presetState.activeId)?.prompts) || [],
      prompt_order: [],
      reasoning_effort: (INITIAL.hooks?.requestOverrides?.reasoningEffort) || '',
      stream_openai: INITIAL.hooks?.requestOverrides?.stream !== false,
    }};
    const extension_prompts = {{}};
    const registeredMacros = Object.assign({{}}, INITIAL.hooks?.macros || {{}});
    const registeredCommands = [...(INITIAL.hooks?.slashCommands || [])];
    const localVariables = {{}};

    function syncModelDom(modelName) {{
      oai_settings.openai_model = modelName || '未配置模型';
      const bannerEl = document.getElementById('moyu_banner_model');
      if (bannerEl) bannerEl.textContent = oai_settings.openai_model;
      const sel = document.getElementById('model_openai_select');
      if (sel) {{
        sel.innerHTML = '';
        const opt = document.createElement('option');
        opt.value = oai_settings.openai_model;
        opt.textContent = oai_settings.openai_model;
        opt.selected = true;
        sel.appendChild(opt);
      }}
      const pSel = document.getElementById('settings_preset_openai');
      if (pSel) {{
        pSel.innerHTML = '';
        presetState.list.forEach(p => {{
          const opt = document.createElement('option');
          opt.value = p.name;
          opt.textContent = p.name;
          opt.selected = p.id === presetState.activeId || p.name === presetState.activeName;
          pSel.appendChild(opt);
        }});
      }}
    }}
    syncModelDom(INITIAL.activeModel);

    function notifyParent(type, payload) {{
      const msg = JSON.stringify({{ source: 'moyu_plugin_sandbox', pluginId: INITIAL.pluginId, type, payload }});
      try {{ window.parent && window.parent !== window && window.parent.postMessage(msg, '*'); }} catch (_) {{}}
      try {{ window.chrome?.webview?.postMessage && window.chrome.webview.postMessage(msg); }} catch (_) {{}}
      try {{ window.MoyuAndroidPluginBridge?.postMessage && window.MoyuAndroidPluginBridge.postMessage(msg); }} catch (_) {{}}
    }}

    async function persistState(body) {{
      const resp = await fetch('./state?stoken=' + encodeURIComponent(STOKEN), {{
        method: 'PUT',
        headers: {{ 'Content-Type': 'application/json', 'X-Plugin-Sandbox-Token': STOKEN }},
        body: JSON.stringify(body),
      }});
      const json = await resp.json().catch(() => ({{}}));
      notifyParent('state_synced', {{ ok: resp.ok }});
      return json;
    }}

    async function savePresetToServer(presetObj) {{
      if (!presetObj || !presetObj.id) return null;
      const resp = await fetch('./presets/' + encodeURIComponent(presetObj.id) + '?stoken=' + encodeURIComponent(STOKEN), {{
        method: 'PUT',
        headers: {{ 'Content-Type': 'application/json', 'X-Plugin-Sandbox-Token': STOKEN }},
        body: JSON.stringify({{
          name: presetObj.name,
          sampling: presetObj.sampling,
          prompts: presetObj.prompts,
        }}),
      }});
      const json = await resp.json().catch(() => ({{}}));
      if (json && json.preset) {{
        const idx = presetState.list.findIndex(p => p.id === json.preset.id);
        if (idx >= 0) presetState.list[idx] = json.preset;
        else presetState.list.unshift(json.preset);
        notifyParent('state_synced', {{ ok: true }});
      }}
      return json?.preset || null;
    }}

    let saveTimer = null;
    function saveSettingsDebounced() {{
      clearTimeout(saveTimer);
      saveTimer = setTimeout(() => {{
        persistState({{ settings: extension_settings, logMessage: '插件已保存扩展设置', logStage: 'settings' }}).catch(() => {{}});
      }}, 350);
    }}

    function syncPromptsToHooks() {{
      const injections = Object.entries(extension_prompts)
        .filter(([, v]) => v && String(v.value || '').trim())
        .map(([k, v]) => ({{
          id: 'st_prompt_' + k,
          name: 'ST 扩展注入: ' + k,
          position: v.position === 1 ? 'depth' : 'system_suffix',
          role: v.role === 1 ? 'user' : (v.role === 2 ? 'assistant' : 'system'),
          depth: Number(v.depth || 1),
          content: String(v.value || ''),
          enabled: true,
        }}));
      persistState({{
        hooks: {{ promptInjections: injections }},
        mergeHooks: true,
        logMessage: '已同步 ' + injections.length + ' 条扩展提示词注入',
        logStage: 'prompt_hook',
      }}).catch(() => {{}});
    }}

    const presetManagerShim = {{
      getSelectedPresetName: () => presetState.activeName,
      getPresetList: () => ({{
        presets: presetState.list.map(p => p.name),
        preset_names: Object.fromEntries(presetState.list.map((p, i) => [p.name, i])),
      }}),
      getCompletionPresetByName: (name) => {{
        const found = presetState.list.find(p => p.name === name) || presetState.list.find(p => p.id === presetState.activeId) || presetState.list[0];
        if (!found) return null;
        return Object.assign({{ name: found.name, prompts: found.prompts || [] }}, found.sampling || {{}});
      }},
      savePreset: async (name, data) => {{
        const found = presetState.list.find(p => p.name === name) || presetState.list.find(p => p.id === presetState.activeId);
        if (!found) return null;
        const nextPrompts = Array.isArray(data?.prompts) ? data.prompts : found.prompts;
        const nextSampling = Object.assign({{}}, found.sampling || {{}}, data?.sampling || {{}});
        return await savePresetToServer({{ id: found.id, name: name || found.name, prompts: nextPrompts, sampling: nextSampling }});
      }},
      selectPreset: (name) => {{
        const found = presetState.list.find(p => p.name === name);
        if (found) {{
          presetState.activeId = found.id;
          presetState.activeName = found.name;
          oai_settings.preset_settings_openai = found.name;
          oai_settings.prompts = found.prompts || [];
          syncModelDom(oai_settings.openai_model);
          eventSource.emit(event_types.PRESET_CHANGED, found.name);
        }}
      }},
    }};

    const stContext = {{
      eventSource,
      event_types,
      extensionSettings: extension_settings,
      saveSettingsDebounced,
      oai_settings,
      chat: INITIAL.chat || [],
      characters: INITIAL.characterName ? [{{ name: INITIAL.characterName, avatar: '' }}] : [],
      characterId: INITIAL.characterName ? 0 : undefined,
      name1: INITIAL.userName || '旅人',
      name2: INITIAL.characterName || '',
      chatId: INITIAL.characterId || '',
      chatMetadata: {{}},
      mainApi: 'openai',
      onlineStatus: 'online',
      getPresetManager: () => presetManagerShim,
      getCurrentChatId: () => INITIAL.characterId || '',
      getRequestHeaders: () => ({{ 'Content-Type': 'application/json', 'X-Plugin-Sandbox-Token': STOKEN }}),
      substituteParams: (str) => String(str || '')
        .replace(/\\{{\\{{user\\}}\\}}/gi, stContext.name1)
        .replace(/\\{{\\{{char\\}}\\}}/gi, stContext.name2),
      setExtensionPrompt: (key, value, position = 0, depth = 1, scan = false, role = 0) => {{
        extension_prompts[key] = {{ value, position, depth, scan, role }};
        syncPromptsToHooks();
      }},
      registerMacro: (key, valOrFn) => {{
        const resolved = typeof valOrFn === 'function' ? String(valOrFn() ?? '') : String(valOrFn ?? '');
        registeredMacros[key] = resolved;
        persistState({{ hooks: {{ macros: registeredMacros }}, mergeHooks: true }}).catch(() => {{}});
      }},
      registerSlashCommand: (name, cb, aliases, help) => {{
        const clean = '/' + String(name || '').replace(/^\\/+/, '');
        if (!registeredCommands.some(c => c.name === clean)) {{
          registeredCommands.push({{ name: clean, description: String(help || '扩展指令'), template: clean }});
          persistState({{ hooks: {{ slashCommands: registeredCommands }}, mergeHooks: true }}).catch(() => {{}});
        }}
      }},
      executeSlashCommandsWithOptions: async (cmd) => {{
        notifyParent('slash_command', {{ command: String(cmd || '') }});
        return {{ pipe: '' }};
      }},
      renderExtensionTemplateAsync: async (extPath, tplName) => {{
        const cleanName = String(tplName || '').endsWith('.html') ? tplName : (tplName + '.html');
        const url = './scripts/extensions/third-party/' + encodeURIComponent(PLUGIN_SLUG) + '/' + cleanName;
        const r = await fetch(url);
        return r.ok ? await r.text() : '';
      }},
      callGenericPopup: async (content, type) => {{
        return new Promise((resolve) => {{
          const wrap = document.createElement('div');
          wrap.className = 'moyu-popup-backdrop';
          const box = document.createElement('div');
          box.className = 'moyu-popup-box';
          if (typeof content === 'string') box.innerHTML = content;
          else if (content instanceof HTMLElement) box.appendChild(content);
          const btnBar = document.createElement('div');
          btnBar.style.cssText = 'display:flex;justify-content:flex-end;gap:8px;margin-top:14px;';
          const cancelBtn = document.createElement('button');
          cancelBtn.textContent = '关闭';
          cancelBtn.style.cssText = 'padding:6px 12px;border-radius:8px;border:1px solid rgba(255,255,255,0.2);background:transparent;color:inherit;cursor:pointer;';
          cancelBtn.onclick = () => {{ wrap.remove(); resolve(0); }};
          const okBtn = document.createElement('button');
          okBtn.textContent = '确定';
          okBtn.style.cssText = 'padding:6px 14px;border-radius:8px;border:none;background:#fb7299;color:#fff;cursor:pointer;';
          okBtn.onclick = () => {{ wrap.remove(); resolve(1); }};
          btnBar.appendChild(cancelBtn);
          btnBar.appendChild(okBtn);
          box.appendChild(btnBar);
          wrap.appendChild(box);
          document.body.appendChild(wrap);
        }});
      }},
    }};

    // 4. 酒馆助手 (TavernHelper / JS-Slash-Runner) 完整沙盒兼容桥（支持双马尾插件 / 泉此方 / Izumi 等全生态脚本）
    window.__MOYU_HOST_WINDOW__ = window;
    const scriptId = INITIAL.scriptId || INITIAL.pluginId || PLUGIN_SLUG;
    const scriptName = INITIAL.pluginName || PLUGIN_SLUG;
    let scriptButtonsState = Array.isArray(INITIAL.scriptButtons) ? INITIAL.scriptButtons.map(b => ({{ name: String(b.name || ''), visible: b.visible !== false }})).filter(b => b.name) : [];
    const worldbookNames = Array.isArray(INITIAL.worldbookNames) ? [...INITIAL.worldbookNames] : [];

    // 4.1 恢复与云端同步当前插件沙盒的 localStorage 配置（保障双马尾/泉此方等脚本设置跨刷新、跨端持久保留）
    const _lsPrefix = 'moyu_plg_ls_' + INITIAL.pluginId + '_';
    const _savedLs = (extension_settings && typeof extension_settings.__localStorage === 'object' && extension_settings.__localStorage) ? extension_settings.__localStorage : {{}};
    try {{
      Object.entries(_savedLs).forEach(([k, v]) => {{
        if (typeof k === 'string' && typeof v === 'string' && window.localStorage.getItem(k) === null) {{
          window.localStorage.setItem(k, v);
        }}
      }});
      const _origSetItem = Storage.prototype.setItem;
      const _origRemoveItem = Storage.prototype.removeItem;
      let _lsSyncTimer = null;
      const _scheduleLsSync = (key, val) => {{
        if (!key || key.startsWith(_lsPrefix)) return;
        if (!extension_settings.__localStorage || typeof extension_settings.__localStorage !== 'object') {{
          extension_settings.__localStorage = {{}};
        }}
        if (val === null) delete extension_settings.__localStorage[key];
        else if (String(val).length <= 120000) extension_settings.__localStorage[key] = String(val);
        clearTimeout(_lsSyncTimer);
        _lsSyncTimer = setTimeout(() => {{
          persistState({{ settings: extension_settings, logStage: 'storage', logMessage: '已持久化脚本本地设置' }}).catch(() => {{}});
        }}, 600);
      }};
      Storage.prototype.setItem = function(k, v) {{
        _origSetItem.call(this, k, v);
        if (this === window.localStorage) _scheduleLsSync(String(k), String(v));
      }};
      Storage.prototype.removeItem = function(k) {{
        _origRemoveItem.call(this, k);
        if (this === window.localStorage) _scheduleLsSync(String(k), null);
      }};
    }} catch (_) {{}}

    // 4.2 同步扩展数据变量（兼容酒馆助手 getVariables / replaceVariables / insertOrAssignVariables）
    Object.assign(localVariables, extension_settings || {{}});
    let _varSyncTimer = null;
    function scheduleVarPersist() {{
      clearTimeout(_varSyncTimer);
      _varSyncTimer = setTimeout(() => {{
        const merged = Object.assign({{}}, extension_settings, localVariables);
        persistState({{ settings: merged, logStage: 'variables', logMessage: '已保存酒馆助手脚本变量配置' }}).catch(() => {{}});
      }}, 450);
    }}

    function getButtonEventName(btnName) {{
      return 'script_button_' + scriptId + '_' + String(btnName || '');
    }}

    function renderScriptButtonsBar() {{
      const bar = document.getElementById('moyu_script_buttons_bar');
      if (!bar) return;
      bar.innerHTML = '';
      const visibleBtns = scriptButtonsState.filter(b => b && b.name && b.visible !== false);
      if (!visibleBtns.length) return;
      const label = document.createElement('span');
      label.textContent = '脚本快捷按钮：';
      bar.appendChild(label);
      visibleBtns.forEach(b => {{
        const btn = document.createElement('button');
        btn.type = 'button';
        btn.textContent = b.name;
        btn.onclick = async () => {{
          await eventSource.emit(getButtonEventName(b.name));
          await eventSource.emit(b.name);
        }};
        bar.appendChild(btn);
      }});
    }}
    renderScriptButtonsBar();

    const tavern_events = Object.assign({{}}, event_types, {{
      IFRAME_READY: 'iframe_ready',
    }});
    const iframe_events = {{
      MESSAGE_IFRAME_RENDER_STARTED: 'message_iframe_render_started',
      MESSAGE_IFRAME_RENDER_ENDED: 'message_iframe_render_ended',
      GENERATION_STARTED: event_types.GENERATION_STARTED,
      GENERATION_ENDED: event_types.GENERATION_ENDED,
    }};

    window.TavernHelper = {{
      getPresetNames: () => presetState.list.map(p => p.name),
      getLoadedPresetName: () => presetState.activeName,
      getPreset: (name = 'in_use') => {{
        const target = (!name || name === 'in_use')
          ? (presetState.list.find(p => p.id === presetState.activeId) || presetState.list[0])
          : presetState.list.find(p => p.name === name);
        if (!target) return null;
        return {{
          name: target.name,
          prompts: target.prompts || [],
          settings: target.sampling || {{}},
        }};
      }},
      replacePreset: async (name, preset) => {{
        const target = (!name || name === 'in_use')
          ? (presetState.list.find(p => p.id === presetState.activeId) || presetState.list[0])
          : presetState.list.find(p => p.name === name);
        if (!target) return false;
        const saved = await savePresetToServer({{
          id: target.id,
          name: target.name,
          prompts: Array.isArray(preset?.prompts) ? preset.prompts : target.prompts,
          sampling: Object.assign({{}}, target.sampling || {{}}, preset?.settings || preset?.sampling || {{}}),
        }});
        return Boolean(saved);
      }},
      setPreset: async (name, preset) => await window.TavernHelper.replacePreset(name, preset),
      updatePresetWith: async (name, updater) => {{
        const cur = window.TavernHelper.getPreset(name);
        if (!cur || typeof updater !== 'function') return cur;
        const next = await updater(cur);
        if (next) await window.TavernHelper.replacePreset(name, next);
        return next || cur;
      }},
      getWorldbookNames: () => [...worldbookNames],
      getCharWorldbookNames: () => ({{ primary: worldbookNames[0] || null, additional: worldbookNames.slice(1) }}),
      getWorldbook: async () => [],
      replaceWorldbook: async () => false,
      getChatMessages: () => (stContext.chat || []).map((m, i) => ({{
        message_id: i,
        name: m.name,
        role: m.is_user ? 'user' : 'assistant',
        message: m.mes || '',
      }})),
      setChatMessages: async () => {{}},
      createChatMessages: async () => {{}},
      deleteChatMessages: async () => {{}},
      getLastMessageId: () => Math.max(0, (stContext.chat || []).length - 1),
      getCurrentMessageId: () => Math.max(0, (stContext.chat || []).length - 1),
      getScriptId: () => scriptId,
      getScriptName: () => scriptName,
      getScriptButtons: () => scriptButtonsState.map(b => Object.assign({{}}, b)),
      replaceScriptButtons: (buttons) => {{
        if (Array.isArray(buttons)) {{
          scriptButtonsState = buttons
            .map(b => typeof b === 'string' ? ({{ name: b, visible: true }}) : ({{ name: String(b?.name || ''), visible: b?.visible !== false }}))
            .filter(b => b.name);
          renderScriptButtonsBar();
        }}
      }},
      appendInexistentScriptButtons: (buttons) => {{
        if (!Array.isArray(buttons)) return;
        const existing = new Set(scriptButtonsState.map(b => b.name));
        buttons.forEach(b => {{
          const name = typeof b === 'string' ? b : String(b?.name || '');
          if (name && !existing.has(name)) {{
            existing.add(name);
            scriptButtonsState.push({{ name, visible: b?.visible !== false }});
          }}
        }});
        renderScriptButtonsBar();
      }},
      getButtonEvent: (name) => getButtonEventName(name),
      triggerSlash: async (cmd) => {{
        notifyParent('slash_command', {{ command: String(cmd || '') }});
        return '';
      }},
      substitudeMacros: (s) => stContext.substituteParams(s),
      substituteMacros: (s) => stContext.substituteParams(s),
      formatAsTavernRegexedString: (s) => String(s || ''),
      getTavernRegexes: () => (INITIAL.hooks?.regexRules || []),
      replaceTavernRegexes: async (rules) => {{
        if (Array.isArray(rules)) {{
          await persistState({{ hooks: {{ regexRules: rules }}, mergeHooks: true, logStage: 'regex', logMessage: '脚本已同步正则规则' }});
        }}
      }},
      eventOn: (ev, fn) => {{ eventSource.on(ev, fn); return {{ stop: () => eventSource.off(ev, fn) }}; }},
      eventOnce: (ev, fn) => {{ eventSource.once(ev, fn); return {{ stop: () => eventSource.off(ev, fn) }}; }},
      eventOff: (ev, fn) => eventSource.off(ev, fn),
      eventMakeLast: (ev, fn) => {{ eventSource.makeLast(ev, fn); return {{ stop: () => eventSource.off(ev, fn) }}; }},
      eventMakeFirst: (ev, fn) => {{ eventSource.makeFirst(ev, fn); return {{ stop: () => eventSource.off(ev, fn) }}; }},
      eventRemoveListener: (ev, fn) => eventSource.off(ev, fn),
      eventClearAll: () => listeners.clear(),
      eventEmit: (ev, ...args) => eventSource.emit(ev, ...args),
      getVariables: () => Object.assign({{}}, localVariables),
      getAllVariables: () => Object.assign({{}}, localVariables),
      replaceVariables: (v) => {{
        Object.keys(localVariables).forEach(k => {{ if (k !== '__localStorage') delete localVariables[k]; }});
        Object.assign(localVariables, v || {{}});
        scheduleVarPersist();
      }},
      insertOrAssignVariables: (v) => {{
        Object.assign(localVariables, v || {{}});
        scheduleVarPersist();
      }},
      insertVariables: (v) => {{
        Object.entries(v || {{}}).forEach(([k, val]) => {{ if (!(k in localVariables)) localVariables[k] = val; }});
        scheduleVarPersist();
      }},
      deleteVariable: (path) => {{
        if (typeof path === 'string') delete localVariables[path];
        scheduleVarPersist();
      }},
      errorCatched: (fn) => (...args) => {{
        try {{ return fn(...args); }} catch (err) {{ console.error('[TavernHelper]', err); }}
      }},
      tavern_events,
      iframe_events,
      toastr: window.toastr,
    }};

    // 4.3 将酒馆助手常用 API 全部挂载到全局 window（兼容直接调用 eventOn / tavern_events / getVariables / getScriptButtons 的脚本）
    Object.assign(window, {{
      tavern_events,
      iframe_events,
      eventOn: window.TavernHelper.eventOn,
      eventOnce: window.TavernHelper.eventOnce,
      eventOff: window.TavernHelper.eventOff,
      eventEmit: window.TavernHelper.eventEmit,
      eventMakeLast: window.TavernHelper.eventMakeLast,
      eventMakeFirst: window.TavernHelper.eventMakeFirst,
      eventRemoveListener: window.TavernHelper.eventRemoveListener,
      eventClearAll: window.TavernHelper.eventClearAll,
      getVariables: window.TavernHelper.getVariables,
      getAllVariables: window.TavernHelper.getAllVariables,
      replaceVariables: window.TavernHelper.replaceVariables,
      insertOrAssignVariables: window.TavernHelper.insertOrAssignVariables,
      insertVariables: window.TavernHelper.insertVariables,
      deleteVariable: window.TavernHelper.deleteVariable,
      getChatMessages: window.TavernHelper.getChatMessages,
      setChatMessages: window.TavernHelper.setChatMessages,
      getLastMessageId: window.TavernHelper.getLastMessageId,
      getCurrentMessageId: window.TavernHelper.getCurrentMessageId,
      getScriptId: window.TavernHelper.getScriptId,
      getScriptName: window.TavernHelper.getScriptName,
      getScriptButtons: window.TavernHelper.getScriptButtons,
      replaceScriptButtons: window.TavernHelper.replaceScriptButtons,
      appendInexistentScriptButtons: window.TavernHelper.appendInexistentScriptButtons,
      getButtonEvent: window.TavernHelper.getButtonEvent,
      getPresetNames: window.TavernHelper.getPresetNames,
      getLoadedPresetName: window.TavernHelper.getLoadedPresetName,
      getPreset: window.TavernHelper.getPreset,
      setPreset: window.TavernHelper.setPreset,
      replacePreset: window.TavernHelper.replacePreset,
      updatePresetWith: window.TavernHelper.updatePresetWith,
      getWorldbookNames: window.TavernHelper.getWorldbookNames,
      getCharWorldbookNames: window.TavernHelper.getCharWorldbookNames,
      getWorldbook: window.TavernHelper.getWorldbook,
      triggerSlash: window.TavernHelper.triggerSlash,
      substitudeMacros: window.TavernHelper.substitudeMacros,
      substituteMacros: window.TavernHelper.substituteMacros,
      formatAsTavernRegexedString: window.TavernHelper.formatAsTavernRegexedString,
      getTavernRegexes: window.TavernHelper.getTavernRegexes,
      replaceTavernRegexes: window.TavernHelper.replaceTavernRegexes,
      errorCatched: window.TavernHelper.errorCatched,
    }});

    window.SillyTavern = {{ getContext: () => stContext }};
    window.__MOYU_ST_RUNTIME__ = {{
      stContext,
      eventSource,
      event_types,
      extension_settings,
      oai_settings,
      extension_prompts,
      presetManagerShim,
      saveSettingsDebounced,
    }};
    window.MoyuPluginBridge = {{
      async refreshContext() {{
        const q = INITIAL.characterId ? ('&characterId=' + encodeURIComponent(INITIAL.characterId)) : '';
        const resp = await fetch('./state?stoken=' + encodeURIComponent(STOKEN) + q);
        const fresh = await resp.json();
        syncModelDom(fresh.activeModel);
        stContext.name1 = fresh.userName || stContext.name1;
        stContext.name2 = fresh.characterName || stContext.name2;
        stContext.chat = fresh.chat || [];
        if (Array.isArray(fresh.presets)) {{
          presetState.list = fresh.presets;
          presetState.activeId = fresh.activePresetId || presetState.activeId;
          presetState.activeName = fresh.activePresetName || presetState.activeName;
        }}
        await eventSource.emit(event_types.SETTINGS_UPDATED, fresh);
        return fresh;
      }},
      async syncRuntimeHooks(hooksPatch, merge = true) {{
        return await persistState({{
          hooks: hooksPatch,
          mergeHooks: merge,
          logMessage: '沙盒扩展已同步运行时规则至酒馆引擎',
          logStage: 'bridge',
        }});
      }},
      async saveSettings() {{
        return await persistState({{ settings: extension_settings }});
      }},
      async log(level, stage, message) {{
        return await persistState({{ logLevel: level, logStage: stage, logMessage: message }});
      }},
    }};

    // 5. 自动检测并护航脚本自带的悬浮按钮 / 浮窗面板（防止定位跑出视口或初始隐藏找不到入口）
    const _detectedFloats = new WeakSet();
    function inspectFloatingWidgets() {{
      const helper = document.getElementById('moyu_float_helper');
      if (!helper) return;
      const bodyChildren = Array.from(document.body.children).filter(el => {{
        if (!el || el.nodeType !== 1) return false;
        const id = el.id || '';
        return !['moyu_script_buttons_bar','moyu_float_helper','top-bar','top-settings-holder','extensionsMenu','extensions_settings','extensions_settings2','qr--bar','nonQRFormItems','send_form','form_sheld','sheld','chat','right-nav-panel','left-nav-panel','moyu_toast_stack','moyu_hidden_st_inputs'].includes(id)
          && !el.classList.contains('moyu-sandbox-banner')
          && !el.classList.contains('moyu-popup-backdrop')
          && el.tagName !== 'SCRIPT' && el.tagName !== 'STYLE' && el.tagName !== 'LINK';
      }});

      let foundFixedTrigger = null;
      let foundHiddenModal = null;
      for (const el of bodyChildren) {{
        const cs = getComputedStyle(el);
        if (cs.position === 'fixed') {{
          // 约束过宽/过高的浮窗，确保完整落在当前沙盒视口内可滚可点
          el.style.maxWidth = 'calc(100vw - 16px)';
          el.style.maxHeight = 'calc(100vh - 16px)';
          const r = el.getBoundingClientRect();
          if (r.width > 0 && r.height > 0 && r.width <= 180 && r.height <= 90) {{
            foundFixedTrigger = el;
          }}
          if (cs.display === 'none') {{
            foundHiddenModal = el;
          }}
        }} else if (cs.display === 'none' && el.innerHTML && el.innerHTML.length > 80) {{
          foundHiddenModal = el;
        }}
        if (!_detectedFloats.has(el)) {{
          _detectedFloats.add(el);
          notifyParent('floating_widget_detected', {{ tag: el.tagName, id: el.id || '' }});
        }}
      }}

      const settingsEmpty = !document.getElementById('extensions_settings')?.children.length
        && !document.getElementById('extensions_settings2')?.children.length;
      if (settingsEmpty && (foundFixedTrigger || foundHiddenModal) && !helper.dataset.mounted) {{
        helper.dataset.mounted = '1';
        const tip = document.createElement('span');
        tip.textContent = '已识别脚本自带浮窗控件：';
        const btn = document.createElement('button');
        btn.type = 'button';
        btn.textContent = '展开 / 切换脚本浮窗';
        btn.onclick = () => {{
          if (foundFixedTrigger && typeof foundFixedTrigger.click === 'function') {{
            foundFixedTrigger.click();
          }} else if (foundHiddenModal) {{
            const isHidden = getComputedStyle(foundHiddenModal).display === 'none';
            foundHiddenModal.style.display = isHidden ? 'block' : 'none';
          }}
        }};
        helper.appendChild(tip);
        helper.appendChild(btn);
      }}
    }}

    const _mo = new MutationObserver(() => {{ setTimeout(inspectFloatingWidgets, 80); }});
    _mo.observe(document.body, {{ childList: true, subtree: false }});

    window.addEventListener('error', (ev) => {{
      const msg = '沙盒脚本异常：' + (ev.message || 'Unknown error');
      showToast(msg, 'error');
      persistState({{ logLevel: 'error', logStage: 'js_error', logMessage: msg }}).catch(() => {{}});
    }});
    window.addEventListener('unhandledrejection', (ev) => {{
      const reason = ev.reason ? (ev.reason.message || String(ev.reason)) : 'Promise rejected';
      const msg = '沙盒异步异常：' + reason;
      persistState({{ logLevel: 'error', logStage: 'js_error', logMessage: msg }}).catch(() => {{}});
    }});

    window.addEventListener('load', () => {{
      eventSource.emit(event_types.SETTINGS_LOADED, extension_settings);
      eventSource.emit(event_types.APP_READY);
      setTimeout(inspectFloatingWidgets, 260);
    }});
  }})();
  </script>
  {js_tag}
</body>
</html>"""


_VIRTUAL_SCRIPT_JS = """const rt = window.__MOYU_ST_RUNTIME__;
export const eventSource = rt.eventSource;
export const event_types = rt.event_types;
export const saveSettingsDebounced = rt.saveSettingsDebounced;
export const saveSettings = rt.saveSettingsDebounced;
export const extension_prompts = rt.extension_prompts;
export const extension_prompt_types = { NONE: -1, IN_PROMPT: 0, IN_CHAT: 1, BEFORE_PROMPT: 2 };
export const extension_prompt_roles = { SYSTEM: 0, USER: 1, ASSISTANT: 2 };
export const setExtensionPrompt = rt.stContext.setExtensionPrompt;
export const getRequestHeaders = rt.stContext.getRequestHeaders;
export const substituteParams = rt.stContext.substituteParams;
export const substituteParamsExtended = rt.stContext.substituteParams;
export const chat = rt.stContext.chat;
export const characters = rt.stContext.characters;
export const this_chid = rt.stContext.characterId;
export const name1 = rt.stContext.name1;
export const name2 = rt.stContext.name2;
export const chat_metadata = rt.stContext.chatMetadata;
export const main_api = 'openai';
export const online_status = 'online';
export const max_context = 128000;
export const amount_gen = 2048;
export const is_send_press = false;
export const streamingProcessor = null;
export const system_message_types = { GENERIC: 'generic', NARRATOR: 'narrator' };
export const getCurrentChatId = rt.stContext.getCurrentChatId;
export const reloadCurrentChat = async () => {};
export const saveChatConditional = async () => {};
export const saveChatDebounced = async () => {};
export const saveChat = async () => {};
export const addOneMessage = () => {};
export const updateMessageBlock = () => {};
export const printMessages = async () => {};
export const messageFormatting = (s) => String(s || '');
export const sendMessageAsUser = async (text) => rt.stContext.executeSlashCommandsWithOptions('/send ' + String(text || ''));
export const Generate = async () => {};
export const generateQuietPrompt = async () => '';
export const generateRaw = async () => '';
export const callPopup = rt.stContext.callGenericPopup;
export const getSlideToggleOptions = () => ({ duration: 150 });
export const setActiveCharacter = () => {};
export const setActiveGroup = () => {};
export const getStatus = () => 'online';
export const token = '';
export default rt.stContext;
"""

_VIRTUAL_EXTENSIONS_JS = """const rt = window.__MOYU_ST_RUNTIME__;
export const extension_settings = rt.extension_settings;
export const extensionTypes = { SYSTEM: 'system', GLOBAL: 'global', LOCAL: 'local' };
export const extension_types = extensionTypes;
export const getContext = () => rt.stContext;
export const renderExtensionTemplateAsync = rt.stContext.renderExtensionTemplateAsync;
export const renderExtensionTemplate = rt.stContext.renderExtensionTemplateAsync;
export const saveMetadataDebounced = rt.saveSettingsDebounced;
export const writeExtensionField = async () => {};
export const loadExtensionSettings = async () => rt.extension_settings;
export const getExtensionDirectory = (name) => 'scripts/extensions/third-party/' + String(name || '');
export const extensionNames = [];
export const modules = [];
export const getApiUrl = () => '';
export const doExtrasFetch = async () => ({ ok: false });
export const enableExtension = async () => {};
export const disableExtension = async () => {};
export const updateExtensionStatus = () => {};
export class ModuleWorkerWrapper {
  constructor(fn) { this.fn = fn; }
  async update(...args) { return this.fn ? await this.fn(...args) : undefined; }
}
export default { extension_settings, extensionTypes, getContext, renderExtensionTemplateAsync };
"""

_VIRTUAL_OPENAI_JS = """const rt = window.__MOYU_ST_RUNTIME__;
export const oai_settings = rt.oai_settings;
export const openai_settings = [rt.oai_settings];
export const chat_completion_sources = {
  OPENAI: 'openai', CLAUDE: 'claude', OPENROUTER: 'openrouter',
  MAKERSUITE: 'makersuite', VERTEXAI: 'vertexai', CUSTOM: 'custom', DEEPSEEK: 'deepseek',
};
export const openai_setting_names = {};
export const getChatCompletionModel = () => rt.oai_settings.openai_model;
export const promptManager = {
  getPromptCollection: () => rt.oai_settings.prompts || [],
  render: () => {},
};
export const getPromptManager = () => promptManager;
export class PromptManager {}
export const setupChatCompletionConfirmations = () => {};
export const oai_preset_requires_key = false;
"""

_VIRTUAL_PRESET_MANAGER_JS = """const rt = window.__MOYU_ST_RUNTIME__;
export const getPresetManager = () => rt.presetManagerShim;
export class PresetManager {
  constructor() { Object.assign(this, rt.presetManagerShim); }
}
export default getPresetManager;
"""

_VIRTUAL_POPUP_JS = """const rt = window.__MOYU_ST_RUNTIME__;
export const POPUP_TYPE = { TEXT: 1, CONFIRM: 2, INPUT: 3, DISPLAY: 4 };
export const POPUP_RESULT = { AFFIRMATIVE: 1, NEGATIVE: 0, CANCELLED: null };
export const callGenericPopup = rt.stContext.callGenericPopup;
export class Popup {
  constructor(content, type, inputValue = '', options = {}) {
    this.content = content; this.type = type; this.inputValue = inputValue; this.options = options;
  }
  async show() { return await callGenericPopup(this.content, this.type); }
}
"""

_VIRTUAL_UTILS_JS = """export function debounce(fn, wait = 250) {
  let t; return (...args) => { clearTimeout(t); t = setTimeout(() => fn(...args), wait); };
}
export function throttle(fn, wait = 250) {
  let last = 0; return (...args) => { const now = Date.now(); if (now - last >= wait) { last = now; return fn(...args); } };
}
export const delay = (ms) => new Promise(r => setTimeout(r, ms));
export const uuidv4 = () => (crypto.randomUUID ? crypto.randomUUID() : String(Date.now()) + Math.random().toString(16).slice(2));
export const escapeHtml = (s) => String(s || '').replace(/[&<>"']/g, m => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[m]));
export const escapeRegex = (s) => String(s || '').replace(/[.*+?^${}()|[\\]\\\\]/g, '\\\\$&');
export const isTrueBoolean = (v) => v === true || String(v).toLowerCase() === 'true';
export const equalsIgnoreCaseAndAccents = (a, b) => String(a || '').toLowerCase() === String(b || '').toLowerCase();
export const getStringHash = (s) => { let h = 0; for (const c of String(s || '')) h = ((h << 5) - h + c.charCodeAt(0)) | 0; return h; };
export const copyText = async (t) => { try { await navigator.clipboard.writeText(String(t || '')); } catch (_) {} };
export const onlyUnique = (v, i, a) => a.indexOf(v) === i;
export const isMobile = () => window.innerWidth <= 768;
export const resetScrollHeight = () => {};
export const getSortableDelay = () => 150;
export const flashHighlight = () => {};
export const waitUntilCondition = async (cond, timeout = 3000, step = 50) => {
  const start = Date.now();
  while (Date.now() - start < timeout) { if (cond()) return true; await delay(step); }
  return false;
};
export const download = (content, fileName, contentType = 'application/json') => {
  try {
    const blob = new Blob([content], { type: contentType });
    const a = document.createElement('a');
    a.href = URL.createObjectURL(blob);
    a.download = fileName || 'export.json';
    a.click();
    setTimeout(() => URL.revokeObjectURL(a.href), 2000);
  } catch (_) {}
};
export const getFileText = (file) => new Promise((res, rej) => {
  const r = new FileReader(); r.onload = () => res(String(r.result || '')); r.onerror = rej; r.readAsText(file);
});
export const parseJsonFile = async (file) => JSON.parse(await getFileText(file));
export const getBase64Async = (file) => new Promise((res, rej) => {
  const r = new FileReader(); r.onload = () => res(String(r.result || '')); r.onerror = rej; r.readAsDataURL(file);
});
export const timestampToMoment = (ts) => ({ format: () => new Date(ts || Date.now()).toLocaleString() });
export const extractAllWords = (s) => String(s || '').split(/\\s+/).filter(Boolean);
export const trimToEndSentence = (s) => String(s || '');
export const trimToStartSentence = (s) => String(s || '');
export const getCharaFilename = () => '';
"""

_VIRTUAL_MACROS_JS = """const rt = window.__MOYU_ST_RUNTIME__;
export const MacrosParser = {
  registerMacro: rt.stContext.registerMacro,
  unregisterMacro: () => {},
};
export default MacrosParser;
"""

_VIRTUAL_SLASH_COMMANDS_JS = """const rt = window.__MOYU_ST_RUNTIME__;
export const ARGUMENT_TYPE = { STRING: 'string', NUMBER: 'number', BOOLEAN: 'boolean', LIST: 'list' };
export class SlashCommandArgument { static fromProps(p) { return p || {}; } }
export class SlashCommandNamedArgument { static fromProps(p) { return p || {}; } }
export class SlashCommandEnumValue { constructor(v, d) { this.value = v; this.description = d; } }
export class SlashCommand {
  static fromProps(p) { return p || {}; }
}
export const SlashCommandParser = {
  addCommandObject(cmd) {
    if (cmd && cmd.name) {
      rt.stContext.registerSlashCommand(cmd.name, cmd.callback, cmd.aliases, cmd.helpString || cmd.returns);
    }
  },
};
export const registerSlashCommand = rt.stContext.registerSlashCommand;
export const executeSlashCommands = rt.stContext.executeSlashCommandsWithOptions;
export const executeSlashCommandsWithOptions = rt.stContext.executeSlashCommandsWithOptions;
"""

_VIRTUAL_WORLD_INFO_JS = """export const world_info = {};
export const world_names = [];
export const selected_world_info = [];
export const world_info_logic = { AND_ANY: 0, NOT_ALL: 1, NOT_ANY: 2, AND_ALL: 3 };
export const world_info_position = { before: 0, after: 1, ANTop: 2, ANBottom: 3, atDepth: 4 };
export const loadWorldInfo = async () => ({ entries: {} });
export const saveWorldInfo = async () => {};
export const getWorldInfoPrompt = async () => ({ worldInfoBefore: '', worldInfoAfter: '' });
export const createNewWorldInfo = async () => true;
export default world_info;
"""

_VIRTUAL_I18N_JS = """export const t = (strings, ...vals) => {
  if (typeof strings === 'string') return strings;
  return Array.isArray(strings) ? strings.reduce((acc, s, i) => acc + s + (vals[i] ?? ''), '') : '';
};
export const translate = (s) => String(s || '');
export const getCurrentLocale = () => 'zh-CN';
export default { t, translate, getCurrentLocale };
"""

_VIRTUAL_VARIABLES_JS = """const _local = {}; const _global = {};
export const variables = _local;
export const getLocalVariable = (k) => _local[k];
export const setLocalVariable = (k, v) => { _local[k] = v; };
export const getGlobalVariable = (k) => _global[k];
export const setGlobalVariable = (k, v) => { _global[k] = v; };
export default _local;
"""

_VIRTUAL_EMPTY_JS = (
    "export default {};\n"
    "export const power_user = { theme: 'dark', fast_ui_mode: false };\n"
    "export const applyPowerUserSettings = () => {};\n"
    "export const context = {};\n"
    "export const instruct = {};\n"
    "export const sysprompt = {};\n"
    "export const world_info = {};\n"
    "export const textgenerationwebui_settings = {};\n"
    "export const renderTemplateAsync = async () => '';\n"
    "export const renderTemplate = () => '';\n"
    "export const getRegexedString = (s) => String(s || '');\n"
    "export const regex_placement = { MD_DISPLAY: 0, USER_INPUT: 1, AI_OUTPUT: 2, SLASH_COMMAND: 3, WORLD_INFO: 5, REASONING: 6 };\n"
)


@router.get("/sandbox/{plugin_id}/lib/{lib_path:path}")
def serve_sandbox_virtual_lib(
    plugin_id: str,
    lib_path: str,
    stoken: Optional[str] = Query(default=None),
    x_plugin_sandbox_token: Optional[str] = Header(default=None, alias="X-Plugin-Sandbox-Token"),
    moyu_plg_stoken: Optional[str] = Cookie(default=None, alias=_SANDBOX_COOKIE_NAME),
    db: Session = Depends(get_db),
):
    """兼容插件按相对路径导入 ../../../../lib/lodash.min.js 或 purify.min.js。"""
    _require_sandbox_plugin(
        db,
        plugin_id,
        stoken_query=stoken,
        stoken_header=x_plugin_sandbox_token,
        stoken_cookie=moyu_plg_stoken,
    )
    low = (lib_path or "").lower()
    if "lodash" in low:
        return Response(
            content="const _l = window._ || {}; export default _l; export const debounce = _l.debounce; export const throttle = _l.throttle; export const cloneDeep = _l.cloneDeep; export const merge = _l.merge; export const isEqual = _l.isEqual; export const get = _l.get; export const set = _l.set;\n",
            media_type="application/javascript; charset=utf-8",
            headers={"Cache-Control": "no-store"},
        )
    if "purify" in low:
        return Response(
            content="const DP = window.DOMPurify || { sanitize: (h) => String(h || '') }; export default DP; export const sanitize = DP.sanitize;\n",
            media_type="application/javascript; charset=utf-8",
            headers={"Cache-Control": "no-store"},
        )
    return Response(
        content="export default {};\n",
        media_type="application/javascript; charset=utf-8",
        headers={"Cache-Control": "no-store"},
    )


@router.get("/sandbox/{plugin_id}/presets")
def sandbox_list_presets(
    plugin_id: str,
    stoken: Optional[str] = Query(default=None),
    x_plugin_sandbox_token: Optional[str] = Header(default=None, alias="X-Plugin-Sandbox-Token"),
    moyu_plg_stoken: Optional[str] = Cookie(default=None, alias=_SANDBOX_COOKIE_NAME),
    db: Session = Depends(get_db),
):
    plugin, user, _ = _require_sandbox_plugin(
        db,
        plugin_id,
        stoken_query=stoken,
        stoken_header=x_plugin_sandbox_token,
        stoken_cookie=moyu_plg_stoken,
    )
    payload = _build_sandbox_state_payload(db, plugin, user)
    return {"presets": payload["presets"], "activePresetId": payload["activePresetId"]}


@router.put("/sandbox/{plugin_id}/presets/{preset_id}")
def sandbox_update_preset(
    plugin_id: str,
    preset_id: str,
    req: SandboxPresetUpdateRequest,
    stoken: Optional[str] = Query(default=None),
    x_plugin_sandbox_token: Optional[str] = Header(default=None, alias="X-Plugin-Sandbox-Token"),
    moyu_plg_stoken: Optional[str] = Cookie(default=None, alias=_SANDBOX_COOKIE_NAME),
    db: Session = Depends(get_db),
):
    """允许沙盒内预设类插件（如泉此方 / Izumi）安全读写当前用户自己的预设（官方预设自动克隆副本）。"""
    plugin, user, _ = _require_sandbox_plugin(
        db,
        plugin_id,
        stoken_query=stoken,
        stoken_header=x_plugin_sandbox_token,
        stoken_cookie=moyu_plg_stoken,
    )
    entity = db.get(PromptPreset, preset_id)
    if entity is None or (not entity.is_official and entity.owner_id != user.id):
        raise HTTPException(status_code=404, detail="预设不存在")

    if entity.is_official:
        target = PromptPreset(
            owner_id=user.id,
            name=(req.name or f"{entity.name}（插件微调）").strip()[:100],
            description=entity.description or "",
            sampling_json=json.dumps(
                normalize_sampling(req.sampling)
                if req.sampling is not None
                else normalize_sampling(json.loads(entity.sampling_json or "{}")),
                ensure_ascii=False,
            ),
            prompts_json=json.dumps(
                normalize_sandbox_st_prompts(req.prompts)
                if req.prompts is not None
                else normalize_prompts(json.loads(entity.prompts_json or "[]")),
                ensure_ascii=False,
            ),
            is_official=False,
        )
        db.add(target)
    else:
        target = entity
        if req.name and req.name.strip():
            target.name = req.name.strip()[:100]
        if req.sampling is not None:
            new_samp = dict(req.sampling)
            if "regex_scripts" not in new_samp:
                try:
                    old_rx = json.loads(target.sampling_json or "{}").get("regex_scripts")
                except Exception:
                    old_rx = None
                if old_rx:
                    new_samp["regex_scripts"] = old_rx
            target.sampling_json = json.dumps(normalize_sampling(new_samp), ensure_ascii=False)
        if req.prompts is not None:
            target.prompts_json = json.dumps(normalize_sandbox_st_prompts(req.prompts), ensure_ascii=False)
        target.updated_at = datetime.now(timezone.utc)

    plugin.logs_json = append_plugin_log_entry(
        plugin.logs_json,
        stage="preset_sync",
        message=f"沙盒脚本已同步预设「{target.name}」",
    )
    db.commit()
    db.refresh(target)
    return {
        "preset": {
            "id": target.id,
            "name": target.name,
            "isOfficial": bool(target.is_official),
            "sampling": normalize_sampling(json.loads(target.sampling_json or "{}")),
            "prompts": normalize_prompts(json.loads(target.prompts_json or "[]")),
        }
    }


@router.get("/sandbox/{plugin_id}/host.html")
def serve_plugin_sandbox_host(
    plugin_id: str,
    characterId: str = Query(default=""),
    theme: str = Query(default="dark"),
    floating: int = Query(default=0),
    stoken: Optional[str] = Query(default=None),
    x_plugin_sandbox_token: Optional[str] = Header(default=None, alias="X-Plugin-Sandbox-Token"),
    moyu_plg_stoken: Optional[str] = Cookie(default=None, alias=_SANDBOX_COOKIE_NAME),
    db: Session = Depends(get_db),
):
    plugin, user, resolved_token = _require_sandbox_plugin(
        db,
        plugin_id,
        stoken_query=stoken,
        stoken_header=x_plugin_sandbox_token,
        stoken_cookie=moyu_plg_stoken,
    )
    initial_state = _build_sandbox_state_payload(db, plugin, user, character_id=characterId)
    html_body = _render_sandbox_host_html(
        plugin=plugin,
        initial_state=initial_state,
        stoken=resolved_token,
        theme=theme,
        floating=bool(floating),
    )
    resp = HTMLResponse(content=html_body, headers={"Cache-Control": "no-store"})
    resp.set_cookie(
        key=_SANDBOX_COOKIE_NAME,
        value=resolved_token,
        max_age=360 * 60,
        path=f"/api/plugins/sandbox/{plugin_id}/",
        httponly=True,
        samesite="lax",
    )
    return resp


@router.get("/sandbox/{plugin_id}/script.js")
def serve_virtual_st_script_js(
    plugin_id: str,
    stoken: Optional[str] = Query(default=None),
    x_plugin_sandbox_token: Optional[str] = Header(default=None, alias="X-Plugin-Sandbox-Token"),
    moyu_plg_stoken: Optional[str] = Cookie(default=None, alias=_SANDBOX_COOKIE_NAME),
    db: Session = Depends(get_db),
):
    _require_sandbox_plugin(
        db,
        plugin_id,
        stoken_query=stoken,
        stoken_header=x_plugin_sandbox_token,
        stoken_cookie=moyu_plg_stoken,
    )
    return Response(
        content=_VIRTUAL_SCRIPT_JS,
        media_type="application/javascript; charset=utf-8",
        headers={"Cache-Control": "no-store"},
    )


@router.get("/sandbox/{plugin_id}/scripts/{module_path:path}")
def serve_sandbox_scripts_and_assets(
    plugin_id: str,
    module_path: str,
    stoken: Optional[str] = Query(default=None),
    x_plugin_sandbox_token: Optional[str] = Header(default=None, alias="X-Plugin-Sandbox-Token"),
    moyu_plg_stoken: Optional[str] = Cookie(default=None, alias=_SANDBOX_COOKIE_NAME),
    db: Session = Depends(get_db),
):
    plugin, _, _ = _require_sandbox_plugin(
        db,
        plugin_id,
        stoken_query=stoken,
        stoken_header=x_plugin_sandbox_token,
        stoken_cookie=moyu_plg_stoken,
    )
    clean_path = (module_path or "").replace("\\", "/").lstrip("/")

    # 1. 插件自身静态文件（位于 scripts/extensions/third-party/{slug}/...）
    tp_prefix = "extensions/third-party/"
    if clean_path.startswith(tp_prefix):
        rest = clean_path[len(tp_prefix) :]
        _, _, rel_file = rest.partition("/")
        if not rel_file or ".." in Path(rel_file).parts:
            raise HTTPException(status_code=404, detail="插件资源不存在")
        base_dir = _plugin_storage_path(plugin)
        if base_dir is None:
            raise HTTPException(status_code=404, detail="插件目录不存在")
        target = (base_dir / rel_file).resolve()
        if not str(target).startswith(str(base_dir.resolve())) or not target.is_file():
            raise HTTPException(status_code=404, detail="插件资源不存在")
        mime, _ = mimetypes.guess_type(str(target))
        raw_bytes = target.read_bytes()
        if target.suffix.lower() in (".js", ".mjs"):
            mime = "application/javascript; charset=utf-8"
            # 1) 重写根路径导入的 SillyTavern 核心模块为沙盒绝对路径
            # 2) 将脚本对 window.parent / window.top / parent.SillyTavern 等酒馆宿主引用安全指向沙盒宿主窗口，
            #    避免在 Flutter Web iframe 下尝试访问外层 Flutter SPA 导致面板挂载失败或跨域异常
            try:
                js_text = raw_bytes.decode("utf-8-sig")
                rewritten = _ABS_ST_IMPORT_RE.sub(
                    lambda m: f"{m.group(1)}/api/plugins/sandbox/{plugin.id}/{m.group(2)}{m.group(3)}",
                    js_text,
                )
                rewritten = _PARENT_HOST_PROP_RE.sub("window.__MOYU_HOST_WINDOW__", rewritten)
                rewritten = _BARE_PARENT_ST_RE.sub(r"window.__MOYU_HOST_WINDOW__.\1", rewritten)
                raw_bytes = rewritten.encode("utf-8")
            except Exception:
                pass
        elif target.suffix.lower() == ".css":
            mime = "text/css; charset=utf-8"
        elif target.suffix.lower() == ".html":
            mime = "text/html; charset=utf-8"
        elif not mime:
            mime = "application/octet-stream"
        return Response(
            content=raw_bytes,
            media_type=mime,
            headers={"Cache-Control": "no-store"},
        )

    # 2. SillyTavern 核心兼容虚拟 ES 模块（全面补齐 extensionTypes / preset-manager / world-info / i18n / variables 等）
    virtual_map = {
        "extensions.js": _VIRTUAL_EXTENSIONS_JS,
        "openai.js": _VIRTUAL_OPENAI_JS,
        "preset-manager.js": _VIRTUAL_PRESET_MANAGER_JS,
        "popup.js": _VIRTUAL_POPUP_JS,
        "utils.js": _VIRTUAL_UTILS_JS,
        "macros.js": _VIRTUAL_MACROS_JS,
        "slash-commands.js": _VIRTUAL_SLASH_COMMANDS_JS,
        "slash-commands/SlashCommandParser.js": _VIRTUAL_SLASH_COMMANDS_JS,
        "slash-commands/SlashCommand.js": _VIRTUAL_SLASH_COMMANDS_JS,
        "slash-commands/SlashCommandArgument.js": _VIRTUAL_SLASH_COMMANDS_JS,
        "slash-commands/SlashCommandNamedArgument.js": _VIRTUAL_SLASH_COMMANDS_JS,
        "slash-commands/SlashCommandEnumValue.js": _VIRTUAL_SLASH_COMMANDS_JS,
        "slash-commands/SlashCommandClosure.js": _VIRTUAL_SLASH_COMMANDS_JS,
        "slash-commands/SlashCommandScope.js": _VIRTUAL_SLASH_COMMANDS_JS,
        "st-context.js": _VIRTUAL_EXTENSIONS_JS,
        "world-info.js": _VIRTUAL_WORLD_INFO_JS,
        "i18n.js": _VIRTUAL_I18N_JS,
        "variables.js": _VIRTUAL_VARIABLES_JS,
        "extensions/regex/engine.js": _VIRTUAL_EMPTY_JS,
        "regex/engine.js": _VIRTUAL_EMPTY_JS,
        "constants.js": _VIRTUAL_EMPTY_JS,
        "st-echo.js": _VIRTUAL_EMPTY_JS,
        "custom-request.js": _VIRTUAL_EMPTY_JS,
        "textgen-settings.js": _VIRTUAL_EMPTY_JS,
        "power-user.js": _VIRTUAL_EMPTY_JS,
        "chats.js": _VIRTUAL_EMPTY_JS,
        "RossAscends-mods.js": _VIRTUAL_EMPTY_JS,
        "group-chats.js": _VIRTUAL_EMPTY_JS,
        "secrets.js": _VIRTUAL_EMPTY_JS,
        "tags.js": _VIRTUAL_EMPTY_JS,
        "templates.js": _VIRTUAL_EMPTY_JS,
    }
    js_src = virtual_map.get(clean_path)
    if js_src is not None:
        return Response(
            content=js_src,
            media_type="application/javascript; charset=utf-8",
            headers={"Cache-Control": "no-store"},
        )
    raise HTTPException(status_code=404, detail="未知的沙盒模块路径")
