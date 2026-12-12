#!/usr/bin/env python3
"""Sweep stale cargo target/ dirs from viewport Kanban worktrees.

A target/ is deleted only when ALL hold:
- path matches ~/git/viewport/.worktrees/t_<id>/target exactly
- task <id> is not `running` on the viewport board (ready tasks keep
  their worktree checkout; only the rebuildable target/ cache goes)
- no cargo/rustc/clippy process has its cwd inside that worktree
  (re-checked immediately before deletion)
- target dir untouched (max of atime/mtime) for > MIN_AGE_DAYS

Dry-run by default; --apply deletes. One log line per action to
~/.hermes/logs/sweep-targets.log. Any board/process query failure
aborts the whole sweep (fail-safe: delete nothing).
"""
import datetime
import json
import pathlib
import shutil
import subprocess
import sys
import time

HOME = pathlib.Path.home()
WORKTREES = HOME / "git" / "viewport" / ".worktrees"
LOG = HOME / ".hermes" / "logs" / "sweep-targets.log"
MIN_AGE_DAYS = 2


def log(msg):
    line = f"{datetime.datetime.now().astimezone().isoformat()} {msg}"
    print(line, flush=True)
    try:
        LOG.parent.mkdir(parents=True, exist_ok=True)
        with LOG.open("a") as f:
            f.write(line + "\n")
    except Exception:
        pass


def hermes_bin():
    found = shutil.which("hermes")
    if found:
        return found
    for cand in [HOME / ".local/bin/hermes",
                 pathlib.Path(f"/etc/profiles/per-user/{HOME.name}/bin/hermes")]:
        if cand.exists():
            return str(cand)
    return None


def board_statuses(hermes):
    try:
        out = subprocess.run(
            [hermes, "kanban", "--board", "viewport", "list", "--json"],
            capture_output=True, text=True, timeout=60,
        ).stdout
        data = json.loads(out) if out.strip() else []
        tasks = data if isinstance(data, list) else data.get("tasks", [])
        return {t.get("id"): t.get("status") for t in tasks}
    except Exception as e:
        log(f"WARN board query failed ({e}); sweeping nothing")
        return None


def task_status(hermes, tid):
    try:
        out = subprocess.run(
            [hermes, "kanban", "--board", "viewport", "show", tid],
            capture_output=True, text=True, timeout=30,
        ).stdout
        for line in out.splitlines():
            if "status:" in line:
                return line.split("status:", 1)[1].strip().split()[0]
    except Exception:
        pass
    return None


def live_build_worktrees():
    live = set()
    try:
        out = subprocess.run(["ps", "-eo", "pid=,comm="],
                             capture_output=True, text=True, timeout=30).stdout
        pids = [l.split()[0] for l in out.splitlines()
                if l.strip() and any(c in l for c in ("rustc", "cargo", "clippy"))]
        for pid in pids:
            try:
                cwd = pathlib.Path(f"/proc/{pid}/cwd").resolve()
                s = str(cwd)
                if "/.worktrees/" in s:
                    live.add(s.split("/.worktrees/")[1].split("/")[0])
            except Exception:
                pass
    except Exception as e:
        log(f"WARN live-build scan failed ({e}); sweeping nothing")
        return None
    return live


def dir_size(p):
    total = 0
    for f in p.rglob("*"):
        try:
            if f.is_file() and not f.is_symlink():
                total += f.stat().st_size
        except Exception:
            pass
    return total


def main():
    apply = "--apply" in sys.argv
    hermes = hermes_bin()
    if not hermes:
        log("WARN hermes binary not found; sweeping nothing")
        return 1
    statuses = board_statuses(hermes)
    if statuses is None:
        return 1
    live = live_build_worktrees()
    if live is None:
        return 1
    if not WORKTREES.is_dir():
        log("SKIP no worktrees dir")
        return 0
    now = time.time()
    swept = kept = freed = 0
    for wt in sorted(WORKTREES.iterdir()):
        if not wt.is_dir() or not wt.name.startswith("t_"):
            continue
        tgt = wt / "target"
        if not tgt.is_dir():
            continue
        tid = wt.name
        status = statuses.get(tid, "missing")
        if status == "running":
            kept += 1
            continue
        if tid in live:
            log(f"KEEP {tid} status={status} reason=live-build")
            kept += 1
            continue
        st = tgt.stat()
        age_days = (now - max(st.st_atime, st.st_mtime)) / 86400
        if age_days < MIN_AGE_DAYS:
            kept += 1
            continue
        size = dir_size(tgt)
        if apply:
            # Final re-checks: the task may have been claimed, or a build
            # started, since the snapshot above.
            if task_status(hermes, tid) == "running":
                log(f"KEEP {tid} reason=claimed-during-sweep")
                kept += 1
                continue
            live2 = live_build_worktrees()
            if live2 is None or tid in live2:
                log(f"KEEP {tid} reason=live-build-recheck")
                kept += 1
                continue
            shutil.rmtree(tgt, ignore_errors=True)
            log(f"SWEPT {tid} status={status} age={age_days:.1f}d freed={size/1073741824:.2f}GiB")
        else:
            log(f"DRY {tid} status={status} age={age_days:.1f}d would-free={size/1073741824:.2f}GiB")
        swept += 1
        freed += size
    log(f"DONE apply={apply} swept={swept} kept={kept} freed={freed/1073741824:.2f}GiB")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
