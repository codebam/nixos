{
  inputs,
  osConfig,
  pkgs,
  lib,
  ...
}:

let
  # Best-effort desktop notification for the marker written by
  # desktop/configuration/auto-upgrade.nix. Runs from a user timer rather than
  # a PathExists= unit: systemd restarts a path-triggered service immediately
  # whenever it exits while the path still exists (systemd.path(5)), which
  # would repeat the notification. The timer instead compares the marker body
  # with a per-session state file, so each still-pending marker is announced
  # once and a failed send is retried on the next tick.
  rebootNotify = pkgs.writeShellApplication {
    name = "nixos-reboot-notify";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.libnotify
    ];
    text = ''
      marker=/run/nixos-upgrade/reboot-required
      runtime="''${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
      state="$runtime/nixos-reboot-notified"

      if [ ! -r "$marker" ]; then
        rm -f "$state"
        exit 0
      fi

      body="$(cat "$marker" 2>/dev/null || true)"
      [ -n "$body" ] || body="Kernel or firmware updates were installed. Reboot to use them."

      # Already announced this exact marker. A rewritten marker with the same
      # text keeps the same state, while a send that failed (Viewport not on
      # the bus yet) leaves the state unwritten and is retried next tick.
      if [ -r "$state" ] && [ "$(cat "$state" 2>/dev/null || true)" = "$body" ]; then
        exit 0
      fi

      notification_args=(
        --app-name "NixOS Upgrade"
        --urgency=critical
        --expire-time=0
        --icon=system-reboot
        "Reboot required"
      )

      # A failed send writes no state, so the next tick retries it.
      if notify-send "''${notification_args[@]}" "$body"; then
        printf '%s\n' "$body" > "$state"
      fi
    '';
  };

  # Isolated Google Chrome instance dedicated to YouTube Music. A separate
  # --user-data-dir keeps it out of the main Chrome process (so tabs never share
  # an AudioService), and PULSE_PROP_OVERRIDE overrides Chromium's hardcoded
  # "Google Chrome" PulseAudio identity so desktop/configuration/services.nix
  # routes it unconditionally to `private_music` (off-stream).
  youtubeMusic = pkgs.writeShellApplication {
    name = "youtube-music";
    runtimeInputs = [ pkgs.google-chrome ];
    text = ''
      export PULSE_SINK="private_music"
      export PULSE_PROP_OVERRIDE='application.name="YouTube Music" media.role="music"'
      export PIPEWIRE_PROPS='{ application.name = "YouTube Music" media.role = "Music" }'
      exec google-chrome-stable \
        --user-data-dir="$HOME/.config/google-chrome-ytmusic" \
        --class="youtube-music" \
        --app="https://music.youtube.com" \
        "$@"
    '';
  };

  # hcloud with its API token read from sops at run time (used for persistent
  # Hetzner nixos-server management).
  hcloudWithToken = pkgs.writeShellApplication {
    name = "hcloud";
    runtimeInputs = [
      pkgs.hcloud
      pkgs.coreutils
    ];
    text = ''
      token="''${HCLOUD_TOKEN_FILE:-${lib.escapeShellArg osConfig.sops.secrets.hcloud-token.path}}"
      if [[ ! -r "$token" ]]; then
        echo "hcloud: $token is not readable. Add hcloud-token to secrets/secrets.yaml with 'sops secrets/secrets.yaml', then switch this host." >&2
        exit 1
      fi
      HCLOUD_TOKEN="$(cat "$token")" exec hcloud "$@"
    '';
  };

  # vultr-cli with its API key read from sops at run time, so the key never
  # enters the store or ~/.vultr-cli.yaml. Used for on-demand ephemeral
  # nixos-server-ephemeral provisioning (docs/vultr-ephemeral-server.md).
  vultrCliWithToken = pkgs.writeShellApplication {
    name = "vultr-cli";
    runtimeInputs = [
      pkgs.vultr-cli
      pkgs.coreutils
    ];
    text = ''
      token="''${VULTR_API_KEY_FILE:-${lib.escapeShellArg osConfig.sops.secrets.vultr-api-key.path}}"
      if [[ ! -r "$token" ]]; then
        echo "vultr-cli: $token is not readable. Add vultr-api-key to secrets/secrets.yaml with 'sops secrets/secrets.yaml', then switch this host; see docs/vultr-ephemeral-server.md." >&2
        exit 1
      fi
      VULTR_API_KEY="$(cat "$token")" exec vultr-cli "$@"
    '';
  };

  # Delete the stale ephemeral `nixos-server-ephemeral` tailnet device before a
  # replacement Vultr instance is provisioned with nixos-anywhere
  # (docs/vultr-ephemeral-server.md). Fails closed: refuses while a Vultr
  # instance with the same label exists (via Vultr REST API v2 with the key
  # passed over curl --config so nothing secret touches argv), refuses
  # non-ephemeral matches, and re-lists after deleting to prove the name is
  # free. Env overrides (TAILSCALE_API_BASE, VULTR_API_BASE, *_FILE) exist for
  # mock-API testing.
  tailscalePruneNixosServer = pkgs.writeShellApplication {
    name = "tailscale-prune-nixos-server";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.curl
      pkgs.gnugrep
      pkgs.jq
    ];
    text = ''
            dry_run=0
            force=0
            for arg in "$@"; do
              case "$arg" in
                --dry-run) dry_run=1 ;;
                --force) force=1 ;;
                -h|--help)
                  echo "usage: tailscale-prune-nixos-server [--dry-run] [--force]"
                  echo "Delete the ephemeral tailnet device named nixos-server-ephemeral (stale leftover"
                  echo "from a deleted Vultr instance) so the next nixos-anywhere boot joins with that"
                  echo "exact hostname. --dry-run lists matches without deleting. Refuses while a"
                  echo "Vultr instance labeled nixos-server-ephemeral exists, unless --force is given."
                  exit 0
                  ;;
                *)
                  echo "tailscale-prune-nixos-server: unknown argument: $arg" >&2
                  exit 2
                  ;;
              esac
            done

            api_base="''${TAILSCALE_API_BASE:-https://api.tailscale.com}"
            api_base="''${api_base%/}"
            vultr_api_base="''${VULTR_API_BASE:-https://api.vultr.com}"
            vultr_api_base="''${vultr_api_base%/}"
            device_name="''${TAILSCALE_DEVICE_NAME:-nixos-server-ephemeral}"
            id_file="''${TAILSCALE_OAUTH_CLIENT_ID_FILE:-/run/secrets/tailscale-oauth-client-id}"
            secret_file="''${TAILSCALE_OAUTH_CLIENT_SECRET_FILE:-/run/secrets/tailscale-oauth-client-secret}"
            vultr_key_file="''${VULTR_API_KEY_FILE:-${lib.escapeShellArg osConfig.sops.secrets.vultr-api-key.path}}"

            if [[ ! -s "$id_file" || ! -s "$secret_file" ]]; then
              echo "tailscale-prune-nixos-server: Tailscale OAuth credentials not readable ($id_file / $secret_file). Add tailscale-oauth-client-id and tailscale-oauth-client-secret to secrets/secrets.yaml with 'sops secrets/secrets.yaml', then switch this host; see docs/vultr-ephemeral-server.md." >&2
              exit 1
            fi

            work="$(mktemp -d)"
            trap 'rm -rf "$work"' EXIT

            # Guard, fail closed: a live Vultr instance with this label owns the
            # same-named tailnet device, and deleting that device would cut the
            # tailnet identity out from under a running host. Delete the Vultr
            # instance first; --force is for the known-dead case only.
            if [[ "$dry_run" == 0 && "$force" == 0 ]]; then
              if [[ ! -s "$vultr_key_file" ]]; then
                echo "tailscale-prune-nixos-server: Vultr API key not readable ($vultr_key_file); refusing to prune without knowing whether a live instance owns the device. Re-run with --force only if you have confirmed none exists." >&2
                exit 1
              fi
              {
                printf 'url = "%s/v2/instances"
      ' "$vultr_api_base"
                printf 'header = "Authorization: Bearer %s"
      ' "$(<"$vultr_key_file")"
              } > "$work/vultr-curlrc"
              if ! vultr_json="$(curl --config "$work/vultr-curlrc" --silent --show-error --fail --max-time 30)"; then
                rm -f "$work/vultr-curlrc"
                echo "tailscale-prune-nixos-server: could not list Vultr instances via $vultr_api_base; refusing to prune without knowing whether a live instance owns the device. Re-run with --force only if you have confirmed none exists." >&2
                exit 1
              fi
              rm -f "$work/vultr-curlrc"
              if printf '%s' "$vultr_json" | jq -e --arg n "$device_name" '.instances[]? | select(.label == $n)' >/dev/null; then
                echo "tailscale-prune-nixos-server: a Vultr instance labeled $device_name exists. Delete it first (vultr-cli instance delete <id>), then prune its leftover tailnet device, then create the replacement." >&2
                exit 1
              fi
            fi

            # 1. Client-credentials grant: exchange the OAuth client for a
            # one-hour access token, exactly as tailscale-join does on the server.
            {
              printf 'url = "%s"\n' "$api_base/api/v2/oauth/token"
              printf 'data-urlencode = "client_id=%s"\n' "$(<"$id_file")"
              printf 'data-urlencode = "client_secret=%s"\n' "$(<"$secret_file")"
              printf 'data-urlencode = "grant_type=client_credentials"\n'
            } > "$work/token-curlrc"
            response="$(curl --config "$work/token-curlrc" --silent --show-error --fail)"
            rm -f "$work/token-curlrc"

            token="$(printf '%s' "$response" | jq -r '.access_token // empty')"
            if [[ -z "$token" ]]; then
              echo "tailscale-prune-nixos-server: the Tailscale OAuth token endpoint returned no access token." >&2
              exit 1
            fi

            list_devices() {
              {
                printf 'url = "%s"\n' "$api_base/api/v2/tailnet/-/devices"
                printf 'header = "Authorization: Bearer %s"\n' "$token"
              } > "$work/devices-curlrc"
              curl --config "$work/devices-curlrc" --silent --show-error --fail
              rm -f "$work/devices-curlrc"
            }

            devices="$(list_devices)"
            matches="$(printf '%s' "$devices" | jq -c --arg n "$device_name" '[.devices[] | select((.hostname // "") == $n or (((.name // "") | startswith($n + "."))))]')"

            # Only ever delete the ephemeral leftovers this script exists for. A
            # same-named non-ephemeral device is a different, deliberate machine;
            # refuse (and delete nothing) rather than guess.
            non_ephemeral="$(printf '%s' "$matches" | jq -r '.[] | select(.isEphemeral != true) | .id')"
            if [[ -n "$non_ephemeral" ]]; then
              echo "tailscale-prune-nixos-server: device(s) named $device_name exist but are not ephemeral (id: $non_ephemeral); refusing to delete anything. Investigate by hand." >&2
              exit 1
            fi

            # Suffixed leftovers (nixos-server-1, ...) do not block the exact name,
            # so they are reported, not deleted: they are outside the create-time
            # contract and may still be telling a story worth keeping.
            printf '%s' "$devices" | jq -r --arg n "$device_name" '.devices[] | select(((.hostname // "") | startswith($n + "-"))) | "tailscale-prune-nixos-server: warning: suffixed device \(.hostname) (id \(.id)) also exists; left untouched"' || true

            mapfile -t ids < <(printf '%s' "$matches" | jq -r '.[].id')

            if [[ "''${#ids[@]}" == 0 ]]; then
              echo "tailscale-prune-nixos-server: no ephemeral device named $device_name; nothing to prune."
              exit 0
            fi

            for id in "''${ids[@]}"; do
              if [[ "$dry_run" == 1 ]]; then
                echo "tailscale-prune-nixos-server: dry-run: would delete device $id ($device_name)."
                continue
              fi
              {
                printf 'url = "%s"\n' "$api_base/api/v2/device/$id"
                printf 'request = "DELETE"\n'
                printf 'header = "Authorization: Bearer %s"\n' "$token"
              } > "$work/delete-curlrc"
              http_code="$(curl --config "$work/delete-curlrc" --silent --show-error -o "$work/delete-response" -w '%{http_code}')"
              rm -f "$work/delete-curlrc"
              case "$http_code" in
                200|204) echo "tailscale-prune-nixos-server: deleted device $id ($device_name)." ;;
                *)
                  echo "tailscale-prune-nixos-server: DELETE device $id failed with HTTP $http_code: $(cat "$work/delete-response")" >&2
                  exit 1
                  ;;
              esac
            done

            if [[ "$dry_run" == 1 ]]; then
              exit 0
            fi

            # Prove the name is free before anyone creates the replacement server:
            # a create that races a still-registered device is exactly the
            # nixos-server-1 failure this script exists to prevent.
            remaining="$(list_devices | jq --arg n "$device_name" '[.devices[] | select((.hostname // "") == $n or (((.name // "") | startswith($n + "."))))] | length')"
            if [[ "$remaining" != 0 ]]; then
              echo "tailscale-prune-nixos-server: $remaining device(s) named $device_name still exist after deletion; do not create the server yet." >&2
              exit 1
            fi
            echo "tailscale-prune-nixos-server: no device named $device_name remains; safe to create the replacement server."
    '';
  };

  # Generic off-stream launcher for any other audio player (e.g. `private-audio mpv ...`).
  privateAudio = pkgs.writeShellApplication {
    name = "private-audio";
    text = ''
      if [ "$#" -eq 0 ]; then
        echo "usage: private-audio <command> [args...]" >&2
        exit 2
      fi
      export PULSE_SINK="private_music"
      export PULSE_PROP_OVERRIDE='media.role="music"'
      export PIPEWIRE_PROPS='{ media.role = "Music" }'
      exec "$@"
    '';
  };

  # Quick pre-stream check: confirms the PipeWire private_music bus has no path
  # into stream_mix and that OBS DesktopAudioDevice1 is pinned to stream_mix.monitor.
  streamAudioCheck = pkgs.writeShellApplication {
    name = "stream-audio-check";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.gawk
      pkgs.gnugrep
      pkgs.jq
      pkgs.pipewire
    ];
    text = ''
      status=0
      links="$(pw-link -l 2>/dev/null || true)"
      if ! printf '%s\n' "$links" | grep -q '^stream_mix'; then
        echo "FAIL: PipeWire node 'stream_mix' not found (have you switched/restarted pipewire?)"
        status=1
      fi
      if ! printf '%s\n' "$links" | grep -q '^private_music'; then
        echo "FAIL: PipeWire node 'private_music' not found"
        status=1
      fi
      if printf '%s\n' "$links" | awk '/^private_music/{p=1; next} /^[^ ]/{p=0} p && /stream_mix/{found=1} END{exit !found}'; then
        echo "FAIL: private_music is linked into stream_mix!"
        status=1
      else
        echo "OK: private_music has no link into stream_mix"
      fi

      obs_dir="$HOME/.config/obs-studio/basic/scenes"
      if [ -d "$obs_dir" ]; then
        for scene in "$obs_dir"/*.json; do
          [ -f "$scene" ] || continue
          dev="$(jq -r '.DesktopAudioDevice1.settings.device_id // "none"' "$scene" 2>/dev/null || echo "unknown")"
          if [ "$dev" = "stream_mix.monitor" ]; then
            echo "OK: $(basename "$scene") DesktopAudioDevice1 = $dev"
          else
            echo "WARN: $(basename "$scene") DesktopAudioDevice1 = $dev (expected stream_mix.monitor)"
            status=1
          fi
        done
      fi
      exit "$status"
    '';
  };
in
{

  programs.voxtype.package = (import ../home/voxtype-package.nix { inherit pkgs inputs; }).vulkan;

  home = {
    # android-studio is not here: it is 3.5 GB plus a 470 MB JDK 17 that
    # nothing else in this closure wants, for a tool used a few times a year.
    # `nix shell nixpkgs#android-studio` when it is actually needed.
    packages = with pkgs; [
      # SigmaShake's desktop app and CLI stay packaged
      # (pkgs/sigmashake-desktop.nix, pkgs/ssg.nix) but are not on PATH:
      # dsh's built-in sandbox is the working boundary now. Re-add either here
      # to use it.
      # Launches the vendor AppImage kept at ~/Downloads (pkgs/polariumcode).
      polariumcode
      # Hetzner Cloud CLI wrapper (persistent nixos-server management).
      hcloudWithToken
      # On-demand Vultr provisioning for nixos-server-ephemeral via
      # nixos-anywhere (no snapshot; docs/vultr-ephemeral-server.md).
      vultrCliWithToken
      nixos-anywhere
      # Pre-create prune of the stale ephemeral tailnet device; OAuth client
      # and Vultr API key come from desktop/configuration/sops.nix.
      tailscalePruneNixosServer
      youtubeMusic
      privateAudio
      streamAudioCheck
      # Obsidian desktop app; opens the vault at ~/Documents/notes, synced
      # across devices via Self-hosted LiveSync at obsidian.codebam.ca.
      obsidian
    ];
  };

  xdg.desktopEntries.youtube-music = {
    name = "YouTube Music (Off-Stream)";
    comment = "Isolated Google Chrome YouTube Music routed to Private Music (Off-Stream)";
    exec = "${lib.getExe youtubeMusic} %U";
    icon = "google-chrome";
    terminal = false;
    categories = [
      "AudioVideo"
      "Audio"
      "Music"
    ];
    settings = {
      StartupWMClass = "youtube-music";
    };
  };

  wayland.windowManager.sway.config = {
    output = {
      "*" = {
        mode = "2560x1440@239.760Hz";
        adaptive_sync = "on";
        subpixel = "rgb";
        render_bit_depth = "8";
        hdr = "off";
        allow_tearing = "yes";
      };
      "DP-1" = {
        position = "0 0";
      };
      "DP-3" = {
        position = "2560 0";
      };
    };
    workspaceOutputAssign = [
      {
        workspace = "1";
        output = "DP-1";
      }
      {
        workspace = "10";
        output = "DP-3";
      }
    ];
    window.commands = [
      {
        # tearing enable for class "cs2" comes from home/sway.nix.
        command = "border none";
        criteria = {
          class = "cs2";
        };
      }
      {
        command = "max_render_time off";
        criteria = {
          class = "cs2";
        };
      }
      {
        command = "border none";
        criteria = {
          app_id = "cs2";
        };
      }
      {
        command = "floating disable";
        criteria = {
          app_id = "cs2";
        };
      }
      {
        command = "inhibit_idle focus";
        criteria = {
          app_id = "cs2";
        };
      }
    ];
  };

  services = {
    podman = {
      enable = true;
    };
  };

  systemd.user = {
    # The system-side counterpoint lives in desktop/configuration/auto-upgrade.nix.
    # OnStartupSec covers the marker that was already there when the user
    # manager started (the overnight-update case); OnUnitActiveSec keeps
    # checking while logged in.
    timers.nixos-reboot-required = {
      Unit = {
        Description = "Check for a NixOS kernel or firmware reboot marker";
      };
      Timer = {
        OnStartupSec = "30s";
        OnUnitActiveSec = "10min";
        AccuracySec = "1min";
      };
      Install = {
        WantedBy = [ "timers.target" ];
      };
    };

    services = {
      # Login only. Resume is handled by the openrgb-resume system unit in
      # desktop/configuration/systemd.nix -- there is no user-manager
      # suspend.target to bind to from here.
      openrgb-apply = {
        Unit = {
          Description = "Apply OpenRGB settings on login";
          After = [
            "default.target"
          ];
        };
        Service = {
          Type = "oneshot";
          ExecStart = "${lib.getExe pkgs.openrgb} -p default.orp";
        };
        Install = {
          WantedBy = [
            "default.target"
          ];
        };
      };

      nixos-reboot-required = {
        Unit = {
          Description = "Notify that a NixOS update is waiting for a reboot";
        };
        Service = {
          Type = "oneshot";
          ExecStart = lib.getExe rebootNotify;
        };
      };
    };
  };

  programs = {
    # Discord Phoenix (native client) with Sunbird for plugin support.
    nixcord = {
      enable = true;
      discord.phoenix = {
        enable = true;
        clientMod = "sunbird";
      };
    };

    git = {
      signing = {
        key = "AC4C7098B78816B359016684028552FAD33B7FFAA6A5235B7068019BAB5DEA1B";
      };
    };

    waybar.settings.mainBar = {
      modules-center = [
        "mpris"
      ];
      modules-right = [
        "pulseaudio"
        "pulseaudio#source"
        "network"
        "disk"
        "disk#games"
        "memory"
        "custom/amd_gpu"
        "temperature"
        "cpu"
        "custom/load"
        "clock"
      ];

      "pulseaudio#source" = {
        format = " {format_source} ";
        format-source = " 󰍬 {volume}% ";
        format-source-muted = " 󰍭 muted ";
        on-click = "${lib.getExe' pkgs.wireplumber "wpctl"} set-mute @DEFAULT_AUDIO_SOURCE@ toggle";
      };

      "mpris" = {
        format = " {player_icon} {dynamic} ";
        format-paused = " {status_icon} <i>{dynamic}</i> ";
        player-icons = {
          default = "▶";
        };
        status-icons = {
          paused = "⏸";
        };
        dynamic-order = [
          "title"
          "artist"
        ];
        dynamic-len = 25;
        on-click = "${lib.getExe pkgs.playerctl} play-pause";
        on-click-middle = "${lib.getExe pkgs.playerctl} previous";
        on-click-right = "${lib.getExe pkgs.playerctl} next";
        on-scroll-up = "${lib.getExe pkgs.playerctl} position 10+";
        on-scroll-down = "${lib.getExe pkgs.playerctl} position 10-";
      };

      "network" = {
        format = "󰈀 {ifname}";
        format-wifi = "󰤨 {essid} {signalStrength}%";
        format-ethernet = "󰈀 Wired";
        format-linked = "󰈀 {ifname} (No IP)";
        format-disconnected = "󰤭 Disconnected";
        format-disabled = "󰤭 Disabled";
        tooltip-format = "{ifname} via {gwaddr} 󰈀";
      };

      "disk#games" = {
        path = "/games";
        interval = 60;
        format = " 󰋊 /games: {free} ";
      };

      "memory" = {
        interval = 5;
        format = " 󰍛 {percentage}% ({used:0.1f}GiB) ";
      };

      "custom/amd_gpu" = {
        exec = lib.getExe (
          pkgs.writeShellApplication {
            name = "amd-gpu-status";
            runtimeInputs = [ pkgs.coreutils ];
            text = ''
              gpu=$(cat /sys/class/drm/card*/device/gpu_busy_percent 2>/dev/null | head -n1)
              vram_used=$(cat /sys/class/drm/card*/device/mem_info_vram_used 2>/dev/null | head -n1)
              vram_total=$(cat /sys/class/drm/card*/device/mem_info_vram_total 2>/dev/null | head -n1)
              if [ -n "$gpu" ] && [ -n "$vram_used" ] && [ -n "$vram_total" ] && [ "$vram_total" -gt 0 ]; then
                vram_pct=$(( vram_used * 100 / vram_total ))
                echo "󰢮 ''${gpu}% (''${vram_pct}%)"
              fi
            '';
          }
        );
        interval = 2;
        format = " {} ";
      };

      "temperature" = {
        critical-threshold = 80;
        format = " 󰔏 {temperatureC}°C ";
      };

    };
  };

  wayland.windowManager.sway.extraConfig = ''
    # Push to talk
    bindsym --whole-window button9 exec "${lib.getExe' pkgs.wireplumber "wpctl"} set-mute @DEFAULT_AUDIO_SOURCE@ 0"
    bindsym --whole-window --release button9 exec "${lib.getExe' pkgs.wireplumber "wpctl"} set-mute @DEFAULT_AUDIO_SOURCE@ 1"
    exec "${lib.getExe' pkgs.wireplumber "wpctl"} set-mute @DEFAULT_AUDIO_SOURCE@ 1"
  '';
}
