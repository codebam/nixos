{ config, lib, ... }:
let
  # Top-level keys of the encrypted secrets file. sops encrypts the values but
  # leaves the structure in the clear, so this is enough to know whether a key
  # has been added yet without decrypting anything. Mirrors the pattern in
  # server/configuration/sops.nix.
  sopsKeyNames = map builtins.head (
    builtins.filter builtins.isList (
      builtins.split "\n([A-Za-z0-9_.-]+):" (builtins.readFile ../../secrets/secrets.yaml)
    )
  );
in
{
  sops = {
    defaultSopsFile = ../../secrets/secrets.yaml;
    defaultSopsFormat = "yaml";

    age = {
      sshKeyPaths = [ ];
      keyFile = "/persistent/var/lib/sops-nix/key.txt";
      generateKey = false;
    };
    secrets = {
      navidrome-lastfm = {
        owner = "navidrome";
        group = "navidrome";
      };
      hf-token = {
        owner = "llama-cpp";
        group = "llama-cpp";
        mode = "0400";
      };
      # Bearer key enforced by llama-swap (apiKeys) and each upstream engine
      # (Strata API_KEY_FILE / llama-server --api-key-file) so exposing
      # 127.0.0.1:8080 through cloudflared requires auth; mounted separately
      # for llama-cpp and codebam so both stay 0400 without group sharing.
      llama-cpp-api-key = {
        key = "llama-api-key";
        owner = "llama-cpp";
        group = "llama-cpp";
        mode = "0400";
      };
      llama-api-key = {
        owner = "codebam";
        mode = "0400";
      };
      # One sops key per credential, each mounted as its own file. The agent
      # wrappers (home/agents.nix) read these directly; nothing else
      # reassembles them into a shared environment file.
      openrouter-api-key = {
        owner = "codebam";
        mode = "0400";
      };
      context7-api-key = {
        owner = "codebam";
        mode = "0400";
      };
      cloudflare-api-key = {
        owner = "codebam";
        mode = "0400";
      };
      cloudflare-account-id = {
        owner = "codebam";
        mode = "0400";
      };
      # Hetzner Cloud API token, read by the `hcloud` wrapper in
      # desktop/home.nix (persistent nixos-server management).
      hcloud-token = {
        owner = "codebam";
        mode = "0400";
      };
      # Vultr API key, read by `vultr-cli` and `tailscale-prune-nixos-server`
      # in desktop/home.nix for on-demand ephemeral Vultr provisioning via
      # nixos-anywhere (docs/vultr-ephemeral-server.md).
      vultr-api-key = {
        owner = "codebam";
        mode = "0400";
      };
      qwen-api-key = {
        owner = "codebam";
        mode = "0400";
      };
      # Direct DeepSeek API key for Hermes' `deepseek` provider
      # (DEEPSEEK_API_KEY). The VoxType cleanup dropped this wiring even
      # though Hermes still routes through the provider; without the live env
      # var the direct-DeepSeek fallback 401s and the fallback picker filters
      # the built-in `deepseek` row out (explicit_only).
      deepseek-api-key = {
        owner = "codebam";
        mode = "0400";
      };
      # Gemini Platform (formerly Vertex AI) API key, used instead of ADC.
      # home/agents.nix's secretVars exports it under both names the harnesses
      # resolve: GOOGLE_CLOUD_API_KEY for pi-ai (dsh, pi) and
      # GOOGLE_VERTEX_API_KEY for opencode.
      gemini-platform-api-key = {
        owner = "codebam";
        mode = "0400";
      };
      # The Gemini Platform project the key belongs to. The key's express
      # endpoint resolves to its own region (us-central1 here), which does not
      # serve the Gemini 4 models, so both harnesses address the
      # project-scoped global endpoint instead. Read at runtime: opencode's
      # loader exports it as GOOGLE_VERTEX_PROJECT, and the dsh settings merge
      # builds the route's baseURL from it -- keeping it out of the store.
      gemini-platform-project = {
        owner = "codebam";
        mode = "0400";
      };
      # Google AI Studio (the Gemini API at generativelanguage.googleapis.com)
      # API key. It is a separate credential from the Gemini Platform key
      # above: AI Studio keys do not authenticate against aiplatform, and
      # Platform keys do not authenticate against generativelanguage.
      # home/agents.nix exports it as GEMINI_API_KEY (pi-ai's `google`
      # provider) and GOOGLE_GENERATIVE_AI_API_KEY (the AI SDK name opencode's
      # `google` provider also resolves).
      google-aistudio-api-key = {
        owner = "codebam";
        mode = "0400";
      };
      # The Google Cloud project the AI Studio key is billed to. Neither
      # harness sends it -- the Gemini API endpoint is not project-scoped --
      # but it is mounted alongside the key so the pair stays together.
      google-aistudio-project = {
        owner = "codebam";
        mode = "0400";
      };
      # OpenCode Go subscription key, exported as OPENCODE_API_KEY by the
      # wrapper in home/agents.nix. Kept as its own secret: it is a personal
      # subscription key, not part of the shared agent environment.
      opencode-go-api-key = {
        owner = "codebam";
        mode = "0400";
      };
      # Second OpenCode Go subscription. The dsh launchers export it as
      # OPENCODE_API_KEY_2 (loadDshKey in home/agents.nix), so both
      # subscriptions resolve inside dsh and `dsh-subscription` flips which
      # one OPENCODE_API_KEY names; no other agent picks it up.
      opencode-go-api-key-2 = {
        owner = "codebam";
        mode = "0400";
      };
      # NanoGPT API key for the `nano-gpt` provider in opencode (as
      # NANO_GPT_API_KEY, the name models.dev lists for it) and in pi and dsh
      # (as NANOGPT_API_KEY, the name NanoGPT's own docs use); home/agents.nix
      # exports both names from the wrappers.
      nanogpt-api-key = {
        owner = "codebam";
        mode = "0400";
      };
      # Appservice tokens for the local Matrix webhook bridge. hs_token is
      # presented by the homeserver when pushing transactions; as_token would
      # let the bridge act as its namespace user if needed.
      matrix-bridge-hs-token = {
        sopsFile = ../../secrets/matrix-bridge-hs-token.yaml;
        owner = "codebam";
        mode = "0400";
      };
      matrix-bridge-as-token = {
        sopsFile = ../../secrets/matrix-bridge-as-token.yaml;
        owner = "codebam";
        mode = "0400";
      };
      # Access token for @dshbot:codebam.ca, now used by the appservice webhook
      # bridge to post replies back into Matrix rooms. Kept in its own
      # encrypted file so the token can be rotated without touching the
      # shared secrets.yaml.
      dsh-im-matrix-token = {
        sopsFile = ../../secrets/dsh-im-matrix.yaml;
        owner = "codebam";
        mode = "0400";
      };
      # Telegram bot token for dsh-im on the desktop. Deliberately not in
      # home/agents.nix's shared secretVars so interactive wrappers stay
      # isolated from the bot token.
      qwen-bot-telegram-key = {
        owner = "codebam";
        mode = "0400";
      };
      # Tavily API key backing Hermes' web.extract_backend (home/hermes.nix).
      tavily-api-key = {
        owner = "codebam";
        mode = "0400";
      };
      # cloudflared credentials for the desktop tunnel (llm.codebam.ca;
      # desktop/configuration/cloudflared.nix), loaded by the tunnel unit as
      # a runtime credential -- systemd reads it as root, so root ownership is
      # fine.
      cloudflared-tunnel-credentials = { };
      # Bearer for the agentic-inbox email MCP bridge (home/email-mcp.nix):
      # the bridge launcher exports it as MCP_AUTH_TOKEN so the stdio bridge
      # authenticates to the deployed Worker without depending on the
      # interactive `wrangler login` state. It is a Settings-minted `ain1_`
      # scoped access token for the codebam@codebam.ca mailbox; /mcp verifies
      # it like the scoped surface (agentic-inbox d7e44ef) and binds the
      # session to that mailbox and its read/draft/send scopes.
      email-api-key = {
        owner = "codebam";
        mode = "0400";
      };
      # Desktop-app OAuth client JSON for the Google Calendar MCP server
      # (home/google-calendar-mcp.nix). The launcher exports it as
      # GOOGLE_OAUTH_CREDENTIALS. Google treats installed-app client secrets
      # as non-confidential, but it stays out of the store with the rest.
      google-calendar-oauth = {
        owner = "codebam";
        mode = "0400";
      };
      # Bearer token for quflip.codebam.ca (IBM Quantum randomness pool). The
      # `usplit` wrapper in home/home.nix reads this file at runtime and exports
      # it as QUFLIP_API_KEY.
      quflip-api-key = {
        owner = "codebam";
        mode = "0400";
      };
      # Root and codebam password hashes live here so they are not
      # committed as plaintext. Same hashes as before (no rotation, per
      # owner request); wired via hashedPasswordFile in users.nix below.
      # The secrets themselves are verifier hashes, but keeping them in
      # SOPS avoids leaving them in git history for current generations.
      #
      # neededForUsers is mandatory: userborn reads hashedPasswordFile
      # while it builds /etc/shadow, and that happens before the regular
      # sops-install-secrets.service (which is ordered After=userborn).
      # Without this flag the file does not exist yet, userborn logs
      # "Failed to read hashedPasswordFile" and leaves the account locked.
      # neededForUsers installs these into /run/secrets-for-users from
      # sops-install-secrets-for-users.service, ordered before user
      # creation; its path is still config.sops.secrets.<name>.path.
      # They must stay root-owned, which is why no owner/group is set.
      root-hashed-password = {
        neededForUsers = true;
        mode = "0400";
      };
      codebam-hashed-password = {
        neededForUsers = true;
        mode = "0400";
      };
      searx-secret = { };
      # Lives in passwords.enc.yaml (the sops-backed `pass` store) so the
      # operator can retrieve it with `pass show hermes.codebam.ca`; the
      # cookie-signing secret below stays in secrets.yaml.
      hermes-webapp-password = {
        sopsFile = ../../secrets/passwords.enc.yaml;
        key = "hermes.codebam.ca";
      };
      hermes-webapp-secret = { };
      # Bearer key for the Hermes API server on this host, consumed by the
      # hermes-env template below as API_SERVER_KEY. Declared so sops-nix
      # exposes its placeholder; the Hermes Browser Extension pairs with the
      # default profile's listener (127.0.0.1:8642) using this key.
      api-server-key = {
        owner = "codebam";
        mode = "0400";
      };
      github-token = { };
      kimi-api-key = { };
      # SubQ Savant subscription key for the `custom:subq` provider in
      # home/hermes.nix; exported as SUBQ_API_KEY by the hermes-env templates.
      subq-api-key = {
        owner = "codebam";
        mode = "0400";
      };
    }
    # Tailscale OAuth client, mounted on the desktop (the provisioning host)
    # so tailscale-prune-nixos-server (desktop/home.nix) can mint a
    # client_credentials token and delete the stale ephemeral
    # `nixos-server-ephemeral` device before a replacement Vultr instance is
    # provisioned with nixos-anywhere (docs/vultr-ephemeral-server.md) --
    # otherwise the fresh join collides with the leftover device and comes
    # up as `nixos-server-ephemeral-1`. The
    # server mounts the same keys for its own first-boot join. Declared only
    # once each key exists in secrets/secrets.yaml, for the same build-time
    # validation reason as on the server: zero exposure change if the client
    # is ever removed, and the desktop's age identity already decrypts the
    # whole fleet file.
    // lib.mergeAttrsList (
      map
        (
          name:
          lib.optionalAttrs (builtins.elem name sopsKeyNames) {
            ${name} = {
              owner = "codebam";
              mode = "0400";
            };
          }
        )
        [
          "tailscale-oauth-client-id"
          "tailscale-oauth-client-secret"
        ]
    );

    # Assembled .env for Hermes CLI on the desktop (home/hermes.nix).
    # Desktop is role=messaging for the durable merge/cron scheduling fleet
    # only (telegramGateway=false): the Telegram webhook gateway lives on
    # persistent nixos-server. The ephemeral nixos-server mounts no bot token
    # and runs no cloudflared tunnel, so it can never steal delivery or
    # launch rival crons mid-batch.
    # Only the first OpenCode Go subscription is exported: Hermes would seed
    # OPENCODE_GO_API_KEY_2 as a second pool credential, and that subscription
    # has ended. The secret stays mounted for dsh's explicit selection.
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
          ${lib.optionalString config.services.hermes.telegramGateway "TELEGRAM_BOT_TOKEN=${config.sops.placeholder.qwen-bot-telegram-key}\n"}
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

      # Scoped per-profile .env templates for the declarative specialist profiles
      # in home/hermes.nix (`services.hermes.profiles.<name>`). Symlinked at
      # ~/.hermes/profiles/<name>/.env and loaded via systemd EnvironmentFile so
      # secrets never enter /nix/store. Optional profile-specific keys are
      # documented as comments until added to secrets/secrets.yaml so activation
      # succeeds immediately with the existing opencode-go / tavily keys.
      "nix-access-tokens.conf" = {
        content = "access-tokens = github.com=${config.sops.placeholder.github-token}";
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

      # Fix cards run with edit rights in their own worktree; they need the
      # same provider credentials as every other specialist and nothing
      # else. Separate file so rotating this profile cannot disturb steward's.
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

  nix.extraOptions = "!include ${config.sops.templates."nix-access-tokens.conf".path}";
}
