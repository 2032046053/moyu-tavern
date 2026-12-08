from datetime import datetime, timedelta, timezone
from sqlalchemy import delete, update

from ..engine.model_context import estimate_messages_tokens
from ..models.entities import User, WalletHold, WalletTransaction


def _return_holds(db, *conditions, record=True):
    # 删除与退款共享事务；并发恢复或重复取消只会有一个调用取到暂扣款项。
    rows = db.execute(delete(WalletHold).where(*conditions)
                      .returning(WalletHold.user_id, WalletHold.amount, WalletHold.request_id)).all()
    for user_id, amount, request_id in rows:
        db.execute(update(User).where(User.id == user_id)
                   .values(wallet_balance=User.wallet_balance + amount))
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
    result = db.execute(update(User).where(User.id == user_id, User.wallet_balance >= amount)
                        .values(wallet_balance=User.wallet_balance - amount))
    if result.rowcount != 1:
        db.rollback()
        raise ValueError("余额不足以预留本次请求，请减少最大回复长度或充值")
    db.add(WalletHold(request_id=request_id, user_id=user_id, amount=amount,
                      expires_at=datetime.now(timezone.utc) + timedelta(minutes=10)))
    try:
        db.commit()
    except Exception:
        db.rollback()
        raise
    return True
