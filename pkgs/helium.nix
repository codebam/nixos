# Helium: private web browser based on Chromium and ungoogled-chromium
# (github:imputnet/helium-linux). Upstream publishes no Nix packaging and no
# from-source build path outside its own CI, so this packages the official
# Debian package -- the same artifact `apt install helium-bin` installs: a
# version-addressed .deb fetched with fetchurl, unpacked by dpkg, and made
# runnable on NixOS by patching the interpreter and rpath of its ELF binaries.
#
# The deb keeps everything under /opt/helium: the browser binary, its bundled
# libEGL/libGLESv2/libvulkan/libvk_swiftshader, resources, locales, and the
# upstream `helium-wrapper`. `$out/bin/helium` replaces that wrapper (same
# bundled-library path, plus the dlopen library path the nixpkgs Chromium
# wrapper provides and the NixOS_OZONE_WL Wayland flags); the bundled
# libvulkan.so.1 is swapped for nixpkgs' loader so ANGLE finds the host's
# Vulkan ICDs under /run/opengl-driver.
#
# Profile state lives in ~/.config/net.imput.helium and is preserved across
# root wipes by desktop/configuration/preservation.nix. This package has no
# self-updater: bumping `version` and the two hashes is the update path.
{
  lib,
  stdenv,
  fetchurl,
  buildPackages,
  dpkg,
  alsa-lib,
  at-spi2-atk,
  at-spi2-core,
  atk,
  cairo,
  cups,
  dbus,
  expat,
  fontconfig,
  freetype,
  gdk-pixbuf,
  glib,
  adwaita-icon-theme,
  gsettings-desktop-schemas,
  gtk3,
  gtk4,
  libdrm,
  libGL,
  libgbm,
  libkrb5,
  libpulseaudio,
  libva,
  libx11,
  libxscrnsaver,
  libxcomposite,
  libxcursor,
  libxdamage,
  libxext,
  libxfixes,
  libxi,
  libxkbcommon,
  libxrandr,
  libxrender,
  libxshmfence,
  libxtst,
  libxcb,
  nspr,
  nss,
  pango,
  pciutils,
  pipewire,
  snappy,
  speechd-minimal,
  udev,
  vulkan-loader,
  wayland,
  xdg-utils,
  coreutils,
  addDriverRunpath,
  zlib,
}:
let
  version = "0.23.4.1";

  sources = {
    x86_64-linux = {
      debArch = "amd64";
      hash = "sha256-75EjIMbbC4bN+JEQUSlYcgk/ndOHXtzOXIuTeZyV2k0=";
    };
    aarch64-linux = {
      debArch = "arm64";
      hash = "sha256-QFJ+csKbpfTk4mEqjcH9g9iCLRSiVpaUboOb+sqpFVI=";
    };
  };

  source =
    sources.${stdenv.hostPlatform.system}
      or (throw "helium: unsupported system ${stdenv.hostPlatform.system}");

  deps = [
    alsa-lib
    at-spi2-atk
    at-spi2-core
    atk
    cairo
    cups
    dbus
    expat
    fontconfig
    freetype
    gdk-pixbuf
    glib
    gtk3
    gtk4
    libdrm
    libGL
    libgbm
    libkrb5
    libpulseaudio
    libva
    libx11
    libxscrnsaver
    libxcomposite
    libxcursor
    libxdamage
    libxext
    libxfixes
    libxi
    libxkbcommon
    libxrandr
    libxrender
    libxshmfence
    libxtst
    libxcb
    nspr
    nss
    pango
    pciutils # ANGLE dlopens libpci to identify GPUs, including for VA-API device selection.
    pipewire
    snappy
    speechd-minimal # Text-to-speech through speech-dispatcher.
    udev
    vulkan-loader # ANGLE dlopens libvulkan.so.1 by name; the bundled loader cannot see /run/opengl-driver.
    wayland
    zlib
  ];

  rpath = lib.makeLibraryPath deps + ":" + lib.makeSearchPathOutput "lib" "lib64" deps;
  binpath = lib.makeBinPath deps;
