# `nixos-server-persistent` — persistent OVH VPS (own CouchDB + R2 backup)

Pre-provisioning configuration for the persistent server that will replace
the ephemeral Hetzner `nixos-server` for durable work (Hermes, its own
Obsidian Self-hosted LiveSync CouchDB, and a nightly CouchDB dump to
Cloudflare R2). OVH VPS-3 2027 has been ordered through the CA API and is
still processing (no instance/IP/disk details yet); this tree evaluates and
builds now, and host installation/migration happens later. The R2 bucket and
its SOPS credentials are already provisioned (see below).

## Decisions and target

- **Target:** OVH VPS-3 2027 — 6 vCPU, 12 GB RAM, 100 GB root disk +
  200 GB data disk. OVH API CA endpoint `https://api.ca.ovhcloud.com/1.0`
  was validated for the account; `/vps` returned `[]` at provisioning check
  time (2026-12-18), so no IP or image details exist yet.
- **Hostname:** `nixos-server-persistent`; new flake output
  `nixosConfigurations.nixos-server-persistent` in `flake.nix`.
- **No impermanence / no `/persistent`:** standard NixOS filesystem layout.
  The root disk holds the OS; the second 200 GB disk is mounted at `/srv` for
  CouchDB state (`/srv/couchdb`) and local backup staging
  (`/srv/backups/obsidian-couchdb`).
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
  change.
- **SSH bootstrap key:** a new post-quantum
  `ssh-mldsa44-ed25519` key generated at
  `~/.ssh/id_mldsa44_ed25519_nixos_server_persistent.pub`
  (`SHA256:Y+5FHdo8NK4TAEmxFobSAxtzcROmiOuFchfac8ZHHJ0`,
  comment `nixos-server-persistent@nixos-desktop`) is pinned in the host's
  `users.users.codebam.openssh.authorizedKeys.keys` alongside the fleet keys.
  The private half never leaves the operator machine.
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
- **Disk device assumption:** OVH virtio-blk disks appear as `/dev/vda`
  (100 GB root) and `/dev/vdb` (200 GB data). Both are declared once in
  `persistent-server/configuration/disks.nix` as
  `nixosServerPersistent.rootDisk` / `.dataDisk`; check `lsblk` on the
  provisioned Debian box and adjust those two values before running
  `nixos-anywhere` if OVH exposes `/dev/sda`/`/dev/sdb`.

## Host layout

| Path | Purpose |
| --- | --- |
| `flake.nix` `nixosConfigurations.nixos-server-persistent` | host composition |
| `persistent-server/configuration/default.nix` | imports, role, SSH firewall override |
| `persistent-server/configuration/disks.nix` | root/data block device options |
| `persistent-server/configuration/disko.nix` | install-time GPT layout: hybrid `bios_grub` + ESP + ext4 `nixos` on root disk; ext4 `data` on data disk; `disko.enableConfig = false` |
| `persistent-server/configuration/boot.nix` | GRUB hybrid BIOS/UEFI on root disk; mounted labels `nixos` (`/`), `ESP` (`/boot`), `data` (`/srv`); no preservation |
| `persistent-server/configuration/networking.nix` | virtio DHCP networkd, hostname, firewall, desktop hosts pin |
| `persistent-server/configuration/nix.nix` | 6 vCPU / 12 GB build concurrency and trusted user |
| `persistent-server/configuration/sops.nix` | persistent host age identity, coding-agent/CouchDB/R2 secrets and Hermes templates |
| `persistent-server/configuration/users.nix` | appends the new ML-DSA public key to the reused server user config |
| `persistent-server/configuration/couchdb.nix` | moves CouchDB state to `/srv/couchdb` and requires the `/srv` mount |
| `persistent-server/configuration/obsidian-backup.nix` | optional R2 backup templates/service/timer and options |
| `persistent-server/configuration/obsidian-backup.sh` | dump → gzip → upload → retention script |
| `modules/services/obsidian-livesync.nix` | shared loopback CouchDB, LiveSync bootstrap, SOPS templates, `obsidian.codebam.ca` nginx vhost (moved from desktop-only; desktop import updated) |

