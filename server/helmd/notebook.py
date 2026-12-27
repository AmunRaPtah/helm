"""Notebook: notebooks, sections and notes, plus sources you can ask questions about.

Everything is in one SQLite file, ~/.helm/mission/notebook/notebook.db, with full-text
search over notes and sources. Notes are Markdown; a checklist is "- [ ]" lines. A note
without a notebook is a quick note. Deleted notes stay in the trash for 30 days.
"""
import contextlib
import json
import re
import secrets
import sqlite3
import threading
import time

from . import config, notebook_ai, notebook_text

DIR = config.HELM_HOME / "mission" / "notebook"
TRASH_DAYS = 30
MAX_NOTE = 500_000
COLORS = ("lime", "blue", "amber", "violet", "rose", "teal")

SCHEMA = """
CREATE TABLE IF NOT EXISTS books(id TEXT PRIMARY KEY, title TEXT NOT NULL, color TEXT NOT NULL,
  track TEXT NOT NULL DEFAULT '', summary TEXT, created REAL NOT NULL, updated REAL NOT NULL);
CREATE TABLE IF NOT EXISTS sections(id TEXT PRIMARY KEY,
  book_id TEXT NOT NULL REFERENCES books(id) ON DELETE CASCADE, title TEXT NOT NULL, pos INTEGER NOT NULL);
CREATE TABLE IF NOT EXISTS notes(id TEXT PRIMARY KEY, book_id TEXT REFERENCES books(id),
  section_id TEXT REFERENCES sections(id) ON DELETE SET NULL, title TEXT NOT NULL, body TEXT NOT NULL,
  pinned INTEGER NOT NULL DEFAULT 0, rev INTEGER NOT NULL DEFAULT 1,
  created REAL NOT NULL, updated REAL NOT NULL, deleted REAL);
CREATE TABLE IF NOT EXISTS sources(id TEXT PRIMARY KEY,
  book_id TEXT NOT NULL REFERENCES books(id) ON DELETE CASCADE, title TEXT NOT NULL, kind TEXT NOT NULL,
  url TEXT NOT NULL DEFAULT '', status TEXT NOT NULL, error TEXT NOT NULL DEFAULT '',
  chars INTEGER NOT NULL DEFAULT 0, summary TEXT, created REAL NOT NULL);
CREATE TABLE IF NOT EXISTS answers(id TEXT PRIMARY KEY,
  book_id TEXT NOT NULL REFERENCES books(id) ON DELETE CASCADE, question TEXT NOT NULL, answer TEXT NOT NULL,
  grounded INTEGER NOT NULL, citations TEXT NOT NULL, model TEXT NOT NULL, created REAL NOT NULL);
CREATE TABLE IF NOT EXISTS chunks(id INTEGER PRIMARY KEY, owner TEXT NOT NULL, owner_id TEXT NOT NULL,
  book_id TEXT, seq INTEGER NOT NULL, page INTEGER, text TEXT NOT NULL);
CREATE INDEX IF NOT EXISTS chunks_owner ON chunks(owner, owner_id, seq);
CREATE INDEX IF NOT EXISTS chunks_book ON chunks(book_id);
CREATE VIRTUAL TABLE IF NOT EXISTS fts USING fts5(title, text, tokenize='porter unicode61 remove_diacritics 2');
"""

STOP = set("a an and are as at be but by can did do does for from had has have how i if in into is it its me my "
           "not of on or our should so than that the their them then there these they this to was we were what when "
           "where which who why will with would you your".split())

_ready = set()
_lock = threading.Lock()


class Error(Exception):
    def __init__(self, code: int, message: str, **extra):
        super().__init__(message)
        self.code, self.extra = code, extra


@contextlib.contextmanager
def _db():
    """One connection and one transaction per call; commits on success."""
    path = DIR / "notebook.db"
    with _lock:
        fresh = str(path) not in _ready
        if fresh:
            DIR.mkdir(parents=True, exist_ok=True)
            DIR.chmod(0o700)
    c = sqlite3.connect(path, timeout=15)
    try:
        c.row_factory = sqlite3.Row
        c.execute("PRAGMA foreign_keys=ON")
        if fresh:
            with _lock:
                if str(path) not in _ready:
                    c.execute("PRAGMA journal_mode=WAL")
                    c.executescript(SCHEMA)
                    # a restart cuts off reading; say so instead of showing it forever
                    c.execute("UPDATE sources SET status=CASE WHEN chars>0 THEN 'ready' ELSE 'failed' END, "
                              "error='Interrupted. Try again.' WHERE status='reading'")
                    c.commit()
                    _ready.add(str(path))
        with c:
            yield c
    finally:
        c.close()


