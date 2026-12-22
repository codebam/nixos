#!/usr/bin/env bash
# hermes-main-build: roll every flake input in flake.lock (and the pkgs/
# subflake lock, kept in sync with the root nixpkgs) to its upstream ref
# every four hours, committing and pushing the updated lockfiles only when
# something actually changed. No builds, no switch: `nix flake update` is
# fetch-only, and building on a schedule is exactly the cost being removed
# (verification happens on deliberate switches and in nixbot CI instead).
#
# Rev-pinned inputs (URLs carrying an explicit rev, e.g. lsfg-vk-flake and
# nixbot) stay pinned: `nix flake update` honours the declared URL and only
# moves floating refs (nixos-unstable, main, default branches).
#
# Safety invariants:
# - flock (file in a user-writable dir so the codebam unit can open it):
#   overlapping timer fires (or a manual run) never race the lock.
# - clean-tree + up-to-date checks before touching anything; a dirty or
#   diverged checkout aborts without changing state.
# - both locks are restored on any failure before the commit step, so a
#   half-rolled lock can never be committed by the next run.
# - push failure is non-fatal (the commit still lands locally and the next
#   run retries from a clean, ahead-by-N tree) but is reported loudly.
# - push goes over HTTPS with gh credentials (GIT_TERMINAL_PROMPT=0):
#   system units have no ssh-agent, and the repo remote is https. The
#   codebam deploy key still works as a fallback if gh is logged out.
set -euo pipefail

flake_dir=${HERMES_MAIN_FLAKE_DIR:-/home/codebam/nixos}
cd "$flake_dir"

exec 9>/tmp/hermes-main-build.lock
flock -n 9 || { echo "hermes-main-build: another run holds the lock; skipping" >&2; exit 0; }

git fetch --quiet origin
if [ -n "$(git status --porcelain)" ]; then
  echo "hermes-main-build: checkout is dirty; refusing to roll the locks" >&2
  exit 1
fi
git merge-base --is-ancestor origin/master HEAD \
  || { echo "hermes-main-build: HEAD diverged from origin/master; refusing" >&2; exit 1; }

cp flake.lock /tmp/hermes-main-flake.lock.bak
cp pkgs/flake.lock /tmp/hermes-main-pkgs-flake.lock.bak
restore() {
  cp /tmp/hermes-main-flake.lock.bak flake.lock
  cp /tmp/hermes-main-pkgs-flake.lock.bak pkgs/flake.lock
}
trap restore ERR

# All floating inputs in one fetch-only update (rev-pinned URLs stay put).
nix flake update
# pkgs/ is a second flake with its own lock; root's lock-sync check
# requires both to name the same nixpkgs revision.
nix flake update --flake "$flake_dir/pkgs" --reference-lock-file "$flake_dir/flake.lock"

if git diff --quiet -- flake.lock pkgs/flake.lock; then
  trap - ERR
  rm -f /tmp/hermes-main-flake.lock.bak /tmp/hermes-main-pkgs-flake.lock.bak
  echo "hermes-main-build: all flake inputs already current (no upstream movement)"
  exit 0
fi

changed=$(python3 - <<'PY'
import json
old = json.load(open('/tmp/hermes-main-flake.lock.bak'))
new = json.load(open('flake.lock'))
o, n = old['nodes'], new['nodes']
names = []
for k in sorted(set(o) | set(n)):
    if k == 'root':
        continue
    orv = (o.get(k, {}).get('locked') or {}).get('rev', '')
    nrv = (n.get(k, {}).get('locked') or {}).get('rev', '')
    if orv != nrv:
        names.append(f"{k} {orv[:10]}->{nrv[:10]}")
print('\n'.join(names) if names else 'inputs updated')
PY
)

trap - ERR
rm -f /tmp/hermes-main-flake.lock.bak /tmp/hermes-main-pkgs-flake.lock.bak
git add -- flake.lock pkgs/flake.lock
git commit --no-verify -m "flake: roll flake.lock inputs (4-hourly)

${changed}

Lock-only roll by hermes-main-build (every 4 hours); no build gate and
the running system is unchanged until the next deliberate switch." \
  || { echo "hermes-main-build: commit failed" >&2; exit 1; }
if ! GIT_TERMINAL_PROMPT=0 git push origin HEAD \
   && ! GIT_SSH_COMMAND="ssh -i /home/codebam/.ssh/id_ed25519 -o IdentitiesOnly=yes" git push origin HEAD; then
  echo "hermes-main-build: PUSH FAILED (lock commit is local-only; next run retries)" >&2
  exit 1
fi
echo "hermes-main-build: rolled flake.lock inputs and pushed (not switched):"
printf '%s\n' "$changed"
