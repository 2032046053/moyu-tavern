"""Per-process Gemini (Antigravity) subscription connection for the local launcher only.

Routes character dialogue through the local Google Antigravity CLI (`agy`),
billing against the user's Gemini subscription quota instead of API credits.

Mirrors app.services.chatgpt_plan for ChatGPT subscriptions; both expose the same
`connect` / `for_user` / `stream` surface so llm_client can branch to either.

The `agy` model catalog is fetched dynamically via `agy models` (format:
"<model-id>\\t<display-name>"), so it stays correct whether the user is on the
official Google subscription or a custom relay base URL.
"""
from __future__ import annotations

import asyncio
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
from dataclasses import dataclass
from typing import Any, AsyncGenerator, Dict, List, Optional, Sequence

from ..engine.preset_engine import is_suspicious_system_prefill
from .native_llm import merge_token_usage, token_count

_STREAM_LINE_LIMIT = 4 * 1024 * 1024  # 4 MiB，防止长剧情 JSON 行触发 64 KiB LimitOverrunError
_STREAM_TIMEOUT = 300.0
_EXIT_TIMEOUT = 5.0
_CAPACITY_HINTS = (
    "at capacity",
    "overloaded",
    "resource_exhausted",
    "too busy",
    "temporarily unavailable",
    "503",
    "529",
)


def _format_gemini_error(raw: str) -> str:
    clean = (raw or "").strip()
    lower = clean.lower()
    if any(hint in lower for hint in _CAPACITY_HINTS):
        return f"Gemini 所选模型当前算力满载或临时繁忙，请切换其他备用模型重试（{clean[:260]}）"
    return clean or "Gemini 返回错误"


@dataclass(frozen=True)
class GeminiPlan:
    user_id: str
    model: str
    effort: str = "auto"


_connection: Optional[GeminiPlan] = None


def connect(plan: GeminiPlan) -> None:
    """Register the per-process Gemini subscription connection (one per process)."""
    global _connection
    if _connection is not None or not all((plan.user_id, plan.model)):
        raise RuntimeError("无效或重复的本地 Gemini 授权")
    _connection = plan


def for_user(user: Any) -> Optional[GeminiPlan]:
    if _connection and getattr(user, "id", None) == _connection.user_id:
        return _connection
    return None


def resolve_agy() -> str:
    """Locate the agy executable, preferring an explicit env override then PATH."""
    explicit = os.environ.get("MOYU_AGY_BIN", "").strip()
    if explicit:
        return explicit
    found = shutil.which("agy")
    if found:
        return found
    if os.name == "nt":
        for candidate in (
            os.path.expandvars(r"%LOCALAPPDATA%\agy\bin\agy.exe"),
            os.path.expandvars(r"%APPDATA%\npm\agy.cmd"),
        ):
            if os.path.exists(candidate):
                return candidate
    return "agy"


def _safe_agy_cwd() -> str:
    """为 agy 进程提供独立的空工作目录，避免误扫描本地 SQLite 数据目录。"""
    local_app = os.environ.get("LOCALAPPDATA", "").strip()
    base = (Path(local_app) / "MoyuTavern" / "Gemini" / "workspace") if local_app else (
        Path(tempfile.gettempdir()) / "moyu-tavern-agy-workspace"
    )
    base.mkdir(parents=True, exist_ok=True)
    return str(base)


async def _spawn_agy(args: Sequence[str], *, cwd: Optional[str] = None) -> asyncio.subprocess.Process:
    """跨平台启动 agy 子进程：兼容 Windows .cmd 包装脚本、隐藏黑窗并放大行缓冲。"""
    cmd = resolve_agy()
    exec_argv: List[str]
    if os.name == "nt" and cmd.lower().endswith((".cmd", ".bat")):
        exec_argv = ["cmd.exe", "/c", cmd, *args]
    else:
        exec_argv = [cmd, *args]

    kwargs: Dict[str, Any] = {
        "stdin": asyncio.subprocess.PIPE,
        "stdout": asyncio.subprocess.PIPE,
        "stderr": asyncio.subprocess.PIPE,
        "limit": _STREAM_LINE_LIMIT,
    }
    if cwd:
        kwargs["cwd"] = cwd
    if os.name == "nt":
        kwargs["creationflags"] = getattr(subprocess, "CREATE_NO_WINDOW", 0)
    return await asyncio.create_subprocess_exec(*exec_argv, **kwargs)


