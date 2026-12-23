{
  pkgs,
  config,
  lib,
  osConfig,
  ...
}:

let
  # nixos-server only: the always-on 16-vCPU builder host. The module is
  # imported by home/default.nix (desktop/laptop/steamdeck) as well as the
  # server's explicit Home Manager import list in flake.nix, so this gate is
  # what keeps the timer, service, and package off every other host.
  isServer = osConfig.networking.hostName == "nixos-server";

  stateDir = "${config.home.homeDirectory}/.local/state/hermes-idle-scheduler";

  # Same resolution home/vault-intake-watch.nix uses: the timer runs in the
  # user manager without an interactive PATH, and the server's Home Manager
  # profile installs the Nix-built Hermes package at this path.
  hermesBin = "/etc/profiles/per-user/${config.home.username}/bin/hermes";

  # Templates come from the Idle capacity 1 inventory (t_f7fb3654, ranked
  # viewport backlog at pinned rev 1601fdef): (1) extended single-target fuzz
  # rotation rotating over icc-lut/icc-vcgt/ipc-request, (2) direct
  # cargo-mutants on untouched viewport-ipc / viewport-shell-bridge files
  # (nightly mutants scopes geometry.rs + request.rs are excluded), (3) the
  # exact CI AddressSanitizer workspace test. Each is bounded with explicit
  # timeouts and a systemd-run resource scope; every body keeps the board
  # contract Scope/Artifact/Exit Criteria sections.
  scheduler = pkgs.writeShellScriptBin "hermes-idle-scheduler" ''
    # Idle-capacity detector for nixos-server.
    #
    # Files AT MOST ONE bounded [idle] viewport card when the fleet has been
    # continuously quiet for IDLE_THRESHOLD_MINUTES. Three conditions must all
    # be quiet:
    #   (a) Kanban: no running tasks at all, and no ready tasks for the busy
    #       assignees (default: fixer scout steward);
    #   (b) no local build processes, using these exact patterns:
    #         - pgrep -x cargo | rustc | nix | nix-build | nix-store
    #           (comm-exact match; comm of Rust/Nix clients is unchanged by
    #           their long argv, and the checker bash process is named
    #           hermes-idle-scheduler so it cannot match);
    #         - pgrep -f 'nix-daemon --worker' for remote/ssh-ng builders.
    #           Deliberately NOT 'nix-daemon --for <pid>': on nixos-server
    #           (2026-12-22) closed clients leave orphaned ppid=1
    #           'nix-daemon --for' processes behind, which would mask idleness
    #           forever. We also filter out our own PID/PPID defensively;
    #   (c) loadavg 15m < nproc * 0.5 (8.0 on the 16-vCPU cx53).
    # State ($STATE_DIR/state) records LAST_NONIDLE_AT, LAST_FILED_AT and
    # LAST_CHECK_AT; any active signal refreshes LAST_NONIDLE_AT, so "idle"
    # means continuously quiet across the whole threshold. A checker gap larger
    # than IDLE_MAX_GAP_MINUTES restarts the quiet clock rather than trusting a
    # stale timestamp.
    #
    # Never spams cards: before filing it requires (1) no open [idle] card
    # (open = any status except done/archived/blocked), and (2) COOLDOWN_HOURS
    # since the last filing. The create itself also passes a day-scoped
    # --idempotency-key. --dry-run is the default; --apply is required to
    # create anything.
    set -u

    PATH=${
      lib.makeBinPath [
        pkgs.coreutils
        pkgs.gnugrep
        pkgs.gawk
        pkgs.jq
        pkgs.procps
        pkgs.util-linux
      ]
    }:$PATH

    usage() {
      cat <<'USAGE_EOF'
    Usage: hermes-idle-scheduler [--dry-run | --apply]

    Checks fleet idleness and, when continuously idle beyond the threshold,
    proposes (--dry-run, default) or files (--apply) one bounded [idle] card.

    Environment knobs:
      IDLE_THRESHOLD_MINUTES  quiet window required (default 60)
      COOLDOWN_HOURS          min hours between filings (default 12)
      STATE_DIR               state + check.log dir (default ~/.local/state/hermes-idle-scheduler)
      IDLE_ASSIGNEE           assignee for filed cards (default fixer)
      IDLE_BUSY_ASSIGNEES     space-separated assignees watched as busy (default "fixer scout steward")
      IDLE_BOARD              optional kanban board slug (--board); default active board
      HERMES_BIN              hermes binary (default /etc/profiles/per-user/<user>/bin/hermes)
      IDLE_MAX_GAP_MINUTES    max gap between checks before quiet clock restarts (default 30)
      IDLE_TEST_IGNORE_HOST_ACTIVITY=1
                              DRY-RUN ONLY: skip process/load checks (b)/(c) to exercise
                              the state machine in tests; refused with --apply
      IDLE_TEST_NOW           DRY-RUN ONLY: override the unix epoch used for the quiet
                              window and template rotation; refused with --apply

    Build-process patterns are documented in the script header.
    USAGE_EOF
    }

    APPLY=0
    for arg in "$@"; do
      case "$arg" in
        --apply) APPLY=1 ;;
        --dry-run) APPLY=0 ;;
        -h|--help) usage; exit 0 ;;
        *)
          echo "hermes-idle-scheduler: unknown argument: $arg" >&2
          exit 2
          ;;
      esac
    done

    THRESHOLD_MINUTES="''${IDLE_THRESHOLD_MINUTES:-60}"
    COOLDOWN_HOURS="''${COOLDOWN_HOURS:-12}"
    STATE_DIR="''${STATE_DIR:-${stateDir}}"
    ASSIGNEE="''${IDLE_ASSIGNEE:-fixer}"
    BUSY_ASSIGNEES="''${IDLE_BUSY_ASSIGNEES:-fixer scout steward}"
    MAX_GAP_MINUTES="''${IDLE_MAX_GAP_MINUTES:-30}"
    MAX_RUNTIME_SECONDS="''${IDLE_MAX_RUNTIME_SECONDS:-14400}"
    TEST_IGNORE_HOST_ACTIVITY="''${IDLE_TEST_IGNORE_HOST_ACTIVITY:-0}"
    TEST_NOW="''${IDLE_TEST_NOW:-}"

    is_uint() {
      case "''${1:-}" in
        ""|*[!0-9]*) return 1 ;;
        *) return 0 ;;
      esac
    }

    for knob in THRESHOLD_MINUTES COOLDOWN_HOURS MAX_GAP_MINUTES MAX_RUNTIME_SECONDS; do
      if ! is_uint "''${!knob}"; then
        echo "hermes-idle-scheduler: $knob must be a non-negative integer" >&2
        exit 2
      fi
    done

    if [ "$TEST_IGNORE_HOST_ACTIVITY" = "1" ] && [ "$APPLY" = "1" ]; then
      echo "hermes-idle-scheduler: IDLE_TEST_IGNORE_HOST_ACTIVITY=1 is dry-run only; refusing --apply" >&2
      exit 2
    fi
    if [ -n "$TEST_NOW" ]; then
      if [ "$APPLY" = "1" ]; then
        echo "hermes-idle-scheduler: IDLE_TEST_NOW is dry-run only; refusing --apply" >&2
        exit 2
      fi
      if ! is_uint "$TEST_NOW"; then
        echo "hermes-idle-scheduler: IDLE_TEST_NOW must be a unix epoch (got '$TEST_NOW')" >&2
        exit 2
      fi
    fi

    mkdir -p "$STATE_DIR"
    exec 9>"$STATE_DIR/lock"
    if ! flock -n 9; then
      echo "hermes-idle-scheduler: another instance holds $STATE_DIR/lock; skipping check"
      exit 0
    fi

    state_file="$STATE_DIR/state"
    log_file="$STATE_DIR/check.log"

    log_check() {
      local ts
      ts="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
      printf '%s verdict=%s reason=%s\n' "$ts" "$1" "$2" >> "$log_file"
      printf '%s verdict=%s reason=%s\n' "$ts" "$1" "$2"
    }

    write_state() {
      local tmp="$state_file.tmp.$$"
      printf 'LAST_NONIDLE_AT=%s\nLAST_FILED_AT=%s\nLAST_CHECK_AT=%s\n' \
        "$last_nonidle" "$last_filed" "$last_check" > "$tmp"
      mv "$tmp" "$state_file"
    }

    hermes_bin="''${HERMES_BIN:-${hermesBin}}"
    if [ ! -x "$hermes_bin" ]; then
      resolved="$(command -v hermes 2>/dev/null || true)"
      if [ -n "$resolved" ] && [ -x "$resolved" ]; then
        hermes_bin="$resolved"
      fi
    fi

    board_args=()
    if [ -n "''${IDLE_BOARD:-}" ]; then
      board_args=(--board "$IDLE_BOARD")
    fi

    hermes_list_status() {
      "$hermes_bin" kanban "''${board_args[@]}" list --status "$1" --json 2>/dev/null
    }

    hermes_list_all() {
      "$hermes_bin" kanban "''${board_args[@]}" list --json 2>/dev/null
    }

    now="$(date +%s)"
    if [ -n "$TEST_NOW" ]; then
      now="$TEST_NOW"
    fi
    active_reason=""

    # ── (a) Kanban activity ────────────────────────────────────────────────
    if [ -z "$hermes_bin" ] || [ ! -x "$hermes_bin" ]; then
      active_reason="hermes-binary-missing"
    elif ! running_json="$(hermes_list_status running)"; then
      active_reason="kanban-running-query-failed"
    elif ! running_count="$(printf '%s' "$running_json" | jq 'length' 2>/dev/null)"; then
      active_reason="kanban-running-parse-failed"
    elif [ "$running_count" -gt 0 ]; then
      active_reason="kanban-running=$running_count"
    else
      if ! ready_json="$(hermes_list_status ready)"; then
        active_reason="kanban-ready-query-failed"
      elif ! ready_count="$(printf '%s' "$ready_json" | jq --arg names "$BUSY_ASSIGNEES" '[.[] | select(.assignee as $a | ($names | split(" ") | index($a)) != null)] | length' 2>/dev/null)"; then
        active_reason="kanban-ready-parse-failed"
      elif [ "$ready_count" -gt 0 ]; then
        active_reason="kanban-ready-busy-assignees=$ready_count"
      fi
    fi

    # ── (b) local build processes ───────────────────────────────────────────
    if [ -z "$active_reason" ] && [ "$TEST_IGNORE_HOST_ACTIVITY" != "1" ]; then
      build_hits=""
      for pname in cargo rustc nix nix-build nix-store; do
        pids="$(pgrep -x "$pname" 2>/dev/null || true)"
        pids="$(printf '%s\n' "$pids" | grep -v -x -e "$$" -e "$PPID" || true)"
        if [ -n "$pids" ]; then
          csv="$(printf '%s' "$pids" | tr '\n' ',' | sed 's/,$//')"
          build_hits="''${build_hits:+$build_hits,}$pname:$csv"
        fi
      done
      pids="$(pgrep -f 'nix-daemon --worker' 2>/dev/null || true)"
      pids="$(printf '%s\n' "$pids" | grep -v -x -e "$$" -e "$PPID" || true)"
      if [ -n "$pids" ]; then
        csv="$(printf '%s' "$pids" | tr '\n' ',' | sed 's/,$//')"
        build_hits="''${build_hits:+$build_hits,}nix-daemon-worker:$csv"
      fi
      if [ -n "$build_hits" ]; then
        active_reason="build-processes=$build_hits"
      fi
    fi

    # ── (c) 15-minute load average ──────────────────────────────────────────
    if [ -z "$active_reason" ] && [ "$TEST_IGNORE_HOST_ACTIVITY" != "1" ]; then
      read -r _load1 _load5 load15 _rest < /proc/loadavg
      cores="$(nproc)"
      if ! awk -v l="$load15" -v c="$cores" 'BEGIN { exit !(l < c * 0.5) }'; then
        limit="$(awk -v c="$cores" 'BEGIN { printf "%.1f", c * 0.5 }')"
        active_reason="load15=$load15-not-below-$limit"
      fi
    fi

    last_nonidle=0
    last_filed=0
    last_check=0
    if [ -f "$state_file" ]; then
      last_nonidle="$(sed -n 's/^LAST_NONIDLE_AT=//p' "$state_file" | tail -n1)"
      last_filed="$(sed -n 's/^LAST_FILED_AT=//p' "$state_file" | tail -n1)"
      last_check="$(sed -n 's/^LAST_CHECK_AT=//p' "$state_file" | tail -n1)"
      is_uint "$last_nonidle" || last_nonidle=0
      is_uint "$last_filed" || last_filed=0
      is_uint "$last_check" || last_check=0
    fi

    if [ -n "$active_reason" ]; then
      last_nonidle=$now
      last_check=$now
      write_state
      log_check active "$active_reason"
      exit 0
    fi

    quiet_restarted=0
    if [ "$last_check" -gt 0 ] && [ $((now - last_check)) -gt $((MAX_GAP_MINUTES * 60)) ] && [ "$last_nonidle" -gt 0 ]; then
      last_nonidle=$now
      quiet_restarted=1
    fi

    if [ "$last_nonidle" = "0" ]; then
      last_nonidle=$now
      last_check=$now
      write_state
      log_check quiet-start "quiet clock started (threshold=''${THRESHOLD_MINUTES}m)"
      exit 0
    fi

    last_check=$now
    write_state

    if [ "$quiet_restarted" = "1" ]; then
      log_check quiet-restart "check gap exceeded ''${MAX_GAP_MINUTES}m; quiet clock restarted"
      exit 0
    fi

    elapsed=$((now - last_nonidle))
    threshold_seconds=$((THRESHOLD_MINUTES * 60))
    if [ "$elapsed" -lt "$threshold_seconds" ]; then
      log_check quiet-elapsed "quiet ''${elapsed}s of ''${threshold_seconds}s threshold"
      exit 0
    fi

    cooldown_seconds=$((COOLDOWN_HOURS * 3600))
    if [ "$last_filed" -gt 0 ] && [ $((now - last_filed)) -lt "$cooldown_seconds" ]; then
      log_check cooldown "last idle card filed $((now - last_filed))s ago (cooldown ''${cooldown_seconds}s)"
      exit 0
    fi

    if ! all_json="$(hermes_list_all)"; then
      log_check kanban-error "could not list tasks to check for an open [idle] card"
      exit 0
    fi
    if ! open_idle="$(printf '%s' "$all_json" | jq '[.[] | select((.title // "") | startswith("[idle]")) | select(.status != "done" and .status != "archived" and .status != "blocked")] | length' 2>/dev/null)"; then
      log_check kanban-error "could not parse task list for open [idle] cards"
      exit 0
    fi
    if [ "$open_idle" -gt 0 ]; then
      log_check open-idle-card "an open [idle] card already exists (count=$open_idle)"
      exit 0
    fi

    # ── template rotation (UTC day number) ─────────────────────────────────
    # Family cycles daily over fuzz / mutants / ASan; within a family the
    # target/file rotates on each occurrence so a quiet fleet walks the
    # inventory instead of repeating one scope.
    day_number=$(( now / 86400 ))
    day_tag="$(date -u -d "@$now" +%Y%m%d)"
    family_index=$(( day_number % 3 ))
    occurrence=$(( day_number / 3 ))
    fuzz_target=""
    mutant_path=""
    mutant_pkg=""
    mutant_suffix=""
    case "$family_index" in
      0)
        fuzz_targets=(icc-lut icc-vcgt ipc-request)
        fuzz_target="''${fuzz_targets[$(( occurrence % 3 ))]}"
        template_id="fuzz-$fuzz_target"
        title="[idle] viewport: extended fuzz rotation $fuzz_target 3600s"
        ;;
      1)
        mutant_keys=(js event schema bridge)
        mutant_files=(
          crates/viewport-ipc/src/js.rs
          crates/viewport-ipc/src/event.rs
          crates/viewport-ipc/src/schema.rs
          crates/viewport-shell-bridge/src/lib.rs
        )
        mutant_pkgs=(viewport-ipc viewport-ipc viewport-ipc viewport-shell-bridge)
        mutant_pick=$(( occurrence % 4 ))
        mutant_suffix="''${mutant_keys[$mutant_pick]}"
        mutant_path="''${mutant_files[$mutant_pick]}"
        mutant_pkg="''${mutant_pkgs[$mutant_pick]}"
        template_id="mutants-$mutant_suffix"
        title="[idle] viewport: mutants untouched scope $mutant_path"
        ;;
      *)
        template_id="asan"
        title="[idle] viewport: ASan workspace test on pinned rev"
        ;;
    esac
    idem_key="idle-viewport-$template_id-$day_tag"

    build_body() {
      case "$1" in
        fuzz-*)
          cat <<BODY_EOF
    ## Scope
    Auto-filed by hermes-idle-scheduler on nixos-server because the fleet was continuously quiet. Compute-heavy idle-time job: extended single-target fuzz rotation on target $fuzz_target for 3600s at the flake-pinned Viewport rev (inputs.viewport, locked rev 1601fdef4b0e6ccd7faddf9ac9f6d927339c14b5 in flake.lock). One bounded run, no scope expansion, no follow-up cards. This deliberately extends beyond the nightly 300s x 3-target timer, so do NOT touch ~/.local/state/viewport-jobs/fuzz-work (nightly flock copy) or the viewport-fuzz-nightly timer.

    Precondition (verify first; block if absent): scripts/fuzz-nightly.sh exists at the pinned rev and accepts --only with the target list icc-lut/icc-vcgt/ipc-request. If the script or target is absent at that rev, BLOCK this card quoting the rev and what failed rather than inventing a command.

    Setup: seed a private writable copy from the pinned inputs.viewport source (same pattern as home/viewport-jobs.nix:60-66: cp -a from the pinned store path, chmod -R u+w) and cd into it. Never run in the read-only store path or the nightly fuzz-work dir.

    Bounded command (explicit timeout 3h30m inside a capped user scope, single line):
        systemd-run --user --scope --collect -p Nice=10 -p IOSchedulingClass=idle -p CPUQuota=400% -p MemoryMax=12G -- timeout --signal=TERM 3h30m bash scripts/fuzz-nightly.sh --only $fuzz_target --seconds 3600 --keep-going
    Run it once. Do not extend --seconds, do not add targets, do not edit sources.

    ## Artifact
    Fuzz artifacts under fuzz/artifacts/$fuzz_target/ in the private copy, plus kanban_complete metadata: exact command, target, duration, exec count, exit status, crash/artifact paths, notable findings.

    ## Exit Criteria
    - scripts/fuzz-nightly.sh and target $fuzz_target verified at the pinned rev (or card blocked with rev + missing path)
    - command finished or hit the explicit 3h30m timeout; scope caps applied; nightly fuzz-work untouched
    - no source edits in the nixos repo; private copy not committed
    - kanban_complete metadata lists command, duration, exit status, artifact paths
    - no follow-up cards filed
    BODY_EOF
          ;;
        mutants-*)
          cat <<BODY_EOF
    ## Scope
    Auto-filed by hermes-idle-scheduler on nixos-server because the fleet was continuously quiet. Compute-heavy idle-time job: direct cargo-mutants on the untouched file $mutant_path (package $mutant_pkg) at the flake-pinned Viewport rev (inputs.viewport locked rev 1601fdef4b0e6ccd7faddf9ac9f6d927339c14b5). The weekly nightly mutants script only covers geometry.rs and request.rs, so those are excluded here; one file, one bounded run, no scope expansion, no follow-up cards.

    Precondition (verify first; block if absent): the file $mutant_path exists at the pinned rev and nix develop .#rust in the pinned viewport flake provides cargo-mutants. If either fails, BLOCK this card quoting the rev and what failed rather than inventing a toolchain.

    Setup: run from a writable copy of the pinned rev or the viewport checkout; write output under the private idle directory mutants.out/idle-$mutant_suffix (never reuse the nightly mutants.out/nightly path or its flock).

    Bounded command (explicit timeout 3h inside a capped user scope, single line):
        systemd-run --user --scope --collect -p Nice=10 -p IOSchedulingClass=idle -p CPUQuota=400% -p MemoryMax=12G -- timeout --signal=TERM 3h nix develop .#rust --command cargo mutants -p $mutant_pkg --file $mutant_path --timeout 60 --no-shuffle --output mutants.out/idle-$mutant_suffix
    Run it once. Do not widen to other files or crates; do not edit sources.

    ## Artifact
    mutants.out/idle-$mutant_suffix report directory (outcomes/mutants.json etc.) plus kanban_complete metadata: exact command, file, package, duration, exit status, total/caught/missed/unviable counts, survived mutant list.

    ## Exit Criteria
    - file $mutant_path and .#rust cargo-mutants verified at the pinned rev (or card blocked with reason)
    - single --file scope only, bounded by the explicit 3h timeout; nightly output dir untouched
    - no source edits in the nixos repo or viewport checkout
    - kanban_complete metadata lists report path, counts, and survived mutants
    - no follow-up cards filed
    BODY_EOF
          ;;
        asan)
          cat <<BODY_EOF
    ## Scope
    Auto-filed by hermes-idle-scheduler on nixos-server because the fleet was continuously quiet. Compute-heavy idle-time job: AddressSanitizer workspace test on the flake-pinned Viewport rev (inputs.viewport locked rev 1601fdef4b0e6ccd7faddf9ac9f6d927339c14b5), using the exact command from .github/workflows/ci.yml:424-427 (devShell .#asan, -Zbuild-std, RUSTFLAGS=-Zsanitizer=address). RAM-heavy; single bounded run, no scope expansion, no follow-up cards.

    Precondition (verify first; block if absent): nix develop .#asan exists in the pinned viewport flake and provides nightly with rust-src; if the shell fails to evaluate or the nightly toolchain is missing, BLOCK this card instead of substituting a stable/other sanitizer path.

    Setup: run in a writable copy of the pinned rev or the viewport checkout. Do not edit sources.

    Bounded command (explicit timeout 3h inside a capped user scope, single line):
        systemd-run --user --scope --collect -p Nice=10 -p IOSchedulingClass=idle -p CPUQuota=400% -p MemoryMax=16G -- timeout --signal=TERM 3h nix develop .#asan --command bash -euo pipefail -c 'export RUSTFLAGS="-Zsanitizer=address"; cargo test --workspace --target x86_64-unknown-linux-gnu -Zbuild-std'
    Run it once. Capture stdout/stderr to a log file under the task scratch/workspace and do not run past the explicit 3h timeout.

    ## Artifact
    The test log plus kanban_complete metadata: exact command, duration, exit status, test summary counts, any ASan report stacks/Artifact paths, log path.

    ## Exit Criteria
    - .#asan shell and nightly rust-src toolchain verified (or card blocked)
    - exact ASan command ran under the explicit 3h timeout and MemoryMax=16G scope
    - no source edits in the nixos repo or viewport checkout
    - kanban_complete metadata lists command, duration, status, failures/ASan reports, log path
    - no follow-up cards filed
    BODY_EOF
          ;;
      esac
    }

    body="$(build_body "$template_id")"

    umask 077
    if [ "$APPLY" = "1" ]; then
      body_file="$(mktemp "''${TMPDIR:-/tmp}/hermes-idle-body.XXXXXX")"
      trap 'rm -f "$body_file"' EXIT
    else
      body_file="$STATE_DIR/dry-run-body-$template_id.md"
    fi
    printf '%s\n' "$body" > "$body_file"

    argv=(
      "$hermes_bin" kanban
      "''${board_args[@]}"
      create "$title"
      --body-file "$body_file"
      --assignee "$ASSIGNEE"
      --max-runtime "$MAX_RUNTIME_SECONDS"
      --idempotency-key "$idem_key"
      --created-by hermes-idle-scheduler
    )

    if [ "$APPLY" != "1" ]; then
      printf 'DRY-RUN verdict=would-file template=%s idempotency_key=%s\n' "$template_id" "$idem_key"
      printf 'DRY-RUN argv:'
      for a in "''${argv[@]}"; do
        printf ' %q' "$a"
      done
      printf '\n'
      log_check would-file "template=$template_id idempotency_key=$idem_key body=$body_file"
      exit 0
    fi

    out="$("''${argv[@]}" 2>&1)"
    rc=$?
    if [ "$rc" -eq 0 ]; then
      last_filed=$now
      last_check=$now
      write_state
      log_check filed "template=$template_id idempotency_key=$idem_key result=$(printf '%s' "$out" | tr '\n' ' ' | cut -c1-200)"
      exit 0
    fi
    log_check create-failed "template=$template_id idempotency_key=$idem_key rc=$rc output=$(printf '%s' "$out" | tr '\n' ' ' | cut -c1-200)"
    exit 1
  '';
