#!/usr/bin/env python3
"""Fix balancer: turns analysis FINDINGS into Kanban fix tasks.

Single-board, single-host model (since the fleet moved server -> desktop,
2026-12-14): the local `viewport` board holds both the analyses and the
fix tasks they spawn. There is no peer host anymore -- the old ssh
desktop-snapshot path and the two-board (server `viewport` / desktop
`viewport-desktop`) split are gone; `viewport` is the canonical board
slug on every host, and the repo checkout is canonical at
~/Documents/git/Viewport everywhere. The legacy `viewport-desktop`
board on the desktop is drained/archived, not read here: its analyses
were already converted server-side (145 fix tasks), and re-ingesting
them from a fresh local state would duplicate bundled findings.

Each run:
  1. Pulls done/scheduled analysis results from the local board.
  2. For every unseen finding, creates a fix task on the same board
     with a stable idempotency key  fix|<area>|<normalized title>.
  3. Prints a one-line summary.

Idempotent: a fix|<area>|<title> key that already exists (any status)
is never re-created; a processed analysis id is skipped.
"""
import json, os, re, socket, sqlite3, subprocess, sys, tempfile, textwrap
sys.path.insert(0, os.path.expanduser("~/.hermes/scripts"))
try:
    import importlib.util as _ilu
    _spec = _ilu.spec_from_file_location("model_policy", os.path.expanduser("~/.hermes/scripts/model-policy.py"))
    _mp = _ilu.module_from_spec(_spec); _spec.loader.exec_module(_mp)
    EMBER, DEEPSEEK = _mp.EMBER, _mp.DEEPSEEK
    _exhausted = _mp.exhausted_flag
    _trip = _mp.trip_flag
    _scan = _mp.scan_for_exhaustion
except Exception:
    EMBER = ("muse-ember-1.1-free", "opencode-go")
    DEEPSEEK = ("deepseek-v4.1-flash", "opencode-go")
    _exhausted = lambda: False
    _trip = lambda r: True
    _scan = lambda db, **k: (False, "")

STATE = os.path.expanduser("~/.hermes/cache/scratch/balancer/state.json")
LOGS = os.path.expanduser("~/.hermes/cache/scratch/balancer/balancer.log")
# Canonical on every host (desktop + ephemeral server); fail loudly in
# main() if the checkout did not land here instead of probing fallbacks.
REPO = "/home/codebam/Documents/git/Viewport"
BOARD = "viewport"
BOARD_DB = os.path.expanduser("~/.hermes/kanban/boards/viewport/kanban.db")

# The worker branch contract has exactly one home:
# home/hermes-scripts/worker-contract.md, which home/hermes.nix deploys to
# ~/.hermes/scripts/worker-contract.md on every host. Both places that create
# worker cards render it -- this one for fix/bundle cards and
# home/merge-train.sh for merge-conflict cards -- because a worker on the
# on-demand compute host leaves its only copy on a host that is destroyed at
# the end of the session: the desktop's merge train fetches the work from
# origin, so an unpushed branch never lands. One file, so the two card
# families cannot drift, and no stale template can keep saying "do not push".
CONTRACT = os.path.expanduser("~/.hermes/scripts/worker-contract.md")

# A card body cannot name its own task id -- the id does not exist until
# `kanban create` returns -- so fix cards point at the branch the dispatcher
# handed this worker (wt/<task-id>, id in $HERMES_KANBAN_TASK).
FIX_BRANCH = "wt/$HERMES_KANBAN_TASK"

def contract_text(branch):
    with open(CONTRACT) as fh:
        text = fh.read()
    if "@BRANCH@" not in text:
        raise ValueError(f"{CONTRACT} has no @BRANCH@ placeholder")
    return text.replace("@BRANCH@", branch).strip()


def log(msg):
    line = f"{__import__('datetime').datetime.now():%F %T} {msg}"
    print(line, flush=True)
    with open(LOGS, "a") as f: f.write(line + "\n")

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

def run(cmd, **kw):
    return subprocess.run(cmd, capture_output=True, text=True, timeout=180, **kw)

def db_rows(db_path, sql, args=()):
    c = sqlite3.connect(db_path); c.row_factory = sqlite3.Row
    r = [dict(x) for x in c.execute(sql, args)]
    c.close(); return r

