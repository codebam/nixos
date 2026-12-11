{
  disko.devices = {
    disk = {
      nixos = {
        device = "/dev/disk/by-id/nvme-SAMSUNG_MZVLB1T0HALR-000L7_S3TPNX0K805497";
        type = "disk";
        content = {
          type = "gpt";
          partitions = {
            esp = {
              type = "EF00";
              size = "1G";
              content = {
                type = "filesystem";
                format = "vfat";
                mountpoint = "/boot";
                mountOptions = [ "umask=0077" ];
              };
            };
            luks = {
              size = "100%";
              content = {
                type = "luks";
                name = "crypted";
                passwordFile = "/tmp/secret.key";
                settings = {
                  allowDiscards = true;
                };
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
