{
  config,
  osConfig,
  pkgs,
  lib,
  ...
}:

let
  isServer = osConfig.networking.hostName == "nixos-server";
  emailMcp = import ./email-mcp.nix { inherit pkgs; };
  calendarMcp = import ./google-calendar-mcp.nix { inherit config pkgs; };
  xerj = import ./xerj.nix { inherit lib pkgs; };
  cfCli = import ./cf.nix;
  commitTrailer = import ./commit-trailer.nix;
  followThrough = import ./follow-through.nix;

  xerjGuidance = "\n\n" + xerj.guidanceMcp;

  agentGuidance =
    followThrough.guidance
    + "\n\n"
    + emailMcp.policy
    + cfCli.guidance
    + commitTrailer.guidance
    + xerjGuidance;
in
{
  # Server-only: the Hermes Telegram bot and its sops hermes-env template run
  # on nixos-server so it stays online 24/7 independent of nixos-desktop.
  services.hermes-agent = lib.mkIf isServer {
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
    };

    # Long-polling mode (outbound-only): no inbound webhook port or tunnel
    # needed on nixos-server. TELEGRAM_BOT_TOKEN rides the sops hermes-env
    # template above.
    environment = {
      TELEGRAM_ALLOWED_USERS = "69148517";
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
        search_backend = "tavily";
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
    enable = isServer;
  };
}
