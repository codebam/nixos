{
  config,
  inputs,
  osConfig,
  pkgs,
  lib,
  ...
}:

let
  isDesktop = osConfig.networking.hostName == "nixos-desktop";
  isServer = osConfig.networking.hostName == "nixos-server";
  hasHermes = isDesktop || isServer;
  # Official Google model-provider plugin (Google AI Ultra plan + Gemini API key).
  # Pinned to the catalog rev Hermes expects for 8c402791.
  hermesOfficialPlugins = pkgs.fetchFromGitHub {
    owner = "NousResearch";
    repo = "hermes-official-plugins";
    rev = "006253fa6fd766b05461b44b28aa613111be701b";
    hash = "sha256-8jSGkItTePx4bQVsElOBHKvS6xr0tNe9JXsW+lp/pJI=";
  };
  googlePlugin = pkgs.runCommand "google" { } ''
    cp -r ${hermesOfficialPlugins}/google $out
  '';
  # Bubblewrap sandbox plugin (/bwrap command, bwrap tool, terminal jail
  # middleware), modeled after @codebam/dsh-bwrap.
  bwrapPlugin = pkgs.runCommand "bwrap" { } ''
    mkdir -p $out
    cp ${./hermes-bwrap/plugin.yaml} $out/plugin.yaml
    cp ${./hermes-bwrap/__init__.py} $out/__init__.py
    cp ${./hermes-bwrap/bwrap.py} $out/bwrap.py
  '';
  emailMcp = import ./email-mcp.nix { inherit pkgs; };
  calendarMcp = import ./google-calendar-mcp.nix { inherit config pkgs; };
  viewportMcp = import ./viewport-mcp.nix { inherit pkgs; };
  xerj = import ./xerj.nix { inherit lib pkgs; };
  cfCli = import ./cf.nix;
  commitTrailer = import ./commit-trailer.nix;
  followThrough = import ./follow-through.nix;

  xerjGuidance = "\n\n" + xerj.guidanceMcp;
  viewportGuidance = lib.optionalString isDesktop ("\n\n" + viewportMcp.guidance);

  agentGuidance =
    followThrough.guidance
    + "\n\n"
    + emailMcp.policy
    + cfCli.guidance
    + commitTrailer.guidance
    + xerjGuidance
    + viewportGuidance;
in
{
  # Interactive Hermes CLI and Webapp gateway run on both nixos-desktop and
  # nixos-server; Telegram long-polling runs on nixos-server only (desktop's
  # hermes-env omits TELEGRAM_BOT_TOKEN).
  services.hermes-agent = lib.mkIf hasHermes {
    enable = true;
    # Upstream's nix/packages.nix omits `version`, leaving the install stamp at
    # 0.0.0 so plugins declaring `requires_hermes: ">=0.23.6"` (like `google`)
    # fail version gates. 8c402791 sits right after v1.0.0.
    package = inputs.hermes-agent.packages.${pkgs.stdenv.hostPlatform.system}.default.override {
      version = "1.0.0";
    };
    extraPackages = [ pkgs.bubblewrap ];
    extraPlugins = [
      googlePlugin
      bwrapPlugin
    ];
    environmentFiles = [ osConfig.sops.templates."hermes-env".path ];

    mcpServers = {
      ${emailMcp.name} = {
        command = emailMcp.runner;
        args = [
          emailMcp.bridge
          "--url"
          emailMcp.url
        ];
      };
      ${calendarMcp.name} = {
        command = "${calendarMcp.launcher}";
      };
      ${xerj.name} = {
        command = "${xerj.launcher}";
      };
    }
    // lib.optionalAttrs isDesktop {
      ${viewportMcp.name} = {
        command = builtins.head viewportMcp.argv;
        args = builtins.tail viewportMcp.argv;
      };
    };

    # Long-polling mode (outbound-only) on nixos-server: no inbound webhook
    # port or tunnel needed. TELEGRAM_BOT_TOKEN rides server's hermes-env.
    environment = lib.mkIf isServer {
      TELEGRAM_ALLOWED_USERS = "69148517";
      TELEGRAM_HOME_CHANNEL = "69148517";
      TELEGRAM_HOME_CHANNEL_NAME = "Sean";
    };
    gateway.enable = true;
    backend.mode = "none";

    settings = {
      webapp = {
        enabled = true;
        host = "127.0.0.1";
        port = 9119;
        public_url = "https://${osConfig.networking.hostName}.tail7d7a2.ts.net/hermes";
      };
      model = {
        base_url = "";
        default = "gemini-4-neon";
        provider = "google-ai-ultra";
      };
      agent = {
        environment_hint = agentGuidance;
        coding_instructions = agentGuidance;
        reasoning_effort = "max";
      };
      web = {
        search_backend = if isDesktop then "searxng" else "tavily";
        extract_backend = "tavily";
      };
      # Shared durable memory lives in the XERJ MCP server (`xerj_memory_*`),
      # so disable Hermes's built-in MEMORY.md / USER.md stores.
      memory = {
        memory_enabled = false;
        user_profile_enabled = false;
      };
      openrouter.min_coding_score = 0.65;
      # Allowlist above is the whole access policy: drop unknown DMs silently.
      unauthorized_dm_behavior = "ignore";
      terminal = {
        cwd = ".";
      };
    };
  };

  programs.hermes-agent = {
    enable = hasHermes;
  };

  # Hermes user plugins are opt-in: ensure "bwrap" is listed in plugins.enabled
  # after hermesAgentSetup merges config.yaml without clobbering other
  # user-enabled plugins. Also prune retired memory keys (the old native
  # agent-memory provider and 127.0.0.1:7979 MCP entry) that survive the
  # add/override-only config merge.
  home.activation.hermesBwrapEnable = lib.mkIf hasHermes (
    lib.hm.dag.entryAfter [ "writeBoundary" "hermesAgentSetup" ] ''
      cfg="$HOME/.hermes/config.yaml"
      if [ -f "$cfg" ]; then
        run ${pkgs.yq-go}/bin/yq -i '
          .plugins.enabled = ((.plugins.enabled // []) | if any_c(. == "bwrap") then . else . + ["bwrap"] end)
          | del(.memory.provider)
          | del(.mcp_servers.memory)
        ' "$cfg"
      fi
    ''
  );
}
