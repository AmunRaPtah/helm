#!/usr/bin/env python3
"""Helm Mission: scan the box and write ~/.helm/mission/data.json for helmd to serve.

Read-only towards everything it scans. Run by helm-mission-build.timer (every 15 min)
and on demand by POST /mission/refresh.
"""
import csv
import hashlib
import datetime as dt
import json
import os
import re
import shutil
import sqlite3
import subprocess
import time
from concurrent.futures import ThreadPoolExecutor

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = "/root"
PROJ = "/root/projects"
GF_DB = PROJ + "/grantfinder/pipeline.db"
JF_DB = PROJ + "/jobfinder/pipeline.db"
JF_CSV = PROJ + "/jobfinder/applications.csv"
CAREER = ROOT + "/application-career"
CAMPAIGN = ROOT + "/job-search/campaign-500"
OUT = os.environ.get("HELM_MISSION_OUT", ROOT + "/.helm/mission")
NOW = time.time()
TODAY = dt.date.today()
SKIP = {".git", "node_modules", ".venv", "venv", "__pycache__", "logs", "data",
        ".next", "dist", "build", ".cache", "screenshots", ".page_cache", "backups"}
NOISE_EXT = (".db", ".log", ".db-wal", ".db-shm", ".sqlite", ".pid", ".pyc")
STAGES = ["Idea", "Analysis", "Draft", "Preprint", "Submission package", "Under review", "Published"]
MONTHS = {m: i + 1 for i, m in enumerate(
    ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"])}


def sh(cmd, timeout=25):
    try:
        return subprocess.run(cmd, capture_output=True, text=True, timeout=timeout).stdout.strip()
    except Exception:
        return ""


def load_tags():
    try:
        with open(os.path.join(HERE, "tags.json"), encoding="utf-8") as f:
            return json.load(f)
    except Exception as e:
        print("tags.json unreadable:", e)
        return {}


def top_mtime(path):
    """Newest mtime among top-level entries, ignoring noisy files."""
    best = 0
    try:
        for e in os.scandir(path):
            if e.name in SKIP or e.name.endswith(NOISE_EXT):
                continue
            try:
                best = max(best, e.stat(follow_symlinks=False).st_mtime)
            except OSError:
                pass
    except OSError:
        pass
    return best


def readme_line(path):
    for c in ("README.md", "readme.md", "CLAUDE.md"):
        f = os.path.join(path, c)
        if os.path.isfile(f):
            try:
                with open(f, encoding="utf-8", errors="replace") as fh:
                    for i, line in enumerate(fh):
                        if i > 60:
                            break
                        s = line.strip()
                        if not s or re.match(r"^(#|<|!\[|---|\[|=|\||```)", s):
                            continue
                        s = re.sub(r"^>\s*", "", s)
                        s = re.sub(r"\[([^\]]+)\]\([^)]*\)", r"\1", s)
                        s = re.sub(r"[*`]", "", s)
                        return s[:170]
            except OSError:
                pass
    return ""


# ---------------------------------------------------------------- projects
def live_sources():
    units = sh(["systemctl", "show", "--type=service", "--state=running",
                "-p", "Id", "-p", "WorkingDirectory", "-p", "ExecStart", "*"])
    unit_blocks = [b for b in units.split("\n\n") if b.strip()]
    docker = [l.split("|", 1) for l in sh(
        ["docker", "ps", "--format",
         '{{.Names}}|{{.Label "com.docker.compose.project.working_dir"}}']).splitlines() if l]
    tmux = [l.split("|", 1) for l in sh(
        ["tmux", "list-panes", "-a", "-F", "#{session_name}|#{pane_current_path}"]).splitlines() if "|" in l]
    return unit_blocks, docker, tmux


def project_live(name, path, unit_blocks, docker, tmux):
    out = []
    pat = re.compile(re.escape(path) + r"(?=[/\s;\"']|$)", re.M)
    for b in unit_blocks:
        if pat.search(b):
            m = re.search(r"^Id=(.+?)(\.service)?$", b, re.M)
            if m:
                out.append("service " + m.group(1))
    for d in docker:
        cname, wd = d[0], (d[1] if len(d) > 1 else "")
        if (wd and (wd == path or wd.startswith(path + "/"))) or cname.startswith(name.lower() + "-"):
            out.append("container " + cname)
    seen = set()
    for sess, cwd in tmux:
        if (cwd == path or cwd.startswith(path + "/")) and sess not in seen:
            seen.add(sess)
            out.append("tmux " + sess)
    return out[:6]


def scan_projects(tags):
    theme_of = {}
    for theme, names in tags.get("themes", {}).items():
        for n in names:
            theme_of[n] = theme
    hide = set(tags.get("hide", []))
    descs = tags.get("descriptions", {})
    unit_blocks, docker, tmux = live_sources()
    paths = []
    try:
        for e in sorted(os.scandir(PROJ), key=lambda e: e.name.lower()):
            if e.is_dir(follow_symlinks=False):
                paths.append(e.path)
    except OSError:
        pass
    for p in tags.get("extra_roots", []):
        if os.path.isdir(p):
            paths.append(p)
    since30 = NOW - 30 * 86400

    def one(path):
        name = os.path.basename(path)
        commit_ts, commits, commits30 = 0, 0, 0
        if os.path.isdir(os.path.join(path, ".git")):
            # one git call instead of three: every commit time, newest first
            stamps = sh(["git", "-c", "safe.directory=*", "-C", path, "log", "--format=%ct"], timeout=40)
            ts = [int(x) for x in stamps.split() if x.isdigit()]
            if ts:
                commit_ts, commits = ts[0], len(ts)
                commits30 = sum(1 for t in ts if t >= since30)
        last = max(commit_ts, top_mtime(path))
        return {
            "name": name,
            "path": path,
            "theme": theme_of.get(name, "Unsorted"),
            "desc": descs.get(name) or readme_line(path),
            "last": int(last),
            "commit": commit_ts,
            "commits": commits,
            "commits30": commits30,
            "git": bool(commit_ts),
            "live": project_live(name, path, unit_blocks, docker, tmux),
        }

    paths = [p for p in paths if not (os.path.basename(p) in hide or os.path.basename(p).startswith("."))]
    with ThreadPoolExecutor(max_workers=6) as ex:
        return list(ex.map(one, paths))


# ---------------------------------------------------------------- opportunities
def ro(db):
    c = sqlite3.connect("file:" + db + "?mode=ro", uri=True, timeout=10)
    c.row_factory = sqlite3.Row
    return c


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
                "url": "", "fit": "", "score": 0, "when": "", "note": title[:400] if len(title) > len(short) else "",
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


# ---------------------------------------------------------------- box
def health():
    du = shutil.disk_usage("/")
    mem = {}
    try:
        with open("/proc/meminfo") as f:
            for line in f:
                k, v = line.split(":", 1)
                mem[k] = int(v.split()[0])
    except OSError:
        pass
    return {
        "disk_used_pct": round(du.used / du.total * 100),
        "disk_free_gb": round(du.free / 2 ** 30),
        "mem_avail_gb": round(mem.get("MemAvailable", 0) / 2 ** 20, 1),
        "mem_total_gb": round(mem.get("MemTotal", 0) / 2 ** 20, 1),
        "swap_used_gb": round((mem.get("SwapTotal", 0) - mem.get("SwapFree", 0)) / 2 ** 20, 1),
        "load": round(os.getloadavg()[0], 1),
        "cores": os.cpu_count(),
        "containers": len([l for l in sh(["docker", "ps", "-q"]).splitlines() if l]),
        "services": len([l for l in sh(["systemctl", "list-units", "--type=service", "--state=running",
                                        "--no-legend", "--plain"]).splitlines() if l]),
        "tmux": len([l for l in sh(["tmux", "ls"]).splitlines() if l]),
        "failed": [l.split()[0] for l in sh(["systemctl", "list-units", "--type=service", "--state=failed",
                                             "--no-legend", "--plain"]).splitlines() if l.strip()][:20],
    }


def health_alerts(h):
    """Box problems worth a line in the Needs you queue."""
    out = []
    if h["disk_used_pct"] >= 85:
        out.append(("high" if h["disk_used_pct"] >= 92 else "medium",
                    "Disk %d%% full (%d GB free)" % (h["disk_used_pct"], h["disk_free_gb"])))
    if h["mem_total_gb"] and h["mem_avail_gb"] / h["mem_total_gb"] < 0.12:
        out.append(("medium", "Memory low: %.1f of %.1f GB available" % (h["mem_avail_gb"], h["mem_total_gb"])))
    if h["cores"] and h["load"] > h["cores"] * 1.5:
        out.append(("medium", "Load %.1f on %d cores" % (h["load"], h["cores"])))
    failed = [u.replace(".service", "") for u in h.get("failed", [])]
    if failed:
        out.append(("medium", "%d service%s failed: %s" % (
            len(failed), "" if len(failed) == 1 else "s", ", ".join(failed[:5]) + (" …" if len(failed) > 5 else ""))))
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
    p = os.path.join(CAMPAIGN, "needs-you-tasks.json")
    try:
        with open(p, encoding="utf-8") as f:
            raw = json.load(f)
    except (OSError, ValueError):
        return []
    out = []
    for i, t in enumerate(raw if isinstance(raw, list) else []):
        if not isinstance(t, dict) or t.get("done") or t.get("status") in ("done", "dropped"):
            continue
        out.append({"id": "ny-" + hashlib.sha1((t.get("title") or "").encode()).hexdigest()[:8], "title": (t.get("title") or "")[:160],
                    "body": (t.get("body") or "")[:600], "priority": t.get("priority") or "medium",
                    "due": t.get("due") if re.match(r"^\d{4}-\d{2}-\d{2}$", str(t.get("due") or "")) else None,
                    "source": "campaign-500"})
    return out


OPEN_STAGES = ("needs", "todo", "drafted", "overdue")


def expired(item, today=None):
    """Past its date and still open: a deadline nobody met or a to-do whose day has gone.
    Submitted and closed items are kept, they still wait on an outcome."""
    today = today or TODAY.isoformat()
    when = item.get("deadline") if "stage" in item else item.get("due")
    if not when or when >= today:
        return False
    return item.get("stage", "todo") in OPEN_STAGES and not item.get("dropped")


def attention(data):
    """One ranked queue of what needs the user. Individual rows only for what is urgent;
    long tails (old misses, undated waiting items, low to-dos) collapse into one summary row each."""
    out, rank = [], {"high": 0, "medium": 1, "low": 2}
    for pri, text in health_alerts(data["health"]):
        out.append({"kind": "box", "priority": pri, "title": text, "due": None, "ref": None})
    low_tasks = 0
    for t in data["tasks"]:
        pri = {"normal": "medium"}.get(t["priority"], t["priority"])
        if pri not in rank:
            pri = "medium"
        if pri == "low":
            low_tasks += 1
            continue
        out.append({"kind": "task", "priority": pri, "title": t["title"], "due": t["due"],
                    "ref": t["id"], "body": t["body"]})
    if low_tasks:
        out.append({"kind": "task", "priority": "low", "title": "%d lower-priority to-dos" % low_tasks,
                    "due": None, "ref": "tasks"})
    waiting = {}
    for o in data["opps"]:
        if o.get("dropped") or o["stage"] in ("submitted", "closed"):
            continue
        days = None
        if o.get("deadline"):
            try:
                days = (dt.date.fromisoformat(o["deadline"]) - TODAY).days
            except ValueError:
                pass
        if days is not None and days < 0:  # expired items are cleared in main(); never show them
            continue
        if days is not None and days <= 14:
            pri = "high" if days <= 7 else "medium"
        else:
            if o["stage"] == "needs":
                waiting[o["src"]] = waiting.get(o["src"], 0) + 1
            continue
        out.append({"kind": o["src"], "priority": pri, "title": o["title"], "org": o.get("org", ""),
                    "due": o.get("deadline"), "ref": o["id"], "stage": o["stage"]})
    label = {"grants": "grant items", "jobs": "jobfinder applications", "campaign": "campaign applications",
             "checklist": "checklist items"}
    for src, n in sorted(waiting.items()):
        out.append({"kind": src, "priority": "low", "title": "%d %s waiting on you" % (n, label.get(src, src)),
                    "due": None, "ref": "src:" + src})
    far = "9999-12-31"
    out.sort(key=lambda a: (rank[a["priority"]], a.get("due") or far))
    for a in out:  # stable id so a dismissal or snooze in helmd survives rebuilds
        ref = a.get("ref") or ""
        positional = re.match(r"^(cl|c5)-", ref)  # checklist/campaign ids shift as files change
        key = a["kind"] + "|" + (ref if ref and not positional else re.sub(r"\d+", "#", a["title"]))
        a["id"] = hashlib.sha1(key.encode()).hexdigest()[:10]
    return out

def main():
    t0 = time.time()
    tags = load_tags()
    with ThreadPoolExecutor(max_workers=4) as ex:
        f_proj = ex.submit(scan_projects, tags)
        f_gf, f_jf, f_c5 = ex.submit(grantfinder), ex.submit(jobfinder), ex.submit(campaign)
        f_health = ex.submit(health)
        gf, jf, c5 = f_gf.result(), f_jf.result(), f_c5.result()
    data = {
        "generated": int(NOW),
        "today": TODAY.isoformat(),
        "stages": STAGES,
        "projects": f_proj.result(),
        "theme_order": list(tags.get("themes", {}).keys()) + ["Unsorted"],
        "opps": parse_checklist() + gf["items"] + jf["items"] + c5["items"],
        "funnels": {"grants": gf["funnel"], "jobs": jf["funnel"], "campaign": c5["funnel"]},
        "goals": {"campaign": c5.get("goal")},
        "tasks": needs_you_tasks(),
        "errors": {k: v for k, v in (("grantfinder", gf["error"]), ("jobfinder", jf["error"]),
                                       ("campaign", c5["error"])) if v},
        "dossiers": dossiers(),
        "papers": papers(tags),
        "health": f_health.result(),
    }
    # Auto-clear stale items: past-deadline opportunities that were never submitted and
    # to-dos whose due date has gone. They leave Mission entirely; only the counts remain.
    n_opps, n_tasks = len(data["opps"]), len(data["tasks"])
    data["opps"] = [o for o in data["opps"] if not expired(o)]
    data["tasks"] = [t for t in data["tasks"] if not expired(t)]
    data["cleared"] = {"opps": n_opps - len(data["opps"]), "tasks": n_tasks - len(data["tasks"])}
    try:
        from graph import build_graph
        data["graph"] = build_graph(data)
    except Exception as e:  # the graph is optional; never block the page on it
        data["graph"] = {"nodes": [], "edges": []}
        data["errors"]["graph"] = str(e)[:200]
    data["attention"] = attention(data)
    data["build_seconds"] = round(time.time() - t0, 1)
    data["version"] = 2
    os.makedirs(OUT, exist_ok=True)
    tmp = os.path.join(OUT, "data.json.tmp")
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(data, f, ensure_ascii=False, separators=(",", ":"))
    os.replace(tmp, os.path.join(OUT, "data.json"))
    print("built in %.1fs: %d projects, %d opportunities, %d papers, %d attention" % (
        time.time() - t0, len(data["projects"]), len(data["opps"]), len(data["papers"]), len(data["attention"])))


if __name__ == "__main__":
    main()
