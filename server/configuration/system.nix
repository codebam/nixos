{ lib, ... }:
{
  system.stateVersion = "26.05";

  # Trim desktop/docs bloat from the server image.
  documentation.nixos.enable = false;
  environment.defaultPackages = lib.mkForce [ ];
  hardware.graphics.enable = false;
  services.speechd.enable = lib.mkForce false;
  xdg.sounds.enable = false;
}
