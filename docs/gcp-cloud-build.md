# GCP Cloud Build + GCS Private Nix Binary Cache

On-demand remote Nix flake builds on Google Cloud Build (`E2_HIGHCPU_32`, 32 vCPUs) backed by a private S3-compatible GCS binary cache in `us-central1`.

## Architecture

- **GCP Project:** `codebam-nix-cloudbuild` (billing linked to `My Billing Account 1`)
- **GCS Binary Cache Bucket:** `gs://codebam-nix-cloudbuild-cache`
  - Region: `us-central1` (matches Cloud Build's default worker pool -> $0.00/GiB transfer between workers and cache)
  - Storage class: `STANDARD`, uniform bucket-level access, `public-access-prevention=enforced`
  - Lifecycle: abort incomplete multipart uploads after 7 days
- **GCS Source Staging Bucket:** `gs://codebam-nix-cloudbuild-source` (`us-central1`, 1-day auto-delete lifecycle for local `gcloud builds submit .` tarballs)
- **Least-Privilege Service Accounts** (IAM/bucket settings configured in GCP per runbook; not stored in this repo):
  - `nix-builder@codebam-nix-cloudbuild.iam.gserviceaccount.com`
    - `roles/logging.logWriter` (project)
    - `roles/storage.objectAdmin` (`gs://codebam-nix-cloudbuild-cache` only)
    - `roles/storage.objectViewer` (`gs://codebam-nix-cloudbuild-source` only)
    - `roles/secretmanager.secretAccessor` (only the 3 cache/signing secrets below)
  - `nix-cache-reader@codebam-nix-cloudbuild.iam.gserviceaccount.com`
    - `roles/storage.objectViewer` (`gs://codebam-nix-cloudbuild-cache` only)
- **Secrets (GCP Secret Manager, `us-central1` per runbook; `cloudbuild.yaml` tracks `versions/latest`):**
  - `nix-signing-key`: dedicated private Nix cache signing key (`gcp-nix-cache-1`)
  - `gcs-hmac-access-id`: HMAC access ID for `nix-builder`
  - `gcs-hmac-secret`: HMAC secret for `nix-builder`
- **NixOS Host Secrets (SOPS `secrets/secrets.yaml`):**
  - `gcs-nix-cache-hmac-access-id`: read-only HMAC access ID for `nix-cache-reader`
  - `gcs-nix-cache-hmac-secret`: read-only HMAC secret for `nix-cache-reader`
  - Rendered to `/run/secrets/rendered/gcs-nix-cache-aws-credentials` (profile `[gcp-nix-cache]`, `root:wheel`, mode `0440`), passed to `nix-daemon` via `AWS_SHARED_CREDENTIALS_FILE`, with `AWS_EC2_METADATA_DISABLED=true` and `AWS_REQUEST_CHECKSUM_CALCULATION=when_required` / `AWS_RESPONSE_CHECKSUM_VALIDATION=when_required` (GCS S3 interop rejects AWS SDK >= 1.11 trailing checksums).
  - Enabled on `nixos-desktop`, `nixos-laptop`, `nixos-steamdeck` (`modules/default.nix`), `nixos-server` (`persistent-server/configuration/default.nix`), and `nixos-server-ephemeral` (`server/configuration/default.nix`); not `nixos-usb` (no sops-nix) and not `droid@debian`.

## Cost & Cache Priority Design

- **Same-region `us-central1`:** Cloud Build workers pull cached custom dependencies and push newly built closures within `us-central1` at $0 transfer cost.
- **Substituter chain (`modules/system/nix.nix` + `modules/system/gcs-nix-cache.nix`):** `nixos-server` (`25`, omitted on `nixos-server` itself) -> `nixos-desktop` (`30`, omitted on `nixos-desktop` itself) -> free `cache.nixos.org` (`40`) -> private GCS (`41`). Both tailnet caches sign with `nixos-desktop-1`; GCS signs with `gcp-nix-cache-1`. `connect-timeout = 5` and `fallback = true` keep an unreachable substituter from turning a rebuild into a source build. Hosts always pull stock nixpkgs from `cache.nixos.org` first and only hit GCS (incurring internet egress) for custom/uncached derivations.
- **Incremental `post-build-hook` upload:** Cloud Build signs (`gcp-nix-cache-1`) and uploads (`compression=zstd`) each newly built derivation's closure as it finishes (`nix copy` skips paths already cached in GCS), followed by an idempotent final closure upload.

## Usage

`nix-cloud-build` is installed declaratively via `home/gcp-cloud-build.nix` on every `./home` host (`nixos-desktop`, `nixos-laptop`, `nixos-steamdeck`), `nixos-server`, and `nixos-server-ephemeral`.

```bash
# Build a remote flake target on E2_HIGHCPU_32 (zero local upload)
nix-cloud-build github:codebam/nixos#ripwire

# Build a full NixOS system closure remotely and cache all non-upstream derivations
nix-cloud-build github:codebam/nixos#nixosConfigurations.nixos-desktop.config.system.build.toplevel

# Build from an unpushed local checkout (stages into us-central1 source bucket)
nix-cloud-build .#packages.x86_64-linux.ripwire

# Cheap smoke test on Cloud Build's default 1-vCPU worker
nix-cloud-build --machine-type default nixpkgs#hello

# Submit asynchronously without holding the terminal open
nix-cloud-build --async github:codebam/viewport#viewport
```

Supported flags (`home/gcp-cloud-build.nix`):

- `--machine-type TYPE` — `default`/`unspecified` (drops `machineType` and uses 100 GB disk), `e2-highcpu-32`, `e2-highcpu-8`, or another GCE machine type (upper-cased).
- `--local DIR` — submit `DIR` as build source (`#gcs-source-staging-dir=gs://codebam-nix-cloudbuild-source/staging`); auto-enabled when the target flake ref starts with `.`/`./`/`/`.
- `--timeout DUR` — override Cloud Build timeout (default `7200s` in `cloudbuild.yaml`).
- `--max-jobs N`, `--cores N`, `--extra-args STR`, `--config PATH`, `--async`, `-h/--help`.
- Env: `NIX_CLOUDBUILD_PROJECT` (default `codebam-nix-cloudbuild`), `NIX_CLOUDBUILD_SOURCE_BUCKET` (default `codebam-nix-cloudbuild-source`).
- Positional target must be `<flake-ref>#<attr>` (split at the first `#`); `nixpkgs#hello` passes `_FLAKE_REF=nixpkgs`, `_FLAKE_ATTR=hello` verbatim (worker resolves the registry ref). Substitutions use the `^::^` delimiter.

Raw `gcloud` invocation (without wrapper):

```bash
gcloud builds submit --no-source \
  --project=codebam-nix-cloudbuild \
  --config=cloudbuild.yaml \
  --substitutions='^::^_FLAKE_REF=github:codebam/nixos::_FLAKE_ATTR=packages.x86_64-linux.ripwire'
```

Cloud Build runs as `nix-builder@codebam-nix-cloudbuild.iam.gserviceaccount.com` (`serviceAccount:` in `cloudbuild.yaml`), injects the three Secret Manager secrets as env vars (`NIX_SIGNING_KEY`, `GCS_HMAC_ACCESS_ID`, `GCS_HMAC_SECRET`), and builds with `sandbox = false`, `filter-syscalls = false`, `max-jobs`/`cores` auto-tuned (4/8 on >=16 vCPU, 2/0 otherwise).

## Secret Rotation

- **Rotate reader HMAC key (NixOS hosts):**
  1. `gcloud storage hmac create nix-cache-reader@codebam-nix-cloudbuild.iam.gserviceaccount.com --project=codebam-nix-cloudbuild`
  2. Update `gcs-nix-cache-hmac-access-id` and `gcs-nix-cache-hmac-secret` in `secrets/secrets.yaml` via `sops secrets/secrets.yaml`, rebuild & switch hosts.
  3. Deactivate and delete the old HMAC key with `gcloud storage hmac update --deactivate <ACCESS_ID> --project=codebam-nix-cloudbuild` and `gcloud storage hmac delete <ACCESS_ID> --project=codebam-nix-cloudbuild` (check current `gcloud storage hmac --help` for exact flag placement).
- **Rotate builder HMAC key (Cloud Build):**
  1. `gcloud storage hmac create nix-builder@codebam-nix-cloudbuild.iam.gserviceaccount.com --project=codebam-nix-cloudbuild`
  2. Add new versions to `gcs-hmac-access-id` and `gcs-hmac-secret` in Secret Manager (`cloudbuild.yaml` tracks `versions/latest`).
  3. Deactivate and delete the old HMAC key (same `<ACCESS_ID>` commands as above).
- **Rotate Nix signing key:**
  1. Generate a new keypair with `nix key generate-secret --key-name gcp-nix-cache-2`.
  2. Add the new public key alongside `gcp-nix-cache-1:...` in `modules/system/nix.nix` (`extra-trusted-public-keys`) and `cloudbuild.yaml` (`_CACHE_PUBLIC_KEY`).
  3. Add the new private key as a new version of `nix-signing-key` in Secret Manager.
