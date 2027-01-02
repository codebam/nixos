# ytlive

YouTube live chat in your terminal. Connect to any public livestream by its
watch link, its `@handle/live` URL, or just an `@handle`, read chat live,
and send messages from the TUI using the YouTube login your browser already has.

No YouTube Data API key, no Google Cloud project, no OAuth consent screen, and
the read side uses no quota-metered API at all.

```
 ytlive » The Sun - LIVE: ... | 12:00:01 | 2.7K watching
 @alice: hello from the terminal
 [MOD] @bob: this is a mod message
 ★ @carol [$5.00]: super chat text
 · Welcome to live chat! Remember to guard your privacy.
 > hello world_
 connected | sending as @you (11/200)
```

## Usage

```sh
ytlive https://www.youtube.com/@SkyNews/live       # a channel's current live stream
ytlive 'https://www.youtube.com/watch?v=p88oZ2-0AOk'   # any livestream URL
ytlive https://youtu.be/p88oZ2-0AOk
ytlive https://www.youtube.com/live/p88oZ2-0AOk
ytlive @SkyNews                                     # defaults to /live
ytlive p88oZ2-0AOk                                   # bare video id
```

Run without a target and it asks for one. `--print` streams lines to stdout
instead of opening the TUI, which is handy for piping or testing:

```sh
ytlive --print @SkyNews
```

### Keys in the TUI

| Key | Action |
| --- | --- |
| type + Enter | send the message |
| Left / Right, Ctrl-A / Ctrl-E | move the input cursor |
| Backspace / Delete / Ctrl-W / Ctrl-U | edit the draft |
| Up / Down, PgUp / PgDn | scroll chat history |
| Home / End | jump to the top / bottom |
| Esc | jump to the latest messages |
| Ctrl-R | re-read browser cookies and re-check sign-in |
| Ctrl-L | redraw |
| Ctrl-C | quit |

### Options

```
usage: ytlive [-h] [--cookies SOURCE] [--top-chat] [--print] [--no-color] [--version] [target]

  --cookies SOURCE   auto (default), chrome, chromium, brave, edge, firefox,
                       or a path to a Netscape cookies.txt file
  --top-chat         show YouTube's filtered Top chat instead of all messages
  --print             print messages to stdout instead of opening the TUI
  --no-color          disable colors in the TUI
```

## Reading chat

Reading works without any account. ytlive fetches the public watch page,
reads the live-chat continuation token and the page's public InnerTube API key
out of `ytInitialData`/`ytcfg`, and polls
`youtubei/v1/live_chat/get_live_chat`. The first response carries working
feed tokens for Top chat and Live chat, and ytlive switches to the unfiltered
Live chat feed unless `--top-chat` is given. `@handle/live` and channel URLs
are resolved from the page's canonical link, so the `@Username/live` form works
for whichever stream the channel currently has on air (and reports a clear
"not live right now" error when there is none).

Because this is InnerTube rather than the Data API, there is no daily 10,000-unit
quota to burn: polling follows the `timeoutMs` YouTube returns (usually 10s).

## Sending messages

YouTube's own web client signs each send with the browser's session cookies
(`SAPISIDHASH`). ytlive does the same instead of asking you to create a Google
Cloud OAuth client:

- It finds Chrome / Chromium / Brave / Edge / Firefox cookies on this machine,
  decrypts Chromium's OSCrypt v10 values with the key from the system keyring
  (via `secret-tool` from libsecret), and keeps them in memory only.
- It tries browser profiles newest-first until one is actually still signed in
to YouTube.
- It opens the signed-in `/live_chat?v=VIDEO` page to get YouTube's own send
parameters (and to notice restrictions such as subscribers-only or members-only
chat), then POSTs `youtubei/v1/live_chat/send_message` with a fresh
`SAPISIDHASH` authorization header.
- If the browser is not signed in, the TUI still reads chat and shows
`read-only: Sign in to chat.` in the status bar.
- `--cookies PATH` accepts a Netscape `cookies.txt` export as well (and
`--cookies chrome|chromium|brave|edge|firefox` limits which browser is read).

No password is ever asked for or stored, and no token is written to disk.

## Install on this NixOS machine

The package is declared in `/etc/nixos/pkgs/ytlive.nix` and added to
`home/home.nix`, so after `nixos-rebuild switch` the command is simply:

```sh
ytlive https://www.youtube.com/@username/live
```

The Nix wrapper puts `secret-tool` (libsecret) on `PATH` so Chrome cookie
decryption works. The development checkout lives at `~/Documents/git/ytlive`.

## Run from the checkout

```sh
./bin/ytlive https://www.youtube.com/@SkyNews/live
python3 -m ytlive --print @SkyNews
```

Requirements: Python 3.10+ (standard library only). On Linux, `secret-tool`
(libsecret) is needed to read Chrome/Chromium/Brave/Edge cookies on a keyring;
Firefox cookies and Netscape cookie files do not need it.

## Tests

```sh
python3 -m unittest discover -s tests -v          # offline unit tests
YTLIVE_LIVE_TEST=1 python3 -m unittest tests.test_live -v   # live network checks
```

The live test connects to a real livestream, verifies reading and continuation,
checks the signed-in send path with an over-long draft so YouTube rejects it
(no message is ever posted by the test), and confirms an anonymous send gets
HTTP 401.

## How it is put together

| File | Responsibility |
| --- | --- |
| `ytlive/cli.py` | argument parsing, `--print` mode, `format_message` |
| `ytlive/client.py` | target resolution, watch page parsing, polling, send state and sending |
| `ytlive/youtube.py` | InnerTube HTTP client, SAPISIDHASH headers, chat JSON parsing |
| `ytlive/cookies.py` | Chrome/Chromium/Brave/Edge/Firefox/`cookies.txt` cookie loading |
| `ytlive/aes.py` | minimal pure-Python AES-128-CBC decryption for OSCrypt v10 values |
| `ytlive/ui.py` | curses TUI, wrapping, scrolling, input editing, background workers |

## Limitations

- Live chat only; chat replay on finished streams is not shown.
- Read-only when YouTube restricts participation or the browser is not signed in.
- Emoji render as their text shortcut (e.g. `:face_with_tears_of_joy:`) or glyph;
custom channel emotes are shown as their shortcut when YouTube provides one.
- No moderation actions (delete/timeout/ban), polls, or Super Chat purchase.
- YouTube's InnerTube endpoints are undocumented and can change.
