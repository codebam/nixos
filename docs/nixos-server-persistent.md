# `nixos-server` — persistent Hetzner cx53 server (own CouchDB + R2 backup)

> **2026-12-19 Hetzner `cx33` migration:** moved from Vultr `vc2-2c-4gb`
> (4 GiB RAM) to Hetzner Cloud `cx33` (`fsn1`, 4 vCPU / 8 GiB RAM / 80 GB
> `/dev/sda` local SSD, server id `181652087`, IPv4 `167.233.239.24`,
> Tailscale `100.72.128.18`) with a separate 200 GB Hetzner Cloud Volume
> (`nixos-server-data`, id `107941252`, `/dev/sdb`, `LABEL=data` mounted at
> `/srv`). Hermes caps updated for 8 GiB RAM (`MemoryMax=6G`,
> `TERMINAL_LOCAL_MEMORY_MAX_MB=2048`, `CARGO_BUILD_JOBS=2`,
> `kanban.max_in_progress=3`, per-profile `2`). CouchDB (`obsidiannotes`,
> 473 docs) and `_local/obsidian_livesync_sync_parameters` PBKDF2 salt were
> restored from the R2 backup (`obsidiannotes-20261219T042255Z.json.gz`),
> archiver cron recreated as `e265cf1557c9`, and the Cloudflare tunnel
> (`hermes-telegram-server`) + Telegram gateway are live on the new host.

> **2026-12-19 `cx33` → `cx43` rescale:** rescaled in place with Hetzner
> `change_type` (`upgrade_disk: true`) to `cx43` (8 vCPU / 16 GiB RAM /
> 160 GB `/dev/sda` local SSD) — same server id `181652087`, IPv4
> `167.233.239.24`, Tailscale `100.72.128.18`, and volume `107941252`.
> Root grew online to 150 GiB usable via `growPartition` + ext4
> `autoResize`. Hermes caps raised for 16 GiB (`MemoryMax=12G`,
> `TERMINAL_LOCAL_MEMORY_MAX_MB=4096`, `CARGO_BUILD_JOBS=4`,
> bubblewrap `memory_mb=4096`, `kanban.max_in_progress=6` / `3` per
> profile); Nix `max-jobs=4`, `cores=2`, GC `min-free=8 GiB` /
> `max-free=16 GiB`.

> **2026-12-19 `cx43` → `cx53` rescale + de-volume:** rescaled in place
> with Hetzner `change_type` (`upgrade_disk: true`) to `cx53` (16 vCPU /
> 32 GiB RAM / 320 GB `/dev/sda` local SSD) — same server id `181652087`,
> IPv4 `167.233.239.24`, Tailscale `100.72.128.18`. Root grew online to
> 300 GiB usable. All `/srv` data (CouchDB, LiveSync state, git, Kanban
> workspaces, backup staging) was copied byte-identically (sha256 manifest)
> onto the main disk, and the 200 GB Hetzner Cloud Volume `107941252`
> (`nixos-server-data`) was detached and deleted. Hermes caps raised for
> 32 GiB (`MemoryMax=24G`, `TERMINAL_LOCAL_MEMORY_MAX_MB=4096`,
> `CARGO_BUILD_JOBS=8`, bubblewrap `memory_mb=4096`,
> `kanban.max_in_progress=12` / `6` per profile); Nix `max-jobs=8`,
> `cores=2`, GC `min-free=16 GiB` / `max-free=32 GiB`.

> **2026-12-18 update:** this host is now named `nixos-server` (flake host
> `.#nixos-server`, Tailscale MagicDNS `nixos-server.tail7d7a2.ts.net`). The
> old on-demand ephemeral profile moved to `.#nixos-server-ephemeral`
> (`nixos-server-ephemeral.tail7d7a2.ts.net`); desktop's remote builder and
> `tailscale-prune-nixos-server` target the ephemeral profile. The persistent
> server also owns the Hermes Telegram gateway
> (`services.hermes.telegramGateway = true`; desktop keeps
> `role = "messaging"` for its cron fleet with `telegramGateway = false`) and
> runs the Obsidian intake cron against a headless LiveSync mirror (see
> `docs/obsidian-livesync.md`). R2 backups now use prefix
> `nixos-server/obsidiannotes/`.

