{
  config,
  lib,
  modulesPath,
  pkgs,
  ...
}:
let
  # qemu guest images do not share one boot layout: the Netcup/Proxmox
  # variants come up under UEFI and boot systemd-boot from a GPT ESP, while
  # Hetzner's custom-image VMs start under SeaBIOS and need GRUB in the MBR of
  # the first disk (/dev/sda on a Cloud server). Modules in `image.modules` are
  # evaluated as an extension of this configuration, so an image selects its
  # layout for itself, while the host's own evaluation keeps the default.
  #
  # The default is `bios` because this host's own evaluation is what
  # nixos-anywhere installs onto a Hetzner Cloud server (Server/grid: SeaBIOS,
  # no UEFI option in the API). server/configuration/disko.nix writes the MBR
  # the matching layout expects.
  biosBoot = config.image.bootMode == "bios";
in
{
  options.image.bootMode = lib.mkOption {
    type = lib.types.enum [
      "uefi"
      "bios"
    ];
    default = "bios";
    description = ''
      Boot layout of this host and of the disk images built from it: `uefi`
      writes a GPT ESP and boots systemd-boot; `bios` writes an MBR root
      partition and installs GRUB on /dev/sda for hypervisors that only provide
      SeaBIOS.
    '';
  };

  config = {
    boot = {
      kernelPackages = pkgs.linuxPackages;
      kernelParams = [
        "console=ttyS0,115200n8"
        "console=tty0"
      ];
      growPartition = true;
      loader = {
        timeout = 2;
      }
      // (
        if biosBoot then
          {
            # Hybrid: GRUB is installed for BIOS (core image in the GPT
            # bios_grub partition) AND for UEFI (removable-path binary on the
            # ESP). Shared instances boot SeaBIOS, dedicated instances boot
            # UEFI from the same snapshot; an MBR-only disk drops a ccx* box
            # to the UEFI shell. No Secure Boot anywhere in this fleet.
            grub = {
              enable = true;
              device = "/dev/sda";
              efiSupport = true;
              efiInstallAsRemovable = true;
            };
            efi.canTouchEfiVariables = false;
          }
        else
          {
            # UEFI boot for Netcup KVM (no Secure Boot / lanzaboote).
            # canTouchEfiVariables stays false so systemd-boot installs the
            # fallback \EFI\BOOT\BOOTX64.EFI path cleanly inside image builds
            # and survives hypervisors whose NVRAM resets.
            systemd-boot = {
              enable = true;
              configurationLimit = 3;
            };
            efi.canTouchEfiVariables = false;
          }
      );
    };

    # Netcup KVM exposes only a stub /dev/ttyS0 (not a real tty): agetty
    # exits 1 (not a tty) and restart-loops, and its failure makes
    # nixos-rebuild switch report status 4 even after successful activation.
    # Keep console=ttyS0 for kernel logs; mask only the login getty.
    systemd.services."serial-getty@ttyS0".enable = false;

    # Match the GPT labels created by nixpkgs' disk-image builder so both the
    # uploaded image and subsequent `nixos-rebuild switch` runs mount the same
    # partitions, and grow `/` to the full disk on first boot. The MBR layout
    # has a single labelled root partition and no ESP, so `/boot` only exists
    # in the UEFI variants.
    fileSystems = {
      "/" = {
        device = lib.mkDefault "/dev/disk/by-label/nixos";
        fsType = lib.mkDefault "ext4";
        autoResize = lib.mkDefault true;
      };
    }
    // {
      # Present in both layouts: the hybrid GPT disk (server/configuration/
      # disko.nix) always carries an ESP, and the UEFI qcow2 variants did
      # already. BIOS boots do not need it mounted, but GRUB's UEFI install
      # does, and mounting it is harmless under SeaBIOS.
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
            # Pinned, not inherited: the host's own default is now `bios`, and
            # this qcow2 is the GPT/systemd-boot layout (partitionTableType
            # "efi" below) meant for Netcup's UEFI firmware.
            bootMode = "uefi";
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

      # Hetzner Cloud snapshot: BIOS/GRUB qcow2 that the Cloud Console accepts
      # as a custom image upload. Uncompressed qcow2 on purpose -- Hetzner
      # converts the upload itself, and a compressed variant buys nothing.
      hetzner =
        { config, ... }:
        {
          imports = [
            (modulesPath + "/virtualisation/disk-size-option.nix")
            (modulesPath + "/image/file-options.nix")
          ];

          image = {
            bootMode = "bios";
            baseName = lib.mkForce "nixos-server";
            extension = "qcow2";
          };

          system.build.image = import (modulesPath + "/../lib/make-disk-image.nix") {
            inherit lib config pkgs;
            inherit (config.virtualisation) diskSize;
            baseName = config.image.baseName;
            format = "qcow2";
            partitionTableType = "legacy";
            copyChannel = false;
          };

          # No public :22 on any provisioning path, this image included. The
          # carve-out that used to live here assumed a fresh provision had no
          # sops age key, so tailscale-join sat out and a closed sshd would
          # have meant "Hetzner web console or nothing". That assumption is
          # gone: the install ships a pre-enrolled age identity at
          # /var/lib/sops-nix/key.txt (docs/hetzner-ephemeral-server.md), the
          # join succeeds on the first boot, and the tailnet is deliberately
          # the only way in -- networking.nix already leaves :22 closed.
        };
    };
  };
}
