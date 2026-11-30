{ lib, ... }:
{
  system.tools.nixos-rebuild.enableRun0Elevation = true;

  security = {
    wrappers.pkexec.enable = lib.mkForce false;

    polkit = {
      enable = true;
      extraConfig = ''
        polkit.addRule(function(action, subject) {
            if (subject.isInGroup("wheel") &&
                subject.local &&
                subject.active) {
                return polkit.Result.YES;
            }
        });

        polkit.addRule(function(action, subject) {
            var unit = action.lookup("unit");
            if (action.id && action.id.match("org.freedesktop.systemd1.manage-units") &&
                subject.user == "codebam" &&
                unit && unit == "user@1000.service") {
                return polkit.Result.YES;
            }
        });
      '';
    };

    pam.services.systemd-run0 = { };
    apparmor.enable = true;
    sudo.enable = false;
  };
}
