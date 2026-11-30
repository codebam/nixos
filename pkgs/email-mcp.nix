# Stdio -> Streamable HTTP MCP bridge for mailflare/agentic-inbox.
# Pure Node ESM using only node:* builtins, plus the sibling tool manifest used
# in ain1_/ain2_ scoped-token mode. Packaging the two files directly keeps
# every host independent of a local ~/Documents/git/agentic-inbox checkout.
{
  lib,
  fetchFromGitHub,
  stdenvNoCC,
}:

stdenvNoCC.mkDerivation {
  pname = "email-mcp";
  version = "1.1.0-unstable-2026-11-15";

  src = fetchFromGitHub {
    owner = "codebam";
    repo = "agentic-inbox-codebam";
    rev = "d5f56ed02f3c4a598d71e7b603d5db70764ea9f0";
    hash = "sha256-rRLqrLbb7eo5omcoJASB9ZRIIXSgyQwDhxuhq8I7YRQ=";
  };

  dontBuild = true;

  installPhase = ''
    runHook preInstall
    install -Dm755 scripts/mcp-bridge.mjs "$out/share/email-mcp/mcp-bridge.mjs"
    install -Dm644 scripts/mcp-tool-manifest.json "$out/share/email-mcp/mcp-tool-manifest.json"
    runHook postInstall
  '';

  meta = {
    description = "Stdio MCP bridge for Agentic Inbox / mailflare";
    homepage = "https://github.com/codebam/agentic-inbox-codebam";
    license = lib.licenses.asl20;
    platforms = lib.platforms.all;
  };
}
