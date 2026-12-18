# Obsidian vault + Self-hosted LiveSync (CouchDB)

Obsidian vault at `~/Documents/notes` is also XERJ's canonical human-facing
memory (prefix `notes`). Cross-device sync runs through a local single-node
CouchDB exposed at <https://obsidian.codebam.ca> for Self-hosted LiveSync
(`obsidian-livesync`, currently 1.0.57). The desktop app is installed on
`nixos-desktop` only (`desktop/home.nix`, allowlisted in `pkgs/unfree.nix`).

## Architecture

```text
Obsidian clients (desktop/mobile)
  -> https://obsidian.codebam.ca (Cloudflare edge, proxied CNAME)
  -> hermes-telegram tunnel 5e149af8-034b-4b5f-818c-eab0b43fc44b
  -> cloudflared (desktop/configuration/cloudflared.nix)
  -> loopback nginx 127.0.0.1:80, Host obsidian.codebam.ca
  -> CouchDB 127.0.0.1:5984 (loopback only)
```

- The tunnel routes `obsidian.codebam.ca` to `http://127.0.0.1:80`; nginx
  terminates the vhost on loopback and proxies to CouchDB at root `/`.
- There is **no Cloudflare Access** in front of the host: the Obsidian plugin
  cannot complete Access OAuth. Protection is TLS at the edge plus CouchDB's
  own `require_valid_user` auth and the dedicated `obsidiannotes` database
  membership.
- nginx turns off proxy request/response buffering and reads for 3600 s so
  LiveSync long polls and large vault bodies do not stall.
- CouchDB runs with `couchdb.single_node = true` and the official
  self-hosted-livesync-server settings (large document/request limits, CORS
  for `app://obsidian.md`, `capacitor://localhost`, `http://localhost`).
- `/var/lib/couchdb` is preserved across the boot-time root wipe
  (`desktop/configuration/preservation.nix`).

### Applied Cloudflare change

The record lives in Cloudflare, not in git; this runbook is the change log:

| field | value |
| --- | --- |
| record id | `400351953f4ff797216da12c64067c62` |
| type / name | CNAME `obsidian.codebam.ca` -> `5e149af8-034b-4b5f-818c-eab0b43fc44b.cfargotunnel.com` |
| proxied | `true` |
| ttl | `1` (auto) |
| comment | Self-hosted LiveSync CouchDB for the Obsidian vault (desktop/configuration/obsidian-livesync.nix) |
| created | 2026-12-18 |

## NixOS surface

| piece | where |
| --- | --- |
| CouchDB service, SOPS templates, bootstrap oneshot, nginx vhost | `desktop/configuration/obsidian-livesync.nix` (imported in `desktop/configuration/default.nix`) |
| tunnel ingress `obsidian.codebam.ca` | `desktop/configuration/cloudflared.nix` |
| `couchdb-admin-password`, `livesync-password` | `desktop/configuration/sops.nix` + `secrets/secrets.yaml` |
| `/var/lib/couchdb` preservation | `desktop/configuration/preservation.nix` |
| vault autoindex watcher `xerj-autoindex-notes.service` | `home/agents.nix` (desktop-only) |
| XERJ memory-layer guidance | `home/xerj.nix` |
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

- Vault path: `~/Documents/notes` (Hermes `archiver` writes `inbox.md` there;
  `OBSIDIAN_VAULT_PATH` exports the path in the session).
- XERJ indexes the vault under prefix `notes` via
  `xerj-autoindex-notes.service`:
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

Run these on `nixos-desktop` after the manager's switch; none prints a secret.

```sh
# Units: CouchDB healthy, bootstrap completed, watcher running.
systemctl status couchdb couchdb-livesync-bootstrap
systemctl --user status xerj xerj-autoindex-notes

# CouchDB loopback endpoint (admin auth read from the root-only template env).
admin="$(sed -n 's/^COUCHDB_ADMIN_PASSWORD=//p' /run/secrets/rendered/couchdb-livesync.env)"
curl -fsS -u "admin:$admin" http://127.0.0.1:5984/_up
unset admin

# Public endpoint through the tunnel/nginx with the LiveSync credential.
pw="$(sops -d --extract '["livesync-password"]' /persistent/etc/nixos/secrets/secrets.yaml)"
curl -fsS -u "livesync:$pw" https://obsidian.codebam.ca/obsidiannotes
unset pw

# nginx vhost and tunnel ingress are present in the generated config.
nginx -T 2>/dev/null | grep -A5 'server_name obsidian.codebam.ca'

# Vault index live in XERJ.
xerj status
xerj search --prefix notes "<term>"
```

If `couchdb-livesync-bootstrap` failed, inspect
`journalctl -u couchdb-livesync-bootstrap` (the script never logs passwords)
and confirm both SOPS keys decrypt:

```sh
sops -d --extract '["couchdb-admin-password"]' /persistent/etc/nixos/secrets/secrets.yaml >/dev/null
sops -d --extract '["livesync-password"]' /persistent/etc/nixos/secrets/secrets.yaml >/dev/null
```
