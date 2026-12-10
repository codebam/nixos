"""Hermes ``bwrap`` plugin — bubblewrap sandbox control, matching ``@codebam/dsh-bwrap``.

Adds three surfaces:
- ``tool_execution`` middleware that intercepts regular ``terminal`` calls and
  runs each command in a fresh bubblewrap jail when enabled for the session;
- a ``bwrap`` tool for running one command in a strict bubblewrap jail with
  explicit per-call overrides (``network``, ``read_only``, ``timeout_ms``);
- a ``/bwrap`` slash command family (``status``, ``on``, ``off``, ``read-only``,
  ``guard <mode>``, ``net on|off``, ``run [--net] [--ro] <command>``, ``doctor``).
"""

from __future__ import annotations

import json
import os
import re
import shlex
import threading
import time
from dataclasses import dataclass
from datetime import datetime, timezone
from typing import Any, Optional

from .bwrap import (
    BwrapInfo,
    DEFAULT_CONFIG,
    RunResult,
    build_bwrap_args,
    doctor_checks,
    format_run,
    normalize_config,
    resolve_bwrap,
    run_bwrap,
)

MODES: tuple[str, ...] = ("read-only", "workspace-write", "danger-full-access")
MODE_ALIASES: dict[str, str] = {
    "read-only": "read-only",
    "readonly": "read-only",
    "ro": "read-only",
    "workspace-write": "workspace-write",
    "workspace": "workspace-write",
    "write": "workspace-write",
    "danger-full-access": "danger-full-access",
    "full": "danger-full-access",
    "off": "danger-full-access",
    "none": "danger-full-access",
}

_RUN_PREFIX_RE = re.compile(r"^\s*run\b")
_RUN_FLAG_RE = re.compile(r"^(--net|--offline|--ro|--read-only|--)(?:\s+|$)")

_HELP_TEXT = "\n".join([
    "/bwrap status — show bwrap, terminal jail, session mode, strict profile",
    "/bwrap on — jail regular terminal commands (fresh bwrap, workspace-write)",
    "/bwrap off — disable terminal jail (danger-full-access)",
    "/bwrap read-only — jail regular terminal commands with read-only workspace",
    "/bwrap guard <mode> — read-only | workspace-write | danger-full-access",
    "/bwrap net on|off — default network for jailed runs",
    "/bwrap run [--net] [--offline] [--ro] <command> — run one command in the strict jail",
    "/bwrap doctor — check bwrap, userns, overlayfs, nix store, DNS, probe",
])


def normalize_mode(raw: Any) -> str:
    """Normalize a user-supplied sandbox mode, rejecting unknown values."""
    key = str(raw or "").strip().lower()
    mode = MODE_ALIASES.get(key)
    if mode is None:
        raise ValueError(f'unknown mode "{raw or ""}" (expected {", ".join(MODES)})')
    return mode


def parse_run(raw_input: str) -> dict[str, Any]:
    """Parse ``run`` arguments: leading ``--net``/``--offline``/``--ro``/``--read-only``,
    then the command verbatim."""
    rest = _RUN_PREFIX_RE.sub("", str(raw_input or "")).lstrip()
    network: Optional[bool] = None
    read_only = False
    while True:
        match = _RUN_FLAG_RE.match(rest)
        if match is None:
            break
        flag = match.group(1)
        rest = rest[match.end():]
        if flag == "--":
            break
        if flag == "--net":
            network = True
        elif flag == "--offline":
            network = False
        else:
            read_only = True
    return {"command": rest.strip(), "network": network, "read_only": read_only}


@dataclass
class _SessionState:
    wrap_terminal: bool
    read_only: bool
    network: bool
    last: Optional[dict[str, Any]] = None

    @property
    def mode(self) -> str:
        if not self.wrap_terminal:
            return "danger-full-access"
        return "read-only" if self.read_only else "workspace-write"


def _load_plugin_config(ctx) -> dict[str, Any]:
    raw: dict[str, Any] = {}
    for key in DEFAULT_CONFIG:
        val = ctx.get_config(key, None)
        if val is not None:
            raw[key] = val
    return normalize_config(raw)


