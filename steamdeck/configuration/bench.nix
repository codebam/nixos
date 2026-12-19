{ pkgs, ... }:

{
  # A VT a remote agent can borrow for a benchmark run.
  #
  # sudo is off on purpose (modules/security/default.nix), while wheel gets
  # unconditional passwordless polkit (including SSH) by design. This unit
  # gives a remote benchmark a clean, repeatable way to borrow tty2 for a
  # fixed harness and hand tty1 back afterward without invoking an ad-hoc shell.
  #
  # `systemctl start viewport-bench@deck.service` runs ~/bench/deck.sh as
  # codebam. The command lives in codebam's home so iterating on the harness
  # needs no rebuild; the unit itself is fixed, so nothing written to /tmp can
  # name it.
  systemd.services."viewport-bench@" = {
    description = "Viewport benchmark on tty2 (%i)";
    serviceConfig = {
      Type = "oneshot";
      # getty@.service does the same: PAMName=login is what registers a logind
      # session, and a session on seat0 is what libseat requires before it will
      # hand a compositor the DRM node. Without it the harness would start and
      # fail at the first device.
      User = "codebam";
      Group = "users";
      PAMName = "login";
      TTYPath = "/dev/tty2";
      TTYReset = true;
      TTYVHangup = true;
      TTYVTDisallocate = false;
      StandardInput = "tty";
      TimeoutStartSec = 600;
      Environment = [
        "XDG_RUNTIME_DIR=/run/user/1000"
        "HOME=/home/codebam"
      ];
      # The one privileged step: activating a VT needs CAP_SYS_TTY_CONFIG.
      # `+` runs this line with the manager's privileges and nothing else.
      ExecStartPre = "+${pkgs.kbd}/bin/chvt 2";
      ExecStart = "${pkgs.bash}/bin/bash /home/codebam/bench/%i.sh";
      ExecStopPost = "+${pkgs.kbd}/bin/chvt 1";
    };
  };

  # Explicit unit-scoped grant for codebam to start and stop viewport-bench@*
  # from any session. Redundant while modules/security/default.nix grants wheel
  # passwordless polkit unconditionally, and kept as documentation/guardrail if
  # the global wheel rule is ever narrowed.
  security.polkit.extraConfig = ''
    polkit.addRule(function(action, subject) {
        var unit = action.lookup("unit");
        if (action.id == "org.freedesktop.systemd1.manage-units" &&
            subject.user == "codebam" &&
            unit && unit.match(/^viewport-bench@[a-z0-9-]+\.service$/)) {
            return polkit.Result.YES;
        }
    });
  '';
}
