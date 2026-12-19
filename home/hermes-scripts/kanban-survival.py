#!/usr/bin/env python3
"""Durable round trip for unfinished Kanban cards (ephemeral host teardown).

The ephemeral compute host (``nixos-server-ephemeral``, Vultr) is destroyed
when a session ends (docs/vultr-ephemeral-server.md), and its local ``viewport`` board
would lose every unfinished card with it.  This script is the explicit,
runbook-driven export/import that carries those cards back to the desktop's
long-lived ``viewport`` board:

    # on the compute host, BEFORE teardown (role=compute):
    python3 ~/.hermes/scripts/kanban-survival.py export \
        --board viewport -o ~/viewport-unfinished.json
    # transfer over the tailnet (never through git):
    scp ~/viewport-unfinished.json nixos-desktop:~/.hermes/kanban/
    # on the desktop (role=messaging):
    python3 ~/.hermes/scripts/kanban-survival.py import \
        --board viewport ~/.hermes/kanban/viewport-unfinished.json

Why not ``hermes kanban boards export|import``?  That pair exists upstream,
but it is whole-board only: import always lands as a NEW board (slug
auto-suffixed on collision) and can never merge into the existing desktop
``viewport`` board, so a second import would mint ``viewport-2`` instead of
being a no-op.  It also ships ``kanban.db`` inside the archive.  The format
here is therefore a plain JSON dump of the portable ``tasks`` columns plus
the ``task_links`` edges (no SQLite file as interchange), merged into the
target board keyed by task id.

Semantics (see home/hermes-scripts/README.md §"Kanban survival"):

- Direction is one-way: the compute host exports, the desktop imports
  (``/etc/hermes-role`` is enforced when the marker is present).
- Import is idempotent and keyed by task id: an existing card is skipped,
  never overwritten, and a card already ``done``/``archived`` on the target
  is never reopened.  A non-archived card with the same ``idempotency_key``
  under a different id is skipped too.  Re-importing the same file twice is
  a no-op.
- ``running`` on the source becomes ``ready`` on the target: the worker
  process is gone with the host, so there is no claim to honour.
- Machine-local state never travels: claims, PIDs, heartbeats, session ids,
  project links, workspace paths and failure counters are dropped.
  ``dir``/``worktree`` cards that would be dispatchable on the target are
  parked in ``triage`` with their workspace cleared (mirroring upstream
  board import) until a human repoints them.
- A card whose (surviving) parents are unfinished lands in ``todo`` behind
  them; a ``todo`` whose listed parents are all terminal or absent (they
  were finished on the source, hence not exported) is promoted to ``ready``.

Stdlib only, so it runs identically on both hosts and in tests without a
Hermes install.  The target board DB itself is never created here: the
desktop board bootstrap owns schema creation, and import refuses a DB that
lacks the ``tasks``/``task_links`` tables instead of inventing a schema.
"""

import argparse
import json
import os
import sqlite3
import sys
import tempfile
import time

FORMAT = "hermes-kanban-unfinished"
FORMAT_VERSION = 1

TERMINAL = ("done", "archived")
# Statuses the dispatcher can act on without a human; dir/worktree cards in
# these cannot be rebuilt on the importing machine (upstream board import
# parks exactly this set in triage).
DISPATCHABLE = ("ready", "running", "todo", "scheduled")
VALID_STATUSES = {
    "triage", "todo", "ready", "running", "blocked", "review", "scheduled",
    "done", "archived",
}
VALID_BLOCK_KINDS = {"dependency", "needs_input", "capability", "transient"}
VALID_WORKSPACE_KINDS = {"scratch", "dir", "worktree"}

