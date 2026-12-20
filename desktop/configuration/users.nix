{
  config,
  lib,
  pkgs,
  ...
}:

{
  # SOPS-sourced password hashes replace the shared inline hashes. The
  # inline `hashedPassword` is nulled out here so only `hashedPasswordFile`
  # remains set (setting both triggers the multiple-options warning, even
  # though File wins with mutableUsers = false). Same hash values, now
  # stored in SOPS. Both secrets set `neededForUsers = true` in sops.nix,
  # so userborn can read them before it writes /etc/shadow.
  users.users = {

    root.hashedPassword = lib.mkForce null;
    root.hashedPasswordFile = config.sops.secrets.root-hashed-password.path;
    codebam = {
      hashedPassword = lib.mkForce null;
      hashedPasswordFile = config.sops.secrets.codebam-hashed-password.path;

      # nixos-server's agent key (authorized on this host only, not in the
      # fleet default) so the server can reach the desktop over the tailnet for
      # builds and maintenance. Post-quantum to match the other fleet identities.
      openssh.authorizedKeys.keys = [
        "ssh-mldsa44-ed25519 AAAAE3NzaC1tbGRzYTQ0LWVkMjU1MTkAAAVA6LFtsbpfZnrRo7u+MW4SAkzdiOhRS99Bx1PGaEN7weOhg+NV4feVCxmBn3nkNkS/65J8gcodxxJfaaLDzMFNT9qeacqkv0OQW7l5jUmpK21o/NPmIj0W6WW5F1yB7cOr2GjRHij6C4Y/+vvLKQo3uCT9vIKFr+uwWKwPUVejDTM9pYQMX/Dc/gjkAkvvUHgOxBjbxemxn5GDse4CLHzxabnhtP850CXQuU+h8fG2p83YNLAhvb39gvrdwiXRyclwN3DPgKgQpoSfQZLdfiewxrec96RvlxJ0VTyDpJVXWI3DTGMIA6XVBebr/bchdut05fXlBBiO0DH/nRP714izliaMd9HppXrdR4xF6Jo+Lvfqq/oGlTdCSU9mjYjnfQmwJye5VKCnQn88J0nXugd9gJFYvnnGtzqgcZz5oC9QU+Uc+nMzGmt/7tN/jVuupr2mVEH0zz03SZFc+qBTEXqBX+VLuVZS9Pb1MSzDfPbCJv6X21+wTLy5XFQtY7XQIE4IAv3Lkv58U6uDGjUvuKTRoyq5yvX6jV0udlhwM+NjZLTCq31yhzmbCcKc07q6QWKV8pd8RERWGsNm3rKYlyox0x0vghuxD2tn/r4hkVYLIZSJBaKYJ8YaNgeDIEtOdKsvsLGXJfWJ9aPZVY5C1ntz/Nhf8nQEZOHGlvZ2fsZbUq0d5GhbWMoLH63bkqHYYAjuI9Vvdfil1EIRCisFehKgNyJkkzAfHOZ1G78c5UF6WbtxDA0V+CmJsQTtRx0B0Th5Rj85GZjSToMqz5Q9WWgyZiqMgI5PtmJDVG+9TXdE0lKLo3rPo5qF3jP6V/TX6gMfcIuwTGaNnLiqce4zQxkurCE1uR8m+UuAZ7Y50W7Juy8HOaYwwejBbeYM+WhK9U1zzkSkLEaX9AH8tNVtmlvze9jk1n3zVscKRyYyITKG3ilNYdUOQM7wKOM+6q0wf2Y5QGikZ3xZDoMrGYXy7PhYwYpz4kcvQW18aZaNzPm35z22B+wYsJw7QPfXZW/7i2ZZ3is3L+lTfbUpLzD7geVCvjV9YhaYZX61HxlTpnsnn3MXaRCIxaxjvU4GgQrEe4lOhry+GpfqLyXt3M0aUB2lkOhHP7qQpgwbhM2TB4Qgl4uayKJQ5gPWJJlgt596C+37zP33dNIGv9m4VMJdHcqtv8EnWAhS9pfjcehOV18LkI7nMQNpz0S09E97fJqkozE6DVdn1jF6CTzzmbdCeDKnSIFvtMQE70inC73tTkN9WK4f0OhIOSsjpWlNhLMfNvtT54ri2UAi1XzcUzZjRol+xW+dMg2+kZICAZy+H0zQ/sFhlBae87886sq32KH4a6Ydta3vlzWxGFtoPG5rEaFNlT5OXLNPl2hIpju+ao/5gyaUiNrFNlYIY1WApGotC0byl28nv+kJ0QkgJc4OVWobxrdg1qgqFLKHCInWd3n47QNs6POrZ/8/yPAsZMXEV2QmlCKzcsPsjIz7eU6QfCQqeaNkOTARNLD5LAbyAh9Vzl+Dgo7qmrXr9JTLNfB1nZQ17fInPfL3l8hfJzzaYLipXyyTdPEYgZfiTrAD27VdGks6P4RiA76vGGGtv/Lxbn0/O8B69yOqYT1OMxubrNEvkEjWuHD62h6zcJ3rzfHSBZCSvS7q8ZcX9YAyHMle/pDHFt098u4dBP6ZMZ+w6pTdUNYU41vNnubAIWZJ+kyo9eK6bv50kMprgl/YzGNx972U7t5sj16ZoUSn2NQDJBtsnmUfwcBJoIHdDoBiGB5hDnd3zpfyeeQ9ABWszfNNr8e/ codebam@nixos-server-agent"
      ];
    };

    makano = {
      isNormalUser = true;
      uid = 1001;
      home = "/home/makano";
      # See modules/users/subids.nix.
      subUidRanges = [
        {
          startUid = 165536;
          count = 65536;
        }
      ];
      subGidRanges = [
        {
          startGid = 165536;
          count = 65536;
        }
      ];
      description = "Makano";
      packages = [ ];
      shell = pkgs.fish;
      openssh.authorizedKeys.keys = [
        "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAf5Y0VAO2dyCseCQ0gyNaTUIzNJj885bYyX03v0vSS4 makano@nixos"
        "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGFpzbhkbHB3jZPdMKuNRBjAgsslCeILJE+BmSYWcht1 makano@Dush"
        "ssh-mldsa44-ed25519 AAAAE3NzaC1tbGRzYTQ0LWVkMjU1MTkAAAVAxakdObinBwa8CahWHqUXMBORNGGLvpMsNxJUMshTfVe1J3tnIglD8VyyIMTwJdub45bsn2sNQJxBUgzYoGYcf8kwtGUAYPXCYH6ouXYNeMpcOVr3Azx2b2iGK+VUpbUys17rwbNR0YzCJzA89RUdKm2XxWTWgkP1ZUMNgZU41MbFH2SJcRmrMjY6U1frkPm9Cm+1LiZGUxSTkCXttMLBscBIH+MrXHJpKwwDCw0lRMe9v4TcaCIx8hMZV3bbFXdVV4BoD9ASEmSPDJs+bgNTwDfIgSqPXePM9zZIhfINJiJMvMs6368e7S2ECs/RYPdik8+rowJ7DyE//v29VNP85rEEAI47wYwd+Y3rZEhr8D3gwMQ4WTR2UQni7KaGtNqDGdFex+tcKZ4NpFxjUkVYQjodJwehIQJfarXbQ+U6iSxwNiV/z4KrybbJBRVSGSKnWnCWD5/oOMPxB2As4fYLDa5r2vK+VzDw4HM5fh6ofQr+hC1C+u5VoQZOdEDXlnPG3s9xo19UmDYtK3vemfmBRDNuO29EvymHNcWPOFcVbS3HyEnut/p9+uvD9tJMqJsM0Pfe38wPCyocWhWZUVxgoRwXoLmEwt9dmR2NoEOmXHu0cr0Xuv3379tia+4F5ovhghv8tif0L/3J2U7z6+d3zieV3Xckicsf4i2nVlypfp0DV6pdQ42CQbqGNIVlCf5+83GSGzwcbvcCuQrTh9wylAHhQ/ktCb7866ZHaZV0GpA9zJQgp84+0Q2BPwa6U/P8ixOUAkThSNCUmTfQz8m6t5EAD/NlWtI4cM8CR77XZIxv600/HVmn788lfABhqgps4/VThXx1LT7rzvyFIzuZscFbeGp2Nxk81XyeB3ZODEC2/C7Sqf0m3Qd/ASAOmx+PoJXJZnTJ+eSxn43hGTgPKHqFrnGzhxM3DTIWodm3cx7APOR8w2dbQi+PcW55Kcvwl4duPx9eBd6li7YJGWGsqzkHF3ab2r4nzL/29aSiwH5E7QWS/lI95cxryTfpi33NtzmB6k452DSUtEY+zcXQ65DVjf84D9YiAxtnwsv/lO0YnMrOa6iIRZkbR8jXHqQC1yRlSC5pgdLSHbLv/zSrW7CJwi6MRb/o2YyZkqZTLbx9hPYpMf6OBLgjY8U7Fh61D8fXcgPX543WDhEu4dE2//EZrsGY3VwSaG4MbEo9v/PN1vYrWCF8ozMghV8MgrLdkz8N2Drs9odeNry68KTtq8dbVc7lpmkiJvzfc7OOVe3suKBKZrIcEH+StLBziKrTCQQRr6qANRTjzbdOVOSJiDKZjN/q5WN6szVmdBo5ix5cv7OhSfnECsKzx86G0Tgbcva1fPuI28MicUHyACaTAtMT10riVUJ51G59Nug5NLk0VlHSQRscySD+Mgw904aNsivy9ocnOs88cyhx+s0owYmBMceWLkp3WynaXnaR/Taf8bo/gz6+IARRA4nZPz2bhIRdXZad5p/yWImebVqiLYBHAsjDm6+3V6Y8qJa04WW+fPXpJZ9KFoq7B6twiXN90C7awq91yyGN+QOrBpqK2eyH/I6hxxAMWcWLhgg5jlXl/3EJDK3uBmo6qdnJy839W/10jOx/w42KwIVXldKCnh6cP+QQXdEEgl4BU1+tb86/bV4WUjKOc5rFAsmuDiqkvMBwNFlCd2Mo7Rk8YA5jQmrxHQDWNx+DRHbGHqtQSv9neQiKmvdBB5oUZBaj+/fbnRrYl4wkb1eVD6MfHPWIYJByCjFhFJNMfe+5B+rVh4jpg3axSCin7FziRKKPP2pF codebam@nixos-desktop" # nixos-desktop
      ];
    };
  };
}
