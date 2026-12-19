{
  config,
  pkgs,
  ...
}:
let
  rootDisk = config.nixosServerPersistent.rootDisk;
in
{
  # Hetzner Cloud cx53 boot layout: the 320 GB local SSD is exposed as /dev/sda
  # by default (override nixosServerPersistent.rootDisk if the host exposes it
  # under another name). Hybrid GRUB supports both SeaBIOS and UEFI:
  # - bios_grub room for GRUB's i386-pc core image;
  # - a 512 MiB ESP mounted at /boot for UEFI.
  # All persistent data lives on this disk under /srv; the separate 200 GB
  # Hetzner Cloud Volume was retired once its data moved onto the main disk.
  boot = {
    kernelPackages = pkgs.linuxPackages;

    kernelParams = [
      "console=ttyS0,115200n8"
      "console=tty0"
    ];

    growPartition = true;

    loader = {
      timeout = 2;
      grub = {
        enable = true;
        device = rootDisk;
        efiSupport = true;
        efiInstallAsRemovable = true;
      };
      efi.canTouchEfiVariables = false;
    };
  };

  # Explicitly standard NixOS layout: no impermanence/preservation and no
  # /persistent paths. Labels `nixos` and `ESP` are created by
  # persistent-server/configuration/disko.nix on rootDisk.
  fileSystems = {
    "/" = {
      device = "/dev/disk/by-label/nixos";
      fsType = "ext4";
      autoResize = true;
    };
    "/boot" = {
      device = "/dev/disk/by-label/ESP";
      fsType = "vfat";
      options = [
        "fmask=0077"
        "dmask=0077"
      ];
    };
  };
}
