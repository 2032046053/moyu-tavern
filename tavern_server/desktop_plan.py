"""Private child of the Windows local window. Newline JSON over inherited pipes."""
import json
import os
from pathlib import Path
import secrets
import socket
import sys
import threading

from app.services.chatgpt_plan import PlanError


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


def serve_bridge(access, models):
    """无窗口本机推理桥接模式：仅在 127.0.0.1 暴露单端点流式转发，供主客户端无缝接入。"""
    from fastapi import FastAPI, Header, HTTPException
    from fastapi.responses import StreamingResponse
    from pydantic import BaseModel
    import uvicorn
    from app.services.chatgpt_plan import LocalPlan, session_for, stream as stream_chatgpt

    if not models:
        emit(error="当前套餐没有可用模型")
        return

    # Every model selection and request in this process shares token rotation.
    session = session_for(access)
    catalog = [
        {"slug": m["slug"], "name": m.get("display_name") or m["slug"]}
        for m in models
    ]
    emit(models=catalog)
    ticket = secrets.token_urlsafe(32)
    bridge_app = FastAPI()

    class BridgeStreamRequest(BaseModel):
        model: str
        messages: list

    @bridge_app.post("/api/bridge/stream")
    async def bridge_stream(
        req: BridgeStreamRequest,
        authorization: str = Header(default=""),
    ):
        token = authorization[7:] if authorization.startswith("Bearer ") else ""
        if not token or not secrets.compare_digest(token, ticket):
            raise HTTPException(status_code=401, detail="无效桥接令牌")

        async def event_gen():
            usage = {}
            inner = stream_chatgpt(
                LocalPlan("bridge", req.model.strip() or catalog[0]["slug"], session),
                req.messages,
                usage,
                None,
            )
            try:
                async for delta in inner:
                    yield f"event: chunk\ndata: {json.dumps({'delta': delta}, ensure_ascii=False)}\n\n"
                yield f"event: done\ndata: {json.dumps({'usage': usage}, ensure_ascii=False)}\n\n"
            except PlanError as exc:
                payload = {"message": str(exc)}
                if exc.reauthorize:
                    payload["reauthorize"] = True
                if exc.at_capacity:
                    payload["at_capacity"] = True
                yield f"event: error\ndata: {json.dumps(payload, ensure_ascii=False)}\n\n"
            except (ValueError, KeyError, TypeError):
                yield 'event: error\ndata: {"message":"ChatGPT 订阅请求或响应格式无效，请检查文本消息"}\n\n'
            except Exception:
                yield 'event: error\ndata: {"message":"ChatGPT 桥接请求失败，请检查网络后重试"}\n\n'
            finally:
                await inner.aclose()

        return StreamingResponse(event_gen(), media_type="text/event-stream")

    class BridgeServer(uvicorn.Server):
        async def startup(self, sockets=None):
            await super().startup(sockets=sockets)
            if self.started:
                emit(port=listener.getsockname()[1], ticket=ticket, bridge=True)

    with socket.socket() as listener:
        listener.bind(("127.0.0.1", 0))
        server = BridgeServer(uvicorn.Config(
            bridge_app,
            log_level="error",
            access_log=False,
            loop="asyncio",
            http="h11",
            ws="none",
            proxy_headers=False,
        ))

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

    args = set(sys.argv[1:])
    if "--bridge" in args:
        if "--self-test" in args:
            serve_bridge("offline", [{"slug": "offline", "display_name": "offline"}])
            return
        access = authorize("windows-local", with_session=True)
        serve_bridge(access, available_models(access))
        return

    if sys.argv[1:] == ["--self-test"]:
        serve("offline", [{"slug": "offline"}])
        return
    access = authorize("windows-local", with_session=True)
    serve(access, available_models(access))


if __name__ == "__main__":
    try:
        main()
    except PlanError as exc:
        emit(error=str(exc))
        sys.exit(1)
    except Exception as exc:
        emit(error="未能连接 ChatGPT，请检查网络、授权和套餐权限后重试", reason=type(exc).__name__)
        sys.exit(1)
