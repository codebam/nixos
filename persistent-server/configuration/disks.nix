{ lib, ... }:
{
  options.nixosServerPersistent = {
    rootDisk = lib.mkOption {
      type = lib.types.str;
      default = "/dev/sda";
      description = ''
        Block device for the 160 GB local SSD that holds only the OS and Nix
        packages. Hetzner Cloud cx43 exposes the instance's local SSD as
        /dev/sda by default; adjust before provisioning if `lsblk` shows
        another name. disko partitions and formats this disk only.
      '';
    };
    dataDisk = lib.mkOption {
      type = lib.types.str;
      default = "/dev/sdb";
      description = ''
        Block device for the separate 200 GB Hetzner Cloud Volume attached to
        the instance. This is a detachable block volume, NOT installed,
        partitioned or formatted by disko: on a fresh volume it is created
        with ext4 (`hcloud volume create --format ext4`) and labelled `data`
        (`e2label <dev> data`), then mounted at /srv by
        /dev/disk/by-label/data (boot.nix) so an OS reinstall or fresh VM can
        attach the already-formatted volume without wiping it.
      '';
    };
  };
}
