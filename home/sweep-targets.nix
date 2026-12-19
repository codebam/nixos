{
  pkgs,
  lib,
  osConfig,
  ...
}:

let
  sweepPy = builtins.path {
    path = ./sweep-targets.py;
    name = "sweep-targets.py";
  };
  sweepScript = pkgs.writeShellScriptBin "hermes-sweep-targets" ''
    exec ${pkgs.python3}/bin/python3 ${sweepPy} "$@"
  '';
  hasHermes = builtins.elem osConfig.networking.hostName [
    "nixos-desktop"
    "nixos-server"
    "nixos-server-ephemeral"
  ];
in
{
  # Periodic sweep of stale cargo target/ dirs under
  # ~/Documents/git/Viewport/.worktrees/t_*/ (2026-12-12: 101 worktrees held 55G
  # of target/ from dead Kanban tasks and filled the disk to 99%).
  # Only running tasks and live builds are protected; ready tasks keep
  # their checkout but lose the rebuildable target/ cache (workers
  # rebuild into a fresh dir). Daily at 05:17 (*-*-* 05:17:00; systemd calendar syntax) (staggered off the 03:15
  # GC / 04:30 optimise window), Persistent so a missed day still runs.
  systemd.user.services.hermes-sweep-targets = lib.mkIf hasHermes {
    Unit.Description = "Sweep stale viewport worktree cargo targets";
    Service = {
      Type = "oneshot";
      ExecStart = "${lib.getExe sweepScript} --apply";
      Nice = 10;
      IOSchedulingClass = "idle";
    };
  };

  systemd.user.timers.hermes-sweep-targets = lib.mkIf hasHermes {
    Unit.Description = "Daily sweep of stale viewport worktree cargo targets";
    Timer = {
      OnCalendar = "*-*-* 05:17:00";
      Persistent = true;
      RandomizedDelaySec = "30m";
    };
    Install.WantedBy = [ "timers.target" ];
  };

  home.packages = lib.mkIf hasHermes [ sweepScript ];
}
