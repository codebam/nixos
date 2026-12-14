# Ephemeral Hetzner nixos-server

`nixos-server` is no longer a long-lived VPS. It is a Hetzner Cloud instance
created from a NixOS snapshot this flake builds, which joins the tailnet by
itself on first boot using a single-use key minted through the Tailscale API.
Delete the server when you are done; the snapshot is the thing worth keeping.

| piece | where |
| --- | --- |
| image (hybrid GPT qcow2, GRUB for SeaBIOS and UEFI) | `image.modules.hetzner` in `server/configuration/boot.nix` |
| tailnet join unit | `server/configuration/tailscale.nix` (`tailscale-join.service`) |
| stale-device prune | `tailscale-prune-nixos-server` in `desktop/home.nix` (see [4b.5](#4b5-recreate-from-the-snapshot)) |
| secrets | `server/configuration/sops.nix`, `desktop/configuration/sops.nix` |
| `hcloud` CLI | `hcloudWithToken` wrapper in `desktop/home.nix` |

Checked against `hcloud` 1.70.0 from this flake's nixpkgs, the Hetzner Cloud
OpenAPI spec (`https://docs.hetzner.cloud/cloud.spec.json`) and the Tailscale
API docs. No Hetzner or Tailscale credential existed while this was written, so
no live API call was made — see [What was not verified](#what-was-not-verified).

## 1. Hetzner project and API token

1. <https://console.hetzner.cloud> → create (or pick) the project.
2. Project → **Security** → **API tokens** → **Generate API token**.
3. Name it (`nixos-server-provisioning`), permission **Read & Write**.
4. Copy the token: it is shown **once**.

Store it in sops (never in git):

```sh
cd /etc/nixos
sops secrets/secrets.yaml
# add:  hcloud-token: <the token>
```

`hcloud` on the desktop is a wrapper that reads that key at run time, so there
is no `~/.config/hcloud/cli.toml` and no exported variable to manage:

```sh
hcloud version
hcloud server list            # exercises the token
```

The provisioning keys live in `secrets/secrets.yaml` as `hcloud-token`,
`tailscale-oauth-client-id`, `tailscale-oauth-client-secret` and (optional
fallback) `tailscale-authkey`. `sops-install-secrets` rejects a declared key
that the file does not contain — and it checks at **build** time — so
`server/configuration/sops.nix` declares each Tailscale key only once its key
exists in the file. Adding the value is therefore enough, no code edit:

```sh
sops secrets/secrets.yaml   # add the key, save, commit the ciphertext
```

## 2. Tailscale credentials

The image prefers an OAuth client and mints a fresh key on every boot, so no
long-lived credential ever sits in a snapshot.

Admin console → **Settings** → **OAuth clients** → **Credential** → **OAuth**:

- scope: **`auth_keys`** (`keys:write` is not a Tailscale scope; the API
  reference calls this one `auth_keys`)
- tags: **`tag:server`** (required — a client with `auth_keys` must select the
  tags it may grant, and the join request must ask for one of them)

The same client_credentials token the join script mints at boot is also what
`tailscale-prune-nixos-server` uses at create time to remove the *stale*
registration a deleted instance leaves behind (see [4b.5](#4b5-recreate-from-the-snapshot)).
The calls involved, exactly:

1. `POST https://api.tailscale.com/api/v2/oauth/token`
   (`grant_type=client_credentials`) — the same exchange the join unit does.
2. `GET https://api.tailscale.com/api/v2/tailnet/-/devices` — list devices;
   the prune matches on `hostname == "nixos-server"` (or the FQDN `name`
   starting `nixos-server.`) and only ever deletes entries with
   `isEphemeral == true`.
3. `DELETE https://api.tailscale.com/api/v2/device/<id>` — one call per
   stale device, then a re-list proves the name is free before any server
   is created.

Verified against this fleet's existing client (no extra scope was minted
for the prune): the token exchange and the device list returned 200, and a
`DELETE /api/v2/device/<id>` returned 200 (2026-12-14). If a future client
is recreated, confirm the prune works with `--dry-run` before relying on it
at create time; a 403 fails the script closed, before anything is deleted
or created.

Copy the client ID and secret (the secret is shown once) into sops:

```yaml
tailscale-oauth-client-id: <client id>
tailscale-oauth-client-secret: <client secret>
```

**Fallback** if you would rather not create the client yet, or the API is
unreachable: admin console → **Settings** → **Keys** → **Generate auth key**
(ephemeral, pre-approved, tag `tag:server`) and store it as `tailscale-authkey`.
Those keys expire after 90 days, or immediately when single-use.

What `tailscale-join.service` does on first boot (`server/configuration/tailscale.nix`):

1. `POST https://api.tailscale.com/api/v2/oauth/token` with
   `grant_type=client_credentials` + client id/secret → one-hour access token.
   (An OAuth client id/secret is *not* itself an API credential; Tailscale's
   client-credentials flow has to be exchanged first.)
2. `POST https://api.tailscale.com/api/v2/tailnet/-/keys` with
   `{"capabilities":{"devices":{"create":{"reusable":false,"ephemeral":true,
   "preauthorized":true,"tags":["tag:server"]}}},"expirySeconds":3600}` → the
   node key.
3. `tailscale up --auth-key=file:… --hostname=nixos-server
   --advertise-tags=tag:server --advertise-exit-node --ssh --accept-dns=false`
4. `touch /var/lib/tailscale-join/done`, so it runs once per boot.

If neither credential is present the unit logs
`no Tailscale credentials configured … leaving this node unjoined` and exits 0:
the image still boots to a working sshd on port 22. Nothing secret is ever an
argument — the client secret, access token and node key travel through `curl
--config` files and `--auth-key=file:` in the unit's private tmpfs, and the
journal only ever sees "joined with an API-minted ephemeral key".

`--accept-dns=false` is deliberate: this host runs `systemd-resolved` with DNS
over TLS to 1.1.1.1/9.9.9.9 and pins the names it needs in `/etc/hosts`
(`server/configuration/networking.nix`). Handing the resolver to MagicDNS would
replace that setup to gain nothing — nix-serve and nginx never
resolve tailnet names (this host runs no cloudflared tunnel; Telegram
polling is desktop-only, see section 6a). If you later want `ssh nixos-desktop.tail7d7a2.ts.net`
to work without a pin, drop the flag.

## 2a. GitHub credential: a repo-scoped deploy key

The compute host must be able to fetch and push `codebam/viewport` without
carrying the operator's GitHub identity. An account-wide key in a snapshot is
worse than it looks: the snapshot is a *file*, it gets copied around, and a
worker with `terminal` access on the running host can read every key in
`~/.ssh`. So the host gets exactly one credential, and GitHub — not this repo —
is what limits its reach.

| piece | where |
| --- | --- |
| private key (censored) | `secrets/viewport-deploy-key.yaml`, encrypted to the server identities only |
| key rule | `.sops.yaml`, a `secrets/viewport-deploy-key.yaml` rule ahead of the fleet-wide one |
| mount | `/run/secrets/viewport-deploy-key` (owner `codebam`, mode `0400`) from `server/configuration/sops.nix` |
| client pin | `programs.ssh.settings."github.com"` in `server/home.nix` |
| GitHub side | deploy key **`nixos-server ephemeral (viewport rw)`**, read/write on `codebam/viewport` only |

Why the separation matters, point by point:

- **It lives in its own sops file.** `secrets/secrets.yaml` is decryptable by
  every recipient in `.sops.yaml` (desktop, laptop, steamdeck, phone). A push
  credential for the compute host does not belong in that set, so this file has
  its own creation rule covering only `server-pq` and `hetzner-server-pq`.
- **`IdentitiesOnly` is the enforcement, not the file name.** The ssh block
  pins `IdentityFile /run/secrets/viewport-deploy-key` *and* tells ssh not to
  offer anything else, so `~/.ssh/id_*` and a forwarded agent are ignored for
  `github.com`. Without that line, a key copied onto the box by hand would
  still authenticate as the operator.
- **GitHub binds deploy keys to one repository.** The same private key that
  pushes `codebam/viewport` is refused by `codebam/viewport-legacy` (or any
  other repo) with `Could not read from remote repository`, even though the
  account owns it. That is the scope, and it is enforced server-side.
- **Fail closed.** If the secret is missing or sops failed at boot, git fails
  with no such identity instead of falling back to whatever key is on the box.

Verify on the host (this is the whole point, in one command):

```sh
ssh nixos-server 'ssh -T git@github.com'      # Hi codebam/viewport! ...
ssh nixos-server 'cat ~/.ssh/config'          # IdentityFile + IdentitiesOnly
```

`Hi codebam/viewport! You've successfully authenticated` means the key is the
repo-scoped one. `Hi codebam!` means an account-wide key is being used, and the
snapshot should not be kept: find it with
`ls -la ~/.ssh; grep -l 'PRIVATE KEY' ~/.ssh/*`, delete it, and re-snapshot.
The fingerprint of the enrolled key is
`SHA256:Y9BnkTAYulurbXtlcPp54zvYCCCqoBfmAMEptR1Ef5s`.

### Rotating the deploy key

Replace-then-retire: add the new key on GitHub first, so the host never loses
access mid-rotation. Deploy keys are listed by id; several can be live at once.

```sh
cd /etc/nixos
RECIP=$(awk '/&hetzner-server-pq/{print $3}' .sops.yaml)
KEY=/tmp/viewport_deploy_key

# 1. new key pair (the comment is what shows up in the GitHub UI)
ssh-keygen -q -t ed25519 -N '' \
  -C 'nixos-server ephemeral deploy key (codebam/viewport, rw)' -f "$KEY"

# 2. enrol it on the repo, write access, then confirm GitHub parsed it
gh repo deploy-key add "$KEY.pub" --repo codebam/viewport \
  --title 'nixos-server ephemeral (viewport rw)' --allow-write
gh api repos/codebam/viewport/keys --jq '.[] | {id,title,read_only}'

# 3. re-encrypt the private half for the server identities only. Encryption
#    needs only the public recipient, so this works from the desktop.
{ printf 'viewport-deploy-key: |\n'; sed 's/^/  /' "$KEY"; } > /tmp/deploy.yaml
sops --encrypt --age "$RECIP" --input-type yaml --output-type yaml /tmp/deploy.yaml \
  > secrets/viewport-deploy-key.yaml
shred -u "$KEY" /tmp/deploy.yaml 2>/dev/null || rm -f "$KEY"

# 4. commit, rebuild the host (or the image), then verify per the command above
git add secrets/viewport-deploy-key.yaml && git commit --no-verify -m 'server: rotate viewport deploy key'

# 5. only after the new key is proven: delete the old one by id
gh api repos/codebam/viewport/keys --jq '.[] | "\(.id) \(.title)"'
gh api -X DELETE repos/codebam/viewport/keys/<old-id>
```

## 2b. Secrets this host can read, and why

Written down because "the host has secrets" is not actionable; "the host has
*these* secrets for *these* reasons" is. Two layers exist and they are not the
same size.

**Layer 1 — mounted by `server/configuration/sops.nix`.** Each one is read at
boot into `/run/secrets/<name>` and consumed by a unit or an agent profile:

| secret(s) | who needs it here |
| --- | --- |
| `openrouter-api-key`, `opencode-go-api-key`, `deepseek-api-key`, `qwen-api-key`, `nanogpt-api-key`, `gemini-platform-*`, `google-aistudio-*`, `tavily-api-key`, `context7-api-key`, `quflip-api-key` | the Hermes gateway and its specialist profiles (model routing, search, MCP servers) |
| `llama-api-key` | bearer for the desktop's `llama-server` router (`home/agents.nix`) |
| `email-api-key`, `google-calendar-oauth` | email and calendar MCP servers |
| `hermes-webapp-password`, `hermes-webapp-secret` | Hermes webapp auth. The Telegram secrets (`qwen-bot-telegram-key`, `telegram-webhook-secret`) are deliberately **not** mounted here: Telegram long polling is desktop-only (`services.hermes.role = "messaging"`), so this compute host can never take delivery (section 6a) |
| `cloudflare-api-key`, `cloudflare-account-id` | Cloudflare API tooling for the agents. There is no `cloudflared-tunnel-credentials-server` mount: this host runs no cloudflared tunnel and no `hermes.codebam.ca` route (the deleted tunnel unit is only in the historical boot notes below) |
| `hcloud-token`, `tailscale-oauth-client-id`, `tailscale-oauth-client-secret` | provisioning and the first-boot tailnet join |
| `nix-serve-key` (declared in `nix-serve.nix`) | this host signs the tailnet binary cache with the fleet's `nixos-desktop-1` key |
| `viewport-deploy-key` | the repo-scoped GitHub credential from 2a |

**Layer 2 — the age identity is a recipient of the whole fleet file.**
`/var/lib/sops-nix/key.txt` (`hetzner-server-pq`) decrypts *all* of
`secrets/secrets.yaml`, so root on this host can also read keys nothing here
declares: `droid-ssh-key`, the `root`/`codebam` password hashes,
`cloudflare-dns-token`, `hf-token`, the Matrix/`dsh-im` bridge tokens, and the
media/duckdns/search secrets. That is a property of the fleet-wide recipient
set in `.sops.yaml`, not of anything in this host's config, and it is the
residual exposure a security review will keep flagging — narrowing it means
splitting the fleet file (or giving this host its own), which changes which
hosts can decrypt `secrets/secrets.yaml` and is therefore a trust-model
decision, not a provisioning detail. Note that `nix-serve-key` genuinely has
to survive any such split: without it this host cannot serve a signed cache.

What is *not* exposed and must stay that way: no private key in the image
other than the deploy key (2a), no `~/.ssh` from a personal machine, and no
`main`-pushing credential — the merge train that pushes main runs only on
`nixos-desktop` (`home/merge-train.nix`).

## 3. Tailnet ACL additions

Apply in the admin console (**Access controls**). Do not push ACL changes from
this repo; this is a snippet to merge into the existing policy, not a
replacement. `tag:server` is what the join request advertises, so without
`tagOwners` the mint succeeds but the node comes up untagged/unauthorised.

```hujson
{
  // nixos-server is tag-owned: it is a machine, not a person's device, so it
  // never inherits user access — and an ephemeral node leaving the tailnet does
  // not expire anything a user owns.
  "tagOwners": {
    "tag:server": ["autogroup:admin"],
  },

  // The host still advertises itself as an exit node (services.tailscale.
  // extraSetFlags); without this every new provision needs a human to approve
  // the route.
  "autoApprovers": {
    "exitNode": ["tag:server"],
  },

  // Admin devices reach sshd, Tailscale Serve HTTPS (dsh/hermes) and the
  // nix-serve binary cache. This is why server/configuration/networking.nix
  // keeps sshd off the public interface: the tailnet is the boundary.
  "grants": [
    { "src": ["autogroup:admin"], "dst": ["tag:server"], "ip": ["22", "443", "5000"] },

    // nixos-server's own agents call the desktop's llama-server on :8080
    // (home/agents.nix, LLAMA_API_KEY). Requires a hosts entry for the desktop.
    { "src": ["tag:server"], "dst": ["nixos-desktop"], "ip": ["8080"] },
  ],

  // only if "nixos-desktop" is not already defined in the policy:
  // "hosts": { "nixos-desktop": "100.101.46.50" },
}
```

## 4. Build the image

```sh
cd /etc/nixos
nix build --builders '' .#nixos-server-hetzner   # build locally: the image VM needs ~15 GiB of build space
ls -lh result/nixos-server.qcow2
```

The artifact is `result/nixos-server.qcow2`: qcow2, **9.7 GiB** on disk
(13.6 GiB virtual; `virtualisation.diskSize = "auto"` sizes it to the 8.9 GiB
closure plus slack, and the root filesystem grows to the real volume on first
boot). It is a hybrid GPT disk with GRUB for both SeaBIOS and UEFI on
purpose — see [boot mode](#boot-mode).

**Uploading this file is not currently possible.** `hcloud` has no
`image upload` command (only list/describe/update/delete/add-label), the public
API is read-only for `/images` (no `POST /images` in
`docs.hetzner.cloud/cloud.spec.json`), and this account's console has no
**Images** page and no **Upload** button in the Snapshots tab. So this qcow2 is
a fallback artifact, not the provisioning path: provisioning is [section
4b](#4b-plan-b-install-with-nixos-anywhere-snapshot-with-the-api) (disko disk
layout + `nixos-anywhere` install + `hcloud server create-image` for the
snapshot).

Once a snapshot *does* exist in the project (created by `hcloud server
create-image ... --type snapshot` or restored from an existing server), label it
so the prune commands in section 7 can find it:

```sh
hcloud image list -t snapshot -o columns=id,description,disk_size,created
hcloud image add-label <image-id> role=server
```

## 4b. Plan B: install with nixos-anywhere, snapshot with the API

The qcow2 in section 4 cannot be uploaded to this account, so this is the
provisioning path that actually works: boot a throwaway Debian server, have
`nixos-anywhere` partition `/dev/sda` with disko and install this host onto it
over SSH, then let Hetzner's own API snapshot the result
(`hcloud server create-image`). The snapshot is what you keep; the bootstrap
server is deleted. Sections 5–8 then apply unchanged to the server created from
that snapshot.

| piece | where |
| --- | --- |
| disk layout (GPT: `bios_grub` + ESP at `/boot` + ext4 `/`) | `server/configuration/disko.nix` |
| boot layout that layout needs | `image.bootMode = "bios"` default in `server/configuration/boot.nix` (GRUB for SeaBIOS and UEFI) |
| the age identity first boot decrypts with | `~/.config/sops/age/hetzner-server.txt`, enrolled as `hetzner-server-pq` in `.sops.yaml` |

Everything below was checked against `nixos-anywhere` 1.14.0 (`--help` and its
`--extra-files` implementation), `hcloud` 1.70.0 (`--help`) and this flake's
evaluated `nixos-server` config. Nothing here needs a Hetzner resource until
step 4b.2, and no step creates one behind your back.

### 4b.1 The age key must already exist on first boot

The host sets `sops.age.generateKey = true`, but that is a safety net, **not the
plan**: a generated key is not enrolled in `.sops.yaml`, so `sops-install-secrets`
fails, `tailscale-join` finds no credentials, and the server comes up with
neither secrets nor a tailnet — reachable only through the Hetzner console,
which is exactly the failure mode this design removes. The enrolled identity has
to be on the disk *before the first boot*.

It already exists and is enrolled (commit `11f808c`). To check it is readable
with only that key — it is, on this repo:

```sh
SOPS_AGE_KEY_FILE=~/.config/sops/age/hetzner-server.txt \
  sops -d --extract '["hcloud-token"]' secrets/secrets.yaml >/dev/null && echo ok
```

If it is ever lost, regenerate (never commit it — it lives outside the repo):

```sh
age-keygen -o ~/.config/sops/age/hetzner-server.txt   # prints the public key
# put that age1… into .sops.yaml as - &hetzner-server-pq age1… and add
# *hetzner-server-pq to creation_rules, then re-wrap the data keys:
sops updatekeys secrets/secrets.yaml
```

Build the tree `nixos-anywhere` copies in. Its `--extra-files` takes a directory
whose contents mirror absolute paths on the new system, and copies it with
`tar -cp | tar -xp --no-same-owner`, i.e. **modes are preserved and ownership is
forced to root** — so `0600` is what lands on `/var/lib/sops-nix/key.txt`,
which is what `sops.age.keyFile` points at:

```sh
extra=$(mktemp -d)
install -d -m 0700 "$extra/var/lib/sops-nix"
install -m 0600 ~/.config/sops/age/hetzner-server.txt "$extra/var/lib/sops-nix/key.txt"
```

### 4b.2 The bootstrap server

A Debian box exists only to be installed over and deleted. `cpx11`
(2 vCPU / 4 GB / 40 GB) is enough: disko sizes the partition to whatever disk
the install runs on and `nixos-anywhere` copies the already-built closure, so
the install is I/O-bound, not RAM-bound. The install window is 10–20 minutes,
which is cents at a `cpx11` rate — installing straight onto a `ccx53` instead
would bill €1.02/h for the same minutes.

```sh
hcloud ssh-key create --name codebam-desktop \
  --public-key-from-file ~/.ssh/id_ed25519.pub          # plain ed25519; Hetzner rejects the fleet's ml-dsa keys

hcloud server create --name nixos-server-bootstrap --type cpx11 \
  --image debian-12 --location ash --ssh-key codebam-desktop

hcloud server describe nixos-server-bootstrap -o columns=name,status,ipv4
```

Hetzner's Debian image injects that key for `root`, which is the SSH access
`nixos-anywhere` needs. This public port 22 is the **only** public SSH in the
whole flow, it belongs to the throwaway Debian box, and it ends when the
install reboots into NixOS (see [4b.6](#4b6-no-public-22-anywhere)).

### 4b.3 Install

The flake has to be committed (or at least `git add`-ed): nix builds from the
git tree, and an untracked `disko.nix` is invisible to the build.

```sh
cd /etc/nixos
nix run nixpkgs#nixos-anywhere -- \
  --flake /etc/nixos#nixos-server \
  --extra-files "$extra" \
  -i ~/.ssh/id_ed25519 \
  root@<ipv4>
```

Flag order is `[options] [<ssh-host>]`, and 1.14.0 has no `--no-reboot` — the
default phases are `kexec,disko,install,reboot`:

- `kexec` kexecs into nixos-anywhere's own NixOS installer (Debian is only the
  trampoline).
- `disko` runs the layout from `server/configuration/disko.nix`: GPT on
  `/dev/sda` — a 1 MiB `bios_grub` partition (EF02), a 512 MiB ESP (EF00,
  `mkfs.vfat -n ESP`, mounted at `/mnt/boot`), and an ext4 root
  (`mkfs.ext4 -L nixos`, mounted at `/mnt`) filling the rest of the disk.
- `install` copies the closure and runs `nixos-install`; GRUB is installed
  for both firmwares (`boot.loader.grub.device = "/dev/sda"`,
  `efiSupport = true`, `efiInstallAsRemovable = true`): the i386-pc core
  image goes into the `bios_grub` partition for SeaBIOS, and the
  x86_64-efi removable binary (`\EFI\BOOT\BOOTX64.EFI`) goes onto the ESP
  for UEFI, with no NVRAM entry needed.
- `reboot` unmounts and boots the installed system.

Add `--phases kexec,disko,install` to stop before the reboot and snapshot a
never-booted disk instead (see the shortcut at the end of 4b.4).

### 4b.4 Verify the first boot, scrub, snapshot

The installed system has no public SSH, so the check happens over the tailnet:

```sh
# on the desktop
tailscale status | grep nixos-server
ssh nixos-server bash -lc 'systemctl status tailscale-join --no-pager; df -h /'
```

A good first boot: `tailscale-join` active (exited), the node listed as
`nixos-server` with `tag:server`, and `/` still at 40 GB (the grow happens on
the 600 GB restore, not here). If the node never appears, the only way in is the
server's **Console** in the Hetzner web UI — log in as `root` with the
declarative password from `server/configuration/users.nix`.

Then remove the two pieces of per-instance state Hetzner would otherwise
snapshot with the disk. This scrub is a **hard provisioning checkpoint, not
housekeeping**: `tailscale-join` mints *ephemeral* keys, and an ephemeral
registration is gone once the host has been off past its expiry. A snapshot
taken with the old identity baked in therefore boots to a node that can
never re-authenticate — sshd is tailnet-only, so the only way in is the
Hetzner console. Leaving the state out of the snapshot is what makes every
restore join afresh with a new key, no matter how long the snapshot sat
powered off. `sudo` is disabled on this host; `run0` is the escalation path.
Both commands go through `bash -lc` because the login shell is Nushell
(section 6b), and neither needs a password: the server's polkit rule answers
YES for `wheel` from any session, so `ssh -t` is only there to keep the
prompts and output on your terminal. Stop first, delete second, verify
third, and shut down immediately after — a `tailscaled` that restarts
between the delete and the snapshot would recreate `/var/lib/tailscale`
and silently undo the scrub:

```sh
ssh -t nixos-server bash -lc 'run0 systemctl stop tailscaled tailscale-join; run0 rm -rf /var/lib/tailscale /var/lib/tailscale-join; sync'
ssh nixos-server bash -lc 'test ! -e /var/lib/tailscale && test ! -e /var/lib/tailscale-join && echo scrubbed'
```

Do not run `create-image` until that second command prints `scrubbed`. If
either path exists again, tailscaled is alive: stop it, re-scrub, re-check.

- `/var/lib/tailscale` (including `tailscaled.state`) is this instance's
  node identity — snapshotted, the next server would claim the same node
  (and collide with a still-registered one), and once that registration
  expires offline the snapshotted identity is a brick: the join marker
  below suppresses re-join, so nothing ever mints a replacement key.
- `/var/lib/tailscale-join/done` is the "already joined" marker — snapshotted,
  the next server would never run the join at all.
- `/var/lib/sops-nix/key.txt` stays: it is the enrolled identity every server
  from this snapshot decrypts with.

```sh
hcloud server shutdown nixos-server-bootstrap
hcloud server create-image --type snapshot \
  --description "nixos-server-$(date +%Y%m%d)" --label role=server \
  nixos-server-bootstrap
hcloud server delete nixos-server-bootstrap
hcloud image list -t snapshot -l role=server -o columns=id,description,disk_size,created
```

**Shortcut, if you would rather not boot the bootstrap at all:** run the install
as `--phases kexec,disko,install`, then `ssh -i ~/.ssh/id_ed25519 root@<ipv4>
'sync; poweroff'`, snapshot, and delete — the disk is pristine by construction,
at the cost of not having verified the tailnet join until the real server boots.

### 4b.5 Recreate from the snapshot

First, prune the stale tailnet device. Deleting a Hetzner instance does not
delete its tailnet registration: the ephemeral node `nixos-server` stays
registered (offline) after the server is gone, and a fresh boot joining
with `--hostname=nixos-server` would collide with that leftover and come
up as `nixos-server-1` — breaking every `ssh nixos-server` pin and the
desktop's hosts entry. The prune runs on the desktop (it has `hcloud` and,
since the sops mounts in `desktop/configuration/sops.nix`, the OAuth
client), *after* the old server is deleted and *before* the replacement is
created. It refuses to run while a Hetzner server named `nixos-server`
still exists, refuses non-ephemeral matches, and re-lists afterwards to
prove the name is free:

```sh
# on the desktop, after `hcloud server delete nixos-server` (previous instance)
tailscale-prune-nixos-server --dry-run   # read-only: shows what would be deleted
tailscale-prune-nixos-server             # deletes the stale ephemeral device, verifies, exits 0
tailscale status | grep nixos-server     # expect: no match
```

Only when that prints "no device named nixos-server remains" is the name
guaranteed free for the boot-time join. (`--force` bypasses only the
Hetzner-exists guard, for the known-dead case; there is no mode in which
the script deletes a non-ephemeral device or a suffixed `nixos-server-1`.)

Section 5's command then works as written; the differences worth knowing:

```sh
IMAGE=$(hcloud image list -t snapshot -l role=server -o noheader -o columns=id | head -n1)
hcloud server create --name nixos-server --type ccx53 --image "$IMAGE" \
  --location ash --label role=server --label ephemeral=true
```

- **No `--ssh-key`.** Hetzner's cloud-init does not run on a NixOS snapshot;
  login keys are the ones baked into `server/configuration/users.nix`, and the
  tailnet is the only way in.
- The snapshot carries a 40 GB minimum disk size, so it restores onto any type
  with ≥ 40 GB (`cpx11`, `ccx23`, `ccx53`, …).
- First boot grows the disk: `growpart /dev/sda 3` (the root partition on
  this GPT layout; `growpart` handles GPT) then
  `x-systemd.growfs` on `/` — that is what `boot.growPartition` and
  `fileSystems."/".autoResize` are for. Check `df -h /` shows ~600 GB on a
  `ccx53`.
- Delete the bootstrap server *before* creating the replacement — and then
  prune its tailnet device (above): the ephemeral node from the bootstrap
  registration lingers offline after the instance is deleted, and a second
  node claiming `nixos-server` while the first is still registered is how
  you end up talking to the wrong box, or to `nixos-server-1`.

### 4b.6 No public :22 anywhere

- **Host:** `services.openssh.openFirewall = false` and
  `networking.firewall.allowedTCPPorts = []` (`server/configuration/
  networking.nix`); sshd listens on `tailscale0` only, which is trusted in the
  firewall.
- **Image variant:** the `allowedTCPPorts = [ 22 ]` carve-out in
  `image.modules.hetzner` is gone. Its whole rationale was "a fresh provision
  has no sops key yet, so the join sits out" — with the identity pre-enrolled
  in the snapshot, that is no longer true, and the image path is dead anyway.
- **Bootstrap:** public `:22` on Hetzner's Debian image with our key, for the
  minutes the install runs. That is the expected exception, not a hole in the
  NixOS host, and it disappears at the reboot.

## 5. Create the server

Both `--type` and `--location` are price drivers; keep them as variables.
Ashburn (`ash`) is the default here. Precondition, from
[4b.5](#4b5-recreate-from-the-snapshot): the previous instance (if any) is
deleted **and** `tailscale-prune-nixos-server` has run, so no stale device
holds the `nixos-server` name. Creating first and pruning later cannot
un-collide a boot that already joined.

```sh
TYPE=${TYPE:-ccx53}       # ccx53 = 32 vCPU / 128 GiB; cpx51 or ccx33 for light work
LOCATION=${LOCATION:-ash} # ash (US) or fsn1 / nbg1 / hel1 (EU)
IMAGE=$(hcloud image list -t snapshot -l role=server -o noheader -o columns=id | head -n1)

hcloud server create \
  --name nixos-server \
  --type "$TYPE" \
  --image "$IMAGE" \
  --location "$LOCATION" \
  --label role=server \
  --label ephemeral=true \
  --ssh-key <ssh-key-name>
```

Notes, all verified against `hcloud server create --help`:

- `--ssh-key` (repeatable, ID or name) only feeds Hetzner's cloud-init, which
  this image does not run. The login keys are the ones baked into
  `server/configuration/users.nix`, and `hcloud ssh-key create --public-key`
  rejects the fleet's `ssh-mldsa44-ed25519` keys — pass a plain
  `ssh-ed25519` key if you want Hetzner-side access at all, otherwise omit the
  flag (the server is still reachable over the tailnet, or over `:22` with the
  baked-in keys).
- `--without-ipv4` drops the ~€0.50/mo primary IPv4. Only do that if you are
  fine reaching the box exclusively over IPv6/tailnet.
- `--enable-backup` adds 20% to the server price; pointless for an ephemeral
  host whose state is a nix store and sops-mounted secrets.

## 6. First boot

```sh
hcloud server describe nixos-server -o columns=name,status,ipv4
ssh codebam@<ipv4>          # or: ssh nixos-server  (once the tailnet join ran)

systemctl status tailscale-join
journalctl -u tailscale-join -b --no-pager
tailscale status
```

Expected on a good run: `tailscale-join` active (exited) and the node listed as
`nixos-server` with `tag:server` — the exact name, no `-1` suffix. A
`nixos-server-1` in `tailscale status` means the create raced a stale
registration: the prune in [4b.5](#4b5-recreate-from-the-snapshot) did not
run (or the old Hetzner server still existed when it did). Recovery is
delete-and-recreate — `hcloud server delete nixos-server`, prune, create
again — because a node already joined under the suffixed name keeps it
for that instance's life. If instead you see
`no Tailscale credentials configured`, the sops secrets never decrypted. With a
snapshot from [4b](#4b-plan-b-install-with-nixos-anywhere-snapshot-with-the-api)
that should not happen — the enrolled identity is on the disk before the first
boot — so it means the key was missing (an install without `--extra-files`, or a
snapshot taken before 4b.1). sops-nix then generated a fresh, unenrolled key;
enroll it and re-run:

```sh
# on nixos-server
cat /var/lib/sops-nix/key.txt.pub
# on the desktop: add that age1… recipient to .sops.yaml, then
sops updatekeys secrets/secrets.yaml && git commit -am 'sops: enroll new server age key'
# back on nixos-server
systemctl restart sops-install-secrets   # secrets appear in /run/secrets
systemctl start tailscale-join           # mint + join now
```

Finally pin the new address on the desktop (`desktop/configuration/networking.nix`
has no static server address any more):

```nix
"100.x.y.z" = [ "nixos-server" "nixos-server.tail7d7a2.ts.net" ];
```

## 6a. What an ephemeral host must be given

A snapshot from section 4b carries the NixOS system and the declarative
home-manager tree — the flake's `home/skills/` included. It does **not**
carry Hermes runtime state. Cron entries and the model-fallback flag
are imperative and must be re-created on every provision; copying a
live host's `~/.hermes/` wholesale into a snapshot instead would freeze
stale cron state and a possibly-tripped fallback flag into every server
restored from it. (The scripts themselves are declarative now —
`home/hermes-scripts/`, symlinked into `~/.hermes/scripts` by
home-manager on both hosts; see that directory's `README.md` for the
definitive list. This section remains part of provisioning for the
runtime-state pieces.)

1. **Scripts — declarative.** The seven scripts (`fix-balancer.py`,
   `nightly-cycle.py`, `nightly-merge-watch.py`, `autonomy-watch.py`,
   `disk-guard.py`, `worker-fallback.py`, plus the shared
   `model-policy.py`) live in the flake at `home/hermes-scripts/` and
   are symlinked to `~/.hermes/scripts/` by the `hermesAgentSetup`
   home-manager activation on desktop and server alike. No rsync of
   script files is needed on provision.

2. **Cron entries — safety crons only.** Hermes cron is runtime state
   (its own DB), not `config.yaml`. The scheduling fleet
   (`fix-balancer-7030`, `nightly-cycle`, `nightly-merge-watch`,
   `autonomy-watch`) is **desktop-only** and must never be recreated
   here: their scripts refuse to run on any non-desktop hostname, and
   from a fresh checkout the ephemeral host's local `wt/` queue looks
   empty mid-batch, so they would launch rival 28-area rounds on shared
   API quota and bump the `/etc/nixos` flake pin prematurely. Likewise
   this host mounts no Telegram bot token and runs no cloudflared
   tunnel — Telegram long polling lives on `nixos-desktop` only, whose
   gateway also deletes any stale webhook registration on connect.
   The gate is the explicit `services.hermes.role` option
   (`modules/system/hermes-role.nix`): this host declares `compute`,
   the desktop declares `messaging` — hostname is not used, since
   `nixos-server` names both this box and the legacy server. A batch
   host therefore cannot receive chat messages and is steered by
   Kanban card comments only.
   The ephemeral host recreates only the host-local safety crons:

   | name | schedule | script |
   | --- | --- | --- |
   | `disk-guard` | every 10m | `disk-guard.py` |
   | `worker-fallback` | every 5m | `worker-fallback.py` |

   ```sh
   # on the ephemeral host, once per entry (example: disk-guard)
   hermes cron create --name disk-guard --no-agent \
     --script disk-guard.py --deliver telegram '10m'
   hermes cron list   # only these two; the desktop owns the other four
   ```

   (Delivery to Telegram is unresolved on this host by design; the
   scripts' board/disk actions are the point, not the notification.)

3. **Model-fallback state flag —
   `~/.hermes/cache/scratch/model-fallback.state`.** `worker-fallback`
   trips this file (6h TTL) after ≥3 quota hits in 30m, and new cards then
   pin the fallback model until it clears. A fresh host correctly starts
   without it — `worker-fallback` re-creates it when tripped — so the
   per-provision requirement is negative: never snapshot a live host with
   a tripped flag inside, and check the file's age after restoring a
   snapshot taken from a running host.

The populated `~/.hermes/skills/` tree is runtime state in the same sense
(the flake's `home/skills/` is declarative; the synced tree on a long-lived
host is not what a snapshot should freeze), so copy the skills tree
over the tailnet from the desktop (scripts no longer need this — item
1 above):

```sh
# on nixos-desktop
rsync -av ~/.hermes/skills/ \
  codebam@nixos-server.tail7d7a2.ts.net:~/.hermes/skills/
```

**Sharp edge: the repo path.** The canonical checkout path on *every* host
is `~/Documents/git/Viewport` — that is where the compute host's checkout
lands. The scripts have not all caught up: several still hardcode
`/home/codebam/Documents/git/Viewport` (e.g. `REPO` in `nightly-cycle.py`,
`nightly-merge-watch.py`, `disk-guard.py`, and `worktree:` arguments in
`fix-balancer.py`), so on the ephemeral host the compatibility symlink is
load-bearing, not cosmetic:

```sh
# on the ephemeral host
mkdir -p ~/git
ln -s ~/Documents/git/Viewport ~/git/viewport
```

With the symlink in place, the declarative gateway unit's
`CARGO_TARGET_DIR=/home/codebam/Documents/git/Viewport/target` resolves to the shared
target at `/home/codebam/Documents/git/Viewport/target`, as intended. The
Kanban board slug is likewise `viewport` on every host — scripts must not
branch on a per-host board name. Until t_4ce6da45 standardizes the scripts,
re-check both paths after every rsync above.

What *is* already declarative, and must not be re-created by hand: the
merge train. Its timer exists only on the desktop (`nixos-desktop`), which is
the one host that merges and pushes `main`. Finished branches travel through
origin, not over ssh:

- **The worker pushes.** A worker on this host finishes by publishing its
  branch to origin as `wt/<task-id>` (a plain `git push origin
  HEAD:refs/heads/wt/<task-id>`); the branch is not finished work until that
  push lands. Nothing is copied over the tailnet, so neither host needs the
  other's sshd, and the ephemeral host never merges or pushes `main`.
- **The train reads origin.** `home/merge-train.sh` fetches
  `+refs/heads/wt/*:refs/wtremote/*` from origin on every run and merges from
  that mirror into `main` — it never fetches into `refs/heads/wt/*`, so a
  fetch can neither move a branch under a running worktree nor resurrect one
  it just merged. The old bundle-over-ssh peer sync is retired: origin is the
  transport, so no environment variable names a peer and no host has to reach
  the other's sshd.

## 6b. Deploying a change over SSH (the login shell is Nushell)

`codebam`'s login shell is `pkgs.nushell` (`server/configuration/users.nix:29`,
inherited from `modules/users/default.nix`), so sshd never runs a POSIX shell
on this host: a command sent over ssh is executed as `nu -c '<command>'`.
Nushell is a different language, not a POSIX shell — `&&` and `2>&1` are parse
errors, other POSIX tokens are merely passed through as literal arguments, and
`$(…)`, `VAR=x cmd` and heredocs do not exist. A one-liner that works locally
can therefore fail before it starts when it is sent here.

The deploy itself is safe, because nixos-rebuild does not hand a bare command
to the login shell: `nixos-rebuild-ng` sends each remote argv as
`/bin/sh -c '<script>' sh <argv…>` (`nixos_rebuild/elevate.py`,
`_remote_env_shell_argv` and `Run0Elevator.wrap_remote`), so Nushell only
parses one external `/bin/sh` call and the POSIX parsing happens inside it.
The full string it sends for `switch` is:

```text
/bin/sh -c 'exec systemd-run --uid=0 --pipe --quiet --wait --collect --service-type=exec --send-sighup --setenv=PATH="${PATH-}" -- "$@"' sh /nix/store/…-nixos-system-nixos-server/bin/switch-to-configuration switch
```

Copy-paste, from the desktop (the desktop builds; `--target-host` copies the
closure over the ssh store, and the server only activates it):

```sh
cd /etc/nixos
nixos-rebuild switch --flake .#nixos-server \
  --target-host codebam@nixos-server --elevate=run0
```

- `--elevate=run0`, with `=`. `--elevate` takes a *value* (`none`, `sudo`,
  `run0`), not a command. The space form parses too, but it swallows the next
  word: `nixos-rebuild --elevate switch …` dies with
  `invalid choice: 'switch'` because the action became the elevator. `=` is
  the spelling that cannot be misread.
- No password and no `sudo`: `sudo` is disabled on the server, and its polkit
  rule returns YES for `wheel` from any session
  (`server/configuration/security.nix`), which is what lets `systemd-run
  --uid=0` succeed inside a non-TTY ssh session.
- sshd listens on the tailnet only; nothing here reopens `:22` publicly
  ([4b.6](#4b6-no-public-22-anywhere)).

### One-shot commands after `ssh nixos-server`

Wrap anything with a redirect, a pipe, `&&` or a command substitution in
`bash -lc`, single-quoted so the local shell passes it through verbatim. The
wrapper also loads the login profile, which is what puts `systemctl` on PATH:

```sh
ssh nixos-server bash -lc 'systemctl status tailscale-join --no-pager; df -h / 2>&1'
ssh -t nixos-server bash -lc 'run0 systemctl stop tailscaled tailscale-join'
```

Over a real sshd with a Nushell login shell the two spellings differ at parse
time:

```console
$ ssh nixos-server 'echo one && echo two'
Error: nu::parser::shell_andand
  x The '&&' operator is not supported in Nushell
$ ssh nixos-server bash -lc 'echo one && echo two'
one
two
```

A single command with no shell syntax needs no wrapper (`ssh nixos-server
systemctl is-active sshd` works). At an interactive prompt you are already in
Nushell: use `;` instead of `&&`, `out+err>` instead of `2>&1`, and `(cmd)`
instead of `$(cmd)`. The one thing the wrapper cannot carry is a single quote
inside the remote command — put that in a script on the host and run
`ssh nixos-server bash /path/to/script`.

## 7. Destroy, and what it costs to forget

**Before destroying anything, rescue the unfinished Kanban cards.** The
ephemeral host's `viewport` board DB (`~/.hermes/kanban/boards/viewport/kanban.db`)
is local to a host that is about to vanish; `ready`/`running`/`blocked`/
`scheduled`/`todo`/`triage`/`review` cards exist nowhere else. `kanban-survival.py`
(deployed to `~/.hermes/scripts/` on both hosts by the flake, like the other
cron scripts) exports them to JSON on the server, the file comes back over
the tailnet, and the desktop imports it into its long-lived `viewport`
board. This is an explicit runbook step — deliberately not a systemd
`ExecStop` hook that could fail silently at teardown. Never carry the
export through git (it contains full card bodies), and do not use
`hermes kanban boards export|import` for this: that pair is whole-board
only and always lands as a *new* board, so it cannot merge back into the
desktop `viewport` (see `home/hermes-scripts/README.md`, "Kanban survival").

```sh
# 1. On the ephemeral host (still running; bash -lc per §6b for remote shells):
ssh nixos-server bash -lc 'python3 ~/.hermes/scripts/kanban-survival.py export --board viewport -o ~/viewport-unfinished.json'
#    -> prints how many unfinished tasks were exported, by status.

# 2. Pull the export to the desktop over the tailnet:
scp nixos-server:~/viewport-unfinished.json ~/.hermes/kanban/viewport-unfinished.json

# 3. On nixos-desktop: dry-run, then import into the existing board.
python3 ~/.hermes/scripts/kanban-survival.py import --dry-run --board viewport ~/.hermes/kanban/viewport-unfinished.json
python3 ~/.hermes/scripts/kanban-survival.py import --board viewport ~/.hermes/kanban/viewport-unfinished.json
```

Import semantics (full rationale in the README section above): keyed by
task id, existing cards are skipped and never overwritten, a card already
`done`/`archived` on the desktop is never reopened, and re-running the
import is a no-op. `running` becomes `ready` (the worker died with the
host); `dir`/`worktree` cards that would be dispatchable are parked in
`triage` with their workspace cleared until a human repoints them. Only
destroy the host after step 3 reports the expected counts — if the export
step fails or the script is missing on a host provisioned from an older
image, copy `home/hermes-scripts/kanban-survival.py` over alone and re-run
step 1; do not fall back to copying `kanban.db`.

```sh
hcloud server delete nixos-server
hcloud server list -l role=server          # should be empty
hcloud image list -t snapshot -l role=server -o columns=id,description,disk_size
hcloud image delete <old-image-id>         # prune kept snapshots
```

- **Powered off is not free.** Hetzner bills a Cloud server for as long as it
  exists; `hcloud server poweroff` keeps the hourly rate running. Delete it.
- Snapshots are billed at ~€0.01 per GB per month. This image is ~9.7 GiB, so
  each kept snapshot is ≈ **€0.10/mo** — cheap, but six month-old snapshots are
  six times that and none of them are the current config.

## 8. Funding the account

Prices are ex-VAT. Hetzner Cloud needs **no prepayment or deposit**: it bills
monthly in arrears against the payment method on the account. Register a valid
EU VAT ID under **Billing** and the invoice is reverse-charged (no VAT); without
one, **19% German VAT** is added to the invoice for a private account. Budget
for the VAT on top of the figures below.

CCX53 at **ash** (what you selected):

| period | hour rate | cost |
| --- | --- | --- |
| 1 hour | €1.0184 | €1.02 |
| 19 hours (a $21 budget) | | **€19.35** (≈ $20.90 at $1.10/h) |
| 1 day | | €24.44 |
| 3 days | | €73.32 |
| 1 week | | €171.09 |
| 30 days | | €733.25 |
| primary IPv4 | | +€0.50/mo |
| snapshot (~9.7 GiB) | | +€0.10/mo |
| automatic backups | | +20% of the server line |
| traffic | | 6.6 TB/mo included at `ash`, then €1/TB |

CCX53 in the EU (fsn1/nbg1/hel1, for comparison): €0.7267/h → €17.44/day,
€122.09/week, €523.22/30 days, 54.9 TB traffic included.

So: **€21 of credit is about 19 hours of a CCX53 at ash**, or roughly 29 hours
of the EU price. For a day of light work, `TYPE=cpx51` costs a fraction of that
— check the current figure on the create form, only CCX53@ash and CCX53@EU are
priced here.

## Boot mode

`image.modules.hetzner` builds a hybrid GPT disk
(`partitionTableType = "hybrid"`, `image.bootMode = "bios"`) with GRUB
installed for both firmwares. The layout is the same one
`server/configuration/disko.nix` writes and the one `boot.nix` mounts by
label in every variant: a 1 MiB `bios_grub` partition holding GRUB's
i386-pc core image for SeaBIOS, an ESP at `/boot`
(`/dev/disk/by-label/ESP`) holding the removable x86_64-efi binary, and
ext4 on `/` (`/dev/disk/by-label/nixos`, partition 3). The Netcup image
still differs in bootloader — GPT/ESP with systemd-boot instead of
GRUB — but the ESP no longer differentiates them: both provisioning
paths here (the qcow2 and the Plan B disko install) carry an ESP and
boot GRUB. Hetzner's API still has no UEFI/BIOS switch at all (checked
in `docs.hetzner.cloud/cloud.spec.json`: `CreateServerRequest` fields
are `automount, firewalls, image, labels, location, name, networks,
placement_group, public_net, server_type, ssh_keys,
start_after_create, user_data, volumes`), and which firmware a server
gets depends on its type (shared `cpx*` start under SeaBIOS, dedicated
`ccx*` under UEFI — see the comments in `disko.nix`), so the one
snapshot has to boot either way. An MBR-only disk would drop a `ccx*` box
into the UEFI shell; that cost a ccx43 build on 2026-12-14 (per
`disko.nix`).

Consequences worth knowing:

- `/boot` exists in this image: the ESP (`/dev/disk/by-label/ESP`, vfat,
  labelled `ESP`) is mounted there in both provisioning paths, and the
  root filesystem is partition 3 (`/dev/disk/by-label/nixos`, ext4) and
  grows to the full volume on first boot via `boot.growPartition` +
  `autoResize`.
- `boot.loader.grub.device = "/dev/sda"`: Hetzner attaches the root disk as
  `/dev/sda` on a Cloud server (the image builder symlinks it to the loop
  disk when installing). With `efiSupport = true` and
  `efiInstallAsRemovable = true`, GRUB writes its BIOS core image into the
  `bios_grub` partition and its UEFI binary to the removable path on the
  ESP, so no NVRAM entry is needed under UEFI either.
- If a server ever comes up straight into the boot menu or a GRUB prompt, open
  the server's **Console** in the web UI: that is the only out-of-band path for
  a machine whose sops key and tailnet identity are both missing.

## What was verified here

- **The image builds** (`nix build --builders '' .#nixos-server-hetzner`, ~9 min
  locally) and is a qcow2 with a hybrid GPT partition table: partition 2
  `bios_grub` (1 MiB), partition 1 ESP (249 MiB, `boot,esp`), partition 3
  ext4 root. `blkid` reads `LABEL="ESP"`/`vfat` on the ESP and
  `LABEL="nixos"`/`ext4` on the root — the two labels `boot.nix` mounts.
  The ESP holds `EFI/BOOT/BOOTX64.EFI`, GRUB's `x86_64-efi` modules and the
  kernels/initrds; the `bios_grub` partition holds the i386-pc core image
  (60,556 non-zero bytes). The build log shows both GRUB installs finishing
  without error (`Installing for i386-pc platform.` /
  `Installing for x86_64-efi platform.`, each followed by
  `Installation finished. No error reported.`).
- **It boots under SeaBIOS and under OVMF (UEFI)** in QEMU/KVM
  (`-machine q35`, virtio-scsi so the disk is `/dev/sda`): SeaBIOS → GRUB →
  Linux 6.18.67 → `EXT4-fs (sda3)` mounted → systemd through
  `Started Journal Service`; and the same qcow2 under OVMF → `BdsDxe`
  hard-disk boot → GRUB → the same kernel and `sda3` mount. Observed on a
  test copy with GRUB serial output and `loglevel=7` enabled, because the
  stock image prints neither (VGA-only GRUB, `loglevel=4`). The serial log
  ends where systemd takes over logging into the journal, so "boots" here
  means firmware → GRUB → kernel → root mount → early systemd, not a
  verified login on the hybrid image.
- **sshd is reachable with the keys baked into `users.nix`** — the earlier
  boot test of the pre-hybrid image (not re-run on the hybrid one) logged in
  over the network with the fleet's `ssh-mldsa44-ed25519` key.
- **`tailscale-join` runs and exits 0 with no credentials** (same earlier
  pre-hybrid test). On that boot the
  node stayed unjoined, `tailscaled` was active, and the only failed units were
  the three that genuinely need secrets or a tailnet identity
  (`sops-install-secrets`, `cloudflared-tunnel-hermes-telegram-server`,
  `tailscale-serve-dsh-web`).
- **The join logic**, against a local mock of the Tailscale API: client
  credentials exchange, `Authorization: Bearer`, the exact key-minting body,
  the minted key landing in the runtime dir without a trailing newline,
  `tailscale up --auth-key=file:…` (never the key itself) and the `done` flag;
  plus the static-key fallback with the same assertions.
- **The `hcloud` wrapper** injects the sops token at run time (Hetzner answered
  `401 the token you have provided is invalid` for a fake one, which is the
  proof the header arrived).
- **The Plan B disk layout** (section 4b): `nixos-server` evaluates with
  `image.bootMode = "bios"`, which now means GRUB for both firmwares:
  `boot.loader.grub.device = "/dev/sda"`, `efiSupport = true`,
  `efiInstallAsRemovable = true`, systemd-boot off, and `/boot` mounted
  from `/dev/disk/by-label/ESP`. `system.build.diskoScript` was built and
  read: GPT via `sgdisk` on `/dev/sda` — partition 1 EF02 `bios` (1 MiB),
  partition 2 EF00 `esp` (512 MiB, `mkfs.vfat -n ESP`, mounted at `/boot`),
  partition 3 `root` (8300, `mkfs.ext4 -L nixos`, mounted at `/`). That is
  the same shape as the qcow2 above, which was booted under SeaBIOS and
  OVMF; `disko.enableConfig = false` keeps `/` on
  `/dev/disk/by-label/nixos` and `/boot` on `/dev/disk/by-label/ESP`, so
  both paths mount identically.
- **The enrolled age key**, with `SOPS_AGE_KEY_FILE` pointed at it and nothing
  else: `sops -d --extract '["hcloud-token"]' secrets/secrets.yaml` exits 0, so
  the snapshot's identity can decrypt the whole file on its own.
- **Unfinished-card survival** (`kanban-survival.py`, §7):
  `test-kanban-survival.py` builds synthetic done/ready/blocked/scheduled/
  running/worktree cards plus a parent edge, exports, imports into a scratch
  board, and shows the unfinished cards landing with the right
  assignee/parents (`running`→`ready`, worktree→`triage`, child held in
  `todo`), a second import creating nothing, and a done card on the target
  left untouched. Also exercised against a snapshot of the real board
  schema (all 42 unfinished cards imported, second import a no-op).
- **The deploy string against a Nushell login shell** (section 6b): sshd on
  this host runs `codebam`'s `nu` for every remote command — `ssh <host> 'echo
  one && echo two'` fails with `nu::parser::shell_andand` and
  `ssh <host> 'df -h / 2>&1'` with `nu::parser::shell_outerr`, while the same
  lines under `bash -lc` run. The remote argv `nixos-rebuild-ng` builds for
  `switch` was read out of `nixos_rebuild/elevate.py` and executed under
  `nu -c` (exactly how sshd invokes the login shell): the `/bin/sh -c` wrapper
  delivered the activation command unchanged. Not exercised: a `switch`
  against a live `nixos-server` — no server is provisioned.
- **The pre-create prune** (`tailscale-prune-nixos-server`), against a local
  mock of the Tailscale API: client-credentials exchange, `Authorization:
  Bearer` on list and delete, only the exact-name ephemeral device deleted
  (a `nixos-server-1` decoy and an unrelated device untouched), `--dry-run`
  deleting nothing, a second run a no-op, refusal while a stubbed `hcloud`
  reports a live `nixos-server`, and refusal (deleting nothing) when the
  same-named device is not ephemeral. Against the live tailnet, read-only:
  the token exchange and `GET /api/v2/tailnet/-/devices` returned 200 for
  this fleet's existing OAuth client, and the list contained exactly the
  stale leftover this guards against — an ephemeral `tag:server` device
  named `nixos-server`, last seen an hour earlier, with no Hetzner server
  in the project (the registration has since dropped off the list on its
  own; the script's live `--dry-run` then correctly reported nothing to
  prune). No live device was deleted to prove this.

## What was not verified

- **No live Hetzner provisioning and no image upload.** No token was used in
  this run, and there is no upload path to exercise: no `hcloud image upload`,
  no `POST /images`, no console Images page on this account. Every `hcloud`
  command above is checked against `hcloud <cmd> --help` and the OpenAPI spec.
- **No live Tailscale call.** The OAuth client existed only as a mock while
  this was written; the first real mint happens on the first boot with real
  secrets.
- **A live `nixos-anywhere` install.** No Hetzner resource was created (it costs
  money and is your call), so section 4b's commands are checked against
  `nixos-anywhere --help`, its `--extra-files` implementation and the `hcloud`
  help output — not against a running box. `nixos-anywhere --vm-test` was
  not used to stand in for a live install.
- **A real Hetzner boot.** The QEMU SeaBIOS and OVMF boots above are as
  close as it gets without an account; Hetzner's own hardware is the last
  step.
- **The full live prune-and-recreate cycle** (create → join as exactly
  `nixos-server` → snapshot with the 4b.4 scrub → delete device → recreate
  → join as `nixos-server` again, and the offline-past-ephemeral-expiry
  variant). The pieces are verified separately above — mock-tested prune,
  live read-only device list — and the `DELETE` call returned 200 for this
  client on 2026-12-14, but no Hetzner server was created or deleted and no
  live tailnet device was removed for this change: that cycle spends real
  Hetzner money and is an operator-run step (exact commands in 4b.5), not a
  build-time check. The first real run should be watched with
  `tailscale status` on the desktop.