async def _stop_agy(proc) -> None:
    if proc.returncode is not None:
        return
    try:
        proc.kill()
    except ProcessLookupError:
        pass
    try:
        await asyncio.wait_for(proc.wait(), timeout=_EXIT_TIMEOUT)
    except asyncio.TimeoutError:
        # 子进程或包装脚本持有管道时也不能无限等待。
        pass


async def _run_agy(args: Sequence[str], stdin_text: Optional[str] = None,
                   timeout: float = 60.0) -> tuple[int, str, str]:
    """Run agy and return (returncode, stdout, stderr)."""
    proc = await _spawn_agy(args)
    try:
        out, err = await asyncio.wait_for(
            proc.communicate(input=stdin_text.encode("utf-8") if stdin_text is not None else None),
            timeout=timeout,
        )
    finally:
        await _stop_agy(proc)
    return proc.returncode, out.decode("utf-8", errors="replace"), err.decode("utf-8", errors="replace")


async def agy_available() -> tuple[bool, str]:
    """Probe whether agy is installed and signed in."""
    try:
        code, out, err = await _run_agy(["login", "--status"], timeout=30)
        if code != 0:
            return False, (err.strip() or out.strip() or f"agy 返回码 {code}")
        return True, ""
    except FileNotFoundError:
        return False, "未找到 agy 命令行工具，请先在客户端下载并登录"
    except asyncio.TimeoutError:
        return False, "agy 响应超时"
    except Exception as exc:  # noqa: BLE001
        return False, f"agy 检查失败：{type(exc).__name__}"


async def list_models() -> List[Dict[str, Any]]:
    """Fetch the live model catalog from `agy models`.

    Each entry is {"model": "<id>", "name": "<display-name>", "effort": "<suffix-or-auto>"}.
    """
    try:
        code, out, err = await _run_agy(["models"], timeout=60)
    except FileNotFoundError:
        return []
    except asyncio.TimeoutError:
        return []
    if code != 0:
        return []
    models: List[Dict[str, Any]] = []
    for raw in out.splitlines():
        line = raw.strip()
        if not line or line.startswith("Fetching"):
            continue
        parts = line.split("\t", 1)
        if not parts:
            continue
        model = parts[0].strip()
        if not model:
            continue
        name = parts[1].strip() if len(parts) > 1 else model
        models.append({"model": model, "name": name, "effort": _effort_from_id(model)})
    return models


def _effort_from_id(model: str) -> str:
    lower = model.lower()
    for level in ("xhigh", "high", "medium", "low"):
        if lower.endswith("-" + level) or lower.endswith(level):
            return level
    return "auto"


async def query_usage() -> Dict[str, Any]:
    """Query the Gemini subscription quota snapshot from `agy usage --json`.

    Returns normalized fields consumed by the frontend floating pill:
      - remaining_5h_fraction: 0..1 remaining 5-hour limit (for the Gemini group)
      - remaining_weekly_fraction: 0..1 remaining weekly limit
      - groups: raw bucket list (fallback for richer display)
    """
    try:
        code, out, err = await _run_agy(["usage", "--output-format", "json"], timeout=60)
    except (FileNotFoundError, asyncio.TimeoutError):
        return {"error": "额度查询失败", "raw": None}
    if code != 0:
        return {"error": (err.strip() or "额度查询失败"), "raw": None}
    try:
        raw = json.loads(out)
    except json.JSONDecodeError:
        return {"error": "额度数据解析失败", "raw": out}
    return _normalize_usage(raw)