in
stdenv.mkDerivation {
  pname = "helium";
  inherit version;

  strictDeps = true;

  src = fetchurl {
    url = "https://github.com/imputnet/helium-linux/releases/download/${version}/helium-bin_${version}-1_${source.debArch}.deb";
    inherit (source) hash;
  };

  dontConfigure = true;
  dontBuild = true;
  dontPatchELF = true;

  nativeBuildInputs = [
    dpkg
    # An override doesn't preserve splicing (nixpkgs#132651); keep the
    # buildPackages wrapper like nixpkgs' Brave package.
    (buildPackages.wrapGAppsHook3.override { makeWrapper = buildPackages.makeShellWrapper; })
  ];

  buildInputs = [
    # Needed for GSETTINGS_SCHEMAS_PATH and XDG_ICON_DIRS in the gapps wrapper.
    glib
    gsettings-desktop-schemas
    gtk3
    gtk4
    adwaita-icon-theme
  ];

  installPhase = ''
    runHook preInstall

    mkdir -p $out/bin
    cp -R usr/share $out
    cp -R opt $out/opt

    # The desktop entry ships `Exec=helium`, which resolves via PATH once the
    # package is installed; point it at the store path so it also works from
    # launchers that do not inherit the NixOS profile PATH.
    substituteInPlace $out/share/applications/helium.desktop \
      --replace-fail 'Exec=helium' "Exec=$out/bin/helium"

    # ANGLE loads this copy by absolute path; the NixOS-patched loader finds
    # ICDs under /run/opengl-driver, the bundled one does not.
    rm $out/opt/helium/libvulkan.so.1
    ln -s ${lib.getLib vulkan-loader}/lib/libvulkan.so.1 $out/opt/helium/libvulkan.so.1

    for exe in $out/opt/helium/{helium,helium_crashpad_handler,chromedriver}; do
      patchelf \
        --set-interpreter "$(cat $NIX_CC/nix-support/dynamic-linker)" \
        --set-rpath "${rpath}" $exe
    done

    # Replaces the upstream helium-wrapper script (which only sets the bundled
    # library path and deb branding); the gapps wrapper adds the rest.
    ln -s $out/opt/helium/helium $out/bin/helium

    runHook postInstall
  '';

  preFixup = ''
    gappsWrapperArgs+=(
      # $out/opt/helium carries the bundled libEGL.so, libGLESv2.so and
      # libvk_swiftshader.so the browser loads beside itself; the rest is the
      # same dlopen library path nixpkgs' Chromium wrapper provides.
      --prefix LD_LIBRARY_PATH : "$out/opt/helium:${rpath}"
      --prefix PATH : "${binpath}"
      --suffix PATH : "${
        lib.makeBinPath [
          xdg-utils
          coreutils
        ]
      }"
      --prefix XDG_DATA_DIRS : "${addDriverRunpath.driverLink}/share"
      --set CHROME_VERSION_EXTRA nixos
      --set CHROME_WRAPPER helium
      --add-flags "\''${NIXOS_OZONE_WL:+\''${WAYLAND_DISPLAY:+--ozone-platform-hint=auto --enable-features=WaylandWindowDecorations --enable-wayland-ime=true}}"
    )
  '';

  installCheckPhase = ''
    versionOutput=$($out/opt/helium/helium --version)
    case "$versionOutput" in
      "Helium ${version} "*) ;;
      *)
        echo "helium --version printed '$versionOutput', expected it to start with 'Helium ${version} '" >&2
        exit 1
        ;;
    esac
  '';

  meta = {
    description = "Private, fast, and honest web browser based on Chromium";
    homepage = "https://github.com/imputnet/helium-linux";
    license = lib.licenses.gpl3Only;
    maintainers = [
      {
        name = "codebam";
        github = "codebam";
      }
    ];
    platforms = lib.attrNames sources;
    mainProgram = "helium";
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
  };
}
