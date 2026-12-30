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
        allowUnfreePredicate =
          let
            unfreeSet = builtins.listToAttrs (
              map (name: {
                inherit name;
                value = true;
              }) config.unfreePackages
            );
          in
          pkg: builtins.hasAttr (lib.getName pkg) unfreeSet;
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
            # Upstream llama.cpp with only the Vulkan backend enabled. The
            # nixpkgs default also compiles the ROCm backend; this host's
            # RX 7900 XTX runs through RADV/Vulkan, so drop ROCm to keep the
            # build lean. Upstream v1.2.0 compiles ggml-vulkan-shaderc via
            # FetchContent unless GGML_VULKAN_SHADERC_SOURCE_DIR is supplied;
            # nixpkgs omitted that flag, breaking sandboxed Vulkan builds.
            # Feed the exact sources.json tarballs offline (zero IFD).
            #
            # nixpkgs' derivation is the v1.2.0 tag; this override pins
            # llama.cpp master instead (v1.2.0 + post-release commits).
            # buildNumber/buildCommit are what `llama-server --version`,
            # /props and the web UI report; upstream takes them from git
            # (rev-list --count HEAD, short sha), which a tarball lacks, so
            # the package's let-bound constants are rewritten here too.
            llama-cpp-vulkan =
              let
                vulkanShadercSrc = prev.runCommand "llama-cpp-vulkan-shaderc-src" { } ''
                  mkdir -p "$out/third_party"/{glslang,spirv-tools,spirv-headers}
                  tar -xzf ${
                    prev.fetchurl {
                      url = "https://codeload.github.com/google/shaderc/tar.gz/b64fd42c4a2a9d501c47aca5d3571f7673a5e9cc";
                      sha256 = "b0f73c2f50df5f24e78fae6d04f1e95131c65ea3ea13fd8998a317a5d632a51f";
                    }
                  } --strip-components=1 -C "$out"
                  tar -xzf ${
                    prev.fetchurl {
                      url = "https://codeload.github.com/KhronosGroup/glslang/tar.gz/e1b562a8bed273a02f30b59b66a5d499793cede5";
                      sha256 = "907174a24713c6202c146f164bf81783f1fbc79c8cb821a30f18f159eb980312";
                    }
                  } --strip-components=1 -C "$out/third_party/glslang"
                  tar -xzf ${
                    prev.fetchurl {
                      url = "https://codeload.github.com/KhronosGroup/SPIRV-Tools/tar.gz/ef96ed763b43b59b33b31b362f09a02b729fa1c9";
                      sha256 = "82c62146083fd558735a3171cf97cfc47903ca7d368482e87f94bd44883c0f00";
                    }
                  } --strip-components=1 -C "$out/third_party/spirv-tools"
                  tar -xzf ${
                    prev.fetchurl {
                      url = "https://codeload.github.com/KhronosGroup/SPIRV-Headers/tar.gz/04fd3caa1e8267e4d95c806cad901181728e1006";
                      sha256 = "392f4801409aad9c4f1b77745f179952fd6264e4c8bd0fc1bc45dfa6807bf6d0";
                    }
                  } --strip-components=1 -C "$out/third_party/spirv-headers"
                '';
              in
              (prev.llama-cpp.override {
                vulkanSupport = true;
                rocmSupport = false;
              }).overrideAttrs
                (old: {
                  version = "1.2.0-unstable-2026-12-30";
                  src = prev.fetchFromGitHub {
                    owner = "ggml-org";
                    repo = "llama.cpp";
                    rev = "533fce6b4d613fcd1dc9ed64510d41608aee9cb7";
                    hash = "sha256-nONA8bRDbV09cq46pIOJvYD2ElUfJWtJF9wi4TAR2jM=";
                  };
                  nativeBuildInputs = (old.nativeBuildInputs or [ ]) ++ [ prev.python3 ];
                  cmakeFlags =
                    map (
                      flag:
                      if lib.hasPrefix "-DLLAMA_BUILD_NUMBER" flag then
                        lib.cmakeFeature "LLAMA_BUILD_NUMBER" "13811"
                      else if lib.hasPrefix "-DLLAMA_BUILD_COMMIT" flag then
                        lib.cmakeFeature "LLAMA_BUILD_COMMIT" "533fce6"
                      else
                        flag
                    ) (old.cmakeFlags or [ ])
                    ++ [ (lib.cmakeFeature "GGML_VULKAN_SHADERC_SOURCE_DIR" "${vulkanShadercSrc}") ];
                });

            # yt-dlp needs a JS runtime to solve YouTube's nsig challenge, and
            # nixpkgs defaults `jsRuntime` to deno -- 251 MB, pulled into this
            # closure transitively by mpv. quickjs-ng runs the same extractor
            # code in a few MB. Do not swap this for `javascriptSupport =
            # false`: that drops the runtime entirely and YouTube playback in
            # mpv fails on any nsig-protected video.
            yt-dlp = prev.yt-dlp.override { jsRuntime = prev.quickjs-ng; };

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
