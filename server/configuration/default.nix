{ modulesPath, ... }:
{
  imports = [
    (modulesPath + "/profiles/qemu-guest.nix")

    ../../modules/system/nixpkgs.nix
    ../../modules/system/nix.nix
    ../../modules/system/journald.nix
    ../../modules/system/sysctl.nix
    ../../modules/system/time.nix
    ../../modules/system/zram.nix
    ../../modules/programs/pass-sops.nix
    ../../modules/lix.nix
    ../../modules/users/subids.nix

    ./boot.nix
    ./disko.nix
    ./networking.nix
    ./tailscale.nix
    ./nix.nix
    ./nix-serve.nix
    ./services.nix
    ./security.nix
    ./environment.nix
    ./virtualisation.nix
    ./users.nix
    ./cloudflared.nix
    ./sops.nix
    ./system.nix
  ];
}
