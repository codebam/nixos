{ pkgs, ... }:
{
  programs = {
    nix-index = {
      enable = true;
    };
    uwsm = {
      enable = true;
      waylandCompositors = {
        sway = {
          prettyName = "Sway";
          comment = "Sway compositor managed by UWSM";
          binPath = "/run/current-system/sw/bin/sway";
        };
      };
    };
    fish = {
      enable = true;
    };
    # Paired with users.users.codebam.shell = pkgs.nushell.
    nushell = {
      enable = true;
    };
    nix-index-database.comma.enable = true;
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
    wireshark = {
      enable = true;
      usbmon.enable = true;
      package = pkgs.wireshark;
    };
    # This covers users without a home-manager gpg-agent (makano). codebam's
    # home-manager services.gpg-agent writes the same units into
    # ~/.config/systemd/user, which wins the user-unit search path -- so for
    # that user this block is shadowed. Change home/services.nix, not this,
    # when adjusting codebam's agent.
    gnupg.agent = {
      enable = true;
      enableSSHSupport = true;
      pinentryPackage = pkgs.pinentry-gnome3;
    };
    sway = {
      enable = true;
      package = pkgs.sway_git;
    };
    dconf.enable = true;
    # OpenSSH 10 aborts when an included client config file is owned by someone
    # other than root or the caller, and dsh's bwrap sandbox maps the host's
    # root to nobody. The only Include in the generated ssh_config is
    # systemd-ssh-proxy's snippet, a root-owned store file, so every ssh inside
    # any dsh session died before connecting -- GitHub pushes included. That
    # snippet only shortcuts `.host`, `unix/*` and `machine/*` to local systemd
    # VMs, none of which this fleet runs, so drop the include instead of a
    # feature anything here uses.
    ssh.systemd-ssh-proxy.enable = false;
  };

  # programs.nushell does not add itself to /etc/shells the way the fish
  # and bash modules do; without this the login shell configured in
  # modules/users/default.nix is not listed there.
  environment.shells = [ pkgs.nushell ];
}
