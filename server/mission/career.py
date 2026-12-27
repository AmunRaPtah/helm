"""Application career and jobs: what was sent, what came back, and the ladder in between."""
import os
import re
import sqlite3
from collections import Counter

from common import CAREER, CAMPAIGN, MONTHS, OPEN_STAGES, PROJ, TODAY, clash, clean, clip, days_to, dt, iso, norm, ro, stamp, weeks

OPP_DB = CAREER + "/campaign-500/w/campaign.db"
PLAN = PROJ + "/career-ladder/plan"
GROUPS = ["Study", "Fellowships", "Grants & prizes", "Accelerators", "Events", "Other"]


def group_of(kind, title=""):
    k, t = (kind or "").lower(), (title or "").lower()
    if k in ("phd", "msc") or "scholarship" in k or "studentship" in k:
        return "Study"
    if k in ("accelerator", "studio", "incubator") or re.search(r"accelerator|incubator|founder studio", k + " " + t):
        return "Accelerators"
    if k in ("conference", "school", "travel-grant", "hackathon", "competition") or re.search(
            r"summer (school|program)|conference|hackathon|workshop", k + " " + t):
        return "Events"
    if "fellowship" in k and "/" not in k or "fellow" in t:
        return "Fellowships"
    if re.search(r"grant|award|prize|credits|challenge|fund", k + " " + t):
        return "Grants & prizes"
    return "Other"


GOOD = r"awarded|won|shortlisted|finalists?|selected|accepted|received|offer (?:accepted|received)|proposals? accepted"
# still to come, or only possible: "to be awarded in May", "not yet shortlisted", "if selected"
PENDING = (r"\b(?:(?:to|will|would|can|could|may|might|should) be|(?:is|are) being|if|once|when|until|not yet(?: been)?"
           r"|not been)(?: \w+)? (?:" + GOOD + r")\b|\bnot (?:" + GOOD + r") yet\b")


def outcome_of(text, stage):
    """won | progress | lost | '' from what was written down, never guessed."""
    s = clean(text).lower().replace("n't", " not")
    s = re.sub(PENDING, " ", s)
    lost = re.search(r"(?<!not )\brejected\b|unsuccessful|declined by|\bnot (been )?(selected|shortlisted|awarded|a finalist)\b"
                     r"|\b(not|never) won\b", s)
    s = re.sub(r"\b(not|never|no)( \w+)? (" + GOOD + ")", " ", s)
    won = re.search(r"offer accepted|proposals? accepted|\bawarded\b|\bwon\b|offer received", s)
    if lost or won:
        return "" if lost and won else "lost" if lost else "won"  # both: two rounds in one note
    if stage != "closed" and re.search(r"passed stage|shortlisted|interview (booked|invited|scheduled)|finalist", s):
        return "progress"
    return ""


def opportunity_campaign():
    res = {"items": [], "error": None, "goal": 500, "skipped": 0}
    if not os.path.isfile(OPP_DB) or not os.path.getsize(OPP_DB):
        res["error"] = "opportunity campaign database not found"
        return res
    try:
        c = ro(OPP_DB)
        queue = {r["key"]: r for r in c.execute("select key,url,deadline from queue")}
        latest = {}
        for r in c.execute("select * from results order by id"):
            old = latest.get(r["key"])
            if not (old and old["status"] == "submitted"):  # a submission is never undone by a later note
                latest[r["key"]] = r
        c.close()
    except sqlite3.Error as e:
        res["error"] = str(e)[:200]
        return res
    stage = {"submitted": "submitted", "needs_user": "needs", "failed": "needs"}
    for key, r in latest.items():
        if r["status"] not in stage:
            res["skipped"] += r["status"] == "skipped"
            continue
        q = queue.get(key)
        flags = []
        if str(r["reviewed"] or "").lower().startswith("problem"):
            flags.append("review found a problem")
        if r["status"] == "failed":
            flags.append("submission failed")
        res["items"].append({
            "src": "opps500", "stage": stage[r["status"]], "id": "op-" + re.sub(r"[^a-z0-9]+", "-", key.lower())[:80],
            "title": clip(r["name"], 140), "org": "", "kind": r["kind"] or "", "amount": "",
            "deadline": iso(r["deadline"]) or iso(q["deadline"] if q else None), "deadline_note": "",
            "url": r["url"] or (q["url"] if q else "") or "", "fit": "", "score": 0, "when": (r["at"] or "")[:10],
            "step": clip(r["his_step"], 600), "note": clip(r["reviewed"] if flags[:1] == ["review found a problem"]
                                                           else r["note"], 500),
            "flags": flags, "folder": "", "subs": [], "dropped": False})
    return res