def _normalize_usage(raw: Any) -> Dict[str, Any]:
    """Normalize `agy usage --json` into stable pill fields."""
    if not isinstance(raw, dict):
        return {"error": "额度数据异常", "raw": raw}
    data = raw.get("command", {}).get("data", {}) if isinstance(raw.get("command"), dict) else {}
    groups = data.get("groups") if isinstance(data, dict) else None
    five_h: Optional[float] = None
    weekly: Optional[float] = None
    buckets_out: List[Dict[str, Any]] = []

    if isinstance(groups, list):
        for group in groups:
            if not isinstance(group, dict):
                continue
            for bucket in group.get("buckets", []) or []:
                if not isinstance(bucket, dict):
                    continue
                window = str(bucket.get("window") or "").lower()
                frac = bucket.get("remaining_fraction")
                entry = {
                    "id": bucket.get("id"),
                    "name": bucket.get("name"),
                    "window": window,
                    "remaining_fraction": frac,
                }
                buckets_out.append(entry)
                # 优先取 Gemini 组（第一组）的额度；后续组若缺失则回填
                if window == "5h" and five_h is None:
                    five_h = _as_float(frac)
                elif window == "weekly" and weekly is None:
                    weekly = _as_float(frac)

    return {
        "remaining_5h_fraction": five_h,
        "remaining_weekly_fraction": weekly,
        "buckets": buckets_out,
        "raw": raw,
    }


def _as_float(value: Any) -> Optional[float]:
    try:
        if value is None:
            return None
        f = float(value)
        return f if 0.0 <= f <= 1.0 else f / 100.0 if f <= 100.0 else None
    except (TypeError, ValueError):
        return None


def build_prompt(messages: Sequence[Dict[str, str]]) -> str:
    """Flatten OpenAI-format messages into a plain conversational prompt for agy."""
    system_parts: List[str] = []
    conversation: List[str] = []
    trailing_prefill = ""

    for idx, msg in enumerate(messages):
        if not msg or not isinstance(msg, dict):
            continue
        content = msg.get("content", "")
        if isinstance(content, list):
            content = "\n".join(
                p.get("text", "") for p in content
                if isinstance(p, dict) and p.get("type") == "text" and p.get("text")
            )
        content = str(content or "").strip()
        if not content:
            continue
        role = msg.get("role")
        if role in ("system", "developer"):
            if conversation:
                conversation.append(f"[System Instructions]\n{content}")
            else:
                system_parts.append(content)
        elif role == "user":
            conversation.append(f"User: {content}")
        elif role == "assistant":
            if idx == len(messages) - 1:
                trailing_prefill = content
            else:
                conversation.append(f"Assistant: {content}")

    sections: List[str] = []
    if system_parts:
        sections.append("[System Instructions]\n" + "\n\n".join(system_parts))
    if conversation:
        sections.append("[Chat History]\n" + "\n\n".join(conversation))
    if trailing_prefill:
        sections.append("[Continue from the following assistant start]\nAssistant: " + trailing_prefill)
    else:
        sections.append("Assistant:")
    return "\n\n".join(sections)


async def _write_prompt(stdin, prompt: str) -> None:
    try:
        stdin.write(prompt.encode("utf-8"))
        await stdin.drain()
    finally:
        stdin.close()


