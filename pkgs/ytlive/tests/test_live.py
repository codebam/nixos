"""Live network checks for ytlive (both backends).

Skipped unless YTLIVE_LIVE_TEST=1 so the normal test run stays offline.
Nothing here posts a chat message: the send checks use an over-long draft so
YouTube rejects it, which verifies auth/params without a public side effect.
"""
import base64
import json
import os
import sys
import time
import unittest
import urllib.parse
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from ytlive.client import LiveChatSession, _extract_error_message, create_session
from ytlive.youtube import parse_target

LIVE = os.environ.get("YTLIVE_LIVE_TEST") == "1"
TARGET = os.environ.get("YTLIVE_TEST_TARGET", "https://www.youtube.com/@SkyNews/live")
TARGET_WITH_OPEN_CHAT = os.environ.get("YTLIVE_TEST_OPEN_TARGET", "https://www.youtube.com/watch?v=Om9qgVfrpr0")


@unittest.skipUnless(LIVE, "set YTLIVE_LIVE_TEST=1 to run live network checks")
class TestLiveYouTube(unittest.TestCase):
    def test_innertube_read_live_chat(self):
        session = LiveChatSession(parse_target(TARGET))
        info = session.connect()
        self.assertTrue(info.title)
        self.assertTrue(info.api_key)
        self.assertTrue(info.continuation)
        page1 = session.poll()
        self.assertTrue(page1.messages or page1.continuation)
        self.assertIsNotNone(page1.continuation)
        page2 = session.poll()
        self.assertIsNotNone(page2.continuation)
        print("innertube target:", info.channel, "-", info.title, "| msgs:", len(page1.messages), "+", len(page2.messages))

    def test_data_api_read_live_chat(self):
        session = create_session(parse_target(TARGET), backend="data")
        info = session.connect()
        self.assertEqual(session.backend_name, "YouTube Data API")
        self.assertTrue(info.title)
        self.assertTrue(session.chat_id)
        page1 = session.poll()
        self.assertTrue(page1.messages or page1.continuation)
        self.assertIsNotNone(page1.continuation)
        time.sleep(min(5.0, page1.timeout_ms / 1000.0))
        page2 = session.poll()
        self.assertIsNotNone(page2.continuation)
        print("data api target:", info.channel, "-", info.title, "| msgs:", len(page1.messages), "+", len(page2.messages))

    def test_data_api_send_path_without_posting(self):
        session = create_session(parse_target(TARGET), backend="data")
        session.connect()
        state = session.check_send_state()
        print("data api send state:", state.enabled, state.authenticated, state.author, state.reason)
        if not state.authenticated:
            self.skipTest("no signed-in OAuth token available: " + state.reason)
        from ytlive.oauth import get_access_token, load_oauth_client

        client = load_oauth_client(session.config, session.client_file)
        token = get_access_token(*client)
        payload = {
            "snippet": {
                "liveChatId": session.chat_id,
                "type": "textMessageEvent",
                "textMessageDetails": {"messageText": "x" * 400},
            }
        }
        url = "https://www.googleapis.com/youtube/v3/liveChat/messages?part=snippet"
        data = json.dumps(payload).encode()
        resp = session.http.request(url, data, {"Authorization": "Bearer " + token, "Content-Type": "application/json"})
        self.assertEqual(resp.status, 400)
        anonymous = session.http.request(url, data, {"Content-Type": "application/json"})
        self.assertEqual(anonymous.status, 401)

    def test_innertube_signed_in_send_path_without_posting(self):
        session = LiveChatSession(parse_target(TARGET), cookie_source="auto")
        session.connect()
        state = session.check_send_state()
        print("innertube send state:", state.enabled, state.authenticated, state.reason, state.author)
        if not state.authenticated:
            self.skipTest("no signed-in YouTube browser session available: " + state.reason)
        if not state.enabled:
            self.assertTrue(state.reason)
            return
        cookies = session.cookies
        payload = {
            "context": session.info.context,
            "params": state.params,
            "richMessage": {"textSegments": [{"text": "x" * 400}]},
            "clientMessageId": base64.urlsafe_b64encode(os.urandom(16)).decode("ascii").rstrip("="),
        }
        url = "https://www.youtube.com/youtubei/v1/live_chat/send_message?key=" + urllib.parse.quote(session.info.api_key) + "&prettyPrint=false"
        resp = session.http.post_json(url, payload, cookies=cookies, client_version=session.info.client_version)
        self.assertEqual(resp.status, 200)
        data = json.loads(resp.text)
        self.assertIn("too long", _extract_error_message(data).lower())
        anonymous = session.http.post_json(url, payload, cookies=None, client_version=session.info.client_version)
        self.assertEqual(anonymous.status, 401)


if __name__ == "__main__":
    unittest.main()