Long-lived persistent server for durable work (Hermes, its own Obsidian
Self-hosted LiveSync CouchDB, and a nightly CouchDB dump to Cloudflare R2),
now a **Hetzner Cloud `cx53` (`fsn1`)**: 16 vCPU / 32 GiB RAM / 320 GB local
SSD holding the OS, packages, and all persistent data under `/srv`. Rescaled
in place from `cx33` via `cx43` on 2026-12-19 (same server, IPs, and sops
key); the separate 200 GB Cloud Volume was retired once its data moved onto
the main disk. The R2 bucket and its SOPS credentials are already
provisioned (see below).

## Decisions and target

- **Target:** Hetzner Cloud `cx53` (`fsn1`) — 16 vCPU, 32 GiB RAM, 320 GB
  local SSD holding the OS, Nix packages, and all persistent data. Rescaled
  in place from `cx33` via `cx43` on 2026-12-19; no separate data volume.
- **Single-disk storage:** disko in `persistent-server/configuration/disko.nix`
  partitions the 320 GB local SSD (`/dev/sda`): GPT with a 1 MiB `bios_grub`
  partition, a 512 MiB ESP (label `ESP`, mounted `/boot`), and an ext4 root
  (label `nixos`, mounted `/`, filling the disk). Durable data lives under
  `/srv` on that root filesystem; the former 200 GB Cloud Volume was
  detached and deleted after a verified copy.
- **Hostname:** `nixos-server` (renamed from `nixos-server-persistent`);
  flake output `nixosConfigurations.nixos-server` in `flake.nix`.
- **No impermanence / no `/persistent`:** standard NixOS filesystem layout.
  The 320 GB root holds the OS, packages, and all durable data under `/srv`:
  CouchDB state (`/srv/couchdb`), LiveSync mirror state
  (`/srv/obsidian/livesync-db`), local backup staging
  (`/srv/backups/obsidian-couchdb`), git repositories (`/srv/git`), and
  Hermes Kanban workspaces (`/srv/hermes/workspaces`).
- **Data paths:** `systemd.tmpfiles` in
  `persistent-server/configuration/data-layout.nix` creates `/srv`,
  `/srv/git`, `/srv/hermes`, and `/srv/hermes/workspaces` at boot (the /srv
  dirs owned by `codebam:users`). Home Manager activation
  (`hermesPersistentDataPaths` in `home/hermes.nix`) symlinks
  `~/Documents/git` → `/srv/git` and `~/.hermes/kanban/workspaces` →
  `/srv/hermes/workspaces`, so the canonical `~/Documents/git/Viewport`,
  `hermes-skills`, `CARGO_TARGET_DIR`, merge-train, kanban bootstrap, and
  Kanban workspace paths all land under `/srv`.
- **Profile:** based on the ephemeral `nixos-server` compute profile and
  reusing `server/home.nix`, `home/agents.nix`, `home/hermes.nix`,
  `home/rewrite.nix`, `home/gcp-cloud-build.nix`, `home/sweep-targets.nix`,
  `home/merge-train.nix`, plus shared server policies (`security`, `services`,
  `environment`, `system`, `virtualisation`, `tailscale`, `users`). Host
  differences live under `persistent-server/configuration/`.
- **Hermes role:** `services.hermes.role = "compute"` initially. The desktop
  stays the single messaging host (Telegram long polling, desktop cron fleet,
  merge train). No Telegram token, desktop cron configs, Matrix bridge token,
  or cloudflared tunnel is mounted on this host. A future deliberate migration
  can change the role/mount the messaging secret set; it is not part of this
  change. Hermes memory/concurrency limits are host-specific for the
  persistent host (see below).
- **SSH bootstrap key:** a new post-quantum
  `ssh-mldsa44-ed25519` key generated at
  `~/.ssh/id_mldsa44_ed25519_nixos_server_persistent.pub`
  (`SHA256:Y+5FHdo8NK4TAEmxFobSAxtzcROmiOuFchfac8ZHHJ0`,
  comment `nixos-server-persistent@nixos-desktop`) is pinned in the host's
  `users.users.codebam.openssh.authorizedKeys.keys` alongside the fleet keys.
  The private half never leaves the operator machine. Vultr's bootstrap /
  deploy-key field can use the standard ed25519 key already carried by the
  shared server user config (`codebam@nixos-desktop (bootstrap)`); the
  ML-DSA key remains authorized on the final host.
- **SSH hardening:** key-only (`PasswordAuthentication = false`,
  `PermitRootLogin = "no"`, `KbdInteractiveAuthentication = false`), public
  TCP 22 opened by `services.openssh.openFirewall = true` in
  `persistent-server/configuration/default.nix` for bootstrap/break-glass
  until the tailnet path is verified. Once tailnet SSH to
  `nixos-server-persistent` is proven, close it (set/keep `openFirewall =
  false` and remove the override) — the only other inbound path is
  `tailscale0`, trusted in the firewall.
