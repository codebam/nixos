{ lib, ... }:
{
  # chaotic's sway-unwrapped_git (behind pkgs.sway_git) carries nixpkgs' sway
  # 1.12 patch handle-libinput-config-scroll-circular, which sway master
  # 31fd3b9 (2026-12-14) already contains -- the patch phase fails with
  # "Reversed (or previously applied) patch detected" and the whole desktop
  # closure stops there. Drop the now-redundant patch until chaotic stops
  # carrying it. mkAfter matters: chaotic's overlay is applied after the local
  # nixpkgs.nix overlay, so a plain entry there is shadowed (it did not take).
  nixpkgs.overlays = lib.mkAfter [
    (final: prev: {
      sway-unwrapped_git = prev.sway-unwrapped_git.overrideAttrs (old: {
        patches = builtins.filter (
          p: !(lib.hasSuffix "handle-libinput-config-scroll-circular.patch" (toString p))
        ) (old.patches or [ ]);
      });
      # chaotic also defines sway_git from final.sway-unwrapped_git, but its
      # closure kept the unfiltered intermediate; rebuild the wrapper here
      # against the filtered unwrapped so programs.sway.package picks it up.
      sway_git = prev.sway.override {
        sway-unwrapped = final.sway-unwrapped_git;
      };
    })
  ];
}
