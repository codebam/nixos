{ modulesPath, ... }:
{
  imports = [
    (modulesPath + "/profiles/qemu-guest.nix")

    ../../modules/system/nixpkgs.nix
    ../../modules/system/nix.nix
    ../../modules/system/gcs-nix-cache.nix
    ../../modules/system/journald.nix
    ../../modules/system/sysctl.nix
    ../../modules/system/time.nix
    ../../modules/system/zram.nix
    ../../modules/system/hermes-role.nix
    ../../modules/programs/pass-sops.nix
    ../../modules/lix.nix
    ../../modules/users/subids.nix

    # Self-hosted LiveSync/CouchDB surface (imported by this host only; the
    # desktop CouchDB instance was retired in 8d5d340). Host-specific data
    # directory is set in ./couchdb.nix.
    ../../modules/services/obsidian-livesync.nix

    # Unchanged server policies reused directly; host-specific differences
    # (disks, hostname/firewall, SOPS key set, CouchDB data dir, R2 backup)
    # live in the module files below.
    ../../server/configuration/security.nix
    ../../server/configuration/environment.nix
    ../../server/configuration/services.nix
    ../../server/configuration/system.nix
    ../../server/configuration/tailscale.nix
    ../../server/configuration/nix-serve.nix
    ../../server/configuration/users.nix
    ../../server/configuration/virtualisation.nix

    ./disks.nix
    ./boot.nix
    ./disko.nix
    ./data-layout.nix
    ./networking.nix
    ./nix.nix
    ./binary-cache.nix
    ./sops.nix
    ./cloudflared.nix
    ./nixbot.nix
    ./hermes-main-build.nix
    ./users.nix
    ./couchdb.nix
    ./obsidian-backup.nix
    ./restic-backup.nix
    ./obsidian-vault-sync.nix
    ./hyperliquid-agent.nix
    ./tradingbot-monitor.nix
    ./tradingbot-pilot.nix
  ];

  # Persistent Hetzner cx53 host: compute role for cron scheduling (desktop
  # keeps the merge/cron fleet), while owning Telegram (webhook via the
  # tunnel) and the tailnet-only Hermes webapp (Tailscale Serve -> nginx
  # /hermes/; no public hostname).
  # Public :22 is closed now that tailnet SSH (tailscale0 trusted interface)
  # is verified; OpenSSH stays enabled for tailnet access with the key-only
  # settings in server/configuration/services.nix.
  # Perpetuals pilot: enable the isolated tradingbot-pilot.service (owner-approved
  # 14-day experimental pilot: 50 USDC of 56.50 with 6.50 excluded reserve,
  # integer 2-5x isolated leverage, max two positions, 30% UTC-day and peak
  # loss halts, US$0.05/day US$0.50 lifetime inference cap).
  nixosServerPersistent.tradingbotPilot.enable = true;

  services = {
    hermes = {
      role = "compute";
      telegramGateway = true;
    };
    openssh.openFirewall = false;
  };
}
