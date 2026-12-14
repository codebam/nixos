# Disk layout for installing this host directly onto a Hetzner Cloud server
# with nixos-anywhere (docs/hetzner-ephemeral-server.md, "Plan B"). It exists
# because there is no way to upload a qcow2 to this account (no console Images
# page, no Snapshots upload button, no POST /images in the public API), so the
# snapshot is built by installing NixOS onto a throwaway server and running
# `hcloud server create-image` on it.
#
# Three properties are deliberate:
#
# 1. MBR + GRUB, not GPT + systemd-boot. Every Hetzner Cloud server starts
#    under SeaBIOS and the API has no UEFI/BIOS switch, so the disk has to be
#    bootable without firmware help. Under BIOS there is no ESP, and no
#    bios_grub partition is needed either (that one is a GPT device): GRUB
#    stage1 lives in the MBR and core.img in the 1 MiB left free before
#    partition 1.
# 2. `end = "100%"`, not a fixed size. The layout is created on whatever disk
#    the install runs on (40 GB cpx11 bootstrap), and the partition is sized to
#    that disk. A snapshot restored onto a 600 GB ccx53 disk is grown on first
#    boot by boot.growPartition (`growpart` handles msdos) plus
#    fileSystems."/".autoResize -- both already set in boot.nix.
# 3. `disko.enableConfig = false`, so disko only partitions and mounts; the
#    installed system keeps boot.nix's single mount contract
#    (`/dev/disk/by-label/nixos`). The label below is what makes that work, and
#    it is the same label the qcow2 image variants write, so the two
#    provisioning paths cannot drift apart.
{ lib, ... }:
{
  # The boot mode follows from the layout: BIOS/GRUB is the only thing SeaBIOS
  # can start. mkDefault, so an image module is still free to override it --
  # image.modules.netcup pins "uefi" for its GPT/systemd-boot qcow2.
  image.bootMode = lib.mkDefault "bios";

  disko.enableConfig = false;

  disko.devices.disk.main = {
    # Hetzner attaches the server's root disk as /dev/sda. Not
    # /dev/disk/by-id: cloud disks have no stable serial across a
    # snapshot-restore, and this layout is only ever run by the installer.
    device = "/dev/sda";
    type = "disk";
    content = {
      # `table` with `format = "msdos"` is the only MS-DOS-label path in this
      # disko version (the `gpt` type cannot emit msdos), and upstream marks it
      # legacy. Used knowingly: GPT would force an EF02 bios_grub partition to
      # boot here, and Hetzner's own images are MBR.
      type = "table";
      format = "msdos";
      partitions = [
        {
          name = "root";
          part-type = "primary";
          start = "1M";
          end = "100%";
          # Without the boot flag some version of SeaBIOS refuses the disk,
          # even though GRUB is in the MBR either way.
          bootable = true;
          content = {
            type = "filesystem";
            format = "ext4";
            # mkfs.ext4 -L nixos: boot.nix mounts `/` by
            # /dev/disk/by-label/nixos. disko's filesystem type has no label
            # option, hence extraArgs.
            extraArgs = [
              "-L"
              "nixos"
            ];
            mountpoint = "/";
          };
        }
      ];
    };
  };
}
