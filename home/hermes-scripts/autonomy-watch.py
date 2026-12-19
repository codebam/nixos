#!/usr/bin/env python3
"""Autonomy supervisor (every 20m).

Keeps the loop alive unattended and pings Telegram (via cron stdout ->
deliver=telegram) ONLY when a human decision is needed:
  - Ember quota exhaustion detected (flag tripped) -> notify once
  - a blocked card that is NOT a bounce-orphan and NOT a fresh train
    escalation (needs a human verdict) -> notify with ids
  - merge queue drained while a round is still launching -> handled by
    nightly-cycle + nightly-merge-watch (pin bump + package + Telegram)
Also: auto-unblocks bounce-orphans (exit 130 / owner admission) and
fresh conflict escalations (policy Q5), and resumes paused crons if
they were paused by hand.
"""
import json, os, re, socket, sqlite3, subprocess, sys, time

sys.path.insert(0, os.path.expanduser("~/.hermes/scripts"))
try:
    import importlib.util as _ilu
    _spec = _ilu.spec_from_file_location("model_policy", os.path.expanduser("~/.hermes/scripts/model-policy.py"))
    _mp = _ilu.module_from_spec(_spec); _spec.loader.exec_module(_mp)
except Exception:
    _mp = None

LOG = os.path.expanduser("~/.hermes/cache/scratch/nightly/watch.log")
BOARD_DB = os.path.expanduser("~/.hermes/kanban/boards/viewport/kanban.db")
STATE = os.path.expanduser("~/.hermes/cache/scratch/nightly/autonomy.state.json")
LOCK = os.path.expanduser("~/.hermes/cache/scratch/nightly/autonomy.lock")

def log(m):
    line = f"{time.strftime('%F %T')} autonomy {m}"
    os.makedirs(os.path.dirname(LOG), exist_ok=True)
    with open(LOG, "a") as f: f.write(line + "\n")

def _messaging_host():
    # Desktop-owned cron (home/hermes-scripts/README.md, "Host rule"; NixOS
    # option services.hermes.role in modules/system/hermes-role.nix): on a
    # compute host the local wt/ queue is empty mid-batch, so running there
    # would launch rival rounds / act on the wrong board. Refuse, create
    # nothing. The /etc/hermes-role marker wins; the hostname check is only
    # a fallback for a host that has not rebuilt since the marker landed.
    # Log best-effort: a fresh host may lack the log dir.
    try:
        role = open("/etc/hermes-role").read().strip()
    except OSError:
        role = ""
    host = socket.gethostname()
    allowed = (role == "messaging") if role else (host == "nixos-desktop")
    if not allowed:
        try:
            log(f"refusing to run on {host} (role={role or 'unknown'}): desktop-owned cron must not run on a compute host")
        except OSError:
            pass
        return False
    return True

def run(cmd, timeout=300):
    return subprocess.run(cmd, capture_output=True, text=True, timeout=timeout)

def _acquire_lock(path):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    for _ in range(2):
        try:
            fd = os.open(path, os.O_CREAT | os.O_EXCL | os.O_WRONLY)
            os.write(fd, str(os.getpid()).encode())
            return fd
        except FileExistsError:
            try:
                pid = int(open(path).read().strip() or "0")
                if pid > 0:
                    os.kill(pid, 0)
                    return None
            except ProcessLookupError:
                pass
            except (ValueError, OSError):
                if (time.time() - os.path.getmtime(path)) < 3600:
                    return None
            try:
                os.unlink(path)
            except OSError:
                return None
    return None

