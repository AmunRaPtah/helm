// Helm for Windows: the text of open notes and how it reaches the box.
// A note being edited is a Doc. Every edit is written to localStorage at once
// (the draft) and sent to the box a moment later with the `rev` it was based
// on. The draft goes away only after the box confirms that exact text, so a
// lost connection, a lock or a closed window never loses writing. If the note
// changed elsewhere, saving stops and the reader picks a version.
// Drafts are kept per server address, and `sent` remembers a hash of every text
// that may have landed without a reply, so our own save never looks like
// somebody else's.

import { api, app, enc, toast } from "./core.js";

const KEY = "helm.nb.draft."; // + address hash + "." + note id
const WAIT_MS = 800, RETRY_MIN = 4000, RETRY_MAX = 60_000, BIG = 100_000, MAX_SENT = 40;

export const docs = new Map(); // id -> Doc
let onChange = () => {};
/** fn(doc, what): "state" when the save status moves, "saved" after the box took a change. */
export function watchDocs(fn) { onChange = fn; }

const norm = (s) => String(s == null ? "" : s).replace(/\r\n?/g, "\n");
const errText = (e) => String(e && e.message ? e.message : e);
export const httpCode = (e) => { const m = errText(e).match(/^HTTP (\d{3})/); return m ? Number(m[1]) : 0; };
/** The part of an error worth showing: "HTTP 400: add a source" becomes "add a source". */
export const plainErr = (e) => errText(e).replace(/^HTTP \d{3}:\s*/, "") || "Something went wrong";
const titleOf = (s) => String(s || "").replace(/\s+/g, " ").trim().slice(0, 200); // as the box stores it
const same = (a, b) => a.body === b.body && titleOf(a.title) === titleOf(b.title);
/** A short hash (cyrb53): enough to recognise our own text, not a security measure. */
export function hash(text) {
  let a = 0xdeadbeef, b = 0x41c6ce57;
  for (let i = 0; i < text.length; i++) {
    const c = text.charCodeAt(i);
    a = Math.imul(a ^ c, 2654435761); b = Math.imul(b ^ c, 1597334677);
  }
  a = Math.imul(a ^ (a >>> 16), 2246822507) ^ Math.imul(b ^ (b >>> 13), 3266489909);
  b = Math.imul(b ^ (b >>> 16), 2246822507) ^ Math.imul(a ^ (a >>> 13), 3266489909);
  return (4294967296 * (2097151 & b) + (a >>> 0)).toString(36);
}
const mark = (t) => hash(`${titleOf(t.title)}\n${norm(t.body)}`);

// ---------- which box ----------
let server = "0";
export const STALE = new Error("The server address changed");
/** api(), except that an answer from an address that is no longer the current one is refused. */
export async function call(...args) {
  const at = server;
  let r, err = null;
  try { r = await api(...args); } catch (e) { err = e || new Error("Network: no answer"); }
  if (at !== server) throw STALE;
  if (err) throw err;
  return r;
}
/** The address in use. True when it changed: every open note is let go, its draft stays for its own address. */
export function useServer(address) {
  const next = hash(String(address || ""));
  if (next === server) return false;
  docs.forEach((d) => { if (d.draftTimer) writeDraft(d); clearTimeout(d.timer); d.dropped = true; });
  docs.clear();
  server = next;
  return true;
}

/** A new note's id is chosen here, so a create sent twice after a lost reply makes one note. */
const newId = () => [...crypto.getRandomValues(new Uint8Array(6))].map((b) => b.toString(16).padStart(2, "0")).join("");

