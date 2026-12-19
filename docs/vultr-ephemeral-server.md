# Ephemeral Vultr `nixos-server-ephemeral` (`nixos-anywhere`, no snapshot)

`nixos-server-ephemeral` is an on-demand compute host spun up on **Vultr**
directly with **`nixos-anywhere`** — no custom images or snapshots. Every
session creates a fresh VM, installs the flake directly over SSH, joins the
tailnet with an ephemeral key, runs work, exports unfinished Kanban cards back
to the desktop, and deletes the instance.

Persistent state (CouchDB/LiveSync, Telegram gateway, `/srv/git`, R2 backups)
lives on the persistent Hetzner host `nixos-server` (see
`docs/nixos-server-persistent.md`).

| Component | Where it lives |
| --- | --- |
| Flake output | `nixosConfigurations.nixos-server-ephemeral` (`flake.nix`) |
| Disk layout (`/dev/vda`, hybrid GPT) | `server/configuration/disko.nix` |
| Boot loader (hybrid GRUB for SeaBIOS + UEFI) | `server/configuration/boot.nix` |
| Tailnet auto-join (`tailscale-join`) | `server/configuration/tailscale.nix` |
| Secrets & deploy key | `server/configuration/sops.nix` + `.sops.yaml` |
| Desktop CLI wrappers | `vultr-cli`, `nixos-anywhere`, `tailscale-prune-nixos-server` (`desktop/home.nix`) |

## Prerequisites (one-time)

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
   replaces it.

## Spin up (no snapshot)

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
install -d -m 0755 "$extra/var/lib/sops-nix"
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

## Verify

On first boot `tailscale-join` mints an ephemeral `tag:server` key and joins as
`nixos-server-ephemeral` (public `:22` is closed):

```bash
ssh codebam@nixos-server-ephemeral.tail7d7a2.ts.net
systemctl status tailscale-join sops-install-secrets nix-serve
```

## Teardown

```bash
# 1. Export unfinished Kanban cards back to the desktop (on the server):
python3 ~/.hermes/scripts/kanban-survival.py export > /tmp/cards.json
# Copy to desktop and run `kanban-survival.py import /tmp/cards.json`.

# 2. Delete the Vultr instance:
vultr-cli instance list
vultr-cli instance delete <INSTANCE_ID>

# 3. Remove the leftover ephemeral tailnet registration:
tailscale-prune-nixos-server
```

## Sizing notes

`server/configuration/nix.nix` defaults to `max-jobs = 2; cores = 4` so
mid-size plans do not OOM during LLVM builds. Adjust `home/hermes.nix` worker
caps if you regularly spin up smaller or larger Vultr plans.
