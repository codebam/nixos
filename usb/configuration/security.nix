_: {
  system.tools.nixos-rebuild.enableRun0Elevation = true;

  security = {
    polkit = {
      enable = true;
      extraConfig = ''
        // Allow wheel members to run polkit actions (including run0) without
        // stalling on interactive auth prompts across TTY/Wayland/SSH sessions.
        polkit.addRule(function(action, subject) {
            if (subject.isInGroup("wheel")) {
                return polkit.Result.YES;
            }
        });
      '';
    };
    pam.services = {
      swaylock = { };
      systemd-run0 = { };
    };
    apparmor.enable = true;
    rtkit.enable = true;
    sudo.enable = false;
  };
}
