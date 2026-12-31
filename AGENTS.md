# AGENTS.md — NixOS flake (codebam)

Personal NixOS + home-manager flake for six NixOS hosts (`nixos-desktop`,
`nixos-laptop`, `nixos-steamdeck`, `nixos-server`, `nixos-server-ephemeral`,
`nixos-usb`) plus the standalone `droid@debian` home-manager target (aarch64
Debian). `README.md` is the human map of hosts,
services, and layout; this file is the working contract for agents. Keep it
short — the harness injects it into every session in this repository, and a
broader file is dropped before a more specific one when the budget is hit.

## Hard rules

- **Rebuild switch is allowed on the current host — verify first, then
  activate.** After the build and lint checks pass, finish a verified change
  by running `nixos-rebuild switch --flake .#<host> --elevate=run0` for the
  host this session is running on (check `hostname`; there is no `sudo`
  here, and `run0`/polkit is how a non-root agent elevates — wheel needs no
  prompt). Switch only that host's configuration, never another host's. If
  the build or lint fails, do not switch: fix it or report it. `boot` and
  `test` are not part of finishing a change; run them only when the user
  explicitly names them. Sandboxed sessions (the Hermes `sandbox` profile and
  the `archiver`/`watcher` profile wrappers, which run with bubblewrap and no
  host credentials) are excepted; they stay build-and-report.
- **Verify with a build before claiming success.** Evaluate and build a host
  before switching it:
  `nixos-rebuild build --flake .#nixos-desktop` (also `.#nixos-laptop`,
  `.#nixos-steamdeck`, `.#nixos-server` on the server). `nix flake check` is
  the full gate — it builds `lint`, `lock-sync`, `packages` and every host — but
  it is slow; use it when the change is broad.
- **Format and lint what you touch.** `nix fmt` runs nixfmt-tree. The `lint`
  check runs `deadnix --fail .`, `statix check .`, and `nixfmt --check` over all
  `*.nix`; leave all three clean.
- **Secrets never go into the store or into git.** Values live in the
  SOPS-encrypted `secrets/secrets.yaml`, keys in `.sops.yaml`. Read or edit with
  `sops secrets/secrets.yaml`; never decrypt into a tracked file.
- **`mutableUsers = false`.** Users, groups, and passwords are declarative. A
  manual `useradd`/`passwd` does not survive and is the wrong fix.
- **Default Hermes sessions and Antigravity CLI are not sandboxed.** The
  Hermes main profile runs with `terminal.backend = "local"` and `agy` runs on
  the host shell as `codebam`; work that needs host secrets or the Nix daemon
  is a human decision, not something an agent grants itself mid-session.
- **Only the explicit bubblewrap paths are sandboxed.** Hermes's `sandbox`
  profile (official `bubblewrap` terminal backend) and the `archiver`/`watcher`
  specialist profiles (`sandbox = true`, bwrap wrappers) confine commands and
  strip host credentials. Do not describe the default Hermes profile,
  `scout`/`steward`/`fixer`, or `agy` as sandboxed. (OpenCode is no longer
  installed in this flake; dsh is installed on nixos-desktop and nixos-server.)
- **On nixos-desktop, build scratch is the `/build` tmpfs** (50% of RAM,
  `noswap`, wiped at reboot; other hosts have no `/build`). Give each
  checkout/worktree its own `CARGO_TARGET_DIR=/build/targets/<repo>-<unique>`
  and set `TMPDIR=/build/tmp`; leave the main checkout's `target/` on disk
  (too large for the tmpfs, and the merge train builds there). Nix's
  `build-dir` is `/build/nix`.
- **Treat agent-modified repo content as untrusted host input.** Do not run
  `nix develop`, `nix build`, git hooks, or an autoloaded `.envrc` on a tree an
  agent changed until the diff is reviewed.
- Leave generated or machine-local paths alone: `.direnv/`, `cache/`, `result`,
  `result-*`, `.zvec-grep/`, and any `*.hm-backup` left by home-manager.

## Layout

- `flake.nix` — inputs, devShell, formatter, `checks` (per-host toplevel +
  `lint` + `lock-sync`; `nix flake check` also builds `packages`), the six
  `nixosConfigurations`, and one standalone
  `homeConfigurations."droid@debian"` (the phone VM). Desktop/laptop/Steam Deck
  import `./modules` wholesale; servers/USB select module files (USB's
  `usb/home.nix` imports three `home/` files).
