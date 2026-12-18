# Portable graphical home-manager profile for `nixos-usb`. Reuses Viewport and
# Waybar configs from ../home while staying lean enough for a 32 GiB flash
# drive (single ungoogled-chromium engine, stock Sway, no gaming/AI/desktop bloat).
{
  config,
  lib,
  pkgs,
  ...
}:
let
  swaymsg = "${config.wayland.windowManager.sway.package}/bin/swaymsg";
  swaylock = lib.getExe pkgs.swaylock;
in
{
  imports = [
    ../home/terminal.nix
    ../home/viewport.nix
    ../home/waybar.nix
  ];

  stylix = {
    enable = true;
    autoEnable = false;
    targets = {
      ghostty.enable = true;
      swaylock.enable = true;
      tmux.enable = true;
      gtk.enable = false;
      qt.enable = false;
      sway.enable = false;
      fish.enable = false;
    };
    opacity.terminal = 0.75;
    fonts.sizes = {
      desktop = 14;
      terminal = 14;
    };
  };

  home = {
    username = "codebam";
    homeDirectory = "/home/codebam";
    stateVersion = "26.05";

    sessionPath = [
      "${config.home.homeDirectory}/.local/bin"
    ];

    shell.enableShellIntegration = true;
    pointerCursor.enable = true;

    # Deliberately omit WLR_RENDERER=vulkan so Sway/Viewport fall back cleanly
    # to GLES2/llvmpipe on arbitrary host GPUs or VMs without Vulkan.
    sessionVariables = {
      EDITOR = "hx";
      NIXOS_OZONE_WL = "1";
      GTK_USE_PORTAL = "1";
      _JAVA_AWT_WM_NONREPARENTING = "1";
    };

    packages = with pkgs; [
      (writeShellApplication {
        name = "vim";
        runtimeInputs = [ helix ];
        text = ''hx "$@"'';
      })
      (writeShellApplication {
        name = "hxg";
        runtimeInputs = [
          ripgrep
          helix
          findutils
        ];
        text = ''
          set -euo pipefail
          if [[ $# -eq 0 ]]; then
            echo "Usage: $(basename "$0") <pattern>"
            echo "Searches for a pattern and opens ALL matches in Helix."
            exit 1
          fi
          rg --vimgrep "$1" | cut -d ':' -f 1-3 | xargs --no-run-if-empty hx
        '';
      })
      (writeShellApplication {
        name = "trace";
        runtimeInputs = [ curl ];
        text = "curl https://www.cloudflare.com/cdn-cgi/trace";
      })
      (writeShellApplication {
        name = "sretry";
        runtimeInputs = [ coreutils ];
        text = ''until "$@"; do sleep 1; done'';
      })
      (writeShellApplication {
        name = "spaste";
        runtimeInputs = [ curl ];
        text = "curl -X POST --data-binary @- https://paste.codebam.ca";
      })

      bat
      dust
      grim
      imv
      jq
      lazygit
      nixfmt
      ripgrep
      sequoia-sq
      slurp
      sq-git-gpg
      wmenu
    ];
  };

  xdg = {
    enable = true;
    configFile."gh/config.yml".force = true;
  };

  wayland.windowManager.sway =
    let
      modifier = "Mod4";
    in
    {
      enable = true;
      package = pkgs.sway;
      systemd.enable = true;
      wrapperFeatures.gtk = true;
      xwayland = true;
      config = {
        inherit modifier;
        terminal = lib.getExe config.defaultTerminal;
        menu = "${pkgs.wmenu}/bin/wmenu-run -f \"JetBrainsMono Nerd Font 11\" -i -N 000000 -n cdd6f4 -M 000000 -m 89b4fa -S 89b4fa -s 000000";
        colors = {
          background = "#000000";
          focused = {
            border = "#89b4fa";
            background = "#000000";
            text = "#cdd6f4";
            indicator = "#f5e0dc";
            childBorder = "#89b4fa";
          };
          focusedInactive = {
            border = "#11111b";
            background = "#000000";
            text = "#a6adc8";
            indicator = "#11111b";
            childBorder = "#11111b";
          };
          unfocused = {
            border = "#000000";
            background = "#000000";
            text = "#585b70";
            indicator = "#000000";
            childBorder = "#000000";
          };
          urgent = {
            border = "#f38ba8";
            background = "#000000";
            text = "#f38ba8";
            indicator = "#f38ba8";
            childBorder = "#f38ba8";
          };
        };
        input."*" = {
          events = "enabled";
          tap = "enabled";
          natural_scroll = "enabled";
          dwt = "enabled";
        };
        bars = [
          {
            command = "${pkgs.waybar}/bin/waybar";
            mode = "hide";
            hiddenState = "hide";
            position = "top";
            extraConfig = "modifier Mod4";
          }
        ];
        window = {
          titlebar = false;
          border = 1;
          hideEdgeBorders = "smart";
        };
        floating = {
          titlebar = false;
          border = 1;
        };
        gaps = {
          inner = 15;
          smartGaps = true;
        };
        focus = {
          followMouse = false;
          wrapping = "no";
        };
        workspaceAutoBackAndForth = true;
        defaultWorkspace = "workspace number 1";
        keybindings = lib.mkOptionDefault {
          "${modifier}+p" = "exec ${swaylock}";
          "${modifier}+n" = "exec '${swaymsg} \"bar mode toggle\"'";
          "${modifier}+shift+x" = "exec ${(pkgs.writeShellScript "usb-screenshot" ''
            set -euo pipefail
            shots="$HOME/Pictures/Screenshots"
            mkdir -p "$shots"
            out="$shots/screenshot-$(date +%Y%m%d%H%M%S).png"
            ${pkgs.grim}/bin/grim "$out"
            ${pkgs.wl-clipboard}/bin/wl-copy --type image/png < "$out"
          '')}";
          "${modifier}+x" = "exec ${(pkgs.writeShellScript "usb-screenshot-select" ''
            set -euo pipefail
            shots="$HOME/Pictures/Screenshots"
            mkdir -p "$shots"
            region=$(${pkgs.slurp}/bin/slurp) || exit 0
            [ -n "$region" ] || exit 0
            out="$shots/screenshot-$(date +%Y%m%d%H%M%S).png"
            ${pkgs.grim}/bin/grim -g "$region" "$out"
            ${pkgs.wl-clipboard}/bin/wl-copy --type image/png < "$out"
          '')}";
          "XF86AudioRaiseVolume" = "exec ${pkgs.wireplumber}/bin/wpctl set-volume @DEFAULT_AUDIO_SINK@ 5%+";
          "XF86AudioLowerVolume" = "exec ${pkgs.wireplumber}/bin/wpctl set-volume @DEFAULT_AUDIO_SINK@ 5%-";
          "XF86AudioMute" = "exec ${pkgs.wireplumber}/bin/wpctl set-mute @DEFAULT_AUDIO_SINK@ toggle";
          "XF86AudioMicMute" = "exec ${pkgs.wireplumber}/bin/wpctl set-mute @DEFAULT_AUDIO_SOURCE@ toggle";
          "XF86MonBrightnessUp" = "exec ${pkgs.brightnessctl}/bin/brightnessctl set +5%";
          "XF86MonBrightnessDown" = "exec ${pkgs.brightnessctl}/bin/brightnessctl set 5%-";
          "${modifier}+i" = "inhibit_idle toggle";
          "${modifier}+Shift+e" = "exec ${pkgs.wlogout}/bin/wlogout -b 2";
        };
      };
      extraConfig = ''
        mouse_warping none
      '';
    };

  programs = {
    chromium = {
      enable = true;
      package = pkgs.ungoogled-chromium;
    };

    ghostty = {
      enable = true;
      enableFishIntegration = true;
      settings = {
        cursor-style = "block";
        shell-integration-features = "no-cursor";
        cursor-style-blink = false;
        window-padding-x = 0;
        window-padding-y = 0;
        app-notifications = "no-clipboard-copy";
      };
    };

    waybar = {
      enable = true;
      systemd.enable = false;
      style = ''
        * {
          border: none;
          border-radius: 0;
          font-family: "JetBrainsMono Nerd Font", "JetBrains Mono", monospace;
          font-size: 13px;
          font-weight: bold;
          min-height: 0;
        }
        window#waybar {
          background-color: rgba(17, 17, 27, 0.85);
          color: #cdd6f4;
        }
        #workspaces button {
          padding: 2px 10px;
          color: #a6adc8;
        }
        #workspaces button.focused {
          background-color: #89b4fa;
          color: #11111b;
        }
        #pulseaudio, #disk, #memory, #cpu, #custom-load, #clock, #battery {
          padding: 3px 10px;
        }
      '';
    };

    swaylock.enable = true;

    wlogout = {
      enable = true;
      layout = [
        {
          label = "lock";
          action = swaylock;
          text = "Lock";
          keybind = "l";
        }
        {
          label = "logout";
          action = "${swaymsg} exit";
          text = "Exit";
          keybind = "e";
        }
        {
          label = "shutdown";
          action = "systemctl poweroff";
          text = "Shutdown";
          keybind = "s";
        }
        {
          label = "suspend";
          action = "systemctl suspend";
          text = "Suspend";
          keybind = "u";
        }
        {
          label = "reboot";
          action = "systemctl reboot";
          text = "Reboot";
          keybind = "r";
        }
      ];
    };

    bash.enable = true;
    fish = {
      enable = true;
      interactiveShellInit = ''
        set fish_greeting ""
      '';
    };

    carapace = {
      enable = true;
      enableNushellIntegration = true;
    };

    zoxide = {
      enable = true;
      enableBashIntegration = true;
      enableFishIntegration = true;
      enableNushellIntegration = true;
    };

    direnv = {
      enable = true;
      enableBashIntegration = true;
      nix-direnv.enable = true;
    };

    nushell = {
      enable = true;
      loadSessionVariables = true;
      extraConfig = ''
        $env.config = {
          show_banner: false,
        }
        $env.PATH = ($env.PATH |
          split row (char esep) |
          prepend ${config.home.homeDirectory}/.local/bin
        )
      '';
    };

    starship = {
      enable = true;
      enableBashIntegration = true;
      enableFishIntegration = true;
      enableNushellIntegration = true;
      settings = {
        add_newline = false;
        git_metrics.disabled = false;
        gcloud.disabled = true;
        scan_timeout = 10;
        status = {
          disabled = false;
          format = "exited with code [$status](bold red) ";
        };
        character = {
          success_symbol = "\\$(bold green)";
          error_symbol = "[\\$](bold red)";
        };
      };
    };

    tmux = {
      enable = true;
      shell = lib.getExe pkgs.nushell;
      terminal = "tmux-256color";
      prefix = "C-a";
      mouse = true;
      keyMode = "vi";
      clock24 = true;
      extraConfig = ''
        set -ga terminal-overrides ",*256col*:Tc"
        bind-key C-a last-window
        bind-key a send-prefix
        bind s split-window -v
        bind v split-window -h
        bind h select-pane -L
        bind j select-pane -D
        bind k select-pane -U
        bind l select-pane -R
        set -sg escape-time 100
        set -g history-limit 100000
        set -g allow-passthrough on
        set -s set-clipboard on
        set -g focus-events on
        bind -T copy-mode-vi v send-keys -X begin-selection
        bind -T copy-mode-vi y send-keys -X copy-pipe-and-cancel '${pkgs.wl-clipboard}/bin/wl-copy'
        bind g display-popup -E -w 90% -h 90% "${pkgs.lazygit}/bin/lazygit"
      '';
    };

    fd = {
      enable = true;
      hidden = true;
      ignores = [
        ".git/"
        "*.bak"
      ];
    };

    git = {
      enable = true;
      settings = {
        gpg.program = "${pkgs.sq-git-gpg}/bin/sq-git-gpg";
        user = {
          email = "sean@seanbehan.ca";
          name = "Sean Behan";
        };
        pull.rebase = true;
        push = {
          default = "simple";
          autoSetupRemote = true;
        };
        init.defaultBranch = "main";
        core = {
          editor = "hx";
          autocrlf = "input";
        };
        diff.colorMoved = "default";
      };
    };

    gh = {
      enable = true;
      settings = {
        git_protocol = "ssh";
        prompt = "enabled";
      };
    };

    helix = {
      enable = true;
      defaultEditor = true;
      languages.language = [
        {
          name = "nix";
          auto-format = true;
          formatter.command = "${pkgs.nixfmt}/bin/nixfmt";
        }
      ];
      settings = {
        theme = lib.mkForce "default";
        editor = {
          end-of-line-diagnostics = "hint";
          inline-diagnostics.cursor-line = "warning";
          bufferline = "multiple";
        };
        keys.normal = {
          X = "select_line_above";
          x = "select_line_below";
        };
      };
    };

    fastfetch.enable = true;

    gpg = {
      enable = true;
      scdaemonSettings.disable-ccid = true;
      settings = {
        personal-digest-preferences = "SHA512";
        personal-cipher-preferences = "AES256";
        use-agent = true;
      };
    };
  };

  services = {
    swayidle = {
      enable = true;
      systemdTargets = [ "sway-session.target" ];
      timeouts = [
        {
          timeout = 180;
          command = "${swaylock} -f";
        }
        {
          timeout = 240;
          command = "${swaymsg} 'output * power off'";
          resumeCommand = "${swaymsg} 'output * power on'";
        }
      ];
      events = {
        before-sleep = "${swaylock} -f; ${swaymsg} 'output * power off'";
        after-resume = "${swaymsg} 'output * power on'";
      };
    };

    wl-clip-persist = {
      enable = true;
      clipboardType = "both";
    };

    gpg-agent = {
      enable = true;
      enableSshSupport = true;
      pinentry.package = pkgs.pinentry-auto.override { terminal = config.defaultTerminal; };
    };
  };

  systemd.user.services.swayidle.Unit.ConditionEnvironment = lib.mkForce "SWAYSOCK";
  # Keep wl-clip-persist retrying (2s apart, no start-limit) when the Wayland
  # socket is briefly absent while the compositor restarts.
  systemd.user.services.wl-clip-persist = {
    Unit.StartLimitIntervalSec = "0";
    Service.RestartSec = "2s";
  };
}
