{
  disko.devices = {
    disk = {
      nixos = {
        device = "/dev/disk/by-id/nvme-Micron_2500_MTFDKBK1T0QGN_25024D7C572C";
        type = "disk";
        content = {
          type = "gpt";
          partitions = {
            esp = {
              type = "EF00";
              size = "500M";
              content = {
                type = "filesystem";
                format = "vfat";
                mountpoint = "/boot";
                mountOptions = [ "umask=0077" ];
              };
            };
            swap = {
              size = "2G";
              content = {
                type = "swap";
              };
            };
            root = {
              size = "100%";
              content = {
                type = "btrfs";
                extraArgs = [ "-f" ];
                subvolumes = {
                  "/@root" = {
                    mountOptions = [
                      "noatime"
                      "compress=zstd:1"
                      "discard=async"
                    ];
                    mountpoint = "/";
                  };
                  "/@nix" = {
                    mountOptions = [
                      "noatime"
                      "discard=async"
                    ];
                    mountpoint = "/nix";
                  };
                  "/@persist" = {
                    mountOptions = [
                      "noatime"
                      "compress=zstd:1"
                      "discard=async"
                    ];
                    mountpoint = "/persistent";
                  };
                  "/@swap" = {
                    mountpoint = "/swap";
                    swap = {
                      swapfile.size = "2G";
                    };
                  };
                };
              };
            };
          };
        };
      };
    };
  };
  fileSystems."/persistent".neededForBoot = true;
}
