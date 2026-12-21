_: {
  nix.settings = {
    # Allow the tailnet desktop to offload remote builds here over
    # ssh-ng://codebam@nixos-server.tail7d7a2.ts.net.
    trusted-users = [ "codebam" ];

    # Hetzner Cloud cx53: 16 vCPU / 32 GiB RAM / 320 GiB local SSD (OS,
    # packages, and /srv data). Four jobs x 4 cores uses all 16 vCPUs without
    # letting parallel Nix builds overcommit 32 GiB (reshaped 2026-12-21 from
    # 8x2: a -j2 kernel build cannot finish the valve kernel inside nixbot's
    # old 3h cap — build #9 died at 16.8k objects — while -j4 halves it at the
    # same total envelope). The 320 GiB root triggers
    # GC at 16 GiB free and caps a pass at 32 GiB freed, leaving room for the
    # store, /tmp, and the 50% zram swap.
    #
    # Bounded agent builds (NOT a daemon setting -- do not raise the daemon
    # past 4x4 to compensate): run heavy builds from Kanban workers inside
    # an explicit user scope so a runaway derivation is OOM-contained to the
    # worker instead of taking the gateway with it:
    #
    #   systemd-run --user --scope --collect \
    #     -p MemoryMax=24G -p MemorySwapMax=8G \
    #     -- nix build --no-link .#nixosConfigurations.nixos-server.config.system.build.toplevel
    #
    # Verified on this host 2026-12-21: `systemd-run --user --scope` from a
    # Hermes worker lands in
    # user.slice/user-1000.slice/user@1000.service/app.slice/run-*.scope
    # and inherits the gateway cgroup's memory.max (24G =
    # hermes-gateway.service MemoryMax=24G, home/hermes.nix
    # gatewayMemoryMax), so the scope does NOT escape the parent cap -- it
    # makes the bound explicit and attributable, and keeps the build's RSS
    # visible as its own unit instead of silently eating the gateway's
    # budget. The daemon itself (nix-daemon sockets) and `nix-serve` carry no
    # hidden worker cap: nix-daemon is system-slice (MemoryMax=infinity),
    # nix-serve is capped at 2G by server/configuration/nix-serve.nix.
    # Disk at the same date: /dev/sda3 300G total, ~195-210G free, /nix/store
    # ~45-50G (31k valid paths) -- the 16GiB min-free floor is ~6% of the
    # disk, so a GC pass that frees up to max-free=32GiB still leaves
    # >150GiB headroom; /srv data is on the same disk, hence the floor
    # rather than a percentage.
    #
    # Tailnet cache push path (server/configuration/nix-serve.nix serves
    # /nix/store on :5000, signed at serve time -- see that file): a path
    # built here by `codebam` through the daemon is in the shared store the
    # moment the build finishes, and nix-serve-ng signs its narinfo on the
    # fly, so desktop/laptop/steamdeck substitute custom viewport/flake
    # outputs with no extra push step. That is the whole mechanism -- do
    # NOT "fix" it by adding `secret-key-files` to the daemon (the daemon
    # does not sign; verified: store-local sigs stay NULL for locally built
    # paths while served narinfos carry `Sig: nixos-desktop-1:...`, and
    # client verification is against the `nixos-desktop-1` key in
    # extra-trusted-public-keys). `nix copy --to` an S3/file cache is only
    # needed if a path must survive this host's GC (14d timer in
    # modules/system/nix.nix) -- see binary-cache.nix in this directory for
    # the push helper that uses the existing nix-serve-key.
    max-jobs = 4;
    cores = 4;
    min-free = 16 * 1024 * 1024 * 1024;
    max-free = 32 * 1024 * 1024 * 1024;
  };
}
