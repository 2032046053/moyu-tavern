from datetime import datetime, timedelta, timezone
from sqlalchemy import Numeric, cast, delete, func, update

from .admin_ops import check_user_daily_spend_limit
from ..engine.model_context import estimate_messages_tokens
from ..models.entities import User, WalletHold, WalletTransaction


def apply_wallet_delta(db, user_id, delta):
    """在调用方事务内原子增减余额，扣款时同时检查可用余额。"""
    balance = func.coalesce(User.wallet_balance, 0)
    updated = balance + delta
    if db.get_bind().dialect.name == "postgresql":
        # PostgreSQL 的两参数 round 只接受 numeric。
        updated = cast(updated, Numeric)
    stmt = update(User).where(User.id == user_id)
    if delta < 0:
        stmt = stmt.where(balance >= -delta)
    result = db.execute(
        stmt.values(wallet_balance=func.round(updated, 6))
        .execution_options(synchronize_session=False)
    )
    return result.rowcount == 1


def _return_holds(db, *conditions, record=True):
    # 删除与退款共享事务；并发恢复或重复取消只会有一个调用取到暂扣款项。
    rows = db.execute(delete(WalletHold).where(*conditions)
                      .returning(WalletHold.user_id, WalletHold.amount, WalletHold.request_id)).all()
    for user_id, amount, request_id in rows:
        if not apply_wallet_delta(db, user_id, amount):
            # SQLite 旧库可能没有启用外键检查，删除孤儿预留后继续恢复其余用户。
            continue
        if record:
            user = db.get(User, user_id)
            db.refresh(user)
            db.add(WalletTransaction(user_id=user_id, tx_type="hold_released", amount=0,
                   reserved_amount=amount, refunded_amount=amount, balance_after=user.wallet_balance,
                   description="已解除请求预留：" + request_id))
    return len(rows)


def recover_expired(db, user_id=None):
    conditions = [WalletHold.expires_at <= datetime.now(timezone.utc)]
    if user_id is not None:
        conditions.append(WalletHold.user_id == user_id)
    count = _return_holds(db, *conditions)
    db.commit()
    return count


def release_hold(db, user_id, request_id, *, record=True):
    return _return_holds(db, WalletHold.user_id == user_id, WalletHold.request_id == request_id, record=record)


def reserve(db, user_id, request_id, model, messages, max_output):
    input_price = max(0.0, model.input_price_per_m, model.cached_input_price_per_m)
    amount = round((estimate_messages_tokens(messages) * input_price +
                    max_output * max(0.0, model.output_price_per_m)) / 1_000_000, 6)
    if amount <= 0:
        return False
    recover_expired(db, user_id)
    if not apply_wallet_delta(db, user_id, -amount):
        db.rollback()
        user = db.get(User, user_id)
        if user is None:
            raise ValueError("用户已不存在")
        raise ValueError("余额不足以预留本次请求，请减少最大回复长度或充值")
    user = db.get(User, user_id)
    if user is None:
        db.rollback()
        raise ValueError("用户已不存在")
    try:
        check_user_daily_spend_limit(db, user)
    except Exception:
        db.rollback()
        raise
    db.add(WalletHold(request_id=request_id, user_id=user_id, amount=amount,
                      expires_at=datetime.now(timezone.utc) + timedelta(minutes=10)))
    try:
        db.commit()
    except Exception:
        db.rollback()
        raise
    return True


def estimate_request_cost(model, input_tokens: int, max_output: int, *, discount_rate: float = 1.0):
    """估算官方计量模型单次请求的最低费用、最高预留费用（与实际结算折扣一致）。"""
    in_tok = max(0, int(input_tokens or 0))
    out_tok = max(0, int(max_output or 0))
    input_price = max(0.0, float(model.input_price_per_m or 0.0))
    cached_price = max(0.0, float(model.cached_input_price_per_m or 0.0))
    output_price = max(0.0, float(model.output_price_per_m or 0.0))
    min_in_price = min(input_price, cached_price) if cached_price > 0 else input_price
    max_in_price = max(input_price, cached_price)
    factor = float(discount_rate or 1.0)
    if not (0.05 <= factor < 1.0):
        factor = 1.0
    min_cost = round(((in_tok * min_in_price) / 1_000_000) * factor, 6)
    max_cost = round(((in_tok * max_in_price + out_tok * output_price) / 1_000_000) * factor, 6)
    reserve_amount = round((in_tok * max_in_price + out_tok * output_price) / 1_000_000, 6)
    return {
        "minCost": min_cost,
        "maxCost": max_cost,
        "reserveAmount": reserve_amount,
    }
