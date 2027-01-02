"""Unit tests for ytlive (stdlib unittest, no network needed)."""
import hashlib
import json
import os
import sqlite3
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from ytlive.aes import decrypt_cbc
from ytlive.cli import format_message
from ytlive.client import (
    LiveChatSession,
    _extract_error_message,
    _pick_continuation,
    fetch_chat_page,
    fetch_watch_info,
    parse_live_chat_input,
)
from ytlive.cookies import (
    Cookie,
    _decrypt_chromium_value,
    _read_chromium_profile,
    candidate_cookie_sources,
    cookie_header,
    has_youtube_login,
    load_netscape_cookies,
    youtube_cookies,
)
from ytlive.ui import badge_prefix, char_width, display_width, layout_runs, message_runs, ColorScheme
from ytlive.youtube import (
    ChatPage,
    HttpClient,
    HttpResponse,
    TargetError,
    auth_headers,
    extract_ytcfg,
    extract_ytinitialdata,
    extract_ytinitialplayerresponse,
    parse_chat_item,
    parse_chat_response,
    parse_target,
)


class FakeHttp:
    def __init__(self, get_responses=None, post_responses=None):
        self.get_responses = list(get_responses or [])
        self.post_responses = list(post_responses or [])
        self.get_calls = []
        self.post_calls = []

    def get(self, url, cookies=None, client_version=None):
        self.get_calls.append((url, cookies, client_version))
        if self.get_responses:
            return self.get_responses.pop(0)
        return HttpResponse(200, "", url)

    def post_json(self, url, payload, cookies=None, client_version=None):
        self.post_calls.append((url, payload, cookies, client_version))
        if self.post_responses:
            return self.post_responses.pop(0)
        return HttpResponse(200, "{}", url)


def make_watch_html(live=True, title="Test Stream", author="Test Channel", channel_id="UCtestchannel00000000"):
    player = {
        "playabilityStatus": {"status": "OK"},
        "videoDetails": {
            "title": title,
            "author": author,
            "channelId": channel_id,
            "isLive": live,
            "isLiveContent": live,
        },
        "microformat": {"playerMicroformatRenderer": {"liveBroadcastDetails": {"isLiveNow": live}}},
    }
    initial = {
        "contents": {
            "twoColumnWatchNextResults": {
                "conversationBar": {
                    "liveChatRenderer": {
                        "continuations": [{"reloadContinuationData": {"continuation": "WATCH_CONT"}}],
                    }
                }
            }
        }
    }
    cfg = {
        "INNERTUBE_API_KEY": "TESTKEY",
        "INNERTUBE_CLIENT_VERSION": "2.20260101.00.00",
        "INNERTUBE_CONTEXT": {"client": {"clientName": "WEB", "clientVersion": "2.20260101.00.00", "hl": "en"}},
    }
    return (
        "<html><script>var ytInitialPlayerResponse = " + json.dumps(player) + ";</script>"
        + "<script>var ytInitialData = " + json.dumps(initial) + ";</script>"
        + "<script>ytcfg.set(" + json.dumps(cfg) + ");</script></html>"
    )


def make_chat_response(actions, next_token="NEXT", timeout_ms=8000, feed_tokens=None, filter_mode=""):
    header = {}
    if feed_tokens:
        header = {
            "liveChatHeaderRenderer": {
                "viewSelector": {
                    "sortFilterSubMenuRenderer": {
                        "subMenuItems": [
                            {"title": title, "continuation": {"reloadContinuationData": {"continuation": token}}}
                            for title, token in feed_tokens.items()
                        ]
                    }
                }
            }
        }
    conts = []
    if next_token:
        conts.append({"invalidationContinuationData": {"continuation": next_token, "timeoutMs": timeout_ms}})
    return {
        "continuationContents": {
            "liveChatContinuation": {
                "actions": actions,
                "continuations": conts,
                "header": header,
                "liveChatCurrentFilter": filter_mode,
            }
        }
    }


def text_action(mid, author, text):
    return {
        "addChatItemAction": {
            "item": {
                "liveChatTextMessageRenderer": {
                    "id": mid,
                    "authorName": {"simpleText": author},
                    "message": {"runs": [{"text": text}]},
                    "timestampUsec": "1700000000000000",
                }
            }
        }
    }


