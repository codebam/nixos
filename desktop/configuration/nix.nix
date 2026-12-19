_:

{
  nix = {
    # Allow tailnet hosts (e.g. nixos-steamdeck) to offload remote builds here
    # over ssh-ng://codebam@nixos-desktop.tail7d7a2.ts.net.
    settings.trusted-users = [ "codebam" ];
    distributedBuilds = true;
    buildMachines = [
      {
        # Offload heavy builds (e.g. ROCm/exllamav3) to the ephemeral Vultr
        # compute host over the tailnet; results are served by its nix-serve-ng cache.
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

  # Ephemeral root wipes /root/.ssh/known_hosts at boot; update this key when
  # spinning up a fresh nixos-server-ephemeral instance with nixos-anywhere.
  programs.ssh.knownHosts."nixos-server-ephemeral.tail7d7a2.ts.net" = {
    extraHostNames = [ "nixos-server-ephemeral" ];
    publicKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGmA2hJmBCbyT0Co3j0Tv92/H496ijXS5ytXTrIC/VGn";
  };
}
