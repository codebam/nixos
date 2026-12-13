#!/usr/bin/env bash
# Merge finished Kanban task branches into main, unattended.
#
# Every run: pull main, then for each branch `wt/<task-id>` that is ahead of
# main and whose task is not currently running, merge it with --no-ff, run the
# narrowest test gate for what it touched, and keep the merge only if that
# gate passes. Pushes in small batches so CI bisects cheaply. Branches that
# conflict or fail their gate are left alone and escalated as Kanban tasks for
# an agent to resolve, and the same head is not attempted again until it moves.
#
# Design notes:
#  * merge --no-ff, never rebase: the branch is usually checked out in its own
#    worktree, and rewriting it would either fail or disturb that worktree.
#  * tests run on main AFTER the merge; a failure resets main back to the
#    pre-merge commit, so a bad branch can never poison a push.
#  * flock: the 10-minute timer must never overlap itself.
#  * No runtime cap: this is a short-lived script, not a worker.
#  * Backoff: an escalated branch head is not retried until it moves (a
#    rebase) or its escalation card is closed. Re-attempting the identical
#    tree every tick only repeats the same ESCALATE line, churns the shared
#    checkout with merge/merge --abort, and re-notifies for a conflict
#    nobody has rebased yet. See refs/escalated/<id> below.
set -uo pipefail

REPO="${MERGE_TRAIN_REPO:-$HOME/git/viewport}"
LOG_DIR="${HOME}/.hermes/logs"
LOG="${LOG_DIR}/merge-train.log"
LOCK="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/merge-train.lock"
BOARD="${MERGE_TRAIN_BOARD:-viewport}"
MAX_PER_RUN="${MERGE_TRAIN_MAX:-4}"
PUSH_EVERY="${MERGE_TRAIN_PUSH_EVERY:-4}"
TEST_TIMEOUT="${MERGE_TRAIN_TEST_TIMEOUT:-1200}"

mkdir -p "$LOG_DIR"

log() { printf '%s %s\n' "$(date '+%Y-%m-%dT%H:%M:%S%z')" "$*" | tee -a "$LOG"; }

exec 9>"$LOCK" || exit 0
flock -n 9 || { log "SKIP another merge-train run holds the lock"; exit 0; }

cd "$REPO" || { log "FATAL repo missing: $REPO"; exit 1; }

if ! git diff --quiet || ! git diff --cached --quiet; then
  log "FATAL main checkout has uncommitted changes; refusing to merge"
  exit 1
fi

git fetch --quiet origin || log "WARN fetch failed; continuing with local refs"
git checkout --quiet main || { log "FATAL cannot check out main"; exit 1; }
if ! git pull --ff-only --quiet origin main; then
  log "WARN could not fast-forward main from origin; continuing on local main"
fi

# Only branches whose task is finished may be merged. A branch behind a
# ready/scheduled/blocked/running task can still change, and deleting its
# worktree or branch would pull the ground out from under that run.
#
# The same listing tells us whether a merge-train escalation card for an id is
# still open. `create --idempotency-key` dedupes, but the JSON has no key field,
# so match the title escalate() writes; "esc" rows carry the *task* id that the
# escalation is about, not the card id.
status_map=""
if command -v hermes >/dev/null 2>&1; then
  status_map=$(hermes kanban --board "$BOARD" list --json 2>/dev/null \
    | python3 -c 'import sys,json,re
try:
    d=json.load(sys.stdin)
except Exception:
    raise SystemExit
ts=d if isinstance(d,list) else d.get("tasks",[])
for t in ts:
    print("task", t.get("id",""), t.get("status",""))
    m=re.match(r"^Resolve merge conflict/failure: (t_[0-9A-Za-z]+) ", t.get("title") or "")
    if m:
        print("esc", m.group(1), t.get("status",""))' 2>/dev/null)
fi

task_status() { printf '%s\n' "$status_map" | awk -v id="$1" '$1=="task" && $2==id {print $3; found=1} END{if(!found) print "missing"}'; }

# open (a card for this id is still active) | done | archived | missing
esc_state() {
  printf '%s\n' "$status_map" | awk -v id="$1" '
    $1=="esc" && $2==id { seen=1; if ($3!="done" && $3!="archived") open=1; if ($3=="archived") arch=1 }
    END { if (open) print "open"; else if (arch) print "archived"; else if (seen) print "done"; else print "missing" }'
}

is_mergeable() {
  case "$(task_status "$1")" in
    done|archived|missing) return 0 ;;
    *) return 1 ;;
  esac
}

