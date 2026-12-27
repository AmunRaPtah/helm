#!/usr/bin/env python3
"""Fake helmd for Helm iOS screenshots and UI tests.

Run:  pip install -r requirements.txt && python server.py --port 3340

Binds 127.0.0.1 only and accepts any bearer token. Every value here is
invented. State lives in memory; POST /__reset restores it and
POST /__drop {"seconds": 6} simulates an outage.
"""
from __future__ import annotations

import argparse
import asyncio
import io
import json
import posixpath
import time
import uuid
import zipfile

import uvicorn
from fastapi import FastAPI, HTTPException, Request, WebSocket, WebSocketDisconnect
from fastapi.responses import JSONResponse, Response

HOME = "/home/demo"
PC_HOME = "C:/Users/demo"
MIN, HOUR, DAY = 60, 3600, 86400
TRIM_AT, TRIM_KEEP = 6000, 2000
PING_EVERY, POLL = 20.0, 0.1


# ---------------------------------------------------------------- transcripts

class Log:
    """Builds a seeded transcript; `t` is the running timestamp."""

    def __init__(self, start: float):
        self.ev: list[dict] = []
        self.t = start
        self.n = 0

    def add(self, type_: str, step: float = 2.0, **kw):
        self.t += step
        self.ev.append({"seq": len(self.ev) + 1, "ts": self.t, "type": type_, **kw})

    def status(self, state, detail=None):
        self.add("status", 0.1, state=state, detail=detail)

    def boot(self):
        self.status("starting")
        self.add("system", 0.2, text="runner started")
        self.status("idle")

    def user(self, text):
        self.add("user", 30, text=text, attachments=[], queue_id=None, client_id=None)
        self.status("running")

    def say(self, text, deltas=False):
        self.n += 1
        mid = f"m{self.n}"
        if deltas:
            for i in range(0, len(text), 40):
                self.add("assistant_delta", 0.2, msg_id=mid, text=text[i:i + 40])
        self.add("assistant", 0.5, msg_id=mid, text=text)

    def think(self, text):
        self.n += 1
        self.add("thinking", 1, msg_id=f"t{self.n}", text=text)

    def call(self, name, **inp):
        self.n += 1
        cid = f"call_{self.n:04d}"
        self.add("tool_call", 1.5, call_id=cid, name=name, input=json.dumps(inp, indent=1))
        return cid

    def tool(self, name, output, is_error=False, **inp):
        cid = self.call(name, **inp)
        self.add("tool_result", 1.5, call_id=cid, output=output, is_error=is_error)

    def done(self, cost=0.04):
        self.add("usage", 0.5, input_tokens=18240, output_tokens=912, cost_usd=cost)
        self.status("idle")


CODE_REPLY = """## Retry helper added

The client now retries **idempotent** requests with exponential backoff.

```python
def backoff(attempt: int, base: float = 0.5, cap: float = 8.0) -> float:
    return min(cap, base * 2 ** attempt)
```

- Three attempts by default
- `POST` is never retried

| Attempt | Delay |
|---|---|
| 1 | 0.5 s |
| 2 | 1.0 s |
"""


def t_running(log: Log):
    log.boot()
    log.user("The nightly import of the sample recipe catalogue is slow. Find out where the time goes.")
    log.say("I will look at the importer first, then time a run against the sample data.")
    log.tool("Read", "def load_rows(path):\n    for row in read_csv(path):\n        save(row)\n",
             file_path=f"{HOME}/projects/recipe-box/importer.py")
    log.tool("Grep", "importer.py:3:        save(row)\nstore.py:12:def save(row):",
             pattern="save\\(", path=f"{HOME}/projects/recipe-box")
    log.call("Bash", command="python -m cProfile -s cumtime importer.py sample.csv | head -40",
             description="Profile the importer on the sample file")


def t_done(log: Log):
    log.status("starting")
    log.add("system", 0.2, text="runner started")
    log.add("system", 0.2, text="session started (model=sonnet)")
    log.add("system", 0.2, text="runner resumed session")
    log.status("idle")
    log.user("Add retries to the weather client.")
    log.tool("Read", "class WeatherClient:\n    def get(self, city): ...\n",
             file_path=f"{HOME}/projects/weather-demo/client.py")
    log.say(CODE_REPLY)
    log.done()
    log.add("system", 600, text="runner started")
    log.add("system", 0.2, text="session started (model=sonnet)")
    log.user("Now cover it with a test and run the suite.")
    log.tool("Write", "File created successfully", file_path=f"{HOME}/projects/weather-demo/test_client.py",
             content="def test_backoff_caps():\n    assert backoff(10) == 8.0\n")
    log.tool("Edit", "The file has been updated.", file_path=f"{HOME}/projects/weather-demo/client.py",
             old_string="def get(self, city):", new_string="def get(self, city, attempts=3):")
    log.tool("Bash", "....                                     [100%]\n4 passed in 0.31s",
             command="pytest -q", description="Run the test suite")
    log.say("All **4 tests** pass. The backoff is capped at 8 seconds.", deltas=True)
    log.done()


def t_many(log: Log):
    log.boot()
    log.user("Tidy up the photo gallery project: unused code, stale config, failing lint.")
    root = f"{HOME}/projects/photo-gallery"
    log.say("Starting with a survey of the tree.")
    long_cmd = (f"find {root}/assets/originals/collections/landscapes/mountain-lakes/early-morning-series "
                "-type f \\( -name '*.jpg' -o -name '*.jpeg' -o -name '*.png' -o -name '*.webp' \\) -size +2M "
                "-newer " + root + "/build/.last-thumbnail-run -print0 | xargs -0 -I{} python "
                + root + "/tools/thumbnails/make_thumbnail.py --width 640 --quality 82 --strip-metadata "
                "--output " + root + "/public/generated/thumbnails {} 2>&1 | tail -n 20")
    steps = [
        ("Bash", dict(command="ls -la", description="List the project root"), "src  public  tools  config.yaml"),
        ("Read", dict(file_path=f"{root}/config.yaml"), "title: Demo Gallery\npage_size: 24\n"),
        ("Grep", dict(pattern="legacy_", path=f"{root}/src"), "src/util.py:8:def legacy_resize():"),
        ("Read", dict(file_path=f"{root}/src/util.py"), "def legacy_resize():\n    pass\n"),
        ("Edit", dict(file_path=f"{root}/src/util.py", old_string="def legacy_resize():\n    pass\n",
                      new_string=""), "The file has been updated."),
        ("Bash", dict(command="ruff check ."), "src/app.py:4:8: F401 `os` imported but unused\nFound 1 error."),
        ("Edit", dict(file_path=f"{root}/src/app.py", old_string="import os\n", new_string=""),
         "The file has been updated."),
        ("Bash", dict(command=long_cmd, description="Rebuild thumbnails for new large originals"),
         "made 12 thumbnails"),
        ("Glob", dict(pattern="**/*.bak", path=root), "config.yaml.bak"),
        ("Bash", dict(command="rm config.yaml.bak"), ""),
        ("Grep", dict(pattern="TODO", path=f"{root}/src"), "src/app.py:30:# TODO paginate"),
        ("Bash", dict(command="ruff check . && pytest -q", description="Lint and test"),
         "All checks passed!\n9 passed in 0.80s"),
    ]
    for name, inp, out in steps:
        log.tool(name, out, **inp)
    log.say("Cleanup done: removed one dead function, one unused import and a stale backup file.")
    log.done(0.11)


def t_failed(log: Log):
    log.boot()
    log.user("Build the docs site.")
    log.tool("Read", "site_name: Demo Docs\n", file_path=f"{HOME}/projects/garden-notes/mkdocs.yml")
    log.tool("Bash", "Exit code 2\nstderr:\nERROR - Config value 'theme': Unrecognised theme name: 'papyrus'.\n"
             "Aborted with a configuration error!", True,
             command="mkdocs build --strict", description="Build the docs in strict mode")
    log.add("error", 1, text="The turn ended with an error: docs build failed (exit code 2).")
    log.status("idle")


