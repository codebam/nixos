_: {
  nix.settings = {
    # Allow the tailnet desktop to offload remote builds here over
    # ssh-ng://codebam@nixos-server-persistent.tail7d7a2.ts.net.
    trusted-users = [ "codebam" ];

    # Vultr vc2-2c-4gb: 2 vCPU / 4 GiB RAM / 80 GiB local SSD (OS + packages
    # only). One job x 2 cores uses both vCPUs without letting parallel Nix
    # builds overcommit 4 GiB; the persistent host is long-lived compute, not
    # the 32 vCPU / 128 GiB ephemeral CCX53. The 80 GiB root triggers GC at
    # 4 GiB free and caps a pass at 8 GiB freed, leaving room for the store,
    # /tmp, and the 50% zram swap while keeping GC short on 2 vCPUs.
    max-jobs = 1;
    cores = 2;
    min-free = 4 * 1024 * 1024 * 1024;
    max-free = 8 * 1024 * 1024 * 1024;
  };
}
