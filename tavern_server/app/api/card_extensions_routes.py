"""角色卡内置扩展（正则 / 酒馆助手脚本 / MVU 变量状态栏 / 原版 HTML 前端沙盒）路由。

提供：
- GET  /api/characters/{character_id}/bundle              — 查看角色卡随卡携带的全部扩展摘要（世界书/正则/脚本/按钮/MVU/深度提示词）
- POST /api/characters/{character_id}/sync-card-regex     — 一键将历史导入角色卡的内置正则同步纳管进用户正则工坊
- GET  /api/chats/{chat_id}/card-status                   — 读取当前会话实时 MVU stat_data、变动历史、最新 HTML 前端状态栏与沙盒地址
- PUT  /api/chats/{chat_id}/card-status                   — 手动编辑/启停/重置（回退 [InitVar]）当前会话的 MVU 状态数据
- GET  /api/chats/{chat_id}/card-sandbox/host.html        — 跨平台安全隔离沙盒宿主（渲染卡内 HTML 状态栏或 tavern_helper 脚本）
- PUT  /api/chats/{chat_id}/card-sandbox/variables        — 沙盒内 TavernHelper.replaceVariables / insertOrAssignVariables 双向持久化
"""
from __future__ import annotations

import copy
import hashlib
import html
import ipaddress
import json
from pathlib import Path
import re
import socket
from typing import Any, Dict, List, Optional
from urllib.parse import quote, urljoin, urlparse

from fastapi import APIRouter, Cookie, Depends, Header, HTTPException, Query
from fastapi.responses import HTMLResponse, Response
import httpx
from pydantic import BaseModel, Field
from sqlalchemy import select
from sqlalchemy.orm import Session

from ..core.config import get_settings
from ..core.database import get_db
from ..core.security import (
    create_plugin_sandbox_token,
    decode_access_token_claims,
    decode_plugin_sandbox_token,
    get_current_user,
)
from ..engine.card_extensions import (
    apply_mvu_turn_update,
    default_mvu_state,
    extract_card_bundle,
    normalize_mvu_state,
)
from ..engine.user_regex import (
    import_card_regex_scripts_for_user,
    normalize_user_regex_list,
)
from ..models.entities import Character, ChatMessageEntity, ChatSession, User

router = APIRouter(tags=["card-extensions"])

_CARD_SANDBOX_COOKIE = "moyu_card_stoken"
_PARENT_HOST_PROP_RE = re.compile(
    r"""(?<![.\w$])(?:window\.(?:parent|top)|globalThis\.(?:parent|top)|self\.(?:parent|top))(?=\s*[.\[])""",
)
_BARE_PARENT_RE = re.compile(
    r"""(?<![.\w$])parent\.(document|SillyTavern|TavernHelper|\$|jQuery|toastr|localStorage|sessionStorage|addEventListener|removeEventListener|dispatchEvent|getComputedStyle|MutationObserver|location|innerWidth|innerHeight)""",
)


class UpdateCardStatusRequest(BaseModel):
    enabled: Optional[bool] = None
    statData: Optional[Dict[str, Any]] = None
    resetToInit: bool = False


class SandboxCardVariablesRequest(BaseModel):
    variables: Optional[Dict[str, Any]] = None
    statData: Optional[Dict[str, Any]] = None
    merge: bool = True


def _load_embedded_entries(character: Character) -> List[Dict[str, Any]]:
    try:
        arr = json.loads(getattr(character, "embedded_lorebook_json", "[]") or "[]")
        if isinstance(arr, list):
            return [e for e in arr if isinstance(e, dict)]
    except Exception:
        pass
    return []


def _get_accessible_character(db: Session, user: User, character_id: str) -> Character:
    ch = db.get(Character, character_id)
    if ch is None or (not ch.is_official and ch.owner_id != user.id):
        raise HTTPException(status_code=404, detail="角色不存在或无权访问")
    return ch


def _get_user_session_and_char(
    db: Session, user: User, chat_id: str
) -> tuple[ChatSession, Character]:
    sess = db.get(ChatSession, chat_id)
    if sess is None or sess.user_id != user.id:
        raise HTTPException(status_code=404, detail="会话不存在")
    ch = db.get(Character, sess.character_id)
    if ch is None:
        raise HTTPException(status_code=404, detail="角色不存在")
    return sess, ch


def _card_sandbox_scope_id(chat_id: str) -> str:
    return f"card:{chat_id}"


def _verify_card_sandbox_access(
    db: Session,
    chat_id: str,
    stoken: Optional[str],
    cookie_token: Optional[str],
    header_token: Optional[str],
) -> tuple[User, ChatSession, Character]:
    raw_tok = (stoken or header_token or cookie_token or "").strip()
    if not raw_tok:
        raise HTTPException(status_code=401, detail="缺少角色卡沙盒鉴权令牌")
    user_id = decode_plugin_sandbox_token(raw_tok, _card_sandbox_scope_id(chat_id))
    if not user_id:
        raise HTTPException(status_code=403, detail="角色卡沙盒鉴权令牌无效、已过期或与当前会话不匹配")
    user = db.get(User, user_id)
    if user is None or not user.is_active:
        raise HTTPException(status_code=401, detail="用户状态异常")
    sess, ch = _get_user_session_and_char(db, user, chat_id)
    return user, sess, ch


def _rewrite_card_script_for_sandbox(code: str) -> str:
    """将角色卡脚本对 window.parent / parent.document 的访问安全重定向至隔离沙盒内部宿主。"""
    if not code:
        return ""
    out = _PARENT_HOST_PROP_RE.sub("window", code)
    out = _BARE_PARENT_RE.sub(r"window.\1", out)
    # 防止 `</script>` 字面量提前闭合外层 HTML 标签
    out = re.sub(r"</script", "<\\/script", out, flags=re.IGNORECASE)
    return out


def _serialize_recent_chat_for_sandbox(
    db: Session,
    sess: ChatSession,
    ch: Character,
    user: User,
) -> List[Dict[str, Any]]:
    rows = db.scalars(
        select(ChatMessageEntity)
        .where(ChatMessageEntity.chat_id == sess.id)
        .order_by(ChatMessageEntity.seq.asc())
    ).all()
    items: List[Dict[str, Any]] = []
    for row in rows[-60:]:
        try:
            branches = json.loads(row.branches_json or '[""]')
            if not isinstance(branches, list) or not branches:
                branches = [""]
        except Exception:
            branches = [""]
        idx = max(0, min(len(branches) - 1, int(row.active_branch_index or 0)))
        items.append(
            {
                "id": row.id,
                "name": user.nickname if row.role == "user" else ch.name,
                "is_user": row.role == "user",
                "is_system": False,
                "mes": str(branches[idx] or ""),
                "swipes": branches,
                "swipe_id": idx,
            }
        )
    return items


