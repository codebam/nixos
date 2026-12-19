{
  config,
  pkgs,
  ...
}:
let
  rootDisk = config.nixosServerPersistent.rootDisk;
in
{
  # Vultr vc2-2c-4gb boot layout: the 80 GB local SSD is exposed as virtio-blk
  # (/dev/vda by default; override nixosServerPersistent.rootDisk if the host
  # exposes it under another name). Hybrid GRUB supports both SeaBIOS and
  # UEFI:
  # - bios_grub room for GRUB's i386-pc core image;
  # - a 512 MiB ESP mounted at /boot for UEFI.
  # The separate 200 GB block volume (/dev/vdb) is data only and is mounted at
  # /srv by label `data`. It is formatted once outside disko and is never
  # included in the install-time disk layout, so detaching/reattaching it or
  # reinstalling the OS cannot wipe it.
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
  # persistent-server/configuration/disko.nix on rootDisk; label `data` exists
  # only on the externally formatted 200 GB block volume.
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
    # Required mount (no `nofail`): a missing/unformatted data volume fails
    # boot loudly instead of silently starting an empty CouchDB/git tree on
    # the root disk. On a fresh 200 GB volume run `mkfs.ext4 -L data /dev/vdb`
    # once before first boot (docs/nixos-server-persistent.md).
    "/srv" = {
      device = "/dev/disk/by-label/data";
      fsType = "ext4";
      options = [ "noatime" ];
    };
  };
}
