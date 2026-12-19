#!/usr/bin/env python3
"""Autonomous round cycler (every 30m).

When the merge queue is empty AND no analysis round is in flight:
  1. (re)launch the next analysis round: all 28 areas on the local
     `viewport` board, pinned DeepSeek (or NanoGPT DeepSeek V4 Flash Latest only if the
     exhaustion flag is set).
  2. Leave the balancer running so findings become fix tasks on the
     same board.
Once a round has been launched, stay silent until the queue drains again.

Also auto-unblocks blocked conflict-escalation cards on the local board
(user policy 2026-12-13: keep the drain moving unattended).

Single-host model since the fleet moved server -> desktop (2026-12-14):
no peer ssh, no split boards; `viewport` is canonical everywhere and
the repo checkout is ~/Documents/git/Viewport on every host.

State: ~/.hermes/cache/scratch/nightly/cycle.state.json
Round areas mirror analyze2 (28 areas), titles stamped with the round
number and the main tip they were launched against.
"""
import json, os, re, socket, sqlite3, subprocess, sys, time

sys.path.insert(0, os.path.expanduser("~/.hermes/scripts"))
try:
    import importlib.util as _ilu
    _spec = _ilu.spec_from_file_location("model_policy", os.path.expanduser("~/.hermes/scripts/model-policy.py"))
    _mp = _ilu.module_from_spec(_spec); _spec.loader.exec_module(_mp)
    EMBER, DEEPSEEK = _mp.EMBER, _mp.DEEPSEEK
    _exhausted = _mp.exhausted_flag
except Exception:
    EMBER = ("deepseek/deepseek-v4-flash-latest", "nano-gpt"); DEEPSEEK = ("deepseek-flash", "deepseek")
    _exhausted = lambda: False

STATE = os.path.expanduser("~/.hermes/cache/scratch/nightly/cycle.state.json")
LOG = os.path.expanduser("~/.hermes/cache/scratch/nightly/watch.log")
REPO = "/home/codebam/Documents/git/Viewport"
BOARD_DB = os.path.expanduser("~/.hermes/kanban/boards/viewport/kanban.db")
LOCK = os.path.expanduser("~/.hermes/cache/scratch/nightly/cycle.lock")

DESK_AREAS = [
 ("session-persistence", "crates/viewport/src/session.rs and related state save/load paths"),
 ("tray-dbusmenu", "crates/viewport/src/tray.rs (dbusmenu keyboard nav, pixmap bounds, icon cache)"),
 ("bluetooth", "crates/viewport/src/bluetooth.rs (device management, per-device action routing)"),
 ("network", "crates/viewport/src/network.rs (SSID handling, escaping, dedupe)"),
 ("screenshot-portal", "crates/viewport/src/screenshot.rs (portal destination confinement, output removal paths)"),
 ("screencopy-capture", "crates/viewport/src/screencopy.rs, state/capture.rs (frame damage regions, failure paths)"),
 ("keyboard-pointer-text", "crates/viewport/src/keyboard_focus.rs, pointer.rs, input/constraints.rs (focus handoff, IM popup placement)"),
 ("input-capture", "input-capture handling: modifier lifetime at capture end, warp confinement"),
 ("foreign-toplevel", "crates/viewport/src/foreign_toplevel.rs (handle lifecycle, manager teardown)"),
 ("output-topology", "crates/viewport/src/output_management.rs, apply/output.rs, state.rs (output add/remove, sorting, clamping)"),
 ("state-outputs-ghost", "crates/viewport/src/state/outputs.rs, state/ghost.rs, views.rs (ghost/fade lifecycle, view state)"),
 ("icc-gamma", "crates/viewport/src/icc.rs, icc/vcgt.rs, icc/binary.rs, gamma handling"),
 ("hdr", "HDR metadata read-back validation and auto-HDR decision paths"),
 ("magnifier-cursor", "magnifier edge clamping, animated cursor frames, rounded-corner rendering"),
 ("bar-ui", "the bar in data/shell (battery, DND, tab strip, power picker, notifications toast)"),
 ("notifications", "notification grouping per app, counted toasts, capabilities reporting"),
 ("clipboard-selection", "clipboard ownership across Xwayland, selection handling"),
 ("anr-watchdog", "crates/viewport/src/anr.rs, status.rs, watchdog timers"),
]
SERV_AREAS = [
 ("shell-js", "data/shell/settings.js, network.js (setting validation/refusal, escaping)"),
 ("shell-pacing", "crates/viewport/src/state/render_frame.rs and shell pacing (frame timing, coalescing)"),
 ("ipc-protocol", "crates/viewport-ipc (event/request parsing, hostile input handling, framing, msg --json)"),
 ("shell-bridge-cdp", "crates/viewport-shell-bridge/src/queue.rs, cdp.rs, lib.rs"),
 ("shell-gtk", "crates/viewport-shell-gtk/src/main.rs (startup, lifecycle)"),
 ("tiling-matrix", "tiling/matrix/dynamic-arrangement tree logic and tests"),
 ("lock-inhibit", "lock drawing/fail-closed behavior, inhibit portal, lock-state AT announcement"),
 ("tests-ci", "tests/, scripts/integration.sh, .github/workflows/ci.yml, scripts/vendor-shell-deps.sh, scripts/check-versions.sh"),
 ("docs-ipc", "docs/ipc.md and other docs (staleness vs implementation)"),
 ("build-packaging", "Cargo workspace structure, dev builds, Nix packaging of viewport and shells"),
]
TPL = """Read-only analysis of one part of the viewport compositor. Do NOT change code.

Area: {name}
Scope: {scope}

Hunt for NEW issues or anything a previous round missed — do not re-report
issues already fixed on current main. Cite file paths and line numbers.

End your result with exactly this block (one fix per line):

FINDINGS-BEGIN
- <imperative fix title> :: <comma-separated files> :: <severity: high|medium|low> :: <one-line rationale>
FINDINGS-END

Write as many findings as are real (aim for 3-8); do not invent issues.
Repo: ~/Documents/git/Viewport (canonical on every host). Worktree from origin/main.
"""

