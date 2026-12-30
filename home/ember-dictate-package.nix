{ pkgs }:
import ./ember-dictate-app.nix {
  inherit pkgs;
  inherit (pkgs) tinyasr;
}
