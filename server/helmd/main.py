import asyncio
import hmac
import json
import os
import re
import shutil
import signal
import subprocess
import time
import urllib.parse
from pathlib import Path
from typing import Optional

from fastapi import FastAPI, Header, HTTPException, Query, Request, UploadFile, File, Form, WebSocket, WebSocketDisconnect
from fastapi.responses import FileResponse, JSONResponse, StreamingResponse
from starlette.background import BackgroundTask

from pydantic import BaseModel

from . import adapters, box, catalog, config, control, drop, files, mission, notebook, notebook_text, pc, previews, reaper, sessionio, titles
from .harnesses import HARNESS_IDS, get_harnesses
from .idgen import new_id

app = FastAPI()

VALID_PERMISSIONS = {"bypass", "acceptEdits", "default", "plan"}
SID_RE = re.compile(r"^[a-z0-9]{1,32}$")


# ---------- auth ----------

def check_auth(authorization: Optional[str] = Header(None)):
    token = config.load_token()
    if not authorization or not authorization.startswith("Bearer "):
        raise HTTPException(401, "missing bearer token")
    if not hmac.compare_digest(authorization[7:].encode(), token.encode()):
        raise HTTPException(401, "bad token")


# ---------- tmux helpers ----------

def tmux_has_session(name: str) -> bool:
    r = subprocess.run(["tmux", "has-session", "-t", name], capture_output=True)
    return r.returncode == 0


def tmux_live_runners() -> set:
    """Names of tmux sessions whose pane is still running. Sessions are made
    with remain-on-exit, so a runner that exited leaves a dead pane behind and
    has-session keeps saying yes; only pane_dead tells the truth."""
    r = subprocess.run(["tmux", "list-panes", "-a", "-F", "#{session_name} #{pane_dead}"],
                       capture_output=True, text=True, errors="replace")
    if r.returncode != 0 and not ("no server" in r.stderr or "No such file" in r.stderr):
        return None  # tmux trouble: unknown, so callers must not act on it
    live = set()
    for line in r.stdout.splitlines():
        name, _, dead = line.rpartition(" ")
        if dead == "0":
            live.add(name)
    return live


def tmux_runner_alive(name: str) -> bool:
    live = tmux_live_runners()
    return tmux_has_session(name) if live is None else name in live


def _reconcile(meta: dict, live: set, detail: str) -> dict:
    """Mark a session exited when it claims idle/running but its runner is
    gone, so the app shows "exited" (and offers resume) instead of a chat that
    silently swallows messages. "starting" is left alone: the runner may still
    be coming up."""
    if live is not None and meta.get("state") in ("running", "idle") and f"hx-{meta['id']}" not in live:
        sessionio.update_meta(meta["id"], state="exited")
        sessionio.append_event(meta["id"], {"type": "status", "state": "exited", "detail": detail})
        meta = sessionio.read_meta(meta["id"]) or meta
    return meta


def tmux_kill_session(name: str) -> None:
    subprocess.run(["tmux", "kill-session", "-t", name], capture_output=True)


def tmux_start_runner(sid: str, cwd: str) -> None:
    name = f"hx-{sid}"
    if tmux_has_session(name):
        tmux_kill_session(name)
    if pc.is_win_path(cwd):
        cwd = str(config.session_dir(sid))  # a PC chat: the box side runs in its session dir
    Path(cwd).mkdir(parents=True, exist_ok=True)
    subprocess.run(
        ["tmux", "new-session", "-d", "-s", name, "-c", cwd,
         "-e", f"HELM_HOME={config.HELM_HOME}", config.HELM_RUNNER, sid],
        check=True,
    )
    subprocess.run(["tmux", "set-option", "-t", name, "remain-on-exit", "on"], capture_output=True)


# ---------- startup ----------

@app.on_event("startup")
def on_startup():
    config.ensure_dirs()
    config.load_token()  # fail fast if missing
    reaper.start_background()
    control.start_background()
    # Reconcile: any session claiming to be alive but with no tmux session
    # behind it (e.g. the box rebooted) is marked exited.
    if not config.SESSIONS_DIR.exists():
        return
    live = tmux_live_runners()
    for d in config.SESSIONS_DIR.iterdir():
        if not d.is_dir():
            continue
        sid = d.name
        meta = sessionio.read_meta(sid)
        if not meta:
            continue
        if live is None:
            break
        if meta.get("state") in ("starting", "running", "idle") and f"hx-{sid}" not in live:
            sessionio.update_meta(sid, state="exited")
            sessionio.append_event(sid, {"type": "status", "state": "exited",
                                          "detail": "helmd restart: runner/tmux not found"})
    # Give older chats a real title and a category, newest first, in the background.
    untitled = []
    for d in config.SESSIONS_DIR.iterdir():
        m = sessionio.read_meta(d.name) if d.is_dir() else None
        if m and m.get("title_source") not in ("user", "auto"):
            untitled.append((m.get("updated", 0), d.name))
    titles.backfill([sid for _, sid in sorted(untitled, reverse=True)[:200]])


# ---------- REST ----------

@app.get("/health")
def health():
    return {"ok": True, "version": "1"}


@app.get("/harnesses")
def harnesses(authorization: Optional[str] = Header(None)):
    check_auth(authorization)
    return get_harnesses()


@app.get("/sessions")
def list_sessions(authorization: Optional[str] = Header(None)):
    check_auth(authorization)
    out = []
    if config.SESSIONS_DIR.exists():
        live = tmux_live_runners()
        for d in config.SESSIONS_DIR.iterdir():
            meta = sessionio.read_meta(d.name)
            if meta:
                m = _reconcile(meta, live, "runner is not running")
                # The list is loaded often; per-chat slash-command lists made up ~90%
                # of it. Clients get those from GET /sessions/{id}/commands.
                m = _public(m)
                m.pop("commands", None)
                if not m.get("category"):
                    m["category"] = titles.category_for_cwd(m.get("cwd") or "") or titles.GENERAL
                try:
                    previews.add(m)
                except Exception:  # a preview must never cost the list
                    pass
                out.append(m)
    out.sort(key=lambda m: m.get("updated", 0), reverse=True)
    return out


