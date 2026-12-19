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
| `nixos-server` | x86_64 | ext4 (incl. `/srv` data) | Hetzner Cloud cx53 (persistent: Telegram, CouchDB/LiveSync, R2 backups) |
| `nixos-server-ephemeral` | x86_64 | ext4 (hybrid GPT) | Vultr KVM on-demand via `nixos-anywhere` (no snapshot) |
| `nixos-usb` | x86_64 | btrfs on LUKS2 | 32 GiB portable multiboot USB |

### Desktop (`nixos-desktop`)
- AMD Ryzen 7 5700X3D + Radeon RX 7900 XTX
- Dual 2560x1440@240 Hz monitors (DP-1, DP-3)
- `linuxPackages_latest`, AMD pstate + prefcore, full preempt
- aarch64 binfmt emulation
- GPU overclocking via `applyGpuSettings` systemd service (3050 MHz core, 334 W power cap)
- AMDGPU overdrive enabled
- BTRFS `@root` wiped every boot via `cleanupRoot`
- Vulkan/ROCm support enabled (`llama-server` via `llama-cpp-vulkan`)

### Laptop (`nixos-laptop`)
- Samsung SSD, btrfs on LUKS root filesystem
- `linuxPackages_latest`
- Power management: `power-profiles-daemon`, `thermald`, `upower`, `powertop`
- No Steam or discrete GPU

### Steam Deck (`nixos-steamdeck`)
- Jovian NixOS module (vendored prebuilt through `chaotic`): Steam Deck device
  support, Decky Loader, Steam auto-start
- Viewport session, Sway as fallback (Plasma6 on for Jovian's
  "Switch to Desktop" session)
- Extest layer, Gamescope, Proton CachyOS
- RetroArch with libretro cores, Prism Launcher, Moonlight
- Disko declares a 2 GiB btrfs swapfile (`/swap/swapfile`)
- Distributed builds off the desktop

### Android Linux Terminal (`droid@debian`)
- Debian trixie VM on aarch64, inside the Android Terminal app (AVF); it keeps
  its own OS, so it is provisioned as a standalone home-manager profile
  (`homeConfigurations."droid@debian"`, `droid/home.nix`) rather than a host
- Shell stack and CLI tooling only (nushell, starship, carapace, tmux, git,
  gh, helix, ripgrep, ...); activated on the device with `nh home switch`
- SSH both ways is managed from this repo: the VM's key is declared with the
  fleet keys in `modules/users/default.nix`, and the VM's own
  `~/.ssh/authorized_keys` + ssh client config come from its profile; the
  private half is backed up in `secrets/secrets.yaml` for re-provisioning

## Flake Structure

