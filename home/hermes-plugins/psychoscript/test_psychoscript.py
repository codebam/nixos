"""Unit tests for the PsychoScript Hermes plugin."""

from __future__ import annotations

import base64
import importlib.util
import json
import sys
import unittest
from pathlib import Path
from unittest import mock

PLUGIN_DIR = Path(__file__).resolve().parent
if str(PLUGIN_DIR) not in sys.path:
    sys.path.insert(0, str(PLUGIN_DIR))
if str(PLUGIN_DIR.parent) not in sys.path:
    sys.path.insert(0, str(PLUGIN_DIR.parent))

from search import ToolSearchIndex  # noqa: E402
from vm import HostFn, Limits, Runtime, SnapshotError, SuspendSignal, from_bytes, to_bytes  # noqa: E402


class _FakeHermesRegistry:
    """Mimics Hermes ToolRegistry's real get_all_tool_names / get_definitions(tool_names) / dispatch API."""

    def __init__(self) -> None:
        self.calls: list[tuple[str, dict, dict]] = []
        self._defs = {
            "terminal": {
                "type": "function",
                "function": {
                    "name": "terminal",
                    "description": "Run a shell command in the configured terminal backend.",
                    "parameters": {"type": "object", "properties": {"command": {"type": "string"}}},
                },
            },
            "mcp__xerj__xerj_search": {
                "type": "function",
                "function": {
                    "name": "mcp__xerj__xerj_search",
                    "description": "Search indexed files.",
                    "parameters": {"type": "object", "properties": {"query": {"type": "string"}}},
                },
            },
        }

    def get_all_tool_names(self) -> list[str]:
        return sorted(self._defs)

    def get_definitions(self, tool_names: set[str], quiet: bool = False) -> list[dict]:
        return [self._defs[n] for n in sorted(tool_names) if n in self._defs]

    def dispatch(self, name: str, args: dict, **kwargs) -> str:
        self.calls.append((name, dict(args), dict(kwargs)))
        if name == "terminal":
            return json.dumps({"exit_code": 0, "output": f"ran:{args.get('command')}", "workdir": args.get("workdir")})
        return json.dumps({"ok": True, "tool": name})


