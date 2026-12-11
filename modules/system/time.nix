_: {
  time = {
    timeZone = "America/Toronto";
  };
  # Fleet-wide NTP servers (formerly desktop-only in desktop/configuration/services.nix).
  services.timesyncd.servers = [
    "time.cloudflare.com"
    "time.google.com"
  ];
}
