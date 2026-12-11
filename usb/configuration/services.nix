{ pkgs, lib, ... }:
{
  services = {
    userborn.enable = true;

    # Cap persistent journal size and lengthen sync interval to spare USB flash.
    journald.settings.Journal = {
      SystemMaxUse = "100M";
      SystemMaxFileSize = "16M";
      SyncIntervalSec = "5m";
      MaxRetentionSec = "2week";
    };

    # Off fleet-wide: avoids pulling espeak-ng/mbrola (~644 MB voice data).
    speechd.enable = lib.mkForce false;

    pipewire = {
      enable = true;
      alsa.enable = true;
      alsa.support32Bit = false;
      pulse.enable = true;
    };

    udisks2.enable = true;
    upower.enable = true;
    power-profiles-daemon.enable = true;
    gnome.gnome-keyring.enable = true;
    pcscd.enable = true;
    udev.packages = [ pkgs.yubikey-personalization ];

    tailscale = {
      enable = true;
      openFirewall = false;
      useRoutingFeatures = "client";
    };

    openssh = {
      enable = true;
      settings = {
        PasswordAuthentication = false;
        PermitRootLogin = "no";
        KbdInteractiveAuthentication = false;
      };
      # Tailnet-only: tailscale0 is in networking.firewall.trustedInterfaces.
      openFirewall = false;
    };
  };

  systemd.user.services.polkit-gnome-authentication-agent-1 = {
    description = "polkit-gnome-authentication-agent-1";
    wantedBy = [ "sway-session.target" ];
    after = [ "sway-session.target" ];
    serviceConfig = {
      Type = "simple";
      ExecStart = "${pkgs.polkit_gnome}/libexec/polkit-gnome-authentication-agent-1";
      Restart = "on-failure";
      RestartSec = 1;
      TimeoutStopSec = 10;
    };
  };
}
