"""Serving rules: the user's choices over a built data.json."""
import datetime as dt
import json
import os
import pathlib
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
from helmd import mission  # noqa: E402

A, B, C = "a" * 10, "b" * 10, "c" * 10


def day(n):
    return (dt.date.today() + dt.timedelta(days=n)).isoformat()


class Serving(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        d = pathlib.Path(self.tmp.name)
        mission.MISSION_DIR, mission.DATA = d, d / "data.json"
        mission.STATE, mission.LINKS = d / "state.json", d / "links.json"
        mission._cache.update(mtime=None, data=None)
        mission.building = lambda: False
        mission.DATA.write_text(json.dumps({
            "generated": 1, "projects": [{"id": "t", "category": "Research", "status": "moving"}],
            "attention": [{"id": A, "title": "one", "priority": "high", "due": day(2)},
                          {"id": "d" * 10, "title": "past", "priority": "high", "due": day(-1)}],
            "held": [{"id": B, "title": "two", "verdict": "hold", "reason": "r"},
                     {"id": C, "title": "three", "verdict": "stale", "due": day(-3)}],
            "graph": {"nodes": [{"id": "x"}, {"id": "y"}, {"id": "z"}], "edges": [{"a": "x", "b": "y", "why": "w"}],
                      "suggested": [{"a": "x", "b": "z", "why": "s"}, {"a": "y", "b": "z", "why": "s"}]}}))

    def tearDown(self):
        self.tmp.cleanup()

    def ids(self):
        return [a["id"] for a in mission.summary()["attention"]]

    def test_keep_and_back(self):
        self.assertEqual((self.ids(), mission.summary()["held"]), ([A], 2))
        mission.act(B, "keep")
        mission.act(C, "keep")
        self.assertEqual(self.ids(), [A, C, B])
        self.assertEqual(mission.summary()["held"], 0)
        mission.act(C, "unkeep")
        self.assertEqual(self.ids(), [A, B])

    def test_dismiss_snooze_restore(self):
        mission.act(A, "dismiss")
        self.assertEqual((self.ids(), mission.summary()["attention_hidden"]), ([], 1))
        mission.act(A, "restore")
        mission.act(A, "snooze", 3)
        self.assertEqual(self.ids(), [])
        mission.act(A, "restore-all")
        self.assertEqual(self.ids(), [A])
        self.assertFalse(mission.act("../x", "dismiss")["ok"])
        self.assertFalse(mission.act(A, "explode")["ok"])

    def test_links(self):
        self.assertFalse(mission.link("x", "nope")["ok"])
        self.assertFalse(mission.link("x", "x")["ok"])
        i = mission.link("z", "x", " why  not ")["id"]
        mission.link("y", "z", reject=True)
        g = mission.graph()
        self.assertEqual([e["why"] for e in g["edges"] if e.get("mine")], ["why not"])
        self.assertEqual(g["suggested"], [])
        self.assertTrue(mission.unlink(i)["ok"])
        self.assertFalse(mission.unlink(i)["ok"])
        self.assertEqual(len(mission.graph()["suggested"]), 1)

    def test_damaged_file_is_never_overwritten(self):
        mission.LINKS.write_text("{broken")
        mission.STATE.write_text("{broken")
        self.assertFalse(mission.link("x", "z")["ok"])
        self.assertFalse(mission.act(A, "dismiss")["ok"])
        self.assertEqual(mission.LINKS.read_text(), "{broken")
        self.assertEqual(len(mission.graph()["edges"]), 1)

    def test_wrong_shapes_count_as_damage(self):
        for f, bad in ((mission.STATE, '{"dismissed": []}'), (mission.STATE, '{"snoozed": {"a": 5}}'),
                       (mission.LINKS, '{"links": ["x"]}'), (mission.LINKS, '{"links": [{"id": "1"}]}')):
            f.write_text(bad)
            s = mission.summary()
            self.assertEqual((len(s["attention"]), f.stem in s["errors"], s["counts"]["live"]), (1, True, 0))
            self.assertEqual(len(mission.graph()["edges"]), 1)
            done = mission.act(A, "dismiss") if f == mission.STATE else mission.link("x", "z")
            self.assertFalse(done["ok"])
            self.assertEqual(f.read_text(), bad)
            f.unlink()


if __name__ == "__main__":
    unittest.main()
