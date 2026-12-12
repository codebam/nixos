{
  pkgs,
  lib,
  modulesPath,
  ...
}:
{
  # UEFI boot for Netcup KVM (no Secure Boot / lanzaboote). canTouchEfiVariables
  # stays false so systemd-boot installs the fallback \EFI\BOOT\BOOTX64.EFI path
  # cleanly inside image builds and survives hypervisors whose NVRAM resets.
  boot = {
    kernelPackages = pkgs.linuxPackages;
    kernelParams = [
      "console=ttyS0,115200n8"
      "console=tty0"
    ];
    growPartition = true;
    loader = {
      systemd-boot = {
        enable = true;
        configurationLimit = 3;
      };
      timeout = 2;
      efi.canTouchEfiVariables = false;
    };
  };

  # Netcup KVM exposes only a stub /dev/ttyS0 (not a real tty): agetty
  # exits 1 (not a tty) and restart-loops, and its failure makes
  # nixos-rebuild switch report status 4 even after successful activation.
  # Keep console=ttyS0 for kernel logs; mask only the login getty.
  systemd.services."serial-getty@ttyS0".enable = false;

  # Match the GPT labels created by nixpkgs' disk-image builder so both the
  # uploaded image and subsequent `nixos-rebuild switch` runs mount the same
  # partitions, and grow `/` to the full Netcup disk on first boot.
  fileSystems = {
    "/" = {
      device = lib.mkDefault "/dev/disk/by-label/nixos";
      fsType = lib.mkDefault "ext4";
      autoResize = lib.mkDefault true;
    };
    "/boot" = {
      device = lib.mkDefault "/dev/disk/by-label/ESP";
      fsType = lib.mkDefault "vfat";
      options = [
        "fmask=0077"
        "dmask=0077"
      ];
    };
  };

  image.modules = {
    qemu-efi = {
      image.baseName = lib.mkForce "nixos-server";
    };

    # Upload-ready UEFI qcow2 for Netcup: skips the legacy nixpkgs channel copy
    # (this host uses flakes) and enables qcow2 cluster compression so the
    # image is a fraction of the uncompressed size to upload.
    netcup =
      { config, ... }:
      {
        imports = [
          (modulesPath + "/virtualisation/disk-size-option.nix")
          (modulesPath + "/image/file-options.nix")
        ];

        image = {
          baseName = lib.mkForce "nixos-server";
          extension = "qcow2";
        };

        system.build.image = import (modulesPath + "/../lib/make-disk-image.nix") {
          inherit lib config pkgs;
          inherit (config.virtualisation) diskSize;
          baseName = config.image.baseName;
          format = "qcow2-compressed";
          partitionTableType = "efi";
          copyChannel = false;
        };
      };
  };
}
