import json
from pathlib import Path
from typing import List, Optional
import uuid
from fastapi import APIRouter, Depends, File, HTTPException, UploadFile, status
import httpx
from pydantic import BaseModel, Field
from sqlalchemy import select
from sqlalchemy.orm import Session
from ..core.config import get_settings
from ..core.database import get_db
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


def _serialize_user(user: User) -> dict:
    try:
        saved_models = json.loads(user.custom_llm_models_json or "[]")
        if not isinstance(saved_models, list):
            saved_models = []
    except Exception:
        saved_models = []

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
        "availableLlmModels": [str(m) for m in saved_models if str(m).strip()],
        "walletBalance": round(float(user.wallet_balance or 0.0), 4),
        "llmChannelMode": user.llm_channel_mode or "custom",
        "officialModelId": user.official_model_id or "",
        "twoFactorEnabled": bool(user.totp_enabled),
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


@router.post("/register")
def register_user(req: RegisterRequest, db: Session = Depends(get_db)):
    clean_email = req.email.strip().lower()
    if "@" not in clean_email:
        raise HTTPException(status_code=400, detail="请输入有效的邮箱地址")

    existing = db.scalar(select(User).where(User.email == clean_email))
    if existing:
        raise HTTPException(status_code=409, detail="该邮箱已被注册，请直接登录")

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
    )
    db.add(new_user)
    db.commit()
    db.refresh(new_user)

    token = create_access_token(new_user.id)
    return {"accessToken": token, "user": _serialize_user(new_user)}


@router.post("/login")
def login_user(req: LoginRequest, db: Session = Depends(get_db)):
    clean_email = req.email.strip().lower()
    user = db.scalar(select(User).where(User.email == clean_email))
    if not user or not verify_password(req.password, user.password_hash):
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
            raise HTTPException(
                status_code=status.HTTP_401_UNAUTHORIZED,
                detail="动态验证码或备用恢复码不正确",
            )
        token = create_access_token(user.id)
        return {
            "accessToken": token,
            "user": _serialize_user(user),
            "usedBackupCode": used_backup,
            "remainingBackupCodes": len(_load_backup_hashes(user)),
        }

    token = create_access_token(user.id)
    return {"accessToken": token, "user": _serialize_user(user)}


@router.post("/login/verify-2fa")
def verify_2fa_login(req: Verify2faLoginRequest, db: Session = Depends(get_db)):
    user_id = decode_2fa_challenge_token(req.twoFactorToken)
    if not user_id:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="双重验证会话已过期，请重新输入账号密码登录",
        )
    user = db.get(User, user_id)
    if not user or not user.is_active:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="该账号不可用",
        )
    if not user.totp_enabled or not user.totp_secret:
        token = create_access_token(user.id)
        return {"accessToken": token, "user": _serialize_user(user)}

    ok, used_backup = _verify_user_2fa_code(user, req.code, db)
    if not ok:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="动态验证码或备用恢复码不正确，请重试",
        )
    token = create_access_token(user.id)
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
        current_user.custom_llm_model = req.model.strip()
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

    base_url = raw_url.rstrip("/")
    if base_url.endswith("/chat/completions"):
        base_url = base_url[: -len("/chat/completions")]
    elif base_url.endswith("/models"):
        base_url = base_url[: -len("/models")]

    candidate_endpoints = [f"{base_url}/models"]
    if not base_url.endswith("/v1"):
        candidate_endpoints.append(f"{base_url}/v1/models")

    headers = {"Accept": "application/json"}
    if api_key:
        headers["Authorization"] = f"Bearer {api_key}"

    last_err = ""
    raw_payload = None
    async with httpx.AsyncClient(timeout=18.0, follow_redirects=True) as client:
        for endpoint in candidate_endpoints:
            try:
                resp = await client.get(endpoint, headers=headers)
                if resp.status_code == 200:
                    raw_payload = resp.json()
                    if endpoint.endswith("/v1/models") and not base_url.endswith("/v1"):
                        base_url = f"{base_url}/v1"
                    break
                last_err = f"HTTP {resp.status_code}"
                try:
                    err_body = resp.json()
                    msg = (
                        err_body.get("error", {}).get("message")
                        if isinstance(err_body.get("error"), dict)
                        else err_body.get("detail") or err_body.get("message")
                    )
                    if msg:
                        last_err = f"{last_err}: {msg}"
                except Exception:
                    pass
            except Exception as exc:
                last_err = str(exc)

    if raw_payload is None:
        raise HTTPException(
            status_code=502,
            detail=f"查询模型列表失败（{last_err or '无法连接上游接口'}），请检查 URL 与 API Key",
        )

    items = []
    if isinstance(raw_payload, dict) and isinstance(raw_payload.get("data"), list):
        items = raw_payload["data"]
    elif isinstance(raw_payload, list):
        items = raw_payload

    models = []
    seen = set()
    for item in items:
        if isinstance(item, str):
            mid = item.strip()
            explicit_ctx = 0
        elif isinstance(item, dict):
            mid = str(item.get("id") or item.get("name") or "").strip()
            explicit_ctx = 0
            for k in ("context_length", "max_context_length", "input_token_limit", "context_window"):
                v = item.get(k)
                if isinstance(v, (int, float)) and int(v) >= 4096:
                    explicit_ctx = int(v)
                    break
        else:
            continue
        if not mid or mid in seen:
            continue
        seen.add(mid)
        models.append(
            {
                "id": mid,
                "contextTokens": explicit_ctx or infer_model_context_tokens(mid),
            }
        )

    models.sort(key=lambda x: x["id"].lower())
    if not models:
        raise HTTPException(status_code=404, detail="接口已连通，但未返回任何可用模型")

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
    upload_dir.mkdir(parents=True, exist_ok=True)
    out_name = f"img_{uuid.uuid4().hex[:14]}{suffix}"
    (upload_dir / out_name).write_bytes(data)
    return {"url": f"/uploads/{out_name}"}
