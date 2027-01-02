"""High-level YouTube live chat session: resolve a target, poll chat, send messages."""
from __future__ import annotations

import base64
import json
import os
import re
import time
import urllib.parse

from .cookies import Cookie, candidate_cookie_sources, has_youtube_login
from .youtube import (
    YOUTUBE_ORIGIN,
    AuthError,
    ChatDisabledError,
    ChatPage,
    HttpClient,
    NotLiveError,
    SendError,
    SendState,
    Target,
    TargetError,
    WatchInfo,
    YouTubeError,
    extract_ytcfg,
    extract_ytinitialdata,
    extract_ytinitialplayerresponse,
    parse_chat_response,
)


def _canonical_video_id(html: str) -> str | None:
    m = re.search(r'<link rel="canonical" href="([^"]+)"', html)
    if not m:
        return None
    url = m.group(1)
    parsed = urllib.parse.urlparse(url)
    if parsed.hostname and parsed.hostname.endswith("youtube.com") and parsed.path == "/watch":
        vid = urllib.parse.parse_qs(parsed.query).get("v", [""])[0]
        if re.match(r"^[A-Za-z0-9_-]{11}$", vid):
            return vid
    return None


def _live_video_from_initial_data(data) -> str | None:
    """Look for a currently-live video inside a channel live page."""
    found = []

    def walk(o):
        if isinstance(o, dict):
            if "videoRenderer" in o and isinstance(o["videoRenderer"], dict):
                vr = o["videoRenderer"]
                badges = json.dumps(vr.get("badges") or [])
                if "LIVE_NOW" in badges and vr.get("videoId"):
                    found.append(str(vr["videoId"]))
            for v in o.values():
                walk(v)
        elif isinstance(o, list):
            for v in o:
                walk(v)

    walk(data)
    return found[0] if found else None


def resolve_video_id(target: Target, http: HttpClient) -> str:
    """Turn a parsed target into an 11-character video id."""
    if target.kind == "video":
        return target.value
    if target.kind == "handle":
        path = "/" + target.value.lstrip("/") + "/live"
    elif target.kind == "channel":
        value = target.value
        if value.startswith("/c/") or value.startswith("/user/"):
            path = value + "/live"
        else:
            path = "/channel/" + value + "/live"
    else:
        raise TargetError("Unsupported target: " + target.original)
    url = YOUTUBE_ORIGIN + path
    resp = http.get(url)
    if resp.status == 404:
        raise NotLiveError("No live stream found at " + url)
    if resp.status >= 400:
        raise YouTubeError(f"YouTube returned HTTP {resp.status} for {url}")
    vid = _canonical_video_id(resp.text)
    if not vid:
        m = re.search(r'"updatedMetadataEndpoint":\{"videoId":"([A-Za-z0-9_-]{11})"', resp.text)
        if m:
            vid = m.group(1)
    if not vid:
        data = extract_ytinitialdata(resp.text)
        if data is not None:
            vid = _live_video_from_initial_data(data)
    if not vid:
        raise NotLiveError(target.original + " is not live right now.")
    return vid


def _find_live_chat_renderer(initial_data: dict) -> dict | None:
    if not isinstance(initial_data, dict):
        return None
    try:
        r = initial_data["contents"]["twoColumnWatchNextResults"]["conversationBar"]["liveChatRenderer"]
        if isinstance(r, dict):
            return r
    except (KeyError, TypeError):
        pass
    found = []

    def walk(o):
        if isinstance(o, dict):
            if "liveChatRenderer" in o and isinstance(o["liveChatRenderer"], dict):
                found.append(o["liveChatRenderer"])
            for v in o.values():
                walk(v)
        elif isinstance(o, list):
            for v in o:
                walk(v)

    walk(initial_data)
    return found[0] if found else None


def _pick_continuation(renderer: dict, prefer_top_chat: bool = False) -> tuple[str, str]:
    """Return the watch page's opening (continuation, filter title).

    The watch page's own feed-selector tokens are stubs: YouTube answers them
    with HTTP 400. The opening token always gives the default feed; the first
    chat response then carries working tokens for Top chat and Live chat in
    its header, which LiveChatSession uses to switch to all messages.
    """
    for cont in renderer.get("continuations") or []:
        for key in ("reloadContinuationData", "timedContinuationData", "invalidationContinuationData"):
            c = cont.get(key)
            if isinstance(c, dict) and c.get("continuation"):
                return str(c["continuation"]), "Top chat"
    return "", ""


