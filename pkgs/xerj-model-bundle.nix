{
  lib,
  stdenvNoCC,
  fetchurl,
}:

let
  version = "1.0.0-rc.105";
in
# XERJ Query-1 model bundle (`xerj-model-bundle-v1`), passed to the xerj daemon
# via `--facts-model-dir` to enable `/_facts` and the `xerj_facts_ask` MCP tool.
stdenvNoCC.mkDerivation {
  pname = "xerj-model-bundle";
  inherit version;

  src = fetchurl {
    url = "https://github.com/xerj-org/xerj/releases/download/v${version}/xerj-model-bundle-v1-v${version}.tar.gz";
    hash = "sha256-dPe3q/j0oSD9jC1NYSHfAlr5tmy2MYZwnOdevQSrPHc=";
  };

  dontConfigure = true;
  dontBuild = true;
  dontFixup = true;

  installPhase = ''
    runHook preInstall

    mkdir -p "$out"
    cp -r . "$out/"
    test -f "$out/bundle.json"

    runHook postInstall
  '';

  meta = {
    description = "XERJ Query-1 neurosymbolic facts model bundle";
    homepage = "https://xerj.org/xerj-query-1";
    license = lib.licenses.unfree;
    maintainers = [
      {
        name = "codebam";
        github = "codebam";
      }
    ];
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
    platforms = lib.platforms.all;
  };
}
