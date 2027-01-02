"""Unit tests for the YouTube Data API backend and OAuth helpers (offline)."""
import base64
import hashlib
import json
import os
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from ytlive.client import LiveChatSession, create_session
from ytlive.dataapi import (
    DataApiSession,
    _api_error_from_body,
    parse_data_api_item,
    parse_data_api_response,
)
from ytlive.oauth import (
    YOUTUBE_SCOPE,
    OAuthError,
    build_auth_url,
    get_access_token,
    load_oauth_client,
    parse_client_secret,
    pkce_pair,
    resolve_api_key,
    save_token,
    token_is_valid,
)
from ytlive.youtube import (
    HttpResponse,
    NotLiveError,
    SendError,
    TargetError,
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
        return HttpResponse(200, "{}", url)

    def post_json(self, url, payload, cookies=None, client_version=None):
        self.post_calls.append((url, payload, cookies, client_version))
        if self.post_responses:
            return self.post_responses.pop(0)
        return HttpResponse(200, "{}", url)

    def request(self, url, data=None, headers=None, cookies=None, client_version=None):
        if data is None:
            return self.get(url)
        self.post_calls.append((url, data, headers, client_version))
        if self.post_responses:
            return self.post_responses.pop(0)
        return HttpResponse(200, "{}", url)


def json_resp(data, status=200):
    return HttpResponse(status, json.dumps(data), "u")


class TestOAuthHelpers(unittest.TestCase):
    def test_pkce(self):
        verifier, challenge = pkce_pair()
        self.assertEqual(len(verifier), 43)
        expected = base64.urlsafe_b64encode(hashlib.sha256(verifier.encode()).digest()).decode().rstrip("=")
        self.assertEqual(challenge, expected)

    def test_build_auth_url(self):
        url = build_auth_url("cid.apps.googleusercontent.com", "http://127.0.0.1:1234", "st", "ch")
        self.assertTrue(url.startswith("https://accounts.google.com/o/oauth2/v2/auth?"))
        self.assertIn("client_id=cid.apps.googleusercontent.com", url)
        self.assertIn("redirect_uri=http%3A%2F%2F127.0.0.1%3A1234", url)
        self.assertIn("response_type=code", url)
        self.assertIn("access_type=offline", url)
        self.assertIn("code_challenge_method=S256", url)
        self.assertIn("scope=https%3A%2F%2Fwww.googleapis.com%2Fauth%2Fyoutube.force-ssl", url)

    def test_parse_client_secret_shapes(self):
        installed = {"installed": {"client_id": "a", "client_secret": "b"}}
        web = {"web": {"client_id": "c", "client_secret": "d"}}
        flat = {"client_id": "e", "client_secret": "f"}
        self.assertEqual(parse_client_secret(installed), ("a", "b"))
        self.assertEqual(parse_client_secret(web), ("c", "d"))
        self.assertEqual(parse_client_secret(flat), ("e", "f"))
        with self.assertRaises(OAuthError):
            parse_client_secret({})

    def test_load_oauth_client_precedence(self):
        cfg = {"oauth_client": {"client_id": "cfg-id", "client_secret": "cfg-secret"}}
        with mock.patch.dict(os.environ, {}, clear=False):
            os.environ.pop("YTLIVE_CLIENT_ID", None)
            os.environ.pop("YTLIVE_CLIENT_SECRET", None)
            self.assertEqual(load_oauth_client(cfg), ("cfg-id", "cfg-secret"))
        with mock.patch.dict(os.environ, {"YTLIVE_CLIENT_ID": "env-id", "YTLIVE_CLIENT_SECRET": "env-secret"}):
            self.assertEqual(load_oauth_client(cfg), ("env-id", "env-secret"))
        with tempfile.NamedTemporaryFile("w", suffix=".json", delete=False) as fh:
            json.dump({"installed": {"client_id": "file-id", "client_secret": "file-secret"}}, fh)
            path = fh.name
        try:
            self.assertEqual(load_oauth_client(cfg, path), ("file-id", "file-secret"))
        finally:
            os.unlink(path)

    def test_resolve_api_key(self):
        cfg = {"api_key": "cfg-key"}
        with mock.patch.dict(os.environ, {}, clear=True):
            self.assertEqual(resolve_api_key(None, cfg), "cfg-key")
            self.assertEqual(resolve_api_key("cli-key", cfg), "cli-key")
        with mock.patch.dict(os.environ, {"YTLIVE_API_KEY": "env-key"}):
            self.assertEqual(resolve_api_key(None, cfg), "env-key")
        with mock.patch.dict(os.environ, {"YOUTUBE_API_KEY": "env-key2"}):
            self.assertEqual(resolve_api_key(None, cfg), "env-key2")

    def test_token_file_and_refresh(self):
        with tempfile.TemporaryDirectory() as td:
            path = Path(td) / "token.json"
            with mock.patch.dict(os.environ, {"YTLIVE_TOKEN_FILE": str(path)}):
                save_token({"access_token": "old", "refresh_token": "r", "expires_at": time.time() - 10})
                self.assertEqual(path.stat().st_mode & 0o777, 0o600)
                self.assertFalse(token_is_valid(json.loads(path.read_text())))
                with mock.patch("ytlive.oauth.refresh_access_token", return_value={"access_token": "new", "expires_in": 3600}):
                    self.assertEqual(get_access_token("cid", "secret"), "new")
                saved = json.loads(path.read_text())
                self.assertEqual(saved["access_token"], "new")
                self.assertEqual(saved["refresh_token"], "r")
                self.assertTrue(token_is_valid(saved))
            with mock.patch.dict(os.environ, {"YTLIVE_TOKEN_FILE": str(Path(td) / "missing.json")}):
                self.assertIsNone(get_access_token("cid", "secret"))


class TestDataApiParsing(unittest.TestCase):
    def test_text_message(self):
        item = {
            "id": "m1",
            "snippet": {"type": "textMessageEvent", "publishedAt": "2027-01-02T04:00:00Z", "displayMessage": "hello", "textMessageDetails": {"messageText": "hello"}},
            "authorDetails": {"displayName": "@alice", "isChatModerator": True, "isChatSponsor": True},
        }
        msg = parse_data_api_item(item)
        self.assertEqual(msg.id, "m1")
        self.assertEqual(msg.author, "@alice")
        self.assertEqual(msg.text, "hello")
        self.assertEqual(msg.kind, "message")
        self.assertEqual(msg.badges, ["mod", "member"])
        self.assertGreater(msg.timestamp, 0)

    def test_superchat_and_sticker(self):
        sc = {
            "id": "m2",
            "snippet": {"type": "superChatEvent", "superChatDetails": {"amountDisplayString": "$5.00", "userComment": "nice"}},
            "authorDetails": {"displayName": "@bob"},
        }
        msg = parse_data_api_item(sc)
        self.assertEqual((msg.kind, msg.amount, msg.text), ("superchat", "$5.00", "nice"))
        ss = {
            "id": "m3",
            "snippet": {"type": "superStickerEvent", "superStickerDetails": {"amountDisplayString": "$2.00"}},
            "authorDetails": {"displayName": "@carol"},
        }
        msg = parse_data_api_item(ss)
        self.assertEqual((msg.kind, msg.amount, msg.text), ("supersticker", "$2.00", "[Super Sticker]"))

    def test_other_types(self):
        base = {"authorDetails": {"displayName": "@x"}}
        cases = {
            "newSponsorEvent": "membership",
            "memberMilestoneChatEvent": "membership",
            "membershipGiftingEvent": "gift",
            "sponsorOnlyModeStartedEvent": "system",
            "chatEndedEvent": "system",
        }
        for mtype, kind in cases.items():
            item = dict(base, id="i-" + mtype, snippet={"type": mtype, "displayMessage": "msg " + mtype})
            msg = parse_data_api_item(item)
            self.assertEqual(msg.kind, kind, mtype)
            self.assertEqual(msg.text, "msg " + mtype)
        self.assertIsNone(parse_data_api_item({"id": "m", "snippet": {"type": "unknownEvent"}, "authorDetails": base["authorDetails"]}))

    def test_response_deletions_and_paging(self):
        data = {
            "pollingIntervalMillis": 4321,
            "nextPageToken": "NEXTTOKEN",
            "items": [
                {"id": "m1", "snippet": {"type": "textMessageEvent", "textMessageDetails": {"messageText": "hi"}}, "authorDetails": {"displayName": "@a"}},
                {"id": "m2", "snippet": {"type": "messageDeletedEvent", "messageDeletedDetails": {"deletedMessageId": "m1"}}},
                {"id": "m3", "snippet": {"type": "tombstone"}},
            ],
        }
        page = parse_data_api_response(data)
        self.assertEqual([m.id for m in page.messages], ["m1"])
        self.assertEqual(page.deleted_ids, ["m1"])
        self.assertEqual(page.timeout_ms, 4321)
        self.assertEqual(page.continuation, "NEXTTOKEN")

    def test_error_messages(self):
        def body(reason, message="msg"):
            return json.dumps({"error": {"code": 403, "message": message, "errors": [{"reason": reason}]}})
        self.assertIn("quota exceeded", _api_error_from_body(403, body("quotaExceeded")).lower())
        self.assertIn("invalid", _api_error_from_body(403, body("keyInvalid")).lower())
        self.assertEqual(_api_error_from_body(403, body("liveChatEnded")), "The live chat has ended.")
        self.assertIn("too quickly", _api_error_from_body(429, body("rateLimitExceeded")))
        self.assertEqual(_api_error_from_body(500, body("backendError", "boom")), "boom")
        self.assertIn("HTTP 500", _api_error_from_body(500, "not json"))


class TestDataApiSession(unittest.TestCase):
    WATCH_DATA = {
        "items": [
            {
                "id": "p88oZ2-0AOk",
                "snippet": {"title": "Test Stream", "channelTitle": "Test Channel", "channelId": "UCchan"},
                "liveStreamingDetails": {"activeLiveChatId": "CHATID123", "concurrentViewers": "42"},
            }
        ]
    }

    def test_connect_by_video_id(self):
        http = FakeHttp([json_resp(self.WATCH_DATA)])
        s = DataApiSession(parse_target("p88oZ2-0AOk"), http=http, api_key="KEY")
        info = s.connect()
        self.assertEqual(s.backend_name, "YouTube Data API")
        self.assertEqual(s.video_id, "p88oZ2-0AOk")
        self.assertEqual(s.chat_id, "CHATID123")
        self.assertEqual(info.title, "Test Stream")
        self.assertEqual(info.channel, "Test Channel")
        self.assertEqual(info.channel_id, "UCchan")
        self.assertIn("key=KEY", http.get_calls[0][0])
        self.assertIn("videos", http.get_calls[0][0])

    def test_connect_by_handle_uses_search(self):
        http = FakeHttp([
            json_resp({"items": [{"id": "UCchan"}]}),
            json_resp({"items": [{"id": {"videoId": "p88oZ2-0AOk"}}]}),
            json_resp(self.WATCH_DATA),
        ])
        s = DataApiSession(parse_target("https://www.youtube.com/@Someone/live"), http=http, api_key="KEY")
        info = s.connect()
        self.assertEqual(info.video_id, "p88oZ2-0AOk")
        self.assertIn("forHandle=%40Someone", http.get_calls[0][0])
        self.assertIn("search", http.get_calls[1][0])
        self.assertIn("eventType=live", http.get_calls[1][0])

    def test_connect_handle_unknown(self):
        http = FakeHttp([json_resp({"items": []})])
        s = DataApiSession(parse_target("@nobody"), http=http, api_key="KEY")
        with self.assertRaises(TargetError):
            s.connect()

    def test_connect_handle_not_live(self):
        http = FakeHttp([
            json_resp({"items": [{"id": "UCchan"}]}),
            json_resp({"items": []}),
        ])
        s = DataApiSession(parse_target("@someone"), http=http, api_key="KEY")
        with self.assertRaises(NotLiveError):
            s.connect()

    def test_connect_no_chat_id(self):
        data = {"items": [{"id": "p88oZ2-0AOk", "snippet": {"title": "t"}, "liveStreamingDetails": {"actualEndTime": "2027-01-01T00:00:00Z"}}]}
        s = DataApiSession(parse_target("p88oZ2-0AOk"), http=FakeHttp([json_resp(data)]), api_key="KEY")
        with self.assertRaises(NotLiveError):
            s.connect()

    def test_connect_not_a_stream(self):
        data = {"items": [{"id": "p88oZ2-0AOk", "snippet": {"title": "v"}}]}
        s = DataApiSession(parse_target("p88oZ2-0AOk"), http=FakeHttp([json_resp(data)]), api_key="KEY")
        with self.assertRaises(NotLiveError):
            s.connect()

    def test_poll_paging_and_dedupe(self):
        responses = [
            json_resp({"pollingIntervalMillis": 3000, "nextPageToken": "P2", "items": [
                {"id": "m1", "snippet": {"type": "textMessageEvent", "textMessageDetails": {"messageText": "one"}}, "authorDetails": {"displayName": "@a"}},
            ]}),
            json_resp({"pollingIntervalMillis": 3000, "nextPageToken": "P3", "items": [
                {"id": "m1", "snippet": {"type": "textMessageEvent", "textMessageDetails": {"messageText": "one"}}, "authorDetails": {"displayName": "@a"}},
                {"id": "m2", "snippet": {"type": "textMessageEvent", "textMessageDetails": {"messageText": "two"}}, "authorDetails": {"displayName": "@b"}},
            ]}),
        ]
        http = FakeHttp([json_resp(self.WATCH_DATA)] + responses)
        s = DataApiSession(parse_target("p88oZ2-0AOk"), http=http, api_key="KEY")
        s.connect()
        p1 = s.poll()
        self.assertEqual([m.text for m in p1.messages], ["one"])
        self.assertEqual(s.continuation, "P2")
        self.assertEqual(p1.timeout_ms, 3000)
        self.assertNotIn("pageToken", http.get_calls[1][0])
        p2 = s.poll()
        self.assertEqual([m.text for m in p2.messages], ["two"])
        self.assertIn("pageToken=P2", http.get_calls[2][0])
        self.assertEqual(p2.continuation, "P3")

    def test_poll_interval_override(self):
        http = FakeHttp([json_resp(self.WATCH_DATA), json_resp({"pollingIntervalMillis": 2000, "nextPageToken": "P", "items": []})])
        s = DataApiSession(parse_target("p88oZ2-0AOk"), http=http, api_key="KEY", poll_interval=12.5)
        s.connect()
        page = s.poll()
        self.assertEqual(page.timeout_ms, 12500)

    def test_read_only_without_token(self):
        http = FakeHttp([json_resp(self.WATCH_DATA)])
        s = DataApiSession(parse_target("p88oZ2-0AOk"), http=http, api_key="KEY", config={"oauth_client": {"client_id": "cid", "client_secret": "s"}})
        s.connect()
        with mock.patch.dict(os.environ, {"YTLIVE_TOKEN_FILE": "/nonexistent/token.json"}):
            state = s.check_send_state()
        self.assertFalse(state.enabled)
        self.assertIn("--login", state.reason)

    def test_send_state_and_send(self):
        cfg = {"oauth_client": {"client_id": "cid", "client_secret": "sec"}}
        http = FakeHttp(
            get_responses=[
                json_resp(self.WATCH_DATA),
                json_resp({"items": [{"snippet": {"title": "codebam"}}]}),
            ],
            post_responses=[json_resp({"id": "sent1"})],
        )
        s = DataApiSession(parse_target("p88oZ2-0AOk"), http=http, api_key="KEY", config=cfg)
        s.connect()
        with mock.patch.dict(os.environ, {"YTLIVE_TOKEN_FILE": "/nonexistent/token.json"}), \
             mock.patch("ytlive.dataapi.get_access_token", return_value="TOKEN"):
            state = s.check_send_state()
            self.assertTrue(state.enabled)
            self.assertTrue(state.authenticated)
            self.assertEqual(state.author, "codebam")
            result = s.send("hello world")
            self.assertEqual(result["id"], "sent1")
        url, data, headers, _ = http.post_calls[0]
        self.assertIn("liveChat/messages?part=snippet", url)
        payload = json.loads(data.decode())
        self.assertEqual(payload["snippet"]["liveChatId"], "CHATID123")
        self.assertEqual(payload["snippet"]["type"], "textMessageEvent")
        self.assertEqual(payload["snippet"]["textMessageDetails"]["messageText"], "hello world")
        self.assertEqual(headers["Authorization"], "Bearer TOKEN")

    def test_send_error(self):
        cfg = {"oauth_client": {"client_id": "cid", "client_secret": "sec"}}
        err = json_resp({"error": {"code": 403, "message": "The message could not be created because of insufficient permissions.", "errors": [{"reason": "forbidden"}]}}, 403)
        http = FakeHttp(
            get_responses=[json_resp(self.WATCH_DATA), json_resp({"items": []})],
            post_responses=[err],
        )
        s = DataApiSession(parse_target("p88oZ2-0AOk"), http=http, api_key="KEY", config=cfg)
        s.connect()
        with mock.patch.dict(os.environ, {"YTLIVE_TOKEN_FILE": "/nonexistent/token.json"}), \
             mock.patch("ytlive.dataapi.get_access_token", return_value="TOKEN"):
            with self.assertRaises(SendError) as cm:
                s.send("hello")
        self.assertIn("insufficient permissions", str(cm.exception))

    def test_create_session_backend_selection(self):
        cfg = {"api_key": "KEY"}
        self.assertIsInstance(create_session(parse_target("p88oZ2-0AOk"), config=cfg), DataApiSession)
        self.assertIsInstance(create_session(parse_target("p88oZ2-0AOk"), config={}), LiveChatSession)
        self.assertIsInstance(create_session(parse_target("p88oZ2-0AOk"), backend="innertube", config=cfg), LiveChatSession)
        self.assertEqual(LiveChatSession.backend_name, "InnerTube")
        with self.assertRaises(TargetError):
            create_session(parse_target("p88oZ2-0AOk"), backend="data", config={})


if __name__ == "__main__":
    unittest.main()
