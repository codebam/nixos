{
  config,
  inputs,
  pkgs,
  ...
}:
let
  cfg = config.services.nixbot;
in
{
  # ENABLED 2026-12-21: GitHub App nixbot-codebam exists and is installed
  # on codebam/nixos; the three credential files live in sops
  # (nixbot-github-app-key / nixbot-github-webhook-secret /
  # nixbot-oauth-client-id / nixbot-oauth-secret) and DNS+ingress for
  # ci.codebam.ca exist. Upstream:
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
      assertion = cfg.buildConcurrency == null || cfg.buildConcurrency <= 4;
      message = "services.nixbot.buildConcurrency must not exceed the daemon max-jobs=4 (persistent-server/configuration/nix.nix).";
    }
    {
      assertion = cfg.evalConcurrency == 1;
      message = "services.nixbot.evalConcurrency stays 1 while preparing: a single concurrent evaluation keeps eval memory (evalMaxMemorySize x evalWorkerCount) within the host's 32 GiB budget.";
    }
    {
      assertion = cfg.evalWorkerCount == null || cfg.evalWorkerCount <= 8;
      message = "services.nixbot.evalWorkerCount must not exceed 8 workers (daemon cores=4 budget, persistent-server/configuration/nix.nix).";
    }
    {
      assertion =
        cfg.evalWorkerCount == null
        || cfg.evalMaxMemorySize == null
        || cfg.evalWorkerCount * cfg.evalMaxMemorySize <= 16384;
      message = "services.nixbot eval envelope (workers * max-memory-size) must stay <= 16384 MiB on this 32 GiB host.";
    }
  ];

  services.nixbot = {
    enable = true;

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

    # Daemon limits live in ./nix.nix (max-jobs = 4, cores = 4, on a
    # 16 vCPU / 32 GiB cx53). nixbot concurrency is capped at the same
    # envelope: at most 4 concurrent attribute builds, one evaluation at
    # a time, 2 eval workers x 8 GiB = 16 GiB worst case (headroom for the
    # daemon's own builds). Tighten here, never widen past nix.nix.
    buildConcurrency = 4;
    # voxtype's checkPhase (cargo test compile, -j2 release) legitimately
    # goes silent >20min under full-host parallel load and was killed by
    # the default 1200s cap in build #6 (2026-12-21) after a flawless
    # 21m buildPhase. 3600s silent keeps a real hang bounded without
    # killing slow-but-alive Rust test compiles.
    buildMaxSilentTime = 3600;
    # The steamdeck check builds Jovian's custom valve kernel from scratch
    # (no substitute exists): build #9 (2026-12-21) died at the upstream
    # 10800s default still compiling drivers/ (~16.8k objects, no vmlinux
    # link). 21600s (6h) total with the daemon reshaped to 4x4 (-j4 kernel)
    # puts a cold valve build at ~1.5-2h wall time.
    buildTimeout = 21600;
    evalConcurrency = 1;
    # The nixos-desktop check alone exceeded the old 4x2048=8192 MiB
    # budget ("even when run alone", build #1 2026-12-21) while
    # nixos-server needed ~0.9 GiB alloc. 2 workers x 8192 MiB keeps the
    # same 16 GiB envelope with a per-worker cap a full desktop closure
    # evaluation actually fits in; evalConcurrency stays 1.
    evalWorkerCount = 2;
    evalMaxMemorySize = 8192;

    # GitHub App integration: app nixbot-codebam, installed on
    # codebam/nixos only. Credentials come from sops (root-only mounts,
    # handed over by LoadCredential). OAuth login is wired (client ID +
    # client secret together, per the upstream assertion) so the
    # `github:codebam` admin can log in and enable projects in the UI.
    # The staged `secret` file is the webhook secret, not OAuth.
    github = {
      enable = true;
      appId = 6322095;
      appSecretKeyFile = config.sops.secrets.nixbot-github-app-key.path;
      webhookSecretFile = config.sops.secrets.nixbot-github-webhook-secret.path;
      oauthId = "Iv23liyHh8VtR63EAw3T";
      oauthSecretFile = config.sops.secrets.nixbot-oauth-secret.path;
    };

    # Proven required on this Lix host (see caveats at the top): the
    # pkgs nix-eval-jobs replaced by modules/lix.nix fails to evaluate
    # inside nixbot; upstream's own patched package evaluates cleanly.
    packages.nix-eval-jobs = inputs.nixbot.packages.${pkgs.stdenv.hostPlatform.system}.nix-eval-jobs;

    # Database: upstream defaults to a local PostgreSQL (peer auth over
    # the unix socket); no extra wiring needed before enablement.
    database.createLocally = true;
  };

  # ---------------------------------------------------------------------
  # Enablement state (2026-12-21, all verified before flipping):
  #   - GitHub App nixbot-codebam created with homepage
  #     https://ci.codebam.ca, webhook
  #     https://ci.codebam.ca/webhooks/github (Active), the five
  #     subscribed events, and the minimal permissions in the App.
  #   - Installed on codebam/nixos only (verified via installation API).
  #   - DNS ci.codebam.ca -> hermes-telegram-server tunnel (proxied
  #     CNAME) and cloudflared ingress -> 127.0.0.1:8010.
  #   - sops keys nixbot-github-app-key / nixbot-github-webhook-secret /
  #     nixbot-oauth-client-id hold the staged files from
  #     ~/nixbot-secrets on nixos-desktop.
  #   - OAuth login wired 2026-12-21 (sops nixbot-oauth-secret +
  #     github.oauthId/oauthSecretFile together).
  #   - First-run project enablement happens in the web UI as admin, or
  #     via the legacy `build-with-buildbot` topic import on an empty DB.
  # ---------------------------------------------------------------------
}