def merge(items):
    """One row per opportunity. The further-along copy wins and keeps the other's detail."""
    order = {"closed": 5, "submitted": 4, "needs": 3, "drafted": 2, "todo": 1, "overdue": 0}

    def rank(o):  # an open copy whose date has gone must not hide one that is still open
        late = o["stage"] in OPEN_STAGES and (days_to(o["deadline"]) or 0) < 0
        return 0 if late else order[o["stage"]]

    out, seen = [], {}
    for o in items:
        o.setdefault("step", "")
        o["area"] = "job" if o["src"] in ("jobs", "campaign") else "opportunity"
        o["group"] = "Jobs" if o["area"] == "job" else group_of(o["kind"], o["title"])
        o["outcome"] = outcome_of(o.pop("raw", "") or o.get("note", ""), o["stage"])
        k = (o["area"], norm(o["org"] + " " + o["title"] if o["area"] == "job" else o["title"]))
        prev = next((p for p in seen.get(k, []) if not clash(p, o)), None) if len(k[1]) >= 8 else None
        if prev is None:
            seen.setdefault(k, []).append(o)
            out.append(o)
            continue
        if rank(o) > rank(prev):
            o, prev = dict(o), prev
            for f, v in list(prev.items()):
                if not o.get(f):
                    o[f] = v
            prev.clear()
            prev.update(o)
        else:
            for f, v in o.items():
                if not prev.get(f):
                    prev[f] = v
    return out


def opportunity_dashboard(opps, live, goal):
    """opps: everything, for what was sent and how it ended. live: without expired rows, for what is open."""
    mine = [o for o in opps if o["area"] == "opportunity" and o["kind"] != "Admin"]
    live = [o for o in live if o["area"] == "opportunity" and o["kind"] != "Admin" and o["stage"] not in ("submitted", "closed")]
    sent = [o for o in mine if o["stage"] == "submitted" or o["outcome"] in ("won", "lost")]
    groups = []
    for g in GROUPS:
        rows = [o for o in mine if o["group"] == g]
        if rows:
            groups.append({"name": g, "open": sum(o["group"] == g for o in live), "submitted": sum(o["group"] == g for o in sent),
                           "waiting": sum(o["group"] == g and o["stage"] == "needs" for o in live),
                           "won": sum(o["outcome"] == "won" for o in rows)})
    return {"goal": goal, "submitted": len(sent),
            "campaign_submitted": sum(o["src"] == "opps500" and o["stage"] == "submitted" for o in mine),
            "open": len(live), "waiting": sum(o["stage"] == "needs" for o in live),
            "due30": sum(1 for o in live if days_to(o["deadline"]) is not None and 0 <= days_to(o["deadline"]) <= 30),
            "progress": sum(o["outcome"] == "progress" for o in mine), "won": sum(o["outcome"] == "won" for o in mine),
            "lost": sum(o["outcome"] == "lost" for o in mine),
            "groups": groups, "weeks": weeks([stamp(o["when"]) for o in sent if o["when"]])}


# ---------------------------------------------------------------- jobs
def _read(name):
    try:
        with open(os.path.join(PLAN, name), encoding="utf-8", errors="replace") as f:
            return f.read()
    except OSError:
        return ""


def _table(text, head):
    """Rows of the first table under a heading that contains `head`."""
    m = re.search(r"^## [^\n]*" + re.escape(head) + r"[^\n]*\n(.*?)(?=^## |\Z)", text, re.M | re.S | re.I)
    rows = [[clean(c) for c in l.strip().strip("|").split("|")]
            for l in (m.group(1).splitlines() if m else []) if l.startswith("|")]
    return [r for r in rows[1:] if not set("".join(r)) <= {"-", ":", " "}]


def ladder(text=None):
    """TRACKER.md: dated steps with their proof."""
    text = _read("TRACKER.md") if text is None else text
    steps, status, phase, group, start = [], [], "", "", None
    year = TODAY.year
    m = re.search(r"Week 1 starts \w+ (\d{4})-", text)
    if m:
        year = int(m.group(1))
    in_status = False
    for line in text.splitlines():
        h = re.match(r"^(##+)\s+(.*)$", line)
        if h:
            title = clean(h.group(2))
            in_status = title.lower().startswith("status")
            if len(h.group(1)) == 2:
                phase, group = title, title
            else:
                group = title
            start = _day(title, year, None)
            continue
        if in_status and line.startswith("- "):
            status.append(clip(line[2:], 260))
        i = re.match(r"^\s*- \[([ xX])\]\s+(.*)$", line)
        if not i:
            continue
        body = clean(i.group(2))
        due = None
        d = re.match(r"^((?:Mon|Tue|Wed|Thu|Fri|Sat|Sun)[a-z]*\s+\d{1,2}(?:\s+[A-Z][a-z]{2})?)(?:\s+\d{1,2}:\d{2})?[^:.]{0,14}[:.]\s*", body)
        if d:
            due = _day(d.group(1), year, start)
            body = body[d.end():]
        done = i.group(1) != " "
        call = bool(re.search(r"\bhis call\b", body, re.I))
        text_, _, proof = body.partition(" - ") if done else (body, "", "")
        steps.append({"text": clip(re.sub(r"[:,]?\s*his call\.?", "", text_, flags=re.I), 220), "due": due,
                      "done": done, "proof": clip(proof, 160), "group": group, "phase": phase, "decision": call,
                      "overdue": bool(due and not done and due < TODAY.isoformat())})
    return {"status": status[:6], "steps": steps, "done": sum(s["done"] for s in steps), "total": len(steps),
            "overdue": sum(s["overdue"] for s in steps)}


