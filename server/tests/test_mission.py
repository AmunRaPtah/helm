"""Mission pipeline checks. Run: python3 -m unittest discover -s server/tests"""
import datetime as dt
import os
import sys
import unittest

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "mission"))
import career  # noqa: E402
import graph  # noqa: E402
import tracks  # noqa: E402
import vet  # noqa: E402
from common import DAY, NOW, TODAY  # noqa: E402

BATCH = [{"id": "a", "sig": "s", "title": "Example grant"}]


def day(n):
    return (TODAY + dt.timedelta(days=n)).isoformat()


def answer(**kw):
    return {"id": "a", "verdict": "keep", "reason": "Open", "action": "Apply", "effort_minutes": 30, "due": day(9),
            "importance": "high", "sources": ["https://example.org/call"], "open_to": [], "requirements": "", **kw}


class Vetting(unittest.TestCase):
    def test_personal_details_never_leave(self):
        s = vet.scrub("Mail ada@example.org or +49 170 1234567, https://x.org/login?u=1 see /root/secret/a.md")
        for bad in ("ada@", "1234567", "login", "/root"):
            self.assertNotIn(bad, s)
        self.assertEqual(vet.safe_url("https://x.org/reset?token=1"), "")
        self.assertEqual(vet.safe_url("https://x.org/apply?ref=ada", "task"), "https://x.org/apply")

    def test_subject_drops_the_users_notes(self):
        self.assertEqual(vet.subject("Finish Example signup (10+ applications waiting)"), "Example signup")
        self.assertEqual(vet.subject("Example Uni, entry allowed (portal draft 192003 saved 23 Dec, not"), "Example Uni, entry allowed")
        self.assertEqual(vet.subject("Pitchfest 2027 for MyStartup", ["MyStartup"]), "Pitchfest 2027 for")
        self.assertEqual(vet.safe_url("https://w.example.com/dashboard/job/97217", "task"), "https://w.example.com")
        self.assertEqual(vet.head("Apply: Example Brain Summer Program 2027"), vet.head("Example Brain Summer Program 2027 in Japan"))

    def test_keep_needs_a_source(self):
        self.assertEqual(vet.accept(BATCH, [answer(sources=[])])["a"]["verdict"], "hold")
        self.assertEqual(vet.accept(BATCH, [answer(sources=["javascript:x"])])["a"]["verdict"], "hold")
        self.assertEqual(vet.accept(BATCH, [answer()])["a"]["verdict"], "keep")

    def test_closed_is_dropped_and_strangers_ignored(self):
        self.assertEqual(vet.accept(BATCH, [answer(due=day(-1))])["a"]["verdict"], "drop")
        self.assertEqual(vet.accept(BATCH, [answer(id="zz"), "junk"]), {})

    def test_eligibility(self):
        places = ["Nigeria", "Africa", "EU"]
        self.assertTrue(vet.eligible([], places))
        self.assertTrue(vet.eligible(["West Africa"], places))
        self.assertTrue(vet.eligible(["Any country"], places))
        self.assertTrue(vet.eligible(["EU member states"], places))
        self.assertFalse(vet.eligible(["Germany"], places))
        self.assertFalse(vet.eligible(["Réunion", "Euston"], places))

    def test_first_gate(self):
        base = {"title": "Example fellowship", "org": "", "due": None, "kind": "task", "at": 0}
        data = {"_sent": {vet.norm("Sent already prize")}}
        seen = set()
        self.assertIsNone(vet.first_gate(dict(base), data, {}, seen))
        self.assertEqual(vet.first_gate(dict(base), data, {}, seen)[0], "duplicate")
        self.assertEqual(vet.first_gate({**base, "due": day(-2)}, data, {}, set())[0], "stale")
        self.assertEqual(vet.first_gate({**base, "title": "Sent already prize"}, data, {}, set())[0], "drop")
        self.assertEqual(vet.first_gate(dict(base), data, {"fellowship": "no"}, set()), ("drop", "no"))
        old = {**base, "kind": "work", "at": NOW - 40 * DAY}
        self.assertEqual(vet.first_gate(old, data, {}, set())[0], "stale")


class Status(unittest.TestCase):
    def st(self, idle, due=None, needs=(), done=False, **t):
        return tracks.status_of(t, NOW - idle * DAY - 60 if idle is not None else 0, due, "", list(needs), done)[0]

    def test_rules(self):
        self.assertEqual(self.st(1), "moving")
        self.assertEqual(self.st(1, day(-30)), "moving")
        self.assertEqual(self.st(10, day(-30)), "drifting")
        self.assertEqual(self.st(10), "steady")
        self.assertEqual(self.st(60), "quiet")
        self.assertEqual(self.st(None), "quiet")
        self.assertEqual(self.st(1, needs=[("sign", None, 0)]), "waiting")
        self.assertEqual(self.st(60, parked="on purpose"), "paused")


class Ladder(unittest.TestCase):
    def test_dates(self):
        y = TODAY.year
        text = ("Week 1 starts Mon %d-12-14\n## Days: Mon 28 Dec - Sun 3 Jan\n- [ ] Fri 11 Dec 10:00. Print it\n"
                "- [ ] Tue 29: send it\n- [x] Sat 2 Jan: done it - see file\n- [ ] Sat 2: choose. His call.\n") % y
        s = career.ladder(text)["steps"]
        self.assertEqual([x["text"] for x in s][:3], ["Print it", "send it", "done it"])
        self.assertEqual(s[1]["due"], "%d-12-29" % y)
        self.assertEqual(s[3]["due"], "%d-01-02" % (y + 1))
        self.assertTrue(s[3]["decision"])


class Graph(unittest.TestCase):
    def test_suggestions_need_two_shared_neighbours(self):
        nodes = [{"id": i, "label": i, "type": "track"} for i in "ab"] + \
                [{"id": i, "label": i, "type": "note"} for i in "xy"]
        e = [{"a": "a", "b": "x"}, {"a": "b", "b": "x"}]
        self.assertEqual(graph.suggest(nodes, e), [])
        e += [{"a": "a", "b": "y"}, {"a": "b", "b": "y"}]
        self.assertEqual((graph.suggest(nodes, e)[0]["a"], graph.suggest(nodes, e)[0]["b"]), ("a", "b"))


if __name__ == "__main__":
    unittest.main()
