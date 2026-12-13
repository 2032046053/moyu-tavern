"""Start a loopback-only Moyu server with one explicitly authorized ChatGPT plan."""
import argparse
import base64
import hashlib
import json
import secrets
import time
import uuid
import webbrowser
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlencode, urlsplit

import httpx
import jwt
import uvicorn
from sqlalchemy import inspect, select

from app.core.database import SessionLocal, engine, run_lightweight_migrations
from app.models.entities import User
from app.services.chatgpt_plan import (
    DIRECT, ISSUER, RESOURCE, TOKEN_URL, LocalPlan, PlanError, PlanSession, connect,
    response_error, session_for,
)

DYNAMIC = "dynamic_agent_client"


def callback(params, state, previous):
    if not secrets.compare_digest(params.get("state", [""])[0].encode(), state.encode()):
        return None
    client = params.get("client_id", [previous])[0]
    if ("error" in params or not params.get("code") or not client or client == DYNAMIC
            or (previous and previous != client)):
        raise ValueError("授权取消或客户端信息无效")
    return client, params["code"][0]


def authorize(user_id, *, with_session=False):
    """Launchers request a shared session. Legacy callers receive the access string."""
    folder = Path("data/local-chatgpt")
    folder.mkdir(parents=True, exist_ok=True, mode=0o700)
    host = folder / "host"
    if not host.exists():
        host.write_text(uuid.uuid4().urn)
    profile = folder / (hashlib.sha256(user_id.encode()).hexdigest() + ".json")
    saved = json.loads(profile.read_text()) if profile.exists() else {}
    previous = saved.get("client_id")
    state, nonce, verifier = [secrets.token_urlsafe(48) for _ in range(3)]
    challenge = base64.urlsafe_b64encode(hashlib.sha256(verifier.encode()).digest()).decode().rstrip("=")
    result = []

    class Handler(BaseHTTPRequestHandler):
        def log_message(self, *args):
            pass

        def do_GET(self):
            url = urlsplit(self.path)
            if url.path != "/auth/callback":
                self.send_error(404)
                return
            try:
                value = callback(parse_qs(url.query), state, previous)
            except ValueError:
                result.append(None)
                self.send_error(400)
                return
            if not value:
                self.send_error(400)
                return
            result.append(value)
            self.send_response(200)
            self.send_header("Cache-Control", "no-store")
            self.send_header("Content-Type", "text/plain; charset=utf-8")
            self.end_headers()
            self.wfile.write("已收到回调，请返回墨屿酒馆终端查看授权结果。".encode())

    with HTTPServer(("127.0.0.1", 0), Handler) as server:
        redirect = f"http://127.0.0.1:{server.server_port}/auth/callback"
        params = dict(client_id=previous or DYNAMIC,
                      ext_agent_host_id=host.read_text().strip(), response_type="code",
                      redirect_uri=redirect, resource=RESOURCE, state=state, nonce=nonce,
                      scope="openid profile email offline_access resource.invoke " + DIRECT,
                      code_challenge_method="S256", code_challenge=challenge)
        if not previous:
            params["agent_name_hint"] = "Moyu Tavern"
        if not webbrowser.open(ISSUER + "/api/accounts/authorize?" + urlencode(params)):
            raise ValueError("无法打开系统浏览器")
        deadline = time.monotonic() + 180
        server.timeout = 1
        while not result and time.monotonic() < deadline:
            server.handle_request()
    if not result or not result[0]:
        raise ValueError("授权已取消或超时")
    client, code = result[0]
    response = httpx.post(TOKEN_URL, timeout=20,
                          data=dict(grant_type="authorization_code", client_id=client, code=code,
                                    redirect_uri=redirect, code_verifier=verifier, resource=RESOURCE))
    response.raise_for_status()
    grant = response.json()
    if DIRECT not in grant.get("scope", "").split():
        raise PlanError("未授予 ChatGPT 套餐使用权限，请重新授权并允许使用套餐", reauthorize=True)
    token = grant["id_token"]
    key = jwt.PyJWKClient(ISSUER + "/.well-known/jwks.json", timeout=10).get_signing_key_from_jwt(token)
    identity = jwt.decode(token, key.key, algorithms=["RS256"], audience=client, issuer=ISSUER,
                          options={"require": ["sub", "exp", "nonce", "iat"]})
    if identity["nonce"] != nonce or (previous and saved["sub"] != identity["sub"]):
        raise ValueError("授权身份不匹配")
    # Only trust claims from the verified ID token, never decode the access token.
    auth = identity.get("https://api.openai.com/auth")
    account = identity.get("chatgpt_account_id")
    if not account and isinstance(auth, dict):
        account = auth.get("chatgpt_account_id")
    if account and (not isinstance(account, str) or not account.isascii() or not account.isprintable()):
        raise ValueError("ChatGPT 账号标识无效")
    session = PlanSession(grant, client, account)
    profile.write_text(json.dumps({"sub": identity["sub"], "client_id": client}))
    return session if with_session else grant["access_token"]


def available_models(access):
    session = session_for(access)
    tokens = session.current()
    response = httpx.get(RESOURCE + "/models", headers=session.headers(tokens), timeout=20)
    if response.status_code == 401 and tokens.refresh:
        tokens = session.refresh(tokens)
        response = httpx.get(RESOURCE + "/models", headers=session.headers(tokens), timeout=20)
    if response.status_code != 200:
        raise response_error(response, tokens)
    return [m for m in response.json()["models"] if m.get("visibility") == "list" and m.get("slug")]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("email", help="本地酒馆账号邮箱")
    args = parser.parse_args()
    if engine.dialect.name != "sqlite" or not inspect(engine).has_table("users"):
        raise SystemExit("请先初始化本地 SQLite 酒馆并注册账号，详见 LOCAL_CHATGPT.md")
    run_lightweight_migrations()
    with SessionLocal() as db:
        uid = db.scalar(select(User.id).where(User.email == args.email.strip().lower(), User.is_active))
    if not uid:
        raise SystemExit("请先在本地酒馆注册该账号")
    print("仅本次运行生效。该账号角色对话将发送到 OpenAI，使用 ChatGPT 套餐，覆盖酒馆模型选择。")
    print("手动记忆草稿和已启用的自动摘要也会消耗套餐额度。")
    print("请在 ChatGPT 中检查额度及额外点数使用设置。退出本进程即可断开。")
    access = authorize(uid, with_session=True)
    models = available_models(access)
    if not models:
        raise SystemExit("当前账户无可选模型")
    for number, model in enumerate(models, 1):
        print(number, model.get("display_name") or model["slug"], model["slug"])
    choice = int(input("选择模型编号并回车启用订阅通道："))
    if not 1 <= choice <= len(models):
        raise SystemExit("模型编号无效")
    connect(LocalPlan(uid, models[choice - 1]["slug"], access))
    uvicorn.run("app.main:app", host="127.0.0.1", port=8000, proxy_headers=False)


if __name__ == "__main__":
    try:
        main()
    except (httpx.HTTPError, jwt.PyJWTError, KeyError, json.JSONDecodeError) as exc:
        raise SystemExit(f"ChatGPT 连接或验证失败（{type(exc).__name__}），未启动服务") from None
    except (PlanError, ValueError) as exc:
        raise SystemExit(str(exc)) from None