- **Tailscale:** joins on first boot with `tag:server` and hostname
  `nixos-server-persistent` (parameterized from `networking.hostName`; the
  ephemeral server still joins as `nixos-server`). Uses the same optional
  `tailscale-oauth-client-id`/`secret` (or `tailscale-authkey`) coalesce
  pattern as `nixos-server`.
- **Disk device assumption:** Hetzner Cloud exposes the local SSD as
  `/dev/sda` (320 GB root, containing `/srv`). Declared once in
  `persistent-server/configuration/disks.nix` as
  `nixosServerPersistent.rootDisk`; used by disko and GRUB. Check `lsblk`
  before provisioning if a host exposes it under another name.

## Host layout

| Path | Purpose |
| --- | --- |
| `flake.nix` `nixosConfigurations.nixos-server` | host composition |
| `persistent-server/configuration/default.nix` | imports, role, SSH firewall override |
| `persistent-server/configuration/disks.nix` | root disk option (`/dev/sda`, 320 GB local SSD) |
| `persistent-server/configuration/disko.nix` | install-time GPT layout on the 320 GB `/dev/sda` local SSD: hybrid `bios_grub` + ESP + ext4 `nixos` root; `disko.enableConfig = false` |
| `persistent-server/configuration/boot.nix` | GRUB hybrid BIOS/UEFI on root disk; mounted labels `nixos` (`/`), `ESP` (`/boot`); `/srv` is a plain directory on the root filesystem; no preservation |
| `persistent-server/configuration/data-layout.nix` | boot `tmpfiles` creates `/srv`, `/srv/git`, `/srv/hermes`, `/srv/hermes/workspaces` owned by `codebam:users` |
| `persistent-server/configuration/networking.nix` | Hetzner virtio DHCP networkd, hostname, firewall, desktop hosts pin |
| `persistent-server/configuration/nix.nix` | 16 vCPU / 32 GiB / 320 GiB build concurrency (`max-jobs = 8`, `cores = 2`, GC `min-free = 16 GiB` / `max-free = 32 GiB`) and trusted user |
| `persistent-server/configuration/sops.nix` | persistent host age identity, coding-agent/CouchDB/R2 secrets and Hermes templates |
| `persistent-server/configuration/users.nix` | appends the new ML-DSA public key to the reused server user config |
| `persistent-server/configuration/couchdb.nix` | sets CouchDB state to `/srv/couchdb` on the main disk and requires `/srv/couchdb` |
| `persistent-server/configuration/obsidian-backup.nix` | optional R2 backup templates/service/timer and options |
| `persistent-server/configuration/obsidian-backup.sh` | dump → gzip → upload → retention script |
| `modules/services/obsidian-livesync.nix` | shared loopback CouchDB, LiveSync bootstrap, SOPS templates, `obsidian.codebam.ca` nginx vhost (moved from desktop-only; desktop import updated) |

`/srv` is an ordinary directory on the root filesystem. CouchDB and the
backup unit still carry `RequiresMountsFor = [ "/srv" ... ]` (now resolving
to the root mount) so they wait for the disk.

### Build and eval gates (before Vultr exists)

```sh
nix eval --raw .#nixosConfigurations.nixos-server.config.system.build.toplevel.drvPath
nix eval --raw .#nixosConfigurations.nixos-server.config.system.build.toplevel.drvPath
nix eval --raw .#nixosConfigurations.nixos-desktop.config.system.build.toplevel.drvPath
nix build --no-link .#checks.x86_64-linux.lint
nixos-rebuild build --flake .#nixos-server-persistent --cores "$(nproc)"
nixos-rebuild build --flake .#nixos-desktop --cores "$(nproc)"
```

No `nixos-rebuild switch`, `boot`, or `test` is valid until Vultr provisioning.

## Provisioning runbook (pending Vultr instance + volume creation)

OVH was cancelled; no Vultr instance or block volume has been created yet
and no NixOS install has been attempted. The R2 bucket
`obsidian-livesync-backups` and its credentials were provisioned separately
by the manager and the SOPS keys are already committed to `secrets/secrets.yaml`
(commit `255ea1b`); nothing below creates or edits those secrets.

### 1. Create the host, attach the block volume, and prepare the OS

- Provision a **Vultr Toronto (`yto`) `vc2-2c-4gb`** instance: 2 vCPU,
  4 GiB RAM, 80 GB local SSD for the OS and packages only. Use **Debian 13
  minimal** if Vultr offers it, otherwise **Debian 12 minimal**, as the
  `nixos-anywhere` trampoline (small, current userland, kexec-supported,
  predictable virtio `/dev/vda` + `/dev/sdb` layout, no preinstalled server
  stack).