# Backoff after an escalation: 0 means this exact head was already escalated and
# nobody has acted on it yet, so this pass must not merge/abort/notify again.
# Sets PENDING_HEAD (short sha) for the SKIP log line.
#
# A `done` card (a worker that gave up, or an operator saying "look again")
# grants exactly one retry per head, recorded in refs/escalated-nudge/<id>:
# `create --idempotency-key` dedupes against non-archived tasks, so an unbounded
# re-arm would re-log ESCALATE on every tick and never surface anything new.
# `archived` (and a card that vanished) re-arms freely because the next
# escalation then creates a fresh card, which is open again immediately.
escalation_pending() {  # $1=branch
  local branch="$1" tid="${1#wt/}" ref head nudge
  ref=$(git rev-parse --verify --quiet "refs/escalated/${tid}") || return 1
  head=$(git rev-parse --verify --quiet "${branch}^{commit}") || return 1
  [ "$ref" = "$head" ] || return 1                 # head moved (rebased): retry
  case "$(esc_state "$tid")" in
    open) : ;;                                     # card still open: back off
    done)                                          # closed by hand: one retry
      nudge=$(git rev-parse --verify --quiet "refs/escalated-nudge/${tid}") || true
      [ "$nudge" = "$head" ] || {
        git update-ref "refs/escalated-nudge/${tid}" "$head" \
          || log "WARN could not write nudge ref refs/escalated-nudge/${tid}"
        return 1
      }
      ;;
    *) return 1 ;;                                 # archived/gone: re-arm
  esac
  PENDING_HEAD="${ref:0:8}"
  return 0
}

mapfile -t branches < <(
  for b in $(git for-each-ref --format='%(refname:short)' refs/heads/wt/); do
    n=$(git rev-list --count "main..$b" 2>/dev/null || echo 0)
    [ "${n:-0}" -gt 0 ] && printf '%s\n' "$b"
  done | sort
)

if [ "${#branches[@]}" -eq 0 ]; then
  log "DONE nothing ahead of main"
  exit 0
fi
log "START ${#branches[@]} branch(es) ahead of main; merging up to $MAX_PER_RUN"

merged=0
pushed_since=0

push_batch() {
  [ "$pushed_since" -eq 0 ] && return 0
  if git push --quiet origin main; then
    log "PUSH ok ($pushed_since merge(s)) -> $(git rev-parse --short main)"
    pushed_since=0
  else
    log "PUSH FAILED; leaving commits local"
  fi
}

