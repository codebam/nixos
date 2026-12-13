#!/usr/bin/env bash
# Pull finished Kanban branches from nixos-desktop into this repo so the merge
# train can land them here. One writer only: this host merges and pushes main;
# the desktop only produces branches, which keeps a single linear history.
#
# Only branches whose viewport-desktop task is `done` are copied, so a run
# that is still writing its branch is never half-fetched. Bundles are removed
# from the peer after a successful fetch.
set -uo pipefail

PEER="${MERGE_TRAIN_PEER:-}"
[ -z "$PEER" ] && { echo "sync: MERGE_TRAIN_PEER unset; skipping"; exit 0; }

REPO="${MERGE_TRAIN_REPO:-$HOME/git/viewport}"
LOG="${HOME}/.hermes/logs/merge-train.log"
STAGE="${HOME}/.hermes/cache/desktop-branches"
SSH_OPTS=(-o BatchMode=yes -o ConnectTimeout=8 -o StrictHostKeyChecking=accept-new)

log() { printf '%s sync: %s\n' "$(date '+%Y-%m-%dT%H:%M:%S%z')" "$*" >>"$LOG"; }

mkdir -p "$STAGE"
rm -f "$STAGE"/*.bundle "$STAGE"/sync-out.tar.gz 2>/dev/null

remote_script=$(cat <<'REMOTE'
set -u
export PATH="/run/current-system/sw/bin:/etc/profiles/per-user/$USER/bin:$HOME/.local/bin:$PATH"
cd "$HOME/git/viewport" || exit 1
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
fetched=0; done_ids=""
for b in "$STAGE"/*.bundle; do
  [ -e "$b" ] || continue
  id=$(basename "$b" .bundle)
  if git worktree list | grep -q "/$id\b"; then
    git worktree remove --force ".worktrees/$id" >/dev/null 2>&1
  fi
  git branch -D "wt/$id" >/dev/null 2>&1
  if git fetch "$b" "wt/$id:wt/$id" >/dev/null 2>&1; then
    fetched=$((fetched + 1))
    done_ids="$done_ids $id"
  else
    log "fetch failed for $id"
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
log "fetched $fetched branch(es) from peer"
printf '%s\n' 'rm -f "$HOME/sync-out.tar.gz" "$HOME/sync-out"/*.bundle' | ssh "${SSH_OPTS[@]}" "$PEER" 'bash -s' >/dev/null 2>&1
rm -rf "$STAGE"
