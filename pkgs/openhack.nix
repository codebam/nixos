# OpenHack: local AI source-code security scanner (github:openhackai/OpenHack).
# Upstream has no Nix packaging and builds from source with Bun, so this
# packages the official standalone release tarballs instead. The version-
# addressed archive contains one `openhack-<version>-linux-{x64,arm64}/`
# directory holding the Bun-compiled `openhack` executable, README, build.json,
# and the license/notice files installed under share/licenses.
#
# Operational notes that belong with the package rather than in a host module:
# state lives in ~/.openhack, the dashboard binds loopback :6969, source
# excerpts are sent to the user's chosen remote AI provider (it is not
# offline), and API keys are stored in plaintext in ~/.openhack/credentials.json.
# The binary links only glibc (libc, libpthread, libdl, libm), so
# autoPatchelfHook's interpreter/glibc rewrite is the only runtime fixup.
{
  lib,
  stdenvNoCC,
  fetchurl,
  autoPatchelfHook,
}:
let
  version = "2.1.1";

  sources = {
    x86_64-linux = {
      asset = "linux-x64";
      hash = "sha256-YOnPDRcyC9Q5nXbNpyiS+CgKOiqaeajF+w5BVMVDAsk=";
    };
    aarch64-linux = {
      asset = "linux-arm64";
      hash = "sha256-/d0TxvTbFkCSgYhOzKi42/irdK9g4ydk6LYva2wgV+A=";
    };
  };

  source =
    sources.${stdenvNoCC.hostPlatform.system}
      or (throw "openhack: unsupported system ${stdenvNoCC.hostPlatform.system}");
in
stdenvNoCC.mkDerivation {
  pname = "openhack";
  inherit version;

  strictDeps = true;

  src = fetchurl {
    url = "https://github.com/openhackai/OpenHack/releases/download/v${version}/openhack-${version}-${source.asset}.tar.gz";
    inherit (source) hash;
  };

  sourceRoot = "openhack-${version}-${source.asset}";

  nativeBuildInputs = lib.optionals stdenvNoCC.hostPlatform.isElf [ autoPatchelfHook ];

  dontConfigure = true;
  dontBuild = true;
  # Bun's standalone executable carries its embedded bundle in the binary;
  # stripping it makes the binary fall back to Bun's script runner and fail
  # with `error: Script not found "version"`.
  dontStrip = true;

  installPhase = ''
    runHook preInstall

    install -Dm755 openhack $out/bin/openhack

    install -d "$out/share/licenses/openhack"
    install -m644 LICENSE BUN-LICENSE.md THIRD_PARTY_NOTICES.md \
      DEPENDENCY-LICENSES.txt FONT-LICENSE.txt "$out/share/licenses/openhack/"

    runHook postInstall
  '';

  # `openhack version` prints the bare version and needs neither network nor a
  # writable dashboard/HOME, so a release tarball that drifts from `version`
  # fails the build instead of shipping quietly.
  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck

    versionOutput=$($out/bin/openhack version)
    if [ "$versionOutput" != "${version}" ]; then
      echo "openhack version printed '$versionOutput', expected '${version}'" >&2
      exit 1
    fi

    runHook postInstallCheck
  '';

  meta = {
    description = "Local AI source-code security scanner";
    homepage = "https://github.com/openhackai/OpenHack";
    license = lib.licenses.agpl3Only;
    maintainers = [
      {
        name = "codebam";
        github = "codebam";
      }
    ];
    platforms = lib.attrNames sources;
    mainProgram = "openhack";
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
  };
}