- For Vultr's SSH bootstrap/deploy-key field use the operator's standard
  ed25519 key (`codebam@nixos-desktop (bootstrap)` is already in the shared
  server user config). The ML-DSA key pinned in
  `persistent-server/configuration/users.nix` remains authorized on the
  final NixOS host; private keys never leave the operator machine and no
  temporary root password needs to be stored or committed.
- Create a **200 GB Vultr Block Storage volume** in `yto` (premium tier) and
  attach it to the instance; it appears as `/dev/sdb`. This is the data
  volume for `/srv`, separate from the 80 GB OS disk.
- On a **brand-new, empty** volume only, format it **once outside disko**
  from the Debian trampoline:

  ```sh
  mkfs.ext4 -L data /dev/sdb
  ```

  This destroys anything currently on `/dev/sdb`; confirm the device and
  size first. Skip this step when attaching an already-formatted volume (for
  example after an OS reinstall or on a replacement VM) — it already carries
  the `data` label and must not be wiped.
- Confirm the disks before installing:

  ```sh
  ssh -i <vultr_bootstrap_key> root@<VULTR_IPV4> \
    'lsblk -o NAME,SIZE,MODEL,TYPE; blkid /dev/sdb || true'
  ```

  Expect an 80 GB local SSD (`/dev/vda`) and a 200 GB block volume
  (`/dev/sdb`); on a formatted volume `blkid` shows `LABEL="data"`. If
  device names differ from `/dev/vda` / `/dev/sdb`, edit
  `persistent-server/configuration/disks.nix`, commit, and build before
  continuing. `disko` will partition and wipe **only `/dev/vda`**; it never
  touches `/dev/sdb`.

### 2. Give the persistent host its own stable SOPS age identity

Do not reuse the ephemeral `hetzner-server-pq` key or invent a committed
credential. The host config uses the same path/pattern as `nixos-server`
(`/var/lib/sops-nix/key.txt`, `generateKey = true` only as an unenrolled
bootstrap fallback). Recommended: create an enrolled identity outside the
repo, add it to `.sops.yaml`, and inject it with `nixos-anywhere
--extra-files`.

```sh
# On the operator/desktop machine; private key stays outside the repo.
age-keygen -o ~/.config/sops/age/nixos-server-persistent.txt
# It prints the public key: age1...  Use e.g. &nixos-server-persistent-pq.
```

Edit `.sops.yaml` to add `- &nixos-server-persistent-pq age1...` and include
`*nixos-server-persistent-pq` in both creation rules:
`secrets/.*\.yaml$` and `secrets/viewport-deploy-key\.yaml$` (the latter is
required because `viewport-deploy-key` is mounted for the coding-agent/Git
profile). Then re-wrap both files from a key allowed to decrypt them:

```sh
sops updatekeys secrets/secrets.yaml
sops updatekeys secrets/viewport-deploy-key.yaml
```

Build the `--extra-files` tree (`0600`, ownership becomes root on copy):

```sh
extra=$(mktemp -d)
install -d -m 0700 "$extra/var/lib/sops-nix"
install -m 0600 ~/.config/sops/age/nixos-server-persistent.txt \
  "$extra/var/lib/sops-nix/key.txt"
```

If the manager instead skips pre-enrollment, first boot mints an unenrolled
key at `/var/lib/sops-nix/key.txt`; public :22 (key-only) still allows login,
but secrets remain unreadable until that printed public key is enrolled in
`.sops.yaml`, both files are re-wrapped with `sops updatekeys`, and the host
is rebooted.

### 3. Install with nixos-anywhere

Use the flake checkout on the operator machine (commit/stage new files so the
git-based flake sees them; merge the branch carrying this change first):

```sh
nix run nixpkgs#nixos-anywhere -- \
  --flake /path/to/checkout#nixos-server-persistent \
  --extra-files "$extra" \
  -i <vultr_bootstrap_key> \
  root@<VULTR_IPV4>
```

Default phases are `kexec,disko,install,reboot`. `disko` creates GPT on the
80 GB root local SSD only (`bios_grub` + 512 MiB ESP labelled `ESP` + ext4
`nixos` filling the rest). It **does not partition or format `/dev/sdb`**:
the 200 GB block volume keeps its one-time externally created ext4
`data` filesystem and `boot.nix` mounts it at `/srv` by label. GRUB is
installed for both SeaBIOS and UEFI from `disks.nix`'s `rootDisk`. Keep any
bootstrap material out of shell history/logs.

