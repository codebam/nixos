{
  lib,
  stdenv,
  fetchurl,
  autoPatchelfHook,
  dpkg,
  wrapGAppsHook3,
  cairo,
  dbus,
  gdk-pixbuf,
  glib,
  glib-networking,
  gtk3,
  libsoup_3,
  libx11,
  webkitgtk_4_1,
}:

stdenv.mkDerivation {
  pname = "epic-games-launcher";
  version = "0.127.0+gc5cf008";

  # Pinned to the versioned CDN URL that
  # https://launcher-public-service-prod06.ol.epicgames.com/launcher/api/installer/download/EpicGamesLauncher-x86_64.deb
  # redirects to, so the fetch stays reproducible across upstream releases.
  src = fetchurl {
    url = "https://content-download-egs.distro.on.epicgames.com/Builds/EGLv2/0.127.0%2Bgc5cf008/Linux/EpicGamesLauncher-x86_64.deb";
    hash = "sha256-JwnWF6nRKBdjOgPq731xD/EGrSW4RhhoG3ybaa0D4EE=";
  };

  nativeBuildInputs = [
    autoPatchelfHook
    dpkg
    wrapGAppsHook3
  ];

  buildInputs = [
    cairo
    dbus
    gdk-pixbuf
    glib
    glib-networking
    gtk3
    libsoup_3
    libx11
    stdenv.cc.cc.lib
    webkitgtk_4_1
  ];

  unpackPhase = ''
    runHook preUnpack
    dpkg-deb -x "$src" .
    runHook postUnpack
  '';

  dontConfigure = true;
  dontBuild = true;

  installPhase = ''
    runHook preInstall

    mkdir -p "$out"
    cp -a usr/bin usr/lib usr/share "$out/"

    runHook postInstall
  '';

  # EpicGamesLauncher links against libEOSSDK-Linux-Shipping.so in
  # $out/lib/epic-games-launcher.
  preFixup = ''
    addAutoPatchelfSearchPath "$out/lib/epic-games-launcher"
  '';

  meta = {
    description = "Native Linux Epic Games Launcher";
    homepage = "https://store.epicgames.com/";
    license = lib.licenses.unfree;
    maintainers = [
      {
        name = "codebam";
        github = "codebam";
      }
    ];
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
    platforms = [ "x86_64-linux" ];
    mainProgram = "EpicGamesLauncher";
  };
}
