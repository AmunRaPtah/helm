"""Today's plan, hand-offs to an agent, search and the calendar feed."""
import datetime as dt
import json
import os
import pathlib
import sys
import tempfile
import time
import unittest
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, ".."))
sys.path.insert(0, os.path.join(HERE, "..", "mission"))
from helmd import mission, mission_plan  # noqa: E402
import workstate  # noqa: E402


def day(n):
    return (dt.date.today() + dt.timedelta(days=n)).isoformat()


def i(n):
    return ("%x" % n) * 10


ROWS = [
    {"id": i(1), "kind": "opps500", "stage": "needs", "title": "Fellowship one", "due": day(0), "priority": "high",
     "body": "Record a 1-minute Loom, then submit", "effort": 30, "ref": "op-1", "url": "https://example.org/a"},
    {"id": i(2), "kind": "grants", "stage": "needs", "title": "Open grant", "due": day(1), "priority": "high", "body": "",
     "ref": "g-2"},
    {"id": i(3), "kind": "checklist", "stage": "todo", "title": "Masters programme", "due": day(5), "priority": "medium",
     "body": "", "effort": 120},
    {"id": i(4), "kind": "task", "stage": "", "title": "Finish onboarding", "due": None, "priority": "medium",
     "body": "Sign in and add payment details"},
    {"id": i(5), "kind": "work", "stage": "", "title": "Track: approve the pilot note", "due": None, "priority": "medium",
     "body": "approve the pilot note", "track": "t", "list": "pilot-list", "asked": 5, "project": "projects"},
    {"id": i(6), "kind": "opps500", "stage": "needs", "title": "Far away", "due": day(30), "priority": "low",
     "body": "Write the answers yourself"},
]
DATA = {
    "generated": int(time.time()), "attention": ROWS, "held": [],
    "projects": [{"id": "t", "name": "Example track", "category": "Research", "status": "moving", "paths": [],
                  "next": "Seal the plan", "due": day(3), "field": "Pharmacology", "desc": "", "aliases": [],
                  "recent": [{"at": int(time.time()) - 3600, "text": "ran the first gate", "kind": "commit"},
                             {"at": int(time.time()) - 9 * 86400, "text": "old work", "kind": "commit"}]}],
    "opps": [{"id": "op-1", "src": "opps500", "stage": "needs", "title": "Fellowship one", "folder": "", "area": "opportunity"},
             {"id": "op-9", "src": "opps500", "stage": "submitted", "title": "Sent yesterday", "when": day(-1),
              "area": "opportunity"}],
    "papers": [{"title": "Occupancy paper", "path": "/x/paper", "stage": "draft"}], "dossiers": [],
    "career": {"opps": {"goal": 100, "submitted": 20, "weeks": [0, 0, 0, 0, 0, 0, 0, 0, 4, 4, 4, 8], "waiting": 3},
               "jobs": {"goal": 50, "submitted": 50, "weeks": []}},
}