def _id() -> str:
    return secrets.token_hex(6)


def _title(s, fallback="", limit=200) -> str:
    return re.sub(r"\s+", " ", str(s or "")).strip()[:limit] or fallback


def _get(c, table: str, id_: str, what: str):
    r = c.execute("SELECT * FROM %s WHERE id=?" % table, (id_,)).fetchone()
    if not r:
        raise Error(404, "no such " + what)
    return r


def _touch(c, book_id):
    if book_id:
        c.execute("UPDATE books SET updated=? WHERE id=?", (time.time(), book_id))


# ---------- index ----------

def _unindex(c, owner: str, owner_id: str):
    c.execute("DELETE FROM fts WHERE rowid IN (SELECT id FROM chunks WHERE owner=? AND owner_id=?)", (owner, owner_id))
    c.execute("DELETE FROM chunks WHERE owner=? AND owner_id=?", (owner, owner_id))


def _index(c, owner: str, owner_id: str, book_id, title: str, pieces: list):
    _unindex(c, owner, owner_id)
    for seq, (page, text) in enumerate(pieces):
        cur = c.execute("INSERT INTO chunks(owner, owner_id, book_id, seq, page, text) VALUES(?,?,?,?,?,?)",
                        (owner, owner_id, book_id, seq, page, text))
        c.execute("INSERT INTO fts(rowid, title, text) VALUES(?,?,?)", (cur.lastrowid, title, text))


def _index_note(c, n):
    if n["deleted"]:
        return _unindex(c, "note", n["id"])
    pieces = notebook_text.split([(None, n["body"])]) or [(None, "")]
    _index(c, "note", n["id"], n["book_id"], _name(n), pieces)


def _words(q: str) -> list:
    return re.findall(r"\w+", q.lower())[:40]


# ---------- shapes sent to clients ----------

def _name(n) -> str:
    """A note without a title is called by its first line, as in a phone's notes app."""
    if n["title"]:
        return n["title"]
    for line in n["body"].splitlines():
        t = re.sub(r"^\s*(#+|[-*+]( \[[ xX]\])?|>|\d+\.)\s+", "", line).strip(" *_`")
        if t:
            return t[:80]
    return "New note"


def _brief(n) -> dict:
    boxes = re.findall(r"^\s*[-*+] \[([ xX])\]", n["body"], re.M)
    name = _name(n)
    lines = [re.sub(r"^\s*(#+|[-*+]( \[[ xX]\])?|>)\s+", "", x).strip() for x in n["body"].splitlines()]
    lines = [x for x in lines if x]
    if not n["title"]:
        lines = lines[1:]
    return {"id": n["id"], "name": name, "book": n["book_id"], "section": n["section_id"],
            "pinned": bool(n["pinned"]), "preview": " ".join(lines)[:160],
            "todo": len(boxes), "done": sum(b != " " for b in boxes),
            "created": n["created"], "updated": n["updated"], "deleted": n["deleted"]}


def _note(n) -> dict:
    return {**_brief(n), "title": n["title"], "body": n["body"], "rev": n["rev"]}


def _source(s) -> dict:
    return {k: s[k] for k in ("id", "title", "kind", "url", "status", "error", "chars", "created")} | \
           {"book": s["book_id"], "summary": json.loads(s["summary"]) if s["summary"] else None}


def _answer(a) -> dict:
    return {"id": a["id"], "question": a["question"], "answer": a["answer"], "grounded": bool(a["grounded"]),
            "citations": json.loads(a["citations"]), "model": a["model"], "created": a["created"]}


def _book(c, b) -> dict:
    one = lambda q: c.execute(q, (b["id"],)).fetchone()[0]  # noqa: E731
    return {"id": b["id"], "title": b["title"], "color": b["color"], "track": b["track"],
            "created": b["created"], "updated": b["updated"],
            "summary": json.loads(b["summary"]) if b["summary"] else None,
            "notes": one("SELECT count(*) FROM notes WHERE book_id=? AND deleted IS NULL"),
            "sources": one("SELECT count(*) FROM sources WHERE book_id=?")}


# ---------- notebooks and sections ----------

