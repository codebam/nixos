{
  description = "codebam's standalone Nix packages";

  # The only input, deliberately. `nix run github:codebam/nixos?dir=pkgs#<name>`
  # must not drag in the parent flake's disko/lanzaboote/chaotic/... graph just
  # to build one tool, and it must stay pointable-at without cloning. The lock
  # is kept on the same nixpkgs revision as ../flake.lock (the parent's
  # lock-sync check enforces it), so a package is identical whether it comes
  # from here or from the parent flake's overlay.
  inputs.nixpkgs.url = "github:nixos/nixpkgs/nixos-unstable";

  outputs =
    { nixpkgs, ... }:
    let
      systems = [
        "x86_64-linux"
        "aarch64-linux"
      ];

      unfreeSet = builtins.listToAttrs (
        map (name: {
          inherit name;
          value = true;
        }) (import ./unfree.nix)
      );

      # Same unfree predicate the hosts use (./unfree.nix), because the unfree
      # derivations below are forced by `nix flake check`.
      forAllSystems =
        f:
        nixpkgs.lib.genAttrs systems (
          system:
          f (
            import nixpkgs {
              inherit system;
              config.allowUnfreePredicate = pkg: builtins.hasAttr (nixpkgs.lib.getName pkg) unfreeSet;
            }
          )
        );
    in
    {
      # nix run / build / profile install ...?dir=pkgs#<name>
      packages = forAllSystems (
        pkgs:
        nixpkgs.lib.filterAttrs (
          _: drv: nixpkgs.lib.isDerivation drv && nixpkgs.lib.meta.availableOn pkgs.stdenv.hostPlatform drv
        ) (import ./default.nix { inherit pkgs; })
      );

      # For a NixOS config that wants these as `pkgs.<name>`:
      #   nixpkgs.overlays = [ inputs.packages.overlays.default ];
      overlays.default =
        final: prev:
        import ./default.nix {
          pkgs = final;
          inherit prev;
        };
    };
}
