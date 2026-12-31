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
    description = "Expose ${config.networking.hostName} nginx vhost over Tailscale Serve HTTPS";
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
      ExecStartPre = [
        "-${lib.getExe' config.services.tailscale.package "tailscale"} serve --https=443 --set-path /dsh/ off"
        # Also serve plain HTTP on :80 so the literal http://<host>.<tailnet>.ts.net/dsh
        # URL works alongside HTTPS; both reach the same loopback nginx.
        "${lib.getExe' config.services.tailscale.package "tailscale"} serve --bg --yes --http=80 http://127.0.0.1:80"
      ];
      ExecStart = "${lib.getExe' config.services.tailscale.package "tailscale"} serve --bg --yes --https=443 http://127.0.0.1:80";
    };
  };

  # Dedicated tailnet HTTPS endpoint on :8643 for the Hermes API server
  # (loopback 127.0.0.1:8642) so gateway-owned cross-machine group chats
  # can dispatch peer turns to this host's default agent (RoomLink). The
  # advertised endpoint (gateway.room_link_url in home/hermes.nix) is
  # https://<hostname>.tail7d7a2.ts.net:8643; API_SERVER_KEY auth still
  # applies behind the Serve TLS termination. Mirrors
  # tailscale-serve-hermes-api on nixos-desktop. The gateway is a user
  # unit, so ordering is via tailscaled + Serve retry only.
  systemd.services.tailscale-serve-hermes-api = {
    description = "Expose Hermes API server over Tailscale Serve HTTPS on :8643";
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
      ExecStart = "${lib.getExe' config.services.tailscale.package "tailscale"} serve --bg --yes --https=8643 http://127.0.0.1:8642";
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
        "${config.networking.hostName}.tail7d7a2.ts.net" = {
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
    # Guest agent for graceful shutdown/reboot and IP reporting on KVM hosts.
    qemuGuest.enable = true;

    # Declarative user/group management matching the rest of the fleet. Also
    # puts sops-nix on its systemd service unit so first boot succeeds cleanly
    # before the server's age key is enrolled in `.sops.yaml`.
    userborn.enable = true;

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
      # Tailnet-only on the ephemeral server: tailscale0 is trusted in
      # networking.firewall; public 22 stays closed now that Tailscale is
      # enrolled (matches modules/services). mkDefault so other server hosts
      # can override if needed during bootstrap.
      openFirewall = lib.mkDefault false;
      settings = {
        PasswordAuthentication = false;
        PermitRootLogin = "no";
        KbdInteractiveAuthentication = false;
      };
    };
  };
}
