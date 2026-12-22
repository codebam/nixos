# nixos-server — persistent Hetzner cx53 server

Long-lived persistent server for durable work: Hermes gateway (Telegram
**webhook** via `webhook.codebam.ca` + tailnet-only webapp), its own Obsidian
Self-hosted LiveSync CouchDB and headless `obsidian-vault-sync` mirror,
nightly CouchDB dump + off-box restic backups to Cloudflare R2, nixbot CI
(`ci.codebam.ca`), the primary tailnet Nix binary cache (`nix-serve-ng`), and a
4-hourly lock-only `hermes-agent` roll. Runs on a **Hetzner Cloud `cx53`
(`fsn1`)**: 16 vCPU / 32 GiB RAM / 320 GB local SSD (`/dev/sda`, single disk;
`/srv` is on root). Rescaled in place from `cx33` via `cx43` on 2026-12-19
(same server id `181652087`, IPv4 `167.233.239.24`, Tailscale
`100.72.128.18`); the former cloud volume was detached and deleted once its
data moved onto the main disk. Historical details are in `## History
(superseded)` at the bottom.

## Current state and operations

### Host and storage

- **Target:** Hetzner Cloud `cx53` (`fsn1`) — 16 vCPU, 32 GiB RAM, 320 GB
  local SSD.
- **Single-disk storage:** `persistent-server/configuration/disko.nix` (GPT on
  `/dev/sda`: 1 MiB `bios_grub` EF02 + 512 MiB ESP vfat label `ESP` mounted
  `/boot` + ext4 label `nixos` mounted `/`, `disko.enableConfig = false`).
  `persistent-server/configuration/boot.nix` uses hybrid GRUB on `rootDisk`,
  `growPartition = true`, `/dev/disk/by-label/nixos` (`autoResize = true`) and
  `/dev/disk/by-label/ESP`. `/srv` is a plain directory on `/`; no separate
  cloud volume remains. Live `lsblk` shows `sda1 1M`, `sda2 512M vfat ESP
  /boot`, `sda3 304.7G ext4 nixos /`.
- **Hostname:** `nixos-server` (`persistent-server/configuration/networking.nix:24`);
  flake output `nixosConfigurations.nixos-server` (`flake.nix:402-441`).
  Tailnet IP `100.72.128.18` (`persistent-server/configuration/networking.nix`
  pins peers: `100.101.46.50` = `nixos-desktop`/`nixos-desktop.tail7d7a2.ts.net`,
  `100.94.77.59` = `nixos-steamdeck`/`nixos-steamdeck.tail7d7a2.ts.net`).
- **No impermanence / no `/persistent`:** standard NixOS layout. Data under
  `/srv` (see `## Data paths under /srv`).
- **Profile (flake composition):** `flake.nix:407-441` composes
  `./persistent-server/configuration`, `./server/home.nix`,
  `./home/agents.nix`, `./home/hermes.nix`, `./home/rewrite.nix`,
  `./home/gcp-cloud-build.nix`, `./home/sweep-targets.nix`,
  `./home/merge-train.nix`, `./home/viewport-jobs.nix`,
  `./home/vault-intake-watch.nix`; host-specific files are all under
  `persistent-server/configuration/` (imports listed in
  `persistent-server/configuration/default.nix:3-50`; it does NOT import
  `modules/default.nix`).

### Hermes role, Telegram webhook, and tailnet webapp (Tailscale Serve)

- **Role:** `services.hermes.role = "compute"` and
  `services.hermes.telegramGateway = true`
  (`persistent-server/configuration/default.nix:59-65`). `role = "compute"`
  means this host does **not** run the desktop-owned scheduling cron fleet
  (`hermes-role.nix:27-35`); `telegramGateway = true` is independent of role
  and is owned only by this host. Desktop keeps `role = "messaging"`,
  `telegramGateway = false` (`desktop/configuration/default.nix:28-31`).
- **Telegram (webhook):** `home/hermes.nix:699-718` sets, only when
  `telegramGateway` is true: `TELEGRAM_WEBHOOK_URL=https://webhook.codebam.ca/telegram`,
  `TELEGRAM_WEBHOOK_HOST=127.0.0.1`, `TELEGRAM_WEBHOOK_PORT=8443`, plus
  allowed-user/home-channel settings. The bot token and webhook secret come
  from SOPS (`qwen-bot-telegram-key`, `telegram-webhook-secret`) via the
  `hermes-env` template's conditional block
  (`persistent-server/configuration/sops.nix:143-165`). No nginx hop:
  cloudflared forwards `webhook.codebam.ca` directly to `127.0.0.1:8443`.
- **Webapp (tailnet-only):** `home/hermes.nix:952-959` sets
  `webapp.enabled=true`, `host=127.0.0.1`, `port=9119`,
  `public_url = https://nixos-server.tail7d7a2.ts.net/hermes`. Tailscale Serve:
  - `tailscale-serve-dsh-web` (`server/configuration/services.nix:12-49`):
    `tailscale serve --bg --yes --https=443 http://127.0.0.1:80`; nginx
    loopback vhost `${hostName}.tail7d7a2.ts.net` serves `/dsh/` ->
    `127.0.0.1:3080` and `/hermes/` -> `127.0.0.1:9119/`
    (`server/configuration/services.nix:77-135`).
  - `tailscale-serve-hermes-api` (`server/configuration/services.nix:59-75`):
    `tailscale serve --bg --yes --https=8643 http://127.0.0.1:8642`;
    `home/hermes.nix:1379-1397` advertises
    `gateway.room_link_url = https://nixos-server.tail7d7a2.ts.net:8643` and
    starts `platforms.api_server` on `127.0.0.1:8642` with `API_SERVER_KEY`
    auth.