def _day(text, year, start):
    m = re.search(r"(\d{1,2})(?:\s*-\s*\d{1,2})?\s+(" + "|".join(MONTHS) + r")", text, re.I) or \
        re.search(r"\b[A-Z][a-z]{2}\s+(\d{1,2})()\b", text)
    if not m:
        return None
    day, mon = int(m.group(1)), MONTHS.get((m.group(2) or "").lower())
    base = dt.date.fromisoformat(start) if start else None
    if mon is None:
        if not base:
            return None
        mon = base.month + (day < base.day - 7)  # "Sat 2" inside a week that began on 28 Dec
        year = base.year
        if mon == 13:
            mon, year = 1, year + 1
    elif mon < 7 and TODAY.year == year and MONTHS["jul"] <= TODAY.month:
        year += 1
    elif mon < 7 and TODAY.year > year:
        year = TODAY.year
    try:
        return dt.date(year, mon, day).isoformat()
    except ValueError:
        return None


def upskilling(steps):
    out = []
    for r in _table(_read("PLAN.md"), "Upskilling"):
        if len(r) < 5:
            continue
        words = {w for w in re.findall(r"[a-z0-9]+", r[1].lower()) if len(w) > 2} - {"the", "and", "intro", "after", "day"}
        best, hit = 0, None
        for s in steps:
            n = len(words & set(re.findall(r"[a-z0-9]+", s["text"].lower())))
            if n > best:
                best, hit = n, s
        if best < min(2, len(words)):
            hit = None
        state = "done" if hit and hit["done"] else "overdue" if hit and hit["overdue"] else "planned" if hit else "later"
        out.append({"title": re.sub(r"\s*\((after|audit|CQI|second)[^)]*\)", "", r[1]), "cost": clip(r[2], 60),
                    "hours": clip(r[3], 40), "track": r[4], "state": state, "due": hit["due"] if hit else None})
    return out


PLATFORMS = {"turing": "Turing", "mercor": "Mercor", "micro1": "micro1", "meridial": "Meridial (Invisible)",
             "invisible": "Meridial (Invisible)", "rise data": "Rise Data Labs", "welo": "Welo Data",
             "opentrain": "OpenTrain", "mindrift": "Mindrift", "alignerr": "Alignerr", "rustlabs": "RustLabs",
             "dataannotation": "DataAnnotation", "prolific": "Prolific", "snorkel": "Snorkel", "rws": "RWS TrainAI"}


def platform_of(name):
    n = (name or "").lower()
    return next((label for k, label in PLATFORMS.items() if re.search(r"\b" + re.escape(k), n)), None)


def freelancing(items):
    m = re.search(r"^## [^\n]*Income bridge.*?(?=^## |\Z)", _read("PLAN.md"), re.M | re.S)
    notes = {}
    for line in (m.group(0).splitlines() if m else []):
        r = re.match(r"^\d+\.\s+\*\*(.+?):?\*\*:?\s*(.*)$", line)
        if r and platform_of(r.group(1)):
            notes[platform_of(r.group(1))] = clip(re.sub(r"\s*\([^()]*(§|\.jsonl|audit|\.csv)[^()]*\)", "", r.group(2)), 260)
    out = {n: {"name": n, "submitted": 0, "waiting": 0, "note": t, "pay": "", "last": ""} for n, t in notes.items()}
    for o in items:
        n = platform_of(o["org"])
        if not n:
            continue
        e = out.setdefault(n, {"name": n, "submitted": 0, "waiting": 0, "note": "", "pay": "", "last": ""})
        e["submitted"] += o["stage"] == "submitted"
        e["waiting"] += o["stage"] == "needs"
        e["pay"] = e["pay"] or o["amount"]
        e["last"] = max(e["last"], str(o["when"])[:10])
    order = list(notes)
    return sorted(out.values(), key=lambda e: (order.index(e["name"]) if e["name"] in order else 99, -e["submitted"]))


def jobs_dashboard(opps, goal):
    mine = [o for o in opps if o["area"] == "job"]
    sent = [o for o in mine if o["stage"] == "submitted"]
    lad = ladder()
    src = Counter("Job campaign" if o["src"] == "campaign" else "JobFinder" for o in sent)
    metrics = [{"name": clip(r[1], 120), "baseline": clip(r[2], 120), "target": clip(r[3], 140)}
               for r in _table(_read("PLAN.md"), "Metrics dashboard") if len(r) >= 4]
    return {"goal": goal, "submitted": len(sent), "campaign_submitted": src["Job campaign"],
            "waiting": sum(o["stage"] == "needs" for o in mine), "drafted": sum(o["stage"] == "drafted" for o in mine),
            "matches": sum(o["stage"] == "todo" for o in mine),
            "sources": [{"name": k, "count": v} for k, v in src.most_common()],
            "weeks": weeks([stamp(o["when"]) for o in sent if o["when"]]),
            "ladder": lad, "upskilling": upskilling(lad["steps"]), "freelance": freelancing(mine), "metrics": metrics}
