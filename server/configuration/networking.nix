{ lib, ... }:
{
  systemd.services.systemd-networkd-wait-online.enable = lib.mkForce false;

  systemd.network = {
    enable = true;
    wait-online.enable = false;
    # Netcup KVM presents a single virtio-net NIC (typically ens3/enp*s* or
    # eth0); DHCPv4 + IPv6 RA bring up the uplink automatically on first boot.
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
    hostName = "nixos-server-ephemeral";
    # Mirror of the desktop's pin (desktop/configuration/networking.nix):
    # home/agents.nix addresses the desktop's llama-server at
    # nixos-desktop.tail7d7a2.ts.net:8080 from this host. tailscaled's MagicDNS
    # (resolved link DNS on tailscale0) resolves the name today, but /etc/hosts
    # answers before DNS, so resolution never depends on tailscaled's DNS state.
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
      allowedTCPPorts = [ ];
      allowedUDPPorts = [ ];
      trustedInterfaces = [ "tailscale0" ];
    };
  };
}
