#!/usr/bin/env python3
"""Sweep stale cargo target/ dirs from viewport Kanban worktrees and
per-profile worker scratch caches.

Two roots are swept:

1. ~/Documents/git/Viewport/.worktrees/t_<id>/target -- deleted only when the task
   is not `running` on the viewport board, no cargo/rustc/clippy process
   has its cwd inside that worktree, and the dir is untouched for more
   than MIN_AGE_DAYS.

2. ~/.hermes/profiles/*/cache/scratch/*-target and target-* -- these are
   where worker builds land when a task sets CARGO_TARGET_DIR into its
   profile scratch (2026-12-12: 40G accumulated there and filled the
   disk). Deleted only when no live process references the path (env
   TMPDIR/CARGO_TARGET_DIR/PWD or cwd), the dir name carries no
   currently-running task id, and it is untouched for more than
   SCRATCH_MIN_AGE_HOURS.

Dry-run by default; --apply deletes. One log line per action to
~/.hermes/logs/sweep-targets.log. Any board/process query failure aborts
the sweep (fail-safe: delete nothing).
"""
import datetime
import json
import os
import pathlib
import shutil
import subprocess
import sys
import time

HOME = pathlib.Path.home()
WORKTREES = HOME / "Documents" / "git" / "Viewport" / ".worktrees"
PROFILES = HOME / ".hermes" / "profiles"
LOG = HOME / ".hermes" / "logs" / "sweep-targets.log"
MIN_AGE_DAYS = 2
SCRATCH_MIN_AGE_HOURS = 6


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


def live_state():
    """(worktree ids with cargo cwd, set of live referenced paths)."""
    live_wt = set()
    live_paths = set()
    try:
        out = subprocess.run(["ps", "-eo", "pid=,comm="],
                             capture_output=True, text=True, timeout=30).stdout
        pids = [l.split()[0] for l in out.splitlines()
                if l.strip() and any(c in l for c in ("rustc", "cargo", "clippy"))]
    except Exception as e:
        log(f"WARN process scan failed ({e}); sweeping nothing")
        return None, None
    for pid in pids:
        try:
            cwd = pathlib.Path(f"/proc/{pid}/cwd").resolve()
            s = str(cwd)
            if "/.worktrees/" in s:
                live_wt.add(s.split("/.worktrees/")[1].split("/")[0])
        except Exception:
            pass
    for pid in os.listdir("/proc"):
        if not pid.isdigit():
            continue
        try:
            env = pathlib.Path(f"/proc/{pid}/environ").read_bytes().split(b"\0")
            for kv in env:
                k, _, v = kv.partition(b"=")
                if k in (b"TMPDIR", b"CARGO_TARGET_DIR", b"PWD"):
                    live_paths.add(v.decode("utf-8", "replace"))
            live_paths.add(os.readlink(f"/proc/{pid}/cwd"))
        except Exception:
            pass
    return live_wt, live_paths


def dir_size(p):
    total = 0
    for f in p.rglob("*"):
        try:
            if f.is_file() and not f.is_symlink():
                total += f.stat().st_size
        except Exception:
            pass
    return total


def sweep_worktrees(hermes, statuses, apply):
    if not WORKTREES.is_dir():
        log("SKIP no worktrees dir")
        return 0, 0
    now = time.time()
    swept = freed = 0
    for wt in sorted(WORKTREES.iterdir()):
        if not wt.is_dir() or not wt.name.startswith("t_"):
            continue
        tgt = wt / "target"
        if not tgt.is_dir():
            continue
        tid = wt.name
        status = statuses.get(tid, "missing")
        if status == "running":
            continue
        live_wt, _ = live_state()
        if live_wt is None or tid in live_wt:
            continue
        st = tgt.stat()
        age_days = (now - max(st.st_atime, st.st_mtime)) / 86400
        if age_days < MIN_AGE_DAYS:
            continue
        size = dir_size(tgt)
        if apply:
            if task_status(hermes, tid) == "running":
                log(f"KEEP {tid} reason=claimed-during-sweep")
                continue
            shutil.rmtree(tgt, ignore_errors=True)
            log(f"SWEPT-WT {tid} status={status} age={age_days:.1f}d freed={size/1073741824:.2f}GiB")
        else:
            log(f"DRY-WT {tid} status={status} age={age_days:.1f}d would-free={size/1073741824:.2f}GiB")
        swept += 1
        freed += size
    return swept, freed


def sweep_scratch(statuses, live_paths, apply):
    now = time.time()
    swept = freed = 0
    running_ids = [tid for tid, st in statuses.items() if st == "running"]
    for prof in sorted(PROFILES.iterdir()) if PROFILES.is_dir() else []:
        scratch = prof / "cache" / "scratch"
        if not scratch.is_dir():
            continue
        for child in sorted(scratch.iterdir()):
            name = child.name
            if not (name.endswith("-target") or name.startswith("target-")):
                continue
            if not child.is_dir():
                continue
            if any(tid in name for tid in running_ids):
                log(f"KEEP {prof.name}/{name} reason=running-task")
                continue
            s = str(child)
            if any(v == s or v.startswith(s + "/") for v in live_paths):
                log(f"KEEP {prof.name}/{name} reason=live-referenced")
                continue
            age_h = (now - child.stat().st_mtime) / 3600
            if age_h < SCRATCH_MIN_AGE_HOURS:
                continue
            size = dir_size(child)
            if apply:
                shutil.rmtree(child, ignore_errors=True)
                log(f"SWEPT-SCRATCH {prof.name}/{name} age={age_h:.1f}h freed={size/1073741824:.2f}GiB")
            else:
                log(f"DRY-SCRATCH {prof.name}/{name} age={age_h:.1f}h would-free={size/1073741824:.2f}GiB")
            swept += 1
            freed += size
    return swept, freed


def main():
    apply = "--apply" in sys.argv
    hermes = hermes_bin()
    if not hermes:
        log("WARN hermes binary not found; sweeping nothing")
        return 1
    statuses = board_statuses(hermes)
    if statuses is None:
        return 1
    live_wt, live_paths = live_state()
    if live_wt is None:
        return 1
    wt_swept, wt_freed = sweep_worktrees(hermes, statuses, apply)
    sc_swept, sc_freed = sweep_scratch(statuses, live_paths, apply)
    log(
        f"DONE apply={apply} worktrees={wt_swept} scratch_dirs={sc_swept} "
        f"freed={(wt_freed + sc_freed) / 1073741824:.2f}GiB"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