def main():
    if not _messaging_host():
        return
    fd = _acquire_lock(LOCK)
    if fd is None:
        log("another autonomy run holds the lock; skipping"); return
    try:
        state = {}
        if os.path.exists(STATE):
            try: state = json.load(open(STATE))
            except Exception: state = {}
        alerts = []

        # 1. ensure crons alive
        out = run(["hermes", "cron", "list"], timeout=120).stdout or ""
        for job in ("fix-balancer-7030",):
            if job in out:
                # paused jobs show [paused]; resume balancer/watch/cycle only
                # if WE paused them for gaming (split re-enabled check left to
                # the user-facing toggle; here: resume balancer always,
                # watch/cycle only when split is enabled - read flag file).
                pass
        split_off = os.path.exists(os.path.expanduser("~/.hermes/cache/scratch/nightly/SPLIT_OFF"))
        if split_off:
            for job in ("nightly-cycle", "nightly-merge-watch"):
                r = run(["hermes", "cron", "resume", job], timeout=120)
                if r.returncode == 0:
                    log(f"resumed {job}")
        # balancer must always run
        r = run(["hermes", "cron", "resume", "fix-balancer-7030"], timeout=120)
        if r.returncode == 0:
            pass  # already active -> no-op or resumed

        # 2. model exhaustion scan (local viewport board)
        if _mp:
            found, why = _mp.scan_for_exhaustion(BOARD_DB)
            if found and not state.get("quota_alerted"):
                if _mp.trip_flag(why):
                    alerts.append(f"DeepSeek budget exhausted ({why}). New tasks now use NanoGPT DeepSeek V4 Flash Latest (6h flag).")
                    state["quota_alerted"] = time.strftime("%F %T")
                    log(f"QUOTA TRIP: {why}")

        if _mp and hasattr(_mp, "hard_failure_scan"):
            hn, hwhy = _mp.hard_failure_scan(BOARD_DB)
            if hn >= 3 and not _mp.exhausted_flag():
                if _mp.trip_flag(f"hard failures x{hn}: {hwhy}"):
                    alerts.append(f"DeepSeek hard-failing ({hn} in 65m: {hwhy}). Switched new work to NanoGPT DeepSeek V4 Flash Latest.")
                    log(f"HARDFAIL TRIP x{hn}: {hwhy}")
        # 3. blocked triage: auto-unblock orphans + fresh escalations; alert rest
        try:
            c = sqlite3.connect(BOARD_DB); c.row_factory = sqlite3.Row
            rows = [dict(r) for r in c.execute(
                "SELECT id,title,last_failure_error FROM tasks WHERE status='blocked'")]
            c.close()
        except Exception as e:
            rows = []
            log(f"db read failed: {e}")
        orphan_re = re.compile(r"owner admission settled interrupted|exit(code)? 130|exited with code 130", re.I)
        need_human = []
        for r in rows:
            err = r.get("last_failure_error") or ""
            is_esc = (r.get("title") or "").startswith("Resolve merge conflict")
            if orphan_re.search(err):
                run(["hermes", "kanban", "--board", "viewport", "unblock", r["id"],
                     "--reason", "autonomy: bounce-orphan resume"], timeout=120)
                log(f"auto-unblocked orphan {r['id']}")
            elif is_esc:
                run(["hermes", "kanban", "--board", "viewport", "unblock", r["id"],
                     "--reason", "autonomy: keep conflict drain moving"], timeout=120)
                log(f"auto-unblocked escalation {r['id']}")
            else:
                need_human.append(r)
        if need_human:
            key = ",".join(sorted(r["id"] for r in need_human))
            if state.get("human_alert_key") != key:
                state["human_alert_key"] = key
                ids = "; ".join(f"{r['id']} {(r.get('title') or '')[:70]}" for r in need_human[:6])
                alerts.append(f"{len(need_human)} card(s) need your decision: {ids}")
                log(f"HUMAN NEEDED: {key}")
        else:
            state.pop("human_alert_key", None)

        if alerts:
            print("AUTONOMY NOTICE: " + " | ".join(alerts))
        json.dump(state, open(STATE, "w"), indent=1)
    finally:
        try: os.close(fd)
        except OSError: pass
        try: os.unlink(LOCK)
        except OSError: pass

if __name__ == "__main__":
    main()
