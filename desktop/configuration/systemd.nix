{
  config,
  pkgs,
  lib,
  ...
}:

{
  powerManagement.enable = true;
  powerManagement.cpuFreqGovernor = "performance";

  # 5700X3D: 8 cores, SMT on, siblings paired as n / n+8. Excluding 6,7,14,15
  # hands two whole physical cores to the compositor and OBS while streaming
  # mode is on; builds keep the other six. max-jobs is 8 with cores = 2
  # (modules/system/nix.nix), so a rebuild will happily fill every thread it
  # is allowed to see -- the point is that it can no longer see these four.
  streamingMode = {
    buildCpus = "0-5,8-13";
    # 32G of the 64G stays out of the builders' reach, so a big link step
    # cannot evict the page cache the encoder is reading through.
    buildMemoryHigh = "32G";
  };

  systemd = {
    services = {
      # Keep OpenRGB's unauthenticated SDK server explicitly bound to loopback
      # (nixpkgs now also defaults server.host to 127.0.0.1).
      openrgb.serviceConfig.ExecStart = lib.mkForce (
        "${lib.getExe config.services.hardware.openrgb.package} --server "
        + "--server-host 127.0.0.1 "
        + "--server-port ${toString config.services.hardware.openrgb.server.port}"
      );

      # The openrgb-apply user unit in desktop/home.nix is WantedBy
      # default.target, so it runs at login and never again -- the RGB state is
      # lost across a suspend and nothing put it back, despite that unit's
      # description claiming "on login and resume".
      #
      # This is a system unit rather than a second user unit because systemd
      # has no per-user suspend.target to hang one off: `systemctl --user cat
      # suspend.target` finds nothing on 261. post-resume.target is the
      # system-side hook. User = "codebam" so `-p default.orp` resolves against
      # that account's OpenRGB config directory, which is where the profile
      # lives -- as root it would look in /root and silently apply nothing.
      openrgb-resume = {
        description = "Re-apply OpenRGB profile after resume";
        after = [ "post-resume.target" ];
        wantedBy = [ "post-resume.target" ];
        serviceConfig = {
          Type = "oneshot";
          User = "codebam";
          # USB RGB controllers are not always back on the bus the instant
          # post-resume.target is reached, and openrgb applies to whatever it
          # enumerates at start with no retry of its own.
          ExecStartPre = "${pkgs.coreutils}/bin/sleep 3";
          ExecStart = "${lib.getExe config.services.hardware.openrgb.package} -p default.orp";
        };
      };

      # Terminate tailnet HTTPS on 443 with Tailscale's automatic Let's Encrypt
      # cert and forward to local nginx (which stays HTTP-only on :80 so 443 is
      # free for Tailscale Serve). Preserves the MagicDNS Host header so nginx's
      # vhost routing matches `nixos-desktop.tail7d7a2.ts.net` (including /chat/
      # and /dsh/).
      tailscale-serve-nginx = {
        description = "Expose desktop nginx vhost over Tailscale Serve HTTPS";
        after = [
          "tailscaled.service"
          "nginx.service"
        ];
        requires = [ "tailscaled.service" ];
        wantedBy = [ "multi-user.target" ];
        unitConfig = {
          StartLimitIntervalSec = 300;
          StartLimitBurst = 10;
        };
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          Restart = "on-failure";
          RestartSec = 5;
          # Also serve plain HTTP on :80 so http://<host>.<tailnet>.ts.net/dsh
          # works alongside HTTPS; both reach the same loopback nginx.
          ExecStartPre = "${lib.getExe' config.services.tailscale.package "tailscale"} serve --bg --yes --http=80 http://127.0.0.1:80";
          ExecStart = "${lib.getExe' config.services.tailscale.package "tailscale"} serve --bg --yes --https=443 http://127.0.0.1:80";
        };
      };

      # Dedicated tailnet HTTPS endpoint on :8443 for llama-server so Tailscale
      # Grants can expose LLM access to friends without opening :443 (which
      # fronts /dsh/, /lidarr, /prowlarr, and /navidrome).
      tailscale-serve-llama = {
        description = "Expose desktop llama-server over Tailscale Serve HTTPS on :8443";
        after = [
          "tailscaled.service"
          "llama-cpp.service"
        ];
        requires = [ "tailscaled.service" ];
        wantedBy = [ "multi-user.target" ];
        unitConfig = {
          StartLimitIntervalSec = 300;
          StartLimitBurst = 10;
        };
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          Restart = "on-failure";
          RestartSec = 5;
          ExecStart = "${lib.getExe' config.services.tailscale.package "tailscale"} serve --bg --yes --https=8443 http://127.0.0.1:8080";
        };
      };

      # Dedicated tailnet HTTPS endpoint on :8643 for the Hermes API server
      # (loopback 127.0.0.1:8642) so gateway-owned cross-machine group chats
      # can dispatch peer turns to desktop agents (RoomLink). The advertised
      # endpoint (gateway.room_link_url in home/hermes.nix) is
      # https://nixos-desktop.tail7d7a2.ts.net:8643; API_SERVER_KEY auth
      # still applies behind the Serve TLS termination, and Only-tailscale
      # access is enforced by Tailscale Grants like :443/:8443.
      tailscale-serve-hermes-api = {
        description = "Expose Hermes API server over Tailscale Serve HTTPS on :8643";
        after = [
          "tailscaled.service"
          # hermes-gateway is a user unit; ordering against it from a system
          # unit is not available, so rely on tailscaled + Serve retry.
          # Serve proxies to 127.0.0.1:8642 whenever the gateway is up.
        ];
        requires = [ "tailscaled.service" ];
        wantedBy = [ "multi-user.target" ];
        unitConfig = {
          StartLimitIntervalSec = 300;
          StartLimitBurst = 10;
        };
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          Restart = "on-failure";
          RestartSec = 5;
          ExecStart = "${lib.getExe' config.services.tailscale.package "tailscale"} serve --bg --yes --https=8643 http://127.0.0.1:8642";
        };
      };

      navidrome = {
        serviceConfig.ProtectHome = lib.mkForce "read-only";
      };
      # systemd-remount-fs is disabled in desktop-laptop/configuration/systemd.nix,
      # which both hosts that wipe / on a LUKS/bcachefs root share.
      applyGpuSettings = {
        enable = true;
        description = "Apply GPU Overclocking and Power Limit Settings";
        after = [ "multi-user.target" ];
        wantedBy = [ "graphical.target" ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
        };
        script = ''
          # Dynamically find the AMD GPU card
          for card in /sys/class/drm/card[0-9]; do
            if [ -f "$card/device/vendor" ] && grep -q "0x1002" "$card/device/vendor"; then
              GPU_CARD="$card"
              break
            fi
          done

          if [ -z "$GPU_CARD" ]; then
            echo "AMD GPU not found!"
            exit 1
          fi

          echo "Using AMD GPU at $GPU_CARD"

          # Apply clock and voltage settings
          # echo "s 0 500" > "$GPU_CARD/device/pp_od_clk_voltage"
          # echo "s 1 3050" > "$GPU_CARD/device/pp_od_clk_voltage"
          # echo "m 0 97" > "$GPU_CARD/device/pp_od_clk_voltage"
          # echo "m 1 1275" > "$GPU_CARD/device/pp_od_clk_voltage"
          # echo "vo -35" > "$GPU_CARD/device/pp_od_clk_voltage"
          # echo "c" > "$GPU_CARD/device/pp_od_clk_voltage"

          # Dynamically find the hwmon directory and apply a safe power limit
          # Replace 350000000 (350W) with your verified safe max value
          for cap_file in "$GPU_CARD/device/hwmon"/hwmon*/power1_cap; do
            if [ -f "$cap_file" ]; then
              echo "402000000" > "$cap_file"
            fi
          done

          echo "high" > "$GPU_CARD/device/power_dpm_force_performance_level"
        '';
      };
    };
  };
}
