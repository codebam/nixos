#!/usr/bin/env python3
"""Unattended gated merge train for finished `artery` and `vein` Kanban branches.

Runs on `nixos-server` against `/srv/git/vein` then `/srv/git/artery`:
  1. Reads `artery-vein/kanban.db` (read-only) to admit strictly `status='done'`
     branches (skipping archived/superseded and still-active tasks) in DAG
     topological + chronological order.
  2. Phase 1 (clean sweep): accumulates clean `--no-ff` merges into batches,
     gates the union of touched paths once per batch (`blood check --all-errors
     && blood test`, plus `npm test` for JS/shell changes on `artery`), bisects
     singly on batch failure, pushes `origin main` after every passing batch,
     writes `refs/merged/<tid>` tombstones, and removes landed worktrees.
  3. Phase 2 (conflict/failure escalation): escalates conflicting or gate-failing
     branches onto the `artery-vein` board (`security` for security tasks,
     `fixer` otherwise) with per-file disjointness locking and bounded open
     concurrency so parallel resolvers never fight over the same hot file.
"""

from __future__ import annotations

import fcntl
import heapq
import os
import re
import sqlite3
import subprocess
import sys
import time
from collections import defaultdict
from dataclasses import dataclass
from datetime import datetime
from pathlib import Path

BOARD = os.environ.get("MERGE_TRAIN_BOARD", "artery-vein")
REPOS = [
    ("vein", Path(os.environ.get("MERGE_TRAIN_VEIN_REPO", "/srv/git/vein"))),
    ("artery", Path(os.environ.get("MERGE_TRAIN_ARTERY_REPO", "/srv/git/artery"))),
]
BATCH_SIZE = int(os.environ.get("MERGE_TRAIN_BATCH_SIZE", "8"))
MAX_MERGES_PER_REPO = int(os.environ.get("MERGE_TRAIN_MAX_MERGES", "40"))
MAX_PHASE1_SECONDS = int(os.environ.get("MERGE_TRAIN_PHASE1_SECONDS", "240"))
MAX_OPEN_ESCALATIONS = int(os.environ.get("MERGE_TRAIN_MAX_OPEN_ESC", "12"))
MAX_OPEN_PER_PROFILE = int(os.environ.get("MERGE_TRAIN_MAX_OPEN_PER_PROFILE", "6"))
GATE_TIMEOUT = int(os.environ.get("MERGE_TRAIN_GATE_TIMEOUT", "600"))

HOME = Path.home()
KANBAN_DB = HOME / ".hermes" / "kanban" / "boards" / BOARD / "kanban.db"
LOG_DIR = HOME / ".hermes" / "logs"
LOG_FILE = LOG_DIR / "merge-train-artery-vein.log"
LOCK_FILE = Path(os.environ.get("XDG_RUNTIME_DIR", f"/run/user/{os.getuid()}")) / "hermes-artery-vein-merge-train.lock"

ESC_TITLE_RE = re.compile(
    r"^Resolve merge conflict/failure: (t_[0-9A-Za-z]+) \((vein|artery) wt/[^)]+\)"
)

BLOOD_OR_C_PREFIXES = ("pkg/", "apps/", "tools/", "protocols/", "nix/")
BLOOD_OR_C_EXACT = {"workspace.blood", "package.blood", "package.lock", "flake.nix", "flake.lock"}
BLOOD_OR_C_EXTS = (".blood", ".c", ".h")
JS_PREFIXES = ("data/shell/", "tests/", "examples/")
JS_EXACT = {"package.json", "package-lock.json"}


@dataclass
class TaskInfo:
    tid: str
    status: str
    assignee: str
    completed_at: int
    title: str


@dataclass
class DeferredIssue:
    tid: str
    ref: str
    head: str
    reason: str
    detail: str


def log(msg: str) -> None:
    ts = datetime.now().astimezone().strftime("%Y-%m-%dT%H:%M:%S%z")
    line = f"{ts} {msg}"
    print(line, flush=True)
    LOG_DIR.mkdir(parents=True, exist_ok=True)
    with LOG_FILE.open("a", encoding="utf-8") as fh:
        fh.write(line + "\n")


def git(
    repo: Path,
    args: list[str],
    *,
    check: bool = True,
    capture: bool = True,
    timeout: int = 120,
) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        ["git", "-C", str(repo), *args],
        check=check,
        capture_output=capture,
        text=True,
        timeout=timeout,
    )


def rev_parse(repo: Path, ref: str) -> str | None:
    r = git(repo, ["rev-parse", "--verify", "--quiet", ref], check=False)
    return r.stdout.strip() if r.returncode == 0 and r.stdout.strip() else None


