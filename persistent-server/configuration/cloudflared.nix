{ config, ... }:
{
  # Outbound-only Cloudflare tunnel for the persistent server's public
  # endpoints. Uses the pre-existing `hermes-telegram-server` tunnel and its
  # SOPS credential (TunnelID 94f313ae-dda9-4ed8-bac3-708efdc20d50):
  #   - obsidian.codebam.ca -> loopback nginx -> CouchDB (127.0.0.1:5984)
  #   - webhook.codebam.ca  -> Telegram webhook listener (127.0.0.1:8443, direct)
  #   - ci.codebam.ca       -> nixbot CI service (127.0.0.1:8010, direct)
  # The Hermes webapp is deliberately NOT here: it is tailnet-only via
  # Tailscale Serve (server/configuration/services.nix), so there is no
  # hermes.codebam.ca record.
  # The loopback-only nginx vhosts enforce Host/Origin proxying; no public web
  # ports are opened (cloudflared is outbound-only).
  services = {
    cloudflared = {
      enable = true;
      tunnels.hermes-telegram-server = {
        credentialsFile = config.sops.secrets.cloudflared-tunnel-credentials-server.path;
        ingress = {
          "obsidian.codebam.ca" = "http://127.0.0.1:80";
          "webhook.codebam.ca" = "http://127.0.0.1:8443";
          "ci.codebam.ca" = "http://127.0.0.1:8010";
        };
        default = "http_status:404";
      };
    };

  };

  systemd.services.cloudflared-tunnel-hermes-telegram-server.serviceConfig = {
    MemoryMax = "256M";
    TasksMax = 128;
  };
}
