# `nixos-server` migration: Hetzner Cloud cx53 -> OVH VPS (plan, 2026-12-20)

> **CANCELLED 2026-12-20:** the OVH VPS (`vps-91d8ac77.vps.ovh.ca`) no
> longer exists — it was cancelled by the operator when Hetzner was chosen
> instead (OVH refunded it), and the VPS-4 2027 upgrade is not available in
> Canada in any case. `nixos-server` stays on Hetzner Cloud cx53. This plan
> is kept for the playbook (nixos-anywhere sequencing, stale-epoch /
> double-poll / tunnel-connector / LiveSync-salt lessons) should an OVH move
> be revisited; the sizing tables remain valid for a future VPS-3/VPS-4.

> **Playbook caveats (as of 2026-12-22):** This plan predates several changes to `nixos-server`; verify each against current code before reusing it:
> 1. **Telegram is webhook, not long polling.** `nixos-server` sets `services.hermes.telegramGateway = true` (`persistent-server/configuration/default.nix:62`) and runs Telegram in **webhook** mode: `TELEGRAM_WEBHOOK_URL=https://webhook.codebam.ca/telegram`, `TELEGRAM_WEBHOOK_HOST=127.0.0.1`, `TELEGRAM_WEBHOOK_PORT=8443` (`home/hermes.nix:699-718`), with `webhook.codebam.ca -> http://127.0.0.1:8443` direct in cloudflared (`persistent-server/configuration/cloudflared.nix:21`). There is no `getUpdates` poller and no long-poll conflict; the double-run guard is still **one gateway + one tunnel connector**: stop the new host's `hermes-gateway` user unit and its `cloudflared-tunnel-hermes-telegram-server` connector (and `nixbot`, see 3) until cutover, because Cloudflare balances requests for `webhook.codebam.ca` across all connectors of tunnel `hermes-telegram-server` (updates would otherwise split across both hosts).
> 2. **`hermes.codebam.ca` is retired/forbidden.** Tunnel `hermes-telegram-server` ingress is only `obsidian.codebam.ca` (:80), `webhook.codebam.ca` (:8443), `ci.codebam.ca` (:8010) (`cloudflared.nix:20-22`); `modules/system/hermes-role.nix:52-56` fails evaluation if `hermes.codebam.ca` appears in any cloudflared ingress. The Hermes webapp is tailnet-only via Tailscale Serve (`https://nixos-server.tail7d7a2.ts.net/hermes`, `home/hermes.nix:958`; nginx `/hermes/` -> `127.0.0.1:9119` in `server/configuration/services.nix:115-131`; Hermes API `https://nixos-server.tail7d7a2.ts.net:8643`, `server/configuration/services.nix:59-75`, `home/hermes.nix:1387`). Do not expect the old `hermes.codebam.ca` 302/200 check.
> 3. **Tunnel also carries nixbot CI (`ci.codebam.ca`).** `services.nixbot.enable = true` (`persistent-server/configuration/nixbot.nix:77`), listening on `127.0.0.1:8010` behind the same tunnel (`cloudflared.nix:22`). On a cutover target, stop `nixbot` (and the connector) until cutover; otherwise `ci.codebam.ca` webhooks/UI split across hosts. Add nixbot to any "keep dark" list and to verification (`https://ci.codebam.ca/health` -> 200).
> 4. **Home Manager paths are not `/srv/hermes`.** `~/.hermes` is a real directory on `/home/codebam/.hermes`; only `~/Documents/git -> /srv/git` and `~/.hermes/kanban/workspaces -> /srv/hermes/workspaces` are symlinks (`home/hermes.nix:2185-2208`, live verified). `/srv/hermes/` otherwise holds only `workspaces`; copy `/home/codebam/.hermes` explicitly (and do not assume `/srv/hermes` holds the Hermes home). The archiver cron is now `every 1m` (live `e265cf1557c9`, Changed `2026-12-21T19:27:50`, not the 15m in the plan text). SOPS age target is `/var/lib/sops-nix/key.txt` (`persistent-server/configuration/sops.nix:36`); the operator-side private key path `~/.config/sops/age/nixos-server-persistent.txt` is a docs convention (not stored in repo). Restic paths are `/srv/git`, `/srv/hermes`, `/srv/backups/obsidian-couchdb`, sqlite staging under `/run/restic-backups-nixos-server/sqlite` (`restic-backup.nix:57-62`); it does not copy `/srv/couchdb`, `/srv/obsidian`, or `~/Documents/notes`.
> 5. **Pricing and IPs are 2026-12-20 snapshots.** OVH VPS-3/VPS-4 prices, `192.99.152.134`, and `vps-91d8ac77.vps.ovh.ca` were checked 2026-12-20 and the OVH service was cancelled; re-check current OVH pricing/IPs rather than reusing the table. Current host storage is single-disk `/dev/sda` (bios_grub 1M + ESP 512M + ext4 `nixos`), no block volume.


