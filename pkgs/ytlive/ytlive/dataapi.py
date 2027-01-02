"""YouTube Data API v3 backend (official API, using the user's GCP project).

Reading uses an API key (videos.list + liveChat/messages.list). Sending uses an
OAuth 2.0 token with the youtube.force-ssl scope from 'ytlive --login'
(liveChat/messages.insert).
"""
from __future__ import annotations
import datetime
import json
import urllib.error
import urllib.parse
import urllib.request

from .oauth import (
    OAuthError,
    get_access_token,
    load_config,
    load_oauth_client,
    resolve_api_key,
)
from .youtube import (
    AuthError,
    ChatDisabledError,
    ChatMessage,
    ChatPage,
    HttpClient,
    HttpResponse,
    NotLiveError,
    SendError,
    SendState,
    Target,
    TargetError,
    WatchInfo,
    YouTubeError,
)

API_BASE = "https://www.googleapis.com/youtube/v3"
MAX_MESSAGE_LENGTH = 200


class DataApiError(YouTubeError):
    pass


def _parse_iso(value) -> float:
    if not value:
        return 0.0
    try:
        s = str(value).strip()
        if s.endswith("Z"):
            s = s[:-1] + "+00:00"
        return datetime.datetime.fromisoformat(s).timestamp()
    except (ValueError, TypeError):
        return 0.0


def _api_error_from_body(status: int, text: str) -> str:
    try:
        data = json.loads(text)
    except (json.JSONDecodeError, TypeError):
        data = None
    if isinstance(data, dict) and isinstance(data.get("error"), dict):
        err = data["error"]
        message = str(err.get("message") or "")
        errors = err.get("errors") or []
        reason = ""
        if errors and isinstance(errors[0], dict):
            reason = str(errors[0].get("reason") or "")
        if reason == "quotaExceeded":
            return "YouTube Data API daily quota exceeded (resets midnight US/Pacific)."
        if reason == "keyInvalid":
            return "YouTube Data API key is invalid (check api_key in ~/.config/ytlive/config.json)."
        if reason == "liveChatEnded":
            return "The live chat has ended."
        if reason == "liveChatDisabled":
            return "Live chat is disabled for this video."
        if reason == "liveChatNotFound":
            return "Live chat not found for this broadcast."
        if reason == "rateLimitExceeded":
            return "You are sending messages too quickly; wait a moment and try again."
        if message:
            return message
    return f"HTTP {status}: " + text[:200].replace(chr(10), " ")


def parse_data_api_item(item: dict) -> ChatMessage | None:
    if not isinstance(item, dict):
        return None
    snippet = item.get("snippet") or {}
    author = item.get("authorDetails") or {}
    mtype = str(snippet.get("type") or "")
    name = str(author.get("displayName") or "unknown")
    mid = str(item.get("id") or "")
    badges = []
    if author.get("isChatOwner"):
        badges.append("owner")
    if author.get("isChatModerator"):
        badges.append("mod")
    if author.get("isChatSponsor"):
        badges.append("member")
    if author.get("isVerified"):
        badges.append("verified")
    ts = _parse_iso(snippet.get("publishedAt"))
    display = str(snippet.get("displayMessage") or "")
    if mtype == "textMessageEvent":
        text = (snippet.get("textMessageDetails") or {}).get("messageText") or display
        return ChatMessage(id=mid, author=name, text=str(text), kind="message", badges=badges, timestamp=ts)
    if mtype == "superChatEvent":
        d = snippet.get("superChatDetails") or {}
        return ChatMessage(
            id=mid, author=name, text=str(d.get("userComment") or display), kind="superchat",
            amount=str(d.get("amountDisplayString") or ""), badges=badges, timestamp=ts,
        )
    if mtype == "superStickerEvent":
        d = snippet.get("superStickerDetails") or {}
        return ChatMessage(
            id=mid, author=name, text="[Super Sticker]", kind="supersticker",
            amount=str(d.get("amountDisplayString") or ""), badges=badges, timestamp=ts,
        )
    if mtype == "newSponsorEvent":
        return ChatMessage(id=mid, author=name, text=display or "became a member", kind="membership", badges=badges, timestamp=ts)
    if mtype == "memberMilestoneChatEvent":
        d = snippet.get("memberMilestoneChatDetails") or {}
        text = str(d.get("userComment") or display or "reached a membership milestone")
        return ChatMessage(id=mid, author=name, text=text, kind="membership", badges=badges, timestamp=ts)
    if mtype in ("giftMembershipReceivedEvent", "membershipGiftingEvent"):
        return ChatMessage(id=mid, author=name, text=display or "gifted a membership", kind="gift", badges=badges, timestamp=ts)
    if mtype in ("sponsorOnlyModeStartedEvent", "sponsorOnlyModeEndedEvent", "chatEndedEvent", "userBannedEvent", "pollEvent", "fanFundingEvent"):
        return ChatMessage(id=mid, author="YouTube", text=display or mtype, kind="system", timestamp=ts)
    if display:
        return ChatMessage(id=mid, author=name, text=display, kind="system", badges=badges, timestamp=ts)
    return None


