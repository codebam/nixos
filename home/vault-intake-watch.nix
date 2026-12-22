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

  settleSeconds = 61;

  vaultDir = "${config.home.homeDirectory}/Documents/notes";
  intakeDir = "${vaultDir}/Intake";

  # Trigger script: ask the archiver cron to run now. Kept tiny on purpose —
  # all settling/dedup intelligence lives in vault-intake-pending.py (the
  # cron monitor), so this script only needs to fire on every editor save.
  # `cron run` requests a real run including delivery; when the monitor
  # output is unchanged (nothing settled yet, or already processed) Hermes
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
  # the monitor) and fire the trigger only after the directory has been
  # quiet for a full settle window. inotifywait is event-driven, so an idle
  # vault costs nothing; edits keep resetting the timer, so a file saved at
  # T is handed to archiver at ~T+61s and never while still being typed in.
  # The monitor's own 60s mtime gate is the second lock on the same rule.
  daemon = pkgs.writeShellApplication {
    name = "vault-intake-watch";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.inotify-tools
    ];
    text = ''
      intake_dir=${lib.escapeShellArg intakeDir}
      mkdir -p "$intake_dir"
      # Drain events; every event re-arms the quiet timer. `read -t` times
      # out after ${toString settleSeconds}s of silence, which is the single
      # "settled" signal that fires archiver. The inner loop therefore emits
      # at most one trigger per burst of edits.
      settle_seconds=${toString settleSeconds}
      inotifywait -q -m -e create,close_write,moved_to,modify --format '%e %f' "$intake_dir" |
        while true; do
          while read -r -t "$settle_seconds" _events _file; do
            :
          done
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
