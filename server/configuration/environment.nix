{ pkgs, ... }:
{
  programs = {
    nix-index.enable = true;
    nix-index-database.comma.enable = true;
    fish.enable = true;
    nushell.enable = true;
    nix-ld.enable = true;
    # OpenSSH 10 aborts when an included client config file is owned by someone
    # other than root or the caller, which breaks ssh inside dsh's bwrap
    # sandbox (see modules/programs/default.nix).
    ssh.systemd-ssh-proxy.enable = false;
  };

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