- **`hermes.codebam.ca` is retired and forbidden:** no cloudflared ingress may
  contain it — asserted in `modules/system/hermes-role.nix:46-58`. Live `dig
  hermes.codebam.ca` has no answer and `https://hermes.codebam.ca/` returns
  `000`.

### Cloudflare tunnel ingress

`persistent-server/configuration/cloudflared.nix:14-28` runs tunnel
`hermes-telegram-server` (id `94f313ae-dda9-4ed8-bac3-708efdc20d50`,
credential `cloudflared-tunnel-credentials-server`), MemoryMax 256M / TasksMax
128 (`lines 30-33`), with **only** these three hostnames (default
`http_status:404`):

| hostname | origin | purpose |
| --- | --- | --- |
| `obsidian.codebam.ca` | `http://127.0.0.1:80` | loopback nginx -> CouchDB `127.0.0.1:5984` |
| `webhook.codebam.ca` | `http://127.0.0.1:8443` | Hermes Telegram webhook listener (direct) |
| `ci.codebam.ca` | `http://127.0.0.1:8010` | nixbot CI |

No public web ports are opened; cloudflared is outbound-only.

### SSH and Tailscale

- **SSH is tailnet-only:** `services.openssh.openFirewall = false`
  (`persistent-server/configuration/default.nix:64`); firewall
  `allowedTCPPorts = []`, `trustedInterfaces = ["tailscale0"]`
  (`networking.nix:40-48`). OpenSSH settings from
  `server/configuration/services.nix:167-179`: `PasswordAuthentication=false`,
  `PermitRootLogin=no`, `KbdInteractiveAuthentication=false`.
- **Authorized keys:** reused `server/configuration/users.nix:3-50` plus this
  host's appended post-quantum key
  (`persistent-server/configuration/users.nix:2-8`, public key file on the
  operator machine `~/.ssh/id_mldsa44_ed25519_nixos_server_persistent.pub`,
  comment `nixos-server-persistent@nixos-desktop`, fingerprint
  `SHA256:Y+5FHdo8NK4TAEmxFobSAxtzcROmiOuFchfac8ZHHJ0`).
- **Tailscale:** joins as `nixos-server` with `tag:server`, `--operator=codebam`,
  `--advertise-exit-node`, `--accept-dns=false`
  (`server/configuration/tailscale.nix:99-106`),
  `services.tailscale.useRoutingFeatures = "both"`, `openFirewall = true`
  (`tailscale.nix:113-133`). `tailscale-join` prefers OAuth client credentials
  (`tailscale-oauth-client-id` + `tailscale-oauth-client-secret`, auth_keys
  scope, `tag:server`) and falls back to `tailscale-authkey`
  (`tailscale.nix:19-87`; conditional secret mounts
  `persistent-server/configuration/sops.nix:123-138`).

### Primary tailnet binary cache (`nix-serve-ng` + `nix-cache-push`)

- `server/configuration/nix-serve.nix:13-50` (imported by
  `persistent-server/configuration/default.nix:30`): `nix-serve-ng` on
  `0.0.0.0:5000`, `secretKeyFile = nix-serve-key` (signs narinfos at serve time
  as `nixos-desktop-1`), `MemoryMax=2G`, `CPUQuota=200%`, `Nice=10`,
  `TasksMax=256`. `modules/system/nix.nix:30-36` makes every other host use
  `http://nixos-server.tail7d7a2.ts.net:5000?priority=25` (nixos-server itself
  omits it).
- Daemon signing is deliberately disabled:
  `nix.settings.secret-key-files = lib.mkForce [ ]`
  (`persistent-server/configuration/binary-cache.nix:64-68`). For paths that
  must leave this host signed (e.g. copy to the GCS S3 cache),
  `nix-cache-push` signs with the same `nix-serve-key` and copies
  (`binary-cache.nix:36-61`): run as root via
  `run0 nix-cache-push <store-path>...` (sops mount is root-only; there is no
  `sudo` on this host). The comment at `binary-cache.nix:29-30` shows `sudo` —
  use `run0`.

### Own CouchDB + Self-hosted LiveSync

`modules/services/obsidian-livesync.nix` is imported **only** by
`persistent-server/configuration/default.nix:20` (the desktop import was
retired with desktop CouchDB in `8d5d340`). It provides:

- loopback-only CouchDB (`127.0.0.1:5984`), `single_node = true`,
  `cluster.n = "1"`, LiveSync limits/CORS, admin password rendered from SOPS
  into a couchdb-owned 0400 `couchdb-admins.ini` template
  (`obsidian-livesync.nix:152-225`);
- `couchdb-livesync-bootstrap.service` (oneshot, `RemainAfterExit = true`,
  `EnvironmentFile` = root-only `couchdb-livesync.env` containing
  `COUCHDB_ADMIN_PASSWORD` and `LIVESYNC_PASSWORD`; `lines 163-174, 236-247`):
  creates `_users` and `obsidiannotes` (201/412), upserts
  `org.couchdb.user:livesync` (GET `_rev` first), sets
  `obsidiannotes/_security` to `admins.names=["admin"], roles=[];
  members.names=["livesync"], roles=[]`, and verifies `livesync` can read the
  DB (`lines 65-149`);
- loopback nginx vhost `obsidian.codebam.ca` (listen `127.0.0.1:80` and
  `[::1]:80`, `allow 127.0.0.1; allow ::1; deny all;`, proxy `127.0.0.1:5984`,
  buffering off, `proxy_read_timeout 3600s`, `client_max_body_size 100m`;
  `lines 249-278`);
- `couchdb.preStart` strips any persisted `[admins]` section from
  `${config.services.couchdb.configFile}` before every start (`lines 227-234`).