def fetch_watch_info(video_id: str, http: HttpClient, prefer_top_chat: bool = False) -> WatchInfo:
    url = YOUTUBE_ORIGIN + "/watch?v=" + video_id
    resp = http.get(url)
    if resp.status >= 400:
        raise YouTubeError(f"YouTube returned HTTP {resp.status} for {url}")
    html = resp.text
    player = extract_ytinitialplayerresponse(html)
    initial = extract_ytinitialdata(html)
    cfg = extract_ytcfg(html)
    if not player and not initial:
        raise YouTubeError("Could not parse the YouTube watch page.")
    playability = (player or {}).get("playabilityStatus") or {}
    status = playability.get("status")
    reason = playability.get("reason") or ""
    details = (player or {}).get("videoDetails") or {}
    is_live = bool(details.get("isLive"))
    if not is_live:
        micro = ((player or {}).get("microformat") or {}).get("playerMicroformatRenderer") or {}
        lbd = micro.get("liveBroadcastDetails") or {}
        is_live = bool(lbd.get("isLiveNow"))
    renderer = _find_live_chat_renderer(initial or {})
    if status in ("ERROR", "LOGIN_REQUIRED", "UNPLAYABLE") and not renderer:
        msg = reason or status or "Video unavailable"
        raise NotLiveError(msg)
    if not renderer:
        if status == "LIVE_STREAM_OFFLINE":
            msg = reason or "This live stream is offline."
            raise NotLiveError(msg)
        if details.get("isLiveContent") and not is_live:
            raise NotLiveError("This broadcast is not live right now.")
        if not details.get("isLiveContent") and not is_live:
            raise NotLiveError("This video is not a live stream.")
        raise ChatDisabledError("Live chat is not available for this video.")
    continuation, chat_title = _pick_continuation(renderer, prefer_top_chat)
    if not continuation:
        raise ChatDisabledError("Live chat is not available for this video.")
    api_key = str(cfg.get("INNERTUBE_API_KEY") or "")
    client_version = str(cfg.get("INNERTUBE_CLIENT_VERSION") or "")
    context = cfg.get("INNERTUBE_CONTEXT")
    if not isinstance(context, dict) or not context.get("client"):
        context = {"client": {"clientName": "WEB", "clientVersion": client_version, "hl": "en", "gl": "US"}}
    title = str(details.get("title") or "")
    channel = str(details.get("author") or "")
    channel_id = str(details.get("channelId") or "")
    return WatchInfo(
        video_id=video_id,
        title=title,
        channel=channel,
        channel_id=channel_id,
        api_key=api_key,
        client_version=client_version,
        context=context,
        continuation=continuation,
        is_live=is_live,
        live_chat_title=chat_title,
    )


def fetch_chat_page(info: WatchInfo, continuation: str, http: HttpClient) -> ChatPage:
    url = f"{YOUTUBE_ORIGIN}/youtubei/v1/live_chat/get_live_chat?key={urllib.parse.quote(info.api_key)}&prettyPrint=false"
    payload = {"context": info.context, "continuation": continuation}
    resp = http.post_json(url, payload, client_version=info.client_version)
    if resp.status == 401 or resp.status == 403:
        raise AuthError(f"YouTube rejected the chat request (HTTP {resp.status}).")
    if resp.status >= 400:
        raise YouTubeError(f"YouTube returned HTTP {resp.status} while polling chat.")
    try:
        data = json.loads(resp.text)
    except json.JSONDecodeError as e:
        raise YouTubeError("YouTube returned invalid JSON while polling chat.") from e
    if isinstance(data, dict) and data.get("error"):
        err = data["error"]
        msg = err.get("message") if isinstance(err, dict) else str(err)
        raise YouTubeError(msg or "YouTube chat error")
    return parse_chat_response(data)


def _extract_error_message(data: dict) -> str:
    err = data.get("errorMessage")
    if isinstance(err, dict):
        r = err.get("liveChatTextActionsErrorMessageRenderer") or {}
        parts = []
        for key in ("errorText", "editMessageText"):
            runs = (r.get(key) or {}).get("runs") or []
            text = "".join(str(x.get("text", "")) for x in runs)
            if text:
                parts.append(text)
        if parts:
            return " ".join(parts)
    e = data.get("error")
    if isinstance(e, dict) and e.get("message"):
        return str(e["message"])
    return ""