function make(o) {
  const d = {
    id: o.id, isNew: !!o.isNew, rev: o.rev, title: norm(o.title), body: norm(o.body),
    base: o.base || { title: norm(o.title), body: norm(o.body) },
    book: o.book || null, section: o.section || null, pinned: !!o.pinned, deleted: o.deleted || null,
    created: o.created, updated: o.updated,
    sent: Array.isArray(o.sent) ? o.sent : [], refused: o.refused || null,
    state: "saved", err: "", theirs: null, tries: 0, timer: null, chain: Promise.resolve(),
  };
  docs.set(d.id, d);
  return d;
}
/** Differs from what the box confirmed, or an unanswered save may have left older text there. */
export const dirty = (d) => !same(d, d.base) || d.sent.length > 0;
/** True while the box does not have this text yet. */
export const unsaved = (d) => dirty(d) || d.state === "conflict" || d.state === "gone";
const blank = (d) => !d.title.trim() && !d.body.trim();
/** A new note with nothing in it, and nothing of it on its way to the box. */
export const untouched = (d) => d.isNew && blank(d) && !d.sent.length;
/** The box said this exact text can never be saved. */
export const refused = (d) => !!d.refused && d.refused.mark === mark(d);

// ---------- drafts ----------
let warned = false;
const keyOf = (id) => `${KEY}${server}.${id}`;
function writeDraft(d) {
  clearTimeout(d.draftTimer); d.draftTimer = null;
  if (d.dropped) return;
  try {
    localStorage.setItem(keyOf(d.id), JSON.stringify({ id: d.id, isNew: d.isNew, rev: d.rev, title: d.title, body: d.body, base: d.base, book: d.book, section: d.section, pinned: d.pinned, sent: d.sent, refused: d.refused, at: Date.now() }));
  } catch {
    if (!warned) { warned = true; toast("This PC can't keep a local copy of your unsaved text. Keep this window open until the note says Saved.", "bad", 9000); }
  }
}
const dropDraft = (id) => { try { localStorage.removeItem(keyOf(id)); } catch { /* storage is off */ } };
function readDraft(key) {
  try {
    const o = JSON.parse(localStorage.getItem(key));
    return o && typeof o.id === "string" && typeof o.body === "string" ? { ...o, title: norm(o.title), base: o.base && typeof o.base.body === "string" ? { title: norm(o.base.title), body: o.base.body } : { title: "", body: "" } } : null;
  } catch { return null; }
}
const draftKeys = () => { try { return Object.keys(localStorage).filter((k) => k.startsWith(KEY)); } catch { return []; } };
/** Unsent notes written while the app pointed at another address. */
export const elsewhere = () => draftKeys().filter((k) => !k.startsWith(keyOf("")) && readDraft(k));
/** Send those to this address after all: often it is the same box, moved. */
export function bringOver() {
  for (const k of elsewhere()) {
    const o = readDraft(k);
    const taken = docs.has(o.id) || localStorage.getItem(keyOf(o.id)) != null;
    const to = taken ? { ...o, id: newId(), isNew: true, rev: undefined, base: { title: "", body: "" }, sent: [], refused: null, book: null, section: null } : o;
    localStorage.setItem(keyOf(to.id), JSON.stringify(to)); // throws when storage is full, and then the original stays
    localStorage.removeItem(k);
  }
  return recoverDrafts();
}
/** Bring back text that never reached the box, and send it again. Returns how many notes had some. */
export function recoverDrafts() {
  let n = 0;
  for (const k of draftKeys().filter((x) => x.startsWith(keyOf("")))) {
    const o = readDraft(k);
    if (!o) { try { localStorage.removeItem(k); } catch { /* storage is off */ } continue; }
    let d = docs.get(o.id);
    if (!d) { d = make(o); n++; }
    if (unsaved(d)) { if (d.state === "saved") d.state = "dirty"; d.tries = 0; if (refused(d)) set(d, "error", d.refused.err); else if (d.state !== "conflict" && d.state !== "gone") flush(d); } else dropDraft(o.id);
  }
  return n;
}
export const pending = () => [...docs.values()].filter((d) => unsaved(d) && !untouched(d));

