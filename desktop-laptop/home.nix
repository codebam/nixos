{ lib, pkgs, ... }:
let
  shureMv6MuteSync = pkgs.writeShellApplication {
    name = "shure-mv6-mute-sync";
    runtimeInputs = [
      pkgs.python3
      pkgs.pipewire
      pkgs.wireplumber
    ];
    text = ''
      exec python3 ${./shure-mv6-mute-sync.py}
    '';
  };
in
{
  programs = {
    obs-studio = {
      enable = true;
      plugins = with pkgs.obs-studio-plugins; [
        # NVIDIA Broadcast is RTX-only; this plugin gives the AMD desktop and
        # the laptop the same AI segmentation without a green screen.
        obs-backgroundremoval
        obs-vaapi
        obs-pipewire-audio-capture
      ];
    };
  };

  systemd.user.services.shure-mv6-mute-sync = {
    Unit = {
      Description = "Bidirectional HID Telephony <-> PipeWire mute sync for Shure MV6";
      After = [
        "pipewire.service"
        "wireplumber.service"
      ];
      Wants = [
        "pipewire.service"
        "wireplumber.service"
      ];
    };
    Service = {
      ExecStart = lib.getExe shureMv6MuteSync;
      Restart = "on-failure";
      RestartSec = 2;
    };
    Install = {
      WantedBy = [ "default.target" ];
    };
  };
}
