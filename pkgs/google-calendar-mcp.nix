# nspady's Google Calendar MCP server (@cocal/google-calendar-mcp), the local
# stdio server behind the harnesses' google-calendar MCP rows (via
# home/google-calendar-mcp.nix). No nixpkgs package.
#
# The registry tarball ships a prebuilt build/ (compiled by the project's own
# scripts/build.js, which the tarball does not include) and no lockfile, so
# the derivation vendors the upstream tag's package-lock.json exactly the way
# pkgs/zvec-grep.nix does, and skips npm scripts: nothing needs compiling and
# no dependency carries an install script.
{
  lib,
  buildNpmPackage,
  fetchurl,
  fetchzip,
  makeWrapper,
  nodejs,
}:

buildNpmPackage (finalAttrs: {
  pname = "google-calendar-mcp";
  version = "2.8.1";

  src = fetchzip {
    url = "https://registry.npmjs.org/@cocal/google-calendar-mcp/-/google-calendar-mcp-${finalAttrs.version}.tgz";
    hash = "sha256-PMOGJp8KvqyT7f8yY51k+9fp/rSfCMjFwakj4ULlabY=";
  };

  packageLock = fetchurl {
    url = "https://raw.githubusercontent.com/nspady/google-calendar-mcp/v${finalAttrs.version}/package-lock.json";
    hash = "sha256-aTWeSJLoiH5OIcdBH7GfPpF8mNAL881MGXaFJLd8aIg=";
  };

  postPatch = ''
    cp ${finalAttrs.packageLock} package-lock.json
  '';

  npmDepsHash = "sha256-GlQPUt/xZ9AY+9ABWRnJk/KjXBcnhrf53JNb5GtuE4Y=";

  # build/ is already compiled; the TS sources and scripts/ are not in the
  # registry tarball, so `npm run build` has nothing to run against.
  dontNpmBuild = true;

  # Nothing in the dependency graph needs an install script, and npm rebuild
  # runs offline in a nix build, so keep it from trying to fetch or compile.
  npmFlags = [ "--ignore-scripts" ];
  npmRebuildFlags = [ "--ignore-scripts" ];

  nativeBuildInputs = [ makeWrapper ];

  # npm links the bin as a symlink onto build/index.js, whose shebang reads
  # `#!/usr/bin/env node`; on NixOS that resolves to nothing under a harness's
  # minimal service environment. Replace the link with the store's node,
  # like the other Node MCP wrappers here, so the bin is self-contained.
  postInstall = ''
    rm -f "$out/bin/google-calendar-mcp"
    makeWrapper ${lib.getExe' nodejs "node"} "$out/bin/google-calendar-mcp" \
      --add-flags "$out/lib/node_modules/@cocal/google-calendar-mcp/build/index.js"
  '';

  meta = {
    description = "Google Calendar MCP server: list, search, create, update, and respond to events over stdio";
    homepage = "https://github.com/nspady/google-calendar-mcp";
    changelog = "https://github.com/nspady/google-calendar-mcp/releases";
    license = lib.licenses.mit;
    maintainers = [
      {
        name = "codebam";
        github = "codebam";
      }
    ];
    mainProgram = "google-calendar-mcp";
    platforms = lib.platforms.linux;
  };
})