// ---------- open ----------
export function newDoc(book = null, section = null) {
  const d = make({ id: newId(), isNew: true, title: "", body: "", book, section });
  return d;
}
/** The note, with any unsent text on top. A note already open is refreshed only if nothing is unsent. */
export async function openDoc(id) {
  let d = docs.get(id);
  if (d && (d.isNew || unsaved(d))) return d;
  const seen = d && d.rev;
  const n = await call("GET", `/notebook/notes/${enc(id)}`, null, 30);
  const now = docs.get(id);
  if (now) { if (!unsaved(now) && now.rev === seen) adopt(now, n); return now; }
  return make({ ...n, id });
}
function place(d, n) {
  d.isNew = false;
  d.book = n.book || null; d.section = n.section || null; d.pinned = !!n.pinned; d.deleted = n.deleted || null;
  d.rev = n.rev; d.updated = n.updated; d.created = n.created;
}
/** Take the box's version whole. */
function adopt(d, n) {
  place(d, n);
  d.title = norm(n.title); d.body = norm(n.body); d.base = { title: d.title, body: d.body };
  d.theirs = null; d.err = ""; d.state = "saved"; d.tries = 0; d.sent = []; d.refused = null;
  dropDraft(d.id);
}

// ---------- save ----------
const set = (d, state, err = "") => { d.state = state; d.err = err; onChange(d, "state"); };
/** One request at a time per note: each change raises `rev`, so they must not overlap. */
function lock(d, fn) { const p = d.chain.then(fn, fn); d.chain = p.catch(() => {}); return p; }

export function edited(d) {
  if (d.body.length < BIG) writeDraft(d);
  else if (!d.draftTimer) d.draftTimer = setTimeout(() => writeDraft(d), 400);
  if (d.state === "conflict" || d.state === "gone") return;
  if (d.state !== "saving") set(d, "dirty");
  clearTimeout(d.timer);
  d.timer = setTimeout(() => flush(d), WAIT_MS);
}
export function flush(d) {
  clearTimeout(d.timer); d.timer = null;
  if (d.draftTimer) writeDraft(d);
  return lock(d, () => push(d));
}
export const flushAll = () => docs.forEach((d) => { if (dirty(d) && !refused(d) && d.state !== "conflict" && d.state !== "gone") flush(d); });

