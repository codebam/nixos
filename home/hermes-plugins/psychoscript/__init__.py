"""PsychoScript plugin for Hermes Agent.

Exposes three tools backed by a confined, resumable JavaScript bytecode VM:
- ``psychoscript_execute``: compile & run a JS script against registered Hermes tools
- ``psychoscript_resume``: resume a suspended PsychoScript snapshot
- ``psychoscript_search``: field-weighted BM25 search over the Hermes tool catalog

Inside scripts, ``tools.<name>(...)``, ``tools.<namespace>.<name>(...)``,
``tools.shell.exec(...)`` / ``tools.terminal(...)``, ``search(query, limit)``,
and ``tools.search(query, limit)`` are available, with JSON tool outputs
automatically parsed into native JS objects/arrays.
"""

from __future__ import annotations

import json
import logging
import shlex
from typing import Any

from .search import ToolSearchIndex
from .vm import HostFn, Limits, Runtime

logger = logging.getLogger(__name__)

_BLOCKED_SELF_TOOLS = frozenset({"psychoscript_execute", "psychoscript_resume"})

_SHELL_EXEC_CATALOG_ENTRY: dict[str, Any] = {
    "name": "shell_exec",
    "namespace": "shell",
    "description": (
        "Run a shell command or argv process via Hermes's terminal backend "
        "(maps cwd -> workdir and timeout_ms -> timeout seconds)."
    ),
    "parameters": {
        "type": "object",
        "properties": {
            "command": {"type": "string", "description": "Shell command string to execute."},
            "argv": {
                "type": "array",
                "items": {"type": "string"},
                "description": "Argument array shell-quoted into a command string.",
            },
            "cwd": {"type": "string", "description": "Working directory (alias for workdir)."},
            "workdir": {"type": "string", "description": "Working directory for the command."},
            "timeout_ms": {"type": "integer", "description": "Timeout in milliseconds."},
            "timeout": {"type": "integer", "description": "Timeout in seconds."},
            "background": {"type": "boolean", "description": "Run command in background."},
        },
    },
}


def _get_registry():
    """Return Hermes's live tool registry when running inside Hermes, else None."""
    try:
        from tools.registry import registry  # type: ignore[import-not-found]
        return registry
    except Exception:
        return None


def _definitions_to_catalog(defs: Any) -> list[dict[str, Any]]:
    out: list[dict[str, Any]] = []
    for item in defs or []:
        fn = item.get("function", item) if isinstance(item, dict) else {}
        if isinstance(fn, dict) and fn.get("name"):
            out.append({
                "name": fn["name"],
                "description": fn.get("description", ""),
                "parameters": fn.get("parameters", {}),
            })
    return out


def _list_catalog() -> list[dict[str, Any]]:
    reg = _get_registry()
    if reg is None:
        return []
    out: list[dict[str, Any]] = []

    # Current Hermes ToolRegistry requires tool_names: set[str] for get_definitions().
    if hasattr(reg, "get_definitions") and hasattr(reg, "get_all_tool_names"):
        try:
            all_names = set(reg.get_all_tool_names())
            if all_names:
                out = _definitions_to_catalog(reg.get_definitions(all_names, quiet=True))
        except Exception as exc:
            logger.debug("registry.get_definitions(all_names) failed: %s", exc)

    if not out and hasattr(reg, "_snapshot_entries"):
        try:
            for entry in reg._snapshot_entries():
                schema = getattr(entry, "schema", None) or {}
                fn = schema.get("function", schema) if isinstance(schema, dict) else {}
                out.append({
                    "name": entry.name,
                    "description": (fn.get("description", "") if isinstance(fn, dict) else "")
                    or getattr(entry, "description", ""),
                    "parameters": fn.get("parameters", {}) if isinstance(fn, dict) else {},
                })
        except Exception as exc:
            logger.debug("registry._snapshot_entries failed: %s", exc)

    if not out and hasattr(reg, "get_definitions"):
        try:
            out = _definitions_to_catalog(reg.get_definitions())
        except Exception as exc:
            logger.debug("registry.get_definitions() failed: %s", exc)

    if not out:
        tools_map = getattr(reg, "_tools", None) or getattr(reg, "tools", None)
        if isinstance(tools_map, dict):
            for name, entry in tools_map.items():
                schema = getattr(entry, "schema", None) or (entry.get("schema") if isinstance(entry, dict) else {}) or {}
                fn = schema.get("function", schema) if isinstance(schema, dict) else {}
                out.append({
                    "name": name,
                    "description": fn.get("description", "") if isinstance(fn, dict) else "",
                    "parameters": fn.get("parameters", {}) if isinstance(fn, dict) else {},
                })

    names = {item["name"] for item in out}
    if "terminal" in names and "shell_exec" not in names:
        out.append(_SHELL_EXEC_CATALOG_ENTRY)
    return out


