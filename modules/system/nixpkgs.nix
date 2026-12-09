{
  lib,
  config,
  ...
}:
{
  # The list itself lives in unfree.nix at the repo root, shared with the
  # flake's `packages` output so the two cannot disagree about what is allowed.
  # The binary cache uploader reads this option and must not push any of them
  # to a public bucket.
  options.unfreePackages = lib.mkOption {
    type = lib.types.listOf lib.types.str;
    default = import ../../pkgs/unfree.nix;
    description = "Unfree package names this system is allowed to build.";
  };

  config = {
    nixpkgs = {
      config = {
        # checkMeta = true;
        # showDerivationWarnings = [ "maintainerless" ];
        allowUnfreePredicate = pkg: builtins.elem (lib.getName pkg) config.unfreePackages;
      };
      overlays = [
        # Local derivations are defined once in pkgs/default.nix, shared with
        # the flake's `packages` output. Installing them here as well means
        # home-manager (useGlobalPkgs) and the system name the same store
        # paths.
        (
          final: prev:
          (import ../../pkgs {
            pkgs = final;
            inherit prev;
          })
          // {
            # nixpkgs ships 0.40.16, while 0.40.17 moves its pinned llama.cpp
            # from b12177 to b12257. postPatch asserts that pin, so src,
            # vendorHash and both passthru llama.cpp attributes have to move
            # together. The desktop serves Ollama through the Vulkan/RADV
            # backend rather than the ROCm one selected by config.rocmSupport.
            ollama-vulkan = prev.ollama-vulkan.overrideAttrs (old: {
              version = "0.40.17";
              src = prev.fetchFromGitHub {
                owner = "ollama";
                repo = "ollama";
                tag = "v0.40.17";
                hash = "sha256-PyZVSRttWuHG8zrEuKo3Q1r6O1SI8whj1IJV32cHmcU=";
              };
              vendorHash = "sha256-1mzJrZUHH2ouP6I+LVojHbft7No5AumqKZVq0I/Ubsg=";
              passthru = old.passthru // {
                llamaCppVersion = "b12257";
                llamaCppSrc = prev.fetchFromGitHub {
                  owner = "ggml-org";
                  repo = "llama.cpp";
                  tag = "b12257";
                  hash = "sha256-lOtgL6pGoDaf5wK2y37AyycU0J4BoYvxfVl1h28HbUU=";
                };
              };
              __intentionallyOverridingVersion = true;
            });

            # Forked from HarshaVardhan3002/ROCmFPX (qwen4 / b12843) on branch
            # qwen4-amd-perf: adds Vulkan ggml_get_src_scale support & SCALE0_BYID
            # folding for ROCmFP4_FAST / Q6_0_ROCMFPX, Q6_0_ROCMFPX mul_mat_vecq
            # integer dot product, fused Q4_0_ROCMFP4_FAST MOE_UP_GATE_GLU,
            # #33710 SIGMOID->SCALE->HC_POST fusion, #30738 q4_0 KV FA transpose,
            # plus RDNA3 Qwen4 kernels (LIGHTNING_INDEXER decode + KHR_coopmat
            # WMMA, vectorized TOP_K_MASK, radix-select large-k TOP_K, and GQA
            # sparse FA prefill). Override rocmSupport = false so the desktop's
            # config.rocmSupport = true does not compile ROCm alongside Vulkan.
            llama-cpp-vulkan =
              (prev.llama-cpp.override {
                vulkanSupport = true;
                rocmSupport = false;
              }).overrideAttrs
                (_old: {
                  version = "b12843-rocmfpx-qwen4-amd";
                  src = prev.fetchFromGitHub {
                    owner = "codebam";
                    repo = "ROCmFPX";
                    rev = "ebb23745866301f61343961e5a1088ec6e6eec7d";
                    hash = "sha256-gLbGrBIcSiM1uSCjSvUskBoQXvh9Q8jN952XatvuULM=";
                  };
                  npmDepsHash = "sha256-ogXf1Ay3TnCLbkMcXVHdZhxL3PzJdlMT+RyXpcy/Qrw=";
                  # Upstream b12843 (base of HarshaVardhan3002/ROCmFPX) fails
                  # test-chat and test-llama-context in CTest; Vulkan kernels
                  # are verified directly on the RX 7900 XTX.
                  doCheck = false;
                  __intentionallyOverridingVersion = true;
                });

            # yt-dlp needs a JS runtime to solve YouTube's nsig challenge, and
            # nixpkgs defaults `jsRuntime` to deno -- 251 MB, pulled into this
            # closure transitively by mpv. quickjs-ng runs the same extractor
            # code in a few MB. Do not swap this for `javascriptSupport =
            # false`: that drops the runtime entirely and YouTube playback in
            # mpv fails on any nsig-protected video.
            yt-dlp = prev.yt-dlp.override { jsRuntime = prev.quickjs-ng; };

            # Discord 1.0.171 migrated Linux from the legacy moduleUpdater
            # (which read ~/.config/discord/<ver>/modules/installed.json and
            # honored SKIP_MODULE_UPDATE) to the native Rust updater
            # (updater.node). nixpkgs still stages modules into ~/.config via
            # discord-stage-modules, so when updater.node fails to initialize
            # against the read-only Nix store rootPath, bundle.js falls back
            # to registerLocalModulePaths(buildInfo), which is a no-op unless
            # build_info.json sets standaloneModules (or localModulesRoot),
            # leaving globalPaths empty and crashing on `requireNative
            # ("discord_desktop_core")`. Setting disableUpdater +
            # standaloneModules and symlinking resources/standalone_modules to
            # ../modules lets Discord resolve the Nix-packaged modules
            # directly. Drop this once nixpkgs' discord/linux.nix handles the
            # new updater.
            discord =
              let
                unwrappedDiscord = prev.discord.passthru.unwrappedDiscord.overrideAttrs (old: {
                  nativeBuildInputs = (old.nativeBuildInputs or [ ]) ++ [ prev.jq ];
                  postInstall = ''
                    ${old.postInstall or ""}
                    jq '. + { disableUpdater: true, standaloneModules: true }' \
                      $out/opt/Discord/resources/build_info.json \
                      > $out/opt/Discord/resources/build_info.json.tmp
                    mv $out/opt/Discord/resources/build_info.json.tmp \
                      $out/opt/Discord/resources/build_info.json
                    ln -s ../modules $out/opt/Discord/resources/standalone_modules
                  '';
                });
              in
              prev.discord.override { inherit unwrappedDiscord; };

            # Prebuilt Electron instead of source builds: upstream binaries
            # are trusted here to avoid compiling Chromium per Electron
            # major. Revisit if reproducibility of the desktop closure
            # matters more than the build time this saves.
            electron = prev.electron-bin;
            electron-unwrapped = prev.electron-bin;
            electron_41 = prev.electron_41-bin;
            electron_40 = prev.electron_40-bin;
            xdg-desktop-portal-wlr = prev.xdg-desktop-portal-wlr.overrideAttrs (oldAttrs: {
              buildInputs = oldAttrs.buildInputs ++ [ prev.wmenu ];
              postInstall = ''
                ${oldAttrs.postInstall or ""}
                wrapProgram $out/libexec/xdg-desktop-portal-wlr \
                  --prefix PATH : ${lib.makeBinPath [ prev.wmenu ]}
              '';
            });

            # nyx's `helix_git` builds its grammar farm from languages.json,
            # straight from each grammar's pinned revision. Its tree-sitter-perl
            # pin (72a08a49, 2024-10-07) predates upstream's bsearch fix
            # (18d659f9, which moved the vendored bsearch into a header) and its
            # src/bsearch.c does not compile against glibc 2.44's C23
            # declarations ("expected identifier or '(' before '_Generic'").
            # nixpkgs patches the same revision the same way inside its own
            # helix package; nyx's separate build path misses it, and the whole
            # home closure -- including the desktop's nightly auto-upgrade --
            # stops on this one grammar. Delete this once the languages.json
            # pin moves past 18d659f9.
            tree-sitter = prev.tree-sitter // {
              buildGrammar =
                args:
                let
                  drv = prev.tree-sitter.buildGrammar args;
                in
                if (args.language or "") == "perl" then
                  drv.overrideAttrs (old: {
                    postPatch = ''
                      ${old.postPatch or ""}
                      if [ -e src/bsearch.c ]; then
                        rm src/bsearch.c
                        substituteInPlace src/tsp_unicode.h \
                          --replace-fail '#include "bsearch.c"' ""
                      fi
                    '';
                  })
                else
                  drv;
            };
          }
        )
      ];
    };
  };
}
