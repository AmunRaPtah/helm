"""Mission pipeline checks. Run: python3 -m unittest discover -s server/tests"""
import contextlib
import datetime as dt
import io
import json
import os
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "mission"))
import build  # noqa: E402
import career  # noqa: E402
import common  # noqa: E402
import graph  # noqa: E402
import tracks  # noqa: E402
import vet  # noqa: E402
from common import DAY, NOW, TODAY, read_json  # noqa: E402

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
        self.assertEqual(vet.safe_url("https://x.org/apply?ref=ada", "task"), "https://x.org")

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
        places = ["Kenya", "Asia", "EU"]
        self.assertTrue(vet.eligible([], places))
        self.assertTrue(vet.eligible(["West Asia"], places))
        self.assertTrue(vet.eligible(["Any country"], places))
        self.assertTrue(vet.eligible(["EU member states"], places))
        self.assertFalse(vet.eligible(["Germany"], places))
        self.assertFalse(vet.eligible(["Réunion", "Euston"], places))

    def test_first_gate(self):
        base = {"title": "Example fellowship", "org": "", "due": None, "kind": "task", "at": 0, "importance": "medium"}
        data = {"_sent": {vet.norm("Sent already prize"): [{"title": "Sent already prize 2026"}]}}
        gate = lambda skip={}, **kw: vet.first_gate({**base, **kw}, data, skip)  # noqa: E731
        self.assertIsNone(gate())
        self.assertEqual(gate(due=day(-2))[0], "stale")
        self.assertEqual(gate(title="Sent already prize")[0], "drop")
        self.assertIsNone(gate(title="Sent already prize 2027"))
        self.assertEqual(gate({"fellowship": "no"}), ("drop", "no"))
        self.assertEqual(gate(kind="work", at=NOW - 40 * DAY)[0], "stale")

    def triage(self, *tasks, skip=None, known=None, private=()):
        """Held titles by verdict, and the queue, for to-dos given as (title, due, body)."""
        rows = [{"id": "t%d" % i, "title": t, "due": due, "body": body, "priority": "medium"} for i, (t, due, body) in enumerate(tasks)]
        data = {"tasks": rows, "opps": [], "career": {"jobs": {"ladder": {"steps": []}}}}
        shown, held, queue = vet.triage(data, {}, [], skip or {}, known or {}, list(private))
        return shown, {(h["verdict"], h["title"]) for h in held}, queue

    def test_a_held_item_does_not_hide_its_open_copy(self):
        _, held, queue = self.triage(("Example Brain Prize", day(-1), ""), ("Example Brain Prize", day(12), ""))
        self.assertEqual(([c["due"] for c in queue], held),
                         ([day(12)], {("stale", "Example Brain Prize"), ("checking", "Example Brain Prize")}))
        # a copy whose title cannot be sent gives way to one that can, and passes on its earlier date
        _, held, queue = self.triage(("Example Brain Prize (by AdaExample", day(8), "https://x.org/a"),
                                     ("Example Brain Prize", day(12), "https://x.org/a"), private=["Ada Example"])
        self.assertEqual([(c["title"], c["due"]) for c in queue], [("Example Brain Prize", day(8))])

    def test_programmes_of_one_funder_are_not_duplicates(self):
        _, held, queue = self.triage(("Example Research Council: doctoral grants", day(12), ""),
                                     ("Example Research Council: travel awards", day(20), ""),
                                     ("Finish Example Research Council: travel awards", day(30), ""))
        self.assertEqual(sorted(c["due"] for c in queue), [day(12), day(20)])
        self.assertEqual([t for v, t in held if v == "duplicate"], ["Finish Example Research Council: travel awards"])

    def test_other_edition_or_organiser_is_no_duplicate(self):
        base = {"title": "Example Science Fellowship 2026", "org": "Org One", "due": None, "kind": "task", "url": ""}
        self.assertFalse(vet.same(base, {**base, "title": "Example Science Fellowship 2027"}))
        self.assertFalse(vet.same(base, {**base, "org": "Another Body"}))
        self.assertTrue(vet.same(base, {**base, "org": ""}))

    def test_only_the_site_of_a_link_in_a_task_is_sent(self):
        _, _, queue = self.triage(("Example Brain Prize", day(12), "Continue at https://x.org/form/ada-7781/edit?key=1"))
        self.assertEqual(queue[0]["url"], "https://x.org")
        self.assertEqual(vet.safe_url("https://ada:pw@x.org/call", "task"), "")

    def test_urls_are_judged_decoded_and_without_query(self):
        self.assertEqual(vet.safe_url("https://x.org/call?ref=ada#me"), "https://x.org/call")
        self.assertEqual(vet.safe_url("https://x.org/u/ada%2540example.org"), "")
        self.assertEqual(vet.safe_url("https://ada:pw@x.org/call"), "")
        self.assertEqual(vet.safe_url("https://x.org/profile/ada"), "https://x.org")
        self.assertEqual(vet.safe_url("https://x.org/%70rofile/ada"), "https://x.org")
        self.assertEqual(vet.safe_url("https://x.org/people/ada-ex%61mple", "", ["Ada Example"]), "")

    def test_a_subject_that_cannot_be_cleaned_is_refused(self):
        self.assertEqual(vet.subject("Example prize for Ada Example", ["Ada Example"]), "Example prize for")
        self.assertEqual(vet.subject("Example prize ref AB12345C"), "Example prize ref")
        for bad in ("Example prize by AdaExample", "Example prize by Ad\u00e1-Example", "Example portal password hunter"):
            self.assertIsNone(vet.subject(bad, ["Ada Example"]), bad)

    def test_unsendable_item_is_held_not_queued(self):
        task = {"id": "t1", "title": "Example prize by AdaExample", "due": day(12), "body": "", "priority": "medium"}
        data = {"tasks": [task, {**task, "id": "t2", "title": "Sample prize 2027"}], "opps": [],
                "career": {"jobs": {"ladder": {"steps": []}}}}
        _, held, queue = vet.triage(data, {}, [], {}, {}, ["Ada Example"])
        self.assertEqual([c["title"] for c in queue], ["Sample prize 2027"])
        self.assertEqual(sorted(h["verdict"] for h in held), ["checking", "hold"])

    def test_key_keeps_digits(self):
        self.assertNotEqual(vet.key_of("checklist", "cl-1", "Prize round 1"), vet.key_of("checklist", "cl-1", "Prize round 2"))
        self.assertEqual(vet.key_of("checklist", "cl-1", "Prize"), vet.key_of("checklist", "cl-9", "Prize"))

    def test_eligibility_reads_negation(self):
        places = ["Kenya", "Asia", "EU"]
        for o in (["All countries except Kenya"], ["Applicants outside the EU"], ["Kenyans are not eligible"],
                  ["Worldwide", "not Kenya"], ["Anyone in Germany"], ["All applicants from Japan"], ["Germany, not Austria"]):
            self.assertFalse(vet.eligible(o, places), o)
        for o in (["Not limited to Germany"], ["All countries except Russia"], ["Anywhere in the world"], ["all"],
                  ["Asia except South Asia"], ["Not Russia"], ["All nationalities"]):
            self.assertTrue(vet.eligible(o, places), o)


