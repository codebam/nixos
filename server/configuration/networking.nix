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
    hostName = "nixos-server";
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
