{ pkgs, inputs, ... }:
{
  imports = [ inputs.viewport.nixosModules.default ];

  programs = {
    viewport = {
      enable = true;
      userConfig = true;
      # Share one FOSS Blink binary between Viewport's shell and the browser so
      # the 32 GiB USB does not carry two separate Chromium closures.
      chromiumBinary = "${pkgs.ungoogled-chromium}/bin/chromium";
    };
    sway = {
      enable = true;
      wrapperFeatures.gtk = true;
    };
    uwsm = {
      enable = true;
      waylandCompositors.sway = {
        prettyName = "Sway";
        comment = "Sway compositor managed by UWSM";
        binPath = "/run/current-system/sw/bin/sway";
      };
    };
    nushell.enable = true;
    fish.enable = true;
    dconf.enable = true;
    nix-index.enable = true;
    nix-index-database.comma.enable = true;
    ssh.systemd-ssh-proxy.enable = false;
  };

  # Lean font set matching Stylix/Waybar/Viewport without multi-hundred-MB CJK packs.
  fonts = {
    fontDir.enable = true;
    packages = with pkgs; [
      font-awesome
      nerd-fonts.jetbrains-mono
      noto-fonts
      noto-fonts-color-emoji
    ];
  };

  environment = {
    shells = [ pkgs.nushell ];

    systemPackages = with pkgs; [
      # Disk, filesystem, and hardware rescue tools
      btrfs-progs
      cryptsetup
      ddrescue
      dmidecode
      dosfstools
      e2fsprogs
      efibootmgr
      exfatprogs
      gparted
      gptfdisk
      hdparm
      lshw
      ntfs3g
      nvme-cli
      parted
      pciutils
      smartmontools
      testdisk
      usbutils

      # Networking and diagnostics
      curl
      dig
      ethtool
      iperf3
      nmap
      rsync
      tcpdump
      wget
      wireguard-tools

      # Core system, archive, crypto, and Wayland utilities
      _7zz
      age
      age-plugin-yubikey
      brightnessctl
      btop
      git
      helix
      htop
      libnotify
      lsof
      nix-output-monitor
      nushell
      pavucontrol
      playerctl
      polkit_gnome
      sops
      ssh-to-age
      strace
      unzip
      wl-clipboard
      wlr-randr
      xdg-utils
      yubikey-manager
      zip
    ];
  };
}
