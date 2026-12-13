"""Private child of the Windows local window. Newline JSON over inherited pipes."""
import json
import os
from pathlib import Path
import secrets
import socket
import sys
import threading


def emit(**event):
    print(json.dumps(event, ensure_ascii=True), flush=True)


def serve(access, models):
    import uvicorn
    from sqlalchemy import select
    from app.core.database import Base, SessionLocal, engine, run_lightweight_migrations
    from app.core.security import create_access_token, hash_password
    from app.main import app
    from app.models.entities import User
    from app.services.chatgpt_plan import LocalPlan, connect

    if not models:
        emit(error="当前套餐没有可用模型")
        return
    emit(models=[m.get("display_name") or m["slug"] for m in models])
    choice = int(sys.stdin.readline())
    if not 0 <= choice < len(models):
        return
    model = models[choice]["slug"]
    Base.metadata.create_all(engine)
    run_lightweight_migrations()
    with SessionLocal() as db:
        email = "player@local.invalid"
        user = db.scalar(select(User).where(User.email == email))
        if user is None:
            user = User(email=email, nickname="本机旅人", password_hash=hash_password(secrets.token_urlsafe()))
            db.add(user)
            db.commit()
        connect(LocalPlan(user.id, model, access))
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
    home = Path(os.environ["LOCALAPPDATA"]) / "MoyuTavern" / "ChatGPT"
    home.mkdir(parents=True, exist_ok=True)
    os.chdir(home)
    os.environ.update(DATABASE_URL="sqlite:///./data/local.db", JWT_SECRET=secrets.token_urlsafe(48),
                      UPLOAD_DIR="./data/uploads", LLM_API_KEY="", CORS_ORIGINS="http://127.0.0.1")
    from local_chatgpt import authorize, available_models

    if sys.argv[1:] == ["--self-test"]:
        serve("offline", [{"slug": "offline"}])
        return
    access = authorize("windows-local")
    serve(access, available_models(access))


if __name__ == "__main__":
    try:
        main()
    except Exception as exc:
        emit(error="未能连接 ChatGPT，请检查网络、授权和套餐权限后重试", reason=type(exc).__name__)
        sys.exit(1)