@app.post("/sessions")
async def create_session(request: Request, authorization: Optional[str] = Header(None)):
    check_auth(authorization)
    body = await request.json()
    harness = body.get("harness")
    if harness not in HARNESS_IDS:
        raise HTTPException(400, f"unknown harness {harness!r}")
    hx = next(h for h in get_harnesses() if h["id"] == harness)
    if not hx["available"]:
        raise HTTPException(400, f"{hx['name']} is not available right now")
    # Every chat gets a definite model, so it can always be shown.
    model = body.get("model") or hx["default_model"]
    if hx["models"]:
        model = catalog.resolve(harness, model)
        if not model:
            raise HTTPException(400, f"{hx['name']} has no model {body.get('model')!r}")
    permission = body.get("permission", "bypass")
    if permission not in VALID_PERMISSIONS:
        raise HTTPException(400, f"bad permission {permission!r}")
    host = hx["host"]
    if host == "pc":
        cwd = body.get("cwd") or pc.PC_HOME
        if not pc.is_win_path(cwd):
            raise HTTPException(400, "a PC chat needs a Windows folder like C:/Users/you/project")
        cwd = pc.norm(cwd)
    else:
        cwd = body.get("cwd") or str(Path.home())
        if pc.is_win_path(cwd):
            raise HTTPException(400, f"{cwd} is a PC folder; pick Claude Code PC")
    sid = new_id()
    now = time.time()
    text = body.get("text")
    title = titles.fallback_title(text or "") or "New chat"
    meta = {
        "id": sid, "title": title, "harness": harness,
        "category": titles.category_for_cwd(cwd) or titles.GENERAL,
        "profile": body.get("profile"), "model": model,
        "cwd": cwd, "permission": permission, "state": "starting",
        "created": now, "updated": now, "last_seq": 0,
        "native_session_id": None, "tmux": f"hx-{sid}", "host": host,
    }
    sdir = config.session_dir(sid)
    sdir.mkdir(parents=True, exist_ok=True)
    config.uploads_dir(sid).mkdir(parents=True, exist_ok=True)
    sessionio.write_meta(sid, meta)
    config.events_path(sid).touch()
    os.mkfifo(str(config.inbox_path(sid)))
    tmux_start_runner(sid, cwd)
    if text:
        ok = await asyncio.get_event_loop().run_in_executor(
            None, sessionio.write_inbox, sid, {"op": "message", "text": text,
                                                "attachments": body.get("attachments", [])})
        if ok:
            titles.schedule(sid, text, meta)
        if not ok:
            sessionio.append_event(sid, {"type": "error", "text": "runner did not come up to accept first message"})
    return _public(sessionio.read_meta(sid))


def _public(meta: dict) -> dict:
    """Session as clients see it: the model actually in use, with its name."""
    model = meta.get("active_model") or meta.get("model") or _last_model(meta) \
        or catalog.default_model(meta["harness"])
    alias = catalog.resolve(meta["harness"], model) or model
    return {**meta, "active_model": alias, "model_label": catalog.label(alias)}


_OLD_MODEL = re.compile(r"session started \(model=([^)\"]+)\)")


def _last_model(meta: dict):
    """Chats from before active_model was stored: read it once from the log."""
    if "active_model" in meta:
        return None
    try:
        with open(config.events_path(meta["id"]), "rb") as fh:
            fh.seek(max(0, os.path.getsize(fh.name) - 2_000_000))
            lines = [l for l in fh.read().splitlines() if b"session started (model=" in l]
    except OSError:
        return None
    model = None
    for line in reversed(lines):   # tool output can quote the same words
        try:
            ev = json.loads(line)
        except ValueError:
            continue
        found = _OLD_MODEL.match(ev.get("text") or "") if ev.get("type") == "system" else None
        if found:
            model = found[1]
            break
    if model == "default" or (meta["harness"] in catalog.CLAUDE_HARNESSES
                              and not (model or "").startswith("claude-")):
        model = None
    sessionio.update_meta(meta["id"], _touch=False, active_model=model)
    return model


def _require_session(sid: str) -> dict:
    if not SID_RE.match(sid or ""):
        raise HTTPException(404, "no such session")
    meta = sessionio.read_meta(sid)
    if not meta:
        raise HTTPException(404, "no such session")
    return meta


@app.get("/sessions/{sid}")
def get_session(sid: str, authorization: Optional[str] = Header(None)):
    check_auth(authorization)
    return _public(_reconcile(_require_session(sid), tmux_live_runners(), "runner is not running"))


@app.patch("/sessions/{sid}")
async def patch_session(sid: str, request: Request, authorization: Optional[str] = Header(None)):
    check_auth(authorization)
    meta = _require_session(sid)
    body = await request.json()
    fields = {}
    if "title" in body:
        fields["title"] = str(body["title"] or "").strip()[:120] or meta.get("title")
        fields["title_source"] = "user"
    if "category" in body:
        fields["category"] = str(body["category"] or "").strip()[:60] or titles.GENERAL
    for flag in ("pinned", "archived"):
        if flag in body:
            fields[flag] = bool(body[flag])
    if "model" in body:
        return _public(await _switch_model(sid, meta, body.get("model") or None, fields))
    # Pinning or archiving is not activity: keep the chat's place in the list.
    touch = not fields or bool(set(fields) - {"pinned", "archived"})
    return _public(sessionio.update_meta(sid, _touch=touch, **fields))


async def _switch_model(sid: str, meta: dict, model, fields: dict) -> dict:
    """Change a chat's model mid-conversation; the transcript is kept. A live
    runner does the switch and reports it as a `model` event; otherwise it
    applies when the chat next starts."""
    loop = asyncio.get_event_loop()
    harness = meta["harness"]
    if not catalog.model_info(harness):
        raise HTTPException(400, f"{harness} has a fixed model")
    wanted = catalog.resolve(harness, model or catalog.default_model(harness))
    if not wanted:
        raise HTTPException(400, f"unknown model for {harness}: {model}")
    if fields:
        meta = sessionio.update_meta(sid, **fields)
    live = tmux_runner_alive(f"hx-{sid}")
    # A live runner may have another switch on the way: only it can tell.
    if not (live and meta.get("runner") == 2) and wanted == (meta.get("active_model") or meta.get("model")):
        return meta if meta.get("model") == wanted else sessionio.update_meta(sid, _touch=False, model=wanted)
    if live and meta.get("runner") == 2:
        if not await loop.run_in_executor(
                None, sessionio.write_inbox, sid, {"op": "set_model", "model": wanted}, 12.0):
            raise HTTPException(503, "runner not accepting input")
        # active_model follows once the harness confirms; answer with the choice.
        return {**sessionio.read_meta(sid), "model": wanted, "active_model": wanted}
    if live and meta.get("state") == "running":
        raise HTTPException(409, "a turn is running; stop it or wait, then switch model")
    meta = sessionio.update_meta(sid, _touch=False, model=wanted, active_model=wanted)
    name = catalog.label(wanted)
    sessionio.append_event(sid, {"type": "model", "model": wanted, "label": name})
    sessionio.append_event(sid, {"type": "system", "kind": "model", "text": f"Now using {name}"})
    if live:   # a runner from before in-place switching
        sessionio.update_meta(sid, state="starting")
        await loop.run_in_executor(None, tmux_start_runner, sid, meta["cwd"])
    return sessionio.read_meta(sid)