def t_output(log: Log):
    log.boot()
    log.user("Run the full test matrix and show me the log.")
    lines = [f"\x1b[32mPASS\x1b[0m tests/matrix/test_case_{i:04d}.py::test_roundtrip \x1b[2m({i % 7 + 1} ms)\x1b[0m"
             if i % 500 else f"\x1b[33mWARN\x1b[0m tests/matrix/test_case_{i:04d}.py slow fixture"
             for i in range(6000)]
    log.tool("Bash", "\n".join(lines), command="make test-matrix", description="Run the whole test matrix")
    log.say("The matrix passed. There are a few \u201cslow fixture\u201d warnings worth a look.")
    log.done()


def t_long(log: Log):
    log.boot()
    for i in range(1, 56):
        log.user(f"Step {i}: check chapter {i} of the sample manual for broken links.")
        log.tool("Bash", f"chapter {i}: 0 broken links", command=f"linkcheck manual/ch{i:02d}.md",
                 description=f"Check chapter {i}")
        log.say(f"Chapter {i} is clean, no broken links.", deltas=True)
        log.done(0.01)


def simple(prompt, reply, tool=None):
    def build(log: Log):
        log.boot()
        log.user(prompt)
        if tool:
            log.tool("Bash", tool[1], command=tool[0])
        log.say(reply)
        log.done()
    return build


LONG_TITLE = ("Investigate why the nightly recipe catalogue import takes so long and propose a faster "
              "batched approach with progress reporting")

FABLE, OPUS, SONNET, HAIKU = "claude-fable-5-2", "claude-opus-5-6", "claude-sonnet-5-6", "claude-haiku-5-5"

# id, title, harness, model, project, category, state, age of last activity, transcript
SESSIONS = [
    ("demo-running", LONG_TITLE, "claude", SONNET, "recipe-box", "Cooking", "running", 20, t_running),
    ("demo-live", "Plan the herb garden tracker", "claude", OPUS, "garden-notes", "General", "idle", 2 * MIN,
     simple("Sketch a data model for tracking herbs.", "A `plants` table and a `waterings` log is enough to start.")),
    ("demo-done", "Weather client retries", "claude", SONNET, "weather-demo", "Tooling", "idle", 12 * MIN, t_done),
    ("demo-many", "Gallery cleanup", "claude", OPUS, "photo-gallery", "Tooling", "idle", 45 * MIN, t_many),
    ("demo-failed", "Docs build is failing", "ds", "deepseek-v4-flash", "garden-notes", "General", "idle", 2 * HOUR, t_failed),
    ("demo-output", "Full test matrix", "claude", HAIKU, "weather-demo", "Tooling", "idle", 3 * HOUR, t_output),
    ("demo-long", "Manual link audit", "claude", SONNET, "sample-manual", "Writing", "idle", 5 * HOUR, t_long),
    ("demo-pc", "Sort the scanned receipts folder", "pc", SONNET, "receipts", "General", "running", 90,
     None),
    ("demo-budget", "Household budget spreadsheet", "khermes", "burst-qwen36-35b-kaggle", "budget", "Finance", "exited", 1 * DAY,
     simple("Total the monthly columns.", "Added a totals row to each month.")),
    ("demo-trip", "Weekend hiking itinerary", "claude", HAIKU, "trip-plan", "General", "idle", 2 * DAY,
     simple("Draft a two day route.", "Day one is the lake loop, day two the ridge walk.")),
    ("demo-regex", "Fix the date parsing regex", "claude", SONNET, "recipe-box", "Cooking", "exited", 4 * DAY,
     simple("Dates like 3/4 are rejected.", "The pattern required two digits; it now accepts one.",
            ("pytest -q tests/test_dates.py", "6 passed"))),
    ("demo-quiz", "Flashcard quiz generator", "claude", OPUS, "flashcards", "Writing", "exited", 12 * DAY,
     simple("Make ten questions from my notes.", "Ten questions written to quiz.json.")),
]


def t_pc(log: Log):
    log.boot()
    log.user("Group the scanned receipts by month.")
    log.say("Listing the folder first.")
    log.call("Bash", command=f"ls '{PC_HOME}/Documents/receipts'", description="List the scans")


CLAUDE = [(OPUS, "Opus 5.6", "Best for hard work"), (FABLE, "Fable 5.2", "Most capable"),
          (SONNET, "Sonnet 5.6", "Fast and strong"), (HAIKU, "Haiku 5.5", "Quickest")]
DEEPSEEK = [("deepseek-v4-flash", "DeepSeek V4 Flash", "Quick"), ("deepseek-v4-pro", "DeepSeek V4 Pro", "Stronger")]
QWEN = ("burst-qwen36-35b-kaggle", "Qwen 3.6 35B")
LABELS = {i: n for i, n, _ in CLAUDE + DEEPSEEK} | dict([QWEN])

HARNESSES = [
    {"id": i, "name": n, "command": c, "supports_profiles": False, "profiles": [], "available": True,
     "models": [m[0] for m in ms], "model_info": [dict(zip(("id", "name", "note"), m)) for m in ms],
     "default_model": d, "default_model_name": LABELS[d], "note": note,
     "host": "pc" if i == "pc" else "box", "default_cwd": PC_HOME if i == "pc" else None}
    for i, n, c, ms, d, note in [
        ("claude", "Claude Code", "claude", CLAUDE, OPUS, None),
        ("pc", "Claude Code PC", "claude", CLAUDE, OPUS, None),
        ("ds", "DS", "claude-ds", DEEPSEEK, "deepseek-v4-flash", None),
        ("khermes", "khermes", "khermes", [], QWEN[0],
         "Starts a free GPU, so the first reply takes a few minutes"),
    ]
]

COMMANDS = [
    {"name": n, "description": d, "hint": h, "group": g, "run": run, "choices": ch}
    for n, d, h, g, run, ch in [
        ("clear", "Start fresh in this chat", "", "Chat", "now", []),
        ("compact", "Shorten the conversation to free up room", "", "Chat", "now", []),
        ("model", "Switch model", "", "Chat", "model", []),
        ("effort", "How hard the model thinks", "", "Chat", "choices", ["low", "medium", "high"]),
        ("context", "Show what fills the context window", "", "Claude Code", "now", []),
        ("review", "Review a pull request", "[number]", "Claude Code", "text", []),
        ("recipes", "Plan a week of meals", "", "Skills", "text", []),
    ]
]


# ---------------------------------------------------------------- state

