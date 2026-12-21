{ config, ... }:
let
  cfg = config.services.nixbot;
in
{
  # PREPARE ONLY — do not enable until the human-only steps at the bottom
  # of this file exist. Upstream: Mic92/nixbot rev
  # 21b4bfd2c669e576d98c4ebe7587671d1c4c59fc, flake.nix outputs
  # `nixosModules.nixbot` (nixosModules/nixbot.nix) and `packages.nixbot`
  # (packages/nixbot.nix). Imported only on nixos-server (wired in the
  # nixos-server stanza of flake.nix, gated by `enable = false` here).
  #
  # Public endpoint plan (no DNS / tunnel change in this card, which owns
  # neither cloudflared.nix nor DNS): hostname ci.codebam.ca, reached only
  # through the existing outbound Cloudflare Tunnel (same pattern as
  # hermes.codebam.ca and webhook.codebam.ca in ./cloudflared.nix). Proposed
  # ingress, for the separate tunnel card to add:
  #   "ci.codebam.ca" = "http://127.0.0.1:8010"
  # nixbot listens on loopback TCP 8010 (the module default `port`) with
  # `nginx.enable = false` + `useHTTPS = true`, so it generates
  # https://ci.codebam.ca/ URLs for the GitHub App webhook
  # (…/webhooks/github), OAuth callback (…/auth/github/callback) and
  # check-run links while cloudflared terminates public HTTPS. No public
  # TCP port is opened: networking.firewall keeps allowedTCPPorts = [ ].
  #
  # Caveats carried from upstream (README.md "Incompatibilities with the
  # lix overlay", packages/nix-eval-jobs.nix):
  #   - nixbot's packages.nixbot.nix-eval-jobs is a patched nixpkgs
  #     nix-eval-jobs 2.35.3 on a patched nixComponents_2_35 — it is
  #     deliberately separate from the host's pkgs.nix-eval-jobs.
  #   - modules/lix.nix replaces pkgs.nix-eval-jobs with the Lix build,
  #     which upstream says lacks the features nixbot needs. PROVEN by a
  #     forced-enable eval probe (scratch only, never committed): with the
  #     default package the config fails to evaluate ("function 'anonymous
  #     lambda' called with unexpected argument 'nixComponents'" at
  #     lix/common-nix-eval-jobs.nix, derivation python3.14-nixbot); pinning
  #     `services.nixbot.packages.nix-eval-jobs =
  #     inputs.nixbot.packages.x86_64-linux.nix-eval-jobs` (name
  #     nix-eval-jobs-2.35.4) evaluates cleanly (ExecStart resolves,
  #     warnings = []). That pin must be added (commented sketch below)
  #     before services.nixbot.enable can flip.
  #   - Frontend/eval builds evaluate ".#checks" (plus herculesCI onPush
  #     outputs when present): repos without checks (viewport,
  #     viewport-vulkan at declaration time) get no builds from nixbot,
  #     so nixbot complements — not replaces — their GitHub Actions.
  assertions = [
    {
      assertion = cfg.buildConcurrency == null || cfg.buildConcurrency <= 8;
      message = "services.nixbot.buildConcurrency must not exceed the daemon max-jobs=8 (persistent-server/configuration/nix.nix).";
    }
    {
      assertion = cfg.evalConcurrency == 1;
      message = "services.nixbot.evalConcurrency stays 1 while preparing: a single concurrent evaluation keeps eval memory (evalMaxMemorySize x evalWorkerCount) within the host's 32 GiB budget.";
    }
    {
      assertion = cfg.evalWorkerCount == null || cfg.evalWorkerCount <= 8;
      message = "services.nixbot.evalWorkerCount must not exceed 8 workers (daemon cores=2 budget, persistent-server/configuration/nix.nix).";
    }
  ];

  services.nixbot = {
    enable = false;

    # Required even while disabled: `domain` has no default in the module.
    domain = "ci.codebam.ca";

    # Cloudflare Tunnel terminates HTTPS; the module therefore binds no
    # nginx vhost and emits https:// URLs (see baseUrl logic in
    # nixosModules/nixbot.nix). Port 8010 is the upstream default loopback
    # listener behind the tunnel; it stays off the public firewall.
    port = 8010;
    useHTTPS = true;
    nginx.enable = false;

    # Provider-qualified admin identity (upstream requires the forge
    # prefix; a bare username never matches).
    admins = [ "github:codebam" ];

    buildSystems = [ "x86_64-linux" ];

    # Daemon limits live in ./nix.nix (max-jobs = 8, cores = 2, on a
    # 16 vCPU / 32 GiB cx53). nixbot concurrency is capped at the same
    # envelope: at most 8 concurrent attribute builds, one evaluation at
    # a time, 4 eval workers x 2 GiB = 8 GiB worst case (headroom for the
    # daemon's own builds). Tighten here, never widen past nix.nix.
    buildConcurrency = 8;
    evalConcurrency = 1;
    evalWorkerCount = 4;
    evalMaxMemorySize = 2048;

    # GitHub App integration — INTENTIONALLY left unset while disabled.
    # When the human-only App exists (see below), flip github.enable and
    # fill these from sops secret paths (values never in git):
    #   github.appId             = <numeric GitHub App ID>  # not a secret
    #   github.appSecretKeyFile  = config.sops.secrets.nixbot-github-app-key.path
    #   github.webhookSecretFile = config.sops.secrets.nixbot-github-webhook-secret.path
    #   github.oauthId           = "<GitHub App OAuth client ID>"  # pair with:
    #   github.oauthSecretFile   = config.sops.secrets.nixbot-github-oauth-secret.path
    # Upstream asserts oauthId/oauthSecretFile are set together. Declaring
    # the sops secrets themselves is a separate, human-approved change to
    # ./sops.nix + secrets/secrets.yaml — out of scope here, since the keys
    # do not exist yet and sops-nix would fail activation if declared now.
    # Also required before flipping enable (proven necessary by probe):
    #   packages.nix-eval-jobs =
    #     inputs.nixbot.packages.${pkgs.stdenv.hostPlatform.system}.nix-eval-jobs;
    # (the module argument list above would then need `inputs`/`pkgs` —
    # probe used exactly this pin, see caveats at the top of this file.)
    github.enable = false;

    # Database: upstream defaults to a local PostgreSQL (peer auth over
    # the unix socket); no extra wiring needed before enablement.
    database.createLocally = true;
  };

  # ---------------------------------------------------------------------
  # HUMAN-ONLY STEPS before enablement (none performed in this card):
  #
  # 1. Create the GitHub App (github.com/settings/apps/new), suggested name
  #    `nixbot-codebam` (must be globally unique on GitHub):
  #    - Homepage URL: https://ci.codebam.ca
  #    - Webhook (Active): URL https://ci.codebam.ca/webhooks/github,
  #      secret = the value later stored as sops `nixbot-github-webhook-secret`
  #    - Callback URL (OAuth): https://ci.codebam.ca/auth/github/callback
  #    - Repository permissions: Contents read-only, Checks read+write,
  #      Metadata read-only, Pull requests read-only, Issues read-only
  #      (Contents / Pull requests read+write only if effects must push
  #      branches or comment — see upstream docs/GITHUB.md)
  #    - Subscribe to events: Push, Pull request, Check run, Check suite,
  #      Issue comment
  #    - Save the numeric App ID and the OAuth client ID/secret, and
  #      generate + download the App private key (.pem).
  # 2. Install the App on the repos nixbot should build (Settings ->
  #    GitHub Apps -> Configure; re-accept if permissions later change).
  # 3. Create DNS for ci.codebam.ca and add the tunnel ingress
  #    "ci.codebam.ca" -> http://127.0.0.1:8010 in ./cloudflared.nix
  #    (separate card owns cloudflared.nix; not touched here).
  # 4. Add sops secret NAMES (values only via `sops secrets/secrets.yaml`,
  #    never in git) and declare them in ./sops.nix, e.g.:
  #      nixbot-github-app-key          (.pem contents)
  #      nixbot-github-webhook-secret   (must match the App webhook secret)
  #      nixbot-github-oauth-secret     (OAuth client secret)
  # 5. Flip services.nixbot.enable = true and services.nixbot.github.enable
  #    = true, fill github.appId / appSecretKeyFile / webhookSecretFile /
  #    oauthId / oauthSecretFile as sketched above, re-check the lix
  #    nix-eval-jobs caveat, then build + switch nixos-server.
  # ---------------------------------------------------------------------
}
