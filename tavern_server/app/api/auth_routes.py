from datetime import datetime, timezone
import json
from pathlib import Path
from typing import Any, Dict, List, Optional
import uuid
from fastapi import APIRouter, Body, Depends, File, HTTPException, Request, UploadFile, status
from pydantic import BaseModel, Field
from sqlalchemy import select
from sqlalchemy.orm import Session
from ..core.config import get_global_llm_models_list, get_settings
from ..core.database import get_db
from ..core.rate_limit import (
    clear_attempts,
    enforce_rate_limit,
    get_client_ip,
    record_attempt,
)
from ..services.desktop_prefs import (
    dump_desktop_prefs,
    merge_desktop_prefs,
    normalize_desktop_prefs,
)
from ..services.storage_manager import save_deduplicated_upload
from ..services.upstream_models import query_upstream_models
from ..core.security import (
    build_otpauth_uri,
    create_2fa_challenge_token,
    create_access_token,
    decode_2fa_challenge_token,
    generate_backup_codes,
    generate_totp_secret,
    get_current_user,
    hash_backup_code,
    hash_password,
    verify_password,
    verify_totp_code,
)
from ..engine.model_context import infer_model_context_tokens
from ..models.entities import User

router = APIRouter(prefix="/api/auth", tags=["auth"])


class RegisterRequest(BaseModel):
    nickname: str = Field(min_length=1, max_length=80)
    email: str = Field(min_length=3, max_length=160)
    password: str = Field(min_length=6, max_length=128)
    gender: str = ""  # "male" | "female" | ""


class LoginRequest(BaseModel):
    email: str
    password: str
    totpCode: str = ""


class Verify2faLoginRequest(BaseModel):
    twoFactorToken: str
    code: str


class Enable2faRequest(BaseModel):
    code: str


class Disable2faRequest(BaseModel):
    password: str
    code: str


class RegenerateBackupCodesRequest(BaseModel):
    code: str


class UpdateProfileRequest(BaseModel):
    nickname: Optional[str] = None
    userPersona: Optional[str] = None
    avatarUrl: Optional[str] = None
    statusText: Optional[str] = None
    gender: Optional[str] = None


class ChangePasswordRequest(BaseModel):
    oldPassword: str
    newPassword: str = Field(min_length=6, max_length=128)


class UpdateLlmConfigRequest(BaseModel):
    baseUrl: Optional[str] = None
    apiKey: Optional[str] = None
    model: Optional[str] = None
    availableModels: Optional[List[str]] = None
    clearApiKey: bool = False


class FetchLlmModelsRequest(BaseModel):
    baseUrl: str = ""
    apiKey: str = ""


class SavedLlmModelInput(BaseModel):
    id: str = Field(min_length=1, max_length=160)
    label: str = ""
    contextTokens: Optional[int] = None


class BatchSaveLlmModelsRequest(BaseModel):
    baseUrl: str = ""
    apiKey: str = ""
    models: List[SavedLlmModelInput] = Field(min_length=1, max_length=80)
    activateFirst: bool = True


class UpdateSavedLlmModelRequest(BaseModel):
    enabled: Optional[bool] = None
    activate: Optional[bool] = None
    label: Optional[str] = None


def _mask_secret(raw: str) -> str:
    key = (raw or "").strip()
    if len(key) >= 10:
        return f"{key[:4]}…{key[-4:]}"
    if key:
        return "已配置"
    return ""


def _clean_base_url(raw: str) -> str:
    clean_url = (raw or "").strip().rstrip("/")
    if clean_url.endswith("/chat/completions"):
        clean_url = clean_url[: -len("/chat/completions")]
    return clean_url


def _load_saved_llm_models(user: User) -> List[dict]:
    """读取用户保存的个人大模型条目列表（兼容旧版单渠道数据自动无损迁移）。"""
    raw_str = getattr(user, "saved_llm_models_json", "") or "[]"
    items: List[dict] = []
    try:
        parsed = json.loads(raw_str)
        if isinstance(parsed, list):
            for entry in parsed:
                if not isinstance(entry, dict):
                    continue
                model_id = str(entry.get("model") or "").strip()
                if not model_id:
                    continue
                item_id = str(entry.get("id") or "").strip() or f"ul_{uuid.uuid4().hex[:10]}"
                ctx = entry.get("contextTokens")
                try:
                    ctx_int = int(ctx) if ctx else infer_model_context_tokens(model_id)
                except (TypeError, ValueError):
                    ctx_int = infer_model_context_tokens(model_id)
                items.append(
                    {
                        "id": item_id,
                        "label": str(entry.get("label") or model_id).strip()[:120] or model_id,
                        "model": model_id,
                        "baseUrl": _clean_base_url(str(entry.get("baseUrl") or "")),
                        "apiKey": str(entry.get("apiKey") or "").strip(),
                        "contextTokens": max(4096, min(2097152, ctx_int)),
                        "enabled": bool(entry.get("enabled", True)),
                    }
                )
    except Exception:
        items = []

    # 兼容迁移：老账号已填过单套自定义模型但新列表为空时，自动投影成一条已启用记录
    if (
        not items
        and (user.custom_llm_api_key or "").strip()
        and (user.custom_llm_model or "").strip()
    ):
        legacy_model = user.custom_llm_model.strip()
        items.append(
            {
                "id": f"ul_legacy_{user.id[-6:]}",
                "label": legacy_model,
                "model": legacy_model,
                "baseUrl": _clean_base_url(user.custom_llm_base_url or ""),
                "apiKey": (user.custom_llm_api_key or "").strip(),
                "contextTokens": infer_model_context_tokens(legacy_model),
                "enabled": True,
            }
        )
    return items


GLOBAL_DEFAULT_LLM_ID = "__global_default__"