```
/persistent/etc/nixos/
├── flake.nix                    # Entry point: hosts, inputs, packages, devShell
├── flake.lock
├── repo-pulse.nu                # One-shot repo dashboard (commit cadence, file sizes, pins)
├── modules/                     # Shared NixOS modules (every host)
│   ├── default.nix
│   ├── chaotic.nix              # Chaotic NG (vendors prebuilt Jovian; Mesa Git off)
│   ├── lix.nix                  # Lix Nix implementation overlay
│   ├── hardware/                # Bluetooth, uinput, graphics, QMK, redistributable firmware
│   ├── programs/                # nix-index, UWSM/sway, fish, wireshark, gnupg,
│   │                              gaming (Steam/Gamescope), sops-pass
│   ├── security/                # ACME, polkit, apparmor, rtkit, no sudo
│   ├── services/                # scx-loader, tailscale, pipewire, openssh, ...
│   ├── stylix/                  # kanagawa scheme, Papirus icons, capitaine cursor,
│   │                              JetBrainsMono Nerd Font, neon wallpaper
│   ├── system/                  # boot, cleanup-root, env, fonts, journald,
│   │                              networking, nix, nixpkgs (overlays), preservation,
│   │                              streaming-mode, sysctl, systemd, time, xdg, zram
│   └── users/                   # Root + codebam (immutable, nushell, Yubikey SSH keys)
├── desktop/
│   ├── disko.nix                # GPT → LUKS → btrfs subvolumes
│   └── configuration/           # cleanupRoot, Viewport, AMDGPU, nftables
│                                  VPN-bypass, services (Lidarr/Prowlarr/Transmission/
│                                  Navidrome/Ollama/OpenRGB/nginx/SearXNG/FlareSolverr),
│                                  audio routing (media ducker, DeepFilterNet), SOPS
│                                  secrets, GPU OC, makano user, nix-serve (tailnet cache),
│                                  daily flake update + kernel/firmware reboot notice
├── desktop-laptop/              # Shared: Podman, IVPN, OBS Studio
├── laptop/
│   └── configuration/           # cleanupRoot (btrfs), power-profiles-daemon, thermald
├── steamdeck/
│   └── configuration/           # cleanupRoot (btrfs), Jovian, Viewport desktop
│                                  session, Decky, Steam, RetroArch,
│                                  gaming/extest, lsfg-vk, Moonlight, distributed builds
├── droid/
│   └── home.nix                 # Standalone home-manager profile for the Android
│                                  Linux Terminal VM (aarch64 Debian; not a NixOS host)
├── home/                        # Shared home-manager for codebam
│   ├── home.nix                 # Packages, env vars, custom scripts
│   ├── programs.nix             # fish, git, gh, tmux, starship, fastfetch, gpg, wlogout,
│   │                              helix, firefox, mpv (Anime4K), mangohud, browsers,
│   │                              terminals (ghostty, rio)
│   ├── xerj.nix                 # Shared XERJ daemon, MCP wrapper, migration, and guidance
│   ├── agents.nix               # opencode/pi providers, MCP servers, AGENTS.md
│   ├── cf.nix                   # Cloudflare CLI guidance shared by the agent prompts
│   ├── email-mcp.nix            # email-mcp server: agentic-inbox bridge and send policy
│   ├── google-calendar-mcp.nix  # Google Calendar MCP launcher
│   ├── services.nix             # swayidle, wl-clip-persist, gpg-agent, tmux user unit
│   ├── shell-common.nix         # bash, zoxide, direnv, nushell, tmux
│   ├── stylix.nix               # Per-user theming targets
│   ├── sway.nix                 # Sway config (keybindings, outputs, inputs, gaps, bars)
│   ├── terminal.nix             # defaultTerminal option
│   ├── viewport.nix             # Viewport bootstrap config
│   ├── voxtype.nix              # Offline dictation daemon and transcript processing
│   ├── waybar.nix               # Base Waybar bar config
│   └── xdg.nix                  # MIME apps
├── pkgs/                        # Local derivations (also a standalone flake)
│   ├── default.nix              # The one definition of every local derivation
│   ├── flake.nix                # `nix run github:codebam/nixos?dir=pkgs#<name>`
│   ├── unfree.nix               # Unfree names the hosts and package flake allow
│   ├── agent-overview.nix       # tmux agent dashboard
│   ├── dsh.nix                  # DeepSeek Harness CLI
│   ├── dsh-tool-nu.nix          # dsh's Nushell (`nu`) tool plugin
│   ├── opencode-cli.nix         # @opencode/cli v2 (opencode)
│   ├── opencode-desktop-beta.nix
│   ├── pinentry-auto.nix        # terminal-aware pinentry
│   ├── polariumcode/            # Polarium Code desktop app (AppImage wrapper)
│   ├── ripwire.nix              # C++ codebase-map CLI + MCP server
│   ├── sigmashake-desktop.nix
│   ├── ssg.nix                  # sigmashake CLI
│   ├── voxtype-plainify.nix     # transcript filter (a sed program, not a package)
│   ├── xerj.nix                 # local AI search engine, agent memory, and MCP server
│   └── xerj-model-bundle.nix    # XERJ Query-1 neurosymbolic facts model bundle
├── wallpapers/                  # Stylix wallpaper and the OLED rotation pool
├── scripts/                     # manual desktop tools, see scripts/README.md
├── secrets/                     # SOPS-encrypted secrets (age post-quantum keys)
└── .sops.yaml                   # SOPS key configuration
```

## Installing a single package

Every derivation in `pkgs/` is defined once, in `pkgs/default.nix`, and exposed
two ways, so one can be installed without adopting a host. Prefer the
`?dir=pkgs` flake: its only input is nixpkgs, so it does **not** pull this
repo's disko/lanzaboote/chaotic/... inputs for a single tool.

```bash
nix run   github:codebam/nixos?dir=pkgs#ripwire
nix build github:codebam/nixos?dir=pkgs#dsh
nix profile install github:codebam/nixos?dir=pkgs#xerj
```

For a NixOS config or another flake, consume the overlay instead:

```nix
{
  inputs.packages.url = "github:codebam/nixos?dir=pkgs";
  # ...
  nixpkgs.overlays = [ inputs.packages.overlays.default ];  # then pkgs.ripwire, ...
}
```

The parent flake exposes the same set (`packages.<system>.<name>` and
`overlays.default`), so `nix run github:codebam/nixos#ripwire` works too — it
just evaluates the whole input graph. Unfree names are allowed through
`pkgs/unfree.nix`, shared with the hosts, so `ssg`, `sigmashake-desktop` and
`polariumcode` resolve without extra config. `voxtype-plainify` is not here: it
is a sed program, not a derivation.

## Flake Inputs

| Input | Source |
|-------|--------|
| `nixpkgs` | nixos-unstable |
| `chaotic` | chaotic-cx/nyx (nyxpkgs-unstable; vendors prebuilt Jovian) |
| `home-manager` | nix-community/home-manager |
| `disko` | nix-community/disko |
| `lanzaboote` | nix-community/lanzaboote (Secure Boot) |
| `rust-overlay` | oxalica/rust-overlay |
| `sops-nix` | Mic92/sops-nix |
| `hermes-agent` | NousResearch/hermes-agent (pinned release tag) |
| `nixcord` | 4evy/nixcord |
| `stylix` | danth/stylix |
| `preservation` | nix-community/preservation |
| `nix-index-database` | nix-community/nix-index-database |
| `lsfg-vk-flake` | pabloaul/lsfg-vk-flake (Steam Deck) |
| `voxtype` | peteonrails/voxtype v1.3.2 |
| `sops-pass` | codebam/sops-pass |
| `viewport` | codebam/viewport (compositor; default `servoshell` backend) |

