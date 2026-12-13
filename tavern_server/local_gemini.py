"""Start a loopback-only Moyu server with a Gemini (Antigravity) subscription channel.

Usage (from tavern_server, in an activated venv):

    python local_gemini.py player@example.com

The local `agy` CLI must already be installed and signed in to a Google / Gemini
account. Dialogue for the bound account is routed through `agy`, billing against
the Gemini subscription quota instead of API credits.
"""
import argparse
import asyncio

import uvicorn
from sqlalchemy import inspect, select

from app.core.database import SessionLocal, engine, run_lightweight_migrations
from app.models.entities import User
from app.services.gemini_plan import GeminiPlan, agy_available, connect, list_models


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("email", help="本地酒馆账号邮箱")
    args = parser.parse_args()
    if engine.dialect.name != "sqlite" or not inspect(engine).has_table("users"):
        raise SystemExit("请先初始化本地 SQLite 酒馆并注册账号，详见 LOCAL_CHATGPT.md")

    ok, hint = asyncio.run(agy_available())
    if not ok:
        raise SystemExit(f"反重力 CLI（agy）未就绪：{hint or '请先安装并登录 agy'}")

    run_lightweight_migrations()
    with SessionLocal() as db:
        uid = db.scalar(select(User.id).where(User.email == args.email.strip().lower(), User.is_active))
    if not uid:
        raise SystemExit("请先在本地酒馆注册该账号")

    print("仅本次运行生效。该账号角色对话将发送到 Google Gemini，使用 Antigravity 订阅额度，覆盖酒馆模型选择。")
    print("请在 Gemini / Antigravity 中检查订阅额度与使用设置。退出本进程即可断开。")

    models = asyncio.run(list_models())
    if not models:
        raise SystemExit("未获取到可用的 Gemini 模型列表，请检查 agy 登录与网络状态")

    for number, entry in enumerate(models, 1):
        print(number, entry["name"], entry["model"])
    choice = int(input("选择模型编号并回车启用订阅通道："))
    if not 1 <= choice <= len(models):
        raise SystemExit("模型编号无效")

    entry = models[choice - 1]
    connect(GeminiPlan(uid, entry["model"], entry["effort"]))
    uvicorn.run("app.main:app", host="127.0.0.1", port=8000, proxy_headers=False)


if __name__ == "__main__":
    try:
        main()
    except (ValueError, RuntimeError) as exc:
        raise SystemExit(str(exc)) from None
