_: {
  imports = [
    ../../modules/system/nixpkgs.nix
    ../../modules/system/nix.nix
    ../../modules/system/sysctl.nix
    ../../modules/system/time.nix
    ../../modules/system/xdg.nix
    ../../modules/system/zram.nix
    ../../modules/stylix/default.nix
    ../../modules/lix.nix

    ./boot.nix
    ./hardware.nix
    ./networking.nix
    ./services.nix
    ./security.nix
    ./environment.nix
    ./users.nix
    ./system.nix
  ];
}
