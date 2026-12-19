{ lib, ... }:
{
  systemd.services.systemd-networkd-wait-online.enable = lib.mkForce false;

  networking = {
    hostName = "nixos-usb";
    hosts = {
      "100.101.46.50" = [
        "nixos-desktop"
        "nixos-desktop.tail7d7a2.ts.net"
      ];
      "100.122.147.18" = [
        "nixos-server"
        "nixos-server.tail7d7a2.ts.net"
      ];
      "100.122.189.88" = [
        "nixos-server-ephemeral"
        "nixos-server-ephemeral.tail7d7a2.ts.net"
      ];
    };
    networkmanager = {
      enable = true;
      wifi.backend = "iwd";
    };
    wireless.iwd = {
      enable = true;
      settings = {
        Scan.DisableScanningWhileConnected = true;
        General.EnableNetworkConfiguration = false;
      };
    };
    nftables.enable = true;
    firewall = {
      enable = true;
      allowedTCPPorts = [ ];
      allowedUDPPorts = [ 5353 ];
      trustedInterfaces = [ "tailscale0" ];
    };
  };

  # Opportunistic DoT (same as nixos-laptop) so captive portals on arbitrary
  # networks remain reachable while still encrypting DNS whenever possible.
  services.resolved = {
    enable = true;
    settings.Resolve = {
      DNS = "1.1.1.1#cloudflare-dns.com 9.9.9.9#dns.quad9.net";
      FallbackDNS = "8.8.8.8#dns.google";
      DNSSEC = "allow-downgrade";
      DNSOverTLS = "opportunistic";
    };
  };

  # Pre-pin fleet host keys so `ssh nixos-desktop` / `nixos-server` /
  # `nixos-steamdeck` / `nixos-laptop` work cleanly without TOFU prompts.
  programs.ssh.knownHosts = {
    "nixos-desktop-mldsa" = {
      hostNames = [
        "nixos-desktop"
        "nixos-desktop.local"
        "nixos-desktop.tail7d7a2.ts.net"
        "100.101.46.50"
      ];
      publicKey = "ssh-mldsa44-ed25519 AAAAE3NzaC1tbGRzYTQ0LWVkMjU1MTkAAAVAblFveT+CGjInAaU6zULQBOIy8Tjcz/Y7kc21okdME4EJN8C/j8zI+S0hFE948OUWuGlVUiUq5MJH4LnaBkD1nCIyqkf8L+3bb3BdYEvOhH+7JIURyW+OXcd5/lzd2w3Y/AOwIQhKDdJYsPY2EIfQ50oBlPOmIbjTjoCNmYjyDByMEDzsPrgK7uExEGQ0OxmONRMERangnK6abgk96HaQsBTqo6lK9XxMyclcEkOEcds7R9i/J1pYka88agyz56wrLIHMoP0xjyYZiGNrEt4GDX2V6DGZTKWVE0SDIT6i0bRDoKV5Oev5q40ksJYyHH8A6crSZpKK4TIEH0UEorc7sQxNzmv5XZFClk4ucQVLv/B8BSP93DRcDl44kgQESZV+KAx+RuBY1AKUX8ZcA6oVpWfiRloxEg6TBEMxDKh8eRSj27i0BkA6Sq+7J7Wet3BAa7kr0JI+KUWRfyZ1KXTRgmuLNfJQxYTtvQRlmlqwcb0j0JcNYtAUgH5FYoXEmUs2xeCEhZjPyMZjbg0mma/r1tJoCqfDnTNHsp2aMHsxngla00M70jIixqgpAbfl5xczdKZB67dkqz/FuoDIXcRrF/Gh3B7f8IFnr5t6ZYCW+1nTx7n/js5OF+sE3RpS6hJwnt0XXqsI92rRglWSZi07MmY5TsnFZYFU6Y5S4Diwowym6sSKYIdeeUdN4S3PrNcWVzW+zFT1PELyam5bUG7EHexzn0nKMxBuB1mAF/Ar1Wao3Qf++Wi9/ExpX44AXBZDRaahcnV0ezYWcsDPjEAzZOw4pqGoWdfhmgRkdvDB87gNXw5nIXMTS7uwTnp1I1GKMqxaotk4vgo5Q2fYFG7LquFkt+StiB0pK+UqQ4rnX7QzF9F4kXkxWQIRgM0tPRaO3UXgu9GvuEuMJL/YgT8KzGpbFAzd3iJE3wuWJPwYYRZkc4NH5TJ9IkBmW4gTIoVsMwYSytJzVAvDBX+vSoH6k9HJ5BPXtsJ2e9pwJTLG6wr+wPIsyulCq8aL4PhfDuEDw9dzMa0hcDsgqby8Im9spoqBvxwbsp66QoHXydvq1ivGtpEXd/Dr2s+6SKa0t9SBs73vYGdnSZ5w6EPDLW57LROFEkm+o+XGJ8f6UpxG8ZMfQr7/wx4io2J3D4cjJC7bBuPF51Agr/P5255YNsf0Q5KnoeOxdjC5+T/r2pgyv+VMygkuXL10fSRYbkd9Otc+csh0/PzHGDbEbI26kkmQliWPukeLD/IoJd1hlOY7SCt1gXsAwx4W74suU6PGBwNxEoz3cuIiDYq5LHneOdD6nN7f1nH+7BwaeJEqQBgO7U3UWPOo1MruMJdfHy5+VjU4/zS05KFHDjKY6e1+M6VaAScAFI4JHZAuHDQL97BsHyAKK4OsmyR54moMGt/yfWCDawY5F+VW7bb/Oiiakn1pFbeOtPLOCaH2PWfLzOr53ISYbEC9NvUCxbQPcB79uGef/SEnHR8/0VYmH0D7TF9rtqF4unWfNLDMbn3iJ8ap9yKk0UIU27Fr+atcyg021pJ7IbsFz8rchrT9Z0AlnkBn7557vXwGojMOgZOi2SHW8y6wr94D8O59eSqqxeDFgygbvLDlfGSkCSxAGq7hFIjPTtckShmo0oTlrlZiOtHLmBFKBiKQ17KgJZhKTJFqYkKF3GLrXDsEbb4Gcff5H+fa3f5lpyM1qH3nUn3ztFSkcRFQvURl52g2YPGAflcKelXaBtxTdo73DPXF0KopwbEPvSFM1QQ1VkJf5dGISWGraFSO7xSEc5HbVVmjPWtHsI9O";
    };
    "nixos-desktop-ed25519" = {
      hostNames = [
        "nixos-desktop"
        "nixos-desktop.local"
        "nixos-desktop.tail7d7a2.ts.net"
        "100.101.46.50"
      ];
      publicKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIBXDw2gbAdpXNw9qNgE73f6UHT09fk5pFAxepu7RaVFd";
    };
    "nixos-server-ed25519" = {
      hostNames = [
        "nixos-server"
        "nixos-server.tail7d7a2.ts.net"
        "100.122.147.18"
      ];
      publicKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAINwlTZL9p4Tiq4S5zU5CxLN8m6eDiK1NlwOMPg2z5rXN";
    };
    "nixos-server-ephemeral-mldsa" = {
      hostNames = [
        "nixos-server-ephemeral"
        "nixos-server-ephemeral.tail7d7a2.ts.net"
        "100.122.189.88"
      ];
      publicKey = "ssh-mldsa44-ed25519 AAAAE3NzaC1tbGRzYTQ0LWVkMjU1MTkAAAVA7RSLQxPO69jn61HVPy8d8Pme6Y0UPeCBcMTD5YoNe5QOSwaFJuLK1ko+o4cZARXBr2dbfma0OpMCsKsWL7KBraaEWDe//LdrftTCPOxhFa2fOOuSQdxbCeXqA6wFObyYEm7FMADuuPjkea3rVs8plniPVaXUv7kMZsQz64WHA9oz9ovfHhEl4gVPZe103W91ac+P8bhd112PLjvX0AQEfl7ZBQZOxObCCoAURGkKNVUUkUqafdP4YkQEwcqd9yc2EamXw6OQQqDCpgRktTjsrvmILyCEYQgmEYVB4DdxmgtmVC/mnQxISCb9s0RFE2QN7/ALnBQ9wEr8wFqYg8IfgidAJfuzlX8bChBe0RnapNJn9r6qU/f4GGPdV6sS/YfAO4U79v+hQqnmsoH4H7cppzzee71nSdyoucxvIfqx4uHI4hlAODoemR3v3CrwNZO+UfPJXbGeYPGyyK9KydWUC34I8EwpkR64FXxw4MrLEL52mBBIaYcdlYh7dRFWve8Sgnl7K0MmjTJynH0LuVmMz2QEk5mJhGwpLKZFdIpbubZralzEpKB4AoV21yEQ8BWVazrmpjoARm4KSW76RX5+akOj9mTJfXLqmh0JLrJ8r2G2mXFLcYP9X9fHEuOywDnIp5dTD5a/bSa/N59pzFMcbULsLwURoG25X75rXBkQn+pA4Ms+pgtB2MBkUmT+NLfIJk8XC9VXQUXo/FScXNf+OgS3h9Si0wHQq+xt81pyjRf2v4Bhp12js1g2lN4kdUJSoqCA14n5ZuZHrtY4YdI9SiOuSYHDowfA5JitL2YSly1EZYfOvRBpH7k5Qbl7XF5mLpAsHZiU4YQvAwpLdANVG2k8KeSzvxR1dqmxizGxhRGVV7XG4JdlAQqfa6U1aDEKp7ykwCAzhqKD75QzCAwbyX661Sh9LP16Jb1e5y6nrRG7Iv8Q0PtNsej3IfRCzzWZb4eUYMTunC7OXhqtQ2Xs4EOK1csOi5eX54FU5YUij6H1nTnWOov/i0zH9QZB2dXX2rWi9hm8n9fH5TFo3qtvP5eTux25j3UudKdep3uh1XHRwKdOHPjCyOt2AVoETBYsM+ejHldmZs96++BykDveaFBKno/lnAUFUC4GNm3CqKH3b8NrA/fd7m7IRY9beeQyOw8rJ40LzTaNRhAO80WC9AV0qlBWDxwuyN7/Cl8ry/oS7YHU/YvVX1POACEofR9Sk3ymSnAFGYQHqrDYxypQQkUp25SFp6xXtlqJIex1pYXBiTYWX4PGYQ4vuAeeqawPDvCFB4/E8MMEW701DsxtkLfePeA+Z6cscmkAXn/y2JXIQgeU+rn/7ioGeON5tvRnTX7ZPIntW4idQxHZaSMAZRDote/5lSKS2yZl8WXmzoVQDzUWWI2QnkyLI4C7ejp00za+R6p/eRw4IWakE7GuyJaypqwu2YBeYdaNXOCj6cJMo78l75/Fx4+41x4CxsqCXOH2j2DtzIhwx7ToDBuQ9RVUhTLgEC3Utwd+0pZBWr3KyRjJBthBJKnlA3RiZ6XSMgNqHeq7qsyrNc4BNJhih+IfEKZFbrKOmyCNEscc3PXYcpScmJBWOgFzQfOdlMTS97cNHupNiBaNVaFJR7rFs50wFw32Y3c1zJT6dKFLsEqhXLWpMrXbtNsTrVpIEluZoGiY93q8SPw1TvepP0z7xBnaukxLutAcqfT15YA40LCNAaLdqPNWlvSfj5xr5Jr//hUwDTCddj786Bjrwb+XYWDoClwsWJaAQ6+N0hmcpmq1UCVZm/7nMCw8nK9pw03t";
    };
    "nixos-server-ephemeral-ed25519" = {
      hostNames = [
        "nixos-server-ephemeral"
        "nixos-server-ephemeral.tail7d7a2.ts.net"
        "100.122.189.88"
      ];
      publicKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIMDEm52Zq8P2hATWDIVMQ0q+8DyBsCpiR1z5lybDxx0Y";
    };
    "nixos-steamdeck-mldsa" = {
      hostNames = [
        "nixos-steamdeck"
        "nixos-steamdeck.local"
        "nixos-steamdeck.tail7d7a2.ts.net"
      ];
      publicKey = "ssh-mldsa44-ed25519 AAAAE3NzaC1tbGRzYTQ0LWVkMjU1MTkAAAVAhv/euXIRKtXQ7h+5/d9QbWMAcwdi4DE0hKVghWzbK7Bf5JZ6PrwyD4IM0pUNdPhOTyZZqvnGEj4BGzmgUgQdp2ciLvHKAJ6Bn0W0i6V3+MNAnJCWeLLP9kaK9iqJm5X8OCLhh0h5kIk7xuK71XskvjdBtLH6Lf6xNLmmFPN40cjD1Nw7p27FWp70CepLGBWuEZkC4CZtGiFUtdY8D/i7ZEwDNhtUdpA5ChcIbzd1MeB/OVaPXSLL4G6+DRI3dl7MTiK+KhNOPom4isqmxuxCySFeetnb8pItCf/6gYAFyejzhpI7IicUWEcpd/3l2QgqQV5sGLRz946liHfO9Y/wutGWD8YPK1+xOCM9cJWJMf8qANEMDy3wn3yP1IK1axyn9t9R8yGAEzeNtRsgL7KmZE7kOat9YirOdpd6jTG+fUaSAM5EcbsABZjY+iR6/P22UEjTLvlTVLCcJTNThrllz47762uG7VHj2ZlD5g/eTfVH79I+ZnMVzhP05DZFKaVv6gqaAqN9h38esO3k7zvjKC2oJVi0dHsK5oTid1l5HTZGQKmZQFQK4xLwir7RmhThbvqHDWcAK57IxqBW6oYxHBxmUwXd7BlPMCWhQTjYqcSLoX804b8hv+/OY+xL2O1H5+y/T8SGEXf0o5u73BnOscMSHW66p+EHwr/dqL5HTqSM8sAElUttWSAYR/sEZTL7JndrHdf6f0Jc6lfHXzsruqURalPAwaPsnGgINYoVrdcqBmBjiF9SSQS7pSjezoyrVz6vOMaq1QCakIbBy+yV3PKPbpDCQVHSMV1tCiEOWvPDUt5OkonBhMfDYLCbe63D9aDmYe+vL0BPRJr6Aja0WRuvmr0O2fUl7lo34by0x61W3pk+xguzsqztj7TOrOWcN2HEhvU+Ym1svB3Ua4GmP9MeBGgfa9lb+oa8DxhEoeV/EqFwedbFbFlIVJN2Su9PEh63oK1nWy6/VMQWzm0qy5pfi2/8ikIyJ5iKHbZT0+QhhReu7UL1/i8IhUYsM/BGjw3DV9xMwx5YBs1oVuKbXe16C/eunHxnCr6ORyw3RjZu6T0FD4XOPSkBycbVLNjZ+ROYckGU/h/O9nKvszmL7lbFu6YIBRQ+xr+E1k8YhNBhOS9JJ+vpWmRYYJud5zZYqnfn4n7zjvNFPTGmMStbgcyn7Y2S0r5OJLwv/ZPwY3lCprKX9jO+v8WYR5aUxHMupBP1vu2ZPWY0IUdfY44qfzQZSI2XYoV6wJBElRdcDwwzF0h/+3UH11h8tttEzkr+SEKeqBKSyiwGU4MDzwSfckgEG+op6yHpo5ydZ5OHkFZiKQZPjKdQWkMbMyTrkirolNjFKTrRPLojtWA9et9jSPX2oS79auC6XqUEDI6dDUhAfdSBYm3pMCztJinycV6eqZavLDe2pksWgMwcpZ2zssFk+ZufFcFVBhm5Qo3avZ5MSmsWBGsJRoeh2j5nmkV9pP3NaY7xqODA4Y9OO4IxdR/lohYFBH22pKFm8ihDm9/aisqOQjWXqvdzOztOKCEw33h2wlApm3/1sHdJ/Xr+ukE2jhpSX7lVbFPHbPMR02Thaeonry5VpUIxXlEMAh988/pdTlLJZs8hEUIKqyv0LxJi8qVgrUto/VQUp+zEuxx80ihvKLVTb1gP4U2fUaA6nWlGKIegDBu7Bpvj30BiZC/KKive8QyMzk+cWX6BuKbm8NGeA/wDOm5LkT+bMnVdUOX6rihXrkDTSmNuKxL4rugGhQKcT+Q5Dgai0alN4mz59gYbtYGwTPYLEuc2lAvE";
    };
    "nixos-steamdeck-ed25519" = {
      hostNames = [
        "nixos-steamdeck"
        "nixos-steamdeck.local"
        "nixos-steamdeck.tail7d7a2.ts.net"
      ];
      publicKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHyW1CH1BEUBecd+WdVvF+jZpIu6nkCTy8ercdgp5ypY";
    };
    "nixos-laptop-ed25519" = {
      hostNames = [
        "nixos-laptop"
        "nixos-laptop.local"
        "nixos-laptop.tail7d7a2.ts.net"
      ];
      publicKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIANCGDMENQ9yb62giDjO+oJHn69eDPKpeQvKdkzusYIu";
    };
  };
}
