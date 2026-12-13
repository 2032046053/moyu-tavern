"""Private child of the Windows local window for Gemini (Antigravity) subscriptions.

Mirrors desktop_plan.py, but routes dialogue through the local `agy` CLI and
emits a `usage` event (remaining hours + weekly quota) for the frontend pill.

Newline JSON over inherited pipes:
  in : model index (one integer line)
  out: {"error": ...} | {"models": [...]} | {"usage": {...}} | {"port":..,"ticket":..,"model":..}
"""
import asyncio
import json
import os
from pathlib import Path
import secrets
import socket
import sys
import threading


def emit(**event):
    print(json.dumps(event, ensure_ascii=True), flush=True)


async def _probe():
    from app.services.gemini_plan import agy_available, query_usage
    ok, hint = await agy_available()
    if not ok:
        return None, hint
    usage = await query_usage()
    return usage, ""


def serve(user_id, model, effort):
    import uvicorn
    from sqlalchemy import select
    from app.core.database import Base, SessionLocal, engine, run_lightweight_migrations
    from app.core.security import create_access_token, hash_password
    from app.main import app
    from app.models.entities import User
    from app.services.gemini_plan import GeminiPlan, connect

    Base.metadata.create_all(engine)
    run_lightweight_migrations()
    with SessionLocal() as db:
        email = "player@local.invalid"
        user = db.scalar(select(User).where(User.email == email))
        if user is None:
            user = User(email=email, nickname="本机旅人", password_hash=hash_password(secrets.token_urlsafe()))
            db.add(user)
            db.commit()
        connect(GeminiPlan(user.id, model, effort))
        ticket = create_access_token(user.id)

    class LocalServer(uvicorn.Server):
        async def startup(self, sockets=None):
            await super().startup(sockets=sockets)
            if self.started:
                emit(port=listener.getsockname()[1], ticket=ticket, model=model)

    with socket.socket() as listener:
        listener.bind(("127.0.0.1", 0))
        server = LocalServer(uvicorn.Config(app, log_level="error", access_log=False,
                                            loop="asyncio", http="h11", ws="none", proxy_headers=False))

        def watch_window():
            sys.stdin.readline()
            server.should_exit = True

        threading.Thread(target=watch_window, daemon=True).start()
        server.run(sockets=[listener])


def main():
    home = Path(os.environ["LOCALAPPDATA"]) / "MoyuTavern" / "Gemini"
    home.mkdir(parents=True, exist_ok=True)
    os.chdir(home)
    os.environ.update(DATABASE_URL="sqlite:///./data/local.db", JWT_SECRET=secrets.token_urlsafe(48),
                      UPLOAD_DIR="./data/uploads", LLM_API_KEY="", CORS_ORIGINS="http://127.0.0.1")

    if sys.argv[1:] == ["--self-test"]:
        emit(models=["offline"])
        sys.stdin.readline()
        serve("offline", "offline", "low")
        return

    from app.services.gemini_plan import list_models

    usage, hint = asyncio.run(_probe())
    if usage is None:
        emit(error="未能连接反重力 CLI（agy）。请先安装 agy 并完成 Google / Gemini 登录", reason=hint or "unknown")
        return

    models = asyncio.run(list_models())
    if not models:
        emit(error="未获取到可用的 Gemini 模型列表，请检查 agy 登录与网络状态")
        return
    emit(models=[m["name"] for m in models])
    emit(usage=usage)

    try:
        line = sys.stdin.readline()
    except (EOFError, KeyboardInterrupt):
        return
    try:
        choice = int(line.strip())
    except ValueError:
        return
    if not 0 <= choice < len(models):
        return
    entry = models[choice]
    serve("windows-local", entry["model"], entry["effort"])


if __name__ == "__main__":
    try:
        main()
    except Exception as exc:
        emit(error="未能连接 Gemini 订阅，请检查 agy 登录状态、网络和额度后重试", reason=type(exc).__name__)
        sys.exit(1)
