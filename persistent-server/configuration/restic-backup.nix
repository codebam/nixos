{
  config,
  lib,
  pkgs,
  ...
}:
let
  # Same encrypted-file structure scan as obsidian-backup.nix: activates
  # automatically once all three SOPS keys exist in secrets/secrets.yaml and
  # the dedicated R2 bucket `nixos-server-backups` has been created.
  # Kept separate from `obsidian-livesync-backups` (which expires at 7 days).
  sopsKeyNames = map builtins.head (
    builtins.filter builtins.isList (
      builtins.split "\n([A-Za-z0-9_.-]+):" (builtins.readFile ../../secrets/secrets.yaml)
    )
  );
  resticConfigured = lib.all (k: builtins.elem k sopsKeyNames) [
    "restic-r2-access-key-id"
    "restic-r2-secret-access-key"
    "restic-password"
  ];
  stageDir = "/run/restic-backups-nixos-server/sqlite";
  bucket = "nixos-server-backups";
in
lib.mkIf resticConfigured {
  sops = {
    secrets = {
      restic-r2-access-key-id = {
        mode = "0400";
      };
      restic-r2-secret-access-key = {
        mode = "0400";
      };
      restic-password = {
        mode = "0400";
      };
    };

    templates = {
      "restic-nixos-server.env" = {
        owner = "root";
        mode = "0400";
        content = ''
          AWS_ACCESS_KEY_ID=${config.sops.placeholder.restic-r2-access-key-id}
          AWS_SECRET_ACCESS_KEY=${config.sops.placeholder.restic-r2-secret-access-key}
          AWS_DEFAULT_REGION=auto
          RESTIC_REPOSITORY=s3:https://${config.sops.placeholder.cloudflare-account-id}.r2.cloudflarestorage.com/${bucket}
        '';
      };
    };
  };

  services.restic.backups.nixos-server = {
    initialize = true;
    environmentFile = config.sops.templates."restic-nixos-server.env".path;
    passwordFile = config.sops.secrets.restic-password.path;
    paths = [
      "/srv/git"
      "/srv/hermes"
      "/srv/backups/obsidian-couchdb"
      stageDir
    ];
    extraBackupArgs = [
      "--exclude-caches"
    ];
    pruneOpts = [
      "--keep-daily 14"
      "--keep-weekly 8"
      "--keep-monthly 12"
    ];
    timerConfig = {
      OnCalendar = "*-*-* 03:15:00";
      Persistent = true;
      RandomizedDelaySec = "15m";
    };
    backupPrepareCommand = ''
      set -euo pipefail
      ${pkgs.coreutils}/bin/rm -rf ${stageDir}
      ${pkgs.coreutils}/bin/install -d -m 0700 ${stageDir}
      snap() {
        local src="$1" name="$2"
        if [ -f "$src" ]; then
          ${pkgs.sqlite}/bin/sqlite3 -bail "$src" ".backup '${stageDir}/''${name}.sqlite'"
        fi
      }
      snap /home/codebam/.hermes/state.db hermes-state
      snap /home/codebam/.hermes/kanban.db hermes-kanban
      snap /home/codebam/.hermes/cron/executions.db hermes-cron-executions
      snap /home/codebam/.hermes/kanban/boards/viewport/kanban.db hermes-viewport-kanban
      for pdir in /home/codebam/.hermes/profiles/*; do
        [ -d "$pdir" ] || continue
        pname="$(${pkgs.coreutils}/bin/basename "$pdir")"
        snap "$pdir/state.db" "profile-''${pname}-state"
        snap "$pdir/projects.db" "profile-''${pname}-projects"
      done
    '';
    backupCleanupCommand = ''
      ${pkgs.coreutils}/bin/rm -rf ${stageDir}
    '';
  };

  systemd.services.restic-backups-nixos-server.serviceConfig = {
    RequiresMountsFor = [ "/srv" ];
    MemoryMax = "1G";
  };
}