Move the persistent `nixos-server` (Hermes gateway + Telegram, CouchDB /
Obsidian LiveSync, `obsidian-vault-sync`, archiver intake cron, Cloudflare
Tunnel, Restic + R2 backups) from its current Hetzner Cloud `cx53` to the
new OVH VPS (`vps-91d8ac77.vps.ovh.ca`, Ubuntu 26.04), installed with
`nixos-anywhere` from the same `.#nixos-server` flake host — the same playbook
as the Vultr -> Hetzner cx33 migration (2026-12-19), with the lessons from
that move baked in. **Cancelled before execution — see status note above.**

## Current state (source, verified 2026-12-20)

- Hetzner Cloud `cx53`, server id `181652087`, `fsn1`: 16 vCPU / 32 GiB RAM /
  320 GB single local disk `/dev/sda` (300 GiB usable root, ~85 GiB used).
  No separate block volume any more — all data lives on the root disk under
  `/srv` (layout: `persistent-server/configuration/{disko,boot,data-layout}.nix`).
- Tailscale `100.72.128.18` (`nixos-server.tail7d7a2.ts.net`), public IPv4
  `167.233.239.24`. Desktop + USB images pin that IP in
  `desktop/configuration/networking.nix:73-76` and
  `usb/configuration/networking.nix:12-15` — both must be updated at cutover.
  (Separate cleanup candidate, not fixed here: `usb/configuration/networking.nix:70-92`
  `knownHosts` still carries legacy `100.122.147.18` / `100.122.189.88` entries.)
- Services live: `couchdb` (`obsidiannotes`, **951 docs** at plan time),
  `obsidian-vault-sync`, `cloudflared-tunnel-hermes-telegram-server`
  (tunnel `hermes-telegram-server`, id
  `94f313ae-dda9-4ed8-bac3-708efdc20d50`: `obsidian.codebam.ca` ->
  loopback nginx -> CouchDB, `hermes.codebam.ca` -> webapp :9119),
  `nginx`, `tailscaled`, user `hermes-gateway` (`MemoryMax=24G`, Telegram
  `connected`, sole bot poller), archiver cron `e265cf1557c9`
  (`obsidian-intake`, every 15m).
- Data volumes to move: `/srv/git` ~31 GiB, `~/.hermes` ~3.6 GiB
  (state/kanban/projects DBs, profiles, memories, sessions),
  `/srv/couchdb` + `/srv/obsidian/livesync-db` + `~/Documents/notes`
  (small), `/srv/hermes/workspaces` (empty).
- Backups: nightly CouchDB dump to R2 `obsidian-livesync-backups`
  (prefix `nixos-server/obsidiannotes/`), and Restic to R2 bucket
  `nixos-server-backups` daily 03:15 (`/srv/git`, `/srv/hermes`,
  `/srv/backups/obsidian-couchdb`, plus online SQLite `.backup` snapshots of
  Hermes state/kanban/cron/profile DBs).
- SOPS age identity: the existing host key
  (`~/.config/sops/age/nixos-server-persistent.txt`, enrolled in `.sops.yaml`)
  is reused on the OVH install via `--extra-files`, exactly as on Hetzner —
  no re-enrolment, no `sops updatekeys` needed.

## Open questions / gates (resolve in Phase 0, before any install)