def overview() -> dict:
    """The Notebook home: every notebook, pinned notes and the latest ones."""
    notebook_ai.warm()
    with _db() as c:
        c.execute("DELETE FROM notes WHERE deleted < ?", (time.time() - TRASH_DAYS * 86400,))
        live = "SELECT * FROM notes WHERE deleted IS NULL "
        return {
            "books": [_book(c, b) for b in c.execute("SELECT * FROM books ORDER BY updated DESC").fetchall()],
            "pinned": [_brief(n) for n in c.execute(live + "AND pinned=1 ORDER BY updated DESC").fetchall()],
            "quick": [_brief(n) for n in c.execute(live + "AND book_id IS NULL ORDER BY updated DESC").fetchall()],
            "recent": [_brief(n) for n in c.execute(live + "ORDER BY updated DESC LIMIT 12").fetchall()],
            "trash": c.execute("SELECT count(*) FROM notes WHERE deleted IS NOT NULL").fetchone()[0],
            "colors": COLORS}


def book(book_id: str) -> dict:
    with _db() as c:
        b = _get(c, "books", book_id, "notebook")
        rows = lambda q: c.execute(q, (book_id,)).fetchall()  # noqa: E731
        return {"book": _book(c, b),
                "sections": [{"id": s["id"], "title": s["title"]}
                             for s in rows("SELECT * FROM sections WHERE book_id=? ORDER BY pos, rowid")],
                "notes": [_brief(n) for n in rows("SELECT * FROM notes WHERE book_id=? AND deleted IS NULL "
                                                  "ORDER BY pinned DESC, updated DESC")],
                "sources": [_source(s) for s in rows("SELECT * FROM sources WHERE book_id=? ORDER BY created")],
                "answers": [_answer(a) for a in rows("SELECT * FROM answers WHERE book_id=? ORDER BY created DESC LIMIT 50")]}


def save_book(book_id=None, title=None, color=None, track=None) -> dict:
    if color is not None and color not in COLORS:
        raise Error(400, "unknown colour")
    now = time.time()
    with _db() as c:
        if book_id is None:
            if not _title(title):
                raise Error(400, "a notebook needs a title")
            n = c.execute("SELECT count(*) FROM books").fetchone()[0]
            book_id = _id()
            c.execute("INSERT INTO books(id, title, color, track, created, updated) VALUES(?,?,?,?,?,?)",
                      (book_id, _title(title), color or COLORS[n % len(COLORS)], track or "", now, now))
        else:
            b = _get(c, "books", book_id, "notebook")
            c.execute("UPDATE books SET title=?, color=?, track=?, updated=? WHERE id=?",
                      (_title(title, b["title"]), color or b["color"], b["track"] if track is None else track, now, book_id))
        return _book(c, _get(c, "books", book_id, "notebook"))


def delete_book(book_id: str) -> dict:
    """Notes go to the trash as quick notes. Sections, sources and answers are removed."""
    with _db() as c:
        c.execute("BEGIN IMMEDIATE")  # nothing may be added to the index between reading and deleting
        _get(c, "books", book_id, "notebook")
        for s in c.execute("SELECT id FROM sources WHERE book_id=?", (book_id,)).fetchall():
            _unindex(c, "source", s["id"])
        for n in c.execute("SELECT id FROM notes WHERE book_id=?", (book_id,)).fetchall():
            _unindex(c, "note", n["id"])
        c.execute("UPDATE notes SET deleted=COALESCE(deleted, ?), book_id=NULL, section_id=NULL, rev=rev+1 WHERE book_id=?",
                  (time.time(), book_id))
        c.execute("DELETE FROM books WHERE id=?", (book_id,))
    return {"ok": True}


def save_section(book_id=None, section_id=None, title="") -> dict:
    if not _title(title):
        raise Error(400, "a section needs a title")
    with _db() as c:
        if section_id:
            book_id = _get(c, "sections", section_id, "section")["book_id"]
            c.execute("UPDATE sections SET title=? WHERE id=?", (_title(title), section_id))
        else:
            _get(c, "books", book_id, "notebook")
            section_id = _id()
            c.execute("INSERT INTO sections SELECT ?, ?, ?, COALESCE(MAX(pos), 0) + 1 FROM sections WHERE book_id=?",
                      (section_id, book_id, _title(title), book_id))
        _touch(c, book_id)
    return {"id": section_id, "title": _title(title)}


def delete_section(section_id: str) -> dict:
    """The section's notes stay in the notebook, outside any section."""
    with _db() as c:
        _touch(c, _get(c, "sections", section_id, "section")["book_id"])
        c.execute("DELETE FROM sections WHERE id=?", (section_id,))
    return {"ok": True}


