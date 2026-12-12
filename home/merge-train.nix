{ pkgs, config, lib, ... }:

let
  mergeTrain = pkgs.writeShellScriptBin "hermes-merge-train" ''
    exec ${pkgs.bash}/bin/bash ${./merge-train.sh} "$@"
  '';
in
{
  # Unattended merge train for finished Kanban branches (see merge-train.sh):
  # merges wt/<task-id> into main with --no-ff, gates on the narrowest test
  # for what the branch touched, reverts and escalates on failure, pushes in
  # small batches. Runs every 10 minutes; flock prevents overlap, and it is a
  # short-lived script so it can never hit a worker runtime cap.
  systemd.user.services.hermes-merge-train = {
    Unit.Description = "Merge finished viewport Kanban branches into main";
    Service = {
      Type = "oneshot";
      ExecStart = "${lib.getExe mergeTrain}";
      Nice = 10;
      IOSchedulingClass = "idle";
      Environment = [
        "PATH=/run/current-system/sw/bin:/etc/profiles/per-user/${config.home.username}/bin:${config.home.homeDirectory}/.local/bin:/usr/bin:/bin"
        "MERGE_TRAIN_REPO=${config.home.homeDirectory}/git/viewport"
      ];
      TimeoutStartSec = "45min";
    };
  };

  systemd.user.timers.hermes-merge-train = {
    Unit.Description = "Every 10 minutes: merge finished viewport Kanban branches";
    Timer = {
      OnCalendar = "*:0/10";
      RandomizedDelaySec = "30s";
    };
    Install.WantedBy = [ "timers.target" ];
  };

  home.packages = [ mergeTrain ];
}