1. **OVH plan: VPS-3 2027 now, VPS-4 2027 upgrade likely (decide before
   Phase 1).** Published specs (ovhcloud.com VPS range, checked 2026-12-20):

   | Plan | vCore | RAM | NVMe | Bandwidth | From |
   |---|---|---|---|---|---|
   | VPS-3 2027 (current) | 6 | 12 GB | 100 GB | 2 Gbps | CA from $16.83/mo (12-mo) |
   | VPS-4 2027 (upgrade) | 8 | 24 GB | 200 GB | 3 Gbps | CA from $32.21/mo (12-mo) |

   Both include IPv4+IPv6, unlimited traffic (Canada region), weekly
   backup. Confirm in the OVH manager that the VPS-4 upgrade is actually
   offered for this CA (Beauharnois) service — the public configurator
   showed limited VPS-4 location availability. **Recommendation: apply
   the upgrade while the box is still stock Ubuntu** (it holds no data we
   care about, so resizing now is free; `growPartition` + ext4
   `autoResize` would also handle a later grow, but installing once at
   final size avoids a second resize/verify cycle).

   Hermes caps (`home/hermes.nix`) and Nix settings
   (`persistent-server/configuration/nix.nix`) are currently cx53-sized
   (16 vCPU / 32 GiB: `gatewayMemoryMax=24G`, `CARGO_BUILD_JOBS=8`,
   `kanban.max_in_progress=12`, Nix `max-jobs=8`, GC `min-free=16G` /
   `max-free=32G`) and must be re-derived for the final plan (same
   formulas as the cx33->cx43->cx53 rescales). Tentative targets:

   | Knob | VPS-3 (6C/12G/100G) | VPS-4 (8C/24G/200G) |
   |---|---|---|
   | `gatewayMemoryMax` | `8G` | `16G` |
   | `terminalLocalMemoryMaxMb` / bubblewrap | `2048` | `4096` |
   | `cargoBuildJobs` | `3` | `4` |
   | `kanban.max_in_progress` / per-profile | `4` / `2` | `6` / `3` |
   | Nix `max-jobs` x `cores` | `3 x 2` | `4 x 2` |
   | Nix GC `min-free` / `max-free` | `8G` / `16G` | `16G` / `32G` |

   Disk is the binding constraint on VPS-3: a fresh install's root is
   leaner than the cx53's current 85 GiB used, but `/srv/git` alone is
   ~31 GiB, so 100 GB leaves little slack for store growth and old
   generations — the smaller GC window above is required there. VPS-4's
   200 GB removes the squeeze. Day-to-day load is light either way
   (cx53 idles at load ~0.2, ~3 GiB RAM used); the RAM difference mainly
   buys Kanban burst headroom.
2. **OVH host unreachable at plan time.** From the desktop: ICMP to
   `192.99.152.134` gets no reply and TCP/22 times out (filtered or still
   provisioning). Phase 0 must confirm reachability (OVH manager state,
   firewall rules, KVM console if SSH stays dark) before planning the
   install window.
3. **Disk device name.** `nixosServerPersistent.rootDisk` defaults to
   `/dev/sda` (Hetzner). OVH virtio VPSs usually also expose `/dev/sda`,
   but this must be confirmed from `lsblk` on the live Ubuntu install —
   disko wipes whatever it is pointed at.
4. **No OVH API keys in sops yet** (checked: no `ovh-*` keys in
   `secrets/secrets.yaml`). Key-based installs need none, but the fallback
   "reinstall to Debian first" path (below) needs CA-region API keys
   (`https://api.ca.ovhcloud.com/createToken/`, rights `GET /vps*`,
   `POST|PUT /vps/*` only) stored via `sops set` in `secrets/secrets.yaml`
   (see the `nixos-flake` skill's `references/sops-secrets.md` for SOPS
   editing conventions; there is no OVH provisioning reference).
5. **Ubuntu 26.04 kexec.** `nixos-anywhere` can kexec from a stock Ubuntu
   userspace when kexec is permitted. If blocked, the fallback is a
   destructive OVH reinstall to Debian 12/13 minimal first — explicit
   go-ahead required for that step.

Credential hygiene: the initial `ubuntu` password from the OVH email is a
one-time bootstrap secret only. It must never be committed to the repo or
copied into runbooks; after install, NixOS sshd is key-only
(`openssh.openFirewall = false`, tailnet-only), so the password stops
working entirely. Treat the emailed password as burned.

## Phase 0 — Pre-flight (no downtime, source stays live)

1. Wait for / confirm OVH reachability: `ping` + SSH to
   `ubuntu@192.99.152.134` (password login, one time). From the Ubuntu
   session record: `nproc`, `free -h`, `lsblk -o NAME,SIZE,FSTYPE,LABEL`,
   `ip -br addr`, `sudo -n true` result, `/dev/disk/by-id/`.
