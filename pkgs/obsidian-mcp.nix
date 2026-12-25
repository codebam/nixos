# `obsidian-mcp` (github:StevenStavrakis/obsidian-mcp): filesystem-native
# Obsidian MCP server, pinned to v2.0.1. Works directly on Markdown files in
# explicitly configured vaults (no running Obsidian app); requires Node >= 22
# and compiles TypeScript (`npm run build`) into dist/main.js. The shared
# launcher/guidance live in home/obsidian-mcp.nix.
{
  lib,
  buildNpmPackage,
  fetchFromGitHub,
  makeWrapper,
  nodejs_24,
}:

buildNpmPackage (finalAttrs: {
  pname = "obsidian-mcp";
  version = "2.0.1";

  src = fetchFromGitHub {
    owner = "StevenStavrakis";
    repo = "obsidian-mcp";
    rev = "6d46b240b21836b7033f6a1ee9c295cb872775e7";
    hash = "sha256-n8EcM/pIZaoTs/0Qk45ghJ/Bp4NUzCuYIe/fizq4bbE=";
  };

  # Pin Node 24 LTS (>= 22 required); nodejs_latest (27-alpha / npm 12) breaks
  # nixpkgs' npmInstallHook jq parser.
  nodejs = nodejs_24;
  npmDepsHash = "sha256-6Ejwn3g97zoWI4WeH+pGlfYaZLyBdjvYfT97MwW1b88=";

  nativeBuildInputs = [ makeWrapper ];

  # dist/main.js carries `#!/usr/bin/env node`, which resolves to nothing in a
  # harness's minimal service environment on NixOS. Replace the npm bin link
  # with a wrapper that pins the store's node, matching google-calendar-mcp.nix.
  postInstall = ''
    rm -f "$out/bin/obsidian-mcp"
    makeWrapper ${lib.getExe' nodejs_24 "node"} "$out/bin/obsidian-mcp" \
      --add-flags "$out/lib/node_modules/obsidian-mcp/dist/main.js"
  '';

  meta = {
    description = "Safe, local MCP server for working with Obsidian vaults";
    homepage = "https://github.com/StevenStavrakis/obsidian-mcp";
    changelog = "https://github.com/StevenStavrakis/obsidian-mcp/releases/tag/v${finalAttrs.version}";
    license = lib.licenses.mit;
    maintainers = [
      {
        name = "codebam";
        github = "codebam";
      }
    ];
    mainProgram = "obsidian-mcp";
    platforms = lib.platforms.linux;
  };
})
