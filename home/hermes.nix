{
  config,
  osConfig,
  pkgs,
  lib,
  ...
}:

let
  isDesktop = osConfig.networking.hostName == "nixos-desktop";
  isServer = osConfig.networking.hostName == "nixos-server";
  hasHermes = isDesktop || isServer;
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
  # Interactive Hermes CLI runs on both nixos-desktop and nixos-server; the
  # Telegram bot gateway runs on nixos-server only (outbound long polling) so
  # only one instance polls Telegram and it stays online 24/7.
  services.hermes-agent = lib.mkIf hasHermes {
    enable = true;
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
    gateway.enable = isServer;

    settings = {
      model = {
        base_url = "";
        default = "deepseek/deepseek-v4.1-flash-1017";
        provider = "nano-gpt";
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
      memory = {
        memory_enabled = true;
        user_profile_enabled = true;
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
}
