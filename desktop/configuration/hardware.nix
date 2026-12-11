_:

{
  # Early KMS for AMD RDNA3 so modeset/firmware loads in stage 1.
  boot.initrd.kernelModules = [ "amdgpu" ];

  hardware = {
    amdgpu = {
      overdrive = {
        enable = true;
        ppfeaturemask = "0xffffffff";
      };
    };
    # hardware.fancontrol was carrying a full disabled pwmconfig dump; recover it
    # from git history if the nct6798 curves are ever wanted again.
  };
}
