{
  config,
  osConfig,
  pkgs,
  lib,
  ...
}:

let
  isDesktop = osConfig.networking.hostName == "nixos-desktop";
  emailMcp = import ./email-mcp.nix { inherit pkgs; };
  calendarMcp = import ./google-calendar-mcp.nix { inherit config pkgs; };
  viewportMcp = import ./viewport-mcp.nix { inherit pkgs; };
  xerj = import ./xerj.nix { inherit lib pkgs; };
  cfCli = import ./cf.nix;
  commitTrailer = import ./commit-trailer.nix;
  followThrough = import ./follow-through.nix;

  xerjGuidance = "\n\n" + xerj.guidanceMcp;
  viewportGuidance = "\n\n" + viewportMcp.guidance;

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
  # Desktop-only: the sops hermes-env template, Telegram webhook tunnel
  # (desktop/configuration/cloudflared.nix), and local MCP services live on
  # nixos-desktop.
  services.hermes-agent = lib.mkIf isDesktop {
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
      ${viewportMcp.name} = {
        command = builtins.head viewportMcp.argv;
        args = builtins.tail viewportMcp.argv;
      };
      ${xerj.name} = {
        command = "${xerj.launcher}";
      };
    };

    # Webhook mode instead of long polling: Telegram pushes updates to
    # https://tg.codebam.ca/telegram, which cloudflared + local nginx forward
    # to 127.0.0.1:8443. TELEGRAM_BOT_TOKEN and TELEGRAM_WEBHOOK_SECRET ride
    # the sops hermes-env template above.
    environment = {
      TELEGRAM_ALLOWED_USERS = "69148517";
      TELEGRAM_WEBHOOK_URL = "https://tg.codebam.ca/telegram";
      TELEGRAM_WEBHOOK_PORT = "8443";
      TELEGRAM_WEBHOOK_HOST = "127.0.0.1";
      TELEGRAM_HOME_CHANNEL = "69148517";
      TELEGRAM_HOME_CHANNEL_NAME = "Sean";
    };
    gateway.enable = true;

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
        search_backend = "searxng";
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
    enable = isDesktop;
  };
}
