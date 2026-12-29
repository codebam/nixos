# Desktop-only build scratch guidance (the /build tmpfs on nixos-desktop),
# defined once so home/hermes.nix (workerPolicy) and home/agents.nix (agy
# global rules) cannot drift. Callers gate it with `lib.optionalString
# isDesktop` -- non-desktop hosts have no /build and must not be told to use it.
{
  guidance = ''
    Build scratch on nixos-desktop: builds go on the `/build` tmpfs. Set a
    unique `CARGO_TARGET_DIR=/build/targets/<repo>-<unique>` for this checkout
    or worktree (e.g. `Viewport-wt-t_1234`; never share a directory between
    checkouts) and `TMPDIR=/build/tmp` for build temp files. Leave the main
    checkout's existing `target/` on disk: it is too large for the ~31 GiB
    tmpfs and the merge train builds there. The tmpfs is 50% of RAM with
    `noswap` and wiped at reboot, so an overfull build fails with ENOSPC --
    remove your own stale `/build/targets/<dir>` when done. The Nix daemon
    build-dir is already `/build/nix`.
  '';
}
