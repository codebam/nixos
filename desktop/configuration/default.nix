{
  imports = [
    ../hardware-configuration.nix
    ./sops.nix
    ./boot.nix
    ./cloudflared.nix
    ./ember-dictate.nix
    ./environment.nix
    ./flaresolverr.nix
    ./hardware.nix
    ./networking.nix
    ./nix.nix
    ./nix-serve.nix
    ./preservation.nix
    ./searx.nix
    ./programs.nix
    ./plasma.nix
    ./services.nix
    ./system.nix
    ./auto-upgrade.nix
    ./systemd.nix
    ./users.nix
  ];

  # The messaging/scheduling host: the merge/cron scheduling fleet lives
  # here (modules/system/hermes-role.nix). Telegram webhook gateway moved to
  # persistent nixos-server; the ephemeral server is role=compute.
  services.hermes = {
    role = "messaging";
    telegramGateway = false; # Telegram gateway moved to nixos-server
  };
}