def _normalize_shell_exec_args(args: dict[str, Any]) -> dict[str, Any]:
    """Translate Code Mode shell.exec({ command|argv, cwd, timeout_ms }) to Hermes terminal args."""
    mapped: dict[str, Any] = {}
    argv = args.get("argv")
    if argv is not None:
        if not isinstance(argv, list) or not argv or not all(isinstance(x, str) for x in argv):
            raise ValueError("argv must be a non-empty array of strings")
        mapped["command"] = shlex.join(argv)
    else:
        cmd = str(args.get("command") or "").strip()
        if not cmd:
            raise ValueError("command or argv is required")
        mapped["command"] = cmd

    workdir = args.get("workdir") or args.get("cwd")
    if workdir:
        mapped["workdir"] = str(workdir)

    if args.get("timeout") is not None:
        mapped["timeout"] = int(args["timeout"])
    elif args.get("timeout_ms") is not None:
        mapped["timeout"] = max(1, (int(args["timeout_ms"]) + 999) // 1000)

    for key in ("background", "pty", "notify", "heartbeat", "persist_on_release"):
        if key in args and args[key] is not None:
            mapped[key] = args[key]
    return mapped


def _call_hermes_tool(
    tool_name: str,
    args: dict[str, Any],
    ctx_kwargs: dict[str, Any] | None = None,
) -> Any:
    if tool_name in _BLOCKED_SELF_TOOLS:
        raise RuntimeError(f"Recursive call to {tool_name} is not allowed inside PsychoScript")
    effective_name = tool_name
    effective_args = dict(args or {})
    if tool_name in {"shell_exec", "shell.exec"}:
        effective_name = "terminal"
        effective_args = _normalize_shell_exec_args(effective_args)

    reg = _get_registry()
    if reg is None:
        raise RuntimeError("Hermes tool registry is unavailable")
    if hasattr(reg, "dispatch"):
        if ctx_kwargs:
            try:
                raw = reg.dispatch(effective_name, effective_args, **ctx_kwargs)
            except TypeError:
                raw = reg.dispatch(effective_name, effective_args)
        else:
            raw = reg.dispatch(effective_name, effective_args)
    elif hasattr(reg, "call"):
        raw = reg.call(effective_name, effective_args)
    else:
        raise RuntimeError("Hermes tool registry has no dispatch/call method")
    if isinstance(raw, str):
        s = raw.strip()
        if (s.startswith("{") and s.endswith("}")) or (s.startswith("[") and s.endswith("]")):
            try:
                return json.loads(s)
            except json.JSONDecodeError:
                return raw
    return raw


def _build_runtime(
    timeout_ms: int = 30_000,
    max_output_bytes: int = 256_000,
    ctx_kwargs: dict[str, Any] | None = None,
) -> Runtime:
    catalog = _list_catalog()
    index = ToolSearchIndex(catalog)
    forwarded = dict(ctx_kwargs or {})

    def _search(query: str, limit: int = 10) -> list[dict[str, Any]]:
        return index.search(str(query), limit=int(limit))

    tools_ns: dict[str, Any] = {
        "search": HostFn(fn=_search, name="tools.search", idempotent=True),
        "call": HostFn(
            fn=lambda name, args=None: _call_hermes_tool(
                str(name), args if isinstance(args, dict) else {}, forwarded
            ),
            name="tools.call",
        ),
    }

    for entry in catalog:
        tname = entry["name"]
        if tname in _BLOCKED_SELF_TOOLS:
            continue

        def _make_wrapper(bound_name: str):
            def _wrapper(args: Any = None) -> Any:
                return _call_hermes_tool(bound_name, args if isinstance(args, dict) else {}, forwarded)
            return HostFn(fn=_wrapper, name=f"tools.{bound_name}")

        wrapper = _make_wrapper(tname)
        tools_ns[tname] = wrapper

        if tname == "shell_exec":
            bucket = tools_ns.setdefault("shell", {})
            if isinstance(bucket, dict):
                bucket["exec"] = wrapper

        # Also expose dotted namespace aliases for mcp__server__tool or server_tool.
        if "__" in tname:
            parts = tname.split("__")
            ns = parts[1] if parts[0] == "mcp" and len(parts) >= 3 else parts[0]
            leaf = "__".join(parts[2:]) if parts[0] == "mcp" and len(parts) >= 3 else "__".join(parts[1:])
            if ns and leaf:
                bucket = tools_ns.setdefault(ns, {})
                if isinstance(bucket, dict):
                    bucket[leaf] = wrapper

    return Runtime(
        globals_map={
            "search": HostFn(fn=_search, name="search", idempotent=True),
            "tools": tools_ns,
        },
        limits=Limits(timeout_ms=max(100, min(timeout_ms, 600_000)), max_output_bytes=max_output_bytes),
    )


def _handle_execute(args: dict[str, Any], **kwargs: Any) -> str:
    code = str(args.get("code") or "")
    if not code.strip():
        return json.dumps({"ok": False, "error": {"kind": "ValueError", "message": "code is required"}})
    timeout_ms = int(args.get("timeout_ms") or 30_000)
    runtime = _build_runtime(timeout_ms=timeout_ms, ctx_kwargs=kwargs)
    try:
        result = runtime.execute(code)
    except Exception as exc:
        result = {"ok": False, "error": {"kind": type(exc).__name__, "message": str(exc)}}
    return json.dumps(result)


def _handle_resume(args: dict[str, Any], **kwargs: Any) -> str:
    snapshot = str(args.get("snapshot") or "").strip()
    if not snapshot:
        return json.dumps({"ok": False, "error": {"kind": "ValueError", "message": "snapshot is required"}})
    timeout_ms = int(args.get("timeout_ms") or 30_000)
    runtime = _build_runtime(timeout_ms=timeout_ms, ctx_kwargs=kwargs)
    try:
        result = runtime.resume(snapshot).run()
    except Exception as exc:
        result = {"ok": False, "error": {"kind": type(exc).__name__, "message": str(exc)}}
    return json.dumps(result)


def _handle_search(args: dict[str, Any], **_kwargs: Any) -> str:
    query = str(args.get("query") or "")
    limit = int(args.get("limit") or 10)
    index = ToolSearchIndex(_list_catalog())
    return json.dumps({"query": query, "results": index.search(query, limit=limit)})


def register(ctx: Any) -> None:
    """Register PsychoScript tools with Hermes Agent."""
    ctx.register_tool(
        name="psychoscript_execute",
        toolset="psychoscript",
        schema={
            "name": "psychoscript_execute",
            "description": (
                "Execute a strict-mode JavaScript program inside a confined, resumable PsychoScript "
                "bytecode VM. Run shell commands via tools.terminal({ command, workdir }) or "
                "tools.shell.exec({ command, cwd, timeout_ms }), call registered Hermes tools via "
                "tools.<name>({...}) or tools.<namespace>.<name>({...}), and discover tools lazily "
                "with search(query)."
            ),
            "parameters": {
                "type": "object",
                "properties": {
                    "code": {
                        "type": "string",
                        "description": "JavaScript program to compile to bytecode and execute.",
                    },
                    "timeout_ms": {
                        "type": "integer",
                        "description": "Execution timeout in milliseconds (default 30000, max 600000).",
                        "default": 30000,
                    },
                },
                "required": ["code"],
            },
        },
        handler=_handle_execute,
    )
    ctx.register_tool(
        name="psychoscript_resume",
        toolset="psychoscript",
        schema={
            "name": "psychoscript_resume",
            "description": "Resume a suspended PsychoScript execution from its base64 snapshot.",
            "parameters": {
                "type": "object",
                "properties": {
                    "snapshot": {
                        "type": "string",
                        "description": "Base64-encoded build-pinned snapshot returned by a suspended run.",
                    },
                    "timeout_ms": {
                        "type": "integer",
                        "description": "Execution timeout in milliseconds (default 30000, max 600000).",
                        "default": 30000,
                    },
                },
                "required": ["snapshot"],
            },
        },
        handler=_handle_resume,
    )
    ctx.register_tool(
        name="psychoscript_search",
        toolset="psychoscript",
        schema={
            "name": "psychoscript_search",
            "description": "Field-weighted BM25 search over the Hermes tool catalog for Code Mode discovery.",
            "parameters": {
                "type": "object",
                "properties": {
                    "query": {"type": "string", "description": "Search query (verbs, tool names, domains)."},
                    "limit": {"type": "integer", "description": "Maximum results to return.", "default": 10},
                },
                "required": ["query"],
            },
        },
        handler=_handle_search,
    )
