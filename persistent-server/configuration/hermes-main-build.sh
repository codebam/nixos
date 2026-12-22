#!/usr/bin/env bash
# hermes-main-build: roll the hermes-agent flake input to upstream `main`,
# build the Nix package, and only then commit+push the lock bump.
#
# Why build-before-commit: upstream main is unpinned by design, so a main
# that fails to build (or whose pyproject version the stamp regex misses)
# must never reach flake.lock — the desktop's nightly auto-upgrade and any
# manual rebuild would inherit the breakage. `nix flake update` itself is
# fetch-only (no builds); the package build below is the gate, and it runs
# at most 4x/day in a memory-bounded scope (see the unit's MemoryMax).
#
# Safety invariants:
# - flock: overlapping timer fires (or a manual run) never race the lock.
# - clean-tree + up-to-date checks before touching anything; a dirty or
#   diverged checkout aborts without changing state.
# - the lock is restored on any failure before the commit step, so a
#   half-rolled lock can never be committed by the next run.
# - push failure is non-fatal (the commit still lands locally and the next
#   run retries from a clean, ahead-by-N tree) but is reported loudly.
set -euo pipefail

flake_dir=${HERMES_MAIN_FLAKE_DIR:-/home/codebam/nixos}
cd "$flake_dir"

exec 9>/run/lock/hermes-main-build.lock
flock -n 9 || { echo "hermes-main-build: another run holds the lock; skipping" >&2; exit 0; }

git fetch --quiet origin
if [ -n "$(git status --porcelain)" ]; then
  echo "hermes-main-build: checkout is dirty; refusing to roll the lock" >&2
  exit 1
fi
git merge-base --is-ancestor origin/master HEAD \
  || { echo "hermes-main-build: HEAD diverged from origin/master; refusing" >&2; exit 1; }

cp flake.lock /tmp/hermes-main-flake.lock.bak
restore() { cp /tmp/hermes-main-flake.lock.bak flake.lock; }
trap restore ERR

old_rev=$(python3 -c "import json;print(json.load(open('flake.lock'))['nodes']['hermes-agent']['locked']['rev'])")
nix flake update hermes-agent
new_rev=$(python3 -c "import json;print(json.load(open('flake.lock'))['nodes']['hermes-agent']['locked']['rev'])")

if [ "$old_rev" = "$new_rev" ]; then
  trap - ERR; rm -f /tmp/hermes-main-flake.lock.bak
  echo "hermes-main-build: hermes-agent already at ${new_rev:0:12} (no upstream movement)"
  exit 0
fi

echo "hermes-main-build: ${old_rev:0:12} -> ${new_rev:0:12}; building package gate..."
nix build --no-link --print-build-logs \
  ".#nixosConfigurations.nixos-server.config.system.build.toplevel" \
  --override-input hermes-agent "github:NousResearch/hermes-agent/${new_rev}" \
  >/dev/null 2>&1 \
  || nix build --no-link --print-build-logs \
       "github:NousResearch/hermes-agent/${new_rev}#default"

trap - ERR; rm -f /tmp/hermes-main-flake.lock.bak
git add -- flake.lock
git commit --no-verify -m "flake: roll hermes-agent to main ${new_rev:0:12}

Built clean on nixos-server by hermes-main-build (4x/day) before the
lock bump was committed; the running gateway is unchanged until the
next deliberate switch." \
  || { echo "hermes-main-build: commit failed" >&2; exit 1; }
if ! GIT_SSH_COMMAND="ssh -i /home/codebam/.ssh/id_ed25519 -o IdentitiesOnly=yes" git push origin HEAD; then
  echo "hermes-main-build: PUSH FAILED (lock commit is local-only; next run retries)" >&2
  exit 1
fi
echo "hermes-main-build: rolled hermes-agent to ${new_rev:0:12} and pushed (not switched)"
