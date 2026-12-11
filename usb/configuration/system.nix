{ lib, ... }:
{
  system.stateVersion = "26.05";

  # Trim NixOS manual/doc bloat inside the 32 GiB USB budget.
  documentation.nixos.enable = false;

  # Adapt build parallelism to whatever CPU the stick is booted on, and prune
  # old generations aggressively so /nix stays comfortably inside 32 GiB.
  nix = {
    settings = {
      max-jobs = "auto";
      cores = 0;
      auto-optimise-store = true;
    };
    gc.options = lib.mkForce "--delete-older-than 7d";
  };
}
