_:

{
  imports = [
    ../hardware-configuration.nix
    ./nix.nix
    ./services.nix
    ./bench.nix
    ./boot.nix
    ./environment.nix
    ./viewport.nix
    ./networking.nix
    ./jovian.nix
    ./programs.nix
    ./sops.nix
    ./system.nix
    ./preservation.nix
    ./users.nix
  ];
}
