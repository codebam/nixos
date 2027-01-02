"""YouTube InnerTube client for reading and sending live chat.

Reading live chat needs no account or API key: we fetch the public watch page,
read the live-chat continuation token out of its ytInitialData, and poll the
InnerTube live_chat/get_live_chat endpoint with the page's own public API key.

Sending a message requires a signed-in browser session. We reuse the cookies the
browser already has (see cookies.py), sign the request with SAPISIDHASH, and post
to live_chat/send_message with the params token the signed-in /live_chat page
hands out.
"""
from __future__ import annotations

import base64
import hashlib
import json
import os
import re
import time
import urllib.error
import urllib.parse
import urllib.request
from dataclasses import dataclass, field

from . import __version__
from .cookies import Cookie, cookie_header, has_youtube_login, youtube_cookies

USER_AGENT = (
    "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) "
    "Chrome/131.0.0.0 Safari/537.36"
)
YOUTUBE_ORIGIN = "https://www.youtube.com"

VIDEO_ID_RE = re.compile(r"^[A-Za-z0-9_-]{11}$")


class YouTubeError(RuntimeError):
    """Base error with a message that is safe to show in the UI."""


class TargetError(YouTubeError):
    pass


class NotLiveError(YouTubeError):
    pass


class ChatDisabledError(YouTubeError):
    pass


class AuthError(YouTubeError):
    pass


class SendError(YouTubeError):
    pass


@dataclass
class Target:
    kind: str  # 'video' | 'handle' | 'channel'
    value: str
    original: str


def parse_target(raw: str) -> Target:
    """Parse a YouTube URL, @handle, channel URL, or bare video id."""
    s = (raw or "").strip()
    if not s:
        raise TargetError("No YouTube URL, @handle, or video id given.")
    original = s
    if VIDEO_ID_RE.match(s) and "/" not in s:
        return Target("video", s, original)
    if s.startswith("@"):
        return Target("handle", s, original)
    if not re.match(r"^https?://", s):
        if "youtube.com" in s.lower() or "youtu.be" in s.lower():
            s = "https://" + s
        else:
            raise TargetError("Could not understand target: " + original)
    url = urllib.parse.urlparse(s)
    host = (url.hostname or "").lower()
    path = url.path or "/"
    if host in ("youtu.be", "www.youtu.be"):
        vid = path.strip("/").split("/")[0]
        if VIDEO_ID_RE.match(vid):
            return Target("video", vid, original)
        raise TargetError("Could not find a video id in: " + original)
    if host.endswith("youtube.com"):
        if path == "/watch":
            vid = urllib.parse.parse_qs(url.query).get("v", [""])[0]
            if VIDEO_ID_RE.match(vid):
                return Target("video", vid, original)
            raise TargetError("Missing v= video id in: " + original)
        if path == "/live_chat":
            vid = urllib.parse.parse_qs(url.query).get("v", [""])[0]
            if VIDEO_ID_RE.match(vid):
                return Target("video", vid, original)
            raise TargetError("Missing v= video id in: " + original)
        m = re.match(r"^/(?:live|embed|shorts)/([A-Za-z0-9_-]{11})", path)
        if m:
            return Target("video", m.group(1), original)
        m = re.match(r"^/(@[^/]+)(?:/.*)?$", path)
        if m:
            return Target("handle", m.group(1), original)
        m = re.match(r"^/channel/(UC[A-Za-z0-9_-]+)(?:/.*)?$", path)
        if m:
            return Target("channel", m.group(1), original)
        m = re.match(r"^/(c|user)/([^/]+)(?:/.*)?$", path)
        if m:
            return Target("channel", "/" + m.group(1) + "/" + m.group(2), original)
    raise TargetError("Could not understand target: " + original)


def _extract_json_after(html: str, marker: str):
    idx = html.find(marker)
    if idx < 0:
        return None
    start = html.find("{", idx + len(marker))
    if start < 0:
        return None
    try:
        obj, _ = json.JSONDecoder().raw_decode(html[start:])
    except json.JSONDecodeError:
        return None
    return obj