After reboot verify (public key-only SSH while `openFirewall` is true):

```sh
ssh codebam@<VULTR_IPV4> \
  'hostname; findmnt / /boot /srv; blkid -L data; readlink ~/Documents/git ~/.hermes/kanban/workspaces; ls -ld /srv/git /srv/hermes/workspaces; systemctl status sops-install-secrets tailscale-join couchdb couchdb-livesync-bootstrap --no-pager'
ssh codebam@nixos-server-persistent 'hostname; tailscale status'
```

`tailscale-join` should join as `nixos-server-persistent` with `tag:server`.
Once tailnet SSH is verified, close public 22 by removing/overriding
`services.openssh.openFirewall = true` in
`persistent-server/configuration/default.nix`, committing, and rebuilding.

### Reinstall, fresh VM, and detach/reattach

The 200 GB block volume is independent of the 80 GB OS disk:

- **Detach/reattach:** stop writers on `/srv` (CouchDB and the backup timer),
  unmount `/srv`, detach the volume in Vultr, and reattach it to an instance
  in `yto`. It reappears as `/dev/sdb`; `boot.nix` mounts it by
  `/dev/disk/by-label/data` at `/srv`.
- **Reinstall on the same instance:** rerun `nixos-anywhere`; disko wipes
  and rebuilds only `/dev/vda`. The existing `/dev/sdb` is untouched; do
  **not** run `mkfs.ext4` again.
- **Fresh replacement VM:** create a new `vc2-2c-4gb` in `yto`, attach the
  existing 200 GB volume, verify `blkid /dev/sdb` reports `LABEL="data"`,
  then run `nixos-anywhere` against the new IP. Do not format the attached
  volume.

## Own CouchDB + Self-hosted LiveSync

The shared module `modules/services/obsidian-livesync.nix` (previously
`desktop/configuration/obsidian-livesync.nix`, desktop import updated; no
desktop behavior change) provides on this host:

- loopback-only CouchDB (`127.0.0.1:5984`), `single_node = true`,
  `cluster.n = "1"`, LiveSync limits/CORS, admin password rendered from SOPS
  into a couchdb-owned `couchdb-admins.ini` template;
- `couchdb-livesync-bootstrap.service`, a oneshot that creates `_users` and
  `obsidiannotes`, upserts the dedicated `livesync` CouchDB user from SOPS,
  sets `obsidiannotes/_security`, and proves the credential works;
- loopback nginx vhost `obsidian.codebam.ca` (allow 127.0.0.1/::1 only) with
  buffering off and long read timeouts, as on the desktop;
- `couchdb.preStart` stripping persisted `[admins]` from `local.ini` so a
  rotated SOPS admin password remains authoritative.

Persistent-host override in `persistent-server/configuration/couchdb.nix`:
CouchDB database/view/log/config paths live under `/srv/couchdb` on the
200 GB block volume instead of the 80 GB root disk. The desktop instance
keeps its `/var/lib/couchdb` path and its tunnel; this is a new, initially
empty database, not a change to the desktop instance.

SOPS secrets used: `couchdb-admin-password`, `livesync-password` (already in
`secrets/secrets.yaml`). They are mounted on the persistent host by
`persistent-server/configuration/sops.nix`.

Verification after first boot (no secret printed):

```sh
systemctl status couchdb couchdb-livesync-bootstrap
journalctl -u couchdb-livesync-bootstrap --no-pager
nginx -T 2>/dev/null | grep -A8 'server_name obsidian.codebam.ca'
# Loopback CouchDB probe using the root-only rendered env file:
run0 bash -lc 'set -a; . /run/secrets/rendered/couchdb-livesync.env; set +a;
  curl -fsS -u "admin:$COUCHDB_ADMIN_PASSWORD" http://127.0.0.1:5984/_up'
```

### Later migration and cutover (not in this change)

Cutover was completed on 2026-12-18 (see status section above). Historical procedure:

1. Wait for the persistent host's bootstrap to create empty `obsidiannotes`.
2. From the desktop, open a temporary SSH tunnel to the persistent CouchDB
   (`ssh -N -L 15984:127.0.0.1:5984 codebam@nixos-server-persistent`) and
   run a one-shot CouchDB replication from desktop `obsidiannotes` to the
   persistent database (source `http://admin:<admin>@127.0.0.1:5984/obsidiannotes`,
   target `http://admin:<admin>@127.0.0.1:15984/obsidiannotes`) using
   `/_replicate` with credentials supplied via private files/env rather than
   pasted into shell history or logs. (Alternatively restore the latest R2
   dump after provisioning credentials.) Verify `_all_docs` counts and
   `_active_tasks` completion; schedule a quiet window for the final delta.
