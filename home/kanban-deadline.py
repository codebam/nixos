#!/usr/bin/env python3
"""Stop every worker on a Kanban board, using the board's own record of pids.

`hermes-kill-batch` runs this after the deadline expires. Workers are detached
`systemd-run --user --scope` units, so stopping the gateway does not stop them
and SIGTERM-ing the wrong pid is worse than doing nothing. The board DB is the
only authority on which pids are workers, so read it and kill exactly those.

Usage: kanban-deadline.py [board] [--grace SECONDS] [--dry-run]
Exit: 0 when every recorded worker is gone, 1 if any survived SIGKILL.
"""
from __future__ import annotations

import argparse
import os
import signal
import sqlite3
import sys
import time
from pathlib import Path

HERMES_HOME = Path(os.environ.get("HERMES_HOME") or Path.home() / ".hermes")


def db_for(board: str) -> Path:
    return HERMES_HOME / "kanban" / "boards" / board / "kanban.db"


def running_workers(board: str) -> list[tuple[str, int]]:
    db = db_for(board)
    if not db.exists():
        raise SystemExit(f"no board database at {db}")
    con = sqlite3.connect(f"file:{db}?mode=ro", uri=True)
    try:
        rows = con.execute(
            "SELECT id, worker_pid FROM tasks "
            "WHERE status='running' AND worker_pid IS NOT NULL"
        ).fetchall()
    finally:
        con.close()
    return [(tid, int(pid)) for tid, pid in rows]


def alive(pid: int) -> bool:
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    return True


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("board", nargs="?", default="viewport")
    ap.add_argument("--grace", type=float, default=20.0,
                    help="seconds between SIGTERM and SIGKILL (default 20)")
    ap.add_argument("--dry-run", action="store_true")
    args = ap.parse_args()

    workers = running_workers(args.board)
    if not workers:
        print(f"kanban-deadline: no running workers on '{args.board}'")
        return 0

    print(f"kanban-deadline: {len(workers)} worker(s) on '{args.board}'")
    for tid, pid in workers:
        if not alive(pid):
            print(f"  {tid} pid {pid}: already gone")
            continue
        if args.dry_run:
            print(f"  {tid} pid {pid}: would SIGTERM")
            continue
        print(f"  {tid} pid {pid}: SIGTERM")
        try:
            os.kill(pid, signal.SIGTERM)
        except ProcessLookupError:
            pass

    if args.dry_run:
        return 0

    deadline = time.time() + args.grace
    while time.time() < deadline:
        if not any(alive(pid) for _, pid in workers):
            print("kanban-deadline: all workers exited after SIGTERM")
            return 0
        time.sleep(1)

    survivors = [(tid, pid) for tid, pid in workers if alive(pid)]
    for tid, pid in survivors:
        print(f"  {tid} pid {pid}: SIGKILL")
        try:
            os.kill(pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
    time.sleep(2)
    left = [(tid, pid) for tid, pid in workers if alive(pid)]
    if left:
        print(f"kanban-deadline: {len(left)} worker(s) survived SIGKILL: {left}",
              file=sys.stderr)
        return 1
    print("kanban-deadline: all workers stopped")
    return 0


if __name__ == "__main__":
    sys.exit(main())
