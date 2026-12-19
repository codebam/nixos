{ config, lib, ... }:
{
  # Explicit messaging-vs-compute role for the Hermes fleet. Hostname cannot
  # carry this distinction: `nixos-server` is the persistent host while the
  # on-demand ephemeral profile is `nixos-server-ephemeral`. Whether a host
  # runs the merge/cron scheduling role and whether it owns the Telegram
  # surface are declared options, set per host, never inferred from hostname.
  options.services.hermes = {
    allowPublicWebapp = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Allow a compute-role host to be the origin for hermes.codebam.ca via
        cloudflared (the persistent server's Hermes Webapp dashboard). Does not
        switch the messaging scheduling role.
      '';
    };

    telegramGateway = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Mount the Telegram bot token and enable Hermes Telegram long polling on
        this host. Set this on exactly one host; it is independent of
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
        persistent nixos-server) gets no desktop cron fleet; a compute host
        may serve the Hermes webapp at hermes.codebam.ca only with the explicit
        `services.hermes.allowPublicWebapp = true` opt-in (used by
        nixos-server), never by accident. Telegram delivery is separately
        gated by `services.hermes.telegramGateway`, set only on nixos-server.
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
        # Structural gate for the tunnel side of the rule: a compute host must
        # never be the origin for hermes.codebam.ca, whatever tunnel name a
        # future edit gives it. Telegram delivery is long polling, so no host
        # needs this ingress for Telegram.
        assertion =
          config.services.hermes.role == "messaging"
          || config.services.hermes.allowPublicWebapp
          || !lib.any (tunnel: lib.any (host: host == "hermes.codebam.ca") (lib.attrNames tunnel.ingress)) (
            lib.attrValues config.services.cloudflared.tunnels
          );
        message = "services.hermes.role=compute hosts must not route hermes.codebam.ca via cloudflared unless services.hermes.allowPublicWebapp is explicitly true; set services.hermes.telegramGateway on exactly one host for Telegram delivery";
      }
    ];
  };
}
