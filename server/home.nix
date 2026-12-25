# Headless home-manager profile for `nixos-server`. Paired with
# ../home/agents.nix and ../home/rewrite.nix in flake.nix so the coding agents,
# model catalogs, MCP servers, and skills stay single-sourced while all
# graphical/desktop apps, compositors, audio, and theming are excluded.
{
  config,
  lib,
  pkgs,
  osConfig,
  ...
}:
let
  kanbanBoardBootstrap = pkgs.writeShellScript "kanban-board-bootstrap" ''
    hermes_bin=$1
    workdir=$2
    rc=0
    output=$("$hermes_bin" kanban boards create viewport --name Viewport --default-workdir "$workdir" 2>&1) || rc=$?
    printf '%s\n' "$output"
    if [[ $rc -eq 0 ]]; then
      if [[ $output == *"already exists"* ]]; then
        echo "kanban-board-bootstrap: viewport board already exists"
      else
        echo "kanban-board-bootstrap: viewport board ensured"
      fi
      exit 0
    fi
    if [[ $output == *"already exists"* ]]; then
      echo "kanban-board-bootstrap: viewport board already exists (create exited $rc; benign)" >&2
      exit 0
    fi
    echo "kanban-board-bootstrap: FAILED to ensure the viewport board (hermes exited $rc)" >&2
    exit "$rc"
  '';
