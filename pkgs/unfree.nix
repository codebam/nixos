# Unfree package names this flake is willing to build. Defined once and read by
# both the NixOS hosts (modules/system/nixpkgs.nix, via the `unfreePackages`
# option) and the flake's `packages` output, so the two cannot disagree about
# what is allowed. Keep sorted.
[
  "antigravity-cli"
  "discord"
  "discord-phoenix"
  "discord-phoenix-icons"
  "discord-phoenix-payload"
  "discord-phoenix-unwrapped"
  "discord-unwrapped"
  "epic-games-launcher"
  "google-chrome"
  "kimi-code"
  "libretro-fbneo"
  "libretro-genesis-plus-gx"
  "libretro-snes9x"
  "obsidian"
  "steam"
  "steam-jupiter-unwrapped"
  "steam-original"
  "steam-run"
  "steam-unwrapped"
  "steamdeck-hw-theme"
  "steamcmd"
  "xerj"
  "xerj-model-bundle"
]
