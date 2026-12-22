{
  config,
  lib,
  pkgs,
  ...
}:

# Push helper for the tailnet cache this host already serves.
#
# Why this exists (and why it is small): server/configuration/nix-serve.nix
# serves this host's whole /nix/store on :5000 and signs each narinfo at
# serve time from the sops `nix-serve-key` (LoadCredential, DynamicUser).
# Verified 2026-12-21: paths built here by `codebam` have NULL local sigs in
# ValidPaths.sigs, yet the served narinfo carries
# `Sig: nixos-desktop-1:...` and clients verify it against
# `nixos-desktop-1` in modules/system/nix.nix extra-trusted-public-keys.
# So the normal path needs NO push: build -> store -> served.
#
# This helper covers the one case that does: a path that must be signed
# *before* it leaves this host -- e.g. `nix copy --to` the GCS S3 cache for
# retention past this host's 14d GC, or a closure handed to a host that does
# not trust the tailnet. It signs with the SAME existing key
# (`config.sops.secrets.nix-serve-key.path`, never a new key) via
# `nix store sign`, then copies. Run it as root (or with the secret
# readable): the sops mount is 0400 root/nobody, unreadable as `codebam`,
# so `nix store sign -k` as codebam fails with EACCES -- that is expected,
# not a bug. There is deliberately no codebam-owned copy of the key.
#
#   run0 nix-cache-push /nix/store/<hash>-viewport /nix/store/<hash>-...
#   run0 nix-cache-push --to s3://codebam-nix-cloudbuild-cache?... <paths...>
#
# Bounded builds: run agent builds inside
# `systemd-run --user --scope -p MemoryMax=24G` (see ./nix.nix). The daemon
# stays at max-jobs=4, cores=4.
let
  secretKey = config.sops.secrets.nix-serve-key.path;
  pushScript = pkgs.writeShellApplication {
    name = "nix-cache-push";
    runtimeInputs = [
      pkgs.coreutils
      config.nix.package
    ];
    text = ''
      set -euo pipefail
      usage() { echo "usage: nix-cache-push [--to <store-url>] <store-path>..." >&2; exit 2; }
      [ "$#" -ge 1 ] || usage
      dest="file:///var/cache/nix-push"
      if [ "$1" = "--to" ]; then
        [ "$#" -ge 3 ] || usage
        dest="$2"; shift 2
      fi
      for p in "$@"; do
        case "$p" in /nix/store/*) ;; *) echo "not a store path: $p" >&2; exit 2;; esac
      done
      # Sign with the existing serve key, then copy. Signing is idempotent
      # for already-signed paths; unsigned local builds get their first sig.
      nix store sign --key-file ${secretKey} "$@"
      nix copy --to "$dest" "$@"
      echo "pushed $# path(s) to $dest (signed with nix-serve-key / nixos-desktop-1)"
    '';
  };
in
{
  # No daemon change: `secret-key-files` is deliberately NOT set on
  # nix.settings -- the daemon does not sign, nix-serve-ng signs at serve
  # time. Adding it would suggest builds are signed locally when they are
  # not, and would need the key readable by the daemon account for no gain.
  nix.settings.secret-key-files = lib.mkForce [ ];

  environment.systemPackages = [ pushScript ];
}
