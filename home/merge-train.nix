{
  pkgs,
  config,
  lib,
  osConfig,
  ...
}:

let
  mergeTrainSh = builtins.path {
    path = ./merge-train.sh;
    name = "merge-train.sh";
  };
  mergeTrainAllSh = builtins.path {
    path = ./merge-train-all.sh;
    name = "merge-train-all.sh";
  };
  mergeTrainCore = pkgs.writeShellScriptBin "hermes-merge-train-core" ''
    exec ${pkgs.bash}/bin/bash ${mergeTrainSh} "$@"
  '';
  mergeTrain = pkgs.writeShellScriptBin "hermes-merge-train" ''
    exec ${pkgs.bash}/bin/bash ${mergeTrainAllSh} "$@"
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
      ];
      TimeoutStartSec = "45min";
    };
  };

  # Exactly ONE host merges and pushes main. That is the always-on desktop:
  # nixos-server is the persistent Hetzner cx53 host and nixos-server-ephemeral
  # is the on-demand Vultr compute host. Compute hosts publish finished branches
  # to origin as wt/<task-id> and never merge or push main, so no ssh path
  # between hosts is needed.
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
  ];
}
