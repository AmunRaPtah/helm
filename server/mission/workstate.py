"""Work-state lists that Claude sessions keep (claude-mem), folded to their current value."""
import json
import os

from common import ROOT, ro

DB = os.environ.get("CLAUDE_MEM_DB", ROOT + "/.claude-mem/claude-mem.db")
IGNORE = {"agent-lifecycle", "__my_work__"}


def load():
    """{list name: {state, tasks: {name: fields}, stamps: [epoch], last}}.
    The latest value of a key wins and null clears it, as claude-mem folds them."""
    out = {}
    if not os.path.isfile(DB):
        return out
    c = ro(DB)
    try:
        rows = c.execute("select project, list_name, fields, created_at_epoch from work_state_entries "
                         "order by id").fetchall()
    finally:
        c.close()
    for r in rows:
        name = r["list_name"]
        if name in IGNORE or r["project"] in IGNORE or name.startswith("__"):
            continue
        try:
            f = json.loads(r["fields"])
        except (TypeError, ValueError):
            continue
        if not isinstance(f, dict):
            continue
        ts = int((r["created_at_epoch"] or 0) / 1000)
        e = out.setdefault(name, {"state": {}, "tasks": {}, "stamps": [], "last": 0})
        target = e["tasks"].setdefault(str(f["task"]), {}) if f.get("task") else e["state"]
        for k, v in f.items():
            if v is None:
                target.pop(k, None)
            else:
                target[k] = v
        target["_at"] = ts
        e["stamps"].append(ts)
        e["last"] = max(e["last"], ts)
    return out


def open_tasks(entry):
    return [(n, t) for n, t in entry["tasks"].items() if t.get("status") not in ("done", "dropped")]


def closed(entry):
    if entry["state"].get("status") in ("done", "dropped"):
        return True
    return bool(entry["tasks"]) and not open_tasks(entry) and not entry["state"].get("needs_user")


def needs(entry):
    """[(what, due, at)] for everything a session said only the user can do."""
    out = []
    if entry["state"].get("status") in ("done", "dropped"):
        return out
    for f in [entry["state"]] + [t for _, t in open_tasks(entry)]:
        if f.get("needs_user"):
            out.append((str(f["needs_user"]), f.get("due") or f.get("deadline"), f.get("_at", 0)))
    return out
