# Viewport fix-batch inputs

The deduplicated, file-disjoint fix bundles for `codebam/viewport`, ready to be
turned into Kanban cards on whichever host holds the batch board.

## Run it on the ephemeral compute host

```sh
cd /home/codebam/Documents/git/Viewport      # the repo the cards patch
python3 /etc/nixos/tools/viewport-batch/create_cards.py --dry-run   # plan only
python3 /etc/nixos/tools/viewport-batch/create_cards.py             # 60 cards
```

(`/etc/nixos` is the path to this flake checkout on the host: symlinked on
desktop/laptop/steamdeck, and on `nixos-server` it is the `~/nixos` checkout.)

- `bundles.json` — 44 parallel bundles / 167 findings, already split so no file
  appears in two bundles (no merge collisions) and never larger than one worker
  turn (largest bundle: 49 findings, chunked into 9 sequential parts at the
  default `--chunk 6`). Cards that exceed `--chunk` are pre-split into ordered
  parts linked with `--parent` so the board enforces the order.
- `decision-bundles.json` — 6 bundles / 18 findings carved out (legacy bundles
  #1, #12, #20, #33, #34, #39) whose findings contradict each other or need an
  operator trade-off. **Do not dispatch these to a worker.** They were already
  decided and implemented; `create_cards.py --decisions` creates them blocked
  with `--initial-status blocked` (refuses to run without the explicit flag),
  so the specs remain reproducible.
- Assignment: `--assignee fixer` (the edit-permitted specialist; `steward` is a
  read-only watcher and must never receive a code card), model pinned to
  `meta/muse-ember-1.1:free` on `openrouter`.
- `create_cards.py` flags: `--decisions`, `--dry-run`, `--show-body`,
  `--chunk N` (default 6), `--bundles PATH`, `--decisions-file PATH`.

## Regenerate / audit

```sh
# Requires local untracked findings.json and decision-specs.json in this dir:
python3 split_decisions.py --check   # decisions carved out, manifests current
python3 verify_bundles.py            # 8 invariants incl. citation resolution
```

Both checks fail immediately with `FileNotFoundError` if `findings.json` /
`decision-specs.json` are absent (they are not committed). `verify_bundles.py`
checks 8 invariants: 185 findings accounted once, no decision finding in the
batch, 0 shared files across parallel bundles, `pending_decisions` matches real
overlap, every decision has >=2 options with `does`/`trade-off` and required
fields, every evidence citation resolves to a real file + line range under
`/home/codebam/Documents/git/Viewport`, legacy bundles are exactly
`[1,12,20,33,34,39]`, and `decision-bundles.json` / `manifest.md` /
`design-decisions.md` are current.

`bundles.json`, `manifest.md`, and `design-decisions.md` carry generated
banners and must not be hand-edited (`manifest.md` is rendered by
`split_decisions.py` after `scripts/bundle-findings.py`; `design-decisions.md`
is rendered from `decision-specs.json` + `findings.json`).
