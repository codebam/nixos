# oled — wallpapers a panel should not remember

Procedural wallpapers for an OLED desk, built so that nothing they draw stays
in one place, and nothing they draw is bright enough to matter.

## Why a picture cannot fix burn-in

Burn-in is not a property of an image, it is a property of *exposure*: how much
light a subpixel emits, and how long it emits it in the same place. That makes
two independent failure modes, and they need different answers.

- **A bright static shape** — a logo, a bar, a sun in the corner — etches its
  own outline. Every scene here is procedural and has no shape that recurs, and
  nothing is drawn at a fixed position.
- **A whole panel held above black** — even a soft, dim, even wash ages every
  pixel of the panel, just slowly. This is the one people forget, because a
  grey wallpaper looks harmless. A frame with a large area over 25% grey is
  rejected by the generator for this reason.

And there is a third thing that no single image can do anything about: *a
single image is still*. So the pool rotates, through the compositor's own
config socket. That is the actual burn-in fix; everything else is what makes
each frame cheap to hold while it is up.

## What the numbers mean

The unit that ages a subpixel is emitted light, which is **linear**. Pixel
values in a PNG are **sRGB**, which is not: sRGB 0.5 is linear 0.214. So half
grey is a fifth of the drive, and a wallpaper that looks like a moody dark
picture is cheaper than it looks. Every frame is measured both ways:

| measure | what it is | budget |
| --- | --- | --- |
| `apl` | mean linear drive over the frame — the light emitted | < 8% |
| `drive50` | fraction of pixels over **half drive** | < 0.8% |
| `max` | brightest pixel in sRGB — whether the frame reads at all | 0.40 .. 0.95 |
| `over25` | fraction over 25% grey — a wash lights the whole panel | < 62% |

`bake.mjs selftest` prints that table for every scene, and `verify` prints it
for the files actually on disk. The shipped pool measures **0.35–4.7% mean
drive, nothing over half drive, peaks 0.48–0.72** — a moody dark picture that
costs a few percent of the panel's drive and has no pixel running hard.

The sampler scores each candidate frame and *retries* an outlier, moving both
the moment and the noise realisation, because a sparse seed of the nebula field
stays sparse at every moment. It rejects two opposite failures: too much light
(the budget above), and — the one an average cannot see — a frame that is
blank because almost nothing in it is lit. A frame with a 0.71 peak and 0.4% of
its pixels above a quarter grey is a black screen with a speck on it, and 0.08%
mean drive sounds ideal to a budget that only looks at drive.

The knob is `peak` (`--peak`, default 0.72 in `bake.mjs`; `live.html`'s
`?peak=` default is 0.55, and `[` / `]` adjust the live view by ±0.05): the
largest fraction of full drive any pixel may reach, applied as a soft
chroma-preserving knee so luminance asymptotes to it instead of clipping and
shifting hue.

## The pieces

| | |
| --- | --- |
| `live.html` | the art, and the only copy of it. Animates forever in a browser: drifts, rotates its hue, and swaps scene every `?rotate=` seconds. |
| `bake.mjs` | drives one headless Chromium over DevTools to render `live.html` to files, verify them, and preview them. |
| `oled-cycle` | rotates the pool through Viewport's control socket on an interval. |
| `pool/` | the frames, plus `manifest.json` and a `preview.html` |

Because the baker runs the same page and the same draw call as the live
wallpaper, a baked still and a live frame cannot drift apart. Nothing here
reimplements the shader in a second language.

## Using it

```console
$ node bake.mjs selftest                       # every scene, with its drive budget
$ node bake.mjs pool --count 14 --jobs 6 --w 5120 --h 1440
$ node bake.mjs verify --dir pool              # decode every file, measure it
$ node bake.mjs verify --dir pool --diff       # ... and diff it against a re-render
$ node bake.mjs sheet                          # contact sheet -> preview.png
$ ./oled-cycle --list                          # the rotation order
$ ./oled-cycle --interval 30m                  # rotate for real
```

`bake.mjs` defaults: `--w 640`, `--h 180`, `--count 24`, `--jobs 2`,
`--format webp`, `--quality 1.0`, `--dither 1`, `--dither-mode ign` (only the
exact string `bayer` selects bayer), `--apl-max 0.055`, `--peak 0.72`,
`--oct 5`, `--chrome google-chrome`, `--out` `pool` (or `preview.png` for
`sheet`).

