{
  config,
  ...
}:
let
  inherit (config.nixosServerPersistent) rootDisk;
in
{
  # Install-time disk layout for nixos-anywhere (run on the Hetzner Cloud cx43). disko only partitions and mounts the 160 GB local SSD (/dev/sda by default) during
  # install; the installed system's boot.nix mounts the labelled filesystems
  # above.
  #
  # The separate 200 GB Hetzner Cloud Volume (/dev/sdb, mounted at /srv)
  # is intentionally absent here. It is formatted once externally with
  # `mkfs.ext4 -L data /dev/sdb`, and leaving it out of disko guarantees an
  # install, reinstall, or fresh-VM flow can never partition or wipe it; it
  # detaches/re-attaches cleanly and boot.nix finds it by label `data`.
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
