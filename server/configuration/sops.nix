{ config, ... }:
let
  agentSecret = {
    owner = "codebam";
    mode = "0400";
  };
in
{
  # Mount the coding-agent and MCP secrets from secrets/secrets.yaml.
  # Derive directly from /etc/ssh/ssh_host_ed25519_key (generated on first boot
  # by sshd-keygen, never baked into the store image) without setting keyFile,
  # which sops-install-secrets requires to exist when generateKey is false.
  sops = {
    defaultSopsFile = ../../secrets/secrets.yaml;
    defaultSopsFormat = "yaml";

    age = {
      sshKeyPaths = [ ];
      keyFile = "/var/lib/sops-nix/key.txt";
      generateKey = false;
    };

    secrets = {
      openrouter-api-key = agentSecret;
      context7-api-key = agentSecret;
      cloudflare-api-key = agentSecret;
      cloudflare-account-id = agentSecret;
      qwen-api-key = agentSecret;
      deepseek-api-key = agentSecret;
      gemini-platform-api-key = agentSecret;
      gemini-platform-project = agentSecret;
      google-aistudio-api-key = agentSecret;
      google-aistudio-project = agentSecret;
      opencode-go-api-key = agentSecret;
      opencode-go-api-key-2 = agentSecret;
      nanogpt-api-key = agentSecret;
      # Bearer for the desktop's llama-server router — the same sops key the
      # desktop mounts as llama-cpp-api-key for its service. home/agents.nix's
      # secretVars exports it as LLAMA_API_KEY, which the llama-cpp provider
      # sends to the desktop over the tailnet.
      llama-api-key = agentSecret;
      email-api-key = agentSecret;
      google-calendar-oauth = agentSecret;
      quflip-api-key = agentSecret;
      qwen-bot-telegram-key = agentSecret;
      tavily-api-key = agentSecret;
      hermes-webapp-password = agentSecret;
      hermes-webapp-secret = agentSecret;
      telegram-webhook-secret = agentSecret;
      # Server cloudflared tunnel credentials (server/configuration/cloudflared.nix),
      # a separate locally-managed tunnel from the desktop hermes-telegram tunnel.
      cloudflared-tunnel-credentials-server = { };
    };

    # Assembled .env for Hermes (home/hermes.nix's environmentFiles): pulls
    # from the individual sops keys above so no separate blob needs to be
    # maintained in secrets.yaml. Only the first OpenCode Go subscription is
    # exported: Hermes seeds OPENCODE_GO_API_KEY_2 as a second pool credential,
    # and that subscription has ended. The secret stays mounted for dsh, which
    # selects it explicitly.
    templates = {
      "hermes-env" = {
        content = ''
          OPENROUTER_API_KEY=${config.sops.placeholder.openrouter-api-key}
          DEEPSEEK_API_KEY=${config.sops.placeholder.deepseek-api-key}
          QWEN_TOKEN_PLAN_API_KEY=${config.sops.placeholder.qwen-api-key}
          OPENCODE_GO_API_KEY=${config.sops.placeholder.opencode-go-api-key}
          NANOGPT_API_KEY=${config.sops.placeholder.nanogpt-api-key}
          LLAMA_API_KEY=${config.sops.placeholder.llama-api-key}
          GOOGLE_CLOUD_API_KEY=${config.sops.placeholder.gemini-platform-api-key}
          GEMINI_API_KEY=${config.sops.placeholder.google-aistudio-api-key}
          TAVILY_API_KEY=${config.sops.placeholder.tavily-api-key}
          TELEGRAM_BOT_TOKEN=${config.sops.placeholder.qwen-bot-telegram-key}
          TELEGRAM_WEBHOOK_SECRET=${config.sops.placeholder.telegram-webhook-secret}
          HERMES_DASHBOARD_BASIC_AUTH_USERNAME=codebam
          HERMES_DASHBOARD_BASIC_AUTH_PASSWORD=${config.sops.placeholder.hermes-webapp-password}
          HERMES_DASHBOARD_BASIC_AUTH_SECRET=${config.sops.placeholder.hermes-webapp-secret}
        '';
        owner = "codebam";
        group = "users";
        mode = "0400";
        # Re-run Home Manager activation whenever hermes-env changes so
        # hermesAgentSetup refreshes ~/.hermes/.env even when the HM
        # generation store path itself did not change.
        restartUnits = [ "home-manager-codebam.service" ];
      };

      # Scoped per-profile .env templates for the declarative specialist profiles
      # in home/hermes.nix (`services.hermes.profiles.<name>`). Symlinked at
      # ~/.hermes/profiles/<name>/.env and loaded via systemd EnvironmentFile so
      # secrets never enter /nix/store.
      "hermes-profile-archiver-env" = {
        content = ''
          OPENCODE_GO_API_KEY=${config.sops.placeholder.opencode-go-api-key}
          OPENROUTER_API_KEY=${config.sops.placeholder.openrouter-api-key}
          TAVILY_API_KEY=${config.sops.placeholder.tavily-api-key}
        '';
        owner = "codebam";
        group = "users";
        mode = "0400";
      };

      "hermes-profile-scout-env" = {
        content = ''
          OPENCODE_GO_API_KEY=${config.sops.placeholder.opencode-go-api-key}
          OPENROUTER_API_KEY=${config.sops.placeholder.openrouter-api-key}
          TAVILY_API_KEY=${config.sops.placeholder.tavily-api-key}
          # Optional read-only GitHub PAT for private repo/PR triage (no write/deploy scopes):
          # GH_TOKEN=<placeholder:hermes-scout-gh-token>
        '';
        owner = "codebam";
        group = "users";
        mode = "0400";
      };

      "hermes-profile-steward-env" = {
        content = ''
          OPENCODE_GO_API_KEY=${config.sops.placeholder.opencode-go-api-key}
          OPENROUTER_API_KEY=${config.sops.placeholder.openrouter-api-key}
          # Optional scoped alerting / monitoring credentials:
          # STEWARD_ALERT_WEBHOOK=<placeholder:hermes-steward-alert-webhook>
        '';
        owner = "codebam";
        group = "users";
        mode = "0400";
      };

      "hermes-profile-watcher-env" = {
        content = ''
          OPENCODE_GO_API_KEY=${config.sops.placeholder.opencode-go-api-key}
          OPENROUTER_API_KEY=${config.sops.placeholder.openrouter-api-key}
          TAVILY_API_KEY=${config.sops.placeholder.tavily-api-key}
        '';
        owner = "codebam";
        group = "users";
        mode = "0400";
      };
    };
  };
}
