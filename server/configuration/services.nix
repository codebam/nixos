{
  config,
  lib,
  pkgs,
  ...
}:
{
  # Expose the loopback dsh-web user unit (home/agents.nix) over Tailscale
  # Serve at https://<host>.<tailnet>.ts.net/dsh/, matching desktop's nginx
  # mount and `dsh-web-url`. Trailing slash on --set-path lets Tailscale Serve
  # redirect bare /dsh -> /dsh/ and strip the prefix before proxying.
  systemd.services.tailscale-serve-dsh-web = {
    description = "Expose the dsh web UI over Tailscale Serve";
    after = [ "tailscaled.service" ];
    requires = [ "tailscaled.service" ];
    wantedBy = [ "multi-user.target" ];
    unitConfig = {
      StartLimitIntervalSec = 300;
      StartLimitBurst = 10;
    };
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      Restart = "on-failure";
      RestartSec = 5;
      ExecStart = "${lib.getExe' config.services.tailscale.package "tailscale"} serve --bg --yes --https=443 --set-path /dsh/ http://127.0.0.1:3080";
    };
  };

  services = {
    # Netcup SCP uses qemu-guest-agent for graceful shutdown/reboot and IP reporting.
    qemuGuest.enable = true;

    # Declarative user/group management matching the rest of the fleet. Also
    # puts sops-nix on its systemd service unit so first boot succeeds cleanly
    # before the server's age key is enrolled in `.sops.yaml`.
    userborn.enable = true;

    tailscale = {
      enable = true;
      # Open UDP 41641 on a public VPS so Tailscale establishes direct WireGuard
      # tunnels instead of relaying through DERP.
      openFirewall = true;
      # "both", not "client": this host relays for the tailnet as a subnet
      # router/exit node, and only "server"/"both" make the module enable
      # IPv4 and IPv6 forwarding (net.*.conf.all.forwarding) at boot. It is
      # still a tailnet client too -- MagicDNS, Serve -- hence "both" rather
      # than bare "server".
      useRoutingFeatures = "both";
      # Forwarding alone does not make the host serve: the advertisement is a
      # tailscaled pref that otherwise lives only in /var/lib/tailscale, so a
      # reprovision from the Netcup image would silently drop it. Declaring it
      # here makes the module run `tailscale set` in a oneshot after tailscaled
      # starts. --operator lets user codebam drive the CLI without root.
      extraSetFlags = [
        "--operator=codebam"
        "--advertise-exit-node"
      ];
    };

    networkd-dispatcher = {
      enable = true;
      rules."50-tailscale" = {
        onState = [ "routable" ];
        script = ''
          NETDEV=$(${pkgs.iproute2}/bin/ip -o route get 8.8.8.8 2>/dev/null | cut -d ' ' -f 5)
          if [ -n "$NETDEV" ]; then
            ${pkgs.ethtool}/bin/ethtool -K "$NETDEV" rx-udp-gro-forwarding on rx-gro-list off 2>/dev/null || true
          fi
        '';
      };
    };

    resolved = {
      enable = true;
      settings.Resolve = {
        DNS = "1.1.1.1#cloudflare-dns.com 9.9.9.9#dns.quad9.net";
        FallbackDNS = "8.8.8.8#dns.google";
        DNSSEC = "allow-downgrade";
        DNSOverTLS = "true";
      };
    };

    openssh = {
      enable = true;
      # Tailnet-only: tailscale0 is trusted in networking.firewall; public 22
      # stays closed now that Tailscale is enrolled (matches modules/services).
      openFirewall = false;
      settings = {
        PasswordAuthentication = false;
        PermitRootLogin = "no";
        KbdInteractiveAuthentication = false;
      };
    };
  };
}
