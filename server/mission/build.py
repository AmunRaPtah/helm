#!/usr/bin/env python3
"""Helm Mission: scan the box and write ~/.helm/mission/data.json for helmd to serve.

Read-only towards everything it scans. Run by helm-mission-build.timer (every 15 min)
and on demand by POST /mission/refresh.
"""
import csv
import hashlib
import json
import os
import re
import time
from concurrent.futures import ThreadPoolExecutor

import career
import tracks
import vet
import workstate
from common import (CAMPAIGN, CAREER, CONF, MONTHS, NOW, OPEN_STAGES, OUT, PROJ, ROOT, SKIP, TODAY, clip, dt, iso,
                    read_json, ro, write_json)

GF_DB = PROJ + "/grantfinder/pipeline.db"
JF_DB = PROJ + "/jobfinder/pipeline.db"
JF_CSV = PROJ + "/jobfinder/applications.csv"
STAGES = ["Idea", "Analysis", "Draft", "Preprint", "Submission package", "Under review", "Published"]
VERSION = 3


def load_tags():
    """Paper titles and stages, and the themes chats are grouped by. See tags.example.json."""
    return read_json(os.path.join(CONF, "tags.json"), {})


# ---------------------------------------------------------------- opportunities
def grantfinder():
    res = {"funnel": [], "items": [], "error": None}
    if not os.path.isfile(GF_DB):
        res["error"] = "pipeline.db not found"
        return res
    try:
        c = ro(GF_DB)
        total = c.execute("select count(*) from programs").fetchone()[0]
        st = dict(c.execute("select status,count(*) from programs group by 1").fetchall())
        ps = dict(c.execute("select pipeline_state,count(*) from programs group by 1").fetchall())
        cols = ("p.id,p.program,p.provider,p.type,p.amount,p.deadline_parsed,p.deadline_raw,p.status,"
                "p.pipeline_state,p.profile_fit,p.url,p.track,p.applied_date,p.outcome,"
                "coalesce(s.total_score,0) score")
        base = "select " + cols + " from programs p left join priority_scores s on s.program_id=p.id where "

        def rows(where, tail=""):
            return c.execute(base + where + " " + tail).fetchall()

        def item(r, stage):
            return {
                "src": "grants", "stage": stage, "id": r["id"],
                "title": (r["program"] or "").strip()[:140],
                "org": (r["provider"] or "").strip()[:80],
                "kind": (r["type"] or "").replace("_", " "),
                "amount": (r["amount"] or "").strip()[:70],
                "deadline": r["deadline_parsed"] or None,
                "deadline_note": (r["deadline_raw"] or "")[:60] if not r["deadline_parsed"] else "",
                "url": r["url"] or "", "fit": r["profile_fit"] or "", "score": r["score"],
                "when": r["applied_date"] or "", "note": r["outcome"] or "",
            }

        seen = set()
        sub = rows("p.status='APPLIED' or p.pipeline_state in ('SUBMITTED','APPROVED') "
                   "or coalesce(p.applied_date,'')!='' or coalesce(p.outcome,'')!=''")
        for r in sub:
            seen.add(r["id"])
            res["items"].append(item(r, "closed" if r["outcome"] else "submitted"))
        need = rows(
            "(p.pipeline_state='AWAITING_APPROVAL' "
            "or p.id in (select program_id from autoapply where stage in ('handoff_ready','needs_input','awaiting_approval')) "
            "or p.id in (select program_id from pending_approvals where status='pending')) "
            "and p.status not in ('CLOSED','INELIGIBLE') "
            "and (p.deadline_parsed is null or p.deadline_parsed>=date('now'))",
            "order by score desc limit 60")
        n_need = 0
        for r in need:
            if r["id"] in seen:
                continue
            seen.add(r["id"])
            n_need += 1
            res["items"].append(item(r, "needs"))
        short_where = ("p.status in ('OPEN','UPCOMING','HUMAN_REQUIRED') and p.pipeline_state not in ('STALE','ERROR') "
                       "and upper(coalesce(p.profile_fit,''))='HIGH' and p.deadline_parsed>=date('now')")
        n_short = c.execute("select count(*) from programs p where " + short_where).fetchone()[0]
        for r in rows(short_where, "order by score desc, p.deadline_parsed limit 40"):
            if r["id"] in seen:
                continue
            seen.add(r["id"])
            res["items"].append(item(r, "todo"))
        res["funnel"] = [
            ["Found", total],
            ["Open or upcoming", st.get("OPEN", 0) + st.get("UPCOMING", 0) + st.get("HUMAN_REQUIRED", 0)],
            ["High fit, deadline ahead", n_short],
            ["Waiting on you", n_need],
            ["Submitted", len(sub)],
        ]
        res["states"] = {str(k): v for k, v in ps.items()}
        c.close()
    except Exception as e:
        res["error"] = str(e)[:200]
    return res