## Key Features

### Ephemeral Root Subvolume with Cleanup
Every bare-metal host wipes `/` to a fresh subvolume on every boot using
`cleanup-root`, a custom stage-1 systemd service supporting both btrfs and
bcachefs. Old roots archived under `old_roots/` for 30 days. A `noCleanup` boot
specialisation preserves the current root for troubleshooting.

### Immutable Users
`mutableUsers = false`. `codebam` (uid 1000, all hosts) and `makano` (uid 1001,
desktop) with declarative passwords, groups, SSH keys, and shell.

### Lix
Nix implementation replaced by Lix, bringing `nixpkgs-review`, `nix-eval-jobs`,
`nix-fast-build`, and `colmena`.

### Audio Pipeline (Desktop)
- **Media ducker**: LSP sidechain compressor ducks media when game audio detected
- **Game listen**: Direct-to-DAC loopback for low-latency game audio
- **DeepFilterNet**: AI noise cancellation for microphone input
- Low-latency quantum (256/512), configurable sample rates (44.1k–96k)

### Services
- **Media**: Lidarr, Prowlarr, Transmission, Navidrome behind nginx on the
  tailnet name (no public vhost and no ACME certificate)
- **Search**: SearXNG on 127.0.0.1:8081 (JSON API for agents)
- **Cloudflare**: FlareSolverr container (loopback) for interstitial solving
- **Cloudflare tunnel**: cloudflared serves `tg.codebam.ca` for the Matrix
  appservice webhook bridge on `127.0.0.1:3081` (locally-managed tunnel,
  nothing listens on the WAN)
- **Local AI**: `llama-server` (`llama-cpp-vulkan`, loopback)
- **Networking**: Tailscale, IVPN, NetworkManager/iwd, systemd-resolved (DoT)
- **Gaming**: Steam (extest, Gamescope, Proton CachyOS); Steam firewall holes closed
- **GPU**: OpenRGB
- **Monitoring**: SMART disk monitoring
- **Cache**: `nix-serve-ng` on the desktop serves the tailnet (laptop/Deck pull
  locally-built paths instead of compiling them)

### Desktop
- **Viewport** (Smithay rewrite): primary Wayland compositor, `servoshell`
  (Servo) backend
- **Sway** (`sway_git`): fallback under UWSM
- **Waybar**: transparent status bar with system stats, MPRIS controls, GPU telemetry
- **Swaylock**, **Wlogout**: screen lock and session management
- **Mprisence**: Discord Rich Presence

### Home Manager
- **Shells**: nushell (default login shell), fish, bash, tmux, starship, zoxide, direnv
- **Editors**: Helix (git, nixd LSP), vim → hx alias
- **Browsers**: Firefox, Google Chrome, Ungoogled Chromium
- **Terminals**: Ghostty, Rio
- **Agents**: Hermes Agent, OpenCode, OpenCode Desktop, and dsh.
  OpenCode and Hermes's main profile run as trusted host harnesses; dsh's web
  profile also registers shared memory and headless Playwright MCP. dsh and
  OpenCode additionally register the `email-mcp` server,
  a host-side stdio bridge into the agentic-inbox Worker that authenticates
  with the `email-api-key` sops secret, falling back to the local `wrangler
  login` token (run `npx wrangler login` once from that checkout on hosts
  without the secret), and the `google-calendar` MCP server, which reads the
  `google-calendar-oauth` sops secret. Outbound mail is sent only after an
  explicit authorization for that exact message -- a standing rule in the
  agent prompts.
- **Sandbox**: dsh is the one harness that runs its commands in a sandbox by
  default -- the bundled bwrap/Landlock world, rooted at the process cwd, with
  no host credentials or Nix daemon socket forwarded. Other host harnesses
  (OpenCode, non-sandboxed Hermes profiles) execute on the host shell as the user.
- **Dev**: gh, git (signed commits)
- **Media**: mpv (Anime4K upscaling), OBS Studio (VAAPI)
- **Gaming**: MangoHud, Prism Launcher (Deck), Moonlight (Deck)

### Security
- AppArmor enabled, polkit (wheel passwordless), no sudo
- OpenSSH: key-only, no root, kbd-interactive off, tailnet-only (`openFirewall = false`)
- GPG agent with Yubikeys (graphical pinentry)
- SOPS secrets via age + Yubikeys
- Secure Boot via lanzaboote

## Convenience

```bash
# Development shell with Nix tooling
nix develop

# Format all Nix files
nix fmt

# Check all configurations (builds every host)
nix flake check

# Build a single local package
nix build .#ripwire

# Rebuild
nh os switch

# Rebuild the phone VM's profile (run on the device, or over ssh into it)
nh home switch
```
