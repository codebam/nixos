# Isolated nixos-server-only Hermes paper-trader profile.
#
# Imported by home/hermes.nix (nixos-server's explicit home-manager import list
# pulls in hermes.nix, not home/default.nix). Scoped strictly to hostName ==
# "nixos-server" so desktop, laptop, steamdeck and nixos-server-ephemeral never
# get a trader profile, wrapper, sync activation or systemd unit.
#
# Posture:
# - Only the 11 verified paper-only tools from /srv/git/hyperliquid-cad
#   (bot/trader_mcp.py, verified at 6e339d0) via one stdio MCP server.
# - Direct DeepSeek (`https://api.deepseek.com/v1`, `deepseek-flash`) configured
#   for eventual owner-authorized use ONLY. `envFile = null` means no DeepSeek
#   key and no shared multi-provider .env is linked or mounted, so every model
#   call fails closed on a missing credential. Never pass `--safe-mode` or
#   `--ignore-user-config` to `hermes-trader` (they strip MCP/profile config).
# - Runtime MCP fetches live public market data from Hyperliquid
#   `https://api.hyperliquid.xyz/info` with dynamic universe discovery (no
#   `--snapshot` and no `--allowlist`, hence no HYPE pin/preference). Only public
#   read-only info requests and local paper-only proposals are possible. Runtime
#   `--state-dir` is the profile's private `paper-state/` directory.
# - The frozen HYPE offline snapshot below is NEVER passed to the runtime MCP
#   server; it is only referenced by the offline smoke test command below (with a
#   separate throwaway `--state-dir` so smoke runs never touch runtime state).
# - `gateway.enable = false` and `schedule = null` create no auto-start unit or
#   timer (`hermes-profiles.nix` hardcodes WantedBy on schedule timers).
# - Never mount `hyperliquid-agent-private-key` or pass a wallet/trading key;
#   `nixosServerPersistent.hyperliquidAgent.enable` stays at its false default.
#
# Reproducible offline profile smoke (zero LLM, zero DeepSeek calls, zero network
# because the test-only `--snapshot` disables MCP network fetches and `unshare -rn`
# provides an isolated netns; uses the official `mcp` Python SDK from the pinned
# Hermes environment and the rendered config.yaml from the nixos-server toplevel):
#
#   TOP=$(nix build --no-link --print-out-paths .#nixosConfigurations.nixos-server.config.system.build.toplevel)
#   CFG=$(nix-store -qR "$TOP" | grep -- '-hermes-profile-trader-config.yaml$')
#   HERMES_PY=$(nix-store -qR "$TOP" | grep -- '-hermes-agent-env$')/bin/python3
#   SNAP=$(nix-store -qR "$TOP" | grep -- '-trader-mcp-offline-snapshot.json$')
#   PROBE=$(mktemp --suffix=.py)
#   cat > "$PROBE" <<'EOF'
#   import asyncio, json, shutil, sys, tempfile, yaml
#   from mcp import ClientSession, StdioServerParameters
#   from mcp.client.stdio import stdio_client
#
#   expected = {"get_market_overview","scan_opportunities","get_candles",
#     "get_orderbook","get_indicators","get_market_sentiment","get_portfolio",
#     "get_trade_history","get_risk_status","propose_trade","hold"}
#   cfg = yaml.safe_load(open(sys.argv[1], encoding="utf-8"))
#   assert list(cfg["mcp_servers"]) == ["trader"]
#   assert cfg["fallback_providers"] == [] and cfg["custom_providers"] == []
#   srv = cfg["mcp_servers"]["trader"]
#   assert "--snapshot" not in srv["args"] and "--allowlist" not in srv["args"]
#   smoke_state = tempfile.mkdtemp(prefix="trader-mcp-smoke-state-")
#   args = list(srv["args"])
#   i = args.index("--state-dir") + 1
#   args[i] = smoke_state
#   args += ["--snapshot", sys.argv[2], "--allowlist", "HYPE/USDC"]
#   params = StdioServerParameters(command=srv["command"], args=args,
#     cwd=srv["cwd"], env=srv["env"])
#   async def main():
#     try:
#       async with stdio_client(params) as (r, w):
#         async with ClientSession(r, w) as s:
#           init = await s.initialize()
#           tools = [t.name for t in (await s.list_tools()).tools]
#           assert len(tools) == 11 and set(tools) == expected, tools
#           ov = await s.call_tool("get_market_overview", {})
#           assert not getattr(ov, "isError", getattr(ov, "is_error", False))
#           res = await s.call_tool("get_risk_status", {})
#           is_err = getattr(res, "isError", getattr(res, "is_error", False))
#           assert not is_err
#           sc = getattr(res, "structuredContent", None) or getattr(res, "structured_content", None)
#           assert sc["paper_only"] is True and sc["live_trading_enabled"] is False
#           print("SMOKE_OK", init.server_info.name, len(tools))
#     finally:
#       shutil.rmtree(smoke_state, ignore_errors=True)
#   asyncio.run(main())
#   EOF
#   unshare -rn env -i PATH=/run/current-system/sw/bin:/usr/bin:/bin HOME=/tmp "$HERMES_PY" "$PROBE" "$CFG" "$SNAP"
#   rm -f "$PROBE"