`verify` is the check worth having. It decodes each file the way the shell will
and reports the same budget on the artifact, and with `--diff` it re-renders
the parameters that made each frame (from `manifest.json`) and compares them
pixel by pixel, flagging `maxDiff > 6/255` or `over2 > 2%`. That is what
catches an encode that crushed the dither and left the dark end banded, which
no summary average can see, because banding is a shape. The shipped pool
(`pool/manifest.json`, generated `2026-09-12T02:31:28Z`) diffs at **0/255** in
the last bake — the files are exactly what the shader drew.

To choose by eye, open `pool/preview.html`, or look at `preview.png`; both show
the frames in rotation order with their drive.

`live.html` query params: `mode` (scene index, default 0), `pal` (palette,
default `dragon`; note `?pal=`, not `?palette=`), `peak` (default 0.55), `oct`
(5), `dither` (1), `gain` (1), `dithermode` (`ign`, or `bayer`), `dpr` (1,
clamped 1..2), `preserve` (`1` enables `preserveDrawingBuffer`), `rotate`
(seconds per scene, default 1500; 0 = never), `speed` (1), `dim` (1), `t` (7.5).

`oled-cycle` options: `--pool DIR`, `--interval DUR` (default `30m`), `--once`,
`--dry-run`, `--list`, `--start`, `--seed`, `--command TEMPLATE`,
`--socket PATH`, `--quiet-at HH:MM-HH:MM`, `--quiet-only`, `--verbose`. The
shipped pool has two `quiet` frames: `04-ripple-orchid-quiet.webp` and
`09-nebula-ice-quiet.webp`.

### Size

