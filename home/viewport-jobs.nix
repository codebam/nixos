{
  pkgs,
  config,
  lib,
  osConfig,
  inputs,
  ...
}:

let
  # nixos-server only: the always-on builder host. Desktop keeps
  # merge-train ownership (see home/merge-train.nix), and the timers must
  # never land on the laptop/steamdeck/USB/end-user hosts.
  isServer = osConfig.networking.hostName == "nixos-server";

  # The flake's pinned viewport source (inputs.viewport, currently rev
  # 67787946) — NOT a mutable ~/Documents/git/Viewport checkout. `inputs` is
  # in scope here because flake.nix passes it via home-manager's
  # extraSpecialArgs on every host that imports ./home (and on the server's
  # bespoke import list when this module is added there). Best-effort
  # fallback: if some host imports this module without `inputs`, evaluation
  # of this module fails loudly instead of silently pointing at a checkout
  # that drifts from the deployed flake rev.
  pinnedSource = inputs.viewport.outPath;

  # Pinned sources are read-only store paths, but both runners write in-tree
  # (fuzz: fuzz/artifacts/ + fuzz/corpus/ growth; mutants: only via
  # --output, but cargo still writes target/). Each wrapper therefore runs
  # from a private writable copy under ~/.local/state/viewport-jobs/, seeded
  # from the pinned source with cp -a. The seed is refreshed only when the
  # pinned rev changes (a .rev marker), so nightly runs never re-copy the
  # whole tree and never dirty a working checkout. The copies are state,
  # not source: they carry no git history and are disposable.
  stateRoot = "${config.home.homeDirectory}/.local/state/viewport-jobs";

  # util-linux has no meta.mainProgram, so getExe fails on it; name flock
  # explicitly (getExe' pattern) rather than relying on a mainProgram.
  flockExe = lib.getExe' pkgs.util-linux "flock";

  fuzzScript = pkgs.writeShellScriptBin "viewport-fuzz-nightly" ''
    set -euo pipefail
    src="${pinnedSource}"
    work="${stateRoot}/fuzz-work"
    mkdir -p "${stateRoot}"
    # Seed/refresh the writable copy only when the pinned rev moves. The
    # marker is checked against the source path itself (store paths are
    # content-addressed, so a new rev means a new path), which keeps this
    # free of any git dependency. flock makes concurrent manual + timer
    # runs single-instance instead of
    # racing the corpus dirs; the viewport script's own flock is a second
    # guard keyed to the copy.
    exec 9>"${stateRoot}/fuzz-nightly.lock"
    ${flockExe} -n 9 || {
      echo "viewport-fuzz-nightly: another instance is running, deferring" >&2
      exit 0
    }
    if [ ! -f "$work/.viewport-pinned-rev" ] || [ "$(cat "$work/.viewport-pinned-rev")" != "$src" ]; then
      # A previous seed may be read-only (cp -a from store); make it
      # removable before refreshing. Harmless if absent.
      chmod -R u+w "$work" 2>/dev/null || true
      rm -rf "$work"
      ${pkgs.coreutils}/bin/cp -a "$src" "$work"
      # cp -a preserves the store copy's read-only perms; the marker (and
      # later corpus/target writes) need owner-writable trees.
      ${pkgs.coreutils}/bin/chmod -R u+w "$work"
      printf '%s' "$src" > "$work/.viewport-pinned-rev"
    fi
    cd "$work"
    exec ${pkgs.bash}/bin/bash "$work/scripts/fuzz-nightly.sh" --seconds 300 "$@"
  '';

  mutantsScript = pkgs.writeShellScriptBin "viewport-mutants-nightly" ''
    set -euo pipefail
    src="${pinnedSource}"
    work="${stateRoot}/mutants-work"
    out="${stateRoot}/mutants.out"
    mkdir -p "${stateRoot}"
    # Same pinned-copy + single-instance pattern as the fuzz wrapper above:
    # cargo-mutants needs a writable tree (target/ lives there), while the
    # report itself goes to the state dir via --output so it survives the
    # copy refresh and is inspectable after the run.
    exec 9>"${stateRoot}/mutants-nightly.lock"
    ${flockExe} -n 9 || {
      echo "viewport-mutants-nightly: another instance is running, deferring" >&2
      exit 0
    }
    if [ ! -f "$work/.viewport-pinned-rev" ] || [ "$(cat "$work/.viewport-pinned-rev")" != "$src" ]; then
      # A previous seed may be read-only (cp -a from store); make it
      # removable before refreshing. Harmless if absent.
      chmod -R u+w "$work" 2>/dev/null || true
      rm -rf "$work"
      ${pkgs.coreutils}/bin/cp -a "$src" "$work"
      # cp -a preserves the store copy's read-only perms; the marker (and
      # later corpus/target writes) need owner-writable trees.
      ${pkgs.coreutils}/bin/chmod -R u+w "$work"
      printf '%s' "$src" > "$work/.viewport-pinned-rev"
    fi
    ${pkgs.coreutils}/bin/mkdir -p "$out"
    cd "$work"
    exec ${pkgs.bash}/bin/bash "$work/scripts/mutants-nightly.sh" --output "$out" "$@"
  '';
