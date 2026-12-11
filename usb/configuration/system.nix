{ lib, ... }:
{
  system.stateVersion = "26.05";

  # Trim manual/man/info doc bloat inside the 32 GiB USB budget.
  documentation.enable = false;

  # Adapt build parallelism to whatever CPU the stick is booted on, and prune
  # old generations aggressively so /nix stays comfortably inside 32 GiB.
  nix = {
    settings = {
      max-jobs = "auto";
      cores = 0;
      auto-optimise-store = true;
      min-free = 2 * 1024 * 1024 * 1024;
      max-free = 6 * 1024 * 1024 * 1024;
    };
    gc.options = lib.mkForce "--delete-older-than 7d";
  };
}
