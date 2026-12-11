_: {
  hardware = {
    # Redistributable Wi-Fi and GPU firmware so the stick works on arbitrary
    # Intel/AMD/Realtek/MediaTek laptops and desktops.
    enableRedistributableFirmware = true;
    cpu = {
      intel.updateMicrocode = true;
      amd.updateMicrocode = true;
    };
    graphics = {
      enable = true;
      # 64-bit only: saves ~1 GiB of multilib Mesa/LLVM closure in 32 GiB.
      enable32Bit = false;
    };
    bluetooth = {
      enable = true;
      powerOnBoot = false;
    };
    uinput.enable = true;
  };
}