class State:
    def __init__(self):
        self.tasks: dict[str, asyncio.Task] = {}
        self.outage_until = 0.0
        self.generation = 0
        self.reset()

    def reset(self):
        for t in self.tasks.values():
            t.cancel()
        self.tasks = {}
        self.outage_until = 0.0
        self.generation += 1
        now = self.started = time.time()
        self.sessions, self.events, self.queues = {}, {}, {}
        for sid, title, harness, model, proj, cat, state, age, build in SESSIONS:
            build = build or t_pc
            probe = Log(0)
            build(probe)
            log = Log(now - age - probe.t)
            build(log)
            pc = harness == "pc"
            self.sessions[sid] = {
                "id": sid, "title": title, "harness": harness, "profile": None,
                "model": model, "active_model": model, "model_label": LABELS[model],
                "cwd": f"{PC_HOME}/Documents/{proj}" if pc else f"{HOME}/projects/{proj}",
                "state": state, "created": log.ev[0]["ts"], "updated": log.t,
                "last_seq": len(log.ev), "native_session_id": f"native-{sid}", "tmux": f"hx-{sid}",
                "host": "pc" if pc else "box", "category": cat, "title_source": "auto",
                "pinned": sid == "demo-done", "archived": sid == "demo-output",
            }
            self.events[sid] = log.ev
            self.queues[sid] = []
        self.seed_files(now)
        self.seed_drop(now)
        self.seed_mission(now)
        self.seed_box(now)

    # -- events and turns
    def emit(self, sid, type_, **kw):
        log = self.events[sid]
        seq = log[-1]["seq"] + 1 if log else 1
        ev = {"seq": seq, "ts": time.time(), "type": type_, **kw}
        log.append(ev)
        meta = self.sessions[sid]
        meta["last_seq"], meta["updated"] = seq, ev["ts"]
        if type_ == "status":
            meta["state"] = kw["state"]
        return ev

    def busy(self, sid):
        task = self.tasks.get(sid)
        return self.sessions[sid]["state"] == "running" or bool(task and not task.done())

    def post(self, sid, text, attachments, client_id):
        msg = {"text": text, "attachments": attachments or [], "client_id": client_id, "queue_id": None}
        if self.busy(sid):
            msg["queue_id"] = uuid.uuid4().hex[:8]
            self.queues[sid].append(msg)
            self.emit(sid, "queued", position=len(self.queues[sid]), **msg)
            return True
        self.start(sid, msg)
        return False

    def start(self, sid, msg):
        # The user event lands before the POST returns, as a runner would do it.
        self.emit(sid, "user", **msg)
        if msg["text"].startswith("/"):
            self.emit(sid, "system", text=f"Ran {msg['text']}")
            return
        self.emit(sid, "status", state="running", detail=None)
        self.tasks[sid] = asyncio.create_task(self.turn(sid, msg["text"]))

    async def stream_text(self, sid, text, seconds):
        mid = "msg_" + uuid.uuid4().hex[:10]
        chunks = [text[i:i + 14] for i in range(0, len(text), 14)]
        for c in chunks:
            await asyncio.sleep(seconds / len(chunks))
            self.emit(sid, "assistant_delta", msg_id=mid, text=c)
        self.emit(sid, "assistant", msg_id=mid, text=text)

    async def turn(self, sid, text):
        meta = self.sessions[sid]
        cwd = meta["cwd"]
        self.emit(sid, "system", text=f"session started (model={meta['model'] or 'default'})")
        await asyncio.sleep(0.6)
        self.emit(sid, "thinking", msg_id="think_" + uuid.uuid4().hex[:8],
                  text="The request is small. Look at the files, make the change, then run the tests.")
        await asyncio.sleep(0.6)
        await self.stream_text(sid, "Sure. I will read the code, make the change and run the tests.", 1.4)
        steps = [
            ("Grep", {"pattern": "def water", "path": cwd}, "tracker.py:14:def water(plant):"),
            ("Read", {"file_path": f"{cwd}/tracker.py"}, "def water(plant):\n    plant.last = today()\n"),
            ("Edit", {"file_path": f"{cwd}/tracker.py", "old_string": "plant.last = today()",
                      "new_string": "plant.log.append(today())"}, "The file has been updated."),
            ("Bash", {"command": "pytest -q", "description": "Run the tests"}, "7 passed in 0.42s"),
        ]
        for name, inp, out in steps:
            cid = "call_" + uuid.uuid4().hex[:10]
            self.emit(sid, "tool_call", call_id=cid, name=name, input=json.dumps(inp, indent=1))
            await asyncio.sleep(1.5)
            self.emit(sid, "tool_result", call_id=cid, output=out, is_error=False)
        await self.stream_text(sid, "Done. Watering now keeps a **history** instead of overwriting the last "
                                    "date, and all 7 tests pass.", 2.2)
        self.emit(sid, "usage", input_tokens=9120, output_tokens=486, cost_usd=0.02)
        self.finish(sid)

    def finish(self, sid):
        self.tasks.pop(sid, None)
        self.emit(sid, "status", state="idle", detail=None)
        if self.queues[sid]:
            self.start(sid, self.queues[sid].pop(0))

    def interrupt(self, sid):
        if not self.busy(sid):
            return
        task = self.tasks.pop(sid, None)
        if task:
            task.cancel()
        self.emit(sid, "system", text="Stopped")
        self.finish(sid)

    # -- files: path -> None (directory) or bytes; both hosts share the map
    def seed_files(self, now):
        self.files, self.mtimes = {}, {}
        seed = {
            f"{HOME}/projects/recipe-box/importer.py": b"def load_rows(path):\n    ...\n",
            f"{HOME}/projects/recipe-box/README.md": b"# Recipe box\n\nSample project.\n",
            f"{HOME}/projects/weather-demo/client.py": b"class WeatherClient:\n    pass\n",
            f"{HOME}/projects/garden-notes/notes.md": b"# Notes\n\n- basil\n- mint\n",
            f"{HOME}/projects/photo-gallery/config.yaml": b"title: Demo Gallery\n",
            f"{HOME}/drop/weekly-summary.md": b"# Weekly summary\n\nEverything here is sample text.\n",
            f"{HOME}/drop/garden-plan.txt": b"Bed 1: basil\nBed 2: mint\n",
            f"{HOME}/drop/shopping-list.csv": b"item,qty\nsoil,2\npots,6\n",
            f"{HOME}/readme.txt": b"Demo home folder.\n",
            f"{PC_HOME}/Documents/receipts/receipt-01.txt": b"Sample receipt 1\n",
            f"{PC_HOME}/Documents/receipts/receipt-02.txt": b"Sample receipt 2\n",
            f"{PC_HOME}/Downloads/manual.txt": b"Sample manual\n",
        }
        for i, (p, data) in enumerate(seed.items()):
            self.put(p, data, now - (i + 1) * HOUR)

    def put(self, path, data, mtime=None):
        mtime = mtime or time.time()
        parent = posixpath.dirname(path)
        while parent not in ("", "/", "C:") and parent not in self.files:
            self.files[parent], self.mtimes[parent] = None, mtime
            parent = posixpath.dirname(parent)
        self.files[path], self.mtimes[path] = data, mtime

    def under(self, path):
        return [p for p in self.files if p == path or p.startswith(path.rstrip("/") + "/")]

    def unique(self, path):
        stem, ext = posixpath.splitext(path)
        n = 1
        while path in self.files:
            n += 1
            path = f"{stem} {n}{ext}"
        return path

    def listing(self, path):
        if path not in ("/", "C:/") and (path not in self.files or self.files[path] is not None):
            raise HTTPException(404, "not a directory")
        base = path.rstrip("/")
        names = {p[len(base) + 1:].split("/")[0] for p in self.files if p.startswith(base + "/")}
        out = []
        for n in names - {""}:
            p = f"{base}/{n}"
            data = self.files.get(p)
            out.append({"name": n, "is_dir": data is None, "size": len(data) if data is not None else 0,
                        "mtime": self.mtimes.get(p, self.started), "is_link": False})
        return sorted(out, key=lambda e: (not e["is_dir"], e["name"].lower()))

    # -- drop
    def seed_drop(self, now):
        self.drop, self.drop_next = [], 1
        self.add_drop("phone", note="Remember to water the mint.", ts=now - 1 * DAY)
        self.add_drop("box", path=f"{HOME}/drop/garden-plan.txt", text="Draft plan", ts=now - 6 * HOUR)
        self.add_drop("box", note="The sample report is ready for review.", ts=now - 2 * HOUR)
        self.add_drop("pc", path=f"{HOME}/drop/shopping-list.csv", ts=now - 40 * MIN)
        self.add_drop("box", path=f"{HOME}/drop/weekly-summary.md", text="This week", ts=now - 5 * MIN)

    def add_drop(self, sender, path=None, note=None, text="", ts=None):
        item = {"id": self.drop_next, "ts": ts or time.time(), "from": sender}
        if path is None:
            item.update(kind="note", text=note)
        else:
            data = self.files.get(path)
            item.update(kind="file", name=posixpath.basename(path), path=path, text=text,
                        size=len(data or b""), exists=path in self.files,
                        is_dir=path in self.files and data is None)
        self.drop_next += 1
        self.drop.append(item)
        return item

    # -- mission
    def seed_mission(self, now):
        day = lambda n: time.strftime("%Y-%m-%d", time.localtime(now + n * DAY))
        self.hidden: dict[str, dict] = {}
        self.attention = [
            {"id": f"att-{i}", "kind": k, "priority": p, "title": t, "org": o, "due": day(d) if d is not None else "",
             "stage": s, "ref": r, "body": b}
            for i, (k, p, t, o, d, s, r, b) in enumerate([
                ("box", "high", "Disk /srv/media is 87% full", "demo-box", None, "", "", "Clear old exports."),
                ("task", "high", "Renew the library membership", "City Library", 1, "", "", "Card expires soon."),
                ("grants", "high", "Community garden mini-grant closes", "Example Foundation", 3, "drafted", "",
                 "Draft needs a budget table."),
                ("jobs", "medium", "Reply about the volunteer role", "Sample Society", 6, "needs", "", ""),
                ("checklist", "medium", "Back up the photo gallery", "", 9, "todo", "", ""),
                ("campaign", "low", "Schedule the newsletter", "Example Club", 14, "todo", "", ""),
                ("grants", "low", "3 more grant drafts waiting", "", None, "", "src:grants", ""),
            ], 1)
        ]
        self.tasks_list = [
            {"id": f"task-{i}", "title": t, "body": b, "priority": p, "due": day(d) if d is not None else "",
             "source": "notes"}
            for i, (t, b, p, d) in enumerate([
                ("Renew the library membership", "Bring the old card.", "high", 1),
                ("Write the budget table", "For the garden grant.", "high", 3),
                ("Back up the photo gallery", "", "medium", 9),
                ("Refresh the manual index", "", "medium", None),
                ("Try a new bread recipe", "Low stakes.", "low", None),
            ], 1)
        ]
        self.projects = [
            {"name": n, "path": f"{HOME}/projects/{n}", "theme": th, "desc": d, "last": now - age, "commits": c,
             "commits30": c // 3, "git": True, "live": live}
            for n, th, d, age, c, live in [
                ("recipe-box", "Cooking", "Recipe catalogue and importer", 60, 84, ["demo-running"]),
                ("weather-demo", "Tooling", "Tiny weather client", 12 * MIN, 31, []),
                ("photo-gallery", "Tooling", "Static photo gallery", 45 * MIN, 120, []),
                ("garden-notes", "General", "Herb tracking notes", 2 * HOUR, 17, []),
                ("sample-manual", "Writing", "A practice manual", 3 * DAY, 56, []),
            ]
        ]
        self.opps = [
            {"src": src, "stage": st, "id": f"opp-{i}", "title": t, "org": o, "kind": src, "amount": amt,
             "deadline": day(d), "deadline_note": "", "url": "https://example.org/opportunity", "fit": "good",
             "score": sc, "when": day(-2), "note": "Sample entry.", "flags": [], "folder": "",
             "subs": [{"text": "Outline", "done": True}, {"text": "Budget", "done": False}], "dropped": False}
            for i, (src, st, t, o, amt, d, sc) in enumerate([
                ("grants", "todo", "Neighbourhood green spaces fund", "Example Foundation", "$2,000", 20, 7),
                ("grants", "drafted", "Community garden mini-grant", "Example Foundation", "$500", 3, 9),
                ("grants", "needs", "Small libraries award", "Sample Trust", "$1,000", 10, 6),
                ("jobs", "submitted", "Volunteer coordinator", "Sample Society", "", 6, 8),
                ("jobs", "overdue", "Weekend workshop host", "Example Club", "", -2, 5),
                ("campaign", "closed", "Spring newsletter", "Example Club", "", -10, 4),
            ], 1)
        ]

    def mission(self, full=False):
        stages = ["todo", "drafted", "needs", "overdue", "submitted", "closed"]
        funnels = {src: [[s, sum(1 for o in self.opps if o["src"] == src and o["stage"] == s)] for s in stages]
                   for src in ("grants", "jobs", "campaign")}
        out = {
            "generated": time.time() - 90, "age": 90, "stale": False, "building": False, "build_seconds": 1.4,
            "errors": {}, "attention": self.attention, "attention_hidden": len(self.hidden),
            "urgent": sum(1 for a in self.attention if a["priority"] == "high"), "funnels": funnels,
            "goals": {"grants": 10, "jobs": 5},
            "health": {"disk_used_pct": 61, "disk_free_gb": 78, "mem_avail_gb": 9.4, "mem_total_gb": 16,
                       "swap_used_gb": 0.3, "load": 0.82, "cores": 8, "containers": 3, "services": 5,
                       "tmux": len(self.tmux), "failed": ["demo-sync.service"]},
            "counts": {"projects": len(self.projects), "active_week": 4, "live": 2, "opps_open": 4,
                       "submitted": 1, "papers": 2},
        }
        if full:
            out.update(
                projects=self.projects, opps=self.opps,
                papers=[{"title": t, "path": f"{HOME}/projects/sample-manual/{f}", "project": "sample-manual",
                         "stage": s, "inferred": False, "last": time.time() - a, "files": [f]}
                        for t, f, s, a in [("Notes on sourdough timing", "bread.md", "draft", DAY),
                                           ("A field guide to balcony herbs", "herbs.md", "review", 5 * DAY)]],
                dossiers=[{"cat": "Reference", "name": "Garden handbook", "path": f"{HOME}/projects/garden-notes",
                           "files": ["notes.md"], "last": time.time() - DAY}],
                tasks=self.tasks_list, stages=stages,
                theme_order=["Cooking", "Tooling", "Writing", "General", "Finance"])
        return out

    # -- box and PC
    def seed_box(self, now):
        self.tmux = [{"name": n, "windows": w, "created": now - a, "attached": att, "is_helm": n.startswith("hx-"),
                      "idle_hours": idle}
                     for n, w, a, att, idle in [("hx-demo-running", 1, HOUR, False, 0.0),
                                                ("hx-demo-done", 1, DAY, False, 0.2),
                                                ("scratch", 3, 3 * DAY, True, 30.5)]]
        self.reaper = {"enabled": True, "idle_hours": 24.0, "include_non_helm": False}
        self.services = [{"name": n, "active": a, "enabled": "enabled"} for n, a in
                         [("helmd-demo", "active"), ("web-demo", "active"), ("demo-sync", "failed")]]
        self.containers = [
            {"id": f"c0ffee{i:06d}", "name": n, "image": img, "state": st, "status": s, "health": h,
             "project": "demo", "ports": ports, "cpu": cpu, "mem_pct": mp, "mem": mem, "created": "3 days ago"}
            for i, (n, img, st, s, h, ports, cpu, mp, mem) in enumerate([
                ("demo-web", "nginx:alpine", "running", "Up 3 days", "healthy", "8080->80/tcp", 0.4, 0.3, "48MiB"),
                ("demo-db", "postgres:16", "running", "Up 3 days", "healthy", "5432/tcp", 1.8, 2.1, "344MiB"),
                ("demo-worker", "python:3.12-slim", "exited", "Exited (0) 2 hours ago", "", "", 0.0, 0.0, "0B"),
            ], 1)]
        self.procs = [{"pid": pid, "ppid": 1, "user": "demo", "cpu": c, "mem": m, "rss_mb": int(m * 160),
                       "elapsed": e, "stat": "S", "comm": comm, "args": args}
                      for pid, c, m, e, comm, args in [
                          (2101, 12.5, 4.2, 5400, "python", "python importer.py sample.csv"),
                          (1450, 3.1, 2.0, 260000, "postgres", "postgres: writer"),
                          (1190, 1.2, 1.1, 260000, "node", "node web-demo.js"),
                          (880, 0.1, 0.2, 900000, "sshd", "sshd: listener")]]
        self.units = [{"name": f"{n}.service", "load": "loaded", "active": a, "sub": s, "description": d,
                       "watched": w}
                      for n, a, s, d, w in [("helmd-demo", "active", "running", "Demo session server", True),
                                            ("web-demo", "active", "running", "Demo web app", True),
                                            ("demo-sync", "failed", "failed", "Demo file sync", True),
                                            ("cron", "active", "running", "Scheduler", False)]]
        self.actions = [
            {"id": "disk", "title": "Disk usage", "icon": "internaldrive", "cmd": "df -h", "confirm": False,
             "timeout": 30},
            {"id": "prune", "title": "Prune images", "icon": "trash", "cmd": "docker image prune -f",
             "confirm": True, "timeout": 120},
        ]
        self.burst = [{"model": "demo-small-7b", "target": "gpu-pool", "held": False, "detail": "idle"},
                      {"model": "demo-large-70b", "target": "gpu-pool", "held": True, "detail": "1 replica"}]
        self.pc_procs = [{"pid": p, "name": n, "cpu_s": c, "rss_mb": r, "title": t, "started": "09:00"}
                         for p, n, c, r, t in [(4120, "Code", 310.5, 620.0, "recipe-box - Editor"),
                                               (5332, "browser", 902.1, 1450.0, "Example Domain"),
                                               (6004, "explorer", 44.0, 180.0, "")]]

    def system(self):
        return {"uptime_seconds": 6 * DAY + 4 * HOUR, "loadavg": [0.82, 0.74, 0.66], "cpus": 8,
                "mem_total_mb": 16000, "mem_available_mb": 9600, "mem_used_mb": 6400, "swap_total_mb": 4096,
                "swap_used_mb": 310, "disk_total_gb": 200, "disk_free_gb": 78, "disk_used_pct": 61,
                "hostname": "demo-box", "now": time.time()}

    def disks(self):
        return [{"mount": m, "fs": fs, "type": "ext4", "total_gb": t, "used_gb": u, "free_gb": t - u,
                 "used_pct": round(u * 100 / t), "remote": False, "ok": True, "error": ""}
                for m, fs, t, u in [("/", "/dev/demo1", 200, 122), ("/srv/media", "/dev/demo2", 500, 435)]]


def points(minutes: int, n: int):
    n = max(2, min(n, 500))
    now, step = time.time(), minutes * 60 / n
    wave = lambda i, k, lo, amp: round(lo + amp * abs(((i * k) % 40) - 20) / 20, 2)
    return [{"t": now - (n - 1 - i) * step, "cpu": wave(i, 3, 8, 34), "mem": wave(i, 1, 38, 6),
             "swap": 7.6, "load": wave(i, 2, 0.4, 1.1), "rx": wave(i, 5, 2e4, 9e5), "tx": wave(i, 7, 1e4, 3e5),
             "rd": wave(i, 4, 0, 4e5), "wr": wave(i, 6, 1e4, 2e5)} for i in range(n)], step


S = State()
app = FastAPI(title="fake helmd")


class Outage:
    """While /__drop is active: 503 for HTTP, refuse websockets."""

    def __init__(self, app):
        self.app = app

    async def __call__(self, scope, receive, send):
        if time.time() < S.outage_until and not scope.get("path", "").startswith("/__"):
            if scope["type"] == "http":
                return await JSONResponse({"detail": "simulated outage"}, 503)(scope, receive, send)
            if scope["type"] == "websocket":
                return await send({"type": "websocket.close", "code": 1013})
        await self.app(scope, receive, send)


app.add_middleware(Outage)


async def body(request: Request) -> dict:
    try:
        data = await request.json()
    except ValueError:
        return {}
    return data if isinstance(data, dict) else {}


def session(sid: str) -> dict:
    if sid not in S.sessions:
        raise HTTPException(404, "no such session")
    return S.sessions[sid]


def find(rows: list, key: str, value):
    for r in rows:
        if r[key] == value:
            return r
    raise HTTPException(404, f"no such {key}: {value}")


# ---------------------------------------------------------------- test hooks

@app.post("/__reset")
async def reset():
    S.reset()
    return {"ok": True}


@app.post("/__drop")
async def drop_connection(request: Request):
    seconds = float((await body(request)).get("seconds", 6))
    S.outage_until = time.time() + seconds
    return {"ok": True, "seconds": seconds}


# ---------------------------------------------------------------- sessions

@app.get("/health")
async def health():
    return {"ok": True, "version": "1"}


@app.get("/harnesses")
async def harnesses():
    return HARNESSES


@app.get("/quota")
async def quota():
    return {}


@app.get("/sessions")
async def sessions():
    rows = [{**m, **last_words(m)} for m in S.sessions.values()]
    return sorted(rows, key=lambda m: m["updated"], reverse=True)


def last_words(meta):
    """`preview` and `step`, as helmd/previews.py adds them to the list."""
    out = {}
    for ev in reversed(S.events[meta["id"]]):
        if ev["type"] == "tool_call" and "step" not in out and meta["state"] == "running":
            raw = ev["input"]
            out["step"] = {"name": ev["name"], "input": raw if isinstance(raw, str) else json.dumps(raw)}
        elif ev["type"] in ("assistant", "user") and ev.get("text"):
            text = " ".join(ev["text"].replace("**", "").replace("`", "").split())[:160]
            out["preview"] = ("You: " if ev["type"] == "user" else "") + text
            break
    return out


@app.post("/sessions")
async def create_session(request: Request):
    b = await body(request)
    h = next((h for h in HARNESSES if h["id"] == b.get("harness")), None)
    if not h:
        raise HTTPException(400, "unknown harness")
    sid, now = uuid.uuid4().hex[:12], time.time()
    text = (b.get("text") or "").strip()
    model = b.get("model") or h["default_model"]
    if model not in (h["models"] or [h["default_model"]]):
        raise HTTPException(400, "unknown model")
    S.sessions[sid] = {
        "id": sid, "title": text[:60], "harness": h["id"], "profile": b.get("profile"),
        "model": model, "active_model": model, "model_label": LABELS[model],
        "cwd": b.get("cwd") or h["default_cwd"] or f"{HOME}/projects",
        "state": "starting", "created": now, "updated": now,
        "last_seq": 0, "native_session_id": None, "tmux": f"hx-{sid}", "host": h["host"],
        "category": "General", "title_source": "fallback", "pinned": False, "archived": False,
    }
    S.events[sid], S.queues[sid] = [], []
    S.emit(sid, "status", state="starting", detail=None)
    S.emit(sid, "system", text="runner started")
    S.emit(sid, "status", state="idle", detail=None)
    if text:
        S.post(sid, text, [], None)
    return S.sessions[sid]


@app.get("/sessions/{sid}")
async def get_session(sid: str):
    return session(sid)


@app.patch("/sessions/{sid}")
async def patch_session(sid: str, request: Request):
    meta, b = session(sid), await body(request)
    if b.get("title") is not None:
        meta["title"], meta["title_source"] = str(b["title"]).strip()[:120], "user"
    if b.get("category") is not None:
        meta["category"] = str(b["category"]).strip()[:60] or "General"
    if b.get("model") is not None:
        h = next(h for h in HARNESSES if h["id"] == meta["harness"])
        if not h["models"]:
            raise HTTPException(400, "this harness has no model choice")
        if b["model"] not in h["models"]:
            raise HTTPException(400, "unknown model")
        label = LABELS[b["model"]]
        meta.update(model=b["model"], active_model=b["model"], model_label=label)
        S.emit(sid, "model", model=b["model"], label=label)
    for k in ("pinned", "archived"):
        if b.get(k) is not None:
            meta[k] = bool(b[k])
    return meta


@app.delete("/sessions/{sid}")
async def delete_session(sid: str, purge: int = 0):
    session(sid)
    task = S.tasks.pop(sid, None)
    if task:
        task.cancel()
    S.queues[sid] = []
    if purge:
        del S.sessions[sid], S.events[sid], S.queues[sid]
    else:
        S.emit(sid, "status", state="exited", detail="stopped")
    return {"ok": True}


def coalesce(evs):
    out = []
    for ev in evs:
        prev = out[-1] if out else None
        if (prev and ev["type"] == "assistant_delta" and prev["type"] == "assistant_delta"
                and prev["msg_id"] == ev["msg_id"]):
            out[-1] = {**prev, "seq_first": prev.get("seq_first", prev["seq"]),
                       "text": prev["text"] + ev["text"], "seq": ev["seq"], "ts": ev["ts"]}
        else:
            out.append(ev)
    return out


def compact(ev):
    key = {"tool_result": "output", "tool_call": "input"}.get(ev["type"])
    v = ev.get(key) if key else None
    if not isinstance(v, str) or len(v) <= TRIM_AT:
        return ev
    cut = f"\n\n\u2026 {len(v) - 2 * TRIM_KEEP} characters trimmed \u2026\n\n"
    return {**ev, key: v[:TRIM_KEEP] + cut + v[-TRIM_KEEP:], "truncated": True, "full_len": len(v)}


@app.get("/sessions/{sid}/events")
async def events(request: Request, sid: str, after: int = 0, limit: int = 500, tail: int = 0,
                 before: int = 0):
    session(sid)
    small = request.query_params.get("compact") in ("1", "true")
    log = S.events[sid]
    if tail > 0:
        rows = [e for e in log if not before or e["seq"] < before]
        if small:
            final = {e["msg_id"] for e in log if e["type"] == "assistant"}
            rows = [e for e in rows if not (e["type"] == "assistant_delta" and e["msg_id"] in final)]
        rows = rows[-min(tail, 5000):]
    else:
        rows = [e for e in log if e["seq"] > after][:max(0, limit)]
    return [compact(e) for e in coalesce(rows)] if small else rows


@app.get("/sessions/{sid}/events/{seq}")
async def event(sid: str, seq: int):
    session(sid)
    for e in S.events[sid]:
        if e["seq"] == seq:
            return e
    raise HTTPException(404, "no such event")


@app.post("/sessions/{sid}/messages")
async def message(sid: str, request: Request):
    session(sid)
    b = await body(request)
    S.sessions[sid]["archived"] = False
    queued = S.post(sid, b.get("text") or "", b.get("attachments"), b.get("client_id"))
    return {"ok": True, "queued": queued, "revived": False}


def dequeue(sid, qid=None):
    for msg in list(S.queues[sid]):
        if qid is None or msg["queue_id"] == qid:
            S.queues[sid].remove(msg)
            S.emit(sid, "dequeued", queue_id=msg["queue_id"], client_id=msg["client_id"])


@app.delete("/sessions/{sid}/queue")
async def clear_queue(sid: str):
    session(sid)
    dequeue(sid)
    return {"ok": True}


@app.delete("/sessions/{sid}/queue/{qid}")
async def cancel_queued(sid: str, qid: str):
    session(sid)
    dequeue(sid, qid)
    return {"ok": True}


@app.get("/usage")
async def usage():
    now = time.time()
    claude = {"windows": [{"id": "week", "name": "Weekly", "used": 0.51, "resets_at": now + 3 * DAY},
                          {"id": "session", "name": "5-hour", "used": 0.85, "resets_at": now + 2 * HOUR}],
              "note": None, "updated": now}
    return {"claude": claude, "pc": claude,
            "ds": {"windows": [], "note": "Out of credit", "blocked": True, "updated": now},
            "khermes": {"windows": [{"id": "week", "name": "Weekly", "used": 0.1, "resets_at": now + 5 * DAY}],
                        "note": "27 of 30 GPU hours left", "updated": now}}


@app.get("/sessions/{sid}/commands")
async def commands(sid: str):
    session(sid)
    return {"commands": [c["name"] for c in COMMANDS], "details": COMMANDS, "shell": True}


@app.post("/sessions/{sid}/interrupt")
async def interrupt(sid: str):
    session(sid)
    S.interrupt(sid)
    return {"ok": True}


@app.post("/sessions/{sid}/resume")
async def resume(sid: str):
    meta = session(sid)
    if meta["state"] == "exited":
        S.emit(sid, "system", text="runner resumed session")
        S.emit(sid, "status", state="idle", detail=None)
    return meta


@app.websocket("/sessions/{sid}/stream")
async def stream(ws: WebSocket, sid: str, after: int = 0):
    if sid not in S.sessions:
        return await ws.close(4404)
    await ws.accept()
    generation = S.generation

    async def reader():
        while True:
            try:
                msg = json.loads(await ws.receive_text())
            except ValueError:
                continue
            if sid not in S.sessions:
                return
            if msg.get("type") == "message":
                S.post(sid, msg.get("text") or "", msg.get("attachments"), msg.get("client_id"))
            elif msg.get("type") == "dequeue":
                dequeue(sid, msg.get("queue_id"))
            elif msg.get("type") == "interrupt":
                S.interrupt(sid)

    reading = asyncio.create_task(reader())
    last_ping = time.time()
    try:
        while not reading.done():
            # A reset, a purge or a simulated outage drops the socket.
            if time.time() < S.outage_until or generation != S.generation or sid not in S.events:
                await ws.close(1012)
                break
            fresh = [e for e in S.events[sid] if e["seq"] > after]
            if fresh:
                after = fresh[-1]["seq"]
                for e in coalesce(fresh):
                    await ws.send_text(json.dumps(compact(e)))
            if time.time() - last_ping >= PING_EVERY:
                await ws.send_text(json.dumps({"type": "ping"}))
                last_ping = time.time()
            await asyncio.sleep(POLL)
    except (WebSocketDisconnect, RuntimeError, OSError):
        pass
    finally:
        reading.cancel()
        if reading.done() and not reading.cancelled():
            reading.exception()


# ---------------------------------------------------------------- files

def is_pc(path: str) -> bool:
    return len(path) > 1 and path[1] == ":"


def norm(path: str | None) -> str:
    p = (path or HOME).replace("\\", "/")
    if p == "~" or p.startswith("~/"):
        p = HOME + p[1:]
    if p == "/root" or p.startswith("/root/"):
        p = HOME + p[5:]  # the app's shortcuts point at the real server's home
    if is_pc(p):
        p = p.rstrip("/")
        return p + "/" if len(p) == 2 else p
    return posixpath.normpath(p)


def parent_of(path: str) -> str | None:
    if path in ("/", "C:/"):
        return None
    p = posixpath.dirname(path)
    return "C:/" if p == "C:" else p


@app.get("/dirs")
async def dirs(path: str = ""):
    p = norm(path)
    out = {"path": p, "entries": [{"name": e["name"], "is_dir": True} for e in S.listing(p) if e["is_dir"]]}
    if is_pc(p):
        out.update(parent=parent_of(p), host="pc")
    return out


@app.get("/box/fs/list")
async def fs_list(path: str = ""):
    p = norm(path)
    return {"path": p, "parent": parent_of(p), "entries": S.listing(p)}


@app.get("/box/fs/tree")
async def fs_tree(path: str):
    p = norm(path)
    S.listing(p)
    inside = [x for x in S.under(p) if x != p]
    files = [{"rel": x[len(p) + 1:], "size": len(S.files[x])} for x in inside if S.files[x] is not None]
    return {"root": p, "name": posixpath.basename(p), "files": files,
            "dirs": [x[len(p) + 1:] for x in inside if S.files[x] is None],
            "total_size": sum(f["size"] for f in files)}


@app.get("/box/fs/download")
@app.get("/pc/fs/download")
async def fs_download(path: str):
    p = norm(path)
    if p not in S.files:
        raise HTTPException(404, "no such file")
    data, name = S.files[p], posixpath.basename(p)
    if data is None:
        buf = io.BytesIO()
        with zipfile.ZipFile(buf, "w") as z:
            for x in S.under(p):
                if S.files[x] is not None:
                    z.writestr(f"{name}/{x[len(p) + 1:]}", S.files[x])
        data, name = buf.getvalue(), name + ".zip"
    return Response(data, media_type="application/octet-stream",
                    headers={"Content-Disposition": f'attachment; filename="{name}"'})


@app.post("/box/fs/mkdir")
@app.post("/pc/fs/mkdir")
async def fs_mkdir(request: Request):
    b = await body(request)
    p = norm(b.get("path"))
    if b.get("unique"):
        p = S.unique(p)
    if S.files.get(p) is not None:
        raise HTTPException(400, "a file has that name")
    S.put(p, None)
    return {"path": p}


def transfer(src: str, dst: str, keep: bool) -> str:
    src, dst = norm(src), norm(dst)
    if src not in S.files:
        raise HTTPException(404, "no such file")
    if dst in S.files and S.files[dst] is None:
        dst = f"{dst}/{posixpath.basename(src)}"
    if dst == src or dst.startswith(src + "/"):
        raise HTTPException(400, "cannot move a folder into itself")
    if dst in S.files:
        raise HTTPException(409, "destination exists")
    for x in S.under(src):
        S.put(dst + x[len(src):], S.files[x], S.mtimes.get(x))
        if not keep:
            del S.files[x]
    return dst


@app.post("/box/fs/move")
async def fs_move(request: Request):
    b = await body(request)
    return {"path": transfer(b.get("src"), b.get("dst"), keep=False)}


@app.post("/box/fs/copy")
async def fs_copy(request: Request):
    b = await body(request)
    return {"path": transfer(b.get("src"), b.get("dst"), keep=True)}


@app.post("/box/fs/delete")
@app.post("/pc/fs/delete")
async def fs_delete(request: Request):
    p = norm((await body(request)).get("path"))
    if p not in S.files or p in (HOME, PC_HOME):
        raise HTTPException(404, "no such file")
    for x in S.under(p):
        del S.files[x]
    return {"trashed": f"{HOME}/.trash/{posixpath.basename(p)}"}


async def receive_upload(request: Request):
    form = await request.form()
    f = form.get("file")
    if f is None or isinstance(f, str):
        raise HTTPException(422, "file is required")
    return form, posixpath.basename(f.filename or "upload.bin"), await f.read()


@app.post("/upload")
async def upload(request: Request):
    form, name, data = await receive_upload(request)
    p = S.unique(f"{HOME}/uploads/{form.get('session_id') or 'misc'}/{name}")
    S.put(p, data)
    return {"path": p}


@app.post("/box/upload")
@app.post("/pc/upload")
async def dir_upload(request: Request):
    form, name, data = await receive_upload(request)
    pc = request.url.path.startswith("/pc")
    base = norm(form.get("dir") or (f"{PC_HOME}/Downloads" if pc else HOME))
    p = f"{base.rstrip('/')}/{(form.get('rel') or name).strip('/')}"
    if ".." in p.split("/"):
        raise HTTPException(400, "bad path")
    if str(form.get("overwrite", "")).lower() not in ("1", "true"):
        p = S.unique(p)
    S.put(p, data)
    return {"path": p, "size": len(data)}


# ---------------------------------------------------------------- drop

@app.get("/drop")
async def drop_list(after: int = 0):
    return {"dir": f"{HOME}/drop", "last_id": S.drop_next - 1, "items": [i for i in S.drop if i["id"] > after]}


@app.post("/drop/upload")
async def drop_upload(request: Request):
    form, name, data = await receive_upload(request)
    p = S.unique(f"{HOME}/drop/{name}")
    S.put(p, data)
    return S.add_drop(form.get("sender") or "phone", path=p, text=form.get("caption") or "")


@app.post("/drop/note")
async def drop_note(request: Request):
    b = await body(request)
    return S.add_drop(b.get("sender") or "phone", note=b.get("text") or "")


@app.post("/drop/send")
async def drop_send(request: Request):
    b = await body(request)
    p = norm(b.get("path"))
    if p not in S.files:
        raise HTTPException(404, "no such file")
    if not b.get("in_place"):
        dst = S.unique(f"{HOME}/drop/{posixpath.basename(p)}")
        for x in S.under(p):
            S.put(dst + x[len(p):], S.files[x])
        p = dst
    return S.add_drop(b.get("sender") or "box", path=p, text=b.get("caption") or "")


@app.delete("/drop/{item_id}")
async def drop_delete(item_id: int, delete_file: int = 0):
    item = find(S.drop, "id", item_id)
    S.drop.remove(item)
    if delete_file and item.get("path"):
        for x in S.under(item["path"]):
            del S.files[x]
    return {"ok": True}


# ---------------------------------------------------------------- mission

@app.get("/mission/summary")
async def mission_summary():
    return S.mission()


@app.get("/mission")
async def mission_full():
    return S.mission(full=True)


@app.get("/mission/graph")
async def mission_graph():
    nodes = [{"id": p["name"], "label": p["name"], "kind": "project", "theme": p["theme"]} for p in S.projects]
    return {"nodes": nodes, "edges": [{"source": "recipe-box", "target": "weather-demo"}]}


@app.post("/mission/refresh")
async def mission_refresh():
    return {"ok": True, "building": True}


@app.post("/mission/attention/{item_id}/{action}")
async def mission_action(item_id: str, action: str):
    if action == "restore-all":
        S.attention += S.hidden.values()
        S.hidden.clear()
    elif action == "restore":
        if item_id in S.hidden:
            S.attention.append(S.hidden.pop(item_id))
    elif action in ("dismiss", "snooze"):
        item = find(S.attention, "id", item_id)
        S.attention.remove(item)
        S.hidden[item_id] = item
    else:
        raise HTTPException(404, "unknown action")
    return {"ok": True}


# ---------------------------------------------------------------- box

@app.get("/box/system")
async def box_system():
    return S.system()


@app.get("/box/overview")
async def overview():
    running = sum(c["state"] == "running" for c in S.containers)
    failed = [u for u in S.units if u["active"] == "failed"]
    alerts = [{"level": "warn", "kind": "disk", "title": "/srv/media 87% full", "detail": "65 GB free",
               "target": "/srv/media"}]
    alerts += [{"level": "crit", "kind": "unit", "title": f"{u['name']} failed", "detail": u["description"],
                "target": u["name"]} for u in failed]
    return {"system": S.system(), "latest": points(5, 2)[0][-1], "disks": S.disks(), "alerts": alerts,
            "counts": {"containers_running": running, "containers_total": len(S.containers),
                       "containers_unhealthy": 0, "units_failed": len(failed), "tmux": len(S.tmux),
                       "helm_chats": sum(t["is_helm"] for t in S.tmux), "peers_online": 1, "peers": 2},
            "docker_age_s": 4}


@app.get("/box/metrics")
async def metrics(request: Request, minutes: int = 60):
    pts, step = points(minutes, int(request.query_params.get("points", 120)))
    return {"interval": step, "minutes": minutes, "points": pts, "latest": pts[-1]}


@app.get("/box/disks")
async def box_disks():
    return {"disks": S.disks()}


@app.get("/box/docker")
async def docker(stats: str = ""):
    return {"containers": S.containers, "age_s": 3, "stats_age_s": 5, "refreshing": False, "error": None}


@app.post("/box/docker/{name}/{action}")
async def docker_action(name: str, action: str):
    c = find(S.containers, "name", name)
    up = action != "stop"
    c.update(state="running" if up else "exited", status="Up 1 second" if up else "Exited (0) 1 second ago",
             health="healthy" if up else "", cpu=0.2 if up else 0.0)
    return {"ok": True, "error": "", "output": name}


@app.get("/box/docker/{name}/logs")
async def docker_logs(name: str, lines: int = 200):
    find(S.containers, "name", name)
    return {"ok": True, "output": "\n".join(f"{name} | request {i} ok" for i in range(1, 41)[-lines:])}


@app.get("/box/procs")
async def procs(sort: str = "cpu", limit: int = 60, q: str = ""):
    rows = [p for p in S.procs if q.lower() in p["args"].lower()]
    key = {"mem": "mem", "rss": "rss_mb"}.get(sort, "cpu")
    return {"procs": sorted(rows, key=lambda p: p[key], reverse=True)[:limit]}


@app.post("/box/procs/{pid}/signal")
async def proc_signal(pid: int):
    S.procs.remove(find(S.procs, "pid", pid))
    return {"ok": True}


@app.get("/box/units")
async def units(q: str = "", state: str = ""):
    return {"units": [u for u in S.units
                      if q.lower() in u["name"] and (state in ("", "all") or u["active"] == state)]}


@app.get("/box/units/{name}/logs")
async def unit_logs(name: str, lines: int = 200, priority: str = ""):
    u = find(S.units, "name", name)
    return {"ok": True, "output": f"Started {u['description']}.\nstate: {u['active']}"}


@app.get("/box/journal/errors")
async def journal(minutes: int = 60):
    return {"ok": True, "output": "demo-sync[310]: could not reach the sample share, giving up"}


@app.get("/box/network")
async def network():
    return {"peers": [{"iface": "wg0", "key": "DEMOKEY1", "endpoint": "192.0.2.10:51820",
                       "allowed": "198.51.100.2/32", "handshake_ago": 40, "rx": 1048576, "tx": 524288,
                       "online": True},
                      {"iface": "wg0", "key": "DEMOKEY2", "endpoint": "", "allowed": "198.51.100.3/32",
                       "handshake_ago": None, "rx": 0, "tx": 0, "online": False}],
            "ports": [{"addr": "127.0.0.1", "port": 8080, "proc": "nginx"},
                      {"addr": "127.0.0.1", "port": 5432, "proc": "postgres"}],
            "interfaces": [{"name": "eth0", "addr": "192.0.2.5"}, {"name": "wg0", "addr": "198.51.100.1"}]}


@app.get("/box/cron")
async def cron():
    return {"jobs": [{"line": 1, "enabled": True, "schedule": "0 3 * * *", "command": "backup-demo.sh"},
                     {"line": 2, "enabled": True, "schedule": "*/15 * * * *", "command": "sync-demo.sh"},
                     {"line": 3, "enabled": False, "schedule": "@weekly", "command": "report-demo.sh"}]}


@app.get("/box/actions")
async def actions():
    return {"actions": S.actions}


@app.put("/box/actions")
async def put_actions(request: Request):
    S.actions = (await body(request)).get("actions", [])
    return {"actions": S.actions}


@app.post("/box/actions/{aid}/run")
async def run_action(aid: str):
    a = find(S.actions, "id", aid)
    return {"ok": True, "exit": 0, "output": f"$ {a['cmd']}\ndone (simulated)"}


@app.post("/box/shell")
async def box_shell(request: Request):
    return {"ok": True, "exit": 0, "output": f"$ {(await body(request)).get('cmd', '')}\n(simulated output)"}


@app.get("/box/git")
async def git(path: str = ""):
    return {"ok": True, "path": norm(path), "root": norm(path), "branch": "main",
            "status": [{"code": " M", "path": "client.py"}, {"code": "??", "path": "test_client.py"}],
            "status_truncated": False, "truncated": False,
            "diff": "diff --git a/client.py b/client.py\n@@ -1 +1 @@\n-def get(city):\n+def get(city, attempts=3):\n"}


def tmux_status():
    return {"config": S.reaper, "candidates": [{"name": t["name"]} for t in S.tmux
                                               if t["idle_hours"] > S.reaper["idle_hours"]
                                               and (t["is_helm"] or S.reaper["include_non_helm"])]}


@app.get("/box/tmux")
async def tmux():
    return {"sessions": S.tmux}


@app.get("/box/tmux/{name}/capture")
async def tmux_capture(name: str, lines: int = 200):
    find(S.tmux, "name", name)
    return {"name": name, "text": "$ make test\nok  12 checks\n$ "}


@app.post("/box/tmux/{name}/send")
async def tmux_send(name: str):
    find(S.tmux, "name", name)
    return {"ok": True}


@app.delete("/box/tmux/{name}")
async def tmux_kill(name: str):
    S.tmux.remove(find(S.tmux, "name", name))
    return {"ok": True}


@app.get("/box/reaper")
async def reaper():
    return tmux_status()


@app.put("/box/reaper")
async def set_reaper(request: Request):
    b = await body(request)
    S.reaper.update({k: b[k] for k in S.reaper if b.get(k) is not None})
    return tmux_status()


@app.post("/box/reaper/run")
async def run_reaper():
    killed = [c["name"] for c in tmux_status()["candidates"]]
    S.tmux = [t for t in S.tmux if t["name"] not in killed]
    return {"killed": killed, **tmux_status()}


@app.get("/box/services")
async def services():
    return {"services": S.services}


@app.post("/box/services/{name}/{action}")
async def service_action(name: str, action: str):
    s = find(S.services, "name", name)
    s["active"] = "inactive" if action == "stop" else "active"
    return {"ok": True, "active": s["active"], "error": ""}


@app.get("/box/claude-sessions")
async def claude_sessions(limit: int = 50):
    rows = [{"id": f"hist-{i}", "project": p, "path": f"{HOME}/projects/{p}", "modified": time.time() - i * DAY,
             "size_kb": 40 * i, "summary": s}
            for i, (p, s) in enumerate([("recipe-box", "Add CSV import"), ("weather-demo", "Sketch the client"),
                                        ("photo-gallery", "Thumbnail script")], 1)]
    return {"sessions": rows[:limit]}


@app.get("/box/claude-sessions/{project}/{sid}")
async def claude_session(project: str, sid: str, tail: int = 100):
    stamp = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(time.time() - DAY))
    return {"id": sid, "project": project,
            "turns": [{"role": "user", "text": "Can you sketch the first version?", "ts": stamp},
                      {"role": "assistant", "text": "Here is a small outline to start from.", "ts": stamp}]}


