"""Work-state lists that Claude sessions keep (claude-mem), folded to their current value."""
import json
import os
import re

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


ASK_KEYS = ("needs_user", "open_owner_decisions", "owner_decisions", "pending_decisions", "open_questions")
_ENUM = re.compile(r"^\(?\d{1,2}[).:]?\s+(?=\S)")


def split_asks(value):
    """One entry per ask. Sessions write several in one field, as a list or as
    '1 this; 2 that' or 'this; that'. A semicolon inside brackets does not split."""
    if isinstance(value, (list, tuple)):
        parts = [str(v) for v in value if v not in (None, "")]
    else:
        parts, depth, cur = [], 0, []
        for ch in str(value or ""):
            depth += ch in "([{"
            depth -= ch in ")]}" and depth > 0
            if ch == ";" and depth == 0:
                parts.append("".join(cur))
                cur = []
            else:
                cur.append(ch)
        parts.append("".join(cur))
    out = []
    for part in parts:
        text = _ENUM.sub("", " ".join(part.split())).strip(" .")
        if len(text) >= 8 and text not in out:
            out.append(text)
    return out


def needs(entry):
    """[(what, due, at)] for everything a session said only the user can do or decide."""
    out, seen = [], set()
    if entry["state"].get("status") in ("done", "dropped"):
        return out
    for f in [entry["state"]] + [t for _, t in open_tasks(entry)]:
        for key in ASK_KEYS:
            for text in split_asks(f.get(key)):
                if text.lower() not in seen:
                    seen.add(text.lower())
                    out.append((text, f.get("due") or f.get("deadline"), f.get("_at", 0)))
    return out
