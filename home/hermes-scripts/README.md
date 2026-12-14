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

## Host rule: desktop owns scheduling + Telegram

`fix-balancer-7030`, `nightly-cycle`, `nightly-merge-watch` and
`autonomy-watch` are **desktop-only** (`nixos-desktop` is the durable
merge/cron/Telegram host) and refuse to run on any other hostname.
Never recreate them on the ephemeral `nixos-server`: its local `wt/`
queue is empty while a batch is in flight (finished branches live on
the desktop merge train), so `nightly-cycle` would launch a rival
28-area round on shared API quota, `fix-balancer` would file fix tasks
against the ephemeral host's own board, and `nightly-merge-watch`
would bump the `/etc/nixos` flake pin prematurely. The ephemeral host
likewise mounts no Telegram bot token and runs no cloudflared tunnel
(`server/configuration/sops.nix`), so it can never take Telegram
delivery mid-batch; polling runs on the desktop gateway only. The
gate is the explicit `services.hermes.role` option
(`modules/system/hermes-role.nix`, default `compute`), not the
hostname — `nixos-server` names both the ephemeral box and the legacy
server. A batch host cannot receive chat messages; it is steered by
Kanban card comments only. The `/etc/hermes-role` marker that option
writes is what the script guards read at runtime. Only
the host-local safety crons `worker-fallback` and `disk-guard` may be
recreated on the ephemeral host (see below).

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
home-manager activation (the four desktop-owned ones refuse to run on
any other hostname; see "Host rule" above). Cron entries are Hermes
runtime state (not `config.yaml`). On the ephemeral host recreate
**only** the host-local safety crons — never the desktop-owned four —
and expect no Telegram delivery there (no bot token is mounted):

```sh
# on the ephemeral host, once per entry:
hermes cron create --name disk-guard --no-agent --script disk-guard.py --deliver telegram '10m'
hermes cron create --name worker-fallback --no-agent --script worker-fallback.py --deliver telegram '5m'
hermes cron list   # only these two; no fix-balancer / nightly-* / autonomy-watch
```

On `nixos-desktop` all six jobs in the table at the top exist and stay
the sole scheduling fleet.

Plus: the `viewport` kanban board created on the host, the repo
checkout at the canonical path above, and no tripped
model-fallback flag in the image. See section 6a of
`docs/hetzner-ephemeral-server.md` for the full provisioning context.
