{ lib, ... }:
{
  options.nixosServerPersistent = {
    rootDisk = lib.mkOption {
      type = lib.types.str;
      default = "/dev/vda";
      description = ''
        Block device for the 100 GB OVH root disk. Adjust before provisioning
        if OVH exposes the disk under a different name (for example /dev/sda).
      '';
    };
    dataDisk = lib.mkOption {
      type = lib.types.str;
      default = "/dev/vdb";
      description = ''
        Block device for the 200 GB OVH data disk, mounted at /srv for CouchDB
        and backups. Adjust before provisioning if the device name differs.
      '';
    };
  };
}
