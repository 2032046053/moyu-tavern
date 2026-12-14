from math import isfinite
from typing import Any, Dict, Optional
from fastapi import APIRouter, Depends, HTTPException
from pydantic import BaseModel, Field
from sqlalchemy import func, select, update
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session
from ..services.wallet_holds import apply_wallet_delta, recover_expired
from ..core.database import get_db
from ..core.rate_limit import clear_attempts, enforce_rate_limit, record_attempt
from ..core.security import get_current_user
from ..models.entities import (
    OfficialModel,
    RedeemVoucher,
    User,
    VoucherRedemption,
    WalletTransaction,
)
from .auth_routes import _serialize_user

router = APIRouter(prefix="/api/wallet", tags=["wallet"])


class RedeemVoucherRequest(BaseModel):
    code: str = Field(min_length=3, max_length=64)


class SelectChannelRequest(BaseModel):
    channelMode: str = Field(pattern="^(official|custom)$")
    officialModelId: Optional[str] = None


def positive_amount(value: float) -> float:
    amount = round(float(value or 0), 6)
    if not isfinite(amount) or amount <= 0:
        raise HTTPException(status_code=400, detail="金额保留六位小数后必须大于零")
    return amount


def _wallet_user(user: User) -> Dict[str, Any]:
    return {**_serialize_user(user), "walletBalance": round(float(user.wallet_balance or 0), 6)}


def serialize_public_official_model(m: OfficialModel) -> Dict[str, Any]:
    return {
        "id": m.id,
        "displayName": m.display_name,
        "modelName": m.model_name,
        "contextLimitTokens": m.context_limit_tokens,
        "inputPricePerM": round(float(m.input_price_per_m or 0.0), 6),
        "cachedInputPricePerM": round(float(m.cached_input_price_per_m or 0.0), 6),
        "outputPricePerM": round(float(m.output_price_per_m or 0.0), 6),
        "isEnabled": m.is_enabled,
    }


def serialize_wallet_tx(
    tx: WalletTransaction,
    user_info: Optional[Dict[str, str]] = None,
) -> Dict[str, Any]:
    data: Dict[str, Any] = {
        "id": tx.id,
        "userId": tx.user_id,
        "txType": tx.tx_type,
        "amount": round(float(tx.amount or 0.0), 6),
        "balanceAfter": round(float(tx.balance_after or 0.0), 6),
        "description": tx.description,
        "officialModelId": tx.official_model_id or "",
        "modelName": tx.model_name or "",
        "promptTokens": int(tx.prompt_tokens or 0),
        "cachedTokens": int(tx.cached_tokens or 0),
        "completionTokens": int(tx.completion_tokens or 0),
        "cacheHit": bool(tx.cache_hit),
        "cacheWriteTokens": tx.cache_write_tokens, "reservedAmount": tx.reserved_amount,
        "refundedAmount": tx.refunded_amount,
        "createdAt": tx.created_at.isoformat(),
    }
    if user_info is not None:
        data["userNickname"] = user_info.get("nickname", "")
        data["userEmail"] = user_info.get("email", "")
    return data