def jobfinder():
    res = {"funnel": [], "items": [], "error": None}
    if not os.path.isfile(JF_DB):
        res["error"] = "pipeline.db not found"
        return res
    try:
        c = ro(JF_DB)
        total = c.execute("select count(*) from jobs").fetchone()[0]
        ps = dict(c.execute("select pipeline_state,count(*) from jobs group by 1").fetchall())
        cols = "id,company,title,location,url,profile_fit,priority_score,track,pipeline_state,status,notes"

        def item(r, stage):
            return {
                "src": "jobs", "stage": stage, "id": r["id"],
                "title": (r["title"] or "").strip()[:140], "org": (r["company"] or "").strip()[:80],
                "kind": "job", "amount": "", "deadline": None, "deadline_note": (r["location"] or "")[:50],
                "url": r["url"] or "", "fit": r["profile_fit"] or "", "score": r["priority_score"] or 0,
                "when": "", "note": "",
            }

        def rows(where, tail=""):
            return c.execute("select " + cols + " from jobs where " + where + " " + tail).fetchall()

        sub = rows("pipeline_state='APPLIED' or status='applied'")
        keys = set()
        for r in sub:
            keys.add(((r["company"] or "").lower().strip(), (r["title"] or "").lower().strip()))
            res["items"].append(item(r, "submitted"))
        need = rows("pipeline_state='AWAITING_APPROVAL' or status='queued_for_user'", "order by priority_score desc")
        for r in need:
            res["items"].append(item(r, "needs"))
        drafted = rows("pipeline_state='CV_DRAFTED' and status not in ('applied','queued_for_user')",
                       "order by priority_score desc limit 40")
        for r in drafted:
            res["items"].append(item(r, "drafted"))
        for r in rows("pipeline_state='SCORED' and coalesce(eligibility,'')!='ineligible' "
                      "and upper(coalesce(profile_fit,''))='HIGH'", "order by priority_score desc limit 25"):
            res["items"].append(item(r, "todo"))
        n_csv = 0
        if os.path.isfile(JF_CSV):
            with open(JF_CSV, encoding="utf-8", errors="replace", newline="") as f:
                for r in csv.DictReader(f):
                    if (r.get("status") or "").strip().lower() != "applied":
                        continue
                    k = ((r.get("company") or "").lower().strip(), (r.get("role") or "").lower().strip())
                    if k in keys:
                        continue
                    keys.add(k)
                    n_csv += 1
                    res["items"].append({
                        "src": "jobs", "stage": "submitted", "id": "csv-%d" % n_csv,
                        "title": (r.get("role") or "")[:140], "org": (r.get("company") or "")[:80],
                        "kind": "job", "amount": "", "deadline": None, "deadline_note": "",
                        "url": r.get("link") or "", "fit": "", "score": 0,
                        "when": r.get("date") or "", "note": (r.get("notes") or "")[:160]})
        res["funnel"] = [
            ["Found", total],
            ["Scored as eligible", ps.get("SCORED", 0)],
            ["CV drafted", ps.get("CV_DRAFTED", 0)],
            ["Waiting on you", len(need)],
            ["Applied", len(sub) + n_csv],
        ]
        c.close()
    except Exception as e:
        res["error"] = str(e)[:200]
    return res