class TestAes(unittest.TestCase):
    def test_reference_vector(self):
        key = bytes.fromhex("00112233445566778899aabbccddeeff")
        iv = bytes.fromhex("0f1e2d3c4b5a69788796a5b4c3d2e1f0")
        ct = bytes.fromhex("2e6b1e23e0c7e65ec6f9c0104d808c7ec9dc85216e1325dbf9165df0dfca52cec597981cfceec6744bb35d653bbb677faa847d60f69a967d20bab15e2ab50ec6")
        self.assertEqual(decrypt_cbc(key, iv, ct).decode(), "The quick brown fox jumps over the lazy dog. Padding test!")

    def test_chromium_cookie_blob(self):
        key = hashlib.pbkdf2_hmac("sha1", b"peanuts", b"saltysalt", 1, 16)
        blob = bytes.fromhex("763130952468163816c7cc147113d73f083b6aa25bb17159dbfe45297f998fd493251059c9d87497605021d5d7fd09c18feebcdf6dca0b5020fecb580fc9cb94b98feb")
        self.assertEqual(_decrypt_chromium_value(blob, ".youtube.com", [key]), b"sapisid-test-value")
        self.assertIsNone(_decrypt_chromium_value(b"v20garbage", ".youtube.com", [key]))


class TestTargets(unittest.TestCase):
    def test_urls_and_handles(self):
        cases = {
            "https://www.youtube.com/@Username/live": ("handle", "@Username"),
            "youtube.com/@Username/live": ("handle", "@Username"),
            "https://www.youtube.com/@Username": ("handle", "@Username"),
            "@Username": ("handle", "@Username"),
            "https://www.youtube.com/watch?v=p88oZ2-0AOk&t=10s": ("video", "p88oZ2-0AOk"),
            "https://youtu.be/p88oZ2-0AOk?t=5": ("video", "p88oZ2-0AOk"),
            "https://www.youtube.com/live/p88oZ2-0AOk": ("video", "p88oZ2-0AOk"),
            "https://m.youtube.com/live_chat?v=p88oZ2-0AOk": ("video", "p88oZ2-0AOk"),
            "https://www.youtube.com/channel/UCBR8-60-B28hp2BmDPdntcQ/live": ("channel", "UCBR8-60-B28hp2BmDPdntcQ"),
            "p88oZ2-0AOk": ("video", "p88oZ2-0AOk"),
        }
        for raw, expected in cases.items():
            t = parse_target(raw)
            self.assertEqual((t.kind, t.value), expected, raw)

    def test_bad_targets(self):
        for raw in ["", "https://example.com/x", "https://www.youtube.com/watch?v=short"]:
            with self.assertRaises(TargetError):
                parse_target(raw)