def parse_live_chat_input(html: str) -> SendState:
    """Read the chat input panel from a signed-in /live_chat?v= page."""
    data = extract_ytinitialdata(html)
    if not isinstance(data, dict):
        return SendState(enabled=False, reason="Could not read the YouTube live chat page.")
    lcr = (data.get("contents") or {}).get("liveChatRenderer") or {}
    panel = lcr.get("actionPanel")
    if not isinstance(panel, dict):
        return SendState(enabled=False, reason="YouTube did not return a chat input panel.")
    if "liveChatMessageInputRenderer" in panel:
        r = panel["liveChatMessageInputRenderer"] or {}
        author = ""
        an = r.get("authorName")
        if isinstance(an, dict):
            author = str(an.get("simpleText") or "")
        max_len = 200
        inp = ((r.get("inputField") or {}).get("liveChatTextInputFieldRenderer") or {})
        try:
            max_len = int(inp.get("maxCharacterLimit") or 200)
        except (TypeError, ValueError):
            pass
        send = (((r.get("sendButton") or {}).get("buttonRenderer") or {}).get("serviceEndpoint") or {})
        endpoint = send.get("sendLiveChatMessageEndpoint") or {}
        params = str(endpoint.get("params") or "")
        if not params:
            return SendState(enabled=False, reason="YouTube did not return send parameters.")
        return SendState(enabled=True, params=params, author=author, max_length=max_len, authenticated=True)
    if "liveChatRestrictedParticipationRenderer" in panel:
        r = panel["liveChatRestrictedParticipationRenderer"] or {}
        runs = (r.get("message") or {}).get("runs") or []
        msg = "".join(str(x.get("text", "")) for x in runs)
        return SendState(enabled=False, reason=msg or "Chat participation is restricted.", authenticated=True)
    if "messageRenderer" in panel:
        r = panel["messageRenderer"] or {}
        msg = ""
        button_text = ((((r.get("button") or {}).get("buttonRenderer") or {})).get("text"))
        for m in (r.get("message"), r.get("text"), button_text):
            if isinstance(m, dict):
                msg = str(m.get("simpleText") or "".join(str(x.get("text", "")) for x in (m.get("runs") or [])))
                if msg:
                    break
        return SendState(enabled=False, reason=msg or "Sign in to chat.")
    return SendState(enabled=False, reason="Chat input is not available in this chat.")


