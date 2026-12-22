{
  lib,
  stdenv,
  fetchurl,
}:

# Pinned at rc.105: the v1.0.0-rc.107 release binary refuses format-version-4
# index dirs written by rc.105 ("supports up to 3"), so the daemon fails to
# start against existing data. Keep rc.105 until a release reads format 4.
let
  version = "1.0.0-rc.105";

  sources = {
    x86_64-linux = {
      target = "x86_64-unknown-linux-musl";
      hash = "sha256-UpFxJOUG2dJeqg2DhsCU8YpZn90poXuMfAuy3ZuiEUQ=";
    };
    aarch64-linux = {
      target = "aarch64-unknown-linux-musl";
      hash = "sha256-aR8bq5jPNezKHMxljOyB/8GV5rt8NjySw4wR0L6mwCc=";
    };
  };

  source =
    sources.${stdenv.hostPlatform.system}
      or (throw "xerj: unsupported system ${stdenv.hostPlatform.system}");
in
# Prebuilt static musl release binary from xerj-org/xerj rather than a source
# build: the XERJ Query-1 model crates (`/_facts`, `--facts-model-dir`,
# `xerj_facts_ask`) are proprietary and ship only in the published release
# binaries, not in the public Apache-2.0 source tree.
stdenv.mkDerivation {
  pname = "xerj";
  inherit version;

  src = fetchurl {
    url = "https://github.com/xerj-org/xerj/releases/download/v${version}/xerj-${version}-${source.target}.tar.gz";
    inherit (source) hash;
  };

  sourceRoot = ".";

  dontConfigure = true;
  dontBuild = true;
  # Static musl binary: no dynamic section for patchelf, and strip is skipped
  # to preserve embedded metadata.
  dontStrip = true;
  dontPatchELF = true;

  installPhase = ''
    runHook preInstall

    bin=$(find . -maxdepth 2 -type f -name xerj | head -n1)
    test -n "$bin"
    install -Dm755 "$bin" "$out/bin/xerj"

    runHook postInstall
  '';

  meta = {
    description = "Local AI-native search engine, agent memory, and MCP server";
    homepage = "https://xerj.org";
    # Engine source is Apache-2.0, but release binaries include proprietary
    # XERJ Query-1 crates.
    license = lib.licenses.unfree;
    maintainers = [
      {
        name = "codebam";
        github = "codebam";
      }
    ];
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
    platforms = builtins.attrNames sources;
    mainProgram = "xerj";
  };
}
