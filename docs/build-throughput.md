# Worker cargo builds: per-worktree target dirs

**Decision (revised 2026-12-23):** every checkout — the main checkout and
every `.worktrees/t_*` — builds into its own `target/`, cargo's default.
`CARGO_TARGET_DIR` is not set in the Hermes gateway environment. The
2026-12-14 shared-target policy serialised writes but not correctness: cargo
hashes a workspace member's path relative to the workspace root, so every
checkout produced the same artifact name, and mtime freshness then reused one
tree's rlib in another.

That backstop failed on 2026-12-23. `.worktrees/t_47fba980` built an
uncommitted `viewport-ipc` `Request::SessionLockQuery` variant into the shared
`libviewport_ipc-9f3fc345aae9d1e1`; the merge-train gate in the main checkout
then linked it against a clean `apply.rs` and failed with `E0004
non-exhaustive patterns: viewport_ipc::Request::SessionLockQuery not covered`
at `apply.rs:339`. A clean `.worktrees/t_d4f7618c` reproduced the same failure
because its build judged the artifact fresh from the other tree. The merge
train re-gates from its own sources, so it cannot be the backstop while it
shares the artifact cache it is supposed to validate.

## Cross-worktree reuse: sccache with per-checkout base dirs

The gateway sets `RUSTC_WRAPPER` to `viewport-sccache-rustc`, which derives
the current git top level and exports
`SCCACHE_BASEDIRS="$root:${CARGO_HOME:-$HOME/.cargo}:$HOME"` before running
`sccache`. Cargo compiles with its cwd at the workspace root, so stripping that
root makes the same crate hash identically in the main checkout and in every
worktree. sccache reads `SCCACHE_BASEDIRS` from the client environment per
request, so a static value in the unit cannot cover each
`.worktrees/t_<id>` root.

Measured 2026-12-23 with sccache 0.21.0 on a scratch crate built in two
checkouts (`cargo build`, `--emit=link`):

| wrapper | second checkout |
| --- | --- |
| `RUSTC_WRAPPER=sccache` | cache miss (2 misses total) |
| `viewport-sccache-rustc` + `CARGO_INCREMENTAL=0` | cache hit (1 hit / 1 miss) |

`CARGO_INCREMENTAL=0` matters twice: sccache classifies incremental rustc calls
as non-cacheable, and incremental directories were the bulk of the old shared
target (`target/debug/incremental` was 89 GiB of 162 GiB). One-shot worker
gates do not benefit from incremental caches; the merge train's own unit keeps
incremental builds in the main `target/`.

## Disk and concurrency guardrails

- Stale worktree targets are reclaimed by `hermes-sweep-targets` (daily, only
  when the task is not running and the target is idle for >2 days).
- `disk-guard.py` reclaims per-worktree targets above 92% and skips any
  worktree with a live cargo/rustc/clippy process, so reclaim never deletes an
  in-flight build's directory.
- The merge train (`home/merge-train.nix`) builds in the main checkout into
  the main `target/`; workers no longer touch that directory.
- Builds across worktrees no longer serialise on one `.cargo-lock`. The
  concurrency ceiling is memory/provider, sized in `home/hermes.nix`
  (`kanbanMaxInProgress` / `kanbanMaxInProgressPerProfile`); `CARGO_BUILD_JOBS`
  still controls how wide one build fans out per host.

## Historical measurement: shared target serialisation (2026-12-14)

Retained because the lock contention is real when a single target dir is
shared. Dated measurement ~05:40 EST on `nixos-desktop`, main checkout, via
the repo dev shell:

| Case | Result |
| --- | --- |
| Warm `cargo check -p viewport`, nothing else building | **379 s** (~6.3 min) |
| Second `cargo check -p viewport` started while the first holds the lock | prints `Blocking waiting for file lock on build directory`, runs after it |

The second invoker makes no progress until the first finishes. That is the
cost a shared target pays for serialisation; correctness, not wall-clock, is
why the shared dir was retired.

## Relationship to `workerPolicy` and the merge train

`workerPolicy` in `home/hermes.nix` tells every Hermes worker to build into
its own checkout's `target/`, never share or point `CARGO_TARGET_DIR` at
another checkout, ignore stale repo docs that still mandate a shared dir, run
only narrow tests covering the change, commit with `git commit --no-verify`,
and never touch source mtimes or `cargo clean` the main target. The
declarative merge train runs only on `nixos-desktop`
(`home/merge-train.nix`) and gates on `main` in the main checkout: `cargo fmt
--all --check`, `cargo test -p viewport --no-run` + per-module tests, `cargo
check -p <crate>`, and the 5-module shell test suite for `data/shell/` or
`tests/` changes, re-running the union gate per batch and bisecting failures.
