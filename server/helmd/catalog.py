"""What each harness can do right now: its models, its slash commands and how
much of its allowance is used.

Models and commands come from the CLI itself: Claude Code answers an
`initialize` control request with both, without running a turn. helm-runner asks
on every start and helmd asks in the background when the saved answer is old, so
nothing here ever blocks a request. Usage comes from the `rate_limit_event`
records Claude sends during real turns, Kaggle's weekly GPU quota (khermes) and
the DeepSeek balance (ds). Antigravity (agy) lists its models and allowance with
`agy models` and `agy usage`, which cost no turn.
"""
import json
import os
import re
import subprocess
import threading
import time
import urllib.request
from pathlib import Path

from . import config

CATALOG_TTL = 6 * 3600
RETRY_AFTER = 300       # a failed background probe is not retried sooner
FAMILIES = ["fable", "opus", "sonnet", "haiku"]

# Newest model of each family, checked with a real turn on the box and on the PC
# (2026-12-27). The CLI's own list can lag behind what it accepts; when it knows
# a newer one, that wins.
KNOWN_LATEST = ["claude-fable-5-2", "claude-opus-5-6", "claude-sonnet-5-6", "claude-haiku-5-5"]
MODEL_NOTES = {"fable": "Most capable", "opus": "Best for hard work",
               "sonnet": "Fast and strong", "haiku": "Quickest"}
CLAUDE_HARNESSES = {"claude", "pc"}
DS_MODELS = [("deepseek-v4-flash", "Fast"), ("deepseek-v4-pro", "Stronger, slower")]
AGY_BIN = "/root/.local/bin/agy"
AGY_SETTINGS = Path.home() / ".gemini" / "antigravity-cli" / "settings.json"
KHERMES_MODEL = "burst-qwen36-35b-kaggle"

_locks = {}
_tried = {}
_guard = threading.Lock()


# ---------- small file helpers ----------

def _read(path):
    try:
        return json.loads(path.read_text())
    except (OSError, ValueError):
        return None


def _write(path, data):
    tmp = path.with_suffix(f".{os.getpid()}-{threading.get_ident()}.tmp")
    try:
        tmp.write_text(json.dumps(data))
        os.replace(tmp, path)
    except OSError:
        pass


def _path(harness):
    return config.HELM_HOME / f"catalog-{harness}.json"


def _background(key, fn):
    """Run fn once in the background; at most one per key, RETRY_AFTER apart."""
    with _guard:
        if _locks.get(key) or time.time() - _tried.get(key, 0) < RETRY_AFTER:
            return
        _locks[key], _tried[key] = True, time.time()

    def run():
        try:
            fn()
        except Exception as e:
            print(f"[catalog] {key}: {e}", flush=True)
        finally:
            _locks[key] = False
    threading.Thread(target=run, daemon=True).start()


# ---------- models ----------

_CLAUDE_ID = re.compile(r"^claude-([a-z]+)-(\d+(?:-\d{1,2})*)(?:-\d{8})?(\[1m\])?$")


def _split(model):
    """claude-opus-5-6 -> ("opus", (5, 6)); None for anything else."""
    m = _CLAUDE_ID.match(model or "")
    return (m.group(1), tuple(int(x) for x in m.group(2).split("-"))) if m else None


_models_cache = {}  # harness -> (catalog file stamp, models)


def _claude_models(harness):
    """Asked for once per chat in the list, so parsed once per catalog change."""
    try:
        st = _path(harness).stat()
        stamp = (st.st_ino, st.st_size, st.st_mtime_ns)
    except OSError:
        stamp = None
    hit = _models_cache.get(harness)
    if hit is None or hit[0] != stamp:
        hit = _models_cache[harness] = (stamp, _build_claude_models(harness))
    return [dict(m) for m in hit[1]]


