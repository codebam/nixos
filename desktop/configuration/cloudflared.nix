{
  config,
  ...
}:
{
  # Outbound-only Cloudflare tunnel so nothing listens on the WAN.
  # Serves only the local llama-server router (llm.codebam.ca); hermes.codebam.ca
  # and obsidian.codebam.ca live on persistent nixos-server's tunnel, and the
  # retired matrix-bridge (tg.codebam.ca) was dropped with dsh.
  services.cloudflared = {
    enable = true;
    tunnels.hermes-telegram = {
      credentialsFile = config.sops.secrets.cloudflared-tunnel-credentials.path;
      ingress = {
        # Local llama-server router (Bearer auth via llama-cpp-api-key).
        "llm.codebam.ca" = "http://127.0.0.1:8080";
      };
      default = "http_status:404";
    };
  };

  systemd.services.cloudflared-tunnel-hermes-telegram.serviceConfig = {
    MemoryMax = "512M";
    TasksMax = 128;
  };
}
