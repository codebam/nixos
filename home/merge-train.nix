{
  pkgs,
  config,
  lib,
  osConfig,
  ...
}:

let
  mergeTrainCore = pkgs.writeShellScriptBin "hermes-merge-train-core" ''
    exec ${pkgs.bash}/bin/bash ${./merge-train.sh} "$@"
  '';
  mergeTrainSync = pkgs.writeShellScriptBin "hermes-sync-desktop-branches" ''
    exec ${pkgs.bash}/bin/bash ${./sync-desktop-branches.sh} "$@"
  '';
  mergeTrain = pkgs.writeShellScriptBin "hermes-merge-train" ''
    exec ${pkgs.bash}/bin/bash ${./merge-train-all.sh} "$@"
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
        "MERGE_TRAIN_REPO=${
          lib.optionalString (
            osConfig.networking.hostName == "nixos-desktop"
          ) "${config.home.homeDirectory}/Documents/git/Viewport"
        }${
          lib.optionalString (
            osConfig.networking.hostName != "nixos-desktop"
          ) "${config.home.homeDirectory}/Documents/git/Viewport"
        }"
        # Only the on-demand compute host (nixos-server) syncs from the
        # always-on merge host; desktop has no peer to pull from.
        "MERGE_TRAIN_PEER=${
          lib.optionalString (
            osConfig.networking.hostName == "nixos-server"
          ) "codebam@nixos-desktop.tail7d7a2.ts.net"
        }"
      ];
      TimeoutStartSec = "45min";
    };
  };

  # Exactly ONE host merges and pushes main. That is the always-on desktop:
  # nixos-server is on-demand compute now (Hetzner CCX53, run when in use)
  # and only syncs its finished branches to the desktop, never pushes main.
  systemd.user.timers.hermes-merge-train =
    lib.mkIf (osConfig.networking.hostName == "nixos-desktop")
      {
        Unit.Description = "Every 10 minutes: merge finished viewport Kanban branches";
        Timer = {
          OnCalendar = "*:0/10";
          RandomizedDelaySec = "30s";
        };
        Install.WantedBy = [ "timers.target" ];
      };

  home.packages = [
    mergeTrain
    mergeTrainCore
    mergeTrainSync
  ];
  # sync-desktop-branches.sh ships next to merge-train-all.sh in the store view.
}