in
{
  systemd = {
    user = {
      # Fuzz: nightly 02:17 (off the 03:15 GC / 04:30 optimise window and off
      # the 05:17 stale-target sweep), Persistent so a missed night still runs,
      # RandomizedDelaySec bounded to 30m so a backlog of missed runs does not
      # stampede. The wrapper's flock defers overlap instead of racing corpus
      # dirs, and CPUQuota=400% + idle IO + Nice=10 make fuzzing yield to
      # nixbot/builds — it is background epistemology, not a foreground job.
      services.viewport-fuzz-nightly = lib.mkIf isServer {
        Unit.Description = "Nightly bounded fuzz run of the pinned viewport sources";
        Service = {
          Type = "oneshot";
          ExecStart = "${lib.getExe fuzzScript}";
          # No WorkingDirectory: the wrapper seeds/cds into its work copy
          # itself; a nonexistent CHDIR target fails the unit before ExecStart.
          ExecStartPre = "${pkgs.coreutils}/bin/mkdir -p \"${stateRoot}\"";
          Nice = 10;
          IOSchedulingClass = "idle";
          CPUQuota = "400%";
          MemoryMax = "12G";
          TasksMax = 512;
          TimeoutStartSec = "2h";
        };
      };

      timers.viewport-fuzz-nightly = lib.mkIf isServer {
        Unit.Description = "Nightly viewport fuzz (bounded, pinned source)";
        Timer = {
          OnCalendar = "*-*-* 02:17:00";
          Persistent = true;
          RandomizedDelaySec = "30m";
        };
        Install.WantedBy = [ "timers.target" ];
      };

      # Mutants: weekly Sunday 03:41 — staggered off the 03:15 GC, the 04:30
      # optimise, off the nightly fuzz slot, and off the 05:17 sweep. Same
      # idle-yielding caps class as fuzz; the report in
      # ~/.local/state/viewport-jobs/mutants.out is the artefact (survivors are
      # the report, not a gate — the script exits 0 unless it could not run).
      services.viewport-mutants-nightly = lib.mkIf isServer {
        Unit.Description = "Weekly bounded mutants run of the pinned viewport sources";
        Service = {
          Type = "oneshot";
          ExecStart = "${lib.getExe mutantsScript}";
          # No WorkingDirectory (see fuzz job): wrapper seeds + cds itself.
          ExecStartPre = "${pkgs.coreutils}/bin/mkdir -p \"${stateRoot}\"";
          Nice = 10;
          IOSchedulingClass = "idle";
          CPUQuota = "400%";
          MemoryMax = "12G";
          TasksMax = 512;
          TimeoutStartSec = "3h";
        };
      };

      timers.viewport-mutants-nightly = lib.mkIf isServer {
        Unit.Description = "Weekly viewport mutants (bounded, pinned source)";
        Timer = {
          OnCalendar = "Sun *-*-* 03:41:00";
          Persistent = true;
          RandomizedDelaySec = "30m";
        };
        Install.WantedBy = [ "timers.target" ];
      };
    };
  };

  # Manually runnable for debugging (e.g. after a crash report). mkIf so
  # the bins never land on hosts the timers skip.
  home.packages = lib.mkIf isServer [
    fuzzScript
    mutantsScript
  ];
}
