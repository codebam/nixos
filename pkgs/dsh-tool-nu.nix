{
  lib,
  stdenvNoCC,
  fetchFromGitHub,
  nodejs,
}:

stdenvNoCC.mkDerivation {
  pname = "dsh-tool-nu";
  version = "0.1.0-unstable-2026-09-16";

  # @codebam/dsh-tool-nu is published to npm from its own repository; this
  # host pins the reviewed revision so the profile copies exactly the plugin
  # sources it was tested with.
  #
  # Known gap after the dsh 0.2.x bump: v0.1.0 was written against the
  # 0.1.6-alpha.2 ctx.shell seam, and 0.1.7-alpha.1 replaced its
  # foreground/background pair (run/start) with one execute() handle whose
  # result() is the foreground projection; 0.2.x also pulls background job
  # output through JobSpec `output` sources instead of the hooks'
  # `readOutput`. Until the plugin repository ships a revision for that seam,
  # the `nu` tool fails at call time under dsh >= 0.1.7.
  src = fetchFromGitHub {
    owner = "codebam";
    repo = "dsh-tool-nu";
    rev = "ed1e7b774d31124fcf19988a05d7c57567b3dc34";
    hash = "sha256-XNji7DfklojaFBFO+ptoBfaQDmVlrapRADwYtkcynK0=";
  };

  nativeBuildInputs = [ nodejs ];

  # The published files are the ESM sources; there is no build step.
  dontBuild = true;

  # home/agents.nix copies this directory into $DSH_HOME next to the profile's
  # node_modules symlink, where Node resolves the @deepseek-ai/* peers.
  installPhase = ''
    runHook preInstall
    install -d -m 0755 "$out/lib/dsh-tool-nu"
    cp -r index.mjs package.json src "$out/lib/dsh-tool-nu/"
    cp LICENSE "$out/lib/dsh-tool-nu/"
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
    description = "Model-facing Nushell (nu) tool for the DeepSeek Harness over the existing ctx.shell world";
    homepage = "https://github.com/codebam/dsh-tool-nu";
    license = lib.licenses.mit;
    platforms = lib.platforms.all;
  };
}
