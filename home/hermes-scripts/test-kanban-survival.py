#!/usr/bin/env python3
"""Acceptance test for kanban-survival.py (unfinished-card round trip).

Creates synthetic source/target boards, exports the unfinished cards,
imports into the target, and asserts: unfinished cards land with the right
assignee/parents/status mapping, a second import is a no-op, and a done
card already on the target is never overwritten or reopened.

Run:  python3 home/hermes-scripts/test-kanban-survival.py
Exits non-zero on the first failed assertion.
"""

import json
import os
import sqlite3
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.path.join(HERE, "kanban-survival.py")
NOW = 1797240000

SCHEMA = """
CREATE TABLE tasks (
    id TEXT PRIMARY KEY,
    title TEXT NOT NULL,
    body TEXT,
    assignee TEXT,
    status TEXT NOT NULL,
    priority INTEGER DEFAULT 0,
    created_by TEXT,
    created_at INTEGER NOT NULL,
    started_at INTEGER,
    completed_at INTEGER,
    workspace_kind TEXT NOT NULL DEFAULT 'scratch',
    workspace_path TEXT,
    branch_name TEXT,
    project_id TEXT,
    claim_lock TEXT,
    claim_expires INTEGER,
    tenant TEXT,
    result TEXT,
    idempotency_key TEXT,
    consecutive_failures INTEGER NOT NULL DEFAULT 0,
    worker_pid INTEGER,
    worker_started_at INTEGER,
    last_failure_error TEXT,
    max_runtime_seconds INTEGER,
    last_heartbeat_at INTEGER,
    current_run_id INTEGER,
    skills TEXT,
    model_override TEXT,
    provider_override TEXT,
    reasoning_effort TEXT,
    max_retries INTEGER,
    goal_mode INTEGER NOT NULL DEFAULT 0,
    goal_max_turns INTEGER,
    session_id TEXT,
    block_kind TEXT,
    block_recurrences INTEGER NOT NULL DEFAULT 0,
    scheduled_until INTEGER,
    completion_contract TEXT
);
CREATE TABLE task_links (parent_id TEXT NOT NULL, child_id TEXT NOT NULL,
                         PRIMARY KEY (parent_id, child_id));
CREATE TABLE task_events (id INTEGER PRIMARY KEY AUTOINCREMENT, task_id TEXT NOT NULL,
                          run_id INTEGER, kind TEXT NOT NULL, payload TEXT,
                          created_at INTEGER NOT NULL);
"""


def make_db(path, tasks, links=()):
    conn = sqlite3.connect(path)
    conn.executescript(SCHEMA)
    for t in tasks:
        cols = ",".join(t)
        conn.execute(
            f"INSERT INTO tasks ({cols}) VALUES ({','.join('?' * len(t))})",
            list(t.values()),
        )
    conn.executemany("INSERT INTO task_links VALUES (?, ?)", links)
    conn.commit()
    conn.close()


def query(path, sql, args=()):
    conn = sqlite3.connect(path)
    conn.row_factory = sqlite3.Row
    rows = [dict(r) for r in conn.execute(sql, args)]
    conn.close()
    return rows


def run(*args):
    proc = subprocess.run(
        [sys.executable, SCRIPT, *args], capture_output=True, text=True
    )
    print("$ kanban-survival", " ".join(args))
    print((proc.stdout + proc.stderr).strip())
    assert proc.returncode == 0, proc.stderr
    return proc.stdout