escalate() {  # $1=branch $2=reason
  local branch="$1" reason="$2" tid="${1#wt/}" head
  log "ESCALATE $branch: $reason"
  # Remember which head produced this escalation, so the next ticks can skip
  # the identical tree instead of re-merging, re-aborting and re-notifying
  # every 10 minutes. The ref is self-clearing: a rebase moves the branch head
  # (mismatch -> attempt again), and closing the escalation card re-arms the
  # attempt too, which covers "main changed enough that the conflict is gone".
  head=$(git rev-parse --verify --quiet "$branch^{commit}")
  if [ -n "$head" ]; then
    git update-ref "refs/escalated/${tid}" "$head" \
      || log "WARN could not write backoff ref refs/escalated/${tid}"
  fi
  command -v hermes >/dev/null 2>&1 || return 0
  hermes kanban --board "$BOARD" create \
    "Resolve merge conflict/failure: ${tid} (${branch})" \
    --assignee steward --priority 60 \
    --model muse-ember-1.1-free --provider opencode-go \
    --idempotency-key "merge-train-${tid}" \
    --body "Automated merge-train could not land \`${branch}\` on \`main\`.

Reason: ${reason}

Work ONLY inside this branch's own worktree. The main checkout is shared with
other agents and the merge train, so editing it corrupts both.

1. \`cd ${REPO}\`
2. \`git worktree add .worktrees/${tid} ${branch}\` (reuse it if it exists)
3. \`cd .worktrees/${tid} && git fetch origin && git rebase origin/main\`
   Resolve each conflict here by combining both sides' intent - never drop a
   side wholesale.
4. Run the narrow gate for what changed: \`cargo fmt --all --check\` plus
   \`cargo test -p viewport <module>\` for \`crates/viewport/src/<module>*\`, or
   \`node tests/shell.test.js data/shell <module>\` for \`data/shell\` changes.
   The train now reverts on any non-zero gate exit (101 = test build broken,
   124 = timeout), so the log line names the exact rc and the failing output
   sits above it.
5. Finish the rebase (\`git rebase --continue\`, commit with \`--no-verify\`).
6. Do NOT touch the main checkout and do not push. The train will merge
   \`${branch}\` on its next pass now that it rebases cleanly." >/dev/null 2>&1 \
    && log "ESCALATE created Kanban task for ${tid}" \
    || log "ESCALATE could not create task for ${tid}"
}

run_gate() {  # $1=branch ; returns 0 pass, 1 fail, 2 no gate defined
  local branch="$1" files module rc
  if [ "${MERGE_TRAIN_GATE:-full}" = "none" ]; then
    log "  gate: skipped (MERGE_TRAIN_GATE=none; CI is the gate)"
    return 2
  fi
  files=$(git diff --name-only "main~1..main" 2>/dev/null)

  # Shell suites: any data/shell or tests/ change runs the whole JS suite —
  # the suite names (tiling|scrolling|solar|matrix|canvas) are not derivable
  # from the touched file, and each module takes ~2s.
  if printf '%s\n' "$files" | grep -qE '^(data/shell/|tests/)'; then
    log "  gate: shell suite (all modules)"
    for module in tiling scrolling solar matrix canvas; do
      timeout "$TEST_TIMEOUT" node tests/shell.test.js data/shell "$module" >>"$LOG" 2>&1
      rc=$?
      if [ "$rc" -ne 0 ]; then
        log "  gate: module $module failed (rc=$rc)"
        return 1
      fi
    done
    return 0
  fi

  # Formatting is part of the gate for any Rust change: a branch that is not
  # rustfmt-clean turns main's `cargo fmt --all --check` red for everyone until
  # somebody notices, and the check costs seconds. Runs before the test so a
  # reverted merge never leaves a half-checked tree behind.
  if printf '%s\n' "$files" | grep -qE '^crates/'; then
    log "  gate: cargo fmt --all --check"
    timeout "$TEST_TIMEOUT" nix develop "./#rust" --command cargo fmt --all --check >>"$LOG" 2>&1
    rc=$?
    if [ "$rc" -ne 0 ]; then
      log "  gate: fmt failed (rc=$rc)"
      return 1
    fi
  fi

  # Rust in the main crate: crates/viewport/src/<path>.rs -> cargo test -p
  # viewport <first path segment>, which is the module name for top-level
  # files and the module root for nested ones (state/capture.rs -> state).
  module=$(printf '%s\n' "$files" | sed -n 's#^crates/viewport/src/\([A-Za-z0-9_-]*\)\(/\|\.\)*.*#\1#p' | head -n1)
  if [ -n "$module" ]; then
    log "  gate: cargo test -p viewport $module"
    timeout "$TEST_TIMEOUT" nix develop ".#rust" --command cargo test -p viewport "$module" >>"$LOG" 2>&1
    return $?
  fi

  # Any other crate: compile-check it (cargo test where a test target may not
  # exist would fail the gate on unrelated reasons).
  crate=$(printf '%s\n' "$files" | sed -n 's#^crates/\([A-Za-z0-9_-]*\)/.*#\1#p' | head -n1)
  if [ -n "$crate" ] && [ "$crate" != "viewport" ]; then
    log "  gate: cargo check -p $crate"
    timeout "$TEST_TIMEOUT" nix develop ".#rust" --command cargo check -p "$crate" >>"$LOG" 2>&1
    return $?
  fi

  log "  gate: none (non-code change)"
  return 2
}

for branch in "${branches[@]}"; do
  tid="${branch#wt/}"
  if ! is_mergeable "$tid"; then
    log "SKIP $branch (task $(task_status "$tid"))"
    continue
  fi
  if escalation_pending "$branch"; then
    log "SKIP $branch (escalated, head unchanged at $PENDING_HEAD)"
    continue
  fi
  [ "$merged" -ge "$MAX_PER_RUN" ] && { log "STOP run budget reached ($MAX_PER_RUN)"; break; }

  base=$(git rev-parse main)
  log "MERGE $branch"
  if ! git merge --no-ff --no-edit -m "merge ${branch} into main" "$branch" >>"$LOG" 2>&1; then
    git merge --abort 2>/dev/null
    git reset --hard --quiet "$base"
    escalate "$branch" "conflict merging into main"
    continue
  fi

  run_gate "$branch"
  gate_rc=$?
  # Only 0 (pass) and 2 (no gate defined) may keep the merge. Everything else
  # reverts: `cargo test` exits 101 when the test target does not compile and
  # `timeout` exits 124 on expiry, so testing `-eq 1` kept — and pushed — gates
  # that never even built. That is how main carried a non-building
  # `cargo test -p viewport` from 6dc8f146.
  case "$gate_rc" in
    0|2) ;;
    *)
      log "GATE FAILED $branch (rc=$gate_rc); reverting merge"
      git reset --hard --quiet "$base"
      escalate "$branch" "test gate failed after merge (rc=$gate_rc, see ${LOG})"
      continue
      ;;
  esac

  # Tombstone the id at the merge commit, before the branch disappears. The
  # peer cannot see that its export landed: its own
  # `rev-list --count origin/main..wt/<id>` still counts the pre-rebase
  # commits, so it keeps shipping them, and re-creating the deleted branch
  # from that stale bundle only re-escalates a conflict that was already
  # resolved. `git cherry` cannot substitute — resolving a conflict rewrites
  # the commits, so the landed form is not patch-equivalent to the export.
  git update-ref "refs/merged/${tid}" "$(git rev-parse HEAD)" \
    || log "WARN could not write tombstone refs/merged/${tid}"
  git update-ref -d "refs/escalated/${tid}" 2>/dev/null || true
  git update-ref -d "refs/escalated-nudge/${tid}" 2>/dev/null || true

  # Land it: clean up the worktree and branch.
  if [ -d ".worktrees/${tid}" ]; then
    git worktree remove --force ".worktrees/${tid}" >>"$LOG" 2>&1 \
      || log "WARN could not remove worktree ${tid}"
  fi
  git branch -d "$branch" >>"$LOG" 2>&1 || log "WARN could not delete branch ${branch}"
  merged=$((merged + 1))
  pushed_since=$((pushed_since + 1))
  log "MERGED $branch ($merged this run)"
  [ "$pushed_since" -ge "$PUSH_EVERY" ] && push_batch
done

push_batch
log "END merged=$merged remaining=$(git for-each-ref --format='%(refname:short)' refs/heads/wt/ | while read -r b; do n=$(git rev-list --count "main..$b" 2>/dev/null || echo 0); [ "${n:-0}" -gt 0 ] && echo x; done | wc -l)"
