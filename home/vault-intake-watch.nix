{
  pkgs,
  config,
  lib,
  osConfig,
  ...
}:

let
  # nixos-server only: it holds the headless vault mirror that archiver
  # intakes from (obsidian-vault-sync). Other hosts never watch Intake/.
  isServer = osConfig.networking.hostName == "nixos-server";

  vaultDir = "${config.home.homeDirectory}/Documents/notes";
  intakeDir = "${vaultDir}/Intake";

  # Trigger script: ask the archiver cron to run now. Kept tiny on purpose —
  # dedup intelligence lives in vault-intake-pending.py (the cron monitor:
  # unchanged output suppresses the agent run), so this script only needs to
  # fire on every save. `cron run` requests a real run including delivery; when the monitor
  # output is unchanged (nothing pending, or already processed) Hermes
  # suppresses the agent run, so extra fires cost a tick, not tokens.
  trigger = pkgs.writeShellApplication {
    name = "vault-intake-trigger";
    runtimeInputs = [
      pkgs.coreutils
    ];
    text = ''
      hermes_bin=/etc/profiles/per-user/codebam/bin/hermes
      if [ ! -x "$hermes_bin" ]; then
        echo "vault-intake-trigger: hermes binary missing at $hermes_bin" >&2
        exit 1
      fi
      exec "$hermes_bin" -p archiver cron run e265cf1557c9
    '';
  };

  # Daemon: watch Intake/ (direct children only — Processed/ is excluded by
  # the monitor) and fire the trigger immediately on any create/close-write/
  # move/modify event. Pickup is instant by design (owner preference: files
  # are only dropped in Intake/ once finished, never typed into in place),
  # so there is deliberately no debounce/settle timer here or in the monitor.
  # inotifywait is event-driven, so an idle vault costs nothing and a save
  # wakes archiver in milliseconds.
  daemon = pkgs.writeShellApplication {
    name = "vault-intake-watch";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.inotify-tools
    ];
    text = ''
      intake_dir=${lib.escapeShellArg intakeDir}
      mkdir -p "$intake_dir"
      inotifywait -q -m -e create,close_write,moved_to,modify --format '%e %f' "$intake_dir" |
        while read -r _events _file; do
          ${lib.getExe trigger} >/dev/null 2>&1 || true
        done
    '';
  };
in
{
  systemd.user.services.vault-intake-watch = lib.mkIf isServer {
    Unit = {
      Description = "Watch vault Intake/ and trigger archiver intake on save";
      After = [ "default.target" ];
    };
    Service = {
      Type = "simple";
      ExecStart = lib.getExe daemon;
      Restart = "on-failure";
      RestartSec = 5;
      # A wedged watcher should be loud, not silent: cap restarts per window
      # is left to systemd defaults; the unit simply retries forever.
    };
    Install.WantedBy = [ "default.target" ];
  };

  # Manually runnable for debugging (fire archiver intake now).
  home.packages = lib.mkIf isServer [ trigger ];
}
