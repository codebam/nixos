{ pkgs, ... }:
{
  programs = {
    nix-index.enable = true;
    nix-index-database.comma.enable = true;
    fish.enable = true;
    nushell.enable = true;
    nix-ld = {
      enable = true;
      # Runtime libraries for Hermes PM's prebuilt binaries (cua-driver links
      # X11/xkb; standalone Python wheels link libstdc++).
      libraries = with pkgs; [
        libx11
        libxi
        libxkbcommon
        stdenv.cc.cc.lib
      ];
    };
    # Hermes Bot Desktop (home/hermes.nix) runs a headless Xfce screen under
    # Xvnc + dbus-run-session; register xfconf's D-Bus service and SVG icon
    # loader so GTK3/Xfce components activate and render icons cleanly.
    xfconf.enable = true;
    gdk-pixbuf.modulePackages = [ pkgs.librsvg ];
    # OpenSSH 10 aborts when an included client config file is owned by someone
    # other than root or the caller, which breaks ssh inside dsh's bwrap
    # sandbox (see modules/programs/default.nix).
    ssh.systemd-ssh-proxy.enable = false;
  };

  # System-wide DejaVu fonts for Hermes Bot Desktop (launcher.sh sets a
  # per-profile XDG_CONFIG_HOME and configures DejaVu Sans / DejaVu Sans Mono).
  fonts.packages = [ pkgs.dejavu_fonts ];

  environment = {
    shells = [ pkgs.nushell ];

    systemPackages = with pkgs; [
      bubblewrap
      curl
      dig
      file
      # Headless SSH clients running Ghostty export TERM=xterm-ghostty; ship
      # only the 4.7 KB terminfo output (zero GUI deps) so tmux/hx/ncurses work.
      ghostty.terminfo
      git
      nix-output-monitor
      nushell
      rclone
      rsync
      htop
      btop
      iotop
      strace
      lsof
      unzip
      zip
      _7zz
      sops
      ssh-to-age
      age
      tmux
    ];
  };
}
