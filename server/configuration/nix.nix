_:

{
  nix.settings = {
    # Allow tailnet hosts (nixos-desktop, etc.) to offload remote builds here
    # over ssh-ng://codebam@nixos-server.tail7d7a2.ts.net. `codebam` is already
    # in wheel on this VPS and only authorizes the user's own keys in users.nix.
    trusted-users = [ "codebam" ];

    # Conservative default for on-demand Vultr compute instances (plan picked
    # per session via vultr-cli): 2 jobs x 4 cores avoids OOMing LLVM builds
    # on mid-size plans.
    max-jobs = 2;
    cores = 4;
    min-free = 5 * 1024 * 1024 * 1024;
    max-free = 10 * 1024 * 1024 * 1024;
  };
}
