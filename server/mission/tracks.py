"""R&D tracks: research, publications and ventures, with evidence of progress or drift.

What counts as a track is curated in ~/.helm/mission/tracks.json (see tracks.example.json).
Folders it does not name are software or personal projects and stay out of Mission.
"""
import os
import re
from collections import Counter
from concurrent.futures import ThreadPoolExecutor

import workstate
from common import (CONF, DAY, MONTHS, NOISE_EXT, NOW, PROJ, ROOT, SKIP, TODAY, clean, clip, days_to, read_json, sh,
                    sources, weeks)

CATEGORIES = ["Research", "Publications", "Ventures"]
ROBOT = re.compile(r"chore: automated|wip: snapshot", re.I)  # backups on a timer are not progress
MOVING, QUIET = 7, 21  # days since the last piece of evidence


def config():
    """The curation, or ValueError when it is damaged: guessing would bring ruled-out items back."""
    c = {"tracks": [], "rule_out": [], "skip": {}, "places": [], **read_json(os.path.join(CONF, "tracks.json"), {})}
    texts = [c["rule_out"], c["places"]] + [t.get("aliases", []) for t in c["tracks"] if isinstance(t, dict)]
    if not (isinstance(c["tracks"], list) and all(isinstance(t, dict) for t in c["tracks"]) and isinstance(c["skip"], dict)
            and all(isinstance(x, list) and all(isinstance(w, str) for w in x) for x in texts)):
        raise ValueError("tracks.json is damaged: a field has the wrong type")
    return c


def portfolio(folder):
    """{division: row} from the venture portfolio table."""
    out = {}
    try:
        with open(folder + "/PORTFOLIO.md", encoding="utf-8", errors="replace") as f:
            lines = f.readlines()
    except OSError:
        return out
    for line in lines:
        cells = [clean(c) for c in line.strip().strip("|").split("|")]
        if not line.startswith("|") or len(cells) < 7 or cells[0] in ("Division", "") or set(cells[0]) <= {"-", ":"}:
            continue
        slug, arm, stage, goal, milestone, _owner, health = cells[:7]
        m = re.search(r"\((\d{4}-\d{2}-\d{2})\)\s*$", milestone)
        out[slug] = {"arm": arm, "stage": stage, "goal": goal,
                     "next": re.sub(r"\s*\(\d{4}-\d{2}-\d{2}\)\s*$", "", milestone),
                     "due": m.group(1) if m else None, "health": health}
    return out


def _toplevel(path):
    d = path if os.path.isdir(path) else os.path.dirname(path)
    return sh(["git", "-c", "safe.directory=*", "-C", d, "rev-parse", "--show-toplevel"]) if os.path.isdir(d) else ""


def commits(path):
    """[(epoch, subject)] touching this path, newest first."""
    if not _toplevel(path):
        return []
    d = path if os.path.isdir(path) else os.path.dirname(path)
    raw = sh(["git", "-c", "safe.directory=*", "-C", d, "log", "--no-merges", "--format=%ct%x09%s", "--", path], 40)
    out = []
    for line in raw.splitlines():
        t, _, s = line.partition("\t")
        if t.isdigit() and not ROBOT.match(s):
            out.append((int(t), s))
    return out


def file_stamps(path, cap=4000):
    if os.path.isfile(path):
        return [os.path.getmtime(path)]
    out = []
    for dp, dn, fn in os.walk(path):
        dn[:] = [d for d in dn if d not in SKIP and not d.startswith(".")]
        for f in fn:
            if f.endswith(NOISE_EXT):
                continue
            try:
                out.append(os.path.getmtime(os.path.join(dp, f)))
            except OSError:
                pass
        if len(out) > cap:
            break
    return out