def _build_card_status_payload(
    *,
    sess: ChatSession,
    ch: Character,
    user: User,
    bundle: Dict[str, Any],
    mvu_state: Dict[str, Any],
) -> Dict[str, Any]:
    stoken = create_plugin_sandbox_token(
        user_id=user.id,
        plugin_id=_card_sandbox_scope_id(sess.id),
    )
    user_rules = normalize_user_regex_list(getattr(user, "regex_scripts_json", "[]"))
    synced_char_rules = [
        r
        for r in user_rules
        if r.get("scope") == "character" and r.get("characterId") == ch.id
    ]

    summary = dict(bundle["summary"])
    summary["syncedRegexCount"] = len(synced_char_rules)
    scripts_meta = [
        {
            "id": sc["id"],
            "name": sc["name"],
            "enabled": sc.get("enabled", True),
            "info": sc.get("info", ""),
            "buttons": sc.get("buttons") or [],
        }
        for sc in bundle.get("tavernHelperScripts") or []
    ]
    has_widget = bool((mvu_state.get("latestHtmlWidget") or "").strip())
    has_stat_data = bool(isinstance(mvu_state.get("stat_data"), dict) and mvu_state["stat_data"])
    has_scripts = bool(scripts_meta)
    has_card_hud = bool(
        has_stat_data
        or has_widget
        or has_scripts
        or summary.get("hasFrontendStatusBar")
        or summary.get("hasMvu")
        or summary.get("regexCount", 0) > 0
    )

    return {
        "chatId": sess.id,
        "characterId": ch.id,
        "characterName": ch.name,
        "hasCardHud": has_card_hud,
        "enabled": mvu_state.get("enabled", True),
        "initialized": mvu_state.get("initialized", False),
        "version": int(mvu_state.get("version") or 1),
        "statData": mvu_state.get("stat_data") or {},
        "initData": bundle.get("mvuInitData") or {},
        "lastDiff": mvu_state.get("lastDiff") or [],
        "lastAnalysis": mvu_state.get("lastAnalysis") or "",
        "history": mvu_state.get("history") or [],
        "hasHtmlWidget": has_widget,
        "latestHtmlTitle": mvu_state.get("latestHtmlTitle") or "角色状态栏",
        "sandboxBaseUrl": f"/api/chats/{sess.id}/card-sandbox/host.html?stoken={quote(stoken, safe='')}",
        "bundle": {
            **summary,
            "scripts": scripts_meta,
            "regexScripts": [
                {
                    "id": r.get("id", ""),
                    "scriptName": r.get("scriptName", ""),
                    "disabled": bool(r.get("disabled", False)),
                    "markdownOnly": bool(r.get("markdownOnly", False)),
                    "promptOnly": bool(r.get("promptOnly", False)),
                    "isHtmlStatusWidget": bool(r.get("isHtmlStatusWidget", False)),
                }
                for r in (bundle.get("regexScripts") or [])
            ],
            "depthPrompt": bundle.get("depthPrompt"),
        },
    }


