{ config, lib, ... }:

let
  # Names the WAN NICs for the vpn-bypass marks and UPnP rules below.
  # If a NIC is renamed (predictable interface names) these rules silently
  # never match, so changing hardware requires updating this set.
  wanInterfaces = ''{ "wlan0", "enp6s0" }'';
in
{
  # Paired with the forwarding setup below, so kept here rather than in
  # modules/system/sysctl.nix. rp_filter = 2 (loose): marked/policy-routed
  # traffic (vpn-bypass replies, tailscale fwmark via tailscale-ivpn.nix,
  # exit-node forwarding when the default route is wgivpn) has a source
  # reachable via *some* interface but not necessarily the ingress one, so
  # strict (1) drops it; loose accepts it while still dropping routeless sources.
  boot.kernel.sysctl = {
    "net.ipv4.ip_forward" = 1;
    "net.ipv4.conf.all.rp_filter" = 2;
    "net.ipv4.conf.default.rp_filter" = 2;
    # No ip_unprivileged_port_start override: the nginx unit runs as
    # User=nginx with AmbientCapabilities=CAP_NET_BIND_SERVICE, so it can bind
    # 80/443 without lowering the kernel-wide floor for every local user.
  };

  # Opportunistic rather than the strict "true" from
  # modules/services/default.nix. ivpn hands systemd-resolved a plain-IP
  # resolver on the wgivpn link (resolvectl dns wgivpn 10.0.254.2, with ~. and
  # default-route true), and that resolver speaks no DoT and has no name to
  # validate a certificate against -- under strict DoT every query through the
  # tunnel fails, and ivpn's killswitch drops port 53 to anything else, so the
  # host has no working DNS at all while connected. Opportunistic still uses
  # DoT to 1.1.1.1/9.9.9.9 whenever the network allows it.
  services.resolved.settings.Resolve.DNSOverTLS = "opportunistic";

  # This host is the tailnet subnet-router/exit-node; the laptop and
  # Steam Deck stay client-only (see modules/services/default.nix).
  # extraSetFlags re-applies the advertisement on every boot via
  # tailscaled-set: without it the pref lives only in /var/lib/tailscale,
  # so any `tailscale set --advertise-exit-node=false` cleanup (or a state
  # wipe) silently un-lists the exit node from Android/client pickers.
  # Both families are required together -- the CLI refuses 0.0.0.0/0 alone.
  # Peers still need a grant to autogroup:internet (tailnet policy in the
  # Tailscale console/API, tag:server -> autogroup:internet); without it
  # peers see only the tailnet /32s even though the routes are enabled.
  services.tailscale = {
    openFirewall = lib.mkForce true;
    useRoutingFeatures = lib.mkForce "both";
    extraSetFlags = [
      "--advertise-exit-node"
      "--advertise-routes=0.0.0.0/0,::/0"
    ];
  };

  networking = {
    # NAT used to exist for a dns0 interface that is gone. Do not re-enable
    # until something actually needs to be forwarded off this host.
    # NTP servers live in modules/system/time.nix (services.timesyncd.servers); setting
    # networking.timeServers here too was two sources for one truth.
    hostName = "nixos-desktop";

    # IVPN's connect-time DNS chain drops port 53 to everything but its own
    # pushed resolver, and it is evaluated before user exceptions, so
    # MagicDNS cannot resolve local *.ts.net names while IVPN is connected --
    # that made the dsh web URL fail in Chromium with ERR_NAME_NOT_RESOLVED
    # even though Tailscale Serve is healthy, and made `ssh nixos-server`
    # fail with "Temporary failure in name resolution". Pin the names that
    # must work in /etc/hosts, which answers before DNS. Only this host's own
    # MagicDNS name is pinned: it never changes, while nixos-server-ephemeral's
    # tailnet address is minted per Vultr nixos-anywhere provision.
    hosts = {
      "100.101.46.50" = [ "nixos-desktop.tail7d7a2.ts.net" ];
      # Persistent Hetzner cx53 host (stable tailnet IP).
      "100.72.128.18" = [
        "nixos-server"
        "nixos-server.tail7d7a2.ts.net"
      ];
    };

    # Marks inbound connections to published ports so replies leave via the WAN
    # interface instead of the VPN default route. Desktop-only: it names this
    # host's interfaces, so it was dead weight on the laptop and Steam Deck.
    nftables.tables.vpn-bypass = {
      family = "ip";
      content =
        let
          inherit (config.networking) firewall;
          tcpPorts = builtins.concatStringsSep ", " (map toString firewall.allowedTCPPorts);
          udpPorts = builtins.concatStringsSep ", " (map toString firewall.allowedUDPPorts);
          tcpRanges = builtins.concatStringsSep ", " (
            map (r: "${toString r.from}-${toString r.to}") firewall.allowedTCPPortRanges
          );
          udpRanges = builtins.concatStringsSep ", " (
            map (r: "${toString r.from}-${toString r.to}") firewall.allowedUDPPortRanges
          );
          mark =
            proto: set: "iifname ${wanInterfaces} ${proto} dport { ${set} } ct state new ct mark set 0xca6c";
        in
        ''
          chain prerouting {
            type filter hook prerouting priority mangle; policy accept;
            ${lib.optionalString (tcpPorts != "") (mark "tcp" tcpPorts)}
            ${lib.optionalString (udpPorts != "") (mark "udp" udpPorts)}
            ${lib.optionalString (tcpRanges != "") (mark "tcp" tcpRanges)}
            ${lib.optionalString (udpRanges != "") (mark "udp" udpRanges)}
            ct mark 0xca6c meta mark set 0xca6c
          }
          chain output {
            type route hook output priority mangle; policy accept;
            ct mark 0xca6c meta mark set 0xca6c
          }
        '';
    };

    firewall = {
      # Only what is actually served. Six holes were removed here because
      # nothing had been listening behind them: 25575 (RCON), 8212+8211
      # (PalWorld), 56789 (XRay), 3080 (LibreChat), 8081 (Expo, and its dev
      # server binds ::1 anyway), and 27015 (Steam query, which
      # programs.steam.dedicatedServer.openFirewall opens on its own when a
      # server is actually running).
      #
      # An unused open port is still a hole: re-add a line when the service
      # behind it comes back, not before.
      # No global TCP/UDP ports: nginx binds 127.0.0.1:80 (tailscale-serve
      # and cloudflared both front it over loopback), and no UPnP daemon
      # listens on 1900 (the SSDP reply rule below serves outbound upnpc only).
      # Tailscale UDP 41641, Transmission peer port, and shared mDNS 5353 are
      # opened by their respective modules.
      # Explicit tailnet allowlist instead of trustedInterfaces = [ "tailscale0" ]
      # so adding non-admin users to the tailnet cannot reach arbitrary local
      # listeners even if a Tailscale Grant is misconfigured. Per-user access
      # between admin ports (22, 443, 5000) and friend LLM ports (8080, 8443)
      # is enforced in Tailscale Grants.
      interfaces.tailscale0.allowedTCPPorts = [
        22 # OpenSSH (admin only via Tailscale Grants)
        443 # tailscale-serve-nginx: /dsh/, /lidarr, /prowlarr, /navidrome (admin only)
        5000 # nix-serve binary cache (admin only via Tailscale Grants)
        8080 # llama-swap API + WebUI (Strata / llama.cpp; admin + friends)
        8443 # tailscale-serve-llama HTTPS -> llama-swap (admin + friends)
        8643 # tailscale-serve-hermes-api HTTPS -> Hermes API server (RoomLink, admin only)
      ];
      # SSDP discovery replies. upnpc M-SEARCHes 239.255.255.250:1900 from an
      # ephemeral port; the IGD answers unicast from its own address, so the
      # reply does not match the conntrack entry (different source address) and
      # arrives as a new packet. This replaces a blanket 32768-61000/udp accept:
      # same discovery, but only from a LAN address with source port 1900.
      extraInputRules = ''
        iifname ${wanInterfaces} ip saddr { 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16 } udp sport 1900 udp dport 32768-60999 accept comment "UPnP/SSDP discovery replies"
      '';
    };
  };
}
