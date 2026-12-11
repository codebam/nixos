{ lib, ... }:
{
  hardware = {
    bluetooth = {
      enable = true;
      powerOnBoot = lib.mkDefault true;
    };
    uinput.enable = true;
    graphics = {
      enable = true;
      enable32Bit = lib.mkDefault true;
    };
    keyboard.qmk.enable = true;
    enableRedistributableFirmware = true;
  };
}
