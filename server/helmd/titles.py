"""Auto-titles and categories for chats.

Title: a 3-6 word summary of the first user message, written by a small fast model
(Groq, key from the Bitwarden item "API - Groq", fetched once and cached in memory).
If that fails, a cleaned-up first line is used instead, so a chat always gets a title.

Category: the Mission theme of the chat's project folder (~/.helm/mission/tags.json),
so chats group the same way projects do. Outside a project folder the model picks
one of the same themes, or "General".

A title the user set by hand (title_source == "user") is never overwritten.
"""
import json
import os
import re
import subprocess
import threading
import time
import urllib.error
import urllib.request
from pathlib import Path

from . import config, sessionio

TAGS = Path(os.environ.get("HELM_MISSION_CONF") or config.HELM_HOME / "mission") / "tags.json"
GROQ_URL = "https://api.groq.com/openai/v1/chat/completions"
MODEL = "openai/gpt-oss-20b"
GENERAL = "General"

_key = {"v": None, "tried": False}
_key_lock = threading.Lock()
_sem = threading.BoundedSemaphore(2)
_inflight = set()


def _groq_key():
    with _key_lock:
        if not _key["tried"]:
            _key["tried"] = True
            try:
                r = subprocess.run(["bw-get", "API - Groq"], capture_output=True, text=True, timeout=120)
                _key["v"] = r.stdout.strip() or None
            except Exception:
                _key["v"] = None
        return _key["v"]


def _themes():
    try:
        t = json.loads(TAGS.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return {}, []
    theme_of = {}
    for theme, names in t.get("themes", {}).items():
        for n in names:
            theme_of[n] = theme
    return theme_of, list(t.get("themes", {}).keys())


def category_for_cwd(cwd: str):
    """Theme of the project folder the chat runs in, or None."""
    theme_of, _ = _themes()
    m = re.match(r"^/root/(?:projects/)?([^/]+)", cwd or "")
    return theme_of.get(m.group(1)) if m else None


def fallback_title(text: str) -> str:
    t = re.sub(r"```.*?```", " ", text or "", flags=re.S)
    t = re.sub(r"https?://\S+", "", t)
    t = re.sub(r"\s+", " ", t).strip(" -:#>*")
    if not t:
        return ""
    t = t[0].upper() + t[1:]
    if len(t) > 48:
        t = t[:48].rsplit(" ", 1)[0] + "…"
    return t


def _ask(text: str, cwd: str, themes: list, need_category: bool):
    key = _groq_key()
    if not key:
        return None, None
    cats = themes + [GENERAL]
    sys_prompt = ("You name chat sessions. Reply with JSON only: {\"title\": \"...\""
                  + (", \"category\": \"...\"" if need_category else "") + "}. "
                  "title: 3-6 words, Title Case, specific (name the project, tool or task), no quotes, "
                  "no trailing period, no emoji.")
    if need_category:
        sys_prompt += " category: exactly one of: " + "; ".join(cats) + "."
    body = {"model": MODEL, "reasoning_effort": "low", "max_completion_tokens": 400,
            "response_format": {"type": "json_object"},
            "messages": [{"role": "system", "content": sys_prompt},
                         {"role": "user", "content": "Working folder: %s\n\nFirst message:\n%s" % (cwd, text[:2000])}]}
    req = urllib.request.Request(GROQ_URL, data=json.dumps(body).encode(), method="POST",
                                 headers={"Authorization": "Bearer " + key, "Content-Type": "application/json",
                                          "User-Agent": "helmd"})
    out = None
    for attempt in range(4):
        try:
            with urllib.request.urlopen(req, timeout=20) as r:
                out = json.loads(json.loads(r.read())["choices"][0]["message"]["content"])
            break
        except urllib.error.HTTPError as e:
            if e.code != 429 and e.code < 500:
                return None, None
            wait = e.headers.get("retry-after") if e.headers else None
            time.sleep(min(float(wait) if wait and wait.replace(".", "").isdigit() else 3 * (attempt + 1), 30))
        except Exception:
            time.sleep(2)
    if not isinstance(out, dict):
        return None, None
    title = re.sub(r"\s+", " ", str(out.get("title") or "")).strip(" \"'.")[:60] or None
    cat = out.get("category")
    return title, (cat if cat in cats else None)


def _run(sid: str, text: str = ""):
    try:
        with _sem:
            meta = sessionio.read_meta(sid)
            if not meta or meta.get("title_source") in ("user", "auto"):
                return
            text = text or sessionio.first_user_text(sid)
            if not text.strip():
                return
            cwd = meta.get("cwd") or ""
            cat = category_for_cwd(cwd)
            _, themes = _themes()
            title, llm_cat = _ask(text, cwd, themes, need_category=cat is None)
            src = "auto"
            if not title:
                title, src = fallback_title(text), "fallback"
            fields = {"category": cat or llm_cat or GENERAL}
            meta = sessionio.read_meta(sid) or {}
            if meta.get("title_source") != "user" and title:
                fields["title"], fields["title_source"] = title, src
            sessionio.update_meta(sid, _touch=False, **fields)
    except Exception:
        pass
    finally:
        _inflight.discard(sid)


def schedule(sid: str, text: str = "", meta: dict = None):
    """Title this chat in the background (no-op if already titled or in flight).
    Slash commands and !shell lines are not a good basis for a title; skip them."""
    if sid in _inflight or (meta and meta.get("title_source") in ("user", "auto")):
        return
    if text and text.lstrip()[:1] in ("/", "!"):
        return
    _inflight.add(sid)
    threading.Thread(target=_run, args=(sid, text), daemon=True).start()


def backfill(sids: list):
    """Title older chats one by one in the background, at startup."""
    def go():
        for sid in sids:  # paced under Groq's free-tier rate limit (~30 requests a minute)
            meta = sessionio.read_meta(sid)
            if meta and meta.get("title_source") not in ("user", "auto") and sid not in _inflight:
                _inflight.add(sid)
                _run(sid)
                time.sleep(2.5)
    threading.Thread(target=go, daemon=True).start()
