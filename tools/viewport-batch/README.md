# Viewport fix-batch inputs

The deduplicated, file-disjoint fix bundles for `codebam/viewport`, ready to be
turned into Kanban cards on whichever host holds the batch board.

## Run it on the ephemeral compute host

```sh
cd /home/codebam/Documents/git/Viewport      # the repo the cards patch
python3 /etc/nixos/tools/viewport-batch/create_cards.py --dry-run   # plan only
python3 /etc/nixos/tools/viewport-batch/create_cards.py             # 60 cards
```

- `bundles.json` — 44 parallel bundles / 167 findings, already split so no file
  appears in two bundles (no merge collisions) and never larger than one worker
  turn. Bundles that would exceed a turn are pre-split into ordered parts; the
  parts are linked as parent→child so the board enforces the order.
- `decision-bundles.json` — 6 bundles whose findings contradict each other or
  need an operator trade-off. **Do not dispatch these to a worker.** They were
  already decided and implemented; `create_cards.py --decisions` is kept only so
  the specs remain reproducible, and it refuses to run without the explicit flag.
- Assignment: `--assignee fixer` (the edit-permitted specialist; `steward` is a
  read-only watcher and must never receive a code card), model pinned to
  `meta/muse-ember-1.1:free` on `openrouter`.

## Regenerate / audit

```sh
# Requires local untracked findings.json and decision-specs.json in this dir:
python3 split_decisions.py --check   # decisions carved out, manifests current
python3 verify_bundles.py            # 8 invariants incl. citation resolution
```
