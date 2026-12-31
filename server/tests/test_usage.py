"""Usage windows: newest source wins, and an expired window reads as 0."""
import json
import os
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

os.environ.setdefault("HELM_HOME", tempfile.mkdtemp(prefix="helm-test-"))
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from helmd import catalog  # noqa: E402


class UsageTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dir = Path(tmp.name)
        self.now = int(time.time())
        for p in (mock.patch.object(catalog, "_usage_path", lambda h: self.dir / f"{h}.json"),
                  mock.patch.object(catalog, "STATUSLINE_CACHE", self.dir / "line.json"),
                  mock.patch.object(catalog, "_background", lambda *a: None)):
            p.start()
            self.addCleanup(p.stop)

    def chat(self, harness, week, resets, age):
        (self.dir / f"{harness}.json").write_text(json.dumps({
            "windows": [{"id": "week", "name": "Weekly", "used": week, "resets_at": resets},
                        {"id": "session", "name": "5-hour", "used": 0.5, "resets_at": resets}],
            "note": None, "updated": self.now - age}))

    def line(self, week, session, resets, age):
        (self.dir / "line.json").write_text(json.dumps({"ts": self.now - age, "rate_limits": {
            "five_hour": {"used_percentage": session, "resets_at": self.now + 3600},
            "seven_day": {"used_percentage": week, "resets_at": resets}}}))

    def used(self, harness):
        return {w["id"]: w["used"] for w in catalog.usage()[harness]["windows"]}

    def test_statusline_replaces_last_weeks_numbers_on_the_same_account(self):
        old = self.now - 1000
        self.chat("claude", 0.96, old, 90000)
        self.chat("pc", 0.63, old, 200000)
        self.line(12, 34, old + catalog.WEEK, 5)
        self.assertEqual(self.used("claude"), {"week": 0.12, "session": 0.34})
        self.assertEqual(self.used("pc"), {"week": 0.12, "session": 0.34})

    def test_newer_chat_beats_the_statusline_and_other_accounts_stay_apart(self):
        self.chat("claude", 0.4, self.now + 5000, 5)
        self.chat("pc", 0.7, self.now + 90000, 5)
        self.line(12, 34, self.now + 5000, 600)
        self.assertEqual(self.used("claude")["week"], 0.4)
        self.assertEqual(self.used("pc")["week"], 0.7)

    def test_expired_window_reads_zero_without_a_statusline(self):
        self.chat("claude", 0.96, self.now - 10, 90000)
        self.assertEqual(self.used("claude"), {"week": 0.0, "session": 0.0})


if __name__ == "__main__":
    unittest.main()
