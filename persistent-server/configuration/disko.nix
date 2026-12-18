{
  config,
  ...
}:
let
  inherit (config.nixosServerPersistent) rootDisk dataDisk;
in
{
  # Install-time disk layout for nixos-anywhere (run on the OVH Debian 13
  # minimal disk). disko only partitions and mounts during install; the
  # installed system's boot.nix mounts the labelled filesystems above.
  disko.enableConfig = false;

  disko.devices.disk = {
    root = {
      device = rootDisk;
      type = "disk";
      content = {
        type = "gpt";
        partitions = {
          bios = {
            size = "1M";
            type = "EF02";
          };
          esp = {
            size = "512M";
            type = "EF00";
            content = {
              type = "filesystem";
              format = "vfat";
              mountpoint = "/boot";
              mountOptions = [
                "fmask=0077"
                "dmask=0077"
              ];
              extraArgs = [
                "-n"
                "ESP"
              ];
            };
          };
          root = {
            name = "root";
            size = "100%";
            content = {
              type = "filesystem";
              format = "ext4";
              extraArgs = [
                "-L"
                "nixos"
              ];
              mountpoint = "/";
            };
          };
        };
      };
    };

    data = {
      device = dataDisk;
      type = "disk";
      content = {
        type = "gpt";
        partitions.data = {
          size = "100%";
          content = {
            type = "filesystem";
            format = "ext4";
            extraArgs = [
              "-L"
              "data"
            ];
            mountpoint = "/srv";
          };
        };
      };
    };
  };
}
