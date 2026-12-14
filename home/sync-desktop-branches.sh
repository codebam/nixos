#!/usr/bin/env bash
# Pull finished Kanban branches from nixos-desktop into this repo so the merge
# train can land them here. One writer only: this host merges and pushes main;
# the desktop only produces branches, which keeps a single linear history.
#
# Only branches whose viewport-desktop task is `done` are copied, so a run
# that is still writing its branch is never half-fetched. Bundles are removed
# from the peer after a successful fetch.
#
# A local `wt/<id>` is only ever moved when doing so cannot lose a commit:
# the peer's head is fetched into `refs/synced/<id>` first, and `wt/<id>` is
# fast-forwarded to it only when the local branch is an ancestor of that head
# and no worktree has the branch checked out. A local branch that carries
# commits the peer's head does not (a rebase done to resolve a conflict, a
# fixup not yet exported) is kept and logged: resetting it would undo the
# resolution and make the next train run conflict again. Worktrees are never
# removed here — an agent may be building in one, and losing the directory
# fails a gate for reasons that have nothing to do with the branch.
set -uo pipefail

PEER="${MERGE_TRAIN_PEER:-}"
[ -z "$PEER" ] && { echo "sync: MERGE_TRAIN_PEER unset; skipping"; exit 0; }

REPO="${MERGE_TRAIN_REPO:-$HOME/Documents/git/Viewport}"
LOG="${HOME}/.hermes/logs/merge-train.log"
STAGE="${HOME}/.hermes/cache/desktop-branches"
SSH_OPTS=(-o BatchMode=yes -o ConnectTimeout=8 -o StrictHostKeyChecking=accept-new)

log() { printf '%s sync: %s\n' "$(date '+%Y-%m-%dT%H:%M:%S%z')" "$*" >>"$LOG"; }