3. Add an outbound cloudflared tunnel route for `obsidian.codebam.ca` on the
   persistent host (mounting tunnel credentials through SOPS; the unused
   `cloudflared-tunnel-credentials-server` secret already exists in
   `secrets/secrets.yaml`, or create a dedicated tunnel credential), then
   move the Cloudflare DNS record/CNAME to that tunnel. Do not remove the
   desktop route until the persistent endpoint passes an authenticated
   `livesync` request; then update Obsidian devices' remote URL only after
   validation. Rotate the shared `couchdb-admin-password`/`livesync-password`
   separately later if the two instances should not share credentials.

## Nightly Obsidian CouchDB backup to Cloudflare R2

### Architecture

`persistent-server/configuration/obsidian-backup.nix` adds a systemd timer
(`obsidian-couchdb-backup.timer`, daily `02:30` system time, `Persistent =
true`, 15 min randomized delay) running `obsidian-couchdb-backup.service` as a
oneshot. The script:

1. Dumps `http://127.0.0.1:5984/obsidiannotes/_all_docs?include_docs=true&attachments=true`
   through the CouchDB HTTP API (consistent view including docs and base64
   attachments; never copies live database/WAL files), streams it through
   `gzip -9`, verifies gzip integrity, and writes
   `/srv/backups/obsidian-couchdb/obsidiannotes-<UTC timestamp>.json.gz`.
2. Uploads with `rclone copyto` to the R2 bucket/prefix, using a root-only
   rclone config assembled from SOPS placeholders:
   bucket `obsidian-livesync-backups`, prefix `nixos-server/obsidiannotes`,
   endpoint `https://5e7670a7340327298ac4d77ab58b1893.r2.cloudflarestorage.com`
   (rendered from `cloudflare-account-id`, which matches the account ID),
   region `auto`, provider `Cloudflare`, `no_check_bucket = true`, S3 `copyto`.
3. Prunes local dumps older than `keepDays` (default 7) and removes remote
   objects matching `obsidiannotes-*.json.gz` older than 7 days via
   `rclone delete --min-age 7d` (after a successful upload). The bucket also
   carries a 7-day lifecycle (`expire-7-days` = 604800s plus default multipart
   abort 7d) as a second retention guard.
4. Fails loudly: any CouchDB curl failure, gzip/integrity failure, rclone
   upload failure, or retention failure exits non-zero with an
   `obsidian-couchdb-backup: ERROR: ...` journal line, keeping the local dump
   for inspection on upload failure. Secrets are passed via root-only
   EnvironmentFile/rclone config, never argv/journal.

Default options (`services."obsidian-couchdb-backups"`):

| option | default |
| --- | --- |
| `enable` | `true` (active once both R2 secret keys exist) |
| `bucket` | `obsidian-livesync-backups` |
| `prefix` | `nixos-server/obsidiannotes` |
| `localDir` | `/srv/backups/obsidian-couchdb` |
| `keepDays` | `7` |
| `schedule` | `*-*-* 02:30:00` |
| `rcloneRemote` | `couchdb-r2` |

**Gating:** the service and timer units are generated as disabled
(`enable = false`, empty `wantedBy`) until *both*
`r2-obsidian-backups-access-key-id` and
`r2-obsidian-backups-secret-access-key` are present in `secrets/secrets.yaml`
(checked without decrypting, same `sopsKeyNames` pattern as `sops.nix`). Those
exact keys are already in `secrets/secrets.yaml` at commit `255ea1b`; this
feature branch predates that commit, so its own worktree evaluation keeps the
units disabled, and the next rebuild after merging with master enables them
and the SOPS credential templates automatically. `cloudflare-account-id` is
already mounted and required.

Restore sketch: download a dump with `rclone copyto`, decompress, and import
the `rows[].doc` objects into a fresh `obsidiannotes` via CouchDB `_bulk_docs`
(translating `{rows:[...]}` to `{docs:[...]}`), or keep the dump as the
disaster-recovery source; bootstrap recreates `_users`/`livesync` and
`_security`.

### Manager R2 status and steps (already provisioned)

The bucket, lifecycle, and R2 credentials were created by the manager on
2026-12-18 and the two SOPS keys are already in `secrets/secrets.yaml` (commit
`255ea1b`); do **not** re-add or edit them here.