def is_ancestor(repo: Path, anc: str, desc: str) -> bool:
    r = git(repo, ["merge-base", "--is-ancestor", anc, desc], check=False)
    return r.returncode == 0


def load_board_state() -> tuple[
    dict[str, TaskInfo],
    dict[str, int],
    dict[tuple[str, str], str],
    dict[str, int],
    int,
    dict[str, set[str]],
]:
    """Read tasks, topological rank, and open escalation states from kanban.db."""
    if not KANBAN_DB.exists():
        raise FileNotFoundError(f"Kanban DB not found: {KANBAN_DB}")
    con = sqlite3.connect(f"file:{KANBAN_DB}?mode=ro", uri=True, timeout=30.0)
    con.row_factory = sqlite3.Row
    try:
        tasks: dict[str, TaskInfo] = {}
        esc_states: dict[tuple[str, str], str] = {}
        open_by_profile: dict[str, int] = defaultdict(int)
        open_esc_tids: dict[str, set[str]] = defaultdict(set)
        open_total = 0

        for row in con.execute(
            "SELECT id, status, assignee, completed_at, title FROM tasks"
        ).fetchall():
            info = TaskInfo(
                tid=row["id"],
                status=row["status"] or "",
                assignee=row["assignee"] or "fixer",
                completed_at=int(row["completed_at"] or 0),
                title=row["title"] or "",
            )
            tasks[info.tid] = info
            m = ESC_TITLE_RE.match(info.title)
            if m:
                orig_tid, repo_name = m.group(1), m.group(2)
                key = (repo_name, orig_tid)
                prev = esc_states.get(key)
                if info.status not in ("done", "archived"):
                    esc_states[key] = "open"
                    open_total += 1
                    open_by_profile[info.assignee] += 1
                    open_esc_tids[repo_name].add(orig_tid)
                elif prev != "open":
                    esc_states[key] = "archived" if info.status == "archived" else "done"

        # Topological order over done tasks (parents before children; completed_at tie-break).
        done_ids = {tid for tid, t in tasks.items() if t.status == "done"}
        children: dict[str, list[str]] = defaultdict(list)
        indeg: dict[str, int] = {tid: 0 for tid in done_ids}
        for row in con.execute("SELECT parent_id, child_id FROM task_links").fetchall():
            p, c = row["parent_id"], row["child_id"]
            if p in done_ids and c in done_ids:
                children[p].append(c)
                indeg[c] += 1

        heap: list[tuple[int, str]] = [
            (tasks[tid].completed_at, tid) for tid, deg in indeg.items() if deg == 0
        ]
        heapq.heapify(heap)
        topo_rank: dict[str, int] = {}
        idx = 0
        while heap:
            _, tid = heapq.heappop(heap)
            topo_rank[tid] = idx
            idx += 1
            for ch in children[tid]:
                indeg[ch] -= 1
                if indeg[ch] == 0:
                    heapq.heappush(heap, (tasks[ch].completed_at, ch))
        for tid in sorted(done_ids - topo_rank.keys()):
            topo_rank[tid] = idx
            idx += 1
    finally:
        con.close()

    return tasks, topo_rank, esc_states, open_by_profile, open_total, open_esc_tids


def load_devshell_env(repo: Path) -> dict[str, str]:
    out = subprocess.check_output(
        ["nix", "develop", "--command", "env", "-0"],
        cwd=str(repo),
        timeout=180,
    )
    env: dict[str, str] = {}
    for item in out.split(b"\0"):
        if b"=" in item:
            k, v = item.split(b"=", 1)
            env[k.decode("utf-8", "surrogateescape")] = v.decode("utf-8", "surrogateescape")
    # Disable blood test verdict caching so cross-branch merges cannot inherit
    # stale PASS verdicts when another branch changed runtime/test semantics.
    env["BLOOD_NO_VERDICT_CACHE"] = "1"
    return env


def candidate_ref(repo: Path, tid: str) -> str | None:
    local_sha = rev_parse(repo, f"refs/heads/wt/{tid}")
    remote_sha = rev_parse(repo, f"refs/wtremote/{tid}")
    if remote_sha:
        landed = rev_parse(repo, f"refs/merged/{tid}")
        if landed and is_ancestor(repo, landed, "main") and not is_ancestor(repo, "main", remote_sha):
            remote_sha = None
    if local_sha and (
        not remote_sha or local_sha == remote_sha or not is_ancestor(repo, local_sha, remote_sha)
    ):
        return f"wt/{tid}"
    if remote_sha:
        return f"wtremote/{tid}"
    if local_sha:
        return f"wt/{tid}"
    return None


