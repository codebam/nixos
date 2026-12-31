{
  config,
  lib,
  ...
}:
let
  agentSecret = {
    owner = "codebam";
    mode = "0400";
  };
  rootSecret = {
    mode = "0400";
  };

  # Top-level keys of the encrypted secrets file. sops encrypts the values but
  # leaves the structure in the clear, so this is enough to know whether a key
  # has been added yet without decrypting anything.
  sopsKeyNames = map builtins.head (
    builtins.filter builtins.isList (
      builtins.split "\n([A-Za-z0-9_.-]+):" (builtins.readFile ../../secrets/secrets.yaml)
    )
  );
in
{
  # Persistent Hetzner cx53 server secrets. Same sops-nix conventions as
  # nixos-server-ephemeral (server/configuration/sops.nix), with its own
  # stable age identity enrolled in .sops.yaml (docs/nixos-server-persistent.md)
  # and injected at /var/lib/sops-nix/key.txt by nixos-anywhere --extra-files.
  # Public :22 is closed; access is over Tailscale.
  sops = {
    defaultSopsFile = ../../secrets/secrets.yaml;
    defaultSopsFormat = "yaml";

    age = {
      sshKeyPaths = [ ];
      keyFile = "/var/lib/sops-nix/key.txt";
      generateKey = true;
    };

    secrets = {
      # Declarative user password verifiers (installed before user creation).
      root-hashed-password = {
        neededForUsers = true;
        mode = "0400";
      };
      codebam-hashed-password = {
        neededForUsers = true;
        mode = "0400";
      };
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
      kimi-api-key = agentSecret;
      # SubQ Savant subscription key (custom:subq in home/hermes.nix).
      subq-api-key = agentSecret;
      llama-api-key = agentSecret;
      email-api-key = agentSecret;
      google-calendar-oauth = agentSecret;
      quflip-api-key = agentSecret;
      tavily-api-key = agentSecret;

      # Hetzner Cloud API token: shared with the desktop hcloud wrapper for
      # Hetzner server management. Codebam-owned so server-side tooling can
      # read /run/secrets/hcloud-token directly.
      hcloud-token = agentSecret;
      hermes-webapp-password = agentSecret;
      hermes-webapp-secret = agentSecret;

      # Own CouchDB + Self-hosted LiveSync (modules/services/obsidian-livesync.nix).
      # Root-owned: the service renders them into root-only and couchdb-owned
      # template files; no interactive user needs to read the raw sops mounts.
      couchdb-admin-password = rootSecret;
      livesync-password = rootSecret;

      # Headless LiveSync mirror on the persistent host (obsidian-vault-sync.nix).
      # The E2EE passphrase is the vault's existing plugin passphrase; the
      # encrypted ID derivation key is the plugin's fixed-key ciphertext that
      # the LiveSync CLI requires to validate version 1 ID configuration.
      obsidian-livesync-e2ee-passphrase = rootSecret;
      obsidian-livesync-id-derivation-key-encrypted = rootSecret;

      # Telegram bot token for the Hermes gateway moved to this host
      # (services.hermes.telegramGateway = true).
      qwen-bot-telegram-key = agentSecret;

      # Shared secret Telegram echoes on every webhook request
      # (X-Telegram-Bot-Api-Secret-Token); the gateway refuses to start
      # in webhook mode without it. Rendered into hermes-env below.
      telegram-webhook-secret = agentSecret;

      # Bearer key for the Hermes API server on this host (RoomLink member
      # endpoint for cross-machine group chats). Same sops key the desktop
      # exports; declared so hermes-env below can reference its placeholder.
      api-server-key = agentSecret;

      # Repo-scoped GitHub deploy keys reused across compute hosts
      # (nixos-server-persistent-pq is enrolled in .sops.yaml).
      viewport-deploy-key = agentSecret // {
        sopsFile = ../../secrets/viewport-deploy-key.yaml;
      };
      artery-deploy-key = agentSecret // {
        sopsFile = ../../secrets/artery-deploy-key.yaml;
      };
      vein-deploy-key = agentSecret // {
        sopsFile = ../../secrets/vein-deploy-key.yaml;
      };

      # Cloudflare tunnel credentials for the persistent server's outbound
      # connector (obsidian.codebam.ca -> loopback nginx -> CouchDB). Root-only:
      # cloudflared runs as the root system service.
      cloudflared-tunnel-credentials-server = rootSecret;

      # nixbot GitHub App (persistent-server/configuration/nixbot.nix).
      # Root-only: nixbot reads them via LoadCredential. OAuth login wired
      # 2026-12-21 (nixbot.nix uses literal oauthId + nixbot-oauth-secret).
      nixbot-github-app-key = rootSecret;
      nixbot-github-webhook-secret = rootSecret;
      nixbot-oauth-client-id = rootSecret;
      nixbot-oauth-secret = rootSecret;
    }
    // lib.mergeAttrsList (
      map
        (
          name:
          lib.optionalAttrs (builtins.elem name sopsKeyNames) {
            ${name} = rootSecret;
          }
        )
        [
          "tailscale-oauth-client-id"
          "tailscale-oauth-client-secret"
          "tailscale-authkey"
          "r2-obsidian-backups-access-key-id"
          "r2-obsidian-backups-secret-access-key"
        ]
    );

    # Assembled .env for Hermes (home/hermes.nix's environmentFiles). Desktop
    # cron credentials stay absent (role=compute), but this host now owns the
    # Telegram gateway via services.hermes.telegramGateway = true.
    templates = {
      "hermes-env" = {
        content = ''
          OPENROUTER_API_KEY=${config.sops.placeholder.openrouter-api-key}
          DEEPSEEK_API_KEY=${config.sops.placeholder.deepseek-api-key}
          QWEN_TOKEN_PLAN_API_KEY=${config.sops.placeholder.qwen-api-key}
          OPENCODE_GO_API_KEY=${config.sops.placeholder.opencode-go-api-key}
          NANOGPT_API_KEY=${config.sops.placeholder.nanogpt-api-key}
          KIMI_API_KEY=${config.sops.placeholder.kimi-api-key}
          SUBQ_API_KEY=${config.sops.placeholder.subq-api-key}
          LLAMA_API_KEY=${config.sops.placeholder.llama-api-key}
          GOOGLE_CLOUD_API_KEY=${config.sops.placeholder.gemini-platform-api-key}
          GEMINI_API_KEY=${config.sops.placeholder.google-aistudio-api-key}
          TAVILY_API_KEY=${config.sops.placeholder.tavily-api-key}
          API_SERVER_ENABLED=true
          API_SERVER_KEY=${config.sops.placeholder.api-server-key}
          ${lib.optionalString config.services.hermes.telegramGateway "TELEGRAM_BOT_TOKEN=${config.sops.placeholder.qwen-bot-telegram-key}\nTELEGRAM_WEBHOOK_SECRET=${config.sops.placeholder.telegram-webhook-secret}\n"}HERMES_DASHBOARD_BASIC_AUTH_USERNAME=codebam
          HERMES_DASHBOARD_BASIC_AUTH_PASSWORD=${config.sops.placeholder.hermes-webapp-password}
          HERMES_DASHBOARD_BASIC_AUTH_SECRET=${config.sops.placeholder.hermes-webapp-secret}
        '';
        owner = "codebam";
        group = "users";
        mode = "0400";
        restartUnits = [ "home-manager-codebam.service" ];
      };

      # Model API keys for the DeepSeek Harness web UI (home/dsh.nix). Narrower
      # than hermes-env so unrelated fleet tokens never reach the dsh process.
      "dsh-env" = {
        content = ''
          SUBQ_API_KEY=${config.sops.placeholder.subq-api-key}
          KIMI_API_KEY=${config.sops.placeholder.kimi-api-key}
          QWEN_TOKEN_PLAN_API_KEY=${config.sops.placeholder.qwen-api-key}
          DEEPSEEK_API_KEY=${config.sops.placeholder.deepseek-api-key}
          OPENROUTER_API_KEY=${config.sops.placeholder.openrouter-api-key}
          NANOGPT_API_KEY=${config.sops.placeholder.nanogpt-api-key}
          LLAMA_API_KEY=${config.sops.placeholder.llama-api-key}
          GEMINI_API_KEY=${config.sops.placeholder.google-aistudio-api-key}
          GOOGLE_CLOUD_API_KEY=${config.sops.placeholder.gemini-platform-api-key}
        '';
        owner = "codebam";
        group = "users";
        mode = "0400";
      };

      "hermes-profile-assistant-env" = {
        content = ''
          DEEPSEEK_API_KEY=${config.sops.placeholder.deepseek-api-key}
          OPENCODE_GO_API_KEY=${config.sops.placeholder.opencode-go-api-key}
          NANOGPT_API_KEY=${config.sops.placeholder.nanogpt-api-key}
          OPENROUTER_API_KEY=${config.sops.placeholder.openrouter-api-key}
          QWEN_TOKEN_PLAN_API_KEY=${config.sops.placeholder.qwen-api-key}
          KIMI_API_KEY=${config.sops.placeholder.kimi-api-key}
          SUBQ_API_KEY=${config.sops.placeholder.subq-api-key}
          LLAMA_API_KEY=${config.sops.placeholder.llama-api-key}
          GOOGLE_CLOUD_API_KEY=${config.sops.placeholder.gemini-platform-api-key}
          GEMINI_API_KEY=${config.sops.placeholder.google-aistudio-api-key}
        '';
        owner = "codebam";
        group = "users";
        mode = "0400";
      };

      "hermes-profile-archiver-env" = {
        content = ''
          DEEPSEEK_API_KEY=${config.sops.placeholder.deepseek-api-key}
          OPENCODE_GO_API_KEY=${config.sops.placeholder.opencode-go-api-key}
          NANOGPT_API_KEY=${config.sops.placeholder.nanogpt-api-key}
          OPENROUTER_API_KEY=${config.sops.placeholder.openrouter-api-key}
          QWEN_TOKEN_PLAN_API_KEY=${config.sops.placeholder.qwen-api-key}
          KIMI_API_KEY=${config.sops.placeholder.kimi-api-key}
          SUBQ_API_KEY=${config.sops.placeholder.subq-api-key}
          TAVILY_API_KEY=${config.sops.placeholder.tavily-api-key}
        '';
        owner = "codebam";
        group = "users";
        mode = "0400";
      };

      "hermes-profile-scout-env" = {
        content = ''
          DEEPSEEK_API_KEY=${config.sops.placeholder.deepseek-api-key}
          OPENCODE_GO_API_KEY=${config.sops.placeholder.opencode-go-api-key}
          NANOGPT_API_KEY=${config.sops.placeholder.nanogpt-api-key}
          OPENROUTER_API_KEY=${config.sops.placeholder.openrouter-api-key}
          QWEN_TOKEN_PLAN_API_KEY=${config.sops.placeholder.qwen-api-key}
          KIMI_API_KEY=${config.sops.placeholder.kimi-api-key}
          SUBQ_API_KEY=${config.sops.placeholder.subq-api-key}
          TAVILY_API_KEY=${config.sops.placeholder.tavily-api-key}
        '';
        owner = "codebam";
        group = "users";
        mode = "0400";
      };

      "hermes-profile-steward-env" = {
        content = ''
          DEEPSEEK_API_KEY=${config.sops.placeholder.deepseek-api-key}
          OPENCODE_GO_API_KEY=${config.sops.placeholder.opencode-go-api-key}
          NANOGPT_API_KEY=${config.sops.placeholder.nanogpt-api-key}
          OPENROUTER_API_KEY=${config.sops.placeholder.openrouter-api-key}
          QWEN_TOKEN_PLAN_API_KEY=${config.sops.placeholder.qwen-api-key}
          KIMI_API_KEY=${config.sops.placeholder.kimi-api-key}
          SUBQ_API_KEY=${config.sops.placeholder.subq-api-key}
        '';
        owner = "codebam";
        group = "users";
        mode = "0400";
      };

      "hermes-profile-fixer-env" = {
        content = ''
          DEEPSEEK_API_KEY=${config.sops.placeholder.deepseek-api-key}
          OPENCODE_GO_API_KEY=${config.sops.placeholder.opencode-go-api-key}
          NANOGPT_API_KEY=${config.sops.placeholder.nanogpt-api-key}
          OPENROUTER_API_KEY=${config.sops.placeholder.openrouter-api-key}
          QWEN_TOKEN_PLAN_API_KEY=${config.sops.placeholder.qwen-api-key}
          KIMI_API_KEY=${config.sops.placeholder.kimi-api-key}
          SUBQ_API_KEY=${config.sops.placeholder.subq-api-key}
        '';
        owner = "codebam";
        group = "users";
        mode = "0400";
      };

      "hermes-profile-security-env" = {
        content = ''
          KIMI_API_KEY=${config.sops.placeholder.kimi-api-key}
          SUBQ_API_KEY=${config.sops.placeholder.subq-api-key}
          QWEN_TOKEN_PLAN_API_KEY=${config.sops.placeholder.qwen-api-key}
          DEEPSEEK_API_KEY=${config.sops.placeholder.deepseek-api-key}
          NANOGPT_API_KEY=${config.sops.placeholder.nanogpt-api-key}
          OPENROUTER_API_KEY=${config.sops.placeholder.openrouter-api-key}
        '';
        owner = "codebam";
        group = "users";
        mode = "0400";
      };

      "hermes-profile-watcher-env" = {
        content = ''
          DEEPSEEK_API_KEY=${config.sops.placeholder.deepseek-api-key}
          OPENCODE_GO_API_KEY=${config.sops.placeholder.opencode-go-api-key}
          NANOGPT_API_KEY=${config.sops.placeholder.nanogpt-api-key}
          OPENROUTER_API_KEY=${config.sops.placeholder.openrouter-api-key}
          QWEN_TOKEN_PLAN_API_KEY=${config.sops.placeholder.qwen-api-key}
          KIMI_API_KEY=${config.sops.placeholder.kimi-api-key}
          SUBQ_API_KEY=${config.sops.placeholder.subq-api-key}
          TAVILY_API_KEY=${config.sops.placeholder.tavily-api-key}
        '';
        owner = "codebam";
        group = "users";
        mode = "0400";
      };
    };
  };
}
