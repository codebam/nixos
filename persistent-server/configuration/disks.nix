{ lib, ... }:
{
  options.nixosServerPersistent = {
    rootDisk = lib.mkOption {
      type = lib.types.str;
      default = "/dev/vda";
      description = ''
        Block device for the 80 GB local SSD that holds only the OS and Nix
        packages. Vultr exposes the instance's local SSD as /dev/vda by
        default; adjust before provisioning if `lsblk` shows another name
        (for example /dev/sda). disko partitions and formats this disk only.
      '';
    };
    dataDisk = lib.mkOption {
      type = lib.types.str;
      default = "/dev/vdb";
      description = ''
        Block device for the separate 200 GB Vultr Block Storage volume
        (premium tier in yto) attached to the instance. This is a detachable
        block volume, NOT installed, partitioned or formatted by disko: on a
        fresh volume it is formatted once outside disko with
        `mkfs.ext4 -L data /dev/vdb`, then mounted at /srv by
        /dev/disk/by-label/data (boot.nix) so an OS reinstall or fresh VM can
        attach the already-formatted volume without wiping it. Adjust before
        provisioning if `lsblk` shows another device name.
      '';
    };
  };
}