Persistent-host override (`persistent-server/configuration/couchdb.nix:6-13`):
`databaseDir`, `viewIndexDir` = `/srv/couchdb`; `logFile =
/srv/couchdb/couchdb.log`; `configFile = /srv/couchdb/local.ini`;
`RequiresMountsFor = ["/srv/couchdb"]`. CouchDB state lives on root under
`/srv/couchdb`; desktop CouchDB/nginx/tunnel ingress is retired.

Headless vault mirror
(`persistent-server/configuration/obsidian-vault-sync.nix`):
`obsidian-vault-sync.service` runs the digest-pinned
`ghcr.io/vrtmrz/livesync-cli@sha256:9830f3cb71fa60b30dcd04031da72f5d926d91b0ece2e576055b5079f8c114f8`
(comment names 1.0.57-cli) with `/srv/obsidian/livesync-db:/data` and
`/home/codebam/Documents/notes:/vault`, settings composed at
`/run/obsidian-livesync/settings.json` from
`obsidian-livesync-e2ee-passphrase`,
`obsidian-livesync-id-derivation-key-encrypted` and `livesync-password` (lines
7, 56-58, 83-145). It creates `.obsidian/` in the mirror because obsidian-mcp
requires an initialized vault.

SOPS secrets used by CouchDB/LiveSync
(`persistent-server/configuration/sops.nix:76-87`):
`couchdb-admin-password`, `livesync-password`,
`obsidian-livesync-e2ee-passphrase`,
`obsidian-livesync-id-derivation-key-encrypted`.

### Nightly CouchDB dump to Cloudflare R2

See `## Nightly Obsidian CouchDB backup to Cloudflare R2` below. Active: both
R2 keys exist in `secrets/secrets.yaml`, timer/service enabled (verified live).

### Off-box restic backup to Cloudflare R2

See `## Off-box restic backup (R2)` below. Active: all three restic keys exist;
`restic-backups-nixos-server.timer` active/enabled.

### `hermes-main-build` timer (4-hourly lock-only roll)

`persistent-server/configuration/hermes-main-build.nix` +
`hermes-main-build.sh`:

- **Timer** (`hermes-main-build.nix:48-57`): `OnCalendar = "*-*-* 00,04,08,12,16,20:17:00"`
  (00:17/04:17/08:17/12:17/16:17/20:17 local), `Persistent = true`,
  `RandomizedDelaySec = "10m"`.
- **Service** (`hermes-main-build.nix:30-46`): system oneshot, `User=codebam`,
  `Group=users`, `WorkingDirectory=/home/codebam/nixos`,
  `RequiresMountsFor=/srv`, `Nice=10`, `IOSchedulingClass=idle`,
  `TimeoutStartSec=30m`, after `network-online.target`.
- **What it does** (`hermes-main-build.sh:23-63`): `cd /home/codebam/nixos`;
  `flock -n 9` on `/tmp/hermes-main-build.lock` (skip if held);
  `git fetch --quiet origin`; refuse if worktree dirty or `origin/master` is not
  an ancestor of `HEAD`; back up `flake.lock`; read
  `nodes.hermes-agent.locked.rev`; `nix flake update hermes-agent` (fetch-only,
  no builds); if changed, `git add -- flake.lock` and commit on the current
  branch (`master` in this checkout) with `--no-verify -m "flake: roll
  hermes-agent to main <rev12>\n\nLock-only roll by hermes-main-build (every 4
  hours); no build gate and\nthe running gateway is unchanged until the next
  deliberate switch."`; push `git push origin HEAD` over HTTPS (gh credentials,
  `GIT_TERMINAL_PROMPT=0`) with SSH fallback `ssh -i
  /home/codebam/.ssh/id_ed25519 -o IdentitiesOnly=yes`; push failure is
  reported loudly and the lock commit stays local for next run. No `git pull
  --rebase`. Never switches or builds; deployment stays a deliberate
  `nixos-rebuild switch`.

### nixbot CI (`ci.codebam.ca`)

`persistent-server/configuration/nixbot.nix` (**enabled**, line 77;
`inputs.nixbot` flake module wired in `flake.nix:413`, input pinned
`github:Mic92/nixbot/21b4bfd2c669e576d98c4ebe7587671d1c4c59fc` at
`flake.nix:120-123`):

- hostname `ci.codebam.ca` (line 80), loopback port `8010` (86),
  `useHTTPS = true` (87), `nginx.enable = false` (88); reached only via the
  cloudflared ingress `ci.codebam.ca -> 127.0.0.1:8010` (`cloudflared.nix:22`).
- `admins = ["github:codebam"]` (92), `buildSystems = ["x86_64-linux"]` (94),
  `buildConcurrency = 4` (101), `buildMaxSilentTime = 3600` (105),
  `buildTimeout = 21600` (111), `evalConcurrency = 1` (112),
  `evalWorkerCount = 2` (118), `evalMaxMemorySize = 8192` (119); assertions
  cap build concurrency at 4 and eval workers × memory at 16384 MiB (54-74).
- GitHub App `nixbot-codebam` appId `6322095` (129, installed on
  `codebam/nixos` only), key files `nixbot-github-app-key` (130),
  `nixbot-github-webhook-secret` (131), `nixbot-oauth-secret` (133), OAuth
  client id `Iv23liyHh8VtR63EAw3T` (132);
  `database.createLocally = true` (143); `packages.nix-eval-jobs` pinned to
  upstream's package (139) because the host Lix overlay replaces
  `pkgs.nix-eval-jobs` with a Lix build upstream says nixbot cannot use
  (comments 34-49).
- Builds `.#checks` (plus `herculesCI` outputs when present); repos without
  checks (`viewport`, `viewport-vulkan` at declaration time) get no nixbot
  builds, so nixbot complements rather than replaces their GitHub Actions
  (comments 50-53).
