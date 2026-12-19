{ config, ... }:
{
  # Outbound-only Cloudflare tunnel for the persistent server's Obsidian LiveSync
  # CouchDB endpoint. Uses the pre-existing `hermes-telegram-server` tunnel and
  # its SOPS credential (TunnelID 94f313ae-dda9-4ed8-bac3-708efdc20d50); the
  # loopback-only nginx vhost from modules/services/obsidian-livesync.nix
  # proxies obsidian.codebam.ca to CouchDB on 127.0.0.1:5984. No public web
  # ports are opened (cloudflared is outbound-only).
  services.cloudflared = {
    enable = true;
    tunnels.hermes-telegram-server = {
      credentialsFile = config.sops.secrets.cloudflared-tunnel-credentials-server.path;
      ingress = {
        "obsidian.codebam.ca" = "http://127.0.0.1:80";
      };
      default = "http_status:404";
    };
  };

  systemd.services.cloudflared-tunnel-hermes-telegram-server.serviceConfig = {
    MemoryMax = "256M";
    TasksMax = 128;
  };
}
