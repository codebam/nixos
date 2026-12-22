{ pkgs, ... }:
let
  # Why this lives here (not in home/): it must run even when Hermes itself
  # is broken — it keeps the flake lock fresh independent of the gateway.
  # A user timer would die with the gateway's user-manager state; a system
  # timer does not.
  # writeShellApplication (not writeShellScript): the script calls flock,
  # git, gh, python3 and nix by name, and a system unit's PATH is only the
  # minimal coreutils/findutils/grep/sed/systemd set — bare names fail.
  buildScript = pkgs.writeShellApplication {
    name = "hermes-main-build";
    runtimeInputs = with pkgs; [
      util-linux
      git
      gh
      python3
      nix
    ];
    text = builtins.readFile ./hermes-main-build.sh;
  };
in
{
  # Rolls the hermes-agent flake input to upstream `main` every four
  # hours (00:17 / 04:17 / 08:17 / 12:17 / 16:17 / 20:17 local, jittered):
  # updates the lock and commits+pushes only when it changed. Lock-only
  # by design — no builds (fetch-only update; verification happens on
  # deliberate switches and in nixbot CI). The running gateway is NEVER
  # switched by this unit; deployment stays a deliberate
  # `nixos-rebuild switch`.
  systemd.services.hermes-main-build = {
    description = "Roll hermes-agent lock to upstream main every 4 hours (lock-only, no switch)";
    wants = [ "network-online.target" ];
    after = [ "network-online.target" ];
    unitConfig.RequiresMountsFor = [ "/srv" ];
    serviceConfig = {
      Type = "oneshot";
      User = "codebam";
      Group = "users";
      WorkingDirectory = "/home/codebam/nixos";
      ExecStart = "${buildScript}/bin/hermes-main-build";
      # Fetch-only update + one fetch/push: seconds of work, tiny envelope.
      Nice = 10;
      IOSchedulingClass = "idle";
      TimeoutStartSec = "30m";
    };
  };

  systemd.timers.hermes-main-build = {
    description = "Hermes-agent lock roll every 4 hours";
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnCalendar = "*-*-* 00,04,08,12,16,20:17:00";
      Persistent = true;
      RandomizedDelaySec = "10m";
      Unit = "hermes-main-build.service";
    };
  };
}