- Bucket: `obsidian-livesync-backups` — ENAM, default jurisdiction, lifecycle
  `expire-7-days` (604800s) plus default multipart abort 7 days.
- Endpoint: `https://5e7670a7340327298ac4d77ab58b1893.r2.cloudflarestorage.com`
  (`cloudflare-account-id` matches this account ID), region `auto`.
- SOPS keys already present in `secrets/secrets.yaml`:
  - `r2-obsidian-backups-access-key-id` — R2 API token Access Key ID
  - `r2-obsidian-backups-secret-access-key` — R2 API token Secret Access Key
  - `cloudflare-account-id` — existing SOPS key (`cf` uses the same account)

For reference/rotation, the bucket can be inspected or recreated with `cf`
(from a machine with `CLOUDFLARE_API_TOKEN` / `CLOUDFLARE_ACCOUNT_ID`):

```sh
cf r2 buckets get obsidian-livesync-backups
# only if recreating from scratch:
# cf r2 buckets create --name obsidian-livesync-backups
```

The R2 API token scoped to this bucket has Object Read & Write; its Access Key
ID and Secret Access Key are the values under the two SOPS keys above. If a
token is rotated later, update only those two keys with `sops
secrets/secrets.yaml` and rebuild — do not commit plaintext or paste them into
chat/logs. The backup module picks up the exact key names automatically.

After the host is provisioned/merged and the persistent age key is enrolled
and re-wrapped (see section 2), verify the backup:

```sh
systemctl list-timers obsidian-couchdb-backup.timer
systemctl start obsidian-couchdb-backup.service
journalctl -u obsidian-couchdb-backup.service --no-pager
```

The expected remote layout is
`couchdb-r2:obsidian-livesync-backups/nixos-server/obsidiannotes/obsidiannotes-<timestamp>.json.gz`.

## Off-box restic backup (R2)

`persistent-server/configuration/restic-backup.nix` activates once three SOPS
keys exist: `restic-r2-access-key-id`, `restic-r2-secret-access-key`, and
`restic-password`. The repository is the Cloudflare R2 bucket
`nixos-server-backups`, addressed as
`s3:https://<cloudflare-account-id>.r2.cloudflarestorage.com/nixos-server-backups`.

- Daily timer at `03:15` (+15 min jitter), service
  `restic-backups-nixos-server.service`.
- Paths: `/srv/git`, `/srv/hermes`, `/srv/backups/obsidian-couchdb`, plus
  WAL-safe `sqlite3 .backup` snapshots of Hermes state/kanban/cron DBs and
  every profile DB staged under `/run/restic-backups-nixos-server/sqlite`.
- Retention: keep daily 14, weekly 8, monthly 12; `--exclude-caches`;
  `MemoryMax=1G`.
