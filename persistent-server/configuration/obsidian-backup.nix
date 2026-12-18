{
  config,
  lib,
  pkgs,
  ...
}:
let
  # Same encrypted-file structure scan as sops.nix: the R2 backup is optional
  # until the manager adds both credentials to secrets/secrets.yaml. The
  # service/timer/templates appear on the next build after both keys exist.
  sopsKeyNames = map builtins.head (
    builtins.filter builtins.isList (
      builtins.split "\n([A-Za-z0-9_.-]+):" (builtins.readFile ../../secrets/secrets.yaml)
    )
  );
  r2Configured =
    builtins.elem "r2-obsidian-backups-access-key-id" sopsKeyNames
    && builtins.elem "r2-obsidian-backups-secret-access-key" sopsKeyNames;
  cfg = config.services."obsidian-couchdb-backups";

  backupScript = pkgs.writeShellApplication {
    name = "obsidian-couchdb-backup";
    runtimeInputs = with pkgs; [
      coreutils
      curl
      findutils
      gzip
      rclone
    ];
    text = builtins.readFile ./obsidian-backup.sh;
  };
in
{
  options.services."obsidian-couchdb-backups" = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Enable the nightly CouchDB dump to Cloudflare R2 once both R2 SOPS keys exist.";
    };
    bucket = lib.mkOption {
      type = lib.types.str;
      default = "obsidian-livesync-backups";
      description = "Cloudflare R2 bucket holding the nightly CouchDB dumps.";
    };
    prefix = lib.mkOption {
      type = lib.types.str;
      default = "nixos-server-persistent/obsidiannotes";
      description = "Object key prefix inside the R2 bucket.";
    };
    localDir = lib.mkOption {
      type = lib.types.str;
      default = "/srv/backups/obsidian-couchdb";
      description = "Directory on the data disk where dumps are staged before upload.";
    };
    keepDays = lib.mkOption {
      type = lib.types.int;
      default = 7;
      description = "Retention window in days, applied to local dumps and mirrored to R2 (matches the bucket's 7-day lifecycle).";
    };
    schedule = lib.mkOption {
      type = lib.types.str;
      default = "*-*-* 02:30:00";
      description = "systemd OnCalendar expression for the nightly backup timer.";
    };
    rcloneRemote = lib.mkOption {
      type = lib.types.str;
      default = "couchdb-r2";
      description = "rclone remote section name assembled from SOPS placeholders.";
    };
  };

  config = lib.mkMerge [
    {
      systemd.tmpfiles.rules = [ "d ${cfg.localDir} 0700 root root -" ];
    }

    # Keep the service/timer definitions in the generated config even before
    # the R2 SOPS keys exist, but disabled; as soon as both keys are present
    # (and `enable` stays true), the next rebuild enables them and adds the
    # SOPS-rendered credential files.
    {
      systemd.services.obsidian-couchdb-backup = {
        description = "Dump Obsidian CouchDB and upload nightly to Cloudflare R2";
        enable = r2Configured && cfg.enable;
        wantedBy = lib.optional (r2Configured && cfg.enable) "multi-user.target";
        wants = [ "couchdb.service" ];
        requires = [ "couchdb.service" ];
        after = [ "couchdb.service" ];
        unitConfig.RequiresMountsFor = [
          "/srv"
          "/srv/couchdb"
        ];
        environment = {
          COUCHDB_URL = "http://127.0.0.1:5984";
          COUCHDB_DATABASE = "obsidiannotes";
          BACKUP_LOCAL_DIR = cfg.localDir;
          BACKUP_KEEP_DAYS = toString cfg.keepDays;
          R2_BUCKET = cfg.bucket;
          R2_PREFIX = cfg.prefix;
          RCLONE_REMOTE = cfg.rcloneRemote;
        }
        // lib.optionalAttrs r2Configured {
          RCLONE_CONFIG_PATH = config.sops.templates."obsidian-couchdb-backup-rclone.conf".path;
        };
        serviceConfig = {
          Type = "oneshot";
          User = "root";
          Group = "root";
          RuntimeDirectory = "obsidian-couchdb-backup";
          RuntimeDirectoryMode = "0700";
          ReadWritePaths = [ cfg.localDir ];
          TimeoutStartSec = "4h";
          Nice = 10;
          IOSchedulingClass = "idle";
          NoNewPrivileges = true;
          PrivateDevices = true;
          PrivateTmp = true;
          ProtectControlGroups = true;
          ProtectHome = true;
          ProtectKernelLogs = true;
          ProtectKernelModules = true;
          ProtectKernelTunables = true;
          ProtectSystem = "strict";
          LockPersonality = true;
          RestrictRealtime = true;
          RestrictAddressFamilies = [
            "AF_INET"
            "AF_INET6"
            "AF_UNIX"
          ];
        }
        // lib.optionalAttrs r2Configured {
          ExecStart = lib.getExe backupScript;
          EnvironmentFile = config.sops.templates."obsidian-couchdb-backup.env".path;
        };
      };

      systemd.timers.obsidian-couchdb-backup = {
        description = "Nightly Obsidian CouchDB backup to Cloudflare R2";
        enable = r2Configured && cfg.enable;
        wantedBy = lib.optional (r2Configured && cfg.enable) "timers.target";
        timerConfig = {
          OnCalendar = cfg.schedule;
          Persistent = true;
          RandomizedDelaySec = "15m";
          Unit = "obsidian-couchdb-backup.service";
        };
      };
    }

    (lib.mkIf (r2Configured && cfg.enable) {
      # Credentials are rendered root-only from SOPS; the script never receives
      # them on the command line. `no_check_bucket` keeps rclone from creating
      # a missing bucket: the manager creates it explicitly and upload fails
      # loudly if the name or credentials are wrong.
      sops.templates."obsidian-couchdb-backup.env" = {
        owner = "root";
        mode = "0400";
        content = ''
          COUCHDB_ADMIN_PASSWORD=${config.sops.placeholder.couchdb-admin-password}
        '';
      };

      sops.templates."obsidian-couchdb-backup-rclone.conf" = {
        owner = "root";
        mode = "0400";
        content = ''
          [${cfg.rcloneRemote}]
          type = s3
          provider = Cloudflare
          access_key_id = ${config.sops.placeholder.r2-obsidian-backups-access-key-id}
          secret_access_key = ${config.sops.placeholder.r2-obsidian-backups-secret-access-key}
          endpoint = https://${config.sops.placeholder.cloudflare-account-id}.r2.cloudflarestorage.com
          region = auto
          no_check_bucket = true
        '';
      };
    })
  ];
}