# ---------- notes ----------

def note(note_id: str) -> dict:
    with _db() as c:
        return _note(_get(c, "notes", note_id, "note"))


def trash() -> dict:
    with _db() as c:
        return {"notes": [_brief(n) for n in c.execute(
            "SELECT * FROM notes WHERE deleted IS NOT NULL ORDER BY deleted DESC").fetchall()], "days": TRASH_DAYS}


def _place(c, book_id, section_id):
    """Checks where a note goes. A section decides its notebook."""
    if section_id:
        s = _get(c, "sections", section_id, "section")
        if book_id and s["book_id"] != book_id:
            raise Error(400, "that section is in another notebook")
        return s["book_id"], section_id
    if book_id:
        _get(c, "books", book_id, "notebook")
    return book_id or None, None


def create_note(title="", body="", book=None, section=None, pinned=False, note_id=None) -> dict:
    """`note_id` is chosen by the device, so a create sent twice after a lost reply makes one note."""
    if note_id and not re.fullmatch(r"[0-9a-f]{12}", note_id):
        raise Error(400, "a note id is 12 hex digits")
    if len(body) > MAX_NOTE:
        raise Error(413, "that note is too long; add it as a source instead")
    now, nid = time.time(), note_id or _id()
    with _db() as c:
        c.execute("BEGIN IMMEDIATE")
        there = c.execute("SELECT * FROM notes WHERE id=?", (nid,)).fetchone()
        if there:
            return _note(there)
        book, section = _place(c, book, section)
        c.execute("INSERT INTO notes(id, book_id, section_id, title, body, pinned, created, updated) VALUES(?,?,?,?,?,?,?,?)",
                  (nid, book, section, _title(title), body, int(pinned), now, now))
        n = _get(c, "notes", nid, "note")
        _index_note(c, n)
        _touch(c, book)
        return _note(n)


def update_note(note_id: str, changes: dict) -> dict:
    """Changes only the fields given. With `rev`, refuses to overwrite a newer version. A note in
    the trash only changes when the same request restores it, so no edit disappears unseen."""
    with _db() as c:
        c.execute("BEGIN IMMEDIATE")
        n = _get(c, "notes", note_id, "note")
        if changes.get("rev") is not None and changes["rev"] != n["rev"]:
            raise Error(409, "this note changed on another device", note=_note(n))
        if n["deleted"] and not changes.get("restore"):
            raise Error(409, "this note is in the trash", note=_note(n))
        v = {k: n[k] for k in ("title", "body", "pinned", "deleted")}
        for k in ("title", "body", "pinned"):
            if changes.get(k) is not None:
                v[k] = changes[k]
        if len(v["body"]) > MAX_NOTE:
            raise Error(413, "that note is too long; add it as a source instead")
        if changes.get("restore"):
            v["deleted"] = None
        bk, sec = n["book_id"], n["section_id"]
        if "book" in changes or "section" in changes:
            sec = changes.get("section") or None
            bk = (changes["book"] or None) if "book" in changes else (None if sec else bk)
            bk, sec = _place(c, bk, sec)
        written = v["title"] != n["title"] or v["body"] != n["body"]
        c.execute("UPDATE notes SET title=?, body=?, pinned=?, deleted=?, book_id=?, section_id=?, rev=rev+1, updated=? WHERE id=?",
                  (_title(v["title"]), v["body"], int(v["pinned"]), v["deleted"], bk, sec,
                   time.time() if written else n["updated"], note_id))
        n2 = _get(c, "notes", note_id, "note")
        _index_note(c, n2)
        _touch(c, bk)
        return _note(n2)


def delete_note(note_id: str, forever: bool = False) -> dict:
    with _db() as c:
        c.execute("BEGIN IMMEDIATE")
        n = _get(c, "notes", note_id, "note")
        _unindex(c, "note", note_id)
        if forever:
            if not n["deleted"]:
                raise Error(400, "only a note in the trash can be deleted for good")
            c.execute("DELETE FROM notes WHERE id=?", (note_id,))
        else:
            c.execute("UPDATE notes SET deleted=COALESCE(deleted, ?), rev=rev+1 WHERE id=?", (time.time(), note_id))
    return {"ok": True}