async def stream(
    plan: GeminiPlan,
    messages: Sequence[Dict[str, str]],
    usage: Optional[Dict[str, Any]],
    on_payload: Any,
    *,
    sampling: Optional[Dict[str, Any]] = None,
) -> AsyncGenerator[str, None]:
    """Stream character dialogue from agy, yielding text deltas.

    Parses agy's `--output-format stream-json` line protocol:
      - {"event":"step_update","step_update":{"text_delta":..., "usage":{...}}}
      - {"event":"result","result":{"status":..., "usage":{...}}}
    """
    eff_messages = list(messages)
    samp = sampling if isinstance(sampling, dict) else {}
    prefill = str(samp.get("assistant_prefill") or "")
    if (
        prefill.strip()
        and not is_suspicious_system_prefill(prefill)
        and (not eff_messages or eff_messages[-1].get("role") != "assistant")
    ):
        eff_messages.append({"role": "assistant", "content": prefill})
    prompt = build_prompt(eff_messages)
    effective_model = plan.model
    tm = str(samp.get("thinking_mode") or "follow").strip().lower()
    re_val = str(samp.get("reasoning_effort") or "").strip().lower()
    if re_val == "minimal":
        re_val = "low"
    if tm == "control" and re_val in ("low", "medium", "high", "xhigh"):
        low_m = effective_model.lower()
        for existing in ("-xhigh", "-high", "-medium", "-low"):
            if low_m.endswith(existing):
                effective_model = effective_model[: -len(existing)] + "-" + re_val
                break
    args: List[str] = [
        "--model", effective_model,
        "--output-format", "stream-json",
        "--input-format", "text",
        "--disable-slash-commands",
    ]

    if on_payload is not None:
        on_payload({"model": effective_model, "prompt": prompt})

    final_usage: Dict[str, Any] = {}
    yielded = False
    succeeded = False
    tasks = []
    loop = asyncio.get_running_loop()
    deadline = loop.time() + _STREAM_TIMEOUT
    proc = await asyncio.wait_for(_spawn_agy(args, cwd=_safe_agy_cwd()), timeout=_STREAM_TIMEOUT)
    try:
        # 写入长提示词时同时消费两条输出管道，避免双方等待缓冲区腾空。
        writer = asyncio.create_task(_write_prompt(proc.stdin, prompt))
        tasks.append(writer)
        stderr_task = asyncio.create_task(proc.stderr.read())
        tasks.append(stderr_task)
        while True:
            line = await asyncio.wait_for(proc.stdout.readline(), timeout=deadline - loop.time())
            if not line:
                break
            text = line.decode("utf-8", errors="replace").strip()
            if not text.startswith("{"):
                continue
            try:
                event = json.loads(text)
            except json.JSONDecodeError:
                continue
            if event.get("event") == "error":
                raise RuntimeError(_format_gemini_error(str(event.get("error") or "Gemini 返回错误")))
            if event.get("event") == "step_update" and isinstance(event.get("step_update"), dict):
                step = event["step_update"]
                delta = step.get("text_delta")
                if isinstance(delta, str) and delta:
                    yielded = True
                    yield delta
                u = step.get("usage")
                if isinstance(u, dict):
                    _merge_usage(final_usage, u)
            elif event.get("event") == "result" and isinstance(event.get("result"), dict):
                result = event["result"]
                u = result.get("usage")
                if isinstance(u, dict):
                    _merge_usage(final_usage, u)
                if str(result.get("status")).upper() != "SUCCESS" or result.get("error"):
                    err_msg = result.get("error") or "Gemini 回复中断，未收到成功终态"
                    raise RuntimeError(_format_gemini_error(str(err_msg)))
                succeeded = True
                if not yielded and isinstance(result.get("response"), str) and result["response"]:
                    yielded = True
                    yield result["response"]
        exit_task = asyncio.create_task(proc.wait())
        tasks.append(exit_task)
        _, pending = await asyncio.wait(tasks, timeout=min(_EXIT_TIMEOUT, deadline - loop.time()))
        if pending:
            raise asyncio.TimeoutError
        code = exit_task.result()
        if code != 0:
            err = stderr_task.result().decode("utf-8", errors="replace").strip()
            if err and any(hint in err.lower() for hint in _CAPACITY_HINTS):
                raise RuntimeError(_format_gemini_error(err))
            raise RuntimeError(f"agy 退出码 {code}：{err or '请检查登录与额度'}")
        writer.result()
    except asyncio.TimeoutError as exc:
        raise RuntimeError("Gemini 生成或退出超时，回复已中断") from exc
    except (BrokenPipeError, ConnectionResetError) as exc:
        raise RuntimeError("Gemini 输入管道中断，提示词未完整发送") from exc
    finally:
        for task in tasks:
            task.cancel()
        await _stop_agy(proc)
        await asyncio.gather(*tasks, return_exceptions=True)

    if not succeeded:
        raise RuntimeError("Gemini 回复中断，未收到成功终态")
    if not yielded:
        raise RuntimeError("Gemini 未返回可用文本，请检查登录状态与订阅额度")

    if usage is not None:
        merge_token_usage(usage, prompt=final_usage.get("input_tokens"),
                          completion=final_usage.get("output_tokens"),
                          cached=final_usage.get("cache_read_tokens"))
        if "input_tokens" in final_usage and "output_tokens" in final_usage:
            usage["total_tokens"] = final_usage["input_tokens"] + final_usage["output_tokens"]
        if "thinking_tokens" in final_usage:
            usage["completion_tokens_details"] = {"reasoning_tokens": final_usage["thinking_tokens"]}
        usage["finish_reason"] = "stop"


def _merge_usage(target: Dict[str, Any], source: Dict[str, Any]) -> None:
    for key in ("input_tokens", "output_tokens", "thinking_tokens", "cache_read_tokens", "total_tokens"):
        count = token_count(source.get(key))
        if count is not None:
            target[key] = count
