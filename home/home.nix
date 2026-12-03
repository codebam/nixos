{
  pkgs,
  config,
  ...
}:

let
  # Pinned to commits, not branch names. With a branch name the hash is the only
  # thing holding the content still, so the first upstream push turns every
  # fresh build into a hash mismatch -- which is exactly what had happened to
  # reshade-shaders' `slim` branch, so this also un-breaks uncached builds.
  sweetfx-src = pkgs.fetchFromGitHub {
    owner = "CeeJayDK";
    repo = "SweetFX";
    rev = "16d1a42247cb5baaf660120ee35c9a33bb94649c";
    hash = "sha256-h7nqn4aQHomrI/NG0Oj2R9bBT8VfzRGVSZ/CSi/Ishs=";
  };
  reshade-headers = pkgs.fetchFromGitHub {
    owner = "crosire";
    repo = "reshade-shaders";
    rev = "6db142b4b1a05c764222e5b0bd9a644b7ccfe1dc";
    hash = "sha256-WqT4eU8ZlGwKEgUEGlivz+35GprKX4goBeLnp9D5lTY=";
  };
  reshade-shaders = pkgs.symlinkJoin {
    name = "reshade-shaders";
    paths = [
      "${sweetfx-src}/Shaders"
      "${reshade-headers}/Shaders"
    ];
  };

  # Shared by Claude Code's skill root (`~/.claude/skills`) and dsh's
  # (`~/.dsh/skills`). Both take the same `<name>/SKILL.md` bundle shape, and
  # dsh does NOT scan `.claude/skills` -- its provider reads
  # `<repo>/.dsh/skills`, `<repo>/.agents/skills`, `~/.dsh/skills`, then
  # `~/.agents/skills` -- so the same body is written to both roots rather
  # than copied, which is what keeps them from drifting.
  searxngSkill = ''
    ---
    name: searxng
    description: Use when searching the web from this host. Query the local loopback SearXNG JSON API.
    ---

    Local SearXNG listens on `http://127.0.0.1:8081` (also `$SEARXNG_URL`).
    Loopback only, JSON enabled.

    ```bash
    curl -sS --max-time 20 \
      -G http://127.0.0.1:8081/search \
      --data-urlencode "q=QUERY" \
      --data-urlencode "format=json" \
      | jq -r '.results[:8][] | [.title, .url] | @tsv'
    ```

    Then fetch the one or two URLs that answer the question. `format=json`
    is required. If curl fails, `systemctl status searx` — do not fall
    through to a public instance.
  '';
  # Rotate the OLED wallpaper pool on the compositor's control socket; the
  # reasoning (why the frames are dark, sparse and rotate) is in
  # wallpapers/oled/README.md. The script and the pool are both wired in from
  # the checkout, so the command works from any directory -- which also means a
  # re-baked pool needs a rebuild before it reaches this copy. While iterating on
  # wallpapers, `--pool /persistent/etc/nixos/wallpapers/oled/pool` reads the
  # checkout instead.
  #
  # `viewport` is not a runtimeInput on purpose: what has to answer is the
  # running compositor's own msg client, which the system profile puts on PATH.
  # Pinning one here would be a second build of the thing being talked to.
  oled-cycle = pkgs.writeShellApplication {
    name = "oled-cycle";
    runtimeInputs = [ pkgs.python3 ];
    text = ''
      exec python3 ${../wallpapers/oled/oled-cycle} --pool ${../wallpapers/oled/pool} "$@"
    '';
  };

  # Personal quantum Universe Splitter CLI (pkgs/usplit.nix). Loads
  # QUFLIP_API_KEY from the sops-nix secret at runtime when unset, so the token
  # never enters the store and hosts without sops still evaluate cleanly.
  usplit-wrapped = pkgs.writeShellApplication {
    name = "usplit";
    text = ''
      if [ -z "''${QUFLIP_API_KEY:-}" ] && [ -r /run/secrets/quflip-api-key ]; then
        QUFLIP_API_KEY="$(< /run/secrets/quflip-api-key)"
        export QUFLIP_API_KEY
      fi
      exec ${pkgs.usplit}/bin/usplit "$@"
    '';
  };
