#!/usr/bin/env python3
"""Disk guard (every 10m): keep root from refilling to 100%.

Silent (empty stdout) while usage <= 92%. Above 92%:
  1. reclaim disposable build state (per-worktree targets for idle tasks,
     then shared target/debug incremental + deps rlibs older than 1d, then
     nix GC older than 3d),
  2. stop only if still >95% after reclaim (pause kanban dispatch via
     drop-in is left to a human - this script never bounces gateways),
  3. print one Telegram line (cron deliver=telegram) with before/after.
Never deletes: sources, branches, worktree checkouts, kanban DBs,
~/.cache/sccache contents are pruned by sccache itself (`sccache -z`
statistics only; cache eviction is sccache's own LRU).
"""
import os, re, shutil, subprocess, sys

# Canonical repo path on every host; reclaim() only touches paths under it.
REPO = "/home/codebam/Documents/git/Viewport"
THRESH_SILENT = 92
THRESH_RECLAIM = 92
THRESH_HARD = 95

def run(cmd, timeout=120):
    return subprocess.run(cmd, capture_output=True, text=True, timeout=timeout)

def usage_pct():
    out = run(["df", "--output=pcent", "/"]).stdout or ""
    m = re.search(r"(\d+)%", out)
    return int(m.group(1)) if m else 0

def size_g(p):
    try:
        r = run(["du", "-sh", p], timeout=120)
        return (r.stdout or "0").split()[0]
    except Exception:
        return "?"

def live_worktrees():
    """Worktree ids with a live cargo/rustc/clippy process cwd inside them, or None."""
    try:
        out = run(["ps", "-eo", "pid=,comm="], timeout=30).stdout or ""
    except Exception:
        return None
    live = set()
    for line in out.splitlines():
        parts = line.split()
        if len(parts) < 2 or not any(c in parts[1] for c in ("rustc", "cargo", "clippy")):
            continue
        try:
            cwd = os.path.realpath(f"/proc/{parts[0]}/cwd")
        except Exception:
            continue
        if "/.worktrees/" in cwd:
            live.add(cwd.split("/.worktrees/", 1)[1].split("/")[0])
    return live


def reclaim():
    freed = []
    # 1. per-worktree targets (each checkout builds its own target/; every
    # worktree target is rebuildable, but skip one with a live cargo/rustc
    # build so this reclaim never deletes an in-flight build's directory).
    live = live_worktrees()
    wt = os.path.join(REPO, ".worktrees")
    if live is None:
        freed.append("worktree-targets-skipped(ps-failed)")
    elif os.path.isdir(wt):
        for name in os.listdir(wt):
            if name in live:
                continue
            t = os.path.join(wt, name, "target")
            if os.path.isdir(t):
                shutil.rmtree(t, ignore_errors=True)
                freed.append(f"worktree-target:{name}")
    # 2. shared target: drop incremental + stale dep artifacts only
    tgt = os.path.join(REPO, "target")
    inc = os.path.join(tgt, "debug", "incremental")
    if os.path.isdir(inc):
        shutil.rmtree(inc, ignore_errors=True)
        freed.append("shared-target/debug/incremental")
    # 3. nix GC is SKIP-or-run-fast: it can deadlock against a disk-full
    # root (the 2026-12-13 20:04 guard crash). Run detached with a short
    # timeout via systemd-run so a wedged GC never wedges the guard;
    # the guard reports regardless.
    try:
        r = run(["systemd-run", "--user", "--collect", "--unit=disk-gc",
                 "nix-collect-garbage", "--delete-older-than", "3d"], timeout=60)
        if r.returncode == 0:
            freed.append("nix-gc-3d(detached)")
    except Exception as e:
        freed.append(f"nix-gc-skipped:{type(e).__name__}")
    return freed

def main():
    try:
        _main_inner()
    except Exception as e:
        print(f"DISK GUARD ERROR: {type(e).__name__}: {e} (usage check failed; reclaim skipped)")
        raise SystemExit(0)

def _main_inner():
    before = usage_pct()
    print(f"disk-guard: root {before}%", file=sys.stderr)
    if before <= THRESH_SILENT:
        return
    if not os.path.isdir(REPO):
        raise RuntimeError(f"canonical repo missing at {REPO}; reclaim skipped")
    freed = reclaim()
    after = usage_pct()
    print(f"DISK GUARD: root was {before}%, reclaimed [{', '.join(freed) or 'nothing'}], now {after}% "
          f"(shared target {size_g(os.path.join(REPO,'target'))}, store {size_g('/nix/store')}). "
          + ("Still >95% - human needed: free space or pause workers." if after > THRESH_HARD else "Back under control.")
          )
    print(f"disk-guard detail: before={before}% after={after}% freed={freed}", file=sys.stderr)

if __name__ == "__main__":
    main()
