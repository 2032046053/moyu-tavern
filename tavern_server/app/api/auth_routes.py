from typing import Optional
from fastapi import APIRouter, Depends, HTTPException, status
from pydantic import BaseModel, Field
from sqlalchemy import select
from sqlalchemy.orm import Session
from ..core.config import get_settings
from ..core.database import get_db
from ..core.security import (
    create_access_token,
    get_current_user,
    hash_password,
    verify_password,
)
from ..models.entities import User

router = APIRouter(prefix="/api/auth", tags=["auth"])


class RegisterRequest(BaseModel):
    nickname: str = Field(min_length=1, max_length=80)
    email: str = Field(min_length=3, max_length=160)
    password: str = Field(min_length=6, max_length=128)


class LoginRequest(BaseModel):
    email: str
    password: str


class UpdateProfileRequest(BaseModel):
    nickname: Optional[str] = None
    userPersona: Optional[str] = None
    avatarUrl: Optional[str] = None
    statusText: Optional[str] = None


class ChangePasswordRequest(BaseModel):
    oldPassword: str
    newPassword: str = Field(min_length=6, max_length=128)


class UpdateLlmConfigRequest(BaseModel):
    baseUrl: str = ""
    apiKey: str = ""
    model: str = ""


def _serialize_user(user: User) -> dict:
    return {
        "id": user.id,
        "nickname": user.nickname,
        "email": user.email,
        "userPersona": user.user_persona,
        "avatarUrl": user.avatar_url,
        "statusText": user.status_text,
        "isAdmin": user.is_admin,
        "isActive": user.is_active,
        "hasCustomLlm": bool(user.custom_llm_api_key),
        "customLlmBaseUrl": user.custom_llm_base_url,
        "customLlmModel": user.custom_llm_model,
    }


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
    new_user = User(
        email=clean_email,
        password_hash=hash_password(req.password),
        nickname=clean_name,
        user_persona=f"以「{clean_name}」之名游历各处酒馆的旅人。",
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
    token = create_access_token(user.id)
    return {"accessToken": token, "user": _serialize_user(user)}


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
    current_user.custom_llm_base_url = req.baseUrl.strip()
    if req.apiKey.strip():
        current_user.custom_llm_api_key = req.apiKey.strip()
    elif req.apiKey == "":
        current_user.custom_llm_api_key = ""
    current_user.custom_llm_model = req.model.strip()
    db.commit()
    db.refresh(current_user)
    return {"user": _serialize_user(current_user)}
