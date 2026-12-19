_: {
  nix.settings = {
    # Allow the tailnet desktop to offload remote builds here over
    # ssh-ng://codebam@nixos-server.tail7d7a2.ts.net.
    trusted-users = [ "codebam" ];

    # Hetzner Cloud cx53: 16 vCPU / 32 GiB RAM / 320 GiB local SSD (OS,
    # packages, and /srv data). Eight jobs x 2 cores uses all 16 vCPUs without
    # letting parallel Nix builds overcommit 32 GiB. The 320 GiB root triggers
    # GC at 16 GiB free and caps a pass at 32 GiB freed, leaving room for the
    # store, /tmp, and the 50% zram swap.
    max-jobs = 8;
    cores = 2;
    min-free = 16 * 1024 * 1024 * 1024;
    max-free = 32 * 1024 * 1024 * 1024;
  };
}