@router.get("/summary")
def get_wallet_summary(
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    recover_expired(db, current_user.id)
    official_models = db.scalars(
        select(OfficialModel)
        .where(OfficialModel.is_enabled.is_(True))
        .order_by(OfficialModel.sort_order.asc(), OfficialModel.created_at.desc())
    ).all()

    txs = db.scalars(
        select(WalletTransaction)
        .where(WalletTransaction.user_id == current_user.id)
        .order_by(WalletTransaction.created_at.desc())
        .limit(100)
    ).all()

    total_in = (
        db.scalar(
            select(func.sum(WalletTransaction.amount)).where(
                WalletTransaction.user_id == current_user.id,
                WalletTransaction.tx_type.in_(["recharge", "gift", "voucher"]),
            )
        )
        or 0.0
    )
    total_spent = (
        db.scalar(
            select(func.sum(WalletTransaction.amount)).where(
                WalletTransaction.user_id == current_user.id,
                WalletTransaction.tx_type == "usage",
            )
        )
        or 0.0
    )

    return {
        "balance": round(float(current_user.wallet_balance or 0.0), 6),
        "channelMode": current_user.llm_channel_mode or "custom",
        "officialModelId": current_user.official_model_id or "",
        "totalRecharged": round(float(total_in), 6),
        "totalSpent": round(abs(float(total_spent)), 6),
        "officialModels": [serialize_public_official_model(m) for m in official_models],
        "transactions": [serialize_wallet_tx(t) for t in txs],
    }


@router.post("/redeem")
def redeem_voucher_code(
    req: RedeemVoucherRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    enforce_rate_limit(
        "voucher_redeem_fail",
        current_user.id,
        max_attempts=10,
        window_seconds=600,
        detail="兑换码尝试错误次数过多，已触发防猜解保护",
        record_error_source="wallet.redeem",
    )
    clean_code = req.code.strip().upper()
    voucher = db.scalar(
        select(RedeemVoucher).where(RedeemVoucher.code == clean_code)
    )
    if not voucher or not voucher.is_active:
        record_attempt("voucher_redeem_fail", current_user.id, window_seconds=600)
        raise HTTPException(status_code=404, detail="兑换券不存在或已失效")
    amount = positive_amount(voucher.amount)
    result = db.execute(
        update(RedeemVoucher)
        .where(
            RedeemVoucher.id == voucher.id,
            RedeemVoucher.is_active.is_(True),
            RedeemVoucher.used_count < RedeemVoucher.max_uses,
        )
        .values(used_count=RedeemVoucher.used_count + 1)
        .execution_options(synchronize_session=False)
    )
    if result.rowcount != 1:
        db.rollback()
        record_attempt("voucher_redeem_fail", current_user.id, window_seconds=600)
        raise HTTPException(status_code=400, detail="该兑换券已领完或失效")

    db.add(VoucherRedemption(voucher_id=voucher.id, user_id=current_user.id))
    try:
        db.flush()
    except IntegrityError as exc:
        db.rollback()
        raise HTTPException(status_code=409, detail="您已经兑换过该兑换券，不可重复领取") from exc
    clear_attempts("voucher_redeem_fail", current_user.id)

    if not apply_wallet_delta(db, current_user.id, amount):
        db.rollback()
        raise HTTPException(status_code=404, detail="用户不存在")
    db.refresh(current_user)
    new_balance = current_user.wallet_balance
    tx = WalletTransaction(
        user_id=current_user.id,
        tx_type="voucher",
        amount=amount,
        balance_after=new_balance,
        description=f"兑换券入账（{voucher.code}）"
        + (f" - {voucher.note}" if voucher.note else ""),
    )
    db.add(tx)
    db.flush()
    response = {
        "ok": True,
        "amount": amount,
        "balance": new_balance,
        "transaction": serialize_wallet_tx(tx),
        "user": _wallet_user(current_user),
    }
    db.commit()
    return response


@router.post("/select-channel")
def select_llm_channel(
    req: SelectChannelRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    if req.channelMode == "official":
        target_id = (req.officialModelId or current_user.official_model_id or "").strip()
        om = db.get(OfficialModel, target_id) if target_id else None
        if not om or not om.is_enabled:
            om = db.scalar(
                select(OfficialModel)
                .where(OfficialModel.is_enabled.is_(True))
                .order_by(OfficialModel.sort_order.asc())
                .limit(1)
            )
        if not om:
            raise HTTPException(status_code=400, detail="当前暂无可用的官方自带模型")
        current_user.llm_channel_mode = "official"
        current_user.official_model_id = om.id
    else:
        current_user.llm_channel_mode = "custom"

    db.commit()
    db.refresh(current_user)
    return {"ok": True, "user": _wallet_user(current_user)}