def escalation_pending(
    repo: Path, repo_name: str, tid: str, ref: str, esc_states: dict[tuple[str, str], str]
) -> str | None:
    esc_sha = rev_parse(repo, f"refs/escalated/{tid}")
    head_sha = rev_parse(repo, f"{ref}^{{commit}}")
    if not esc_sha or not head_sha or esc_sha != head_sha:
        return None
    state = esc_states.get((repo_name, tid), "missing")
    if state == "open":
        return esc_sha[:8]
    if state == "done":
        main_sha = rev_parse(repo, "origin/main") or rev_parse(repo, "main")
        esc_main = rev_parse(repo, f"refs/escalated-main/{tid}")
        if main_sha and esc_main != main_sha:
            # main advanced since the prior escalation finished; allow fresh merge/escalation.
            return None
        nudge = rev_parse(repo, f"refs/escalated-nudge/{tid}")
        if nudge == head_sha:
            return esc_sha[:8]
        git(repo, ["update-ref", f"refs/escalated-nudge/{tid}", head_sha], check=False)
        return None
    return None


def touched_files(repo: Path, base: str, target: str = "HEAD", three_dot: bool = False) -> list[str]:
    sep = "..." if three_dot else ".."
    r = git(repo, ["diff", "--name-only", f"{base}{sep}{target}"], check=False)
    if r.returncode != 0:
        return []
    return [line.strip() for line in r.stdout.splitlines() if line.strip()]


def needs_blood_gate(files: list[str]) -> bool:
    for f in files:
        if f in BLOOD_OR_C_EXACT or f.startswith(BLOOD_OR_C_PREFIXES) or f.endswith(BLOOD_OR_C_EXTS):
            return True
    return False


def needs_js_gate(repo_name: str, files: list[str]) -> bool:
    if repo_name != "artery":
        return False
    for f in files:
        if f in JS_EXACT or f.startswith(JS_PREFIXES):
            return True
    return False


def _run_gate_commands(
    repo: Path,
    repo_name: str,
    *,
    run_blood: bool,
    run_js: bool,
    reload_devshell: bool,
    dev_env_box: list[dict[str, str] | None],
    label: str = "gate",
) -> tuple[int, str]:
    """Run requested Blood/JS gates; return (0=pass, 1=fail, 2=no-gate) and failure tail."""
    if not run_blood and not run_js:
        return 2, ""

    if run_blood:
        if dev_env_box[0] is None or reload_devshell:
            log(f"  [{repo_name}] loading nix develop env...")
            dev_env_box[0] = load_devshell_env(repo)
        log(f"  [{repo_name}] {label}: blood check --all-errors && BLOOD_NO_VERDICT_CACHE=1 blood test")
        for cmd in (["blood", "check", "--all-errors"], ["blood", "test"]):
            try:
                r = subprocess.run(
                    cmd,
                    cwd=str(repo),
                    env=dev_env_box[0],
                    capture_output=True,
                    text=True,
                    timeout=GATE_TIMEOUT,
                )
            except subprocess.TimeoutExpired:
                return 1, f"{' '.join(cmd)} timed out after {GATE_TIMEOUT}s"
            if r.returncode != 0:
                combined = (r.stdout or "") + "\n" + (r.stderr or "")
                tail = "\n".join(combined.strip().splitlines()[-25:])
                log(f"  [{repo_name}] {label} FAILED ({' '.join(cmd)} rc={r.returncode})")
                return 1, f"{' '.join(cmd)} exited {r.returncode}:\n{tail}"

    if run_js:
        log(f"  [{repo_name}] {label}: npm test")
        try:
            r = subprocess.run(
                ["npm", "test"],
                cwd=str(repo),
                capture_output=True,
                text=True,
                timeout=GATE_TIMEOUT,
            )
        except subprocess.TimeoutExpired:
            return 1, f"npm test timed out after {GATE_TIMEOUT}s"
        if r.returncode != 0:
            combined = (r.stdout or "") + "\n" + (r.stderr or "")
            tail = "\n".join(combined.strip().splitlines()[-25:])
            log(f"  [{repo_name}] {label} FAILED (npm test rc={r.returncode})")
            return 1, f"npm test exited {r.returncode}:\n{tail}"

    log(f"  [{repo_name}] {label}: PASS")
    return 0, ""


