_: {
  hardware = {
    # Keep Bluetooth radio off at boot on battery; enable on demand.
    bluetooth.powerOnBoot = false;
    # Laptop excludes Steam (modules/default.nix), so skip the ~1 GiB 32-bit
    # multilib Mesa/ALSA closure.
    graphics.enable32Bit = false;
  };

  # The desktop pins cpuFreqGovernor = "performance"; the laptop deliberately
  # does not. power-profiles-daemon is used rather than TLP because the two
  # conflict, and ppd needs no per-machine tuning.
  services = {
    power-profiles-daemon.enable = true;
    upower.enable = true;
    thermald.enable = true;
    pipewire.alsa.support32Bit = false;
  };

  powerManagement = {
    enable = true;
    # powertop.enable deliberately omitted: its boot-time auto-tune conflicts
    # with power-profiles-daemon's runtime profile/EPP management.
  };
}
