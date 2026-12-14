# Hermes cron scripts (Viewport fleet)

Declarative copies of the Hermes cron scripts that run the Viewport
autonomy loop. `home/hermes.nix` symlinks them into
`~/.hermes/scripts/<name>` on both hosts (desktop + server) via the
`hermesAgentSetup` activation (`ln -sfn`, same pattern as the
nix-managed plugins), so a freshly provisioned host gets them from
the flake — no imperative rsync of script files.

| Script | Cron job | Schedule | Deliver | Role |
|---|---|---|---|---|
| `fix-balancer.py` | `fix-balancer-7030` | every 20m | telegram | Analysis FINDINGS → fix tasks on the local `viewport` board |
| `nightly-cycle.py` | `nightly-cycle` | every 30m | telegram | Launch the next 28-area analysis round when the merge queue is drained |
| `nightly-merge-watch.py` | `nightly-merge-watch` | every 30m | telegram | Bump the viewport flake pin when the queue drains; build the desktop package |
| `autonomy-watch.py` | `autonomy-watch` | every 20m | telegram | Resume paused crons, quota/hard-failure scan, blocked-card triage |
| `disk-guard.py` | `disk-guard` | every 10m | telegram | Reclaim build state when root usage exceeds 92% |
| `worker-fallback.py` | `worker-fallback` | every 5m | telegram | Step rate-limited kanban cards down the model fallback chain; trip the exhaustion flag |
| `model-policy.py` | — (imported) | — | — | Shared Ember/DeepSeek policy helpers loaded by the scripts above |

All cron jobs are `--no-agent --script <name>`. Note the one delivery
change from the original server fleet: `fix-balancer-7030` was
`deliver=origin` on nixos-server; on nixos-desktop it is
`deliver=telegram` like the other five (the staged recreation chose
telegram; an `origin` local session is not a useful target on the
desktop). Everything else matches the server definitions, which are
preserved verbatim in `~/.hermes/scripts/server-cron-jobs.json` on
nixos-desktop.

## Canonical assumptions (no per-host branches)

- Repo checkout: `~/Documents/git/Viewport` on every host. Scripts
  hardcode it and fail loudly if it is missing — provision the
  checkout there (a `~/git/viewport` compatibility symlink may exist
  for other tooling, but these scripts do not use it).
- Board slug: `viewport` on every host (local board DB at
  `~/.hermes/kanban/boards/viewport/kanban.db`). The legacy desktop
  `viewport-desktop` board is drained/archived and is not read by
  these scripts.
- Model-fallback flag: `~/.hermes/cache/scratch/model-fallback.state`
  is per-host runtime state with a 6h TTL. A fresh host correctly
  starts without it; never snapshot a tripped flag into an image.

## What an ephemeral host still needs (imperative, per provision)

Scripts are no longer on this list — they arrive with the
home-manager activation. Cron entries are Hermes runtime state (not
`config.yaml`), so recreate them after provisioning and verify:

```sh
hermes cron create --name fix-balancer-7030 --no-agent --script fix-balancer.py --deliver telegram '20m'
hermes cron create --name nightly-cycle --no-agent --script nightly-cycle.py --deliver telegram '30m'
hermes cron create --name nightly-merge-watch --no-agent --script nightly-merge-watch.py --deliver telegram '30m'
hermes cron create --name autonomy-watch --no-agent --script autonomy-watch.py --deliver telegram '20m'
hermes cron create --name disk-guard --no-agent --script disk-guard.py --deliver telegram '10m'
hermes cron create --name worker-fallback --no-agent --script worker-fallback.py --deliver telegram '5m'
hermes cron list   # all six active, right scripts
```

Plus: the `viewport` kanban board created on the host, the repo
checkout at the canonical path above, and no tripped
model-fallback flag in the image. See section 6a of
`docs/hetzner-ephemeral-server.md` for the full provisioning context.
