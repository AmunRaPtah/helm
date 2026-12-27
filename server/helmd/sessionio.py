"""Shared helpers for reading/writing session state on disk.

Used by both helmd (the API server) and helm-runner (the per-session
process running inside tmux). Keeping this logic in one place means both
sides agree on the on-disk format.
"""
import fcntl
import json
import os
import threading
import time
from pathlib import Path
from typing import Optional

from . import config


def _lock(fh):
    fcntl.flock(fh.fileno(), fcntl.LOCK_EX)


def read_meta(sid: str) -> Optional[dict]:
    p = config.meta_path(sid)
    if not p.exists():
        return None
    with open(p, "r") as fh:
        _lock(fh)
        try:
            return json.load(fh)
        except json.JSONDecodeError:
            return None


_meta_cache: dict = {}  # sid -> (file stamp, meta)


def _stamp(st) -> tuple:
    return st.st_ino, st.st_size, st.st_mtime_ns


def read_meta_cached(sid: str) -> Optional[dict]:
    """read_meta for the chat list, which wants every chat on every poll: an
    unchanged file costs one stat instead of an open, a lock and a parse."""
    p = config.meta_path(sid)
    try:
        hit = _meta_cache.get(sid)
        if hit and hit[0] == _stamp(p.stat()):
            return dict(hit[1])
        with open(p, "r") as fh:
            _lock(fh)
            st = os.fstat(fh.fileno())
            meta = json.load(fh)
    except FileNotFoundError:
        _meta_cache.pop(sid, None)
        return None
    except json.JSONDecodeError:
        return None
    # A file written a moment ago could change again within the same mtime tick.
    if time.time() - st.st_mtime > 0.5:
        _meta_cache[sid] = (_stamp(st), meta)
    return dict(meta)


def write_meta(sid: str, meta: dict) -> None:
    p = config.meta_path(sid)
    tmp = p.with_suffix(".tmp")
    with open(tmp, "w") as fh:
        _lock(fh)
        json.dump(meta, fh)
        fh.flush()
        os.fsync(fh.fileno())
    os.replace(tmp, p)


def update_meta(sid: str, _touch: bool = True, **fields) -> dict:
    """Read-modify-write meta.json under a lock to avoid lost updates
    between helmd and helm-runner. `_touch=False` keeps `updated` (and so the
    list order) unchanged, for background edits like auto-titles."""
    p = config.meta_path(sid)
    with open(p, "r+") as fh:
        _lock(fh)
        fh.seek(0)
        meta = json.load(fh)
        meta.update(fields)
        if _touch:
            meta["updated"] = time.time()
        fh.seek(0)
        fh.truncate()
        json.dump(meta, fh)
        fh.flush()
        os.fsync(fh.fileno())
    return meta


def append_event(sid: str, event: dict) -> dict:
    """Append one event to events.jsonl, assigning the next seq, and bump
    meta.json's last_seq + updated. Returns the full event as written."""
    p = config.events_path(sid)
    meta_p = config.meta_path(sid)
    with open(meta_p, "r+") as mfh:
        _lock(mfh)
        mfh.seek(0)
        meta = json.load(mfh)
        seq = meta.get("last_seq", 0) + 1
        event = dict(event)
        event["seq"] = seq
        event.setdefault("ts", time.time())
        with open(p, "a") as efh:
            efh.write(json.dumps(event) + "\n")
            efh.flush()
            os.fsync(efh.fileno())
        meta["last_seq"] = seq
        meta["updated"] = time.time()
        mfh.seek(0)
        mfh.truncate()
        json.dump(meta, mfh)
        mfh.flush()
        os.fsync(mfh.fileno())
    return event


def read_events(sid: str, after: int = 0, limit: int = 500) -> list:
    p = config.events_path(sid)
    if not p.exists():
        return []
    out = []
    with open(p, "r") as fh:
        for line in fh:
            line = line.strip()
            if not line:
                continue
            try:
                ev = json.loads(line)
            except json.JSONDecodeError:
                continue
            if ev.get("seq", 0) > after:
                out.append(ev)
                if len(out) >= limit:
                    break
    return out


_inbox_lock = threading.Lock()


def write_inbox(sid: str, obj: dict, timeout: float = 12.0) -> bool:
    """Write one line to the session's inbox FIFO. Retries opening
    non-blocking until the runner's reader connects, or times out.

    The open is non-blocking (so a missing reader times out instead of
    hanging), but the write itself is blocking and looped: a single
    non-blocking write of a line bigger than the pipe buffer (~64KB) used to
    be cut short, losing the message and corrupting the next one. Writers
    are serialised because writes above PIPE_BUF are not atomic."""
    path = str(config.inbox_path(sid))
    line = (json.dumps(obj) + "\n").encode()
    deadline = time.time() + timeout
    while time.time() < deadline:
        try:
            fd = os.open(path, os.O_WRONLY | os.O_NONBLOCK)
        except OSError:
            time.sleep(0.05)
            continue
        try:
            os.set_blocking(fd, True)
            with _inbox_lock:
                view = memoryview(line)
                while view:
                    n = os.write(fd, view)
                    view = view[n:]
            return True
        except OSError:  # reader went away mid-write (EPIPE)
            return False
        finally:
            os.close(fd)
    return False


