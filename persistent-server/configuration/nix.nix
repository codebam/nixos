_: {
  nix.settings = {
    # Allow the tailnet desktop to offload remote builds here over
    # ssh-ng://codebam@nixos-server.tail7d7a2.ts.net.
    trusted-users = [ "codebam" ];

    # Hetzner Cloud cx33: 4 vCPU / 8 GiB RAM / 80 GiB local SSD (OS + packages
    # only). Two jobs x 2 cores uses all 4 vCPUs without letting parallel Nix
    # builds overcommit 8 GiB. The 80 GiB root triggers GC at 4 GiB free and
    # caps a pass at 8 GiB freed, leaving room for the store, /tmp, and the
    # 50% zram swap.
    max-jobs = 2;
    cores = 2;
    min-free = 4 * 1024 * 1024 * 1024;
    max-free = 8 * 1024 * 1024 * 1024;
  };
}
