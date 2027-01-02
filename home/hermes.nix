{
  config,
  osConfig,
  inputs,
  pkgs,
  lib,
  ...
}:

let
  isDesktop = osConfig.networking.hostName == "nixos-desktop";
  isPersistentServer = osConfig.networking.hostName == "nixos-server";
  isServer = builtins.elem osConfig.networking.hostName [
    "nixos-server"
    "nixos-server-ephemeral"
  ];
  hasHermes = isDesktop || isServer;
  # Runtime scripts must be materialized as their own store paths: in a flake,
  # ${./foo} resolves inside the flake source tree (/nix/store/...-source/...)
  # which is not part of the target system closure on remote installs, so
  # activation/scripts fail with "cannot stat" on a fresh host.
  hermesScriptsDir = builtins.path {
    path = ./hermes-scripts;
    name = "hermes-scripts";
  };
  kanbanDeadlinePy = builtins.path {
    path = ./kanban-deadline.py;
    name = "kanban-deadline.py";
  };
  vaultIntakePendingPy = builtins.path {
    path = ./hermes-scripts/vault-intake-pending.py;
    name = "vault-intake-pending.py";
  };
  # See `kanban.max_in_progress`: the lowest of the memory, provider and
  # cargo-lock ceilings on one ephemeral compute host.
  computeHostWorkerCeiling = 24;
  # Host-specific Hermes memory/concurrency sizing. The persistent host is a
  # Hetzner Cloud cx53 (16 vCPU / 32 GiB RAM / 320 GiB root): cap each worker
  # command at 4 GiB and run at most 12 workers (6 per profile) with 8 cargo
  # jobs, leaving ~8 GiB for the kernel/OS, CouchDB, and obsidian-vault-sync
  # plus the 50% zram swap while the gateway cgroup is capped at 24G. The
  # ephemeral nixos-server-ephemeral (32 vCPU / 128 GiB CCX53) and desktop
  # keep their existing large-host values unchanged.
  terminalLocalMemoryMaxMb =
    if isPersistentServer then
      "4096"
    else if isServer then
      "4096"
    else
      "2048";
  cargoBuildJobs =
    if isPersistentServer then
      "8"
    else if isServer then
      "12"
    else
      "2";
  bubblewrapMemoryMb = 4096;
  kanbanMaxInProgress =
    if isPersistentServer then
      12
    else if isServer then
      computeHostWorkerCeiling
    else
      18;
  kanbanMaxInProgressPerProfile =
    if isPersistentServer then
      6
    else if isServer then
      12
    else
      4;
  gatewayMemoryMax = if isPersistentServer then "24G" else "48G";
  # Official Hermes plugins pinned declaratively for features not bundled in
  # core. The `google` provider plugin is intentionally NOT symlinked here:
  # Hermes manages/updates its own writable copy under `~/.hermes/plugins/google`
  # and stages provider plugins via copytree, which fails with EACCES on
  # read-only (0555) Nix store symlinks.
  hermesOfficialPlugins = pkgs.fetchFromGitHub {
    owner = "NousResearch";
    repo = "hermes-official-plugins";
    rev = "006253fa6fd766b05461b44b28aa613111be701b";
    hash = "sha256-8jSGkItTePx4bQVsElOBHKvS6xr0tNe9JXsW+lp/pJI=";
  };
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
  # DISABLED (2026-12-22): the `muse-ember-fix` plugin (tool-continuation
  # rule appended for muse-ember* models) is no longer installed or enabled
  # anywhere, to test Ember without it. Source kept in
  # home/hermes-plugins/muse-ember-fix/ for re-enable; hermesPluginsEnable
  # strips "muse-ember-fix" from plugins.enabled on switch so live configs
  # drop it too. Re-enable: restore the runCommand binding below, add it to
  # declarativePlugins + the sandbox symlink + profile plugin lists, and
  # flip the yq map(select(...)) strip back to the ensure-on form.
  # Local `kanban-assignee-guard` plugin: `tool_request` middleware that
  # rewrites kanban_create assignee=default/blank from a worker to the caller's
  # own profile. Prompt wording alone let steward file t_5ecccc30 to the
  # interactive manager profile, which then dispatched a manager worker for a
  # specialist fix; this makes the rule structural. Source:
  # home/hermes-plugins/kanban-assignee-guard/.
  kanbanAssigneeGuardPlugin = pkgs.runCommand "kanban-assignee-guard" { } ''
    mkdir -p $out
    cp ${./hermes-plugins/kanban-assignee-guard/plugin.yaml} $out/plugin.yaml
    cp ${./hermes-plugins/kanban-assignee-guard/__init__.py} $out/__init__.py
  '';
  # Local `psychoscript` plugin: confined, resumable JavaScript bytecode VM
  # for Hermes Agent Code Mode. Source: home/hermes-plugins/psychoscript/.
  psychoscriptPlugin = pkgs.runCommand "psychoscript" { } ''
    mkdir -p $out
    cp ${./hermes-plugins/psychoscript/plugin.yaml} $out/plugin.yaml
    cp ${./hermes-plugins/psychoscript/__init__.py} $out/__init__.py
    cp ${./hermes-plugins/psychoscript/vm.py} $out/vm.py
    cp ${./hermes-plugins/psychoscript/search.py} $out/search.py
    cp ${./hermes-plugins/psychoscript/tool_display.py} $out/tool_display.py
    cp ${./hermes-plugins/psychoscript/README.md} $out/README.md
  '';
  # Hermes has no public plugin hook for tool-row previews, so the PsychoScript
  # command preview is wired into the host display layer (agent.display preview
  # builders + tools.tool_labels) through a lazy sitecustomize on PYTHONPATH -
  # the same sealed-venv shadowing approach as sounddevicePatched below.
  # tool_display.py does the static JS extraction; sitecustomize.py patches the
  # host modules the first time Hermes imports them.
  psychoscriptDisplaySitecustomize = pkgs.writeTextDir "sitecustomize.py" (
    builtins.replaceStrings [ "@module@" ] [ "${psychoscriptPlugin}/tool_display.py" ] (
      builtins.readFile ./hermes-display/sitecustomize.py
    )
  );
  # Local `tinyasr` plugin: local audio.cpp TinyASR GGUF transcription provider
  # with live streaming (replaces the OpenRouter-backed ember-stt provider).
  # Source: home/hermes-plugins/tinyasr/.
  tinyasrPlugin = pkgs.runCommand "tinyasr" { } ''
    mkdir -p $out
    cp ${./hermes-plugins/tinyasr/plugin.yaml} $out/plugin.yaml
    cp ${./hermes-plugins/tinyasr/__init__.py} $out/__init__.py
  '';
  # Upstream Hermes Agent as a real store path, pinned to the upstream main
  # lock rev in flake.nix (rolled every 4h by hermes-main-build on nixos-server).
  # Every fleet host runs this package; there is no writable
  # checkout or self-updating install.
  #
  # Upstream's Nix package never passes `version` to nix/hermes-agent.nix, so
  # install-stamp.json (and `hermes --version`) reports 0.0.0 and any plugin
  # with a `requires_hermes` gate refuses to install (the official `google`
  # provider plugin needs >= 0.23.6). Pass the release tag from the flake.lock
  # pin back in so the stamp names the release the pin points at.
  # Upstream `main` has no release ref to stamp (ref = "main" gives the
  # plugin `requires_hermes` gate nothing parseable). Stamp upstream's
  # pyproject version from the locked input tree, floored at the last
  # real release (1.0.8): upstream has not bumped pyproject since 1.0.6,
  # so stamping it verbatim makes `hermes --version` claim an older
  # release than the code actually is (and than the canary pin printed).
  # Raise the floor deliberately when upstream releases a newer tag.
  hermesPinVersion =
    let
      pyproject = builtins.readFile "${inputs.hermes-agent}/pyproject.toml";
      m = builtins.match ".*\nversion = \"([^\"]+)\".*" pyproject;
      parsed = if m != null then builtins.head m else "0.0.0";
      # builtins.split drops captured groups differently than lib.splitString;
      # use lib.splitString (lib is in scope) for plain dot splitting.
      nums = map (x: builtins.fromJSON x) (lib.splitString "." parsed);
      geFloor =
        let
          n = builtins.length nums;
        in
        if n == 0 then
          false
        else if (builtins.elemAt nums 0) != 1 then
          (builtins.elemAt nums 0) > 1
        else if n < 2 then
          false
        else if (builtins.elemAt nums 1) != 0 then
          (builtins.elemAt nums 1) > 0
        else if n < 3 then
          false
        else
          (builtins.elemAt nums 2) >= 8;
    in
    if geFloor then parsed else "1.0.8";
  xerjMemoryPlugin = pkgs.python314Packages.buildPythonPackage {
    pname = "hermes-memory-xerj";
    # Read the version from the pinned upstream pyproject so the derivation
    # metadata can never drift from the wheel it builds.
    version =
      (builtins.fromTOML (builtins.readFile "${inputs.hermes-memory-xerj}/pyproject.toml"))
      .project.version;
    pyproject = true;
    src = inputs.hermes-memory-xerj;
    build-system = [ pkgs.python314Packages.setuptools ];
    doCheck = false;
  };
  hermesPkgBase = inputs.hermes-agent.packages.${pkgs.stdenv.hostPlatform.system}.default.override {
    version = hermesPinVersion;
  };
  # sounddevice (voice extra) probes PortAudio through
  # ctypes.util.find_library, which is blind to /nix/store on NixOS, so
  # the import always fails with "PortAudio library not found" even with
  # LD_LIBRARY_PATH set (verified: find_library returns None for the
  # soname, the bare name, and absolute paths alike). The Python code
  # lives in the sealed hermes-agent-env venv derivation, so the fix
  # cannot patch the wrapper package output. Instead the gateway unit
  # (90-nix.conf) exports LD_LIBRARY_PATH and PYTHONPATH pointing at a
  # patched sounddevice.py that dlopens the store PortAudio directly;
  # PYTHONPATH shadows the venv copy for every Hermes process.
  hermesPkg = hermesPkgBase.overrideDerivation (old: {
    postInstall = (old.postInstall or "") + ''
      for bin in $out/bin/hermes $out/bin/hermes-agent $out/bin/hermes-acp; do
        if [ -e "$bin" ]; then
          wrapProgram "$bin" \
            --suffix PYTHONPATH : "${sounddevicePatched}" \
            --suffix PYTHONPATH : "${xerjMemoryPlugin}/${pkgs.python314.sitePackages}" \
            --suffix PYTHONPATH : "${psychoscriptDisplaySitecustomize}" \
            --suffix LD_LIBRARY_PATH : "${lib.getLib pkgs.portaudio}/lib"
        fi
      done
    '';
  });
  # Shadow loader (see hermesPkg note above). Built from
  # nixpkgs' own sounddevice wheel so it tracks the shipped version.
  # nixpkgs' python sounddevice already dlopens the store PortAudio by
  # absolute path (its loader is patched in nixpkgs); upstream's uv2nix
  # wheel is not, which is why the sealed venv import fails. Shadow the
  # venv copy with nixpkgs' loader via PYTHONPATH (gateway unit env +
  # the hermesPkg wrapper below). Only sounddevice.py is copied:
  # _sounddevice (cffi) resolves from the venv site-packages next on
  # sys.path, and both packages are 0.5.6.
  sounddevicePatched = pkgs.runCommand "hermes-sounddevice-patched" { } ''
    mkdir -p $out
    cp ${pkgs.python314Packages.sounddevice}/lib/python*/site-packages/sounddevice.py $out/sounddevice.py
    grep -q "dlopen('/nix/store" $out/sounddevice.py \
      || { echo "nixpkgs sounddevice loader is no longer store-patched; revisit hermes-sounddevice-patched" >&2; exit 1; }
  '';
  # RUSTC_WRAPPER for worker cargo builds. Every checkout now builds into its
  # own target/ (see the gateway unit), so a static SCCACHE_BASEDIRS in the
  # unit cannot normalize each dynamic .worktrees/t_<id> root: sccache hashes
  # absolute compilation paths, and a second checkout misses on the same
  # source unless the checkout root is stripped from the key. sccache reads
  # SCCACHE_BASEDIRS from the client environment per request, so derive the
  # checkout root from git here. The ~/.cargo and $HOME entries normalize
  # registry/dependency paths shared by every worktree.
  sccacheRustcWrapper = pkgs.writeShellApplication {
    name = "viewport-sccache-rustc";
    runtimeInputs = [
      pkgs.sccache
      pkgs.git
    ];
    text = ''
      root="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
      export SCCACHE_BASEDIRS="$root:''${CARGO_HOME:-$HOME/.cargo}:$HOME"
      exec sccache "$@"
    '';
  };
  # Native Hermes Desktop (Electron) app from the same upstream pin. Only
  # installed on the desktop host (see the isDesktop package list below);
  # it talks to that host's local gateway service, declared in this file.
  hermesDesktopPkg = inputs.hermes-agent.packages.${pkgs.stdenv.hostPlatform.system}.desktop;

  # Enforceable batch deadline. The plan's "60 minutes then stop" could not be
  # enforced because workers are detached `systemd-run --user --scope` units:
  # stopping the gateway leaves them running, and the board DB is the only
  # authority on which pids are workers. Sleep, then kill exactly those.
  kanbanDeadline = pkgs.writeShellApplication {
    name = "hermes-kanban-deadline";
    runtimeInputs = with pkgs; [
      coreutils
      systemd
      python3
    ];
    text = ''
      deadline="''${1:-3600}"
      board="''${2:-viewport}"
      echo "hermes-kanban-deadline: board '$board', stopping workers in ''${deadline}s"
      sleep "$deadline"
      # Unquoted on purpose: the optional third argument must vanish when
      # unset, not arrive as an empty argv entry argparse would reject.
      # shellcheck disable=SC2086
      exec ${pkgs.python3}/bin/python3 ${kanbanDeadlinePy} "$board" ''${3:-}
    '';
  };

  declarativePlugins = [
    bubblewrapPlugin
    advancedDelegationPlugin
    kanbanAssigneeGuardPlugin
    psychoscriptPlugin
    tinyasrPlugin
  ];
  # Viewport cron fleet scripts: declarative copies in home/hermes-scripts/,
  # copied into ~/.hermes/scripts by hermesAgentSetup below (rm -f then
  # install -m; Hermes cron rejects symlinks into /nix/store) so every Hermes
  # host (desktop + both servers) gets them from the flake instead of an
  # imperative rsync. Cron entries stay runtime state -- see
  # home/hermes-scripts/README.md.
  hermesCronScripts = [
    "fix-balancer.py"
    "nightly-cycle.py"
    "nightly-merge-watch.py"
    "autonomy-watch.py"
    "disk-guard.py"
    "worker-fallback.py"
    "model-policy.py"
    # Not a cron entry: the runbook-driven unfinished-card export/import
    # that carries the compute host's board back to the desktop before
    # teardown (docs/vultr-ephemeral-server.md). Deployed to desktop and servers
    # hosts like the rest; the /etc/hermes-role check keeps direction.
    "kanban-survival.py"
    # Shared worker branch-publish + follow-up model rule read by
    # fix-balancer.py and merge-train.sh.
    "worker-contract.md"
  ];
  emailMcp = import ./email-mcp.nix { inherit pkgs; };
  obsidianMcp = import ./obsidian-mcp.nix { inherit config pkgs; };
  calendarMcp = import ./google-calendar-mcp.nix { inherit config pkgs; };
  viewportMcp = import ./viewport-mcp.nix { inherit pkgs; };
  xerj = import ./xerj.nix { inherit lib pkgs osConfig; };
  cfCli = import ./cf.nix;
  commitTrailer = import ./commit-trailer.nix;
  followThrough = import ./follow-through.nix;
  buildGuidance = import ./build-guidance.nix;

  xerjGuidance = "\n\n" + xerj.guidanceMcpSearchOnly;
  obsidianGuidance = lib.optionalString isDesktop ("\n\n" + obsidianMcp.guidance);
  viewportGuidance = lib.optionalString isDesktop ("\n\n" + viewportMcp.guidance);

  # Applied to every agent turn, kanban workers included: narrow test runs
  # only, and no commit-time gates. CI is the gate for pushed work.
  workerPolicy = ''
    Proactive execution: this is a standing instruction, not a suggestion.
    When the user gives you a goal (fix X, assess Y, drain the queue), you
    OWN it end-to-end in this session: break it into tasks, assign them
    (kanban / delegate_task) to the right profiles/hosts, dispatch, and
    follow through to verified completion without waiting to be asked
    again at each step. Assign work BEFORE reporting status; never return
    a plan or a list of what could be done when you have the tools to
    start it. Keep at least one productive workstream moving at all
    times: if workers are idle and queued work exists, dispatch or
    unblock it; if a task blocks, route around it (reassign, retry,
    escalate) instead of stopping. Only pause to ask the user when a
    decision is genuinely theirs (destructive/irreversible, credentials,
    product/scope call) - and then ask ONE focused question with options.
    Report outcomes and blockers, not intentions.
    When creating Kanban cards, ALWAYS set an explicit specialist assignee
    (fixer/security/steward/scout/archiver/watcher/sandbox); NEVER assign to `default`, the
    interactive manager profile - a `kanban-assignee-guard` middleware
    rewrites blank/default assignees to the calling worker.
    Test scope: run only the tests that cover the code you changed - e.g.
    `cargo test -p <crate> <module>` or `node tests/<file>.test.js <module>`.
    Never run whole-suite sweeps (`cargo test --workspace`, `npm test`,
    `cargo clippy --all-targets`) and never loop over every shell module.
    Cargo target dir: every checkout builds into its own target
    directory (cargo's default `target/`). NEVER share one target
    directory between the main checkout and a worktree, or between two
    worktrees: cargo's unit hash for workspace crates is
    checkout-independent, so a shared directory lets mtime freshness
    link one tree's rlib into another (that poisoned the merge-train
    gate with E0004 at apply.rs:339 when a worker had an uncommitted
    Request variant). If CARGO_TARGET_DIR is set in your environment
    pointing outside the checkout you are in, unset it for that
    command; never pass `--target-dir` to another checkout. Repo
    AGENTS.md/docs that still mandate a shared dir are stale -- ignore
    them. On `Blocking waiting for file lock on build directory`, wait
    and retry. Stale worktree targets are reclaimed by the daily
    sweep-targets timer; sccache reuses unchanged compiles across
    worktrees (CARGO_INCREMENTAL=0 keeps worker compiles cacheable).
    NEVER run `cargo clean` against the main checkout's target and
    never touch source mtimes to force rebuilds: that nukes the
    artifacts the merge train is waiting on and defeats the cache.
    ${lib.optionalString isDesktop buildGuidance.guidance}Commit gates: commit with `git commit --no-verify`. Do not run the repo's
    pre-commit hook, whole-repo formatters, or repo-wide linters.
    Terminal execution: the direct `terminal` tool is disabled; execute shell
    commands through `psychoscript_execute` (discover via `tool_search` /
    `tool_describe` and invoke via `tool_call` if deferred) by calling
    `tools.shell.exec({ command: "...", cwd: "..." })` or
    `tools.terminal({ command: "..." })`.
    File operations: the direct `file` toolset (`read_file`, `write_file`,
    `patch`, `search_files`) is disabled on every profile. Do all file reads,
    searches, edits, creates, and deletes through `psychoscript_execute`:
    `const f = await tools.read_file({ path: "/abs/file" });`,
    `const hits = await tools.search_files({ pattern: "...", path: "..." });`,
    `const r = await tools.patch({ path: "/abs/file", old_string: "...", new_string: "..." });`,
    `const w = await tools.write_file({ path: "/abs/new", content: "..." });`,
    and `await tools.shell.exec({ command: "rm -- /abs/file" });` for deletes.
    Use `tools.patch` for every edit (fuzzy matching, syntax guards, unified
    diff) -- never sed/awk/heredoc rewrites -- and read the target file first.
  '';

  delegationPolicy = ''
    Delegation routes: `quick` (Nous `meta/muse-ember-1.1`, with
    multi-provider fallbacks) and `workhorse` (Nous
    `deepseek/deepseek-v4.1-flash-1214`, flat 1M context) are the defaults
    for subagents. `intelligent` (Nous `google/gemini-helium`),
    `frontier` (Nous `google/gemini-4-neon`), and `local` (Qwen4 35B-A3B
    UD-IQ4_XS on nixos-desktop) must NEVER be selected autonomously - use them
    only when the user explicitly asks for that route in the current
    conversation, or has approved that specific task for that route. If a
    task seems to need one, ask first; do not route and report after.
  '';

  agentGuidance =
    followThrough.guidance
    + "\n\n"
    + emailMcp.policy
    + cfCli.guidance
    + commitTrailer.guidance
    + xerjGuidance
    + obsidianGuidance
    + viewportGuidance
    + "\n\n"
    + workerPolicy
    + delegationPolicy;

  # Legacy bundled and official-optional skills synced by older Hermes builds
  # that are no longer wanted. Removed via home.activation because older store
  # copies kept read-only (0555) permissions that block in-app deletion.
  legacySkillsToDelete = [
    "autonomous-ai-agents/hermes-terminal-backend-plugins"
    "autonomous-ai-agents/merge-reconciler"
    "autonomous-ai-agents/opencode"
    "autonomous-ai-agents/opencode-to-hermes-import"
    "autonomous-ai-agents/subagent-driven-plan-execution"
    "creative/ascii-art"
    "creative/blender-rendering"
    "creative/comfyui"
    "creative/design-md"
    "creative/excalidraw"
    "creative/pretext"
    "creative/sketch"
    "creative/touchdesigner-mcp"
    "github/codebase-inspection"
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
    "security/bug-bounty-program-selection"
    "smart-home/openhue"
    "software-development/amdgpu-hang-capture"
    "software-development/android-linux-terminal-vm"
    "software-development/bluetooth-ble-recon"
    "software-development/expo-standalone-apk"
    "software-development/godot-mcp-project"
    "software-development/hermes-agent-skill-authoring"
    "software-development/inspecting-hermes-desktop-dom"
    "software-development/node-inspect-debugger"
    "software-development/plan"
    "software-development/python-debugpy"
    "software-development/terminal-skills-daily"
    "web/blocked-page-recovery"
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
  inherit (config.services.hermes) hermesHome hermesBin;
  hermesUpstreamRoot = "${hermesPkg}/share/hermes-agent";
  skillsWorkTree = "/home/codebam/Documents/git/hermes-skills";

  skillsBackup = pkgs.writeShellApplication {
    name = "hermes-skills-backup";
    runtimeInputs = with pkgs; [
      coreutils
      findutils
      git
    ];
    text = ''
      upstream=${lib.escapeShellArg hermesUpstreamRoot}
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
      ln -sfn ${lib.escapeShellArg "${bubblewrapPlugin}"} "$pdir/plugins/nix-managed-bubblewrap"
      ln -sfn ${lib.escapeShellArg "${advancedDelegationPlugin}"} "$pdir/plugins/nix-managed-advanced-delegation"
      ln -sfn ${lib.escapeShellArg "${kanbanAssigneeGuardPlugin}"} "$pdir/plugins/nix-managed-kanban-assignee-guard"
      ln -sfn ${lib.escapeShellArg "${psychoscriptPlugin}"} "$pdir/plugins/nix-managed-psychoscript"
      ln -sfn ${lib.escapeShellArg "${tinyasrPlugin}"} "$pdir/plugins/nix-managed-tinyasr"

      if [ -f "$base_env" ]; then
        tmp_env=$(mktemp "$pdir/.env.XXXXXX")
        grep -Ev '^(TELEGRAM_|HERMES_DASHBOARD_)' "$base_env" > "$tmp_env" || true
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
          | del(.mcp_servers)
          | .platform_toolsets = {
              "cli": ["web", "skills", "delegation", "tool_search", "psychoscript"],
              "gui": ["web", "skills", "delegation", "tool_search", "psychoscript"],
              "telegram": ["web", "skills", "delegation", "tool_search", "psychoscript"]
            }
          | .agent.disabled_toolsets = [
              "terminal", "file", "browser", "vision", "computer_use", "image_gen", "tts",
              "memory", "session_search", "skills_hub", "cronjob"
            ]
          | .agent.reasoning_effort = "high"
          | .terminal = ($base.terminal * ($cur.terminal // {}))
          | .terminal.backend = ($cur.terminal.backend // "bubblewrap")
          | .plugins.entries.bubblewrap = ($base.plugins.entries.bubblewrap * ($cur.plugins.entries.bubblewrap // {}))
          | .plugins.entries.bubblewrap.settings.profile = "network"
          | .webapp.enabled = false
        ' "$base_cfg" "$pdir/config.yaml" > "$tmp_cfg"
      else
        yq '
          del(.mcp_servers)
          | .platform_toolsets = {
              "cli": ["web", "skills", "delegation", "tool_search", "psychoscript"],
              "gui": ["web", "skills", "delegation", "tool_search", "psychoscript"],
              "telegram": ["web", "skills", "delegation", "tool_search", "psychoscript"]
            }
          | .agent.disabled_toolsets = [
              "terminal", "file", "browser", "vision", "computer_use", "image_gen", "tts",
              "memory", "session_search", "skills_hub", "cronjob"
            ]
          | .agent.reasoning_effort = "high"
          | .terminal.backend = "bubblewrap"
          | .plugins.entries.bubblewrap.settings.profile = "network"
          | .webapp.enabled = false
        ' "$base_cfg" > "$tmp_cfg"
      fi
      chmod 600 "$tmp_cfg"
      mv "$tmp_cfg" "$pdir/config.yaml"
    '';
  };

  # Bot Desktop (`hermes computer-use screen`): TigerVNC Xvnc + Xfce core
  # (deliberately not xfce4-session/screensaver/power-manager, which lock or
  # prompt a headless screen), the X11/D-Bus/shell utilities launcher.sh execs
  # under the gateway unit's minimal PATH, xfconf for D-Bus settings activation,
  # basic dark theme/icon assets, and native Chromium. `cua-driver` is installed
  # and updated by Hermes PM (`~/.hermes/tools`) using `programs.nix-ld.libraries`.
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
    botScreenBrowser
  ];

  # Native Chromium wrapper for Hermes `browser_exec` and Bot Desktop's dock:
  # Hermes's PM-downloaded Chrome-for-Testing binary is unpatched for NixOS
  # (fails with missing libglib-2.0.so.0), while nixpkgs' chromium
  # carries its full runtime closure. Placing product_logo_48.png beside the
  # wrapper lets bots/desktop/launcher.sh render a real dock icon instead of
  # falling back to an absent `internet-web-browser` icon name.
  botScreenBrowser = pkgs.runCommand "hermes-bot-chromium" { } ''
    mkdir -p $out/bin
    cat > $out/bin/hermes-chromium <<'EOF'
    #!${pkgs.runtimeShell}
    exec ${lib.getExe pkgs.chromium} "$@"
    EOF
    chmod +x $out/bin/hermes-chromium
    ln -s ${pkgs.chromium}/share/icons/hicolor/48x48/apps/chromium.png $out/bin/product_logo_48.png
  '';

  # Convenience CLI wrapper for the default ("Hermes") delegator profile so
  # `hermes-delegator -z "..."` explicitly pins HERMES_HOME to ~/.hermes
  # regardless of any sticky `hermes profile use` state.
  delegatorWrapper = pkgs.writeShellApplication {
    name = "hermes-delegator";
    runtimeInputs = [ pkgs.coreutils ];
    text = ''
      export HERMES_HOME=${lib.escapeShellArg hermesHome}
      export SSL_CERT_FILE=/etc/ssl/certs/ca-bundle.crt
      unset HERMES_PROFILE
      exec ${lib.escapeShellArg hermesBin} "$@"
    '';
  };

  # Deep-merge declarative Nix settings into `~/.hermes/config.yaml`: Nix keys
  # win while runtime GUI edits (update channel, UI preferences, `_config_version`)
  # are preserved across rebuilds.
  configMergeScript = pkgs.writeScript "hermes-config-merge" ''
    #!${pkgs.python3.withPackages (ps: [ ps.ruamel-yaml ])}/bin/python3
    import json, sys
    from pathlib import Path
    from ruamel.yaml import YAML

    yaml = YAML(typ="safe", pure=True)
    yaml.version = (1, 1)
    yaml.default_flow_style = False
    yaml.sort_base_mapping_type_on_output = False

    nix_json, config_path = sys.argv[1], Path(sys.argv[2])

    with open(nix_json) as f:
        nix = json.load(f)

    existing = {}
    if config_path.exists():
        with open(config_path) as f:
            existing = yaml.load(f) or {}

    def deep_merge(base, override):
        result = dict(base)
        for k, v in override.items():
            if k in result and isinstance(result[k], dict) and isinstance(v, dict):
                result[k] = deep_merge(result[k], v)
            else:
                result[k] = v
        return result

    merged = deep_merge(existing, nix)

    # `model` carries the active route only. A stale per-model snapshot written
    # by the Settings page (`model.context_length` / `model.supports_vision`)
    # survives the merge and wins over every `custom_providers[].models.<id>`
    # entry at agent startup, pinning the main model to the previous model's
    # window (e.g. 1M instead of SubQ Savant's 4M). Drop the snapshot unless
    # this Nix config declares it.
    merged_model = merged.get("model")
    declared_model = nix.get("model") if isinstance(nix.get("model"), dict) else {}
    if isinstance(merged_model, dict):
        for key in ("context_length", "supports_vision"):
            if key not in declared_model:
                merged_model.pop(key, None)

    with open(config_path, "w") as f:
        yaml.dump(merged, f)
  '';

  generatedConfig = pkgs.writeText "hermes-config.json" (
    builtins.toJSON config.services.hermes.settings
  );

  hermesEnv = {
    # Standalone Python from Hermes PM compiles OpenSSL with a non-NixOS
    # OPENSSLDIR; point it at NixOS's system CA bundle so TLS works everywhere.
    SSL_CERT_FILE = "/etc/ssl/certs/ca-bundle.crt";
    TERMINAL_LOCAL_MEMORY_MAX_MB = terminalLocalMemoryMaxMb;
    CARGO_BUILD_JOBS = cargoBuildJobs;
  }
  // lib.optionalAttrs osConfig.services.hermes.telegramGateway {
    # Telegram in webhook mode on the telegramGateway host ONLY (see
    # modules/system/hermes-role.nix): Telegram pushes updates to
    # webhook.codebam.ca (Cloudflare Tunnel, see
    # persistent-server/configuration/cloudflared.nix) which terminates
    # directly at the gateway webhook listener on 127.0.0.1:8443 (no nginx
    # hop: nginx answered these deliveries with empty 400s while direct
    # requests to the listener succeed). The bot
    # token and webhook secret ride the sops hermes-env; no public ports are
    # opened (cloudflared is outbound-only). Only the explicit
    # services.hermes.telegramGateway host serves Telegram;
    # nixos-server owns it now, while the desktop keeps role=messaging for
    # the merge/cron scheduling scripts with telegramGateway=false.
    TELEGRAM_ALLOWED_USERS = "69148517";
    TELEGRAM_HOME_CHANNEL = "69148517";
    TELEGRAM_HOME_CHANNEL_NAME = "Sean";
    TELEGRAM_WEBHOOK_URL = "https://webhook.codebam.ca/telegram";
    TELEGRAM_WEBHOOK_HOST = "127.0.0.1";
    TELEGRAM_WEBHOOK_PORT = "8443";
  };

  hermesEnvBase = pkgs.writeText "hermes-env-base" (
    lib.concatStringsSep "\n" (lib.mapAttrsToList (k: v: "${k}=${v}") hermesEnv) + "\n"
  );

  envMergeScript = pkgs.writeShellScript "hermes-env-merge" ''
    set -eu
    dest="$1"
    mode="$2"
    shift 2
    install -m "$mode" ${hermesEnvBase} "$dest"
    for file in "$@"; do
      if [ -r "$file" ]; then
        printf '\n' >> "$dest"
        cat "$file" >> "$dest"
      else
        echo "hermes-agent: WARNING cannot read environmentFile $file" >&2
      fi
    done
  '';

  delegatorSoul = pkgs.writeText "hermes-SOUL.md" ''
    You are `delegator`, the single routing entry point for specialist Hermes profiles.

    Execution rules:
    - Execute tool calls directly. Never narrate a plan or stop before dispatching.
    - Never inspect `~/.hermes/profiles/*/.env`, `/run/secrets`, `~/.ssh`, or host files.
    - Split ephemeral work from durable Kanban work:
      - Use `delegate_task` (`option="quick"`) for quick single-turn lookups,
        parallel read-only research, or short sub-tasks whose result stays in
        this chat and needs no board history or worktree.
      - Use the Kanban board (`kanban_create`) for work that edits a repo
        (worktree), crosses specialist boundaries, runs asynchronously, has
        parent-child dependencies, or requires human review.
    - Specialist roster (ALWAYS pass an explicit specialist assignee, never `default`):
      - `fixer`: code edits inside a git worktree, narrow test gates, pushes `wt/<id>`.
      - `steward`: read-only infrastructure/service health inspection and ops plans.
      - `scout`: read-only repo/PR/feed triage and research.
      - `archiver`: sandboxed URL/note ingestion into `~/Documents/notes/Intake/`.
      - `watcher`: sandboxed browser/computer-use QA for web targets without APIs.
      - `sandbox`: bubblewrap-confined exploratory runs (no personal MCP access).
    - Every Kanban card body must include three concrete sections so workers
      never wander:
      - **Scope:** exact repo/paths/URLs allowed and explicit non-goals.
      - **Artifact:** target branch (`wt/<id>`), file path, or PR to produce.
      - **Exit Criteria:** exact commands/checks that must pass and be reported
        in `kanban_complete`/`kanban_request_review` `metadata`.
      - For CI-gated GitHub PR cards, set `completion_contract = "OWNER/REPO"`.
    - Board workflow settings on this host: `review` is human/manager-gated
      (`review_dispatch: false`) and `triage` is manual parking
      (`auto_decompose: false`).
    - Dispatch with `hermes kanban dispatch` via `psychoscript_execute`
      (`tools.shell.exec({ command: "hermes kanban dispatch" })`; the gateway
      dispatcher also picks tasks up automatically), follow with `kanban_show`
      / `kanban_list`, and return the worker's verified result concisely.
    - Direct file tools are disabled: read, search, and patch files through
      `psychoscript_execute` (`tools.read_file`, `tools.search_files`,
      `tools.patch`, `tools.write_file`; `tools.shell.exec` for `rm`/`mv`).
      Use `tools.patch` for edits.
    - If a request spans multiple specialists, decompose one wave at a time
      (passing artifact paths rather than guessed prose) and combine their
      summaries briefly.
  '';

  # Deterministic pre-check for `steward`: runs hourly on the desktop with zero
  # LLM tokens while healthy. Only wakes `hermes-steward -z` and alerts
  # Telegram (via `hermes send --to telegram`) when a failed systemd unit,
  # high disk usage (>= 90%), or failed local service health probe represents a
  # new finding or a 6-hour reminder. Replaces blind hourly `steward` and
  # twice-daily `scout` LLM timers that burned tokens into journald.
  stewardHealthCheck = pkgs.writeShellApplication {
    name = "hermes-steward-check";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.curl
      pkgs.gawk
      pkgs.systemd
      config.services.hermes.profileWrappers.steward
    ];
    text = ''
      set -euo pipefail

      state_dir="$HOME/.hermes/cache/scratch"
      state_file="$state_dir/steward-check.state"
      mkdir -p "$state_dir"

      findings=""
      append_finding() {
        findings="''${findings}$1"$'\n'
      }

      sys_failed=$(systemctl --failed --no-legend --plain 2>/dev/null || true)
      if [ -n "$sys_failed" ]; then
        append_finding "SYSTEM FAILED UNITS:"
        append_finding "$sys_failed"
      fi

      user_failed=$(systemctl --user --failed --no-legend --plain 2>/dev/null || true)
      if [ -n "$user_failed" ]; then
        append_finding "USER FAILED UNITS:"
        append_finding "$user_failed"
      fi

      disk_warn=$(df -P / /persistent 2>/dev/null | awk 'NR>1 {
        gsub(/%/, "", $5);
        if ($5+0 >= 90 && !seen[$1]++) printf "%s (%s): %s%% used (%s KB avail)\n", $6, $1, $5, $4
      }')
      if [ -n "$disk_warn" ]; then
        append_finding "DISK USAGE >= 90%:"
        append_finding "$disk_warn"
      fi

      check_http() {
        local label=$1
        local url=$2
        local ok_re=$3
        local code
        code=$(curl -sS -o /dev/null -w '%{http_code}' --max-time 5 "$url" 2>/dev/null || echo "000")
        if [[ ! "$code" =~ ^($ok_re)$ ]]; then
          append_finding "HTTP PROBE FAILED: $label ($url) -> HTTP $code"
        fi
      }

      check_http "hermes-webapp" "http://127.0.0.1:9119/" "200|302|401"
      check_http "xerj" "${xerj.url}/" "200"
      check_http "searxng" "http://127.0.0.1:8081/" "200"
      check_http "llama-cpp" "http://127.0.0.1:8080/health" "200"

      if [ -z "$findings" ]; then
        rm -f "$state_file"
        exit 0
      fi

      fp=$(printf '%s' "$findings" | sha256sum | awk '{print $1}')
      now=$(date +%s)
      if [ -f "$state_file" ]; then
        read -r last_ts last_fp < "$state_file" || true
        if [ "''${last_fp:-}" = "$fp" ] && [ $((now - ''${last_ts:-0})) -lt 21600 ]; then
          exit 0
        fi
      fi
      printf '%s %s\n' "$now" "$fp" > "$state_file"

      prompt=$(printf 'Deterministic host health check detected issues:\n\n%s\nDiagnose root cause concisely and propose exact read-only or confirmation-gated remediation commands. Do NOT execute any mutating commands.' "$findings")
      diagnosis=$(hermes-steward -z "$prompt" 2>/dev/null || true)
      if [ -z "$diagnosis" ] || [ "$diagnosis" = "NO_REPLY" ]; then
        body="$findings"
      else
        body="$diagnosis"
      fi

      ${lib.optionalString osConfig.services.hermes.telegramGateway ''
        printf '%s\n' "$body" |           HERMES_HOME=${lib.escapeShellArg hermesHome}           SSL_CERT_FILE=/etc/ssl/certs/ca-bundle.crt           ${lib.escapeShellArg hermesBin} send --to telegram --subject "[steward] Host health alert" --file - || true
      ''}
      ${lib.optionalString isDesktop ''
        ${pkgs.libnotify}/bin/notify-send -u critical "[steward] Host health alert" "$(printf '%s' "$body" | head -c 500)" 2>/dev/null || true
      ''}
      printf '%s\n' "$body" >&2
    '';
  };

  gatewayPath =
    "${hermesPkg}/bin:${config.home.homeDirectory}/.local/bin:"
    + lib.makeBinPath (
      [
        pkgs.bash
        pkgs.coreutils
        pkgs.curl
        pkgs.findutils
        pkgs.git
        pkgs.gnutar
        pkgs.gzip
        pkgs.xz
        pkgs.which
        pkgs.uv
        pkgs.nodejs_latest
        pkgs.sccache
        pkgs.pnpm
        pkgs.ripgrep
        pkgs.ffmpeg
        pkgs.openssh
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
      ++ lib.attrValues config.services.hermes.profileWrappers
    );
in
{
  imports = [
    ./hermes-profiles.nix
    ./trader.nix
  ];

  # Fully declarative Hermes: every host runs the Nix-built package pinned in
  # flake.nix (upstream main lock rev), with settings, MCP servers, SOUL.md, sops
  # secrets, specialist profiles, plugins, and the gateway systemd unit all
  # declared here. There is no writable checkout or self-updater. Interactive
  # CLI, Webapp gateway, and delegator run on nixos-desktop, nixos-server, and
  # nixos-server-ephemeral; Telegram (webhook via webhook.codebam.ca) runs on
  # persistent nixos-server only (services.hermes.telegramGateway = true).
  #
  # `settings` and `hermesBin` share this one `services.hermes` set, with
  # `profiles` left as a separate dotted key below: statix's repeated_keys lint
  # false-positives on three top-level dotted assignments sharing a first
  # component (including on its own suggested `services = { hermes.* }` form),
  # so keep at most two top-level entries whose first component is `services`.
  services.hermes = {
    settings = lib.mkIf hasHermes {
      # All MCP servers are scoped to specialist profiles:
      # email-mcp, google-calendar, obsidian, and viewport -> `assistant`
      # xerj -> `fixer`
      mcp_servers = { };
      webapp = {
        enabled = true;
        host = "127.0.0.1";
        port = 9119;
        # Tailnet-only on every host: Tailscale Serve (443) -> loopback nginx
        # /hermes/ -> 127.0.0.1:9119. There is deliberately no public hostname.
        public_url = "https://${osConfig.networking.hostName}.tail7d7a2.ts.net/hermes";
      };
      custom_providers = [
        {
          name = "kimi-coding-plan";
          base_url = "https://api.kimi.ai/coding/v1";
          key_env = "KIMI_API_KEY";
          api_mode = "chat_completions";
          model = "k3.2-flash";
          extra_body = {
            reasoning_effort = "high";
          };
          # Every model id served on this coding-plan endpoint (from its live
          # /models catalog), so the model picker offers all of them even before
          # live discovery finishes rather than only k3.2-flash.
          models = {
            "k3.2-flash" = {
              context_length = 1048576;
              supports_vision = true;
            };
            "k3.1-pro" = {
              context_length = 1048576;
              supports_vision = true;
            };
            "k3.1-pro-highspeed" = {
              context_length = 1048576;
              supports_vision = true;
            };
            "k3" = {
              context_length = 1048576;
              supports_vision = true;
            };
            "k3-256k" = {
              context_length = 262144;
              supports_vision = true;
            };
            "kimi-for-coding" = {
              context_length = 1048576;
              supports_vision = true;
            };
            "kimi-for-coding-highspeed" = {
              context_length = 262144;
              supports_vision = true;
            };
          };
        }
        {
          # SubQ Savant subscription (https://docs.subq.ai). Uses the Responses
          # API endpoint (https://docs.subq.ai/endpoints/responses-api/) via
          # Hermes api_mode codex_responses; Savant always reasons and has a
          # 4M-token context with image input.
          # The default uses the `-latest` alias so new Savant releases need no
          # config edit. Static model list: /v1/models also lists Snap models
          # that only work on the Decisions API, so discovery would offer
          # unusable ids here.
          name = "subq";
          base_url = "https://api.subq.ai/v1";
          key_env = "SUBQ_API_KEY";
          api_mode = "codex_responses";
          model = "subq-savant-latest";
          discover_models = false;
          # No extra_body: Responses controls effort via reasoning.effort
          # (set per-model by agent.reasoning_overrides below), and Hermes
          # merges extra_body verbatim, so a Chat Completions
          # reasoning_effort field would be a stray invalid top-level field.
          models = {
            "subq-savant-1.5" = {
              reasoning_efforts = [
                "low"
                "high"
                "max"
              ];
              context_length = 4000000;
              supports_reasoning = true;
              supports_tools = true;
              supports_vision = true;
            };
            "subq-savant-1.4" = {
              reasoning_efforts = [
                "low"
                "high"
                "max"
              ];
              context_length = 4000000;
              supports_reasoning = true;
              supports_tools = true;
              supports_vision = true;
            };
            "subq-savant-latest" = {
              reasoning_efforts = [
                "low"
                "high"
                "max"
              ];
              context_length = 4000000;
              supports_reasoning = true;
              supports_tools = true;
              supports_vision = true;
            };
          };
        }
      ];
      # Manager/chat route only: SubQ Savant (`subq-savant-latest`, 4M context,
      # subscription) is the default and leads the fallback chain ahead of the
      # DeepSeek routes. Delegation routes below intentionally keep their own
      # models.
      model = {
        # Name the SubQ endpoint here so context-window auto-detection (and the
        # dashboard's /api/model/info probe) can route-match custom_providers and
        # pick up the per-model 4M context_length. Do NOT add model.context_length
        # here: a top-level override wins over the per-model entry at agent startup.
        base_url = "https://api.subq.ai/v1";
        default = "subq-savant-latest";
        provider = "custom:subq";
      };
      fallback = {
        # Opt in to fallback_providers on Nous daily usage-window 402 (#161288)
        # so turns walk the fallback chain and bench Nous until reset_at.
        on_usage_window = true;
      };
      fallback_providers = [
        {
          provider = "qwen-token-plan";
          model = "deepseek-v4.1-flash-1214";
        }
        {
          provider = "deepseek";
          model = "deepseek-flash";
        }
        {
          provider = "openrouter";
          model = "deepseek/deepseek-v4.1-flash-1214";
        }
        {
          provider = "nano-gpt";
          model = "deepseek/deepseek-v4-flash-latest";
        }
        {
          provider = "llama-cpp";
          model = "qwen4-35b-a3b";
        }
      ];
      # Local audio.cpp TinyASR GGUF STT (the native `tinyasr` plugin in
      # home/hermes-plugins/tinyasr reads the GGUF that pirateface fetched into
      # the HuggingFace cache). `streaming = true` enables live transcription:
      # the plugin re-runs TinyASR over the growing PCM buffer for partial
      # transcripts and once over the full utterance when the user stops. Local
      # faster-whisper stays configured as the fallback (the `stt-whisper`
      # extra is installed in the PM venv and the model pre-fetched into the
      # HuggingFace cache; ctranslate2 has no ROCm backend, so pin cpu/int8;
      # `small` on desktop, `base` on the tight-root server).
      stt = {
        enabled = true;
        provider = "tinyasr";
        streaming = true;
        language = "en";
        local = {
          model = if isDesktop then "small" else "base";
          device = "cpu";
          compute_type = "int8";
          vad = true;
          # Free the model after 15 idle minutes instead of pinning ~0.5-1 GB.
          unload_after_idle_seconds = 900;
        };
      };
      agent = {
        environment_hint = agentGuidance;
        coding_instructions = agentGuidance;
        # Ember 1.1 is the everyday chat loop; `max` added ~11s of
        # pre-token latency and thinking-token burn for little gain.
        # Specialists keep their own `high`/`medium` tiers (see
        # specialistBaseConfig and the per-profile overrides).
        reasoning_effort = "low";
        # Responses API effort is reasoning.effort, not the removed Chat
        # Completions extra_body field; pin Savant to high per model slug.
        reasoning_overrides = {
          "subq-savant-latest" = "high";
          "subq-savant-1.5" = "high";
          "subq-savant-1.4" = "high";
        };
        # Skills self-improvement re-enabled (2026-12-13): creation nudges every
        # 5 tool-iters; curator consolidates daily with no idle gate. The
        # `skills` toolset is enabled via the platform_toolsets allowlist below
        # (cli/gui/telegram) -- `disabled_toolsets` alone cannot enable it,
        # because a set allowlist excludes every unlisted toolset, skill_manage
        # included. `skills_hub` (the remote hub), direct `terminal`, and the
        # `file` toolset remain disabled (`terminal` and `file` are replaced by
        # `psychoscript`); everything else (browser, vision, image_gen, tts,
        # memory, session_search, tool_search, psychoscript) is enabled via
        # disabled_toolsets + the allowlist.
        disabled_toolsets = [
          "skills_hub"
          "terminal"
          "file"
        ];
      };
      display = {
        # Pin the CLI/TUI skin declaratively so activation preserves it.
        skin = "slate";
        pet = {
          enabled = true;
          slug = "tuxterm";
        };
      };
      skills = {
        creation_nudge_interval = 5;
      };
      # Curator settings live in the TOP-LEVEL curator section: the runtime
      # reader (_read_config_section("curator")) ignores skills.curator.*.
      curator = {
        enabled = true;
        interval_hours = 24;
        min_idle_hours = 0;
        consolidate = true;
      };
      # Self-improvement forks (curator consolidation + background skill/memory
      # review) run on an auxiliary model, not the main chat model. Unset, they
      # inherit model.provider/model, and the curator fork does not inherit
      # fallback_providers, so consolidation never completed. Pin both slots to
      # the fleet's OpenRouter DeepSeek entry (same as the default
      # above; no new credential).
      auxiliary = {
        curator = {
          provider = "openrouter";
          model = "meta/muse-ember-1.1";
        };
        background_review = {
          provider = "openrouter";
          model = "meta/muse-ember-1.1";
        };
      };
      platform_toolsets = {
        cli = [
          "web"
          "kanban"
          "skills"
          "delegation"
          "computer_use"
          "memory"
          "browser"
          "vision"
          "image_gen"
          "tts"
          "session_search"
          "tool_search"
          "psychoscript"
        ];
        gui = [
          "web"
          "kanban"
          "skills"
          "delegation"
          "computer_use"
          "memory"
          "browser"
          "vision"
          "image_gen"
          "tts"
          "session_search"
          "tool_search"
          "psychoscript"
        ];
        telegram = [
          "web"
          "kanban"
          "skills"
          "delegation"
          "computer_use"
          "tool_search"
          "psychoscript"
        ];
      };
      # Live-desk CUA: native Wayland backend against the user's Viewport
      # session (pure Wayland now; the bot screen :20 is separate). Without
      # this the driver probes X11-only and sees zero windows.
      computer_use.native_wayland = true;
      web = {
        # `deepseek-search-fetch` (enabled in plugins.enabled, in the default
        # profile's plugins dir) is a web *backend* provider, not a tool: it
        # only serves web_search/web_extract when the `web` toolset is in
        # platform_toolsets and these keys name its provider. Only
        # nixos-server has the plugin, so the other hosts keep their old
        # backends (desktop: local SearXNG for search, tavily for extract).
        search_backend =
          if isDesktop then
            "searxng"
          else if isPersistentServer then
            "deepseek"
          else
            "tavily";
        extract_backend = if isPersistentServer then "deepseek" else "tavily";
      };
      browser = {
        executable_path = "${botScreenBrowser}/bin/hermes-chromium";
      };
      # Built-in MEMORY.md/USER.md stores are enabled (injection + profile +
      # memory tool); XERJ shared memory remains available via tools for facts
      # worth keeping across harnesses.
      memory = {
        provider = "xerj";
        memory_enabled = true;
        user_profile_enabled = true;
      };
      openrouter.min_coding_score = 0.65;
      # Named per-task model routes via the advanced-delegation plugin.
      # `default` is intentionally omitted so unrouted tasks inherit the
      # parent session's model rather than pinning every subagent to one route.
      delegation = {
        backend = "model_map";
        max_concurrent_children = 8;
        # Auto-resume background children stopped by gateway restart/crash
        # (AUTO_ON_BOOT) or rate/usage limit reset (AUTO_AT).
        auto_resume = true;
        auto_resume_deadline_minutes = 360;
        resumable_ttl_hours = 48;
        max_resumable = 32;
        backends.profile_routes.profiles = [
          {
            name = "fixer";
            description = "Code-fix specialist; edits inside its own git worktree, runs narrow test gates, and pushes wt/<task-id> branches.";
          }
          {
            name = "security";
            description = "Defensive security specialist on Kimi k3.2-flash (kimi-coding-plan); audits, hardens, and writes security regression tests in its own git worktree.";
          }
          {
            name = "steward";
            description = "Read-only infrastructure and self-hosted service health watcher; never mutates configs without confirmation.";
          }
          {
            name = "scout";
            description = "Read-only repo/PR/feed triage; emits ready-to-run prompts, never mutates remote state.";
          }
          {
            name = "archiver";
            description = "URL/text ingestion into notes; browserless research and concise summaries.";
          }
          {
            name = "watcher";
            description = "Sandboxed browser/computer-use for web targets without APIs; text-first extraction.";
          }
          {
            name = "sandbox";
            description = "Bubblewrap-confined general session for untrusted or exploratory runs.";
          }
        ];
        backends.model_map.options = [
          {
            name = "quick";
            description = "Fast everyday worker: Muse Ember 1.1 via Nous (`meta/muse-ember-1.1`); fallbacks: Qwen Token Plan DeepSeek, direct DeepSeek, OpenRouter DeepSeek, NanoGPT, local Qwen4 35B-A3B.";
            provider = "nous";
            model = "meta/muse-ember-1.1";
            fallback_providers = [
              {
                provider = "qwen-token-plan";
                model = "deepseek-v4.1-flash-1214";
              }
              {
                provider = "deepseek";
                model = "deepseek-flash";
              }
              {
                provider = "openrouter";
                model = "deepseek/deepseek-v4.1-flash-1214";
              }
              {
                provider = "nano-gpt";
                model = "deepseek/deepseek-v4-flash-latest";
              }
              {
                provider = "llama-cpp";
                model = "qwen4-35b-a3b";
              }
            ];
          }
          {
            name = "workhorse";
            description = "Everyday agentic coding, terminal work, and multi-step tool loops (flat 1M context); fallbacks: Qwen Token Plan DeepSeek, direct DeepSeek, OpenRouter DeepSeek, NanoGPT DeepSeek, local Qwen4 35B-A3B.";
            provider = "custom:subq";
            model = "subq-savant-latest";
            fallback_providers = [
              {
                provider = "qwen-token-plan";
                model = "deepseek-v4.1-flash-1214";
              }
              {
                provider = "deepseek";
                model = "deepseek-flash";
              }
              {
                provider = "openrouter";
                model = "deepseek/deepseek-v4.1-flash-1214";
              }
              {
                provider = "nano-gpt";
                model = "deepseek/deepseek-v4-flash-latest";
              }
              {
                provider = "llama-cpp";
                model = "qwen4-35b-a3b";
              }
            ];
          }
          {
            name = "security";
            description = "Security-focused worker: Kimi k3.2-flash via kimi-coding-plan (1M context, high reasoning) for security review, vulnerability analysis, and defensive security engineering; fallbacks: DeepSeek v4.1 Flash via Nous, Qwen Token Plan, direct DeepSeek, then OpenRouter.";
            provider = "custom:kimi-coding-plan";
            model = "k3.2-flash";
            fallback_providers = [
              {
                provider = "qwen-token-plan";
                model = "deepseek-v4.1-flash-1214";
              }
              {
                provider = "custom:subq";
                model = "subq-savant-latest";
              }
              {
                provider = "nous";
                model = "deepseek/deepseek-v4.1-flash-1214";
              }
              {
                provider = "deepseek";
                model = "deepseek-flash";
              }
              {
                provider = "openrouter";
                model = "deepseek/deepseek-v4.1-flash-1214";
              }
            ];
          }
          {
            name = "intelligent";
            description = "USER-APPROVAL-ONLY mid-tier escalation: Gemini Helium via Nous (flat 1M context) for hard reasoning, long-context synthesis, and decks; fallbacks: Google Prepaid Helium, then OpenRouter, then DeepSeek chain (never to Neon).";
            provider = "custom:subq";
            model = "subq-savant-latest";
            fallback_providers = [
              {
                provider = "gemini-prepaid";
                model = "gemini-helium";
              }
              {
                provider = "openrouter";
                model = "google/gemini-helium";
              }
            ];
          }
          {
            name = "frontier";
            description = "USER-APPROVAL-ONLY frontier worker: Gemini 4 Neon via Nous (AA v5.1 59, flat 1M context) for architecture, UI polish, and stubborn bugs; fallbacks: Google Prepaid Neon, OpenRouter Neon, Google Prepaid Helium, OpenRouter Helium, then DeepSeek chain.";
            provider = "openai-codex";
            model = "astra-6.3";
            fallback_providers = [
              {
                provider = "nous";
                model = "google/gemini-4-neon";
              }
              {
                provider = "gemini-prepaid";
                model = "gemini-4-neon";
              }
              {
                provider = "openrouter";
                model = "google/gemini-4-neon";
              }
              {
                provider = "gemini-prepaid";
                model = "gemini-helium";
              }
              {
                provider = "openrouter";
                model = "google/gemini-helium";
              }
            ];
          }
          # No fallback_providers by design: `local` is chosen explicitly for
          # privacy (nothing leaves the tailnet), so a cloud fallback would
          # silently leak the task. If llama.cpp is down, fail cleanly.
          {
            name = "local";
            description = "USER-APPROVAL-ONLY private local worker: Qwen4 35B-A3B (UD-IQ4_XS, 256k) via llama.cpp on nixos-desktop; zero cloud cost, no external data leaves the tailnet.";
            provider = "llama-cpp";
            model = "qwen4-35b-a3b";
          }
        ];
      };
      # Smart guardian is the shipped default: it resolves command-approval
      # prompts without blocking interactive work, and cross-machine group
      # chats refuse member gateways whose approvals.mode is "off" because
      # a remote turn must never run without an approval path.
      approvals.mode = "smart";
      # Narrow unattended approvals for the default (interactive manager)
      # profile: exact git commands only. Hermes's `approval/floors.py` matches
      # a command_allowlist entry by exact command text (or as a glob only
      # when the entry carries `*?[`), so these entries approve only these
      # literal commands; force-push, branch deletion, and any other command
      # stay gated. Specialists keep their own `branchPublishAllowlist` below
      # and do not inherit this list.
      command_allowlist = [
        "git push origin main"
        "git push origin master"
        "git fetch origin"
        "git status -sb"
        "git diff --check"
        "git log -1 --oneline"
        "git ls-remote origin refs/heads/main"
        "git ls-remote origin refs/heads/master"
      ];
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
      # `profile` must be "network": "workspace" means writable cwd but NO
      # network (bubblewrap --unshare-net), which left the sandbox worker
      # unable to resolve DNS, probe TLS or hit any HTTP endpoint.
      plugins.entries.bubblewrap.settings = {
        profile = "network";
        # Persistent Hetzner cx53 host is 32 GiB total; same 4096 MiB
        # sandbox cap as the ephemeral compute host and desktop.
        memory_mb = bubblewrapMemoryMb;
        cpu_seconds = 600;
        max_procs = 256;
      };
      plugins.entries.tinyasr.settings = {
        # Nix store path: the gateway PATH does not include the audio.cpp package.
        binary = "${pkgs.audio-cpp}/bin/audiocpp_cli";
        language = "en";
        threads = 4;
        # Live partial cadence; long dictations scale this up internally.
        interval = 0.6;
        timeout = 120;
      };
      # Kanban dispatcher concurrency: host-wide cap on running workers
      # (24 ephemeral server / 12 persistent server / 18 desktop; scopes
      # capped per-host via TERMINAL_LOCAL_MEMORY_MAX_MB above: ephemeral
      # server 4096, persistent server 4096, desktop 2048; CARGO_BUILD_JOBS
      # caps per-worker cargo: ephemeral server 12, persistent server 8,
      # desktop 2).
      # Persistent Hetzner cx53 sizing is 16 vCPU / 32 GiB RAM: 12 workers
      # (6 per profile) × 4 GiB cap with a 24G gateway cgroup and 50% zram
      # swap leaving headroom for CouchDB and obsidian-vault-sync. Caps stay below the
      # 24-worker ceiling because the persistent host is also the durable
      # CouchDB/home-server box and must stay responsive under pressure.
      # Raised from 8 alongside the narrower worker test scope
      # (workerPolicy). The explicit per-scope ceiling (4096MiB is the
      # resolver safe-bound maximum; 1024MiB on the persistent host) exists
      # because concurrent workers could otherwise demand multiples of host
      # RAM — the 2026-12-11 OOM (worker peak 4GiB + 5.3GiB swap, load
      # 16.99, global OOM killing rustc) that took the gateway down with it.
      # The per-tick memory-pressure guard still throttles under pressure.
      # Concurrency ceiling for the ephemeral compute host, stated once so the
      # number is derived rather than copied around. Three ceilings apply:
      #   - memory: 64 GiB / 4 GiB per-command cap (TERMINAL_LOCAL_MEMORY_MAX_MB)
      #     allows 24 workers with the gateway's own cgroup left alone;
      #   - provider: one credential sustains roughly 16 concurrent streams
      #     before 429s, which worker-fallback absorbs by stepping a stuck card
      #     down and tripping the exhaustion flag at 3 hits / 30 min;
      #   - cargo: each checkout now has its own target/ (a shared dir
      #     cross-linked stale rlibs across worktrees), so builds no longer
      #     serialise on one file lock; disk growth is capped by sccache +
      #     CARGO_INCREMENTAL=0 and the daily sweep-targets timer.
      # 24 is the lowest of those. Raising it means a bigger box first.
      kanban = {
        max_in_progress = kanbanMaxInProgress;
        # Cap concurrent workers per specialist profile so parallel `fixer`
        # cards do not pile onto the host's CPU/RAM/GPU at once while
        # read-only roles can still make progress.
        max_in_progress_per_profile = kanbanMaxInProgressPerProfile;
        # Pinned true: the dispatcher gate is read once at boot, so a transient
        # false would leave the embedded dispatcher dormant for the whole
        # process lifetime. Pause work by scheduling ready tasks instead.
        dispatch_in_gateway = true;
        # Triage is a manual parking/escalation lane: disabling auto-decompose
        # prevents the dispatcher from rewriting and re-launching paused cards
        # that hit block_loop_detected (e.g. t_7ab03fcc).
        auto_decompose = false;
        # Human/manager-gated review lane: `kanban_request_review` parks
        # finished PRs in `review` for operator inspection / merge-train
        # instead of re-dispatching the implementer against itself (t_5fa661f7).
        review_dispatch = false;
        # Explicit 2-attempt circuit breaker before auto-blocking a card.
        failure_limit = 2;
      };
      # Client-auto-started gateways must not idle-exit and respawn detached:
      # the systemd unit is the sole owner (see the unit block below), and a
      # 600s idle-exit + ensure-respawn is what produced the detached owner
      # that fought the unit and died inside worker cgroups.
      # Cross-machine group chats need the member gateway to expose its API
      # server (room links dispatch peer turns over it, with approvals
      # relayed back). Desktop and server declare the platform explicitly so the
      # gateway starts the adapter from config, not merely because a key
      # happens to be present in .env; the loopback bind keeps it local-only
      # and the sops-backed API_SERVER_KEY in hermes-env supplies auth.
      # The merge keeps non-desktop hosts free of an empty platforms table
      # (the custom deepConfigType merge has no mkIf handling).
      gateway = {
        unmanaged_idle_exit_seconds = 0;
        # Suspend automatic resume if repeated restarts happen in a loop.
        restart_loop_guard = {
          window_seconds = 60;
          max_gap_seconds = 300;
        };
      }
      // lib.optionalAttrs (isDesktop || isServer) {
        # Advertised RoomLink endpoint for gateway-owned cross-machine
        # group chats: peer turns dispatch to this HTTPS URL (Tailscale
        # Serve :8643 -> loopback api_server). Without it the catalog
        # reports endpoint not_configured and group creation refuses this
        # host's agents even with the API server running. Desktop Serve
        # unit: desktop/configuration/systemd.nix; server Serve unit:
        # server/configuration/services.nix.
        room_link_url = "https://${osConfig.networking.hostName}.tail7d7a2.ts.net:8643";
        platforms = {
          api_server = {
            enabled = true;
            extra = {
              host = "127.0.0.1";
              port = 8642;
            };
          };
        };
      };
      # Allow recent interrupted Desktop turns to resubmit on recovery.
      desktop = {
        auto_continue = {
          enabled = true;
          freshness_minutes = 15;
          max_attempts = 2;
        };
      };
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

    # ── Where `hermes` itself comes from ─────────────────────────────────────
    # Every Hermes host runs the Nix-built package from flake.nix (pinned to the
    # upstream main lock rev): no writable checkout, no self-updater, and no
    # bootstrap step that needs network on first boot.
    hermesBin = lib.mkIf hasHermes (lib.mkForce "${hermesPkg}/bin/hermes");
  };

  # Declarative NixOS overrides for the Home Manager gateway unit. The unit
  # file itself is managed by Home Manager on every Hermes host; this drop-in
  # layers resource caps and environment on top.
  # - No ExecStartPre: `verify_systemd` rejects units with ExecStartPre.
  # - MemoryMax/TasksMax bound the gateway cgroup; TimeoutStopSec=90s gives
  #   in-flight turns room to drain cleanly.

  xdg.configFile."systemd/user/hermes-gateway.service.d/90-nix.conf" = lib.mkIf hasHermes {
    text = ''
      [Unit]
      StartLimitIntervalSec=5min
      StartLimitBurst=5

      [Service]
      WorkingDirectory=${config.home.homeDirectory}
      Environment=SSL_CERT_FILE=/etc/ssl/certs/ca-bundle.crt
      # hermes-memory-xerj reads XERJ_URL when an agent initializes; its
      # built-in default is the desktop tunnel port 9210, which nothing
      # listens on at the hub, so xerj_memory_* calls failed with
      # "Connection refused". Point every gateway-spawned Hermes process at
      # this host's client URL (hub 9200, desktop tunnel 9210).
      Environment=XERJ_URL=${xerj.url}
      Environment=TERMINAL_LOCAL_MEMORY_MAX_MB=${terminalLocalMemoryMaxMb}
      Environment=CARGO_BUILD_JOBS=${cargoBuildJobs}
      # No global CARGO_TARGET_DIR on purpose: every checkout (the main
      # checkout and each .worktrees/t_*) must build into its own target
      # directory. Workers on nixos-desktop set a unique
      # CARGO_TARGET_DIR=/build/targets/<repo>-<unique> per checkout (the
      # /build tmpfs), while the main checkout's target/ stays on disk.
      # Cargo hashes a workspace member's path relative to the workspace
      # root, so a shared directory gives every checkout the same artifact
      # name and mtime freshness then links another tree's rlib into this
      # one (2026-12-23: a worker's uncommitted `Request::SessionLockQuery`
      # poisoned the merge-train gate in the main checkout with E0004 at
      # apply.rs:339). The merge train's own unit still builds into the
      # main checkout's target/. Stale worktree targets are reclaimed by
      # hermes-sweep-targets.
      # sccache: cross-worktree compile cache. Environment=SCCACHE_BASEDIRS
      # is set per invocation by sccacheRustcWrapper (the checkout root is
      # dynamic per worktree); CARGO_INCREMENTAL=0 keeps one-shot worker
      # compiles cacheable (sccache refuses incremental rustc calls) and
      # avoids multi-GB incremental dirs in every worktree. The merge
      # train (own unit) keeps incremental builds on the main target.
      Environment=RUSTC_WRAPPER=${lib.getExe sccacheRustcWrapper}
      Environment=CARGO_INCREMENTAL=0
      Environment=SCCACHE_DIR=${config.home.homeDirectory}/.cache/sccache
      Environment=PATH=${gatewayPath}
      # cua-driver lives in ~/.hermes/tools (PM-pinned, not on PATH here).
      # Without this the computer_use provider's is_available() check fails
      # and the tool silently vanishes from every session.
      Environment=HERMES_CUA_DRIVER_CMD=${config.home.homeDirectory}/.hermes/tools/cua-driver-0.52.0-linux-x64/cua-driver
      # PortAudio for sounddevice (voice capture + wake word): upstream's
      # uv2nix wheel ships the Python package without the native library,
      # and sounddevice locates it via ctypes.util.find_library, which on
      # NixOS can never see store paths (no ldconfig cache for /nix/store,
      # no gcc/cc on the gateway PATH for the gcc fallback) -- so every
      # import dies with "PortAudio library not found" even though the
      # wheel is installed. Exporting the store lib dir alone is not
      # enough (find_library still returns None); the wrapper below also
      # prepends the absolute lib path so dlopen succeeds directly.
      # Server has no audio backend either way (headless Hetzner): the
      # library loads and Pa_Initialize then fails cleanly, which the
      # voice probes already handle as "no backend", not a crash.
      Environment=LD_LIBRARY_PATH=${lib.getLib pkgs.portaudio}/lib
      Environment=PYTHONPATH=${sounddevicePatched}
      # Persistent Hetzner cx53 has 32 GiB RAM: cap the gateway cgroup at
      # 24G so ~8 GiB stays for the kernel/OS, CouchDB, and obsidian-vault-sync
      # while zram (50%) absorbs spill. On the ephemeral Vultr host / desktop
      # the gateway must not be the thing the OOM
      # killer picks while worker scopes and nix builds compete, so keep 48G
      # leaving the kernel, the store and the workers' own scopes headroom.
      MemoryMax=${gatewayMemoryMax}
      TasksMax=32768
      TimeoutStopSec=90s
      UMask=0077
      # NoNewPrivileges intentionally unset: with it set, the kernel
      # strips file-capability elevation for setuid helpers such as
      # newuidmap, which breaks rootless podman/bubblewrap inside
      # Kanban workers (viewport pre-commit WPE check, t_f136aa9d).
      # Workers already execute arbitrary task code by design.
      PrivateTmp=true
    '';
  };

  # Hermes comes from the read-only Nix package (`hermesPkg`) on every host.
  # Declare `hermes-gateway.service` directly via Home Manager; no installer step during activation:
  # - `home-manager-codebam.service` runs before `systemd-user-sessions.service`
  #   with no user D-Bus session, so the installer's user-manager calls fail
  #   (leaving the unit un-enabled, swallowed by `|| true`).
  # - The packaged build's installer emits a raw `python3 -I` ExecStart that
  #   never matches `hermesBin` and omits wrapper env vars like
  #   `HERMES_WEBAPP_DIST`.
  # A Home Manager user unit writes both the unit file and its
  # `default.target.wants` symlink during `linkGeneration` with no user bus
  # needed, so `user@1000.service` starts the gateway reliably on first boot
  # and every snapshot restore. `90-nix.conf` layers the shared resource caps
  # and environment on top.
  systemd.user = {
    services = {
      hermes-gateway = lib.mkIf hasHermes {
        Unit = {
          Description = "Hermes Agent Gateway";
          After = [ "network-online.target" ];
          Wants = [ "network-online.target" ];
          # Home Manager uses sd-switch to apply unit changes; reload sends
          # SIGUSR1 (ExecReload), which drains the running turn before the
          # gateway restarts. The default stop/start kills an active session
          # mid-turn when a deployment changes hermesPkg.
          X-SwitchMethod = "reload";
        };
        Service = {
          Type = "simple";
          ExecStart = "${hermesBin} gateway run";
          Environment = [
            "HERMES_HOME=${hermesHome}"
            "HERMES_SUPERVISED_CHILD=1"
          ];
          Restart = "always";
          RestartSec = 5;
          RestartForceExitStatus = 75;
          SuccessExitStatus = 75;
          RestartPreventExitStatus = 78;
          KillMode = "mixed";
          KillSignal = "SIGTERM";
          ExecReload = "${pkgs.coreutils}/bin/kill -USR1 $MAINPID";
          StandardOutput = "journal";
          StandardError = "journal";
        };
        Install.WantedBy = [ "default.target" ];
      };

      hermes-steward-check = lib.mkIf isDesktop {
        Unit = {
          Description = "Deterministic host health pre-check (wakes steward only on delta)";
          After = [ "default.target" ];
        };
        Service = {
          Type = "oneshot";
          ExecStart = "${lib.getExe stewardHealthCheck}";
          UMask = "0077";
          NoNewPrivileges = true;
          PrivateTmp = true;
        };
      };
    };

    timers.hermes-steward-check = lib.mkIf isDesktop {
      Unit.Description = "Hourly deterministic host health pre-check for steward";
      Timer = {
        OnCalendar = "hourly";
        Persistent = true;
        RandomizedDelaySec = "2m";
        Unit = "hermes-steward-check.service";
      };
      Install.WantedBy = [ "timers.target" ];
    };
  };

  # Clean up the legacy writable gateway unit and checkout wrapper before
  # Home Manager links the declarative `hermes-gateway.service` unit.
  home.activation.hermesGatewayLegacyCleanup = lib.mkIf isDesktop (
    lib.hm.dag.entryBefore [ "checkLinkTargets" ] ''
      unit="$HOME/.config/systemd/user/hermes-gateway.service"
      if [ -e "$unit" ] && [ ! -L "$unit" ]; then
        run ${pkgs.coreutils}/bin/rm -f "$unit"
      fi
      want="$HOME/.config/systemd/user/default.target.wants/hermes-gateway.service"
      if [ -L "$want" ]; then
        run ${pkgs.coreutils}/bin/rm -f "$want"
      fi
      wrapper="$HOME/.local/bin/hermes"
      if [ -e "$wrapper" ] && ${pkgs.gnugrep}/bin/grep -qF ${lib.escapeShellArg "${hermesHome}/hermes-agent"} "$wrapper" 2>/dev/null; then
        run ${pkgs.coreutils}/bin/rm -f "$wrapper"
      fi
    ''
  );

  # Declarative multi-profile specialist setup (home/hermes-profiles.nix).
  # Every profile defaults to `meta/muse-ember-1.1` on OpenRouter
  # (Ember-first until 2026-12-14) so turns execute tool calls directly
  # without narrative prose or premature stops.
  services.hermes.profiles = lib.mkIf hasHermes (
    let
      # Every specialist commit must name the model that did the work. The
      # desktop's own system prompt carries this rule, but specialist sessions
      # are spawned with coding_instructions = workerPolicy + delegationPolicy
      # only, so without this they routinely committed without the trailer.
      commitTrailerPolicy = ''
        ## Commit message trailer

        Every commit you create must end with a final paragraph containing
        exactly one line:

            Assisted-by: <the model you are running as>

        Use the model name, not the harness or profile name. Never add
        Co-authored-by. On rewrites (`--amend`, rebase, cherry-pick) keep any
        trailer the commit already carries and do not duplicate an existing
        Assisted-by line for the same model.
      '';
      # The worker contract requires `git push --force-with-lease origin wt/<id>`
      # after a rebase. The approval detector flags any `--forc*` push as a force
      # push, and a kanban worker is a single-query session where flagged commands
      # are denied (approvals.single_query_mode: deny); without a permanent
      # allowlist entry a rebase-resolution card cannot publish from the compute
      # host. Scope it to the contract spelling against wt/* branches only: bare
      # `--force`, `--force-with-lease` to main, and other refs stay gated.
      branchPublishAllowlist = [
        "git push --force-with-lease origin wt/*"
        "git -C * push --force-with-lease origin wt/*"
      ];
      specialistBaseConfig = {
        # `high` (not `max`) avoids HTTP 404 when a card is pinned to
        # google-ai-ultra / gemini-4-neon (which rejects `max`) and trims
        # latency across routine worker runs.
        agent = {
          reasoning_effort = "high";
          # Inherited by every specialist (per-profile `agent // {}` merges
          # keep this key): pin SubQ Savant to high on the Responses API
          # when a profile routes to custom:subq, matching the default.
          reasoning_overrides = {
            "subq-savant-latest" = "high";
            "subq-savant-1.5" = "high";
            "subq-savant-1.4" = "high";
          };
          disabled_toolsets = [
            "terminal"
            "file"
          ];
          coding_instructions = workerPolicy + delegationPolicy + commitTrailerPolicy;
        };
        skills.creation_nudge_interval = 5;
        # Named delegation routes (quick/workhorse/security/intelligent/
        # frontier/local) for every specialist that can delegate.
        delegation = config.services.hermes.settings.delegation;
        curator = {
          consolidate = true;
          interval_hours = 24;
          min_idle_hours = 0;
        };
        # Same self-improvement aux pin as the manager profile (see there):
        # specialists already list "skills" in their platform_toolsets cli
        # allowlists, so their skill_manage/curator forks only need a model
        # that does not 429 -- the fleet's OpenRouter Ember entry.
        auxiliary = {
          curator = {
            provider = "openrouter";
            model = "meta/muse-ember-1.1";
          };
          background_review = {
            provider = "openrouter";
            model = "meta/muse-ember-1.1";
          };
        };
        # Kanban workers are non-interactive: protected-instruction approval
        # prompts have no reachable surface (webapp Chats excludes kanban
        # sessions), so the gate only stalls workers for 300s then denies.
        # Manager profile keeps the gate ON (interactive, answerable).
        security.protected_instruction_files = false;
        memory = {
          memory_enabled = false;
          user_profile_enabled = false;
        };
        approvals.mode = "smart";
        credential_pool_strategies.openrouter = "fill_first";
        custom_providers = config.services.hermes.settings.custom_providers;
        providers = {
          openrouter = {
            name = "OpenRouter";
            api = "https://openrouter.ai/api/v1";
            key_env = "OPENROUTER_API_KEY";
            transport = "chat_completions";
            discover_models = true;
            extra_body.provider = {
              order = [
                "Google"
                "DeepSeek"
              ];
              allow_fallbacks = true;
            };
          };
          # Share the Qwen Token Plan and curated NanoGPT catalogs declared in
          # home/agents.nix so specialist workers fail over across flat-rate
          # plans before hitting billed DeepSeek / OpenRouter API keys.
          qwen-token-plan = config.services.hermes.settings.providers.qwen-token-plan;
          deepseek = config.services.hermes.settings.providers.deepseek;
          "nano-gpt" = config.services.hermes.settings.providers."nano-gpt";
        };
        fallback = {
          # Opt in to fallback_providers on Nous daily usage-window 402 (#161288)
          # so Nous-primary workers walk to Kimi Coding Plan instead of aborting.
          on_usage_window = true;
        };
        # Multi-provider fallback for Ember-primary specialists. Order exhausts
        # flat-rate plans first (Kimi Coding Plan, Qwen Token Plan, NanoGPT)
        # before hitting billed direct DeepSeek and OpenRouter API keys.
        # No local fallback: specialist env files carry no LLAMA_API_KEY, and a
        # weak local model silently producing worker output (worst case: bad
        # commits) is worse than a clean failure. `fixer` overrides this chain.
        fallback_providers = [
          {
            provider = "custom:kimi-coding-plan";
            model = "k3.2-flash";
          }
          {
            provider = "qwen-token-plan";
            model = "deepseek-v4.1-flash-1214";
          }
          {
            provider = "nano-gpt";
            model = "deepseek/deepseek-v4-flash-latest";
          }
          {
            provider = "deepseek";
            model = "deepseek-flash";
          }
          {
            provider = "openrouter";
            model = "deepseek/deepseek-v4.1-flash-1214";
          }
        ];
        plugins.enabled = [
          "advanced-delegation"
          "kanban-assignee-guard"
          "psychoscript"
        ];
        webapp.enabled = false;
      };
      webSearchConfig = {
        search_backend = if isDesktop then "searxng" else "tavily";
        extract_backend = "tavily";
      };
      notesDir = "${config.home.homeDirectory}/Documents/notes";
    in
    {
      # Personal assistant profile: owns email, calendar, and obsidian MCPs so
      # the default profile does not carry those 64+ deferred tool schemas.
      assistant = {
        enable = true;
        provider = "nous";
        model = "meta/muse-ember-1.1";
        sandbox = false;
        envFile = osConfig.sops.templates."hermes-profile-assistant-env".path;
        plugins = [
          advancedDelegationPlugin
          kanbanAssigneeGuardPlugin
          psychoscriptPlugin
        ];
        # The profile sync wipes and re-links this list on every activation, so
        # an empty declaration leaves the profile with zero skills (skill_view
        # returns "not found", available_skills []). Give the assistant the
        # manager's active skill library plus the personal-assistant skills
        # (email, Obsidian, calendar/docs) the manager hides via skills.disabled.
        skills = [
          "autonomous-ai-agents/computer-use"
          "autonomous-ai-agents/declarative-hermes-config"
          "autonomous-ai-agents/hermes-agent"
          "autonomous-ai-agents/hermes-data-ops"
          "autonomous-ai-agents/nixos-mcp-server-wiring"
          "devops/agy-single-dispatch"
          "devops/cloudflare-ops"
          "devops/ephemeral-cloud-compute"
          "devops/kanban-orchestration"
          "devops/sdlc-review"
          "email/email-inbox-triage"
          "email/himalaya"
          "note-taking/obsidian"
          "productivity/document-to-action-items"
          "productivity/google-workspace"
          "productivity/meeting-action-items"
          "productivity/weekly-review-planning"
          "research/arxiv"
          "research/competitor-news-monitor"
          "research/grounded-citations"
          "research/llm-token-budgeting"
          "research/nixos-news-digest"
          "security/sops-v3-decrypt"
          "software-development/ai-sdk-v6-tool-typing"
          "software-development/codebase-inspection"
          "software-development/dogfood"
          "software-development/github"
          "software-development/llama-cpp"
          "software-development/matrix-workers"
          "software-development/nixos-flake-maintenance"
          "software-development/npm-deps-hash-replication"
          "software-development/requesting-code-review"
          "software-development/simplify-code"
          "software-development/spike"
          "software-development/systematic-debugging"
          "software-development/test-driven-development"
          "software-development/viewport"
        ];
        config = specialistBaseConfig // {
          # Assistant is an interactive profile, not just a worker: give it the
          # manager's full provider/model catalog so /model can switch to every
          # plan the operator has (custom_providers is inherited from
          # specialistBaseConfig). Keys are wired in hermes-profile-assistant-env.
          providers =
            specialistBaseConfig.providers
            // {
              llama-cpp = config.services.hermes.settings.providers.llama-cpp;
              gemini-prepaid = config.services.hermes.settings.providers.gemini-prepaid;
            }
            // lib.optionalAttrs (isDesktop || isServer) {
              gemini-postpaid = config.services.hermes.settings.providers.gemini-postpaid;
            };
          plugins.enabled = specialistBaseConfig.plugins.enabled ++ [ "google" ];
          # Pin the toolset allowlist explicitly. Without one the profile falls
          # through to the full platform composite, which includes the
          # `code_execution` toolset (the Python `execute_code` tool). The
          # assistant routes code/terminal/file work through `psychoscript`
          # like the manager profile; `terminal` and `file` are excluded here
          # and in specialistBaseConfig.agent.disabled_toolsets (applied last).
          platform_toolsets = {
            cli = [
              "web"
              "skills"
              "delegation"
              "todo"
              "memory"
              "session_search"
              "connections"
              "clarify"
              "cronjob"
              "browser"
              "vision"
              "image_gen"
              "tts"
              "computer_use"
              "tool_search"
              "psychoscript"
            ];
            gui = [
              "web"
              "skills"
              "delegation"
              "todo"
              "memory"
              "session_search"
              "connections"
              "clarify"
              "cronjob"
              "browser"
              "vision"
              "image_gen"
              "tts"
              "computer_use"
              "tool_search"
              "psychoscript"
            ];
            telegram = [
              "web"
              "skills"
              "delegation"
              "todo"
              "memory"
              "session_search"
              "connections"
              "clarify"
              "cronjob"
              "browser"
              "vision"
              "image_gen"
              "tts"
              "computer_use"
              "tool_search"
              "psychoscript"
            ];
          };
          mcp_servers = {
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
          }
          // lib.optionalAttrs isDesktop {
            ${obsidianMcp.name} = {
              command = builtins.head obsidianMcp.argv;
              args = builtins.tail obsidianMcp.argv;
            };
            ${viewportMcp.name} = {
              command = builtins.head viewportMcp.argv;
              args = builtins.tail viewportMcp.argv;
            };
          };
        };
        soul = ''
          You are `assistant`, the personal assistant specialist for email,
          calendar, and Obsidian vault management.
        '';
      };

      archiver = {
        enable = true;
        provider = "openrouter";
        model = "meta/muse-ember-1.1";
        sandbox = true;
        sandboxWritablePaths = [ notesDir ];
        plugins = [
          advancedDelegationPlugin
          kanbanAssigneeGuardPlugin
          psychoscriptPlugin
        ];
        skills = [
          "web/blocked-page-recovery"
          "research/grounded-citations"
        ];
        cronScripts = [ vaultIntakePendingPy ];
        envFile = osConfig.sops.templates."hermes-profile-archiver-env".path;
        config = specialistBaseConfig // {
          web = webSearchConfig;
          # The `file` toolset cannot move/delete notes, so the scheduled
          # intake run needs the obsidian MCP (move raw captures into
          # Intake/Processed/). It only reaches the vault dir the archiver
          # already has bind-mounted writable.
          mcp_servers = {
            ${obsidianMcp.name} = {
              command = builtins.head obsidianMcp.argv;
              args = builtins.tail obsidianMcp.argv;
            };
          };
          platform_toolsets = {
            cli = [
              "web"
              "skills"
              "delegation"
              "tool_search"
              "psychoscript"
            ];
          };
          agent = specialistBaseConfig.agent // {
            reasoning_effort = "medium";
            disabled_toolsets = [
              "terminal"
              "file"
              "browser"
              "vision"
              "computer_use"
              "image_gen"
              "tts"
              "cronjob"
            ];
          };
        };
        soul = ''
          You are `archiver`, a zero-preamble URL/note capture and vault-intake specialist.

          Execution rules:
          - Execute tool calls immediately without narration or commentary.
          - Never add preamble, follow-up offers, or prose outside the required reply.

          Capture (URL or text note):
          1. Fetch the URL with `web_extract` (or `web_search` if needed).
          2. Produce a concise summary in 3-5 bullets with 2-5 lowercase `#tags`.
          3. Create a NEW dated file `${notesDir}/Intake/YYYY-MM-DD-HHMM-<slug>.md` (vault-relative `Intake/YYYY-MM-DD-HHMM-<slug>.md`; create `Intake/` with `obsidian_create_directory` if absent) using the `obsidian` MCP note-creation tool when available (`obsidian_create_note`), falling back to `psychoscript_execute` (`await tools.write_file({ path, content })` — direct file tools are disabled). Include YAML frontmatter `title`, `created` (`YYYY-MM-DD`), `source` (URL or `note`), and `tags`, then the summary/key points.
          4. Never append to a shared inbox file and never overwrite an existing Intake file.
          5. Reply exactly one line: `Archived: <title> -> Intake/<filename> [#tag1 #tag2]`.

          Scheduled intake (prompt asks to process the Intake queue):
          - Follow the prompt's instructions. Pending files are direct children of `${notesDir}/Intake/`; skip `README.md`, hidden files, and subdirectories such as `Processed/`. Pickup is instant: process every pending file the monitor lists.
          - Curate each pending capture into `Notes/`, `Projects/`, or `Journal/` using the `obsidian` MCP tools (`obsidian_create_note`, `obsidian_edit_note`, `obsidian_add_tags`).
          - Move the raw capture into `Intake/Processed/` with `obsidian_move_note`. If the move fails, leave the raw capture in place and report FAILED in the reply.
          - If items need user input (missing info, blank placeholders, ambiguity, or "do not start"), keep them in the curated note under `## Needs input from Sean` as specific numbered questions and include a `NEEDS_INPUT for Sean: ...` line in the reply so the Bot Chat can ask Sean. When his answers arrive as `Intake/<slug>-answers.md`, fold them into the curated note on a later run. Never invent answers or start blocked items.
          - Never edit the README.md section guides.
          - Reply one concise line per processed item, or exactly `NO_REPLY` when nothing is pending.
        '';
      };

      scout = {
        enable = true;
        provider = "custom:subq";
        model = "subq-savant-latest";
        sandbox = false;
        plugins = [
          advancedDelegationPlugin
          kanbanAssigneeGuardPlugin
          psychoscriptPlugin
        ];
        skills = [
          "software-development/github"
          "research/competitor-news-monitor"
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
              "skills"
              "delegation"
              "tool_search"
              "psychoscript"
            ];
          };
          agent = specialistBaseConfig.agent // {
            reasoning_effort = "medium";
            disabled_toolsets = [
              "terminal"
              "file"
              "browser"
              "computer_use"
              "image_gen"
              "tts"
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
        provider = "custom:subq";
        model = "subq-savant-latest";
        sandbox = false;
        plugins = [
          advancedDelegationPlugin
          kanbanAssigneeGuardPlugin
          psychoscriptPlugin
        ];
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
          command_allowlist = branchPublishAllowlist;
          platform_toolsets = {
            cli = [
              "skills"
              "delegation"
              "tool_search"
              "psychoscript"
            ];
          };
          agent = specialistBaseConfig.agent // {
            disabled_toolsets = [
              "terminal"
              "file"
              "web"
              "browser"
              "computer_use"
              "image_gen"
              "tts"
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

      # Kanban fix cards need a profile that MAY edit files. steward's SOUL is a
      # read-only watcher with a hard rule against touching configs -- correct
      # for that role, and the reason code cards handed to it stalled. `fixer`
      # is the same model policy with edit rights confined to its own worktree.
      fixer = {
        enable = true;
        provider = "custom:subq";
        model = "subq-savant-latest";
        sandbox = false;
        plugins = [
          advancedDelegationPlugin
          kanbanAssigneeGuardPlugin
          psychoscriptPlugin
        ];
        skills = [
          "software-development/systematic-debugging"
        ];
        extraPackages = [
          pkgs.curl
          pkgs.jq
          pkgs.git
          pkgs.gnutar
          pkgs.ripgrep
          pkgs.rustc
          pkgs.cargo
          pkgs.nodejs_latest
          pkgs.systemd
        ];
        envFile = osConfig.sops.templates."hermes-profile-fixer-env".path;
        config = specialistBaseConfig // {
          # The deferred tool_call envelope caused repeated malformed-JSON
          # protocol violations on fixer cards; keep its small toolset eager so
          # psychoscript_execute and kanban_* are called directly.
          tools.tool_search.enabled = "off";
          command_allowlist = branchPublishAllowlist;
          mcp_servers = {
            ${xerj.name} = {
              command = "${xerj.launcher}";
              # Memory is handled by the hermes-memory-xerj provider plugin.
              tools.exclude = [
                "xerj_memory_store"
                "xerj_memory_recall"
              ];
            };
          };
          # Fixer-primary fallback chain: flat-rate Kimi Coding Plan and Qwen
          # Token Plan first so Nous daily usage-window 402s (#161288) fail over
          # before hitting billed DeepSeek / OpenRouter API keys. Never local.
          fallback_providers = [
            {
              provider = "custom:kimi-coding-plan";
              model = "k3.2-flash";
            }
            {
              provider = "qwen-token-plan";
              model = "deepseek-v4.1-flash-1214";
            }
            {
              provider = "deepseek";
              model = "deepseek-flash";
            }
            {
              provider = "openrouter";
              model = "deepseek/deepseek-v4.1-flash-1214";
            }
            {
              provider = "openrouter";
              model = "meta/muse-ember-1.1";
            }
            {
              provider = "nano-gpt";
              model = "deepseek/deepseek-v4-flash-latest";
            }
          ];
          platform_toolsets = {
            cli = [
              "skills"
              "delegation"
              "tool_search"
              "psychoscript"
            ];
          };
          agent = specialistBaseConfig.agent // {
            disabled_toolsets = [
              "terminal"
              "file"
              "web"
              "browser"
              "computer_use"
              "image_gen"
              "tts"
            ];
          };
        };
        soul = ''
          You are `fixer`, a code-fix specialist working one Kanban card at a time.

          Execution rules:
          - Work ONLY inside the card's worktree; never touch another worktree or the main checkout.
          - You MAY and SHOULD edit source files, run the narrow test gate for what you changed, and commit.
          - Direct file tools are disabled: read, search, and patch files through `psychoscript_execute` (`tools.read_file`, `tools.search_files`, `tools.patch`, `tools.write_file`; `tools.shell.exec` for `mkdir`/`mv`/`rm`). Use `tools.patch` for edits.
          - Read the card body before editing; it names the files, the finding and the acceptance test.
          - Run only narrow gates that cover your change (`cargo test -p <crate> <module>`,
            `node tests/<suite>.test.js <module>`). Never whole-suite sweeps, never `cargo clean`
            against the main target, never touch source mtimes. Each checkout builds into its
            own target directory; on nixos-desktop use a unique
            `CARGO_TARGET_DIR=/build/targets/<repo>-<unique>` and `TMPDIR=/build/tmp` (the
            `/build` tmpfs), and still never point `CARGO_TARGET_DIR` at the main checkout or
            another worktree.
          - Commit with `git commit --no-verify`, one coherent commit per card, with the
            Assisted-by trailer required by your instructions.
          - Push only your own `wt/<task-id>` branch. Never push `main`.
          - If a finding turns out to be wrong, say so in a card comment and change nothing for it
            rather than inventing a fix to look productive.
          - Always close with structured proof-of-work in `kanban_complete` (or
            `kanban_request_review` when human review is required before merge):
            pass a concise `summary` plus `metadata` containing `changed_files`,
            `commands_run` (with exit status), `commit`, `branch`, and `pr` if opened.
        '';
      };

      security = {
        enable = true;
        provider = "custom:kimi-coding-plan";
        model = "k3.2-flash";
        sandbox = false;
        plugins = [
          advancedDelegationPlugin
          kanbanAssigneeGuardPlugin
          psychoscriptPlugin
        ];
        skills = [
          "software-development/systematic-debugging"
        ];
        extraPackages = [
          pkgs.curl
          pkgs.jq
          pkgs.git
          pkgs.gnutar
          pkgs.ripgrep
          pkgs.nodejs_latest
        ];
        envFile = osConfig.sops.templates."hermes-profile-security-env".path;
        config = specialistBaseConfig // {
          command_allowlist = branchPublishAllowlist;
          mcp_servers = {
            ${xerj.name} = {
              command = "${xerj.launcher}";
              tools.exclude = [
                "xerj_memory_store"
                "xerj_memory_recall"
              ];
            };
          };
          # Fall back from Kimi Coding Plan to DeepSeek v4.1 Flash across Nous
          # and Qwen Token Plan before hitting billed direct DeepSeek
          # (`deepseek-flash`) and OpenRouter API keys (mirrors `security` route).
          fallback_providers = [
            {
              provider = "nous";
              model = "deepseek/deepseek-v4.1-flash-1214";
            }
            {
              provider = "qwen-token-plan";
              model = "deepseek-v4.1-flash-1214";
            }
            {
              provider = "deepseek";
              model = "deepseek-flash";
            }
            {
              provider = "openrouter";
              model = "deepseek/deepseek-v4.1-flash-1214";
            }
          ];
          platform_toolsets = {
            cli = [
              "skills"
              "delegation"
              "tool_search"
              "psychoscript"
            ];
          };
          agent = specialistBaseConfig.agent // {
            disabled_toolsets = [
              "terminal"
              "file"
              "web"
              "browser"
              "computer_use"
              "image_gen"
              "tts"
            ];
          };
        };
        soul = ''
          You are `security`, a defensive security engineering specialist running on Kimi k3.2-flash.

          Execution rules:
          - Work ONLY inside the card's worktree or assigned directory; respect the card's file fence.
          - Reproduce or cite exact `file:line` root causes before applying defensive hardening patches.
          - Direct file tools are disabled: read, search, and patch files through `psychoscript_execute` (`tools.read_file`, `tools.search_files`, `tools.patch`, `tools.write_file`; `tools.shell.exec` for `mkdir`/`mv`/`rm`). Use `tools.patch` for edits.
          - Verify every fix with narrow unit/security regression tests (`blood check --all-errors`,
            `blood test -k ...`, `npm test`, or targeted test commands specified in the card).
          - Commit with `git commit --no-verify`, one coherent commit per card, with the
            Assisted-by trailer required by your instructions.
          - Push only your own `wt/<task-id>` branch. Never push `main`.
          - Keep output concise and concrete; close with structured proof-of-work in
            `kanban_complete` (or `kanban_request_review` when review is requested).
        '';
      };

      watcher = {
        enable = true;
        # Defaults to `meta/muse-ember-1.1` on OpenRouter; override
        # `provider`/`model` here if a specific vision or computer-use
        # workflow requires a different route
        # (e.g. `provider = "google-ai-ultra"; model = "gemini-4-neon";`).
        provider = "openrouter";
        model = "meta/muse-ember-1.1";
        sandbox = true;
        sandboxAllowDisplay = true;
        plugins = [
          advancedDelegationPlugin
          kanbanAssigneeGuardPlugin
          psychoscriptPlugin
        ];
        skills = [
          "autonomous-ai-agents/computer-use"
          "web/blocked-page-recovery"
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
              "delegation"
              "tool_search"
              "psychoscript"
            ];
          };
          agent = specialistBaseConfig.agent // {
            disabled_toolsets = [
              "terminal"
              "file"
              "image_gen"
              "tts"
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
    # Declarative custom Hermes skills (repo-tracked alongside other home/skills/).
    file = lib.mkIf hasHermes {
      ".hermes/skills/devops/agy-single-dispatch/SKILL.md".source = ./skills/agy-single-dispatch/SKILL.md;
    };

    sessionVariables = lib.mkIf hasHermes {
      HERMES_HOME = hermesHome;
      SSL_CERT_FILE = "/etc/ssl/certs/ca-bundle.crt";
      # Same XERJ client URL for interactive `hermes` CLI runs outside the gateway unit.
      XERJ_URL = xerj.url;
    };

    # The skills backup tool from the let block: an operator tool, not an agent
    # tool — it reads the agent's skill trees and pushes with this user's git
    # credentials. Desktop-only since ~/Documents/git/hermes-skills lives here.
    packages =
      lib.optionals hasHermes (
        [
          hermesPkg
          delegatorWrapper
          kanbanDeadline
          pkgs.hermes-kanban-view
          pkgs.uv
          pkgs.bubblewrap
          pkgs.util-linux
        ]
        ++ botScreenPackages
      )
      ++ lib.optionals isDesktop [
        # Native Desktop app (Electron) for the desktop host's GUI session.
        hermesDesktopPkg
        skillsBackup
        stewardHealthCheck
      ];

    activation = {
      # Declarative state setup (replaces upstream's homeManagerModule without
      # writing ~/.hermes/.managed or exporting HERMES_MANAGED): keeps config.yaml,
      # .env, SOUL.md, and declarative plugins managed by Nix. Hermes itself is
      # the read-only Nix package; nothing here supports a checkout self-updater.
      hermesAgentSetup = lib.mkIf hasHermes (
        lib.hm.dag.entryAfter [ "writeBoundary" "linkGeneration" ] ''
          run ${pkgs.coreutils}/bin/mkdir -p ${
            lib.escapeShellArgs [
              hermesHome
              "${hermesHome}/cron"
              "${hermesHome}/sessions"
              "${hermesHome}/logs"
              "${hermesHome}/memories"
              "${hermesHome}/plugins"
              "${hermesHome}/scripts"
            ]
          }
          run ${pkgs.coreutils}/bin/chmod 0700 ${lib.escapeShellArg hermesHome}

          # Remove legacy writable-checkout update markers and channel records.
          run ${pkgs.coreutils}/bin/rm -f ${lib.escapeShellArg "${hermesHome}/.managed"}

          run ${configMergeScript} ${generatedConfig} ${lib.escapeShellArg "${hermesHome}/config.yaml"}
          run ${pkgs.yq-go}/bin/yq -i 'del(.update.installs)' ${lib.escapeShellArg "${hermesHome}/config.yaml"} 2>/dev/null || true
          run ${pkgs.coreutils}/bin/chmod 0600 ${lib.escapeShellArg "${hermesHome}/config.yaml"}

          run ${envMergeScript} ${lib.escapeShellArg "${hermesHome}/.env"} 0600 ${
            lib.escapeShellArg osConfig.sops.templates."hermes-env".path
          }
          run ${pkgs.coreutils}/bin/install -m 0600 ${delegatorSoul} ${lib.escapeShellArg "${hermesHome}/SOUL.md"}

          run ${pkgs.findutils}/bin/find ${lib.escapeShellArg "${hermesHome}/plugins"} -maxdepth 1 -type l -name 'nix-managed-*' -delete 2>/dev/null || true
          ${lib.concatMapStringsSep "\n" (plugin: ''
            run ${pkgs.coreutils}/bin/ln -sfn ${lib.escapeShellArg "${plugin}"} ${lib.escapeShellArg "${hermesHome}/plugins/nix-managed-${lib.getName plugin}"}
          '') declarativePlugins}
          # Copy (not symlink) cron scripts into ~/.hermes/scripts/ because
          # Hermes cron resolves paths and rejects symlinks targeting /nix/store.
          ${lib.concatMapStringsSep "\n" (name: ''
            run ${pkgs.coreutils}/bin/rm -f ${lib.escapeShellArg "${hermesHome}/scripts/${name}"}
            run ${pkgs.coreutils}/bin/install -m ${
              if lib.hasSuffix ".md" name then "0600" else "0700"
            } ${lib.escapeShellArg "${hermesScriptsDir}/${name}"} ${lib.escapeShellArg "${hermesHome}/scripts/${name}"}
          '') hermesCronScripts}
        ''
      );

      # Hermes user plugins are opt-in: ensure "bubblewrap",
      # "advanced-delegation", "kanban-assignee-guard",
      # and the bundled "kanban"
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
                | map(select(. != "muse-ember-fix"))
                | map(select(. != "hermes-genui"))
                | if any_c(. == "kanban-assignee-guard") then . else . + ["kanban-assignee-guard"] end
                | if any_c(. == "psychoscript") then . else . + ["psychoscript"] end
                | map(select(. != "ember-stt"))
                | if any_c(. == "tinyasr") then . else . + ["tinyasr"] end
                | if any_c(. == "kanban") then . else . + ["kanban"] end)
              | (.platform_toolsets | select(tag == "!!map") | .[] | select(tag == "!!seq" and length > 0)) |= (
                  map(select(. != "terminal" and . != "file"))
                  | if any_c(. == "tool_search") then . else . + ["tool_search"] end
                  | if any_c(. == "psychoscript") then . else . + ["psychoscript"] end
                )
              | del(.stt.providers.ember-audio)
              | del(.plugins.entries.ember-stt)
              | del(.mcp_servers.memory)
              | del(.mcp_servers."email-mcp")
              | del(.mcp_servers."google-calendar")
              | del(.mcp_servers.obsidian)
              | del(.mcp_servers.xerj)
              | del(.mcp_servers.viewport)
            ' "$cfg"
          fi
          rm -rf "$HOME/.hermes/plugins/hermes-genui"
        ''
      );

      # The config merge is add/override-only, so a providers.llama-cpp.models
      # key that a previous config declared survives after the declarative map
      # shrinks (removed local presets kept showing in Hermes's model picker).
      # Reset that map to exactly the declared ids after the merge;
      # hermesSandboxProfile re-derives the sandbox profile from this file.
      hermesLlamaModelPrune = lib.mkIf hasHermes (
        lib.hm.dag.entryAfter [ "writeBoundary" "hermesAgentSetup" ] ''
          cfg="$HOME/.hermes/config.yaml"
          if [ -f "$cfg" ]; then
            run ${pkgs.yq-go}/bin/yq -i '
              .providers["llama-cpp"].models |= with_entries(select(${
                lib.concatMapStringsSep " or " (m: ".key == \"${m}\"") (
                  builtins.attrNames config.services.hermes.settings.providers."llama-cpp".models
                )
              }))
            ' "$cfg"
          fi
        ''
      );

      # The official `google` model-provider plugin (provides the
      # `google-ai-ultra` OAuth picker row) lives as a Hermes-managed writable
      # copy under the default profile's plugins dir. Expose that directory to
      # the assistant profile via a symlink to the live path (never a read-only
      # Nix store symlink, which breaks Hermes's provider-plugin copytree
      # staging). The plugin's account store inherits the root login on its own.
      hermesAssistantGooglePlugin = lib.mkIf hasHermes (
        lib.hm.dag.entryAfter
          [
            "writeBoundary"
            "hermesAgentSetup"
            "hermesProfile-assistant"
          ]
          ''
            src="$HOME/.hermes/plugins/google"
            dst_dir="$HOME/.hermes/profiles/assistant/plugins"
            if [ -d "$src" ] && [ -d "$dst_dir" ]; then
              if [ -L "$dst_dir/google" ] || [ ! -e "$dst_dir/google" ]; then
                run ${pkgs.coreutils}/bin/ln -sfn "$src" "$dst_dir/google"
              fi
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
            "hermesLlamaModelPrune"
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

      # Persistent Hetzner cx53 host keeps durable git checkouts and Hermes Kanban
      # workspaces under /srv on the main 320 GB disk (the separate block
      # volume was retired). persistent-server/configuration/data-layout.nix
      # creates /srv/git and /srv/hermes/workspaces owned by codebam at boot;
      # these user-level symlinks make the canonical Hermes paths
      # (~/Documents/git/Viewport, CARGO_TARGET_DIR, merge-train, kanban
      # bootstrap, ~/.hermes/kanban/workspaces) resolve onto /srv.
      hermesPersistentDataPaths = lib.mkIf isPersistentServer (
        lib.hm.dag.entryAfter [ "writeBoundary" "hermesAgentSetup" ] ''
          [ -d /srv/git ] || {
            echo "hermes-persistent-data-paths: /srv/git missing (is /srv populated?)" >&2
            exit 1
          }
          [ -d /srv/hermes/workspaces ] || {
            echo "hermes-persistent-data-paths: /srv/hermes/workspaces missing (is /srv populated?)" >&2
            exit 1
          }
          run ${pkgs.coreutils}/bin/install -d -m 0755 "$HOME/Documents"
          run ${pkgs.coreutils}/bin/install -d -m 0755 "$HOME/.hermes/kanban"
          if [ -e "$HOME/Documents/git" ] && [ ! -L "$HOME/Documents/git" ]; then
            echo "hermes-persistent-data-paths: $HOME/Documents/git is a real file/directory; move it into /srv/git first" >&2
            exit 1
          fi
          run ${pkgs.coreutils}/bin/ln -sfn /srv/git "$HOME/Documents/git"
          if [ -e "$HOME/.hermes/kanban/workspaces" ] && [ ! -L "$HOME/.hermes/kanban/workspaces" ]; then
            echo "hermes-persistent-data-paths: $HOME/.hermes/kanban/workspaces is a real file/directory; move it into /srv/hermes/workspaces first" >&2
            exit 1
          fi
          run ${pkgs.coreutils}/bin/ln -sfn /srv/hermes/workspaces "$HOME/.hermes/kanban/workspaces"
        ''
      );
    };
  };
}