class TestParsing(unittest.TestCase):
    def test_watch_page_parsing(self):
        html = make_watch_html()
        player = extract_ytinitialplayerresponse(html)
        self.assertEqual(player["videoDetails"]["title"], "Test Stream")
        initial = extract_ytinitialdata(html)
        self.assertIn("twoColumnWatchNextResults", initial["contents"])
        cfg = extract_ytcfg(html)
        self.assertEqual(cfg["INNERTUBE_API_KEY"], "TESTKEY")

    def test_fetch_watch_info(self):
        http = FakeHttp(get_responses=[HttpResponse(200, make_watch_html(), "https://www.youtube.com/watch?v=p88oZ2-0AOk")])
        info = fetch_watch_info("p88oZ2-0AOk", http)
        self.assertEqual(info.title, "Test Stream")
        self.assertEqual(info.channel, "Test Channel")
        self.assertEqual(info.channel_id, "UCtestchannel00000000")
        self.assertEqual(info.api_key, "TESTKEY")
        self.assertEqual(info.client_version, "2.20260101.00.00")
        self.assertEqual(info.continuation, "WATCH_CONT")
        self.assertTrue(info.is_live)

    def test_chat_response_parsing(self):
        actions = [
            text_action("m1", "@alice", "hello"),
            {"addChatItemAction": {"item": {"liveChatPlaceholderItemRenderer": {"id": "p1"}}}},
            {"addChatItemAction": {"item": {"liveChatPaidMessageRenderer": {"id": "m2", "authorName": {"simpleText": "@bob"}, "message": {"runs": [{"text": "hi"}]}, "purchaseAmountText": {"simpleText": "$5.00"}}}}},
            {"addChatItemAction": {"item": {"liveChatMembershipItemRenderer": {"id": "m3", "authorName": {"simpleText": "@carol"}, "headerSubtext": {"runs": [{"text": "Welcome to members!"}]}}}}},
            {"addChatItemAction": {"item": {"liveChatViewerEngagementMessageRenderer": {"id": "m4", "message": {"runs": [{"text": "YouTube system note"}]}}}}},
            {"markChatItemAsDeletedAction": {"targetItemId": "m1"}},
            {"addBannerToLiveChatCommand": {"bannerRenderer": {"liveChatBannerRenderer": {"contents": {"liveChatTextMessageRenderer": {"id": "pin1", "authorName": {"simpleText": "@host"}, "message": {"runs": [{"text": "pinned"}]}}}}}}},
        ]
        page = parse_chat_response(make_chat_response(actions, next_token="NEXT", timeout_ms=7000, feed_tokens={"Top chat": "TOP", "Live chat": "LIVE"}, filter_mode="LIVE_CHAT_FILTER_MODE_DEFAULT"))
        kinds = [(m.id, m.kind, m.text) for m in page.messages]
        self.assertEqual(kinds, [("m1", "message", "hello"), ("m2", "superchat", "hi"), ("m3", "membership", "Welcome to members!"), ("m4", "system", "YouTube system note")])
        self.assertEqual(page.messages[1].amount, "$5.00")
        self.assertEqual(page.messages[2].author, "@carol")
        self.assertEqual(page.deleted_ids, ["m1"])
        self.assertEqual(len(page.pinned), 1)
        self.assertEqual(page.pinned[0].text, "pinned")
        self.assertEqual(page.pinned[0].kind, "pinned")
        self.assertEqual(page.continuation, "NEXT")
        self.assertEqual(page.timeout_ms, 7000)
        self.assertEqual(page.feed_tokens, {"top chat": "TOP", "live chat": "LIVE"})
        self.assertEqual(page.filter_mode, "LIVE_CHAT_FILTER_MODE_DEFAULT")

    def test_emoji_and_badges(self):
        item = {"liveChatTextMessageRenderer": {
            "id": "m1", "authorName": {"simpleText": "@x"},
            "message": {"runs": [{"text": "hi "}, {"emoji": {"emojiId": "e1", "shortcuts": [":wave:"]}}]},
            "authorBadges": [
                {"liveChatAuthorBadgeRenderer": {"icon": {"iconType": "MODERATOR"}}},
                {"liveChatAuthorBadgeRenderer": {"customThumbnail": {"thumbnails": []}}},
            ],
        }}
        msg = parse_chat_item(item)
        self.assertEqual(msg.text, "hi :wave:")
        self.assertEqual(msg.badges, ["mod", "member"])
        self.assertEqual(badge_prefix(msg), "[MOD] [MEMBER] ")

    def test_pick_continuation(self):
        renderer = {"continuations": [{"reloadContinuationData": {"continuation": "CONT"}}]}
        self.assertEqual(_pick_continuation(renderer), ("CONT", "Top chat"))

    def test_live_chat_input_enabled(self):
        panel = {"liveChatMessageInputRenderer": {
            "authorName": {"simpleText": "@codebam"},
            "inputField": {"liveChatTextInputFieldRenderer": {"maxCharacterLimit": 200}},
            "sendButton": {"buttonRenderer": {"serviceEndpoint": {"sendLiveChatMessageEndpoint": {"params": "PYTESTPARAMS"}}}},
        }}
        data = {"contents": {"liveChatRenderer": {"actionPanel": panel}}}
        html = "<script>window[\"ytInitialData\"] = " + json.dumps(data) + ";</script>"
        state = parse_live_chat_input(html)
        self.assertTrue(state.enabled)
        self.assertTrue(state.authenticated)
        self.assertEqual(state.params, "PYTESTPARAMS")
        self.assertEqual(state.author, "@codebam")
        self.assertEqual(state.max_length, 200)

    def test_live_chat_input_restricted(self):
        panel = {"liveChatRestrictedParticipationRenderer": {"message": {"runs": [{"text": "Subscribers-only mode"}]}}}
        data = {"contents": {"liveChatRenderer": {"actionPanel": panel}}}
        html = "<script>window[\"ytInitialData\"] = " + json.dumps(data) + ";</script>"
        state = parse_live_chat_input(html)
        self.assertFalse(state.enabled)
        self.assertTrue(state.authenticated)
        self.assertEqual(state.reason, "Subscribers-only mode")

    def test_live_chat_input_signed_out(self):
        panel = {"messageRenderer": {"button": {"buttonRenderer": {"text": {"simpleText": "Sign in to chat"}}}}}
        data = {"contents": {"liveChatRenderer": {"actionPanel": panel}}}
        html = "<script>window[\"ytInitialData\"] = " + json.dumps(data) + ";</script>"
        state = parse_live_chat_input(html)
        self.assertFalse(state.enabled)
        self.assertFalse(state.authenticated)
        self.assertEqual(state.reason, "Sign in to chat")

    def test_error_message(self):
        data = {"errorMessage": {"liveChatTextActionsErrorMessageRenderer": {"errorText": {"runs": [{"text": "Oops! Your comment is too long."}]}, "editMessageText": {"runs": [{"text": "Edit and try again."}]}}}}
        self.assertEqual(_extract_error_message(data), "Oops! Your comment is too long. Edit and try again.")
        self.assertEqual(_extract_error_message({"error": {"message": "nope"}}), "nope")
        self.assertEqual(_extract_error_message({}), "")


