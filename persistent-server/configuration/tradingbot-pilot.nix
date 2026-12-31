{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.nixosServerPersistent.tradingbotPilot;

  pythonPackages = pkgs.python3Packages;

  # nixpkgs' pycryptodome is 4.6.0 while eth-keyfile 0.9.1 metadata still
  # declares pycryptodome<4. eth-account only uses eth-keyfile for
  # encrypt/decrypt (not signing), so relax that upper bound and rebuild the
  # dependency chain with the relaxed package instead of downgrading
  # pycryptodome for the whole Python set.
  ethKeyfile = pythonPackages.eth-keyfile.overridePythonAttrs (old: {
    pythonRelaxDeps = (old.pythonRelaxDeps or [ ]) ++ [ "pycryptodome" ];
  });

  ethAccount = pythonPackages.eth-account.override { eth-keyfile = ethKeyfile; };

  # Official Hyperliquid SDK pinned to the exact version in hyperliquid-cad's
  # requirements-live.txt (hyperliquid-python-sdk==0.24.1). nixpkgs ships
  # eth-utils 6.0.0 while the wheel metadata still declares eth-utils<6.0.0;
  # the SDK imports only keccak/to_hex from it (present in 6.0.0), so relax
  # that single upper bound instead of downgrading the shared eth-* stack that
  # eth-account already builds against. The import check proves the SDK still
  # loads against the nixpkgs dependency versions.
  hyperliquidSdk = pythonPackages.buildPythonPackage {
    pname = "hyperliquid-python-sdk";
    version = "0.24.1";
    format = "wheel";

    src = pkgs.fetchurl {
      url = "https://files.pythonhosted.org/packages/25/81/db7a5c948e8070656860b6e04c77e5c8ccf38a1c6e5339c564d9524c3f28/hyperliquid_python_sdk-0.24.1-py3-none-any.whl";
      hash = "sha256-csI6e+yWfzHUCR4SBpMZlUm7rb5Bl90nFpBrtAe5lVI=";
    };

    dependencies = [
      ethAccount
      pythonPackages.eth-utils
      pythonPackages.msgpack
      pythonPackages.requests
      pythonPackages.websocket-client
    ];

    pythonRelaxDeps = [ "eth-utils" ];
    pythonImportsCheck = [ "hyperliquid" ];

    meta = {
      description = "Official Hyperliquid Python SDK (perp pilot runner, pinned to requirements-live.txt)";
      homepage = "https://github.com/hyperliquid-dex/hyperliquid-python-sdk";
      license = lib.licenses.mit;
    };
  };

  pilotPython = pkgs.python3.withPackages (_: [ hyperliquidSdk ]);
in
{
  options.nixosServerPersistent.tradingbotPilot.enable = lib.mkEnableOption ''
    rendering the perp pilot SOPS credential templates and enabling the
    isolated tradingbot-pilot.service on nixos-server.
  '';

  config = lib.mkMerge [
    {
      # The private bot repo and credentials stay out of this public flake: the
      # manager places a root-owned read-only copy containing only bot/ at
      # /opt/tradingbot-pilot/current (same pattern as tradingbot-monitor.nix).
      # /etc/tradingbot-pilot/pilot.json is an operator-supplied, root-owned,
      # non-secret approval/config file; mutable state lives in the
      # DynamicUser's private StateDirectory (/var/lib/tradingbot-pilot).
      #
      # The unit is declared even while disabled so the sandbox/ExecStart
      # contract is evaluable before opt-in; wantedBy, credential templates and
      # env wiring are only attached when the default-off enable option is
      # flipped.
      # Sanitized, world-readable pilot status for the read-only monitor. The
      # monitor runs as a separate DynamicUser and cannot traverse
      # /run/private (0700 root) or read the pilot's 0700 state directory.
      # 0777 (not sticky) so a restarted DynamicUser UID can replace the file;
      # the directory holds only the public pilot_status.json.
      systemd.tmpfiles.rules = [
        "d /run/tradingbot-pilot-status 0777 root root -"
      ];

      systemd.services.tradingbot-pilot = {
        description = "Isolated perpetuals pilot runner (default-off, dry-run first)";
        after = [ "network-online.target" ];
        wants = [ "network-online.target" ];
        wantedBy = lib.optional cfg.enable "multi-user.target";
        # The runner deliberately exits 2 on a fail-closed latch (hard stop /
        # unknown inference cost / expiry). Without a start limit,
        # Restart=on-failure turns a permanent latch into a crash loop every
        # RestartSec; cap retries so transient failures still recover while a
        # latched halt settles instead of spinning.
        unitConfig = {
          StartLimitIntervalSec = 600;
          StartLimitBurst = 5;
        };
        serviceConfig = {
          Type = "simple";
          DynamicUser = true;
          WorkingDirectory = "/opt/tradingbot-pilot/current";
          # Matches the requested live-entrypoint contract. The reviewed
          # runner at origin/wt/t_de23a07d (6a99342) still only exposes the
          # fixture dry-run CLI (--config/--enable/--dry-run/--fixture) and no
          # live provider; the unit stays disabled and must not be started
          # until that live entrypoint and its contract blockers land.
          ExecStart = "${pilotPython}/bin/python3 -B -m bot.pilot_live --live-config /etc/tradingbot-pilot/pilot.json --state-dir /var/lib/tradingbot-pilot";
          Restart = "on-failure";
          RestartSec = "10s";
          UMask = "0077";

          # Private per-service state, owned by the dynamic UID and mode 0700.
          StateDirectory = "tradingbot-pilot";
          StateDirectoryMode = "0700";

          # Read-only root filesystem (only StateDirectory is writable), no
          # home and no access to the private repo checkout or the raw SOPS
          # secret tree. The two rendered credential files are delivered by
          # systemd itself (EnvironmentFile + LoadCredential) rather than
          # exposed inside the unit's mount namespace; /run/credentials stays
          # visible for LoadCredential's per-unit credential directory.
          ProtectSystem = "strict";
          ProtectHome = true;
          InaccessiblePaths = [
            "/run/secrets"
            "/srv/git"
          ];

          NoNewPrivileges = true;
          PrivateDevices = true;
          PrivateTmp = true;
          ProtectClock = true;
          ProtectControlGroups = true;
          ProtectHostname = true;
          ProtectKernelLogs = true;
          ProtectKernelModules = true;
          ProtectKernelTunables = true;
          ProtectProc = "invisible";
          ProcSubset = "pid";
          LockPersonality = true;
          MemoryDenyWriteExecute = true;
          RestrictRealtime = true;
          RestrictSUIDSGID = true;
          RemoveIPC = true;
          CapabilityBoundingSet = [ ];
          AmbientCapabilities = [ ];
          # Outbound HTTPS to the Hyperliquid and DeepSeek APIs only; the unit
          # binds no listening socket and no firewall rule is added.
          RestrictAddressFamilies = [
            "AF_UNIX"
            "AF_INET"
            "AF_INET6"
          ];
          SystemCallFilter = [
            "@system-service"
            "~@privileged"
          ];
          SystemCallErrorNumber = "EPERM";
        }
        // lib.optionalAttrs cfg.enable {
          # Only these two SOPS-rendered files are needed: the DeepSeek key is
          # injected into the environment, and the Hyperliquid agent key is
          # passed as a systemd credential
          # ($CREDENTIALS_DIRECTORY/hyperliquid-agent-key).
          EnvironmentFile = config.sops.templates."tradingbot-pilot-deepseek.env".path;
          LoadCredential = [
            "hyperliquid-agent-key:${config.sops.templates."tradingbot-pilot-hyperliquid-agent-key".path}"
          ];
        };
      };
    }

    (lib.mkIf cfg.enable {
      # Reuses the existing inventory names only: hyperliquid-agent-private-key
      # (already declared opt-in in hyperliquid-agent.nix; identical settings
      # merge if both options are enabled) and deepseek-api-key (already
      # declared in sops.nix). Root-only 0400 template files keep the raw
      # /run/secrets tree out of the DynamicUser's mount namespace;
      # restartUnits touches only tradingbot-pilot.service, never Hermes.
      sops = {
        secrets."hyperliquid-agent-private-key" = {
          owner = "root";
          group = "root";
          mode = "0400";
        };

        templates."tradingbot-pilot-hyperliquid-agent-key" = {
          owner = "root";
          group = "root";
          mode = "0400";
          content = config.sops.placeholder."hyperliquid-agent-private-key";
          restartUnits = [ "tradingbot-pilot.service" ];
        };

        templates."tradingbot-pilot-deepseek.env" = {
          owner = "root";
          group = "root";
          mode = "0400";
          content = ''
            DEEPSEEK_API_KEY=${config.sops.placeholder.deepseek-api-key}
          '';
          restartUnits = [ "tradingbot-pilot.service" ];
        };
      };
    })
  ];
}
