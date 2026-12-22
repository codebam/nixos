_:

{
  imports = [
    ../hardware-configuration.nix
    ./networking.nix
    ./boot.nix
    ./power.nix
    ./sops.nix
    ./system.nix
  ];
}
