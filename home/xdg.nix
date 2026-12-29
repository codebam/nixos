{
  config,
  lib,
  pkgs,
  osConfig,
  ...
}:

let
  # Helium is installed only where the host carries it in
  # environment.systemPackages (currently nixos-desktop,
  # desktop/configuration/programs.nix). The other hosts keep chromium as
  # their default browser, so the mime handler never names a .desktop that is
  # not installed.
  defaultBrowser =
    if
      builtins.any (
        p: builtins.isAttrs p && (p.pname or null) == "helium"
      ) osConfig.environment.systemPackages
    then
      "helium.desktop"
    else
      "chromium.desktop";

  # xdg-open hands the handler a file:// URI with percent-escapes, not a path.
  # Decoding is `%XX` -> `\xXX` fed through printf %b; '+' is left alone, it is
  # only a space in query strings.
  #
  # The cd is not a stylistic choice: rio 0.5.10 accepts --working-dir and then
  # starts the shell in $HOME anyway. Inherited cwd it does honour.
  openFolder = pkgs.writeShellScript "term-open-folder" ''
    target=''${1:-$HOME}
    case "$target" in
      file://*)
        target=$(printf '%b' "$(printf '%s' "''${target#file://}" | sed 's/%/\\x/g')")
        ;;
    esac
    cd "$target" || cd "$HOME" || exit 1
    exec ${lib.getExe config.defaultTerminal}
  '';
in
{
  xdg = {
    enable = true;
    # gh replaces the symlink with a real file whenever it writes config.yml,
    # which otherwise aborts the next activation. See programs.gh in programs.nix.
    configFile."gh/config.yml".force = true;
    desktopEntries.term-folder = {
      name = "Open Folder in Terminal";
      genericName = "Terminal";
      exec = "${openFolder} %u";
      icon = "utilities-terminal";
      type = "Application";
      mimeType = [ "inode/directory" ];
      # A handler, not something to launch from a menu with no folder to open.
      noDisplay = true;
    };
    mimeApps = {
      enable = true;
      # Helium is the default browser where it is installed (helium.desktop,
      # pkgs/helium.nix); every other host keeps chromium.desktop. Naming a
      # non-existent .desktop here fails silently -- xdg-mime falls through to
      # the generic handler list, where another installed browser claiming
      # http/https/text/html wins.
      defaultApplications = {
        "text/html" = defaultBrowser;
        "x-scheme-handler/http" = defaultBrowser;
        "x-scheme-handler/https" = defaultBrowser;
        "x-scheme-handler/about" = defaultBrowser;
        "inode/directory" = "term-folder.desktop";
      };
    };
  };
}
