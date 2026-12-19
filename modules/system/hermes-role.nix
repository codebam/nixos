{ config, lib, ... }:
{
  # Explicit messaging-vs-compute role for the Hermes fleet. Hostname cannot
  # carry this distinction: `nixos-server` names both the ephemeral compute
  # box and the legacy server, so whether a host may take Telegram delivery
  # is a declared option, set per host (desktop/configuration/default.nix,
  # server/configuration/default.nix), never inferred from the hostname.
  options.services.hermes.allowPublicWebapp = lib.mkOption {
    type = lib.types.bool;
    default = false;
    description = ''
      Allow a compute-role host to be the origin for hermes.codebam.ca via
      cloudflared (the persistent server's Hermes Webapp dashboard). Does not
      mount Telegram credentials or switch the messaging role.
    '';
  };

  options.services.hermes.role = lib.mkOption {
    type = lib.types.enum [
      "messaging"
      "compute"
    ];
    # Fail closed: a host that does not opt in gets no Telegram surface.
    default = "compute";
    description = ''
      Role of this host in the Hermes fleet. "messaging" (nixos-desktop
      only) mounts the Telegram bot token, runs the scheduling cron fleet
      and stays the merge host. "compute" (ephemeral nixos-server and
      persistent server) gets no Telegram delivery surface; a compute host
      may serve the Hermes webapp at hermes.codebam.ca only with the explicit
      `services.hermes.allowPublicWebapp = true` opt-in (used by
      nixos-server-persistent), never by accident.
    '';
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
        # future edit gives it. Telegram delivery itself is long polling from
        # the messaging host, so no host needs this ingress at all today.
        assertion =
          config.services.hermes.role == "messaging"
          || config.services.hermes.allowPublicWebapp
          || !lib.any (tunnel: lib.any (host: host == "hermes.codebam.ca") (lib.attrNames tunnel.ingress)) (
            lib.attrValues config.services.cloudflared.tunnels
          );
        message = "services.hermes.role=compute hosts must not route hermes.codebam.ca via cloudflared unless services.hermes.allowPublicWebapp is explicitly true; Telegram delivery is messaging-host (desktop) only";
      }
    ];
  };
}
