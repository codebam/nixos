{ pkgs, ... }:

{

  # No `cargo` or `gcc` here. Both were system-wide and between them anchored
  # rustc (1.0 GB) and a full gcc (264 MB) in every generation, for toolchains
  # only ever used inside a project. `nix develop` in this flake already
  # provides the Nix ones; anything else belongs in that project's own shell.
  environment.systemPackages = [
    # GE-Proton10-34's winebus SDL backend dynamically loads libSDL3.so.0 via
    # nixpkgs' sdl2-compat, which appimageTools' default FHS env and
    # chaotic-nyx's epic-games-launcher omit. GE-Proton also bundles an older
    # libxkbcommon.so.0.9.2 that shadows the FHS env's libxkbcommon >= 1.10 and
    # breaks libSDL3 loading ("Failed loading SDL3 library"), dropping all
    # evdev/xpad controllers. Move any bundled libxkbcommon aside on launch so
    # future GE-Proton updates keep working, and set SDL_JOYSTICK_DISABLE_UDEV=1
    # (matching nixpkgs' steam wrapper) so SDL3 discovers /dev/input via inotify
    # inside bwrap.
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
                _egl_compat="''${XDG_DATA_HOME:-$HOME/.local/share}/com.epicgames.eglv2/compat/runtime"
                if [ -d "$_egl_compat" ]; then
                  for _f in "$_egl_compat"/*/files/lib/*/libxkbcommon.so*; do
                    case "$_f" in
                      *.bak | *\*) continue ;;
                      *) mv -f "$_f" "$_f.bak" 2>/dev/null || true ;;
                    esac
                  done
                fi
              '';
            }
          );
      };
    })
    pkgs.heroic
    # blender-hip
    # inputs.steel.packages.${pkgs.stdenv.hostPlatform.system}.default
    # inputs.lulu.packages.${pkgs.stdenv.hostPlatform.system}.default
    # Viewport itself is installed by the module above.
  ];
}
