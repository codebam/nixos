# GCP Cloud Build + GCS Private Nix Binary Cache

On-demand remote Nix flake builds on Google Cloud Build (`E2_HIGHCPU_32`, 32 vCPUs) backed by a private S3-compatible GCS binary cache in `us-central1`.

## Architecture

- **GCP Project:** `codebam-nix-cloudbuild` (billing linked to `My Billing Account 1`)
- **GCS Binary Cache Bucket:** `gs://codebam-nix-cloudbuild-cache`
  - Region: `us-central1` (matches Cloud Build's default worker pool -> $0.00/GiB transfer between workers and cache)
  - Storage class: `STANDARD`, uniform bucket-level access, `public-access-prevention=enforced`
  - Lifecycle: abort incomplete multipart uploads after 7 days
- **GCS Source Staging Bucket:** `gs://codebam-nix-cloudbuild-source` (`us-central1`, 1-day auto-delete lifecycle for local `gcloud builds submit .` tarballs)
- **Least-Privilege Service Accounts:**
  - `nix-builder@codebam-nix-cloudbuild.iam.gserviceaccount.com`
    - `roles/logging.logWriter` (project)
    - `roles/storage.objectAdmin` (`gs://codebam-nix-cloudbuild-cache` only)
    - `roles/storage.objectViewer` (`gs://codebam-nix-cloudbuild-source` only)
    - `roles/secretmanager.secretAccessor` (only the 3 cache/signing secrets below)
  - `nix-cache-reader@codebam-nix-cloudbuild.iam.gserviceaccount.com`
    - `roles/storage.objectViewer` (`gs://codebam-nix-cloudbuild-cache` only)
- **Secrets (GCP Secret Manager, `us-central1`):**
  - `nix-signing-key`: dedicated private Nix cache signing key (`gcp-nix-cache-1`)
  - `gcs-hmac-access-id`: HMAC access ID for `nix-builder`
  - `gcs-hmac-secret`: HMAC secret for `nix-builder`
- **NixOS Host Secrets (SOPS `secrets/secrets.yaml`):**
  - `gcs-nix-cache-hmac-access-id`: read-only HMAC access ID for `nix-cache-reader`
  - `gcs-nix-cache-hmac-secret`: read-only HMAC secret for `nix-cache-reader`
  - Rendered to `/run/secrets/rendered/gcs-nix-cache-aws-credentials` (profile `[gcp-nix-cache]`) and passed to `nix-daemon` via `AWS_SHARED_CREDENTIALS_FILE`.

## Cost & Cache Priority Design

- **Same-region `us-central1`:** Cloud Build workers pull cached custom dependencies and push newly built closures within `us-central1` at $0 transfer cost.
- **Substituter priority (`41`):** Tailnet `nixos-desktop` (`30`) -> free `cache.nixos.org` (`40`) -> private GCS (`41`). Hosts always pull stock nixpkgs from `cache.nixos.org` first and only hit GCS (incurring internet egress) for custom/uncached derivations.
- **Incremental `post-build-hook` upload:** Cloud Build signs (`gcp-nix-cache-1`) and uploads (`compression=zstd`) each newly built derivation's closure as it finishes, skipping paths already cached in GCS, followed by an idempotent final closure upload.

## Usage

`nix-cloud-build` is installed declaratively via `home/gcp-cloud-build.nix`:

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

# Additional flags: --local, --extra-args, --cores, --timeout, --config
```

Raw `gcloud` invocation (without wrapper):

```bash
gcloud builds submit --no-source \
  --project=codebam-nix-cloudbuild \
  --config=cloudbuild.yaml \
  --substitutions='^::^_FLAKE_REF=github:codebam/nixos::_FLAKE_ATTR=packages.x86_64-linux.ripwire'
```

## Secret Rotation

- **Rotate reader HMAC key (NixOS hosts):**
  1. `gcloud storage hmac create nix-cache-reader@codebam-nix-cloudbuild.iam.gserviceaccount.com --project=codebam-nix-cloudbuild`
  2. Update `gcs-nix-cache-hmac-access-id` and `gcs-nix-cache-hmac-secret` in `secrets/secrets.yaml` via `sops secrets/secrets.yaml`, rebuild & switch hosts.
  3. Deactivate and delete the old HMAC key with `gcloud storage hmac update --deactivate` and `delete`.
- **Rotate builder HMAC key (Cloud Build):**
  1. `gcloud storage hmac create nix-builder@codebam-nix-cloudbuild.iam.gserviceaccount.com --project=codebam-nix-cloudbuild`
  2. Add new versions to `gcs-hmac-access-id` and `gcs-hmac-secret` in Secret Manager (`cloudbuild.yaml` tracks `versions/latest`).
  3. Deactivate and delete the old HMAC key.
- **Rotate Nix signing key:**
  1. Generate a new keypair with `nix key generate-secret --key-name gcp-nix-cache-2`.
  2. Add the new public key alongside `gcp-nix-cache-1:...` in `modules/system/nix.nix` and `cloudbuild.yaml` (`_CACHE_PUBLIC_KEY`).
  3. Add the new private key as a new version of `nix-signing-key` in Secret Manager.
