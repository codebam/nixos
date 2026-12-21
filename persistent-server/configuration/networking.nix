{ lib, ... }:
{
  systemd.services.systemd-networkd-wait-online.enable = lib.mkForce false;

  systemd.network = {
    enable = true;
    wait-online.enable = false;
    # Hetzner Cloud cx53 exposes a virtio-net NIC; DHCPv4 + IPv6 RA bring it up on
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
    hostName = "nixos-server";
    # Keep peer tailnet addresses resolvable without depending on tailscaled's
    # MagicDNS state (--accept-dns=false in server/configuration/tailscale.nix).
    hosts = {
      "100.101.46.50" = [
        "nixos-desktop"
        "nixos-desktop.tail7d7a2.ts.net"
      ];
      "100.94.77.59" = [
        "nixos-steamdeck"
        "nixos-steamdeck.tail7d7a2.ts.net"
      ];
    };
    useDHCP = false;
    useNetworkd = true;
    nftables.enable = true;
    firewall = {
      enable = true;
      # Public :22 is closed (services.openssh.openFirewall = false in
      # default.nix); SSH is reachable over tailscale0 (trustedInterfaces).
      # No web ports are exposed publicly: cloudflared is outbound-only.
      allowedTCPPorts = [ ];
      allowedUDPPorts = [ ];
      trustedInterfaces = [ "tailscale0" ];
    };
  };
}
