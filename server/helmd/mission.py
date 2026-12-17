"""Mission: the box-wide dashboard (projects, opportunities, papers, health, Needs you).

The heavy scan lives in server/mission/build.py, run by helm-mission-build.timer every
15 minutes. It writes ~/.helm/mission/data.json; this module serves it and keeps the
user's dismissals and snoozes for Needs-you items in ~/.helm/mission/state.json.
"""
import datetime as dt
import json
import re
import subprocess
import threading
import time

from . import config

MISSION_DIR = config.HELM_HOME / "mission"
DATA = MISSION_DIR / "data.json"
STATE = MISSION_DIR / "state.json"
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


def _state() -> dict:
    try:
        s = json.loads(STATE.read_text(encoding="utf-8"))
        return s if isinstance(s, dict) else {}
    except (OSError, ValueError):
        return {}


def _save_state(s: dict) -> None:
    MISSION_DIR.mkdir(parents=True, exist_ok=True)
    tmp = STATE.with_suffix(".tmp")
    tmp.write_text(json.dumps(s, indent=1), encoding="utf-8")
    tmp.replace(STATE)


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
    """Needs-you queue with dismissed, snoozed and past-due items taken out."""
    st = _state()
    today = dt.date.today().isoformat()
    dismissed = st.get("dismissed", {})
    snoozed = {k: v for k, v in st.get("snoozed", {}).items() if v > today}
    shown, hidden = [], 0
    for a in data.get("attention", []):
        if a.get("due") and a["due"] < today:  # stale: auto-cleared, not counted as hidden
            continue
        if a.get("id") in dismissed or a.get("id") in snoozed:
            hidden += 1
            continue
        shown.append(a)
    return shown, hidden


def _meta(data: dict) -> dict:
    gen = data.get("generated") or 0
    return {"generated": gen, "age": int(time.time() - gen) if gen else None,
            "stale": (not gen) or time.time() - gen > STALE_AFTER,
            "building": building(), "build_seconds": data.get("build_seconds"),
            "errors": data.get("errors", {})}


def summary() -> dict:
    """Small payload for the Mission home screen and the tab badge."""
    d = _load()
    att, hidden = _attention(d)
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
        "health": d.get("health", {}),
        "counts": {
            "projects": len(projects),
            "active_week": sum(1 for p in projects if (p.get("last") or 0) >= week),
            "live": sum(1 for p in projects if p.get("live")),
            "opps_open": sum(1 for o in opps if o.get("stage") not in ("submitted", "closed") and not o.get("dropped")),
            "submitted": sum(1 for o in opps if o.get("stage") == "submitted"),
            "papers": len(d.get("papers", [])),
        },
    }


def full(graph: bool = False) -> dict:
    d = dict(_load())
    att, hidden = _attention(d)
    d["attention"], d["attention_hidden"] = att, hidden
    d["opps"] = _fresh_opps(d)
    if not graph:
        d.pop("graph", None)
    d.update(_meta(d))
    return d


def graph() -> dict:
    return _load().get("graph", {"nodes": [], "edges": []})


def refresh() -> dict:
    if building():
        return {"ok": True, "building": True, "already": True}
    r = subprocess.run(["systemctl", "start", "--no-block", BUILD_UNIT], capture_output=True, text=True, timeout=10)
    return {"ok": r.returncode == 0, "building": r.returncode == 0,
            "error": (r.stderr or "").strip()[:300] or None}


def act(item_id: str, action: str, days: int = 1) -> dict:
    """dismiss | snooze (days) | restore one Needs-you item."""
    if not ID_RE.match(item_id or ""):
        return {"ok": False, "error": "bad id"}
    st = _state()
    st.setdefault("dismissed", {})
    st.setdefault("snoozed", {})
    if action == "dismiss":
        st["dismissed"][item_id] = int(time.time())
        st["snoozed"].pop(item_id, None)
    elif action == "snooze":
        days = max(1, min(int(days or 1), 90))
        st["snoozed"][item_id] = (dt.date.today() + dt.timedelta(days=days)).isoformat()
    elif action == "restore":
        st["dismissed"].pop(item_id, None)
        st["snoozed"].pop(item_id, None)
    elif action == "restore-all":
        st["dismissed"], st["snoozed"] = {}, {}
    else:
        return {"ok": False, "error": "bad action"}
    # drop expired snoozes so the file stays small
    today = dt.date.today().isoformat()
    st["snoozed"] = {k: v for k, v in st["snoozed"].items() if v > today}
    _save_state(st)
    return {"ok": True}
