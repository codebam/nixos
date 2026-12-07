_:

{
  nix = {
    distributedBuilds = true;
    buildMachines = [
      {
        # Offload heavy builds (e.g. ROCm/exllamav3) to the 8-core EPYC VPS over
        # the tailnet; results stay in nixos-server's store and are immediately
        # served by its primary nix-serve-ng cache.
        hostName = "nixos-server.tail7d7a2.ts.net";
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
        publicHostKey = "c3NoLWVkMjU1MTkgQUFBQUMzTnphQzFsWkRJMU5URTVBQUFBSU1ERW01MlpxOFAyaEFUV0RJVk1RMHErOER5QnNDcGlSMXo1bHliRHh4MFk=";
      }
    ];
  };

  # Ephemeral root wipes /root/.ssh/known_hosts at boot; pin nixos-server's
  # host key system-wide so nix-daemon's non-interactive SSH always trusts it.
  programs.ssh.knownHosts."nixos-server.tail7d7a2.ts.net" = {
    extraHostNames = [ "nixos-server" ];
    publicKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIMDEm52Zq8P2hATWDIVMQ0q+8DyBsCpiR1z5lybDxx0Y";
  };
}