def _build_claude_models(harness):
    cat = _read(_path(harness)) or {}
    best = {}
    for mid in KNOWN_LATEST + [m.get("resolved") or "" for m in cat.get("models", [])]:
        s = _split(mid)
        if s and (s[0] not in best or s[1] > best[s[0]][0]):
            best[s[0]] = (s[1], mid)
    order = FAMILIES + sorted(set(best) - set(FAMILIES))
    return [{"id": best[f][1], "name": label(best[f][1]), "note": MODEL_NOTES.get(f, "")}
            for f in order if f in best]


def model_info(harness):
    if harness in CLAUDE_HARNESSES:
        return _claude_models(harness)
    if harness == "ds":
        return [{"id": m, "name": label(m), "note": n} for m, n in DS_MODELS]
    if harness == "agy":
        return _agy_models()
    return []


def _agy_models():
    return [{"id": m["id"], "name": m["name"], "note": ""}
            for m in (_read(_path("agy")) or {}).get("models", [])]


def resolve(harness, model):
    """A model name as clients may send it -> the id to use, or None if this
    harness does not know it. Accepts listed ids, family aliases ("opus") and
    any full Claude id."""
    info = model_info(harness)
    if model in {m["id"] for m in info}:
        return model
    if harness in CLAUDE_HARNESSES:
        name = (model or "").strip().lower()
        for m in info:
            if _split(m["id"])[0] == name:
                return m["id"]
        if _split(name):
            return name
    return None


def default_model(harness):
    """The model a chat gets when none was picked: the CLI's own default family
    (settings.json on the box), at its newest version."""
    if harness == "ds":
        return DS_MODELS[0][0]
    if harness == "khermes":
        return KHERMES_MODEL
    if harness == "agy":   # its settings name the model the way it is shown
        want, models = (_read(AGY_SETTINGS) or {}).get("model"), _agy_models()
        return next((m["id"] for m in models if want in (m["id"], m["name"])),
                    models[0]["id"] if models else None)
    if harness not in CLAUDE_HARNESSES:
        return None
    want = None
    if harness == "claude":
        from pathlib import Path
        want = (_read(Path.home() / ".claude" / "settings.json") or {}).get("model")
    if not want or want == "default":
        cat = _read(_path(harness)) or {}
        want = next((m.get("resolved") for m in cat.get("models", []) if m.get("id") == "default"), None)
    want = (want or "opus").replace("[1m]", "")
    fam = (_split(want) or (want,))[0]
    return next((m["id"] for m in _claude_models(harness) if _split(m["id"])[0] == fam),
                KNOWN_LATEST[1])


def label(model):
    """claude-opus-5-6 -> "Opus 5.6", deepseek-v4-flash -> "DeepSeek V4 Flash"."""
    if not model:
        return ""
    s = _split(model)
    if s:
        return f"{s[0].capitalize()} {'.'.join(map(str, s[1]))}" + (" 1M" if "[1m]" in model else "")
    if model == KHERMES_MODEL or model.startswith("qwen36-35b"):
        return "Qwen 3.6 35B"
    if model.lower() in FAMILIES:
        return next(m["name"] for m in _claude_models("claude") if _split(m["id"])[0] == model.lower())
    if model.startswith("deepseek-"):
        return "DeepSeek " + " ".join(p.capitalize() for p in model.split("-")[1:])
    return next((m["name"] for m in _agy_models() if m["id"] == model), model)


# ---------- slash commands ----------

# Commands that only make sense in the terminal UI, were removed, or are
# internal. Each was tried in stream-json mode on 2026-12-27.
HIDDEN = {"agents", "fast", "focus", "color", "heapdump", "extra-usage", "auto-mode-setup",
          "workflow-launch-exec", "help", "status"}
CHAT = ["clear", "compact", "model", "effort", "usage", "context", "recap", "rename",
        "goal", "output-style", "autocompact", "mcp", "reload-skills", "reload-plugins"]
