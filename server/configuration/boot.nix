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
  # Hetzner's custom-image VMs need GRUB installed for both firmware paths --
  # shared (cpx*) instances start under SeaBIOS, dedicated (ccx*) instances
  # start under UEFI and an MBR-only disk drops them to the UEFI shell. Modules
  # in `image.modules` are evaluated as an extension of this configuration, so
  # an image selects its layout for itself, while the host's own evaluation
  # keeps the default.
  #
  # The default is `bios` because this host's own evaluation is what
  # nixos-anywhere installs onto a Hetzner Cloud server (Server/grid: SeaBIOS,
  # no UEFI option in the API). server/configuration/disko.nix writes the
  # matching layout: GPT with a `bios_grub` partition, an ESP at /boot, and
  # ext4 on `/`.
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
      writes a GPT ESP and boots systemd-boot; `bios` writes a hybrid GPT disk
      (bios_grub partition plus an ESP at /boot) and installs GRUB on /dev/sda
      for hypervisors that only provide SeaBIOS, while the same disk still
      boots under UEFI.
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

    # Match the GPT labels created by nixpkgs' disk-image builder and by
    # server/configuration/disko.nix so the uploaded image, a nixos-anywhere
    # install and subsequent `nixos-rebuild switch` runs all mount the same
    # partitions, and grow `/` to the full disk on first boot. Every layout this
    # file produces now carries an ESP: the hybrid GPT disk (bios and efi
    # images alike) and the disko layout both label it `ESP`.
    fileSystems = {
      "/" = {
        device = lib.mkDefault "/dev/disk/by-label/nixos";
        fsType = lib.mkDefault "ext4";
        autoResize = lib.mkDefault true;
      };
    }
    // {
      # Present in every layout: the hybrid GPT disk built below and by
      # server/configuration/disko.nix both carry an ESP, and the UEFI qcow2
      # variants already did. BIOS boots do not need it mounted, but GRUB's
      # UEFI install does, and mounting it is harmless under SeaBIOS.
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

      # Hetzner Cloud snapshot: hybrid GPT qcow2 that the Cloud Console accepts
      # as a custom image upload. "hybrid" (not "legacy") because the mount
      # contract above always wants /dev/disk/by-label/ESP at /boot and GRUB
      # needs a bios_grub partition to install its BIOS core image -- an MBR
      # disk has neither, which left the image mounting an ESP that did not
      # exist. nixpkgs' hybrid layout is exactly the disko layout: GPT, a 1 MiB
      # bios_grub partition, a FAT32 ESP labelled ESP, ext4 root labelled
      # nixos. With image.bootMode = "bios", GRUB is installed for SeaBIOS
      # (core image into bios_grub) and for UEFI (removable BOOTX64.EFI on the
      # ESP), so cpx* and ccx* instances boot the same snapshot.
      # Uncompressed qcow2 on purpose -- Hetzner converts the upload itself,
      # and a compressed variant buys nothing.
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
            partitionTableType = "hybrid";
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
