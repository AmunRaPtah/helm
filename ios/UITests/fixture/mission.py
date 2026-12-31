"""Invented Mission data for the UI checks. Same shape as PROTOCOL.md "Mission (command centre)"."""
from __future__ import annotations

import itertools
import time

DAY = 86400
HOUR = 3600
MIN = 60
STAGES = ["Idea", "Analysis", "Draft", "Preprint", "Submission package", "Under review", "Published"]


KIND_LABEL = {"task": "To-do", "opps500": "Application", "checklist": "Checklist", "grants": "Grant", "jobs": "Job",
              "campaign": "Job", "work": "Decision", "ladder": "Career ladder"}
RANK = {"high": 0, "medium": 1, "low": 2}
FAR = "9999-12-31"


class Mission:
    def __init__(self, now: float, home: str, sessions: dict):
        self.now, self.home, self.sessions = now, home, sessions
        self.hidden: dict[str, dict] = {}
        self.link_ids = itertools.count(1)
        self.calendar_key = "k3y0fixture"
        # kind, priority, title, org, due in days, stage, ref, why, next step, minutes, track, who, blocker
        self.attention = [{**self._row(i, *r[:-2]), "who": r[-2], "blocker": r[-1]} for i, r in enumerate([
            ("grants", "high", "Community garden mini-grant closes", "Example Foundation", 0, "drafted", "opp-2",
             "Open to anyone with a plot, no fee, closes tonight", "Add the budget table and send", 45, None,
             "agent", ""),
            ("jobs", "high", "Record the workshop intro", "Sample Society", 1, "needs", "opp-5",
             "They shortlist from a two-minute video", "Record two minutes on why you teach", 30, None,
             "you", "Video"),
            ("task", "high", "Send the herb guide back to the editor", "Example Press", 1, "", "",
             "The editor asked for two figure changes", "Replace figures 2 and 4", 55, "herb-guide", "you", ""),
            ("campaign", "medium", "Cookbook editor application", "Example Press", 1, "drafted", "opp-9",
             "They stop reading once they have enough", "Attach two samples and send", 10, None, "agent", ""),
            ("checklist", "medium", "Back up the photo gallery", "", 3, "todo", "",
             "The last copy is a month old", "Run the backup and check it opens", 15, None, "agent", ""),
            ("ladder", "medium", "Finish the food hygiene course", "Example College", 5, "", "",
             "Needed for the workshop role", "Do modules 3 and 4, then the test", 120, None, "you", "Test"),
            ("opps500", "medium", "Seed swap stall application", "Example Club", 6, "todo", "",
             "Stallholders get a free table", "Send a title and three lines", 20, None, "agent", ""),
            ("task", "low", "Renew the allotment membership", "Sample Allotments", 12, "", "",
             "Lapses at the end of the month", "Pay the fee online", 10, None, "you", "Payment"),
            ("grants", "low", "Neighbourhood green spaces fund", "Example Foundation", 20, "todo", "opp-1",
             "Covers soil and planters", "Draft the plan for the shared bed", 90, "balcony-soil", "agent", ""),
            ("ladder", "low", "Host one workshop", "", 25, "", "",
             "The second step on the ladder", "Pick a date and a room", None, None, "you", ""),
            ("task", "low", "Order seed labels", "", None, "", "",
             "", "Pick a size that fits the trays", None, "balcony-soil", "you", ""),
        ], 1)]
        # Decisions: what a session left waiting on the user. id, track, list, goal, asked, question
        for i, track, name, lst, goal, asked, text in [
            (21, "sourdough", "Sourdough timing", "sourdough-trials",
             "Find the proofing time that gives the most open crumb", 3 * HOUR,
             "Use the stoneground blend for the second bake? It has more protein, but the first bake used strong "
             "white, so the two would no longer be like for like."),
            (22, "recipe-press", "Recipe Press", "cover-test",
             "Test the cover with 10 readers before ordering a print run", 26 * HOUR,
             "Print 10 test covers at the copy shop for about $18?"),
            (23, None, "Garden notes", "garden-notes",
             "Keep one place for what was watered and when", 4 * DAY,
             "Move the watering log into the tracker, or keep the spreadsheet?"),
        ]:
            self.attention.append({
                **self._row(i, "work", "medium", f"{name}: {text[:110]}", "", None, "", f"ws:{lst}:{i:08x}",
                            "", "", None, track),
                "body": text, "url": "", "who": "you", "blocker": "Decision", "list": lst, "context": goal,
                "asked": int(now - asked)})
        # Rows and tracks handed to an agent: id (or t:<track>) -> the chat that took it.
        self.chats = {
            "att-4": {"sid": "demo-running", "at": int(now - 25 * MIN), "title": "Cookbook editor application"},
            "t:recipe-press": {"sid": "demo-many", "at": int(now - 2 * HOUR), "title": "Recipe Press"},
            "att-90": {"sid": "demo-done", "at": int(now - 3 * HOUR),
                       "title": "Balcony soil mixes: Repeat the soak test with the new mix?",
                       "answer": "Yes, but only two pots"},
        }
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
                "needs": [{"text": a["title"], "due": a["due"]} for a in self.attention
                          if a["track"] == tid and a["kind"] != "work"],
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
        rows = [self._decorate(a) for a in self.attention]
        todo = [a for a in rows if a["kind"] != "work"]
        plan = {"due_today": sum(1 for a in todo if a["due"] and a["due"] <= self._day(0)),
                "decisions": len(rows) - len(todo), "yours": sum(a["who"] == "you" for a in todo),
                "agents_running": sum(a["chat"]["state"] in ("running", "starting") for a in self._agents())}
        plan["badge"] = plan["due_today"] + plan["decisions"]
        out = {
            **self._meta(), "build_seconds": 1.4, "plan": plan,
            "attention": rows, "attention_hidden": len(self.hidden),
            "urgent": sum(a["priority"] == "high" for a in self.attention), "held": len(self.held),
            "tracks": tally, "career": {"opps": {k: career["opps"][k] for k in keys}, "jobs": jobs},
            "funnels": {"grants": [], "jobs": [], "campaign": []}, "goals": {"campaign": 40, "opps": 50},
            "counts": {"projects": len(self.tracks), "active_week": 4, "live": 1, "opps_open": 5, "submitted": 4,
                       "papers": 2},
        }
        if full:
            out.update(
                projects=[{**t, "chat": self._chat("t:" + t["id"])} for t in self.tracks], held=self.held, unfiled=[], opps=self.opps, career=career, tasks=[],
                stages=STAGES, theme_order=["Research", "Publications", "Ventures"], today=self._day(0),
                papers=[{"title": t, "path": f"{self.home}/projects/{p}/{f}", "project": p, "track": p, "stage": s,
                         "inferred": False, "last": time.time() - a, "files": 1}
                        for t, p, f, s, a in [
                            ("A note on oven humidity", "oven-note", "humidity.md", "Draft", 33 * DAY),
                            ("A field guide to balcony herbs", "herb-guide", "herbs.md", "Under review", DAY)]],
                dossiers=[{"cat": "Reference", "name": "Garden handbook", "path": f"{self.home}/projects/garden-notes",
                           "files": 3, "last": time.time() - DAY}])
        return out

    # -- today (helmd/mission_plan.py, with the same rules)
    def _meta(self):
        return {"generated": time.time() - 90, "age": 90, "stale": False, "building": False, "errors": {}}

    def _chat(self, key):
        meta = self.sessions.get((self.chats.get(key) or {}).get("sid"))
        return meta and {k: meta[k] for k in ("id", "state", "title", "updated", "harness")}

    def _decorate(self, row):
        return {**row, "chat": self._chat(row["id"])}

    def _agents(self):
        titles = {a["id"]: a["title"] for a in self.attention}
        out = [{"item": key, "title": titles.get(key) or c["title"], "answer": c.get("answer", ""),
                "started": c["at"], "chat": self._chat(key)} for key, c in self.chats.items() if self._chat(key)]
        return sorted(out, key=lambda a: (a["chat"]["state"] not in ("running", "starting"), -a["chat"]["updated"]))

    def _moved(self):
        names = {t["id"]: t["name"] for t in self.tracks}
        return [{"at": int(time.time() - age), "text": text, "kind": kind, "track": track,
                 "name": names.get(track) or name}
                for age, text, kind, track, name in [
                    (30 * MIN, "Figure 2 redrawn with the new leaf shapes", "commit", "herb-guide", ""),
                    (2 * HOUR, "Crumb scores for the first bake written up", "done", "sourdough", ""),
                    (3 * HOUR, "Caption list checked against the figures", "commit", "herb-guide", ""),
                    (5 * HOUR, "Cover mock-up exported for the test print", "commit", "recipe-press", ""),
                    (20 * HOUR, "Garden show talk", "submitted", None, "Applications"),
                    (26 * HOUR, "Recipe tester", "submitted", None, "Jobs"),
                    (28 * HOUR, "Second proofing run logged", "commit", "sourdough", "")]]

    def _days(self, rows):
        days = {}
        for r in rows:
            if r["due"] and self._day(0) <= r["due"] <= self._day(21):
                days.setdefault(r["due"], []).append({k: r[k] for k in ("id", "title", "kind", "who", "priority",
                                                                         "track")})
        for t in self.tracks:
            if t["due"] and self._day(0) <= t["due"] <= self._day(21) and t["status"] not in ("done", "paused"):
                days.setdefault(t["due"], []).append({
                    "id": t["id"], "title": f"{t['name']}: {t['next'] or 'milestone'}", "kind": "milestone",
                    "who": "you", "priority": "medium", "track": t["id"]})
        day0 = time.mktime(time.strptime(self._day(0), "%Y-%m-%d"))
        return [{"date": d, "left": round((time.mktime(time.strptime(d, "%Y-%m-%d")) - day0) / DAY),
                 "items": days[d]} for d in sorted(days)]

    def _pace(self):
        out = {}
        for key, b in self._career().items():
            weeks, left = b["weeks"], max(0, b["goal"] - b["submitted"])
            avg = round(sum(weeks[-4:]) / 4, 1)
            out[key] = {"submitted": b["submitted"], "goal": b["goal"], "this_week": weeks[-1],
                        "last_week": weeks[-2], "avg4": avg, "weeks_left": int(-(-left // avg)) if avg and left else None,
                        "waiting": b["waiting"]}
        return out

    def plan(self):
        rows = [self._decorate(a) for a in self.attention]
        todo = sorted((r for r in rows if r["kind"] != "work"), key=lambda r: (r["due"] or FAR, RANK[r["priority"]]))
        decisions = sorted((r for r in rows if r["kind"] == "work"), key=lambda r: -r["asked"])
        focus = [r for r in todo if r["due"] and r["due"] <= self._day(1)][:6]
        if len(focus) < 3:
            rest = sorted((r for r in todo if r not in focus), key=lambda r: (RANK[r["priority"]], r["due"] or FAR))
            focus += rest[:3 - len(focus)]
        week = [r for r in todo if r not in focus and r["due"] and r["due"] <= self._day(7)]
        later = [r for r in todo if r not in focus and r not in week]
        agents = self._agents()
        today = sum(1 for r in focus if r["due"] and r["due"] <= self._day(0))
        running = sum(a["chat"]["state"] in ("running", "starting") for a in agents)
        parts = [f"{today} due today"] if today else []
        if not today and focus and focus[0]["due"]:
            parts.append("Next deadline tomorrow")
        if decisions:
            parts.append(f"{len(decisions)} decision{'' if len(decisions) == 1 else 's'} waiting")
        if running:
            parts.append(f"{running} agent{'' if running == 1 else 's'} working")
        known = [r["effort"] for r in focus if r["effort"]]
        return {**self._meta(), "date": self._day(0),
                "headline": ", ".join(parts) or "Nothing needs you today",
                "focus": focus, "week": week, "later": later, "decisions": decisions, "agents": agents,
                "moved": self._moved(), "days": self._days(todo + decisions), "pace": self._pace(),
                "load": {"minutes": sum(known), "unknown": len(focus) - len(known)},
                "counts": {"yours": sum(r["who"] == "you" for r in todo),
                           "agent": sum(r["who"] == "agent" for r in todo),
                           "held": len(self.held), "hidden": len(self.hidden)}}

    def row(self, item_id):
        return next((a for a in self.attention if a["id"] == item_id), None)

    def track(self, track_id):
        return next((t for t in self.tracks if t["id"] == track_id), None)

    def folder(self, row):
        return f"{self.home}/projects/{row['track']}" if row.get("track") else f"{self.home}/applications"

    @staticmethod
    def prompt(row, answer=""):
        """The first message of a hand-off chat, in the shape helmd writes it."""
        if answer:
            return (f"You asked: {row['body']}\n\nMy answer: {answer}\n\n"
                    "Record it in the work state and carry on from there.")
        lines = [f"Please take this on: {row['title']}" + (f" ({row['org']})" if row["org"] else "") + "."]
        if row["due"]:
            lines.append(f"It is due {row['due']}.")
        if row["action"]:
            lines.append(f"Next step: {row['action']}.")
        if row["why"]:
            lines.append(f"Why it matters: {row['why']}.")
        lines.append("Take it as far as you can. If something only I can do is left, finish the rest first and "
                     "end with one line saying exactly what I need to do.")
        return "\n".join(lines)

    def hand(self, key, sid, title, answer=""):
        self.chats[key] = {"sid": sid, "at": int(time.time()), "title": title}
        if answer:
            self.chats[key]["answer"] = answer
            self.act(key, "dismiss")

    def search(self, q, notes=()):
        words = q.lower().split()[:8]
        if not words:
            return {"q": q, "hits": []}
        hits = []

        def add(weight, kind, title, hay, **more):
            low = title.lower()
            if all(w in f"{low} {hay}".lower() for w in words):
                score = weight + 4 * all(w in low for w in words) + 2 * low.startswith(words[0])
                hits.append((score, {"type": kind, "title": title, **{k: v for k, v in more.items() if v}}))
        for a in self.attention:
            add(6, "decision" if a["kind"] == "work" else "todo", a["title"],
                f"{a['org']} {a['body']} {a['why']} {a['action']}", id=a["id"], sub=KIND_LABEL.get(a["kind"], ""),
                due=a["due"], url=a["url"], track=a["track"])
        for t in self.tracks:
            add(5, "track", t["name"], f"{t['field']} {t['desc']} {t['next']} {t['category']}", id=t["id"],
                sub=f"{t['category']}, {t['status']}", path=t["path"], due=t["due"])
        for o in self.opps:
            add(3 if o["stage"] in ("needs", "todo", "drafted", "overdue") else 2, "opp", o["title"],
                f"{o['org']} {o['group']} {o['note']}", id=o["id"], sub=", ".join(x for x in (o["org"], o["stage"]) if x),
                due=o["deadline"], url=o["url"], folder=o["folder"], area=o["area"])
        full = self.summary(full=True)
        for p in full["papers"]:
            add(4, "paper", p["title"], f"{p['project']} {p['stage']}", path=p["path"], sub=p["stage"],
                track=p["track"])
        for x in full["dossiers"]:
            add(2, "dossier", x["name"], x["cat"], path=x["path"], sub=x["cat"])
        for a in self.held:
            add(1, "held", a["title"], f"{a['org']} {a['reason']}", id=a["id"], sub=a["reason"], due=a["due"],
                url=a["url"])
        for n in notes:
            hits.append((4, {"type": n.get("kind") or "note", "id": n.get("id"), "title": n.get("name") or "",
                             "sub": n.get("snippet") or "", "book": n.get("book")}))
        hits.sort(key=lambda h: (-h[0], h[1].get("due") or FAR, h[1]["title"].lower()))
        return {"q": q, "hits": [h for _, h in hits[:40]]}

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