- First-run project enablement is a web UI step as admin (comments 160-161).
  Live: `nixbot` unit active/enabled; `https://ci.codebam.ca/health` and `/`
  both return 200.

### SOPS age identity and key layout

- Age key file `/var/lib/sops-nix/key.txt`, `generateKey = true` (fallback
  only), `sshKeyPaths = []`
  (`persistent-server/configuration/sops.nix:34-38`). The enrolled identity
  `nixos-server-persistent-pq` is in `.sops.yaml` (anchor line 7; included in
  `secrets/viewport-deploy-key.yaml$` rule lines 33-37 and `secrets/.*.yaml$`
  rule 38-48). The private key is kept outside the repo (docs historical:
  `~/.config/sops/age/nixos-server-persistent.txt`).
- Mounted secrets (`persistent-server/configuration/sops.nix:40-138`): user
  password verifiers (`root-hashed-password`, `codebam-hashed-password`),
  model/agent API keys (OpenRouter, DeepSeek, Qwen, OpenCode Go + #2, NanoGPT,
  Llama, Gemini platform + AI Studio, Tavily, Context7, Cloudflare, QuFlip,
  email, Google Calendar OAuth), `hcloud-token`,
  `hermes-webapp-password`/`-secret`, `couchdb-admin-password`,
  `livesync-password`, `obsidian-livesync-e2ee-passphrase`,
  `obsidian-livesync-id-derivation-key-encrypted`, `qwen-bot-telegram-key`,
  `telegram-webhook-secret`, `api-server-key`, `viewport-deploy-key`
  (separate `secrets/viewport-deploy-key.yaml`),
  `cloudflared-tunnel-credentials-server`, `nixbot-github-app-key`,
  `nixbot-github-webhook-secret`, `nixbot-oauth-client-id`,
  `nixbot-oauth-secret`; conditional (only if present in `secrets.yaml`, via
  `sopsKeyNames`): `tailscale-oauth-client-id`,
  `tailscale-oauth-client-secret`, `tailscale-authkey`,
  `r2-obsidian-backups-access-key-id`,
  `r2-obsidian-backups-secret-access-key`. Restic keys are declared in
  `restic-backup.nix:26-37`.
- Templates: `hermes-env` (143-165), `hermes-profile-archiver-env`,
  `hermes-profile-scout-env`, `hermes-profile-steward-env`,
  `hermes-profile-fixer-env`, `hermes-profile-watcher-env` (167-229); CouchDB
  templates live in `modules/services/obsidian-livesync.nix`; backup templates
  in `obsidian-backup.nix`; restic env template in `restic-backup.nix`.

## Host layout

| Path | Purpose |
| --- | --- |
| `flake.nix` (`nixosConfigurations.nixos-server`, lines 402-441) | host composition + `inputs.nixbot.nixosModules.nixbot` |
| `persistent-server/configuration/default.nix` | explicit imports; `role = "compute"`, `telegramGateway = true`, `openssh.openFirewall = false` |
| `persistent-server/configuration/disks.nix` | `nixosServerPersistent.rootDisk` option (default `/dev/sda`) |
| `persistent-server/configuration/disko.nix` | install-time GPT on `/dev/sda`: `bios_grub` 1M EF02 + 512M ESP label `ESP` + ext4 label `nixos`; `disko.enableConfig = false` |
| `persistent-server/configuration/boot.nix` | hybrid GRUB on `rootDisk`; mounts label `nixos` `/` (ext4 `autoResize`) and `ESP` `/boot`; `growPartition`; no preservation |
| `persistent-server/configuration/data-layout.nix` | boot tmpfiles: `/srv` (0755 root:root), `/srv/git`, `/srv/hermes`, `/srv/hermes/workspaces` (0755 codebam:users) |
| `persistent-server/configuration/networking.nix` | hostname `nixos-server`; networkd DHCPv4 + IPv6 RA; hosts pins `100.101.46.50` desktop and `100.94.77.59` steamdeck; nftables; firewall `allowedTCPPorts=[]`, trusted `tailscale0` |
| `persistent-server/configuration/nix.nix` | `max-jobs=4`, `cores=4`, GC `min-free=16 GiB` / `max-free=32 GiB`, `trusted-users=["codebam"]` |
| `persistent-server/configuration/binary-cache.nix` | forces `secret-key-files=[]`; installs `nix-cache-push` (signs with `nix-serve-key`, copies) |
| `persistent-server/configuration/sops.nix` | age key `/var/lib/sops-nix/key.txt`, `generateKey=true`; all mounted secrets + `hermes-env` and per-profile env templates |
| `persistent-server/configuration/users.nix` | appends `nixos-server-persistent@nixos-desktop` ML-DSA public key |
| `persistent-server/configuration/couchdb.nix` | CouchDB dirs `/srv/couchdb`, log `/srv/couchdb/couchdb.log`, config `/srv/couchdb/local.ini`, `RequiresMountsFor=[/srv/couchdb]` |
| `persistent-server/configuration/cloudflared.nix` | tunnel `hermes-telegram-server` ingress: `obsidian.codebam.ca` :80, `webhook.codebam.ca` :8443, `ci.codebam.ca` :8010; 404 default; 256M/128 tasks |
| `persistent-server/configuration/obsidian-backup.nix` + `.sh` | R2 CouchDB dump options, service, timer (02:30 + 15m jitter), root-only templates, dump/prune script |
| `persistent-server/configuration/restic-backup.nix` | R2 restic `nixos-server-backups`, paths, sqlite staging, 03:15 timer (15m jitter), `MemoryMax=1G` |
| `persistent-server/configuration/obsidian-vault-sync.nix` | digest-pinned livesync-cli podman `daemon`; `/srv/obsidian/livesync-db` + `~/Documents/notes` mirror; settings generator |
| `persistent-server/configuration/hermes-main-build.nix` + `.sh` | 4-hourly lock-only `hermes-agent` roll (00/04/08/12/16/20:17 + 10m jitter), system service User=codebam |
| `persistent-server/configuration/nixbot.nix` | nixbot CI `ci.codebam.ca:8010`, GitHub App 6322095, builds `.#checks`, caps 4 builds / 1 eval / 2×8 GiB |
| `modules/services/obsidian-livesync.nix` | loopback CouchDB, LiveSync bootstrap, SOPS templates, `obsidian.codebam.ca` loopback nginx vhost (imported by this host only) |

