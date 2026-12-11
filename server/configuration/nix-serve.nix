{ config, pkgs, ... }:

# Primary binary cache over the tailnet, served straight out of this server's
# /nix/store.
#
# Reuses `nix-serve-key` from secrets/secrets.yaml (already encrypted for
# `&server` in .sops.yaml), so nixos-server and nixos-desktop sign with the
# same `nixos-desktop-1` key that modules/system/nix.nix trusts on every host.
#
# nix-serve-ng rather than nix-serve: same interface, same options, a Haskell
# rewrite that does not fork a `nix-store` process per narinfo request.
{
  services.nix-serve = {
    enable = true;
    package = pkgs.nix-serve-ng;
    port = 5000;

    # 0.0.0.0, with the firewall as the boundary: port 5000 is not in
    # server/configuration/networking.nix's allowedTCPPorts (so the public WAN
    # cannot reach it), while tailscale0 is in firewall.trustedInterfaces and
    # accepts everything on the tailnet.
    bindAddress = "0.0.0.0";

    secretKeyFile = config.sops.secrets.nix-serve-key.path;
  };

  # 8 vCPU / 15 GiB builder host: cache must never starve builds.
  systemd.services.nix-serve.serviceConfig = {
    MemoryMax = "2G";
    CPUQuota = "200%";
    Nice = 10;
    TasksMax = 256;
  };

  # Root-owned, default mode, deliberately: the unit runs DynamicUser = true,
  # so there is no static `nix-serve` account for sops to chown to and naming
  # one fails activation. systemd reads it as root via LoadCredential.
  sops.secrets.nix-serve-key = { };
}