def log(m):
    line = f"{time.strftime('%F %T')} cycle {m}"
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

# sh() passes cwd through to git: callers pass REPO, and the cron
# executor's cwd is not the repo (dropping it made every git call run
# in the wrong repository and fail closed on an unparsable tip).
def run(cmd, timeout=300, cwd=None):
    return subprocess.run(cmd, capture_output=True, text=True, timeout=timeout, cwd=cwd)

def sh(cmd, cwd=None):
    r = run(["bash", "-lc", cmd], timeout=180, cwd=cwd)
    return (r.stdout or "").strip()

def queue_ahead():
    try:
        out = sh("git for-each-ref --format='%(refname:short)' refs/heads/wt/", cwd=REPO)
    except Exception as e:
        log(f"queue list failed ({e}); fail closed"); return 1
    if not out and out != "":
        log("queue list empty-output; fail closed"); return 1
    n = 0
    for b in out.splitlines():
        b = b.strip()
        if not b: continue
        c = sh(f"git rev-list --count main..{b} 2>/dev/null || echo MISSING", cwd=REPO)
        if c == "MISSING": continue
        if not c or not c.isdigit():
            log(f"unparsable count {c!r} for {b}; fail closed"); return 1
        if int(c) > 0: n += 1
    return n

def open_analyses(db):
    try:
        c = sqlite3.connect(db)
        n = c.execute("SELECT COUNT(*) FROM tasks WHERE title LIKE 'Analyze%%' AND status IN ('ready','running','todo')").fetchone()[0]
        c.close(); return n
    except Exception:
        return 1

def auto_unblock():
    try:
        c = sqlite3.connect(BOARD_DB); c.row_factory = sqlite3.Row
        ids = [r["id"] for r in c.execute(
            "SELECT id FROM tasks WHERE status='blocked' AND title LIKE 'Resolve merge conflict/failure%%'")]
        c.close()
    except Exception:
        return 0
    n = 0
    for tid in ids:
        r = run(["hermes", "kanban", "--board", "viewport", "unblock", tid,
             "--reason", "autonomy: keep conflict drain moving"], timeout=120)
        if r.returncode == 0: n += 1
    if n: log(f"auto-unblocked {n} conflict card(s)")
    return n

def launch_round(round_no, tip):
    mdl, prv = (EMBER if _exhausted() else DEEPSEEK)
    created = 0
    # All 28 analyses go on the local `viewport` board (single-host fleet).
    import tempfile
    for name, scope in (DESK_AREAS + SERV_AREAS):
        body = TPL.format(name=name, scope=scope)
        bf = tempfile.NamedTemporaryFile("w", suffix=".md", delete=False); bf.write(body); bf.close()
        try:
            r = run(["hermes", "kanban", "--board", "viewport", "create",
                     f"Analyze (round {round_no}): {name}", "--assignee", "steward",
                     "--model", mdl, "--provider", prv,
                     "--workspace", f"worktree:{REPO}",
                     "--body-file", bf.name], timeout=180)
            if "Created" in (r.stdout or ""): created += 1
        finally:
            try: os.unlink(bf.name)
            except OSError: pass
    run(["hermes", "kanban", "--board", "viewport", "dispatch"], timeout=180)
    log(f"launched round {round_no} at tip {tip[:8]}: created={created} model={mdl} (all on local viewport board)")
    return created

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
    if not os.path.isdir(REPO):
        print(f"nightly-cycle: canonical repo missing at {REPO}")
        sys.exit(1)
    fd = _acquire_lock(LOCK)
    if fd is None:
        log("another cycle run holds the lock; skipping"); return
    try:
        auto_unblock()
        ahead = queue_ahead()
        tip = sh("git rev-parse main", cwd=REPO)
        if not tip or len(tip) < 7:
            log(f"empty tip {tip!r}; fail closed"); return
        state = {}
        if os.path.exists(STATE):
            try: state = json.load(open(STATE))
            except Exception: state = {}
        # in-flight analyses + open fixes on the local board gate launching
        board_open = open_analyses(BOARD_DB)
        if ahead > 0:
            log(f"queue ahead={ahead}; waiting"); return
        if board_open > 0:
            log(f"analyses in flight ({board_open}); waiting"); return
        try:
            _c = sqlite3.connect(BOARD_DB)
            open_fixes = _c.execute("SELECT COUNT(*) FROM tasks WHERE idempotency_key LIKE 'fix|%%' AND status IN ('ready','running','todo')").fetchone()[0]
            _c.close()
        except Exception:
            open_fixes = 1
        if open_fixes > 0:
            log(f"fixes still open ({open_fixes}); waiting"); return
        if state.get("tip") == tip and state.get("launched"):
            log(f"round already launched at tip {tip[:8]}; waiting for drain+fixes"); return
        round_no = int(state.get("round", 2)) + 1
        created = launch_round(round_no, tip)
        state = {"round": round_no, "tip": tip, "launched": True, "created": created,
                 "at": time.strftime("%F %T")}
        json.dump(state, open(STATE, "w"), indent=1)
        print(f"NEW ROUND {round_no} launched at {tip[:8]}: {created} analysis tasks (DeepSeek default). Fixes will queue via balancer.")
    finally:
        try: os.close(fd)
        except OSError: pass
        try: os.unlink(LOCK)
        except OSError: pass

if __name__ == "__main__":
    main()
