_:
let
  agentSecret = {
    owner = "codebam";
    mode = "0400";
  };
in
{
  # Mount the coding-agent and MCP secrets from secrets/secrets.yaml.
  # generateKey stays false so nixos-install never bakes a world-readable age
  # private key into the store image; sshd-keygen generates a unique host key
  # on first boot on Netcup, and sops-nix derives the age key from
  # /etc/ssh/ssh_host_ed25519_key (enroll `ssh-to-age < /etc/ssh/ssh_host_ed25519_key.pub`
  # in `.sops.yaml` + `sops updatekeys secrets/secrets.yaml`, or place an age
  # key at `/var/lib/sops-nix/key.txt` and restart sops-install-secrets).
  sops = {
    defaultSopsFile = ../../secrets/secrets.yaml;
    defaultSopsFormat = "yaml";

    age = {
      sshKeyPaths = [ "/etc/ssh/ssh_host_ed25519_key" ];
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
      email-api-key = agentSecret;
      google-calendar-oauth = agentSecret;
    };
  };
}
