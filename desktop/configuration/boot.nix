{
  config,
  inputs,
  lib,
  pkgs,
  ...
}:

let
  esp = config.boot.loader.efi.efiSysMountPoint;
  lzbt = inputs.lanzaboote.packages.${pkgs.stdenv.hostPlatform.system}.lzbt;
  # Wrap lzbt so every bootloader install also drops the CachyOS-signed
  # systemd-boot binary, unmodified signed EAC kernel, initrd, and Type 1 BLS
  # entry into /EFI/cachyos-eac and /loader/entries/cachyos-eac.conf.
  #
  # lzbt only GCs /EFI/nixos and nixos-* UKIs in /EFI/Linux, so these files
  # stay untouched, while EAC Linux v2 still gets a pure CachyOS-CA boot chain
  # (UEFI -> CachyOS-signed systemd-boot -> CachyOS-signed bzImage) instead of
  # a Lanzaboote stub signed by the local sbctl key.
  lzbtWithCachyosEac = pkgs.writeShellApplication {
    name = "lzbt";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.jq
    ];
    text = ''
      ${lib.getExe lzbt} "$@"

      is_install=0
      for arg in "$@"; do
        if [ "$arg" = "install" ]; then
          is_install=1
          break
        fi
      done
      if [ "$is_install" -eq 0 ]; then
        exit 0
      fi

      esp=${lib.escapeShellArg esp}
      eac_dir="$esp/EFI/cachyos-eac"
      install -Dm644 ${pkgs.systemd-boot-cachyos-signed}/systemd-bootx64.efi.signed \
        "$eac_dir/systemd-bootx64.efi"

      boot_json="/nix/var/nix/profiles/system/specialisation/eac/boot.json"
      if [ ! -f "$boot_json" ]; then
        echo "warning: $boot_json not found; skipping CachyOS EAC boot entry" >&2
        exit 0
      fi

      kernel=$(jq -r '."org.nixos.bootspec.v1".kernel' "$boot_json")
      initrd=$(jq -r '."org.nixos.bootspec.v1".initrd' "$boot_json")
      init=$(jq -r '."org.nixos.bootspec.v1".init' "$boot_json")
      label=$(jq -r '."org.nixos.bootspec.v1".label' "$boot_json")
      params=$(jq -r '."org.nixos.bootspec.v1".kernelParams | join(" ")' "$boot_json")

      install -Dm644 "$kernel" "$eac_dir/bzImage.efi"
      install -Dm644 "$initrd" "$eac_dir/initrd"

      mkdir -p "$esp/loader/entries"
      cat > "$esp/loader/entries/cachyos-eac.conf.tmp" <<EOF
      title NixOS (CachyOS EAC)
      version $label
      linux /EFI/cachyos-eac/bzImage.efi
      initrd /EFI/cachyos-eac/initrd
      options init=$init $params
      EOF
      mv -f "$esp/loader/entries/cachyos-eac.conf.tmp" "$esp/loader/entries/cachyos-eac.conf"
    '';
  };
in
{
  # CachyOS EAC specialisation (signed kernel + lockdown/LSM/IOMMU params).
  # modules/system/boot.nix keeps systemd-boot off via mkForce so Lanzaboote
  # remains the active bootloader; keep stock systemd so chaotic's
  # systemd_cachyos-eac override does not rebuild systemd locally just to add a
  # .signed file that lzbt ignores anyway.
  chaotic.cachyos-eac = {
    enable = true;
    service.enable = true;
  };
  systemd.package = lib.mkForce pkgs.systemd;

  specialisation.eac.configuration = {
    # Base config explicitly selects linuxPackages_cachyos-rc, so override it
    # here instead of relying on chaotic's mkDefault.
    boot.kernelPackages = lib.mkForce pkgs.linuxPackages_cachyos-eac-bin;
    # linuxPackages_cachyos-eac-bin is a minimal signed binary kernel set
    # without cpupower, which desktop's powerManagement.cpuFreqGovernor needs.
    powerManagement = {
      enable = lib.mkForce false;
      cpuFreqGovernor = lib.mkForce null;
    };
    # Upstream linux-cachyos-eac-bin extracts Arch's tarball without running
    # depmod; when extraModulePackages is empty, aggregateModules symlinks the
    # read-only kernel module dir and skips depmod, breaking modules-shrunk.
    # An empty module dir forces aggregateModules to materialize a writable
    # dir and run depmod without adding any unsigned modules.
    boot.extraModulePackages = [
      (pkgs.runCommand "cachyos-eac-depmod-trigger" { } ''
        mkdir -p "$out/lib/modules/${pkgs.linuxPackages_cachyos-eac-bin.kernel.modDirVersion}"
      '')
    ];
  };

  environment.systemPackages = [
    pkgs.efibootmgr
    pkgs.linux_cachyos-eac-bin.enroll
  ];

  cleanupRoot = {
    enable = true;
    fsType = "btrfs";
    devices = [ "/dev/mapper/crypted" ];
    mountOptions = "defaults,noatime,compress=zstd:1";
    extraAfter = [
      "cryptsetup.target"
      "dev-mapper-crypted.device"
    ];
    extraWants = [ "dev-mapper-crypted.device" ];
  };

  security.tpm2.enable = true;

  boot = {
    lanzaboote.package = lzbtWithCachyosEac;
    initrd = {
      systemd.tpm2.enable = true;
      luks.devices.crypted = {
        # Disko writes keyFile = "/tmp/secret.key" into stage-1 crypttab, but that
        # file is not in the initrd; systemd-cryptsetup then fails TPM2 unlock
        # (ENOENT) instead of using it. Use "-" so crypttab tries the TPM2 token
        # first and falls back to prompting for the existing LUKS password.
        keyFile = lib.mkForce null;
        # Sealed against PCR 7 (Secure Boot policy / PK / KEK / db / dbx): survives
        # kernel/initrd/UKI rebuilds from auto-upgrade and works for both the
        # Lanzaboote UKI and CachyOS EAC entries. Slots 0/1 keep password unlock.
        crypttabExtraOpts = [ "tpm2-device=auto" ];
      };
    };
    supportedFilesystems = [ "btrfs" ];
    # CachyOS rc kernel from chaotic-nyx (its NixOS module, imported in
    # flake.nix, supplies the overlay): desktop/gaming tuning and sched_ext
    # support instead of mainline latest.
    kernelPackages = pkgs.linuxPackages_cachyos-rc;
    kernelParams = [
      "usbcore.autosuspend=-1"
      "amd_pstate=active"
      "amd_prefcore=enable"
      "transparent_hugepage=madvise"
      "split_lock_detect=off"
      "preempt=full"
    ];
    binfmt.emulatedSystems = [ "aarch64-linux" ];
  };
}
