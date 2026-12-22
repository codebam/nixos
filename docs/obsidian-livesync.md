# Obsidian vault + Self-hosted LiveSync (CouchDB)

Obsidian vault at `~/Documents/notes` is also XERJ's canonical human-facing
memory (prefix `notes`). Cross-device sync runs through the single-node CouchDB
on `nixos-server`, exposed at <https://obsidian.codebam.ca> for
Self-hosted LiveSync (`obsidian-livesync`; observed 1.0.57, not pinned in this
repo — the headless CLI is pinned by image digest in
`persistent-server/configuration/obsidian-vault-sync.nix:7`, comment names the
`1.0.57-cli` image). The desktop app is installed on `nixos-desktop` only
(`desktop/home.nix`, allowlisted in `pkgs/unfree.nix`); the desktop CouchDB
service was retired after the 2026-12-18 cutover.

## Architecture

```text
Obsidian clients (desktop/mobile)
  -> https://obsidian.codebam.ca (Cloudflare edge, proxied CNAME)
  -> hermes-telegram-server tunnel 94f313ae-dda9-4ed8-bac3-708efdc20d50
  -> cloudflared (persistent-server/configuration/cloudflared.nix)
  -> loopback nginx 127.0.0.1:80, Host obsidian.codebam.ca
  -> CouchDB 127.0.0.1:5984 on nixos-server (data in /srv/couchdb)
```

- The persistent tunnel routes `obsidian.codebam.ca` to `http://127.0.0.1:80`;
  nginx terminates the vhost on loopback and proxies to CouchDB at root `/`.
- Cutover completed 2026-12-18 22:09 EST after one-shot replication (432 docs)
  and authenticated public validation; the persistent `/srv/couchdb` is now
  the authoritative store and the nightly R2 backup target. The desktop
  CouchDB service, nginx vhost, and desktop tunnel ingress for
  `obsidian.codebam.ca` were removed on 2026-12-18 (commit `8d5d340`).
  The desktop `/var/lib/couchdb` rollback copy is no longer preserved by
  NixOS and is wiped at boot.
- There is **no Cloudflare Access** in front of the host: the Obsidian plugin
  cannot complete Access OAuth. Protection is TLS at the edge plus CouchDB's
  own `require_valid_user` auth and the dedicated `obsidiannotes` database
  membership.
- nginx turns off proxy request/response buffering and reads for 3600 s so
  LiveSync long polls and large vault bodies do not stall.
- CouchDB runs with `couchdb.single_node = true` and the official
  self-hosted-livesync-server settings (large document/request limits, CORS
  for `app://obsidian.md`, `capacitor://localhost`, `http://localhost`).

## Applied Cloudflare change

The record lives in Cloudflare, not in git; this runbook is the change log:

| field | value |
| --- | --- |
| record id | `400351953f4ff797216da12c64067c62` |
| type / name | CNAME `obsidian.codebam.ca` -> `94f313ae-dda9-4ed8-bac3-708efdc20d50.cfargotunnel.com` |
| proxied | `true` |
| ttl | `1` (auto) |
| comment | LiveSync CouchDB on nixos-server |
| created / updated | 2026-12-18 / 2026-12-18 22:09 EST cutover |

The current tunnel `hermes-telegram-server`
(`94f313ae-dda9-4ed8-bac3-708efdc20d50`) ingress is
`persistent-server/configuration/cloudflared.nix:20-22`: `obsidian.codebam.ca`
-> `http://127.0.0.1:80` (loopback nginx -> CouchDB `127.0.0.1:5984`),
`webhook.codebam.ca` -> `http://127.0.0.1:8443` (Hermes Telegram webhook), and
`ci.codebam.ca` -> `http://127.0.0.1:8010` (nixbot CI).

**Retired:** the `hermes.codebam.ca` CNAME (record
`f8506a885a0b06d29087df8813a12491`) no longer exists — `dig hermes.codebam.ca`
returns NOERROR with 0 answers and `https://hermes.codebam.ca/` returns `000`.
The Hermes webapp is tailnet-only via Tailscale Serve
(`https://nixos-server.tail7d7a2.ts.net/hermes`), and
`hermes.codebam.ca` is forbidden in any cloudflared ingress by
`modules/system/hermes-role.nix:46-58`.

