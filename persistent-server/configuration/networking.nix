{ lib, ... }:
{
  systemd.services.systemd-networkd-wait-online.enable = lib.mkForce false;

  systemd.network = {
    enable = true;
    wait-online.enable = false;
    # Vultr vc2-2c-4gb exposes a virtio-net NIC; DHCPv4 + IPv6 RA bring it up on
    # first boot without hardcoding an interface name.
    networks = {
      "10-uplink" = {
        matchConfig.Name = "en* eth*";
        networkConfig = {
          DHCP = "yes";
          IPv6AcceptRA = true;
        };
        linkConfig.RequiredForOnline = "routable";
      };
      "50-tailscale".linkConfig.RequiredForOnline = "no";
    };
  };

  networking = {
    hostName = "nixos-server-persistent";
    # Keep the desktop's stable tailnet address resolvable without depending on
    # tailscaled's MagicDNS state, matching the existing server.
    hosts = {
      "100.101.46.50" = [
        "nixos-desktop"
        "nixos-desktop.tail7d7a2.ts.net"
      ];
    };
    useDHCP = false;
    useNetworkd = true;
    nftables.enable = true;
    firewall = {
      enable = true;
      # Public SSH stays open for bootstrap/break-glass until the tailnet path
      # is verified; sshd itself is key-only (services.openssh.settings in
      # server/configuration/services.nix) and is opened by
      # services.openssh.openFirewall = true in this host's default.nix.
      # No web ports are exposed publicly: cloudflared, when enabled later,
      # is outbound-only.
      allowedTCPPorts = [ ];
      allowedUDPPorts = [ ];
      trustedInterfaces = [ "tailscale0" ];
    };
  };
}
