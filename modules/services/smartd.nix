{ pkgs, ... }:
{
  services.smartd = {
    enable = true;
    autodetect = true;
    # smartd's default notification path is mail, which isn't configured here.
    # Broadcast failures via wall(1) to logged-in terminals (no mail configured).
    notifications.wall.enable = true;
  };

  environment.systemPackages = [ pkgs.smartmontools ];
}