def parse_data_api_response(data: dict) -> ChatPage:
    page = ChatPage()
    if not isinstance(data, dict):
        return page
    for item in data.get("items") or []:
        if not isinstance(item, dict):
            continue
        snippet = item.get("snippet") or {}
        mtype = str(snippet.get("type") or "")
        if mtype == "messageDeletedEvent":
            deleted_id = (snippet.get("messageDeletedDetails") or {}).get("deletedMessageId") or item.get("id")
            if deleted_id:
                page.deleted_ids.append(str(deleted_id))
            continue
        if mtype == "tombstone":
            continue
        msg = parse_data_api_item(item)
        if msg:
            page.messages.append(msg)
    try:
        page.timeout_ms = int(data.get("pollingIntervalMillis") or 5000)
    except (TypeError, ValueError):
        page.timeout_ms = 5000
    page.continuation = data.get("nextPageToken")
    return page


class DataApiSession:
    """One live chat over the official YouTube Data API v3."""

    backend_name = "YouTube Data API"

    def __init__(self, target: Target, http: HttpClient | None = None, prefer_top_chat: bool = False,
                 cookie_source: str = "auto", api_key: str | None = None, config: dict | None = None,
                 client_file: str | None = None, poll_interval: float = 0.0):
        self.target = target
        self.http = http or HttpClient()
        self.prefer_top_chat = prefer_top_chat
        self.cookie_source = cookie_source
        self.config = config if config is not None else load_config()
        self.api_key = resolve_api_key(api_key, self.config)
        self.client_file = client_file
        self.poll_interval = poll_interval
        self.video_id = ""
        self.chat_id = ""
        self.info: WatchInfo | None = None
        self.continuation = ""
        self.seen_ids: set[str] = set()
        self.seen_order: list[str] = []
        self.cookies = None
        self.cookie_error = ""
        self.send_state: SendState | None = None
        self.send_state_checked = False
        self.send_state_source = ""
        self.first_poll = True
        self.ended = False

    def _get(self, path: str, params: dict, access_token: str | None = None) -> HttpResponse:
        params = dict(params)
        headers = {}
        if access_token:
            headers["Authorization"] = "Bearer " + access_token
        else:
            if not self.api_key:
                raise DataApiError("No YouTube Data API key configured.")
            params["key"] = self.api_key
        url = API_BASE + "/" + path + "?" + urllib.parse.urlencode(params)
        return self.http.request(url, headers=headers)

    def _get_json(self, path: str, params: dict, access_token: str | None = None) -> dict:
        resp = self._get(path, params, access_token)
        if resp.status != 200:
            raise DataApiError(_api_error_from_body(resp.status, resp.text))
        try:
            return json.loads(resp.text)
        except json.JSONDecodeError as e:
            raise DataApiError("YouTube Data API returned invalid JSON.") from e

    def _resolve_channel_id(self) -> str:
        if self.target.kind == "handle":
            data = self._get_json("channels", {"part": "id", "forHandle": self.target.value})
            items = data.get("items") or []
            if not items:
                raise TargetError("Could not find YouTube channel " + self.target.value)
            return str(items[0].get("id") or "")
        if self.target.kind == "channel":
            value = self.target.value
            if value.startswith("/user/"):
                data = self._get_json("channels", {"part": "id", "forUsername": value[len("/user/"):]})
                items = data.get("items") or []
                if items:
                    return str(items[0].get("id") or "")
            elif value.startswith("/c/"):
                # Legacy /c/ custom URL: read the channel live page to find the handle/channel id.
                resp = self.http.get("https://www.youtube.com" + value + "/live")
                if resp.status < 400:
                    import re
                    m = re.search(r'"channelId":"(UC[A-Za-z0-9_-]+)"', resp.text)
                    if m:
                        return m.group(1)
                    m = re.search(r'<link rel="canonical" href="https://www.youtube.com/channel/(UC[A-Za-z0-9_-]+)"', resp.text)
                    if m:
                        return m.group(1)
                raise TargetError("Could not resolve channel " + self.target.original)
            return value
        raise TargetError("Unsupported target: " + self.target.original)

    def connect(self) -> WatchInfo:
        if not self.api_key:
            raise DataApiError("No YouTube Data API key configured.")
        if self.target.kind == "video":
            self.video_id = self.target.value
        else:
            channel_id = self._resolve_channel_id()
            data = self._get_json("search", {
                "part": "id",
                "channelId": channel_id,
                "eventType": "live",
                "type": "video",
                "maxResults": 5,
            })
            items = data.get("items") or []
            video_id = ""
            for item in items:
                vid = ((item.get("id") or {}).get("videoId"))
                if vid:
                    video_id = str(vid)
                    break
            if not video_id:
                raise NotLiveError(self.target.original + " is not live right now.")
            self.video_id = video_id
        data = self._get_json("videos", {"part": "snippet,liveStreamingDetails", "id": self.video_id})
        items = data.get("items") or []
        if not items:
            raise YouTubeError("YouTube video not found: " + self.video_id)
        item = items[0]
        snippet = item.get("snippet") or {}
        lsd = item.get("liveStreamingDetails") or {}
        if not lsd:
            raise NotLiveError("This video is not a live stream.")
        chat_id = str(lsd.get("activeLiveChatId") or "")
        if not chat_id:
            if lsd.get("actualEndTime"):
                raise NotLiveError("This broadcast is not live right now.")
            raise ChatDisabledError("Live chat is not available for this video.")
        self.chat_id = chat_id
        self.continuation = ""
        self.first_poll = True
        self.ended = False
        self.info = WatchInfo(
            video_id=self.video_id,
            title=str(snippet.get("title") or ""),
            channel=str(snippet.get("channelTitle") or ""),
            channel_id=str(snippet.get("channelId") or ""),
            api_key="",
            client_version="",
            context={},
            continuation=chat_id,
            is_live=True,
            live_chat_title="YouTube Data API",
        )
        return self.info

    def poll(self) -> ChatPage:
        if not self.info or not self.chat_id:
            raise DataApiError("Not connected")
        params = {"part": "snippet,authorDetails", "liveChatId": self.chat_id, "maxResults": 200}
        if self.continuation:
            params["pageToken"] = self.continuation
        resp = self._get("liveChat/messages", params)
        if resp.status != 200:
            raise DataApiError(_api_error_from_body(resp.status, resp.text))
        try:
            data = json.loads(resp.text)
        except json.JSONDecodeError as e:
            raise DataApiError("YouTube Data API returned invalid JSON while polling chat.") from e
        page = parse_data_api_response(data)
        self.continuation = page.continuation or ""
        if not self.continuation:
            self.ended = True
        if self.poll_interval > 0:
            page.timeout_ms = max(1000, int(self.poll_interval * 1000))
        page.timeout_ms = max(1000, min(60000, page.timeout_ms))
        fresh = []
        for msg in page.messages:
            if msg.id:
                if msg.id in self.seen_ids:
                    continue
                self.seen_ids.add(msg.id)
                self.seen_order.append(msg.id)
            fresh.append(msg)
        if len(self.seen_order) > 20000:
            drop = self.seen_order[:10000]
            self.seen_order = self.seen_order[10000:]
            self.seen_ids.difference_update(drop)
        page.messages = fresh
        page.continuation = self.continuation or None
        self.first_poll = False
        return page

    def _oauth_client(self) -> tuple[str, str] | None:
        return load_oauth_client(self.config, self.client_file)

    def check_send_state(self, force: bool = False) -> SendState:
        if not force and self.send_state_checked and self.send_state is not None:
            return self.send_state
        if not self.info:
            return SendState(enabled=False, reason="Not connected.")
        try:
            client = self._oauth_client()
        except OAuthError as e:
            self.send_state = SendState(enabled=False, reason=str(e))
            self.send_state_checked = True
            return self.send_state
        if not client:
            self.send_state = SendState(enabled=False, reason="Not signed in - run ytlive --login to sign in with YouTube")
            self.send_state_checked = True
            return self.send_state
        cid, secret = client
        token = get_access_token(cid, secret)
        if not token:
            self.send_state = SendState(enabled=False, reason="Not signed in - run ytlive --login to sign in with YouTube")
            self.send_state_checked = True
            return self.send_state
        resp = self._get("channels", {"part": "snippet", "mine": "true"}, access_token=token)
        if resp.status == 401:
            token = get_access_token(cid, secret, force_refresh=True)
            if token:
                resp = self._get("channels", {"part": "snippet", "mine": "true"}, access_token=token)
        if resp.status != 200:
            self.send_state = SendState(enabled=False, reason=_api_error_from_body(resp.status, resp.text))
            self.send_state_checked = True
            return self.send_state
        try:
            data = json.loads(resp.text)
            items = data.get("items") or []
            author = ""
            if items:
                author = str((items[0].get("snippet") or {}).get("title") or "")
        except json.JSONDecodeError:
            author = ""
        self.send_state = SendState(
            enabled=True, authenticated=True, author=author or "signed in", max_length=MAX_MESSAGE_LENGTH
        )
        self.send_state_checked = True
        return self.send_state

    def send(self, text: str) -> dict:
        if not self.info:
            raise SendError("Not connected.")
        state = self.check_send_state()
        if not state.enabled:
            raise AuthError(state.reason or "Sending is not available for this chat.")
        if not text.strip():
            raise SendError("Message is empty.")
        if len(text) > state.max_length:
            raise SendError(f"Message is longer than YouTube's {state.max_length}-character limit.")
        client = self._oauth_client()
        if not client:
            raise AuthError("Not signed in - run ytlive --login to sign in with YouTube")
        cid, secret = client
        token = get_access_token(cid, secret)
        if not token:
            raise AuthError("Not signed in - run ytlive --login to sign in with YouTube")
        payload = {
            "snippet": {
                "liveChatId": self.chat_id,
                "type": "textMessageEvent",
                "textMessageDetails": {"messageText": text},
            }
        }
        url = API_BASE + "/liveChat/messages?part=snippet"
        data = json.dumps(payload).encode("utf-8")
        for attempt in range(2):
            headers = {
                "Authorization": "Bearer " + token,
                "Content-Type": "application/json",
                "Origin": "https://www.youtube.com",
            }
            resp = self.http.request(url, data, headers)
            if resp.status == 401 and attempt == 0:
                token = get_access_token(cid, secret, force_refresh=True)
                if token:
                    continue
            break
        if resp.status != 200:
            raise SendError(_api_error_from_body(resp.status, resp.text))
        try:
            return json.loads(resp.text)
        except json.JSONDecodeError as e:
            raise SendError("YouTube Data API returned invalid JSON for the sent message.") from e
