# Ephemeral Vultr nixos-server-ephemeral (nixos-anywhere, no snapshot)

## 1. Overview

`nixos-server-ephemeral` is an on-demand compute host spun up on **Vultr**
directly with **`nixos-anywhere`** — no custom images or snapshots. Every
session creates a fresh VM, installs the flake directly over SSH, joins the
tailnet with an ephemeral key, runs work, exports unfinished Kanban cards back
to the desktop, and deletes the instance.

Persistent state (CouchDB/LiveSync, Telegram gateway, `/srv/git`, R2 backups)
lives on the persistent Hetzner host `nixos-server` (see
[`docs/nixos-server-persistent.md`](nixos-server-persistent.md)).

| Component | Where it lives |
| --- | --- |
| Flake output | `nixosConfigurations.nixos-server-ephemeral` (`flake.nix:369-400`) |
| Disk layout (`/dev/vda`, hybrid GPT) | `server/configuration/disko.nix` |
| Boot loader (hybrid GRUB for SeaBIOS + UEFI) | `server/configuration/boot.nix` |
| Tailnet auto-join (`tailscale-join`) | `server/configuration/tailscale.nix` |
| Secrets & deploy key | `server/configuration/sops.nix` + `.sops.yaml` |
| Desktop CLI wrappers | `vultr-cli`, `nixos-anywhere`, `tailscale-prune-nixos-server` (`desktop/home.nix`) |

## 2. Prerequisites (one-time)

1. **`vultr-api-key`** in `secrets/secrets.yaml` (mounted on `nixos-desktop` via
   `desktop/configuration/sops.nix`). `vultr-cli` and
   `tailscale-prune-nixos-server` read it at runtime — nothing is stored in
   `~/.vultr-cli.yaml`.
2. **Tailscale OAuth client** (`tailscale-oauth-client-id` +
   `tailscale-oauth-client-secret` in `secrets/secrets.yaml`) with `auth_keys`
   scope for `tag:server`.
3. **Age identity** pre-enrolled in `.sops.yaml` (currently the
   `hetzner-server-pq` recipient works for both `secrets/secrets.yaml` and
   `secrets/viewport-deploy-key.yaml`; rename/rotate whenever convenient). Keep
   the private key file at e.g. `~/.config/sops/age/vultr-ephemeral.txt`
   (`chmod 0600`).
4. **Plain Ed25519 SSH key** registered in Vultr (cloud APIs reject ML-DSA
   keys) for the temporary Debian/Ubuntu bootstrap OS before `nixos-anywhere`
   replaces it. `server/configuration/users.nix:38` still authorizes
   `codebam@nixos-desktop (bootstrap)`, so after install `codebam` can log in
   with that key or the fleet ML-DSA/fido keys; `root` has no
   `authorizedKeys` and `PermitRootLogin = "no"`.

## 3. Spin up (no snapshot)

Run from `nixos-desktop`:

```bash
# 1. Clear any stale ephemeral tailnet device (fails closed if a live Vultr
#    instance labeled nixos-server-ephemeral still exists).
tailscale-prune-nixos-server

# 2. Pick a region, plan, and Debian minimal OS id:
vultr-cli regions list
vultr-cli plans list
vultr-cli os list | grep -i debian
vultr-cli ssh-key list

# 3. Create the instance labeled nixos-server-ephemeral:
vultr-cli instance create \
  --region <REGION> \
  --plan <PLAN> \
  --os <OS_ID> \
  --label nixos-server-ephemeral \
  --hostname nixos-server-ephemeral \
  --ssh-keys <SSH_KEY_ID>

# Grab its public IPv4 (wait until status=active, power_status=running):
vultr-cli instance list
```

Prepare the extra files containing the pre-enrolled sops age identity so first
boot decrypts secrets and joins Tailscale immediately (public `:22` stays
closed in the installed config):

