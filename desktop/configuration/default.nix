{
  imports = [
    ../hardware-configuration.nix
    ./sops.nix
    ./boot.nix
    ./cloudflared.nix
    ./environment.nix
    ./flaresolverr.nix
    ./hardware.nix
    # ./cloudflare-ddns.nix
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

  # The only messaging host: Telegram long polling + the scheduling cron
  # fleet live here (modules/system/hermes-role.nix). The ephemeral
  # nixos-server is role=compute and gets neither.
  services.hermes = {
    role = "messaging";
    telegramGateway = false; # Telegram gateway moved to nixos-server
  };
}
