{
  description = "NixOS configuration";

  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs/nixos-unstable";
    # Follow the host nixpkgs/home-manager instead of letting chaotic resolve
    # its own: otherwise the lock carries a second nixpkgs (a release tarball
    # node) and a second home-manager, which doubles evaluation and can skew
    # chaotic's packages against the host's nixpkgs.
    chaotic = {
      url = "github:chaotic-cx/nyx/nyxpkgs-unstable";
      inputs = {
        nixpkgs.follows = "nixpkgs";
        home-manager.follows = "home-manager";
      };
    };
    home-manager = {
      url = "github:nix-community/home-manager";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    disko = {
      url = "github:nix-community/disko";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    lanzaboote = {
      url = "github:nix-community/lanzaboote";
      inputs = {
        nixpkgs.follows = "nixpkgs";
        rust-overlay.follows = "rust-overlay";
      };
    };
    rust-overlay = {
      url = "github:oxalica/rust-overlay";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    sops-nix = {
      url = "github:Mic92/sops-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # Hermes Agent as a buildable package. Every fleet host runs this Nix-built
    # package (no writable checkout or self-updater). Deliberately NOT following
    # our nixpkgs: upstream's build patches patchelf (their `patchelfFixed`), and
    # the patch only applies to the patchelf its own lock resolves (0.19.2). Our
    # pin resolves 0.15.2, where the hunk offsets do not match and the build fails
    # outright.
    # Hermes tracks upstream `main` directly (canary tags were dated
    # prerelease snapshots of it). The lock rev is rolled every four
    # hours by the hermes-main-build timer on nixos-server (lock-only:
    # fetch, commit, push when changed — no builds on schedule; switches
    # and nixbot CI verify). Version stamping no longer reads the URL
    # ref (see hermesPinVersion in home/hermes.nix): upstream's pyproject
    # version is the only parseable base the plugin gates accept.
    hermes-agent = {
      url = "github:NousResearch/hermes-agent/main";
      # Keep nixpkgs separate (upstream patches patchelf 0.19.2; root has 0.15.2).
      inputs = {
        flake-parts.follows = "stylix/flake-parts";
        home-manager.follows = "home-manager";
      };
    };
    stylix = {
      url = "github:danth/stylix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    preservation.url = "github:nix-community/preservation";
    nix-index-database = {
      url = "github:nix-community/nix-index-database";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # Pinned to an Aug 2025 revision (update deliberately: upstream breaks
    # the nixos module options every few months; change the revision, run
    # `nix flake update lsfg-vk-flake`, and rebuild the Deck to verify).
    lsfg-vk-flake = {
      url = "github:pabloaul/lsfg-vk-flake/62aadfc844b2002abe47cbbc9dfd028033376248";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    sops-pass = {
      url = "github:codebam/sops-pass";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    ember-stt = {
      url = "github:codebam/ember-stt";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    hermes-ember-stt = {
      url = "github:codebam/hermes-ember-stt";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    hermes-memory-xerj = {
      url = "github:codebam/hermes-memory-xerj";
      flake = false;
    };
    artery = {
      url = "github:codebam/artery";
      inputs = {
        nixpkgs.follows = "nixpkgs";
        flake-utils.inputs.systems.follows = "stylix/systems";
      };
    };
    viewport = {
      url = "github:codebam/viewport/blood";
      inputs = {
        nixpkgs.follows = "nixpkgs";
        flake-utils.inputs.systems.follows = "stylix/systems";
      };
    };
    # Discord Phoenix + Sunbird, configured through the Home Manager module.
    # Temporarily pinned to 1b87ff8186: upstream 44d32cfde5 ("plugins: update
    # Sunbird") broke nixcord's external-launcher.patch against
    # crates/ui-desktop/src/lib.rs (Hunk #1 FAILED at 561). Drop the rev pin
    # once upstream fixes the patch.
    nixcord = {
      url = "github:4evy/nixcord/1b87ff818652c09ed04ee02eec95c546bc851aef";
      inputs = {
        nixpkgs.follows = "nixpkgs";
        home-manager.follows = "home-manager";
        nixpkgs-ci.follows = "nixcord/nixpkgs-packages";
      };
    };
    # CurseForge desktop app for nixos-desktop only.
    curseforge = {
      url = "github:spitfire05/curseforge-appimage-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # Self-hosted nixbot CI (Mic92/nixbot), enabled on nixos-server only
    # (persistent-server/configuration/nixbot.nix, ci.codebam.ca via tunnel):
    # upstream is pre-1.0 and breaks module options between revisions, so
    # pin the exact rev and bump deliberately with a rebuild to verify.
    # Rev is upstream HEAD at declaration time (2026-12-03). Follow the
    # host nixpkgs so the module evaluates against the fleet's nixpkgs.
    nixbot = {
      url = "github:Mic92/nixbot/21b4bfd2c669e576d98c4ebe7587671d1c4c59fc";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    inputs@{ nixpkgs, ... }:
    let
      inherit (inputs.chaotic.vendored) jovian;
      forAllSystems =
        functionProvidedToForAllSystems:
        # Only the architectures this flake actually defines hosts for: every
        # extra system here is another full nixpkgs evaluation for devShells,
        # the formatter and checks.
        nixpkgs.lib.genAttrs [
          "x86_64-linux"
        ] (system: functionProvidedToForAllSystems nixpkgs.legacyPackages.${system});

      # Unfree names the hosts permit, from the single shared list. The
      # standalone `packages` output below needs the same predicate: three
      # local derivations (antigravity-cli, xerj, xerj-model-bundle) are unfree,
      # and `nix flake check` forces every package, so without it the output
      # would refuse to even evaluate. The predicate is eval-only, so the store
      # paths stay identical to the ones the hosts install.
      unfreePackages = import ./pkgs/unfree.nix;
      unfreeSet = builtins.listToAttrs (
        map (name: {
          inherit name;
          value = true;
        }) unfreePackages
      );

      # Like forAllSystems, but evaluating under that unfree predicate.
      forAllSystemsUnfree =
        functionProvidedToForAllSystems:
        nixpkgs.lib.genAttrs
          [
            "x86_64-linux"
          ]
          (
            system:
            functionProvidedToForAllSystems (
              import nixpkgs {
                inherit system;
                config.allowUnfreePredicate = pkg: builtins.hasAttr (nixpkgs.lib.getName pkg) unfreeSet;
              }
            )
          );

      # Helper function to define standard NixOS systems (Desktop, Laptop, Steamdeck)
      mkNixosSystem =
        {
          system,
          extraModules ? [ ],
        }:
        nixpkgs.lib.nixosSystem {
          # Pass all flake inputs to NixOS modules
          specialArgs = { inherit inputs; };
          modules = [
            # The platform, set modularly: `system` as a nixosSystem argument
            # is legacy and warns. mkDefault leaves the host's
            # hardware-configuration free to name it.
            { nixpkgs.hostPlatform = nixpkgs.lib.mkDefault system; }
            inputs.disko.nixosModules.disko
            # Configured in modules/system/boot.nix, next to the systemd-boot
            # options it overrides.
            inputs.lanzaboote.nixosModules.lanzaboote
            inputs.preservation.nixosModules.default
            inputs.stylix.nixosModules.stylix
            inputs.sops-nix.nixosModules.sops
            inputs.home-manager.nixosModules.home-manager
            inputs.nix-index-database.nixosModules.nix-index
            inputs.chaotic.nixosModules.default
            # lsfg-vk intentionally not here: Steam Deck only, added
            # per-host below so other hosts skip the input entirely.
            ./modules
            {
              home-manager = {
                useGlobalPkgs = true;
                useUserPackages = true;
                # On file collision, move the existing file to <path>.hm-backup
                # and activate over it; clobber old backups instead of failing.
                backupFileExtension = "hm-backup";
                overwriteBackup = true;
                extraSpecialArgs = { inherit inputs; };
                users.codebam = {
                  imports = [
                    ./home
                  ];
                };
                sharedModules = [
                  inputs.sops-nix.homeManagerModules.sops
                  inputs.nixcord.homeModules.nixcord
                ];
              };
            }
          ]
          ++ extraModules;
        };

    in
    {
      # Each local derivation on its own, so anyone can install one without
      # adopting a host:
      #   nix run   github:codebam/nixos#ripwire
      #   nix profile install github:codebam/nixos#xerj
      packages = forAllSystemsUnfree (pkgs: import ./pkgs { inherit pkgs; } // { });

      # For a NixOS config or another flake that wants the same definitions as
      # `pkgs.<name>`:
      #   nixpkgs.overlays = [ inputs.nixos.overlays.default ];
      overlays.default =
        final: prev:
        import ./pkgs {
          pkgs = final;
          inherit prev;
        };

      devShells = forAllSystems (pkgs: {
        default = pkgs.mkShell {
          buildInputs = with pkgs; [
            # `nix develop` execs whatever `bash` PATH resolves to, and the
            # stdenv default is built --disable-readline --disable-progcomp.
            # Without this, ~/.bashrc breaks and starship's PS1 escapes leak.
            bashInteractive
            nil
            nixd
            nixfmt
            statix
            deadnix
          ];
        };
      });

      formatter = forAllSystems (pkgs: pkgs.nixfmt-tree);

      # `nix flake check` builds every host, so eval breakage is caught before
      # a rebuild rather than during one.
      checks = forAllSystems (
        pkgs:
        let
          inherit (pkgs.stdenv.hostPlatform) system;
          # Keep a check's build to hosts on the same system, so adding an
          # aarch64 host later does not make the x86_64 pass try to build it.
          hostsFor = nixpkgs.lib.filterAttrs (
            _: cfg: cfg.config.nixpkgs.hostPlatform.system == system
          ) inputs.self.nixosConfigurations;
        in
        nixpkgs.lib.mapAttrs (_: cfg: cfg.config.system.build.toplevel) hostsFor
        // {
          lint =
            let
              # Only the .nix files, plus statix.toml which statix reads for
              # its ignore list. `${./.}` would be the whole worktree, so the
              # check rebuilt whenever a wallpaper or the README changed --
              # neither of which statix, deadnix or nixfmt ever looks at.
              inherit (nixpkgs.lib) fileset;
              src = fileset.toSource {
                root = ./.;
                fileset = fileset.unions [
                  (fileset.fileFilter (file: file.hasExt "nix") ./.)
                  ./statix.toml
                ];
              };
            in
            pkgs.runCommand "lint"
              {
                nativeBuildInputs = [
                  pkgs.statix
                  pkgs.deadnix
                  pkgs.nixfmt
                ];
              }
              ''
                cd ${src}
                deadnix --fail .
                statix check .
                # nixfmt-tree is the flake formatter; nixfmt --check is that
                # formatter's read-only mode, so `nix fmt` cannot drift from
                # what this check accepts.
                find . -name '*.nix' -print0 | xargs -0 nixfmt --check
                touch $out
              '';

          # pkgs/ is a standalone flake with its own lock, but its comment and
          # the README promise that a package builds identically from either
          # flake. Same nixpkgs revision is what makes that true; fail the
          # moment the two locks drift instead of letting the promise rot.
          lock-sync = pkgs.runCommand "lock-sync" { nativeBuildInputs = [ pkgs.jq ]; } ''
            root=$(jq -r '.nodes.root.inputs.nixpkgs as $n | .nodes[$n].locked.rev' ${./flake.lock})
            standalone=$(jq -r '.nodes.root.inputs.nixpkgs as $n | .nodes[$n].locked.rev' ${./pkgs/flake.lock})
            if [ "$root" != "$standalone" ]; then
              echo "pkgs/flake.lock nixpkgs $standalone != parent flake.lock $root" >&2
              echo "sync it with: (cd pkgs && nix flake update --reference-lock-file ../flake.lock)" >&2
              exit 1
            fi
            touch $out
          '';
        }
      );

      nixosConfigurations = {
        nixos-desktop = mkNixosSystem {
          system = "x86_64-linux";
          extraModules = [
            ./desktop/configuration
            ./desktop-laptop/configuration
            {
              home-manager.users.codebam.imports = [
                ./desktop/home.nix
                ./desktop-laptop/home.nix
              ];
              home-manager.users.makano.imports = [ ./desktop/makano-home.nix ];
            }
          ];
        };
        nixos-laptop = mkNixosSystem {
          system = "x86_64-linux";
          extraModules = [
            ./laptop/configuration
            ./desktop-laptop/configuration
            {
              home-manager.users.codebam.imports = [
                ./laptop/home.nix
                ./desktop-laptop/home.nix
              ];
            }
          ];
        };
        nixos-steamdeck = mkNixosSystem {
          system = "x86_64-linux";
          extraModules = [
            jovian.nixosModules.default
            inputs.lsfg-vk-flake.nixosModules.default
            ./steamdeck/configuration
            { home-manager.users.codebam.imports = [ ./steamdeck/home.nix ]; }
          ];
        };
        # Minimal headless ephemeral compute host for Vultr KVM, spun up on the
        # fly with nixos-anywhere (no snapshot). Composed directly rather than
        # via mkNixosSystem so lanzaboote, preservation, stylix, chaotic,
        # and the desktop ./home tree stay out of the closure while
        # home/agents.nix and home/rewrite.nix stay single-sourced.
        #
        # disko is imported (its devices are defined in
        # server/configuration/disko.nix, /dev/vda) because every instance is
        # installed straight onto a fresh Vultr VM with nixos-anywhere; see
        # docs/vultr-ephemeral-server.md.
        nixos-server-ephemeral = nixpkgs.lib.nixosSystem {
          specialArgs = { inherit inputs; };
          modules = [
            { nixpkgs.hostPlatform = nixpkgs.lib.mkDefault "x86_64-linux"; }
            inputs.disko.nixosModules.disko
            inputs.sops-nix.nixosModules.sops
            inputs.home-manager.nixosModules.home-manager
            inputs.nix-index-database.nixosModules.nix-index
            ./server/configuration
            {
              home-manager = {
                useGlobalPkgs = true;
                useUserPackages = true;
                backupFileExtension = "hm-backup";
                overwriteBackup = true;
                extraSpecialArgs = { inherit inputs; };
                users.codebam.imports = [
                  ./server/home.nix
                  ./home/agents.nix
                  ./home/hermes.nix
                  ./home/rewrite.nix
                  ./home/gcp-cloud-build.nix
                  ./home/sweep-targets.nix
                  ./home/merge-train.nix
                ];
                sharedModules = [
                  inputs.sops-nix.homeManagerModules.sops
                ];
              };
            }
          ];
        };

        # Persistent Hetzner Cloud cx53 host (16 vCPU / 32 GiB RAM / 320 GB
        # root SSD; /srv data lives on the main disk, no impermanence): owns
        # Telegram (webhook via webhook.codebam.ca), CouchDB/LiveSync,
        # obsidian-vault-sync, tailnet-only Hermes webapp (Tailscale Serve),
        # nixbot CI (ci.codebam.ca), nix-serve-ng, and nightly R2 backups.
        # See docs/nixos-server-persistent.md.
        nixos-server = nixpkgs.lib.nixosSystem {
          specialArgs = { inherit inputs; };
          modules = [
            { nixpkgs.hostPlatform = nixpkgs.lib.mkDefault "x86_64-linux"; }
            inputs.disko.nixosModules.disko
            inputs.sops-nix.nixosModules.sops
            inputs.nixbot.nixosModules.nixbot
            inputs.home-manager.nixosModules.home-manager
            inputs.nix-index-database.nixosModules.nix-index
            # Chaotic-Nyx binary cache, sourced from the pinned chaotic flake
            # (its nixConfig substituter/key) rather than hardcoded here. The
            # module sets `substituters`/`trusted-public-keys`; nix.settings
            # lists merge, so cache.nixos.org and the extra-* tailnet/GCS
            # entries below are untouched.
            inputs.chaotic.nixosModules.nyx-cache
            ./persistent-server/configuration
            {
              home-manager = {
                useGlobalPkgs = true;
                useUserPackages = true;
                backupFileExtension = "hm-backup";
                overwriteBackup = true;
                extraSpecialArgs = { inherit inputs; };
                users.codebam.imports = [
                  ./server/home.nix
                  ./home/agents.nix
                  ./home/hermes.nix
                  ./home/rewrite.nix
                  ./home/gcp-cloud-build.nix
                  ./home/sweep-targets.nix
                  ./home/merge-train.nix
                  ./home/viewport-jobs.nix
                  ./home/vault-intake-watch.nix
                  # nixos-server does NOT import ./home/default.nix (t_f4e59001
                  # lesson): server-only home modules must be listed in this
                  # explicit import list.
                  ./home/hermes-idle-scheduler.nix
                ];
                sharedModules = [
                  inputs.sops-nix.homeManagerModules.sops
                ];
              };
            }
          ];
        };

        # Portable persistent UEFI NixOS installation sized for a 32 GiB LUKS2 +
        # btrfs partition on the multiboot USB flash drive. Composed directly
        # rather than via mkNixosSystem so lanzaboote, preservation, sops-nix,
        # chaotic, and desktop/gaming/AI bloat stay out of the closure while
        # Viewport, Sway, Stylix, and the multiboot systemd-boot entries stay
        # declarative.
        nixos-usb = nixpkgs.lib.nixosSystem {
          specialArgs = { inherit inputs; };
          modules = [
            { nixpkgs.hostPlatform = nixpkgs.lib.mkDefault "x86_64-linux"; }
            inputs.stylix.nixosModules.stylix
            inputs.home-manager.nixosModules.home-manager
            inputs.nix-index-database.nixosModules.nix-index
            ./usb/configuration
            {
              home-manager = {
                useGlobalPkgs = true;
                useUserPackages = true;
                backupFileExtension = "hm-backup";
                overwriteBackup = true;
                extraSpecialArgs = { inherit inputs; };
                users.codebam.imports = [
                  ./usb/home.nix
                ];
              };
            }
          ];
        };
      };

      # The Android Linux Terminal VM on the phone (`droid@debian`): a Debian
      # guest on aarch64 that keeps its own OS, so it cannot take a
      # nixosConfiguration -- only its user environment is managed, as a
      # standalone home-manager profile. aarch64-linux because the device is
      # arm64; nothing else in this flake follows it there. Activate on the
      # device with `nh home switch` (its ~/nixos checkout) or
      # `home-manager switch --flake <repo>#droid@debian` from anywhere.
      homeConfigurations."droid@debian" = inputs.home-manager.lib.homeManagerConfiguration {
        pkgs = nixpkgs.legacyPackages.aarch64-linux;
        extraSpecialArgs = { inherit inputs; };
        modules = [ ./droid/home.nix ];
      };
    };
}