def _sync_saved_llm_to_user(
    user: User,
    items: List[dict],
    *,
    preferred_active_id: Optional[str] = None,
    force_custom_channel: bool = False,
) -> None:
    """持久化个人已保存大模型列表，并同步更新当前生效的 custom_llm_* 字段。"""
    trimmed = items[:120]
    user.saved_llm_models_json = json.dumps(trimmed, ensure_ascii=False)

    enabled_items = [x for x in trimmed if x.get("enabled", True)]
    current_active_id = (
        preferred_active_id
        if preferred_active_id is not None
        else (getattr(user, "active_saved_llm_id", "") or "")
    )
    if current_active_id == GLOBAL_DEFAULT_LLM_ID:
        # 玩家显式停留在站长全局默认兜底模型上：保留所有个人模型卡片不变，仅将当前槽位指向全局默认
        user.active_saved_llm_id = GLOBAL_DEFAULT_LLM_ID
        user.custom_llm_base_url = ""
        user.custom_llm_api_key = ""
        user.custom_llm_model = ""
        if force_custom_channel:
            user.llm_channel_mode = "custom"
    else:
        active_item = next(
            (x for x in enabled_items if x["id"] == current_active_id),
            None,
        )
        if active_item is None and enabled_items:
            # 优先匹配当前 custom_llm_model 同名已启用项，否则顺延第一条已启用模型
            active_item = next(
                (x for x in enabled_items if x["model"] == (user.custom_llm_model or "").strip()),
                enabled_items[0],
            )

        if active_item is not None:
            user.active_saved_llm_id = active_item["id"]
            user.custom_llm_base_url = active_item["baseUrl"]
            user.custom_llm_api_key = active_item["apiKey"]
            user.custom_llm_model = active_item["model"]
            if force_custom_channel:
                user.llm_channel_mode = "custom"
        else:
            user.active_saved_llm_id = ""
            # 全部已保存模型都关闭或删除时，清空自定义槽位以安全回退至站长全局保存的默认兜底模型
            user.custom_llm_base_url = ""
            user.custom_llm_model = ""
            user.custom_llm_api_key = ""

    # 同步可用模型清单为所有已启用模型（去重）
    seen = set()
    enabled_names: List[str] = []
    for x in enabled_items:
        m = x["model"]
        if m not in seen:
            seen.add(m)
            enabled_names.append(m)
    user.custom_llm_models_json = json.dumps(enabled_names[:200], ensure_ascii=False)


def _serialize_user(user: User) -> dict:
    saved_entries = _load_saved_llm_models(user)
    raw_active_id = (getattr(user, "active_saved_llm_id", "") or "").strip()
    enabled_entries = [x for x in saved_entries if x.get("enabled", True)]
    if raw_active_id == GLOBAL_DEFAULT_LLM_ID:
        active_saved_id = ""
    else:
        active_saved_id = raw_active_id
        if active_saved_id and not any(x["id"] == active_saved_id for x in enabled_entries):
            active_saved_id = ""
        if not active_saved_id and enabled_entries and (user.custom_llm_api_key or "").strip():
            matched = next(
                (x for x in enabled_entries if x["model"] == (user.custom_llm_model or "").strip()),
                enabled_entries[0],
            )
            active_saved_id = matched["id"]

    has_explicit_saved_store = False
    try:
        raw_saved_json = json.loads(getattr(user, "saved_llm_models_json", "") or "[]")
        if isinstance(raw_saved_json, list) and len(raw_saved_json) > 0:
            has_explicit_saved_store = True
    except Exception:
        has_explicit_saved_store = False

    if has_explicit_saved_store:
        seen = set()
        available_models: List[str] = []
        for x in enabled_entries:
            if x["model"] not in seen:
                seen.add(x["model"])
                available_models.append(x["model"])
    else:
        try:
            raw_models = json.loads(user.custom_llm_models_json or "[]")
            if not isinstance(raw_models, list):
                raw_models = []
        except Exception:
            raw_models = []
        available_models = [str(m) for m in raw_models if str(m).strip()]

    channel_mode = user.llm_channel_mode or "custom"
    masked_saved = [
        {
            "id": x["id"],
            "label": x["label"],
            "model": x["model"],
            "baseUrl": x["baseUrl"],
            "apiKeyMasked": _mask_secret(x.get("apiKey", "")),
            "hasApiKey": bool(x.get("apiKey", "")),
            "contextTokens": x["contextTokens"],
            "enabled": bool(x.get("enabled", True)),
            "isActive": bool(
                channel_mode != "official"
                and x.get("enabled", True)
                and x["id"] == active_saved_id
            ),
        }
        for x in saved_entries
    ]

    settings = get_settings()
    global_model_name = (settings.llm_model or "deepseek-chat").strip() or "deepseek-chat"
    global_models = get_global_llm_models_list(settings)
    raw_custom_model = (user.custom_llm_model or "").strip()
    is_global_active = bool(
        channel_mode != "official"
        and not (user.custom_llm_api_key or "").strip()
        and (not raw_custom_model or raw_custom_model in global_models)
    )
    active_global_model = (
        raw_custom_model if raw_custom_model in global_models else global_model_name
    )
    global_default_llm = {
        "id": GLOBAL_DEFAULT_LLM_ID,
        "label": "全局保存模型（永久兜底）",
        "model": active_global_model,
        "contextTokens": infer_model_context_tokens(active_global_model),
        "configured": bool((settings.llm_api_key or "").strip()),
        "isDefault": active_global_model == global_model_name,
        "isActive": is_global_active,
    }
    global_default_llms = [
        {
            "id": GLOBAL_DEFAULT_LLM_ID if m == global_model_name else f"{GLOBAL_DEFAULT_LLM_ID}::{m}",
            "label": "全局保存模型（永久兜底）" if m == global_model_name else "全局展示模型（永久兜底）",
            "model": m,
            "contextTokens": infer_model_context_tokens(m),
            "configured": bool((settings.llm_api_key or "").strip()),
            "isDefault": m == global_model_name,
            "isActive": bool(is_global_active and m == active_global_model),
        }
        for m in global_models
    ]

    return {
        "id": user.id,
        "nickname": user.nickname,
        "email": user.email,
        "userPersona": user.user_persona,
        "avatarUrl": user.avatar_url,
        "statusText": user.status_text,
        "gender": user.gender or "",
        "isAdmin": user.is_admin,
        "isActive": user.is_active,
        "hasCustomLlm": bool(user.custom_llm_api_key),
        "customLlmBaseUrl": user.custom_llm_base_url,
        "customLlmModel": user.custom_llm_model,
        "availableLlmModels": available_models,
        "savedLlmModels": masked_saved,
        "activeSavedLlmId": active_saved_id,
        "globalDefaultLlm": global_default_llm,
        "globalDefaultLlms": global_default_llms,
        "walletBalance": round(float(user.wallet_balance or 0.0), 4),
        "llmChannelMode": channel_mode,
        "officialModelId": user.official_model_id or "",
        "twoFactorEnabled": bool(user.totp_enabled),
        "desktopPrefs": normalize_desktop_prefs(getattr(user, "desktop_prefs_json", "{}")),
    }


