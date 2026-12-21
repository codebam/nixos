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

    # Signing happens HERE, at serve time -- this is the push path. A path
    # built on this host (by codebam via the daemon or locally) lands in
    # /nix/store unsigned (ValidPaths.sigs NULL; verified 2026-12-21 with
    # two probe builds) and is still substituted by the fleet because
    # nix-serve-ng signs the narinfo on the fly and clients verify against
    # `nixos-desktop-1` (modules/system/nix.nix extra-trusted-public-keys,
    # priority 25 on clients / 30 Priority: here). Do NOT add
    # `secret-key-files` to the daemon to "sign builds" -- the daemon never
    # signs; only this unit's LoadCredential key does. For paths that must
    # leave signed (GCS retention past the 14d GC), see
    # persistent-server/configuration/binary-cache.nix (nix-cache-push).
  };

  # Ephemeral builder host: cache must never starve builds.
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
