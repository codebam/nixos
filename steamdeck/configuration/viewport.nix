{ pkgs, inputs, ... }:

let
  # The flake's recommended backend, named the way the desktop names it
  # (desktop-laptop/configuration/environment.nix) so the session's Exec below,
  # the portal's declaration and the closure all agree on one build.
  artery = inputs.artery.packages.${pkgs.stdenv.hostPlatform.system}.default;
in
{
  # Screen sharing is routed with the compositor: Artery answers ScreenCast
  # itself and the wlroots portal is the fallback. Without this, screen
  # sharing fails with nothing in any log naming a portal.
  imports = [ inputs.artery.nixosModules.portal ];
  programs.artery.portals.enable = true;
  programs.artery.package = artery;

  environment.systemPackages = [ artery ];

  # SDDM's session entry, and the name "Switch to Desktop" starts:
  # `providedSessions` is what jovian.steam.desktopSession validates against.
  #
  # No `--config`, deliberately: the session reads the user's
  # ~/.config/viewport/config.json (home/viewport.nix) the way the desktop
  # starts it. The flake's session module would pass a config of its own, and
  # the bootstrap keymap defined here would be someone else's.
  services.displayManager.sessionPackages = [
    (pkgs.writeTextFile {
      name = "artery-session";
      destination = "/share/wayland-sessions/artery.desktop";
      text = ''
        [Desktop Entry]
        Name=Artery
        Comment=Zero-Rust Blood Wayland compositor
        Exec=${artery}/bin/artery
        Type=Application
      '';
      passthru.providedSessions = [ "artery" ];
    })
  ];

  # What makes the user manager's session graphical: the compositor starts
  # this target, and the binding carries graphical-session.target with it.
  # xdg-desktop-portal carries Requisite=graphical-session.target as of 1.22
  # and fails its job while that is inactive -- no Settings interface, and
  # every application on a light theme with nothing in the log to say why.
  systemd.user.targets.viewport-session = {
    description = "Viewport compositor session";
    bindsTo = [ "graphical-session.target" ];
    wants = [ "graphical-session-pre.target" ];
    after = [ "graphical-session-pre.target" ];
  };

  # Quitting the desktop must land back in Gaming Mode. sddm's Relogin=true
  # starts `start-gamescope-session` again -- but the user manager survives
  # the switch (Linger=on) and still holds the WAYLAND_DISPLAY this session
  # exported, so gamescope takes it for a parent to nest in ("Failed to
  # connect to wayland socket: wayland-1"), the gaming session dies, and sddm
  # exhausts its retries and leaves no display manager at all.
  #
  # start-gamescope-session already unsets DISPLAY and XAUTHORITY for the
  # same class of reason (leftovers from the previous session, its prologue
  # says); this covers the one it misses.
  systemd.user.services.gamescope-session.serviceConfig.UnsetEnvironment = [
    "WAYLAND_DISPLAY"
  ];
}