class TestSession(unittest.TestCase):
    def test_poll_dedupes_and_switches_feed(self):
        first = make_chat_response([text_action("m1", "@a", "one")], next_token="T1", feed_tokens={"Top chat": "TOP", "Live chat": "LIVE_TOKEN"})
        second = make_chat_response([text_action("m1", "@a", "one"), text_action("m2", "@b", "two")], next_token="T2")
        http = FakeHttp(post_responses=[HttpResponse(200, json.dumps(first), "u"), HttpResponse(200, json.dumps(second), "u")])
        session = LiveChatSession(parse_target("p88oZ2-0AOk"), http=http)
        info = {"video_id": "p88oZ2-0AOk", "api_key": "K", "client_version": "V", "context": {"client": {"clientName": "WEB"}}}
        from ytlive.youtube import WatchInfo
        session.info = WatchInfo(video_id="p88oZ2-0AOk", title="t", channel="c", channel_id="UC", api_key="K", client_version="V", context={"client": {"clientName": "WEB"}}, continuation="WATCH_TOKEN")
        session.continuation = "WATCH_TOKEN"
        page1 = session.poll()
        self.assertEqual([m.text for m in page1.messages], ["one"])
        self.assertEqual(session.continuation, "LIVE_TOKEN")
        page2 = session.poll()
        self.assertEqual([m.text for m in page2.messages], ["two"])
        self.assertEqual(http.post_calls[1][1]["continuation"], "LIVE_TOKEN")

    def test_send_error_hook(self):
        # check_send_state with no cookie candidates leaves send disabled with a reason
        session = LiveChatSession(parse_target("p88oZ2-0AOk"), cookie_source="/nonexistent/cookies.txt")
        from ytlive.youtube import WatchInfo
        session.info = WatchInfo(video_id="p88oZ2-0AOk", title="t", channel="c", channel_id="UC", api_key="K", client_version="V", context={"client": {"clientName": "WEB"}}, continuation="C")
        state = session.check_send_state()
        self.assertFalse(state.enabled)
        self.assertTrue(state.reason)


class TestCookies(unittest.TestCase):
    def test_netscape_file(self):
        with tempfile.NamedTemporaryFile("w", suffix=".txt", delete=False) as fh:
            fh.write("# Netscape HTTP Cookie File" + chr(10))
            fh.write(".youtube.com" + chr(9) + "TRUE" + chr(9) + "/" + chr(9) + "TRUE" + chr(9) + "0" + chr(9) + "SAPISID" + chr(9) + "S" + chr(10))
            fh.write("#HttpOnly_.youtube.com" + chr(9) + "TRUE" + chr(9) + "/" + chr(9) + "TRUE" + chr(9) + "0" + chr(9) + "SID" + chr(9) + "ID" + chr(10))
            path = fh.name
        try:
            cookies = load_netscape_cookies(path)
            self.assertEqual(len(cookies), 2)
            self.assertTrue(has_youtube_login(cookies))
            self.assertEqual(cookie_header(cookies), "SAPISID=S; SID=ID")
            cands = candidate_cookie_sources(path)
            self.assertEqual(len(cands), 1)
            self.assertEqual(cands[0][0], "file " + path)
        finally:
            os.unlink(path)

    def test_domain_matching(self):
        self.assertTrue(Cookie("a", "b", ".youtube.com").domain_matches("www.youtube.com"))
        self.assertTrue(Cookie("a", "b", ".youtube.com").domain_matches("youtube.com"))
        self.assertFalse(Cookie("a", "b", "youtube.com").domain_matches("www.youtube.com"))
        self.assertFalse(Cookie("a", "b", ".youtube.com").domain_matches("youtube.com.evil.example"))
        self.assertFalse(Cookie("a", "b", ".youtube.com").domain_matches("notyoutube.com"))

    def test_chromium_profile_read(self):
        with tempfile.TemporaryDirectory() as td:
            prof = Path(td)
            db = prof / "Cookies"
            con = sqlite3.connect(str(db))
            con.execute("CREATE TABLE cookies (host_key TEXT, name TEXT, value TEXT, encrypted_value BLOB, path TEXT, is_secure INTEGER, expires_utc INTEGER)")
            blob = bytes.fromhex("763130952468163816c7cc147113d73f083b6aa25bb17159dbfe45297f998fd493251059c9d87497605021d5d7fd09c18feebcdf6dca0b5020fecb580fc9cb94b98feb")
            con.execute("INSERT INTO cookies VALUES (?,?,?,?,?,?,?)", (".youtube.com", "SAPISID", "", blob, "/", 1, 0))
            con.commit()
            con.close()
            key = hashlib.pbkdf2_hmac("sha1", b"peanuts", b"saltysalt", 1, 16)
            cookies = _read_chromium_profile(prof, [key])
            self.assertEqual(len(cookies), 1)
            self.assertEqual(cookies[0].name, "SAPISID")
            self.assertEqual(cookies[0].value, "sapisid-test-value")
            self.assertEqual(youtube_cookies(cookies), {"SAPISID": "sapisid-test-value"})


