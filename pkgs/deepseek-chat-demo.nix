{
  lib,
  stdenv,
  fetchFromGitHub,
  fetchPnpmDeps,
  nodejs,
  pnpm_11,
  pnpmConfigHook,
  apiOrigin ? "/chat/api",
}:

let
  pname = "deepseek-chat-demo";
  version = "0.1.4";
  rev = "cdf9617c5f265d58e0e1805635b2c10a3d41284d";

  src = fetchFromGitHub {
    owner = "deepseek-ai";
    repo = "chat-demo";
    inherit rev;
    hash = "sha256-yCyGCK/WfGr3bgiH0IOeezSFG9NuoZ0wW7TonS8Pg78=";
  };

  pnpmDeps = fetchPnpmDeps {
    inherit pname version src;
    pnpm = pnpm_11;
    fetcherVersion = 5;
    hash = "sha256-y5CNgumNMokdPmyrzOGm6YjEyTddDYpIDqkRDP5gnUQ=";
  };
in
stdenv.mkDerivation {
  inherit
    pname
    version
    src
    pnpmDeps
    ;

  # Upstream hardcodes deepseek-flash, /anthropic/v1/messages, and DeepSeek-only
  # fields (latest_reminder, deepseek_read_url/web_search tools, safety_check).
  # Patch it to query /v1/models, expose a model selector, and target
  # llama-server's Anthropic /v1/messages endpoint with enable_thinking kwargs.
  patches = [ ./deepseek-chat-demo/llama-server.patch ];

  nativeBuildInputs = [
    nodejs
    pnpm_11
    pnpmConfigHook
  ];

  env = {
    CHAT_DEMO_API_ORIGIN = apiOrigin;
  };

  buildPhase = ''
    runHook preBuild
    pnpm run type
    pnpm run build
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall
    mkdir -p "$out"
    cp -r dist/. "$out/"
    runHook postInstall
  '';

  meta = {
    description = "Static web chat UI from deepseek-ai/chat-demo adapted for llama-server";
    homepage = "https://github.com/deepseek-ai/chat-demo";
    license = lib.licenses.mit;
    platforms = lib.platforms.linux;
  };
}
