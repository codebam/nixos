# Disk layout for installing this host directly onto a Hetzner Cloud server
# with nixos-anywhere (docs/hetzner-ephemeral-server.md, "Plan B"). It exists
# because there is no way to upload a qcow2 to this account (no console Images
# page, no Snapshots upload button, no POST /images in the public API), so the
# snapshot is built by installing NixOS onto a throwaway server and running
# `hcloud server create-image` on it.
#
# The layout is deliberately HYBRID: it must boot under both firmwares this
# account offers.
#
#   - Shared instances (cpx*) start under SeaBIOS. MBR alone would do.
#   - Dedicated instances (ccx*) start under UEFI, and an MBR/GRUB-i386-pc
#     disk is invisible to it: the console drops to the "UEFI Interactive
#     Shell" with no boot option. That cost a ccx43 build on 2026-12-14.
#
# So the disk is GPT with a 1 MiB `bios_grub` partition (where GRUB puts its
# core image for BIOS), a 512 MiB ESP mounted at /boot (where GRUB puts its
# EFI binary), and an ext4 root labelled `nixos` filling the rest.
# boot.nix installs GRUB for both: device = /dev/sda plus efiSupport with
# efiInstallAsRemovable, which writes \EFI\BOOT\BOOTX64.EFI so no NVRAM entry
# is needed on hypervisors that reset it.
#
# Two other properties are deliberate:
#
# 2. `size = "100%"`, not a fixed size. The layout is created on whatever disk
#    the install runs on (40 GB cpx11 bootstrap); a snapshot restored onto a
#    600 GB ccx53 disk is grown on first boot by boot.growPartition (`growpart`
#    handles GPT) plus fileSystems."/".autoResize -- both already set.
# 3. `disko.enableConfig = false`, so disko only partitions and mounts; the
#    installed system keeps boot.nix's mount contract
#    (`/dev/disk/by-label/nixos` and `/dev/disk/by-label/ESP`). The labels
#    below are what make that work, and they match the qcow2 image variants, so
#    the two provisioning paths cannot drift apart.
{ lib, ... }:
{
  image.bootMode = lib.mkDefault "bios";

  disko.enableConfig = false;

  disko.devices.disk.main = {
    # Hetzner attaches the server's root disk as /dev/sda. Not
    # /dev/disk/by-id: cloud disks have no stable serial across a
    # snapshot-restore, and this layout is only ever run by the installer.
    device = "/dev/sda";
    type = "disk";
    content = {
      type = "gpt";
      partitions = {
        # EF02: 1 MiB, unformatted, where GRUB's BIOS core image lives. Wasted
        # 1 MiB on UEFI-only hosts, load-bearing on SeaBIOS hosts.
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
            # boot.nix mounts /boot by label, same as the qcow2 variants.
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
            # mkfs.ext4 -L nixos: boot.nix mounts `/` by
            # /dev/disk/by-label/nixos. disko's filesystem type has no label
            # option, hence extraArgs.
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
