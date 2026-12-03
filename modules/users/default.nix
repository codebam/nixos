{ pkgs, ... }:
{
  imports = [ ./subids.nix ];

  users = {
    mutableUsers = false;
    users = {
      root = {
        hashedPassword = "$6$GKIRYDCTJO3SOTfb$nZuvpwjNYh./Sxc3WFB4.Y7rGx6XcmPYhYZ.bmDGExMkouIsKf.tYefX6LEhOGLMdlQ8.ipovClQ6U8ZtQNBm0";
      };
      codebam = {
        isNormalUser = true;
        # Pinned because config hardcodes /run/user/1000. Without this the uid
        # is only stable via preserved /var/lib/nixos, so a lost state file
        # would silently break those paths.
        uid = 1000;
        home = "/home/codebam";
        # Explicit because userborn ignores autoSubUidGidRange; see subids.nix.
        # Values match the range /var/lib/nixos/auto-subuid-map already recorded.
        subUidRanges = [
          {
            startUid = 100000;
            count = 65536;
          }
        ];
        subGidRanges = [
          {
            startGid = 100000;
            count = 65536;
          }
        ];
        description = "Sean Behan";
        extraGroups = [
          "wheel"
          "networkmanager"
          "audio"
          "video"
          "uinput"
          "wireshark"
          "pipewire"
          "gamemode"
        ];
        hashedPassword = "$6$TIP8YR83obmkq8T2$T3lYdPbPj9wysMznNlS5J0qHo2eyTr43aF/ZWSMWHdNRob4dkBB0s3KpBLUgYRTyPZxbb1ZgeqCrrx.DEEkQX1";
        packages = [ ];
        # home/shell-common.nix carries the nushell config; modules/programs/default.nix
        # enables the system program that a login shell expects.
        shell = pkgs.nushell;
        linger = true;
        openssh.authorizedKeys.keys = [
          "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAACAQCo4kxTz34eDK4j/Zazo7AjiUKrMQIFL/PFZ21ipqcjAUjcMK72c7/DL2OqKANJAkYsXD39+wFvjvzoHwBRJ3YciWRxulT+I0yIDwoOYWyWgYWAO/f2pUcPVjcwj4LQ6aoVeINkTqKYrXVbw9t8pJ8R34X7J46kgKW/G4rPKlC7ipAbS0O0dXt95p5SgKx5i4Cn5H/EAumuL3FxweSviPYW53FmXEtaZzkoUbAbBrh6vnWopNZVqBy7ZhS11ca3KVPNv3EEZ6mLQYsvIGhn163S5YLdJfDCXHJ+umFUAO1kqLxSeUqYHyJ5Iz29/64oaviM2ECPEros3gYVE2XR5GDhHU7oGqQ8wiho8KQS2nL/tIBi7eP6hwi0Ho5InXM8O0XhDfq+/WRNCJrEzakrtHygqO+DxM06QlOS1g74MHca+1ZGarY7l2+eKkuoddUPoMoGqRlRFrMH77IwXhYv616iUMz3cXLfbEOVlrZ7FDwJvql0k9ZeDzQMnz66chwHUydlY1waqenr6Qu48a2g9JfXSb0zB2fYBBlV+5wX1YCaZ8fHTi5QA5RK0bFT2EPXvuFdTHBppDbG5HVZI4dIZQ/urY2XVc8hZ6v90A0PW/zGYArG5r3kntWb7e58C2cwY/19y0s/aZu01tepZsBLHsK/ZrpTzgrcwaunaP0Sxl+lwQ== cardno:9_082_676" # yubikey-5c
          "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABAQDCNeFVxzMGKcckiXZBmDkLsB8yE7zmT88V5GgjJpkkEYnyk7lvJb+zRWYbAW0k5j+Tf1iNWIUy5EFCm5wfqq57PwhaR8TlMmClQQaRUDWotmqkYVKRiFjFIklUMAcmWVjhxqWtJdo8iBX7+S2i74z4ivku6xI+ifQ8Xr5OoNONYJvVa/nfakCWjFLQ51+RnXNEcEV76v/dfG482uvhqubZgjgfYfuWHSUZC65D6LstTrEa/DtAUc/47unFAMm5U9L4C33m7RKS/JllXW47cT0KJBUywYcc6+euzPdQhAVGj8fUKxjRHWIYcuhTSjrDYVgXwasjnHKOmRxlyClSFTD7 cardno:15_606_805" # yubikey-5c-nfc
          "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIL7yDL3drFmgNAFIaTgoamlGaTBiKdm+eIK8q3JJTpKh codebam@nixos-steamdeck" # nixos-steamdeck
          "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIKnwv9Ifx6b82N/oRMCAKYi0vWCDyue9Mkf2Fh8lLidm codebam@nixos-laptop" # nixos-laptop
          "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEkBfTf9i6kG6P+HGWN3ghszdxQYmXzxllIlxPkwuyCo codebam@nixos-desktop" # nixos-desktop
          "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIC0JDzoEnVeIEBRwa9OsATFe+X/fRPUZ4MCMwQKTiceR u0_a207@localhost" # termux
          "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIJzLbcPx56ylMDP9XT9J25kw4kDPxu/zBzI9G4lL9Bxs droid@debian" # android-linux-terminal
          "ssh-mldsa44-ed25519 AAAAE3NzaC1tbGRzYTQ0LWVkMjU1MTkAAAVAxakdObinBwa8CahWHqUXMBORNGGLvpMsNxJUMshTfVe1J3tnIglD8VyyIMTwJdub45bsn2sNQJxBUgzYoGYcf8kwtGUAYPXCYH6ouXYNeMpcOVr3Azx2b2iGK+VUpbUys17rwbNR0YzCJzA89RUdKm2XxWTWgkP1ZUMNgZU41MbFH2SJcRmrMjY6U1frkPm9Cm+1LiZGUxSTkCXttMLBscBIH+MrXHJpKwwDCw0lRMe9v4TcaCIx8hMZV3bbFXdVV4BoD9ASEmSPDJs+bgNTwDfIgSqPXePM9zZIhfINJiJMvMs6368e7S2ECs/RYPdik8+rowJ7DyE//v29VNP85rEEAI47wYwd+Y3rZEhr8D3gwMQ4WTR2UQni7KaGtNqDGdFex+tcKZ4NpFxjUkVYQjodJwehIQJfarXbQ+U6iSxwNiV/z4KrybbJBRVSGSKnWnCWD5/oOMPxB2As4fYLDa5r2vK+VzDw4HM5fh6ofQr+hC1C+u5VoQZOdEDXlnPG3s9xo19UmDYtK3vemfmBRDNuO29EvymHNcWPOFcVbS3HyEnut/p9+uvD9tJMqJsM0Pfe38wPCyocWhWZUVxgoRwXoLmEwt9dmR2NoEOmXHu0cr0Xuv3379tia+4F5ovhghv8tif0L/3J2U7z6+d3zieV3Xckicsf4i2nVlypfp0DV6pdQ42CQbqGNIVlCf5+83GSGzwcbvcCuQrTh9wylAHhQ/ktCb7866ZHaZV0GpA9zJQgp84+0Q2BPwa6U/P8ixOUAkThSNCUmTfQz8m6t5EAD/NlWtI4cM8CR77XZIxv600/HVmn788lfABhqgps4/VThXx1LT7rzvyFIzuZscFbeGp2Nxk81XyeB3ZODEC2/C7Sqf0m3Qd/ASAOmx+PoJXJZnTJ+eSxn43hGTgPKHqFrnGzhxM3DTIWodm3cx7APOR8w2dbQi+PcW55Kcvwl4duPx9eBd6li7YJGWGsqzkHF3ab2r4nzL/29aSiwH5E7QWS/lI95cxryTfpi33NtzmB6k452DSUtEY+zcXQ65DVjf84D9YiAxtnwsv/lO0YnMrOa6iIRZkbR8jXHqQC1yRlSC5pgdLSHbLv/zSrW7CJwi6MRb/o2YyZkqZTLbx9hPYpMf6OBLgjY8U7Fh61D8fXcgPX543WDhEu4dE2//EZrsGY3VwSaG4MbEo9v/PN1vYrWCF8ozMghV8MgrLdkz8N2Drs9odeNry68KTtq8dbVc7lpmkiJvzfc7OOVe3suKBKZrIcEH+StLBziKrTCQQRr6qANRTjzbdOVOSJiDKZjN/q5WN6szVmdBo5ix5cv7OhSfnECsKzx86G0Tgbcva1fPuI28MicUHyACaTAtMT10riVUJ51G59Nug5NLk0VlHSQRscySD+Mgw904aNsivy9ocnOs88cyhx+s0owYmBMceWLkp3WynaXnaR/Taf8bo/gz6+IARRA4nZPz2bhIRdXZad5p/yWImebVqiLYBHAsjDm6+3V6Y8qJa04WW+fPXpJZ9KFoq7B6twiXN90C7awq91yyGN+QOrBpqK2eyH/I6hxxAMWcWLhgg5jlXl/3EJDK3uBmo6qdnJy839W/10jOx/w42KwIVXldKCnh6cP+QQXdEEgl4BU1+tb86/bV4WUjKOc5rFAsmuDiqkvMBwNFlCd2Mo7Rk8YA5jQmrxHQDWNx+DRHbGHqtQSv9neQiKmvdBB5oUZBaj+/fbnRrYl4wkb1eVD6MfHPWIYJByCjFhFJNMfe+5B+rVh4jpg3axSCin7FziRKKPP2pF codebam@nixos-desktop" # nixos-desktop
          "ssh-mldsa44-ed25519 AAAAE3NzaC1tbGRzYTQ0LWVkMjU1MTkAAAVAaaGHUtkXgu6xGDJpYB0IW9L1R52CU10uuIKoN1eiAmDjDey6KGgNCgXyk5EMvNyfJTqDeLClNY7h9VxrCNexxRZf54Jy0ka5P90HfxuLdc5IsGllF33S4rswSg+DOerdxoZ+c5FxhaPFef1RzGLUT6jAWi8TvkrYwKTihhUqyisY7kWDQqBXg4j3sARDEu59sddQiGctg9sF+oGLha8AjpQ3ngFtwgWBtpkPqGevJyGTU/4kUwoKpffssVwHJMoanxloYKR/RbR6YBQrxUwbw2gL9CRrzNzxHMVv5rxTzSqikXjK3drGdnhvuwcTn596tcz+iX5ldg8/b/tgBW64OPvI8QbikmKou4+HBHvymrFibTf1VMlZGn0lq7secYB7ReUWkOaAdzJlD3fQkoQXISO1JKzHkmPCI/sCRCj+83/oXgN2XKT4LPOiiiXfFPVldl9ZNIfraCL37nQdw/AXkYHgwcDzqUvidtrqx7gsTy5y/QA+wGpgW7wK3kQPlJ1jjspZMCNOwL+Nyg+PPjehAq4f6PeGPvQy8N8ZlClG8paVbUNClTSclRpRlKGaxHp5e49KXRiY36iJIN4HIp/licBGgQ3MJ8ndjq4sfzAkCPELxaTByXQ1/7/n/TyrqXLnspAVlzHHAJbHC/TdSR/vBUbNKsn12x2dQL9LBt1rfSYxRYiOWMT5zyUPrwNGxgu4YS/PI/qMKXtrD7oZ2D9Ulc22uZqPKrz/koPS+Z05+YXaw+T5+zmKDPDha6W+WRAvj9Tzw4QYZXzvhYViIWwJ3ixD3PFvG+zYfCn/BV0mPsK6ExskPt0Ku1pAZCMdD5Hh3P1Jl49Q4C69LJImaAh/48e2htxNxOb/zsY6Z55faUbYKok1xHBAVRLCkj5hUfssRqvSgpE4e36EZqGO8JS1mm2qJv7vahFxPQnLkl6jq43ZXV+FGPUp5v1G+HLVXAoAbd+P5NgIJyYhJIWhs4mKOBaRtRNFtIMgOyrrytwk/v3Jf/dM2LAZk3fUg2fNIbymeBbnVOWfQWBsDbPIFE6cw7OlWQ66bKQZ41NTRIr1MAvKCvzbJUPhJApckBU1lLb6wdePJQcM+Nd5aYKN5cT4X5rK5NCibVjDxrfqNaEgC5iK9eLxKB15AoxqHQTnFn8feWwBIu7bAzANtot1QxYm2mKDxTCUIBGAAGINw4lWQPFrDTEs/pAlDgzl56ARExOumBHrnrNpqF96Vx4IHttfCSSvU4uvhiAzPr5SbNXUDaKS+eLa36PBi86wtxjJm92qe7OevCdONMgEy4bMifKRuipEYZr1OCe4guc0fPAsGOBGitd/Seo4YqdmKv/dJTXp8TA03qvCcP4yFYrrC7B1DcVKcOoEkrEHc18MMvSr2nTqYMK+wOvFW2gBWKnttZLZVwsUM1eRPnGQlmxlxXp6TCaCXgCOd7b60bk3rHrGDdwncpVLbyOWRnsliXPL9vna4T/9h7bgU8wyS+3K+ttm5G5UwQ+6VEjrO4fHp/rZ8H2drUB/JCscRGB0WnXIeU3LrKZ43r3FB+sw4APjUsDV0W2I/1QsXN3MvRU93FyTftTZkbLsYPP7ZY/iPDU5e/Fb+7btGIYpYuj5tcOJokKbZLVFzn501PA0VTi4cytFZcwkAkGRlMWyQtTcA34ljrR1Jhoemq3ia+Vnx8WP3R6Q8LgW221QijK9MHKI0zDiO6S6pw9r2vCcvZT1KtI+SwCrjevgvT3VG08LLBw5TfjhLExOPpCHhtB6FFK1G2XWnLTkfF1GAKYRczgkwTLy+GzF codebam@nixos-steamdeck" # nixos-steamdeck
          "ssh-mldsa44-ed25519 AAAAE3NzaC1tbGRzYTQ0LWVkMjU1MTkAAAVADzrHnItwgbGDQhHAAy+0MCSuR1lOdDZ5Z7LB/bjeIkGDrg8XZyldOw7c5zbtU7Bgt3ALgnVxHqNKjkmpKDsq94rlzo9jIlSQMTawjCB7baeyIRLm2os7NxMyEkC/I8sYdEWh3cK2C5pIY2DBCZ02c+IfFC5qoc8JVnPfWKUF3envkULXP0PcaW6C5e6WqZyozKD3vx65rv66PX/HM8kFf5WmOhyOhny+lODi2N9Z5ECKsNzW0vdhzM6sNLJ6bgzOJZt7mcRqAxX1I395J8Mg7bWeJYbVt3MYzlv2umfW1Os3fcW2irTiMRN4aJViiaL/Qwus/S2cJFJSeNyOv5VJB1kW6E4i7DySS+/VHobi9eIp13nJDMsQjmJAdhUB0abwz4HzLgVD2thI4f4VbQ0CbGlUwSnatnXOoyDzXoleccWtcaLHHQ8wxamVcoiKVuvVeVA60OMyCtHILcoCxtNjNUBI2K+Qor3Ty/jbu6LPYvsbkhg4HGfSOYMdndUDl9oCOjJVb8/ieMRJBGFFgrcWQaONAzSoWZ1l+grHzKWYxEAcGI7fxqbc17ILOgFI917zkzvgtlVAW1OQyvRNxHH7j1vZG+vNQuReUsvIOcKM/fZLLHosIej/Juqod0vOR/rIuGWEt94rVdi9RaqPTPW0L6lN6AtJo3w2G01kjxRy7T2AJVFur9JX00+51+t7C3DlBxG6jyE6nOoGRvB4yGzmsI7Torjt32YX9ibrMg6PKJOzJkHmaC0mEwgVxR8uq6wGlw7/qZr7b4lSib3KBnDbpNVpPfqEVieQxbQr0VcdQhR4H2nCpfTV53SaygNUFuvd8Xn1oTPHKaQBrKC33/sE8a2LvcxyBb25HeEqgQaUgkUHcWw+DxKsQeiB/vK+Q6+d1lu1LOQ1LHogiFhwkBT2Hild9VYlxe2ZfqrZ1+xh278x1mzWyfm1LUtLE4kc2XFMfdpkrquzrX7IFTNnnbB7yESRA1h7TacnvbVTLuRuerBq4PTOdJM7v2grQAXeuM/LsmPjGFLggB1CqQiudHBYn+GZEkAWAVFkIWXEuLyQ4STLGxzcd2EQwXZGMdiIBr8kk7nwEwThQftb60PzGrqBIVKWhcVLWA5E3a0fdiD1p7+k6dwXtGGfBhqpx7DbmNFhnR962zxDlHGuTa88UGlQBelfs0FbqA8VbWnIUSfblmplOhwNz7ujlSh0kKuF4pwL8EvATovoBYzon3QDZ10ROjdoaFLZ58JjpyXjM+1ZpnFyFtMLaj1P/nw6zwv2T+tDpcVkcpC8mNQWWb60i+Hfw6mGE4K1Ld3UsVg6tYQwLlBfNr+Tus/4JDEwTpZJN79a9G5/2+DyZ62vEiYH5otG2O5faETfwFgY5LqYlLah+sw4SMDCa0wPEabgdP2GGqm1aXlPT8cIO9vz2x9EOmKjoA/tIdBTkrcA3leCx+bMfyj0H9Hz58p9VWMy8mK5CyDTb++dmwzz0Fj5Bxkpjn8evpLsXEBgPuxfkH4guD9I04OvizEGgnz3YEeHq2/s3VaZfuRNVMJh0PDeiJJhr+m9mQR9s2onlvg67dMXHnUP9xkAOM6mk5UZDjyfG2F96injDiQP7mcN2IriXxzqf1JG0NdvWft811vN9Z38YkuT81S79gKTiCfVBJmdef/uPx+iiQsng8oxylvt72WMbD2a3bdfemx2z4jMNbZV5gEBwwLvvbGZZdJkkKY+Su/GWW9pUaTkNnTFfLnDMS+vl5/NnX7bA4op9vkfmCt7TVVCn3lKi0Ijxste4FlYQ4Msy6hx codebam@nixos-server" # nixos-server
          "ssh-mldsa44-ed25519 AAAAE3NzaC1tbGRzYTQ0LWVkMjU1MTkAAAVA6j8AF/Z6qBJO714eyMf/n/bxGrTIOhLa5v3587B+jBqul2d48+fdK9ieLPsoV3oKN0tNV44DMozJqfTTJBV7rm69c6ul+HLenFftfKMZqnoni0pHjrJtjVnCRv5A/pEcrUbJWeCpFd/hG4dIOdkFtAFyF8avw0etha7mxjrkfHsgdkSB3GYdjPmHnWvb0YNIFo+pS7XHPqjMRlWGlbir5/ot3MA8IMQS3SSj6wNg4ShWBEoWQuSvFWQwrBLsdUObGdpUbn46wYicqwiiEzWv5ZswmQemfXMKQ0CFBuwxu8BkpDlYN2EAYTVAhTLbjP1Aot4/GrcJSMdinKxG8GIrsn/xsZqLgqXHJfC4m4LqQPGueY89lgnfBRvXmm5h2s3n0Lo0fKmxBcWH5pSAOAE2XxNjjJ8v/w4s0YMVoX6Q2wwGXA7PDdhtqgFal6786hTZieoNwypXQs1S9scog7ZFq6m0lbeSn1AG2y6cyxcUYJEQQbIs3rsI2aqs41KHettg/B9x02gPE13tLtPJzbF4Gzdtm19tnhrmozECTrzaG6bM/UCGMLqu9dUDFu5rTgW/jy64m/Jql+cusETDCB65yFc0QJLcwmimg8FXshUvxeANBMe1FG6eGbJvSqxpxt4t/QrSLZmjQnupns2LHn/WCOVLhIcVaIj1gknpKEkmUtQBBytz4J9MRhxlNAPtd+BTe0rw0zdp3XNSUqznIbSSX4Na0UjLr77vDtWLm2P2NJZvGuEea73V87P6JeyLM6pNQtCk81i9dH8Mmp6ZKo2YwJeKbwZH/ioDl75++q/Egcdrag30xF+c7IvRBQ9BJXzeIcaNkNmYWu610sQj+14Y9X+ro2EH4AUkJkYyo2OyEgokWJ7GptnTVGRADJJ5/ccbdPkLe/AhltLDx4/EIEvbse6VVUrTDtYXnP8s/HuN6ZUk3zfX8lSYVbS6KCh9/KlCHAtjbV6MDORhgNl8Lvz9rwvC6TWrrD5HbiRlyHyYTd8iPSKvTq8H6tHf6Zj9AI05j2ZGwre5B2QKDHADd0VqTaRcedTuUfBRpQDP4ItqmzKudGm9nVYF5YuEkYRFxVLdvmG5gFPkHKqXTB/q+2Fb6KvfDt+OMIKJ9Te5LSvkoQa1/RRkC80Z+A1dBqa9uyB7CJ6kpqwY4FRlN76daKdFwYQCud47rmc1+M+xJ3OWEF4E0woJtWZSIAnQh9twfCIKh/Vovid4tYfaonCV+G2cIzKXhZBG6pjsu2uNnaQdskIZigspsw1Rexa149yUZTWII9ogtaCVyZJ373SE9adlcwoUsDkzKZhs3IET+UoNYiubGUWHiP6/1VLNUbA673vYyrs2Ak8RAWOsdGAbYrpi2aeQvE/FibmSkzJ1pWwmoUuJkqNYyQODxfebTU6FyOJDUoRhxjTGe7Ookdn5rSJOrqHljBIv5HkRvExrrqZcCgG32t2vH1jwjJET/nu1T4TYXXO4j8vKSVgOz0yOraZw70v3Gi/CZi98MwY+u3f/blyw/irpiospp806ZNHflWrmUMMnmR6bC109NWnrlfM3mfuz1FEngk6Lpk/Jt8GOigJ1g6Y/d02e0hNMW2Sq9FsnO8fRpYGJak1ScIbqPGLDRCQ1x6kA+6IShDCSR9LOkwuO9I1B/3740yxDYvecnnV942mH9aDgFEga7L1qAHTQpNmS05i8Exo4ua2yY7uvBOGLaXShaJbo/36cS7A/NcmxZMyNs8D0Q49Z9nLSjOFFycXU/PkrXvS2p6xP5PSAH1gsgBg2J3KKvAVweggeEVN+ u0_a242@localhost" # termux
        ];
      };
    };
  };
}