```bash
extra="$(mktemp -d)"
trap 'rm -rf "$extra"' EXIT
install -d -m 0700 "$extra/var/lib/sops-nix"
install -m 0600 ~/.config/sops/age/vultr-ephemeral.txt "$extra/var/lib/sops-nix/key.txt"

nixos-anywhere \
  --flake .#nixos-server-ephemeral \
  --build-on local \
  --no-substitute-on-destination \
  --extra-files "$extra" \
  -i ~/.ssh/id_ed25519 \
  root@<VULTR_IPV4>
```

> **Note:** Check the target disk device before wiping if you pick an exotic
> Vultr plan (`ssh root@<VULTR_IPV4> lsblk`); standard KVM plans expose the
> root disk as `/dev/vda`.

## 4. Verify

On first boot `tailscale-join` mints an ephemeral `tag:server` key and joins as
`nixos-server-ephemeral` (public `:22` is closed):

```bash
ssh codebam@nixos-server-ephemeral.tail7d7a2.ts.net
systemctl status tailscale-join sops-install-secrets nix-serve
```

`nix-serve` is enabled on this host because `server/configuration/default.nix`
imports `./nix-serve.nix`.

## 5. Sizing notes

`server/configuration/nix.nix` defaults to `max-jobs = 2; cores = 4` so
mid-size plans do not OOM during LLVM builds; GC bounds are `min-free = 5 GiB`
/ `max-free = 10 GiB`.

The ephemeral Hermes caps (`home/hermes.nix:34-73`, the other-server branch of
`isServer`) are:

| setting | ephemeral `nixos-server-ephemeral` |
| --- | --- |
| `TERMINAL_LOCAL_MEMORY_MAX_MB` | `4096` |
| `CARGO_BUILD_JOBS` | `12` |
| Bubblewrap plugin `memory_mb` | `4096` |
| `kanban.max_in_progress` | `24` (`computeHostWorkerCeiling`) |
| `kanban.max_in_progress_per_profile` | `12` |
| `hermes-gateway.service` `MemoryMax` | `48G` |

Adjust `home/hermes.nix` worker caps if you regularly spin up smaller or larger
Vultr plans.

## 6. Ephemeral host provisioning context

`nixos-server-ephemeral` is `services.hermes.role = "compute"`
(`server/configuration/default.nix:36`), so `/etc/hermes-role` reads `compute`
(written by `modules/system/hermes-role.nix:44`). It mounts no Telegram bot
token and runs no cloudflared tunnel (`server/configuration/sops.nix:67-76`).

- **Cron scripts are declarative copies, not symlinks.** `hermesAgentSetup`
  (`home/hermes.nix:2100-2107`) does `rm -f` then `install -m` for the nine
  `hermesCronScripts` files (eight `.py` scripts plus `worker-contract.md`),
  mode `0600` for `.md` and `0700` for `.py`, onto `nixos-desktop` and both
  servers (`hasHermes = isDesktop || isServer`, `home/hermes.nix:11-17,238-254`).
  Hermes cron rejects symlinks pointing into `/nix/store`, which is why they
  are copies. `vault-intake-pending.py` is not in that list: it is installed as
  a per-profile copy under `~/.hermes/profiles/archiver/scripts/` via the
  archiver profile's `cronScripts` (`home/hermes-profiles.nix:434-449`).
- **Cron entries themselves are Hermes runtime state**, not `config.yaml`;
  a fresh host starts with none.
- **Four desktop-owned crons must never be recreated here:** `fix-balancer-7030`,
  `nightly-cycle`, `nightly-merge-watch`, and `autonomy-watch`. Their scripts
  read `/etc/hermes-role` and refuse unless it reads `messaging` (hostname
  fallback only when the marker is absent). On the ephemeral host
  `/etc/hermes-role` is `compute`, so they refuse to run.