@app.get("/box/burst")
async def burst():
    return {"models": S.burst}


@app.post("/box/burst/{model}/{action}")
async def burst_action(model: str, action: str):
    m = find(S.burst, "model", model)
    m["held"] = action not in ("release", "stop", "down")
    m["detail"] = "1 replica" if m["held"] else "idle"
    return {"ok": True, "detail": m["detail"]}


# ---------------------------------------------------------------- PC

@app.get("/pc/status")
async def pc_status():
    return {"online": True, "host": "pc", "home": PC_HOME, "latency_ms": 18, "error": None,
            "checked": time.time(), "claude": "demo"}


@app.get("/pc/system")
async def pc_system():
    return {"hostname": "DEMO-PC", "user": "demo", "os": "Windows 11 Home", "version": "10.0",
            "cpu": "8-core desktop CPU", "cores": 8, "cpu_pct": 14, "mem_total_mb": 32000, "mem_free_mb": 19500,
            "mem_used_mb": 12500, "uptime_seconds": 2 * DAY + HOUR,
            "disks": [{"mount": "C:", "label": "System", "total_gb": 930, "free_gb": 410, "used_pct": 56}],
            "gpus": [{"name": "Demo GPU", "util": 7, "mem_used_mb": 900, "mem_total_mb": 8192, "temp_c": 44}],
            "battery_pct": None, "on_ac": True}


