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
    # Hermes's `stable` channel is a release tag (upstream has no stable git
    # branch). Pin the Nix-built package to that stable release; bump the tag
    # deliberately when moving the fleet to a newer stable release.
    hermes-agent.url = "github:NousResearch/hermes-agent/v1.0.6";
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
    viewport = {
      url = "github:codebam/viewport";
      inputs = {
        nixpkgs.follows = "nixpkgs";
        # viewport declares its own rust-overlay; root already carries one for
        # lanzaboote, so follow it rather than locking a second copy.
        rust-overlay.follows = "rust-overlay";
      };
    };
    # Pinned to v1.3.2 (update deliberately: whisper model behavior
    # and CLI flags shift between releases; bump + re-test dictation).
    voxtype = {
      url = "github:peteonrails/voxtype/v1.3.2";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # Discord Phoenix + Sunbird, configured through the Home Manager module.
    nixcord = {
      url = "github:4evy/nixcord";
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
      # local derivations (ssg, sigmashake-desktop, polariumcode) are unfree,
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
                  inputs.voxtype.homeManagerModules.default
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
      #   nix build github:codebam/nixos#dsh
      #   nix profile install github:codebam/nixos#xerj
      # `voxtype-plainify` is not here: it is a sed program, not a package
      # (see pkgs/default.nix).
      packages = forAllSystemsUnfree (
        pkgs:
        import ./pkgs { inherit pkgs; }
        // nixpkgs.lib.optionalAttrs (pkgs.stdenv.hostPlatform.system == "x86_64-linux") {
          # Hetzner-ready image of the `server` host: hybrid GPT qcow2 with GRUB
          # installed for both SeaBIOS and UEFI, built through
          # `image.modules.hetzner` (server/configuration/boot.nix).
          # No nixos-generators input: nixpkgs' own image.modules machinery
          # already produces this shape, and the netcup image in the same file
          # proves it. Hetzner has no image-upload API or console page, so this
          # is the disk Hetzner's rescue-mode provisioning writes (nixos-anywhere)
          # and a source for `hcloud server create-image`; see
          # docs/hetzner-ephemeral-server.md. `nix flake check` builds packages,
          # so this adds a few GB to a full check -- same closure as the toplevel.
          #   nix build .#nixos-server-hetzner
          nixos-server-hetzner =
            inputs.self.nixosConfigurations.nixos-server-ephemeral.config.system.build.images.hetzner;
        }
      );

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
        # Minimal headless server variant for a Hetzner Cloud server (and,
        # historically, Netcup KVM). Composed directly rather than via
        # mkNixosSystem so lanzaboote, preservation, stylix, chaotic, voxtype,
        # and the desktop ./home tree stay out of the closure while
        # home/agents.nix and home/rewrite.nix stay single-sourced.
        #
        # disko is imported (its devices are defined in
        # server/configuration/disko.nix) because this host is installed
        # straight onto a Hetzner Cloud server with nixos-anywhere rather than
        # booted from an uploaded image; see docs/hetzner-ephemeral-server.md.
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

        # Persistent Vultr Toronto vc2-2c-4gb host (2 vCPU / 4 GiB RAM /
        # 80 GB local SSD for OS + packages, plus a separate 200 GB premium
        # block volume mounted at /srv; no impermanence): based on the
        # ephemeral nixos-server compute profile, with its own
        # CouchDB/LiveSync instance and nightly R2 backup. See
        # docs/nixos-server-persistent.md.
        nixos-server = nixpkgs.lib.nixosSystem {
          specialArgs = { inherit inputs; };
          modules = [
            { nixpkgs.hostPlatform = nixpkgs.lib.mkDefault "x86_64-linux"; }
            inputs.disko.nixosModules.disko
            inputs.sops-nix.nixosModules.sops
            inputs.home-manager.nixosModules.home-manager
            inputs.nix-index-database.nixosModules.nix-index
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
                sharedModules = [
                  # Imported (default disabled) so home/viewport.nix can read
                  # config.programs.voxtype.enable without pulling voxtype.
                  inputs.voxtype.homeManagerModules.default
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