# Portable tasks columns, in dump order.  Export intersects this with the
# source schema and import intersects it with the target schema, so additive
# upstream columns flow through and older boards on either side still work.
PORTABLE_COLUMNS = [
    "id", "title", "body", "assignee", "status", "priority", "created_by",
    "created_at", "tenant", "idempotency_key", "workspace_kind",
    "branch_name", "max_runtime_seconds", "skills", "model_override",
    "provider_override", "reasoning_effort", "max_retries", "goal_mode",
    "goal_max_turns", "block_kind", "scheduled_until", "completion_contract",
]
REQUIRED_COLUMNS = {"id", "title", "status", "created_at"}


def board_db_path(board):
    root = os.environ.get("HERMES_KANBAN_HOME", "").strip() or os.path.expanduser(
        "~/.hermes/kanban"
    )
    return os.path.join(root, "boards", board, "kanban.db")


def role_marker():
    try:
        with open("/etc/hermes-role") as fh:
            return fh.read().strip() or None
    except OSError:
        return None


def check_role(want, force):
    """Enforce compute→desktop direction when /etc/hermes-role is present.

    Absent marker (dev host, test, pre-provisioning) warns and proceeds:
    the marker is written by the fleet role module (services.hermes.role),
    and a missing file means this host is not yet under that regime, not
    that the direction is wrong.
    """
    role = role_marker()
    if force or role is None:
        if role is None and not force:
            print("kanban-survival: warning: no /etc/hermes-role marker; "
                  "role direction not enforced", file=sys.stderr)
        return
    if role != want:
        raise SystemExit(
            f"kanban-survival: refusing: this host's role is {role!r}, "
            f"this operation requires {want!r} (pass --force to override)"
        )


def table_columns(conn, table):
    return [r[1] for r in conn.execute(f"PRAGMA table_info({table})")]


def snapshot_db(src_path):
    """Consistent copy of a live (WAL) board DB via SQLite's backup API.

    Returns a temp file path the caller must unlink.  A plain file copy
    would miss the -wal sidecar while the dispatcher is still running.
    """
    fd, tmp = tempfile.mkstemp(prefix="kanban-survival-", suffix=".db")
    os.close(fd)
    src = sqlite3.connect(f"file:{src_path}?mode=ro", uri=True, timeout=120)
    try:
        dst = sqlite3.connect(tmp, timeout=120)
        try:
            src.backup(dst)
        finally:
            dst.close()
    finally:
        src.close()
    return tmp


# --------------------------------------------------------------------------
# Export
# --------------------------------------------------------------------------

def do_export(args):
    check_role("compute", args.force)
    db_path = args.db or board_db_path(args.board)
    if not os.path.isfile(db_path):
        raise SystemExit(f"kanban-survival: board DB not found: {db_path}")
    tmp = snapshot_db(db_path)
    try:
        conn = sqlite3.connect(tmp)
        try:
            conn.row_factory = sqlite3.Row
            cols = [c for c in PORTABLE_COLUMNS if c in table_columns(conn, "tasks")]
            missing = REQUIRED_COLUMNS - set(cols)
            if missing:
                raise SystemExit(
                    f"kanban-survival: source DB is missing required "
                    f"tasks columns {sorted(missing)}; refusing to guess"
                )
            placeholders = ",".join("?" * len(TERMINAL))
            rows = conn.execute(
                f"SELECT {','.join(cols)} FROM tasks "
                f"WHERE status NOT IN ({placeholders}) "
                f"ORDER BY created_at, id",
                TERMINAL,
            ).fetchall()
            tasks = [dict(r) for r in rows]
            ids = {t["id"] for t in tasks}
            links = []
            if table_columns(conn, "task_links"):
                for parent, child in conn.execute(
                    "SELECT parent_id, child_id FROM task_links ORDER BY parent_id, child_id"
                ):
                    links.append([parent, child])
                by_id = {t["id"]: t for t in tasks}
                for parent, child in links:
                    if child in by_id:
                        by_id[child].setdefault("parents", []).append(parent)
            for t in tasks:
                t.setdefault("parents", [])
        finally:
            conn.close()
    finally:
        os.unlink(tmp)

    payload = {
        "format": FORMAT,
        "format_version": FORMAT_VERSION,
        "board": args.board,
        "exported_at": int(time.time()),
        "exported_from": os.uname().nodename if hasattr(os, "uname") else "",
        "counts": {"tasks": len(tasks), "links": len(links)},
        "tasks": tasks,
        "links": links,
    }
    out_dir = os.path.dirname(os.path.abspath(args.output))
    os.makedirs(out_dir, exist_ok=True)
    fd, tmp_out = tempfile.mkstemp(prefix=".kanban-survival-", dir=out_dir)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            json.dump(payload, fh, indent=2, ensure_ascii=False)
            fh.write("\n")
            fh.flush()
            os.fsync(fh.fileno())
        os.replace(tmp_out, args.output)
    except BaseException:
        try:
            os.unlink(tmp_out)
        except OSError:
            pass
        raise
    unfinished = sorted({t["status"] for t in tasks})
    print(f"exported {len(tasks)} unfinished task(s) "
          f"({', '.join(unfinished) or 'none'}) from board {args.board!r} "
          f"-> {args.output}")
    return 0


