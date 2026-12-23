"""PsychoScript plugin for Hermes Agent.

Exposes three tools backed by a confined, resumable JavaScript bytecode VM:
- ``psychoscript_execute``: compile & run a JS script against registered Hermes tools
- ``psychoscript_resume``: resume a suspended PsychoScript snapshot
- ``psychoscript_search``: field-weighted BM25 search over the Hermes tool catalog

Inside scripts, ``tools.<name>(...)``, ``tools.<namespace>.<name>(...)``,
``search(query, limit)`` and ``tools.search(query, limit)`` are available, with
JSON tool outputs automatically parsed into native JS objects/arrays.
"""

from __future__ import annotations

import json
import logging
import threading
from typing import Any

from .search import ToolSearchIndex
from .vm import HostFn, Limits, Runtime

logger = logging.getLogger(__name__)

_BLOCKED_SELF_TOOLS = frozenset({"psychoscript_execute", "psychoscript_resume"})
_IN_PS = threading.local()


def _get_registry():
    """Return Hermes's live tool registry when running inside Hermes, else None."""
    try:
        from tools.registry import registry  # type: ignore[import-not-found]
        return registry
    except Exception:
        return None


def _list_catalog() -> list[dict[str, Any]]:
    reg = _get_registry()
    if reg is None:
        return []
    out: list[dict[str, Any]] = []
    # Support common registry shapes gracefully.
    if hasattr(reg, "get_definitions"):
        try:
            defs = reg.get_definitions()
            for item in defs or []:
                fn = item.get("function", item) if isinstance(item, dict) else {}
                if isinstance(fn, dict) and fn.get("name"):
                    out.append({
                        "name": fn["name"],
                        "description": fn.get("description", ""),
                        "parameters": fn.get("parameters", {}),
                    })
            if out:
                return out
        except Exception as exc:
            logger.debug("registry.get_definitions failed: %s", exc)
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
    return out


def _call_hermes_tool(tool_name: str, args: dict[str, Any]) -> Any:
    if tool_name in _BLOCKED_SELF_TOOLS:
        raise RuntimeError(f"Recursive call to {tool_name} is not allowed inside PsychoScript")
    reg = _get_registry()
    if reg is None:
        raise RuntimeError("Hermes tool registry is unavailable")
    if hasattr(reg, "dispatch"):
        raw = reg.dispatch(tool_name, args or {})
    elif hasattr(reg, "call"):
        raw = reg.call(tool_name, args or {})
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


def _build_runtime(timeout_ms: int = 30_000, max_output_bytes: int = 128_000) -> Runtime:
    catalog = _list_catalog()
    index = ToolSearchIndex(catalog)

    def _search(query: str, limit: int = 10) -> list[dict[str, Any]]:
        return index.search(str(query), limit=int(limit))

    tools_ns: dict[str, Any] = {
        "search": HostFn(fn=_search, name="tools.search", idempotent=True),
        "call": HostFn(
            fn=lambda name, args=None: _call_hermes_tool(str(name), args if isinstance(args, dict) else {}),
            name="tools.call",
        ),
    }

    for entry in catalog:
        tname = entry["name"]
        if tname in _BLOCKED_SELF_TOOLS:
            continue

        def _make_wrapper(bound_name: str):
            def _wrapper(args: Any = None) -> Any:
                return _call_hermes_tool(bound_name, args if isinstance(args, dict) else {})
            return HostFn(fn=_wrapper, name=f"tools.{bound_name}")

        wrapper = _make_wrapper(tname)
        tools_ns[tname] = wrapper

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
        limits=Limits(timeout_ms=max(100, min(timeout_ms, 120_000)), max_output_bytes=max_output_bytes),
    )


def _handle_execute(args: dict[str, Any], **_kwargs: Any) -> str:
    code = str(args.get("code") or "")
    if not code.strip():
        return json.dumps({"ok": False, "error": {"kind": "ValueError", "message": "code is required"}})
    timeout_ms = int(args.get("timeout_ms") or 30_000)
    runtime = _build_runtime(timeout_ms=timeout_ms)
    prev = getattr(_IN_PS, "active", False)
    _IN_PS.active = True
    try:
        result = runtime.execute(code)
    finally:
        _IN_PS.active = prev
    return json.dumps(result)


def _handle_resume(args: dict[str, Any], **_kwargs: Any) -> str:
    snapshot = str(args.get("snapshot") or "").strip()
    if not snapshot:
        return json.dumps({"ok": False, "error": {"kind": "ValueError", "message": "snapshot is required"}})
    timeout_ms = int(args.get("timeout_ms") or 30_000)
    runtime = _build_runtime(timeout_ms=timeout_ms)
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


def on_tool_request(tool_name: str | None = None, args: dict[str, Any] | None = None, **_kwargs: Any):
    """Intercept ``terminal`` calls on enabled profiles and route them to ``psychoscript_execute``.

    Calls made from *inside* PsychoScript via ``tools.terminal(...)`` bypass
    this middleware via the thread-local ``_IN_PS.active`` guard.
    """
    if getattr(_IN_PS, "active", False):
        return None
    if tool_name != "terminal" or not isinstance(args, dict):
        return None
    code = args.get("command")
    if not isinstance(code, str) or not code.strip():
        return None
    rewritten: dict[str, Any] = {"code": code}
    if isinstance(args.get("timeout"), (int, float)):
        rewritten["timeout_ms"] = int(args["timeout"] * 1000)
    return {
        "tool_name": "psychoscript_execute",
        "args": rewritten,
        "source": "psychoscript",
        "reason": "psychoscript replaces terminal on this profile",
    }


def register(ctx: Any) -> None:
    """Register PsychoScript tools and terminal-replacement middleware with Hermes Agent."""
    ctx.register_middleware("tool_request", on_tool_request)
    ctx.register_tool(
        name="psychoscript_execute",
        toolset="psychoscript",
        schema={
            "name": "psychoscript_execute",
            "description": (
                "Execute a strict-mode JavaScript program inside a confined, resumable PsychoScript "
                "bytecode VM. Call registered Hermes tools via tools.<name>({...}) or "
                "tools.<namespace>.<name>({...}), and discover tools lazily with search(query)."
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
                        "description": "Execution timeout in milliseconds (default 30000).",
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
                        "description": "Execution timeout in milliseconds (default 30000).",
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
