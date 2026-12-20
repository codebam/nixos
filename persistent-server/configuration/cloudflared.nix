{ config, ... }:
{
  # Outbound-only Cloudflare tunnel for the persistent server's public
  # endpoints. Uses the pre-existing `hermes-telegram-server` tunnel and its
  # SOPS credential (TunnelID 94f313ae-dda9-4ed8-bac3-708efdc20d50):
  #   - obsidian.codebam.ca -> loopback nginx -> CouchDB (127.0.0.1:5984)
  #   - hermes.codebam.ca   -> loopback nginx -> Hermes webapp (127.0.0.1:9119)
  #   - webhook.codebam.ca  -> loopback nginx -> Telegram webhook (127.0.0.1:8443)
  # The loopback-only nginx vhosts enforce Host/Origin proxying; no public web
  # ports are opened (cloudflared is outbound-only).
  services = {
    cloudflared = {
      enable = true;
      tunnels.hermes-telegram-server = {
        credentialsFile = config.sops.secrets.cloudflared-tunnel-credentials-server.path;
        ingress = {
          "obsidian.codebam.ca" = "http://127.0.0.1:80";
          "hermes.codebam.ca" = "http://127.0.0.1:80";
          "webhook.codebam.ca" = "http://127.0.0.1:80";
        };
        default = "http_status:404";
      };
    };

    # Public Hermes Webapp dashboard for this server, matching the desktop vhost
    # shape: loopback-only nginx -> gateway webapp on 127.0.0.1:9119 with basic
    # auth from the sops `hermes-env` template. cloudflared is the only ingress.
    nginx.virtualHosts."hermes.codebam.ca" = {
      listen = [
        {
          addr = "127.0.0.1";
          port = 80;
        }
        {
          addr = "[::1]";
          port = 80;
        }
      ];
      extraConfig = ''
        allow 127.0.0.1;
        allow ::1;
        deny all;
      '';
      locations."/" = {
        proxyPass = "http://127.0.0.1:9119";
        proxyWebsockets = true;
        extraConfig = ''
          proxy_set_header Host $host;
          proxy_set_header X-Real-IP $remote_addr;
          proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
          proxy_set_header X-Forwarded-Proto https;
          proxy_buffering off;
          proxy_cache off;
          proxy_read_timeout 3600s;
        '';
      };
    };

    # Public Telegram webhook ingress for this server: loopback nginx -> Hermes
    # gateway webhook listener (127.0.0.1:8443, TELEGRAM_WEBHOOK_HOST=127.0.0.1 in
    # home/hermes.nix). Telegram POSTs updates to /telegram; the gateway verifies
    # each request against TELEGRAM_WEBHOOK_SECRET (sops hermes-env) before
    # dispatch, and TELEGRAM_ALLOWED_USERS pins who it obeys anyway. cloudflared
    # is the only ingress; the webhook port itself is never exposed.
    nginx.virtualHosts."webhook.codebam.ca" = {
      listen = [
        {
          addr = "127.0.0.1";
          port = 80;
        }
        {
          addr = "[::1]";
          port = 80;
        }
      ];
      extraConfig = ''
        allow 127.0.0.1;
        allow ::1;
        deny all;
      '';
      locations."/" = {
        proxyPass = "http://127.0.0.1:8443";
        extraConfig = ''
          proxy_http_version 1.1;
          proxy_set_header Host $host;
          proxy_set_header X-Real-IP $remote_addr;
          proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
          proxy_set_header X-Forwarded-Proto https;
        '';
      };
    };
  };

  systemd.services.cloudflared-tunnel-hermes-telegram-server.serviceConfig = {
    MemoryMax = "256M";
    TasksMax = 128;
  };
}