def _analysis_text(row, db_path=None):
    text = row.get("result") or ""
    if not text and db_path:
        s = db_rows(db_path, "SELECT summary FROM task_runs WHERE task_id=? AND status='done' ORDER BY ended_at DESC LIMIT 1", (row["id"],))
        text = (s[0]["summary"] if s else "") or ""
    return text

def analyses_from_db(db_path):
    """Done analyses, plus parked ('scheduled') ones - finishes moved
    hosts keep their copy parked, so results must still be read."""
    out = []
    for t in db_rows(db_path, "SELECT id,title,status,result FROM tasks WHERE title LIKE 'Analyze%' AND status!='archived'"):
        if t["status"] not in ("done", "scheduled"): continue
        out.append({"id": t["id"], "title": t["title"], "text": _analysis_text(t, db_path), "status": t["status"]})
    return out

def parse_findings(text):
    m = re.search(r"FINDINGS-BEGIN(.*?)FINDINGS-END", text or "", re.S)
    if not m: return []
    items = []
    for line in m.group(1).splitlines():
        line = line.strip().lstrip("-").strip()
        if not line or "::" not in line: continue
        parts = [p.strip() for p in line.split("::")]
        if len(parts) < 4: continue
        items.append({"title": parts[0], "files": parts[1], "sev": parts[2], "why": parts[3]})
    return items

def norm(title):
    return re.sub(r"[^a-z0-9]+", " ", title.lower()).strip()[:80]

def fix_body(f, area, contract):
    return textwrap.dedent(f"""\
        Fix (from viewport analysis): {f['title']}

        Rationale: {f['why']}
        Severity: {f['sev']}
        Area under analysis: {area}
        Files named by the analysis: {f['files']}

        Work in this branch's own worktree (never the main checkout).
        - Reproduce/verify the issue first on origin/main.
        - Implement the smallest correct fix; keep the change reviewable.
        - Narrow gate only: run the tests for the touched module
          (`node tests/shell.test.js data/shell <module>` for shell,
           `cargo test -p viewport <module>` for Rust).
        - Commit with `--no-verify`.
        - If the finding no longer applies (already fixed / not real),
          say so in your result with evidence instead of changing code.
    """).rstrip() + "\n\n" + contract + "\n"

def create_fix(f, area, key, contract):
    body_file = tempfile.NamedTemporaryFile("w", suffix=".md", delete=False)
    body_file.write(fix_body(f, area, contract)); body_file.close()
    try:
        mdl, prv = (DEEPSEEK if _exhausted() else EMBER)
        r = run(["hermes", "kanban", "--board", BOARD, "create",
                 f"Fix: {f['title']}", "--assignee", "fixer",
                 "--model", mdl, "--provider", prv,
                 "--workspace", f"worktree:{REPO}",
                 "--idempotency-key", key, "--body-file", body_file.name])
        log(f"create {key}: {(r.stdout or r.stderr or '').strip()[:120]}")
        return r.returncode == 0 or "Created" in (r.stdout or "")
    finally:
        try: os.unlink(body_file.name)
        except OSError: pass

def create_bundle(findings, area, keys, contract):
    """One task carrying several same-area findings (fewer worktrees/gates)."""
    lines = [f"Bundle of {len(findings)} fix(es) from analysis area: {area}", ""]
    for i, f in enumerate(findings, 1):
        lines += [f"{i}. {f['title']}",
                  f"   Rationale: {f['why']}",
                  f"   Severity: {f['sev']}  Files: {f['files']}"]
    lines += ["",
              "Work in this branch's own worktree (never the main checkout).",
              "- Implement each numbered fix; keep changes reviewable per item.",
              "- Narrow gate only: tests for the touched modules.",
              "- Commit with `--no-verify`.",
              "",
              contract]
    body_text = "\n".join(lines)
    bf = tempfile.NamedTemporaryFile("w", suffix=".md", delete=False); bf.write(body_text); bf.close()
    title = f"Fix bundle ({len(findings)}): {findings[0]['title'][:60]}"
    key = keys[0]
    try:
        mdl, prv = (DEEPSEEK if _exhausted() else EMBER)
        r = run(["hermes", "kanban", "--board", BOARD, "create", title,
                 "--assignee", "fixer", "--model", mdl, "--provider", prv,
                 "--workspace", f"worktree:{REPO}",
                 "--idempotency-key", key, "--body-file", bf.name])
        log(f"bundle {key} n={len(findings)}: {(r.stdout or r.stderr or '').strip()[:120]}")
        return r.returncode == 0 or "Created" in (r.stdout or "")
    finally:
        try: os.unlink(bf.name)
        except OSError: pass

