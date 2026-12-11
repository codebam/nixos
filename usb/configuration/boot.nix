{ pkgs, ... }:
{
  boot = {
    # Stock nixpkgs kernel rather than CachyOS: binary-cached everywhere and
    # carries broad mainline hardware support for arbitrary x86_64 PCs.
    kernelPackages = pkgs.linuxPackages;

    # Keep /tmp in RAM to spare USB flash erase cycles and improve responsiveness.
    tmp.useTmpfs = true;

    # Broad initrd storage, USB, input, and crypto drivers so the stick unlocks
    # and mounts reliably on any x86_64 UEFI host (USB 2/3/C, NVMe/SATA rescue,
    # and VMs). systemd stage-1 waits cleanly for slower USB buses instead of
    # racing LUKS unlock against device enumeration.
    initrd = {
      availableKernelModules = [
        "xhci_pci"
        "xhci_hcd"
        "ehci_pci"
        "ohci_pci"
        "uhci_hcd"
        "usb_storage"
        "uas"
        "usbhid"
        "hid_generic"
        "hid_apple"
        "sd_mod"
        "sr_mod"
        "ahci"
        "nvme"
        "vmd"
        "sdhci_pci"
        "sdhci_acpi"
        "rtsx_pci_sdmmc"
        "mmc_block"
        "thunderbolt"
        "virtio_pci"
        "virtio_blk"
        "virtio_scsi"
        "dm_mod"
        "dm_crypt"
        "aesni_intel"
        "ccp"
        "cryptd"
        "btrfs"
      ];
      # Omit allowDiscards and bypassWorkqueues: cheap USB/UAS bridges handle
      # TRIM poorly and do not benefit from NVMe queue-depth workqueue bypass.
      luks.devices."nixos-usb" = {
        device = "/dev/disk/by-partlabel/NIXOS_USB";
      };
    };

    supportedFilesystems = [
      "btrfs"
      "exfat"
      "ntfs"
      "vfat"
      "ext4"
    ];

    loader = {
      timeout = 10;
      # Never touch host NVRAM: portable USB boots via fallback
      # \EFI\BOOT\BOOTX64.EFI on any UEFI machine without leaving entries behind.
      efi.canTouchEfiVariables = false;
      systemd-boot = {
        enable = true;
        configurationLimit = 3;
        consoleMode = "auto";
        editor = false;
        # Keep the multiboot stick's 100% FOSS EFI menu entries declarative so
        # `nixos-rebuild switch` from inside the USB never drops or clashes with
        # them on MULTIBOOT_ESP.
        extraEntries = {
          "grub-isos.conf" = ''
            title   Linux ISOs (GRUB2 Loopback)
            efi     /EFI/grub/grubx64.efi
            sort-key z_01_grub_isos
          '';
          "windows.conf" = ''
            title   Windows Installer (WIN_INSTALL)
            efi     /EFI/grub/winboot.efi
            sort-key z_02_windows
          '';
          "ipxe.conf" = ''
            title   netboot.xyz (FOSS iPXE)
            efi     /EFI/tools/ipxe.efi
            sort-key z_03_ipxe
          '';
          "memtest.conf" = ''
            title   Memtest86+ (FOSS)
            efi     /EFI/tools/memtest86plus.efi
            sort-key z_04_memtest
          '';
        };
      };
    };
  };

  # Flash-friendly btrfs subvolumes inside LUKS2: zstd cuts the Nix store
  # footprint roughly in half inside the 32 GiB budget and halves flash writes;
  # commit=60 batches metadata flushes while bounding data loss on unclean
  # unplug. @log uses nodatacow + commit=30 so append-heavy logs do not
  # fragment under CoW or lose two minutes of crash diagnostics.
  fileSystems =
    let
      btrfsOpts = [
        "compress=zstd:3"
        "noatime"
        "space_cache=v2"
        "commit=60"
      ];
      btrfsLogOpts = [
        "nodatacow"
        "noatime"
        "space_cache=v2"
        "commit=30"
      ];
    in
    {
      "/" = {
        device = "/dev/disk/by-label/NIXOS_USB";
        fsType = "btrfs";
        options = [ "subvol=@" ] ++ btrfsOpts;
      };
      "/home" = {
        device = "/dev/disk/by-label/NIXOS_USB";
        fsType = "btrfs";
        options = [ "subvol=@home" ] ++ btrfsOpts;
      };
      "/nix" = {
        device = "/dev/disk/by-label/NIXOS_USB";
        fsType = "btrfs";
        options = [ "subvol=@nix" ] ++ btrfsOpts;
      };
      "/var/log" = {
        device = "/dev/disk/by-label/NIXOS_USB";
        fsType = "btrfs";
        options = [ "subvol=@log" ] ++ btrfsLogOpts;
      };
      "/boot" = {
        device = "/dev/disk/by-partlabel/MULTIBOOT_ESP";
        fsType = "vfat";
        options = [
          "fmask=0077"
          "dmask=0077"
          "noatime"
        ];
      };
    };
}