def _load_backup_hashes(user: User) -> List[str]:
    try:
        arr = json.loads(user.totp_backup_codes_json or "[]")
        if isinstance(arr, list):
            return [str(x) for x in arr if str(x).strip()]
    except Exception:
        pass
    return []


def _verify_user_2fa_code(user: User, code: str, db: Session) -> tuple[bool, bool]:
    """校验用户 6 位 TOTP 动态码或一次性备用恢复码。返回 (是否通过, 是否消耗了备用码)。"""
    clean = (code or "").strip()
    if not clean:
        return False, False
    if verify_totp_code(user.totp_secret, clean):
        return True, False

    # 校验备用恢复码（一次性核销）
    hashes = _load_backup_hashes(user)
    target_hash = hash_backup_code(clean)
    for idx, h in enumerate(hashes):
        if h == target_hash:
            remaining = hashes[:idx] + hashes[idx + 1 :]
            user.totp_backup_codes_json = json.dumps(remaining, ensure_ascii=False)
            db.commit()
            return True, True
    return False, False


def _detect_client_platform(request: Optional[Request]) -> str:
    if request is None:
        return "web"
    header_plat = (request.headers.get("x-tavern-platform") or "").strip().lower()
    if header_plat in ("windows", "android", "ios", "web", "macos", "linux"):
        return header_plat
    ua = (request.headers.get("user-agent") or "").lower()
    if "android" in ua:
        return "android"
    if "iphone" in ua or "ipad" in ua:
        return "ios"
    if "dart/" in ua and "windows" in ua:
        return "windows"
    return "web"


def _touch_user_login(user: User, request: Optional[Request], db: Session) -> None:
    user.last_login_at = datetime.now(timezone.utc)
    user.last_client_platform = _detect_client_platform(request)
    db.commit()


@router.post("/register")
def register_user(req: RegisterRequest, request: Request, db: Session = Depends(get_db)):
    client_ip = get_client_ip(request)
    enforce_rate_limit(
        "register_ip",
        client_ip,
        max_attempts=40,
        window_seconds=900,
        detail="注册请求过于频繁",
        record_error_source="auth.register",
    )
    clean_email = req.email.strip().lower()
    if "@" not in clean_email:
        raise HTTPException(status_code=400, detail="请输入有效的邮箱地址")

    existing = db.scalar(select(User).where(User.email == clean_email))
    if existing:
        raise HTTPException(status_code=409, detail="该邮箱已被注册，请直接登录")

    record_attempt("register_ip", client_ip, window_seconds=900)

    settings = get_settings()
    # 首个注册用户或匹配馆长邮箱自动授予管理员权限
    any_user = db.scalar(select(User.id).limit(1))
    is_admin = (any_user is None) or (clean_email == settings.admin_email.lower())

    clean_name = req.nickname.strip()
    clean_gender = req.gender.strip().lower()
    if clean_gender not in ("male", "female"):
        clean_gender = ""
    new_user = User(
        email=clean_email,
        password_hash=hash_password(req.password),
        nickname=clean_name,
        user_persona=f"以「{clean_name}」之名游历各处酒馆的旅人。",
        gender=clean_gender,
        is_admin=is_admin,
        last_login_at=datetime.now(timezone.utc),
        last_client_platform=_detect_client_platform(request),
    )
    db.add(new_user)
    db.commit()
    db.refresh(new_user)

    token = create_access_token(new_user.id, token_version=new_user.token_version)
    return {"accessToken": token, "user": _serialize_user(new_user)}


