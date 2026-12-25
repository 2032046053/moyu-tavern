import base64
from datetime import datetime, timedelta, timezone
import hashlib
import hmac
import secrets
import struct
import time
from typing import List, Optional
from urllib.parse import quote
import jwt
from fastapi import Depends, HTTPException, status
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer
from sqlalchemy.orm import Session
from .config import get_settings
from .database import get_db
from ..models.entities import User

_PBKDF2_ITERATIONS = 600_000
_bearer_scheme = HTTPBearer(auto_error=False)


def hash_password(plain_password: str) -> str:
    salt = secrets.token_hex(16)
    dk = hashlib.pbkdf2_hmac(
        "sha256",
        plain_password.encode("utf-8"),
        bytes.fromhex(salt),
        _PBKDF2_ITERATIONS,
    )
    return f"pbkdf2_sha256${_PBKDF2_ITERATIONS}${salt}${dk.hex()}"


def verify_password(plain_password: str, stored_hash: str) -> bool:
    try:
        algo, iter_str, salt, expected_hex = stored_hash.split("$", 3)
        if algo != "pbkdf2_sha256":
            return False
        dk = hashlib.pbkdf2_hmac(
            "sha256",
            plain_password.encode("utf-8"),
            bytes.fromhex(salt),
            int(iter_str),
        )
        return hmac.compare_digest(dk.hex(), expected_hex)
    except Exception:
        return False


def create_access_token(user_id: str, token_version: int = 0) -> str:
    settings = get_settings()
    now = datetime.now(timezone.utc)
    payload = {
        "sub": user_id,
        "tv": int(token_version or 0),
        "iat": int(now.timestamp()),
        "exp": int(
            (now + timedelta(minutes=settings.jwt_expire_minutes)).timestamp()
        ),
    }
    return jwt.encode(
        payload,
        settings.jwt_secret,
        algorithm=settings.jwt_algorithm,
    )


def decode_access_token_claims(token: str) -> Optional[dict]:
    settings = get_settings()
    try:
        payload = jwt.decode(
            token,
            settings.jwt_secret,
            algorithms=[settings.jwt_algorithm],
        )
        # 严格拒绝 2FA 临时挑战令牌与插件沙盒隔离令牌冒充正式登录凭证
        if payload.get("typ") in ("2fa_challenge", "plugin_sandbox"):
            return None
        sub = str(payload.get("sub") or "")
        if not sub:
            return None
        return payload
    except jwt.PyJWTError:
        return None


def decode_access_token(token: str) -> Optional[str]:
    payload = decode_access_token_claims(token)
    if not payload:
        return None
    return str(payload.get("sub") or "") or None


def create_2fa_challenge_token(user_id: str) -> str:
    """签发 5 分钟有效的 2FA 登录二次验证临时令牌。"""
    settings = get_settings()
    now = datetime.now(timezone.utc)
    payload = {
        "sub": user_id,
        "typ": "2fa_challenge",
        "iat": int(now.timestamp()),
        "exp": int((now + timedelta(minutes=5)).timestamp()),
    }
    return jwt.encode(
        payload,
        settings.jwt_secret,
        algorithm=settings.jwt_algorithm,
    )


def decode_2fa_challenge_token(token: str) -> Optional[str]:
    settings = get_settings()
    try:
        payload = jwt.decode(
            token,
            settings.jwt_secret,
            algorithms=[settings.jwt_algorithm],
        )
        if payload.get("typ") != "2fa_challenge":
            return None
        return str(payload.get("sub") or "") or None
    except jwt.PyJWTError:
        return None


def create_plugin_sandbox_token(user_id: str, plugin_id: str, *, ttl_minutes: int = 360) -> str:
    """签发仅限单一第三方插件沙盒访问自身静态资源与状态接口的隔离令牌（不可访问主站任何其他 API）。"""
    settings = get_settings()
    now = datetime.now(timezone.utc)
    payload = {
        "sub": user_id,
        "pid": plugin_id,
        "typ": "plugin_sandbox",
        "iat": int(now.timestamp()),
        "exp": int((now + timedelta(minutes=ttl_minutes)).timestamp()),
    }
    return jwt.encode(
        payload,
        settings.jwt_secret,
        algorithm=settings.jwt_algorithm,
    )