@router.get("/api/characters/{character_id}/bundle")
def get_character_card_bundle(
    character_id: str,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    ch = _get_accessible_character(db, current_user, character_id)
    entries = _load_embedded_entries(ch)
    bundle = extract_card_bundle(ch.raw_card_json or "", embedded_entries=entries)
    user_rules = normalize_user_regex_list(getattr(current_user, "regex_scripts_json", "[]"))
    synced_count = sum(
        1
        for r in user_rules
        if r.get("scope") == "character" and r.get("characterId") == ch.id
    )
    return {
        "characterId": ch.id,
        "characterName": ch.name,
        "summary": {**bundle["summary"], "syncedRegexCount": synced_count},
        "regexScripts": [
            {
                "id": r.get("id", ""),
                "scriptName": r.get("scriptName", ""),
                "findRegex": r.get("findRegex", ""),
                "disabled": bool(r.get("disabled", False)),
                "markdownOnly": bool(r.get("markdownOnly", False)),
                "promptOnly": bool(r.get("promptOnly", False)),
                "isHtmlStatusWidget": bool(r.get("isHtmlStatusWidget", False)),
            }
            for r in bundle["regexScripts"]
        ],
        "scripts": [
            {
                "id": sc["id"],
                "name": sc["name"],
                "enabled": sc.get("enabled", True),
                "info": sc.get("info", ""),
                "buttons": sc.get("buttons") or [],
            }
            for sc in bundle["tavernHelperScripts"]
        ],
        "mvuInitData": bundle["mvuInitData"],
        "depthPrompt": bundle["depthPrompt"],
    }


@router.post("/api/characters/{character_id}/sync-card-regex")
def sync_character_card_regex_to_workshop(
    character_id: str,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    ch = _get_accessible_character(db, current_user, character_id)
    entries = _load_embedded_entries(ch)
    bundle = extract_card_bundle(ch.raw_card_json or "", embedded_entries=entries)
    added_count, added_rules = import_card_regex_scripts_for_user(
        current_user, ch.id, bundle["regexScripts"]
    )
    if added_count > 0:
        db.commit()
    return {
        "characterId": ch.id,
        "addedCount": added_count,
        "totalCardRegexCount": len(bundle["regexScripts"]),
        "addedRules": added_rules,
    }


@router.get("/api/chats/{chat_id}/card-status")
def get_chat_card_status(
    chat_id: str,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    sess, ch = _get_user_session_and_char(db, current_user, chat_id)
    entries = _load_embedded_entries(ch)
    bundle = extract_card_bundle(ch.raw_card_json or "", embedded_entries=entries)
    raw_mvu = getattr(sess, "mvu_state_json", "{}") or "{}"
    mvu_state = normalize_mvu_state(raw_mvu, init_data=bundle["mvuInitData"])
    if raw_mvu.strip() in ("", "{}") and mvu_state.get("stat_data"):
        sess.mvu_state_json = json.dumps(mvu_state, ensure_ascii=False)
        db.commit()
    return _build_card_status_payload(
        sess=sess, ch=ch, user=current_user, bundle=bundle, mvu_state=mvu_state
    )


@router.put("/api/chats/{chat_id}/card-status")
def update_chat_card_status(
    chat_id: str,
    req: UpdateCardStatusRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    sess, ch = _get_user_session_and_char(db, current_user, chat_id)
    entries = _load_embedded_entries(ch)
    bundle = extract_card_bundle(ch.raw_card_json or "", embedded_entries=entries)
    cur = normalize_mvu_state(
        getattr(sess, "mvu_state_json", "{}"),
        init_data=bundle["mvuInitData"],
    )

    if req.resetToInit:
        fresh = default_mvu_state(bundle["mvuInitData"])
        fresh["enabled"] = cur.get("enabled", True) if req.enabled is None else bool(req.enabled)
        fresh["latestHtmlWidget"] = cur.get("latestHtmlWidget", "")
        fresh["latestHtmlTitle"] = cur.get("latestHtmlTitle", "")
        cur = fresh
    else:
        if req.enabled is not None:
            cur["enabled"] = bool(req.enabled)
        if req.statData is not None:
            cur, _ = apply_mvu_turn_update(
                cur,
                next_stat_data=req.statData,
                diff=[
                    {
                        "path": "stat_data",
                        "label": "手动编辑",
                        "op": "replace",
                        "before": None,
                        "after": "已手动更新状态数据",
                        "summary": "玩家手动保存状态栏变量",
                    }
                ],
                message_id="manual",
            )

    sess.mvu_state_json = json.dumps(cur, ensure_ascii=False)
    db.commit()
    return _build_card_status_payload(
        sess=sess, ch=ch, user=current_user, bundle=bundle, mvu_state=cur
    )


@router.put("/api/chats/{chat_id}/card-sandbox/variables")
def update_card_sandbox_variables(
    chat_id: str,
    req: SandboxCardVariablesRequest,
    stoken: Optional[str] = Query(default=None),
    cookie_token: Optional[str] = Cookie(default=None, alias=_CARD_SANDBOX_COOKIE),
    x_sandbox_token: Optional[str] = Header(default=None, alias="X-Plugin-Sandbox-Token"),
    db: Session = Depends(get_db),
):
    user, sess, ch = _verify_card_sandbox_access(
        db, chat_id, stoken, cookie_token, x_sandbox_token
    )
    entries = _load_embedded_entries(ch)
    bundle = extract_card_bundle(ch.raw_card_json or "", embedded_entries=entries)
    cur = normalize_mvu_state(
        getattr(sess, "mvu_state_json", "{}"),
        init_data=bundle["mvuInitData"],
    )

    incoming_stat: Optional[Dict[str, Any]] = None
    if isinstance(req.statData, dict):
        incoming_stat = req.statData
    elif isinstance(req.variables, dict):
        if isinstance(req.variables.get("stat_data"), dict):
            incoming_stat = req.variables["stat_data"]
        else:
            incoming_stat = {
                k: v
                for k, v in req.variables.items()
                if not str(k).startswith("__")
            }

    if incoming_stat is not None:
        if req.merge and isinstance(cur.get("stat_data"), dict):
            merged = copy.deepcopy(cur["stat_data"])
            merged.update(copy.deepcopy(incoming_stat))
            next_stat = merged
        else:
            next_stat = copy.deepcopy(incoming_stat)
        cur, _ = apply_mvu_turn_update(
            cur,
            next_stat_data=next_stat,
            diff=[
                {
                    "path": "stat_data",
                    "label": "前端面板同步",
                    "op": "replace",
                    "before": None,
                    "after": "已从前端状态面板同步",
                    "summary": "角色前端面板同步变量",
                }
            ],
            message_id="sandbox",
        )
        sess.mvu_state_json = json.dumps(cur, ensure_ascii=False)
        db.commit()

    return {"ok": True, "version": cur.get("version", 1), "statData": cur.get("stat_data") or {}}


@router.get("/api/chats/{chat_id}/card-sandbox/host.html", response_class=HTMLResponse)
def get_card_sandbox_host(
    chat_id: str,
    mode: str = Query(default="widget"),
    scriptId: str = Query(default=""),
    button: str = Query(default=""),
    theme: str = Query(default="dark"),
    docked: int = Query(default=0),
    stoken: Optional[str] = Query(default=None),
    cookie_token: Optional[str] = Cookie(default=None, alias=_CARD_SANDBOX_COOKIE),
    x_sandbox_token: Optional[str] = Header(default=None, alias="X-Plugin-Sandbox-Token"),
    db: Session = Depends(get_db),
):
    """隔离沙盒宿主页面：安全运行角色卡自带的 HTML/CSS/JS 前端状态栏或 tavern_helper 脚本。"""
    user, sess, ch = _verify_card_sandbox_access(
        db, chat_id, stoken, cookie_token, x_sandbox_token
    )
    entries = _load_embedded_entries(ch)
    bundle = extract_card_bundle(ch.raw_card_json or "", embedded_entries=entries)
    mvu_state = normalize_mvu_state(
        getattr(sess, "mvu_state_json", "{}"),
        init_data=bundle["mvuInitData"],
    )
    chat_items = _serialize_recent_chat_for_sandbox(db, sess, ch, user)
    fresh_token = create_plugin_sandbox_token(
        user_id=user.id,
        plugin_id=_card_sandbox_scope_id(sess.id),
    )

    is_light = (theme or "").strip().lower() == "light"
    is_docked = bool(docked)
    body_pad_css = "6px" if is_docked else "12px"
    bg_css = "#f8f9fc" if is_light else "#12131c"
    fg_css = "#1f2433" if is_light else "#eef1f8"
    panel_css = "rgba(255,255,255,0.88)" if is_light else "rgba(255,255,255,0.06)"
    border_css = "rgba(15,23,42,0.10)" if is_light else "rgba(255,255,255,0.14)"

    target_script: Optional[Dict[str, Any]] = None
    scripts_list = bundle.get("tavernHelperScripts") or []
    if mode == "script" or scriptId:
        if scriptId:
            target_script = next((s for s in scripts_list if s["id"] == scriptId), None)
        if target_script is None and scripts_list:
            target_script = next((s for s in scripts_list if s.get("enabled", True)), scripts_list[0])

    widget_html = str(mvu_state.get("latestHtmlWidget") or "").strip()
    effective_mode = "script" if (mode == "script" and target_script is not None) else ("widget" if widget_html else ("script" if target_script is not None else "empty"))

    initial_payload = {
        "chatId": sess.id,
        "characterId": ch.id,
        "characterName": ch.name,
        "userName": user.nickname or "旅人",
        "mode": effective_mode,
        "stoken": fresh_token,
        "statData": mvu_state.get("stat_data") or {},
        "variables": {
            **(bundle.get("tavernHelperVariables") or {}),
            "stat_data": mvu_state.get("stat_data") or {},
        },
        "chat": chat_items,
        "scriptId": target_script["id"] if target_script else f"card_{ch.id}",
        "scriptName": target_script["name"] if target_script else f"{ch.name} 状态栏",
        "scriptButtons": (target_script.get("buttons") or []) if target_script else [],
        "autoButton": (button or "").strip(),
    }
    initial_json = json.dumps(initial_payload, ensure_ascii=False).replace("</", "<\\/")

    body_content = ""
    extra_script_block = ""
    if effective_mode == "widget":
        safe_widget = _rewrite_card_script_for_sandbox(widget_html)
        body_content = f'<div id="moyu_card_widget_root">{safe_widget}</div>'
    elif effective_mode == "script" and target_script is not None:
        raw_code = str(target_script.get("content") or "")
        safe_code = _rewrite_card_script_for_sandbox(raw_code)
        # 若脚本内容本身是完整的 HTML 片段（含 <style> / <div> / <script>），直接注入 DOM 容器并执行内部脚本
        if re.search(r"^\s*<(?:!doctype|html|style|div|section|main|link)\b", raw_code, re.IGNORECASE):
            body_content = f'<div id="moyu_card_script_root">{safe_code}</div>'
        else:
            body_content = '<div id="moyu_card_script_root"></div>'
            extra_script_block = f"<script>\n(function(window,self,globalThis,top,parent){{\ntry {{\n{safe_code}\n}} catch (err) {{\n  console.error('[CardScript]', err);\n  var el = document.getElementById('moyu_card_error');\n  if (el) {{ el.style.display = 'block'; el.textContent = '角色卡脚本运行提示：' + String(err && err.message || err); }}\n}}\n}})(window.__MOYU_SAFE_WIN__||window,window.__MOYU_SAFE_WIN__||window,window.__MOYU_SAFE_WIN__||window,window.__MOYU_SAFE_WIN__||window,window.__MOYU_SAFE_WIN__||window);\n</script>"
    else:
        body_content = (
            '<div class="moyu-empty-box">'
            '<div class="moyu-empty-title">暂无捕获的原版前端 HTML 面板</div>'
            '<div class="moyu-empty-desc">当该角色卡通过卡内 HTML 状态栏正则输出状态面板，或携带 tavern_helper 前端脚本时，将在此隔离沙盒中原样渲染。您仍可切换到「原生状态面板」查看实时变量。</div>'
            '</div>'
        )

    page_title = html.escape(f"{ch.name} - 角色卡前端沙盒")
    html_doc = f"""<!DOCTYPE html>
<html lang="zh-CN">
<head>
<meta charset="utf-8" />
<meta name="viewport" content="width=device-width, initial-scale=1.0" />
<title>{page_title}</title>
<style>
  :root {{
    color-scheme: {"light" if is_light else "dark"};
    --SmartThemeBodyColor: {fg_css};
    --SmartThemeBlurTintColor: {panel_css};
    --SmartThemeBorderColor: {border_css};
    --SmartThemeQuoteColor: #fb7299;
    --moyu-bg: {bg_css};
    --moyu-fg: {fg_css};
  }}
  * {{ box-sizing: border-box; }}
  html, body {{
    margin: 0;
    padding: 0;
    min-height: 100%;
    background: var(--moyu-bg);
    color: var(--moyu-fg);
    font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", "PingFang SC", "Microsoft YaHei", sans-serif;
    line-height: 1.55;
    overflow-x: hidden;
  }}
  body {{ padding: {body_pad_css}; }}
  #moyu_card_widget_root, #moyu_card_script_root {{
    max-width: 100%;
    overflow-x: auto;
  }}
  #moyu_script_buttons_bar {{
    display: none;
    flex-wrap: wrap;
    align-items: center;
    gap: 8px;
    margin-bottom: 10px;
    padding: 8px 10px;
    border-radius: 12px;
    background: {panel_css};
    border: 1px solid {border_css};
    font-size: 12px;
  }}
  #moyu_script_buttons_bar button {{
    border: 1px solid rgba(251, 114, 153, 0.35);
    background: rgba(251, 114, 153, 0.14);
    color: inherit;
    border-radius: 999px;
    padding: 4px 12px;
    cursor: pointer;
    font-size: 12px;
    font-weight: 600;
  }}
  #moyu_card_error {{
    display: none;
    margin: 8px 0;
    padding: 10px 12px;
    border-radius: 10px;
    background: rgba(239, 68, 68, 0.14);
    border: 1px solid rgba(239, 68, 68, 0.35);
    color: #f87171;
    font-size: 12px;
  }}
  .moyu-empty-box {{
    margin: 24px auto;
    max-width: 440px;
    padding: 20px;
    border-radius: 16px;
    background: {panel_css};
    border: 1px solid {border_css};
    text-align: center;
  }}
  .moyu-empty-title {{ font-size: 15px; font-weight: 700; margin-bottom: 8px; }}
  .moyu-empty-desc {{ font-size: 12.5px; opacity: 0.78; line-height: 1.6; }}
</style>
<script>
(function() {{
  const INITIAL = {initial_json};
  const STOKEN = INITIAL.stoken || '';
  const listeners = new Map();

  function notifyHost(event, payload) {{
    try {{
      const msg = {{ source: 'moyu_plugin_sandbox', type: event, payload: payload || {{}} }};
      const serialized = JSON.stringify(msg);
      if (window.chrome && window.chrome.webview && typeof window.chrome.webview.postMessage === 'function') {{
        window.chrome.webview.postMessage(serialized);
      }} else if (window.MoyuAndroidBridge && typeof window.MoyuAndroidBridge.postMessage === 'function') {{
        window.MoyuAndroidBridge.postMessage(serialized);
      }} else if (window.parent && window.parent !== window) {{
        window.parent.postMessage(serialized, '*');
      }}
    }} catch (_) {{}}
  }}

  const _MOYU_BOUND_WIN_FNS = new Set([
    'fetch', 'setTimeout', 'clearTimeout', 'setInterval', 'clearInterval',
    'requestAnimationFrame', 'cancelAnimationFrame', 'getComputedStyle', 'matchMedia',
    'addEventListener', 'removeEventListener', 'dispatchEvent', 'postMessage',
    'atob', 'btoa', 'scrollTo', 'scrollBy', 'scroll', 'alert', 'confirm', 'prompt',
  ]);
  let _moyuSafeWin = window;
  try {{
    _moyuSafeWin = new Proxy(window, {{
      get(target, prop) {{
        if (prop === 'parent' || prop === 'top' || prop === 'window' || prop === 'self' || prop === 'globalThis') {{
          return _moyuSafeWin;
        }}
        if (prop === 'frameElement') return null;
        const val = Reflect.get(target, prop);
        if (typeof val === 'function' && _MOYU_BOUND_WIN_FNS.has(String(prop))) {{
          return val.bind(target);
        }}
        return val;
      }},
      set(target, prop, value) {{
        return Reflect.set(target, prop, value);
      }},
    }});
  }} catch (_) {{
    _moyuSafeWin = window;
  }}
  window.__MOYU_SAFE_WIN__ = _moyuSafeWin;

  // 轻量 Lodash 兼容层（供 MVU / 前端状态栏脚本使用 _.get / _.set / _.cloneDeep / _.merge）
  function splitPath(p) {{
    if (Array.isArray(p)) return p.map(String);
    return String(p || '').replace(/\\[(\\d+|['"][^'"]+['"])\\]/g, '.$1').replace(/['"]/g, '').split('.').filter(Boolean);
  }}
  const _ = {{
    cloneDeep: (v) => v === undefined ? undefined : JSON.parse(JSON.stringify(v)),
    get: (obj, path, defVal) => {{
      const segs = splitPath(path);
      let cur = obj;
      for (const s of segs) {{
        if (cur == null || typeof cur !== 'object' || !(s in cur)) return defVal;
        cur = cur[s];
      }}
      return cur === undefined ? defVal : cur;
    }},
    set: (obj, path, val) => {{
      if (!obj || typeof obj !== 'object') return obj;
      const segs = splitPath(path);
      let cur = obj;
      for (let i = 0; i < segs.length - 1; i++) {{
        const s = segs[i];
        if (!cur[s] || typeof cur[s] !== 'object') cur[s] = /^\\d+$/.test(segs[i + 1]) ? [] : {{}};
        cur = cur[s];
      }}
      if (segs.length) cur[segs[segs.length - 1]] = val;
      return obj;
    }},
    has: (obj, path) => _.get(obj, path, '__MOYU_MISSING__') !== '__MOYU_MISSING__',
    merge: (target, ...sources) => {{
      const out = target && typeof target === 'object' ? target : {{}};
      for (const src of sources) {{
        if (!src || typeof src !== 'object') continue;
        for (const [k, v] of Object.entries(src)) {{
          if (v && typeof v === 'object' && !Array.isArray(v) && out[k] && typeof out[k] === 'object' && !Array.isArray(out[k])) {{
            _.merge(out[k], v);
          }} else {{
            out[k] = _.cloneDeep(v);
          }}
        }}
      }}
      return out;
    }},
    isEqual: (a, b) => JSON.stringify(a) === JSON.stringify(b),
  }};
  window._ = _;

  // 轻量 jQuery DOM 兼容层（支持常用 $() / .on / .text / .html / .val / .append / .find / .css / .toggleClass）
  function makeJq(els) {{
    const arr = Array.from(els || []).filter(Boolean);
    const api = Object.assign(arr, {{
      each(fn) {{ arr.forEach((el, i) => fn.call(el, i, el)); return api; }},
      on(ev, fn) {{ arr.forEach(el => String(ev).split(/\\s+/).forEach(e => e && el.addEventListener(e, fn))); return api; }},
      off(ev, fn) {{ arr.forEach(el => String(ev).split(/\\s+/).forEach(e => e && el.removeEventListener(e, fn))); return api; }},
      click(fn) {{ return fn ? api.on('click', fn) : (arr.forEach(el => el.click && el.click()), api); }},
      find(sel) {{
        const found = [];
        arr.forEach(el => el.querySelectorAll && found.push(...el.querySelectorAll(sel)));
        return makeJq(found);
      }},
      text(val) {{
        if (val === undefined) return arr[0] ? (arr[0].textContent || '') : '';
        arr.forEach(el => {{ el.textContent = String(val); }});
        return api;
      }},
      html(val) {{
        if (val === undefined) return arr[0] ? (arr[0].innerHTML || '') : '';
        arr.forEach(el => {{ el.innerHTML = String(val); }});
        return api;
      }},
      val(v) {{
        if (v === undefined) return arr[0] ? arr[0].value : '';
        arr.forEach(el => {{ el.value = v; }});
        return api;
      }},
      append(child) {{
        arr.forEach(el => {{
          if (typeof child === 'string') el.insertAdjacentHTML('beforeend', child);
          else if (child instanceof Node) el.appendChild(child);
          else if (Array.isArray(child)) child.forEach(c => c instanceof Node && el.appendChild(c));
        }});
        return api;
      }},
      empty() {{ arr.forEach(el => {{ el.innerHTML = ''; }}); return api; }},
      remove() {{ arr.forEach(el => el.remove && el.remove()); return api; }},
      show() {{ arr.forEach(el => {{ el.style.display = ''; }}); return api; }},
      hide() {{ arr.forEach(el => {{ el.style.display = 'none'; }}); return api; }},
      toggle() {{ arr.forEach(el => {{ el.style.display = el.style.display === 'none' ? '' : 'none'; }}); return api; }},
      addClass(c) {{ arr.forEach(el => String(c).split(/\\s+/).forEach(k => k && el.classList.add(k))); return api; }},
      removeClass(c) {{ arr.forEach(el => String(c).split(/\\s+/).forEach(k => k && el.classList.remove(k))); return api; }},
      toggleClass(c) {{ arr.forEach(el => String(c).split(/\\s+/).forEach(k => k && el.classList.toggle(k))); return api; }},
      css(k, v) {{
        if (typeof k === 'object' && k) {{
          arr.forEach(el => Object.assign(el.style, k));
        }} else if (v === undefined) {{
          return arr[0] ? getComputedStyle(arr[0])[k] : '';
        }} else {{
          arr.forEach(el => {{ el.style[k] = v; }});
        }}
        return api;
      }},
      attr(k, v) {{
        if (v === undefined) return arr[0] ? arr[0].getAttribute(k) : undefined;
        arr.forEach(el => el.setAttribute(k, String(v)));
        return api;
      }},
      prop(k, v) {{
        if (v === undefined) return arr[0] ? arr[0][k] : undefined;
        arr.forEach(el => {{ el[k] = v; }});
        return api;
      }},
    }});
    return api;
  }}
  function $(sel) {{
    if (typeof sel === 'function') {{
      if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', sel);
      else sel();
      return makeJq([document]);
    }}
    if (typeof sel === 'string') {{
      const s = sel.trim();
      if (s.startsWith('<')) {{
        const tpl = document.createElement('template');
        tpl.innerHTML = s;
        return makeJq(tpl.content.childNodes);
      }}
      try {{ return makeJq(document.querySelectorAll(s)); }} catch (_) {{ return makeJq([]); }}
    }}
    if (sel instanceof Node || sel === window || sel === document) return makeJq([sel]);
    if (Array.isArray(sel)) return makeJq(sel);
    return makeJq([]);
  }}
  window.$ = window.jQuery = $;

  // 事件总线 + 变量双向持久层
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
    async emit(ev, ...args) {{
      const arr = listeners.get(ev) || [];
      for (const fn of [...arr]) {{
        try {{ await fn(...args); }} catch (err) {{ console.error('[CardEvent]', ev, err); }}
      }}
    }},
  }};
  const event_types = {{
    APP_READY: 'app_ready',
    CHAT_CHANGED: 'chat_id_changed',
    MESSAGE_RECEIVED: 'message_received',
    MESSAGE_SENT: 'message_sent',
    MESSAGE_EDITED: 'message_edited',
    GENERATION_ENDED: 'generation_ended',
  }};
  const tavern_events = Object.assign({{}}, event_types, {{ IFRAME_READY: 'iframe_ready' }});

  let localVars = _.cloneDeep(INITIAL.variables || {{}});
  if (!localVars.stat_data || typeof localVars.stat_data !== 'object') {{
    localVars.stat_data = _.cloneDeep(INITIAL.statData || {{}});
  }}
  let saveTimer = null;
  function schedulePersist(merge) {{
    clearTimeout(saveTimer);
    saveTimer = setTimeout(async () => {{
      try {{
        const resp = await fetch('./variables?stoken=' + encodeURIComponent(STOKEN), {{
          method: 'PUT',
          headers: {{ 'Content-Type': 'application/json', 'X-Plugin-Sandbox-Token': STOKEN }},
          body: JSON.stringify({{ variables: localVars, statData: localVars.stat_data || {{}}, merge: Boolean(merge) }}),
        }});
        if (resp.ok) notifyHost('state_synced', {{ ok: true }});
      }} catch (err) {{
        console.error('[CardVars]', err);
      }}
    }}, 350);
  }}

  const stContext = {{
    chat: INITIAL.chat || [],
    name1: INITIAL.userName || '旅人',
    name2: INITIAL.characterName || '角色',
    characterId: INITIAL.characterId || '',
    eventSource,
    event_types,
    chatMetadata: {{ variables: localVars }},
    substituteParams: (text) => String(text ?? '')
      .replace(/\\{{\\{{user\\}}\\}}/gi, INITIAL.userName || '旅人')
      .replace(/\\{{\\{{char\\}}\\}}/gi, INITIAL.characterName || '角色')
      .replace(/\\{{\\{{lastMessageId\\}}\\}}/gi, String(Math.max(0, (INITIAL.chat || []).length - 1))),
  }};
  window.SillyTavern = {{ getContext: () => stContext }};
  window.toastr = {{
    info: (m) => console.info('[Toast]', m),
    success: (m) => console.info('[Toast]', m),
    warning: (m) => console.warn('[Toast]', m),
    error: (m) => console.error('[Toast]', m),
  }};

  let buttonsState = Array.isArray(INITIAL.scriptButtons) ? INITIAL.scriptButtons.slice() : [];
  function getButtonEvent(name) {{
    return 'script_button_' + String(INITIAL.scriptId || 'card') + '_' + String(name || '');
  }}
  function renderButtons() {{
    const bar = document.getElementById('moyu_script_buttons_bar');
    if (!bar) return;
    const vis = buttonsState.filter(b => b && b.name && b.visible !== false);
    if (!vis.length) {{ bar.style.display = 'none'; return; }}
    bar.style.display = 'flex';
    bar.innerHTML = '<span style="opacity:0.72">卡片按钮：</span>';
    vis.forEach(b => {{
      const btn = document.createElement('button');
      btn.type = 'button';
      btn.textContent = b.name;
      btn.onclick = () => {{
        eventSource.emit(getButtonEvent(b.name));
        eventSource.emit(b.name);
      }};
      bar.appendChild(btn);
    }});
  }}

  window.TavernHelper = {{
    getVariables: () => _.cloneDeep(localVars),
    getAllVariables: () => _.cloneDeep(localVars),
    replaceVariables: (v) => {{
      localVars = _.cloneDeep(v && typeof v === 'object' ? v : {{}});
      schedulePersist(false);
    }},
    insertOrAssignVariables: (v) => {{
      _.merge(localVars, v && typeof v === 'object' ? v : {{}});
      schedulePersist(true);
    }},
    insertVariables: (v) => {{
      if (v && typeof v === 'object') {{
        Object.entries(v).forEach(([k, val]) => {{ if (!(k in localVars)) localVars[k] = _.cloneDeep(val); }});
        schedulePersist(true);
      }}
    }},
    updateVariablesWith: (updater) => {{
      if (typeof updater === 'function') {{
        const next = updater(_.cloneDeep(localVars));
        if (next && typeof next === 'object') {{
          localVars = next;
          schedulePersist(false);
        }}
      }}
      return _.cloneDeep(localVars);
    }},
    deleteVariable: (path) => {{
      const segs = splitPath(path);
      if (segs.length === 1) delete localVars[segs[0]];
      schedulePersist(false);
    }},
    getChatMessages: (range = '0-{{{{lastMessageId}}}}') => {{
      const arr = stContext.chat || [];
      if (!arr.length) return [];
      const resolved = typeof range === 'string' ? stContext.substituteParams(range).trim() : range;
      let start = 0, end = arr.length - 1;
      if (typeof resolved === 'number') {{
        const idx = resolved < 0 ? arr.length + resolved : resolved;
        start = end = Math.max(0, Math.min(arr.length - 1, idx));
      }} else if (typeof resolved === 'string' && /^-?\\d+$/.test(resolved)) {{
        const idx = parseInt(resolved, 10);
        const norm = idx < 0 ? arr.length + idx : idx;
        start = end = Math.max(0, Math.min(arr.length - 1, norm));
      }}
      const out = [];
      for (let i = start; i <= end; i++) {{
        const m = arr[i];
        out.push({{
          message_id: i,
          id: m.id || String(i),
          name: m.name || '',
          role: m.is_user ? 'user' : 'assistant',
          message: m.mes || '',
          swipes: m.swipes || [m.mes || ''],
          swipe_id: m.swipe_id || 0,
        }});
      }}
      return out;
    }},
    getLastMessageId: () => Math.max(0, (stContext.chat || []).length - 1),
    getCurrentMessageId: () => Math.max(0, (stContext.chat || []).length - 1),
    getScriptId: () => INITIAL.scriptId || 'card',
    getScriptName: () => INITIAL.scriptName || '角色状态栏',
    getScriptButtons: () => buttonsState.slice(),
    replaceScriptButtons: (btns) => {{
      if (Array.isArray(btns)) {{
        buttonsState = btns.map(b => typeof b === 'string' ? ({{ name: b, visible: true }}) : ({{ name: String(b?.name || ''), visible: b?.visible !== false }})).filter(b => b.name);
        renderButtons();
      }}
    }},
    appendInexistentScriptButtons: (btns) => {{
      if (!Array.isArray(btns)) return;
      const seen = new Set(buttonsState.map(b => b.name));
      btns.forEach(b => {{
        const name = typeof b === 'string' ? b : String(b?.name || '');
        if (name && !seen.has(name)) {{ seen.add(name); buttonsState.push({{ name, visible: b?.visible !== false }}); }}
      }});
      renderButtons();
    }},
    getButtonEvent,
    triggerSlash: async (cmd) => {{ notifyHost('slash_command', {{ command: String(cmd || '') }}); return ''; }},
    substitudeMacros: (s) => stContext.substituteParams(s),
    substituteMacros: (s) => stContext.substituteParams(s),
    eventOn: (ev, fn) => {{ eventSource.on(ev, fn); return {{ stop: () => eventSource.off(ev, fn) }}; }},
    eventOnce: (ev, fn) => {{ eventSource.once(ev, fn); return {{ stop: () => eventSource.off(ev, fn) }}; }},
    eventOff: (ev, fn) => eventSource.off(ev, fn),
    eventEmit: (ev, ...args) => eventSource.emit(ev, ...args),
    tavern_events,
    toastr: window.toastr,
  }};

  Object.assign(window, {{
    tavern_events,
    eventSource,
    event_types,
    eventOn: window.TavernHelper.eventOn,
    eventOnce: window.TavernHelper.eventOnce,
    eventOff: window.TavernHelper.eventOff,
    eventEmit: window.TavernHelper.eventEmit,
    getVariables: window.TavernHelper.getVariables,
    getAllVariables: window.TavernHelper.getAllVariables,
    replaceVariables: window.TavernHelper.replaceVariables,
    insertOrAssignVariables: window.TavernHelper.insertOrAssignVariables,
    insertVariables: window.TavernHelper.insertVariables,
    updateVariablesWith: window.TavernHelper.updateVariablesWith,
    deleteVariable: window.TavernHelper.deleteVariable,
    getChatMessages: window.TavernHelper.getChatMessages,
    getLastMessageId: window.TavernHelper.getLastMessageId,
    getCurrentMessageId: window.TavernHelper.getCurrentMessageId,
    getScriptId: window.TavernHelper.getScriptId,
    getScriptName: window.TavernHelper.getScriptName,
    getScriptButtons: window.TavernHelper.getScriptButtons,
    replaceScriptButtons: window.TavernHelper.replaceScriptButtons,
    appendInexistentScriptButtons: window.TavernHelper.appendInexistentScriptButtons,
    getButtonEvent: window.TavernHelper.getButtonEvent,
    triggerSlash: window.TavernHelper.triggerSlash,
    substitudeMacros: window.TavernHelper.substitudeMacros,
    substituteMacros: window.TavernHelper.substituteMacros,
  }});

  window.addEventListener('DOMContentLoaded', () => {{
    renderButtons();
    // 沙盒内外部图床 <img> 加载失败时自动走服务端安全图床代理兜底（解决 CORS / 防盗链 / 跨境图床加载失败）
    function attachImgProxyFallback(img) {{
      if (!img || img.dataset.moyuProxyBound) return;
      img.dataset.moyuProxyBound = '1';
      img.addEventListener('error', () => {{
        if (img.dataset.moyuProxied) return;
        const orig = img.getAttribute('src') || '';
        if (!/^https?:\\/\\//i.test(orig)) return;
        img.dataset.moyuProxied = '1';
        img.src = '/api/media/card-image-proxy?url=' + encodeURIComponent(orig) + '&chatId=' + encodeURIComponent(INITIAL.chatId || '') + '&stoken=' + encodeURIComponent(STOKEN);
      }});
    }}
    document.querySelectorAll('img').forEach(attachImgProxyFallback);
    try {{
      new MutationObserver((muts) => {{
        muts.forEach(m => m.addedNodes.forEach(n => {{
          if (n && n.nodeType === 1) {{
            if (n.tagName === 'IMG') attachImgProxyFallback(n);
            else if (n.querySelectorAll) n.querySelectorAll('img').forEach(attachImgProxyFallback);
          }}
        }}));
      }}).observe(document.body, {{ childList: true, subtree: true }});
    }} catch (_) {{}}
    setTimeout(async () => {{
      await eventSource.emit(event_types.APP_READY);
      await eventSource.emit(tavern_events.IFRAME_READY);
      if (INITIAL.autoButton) {{
        await eventSource.emit(getButtonEvent(INITIAL.autoButton));
        await eventSource.emit(INITIAL.autoButton);
      }}
    }}, 80);
  }});
}})();
</script>
</head>
<body>
<div id="moyu_script_buttons_bar"></div>
<div id="moyu_card_error"></div>
{body_content}
{extra_script_block}
</body>
</html>"""

    resp = HTMLResponse(content=html_doc)
    resp.set_cookie(
        key=_CARD_SANDBOX_COOKIE,
        value=fresh_token,
        httponly=True,
        samesite="lax",
        path=f"/api/chats/{sess.id}/card-sandbox",
    )
    resp.headers["X-Frame-Options"] = "SAMEORIGIN"
    resp.headers["Cache-Control"] = "no-store"
    return resp


# ─────────────────────────────────────────────────────────────────────────────
# 角色卡外链立绘/状态栏图床安全代理（防 SSRF + 仅允许真实图片 + 服务端落盘去重缓存）
# ─────────────────────────────────────────────────────────────────────────────

_ALLOWED_PROXY_IMAGE_MIMES = {
    "image/png",
    "image/jpeg",
    "image/jpg",
    "image/webp",
    "image/gif",
    "image/avif",
    "image/bmp",
}
_MAX_PROXY_IMAGE_BYTES = 12 * 1024 * 1024
_MAX_PROXY_CACHE_FILES = 240


def _sniff_image_mime(data: bytes) -> Optional[str]:
    if len(data) < 12:
        return None
    if data[:8] == b"\x89PNG\r\n\x1a\n":
        return "image/png"
    if data[:3] == b"\xff\xd8\xff":
        return "image/jpeg"
    if data[:6] in (b"GIF87a", b"GIF89a"):
        return "image/gif"
    if data[:4] == b"RIFF" and data[8:12] == b"WEBP":
        return "image/webp"
    if data[:2] == b"BM":
        return "image/bmp"
    if data[4:8] == b"ftyp" and any(tag in data[8:20] for tag in (b"avif", b"avis", b"mif1")):
        return "image/avif"
    return None


def _validate_public_image_url(raw_url: str) -> str:
    """严格 SSRF 防护：仅放行公网 HTTP(S) 图片链接，拒绝回环/内网/链路本地/元数据地址。"""
    clean = (raw_url or "").strip()
    if clean.startswith("//"):
        clean = "https:" + clean
    if not clean or len(clean) > 2048:
        raise HTTPException(status_code=400, detail="无效的图片链接")
    parsed = urlparse(clean)
    if parsed.scheme.lower() not in ("http", "https") or not parsed.hostname:
        raise HTTPException(status_code=400, detail="仅支持公网 HTTP/HTTPS 图片链接")
    host = parsed.hostname.strip().lower()
    if host in ("localhost", "localhost.localdomain") or host.endswith((".local", ".internal")):
        raise HTTPException(status_code=403, detail="禁止代理本机或内网地址")

    try:
        direct_ip = ipaddress.ip_address(host)
    except ValueError:
        direct_ip = None

    if direct_ip is not None:
        if not direct_ip.is_global:
            raise HTTPException(status_code=403, detail="禁止代理私有或保留 IP 地址")
        return clean

    try:
        infos = socket.getaddrinfo(host, parsed.port or (443 if parsed.scheme.lower() == "https" else 80), type=socket.SOCK_STREAM)
    except OSError as exc:
        raise HTTPException(status_code=502, detail=f"图片域名解析失败：{host}") from exc
    if not infos:
        raise HTTPException(status_code=502, detail=f"图片域名解析失败：{host}")
    for info in infos:
        ip_obj = ipaddress.ip_address(info[4][0])
        if not ip_obj.is_global:
            raise HTTPException(status_code=403, detail="目标域名解析至非公网地址，已拦截")
    return clean


def _proxy_cache_dir() -> Path:
    root = Path(get_settings().upload_dir).resolve().parent / "proxy_image_cache"
    root.mkdir(parents=True, exist_ok=True)
    return root


def _prune_proxy_cache(cache_dir: Path) -> None:
    try:
        files = sorted(
            (p for p in cache_dir.iterdir() if p.is_file() and p.suffix == ".bin"),
            key=lambda p: p.stat().st_mtime,
        )
        while len(files) > _MAX_PROXY_CACHE_FILES:
            victim = files.pop(0)
            victim.unlink(missing_ok=True)
            victim.with_suffix(".mime").unlink(missing_ok=True)
    except Exception:
        pass


def _authorize_image_proxy(
    db: Session,
    authorization: Optional[str],
    token: Optional[str],
    stoken: Optional[str],
    chat_id: Optional[str],
) -> None:
    # 1) 允许沙盒内自带的 chat 作用域令牌
    if stoken and chat_id:
        uid = decode_plugin_sandbox_token(stoken.strip(), _card_sandbox_scope_id(chat_id.strip()))
        if uid:
            u = db.get(User, uid)
            if u is not None and u.is_active:
                return
    # 2) 标准登录 Bearer 令牌（Header 或 query token，适配 Web/Android/Windows Image.network）
    raw_jwt = ""
    if authorization and authorization.lower().startswith("bearer "):
        raw_jwt = authorization[7:].strip()
    elif token:
        raw_jwt = token.strip()
    if not raw_jwt:
        raise HTTPException(status_code=401, detail="缺少图床代理鉴权令牌")
    claims = decode_access_token_claims(raw_jwt)
    if not claims:
        raise HTTPException(status_code=401, detail="鉴权令牌无效或已过期")
    u = db.get(User, str(claims.get("sub") or ""))
    if u is None or not u.is_active:
        raise HTTPException(status_code=401, detail="用户状态异常")
    if int(claims.get("tv") or 0) != int(getattr(u, "token_version", 0) or 0):
        raise HTTPException(status_code=401, detail="登录状态已失效")


@router.get("/api/media/card-image-proxy")
async def proxy_card_status_image(
    url: str = Query(..., min_length=8, max_length=2048),
    token: Optional[str] = Query(default=None),
    stoken: Optional[str] = Query(default=None),
    chatId: Optional[str] = Query(default=None),
    authorization: Optional[str] = Header(default=None, alias="Authorization"),
    db: Session = Depends(get_db),
):
    """安全代理角色卡状态栏 / 正文外链立绘（解决 Flutter Web CORS、防盗链 403 与海外图床直连慢问题）。"""
    _authorize_image_proxy(db, authorization, token, stoken, chatId)
    target_url = _validate_public_image_url(url)

    digest = hashlib.sha256(target_url.encode("utf-8")).hexdigest()
    cache_dir = _proxy_cache_dir()
    bin_path = cache_dir / f"{digest}.bin"
    mime_path = cache_dir / f"{digest}.mime"
    if bin_path.exists() and mime_path.exists():
        try:
            cached_mime = mime_path.read_text(encoding="utf-8").strip()
            cached_bytes = bin_path.read_bytes()
            if cached_mime in _ALLOWED_PROXY_IMAGE_MIMES and cached_bytes:
                return Response(
                    content=cached_bytes,
                    media_type=cached_mime,
                    headers={
                        "Cache-Control": "public, max-age=86400",
                        "X-Content-Type-Options": "nosniff",
                        "Access-Control-Allow-Origin": "*",
                    },
                )
        except Exception:
            pass

    headers = {
        "User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36",
        "Accept": "image/avif,image/webp,image/apng,image/*,*/*;q=0.8",
    }
    cur_url = target_url
    raw_bytes = bytearray()
    content_type = ""

    async with httpx.AsyncClient(timeout=httpx.Timeout(18.0, connect=8.0), follow_redirects=False) as client:
        for _hop in range(5):
            async with client.stream("GET", cur_url, headers=headers) as upstream:
                if upstream.status_code in (301, 302, 303, 307, 308):
                    loc = upstream.headers.get("location") or ""
                    if not loc:
                        raise HTTPException(status_code=502, detail="上游图床返回空重定向")
                    cur_url = _validate_public_image_url(urljoin(cur_url, loc))
                    continue
                if upstream.status_code >= 400:
                    raise HTTPException(status_code=502, detail=f"上游图床返回 HTTP {upstream.status_code}")
                content_type = (upstream.headers.get("content-type") or "").split(";", 1)[0].strip().lower()
                if content_type and (
                    content_type.startswith("text/")
                    or "svg" in content_type
                    or "html" in content_type
                    or "javascript" in content_type
                ):
                    raise HTTPException(status_code=415, detail="目标链接不是受支持的安全图片格式")
                raw_bytes.clear()
                async for chunk in upstream.aiter_bytes(65536):
                    raw_bytes.extend(chunk)
                    if len(raw_bytes) > _MAX_PROXY_IMAGE_BYTES:
                        raise HTTPException(status_code=413, detail="外链图片体积超过 12MB 上限")
                break
        else:
            raise HTTPException(status_code=502, detail="外链图片重定向次数过多")

    data = bytes(raw_bytes)
    sniffed = _sniff_image_mime(data)
    final_mime = sniffed or (content_type if content_type in _ALLOWED_PROXY_IMAGE_MIMES else None)
    if not final_mime:
        raise HTTPException(status_code=415, detail="无法验证目标资源为合法图片（PNG/JPG/WebP/GIF/AVIF）")
    if final_mime == "image/jpg":
        final_mime = "image/jpeg"

    try:
        tmp_bin = cache_dir / f"{digest}.tmp"
        tmp_bin.write_bytes(data)
        tmp_bin.replace(bin_path)
        mime_path.write_text(final_mime, encoding="utf-8")
        _prune_proxy_cache(cache_dir)
    except Exception:
        pass

    return Response(
        content=data,
        media_type=final_mime,
        headers={
            "Cache-Control": "public, max-age=86400",
            "X-Content-Type-Options": "nosniff",
            "Access-Control-Allow-Origin": "*",
        },
    )