2. Inject the fleet public key (the ML-DSA-44+Ed25519 pubkey already
   authorized for `codebam` in the flake's `users.nix`) into
   `~ubuntu/.ssh/authorized_keys`, and confirm `sudo` works for it.
   No new keypair needed: the installed NixOS `users.nix` already trusts it.
3. Take fresh backups on the source and verify them in R2:
   `systemctl start obsidian-couchdb-backup.service` (dump `doc_count`
   must match live CouchDB), and `systemctl start restic-backups-nixos-server.service`
   (`restic snapshots` shows a new complete snapshot).
4. In a worktree (`wt/ovh-migration`, off `origin/master`):
   - `persistent-server/configuration/disks.nix`: set `rootDisk` if OVH
     is not `/dev/sda`; fix description/comments (cx53 -> OVH).
   - `boot.nix` / `disko.nix` / `networking.nix` / `default.nix` comments:
     cx53 -> OVH wording only; single-disk GPT layout (bios_grub + 512M
     ESP + ext4 root) carries over unchanged.
   - `home/hermes.nix` + `persistent-server/configuration/nix.nix`:
     re-derive caps from the final OVH plan chosen in gate 1 (VPS-3 or
     VPS-4 table above), after confirming the live `nproc`/`free -h`.
   - `desktop/configuration/networking.nix` + `usb/configuration/networking.nix`:
     replace `100.72.128.18` with the OVH node's new tailnet IP (known
     only after first boot — do this edit at cutover, Phase 3).
   - Gates: `nix build .#checks.x86_64-linux.lint` and
     `nix build .#nixosConfigurations.nixos-server.config.system.build.toplevel`
     must pass; commit + push branch, ff-merge to `master`, push.
5. Pre-stage the sops extra-files dir (host age key, 0600) under
   `~/.hermes/cache/scratch/na-extra-ovh/var/lib/sops-nix/key.txt` and
   pre-flight every declared sops file with that key (`sops -d` must pass).

## Phase 1 — Install OVH with nixos-anywhere (source still live)

1. Run detached, exactly as for Hetzner (judge by unit exit + target
   `/mnt/nix/var/nix/profiles/system` + Tailscale API device list, never a
   bootloader line):
   `systemd-run --user --unit=na-install-ovh` running `nix run nixpkgs#nixos-anywhere -- --flake .#nixos-server --extra-files <na-extra-ovh> --ssh-user ubuntu ... ubuntu@192.99.152.134`
   (root via sudo on Ubuntu; if kexec is blocked, stop and take the
   Debian-reinstall fallback from gate 5 — do not improvise).
2. On first boot the OVH node joins Tailscale as **`nixos-server-1`**
   (name collision with the live Hetzner node) with a new `100.x` address.
   Reachable over the tailnet with the fleet key; public :22 stays closed.
3. **Keep the new host dark until cutover** (it boots with Telegram and the
   tunnel configured — both must not double-run):
   - `systemctl --user stop hermes-gateway` on OVH (Telegram long-poll
     conflict if Hetzner is polling the same bot).
   - `run0 systemctl stop cloudflared-tunnel-hermes-telegram-server` on OVH
     (a second connector would split tunnel traffic between hosts).
   - `run0 systemctl stop obsidian-vault-sync` on OVH (empty CouchDB until
     Phase 2 restore; do not let it fetch a fresh salt).
   Leave `couchdb`, `nginx`, `tailscaled` running for verification.

## Phase 2 — Data migration (bulk copy while source is live)

1. Bulk rsync (source -> OVH over the tailnet), excluding nothing
   stateful: `/srv/git/` (~31 GiB), `/srv/hermes/`, `/srv/obsidian/`
   (LiveSync PouchDB), `~/Documents/notes/`, and `~/.hermes/`
   (state/kanban/projects DBs, `profiles/`, `memories/`, `sessions/`,
   cron job definitions). The OVH gateway stays stopped throughout, so
   the copied `state.db` `runtime_epoch` is consistent with the process
   that will open it — this is the fix for the "stale epoch" failure from
   the cx33 migration, where `state.db` was restored under an
   already-running gateway.
2. CouchDB: carried by the `/srv/couchdb` rsync above (both hosts run the
   same NixOS CouchDB build). Fallback if the copy is unusable: restore
   the R2 dump with `_bulk_docs` (`new_edits: false`) and re-PUT
   `_local/obsidian_livesync_sync_parameters` with the original PBKDF2
   salt (`NZPDt6DMI8srVzjVbEAmXGcxwLVm0frv/TKKcB9fT1U=`, rev `0-4` lineage)
   — `_local` docs never replicate, so the salt must be verified
   explicitly either way. Never regenerate the E2EE passphrase.
3. Verify on OVH (still dark): CouchDB `doc_count` matches source,
   `_local/..._sync_parameters` salt matches source exactly,
   `obsidian-vault-sync` (started briefly, then stopped again) mirrors the
   full notes tree, `hermes -p archiver cron list` shows `obsidian-intake`
   present but the OVH gateway remains stopped so it cannot fire.