def decode_plugin_sandbox_token(token: str, expected_plugin_id: str) -> Optional[str]:
    """校验插件沙盒令牌并返回绑定的 user_id；若插件 ID 不匹配或令牌类型不符立即拒绝。"""
    settings = get_settings()
    try:
        payload = jwt.decode(
            token,
            settings.jwt_secret,
            algorithms=[settings.jwt_algorithm],
        )
        if payload.get("typ") != "plugin_sandbox":
            return None
        if str(payload.get("pid") or "") != expected_plugin_id:
            return None
        return str(payload.get("sub") or "") or None
    except jwt.PyJWTError:
        return None


# ───────────────────────── RFC 6238 TOTP (2FA) 引擎 ─────────────────────────


def generate_totp_secret() -> str:
    """生成 160-bit Base32 密钥（32 字符，兼容全部主流验证器 APP）。"""
    return base64.b32encode(secrets.token_bytes(20)).decode("ascii").rstrip("=")


def build_otpauth_uri(
    secret: str,
    account_email: str,
    issuer: str = "MoyuTavern",
) -> str:
    label = quote(f"{issuer}:{account_email}")
    iss = quote(issuer)
    return (
        f"otpauth://totp/{label}?secret={secret}&issuer={iss}"
        "&algorithm=SHA1&digits=6&period=30"
    )


def generate_totp_code(
    secret: str,
    for_time: Optional[int] = None,
    period: int = 30,
    digits: int = 6,
) -> str:
    cleaned = secret.strip().replace(" ", "").upper()
    padded = cleaned + "=" * (-len(cleaned) % 8)
    key = base64.b32decode(padded, casefold=True)
    ts = int(time.time()) if for_time is None else int(for_time)
    counter = ts // period
    msg = struct.pack(">Q", counter)
    digest = hmac.new(key, msg, hashlib.sha1).digest()
    offset = digest[-1] & 0x0F
    code_int = (
        ((digest[offset] & 0x7F) << 24)
        | ((digest[offset + 1] & 0xFF) << 16)
        | ((digest[offset + 2] & 0xFF) << 8)
        | (digest[offset + 3] & 0xFF)
    )
    return str(code_int % (10**digits)).zfill(digits)


def verify_totp_code(
    secret: str,
    code: str,
    valid_window: int = 1,
    for_time: Optional[int] = None,
) -> bool:
    clean_code = "".join(ch for ch in (code or "") if ch.isdigit())
    if len(clean_code) != 6 or not secret.strip():
        return False
    now_ts = int(time.time()) if for_time is None else int(for_time)
    try:
        for delta in range(-valid_window, valid_window + 1):
            expected = generate_totp_code(secret, for_time=now_ts + delta * 30)
            if hmac.compare_digest(clean_code, expected):
                return True
    except Exception:
        return False
    return False


def generate_backup_codes(count: int = 8) -> List[str]:
    """生成 8 组形如 XXXX-XXXX 的一次性备用恢复码（避开易混淆字符 0/O/1/I）。"""
    alphabet = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"
    codes: List[str] = []
    for _ in range(count):
        part1 = "".join(secrets.choice(alphabet) for _ in range(4))
        part2 = "".join(secrets.choice(alphabet) for _ in range(4))
        codes.append(f"{part1}-{part2}")
    return codes


def hash_backup_code(code: str) -> str:
    normalized = "".join(ch for ch in (code or "").upper() if ch.isalnum())
    return hashlib.sha256(f"moyu_2fa_backup:{normalized}".encode("utf-8")).hexdigest()


def get_current_user(
    creds: Optional[HTTPAuthorizationCredentials] = Depends(_bearer_scheme),
    db: Session = Depends(get_db),
) -> User:
    if creds is None or not creds.credentials:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="未提供登录凭证，请先登录",
        )
    claims = decode_access_token_claims(creds.credentials)
    user_id = str(claims.get("sub") or "") if claims else None
    if not user_id or claims is None:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="登录状态已过期或无效，请重新登录",
        )
    user = db.get(User, user_id)
    if user is None:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="当前账号不存在",
        )
    if not user.is_active:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="该账号已被管理员停用",
        )
    token_tv = int(claims.get("tv", 0) or 0)
    current_tv = int(getattr(user, "token_version", 0) or 0)
    if token_tv != current_tv:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="当前登录会话已被吊销或密码已变更，请重新登录",
        )
    return user


def require_admin_user(
    current_user: User = Depends(get_current_user),
) -> User:
    if not current_user.is_admin:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="仅限馆长管理员访问此后台接口",
        )
    return current_user