NEEDS_TEXT = {"goal", "rename", "config", "batch", "btw", "loop"}
CHOICES = {"effort": ["low", "medium", "high", "xhigh", "max", "auto"]}
FALLBACK = [
    ("clear", "Start fresh with an empty context"),
    ("compact", "Summarise the chat so far to free up context"),
    ("model", "Switch model"),
    ("context", "Show what is filling the context"),
    ("usage", "Show cost and plan usage"),
    ("init", "Create a CLAUDE.md for this project"),
    ("review", "Review a pull request"),
    ("security-review", "Check pending changes for security problems"),
]


def _command(c):
    name, hint = c["name"], c.get("hint") or ""
    if name in CHAT:
        group = "Chat"
    elif c.get("builtin"):
        group = "Claude Code"
    elif ":" in name:
        group = "Plugins"
    else:
        group = "Skills"
    required = hint.startswith("<") and not hint.startswith("<optional")
    if name == "model":
        run = "model"
    elif name in CHOICES:
        run = "choices"
    else:
        run = "text" if name in NEEDS_TEXT or required else "now"
    return {"name": name, "description": c.get("description") or "", "hint": hint,
            "group": group, "run": run, "choices": CHOICES.get(name, [])}


def _session_commands_path(sid):
    return config.session_dir(sid) / "commands.json"


def command_details(meta):
    """Everything the command menu needs, chat commands first."""
    raw = (_read(_session_commands_path(meta["id"]))
           or (_read(_path(meta["harness"])) or {}).get("commands"))
    if not raw:
        names = meta.get("commands")
        raw = [{"name": n, "description": d, "builtin": True} for n, d in FALLBACK]
        if names:
            have = {n for n, _ in FALLBACK}
            raw = [c for c in raw if c["name"] in names] + [{"name": n} for n in names if n not in have]
    rank = {n: i for i, n in enumerate(CHAT)}
    groups = ["Chat", "Claude Code", "Skills", "Plugins"]
    out = {}
    for c in raw:
        if c["name"] in HIDDEN or c["name"].startswith("_"):
            continue
        # khermes and the like have one fixed model.
        if c["name"] == "model" and not model_info(meta["harness"]):
            continue
        out.setdefault(c["name"], _command(c))
    return sorted(out.values(), key=lambda c: (groups.index(c["group"]), rank.get(c["name"], 99), c["name"]))


# ---------- talking to the CLI ----------

def save_initialize(harness, response, sid=None):
    """Store the answer to an `initialize` control request."""
    cat = _read(_path(harness)) or {}
    if response.get("commands"):
        cat["commands"] = clean_commands(response["commands"])
        if sid:
            _write(_session_commands_path(sid), cat["commands"])
    if response.get("models"):
        cat["models"] = [{"id": m.get("value"), "resolved": m.get("resolvedModel"),
                          "name": m.get("displayName")} for m in response["models"]]
    cat["fetched"] = time.time()
    _write(_path(harness), cat)


def clean_commands(raw):
    return [{"name": c["name"], "description": " ".join((c.get("description") or "").split())[:240],
             "hint": c.get("argumentHint") or "", "builtin": bool(c.get("builtin"))}
            for c in raw if c.get("name")]


def save_session_commands(sid, raw):
    _write(_session_commands_path(sid), clean_commands(raw))


def _probe(harness):
    from . import adapters, pc
    if harness == "pc" and not pc.online(block=False):
        return
    cwd = pc.PC_HOME if harness == "pc" else os.path.expanduser("~")
    cmd, env = adapters.claude_cmd({"id": "catalog", "harness": harness, "permission": "bypass",
                                    "cwd": cwd, "model": None})
    p = subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                         stderr=subprocess.DEVNULL, text=True, env={**os.environ, **env},
                         cwd=os.path.expanduser("~"), start_new_session=True)
    killer = threading.Timer(60, p.kill)
    killer.start()
    try:
        p.stdin.write(control("catalog", {"subtype": "initialize"}))
        p.stdin.flush()
        for line in p.stdout:
            try:
                obj = json.loads(line)
            except ValueError:
                continue
            r = obj.get("response") if obj.get("type") == "control_response" else None
            if r and r.get("request_id") == "catalog":
                if r.get("subtype") == "success":
                    save_initialize(harness, r.get("response") or {})
                return
    finally:
        killer.cancel()
        p.kill()
        p.wait()


