---
name: gcp-nix-build
description: Run remote Nix flake builds (NixOS configs, Rust/C++/Go packages, heavy derivations) on Google Cloud Build (`E2_HIGHCPU_32`) backed by the private `us-central1` GCS binary cache. Use whenever the user asks for a remote GCP build, Cloud Build offload, or GCS Nix cache operation.
---

# Remote GCP Nix Builds (`nix-cloud-build`)

Use the declarative `nix-cloud-build` CLI (installed on `PATH` by `/etc/nixos/home/gcp-cloud-build.nix`) to run remote `x86_64-linux` Nix flake builds on Google Cloud Build and cache signed outputs in the private `us-central1` GCS binary cache.

## Infrastructure Defaults

- **GCP Project:** `codebam-nix-cloudbuild`
- **Binary Cache:** `gs://codebam-nix-cloudbuild-cache` (`us-central1`, private, signed with `gcp-nix-cache-1`, zstd NARs, `priority=41` on NixOS hosts)
- **Source Staging:** `gs://codebam-nix-cloudbuild-source` (`us-central1`, 1-day auto-delete)
- **Worker Default:** `E2_HIGHCPU_32` (32 vCPU / 32 GB RAM, 200 GB disk, `max-jobs=4`, `cores=8`, 2h timeout)
- **Config & Docs:** `/etc/nixos/cloudbuild.yaml`, `/etc/nixos/docs/gcp-cloud-build.md`

## Commands

```bash
# Public remote flake target (zero local upload via --no-source)
nix-cloud-build github:codebam/nixos#ripwire
nix-cloud-build github:codebam/nixos#nixosConfigurations.nixos-desktop.config.system.build.toplevel

# Local / unpushed / private repo (stages source to us-central1 bucket)
nix-cloud-build .#packages.x86_64-linux.<pkg>
nix-cloud-build --local /path/to/repo .#<attr>

# Heavy single-crate Rust / LTO / C++ builds (avoid 32 GB RAM OOM)
nix-cloud-build --max-jobs 1 --cores 32 .#<attr>
nix-cloud-build --max-jobs 2 --cores 16 .#<attr>

# Cheap smoke test or pipeline verification (free-tier default 1-vCPU worker)
nix-cloud-build --machine-type default <flake-ref>#<attr>

# Submit asynchronously without holding the terminal open
nix-cloud-build --async <flake-ref>#<attr>

# Other supported flags: --timeout DUR, --extra-args STR, --config PATH
```

## Pulling Results Locally

All SOPS-enabled NixOS hosts (`nixos-desktop`, `nixos-laptop`, `nixos-steamdeck`, `nixos-server`, `nixos-server-ephemeral`) already configure `nix-daemon` with the private GCS substituter (`priority=41`), `gcp-nix-cache-1` public key, and SOPS-rendered read-only HMAC credentials (`/run/secrets/rendered/gcs-nix-cache-aws-credentials`).

After `nix-cloud-build` finishes, simply run `nix build <target>` (or `nixos-rebuild`) locally: Nix substitutes the signed binary closure from GCS automatically without recompiling.

## Rules & Gotchas

- **Smoke tests must use cheap workers:** Never spin up `E2_HIGHCPU_32` just to test provisioning, scripts, or tiny derivations — always pass `--machine-type default` (or `--machine-type e2-highcpu-8` for moderate builds).
- **Flake output required:** The worker runs `nix build`, not stateful `cargo build`. For incremental Rust caching across builds, structure the flake with `crane` (`buildDepsOnly` -> `cargoArtifacts` -> `buildPackage`) so `post-build-hook` caches `cargoArtifacts` in GCS.
- **Local `.gcloudignore`:** When submitting a local directory (`.#attr`), ensure heavy/ignored paths (`.git/`, `target/`, `result*`) are excluded via `.gcloudignore` so uploads stay small.
- **Sandbox constraint:** Inside a `bwrap` sandbox (no network / synthetic `$HOME` without `~/.config/gcloud`), `nix-cloud-build` cannot reach GCP — ask the user to toggle `/bwrap off` first.
- **Architecture:** Cloud Build workers are `x86_64-linux` (use flake `pkgsCross` / cross toolchains if targeting other architectures).
