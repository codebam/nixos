_:
let
  agentSecret = {
    owner = "codebam";
    mode = "0400";
  };
in
{
  # Mount the coding-agent and MCP secrets from secrets/secrets.yaml.
  # Derive directly from /etc/ssh/ssh_host_ed25519_key (generated on first boot
  # by sshd-keygen, never baked into the store image) without setting keyFile,
  # which sops-install-secrets requires to exist when generateKey is false.
  sops = {
    defaultSopsFile = ../../secrets/secrets.yaml;
    defaultSopsFormat = "yaml";

    age = {
      sshKeyPaths = [ ];
      keyFile = "/var/lib/sops-nix/key.txt";
      generateKey = false;
    };

    secrets = {
      openrouter-api-key = agentSecret;
      context7-api-key = agentSecret;
      cloudflare-api-key = agentSecret;
      cloudflare-account-id = agentSecret;
      qwen-api-key = agentSecret;
      deepseek-api-key = agentSecret;
      gemini-platform-api-key = agentSecret;
      gemini-platform-project = agentSecret;
      google-aistudio-api-key = agentSecret;
      google-aistudio-project = agentSecret;
      opencode-go-api-key = agentSecret;
      opencode-go-api-key-2 = agentSecret;
      nanogpt-api-key = agentSecret;
      # Bearer for the desktop's llama-server router — the same sops key the
      # desktop mounts as llama-cpp-api-key for its service. home/agents.nix's
      # secretVars exports it as LLAMA_API_KEY, which the llama-cpp provider
      # sends to the desktop over the tailnet.
      llama-api-key = agentSecret;
      email-api-key = agentSecret;
      google-calendar-oauth = agentSecret;
      quflip-api-key = agentSecret;
    };
  };
}
