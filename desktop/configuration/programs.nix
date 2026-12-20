{ pkgs, inputs, ... }:

{
  # Desktop-only programs and modules live here, not in modules/default.nix, so
  # the laptop and other hosts never evaluate them.
  imports = [
    ../../modules/programs/gaming.nix
    inputs.curseforge.nixosModules.default
  ];

  gaming.extest = false;

  # The upstream AppImage package is marked unfree; allow only that name on
  # this host.
  nixpkgs.config.allowUnfreePackages = [ "curseforge" ];

  programs.curseforge.enable = true;

  programs.steam.extraPackages = with pkgs; [
    gamescope_git
    mangohud_git
  ];
}