in
{
  # Every 15 minutes, check whether nixos-server + the Kanban fleet have been
  # continuously quiet for an hour, and if so file exactly ONE bounded [idle]
  # viewport card (cooldown 12h + no open [idle] card + day-scoped idempotency
  # key prevent card-spam loops). Persistent=false: a missed check after
  # boot/suspend must not queue a catch-up burst, and the script treats a
  # >30m gap between checks as a restarted quiet clock anyway.
  # RandomizedDelaySec=5m spreads timer wakeups; Nice/IOSchedulingClass keep
  # the check itself out of the way of real builds.
  systemd.user.services.hermes-idle-scheduler = lib.mkIf isServer {
    Unit.Description = "Check fleet idleness and auto-file at most one bounded [idle] viewport card";
    Service = {
      Type = "oneshot";
      ExecStart = "${lib.getExe scheduler} --apply";
      Nice = 10;
      IOSchedulingClass = "idle";
      TimeoutStartSec = "2min";
      Environment = [
        "STATE_DIR=${stateDir}"
        "IDLE_THRESHOLD_MINUTES=60"
        "COOLDOWN_HOURS=12"
        "IDLE_ASSIGNEE=fixer"
        "HERMES_BIN=${hermesBin}"
      ];
    };
  };

  systemd.user.timers.hermes-idle-scheduler = lib.mkIf isServer {
    Unit.Description = "Every 15 minutes: idle-capacity check for auto-filing one [idle] viewport card";
    Timer = {
      OnCalendar = "*:0/15";
      Persistent = false;
      RandomizedDelaySec = "5m";
    };
    Install.WantedBy = [ "timers.target" ];
  };

  home.packages = lib.mkIf isServer [ scheduler ];
}