14 frames at 5120×1440 are **29 MB**, because they are stored lossless; the
pool is committed in git (14 `.webp` files + `manifest.json` + `preview.html`).
`pool/` is a build product of `live.html` plus a fixed seed, so to regenerate
without committing it, add `pool/` to `.gitignore` and untrack it (a rebuild
rewires the PATH wrapper's baked pool from the checkout); or make it smaller
with `--count 7`. The lossless choice is not caution — WebP at quality ≤ 0.98
measured **17–18/255 of error** on the aurora frame, which is a quantiser step
several times larger than the 1-LSB dither it then throws away, and a dither
that does not survive the encode is not protecting the gradient it was added
for. At quality 1.0 WebP is lossless, and measures 2–3× smaller than PNG for
this art (`--format png` is there if you want a format that is lossless by
construction rather than by measurement).

## Wiring it into this desk

The desktop and laptop run Viewport with the **chromium** backend
(`desktop-laptop/configuration/environment.nix`: `programs.viewport.package` is
the upstream default; `chromiumBinary` is Google Chrome's Blink engine). The
compositor draws the stylix wallpaper on each output's own desktop, so DP-1 and
DP-3 mirror the same image: `stylix.image` is `pool/02-nebula-ember.webp` and
`fill` keeps its centre 2560 columns per monitor
(`modules/stylix/default.nix:16-37`; base16 scheme is `kanagawa-dragon`).

The live desktop is currently **not** showing stills from `oled-cycle`:
`home/viewport.nix:516-543` registers two procedural extensions and activates
the snake:

```json
"wallpaper_extensions": {
  "oled-gradient": "wallpapers/oled-gradient.js",
  "oled-snake": "wallpapers/oled-snake.js"
},
"wallpaper_extension": "oled-snake",
"wallpaper_options": { "palette": "dragon", "snakes": 10, "speed": 1.0, "length": 24, "cell": 14, "intensity": 1.0 },
"wallpaper_oled_guard": "warn"
```

`stylix.image` (via `home/viewport.nix:271-272` `wallpaper` /
`wallpaper_mode`) is kept as the final fallback: clearing `wallpaper_extension`
returns to it. While `wallpaper_extension = "oled-snake"` is active, the static
`config.wallpaper` path below has no visible effect — use it (or `oled-cycle`)
only when the extension is cleared or for the still pool as an alternative.

The wallpaper is settable at runtime, which upstream documents as the thing a
wallpaper cycler uses — no config reload, nothing written to disk:

```console
$ viewport msg -t config.wallpaper --path /etc/nixos/wallpapers/oled/pool/00-silk-mono.webp
$ viewport msg -t config.wallpaper --mode fill     # mode and picture are independent
```

`oled-cycle` runs that on a timer (exec `viewport msg -t config.wallpaper
--path <abs>`), holding no state on disk and starting at a fresh random point
each launch. It is already installed on PATH for the desktop, laptop and
Steam Deck by `home/home.nix:59-76` as a `writeShellApplication` that bakes
`--pool <store>/wallpapers/oled/pool`; a re-baked pool needs a rebuild to reach
that copy, or pass `--pool /etc/nixos/wallpapers/oled/pool` while iterating
(the checkout pool). No systemd unit for it is declared today; to run it as a
user service:

```nix
# oled-cycle is the writeShellApplication defined in home/home.nix (on PATH at
# /etc/profiles/per-user/codebam/bin/oled-cycle); it is not a pkgs/ package.
systemd.user.services.oled-cycle = {
  Unit = {
    Description = "Rotate the OLED wallpaper pool";
    After = [ "graphical-session.target" ];
    PartOf = [ "graphical-session.target" ];
  };
  Service = {
    ExecStart = "/etc/profiles/per-user/codebam/bin/oled-cycle --interval 30m";
    Restart = "always";
    RestartSec = 30;
  };
  Install.WantedBy = [ "default.target" ];
};
```

`pool` resolves relative to the script's own directory, so a direct
`./oled-cycle` needs no `--pool`; the PATH wrapper bakes the store pool above.
`/etc/nixos` is the stable alias for this flake checkout (symlinked to
`/persistent/etc/nixos` on impermanent hosts and to `~/nixos` on
`nixos-server`). No `WAYLAND_DISPLAY` is needed: the socket is resolved from
`--socket`, else `viewport-<WAYLAND_DISPLAY>.sock`, else the newest
`viewport-*.sock` in `$XDG_RUNTIME_DIR`/`/run/user/<uid>`
(`oled-cycle:134-146`). A 30 minute interval is a default, not a rule — what
matters is that no frame is up for hours. `--once` sets one frame and exits (for
an external timer); `--quiet-at 22:00-07:00` / `--quiet-only` prefer the pool's
two quiet frames.

For a *static* setting that survives restarts, `pool/00-*.webp` is an ordinary
picture path, so `stylix.image` can point at one (or `programs.viewport.extraArgs`
at `--wallpaper`). The rotation is the part that wants the socket.

## Choices worth knowing

- **Scene.** `silk` (domain-warped fbm), `aurora`, `nebula`, `orbit`, `ripple`,
  `bands`, `whisper`. `whisper` is a dimmer shader variant (mode 6); the pool
  also schedules every fifth frame as a still `quiet` variant (`--quiet-at` /
  `--quiet-only` in `oled-cycle`). `?mode=N` live, or `--list`. The pool's
  scenes are those 7; palettes are `dragon`, `orchid`, `ice`, `ember`,
  `synthwave`, `mono`.
- **Palette.** `dragon` is the default (`live.html` `?pal=`, not `?palette=`),
  Kanagawa Dragon's own accents on a near-black ground — the base16 scheme here
  is `kanagawa-dragon`. Low saturation is deliberate.
- **Why not an animated GIF or video.** Both are supported as a `wallpaper`,
  and both loop. A loop puts its light back in the same pixels every cycle, so
  over a day the exposure per pixel is exactly the same as a still — only
  smearier. Rotation is the thing that moves the light; the live shell instead
  uses the procedural `oled-snake` extension above.
- **`background_terminal`** would allow a genuinely animated backdrop; whether
  the current chromium backend refuses it is not documented in this repo — the
  active animated path today is `wallpaper_extension = "oled-snake"`.
- **`live.html`** is the real animated answer, at 60 fps, with a Lissajous
  pixel offset whose two periods never line up and no overscan needed — the
  content is procedural and unbounded, so translating it cannot uncover an
  edge. It needs a browser window, which is why the pool exists.
- **Silent choices.** Five octaves of fbm (`--oct`); a fixed screen-space
  interleaved-gradient dither at one LSB, which is what keeps near-black
  gradients from banding on OLED and cannot shimmer, because it is not random
  per frame (`--dither-mode bayer` swaps in the ordered matrix, ~10% smaller
  lossless, more visible as texture — off by default so a baked frame and a
  live frame stay the same picture); a black point that takes everything under
  ~0.35% drive to true zero, so those pixels are genuinely off; and no text
  anywhere, because a label is a fixed shape.
- **Not included.** Screen-off/idle handling (the compositor and swayidle
  already do that), and anything that writes to the compositor's config: the
  rotation is runtime only, so a restart lands back on `stylix.image` (or on
  the active `wallpaper_extension` when set).
