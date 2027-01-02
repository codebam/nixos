"""Live network checks for ytlive.

Skipped unless YTLIVE_LIVE_TEST=1 so the normal test run stays offline.
Nothing here posts a chat message: the send check uses an over-long draft so
YouTube rejects it and we can verify auth/params without side effects.
"""
import base64
import json
import os
import sys
import unittest
import urllib.parse
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from ytlive.client import LiveChatSession, _extract_error_message
from ytlive.youtube import parse_target

LIVE = os.environ.get("YTLIVE_LIVE_TEST") == "1"
TARGET = os.environ.get("YTLIVE_TEST_TARGET", "https://www.youtube.com/@SkyNews/live")


@unittest.skipUnless(LIVE, "set YTLIVE_LIVE_TEST=1 to run live network checks")
class TestLiveYouTube(unittest.TestCase):
    def test_read_live_chat(self):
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
        print("live target:", info.channel, "-", info.title, "| msgs:", len(page1.messages), "+ ", len(page2.messages))

    def test_signed_in_send_path_without_posting(self):
        session = LiveChatSession(parse_target(TARGET), cookie_source="auto")
        session.connect()
        state = session.check_send_state()
        print("send state:", state.enabled, state.authenticated, state.reason, state.author)
        if not state.authenticated:
            self.skipTest("no signed-in YouTube browser session available: " + state.reason)
        if not state.enabled:
            # Authenticated but the stream restricts participation (e.g. subscribers-only).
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