def local_fix_rows(db):
    return db_rows(db, "SELECT id,title,status,idempotency_key,body,assignee,priority,workspace_kind,branch_name,workspace_path FROM tasks WHERE idempotency_key LIKE 'fix|%' AND status!='archived'")

def main():
    if not _messaging_host():
        return
    if not os.path.isdir(REPO):
        log(f"FATAL canonical repo missing at {REPO}")
        print(f"balancer fatal: canonical repo missing at {REPO}")
        sys.exit(1)
    # Fail closed rather than emit a card whose template cannot tell the worker
    # to publish: the branch would die with the compute host and the merge
    # train would never see the work. A missing contract is a broken deploy,
    # not a reason to create a card that loses the fix.
    try:
        contract = contract_text(FIX_BRANCH)
    except (OSError, ValueError) as e:
        # Print first: a fresh host may not have the log dir yet, and the log
        # line must not be what turns a clean refusal into a traceback.
        print(f"balancer fatal: worker contract unusable: {e}")
        try:
            log(f"FATAL worker contract unusable ({e}); creating no cards")
        except OSError:
            pass
        sys.exit(1)

    os.makedirs(os.path.dirname(STATE), exist_ok=True)
    state = {"processed_analyses": {}, "created_keys": {}}
    if os.path.exists(STATE):
        try: state = json.load(open(STATE))
        except Exception: pass
    analyses = analyses_from_db(BOARD_DB)
    found, why = _scan(BOARD_DB)
    if found and _trip(why):
        log(f"EMBER EXHAUSTED (board): {why} -> new tasks use DeepSeek for 6h")
    fix_rows = local_fix_rows(BOARD_DB)
    seen_keys = {r["idempotency_key"] for r in fix_rows}
    seen_keys.update(state.get("created_keys", {}).keys())

    # --- ingest new findings ---
    created = 0
    for a in analyses:
        if a["id"] in state["processed_analyses"] and a.get("status") != "scheduled": continue
        area = a["title"].removeprefix("Analyze (round 2): ").removeprefix("Analyze: ").strip()
        fresh = []
        for f in parse_findings(a["text"]):
            key = f"fix|{area[:30]}|{norm(f['title'])}"
            if key in seen_keys:
                continue
            seen_keys.add(key)
            fresh.append((key, f))
        # Bundle same-area findings by severity tier (highs alone, mediums
        # bundled, lows bundled): fewer worktrees + gates, same coverage.
        # Singles go through the original per-finding path.
        tiers = {}
        for key, f in fresh:
            tiers.setdefault(f["sev"] if f["sev"] in ("high", "medium", "low") else "medium", []).append((key, f))
        for tier, items in tiers.items():
            if len(items) == 1:
                key, f = items[0]
                if create_fix(f, area, key, contract):
                    created += 1
                    state["created_keys"][key] = {"host": "local", "sev": f["sev"], "area": area}
            else:
                keys = [k for k, _ in items]
                if create_bundle([f for _, f in items], area, keys, contract):
                    created += len(items)
                    for key, f in items:
                        state["created_keys"][key] = {"host": "local", "sev": f["sev"], "area": area}
        state["processed_analyses"][a["id"]] = {"title": a["title"], "host": "local"}

    # dispatch the board so newly created work starts
    run(["hermes", "kanban", "--board", BOARD, "dispatch"])

    json.dump(state, open(STATE, "w"), indent=1, sort_keys=True)
    log(f"analyses_done={len(analyses)} created={created}")
    print(f"balancer: created={created} fixed_keys={len(state['created_keys'])}")

if __name__ == "__main__":
    try:
        main()
    except Exception as e:
        log(f"FATAL {e!r}")
        print(f"balancer fatal: {e}")
        sys.exit(1)
