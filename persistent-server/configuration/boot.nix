{
  config,
  pkgs,
  ...
}:
let
  rootDisk = config.nixosServerPersistent.rootDisk;
in
{
  # OVH VPS-3 boot layout: root disk exposed as virtio-blk (/dev/vda by
  # default; override nixosServerPersistent.rootDisk if the host exposes it
  # under another name). Hybrid GRUB supports both SeaBIOS and UEFI:
  # - bios_grub room for GRUB's i386-pc core image;
  # - a 512 MiB ESP mounted at /boot for UEFI.
  # The second 200 GB disk is data only (/srv); its mount is in fileSystems.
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
  # /persistent paths. Labels are created by persistent-server/configuration/disko.nix
  # and match the installer's mount contract.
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
    "/srv" = {
      device = "/dev/disk/by-label/data";
      fsType = "ext4";
      options = [ "noatime" ];
    };
  };
}
