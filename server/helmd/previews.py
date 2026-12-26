"""One-line previews for the chat list: the last thing said in a chat, and what
a running chat is doing right now. Read from the tail of events.jsonl and cached
per chat until its last_seq changes, so polling the list stays cheap."""
import json
import re

from . import config

PREVIEW_MAX = 160
INPUT_MAX = 200
WINDOWS = (32 * 1024, 256 * 1024)

_cache: dict = {}  # sid -> (last_seq, preview, step)


def one_line(text: str) -> str:
    """Markdown to a single plain line."""
    t = text[:4000]
    t = re.sub(r"```[^\n]*\n?", " ", t)
    t = re.sub(r"!?\[([^\]\n]{0,300})\]\([^)\n]{0,600}\)", r"\1", t)
    t = re.sub(r"(?m)^\s{0,3}(#{1,6}|>|[-*+]|\d+[.)])\s+", "", t)
    t = re.sub(r"(?m)^[ \t:|-]+$", "", t)
    t = re.sub(r"(\*\*|`)", "", t)
    t = re.sub(r"(?<!\w)\*(\S(?:[^*\n]*\S)?)\*(?!\w)", r"\1", t)
    t = " ".join(t.split())
    return t if len(t) <= PREVIEW_MAX else t[:PREVIEW_MAX - 1].rstrip() + "\u2026"


def _brief_input(value) -> str:
    """Tool input cut down to what a label needs, still valid JSON for objects."""
    if isinstance(value, str):
        try:
            parsed = json.loads(value)
        except ValueError:
            return value[:INPUT_MAX]
        if not isinstance(parsed, dict):
            return value[:INPUT_MAX]
        value = parsed
    if not isinstance(value, dict):
        return ""
    return json.dumps({k: v[:INPUT_MAX] if isinstance(v, str) else v
                       for k, v in value.items() if isinstance(v, (str, int, float, bool))})


def _scan(sid: str, window: int) -> tuple:
    """(preview, step, whole file read) from the last `window` bytes. The step is
    only the newest tool call of the current turn with nothing said after it."""
    p = config.events_path(sid)
    try:
        size = p.stat().st_size
        with open(p, "rb") as fh:
            fh.seek(max(0, size - window))
            data = fh.read()
    except OSError:
        return None, None, True
    whole = size <= window
    lines = data.split(b"\n")
    if not whole:
        lines = lines[1:]  # cut in the middle
    step = None
    for raw in reversed(lines):
        if not (b'"assistant"' in raw or b'"user"' in raw or b'"tool_call"' in raw):
            continue
        try:
            ev = json.loads(raw)
        except ValueError:
            continue
        kind = ev.get("type")
        if kind == "tool_call" and step is None:
            step = {"name": str(ev.get("name") or "tool"), "input": _brief_input(ev.get("input"))}
        elif kind in ("assistant", "user"):
            text = one_line(str(ev.get("text") or ""))
            if text:
                return ("You: " + text if kind == "user" else text), step, whole
    return None, step, whole


def add(meta: dict) -> None:
    """Put `preview` and, while the chat runs, `step` on a session object."""
    sid, seq = meta["id"], meta.get("last_seq", 0)
    hit = _cache.get(sid)
    if hit is None or hit[0] != seq:
        preview = step = None
        for window in WINDOWS:
            preview, step, whole = _scan(sid, window)
            if preview or whole:
                break
        if preview is None and hit is not None:
            preview = hit[1]  # a long run of tool output pushed the last words out of reach
        hit = _cache[sid] = (seq, preview, step)
    if hit[1]:
        meta["preview"] = hit[1]
    if hit[2] and meta.get("state") == "running":
        meta["step"] = hit[2]
