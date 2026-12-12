{
  config,
  ...
}:
{
  # Outbound-only Cloudflare tunnel for the Hermes Telegram webhook on
  # nixos-server. hermes.codebam.ca resolves to Cloudflare and forwards to
  # the gateway's loopback webhook listener 127.0.0.1:8443
  # (TELEGRAM_WEBHOOK_* in home/hermes.nix, secret in the sops hermes-env
  # template). Locally-managed tunnel: credentials from SOPS, ingress
  # declared here. This is a separate tunnel from the desktop's
  # hermes-telegram tunnel (tg.codebam.ca -> Matrix bridge on nixos-desktop),
  # which must keep serving the Matrix appservice webhook bridge.
  services.cloudflared = {
    enable = true;
    tunnels.hermes-telegram-server = {
      credentialsFile = config.sops.secrets.cloudflared-tunnel-credentials-server.path;
      ingress = {
        "hermes.codebam.ca" = "http://127.0.0.1:8443";
      };
      default = "http_status:404";
    };
  };

  systemd.services.cloudflared-tunnel-hermes-telegram-server.serviceConfig = {
    MemoryMax = "512M";
    TasksMax = 128;
  };
}
