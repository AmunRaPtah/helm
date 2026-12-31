"""Mission: R&D tracks, opportunities, jobs, papers, connections and a vetted Needs-you list.

The heavy scan lives in server/mission/build.py, run by helm-mission-build.timer every
15 minutes. It writes ~/.helm/mission/data.json; this module serves it and keeps the
user's choices: dismissals, snoozes and kept items in state.json, and the connections they
draw between nodes in links.json.
"""
import datetime as dt
import hashlib
import json
import re
import subprocess
import threading
import time

from . import config

MISSION_DIR = config.HELM_HOME / "mission"
DATA = MISSION_DIR / "data.json"
STATE = MISSION_DIR / "state.json"
LINKS = MISSION_DIR / "links.json"
BUILD_UNIT = "helm-mission-build.service"
STALE_AFTER = 45 * 60  # three missed rebuilds
ID_RE = re.compile(r"^[0-9a-f]{10}$")

_lock = threading.Lock()
_cache = {"mtime": None, "data": None}


def _load() -> dict:
    try:
        m = DATA.stat().st_mtime
    except OSError:
        return {}
    with _lock:
        if _cache["mtime"] != m:
            try:
                _cache["data"] = json.loads(DATA.read_text(encoding="utf-8"))
                _cache["mtime"] = m
            except (OSError, ValueError):
                return _cache["data"] or {}
        return _cache["data"]


def _read(path) -> dict:
    """A user-owned file. Missing is empty; damaged raises, so a write can never replace it."""
    try:
        s = json.loads(path.read_text(encoding="utf-8"))
    except FileNotFoundError:
        return {}
    if not isinstance(s, dict):
        raise ValueError("%s is not an object" % path.name)
    ok = all(isinstance(s.get(k, {}), dict) for k in ("dismissed", "snoozed", "kept", "chats")) \
        and all(isinstance(v, str) for v in s.get("snoozed", {}).values()) \
        and all(isinstance(v, dict) for v in s.get("chats", {}).values()) \
        and all(isinstance(s.get(k, []), list) for k in ("links", "rejected")) \
        and all(isinstance(x, dict) and all(isinstance(x.get(k), str) for k in ("id", "a", "b")) for x in s.get("links", [])) \
        and all(isinstance(x, str) for x in s.get("rejected", []))
    if not ok:
        raise ValueError("%s has a field of the wrong type" % path.name)
    return s


def _write(path, s: dict) -> None:
    MISSION_DIR.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(".tmp")
    tmp.write_text(json.dumps(s, indent=1, ensure_ascii=False), encoding="utf-8")
    tmp.replace(path)


def _state() -> dict:
    try:
        return _read(STATE)
    except (OSError, ValueError):
        return {}


def building() -> bool:
    r = subprocess.run(["systemctl", "is-active", BUILD_UNIT], capture_output=True, text=True, timeout=5)
    return r.stdout.strip() in ("activating", "active", "reloading")


OPEN_STAGES = ("needs", "todo", "drafted", "overdue")


def _fresh_opps(data: dict) -> list:
    """Opportunities minus open ones whose deadline has passed. The build already clears
    these; this repeats it at serve time so items vanish at midnight, not at the next build."""
    today = dt.date.today().isoformat()
    return [o for o in data.get("opps", [])
            if not (o.get("deadline") and o["deadline"] < today and o.get("stage") in OPEN_STAGES)]


