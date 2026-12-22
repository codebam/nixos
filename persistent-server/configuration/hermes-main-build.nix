{ pkgs, ... }:
let
  # Why this lives here (not in home/): it must run even when Hermes itself
  # is broken — it is the mechanism that repairs Hermes. A user timer would
  # die with the gateway's user-manager state; a system timer does not.
  buildScript = pkgs.writeShellScript "hermes-main-build" (builtins.readFile ./hermes-main-build.sh);
in
{
  # Rolls the hermes-agent flake input to upstream `main` four times a day
  # (00:17 / 06:17 / 12:17 / 18:17 local, jittered): updates the lock,
  # builds the package as a gate, and only then commits+pushes the bump.
  # The running gateway is NEVER switched by this unit — deployment stays
  # a deliberate `nixos-rebuild switch`, so a bad main can be built,
  # inspected, and rolled back without ever reaching the live session.
  systemd.services.hermes-main-build = {
    description = "Roll hermes-agent lock to upstream main (build-gated, no switch)";
    wants = [ "network-online.target" ];
    after = [ "network-online.target" ];
    unitConfig.RequiresMountsFor = [ "/srv" ];
    serviceConfig = {
      Type = "oneshot";
      User = "codebam";
      Group = "users";
      WorkingDirectory = "/home/codebam/nixos";
      ExecStart = "${buildScript}";
      # Same 24G envelope as the gateway cgroup: a Hermes package build
      # must never starve nixbot/daemon builds or be OOM-killed opaquely.
      MemoryMax = "24G";
      MemorySwapMax = "8G";
      Nice = 10;
      IOSchedulingClass = "idle";
      TimeoutStartSec = "2h";
    };
  };

  systemd.timers.hermes-main-build = {
    description = "Four hermes-agent main rolls per day";
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnCalendar = [
        "*-*-* 00:17:00"
        "*-*-* 06:17:00"
        "*-*-* 12:17:00"
        "*-*-* 18:17:00"
      ];
      Persistent = true;
      RandomizedDelaySec = "10m";
      Unit = "hermes-main-build.service";
    };
  };
}