@app.delete("/sessions/{sid}")
def delete_session(sid: str, purge: int = Query(0), authorization: Optional[str] = Header(None)):
    check_auth(authorization)
    meta = _require_session(sid)
    tmux_kill_session(f"hx-{sid}")
    if purge:
        shutil.rmtree(config.session_dir(sid), ignore_errors=True)
    elif meta.get("state") != "exited":
        sessionio.update_meta(sid, state="exited")
        sessionio.append_event(sid, {"type": "status", "state": "exited", "detail": "stopped"})
    return {"ok": True}


@app.get("/sessions/{sid}/events")
def get_events(sid: str, after: int = 0, limit: int = 500, tail: int = 0, before: int = 0,
               compact: int = 0, authorization: Optional[str] = Header(None)):
    """after/limit: page forward (as before). tail=N: the last N events (seq < before
    if given), for opening a chat at the bottom and paging back. compact=1 trims big
    tool payloads (marked truncated/full_len) and merges streaming deltas."""
    check_auth(authorization)
    _require_session(sid)
    if tail > 0:
        evs = sessionio.read_events_tail(sid, min(tail, 5000), before, skip_superseded=bool(compact))
    else:
        evs = sessionio.read_events(sid, after=after, limit=limit)
    if compact:
        evs = [sessionio.compact_event(e) for e in sessionio.coalesce_deltas(evs)]
    return evs


@app.get("/sessions/{sid}/events/{seq}")
def get_event(sid: str, seq: int, authorization: Optional[str] = Header(None)):
    check_auth(authorization)
    _require_session(sid)
    ev = sessionio.read_event(sid, seq)
    if ev is None:
        raise HTTPException(404, "no such event")
    return ev


@app.post("/sessions/{sid}/messages")
async def post_message(sid: str, request: Request, authorization: Optional[str] = Header(None)):
    check_auth(authorization)
    meta = _require_session(sid)
    body = await request.json()
    # A typed "/model X" in a claude chat: keep meta in step so the header,
    # the model picker and any later runner restart all use the new model.
    m = re.match(r"^/model\s+(\S+)\s*$", body.get("text") or "")
    if m and meta["harness"] == "claude" and meta.get("runner") != 2:
        want = None if m.group(1) == "default" else m.group(1)
        if want != meta.get("model"):
            meta = sessionio.update_meta(sid, model=want)
    loop = asyncio.get_event_loop()
    revived = await loop.run_in_executor(None, _ensure_runner, sid, meta)
    ok = await loop.run_in_executor(
        None, sessionio.write_inbox, sid, _message_op(body), 30.0 if revived else 12.0)
    if not ok:
        raise HTTPException(503, "runner not accepting input")
    if meta.get("archived"):
        sessionio.update_meta(sid, archived=False)  # back in use
    titles.schedule(sid, body.get("text") or "", meta)
    # Messages sent mid-turn are queued by the runner, not rejected.
    return {"ok": True, "queued": meta.get("state") == "running" or bool(meta.get("queue")),
            "revived": revived}


def _ensure_runner(sid: str, meta: dict) -> bool:
    """If the chat's tmux runner is gone (tmux server restart, reaper, crash),
    restart it so the message is delivered instead of timing out with 503.
    Returns True when a runner was (re)started."""
    if tmux_runner_alive(f"hx-{sid}"):
        return False
    sessionio.append_event(sid, {"type": "status", "state": "starting",
                                  "detail": "runner was not running; restarted on send"})
    sessionio.update_meta(sid, state="starting")
    tmux_start_runner(sid, meta["cwd"])
    return True


def _message_op(body: dict) -> dict:
    return {"op": "message", "text": body.get("text", ""),
            "attachments": body.get("attachments", []), "client_id": body.get("client_id")}


@app.delete("/sessions/{sid}/queue/{qid}")
async def dequeue_one(sid: str, qid: str, authorization: Optional[str] = Header(None)):
    check_auth(authorization)
    _require_session(sid)
    ok = await asyncio.get_event_loop().run_in_executor(
        None, sessionio.write_inbox, sid, {"op": "dequeue", "queue_id": qid})
    if not ok:
        raise HTTPException(503, "runner not accepting input")
    return {"ok": True}


@app.delete("/sessions/{sid}/queue")
async def dequeue_all(sid: str, authorization: Optional[str] = Header(None)):
    check_auth(authorization)
    _require_session(sid)
    ok = await asyncio.get_event_loop().run_in_executor(
        None, sessionio.write_inbox, sid, {"op": "dequeue", "queue_id": None})
    if not ok:
        raise HTTPException(503, "runner not accepting input")
    return {"ok": True}


@app.get("/sessions/{sid}/commands")
def session_commands(sid: str, authorization: Optional[str] = Header(None)):
    check_auth(authorization)
    meta = _require_session(sid)
    if meta["harness"] not in adapters.CLAUDE_FAMILY:
        return {"commands": adapters.known_commands(meta), "details": [], "shell": True}
    details = catalog.command_details(meta)
    return {"commands": [c["name"] for c in details], "details": details, "shell": True}


@app.get("/usage")
def usage(authorization: Optional[str] = Header(None)):
    check_auth(authorization)
    return catalog.usage()


@app.post("/sessions/{sid}/interrupt")
async def interrupt_session(sid: str, authorization: Optional[str] = Header(None)):
    check_auth(authorization)
    _require_session(sid)
    ok = await asyncio.get_event_loop().run_in_executor(
        None, sessionio.write_inbox, sid, {"op": "interrupt"})
    if not ok:
        raise HTTPException(503, "runner not accepting input")
    return {"ok": True}