Historical cutover verification (2026-12-18, Vultr origin `149.248.59.69`,
pre-Hetzner): tunnel `hermes-telegram-server` healthy with four connections;
unauthenticated `https://obsidian.codebam.ca/obsidiannotes` -> 401,
authenticated as `livesync` -> 200 (`doc_count: 432`); `https://hermes.codebam.ca/`
-> 302 `/login` and `/login` -> 200; desktop CouchDB inactive and no local
`:5984` listener.

Current unauthenticated checks: `https://obsidian.codebam.ca/` -> `401`,
`https://webhook.codebam.ca/` -> `404` on `/`, `https://ci.codebam.ca/health`
-> `200`, `https://hermes.codebam.ca/` -> no route (`000`, no DNS answer).

## NixOS surface

| piece | where |
| --- | --- |
| CouchDB service, SOPS templates, bootstrap oneshot, nginx vhost | `modules/services/obsidian-livesync.nix` (imported only by `persistent-server/configuration/default.nix:20`; desktop CouchDB retired) |
| persistent host CouchDB data dir (`/srv/couchdb`) and ownership of own instance | `persistent-server/configuration/couchdb.nix` |
| headless filesystem mirror `obsidian-vault-sync` (digest-pinned livesync-cli, `/srv/obsidian/livesync-db` + `~/Documents/notes`) | `persistent-server/configuration/obsidian-vault-sync.nix` |
| nightly persistent-host backup to R2 | `persistent-server/configuration/obsidian-backup.nix`, `docs/nixos-server-persistent.md` |
| tunnel ingress `obsidian.codebam.ca` (nginx :80 -> CouchDB :5984), `webhook.codebam.ca` (:8443), `ci.codebam.ca` (:8010) | `persistent-server/configuration/cloudflared.nix:20-22` |
| `couchdb-admin-password`, `livesync-password`, E2EE keys | `persistent-server/configuration/sops.nix:79-87` + `secrets/secrets.yaml` |
| vault autoindex watcher `xerj-autoindex-notes.service` | `home/agents.nix:1670-1704` (`nixos-desktop` and `nixos-server`) |
| XERJ memory-layer guidance | `home/xerj.nix` |
| Obsidian MCP package and shared launcher/guidance | `pkgs/obsidian-mcp.nix`, `home/obsidian-mcp.nix:34-39` |
| Obsidian MCP registrations | desktop-only Antigravity CLI (`home/agents.nix:1404-1413`), desktop-only default Hermes profile (`home/hermes.nix:942-951`), archiver Hermes profile on all Hermes hosts (`home/hermes.nix:1750-1755`) |
| archiver Intake capture, MCP mount, profile cron-script support | `home/hermes.nix`, `home/hermes-profiles.nix`, `home/hermes-scripts/vault-intake-pending.py` |
| `OBSIDIAN_VAULT_PATH` | `home/home.nix:116` (desktop/laptop/steamdeck home profile only; server imports `server/home.nix`, not `home/home.nix`) |
| Obsidian desktop app | `desktop/home.nix`, allowlisted in `pkgs/unfree.nix` |

`couchdb-livesync-bootstrap.service` is a oneshot with
`RemainAfterExit = true`, so it runs once per boot and again on template change
(its SOPS templates set `restartUnits = ["couchdb.service",
"couchdb-livesync-bootstrap.service"]`). It waits for CouchDB, creates `_users`
and `obsidiannotes` (201 or 412), upserts `org.couchdb.user:livesync` in `_users`
(GET `_rev` first so rotating the SOPS secret updates the same doc), sets
`obsidiannotes/_security` to admin `admin` / member `livesync`, and verifies
the `livesync` credential against the database. Passwords come from the
root-only SOPS template `/run/secrets/rendered/couchdb-livesync.env`
(`COUCHDB_ADMIN_PASSWORD`, `LIVESYNC_PASSWORD`) and are never echoed.

## Credentials

Passwords live only in SOPS; never paste them into files, unit definitions,
chat, or logs.

- Server admin user: `admin`
  - `sops -d --extract '["couchdb-admin-password"]' secrets/secrets.yaml`
- LiveSync user: `livesync` (member of `obsidiannotes` only)
  - `sops -d --extract '["livesync-password"]' secrets/secrets.yaml`
- Database: `obsidiannotes`
- URL: `https://obsidian.codebam.ca`