class Researcher(unittest.TestCase):
    """vet.main and vet.ask against a scratch folder; Codex is never started."""
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.d = tmp.name
        for m, kw in ((vet, {"CONF": self.d, "VETTING": self.d + "/vetting.json", "QUEUE": self.d + "/vet_queue.json",
                             "PRIVATE": self.d + "/private_terms.json"}), (tracks, {"CONF": self.d})):
            p = mock.patch.multiple(m, **kw)
            p.start()
            self.addCleanup(p.stop)
        self.put("private_terms.json", [])
        self.put("vet_queue.json", [{"id": "i%d" % n, "title": "Example prize %d" % n, "org": "", "url": "", "due": None,
                                     "sig": "s"} for n in range(12)])

    def get(self, name):
        with open(os.path.join(self.d, name)) as f:
            return f.read()

    def put(self, name, v):
        with open(os.path.join(self.d, name), "w") as f:
            f.write(v if isinstance(v, str) else json.dumps(v))

    def run_main(self, ask):
        with mock.patch.object(vet, "ask", ask), contextlib.redirect_stdout(io.StringIO()) as out:
            return vet.main(), out.getvalue()

    def test_damaged_files_stop_vetting(self):
        for name, bad in (("tracks.json", "{"), ("tracks.json", {"places": "x"}), ("vetting.json", "{"),
                          ("vetting.json", {"a": 1}), ("private_terms.json", "{"), ("private_terms.json", [""]),
                          ("vet_queue.json", "{"), ("vet_queue.json", [1])):
            path = os.path.join(self.d, name)
            before = self.get(name) if os.path.exists(path) else None
            self.put(name, bad)
            kept, ask = self.get(name), mock.Mock()
            self.assertEqual(self.run_main(ask)[0], 1, (name, bad))
            ask.assert_not_called()
            self.assertEqual(self.get(name), kept)
            self.put(name, before) if before else os.remove(path)

    def test_terms_added_after_the_build_still_count(self):
        self.put("vet_queue.json", [{"id": "i", "title": "Prize by Ada Example", "org": "", "url": "", "due": None, "sig": "s"}])
        self.put("private_terms.json", ["Example"])
        ask = mock.Mock(return_value=[])
        self.run_main(ask)
        self.assertNotIn("Example", ask.call_args.args[0].split("Items (JSON):")[1])

    def test_nothing_is_sent_without_private_terms(self):
        os.remove(self.d + "/private_terms.json")
        queue, ask = self.get("vet_queue.json"), mock.Mock()
        code, out = self.run_main(ask)
        ask.assert_not_called()
        self.assertEqual((code, self.get("vet_queue.json")), (1, queue))
        self.assertIn("private_terms.json is missing", out)

    def test_a_failed_batch_does_not_cost_the_others(self):
        def ask(prompt):
            if '"i0"' in prompt:
                raise TypeError("odd answer")
            return [answer(id="i%d" % n) for n in range(6, 12)]
        self.assertEqual(self.run_main(ask)[0], 0)
        self.assertEqual(len(read_json(self.d + "/vetting.json", {})), 6)

    def test_researcher_gets_no_secrets_and_no_tools(self):
        with mock.patch.dict(os.environ, {"BW_SESSION": "x", "EXAMPLE_API_KEY": "x"}), \
                mock.patch.object(vet.subprocess, "run", side_effect=OSError("not run")) as run, \
                contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(vet.ask("p"), [])
        cmd, env = run.call_args.args[0], run.call_args.kwargs["env"]
        self.assertEqual(set(env), {"HOME", "PATH", "LANG"})
        for flag in ("--ignore-user-config", "--ignore-rules", "--strict-config", "shell_tool", "view_image", "hooks", "plugins"):
            self.assertIn(flag, cmd)


