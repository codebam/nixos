{
  config,
  lib,
  pkgs,
  ...
}:
{
  # Front loopback nginx on :80 with Tailscale Serve HTTPS on :443 so bare /dsh
  # redirects 301 -> /dsh/ (Tailscale Serve's --set-path /dsh/ proxies bare /dsh
  # without redirecting, breaking dsh-web's relative ./ links). Clear any prior
  # /dsh/ mount before binding root / so it does not shadow nginx.
  systemd.services.tailscale-serve-dsh-web = {
    description = "Expose nixos-server nginx vhost over Tailscale Serve HTTPS";
    after = [
      "tailscaled.service"
      "nginx.service"
    ];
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
      NoNewPrivileges = true;
      PrivateDevices = true;
      PrivateTmp = true;
      ProtectControlGroups = true;
      ProtectHome = true;
      ProtectKernelLogs = true;
      ProtectKernelModules = true;
      ProtectKernelTunables = true;
      ProtectSystem = "strict";
      LockPersonality = true;
      RestrictRealtime = true;
      RestrictAddressFamilies = [
        "AF_UNIX"
        "AF_INET"
        "AF_INET6"
        "AF_NETLINK"
      ];
      ExecStartPre = "-${lib.getExe' config.services.tailscale.package "tailscale"} serve --https=443 --set-path /dsh/ off";
      ExecStart = "${lib.getExe' config.services.tailscale.package "tailscale"} serve --bg --yes --https=443 http://127.0.0.1:80";
    };
  };

  services = {
    # Loopback-only nginx behind tailscale-serve-dsh-web so /dsh -> /dsh/
    # redirects cleanly without binding any public interface on the VPS.
    nginx = {
      enable = true;
      recommendedProxySettings = true;
      virtualHosts = {
        "_" = {
          default = true;
          listen = [
            {
              addr = "127.0.0.1";
              port = 80;
            }
          ];
          locations."/".return = "444";
        };
        "nixos-server.tail7d7a2.ts.net" = {
          listen = [
            {
              addr = "127.0.0.1";
              port = 80;
            }
          ];
          extraConfig = ''
            absolute_redirect off;
          '';
          locations = {
            "= /dsh".return = "301 /dsh/";
            "/dsh/" = {
              proxyPass = "http://127.0.0.1:3080/";
              proxyWebsockets = true;
              extraConfig = ''
                proxy_buffering off;
                proxy_cache off;
                proxy_read_timeout 3600s;
              '';
            };
            # Local Hermes Webapp gateway (home/hermes.nix), served under
            # /hermes/ with webapp.public_url + basic_auth (hermes-env).
            "= /hermes".return = "301 /hermes/";
            "/hermes/" = {
              proxyPass = "http://127.0.0.1:9119/";
              proxyWebsockets = true;
              extraConfig = ''
                proxy_set_header Host $host;
                proxy_set_header X-Forwarded-Prefix /hermes;
                proxy_set_header X-Real-IP $remote_addr;
                proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
                proxy_set_header X-Forwarded-Proto https;
                proxy_buffering off;
                proxy_cache off;
                proxy_read_timeout 3600s;
              '';
            };
          };
        };
      };
    };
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