in
{
  home = {
    username = "codebam";
    homeDirectory = "/home/codebam";

    sessionPath = [
      "${config.home.homeDirectory}/.local/bin"
      "${config.home.homeDirectory}/.cargo/bin"
      "${config.home.homeDirectory}/.npm-global/bin"
      "${config.home.homeDirectory}/.kimi-code/bin"
    ];

    shell = {
      enableShellIntegration = true;
    };

    pointerCursor.enable = true;

    sessionVariables = {
      EDITOR = "hx";
      NIXOS_OZONE_WL = "1";
      WLR_RENDERER = "vulkan";
      GTK_USE_PORTAL = "1";
      SEARXNG_API_URL = "http://127.0.0.1:8081";
      SEARXNG_URL = "http://127.0.0.1:8081";
      _JAVA_AWT_WM_NONREPARENTING = "1";
    };

    packages = with pkgs; [
      sequoia-sq
      sq-git-gpg
      (pkgs.writeShellApplication {
        name = "vim";
        runtimeInputs = [ pkgs.helix ];
        text = ''hx "$@"'';
      })
      (pkgs.writeShellApplication {
        name = "hxg";
        runtimeInputs = [
          pkgs.ripgrep
          pkgs.helix
          pkgs.findutils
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
        name = "sway-kill-parent-fzf";
        runtimeInputs = [
          pkgs.jq
          pkgs.fzf
          pkgs.procps
          pkgs.coreutils
        ];
        text = ''
          set -euo pipefail
          WINDOW_LIST=$(${config.wayland.windowManager.sway.package}/bin/swaymsg -t get_tree | jq -r '.. | select(.pid? and .name) | "\(.pid) | \(.app_id // .window_properties.class // .name)"')
          if [ -z "$WINDOW_LIST" ]; then
            echo "No selectable windows found." >&2
            exit 0
          fi
          CHOSEN_WINDOW=$(echo "$WINDOW_LIST" | fzf --prompt="Kill Parent Of> " --height=40% --layout=reverse --border)
          if [ -z "$CHOSEN_WINDOW" ]; then
              echo "Operation cancelled."
              exit 0
          fi
          PID=$(echo "$CHOSEN_WINDOW" | cut -d'|' -f1 | tr -d ' ')
          # Not PPID: bash marks that one readonly, so assigning to it aborts the
          # script under `set -e` before anything is killed.
          parent_pid=$(ps -o ppid= -p "$PID" | tr -d ' ' || true)
          if [ -z "$parent_pid" ]; then
              echo "Error: Could not find parent process for PID $PID." >&2
              exit 1
          fi
          kill "$parent_pid"
          echo "Sent kill signal to parent process with PID $parent_pid."
        '';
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

      # Rotates the wallpaper pool in wallpapers/oled/ (see its README); the
      # frames are dark, and rotating them is what keeps any one region of an
      # OLED from holding the light for hours.
      oled-cycle
      usplit-wrapped

      # Bound to a tmux popup in home/shell-common.nix by store path; on PATH
      # as well, since the same table is worth having in a plain shell.
      agent-overview
      bat
      cloudflared
      dust
      # Bound to a tmux popup in home/shell-common.nix by store path;
      # on PATH as well so it is usable outside tmux.
      lazygit
      nvtop
      grim
      nil
      nixfmt
      nixd
      nodejs_latest
      # `dsh plugin` forwards to pnpm in the profile directory, so the
      # package manager has to be on PATH for plugin installs.
      pnpm
      pwvucontrol
      playerctl
      rcm
      ripgrep
      slurp
      jq
      weechat
      # Agent-facing hybrid workspace search (provides the `zg` command).
      zvec-grep
      # Deterministic codebase maps for agents (provides the `ripwire` CLI,
      # used directly and as an MCP server by home/agents.nix).
      ripwire
      # Headless browser automation CLI for agents. home/agents.nix installs
      # the package's own version-matched SKILL.md discovery stub under dsh,
      # opencode, and pi and puts the Nix-specific no-install rules in their
      # instruction files.
      agent-browser
      # Microsoft's Playwright MCP server, registered by home/agents.nix in
      # every harness. pkgs/playwright-mcp.nix points it at a Chromium +
      # chromium-headless-shell browser farm; the harness entries force
      # `--headless` so dsh-web works without a DISPLAY.
      playwright-mcp
      # Cloudflare's agentic CLI (provides the `cf` command, pkgs/cf.nix).
      # home/agents.nix exports the CLOUDFLARE_API_TOKEN/CLOUDFLARE_ACCOUNT_ID
      # pair cf authenticates with from the same sops keys as the other agent
      # secrets, and home/agents.nix carries the no-install tooling rules in
      # every harness's instruction surface.
      cf
      # Shared agent-memory knowledge graph. mcp-proxy bridges the stdio
      # knowledge-graph server to loopback Streamable HTTP so a single writer
      # serves every harness; both are wired by home/agents.nix's `agent-memory`
      # user service and the per-harness MCP entries. The proxy runs that HTTP
      # transport stateless (no Mcp-Session-Id), which the harnesses' MCP
      # clients negotiate transparently.
      mcp-server-memory
      mcp-proxy
      discord
      python3
    ];

    file = {
      ".config/helix/init.scm".text = ''
        (require-builtin steel/random as rand::)
        (require (prefix-in helix. "helix/commands.scm"))
        (require (prefix-in helix.static. "helix/static.scm"))
        (require "helix/configuration.scm")
        (define-lsp "steel-language-server" (command "steel-language-server") (args '()))
        (define-language "scheme"
                         (language-servers '("steel-language-server")))
        (require "helix-copilot/copilot.scm")
        (set-copilot-model! "qwen3-coder")
      '';

      ".config/helix/helix.scm".text = ''
        (require "helix/editor.scm")
        (require (prefix-in helix. "helix/commands.scm"))
        (require "helix-file-watcher/file-watcher.scm")

        (provide file-watcher)
        ;;@doc
        ;; File watcher plugin
        (define (file-watcher)
          (spawn-watcher))
      '';

      ".gitignore".text = ''
        Session.vim
        .claude/
      '';

      ".claude/skills/searxng/SKILL.md".text = searxngSkill;

      # The same skill for dsh, whose filesystem provider scans
      # `~/.dsh/skills` (rank 400) but not Claude Code's root. Note dsh also
      # watches these roots, so the skill appears without a restart.
      ".dsh/skills/searxng/SKILL.md".text = searxngSkill;

      # The music skill is long-form, so it lives as a repo markdown file
      # instead of a Nix string; both roots point at the same source, for the
      # same drift reason as searxng above.
      ".claude/skills/suno-minimax-music/SKILL.md".source = ./skills/suno-minimax-music/SKILL.md;
      ".dsh/skills/suno-minimax-music/SKILL.md".source = ./skills/suno-minimax-music/SKILL.md;
    };

    stateVersion = "26.05";
  };

  xdg = {
    configFile = {
      "vkBasalt/vkBasalt.conf".text = ''
        reshadeIncludePath = ${reshade-shaders}
        reshadeTexturePath = ${sweetfx-src}/Textures
        effects = vibrance:cas
        vibrance = ${reshade-shaders}/SweetFX/Vibrance.fx
        Vibrance = 0.25
        casSharpness = 0.35
      '';
      "sequoia/sq/config.toml".text = ''
        [encrypt]
        profile = "rfc9580"

        [key.generate]
        profile = "rfc9580"
        cipher-suite = "mldsa65-ed25519"
      '';
    };
  };

  dconf.settings = {
    "org/gnome/desktop/interface" = {
      color-scheme = "prefer-dark";
    };
  };
}
