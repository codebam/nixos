_:

{
  cleanupRoot = {
    enable = true;
    fsType = "btrfs";
    devices = [
      "/dev/disk/by-id/nvme-Micron_2500_MTFDKBK1T0QGN_25024D7C572C-part3"
    ];
    mountOptions = "defaults,noatime,compress=zstd:1";
  };

  boot = {
    supportedFilesystems = [ "btrfs" ];

    # The Deck's ESP is only 500 MB and a Lanzaboote generation can need two
    # ~65 MB initrds (main plus noCleanup), so keep current + two rollbacks.
    loader.systemd-boot.configurationLimit = 3;
  };
}
