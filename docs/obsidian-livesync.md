# Obsidian vault + Self-hosted LiveSync (CouchDB)

Obsidian vault at `~/Documents/notes` is also XERJ's canonical human-facing
memory (prefix `notes`). Cross-device sync runs through the single-node CouchDB
on `nixos-server`, exposed at <https://obsidian.codebam.ca> for
Self-hosted LiveSync (`obsidian-livesync`, currently 1.0.57). The desktop app
is installed on `nixos-desktop` only (`desktop/home.nix`, allowlisted in
`pkgs/unfree.nix`); the desktop CouchDB service was retired after the
2026-12-18 cutover.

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

| field | value |
| --- | --- |
| record id | `f8506a885a0b06d29087df8813a12491` |
| type / name | CNAME `hermes.codebam.ca` -> `94f313ae-dda9-4ed8-bac3-708efdc20d50.cfargotunnel.com` |
| proxied | `true` |
| ttl | `1` (auto) |
| comment | Hermes Webapp on nixos-server |
| updated | 2026-12-18 22:09 EST cutover |

Cutover verification (2026-12-18): tunnel `hermes-telegram-server` healthy with
four connections from `149.248.59.69`; unauthenticated
`https://obsidian.codebam.ca/obsidiannotes` -> 401, authenticated as `livesync`
-> 200 (`doc_count: 432`); `https://hermes.codebam.ca/` -> 302 `/login` and
`/login` -> 200. Desktop CouchDB inactive and no local `:5984` listener.

## NixOS surface

| piece | where |
| --- | --- |
| CouchDB service, SOPS templates, bootstrap oneshot, nginx vhost (shared with `nixos-server`) | `modules/services/obsidian-livesync.nix` (imported by `persistent-server/configuration/default.nix` only) |
| persistent host CouchDB data dir (`/srv/couchdb`) and ownership of own instance | `persistent-server/configuration/couchdb.nix` |
| nightly persistent-host backup to R2 | `persistent-server/configuration/obsidian-backup.nix`, `docs/nixos-server-persistent.md` |
| tunnel ingress `obsidian.codebam.ca` + `hermes.codebam.ca` | `persistent-server/configuration/cloudflared.nix` |
| `couchdb-admin-password`, `livesync-password`, E2EE keys | `persistent-server/configuration/sops.nix` + `secrets/secrets.yaml` |
| vault autoindex watcher `xerj-autoindex-notes.service` | `home/agents.nix` (`nixos-desktop` and `nixos-server`) |
| XERJ memory-layer guidance | `home/xerj.nix` |
| Obsidian MCP package and shared launcher/guidance | `pkgs/obsidian-mcp.nix`, `home/obsidian-mcp.nix` |
| Obsidian MCP registrations (desktop harnesses + default Hermes profile) | `home/agents.nix`, `home/hermes.nix` |
| archiver Intake capture, MCP mount, profile cron-script support | `home/hermes.nix`, `home/hermes-profiles.nix`, `home/hermes-scripts/vault-intake-pending.py` |
| `OBSIDIAN_VAULT_PATH` | `home/home.nix` |
| Obsidian desktop app | `desktop/home.nix`, allowlisted in `pkgs/unfree.nix` |

`couchdb-livesync-bootstrap.service` runs once per boot (oneshot,
`RemainAfterExit`). It waits for CouchDB, creates `_users` and `obsidiannotes`
(201 or 412), upserts `org.couchdb.user:livesync` in `_users` (GET `_rev`
first so rotating the SOPS secret updates the same doc), sets
`obsidiannotes/_security` to admin `admin` / member `livesync`, and verifies
the `livesync` credential against the database. Passwords are injected from
the root-only `couchdb-livesync.env` SOPS template and are never echoed.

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
template `restartUnits` restarts `couchdb` and the bootstrap, which re-renders
`couchdb-admins.ini` / the environment file and re-upserts the user doc. A
`couchdb.preStart` hook strips the hashed `[admins]` section CouchDB persists
into `/var/lib/couchdb/local.ini` before every start, so a rotated admin
password in the earlier-read SOPS template is not shadowed by the stale hash.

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
(vault id `notes`). It is mounted on the desktop coding harnesses (Antigravity CLI), the default Hermes profile, and the
sandboxed Hermes `archiver` profile for vault curation. It exposes
`obsidian_read_note`, `obsidian_create_note`, `obsidian_edit_note`,
`obsidian_move_note`, `obsidian_delete_note`, `obsidian_search_vault`, and the
tag/directory tools; `.obsidian/` is reserved and inaccessible, and deleted
notes go to `.obsidian-mcp/trash`. Use the `obsidian_*` tools for exact
file/tag operations and backlink-aware moves; use XERJ for semantic/hybrid
search over the same vault.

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
  handles; this is how intake "grills" Sean. No pending → `NO_REPLY`
  suppresses delivery.
- **Instant pickup + 60s settle (2026-12-21):** `home/vault-intake-watch.nix`
  (server-only user service `vault-intake-watch`) runs `inotifywait` on
  `Intake/` and fires `hermes -p archiver cron run e265cf1557c9` on every
  save/move. The cron schedule itself is `every 1m` as a fallback poll
  (Hermes durations are minute-granular; the *watcher* is the instant path).
  The monitor enforces the settle gate: only files whose mtime is at least
  60s old are reported, so a file being actively edited stays invisible
  until it has been untouched for a minute, then the next tick (watcher or
  fallback) wakes archiver. Unchanged monitor output still suppresses the
  agent run, so repeated fires while editing cost ticks, not tokens.
- The monitor prints `pending: none` when no direct *settled* pending capture exists
  (skipping `README.md`, hidden files, subdirectories such as `Processed/`, and
  non `.md`/`.markdown`/`.txt` files), otherwise one sorted
  `<filename> <first16 of sha256(file bytes)>` line per pending file. Behavior:
  no pending → `NO_REPLY`; otherwise curate pending items into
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
2. Install the **Self-hosted LiveSync** community plugin (`obsidian-livesync`,
   1.0.57 or newer).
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
# On nixos-server: CouchDB healthy, bootstrap completed, vault mirror and XERJ autoindex running.
systemctl status couchdb couchdb-livesync-bootstrap obsidian-vault-sync
systemctl --user status xerj xerj-autoindex-notes
# On nixos-desktop:
systemctl --user status xerj xerj-autoindex-notes

# CouchDB loopback endpoint (admin auth read from the root-only template env).
admin="$(sed -n 's/^COUCHDB_ADMIN_PASSWORD=//p' /run/secrets/rendered/couchdb-livesync.env)"
curl -fsS -u "admin:$admin" http://127.0.0.1:5984/_up
unset admin

# Public endpoint through the tunnel/nginx with the LiveSync credential.
pw="$(sops -d --extract '["livesync-password"]' secrets/secrets.yaml)"
curl -fsS -u "livesync:$pw" https://obsidian.codebam.ca/obsidiannotes
unset pw

# nginx vhost and tunnel ingress are present in the generated config.
nginx -T 2>/dev/null | grep -A5 'server_name obsidian.codebam.ca'

# Vault index live in XERJ.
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
