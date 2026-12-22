# Hermes cron scripts (Viewport fleet)

Declarative copies of the Hermes cron scripts that run the Viewport
autonomy loop. `home/hermes.nix` copies all nine files into
`~/.hermes/scripts/<name>` on `nixos-desktop`, persistent `nixos-server`, and
`nixos-server-ephemeral` via `hermesAgentSetup` (`rm -f` then
`install -m 0600` for `worker-contract.md`, `install -m 0700` for the `.py`
scripts; Hermes cron rejects symlinks pointing into `/nix/store`). The list is
`hermesCronScripts` in `home/hermes.nix`: the eight `.py` scripts below plus
`worker-contract.md`.

| Script | Cron job | Expected schedule (runtime cron) | Deliver | Role |
|---|---|---|---|---|
| `fix-balancer.py` | `fix-balancer-7030` | every 20m | telegram* | Analysis FINDINGS → fix tasks (bundled per severity) on the local `viewport` board, assignee `fixer`, model pinned from `model-policy.py`; prints one summary line per run |
| `nightly-cycle.py` | `nightly-cycle` | every 30m | telegram* | Launch the next 28-area analysis round (assignee `steward`) when the merge queue is drained and no analyses/fixes are open; auto-unblock blocked conflict cards; prints only when a round launches |
| `nightly-merge-watch.py` | `nightly-merge-watch` | every 30m | telegram* | Bump the viewport flake pin when the queue drains and build only the desktop viewport package; resume `nightly-cycle`; prints only the drained/built report |
| `autonomy-watch.py` | `autonomy-watch` | every 20m | telegram* | Resume paused crons (`fix-balancer-7030` always; `nightly-cycle`/`nightly-merge-watch` when `SPLIT_OFF` is absent), quota/hard-failure scan, auto-unblock bounce-orphan/conflict escalations, alert remaining blocked cards; prints only alerts |
| `disk-guard.py` | `disk-guard` | every 10m | telegram* | Silent on stdout while root usage ≤ 92%; above 92% reclaim disposable build state and print one alert line. No role gate (safe on any host) |
| `worker-fallback.py` | `worker-fallback` | every 5m | telegram* | Step rate-limited open cards one step down the chain (`deepseek-flash`/`deepseek` → `deepseek/deepseek-v4-flash-latest`/`nano-gpt`); trip the 6h exhaustion flag at ≥ 3 hits in 30m; silent unless it acts. No role gate (safe on any host) |
| `model-policy.py` | — (imported via `importlib`) | — | — | Shared policy constants: primary `provider="deepseek"`, `model="deepseek-flash"` (`DEEPSEEK = ("deepseek-flash", "deepseek")`); fallback `provider="nano-gpt"`, `model="deepseek/deepseek-v4-flash-latest"` (`NANOGPT`/`FALLBACK`/`EMBER`) when `~/.hermes/cache/scratch/model-fallback.state` is fresh (< 21600s = 6h). Imported by `fix-balancer.py`, `nightly-cycle.py`, `autonomy-watch.py`, `worker-fallback.py` |
| `kanban-survival.py` | — (runbook) | — | — | Export/import unfinished `viewport` cards across ephemeral-host teardown — see [Ephemeral Vultr runbook §7](../../docs/vultr-ephemeral-server.md#7-teardown-and-kanban-survival) and "Kanban survival" below |
| `worker-contract.md` | — (template) | — | — | Shared worker branch-publish + follow-up model rule rendered into fix cards (`fix-balancer.py`, `@BRANCH@` → `wt/$HERMES_KANBAN_TASK`) and merge-conflict escalation cards (`home/merge-train.sh`, `@BRANCH@` → `wt/<task-id>`) |

\* Telegram delivery requires `services.hermes.telegramGateway = true`, which is
set only on persistent `nixos-server`. Desktop is `telegramGateway = false` and
ephemeral mounts no bot token, so a job targeting `telegram` there still runs
(`--no-agent` jobs skip delivery preflight) but its output is recorded
undelivered (`not_configured`/failed). Use `--deliver local` or
`--deliver bot-chat:default` on Telegram-less hosts.

## Archiver profile cron script

`vault-intake-pending.py` is **not** a default-profile cron script: it is
installed by `cronScripts` in `home/hermes-profiles.nix` (copy, not symlink —
`install -m 0700` with the store-hash prefix stripped) into
`~/.hermes/profiles/archiver/scripts/`. It is the `--monitor-script` source for
the `obsidian-intake` cron in the archiver profile (every 1m fallback poll +
instant inotify watcher in `home/vault-intake-watch.nix`, deliver
`bot-chat:default` so `NEEDS_INPUT` reaches the interactive default agent).
The manager creates that cron as runtime state after the switch; under the
Nix-packaged Hermes pass
`--interpreter /etc/profiles/per-user/codebam/bin/python3` for this `.py`
monitor (the store package's PM venv Python is absent). The monitor prints
`pending: none` or one sorted `<filename> <first16 sha256>` line per pending
capture directly under `~/Documents/notes/Intake/` (skipping `README.md`,
hidden files, non-files such as subdirectories and symlinks, and files whose
suffix is not `.md`/`.markdown`/`.txt`). See
[docs/obsidian-livesync.md](../../docs/obsidian-livesync.md).

## Host rule: desktop owns scheduling; persistent `nixos-server` owns Telegram

`fix-balancer-7030`, `nightly-cycle`, `nightly-merge-watch`, and
`autonomy-watch` are **desktop-only**: their `_messaging_host()` allows them
only when `/etc/hermes-role` reads `messaging` (falling back to hostname
`nixos-desktop` only when the marker is absent), and `services.hermes.role =
"messaging"` is set only on `nixos-desktop`. Both servers are `role =
"compute"` (`nixos-server` persistent Hetzner cx53, `nixos-server-ephemeral`
Vultr), so their `/etc/hermes-role` reads `compute` and the four refuse to
run there. Never recreate them on either server.

Telegram is **webhook**-based and runs on **persistent `nixos-server` only**:
`services.hermes.telegramGateway = true` mounts the bot token/webhook secret
and Cloudflare Tunnel `webhook.codebam.ca -> 127.0.0.1:8443`; the webapp is
tailnet-only on every host. `nixos-desktop` is `telegramGateway = false`
(role `messaging` for scheduling/merge-train only, no bot token or
`TELEGRAM_*` env); `nixos-server-ephemeral` mounts no Telegram token and runs
no cloudflared tunnel. On hosts without `telegramGateway`, a cron targeting
`telegram` cannot deliver Telegram output (recorded undelivered); recreate
runtime crons with `--deliver local` or `--deliver bot-chat:default`. Only the
host-local safety crons `worker-fallback` and `disk-guard` may run on
`nixos-server-ephemeral` (neither script has a role gate).

All cron jobs are `--no-agent --script <name>` (stdout is delivered verbatim;
empty stdout is silent). Cron definitions themselves stay runtime state inside
each host's Hermes home; the schedules above are the expected runtime values
(they match the scripts' docstrings where stated; `fix-balancer-7030`'s 20m is
from its runtime cron and `autonomy-watch`'s 20m docstring).

## Canonical assumptions (no per-host branches)

- Repo checkout: `~/Documents/git/Viewport` (`/home/codebam/Documents/git/Viewport`)
  on every host. Scripts hardcode it and fail loudly if it is missing —
  provision the checkout there.
- Board slug: `viewport` on every host (local board DB at
  `~/.hermes/kanban/boards/viewport/kanban.db`; `kanban-survival.py` honours
  `HERMES_KANBAN_HOME` when set). The legacy per-host board is drained/archived
  and is not read by these scripts.
- Model-fallback flag: `~/.hermes/cache/scratch/model-fallback.state` is
  per-host runtime state with a 6h (21600s) TTL. A fresh host correctly starts
  without it; never snapshot a tripped flag into an image.

## What an ephemeral host still needs (imperative, per provision)

Scripts are no longer on this list — they arrive with the home-manager
activation (`hermesAgentSetup` copies them to `~/.hermes/scripts/`). The four
desktop-owned scripts refuse unless `/etc/hermes-role` reads `messaging`
(see "Host rule" above). Cron entries are Hermes runtime state (not
`config.yaml`). On the ephemeral host recreate **only** the host-local safety
crons — never the desktop-owned four — with a local delivery target (there is
no bot token or tunnel on this host):

```sh
# on the ephemeral host, once per entry:
hermes cron create --name disk-guard --no-agent --script disk-guard.py --deliver bot-chat:default '10m'
hermes cron create --name worker-fallback --no-agent --script worker-fallback.py --deliver bot-chat:default '5m'
hermes cron list   # only these two; no fix-balancer / nightly-* / autonomy-watch
```

(`--deliver local` is the quieter option — valid, suppresses delivery while run
state stays visible in `hermes cron list`. Neither target reaches Telegram.)
Never create them with `telegram` as the delivery target on this host.

On `nixos-desktop` the six jobs in the table exist as runtime cron entries and
stay the sole scheduling fleet; because desktop is also
`telegramGateway = false`, their runtime delivery target must be local
(`local` or `bot-chat:default`) for output to be delivered (the `telegram*`
column reflects the original server fleet's target).

Plus: the `viewport` kanban board created on the host, the repo checkout at the
canonical path above, and no tripped model-fallback flag in the image. See
[Ephemeral host provisioning context](../../docs/vultr-ephemeral-server.md#6a-what-an-ephemeral-host-still-needs)
for the full ephemeral provisioning context.

## Kanban survival: unfinished cards across host teardown

`kanban-survival.py` is **not** a cron entry. It is the explicit,
runbook-driven round trip that keeps unfinished cards when the ephemeral
compute host is destroyed ([§7 of the runbook](../../docs/vultr-ephemeral-server.md#7-teardown-and-kanban-survival)
calls export before teardown; there is deliberately no `ExecStop` hook that
could fail silently). The desktop's `viewport` board is the long-lived source
of truth; the compute host only ever exports, the desktop only ever imports
(enforced via `/etc/hermes-role`: `compute` hosts may export, `messaging`
hosts may import; a missing marker warns and proceeds; `--force` overrides).
CLI synopsis:

```sh
kanban-survival.py export [--board viewport] [--db PATH] [--force] -o FILE
kanban-survival.py import [--board viewport] [--db PATH] [--force] [--dry-run] FILE
```

`export` requires `-o/--output` (it does not write to stdout), `--board`
defaults to `viewport`, and `import` takes `[--dry-run] FILE`.

Decisions, and why:

- **Format**: `hermes kanban boards export|import` exists upstream but is
  whole-board only — import always lands as a *new* board (slug auto-suffixed
  on collision), never merges into the existing desktop `viewport`, so
  re-importing would mint `viewport-2` instead of being a no-op, and it ships
  `kanban.db` as the interchange. This script dumps a JSON envelope
  (`format: hermes-kanban-unfinished`, `format_version: 1`) of the portable
  `tasks` columns (`PORTABLE_COLUMNS`) plus the `task_links` edges. Export
  reads a consistent snapshot via SQLite's backup API (the live DB is WAL) and
  writes atomically; no SQLite file is the interchange format. Source comments,
  events, runs, logs and attachments do not travel (import writes one
  `imported` event row when the target has `task_events`) — the card, its
  metadata, and its dependency graph do.
- **Idempotence**: import is keyed by task id. An existing card is skipped,
  never overwritten, and a card already `done`/`archived` on the desktop is
  never reopened; a non-archived card (any status other than `archived`,
  including `done`) with the same `idempotency_key` under a different id is
  skipped too. Re-importing the same file twice is a no-op (asserted by
  `test-kanban-survival.py`).
- **Status mapping**: `running` on the compute host becomes `ready` after
  import — the worker process is gone with the host. `todo` behind parents that
  survive stays `todo`; a `todo` whose listed parents are all terminal or absent
  on the target becomes `ready` (only when it lists at least one parent;
  parentless `todo` cards stay `todo`); a `ready` card with any surviving
  non-terminal parent is demoted to `todo`. `blocked`/`review`/`scheduled`/
  `triage` keep their status. Terminal statuses in the file are refused
  (skipped), never imported; an unknown status is coerced to `ready`.
- **Machine-local state** never travels: claims, PIDs, heartbeats, session ids,
  project links, `result`, `last_failure_error`, failure counters, `branch_name`
  and workspace paths are dropped. `dir`/`worktree` cards in a dispatchable
  status (`ready`, `running`→`ready`, `todo`, `scheduled`) are parked in
  `triage` (mirroring upstream board import) and skip parent promotion until a
  human repoints their workspace; their assignee, body and parents are
  preserved.
- **Transfer**: over the tailnet with `scp`, never through git (the export
  contains full card bodies). Import runs on the desktop against its existing
  `viewport` board; the script refuses a DB without the `tasks`/`task_links`
  schema rather than inventing one, and only adds `task_links` edges whose
  parent exists on the target.

Test: `PYTHONDONTWRITEBYTECODE=1 python3 home/hermes-scripts/test-kanban-survival.py`
(synthetic done/ready/blocked/scheduled/running/worktree cards plus a parent
edge in a tempdir; also run against a snapshot of the real board schema during
development).
