{
  lib,
  stdenvNoCC,
  fetchFromGitHub,
  nodejs,
}:

stdenvNoCC.mkDerivation {
  pname = "dsh-tool-viewport";
  version = "0.3.0-unstable-2026-11-25";

  # @codebam/dsh-tool-viewport is published from its own repository; this
  # host pins the reviewed revision so the profile copies exactly the plugin
  # sources it was tested with.
  src = fetchFromGitHub {
    owner = "codebam";
    repo = "dsh-tool-viewport";
    rev = "d8fec751fc9e32389a8566e4ac1ba8c5e05a2a08";
    hash = "sha256-nk+jrJwr8rxz8aArvWW0Z5MJJ9e3LmLHqjT3/yRCCYQ=";
  };

  nativeBuildInputs = [ nodejs ];

  # The published files are the ESM sources; there is no build step.
  dontBuild = true;

  # Only mcp-viewport consumes this package's src/ now (the dsh harness was
  # removed in ed88aa5); node_modules peers are resolved by the consumer.
  installPhase = ''
    runHook preInstall
    install -d -m 0755 "$out/lib/dsh-tool-viewport"
    cp -r index.mjs package.json src "$out/lib/dsh-tool-viewport/"
    cp LICENSE "$out/lib/dsh-tool-viewport/"
    runHook postInstall
  '';

  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    for file in index.mjs src/*.mjs; do
      ${lib.getExe nodejs} --check "$file"
    done
    runHook postInstallCheck
  '';

  meta = {
    description = "Model-facing Viewport desktop control (screenshot, pointer, click, scroll, type, keys) for the DeepSeek Harness";
    homepage = "https://github.com/codebam/dsh-tool-viewport";
    license = lib.licenses.mit;
    platforms = lib.platforms.all;
  };
}