def main():
    with tempfile.TemporaryDirectory(prefix="kanban-survival-test-") as td:
        src = os.path.join(td, "src.db")
        dst = os.path.join(td, "dst.db")
        export = os.path.join(td, "unfinished.json")

        make_db(src, [
            dict(id="t_done1", title="finished on source", status="done",
                 assignee="steward", created_at=NOW, created_by="test"),
            dict(id="t_ready1", title="ready card", body="body-ready",
                 status="ready", assignee="scout", priority=5,
                 created_at=NOW + 1, created_by="test"),
            dict(id="t_blocked1", title="blocked card", status="blocked",
                 assignee="steward", block_kind="needs_input",
                 created_at=NOW + 2, created_by="test"),
            dict(id="t_sched1", title="scheduled card", status="scheduled",
                 assignee="watcher", scheduled_until=NOW + 3600,
                 created_at=NOW + 3, created_by="test"),
            dict(id="t_run1", title="was running", status="running",
                 assignee="steward", created_at=NOW + 4, created_by="test",
                 claim_lock="nixos-server:1", worker_pid=4242),
            dict(id="t_parent1", title="parent card", status="ready",
                 assignee="steward", created_at=NOW + 5, created_by="test"),
            dict(id="t_child1", title="child card", status="todo",
                 assignee="archiver", created_at=NOW + 6, created_by="test"),
            dict(id="t_wt1", title="worktree card", status="ready",
                 assignee="steward", workspace_kind="worktree",
                 workspace_path="/nonexistent/on/source",
                 branch_name="wt/t_wt1", created_at=NOW + 7, created_by="test"),
            dict(id="t_clash1", title="source copy of clash", status="ready",
                 assignee="steward", created_at=NOW + 8, created_by="test"),
            dict(id="t_idem1", title="idempotency clash", status="ready",
                 assignee="steward", idempotency_key="k1",
                 created_at=NOW + 9, created_by="test"),
        ], links=[("t_parent1", "t_child1")])

        make_db(dst, [
            dict(id="t_clash1", title="DESKTOP DONE - do not touch",
                 status="done", assignee="steward", created_at=NOW - 10,
                 created_by="desktop"),
            dict(id="t_other9", title="same idempotency key, other id",
                 status="ready", assignee="scout", idempotency_key="k1",
                 created_at=NOW - 9, created_by="desktop"),
        ])

        run("export", "--force", "--db", src, "-o", export)
        payload = json.load(open(export))
        exported_ids = {t["id"] for t in payload["tasks"]}
        print("exported ids:", sorted(exported_ids))
        assert "t_done1" not in exported_ids, "done card must not be exported"
        assert {"t_ready1", "t_blocked1", "t_run1", "t_child1"} <= exported_ids
        child = next(t for t in payload["tasks"] if t["id"] == "t_child1")
        assert child["parents"] == ["t_parent1"], child

        run("import", "--force", "--db", dst, export)
        by_id = {r["id"]: r for r in query(dst, "SELECT * FROM tasks")}
        assert by_id["t_ready1"]["assignee"] == "scout"
        assert by_id["t_ready1"]["body"] == "body-ready"
        assert by_id["t_ready1"]["priority"] == 5
        assert by_id["t_blocked1"]["status"] == "blocked"
        assert by_id["t_blocked1"]["block_kind"] == "needs_input"
        assert by_id["t_sched1"]["status"] == "scheduled"
        assert by_id["t_sched1"]["scheduled_until"] == NOW + 3600
        assert by_id["t_run1"]["status"] == "ready", "running must map to ready"
        assert by_id["t_run1"]["claim_lock"] is None
        assert by_id["t_parent1"]["status"] == "ready"
        assert by_id["t_child1"]["status"] == "todo", "child waits for parent"
        assert by_id["t_child1"]["assignee"] == "archiver"
        links = {(r["parent_id"], r["child_id"])
                 for r in query(dst, "SELECT * FROM task_links")}
        assert ("t_parent1", "t_child1") in links, links
        assert by_id["t_wt1"]["status"] == "triage", "worktree card parked"
        assert by_id["t_wt1"]["workspace_path"] is None
        assert by_id["t_clash1"]["status"] == "done"
        assert by_id["t_clash1"]["title"] == "DESKTOP DONE - do not touch"
        assert "t_idem1" not in by_id, "idempotency-key clash must skip"
        assert "t_done1" not in by_id
        count1 = len(by_id)
        print(f"after import 1: {count1} tasks, links={sorted(links)}")
        assert count1 == 9, sorted(by_id)

        out = run("import", "--force", "--db", dst, "--dry-run", export)
        assert "would import 0" in out, out
        out = run("import", "--force", "--db", dst, export)
        assert "imported 0 task(s)" in out, out
        by_id2 = {r["id"]: r for r in query(dst, "SELECT * FROM tasks")}
        links2 = {(r["parent_id"], r["child_id"])
                  for r in query(dst, "SELECT * FROM task_links")}
        assert len(by_id2) == count1, "second import must create nothing"
        assert links2 == links
        assert by_id2["t_clash1"]["status"] == "done"
        assert by_id2["t_clash1"]["title"] == "DESKTOP DONE - do not touch"
        print(f"after import 2: {len(by_id2)} tasks (no-op), clash still done")
        print("PASS: unfinished cards survived; status mapping, parent edge, "
              "idempotence and done-protection all hold")


if __name__ == "__main__":
    main()