{
  config,
  lib,
  osConfig,
  pkgs,
  ...
}:

let
  isPersistentServer = osConfig.networking.hostName == "nixos-server";
  botRepo = "/srv/git/hyperliquid-cad";
  profileDir = "${config.home.homeDirectory}/.hermes/profiles/trader";
  stateDir = "${profileDir}/paper-state";

  verifiedTools = [
    "get_market_overview"
    "scan_opportunities"
    "get_candles"
    "get_orderbook"
    "get_indicators"
    "get_market_sentiment"
    "get_portfolio"
    "get_trade_history"
    "get_risk_status"
    "propose_trade"
    "hold"
  ];

  # Minimal valid `trader-mcp-snapshot-v1` frozen fixture for HYPE/USDC (@107).
  # Test-only: kept in the store closure via home.file so the offline smoke can
  # reference it without profile activation, never wired into runtime MCP args.
  offlineSnapshot = pkgs.writeText "trader-mcp-offline-snapshot.json" (
    builtins.toJSON {
      format = "trader-mcp-snapshot-v1";
      fetched_ms = 1798400000000;
      spot_meta = {
        tokens = [
          {
            index = 0;
            name = "USDC";
            szDecimals = 8;
            weiDecimals = 8;
          }
          {
            index = 1;
            name = "HYPE";
            szDecimals = 2;
            weiDecimals = 8;
          }
        ];
        universe = [
          {
            name = "@107";
            index = 0;
            tokens = [
              1
              0
            ];
            isCanonical = true;
          }
        ];
      };
      asset_ctxs = [
        {
          coin = "@107";
          midPx = "25.0";
          markPx = "25.0";
          prevDayPx = "24.5";
          dayNtlVlm = "1000000";
        }
      ];
      candles_by_coin = { };
      books = { };
    }
  );
