_: {
  nix.settings = {
    # Allow the tailnet desktop to offload remote builds here over
    # ssh-ng://codebam@nixos-server.tail7d7a2.ts.net.
    trusted-users = [ "codebam" ];

    # Hetzner Cloud cx43: 8 vCPU / 16 GiB RAM / 160 GiB local SSD (OS + packages
    # only). Four jobs x 2 cores uses 8 vCPUs without letting parallel Nix
    # builds overcommit 16 GiB. The 160 GiB root triggers GC at 8 GiB free and
    # caps a pass at 16 GiB freed, leaving room for the store, /tmp, and the
    # 50% zram swap.
    max-jobs = 4;
    cores = 2;
    min-free = 8 * 1024 * 1024 * 1024;
    max-free = 16 * 1024 * 1024 * 1024;
  };
}
