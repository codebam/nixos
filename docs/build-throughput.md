# Shared cargo target dir: measured throughput ceiling

**Decision (user, 2026-12-14):** one shared `CARGO_TARGET_DIR` for every worker on
every host. Per-worktree target dirs are **not** an option — they refilled the
server disk to 98 % on 2026-12-13.

The price is that cargo serialises concurrent builds on one file lock in
`$CARGO_TARGET_DIR/.cargo-lock`. This page records what that costs so the batch
planner can size waves from wall-clock instead of vCPU count.

## Measurements

All on `nixos-desktop` (the merge host), repo `~/Documents/git/Viewport`,
`CARGO_TARGET_DIR=~/Documents/git/Viewport/target`, via the repo dev shell
(`nix develop --command cargo …`), 2026-12-14 ~05:40 EST.

| Case | Result |
|---|---|
| Warm `cargo check -p viewport`, nothing else building | **379 s** (~6.3 min) |
| Second `cargo check -p viewport` started while the first holds the lock | prints `Blocking waiting for file lock on build directory`, runs after it |

The lock is not a warning: the second invoker makes **no progress at all** until
the first finishes. `sccache` sits in front of rustc and makes repeat compiles
of unchanged crates cheap, but it does not parallelise two cargo invocations
against the same target dir.

## What this means for batching

- Sizing a wave by core count is wrong. **A wave's floor is roughly one full
  build** (~6 min warm here, longer cold or after a dependency bump), because
  the extra workers queue behind the same lock.
- Useful parallelism comes from work that does *not* build: analysis, docs,
  reading, review, `nix eval`. Code cards that each need `cargo check` should be
  batched in number-of-builds, not number-of-workers.
- `CARGO_BUILD_JOBS=12` on the compute host controls how wide **one** build
  fans out; it does not let two builds run at once.
- A cold target dir is far slower and cannot be measured on the shared dir
  without destroying it (`cargo clean` is forbidden). Treat ~6 min as a warm
  lower bound and add the dependency rebuild time for a first build after a
  flake bump.
