# Documentation

Runbooks and reference notes for this flake, versioned with the checkout
(`/etc/nixos` on impermanent hosts, `~/nixos` on `nixos-server`); history lives
in git. See [`../AGENTS.md`](../AGENTS.md) for the agent working contract and
[`../README.md`](../README.md) for the human map of hosts and services.

| Doc | Status | What it covers |
| --- | --- | --- |
| [`nixos-server-persistent.md`](nixos-server-persistent.md) | Current ops runbook | Hetzner cx53 persistent server, roles, tunnel, LiveSync, R2 backups, restic, `hermes-main-build`, nixbot, cache, layout, verification; history at bottom |
| [`obsidian-livesync.md`](obsidian-livesync.md) | Current reference | Obsidian Self-hosted LiveSync + CouchDB + headless mirror + intake archiver |
| [`vultr-ephemeral-server.md`](vultr-ephemeral-server.md) | Current runbook | Ephemeral compute host provision/verify/teardown + Kanban survival §7 |
| [`nixos-server-ovh-migration.md`](nixos-server-ovh-migration.md) | Cancelled playbook, kept for reference; read caveats first | Historical OVH migration plan and transferable lessons |
| [`gcp-cloud-build.md`](gcp-cloud-build.md) | Reference | GCP Cloud Build + private GCS Nix binary cache and rotation |
| [`build-throughput.md`](build-throughput.md) | Reference | Measured shared cargo target lock ceiling + worker policy/merge train |
