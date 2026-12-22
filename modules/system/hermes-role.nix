{ config, lib, ... }:
{
  # Explicit messaging-vs-compute role for the Hermes fleet. Hostname cannot
  # carry this distinction: `nixos-server` is the persistent host while the
  # on-demand ephemeral profile is `nixos-server-ephemeral`. Whether a host
  # runs the merge/cron scheduling role and whether it owns the Telegram
  # surface are declared options, set per host, never inferred from hostname.
  options.services.hermes = {
    telegramGateway = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Mount the Telegram bot token/webhook secret and enable the Hermes Telegram
        webhook gateway on this host (TELEGRAM_WEBHOOK_URL, direct listener on
        127.0.0.1:8443). Set this on exactly one host; it is independent of
        services.hermes.role so the desktop can keep the merge/cron scheduling
        role while the persistent server owns the Telegram surface.
      '';
    };

    role = lib.mkOption {
      type = lib.types.enum [
        "messaging"
        "compute"
      ];
      # Fail closed: a host that does not opt in gets no scheduling role.
      default = "compute";
      description = ''
        Scheduling role of this host in the Hermes fleet. "messaging"
        (nixos-desktop only) runs the desktop-owned scheduling cron fleet and
        stays the merge host. "compute" (ephemeral nixos-server-ephemeral and
        persistent nixos-server) gets no desktop cron fleet. The Hermes webapp
        is tailnet-only on every host (Tailscale Serve, no public hostname).
        Telegram delivery is separately gated by
        `services.hermes.telegramGateway`, set only on nixos-server (webhook
        mode).
      '';
    };
  };

  # Marker the declarative cron scripts (home/hermes-scripts/*.py) read at
  # runtime: the desktop-owned scheduling crons refuse to run unless this
  # reads "messaging", so a mistakenly recreated cron entry on a compute
  # host creates no rival work.
  config = {
    environment.etc."hermes-role".text = "${config.services.hermes.role}\n";

    assertions = [
      {
        # The Hermes webapp is tailnet-only: no host may route it via
        # cloudflared, whatever tunnel name a future edit gives it. Telegram
        # keeps its own webhook.codebam.ca ingress; the webapp rides
        # Tailscale Serve -> loopback nginx /hermes/ instead.
        assertion =
          !lib.any (tunnel: lib.any (host: host == "hermes.codebam.ca") (lib.attrNames tunnel.ingress)) (
            lib.attrValues config.services.cloudflared.tunnels
          );
        message = "the Hermes webapp is tailnet-only; hermes.codebam.ca must not appear in cloudflared tunnel ingress";
      }
    ];
  };
}
