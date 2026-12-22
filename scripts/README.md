# scripts — manual host tools

These files are deliberately not imported, packaged, or started by the flake.
Nothing under modules/, home/ or pkgs/ references them; run them by hand from a
checkout on the host they target (the desktop). `bundle-findings.py` is pure
stdlib Python and runs anywhere; only its `desktop`/`wpe` verification gates
require the desktop/Arch container.

## stream-display.sh

Streams the whole display output (VT console and Wayland session) to YouTube
HLS, or records it to a local Matroska file. Capture uses ffmpeg's kmsgrab, so
it follows whatever the GPU is scanning out; the encode is VAAPI.

    ./scripts/stream-display.sh [--output DP-1] [--file out.mkv] \
        [--codec h264|hevc|av1] [--pass-entry NAME | --key-file PATH] \
        [--fps N] [--bitrate 6M] [--size WxH] [--kms-device PATH] \
        [-h|--help]

Defaults and requirements:

- Flags: `--output`, `--file`, `--codec`, `--key-file`, `--pass-entry`, `--fps`,
  `--bitrate`, `--size`, `--kms-device`, `-h|--help` (prints the usage header).
  Unknown flags exit 2. There is no `--audio` flag.
- Defaults: `--codec h264`, `--pass-entry youtube-hls`, `--fps 30`,
  `--bitrate 6M`, `--size` empty (native resolution), `--output` empty (first
  active plane), `--kms-device` auto-picked from the first connected/enabled
  DRM connector, VAAPI `/dev/dri/renderD128`, log level `warning`. The VAAPI
  device and log level are env-only (`STREAM_VAAPI_DEVICE`, `STREAM_LOGLEVEL`);
  all env overrides are `STREAM_OUTPUT`, `STREAM_FILE`, `STREAM_CODEC`,
  `STREAM_PASS_ENTRY`, `STREAM_KEY_FILE`, `STREAM_FPS`, `STREAM_BITRATE`,
  `STREAM_SIZE`, `STREAM_KMS_DEVICE`, `STREAM_VAAPI_DEVICE`, `STREAM_LOGLEVEL`.
- Desktop only: needs a DRM/KMS device and a VAAPI render node (default
  /dev/dri/renderD128).
- Re-execs itself with run0 because kmsgrab needs CAP_SYS_ADMIN. The stream key
  from `pass show youtube-hls` is written to a 0600 temp file and unlinked by
  the privileged half (an explicit `--key-file` is passed as an absolute path
  and left untouched); it never enters argv or the environment. `--key-file`
  clears the pass entry and `--pass-entry` clears the key file; `--file` clears
  both and reads no stream key (local recording).
- Nix with flakes is required: the script runs ffmpeg-full, drm_info, jq and gcc
  from nixpkgs on demand.
- h264 is the only codec observed to play back on YouTube; AV1 ingests but never
  appears in Studio, hevc is untested.

## kms-dropmaster.c

An LD_PRELOAD shim for ffmpeg's kmsgrab. ffmpeg opens the DRM primary node with
open(O_RDWR), which hands it DRM master when no compositor holds it; kmsgrab
does not need master, and holding it makes the compositor fail to start with
EBUSY. The shim interposes `open`, `open64`, `openat`, and `openat64` for paths
prefixed `/dev/dri/card`, drops master immediately after such an open
(`DRM_IOCTL_DROP_MASTER`), and is harmless when another process already holds
it.

It is not built standalone: stream-display.sh compiles it into its private
workdir with:

    nix shell nixpkgs#gcc -c gcc -O2 -shared -fPIC -o "$SHIM" "$SHIM_SRC"

(no `-ldl`). If `KMS_DROPMASTER_DEBUG` is set to any value, every
`/dev/dri/card*` open attempt is logged to stderr with its ioctl return value
and errno.

## bundle-findings.py

Turns a review-finding corpus into fix bundles that share no file, for the
round-N analysis runs that fan out one Kanban card per bundle.

    ./scripts/bundle-findings.py findings.json \
        -o bundles.json -m manifest.md --repo ~/Documents/git/Viewport

