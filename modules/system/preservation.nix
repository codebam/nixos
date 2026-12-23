_: {
  # SSH host keys (modules/services/default.nix: path =
  # "/persistent/etc/ssh/...") and the SOPS age key
  # (desktop/configuration/sops.nix: keyFile =
  # "/persistent/var/lib/sops-nix/key.txt") intentionally live directly
  # on the @persistent subvolume, not through this preservation module.
  # The cleanup-root wipe only replaces @root, so direct /persistent
  # paths survive every boot without a bind-mount entry.
  preservation = {
    enable = true;
    preserveAt."/persistent" = {
      commonMountOptions = [
        "x-gvfs-hide"
      ];
      files = [
        {
          file = "/etc/machine-id";
          inInitrd = true;
        }
        {
          file = "/var/lib/systemd/random-seed";
          how = "symlink";
          inInitrd = true;
          configureParent = true;
        }
      ];
      directories = [
        {
          directory = "/etc/NetworkManager/system-connections";
          mode = "0700";
        }
        {
          directory = "/etc/opt/ivpn";
        }
        # Media stack (/var/lib/transmission|lidarr|navidrome,
        # /var/lib/private/prowlarr), OpenRGB and acme are
        # Desktop-only and live in desktop/configuration/preservation.nix.
        "/var/lib/bluetooth"
        "/var/lib/iwd"
        "/var/lib/nixos"
        # Prevent userborn legacy uid-map import from re-running on every boot.
        "/var/lib/userborn"
        # The daily system.autoUpgrade timer is Persistent=true and stores its
        # last-trigger stamp here; the root wipe would otherwise make a boot
        # after the scheduled time forget the missed run until the next day.
        "/var/lib/systemd/timers"
        "/var/lib/systemd/timesync"
        # Root is wiped at boot, so without this every `flatpak install` --
        # runtimes, apps, and the flathub remote itself -- is undone by the
        # next reboot. The per-user half is under codebam below.
        "/var/lib/flatpak"
        "/var/lib/fwupd"
        "/var/lib/systemd/rfkill"
        {
          directory = "/var/lib/sbctl";
          mode = "0700";
        }
        "/var/lib/systemd/coredump"
        {
          directory = "/var/lib/tailscale";
          mode = "0700";
        }
        # Bounded by the journald cap (modules/system/journald.nix:
        # SystemMaxUse = 2G). Unmanaged files here are expected to stay
        # small; watch df on the @persistent subvolume.
        "/var/log"
        {
          directory = "/var/lib/colord";
          user = "colord";
          group = "colord";
          mode = "0700";
        }
      ];
      users = {
        root = {
          directories = [
            {
              directory = ".ssh";
              mode = "0700";
            }
          ];
        };
        codebam = {
          commonMountOptions = [
            "x-gvfs-hide"
          ];
          files = [
            ".claude.json"
            ".bash_history"
            # KConfig writes a temp file and renames it over the target to
            # save atomically. A file bind mount is a mount point, so that
            # rename fails with EBUSY and KConfig reports it as "Disk full?"
            # even with gigabytes free. KConfig resolves a symlink to its
            # canonical path, so the rename lands inside /persistent and the
            # link survives. Directories below stay bind mounts: renames
            # within a mounted directory are ordinary filesystem operations.
            {
              file = ".config/kwinoutputconfig.json";
              how = "symlink";
              createLinkTarget = true;
            }
            {
              file = ".config/kwalletrc";
              how = "symlink";
              createLinkTarget = true;
            }
            {
              file = ".config/kwalletmanagerrc";
              how = "symlink";
              createLinkTarget = true;
            }
            ".config/viewport/openai-auth.json"
          ];
          directories = [
            {
              directory = ".ssh";
              mode = "0700";
            }
            {
              directory = ".gnupg";
              mode = "0700";
            }
            {
              directory = ".local/share/sequoia";
              mode = "0700";
            }
            ".local/share/pgp.cert.d"
            {
              directory = ".config/sops";
              mode = "0700";
            }
            {
              directory = ".nixops";
              mode = "0700";
            }
            {
              directory = ".local/share/keyrings";
              mode = "0700";
            }
            "Downloads"
            "Music"
            "Pictures"
            "Documents"
            "Videos"
            "Games"
            # systemd user services
            ".config/systemd/user"
            ".local/share/direnv"
            ".local/share/fish"
            # OpenCode sessions, auth, snapshots, selected model, prompt
            # history, and mutable global plugin/config state.
            ".local/share/opencode"
            ".local/state/opencode"
            ".config/opencode"
            # The v2 desktop client's Electron userData (appData +
            # `ai.opencode.desktop`): drafts.sqlite, window geometry, app
            # settings, the staged CLI sidecar, and the shell's own
            # logs. The CLI paths above are shared with it; this directory
            # is desktop-only and a root wipe otherwise loses every draft
            # and the window layout.
            ".config/ai.opencode.desktop"
            # deepseek harness settings and plugins
            ".dsh"
            # Qwen Code settings, sessions, and Telegram channel state
            # (transcripts, CHANNEL.json memory): the always-on qwen-telegram
            # service (home/agents.nix) keeps the bot's conversations here,
            # and a root wipe would otherwise reset them every boot.
            #
            # Seeding hazard, learned adding this entry (2026-11-16): the
            # mount unit for a NEW entry starts at the end of the switch
            # that introduces it, after activation has already written into
            # the live root-side directory -- so the empty persistent side
            # mounts over real state and hides it (settings.json, sessions).
            # When preserving a directory that already holds live state,
            # copy that state to the persistent side first. Recovery view:
            # a non-recursive bind mount of / exposes the buried directory.
            ".qwen"
            # `wrangler login` OAuth token. The agentic-inbox email MCP
            # bridge (home/email-mcp.nix, registered in home/agents.nix)
            # reads it on every MCP start; without this a root wipe silently
            # logs the bridge out.
            {
              directory = ".config/.wrangler";
              mode = "0700";
            }
            # `cf auth login` OAuth token, refresh token, and any named auth
            # profile (config/default.json). Same hazard as the wrangler
            # session above: a root wipe drops the login and every managed
            # command answers unauthenticated until the next interactive
            # `cf auth login`.
            {
              directory = ".config/cloudflare";
              mode = "0700";
            }
            # Retired agent-memory knowledge graph JSONL: kept preserved so
            # `xerj-migrate-memory.service` can migrate each host's existing
            # memories into XERJ on first boot/switch after the cutover.
            ".local/share/agent-memory"
            # XERJ data directory (autoindexed corpora, shared `/_memory/*`
            # namespaces, second-brain graph, `/_facts`, and migration sentinel;
            # owned by `xerj.service` in home/agents.nix).
            ".local/share/xerj"
            # usplit timeline history (timelines.jsonl).
            ".local/share/usplit"
            # `flatpak --user install` and the app data those apps write.
            # The system-wide half is /var/lib/flatpak above.
            ".local/share/flatpak"
            {
              directory = ".var";
              mode = "0700";
            }
            {
              directory = ".steam";
              mode = "0700";
            }
            ".tmux"
            {
              directory = ".local/share/Steam";
              mode = "0700";
            }
            {
              directory = ".claude";
              mode = "0700";
            }
            ".config/claude"
            ".config/claude-code"
            ".gemini"
            ".kimi-code"
            ".librewolf"
            ".firedragon"
            ".local/state/wireplumber"
            ".local/state/mpv"
            ".config/mprisence"
            ".config/Antigravity"
            ".config/vesktop"
            ".config/equibop"
            ".config/Element"
            ".config/discord"
            ".config/discordcanary"
            ".config/discordptb"
            # Discord Phoenix native client profile + Sunbird settings.
            ".local/share/discord-phoenix"
            ".config/polariumcode"
            ".local/share/TelegramDesktop"
            ".local/share/zoxide"
            ".config/YouTube Music Desktop App"
            ".config/mnw"
            ".local/share/PrismLauncher"
            ".local/share/mnw"
            {
              directory = ".local/share/containers";
              mode = "0700";
            }
            # podman quadlets (e.g. flaresolverr.container) live here; without
            # this a root wipe drops the unit and rootless podman has no quadlet
            {
              directory = ".config/containers";
              mode = "0700";
            }
            ".config/OpenRGB"
            # obs-studio scenes, profiles and the plugin settings under
            # plugin_config; nothing in it is generated by the home-manager
            # module, so a root wipe loses every scene collection.
            ".config/obs-studio"
            # Obsidian's Electron userData (obsidian.json vault registry,
            # window/session prefs, cookies, Local Storage). The vault itself
            # lives under ~/Documents (preserved above, including its
            # vault-local .obsidian/ settings), but a root wipe would still
            # lose the vault registry and app prefs here.
            ".config/obsidian"
            ".config/heroic"
            ".config/nushell"
            ".config/qmk"
            ".cache/nix-index"
            {
              directory = ".config/github-copilot";
              mode = "0700";
            }
            # hermes-desktop CEF user-data (window-state, theme, preferences,
            # desktop-installation.json) from the retired Hermes install.
            # The rest of HERMES_HOME is preserved as .hermes in
            # desktop/configuration/preservation.nix.
            ".config/Hermes"
            {
              directory = ".config/gh";
              mode = "0700";
            }
            {
              directory = ".config/gcloud";
              mode = "0700";
            }
            ".local/share/steel"
            ".config/retroarch"
            {
              directory = ".config/chromium";
              mode = "0700";
            }
            ".config/mozilla"
            {
              directory = ".config/google-chrome";
              mode = "0700";
            }
            {
              directory = ".config/google-chrome-unstable";
              mode = "0700";
            }
            ".local/share/vkBasalt/shaders"
            {
              directory = ".local/share/kwalletd";
              mode = "0700";
            }
            ".local/share/uv"
            # systemd stores Persistent=true user timer stamps under $XDG_DATA_HOME/systemd/timers.
            ".local/share/systemd/timers"
            ".local/bin"
            # Shared GTK theme/font bridge across desktop, laptop, and Deck.
            ".config/gtk-3.0"
            ".config/gtk-4.0"
            # Calendar MCP OAuth state (registered on all HM hosts).
            {
              directory = ".config/google-calendar-mcp";
              mode = "0700";
            }
            # SigmaShake Desktop: license, prefs, daemon state. Not generated
            # by the flake; a root wipe would drop the login.
            ".sigmashake"
          ];
        };
      };
    };
  };

  systemd.tmpfiles.settings.preservation = {
    "/home/codebam/Videos/Anime".d = {
      user = "codebam";
      group = "users";
      mode = "0755";
    };
    # Only Pictures itself is preserved; grim writes into this subdirectory and
    # fails silently if it is missing after a root wipe.
    "/home/codebam/Pictures/Screenshots".d = {
      user = "codebam";
      group = "users";
      mode = "0755";
    };
  };

  # /etc/machine-id is a bind mount from /persistent (above), so there is no
  # transient ID to commit; suppress the unit per Preservation's bind-mount
  # guidance (the former ConditionPathIsMountPoint on the bind source could
  # never fire).
  systemd.suppressedSystemUnits = [ "systemd-machine-id-commit.service" ];
}
