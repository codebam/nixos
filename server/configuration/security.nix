{ lib, ... }:
{
  system.tools.nixos-rebuild.enableRun0Elevation = true;

  security = {
    wrappers.pkexec.enable = lib.mkForce false;

    polkit = {
      enable = true;
      extraConfig = ''
        // Allow members of the wheel group to execute any polkit action
        // (including run0) without authentication from any session, including
        // SSH and user@1000.service, so agents never stall on an auth prompt.
        polkit.addRule(function(action, subject) {
            if (subject.isInGroup("wheel")) {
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