@app.post("/sessions/{sid}/resume")
def resume_session(sid: str, authorization: Optional[str] = Header(None)):
    check_auth(authorization)
    meta = _require_session(sid)
    sessionio.update_meta(sid, state="starting")
    tmux_start_runner(sid, meta["cwd"])
    return _public(sessionio.read_meta(sid))


@app.post("/upload")
async def upload(file: UploadFile = File(...), session_id: str = Form(...),
                  authorization: Optional[str] = Header(None)):
    check_auth(authorization)
    _require_session(session_id)
    dest = await _save_upload(file, config.uploads_dir(session_id))
    return {"path": str(dest)}


async def _save_upload(file: UploadFile, udir: Path) -> Path:
    """Streams an upload into udir without overwriting: a clash becomes name-1.ext."""
    udir.mkdir(parents=True, exist_ok=True)
    name = Path(file.filename or "").name or f"upload-{int(time.time())}"
    stem, suffix = Path(name).stem, Path(name).suffix
    dest, n = udir / name, 1
    while dest.exists():
        dest, n = udir / f"{stem}-{n}{suffix}", n + 1
    with dest.open("wb") as out:
        while chunk := await file.read(1 << 20):
            out.write(chunk)
    return dest


@app.get("/dirs")
def dirs(path: str = Query(str(Path.home())), authorization: Optional[str] = Header(None)):
    check_auth(authorization)
    if pc.is_win_path(path):
        listing = _pc(pc.list_dir, path, True)
        return {"path": listing["path"], "parent": listing.get("parent"), "host": "pc",
                "entries": [{"name": e["name"], "is_dir": True, "hidden": bool(e.get("hidden"))}
                            for e in listing["entries"]]}
    p = Path(path)
    if not p.is_dir():
        raise HTTPException(400, "not a directory")
    entries = []
    try:
        for e in sorted(p.iterdir(), key=lambda x: x.name.lower()):
            if e.is_dir():
                entries.append({"name": e.name, "is_dir": True})
    except PermissionError:
        pass
    return {"path": str(p), "entries": entries}


@app.get("/quota")
def quota(authorization: Optional[str] = Header(None)):
    check_auth(authorization)
    qa = shutil.which("quota-axi")
    if not qa:
        return {}
    try:
        out = subprocess.run([qa, "--json"], capture_output=True, text=True, timeout=15).stdout
        return json.loads(out)
    except Exception:
        return {}


# ---------- mission (box-wide dashboard) ----------

@app.get("/mission/summary")
def mission_summary(authorization: Optional[str] = Header(None)):
    check_auth(authorization)
    return mission.summary()


@app.get("/mission")
def mission_full(graph: int = Query(0), authorization: Optional[str] = Header(None)):
    check_auth(authorization)
    return mission.full(graph=bool(graph))


@app.get("/mission/graph")
def mission_graph(authorization: Optional[str] = Header(None)):
    check_auth(authorization)
    return mission.graph()


class MissionLink(BaseModel):
    a: str
    b: str
    note: str = ""
    reject: bool = False


@app.post("/mission/links")
def mission_link(body: MissionLink, authorization: Optional[str] = Header(None)):
    check_auth(authorization)
    r = mission.link(body.a, body.b, body.note, body.reject)
    if not r["ok"]:
        raise HTTPException(400, r["error"])
    return r


@app.delete("/mission/links/{link_id}")
def mission_unlink(link_id: str, authorization: Optional[str] = Header(None)):
    check_auth(authorization)
    r = mission.unlink(link_id)
    if not r["ok"]:
        raise HTTPException(404, r["error"])
    return r


@app.post("/mission/refresh")
def mission_refresh(authorization: Optional[str] = Header(None)):
    check_auth(authorization)
    return mission.refresh()


@app.post("/mission/attention/{item_id}/{action}")
def mission_attention(item_id: str, action: str, days: int = Query(1),
                      authorization: Optional[str] = Header(None)):
    check_auth(authorization)
    r = mission.act(item_id, action, days)
    if not r["ok"]:
        raise HTTPException(400, r["error"])
    return r


# ---------- notebook ----------

def _nb(authorization, fn, *args, **kw):
    check_auth(authorization)
    try:
        return fn(*args, **kw)
    except notebook.Error as e:
        if e.extra:
            return JSONResponse({"detail": str(e), **e.extra}, status_code=e.code)
        raise HTTPException(e.code, str(e))


class BookBody(BaseModel):
    title: Optional[str] = None
    color: Optional[str] = None
    track: Optional[str] = None


class SectionBody(BaseModel):
    title: str


class NoteBody(BaseModel):
    id: Optional[str] = None  # new notes only
    title: Optional[str] = None
    body: Optional[str] = None
    book: Optional[str] = None
    section: Optional[str] = None
    pinned: Optional[bool] = None
    rev: Optional[int] = None
    restore: bool = False


class SourceBody(BaseModel):
    url: str = ""
    title: str = ""
    text: str = ""


class AskBody(BaseModel):
    question: str


@app.get("/notebook")
def notebook_home(authorization: Optional[str] = Header(None)):
    return _nb(authorization, notebook.overview)


@app.get("/notebook/search")
def notebook_search(q: str = Query(""), book: str = Query(""), authorization: Optional[str] = Header(None)):
    return _nb(authorization, notebook.search, q, book)


@app.get("/notebook/trash")
def notebook_trash(authorization: Optional[str] = Header(None)):
    return _nb(authorization, notebook.trash)


@app.post("/notebook/books")
def notebook_book_new(body: BookBody, authorization: Optional[str] = Header(None)):
    return _nb(authorization, notebook.save_book, None, body.title, body.color, body.track)


@app.get("/notebook/books/{book_id}")
def notebook_book(book_id: str, authorization: Optional[str] = Header(None)):
    return _nb(authorization, notebook.book, book_id)


@app.patch("/notebook/books/{book_id}")
def notebook_book_edit(book_id: str, body: BookBody, authorization: Optional[str] = Header(None)):
    return _nb(authorization, notebook.save_book, book_id, body.title, body.color, body.track)


@app.delete("/notebook/books/{book_id}")
def notebook_book_delete(book_id: str, authorization: Optional[str] = Header(None)):
    return _nb(authorization, notebook.delete_book, book_id)


@app.post("/notebook/books/{book_id}/sections")
def notebook_section_new(book_id: str, body: SectionBody, authorization: Optional[str] = Header(None)):
    return _nb(authorization, notebook.save_section, book_id=book_id, title=body.title)