async function push(d) {
  while (dirty(d) && !d.dropped && d.state !== "conflict" && d.state !== "gone") {
    if (untouched(d)) break;
    if (refused(d)) { if (d.state !== "error") set(d, "error", d.refused.err); return; }
    if (!app.unlocked) { set(d, "offline"); return; }
    const text = { title: d.title, body: d.body }, m = mark(text), first = !d.sent.includes(m);
    if (first) { d.sent = [...d.sent, m].slice(-MAX_SENT); writeDraft(d); }
    set(d, "saving");
    try {
      const making = d.isNew;
      const n = making
        ? await call("POST", "/notebook/notes", { id: d.id, ...text, book: d.book, section: d.section, pinned: d.pinned }, 30)
        : await call("PATCH", `/notebook/notes/${enc(d.id)}`, { ...text, rev: d.rev }, 30);
      const got = { title: norm(n.title), body: norm(n.body) };
      // In the trash, or the box already had this note with text that isn't from here.
      if (n.deleted || (making && !d.sent.includes(mark(got)))) { clash(d, n, got); return; }
      place(d, n);
      d.base = !making || same(got, text) ? text : got; // an earlier create may have landed with older text; the loop sends the rest
      d.sent = []; d.refused = null; d.tries = 0;
      if (dirty(d)) writeDraft(d); else { dropDraft(d.id); set(d, "saved"); }
      onChange(d, "saved");
    } catch (e) {
      // A 4xx answer means this try did not land, so it need not be remembered.
      if (first && httpCode(e) >= 400 && httpCode(e) < 500) d.sent = d.sent.filter((x) => x !== m);
      if (!(await failed(d, e, m))) return;
    }
  }
  // Typed back to what the box has: nothing left to send.
  if (!d.dropped && (!dirty(d) || untouched(d)) && !["saved", "conflict", "gone"].includes(d.state)) { dropDraft(d.id); d.refused = null; set(d, "saved"); }
}
function clash(d, n, text) {
  d.theirs = { ...n, ...text };
  writeDraft(d);
  set(d, "conflict");
}
/** Decide what a refused save means. True: the loop may go on. */
async function failed(d, e, m) {
  if (e === STALE || d.dropped) return false;
  const code = httpCode(e);
  if (code === 409) return reconcile(d);
  if (code === 404 && !d.isNew) { writeDraft(d); set(d, "gone"); return false; }
  if (code === 400 || code === 404) {
    // The notebook or section went away meanwhile: keep the note, as a quick note.
    if (d.isNew && (d.book || d.section)) { d.book = d.section = null; writeDraft(d); return true; }
  }
  if ([400, 413, 422].includes(code)) { // the same text can't succeed later: wait until it changes
    d.refused = { mark: m, err: plainErr(e) };
    writeDraft(d);
    if (!refused(d)) return true; // already changed while the answer was on its way
    set(d, "error", d.refused.err);
    return false;
  }
  writeDraft(d);
  if (code >= 400 && code < 500 && code !== 401 && code !== 408 && code !== 429) { set(d, "error", plainErr(e)); return false; }
  set(d, "offline", errText(e));
  const wait = Math.min(RETRY_MAX, RETRY_MIN * 2 ** d.tries++);
  clearTimeout(d.timer);
  d.timer = setTimeout(() => flush(d), wait);
  return false;
}
/** 409: the box holds a newer rev. Only a real difference in the text needs a decision. */
async function reconcile(d) {
  let n;
  try { n = await call("GET", `/notebook/notes/${enc(d.id)}`, null, 30); }
  catch (e) { return failed(d, httpCode(e) === 409 ? new Error("Network: try again") : e); }
  const theirs = { title: norm(n.title), body: norm(n.body) };
  if (!n.deleted && (same(theirs, d) || same(theirs, d.base) || d.sent.includes(mark(theirs)))) { // our own save had landed, or only a pin or move changed
    place(d, n); d.base = theirs; d.sent = [];
    if (dirty(d)) { writeDraft(d); return true; }
    dropDraft(d.id); set(d, "saved"); onChange(d, "saved");
    return false;
  }
  clash(d, n, theirs);
  return false;
}

// ---------- choosing a version ----------
/** Take the version on show out of the trash. If it changed again, show the newer one instead. */
async function restored(d, t) {
  try { return await call("PATCH", `/notebook/notes/${enc(d.id)}`, { restore: true, rev: t.rev }, 30); }
  catch (e) {
    if (httpCode(e) !== 409) throw e;
    const n = await call("GET", `/notebook/notes/${enc(d.id)}`, null, 30);
    clash(d, n, { title: norm(n.title), body: norm(n.body) });
    throw new Error("It changed again. Here is the latest version.");
  }
}
export async function keepMine(d) {
  const t = d.theirs, again = () => { d.isNew = true; d.rev = undefined; d.deleted = null; d.base = { title: "", body: "" }; };
  if (d.state === "gone") again(); // deleted for good elsewhere: write it again under the same id
  else if (t.deleted) {
    try { place(d, await restored(d, t)); d.base = { title: t.title, body: t.body }; }
    catch (e) { if (httpCode(e) !== 404) throw e; again(); } // gone from the trash too
  } else { place(d, t); d.base = { title: t.title, body: t.body }; }
  d.theirs = null; d.sent = []; d.state = "dirty";
  writeDraft(d);
  await flush(d);
  onChange(d, "saved");
}
/** Returns the text that was given up, so the caller can offer Undo. */
export function keepTheirs(d) {
  const mine = { title: d.title, body: d.body };
  adopt(d, d.theirs);
  onChange(d, "state");
  return mine;
}
export async function keepBoth(d) {
  if (d.theirs.deleted) { const t = d.theirs; d.theirs = { ...await restored(d, t), title: t.title, body: t.body }; }
  const t = d.theirs;
  const title = `${d.title.trim() || d.body.trim().split("\n")[0].replace(/^[\s#>*+-]+(\[[ xX]\]\s*)?/, "").slice(0, 80) || "Note"} (my copy)`;
  d.copyId = d.copyId || newId(); // the same id if this has to be tried again
  await call("POST", "/notebook/notes", { id: d.copyId, title, body: d.body, book: t.book, section: t.section }, 30);
  d.copyId = null;
  adopt(d, t);
  onChange(d, "saved");
}
export function discard(d) {
  clearTimeout(d.timer); clearTimeout(d.draftTimer); d.draftTimer = null;
  d.dropped = true;
  docs.delete(d.id); dropDraft(d.id);
}

