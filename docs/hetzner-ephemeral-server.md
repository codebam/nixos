# Ephemeral Hetzner nixos-server

`nixos-server` is no longer a long-lived VPS. It is a Hetzner Cloud instance
created from a NixOS snapshot this flake builds, which joins the tailnet by
itself on first boot using a single-use key minted through the Tailscale API.
Delete the server when you are done; the snapshot is the thing worth keeping.

| piece | where |
| --- | --- |
| image (BIOS/GRUB qcow2) | `image.modules.hetzner` in `server/configuration/boot.nix` |
| tailnet join unit | `server/configuration/tailscale.nix` (`tailscale-join.service`) |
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
replace that setup to gain nothing — nix-serve, cloudflared and nginx never
resolve tailnet names. If you later want `ssh nixos-desktop.tail7d7a2.ts.net`
to work without a pin, drop the flag.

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
boot). It is BIOS/GRUB on purpose — see [boot mode](#boot-mode).

**Uploading this file is not currently possible.** `hcloud` has no
`image upload` command (only list/describe/update/delete/add-label), the public
API is read-only for `/images` (no `POST /images` in
`docs.hetzner.cloud/cloud.spec.json`), and this account's console has no
**Images** page and no **Upload** button in the Snapshots tab. So this qcow2 is
a fallback artifact, not the provisioning path: provisioning is `t_54fadc6a`
(disko disk layout + `nixos-anywhere` into rescue mode + `hcloud server
create-image` for a later snapshot), documented in the Plan B section below.

Once a snapshot *does* exist in the project (created by `hcloud server
create-image ... --type snapshot` or restored from an existing server), label it
so the prune commands in section 7 can find it:

```sh
hcloud image list -t snapshot -o columns=id,description,disk_size,created
hcloud image add-label <image-id> role=server
```

## 5. Create the server

Both `--type` and `--location` are price drivers; keep them as variables.
Ashburn (`ash`) is the default here.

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
`nixos-server` with `tag:server`. If instead you see
`no Tailscale credentials configured`, the sops secrets never decrypted — on a
fresh instance the age key does not exist yet:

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

## 7. Destroy, and what it costs to forget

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

`image.modules.hetzner` builds an MBR disk with GRUB on `/dev/sda`
(`image.bootMode = "bios"`), not the GPT/ESP/systemd-boot layout the Netcup
image uses. Hetzner Cloud custom images are booted by SeaBIOS, and the API's
`CreateServerRequest` has no UEFI/BIOS switch at all (checked in
`docs.hetzner.cloud/cloud.spec.json`: `automount, firewalls, image, labels,
location, name, networks, placement_group, public_net, server_type, ssh_keys,
start_after_create, user_data, volumes`), so the image has to carry a boot
layout that works without firmware help. BIOS/GRUB also still boots behind CSM
if Hetzner ever defaults to OVMF.

Consequences worth knowing:

- `/boot` does not exist in this image; the root filesystem is the whole disk
  (`/dev/disk/by-label/nixos`, ext4) and grows to the full volume on first boot
  via `boot.growPartition` + `autoResize`.
- `boot.loader.grub.device = "/dev/sda"`: Hetzner attaches the root disk as
  `/dev/sda` on a Cloud server (the image builder symlinks it to the loop disk
  when installing).
- If a server ever comes up straight into the boot menu or a GRUB prompt, open
  the server's **Console** in the web UI: that is the only out-of-band path for
  a machine whose sops key and tailnet identity are both missing.

## What was verified here

- **The image builds** (`nix build --builders '' .#nixos-server-hetzner`, ~9 min
  locally) and is a qcow2 with an MBR (`dos`) partition table, a single ext4
  partition, `0x55aa` boot signature and GRUB stage1 — not a GPT/ESP layout.
- **It boots under SeaBIOS**, the firmware Hetzner Cloud gives a custom image:
  the same qcow2 was booted in QEMU/KVM (`-machine q35`, virtio-scsi so the disk
  is `/dev/sda`) and went SeaBIOS → "Booting from Hard Disk" → GRUB → Linux
  6.18.67 → multi-user, with `/dev/sda1` mounted on `/`.
- **sshd is reachable with the keys baked into `users.nix`** — the boot test
  logged in over the network with the fleet's `ssh-mldsa44-ed25519` key.
- **`tailscale-join` runs and exits 0 with no credentials.** On that boot the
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

## What was not verified

- **No live Hetzner provisioning and no image upload.** No token was used in
  this run, and there is no upload path to exercise: no `hcloud image upload`,
  no `POST /images`, no console Images page on this account. Every `hcloud`
  command above is checked against `hcloud <cmd> --help` and the OpenAPI spec.
- **No live Tailscale call.** The OAuth client existed only as a mock while
  this was written; the first real mint happens on the first boot with real
  secrets.
- **A real Hetzner boot.** SeaBIOS + virtio-scsi in QEMU is as close as it gets
  without an account; Hetzner's own hardware is the last step.
