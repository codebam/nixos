{
  config,
  ...
}:
{
  # Outbound-only Cloudflare tunnel so nothing listens on the WAN.
  # tg.codebam.ca serves both the Hermes Telegram webhook (/telegram -> :8443)
  # and the Matrix appservice webhook bridge (/_matrix/, /healthz -> :3081)
  # through a loopback-only nginx vhost below, because cloudflared's NixOS
  # ingress map keys by hostname (one service per hostname).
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

  services.nginx.virtualHosts."tg.codebam.ca" = {
    extraConfig = ''
      allow 127.0.0.1;
      allow ::1;
      deny all;
    '';
    locations = {
      "= /telegram".proxyPass = "http://127.0.0.1:8443";
      "/telegram/".proxyPass = "http://127.0.0.1:8443";
      "/_matrix/".proxyPass = "http://127.0.0.1:3081";
      "= /healthz".proxyPass = "http://127.0.0.1:3081";
      "/".return = "404";
    };
  };
}