class Build(unittest.TestCase):
    """build.main with every source replaced."""
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.d, src = tmp.name, {"funnel": [], "items": [], "error": None, "goal": 5}
        self.put("private_terms.json", [])
        self.task = {"id": "ny-1", "title": "Example prize", "body": "", "due": day(12), "priority": "medium"}
        fakes = {"OUT": self.d, "load_tags": dict, "grantfinder": lambda: src, "jobfinder": lambda: src, "campaign": lambda: src,
                 "dossiers": list, "papers": lambda t: [], "parse_checklist": list,
                 "needs_you_tasks": lambda: [self.task, {**self.task, "id": "ny-2", "title": "Past", "due": day(-2)}]}
        for m, kw in ((build, fakes), (vet, {"QUEUE": self.d + "/vet_queue.json", "VETTING": self.d + "/vetting.json",
                                             "PRIVATE": self.d + "/private_terms.json"}),
                      (tracks, {"CONF": self.d, "build": lambda *a: ([], [])}), (build.workstate, {"load": dict}),
                      (career, {"opportunity_campaign": lambda: src, "jobs_dashboard": lambda *a: {"ladder": {"steps": []}}})):
            p = mock.patch.multiple(m, **kw)
            p.start()
            self.addCleanup(p.stop)

    def put(self, name, v):
        with open(os.path.join(self.d, name), "w") as f:
            json.dump(v, f)

    def run_main(self):
        with contextlib.redirect_stdout(io.StringIO()):
            build.main()
        return read_json(self.d + "/data.json", {}), read_json(self.d + "/vet_queue.json", [])

    def test_expired_tasks_are_cleared_and_counted(self):
        d, queue = self.run_main()
        self.assertEqual((d["errors"], len(d["tasks"]), d["cleared"]["tasks"], len(queue)), ({}, 1, 1, 1))

    def test_one_broken_source_is_reported(self):
        boom = mock.Mock(side_effect=KeyError("x"))
        with mock.patch.multiple(build, parse_checklist=boom, dossiers=boom, campaign=boom), \
                mock.patch.object(build.workstate, "load", boom), mock.patch.object(career, "jobs_dashboard", boom):
            d, queue = self.run_main()
        self.assertEqual(set(d["errors"]), {"checklist", "dossiers", "campaign", "work_state", "career_jobs"})
        self.assertEqual(len(queue), 1)

    def test_damaged_curation_keeps_the_last_list_and_sends_nothing(self):
        before, _ = self.run_main()
        os.remove(self.d + "/private_terms.json")
        for name in ("tracks", "vetting", "private_terms"):
            path = "%s/%s.json" % (self.d, name)
            with open(path, "w") as f:
                f.write("{broken")
            d, queue = self.run_main()
            self.assertIn(name, d["errors"])
            self.assertEqual(([h["id"] for h in d["held"]], queue), ([h["id"] for h in before["held"]], []))
            with open(path) as f:
                self.assertEqual(f.read(), "{broken")
            os.remove(path)

    def test_missing_private_terms_warn_and_keep_the_queue(self):
        os.remove(self.d + "/private_terms.json")
        d, queue = self.run_main()
        self.assertIn("is missing, so nothing is sent", d["errors"]["private_terms"])
        self.assertEqual((len(queue), [h["verdict"] for h in d["held"]]), (1, ["checking"]))

    def test_a_failed_source_keeps_its_last_rows(self):
        def row(src, i, title):
            return {"src": src, "id": i, "title": title, "org": "", "kind": "Grant", "stage": "todo", "deadline": day(60),
                    "note": "", "score": 0, "url": "", "when": "", "area": "grants", "amount": "", "step": ""}
        grants = {"funnel": [["found", 9]], "items": [row("grants", "g1", "Example Soil Grant")], "error": None}
        with mock.patch.multiple(build, grantfinder=lambda: grants, parse_checklist=lambda: [row("checklist", "c1", "Sample River Award")]):
            before, _ = self.run_main()
        boom = mock.Mock(side_effect=KeyError("x"))
        broken = {"funnel": [], "items": [], "error": "database is locked"}
        for grantfinder in (boom, lambda: broken):
            with mock.patch.multiple(build, grantfinder=grantfinder, parse_checklist=boom):
                d, _ = self.run_main()
            self.assertEqual(set(d["errors"]), {"grantfinder", "checklist"})
            self.assertEqual({o["id"] for o in d["opps"]}, {"g1", "c1"})
            self.assertEqual(d["funnels"], before["funnels"])

    def test_unreadable_work_state_keeps_the_last_tracks_and_notes(self):
        track = {"id": "t", "name": "Example track", "category": "Research", "paths": [], "lists": ["l"]}
        note = {"text": "Send the sample", "due": day(5)}
        with mock.patch.object(tracks, "build", lambda *a: ([track], [])), \
                mock.patch.object(build.workstate, "load", lambda: {"l": {}}), \
                mock.patch.object(vet.workstate, "needs", lambda e: [(note["text"], TODAY + dt.timedelta(days=5), NOW)]):
            before, _ = self.run_main()
        self.assertEqual([a["kind"] for a in before["attention"]], ["work"])
        with mock.patch.object(build.workstate, "load", mock.Mock(side_effect=OSError("gone"))):
            d, _ = self.run_main()
        self.assertIn("work_state", d["errors"])
        self.assertEqual((d["projects"], d["attention"]), (before["projects"], before["attention"]))

    def test_tags_come_from_the_box(self):
        mock.patch.stopall()
        with mock.patch.object(build, "CONF", self.d):
            self.assertEqual(build.load_tags(), {})
            self.put("tags.json", {"papers": {"a": {}}})
            self.assertEqual(build.load_tags(), {"papers": {"a": {}}})
        self.assertFalse(os.path.exists(os.path.join(common.HERE, "tags.json")), "the real one must not be in this repo")

    def test_a_damaged_tags_file_is_reported(self):
        with mock.patch.object(build, "load_tags", mock.Mock(side_effect=ValueError("tags.json is damaged"))):
            self.assertEqual(self.run_main()[0]["errors"], {"tags": "tags.json is damaged"})

    def test_odd_campaign_lines_are_skipped(self):
        os.mkdir(self.d + "/w")
        with open(self.d + "/w/results_a.jsonl", "w") as f:
            f.write('[1]\n"x"\n{"status": "needs_user", "role": 7, "company": null, "flags": ["a"]}\n')
        mock.patch.stopall()
        with mock.patch.object(build, "CAMPAIGN", self.d):
            res = REAL_CAMPAIGN()
        self.assertEqual((res["error"], [i["title"] for i in res["items"]]), (None, ["7"]))