- The bucket and its S3 credentials were created on 2026-12-19. The current
  access key ID / secret are the existing Cloudflare API token's ID and the
  SHA-256 of its value (R2's S3-compatible derivation), so they inherit that
  token's R2 scope. Swap them for a dedicated R2 token from the dashboard if
  finer scoping is wanted (update only those two SOPS keys and rebuild).
- Verify: `run0 systemctl start restic-backups-nixos-server.service` then
  `journalctl -u restic-backups-nixos-server -n 30`. The first run initialized
  the repository and saved a snapshot of 577 files (~95 MiB, 44 MiB stored).

## Hermes role and future messaging migration

`services.hermes.role = "compute"` is set in
`persistent-server/configuration/default.nix`, matching the ephemeral
`nixos-server`. `home/hermes.nix`/`home/agents.nix` treat the persistent host
as a server (`isServer`) so Hermes gateway, CLI, webapp (served at
`https://hermes.codebam.ca` via its cloudflared tunnel -> loopback nginx ->
`127.0.0.1:9119`), profiles, plugins, and agent tooling are installed, while
Telegram, desktop-only cron/merge scheduling, Matrix bridge, and the
cloudflared tunnel stay on `nixos-desktop`. `nixos-desktop` keeps
`https://nixos-desktop.tail7d7a2.ts.net/hermes` over tailscale-serve-nginx
(loopback nginx -> `127.0.0.1:9119`).
The persistent server's SOPS module intentionally has no Telegram/Matrix/tunnel
secret. A later deliberate migration (if desired) must flip the role, move
Telegram tokens/cron/tunnel configuration, and rebuild both hosts — not done
here.

### Hermes limits for the 32 GiB Hetzner cx53 host

`home/hermes.nix` distinguishes the persistent `nixos-server` from the
larger ephemeral `nixos-server-ephemeral`:

| setting | persistent (32 GiB) | ephemeral `nixos-server-ephemeral` | desktop |
| --- | --- | --- | --- |
| `TERMINAL_LOCAL_MEMORY_MAX_MB` (`hermesEnv` + gateway `90-nix.conf`) | `4096` | `4096` | `2048` |
| `CARGO_BUILD_JOBS` (`hermesEnv` + gateway `90-nix.conf`) | `8` | `12` | `2` |
| Bubblewrap plugin `memory_mb` | `4096` | `4096` | `4096` |
| `kanban.max_in_progress` | `12` | `24` | `18` |
| `kanban.max_in_progress_per_profile` | `6` | `12` | `4` |
| `hermes-gateway.service` `MemoryMax` | `24G` | `48G` | `48G` |

The 12 workers × 4 GiB command cap, 24G gateway cgroup cap, and shared 50%
zram swap keep the durable host responsive on 32 GiB RAM. Nix build
concurrency on the persistent host is `max-jobs = 8`, `cores = 2`, with
`min-free = 16 GiB` / `max-free = 32 GiB` GC bounds on the 320 GiB root disk.
The ephemeral server and desktop keep their existing large-host values.

### Data paths under `/srv`

- `/srv/git` — git repositories (`Viewport`, `hermes-skills`, ...);
  `~/Documents/git` is symlinked here by Home Manager activation, so
  `~/Documents/git/Viewport`, `CARGO_TARGET_DIR`, merge-train, kanban
  bootstrap, and skills paths resolve here.
- `/srv/hermes/workspaces` — Hermes Kanban worker workspaces;
  `~/.hermes/kanban/workspaces` is symlinked here.
- `/srv/couchdb` — CouchDB state (owned by the CouchDB service).
- `/srv/obsidian/livesync-db` — headless LiveSync mirror state.
- `/srv/backups/obsidian-couchdb` — local R2 backup staging (root-owned).

All of these live on the main disk's `/srv` directory (the block volume was
detached and deleted on 2026-12-19). The directories owned by `codebam` are
created at boot by `persistent-server/configuration/data-layout.nix`.

## Historical provisioning + cutover status (2026-12-18, superseded by the Hetzner cx33/cx43 moves)

- **Deployed:** Vultr Toronto `yto`, `vc2-2c-4gb` (2 vCPU / 4 GiB / 80 GB local
  SSD) + 200 GB premium block volume `/dev/sdb` (ext4 label `data`, `/srv`),
  instance `c8d25325-6e14-45dc-ba25-ee1b20693128`, public `149.248.59.69`,
  tailnet `100.122.147.18`; NixOS 27.05 installed via Debian 13 trampoline.
  SOPS age key generated and enrolled (`ac93646`); `d7a9378` fixed fresh-host
  Home Manager activation by materializing runtime scripts via `builtins.path`.
- **Obsidian cutover complete:** one-shot replication copied 432 docs from the
  desktop to the persistent `/srv/couchdb`; both `obsidian.codebam.ca` and
  `hermes.codebam.ca` CNAMEs moved to the persistent tunnel
  `hermes-telegram-server` (`94f313ae-dda9-4ed8-bac3-708efdc20d50`) at
  2026-12-18 22:09 EST. Public validation: LiveSync auth 200 (432 docs),
  Hermes `/` 302 -> `/login` 200; tunnel healthy with origin `149.248.59.69`.
  Desktop CouchDB service/route and desktop ingress for both hostnames were
  removed (`8d5d340`); `/var/lib/couchdb` preserved for rollback. The desktop
  connector now serves only `llm.codebam.ca` only.
- **Hermes webapp:** persistent host sets `services.hermes.allowPublicWebapp =
  true` and `webapp.public_url = https://hermes.codebam.ca`
  (`persistent-server/configuration/cloudflared.nix`, `96e17c9`); nginx vhost
  loopback proxies to `127.0.0.1:9119`. Role remains `compute` (no Telegram
  mount). Desktop retains its tailnet webapp at
  `https://nixos-desktop.tail7d7a2.ts.net/hermes` (nginx proxy to
  `127.0.0.1:9119`).
- **Backups:** R2 backup verified with real data (`obsidiannotes-20261219T030239Z.json.gz`,
  184 KB); timer daily ~02:38 EST. Public :22 closed (`23aea60`).
- **Still open:** optional removal of unused OVH credentials after refund;
  populate `/srv/git`; review Vultr auto-pay/credit (~$27.20/mo).
