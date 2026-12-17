{ modulesPath, ... }:
{
  imports = [
    (modulesPath + "/profiles/qemu-guest.nix")

    ../../modules/system/nixpkgs.nix
    ../../modules/system/nix.nix
    ../../modules/system/gcs-nix-cache.nix
    ../../modules/system/journald.nix
    ../../modules/system/sysctl.nix
    ../../modules/system/time.nix
    ../../modules/system/zram.nix
    ../../modules/system/hermes-role.nix
    ../../modules/programs/pass-sops.nix
    ../../modules/lix.nix
    ../../modules/users/subids.nix

    ./boot.nix
    ./disko.nix
    ./networking.nix
    ./tailscale.nix
    ./nix.nix
    ./nix-serve.nix
    ./services.nix
    ./security.nix
    ./environment.nix
    ./virtualisation.nix
    ./users.nix
    ./sops.nix
    ./system.nix
  ];

  # Explicit compute role (modules/system/hermes-role.nix): no Telegram
  # token, no cloudflared tunnel, no scheduling crons on this host -- a
  # batch host cannot receive chat messages and is steered by Kanban
  # card comments only. Declared here rather than inferred from the
  # hostname, which this config shares with the legacy server.
  services.hermes.role = "compute";
}
