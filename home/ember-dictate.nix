{
  inputs,
  osConfig,
  pkgs,
  ...
}:
let
  emberStt = inputs.ember-stt.lib.mkEmberStt {
    inherit pkgs;
    openrouterKeyFile = osConfig.sops.secrets.openrouter-api-key.path;
    glossary = "NixOS, Nix, flake, Home Manager, Hermes, Kanban, Voxtype, DeepSeek, OpenRouter, PipeWire, PulseAudio, PortAudio, Whisper, Tailscale, Cloudflare, viewport, sops-pass, seanbehan.ca, codebam.ca, nixos-server, nixos-desktop, nixos-laptop, nixos-steamdeck, OpenCode, opencode-go, muse-ember, deepseek-v4.1-flash, wt/, CARGO_TARGET_DIR, XDG_RUNTIME_DIR";
  };
in
{
  # Standalone push-to-talk dictation (VoxType replacement): ember-dictate
  # toggles recording from the default PipeWire/Pulse source, transcribes
  # and cleans up in one Ember step (inputs.ember-stt), types the result
  # at the cursor and always copies it to the clipboard. No Hermes
  # involvement; state is a pidfile + wav in $XDG_RUNTIME_DIR.
  #
  # Why the two additions below exist:
  # - Typing goes through wtype on Wayland, with ydotool as fallback;
  #   ydotoold holds /dev/uinput and runs bound to the graphical session.
  # - The OpenRouter key reaches the app only if the environment carries
  #   it. A keybind-spawned process inherits the compositor's (empty)
  #   environment, so both ember-dictate and ember-stt fall back to
  #   /run/secrets/openrouter-api-key when OPENROUTER_API_KEY is unset.
  #   The secret path is passed as a plain string; the value never enters
  #   the store.
  home.packages = [
    (import ./ember-dictate-app.nix {
      inherit pkgs emberStt;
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
      ExecStart = "${pkgs.ydotool}/bin/ydotoold";
      Restart = "on-failure";
      RestartSec = 2;
    };
    Install.WantedBy = [ "graphical-session.target" ];
  };
}
