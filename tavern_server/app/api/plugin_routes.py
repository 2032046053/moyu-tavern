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
import shutil
from typing import Any, Dict, List, Optional
from urllib.parse import quote

from fastapi import APIRouter, Cookie, Depends, File, Header, HTTPException, Query, Request, UploadFile
from fastapi.responses import HTMLResponse, Response
import httpx
from pydantic import BaseModel, Field
from sqlalchemy import select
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
    make_plugin_slug,
    normalize_plugin_hooks,
    parse_plugin_json_package,
    resolve_remote_install_candidates,
)
from ..models.entities import Character, ChatMessageEntity, ChatSession, OfficialModel, User, UserPlugin
from ..services.llm_client import resolve_llm_credentials

router = APIRouter(prefix="/api/plugins", tags=["plugins"])

_SANDBOX_COOKIE_NAME = "moyu_plg_stoken"
_MAX_REMOTE_DOWNLOAD_BYTES = 15 * 1024 * 1024


class InstallPluginUrlRequest(BaseModel):
    url: str = Field(min_length=8, max_length=512)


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


@router.post("/install-file")
async def install_plugin_from_file(
    file: UploadFile = File(...),
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """上传 .zip（标准 SillyTavern 插件压缩包）或 .json（墨屿插件 / ST 正则脚本包）并安全安装。"""
    raw_bytes = await file.read()
    if not raw_bytes:
        raise HTTPException(status_code=400, detail="上传的插件文件为空")
    if len(raw_bytes) > _MAX_REMOTE_DOWNLOAD_BYTES:
        raise HTTPException(status_code=400, detail="插件包体积超过 15 MB 上限")

    filename = file.filename or "plugin.zip"
    lower = filename.lower()
    is_zip = lower.endswith(".zip") or raw_bytes[:4] == b"PK\x03\x04"

    plugin = UserPlugin(
        user_id=current_user.id,
        slug="pending",
        name="pending",
        source_type="zip" if is_zip else "json",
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
    return {"plugin": _serialize_plugin(plugin, include_detail=True, include_sandbox_url=True)}


async def _fetch_remote_plugin_bytes(url: str) -> tuple[bytes, str, str]:
    """按 SSRF 校验后的候选链接下载插件包，返回 (bytes, kind, effective_url)。"""
    try:
        candidates = resolve_remote_install_candidates(url)
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc

    last_err = "无法下载远程插件包"
    async with httpx.AsyncClient(
        timeout=httpx.Timeout(30.0, connect=10.0),
        follow_redirects=True,
        headers={"User-Agent": "MoyuTavern-PluginInstaller/1.0"},
    ) as client:
        for candidate_url, kind in candidates:
            try:
                async with client.stream("GET", candidate_url) as resp:
                    if resp.status_code != 200:
                        last_err = f"远程返回 HTTP {resp.status_code}"
                        continue
                    chunks: List[bytes] = []
                    total = 0
                    async for chunk in resp.aiter_bytes():
                        total += len(chunk)
                        if total > _MAX_REMOTE_DOWNLOAD_BYTES:
                            raise HTTPException(status_code=400, detail="远程插件包超过 15 MB 上限")
                        chunks.append(chunk)
                    data = b"".join(chunks)
                    if data:
                        effective_kind = "zip" if data[:4] == b"PK\x03\x04" else kind
                        return data, effective_kind, candidate_url
            except HTTPException:
                raise
            except Exception as exc:
                last_err = str(exc)
                continue
    raise HTTPException(status_code=502, detail=f"拉取远程插件失败：{last_err}")


@router.post("/install-url")
async def install_plugin_from_url(
    req: InstallPluginUrlRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """通过 GitHub 仓库链接或 HTTPS .zip/.json 直链安装第三方插件（兼容 SillyTavern 扩展）。"""
    clean_url = req.url.strip()
    data, kind, effective_url = await _fetch_remote_plugin_bytes(clean_url)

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
    fallback_name = Path(clean_url.rstrip("/")).stem or "远程插件"

    try:
        if kind == "zip":
            parsed = extract_safe_plugin_zip(data, target_dir, fallback_name=fallback_name)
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
            has_hooks = bool(
                normalized_hooks["promptInjections"]
                or normalized_hooks["regexRules"]
                or normalized_hooks["macros"]
                or normalized_hooks["slashCommands"]
                or normalized_hooks["requestOverrides"].get("thinkingMode") != "follow"
                or normalized_hooks["requestOverrides"].get("stream") is not None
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

    data, kind, _ = await _fetch_remote_plugin_bytes(plugin.source_url)
    rel_dir = plugin.storage_dir or f"{current_user.id}/{plugin.id}"
    target_dir = _plugins_root_dir() / rel_dir

    try:
        if kind == "zip":
            parsed = extract_safe_plugin_zip(data, target_dir, fallback_name=plugin.name)
            plugin.storage_dir = rel_dir
        else:
            parsed = parse_plugin_json_package(data, filename=f"{plugin.slug}.json")
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc

    new_hash = compute_plugin_dir_hash(target_dir) if kind == "zip" else ""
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

    return {
        "pluginId": plugin.id,
        "slug": plugin.slug,
        "pluginName": plugin.name,
        "version": plugin.version,
        "activeModel": active_model,
        "userName": user.nickname or "旅人",
        "characterId": character_id,
        "characterName": char_name,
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
    js_tag = (
        f'<script type="module" src="./scripts/extensions/third-party/{safe_slug}/{quote(entry_js_rel, safe="/-_.")}"></script>'
        if entry_js_rel
        else ""
    )
    state_json = json.dumps(initial_state, ensure_ascii=False).replace("</", "<\\/")
    token_json = json.dumps(stoken)

    bg_color = "#f6f7fb" if is_light else "#12151f"
    fg_color = "#1f2430" if is_light else "#e8ecf5"
    panel_bg = "#ffffff" if is_light else "#1a1f2e"
    border_color = "rgba(31,36,48,0.12)" if is_light else "rgba(255,255,255,0.12)"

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
    body {{
      margin: 0;
      padding: 14px;
      background: {bg_color};
      color: {fg_color};
      font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", "PingFang SC", "Microsoft YaHei", sans-serif;
      font-size: 13.5px;
      line-height: 1.5;
    }}
    .moyu-sandbox-banner {{
      display: flex;
      align-items: center;
      justify-content: space-between;
      gap: 10px;
      padding: 9px 12px;
      margin-bottom: 12px;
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
    #extensionsMenu:empty {{ display: none; }}
    #extensionsMenu {{
      display: flex;
      flex-wrap: wrap;
      gap: 8px;
      margin-bottom: 10px;
      padding: 8px;
      border-radius: 10px;
      background: {panel_bg};
      border: 1px solid {border_color};
    }}
    #extensions_settings, #extensions_settings2 {{
      display: flex;
      flex-direction: column;
      gap: 10px;
    }}
    #moyu_virtual_st_dom {{ display: none !important; }}
    #moyu_toast_stack {{
      position: fixed;
      right: 12px;
      bottom: 12px;
      display: flex;
      flex-direction: column;
      gap: 6px;
      z-index: 99999;
      pointer-events: none;
    }}
    .moyu-toast {{
      padding: 8px 12px;
      border-radius: 10px;
      font-size: 12.5px;
      color: #fff;
      background: rgba(20, 26, 38, 0.92);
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
      z-index: 99998;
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

  <div id="extensionsMenu"></div>
  <div id="extensions_settings"></div>
  <div id="extensions_settings2"></div>
  <div id="moyu_toast_stack"></div>

  <!-- 虚拟 SillyTavern 核心表单元素（供第三方插件读取当前模型与采样状态） -->
  <div id="moyu_virtual_st_dom">
    <div id="top-bar"></div>
    <div id="top-settings-holder"></div>
    <div id="send_form"></div>
    <div id="chat"></div>
    <div id="form_sheld"></div>
    <select id="main_api"><option value="openai" selected>openai</option></select>
    <select id="chat_completion_source"><option value="custom" selected>custom</option></select>
    <select id="model_openai_select"></select>
    <input id="temp_openai" value="0.85" />
    <input id="openai_max_tokens" value="2048" />
    <select id="openai_reasoning_effort"><option value="" selected></option><option value="low">low</option><option value="medium">medium</option><option value="high">high</option></select>
  </div>

  <script>
  (function() {{
    const INITIAL = {state_json};
    const STOKEN = {token_json};
    const PLUGIN_SLUG = INITIAL.slug || 'plugin';

    // 1. 零外链轻量 jQuery 兼容层（覆盖绝大多数 SillyTavern 插件 DOM/事件/AJAX 调用）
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
        try {{
          return Array.from((ctx || document).querySelectorAll(trimmed));
        }} catch (_) {{ return []; }}
      }}
      return [];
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
      eq(idx) {{ return new MoyuJq(this.els[idx] ? [this.els[idx]] : []); }}
      first() {{ return this.eq(0); }}
      last() {{ return this.eq(this.els.length - 1); }}
      each(fn) {{ this.els.forEach((el, i) => fn.call(el, i, el)); return this; }}
      map(fn) {{ return new MoyuJq(this.els.map((el, i) => fn.call(el, i, el)).filter(Boolean)); }}
      find(sel) {{
        const out = [];
        this.els.forEach(el => {{ if (el.querySelectorAll) out.push(...el.querySelectorAll(sel)); }});
        return new MoyuJq(out);
      }}
      children(sel) {{
        const out = [];
        this.els.forEach(el => {{
          if (!el.children) return;
          Array.from(el.children).forEach(c => {{ if (!sel || c.matches(sel)) out.push(c); }});
        }});
        return new MoyuJq(out);
      }}
      parent() {{ return new MoyuJq(this.els.map(e => e.parentElement).filter(Boolean)); }}
      closest(sel) {{ return new MoyuJq(this.els.map(e => e.closest ? e.closest(sel) : null).filter(Boolean)); }}
      filter(sel) {{
        if (typeof sel === 'function') return new MoyuJq(this.els.filter((el, i) => sel.call(el, i, el)));
        return new MoyuJq(this.els.filter(el => el.matches && el.matches(sel)));
      }}
      is(sel) {{ return this.els.some(el => el.matches && el.matches(sel)); }}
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
        if (v === undefined) return this.els[0]?.dataset ? this.els[0].dataset[k] : undefined;
        this.els.forEach(el => {{ if (el.dataset) el.dataset[k] = String(v); }});
        return this;
      }}
      css(k, v) {{
        if (typeof k === 'object') {{
          Object.entries(k).forEach(([pk, pv]) => this.css(pk, pv));
          return this;
        }}
        if (v === undefined) return this.els[0] ? getComputedStyle(this.els[0])[k] : '';
        this.els.forEach(el => {{ if (el.style) el.style[k] = String(v); }});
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
      show() {{ this.els.forEach(el => {{ if (el.style) el.style.display = ''; }}); return this; }}
      hide() {{ this.els.forEach(el => {{ if (el.style) el.style.display = 'none'; }}); return this; }}
      toggle(force) {{
        this.els.forEach(el => {{
          if (!el.style) return;
          const hideNow = force === undefined ? el.style.display !== 'none' : !force;
          el.style.display = hideNow ? 'none' : '';
        }});
        return this;
      }}
      slideToggle() {{ return this.toggle(); }}
      fadeIn() {{ return this.show(); }}
      fadeOut() {{ return this.hide(); }}
      empty() {{ this.els.forEach(el => {{ el.innerHTML = ''; }}); return this; }}
      remove() {{ this.els.forEach(el => el.remove && el.remove()); return this; }}
      clone() {{ return new MoyuJq(this.els.map(e => e.cloneNode(true))); }}
      append(...items) {{
        this.els.forEach((el, idx) => {{
          items.forEach(item => {{
            toElements(item).forEach(node => el.appendChild(idx === 0 ? node : node.cloneNode(true)));
          }});
        }});
        return this;
      }}
      prepend(...items) {{
        this.els.forEach((el, idx) => {{
          items.forEach(item => {{
            toElements(item).reverse().forEach(node => el.insertBefore(idx === 0 ? node : node.cloneNode(true), el.firstChild));
          }});
        }});
        return this;
      }}
      after(...items) {{
        this.els.forEach(el => {{
          items.forEach(item => toElements(item).forEach(node => el.after && el.after(node)));
        }});
        return this;
      }}
      before(...items) {{
        this.els.forEach(el => {{
          items.forEach(item => toElements(item).forEach(node => el.before && el.before(node)));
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
              if (matched && el.contains(matched)) return handler.call(matched, e);
            }};
            el.addEventListener(evName, wrapped);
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
              el.removeEventListener(rec.evName, rec.wrapped);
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
        this.els.forEach(el => el.dispatchEvent && el.dispatchEvent(new Event(name, {{ bubbles: true }})));
        return this;
      }}
      click(fn) {{ return fn ? this.on('click', fn) : this.trigger('click'); }}
      change(fn) {{ return fn ? this.on('change', fn) : this.trigger('change'); }}
      input(fn) {{ return fn ? this.on('input', fn) : this.trigger('input'); }}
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
    $.extend = Object.assign;
    $.get = (url) => fetch(url).then(r => r.text());
    $.getJSON = (url) => fetch(url).then(r => r.json());
    $.post = (url, data) => fetch(url, {{
      method: 'POST',
      headers: {{ 'Content-Type': 'application/json' }},
      body: typeof data === 'string' ? data : JSON.stringify(data || {{}}),
    }}).then(r => r.json().catch(() => r.text()));
    $.ajax = (opts) => fetch(opts.url, {{
      method: opts.type || opts.method || 'GET',
      headers: opts.headers || {{}},
      body: opts.data ? (typeof opts.data === 'string' ? opts.data : JSON.stringify(opts.data)) : undefined,
    }}).then(r => r.text());
    window.$ = window.jQuery = $;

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
      CHAT_CHANGED: 'chat_id_changed',
      MESSAGE_SENT: 'message_sent',
      MESSAGE_RECEIVED: 'message_received',
      GENERATION_STARTED: 'generation_started',
      GENERATION_STOPPED: 'generation_stopped',
      GENERATION_ENDED: 'generation_ended',
      CHAT_COMPLETION_PROMPT_READY: 'chat_completion_prompt_ready',
      CHAT_COMPLETION_SETTINGS_READY: 'chat_completion_settings_ready',
      SETTINGS_LOADED: 'settings_loaded',
      SETTINGS_UPDATED: 'settings_updated',
      WORLDINFO_SETTINGS_UPDATED: 'worldinfo_settings_updated',
      CHARACTER_MESSAGE_RENDERED: 'character_message_rendered',
      USER_MESSAGE_RENDERED: 'user_message_rendered',
      GENERATE_BEFORE_COMBINE_PROMPTS: 'generate_before_combine_prompts',
      GENERATE_AFTER_COMBINE_PROMPTS: 'generate_after_combine_prompts',
    }};

    const extension_settings = Object.assign({{}}, INITIAL.settings || {{}});
    const oai_settings = {{
      openai_model: INITIAL.activeModel || '未配置模型',
      chat_completion_source: 'custom',
      temp_openai: 0.85,
      openai_max_tokens: 2048,
      reasoning_effort: (INITIAL.hooks?.requestOverrides?.reasoningEffort) || '',
      stream_openai: INITIAL.hooks?.requestOverrides?.stream !== false,
    }};
    const extension_prompts = {{}};
    const registeredMacros = Object.assign({{}}, INITIAL.hooks?.macros || {{}});
    const registeredCommands = [...(INITIAL.hooks?.slashCommands || [])];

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
        .map(([k, v], idx) => ({{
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
          const okBtn = document.createElement('button');
          okBtn.textContent = '确定';
          okBtn.style.cssText = 'padding:6px 14px;border-radius:8px;border:none;background:#fb7299;color:#fff;cursor:pointer;';
          okBtn.onclick = () => {{ wrap.remove(); resolve(1); }};
          btnBar.appendChild(okBtn);
          box.appendChild(btnBar);
          wrap.appendChild(box);
          document.body.appendChild(wrap);
        }});
      }},
    }};

    window.SillyTavern = {{ getContext: () => stContext }};
    window.__MOYU_ST_RUNTIME__ = {{
      stContext,
      eventSource,
      event_types,
      extension_settings,
      oai_settings,
      extension_prompts,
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

    window.addEventListener('error', (ev) => {{
      const msg = '沙盒脚本异常：' + (ev.message || 'Unknown error');
      showToast(msg, 'error');
      persistState({{ logLevel: 'error', logStage: 'js_error', logMessage: msg }}).catch(() => {{}});
    }});

    window.addEventListener('load', () => {{
      eventSource.emit(event_types.SETTINGS_LOADED, extension_settings);
      eventSource.emit(event_types.APP_READY);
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
export const extension_prompts = rt.extension_prompts;
export const extension_prompt_types = { NONE: -1, IN_PROMPT: 0, IN_CHAT: 1, BEFORE_PROMPT: 2 };
export const extension_prompt_roles = { SYSTEM: 0, USER: 1, ASSISTANT: 2 };
export const setExtensionPrompt = rt.stContext.setExtensionPrompt;
export const getRequestHeaders = rt.stContext.getRequestHeaders;
export const substituteParams = rt.stContext.substituteParams;
export const chat = rt.stContext.chat;
export const characters = rt.stContext.characters;
export const this_chid = rt.stContext.characterId;
export const name1 = rt.stContext.name1;
export const name2 = rt.stContext.name2;
export const chat_metadata = rt.stContext.chatMetadata;
export const main_api = 'openai';
export const online_status = 'online';
export const reloadCurrentChat = async () => {};
export const saveChatConditional = async () => {};
export const generateQuietPrompt = async () => '';
export const generateRaw = async () => '';
export default rt.stContext;
"""

_VIRTUAL_EXTENSIONS_JS = """const rt = window.__MOYU_ST_RUNTIME__;
export const extension_settings = rt.extension_settings;
export const getContext = () => rt.stContext;
export const renderExtensionTemplateAsync = rt.stContext.renderExtensionTemplateAsync;
export const renderExtensionTemplate = rt.stContext.renderExtensionTemplateAsync;
export const saveMetadataDebounced = rt.saveSettingsDebounced;
export const extensionNames = [];
export const modules = [];
export const getApiUrl = () => '';
export const doExtrasFetch = async () => ({ ok: false });
"""

_VIRTUAL_OPENAI_JS = """const rt = window.__MOYU_ST_RUNTIME__;
export const oai_settings = rt.oai_settings;
export const chat_completion_sources = {
  OPENAI: 'openai', CLAUDE: 'claude', OPENROUTER: 'openrouter',
  MAKERSUITE: 'makersuite', CUSTOM: 'custom', DEEPSEEK: 'deepseek',
};
export const openai_setting_names = {};
export const getChatCompletionModel = () => rt.oai_settings.openai_model;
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
export const delay = (ms) => new Promise(r => setTimeout(r, ms));
export const uuidv4 = () => (crypto.randomUUID ? crypto.randomUUID() : String(Date.now()) + Math.random().toString(16).slice(2));
export const escapeHtml = (s) => String(s || '').replace(/[&<>"']/g, m => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[m]));
export const isTrueBoolean = (v) => v === true || String(v).toLowerCase() === 'true';
export const equalsIgnoreCaseAndAccents = (a, b) => String(a || '').toLowerCase() === String(b || '').toLowerCase();
export const getStringHash = (s) => { let h = 0; for (const c of String(s || '')) h = ((h << 5) - h + c.charCodeAt(0)) | 0; return h; };
export const copyText = async (t) => { try { await navigator.clipboard.writeText(String(t || '')); } catch (_) {} };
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
"""

_VIRTUAL_EMPTY_JS = "export default {}; export const power_user = {}; export const world_info = {}; export const textgenerationwebui_settings = {};\n"


@router.get("/sandbox/{plugin_id}/host.html")
def serve_plugin_sandbox_host(
    plugin_id: str,
    characterId: str = Query(default=""),
    theme: str = Query(default="dark"),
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
        if target.suffix.lower() in (".js", ".mjs"):
            mime = "application/javascript; charset=utf-8"
        elif target.suffix.lower() == ".css":
            mime = "text/css; charset=utf-8"
        elif target.suffix.lower() == ".html":
            mime = "text/html; charset=utf-8"
        elif not mime:
            mime = "application/octet-stream"
        return Response(
            content=target.read_bytes(),
            media_type=mime,
            headers={"Cache-Control": "no-store"},
        )

    # 2. SillyTavern 核心兼容虚拟 ES 模块（仅放行白名单核心模块，拒绝未知路径避免误吞穿越或拼写错误）
    virtual_map = {
        "extensions.js": _VIRTUAL_EXTENSIONS_JS,
        "openai.js": _VIRTUAL_OPENAI_JS,
        "popup.js": _VIRTUAL_POPUP_JS,
        "utils.js": _VIRTUAL_UTILS_JS,
        "macros.js": _VIRTUAL_MACROS_JS,
        "slash-commands.js": _VIRTUAL_SLASH_COMMANDS_JS,
        "slash-commands/SlashCommandParser.js": _VIRTUAL_SLASH_COMMANDS_JS,
        "slash-commands/SlashCommand.js": _VIRTUAL_SLASH_COMMANDS_JS,
        "slash-commands/SlashCommandArgument.js": _VIRTUAL_SLASH_COMMANDS_JS,
        "slash-commands/SlashCommandNamedArgument.js": _VIRTUAL_SLASH_COMMANDS_JS,
        "slash-commands/SlashCommandEnumValue.js": _VIRTUAL_SLASH_COMMANDS_JS,
        "st-context.js": _VIRTUAL_EXTENSIONS_JS,
        "world-info.js": _VIRTUAL_EMPTY_JS,
        "textgen-settings.js": _VIRTUAL_EMPTY_JS,
        "power-user.js": _VIRTUAL_EMPTY_JS,
        "chats.js": _VIRTUAL_EMPTY_JS,
        "RossAscends-mods.js": _VIRTUAL_EMPTY_JS,
        "group-chats.js": _VIRTUAL_EMPTY_JS,
        "secrets.js": _VIRTUAL_EMPTY_JS,
        "tags.js": _VIRTUAL_EMPTY_JS,
        "variables.js": _VIRTUAL_EMPTY_JS,
        "i18n.js": _VIRTUAL_EMPTY_JS,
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
