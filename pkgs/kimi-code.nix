{
  lib,
  buildNpmPackage,
  fetchNpmDeps,
  fetchzip,
  nodejs,
}:

let
  # The published package.json lists private/unpublishable devDependencies
  # (e.g. @moonshot-ai/acp-server) that are not needed at runtime. Strip them
  # and vendor a production lockfile generated the same way, matching pkgs/cf.nix.
  patchManifest = ''
    cp ${./kimi-code/package-lock.json} package-lock.json

    ${lib.getExe' nodejs "node"} -e '
      const fs = require("node:fs");
      const manifest = JSON.parse(fs.readFileSync("package.json", "utf8"));
      delete manifest.devDependencies;
      fs.writeFileSync("package.json", JSON.stringify(manifest, null, 2) + "\n");
    '
  '';
in
buildNpmPackage (finalAttrs: {
  pname = "kimi-code";
  version = "2.11.0";

  src = fetchzip {
    url = "https://registry.npmjs.org/@moonshot-ai/kimi-code/-/kimi-code-${finalAttrs.version}.tgz";
    sha256 = "1wspj1cjxlzjrzkfm4d12zlflmjmpmh4plvskfk9z6racn7ggilz";
  };

  npmDeps = fetchNpmDeps {
    name = "kimi-code-${finalAttrs.version}-npm-deps";
    inherit (finalAttrs) src;
    nativeBuildInputs = [ nodejs ];
    postPatch = patchManifest;
    hash = "sha256-e5ryU20911pfC6EebAAIYI4fBM9Y1TRwhlo34gfTBFU=";
  };

  postPatch = patchManifest;

  dontNpmBuild = true;
  npmRebuildFlags = [ "--ignore-scripts" ];

  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    export HOME="$PWD"
    $out/bin/kimi --version
    runHook postInstallCheck
  '';

  meta = {
    description = "Moonshot AI's Kimi Code CLI (@moonshot-ai/kimi-code)";
    homepage = "https://code.kimi.ai/kimi-code";
    license = lib.licenses.unfree;
    maintainers = [
      {
        name = "codebam";
        github = "codebam";
      }
    ];
    mainProgram = "kimi";
    platforms = [
      "x86_64-linux"
      "aarch64-linux"
    ];
  };
})