`/srv` is a required mount (`fileSystems."/srv"`). If the 200 GB disk is
missing or misnamed, the host will not silently initialise an empty CouchDB on
the root disk; CouchDB and the backup unit also carry
`RequiresMountsFor = [ "/srv" ... ]`.

### Build and eval gates (before OVH exists)

```sh
nix eval --raw .#nixosConfigurations.nixos-server-persistent.config.system.build.toplevel.drvPath
nix eval --raw .#nixosConfigurations.nixos-server.config.system.build.toplevel.drvPath
nix eval --raw .#nixosConfigurations.nixos-desktop.config.system.build.toplevel.drvPath
nix build --no-link .#checks.x86_64-linux.lint
nixos-rebuild build --flake .#nixos-server-persistent --cores "$(nproc)"
nixos-rebuild build --flake .#nixos-desktop --cores "$(nproc)"
```

No `nixos-rebuild switch`, `boot`, or `test` is valid until OVH provisioning.

## Provisioning runbook (pending OVH VPS readiness)

The OVH VPS-3 2027 is ordered and still processing; no OVH IP/disk image
details exist yet and no NixOS install has been attempted. The R2 bucket
`obsidian-livesync-backups` and its credentials were provisioned separately
by the manager and the SOPS keys are already committed to `secrets/secrets.yaml`
(commit `255ea1b`); nothing below creates or edits those secrets.

### 1. Create the host and operating system

- Provision **OVH VPS-3 2027** (6 vCPU / 12 GB RAM) with a **Debian 13 minimal**
  image on the 100 GB disk and the 200 GB disk attached; if OVH does not offer
  Debian 13 minimal for the order flow, use **Debian 12 minimal** as the
  fallback. Debian minimal is the recommended trampoline for `nixos-anywhere`
  (small, current userland, kexec-supported). It is chosen over a custom OVH
  image because it gives a predictable `/dev/vda` + `/dev/vdb` block layout
  and no preinstalled server stack. (Wait for `/vps` to return the instance
  and capture its IPv4/disk details before running this section.)
- OVH may require a root password when ordering. Generate a strong temporary
  password at provisioning time (e.g. `openssl rand -base64 24`), enter it in
  the OVH order form, and **do not store or commit it**. If OVH accepts an SSH
  public key for the instance, supply
  `~/.ssh/id_mldsa44_ed25519_nixos_server_persistent.pub` instead; otherwise
  log in once with the temporary password and add that public key to Debian
  `/root/.ssh/authorized_keys` (remove the password login afterwards). The
  temporary password ends when NixOS boots; this host's `root` has no SSH
  password login.
- Confirm the disks before installing:

  ```sh
  ssh -i ~/.ssh/id_mldsa44_ed25519_nixos_server_persistent root@<OVH_IPV4> \
    'lsblk -o NAME,SIZE,MODEL,TYPE'
  ```

  Expect 100 GB and 200 GB disks. If device names differ from `/dev/vda` /
  `/dev/vdb`, edit `persistent-server/configuration/disks.nix`, commit, and
  build before continuing. `disko` will wipe both disks.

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
git-based flake sees them; merge `wt/nixos-server-persistent` first):

```sh
nix run nixpkgs#nixos-anywhere -- \
  --flake /path/to/checkout#nixos-server-persistent \
  --extra-files "$extra" \
  -i ~/.ssh/id_mldsa44_ed25519_nixos_server_persistent \
  root@<OVH_IPV4>
```

Default phases are `kexec,disko,install,reboot`. `disko` creates GPT on the
100 GB root disk (`bios_grub` + 512 MiB ESP labelled `ESP` + ext4
`nixos` filling the rest) and GPT + ext4 labelled `data` on the 200 GB disk
mounted at `/srv`. GRUB is installed for both SeaBIOS and UEFI from
`disks.nix`'s `rootDisk`. Keep the temporary root password out of shell
history/logs.

