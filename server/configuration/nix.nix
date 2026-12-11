_:

{
  nix.settings = {
    # Allow tailnet hosts (nixos-desktop, etc.) to offload remote builds here
    # over ssh-ng://codebam@nixos-server.tail7d7a2.ts.net. `codebam` is already
    # in wheel on this VPS and only authorizes the user's own keys in users.nix.
    trusted-users = [ "codebam" ];

    # 8 EPYC vCPUs + 15 GiB RAM (+ zram): 2 jobs x 4 cores fills all 8 vCPUs
    # while letting single heavy C++/HIP derivations (e.g. exllamav3_ext) build
    # twice as fast as the shared 8x2 default without OOMing parallel LLVM jobs.
    max-jobs = 2;
    cores = 4;
    min-free = 5 * 1024 * 1024 * 1024;
    max-free = 10 * 1024 * 1024 * 1024;
  };
}
