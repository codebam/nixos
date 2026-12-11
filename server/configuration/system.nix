{ lib, ... }:
{
  system.stateVersion = "26.05";

  # Trim desktop/docs bloat from the server image.
  documentation.enable = false;

  # Headless VPS overrides of modules/system/sysctl.nix: fq pairs with bbr at
  # lower CPU overhead than cake, and magic SysRq is unnecessary without a local
  # interactive console.
  boot.kernel.sysctl = {
    "net.core.default_qdisc" = lib.mkForce "fq";
    "kernel.sysrq" = lib.mkForce 0;
  };
  environment.defaultPackages = lib.mkForce [ ];
  hardware.graphics.enable = false;
  services.speechd.enable = lib.mkForce false;
  xdg.sounds.enable = false;
}
