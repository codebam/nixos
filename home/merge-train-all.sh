#!/usr/bin/env bash
# Sync finished branches from the desktop peer, then run the merge train.
# The timer and any manual batch should call this, never merge-train.sh alone,
# so desktop-side work lands without a manual transfer step.
set -uo pipefail
if [ -n "${MERGE_TRAIN_PEER:-}" ] && command -v hermes-sync-desktop-branches >/dev/null 2>&1; then
  hermes-sync-desktop-branches || true
fi

exec hermes-merge-train-core "$@"
