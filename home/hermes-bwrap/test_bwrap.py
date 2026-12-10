"""Tests for the Hermes ``bwrap`` plugin."""

from __future__ import annotations

import importlib.util
import json
import os
import sys
import tempfile
import unittest
from pathlib import Path
from typing import Any, Callable, Optional


def _load_plugin_module():
    plugin_dir = Path(__file__).resolve().parent
    pkg_name = "_test_hermes_bwrap_pkg"
    spec = importlib.util.spec_from_file_location(
        pkg_name,
        plugin_dir / "__init__.py",
        submodule_search_locations=[str(plugin_dir)],
    )
    assert spec is not None and spec.loader is not None
    mod = importlib.util.module_from_spec(spec)
    sys.modules[pkg_name] = mod
    spec.loader.exec_module(mod)
    return mod


plugin = _load_plugin_module()
bwrap = plugin.bwrap


class _MockCtx:
    def __init__(self, cwd: str, settings: Optional[dict[str, Any]] = None) -> None:
        self._cwd = cwd
        self._settings = dict(settings or {})
        self.commands: dict[str, dict[str, Any]] = {}
        self.tools: dict[str, dict[str, Any]] = {}
        self.middleware: dict[str, list[Callable]] = {}
        self.hooks: dict[str, list[Callable]] = {}
        self.prompt_sections: dict[str, str] = {}

    def get_config(self, key: str, default: Any = None) -> Any:
        return self._settings.get(key, default)

    def session_cwd(self) -> str:
        return self._cwd

    def register_command(self, name: str, handler: Callable, **kwargs: Any) -> None:
        self.commands[name] = {"handler": handler, **kwargs}

    def register_tool(self, name: str, toolset: str, schema: dict, handler: Callable, **kwargs: Any) -> None:
        self.tools[name] = {"toolset": toolset, "schema": schema, "handler": handler, **kwargs}

    def register_middleware(self, kind: str, callback: Callable) -> None:
        self.middleware.setdefault(kind, []).append(callback)

    def register_hook(self, hook_name: str, callback: Callable) -> None:
        self.hooks.setdefault(hook_name, []).append(callback)

    def register_system_prompt_section(self, section_id: str, content: str, **kwargs: Any) -> None:
        self.prompt_sections[section_id] = content