def search(q: str, book_id: str = "") -> dict:
    words = _words(q)
    if not words:
        return {"q": q, "hits": []}
    match = " AND ".join('"%s"*' % w for w in words)
    hits, best = [], {}
    with _db() as c:
        # the best passage of each note or source, so one long source cannot crowd out the rest
        for r in c.execute("SELECT k.id, k.owner, k.owner_id FROM fts JOIN chunks k ON k.id=fts.rowid "
                           "WHERE fts MATCH ? AND (?='' OR k.book_id=?) ORDER BY bm25(fts, 4.0, 1.0)", (match, book_id, book_id)):
            best.setdefault((r["owner"], r["owner_id"]), r["id"])
            if len(best) == 40:
                break
        for i in best.values():
            r = c.execute("SELECT k.*, fts.title AS name, snippet(fts, 1, '', '', '…', 18) AS snip FROM fts "
                          "JOIN chunks k ON k.id=fts.rowid WHERE fts MATCH ? AND fts.rowid=?", (match, i)).fetchone()
            hits.append({"kind": r["owner"], "id": r["owner_id"], "book": r["book_id"], "name": r["name"],
                         "snippet": re.sub(r"\s+", " ", r["snip"]).strip(), "page": r["page"]})
    return {"q": q, "hits": hits}


# ---------- sources ----------

def add_source(book_id: str, url="", title="", text="", data: bytes = None, filename="") -> dict:
    """Adds a link, pasted text or a file. Links and files are read in the background."""
    sid, now = _id(), time.time()
    if url:
        url = url.strip()
        if not re.match(r"^https?://[^\s/]+", url):
            raise Error(400, "that is not a web address")
        kind, name = "link", _title(title, url)
    elif data is not None:
        kind, name = notebook_text.kind_of(filename), _title(title or filename, "File")
        if not kind:
            raise Error(415, "Notebook reads PDF, Word (.docx), web pages and text files")
    elif text.strip():
        kind, name = "text", _title(title) or _title(text.strip().splitlines()[0], limit=80)
    else:
        raise Error(400, "nothing to add")
    with _db() as c:
        _get(c, "books", book_id, "notebook")
        c.execute("INSERT INTO sources(id, book_id, title, kind, url, status, created) VALUES(?,?,?,?,?,'reading',?)",
                  (sid, book_id, name, kind, url, now))
        _touch(c, book_id)
    if kind == "text" and data is None:
        _read(sid, lambda: ("", [(None, text)]))
    else:
        job = (lambda: notebook_text.from_url(url)) if url else (lambda: notebook_text.from_file(kind, data))
        _start(sid, job, not title)
    with _db() as c:
        return _source(_get(c, "sources", sid, "source"))


def retry_source(source_id: str) -> dict:
    """Reads a link again. Its earlier text stays in use until the new text is there."""
    with _db() as c:
        c.execute("BEGIN IMMEDIATE")
        s = _get(c, "sources", source_id, "source")
        if not s["url"]:
            raise Error(400, "add the file again; the original was not kept")
        c.execute("UPDATE sources SET status='reading', error='' WHERE id=?", (source_id,))
    _start(source_id, lambda: notebook_text.from_url(s["url"]), s["title"] == s["url"])
    return {"ok": True}


def _start(sid: str, job, rename: bool):
    try:
        threading.Thread(target=_read, args=(sid, job, rename), daemon=True).start()
    except RuntimeError:  # the box is out of threads
        _save(sid, "", [], "The box is too busy to read this. Try again.")


def _read(sid: str, job, rename: bool = False):
    try:
        title, pages = job()
        pieces = notebook_text.split(pages)
        if not pieces:
            raise notebook_text.Unreadable("No text found. A scanned document needs text recognition first.")
        error = ""
    except notebook_text.Unreadable as e:
        title, pieces, error = "", [], str(e)
    except Exception as e:  # a source must never stay on "reading"
        title, pieces, error = "", [], "Could not read this (%s)" % type(e).__name__
    for wait in (1, 5, 0):
        try:
            return _save(sid, title, pieces, error, rename)
        except Exception as e:  # a busy database passes; anything else will fail again below
            why = type(e).__name__
            time.sleep(wait if isinstance(e, sqlite3.OperationalError) else 0)
    _save(sid, "", [], "Could not save the text (%s). Try again." % why)


