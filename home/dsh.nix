# DeepSeek Harness (`dsh`) and its browser UI.
#
# Installed on the two hosts that expose the web interface. dsh refuses
# --host 0.0.0.0, so the service binds loopback and the tailnet front door is
# Tailscale Serve -> loopback nginx, which mounts the UI under /dsh/ (see
# desktop/configuration/services.nix and server/configuration/services.nix).
{
  config,
  lib,
  osConfig,
  pkgs,
  ...
}:

let
  hostname = osConfig.networking.hostName;
  isDesktop = hostname == "nixos-desktop";
  hasDshWeb = isDesktop || hostname == "nixos-server";

  # Tailscale Serve terminates TLS and forwards the browser Host header, so
  # dsh's browser-trust fence has to admit this authority. Both the :443 and :80
  # Serve mappings strip /dsh/, so the authority carries no port.
  authority = "${hostname}.tail7d7a2.ts.net";

  # Loopback backend port; the nginx /dsh/ locations proxy to it.
  webPort = 3080;

  # dsh only prints its tokenized loopback URL; the first browser visit needs
  # the per-process launch token on the Serve authority. Print it from the
  # unit journal so the web UI can be opened from a fresh browser.
  dshWebUrl = pkgs.writeShellApplication {
    name = "dsh-web-url";
    runtimeInputs = [ pkgs.systemd ];
    text = ''
      set -eu
      main_pid=$(systemctl --user show -p MainPID --value dsh-web.service)
      if [ -z "$main_pid" ] || [ "$main_pid" = "0" ]; then
        echo "dsh-web.service is not running" >&2
        exit 1
      fi
      invocation_id=$(systemctl --user show -p InvocationID --value dsh-web.service)
      if [ -z "$invocation_id" ]; then
        echo "dsh-web.service has not announced its URL yet" >&2
        exit 1
      fi

      token=""
      while IFS= read -r line; do
        case "$line" in
          "dsh web: "*"?token="*)
            token=''${line#*token=}
            break
            ;;
        esac
      done < <(journalctl --user -u dsh-web.service "_SYSTEMD_INVOCATION_ID=$invocation_id" -b --no-pager -o cat)

      if [ -z "$token" ]; then
        echo "dsh-web.service has not announced its URL yet" >&2
        exit 1
      fi

      printf 'https://%s/dsh/?token=%s\n' "${authority}" "$token"
    '';
  };
in
{
  config = lib.mkIf hasDshWeb {
    home.packages = [
      pkgs.dsh
      dshWebUrl
    ];

    systemd.user.services.dsh-web = {
      Unit = {
        Description = "DeepSeek Harness web UI";
        # The service has to survive a boot where the network is not up yet;
        # disable the default restart-rate limit.
        StartLimitIntervalSec = 0;
      };
      Service = {
        Type = "simple";
        # dsh built-in sandbox-local uses process.cwd() as the workspace-write
        # root. Desktop roots it at the flake checkout; nixos-server roots it at
        # ~/git (created by server/home.nix).
        WorkingDirectory =
          if isDesktop then "/persistent/etc/nixos" else "${config.home.homeDirectory}/git";
        ExecStart = lib.concatStringsSep " " [
          (lib.getExe pkgs.dsh)
          "web"
          "--host"
          "127.0.0.1"
          "--port"
          (toString webPort)
          "--no-open"
          "--public-url"
          "https://${authority}/dsh/"
          "--trusted-host"
          authority
        ];
        Environment = [ "DSH_TELEMETRY_DISABLED=1" ];
        Restart = "always";
        RestartSec = 2;
        TimeoutStopSec = 10;
        StandardOutput = "journal";
        StandardError = "journal";
      };
      Install.WantedBy = [ "default.target" ];
    };
  };
}
