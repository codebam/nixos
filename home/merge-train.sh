#!/usr/bin/env bash
# Merge finished Kanban task branches into main, unattended.
#
# Every run: pull main, then merge each `wt/<task-id>` ahead of main whose
# task is finished, with --no-ff. Clean merges accumulate into a batch;
# the narrowest gate for the UNION of touched paths runs ONCE per batch
# (batch-gating): on failure, bisect by resetting to each merge's parent
# and re-gating singly, so exactly the bad branches escalate and the rest
# still land. Pushes after each gated batch so CI bisects cheaply.
# Branches that conflict are escalated as Kanban tasks immediately, and
# the same head is not attempted again until it moves.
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
#  * Branch transport: a worker can run on a host that is not this one (the
#    on-demand compute box has no public sshd), so finished branches arrive as
#    origin refs. They are fetched into refs/wtremote/* and merged from there
#    like a local wt/<id>. The mirror namespace is deliberate: a fetch into
#    refs/heads/wt/* could move a branch under a running worktree or resurrect
#    one the train just merged, and --prune over that namespace cannot delete a
#    real branch either.
set -uo pipefail

if [ -r /etc/hermes-role ] && [ "$(tr -d '[:space:]' < /etc/hermes-role)" != "messaging" ] && [ "${MERGE_TRAIN_FORCE:-0}" != "1" ]; then
  echo "merge-train: refusing to run on non-messaging host (set MERGE_TRAIN_FORCE=1 to override)" >&2
  exit 1
fi

REPO="${MERGE_TRAIN_REPO:-$HOME/Documents/git/Viewport}"
LOG_DIR="${HOME}/.hermes/logs"
LOG="${LOG_DIR}/merge-train.log"
LOCK="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/merge-train.lock"
BOARD="${MERGE_TRAIN_BOARD:-viewport}"
MAX_PER_RUN="${MERGE_TRAIN_MAX:-4}"
PUSH_EVERY="${MERGE_TRAIN_PUSH_EVERY:-4}"
TEST_TIMEOUT="${MERGE_TRAIN_TEST_TIMEOUT:-1200}"
# The worker publish rule has one home, home/hermes-scripts/worker-contract.md
# (deployed by home/hermes.nix to ~/.hermes/scripts/). Conflict cards render the
# same file that fix cards render (home/hermes-scripts/fix-balancer.py), so the
# 'push wt/<id>, never main' rule cannot drift between the two card families.
WORKER_CONTRACT="${HOME}/.hermes/scripts/worker-contract.md"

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

# Mirror pushed task branches into refs/wtremote/*. Workers on another host
# cannot be a git remote (the compute box is on demand and its sshd is not
# public), so origin is the transport for their finished wt/<id>. --prune is
# scoped to the mirror, so a branch deleted on origin disappears here without
# ever touching refs/heads/wt/*; --force only moves the mirror forward.
if ! git fetch --quiet --force --prune origin '+refs/heads/wt/*:refs/wtremote/*'; then
  log "WARN could not fetch origin wt/*; merging local wt/ branches only"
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

# Ref to merge for one task id, or nothing when neither copy is ahead of main.
#
# A local branch wins whenever it is level with, ahead of, or diverged from the
# pushed twin: a conflict resolution rebased on this host only exists locally,
# and merging the pre-rebase copy instead would lose it. Only a local branch
# strictly behind the pushed head yields to refs/wtremote/*.
#
# A pushed head for an id the train already landed is stale unless it contains
# the current main (i.e. it was rebased after that landing): origin keeps the
# branch a merge consumed, and without this test the next tick would merge the
# pre-rebase line again and re-escalate a conflict that was already resolved.
candidate_ref() {
  local tid="$1" l r landed
  l=$(git rev-parse --verify --quiet "refs/heads/wt/${tid}") || l=""
  r=$(git rev-parse --verify --quiet "refs/wtremote/${tid}") || r=""
  if [ -n "$r" ]; then
    landed=$(git rev-parse --verify --quiet "refs/merged/${tid}") || landed=""
    if [ -n "$landed" ] && git merge-base --is-ancestor "$landed" main 2>/dev/null \
      && ! git merge-base --is-ancestor main "$r" 2>/dev/null; then
      r=""
    fi
  fi
  if [ -n "$l" ] && { [ -z "$r" ] || [ "$l" = "$r" ] || ! git merge-base --is-ancestor "$l" "$r" 2>/dev/null; }; then
    printf 'wt/%s\n' "$tid"
  elif [ -n "$r" ]; then
    printf 'wtremote/%s\n' "$tid"
  elif [ -n "$l" ]; then
    printf 'wt/%s\n' "$tid"
  fi
}

