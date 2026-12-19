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
    ./cloudflared.nix
    ./users.nix
    ./couchdb.nix
    ./obsidian-backup.nix
    ./obsidian-vault-sync.nix
  ];

  # Persistent host initially takes the compute role: the desktop remains the
  # messaging/Telegram/cron host until a deliberate migration. No Telegram
  # token or desktop cron fleet is mounted here.
  # Serve the Hermes Webapp dashboard at https://hermes.codebam.ca through the
  # persistent server's cloudflared tunnel (does not mount Telegram tokens).
  # Public :22 is closed now that tailnet SSH (tailscale0 trusted interface)
  # is verified; OpenSSH stays enabled for tailnet access with the key-only
  # settings in server/configuration/services.nix.
  services = {
    hermes = {
      role = "compute";
      allowPublicWebapp = true;
      telegramGateway = true;
    };
    openssh.openFirewall = false;
  };
}
