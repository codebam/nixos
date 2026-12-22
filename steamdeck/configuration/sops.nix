{
  # Decrypts with the preserved codebam user age key configured as mkDefault
  # in modules/system/gcs-nix-cache.nix (codebam-steamdeck-pq in .sops.yaml).
  sops.secrets.openrouter-api-key = {
    owner = "codebam";
    mode = "0400";
  };
}
