_:

{
  nix = {
    distributedBuilds = true;
    buildMachines = [
      {
        # Offload heavy builds (e.g. ROCm/exllamav3) to the 8-core EPYC VPS over
        # the tailnet; results stay in nixos-server's store and are immediately
        # served by its primary nix-serve-ng cache.
        hostName = "nixos-server-ephemeral.tail7d7a2.ts.net";
        protocol = "ssh-ng";
        systems = [
          "x86_64-linux"
          "i686-linux"
        ];
        maxJobs = 2;
        speedFactor = 10;
        supportedFeatures = [
          "nixos-test"
          "benchmark"
          "big-parallel"
          "kvm"
        ];
        sshUser = "codebam";
        sshKey = "/home/codebam/.ssh/id_mldsa44_ed25519";
        publicHostKey = "c3NoLWVkMjU1MTkgQUFBQUMzTnphQzFsWkRJMU5URTVBQUFBSUdtQTJoSm1CQ2J5VDBDbzNqMFR2OTIvSDQ5NmlqWFM1eXRYVHJJQy9WR24=";
      }
    ];
  };

  # Ephemeral root wipes /root/.ssh/known_hosts at boot; pin the current
  # nixos-server snapshot's host key system-wide so SSH and nix-daemon trust
  # every instance restored from it without host-key mismatch errors.
  programs.ssh.knownHosts."nixos-server-ephemeral.tail7d7a2.ts.net" = {
    extraHostNames = [ "nixos-server-ephemeral" ];
    publicKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGmA2hJmBCbyT0Co3j0Tv92/H496ijXS5ytXTrIC/VGn";
  };
}