def parse_checklist():
    """application-career/CHECKLIST.md -> items. The file is the hand-kept source of truth."""
    path = os.path.join(CAREER, "CHECKLIST.md")
    items = []
    if not os.path.isfile(path):
        return items
    sec_month, sec_year = None, None
    cur = None
    excluded = False
    kinds = {"PhD": "PhD", "MSc": "MSc", "GF": "Grant / fellowship", "Admin": "Admin"}
    with open(path, encoding="utf-8", errors="replace") as f:
        for raw in f:
            line = raw.rstrip("\n")
            h = re.match(r"^##\s+(.*)$", line)
            if h:
                head = h.group(1).strip()
                m = re.match(r"([A-Za-z]+)", head)
                y = re.search(r"(20[0-9][0-9])", head)
                if m and y and m.group(1)[:3].lower() in MONTHS:
                    sec_month, sec_year = MONTHS[m.group(1)[:3].lower()], int(y.group(1))
                else:
                    sec_month, sec_year = None, None
                excluded = head.lower().startswith("excluded")
                cur = None
                continue
            if excluded:
                continue
            m = re.match(r"^(\s*)- \[([ xX\-])\]\s+(.*)$", line)
            if not m:
                continue
            indent, mark, text = len(m.group(1)), m.group(2).lower(), m.group(3)
            if indent >= 2 and cur is not None:
                cur["subs"].append({"done": mark == "x", "text": re.sub(r"[*`]", "", text)[:120]})
                continue
            bolds = re.findall(r"\*\*(.+?)\*\*", text)
            kind = next((kinds[b] for b in bolds if b in kinds), "")
            datetxt = next((b for b in bolds if b not in kinds), "")
            deadline = None
            dm = re.search(r"(\d{1,2})\s+([A-Za-z]{3})", datetxt)
            if dm and dm.group(2).lower() in MONTHS and sec_year:
                mon = MONTHS[dm.group(2).lower()]
                year = sec_year + (1 if sec_month and mon < sec_month - 6 else 0)
                try:
                    deadline = dt.date(year, mon, int(dm.group(1))).isoformat()
                except ValueError:
                    deadline = None
            # title = what follows the kind marker
            title = text
            km = re.search(r"\*\*(PhD|MSc|GF|Admin)\*\*[,:]?\s*", text)
            if km:
                title = text[km.end():]
            folder = ""
            fm = re.search(r"\(`([^`]+)`\)", text) or re.search(r"`([a-z\-]+/[^`]+)`", text)
            if fm:
                folder = fm.group(1).strip("/")
            title = re.sub(r"\(`[^`]*`\)", "", title)
            title = re.sub(r"https?://\S+", "", title)
            title = re.sub(r"[*`]", "", title).strip(" .:,")
            title = re.sub(r"^\([^)]*\)[:,]?\s*", "", title)
            short = re.split(r"(?<=[a-z0-9\)])[.:] ", title, 1)[0][:130]
            low = text.lower()
            if mark == "-" or (mark == "x" and re.search(r"skipped|dropped|withdrawn|not applying", low)):
                stage = "closed"
            elif mark == "x":
                stage = "submitted" if kind != "Admin" else "closed"
            elif deadline and deadline < TODAY.isoformat():
                stage = "overdue"
            else:
                stage = "todo"
            flags = []
            if re.search(r"interview", low):
                flags.append("interview")
            if re.search(r"passed stage|shortlisted", low):
                flags.append("passed a stage")
            if datetxt.strip().startswith("~"):
                flags.append("date unconfirmed")
            cur = {
                "src": "checklist", "stage": stage, "id": "cl-%d" % len(items),
                "title": short, "org": "", "kind": kind, "amount": "",
                "deadline": deadline, "deadline_note": datetxt[:40] if not deadline else "",
                "url": "", "fit": "", "score": 0, "when": "", "note": title[:400] if len(title) > len(short) else "", "raw": text,
                "flags": flags, "folder": folder, "subs": [],
                "dropped": stage == "closed" and kind != "Admin" and mark != " ",
            }
            items.append(cur)
    return items