in
{
  # Boards are not declarative: Hermes keeps them in its own DB, so a fresh
  # ephemeral host has no `viewport` board and nothing can be sent to it.
  # Create it on boot. `boards create` on an existing board prints "already
  # exists" and exits 0, and the script also treats a duplicate-create error
  # carrying that phrase as benign -- that detection replaces the old blanket
  # `|| true`, which swallowed real failures (missing binary, unwritable DB)
  # under RemainAfterExit and left the board permanently absent. Any other
  # failure exits non-zero with the marker above, so the unit lands in
  # `systemctl --user --failed` instead; RemainAfterExit only holds on
  # success.
  #
  # Ordering: this is a user unit, so it can only order against other user
  # units. After=/Wants=hermes-gateway.service keeps it behind the agent
  # service that consumes the board (the gateway re-lists boards on every
  # dispatcher tick, so a board created just after it starts is picked up),
  # and that service only exists once home-manager activation has run
  # hermesAgentSetup and installed the gateway unit. The system-manager
  # side needs no edge from here: sops-install-secrets runs before
  # sysinit.target and home-manager-codebam.service runs before
  # systemd-user-sessions.service, while an After= naming those system
  # units from a user unit would silently no-op.
  systemd.user.services.kanban-board-bootstrap = {
    Unit = {
      Description = "Create the viewport Kanban board if missing";
      After = [ "hermes-gateway.service" ];
      Wants = [ "hermes-gateway.service" ];
    };
    Service = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = "${kanbanBoardBootstrap} ${config.services.hermes.hermesBin} ${config.home.homeDirectory}/Documents/git/Viewport";
    };
    Install.WantedBy = [ "default.target" ];
  };

  home = {
    username = "codebam";
    homeDirectory = "/home/codebam";
    stateVersion = "26.05";

    sessionPath = [
      "${config.home.homeDirectory}/.local/bin"
      "${config.home.homeDirectory}/.cargo/bin"
      "${config.home.homeDirectory}/.npm-global/bin"
      "${config.home.homeDirectory}/.kimi-code/bin"
    ];

    shell.enableShellIntegration = true;

    sessionVariables = {
      EDITOR = "hx";
    };

    # Home Manager links ~/.ssh/config into the store (root-owned, 0444) and
    # OpenSSH rejects a config it does not own ("Bad owner or permissions").
    # Forced so every switch replaces any leftover private copy with the fresh
    # link, then the activation below turns the link back into a 0600 file.
    file.".ssh/config".force = true;

    activation = {
      # Ensure ~/git exists before dsh-web.service chdirs into it.
      ensureGitDir = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        run ${pkgs.coreutils}/bin/install -d -m 0755 "$HOME/git"
      '';

      # Copy the generated ssh config out of the store so OpenSSH accepts it.
      sshConfigCopy = lib.hm.dag.entryAfter [ "linkGeneration" ] ''
        if [ -L "$HOME/.ssh/config" ]; then
          run ${pkgs.coreutils}/bin/install -m 0600 -T "$(readlink -f "$HOME/.ssh/config")" "$HOME/.ssh/config.hm-tmp"
          run ${pkgs.coreutils}/bin/mv -f "$HOME/.ssh/config.hm-tmp" "$HOME/.ssh/config"
        fi
      '';

      # Keep running tmux servers synced with store-path bindings after rebuilds.
      reloadTmux = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        if ${pkgs.tmux}/bin/tmux list-sessions > /dev/null 2>&1; then
          run ${pkgs.tmux}/bin/tmux source-file ${config.xdg.configHome}/tmux/tmux.conf || true
        fi
      '';
    };

    file.".gitignore".text = ''
      Session.vim
      .claude/
    '';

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

      agent-overview
      bat
      sequoia-sq
      sq-git-gpg
      # cloudflared intentionally absent: no tunnel on the ephemeral host.
      dust
      lazygit
      nil
      nixfmt
      nixd
      nodejs_latest
      pnpm
      rcm
      ripgrep
      jq
      xerj
      ripwire
      agent-browser
      playwright-mcp
      cf
      python3
    ];
  };

  xdg = {
    enable = true;
    # gh rewrites config.yml on most invocations; force keeps activation from failing.
    configFile = {
      "gh/config.yml".force = true;
      "sequoia/sq/config.toml".text = ''
        [encrypt]
        profile = "rfc9580"

        [key.generate]
        profile = "rfc9580"
        cipher-suite = "mldsa65-ed25519"
      '';
    };
  };

  programs = {
    # Included for headless browser automation (`agent-browser` / direct headless
    # runs); Playwright MCP ships its own Chromium farm alongside this.
    chromium = {
      enable = true;
      package = pkgs.chromium;
    };

    bash.enable = true;

    fish = {
      enable = true;
      functions.agent = {
        description = "Attach or create a detached-safe tmux session for this repo";
        body = ''
          set -l root (git rev-parse --show-toplevel 2>/dev/null)
          test -n "$root"; or set root $PWD
          set -l name agent-(basename $root)
          test (count $argv) -gt 0; and set name $name-(basename $argv[1])

          if set -q TMUX
            tmux has-session -t "=$name" 2>/dev/null
            or tmux new-session -d -s $name -c $root $argv
            tmux switch-client -t "=$name"
          else
            tmux new-session -A -s $name -c $root $argv
          end
        '';
      };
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
      # Do not clobber SSH_AUTH_SOCK with gpgconf: forwarded SSH agents should
      # keep working cleanly on a headless server without a YubiKey.
      extraConfig = ''
        $env.config = {
         show_banner: false,
        }
        # Never append /usr/bin/env: it is a file, not a directory, and a
        # non-directory PATH entry makes a child-process spawn that resolves a
        # missing command past it fail with ENOTDIR instead of ENOENT. That is
        # what turned `cf auth login`'s optional browser launch into a fatal
        # "spawn ENOTDIR" error on this host.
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
      # Pin default-shell so a direnv/nix-shell $SHELL never overrides nu.
      shell = lib.getExe pkgs.nushell;
      terminal = "tmux-256color";
      prefix = "C-a";
      mouse = true;
      keyMode = "vi";
      clock24 = true;
      # Same agent ergonomics as home/shell-common.nix, using OSC 52 clipboard
      # (`set-clipboard on` + plain copy-pipe-and-cancel) instead of wl-copy.
      extraConfig = ''
        set -ga terminal-overrides ",*256col*:Tc"
        bind-key C-a last-window
        bind-key a send-prefix
        bind-key b set status
        bind s split-window -v
        bind v split-window -h
        bind h select-pane -L
        bind j select-pane -D
        bind k select-pane -U
        bind l select-pane -R

        set -sg escape-time 100
        set-option -g status-interval 5
        set-option -g automatic-rename on
        set-option -g automatic-rename-format '#{b:pane_current_path}'

        set -g history-limit 100000
        set -g allow-passthrough on
        set -s set-clipboard on
        set -g focus-events on
        set -g extended-keys on
        set -g extended-keys-format csi-u

        bind -T copy-mode-vi v send-keys -X begin-selection
        bind -T copy-mode-vi C-v send-keys -X rectangle-toggle
        bind -T copy-mode-vi y send-keys -X copy-pipe-and-cancel
        bind -T copy-mode-vi Y send-keys -X copy-pipe-line-and-cancel
        bind -T copy-mode-vi Escape send-keys -X cancel
        bind -T copy-mode-vi MouseDragEnd1Pane send-keys -X copy-pipe-and-cancel

        set -g monitor-activity on
        set -g monitor-bell on
        set -g activity-action other
        set -g visual-activity off
        set -g pane-border-status off

        bind g display-popup -E -w 90% -h 90% "${pkgs.lazygit}/bin/lazygit"
        bind - display-popup -E -w 80% -h 70% "${config.programs.tmux.shell}"
        bind A display-popup -E -w 90% -h 50% "${pkgs.agent-overview}/bin/agent-overview --watch"

        bind S set-window-option synchronize-panes \; display "sync #{?pane_synchronized,on,off}"
        bind r respawn-pane -k
        bind C-l select-layout main-vertical
        set -g main-pane-width 60%
      '';
      plugins = with pkgs.tmuxPlugins; [
        {
          plugin = resurrect;
          extraConfig = ''
            set -g @resurrect-strategy-vim 'session'
            set -g @resurrect-strategy-nvim 'session'
            set -g @resurrect-capture-pane-contents 'on'
            set -g @resurrect-processes '"~vi->vi -S" "~hx" "~e"'
          '';
        }
        {
          plugin = continuum;
          extraConfig = ''
            set -g @continuum-restore 'on'
            set -g @continuum-save-interval '10'
          '';
        }
      ];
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
      # No YubiKey/Sequoia key material exists on this ephemeral host and
      # nothing is forwarded to it, so sq-git-gpg can never find a signer:
      # with signByDefault on, every commit a worker makes fails before it
      # is written. Signing is a desktop-host concern (home/programs.nix
      # enables it for the hosts that hold the key); here it is off, and
      # commit.gpgsign is written out explicitly so an inherited global
      # default cannot turn it back on. Workers pass `--no-verify`, which
      # skips hooks, not signing.
      signing.signByDefault = false;
      settings = {
        gpg.program = "${pkgs.sq-git-gpg}/bin/sq-git-gpg";
        # Same spelling home-manager itself uses for this key, so the two
        # definitions merge into one `commit.gpgSign` line instead of two
        # case-variant duplicates.
        commit.gpgSign = false;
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
          excludesfile = "~/.gitignore";
        };
        diff.colorMoved = "default";
        branch = {
          autosetupmerge = "always";
          autosetuprebase = "always";
        };
      };
    };

    gh = {
      enable = true;
      settings = {
        git_protocol = "ssh";
        prompt = "enabled";
        aliases = {
          co = "pr checkout";
        };
      };
    };

    # GitHub on this host has exactly one identity: the repo-scoped deploy key
    # sops mounts at /run/secrets/viewport-deploy-key (sops.nix). GitHub binds
    # a deploy key to one repository, so pushing anywhere else is refused at
    # the server -- unlike an account-wide operator key, which is what a
    # snapshot copied from a personal machine would carry.
    #
    # `IdentitiesOnly` is the load-bearing line: without it ssh also offers
    # ~/.ssh/id_* and the forwarded agent, so an operator key that leaks onto
    # this box (or into a snapshot) would still authenticate. With it, the
    # deploy key is the only credential git and gh can present for github.com.
    # `accept-new` pins the host key on first contact because a fresh ephemeral
    # image has no known_hosts and the alternative -- accepting anything --
    # would make the first fetch MITM-able.
    ssh = {
      enable = true;
      # The legacy `Host *` defaults would only restate OpenSSH's own, and the
      # module warns on every rebuild while they are on. This client has one
      # outbound identity and no old config to preserve.
      enableDefaultConfig = false;
      settings = {
        "github.com" = {
          HostName = "github.com";
          User = "git";
          IdentityFile = "/run/secrets/viewport-deploy-key";
          IdentitiesOnly = true;
          StrictHostKeyChecking = "accept-new";
        };
        "github-artery" = {
          HostName = "github.com";
          User = "git";
          IdentityFile = "/run/secrets/artery-deploy-key";
          IdentitiesOnly = true;
          StrictHostKeyChecking = "accept-new";
        };
        "github-vein" = {
          HostName = "github.com";
          User = "git";
          IdentityFile = "/run/secrets/vein-deploy-key";
          IdentitiesOnly = true;
          StrictHostKeyChecking = "accept-new";
        };
      };
    };

    helix = {
      enable = true;
      defaultEditor = true;
      languages = {
        language = [
          {
            name = "nix";
            auto-format = true;
            formatter.command = "${pkgs.nixfmt}/bin/nixfmt";
            language-servers = [ "nixd" ];
          }
        ];
        language-server.nixd = {
          command = "${pkgs.nixd}/bin/nixd";
          config.nixd = {
            nixpkgs.expr = "import (builtins.getFlake \"/etc/nixos\").inputs.nixpkgs { }";
            options.nixos.expr = "(builtins.getFlake \"/etc/nixos\").nixosConfigurations.${osConfig.networking.hostName}.options";
          };
        };
      };
      settings = {
        theme = lib.mkForce "default";
        editor = {
          lsp.display-inlay-hints = true;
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

    fastfetch = {
      enable = true;
      settings = {
        logo = {
          source = "nixos";
          padding.right = 1;
        };
        modules = [
          "title"
          "separator"
          "os"
          "host"
          "kernel"
          "uptime"
          "packages"
          "shell"
          "cpu"
          "memory"
          "disk"
          "colors"
        ];
      };
    };

    gpg = {
      enable = true;
      settings = {
        personal-digest-preferences = "SHA512";
        personal-cipher-preferences = "AES256";
        default-preference-list = "SHA512 SHA384 SHA256 AES256 AES192 AES CAMELLIA256 CAMELLIA192 CAMELLIA128 ZLIB BZIP2 ZIP Uncompressed";
        use-agent = true;
      };
    };
  };

  services.gpg-agent = {
    enable = true;
    # Keep SSH auth on the forwarded SSH agent rather than shadowing SSH_AUTH_SOCK.
    enableSshSupport = false;
    pinentry.package = pkgs.pinentry-tty;
  };

  # The antigravity remote-control daemon lives in ../home/agents.nix now,
  # shared with nixos-desktop behind the same hostname gate, so the unit text
  # is single-sourced across both hosts.

  systemd.user.services = {
    tmux = {
      Unit = {
        Description = "Tmux server";
      };
      Service = {
        Type = "oneshot";
        RemainAfterExit = true;
        Environment = [
          "TERM=xterm-256color"
          "COLORTERM=truecolor"
        ];
        ExecStart = "${pkgs.writeShellScript "tmux-server-start" ''
          sock=$1
          ${pkgs.coreutils}/bin/mkdir -p -m 0700 "$(${pkgs.coreutils}/bin/dirname "$sock")"
          if ${lib.getExe pkgs.tmux} -S "$sock" has-session -t default 2>/dev/null; then
            exit 0
          fi
          exec ${lib.getExe pkgs.tmux} -S "$sock" new-session -d -s default
        ''} /run/user/%U/tmux-%U/default";
        Restart = "on-failure";
      };
      Install.WantedBy = [ "default.target" ];
    };
  };
}