def extract_ytcfg(html: str) -> dict:
    cfg: dict = {}
    pos = 0
    while True:
        idx = html.find("ytcfg.set(", pos)
        if idx < 0:
            break
        start = html.find("{", idx)
        if start < 0:
            break
        try:
            obj, end = json.JSONDecoder().raw_decode(html[start:])
        except json.JSONDecodeError:
            pos = idx + 10
            continue
        if isinstance(obj, dict):
            cfg.update(obj)
        pos = start + end
    return cfg


def extract_ytinitialplayerresponse(html: str):
    return (
        _extract_json_after(html, "ytInitialPlayerResponse =")
        or _extract_json_after(html, "ytInitialPlayerResponse=")
    )


def extract_ytinitialdata(html: str):
    return (
        _extract_json_after(html, "ytInitialData =")
        or _extract_json_after(html, "ytInitialData=")
        or _extract_json_after(html, 'window["ytInitialData"] =')
    )


@dataclass
class HttpResponse:
    status: int
    text: str
    url: str
    headers: dict = field(default_factory=dict)


class HttpClient:
    """Small urllib wrapper with browser-like headers and optional cookie auth."""

    def __init__(self, timeout: float = 20.0, debug: bool = False):
        self.timeout = timeout
        self.debug = debug

    def request(self, url: str, data: bytes | None = None, headers: dict | None = None,
                cookies: list[Cookie] | None = None, client_version: str | None = None) -> HttpResponse:
        h = {
            "User-Agent": USER_AGENT,
            "Accept-Language": "en-US,en;q=0.9",
            "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
        }
        if cookies:
            h.update(auth_headers(cookies, client_version))
        if headers:
            h.update(headers)
        req = urllib.request.Request(url, data=data, headers=h)
        try:
            with urllib.request.urlopen(req, timeout=self.timeout) as resp:
                body = resp.read().decode("utf-8", "replace")
                return HttpResponse(resp.status, body, resp.geturl(), dict(resp.headers))
        except urllib.error.HTTPError as e:
            body = e.read().decode("utf-8", "replace")
            try:
                e.close()
            except Exception:
                pass
            return HttpResponse(e.code, body, url, dict(e.headers))
        except urllib.error.URLError as e:
            raise YouTubeError("Network error: " + str(e.reason)) from e
        except TimeoutError as e:
            raise YouTubeError("Network timeout") from e

    def get(self, url: str, cookies: list[Cookie] | None = None, client_version: str | None = None) -> HttpResponse:
        return self.request(url, None, None, cookies, client_version)

    def post_json(self, url: str, payload: dict, cookies: list[Cookie] | None = None,
                  client_version: str | None = None) -> HttpResponse:
        data = json.dumps(payload).encode("utf-8")
        headers = {"Content-Type": "application/json"}
        return self.request(url, data, headers, cookies, client_version)


def auth_headers(cookies: list[Cookie], client_version: str | None = None) -> dict:
    """Build SAPISIDHASH authorization + cookies, as YouTube's web client does."""
    jar = youtube_cookies(cookies)
    sapisid = jar.get("SAPISID")
    if not sapisid:
        raise AuthError("No YouTube SAPISID cookie found; the browser is not signed in to YouTube.")
    ts = int(time.time())
    digest = hashlib.sha1(f"{ts} {sapisid} {YOUTUBE_ORIGIN}".encode("utf-8")).hexdigest()
    h = {
        "Authorization": f"SAPISIDHASH {ts}_{digest}",
        "X-Origin": YOUTUBE_ORIGIN,
        "Origin": YOUTUBE_ORIGIN,
        "Referer": YOUTUBE_ORIGIN + "/",
        "Cookie": cookie_header(cookies),
    }
    if client_version:
        h["X-Youtube-Client-Name"] = "1"
        h["X-Youtube-Client-Version"] = client_version
    return h


@dataclass
class WatchInfo:
    video_id: str
    title: str
    channel: str
    channel_id: str
    api_key: str
    client_version: str
    context: dict
    continuation: str
    is_live: bool = True
    live_chat_title: str = ""

    @property
    def client(self) -> dict:
        return self.context.get("client", {})