# --------------------------------------------------------------------------
# Import
# --------------------------------------------------------------------------

def load_payload(path):
    try:
        with open(path, encoding="utf-8-sig") as fh:
            payload = json.load(fh)
    except FileNotFoundError:
        raise SystemExit(f"kanban-survival: export file not found: {path}")
    except json.JSONDecodeError as exc:
        raise SystemExit(f"kanban-survival: {path} is not valid JSON: {exc}")
    if not isinstance(payload, dict) or payload.get("format") != FORMAT:
        raise SystemExit(
            f"kanban-survival: {path} is not a {FORMAT} export "
            f"(format={payload.get('format') if isinstance(payload, dict) else None!r})"
        )
    version = payload.get("format_version")
    if not isinstance(version, int) or version > FORMAT_VERSION:
        raise SystemExit(
            f"kanban-survival: export format version {version!r} is newer "
            f"than this script understands (max {FORMAT_VERSION})"
        )
    tasks = payload.get("tasks")
    if not isinstance(tasks, list):
        raise SystemExit("kanban-survival: export has no tasks list")
    seen = set()
    for t in tasks:
        if not isinstance(t, dict) or not t.get("id") or not t.get("title"):
            raise SystemExit("kanban-survival: every exported task needs id and title")
        if t["id"] in seen:
            raise SystemExit(f"kanban-survival: duplicate task id in export: {t['id']}")
        seen.add(t["id"])
        parents = t.get("parents") or []
        if not isinstance(parents, list) or t["id"] in parents:
            raise SystemExit(f"kanban-survival: task {t['id']} has invalid parents")
    return payload


def topo_order(tasks):
    """Parents before children; cycles are a hard error (no writes yet)."""
    by_id = {t["id"]: t for t in tasks}
    order, done, visiting = [], set(), set()

    def visit(tid):
        if tid in done:
            return
        if tid in visiting:
            raise SystemExit(f"kanban-survival: dependency cycle at {tid}")
        visiting.add(tid)
        for parent in by_id[tid].get("parents") or []:
            if parent in by_id:
                visit(parent)
        visiting.discard(tid)
        done.add(tid)
        order.append(by_id[tid])

    for t in tasks:
        visit(t["id"])
    return order


