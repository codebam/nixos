{
  config,
  ...
}:
let
  inherit (config.nixosServerPersistent) rootDisk;
in
{
  # Install-time disk layout for nixos-anywhere (run on the Hetzner Cloud
  # cx53). disko partitions and mounts the 320 GB local SSD (/dev/sda by
  # default) during install; the installed system's boot.nix mounts the
  # labelled filesystems above. All persistent data now lives on this disk
  # under /srv; the separate 200 GB Cloud Volume was retired.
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

  };
}