@dataclass
class ChatPage:
    messages: list = field(default_factory=list)
    deleted_ids: list = field(default_factory=list)
    pinned: list = field(default_factory=list)
    continuation: str | None = None
    timeout_ms: int = 5000
    error: str | None = None
    feed_tokens: dict = field(default_factory=dict)
    filter_mode: str = ""


@dataclass
class ChatMessage:
    id: str
    author: str
    text: str
    kind: str = "message"  # message | superchat | supersticker | membership | gift | system | pinned
    amount: str = ""
    badges: list[str] = field(default_factory=list)
    timestamp: float = 0.0


@dataclass
class SendState:
    enabled: bool = False
    reason: str = ""
    params: str = ""
    author: str = ""
    max_length: int = 200
    authenticated: bool = False


def _text_from_runs(message) -> str:
    if not isinstance(message, dict):
        return ""
    if "simpleText" in message:
        return str(message.get("simpleText") or "")
    parts = []
    for run in message.get("runs") or []:
        if "text" in run:
            parts.append(str(run.get("text")))
        elif "emoji" in run:
            emoji = run.get("emoji") or {}
            shortcuts = emoji.get("shortcuts") or []
            if shortcuts:
                parts.append(str(shortcuts[0]))
            elif emoji.get("emojiId"):
                parts.append("[" + str(emoji.get("emojiId")) + "]")
    return "".join(parts)


def _badges(renderer: dict) -> list[str]:
    out = []
    for badge in renderer.get("authorBadges") or []:
        r = badge.get("liveChatAuthorBadgeRenderer") or {}
        icon = (r.get("icon") or {}).get("iconType")
        if icon == "OWNER":
            out.append("owner")
        elif icon == "MODERATOR":
            out.append("mod")
        elif icon == "VERIFIED":
            out.append("verified")
        if r.get("customThumbnail"):
            out.append("member")
    return out


def _timestamp_usec(value) -> float:
    try:
        return int(value) / 1_000_000.0
    except (TypeError, ValueError):
        return 0.0


def parse_chat_item(item: dict) -> ChatMessage | None:
    if not isinstance(item, dict):
        return None
    if "liveChatPlaceholderItemRenderer" in item:
        return None
    if "liveChatTextMessageRenderer" in item:
        r = item["liveChatTextMessageRenderer"]
        return ChatMessage(
            id=str(r.get("id", "")),
            author=_text_from_runs(r.get("authorName")),
            text=_text_from_runs(r.get("message")),
            kind="message",
            badges=_badges(r),
            timestamp=_timestamp_usec(r.get("timestampUsec")),
        )
    if "liveChatPaidMessageRenderer" in item:
        r = item["liveChatPaidMessageRenderer"]
        return ChatMessage(
            id=str(r.get("id", "")),
            author=_text_from_runs(r.get("authorName")),
            text=_text_from_runs(r.get("message")),
            kind="superchat",
            amount=_text_from_runs(r.get("purchaseAmountText")),
            badges=_badges(r),
            timestamp=_timestamp_usec(r.get("timestampUsec")),
        )
    if "liveChatPaidStickerRenderer" in item:
        r = item["liveChatPaidStickerRenderer"]
        return ChatMessage(
            id=str(r.get("id", "")),
            author=_text_from_runs(r.get("authorName")),
            text="[Super Sticker]",
            kind="supersticker",
            amount=_text_from_runs(r.get("purchaseAmountText")),
            badges=_badges(r),
            timestamp=_timestamp_usec(r.get("timestampUsec")),
        )
    if "liveChatMembershipItemRenderer" in item:
        r = item["liveChatMembershipItemRenderer"]
        text = _text_from_runs(r.get("message")) or _text_from_runs(r.get("headerSubtext"))
        return ChatMessage(
            id=str(r.get("id", "")),
            author=_text_from_runs(r.get("authorName")),
            text=text or "became a member",
            kind="membership",
            badges=_badges(r),
            timestamp=_timestamp_usec(r.get("timestampUsec")),
        )
    if "liveChatViewerEngagementMessageRenderer" in item:
        r = item["liveChatViewerEngagementMessageRenderer"]
        return ChatMessage(
            id=str(r.get("id", "")),
            author="YouTube",
            text=_text_from_runs(r.get("message")),
            kind="system",
            timestamp=_timestamp_usec(r.get("timestampUsec")),
        )
    if "liveChatSponsorshipsGiftPurchaseAnnouncementRenderer" in item:
        r = item["liveChatSponsorshipsGiftPurchaseAnnouncementRenderer"]
        header = ((r.get("header") or {}).get("liveChatSponsorshipsHeaderRenderer") or {})
        return ChatMessage(
            id=str(r.get("id", "")),
            author=_text_from_runs(header.get("authorName")) or _text_from_runs(r.get("authorName")),
            text=_text_from_runs(header.get("primaryText")) or _text_from_runs(r.get("message")),
            kind="gift",
            timestamp=_timestamp_usec(r.get("timestampUsec")),
        )
    if "liveChatSponsorshipsGiftRedemptionAnnouncementRenderer" in item:
        r = item["liveChatSponsorshipsGiftRedemptionAnnouncementRenderer"]
        return ChatMessage(
            id=str(r.get("id", "")),
            author=_text_from_runs(r.get("authorName")),
            text=_text_from_runs(r.get("message")) or "received a gift membership",
            kind="gift",
            timestamp=_timestamp_usec(r.get("timestampUsec")),
        )
    if "liveChatModeChangeMessageRenderer" in item:
        r = item["liveChatModeChangeMessageRenderer"]
        return ChatMessage(
            id=str(r.get("id", "")),
            author="YouTube",
            text=_text_from_runs(r.get("message")) or _text_from_runs(r.get("subtext")),
            kind="system",
            timestamp=_timestamp_usec(r.get("timestampUsec")),
        )
    return None


