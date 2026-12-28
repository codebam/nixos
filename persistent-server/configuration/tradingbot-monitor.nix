{
  config,
  lib,
  pkgs,
  ...
}:
let
  tailnetVhost = "${config.networking.hostName}.tail7d7a2.ts.net";
in
{
  # Only nixos-server runs the persistent-server module tree; guard on the
  # hostname as well so the tailnet route and unit cannot land on another host.
  # The private repo, account identifiers and credentials deliberately stay
  # out of this public flake: the manager places a root-owned copy containing
  # only bot/ and dashboard/ at /opt/tradingbot-monitor/current.
  config = lib.mkIf (config.networking.hostName == "nixos-server") {
    systemd.services.tradingbot-monitor = {
      description = "Read-only forward paper monitor (no live trading, keys or inference)";
      after = [ "network-online.target" ];
      wants = [ "network-online.target" ];
      wantedBy = [ "multi-user.target" ];
      serviceConfig = {
        Type = "simple";
        DynamicUser = true;
        WorkingDirectory = "/opt/tradingbot-monitor/current";
        ExecStart = "${pkgs.python3}/bin/python3 -B -m bot.monitor --serve --state-dir /var/lib/tradingbot-monitor --host 127.0.0.1 --port 8765 --refresh-interval 60";
        Restart = "on-failure";
        RestartSec = "10s";
        UMask = "0077";

        # Private per-service state, owned by the dynamic UID and mode 0700.
        StateDirectory = "tradingbot-monitor";
        StateDirectoryMode = "0700";

        # Read-only root filesystem (only StateDirectory is writable) and no
        # home, secret-store, or private repo checkouts reachable. Runtime code
        # under /opt/tradingbot-monitor/current is root-owned and read-only here.
        ProtectSystem = "strict";
        ProtectHome = true;
        InaccessiblePaths = [
          "/run/secrets"
          "/run/credentials"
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
        # Outbound HTTPS to public market/FX endpoints stays allowed. Loopback-only
        # binding is enforced by bot.monitor itself (--host 127.0.0.1 exits 2 on
        # any non-loopback bind address) and no public nginx listen is added.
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
      };
    };

    # Extend only the existing loopback-only tailnet nginx vhost from
    # server/configuration/services.nix. Matching trailing slashes pass the
    # /tradingbot URI prefix through unchanged to bot.monitor's own exact-path
    # allowlist (so journals/state return 404 rather than touching a filesystem
    # directory). No new listen sockets, firewall ports or Tailscale Serve rules.
    services.nginx.virtualHosts.${tailnetVhost}.locations = {
      "= /tradingbot" = {
        proxyPass = "http://127.0.0.1:8765/tradingbot";
        extraConfig = ''
          proxy_set_header Host $host;
          proxy_read_timeout 15s;
        '';
      };
      "/tradingbot/" = {
        proxyPass = "http://127.0.0.1:8765/tradingbot/";
        extraConfig = ''
          proxy_http_version 1.1;
          proxy_set_header Host $host;
          proxy_read_timeout 15s;
        '';
      };
    };
  };
}