mkdir -p "$STAGE"
rm -f "$STAGE"/*.bundle "$STAGE"/sync-out.tar.gz 2>/dev/null

remote_script=$(cat <<'REMOTE'
set -u
export PATH="/run/current-system/sw/bin:/etc/profiles/per-user/$USER/bin:$HOME/.local/bin:$PATH"
cd "$HOME/Documents/git/Viewport" || exit 1
git fetch origin --quiet 2>/dev/null || true
ids=$(hermes kanban --board viewport-desktop list --status done --json 2>/dev/null \
  | python3 -c 'import sys,json
try: d=json.load(sys.stdin)
except Exception: raise SystemExit
ts=d if isinstance(d,list) else d.get("tasks",[])
print(" ".join(t.get("id","") for t in ts))' 2>/dev/null)
mkdir -p "$HOME/sync-out"
rm -f "$HOME/sync-out"/*.bundle 2>/dev/null
for id in $ids; do
  b="wt/$id"
  git rev-parse --verify --quiet "$b" >/dev/null || continue
  n=$(git rev-list --count origin/main.."$b" 2>/dev/null || echo 0)
  [ "${n:-0}" -gt 0 ] || continue
  git bundle create "$HOME/sync-out/$id.bundle" "origin/main..$b" >/dev/null 2>&1 && echo "$id"
done
REMOTE
)

ids=$(printf '%s' "$remote_script" | ssh "${SSH_OPTS[@]}" "$PEER" 'bash -s' 2>/dev/null)
if [ -z "${ids// }" ]; then
  log "no finished branches on peer"
  exit 0
fi
log "peer has: $(echo $ids | tr '\n' ' ')"

printf '%s\n' 'cd "$HOME/sync-out" && tar czf "$HOME/sync-out.tar.gz" *.bundle' | ssh "${SSH_OPTS[@]}" "$PEER" 'bash -s' >/dev/null 2>&1
if ! scp "${SSH_OPTS[@]}" "$PEER:~/sync-out.tar.gz" "$STAGE/" >/dev/null 2>&1; then
  log "scp failed"
  exit 0
fi
tar xzf "$STAGE/sync-out.tar.gz" -C "$STAGE" 2>/dev/null

cd "$REPO" || exit 1
# A worktree whose directory is gone but whose admin record lingers would
# otherwise look like "checked out" and block every fast-forward for that id.
git worktree prune >/dev/null 2>&1

# Print the path of the worktree that has refs/heads/$1 checked out, if any.
worktree_of() {
  git worktree list --porcelain | awk -v want="refs/heads/$1" '
    /^worktree / { p = substr($0, 10) }
    $1 == "branch" && $2 == want { print p; exit }'
}

fetched=0; kept=0; skipped=0; done_ids=""
for b in "$STAGE"/*.bundle; do
  [ -e "$b" ] || continue
  id=$(basename "$b" .bundle)
  ref="refs/heads/wt/$id"
  synced="refs/synced/$id"
  peer_head=$(git bundle list-heads "$b" 2>/dev/null \
    | awk -v want="$ref" '$2 == want { print $1; exit }')
  if [ -z "$peer_head" ]; then
    log "bundle for $id carries no $ref; skipped"
    continue
  fi
  # Stage the peer's commit onto its own ref, never onto wt/$id: fetching
  # straight into the branch is what forced the worktree/branch deletion.
  if ! git fetch "$b" "+$ref:$synced" >/dev/null 2>&1; then
    log "fetch failed for $id"
    continue
  fi
  # A branch the train already merged is gone, but the peer keeps exporting
  # its pre-rebase head, which neither ancestors main nor patch-matches what
  # landed (conflict resolution rewrote the commits). Re-creating it can only
  # re-escalate an unwinnable conflict card, so the tombstone decides.
  if landed=$(git rev-parse --verify --quiet "refs/merged/$id") \
     && git merge-base --is-ancestor "$landed" main 2>/dev/null; then
    log "skip wt/$id: already landed as ${landed:0:8}"
    skipped=$((skipped + 1)); done_ids="$done_ids $id"
    continue
  fi
  if ! git rev-parse --verify --quiet "$ref" >/dev/null; then
    if git update-ref "$ref" "$peer_head"; then
      fetched=$((fetched + 1)); done_ids="$done_ids $id"
    else
      log "update-ref failed for $id"
    fi
    continue
  fi
  local_head=$(git rev-parse "$ref")
  if [ "$local_head" = "$peer_head" ]; then
    fetched=$((fetched + 1)); done_ids="$done_ids $id"
    continue
  fi
  if ! git merge-base --is-ancestor "$local_head" "$peer_head" 2>/dev/null; then
    why="carries work the peer bundle does not"
    git merge-base --is-ancestor "$peer_head" "$local_head" 2>/dev/null \
      && why="local commits on top of the peer head"
    log "keep local wt/$id at ${local_head:0:8} ($why; peer head ${peer_head:0:8})"
    kept=$((kept + 1)); done_ids="$done_ids $id"
    continue
  fi
  # Local is an ancestor of the peer's head, so moving it forward cannot lose
  # anything — but leave it alone while a worktree has it checked out, or the
  # owner's tree would change under a running build.
  wt=$(worktree_of "wt/$id")
  if [ -n "$wt" ]; then
    log "keep local wt/$id at ${local_head:0:8} (checked out in $wt; peer head ${peer_head:0:8})"
    kept=$((kept + 1)); done_ids="$done_ids $id"
    continue
  fi
  if git update-ref "$ref" "$peer_head"; then
    log "fast-forwarded wt/$id ${local_head:0:8}..${peer_head:0:8} from peer"
    fetched=$((fetched + 1)); done_ids="$done_ids $id"
  else
    log "update-ref failed for $id"
  fi
done
# The task rows here are still 'scheduled' (they were parked when the work
# moved to the peer). The train only merges branches whose task is done, so
# mirror the peer's status or the fetched branch would never land.
if [ -n "${done_ids// /}" ] && command -v hermes >/dev/null 2>&1; then
  python3 - "$done_ids" <<'PY' >>"$LOG" 2>&1
import sqlite3, sys, time
ids = sys.argv[1].split()
db = "/home/codebam/.hermes/kanban/boards/viewport/kanban.db"
con = sqlite3.connect(db, timeout=30)
n = 0
for i in ids:
    cur = con.execute("SELECT status FROM tasks WHERE id=?", (i,)).fetchone()
    if cur and cur[0] != "done":
        con.execute("UPDATE tasks SET status='done', completed_at=COALESCE(completed_at,?) WHERE id=?", (int(time.time()), i))
        n += 1
con.commit()
print(f"sync: marked {n} task row(s) done")
PY
fi
log "fetched $fetched branch(es) from peer; kept $kept local branch(es); skipped $skipped already-landed"
printf '%s\n' 'rm -f "$HOME/sync-out.tar.gz" "$HOME/sync-out"/*.bundle' | ssh "${SSH_OPTS[@]}" "$PEER" 'bash -s' >/dev/null 2>&1
rm -rf "$STAGE"