def _save(sid: str, title: str, pieces: list, error: str, rename: bool = False):
    """The end of every read: ready with the new text, ready with the earlier text, or failed."""
    with _db() as c:
        c.execute("BEGIN IMMEDIATE")  # a source deleted meanwhile must not come back into the index
        s = c.execute("SELECT * FROM sources WHERE id=?", (sid,)).fetchone()
        if not s:
            return  # removed while it was being read
        if error:
            if s["chars"]:
                error = "Could not read it again: %s. The earlier text is kept." % error.rstrip(".")
            c.execute("UPDATE sources SET status=?, error=? WHERE id=?", ("ready" if s["chars"] else "failed", error, sid))
            return
        name = _title(title, s["title"]) if rename else s["title"]
        c.execute("UPDATE sources SET status='ready', error='', title=?, chars=?, summary=NULL WHERE id=?",
                  (name, sum(len(t) for _, t in pieces), sid))
        _index(c, "source", sid, s["book_id"], name, pieces)


def source(source_id: str) -> dict:
    with _db() as c:
        s = _get(c, "sources", source_id, "source")
        parts = c.execute("SELECT seq, page, text FROM chunks WHERE owner='source' AND owner_id=? ORDER BY seq", (source_id,))
        return {**_source(s), "parts": [dict(p) for p in parts]}


def delete_source(source_id: str) -> dict:
    with _db() as c:
        c.execute("BEGIN IMMEDIATE")
        s = _get(c, "sources", source_id, "source")
        _unindex(c, "source", source_id)
        c.execute("DELETE FROM sources WHERE id=?", (source_id,))
        _touch(c, s["book_id"])
    return {"ok": True}


# ---------- questions and summaries ----------

def _passages(c, book_id: str, question: str = "") -> list:
    """Best passages first. A question ranks them; without one they come in reading order."""
    cols = "SELECT k.*, fts.title AS name FROM fts JOIN chunks k ON k.id=fts.rowid WHERE "
    everything = c.execute(cols + "k.book_id=? ORDER BY k.owner DESC, k.owner_id, k.seq", (book_id,)).fetchall()
    everything = [r for r in everything if r["text"].strip()]
    words = [w for w in _words(question) if w not in STOP]
    if not words:
        return everything
    best = c.execute(cols + "fts MATCH ? AND k.book_id=? ORDER BY bm25(fts, 2.0, 1.0) LIMIT 80",
                     (" OR ".join('"%s"' % w for w in words), book_id)).fetchall()
    ids = {r["id"] for r in best}
    return [r for r in best if r["text"].strip()] + [r for r in everything if r["id"] not in ids]


def ask(book_id: str, question: str) -> dict:
    """Answers from this notebook's sources and notes only, with the passages used."""
    question = str(question or "").strip()[:2000]
    if not question:
        raise Error(400, "ask a question")
    with _db() as c:
        _get(c, "books", book_id, "notebook")
        rows = [dict(r) for r in _passages(c, book_id, question)]
    if not rows:
        raise Error(400, "add a source or a note first")
    try:
        r = notebook_ai.answer(question, rows)
    except notebook_ai.Unavailable as e:
        raise Error(503, str(e))
    aid, now = _id(), time.time()
    cites = [{"n": n, "kind": p["owner"], "id": p["owner_id"], "seq": p["seq"], "page": p["page"],
              "name": p["name"], "quote": p["text"][:600]} for n, p in r["used"]]
    with _db() as c:
        _get(c, "books", book_id, "notebook")
        c.execute("INSERT INTO answers VALUES(?,?,?,?,?,?,?,?)",
                  (aid, book_id, question, r["text"], int(bool(cites)), json.dumps(cites), r["model"], now))
        return _answer(_get(c, "answers", aid, "answer"))


def delete_answer(answer_id: str) -> dict:
    with _db() as c:
        _get(c, "answers", answer_id, "answer")
        c.execute("DELETE FROM answers WHERE id=?", (answer_id,))
    return {"ok": True}


def summarise(book_id="", source_id="") -> dict:
    """Writes and keeps a summary, with the share of the text it was based on."""
    with _db() as c:
        if source_id:
            s = _get(c, "sources", source_id, "source")
            rows = [dict(r) for r in _passages(c, s["book_id"]) if r["owner_id"] == source_id]
        else:
            _get(c, "books", book_id, "notebook")
            rows = [dict(r) for r in _passages(c, book_id)]
    if not rows:
        raise Error(400, "there is nothing to summarise yet")
    try:
        r = notebook_ai.summary(rows)
    except notebook_ai.Unavailable as e:
        raise Error(503, str(e))
    out = {"text": r["text"], "covered": r["covered"], "model": r["model"], "created": time.time()}
    with _db() as c:
        c.execute("UPDATE %s SET summary=? WHERE id=?" % ("sources" if source_id else "books"),
                  (json.dumps(out), source_id or book_id))
    return out