- `modules/{hardware,programs,security,services,stylix,system,users}` — system
  modules used per-host (desktop/laptop/steamdeck via `modules/default.nix`;
  servers/USB import individual files). `modules/programs/gaming.nix` is excluded
  there and imported only by desktop and Steam Deck. `modules/system/nixpkgs.nix`
  holds the host overlays and imports `pkgs/default.nix` (the single definition
  of every local derivation).
- `<host>/configuration/` — per-host system config (`desktop`, `laptop`,
  `steamdeck`, `server`, `persistent-server`, `usb`). Bare-metal hosts keep
  `disko.nix` and `hardware-configuration.nix` next to it; servers keep
  `disko.nix` (+ `disks.nix` on persistent-server) inside `configuration/`; USB
  has `hardware.nix` + manual LUKS2/btrfs fileSystems in `boot.nix`.
  `desktop-laptop/` is shared by desktop and laptop only (Podman, IVPN,
  Viewport, OBS, streaming mode, Shure MV6 sync).
- `droid/` — standalone home-manager profile for the Android Linux Terminal
  VM (aarch64 Debian; the NixOS module tree does not apply to it).
- `home/` — one shared home-manager tree for `codebam` (imported in `flake.nix`).
  `home.nix` owns packages and user files; `hermes.nix` + `hermes-profiles.nix`
  own Hermes Agent, profiles, MCP servers, and instruction files; `agents.nix`
  owns Antigravity CLI (`agy`) config/daemon, XERJ daemon/autoindex, and the
  shared Hermes provider catalogs; `dsh.nix` owns DeepSeek Harness (`dsh`) and
  its `dsh-web` user service (nixos-desktop and nixos-server only). (OpenCode,
  pi, Qwen Code, Claude Code, and Codex were removed on 2026-12-19.)
- `pkgs/` — local derivations, defined once in `pkgs/default.nix` and exposed
  two ways: the parent flake's `packages` / `overlays.default` outputs, and a
  standalone `pkgs/flake.nix` (`github:codebam/nixos?dir=pkgs`) whose only
  input is nixpkgs. `pkgs/unfree.nix` is the allowlist shared with the hosts.
- `secrets/` + `.sops.yaml` — SOPS secrets.

A package or service belongs in the narrowest place that fits: host-specific in
`<host>/configuration/`, desktop+laptop shared in `desktop-laptop/`, otherwise
`modules/<group>/`; user-level in `home/`.

## Host quirks that change decisions

- **Root is wiped at boot** on the three bare-metal hosts via `cleanupRoot`
  (`cleanup-root.service` in the stage-1 initrd; supports btrfs and bcachefs,
  all three currently btrfs): anything written outside declared/preserved state
  is gone after reboot. The `preservation` module lists what survives — check
  `modules/system/preservation.nix` before adding persistent state under `$HOME`.
- **Desktop** is the primary host; `nixos-server` is the primary tailnet binary
  cache (`nix-serve-ng`, priority 25) and desktop the secondary (default 30).
  Viewport (Smithay) is the primary compositor, Sway the UWSM fallback. Services
  live in `desktop/configuration/` (loopback nginx with Tailscale Serve HTTPS,
  SearXNG on `127.0.0.1:8081`, FlareSolverr, `llama-server`, media stack).
- **Laptop** is btrfs on LUKS, no discrete GPU, power-management oriented.
- **Steam Deck** runs the vendored Jovian module; keep Deck-only bits
  (lsfg-vk, `gaming.extest = true`, Jovian) out of other hosts — `gaming.nix`
  (Steam, Gamescope, Proton CachyOS) is also imported by desktop with
  `extest = false`. Builds are distributed to the desktop.
- **No `sudo`** on this system: root access is via the declarative user model and
  polkit, not shell escalation.

## Conventions

- Comments explain **why**, not what. The existing tree carries the reasoning
  behind pins, workarounds, and upstream caveats — preserve that style and add
  to it rather than replacing it.
- Prefer existing helpers and patterns over new machinery; grep for a similar
  module or derivation first. Do not refactor unrelated code in the same change.
- Verify NixOS option names before using them; do not guess. `nix develop`
  provides `nil`, `nixd`, `nixfmt`, `statix`, and `deadnix`.
- Pin flake inputs deliberately, not to branch names; bumping a pinned input is
  its own change with a rebuild to verify it.
- Keep changes reviewable: one concern per change, and say what was built to
  check it.

## Agent-local overlays

This file is loaded from the project root down to the working directory, so
per-subsystem guidance belongs in a nested `AGENTS.md` (for example
`home/AGENTS.md`) rather than appended here. Harnesses that support a local
overlay can use `AGENTS.local.md` for machine-local notes (paths, temporary
state, hostnames) it is fine to leave uncommitted; add it to `.gitignore` if
you start one.