def bulk_hours(per_track):
    """Hours in which files of many unrelated tracks changed at once: a copy or a chmod,
    not work. File dates from those hours are ignored."""
    c = Counter()
    for stamps in per_track:
        for h in {int(t // 3600) for t in stamps}:
            c[h] += 1
    return {h for h, n in c.items() if n >= 8}


def status_of(t, last, due, health, needs, done):
    """(status, reason). The reason always states the evidence."""
    idle = int((NOW - last) // DAY) if last else None
    late = -days_to(due) if days_to(due) is not None else 0
    ago = "no recorded work" if idle is None else "today" if idle == 0 else "%d day%s ago" % (idle, "s"[:idle != 1])
    if t.get("parked"):
        return "paused", t["parked"] if isinstance(t["parked"], str) else "Parked on purpose"
    if done:
        return "done", "Every tracked task is closed"
    if needs:
        return "waiting", clip(needs[0][0], 160)
    if idle is None or idle >= QUIET:
        tail = ", and its milestone is %d days late" % late if late > 0 else ""
        return "quiet", ("Last work %s" % ago if idle is not None else "No recorded work yet") + tail
    if late > 7 and idle > MOVING:
        return "drifting", "Milestone is %d days late. Last work %s" % (late, ago)
    if health.lower().startswith("red"):
        return "drifting", clip(re.sub(r"^red:?\s*", "", health, flags=re.I), 160)
    if idle <= MOVING:
        return "moving", "Last work %s" % ago + (", milestone %d days late" % late if late > 7 else "")
    return "steady", "Last work %s" % ago


def _due(text):
    """A date in a work-state value: ISO, or none."""
    m = re.search(r"\d{4}-\d{2}-\d{2}", str(text or ""))
    return m.group(0) if m else None


def build(papers, stages, cfg, ws):
    ventures = os.path.join(ROOT, sources()["ventures"])
    port = portfolio(ventures)
    ruled = set(cfg.get("rule_out", []))
    defs, claimed_div, claimed_paper = [], set(), set()
    for t in cfg["tracks"]:
        if not t.get("id") or t.get("category") not in CATEGORIES:
            continue
        defs.append(dict(t))
        claimed_div.update(t.get("divisions", []))
        claimed_paper.update(t.get("papers", []))
    # a new division or paper folder becomes a track by itself, so nothing new goes unseen
    ids = {t["id"] for t in defs}
    for slug, row in port.items():
        if slug not in claimed_div and slug not in ruled and slug not in ids:
            defs.append({"id": slug, "label": slug.replace("-", " ").capitalize(), "divisions": [slug], "auto": True,
                         "category": "Research" if row["arm"] == "Institute" else "Ventures"})
    for p in papers:
        rel = os.path.relpath(p["path"], ROOT)
        if rel not in claimed_paper and rel not in ruled:
            slug = "paper-" + re.sub(r"[^a-z0-9]+", "-", p["title"].lower()).strip("-")
            defs.append({"id": slug, "label": p["title"], "category": "Publications", "papers": [rel], "auto": True})
    by_rel = {os.path.relpath(p["path"], ROOT): p for p in papers}

    def gather(t):
        paths = [os.path.join(ROOT, p) for p in t.get("paths", []) + t.get("papers", [])]
        paths += [ventures + "/divisions/" + d for d in t.get("divisions", [])]
        paths = [p for p in paths if os.path.exists(p)]
        log, files = [], []
        for p in paths:
            log += commits(p)
            files += file_stamps(p)
        return paths, sorted(set(log), reverse=True), files

    with ThreadPoolExecutor(max_workers=6) as ex:
        got = list(ex.map(gather, defs))
    bulk = bulk_hours([g[2] for g in got])
    out, used = [], set()
    for t, (paths, log, files) in zip(defs, got):
        files = [f for f in files if int(f // 3600) not in bulk]
        lists = [(n, ws[n]) for n in ws
                 if n in t.get("lists", []) or any(n.startswith(p) for p in t.get("list_prefixes", []))]
        worked = [s for _, e in lists for s in e["stamps"]]
        row = next((port[d] for d in t.get("divisions", []) if d in port), {})
        rels = [r for r in t.get("papers", []) if r in by_rel]
        paper = by_rel[rels[0]] if rels else None
        stage = t.get("stage") or (paper or {}).get("stage") or row.get("stage", "")
        last = max([c[0] for c in log[:1]] + worked + files + [0])
        # one event per commit and note; files count once a day, or a big export looks like a sprint
        events = [c[0] for c in log] + worked + [d * DAY + DAY // 2 for d in {int(f // DAY) for f in files}]
        needs = sorted((n for _, e in lists for n in workstate.needs(e)), key=lambda n: -n[2])
        tasks = [(n, f) for _, e in lists for n, f in e["tasks"].items()]
        n_done = sum(1 for _, f in tasks if f.get("status") == "done")
        n_all = sum(1 for _, f in tasks if f.get("status") != "dropped")
        nxt, due = t.get("next") or row.get("next") or "", t.get("due") or row.get("due")
        if not t.get("next"):  # what sessions recorded is fresher than the portfolio table
            doing = [(f.get("_at", 0), n, f) for _, e in lists for n, f in workstate.open_tasks(e)]
            doing.sort(key=lambda x: (x[2].get("status") != "doing", -x[0]))
            if doing and (doing[0][0] > NOW - 30 * DAY or not nxt):
                nxt, due = doing[0][1], _due(doing[0][2].get("due") or doing[0][2].get("deadline")) or t.get("due")
        done = bool(t.get("done")) or (bool(lists) and all(workstate.closed(e) for _, e in lists)
                                       and not row and not paper and last < NOW - 2 * DAY)
        status, reason = status_of(t, last, due, row.get("health", ""), needs, done)
        recent = [{"at": ts, "text": clip(s, 140), "kind": "commit"} for ts, s in log[:8]]
        recent += [{"at": f.get("_at", 0), "text": clip(n, 140), "kind": f.get("status", "note")} for n, f in tasks]
        recent.sort(key=lambda r: -r["at"])
        path = paths[0] if paths else PROJ
        while path in used:  # older apps list tracks by path; "/a/./b" is the same place as "/a/b"
            path = os.path.join(os.path.dirname(path), ".", os.path.basename(path))
        used.add(path)
        info = t.get("desc") or row.get("goal") or ""
        out.append({
            "id": t["id"], "name": t.get("label") or t["id"], "path": path,
            "paths": paths, "theme": t["category"], "category": t["category"], "field": t.get("field", ""),
            "desc": clip(info, 240), "last": int(last), "commit": log[0][0] if log else 0, "commits": len(log),
            "commits30": sum(1 for c in log if c[0] >= NOW - 30 * DAY), "git": bool(log), "live": [],  # retired
            "status": status, "reason": reason, "stage": stage,
            "stage_index": stages.index(stage) if stage in stages else None,
            "stage_guessed": bool(paper and paper.get("inferred") and not t.get("stage")),
            "next": clip(nxt, 200), "due": due, "health": row.get("health", ""), "weeks": weeks(events),
            "tasks_done": n_done, "tasks_total": n_all, "recent": recent[:10],
            "needs": [{"text": clip(n[0], 400), "due": _due(n[1])} for n in needs[:6]],
            "lists": [n for n, _ in lists], "aliases": t.get("aliases", []), "divisions": t.get("divisions", []),
        })
    order = {"waiting": 0, "drifting": 1, "moving": 2, "steady": 3, "quiet": 4, "paused": 5, "done": 6}
    out.sort(key=lambda t: (CATEGORIES.index(t["category"]), order[t["status"]], -t["last"]))
    return out, unclassified(cfg, defs, ruled)


def unclassified(cfg, defs, ruled):
    """Active folders that nobody has filed as R&D or ruled out."""
    known = {os.path.join(ROOT, p) for t in defs for p in t.get("paths", []) + t.get("papers", [])}
    out = []
    try:
        entries = sorted(os.scandir(PROJ), key=lambda e: e.name.lower())
    except OSError:
        return out
    for e in entries:
        if e.name.startswith(".") or not e.is_dir(follow_symlinks=False) or e.name in ruled:
            continue
        if any(k == e.path or k.startswith(e.path + "/") for k in known):
            continue
        out.append({"name": e.name, "path": e.path})
    return out
