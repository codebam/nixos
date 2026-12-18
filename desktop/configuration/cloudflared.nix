{
  config,
  ...
}:
{
  # Outbound-only Cloudflare tunnel so nothing listens on the WAN.
  # tg.codebam.ca serves the Matrix appservice webhook bridge (/_matrix/,
  # /healthz -> :3081) through a loopback-only nginx vhost below, and
  # hermes.codebam.ca serves nixos-desktop's Hermes Webapp dashboard (:9119,
  # basic-auth protected). obsidian.codebam.ca serves the Self-hosted LiveSync
  # CouchDB endpoint through its loopback nginx vhost; auth is CouchDB's own
  # (no Cloudflare Access because the Obsidian plugin cannot complete Access
  # OAuth). Hermes Telegram delivery remains outbound long
  # polling from the nixos-desktop gateway itself (home/hermes.nix); compute
  # hosts still forbid hermes.codebam.ca via modules/system/hermes-role.nix.
  services.cloudflared = {
    enable = true;
    tunnels.hermes-telegram = {
      credentialsFile = config.sops.secrets.cloudflared-tunnel-credentials.path;
      ingress = {
        "tg.codebam.ca" = "http://127.0.0.1:80";
        "hermes.codebam.ca" = "http://127.0.0.1:80";
        "obsidian.codebam.ca" = "http://127.0.0.1:80";
        # Local llama-server router (Bearer auth via llama-cpp-api-key).
        "llm.codebam.ca" = "http://127.0.0.1:8080";
      };
      default = "http_status:404";
    };
  };

  services.nginx.virtualHosts = {
    "tg.codebam.ca" = {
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
      locations = {
        "/_matrix/".proxyPass = "http://127.0.0.1:3081";
        "= /healthz".proxyPass = "http://127.0.0.1:3081";
        "/".return = "404";
      };
    };

    # Always-on Hermes Webapp dashboard (home/hermes.nix, basic_auth in
    # desktop/configuration/sops.nix), fronted by cloudflared at root `/`.
    "hermes.codebam.ca" = {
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
  };

  systemd.services.cloudflared-tunnel-hermes-telegram.serviceConfig = {
    MemoryMax = "512M";
    TasksMax = 128;
  };
}