class TestPsychoScriptVM(unittest.TestCase):
    def test_arithmetic_and_trailing_expr(self) -> None:
        rt = Runtime()
        res = rt.execute("let x = 20; let y = 22; x + y")
        self.assertTrue(res["ok"])
        self.assertEqual(res["value"], 42)

    def test_closures_and_array_methods(self) -> None:
        rt = Runtime()
        res = rt.execute("""
            const makeAdder = (n) => (x) => x + n;
            const add10 = makeAdder(10);
            return [1, 2, 3].map(add10).filter((v) => v > 11).reduce((a, b) => a + b, 0);
        """)
        self.assertTrue(res["ok"], res)
        self.assertEqual(res["value"], 25)

    def test_template_literals_and_console(self) -> None:
        rt = Runtime()
        res = rt.execute("""
            const name = "hermes";
            console.log(`hello ${name}!`);
            return `hi ${name.toUpperCase()}`;
        """)
        self.assertTrue(res["ok"], res)
        self.assertEqual(res["value"], "hi HERMES")
        self.assertEqual(res["logs"], [{"level": "log", "message": "hello hermes!"}])

    def test_try_catch_and_throw(self) -> None:
        rt = Runtime()
        res = rt.execute("""
            let caught = null;
            try {
                throw "boom";
            } catch (e) {
                caught = e;
            }
            return caught;
        """)
        self.assertTrue(res["ok"], res)
        self.assertEqual(res["value"], "boom")

    def test_for_of_and_objects(self) -> None:
        rt = Runtime()
        res = rt.execute("""
            const items = [{ a: 1 }, { a: 2 }, { a: 3 }];
            let total = 0;
            for (const item of items) {
                total += item.a;
            }
            return { total, count: items.length };
        """)
        self.assertTrue(res["ok"], res)
        self.assertEqual(res["value"], {"total": 6, "count": 3})

    def test_host_namespace_and_await(self) -> None:
        def fake_echo(args):
            return {"echo": args.get("text", "").upper()}

        rt = Runtime(globals_map={"tools": {"echo": HostFn(fn=fake_echo)}})
        res = rt.execute("""
            const out = await tools.echo({ text: "codemode" });
            return out.echo;
        """)
        self.assertTrue(res["ok"], res)
        self.assertEqual(res["value"], "CODEMODE")

    def test_host_exception_returns_structured_error(self) -> None:
        def boom(_args):
            raise PermissionError("blocked")

        rt = Runtime(globals_map={"tools": {"boom": HostFn(fn=boom)}})
        res = rt.execute('console.log("before"); return tools.boom({});')
        self.assertFalse(res["ok"])
        self.assertEqual(res["error"], {"kind": "PermissionError", "message": "blocked"})
        self.assertEqual(res["logs"], [{"level": "log", "message": "before"}])

    def test_suspend_and_resume_roundtrip(self) -> None:
        calls = {"n": 0}

        def fetch_num(n):
            calls["n"] += 1
            if n == 2 and calls["n"] == 2:
                raise SuspendSignal("waiting on external call")
            return n * 10

        code = """
            let total = 0;
            for (const n of [1, 2, 3]) {
                total += await fetchNumber(n);
            }
            return total;
        """
        rt1 = Runtime(globals_map={"fetchNumber": HostFn(fn=fetch_num, idempotent=True)})
        res1 = rt1.execute(code)
        self.assertFalse(res1["ok"])
        self.assertTrue(res1.get("suspended"))
        raw_bytes = base64.b64decode(res1["snapshot"].encode("ascii"))

        # Resume in a brand new Runtime instance.
        rt2 = Runtime(globals_map={"fetchNumber": HostFn(fn=lambda n: n * 10, idempotent=True)})
        res2 = rt2.resume(raw_bytes).run()
        self.assertTrue(res2["ok"], res2)
        self.assertEqual(res2["value"], 60)

    def test_snapshot_rejects_tampered_bytes(self) -> None:
        with self.assertRaises(SnapshotError):
            from_bytes(b"not-a-valid-snapshot")

    def test_max_steps_limit(self) -> None:
        rt = Runtime(limits=Limits(max_steps=100))
        res = rt.execute("while (true) {}")
        self.assertFalse(res["ok"])
        self.assertEqual(res["error"]["kind"], "RangeError")

    def test_bm25_search(self) -> None:
        idx = ToolSearchIndex([
            {"name": "slack_post_message", "description": "Post a message to a Slack channel"},
            {"name": "github_list_prs", "description": "List pull requests in a repository"},
            {"name": "terminal", "description": "Run a shell command"},
        ])
        hits = idx.search("post slack")
        self.assertTrue(hits)
        self.assertEqual(hits[0]["name"], "slack_post_message")

    def test_hermes_registry_catalog_shell_exec_and_context_forwarding(self) -> None:
        spec = importlib.util.spec_from_file_location(
            "_test_hermes_psychoscript",
            str(PLUGIN_DIR / "__init__.py"),
            submodule_search_locations=[str(PLUGIN_DIR)],
        )
        assert spec is not None and spec.loader is not None
        pkg = importlib.util.module_from_spec(spec)
        sys.modules[spec.name] = pkg
        spec.loader.exec_module(pkg)
        fake = _FakeHermesRegistry()
        with mock.patch.object(pkg, "_get_registry", return_value=fake):
            search_res = json.loads(pkg._handle_search({"query": "shell exec", "limit": 5}))
            names = [r["name"] for r in search_res["results"]]
            self.assertIn("shell_exec", names)

            exec_res = json.loads(
                pkg._handle_execute(
                    {
                        "code": """
                            const a = await tools.terminal({ command: "echo hi", workdir: "/tmp" });
                            const b = await tools.shell.exec({ command: "git status", cwd: "/repo", timeout_ms: 4500 });
                            const c = await tools.shell.exec({ argv: ["echo", "hello world"], cwd: "/repo" });
                            return { a, b, c };
                        """
                    },
                    task_id="task-42",
                    session_id="sess-9",
                )
            )
            self.assertTrue(exec_res["ok"], exec_res)
            self.assertEqual(exec_res["value"]["a"]["output"], "ran:echo hi")
            self.assertEqual(exec_res["value"]["b"]["workdir"], "/repo")
            self.assertEqual(exec_res["value"]["c"]["output"], "ran:echo 'hello world'")

            self.assertEqual(len(fake.calls), 3)
            self.assertEqual(fake.calls[0][2], {"task_id": "task-42", "session_id": "sess-9"})
            self.assertEqual(fake.calls[1][1], {"command": "git status", "workdir": "/repo", "timeout": 5})
            self.assertEqual(fake.calls[2][1], {"command": "echo 'hello world'", "workdir": "/repo"})


if __name__ == "__main__":
    unittest.main()