- **No Telegram delivery target exists on this host.** The ephemeral host has
  no Telegram token and no home channel, so a cron aimed at Telegram (or bare
  `telegram`) still executes for `--no-agent` jobs (they skip delivery
  preflight) but its output is recorded undelivered (`not_configured`/failed).
  Recreate the local safety crons with `--deliver local` (quiet; run state
  stays visible in `hermes cron list`) or `--deliver bot-chat:default` (injects
  output into the local default profile's Bot Chat). Transcripts and status
  are also visible in `hermes cron list`.
- **No vault sync and no `OBSIDIAN_VAULT_PATH` on ephemeral.** The server home
  imports `server/home.nix`, not `home/home.nix`, so
  `OBSIDIAN_VAULT_PATH` (`home/home.nix:116`) is desktop/laptop/steamdeck only;
  `obsidian-vault-sync` and `xerj-autoindex-notes` are not deployed here.
  CouchDB/LiveSync, the Telegram gateway, `/srv/git`, and R2 backups live on
  persistent `nixos-server`.
- The ephemeral host joins the tailnet via `tailscale-join` and owns only its
  local `viewport` board and its own `~/.hermes` state.

### 6a. What an ephemeral host still needs

Imperative runtime state to recreate per provision on top of the declarative
home-manager activation:

1. **The `viewport` Kanban board.** `server/home.nix:57-69` runs the
   `kanban-board-bootstrap` user unit on boot:
   `hermes kanban boards create viewport --name Viewport --default-workdir
   ~/Documents/git/Viewport`, ordered `After=/Wants=hermes-gateway.service`
   with `RemainAfterExit = true`; re-creating an existing board is treated as
   benign.
2. **The canonical repo checkout at `~/Documents/git/Viewport`.** The cron
   scripts hardcode it and fail loudly if missing (the legacy
   `~/git/viewport` compatibility symlink may exist but scripts do not use it).
3. **The two local safety crons, recreated as Hermes runtime state with local
   delivery** (never the desktop-owned four):

   ```sh
   hermes cron create --name disk-guard --no-agent --script disk-guard.py --deliver local '10m'
   hermes cron create --name worker-fallback --no-agent --script worker-fallback.py --deliver local '5m'
   hermes cron list   # only these two; no fix-balancer / nightly-* / autonomy-watch
   ```

   There is no Telegram token or home channel here, so a Telegram delivery
   target cannot deliver: `--no-agent` crons still execute, but their output is
   recorded undelivered (`not_configured`/failed). Use `--deliver local` or
   `--deliver bot-chat:default` instead.
4. **No tripped `model-fallback.state` flag in the image.**
   `~/.hermes/cache/scratch/model-fallback.state` is per-host runtime state
   with a 6 h (21600 s) TTL; a fresh host correctly starts without it, and a
   tripped flag must never be snapshotted into an image.
5. **`/etc/hermes-role` = `compute`** (set declaratively by
   `services.hermes.role = "compute"` via `modules/system/hermes-role.nix:44`).
6. **No vault sync and no `OBSIDIAN_VAULT_PATH`** on ephemeral (see §6).

The nine scripts in `~/.hermes/scripts/` are delivered by home-manager
activation (`hermesAgentSetup` copies them, not symlinks), so they are not on
this list.

## 7. Teardown and Kanban survival

`kanban-survival.py` is **not** a cron entry. It is the explicit,
runbook-driven round trip that keeps unfinished cards when the ephemeral
compute host is destroyed, and there is deliberately no `ExecStop` hook that
could fail silently. The desktop's `viewport` board is the long-lived source of
truth; the compute host only ever exports, the desktop only ever imports
(enforced via `/etc/hermes-role` when present: compute exports, messaging
imports; a missing marker warns and proceeds; `--force` overrides). CLI
synopsis:

```sh
kanban-survival.py export [--board viewport] [--db PATH] [--force] -o FILE
kanban-survival.py import [--board viewport] [--db PATH] [--force] [--dry-run] FILE
```

### 7.1 Export before teardown

```sh
# 1. On the ephemeral host, BEFORE teardown (role=compute):
python3 ~/.hermes/scripts/kanban-survival.py export -o ~/viewport-unfinished.json
scp ~/viewport-unfinished.json nixos-desktop:~/.hermes/kanban/

# 2. On nixos-desktop (role=messaging):
python3 ~/.hermes/scripts/kanban-survival.py import --board viewport ~/.hermes/kanban/viewport-unfinished.json
```

- The default board is `viewport` (`--board` is optional).
- `export` requires `-o`/`--output`; it does not write the export JSON to
  stdout.
- `import` takes the file as a positional argument.
- `--force` overrides the `/etc/hermes-role` direction check.
- Import is idempotent keyed by task id and skips terminal (`done`/`archived`)
  cards in the file.
- Transfer the JSON over the tailnet with `scp` (or equivalent), never through
  git — the export contains full card bodies.

### 7.2 The kanban-survival.py contract

- **Format:** a JSON envelope with `format: "hermes-kanban-unfinished"`,
  `format_version: 1`, the portable `tasks` columns (`PORTABLE_COLUMNS`), and
  `task_links` edges.
- **Export:** reads a consistent snapshot via the SQLite backup API (the live
  DB is WAL) and writes the file atomically.
- **What does not travel:** source comments, events, runs, logs, and
  attachments are not exported. Import writes one `imported` event row when the
  target has a `task_events` table.
- **Import requirements:** the target DB must already exist with the
  `tasks`/`task_links` schema; the script refuses to invent one. It only adds
  `task_links` edges whose parent exists on the target.
- **Idempotence and done protection:** an existing task id is skipped, never
  overwritten; a card already `done`/`archived` on the desktop is never
  reopened; a non-archived card (any status other than `archived`, including
  `done`) with the same `idempotency_key` under a different id is skipped.
- **Status mapping:** `running` becomes `ready` (the worker process is gone
  with the host); `todo` stays `todo` when it has no listed parents or a
  surviving non-terminal parent, and becomes `ready` only when its listed
  parents are all terminal or absent on the target; a `ready` card with any
  surviving non-terminal parent is demoted to `todo`; `blocked`, `review`,
  `scheduled`, and `triage` keep their status; an unknown status is coerced to
  `ready`; terminal statuses in the file are skipped, never imported.
- **Machine-local state:** `dir`/`worktree` cards in dispatchable statuses
  (`ready`, `running`, `todo`, `scheduled`) are parked in `triage` with
  `branch_name` and `workspace_path` cleared (and skip parent promotion until a
  human repoints their workspace); assignee, body, and parents are preserved.
- **Test:**
  `PYTHONDONTWRITEBYTECODE=1 python3 home/hermes-scripts/test-kanban-survival.py`.

### 7.3 Delete the Vultr instance and prune the stale tailnet device

```sh
vultr-cli instance list
vultr-cli instance delete <INSTANCE_ID>
tailscale-prune-nixos-server
```

`tailscale-prune-nixos-server` fails closed while a live Vultr instance labeled
`nixos-server-ephemeral` still exists; `--dry-run` only lists, and `--force`
overrides the guard.

## 8. Historical notes (superseded)

Quoted from the baseline (`de45121`) for context; none of these are current
instructions.

> **Superseded teardown snippet (baseline `de45121`):**
> `python3 ~/.hermes/scripts/kanban-survival.py export > /tmp/cards.json` and
> `kanban-survival.py import /tmp/cards.json`. Export requires `-o/--output`
> and never writes export JSON to stdout; the corrected commands are in §7.1.

> **Historical sizing note (baseline `de45121`):** "`server/configuration/nix.nix`
> defaults to `max-jobs = 2; cores = 4` so mid-size plans do not OOM during LLVM
> builds. Adjust `home/hermes.nix` worker caps if you regularly spin up smaller
> or larger Vultr plans." Current concrete caps are in §5.

> **Historical heading structure (baseline `de45121`):** this runbook used
> unnumbered headings (`## Prerequisites (one-time)`, `## Spin up (no snapshot)`,
> `## Verify`, `## Teardown`, `## Sizing notes`). Numbered sections (§1–§8) and
> the exact anchors `#6a-what-an-ephemeral-host-still-needs` and
> `#7-teardown-and-kanban-survival` are the stable link targets referenced by
> `home/hermes-scripts/README.md`.