def importable_row(task, target_cols, now):
    """Project an exported task onto portable, target-present columns."""
    status = task.get("status") or "ready"
    if status not in VALID_STATUSES:
        status = "ready"
    if status == "running":
        status = "ready"  # the worker died with the exporting host
    row = {}
    for col in PORTABLE_COLUMNS:
        if col not in target_cols or col in ("id", "status"):
            continue
        if col not in task:
            continue
        value = task[col]
        if col == "skills" and isinstance(value, list):
            value = json.dumps(value) if value else None
        if col == "priority":
            try:
                value = int(value)  # type: ignore[arg-type]
            except (TypeError, ValueError):
                value = 0
        if col == "created_at":
            try:
                value = int(value)  # type: ignore[arg-type]
            except (TypeError, ValueError):
                value = now
            if value <= 0:
                value = now
        if col == "block_kind" and value not in VALID_BLOCK_KINDS:
            value = None
        if col == "workspace_kind" and value not in VALID_WORKSPACE_KINDS:
            value = "scratch"
        if col == "goal_mode":
            value = 1 if value else 0
        row[col] = value
    row.setdefault("created_at", now)
    row.setdefault("workspace_kind", "scratch")
    # Workspace paths are machine-local and never travel (also for
    # blocked/review cards, whose status survives): a scratch workspace is
    # rebuilt on claim, dir/worktree must be repointed by a human.
    row["branch_name"] = None
    if "workspace_path" in target_cols:
        row["workspace_path"] = None
    parked = (
        row.get("workspace_kind") in ("dir", "worktree")
        and status in DISPATCHABLE
    )
    if parked:
        status = "triage"
    row["id"] = task["id"]
    row["status"] = status
    return row, parked


