{
  inputs,
  pkgs,
  openrouterKeyFile,
}:
let
  emberStt = inputs.ember-stt.lib.mkEmberStt {
    inherit pkgs;
    inherit openrouterKeyFile;
    glossary = "NixOS, Nix, flake, Home Manager, Hermes, Kanban, Voxtype, DeepSeek, OpenRouter, PipeWire, PulseAudio, PortAudio, Whisper, Tailscale, Cloudflare, viewport, sops-pass, seanbehan.ca, codebam.ca, nixos-server, nixos-desktop, nixos-laptop, nixos-steamdeck, OpenCode, opencode-go, muse-ember, deepseek-v4.1-flash, wt/, CARGO_TARGET_DIR, XDG_RUNTIME_DIR";
  };
in
import ./ember-dictate-app.nix {
  inherit pkgs emberStt openrouterKeyFile;
}
