# ytlive

YouTube live chat in your terminal. Connect to any public livestream by its
watch link, its `@handle/live` URL, or just an `@handle`, read chat live,
and send messages from the TUI.

Default backend is the **official YouTube Data API v3** using your Google Cloud
project: an API key reads chat, and an OAuth 2.0 token (`youtube.force-ssl`)
sends it. If no API key is configured it falls back to YouTube's public
InnerTube web API with browser cookies for sending.

```
 ytlive » The Sun - LIVE: ... 
 @alice: hello from the terminal
 [MOD] @bob: this is a mod message
 ★ @carol [$5.00]: super chat text
 · Welcome to live chat! Remember to guard your privacy.
 > hello world_
 connected [YouTube Data API] | sending as codebam (11/200)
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

### Options

```
usage: ytlive [-h] [--backend {auto,data,innertube}] [--api-key KEY]
               [--oauth-client FILE] [--login] [--logout] [--poll-interval SECONDS]
               [--cookies SOURCE] [--top-chat] [--print] [--no-color] [--version] [target]

  --backend {auto,data,innertube}   auto (Data API when an API key is configured, else InnerTube),
                                     data, or innertube
  --api-key KEY                    YouTube Data API key (or YTLIVE_API_KEY / YOUTUBE_API_KEY)
  --oauth-client FILE               Google OAuth client_secret JSON for sending
  --login                            Sign in with Google OAuth for sending via the YouTube Data API
  --logout                           Delete the saved OAuth token
  --poll-interval SECONDS          Minimum seconds between Data API polls (0 = YouTube's
                                     pollingIntervalMillis); raise it to stretch the daily quota
  --cookies SOURCE                 InnerTube/browser-cookie source: auto, chrome, chromium, brave,
                                     edge, firefox, or a Netscape cookies.txt path
  --top-chat                       Show YouTube's filtered Top chat instead of all messages
  --print                           Print messages to stdout instead of opening the TUI
  --no-color                        Disable colors in the TUI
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
| Ctrl-R | re-read credentials and re-check sign-in |
| Ctrl-L | redraw |
| Ctrl-C | quit |

## YouTube Data API backend (your GCP project)

The Data API backend is selected automatically when an API key is configured
(`--api-key`, `YTLIVE_API_KEY`, `YOUTUBE_API_KEY`, or `api_key` in
`~/.config/ytlive/config.json`), or forced with `--backend data`.

What it calls:

| Step | Endpoint | Quota |
| --- | --- | --- |
| Resolve `@handle` | `channels.list?part=id&forHandle=@handle` | 1 unit |
| Find current live stream for a channel | `search.list?part=id&channelId=...&eventType=live&type=video` | 1 call of the separate 100/day `search.list` allowance |
| Read title/channel/activeLiveChatId | `videos.list?part=snippet,liveStreamingDetails&id=VIDEO_ID` | 1 unit |
| Poll chat | `liveChat/messages.list?part=snippet,authorDetails&liveChatId=...&pageToken=...` | 5 units |
| Send a message | `liveChat/messages.insert?part=snippet` (OAuth) | 20 units |

The default GCP quota is 10,000 units per day (resets midnight US/Pacific) plus
100 `search.list` calls per day. Polling at YouTube's `pollingIntervalMillis`
(typically ~2s) uses 5 units per poll, so 10,000 units is about 65 minutes of
continuous reading; pass `--poll-interval 15` to make it last many hours. The
API key costs 1 unit per connect for a direct video URL.

### Credentials

- **API key (reading):** stored as `api_key` in `~/.config/ytlive/config.json`
  (mode 0600) or supplied with `--api-key` / `YTLIVE_API_KEY` / `YOUTUBE_API_KEY`.
- **OAuth (sending):** `ytlive --login` runs Google's installed-app loopback flow
  with PKCE (state + code verifier, no client-side secret logging) and stores a
  refreshable token at `~/.config/ytlive/token.json` (mode 0600). The token is
  refreshed automatically; `ytlive --logout` deletes it. The OAuth client is read
  from `oauth_client` in `~/.config/ytlive/config.json` or `--oauth-client FILE`
  (a downloaded `client_secret_*.json` works directly).
