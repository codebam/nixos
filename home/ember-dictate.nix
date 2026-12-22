{
  inputs,
  osConfig,
  pkgs,
  ...
}:
let
  emberDictate = import ./ember-dictate-package.nix {
    inherit inputs pkgs;
    openrouterKeyFile = osConfig.sops.secrets.openrouter-api-key.path;
  };
in
{
  # Standalone push-to-talk dictation (VoxType replacement): ember-dictate
  # records from the default PipeWire/Pulse source, transcribes and cleans up
  # in one Ember step (inputs.ember-stt), types the result at the cursor and
  # always copies it to the clipboard. No Hermes involvement; state is a
  # flock-guarded pidfile + per-session wav in $XDG_RUNTIME_DIR.
  #
  # Triggers:
  # - Both mouse side buttons held together on the desktop (push-to-talk:
  #   record while both are held, stop on the first release), handled by the
  #   desktop system service `ember-dictate-mouse.service` calling
  #   `ember-dictate start` / `stop`. Pressing one side button alone still
  #   delivers its normal click (Back/Forward). Both modes are idempotent so
  #   press and release edges never double-start or re-transcribe stale audio.
  # - Mod4+c toggles recording (fallback keyboard chord, bound in
  #   home/viewport.nix).
  #
  # Typing goes through wtype on Wayland, with ydotool as fallback; ydotoold
  # holds /dev/uinput and runs bound to the graphical session. A keybind- or
  # service-spawned process inherits no OPENROUTER_API_KEY, so the script
  # falls back to reading the sops secret file path (never stored in the store).
  home.packages = [ emberDictate ];

  systemd.user.services.ydotool = {
    Unit = {
      Description = "ydotool daemon (virtual keyboard for ember-dictate)";
      After = [ "graphical-session-pre.target" ];
      PartOf = [ "graphical-session.target" ];
    };
    Service = {
      ExecStart = "${pkgs.ydotool}/bin/ydotoold";
      Restart = "on-failure";
      RestartSec = 2;
    };
    Install.WantedBy = [ "graphical-session.target" ];
  };
}
