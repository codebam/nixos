{ pkgs, ... }:

{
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

  boot = {
    kernelPackages = pkgs.linuxPackages_latest;
    supportedFilesystems = [ "btrfs" ];
  };
}
