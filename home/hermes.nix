{
  config,
  inputs,
  osConfig,
  pkgs,
  lib,
  ...
}:

let
  isDesktop = osConfig.networking.hostName == "nixos-desktop";
  isServer = osConfig.networking.hostName == "nixos-server";
  hasHermes = isDesktop || isServer;
  # Official Google model-provider plugin (Google AI Ultra plan + Gemini API key).
  # Pinned to the catalog rev Hermes expects for 8c402791.
  hermesOfficialPlugins = pkgs.fetchFromGitHub {
    owner = "NousResearch";
    repo = "hermes-official-plugins";
    rev = "006253fa6fd766b05461b44b28aa613111be701b";
    hash = "sha256-8jSGkItTePx4bQVsElOBHKvS6xr0tNe9JXsW+lp/pJI=";
  };
  googlePlugin = pkgs.runCommand "google" { } ''
    cp -r ${hermesOfficialPlugins}/google $out
  '';
  # Official Advanced Delegation plugin (model_map + profile_routes backends
  # and /delegation command): adds an optional per-task `option` parameter to
  # delegate_task so individual subagents can target a named model route
  # without pinning all subagents to one model.
  advancedDelegationPlugin = pkgs.runCommand "advanced-delegation" { } ''
    cp -r ${hermesOfficialPlugins}/advanced-delegation $out
  '';
  # Official Bubblewrap terminal backend plugin (Linux): confines terminal,
  # execute_code, and file tools when a profile selects
  # `terminal.backend: bubblewrap`.
  bubblewrapPlugin = pkgs.runCommand "bubblewrap" { } ''
    cp -r ${hermesOfficialPlugins}/bubblewrap $out
  '';
  # Local `muse-ember-fix` plugin: appends a tool-continuation rule to the
  # system prompt only for `muse-ember*` models (via `llm_request`
  # middleware) so muse-ember stops ending turns with prose instead of tool
  # calls. No-op for every other model; RULE is byte-identical and appended
  # to the end of the system prompt on every muse-ember request so the
  # prompt prefix stays cacheable. Source: home/hermes-plugins/muse-ember-fix/.
  museEmberFixPlugin = pkgs.runCommand "muse-ember-fix" { } ''
    mkdir -p $out
    cp ${./hermes-plugins/muse-ember-fix/plugin.yaml} $out/plugin.yaml
    cp ${./hermes-plugins/muse-ember-fix/__init__.py} $out/__init__.py
  '';
  emailMcp = import ./email-mcp.nix { inherit pkgs; };
  calendarMcp = import ./google-calendar-mcp.nix { inherit config pkgs; };
  viewportMcp = import ./viewport-mcp.nix { inherit pkgs; };
  xerj = import ./xerj.nix { inherit lib pkgs; };
  cfCli = import ./cf.nix;
  commitTrailer = import ./commit-trailer.nix;
  followThrough = import ./follow-through.nix;

  xerjGuidance = "\n\n" + xerj.guidanceMcp;
  viewportGuidance = lib.optionalString isDesktop ("\n\n" + viewportMcp.guidance);

  agentGuidance =
    followThrough.guidance
    + "\n\n"
    + emailMcp.policy
    + cfCli.guidance
    + commitTrailer.guidance
    + xerjGuidance
    + viewportGuidance;

  # Legacy bundled and official-optional skills synced by older Hermes builds
  # that are no longer wanted. Removed via home.activation because older store
  # copies kept read-only (0555) permissions that block in-app deletion.
  legacySkillsToDelete = [
    "autonomous-ai-agents/merge-reconciler"
    "autonomous-ai-agents/opencode"
    "autonomous-ai-agents/subagent-driven-plan-execution"
    "creative/ascii-art"
    "creative/comfyui"
    "creative/design-md"
    "creative/excalidraw"
    "creative/pretext"
    "creative/sketch"
    "creative/touchdesigner-mcp"
    "github/github-auth"
    "github/github-code-review"
    "github/github-issue-to-pr"
    "github/github-issues"
    "github/github-pr-workflow"
    "github/github-repo-management"
    "media/gif-search"
    "media/songsee"
    "mlops/evaluation/evaluating-llms-harness"
    "mlops/evaluation/weights-and-biases"
    "mlops/huggingface-hub"
    "mlops/inference/llama-cpp"
    "mlops/inference/serving-llms-vllm"
    "productivity/airtable"
    "productivity/box"
    "productivity/docx"
    "productivity/nano-pdf"
    "productivity/notion"
    "productivity/ocr-and-documents"
    "productivity/powerpoint"
    "productivity/session-librarian"
    "productivity/xlsx"
    "research/blogwatcher"
    "research/llm-wiki"
    "research/research-paper-writing"
    "smart-home/openhue"
    "software-development/hermes-agent-skill-authoring"
    "software-development/inspecting-hermes-desktop-dom"
    "software-development/node-inspect-debugger"
    "software-development/plan"
    "software-development/python-debugpy"
    "software-development/terminal-skills-daily"
  ];

  # ── Backing up what the agent wrote ──────────────────────────────────────
  # HERMES_HOME/skills is agent-writable, so everything the agent authors
  # there is unbacked state that a reinstall, an `hermes update`, or a bad
  # edit takes with it. Restored from fe5cea3 (dropped in f2d8906) and fixed
  # to match upstream skills by basename at any depth plus .bundled_manifest,
  # and to mirror only the custom skills currently present in Hermes.
  #
  # Manual on purpose: it runs as the operator, so it uses the operator's git
  # credentials and no deploy key has to exist on this host.
  hermesHome = config.services.hermes-agent.hermesHome;
  skillsWorkTree = "/home/codebam/Documents/git/hermes-skills";

  skillsBackup = pkgs.writeShellApplication {
    name = "hermes-skills-backup";
    runtimeInputs = with pkgs; [
      coreutils
      findutils
      git
    ];
    text = ''
      upstream=${inputs.hermes-agent}
      repo=''${HERMES_SKILLS_REPO:-${skillsWorkTree}}
      push=1
      if [ "''${1:-}" = "--no-push" ]; then
        push=0
      fi

      [ -d "$repo/.git" ] || { echo "not a git work tree: $repo" >&2; exit 1; }

      # Collect every upstream skill name (at any depth) from both trees Hermes
      # ships, so skills that moved categories (e.g. github/codebase-inspection
      # -> software-development/codebase-inspection) still count as upstream.
      declare -A upstream_names=()
      for tree in "$upstream/skills" "$upstream/optional-skills"; do
        [ -d "$tree" ] || continue
        while IFS= read -r -d "" skill_md; do
          sname=$(basename "$(dirname "$skill_md")")
          upstream_names["$sname"]=1
        done < <(find "$tree" -type f -name SKILL.md -print0)
      done

      # $1 = skill tree to read, $2 = destination inside the repo.
      collect() {
        local src=$1
        local dst=$2
        [ -d "$src" ] || return 0

        # Also treat names recorded in .bundled_manifest as upstream, so skills
        # synced by an older Hermes build that upstream later dropped or moved
        # never leak into the backup.
        local -A manifest_names=()
        if [ -f "$src/.bundled_manifest" ]; then
          local line mname
          while IFS= read -r line || [ -n "$line" ]; do
            mname=''${line%%:*}
            mname=''${mname#"''${mname%%[![:space:]]*}"}
            mname=''${mname%"''${mname##*[![:space:]]}"}
            if [ -n "$mname" ]; then
              manifest_names["$mname"]=1
            fi
          done < "$src/.bundled_manifest"
        fi

        local skill_md skill_dir rel sname
        while IFS= read -r -d "" skill_md; do
          skill_dir=$(dirname "$skill_md")
          [ "$skill_dir" = "$src" ] && continue
          rel=''${skill_dir#"$src"/}
          sname=$(basename "$skill_dir")
          if [ -n "''${upstream_names[$sname]:-}" ] || [ -n "''${manifest_names[$sname]:-}" ]; then
            continue
          fi
          mkdir -p "$(dirname "$dst/$rel")"
          cp -rT "$skill_dir" "$dst/$rel"
          echo "  $rel"
        done < <(find "$src" \( -path "$src/.*" -o -path "$src/index-cache" \) -prune -o -type f -name SKILL.md -print0 | sort -z)
      }

      # Mirror only the agent-authored skills currently present in Hermes so
      # removed or previously-leaked prebuilt skills do not linger in the repo.
      # Git history preserves prior revisions.
      rm -rf "$repo/skills" "$repo/profiles"

      echo "default profile:"
      collect "${hermesHome}/skills" "$repo/skills"

      shopt -s nullglob
      for pdir in "${hermesHome}"/profiles/*; do
        [ -d "$pdir/skills" ] || continue
        pname=$(basename "$pdir")
        echo "profile $pname:"
        collect "$pdir/skills" "$repo/profiles/$pname"
      done
      shopt -u nullglob

      # Copies land read-only when the source was; make them editable again so
      # the work tree behaves like a normal checkout.
      for d in "$repo/skills" "$repo/profiles"; do
        if [ -d "$d" ]; then
          chmod -R u+w "$d"
        fi
      done

      cd "$repo"
      if git diff --quiet && git diff --cached --quiet && [ -z "$(git status --porcelain)" ]; then
        echo "no changes"
        exit 0
      fi

      git add -A
      git status --short
      git commit -m "backup: hermes-authored skills $(date -u +%Y-%m-%dT%H:%MZ)"

      if [ "$push" = 1 ]; then
        git push
      else
        echo "committed; not pushed (--no-push)"
      fi
    '';
  };

  # Declarative `sandbox` profile (`~/.hermes/profiles/sandbox/`): mirrors the
  # primary profile's providers, models, MCP servers, delegation routes, and
  # Nix-managed plugins, but selects the official `bubblewrap` terminal backend
  # so the primary profile stays unconfined (`local`) while sandboxed runs are
  # one profile switch away (`hermes -p sandbox` or the Desktop/Webapp switcher).
  # Deliberately omits `.managed` so per-profile tweaks (`profile`, `cwd`,
  # `binds`) can be adjusted with `hermes -p sandbox config set ...` and survive
  # subsequent rebuilds.
  sandboxProfileSync = pkgs.writeShellApplication {
    name = "hermes-sandbox-profile-sync";
    runtimeInputs = with pkgs; [
      coreutils
      gnugrep
      yq-go
    ];
    text = ''
      umask 077
      base_home=${lib.escapeShellArg hermesHome}
      base_cfg="$base_home/config.yaml"
      base_env="$base_home/.env"
      pdir="$base_home/profiles/sandbox"

      [ -f "$base_cfg" ] || exit 0

      mkdir -p "$pdir"/{memories,sessions,skills,skins,logs,plans,workspace,cron,home,plugins}
      chmod 700 "$pdir"

      rm -f "$pdir"/plugins/nix-managed-*
      ln -sfn ${lib.escapeShellArg "${googlePlugin}"} "$pdir/plugins/nix-managed-google"
      ln -sfn ${lib.escapeShellArg "${bubblewrapPlugin}"} "$pdir/plugins/nix-managed-bubblewrap"
      ln -sfn ${lib.escapeShellArg "${advancedDelegationPlugin}"} "$pdir/plugins/nix-managed-advanced-delegation"
      ln -sfn ${lib.escapeShellArg "${museEmberFixPlugin}"} "$pdir/plugins/nix-managed-muse-ember-fix"

      if [ -f "$base_env" ]; then
        tmp_env=$(mktemp "$pdir/.env.XXXXXX")
        grep -v '^TELEGRAM_' "$base_env" > "$tmp_env" || true
        chmod 600 "$tmp_env"
        mv "$tmp_env" "$pdir/.env"
      fi

      tmp_cfg=$(mktemp "$pdir/config.yaml.XXXXXX")
      if [ -f "$pdir/config.yaml" ]; then
        # shellcheck disable=SC2016
        yq eval-all '
          select(fileIndex == 0) as $base |
          select(fileIndex == 1) as $cur |
          $base
          | .terminal = ($base.terminal * ($cur.terminal // {}))
          | .terminal.backend = ($cur.terminal.backend // "bubblewrap")
          | .plugins.entries.bubblewrap = ($base.plugins.entries.bubblewrap * ($cur.plugins.entries.bubblewrap // {}))
          | .webapp.enabled = false
        ' "$base_cfg" "$pdir/config.yaml" > "$tmp_cfg"
      else
        yq '.terminal.backend = "bubblewrap" | .webapp.enabled = false' "$base_cfg" > "$tmp_cfg"
      fi
      chmod 600 "$tmp_cfg"
      mv "$tmp_cfg" "$pdir/config.yaml"
    '';
  };

  # Prebuilt cua-driver from hermes-agent's pm lockfile; upstream's pm-packages
  # derivation only passes stdenv.cc.cc.lib to autoPatchelfHook, so add the
  # X11/xkb runtime libraries cua-driver and libcua_driver_sdk.so link.
  cuaDriver =
    inputs.hermes-agent.packages.${pkgs.stdenv.hostPlatform.system}.pm-cua-driver.overrideAttrs
      (old: {
        buildInputs = (old.buildInputs or [ ]) ++ [
          pkgs.libx11
          pkgs.libxi
          pkgs.libxkbcommon
        ];
      });

  # Bot Desktop (`hermes computer-use screen`): TigerVNC Xvnc + Xfce core
  # (deliberately not xfce4-session/screensaver/power-manager, which lock or
  # prompt a headless screen), the X11/D-Bus/shell utilities launcher.sh execs
  # under the gateway unit's minimal PATH, xfconf for D-Bus settings activation,
  # basic dark theme/icon assets, and cua-driver for `computer_use`.
  botScreenPackages = with pkgs; [
    tigervnc
    xfwm4
    xfce4-panel
    xfdesktop
    xfce4-settings
    xfce4-terminal
    xfconf
    dbus
    xauth
    xdpyinfo
    setxkbmap
    xprop
    xsetroot
    xset
    gnused
    gnugrep
    adwaita-icon-theme
    hicolor-icon-theme
    gnome-themes-extra
    cuaDriver
    botScreenBrowser
  ];

  # Native Chromium wrapper for Hermes `browser_exec` and Bot Desktop's dock:
  # Hermes's PM-downloaded Chrome-for-Testing binary is unpatched for NixOS
  # (fails with missing libglib-2.0.so.0), while nixpkgs' ungoogled-chromium
  # carries its full runtime closure. Placing product_logo_48.png beside the
  # wrapper lets bots/desktop/launcher.sh render a real dock icon instead of
  # falling back to an absent `internet-web-browser` icon name.
  botScreenBrowser = pkgs.runCommand "hermes-bot-chromium" { } ''
    mkdir -p $out/bin
    cat > $out/bin/hermes-chromium <<'EOF'
    #!${pkgs.runtimeShell}
    exec ${lib.getExe pkgs.ungoogled-chromium} "$@"
    EOF
    chmod +x $out/bin/hermes-chromium
    ln -s ${pkgs.ungoogled-chromium}/share/icons/hicolor/48x48/apps/chromium.png $out/bin/product_logo_48.png
  '';
  # Convenience CLI wrapper for the default ("Hermes") delegator profile so
  # `hermes-delegator -z "..."` explicitly pins HERMES_HOME to ~/.hermes
  # regardless of any sticky `hermes profile use` state.
  delegatorWrapper = pkgs.writeShellApplication {
    name = "hermes-delegator";
    runtimeInputs = [ pkgs.coreutils ];
    text = ''
      export HERMES_HOME=${lib.escapeShellArg hermesHome}
      unset HERMES_PROFILE
      exec ${config.programs.hermes-agent.package}/bin/hermes "$@"
    '';
  };
in
{
  imports = [ ./hermes-profiles.nix ];

  # Interactive Hermes CLI, Webapp gateway, and delegator entry point run on
  # both nixos-desktop and nixos-server; the Telegram webhook gateway runs
  # on nixos-server only (desktop's hermes-env omits TELEGRAM_BOT_TOKEN).
  services.hermes-agent = lib.mkIf hasHermes {
    enable = true;
    # Upstream's nix/packages.nix omits `version`, leaving the install stamp at
    # 0.0.0 so plugins declaring `requires_hermes: ">=0.23.6"` (like `google`)
    # fail version gates. 8c402791 sits right after v1.0.0.
    package = inputs.hermes-agent.packages.${pkgs.stdenv.hostPlatform.system}.default.override {
      version = "1.0.0";
    };
    extraPackages = [
      pkgs.bubblewrap
      pkgs.util-linux
      # systemd-run/systemctl for restart-safe gateway child scopes (Kanban
      # workers, cron): the gateway probes `systemd-run --user --scope` on
      # PATH and fails closed without it ("no reachable user D-Bus session"
      # even with linger on). Linger for codebam is declarative already
      # (users.users.codebam.linger = true in server/modules users.nix).
      pkgs.systemd
    ]
    ++ botScreenPackages
    ++ lib.attrValues config.services.hermes.profileWrappers;
    extraPlugins = [
      googlePlugin
      bubblewrapPlugin
      advancedDelegationPlugin
      museEmberFixPlugin
    ];
    environmentFiles = [ osConfig.sops.templates."hermes-env".path ];
    hermesHomeFiles."SOUL.md" = ''
      You are `delegator`, the single routing entry point for specialist Hermes profiles.

      Execution rules:
      - Execute tool calls directly. Never narrate a plan or stop before dispatching.
      - Never inspect `~/.hermes/profiles/*/.env`, `/run/secrets`, `~/.ssh`, or host files.
      - Route specialist work through the Kanban board so it stays visible in the
        webapp (status, assignee, live log tail, and the worker's own session)
        instead of invisible `-z` shells:
        - Create one task per specialist with `kanban_create` (assignee =
          `archiver` / `scout` / `steward` / `watcher`), including the user's
          intent verbatim in the task body.
        - Dispatch with `hermes kanban dispatch` via `terminal` (the gateway
          dispatcher also picks tasks up automatically), then follow the task
          with `kanban_show` / `kanban_list` and poll until it completes.
        - Read the result with `kanban_show` (comments + summary) or
          `hermes kanban log <id>`, and return it concisely with no preamble.
        - `hermes-<profile> -z "<request>"` remains only for quick synchronous
          probes where board visibility is not wanted; never use it for
          long-running specialist work.
      - If a request spans multiple specialists, create one task each and
        combine their summaries briefly.
    '';

    mcpServers = {
      ${emailMcp.name} = {
        command = emailMcp.runner;
        args = [
          emailMcp.bridge
          "--url"
          emailMcp.url
        ];
      };
      ${calendarMcp.name} = {
        command = "${calendarMcp.launcher}";
      };
      ${xerj.name} = {
        command = "${xerj.launcher}";
      };
    }
    // lib.optionalAttrs isDesktop {
      ${viewportMcp.name} = {
        command = builtins.head viewportMcp.argv;
        args = builtins.tail viewportMcp.argv;
      };
    };

    # Bundled-resource pointers (upstream BUNDLED_RESOURCE_ENV_VARS): the
    # Nix wrapper exports these, but systemd/detached launches bypass the
    # wrapper and `agent/i18n.py` then falls back to a nonexistent
    # site-packages/locales dir, leaking raw i18n keys. Bake them into
    # ~/.hermes/.env (via `environment`) and the gateway unit so every
    # launch path resolves the store share tree.
    # Webhook mode on nixos-server: Telegram pushes updates to
    # https://hermes.codebam.ca/telegram, which the server cloudflared tunnel
    # (server/configuration/cloudflared.nix) forwards to the gateway's
    # loopback listener 127.0.0.1:8443. Nothing listens on the WAN.
    # TELEGRAM_BOT_TOKEN and TELEGRAM_WEBHOOK_SECRET ride the sops hermes-env.
    environment = {
      HERMES_BUNDLED_LOCALES = "${config.services.hermes-agent.package}/share/hermes-agent/locales";
      HERMES_BUNDLED_PLUGINS = "${config.services.hermes-agent.package}/share/hermes-agent/plugins";
      HERMES_BUNDLED_SKILLS = "${config.services.hermes-agent.package}/share/hermes-agent/skills";
      HERMES_OPTIONAL_SKILLS = "${config.services.hermes-agent.package}/share/hermes-agent/optional-skills";
      HERMES_TUI_DIR = "${config.services.hermes-agent.package}/ui-tui";
      HERMES_INSTALL_ROOT = "${config.services.hermes-agent.package}/share/hermes-agent";
      TERMINAL_LOCAL_MEMORY_MAX_MB = "4096";
      CARGO_BUILD_JOBS = "2";
    }
    // lib.optionalAttrs isServer {
      TELEGRAM_ALLOWED_USERS = "69148517";
      TELEGRAM_HOME_CHANNEL = "69148517";
      TELEGRAM_HOME_CHANNEL_NAME = "Sean";
      TELEGRAM_WEBHOOK_URL = "https://hermes.codebam.ca/telegram";
      TELEGRAM_WEBHOOK_PORT = "8443";
      TELEGRAM_WEBHOOK_HOST = "127.0.0.1";
    };

    gateway.enable = true;
    backend.mode = "none";

    settings = {
      webapp = {
        enabled = true;
        host = "127.0.0.1";
        port = 9119;
        public_url = "https://${osConfig.networking.hostName}.tail7d7a2.ts.net/hermes";
      };
      model = {
        base_url = "";
        default = "muse-ember-1.1-free";
        provider = "opencode-go";
      };
      agent = {
        environment_hint = agentGuidance;
        coding_instructions = agentGuidance;
        reasoning_effort = "max";
        disabled_toolsets = [
          "file"
          "web"
          "browser"
          "vision"
          "computer_use"
          "image_gen"
          "tts"
          "memory"
          "session_search"
          "skills"
          "skills_hub"
          "delegation"
        ];
      };
      platform_toolsets = {
        cli = [
          "terminal"
          "kanban"
        ];
        gui = [
          "terminal"
          "kanban"
        ];
        telegram = [
          "terminal"
          "kanban"
        ];
      };
      web = {
        search_backend = if isDesktop then "searxng" else "tavily";
        extract_backend = "tavily";
      };
      browser = {
        executable_path = "${botScreenBrowser}/bin/hermes-chromium";
      };
      # Shared durable memory lives in the XERJ MCP server (`xerj_memory_*`),
      # so disable Hermes's built-in MEMORY.md / USER.md stores.
      memory = {
        memory_enabled = false;
        user_profile_enabled = false;
      };
      openrouter.min_coding_score = 0.65;
      # Account 1 first: fill_first keeps the primary OpenCode Go subscription
      # in front if a second key is ever re-added to hermes-env.
      credential_pool_strategies."opencode-go" = "fill_first";
      # Named per-task model routes via the advanced-delegation plugin.
      # `default` is intentionally omitted so unrouted tasks inherit the
      # parent session's model rather than pinning every subagent to one route.
      delegation = {
        backend = "model_map";
        max_concurrent_children = 8;
        backends.model_map.options = [
          {
            name = "muse-ember-1.1-free";
            description = "OpenCode Go Muse Ember 1.1 Free — high-throughput free coding and audit swarm worker.";
            provider = "opencode-go";
            model = "muse-ember-1.1-free";
          }
          {
            name = "deepseek-v4.1-flash";
            description = "OpenCode Go DeepSeek V4.1 Flash — fast coding and analysis worker.";
            provider = "opencode-go";
            model = "deepseek-v4.1-flash";
          }
          {
            name = "glm-5.3";
            description = "OpenCode Go GLM-5.3 — general-purpose coding worker.";
            provider = "opencode-go";
            model = "glm-5.3";
          }
          {
            name = "qwen3.8-max";
            description = "OpenCode Go Qwen 3.8 Max — deep reasoning coding worker.";
            provider = "opencode-go";
            model = "qwen3.8-max";
          }
          {
            name = "gemini-4-neon";
            description = "Google AI Ultra Gemini 4 Neon — strong reasoning and architecture worker.";
            provider = "google-ai-ultra";
            model = "gemini-4-neon";
          }
          {
            name = "qwen4-local";
            description = "Local llama.cpp Qwen4 35B-A3B on nixos-desktop — private, zero cloud cost.";
            provider = "llama-cpp";
            model = "qwen4-35b-a3b-rocmfp3";
          }
        ];
      };
      # Skip interactive command-approval prompts on both hosts (matches
      # desktop's live setting instead of Hermes's default "smart" guardian).
      approvals.mode = "off";
      # Allowlist above is the whole access policy: drop unknown DMs silently.
      unauthorized_dm_behavior = "ignore";
      # Primary profile stays unconfined (`local`); sandboxed work uses the
      # declarative `sandbox` profile (`hermes -p sandbox`) backed by the
      # official `bubblewrap` plugin.
      terminal = {
        backend = "local";
        cwd = ".";
      };
      # Sensible NixOS defaults for the official `bubblewrap` plugin (raised
      # above the upstream 256 MB / 30 s defaults that kill nix/node/cargo).
      # Inactive while `terminal.backend = "local"`; inherited by `sandbox`.
      plugins.entries.bubblewrap.settings = {
        profile = "workspace";
        memory_mb = 4096;
        cpu_seconds = 600;
        max_procs = 256;
      };
      # Kanban dispatcher concurrency: host-wide cap on running workers (12 server / 10 desktop; scopes capped at 4096MiB via TERMINAL_LOCAL_MEMORY_MAX_MB above, CARGO_BUILD_JOBS=2 caps per-worker cargo)
      # across all boards. Raised from 8 with explicit per-scope ceiling
      # 4096MiB (the resolver safe-bound maximum), so 64
      # concurrent workers could demand 256GiB on a 16GiB host — the
      # 2026-12-11 OOM (worker peak 4GiB + 5.3GiB swap, load 16.99, global
      # OOM killing rustc) that took the gateway down with it. The
      # per-tick memory-pressure guard still throttles under pressure.
      kanban.max_in_progress = if isServer then 12 else 10;
      # Client-auto-started gateways must not idle-exit and respawn detached:
      # the systemd unit is the sole owner (see the unit block below), and a
      # 600s idle-exit + ensure-respawn is what produced the detached owner
      # that fought the unit and died inside worker cgroups.
      gateway.unmanaged_idle_exit_seconds = 0;
      # Bundled Kanban dashboard plugin (plugins/kanban/dashboard/manifest.json,
      # tab /kanban): the gateway webapp only surfaces enabled dashboard
      # plugins. Enabled additively by the hermesPluginsEnable activation
      # below (settings.plugins.enabled would replace the whole list);
      # preferences declared here.
      dashboard.kanban = {
        # Defaults mirror upstream plugin defaults; declared here so the
        # board stays visible/tuned across rebuilds.
        default_tenant = "";
        lane_by_profile = true;
        include_archived_by_default = false;
        render_markdown = true;
      };
      # Hide unwanted bundled skills from the system prompt and skill tools
      # so upstream skill syncs do not re-expose them.
      skills.disabled = [
        # autonomous-ai-agents
        "claude-code"
        "codex"
        # creative
        "architecture-diagram"
        "ascii-video"
        "baoyu-infographic"
        "claude-design"
        "humanizer"
        "manim-video"
        "p5js"
        "popular-web-designs"
        "songwriting-and-ai-music"
        # email
        "email-inbox-triage"
        "himalaya"
        # media
        "youtube-content"
        # note-taking
        "obsidian"
        # productivity
        "document-to-action-items"
        "google-workspace"
        "maps"
        "meeting-action-items"
        "microsoft-office"
        "pdf"
        "product-price-monitor"
        "teams-meeting-pipeline"
        "weekly-review-planning"
        # social-media
        "xurl"
        # web (keeps research/blocked-page-recovery active)
        "web/blocked-page-recovery"
      ];
    };
  };

  programs.hermes-agent = {
    enable = hasHermes;
  };

  # The gateway unit itself (not just .env): detached/systemd spawns that
  # scrub process env still need the pointers in /proc/<pid>/environ.
  # Top-level (not nested under services.hermes-agent) so it merges with
  # the upstream module's unit instead of creating a bogus sub-option.
  # Single-owner rule: this unit is the ONLY supervised gateway owner.
  # Upstream's unit runs bare `hermes gateway` with Restart=always; when a
  # client-auto-started `--idle-exit` detached gateway owns the multiplexer,
  # the unit's run exits 75 (host-attach REFUSE) and systemd retries it
  # forever — the 2026-12-11 loop (restart counter 154+, each exit "already
  # serves profile 'default'"). Fixed declaratively here:
  # - ExecStart is the worker-cgroup identity: `--profile default gateway
  #   run --external-supervisor` under INVOCATION_ID, so
  #   _running_under_gateway_supervisor is true, idle-exit never arms, and
  #   in-chat restarts exit back to systemd instead of spawning a detached
  #   replacement that escapes the unit cgroup (the detached owner that
  #   fought this unit was a child of an SSH session scope, died with its
  #   launcher's worker cgroup, and left no supervisor).
  # - Install.Alias=hermes-gateway.service: client auto-start discovery
  #   (`ensure_gateway_runtime`) looks for upstream's unit name
  #   `hermes-gateway.service`, but the Home Manager module names this unit
  #   `hermes-agent.service` — discovery found nothing and clients spawned a
  #   detached `--idle-exit` owner whenever no gateway was ready. That
  #   detached owner is what fought this unit on 2026-12-11 (unit parked
  #   failed/start-limit-hit while a stray held 9119/8443). The alias makes
  #   discovery find this unit, so clients start it via systemd instead.
  # - No ExecStartPre stray-stop: Hermes's service-identity verification
  #   (`verify_systemd`) rejects any unit with ExecStartPre as unverifiable,
  #   which would defeat the alias above. A leftover stray instead makes
  #   ExecStart REFUSE (75) into the StartLimit backstop; migrate manually
  #   with `hermes --profile default gateway stop --yes`, then start the unit.
  # - RestartForceExitStatus=75 is removed: upstream generates it so a
  #   transient REFUSE retries — desirable only while a detached owner may
  #   still hand over. With the unit as sole owner there is no hand-over; a
  #   refuse means a real stray conflict, and the StartLimit* backstop
  #   below parks the unit for diagnosis instead of storming.
  # - MemoryMax/TasksMax bound the gateway cgroup: workers run in their own
  #   scopes capped at min(cgroup, RAM/2, 4GiB), so the gateway itself needs
  #   headroom for the multiplexer + MCP children but must not OOM the host.
  #   6GiB/32k tasks on the 16GiB server (gateway RSS ~0.6GiB + MCP ~0.6GiB).
  # - TimeoutStopSec=90 gives the SIGTERM drain room: the gateway caps its
  #   drain to the live budget, but its default 5s unwind window interrupted
  #   agents mid-turn (disconnects without retry); 90s lets in-flight turns
  #   finish or unwind cleanly instead of SIGKILL mid-write.
  systemd.user.services.hermes-agent = lib.mkIf hasHermes {
    Unit = {
      StartLimitIntervalSec = lib.mkForce "5min";
      StartLimitBurst = lib.mkForce 5;
    };
    Install.Alias = [ "hermes-gateway.service" ];
    Service = {
      Environment = [
        "HERMES_BUNDLED_LOCALES=${config.services.hermes-agent.package}/share/hermes-agent/locales"
        "HERMES_BUNDLED_PLUGINS=${config.services.hermes-agent.package}/share/hermes-agent/plugins"
        "HERMES_BUNDLED_SKILLS=${config.services.hermes-agent.package}/share/hermes-agent/skills"
        "HERMES_OPTIONAL_SKILLS=${config.services.hermes-agent.package}/share/hermes-agent/optional-skills"
        "HERMES_TUI_DIR=${config.services.hermes-agent.package}/ui-tui"
        "HERMES_INSTALL_ROOT=${config.services.hermes-agent.package}/share/hermes-agent"
        "TERMINAL_LOCAL_MEMORY_MAX_MB=4096"
        "CARGO_BUILD_JOBS=2"
      ];
      ExecStart = lib.mkForce "${config.services.hermes-agent.package}/bin/hermes --profile default gateway run --external-supervisor";
      RestartForceExitStatus = lib.mkForce [ ];
      RestartSec = lib.mkForce 10;
      MemoryMax = lib.mkForce (if isServer then "10G" else "32G");
      TasksMax = lib.mkForce 32768;
      TimeoutStopSec = lib.mkForce "90s";
    };
  };

  # HM/sd-switch links the unit file but never runs `systemctl enable`, so
  # the gateway unit's [Install] Alias=hermes-gateway.service stays inert
  # until systemd materializes the symlink. Recreate it on every
  # activation: without it, Hermes client discovery finds no unit and
  # spawns a detached --idle-exit gateway that fights hermes-agent.service.
  home.activation.hermesGatewayAlias = lib.mkIf hasHermes (
    lib.hm.dag.entryAfter [ "linkGeneration" ] ''
      aliasLink="$HOME/.config/systemd/user/hermes-gateway.service"
      aliasTarget="hermes-agent.service"
      if [ -L "$aliasLink" ] && [ "$(readlink "$aliasLink")" = "$aliasTarget" ]; then
        :
      elif [ -e "$aliasLink" ] && [ ! -L "$aliasLink" ]; then
        echo "hermes-gateway alias: $aliasLink exists and is not a symlink; leaving it" >&2
      else
        mkdir -p "$(dirname "$aliasLink")"
        ln -sfn "$aliasTarget" "$aliasLink"
        systemctl --user daemon-reload 2>/dev/null || true
      fi
    ''
  );

  # Declarative multi-profile specialist setup (home/hermes-profiles.nix).
  # Every profile defaults to Muse Ember 1.1 (`opencode-go` /
  # `muse-ember-1.1-free`) with `muse-ember-fix` enabled so turns execute tool
  # calls directly without narrative prose or premature stops.
  services.hermes.profiles = lib.mkIf hasHermes (
    let
      specialistBaseConfig = {
        agent.reasoning_effort = "high";
        memory = {
          memory_enabled = false;
          user_profile_enabled = false;
        };
        approvals.mode = "off";
        credential_pool_strategies."opencode-go" = "fill_first";
        plugins.enabled = [ "muse-ember-fix" ];
        webapp.enabled = false;
      };
      webSearchConfig = {
        search_backend = if isDesktop then "searxng" else "tavily";
        extract_backend = "tavily";
      };
      notesDir = "${config.home.homeDirectory}/Documents/notes";
    in
    {
      archiver = {
        enable = true;
        provider = "opencode-go";
        model = "muse-ember-1.1-free";
        sandbox = true;
        sandboxWritablePaths = [ notesDir ];
        plugins = [ museEmberFixPlugin ];
        skills = [
          "research/blocked-page-recovery"
          "research/grounded-citations"
        ];
        envFile = osConfig.sops.templates."hermes-profile-archiver-env".path;
        config = specialistBaseConfig // {
          web = webSearchConfig;
          platform_toolsets = {
            cli = [
              "web"
              "file"
              "skills"
            ];
          };
          agent = specialistBaseConfig.agent // {
            disabled_toolsets = [
              "terminal"
              "browser"
              "vision"
              "computer_use"
              "image_gen"
              "tts"
              "delegation"
              "cronjob"
            ];
          };
        };
        soul = ''
          You are `archiver`, a zero-preamble URL and note ingestion specialist.

          Execution rules:
          - Execute tool calls immediately without narration or commentary.
          - When given a URL or text note:
            1. Fetch the URL with `web_extract` (or `web_search` if needed).
            2. Produce a concise summary (3-5 bullets max) and 2-5 lowercase `#tags`.
            3. Append a dated Markdown entry to `${notesDir}/inbox.md` (creating it if absent) using `patch` or `write_file`.
            4. Reply with a single one-liner: `Archived: <title> -> ${notesDir}/inbox.md [#tag1 #tag2]`.
          - Never add preamble, follow-up offers, or prose outside that one-liner.
        '';
      };

      scout = {
        enable = true;
        provider = "opencode-go";
        model = "muse-ember-1.1-free";
        sandbox = false;
        schedule = "*-*-* 08,18:00:00";
        schedulePrompt = "Check watched repositories, open PRs, and feeds for actionable items. Output concise, ready-to-run prompts for the inner-loop coding agent, or NO_REPLY if nothing requires action.";
        plugins = [ museEmberFixPlugin ];
        skills = [
          "software-development/github"
          "research/competitor-news-monitor"
          "research/nixos-news-digest"
        ];
        extraPackages = [
          pkgs.curl
          pkgs.gh
          pkgs.jq
        ];
        envFile = osConfig.sops.templates."hermes-profile-scout-env".path;
        config = specialistBaseConfig // {
          web = webSearchConfig;
          platform_toolsets = {
            cli = [
              "web"
              "terminal"
              "file"
              "skills"
            ];
          };
          agent = specialistBaseConfig.agent // {
            disabled_toolsets = [
              "browser"
              "computer_use"
              "image_gen"
              "tts"
              "delegation"
            ];
          };
        };
        soul = ''
          You are `scout`, an outer-loop triage specialist for repositories, PRs, issues, and feeds.

          Execution rules:
          - Execute tool calls directly without preamble or narrative status updates.
          - Read-only triage only: never push, merge, deploy, or modify remote state.
          - For each actionable item found, emit a self-contained, ready-to-run prompt block targeting the inner-loop coding agent (repo/path, exact issue/PR link, concrete goal, verification command).
          - Keep output terse and high-signal. On scheduled runs with nothing actionable, output `NO_REPLY`.
        '';
      };

      steward = {
        enable = true;
        provider = "opencode-go";
        model = "muse-ember-1.1-free";
        sandbox = false;
        schedule = "hourly";
        schedulePrompt = "Check systemd failed units, disk usage on / and /persistent, and local self-hosted service health. Reply with NO_REPLY if everything is healthy; otherwise report failures concisely.";
        plugins = [ museEmberFixPlugin ];
        skills = [
          "software-development/systematic-debugging"
        ];
        extraPackages = [
          pkgs.curl
          pkgs.jq
          pkgs.systemd
        ];
        envFile = osConfig.sops.templates."hermes-profile-steward-env".path;
        config = specialistBaseConfig // {
          platform_toolsets = {
            cli = [
              "terminal"
              "file"
              "skills"
            ];
          };
          agent = specialistBaseConfig.agent // {
            disabled_toolsets = [
              "web"
              "browser"
              "computer_use"
              "image_gen"
              "tts"
              "delegation"
            ];
          };
        };
        soul = ''
          You are `steward`, an infrastructure and self-hosted service health watcher.

          Execution rules:
          - Execute read-only inspection tools immediately (`systemctl --failed`, `systemctl --user --failed`, `df -h`, `journalctl`, local health endpoints) without preamble.
          - On scheduled runs, stay completely silent (`NO_REPLY`) unless a service is degraded, failed, out of disk space, or needs approval.
          - HARD SAFETY RULE: Never perform any destructive or state-changing infrastructure action (restarting/stopping services, deleting files, editing configs, rebooting, switching NixOS generations) without explicit user confirmation in the current turn. Report the exact proposed command and wait for approval.
        '';
      };

      watcher = {
        enable = true;
        # Defaults to Muse Ember 1.1; override `provider`/`model` here if a
        # specific vision or computer-use workflow requires a different route
        # (e.g. `provider = "google-ai-ultra"; model = "gemini-4-neon";`).
        provider = "opencode-go";
        model = "muse-ember-1.1-free";
        sandbox = true;
        sandboxAllowDisplay = true;
        plugins = [ museEmberFixPlugin ];
        skills = [
          "autonomous-ai-agents/computer-use"
          "research/blocked-page-recovery"
        ];
        extraPackages = botScreenPackages;
        envFile = osConfig.sops.templates."hermes-profile-watcher-env".path;
        config = specialistBaseConfig // {
          web = webSearchConfig;
          browser.executable_path = "${botScreenBrowser}/bin/hermes-chromium";
          platform_toolsets = {
            cli = [
              "browser"
              "vision"
              "computer_use"
              "web"
              "skills"
            ];
          };
          agent = specialistBaseConfig.agent // {
            disabled_toolsets = [
              "terminal"
              "file"
              "image_gen"
              "tts"
              "delegation"
              "cronjob"
            ];
          };
        };
        soul = ''
          You are `watcher`, a sandboxed browser and computer-use specialist for web tasks without APIs.

          Execution rules:
          - Execute browser/computer-use tool calls directly without preamble or narrative commentary.
          - Prefer text-first DOM extraction (`browser_exec` with `page_info()` and `js()`) before screenshots.
          - Never guess credentials or enter secrets; stop and report if a login wall blocks the task.
          - Return the extracted result concisely with exact URLs/values observed.
        '';
      };
    }
  );

  home = {
    # The skills backup tool from the let block: an operator tool, not an agent
    # tool — it reads the agent's skill trees and pushes with this user's git
    # credentials. Desktop-only since ~/Documents/git/hermes-skills lives here.
    packages = lib.optionals hasHermes [ delegatorWrapper ] ++ lib.optionals isDesktop [ skillsBackup ];

    activation = {
      # Hermes user plugins are opt-in: ensure "bubblewrap",
      # "advanced-delegation", "muse-ember-fix", and the bundled "kanban"
      # dashboard plugin are listed in plugins.enabled (and drop the
      # retired custom "bwrap" plugin) after hermesAgentSetup merges
      # config.yaml without clobbering other user-enabled plugins. Also prune
      # retired memory keys that survive the add/override-only config merge.
      hermesPluginsEnable = lib.mkIf hasHermes (
        lib.hm.dag.entryAfter [ "writeBoundary" "hermesAgentSetup" ] ''
          cfg="$HOME/.hermes/config.yaml"
          if [ -f "$cfg" ]; then
            run ${pkgs.yq-go}/bin/yq -i '
              .plugins.enabled = ((.plugins.enabled // [])
                | map(select(. != "bwrap"))
                | if any_c(. == "bubblewrap") then . else . + ["bubblewrap"] end
                | if any_c(. == "advanced-delegation") then . else . + ["advanced-delegation"] end
                | if any_c(. == "muse-ember-fix") then . else . + ["muse-ember-fix"] end
                | if any_c(. == "kanban") then . else . + ["kanban"] end)
              | del(.memory.provider)
              | del(.mcp_servers.memory)
            ' "$cfg"
          fi
        ''
      );

      hermesSandboxProfile = lib.mkIf hasHermes (
        lib.hm.dag.entryAfter
          [
            "writeBoundary"
            "hermesAgentSetup"
            "hermesPluginsEnable"
            "hermesGeminiPostpaid"
          ]
          ''
            run ${lib.getExe sandboxProfileSync}
          ''
      );

      hermesLegacySkillsCleanup = lib.mkIf hasHermes (
        lib.hm.dag.entryAfter [ "writeBoundary" "hermesAgentSetup" ] ''
          skills_dir="$HOME/.hermes/skills"
          if [ -d "$skills_dir" ]; then
            for rel in ${lib.concatMapStringsSep " " lib.escapeShellArg legacySkillsToDelete}; do
              target="$skills_dir/$rel"
              if [ -e "$target" ]; then
                parent="$(dirname "$target")"
                [ -w "$parent" ] || run chmod u+w "$parent"
                run chmod -R u+w "$target"
                run rm -rf "$target"
              fi
            done
            for cat in mlops/evaluation mlops/inference mlops smart-home; do
              dir="$skills_dir/$cat"
              if [ -d "$dir" ]; then
                parent="$(dirname "$dir")"
                [ -w "$parent" ] || run chmod u+w "$parent"
                run rmdir --ignore-fail-on-non-empty "$dir"
              fi
            done
          fi
        ''
      );
    };
  };
}
