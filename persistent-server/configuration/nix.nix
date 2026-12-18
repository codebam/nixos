_: {
  nix.settings = {
    # Allow the tailnet desktop to offload remote builds here over
    # ssh-ng://codebam@nixos-server-persistent.tail7d7a2.ts.net.
    trusted-users = [ "codebam" ];

    # OVH VPS-3 2027: 6 vCPU / 12 GB RAM. Two jobs x 3 cores fills the vCPUs
    # without oversubscribing memory on large Nix builds.
    max-jobs = 2;
    cores = 3;
    min-free = 5 * 1024 * 1024 * 1024;
    max-free = 10 * 1024 * 1024 * 1024;
  };
}