@router.post("/login")
def login_user(req: LoginRequest, request: Request, db: Session = Depends(get_db)):
    clean_email = req.email.strip().lower()
    client_ip = get_client_ip(request)
    acct_key = f"{client_ip}:{clean_email}"
    enforce_rate_limit(
        "login_fail_acct",
        acct_key,
        max_attempts=8,
        window_seconds=600,
        detail="该账号密码错误次数过多，已触发安全保护",
        record_error_source="auth.login",
    )
    enforce_rate_limit(
        "login_fail_ip",
        client_ip,
        max_attempts=30,
        window_seconds=600,
        detail="当前网络登录失败次数过多",
        record_error_source="auth.login",
    )
    user = db.scalar(select(User).where(User.email == clean_email))
    if not user or not verify_password(req.password, user.password_hash):
        record_attempt("login_fail_acct", acct_key, window_seconds=600)
        record_attempt("login_fail_ip", client_ip, window_seconds=600)
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="账号或密码不正确",
        )
    if not user.is_active:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="该账号已被管理员停用",
        )

    if user.totp_enabled and user.totp_secret:
        if not req.totpCode.strip():
            return {
                "requires2fa": True,
                "twoFactorToken": create_2fa_challenge_token(user.id),
                "message": "该账号已开启双重验证，请输入 6 位动态验证码或备用恢复码",
            }
        ok, used_backup = _verify_user_2fa_code(user, req.totpCode, db)
        if not ok:
            record_attempt("login_fail_acct", acct_key, window_seconds=600)
            raise HTTPException(
                status_code=status.HTTP_401_UNAUTHORIZED,
                detail="动态验证码或备用恢复码不正确",
            )
        clear_attempts("login_fail_acct", acct_key)
        _touch_user_login(user, request, db)
        token = create_access_token(user.id, token_version=user.token_version)
        return {
            "accessToken": token,
            "user": _serialize_user(user),
            "usedBackupCode": used_backup,
            "remainingBackupCodes": len(_load_backup_hashes(user)),
        }

    clear_attempts("login_fail_acct", acct_key)
    _touch_user_login(user, request, db)
    token = create_access_token(user.id, token_version=user.token_version)
    return {"accessToken": token, "user": _serialize_user(user)}


@router.post("/login/verify-2fa")
def verify_2fa_login(req: Verify2faLoginRequest, request: Request, db: Session = Depends(get_db)):
    user_id = decode_2fa_challenge_token(req.twoFactorToken)
    if not user_id:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="双重验证会话已过期，请重新输入账号密码登录",
        )
    enforce_rate_limit(
        "2fa_fail",
        user_id,
        max_attempts=8,
        window_seconds=600,
        detail="双重验证码错误次数过多",
        record_error_source="auth.2fa",
    )
    user = db.get(User, user_id)
    if not user or not user.is_active:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="该账号不可用",
        )
    if not user.totp_enabled or not user.totp_secret:
        _touch_user_login(user, request, db)
        token = create_access_token(user.id, token_version=user.token_version)
        return {"accessToken": token, "user": _serialize_user(user)}

    ok, used_backup = _verify_user_2fa_code(user, req.code, db)
    if not ok:
        record_attempt("2fa_fail", user_id, window_seconds=600)
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="动态验证码或备用恢复码不正确，请重试",
        )
    clear_attempts("2fa_fail", user_id)
    _touch_user_login(user, request, db)
    token = create_access_token(user.id, token_version=user.token_version)
    return {
        "accessToken": token,
        "user": _serialize_user(user),
        "usedBackupCode": used_backup,
        "remainingBackupCodes": len(_load_backup_hashes(user)),
    }


@router.get("/2fa/status")
def get_2fa_status(current_user: User = Depends(get_current_user)):
    return {
        "enabled": bool(current_user.totp_enabled),
        "remainingBackupCodes": len(_load_backup_hashes(current_user)),
    }