def parse_chat_response(data: dict) -> ChatPage:
    page = ChatPage()
    if not isinstance(data, dict):
        return page
    lcc = (data.get("continuationContents") or {}).get("liveChatContinuation") or {}
    for action in lcc.get("actions") or []:
        if not isinstance(action, dict):
            continue
        if "addChatItemAction" in action:
            item = (action.get("addChatItemAction") or {}).get("item") or {}
            msg = parse_chat_item(item)
            if msg:
                page.messages.append(msg)
        elif "addBannerToLiveChatCommand" in action:
            banner = ((action.get("addBannerToLiveChatCommand") or {}).get("bannerRenderer") or {}).get("liveChatBannerRenderer") or {}
            contents = banner.get("contents") or {}
            msg = parse_chat_item(contents)
            if msg:
                msg.kind = "pinned"
                page.pinned.append(msg)
        elif "markChatItemAsDeletedAction" in action:
            a = action["markChatItemAsDeletedAction"] or {}
            if a.get("targetItemId"):
                page.deleted_ids.append(str(a["targetItemId"]))
        elif "removeChatItemAction" in action:
            a = action["removeChatItemAction"] or {}
            if a.get("targetItemId"):
                page.deleted_ids.append(str(a["targetItemId"]))
    page.filter_mode = str(lcc.get("liveChatCurrentFilter") or "")
    hdr = ((lcc.get("header") or {}).get("liveChatHeaderRenderer") or {})
    items = ((((hdr.get("viewSelector") or {}).get("sortFilterSubMenuRenderer") or {}).get("subMenuItems")) or [])
    for item in items:
        if not isinstance(item, dict):
            continue
        title = str(item.get("title") or "")
        cont = (((item.get("continuation") or {}).get("reloadContinuationData") or {}).get("continuation"))
        if title and cont:
            page.feed_tokens[title.lower()] = str(cont)
    continuations = lcc.get("continuations") or []
    for cont in continuations:
        if not isinstance(cont, dict):
            continue
        for key in ("invalidationContinuationData", "timedContinuationData", "reloadContinuationData"):
            c = cont.get(key)
            if isinstance(c, dict) and c.get("continuation"):
                page.continuation = str(c["continuation"])
                try:
                    page.timeout_ms = int(c.get("timeoutMs") or page.timeout_ms)
                except (TypeError, ValueError):
                    pass
                break
        if page.continuation:
            break
    return page