def run_gate(
    repo: Path,
    repo_name: str,
    base: str,
    dev_env_box: list[dict[str, str] | None],
) -> tuple[int, str]:
    """Return (0=pass, 1=fail, 2=no-gate) and failure tail."""
    files = touched_files(repo, base, "HEAD", three_dot=False)
    run_blood = needs_blood_gate(files)
    run_js = needs_js_gate(repo_name, files)
    if not run_blood and not run_js:
        log(f"  [{repo_name}] gate: none (non-code: {len(files)} file(s))")
        return 2, ""
    return _run_gate_commands(
        repo,
        repo_name,
        run_blood=run_blood,
        run_js=run_js,
        reload_devshell=any(f in ("flake.nix", "flake.lock") for f in files),
        dev_env_box=dev_env_box,
        label="gate",
    )


def run_baseline_gate(
    repo: Path,
    repo_name: str,
    dev_env_box: list[dict[str, str] | None],
) -> tuple[int, str]:
    """Run full verification gate directly on clean main (no diff filtering)."""
    return _run_gate_commands(
        repo,
        repo_name,
        run_blood=True,
        run_js=(repo_name == "artery"),
        reload_devshell=False,
        dev_env_box=dev_env_box,
        label="baseline-gate",
    )


def cleanup_landed(repo: Path, tid: str, ref: str, commit_sha: str) -> None:
    git(repo, ["update-ref", f"refs/merged/{tid}", commit_sha], check=False)
    git(repo, ["update-ref", "-d", f"refs/escalated/{tid}"], check=False)
    git(repo, ["update-ref", "-d", f"refs/escalated-main/{tid}"], check=False)
    git(repo, ["update-ref", "-d", f"refs/escalated-nudge/{tid}"], check=False)
    wt_dir = repo / ".worktrees" / tid
    if wt_dir.exists():
        git(repo, ["worktree", "remove", "--force", str(wt_dir)], check=False)
    if rev_parse(repo, f"refs/heads/wt/{tid}"):
        git(repo, ["branch", "-d", f"wt/{tid}"], check=False)
    git(repo, ["update-ref", "-d", f"refs/wtremote/{tid}"], check=False)


def push_main(repo: Path, repo_name: str, count: int) -> bool:
    if count <= 0:
        return True
    r = git(repo, ["push", "--quiet", "origin", "main"], check=False, timeout=120)
    if r.returncode == 0:
        sha = rev_parse(repo, "main") or "?"
        log(f"  [{repo_name}] PUSH ok ({count} merge(s)) -> {sha[:8]}")
        return True
    log(f"  [{repo_name}] PUSH FAILED: {(r.stderr or '').strip()[:200]}")
    return False


def create_escalation(
    repo: Path,
    repo_name: str,
    issue: DeferredIssue,
    task_info: TaskInfo | None,
) -> bool:
    assignee = "security" if (task_info and task_info.assignee == "security") else "fixer"
    orig_title = task_info.title if task_info else issue.tid
    main_head = rev_parse(repo, "origin/main") or rev_parse(repo, "main") or "main"
    git(repo, ["update-ref", f"refs/escalated/{issue.tid}", issue.head], check=False)
    if main_head != "main":
        git(repo, ["update-ref", f"refs/escalated-main/{issue.tid}", main_head], check=False)
    git(repo, ["update-ref", "-d", f"refs/escalated-nudge/{issue.tid}"], check=False)

    gate_cmd = (
        "`nix develop --command bash -c 'blood check --all-errors && BLOOD_NO_VERDICT_CACHE=1 blood test'`"
        if repo_name == "vein"
        else "`nix develop --command bash -c 'blood check --all-errors && BLOOD_NO_VERDICT_CACHE=1 blood test'`"
        " (and `npm test` if `data/shell/` or `tests/` changed)"
    )
    body = f"""Automated merge-train could not land `wt/{issue.tid}` on `main` in `{repo}` (`{repo_name}`).

Original task: `{issue.tid}` — {orig_title}
Branch head: `{issue.head[:12]}`
Reason: {issue.reason}

```
{issue.detail[:1800]}
```

Work ONLY inside the branch's own worktree (`{repo}/.worktrees/{issue.tid}`) — NEVER edit `{repo}` (main checkout).

1. `cd {repo} && git fetch origin`
2. If `{repo}/.worktrees/{issue.tid}` exists, enter it; otherwise create it:
   `git -C {repo} worktree add -B wt/{issue.tid} {repo}/.worktrees/{issue.tid} origin/wt/{issue.tid}`
3. `cd {repo}/.worktrees/{issue.tid} && git rebase origin/main`
   - Combine BOTH sides' intent when resolving conflicts; never drop `main`'s fixes wholesale.
   - If the original change is already completely superseded on `origin/main`, finish the empty rebase (`git rebase --skip` / `git reset --hard origin/main`) and push so the merge train retires the branch.
4. Run the verification gate inside `{repo}/.worktrees/{issue.tid}`:
   {gate_cmd}
5. Commit any fix with `git commit --no-verify` (keeping the `Assisted-by:` trailer), then publish the rebased branch:
   `git push --force-with-lease origin wt/{issue.tid}`
6. Close this card with `kanban_complete` citing the new commit SHA and test output.
"""

    title = f"Resolve merge conflict/failure: {issue.tid} ({repo_name} wt/{issue.tid})"
    idem_key = f"av-merge-{repo_name}-{issue.tid}-{issue.head[:8]}-{main_head[:8]}"
    r = subprocess.run(
        [
            "hermes",
            "kanban",
            "--board",
            BOARD,
            "create",
            title,
            "--assignee",
            assignee,
            "--workspace",
            "scratch",
            "--priority",
            "70",
            "--idempotency-key",
            idem_key,
            "--body-file",
            "-",
        ],
        input=body,
        capture_output=True,
        text=True,
        timeout=30,
    )
    if r.returncode == 0:
        log(f"  [{repo_name}] ESCALATE created ({assignee}) for {issue.tid}: {issue.reason}")
        return True
    log(f"  [{repo_name}] ESCALATE FAILED for {issue.tid}: {(r.stderr or r.stdout).strip()[:200]}")
    return False