- Scope requested: `https://www.googleapis.com/auth/youtube.force-ssl`.

Config example (`~/.config/ytlive/config.json`):

```json
{
  "api_key": "AIza...",
  "oauth_client": {
    "client_id": "<project-number>-<hash>.apps.googleusercontent.com",
    "client_secret": "GOCSPX-..."
  }
}
```

On this machine the config uses the `spottube` API key from project
`sean-behan` (YouTube Data API already enabled) and the Desktop OAuth client
from project `hermes-calendar-510021` (YouTube Data API enabled for it). The
login token was created with `ytlive --login` for swb1998@gmail.com.

## InnerTube fallback backend

With no API key configured (or `--backend innertube`), ytlive reads chat from
the public watch page and YouTube's InnerTube endpoint
`youtubei/v1/live_chat/get_live_chat`, resolving `@handle/live` via the page's
canonical link. No account or API key is needed. Sending uses browser cookies:
Chrome / Chromium / Brave / Edge OSCrypt v10 cookies decrypted with the system
keyring (`secret-tool` from libsecret) or Firefox cookies, newest profile first
until one is signed in; `--cookies PATH` accepts a Netscape `cookies.txt`.
Each signed send uses a fresh `SAPISIDHASH` authorization header.

The first chat response carries feed tokens for Top chat and Live chat; ytlive
switches to the unfiltered Live chat feed unless `--top-chat` is given.

## Install on this NixOS machine

The package is declared in `/etc/nixos/pkgs/ytlive.nix` and added to
`home/home.nix`, so after `nixos-rebuild switch` the command is simply:

```sh
ytlive https://www.youtube.com/@username/live
```

The Nix wrapper puts `secret-tool` (libsecret) on `PATH` so Chrome cookie
decryption works in InnerTube mode. The development checkout lives at
`~/Documents/git/ytlive` and the private upstream is
https://github.com/codebam/ytlive .

## Run from the checkout

```sh
./bin/ytlive https://www.youtube.com/@SkyNews/live
python3 -m ytlive --print @SkyNews
```

Requirements: Python 3.10+ (standard library only). On Linux, `secret-tool`
(libsecret) is needed only for reading Chromium-family cookies in InnerTube
mode; the Data API backend and Firefox/Netscape cookies do not need it.

## Tests

```sh
python3 -m unittest discover -s tests -v                    # offline unit tests
YTLIVE_LIVE_TEST=1 python3 -m unittest tests.test_live -v  # live network checks
```

The live tests cover both backends: real read + continuation against a live
stream, and the signed-in send path with an over-long draft so YouTube rejects
it (no message is ever posted by the tests), plus the anonymous 401.

## How it is put together

| File | Responsibility |
| --- | --- |
| `ytlive/cli.py` | argument parsing, `--login` / `--logout`, `--print` mode, `format_message` |
| `ytlive/client.py` | InnerTube session, target resolution, send state and sending, backend factory |
| `ytlive/dataapi.py` | YouTube Data API v3 backend (videos/channels/search/liveChat) |
| `ytlive/oauth.py` | PKCE loopback OAuth flow, token storage/refresh, config/secret resolution |
| `ytlive/youtube.py` | HTTP client, SAPISIDHASH headers, InnerTube chat JSON parsing |
| `ytlive/cookies.py` | Chrome/Chromium/Brave/Edge/Firefox/`cookies.txt` cookie loading |
| `ytlive/aes.py` | minimal pure-Python AES-128-CBC decryption for OSCrypt v10 values |
| `ytlive/ui.py` | curses TUI, wrapping, scrolling, input editing, background workers |

## Limitations

- Live chat only; chat replay on finished streams is not shown.
- The Data API backend does not know about subscribers-only / members-only
restrictions until you try to send; YouTube's rejection message is shown.
- Read-only when YouTube restricts participation or the OAuth/browser login is
missing.
- Emoji render as their text shortcut (e.g. `:face_with_tears_of_joy:`) or glyph;
custom channel emotes are shown as their shortcut when YouTube provides one.
- No moderation actions (delete/timeout/ban), polls, or Super Chat purchase.
- YouTube's InnerTube endpoints and the Data API quota rules are controlled by
YouTube and can change.
