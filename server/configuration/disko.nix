# Disk layout for installing `nixos-server-ephemeral` directly onto a fresh
# Vultr KVM instance with nixos-anywhere (no snapshot; see
# docs/vultr-ephemeral-server.md).
#
# Hybrid GPT layout so the same configuration boots cleanly under both SeaBIOS
# and UEFI:
# - 1 MiB `bios_grub` partition (EF02) for GRUB's BIOS core image.
# - 512 MiB FAT32 ESP (EF00) labelled `ESP`, mounted at /boot.
# - ext4 root filling 100% of the remaining disk, labelled `nixos`.
#
# `disko.enableConfig = false` so disko only partitions and mounts during
# install; the installed system keeps boot.nix's label-based mount contract
# (`/dev/disk/by-label/nixos` and `/dev/disk/by-label/ESP`).
{ lib, ... }:
{
  image.bootMode = lib.mkDefault "bios";

  disko.enableConfig = false;

  disko.devices.disk.main = {
    # Vultr KVM attaches the instance root disk as virtio-blk (/dev/vda).
    device = "/dev/vda";
    type = "disk";
    content = {
      type = "gpt";
      partitions = {
        bios = {
          size = "1M";
          type = "EF02";
        };
        esp = {
          size = "512M";
          type = "EF00";
          content = {
            type = "filesystem";
            format = "vfat";
            mountpoint = "/boot";
            mountOptions = [
              "fmask=0077"
              "dmask=0077"
            ];
            extraArgs = [
              "-n"
              "ESP"
            ];
          };
        };
        root = {
          name = "root";
          size = "100%";
          content = {
            type = "filesystem";
            format = "ext4";
            extraArgs = [
              "-L"
              "nixos"
            ];
            mountpoint = "/";
          };
        };
      };
    };
  };
}
