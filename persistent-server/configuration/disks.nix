{ lib, ... }:
{
  options.nixosServerPersistent = {
    rootDisk = lib.mkOption {
      type = lib.types.str;
      default = "/dev/sda";
      description = ''
        Block device for the 320 GB local SSD that holds the OS, Nix packages,
        and the /srv data directories. Hetzner Cloud cx53 exposes the
        instance's local SSD as /dev/sda by default; adjust before
        provisioning if `lsblk` shows another name. disko partitions and
        formats this disk only.
      '';
    };
  };
}
