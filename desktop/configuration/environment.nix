{ pkgs, inputs, ... }:

{
  # The session module rather than the hand-rolled portal wiring this file
  # used to carry: `enable` installs the package, the display-manager session
  # entry, seatd, polkit, the lock screen's PAM policy and the portal routing
  # — ScreenCast answered by the compositor itself, wlr the fallback — in one
  # place upstream, where anyone else using the flake gets the same.
  imports = [ inputs.viewport.nixosModules.default ];

  programs.viewport = {
    enable = true;

    # The bootstrap config stays the user's: home/viewport.nix writes
    # ~/.config/viewport/config.json (the stylix wallpaper, the screenshot
    # bindings, the OLED gradient). --config names the one file the
    # compositor reads, so a generated one would shadow it, not merge with it.
    userConfig = true;

    # The chromium backend's engine, named: nixpkgs' Google Chrome rather
    # than chromium — same Blink, same DevTools protocol. The wrapper sets
    # VIEWPORT_CHROMIUM_BIN with --set-default, so the environment can still
    # override it at runtime.
    chromiumBinary = "${pkgs.google-chrome}/bin/google-chrome-stable";
  };

  # No `cargo` or `gcc` here. Both were system-wide and between them anchored
  # rustc (1.0 GB) and a full gcc (264 MB) in every generation, for toolchains
  # only ever used inside a project. `nix develop` in this flake already
  # provides the Nix ones; anything else belongs in that project's own shell.
  environment.systemPackages = [
    # GE-Proton10-34's winebus SDL backend dynamically loads libSDL3.so.0
    # ("Failed loading SDL3 library"), which appimageTools' default FHS env and
    # chaotic-nyx's epic-games-launcher omit, causing evdev/xpad controllers
    # (like the 8BitDo Ultimate 2C) to be deferred to SDL and dropped.
    # SDL_JOYSTICK_DISABLE_UDEV=1 matches nixpkgs' steam wrapper so SDL3
    # discovers /dev/input via inotify inside bwrap.
    (pkgs.epic-games-launcher.override {
      appimageTools = pkgs.appimageTools // {
        wrapType2 =
          args:
          pkgs.appimageTools.wrapType2 (
            args
            // {
              extraPkgs = p: (args.extraPkgs or (_: [ ]) p) ++ [ p.sdl3 ];
              extraProfile = (args.extraProfile or "") + ''
                export SDL_JOYSTICK_DISABLE_UDEV=1
              '';
            }
          );
      };
    })
    # blender-hip
    # inputs.steel.packages.${pkgs.stdenv.hostPlatform.system}.default
    # inputs.lulu.packages.${pkgs.stdenv.hostPlatform.system}.default
    # Viewport itself is installed by the module above.
  ];
}