def do_import(args):
    check_role("messaging", args.force)
    payload = load_payload(args.file)
    tasks = payload["tasks"]
    # Links from the file are authoritative for edges among exported tasks;
    # per-task parents are too.  Union them so either representation works.
    link_parents = {}
    for edge in payload.get("links") or []:
        if isinstance(edge, (list, tuple)) and len(edge) == 2:
            link_parents.setdefault(edge[1], []).append(edge[0])
    for t in tasks:
        merged = list(dict.fromkeys((t.get("parents") or []) + link_parents.get(t["id"], [])))
        t["parents"] = merged

    db_path = args.db or board_db_path(args.board)
    if not os.path.isfile(db_path):
        raise SystemExit(
            f"kanban-survival: target board DB not found: {db_path} "
            f"(create the board with `hermes kanban init` first; this "
            f"script never invents a schema)"
        )
    ordered = topo_order(tasks)
    now = int(time.time())
    stats = {
        "imported": 0, "skipped_existing": 0, "skipped_terminal": 0,
        "skipped_idempotency": 0, "skipped_terminal_in_file": 0,
        "links_added": 0, "parked_triage": 0,
    }
    conn = sqlite3.connect(db_path, timeout=120, isolation_level=None)
    try:
        conn.execute("PRAGMA busy_timeout=120000")
        target_cols = table_columns(conn, "tasks")
        if not REQUIRED_COLUMNS.issubset(set(target_cols)) or not table_columns(conn, "task_links"):
            raise SystemExit(
                "kanban-survival: target DB lacks tasks/task_links tables; "
                "refusing to import into an uninitialised board"
            )
        has_events = bool(table_columns(conn, "task_events"))
        conn.execute("BEGIN IMMEDIATE")
        try:
            for task in ordered:
                tid = task["id"]
                src_status = task.get("status") or "ready"
                if src_status in TERMINAL:
                    stats["skipped_terminal_in_file"] += 1
                    continue
                existing = conn.execute(
                    "SELECT status, idempotency_key FROM tasks WHERE id = ?", (tid,)
                ).fetchone()
                if existing:
                    # Never overwrite, never reopen: whatever state the
                    # desktop card is in (done/archived included) wins.
                    stats["skipped_existing"] += 1
                    if existing[0] in TERMINAL:
                        stats["skipped_terminal"] += 1
                    continue
                idem = task.get("idempotency_key")
                if idem:
                    clash = conn.execute(
                        "SELECT id FROM tasks WHERE idempotency_key = ? "
                        "AND status NOT IN ('archived') LIMIT 1", (idem,)
                    ).fetchone()
                    if clash:
                        stats["skipped_idempotency"] += 1
                        continue
                row, parked = importable_row(task, set(target_cols), now)
                exported_parents = task.get("parents") or []
                # Resolve parents against the target as it now stands
                # (pre-existing cards plus parents imported above, thanks
                # to topo order).  Unresolvable parents were terminal on
                # the source and therefore not exported.
                parent_statuses = []
                for pid in exported_parents:
                    prow = conn.execute(
                        "SELECT status FROM tasks WHERE id = ?", (pid,)
                    ).fetchone()
                    if prow:
                        parent_statuses.append(prow[0])
                final = row["status"]
                if final != "triage":  # parked dir/worktree stays parked
                    if exported_parents and final == "todo" and (
                        not parent_statuses
                        or all(s in TERMINAL for s in parent_statuses)
                    ):
                        final = "ready"
                    elif final in ("ready",) and any(
                        s not in TERMINAL for s in parent_statuses
                    ):
                        final = "todo"
                    row["status"] = final
                cols = [c for c in row if c in target_cols]
                conn.execute(
                    f"INSERT INTO tasks ({','.join(cols)}) "
                    f"VALUES ({','.join('?' * len(cols))})",
                    [row[c] for c in cols],
                )
                if parked:
                    stats["parked_triage"] += 1
                for pid in exported_parents:
                    if conn.execute(
                        "SELECT 1 FROM tasks WHERE id = ?", (pid,)
                    ).fetchone():
                        conn.execute(
                            "INSERT OR IGNORE INTO task_links (parent_id, child_id) "
                            "VALUES (?, ?)", (pid, tid),
                        )
                        stats["links_added"] += 1
                if has_events:
                    conn.execute(
                        "INSERT INTO task_events (task_id, run_id, kind, payload, created_at) "
                        "VALUES (?, NULL, 'imported', ?, ?)",
                        (tid, json.dumps({
                            "from_board": payload.get("board"),
                            "from_status": src_status,
                            "status": row["status"],
                            "exported_at": payload.get("exported_at"),
                        }, ensure_ascii=False), now),
                    )
                stats["imported"] += 1
            if args.dry_run:
                conn.execute("ROLLBACK")
            else:
                conn.execute("COMMIT")
        except BaseException:
            try:
                conn.execute("ROLLBACK")
            except sqlite3.Error:
                pass
            raise
    finally:
        conn.close()
    verb = "would import" if args.dry_run else "imported"
    print(
        f"{verb} {stats['imported']} task(s) into board {args.board!r}; "
        f"skipped {stats['skipped_existing']} existing "
        f"({stats['skipped_terminal']} done/archived, "
        f"{stats['skipped_idempotency']} idempotency-key, "
        f"{stats['skipped_terminal_in_file']} terminal in file); "
        f"{stats['links_added']} link(s) added; "
        f"{stats['parked_triage']} parked in triage"
    )
    return 0


def main(argv=None):
    parser = argparse.ArgumentParser(
        description="Export/import unfinished Kanban cards across host teardown."
    )
    sub = parser.add_subparsers(dest="cmd", required=True)
    for name in ("export", "import"):
        p = sub.add_parser(name)
        p.add_argument("--board", default="viewport",
                       help="board slug (default: viewport)")
        p.add_argument("--db", help="explicit kanban.db path (overrides --board)")
        p.add_argument("--force", action="store_true",
                       help="override the /etc/hermes-role direction check")
    pe = sub.choices["export"]
    pe.add_argument("-o", "--output", required=True,
                    help="JSON export path (written atomically)")
    pi = sub.choices["import"]
    pi.add_argument("file", help="JSON export produced by `export`")
    pi.add_argument("--dry-run", action="store_true",
                    help="report what would be imported, write nothing")
    args = parser.parse_args(argv)
    if args.cmd == "export":
        return do_export(args)
    return do_import(args)


if __name__ == "__main__":
    sys.exit(main())
