# PI Dashboard (@blackbelt-technology/pi-agent-dashboard): the browser front
# end that mirrors pi sessions, from packages/server's `pi-dashboard` CLI.
# Built from the published registry tarball, not the repo: the tarball is what
# upstream tests and what the package manifest points at.
#
# Two rewrites happen before npm reads the manifest:
#
# - `workspaces` is deleted. The tarball carries packages/{server,shared,
#   extension} as source-only workspace directories, and npm would link those
#   over the registry's prebuilt copies, leaving the server without the
#   client's `dist/` (API-only mode, no UI). Without the field, the
#   `@blackbelt-technology/pi-dashboard-*` dependencies resolve from the
#   registry and ship the built client.
# - `devDependencies` is deleted, and the vendored lockfile was generated the
#   same way. Upstream ships no lockfile at all, and its dev dependencies are
#   monorepo build tooling this derivation never runs.
#
# Node 26 is required and named: the server refuses 22, 24, 25 and 27+
# (upstream engines `>=26.0.0 <27`), so the pin's nodejs_26 is explicit.
{
  lib,
  buildNpmPackage,
  fetchNpmDeps,
  fetchurl,
  nodejs_26,
  python3,
  makeWrapper,
}:

let
  # Shared by the derivation and fetchNpmDeps: the dependency cache must be
  # computed from the same rewritten manifest the install sees. npmDeps is
  # spelled out rather than left to npmDepsHash because buildNpmPackage
  # forwards postPatch to fetchNpmDeps but not nativeBuildInputs, and the
  # rewrite needs a Node to run.
  patchManifest = ''
    cp ${./pi-agent-dashboard/package-lock.json} package-lock.json

    ${lib.getExe' nodejs_26 "node"} -e '
      const fs = require("node:fs");
      const manifest = JSON.parse(fs.readFileSync("package.json", "utf8"));
      delete manifest.workspaces;
      delete manifest.devDependencies;
      fs.writeFileSync("package.json", JSON.stringify(manifest, null, 2) + "\n");
    '
  '';
in
buildNpmPackage (finalAttrs: {
  pname = "pi-agent-dashboard";
  version = "0.12.1";

  src = fetchurl {
    url = "https://registry.npmjs.org/@blackbelt-technology/pi-agent-dashboard/-/pi-agent-dashboard-${finalAttrs.version}.tgz";
    hash = "sha256-DrDfPzbdVhXfRLqezUF7whWUKoq7IaWuRohTtVf/TQY=";
  };

  npmDeps = fetchNpmDeps {
    name = "pi-agent-dashboard-${finalAttrs.version}-npm-deps";
    inherit (finalAttrs) src;
    nativeBuildInputs = [ nodejs_26 ];
    postPatch = patchManifest;
    hash = "sha256-LrRDaYGheLaHtZvT3unLqPxeRMZpFNZOT4Y5Jplb598=";
  };

  nodejs = nodejs_26;

  postPatch = patchManifest;

  nativeBuildInputs = [
    # node-pty (the integrated terminal) has no prebuild for this Node ABI on
    # Linux, so its node-gyp build runs during npm install.
    python3
    makeWrapper
  ];

  # Everything the server serves is published prebuilt by the workspace
  # packages; the repo's own `build` script builds the client from source and
  # is not what was published.
  dontNpmBuild = true;

  postFixup = ''
    wrapProgram $out/bin/pi-dashboard \
      --prefix PATH : ${lib.makeBinPath [ nodejs_26 ]}
  '';

  meta = {
    description = "Web dashboard for monitoring and interacting with pi agent sessions";
    homepage = "https://github.com/BlackBeltTechnology/pi-agent-dashboard";
    license = lib.licenses.mit;
    mainProgram = "pi-dashboard";
  };
})