class TestAuth(unittest.TestCase):
    def test_sapisidhash(self):
        cookies = [
            Cookie(name="SAPISID", value="SAPISID_VALUE", domain=".youtube.com"),
            Cookie(name="SID", value="SID_VALUE", domain=".youtube.com"),
            Cookie(name="SAPISID", value="WRONG_DOMAIN", domain=".google.com"),
        ]
        with mock.patch("ytlive.youtube.time.time", return_value=1700000000):
            headers = auth_headers(cookies, "2.20260101.00.00")
        expected = hashlib.sha1(b"1700000000 SAPISID_VALUE https://www.youtube.com").hexdigest()
        self.assertEqual(headers["Authorization"], "SAPISIDHASH 1700000000_" + expected)
        self.assertEqual(headers["X-Origin"], "https://www.youtube.com")
        self.assertIn("SAPISID=SAPISID_VALUE", headers["Cookie"])
        self.assertNotIn("WRONG_DOMAIN", headers["Cookie"])
        self.assertEqual(headers["X-Youtube-Client-Name"], "1")
        self.assertEqual(headers["X-Youtube-Client-Version"], "2.20260101.00.00")


class TestUiHelpers(unittest.TestCase):
    def test_widths(self):
        self.assertEqual(char_width("a"), 1)
        self.assertEqual(char_width("界"), 2)
        self.assertEqual(char_width("😀"), 2)
        self.assertEqual(char_width(chr(0x0301)), 0)
        self.assertEqual(display_width("abc界"), 5)

    def test_layout_wraps(self):
        lines = layout_runs([("hello world this is a long message", 0)], 12, indent="  ")
        self.assertGreater(len(lines), 1)
        for line in lines:
            self.assertLessEqual(display_width("".join(c for c, _ in line)), 12)
        self.assertEqual("".join(c for c, _ in lines[0]), "hello world")
        self.assertTrue("".join(c for c, _ in lines[1]).startswith("  "))

    def test_layout_newline(self):
        lines = layout_runs([("one" + chr(10) + "two", 0)], 20)
        self.assertEqual(["".join(c for c, _ in l) for l in lines], ["one", "two"])

    def test_format_message(self):
        from ytlive.youtube import ChatMessage
        self.assertEqual(format_message(ChatMessage(id="1", author="@a", text="hi", timestamp=0)).split("] ", 1)[1], "@a: hi")
        self.assertIn("[SUPER CHAT $5.00]", format_message(ChatMessage(id="1", author="@a", text="hi", kind="superchat", amount="$5.00")))
        self.assertIn("* note", format_message(ChatMessage(id="1", author="YouTube", text="note", kind="system")))
        self.assertIn("[MOD]", format_message(ChatMessage(id="1", author="@a", text="hi", badges=["mod"])))

    def test_message_runs_kinds(self):
        colors = ColorScheme(False)
        from ytlive.youtube import ChatMessage
        for kind in ("message", "system", "pinned", "superchat", "supersticker", "membership", "gift"):
            runs = message_runs(ChatMessage(id="1", author="@a", text="hi", kind=kind, amount="$1.00"), colors)
            self.assertTrue(runs)
            self.assertTrue(all(isinstance(t, str) and isinstance(a, int) for t, a in runs))


if __name__ == "__main__":
    unittest.main()