def dossiers():
    out = []

    def add(cat, path):
        n, last = 0, 0
        for dp, dn, fn in os.walk(path):
            dn[:] = [d for d in dn if d not in SKIP]
            for f in fn:
                n += 1
                try:
                    last = max(last, os.path.getmtime(os.path.join(dp, f)))
                except OSError:
                    pass
                if n > 3000:
                    break
        if os.path.isfile(path):
            n, last = 1, os.path.getmtime(path)
        out.append({"cat": cat, "name": os.path.basename(path), "path": path, "files": n, "last": int(last)})

    if os.path.isdir(CAREER):
        for cat in sorted(os.listdir(CAREER)):
            cp = os.path.join(CAREER, cat)
            if cat.startswith(("_", ".")) or not os.path.isdir(cp):
                continue
            subs = [s for s in sorted(os.listdir(cp))
                    if not s.startswith(("_", ".")) and os.path.isdir(os.path.join(cp, s))]
            if not subs:
                add(cat, cp)
            for s in subs:
                add(cat, os.path.join(cp, s))
    for extra, cat in ((ROOT + "/job-search/applications", "job-search"), (ROOT + "/applications", "applications")):
        if os.path.isdir(extra):
            for s in sorted(os.listdir(extra)):
                if not s.startswith("."):
                    add(cat, os.path.join(extra, s))
    return out


# ---------------------------------------------------------------- research
def infer_stage(path):
    names = []
    if os.path.isfile(path):
        names = [os.path.basename(path)]
    for dp, dn, fn in os.walk(path):
        dn[:] = [d for d in dn if d not in SKIP]
        names += [os.path.basename(dp)] + fn
        if len(names) > 600:
            break
    blob = " ".join(names).lower()
    if re.search(r"submission|cover_letter|cover letter|submitted", blob):
        return "Submission package"
    if re.search(r"\bosf\b|preprint|arxiv|biorxiv|medrxiv", blob):
        return "Preprint"
    if re.search(r"draft|manuscript|\.docx|\.tex|\.qmd", blob):
        return "Draft"
    if re.search(r"\.py|\.ipynb|\.r\b|figure|results|\.csv", blob):
        return "Analysis"
    return "Idea"


def newest(path):
    last, n = 0, 0
    if os.path.isfile(path):
        return int(os.path.getmtime(path)), 1
    for dp, dn, fn in os.walk(path):
        dn[:] = [d for d in dn if d not in SKIP]
        for f in fn:
            n += 1
            try:
                last = max(last, os.path.getmtime(os.path.join(dp, f)))
            except OSError:
                pass
        if n > 3000:
            break
    return int(last), n


def papers(tags):
    conf = dict(tags.get("papers", {}))
    rels = list(conf.keys())
    pub = PROJ + "/publications"
    if os.path.isdir(pub):  # pick up new paper folders automatically
        for area in sorted(os.listdir(pub)):
            ap = os.path.join(pub, area)
            if area.startswith(".") or not os.path.isdir(ap):
                continue
            subs = [s for s in sorted(os.listdir(ap)) if os.path.isdir(os.path.join(ap, s)) and s.lower().startswith("paper")]
            for rel in ([os.path.join("projects/publications", area, s) for s in subs]
                        or [os.path.join("projects/publications", area)]):
                if rel not in conf:
                    rels.append(rel)
    out = []
    for rel in rels:
        path = os.path.join(ROOT, rel)
        if not os.path.exists(path):
            continue
        c = conf.get(rel, {})
        last, n = newest(path)
        stage = c.get("stage")
        inferred = stage not in STAGES
        if inferred:
            stage = infer_stage(path)
        out.append({"title": c.get("title") or rel.split("publications/")[-1], "path": path,
                    "project": c.get("project", ""), "stage": stage, "inferred": inferred,
                    "last": last, "files": n})
    return out


# ---------------------------------------------------------------- job campaign + needs-you