REAL_CAMPAIGN = build.campaign


class Career(unittest.TestCase):
    def opp(self, **kw):
        return {"src": "opps500", "id": "1", "title": "Example Science Prize", "org": "", "kind": "Grant", "stage": "todo",
                "deadline": None, "note": "", "score": 0, "url": "", "when": "", **kw}

    def test_outcome(self):
        for text, want in (("Awarded 2026", "won"), ("not yet awarded", ""), ("to be awarded in May", ""),
                           ("Not shortlisted", "lost"), ("if selected, travel is paid", ""), ("Shortlisted", "progress"),
                           ("Shortlisted, then rejected", "lost"), ("one rejected, one proposal accepted", "")):
            self.assertEqual(career.outcome_of(text, "submitted"), want, text)

    def test_merge_keeps_different_calls_apart(self):
        a = self.opp(title="Example Science Prize 2026", stage="submitted")
        self.assertEqual(len(career.merge([a, self.opp(title="Example Science Prize 2027")])), 2)
        self.assertEqual(len(career.merge([self.opp(org="Org One"), self.opp(org="Another Body")])), 2)
        self.assertEqual(len(career.merge([dict(a), self.opp()])), 1)

    def test_an_expired_copy_does_not_hide_an_open_one(self):
        got = career.merge([self.opp(stage="needs", deadline=day(-3)), self.opp(deadline=day(9))])
        self.assertEqual([(o["stage"], o["deadline"]) for o in got], [("todo", day(9))])

    def test_an_open_winner_keeps_its_own_missing_date(self):
        got = career.merge([self.opp(deadline=None), self.opp(stage="submitted", title="Example Science Prize", deadline=day(-3)),
                            self.opp(title="Another Prize"), self.opp(title="Another Prize", stage="needs", deadline=day(-3))])
        another = [o for o in got if o["title"] == "Another Prize"]
        self.assertEqual([(o["stage"], o["deadline"]) for o in another], [("todo", None)])
        self.assertFalse(any(build.expired(o) for o in got))

    def test_freelance_platforms_come_from_the_box(self):
        with tempfile.TemporaryDirectory() as d, mock.patch.object(common, "CONF", d), mock.patch.object(career, "_read", lambda f: ""):
            jobs = [{**self.opp(org="Example Gigs GmbH", stage="submitted"), "amount": ""}]
            self.assertEqual(career.freelancing(jobs), [])
            with open(d + "/sources.json", "w") as f:
                json.dump({"platforms": {"example gigs": "Example Gigs"}}, f)
            self.assertEqual([(p["name"], p["submitted"]) for p in career.freelancing(jobs)], [("Example Gigs", 1)])

    def test_dashboard_counts_open_from_live_rows(self):
        opps = career.merge([self.opp(stage="submitted"), self.opp(title="Another Example Award", stage="needs", deadline=day(-3))])
        live = [o for o in opps if not build.expired(o)]
        d = career.opportunity_dashboard(opps, live, 5)
        self.assertEqual((d["submitted"], d["open"], d["waiting"]), (1, 0, 0))
        self.assertEqual(sum(g["open"] for g in d["groups"]), 0)


class Tracks(unittest.TestCase):
    def test_every_track_has_its_own_path(self):
        with tempfile.TemporaryDirectory() as d, mock.patch.object(common, "CONF", d), \
                mock.patch.multiple(tracks, portfolio=lambda folder: {}, unclassified=lambda *a: []):
            cfg = {"tracks": [{"id": i, "category": "Research", "paths": p} for i, p in
                              (("a", [d]), ("b", [d]), ("c", []), ("e", []))], "rule_out": [], "skip": {}, "places": []}
            rows, _ = tracks.build([], [], cfg, {})
            paths = [t["path"] for t in rows]
            self.assertEqual(len(set(paths)), 4)
            self.assertTrue(all(paths))
            self.assertEqual(sum(os.path.realpath(p) == os.path.realpath(d) for p in paths), 2)
            self.assertTrue(all(t["live"] == [] for t in rows))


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