@app.patch("/notebook/sections/{section_id}")
def notebook_section_edit(section_id: str, body: SectionBody, authorization: Optional[str] = Header(None)):
    return _nb(authorization, notebook.save_section, section_id=section_id, title=body.title)


@app.delete("/notebook/sections/{section_id}")
def notebook_section_delete(section_id: str, authorization: Optional[str] = Header(None)):
    return _nb(authorization, notebook.delete_section, section_id)


@app.post("/notebook/notes")
def notebook_note_new(body: NoteBody, authorization: Optional[str] = Header(None)):
    return _nb(authorization, notebook.create_note, body.title or "", body.body or "", body.book, body.section,
               bool(body.pinned), body.id)


@app.get("/notebook/notes/{note_id}")
def notebook_note(note_id: str, authorization: Optional[str] = Header(None)):
    return _nb(authorization, notebook.note, note_id)


@app.patch("/notebook/notes/{note_id}")
def notebook_note_edit(note_id: str, body: NoteBody, authorization: Optional[str] = Header(None)):
    return _nb(authorization, notebook.update_note, note_id, body.model_dump(exclude_unset=True))


@app.delete("/notebook/notes/{note_id}")
def notebook_note_delete(note_id: str, forever: bool = Query(False), authorization: Optional[str] = Header(None)):
    return _nb(authorization, notebook.delete_note, note_id, forever)


@app.post("/notebook/books/{book_id}/sources")
def notebook_source_new(book_id: str, body: SourceBody, authorization: Optional[str] = Header(None)):
    return _nb(authorization, notebook.add_source, book_id, url=body.url, title=body.title, text=body.text)


@app.post("/notebook/books/{book_id}/files")
def notebook_source_file(book_id: str, file: UploadFile = File(...), authorization: Optional[str] = Header(None)):
    check_auth(authorization)
    data = file.file.read(notebook_text.MAX_BYTES + 1)
    if len(data) > notebook_text.MAX_BYTES:
        raise HTTPException(413, "that file is larger than 25 MB")
    return _nb(authorization, notebook.add_source, book_id, data=data, filename=Path(file.filename or "").name)


@app.get("/notebook/sources/{source_id}")
def notebook_source(source_id: str, authorization: Optional[str] = Header(None)):
    return _nb(authorization, notebook.source, source_id)


@app.delete("/notebook/sources/{source_id}")
def notebook_source_delete(source_id: str, authorization: Optional[str] = Header(None)):
    return _nb(authorization, notebook.delete_source, source_id)


@app.post("/notebook/sources/{source_id}/retry")
def notebook_source_retry(source_id: str, authorization: Optional[str] = Header(None)):
    return _nb(authorization, notebook.retry_source, source_id)


@app.post("/notebook/sources/{source_id}/summary")
def notebook_source_summary(source_id: str, authorization: Optional[str] = Header(None)):
    return _nb(authorization, notebook.summarise, source_id=source_id)


@app.post("/notebook/books/{book_id}/summary")
def notebook_book_summary(book_id: str, authorization: Optional[str] = Header(None)):
    return _nb(authorization, notebook.summarise, book_id=book_id)


@app.post("/notebook/books/{book_id}/ask")
def notebook_ask(book_id: str, body: AskBody, authorization: Optional[str] = Header(None)):
    return _nb(authorization, notebook.ask, book_id, body.question)


@app.delete("/notebook/answers/{answer_id}")
def notebook_answer_delete(answer_id: str, authorization: Optional[str] = Header(None)):
    return _nb(authorization, notebook.delete_answer, answer_id)


# ---------- box remote control ----------

@app.get("/box/system")
def box_system(authorization: Optional[str] = Header(None)):
    check_auth(authorization)
    return box.system_status()


@app.get("/box/tmux")
def box_tmux(authorization: Optional[str] = Header(None)):
    check_auth(authorization)
    return {"sessions": reaper.sessions_with_idle()}


class ReaperConfig(BaseModel):
    enabled: Optional[bool] = None
    idle_hours: Optional[float] = None
    include_non_helm: Optional[bool] = None


@app.get("/box/reaper")
def box_reaper(authorization: Optional[str] = Header(None)):
    check_auth(authorization)
    return reaper.status()


@app.put("/box/reaper")
def box_reaper_set(body: ReaperConfig, authorization: Optional[str] = Header(None)):
    check_auth(authorization)
    reaper.save(**{k: v for k, v in body.dict().items() if v is not None})
    return reaper.status()


@app.post("/box/reaper/run")
def box_reaper_run(authorization: Optional[str] = Header(None)):
    check_auth(authorization)
    return {"killed": reaper.run_once(), **reaper.status()}


@app.get("/box/tmux/{name}/capture")
def box_tmux_capture(name: str, lines: int = Query(200),
                     authorization: Optional[str] = Header(None)):
    check_auth(authorization)
    return {"name": name, "text": box.tmux_capture(name, lines)}


class TmuxSend(BaseModel):
    keys: str


@app.post("/box/tmux/{name}/send")
def box_tmux_send(name: str, body: TmuxSend, authorization: Optional[str] = Header(None)):
    check_auth(authorization)
    return {"ok": box.tmux_send(name, body.keys)}


@app.delete("/box/tmux/{name}")
def box_tmux_kill(name: str, authorization: Optional[str] = Header(None)):
    check_auth(authorization)
    return {"ok": box.tmux_kill(name)}


@app.get("/box/services")
def box_services(authorization: Optional[str] = Header(None)):
    check_auth(authorization)
    return {"services": box.service_status()}


@app.post("/box/services/{name}/{action}")
def box_service_action(name: str, action: str, authorization: Optional[str] = Header(None)):
    check_auth(authorization)
    return box.service_action(name, action)


@app.get("/box/claude-sessions")
def box_claude_sessions(limit: int = Query(40), authorization: Optional[str] = Header(None)):
    check_auth(authorization)
    return {"sessions": box.claude_sessions(limit)}


@app.get("/box/claude-sessions/{project}/{sid}")
def box_claude_transcript(project: str, sid: str, tail: int = Query(60),
                          authorization: Optional[str] = Header(None)):
    check_auth(authorization)
    return box.claude_transcript(project, sid, tail)


@app.get("/box/burst")
def box_burst(authorization: Optional[str] = Header(None)):
    check_auth(authorization)
    return {"models": box.burst_status()}