def campaign():
    """campaign-500: results_*.jsonl lanes, deduped the same way tools/count.py does."""
    res = {"funnel": [], "items": [], "error": None}
    wdir = os.path.join(CAMPAIGN, "w")
    if not os.path.isdir(wdir):
        res["error"] = "campaign-500 not found"
        return res
    stage_of = {"submitted": "submitted", "needs_user": "needs", "failed": "needs", "bounced": "needs"}
    counts, seen, n = {}, set(), 0
    try:
        for f in sorted(os.listdir(wdir)):
            if not (f.startswith("results_") and f.endswith(".jsonl")):
                continue
            lane = f[len("results_"):-len(".jsonl")]
            with open(os.path.join(wdir, f), encoding="utf-8", errors="replace") as fh:
                for line in fh:
                    try:
                        d = json.loads(line)
                    except ValueError:
                        continue
                    if not isinstance(d, dict):
                        continue
                    d = {k: str(v) if v else "" for k, v in d.items()}
                    st = (d.get("status") or "").strip()
                    k = ((d.get("company") or "").lower().strip(), (d.get("role") or "").lower().strip())
                    if st == "submitted":
                        if k in seen:
                            continue
                        seen.add(k)
                    counts[st] = counts.get(st, 0) + 1
                    if st not in stage_of:
                        continue
                    n += 1
                    res["items"].append({
                        "src": "campaign", "stage": stage_of[st], "id": "c5-%s-%d" % (lane, n),
                        "title": (d.get("role") or "")[:140], "org": (d.get("company") or "")[:80],
                        "kind": "job (lane %s)" % lane, "amount": str(d.get("pay") or "")[:40],
                        "deadline": None, "deadline_note": st.replace("_", " "),
                        "url": d.get("url") or "", "fit": "", "score": 0,
                        "when": d.get("date") or d.get("ts") or "", "note": (d.get("flags") or "")[:200],
                        "flags": [], "folder": "", "subs": [], "dropped": False})
    except OSError as e:
        res["error"] = str(e)[:200]
    res["funnel"] = [["Logged", sum(counts.values())], ["Skipped", counts.get("skipped", 0)],
                     ["Failed or bounced", counts.get("failed", 0) + counts.get("bounced", 0)],
                     ["Waiting on you", counts.get("needs_user", 0)],
                     ["Submitted", counts.get("submitted", 0)]]
    res["goal"] = 500
    return res


def needs_you_tasks():
    """Hand-written to-dos for the user (campaign NEEDS-YOU list)."""
    out = []
    for t in read_json(os.path.join(CAMPAIGN, "needs-you-tasks.json"), []):
        if not isinstance(t, dict) or t.get("done") or t.get("status") in ("done", "dropped"):
            continue
        title, body = str(t.get("title") or ""), str(t.get("body") or "")
        out.append({"id": "ny-" + hashlib.sha1(title.encode()).hexdigest()[:8], "title": title[:160],
                    "body": body[:600], "priority": str(t.get("priority") or "medium"), "due": iso(t.get("due")),
                    "source": "campaign-500"})
    return out


def expired(item, today=None):
    """Past its date and still open: a deadline nobody met or a to-do whose day has gone.
    Submitted and closed items are kept, they still wait on an outcome."""
    today = today or TODAY.isoformat()
    when = item.get("deadline") if "stage" in item else item.get("due")
    if not when or when >= today:
        return False
    return item.get("stage", "todo") in OPEN_STAGES and not item.get("dropped")


def previous():
    """The last good build, for the parts this one cannot make."""
    try:
        old = read_json(os.path.join(OUT, "data.json"), {})
    except ValueError:
        return {}
    return old if old.get("version") == VERSION else {}