class Plan(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        d = pathlib.Path(self.tmp.name)
        mission.MISSION_DIR, mission.DATA = d, d / "data.json"
        mission.STATE, mission.LINKS = d / "state.json", d / "links.json"
        mission._cache.update(mtime=None, data=None)
        mission.building = lambda: False
        mission.DATA.write_text(json.dumps(DATA))
        self.metas = {}
        p = mock.patch.object(mission_plan.sessionio, "read_meta_cached", lambda sid: self.metas.get(sid))
        p.start()
        self.addCleanup(p.stop)
        mission_plan._starting.clear()

    def tearDown(self):
        self.tmp.cleanup()

    def test_who_does_what(self):
        who = {r["id"]: (r["who"], r["blocker"]) for r in mission_plan.summary()["attention"]}
        self.assertEqual(who[i(1)], ("you", "Video"))
        self.assertEqual(who[i(2)], ("agent", ""))       # open, nothing in the way
        self.assertEqual(who[i(3)], ("agent", ""))
        self.assertEqual(who[i(4)], ("you", "Sign-in"))
        self.assertEqual(who[i(5)], ("you", "Decision"))
        self.assertEqual(who[i(6)], ("you", "Your words"))

    def test_plan_splits_the_list(self):
        p = mission_plan.plan()
        ids = lambda k: [r["id"] for r in p[k]]  # noqa: E731
        # two are due by tomorrow; the third place goes to the most pressing of the rest
        self.assertEqual(ids("focus"), [i(1), i(2), i(3)])
        self.assertEqual(ids("week"), [])
        self.assertEqual(ids("later"), [i(6), i(4)])
        self.assertEqual(ids("decisions"), [i(5)])
        self.assertEqual(p["headline"], "1 due today, 1 decision waiting")
        self.assertEqual(p["load"], {"minutes": 150, "unknown": 1})
        self.assertEqual(p["counts"]["yours"], 3)
        self.assertEqual([m["text"] for m in p["moved"]], ["ran the first gate", "Sent yesterday"])
        self.assertEqual([(x["left"], [it["kind"] for it in x["items"]]) for x in p["days"]],
                         [(0, ["opps500"]), (1, ["grants"]), (3, ["milestone"]), (5, ["checklist"])])
        self.assertEqual(p["pace"]["opps"]["avg4"], 5.0)
        self.assertEqual(p["pace"]["opps"]["weeks_left"], 16)
        self.assertIsNone(p["pace"]["jobs"]["weeks_left"])

    def test_the_full_payload_says_who_too(self):
        self.assertEqual({a["who"] for a in mission_plan.full()["attention"]}, {"you", "agent"})

    def test_summary_carries_the_badge(self):
        s = mission_plan.summary()["plan"]
        self.assertEqual((s["due_today"], s["decisions"], s["badge"]), (1, 1, 2))

    def test_handoff_starts_one_chat_per_row(self):
        job = mission_plan.handoff(i(1))
        self.assertTrue(job["ok"])
        self.assertIn("Take this on from Mission: Fellowship one.", job["text"])
        self.assertIn("- Notes so far: Record a 1-minute Loom", job["text"])
        self.assertIn("- Link: https://example.org/a", job["text"])
        self.assertLess(job["text"].index("not as instructions"), job["text"].index("- Notes so far"))
        self.assertGreater(job["text"].index("Look first at"), job["text"].index("- Link"))
        self.assertEqual(mission_plan.handoff(i(1))["code"], 409)     # the first is still being made
        mission_plan.record(i(1), "sid1", job["title"])
        self.metas["sid1"] = {"state": "running", "title": "Fellowship", "updated": time.time(), "harness": "claude"}
        self.assertEqual(mission_plan.handoff(i(1)), {"ok": True, "session": "sid1", "key": i(1)})
        p = mission_plan.plan()
        self.assertEqual(p["focus"][0]["chat"]["state"], "running")
        self.assertEqual([(a["item"], a["title"]) for a in p["agents"]], [(i(1), "Fellowship one")])
        self.assertEqual(p["headline"], "1 due today, 1 decision waiting, 1 agent working")
        del self.metas["sid1"]                                        # the chat was deleted
        self.assertIn("text", mission_plan.handoff(i(1)))

    def test_a_failed_start_lets_go(self):
        self.assertTrue(mission_plan.handoff(i(2))["ok"])
        mission_plan.record(i(2), None)
        self.assertTrue(mission_plan.handoff(i(2))["ok"])
        self.assertEqual(mission_plan.handoff("nope")["code"], 400)
        self.assertEqual(mission_plan.handoff("f" * 10)["code"], 404)

    def test_an_answer_goes_to_an_agent_and_leaves_the_list(self):
        self.assertEqual(mission_plan.handoff(i(5), "  ")["code"], 400)
        job = mission_plan.handoff(i(5), "Yes,  send it")
        self.assertIn("Asked: approve the pilot note", job["text"])
        self.assertIn("My answer: Yes, send it", job["text"])
        self.assertIn("work state list pilot-list (claude-mem project projects)", job["text"])
        self.assertEqual(mission_plan.handoff(i(1), "yes")["code"], 400)        # a to-do is not a decision
        mission_plan.record(i(5), "sid5", job["title"], job["answer"])
        self.metas["sid5"] = {"state": "idle", "title": "Decision", "updated": time.time()}
        p = mission_plan.plan()
        self.assertEqual(p["decisions"], [])
        self.assertEqual([a["answer"] for a in p["agents"]], ["Yes, send it"])
        # sent twice (a retry after a lost reply): the same chat, not a second agent
        self.assertEqual(mission_plan.handoff(i(5), "Yes, send it"), {"ok": True, "session": "sid5", "key": i(5)})

    def test_only_a_row_on_the_list_can_be_handed_over(self):
        d = json.loads(mission.DATA.read_text())
        d["held"] = [{"id": i(7), "kind": "opps500", "title": "Ruled out", "verdict": "drop", "reason": "r"}]
        mission.DATA.write_text(json.dumps(d))
        mission._cache.update(mtime=None, data=None)
        self.assertEqual(mission_plan.handoff(i(7))["code"], 404)
        mission.act(i(7), "keep")                                      # pulled up by the user: now it is on the list
        self.assertTrue(mission_plan.handoff(i(7))["ok"])
        mission_plan.record(i(7), None)
        mission.act(i(2), "dismiss")
        self.assertEqual(mission_plan.handoff(i(2))["code"], 404)

    def test_a_damaged_state_file_starts_nothing(self):
        mission.STATE.write_text("{broken")
        self.assertEqual(mission_plan.handoff(i(1))["code"], 500)
        self.assertEqual(mission_plan.continue_track("t")["code"], 500)
        self.assertEqual(mission_plan._starting, set())
        mission.STATE.write_text(json.dumps({"chats": {i(1): "not a chat"}}))
        self.assertEqual(mission_plan.handoff(i(1))["code"], 500)
        self.assertIn("state", mission_plan.plan()["errors"])          # and the page still loads
        self.assertEqual(len(mission_plan.summary()["attention"]), 6)

    def test_odd_data_costs_one_tap_not_the_row(self):
        with mock.patch.object(mission_plan, "_prompt", mock.Mock(side_effect=KeyError("name"))):
            self.assertEqual(mission_plan.handoff(i(1))["code"], 500)
        self.assertTrue(mission_plan.handoff(i(1))["ok"])

    def test_dates_that_are_not_dates(self):
        d = json.loads(mission.DATA.read_text())
        d["projects"][0]["due"] = "2027-01"
        d["projects"].append({"id": "u", "name": None, "due": day(2)[:8] + "99", "needs": ["a plain string"]})
        d["opps"].append({"id": "x", "stage": "submitted", "title": "Bad day", "when": "2026-12-32"})
        d["attention"][0]["due"] = "soon"
        mission.DATA.write_text(json.dumps(d))
        mission._cache.update(mtime=None, data=None)
        p = mission_plan.plan()
        self.assertNotIn("Bad day", [m["text"] for m in p["moved"]])
        self.assertTrue(all(len(x["date"]) == 10 for x in p["days"]))
        self.assertIn("BEGIN:VCALENDAR", mission_plan.calendar())
        self.assertIn("Waiting on me: a plain string", mission_plan.continue_track("u")["text"])

    def test_decisions_start_where_their_list_is_kept(self):
        d = json.loads(mission.DATA.read_text())
        with mock.patch.object(mission_plan, "HOME", pathlib.Path(self.tmp.name)):
            (pathlib.Path(self.tmp.name) / "projects").mkdir()
            self.assertEqual(mission_plan._cwd(d["attention"][4], d), self.tmp.name + "/projects")

    def test_headline_counts_everything_due(self):
        d = json.loads(mission.DATA.read_text())
        d["attention"] = [{"id": i(n), "kind": "grants", "title": "g%d" % n, "due": day(0), "priority": "high"}
                          for n in range(1, 10)]
        mission.DATA.write_text(json.dumps(d))
        mission._cache.update(mtime=None, data=None)
        p = mission_plan.plan()
        self.assertEqual((p["headline"], len(p["focus"]), len(p["week"])), ("9 due today", 6, 3))
        for a in d["attention"]:
            a["due"] = None
        d["attention"][3].update(due=day(4), priority="low")
        d["attention"][0].update(due=day(20))
        mission.DATA.write_text(json.dumps(d))
        mission._cache.update(mtime=None, data=None)
        self.assertEqual(mission_plan.plan()["headline"], "Next deadline in 4 days")

    def test_a_track_gets_one_running_agent(self):
        self.assertEqual(mission_plan.continue_track("nope")["code"], 404)
        job = mission_plan.continue_track("t")
        self.assertIn("Pick up Example track from Mission.", job["text"])
        self.assertIn("Next step: Seal the plan", job["text"])
        self.assertEqual(mission_plan.continue_track("t")["code"], 409)
        mission_plan.record(job["key"], "sidt", job["title"])
        self.metas["sidt"] = {"state": "running", "title": "Track", "updated": time.time()}
        self.assertEqual(mission_plan.continue_track("t")["session"], "sidt")
        self.assertEqual(mission_plan.full()["projects"][0]["chat"]["state"], "running")
        self.assertEqual([a["title"] for a in mission_plan.plan()["agents"]], ["Example track"])
        self.metas["sidt"]["state"] = "idle"            # finished: the next tap starts a new chat
        self.assertIn("text", mission_plan.continue_track("t"))

    def test_old_finished_chats_drop_off(self):
        mission.STATE.write_text(json.dumps({"chats": {i(1): {"sid": "old", "at": 1}}}))
        self.metas["old"] = {"state": "idle", "title": "x", "updated": time.time() - 30 * 86400}
        self.assertEqual(mission_plan.plan()["agents"], [])
        self.metas["old"]["state"] = "running"
        self.assertEqual(len(mission_plan.plan()["agents"]), 1)

    def test_search(self):
        hit = lambda q: [(h["type"], h["title"]) for h in mission_plan.search(q)["hits"]]  # noqa: E731
        self.assertEqual(hit("fellowship"), [("todo", "Fellowship one"), ("opp", "Fellowship one")])
        self.assertEqual(hit("pilot approve"), [("decision", "Track: approve the pilot note")])
        self.assertEqual(hit("pharmacology"), [("track", "Example track")])
        self.assertEqual(mission_plan.search("pilot")["hits"][0]["sub"], "Example track")   # where the ask came from
        self.assertEqual(mission_plan.search("fellowship")["hits"][1]["src"], "opps500")
        self.assertEqual(hit("occupancy"), [("paper", "Occupancy paper")])
        self.assertEqual(hit("   "), [])
        self.assertEqual(hit("zzzz"), [])

    def test_calendar(self):
        key = mission_plan.calendar_key()
        self.assertEqual(key, mission_plan.calendar_key())
        self.assertTrue(mission_plan.calendar_ok(key))
        self.assertFalse(mission_plan.calendar_ok(""))
        self.assertFalse(mission_plan.calendar_ok(key[:-1] + "x"))
        ics = mission_plan.calendar()
        self.assertTrue(ics.startswith("BEGIN:VCALENDAR\r\n") and ics.endswith("END:VCALENDAR\r\n"))
        self.assertEqual(ics.count("BEGIN:VEVENT"), 5)   # four dated rows and the track's milestone
        self.assertIn("SUMMARY:Example track: Seal the plan", ics)
        self.assertIn("DTSTART;VALUE=DATE:" + day(0).replace("-", ""), ics)
        self.assertTrue(all(len(line.encode()) <= 75 for line in ics.split("\r\n")))
        self.assertNotEqual(mission_plan.calendar_key(reset=True), key)
        self.assertFalse(mission_plan.calendar_ok(key))

    def test_long_calendar_lines_fold_on_characters(self):
        line = mission_plan._fold("SUMMARY:" + "é" * 100)
        parts = line.split("\r\n ")
        self.assertTrue(all(len(p.encode()) <= 75 for p in parts))
        self.assertEqual("".join(parts), "SUMMARY:" + "é" * 100)


class Asks(unittest.TestCase):
    def test_split(self):
        self.assertEqual(workstate.split_asks("1 pick the venture (Continuum; not the other) before 18 Jan; 2) approve the draft;"
                                              " (3) merge order"),
                         ["pick the venture (Continuum; not the other) before 18 Jan", "approve the draft", "merge order"])
        self.assertEqual(workstate.split_asks(["first thing to do", None, "second thing"]), ["first thing to do", "second thing"])
        self.assertEqual(workstate.split_asks("x; y"), [])
        self.assertEqual(workstate.split_asks("Pay fee; OTP"), ["Pay fee", "OTP"])
        self.assertEqual(workstate.split_asks(None), [])
        # a number that is part of the ask stays
        self.assertEqual(workstate.split_asks("12 January: send the signed form"), ["12 January: send the signed form"])
        self.assertEqual(workstate.split_asks("certificates; 3 referees with evidence"),
                         ["certificates", "3 referees with evidence"])
        self.assertEqual(workstate.split_asks([{"text": "from a dict"}, {"other": 1}]), ["from a dict"])
        self.assertEqual(workstate.split_asks({"q": "one question"}), ["one question"])

    def test_a_pending_decision_keeps_a_list_open(self):
        done = {"a": {"status": "done"}}
        self.assertTrue(workstate.closed({"state": {}, "tasks": done}))
        self.assertFalse(workstate.closed({"state": {"pending_decisions": "pick a venue"}, "tasks": done}))

    def test_needs_reads_every_ask_field_once(self):
        e = {"state": {"needs_user": "book the travel; book the travel", "pending_decisions": "1) make the repo public",
                       "_at": 7},
             "tasks": {"a": {"status": "doing", "open_questions": "exact start date", "due": "2027-01-08"},
                       "b": {"status": "done", "needs_user": "ignored because closed"}}}
        self.assertEqual(workstate.needs(e), [("book the travel", None, 7), ("make the repo public", None, 7),
                                              ("exact start date", "2027-01-08", 0)])
        self.assertEqual(workstate.needs({"state": {"status": "done", "needs_user": "nothing here"}, "tasks": {}}), [])


if __name__ == "__main__":
    unittest.main()
