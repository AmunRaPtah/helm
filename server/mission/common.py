"""Shared helpers for the Mission build. Everything here only reads the box."""
import datetime as dt
import json
import os
import re
import sqlite3
import subprocess
import time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = "/root"
PROJ = "/root/projects"
CAREER = ROOT + "/application-career"
CAMPAIGN = ROOT + "/job-search/campaign-500"
OUT = os.environ.get("HELM_MISSION_OUT", ROOT + "/.helm/mission")
# Personal curation (tracks.json, vetting.json, private_terms.json, links.json) stays on the box:
# this repo is public. A test build can write elsewhere and still read the real curation.
CONF = os.environ.get("HELM_MISSION_CONF", ROOT + "/.helm/mission")
NOW = time.time()
TODAY = dt.date.today()
DAY = 86400
SKIP = {".git", "node_modules", ".venv", "venv", "__pycache__", "logs", "data",
        ".next", "dist", "build", ".cache", "screenshots", ".page_cache", "backups"}
NOISE_EXT = (".db", ".log", ".db-wal", ".db-shm", ".sqlite", ".pid", ".pyc")
MONTHS = {m: i + 1 for i, m in enumerate(
    ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"])}
OPEN_STAGES = ("needs", "todo", "drafted", "overdue")


def sh(cmd, timeout=25):
    try:
        return subprocess.run(cmd, capture_output=True, text=True, timeout=timeout).stdout.strip()
    except Exception:
        return ""


def ro(db):
    c = sqlite3.connect("file:" + db + "?mode=ro", uri=True, timeout=10)
    c.row_factory = sqlite3.Row
    return c


def read_json(path, default):
    """A missing file is the default. A damaged one raises, so nobody mistakes it for empty."""
    name = os.path.basename(path)
    try:
        with open(path, encoding="utf-8") as f:
            v = json.load(f)
    except FileNotFoundError:
        return default
    except (OSError, ValueError) as e:
        raise ValueError("%s cannot be read: %s" % (name, str(e)[:120]))
    if not isinstance(v, type(default)):
        raise ValueError("%s is damaged: expected a %s" % (name, type(default).__name__))
    return v


def write_json(path, value, **kw):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    tmp = path + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(value, f, ensure_ascii=False, **kw)
    os.replace(tmp, path)


def iso(s):
    """A YYYY-MM-DD prefix, or None."""
    m = re.match(r"^\d{4}-\d{2}-\d{2}", str(s or ""))
    if not m:
        return None
    try:
        return dt.date.fromisoformat(m.group(0)).isoformat()
    except ValueError:
        return None


def days_to(date):
    d = iso(date)
    return (dt.date.fromisoformat(d) - TODAY).days if d else None


def stamp(date):
    """Epoch seconds for a date string, 0 when it has none."""
    d = iso(date)
    return int(time.mktime(dt.date.fromisoformat(d).timetuple())) if d else 0


def weeks(stamps, n=12):
    """Events per week, oldest first; the last bucket is the past seven days."""
    out = [0] * n
    for t in stamps:
        i = int((NOW - t) // (7 * DAY))
        if 0 <= i < n:
            out[n - 1 - i] += 1
    return out


def clean(text):
    text = re.sub(r"\[([^\]]+)\]\([^)]*\)", r"\1", str(text or ""))
    return re.sub(r"\s+", " ", re.sub(r"[*`]", "", text)).strip()


def clip(text, n):
    """Cut on a word so rows never end mid-word."""
    text = clean(text)
    if len(text) <= n:
        return text
    return text[:n].rsplit(" ", 1)[0].rstrip(" ,;:.") + "…"


def norm(text):
    """Loose identity for a title: lower case words, no years or filler."""
    words = re.findall(r"[a-z0-9]+", clean(text).lower())
    drop = {"the", "a", "an", "of", "for", "and", "in", "at", "to", "apply", "application", "programme",
            "program", "call", "cohort", "submit", "finish"}
    return " ".join(w for w in words if w not in drop and not re.match(r"^20\d\d$", w))


def _years(text):
    out = set()
    for y, end in re.findall(r"\b(20\d\d)(?:\s*[/-]\s*(\d\d)\b)?", str(text or "")):
        out.update({y, "20" + end} if end else {y})
    return out


def sources():
    """What is particular to this box (sources.json, see sources.example.json), or ValueError when damaged."""
    s = {"ventures": "ventures", "platforms": {}, **read_json(os.path.join(CONF, "sources.json"), {})}
    if not (isinstance(s["ventures"], str) and isinstance(s["platforms"], dict)
            and all(isinstance(v, str) for v in s["platforms"].values())):
        raise ValueError("sources.json is damaged: a field has the wrong type")
    return s


def clash(a, b):
    """Two records with one title are still two calls: another organiser or another edition.
    Many sources leave the organiser or the year out, and that is no clash."""
    x, y = set(norm(a.get("org")).split()), set(norm(b.get("org")).split())
    if x and y and not (x <= y or y <= x):
        return True
    x, y = _years(a["title"]), _years(b["title"])
    return bool(x and y and not x & y)
