{ pkgs, ... }:
{
  # Standalone push-to-talk dictation (VoxType replacement): ember-dictate
  # toggles recording from the default PipeWire/Pulse source, transcribes
  # and cleans up in one Ember step (home/ember-stt.nix), types the result
  # at the cursor and always copies it to the clipboard. No daemon and no
  # Hermes involvement; state is a pidfile + wav in $XDG_RUNTIME_DIR.
  # OPENROUTER_API_KEY is read from the environment at run time (the
  # desktop session provides it via sops/home-manager session variables);
  # the key never enters the store.
  home.packages = [
    (import ./ember-dictate-app.nix { inherit pkgs; })
  ];
}