def control(request_id, request):
    return json.dumps({"type": "control_request", "request_id": request_id, "request": request}) + "\n"


def _probe_agy():
    out = subprocess.run([AGY_BIN, "models"], stdin=subprocess.DEVNULL, capture_output=True,
                         text=True, timeout=60).stdout
    rows = [l.split("\t") for l in out.splitlines() if "\t" in l]
    if rows:   # signed out or offline: keep the last list
        _write(_path("agy"), {"models": [{"id": r[0].strip(), "name": r[1].strip()} for r in rows],
                              "fetched": time.time()})


def refresh_if_old(harness):
    if harness not in ("claude", "pc", "ds", "agy"):
        return   # khermes would start a GPU session just to be asked
    cat = _read(_path(harness)) or {}
    if time.time() - cat.get("fetched", 0) > CATALOG_TTL:
        _background(f"probe-{harness}", _probe_agy if harness == "agy" else lambda: _probe(harness))


# ---------- usage ----------

def _usage_path(harness):
    return config.HELM_HOME / f"usage-{harness}.json"


def save_rate_limit(harness, info):
    """Store a rate_limit_event; returns the normalized usage, or None when it
    carried no numbers."""
    windows = []
    for key, wid, name in (("seven_day", "week", "Weekly"), ("five_hour", "session", "5-hour")):
        w = (info.get("unifiedWindows") or {}).get(key) or {}
        if isinstance(w.get("utilization"), (int, float)):
            windows.append({"id": wid, "name": name, "used": round(float(w["utilization"]), 4),
                            "resets_at": w.get("resetsAt")})
    if not windows:
        return None
    usage = {"windows": windows, "note": None, "updated": time.time()}
    _write(_usage_path(harness), usage)
    return usage


def _kaggle():
    out = subprocess.run(["/root/projects/llm-burst/kaggle/kaggle-quota", "--json"],
                         capture_output=True, text=True, timeout=100).stdout
    # The Kaggle CLI prints upgrade warnings on stdout ahead of the JSON.
    q = json.loads(next(l for l in out.splitlines() if l.startswith("{")))
    gpu = q["gpu"]
    resets = None
    if q.get("refresh"):
        from datetime import datetime
        resets = datetime.fromisoformat(q["refresh"].replace("Z", "+00:00")).timestamp()
    used = gpu["used_h"] / gpu["allowed_h"] if gpu.get("allowed_h") else 0
    _write(_usage_path("khermes"), {
        "windows": [{"id": "week", "name": "Weekly", "used": round(used, 4), "resets_at": resets}],
        "note": f"{gpu['left_h']:.1f} of {gpu['allowed_h']:.0f} GPU hours left", "updated": time.time()})


def _agy_usage():
    """Gemini's allowance as the windows; the separate one for its Claude and
    GPT models as the note."""
    from datetime import datetime
    out = subprocess.run([AGY_BIN, "usage"], stdin=subprocess.DEVNULL, capture_output=True,
                         text=True, timeout=60).stdout
    windows, other = [], []
    for row in (l.split("\t") for l in out.splitlines()):
        if len(row) < 4 or not row[2].strip().endswith("%"):
            continue
        left = float(row[2].strip()[:-1]) / 100
        wid, name = ("week", "Weekly") if row[1].startswith("Weekly") else ("session", "5-hour")
        if row[0].startswith("Gemini"):
            windows.append({"id": wid, "name": name, "used": round(1 - left, 4),
                            "resets_at": datetime.fromisoformat(row[3].strip().replace("Z", "+00:00")).timestamp()})
        else:
            other.append(f"{left:.0%} {'weekly' if wid == 'week' else '5-hour'}")
    if windows or other:
        _write(_usage_path("agy"), {
            "windows": windows, "note": f"Claude and GPT models: {', '.join(other)} left" if other else None,
            "updated": time.time()})


