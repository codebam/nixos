{
  lib,
  stdenv,
  fetchurl,
  autoPatchelfHook,
  dpkg,
  wrapGAppsHook3,
  steam,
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

let
  unwrapped = stdenv.mkDerivation {
    pname = "epic-games-launcher-unwrapped";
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
  };
in
# EGLv2 downloads GE-Proton and runs it directly without pressure-vessel.
# Outside an FHS environment with 32/64-bit gnutls, p11-kit, and CA certs,
# Wine's TLS/Schannel stack fails and Easy Anti-Cheat aborts with Curl Code 35.
steam.buildRuntimeEnv {
  pname = "epic-games-launcher";
  inherit (unwrapped) version meta;

  runScript = "EpicGamesLauncher";

  extraPkgs =
    pkgs: with pkgs; [
      unwrapped
      cabextract
      cacert
      curl
      gnutar
      python3
      unzip
    ];

  extraLibraries =
    pkgs: with pkgs; [
      alsa-lib
      curl
      dbus
      fontconfig
      freetype
      gnutls
      gst_all_1.gst-plugins-bad
      gst_all_1.gst-plugins-base
      gst_all_1.gst-plugins-good
      gst_all_1.gst-plugins-ugly
      gst_all_1.gstreamer
      hidapi
      libpulseaudio
      libusb1
      libx11
      libxcomposite
      libxcursor
      libxdamage
      libxext
      libxfixes
      libxi
      libxinerama
      libxkbcommon
      libxrandr
      libxrender
      nspr
      nss
      openal
      openssl
      p11-kit
      pipewire
      SDL2
      wayland
      zlib
      zstd
    ];

  extraEnv = {
    SSL_CERT_FILE = "/etc/ssl/certs/ca-certificates.crt";
    NIX_SSL_CERT_FILE = "/etc/ssl/certs/ca-certificates.crt";
    CURL_CA_BUNDLE = "/etc/ssl/certs/ca-certificates.crt";
  };

  privateTmp = false;

  extraInstallCommands = ''
    ln -s "$out/bin/epic-games-launcher" "$out/bin/EpicGamesLauncher"
    mkdir -p "$out/share"
    ln -s "${unwrapped}/share/applications" "$out/share/applications"
    ln -s "${unwrapped}/share/icons" "$out/share/icons"
  '';
}