@router.post("/2fa/setup")
def setup_2fa(
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """生成新的 TOTP 密钥与 otpauth URI（用户验证 6 位动态码后才正式启用）。"""
    if current_user.totp_enabled:
        raise HTTPException(status_code=400, detail="当前账号已开启双重验证，请先关闭后再重新绑定")
    secret = generate_totp_secret()
    current_user.totp_secret = secret
    db.commit()
    return {
        "secret": secret,
        "issuer": "MoyuTavern",
        "accountName": current_user.email,
        "otpauthUri": build_otpauth_uri(secret, current_user.email, issuer="MoyuTavern"),
    }


@router.post("/2fa/enable")
def enable_2fa(
    req: Enable2faRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """验证 6 位 TOTP 动态码并正式启用双重验证，同时签发 8 组一次性备用恢复码。"""
    if current_user.totp_enabled:
        raise HTTPException(status_code=400, detail="当前账号已开启双重验证")
    if not current_user.totp_secret:
        raise HTTPException(status_code=400, detail="请先获取验证器密钥后再绑定")
    if not verify_totp_code(current_user.totp_secret, req.code):
        raise HTTPException(status_code=400, detail="6 位动态验证码不正确，请确认手机时间准确后重试")

    backup_codes = generate_backup_codes(8)
    current_user.totp_enabled = True
    current_user.totp_backup_codes_json = json.dumps(
        [hash_backup_code(c) for c in backup_codes],
        ensure_ascii=False,
    )
    db.commit()
    db.refresh(current_user)
    return {
        "ok": True,
        "backupCodes": backup_codes,
        "user": _serialize_user(current_user),
    }


@router.post("/2fa/disable")
def disable_2fa(
    req: Disable2faRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """核验当前密码 + 动态码（或备用码）后关闭双重验证。"""
    if not current_user.totp_enabled:
        raise HTTPException(status_code=400, detail="当前账号未开启双重验证")
    if not verify_password(req.password, current_user.password_hash):
        raise HTTPException(status_code=400, detail="当前登录密码不正确")
    ok, _ = _verify_user_2fa_code(current_user, req.code, db)
    if not ok:
        raise HTTPException(status_code=400, detail="动态验证码或备用恢复码不正确")

    current_user.totp_enabled = False
    current_user.totp_secret = ""
    current_user.totp_backup_codes_json = "[]"
    db.commit()
    db.refresh(current_user)
    return {"ok": True, "user": _serialize_user(current_user)}


@router.post("/2fa/regenerate-backup-codes")
def regenerate_2fa_backup_codes(
    req: RegenerateBackupCodesRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    if not current_user.totp_enabled or not current_user.totp_secret:
        raise HTTPException(status_code=400, detail="当前账号尚未开启双重验证")
    if not verify_totp_code(current_user.totp_secret, req.code):
        raise HTTPException(status_code=400, detail="6 位动态验证码不正确")
    backup_codes = generate_backup_codes(8)
    current_user.totp_backup_codes_json = json.dumps(
        [hash_backup_code(c) for c in backup_codes],
        ensure_ascii=False,
    )
    db.commit()
    return {"ok": True, "backupCodes": backup_codes}


@router.get("/me")
def get_me(current_user: User = Depends(get_current_user)):
    return {"user": _serialize_user(current_user)}


@router.get("/desktop-prefs")
def get_desktop_prefs(current_user: User = Depends(get_current_user)):
    return {
        "desktopPrefs": normalize_desktop_prefs(
            getattr(current_user, "desktop_prefs_json", "{}")
        )
    }


@router.patch("/desktop-prefs")
def update_desktop_prefs(
    payload: Dict[str, Any] = Body(default_factory=dict),
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    merged = merge_desktop_prefs(
        getattr(current_user, "desktop_prefs_json", "{}"),
        payload,
    )
    current_user.desktop_prefs_json = dump_desktop_prefs(merged)
    db.commit()
    db.refresh(current_user)
    return {"desktopPrefs": merged}


@router.patch("/me")
def update_me(
    req: UpdateProfileRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    if req.nickname is not None and req.nickname.strip():
        current_user.nickname = req.nickname.strip()
    if req.userPersona is not None:
        current_user.user_persona = req.userPersona.strip()
    if req.avatarUrl is not None:
        current_user.avatar_url = req.avatarUrl.strip()
    if req.statusText is not None and req.statusText.strip():
        current_user.status_text = req.statusText.strip()
    if req.gender is not None:
        clean_gender = req.gender.strip().lower()
        current_user.gender = clean_gender if clean_gender in ("male", "female") else ""

    db.commit()
    db.refresh(current_user)
    return {"user": _serialize_user(current_user)}


@router.post("/change-password")
def change_password(
    req: ChangePasswordRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    if not verify_password(req.oldPassword, current_user.password_hash):
        raise HTTPException(status_code=400, detail="原密码输入不正确")
    current_user.password_hash = hash_password(req.newPassword)
    db.commit()
    return {"ok": True}


@router.patch("/llm-config")
def update_user_llm_config(
    req: UpdateLlmConfigRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    if req.baseUrl is not None:
        clean_url = req.baseUrl.strip().rstrip("/")
        if clean_url.endswith("/chat/completions"):
            clean_url = clean_url[: -len("/chat/completions")]
        current_user.custom_llm_base_url = clean_url
    if req.clearApiKey:
        current_user.custom_llm_api_key = ""
    elif req.apiKey is not None and req.apiKey.strip():
        current_user.custom_llm_api_key = req.apiKey.strip()
    if req.model is not None:
        target_model = req.model.strip()
        current_user.custom_llm_model = target_model
        # 若该模型属于用户已保存的多渠道模型库，同步切换到对应的专属 Base URL 与 API Key
        if target_model and req.baseUrl is None and req.apiKey is None:
            saved_items = _load_saved_llm_models(current_user)
            matched = next(
                (x for x in saved_items if x.get("enabled", True) and x["model"] == target_model),
                None,
            )
            if matched is not None:
                current_user.active_saved_llm_id = matched["id"]
                if matched["baseUrl"]:
                    current_user.custom_llm_base_url = matched["baseUrl"]
                if matched["apiKey"]:
                    current_user.custom_llm_api_key = matched["apiKey"]
    if req.availableModels is not None:
        cleaned = []
        seen = set()
        for m in req.availableModels:
            s = str(m).strip()
            if s and s not in seen:
                seen.add(s)
                cleaned.append(s)
        current_user.custom_llm_models_json = json.dumps(cleaned[:200], ensure_ascii=False)
    db.commit()
    db.refresh(current_user)
    return {"user": _serialize_user(current_user)}


@router.post("/llm-models/batch")
def batch_save_user_llm_models(
    req: BatchSaveLlmModelsRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """从一个 Key 下勾选 1 个或多个喜欢的模型批量保存为独立条目（默认全部启用）。"""
    saved_items = _load_saved_llm_models(current_user)
    base_url = _clean_base_url(req.baseUrl or current_user.custom_llm_base_url or "")
    api_key = (req.apiKey or "").strip() or (current_user.custom_llm_api_key or "").strip()
    if not api_key:
        # 若刚清空过当前槽位，尝试从同 baseUrl 的已保存条目继承密钥
        same_host = next(
            (x for x in saved_items if x["baseUrl"] == base_url and x.get("apiKey")),
            None,
        )
        if same_host:
            api_key = same_host["apiKey"]
    if not base_url:
        raise HTTPException(status_code=400, detail="请先填写大模型接口地址 (Base URL)")
    if not api_key:
        raise HTTPException(status_code=400, detail="请先填写对应的 API Key")

    first_added_id: Optional[str] = None
    added_count = 0
    updated_count = 0
    for item in req.models:
        model_id = item.id.strip()
        if not model_id:
            continue
        ctx = int(item.contextTokens or infer_model_context_tokens(model_id))
        label = (item.label or "").strip()[:120] or model_id
        # 相同 (baseUrl, model) 更新并默认重新启用，避免重复堆积
        existing = next(
            (x for x in saved_items if x["baseUrl"] == base_url and x["model"] == model_id),
            None,
        )
        if existing is not None:
            existing["apiKey"] = api_key
            existing["label"] = label
            existing["contextTokens"] = max(4096, min(2097152, ctx))
            existing["enabled"] = True
            if first_added_id is None:
                first_added_id = existing["id"]
            updated_count += 1
        else:
            new_id = f"ul_{uuid.uuid4().hex[:10]}"
            saved_items.append(
                {
                    "id": new_id,
                    "label": label,
                    "model": model_id,
                    "baseUrl": base_url,
                    "apiKey": api_key,
                    "contextTokens": max(4096, min(2097152, ctx)),
                    "enabled": True,
                }
            )
            if first_added_id is None:
                first_added_id = new_id
            added_count += 1

    saved_total = added_count + updated_count
    if saved_total == 0:
        raise HTTPException(status_code=400, detail="请至少勾选 1 个有效模型后再保存")

    preferred_id = (
        first_added_id
        if (req.activateFirst or not (getattr(current_user, "active_saved_llm_id", "") or "").strip())
        else None
    )
    _sync_saved_llm_to_user(
        current_user,
        saved_items,
        preferred_active_id=preferred_id,
        force_custom_channel=bool(req.activateFirst),
    )
    db.commit()
    db.refresh(current_user)
    return {
        "addedCount": added_count,
        "updatedCount": updated_count,
        "savedCount": saved_total,
        "user": _serialize_user(current_user),
    }


class UseGlobalLlmRequest(BaseModel):
    model: str = ""


@router.post("/llm-models/use-global")
def use_global_default_llm(
    req: Optional[UseGlobalLlmRequest] = Body(default=None),
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """一键切换为全局保存的兜底对话大模型（支持指定站长展示的全局多模型之一）。"""
    saved_items = _load_saved_llm_models(current_user)
    _sync_saved_llm_to_user(
        current_user,
        saved_items,
        preferred_active_id=GLOBAL_DEFAULT_LLM_ID,
        force_custom_channel=True,
    )
    requested_model = (req.model if req else "").strip()
    if requested_model:
        settings = get_settings()
        allowed = get_global_llm_models_list(settings)
        if requested_model not in allowed:
            raise HTTPException(status_code=400, detail="该模型不在全局展示模型列表中")
        default_model = (settings.llm_model or "").strip() or "deepseek-chat"
        current_user.custom_llm_model = (
            "" if requested_model == default_model else requested_model
        )
    db.commit()
    db.refresh(current_user)
    return {"user": _serialize_user(current_user)}


@router.patch("/llm-models/{item_id}")
def update_saved_llm_model(
    item_id: str,
    req: UpdateSavedLlmModelRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """单独启用/关闭、重命名或一键激活某条已保存的个人大模型。"""
    saved_items = _load_saved_llm_models(current_user)
    target = next((x for x in saved_items if x["id"] == item_id), None)
    if target is None:
        raise HTTPException(status_code=404, detail="未找到该已保存模型")

    if req.label is not None and req.label.strip():
        target["label"] = req.label.strip()[:120]
    if req.enabled is not None:
        target["enabled"] = bool(req.enabled)
    preferred_id: Optional[str] = None
    force_custom = False
    if req.activate:
        target["enabled"] = True
        preferred_id = target["id"]
        force_custom = True

    _sync_saved_llm_to_user(
        current_user,
        saved_items,
        preferred_active_id=preferred_id,
        force_custom_channel=force_custom,
    )
    db.commit()
    db.refresh(current_user)
    return {"user": _serialize_user(current_user)}


@router.delete("/llm-models/{item_id}")
def delete_saved_llm_model(
    item_id: str,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """删除某条已保存的个人大模型（若正处于使用中则自动顺延至下一条已启用模型）。"""
    saved_items = _load_saved_llm_models(current_user)
    remaining = [x for x in saved_items if x["id"] != item_id]
    if len(remaining) == len(saved_items):
        raise HTTPException(status_code=404, detail="未找到该已保存模型")

    _sync_saved_llm_to_user(current_user, remaining)
    db.commit()
    db.refresh(current_user)
    return {"user": _serialize_user(current_user)}


@router.post("/llm-models")
async def fetch_available_llm_models(
    req: FetchLlmModelsRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """根据用户输入的（或已保存的）OpenAI 兼容 Base URL 与 API Key 查询可用模型列表及各自上下文长度。"""
    settings = get_settings()
    raw_url = (
        req.baseUrl.strip()
        or current_user.custom_llm_base_url.strip()
        or settings.llm_base_url.strip()
    )
    api_key = (
        req.apiKey.strip()
        or current_user.custom_llm_api_key.strip()
        or settings.llm_api_key.strip()
    )
    if not raw_url:
        raise HTTPException(status_code=400, detail="请先填写接口地址 (Base URL)")

    result = await query_upstream_models(
        raw_url,
        api_key,
        require_non_empty=True,
    )
    models = result["models"]
    base_url = result["baseUrl"]

    # 若使用当前已保存的渠道查询，自动同步刷新该用户缓存的模型列表
    if not req.baseUrl.strip() and not req.apiKey.strip():
        current_user.custom_llm_models_json = json.dumps(
            [m["id"] for m in models[:200]], ensure_ascii=False
        )
        db.commit()

    return {"models": models, "baseUrl": base_url}


@router.post("/upload-image")
async def upload_user_image(
    file: UploadFile = File(...),
    _: User = Depends(get_current_user),
):
    """通用图片上传接口（供已登录用户在 APP 端从手机相册上传头像或角色立绘）。"""
    data = await file.read()
    if not data:
        raise HTTPException(status_code=400, detail="上传图片为空")
    if len(data) > 15 * 1024 * 1024:
        raise HTTPException(status_code=413, detail="图片大小不能超过 15MB")

    suffix = Path(file.filename or "image.jpg").suffix.lower()
    if suffix not in (".jpg", ".jpeg", ".png", ".webp", ".gif"):
        suffix = ".jpg"

    settings = get_settings()
    upload_dir = Path(settings.upload_dir)
    url, _ = save_deduplicated_upload(
        upload_dir,
        prefix="img",
        suffix=suffix,
        data=data,
        url_prefix="/uploads",
    )
    return {"url": url}


# ───────────────────────── 用户个人整号数据一键备份 / 迁移恢复 ─────────────────────────


@router.get("/me/export-bundle")
def export_user_personal_bundle(
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """导出当前用户的个人资产包（自建角色/私有世界书/提示词预设/玩家身份/快捷短语与外观偏好，不含任何密码与密钥）。"""
    from ..models.entities import (
        Character,
        PlayerPersona,
        PromptPreset,
        QuickReply,
        WorldbookPackage,
    )

    my_chars = db.scalars(
        select(Character)
        .where(Character.owner_id == current_user.id, Character.is_official.is_(False))
        .order_by(Character.created_at.asc())
    ).all()
    my_wbs = db.scalars(
        select(WorldbookPackage)
        .where(WorldbookPackage.creator_id == current_user.id, WorldbookPackage.is_official.is_(False))
        .order_by(WorldbookPackage.created_at.asc())
    ).all()
    my_presets = db.scalars(
        select(PromptPreset)
        .where(PromptPreset.owner_id == current_user.id, PromptPreset.is_official.is_(False))
        .order_by(PromptPreset.updated_at.asc())
    ).all()
    my_personas = db.scalars(
        select(PlayerPersona)
        .where(PlayerPersona.user_id == current_user.id)
        .order_by(PlayerPersona.sort_order.asc())
    ).all()
    my_quick = db.scalars(
        select(QuickReply).where(QuickReply.user_id == current_user.id)
    ).all()

    def _safe_json(raw: str, fallback: Any) -> Any:
        try:
            return json.loads(raw)
        except Exception:
            return fallback

    return {
        "schemaVersion": 1,
        "exportedAt": datetime.now(timezone.utc).isoformat(),
        "account": {
            "nickname": current_user.nickname,
            "userPersona": current_user.user_persona,
            "gender": current_user.gender,
            "desktopPrefs": normalize_desktop_prefs(current_user.desktop_prefs_json),
        },
        "characters": [
            {
                "name": c.name,
                "title": c.title,
                "tagline": c.tagline,
                "tags": _safe_json(c.tags_json, []),
                "systemPersona": c.system_persona,
                "openingMessage": c.opening_message,
                "alternateGreetings": _safe_json(getattr(c, "alternate_greetings_json", "[]") or "[]", []),
                "initialLocation": c.initial_location,
                "initialAffinity": c.initial_affinity,
                "enableStatusBar": c.enable_status_bar,
                "accentHex": c.accent_hex,
                "themeColors": _safe_json(c.theme_colors_json, ["#1F163D", "#392363", "#12182D"]),
                "portraitUrl": c.portrait_url,
                "portraitType": c.portrait_type,
                "portraitMeta": _safe_json(c.portrait_meta_json, {}),
                "voiceConfig": _safe_json(c.voice_config_json, {}),
                "embeddedLorebook": _safe_json(c.embedded_lorebook_json, []),
            }
            for c in my_chars
        ],
        "worldbooks": [
            {
                "title": w.title,
                "authorName": w.author_name,
                "summary": w.summary,
                "accentHex": w.accent_hex,
                "tags": _safe_json(w.tags_json, []),
                "entries": _safe_json(w.entries_json, []),
                "targetGender": w.target_gender,
            }
            for w in my_wbs
        ],
        "presets": [
            {
                "name": p.name,
                "description": p.description,
                "prompts": _safe_json(p.prompts_json, []),
                "sampling": _safe_json(p.sampling_json, {}),
            }
            for p in my_presets
        ],
        "personas": [
            {
                "name": ps.name,
                "description": ps.description,
                "avatarUrl": ps.avatar_url,
                "sortOrder": ps.sort_order,
                "injectionDepth": ps.injection_depth,
            }
            for ps in my_personas
        ],
        "quickReplies": [q.content for q in my_quick if (q.content or "").strip()],
    }


@router.post("/me/import-bundle")
def import_user_personal_bundle(
    payload: Dict[str, Any] = Body(...),
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """安全幂等导入个人资产备份包（按名称跳过已存在项，绝不影响其他账号或官方内容）。"""
    from ..models.entities import (
        Character,
        PlayerPersona,
        PromptPreset,
        QuickReply,
        UserWorldbookDownload,
        WorldbookPackage,
    )

    if not isinstance(payload, dict) or int(payload.get("schemaVersion") or 0) < 1:
        raise HTTPException(status_code=400, detail="备份文件格式无效或版本不受支持")

    counts = {
        "characters": 0,
        "worldbooks": 0,
        "presets": 0,
        "personas": 0,
        "quickReplies": 0,
    }

    # 1. 恢复自建角色（按 name 去重跳过）
    existing_char_names = {
        str(n).strip()
        for n in db.scalars(
            select(Character.name).where(
                Character.owner_id == current_user.id, Character.is_official.is_(False)
            )
        ).all()
    }
    raw_chars = payload.get("characters")
    if isinstance(raw_chars, list):
        for item in raw_chars[:80]:
            if not isinstance(item, dict):
                continue
            cname = str(item.get("name") or "").strip()[:100]
            if not cname or cname in existing_char_names:
                continue
            existing_char_names.add(cname)
            alts = item.get("alternateGreetings")
            clean_alts = (
                [str(x).strip() for x in alts if str(x or "").strip()][:20]
                if isinstance(alts, list)
                else []
            )
            db.add(
                Character(
                    owner_id=current_user.id,
                    name=cname,
                    title=str(item.get("title") or "导入备份角色")[:160],
                    tagline=str(item.get("tagline") or "")[:300],
                    tags_json=json.dumps(item.get("tags") if isinstance(item.get("tags"), list) else ["备份恢复"], ensure_ascii=False),
                    system_persona=str(item.get("systemPersona") or ""),
                    opening_message=str(item.get("openingMessage") or f"欢迎回来，我是{cname}。"),
                    alternate_greetings_json=json.dumps(clean_alts, ensure_ascii=False),
                    initial_location=str(item.get("initialLocation") or "酒馆内室")[:120],
                    initial_affinity=max(0, min(100, int(item.get("initialAffinity") or 60))),
                    enable_status_bar=bool(item.get("enableStatusBar", True)),
                    accent_hex=str(item.get("accentHex") or "#FB7299")[:16],
                    theme_colors_json=json.dumps(
                        item.get("themeColors") if isinstance(item.get("themeColors"), list) else ["#1F163D", "#392363", "#12182D"]
                    ),
                    portrait_url=str(item.get("portraitUrl") or "")[:512],
                    portrait_type=str(item.get("portraitType") or "image")[:24],
                    portrait_meta_json=json.dumps(item.get("portraitMeta") if isinstance(item.get("portraitMeta"), dict) else {}, ensure_ascii=False),
                    voice_config_json=json.dumps(item.get("voiceConfig") if isinstance(item.get("voiceConfig"), dict) else {}, ensure_ascii=False),
                    embedded_lorebook_json=json.dumps(item.get("embeddedLorebook") if isinstance(item.get("embeddedLorebook"), list) else [], ensure_ascii=False),
                    is_official=False,
                )
            )
            counts["characters"] += 1

    # 2. 恢复个人私有世界书
    existing_wb_titles = {
        str(t).strip()
        for t in db.scalars(
            select(WorldbookPackage.title).where(
                WorldbookPackage.creator_id == current_user.id,
                WorldbookPackage.is_official.is_(False),
            )
        ).all()
    }
    raw_wbs = payload.get("worldbooks")
    if isinstance(raw_wbs, list):
        for item in raw_wbs[:60]:
            if not isinstance(item, dict):
                continue
            title = str(item.get("title") or "").strip()[:160]
            if not title or title in existing_wb_titles:
                continue
            existing_wb_titles.add(title)
            wb = WorldbookPackage(
                creator_id=current_user.id,
                title=title,
                author_name=str(item.get("authorName") or current_user.nickname or "旅人")[:80],
                summary=str(item.get("summary") or "")[:500],
                accent_hex=str(item.get("accentHex") or "#FB7299")[:16],
                tags_json=json.dumps(item.get("tags") if isinstance(item.get("tags"), list) else ["备份恢复"], ensure_ascii=False),
                entries_json=json.dumps(item.get("entries") if isinstance(item.get("entries"), list) else [], ensure_ascii=False),
                is_official=False,
                is_published=False,
                is_private=True,
                target_gender=str(item.get("targetGender") or "male")[:16],
            )
            db.add(wb)
            db.flush()
            db.add(UserWorldbookDownload(user_id=current_user.id, worldbook_id=wb.id))
            counts["worldbooks"] += 1

    # 3. 恢复个人预设
    existing_preset_names = {
        str(n).strip()
        for n in db.scalars(
            select(PromptPreset.name).where(
                PromptPreset.owner_id == current_user.id,
                PromptPreset.is_official.is_(False),
            )
        ).all()
    }
    raw_presets = payload.get("presets")
    if isinstance(raw_presets, list):
        for item in raw_presets[:40]:
            if not isinstance(item, dict):
                continue
            pname = str(item.get("name") or "").strip()[:120]
            if not pname or pname in existing_preset_names:
                continue
            existing_preset_names.add(pname)
            db.add(
                PromptPreset(
                    owner_id=current_user.id,
                    name=pname,
                    description=str(item.get("description") or "")[:500],
                    prompts_json=json.dumps(item.get("prompts") if isinstance(item.get("prompts"), list) else [], ensure_ascii=False),
                    sampling_json=json.dumps(item.get("sampling") if isinstance(item.get("sampling"), dict) else {}, ensure_ascii=False),
                    is_official=False,
                )
            )
            counts["presets"] += 1

    # 4. 恢复玩家身份
    existing_persona_names = {
        str(n).strip()
        for n in db.scalars(
            select(PlayerPersona.name).where(PlayerPersona.user_id == current_user.id)
        ).all()
    }
    raw_personas = payload.get("personas")
    if isinstance(raw_personas, list):
        for item in raw_personas[:30]:
            if not isinstance(item, dict):
                continue
            name = str(item.get("name") or "").strip()[:80]
            if not name or name in existing_persona_names:
                continue
            existing_persona_names.add(name)
            db.add(
                PlayerPersona(
                    user_id=current_user.id,
                    name=name,
                    description=str(item.get("description") or ""),
                    avatar_url=str(item.get("avatarUrl") or "")[:512],
                    sort_order=int(item.get("sortOrder") or 100),
                    injection_depth=int(item.get("injectionDepth") if item.get("injectionDepth") is not None else -1),
                )
            )
            counts["personas"] += 1

    # 5. 恢复快捷短语
    existing_quick = {
        str(c).strip()
        for c in db.scalars(
            select(QuickReply.content).where(QuickReply.user_id == current_user.id)
        ).all()
    }
    raw_quick = payload.get("quickReplies")
    if isinstance(raw_quick, list):
        for text_item in raw_quick[:50]:
            s = str(text_item or "").strip()[:400]
            if not s or s in existing_quick:
                continue
            existing_quick.add(s)
            db.add(QuickReply(user_id=current_user.id, content=s))
            counts["quickReplies"] += 1

    # 6. 可选合并桌面工作台偏好
    acct = payload.get("account")
    if isinstance(acct, dict) and isinstance(acct.get("desktopPrefs"), dict):
        merged = merge_desktop_prefs(current_user.desktop_prefs_json, acct["desktopPrefs"])
        current_user.desktop_prefs_json = dump_desktop_prefs(merged)

    db.commit()
    return {"ok": True, "imported": counts}
