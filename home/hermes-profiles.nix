{
  config,
  lib,
  pkgs,
  ...
}:

let
  inherit (lib)
    literalExpression
    mkEnableOption
    mkIf
    mkOption
    types
    ;

  cfg = config.services.hermes;
  inherit (cfg) hermesBin;
  hermesRoot = cfg.hermesHome;
  hermesBinDir = builtins.dirOf cfg.hermesBin;

  deepConfigType = types.mkOptionType {
    name = "hermes-profile-config-attrs";
    description = "Hermes profile YAML config (attrset), merged deeply via lib.recursiveUpdate.";
    check = builtins.isAttrs;
    merge = _loc: defs: lib.foldl' lib.recursiveUpdate { } (map (d: d.value) defs);
  };

  yamlFormat = pkgs.formats.yaml { };

  profileModule =
    { name, ... }:
    let
      profileName = name;
    in
    {
      options = {
        enable = mkEnableOption "Hermes specialist profile ${profileName}";

        provider = mkOption {
          type = types.str;
          default = "openrouter";
          description = "Inference provider identifier written to model.provider in config.yaml.";
        };

        model = mkOption {
          type = types.str;
          default = "deepseek/deepseek-v4.1-flash-1214";
          description = "Default model identifier written to model.default in config.yaml.";
        };

        baseUrl = mkOption {
          type = types.str;
          default = "";
          description = "Base URL override written to model.base_url (empty lets the provider default win).";
        };

        config = mkOption {
          type = deepConfigType;
          default = { };
          description = ''
            Attrset serialized to `~/.hermes/profiles/<name>/config.yaml`.
            Merged over the profile's `provider`/`model`/`baseUrl` defaults.
          '';
        };

        soul = mkOption {
          type = types.nullOr (types.either types.str types.path);
          default = null;
          description = "Persona text or file path installed to `~/.hermes/profiles/<name>/SOUL.md`.";
        };

        skills = mkOption {
          type = types.listOf types.str;
          default = [ ];
          description = ''
            List of skill names (relative to `sharedSkillsDir`, e.g.
            `"web/blocked-page-recovery"`) or absolute paths symlinked
            into `~/.hermes/profiles/<name>/skills/`.
          '';
        };

        sharedSkillsDir = mkOption {
          type = types.str;
          default = "${hermesRoot}/skills";
          defaultText = literalExpression ''"''${config.services.hermes.hermesHome}/skills"'';
          description = "Base directory used to resolve relative entries in `skills`.";
        };

        cronScripts = mkOption {
          type = types.listOf types.path;
          default = [ ];
          description = "Script files installed executable into ~/.hermes/profiles/<name>/scripts/ for profile cron jobs and --monitor-script.";
        };

        plugins = mkOption {
          type = types.listOf types.package;
          default = [ ];
          description = "Directory-based Hermes plugin packages symlinked into the profile's `plugins/` dir.";
        };

        envFile = mkOption {
          # `str` rather than `path`: a Nix path literal would copy secret
          # contents into the world-readable /nix/store. Pass a runtime path
          # from sops-nix or agenix instead.
          type = types.nullOr types.str;
          default = null;
          description = ''
            Runtime path to a sops-nix or agenix `.env` file. Symlinked at
            `~/.hermes/profiles/<name>/.env` and loaded via systemd
            `EnvironmentFile` without ever entering `/nix/store`.
          '';
          example = literalExpression ''osConfig.sops.templates."hermes-profile-archiver-env".path'';
        };

        sandbox = mkOption {
          type = types.bool;
          default = false;
          description = ''
            When true, wrap profile execution in `bubblewrap` (`bwrap`) with an
            empty `$HOME` tmpfs so the profile cannot read `~/.ssh`, host
            secrets in `/run/secrets`, or other Hermes profiles.
          '';
        };

        sandboxWritablePaths = mkOption {
          type = types.listOf types.str;
          default = [ ];
          description = "Additional host directories bind-mounted read-write inside the `bwrap` sandbox.";
        };

        sandboxReadOnlyPaths = mkOption {
          type = types.listOf types.str;
          default = [ ];
          description = "Additional host directories bind-mounted read-only inside the `bwrap` sandbox.";
        };

        sandboxAllowDisplay = mkOption {
          type = types.bool;
          default = false;
          description = "Expose `/run/opengl-driver` inside the `bwrap` sandbox for headless Chromium / browser tools.";
        };

        gateway = {
          enable = mkEnableOption "systemd user gateway service for profile ${profileName}";

          extraArgs = mkOption {
            type = types.listOf types.str;
            default = [ ];
            description = "Extra arguments appended to `hermes -p <name> gateway`.";
          };
        };

        schedule = mkOption {
          type = types.nullOr types.str;
          default = null;
          description = "Optional systemd `OnCalendar` expression for scheduled one-shot runs.";
          example = "hourly";
        };

        schedulePrompt = mkOption {
          type = types.str;
          default = "Run your scheduled check and report only actionable findings.";
          description = "Prompt passed to `hermes-<name> -z` on each scheduled timer run.";
        };

        extraPackages = mkOption {
          type = types.listOf types.package;
          default = [ ];
          description = "Extra packages added to the wrapper and systemd unit PATH.";
        };

        dispatchTargets = mkOption {
          type = types.listOf types.str;
          default = [ ];
          description = ''
            Names of other enabled profiles whose `hermes-<target>` wrappers
            are added to this profile's wrapper and gateway unit `PATH`.
          '';
        };

        profileDir = mkOption {
          type = types.str;
          readOnly = true;
          default = "${hermesRoot}/profiles/${profileName}";
          description = "Computed `HERMES_HOME` directory for this profile.";
        };
      };
    };

  enabledProfiles = lib.filterAttrs (_: p: p.enable) cfg.profiles;

  mkProfileConfigFile =
    name: p:
    let
      merged = lib.recursiveUpdate {
        model = {
          default = p.model;
          inherit (p) provider;
          base_url = p.baseUrl;
        };
        webapp.enabled = false;
      } p.config;
    in
    yamlFormat.generate "hermes-profile-${name}-config.yaml" merged;

  mkProfileSoulFile =
    name: p:
    if p.soul == null then
      null
    else if builtins.isPath p.soul || lib.isStorePath p.soul then
      p.soul
    else
      pkgs.writeText "hermes-profile-${name}-SOUL.md" p.soul;

  # Convenience wrapper in PATH (`hermes-<name>`): pins HERMES_HOME explicitly
  # (ignoring any mutable `hermes profile use` state), strips ambient host
  # secrets when sandboxed, and supports clean one-shot invocation via
  # `hermes-<name> -z "<prompt>"` or interactive/subcommand passthrough.
  mkProfileWrapper =
    name: p:
    let
      targetWrappers = map (target: profileWrappers.${target}) p.dispatchTargets;
      wrapperPath =
        "${hermesBinDir}:${config.home.homeDirectory}/.local/bin:"
        + lib.makeBinPath (
          [
            pkgs.bash
            pkgs.coreutils
            pkgs.git
          ]
          ++ targetWrappers
          ++ p.extraPackages
        );

      sandboxScript = ''
        profile_dir=${lib.escapeShellArg p.profileDir}
        shared_skills=${lib.escapeShellArg p.sharedSkillsDir}
        mkdir -p "$profile_dir"

        bwrap_args=(
          --die-with-parent
          --unshare-pid
          --ro-bind /nix /nix
          --ro-bind /etc /etc
          --ro-bind-try /bin /bin
          --ro-bind-try /usr /usr
          --ro-bind-try /lib /lib
          --ro-bind-try /lib64 /lib64
          --ro-bind-try /run/current-system /run/current-system
          --ro-bind-try /run/systemd/resolve /run/systemd/resolve
          --ro-bind-try /run/nscd /run/nscd
          --dev /dev
          --tmpfs /dev/shm
          --proc /proc
          --tmpfs /tmp
          --tmpfs "$HOME"
          --dir "$HOME/.hermes"
          --dir "$HOME/.hermes/profiles"
          --ro-bind-try ${lib.escapeShellArg "${hermesRoot}/tools"} ${lib.escapeShellArg "${hermesRoot}/tools"}
          --ro-bind-try ${lib.escapeShellArg "${hermesRoot}/environments"} ${lib.escapeShellArg "${hermesRoot}/environments"}
          --ro-bind-try ${lib.escapeShellArg "${hermesRoot}/installs"} ${lib.escapeShellArg "${hermesRoot}/installs"}
          --bind "$profile_dir" "$profile_dir"
          --chdir "$profile_dir"
          --setenv HOME "$HOME"
          --setenv HERMES_HOME "$profile_dir"
          --setenv SSL_CERT_FILE /etc/ssl/certs/ca-bundle.crt
          --setenv PATH ${lib.escapeShellArg wrapperPath}
          --unsetenv HERMES_PROFILE
          --unsetenv OPENCODE_API_KEY
          --unsetenv OPENCODE_GO_API_KEY
          --unsetenv OPENROUTER_API_KEY
          --unsetenv DEEPSEEK_API_KEY
          --unsetenv QWEN_API_KEY
          --unsetenv QWEN_TOKEN_PLAN_API_KEY
          --unsetenv NANOGPT_API_KEY
          --unsetenv NANO_GPT_API_KEY
          --unsetenv GEMINI_API_KEY
          --unsetenv GOOGLE_GENERATIVE_AI_API_KEY
          --unsetenv GOOGLE_CLOUD_API_KEY
          --unsetenv GOOGLE_VERTEX_API_KEY
          --unsetenv CONTEXT7_API_KEY
          --unsetenv CLOUDFLARE_API_KEY
          --unsetenv CLOUDFLARE_API_TOKEN
          --unsetenv CLOUDFLARE_ACCOUNT_ID
          --unsetenv TELEGRAM_BOT_TOKEN
          --unsetenv GH_TOKEN
          --unsetenv GITHUB_TOKEN
          --unsetenv MCP_AUTH_TOKEN
          --unsetenv LLAMA_API_KEY
          --unsetenv TAVILY_API_KEY
          --unsetenv HERMES_DASHBOARD_BASIC_AUTH_PASSWORD
          --unsetenv HERMES_DASHBOARD_BASIC_AUTH_SECRET
        )

        # PM takes flock locks and writes process-lifetime lease files under
        # `$HERMES_HOME/installs/<id>/{locks,leases}` on startup; overlay
        # ephemeral tmpfs mounts there so the install tree stays read-only.
        for inst_dir in ${lib.escapeShellArg "${hermesRoot}/installs"}/*; do
          [ -d "$inst_dir" ] || continue
          [ -d "$inst_dir/locks" ] && bwrap_args+=(--tmpfs "$inst_dir/locks")
          [ -d "$inst_dir/leases" ] && bwrap_args+=(--tmpfs "$inst_dir/leases")
        done

        if [ -d "$shared_skills" ]; then
          bwrap_args+=(--ro-bind "$shared_skills" "$shared_skills")
        fi

        ${lib.optionalString (p.envFile != null) ''
          env_file=${lib.escapeShellArg p.envFile}
          if [ -r "$env_file" ]; then
            bwrap_args+=(--ro-bind "$env_file" "$env_file")
          fi
        ''}

        ${lib.concatMapStringsSep "\n" (dir: ''
          mkdir -p ${lib.escapeShellArg dir}
          bwrap_args+=(--bind ${lib.escapeShellArg dir} ${lib.escapeShellArg dir})
        '') p.sandboxWritablePaths}

        ${lib.concatMapStringsSep "\n" (dir: ''
          bwrap_args+=(--ro-bind-try ${lib.escapeShellArg dir} ${lib.escapeShellArg dir})
        '') p.sandboxReadOnlyPaths}

        ${lib.optionalString p.sandboxAllowDisplay ''
          bwrap_args+=(--ro-bind-try /run/opengl-driver /run/opengl-driver)
        ''}

        exec ${lib.getExe pkgs.bubblewrap} "''${bwrap_args[@]}" \
          ${lib.escapeShellArg hermesBin} "$@"
      '';

      unsandboxedScript = ''
        export HERMES_HOME=${lib.escapeShellArg p.profileDir}
        export SSL_CERT_FILE=/etc/ssl/certs/ca-bundle.crt
        unset HERMES_PROFILE
        export PATH=${lib.escapeShellArg wrapperPath}:"$PATH"
        exec ${lib.escapeShellArg hermesBin} "$@"
      '';
    in
    pkgs.writeShellApplication {
      name = "hermes-${name}";
      runtimeInputs = [
        pkgs.coreutils
      ]
      ++ lib.optional p.sandbox pkgs.bubblewrap;
      text = if p.sandbox then sandboxScript else unsandboxedScript;
    };

  profileWrappers = lib.mapAttrs mkProfileWrapper enabledProfiles;

  mkProfileSyncScript =
    name: p:
    let
      configFile = mkProfileConfigFile name p;
      soulFile = mkProfileSoulFile name p;
    in
    pkgs.writeShellApplication {
      name = "hermes-profile-${name}-sync";
      runtimeInputs = [
        pkgs.coreutils
        pkgs.findutils
      ];
      text = ''
        umask 077
        pdir=${lib.escapeShellArg p.profileDir}
        ${lib.optionalString (p.skills != [ ]) ''
          shared_skills=${lib.escapeShellArg p.sharedSkillsDir}
        ''}

        # Preserve mutable runtime state dirs (sessions, logs, memories,
        # workspace, cron, cache, state.db, scripts) while recreating
        # declarative files.
        mkdir -p "$pdir"/{sessions,logs,memories,skills,plugins,workspace,cron,cache,scripts}
        chmod 700 "$pdir"

        install -m 0600 ${lib.escapeShellArg "${configFile}"} "$pdir/config.yaml"

        ${
          if soulFile != null then
            ''
              install -m 0600 ${lib.escapeShellArg "${soulFile}"} "$pdir/SOUL.md"
            ''
          else
            ''
              rm -f "$pdir/SOUL.md"
            ''
        }

        # Secrets: symlink to the sops-nix / agenix runtime path so plaintext
        # secrets never enter /nix/store and never get duplicated on disk.
        ${
          if p.envFile != null then
            ''
              ln -sfn ${lib.escapeShellArg p.envFile} "$pdir/.env"
            ''
          else
            ''
              rm -f "$pdir/.env"
            ''
        }

        # Declarative plugins: remove old managed symlinks first so dropped
        # plugins disappear on rebuild.
        find "$pdir/plugins" -maxdepth 1 -type l -name 'nix-managed-*' -delete 2>/dev/null || true
        ${lib.concatMapStringsSep "\n" (plugin: ''
          ln -sfn ${lib.escapeShellArg "${plugin}"} "$pdir/plugins/nix-managed-${lib.getName plugin}"
        '') p.plugins}

        # Pruned skills: replace managed skill symlinks so each profile sees
        # only its declared skills while keeping shared skills single-sourced.
        # Restore u+w first in case an upstream skill sync copied read-only
        # trees into `$pdir/skills`.
        chmod -R u+w "$pdir/skills" 2>/dev/null || true
        rm -rf "$pdir/skills"
        mkdir -p "$pdir/skills"
        ${lib.concatMapStringsSep "\n" (skill: ''
          skill_spec=${lib.escapeShellArg skill}
          if [[ "$skill_spec" = /* ]]; then
            src="$skill_spec"
            dst="$pdir/skills/$(basename "$skill_spec")"
          else
            src="$shared_skills/$skill_spec"
            dst="$pdir/skills/$skill_spec"
          fi
          if [ -e "$src" ]; then
            mkdir -p "$(dirname "$dst")"
            ln -sfn "$src" "$dst"
          else
            echo "hermes-profile-${name}: skipping missing skill '$src'" >&2
          fi
        '') p.skills}

        # Profile cron scripts: copy (not symlink) so Hermes cron/monitor
        # paths never point into the read-only Nix store. Strip Nix's
        # 32-char store hash prefix so the installed name stays stable
        # (`vault-intake-pending.py`, not `<hash>-vault-intake-pending.py`)
        # and a monitor-script reference survives script updates.
        ${lib.concatMapStringsSep "\n" (
          script:
          let
            storeName = baseNameOf (toString script);
            stripped = builtins.match "[0-9a-z]{32}-(.+)" storeName;
            installedName = if stripped == null then storeName else builtins.head stripped;
          in
          ''
            install -m 0700 ${lib.escapeShellArg (toString script)} "$pdir/scripts/${installedName}"
          ''
        ) p.cronScripts}
      '';
    };

  mkGatewayService =
    name: p:
    let
      targetWrappers = map (target: profileWrappers.${target}) p.dispatchTargets;
      unitPath =
        "${hermesBinDir}:${config.home.homeDirectory}/.local/bin:"
        + lib.makeBinPath (
          [
            pkgs.bash
            pkgs.coreutils
            pkgs.git
          ]
          ++ targetWrappers
          ++ p.extraPackages
        );
    in
    {
      Unit = {
        Description = "Hermes Agent Gateway (profile: ${name})";
        After = [ "default.target" ];
      };
      Install.WantedBy = [ "default.target" ];
      Service = {
        Type = "simple";
        Environment = [
          "HERMES_HOME=${p.profileDir}"
          "SSL_CERT_FILE=/etc/ssl/certs/ca-bundle.crt"
          "PATH=${unitPath}"
        ];
        ExecStart = lib.escapeShellArgs (
          [
            hermesBin
            "-p"
            name
            "gateway"
          ]
          ++ p.gateway.extraArgs
        );
        WorkingDirectory = p.profileDir;
        Restart = "always";
        RestartSec = 5;
        UMask = "0077";
        NoNewPrivileges = true;
        PrivateTmp = true;
      }
      // lib.optionalAttrs (p.envFile != null) {
        # Prefix with `-` so the unit still boots cleanly if an optional
        # secret template has not yet been populated on a fresh host.
        EnvironmentFile = "-${p.envFile}";
      };
    };

  mkScheduledService = name: p: {
    Unit = {
      Description = "Hermes Agent scheduled run (profile: ${name})";
      After = [ "default.target" ];
    };
    Service = {
      Type = "oneshot";
      Environment = [
        "HERMES_HOME=${p.profileDir}"
      ];
      ExecStart = lib.escapeShellArgs [
        "${profileWrappers.${name}}/bin/hermes-${name}"
        "-z"
        p.schedulePrompt
      ];
      WorkingDirectory = p.profileDir;
      UMask = "0077";
      NoNewPrivileges = true;
      PrivateTmp = true;
    }
    // lib.optionalAttrs (p.envFile != null && !p.sandbox) {
      EnvironmentFile = "-${p.envFile}";
    };
  };

  mkScheduledTimer = name: p: {
    Unit = {
      Description = "Schedule for Hermes Agent profile ${name}";
    };
    Timer = {
      OnCalendar = p.schedule;
      Persistent = true;
      RandomizedDelaySec = "2m";
      Unit = "hermes-${name}-scheduled.service";
    };
    Install.WantedBy = [ "timers.target" ];
  };
in
{
  options.services.hermes = {
    hermesHome = mkOption {
      type = types.str;
      default = "${config.home.homeDirectory}/.hermes";
      defaultText = literalExpression ''"''${config.home.homeDirectory}/.hermes"'';
      description = "Root HERMES_HOME directory.";
    };

    hermesBin = mkOption {
      type = types.str;
      default = "hermes";
      description = "Path to the hermes launcher; home/hermes.nix overrides this with the pinned Nix package.";
    };

    settings = mkOption {
      type = deepConfigType;
      default = { };
      description = ''
        Declarative Hermes Agent settings deep-merged into `~/.hermes/config.yaml`
        on activation while preserving runtime GUI edits to non-declared keys.
      '';
    };

    profiles = mkOption {
      type = types.attrsOf (types.submodule profileModule);
      default = { };
      description = ''
        Declarative multi-profile specialist Hermes Agent instances under
        `~/.hermes/profiles/<name>/`.
      '';
    };

    profileWrappers = mkOption {
      type = types.attrsOf types.package;
      readOnly = true;
      internal = true;
      description = "Generated `hermes-<name>` wrapper packages keyed by profile name.";
    };
  };

  config = mkIf (enabledProfiles != { }) {
    services.hermes.profileWrappers = profileWrappers;

    home = {
      packages = lib.attrValues profileWrappers;

      activation = lib.mapAttrs' (
        name: p:
        let
          syncScript = mkProfileSyncScript name p;
        in
        lib.nameValuePair "hermesProfile-${name}" (
          lib.hm.dag.entryAfter [ "writeBoundary" "hermesAgentSetup" ] ''
            run ${lib.getExe syncScript}
          ''
        )
      ) enabledProfiles;
    };

    systemd.user = {
      services =
        (lib.mapAttrs' (name: p: lib.nameValuePair "hermes-${name}" (mkGatewayService name p)) (
          lib.filterAttrs (_: p: p.gateway.enable) enabledProfiles
        ))
        // (lib.mapAttrs' (
          name: p: lib.nameValuePair "hermes-${name}-scheduled" (mkScheduledService name p)
        ) (lib.filterAttrs (_: p: p.schedule != null) enabledProfiles));

      timers = lib.mapAttrs' (
        name: p: lib.nameValuePair "hermes-${name}-scheduled" (mkScheduledTimer name p)
      ) (lib.filterAttrs (_: p: p.schedule != null) enabledProfiles);
    };
  };
}