- `findings.json` is the durable input (a flat list of findings, or a list of
  bundles from an older layout); `bundles.json` and `manifest.md` are generated
  and must not be hand-edited.
- Flags: positional `input` (`findings.json`), `-o/--out` (default
  `bundles.json`), `-m/--manifest` (default `manifest.md`), `--repo DIR`,
  `--check`, `--selftest`, `--emit-findings PATH`.
- Clustering is union-find over *every* file each finding names. Keying only on
  the primary file — what the first pass did — left 38 files in two or more
  bundles, so two branches edited the same file and only met at merge time.
- Exits non-zero if any file is still shared, if a finding is lost, or if a
  `files` entry is not a plain path (`foo.rs:12-34` is a location, not a path).
- `--check` regenerates in memory and fails when `bundles.json` or
  `manifest.md` on disk is stale or missing; it skips `--emit-findings` and
  still requires the input corpus (`findings.json`).
- `--repo` warns about referenced files that do not exist in the checkout; it
  only prints warnings and never changes the exit code.
- `--emit-findings PATH` writes the flattened corpus, which is how a corpus is
  produced from an older bundles.json.
- `--selftest` runs the built-in cases with no input and writes nothing.
- Large bundles are not a bug: a finding that names files from several areas
  forces all of them into one component. The manifest lists those "glue"
  findings so the corpus can be split per file instead.
- Every bundle carries a `verification` dict (`route`, `standard_gate_covers`,
  `tags`, and `paths` — a list of `{tag, route, gate, note, files}`) computed
  from its files, because the standard gate — `cargo test --workspace` in
  `nix develop .#rust` — never compiles some of them:

  | tag | route | explicit verification path (`gate` string) |
  | --- | --- | --- |
  | `cef` (`crates/viewport-shell-cef/`) | desktop | `nix build .#viewport-shell-cef` (the flake package sets `CEF_PATH`; the crate is workspace-excluded) |
  | `servo-embedded` (`crates/viewport-shell-servo/`) | desktop | `by hand on the desktop only: cargo test inside crates/viewport-shell-servo` — building it builds Servo from source (hours); exempt from the batch gate, report unverified if not run |
  | `servoshell` (`crates/viewport-shell-servoshell/`) | targeted | `nix develop .#rust --command cargo test -p viewport-shell-servoshell` (a workspace member that links no engine; live behaviour needs `.#servoshell`) |
  | `wpe` (`crates/viewport-web/shim/`, exact `crates/viewport-web/src/wpe.rs`, `src/webkit.rs`, `src/lib.rs`, `build.rs`) | wpe | `nix develop .#wpe --command cargo test -p viewport-web --features wpe` (hours-long uncached `wpewebkit` build) |
  | `viewport-web` (the rest of `crates/viewport-web/`) | targeted | `nix develop .#rust --command cargo test -p viewport-web` (default features; proves nothing about `wpe`) |
  | `aur-srcinfo` (`packaging/aur/`) | desktop | `makepkg --printsrcinfo > .SRCINFO in packaging/aur/<pkg>/ (on Arch or in the packaging container), then commit the regenerated .SRCINFO`; never hand-edit `.SRCINFO` |

  Route strictness is `desktop > wpe > targeted > standard`; within a file the
  strictest matching rule wins (the exact `wpe` matcher beats the crate-wide
  `viewport-web` prefix), and a bundle's route is the strictest among its files,
  so one excluded-crate finding makes the whole component desktop/wpe instead
  of standard. Card creators must copy the tag into the card body and must not
  report the standard gate as passing for a `desktop`/`wpe` bundle. Recompute
  the tag with `verification_for(files)` after carving findings out of a bundle
  or chunking it into sequential cards — the surviving files decide, not the
  parent bundle.

  Note: `cargo test --workspace` is the **Viewport repo/CI** standard gate;
  Hermes `workerPolicy` (`home/hermes.nix`) forbids whole-suite sweeps on
  workers, so cards must name the narrow `-p`/module gate.