def create_baseline_escalation(
    repo: Path,
    repo_name: str,
    head: str,
    detail: str,
) -> bool:
    """File a single high-priority card when clean main itself fails the gate."""
    short = head[:8]
    wt_path = f"{repo}/.worktrees/baseline-{short}"
    gate_cmd = (
        "`nix develop --command bash -c 'blood check --all-errors && BLOOD_NO_VERDICT_CACHE=1 blood test'`"
        if repo_name == "vein"
        else "`nix develop --command bash -c 'blood check --all-errors && BLOOD_NO_VERDICT_CACHE=1 blood test && npm test'`"
    )
    body = f"""Automated merge-train detected that clean `main` at `{head[:12]}` in `{repo}` (`{repo_name}`) is currently failing the baseline verification gate.

Phase 1 merging for `{repo_name}` is paused until `origin/main` is green again.

```
{detail[:1800]}
```

Work ONLY in a dedicated temporary worktree (`{wt_path}`) — NEVER edit `{repo}` (main checkout).

1. `cd {repo} && git fetch origin`
2. Create a temporary worktree from `origin/main`:
   `git -C {repo} worktree add --detach {wt_path} origin/main`
3. Reproduce and fix the failing check/test inside `{wt_path}`:
   {gate_cmd}
4. Commit your fix with `git commit --no-verify` (include `Assisted-by:` trailer), fetch & rebase onto `origin/main` if it moved, and push fast-forward to `origin main`:
   `git push origin HEAD:main`
5. Remove the temporary worktree (`git -C {repo} worktree remove --force {wt_path}`).
6. Close this card with `kanban_complete` citing the new `main` commit SHA and passing gate output.
"""
    title = f"Fix red main baseline gate ({repo_name} @ {short})"
    idem_key = f"av-baseline-{repo_name}-{short}"
    r = subprocess.run(
        [
            "hermes",
            "kanban",
            "--board",
            BOARD,
            "create",
            title,
            "--assignee",
            "fixer",
            "--workspace",
            "scratch",
            "--priority",
            "90",
            "--idempotency-key",
            idem_key,
            "--body-file",
            "-",
        ],
        input=body,
        capture_output=True,
        text=True,
        timeout=30,
    )
    if r.returncode == 0:
        log(f"  [{repo_name}] BASELINE ESCALATE ensured for main@{short}")
        return True
    log(f"  [{repo_name}] BASELINE ESCALATE FAILED for main@{short}: {(r.stderr or r.stdout).strip()[:200]}")
    return False