class LiveChatSession:
    """One connected live chat over InnerTube: target resolution, polling state, sending."""

    backend_name = "InnerTube"

    def __init__(self, target: Target, http: HttpClient | None = None, prefer_top_chat: bool = False,
                 cookie_source: str = "auto"):
        self.target = target
        self.http = http or HttpClient()
        self.prefer_top_chat = prefer_top_chat
        self.cookie_source = cookie_source
        self.video_id = ""
        self.info: WatchInfo | None = None
        self.continuation = ""
        self.seen_ids: set[str] = set()
        self.seen_order: list[str] = []
        self.cookies: list[Cookie] | None = None
        self.cookie_error: str = ""
        self._cookie_candidates = None
        self.send_state_source = ""
        self.send_state: SendState | None = None
        self.send_state_checked = False
        self.first_poll = True
        self.ended = False

    def connect(self) -> WatchInfo:
        self.video_id = resolve_video_id(self.target, self.http)
        self.info = fetch_watch_info(self.video_id, self.http, self.prefer_top_chat)
        self.continuation = self.info.continuation
        return self.info

    def poll(self) -> ChatPage:
        if not self.info or not self.continuation:
            raise YouTubeError("Not connected")
        page = fetch_chat_page(self.info, self.continuation, self.http)
        if self.first_poll:
            self.first_poll = False
            # The watch page only opens the default (Top chat) feed. Working
            # feed tokens for Top chat and Live chat arrive in the first
            # response's header; switch to unfiltered Live chat by default.
            if not self.prefer_top_chat and page.feed_tokens.get("live chat"):
                self.continuation = page.feed_tokens["live chat"]
                page.filter_mode = "LIVE_CHAT_FILTER_MODE_UNFILTERED"
            elif page.continuation:
                self.continuation = page.continuation
            else:
                self.ended = True
        elif page.continuation:
            self.continuation = page.continuation
        else:
            self.ended = True
        fresh = []
        for msg in page.messages:
            if msg.id:
                if msg.id in self.seen_ids:
                    continue
                self.seen_ids.add(msg.id)
                self.seen_order.append(msg.id)
            fresh.append(msg)
        # Keep the dedupe set bounded.
        if len(self.seen_order) > 20000:
            drop = self.seen_order[:10000]
            self.seen_order = self.seen_order[10000:]
            self.seen_ids.difference_update(drop)
        page.messages = fresh
        return page

    def load_cookies(self) -> list[Cookie] | None:
        if self.cookies is not None:
            return self.cookies
        try:
            self.cookies = load_cookies(self.cookie_source)
            self.cookie_error = ""
            return self.cookies
        except Exception as e:  # CookieError and friends
            self.cookie_error = str(e)
            self.cookies = None
            return None

    def check_send_state(self, force: bool = False) -> SendState:
        if not force and self.send_state_checked and self.send_state is not None:
            return self.send_state
        if not self.info:
            return SendState(enabled=False, reason="Not connected.")
        if self._cookie_candidates is None:
            try:
                self._cookie_candidates = candidate_cookie_sources(self.cookie_source)
            except Exception as e:
                self.cookie_error = str(e)
                self._cookie_candidates = []
        if not self._cookie_candidates:
            reason = self.cookie_error or "No signed-in YouTube cookies found in Chrome, Chromium, Brave, Edge, or Firefox."
            self.send_state = SendState(enabled=False, reason=reason)
            self.send_state_checked = True
            return self.send_state
        url = f"{YOUTUBE_ORIGIN}/live_chat?v={self.video_id}"
        first_reason = ""
        for label, cookies in self._cookie_candidates:
            if not has_youtube_login(cookies):
                first_reason = first_reason or "Browser is not signed in to YouTube."
                continue
            try:
                resp = self.http.get(url, cookies=cookies, client_version=self.info.client_version)
            except YouTubeError as e:
                first_reason = first_reason or str(e)
                continue
            if resp.status in (401, 403):
                first_reason = first_reason or "YouTube rejected the browser session (sign in to YouTube again)."
                continue
            if resp.status >= 400:
                first_reason = first_reason or f"YouTube returned HTTP {resp.status} for the chat input page."
                continue
            state = parse_live_chat_input(resp.text)
            if state.authenticated or state.enabled:
                self.cookies = cookies
                self.send_state = state
                self.send_state_checked = True
                self.send_state_source = label
                return state
            first_reason = first_reason or state.reason
        self.cookies = None
        self.send_state = SendState(enabled=False, reason=first_reason or "No signed-in YouTube browser session found.")
        self.send_state_checked = True
        return self.send_state

    def send(self, text: str) -> dict:
        if not self.info:
            raise SendError("Not connected.")
        state = self.check_send_state()
        cookies = self.cookies
        if not cookies:
            raise AuthError(self.cookie_error or "No browser cookies found.")
        if not state.enabled:
            raise SendError(state.reason or "Sending is not available for this chat.")
        if not text.strip():
            raise SendError("Message is empty.")
        if len(text) > state.max_length:
            raise SendError(f"Message is longer than YouTube's {state.max_length}-character limit.")
        payload = {
            "context": self.info.context,
            "params": state.params,
            "richMessage": {"textSegments": [{"text": text}]},
            "clientMessageId": base64.urlsafe_b64encode(os.urandom(16)).decode("ascii").rstrip("="),
        }
        url = f"{YOUTUBE_ORIGIN}/youtubei/v1/live_chat/send_message?key={urllib.parse.quote(self.info.api_key)}&prettyPrint=false"
        resp = self.http.post_json(url, payload, cookies=cookies, client_version=self.info.client_version)
        if resp.status == 401 or resp.status == 403:
            raise AuthError("YouTube rejected the sign-in (HTTP " + str(resp.status) + ").")
        if resp.status >= 400:
            try:
                data = json.loads(resp.text)
                msg = _extract_error_message(data)
            except json.JSONDecodeError:
                msg = ""
            raise SendError(msg or f"YouTube returned HTTP {resp.status}.")
        try:
            data = json.loads(resp.text)
        except json.JSONDecodeError as e:
            raise SendError("YouTube returned invalid JSON for the sent message.") from e
        msg = _extract_error_message(data)
        if msg:
            raise SendError(msg)
        return data


def create_session(target: Target, prefer_top_chat: bool = False, cookie_source: str = "auto",
                   backend: str = "auto", api_key: str | None = None, config: dict | None = None,
                   client_file: str | None = None, poll_interval: float = 0.0):
    """Pick the YouTube Data API backend when an API key is configured, else InnerTube."""
    from .oauth import load_config, resolve_api_key

    if backend not in ("auto", "data", "innertube"):
        raise TargetError("Unknown backend: " + str(backend))
    cfg = config if config is not None else load_config()
    key = resolve_api_key(api_key, cfg)
    if backend == "data" or (backend == "auto" and key):
        if not key:
            raise TargetError(
                "The YouTube Data API backend needs an API key: pass --api-key, set YTLIVE_API_KEY, "
                "or put \"api_key\" in ~/.config/ytlive/config.json"
            )
        from .dataapi import DataApiSession

        return DataApiSession(
            target, prefer_top_chat=prefer_top_chat, cookie_source=cookie_source, api_key=key,
            config=cfg, client_file=client_file, poll_interval=poll_interval,
        )
    return LiveChatSession(target, prefer_top_chat=prefer_top_chat, cookie_source=cookie_source)

