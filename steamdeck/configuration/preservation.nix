_:
let
  # KConfig saves atomically via temp file + rename, which fails with EBUSY on
  # file bind mounts. Symlink into /persistent so atomic renames succeed.
  kdeFile = file: {
    inherit file;
    how = "symlink";
    createLinkTarget = true;
  };
in
{
  preservation = {
    preserveAt."/persistent" = {
      users = {
        codebam = {
          files = map kdeFile [
            ".config/kdeglobals"
            ".config/plasma-org.kde.plasma.desktop-appletsrc"
            ".config/plasmashellrc"
            ".config/plasma-localerc"
            ".config/kwinrc"
            ".config/kwinrulesrc"
            ".config/kglobalshortcutsrc"
            ".config/kscreenlockerrc"
            ".config/ksmserverrc"
            ".config/ksplashrc"
            ".config/krunnerrc"
            ".config/kactivitymanagerdrc"
            ".config/powerdevilrc"
            ".config/kded6rc"
            ".config/baloofilerc"
            ".config/kaccessrc"
            ".config/kcminputrc"
            ".config/kxkbrc"
            ".config/plasmanotifyrc"
            ".config/klipperrc"
          ];
          directories = [
            ".cache/moonlight"
            ".config/Moonlight Game Streaming Project"
            ".config/kdeconnect"
            ".config/rpcs3"
            ".config/Ryujinx"
            ".config/plasma-workspace"
            ".config/autostart"
            ".local/share/plasma"
            ".local/share/kwin"
            ".local/share/aurorae"
            ".local/share/color-schemes"
            ".local/share/wallpapers"
            ".local/share/kactivitymanagerd"
            ".local/share/kscreen"
            ".local/share/konsole"
            "bench"
          ];
        };
      };
    };
  };
}
