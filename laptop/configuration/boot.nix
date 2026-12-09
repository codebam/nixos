{ pkgs, ... }:

{
  cleanupRoot = {
    enable = true;
    fsType = "btrfs";
    devices = [ "/dev/mapper/crypted" ];
    mountOptions = "defaults,compress=zstd";
    extraAfter = [
      "cryptsetup.target"
      "systemd-udev-settle.service"
      "dev-mapper-crypted.device"
    ];
    extraWants = [ "dev-mapper-crypted.device" ];
  };

  boot = {
    kernelPackages = pkgs.linuxPackages_latest;
    supportedFilesystems = [ "btrfs" ];
  };
}