Rotating either password is a SOPS edit followed by a rebuild/switch: the
template `restartUnits` restarts `couchdb` and `couchdb-livesync-bootstrap`,
which re-renders `couchdb-admins.ini` / the environment file and re-upserts
the user doc. A `couchdb.preStart` hook strips the hashed `[admins]` section
CouchDB persists into `/srv/couchdb/local.ini` (this host's `configFile` from
`persistent-server/configuration/couchdb.nix:10`; `RequiresMountsFor =
["/srv/couchdb"]`, not `/var/lib/couchdb/local.ini`) before every start, so a
rotated admin password in the earlier-read SOPS template is not shadowed by the
stale hash.

The LiveSync E2EE passphrase is separate from the CouchDB password and is
chosen in the plugin; store it in the operator's password manager, not in this
repo.

## Vault and two-layer memory

Vault path: `~/Documents/notes` (`OBSIDIAN_VAULT_PATH` exports the path in the
session). The vault sections are:

| section | purpose |
| --- | --- |
| `Notes/` | curated user notes |
| `Intake/` | raw captures awaiting intake (direct `.md`/`.markdown`/`.txt` files; `README.md`, hidden files, and `Processed/` are not pending) |
| `Projects/` | project notes |
| `Journal/` | journal entries |
| `Infrastructure/` | infrastructure notes |
| `Home.md` | vault index |

### Obsidian MCP server

The `obsidian` MCP server (`obsidian-mcp` 2.0.1, filesystem-native, no running
Obsidian app required) works directly on the vault at `~/Documents/notes`
(vault id `notes`). It is mounted on the desktop-only Antigravity CLI config
(`home/agents.nix:1404-1413`), the desktop-only default Hermes profile
(`home/hermes.nix:942-951`), and the archiver Hermes profile on all Hermes
hosts (`home/hermes.nix:1750-1755`). Exact tools (`home/obsidian-mcp.nix:34-39`):
`obsidian_list_vaults`, `obsidian_read_note`, `obsidian_create_note`,
`obsidian_edit_note`, `obsidian_move_note`, `obsidian_delete_note`,
`obsidian_create_directory`, `obsidian_search_vault`, `obsidian_add_tags`,
`obsidian_remove_tags`, `obsidian_rename_tag`, `obsidian_manage_tags`.
`.obsidian/` is reserved and inaccessible, and deleted notes go to
`.obsidian-mcp/trash`. Use the `obsidian_*` tools for exact file/tag operations
and backlink-aware moves; use XERJ for semantic/hybrid search over the same
vault.

### Archiver capture and Intake queue

Hermes `archiver` writes each URL or note capture as a new dated file under
`~/Documents/notes/Intake/` (`YYYY-MM-DD-HHMM-<slug>.md`) instead of appending
to a shared `inbox.md`. `home/hermes.nix` gives the archiver the `obsidian`
MCP server (for `obsidian_create_note`, `obsidian_edit_note`, `obsidian_add_tags`
and `obsidian_move_note`) and installs
`home/hermes-scripts/vault-intake-pending.py` into the profile's `scripts/`
directory via `cronScripts` (`home/hermes-profiles.nix`).

The `obsidian-intake` cron job is **runtime state**, not declarative; the
manager creates it after the switch with:

```sh
hermes -p archiver cron create 'every 1m' "<intake curation prompt>" \
  --name obsidian-intake --monitor-script vault-intake-pending.py \
  --deliver bot-chat:default --workdir /home/codebam/Documents/notes \
  --interpreter /etc/profiles/per-user/codebam/bin/python3
```

- `--interpreter` is required for the `.py` monitor script under the
  Nix-packaged Hermes: the cron script runner otherwise looks for a PM venv
  Python that does not exist in the store package
  (`.../site-packages/venv/bin/python`) and fails the run;
  `/etc/profiles/per-user/codebam/bin/python3` is the stable existing
  interpreter path (observed failure + fix, 2026-12-18).
- `--deliver bot-chat:default` injects the job output into the default
  profile's canonical Bot Chat as a message the interactive default agent
  handles; this is how intake "grills" Sean. Empty pending is two layers: the
  monitor prints `pending: none`, and an unchanged monitor output suppresses
  the agent run (the live cron shows `Monitor: vault-intake-pending.py (agent
  runs only on output change)`); if the agent does run and finds nothing
  pending, the archiver replies exactly `NO_REPLY` (delivery suppressed). Live
  cron (checked 2026-12-22): `e265cf1557c9` `obsidian-intake`, schedule
  `every 1m`, deliver `bot-chat:default`, monitor `vault-intake-pending.py`,
  workdir `/home/codebam/Documents/notes`.
