"""Invented Mission data for the UI checks. Same shape as PROTOCOL.md "Mission (command centre)"."""
from __future__ import annotations

import itertools
import time

DAY = 86400
HOUR = 3600
MIN = 60
STAGES = ["Idea", "Analysis", "Draft", "Preprint", "Submission package", "Under review", "Published"]


class Mission:
    def __init__(self, now: float, home: str):
        self.now, self.home = now, home
        self.hidden: dict[str, dict] = {}
        self.link_ids = itertools.count(1)
        self.attention = [self._row(i, *r) for i, r in enumerate([
            ("grants", "high", "Community garden mini-grant closes", "Example Foundation", 1, "drafted", "opp-2",
             "Open to anyone with a plot, no fee, closes tomorrow", "Add the budget table and send", 45, None),
            ("task", "high", "Send the herb guide back to the editor", "Example Press", 3, "", "",
             "The editor asked for two figure changes", "Replace figures 2 and 4", 90, "herb-guide"),
            ("jobs", "medium", "Reply about the workshop host role", "Sample Society", 6, "needs", "opp-5",
             "They asked for three dates", "Offer three Saturdays", 10, None),
            ("work", "medium", "Pick the flour for the second bake", "", 9, "", "",
             "The trial cannot start without it", "Compare the two protein readings", 20, "sourdough"),
            ("ladder", "low", "Finish the food hygiene course", "Example College", 14, "", "",
             "Needed for the workshop role", "Do modules 3 and 4", 120, None),
        ], 1)]
        self.held = [{**self._row(i, *r[:-2]), "verdict": r[-2], "reason": r[-1]} for i, r in enumerate([
            ("grants", "low", "Small libraries award", "Sample Trust", 10, "todo", "opp-3", "", "", None, None,
             "checking", "Waiting to be checked"),
            ("task", "low", "Order winter seed trays", "", 40, "", "", "", "", None, "balcony-soil",
             "hold", "Nothing to do until February"),
            ("grants", "low", "Autumn harvest prize", "Example Club", None, "todo", "", "", "", None, None,
             "stale", "Closed in October"),
            ("task", "low", "Email the editor about figures", "", None, "", "", "", "", None, "herb-guide",
             "duplicate", "Same as sending the herb guide back"),
            ("jobs", "low", "Overnight baker", "Sample Bakery", 12, "todo", "", "", "", None, None,
             "drop", "Needs a driving licence"),
        ], 101)]
        self.tracks = self._tracks()
        self.opps = self._opps()
        self.links: list[dict] = [
            {"id": "link-0", "a": "p:sourdough", "b": "p:recipe-press", "why": "Results feed the first book",
             "mine": True}]
        self.suggested = [
            {"a": "p:balcony-soil", "b": "p:herb-guide", "score": 0.71, "why": "Both mention potting mix"},
            {"a": "p:tasting-panel", "b": "p:sourdough", "score": 0.55, "why": "Both use the crumb score"}]

    def _day(self, n):
        return time.strftime("%Y-%m-%d", time.localtime(self.now + n * DAY)) if n is not None else ""

    def _row(self, i, kind, priority, title, org, due, stage, ref, why, action, effort, track):
        return {"id": f"att-{i}", "kind": kind, "priority": priority, "title": title, "org": org,
                "due": self._day(due), "stage": stage, "ref": ref, "body": "", "url": "https://example.org/item",
                "track": track, "why": why, "action": action, "effort": effort, "requirements": "",
                "open_to": [], "sources": ["https://example.org/rules"] if why else [],
                "vetted_at": self.now - 5 * HOUR if why else None}

    def _tracks(self):
        out = []
        for (tid, name, cat, field, desc, status, reason, stage, nxt, due, age, weeks, done, total) in [
            ("sourdough", "Sourdough timing", "Research", "Baking", "How proofing time changes the crumb", "waiting",
             "One to-do needs you", 1, "Second bake", 9, 2 * HOUR, [0, 1, 2, 2, 4, 3, 5, 6, 4, 7, 6, 8], 5, 9),
            ("balcony-soil", "Balcony soil mixes", "Research", "Gardening", "Which potting mix holds water longest",
             "drifting", "No activity for 16 days, soak test is 12 days late", 1, "Soak test", -12, 16 * DAY,
             [5, 6, 4, 5, 3, 2, 2, 1, 1, 0, 0, 0], 2, 8),
            ("tasting-panel", "Tasting panel method", "Research", "Baking", "A scoring sheet for home tasters",
             "steady", "Last activity 4 days ago", 0, "Write the scoring sheet", 30, 4 * DAY,
             [0, 0, 1, 1, 0, 1, 2, 1, 1, 2, 1, 1], 1, 4),
            ("herb-guide", "Field guide to balcony herbs", "Publications", "Gardening", "Short illustrated guide",
             "moving", "11 changes in the last 7 days", 5, "Return the edits", 3, 30 * MIN,
             [1, 0, 2, 3, 2, 4, 4, 3, 5, 7, 9, 11], 12, 14),
            ("oven-note", "A note on oven humidity", "Publications", "Baking", "Two-page methods note", "quiet",
             "Nothing recorded for 33 days", 2, "", None, 33 * DAY, [3, 4, 2, 2, 1, 1, 1, 0, 0, 0, 0, 0], 3, 6),
            ("recipe-press", "Recipe Press", "Ventures", "Publishing", "Small-batch cookbooks", "moving",
             "6 changes in the last 7 days", None, "Test cover with 10 readers", 20, 5 * HOUR,
             [0, 0, 0, 1, 1, 2, 2, 3, 4, 4, 5, 6], 4, 10),
        ]:
            path = f"{self.home}/projects/{tid}"
            out.append({
                "id": tid, "name": name, "path": path, "paths": [path], "theme": cat, "category": cat, "field": field,
                "desc": desc, "last": self.now - age, "commit": "Update notes", "commits": sum(weeks) * 2,
                "commits30": sum(weeks[-4:]), "git": True, "live": ["bake-timer"] if tid == "sourdough" else [],
                "status": status, "reason": reason, "stage": STAGES[stage] if stage is not None else "",
                "stage_index": stage, "stage_guessed": tid == "tasting-panel", "next": nxt, "due": self._day(due),
                "health": "", "weeks": weeks, "tasks_done": done, "tasks_total": total,
                "recent": [{"at": self.now - age, "text": "Update notes", "kind": "commit"},
                           {"at": self.now - age - DAY, "text": "First round written up", "kind": "done"},
                           {"at": self.now - age - 3 * DAY, "text": nxt or "Tidy references", "kind": "todo"}],
                "needs": [{"text": a["title"], "due": a["due"]} for a in self.attention if a["track"] == tid],
                "lists": [], "aliases": [], "divisions": []})
        return out

    def _opps(self):
        rows = [
            ("grants", "opportunity", "Grants & prizes", "todo", "", "Neighbourhood green spaces fund",
             "Example Foundation", "$2,000", 20, 7, ""),
            ("grants", "opportunity", "Grants & prizes", "drafted", "", "Community garden mini-grant",
             "Example Foundation", "$500", 1, 9, "Add the budget table"),
            ("grants", "opportunity", "Grants & prizes", "todo", "", "Small libraries award", "Sample Trust",
             "$1,000", 10, 6, ""),
            ("opps500", "opportunity", "Fellowships", "submitted", "progress", "Kitchen science fellowship",
             "Example Institute", "$8,000", -9, 8, "Second round, results in a month"),
            ("jobs", "job", "Job finder", "needs", "", "Weekend workshop host", "Sample Society", "", 6, 8,
             "Offer three dates"),
            ("opps500", "opportunity", "Study", "submitted", "won", "Bread school bursary", "Example College",
             "$600", -30, 7, ""),
            ("opps500", "opportunity", "Events", "submitted", "", "Garden show talk", "Example Club", "", -4, 5, ""),
            ("campaign", "job", "Campaign", "submitted", "", "Recipe tester", "Example Press", "", None, 7, ""),
            ("campaign", "job", "Campaign", "drafted", "", "Cookbook editor", "Example Press", "", 15, 8,
             "Attach two samples"),
            ("jobs", "job", "Job finder", "closed", "lost", "Market stall lead", "Sample Market", "", -20, 4, ""),
        ]
        return [{"src": src, "area": area, "group": grp, "stage": st, "outcome": oc, "step": step, "id": f"opp-{i}",
                 "title": t, "org": o, "kind": src, "amount": amt, "deadline": self._day(d), "deadline_note": "",
                 "url": "https://example.org/opportunity", "fit": "good", "score": sc, "when": self._day(-2),
                 "note": "Sample entry.", "flags": [], "folder": "",
                 "subs": [{"text": "Outline", "done": True}, {"text": "Budget", "done": False}], "dropped": False}
                for i, (src, area, grp, st, oc, t, o, amt, d, sc, step) in enumerate(rows, 1)]

    # -- payloads
    def _career(self):
        opps = [o for o in self.opps if o["area"] == "opportunity"]
        groups = []
        for name in ["Study", "Fellowships", "Grants & prizes", "Events"]:
            g = [o for o in opps if o["group"] == name]
            groups.append({"name": name, "open": sum(o["stage"] in ("todo", "drafted", "needs") for o in g),
                           "submitted": sum(o["stage"] == "submitted" for o in g),
                           "waiting": sum(o["stage"] == "needs" for o in g),
                           "won": sum(o["outcome"] == "won" for o in g)})
        steps = [{"text": t, "due": self._day(d), "done": dn, "proof": pr, "group": g, "phase": ph,
                  "decision": dec, "overdue": not dn and d is not None and d < 0}
                 for t, d, dn, pr, g, ph, dec in [
                     ("Bake for ten strangers", -60, True, "Ten feedback cards", "Practice", "First 30 days", False),
                     ("Publish one recipe", -20, True, "Link on the site", "Practice", "First 30 days", False),
                     ("Pass food hygiene level 2", -3, False, "Certificate", "Courses", "First 30 days", False),
                     ("Host one workshop", 25, False, "Photos and sign-up sheet", "Practice", "By spring", False),
                     ("Choose teaching or testing", 50, False, "", "Direction", "By spring", True)]]
        return {
            "opps": {"goal": 50, "submitted": 14, "campaign_submitted": 12, "open": 3, "waiting": 1, "due30": 3,
                     "progress": 1, "won": 1, "lost": 2, "groups": groups,
                     "weeks": [0, 0, 1, 0, 2, 1, 0, 1, 2, 3, 1, 3]},
            "jobs": {"goal": 40, "submitted": 21, "campaign_submitted": 18, "waiting": 1, "drafted": 1, "matches": 6,
                     "sources": [{"name": "Example Jobs", "count": 4}, {"name": "Sample Board", "count": 2}],
                     "weeks": [1, 0, 2, 1, 3, 2, 1, 4, 2, 1, 3, 1],
                     "ladder": {"status": ["Two of five steps done"], "steps": steps,
                                "done": sum(s["done"] for s in steps), "total": len(steps),
                                "overdue": sum(s["overdue"] for s in steps)},
                     "upskilling": [
                         {"title": "Food hygiene level 2", "cost": "$20", "hours": "6", "track": "Baking",
                          "state": "overdue", "due": self._day(-3)},
                         {"title": "Teaching a small group", "cost": "$0", "hours": "4-6", "track": "Workshops",
                          "state": "planned", "due": self._day(30)}],
                     "freelance": [{"name": "Example Gigs", "submitted": 3, "waiting": 1, "note": "Profile is live",
                                    "pay": "$25/h", "last": self._day(-5)}],
                     "metrics": [{"name": "Workshops hosted", "baseline": "0", "target": "3"}]}}

    def summary(self, full=False):
        career = self._career()
        ladder = career["jobs"]["ladder"]
        keys = ("goal", "submitted", "campaign_submitted", "waiting", "due30", "progress", "won")
        jobs = {k: career["jobs"][k] for k in ("goal", "submitted", "campaign_submitted", "waiting", "drafted")}
        jobs.update(ladder_done=ladder["done"], ladder_total=ladder["total"], ladder_overdue=ladder["overdue"],
                    next=next(({"text": s["text"], "due": s["due"]} for s in ladder["steps"] if not s["done"]), None))
        tally = []
        for cat in ("Research", "Publications", "Ventures"):
            of = [t["status"] for t in self.tracks if t["category"] == cat]
            tally.append({"category": cat, "total": len(of), "status": {s: of.count(s) for s in set(of)}})
        out = {
            "generated": time.time() - 90, "age": 90, "stale": False, "building": False, "build_seconds": 1.4,
            "errors": {}, "attention": self.attention, "attention_hidden": len(self.hidden),
            "urgent": sum(a["priority"] == "high" for a in self.attention), "held": len(self.held),
            "tracks": tally, "career": {"opps": {k: career["opps"][k] for k in keys}, "jobs": jobs},
            "funnels": {"grants": [], "jobs": [], "campaign": []}, "goals": {"campaign": 40, "opps": 50},
            "counts": {"projects": len(self.tracks), "active_week": 4, "live": 1, "opps_open": 5, "submitted": 4,
                       "papers": 2},
        }
        if full:
            out.update(
                projects=self.tracks, held=self.held, unfiled=[], opps=self.opps, career=career, tasks=[],
                stages=STAGES, theme_order=["Research", "Publications", "Ventures"], today=self._day(0),
                papers=[{"title": t, "path": f"{self.home}/projects/{p}/{f}", "project": p, "track": p, "stage": s,
                         "inferred": False, "last": time.time() - a, "files": 1}
                        for t, p, f, s, a in [
                            ("A note on oven humidity", "oven-note", "humidity.md", "Draft", 33 * DAY),
                            ("A field guide to balcony herbs", "herb-guide", "herbs.md", "Under review", DAY)]],
                dossiers=[{"cat": "Reference", "name": "Garden handbook", "path": f"{self.home}/projects/garden-notes",
                           "files": 3, "last": time.time() - DAY}])
        return out

    def graph(self):
        nodes = [{"id": f"p:{t['id']}", "label": t["name"], "type": "track", "theme": t["category"],
                  "last": t["last"], "info": t["reason"], "status": t["status"], "ref": t["id"], "path": t["path"]}
                 for t in self.tracks]
        for o in self.opps:
            if o["area"] == "opportunity" and o["stage"] != "closed":
                nodes.append({"id": f"o:{o['id']}", "label": o["title"], "type": "application", "theme": "Applications",
                              "last": self.now - 2 * DAY, "info": o["org"], "status": None, "ref": None, "path": None})
        for name in ("Crumb scores", "Potting mix", "Humidity readings", "Reader list"):
            f = name.lower().replace(" ", "-") + ".md"
            nodes.append({"id": f"n:{f}", "label": name, "type": "note", "theme": "Notes", "last": self.now - 6 * DAY,
                          "info": "Note", "status": None, "ref": None, "path": f"{self.home}/notes/{f}"})
        edges = [{"a": a, "b": b, "why": w} for a, b, w in [
            ("p:sourdough", "p:oven-note", "Same oven data"),
            ("p:sourdough", "p:tasting-panel", "Shared scoring sheet"),
            ("p:sourdough", "n:crumb-scores.md", "Mentioned in the note"),
            ("p:tasting-panel", "n:crumb-scores.md", "Mentioned in the note"),
            ("p:oven-note", "n:humidity-readings.md", "Mentioned in the note"),
            ("p:balcony-soil", "n:potting-mix.md", "Mentioned in the note"),
            ("p:balcony-soil", "o:opp-1", "Named in the application"),
            ("p:balcony-soil", "o:opp-2", "Named in the application"),
            ("p:herb-guide", "o:opp-7", "Named in the application"),
            ("p:herb-guide", "p:recipe-press", "Same publisher list"),
            ("p:recipe-press", "n:reader-list.md", "Mentioned in the note"),
            ("p:sourdough", "o:opp-4", "Named in the application"),
            ("p:sourdough", "o:opp-6", "Named in the application")]]
        return {"nodes": nodes, "edges": edges + self.links, "suggested": self.suggested}

    # -- actions. Each returns None when there is nothing with that id.
    def act(self, item_id, action):
        def take(rows):
            row = next((r for r in rows if r["id"] == item_id), None)
            if row:
                rows.remove(row)
            return row
        if action == "restore-all":
            self.attention += self.hidden.values()
            self.hidden.clear()
            return True
        if action == "restore":
            row = self.hidden.pop(item_id, None)
            if row:
                self.attention.append(row)
        elif action == "keep":
            row = take(self.held)
            if row:
                self.attention.append({**row, "kept": True})
        elif action == "unkeep":
            row = take(self.attention)
            if row:
                self.held.append({k: v for k, v in row.items() if k != "kept"})
        elif action in ("dismiss", "snooze"):
            row = take(self.attention) or take(self.held)
            if row:
                self.hidden[item_id] = row
        else:
            return None
        return True if row else None

    def link(self, a, b, note="", reject=False):
        ids = {n["id"] for n in self.graph()["nodes"]}
        if a == b or not {a, b} <= ids:
            return None
        self.suggested = [s for s in self.suggested if {s["a"], s["b"]} != {a, b}]
        link_id = f"link-{next(self.link_ids)}"
        if not reject:
            self.links.append({"id": link_id, "a": a, "b": b, "why": note or "Linked by you", "mine": True})
        return link_id

    def unlink(self, link_id):
        before = len(self.links)
        self.links = [l for l in self.links if l["id"] != link_id]
        return len(self.links) < before