class BwrapPluginTest(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory(prefix="hermes-bwrap-test-")
        self.root = Path(self._tmp.name)
        self.workspace = self.root / "workspace"
        self.workspace.mkdir()
        self.state_dir = self.root / "state"

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def test_parse_run_strips_leading_flags_and_keeps_command_verbatim(self) -> None:
        self.assertEqual(
            plugin.parse_run("run --net --ro echo hi  there"),
            {"command": "echo hi  there", "network": True, "read_only": True},
        )
        self.assertEqual(
            plugin.parse_run("run npm test"),
            {"command": "npm test", "network": None, "read_only": False},
        )
        self.assertIs(plugin.parse_run("run --offline make")["network"], False)
        self.assertEqual(
            plugin.parse_run("run -- --ro echo hi"),
            {"command": "--ro echo hi", "network": None, "read_only": False},
        )

    def test_normalize_mode_accepts_aliases(self) -> None:
        self.assertEqual(plugin.normalize_mode("full"), "danger-full-access")
        self.assertEqual(plugin.normalize_mode("RO"), "read-only")
        self.assertEqual(plugin.normalize_mode("workspace"), "workspace-write")
        with self.assertRaisesRegex(ValueError, "unknown mode"):
            plugin.normalize_mode("wide")

    def test_build_bwrap_args_mounts_home_before_workspace(self) -> None:
        args = bwrap.build_bwrap_args(
            workspace=str(self.workspace),
            state_dir=str(self.state_dir),
            command="echo hi",
        )
        home = str(Path.home())
        home_mount = next(i for i, a in enumerate(args) if a == home and args[i - 1] == "--tmpfs")
        ws_mount = next(i for i, a in enumerate(args) if a == str(self.workspace) and args[i - 1] == "--bind")
        self.assertGreater(ws_mount, home_mount)
        self.assertIn("--unshare-all", args)
        self.assertIn("--disable-userns", args)
        self.assertEqual(args[-4:], ["--", "bash", "-c", "echo hi"])

    def test_build_bwrap_args_read_only_and_protected_workspace(self) -> None:
        args = bwrap.build_bwrap_args(
            workspace=str(self.workspace),
            state_dir=str(self.state_dir),
            read_only=True,
            command="true",
        )
        self.assertTrue(any(a == str(self.workspace) and args[i - 1] == "--ro-bind" for i, a in enumerate(args)))
        with self.assertRaisesRegex(ValueError, "refusing"):
            bwrap.build_bwrap_args(workspace="/", state_dir=str(self.state_dir), command="true")

    def test_run_bwrap_masks_host_home_and_reports_nonzero(self) -> None:
        info = bwrap.resolve_bwrap(bwrap.normalize_config({}))
        args = bwrap.build_bwrap_args(
            workspace=str(self.workspace),
            state_dir=str(self.state_dir),
            command='printf ok; test ! -e "$HOME/.ssh" && printf " clean"',
        )
        res = bwrap.run_bwrap(bwrap_path=info.path, args=args, timeout_ms=30000, max_output_chars=10000)
        self.assertEqual(res.exit_code, 0)
        self.assertEqual(res.stdout, "ok clean")
        self.assertEqual(res.stderr, "")
        self.assertFalse(res.timed_out)
        self.assertEqual(bwrap.format_run(res), "ok clean")

        bad_args = bwrap.build_bwrap_args(
            workspace=str(self.workspace),
            state_dir=str(self.state_dir),
            command="echo bad >&2; exit 3",
        )
        bad_res = bwrap.run_bwrap(bwrap_path=info.path, args=bad_args, timeout_ms=30000, max_output_chars=10000)
        self.assertEqual(bad_res.exit_code, 3)
        self.assertRegex(bwrap.format_run(bad_res), r"\[stderr\]\nbad\n+\[exit code: 3\]$")

    def test_plugin_command_tool_and_middleware_lifecycle(self) -> None:
        ctx = _MockCtx(str(self.workspace), {"state_dir": str(self.state_dir)})
        plugin.register(ctx)

        self.assertIn("bwrap", ctx.commands)
        self.assertIn("bwrap", ctx.tools)
        self.assertIn("bwrap", ctx.prompt_sections)
        mw = ctx.middleware["tool_execution"][0]
        cmd = ctx.commands["bwrap"]["handler"]
        tool = ctx.tools["bwrap"]["handler"]

        next_calls = 0

        def next_call():
            nonlocal next_calls
            next_calls += 1
            return json.dumps({"output": "host", "exit_code": 0, "error": None})

        # Regular terminal call is intercepted and jailed by default.
        jailed_raw = mw(
            tool_name="terminal",
            args={"command": 'test ! -e "$HOME/.ssh" && printf jailed'},
            next_call=next_call,
            session_id="s1",
        )
        self.assertEqual(next_calls, 0)
        jailed = json.loads(jailed_raw)
        self.assertEqual(jailed["exit_code"], 0)
        self.assertEqual(jailed["output"], "jailed")

        # Background terminal calls cannot silently bypass the jail.
        bg_raw = mw(
            tool_name="terminal",
            args={"command": "sleep 1", "background": True},
            next_call=next_call,
            session_id="s1",
        )
        self.assertEqual(next_calls, 0)
        bg = json.loads(bg_raw)
        self.assertEqual(bg["exit_code"], 1)
        self.assertIn("foreground non-PTY", bg["error"])

        # Non-terminal tools pass straight through.
        other = json.loads(mw(tool_name="read_file", args={}, next_call=next_call, session_id="s1"))
        self.assertEqual(next_calls, 1)
        self.assertEqual(other["output"], "host")

        # /bwrap read-only mounts workspace read-only.
        self.assertIn("read-only", cmd("read-only", session_id="s1"))
        ro = json.loads(mw(
            tool_name="terminal",
            args={"command": "touch probe.txt 2>&1 || printf ro-denied"},
            next_call=next_call,
            session_id="s1",
        ))
        self.assertIn("ro-denied", ro["output"])

        # /bwrap off passes terminal calls through to next_call.
        self.assertIn("danger-full-access", cmd("off", session_id="s1"))
        unjailed = json.loads(mw(tool_name="terminal", args={"command": "echo hi"}, next_call=next_call, session_id="s1"))
        self.assertEqual(next_calls, 2)
        self.assertEqual(unjailed["output"], "host")

        # /bwrap on re-enables writable jail.
        self.assertIn("workspace-write", cmd("on", session_id="s1"))
        rw = json.loads(mw(
            tool_name="terminal",
            args={"command": "touch probe.txt && printf rw-ok"},
            next_call=next_call,
            session_id="s1",
        ))
        self.assertEqual(next_calls, 2)
        self.assertEqual(rw["output"], "rw-ok")
        self.assertTrue((self.workspace / "probe.txt").exists())

        # /bwrap run and bwrap tool work directly.
        self.assertEqual(cmd("run printf direct", session_id="s1"), "direct")
        tool_res = json.loads(tool({"command": "printf via-tool", "description": "test tool"}, session_id="s1"))
        self.assertEqual(tool_res["exit_code"], 0)
        self.assertEqual(tool_res["output"], "via-tool")

        # /bwrap status and /bwrap doctor produce non-empty reports.
        self.assertIn("terminal jail: on", cmd("status", session_id="s1"))
        self.assertIn("functional probe", cmd("doctor", session_id="s1"))


if __name__ == "__main__":
    unittest.main()