- **Instant pickup, no settle gate (2026-12-21):** `home/vault-intake-watch.nix`
  (server-only user unit `vault-intake-watch`) runs `inotifywait` with events
  `create,close_write,moved_to,modify` on `Intake/` and fires
  `hermes -p archiver cron run e265cf1557c9` (hardcoded cron id) on every
  save/move, firing archiver immediately — there is intentionally no
  debounce/settle timer in the watcher or the monitor (owner preference:
  files are dropped into Intake/ only once finished, never edited in place;
  a brief 60s settle experiment was removed the same day). The cron
  schedule itself is `every 1m` as a fallback poll (Hermes durations are
  minute-granular; the *watcher* is the instant path). Unchanged monitor
  output still suppresses the agent run, so repeated fires cost ticks, not
  tokens.
- The monitor prints `pending: none` when no direct pending capture exists
  (skipping `README.md`, hidden files, subdirectories such as `Processed/`,
  and non `.md`/`.markdown`/`.txt` files), otherwise one sorted
  `<filename> <first16 of sha256(file bytes)>` line per pending file. Behavior:
  no pending → `pending: none` (agent skipped on unchanged output, or replies
  exactly `NO_REPLY` if it runs); otherwise curate pending items into
  `Notes/`/`Projects/`/`Journal/`, move the raw captures into
  `Intake/Processed/`, and never edit the section `README.md` guides.
- `NEEDS_INPUT` protocol: items with missing info, blank placeholders,
  ambiguity, or "do not start" stay in the curated note under
  `## Needs input from Sean` as numbered questions; the reply includes
  `NEEDS_INPUT for Sean: <note> — 1) ... 2) ... (Ask Sean in chat; save his
  answer as Intake/<slug>-answers.md via obsidian_create_note ...)`. The
  default agent asks Sean in Bot Chat and can save answers as
  `Intake/<slug>-answers.md`, which the next intake run merges into the note.
  Blocked items are never invented or started.
- **Server-side intake (2026-12-18):** the cron now runs on `nixos-server`
  as archiver job id `e265cf1557c9` (previously `67115e1db3b7` on Vultr); the desktop archiver job was removed.
  The persistent host keeps a headless filesystem mirror of the vault with
  `obsidian-vault-sync.service` (`persistent-server/configuration/obsidian-vault-sync.nix`):
  the official `ghcr.io/vrtmrz/livesync-cli` container (pinned by digest)
  runs `daemon` against local CouchDB `http://127.0.0.1:5984/obsidiannotes`,
  with its PouchDB database on `/srv/obsidian/livesync-db` and the mirror at
  `/home/codebam/Documents/notes`. The E2EE passphrase and the encrypted ID
  derivation key live in sops as `obsidian-livesync-e2ee-passphrase` and
  `obsidian-livesync-id-derivation-key-encrypted`; the settings generator
  composes `/run/obsidian-livesync/settings.json` from them at start. A
  `.obsidian/` directory is created in the mirror because obsidian-mcp
  requires an initialized vault. Server-created notes sync to CouchDB and
  back to desktop/mobile, and the cron successfully curated a probe capture
  end-to-end.
- **Cutover caveat (E2EE):** CouchDB `_local` documents are not replicated.
  The shared PBKDF2 salt in `obsidiannotes/_local/obsidian_livesync_sync_parameters`
  was therefore absent after the migration and a phone generated a fresh
  salt, causing `Decryption with HKDF failed` despite matching E2EE
  passphrases. We recovered the original salt from the preserved desktop
  CouchDB database and restored it on the persistent server (rev `0-4`).
  If the DB is ever re-migrated or rebuilt, restore that `_local` document
  before clients connect.
- Earlier desktop job facts (retired): id `4d41751c8383`, created 2026-12-18,
  schedule `every 1m` (fallback poll; see watcher note below), monitor `vault-intake-pending.py`, deliver
  `bot-chat:default`, interpreter `/etc/profiles/per-user/codebam/bin/python3`.