in
{
  config = lib.mkIf isPersistentServer {
    home.file.".local/share/trader-mcp/offline-snapshot.json".source = offlineSnapshot;

    services.hermes.profiles.trader = {
      enable = true;
      provider = "deepseek";
      model = "deepseek-flash";
      baseUrl = "https://api.deepseek.com/v1";

      sandbox = true;
      sandboxAllowDisplay = false;
      sandboxReadOnlyPaths = [ botRepo ];
      # Paper journal lives inside profileDir, which the bwrap wrapper already
      # mounts rw; no extra host writable paths or auto-created dirs needed.
      sandboxWritablePaths = [ ];

      # Fail closed on secrets: no DeepSeek env file, no exchange key, no SOUL.
      envFile = null;
      soul = null;

      skills = [ ];
      plugins = [ ];
      cronScripts = [ ];
      dispatchTargets = [ ];
      # Point away from ~/.hermes/skills so the wrapper does not ro-bind the
      # shared skills tree into the sandbox; p.skills is [] so sync ignores it.
      sharedSkillsDir = "${profileDir}/empty-skills";
      extraPackages = [ pkgs.python3 ];

      gateway.enable = false;
      schedule = null;
      schedulePrompt = "";

      # Deliberately NOT built from specialistBaseConfig: that would inherit
      # Kimi/OpenRouter/NanoGPT providers, fallback chains, plugins and skills.
      config = {
        model = {
          provider = "deepseek";
          default = "deepseek-flash";
          base_url = "https://api.deepseek.com/v1";
        };

        providers = {
          deepseek = {
            name = "DeepSeek";
            api = "https://api.deepseek.com/v1";
            key_env = "DEEPSEEK_API_KEY";
            transport = "chat_completions";
            discover_models = false;
            request_timeout_seconds = 60;
            stale_timeout_seconds = 60;
            extra_body = {
              temperature = 0;
              max_tokens = 2048;
            };
            models = {
              "deepseek-flash" = {
                context_length = 1000000;
                supports_reasoning = true;
                supports_tools = true;
                supports_vision = true;
              };
            };
          };
        };
        custom_providers = [ ];
        fallback_providers = [ ];
        fallback.on_usage_window = false;

        agent = {
          reasoning_effort = "none";
          max_turns = 3;
          run_budget_seconds = 60;
          api_max_retries = 1;
          auto_recovery_cycles = 0;
          offline_wait_minutes = 0;
          disabled_toolsets = [
            "web"
            "search"
            "x_search"
            "vision"
            "video"
            "image_gen"
            "video_gen"
            "computer_use"
            "terminal"
            "skills"
            "browser"
            "cronjob"
            "file"
            "tts"
            "stt"
            "todo"
            "memory"
            "session_search"
            "connections"
            "project"
            "bot_room"
            "desktop_ui"
            "onboarding"
            "catalog"
            "clarify"
            "code_execution"
            "kanban"
            "discord"
            "discord_admin"
            "tool_search"
            "psychoscript"
            "spotify"
            "a2a"
          ];
        };

        platform_toolsets = {
          cli = [
            "mcp-trader"
            "delegation"
          ];
          cron = [
            "mcp-trader"
            "delegation"
          ];
          api_server = [
            "mcp-trader"
            "delegation"
          ];
          gui = [
            "mcp-trader"
            "delegation"
          ];
          telegram = [
            "mcp-trader"
            "delegation"
          ];
        };

        mcp_servers = {
          trader = {
            enabled = true;
            command = "python3";
            args = [
              "-m"
              "bot.trader_mcp"
              "--state-dir"
              stateDir
              "--starting-usdc"
              "17.10"
              "--max-output-bytes"
              "16384"
            ];
            cwd = botRepo;
            timeout = 30;
            trust = "full";
            supports_parallel_tool_calls = false;
            # Both default to true in Hermes; disable so MCP cannot spend tokens.
            sampling.enabled = false;
            elicitation.enabled = false;
            events = false;
            # Non-secret env only. Hermes _build_safe_env also strips provider
            # keys and does not forward DEEPSEEK_API_KEY to the stdio child.
            env = {
              PATH = "${pkgs.python3}/bin";
              HOME = profileDir;
              LANG = "C.UTF-8";
              PYTHONPATH = botRepo;
              PYTHONUNBUFFERED = "1";
              PYTHONDONTWRITEBYTECODE = "1";
              PYTHONNOUSERSITE = "1";
            };
            tools = {
              include = verifiedTools;
              exclude = [ ];
              resources = false;
              prompts = false;
            };
          };
        };

        # Disable every auxiliary/background LLM path.
        auxiliary = {
          title_generation = {
            enabled = false;
            model_upgrade_enabled = false;
          };
          background_review.enabled = false;
        };
        compression.enabled = false;
        curator = {
          enabled = false;
          consolidate = false;
        };
        skills = {
          creation_nudge_interval = 0;
          external_dirs = [ ];
          auto_load = [ ];
          project_discovery = false;
          inline_shell = false;
        };
        memory = {
          memory_enabled = false;
          user_profile_enabled = false;
          provider = "";
          prefetch_spill_enabled = false;
        };
        session.terminal_continue = false;
        sessions = {
          auto_prune = false;
          auto_archive = false;
        };
        plugins.enabled = [ ];
        context.engine = "compressor";
        webapp.enabled = false;
        approvals = {
          mode = "manual";
          single_query_mode = "deny";
          cron_mode = "deny";
          unattended_mode = "deny";
        };
      };
    };
  };
}
