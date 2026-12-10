_: {
  # Remote `nixos-rebuild --elevate=run0` runs `systemd-run --uid=0` inside
  # an SSH session, where polkit has no TTY to prompt on. The supported
  # alternative is the target-architecture `polkit-stdin-agent`; ship it in
  # every toplevel (and enable polkit/run0 support) so a deploying host can
  # use `--ask-elevate-password` against a target that predates this change.
  system.tools.nixos-rebuild.enableRun0Elevation = true;

  security = {
    acme = {
      acceptTerms = true;
      defaults = {
        email = "codebam@riseup.net";
      };
    };

    # wrappers = {
    #   pkexec = {
    #     enable = lib.mkForce false;
    #   };
    # };

    polkit = {
      enable = true;
      extraConfig = ''
        // Allow members of the wheel group to execute any polkit action
        // (including run0) without authentication from any session -- local,
        // user@1000.service, locked, or SSH -- so agents and remote maintenance
        // never stall on an interactive auth prompt.
        polkit.addRule(function(action, subject) {
            if (subject.isInGroup("wheel")) {
                return polkit.Result.YES;
            }
        });
      '';
    };
    pam = {
      services = {
        swaylock = { };
        systemd-run0 = { };
      };
    };
    apparmor = {
      enable = true;
      # No policies here. The six profiles this used to carry were all
      # `flags=(unconfined)` wrapping a bare `userns,` rule -- the Ubuntu idiom
      # for re-permitting unprivileged user namespaces to a named binary when
      # kernel.apparmor_restrict_unprivileged_userns=1. That sysctl does not
      # exist on this kernel (it is an Ubuntu patch; CachyOS ships
      # kernel.unprivileged_userns_clone=1 instead), so every one of them was a
      # no-op. Restricting userns here would also break rootless podman and
      # distrobox. Recover from git history if
      # the config ever moves to a kernel that has the knob.
    };
    rtkit.enable = true;
    sudo.enable = false;
  };
}