def main():
    t0 = time.time()
    old, errors = previous(), {}

    def guard(name, fn, default):
        """One broken source is reported and must not blank the page."""
        try:
            return fn()
        except Exception as e:
            errors[name] = (str(e) or type(e).__name__)[:200]
            return default

    tags = guard("tags", load_tags, {})
    with ThreadPoolExecutor(max_workers=4) as ex:
        jobs = {"grantfinder": ex.submit(grantfinder), "jobfinder": ex.submit(jobfinder), "campaign": ex.submit(campaign),
                "opportunities": ex.submit(career.opportunity_campaign)}
        f_do = ex.submit(dossiers)
        got = {k: guard(k, f.result, {"items": [], "error": None, "failed": True}) for k, f in jobs.items()}
        folders = guard("dossiers", f_do.result, old.get("dossiers", []))
    errors.update({k: v["error"] for k, v in got.items() if v["error"]})

    def last(src, fresh=()):
        """This source's rows from the last build, for when it cannot be read now."""
        ids = {o["id"] for o in fresh}
        return [dict(o) for o in old.get("opps", []) if o.get("src") == src and o["id"] not in ids]

    for (k, v), src, page in zip(got.items(), ("grants", "jobs", "campaign", "opps500"), ("grants", "jobs", "campaign", "opps")):
        if v["error"] or v.get("failed"):
            v["items"] = v["items"] + last(src, v["items"])
            v["funnel"] = old.get("funnels", {}).get(page) or v.get("funnel") or []
            v["goal"] = old.get("goals", {}).get(page) or v.get("goal") or 500
    gf, jf, c5, op = got.values()
    found = guard("papers", lambda: papers(tags), old.get("papers", []))
    ws = guard("work_state", workstate.load, None)
    cfg = guard("tracks", tracks.config, None)
    known = guard("vetting", vet.verdicts, None)
    terms = guard("private_terms", vet.private_terms, None)
    notes = []  # to-dos noted by sessions, as last built, when the work state cannot be read
    if ws is None and old.get("projects") and cfg:
        built = old["projects"], old.get("unfiled", [])
        notes = [a for a in old.get("attention", []) if a["kind"] == "work" and not expired(a)]
    else:
        built = guard("tracks", lambda: tracks.build(found, STAGES, cfg, ws or {}), None) if cfg else None
    rd, unfiled = built or (old.get("projects", []), old.get("unfiled", []))
    for p in found:
        rel = os.path.relpath(p["path"], ROOT)
        p["track"] = next((t["id"] for t in rd if t["category"] == "Publications" and p["path"] in t["paths"]), None)
        p["rel"] = rel
    # Past-deadline opportunities that were never submitted and to-dos whose day has gone
    # leave Mission entirely; only the counts remain.
    checklist = guard("checklist", parse_checklist, None)
    if checklist is None:
        checklist = last("checklist")
    opps = guard("merge", lambda: career.merge(checklist + op["items"] + gf["items"] + jf["items"] + c5["items"]),
                 old.get("opps", []))
    tasks = guard("tasks", needs_you_tasks, old.get("tasks", []))
    live, current = [o for o in opps if not expired(o)], [t for t in tasks if not expired(t)]
    was = old.get("career", {})
    data = {
        "generated": int(NOW), "today": TODAY.isoformat(), "stages": STAGES,
        "projects": rd, "theme_order": tracks.CATEGORIES, "unfiled": unfiled,
        "opps": live, "tasks": current, "papers": found, "dossiers": folders, "errors": errors,
        "cleared": {"opps": len(opps) - len(live), "tasks": len(tasks) - len(current)},
        "funnels": {"grants": gf["funnel"], "jobs": jf["funnel"], "campaign": c5["funnel"]},
        "goals": {"campaign": c5.get("goal"), "opps": op["goal"]},
        "career": {"opps": guard("career_opps", lambda: career.opportunity_dashboard(opps, live, op["goal"]), was.get("opps", {})),
                   "jobs": guard("career_jobs", lambda: career.jobs_dashboard(live, c5.get("goal") or 500),
                                 was.get("jobs") or {"ladder": {"steps": []}})},
    }
    # Without the curation or the verdicts nothing can be judged: the last list stands and nothing
    # is sent out. Without the private terms the list is still good, but nothing may leave: vet.py
    # refuses to run, and what needs research stays queued until the file is there.
    shown, held, queue = old.get("attention", []), old.get("held", []), []
    if built and known is not None:
        shown, held, queue = guard("attention", lambda: vet.triage(data, ws or {}, rd, cfg["skip"], known, terms or []),
                                   (shown, held, queue))
        shown = shown + [a for a in notes if a not in shown]
    if terms is None and "private_terms" not in errors:
        errors["private_terms"] = vet.NO_TERMS
    elif terms is None:
        queue = []
    data["attention"], data["held"] = shown, held
    data["vetting"] = {"queued": len(queue), "held": len(held)}
    try:
        from graph import build_graph
        data["graph"] = build_graph(data)
    except Exception as e:  # the graph is optional; never block the page on it
        data["graph"] = {"nodes": [], "edges": [], "suggested": []}
        data["errors"]["graph"] = str(e)[:200]
    data["build_seconds"] = round(time.time() - t0, 1)
    data["version"] = VERSION
    write_json(vet.QUEUE, queue, indent=1)
    write_json(os.path.join(OUT, "data.json"), data, separators=(",", ":"))
    print("built in %.1fs: %d tracks, %d opportunities, %d papers, %d to do, %d held, %d to vet" % (
        time.time() - t0, len(rd), len(live), len(found), len(shown), len(held), len(queue)))


if __name__ == "__main__":
    main()