// ---------- pin, move, trash ----------
/** Change something other than the text, after any unsent text has gone. */
export function change(d, fields) {
  clearTimeout(d.timer);
  return lock(d, async () => {
    if (untouched(d)) { Object.assign(d, fields); return; }
    await push(d);
    if (dirty(d) || d.state === "conflict" || d.state === "gone") throw new Error(d.state === "conflict" ? "Choose a version of this note first" : "Your latest text isn't saved yet. Try again when the note says Saved.");
    for (let i = 0; ; i++) {
      try { place(d, await call("PATCH", `/notebook/notes/${enc(d.id)}`, { ...fields, rev: d.rev }, 30)); break; }
      catch (e) {
        if (httpCode(e) !== 409 || i > 1) throw e;
        if (dirty(d)) throw new Error("This note is also being edited on another device. Try again in a moment."); // the text save sorts it out
        const n = await call("GET", `/notebook/notes/${enc(d.id)}`, null, 30);
        if (dirty(d)) throw new Error("Your latest text isn't saved yet. Try again when the note says Saved.");
        adopt(d, n);
        onChange(d, "state");
        if (n.deleted && !fields.restore) throw new Error("This note is in the trash. Restore it first.");
      }
    }
    onChange(d, "saved");
  }).finally(() => { if (dirty(d) && !d.dropped && !refused(d)) edited(d); });
}
export async function setNote(id, fields) {
  const d = docs.get(id);
  if (d) return change(d, fields);
  await call("PATCH", `/notebook/notes/${enc(id)}`, fields, 30);
}
/**
 * Move a note to the trash with its last words. Resolves to "trashed", to "gone"
 * (the box never had it, or no longer has it), or to "unsaved": the box does not
 * have the latest text, so nothing was deleted. Ask, then call again with force.
 */
export async function trashNote(id, force = false) {
  const d = docs.get(id), del = () => call("DELETE", `/notebook/notes/${enc(id)}`, null, 30);
  if (!d) { await del(); return "trashed"; }
  clearTimeout(d.timer);
  const r = await lock(d, async () => {
    if (untouched(d)) return "gone";
    if (!force) { await push(d); if (unsaved(d)) return "unsaved"; }
    const never = d.isNew && !d.theirs;
    try { await del(); return "trashed"; }
    catch (e) {
      // Out of reach, and as far as we know the box never had it: only the text here goes.
      if (e !== STALE && (httpCode(e) === 404 || (force && never))) return "gone";
      throw e;
    }
  });
  if (r !== "unsaved") discard(d);
  return r;
}
/** Let go of an open note the box has in full; unsent text stays. */
export function release(id) { const d = docs.get(id); if (d && !unsaved(d)) docs.delete(id); }

addEventListener("pagehide", () => docs.forEach((d) => { if (d.draftTimer) writeDraft(d); }));
document.addEventListener("visibilitychange", () => { if (document.hidden) flushAll(); });
/** The box says this note no longer exists. Its text stays here until the reader decides. */
export function markGone(d) { writeDraft(d); set(d, "gone"); }
