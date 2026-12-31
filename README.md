# NixOS Flake — codebam

Personal NixOS configuration managing six NixOS hosts (`nixos-desktop`,
`nixos-laptop`, `nixos-steamdeck`, `nixos-server`, `nixos-server-ephemeral`,
and `nixos-usb`) plus the standalone `droid@debian` home-manager target for
the Android Linux Terminal VM (aarch64 Debian).

## Hosts

| Host | Arch | Root FS | Disk |
|------|------|---------|------|
| `nixos-desktop` | x86_64 | btrfs on LUKS | Patriot P400L 1 TB |
| `nixos-laptop` | x86_64 | btrfs on LUKS | Samsung MZVLB1T0HALR 1 TB |
| `nixos-steamdeck` | x86_64 | btrfs | Micron 2500 1 TB |
| `nixos-server` | x86_64 | ext4 (incl. `/srv` data) | Hetzner Cloud cx53 320 GB SSD (persistent: Telegram webhook, CouchDB/LiveSync, obsidian-vault-sync, tailnet Hermes webapp, nixbot CI, R2 backups) |
| `nixos-server-ephemeral` | x86_64 | ext4 (hybrid GPT) | Vultr KVM on-demand via `nixos-anywhere` (no snapshot) |
| `nixos-usb` | x86_64 | btrfs on LUKS2 | 32 GiB portable multiboot USB |

### Desktop (`nixos-desktop`)
- AMD Ryzen 7 5700X3D + Radeon RX 7900 XTX
- Dual 2560x1440@240 Hz monitors (DP-1, DP-3)
- `linuxPackages_cachyos-rc`, AMD pstate + prefcore, full preempt
- aarch64 binfmt emulation
- GPU power cap via `applyGpuSettings` systemd service (402 W cap; core clock/voltage overrides commented out; performance level high)
- AMDGPU overdrive enabled
- BTRFS `@root` wiped every boot via `cleanupRoot`
- Vulkan enabled, ROCm disabled (`llama-server` via `llama-cpp-vulkan`)

### Laptop (`nixos-laptop`)
- Samsung SSD, btrfs on LUKS root filesystem
- `linuxPackages_latest`
- Power management: `power-profiles-daemon`, `thermald`, `upower` (`powertop` omitted; conflicts with PPD)
- No Steam or discrete GPU

### Steam Deck (`nixos-steamdeck`)
- Jovian NixOS module (vendored prebuilt through `chaotic`): Steam Deck device
  support, Decky Loader config (disabled), Steam auto-start
- Viewport and Sway sessions installed; Jovian's "Switch to Desktop" launches
  Plasma6 (`desktopSession = "plasma"`)
- Extest layer, Gamescope, Proton CachyOS
- RetroArch with libretro cores, Prism Launcher, Moonlight
- Disko declares a 2 GiB btrfs swapfile (`/swap/swapfile`, the only active swap) plus a 2 GiB GPT swap partition that `system.nix` leaves inactive
- Distributed builds off the desktop

### Portable USB (`nixos-usb`)
- 32 GiB multiboot USB, LUKS2 root (`/dev/disk/by-partlabel/NIXOS_USB`) with
  btrfs subvolumes (`/`, `@home`, `@nix`, `@log`, `/boot`)
- `linuxPackages` kernel, systemd-boot with extra multiboot entries (not
  lanzaboote)
- Viewport session (`chromium` backend, `chromiumBinary = chromium`) + Sway
  under UWSM; shared `home/{terminal,viewport,waybar}.nix`
- Self-contained composition: no `sops-nix`, no shared `modules/default.nix`
  tree, no Hermes/preservation; `sops` is only present as a system binary

### Android Linux Terminal (`droid@debian`)
- Debian trixie VM on aarch64, inside the Android Terminal app (AVF); it keeps
  its own OS, so it is provisioned as a standalone home-manager profile
  (`homeConfigurations."droid@debian"`, `droid/home.nix`) rather than a host.
  User `droid`, home `/home/droid`