## Verification and operations runbook (current)

Build/eval gates (run from the repo checkout; no switch needed to evaluate):

```sh
nix eval --raw .#nixosConfigurations.nixos-server.config.system.build.toplevel.drvPath
nix eval --raw .#nixosConfigurations.nixos-desktop.config.system.build.toplevel.drvPath
nix build --no-link .#checks.x86_64-linux.lint
nixos-rebuild build --flake .#nixos-server --cores "$(nproc)"
nixos-rebuild build --flake .#nixos-desktop --cores "$(nproc)"
```

Live service checks (all read-only; expected `active` / `enabled`):

```sh
for u in couchdb couchdb-livesync-bootstrap obsidian-vault-sync \
  cloudflared-tunnel-hermes-telegram-server nginx tailscaled nix-serve nixbot \
  hermes-main-build.timer obsidian-couchdb-backup.timer restic-backups-nixos-server.timer; do
  printf '%-45s active=%s enabled=%s\n' "$u" "$(systemctl is-active "$u")" "$(systemctl is-enabled "$u")"
done
XDG_RUNTIME_DIR=/run/user/1000 systemctl --user is-active hermes-gateway xerj xerj-autoindex-notes vault-intake-watch
```

HTTP/tunnel checks (unauthenticated, read-only): `https://obsidian.codebam.ca/` -> `401`; `https://webhook.codebam.ca/` -> `404` on bare `/` (telegram webhook path is `/telegram`); `https://ci.codebam.ca/health` -> `200`; `https://ci.codebam.ca/` -> `200`; `https://hermes.codebam.ca/` must NOT resolve (`000`, no DNS answer).

CouchDB/bootstrap probe (never prints secrets; sources the root-only env in a subshell):

```sh
systemctl status couchdb couchdb-livesync-bootstrap
journalctl -u couchdb-livesync-bootstrap --no-pager
run0 nginx -T 2>/dev/null | grep -A8 'server_name obsidian.codebam.ca'
run0 bash -lc 'set -a; . /run/secrets/rendered/couchdb-livesync.env; set +a;
  curl -fsS -u "admin:$COUCHDB_ADMIN_PASSWORD" http://127.0.0.1:5984/_up'
```

Nix cache push (root-only key; run via `run0`, no `sudo` on this host):

```sh
run0 nix-cache-push /nix/store/<hash>-<name>
```

`--to <store-url>` copies to another store; the helper does not configure AWS
credentials for the root shell, so a GCS S3 URL (for example
`s3://codebam-nix-cloudbuild-cache?endpoint=https://storage.googleapis.com&region=us-central1&profile=gcp-nix-cache&priority=41`)
needs the rendered credentials env exported (the nix daemon gets
`AWS_SHARED_CREDENTIALS_FILE` from the `gcs-nix-cache-aws-credentials`
template in `modules/system/gcs-nix-cache.nix`, imported by
`persistent-server/configuration/default.nix:8`).

Backup verification:

```sh
systemctl list-timers obsidian-couchdb-backup.timer restic-backups-nixos-server.timer
journalctl -u obsidian-couchdb-backup.service -n 30 --no-pager
journalctl -u restic-backups-nixos-server.service -n 30 --no-pager
```

## Nightly Obsidian CouchDB backup to Cloudflare R2

`persistent-server/configuration/obsidian-backup.nix` adds system timer
`obsidian-couchdb-backup.timer` (daily `02:30` system time, `Persistent =
true`, `RandomizedDelaySec = "15m"`) running `obsidian-couchdb-backup.service`
as a root oneshot (`TimeoutStartSec=4h`, sandboxed,
`ReadWritePaths=[localDir]`). The script (`obsidian-backup.sh`):

1. Dumps `http://127.0.0.1:5984/obsidiannotes/_all_docs?include_docs=true&attachments=true`
   through the CouchDB HTTP API (consistent view incl. docs and base64
   attachments; never copies live DB/WAL files), streams through `gzip -9`,
   checks `gzip -t` and non-empty, and writes
   `/srv/backups/obsidian-couchdb/obsidiannotes-<UTC timestamp>.json.gz`.
2. Uploads with `rclone copyto` to bucket `obsidian-livesync-backups`, prefix
   `nixos-server/obsidiannotes` (endpoint rendered from
   `cloudflare-account-id`, region `auto`, provider `Cloudflare`,
   `no_check_bucket = true`). Credentials are root-only SOPS templates
   (`obsidian-couchdb-backup.env`, `obsidian-couchdb-backup-rclone.conf`),
   never argv/journal.
3. Prunes local dumps older than `keepDays` (default 7) only after a successful
   upload, and removes remote objects matching `obsidiannotes-*.json.gz` older
   than `keepDays` days via `rclone delete --min-age 7d`. The bucket also has a
   7-day lifecycle (`expire-7-days` = 604800s plus default multipart abort 7d)
   as a second guard.
4. Fails loudly: any CouchDB curl, gzip/integrity, upload, or retention failure
   exits non-zero with `obsidian-couchdb-backup: ERROR: ...` in the journal;
   the local dump is kept on upload failure.

