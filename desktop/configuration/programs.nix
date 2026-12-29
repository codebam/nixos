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

  # Local AI source-code security scanner for auditing program source; desktop
  # only so the other hosts never carry the standalone binary.
  # Helium browser is desktop-only as well (packaged from its release .deb).
  environment.systemPackages = [
    pkgs.openhack
    pkgs.helium
  ];

  programs.steam.extraPackages = with pkgs; [
    gamescope_git
    mangohud_git
  ];
}
