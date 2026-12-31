{ pkgs }:
import ./tinyasr-dictate-app.nix {
  inherit pkgs;
  inherit (pkgs) tinyasr;
}