@app.post("/box/burst/{model}/{action}")
def box_burst_action(model: str, action: str, authorization: Optional[str] = Header(None)):
    check_auth(authorization)
    return box.burst_action(model, action)


class ShellBody(BaseModel):
    cmd: str
    cwd: Optional[str] = None
    timeout: int = 120


@app.get("/box/git")
def box_git(path: str = Query(...), authorization: Optional[str] = Header(None)):
    """Read-only git status + diff of a folder (the Windows Changes panel)."""
    check_auth(authorization)
    return box.git_info(path)


@app.post("/box/shell")
def box_shell(body: ShellBody, authorization: Optional[str] = Header(None)):
    check_auth(authorization)
    return box.run_shell(body.cmd, body.cwd, body.timeout)


@app.post("/box/upload")
async def box_upload(file: UploadFile = File(...), dir: str = Form(config.BOX_UPLOADS_DIR),
                     rel: Optional[str] = Form(None), overwrite: bool = Form(False),
                     authorization: Optional[str] = Header(None)):
    """rel (e.g. "Folder/sub/a.pdf") rebuilds a folder tree under dir, one file per request."""
    check_auth(authorization)
    dest = _fs(files.upload_target, dir, file.filename, rel, overwrite)
    part = dest.with_name(f".{dest.name}.helmpart")
    try:
        with part.open("wb") as out:
            while chunk := await file.read(1 << 20):
                out.write(chunk)
        os.replace(part, dest)
    finally:
        part.unlink(missing_ok=True)
    return {"path": str(dest), "size": dest.stat().st_size}


# ---------- file manager ----------

def _fs(fn, *args):
    try:
        return fn(*args)
    except files.FsError as e:
        raise HTTPException(e.status, e.msg)
    except PermissionError:
        raise HTTPException(403, "permission denied")
    except FileNotFoundError:
        raise HTTPException(404, "not found")


@app.get("/box/fs/list")
def fs_list(path: str = Query(str(Path.home())), authorization: Optional[str] = Header(None)):
    check_auth(authorization)
    return _fs(files.list_dir, path)


@app.get("/box/fs/tree")
def fs_tree(path: str = Query(...), authorization: Optional[str] = Header(None)):
    check_auth(authorization)
    return _fs(files.tree, path)


@app.get("/box/fs/download")
def fs_download(path: str = Query(...), authorization: Optional[str] = Header(None)):
    """A file as-is; a directory as a streamed zip."""
    check_auth(authorization)
    p = _fs(files.abs_path, path)
    if p.is_file():
        return FileResponse(p, filename=p.name, media_type="application/octet-stream")
    if p.is_dir():
        quoted = urllib.parse.quote(p.name + ".zip")
        return StreamingResponse(files.zip_stream(str(p)), media_type="application/zip",
                                 headers={"Content-Disposition": f"attachment; filename*=UTF-8''{quoted}"})
    raise HTTPException(404, "not found")


class FsPath(BaseModel):
    path: str
    unique: bool = False


class FsMove(BaseModel):
    src: str
    dst: str


@app.post("/box/fs/mkdir")
def fs_mkdir(body: FsPath, authorization: Optional[str] = Header(None)):
    """unique=true returns a fresh name (Folder-1) instead of merging into an existing dir."""
    check_auth(authorization)
    return {"path": str(_fs(files.mkdir, body.path, body.unique))}


@app.post("/box/fs/move")
def fs_move(body: FsMove, authorization: Optional[str] = Header(None)):
    check_auth(authorization)
    return {"path": str(_fs(files.rename, body.src, body.dst))}


@app.post("/box/fs/copy")
def fs_copy(body: FsMove, authorization: Optional[str] = Header(None)):
    """Files or whole folders. Never overwrites."""
    check_auth(authorization)
    return {"path": str(_fs(files.copy, body.src, body.dst))}


@app.post("/box/fs/delete")
def fs_delete(body: FsPath, authorization: Optional[str] = Header(None)):
    """Moves to ~/.helm/trash (purged after a week), never unlinks directly."""
    check_auth(authorization)
    return {"trashed": str(_fs(files.trash, body.path))}


# ---------- drop (phone <-> box file thread) ----------

def _drop(fn, *args):
    try:
        return _fs(fn, *args)
    except drop.DropError as e:
        raise HTTPException(e.status, e.msg)


class DropNote(BaseModel):
    text: str
    sender: str = "phone"


class DropSend(BaseModel):
    path: str
    caption: str = ""
    in_place: bool = False  # point at the original instead of snapshotting into to-phone/
    sender: str = "box"     # who sent it: box, or pc when the Windows app sends a folder it uploaded


@app.get("/drop")
def drop_list(after: int = 0, authorization: Optional[str] = Header(None)):
    check_auth(authorization)
    return drop.list_items(after)


@app.post("/drop/upload")
async def drop_upload(file: UploadFile = File(...), caption: str = Form(""), sender: str = Form("phone"),
                      authorization: Optional[str] = Header(None)):
    check_auth(authorization)
    dest = drop.incoming_target(file.filename)
    part = dest.with_name(f".{dest.name}.helmpart")
    try:
        with part.open("wb") as out:
            while chunk := await file.read(1 << 20):
                out.write(chunk)
        os.replace(part, dest)
    finally:
        part.unlink(missing_ok=True)
    return drop.record_incoming(dest, caption, sender)


@app.post("/drop/note")
def drop_note(body: DropNote, authorization: Optional[str] = Header(None)):
    check_auth(authorization)
    return _drop(drop.note, body.text, body.sender)


@app.post("/drop/send")
def drop_send(body: DropSend, authorization: Optional[str] = Header(None)):
    check_auth(authorization)
    return _drop(drop.send_to_phone, body.path, body.caption, not body.in_place, body.sender)


@app.delete("/drop/{item_id}")
def drop_delete(item_id: int, delete_file: int = Query(0), authorization: Optional[str] = Header(None)):
    check_auth(authorization)
    return _drop(drop.delete, item_id, bool(delete_file))


# ---------- WebSocket ----------