def _effective_exit_code(result: RunResult) -> int:
    if result.interrupted:
        return 130
    if result.timed_out:
        return 124
    if result.exit_code is not None:
        return result.exit_code
    return 1


def register(ctx) -> None:
    """Register the ``/bwrap`` command, ``bwrap`` tool, and ``terminal`` jail middleware."""
    config = _load_plugin_config(ctx)
    lock = threading.Lock()
    states: dict[str, _SessionState] = {}
    cached_bwrap: Optional[BwrapInfo] = None

    def bwrap_info() -> BwrapInfo:
        nonlocal cached_bwrap
        if cached_bwrap is None:
            cached_bwrap = resolve_bwrap(config)
        return cached_bwrap

    def state_for(*ids: str) -> _SessionState:
        keys = [k for k in ids if isinstance(k, str) and k]
        if not keys:
            keys = ["default"]
        with lock:
            state = None
            for key in keys:
                if key in states:
                    state = states[key]
                    break
            if state is None:
                state = _SessionState(
                    wrap_terminal=bool(config["wrap_terminal"]),
                    read_only=False,
                    network=bool(config["default_network"]),
                )
            for key in keys:
                states[key] = state
            return state

    def drop_session(*ids: str) -> None:
        keys = [k for k in ids if isinstance(k, str) and k]
        if not keys:
            return
        with lock:
            targets = {id(states[k]) for k in keys if k in states}
            for k in list(states.keys()):
                if k in keys or id(states[k]) in targets:
                    del states[k]

    def resolve_workspace() -> str:
        cwd = ""
        try:
            cwd = ctx.session_cwd() or ""
        except Exception:
            cwd = ""
        if not cwd:
            cwd = os.getcwd()
        return cwd

    def run_strict_raw(
        command: str,
        *,
        state: _SessionState,
        network: Optional[bool] = None,
        read_only: Optional[bool] = None,
        timeout_ms: Optional[int] = None,
        workspace: Optional[str] = None,
    ) -> tuple[str, RunResult]:
        ws = workspace or resolve_workspace()
        info = bwrap_info()
        args = build_bwrap_args(
            workspace=ws,
            state_dir=str(config["state_dir"]),
            network=state.network if network is None else network,
            read_only=False if read_only is None else read_only,
            allow_user_namespaces=bool(config["allow_user_namespaces"]),
            gpu=bool(config["gpu"]),
            command=command,
        )
        effective_timeout = int(timeout_ms) if timeout_ms is not None else int(config["timeout_ms"])
        result = run_bwrap(
            bwrap_path=info.path,
            args=args,
            timeout_ms=effective_timeout,
            max_output_chars=int(config["max_output_chars"]),
        )
        state.last = {
            "command": command,
            "exit_code": result.exit_code,
            "at": time.time(),
        }
        return ws, result

    def status_text(state: _SessionState) -> str:
        try:
            info = bwrap_info()
            bwrap_line = f"{info.version} ({info.path})"
        except Exception as exc:
            bwrap_line = f"unavailable: {exc}"

        ws = resolve_workspace()
        jail_line = (
            f"on ({'read-only' if state.read_only else 'workspace-write'}, fresh bwrap per command)"
            if state.wrap_terminal
            else "off (passes through to terminal)"
        )
        lines = [
            f"bwrap: {bwrap_line}",
            f"terminal jail: {jail_line}",
            f"session sandbox: {state.mode} (workspace {ws})",
            f"strict profile: network {'on' if state.network else 'off'}, synthetic home, "
            f"userns {'allowed' if config['allow_user_namespaces'] else 'disabled'}",
        ]
        if state.last is not None:
            ts = datetime.fromtimestamp(state.last["at"], tz=timezone.utc).isoformat().replace("+00:00", "Z")
            ec = "?" if state.last["exit_code"] is None else str(state.last["exit_code"])
            lines.append(f"last strict run: exit {ec} at {ts}")
        lines.append(
            "commands: /bwrap on | off | read-only | guard <mode> | net on|off | run [--net] [--ro] <command> | doctor"
        )
        return "\n".join(lines)

    def set_mode_text(state: _SessionState, mode: str) -> str:
        next_wrap = mode != "danger-full-access"
        next_ro = mode == "read-only"
        changed = state.wrap_terminal != next_wrap or state.read_only != next_ro
        state.wrap_terminal = next_wrap
        state.read_only = next_ro
        if not changed:
            return f"sandbox already {mode}"
        detail = (
            " (unconfined, terminal jail off)"
            if mode == "danger-full-access"
            else f" (fresh bwrap jail per terminal command{', read-only' if next_ro else ''})"
        )
        return f"sandbox {mode}{detail}"

    def handle_command(
        raw_args: str,
        *,
        session_id: str = "",
        session_key: str = "",
        platform: str = "",
        **_: Any,
    ) -> str:
        del platform
        state = state_for(session_id, session_key)
        raw = str(raw_args or "").strip()
        if not raw:
            return status_text(state)
        parts = raw.split()
        verb = parts[0].lower()
        rest = parts[1:]

        try:
            if verb == "status":
                return status_text(state)
            if verb == "on":
                return set_mode_text(state, "workspace-write")
            if verb == "off":
                return set_mode_text(state, "danger-full-access")
            if verb in ("read-only", "readonly", "ro"):
                return set_mode_text(state, "read-only")
            if verb == "guard":
                if not rest:
                    raise ValueError(f"usage: /bwrap guard <{'|'.join(MODES)}>")
                return set_mode_text(state, normalize_mode(rest[0]))
            if verb == "net":
                value = (rest[0] if rest else "").lower()
                if value not in ("on", "off"):
                    raise ValueError("usage: /bwrap net on|off")
                state.network = value == "on"
                return f"strict tool network {value}"
            if verb == "run":
                parsed = parse_run(raw)
                if not parsed["command"]:
                    raise ValueError("usage: /bwrap run [--net] [--offline] [--ro] <command>")
                _ws, result = run_strict_raw(
                    parsed["command"],
                    state=state,
                    network=parsed["network"],
                    read_only=parsed["read_only"],
                )
                return format_run(result)
            if verb == "doctor":
                return "\n".join(
                    f"{'ok  ' if row.ok else 'FAIL'} {row.label}: {row.detail}"
                    for row in doctor_checks(config)
                )
            if verb in ("help", "-h", "--help"):
                return _HELP_TEXT
            raise ValueError(f'unknown subcommand "{parts[0]}" (try /bwrap help)')
        except Exception as exc:
            return f"bwrap: {exc}"

    def handle_bwrap_tool(args: dict[str, Any], **kwargs: Any) -> str:
        session_id = str(kwargs.get("session_id") or "")
        task_id = str(kwargs.get("task_id") or "")
        state = state_for(session_id, task_id)
        command = args.get("command")
        if not isinstance(command, str) or not command.strip():
            return json.dumps({"output": "", "exit_code": 1, "error": "bwrap: command must be a non-empty string"})

        timeout_ms = args.get("timeout_ms")
        if timeout_ms is None and args.get("timeout") is not None:
            timeout_ms = int(float(args["timeout"]) * 1000)

        try:
            _ws, result = run_strict_raw(
                command,
                state=state,
                network=args.get("network"),
                read_only=args.get("read_only"),
                timeout_ms=int(timeout_ms) if timeout_ms is not None else None,
            )
        except Exception as exc:
            return json.dumps({"output": "", "exit_code": 1, "error": str(exc)}, ensure_ascii=False)

        return json.dumps(
            {
                "output": format_run(result),
                "exit_code": _effective_exit_code(result),
                "error": None,
            },
            ensure_ascii=False,
        )

    def bwrap_tool_check() -> bool:
        try:
            bwrap_info()
            return True
        except Exception:
            return False

    def terminal_jail_middleware(
        tool_name: str = "",
        args: Optional[dict[str, Any]] = None,
        next_call=None,
        session_id: str = "",
        task_id: str = "",
        **_: Any,
    ) -> Any:
        if tool_name != "terminal" or not isinstance(args, dict):
            return next_call()
        state = state_for(session_id, task_id)
        if not state.wrap_terminal:
            return next_call()

        raw_command = args.get("command")
        if not isinstance(raw_command, str):
            return next_call()

        if args.get("background") or args.get("pty"):
            return json.dumps(
                {
                    "output": "",
                    "exit_code": 1,
                    "error": (
                        "bwrap jail only supports foreground non-PTY commands; "
                        "run /bwrap off if a background or PTY terminal is required."
                    ),
                },
                ensure_ascii=False,
            )

        workdir = args.get("workdir")
        command = (
            f"cd -- {shlex.quote(workdir)} && {raw_command}"
            if isinstance(workdir, str) and workdir.strip()
            else raw_command
        )
        timeout = args.get("timeout")
        timeout_ms = int(float(timeout) * 1000) if isinstance(timeout, (int, float)) and timeout > 0 else None

        try:
            _ws, result = run_strict_raw(
                command,
                state=state,
                read_only=state.read_only,
                timeout_ms=timeout_ms,
            )
        except Exception as exc:
            return json.dumps({"output": "", "exit_code": 1, "error": str(exc)}, ensure_ascii=False)

        return json.dumps(
            {
                "output": format_run(result),
                "exit_code": _effective_exit_code(result),
                "error": None,
            },
            ensure_ascii=False,
        )

    def on_session_delete(session_id: str = "", session_key: str = "", **_: Any) -> None:
        drop_session(session_id, session_key)

    ctx.register_command(
        "bwrap",
        handler=handle_command,
        description="Control the bubblewrap sandbox: status, on/off, strict runs, diagnostics.",
        args_hint="status | on | off | read-only | guard <mode> | net on|off | run [--net] [--ro] <command> | doctor",
    )

    ctx.register_tool(
        name="bwrap",
        toolset="terminal",
        schema={
            "name": "bwrap",
            "description": (
                "Run one shell command inside a bubblewrap jail. "
                "The jail has a synthetic home directory, the host toolchain read-only, "
                "a writable bind of the current workspace (or read-only with read_only=true), "
                "and no network unless network=true. "
                "Use it for untrusted repositories, generated code, or commands that must not see host credentials. "
                "It shares the host kernel: it is not a VM, does not provide Docker, and cannot run nested VMs."
            ),
            "parameters": {
                "type": "object",
                "properties": {
                    "command": {
                        "type": "string",
                        "description": "The shell command to execute with `bash -c` inside the jail.",
                    },
                    "description": {
                        "type": "string",
                        "description": "Clear, concise description of what this command does in active voice.",
                    },
                    "network": {
                        "type": "boolean",
                        "description": "Share the host network namespace for this run. Defaults to the session profile (normally off).",
                    },
                    "read_only": {
                        "type": "boolean",
                        "description": "Mount the workspace read-only for this run.",
                    },
                    "timeout_ms": {
                        "type": "integer",
                        "description": "Wall-clock limit in milliseconds. The process is killed on expiry.",
                    },
                    "timeout": {
                        "type": "integer",
                        "description": "Wall-clock limit in seconds (alternative to timeout_ms).",
                    },
                },
                "required": ["command", "description"],
            },
        },
        handler=handle_bwrap_tool,
        check_fn=bwrap_tool_check,
        description="Run a shell command inside a strict bubblewrap jail.",
    )

    ctx.register_middleware("tool_execution", terminal_jail_middleware)
    ctx.register_hook("on_session_delete", on_session_delete)

    prompt_text = (
        "Regular `terminal` commands run inside a fresh bubblewrap jail (synthetic home, read-only host toolchains, "
        "no network by default; toggle with `/bwrap on|off|read-only|net`). Use the `bwrap` tool directly when you "
        "need per-call `network`, `read_only`, or `timeout_ms` overrides. It shares the host kernel: not a VM, no "
        "Docker, no nested VMs."
        if config["wrap_terminal"]
        else "The `bwrap` tool runs one command in a bubblewrap jail with a synthetic home, read-only host toolchains, "
        "and no network by default. Prefer it over `terminal` for untrusted repositories, generated code, or commands "
        "that must not see host credentials. It shares the host kernel: not a VM, no Docker, no nested VMs."
    )
    ctx.register_system_prompt_section("bwrap", prompt_text)