- XERJ indexes `~/Documents/notes` under prefix `notes` via
  `xerj-autoindex-notes.service` on both `nixos-desktop` and `nixos-server`
  (the persistent server's `obsidian-vault-sync` mirror):
  `xerj autoindex ~/Documents/notes --prefix notes --watch --no-graph --state-dir ~/.local/share/xerj/autoindex/notes`.
  `--watch` requires `--no-graph`; the state journal sits under preserved
  `~/.local/share/xerj` (the default `~/.xerj/autoindex` is wiped at boot).
- **Canonical / human-facing memory**: the vault. Architecture docs, project
  specs, runbooks, decisions, and curated summaries as Markdown. Search with
  XERJ `prefix: "notes"` (`xerj search --prefix notes "<query>"`).
- **Working / agent-facing memory**: XERJ `/_memory/{namespace}` (shared
  `default`) and `/_facts/{namespace}` for high-frequency episodic learnings,
  per-agent/per-task notes, and structured facts. Agents read/write it
  automatically; humans rarely hand-edit it.
- Rule of thumb: if a human would want to read or edit it, write a Markdown
  note in the vault; if an agent recalls or overwrites it mechanically, use
  XERJ memory/facts. Do not duplicate content across layers.

## First-device Obsidian onboarding

1. Update/rebuild `nixos-desktop` and launch **Obsidian**; open the existing
   vault at `~/Documents/notes` (or create it if this is a fresh machine).
2. Install the **Self-hosted LiveSync** community plugin (observed working with
   `obsidian-livesync` 1.0.57; no minimum version is enforced in this repo —
   the server-side CLI is pinned to the matching `1.0.57-cli` image digest in
   `persistent-server/configuration/obsidian-vault-sync.nix:7`).
3. In the plugin onboarding, choose **first-time setup** ->
   **configure remote manually** -> **CouchDB**.
4. Enter URL `https://obsidian.codebam.ca`, database `obsidiannotes`, user
   `livesync`, and the `livesync-password` from SOPS.
5. Choose an E2EE passphrase and store it separately; it is required on every
   device and cannot be recovered from CouchDB or SOPS.
6. Create/connect and initialise the remote. On a new database choose **Use
   this device's settings**; only choose the overwrite path when the other
   side is known to be empty or backed up.
7. Enable optional features (chunking, conflict handling, etc.) only after
   basic sync is confirmed working.
8. For every additional device, generate a **Setup URI** from the working
   device (`Copy settings as a new Setup URI`) and import it with the same
   E2EE passphrase. Do not type URLs/passwords separately on each device.

## Verification

Run the CouchDB/bootstrap checks on persistent `nixos-server` (desktop CouchDB is retired) and XERJ checks on both `nixos-desktop` and `nixos-server`; none prints a secret.

```sh
# On nixos-server: CouchDB healthy, bootstrap completed, vault mirror, XERJ
# autoindex, intake watcher, and R2 backup timers running.
systemctl status couchdb couchdb-livesync-bootstrap obsidian-vault-sync
systemctl status obsidian-couchdb-backup.timer restic-backups-nixos-server.timer
systemctl --user status xerj xerj-autoindex-notes vault-intake-watch
# On nixos-desktop:
systemctl --user status xerj xerj-autoindex-notes

# CouchDB loopback endpoint: source the root-only env in a subshell (never
# prints secrets).
run0 bash -lc 'set -a; . /run/secrets/rendered/couchdb-livesync.env; set +a;
  curl -fsS -u "admin:$COUCHDB_ADMIN_PASSWORD" http://127.0.0.1:5984/_up'

# Public endpoint through the tunnel/nginx with the LiveSync credential.
pw="$(sops -d --extract '["livesync-password"]' secrets/secrets.yaml)"
curl -fsS -u "livesync:$pw" https://obsidian.codebam.ca/obsidiannotes
unset pw

# nginx vhost and tunnel ingress are present in the generated config.
run0 nginx -T 2>/dev/null | grep -A5 'server_name obsidian.codebam.ca'

# Vault index live in XERJ (xerj status --prefix notes is valid).
xerj status --prefix notes
xerj search --prefix notes "<term>"
```

If `couchdb-livesync-bootstrap` failed, inspect
`journalctl -u couchdb-livesync-bootstrap` (the script never logs passwords)
and confirm both SOPS keys decrypt:

```sh
sops -d --extract '["couchdb-admin-password"]' secrets/secrets.yaml >/dev/null
sops -d --extract '["livesync-password"]' secrets/secrets.yaml >/dev/null
```
