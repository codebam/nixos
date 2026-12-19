#!/usr/bin/env python3
"""Nightly merge watch (every 30m while user is away).

- Logs merge-queue health (branches ahead, train log tail).
- When the queue is empty AND main is pushed: bumps the viewport flake
  pin to main, commits+pushes flake.lock, and builds ONLY the desktop
  viewport package (programs.viewport.package) so it is cached for the
  next desktop switch. Never builds a toplevel.
Idempotent: once pin == main tip and package built, later runs no-op.
"""
import json, os, re, socket, subprocess, sys, time

# Canonical repo path on every host (desktop + ephemeral server).
REPO = "/home/codebam/Documents/git/Viewport"
NIXOS = "/etc/nixos"
LOG = os.path.expanduser("~/.hermes/cache/scratch/nightly/watch.log")
LOCK = os.path.expanduser("~/.hermes/cache/scratch/nightly/watch.lock")

def log(m):
    # File only: cron delivers stdout to Telegram, and we only want the
    # final drained+built message there - not a line every 30 minutes.
    line = f"{time.strftime('%F %T')} {m}"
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

def run(cmd, cwd=None, timeout=600):
    return subprocess.run(cmd, capture_output=True, text=True, cwd=cwd, timeout=timeout)

def sh(cmd, cwd=None):
    r = run(["bash", "-lc", cmd], cwd=cwd)
    return (r.stdout or "").strip()