@app.websocket("/sessions/{sid}/stream")
async def stream(ws: WebSocket, sid: str):
    token = ws.headers.get("authorization")
    if token and token.startswith("Bearer "):
        token = token[7:]
    elif ws.headers.get("x-helm-route") != "public":
        # Query-param fallback only on wg0; the public Caddy route logs URLs.
        token = ws.query_params.get("token")
    else:
        token = None
    try:
        expected = config.load_token()
    except Exception:
        expected = None
    if not token or not expected or not hmac.compare_digest(token.encode(), expected.encode()):
        await ws.close(code=4401)
        return
    meta = sessionio.read_meta(sid) if SID_RE.match(sid or "") else None
    if not meta:
        await ws.close(code=4404)
        return
    await ws.accept()
    try:
        after = max(0, int(ws.query_params.get("after", 0)))
    except ValueError:
        after = 0

    stop = asyncio.Event()

    async def sender():
        last_sent = after
        last_ping = time.time()
        offset = 0
        loop = asyncio.get_event_loop()
        while not stop.is_set():
            # Byte-offset tail: only new bytes are parsed, and off the event
            # loop, so a multi-MB chat no longer stalls every other request.
            evs, offset = await loop.run_in_executor(
                None, sessionio.tail_events, sid, offset, last_sent)
            # Merge deltas and trim huge tool payloads: a reconnect to a long chat
            # used to replay megabytes (1.6 MB on one chat) and stalled the phone.
            # Full payloads stay available from GET /sessions/{id}/events/{seq}.
            for ev in (sessionio.compact_event(e) for e in sessionio.coalesce_deltas(evs)):
                await ws.send_text(json.dumps(ev))
                last_sent = ev["seq"]
            if time.time() - last_ping >= 20:
                await ws.send_text(json.dumps({"type": "ping"}))
                last_ping = time.time()
            await asyncio.sleep(0.1 if evs else 0.15)

    async def receiver():
        try:
            while True:
                raw = await ws.receive_text()
                try:
                    msg = json.loads(raw)
                except json.JSONDecodeError:
                    continue
                if msg.get("type") == "message":
                    loop = asyncio.get_event_loop()
                    m = sessionio.read_meta(sid) or meta
                    revived = await loop.run_in_executor(None, _ensure_runner, sid, m)
                    ok = await loop.run_in_executor(
                        None, sessionio.write_inbox, sid, _message_op(msg),
                        30.0 if revived else 12.0)
                    if not ok:
                        sessionio.append_event(sid, {"type": "error", "text": "message not delivered: runner not accepting input"})
                    else:
                        if m.get("archived"):
                            sessionio.update_meta(sid, archived=False)  # back in use
                        titles.schedule(sid, msg.get("text") or "", m)
                elif msg.get("type") == "dequeue":
                    await asyncio.get_event_loop().run_in_executor(
                        None, sessionio.write_inbox, sid,
                        {"op": "dequeue", "queue_id": msg.get("queue_id")})
                elif msg.get("type") == "interrupt":
                    await asyncio.get_event_loop().run_in_executor(
                        None, sessionio.write_inbox, sid, {"op": "interrupt"})
        except WebSocketDisconnect:
            pass
        finally:
            stop.set()

    send_task = asyncio.create_task(sender())
    recv_task = asyncio.create_task(receiver())
    try:
        await asyncio.wait([send_task, recv_task], return_when=asyncio.FIRST_COMPLETED)
    finally:
        stop.set()
        send_task.cancel()
        recv_task.cancel()


# ---------- box controller (control.py) ----------

@app.get("/box/overview")
def box_overview(authorization: Optional[str] = Header(None)):
    check_auth(authorization)
    return control.overview()


@app.get("/box/metrics")
def box_metrics(minutes: int = Query(60), points: int = Query(180),
                authorization: Optional[str] = Header(None)):
    check_auth(authorization)
    return control.metrics(minutes, points)


@app.get("/box/disks")
def box_disks(authorization: Optional[str] = Header(None)):
    check_auth(authorization)
    return {"disks": control.disks()}


@app.get("/box/docker")
def box_docker(stats: int = Query(0), authorization: Optional[str] = Header(None)):
    check_auth(authorization)
    return control.docker_list(with_stats=bool(stats))


@app.post("/box/docker/{name}/{action}")
def box_docker_action(name: str, action: str, authorization: Optional[str] = Header(None)):
    check_auth(authorization)
    return control.docker_action(name, action)


@app.get("/box/docker/{name}/logs")
def box_docker_logs(name: str, lines: int = Query(200), authorization: Optional[str] = Header(None)):
    check_auth(authorization)
    return control.docker_logs(name, lines)


@app.get("/box/procs")
def box_procs(sort: str = Query("cpu"), limit: int = Query(60), q: str = Query(""),
              authorization: Optional[str] = Header(None)):
    check_auth(authorization)
    return {"procs": control.processes(sort, limit, q)}


class SignalBody(BaseModel):
    signal: str = "TERM"


@app.post("/box/procs/{pid}/signal")
def box_proc_signal(pid: int, body: SignalBody, authorization: Optional[str] = Header(None)):
    check_auth(authorization)
    return control.signal_process(pid, body.signal.upper())


@app.get("/box/units")
def box_units(q: str = Query(""), state: str = Query(""), authorization: Optional[str] = Header(None)):
    check_auth(authorization)
    return {"units": control.units(q, state)}


@app.get("/box/units/{name}/logs")
def box_unit_logs(name: str, lines: int = Query(200), priority: str = Query(""),
                  authorization: Optional[str] = Header(None)):
    check_auth(authorization)
    return control.unit_logs(name, lines, priority)


@app.get("/box/journal/errors")
def box_journal_errors(minutes: int = Query(60), authorization: Optional[str] = Header(None)):
    check_auth(authorization)
    return control.journal_errors(minutes)


@app.get("/box/network")
def box_network(authorization: Optional[str] = Header(None)):
    check_auth(authorization)
    return control.network()


@app.get("/box/cron")
def box_cron(authorization: Optional[str] = Header(None)):
    check_auth(authorization)
    return {"jobs": control.cron()}


@app.get("/box/actions")
def box_actions(authorization: Optional[str] = Header(None)):
    check_auth(authorization)
    return {"actions": control.actions()}


@app.put("/box/actions")
async def box_actions_set(request: Request, authorization: Optional[str] = Header(None)):
    check_auth(authorization)
    body = await request.json()
    items = body.get("actions") if isinstance(body, dict) else body
    if not isinstance(items, list):
        raise HTTPException(400, "actions must be a list")
    return {"actions": control.save_actions(items)}


@app.post("/box/actions/{aid}/run")
def box_action_run(aid: str, authorization: Optional[str] = Header(None)):
    check_auth(authorization)
    return control.run_action(aid)


# ---------- pc (the owner's Windows PC over the reverse ssh tunnel) ----------