def _attention(data: dict) -> tuple:
    """(needs-you rows, number hidden, held rows) after the user's own choices."""
    st = _state()
    today = dt.date.today().isoformat()
    dismissed, kept = st.get("dismissed", {}), st.get("kept", {})
    snoozed = {k: v for k, v in st.get("snoozed", {}).items() if v > today}
    shown, held, hidden = [], [], 0
    rows = [(a, True) for a in data.get("attention", [])]
    rows += [({**h, "priority": "medium", "why": h.get("why") or "You kept this", "kept": True}
              if h.get("id") in kept else h, h.get("id") in kept) for h in data.get("held", [])]
    for a, wanted in rows:
        late = bool(a.get("due") and a["due"] < today)
        if a.get("id") in dismissed or (wanted and a.get("id") in snoozed):
            hidden += not late
        elif not wanted:
            held.append(a)
        elif not late or a.get("kept"):  # past its day: gone, unless the user asked for it
            shown.append(a)
    rank = {"high": 0, "medium": 1, "low": 2}
    shown.sort(key=lambda a: (rank.get(a.get("priority"), 3), a.get("due") or "9999-12-31"))
    return shown, hidden, held


def _meta(data: dict) -> dict:
    gen = data.get("generated") or 0
    errors = dict(data.get("errors", {}))
    for path in (STATE, LINKS):
        try:
            _read(path)
        except (OSError, ValueError):
            errors[path.stem] = path.name + " is damaged"
    return {"generated": gen, "age": int(time.time() - gen) if gen else None,
            "stale": (not gen) or time.time() - gen > STALE_AFTER,
            "building": building(), "build_seconds": data.get("build_seconds"),
            "errors": errors}


def _track_counts(projects: list) -> list:
    """Per category: how many tracks sit in each status, for the progress bars."""
    out = {}
    for p in projects:
        c = out.setdefault(p.get("category") or "Research", {})
        c[p.get("status") or "quiet"] = c.get(p.get("status") or "quiet", 0) + 1
    return [{"category": k, "total": sum(v.values()), "status": v} for k, v in out.items()]


def _career_brief(c: dict) -> dict:
    o, j = c.get("opps", {}), c.get("jobs", {})
    lad = j.get("ladder", {})
    nxt = next((s for s in lad.get("steps", []) if not s.get("done") and s.get("due")
                and s["due"] >= dt.date.today().isoformat()), None)
    return {"opps": {k: o.get(k) for k in ("submitted", "campaign_submitted", "goal", "waiting", "due30", "progress", "won")},
            "jobs": {**{k: j.get(k) for k in ("submitted", "campaign_submitted", "goal", "waiting", "drafted")},
                     "ladder_done": lad.get("done", 0), "ladder_total": lad.get("total", 0),
                     "ladder_overdue": lad.get("overdue", 0), "next": nxt}}


def summary() -> dict:
    """Small payload for the Mission home screen and the tab badge."""
    d = _load()
    att, hidden, held = _attention(d)
    opps = _fresh_opps(d)
    projects = d.get("projects", [])
    week = time.time() - 7 * 86400
    return {
        **_meta(d),
        "attention": att,
        "attention_hidden": hidden,
        "urgent": sum(1 for a in att if a.get("priority") == "high"),
        "funnels": d.get("funnels", {}),
        "goals": d.get("goals", {}),
        "tracks": _track_counts(projects),
        "career": _career_brief(d.get("career", {})),
        "held": len(held),
        "counts": {
            "projects": len(projects),
            "active_week": sum(1 for p in projects if (p.get("last") or 0) >= week),
            "live": 0,  # retired; kept because older clients read it
            "opps_open": sum(1 for o in opps if o.get("stage") not in ("submitted", "closed") and not o.get("dropped")),
            "submitted": sum(1 for o in opps if o.get("stage") == "submitted"),
            "papers": len(d.get("papers", [])),
        },
    }


def full(graph: bool = False) -> dict:
    d = dict(_load())
    d["attention"], d["attention_hidden"], d["held"] = _attention(d)
    d["opps"] = _fresh_opps(d)
    if not graph:
        d.pop("graph", None)
    else:
        d["graph"] = _graph(d)
    d.update(_meta(d))
    return d


def _pair(a: str, b: str) -> str:
    return hashlib.sha1("|".join(sorted((a, b))).encode()).hexdigest()[:10]


