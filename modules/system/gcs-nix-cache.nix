{ config, lib, ... }:
{
  # Private GCS S3-compatible binary cache fed by Google Cloud Build
  # (cloudbuild.yaml, us-central1). Priority 41 sits below the free
  # tailnet caches (nixos-server 25, nixos-desktop 30) and cache.nixos.org (40) so hosts pull stock
  # nixpkgs from cache.nixos.org and only incur GCS egress for custom
  # derivations built on Cloud Build.
  #
  # Kept in its own module (rather than modules/system/nix.nix) so nixos-usb,
  # which intentionally omits sops-nix, keeps evaluating cleanly.
  nix.settings.extra-substituters = [
    "s3://codebam-nix-cloudbuild-cache?endpoint=https://storage.googleapis.com&region=us-central1&profile=gcp-nix-cache&priority=41"
  ];

  sops = {
    # Desktop and server override these with their host-level keys
    # (/persistent/var/lib/sops-nix/key.txt and /var/lib/sops-nix/key.txt);
    # laptop and steamdeck have no dedicated sops.nix and decrypt with the
    # preserved codebam user age key already enrolled in .sops.yaml.
    defaultSopsFile = lib.mkDefault ../../secrets/secrets.yaml;
    defaultSopsFormat = lib.mkDefault "yaml";
    age = {
      # mkForce so nixpkgs' default host-key path isn't concatenated at mkDefault priority.
      sshKeyPaths = lib.mkForce [ ];
      keyFile = lib.mkDefault "/persistent/home/codebam/.config/sops/age/keys.txt";
      generateKey = lib.mkDefault false;
    };

    # Read-only HMAC key for nix-cache-reader@codebam-nix-cloudbuild
    # (roles/storage.objectViewer on gs://codebam-nix-cloudbuild-cache only).
    secrets = {
      gcs-nix-cache-hmac-access-id = { };
      gcs-nix-cache-hmac-secret = { };
    };

    templates."gcs-nix-cache-aws-credentials" = {
      content = ''
        [gcp-nix-cache]
        aws_access_key_id = ${config.sops.placeholder.gcs-nix-cache-hmac-access-id}
        aws_secret_access_key = ${config.sops.placeholder.gcs-nix-cache-hmac-secret}
      '';
      owner = "root";
      group = "wheel";
      mode = "0440";
    };
  };

  systemd.services.nix-daemon.environment = {
    AWS_SHARED_CREDENTIALS_FILE = config.sops.templates."gcs-nix-cache-aws-credentials".path;
    AWS_EC2_METADATA_DISABLED = "true";
    # AWS SDK C++ >= 1.11 enables trailing crc32 chunked checksums by default,
    # which GCS S3 Interop rejects unless restricted to when_required.
    AWS_REQUEST_CHECKSUM_CALCULATION = "when_required";
    AWS_RESPONSE_CHECKSUM_VALIDATION = "when_required";
  };
}