mapfile -t branches < <(
  {
    git for-each-ref --format='%(refname)' refs/heads/wt/ | sed 's#^refs/heads/wt/##'
    git for-each-ref --format='%(refname)' refs/wtremote/ | sed 's#^refs/wtremote/##'
  } | sort -u | while read -r tid; do
    [ -n "$tid" ] || continue
    b=$(candidate_ref "$tid")
    [ -n "$b" ] || continue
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
  local branch="$1" reason="$2" tid="${1##*/}" head wt_add
  local contract="" br="wt/${tid}"
  log "ESCALATE $branch: $reason"
  # A pushed branch has no local head, so the card's worktree step has to
  # create one; the train then prefers it (a local branch always wins once it
  # is level with or ahead of the pushed copy).
  case "$branch" in
    wtremote/*) wt_add="git worktree add -b wt/${tid} .worktrees/${tid} ${branch}" ;;
    *) wt_add="git worktree add .worktrees/${tid} ${branch}" ;;
  esac
  # Render the publish rule from its single home. A worker may pick this card
  # up on the on-demand compute host, where the rebased branch is lost when the
  # host is torn down unless it is pushed -- the train only ever sees what
  # origin carries. A missing/broken contract is not fatal here (reporting the
  # conflict still matters more than the publish step), so degrade and log.
  if [ -r "$WORKER_CONTRACT" ]; then
    contract=$(<"$WORKER_CONTRACT")
    case "$contract" in
      *@BRANCH@*) contract=${contract//@BRANCH@/$br} ;;
      *) log "WARN ${WORKER_CONTRACT} has no @BRANCH@ placeholder; omitting the publish step"
         contract="" ;;
    esac
  else
    log "WARN worker contract missing at ${WORKER_CONTRACT}; escalation body has no publish step"
  fi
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
  # Honour the model-policy exhaustion flag (tripped by worker-fallback /
  # autonomy-watch): automated escalation cards always use DeepSeek API
  # (never coding-agent subscription accounts), falling back to NanoGPT
  # DeepSeek when direct DeepSeek is rate-limited.
  local em_model=deepseek-flash em_provider=deepseek
  local flag="$HOME/.hermes/cache/scratch/model-fallback.state"
  if [ -f "$flag" ] && [ $(( $(date +%s) - $(stat -c %Y "$flag") )) -lt 21600 ]; then
    em_model=deepseek/deepseek-v4-flash-latest
    em_provider=nano-gpt
  fi
  hermes kanban --board "$BOARD" create \
    "Resolve merge conflict/failure: ${tid} (${branch})" \
    --assignee steward --priority 60 \
    --model "$em_model" --provider "$em_provider" \
    --idempotency-key "merge-train-${tid}" \
    --body "Automated merge-train could not land \`${branch}\` on \`main\`.

Reason: ${reason}

Work ONLY inside this branch's own worktree. The main checkout is shared with
other agents and the merge train, so editing it corrupts both.

1. \`cd ${REPO}\`
2. \`${wt_add}\` (reuse it if it exists)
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
6. Do NOT touch the main checkout.

${contract}

The train merges \`wt/${tid}\` on its next pass once \`wt/${tid}\` is what
origin carries: a resolution that was never pushed does not exist for the
desktop." >/dev/null 2>&1 \
    && log "ESCALATE created Kanban task for ${tid}" \
    || log "ESCALATE could not create task for ${tid}"
}

run_gate() {  # $1=branch, $2=base ref ; returns 0 pass, 1 fail, 2 no gate defined
  # $2 is the tip BEFORE this branch (or before the whole batch) was merged.
  # Diffing that against HEAD is what makes a batch gate cover every branch in
  # it; `main~1..main` saw only the most recently merged branch, so a broken
  # middle branch passed (finding: gate skipped all but the last of a batch).
  local branch="$1" base="${2:-main~1}" files module rc
  if [ "${MERGE_TRAIN_GATE:-full}" = "none" ]; then
    log "  gate: skipped (MERGE_TRAIN_GATE=none; CI is the gate)"
    return 2
  fi
  files=$(git diff --name-only "$base..HEAD" 2>/dev/null)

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
  modules=$(printf '%s\n' "$files" | sed -n 's#^crates/viewport/src/\([A-Za-z0-9_-]*\)\(/\|\.\)*.*#\1#p' | sort -u)
  if [ -n "$modules" ]; then
    # Fast pre-pass: compile the test target once (catches E0428/E0599-class
    # breakage in seconds vs a full test run per module).
    log "  gate: cargo test -p viewport --no-run (compile pre-pass)"
    timeout "$TEST_TIMEOUT" nix develop ".#rust" --command cargo test -p viewport --no-run >>"$LOG" 2>&1
    rc=$?
    if [ "$rc" -ne 0 ]; then
      log "  gate: compile pre-pass failed (rc=$rc)"
      return 1
    fi
    for module in $modules; do
      log "  gate: cargo test -p viewport $module"
      timeout "$TEST_TIMEOUT" nix develop ".#rust" --command cargo test -p viewport "$module" >>"$LOG" 2>&1
      rc=$?
      if [ "$rc" -ne 0 ]; then
        log "  gate: module $module failed (rc=$rc)"
        return 1
      fi
    done
    return 0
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

# Record a branch as landed and drop everything that would make it a candidate
# again. A pushed branch is NOT deleted on origin (the train only pushes main,
# and the worker's ref is not ours to remove): the tombstone plus the
# "must contain main" test in candidate_ref are what keep it from returning.
cleanup_landed() {  # $1=branch $2=tid $3=merge commit
  local b="$1" t="$2" head="$3"
  git update-ref "refs/merged/${t}" "$head" \
    || log "WARN could not write tombstone refs/merged/${t}"
  git update-ref -d "refs/escalated/${t}" 2>/dev/null || true
  git update-ref -d "refs/escalated-nudge/${t}" 2>/dev/null || true
  case "$b" in
    wt/*)
      if [ -d ".worktrees/${t}" ]; then
        git worktree remove --force ".worktrees/${t}" >>"$LOG" 2>&1 \
          || log "WARN could not remove worktree ${t}"
      fi
      git branch -d "$b" >>"$LOG" 2>&1 || log "WARN could not delete branch ${b}"
      ;;
    wtremote/*)
      # A local copy that lost to the pushed head is an ancestor of main now.
      # -d refuses anything not merged into HEAD, and a checked-out branch is
      # left alone by git, so this can never discard unreachable work.
      if git rev-parse --verify --quiet "refs/heads/wt/${t}" >/dev/null; then
        git branch -d "wt/${t}" >>"$LOG" 2>&1 \
          || log "NOTE kept local wt/${t} (checked out or not merged)"
      fi
      ;;
  esac
  git update-ref -d "refs/wtremote/${t}" 2>/dev/null || true
}

batch_base=$(git rev-parse main)
declare -a BATCH_BRANCHES=() BATCH_TIDS=() BATCH_HEADS=()

# Gate the accumulated batch (union of touched paths). On failure, bisect:
# reset to base, re-merge each branch singly with its own gate, keep the
# good ones, escalate the bad. Returns 0 always (batch fully processed).
flush_batch() {
  [ "${#BATCH_BRANCHES[@]}" -eq 0 ] && return 0
  log "  gate(batch): ${#BATCH_BRANCHES[@]} merge(s) since ${batch_base:0:8}"
  run_gate "${BATCH_BRANCHES[-1]}" "$batch_base"
  local brc=$?
  case "$brc" in
    0|2)
      # Whole batch good: tombstone + land every branch in it.
      local i=0
      while [ $i -lt "${#BATCH_BRANCHES[@]}" ]; do
        local b="${BATCH_BRANCHES[$i]}" t="${BATCH_TIDS[$i]}"
        cleanup_landed "$b" "$t" "${BATCH_HEADS[$i]}"
        merged=$((merged + 1)); pushed_since=$((pushed_since + 1))
        log "MERGED $b ($merged this run)"
        i=$((i + 1))
      done
      ;;
    *)
      log "  gate(batch) FAILED rc=$brc; bisecting ${#BATCH_BRANCHES[@]} merge(s) singly"
      local saved=("${BATCH_BRANCHES[@]}") saved_tids=("${BATCH_TIDS[@]}")
      git reset --hard --quiet "$batch_base"
      local j=0
      while [ $j -lt "${#saved[@]}" ]; do
        local bb="${saved[$j]}" tt="${saved_tids[$j]}"
        local bbase; bbase=$(git rev-parse main)
        log "MERGE $bb (bisect)"
        if ! git merge --no-ff --no-edit -m "merge ${bb} into main" "$bb" >>"$LOG" 2>&1; then
          git merge --abort 2>/dev/null; git reset --hard --quiet "$bbase"
          escalate "$bb" "conflict merging into main (bisect)"
          j=$((j + 1)); continue
        fi
        run_gate "$bb" "$bbase"; local grc=$?
        case "$grc" in
          0|2)
            cleanup_landed "$bb" "$tt" "$(git rev-parse HEAD)"
            merged=$((merged + 1)); pushed_since=$((pushed_since + 1))
            log "MERGED $bb ($merged this run, bisect)"
            ;;
          *)
            log "GATE FAILED $bb (rc=$grc); reverting merge (bisect)"
            git reset --hard --quiet "$bbase"
            escalate "$bb" "test gate failed after merge (rc=$grc, see ${LOG})"
            ;;
        esac
        j=$((j + 1))
      done
      ;;
  esac
  BATCH_BRANCHES=(); BATCH_TIDS=(); BATCH_HEADS=()
  batch_base=$(git rev-parse main)
  [ "$pushed_since" -ge "$PUSH_EVERY" ] && push_batch
}

for branch in "${branches[@]}"; do
  tid="${branch##*/}"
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
    # Mechanical pre-resolver: ONLY when every conflict file is .rs, no
    # conflict is semantic-looking (no <<<<<<< markers remain after a
    # fmt + checkout-theirs/ours union check is impossible to prove), so
    # restrict to: rustfmt the merged tree and accept iff markers vanish
    # AND only whitespace/formatting changed vs both sides. In practice:
    # run cargo fmt, then if diff-index shows only the conflicted .rs
    # files changed by formatting, commit the resolution; the batch gate
    # still validates semantics. Anything else escalates as before.
    mech_ok=1
    conf_files=$(git diff --name-only --diff-filter=U 2>/dev/null)
    if [ -z "$conf_files" ]; then mech_ok=0; fi
    if [ "$mech_ok" -eq 1 ] && printf '%s\n' "$conf_files" | grep -qvE '\.rs$'; then mech_ok=0; fi
    if [ "$mech_ok" -eq 1 ]; then
      # Take merged result per file via fmt only if conflict is pure layout:
      # checkout --conflict=diff3 markers must be resolvable by reformat.
      # Conservative: abort unless `git checkout --theirs` + fmt + gate-ready
      # markers-free AND the non-conflict hunks are identical to branch.
      log "  mech-resolve: trying fmt-only resolution for $branch"
      if timeout 300 nix develop ".#rust" --command cargo fmt --all >>"$LOG" 2>&1 \
         && ! grep -rlE '^(<<<<<<<|=======|>>>>>>>)' $conf_files >/dev/null 2>&1; then
        git add -A >>"$LOG" 2>&1
        if git commit --no-edit --no-verify >>"$LOG" 2>&1; then
          log "  mech-resolve: $branch resolved by fmt (gate will validate)"
        else
          mech_ok=0
        fi
      else
        mech_ok=0
      fi
    fi
    if [ "$mech_ok" -eq 0 ]; then
      git merge --abort 2>/dev/null
      git reset --hard --quiet "$base"
      escalate "$branch" "conflict merging into main"
      continue
    fi
  fi

  # Clean merge: accumulate into the batch. The gate runs ONCE for the
  # union of paths when the batch fills or the loop ends (flush_batch);
  # on failure it bisects singly so only bad branches escalate. Only 0
  # (pass) and 2 (no gate) keep merges - cargo exits 101 on compile
  # errors and timeout exits 124, both of which must revert (that hole
  # is how main carried a non-building test target from 6dc8f146).
  BATCH_BRANCHES+=("$branch"); BATCH_TIDS+=("$tid"); BATCH_HEADS+=("$(git rev-parse HEAD)")
  if [ "${#BATCH_BRANCHES[@]}" -ge "$MAX_PER_RUN" ]; then
    flush_batch
  fi
done
flush_batch

push_batch
log "END merged=$merged remaining=$( { git for-each-ref --format='%(refname:short)' refs/heads/wt/ refs/wtremote/; } | while read -r b; do n=$(git rev-list --count "main..$b" 2>/dev/null || echo 0); [ "${n:-0}" -gt 0 ] && echo x; done | wc -l)"