def ahead_count():
    out = sh("git for-each-ref --format='%(refname:short)' refs/heads/wt/", cwd=REPO)
    n = 0
    for b in out.splitlines():
        b = b.strip()
        if not b: continue
        c = sh(f"git rev-list --count main..{b} 2>/dev/null || echo MISSING", cwd=REPO)
        if c.isdigit() and int(c) > 0: n += 1
    return n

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
        print(f"nightly-merge-watch: canonical repo missing at {REPO}")
        sys.exit(1)
    # single-writer lock with stale-PID recovery
    fd = _acquire_lock(LOCK)
    if fd is None:
        log("another watch run holds the lock; skipping"); return
    try:
        # refresh refs (no prune!)
        sh("git fetch origin main --no-tags --quiet 2>/dev/null; git fetch origin '+refs/heads/wt/*:refs/wtremote/*' --no-tags --quiet 2>/dev/null", cwd=REPO)
        ahead = ahead_count()
        unpushed = sh("git rev-list --count origin/main..main 2>/dev/null || echo ?", cwd=REPO)
        train = sh("tail -n 3 ~/.hermes/logs/merge-train.log 2>/dev/null | grep -E 'START|END|FATAL' | tail -n 1")
        log(f"queue: ahead={ahead} unpushed_main={unpushed} last_train=[{train}]")
        if ahead > 0 or unpushed != "0":
            log("queue not drained yet; nothing to do")
            return
        # queue empty and main pushed -> bump pin + build package
        pin = json.load(open(os.path.join(NIXOS, "flake.lock")))["nodes"]["viewport"]["locked"]["rev"]
        tip = sh("git rev-parse main", cwd=REPO)
        log(f"queue empty. pin={pin[:8]} main={tip[:8]}")
        if pin == tip:
            # First run after a killed/concurrent predecessor may find the
            # pin already bumped but the Telegram report never sent (the
            # predecessor died between push and report, or a lock-skip ate
            # the completion tick). Emit the report once, then no-op:
            # gate on the built store path existing.
            vp = sh("tail -n 1 /home/codebam/.hermes/cache/scratch/nightly/vp-out.txt 2>/dev/null")
            marker = f"/home/codebam/.hermes/cache/scratch/nightly/reported-{tip[:12]}"
            if os.path.exists(marker):
                log("drained report already sent for this tip; no-op.")
                return
            if vp.startswith("/nix/store/") and os.path.isdir(vp):
                open(marker, "w").write(vp)
                log(f"pin already at main tip; reporting built package {vp}")
                print(f"QUEUE DRAINED. viewport pin bumped to {tip[:8]}; package built at {vp} (desktop will substitute on next switch).")
            else:
                log("pin already at main tip; no built package path found yet. no-op.")
            return
        # bump pin
        rf = run(["git", "fetch"], cwd=NIXOS)
        if rf.returncode != 0:
            log(f"git fetch failed rc={rf.returncode}: {(rf.stderr or '')[:200]}"); return
        r = run(["git", "status", "--porcelain"], cwd=NIXOS)
        if (r.stdout or "").strip():
            log(f"nixos tree dirty ({(r.stdout or '')[:200]}); refusing to auto-bump"); return
        r = run(["nix", "flake", "update", "viewport"], cwd=NIXOS, timeout=900)
        if r.returncode != 0:
            log(f"flake update failed rc={r.returncode}: {(r.stderr or '')[:300]}"); return
        newpin = json.load(open(os.path.join(NIXOS, "flake.lock")))["nodes"]["viewport"]["locked"]["rev"]
        if newpin == pin:
            log("flake update did not move the pin (tip not visible yet?); no-op"); return
        ra = run(["git", "add", "flake.lock"], cwd=NIXOS)
        rc = run(["git", "commit", "--no-verify", "-m", f"flake: bump viewport to {tip[:8]}\n\nNightly merge watch: queue drained, pin follows main."], cwd=NIXOS)
        if ra.returncode != 0 or rc.returncode != 0:
            log(f"commit failed add={ra.returncode} commit={rc.returncode}: {(rc.stderr or '')[:200]}"); return
        rp = run(["git", "push"], cwd=NIXOS)
        log(f"pin bumped {pin[:8]} -> {newpin[:8]}, push rc={rp.returncode}")
        if rp.returncode != 0:
            log(f"git push failed: {(rp.stderr or '')[:200]}"); return
        vp_out = os.path.expanduser("~/.hermes/cache/scratch/nightly/vp-out.txt")
        try: os.unlink(vp_out)
        except OSError: pass
        # build ONLY the desktop viewport package (cached via nix-serve), via transient unit
        cmd = (f"nix build '.#nixosConfigurations.nixos-desktop.config.programs.viewport.package' "
               f"--no-link --print-out-paths > {vp_out} 2>&1; "
               f"echo vp_exit=$? >> {vp_out}")
        r = run(["systemd-run", "--user", "--unit=nightly-vp-build", "--collect",
                 f"--property=WorkingDirectory={NIXOS}", "--",
                 "bash", "-c", cmd], timeout=120)
        if r.returncode != 0:
            log(f"viewport build launch failed rc={r.returncode}: {(r.stderr or '')[:200]}"); return
        log(f"viewport build launched: {(r.stdout or r.stderr or '')[:200]}")
        # wait for it (bounded), then report path
        for _ in range(60):
            a = run(["systemctl", "--user", "is-active", "nightly-vp-build.service"])
            if (a.stdout or "").strip() != "active": break
            time.sleep(20)
        out = ""
        try: out = open(vp_out).read()
        except OSError: pass
        lines = [ln for ln in out.strip().splitlines() if ln]
        exit_ok = any(ln == "vp_exit=0" for ln in lines)
        path = next((ln for ln in reversed(lines) if ln.startswith("/nix/store/")), "?")
        if not exit_ok:
            log(f"viewport package build failed: {out[-300:]}")
            print(f"QUEUE DRAINED. viewport pin bumped to {newpin[:8]}, but package build failed (see {vp_out}).")
            return
        log(f"viewport package built: {path}")
        print(f"QUEUE DRAINED. viewport pin bumped to {newpin[:8]}; package built at {path} (desktop will substitute on next switch).")
        # Restart the analysis cycle for the next round (autonomy loop).
        run(["hermes", "cron", "resume", "nightly-cycle"], timeout=120)
    finally:
        try: os.close(fd)
        except OSError: pass
        try: os.unlink(LOCK)
        except OSError: pass

if __name__ == "__main__":
    main()
