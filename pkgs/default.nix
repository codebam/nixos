# Every local derivation, defined once and read by both consumers: the NixOS
# overlay in modules/system/nixpkgs.nix and the flake's `packages` output.
# Two callPackages would be two derivations for the same tool, and pinentry's
# `pinentry-program` is a store path, so they must resolve to the same one.
#
# Import with a pkgs whose `callPackage` resolves the dependencies:
#
#   import ./pkgs { pkgs = final; }        # inside an overlay
#   import ./pkgs { pkgs = ...; }          # from flake.nix
#
# `voxtype-plainify.nix` is deliberately absent: it is not a derivation, it
# returns the sed program string that home/voxtype.nix wraps itself.
# `prev` is the pre-overlay nixpkgs set. It is only needed by wrappers that
# re-export a nixpkgs package under the same attribute name, so they can name
# the original instead of recursing into the wrapper being defined.
{
  pkgs,
  prev ? pkgs,
}:
rec {
  # Home-manager both installs this and names it in a tmux popup binding.
  agent-overview = pkgs.callPackage ./agent-overview.nix { };

  # Vendor ships a prebuilt Wails + WebKitGTK tarball, no nixpkgs package.
  # Not installed right now; the CLI is.
  sigmashake-desktop = pkgs.callPackage ./sigmashake-desktop.nix { };

  # Named by both the system gnupg.agent and codebam's home-manager one.
  pinentry-auto = pkgs.callPackage ./pinentry-auto.nix {
    terminal = pkgs.ghostty;
  };

  # Official CLI from https://sigmashake.com/install (static Go binary).
  ssg = pkgs.callPackage ./ssg.nix { };

  # Google's Antigravity CLI (`agy`). Closed-source Go binary from the
  # upstream release tarballs; the derivation tracks the upstream release
  # directly rather than a nixpkgs pin. See pkgs/antigravity-cli.nix.
  antigravity-cli = pkgs.callPackage ./antigravity-cli.nix { };

  # Zero-dependency C++23 CLI + MCP server that hands coding agents a ranked,
  # deterministic call-graph map of a repo. All deps vendored in-tree, so the
  # build needs no network; the binary installs with `--component ripwire`, and
  # that component also stages skills/ + hooks/ under share/ripwire, mirroring
  # upstream's install.sh.
  ripwire = pkgs.callPackage ./ripwire.nix { };

  # npm CLI (@zvec/zvec-grep) with no nixpkgs package. Since 0.3.0 the tarball
  # is a Rust native-binary wrapper: its postinstall materializes the platform
  # binary from an exact-version optional dependency, and it ships no lockfile
  # (the tag's root lockfile is the old TypeScript tree's), so the derivation
  # vendors a generated production lockfile like pkgs/cf.nix does. See
  # pkgs/zvec-grep.nix for why the install script must run.
  zvec-grep = pkgs.callPackage ./zvec-grep.nix { };

  # Stdio -> Streamable HTTP MCP bridge for Agentic Inbox / mailflare
  # (mcp-bridge.mjs + mcp-tool-manifest.json), consumed by home/email-mcp.nix
  # so every host gets the bridge declaratively without a local repo checkout.
  email-mcp = pkgs.callPackage ./email-mcp.nix { };

  # nspady's Google Calendar MCP server (@cocal/google-calendar-mcp): the
  # stdio server behind the google-calendar tools the harnesses mount. The
  # registry tarball ships a prebuilt build/ and no lockfile, so like
  # zvec-grep the derivation vendors the upstream tag's package-lock.json.
  google-calendar-mcp = pkgs.callPackage ./google-calendar-mcp.nix { };

  # Cloudflare's agentic CLI (npm `cf`, open beta): every Cloudflare API
  # operation plus Workers projects. The registry tarball ships no lockfile
  # and unpublishable devDependencies, so the derivation vendors a production
  # lockfile; see pkgs/cf.nix.
  cf = pkgs.callPackage ./cf.nix { };

  # Microsoft's Playwright MCP server, wrapped around the nixpkgs package so
  # it uses the Chromium-only browser farm instead of the all-browser farm
  # (which on older pins tries and fails to build playwright-webkit). See
  # pkgs/playwright-mcp.nix.
  playwright-mcp = pkgs.callPackage ./playwright-mcp.nix {
    base = prev.playwright-mcp;
  };

  # mcp-proxy is the stdio->HTTP bridge in front of the shared agent-memory
  # server, so a broken build here breaks every harness. Its 0.13.0 release
  # requires mcp<2 and imports APIs mcp 2.x deleted, while this pin's
  # python3Packages.mcp is 2.2.0 -- the build dies in pythonRuntimeDepsCheck
  # ("mcp<2,>=1.27.1 not satisfied by version 2.2.0"). Relaxing that check
  # would build and then fail at import, so rebuild it against a 1.x mcp
  # instead, which is what nixpkgs did upstream (NixOS/nixpkgs#578877). Both
  # halves live here because the pin predates that fix; see pkgs/mcp-1.nix.
  mcp-proxy = prev.mcp-proxy.overridePythonAttrs (_: {
    dependencies = [
      prev.python3Packages.httpx-auth
      (prev.python3Packages.callPackage ./mcp-1.nix { })
      prev.python3Packages.uvicorn
    ];
  });

  # DeepSeek Harness CLI (@deepseek-ai/dsh). The 0.2.2-rc.2 release was never
  # published to npm, so the derivation builds the release tarballs from the
  # GitHub tag and installs those; it also wraps the bin to start node with
  # --expose-internals (its HMR plugin requires it). See pkgs/dsh.nix.
  dsh = pkgs.callPackage ./dsh.nix { };

  # @xmanrui/dsh-im: the npm IM bridge (Telegram, WhatsApp, Slack, ...).
  # The registry ships prebuilt lib/ and no lockfile; pkgs/dsh-im.nix vendors
  # the lock and packages the full runtime dependency tree for the dsh web
  # profile. home/agents.nix stages it into $DSH_HOME.
  dsh-im = pkgs.callPackage ./dsh-im.nix { };

  # Appservice webhook bridge for the Matrix channel. Replaces dsh-im's
  # /sync-based Matrix transport so the homeserver pushes events instead.
  matrix-bridge = pkgs.callPackage ./matrix-bridge.nix { };

  # dsh's model-facing Nushell (`nu`) tool. It consumes the existing ctx.shell
  # provider (bash-sandbox in dsh's built-in world), so the stock bash tool and
  # execution world stay mounted; home/agents.nix copies it into $DSH_HOME next
  # to the profile's node_modules. Pinned in its own repository so it stays
  # independently publishable to npm.
  dsh-tool-nu = pkgs.callPackage ./dsh-tool-nu.nix { };

  # dsh's model-facing Viewport tool. It drives the compositor through the
  # session's own `viewport msg` client (the only client the control socket
  # trusts for synthetic input) and captures through grim; home/agents.nix
  # copies it into $DSH_HOME next to the profile's node_modules.
  dsh-tool-viewport = pkgs.callPackage ./dsh-tool-viewport.nix { };

  # The same desktop control as a standard MCP stdio server, so the harnesses
  # that cannot load dsh plugins get computer use too. It reuses the pinned
  # dsh-tool-viewport protocol modules; only the transport and result shapes
  # differ. See pkgs/mcp-viewport.nix.
  mcp-viewport = pkgs.callPackage ./mcp-viewport.nix { inherit dsh-tool-viewport; };

  # OpenCode's v2 CLI from npm (@opencode/cli, installed as `opencode`): the
  # derivation pins the registry's per-platform binary tarballs directly.
  opencode-cli = pkgs.callPackage ./opencode-cli.nix { };

  # The v2 desktop that pairs with that CLI and hosts the browser the agent's
  # browser.* tools attach to. Upstream ships it as a prebuilt AppImage; see
  # pkgs/opencode-desktop-beta.nix.
  opencode-desktop-beta = pkgs.callPackage ./opencode-desktop-beta.nix { };

  # Qwen Code CLI: nixpkgs' package rebuilt from QwenLM/qwen-code main (the
  # pin carries 0.26.7). See pkgs/qwen-code.nix.
  qwen-code = pkgs.callPackage ./qwen-code.nix { base = prev.qwen-code; };

  # Personal quantum Universe Splitter CLI (github:codebam/usplit). home/home.nix
  # wraps the binary so QUFLIP_API_KEY is read from /run/secrets/quflip-api-key
  # at runtime rather than baked into the store.
  usplit = pkgs.callPackage ./usplit.nix { };

  # Polarium Code desktop app. The vendor ships only an AppImage and gates the
  # download behind an account, so there is no URL to pin a hash against:
  # pkgs/polariumcode wraps the AppImage kept at ~/Downloads and extracts it to
  # the user cache at first start (see that file for why it cannot be a plain
  # store fetch).
  polariumcode = pkgs.callPackage ./polariumcode { };

  # Rebuild sequoia-sq against OpenSSL 3.5+ instead of nixpkgs' default Nettle
  # 3.10 backend so OpenPGP v6 post-quantum algorithms (ML-DSA-65+Ed25519 and
  # ML-KEM-768+X25519) are enabled. Dev-dependencies hardcode crypto-nettle, so
  # doCheck is disabled; versionCheckHook still verifies the OpenSSL backend.
  sequoia-sq = prev.sequoia-sq.overrideAttrs (old: {
    cargoBuildFlags = (old.cargoBuildFlags or [ ]) ++ [
      "--no-default-features"
      "--features"
      "crypto-openssl,dane-client"
    ];
    doCheck = false;
  });

  # Git gpg.program shim that delegates commit/tag signing and verification to
  # sequoia-sq (ML-DSA-65+Ed25519) without GnuPG 2.4's gpg-agent.
  sq-git-gpg = pkgs.callPackage ./sq-git-gpg.nix { inherit sequoia-sq; };

  # Static build of deepseek-ai/chat-demo patched for local llama-server router
  # mode (/v1/models selector + /v1/messages with enable_thinking kwargs).
  deepseek-chat-demo = pkgs.callPackage ./deepseek-chat-demo.nix { };
}
