{ modulesPath, ... }:
{
  imports = [
    (modulesPath + "/profiles/qemu-guest.nix")

    ../../modules/system/nixpkgs.nix
    ../../modules/system/nix.nix
    ../../modules/system/journald.nix
    ../../modules/system/sysctl.nix
    ../../modules/system/time.nix
    ../../modules/system/zram.nix
    ../../modules/system/hermes-role.nix
    ../../modules/programs/pass-sops.nix
    ../../modules/lix.nix
    ../../modules/users/subids.nix

    # Shared Self-hosted LiveSync/CouchDB surface (same loopback-only CouchDB
    # and nginx vhost as the desktop; this host keeps its own data directory).
    ../../modules/services/obsidian-livesync.nix

    # Unchanged server policies reused directly; host-specific differences
    # (disks, hostname/firewall, SOPS key set, CouchDB data dir, R2 backup)
    # live in the module files below.
    ../../server/configuration/security.nix
    ../../server/configuration/environment.nix
    ../../server/configuration/services.nix
    ../../server/configuration/system.nix
    ../../server/configuration/tailscale.nix
    ../../server/configuration/users.nix
    ../../server/configuration/virtualisation.nix

    ./disks.nix
    ./boot.nix
    ./disko.nix
    ./data-layout.nix
    ./networking.nix
    ./nix.nix
    ./sops.nix
    ./users.nix
    ./couchdb.nix
    ./obsidian-backup.nix
  ];

  # Persistent host initially takes the compute role: the desktop remains the
  # messaging/Telegram/cron host until a deliberate migration. No Telegram
  # token or desktop cron fleet is mounted here.
  services.hermes.role = "compute";

  # Public :22 on the Vultr instance is key-only (keyboard-interactive and root login
  # stay disabled in server/configuration/services.nix) until the tailnet path
  # is verified; close it later by flipping this to false once tailnet SSH is
  # proven (docs/nixos-server-persistent.md).
  services.openssh.openFirewall = true;
}