## Phase 3 — Cutover (short downtime window)

Execute in this order; total outage target < 15 minutes:

1. Source `nixos-server` (Hetzner): stop `hermes-gateway` (user),
   `cloudflared-tunnel-hermes-telegram-server`, `obsidian-vault-sync`,
   `couchdb` — Telegram, tunnel, intake cron and writes all quiesce.
2. Final delta rsync of `/srv/couchdb`, `/srv/obsidian`, `/srv/git`,
   `~/.hermes`, `~/Documents/notes` to OVH.
3. OVH: start `couchdb` -> verify `doc_count` == final source count and
   salt -> start `obsidian-vault-sync`, `nginx`,
   `cloudflared-tunnel-hermes-telegram-server` -> start user
   `hermes-gateway` (Telegram connects; it is now the only poller).
4. Tailscale rename: delete the Hetzner device via the Tailscale API
   (`DELETE /api/v2/device/<hetzner-id>`), then rename the OVH device
   `nixos-server-1` -> `nixos-server` (`POST /api/v2/device/<ovh-id>/name`)
   — the same sequence used for cx33. Update the pinned IP entries in
   `desktop/configuration/networking.nix` and
   `usb/configuration/networking.nix` to the OVH node's tailnet IP,
   build + switch the desktop.
5. External verification (all must pass before declaring cutover):
   - `curl -o /dev/null -w '%{http_code}' https://obsidian.codebam.ca/` -> 401
   - `curl -o /dev/null -w '%{http_code}' https://hermes.codebam.ca/` -> 302
   - Tunnel `hermes-telegram-server` `healthy` with 4 connections (the
     OVH connector, not Hetzner).
   - `gateway_state.json` Telegram `connected`; send a Telegram test
     message and get a reply.
   - Phone/desktop Obsidian: create a probe note on the phone, confirm it
     lands in the desktop vault (LiveSync round-trip through OVH CouchDB).
   - Archiver: drop a probe capture in `Intake/`, run the server cron,
     confirm it is curated into `Notes/` + `Intake/Processed/` and syncs
     to the desktop; remove probe files afterwards.
   - Backups: `systemctl start obsidian-couchdb-backup.service` and one
     Restic run on OVH both succeed; new objects appear in R2.
   - Desktop remote builder + `tailscale ping nixos-server` work over the
     renamed node.

## Phase 4 — Teardown & docs (after a soak)

1. Soak: keep the Hetzner `cx53` (id `181652087`) powered but idle for
   24-48h as rollback. Rollback = restart its gateway/tunnel/vault-sync
   (Phase 3 step 1 in reverse) and rename its Tailscale device back;
   OVH keeps the newer data, so prefer fixing OVH forward unless data
   integrity is in doubt.
2. On user confirmation, destroy Hetzner: `hcloud server delete 181652087`
   (no attached volumes remain to clean up — the 200 GB volume was
   already deleted in the cx53 de-volume step).
3. Update `docs/nixos-server-persistent.md` header (OVH, specs, IPs,
   tailnet address), the cx53 wording in `persistent-server/configuration/*`,
   and this file with the as-built outcome. Keep `hcloud-token` in sops
   (harmless, shared with the desktop wrapper) unless the user wants it
   pruned.

## Risks & lessons carried over

- **Stale epoch:** never import `state.db` under a running gateway —
  import while stopped, start once (Phase 2.1). Symptom if violated:
  chat send/delete/archive all fail with `stale epoch`.
- **Telegram double-poll:** exactly one gateway polls the bot token at any
  time (Phase 1.3 / 3.1-3.3). Symptom: `Conflict: terminated by other
  getUpdates request` on both hosts.
- **Tunnel double-connector:** exactly one cloudflared connector holds
  `hermes-telegram-server` (Phase 1.3 / 3.1).
- **LiveSync `_local` salt:** CouchDB does not replicate
  `_local/obsidian_livesync_sync_parameters`; the rsync carries it, but
  verify the salt value explicitly post-restore — a fresh salt surfaces
  on clients as `Decryption with HKDF failed` despite matching E2EE
  passphrases.
- **Tailscale name collision:** the OVH node boots as `nixos-server-1`;
  rename only after deleting the Hetzner device (Phase 3.4).
- **Self-restart guard:** `hermes-gateway` cannot be restarted from inside
  the gateway process; use `systemctl --user reload hermes-gateway`
  over SSH from the desktop.