def _deepseek():
    key = os.environ.get("DEEPSEEK_API_KEY") or subprocess.run(
        ["bash", "-lc", "bw-get deepseek"], capture_output=True, text=True, timeout=40).stdout.strip()
    if not key:
        return
    req = urllib.request.Request("https://api.deepseek.com/user/balance",
                                 headers={"Authorization": f"Bearer {key}"})
    with urllib.request.urlopen(req, timeout=15) as r:
        data = json.load(r)
    infos = data.get("balance_infos") or []
    b = next((i for i in infos if i.get("currency") == "USD"), infos[0] if infos else None)
    if not b:
        return
    amount = abs(float(b["total_balance"])) if float(b["total_balance"]) == 0 else float(b["total_balance"])
    note = f"${amount:.2f} balance" if b["currency"] == "USD" else f"{amount:.2f} {b['currency']} balance"
    if not data.get("is_available", True):
        note = "No DeepSeek balance: top up to use DS"
    _write(_usage_path("ds"), {"windows": [], "note": note, "blocked": not data.get("is_available", True),
                               "updated": time.time()})


# Written by the Claude Code status line on this box, so terminal sessions keep
# the numbers current between Helm chats.
STATUSLINE_CACHE = Path("/var/lib/claude-quota/rate-limits.json")
WEEK = 7 * 86400


def _statusline_usage():
    """The status line's numbers in our shape, or None."""
    cache = _read(STATUSLINE_CACHE) or {}
    limits = cache.get("rate_limits") or {}
    windows = []
    for key, wid, name in (("seven_day", "week", "Weekly"), ("five_hour", "session", "5-hour")):
        w = limits.get(key) or {}
        if isinstance(w.get("used_percentage"), (int, float)):
            windows.append({"id": wid, "name": name, "used": round(w["used_percentage"] / 100, 4),
                            "resets_at": w.get("resets_at")})
    return {"windows": windows, "note": None, "updated": cache.get("ts", 0)} if windows else None


def _same_account(a, b):
    """Weekly resets a whole number of weeks apart = the same Claude account."""
    ra, rb = _week_reset(a), _week_reset(b)
    if not ra or not rb:
        return ra == rb
    off = (ra - rb) % WEEK
    return min(off, WEEK - off) < 60


def usage():
    """{harness: {"windows": [...], "note", "updated"}}; harnesses with nothing
    known yet are left out. A window whose reset time has passed reads as 0."""
    now = time.time()
    for h, fn, ttl in (("khermes", _kaggle, 900), ("ds", _deepseek, 900), ("agy", _agy_usage, 900)):
        if now - (_read(_usage_path(h)) or {}).get("updated", 0) > ttl:
            _background(f"usage-{h}", fn)
    out = {h: u for h in ("claude", "pc", "ds", "khermes", "agy") if (u := _read(_usage_path(h)))}
    line = _statusline_usage()
    if line and line["updated"] > (out.get("claude") or {}).get("updated", 0):
        out["claude"] = line
    # On the same account the newest number wins.
    a, b = out.get("claude"), out.get("pc")
    if a and b and _same_account(a, b):
        out["claude"] = out["pc"] = max(a, b, key=lambda u: u["updated"])
    for u in out.values():
        u["windows"] = [dict(w) for w in u["windows"]]
        for w in u["windows"]:
            if w.get("resets_at") and w["resets_at"] < now:
                w["used"], w["resets_at"] = 0.0, None
    return out


def _week_reset(u):
    return next((w["resets_at"] for w in u["windows"] if w["id"] == "week"), None)
