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

  # Named by both the system gnupg.agent and codebam's home-manager one.
  pinentry-auto = pkgs.callPackage ./pinentry-auto.nix {
    terminal = pkgs.ghostty;
  };

  # Google's Antigravity CLI (`agy`). Closed-source Go binary from the
  # upstream release tarballs; the derivation tracks the upstream release
  # directly rather than a nixpkgs pin. See pkgs/antigravity-cli.nix.
  antigravity-cli = pkgs.callPackage ./antigravity-cli.nix { };

  # Moonshot AI's Kimi Code CLI (`kimi`), packaged from npm.
  kimi-code = pkgs.callPackage ./kimi-code.nix { };

  # DeepSeek Harness (`dsh`), the agent harness behind the dsh-web UI. Built
  # from the GitHub release tag in pkgs/dsh.nix.
  dsh = pkgs.callPackage ./dsh.nix { };

  # Local AI source-code security scanner (github:openhackai/OpenHack):
  # official standalone release binary, desktop-only. See pkgs/openhack.nix.
  openhack = pkgs.callPackage ./openhack.nix { };

  # Private web browser based on Chromium/ungoogled-chromium
  # (github:imputnet/helium-linux), packaged from its official release .deb.
  # See pkgs/helium.nix.
  helium = pkgs.callPackage ./helium.nix { };

  # Zero-dependency C++23 CLI + MCP server that hands coding agents a ranked,
  # deterministic call-graph map of a repo. All deps vendored in-tree, so the
  # build needs no network; the binary installs with `--component ripwire`, and
  # that component also stages skills/ + hooks/ under share/ripwire, mirroring
  # upstream's install.sh.
  ripwire = pkgs.callPackage ./ripwire.nix { };

  # Local AI-native search engine, agent memory, and MCP server. Prebuilt
  # static musl release binary (includes proprietary XERJ Query-1 crates for
  # `/_facts` and `xerj_facts_ask`). See pkgs/xerj.nix.
  xerj = pkgs.callPackage ./xerj.nix { };

  # XERJ Query-1 model bundle (`xerj-model-bundle-v1`), passed to the xerj
  # daemon via `--facts-model-dir`. See pkgs/xerj-model-bundle.nix.
  xerj-model-bundle = pkgs.callPackage ./xerj-model-bundle.nix { };

  # Stdio -> Streamable HTTP MCP bridge for Agentic Inbox / mailflare
  # (mcp-bridge.mjs + mcp-tool-manifest.json), consumed by home/email-mcp.nix
  # so every host gets the bridge declaratively without a local repo checkout.
  email-mcp = pkgs.callPackage ./email-mcp.nix { };

  # nspady's Google Calendar MCP server (@cocal/google-calendar-mcp): the
  # stdio server behind the google-calendar tools the harnesses mount. The
  # registry tarball ships a prebuilt build/ and no lockfile, so like
  # zvec-grep the derivation vendors the upstream tag's package-lock.json.
  google-calendar-mcp = pkgs.callPackage ./google-calendar-mcp.nix { };

  # Filesystem-native Obsidian MCP server (v2.0.1): the stdio server behind
  # the desktop agents' `obsidian` tools, built from the upstream tag with its
  # lockfile. See home/obsidian-mcp.nix.
  obsidian-mcp = pkgs.callPackage ./obsidian-mcp.nix { };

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

  # Viewport control modules for the MCP server below. Drives the compositor
  # through the session's own `viewport msg` client (the only client the
  # control socket trusts for synthetic input) and captures through grim;
  # mcp-viewport reuses its src/ (the dsh harness was removed in ed88aa5).
  dsh-tool-viewport = pkgs.callPackage ./dsh-tool-viewport.nix { };

  # The desktop control as a standard MCP stdio server, for harnesses that
  # cannot load dsh plugins (dsh itself was removed in ed88aa5). It reuses
  # the pinned dsh-tool-viewport protocol modules; only the transport and
  # result shapes differ. See pkgs/mcp-viewport.nix.
  mcp-viewport = pkgs.callPackage ./mcp-viewport.nix { inherit dsh-tool-viewport; };

  # Persistent bridge: `viewport mcp` on ONE control-socket connection for the
  # whole session, launched from the live system path so /proc/<pid>/exe
  # attestation accepts it. The Node server above stays buildable for one cycle
  # as the fallback (home/viewport-mcp.nix's nodeServer flag).
  viewport-mcp-bridge = pkgs.callPackage ./viewport-mcp-bridge.nix { };

  # Personal quantum Universe Splitter CLI (github:codebam/usplit). home/home.nix
  # wraps the binary so QUFLIP_API_KEY is read from /run/secrets/quflip-api-key
  # at runtime rather than baked into the store.
  usplit = pkgs.callPackage ./usplit.nix { };

  # Minimal, read-only terminal Kanban board viewer for Hermes
  # (github:codebam/hermes-kanban-view). Installed alongside Hermes in
  # home/hermes.nix so every Hermes host gets `hermes-kanban-view` on PATH.
  hermes-kanban-view = pkgs.callPackage ./hermes-kanban-view.nix { };

  # YouTube live chat in the terminal (github:codebam/ytlive, private repo).
  # Reads any public livestream over InnerTube and sends messages with the
  # browser's existing YouTube cookies. Installed in home/home.nix.
  ytlive = pkgs.callPackage ./ytlive.nix { };

  # audio.cpp (github:0xShug0/audio.cpp): C++/ggml audio inference runtime,
  # built with only the tinyasr family -- the local GGUF ASR behind
  # the Hermes tinyasr provider and tinyasr-dictate. See pkgs/audio-cpp.nix.
  audio-cpp = pkgs.callPackage ./audio-cpp.nix { };

  # TinyASR speech-to-text wrapper (pkgs/tinyasr/tinyasr.py) used by the
  # standalone tinyasr-dictate app for batch and live transcription.
  tinyasr = pkgs.callPackage ./tinyasr.nix { inherit audio-cpp; };

  # Pirate Face CLI (github:pirateface/pirateface_cli): BitTorrent download
  # and seeding of Hugging Face models; provides `pf` and runs the smart-seed
  # daemon that replaced openface-seed (python313: upstream requires <3.14).
  pirateface = pkgs.callPackage ./pirateface.nix { };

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

  # yubikey-agent v0.2.0: nixpkgs is still on 0.1.6, which predates
  # post-quantum hybrid keys (ssh-mldsa44-ed25519 / ssh-mldsa87-p384).
  yubikey-agent = pkgs.callPackage ./yubikey-agent.nix { };
}