After reboot verify (public key-only SSH while `openFirewall` is true):

```sh
ssh -i ~/.ssh/id_mldsa44_ed25519_nixos_server_persistent codebam@<OVH_IPV4> \
  'hostname; findmnt / /boot /srv; systemctl status sops-install-secrets tailscale-join couchdb couchdb-livesync-bootstrap --no-pager'
ssh codebam@nixos-server-persistent 'hostname; tailscale status'
```

`tailscale-join` should join as `nixos-server-persistent` with `tag:server`.
Once tailnet SSH is verified, close public 22 by removing/overriding
`services.openssh.openFirewall = true` in
`persistent-server/configuration/default.nix`, committing, and rebuilding.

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
200 GB disk instead of the root disk. The desktop instance keeps its
`/var/lib/couchdb` path and its tunnel; this is a new, initially empty
database, not a change to the desktop instance.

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

Do not point `obsidian.codebam.ca` at this host yet. When ready:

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
   bucket `obsidian-livesync-backups`, prefix `nixos-server-persistent/obsidiannotes`,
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
| `prefix` | `nixos-server-persistent/obsidiannotes` |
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
`couchdb-r2:obsidian-livesync-backups/nixos-server-persistent/obsidiannotes/obsidiannotes-<timestamp>.json.gz`.

## Hermes role and future messaging migration

`services.hermes.role = "compute"` is set in
`persistent-server/configuration/default.nix`, matching the ephemeral
`nixos-server`. `home/hermes.nix`/`home/agents.nix` treat the persistent host
as a server (`isServer`) so Hermes gateway, CLI, webapp (tailnet URL
`https://nixos-server-persistent.tail7d7a2.ts.net/hermes`), profiles, plugins,
and agent tooling are installed, while Telegram, desktop-only cron/merge
scheduling, Matrix bridge, and the cloudflared tunnel stay on `nixos-desktop`.
The persistent server's SOPS module intentionally has no Telegram/Matrix/tunnel
secret. A later deliberate migration (if desired) must flip the role, move
Telegram tokens/cron/tunnel configuration, and rebuild both hosts — not done
here.

## What remains blocked until OVH provisioning

- OVH VPS-3 2027 is ordered (CA API `https://api.ca.ovhcloud.com/1.0`
  validated) but still processing; `/vps` returns `[]`, so there is no IP or
  disk image yet. No host switch/install has been attempted.
- The persistent host's age key is not generated/enrolled in `.sops.yaml`
  (manager step above) and `secrets/viewport-deploy-key.yaml` has not been
  re-wrapped for it; re-run `sops updatekeys` on `secrets/secrets.yaml` (which
  now includes the R2 keys) and `secrets/viewport-deploy-key.yaml` after
  enrolling the persistent recipient. Until that happens first boot cannot
  decrypt secrets.
- R2 is ready: bucket `obsidian-livesync-backups`, endpoint
  `https://5e7670a7340327298ac4d77ab58b1893.r2.cloudflarestorage.com`, region
  `auto`, lifecycle 7 days, and both exact SOPS keys are in
  `secrets/secrets.yaml` at commit `255ea1b`. This branch predates that commit;
  after merging master the backup units enable automatically on rebuild.
- `/dev/vda`/`/dev/vdb` must be confirmed on the provisioned OVH box; adjust
  `persistent-server/configuration/disks.nix` if OVH names them differently.
- Debian 13 minimal is the preferred trampoline; use Debian 12 minimal if OVH
  does not offer 13 minimal when the order is delivered.
- `obsidian.codebam.ca` cutover, CouchDB replication, and tunnel/DNS changes
  are intentionally deferred; the desktop CouchDB/tunnel are untouched.
- After merge, rebuild/lint `nixos-desktop` (shared module import path moved
  and shared server parameterization edited; behavior unchanged) before
  switching the desktop.
