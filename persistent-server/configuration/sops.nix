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
  # Persistent Vultr server secrets. Same sops-nix conventions as the ephemeral
  # nixos-server (server/configuration/sops.nix), but this host is long-lived:
  # give it its own stable age identity, enrolled in .sops.yaml before first
  # boot (docs/nixos-server-persistent.md). The identity is injected at
  # /var/lib/sops-nix/key.txt by nixos-anywhere --extra-files. `generateKey`
  # is only the unenrolled-bootstrap safety net; until its printed public key
  # is enrolled and secrets re-wrapped, first boot cannot decrypt anything
  # (sshd on :22 remains reachable because this host opens public 22).
  sops = {
    defaultSopsFile = ../../secrets/secrets.yaml;
    defaultSopsFormat = "yaml";

    age = {
      sshKeyPaths = [ ];
      keyFile = "/var/lib/sops-nix/key.txt";
      generateKey = true;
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
      llama-api-key = agentSecret;
      email-api-key = agentSecret;
      google-calendar-oauth = agentSecret;
      quflip-api-key = agentSecret;
      tavily-api-key = agentSecret;

      # Hetzner Cloud API token: read by the cx43 restock cron script
      # (home/hermes-scripts/check-cx43.sh). Codebam-owned so the Hermes cron
      # can read /run/secrets/hcloud-token directly; same sops key the desktop
      # and ephemeral server mount (docs/hetzner-ephemeral-server.md).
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
      qwen-bot-telegram-key = rootSecret;

      # Repo-scoped GitHub deploy key reused from the ephemeral server's own
      # file. The manager must add the persistent host's age recipient to the
      # viewport-deploy-key rule and run `sops updatekeys` on that file too.
      viewport-deploy-key = agentSecret // {
        sopsFile = ../../secrets/viewport-deploy-key.yaml;
      };

      # Cloudflare tunnel credentials for the persistent server's outbound
      # connector (obsidian.codebam.ca -> loopback nginx -> CouchDB). Root-only:
      # cloudflared runs as the root system service.
      cloudflared-tunnel-credentials-server = rootSecret;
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
          LLAMA_API_KEY=${config.sops.placeholder.llama-api-key}
          GOOGLE_CLOUD_API_KEY=${config.sops.placeholder.gemini-platform-api-key}
          GEMINI_API_KEY=${config.sops.placeholder.google-aistudio-api-key}
          TAVILY_API_KEY=${config.sops.placeholder.tavily-api-key}
          ${lib.optionalString config.services.hermes.telegramGateway "TELEGRAM_BOT_TOKEN=${config.sops.placeholder.qwen-bot-telegram-key}\n"}HERMES_DASHBOARD_BASIC_AUTH_USERNAME=codebam
          HERMES_DASHBOARD_BASIC_AUTH_PASSWORD=${config.sops.placeholder.hermes-webapp-password}
          HERMES_DASHBOARD_BASIC_AUTH_SECRET=${config.sops.placeholder.hermes-webapp-secret}
        '';
        owner = "codebam";
        group = "users";
        mode = "0400";
        restartUnits = [ "home-manager-codebam.service" ];
      };

      "hermes-profile-archiver-env" = {
        content = ''
          DEEPSEEK_API_KEY=${config.sops.placeholder.deepseek-api-key}
          OPENCODE_GO_API_KEY=${config.sops.placeholder.opencode-go-api-key}
          NANOGPT_API_KEY=${config.sops.placeholder.nanogpt-api-key}
          OPENROUTER_API_KEY=${config.sops.placeholder.openrouter-api-key}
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
          TAVILY_API_KEY=${config.sops.placeholder.tavily-api-key}
        '';
        owner = "codebam";
        group = "users";
        mode = "0400";
      };
    };
  };
}
