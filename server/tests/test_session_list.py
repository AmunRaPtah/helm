"""GET /sessions: concurrent calls share builds and never see stale data.

    python3 -m unittest server.tests.test_session_list   (or run this file)
"""
import json
import os
import sys
import tempfile
import threading
import time
import unittest
from pathlib import Path
from unittest import mock

SERVER = Path(__file__).resolve().parents[1]
os.environ.setdefault("HELM_HOME", tempfile.mkdtemp(prefix="helm-test-"))
sys.path.insert(0, str(SERVER))
from helmd import config, main, sessionio  # noqa: E402

assert str(config.HELM_HOME) == os.environ["HELM_HOME"], "would touch real chats"


class SessionList(unittest.TestCase):
    def setUp(self):
        for p in (mock.patch.object(main, "check_auth", lambda a: None),
                  mock.patch.object(main, "tmux_live_runners", lambda: None)):
            p.start()
            self.addCleanup(p.stop)

    def make(self, sid, **kw):
        config.session_dir(sid).mkdir(parents=True, exist_ok=True)
        sessionio.write_meta(sid, {"id": sid, "title": "a", "harness": "claude", "cwd": "/root",
                                   "active_model": "claude-opus-5-6", "state": "exited",
                                   "updated": 1, "last_seq": 0, **kw})
        config.events_path(sid).touch()

    def titles(self):
        return {m["id"]: m["title"] for m in json.loads(main.list_sessions(None).body)}

    def test_storm_shares_builds(self):
        calls = []

        def slow():
            calls.append(1)
            time.sleep(0.3)
            return []
        with mock.patch.object(main, "_build_session_list", slow):
            ts = [threading.Thread(target=main.list_sessions, args=(None,)) for _ in range(30)]
            [t.start() for t in ts]
            [t.join() for t in ts]
        self.assertLess(len(calls), 6)

    def test_failed_build_does_not_wedge(self):
        with mock.patch.object(main, "_build_session_list", side_effect=RuntimeError):
            with self.assertRaises(RuntimeError):
                main.list_sessions(None)
        main.list_sessions(None)

    def test_edits_show_at_once(self):
        self.make("fresh1")
        self.assertEqual(self.titles()["fresh1"], "a")
        time.sleep(0.6)
        self.titles()  # now cached
        self.assertIn("fresh1", sessionio._meta_cache)
        for t in "bcdef":  # same size, back to back
            sessionio.update_meta("fresh1", title=t)
            self.assertEqual(self.titles()["fresh1"], t)

    def test_deleted_chat_disappears(self):
        self.make("gone1")
        self.assertIn("gone1", self.titles())
        config.meta_path("gone1").unlink()
        self.assertNotIn("gone1", self.titles())


if __name__ == "__main__":
    unittest.main()