def _graph(data: dict) -> dict:
    """The built graph with the user's own links, and without suggestions already settled."""
    g = dict(data.get("graph") or {})
    nodes = g.get("nodes", [])
    ids = {n["id"] for n in nodes}
    try:
        mine = _read(LINKS)
    except (OSError, ValueError):
        mine = {}
    links = [x for x in mine.get("links", []) if x.get("a") in ids and x.get("b") in ids]
    done = {x["id"] for x in links} | set(mine.get("rejected", []))
    g["nodes"] = nodes
    g["edges"] = [e for e in g.get("edges", []) if _pair(e["a"], e["b"]) not in {x["id"] for x in links}] + \
                 [{"a": x["a"], "b": x["b"], "why": x.get("note") or "You linked these", "id": x["id"], "mine": True}
                  for x in links]
    g["suggested"] = [x for x in g.get("suggested", []) if _pair(x["a"], x["b"]) not in done]
    return g


def graph() -> dict:
    return _graph(_load())


def link(a: str, b: str, note: str = "", reject: bool = False) -> dict:
    """Join two nodes, or turn down a suggested link."""
    ids = {n["id"] for n in (_load().get("graph") or {}).get("nodes", [])}
    if a == b or a not in ids or b not in ids:
        return {"ok": False, "error": "unknown node"}
    i = _pair(a, b)
    with _lock:
        try:
            d = _read(LINKS)
        except (OSError, ValueError):
            return {"ok": False, "error": "links.json is damaged"}
        links = [x for x in d.get("links", []) if x.get("id") != i]
        rejected = [x for x in d.get("rejected", []) if x != i]
        if reject:
            rejected.append(i)
        else:
            links.append({"id": i, "a": a, "b": b, "note": " ".join(note.split())[:200], "at": int(time.time())})
        _write(LINKS, {**d, "links": links, "rejected": rejected})
    return {"ok": True, "id": i}


def unlink(link_id: str) -> dict:
    with _lock:
        try:
            d = _read(LINKS)
        except (OSError, ValueError):
            return {"ok": False, "error": "links.json is damaged"}
        links = [x for x in d.get("links", []) if x.get("id") != link_id]
        if len(links) == len(d.get("links", [])):
            return {"ok": False, "error": "no such link"}
        _write(LINKS, {**d, "links": links})
    return {"ok": True}


def refresh() -> dict:
    if building():
        return {"ok": True, "building": True, "already": True}
    r = subprocess.run(["systemctl", "start", "--no-block", BUILD_UNIT], capture_output=True, text=True, timeout=10)
    return {"ok": r.returncode == 0, "building": r.returncode == 0,
            "error": (r.stderr or "").strip()[:300] or None}


def act(item_id: str, action: str, days: int = 1) -> dict:
    """dismiss | snooze (days) | keep or unkeep (a held row) | restore one Needs-you item."""
    if not ID_RE.match(item_id or ""):
        return {"ok": False, "error": "bad id"}
    if action not in ("dismiss", "snooze", "keep", "unkeep", "restore", "restore-all"):
        return {"ok": False, "error": "bad action"}
    today = dt.date.today()
    with _lock:
        try:
            st = _read(STATE)
        except (OSError, ValueError):
            return {"ok": False, "error": "state.json is damaged"}
        dismissed, snoozed, kept = (st.setdefault(k, {}) for k in ("dismissed", "snoozed", "kept"))
        if action == "restore-all":
            dismissed.clear()
            snoozed.clear()
        elif action == "snooze":
            snoozed[item_id] = (today + dt.timedelta(days=max(1, min(int(days or 1), 90)))).isoformat()
        else:
            dismissed.pop(item_id, None)
            snoozed.pop(item_id, None)
            if action == "dismiss":
                dismissed[item_id] = int(time.time())
            elif action == "keep":
                kept[item_id] = int(time.time())
            elif action == "unkeep":
                kept.pop(item_id, None)
        # drop expired snoozes so the file stays small
        st["snoozed"] = {k: v for k, v in snoozed.items() if v > today.isoformat()}
        _write(STATE, st)
    return {"ok": True}

