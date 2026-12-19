{ config, lib, ... }:
{
  nix = {
    settings = {
      # nixos-server is the primary binary cache over the tailnet
      # (server/configuration/nix-serve.nix), with nixos-desktop as the
      # secondary tailnet cache (desktop/configuration/nix-serve.nix). Both
      # sign with the same `nix-serve-key` (`nixos-desktop-1`). Everything a
      # host would otherwise compile -- local pkgs/, the chaotic `_git` builds,
      # the viewport flakes -- can be substituted from the tailnet first.
      #
      # `extra-` rather than plain `substituters`: the latter replaces the
      # list, and quietly dropping cache.nixos.org would look like a slow
      # network rather than a config error.
      #
      # `?priority=25` puts nixos-server ahead of nixos-desktop (nix-serve-ng's
      # default priority 30) and cache.nixos.org (40). Each cache host omits
      # itself so it never queries its own store over the tailnet (or blocks on
      # the connect timeout when tailscale is down).
      #
      # The tailnet FQDNs, not bare hostnames: MagicDNS answers short names
      # only via the search domain in resolv.conf, which curl and getent apply
      # but nix's resolver does not. Nix then times out on it, `fallback = true`
      # silently drops the cache, and a rebuild that should substitute becomes
      # a source build.
      # Persistent nixos-server runs nix-serve-ng over the tailnet
      # (server/configuration/nix-serve.nix) at priority 25, ahead of
      # nixos-desktop (default 30) and cache.nixos.org (40). Each cache host
      # omits itself so it never queries its own store over the tailnet.
      extra-substituters =
        lib.optional (
          config.networking.hostName != "nixos-server"
        ) "http://nixos-server.tail7d7a2.ts.net:5000?priority=25"
        ++ lib.optional (
          config.networking.hostName != "nixos-desktop"
        ) "http://nixos-desktop.tail7d7a2.ts.net:5000";
      extra-trusted-public-keys = [
        "nixos-desktop-1:YsdpYxRpYwHAN8WFWJhTU9kC1QWc4OqacfZaPfe/ey8="
        "gcp-nix-cache-1:hMklck2mR414/5g6QqbyFlVnwA0GwNdKQRId12UrfnM="
      ];
      # A laptop away from the tailnet must fall through to cache.nixos.org
      # rather than stall on every path. Without these two a substituter that
      # is merely unreachable turns a rebuild into a source build.
      connect-timeout = 5;
      fallback = true;

      experimental-features = [
        "nix-command"
        "flakes"
      ];
      # Store deduplication is handled by the weekly nix.optimise timer below;
      # auto-optimise-store would additionally hash every path on every build.
      # Root-equivalent, not a convenience list: the daemon runs as root and
      # honours settings a trusted client sends it, so a trusted user can point
      # it at their own substituter and signing key, or weaken build isolation
      # until a derivation's builder runs unsandboxed as root. It routes around
      # `security.sudo.enable = false` and the local/active polkit guard alike.
      #
      # codebam is already in wheel on their own workstation, so this grants
      # nothing new. `makano` used to be added on the desktop and is not any
      # more — that account has three authorized SSH keys on machines we do not
      # administer, which made every one of them a root key for this host.
      # Anything that needs a cache belongs in substituters/trusted-public-keys
      # system-wide instead of here.
      trusted-users = [
        "root"
      ];
      # No system-features override: "i686-linux" is a platform, not a feature
      # (extra-platforms already resolves to [aarch64-linux i686-linux] via
      # boot.binfmt), and big-parallel/kvm are NixOS defaults.
      # `auto` jobs (one per core) with `cores = 0` (each job then told it may
      # use every core) is the classic oversubscription: 16 threads here means
      # up to 16 x 16 compile processes, which thrashes rather than parallelises
      # -- most visible on the chaotic `_git` rebuilds this host does for the
      # other two. Cap the inner width instead and let the job count do the
      # parallelism, which is the axis that actually has independent work.
      # 8 jobs x 2 cores fills the 16 threads without oversubscribing them.
      # mkDefault so a larger host can override.
      max-jobs = lib.mkDefault 8;
      cores = lib.mkDefault 2;
      # Daemon auto-GC floor: delete unreachable paths when free space drops
      # below min-free, up to max-free. Complements the daily nix.gc timer
      # below; USB and server override for their smaller disks.
      min-free = lib.mkDefault (10 * 1024 * 1024 * 1024);
      max-free = lib.mkDefault (30 * 1024 * 1024 * 1024);
      builders-use-substitutes = true;
    };
    # Historical note: weekly nh clean (since removed) was not enough on its own: its Nov 2 run marked
    # only 8 of ~1350 old system generations for deletion (3052-3059) and left
    # everything older untouched, so generations piled up to 1451 by Nov 15
    # (~225G of store). nix-collect-garbage prunes by generation date across
    # all profiles and demonstrably works (2026-11-15: 1451 -> 66, 148G freed).
    # 14d keeps two weeks of rollback; daily runs bound the growth between
    # upgrades. This owns GC: nh clean cannot also run (the nh module warns
    # when both are on), and nix-collect-garbage prunes every profile, user
    # ones included, so it covers the hygiene nh clean was kept for.
    # Stagger GC (03:15 + 30m jitter) and store optimisation (Sun 04:30)
    # away from auto-upgrade (00:00) so rebuild, GC, and dedup never contend
    # on the Nix store lock or disk I/O at Sunday midnight.
    gc = {
      automatic = true;
      dates = "03:15";
      randomizedDelaySec = "30m";
      persistent = true;
      options = "--delete-older-than 14d";
    };
    optimise = {
      automatic = true;
      dates = [ "Sun 04:30" ];
    };
  };
}
