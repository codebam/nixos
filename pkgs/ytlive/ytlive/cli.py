"""Command line entry point for ytlive."""
from __future__ import annotations

import argparse
import locale
import os
import sys
import time

from . import __version__
from .client import create_session
from .oauth import (
    OAuthError,
    config_path,
    delete_token,
    load_config,
    load_oauth_client,
    login,
    token_path,
)
from .ui import run_tui
from .youtube import YouTubeError, parse_target


def format_message(msg) -> str:
    ts = time.strftime("%H:%M:%S", time.localtime(msg.timestamp)) if msg.timestamp else time.strftime("%H:%M:%S")
    if msg.kind == "system":
        return f"[{ts}] * {msg.text}"
    if msg.kind == "pinned":
        return f"[{ts}] [PINNED] {msg.author}: {msg.text}"
    if msg.kind == "superchat":
        return f"[{ts}] [SUPER CHAT {msg.amount}] {msg.author}: {msg.text}"
    if msg.kind == "supersticker":
        return f"[{ts}] [SUPER STICKER {msg.amount}] {msg.author}: {msg.text}"
    if msg.kind == "membership":
        return f"[{ts}] [MEMBER] {msg.author} {msg.text}"
    if msg.kind == "gift":
        return f"[{ts}] [GIFT] {msg.author} {msg.text}"
    badges = "".join(f"[{b.upper()}]" for b in msg.badges)
    return f"[{ts}] {badges}{msg.author}: {msg.text}"


def print_chat(session, out=None) -> int:
    out = out or sys.stdout
    while True:
        page = session.poll()
        for msg in page.messages:
            print(format_message(msg), file=out, flush=True)
        for mid in page.deleted_ids:
            print(f"[{time.strftime('%H:%M:%S')}] [deleted] {mid}", file=out, flush=True)
        if page.continuation is None and not page.messages:
            print("[chat ended]", file=out, flush=True)
            return 0
        delay = max(1.0, min(60.0, page.timeout_ms / 1000.0))
        time.sleep(delay)


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="ytlive",
        description="YouTube live chat in your terminal: read any public live stream and send messages through the YouTube Data API (or InnerTube).",
        epilog=(
            "Examples:\n"
            "  ytlive https://www.youtube.com/@SkyNews/live\n"
            "  ytlive 'https://www.youtube.com/watch?v=p88oZ2-0AOk'\n"
            "  ytlive @SkyNews\n"
            "  ytlive p88oZ2-0AOk\n"
            "\n"
            "Keys in the TUI: type + Enter sends; Up/Down/PgUp/PgDn scroll; Esc jumps to latest; Ctrl-U clears input; Ctrl-R rechecks sign-in; Ctrl-C quits."
        ),
        formatter_class=argparse.RawDescriptionHelpFormatter,
    )
    parser.add_argument("target", nargs="?", help="YouTube URL, @handle, channel URL, or video id (e.g. https://youtube.com/@Username/live)")
    parser.add_argument(
        "--backend",
        choices=["auto", "data", "innertube"],
        default="auto",
        help="Chat backend: auto (YouTube Data API when an API key is configured, else InnerTube), data, or innertube",
    )
    parser.add_argument("--api-key", default=None, metavar="KEY", help="YouTube Data API key (or YTLIVE_API_KEY / YOUTUBE_API_KEY / config.json api_key)")
    parser.add_argument("--oauth-client", default=None, metavar="FILE", help="Google OAuth client_secret JSON for sending (or config.json oauth_client)")
    parser.add_argument("--login", action="store_true", help="Sign in with Google OAuth for sending via the YouTube Data API, then exit")
    parser.add_argument("--logout", action="store_true", help="Delete the saved OAuth token, then exit")
    parser.add_argument(
        "--poll-interval",
        type=float,
        default=0.0,
        metavar="SECONDS",
        help="Minimum seconds between YouTube Data API polls (0 = YouTube's pollingIntervalMillis); raise it to stretch the daily 10,000-unit quota",
    )
    parser.add_argument(
        "--cookies",
        default="auto",
        metavar="SOURCE",
        help="Browser cookies for InnerTube sending (auto, chrome, chromium, brave, edge, firefox) or a Netscape cookies.txt path",
    )
    parser.add_argument("--top-chat", action="store_true", help="Show YouTube's filtered Top chat instead of all messages")
    parser.add_argument("--print", dest="print_mode", action="store_true", help="Print messages to stdout instead of opening the TUI")
    parser.add_argument("--no-color", action="store_true", help="Disable colors in the TUI")
    parser.add_argument("--version", action="version", version="ytlive " + __version__)
    return parser


def main(argv=None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    try:
        locale.setlocale(locale.LC_ALL, "")
    except locale.Error:
        pass
    if args.logout:
        if delete_token():
            print("Removed " + str(token_path()))
        else:
            print("No saved token at " + str(token_path()))
        return 0
    if args.login:
        cfg = load_config()
        try:
            client = load_oauth_client(cfg, args.oauth_client)
        except OAuthError as e:
            print("ytlive: " + str(e), file=sys.stderr)
            return 1
        if not client:
            print(
                "ytlive: no OAuth client configured. Pass --oauth-client FILE or add oauth_client to " + str(config_path()),
                file=sys.stderr,
            )
            return 1
        cid, secret = client
        try:
            login(cid, secret)
        except OAuthError as e:
            print("ytlive: " + str(e), file=sys.stderr)
            return 1
        print("Signed in. Token saved to " + str(token_path()))
        return 0
    raw = args.target
    if not raw:
        if not sys.stdin.isatty():
            parser.error("a YouTube URL, @handle, or video id is required")
        try:
            raw = input("YouTube URL, @handle, or video id: ").strip()
        except EOFError:
            raw = ""
    if not raw:
        print("ytlive: no target given", file=sys.stderr)
        return 2
    try:
        target = parse_target(raw)
        session = create_session(
            target,
            prefer_top_chat=args.top_chat,
            cookie_source=args.cookies,
            backend=args.backend,
            api_key=args.api_key,
            client_file=args.oauth_client,
            poll_interval=args.poll_interval,
        )
        info = session.connect()
    except YouTubeError as e:
        print("ytlive: " + str(e), file=sys.stderr)
        return 1
    except KeyboardInterrupt:
        return 130
    if args.print_mode:
        try:
            return print_chat(session)
        except KeyboardInterrupt:
            return 0
        except YouTubeError as e:
            print("ytlive: " + str(e), file=sys.stderr)
            return 1
    os.environ.setdefault("ESCDELAY", "25")
    try:
        return run_tui(session, info, use_color=not args.no_color)
    except KeyboardInterrupt:
        return 0
