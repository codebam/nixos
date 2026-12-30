{ config, lib, ... }:
let
  agentSecret = {
    owner = "codebam";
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
  # Mount the coding-agent and MCP secrets from secrets/secrets.yaml. The age
  # identity lives in /var/lib/sops-nix (never in the store or the image), and
  # on this ephemeral host sops-nix creates it itself on first boot.
  sops = {
    defaultSopsFile = ../../secrets/secrets.yaml;
    defaultSopsFormat = "yaml";

    age = {
      sshKeyPaths = [ ];
      keyFile = "/var/lib/sops-nix/key.txt";
      # Each ephemeral Vultr instance receives the pre-enrolled age identity
      # via nixos-anywhere --extra-files at /var/lib/sops-nix/key.txt
      # (docs/vultr-ephemeral-server.md). Keeping generateKey = true lets a
      # bare bootstrap without --extra-files still boot cleanly without
      # clobbering a pre-seeded key file.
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
      # Bearer for the desktop's llama-server router — the same sops key the
      # desktop mounts as llama-cpp-api-key for its service. home/agents.nix's
      # secretVars exports it as LLAMA_API_KEY, which the llama-cpp provider
      # sends to the desktop over the tailnet.
      llama-api-key = agentSecret;
      email-api-key = agentSecret;
      google-calendar-oauth = agentSecret;
      quflip-api-key = agentSecret;
      # Telegram is deliberately NOT mounted here. The ephemeral host must
      # never take Telegram delivery or run the desktop-owned cron fleet
      # (fix-balancer, nightly-cycle, nightly-merge-watch, autonomy-watch):
      # it is short-lived compute, and from a fresh checkout its local wt/
      # queue looks empty, so those crons would launch rival analysis rounds
      # on shared API quota and bump the flake pin mid-batch. The Telegram
      # webhook gateway lives on persistent nixos-server only (telegramGateway
      # = true); this host mounts no bot token and runs no cloudflared
      # tunnel at all. A batch
      # host cannot receive chat messages; it is steered by card comments only.
      tavily-api-key = agentSecret;
      # Bearer key for the Hermes API server (RoomLink member endpoint);
      # same sops key the desktop/persistent server export.
      api-server-key = agentSecret;
      # Mounted from secrets/secrets.yaml (not passwords.enc.yaml, which
      # excludes ephemeral hosts) so the tailnet Webapp listener
      # (https://nixos-server.tail7d7a2.ts.net/hermes) satisfies Hermes's auth
      # gate without widening the operator's `pass` store.
      hermes-webapp-password = agentSecret;
      hermes-webapp-secret = agentSecret;

      # Ephemeral provisioning (server/configuration/tailscale.nix and
      # docs/vultr-ephemeral-server.md):
      #   tailscale-oauth-client-id     OAuth client (auth_keys scope, tag:server
      #   tailscale-oauth-client-secret   selected) used to mint single-use keys
      #   tailscale-authkey             fallback: one hand-minted auth key
      #
      # sops-install-secrets validates the manifest at build time, so declare
      # each one only once its key exists in secrets/secrets.yaml.

      # The only GitHub credential this host is given: an SSH deploy key that
      # GitHub scopes to codebam/viewport (write) and refuses for every other
      # repository, so a worker here can fetch and push that project without
      # holding an account-wide operator key. It lives in its own sops file
      # because that file is encrypted to the server identities alone
      # (.sops.yaml) -- declaring it in the fleet file would hand a compute
      # host's push credential to every device. server/home.nix pins it as
      # github.com's only identity; rotation is in
      # docs/vultr-ephemeral-server.md.
      viewport-deploy-key = agentSecret // {
        sopsFile = ../../secrets/viewport-deploy-key.yaml;
      };
      artery-deploy-key = agentSecret // {
        sopsFile = ../../secrets/artery-deploy-key.yaml;
      };
      vein-deploy-key = agentSecret // {
        sopsFile = ../../secrets/vein-deploy-key.yaml;
      };
    }
    // lib.mergeAttrsList (
      map (name: lib.optionalAttrs (builtins.elem name sopsKeyNames) { ${name} = agentSecret; }) [
        "tailscale-oauth-client-id"
        "tailscale-oauth-client-secret"
        "tailscale-authkey"
      ]
    );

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
          KIMI_API_KEY=${config.sops.placeholder.kimi-api-key}
          SUBQ_API_KEY=${config.sops.placeholder.subq-api-key}
          LLAMA_API_KEY=${config.sops.placeholder.llama-api-key}
          GOOGLE_CLOUD_API_KEY=${config.sops.placeholder.gemini-platform-api-key}
          GEMINI_API_KEY=${config.sops.placeholder.google-aistudio-api-key}
          TAVILY_API_KEY=${config.sops.placeholder.tavily-api-key}
          API_SERVER_ENABLED=true
          API_SERVER_KEY=${config.sops.placeholder.api-server-key}
          # No TELEGRAM_BOT_TOKEN here by design (see secrets above):
          # the Telegram webhook gateway lives on persistent nixos-server, so
          # this ephemeral gateway can never take delivery.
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
          # Optional read-only GitHub PAT for private repo/PR triage (no write/deploy scopes):
          # GH_TOKEN=<placeholder:hermes-scout-gh-token>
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
          # Optional scoped alerting / monitoring credentials:
          # STEWARD_ALERT_WEBHOOK=<placeholder:hermes-steward-alert-webhook>
        '';
        owner = "codebam";
        group = "users";
        mode = "0400";
      };

      # Same provider credentials as every specialist; the compute host
      # runs fix cards from this profile, so it needs its own file rather than
      # borrowing steward's read-only watcher env.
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