def tail_events(sid: str, offset: int, after: int) -> tuple:
    """Events with seq > after found from byte `offset` on, plus the offset
    to resume from. Only complete lines are consumed, so a line still being
    appended is picked up whole on the next call. Lets the WebSocket poll
    read just the new bytes instead of re-parsing the whole file 5x/second."""
    p = config.events_path(sid)
    try:
        size = p.stat().st_size
    except FileNotFoundError:
        return [], 0
    if size < offset:  # truncated or replaced: start over, seq filter dedupes
        offset = 0
    if size == offset:
        return [], offset
    with open(p, "rb") as fh:
        fh.seek(offset)
        data = fh.read(size - offset)
    end = data.rfind(b"\n")
    if end < 0:
        return [], offset
    out = []
    for raw in data[:end].split(b"\n"):
        raw = raw.strip()
        if not raw:
            continue
        try:
            ev = json.loads(raw)
        except (json.JSONDecodeError, UnicodeDecodeError):
            continue
        if ev.get("seq", 0) > after:
            out.append(ev)
    return out, offset + end + 1


def first_user_text(sid: str, max_lines: int = 400) -> str:
    """Text of the first user message, read from the head of events.jsonl."""
    p = config.events_path(sid)
    try:
        with open(p, "r") as fh:
            for i, line in enumerate(fh):
                if i >= max_lines:
                    break
                try:
                    ev = json.loads(line)
                except json.JSONDecodeError:
                    continue
                if ev.get("type") in ("user", "queued") and (ev.get("text") or "").strip():
                    return ev["text"]
    except OSError:
        pass
    return ""


_TRIM = {"tool_result": ("output",), "tool_call": ("input",)}
TRIM_AT = 6000
TRIM_KEEP = 2000


def compact_event(ev: dict) -> dict:
    """Shrink big tool payloads for history loads. The client fetches the
    whole event from GET /sessions/{sid}/events/{seq} when the user expands it."""
    keys = _TRIM.get(ev.get("type"))
    if not keys:
        return ev
    out = None
    for k in keys:
        v = ev.get(k)
        if isinstance(v, (dict, list)):
            v = json.dumps(v, indent=1)
            if len(v) <= TRIM_AT:
                continue
        if isinstance(v, str) and len(v) > TRIM_AT:
            out = out or dict(ev)
            out[k] = v[:TRIM_KEEP] + "\n\n… %d characters trimmed …\n\n" % (len(v) - 2 * TRIM_KEEP) + v[-TRIM_KEEP:]
            out["truncated"] = True
            out["full_len"] = len(v)
    return out or ev


def read_events_tail(sid: str, tail: int, before: int = 0, skip_superseded: bool = False) -> list:
    """Last `tail` events (optionally only those with seq < before), oldest first.
    Streams the file and keeps a bounded window, so memory stays flat.

    skip_superseded drops assistant_delta events whose message also has a final
    `assistant` event (same text, already complete). About 70% of a long chat's
    events are such deltas; counting them made a page of history a few rows and
    let a page edge cut one long reply into pieces the client couldn't join."""
    import collections
    p = config.events_path(sid)
    if not p.exists():
        return []
    finals, skip = set(), set()
    if skip_superseded:
        # Older claude builds tagged every delta msg_id "stream": those count as
        # superseded once a final assistant message lands in the same turn.
        pending = []
        with open(p, "r") as fh:
            for line in fh:
                if '"assistant' not in line and '"user"' not in line:
                    continue
                try:
                    ev = json.loads(line)
                except json.JSONDecodeError:
                    continue
                t = ev.get("type")
                if t == "assistant":
                    if ev.get("msg_id"):
                        finals.add(ev["msg_id"])
                    skip.update(pending)
                    pending = []
                elif t == "user":
                    pending = []
                elif t == "assistant_delta" and ev.get("msg_id") == "stream":
                    pending.append(ev.get("seq"))
    win = collections.deque(maxlen=max(1, tail))
    with open(p, "r") as fh:
        for line in fh:
            line = line.strip()
            if not line:
                continue
            try:
                ev = json.loads(line)
            except json.JSONDecodeError:
                continue
            if before and ev.get("seq", 0) >= before:
                break
            if ev.get("type") == "assistant_delta" and (ev.get("msg_id") in finals or ev.get("seq") in skip):
                continue
            win.append(ev)
    return list(win)


def read_event(sid: str, seq: int):
    p = config.events_path(sid)
    if not p.exists():
        return None
    with open(p, "r") as fh:
        for line in fh:
            try:
                ev = json.loads(line)
            except json.JSONDecodeError:
                continue
            if ev.get("seq") == seq:
                return ev
    return None


def coalesce_deltas(evs: list) -> list:
    """Merge back-to-back assistant_delta events of one message into one event
    (text joined, seq/ts of the last). Fewer frames and fewer client re-renders,
    same resulting text."""
    out = []
    for ev in evs:
        prev = out[-1] if out else None
        if (prev is not None and ev.get("type") == "assistant_delta" and prev.get("type") == "assistant_delta"
                and prev.get("msg_id") == ev.get("msg_id")):
            merged = dict(prev)
            # seq of the first delta merged in: page back from here, or the
            # older page re-sends the start of this run.
            merged.setdefault("seq_first", prev.get("seq"))
            merged["text"] = (prev.get("text") or "") + (ev.get("text") or "")
            merged["seq"], merged["ts"] = ev.get("seq"), ev.get("ts")
            out[-1] = merged
        else:
            out.append(ev)
    return out