Default options (`services."obsidian-couchdb-backups"`,
`obsidian-backup.nix:34-70`):

| option | default |
| --- | --- |
| `enable` | `true` (active once both R2 secret keys exist) |
| `bucket` | `obsidian-livesync-backups` |
| `prefix` | `nixos-server/obsidiannotes` |
| `localDir` | `/srv/backups/obsidian-couchdb` |
| `keepDays` | `7` |
| `schedule` | `*-*-* 02:30:00` |
| `rcloneRemote` | `couchdb-r2` |

**Enablement (current):** `r2Configured` checks (without decrypting) that both
`r2-obsidian-backups-access-key-id` and
`r2-obsidian-backups-secret-access-key` exist as top-level keys in
`secrets/secrets.yaml` (`obsidian-backup.nix:11-18`), and the service/timer are
enabled only when `r2Configured && cfg.enable`. Both keys are present in
`secrets/secrets.yaml` and the timer is active/enabled.
`cloudflare-account-id` is also mounted and required for the endpoint
placeholder.

Restore sketch: download a dump with `rclone copyto`, decompress, and import
the `rows[].doc` objects into a fresh `obsidiannotes` via CouchDB `_bulk_docs`
(translating `{rows:[...]}` to `{docs:[...]}`), or keep the dump as the
disaster-recovery source; `couchdb-livesync-bootstrap` recreates `_users`,
`livesync`, and `_security`.

### Manager R2 status and steps (already provisioned)

The bucket, lifecycle, and R2 credentials were created by the manager on
2026-12-18 and the two SOPS keys are in `secrets/secrets.yaml` (commit
`255ea1b`); do **not** re-add or edit them here.

- Bucket: `obsidian-livesync-backups` — ENAM, default jurisdiction, lifecycle
  `expire-7-days` (604800s) plus default multipart abort 7 days.
- Endpoint: `https://5e7670a7340327298ac4d7ab58b1893.r2.cloudflarestorage.com`
  (the manager-reported account ID; `cloudflare-account-id` in SOPS supplies
  the placeholder), region `auto`.
- SOPS keys already present in `secrets/secrets.yaml`:
  `r2-obsidian-backups-access-key-id` (R2 API token Access Key ID),
  `r2-obsidian-backups-secret-access-key` (Secret Access Key),
  `cloudflare-account-id` (existing key, same account as `cf`).

For reference/rotation, inspect or recreate with `cf` (from a machine with
`CLOUDFLARE_API_TOKEN` / `CLOUDFLARE_ACCOUNT_ID`):

```sh
cf r2 buckets get obsidian-livesync-backups
# only if recreating from scratch:
# cf r2 buckets create --name obsidian-livesync-backups
```

The R2 API token scoped to this bucket has Object Read & Write; rotate via
`sops secrets/secrets.yaml` and rebuild — never commit plaintext or paste into
chat/logs. Expected remote layout:
`couchdb-r2:obsidian-livesync-backups/nixos-server/obsidiannotes/obsidiannotes-<timestamp>.json.gz`.

## Off-box restic backup (R2)