@app.post("/pc/shell")
async def pc_shell(request: Request):
    return {"ok": True, "exit": 0, "output": f"PS> {(await body(request)).get('cmd', '')}\n(simulated output)"}


@app.get("/pc/procs")
async def pc_procs():
    return {"procs": S.pc_procs}


@app.post("/pc/procs/{pid}/kill")
async def pc_kill(pid: int):
    S.pc_procs.remove(find(S.pc_procs, "pid", pid))
    return {"ok": True}


@app.post("/pc/power/{action}")
async def pc_power(action: str):
    if action not in ("restart", "shutdown", "cancel", "sleep"):
        raise HTTPException(404, "unknown action")
    return {"ok": True, "exit": 0, "output": f"{action} (simulated)"}


@app.get("/pc/drives")
async def pc_drives():
    return {"drives": [{"name": "C", "free_gb": 410, "used_gb": 520}]}


@app.get("/pc/fs/list")
async def pc_list(path: str = "", dirs_only: str = ""):
    p = norm(path or PC_HOME)
    rows = [{**e, "hidden": e["name"].startswith(".")} for e in S.listing(p)
            if e["is_dir"] or dirs_only.lower() not in ("1", "true")]
    return {"path": p, "parent": parent_of(p), "entries": rows}


@app.post("/pc/send")
async def pc_send(request: Request):
    b = await body(request)
    src = find(S.drop, "id", b["drop_id"]).get("path") if b.get("drop_id") is not None else b.get("src")
    src = norm(src)
    if src not in S.files:
        raise HTTPException(404, "no such file")
    dst = S.unique(f"{norm(b.get('dir') or PC_HOME + '/Downloads').rstrip('/')}/{posixpath.basename(src)}")
    for x in S.under(src):
        S.put(dst + x[len(src):], S.files[x])
    return {"path": dst}


@app.post("/pc/to-drop")
async def pc_to_drop(request: Request):
    b = await body(request)
    src = norm(b.get("path"))
    if src not in S.files:
        raise HTTPException(404, "no such file")
    dst = S.unique(f"{HOME}/drop/{posixpath.basename(src)}")
    for x in S.under(src):
        S.put(dst + x[len(src):], S.files[x])
    return S.add_drop("pc", path=dst, text=b.get("caption") or "")


if __name__ == "__main__":
    ap = argparse.ArgumentParser(description="Fake helmd for iOS UI tests")
    ap.add_argument("--port", type=int, default=3340)
    uvicorn.run(app, host="127.0.0.1", port=ap.parse_args().port, log_level="warning")
