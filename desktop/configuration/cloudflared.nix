{
  config,
  ...
}:
{
  # Outbound-only Cloudflare tunnel so nothing listens on the WAN.
  # tg.codebam.ca serves the Matrix appservice webhook bridge (/_matrix/,
  # /healthz -> :3081) through a loopback-only nginx vhost below, and
  # hermes.codebam.ca and obsidian.codebam.ca moved to nixos-server-persistent's
  # own cloudflared tunnel; the desktop connector now serves only tg and llm.
  # Hermes Telegram delivery remains outbound long polling from the desktop
  # gateway itself (home/hermes.nix); the persistent compute host serves the
  # public Hermes webapp via its explicit allowPublicWebapp opt-in.
  services.cloudflared = {
    enable = true;
    tunnels.hermes-telegram = {
      credentialsFile = config.sops.secrets.cloudflared-tunnel-credentials.path;
      ingress = {
        "tg.codebam.ca" = "http://127.0.0.1:80";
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
  };

  systemd.services.cloudflared-tunnel-hermes-telegram.serviceConfig = {
    MemoryMax = "512M";
    TasksMax = 128;
  };
}