`persistent-server/configuration/restic-backup.nix` activates when
`restic-r2-access-key-id`, `restic-r2-secret-access-key`, and
`restic-password` exist in `secrets/secrets.yaml` (all three present; live
timer active/enabled). Repository: Cloudflare R2 bucket
`nixos-server-backups`,
`s3:https://${cloudflare-account-id}.r2.cloudflarestorage.com/nixos-server-backups`
(`restic-backup.nix:23,47`), env template `restic-nixos-server.env`
(`AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, `AWS_DEFAULT_REGION=auto`,
`RESTIC_REPOSITORY`), `initialize = true`, password file `restic-password`.

- Daily timer `restic-backups-nixos-server.timer`: `OnCalendar = "*-*-* 03:15:00"`,
  `Persistent = true`, `RandomizedDelaySec = "15m"` (`restic-backup.nix:71-75`).
- Paths: `/srv/git`, `/srv/hermes`, `/srv/backups/obsidian-couchdb`, plus
  `/run/restic-backups-nixos-server/sqlite` staging (`lines 57-62`). SQLite
  `.backup` snapshots (staged by `backupPrepareCommand`, removed by
  `backupCleanupCommand`, lines 76-99): `~/.hermes/state.db` ->
  `hermes-state.sqlite`, `~/.hermes/kanban.db` -> `hermes-kanban.sqlite`,
  `~/.hermes/cron/executions.db` -> `hermes-cron-executions.sqlite`,
  `~/.hermes/kanban/boards/viewport/kanban.db` ->
  `hermes-viewport-kanban.sqlite`, and per-profile
  `/home/codebam/.hermes/profiles/*/{state,projects}.db` ->
  `profile-<name>-{state,projects}.sqlite`.
- Retention: `--keep-daily 14`, `--keep-weekly 8`, `--keep-monthly 12`;
  `--exclude-caches`; service `RequiresMountsFor=["/srv"]`, `MemoryMax=1G`
  (`lines 63-70, 102-105`). Restic does not back up `/srv/couchdb`,
  `/srv/obsidian`, or `~/Documents/notes` (CouchDB is covered by the dump
  above).
- The bucket and its S3 credentials were created 2026-12-19; the current
  access-key ID / secret are the existing Cloudflare API token's ID and the
  SHA-256 of its value (R2 S3-compatible derivation), inheriting that token's
  R2 scope. Swap for a dedicated R2 token from the dashboard if finer scoping
  is wanted (update only those two SOPS keys and rebuild).
- Verify: `run0 systemctl start restic-backups-nixos-server.service` then
  `journalctl -u restic-backups-nixos-server -n 30 --no-pager`. The first run
  initialized the repository and saved a snapshot of 577 files (~95 MiB, 44 MiB
  stored).

## Hermes limits for the 32 GiB Hetzner cx53 host

`home/hermes.nix:11-17` identifies `isPersistentServer = hostName ==
"nixos-server"`, `isServer = hostName in ["nixos-server"
"nixos-server-ephemeral"]`, `hasHermes = isDesktop || isServer`; limits are at
`home/hermes.nix:34-73`:

| setting | persistent (32 GiB) | ephemeral `nixos-server-ephemeral` | desktop |
| --- | --- | --- | --- |
| `TERMINAL_LOCAL_MEMORY_MAX_MB` (`hermesEnv` + gateway `90-nix.conf`) | `4096` | `4096` | `2048` |
| `CARGO_BUILD_JOBS` (`hermesEnv` + gateway `90-nix.conf`) | `8` | `12` | `2` |
| Bubblewrap plugin `memory_mb` | `4096` | `4096` | `4096` |
| `kanban.max_in_progress` | `12` | `24` | `18` |
| `kanban.max_in_progress_per_profile` | `6` | `12` | `4` |
| `hermes-gateway.service` `MemoryMax` | `24G` | `48G` | `48G` |

The 12 workers × 4 GiB command cap, 24G gateway cgroup cap, and shared 50% zram
swap keep the durable host responsive on 32 GiB RAM. `hermesEnv` lines 692-698
and the gateway drop-in `90-nix.conf` (`home/hermes.nix:1465-1526`, env at
1474-1475, `MemoryMax` at 1515) carry the env/limits; bubblewrap `memory_mb` is
`home/hermes.nix:1300-1307`; kanban caps `home/hermes.nix:1343-1363`. Nix build
concurrency on the persistent host is `max-jobs = 4`, `cores = 4`, with
`min-free = 16 GiB` / `max-free = 32 GiB` GC bounds on the 320 GB root disk
(`persistent-server/configuration/nix.nix:56-59`). The ephemeral server and
desktop keep their large-host values.

## Data paths under `/srv`

- `/srv/git` — git repositories (`Viewport`, `hermes-skills`, ...);
  `~/Documents/git` is symlinked here by Home Manager activation
  (`home/hermes.nix:2185-2208`), so `~/Documents/git/Viewport`,
  `CARGO_TARGET_DIR`, merge-train, kanban bootstrap, and skills paths resolve
  here. Created at boot by `data-layout.nix` (codebam:users).
- `/srv/hermes/workspaces` — Hermes Kanban worker workspaces;
  `~/.hermes/kanban/workspaces` is symlinked here
  (`home/hermes.nix:2202-2206`). `/srv/hermes` and `/srv/hermes/workspaces` are
  created at boot by `data-layout.nix` (codebam:users).
- `/srv/couchdb` — CouchDB state/config/log (CouchDB service user;
  `persistent-server/configuration/couchdb.nix`).
- `/srv/obsidian/livesync-db` — headless LiveSync mirror state; created 0700
  codebam:users by `obsidian-vault-sync.nix:83-86`.
- `/srv/backups/obsidian-couchdb` — local R2 backup staging; created 0700
  root:root by `obsidian-backup.nix:74`.
- `~/Documents/notes` — live `obsidian-vault-sync` mirror of the vault (on
  root disk, not `/srv`).

`/srv` itself is an ordinary directory on root (`d /srv 0755 root root -`);
unit ordering uses `RequiresMountsFor` (`/srv/couchdb` for CouchDB, `/srv` for
restic/vault-sync/obsidian-backup/hermes-main-build). The former separate data
volume was retired on 2026-12-19.

## History (superseded)

Historical notes preserved from earlier revisions; none of these are current
operating instructions.

> **2026-12-18 update:** this host is now named `nixos-server` (flake host `.#nixos-server`, Tailscale MagicDNS `nixos-server.tail7d7a2.ts.net`). The old on-demand ephemeral profile moved to `.#nixos-server-ephemeral` (`nixos-server-ephemeral.tail7d7a2.ts.net`); desktop's remote builder and `tailscale-prune-nixos-server` target the ephemeral profile. The persistent server also owns the Hermes Telegram gateway (`services.hermes.telegramGateway = true`; desktop keeps `role = "messaging"` for its cron fleet with `telegramGateway = false`) and runs the Obsidian intake cron against a headless LiveSync mirror (see `docs/obsidian-livesync.md`). R2 backups now use prefix `nixos-server/obsidiannotes/`.

> **2026-12-19 Hetzner `cx33` migration:** moved from Vultr `vc2-2c-4gb` (4 GiB RAM) to Hetzner Cloud `cx33` (`fsn1`, 4 vCPU / 8 GiB RAM / 80 GB `/dev/sda` local SSD, server id `181652087`, IPv4 `167.233.239.24`, Tailscale `100.72.128.18`) with a separate 200 GB Hetzner Cloud Volume (`nixos-server-data`, id `107941252`, `/dev/sdb`, `LABEL=data` mounted at `/srv`). Hermes caps updated for 8 GiB RAM (`MemoryMax=6G`, `TERMINAL_LOCAL_MEMORY_MAX_MB=2048`, `CARGO_BUILD_JOBS=2`, `kanban.max_in_progress=3`, per-profile `2`). CouchDB (`obsidiannotes`, 473 docs) and `_local/obsidian_livesync_sync_parameters` PBKDF2 salt were restored from the R2 backup (`obsidiannotes-20261219T042255Z.json.gz`), archiver cron recreated as `e265cf1557c9`, and the Cloudflare tunnel (`hermes-telegram-server`) + Telegram gateway are live on the new host.

> **2026-12-19 `cx33` -> `cx43` rescale:** rescaled in place with Hetzner `change_type` (`upgrade_disk: true`) to `cx43` (8 vCPU / 16 GiB RAM / 160 GB `/dev/sda` local SSD) — same server id `181652087`, IPv4 `167.233.239.24`, Tailscale `100.72.128.18`, and volume `107941252`. Root grew online to 150 GiB usable via `growPartition` + ext4 `autoResize`. Hermes caps raised for 16 GiB (`MemoryMax=12G`, `TERMINAL_LOCAL_MEMORY_MAX_MB=4096`, `CARGO_BUILD_JOBS=4`, bubblewrap `memory_mb=4096`, `kanban.max_in_progress=6` / `3` per profile); Nix `max-jobs=4`, `cores=2`, GC `min-free=8 GiB` / `max-free=16 GiB`.

> **2026-12-19 `cx43` -> `cx53` rescale + de-volume:** rescaled in place with Hetzner `change_type` (`upgrade_disk: true`) to `cx53` (16 vCPU / 32 GiB RAM / 320 GB `/dev/sda` local SSD) — same server id `181652087`, IPv4 `167.233.239.24`, Tailscale `100.72.128.18`. Root grew online to 300 GiB usable. All `/srv` data (CouchDB, LiveSync state, git, Kanban workspaces, backup staging) was copied byte-identically (sha256 manifest) onto the main disk, and the 200 GB Hetzner Cloud Volume `107941252` (`nixos-server-data`) was detached and deleted. Hermes caps raised for 32 GiB (`MemoryMax=24G`, `TERMINAL_LOCAL_MEMORY_MAX_MB=4096`, `CARGO_BUILD_JOBS=8`, bubblewrap `memory_mb=4096`, `kanban.max_in_progress=12` / `6` per profile); Nix `max-jobs=8`, `cores=4`, GC `min-free=16 GiB` / `max-free=32 GiB`. (2026-12-21: Nix reshaped to `max-jobs=4`, `cores=4` — see `persistent-server/configuration/nix.nix`.)

> **Historical Vultr provisioning runbook (superseded 2026-12-19):** Provision a Vultr Toronto (`yto`) `vc2-2c-4gb` (2 vCPU / 4 GiB / 80 GB local SSD `/dev/vda`) + a 200 GB Vultr Block Storage volume in `yto` (`/dev/sdb`, `mkfs.ext4 -L data /dev/sdb` on a brand-new volume only; `LABEL=data` mounted at `/srv`), use the operator standard ed25519 key (`codebam@nixos-desktop (bootstrap)`) in Vultr's SSH bootstrap field, create a new age identity (`age-keygen -o ~/.config/sops/age/nixos-server-persistent.txt`), add `&nixos-server-persistent-pq` to `.sops.yaml`, re-wrap `secrets/secrets.yaml` and `secrets/viewport-deploy-key.yaml` with `sops updatekeys`, install with `nixos-anywhere --flake /path/to/checkout#nixos-server-persistent --extra-files "$extra" -i <vultr_bootstrap_key> root@<VULTR_IPV4>` (default phases `kexec,disko,install,reboot`; disko creates GPT on `/dev/vda` only and never touches `/dev/sdb`), verify `ssh codebam@<VULTR_IPV4> 'hostname; findmnt / /boot /srv; blkid -L data; ...'`, then close public `:22`. Detach/reattach and reinstall notes (200 GB volume independent of OS disk; rerun `nixos-anywhere` wipes only `/dev/vda`) applied to that Vultr setup only.

> **Historical 2026-12-18 Obsidian cutover (Vultr origin `149.248.59.69`):** one-shot replication copied 432 docs from desktop to the persistent `/srv/couchdb`; both `obsidian.codebam.ca` and `hermes.codebam.ca` CNAMEs moved to tunnel `hermes-telegram-server` (`94f313ae-dda9-4ed8-bac3-708efdc20d50`); public validation `https://obsidian.codebam.ca/obsidiannotes` -> 401 (unauth) / 200 as `livesync` (`doc_count: 432`), `https://hermes.codebam.ca/` -> 302 `/login` -> 200; desktop CouchDB service/route and desktop ingress for both hostnames removed (`8d5d340`); desktop connector now serves only `llm.codebam.ca`. `hermes.codebam.ca` was later retired: the webapp is tailnet-only via Tailscale Serve (`https://nixos-server.tail7d7a2.ts.net/hermes`), and `hermes.codebam.ca` is forbidden in cloudflared by `modules/system/hermes-role.nix:46-58`. Historical cutover steps (desktop SSH tunnel `-L 15984:127.0.0.1:5984 codebam@nixos-server-persistent`, one-shot CouchDB `/_replicate`, moving DNS after auth validation) are kept only as a playbook reference — hostnames and origin IPs in those steps are pre-Hetzner.

> **Historical 2026-12-18 status (superseded):** deployed Vultr Toronto `yto`, `vc2-2c-4gb` (2 vCPU / 4 GiB / 80 GB local SSD) + 200 GB premium block volume `/dev/sdb` (ext4 label `data`, `/srv`), instance `c8d25325-6e14-45dc-ba25-ee1b20693128`, public `149.248.59.69`, tailnet `100.122.147.18`; NixOS 27.05 installed via Debian 13 trampoline. SOPS age key generated and enrolled (`ac93646`); `d7a9378` fixed fresh-host Home Manager activation by materializing runtime scripts via `builtins.path`. R2 backup verified with real data (`obsidiannotes-20261219T030239Z.json.gz`, 184 KB); timer daily ~02:38 EST. Public `:22` closed (`23aea60`). (The old `services.hermes.allowPublicWebapp = true` / `webapp.public_url = https://hermes.codebam.ca` values from that period no longer exist in code; the webapp is tailnet-only.)
