{ config, ... }:

{
  # Dedicated build scratch on nixos-desktop. 50% of RAM with `noswap` so an
  # overfull compile fails cleanly with ENOSPC instead of thrashing the 33 GiB
  # of swap, and tmpfs is wiped at every reboot (the root filesystem is
  # ephemeral anyway). Agents build per-checkout into
  # /build/targets/<repo>-<unique> with TMPDIR=/build/tmp, and the Nix daemon
  # builds into /build/nix. Note: `sandbox-build-dir = /build` in nix.conf is a
  # path inside the sandbox chroot, unrelated to this host mount.
  fileSystems."/build" = {
    device = "tmpfs";
    fsType = "tmpfs";
    options = [
      "size=50%"
      "noswap"
      "mode=0755"
      "uid=${toString config.users.users.codebam.uid}"
      "gid=${toString config.users.groups.users.gid}"
      "noatime"
    ];
  };

  # Keep heavy Nix builds off the root filesystem. systemd-tmpfiles-setup runs
  # After=local-fs.target, so these directories are created inside the mounted
  # tmpfs at boot.
  nix.settings.build-dir = "/build/nix";

  systemd.tmpfiles.rules = [
    "d /build/nix 0755 root root -"
    "d /build/targets 0755 codebam users -"
    "d /build/tmp 0755 codebam users -"
  ];
}
