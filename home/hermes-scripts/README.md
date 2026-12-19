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
| `kanban-survival.py` | — (runbook, §7) | — | — | Export/import unfinished `viewport` cards across ephemeral-host teardown (see below) |

## Archiver profile cron script

`vault-intake-pending.py` is **not** a default-profile cron script: it is
installed by `cronScripts` in `home/hermes-profiles.nix` into
`~/.hermes/profiles/archiver/scripts/`. It is the `--monitor-script` source for
the `obsidian-intake` cron in the archiver profile (every 15m, deliver
`bot-chat:default` so `NEEDS_INPUT` reaches the interactive default agent),
which the manager creates as runtime state after the switch. The manager's
runtime cron must pass `--interpreter /etc/profiles/per-user/codebam/bin/python3`
for this `.py` monitor under the Nix-packaged Hermes (the store PM venv is
absent), per `docs/obsidian-livesync.md`. It prints
`pending: none` or one sorted `<filename> <first16 sha256>` line per pending
capture directly under `~/Documents/notes/Intake/` (skipping `README.md`,
hidden files, subdirectories such as `Processed/`, and non
`.md`/`.markdown`/`.txt` files). See `docs/obsidian-livesync.md`.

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
  per-host board is drained/archived and is not read by
  these scripts.
- Model-fallback flag: `~/.hermes/cache/scratch/model-fallback.state`
  is per-host runtime state with a 6h TTL. A fresh host correctly
  starts without it; never snapshot a tripped flag into an image.

## cx43 restock watch (nixos-server)

`check-cx43.sh` backs the `cx43-availability` Hermes cron on `nixos-server`
(`0 9,21 * * *`, `--no-agent --script check-cx43.sh --deliver telegram`,
`--no-wrap-response`). It queries
`GET https://api.hetzner.cloud/v1/server_types?name=cx43` with the
`hcloud-token` sops secret (`/run/secrets/hcloud-token`, mounted for codebam
by `persistent-server/configuration/sops.nix`) and prints one line naming the
available locations once any reports `available: true`; while every location
reports false the script prints nothing and the silent stdout suppresses
delivery. A missing token or API error exits non-zero so the cron failure
notice surfaces. The cron entry is runtime state; create it with:

```sh
hermes cron create --name cx43-availability --no-agent --script check-cx43.sh \
  --deliver telegram --no-wrap-response '0 9,21 * * *'
```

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
`docs/vultr-ephemeral-server.md` for the full ephemeral provisioning context.

## Kanban survival: unfinished cards across host teardown

`kanban-survival.py` is **not** a cron entry. It is the explicit,
runbook-driven round trip that keeps unfinished cards when the ephemeral
compute host is destroyed (§7 of the runbook calls export before teardown;
there is deliberately no `ExecStop` hook that could fail silently). The
desktop's `viewport` board is the long-lived source of truth; the compute
host only ever exports, the desktop only ever imports (enforced via
`/etc/hermes-role` when the marker is present; `--force` overrides).

Decisions, and why:

- **Format**: `hermes kanban boards export|import` exists upstream but is
  whole-board only — import always lands as a *new* board (slug
  auto-suffixed on collision), never merges into the existing desktop
  `viewport`, so re-importing would mint `viewport-2` instead of being a
  no-op, and it ships `kanban.db` as the interchange. So this script dumps
  a JSON envelope (`format: hermes-kanban-unfinished`, v1) of the portable
  `tasks` columns (id, title, body, assignee, status, priority, parents,
  idempotency_key, created_at, and the other portable dispatch fields) plus
  the `task_links` edges. Export reads a consistent snapshot via SQLite's
  backup API (the live DB is WAL) and writes atomically; no SQLite file is
  the interchange format. Comments, events, runs, logs and attachments do
  not travel — the card and its dependency graph do.
- **Idempotence**: import is keyed by task id. An existing card is skipped,
  never overwritten, and a card already `done`/`archived` on the desktop is
  never reopened; a live card with the same `idempotency_key` under a
  different id is skipped too. Re-importing the same file twice is a no-op
  (asserted by `test-kanban-survival.py`).
- **Status mapping**: `running` on the compute host becomes `ready` after
  import — the worker process is gone with the host. `todo` behind parents
  that survive stays `todo`; `todo` whose listed parents are all terminal
  or absent (finished on the source, hence not exported) becomes `ready`;
  `ready` with a surviving unfinished parent is demoted to `todo`.
  `blocked`/`review`/`scheduled`/`triage` keep their status. Terminal
  statuses in the file are refused (skipped), never imported.
- **Machine-local state** never travels: claims, PIDs, heartbeats, session
  ids, project links and workspace paths are dropped. `dir`/`worktree`
  cards that would be dispatchable on the desktop are parked in `triage`
  (mirroring upstream board import) until a human repoints their workspace;
  their assignee, body and parents are preserved.
- **Transfer**: over the tailnet with `scp`, never through git (the export
  contains full card bodies). Import runs on the desktop against its
  existing `viewport` board; the script refuses a DB without the
  `tasks`/`task_links` schema rather than inventing one.

Test: `python3 home/hermes-scripts/test-kanban-survival.py` (synthetic
done/ready/blocked/scheduled/running/worktree cards plus a parent edge;
also run against a snapshot of the real board schema during development).