def process_repo(
    repo_name: str,
    repo: Path,
    tasks: dict[str, TaskInfo],
    topo_rank: dict[str, int],
    esc_states: dict[tuple[str, str], str],
    open_by_profile: dict[str, int],
    open_total_box: list[int],
    open_esc_tids: dict[str, set[str]],
) -> None:
    if not (repo / ".git").exists():
        log(f"[{repo_name}] SKIP repo missing: {repo}")
        return

    dirty = git(repo, ["status", "--porcelain", "--untracked-files=no"]).stdout.strip()
    if dirty:
        log(f"[{repo_name}] FATAL tracked changes in main checkout; refusing to merge")
        return

    git(repo, ["fetch", "--quiet", "origin"], check=False)
    git(repo, ["checkout", "--quiet", "main"])
    ff = git(repo, ["pull", "--ff-only", "--quiet", "origin", "main"], check=False)
    if ff.returncode != 0:
        log(f"[{repo_name}] WARN could not ff-only pull origin/main; continuing on local main")
    git(
        repo,
        ["fetch", "--quiet", "--force", "--prune", "origin", "+refs/heads/wt/*:refs/wtremote/*"],
        check=False,
    )

    dev_env_box: list[dict[str, str] | None] = [None]
    current_main = rev_parse(repo, "main") or ""
    broken_main_ref = rev_parse(repo, "refs/baseline-broken/main")
    if broken_main_ref:
        if broken_main_ref != current_main:
            git(repo, ["update-ref", "-d", "refs/baseline-broken/main"], check=False)
        else:
            log(f"[{repo_name}] re-checking previously red main baseline {current_main[:8]}")
            brc, bdetail = run_baseline_gate(repo, repo_name, dev_env_box)
            if brc == 0:
                git(repo, ["update-ref", "-d", "refs/baseline-broken/main"], check=False)
                log(f"[{repo_name}] main baseline {current_main[:8]} recovered -> resuming")
            else:
                log(
                    f"[{repo_name}] FATAL main baseline {current_main[:8]} still red; "
                    f"pausing repo until fixed"
                )
                create_baseline_escalation(repo, repo_name, current_main, bdetail)
                return

    # Collect all wt/* and wtremote/* task IDs that correspond to `status='done'` tasks.
    raw_tids: set[str] = set()
    for prefix in ("refs/heads/wt/", "refs/wtremote/"):
        out = git(repo, ["for-each-ref", "--format=%(refname)", prefix]).stdout
        for line in out.splitlines():
            line = line.strip()
            if line.startswith(prefix):
                raw_tids.add(line[len(prefix) :])

    candidates: list[tuple[int, str, str, str]] = []
    retired_zero = 0
    skipped_non_done = 0
    for tid in raw_tids:
        tinfo = tasks.get(tid)
        if tinfo is None or tinfo.status != "done":
            skipped_non_done += 1
            continue
        ref = candidate_ref(repo, tid)
        if not ref:
            continue
        head = rev_parse(repo, f"{ref}^{{commit}}")
        if not head:
            continue
        ahead = int(git(repo, ["rev-list", "--count", f"main..{ref}"]).stdout.strip() or "0")
        if ahead == 0:
            cleanup_landed(repo, tid, ref, head)
            retired_zero += 1
            continue
        candidates.append((topo_rank.get(tid, 10**9), tid, ref, head))

    candidates.sort()
    log(
        f"[{repo_name}] START candidates={len(candidates)} "
        f"(retired_already_merged={retired_zero}, skipped_non_done={skipped_non_done})"
    )
    if not candidates:
        return

    # Pre-lock files owned by already-open escalations for this repo.
    locked_files: set[str] = set()
    for otid in open_esc_tids.get(repo_name, set()):
        oref = candidate_ref(repo, otid)
        if oref:
            locked_files.update(touched_files(repo, "origin/main", oref, three_dot=True))

    deferred: list[DeferredIssue] = []
    merged_total = 0
    skipped_backed_off = 0
    main_broken = False

    batch: list[tuple[str, str, str]] = []  # (tid, ref, merge_commit_sha)
    batch_base = rev_parse(repo, "main") or ""

    def flush_batch() -> None:
        nonlocal batch, batch_base, merged_total, main_broken
        if not batch:
            return
        log(f"  [{repo_name}] gate(batch): {len(batch)} merge(s) since {batch_base[:8]}")
        rc, detail = run_gate(repo, repo_name, batch_base, dev_env_box)
        if rc in (0, 2):
            if push_main(repo, repo_name, len(batch)):
                for tid, ref, msha in batch:
                    cleanup_landed(repo, tid, ref, msha)
                    merged_total += 1
                log(f"  [{repo_name}] LANDED batch of {len(batch)} (total={merged_total})")
            else:
                # Reset back if push failed so we don't tombstone unpushed merges.
                git(repo, ["reset", "--hard", "--quiet", batch_base])
        else:
            log(f"  [{repo_name}] batch FAILED -> bisecting {len(batch)} merge(s) singly")
            saved = list(batch)
            git(repo, ["reset", "--hard", "--quiet", batch_base])
            landed_in_bisect = 0
            gate_failed_in_bisect = 0
            baseline_checked = False
            bisect_deferred_start = len(deferred)

            def check_baseline_on_red_bisect() -> bool:
                nonlocal baseline_checked, main_broken
                baseline_checked = True
                clean_head = rev_parse(repo, "main") or batch_base
                log(
                    f"  [{repo_name}] 0/{gate_failed_in_bisect} gate-tested branches passed in bisect; "
                    f"verifying clean main baseline {clean_head[:8]}"
                )
                brc, bdetail = run_baseline_gate(repo, repo_name, dev_env_box)
                if brc != 0:
                    main_broken = True
                    del deferred[bisect_deferred_start:]
                    git(repo, ["update-ref", "refs/baseline-broken/main", clean_head], check=False)
                    log(
                        f"  [{repo_name}] FATAL main baseline gate failed at {clean_head[:8]}; "
                        f"aborting Phase 1 and filing baseline fix card"
                    )
                    create_baseline_escalation(repo, repo_name, clean_head, bdetail)
                    return True
                return False

            for tid, ref, _ in saved:
                bbase = rev_parse(repo, "main") or ""
                bhead = rev_parse(repo, f"{ref}^{{commit}}") or ""
                m = git(
                    repo,
                    ["merge", "--no-ff", "--no-edit", "-m", f"merge wt/{tid} into main", ref],
                    check=False,
                )
                if m.returncode != 0:
                    git(repo, ["merge", "--abort"], check=False)
                    git(repo, ["reset", "--hard", "--quiet", bbase])
                    deferred.append(
                        DeferredIssue(
                            tid=tid,
                            ref=ref,
                            head=bhead,
                            reason="merge conflict during bisect",
                            detail=(m.stdout + "\n" + m.stderr).strip()[-1500:],
                        )
                    )
                    continue
                grc, gdetail = run_gate(repo, repo_name, bbase, dev_env_box)
                if grc in (0, 2):
                    msha = rev_parse(repo, "HEAD") or ""
                    if push_main(repo, repo_name, 1):
                        cleanup_landed(repo, tid, ref, msha)
                        merged_total += 1
                        landed_in_bisect += 1
                        log(f"  [{repo_name}] MERGED (bisect) wt/{tid} (total={merged_total})")
                    else:
                        git(repo, ["reset", "--hard", "--quiet", bbase])
                else:
                    git(repo, ["reset", "--hard", "--quiet", bbase])
                    gate_failed_in_bisect += 1
                    deferred.append(
                        DeferredIssue(
                            tid=tid,
                            ref=ref,
                            head=bhead,
                            reason="gate failed on main",
                            detail=gdetail,
                        )
                    )
                    if landed_in_bisect == 0 and gate_failed_in_bisect >= 2 and not baseline_checked:
                        if check_baseline_on_red_bisect():
                            break
            if (
                not main_broken
                and landed_in_bisect == 0
                and gate_failed_in_bisect > 0
                and not baseline_checked
            ):
                check_baseline_on_red_bisect()
            log(f"  [{repo_name}] bisect done: landed={landed_in_bisect}/{len(saved)}")
        batch = []
        batch_base = rev_parse(repo, "main") or ""

    # Phase 1: Clean sweep first — land everything that merges cleanly before escalating.
    phase1_start = time.monotonic()
    for _, tid, ref, head in candidates:
        if main_broken:
            break
        if merged_total + len(batch) >= MAX_MERGES_PER_REPO:
            break
        elapsed_p1 = time.monotonic() - phase1_start
        if elapsed_p1 >= MAX_PHASE1_SECONDS:
            log(
                f"  [{repo_name}] phase1 time budget reached "
                f"({elapsed_p1:.0f}s >= {MAX_PHASE1_SECONDS}s); moving to Phase 2"
            )
            break
        pending = escalation_pending(repo, repo_name, tid, ref, esc_states)
        if pending:
            skipped_backed_off += 1
            continue
        pre_merge = rev_parse(repo, "main") or ""
        m = git(
            repo,
            ["merge", "--no-ff", "--no-edit", "-m", f"merge wt/{tid} into main", ref],
            check=False,
        )
        if m.returncode != 0:
            git(repo, ["merge", "--abort"], check=False)
            git(repo, ["reset", "--hard", "--quiet", pre_merge])
            # If an unverified batch is sitting on HEAD, check whether `ref`
            # merges cleanly onto real `batch_base` in memory. If so, the
            # conflict is only with an unverified (possibly failing) batch
            # member: flush the batch first and retry against real `main`.
            if batch:
                mt = git(
                    repo,
                    ["merge-tree", "--write-tree", batch_base, ref],
                    check=False,
                )
                if mt.returncode == 0:
                    log(
                        f"  [{repo_name}] wt/{tid} conflicts only with pending batch "
                        f"(clean on {batch_base[:8]}); flushing batch and retrying"
                    )
                    flush_batch()
                    if main_broken:
                        break
                    pre_merge = rev_parse(repo, "main") or ""
                    m = git(
                        repo,
                        ["merge", "--no-ff", "--no-edit", "-m", f"merge wt/{tid} into main", ref],
                        check=False,
                    )
            if m.returncode != 0:
                git(repo, ["merge", "--abort"], check=False)
                git(repo, ["reset", "--hard", "--quiet", pre_merge])
                deferred.append(
                    DeferredIssue(
                        tid=tid,
                        ref=ref,
                        head=head,
                        reason="merge conflict against main",
                        detail=(m.stdout + "\n" + m.stderr).strip()[-1500:],
                    )
                )
                continue
        msha = rev_parse(repo, "HEAD") or ""
        batch.append((tid, ref, msha))
        if len(batch) >= BATCH_SIZE:
            flush_batch()
            if main_broken:
                break

    if not main_broken:
        flush_batch()

    if main_broken:
        log(
            f"[{repo_name}] DONE merged={merged_total} escalated=0 "
            f"main_broken=1 backed_off={skipped_backed_off} open_esc_total={open_total_box[0]}"
        )
        return

    # Phase 2: Re-read live board state before escalating so slots freed while
    # Phase 1 was landing merges (e.g., earlier repo's escalation cards already
    # finished) are immediately refilled up to MAX_OPEN_ESCALATIONS.
    if deferred:
        (
            live_tasks,
            _,
            live_esc_states,
            live_open_by_profile,
            live_open_total,
            live_open_esc_tids,
        ) = load_board_state()
        tasks.update(live_tasks)
        esc_states.clear()
        esc_states.update(live_esc_states)
        open_by_profile.clear()
        open_by_profile.update(live_open_by_profile)
        open_total_box[0] = live_open_total
        locked_files = set()
        for otid in live_open_esc_tids.get(repo_name, set()):
            oref = candidate_ref(repo, otid)
            if oref:
                locked_files.update(touched_files(repo, "origin/main", oref, three_dot=True))

    escalated_now = 0
    deferred_overlap = 0
    deferred_cap = 0
    for issue in deferred:
        if open_total_box[0] >= MAX_OPEN_ESCALATIONS:
            deferred_cap += 1
            continue
        pending = escalation_pending(repo, repo_name, issue.tid, issue.ref, esc_states)
        if pending:
            continue
        tinfo = tasks.get(issue.tid)
        assignee = "security" if (tinfo and tinfo.assignee == "security") else "fixer"
        if open_by_profile[assignee] >= MAX_OPEN_PER_PROFILE:
            deferred_cap += 1
            continue
        files = set(touched_files(repo, "origin/main", issue.ref, three_dot=True))
        if files and not files.isdisjoint(locked_files):
            deferred_overlap += 1
            continue
        if create_escalation(repo, repo_name, issue, tinfo):
            locked_files.update(files)
            open_total_box[0] += 1
            open_by_profile[assignee] += 1
            esc_states[(repo_name, issue.tid)] = "open"
            escalated_now += 1

    log(
        f"[{repo_name}] DONE merged={merged_total} escalated={escalated_now} "
        f"deferred_overlap={deferred_overlap} deferred_cap={deferred_cap} "
        f"backed_off={skipped_backed_off} open_esc_total={open_total_box[0]}"
    )


def main() -> int:
    hostname = os.uname().nodename
    if hostname != "nixos-server" and os.environ.get("MERGE_TRAIN_FORCE") != "1":
        print(
            f"merge-train-artery-vein: refusing to run on {hostname} (set MERGE_TRAIN_FORCE=1 to override)",
            file=sys.stderr,
        )
        return 1

    LOCK_FILE.parent.mkdir(parents=True, exist_ok=True)
    lock_fh = LOCK_FILE.open("w")
    try:
        fcntl.flock(lock_fh.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        log("SKIP another artery-vein merge-train run holds the lock")
        return 0

    t0 = time.time()
    try:
        tasks, topo_rank, esc_states, open_by_profile, open_total, open_esc_tids = load_board_state()
        open_total_box = [open_total]
        for repo_name, repo_path in REPOS:
            process_repo(
                repo_name,
                repo_path,
                tasks,
                topo_rank,
                esc_states,
                open_by_profile,
                open_total_box,
                open_esc_tids,
            )
    finally:
        log(f"RUN FINISHED in {time.time() - t0:.1f}s")
        lock_fh.close()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
