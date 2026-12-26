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
  mergeTrainArteryVeinPy = builtins.path {
    path = ./merge-train-artery-vein.py;
    name = "merge-train-artery-vein.py";
  };
  mergeTrainCore = pkgs.writeShellScriptBin "hermes-merge-train-core" ''
    exec ${pkgs.bash}/bin/bash ${mergeTrainSh} "$@"
  '';
  mergeTrain = pkgs.writeShellScriptBin "hermes-merge-train" ''
    exec ${pkgs.bash}/bin/bash ${mergeTrainAllSh} "$@"
  '';
  mergeTrainArteryVein = pkgs.writeShellScriptBin "hermes-artery-vein-merge-train" ''
    exec ${pkgs.python3}/bin/python3 ${mergeTrainArteryVeinPy} "$@"
  '';
in
{
  # Unattended merge train for finished Kanban branches (see merge-train.sh):
  # merges wt/<task-id> into main with --no-ff, gates on the narrowest test
  # for what the branch touched, reverts and escalates on failure, pushes in
  # small batches. Runs every 10 minutes; flock prevents overlap, and it is a
  # short-lived script so it can never hit a worker runtime cap.
  systemd.user = {
    services = {
      hermes-merge-train = {
        Unit = {
          Description = "Merge finished viewport Kanban branches into main";
          # Timer-driven oneshot: never block home-manager activation waiting
          # for a multi-minute merge-train run to restart during switch.
          X-SwitchMethod = "keep-old";
        };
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

      # Unattended gated merge train for finished artery + vein Kanban branches
      # (see merge-train-artery-vein.py). Runs on persistent nixos-server where
      # /srv/git/{vein,artery} and the artery-vein Kanban board live.
      hermes-artery-vein-merge-train = lib.mkIf (osConfig.networking.hostName == "nixos-server") {
        Unit = {
          Description = "Merge finished artery and vein Kanban branches into main";
          # Timer-driven oneshot: never block home-manager activation waiting
          # for a multi-minute merge-train run to restart during switch.
          X-SwitchMethod = "keep-old";
        };
        Service = {
          Type = "oneshot";
          ExecStart = "${lib.getExe mergeTrainArteryVein}";
          Nice = 10;
          IOSchedulingClass = "idle";
          Environment = [
            "PATH=/run/current-system/sw/bin:/etc/profiles/per-user/${config.home.username}/bin:${config.home.homeDirectory}/.local/bin:/usr/bin:/bin"
            "MERGE_TRAIN_BOARD=artery-vein"
            "MERGE_TRAIN_VEIN_REPO=/srv/git/vein"
            "MERGE_TRAIN_ARTERY_REPO=/srv/git/artery"
          ];
          TimeoutStartSec = "45min";
        };
      };
    };

    # Exactly ONE host merges and pushes main per repo: desktop owns Viewport;
    # persistent nixos-server owns /srv/git/{vein,artery}.
    timers = {
      hermes-merge-train = lib.mkIf (osConfig.networking.hostName == "nixos-desktop") {
        Unit.Description = "Every 10 minutes: merge finished viewport Kanban branches";
        Timer = {
          OnCalendar = "*:0/10";
          RandomizedDelaySec = "30s";
        };
        Install.WantedBy = [ "timers.target" ];
      };

      hermes-artery-vein-merge-train = lib.mkIf (osConfig.networking.hostName == "nixos-server") {
        Unit.Description = "Every 5 minutes: merge finished artery and vein Kanban branches";
        Timer = {
          OnCalendar = "*:0/5";
          RandomizedDelaySec = "15s";
        };
        Install.WantedBy = [ "timers.target" ];
      };
    };
  };

  home.packages = [
    mergeTrain
    mergeTrainCore
    mergeTrainArteryVein
  ];
}
