# Shared cargo target dir: measured throughput ceiling

**Decision (user, 2026-12-14):** one shared `CARGO_TARGET_DIR` for every worker on
every host. Per-worktree target dirs are **not** an option — they refilled the
server disk to 98 % on 2026-12-13.

The price is that cargo serialises concurrent builds on one file lock in
`$CARGO_TARGET_DIR/.cargo-lock`. This page records what that costs so the batch
planner can size waves from wall-clock instead of vCPU count.

## Measurements

Dated measurement (2026-12-14 ~05:40 EST, `nixos-desktop`, the merge host,
repo `~/Documents/git/Viewport`, `CARGO_TARGET_DIR=~/Documents/git/Viewport/target`,
via the repo dev shell `nix develop --command cargo …`):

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
- `CARGO_BUILD_JOBS` controls how wide **one** build fans out; it does not let
  two builds run at once. Current per-host values from `home/hermes.nix:51-57`
  (`CARGO_BUILD_JOBS = cargoBuildJobs` at `home/hermes.nix:697,1475`):
  `nixos-desktop` (`2`), `nixos-server` persistent (`8`),
  `nixos-server-ephemeral` compute host (`12`). The 2026-12-14 run above was on
  `nixos-desktop`, so it measured the `2` setting; `12` is the ephemeral compute
  host only. `CARGO_TARGET_DIR` is declared for Hermes on desktop + both server
  hosts as `${HOME}/Documents/git/Viewport/target` (`home/hermes.nix:1484`).
- A cold target dir is far slower and cannot be measured on the shared dir
  without destroying it (`cargo clean` is forbidden). Treat ~6 min as a warm
  lower bound and add the dependency rebuild time for a first build after a
  flake bump.

## Relationship to `workerPolicy` and the merge train

`home/hermes.nix:270-307` encodes the same rules as prompt policy for every
Hermes turn: always use the shared `CARGO_TARGET_DIR` in the environment, never
run `scripts/cargo-worktree`, never unset it, never create per-worktree
`target/`, never `cargo clean` or touch source mtimes (293-304); run only the
narrow tests covering the change (`cargo test -p <crate> <module>` or
`node tests/<file>.test.js <module>`, never `cargo test --workspace` / `npm test`
/ `cargo clippy --all-targets`, 289-292); commit with `git commit --no-verify`
(305-306). The declarative merge train runs only on `nixos-desktop`
(`home/merge-train.nix:58-67`) and re-gates on `main` (`home/merge-train.sh:68,208,483`):
`cargo fmt --all --check`, `cargo test -p viewport --no-run` + per-module
`cargo test -p viewport <module>`, `cargo check -p <crate>` for other crates,
and the 5-module `node tests/shell.test.js data/shell` suite for `data/shell/`
or `tests/` changes (`home/merge-train.sh:298-377`), re-running the union gate
per batch and bisecting failures (`home/merge-train.sh:416-467`). A worker's
shared-target gate is therefore advisory; `main` is the real gate.