- Shell stack and CLI tooling only (nushell, starship, carapace, tmux, git,
  gh, helix, ripgrep, ...); activated on the device with
  `home-manager switch --flake <repo>#droid@debian` (optionally `nh home switch`
  only if `nh` is installed there; `nh` is not declared in this repo)
- SSH both ways is managed from this repo: the VM's key is declared with the
  fleet keys in `modules/users/default.nix`, and the VM's own
  `~/.ssh/authorized_keys` + ssh client config come from its profile; the
  private half is backed up in `secrets/secrets.yaml` for re-provisioning

## Flake Structure

```
/etc/nixos/                    # symlink to /persistent/etc/nixos on desktop/laptop/steamdeck; /home/codebam/nixos checkout on nixos-server
├── flake.nix                    # Entry point: inputs, packages/overlays, devShell, checks, six hosts, droid@debian
├── flake.lock
├── README.md
├── AGENTS.md
├── repo-pulse.nu                # One-shot repo dashboard (commit cadence, file sizes, pins)
├── cloudbuild.yaml              # Google Cloud Build pipeline feeding the private GCS cache
├── statix.toml
├── modules/
│   ├── default.nix              # Imports every module below except programs/gaming.nix (per-host)
│   ├── chaotic.nix              # Chaotic NG (vendors prebuilt Jovian; Mesa Git off)
│   ├── lix.nix                  # Lix implementation overlay (nixpkgs-review, nix-eval-jobs, nix-fast-build, colmena)
│   ├── hardware/                # Bluetooth, uinput, graphics, QMK, redistributable firmware
│   ├── programs/                # default (nix-index, UWSM/sway, fish, nushell, nix-ld, wireshark, gnupg), pass-sops;
│   │                              gaming.nix (Steam/Gamescope/extest) imported only by desktop and Steam Deck
│   ├── security/                # polkit (wheel), apparmor, rtkit, no sudo, run0 elevation
│   ├── services/                # flatpak, tailscale, pipewire, openssh, yubikey-agent, smartd, obsidian-livesync
│   ├── stylix/                  # kanagawa-dragon scheme, Papirus icons, capitaine cursor, JetBrainsMono, OLED pool wallpaper
│   ├── system/                  # boot, cleanup-root, default, environment, fonts, gcs-nix-cache, hermes-role, journald,
│   │                              networking, nix, nixpkgs (overlays), preservation, streaming-mode, sway-fix, sysctl,
│   │                              systemd, time, xdg, zram
│   └── users/                   # default + subids (root + codebam immutable, uid 1000, ML-DSA/Yubikey SSH keys)
├── desktop/
│   ├── disko.nix                # GPT -> LUKS -> btrfs subvolumes (@root/@nix/@persist/@swap)
│   ├── hardware-configuration.nix
│   ├── home.nix                 # Desktop HM: output geometry, OpenRGB units, hcloud/vultr wrappers, nixcord
│   ├── makano-home.nix          # Desktop-only makano HM profile
│   └── configuration/           # auto-upgrade (daily switch: preStart nix flake update + pkgs/flake.lock resync;
│                                  postStart reboot-required marker + commit/push both lockfiles), boot (CachyOS rc,
│                                  cleanupRoot, TPM2), cloudflared (llm.codebam.ca), default, environment, flaresolverr, hardware (amdgpu overdrive), networking (tailnet
│                                  firewall, vpn-bypass), nix, nix-serve, plasma (startplasma-tty), preservation,
│                                  programs, searx (127.0.0.1:8081), services (media/nginx/llama-cpp/audio/OpenRGB/
│                                  mprisence), sops, system, systemd (tailscale-serve-*, applyGpuSettings),
│                                  users (codebam+SOPS, makano)
├── desktop-laptop/
│   ├── configuration/           # default (streamingMode), environment (Viewport/chromium engine, podman-compose/distrobox),
│   │                              services (IVPN), tailscale-ivpn, systemd (remount-fs off), virtualisation (Podman)
│   ├── home.nix                 # OBS Studio + plugins, Shure MV6 mute-sync service
│   └── shure-mv6-mute-sync.py
├── laptop/
│   ├── disko.nix                # GPT -> LUKS -> btrfs subvolumes
│   ├── hardware-configuration.nix
│   ├── home.nix                 # Laptop HM (Discord, git signing key)
│   └── configuration/           # boot (linuxPackages_latest, cleanupRoot btrfs), default, networking (DoT opportunistic),
│                                  power (PPD/thermald/upower; no powertop), sops, system
├── steamdeck/
│   ├── disko.nix                # GPT -> btrfs (500M ESP, 2G swap partition inactive, /swap/swapfile)
│   ├── hardware-configuration.nix
│   ├── home.nix                 # Deck HM: lsfg-vk, prismlauncher, moonlight-qt, wvkbd, Sway Mod1, X11 bridge
│   ├── x11-input-bridge.py
│   └── configuration/           # bench, boot (cleanupRoot btrfs), default, environment (RetroArch + cores, firmware),
│                                  jovian (Decky disabled, Plasma desktopSession), networking, nix (builds to desktop),
│                                  preservation, programs (gaming.extest = true), services (Plasma6, scx-loader, lsfg-vk),
│                                  sops, system (swapfile only), users, viewport (viewport session)
├── server/
│   ├── home.nix                 # Shared server HM (codebam)
│   └── configuration/           # Ephemeral Vultr profile: boot, default, disko (hybrid GPT /dev/vda), environment,
│                                  networking, nix, nix-serve, security, services, sops, system, tailscale, users, virtualisation
├── persistent-server/
│   └── configuration/           # Hetzner cx53 profile: default (selected modules + server/configuration), binary-cache,
│                                  boot (hybrid GRUB), cloudflared (obsidian/webhook/ci), couchdb, data-layout (/srv),
│                                  disko, disks, hermes-main-build (+.sh), networking, nix, nixbot, obsidian-backup (+.sh),
│                                  obsidian-vault-sync, restic-backup, sops, users
├── usb/
│   ├── home.nix                 # USB HM: Sway + shared home/{terminal,viewport,waybar}.nix
│   └── configuration/           # boot (LUKS2 + btrfs, systemd-boot multiboot), default, environment (Viewport/Sway/UWSM),
│                                  hardware, networking (iwd/NetworkManager), security, services, system, users
├── droid/
│   └── home.nix                 # Standalone home-manager profile for the Android Linux Terminal VM (droid@debian)
├── home/                        # Shared HM tree (desktop/laptop/steamdeck; selected files by servers/usb)
│   ├── default.nix              # Import list
│   ├── home.nix                 # Packages, env vars, helper scripts, sq config
│   ├── programs.nix             # Chrome/Chromium, Ghostty (Rio disabled), Helix+nixd, Firefox, mpv/Anime4K, MangoHud,
│   │                              fish, git/signing, gh, tmux, starship, fd, fastfetch, gpg, swaylock, wlogout, waybar
│   ├── shell-common.nix         # bash, zoxide, direnv, nushell, tmux (+ reload activation)
│   ├── terminal.nix             # defaultTerminal option
│   ├── stylix.nix               # Per-user stylix targets/font sizes
│   ├── sway.nix                 # Sway config (sway_git)
│   ├── viewport.nix             # Viewport bootstrap config (stylix wallpaper, oled-snake extension, bindings)
│   ├── waybar.nix               # Base Waybar config
│   ├── xdg.nix                  # MIME apps + terminal folder handler
│   ├── services.nix             # swayidle, wl-clip-persist, gpg-agent, tmux unit
│   ├── xerj.nix                 # XERJ daemon/MCP/migration/guidance
│   ├── cf.nix                   # Cloudflare `cf` CLI guidance
│   ├── email-mcp.nix            # email-mcp bridge/launcher + send policy guidance
│   ├── google-calendar-mcp.nix  # Google Calendar MCP launcher
│   ├── obsidian-mcp.nix         # Obsidian MCP launcher/guidance
│   ├── viewport-mcp.nix         # Viewport computer-use MCP (bridge default, Node fallback)
│   ├── commit-trailer.nix       # Assisted-by trailer guidance
│   ├── follow-through.nix       # Follow-through/deploy guidance
│   ├── rewrite.nix              # /rewrite skill install
│   ├── agents.nix               # Antigravity CLI (agy) config/daemon, XERJ daemon, Hermes provider catalogs
│   ├── hermes.nix               # Hermes Agent gateway/profiles/plugins/Bot Desktop/sandbox profile
│   ├── hermes-profiles.nix      # Declarative Hermes specialist profiles
│   ├── tinyasr-dictate.nix      # Push-to-talk dictation wrapper + ydotool unit
│   ├── tinyasr-dictate-app.nix  # tinyasr-dictate shell app
│   ├── tinyasr-dictate-package.nix # TinyASR package wiring
│   ├── merge-train.nix + merge-train.sh + merge-train-all.sh # Kanban merge train
│   ├── sweep-targets.nix + sweep-targets.py # Stale cargo target/ sweep
│   ├── viewport-jobs.nix        # Nightly Viewport fuzz/mutant timers (nixos-server)
│   ├── gcp-cloud-build.nix      # nix-cloud-build helper for GCS cache
│   ├── vault-intake-watch.nix   # Intake/ inotify watcher (nixos-server)
│   ├── kanban-deadline.py
│   ├── hermes-scripts/          # autonomy-watch, disk-guard, fix-balancer, kanban-survival, model-policy,
│   │                              nightly-cycle, nightly-merge-watch, vault-intake-pending, worker-fallback,
│   │                              worker-contract + README/tests
│   ├── skills/                  # gcp-nix-build, rewrite, suno-minimax-music
│   └── hermes-plugins/          # kanban-assignee-guard, muse-ember-fix
├── pkgs/                        # Local derivations (standalone flake; single definition in default.nix)
│   ├── default.nix              # The one definition of every local derivation (20 attrs)
│   ├── flake.nix                # `nix run github:codebam/nixos?dir=pkgs#<name>` (x86_64 + aarch64)
│   ├── flake.lock               # Kept on root flake.lock's nixpkgs rev (lock-sync check)
│   ├── unfree.nix               # Unfree package allowlist shared with hosts and package flake
│   ├── agent-overview.nix       # tmux agent dashboard
│   ├── antigravity-cli.nix      # Google Antigravity CLI (`agy`, closed-source Go binary)
│   ├── cf.nix + cf/             # Cloudflare agentic CLI (`cf`) + vendored package-lock.json
│   ├── dsh.nix + dsh/          # DeepSeek Harness (`dsh`) CLI + web UI, built from the GitHub release tag
│   ├── dsh-tool-viewport.nix    # Viewport control plugin declarations (`mcp-viewport` consumes its src/)
│   ├── email-mcp.nix            # stdio->Streamable HTTP MCP bridge for Agentic Inbox
│   ├── google-calendar-mcp.nix  # Google Calendar MCP server
│   ├── helium.nix               # Helium browser from its upstream release .deb (desktop only)
│   ├── mcp-viewport.nix + mcp-viewport/ # MCP stdio Viewport control server + server.mjs/test.mjs
│   ├── obsidian-mcp.nix         # Obsidian MCP server
│   ├── openhack.nix             # OpenHack security scanner (desktop only)
│   ├── pinentry-auto.nix        # Terminal-aware pinentry
│   ├── pirateface.nix           # Pirate Face CLI (BitTorrent HF model seeding; pf + smart-seed)
│   ├── playwright-mcp.nix       # Playwright MCP wrapped to a Chromium-only browser farm
│   ├── ripwire.nix              # C++23 codebase-map CLI + MCP server
│   ├── sq-git-gpg.nix           # git gpg.program shim delegating to sequoia-sq
│   ├── usplit.nix               # Universe Splitter CLI
│   ├── viewport-mcp-bridge.nix  # Persistent `viewport mcp` bridge
│   ├── xerj.nix                 # Local AI search engine, agent memory, and MCP server
│   ├── xerj-model-bundle.nix    # XERJ Query-1 frozen model bundle
│   └── yubikey-agent.nix        # yubikey-agent v0.2.0 (PQ hybrid SSH keys)
│                                  (default.nix also exports an inline `sequoia-sq` override of nixpkgs')
├── wallpapers/                  # OLED pool (stylix image + rotation; oled-snake/gradient extensions) and switch-back neon/synthwave art
├── scripts/                     # Manual desktop tools (bundle-findings.py, kms-dropmaster.c, stream-display.sh; README.md)
├── tools/                       # viewport-batch audit tooling (bundles/manifest/design-decisions + scripts)
├── docs/                        # Index + runbooks: persistent server, LiveSync, Vultr, OVH migration, GCP build, build throughput
├── secrets/                     # SOPS-encrypted secrets (post-quantum age keys)
└── .sops.yaml                   # SOPS key configuration
```

## Documentation

- [Docs index](docs/README.md) — map of the operational runbooks below.
- [Server persistent runbook](docs/nixos-server-persistent.md) — current ops runbook for `nixos-server`.
- [Obsidian LiveSync](docs/obsidian-livesync.md) — LiveSync architecture + ops.
- [Ephemeral Vultr server](docs/vultr-ephemeral-server.md) — ephemeral compute host spin-up/teardown.
- [OVH migration](docs/nixos-server-ovh-migration.md) — CANCELLED playbook kept for reference.
- [GCP Cloud Build](docs/gcp-cloud-build.md) — GCS cache + Cloud Build.
- [Build throughput](docs/build-throughput.md) — shared cargo target measurements.

## Installing a single package

Every derivation in `pkgs/` is defined once, in `pkgs/default.nix`, and exposed
two ways, so one can be installed without adopting a host. Prefer the
`?dir=pkgs` flake: its only input is nixpkgs, so it does **not** pull this
repo's disko/lanzaboote/chaotic/... inputs for a single tool. It builds for
`x86_64-linux` and `aarch64-linux`; the parent flake's `packages` output is
`x86_64-linux` only.

```bash
nix run   github:codebam/nixos?dir=pkgs#ripwire     # mainProgram = ripwire
nix run   github:codebam/nixos?dir=pkgs#xerj        # mainProgram = xerj
nix build github:codebam/nixos?dir=pkgs#xerj-model-bundle   # data bundle, no mainProgram
```

Other verified runnable attributes (`meta.mainProgram` set): `antigravity-cli`
(`agy`), `cf`, `dsh`, `google-calendar-mcp`, `helium`, `obsidian-mcp`, `openhack`, `pirateface`,
`pinentry-auto`, `ripwire`, `usplit`, `xerj`, `yubikey-agent`; `playwright-mcp`
inherits nixpkgs' wrapper. Non-runnable/plugin/data attributes need
`nix build`: `xerj-model-bundle`, `email-mcp`, `dsh-tool-viewport`,
`mcp-viewport`, `viewport-mcp-bridge`, `sq-git-gpg`, `sequoia-sq`.

For a NixOS config or another flake, consume the overlay instead:

```nix
{
  inputs.packages.url = "github:codebam/nixos?dir=pkgs";
  # ...
  nixpkgs.overlays = [ inputs.packages.overlays.default ];  # then pkgs.ripwire, ...
}
```

The parent flake exposes the same set (`packages.x86_64-linux.<name>` and
`overlays.default`), so `nix run github:codebam/nixos#ripwire` works too — it
just evaluates the whole input graph. Unfree names are allowed through
`pkgs/unfree.nix`, shared with the hosts, so the local unfree derivations
`antigravity-cli`, `xerj` and `xerj-model-bundle` resolve without extra config
(host apps such as Google Chrome, Steam, Obsidian and Discord are also listed
in `pkgs/unfree.nix`). `pkgs/flake.lock` must keep the same nixpkgs revision
as root `flake.lock` (`checks.x86_64-linux.lock-sync` enforces it); sync with:

```sh
(cd pkgs && nix flake update --reference-lock-file ../flake.lock)
```

## Flake Inputs

| Input | Source | Notes |
|-------|--------|-------|
| `nixpkgs` | `github:nixos/nixpkgs/nixos-unstable` | root pin |
| `chaotic` | `chaotic-cx/nyx` (`nyxpkgs-unstable`) | follows nixpkgs + home-manager; vendors `jovian` |
| `home-manager` | `nix-community/home-manager` | follows nixpkgs |
| `disko` | `nix-community/disko` | follows nixpkgs |
| `lanzaboote` | `nix-community/lanzaboote` (Secure Boot) | follows nixpkgs + rust-overlay |
| `rust-overlay` | `oxalica/rust-overlay` | follows nixpkgs |
| `sops-nix` | `Mic92/sops-nix` | follows nixpkgs |
| `hermes-agent` | `NousResearch/hermes-agent` (tracks upstream `main`) | **not** following nixpkgs (patchelf patch); flake-parts follows `stylix`, home-manager follows root; lock rev rolled every 4h by `hermes-main-build` on `nixos-server` (lock-only) |
| `stylix` | `danth/stylix` | follows nixpkgs |
| `preservation` | `nix-community/preservation` | root preservation module |
| `nix-index-database` | `nix-community/nix-index-database` | follows nixpkgs |
| `lsfg-vk-flake` | `pabloaul/lsfg-vk-flake` @ `62aadfc844b2` (Aug 2025 pin) | Steam Deck only |
| `sops-pass` | `codebam/sops-pass` | follows nixpkgs |
| `viewport` | `codebam/viewport` | follows nixpkgs, rust-overlay, `lanzaboote/crane`, `stylix/systems`; lock rev `1601fdef4b0e` |
| `nixcord` | `4evy/nixcord` (Discord Phoenix + Sunbird HM module) | follows nixpkgs, home-manager, `nixcord/nixpkgs-packages` |
| `curseforge` | `spitfire05/curseforge-appimage-nix` | follows nixpkgs; desktop only |
| `nixbot` | `Mic92/nixbot` @ `21b4bfd2c669` | follows nixpkgs; enabled on `nixos-server` only — CI at `https://ci.codebam.ca` (tunnel -> `127.0.0.1:8010`), GitHub App `nixbot-codebam`, builds `.#checks` on `codebam/nixos` |

## Key Features

### Ephemeral Root Subvolume with Cleanup
Every bare-metal host (desktop, laptop, Steam Deck) wipes `/` to a fresh
subvolume on every boot via `cleanupRoot` (`cleanup-root.service` in the stage-1
initrd), which supports both btrfs and bcachefs (all three hosts currently use
btrfs). Old roots are archived under `old_roots/archive-*` for 30 days
(`keepDays`). A `noCleanup` boot specialisation flips `cleanupRoot.mode = "keep"`
to preserve the current root for troubleshooting.

### Immutable Users
`mutableUsers = false`. `codebam` (uid 1000, all hosts) and `makano` (uid 1001,
desktop-only) with declarative passwords, groups, SSH keys, and shell.

### Lix
Nix implementation replaced by Lix, bringing `nixpkgs-review`, `nix-eval-jobs`,
`nix-fast-build`, and `colmena`.

### Audio Pipeline (Desktop)
- **Three-tier sidechain ducking**: LSP `sc_compressor_stereo` buses —
  `voice_comms -> stream_mix`, `game_audio -> game_ducker -> stream_mix`, and
  `stream_media -> stream_media_ducker -> stream_mix`; `stream_mix` is the OBS
  master bus
- **Private music**: `private_music -> private_music_ducker -> hardware DAC`,
  never in `stream_mix`; ducked under Voice and Game
- **DeepFilterNet**: LADSPA noise-cancelling mic chain, pinned 48 kHz
- **PipeWire clock**: quantum 2048 default (min 256, max 4096); default rate
  384 kHz, allowed 44.1k–384k; Firefox cubeb pinned 48 kHz

### Services
- **Media**: Lidarr (`/lidarr`), Prowlarr (`/prowlarr`), Navidrome
  (`/navidrome`) behind loopback nginx + Tailscale Serve HTTPS at
  `https://nixos-desktop.tail7d7a2.ts.net/...` (no public vhost); Transmission
  is loopback RPC + open peer port, not proxied
- **DeepSeek Harness web UI**: `dsh-web` user service on `nixos-server` and
  `nixos-desktop` (loopback `127.0.0.1:3080`), mounted at `/dsh/` behind
  Tailscale Serve (plain HTTP :80 and HTTPS :443) + loopback nginx; first-visit
  tokenized URL from `dsh-web-url`. Providers, default model, auxiliary model,
  and subagent model routes mirror the Hermes model config declaratively via
  `home/dsh-home-patch.yml` (`$DSH_HOME/cordis.patch.yml`) with API keys
  from the sops `dsh-env` template.
- **Search**: SearXNG on 127.0.0.1:8081 (JSON API for agents)
- **FlareSolverr**: Podman container (loopback) for interstitial solving
- **Cloudflare tunnel**: desktop tunnel `hermes-telegram` serves only
  `llm.codebam.ca` -> `http://127.0.0.1:8080`; persistent server tunnel
  `hermes-telegram-server` serves `obsidian.codebam.ca`, `webhook.codebam.ca`,
  `ci.codebam.ca`; the `tg.codebam.ca` Matrix bridge is retired, and
  `hermes.codebam.ca` is retired/forbidden in tunnel ingress (the Hermes webapp
  is tailnet-only via Tailscale Serve on each host)
- **Local AI**: `llama-server` (`llama-cpp-vulkan`, Vulkan-only) in router mode
  on `0.0.0.0:8080` with `openFirewall = false`, tailnet `:8080` allowlist +
  Tailscale Serve HTTPS `:8443`, bearer auth `llama-cpp-api-key`;
  `pirateface-smart-seed` cache seeder
- **Networking**: Tailscale, IVPN, NetworkManager/iwd, systemd-resolved (DoT)
- **Gaming**: Steam (Gamescope, Proton CachyOS, `extest` on Steam Deck only); Steam firewall holes closed
- **GPU**: OpenRGB
- **Monitoring**: SMART disk monitoring
- **Cache**: `nix-serve-ng` on `nixos-server` (primary, priority 25) and
  `nixos-desktop` (secondary, default 30), both signed `nixos-desktop-1`;
  `cache.nixos.org` priority 40, private GCS cache priority 41; each cache host
  omits itself
- **Auto-upgrade**: daily `system.autoUpgrade` switch with `preStart`
  `nix flake update` + `pkgs/flake.lock` resync, `postStart` reboot-required
  marker + `git commit`/`git push origin HEAD` of the two lockfiles

### Desktop
- **Viewport** (Smithay): primary Wayland compositor, `chromium` shell backend
  (`chromiumBinary = google-chrome-stable` on desktop/laptop; `chromiumBinary = chromium`
  on USB; Steam Deck uses `inputs.viewport.packages.${system}.default`)
- **Sway** (`sway_git`): fallback under UWSM
- **Waybar**: transparent status bar with system stats, MPRIS controls, GPU telemetry
- **Swaylock**, **Wlogout**: screen lock and session management
- **Mprisence**: Discord Rich Presence

### Home Manager
- **Shells**: nushell (default login shell), fish, bash, tmux, starship, zoxide, direnv
- **Editors**: Helix (stock nixpkgs, nixd LSP), vim → hx alias; git signing via `sq-git-gpg`/sequoia-sq
- **Browsers**: Firefox, Google Chrome, Chromium
- **Terminals**: Ghostty (default); Rio config present but disabled
- **Agents**: Hermes Agent (CLI/gateway on all Hermes hosts, Electron app on
  desktop) and Google's Antigravity CLI (`agy`). Hermes's default profile
  registers `xerj`, `email-mcp`, and `google-calendar` (plus desktop-only
  `obsidian` and `viewport`); the `archiver` profile registers only `obsidian`.
  `agy` (`~/.gemini/config/mcp_config.json`) registers `xerj`, `ripwire`,
  headless `playwright`, `email-mcp`, and `google-calendar` (plus `viewport` on
  GUI hosts and `obsidian` on desktop). `email-mcp` is a host-side stdio bridge
  into the agentic-inbox Worker that authenticates with the `email-api-key` sops
  secret, falling back to the local `wrangler login` token (run
  `npx wrangler login` once on hosts without the secret, token in
  `~/.config/.wrangler`); `google-calendar` reads the
  `google-calendar-oauth` sops secret (fallback
  `~/.config/google-calendar-mcp/gcp-oauth.keys.json`). Outbound mail is sent
  only after an explicit authorization for that exact message -- a standing
  rule in the agent prompts. (OpenCode and OpenCode Desktop were removed on
  2026-12-19. DeepSeek Harness (`dsh`) runs on nixos-desktop and nixos-server
  with its web UI at `/dsh/`.)
- **Sandbox**: only explicit bubblewrap paths are sandboxed: the Hermes
  `sandbox` profile (official `bubblewrap` terminal backend, no personal MCP)
  and the `archiver`/`watcher` specialist profiles (`sandbox = true` bwrap
  wrappers with tmpfs `$HOME` and no host credentials). The Hermes default
  profile (`terminal.backend = "local"`), `scout`/`steward`/`fixer`, and `agy`
  execute on the host shell as `codebam`.
- **Dev**: gh, git (signed commits)
- **Media**: mpv (Anime4K upscaling), OBS Studio (VAAPI)
- **Gaming**: MangoHud, Prism Launcher (Deck), Moonlight (Deck)

### Security
- AppArmor enabled (no custom policies), polkit (wheel passwordless), `sudo.enable = false` + `run0`
- OpenSSH: key-only, no root, kbd-interactive off, tailnet-only (`openFirewall = false`)
- Yubikeys for SSH/GPG (`yubikey-agent` + gpg-agent, graphical pinentry); fleet SSH keys are ML-DSA + Yubikey P-384 (plus `droid@debian` ed25519)
- Commit signing via `sq-git-gpg`/sequoia-sq
- SOPS secrets via post-quantum age keys (`.sops.yaml`; no Yubikey age recipients)
- Secure Boot via lanzaboote on desktop, laptop, Steam Deck only (servers boot via GRUB; USB via systemd-boot)

## Convenience

```bash
# Development shell with Nix tooling (bashInteractive, nil, nixd, nixfmt, statix, deadnix)
nix develop

# Format all Nix files (nixfmt-tree)
nix fmt

# Check EVERYTHING (builds lint, lock-sync, packages and all 6 x86_64 host
# toplevels, including the Steam Deck/Jovian closure — heavy); fast targeted checks:
nix build --no-link .#checks.x86_64-linux.lint .#checks.x86_64-linux.lock-sync

# Build a single local package
nix build .#ripwire

# Rebuild the current host (sudo is disabled; run0/polkit elevation is declarative)
nixos-rebuild switch --flake .#<current-host> --elevate=run0

# Rebuild the phone VM's profile (standalone home-manager target; run on the
# device or over ssh into it)
home-manager switch --flake <repo>#droid@debian
```

`programs.nh` is not configured in this repo and `nh` is not declared in any
package list (optionally `nh home switch` on the phone VM only if `nh` is
installed there). Use `nixos-rebuild switch --flake .#<current-host>
--elevate=run0` (the repo sets `system.tools.nixos-rebuild.enableRun0Elevation =
true` and `sudo.enable = false`).

CI: a local host build plus `nix flake check`/`lint` remains the pre-push gate;
`nixbot` on `nixos-server` (CI at `https://ci.codebam.ca`) builds `.#checks` on
pushed and PR commits on `codebam/nixos`.
