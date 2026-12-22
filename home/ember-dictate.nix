{
  lib,
  osConfig,
  pkgs,
  ...
}:
{
  # Standalone push-to-talk dictation (VoxType replacement): ember-dictate
  # toggles recording from the default PipeWire/Pulse source, transcribes
  # and cleans up in one Ember step (home/ember-stt.nix), types the result
  # at the cursor and always copies it to the clipboard. No Hermes
  # involvement; state is a pidfile + wav in $XDG_RUNTIME_DIR.
  #
  # Why the two additions below exist:
  # - Typing goes through ydotool, which needs its daemon (ydotoold holds
  #   /dev/uinput). The unit lives here, bound to the graphical session,
  #   so it is running whenever the keybind can fire. Without it the app
  #   recorded and transcribed but silently typed nothing.
  # - The OpenRouter key reaches the app only if the environment carries
  #   it. A keybind-spawned process inherits the compositor's (empty)
  #   environment, so the app reads /run/secrets/openrouter-api-key
  #   itself when OPENROUTER_API_KEY is unset. The secret path is passed
  #   as a plain (non-secret) string; the value never enters the store.
  home.packages = [
    (import ./ember-dictate-app.nix {
      inherit pkgs;
      openrouterKeyFile = osConfig.sops.secrets.openrouter-api-key.path;
    })
  ];

  systemd.user.services.ydotool = {
    Unit = {
      Description = "ydotool daemon (virtual keyboard for ember-dictate)";
      After = [ "graphical-session-pre.target" ];
      PartOf = [ "graphical-session.target" ];
    };
    Service = {
      ExecStart = "${lib.getExe pkgs.ydotool} daemon";
      Restart = "on-failure";
      RestartSec = 2;
    };
    Install.WantedBy = [ "graphical-session.target" ];
  };
}
