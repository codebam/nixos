{ config, lib, ... }:
let
  cfg = config.nixosServerPersistent.hyperliquidAgent;
in
{
  # Default-off on purpose: this credential authorises an automated trading
  # agent, and nothing on the host consumes it yet. It stays unmounted until
  # explicitly opted in for review; enabling only declares the existing
  # encrypted key from secrets/secrets.yaml (defaultSopsFile in sops.nix) as
  # a root-only file. No service or automation is wired here.
  options.nixosServerPersistent.hyperliquidAgent.enable = lib.mkEnableOption ''
    mounting the hyperliquid-agent-private-key SOPS secret on nixos-server.
  '';

  config = lib.mkIf cfg.enable {
    sops.secrets."hyperliquid-agent-private-key" = {
      owner = "root";
      group = "root";
      mode = "0400";
    };
  };
}
