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
            # build lean. Upstream v1.1.1 carries the qwen4exp, nanbeige, and
            # Muse Glimmer 1.0-1.5 text architectures we serve.
            llama-cpp-vulkan = prev.llama-cpp.override {
              vulkanSupport = true;
              rocmSupport = false;
            };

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
