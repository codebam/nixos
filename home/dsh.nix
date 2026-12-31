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

  # llama-server router (desktop/configuration/services.nix): loopback on the
  # desktop, tailnet from every other host.
  llamaBaseUrl =
    if isDesktop then "http://127.0.0.1:8080/v1" else "http://nixos-desktop.tail7d7a2.ts.net:8080/v1";

  # Model API keys rendered by sops-nix (desktop/configuration/sops.nix and
  # persistent-server/configuration/sops.nix) as KEY=VALUE lines. Narrower than
  # hermes-env so unrelated fleet tokens never reach the dsh process.
  dshEnvFile = osConfig.sops.templates."dsh-env".path;

  # Deployment-wide dsh configuration: the same provider endpoints, protocols,
  # model catalogs, context windows and reasoning efforts as Hermes, plus the
  # Hermes primary model (SubQ Savant) as dsh default and Hermes auxiliary
  # model (OpenRouter Muse Ember 1.1). The Gemini Platform project is a sops
  # secret, so the template carries a placeholder substituted at activation
  # instead of baking the project into the store.
  dshHomePatchTemplate = pkgs.writeText "dsh-home-patch.yml" (
    lib.replaceStrings [ "@LLAMA_BASE_URL@" ] [ llamaBaseUrl ] (builtins.readFile ./dsh-home-patch.yml)
  );

  dshHomePatchInstall = pkgs.writeShellScript "dsh-home-patch-install" ''
    set -eu
    vp_project=/run/secrets/gemini-platform-project
    if [ ! -r "$vp_project" ]; then
      echo "dsh-home-patch-install: $vp_project is not readable" >&2
      exit 1
    fi
    project=$(cat "$vp_project")
    if [ -z "$project" ]; then
      echo "dsh-home-patch-install: $vp_project is empty" >&2
      exit 1
    fi
    install -d -m 0700 "$HOME/.dsh"
    tmp=$(mktemp "$HOME/.dsh/cordis.patch.yml.XXXXXX")
    ${pkgs.gnused}/bin/sed "s|__DSH_GEMINI_PROJECT__|$project|g" ${dshHomePatchTemplate} > "$tmp"
    chmod 0600 "$tmp"
    mv -f "$tmp" "$HOME/.dsh/cordis.patch.yml"
  '';

  # The 0.4.1 migration imports the old settings.yaml provider dictionary into
  # the profile patch. These routes are no longer part of the Hermes setup
  # (home/hermes.nix) and would otherwise linger in the model picker; prune
  # them before dsh-web starts and after the home patch is written. Deletes are
  # no-ops when the file or key is absent.
  dshProfilePrune = pkgs.writeShellScript "dsh-profile-prune" ''
    set -eu
    patch="$HOME/.dsh/profiles/web/cordis.patch.yml"
    if [ ! -e "$patch" ]; then
      exit 0
    fi
    tmp=$(mktemp "$HOME/.dsh/profiles/web/cordis.patch.yml.XXXXXX")
    cp "$patch" "$tmp"
    chmod 0600 "$tmp"
    for key in \
      opencode-go \
      opencode-go-deepseek \
      opencode-go-union-alpha \
      opencode-go-hungerg \
      qwen-token-plan-individual \
      openrouter-union-alpha \
      google-vertex
    do
      KEY="$key" ${pkgs.yq-go}/bin/yq -i ${lib.escapeShellArg ''del(.[] | select(.id == "llm-pi-ai") | .config.providers.[strenv(KEY)])''} "$tmp"
    done
    mv -f "$tmp" "$patch"
  '';

  # CLI wrapper: load the provider keys the dsh-web service gets so `dsh
  # headless`/interactive sessions authenticate without a manual export.
  dshEnvLoader = pkgs.writeShellScript "dsh-load-env" ''
    if [ -r ${dshEnvFile} ]; then
      while IFS= read -r __dsh_line; do
        case "$__dsh_line" in
          ""|"#"*) ;;
          *) export "$__dsh_line" ;;
        esac
      done < ${dshEnvFile}
    fi
  '';

  dshCli = pkgs.symlinkJoin {
    name = "dsh-wrapped-${pkgs.dsh.version}";
    paths = [ pkgs.dsh ];
    nativeBuildInputs = [ pkgs.makeWrapper ];
    postBuild = ''
      wrapProgram $out/bin/dsh --run "${dshEnvLoader}"
    '';
  };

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
    home = {
      packages = [
        dshCli
        dshWebUrl
      ];

      # dsh reads the home patch at boot and watches it for live reloads; writing
      # it from activation keeps the Gemini Platform project out of the store.
      activation.dshHomePatch = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        run ${dshHomePatchInstall}
      '';

      activation.dshProfilePrune = lib.hm.dag.entryAfter [ "writeBoundary" "dshHomePatch" ] ''
        run ${dshProfilePrune}
      '';
    };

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
        EnvironmentFile = dshEnvFile;
        ExecStartPre = dshProfilePrune;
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
