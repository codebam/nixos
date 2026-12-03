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
    codebam.hashedPassword = lib.mkForce null;
    codebam.hashedPasswordFile = config.sops.secrets.codebam-hashed-password.path;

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
        "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEkBfTf9i6kG6P+HGWN3ghszdxQYmXzxllIlxPkwuyCo codebam@nixos-desktop" # nixos-desktop
        "ssh-mldsa44-ed25519 AAAAE3NzaC1tbGRzYTQ0LWVkMjU1MTkAAAVAxakdObinBwa8CahWHqUXMBORNGGLvpMsNxJUMshTfVe1J3tnIglD8VyyIMTwJdub45bsn2sNQJxBUgzYoGYcf8kwtGUAYPXCYH6ouXYNeMpcOVr3Azx2b2iGK+VUpbUys17rwbNR0YzCJzA89RUdKm2XxWTWgkP1ZUMNgZU41MbFH2SJcRmrMjY6U1frkPm9Cm+1LiZGUxSTkCXttMLBscBIH+MrXHJpKwwDCw0lRMe9v4TcaCIx8hMZV3bbFXdVV4BoD9ASEmSPDJs+bgNTwDfIgSqPXePM9zZIhfINJiJMvMs6368e7S2ECs/RYPdik8+rowJ7DyE//v29VNP85rEEAI47wYwd+Y3rZEhr8D3gwMQ4WTR2UQni7KaGtNqDGdFex+tcKZ4NpFxjUkVYQjodJwehIQJfarXbQ+U6iSxwNiV/z4KrybbJBRVSGSKnWnCWD5/oOMPxB2As4fYLDa5r2vK+VzDw4HM5fh6ofQr+hC1C+u5VoQZOdEDXlnPG3s9xo19UmDYtK3vemfmBRDNuO29EvymHNcWPOFcVbS3HyEnut/p9+uvD9tJMqJsM0Pfe38wPCyocWhWZUVxgoRwXoLmEwt9dmR2NoEOmXHu0cr0Xuv3379tia+4F5ovhghv8tif0L/3J2U7z6+d3zieV3Xckicsf4i2nVlypfp0DV6pdQ42CQbqGNIVlCf5+83GSGzwcbvcCuQrTh9wylAHhQ/ktCb7866ZHaZV0GpA9zJQgp84+0Q2BPwa6U/P8ixOUAkThSNCUmTfQz8m6t5EAD/NlWtI4cM8CR77XZIxv600/HVmn788lfABhqgps4/VThXx1LT7rzvyFIzuZscFbeGp2Nxk81XyeB3ZODEC2/C7Sqf0m3Qd/ASAOmx+PoJXJZnTJ+eSxn43hGTgPKHqFrnGzhxM3DTIWodm3cx7APOR8w2dbQi+PcW55Kcvwl4duPx9eBd6li7YJGWGsqzkHF3ab2r4nzL/29aSiwH5E7QWS/lI95cxryTfpi33NtzmB6k452DSUtEY+zcXQ65DVjf84D9YiAxtnwsv/lO0YnMrOa6iIRZkbR8jXHqQC1yRlSC5pgdLSHbLv/zSrW7CJwi6MRb/o2YyZkqZTLbx9hPYpMf6OBLgjY8U7Fh61D8fXcgPX543WDhEu4dE2//EZrsGY3VwSaG4MbEo9v/PN1vYrWCF8ozMghV8MgrLdkz8N2Drs9odeNry68KTtq8dbVc7lpmkiJvzfc7OOVe3suKBKZrIcEH+StLBziKrTCQQRr6qANRTjzbdOVOSJiDKZjN/q5WN6szVmdBo5ix5cv7OhSfnECsKzx86G0Tgbcva1fPuI28MicUHyACaTAtMT10riVUJ51G59Nug5NLk0VlHSQRscySD+Mgw904aNsivy9ocnOs88cyhx+s0owYmBMceWLkp3WynaXnaR/Taf8bo/gz6+IARRA4nZPz2bhIRdXZad5p/yWImebVqiLYBHAsjDm6+3V6Y8qJa04WW+fPXpJZ9KFoq7B6twiXN90C7awq91yyGN+QOrBpqK2eyH/I6hxxAMWcWLhgg5jlXl/3EJDK3uBmo6qdnJy839W/10jOx/w42KwIVXldKCnh6cP+QQXdEEgl4BU1+tb86/bV4WUjKOc5rFAsmuDiqkvMBwNFlCd2Mo7Rk8YA5jQmrxHQDWNx+DRHbGHqtQSv9neQiKmvdBB5oUZBaj+/fbnRrYl4wkb1eVD6MfHPWIYJByCjFhFJNMfe+5B+rVh4jpg3axSCin7FziRKKPP2pF codebam@nixos-desktop" # nixos-desktop
      ];
    };
  };
}