def _pc(fn, *args):
    try:
        return fn(*args)
    except pc.PcError as e:
        raise HTTPException(e.status, e.msg)
    except subprocess.TimeoutExpired:
        raise HTTPException(504, "the PC took too long to answer")


async def _pc_async(fn, *args):
    return await asyncio.get_event_loop().run_in_executor(None, lambda: _pc(fn, *args))


@app.get("/pc/status")
async def pc_status(authorization: Optional[str] = Header(None)):
    check_auth(authorization)
    return await asyncio.get_event_loop().run_in_executor(None, pc.status)


@app.get("/pc/system")
async def pc_system(authorization: Optional[str] = Header(None)):
    check_auth(authorization)
    return await _pc_async(pc.system)


class PcShell(BaseModel):
    cmd: str
    cwd: Optional[str] = None
    timeout: int = 120


@app.post("/pc/shell")
async def pc_shell(body: PcShell, authorization: Optional[str] = Header(None)):
    """One PowerShell command on the PC; returns {ok, exit, output}."""
    check_auth(authorization)
    return await _pc_async(pc.run_shell, body.cmd, body.cwd, body.timeout)


@app.get("/pc/procs")
async def pc_procs(sort: str = "cpu", limit: int = 60, q: str = "",
                   authorization: Optional[str] = Header(None)):
    check_auth(authorization)
    return {"procs": await _pc_async(pc.procs, sort, limit, q)}


@app.post("/pc/procs/{pid}/kill")
async def pc_kill(pid: int, authorization: Optional[str] = Header(None)):
    check_auth(authorization)
    return await _pc_async(pc.kill, pid)


@app.post("/pc/power/{action}")
async def pc_power(action: str, authorization: Optional[str] = Header(None)):
    """restart | shutdown (60 s grace) | cancel | sleep"""
    check_auth(authorization)
    return await _pc_async(pc.power, action)


@app.get("/pc/drives")
async def pc_drives(authorization: Optional[str] = Header(None)):
    check_auth(authorization)
    return {"drives": await _pc_async(pc.drives)}


@app.get("/pc/fs/list")
async def pc_fs_list(path: str = Query(pc.PC_HOME), dirs_only: bool = False,
                     authorization: Optional[str] = Header(None)):
    check_auth(authorization)
    return await _pc_async(pc.list_dir, path, dirs_only)


@app.get("/pc/fs/download")
async def pc_fs_download(path: str = Query(...), authorization: Optional[str] = Header(None)):
    """A PC file as-is, a PC folder as a zip. Staged on the box first (sftp),
    then streamed; the staging copy is removed when the response ends."""
    check_auth(authorization)
    tmp, local, is_dir = await _pc_async(pc.pull, path)
    cleanup = BackgroundTask(shutil.rmtree, tmp, True)
    if is_dir:
        quoted = urllib.parse.quote(local.name + ".zip")
        return StreamingResponse(files.zip_stream(str(local)), media_type="application/zip", background=cleanup,
                                 headers={"Content-Disposition": f"attachment; filename*=UTF-8''{quoted}"})
    return FileResponse(local, filename=local.name, media_type="application/octet-stream", background=cleanup)


@app.post("/pc/upload")
async def pc_upload(file: UploadFile = File(...), dir: str = Form(f"{pc.PC_HOME}/Downloads/Helm"),
                    rel: Optional[str] = Form(None), overwrite: bool = Form(False),
                    authorization: Optional[str] = Header(None)):
    """Straight to a PC folder (default Downloads/Helm). rel rebuilds a folder tree."""
    check_auth(authorization)
    tmp = await asyncio.get_event_loop().run_in_executor(None, pc._cache_dir)
    local = tmp / (Path(file.filename or "upload").name or "upload")
    try:
        with local.open("wb") as out:
            while chunk := await file.read(1 << 20):
                out.write(chunk)
        return await _pc_async(pc.push, local, dir, rel, overwrite)
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


class PcPath(BaseModel):
    path: str


@app.post("/pc/fs/mkdir")
async def pc_fs_mkdir(body: PcPath, authorization: Optional[str] = Header(None)):
    check_auth(authorization)
    return await _pc_async(pc.mkdir, body.path)


@app.post("/pc/fs/delete")
async def pc_fs_delete(body: PcPath, authorization: Optional[str] = Header(None)):
    """To the PC's Recycle Bin."""
    check_auth(authorization)
    return await _pc_async(pc.delete, body.path)


class PcSend(BaseModel):
    src: Optional[str] = None      # a box path
    drop_id: Optional[int] = None  # or a Drop item
    dir: Optional[str] = None      # PC folder, default Downloads/Helm


@app.post("/pc/send")
async def pc_send(body: PcSend, authorization: Optional[str] = Header(None)):
    """Box file or Drop item -> PC folder. Folders are copied recursively."""
    check_auth(authorization)
    if body.drop_id is not None:
        item = _drop(drop.get_item, body.drop_id)
        if not item.get("path") or not item.get("exists"):
            raise HTTPException(404, "that Drop item has no file on the box any more")
        src = Path(item["path"])
    elif body.src:
        src = _fs(files.abs_path, body.src)
    else:
        raise HTTPException(400, "src or drop_id required")
    dest = pc.norm(body.dir or f"{pc.PC_HOME}/Downloads/Helm")

    def go():
        return pc.push(src, dest) if src.is_file() else pc.push_dir(src, dest)
    return await _pc_async(go)


class PcToDrop(BaseModel):
    path: str
    caption: str = ""


@app.post("/pc/to-drop")
async def pc_to_drop(body: PcToDrop, authorization: Optional[str] = Header(None)):
    """A PC file or folder into the Drop thread (from: pc), so the phone gets it."""
    check_auth(authorization)
    tmp, local, _ = await _pc_async(pc.pull, body.path)
    try:
        def move():
            dest = drop.incoming_target(local.name)
            shutil.move(str(local), str(dest))
            if dest.is_dir():
                with drop._locked():
                    return drop._decorate(drop._append({"from": "pc", "kind": "file", "name": dest.name,
                                                        "path": str(dest), "size": drop._size(dest),
                                                        "text": body.caption.strip()[:drop.MAX_NOTE]}))
            return drop.record_incoming(dest, body.caption, "pc")
        return await asyncio.get_event_loop().run_in_executor(None, move)
    finally:
        shutil.rmtree(tmp, ignore_errors=True)
