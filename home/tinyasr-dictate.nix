{ pkgs, ... }:
let
  tinyasrDictate = import ./tinyasr-dictate-package.nix { inherit pkgs; };
in
{
  # Standalone push-to-talk dictation (VoxType replacement): tinyasr-dictate
  # records from the default PipeWire/Pulse source and live-transcribes with
  # local TinyASR (audio.cpp + atrezonator/TinyASR-GGUF, model fetched by
  # pirateface into the HuggingFace cache), typing committed words at the
  # cursor as they are recognized and copying the final text to the clipboard.
  # No Hermes or cloud STT involvement; state is a flock-guarded pidfile +
  # per-session raw PCM in $XDG_RUNTIME_DIR.
  #
  # Triggers:
  # - Mod4+c toggles recording (keyboard chord, bound in home/viewport.nix).
  #
  # Typing goes through wtype on Wayland, with ydotool as fallback; ydotoold
  # holds /dev/uinput and runs bound to the graphical session.
  home.packages = [ tinyasrDictate ];

  systemd.user.services.ydotool = {
    Unit = {
      Description = "ydotool daemon (virtual keyboard for tinyasr-dictate)";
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
