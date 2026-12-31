// Helm for Windows: Notebook, a tab of Mission. Quick notes and pinned notes,
// coloured notebooks with sections and pages, sources (links, files, pasted
// text) and cited answers whose [n] opens the exact passage. helmd serves it
// from /notebook/*. Typing, autosave and drafts live in notebook-doc.js.
// Server text is added as text nodes. Note and answer Markdown goes through
// renderMarkdown, which escapes everything first and never emits images.

import {
  h, icon, enc, toast, loop, on, provideCommands, put, modal, ask, confirmBox, contextMenu,
  app, withMenu, copyText, runTransfer, uploadBytes, bytes, settings, since,
} from "./core.js";
import {
  arr, obj, num, str, plural, cut, age, fullDate, chip, banner, secHead, card, skeleton, emptyState, btn, iconBtn,
  searchBox, segCtl, arrowNav, repaint, undoToast, isWeb, hostOf, openLink, openMission, goTrack, trackList, render,
} from "./mission.js";
import {
  docs, watchDocs, newDoc, openDoc, edited, flush, flushAll, dirty, unsaved, pending, recoverDrafts, keepMine, keepTheirs,
  keepBoth, discard, change, setNote, trashNote, markGone, plainErr, httpCode, call as api, STALE, useServer, elsewhere, bringOver,
  untouched, refused, release,
} from "./notebook-doc.js";

const COLOR = { lime: 1, blue: 0, amber: 2, violet: 3, rose: 5, teal: 4 };
const colorVar = (c) => `var(--mc-${COLOR[c] ?? 7})`;
const SRC_IC = { link: "link", page: "globe", pdf: "file", docx: "file", text: "note" };
const SRC_KIND = { link: "Link", page: "Web page", pdf: "PDF", docx: "Word", text: "Text" };
const FILES = ".pdf,.docx,.html,.htm,.txt,.md,.markdown,.csv,.tsv,.json,.tex,.bib,.rst,.log,.xml,.yaml,.yml";
const MAX_FILE = 25 * 1024 * 1024, ASK_SECS = 240;
const PRIVACY = "Asking or summarising sends the matching passages from your notes and sources to a model service outside this box. Nothing is sent until you press the button.";

const N = {
  home: null, homeErr: null, homeP: null,
  books: new Map(),   // id -> {data, err}
  asking: new Map(),  // book id -> {q, busy, err}
  busy: new Set(),    // summaries being written: "book:id" / "source:id"
  pane: null, scr: null, view: { name: "home" }, stack: [],
};
const home = () => obj(N.home);
const books = () => arr(home().books);
const bookOf = (id) => books().find((b) => b.id === id) || obj(obj(obj(N.books.get(id)).data).book);
const bookName = (id) => (id ? str(bookOf(id).title) || "Notebook" : "Quick notes");
const nameOf = (n) => str(n.name) || "New note";
const run = (p) => Promise.resolve(p).catch((e) => toast(plainErr(e), "bad"));

// ---------- loading ----------
export function loadNotebook() {
  if (N.homeP) return N.homeP;
  const p = N.homeP = api("GET", "/notebook", null, 30)
    .then((r) => { N.home = obj(r); N.homeErr = null; }, (e) => { if (e !== STALE) N.homeErr = plainErr(e); })
    .finally(() => { if (N.homeP === p) N.homeP = null; render(); });
  return p;
}
async function loadBook(id) {
  const c = N.books.get(id) || {};
  N.books.set(id, c);
  try { c.data = obj(await api("GET", `/notebook/books/${enc(id)}`, null, 30)); c.err = null; }
  catch (e) { if (e === STALE) return; c.err = plainErr(e); c.gone = httpCode(e) === 404; }
  drawPane();
}
/** After any change: refresh the lists on screen. */
function reload(bookId = null) {
  const v = N.view, ids = new Set([bookId, v.name === "book" ? v.id : null, v.name === "note" && v.doc ? v.doc.book : null].filter(Boolean));
  return Promise.all([loadNotebook(), ...[...ids].map(loadBook)]);
}
/** Called by Mission when its data refreshes or this tab opens. */
export function refreshNotebook() {
  loadNotebook();
  if (N.scr && N.scr.load) N.scr.load();
}
const drawPane = () => { if (N.scr && N.pane && N.pane.isConnected) N.scr.draw(); };

let listTimer = null;
watchDocs((d, what) => {
  if (N.scr && N.scr.docChanged) N.scr.docChanged(d);
  if (what === "saved") { clearTimeout(listTimer); listTimer = setTimeout(() => reload(d.book), 500); }
  else if (["conflict", "gone", "error", "offline"].includes(d.state)) drawPane();
});
on("lock", () => { closeFind(); });
/** Unlocked: send any text that never reached the box. */
export function startNotebook() {
  if (useServer(app.server)) {
    Object.assign(N, { home: null, homeErr: null, homeP: null, stack: [], view: { name: "home" } });
    N.books.clear(); N.asking.clear(); N.busy.clear();
    if (N.pane) go(N.view, { replace: true });
  }
  const n = recoverDrafts();
  if (n) toast(`Recovered unsaved text in ${plural(n, "note")}`, "good", 6000);
}

// ---------- moving between screens ----------
const SCREENS = { home: homeScreen, book: bookScreen, note: noteScreen, source: sourceScreen, trash: trashScreen };
const scroller = () => N.pane && N.pane.closest(".bx-body");
function go(view, { replace = false, back = false } = {}) {
  const sc = scroller();
  if (N.view && !back && !replace) { N.stack.push({ ...N.view, scroll: sc ? sc.scrollTop : 0 }); if (N.stack.length > 30) N.stack.shift(); }
  if (N.scr && N.scr.leave) N.scr.leave();
  N.view = view;
  if (!N.pane) return;
  N.scr = SCREENS[view.name](view);
  put(N.pane, N.scr.el);
  N.scr.draw();
  if (N.scr.load) N.scr.load();
  if (sc) sc.scrollTop = back ? num(view.scroll) : 0;
  if (N.scr.focus) N.scr.focus();
}
export function goBack() {
  const v = N.stack.pop();
  if (v) go(v, { back: true }); else if (N.view.name !== "home") go({ name: "home" }, { replace: true });
}
export const goHome = () => { N.stack = []; go({ name: "home" }, { replace: true }); };
const show = (view) => { openMission("notebook"); go(view); };
export const openBook = (id, tab = "notes") => show({ name: "book", id, tab });
export const openNote = (id, extra = {}) => show({ name: "note", id, ...extra });
export const openSourceById = (id, book) => show({ name: "source", id, book });
export function newNote(book = null, section = null) { show({ name: "note", doc: newDoc(book, section), fresh: true }); }

export function buildNotebook() {
  N.pane = h("div", { class: "bx-pane mn-pane nb-pane" });
  arrowNav(N.pane);
  N.pane.addEventListener("click", (e) => {
    const a = e.target.closest("a.link[data-href]");
    if (a) { e.preventDefault(); openLink(a.dataset.href); return; }
    const cp = e.target.closest("[data-copy]");
    if (cp) copyText(cp.closest(".code").querySelector("code").textContent);
  });
  N.pane.addEventListener("keydown", (e) => {
    if (e.key === "Enter" && e.target.matches("a.link[data-href]")) { e.preventDefault(); openLink(e.target.dataset.href); }
  });
  const v = N.view;
  N.scr = null;
  queueMicrotask(() => { if (!N.scr) go(v, { replace: true }); });
  return { el: N.pane, draw: () => { if (N.scr) N.scr.draw(); } };
}

// ---------- shared pieces ----------
const crumb = (label = "Back") => h("button", { class: "btn ghost small nb-back", title: "Back (Alt+Left)", onclick: goBack }, icon("chevron"), label);
const privacy = () => h("p", { class: "small muted nb-privacy" }, icon("send"), h("span", {}, PRIVACY));
const dot = (color) => h("i", { class: "nb-dot", style: { "--c": colorVar(color) }, "aria-hidden": "true" });

/** Rendered Markdown. With onToggle, each "- [ ]" line becomes a real checkbox. */
function markdown(text, onToggle = null) {
  let fence = false;
  const src = str(text).replace(/[\u0002\u0003]/g, "").split("\n").map((l, i) => {
    if (/^\s*```/.test(l)) { fence = !fence; return l; }
    return fence ? l : l.replace(/^(\s*(?:[-*+]|\d+[.)])\s+\[[ xX]\]\s+)(?=\S)/, `$1\u0002${i}\u0003 `);
  }).join("\n");
  const el = h("div", { class: "md nb-md", html: window.renderMarkdown(src) });
  el.querySelectorAll("a.link").forEach((a) => { a.tabIndex = 0; a.setAttribute("role", "link"); });
  el.querySelectorAll("li > span.check").forEach((s) => {
    const li = s.parentNode, m = li.textContent.match(/\u0002(\d+)\u0003/), done = s.textContent.includes("☑");
    li.classList.add("nb-task"); li.classList.toggle("done", done);
    if (!m) return;
    const b = h("button", { class: "nb-check", role: "checkbox", "aria-checked": String(done), "data-line": m[1], disabled: !onToggle, onclick: () => onToggle(Number(m[1])) }, done ? icon("check") : null);
    s.replaceWith(b);
  });
  const w = document.createTreeWalker(el, NodeFilter.SHOW_TEXT);
  while (w.nextNode()) if (w.currentNode.data.includes("\u0002")) w.currentNode.data = w.currentNode.data.replace(/\s?\u0002\d+\u0003 /g, (x) => (/^\s/.test(x) ? " " : ""));
  el.querySelectorAll(".nb-check").forEach((b) => b.setAttribute("aria-label", cut(b.parentNode.textContent.trim(), 120)));
  return el;
}
function noteMenu(n) {
  return [
    { label: "Open", icon: "note", run: () => openNote(n.id) },
    { label: n.pinned ? "Unpin" : "Pin", icon: "pin", run: () => pin(n) },
    { label: "Move to…", icon: "folder", run: () => moveNote(n) }, "-",
    { label: "Move to trash", icon: "trash", danger: true, hint: "Del", run: () => toTrash(n.id, nameOf(n), n.book) },
  ];
}
const pin = (n) => setNote(n.id, { pinned: !n.pinned }).then(() => reload(n.book));
/** Save the latest text, then trash. If the box can't take it, ask before anything is lost. */
async function toTrash(id, name, book) {
  let r = await trashNote(id);
  if (r === "unsaved") {
    const d = docs.get(id), onBox = d && (!d.isNew || d.theirs);
    if (!(await confirmBox("Delete without saving?", onBox ? "Your latest changes haven't reached the box and will be lost. The version there goes to the trash."
      : "This note hasn't reached the box, so it can't go to the trash. It will be gone for good.", "Delete"))) return;
    r = await trashNote(id, true);
  }
  if (N.view.name === "note" && (N.view.id === id || obj(N.view.doc).id === id)) goBack();
  N.stack = N.stack.filter((v) => !(v.name === "note" && (v.id === id || obj(v.doc).id === id)));
  reload(book);
  if (r === "trashed") undoToast(`"${cut(name, 40)}" moved to the trash`, () => run(api("PATCH", `/notebook/notes/${enc(id)}`, { restore: true }, 30).then(() => reload(book))));
  else toast(`"${cut(name, 40)}" deleted`);
}
function noteRow(n, { where = false, current = false } = {}) {
  const todo = num(n.todo), done = num(n.done), d = docs.get(n.id);
  const sub = [where && n.book ? bookName(n.book) : null, str(n.preview)].filter(Boolean).join(" · ");
  const row = h("div", { class: `mn-row nb-note${current ? " current" : ""}`, "data-key": `nb:${n.id}`, role: "listitem" },
    h("button", { class: "mn-row-main", "data-nav": "", "aria-current": current ? "true" : null, onclick: () => (current ? null : openNote(n.id)) },
      where && n.book ? dot(bookOf(n.book).color) : null,
      h("span", { class: "mn-row-text" }, h("span", { class: "mn-title" }, nameOf(n)), h("span", { class: "mn-sub" }, sub || "No other text")),
      d && unsaved(d) && d.state !== "saving" ? chip("not saved", "warn") : null,
      todo ? chip(`${done}/${todo}`, done === todo ? "ok" : "", `${done} of ${todo} ticked`, "todo") : null,
      h("span", { class: "mn-when", title: fullDate(n.updated) }, age(n.updated))),
    h("span", { class: "mn-acts" }, iconBtn(n.pinned ? `Unpin ${nameOf(n)}` : `Pin ${nameOf(n)}`, "pin", () => run(pin(n)), "", n.pinned ? "nb-on" : ""),
      iconBtn(`More for ${nameOf(n)}`, "more", (e) => contextMenu(e, noteMenu(n)))));
  row.addEventListener("keydown", (e) => { if (e.key === "Delete") { e.preventDefault(); run(toTrash(n.id, nameOf(n), n.book)); } });
  return withMenu(row, () => noteMenu(n));
}
const noteList = (list, opts) => h("div", { role: "list" }, list.map((n) => noteRow(n, opts)));
const failBanner = (what, err, again) => banner(`${what}: ${err}`, "bad", btn("Retry", "refresh", again));

// ---------- dialogs ----------
function bookDialog(b = null, track = "") {
  const title = h("input", { value: b ? str(b.title) : "", class: "wide", maxlength: "200", placeholder: "Notebook name" });
  let color = b ? str(b.color) : "lime";
  const names = arr(home().colors).length ? arr(home().colors).map(str) : Object.keys(COLOR);
  const sw = h("div", { class: "nb-swatches", role: "radiogroup", "aria-label": "Colour" });
  const drawSw = () => put(sw, names.map((c) => h("button", { type: "button", class: `nb-swatch${c === color ? " active" : ""}`, role: "radio", "aria-checked": String(c === color), "aria-label": c, title: c, style: { "--c": colorVar(c) }, onclick: () => { color = c; drawSw(); sw.querySelector(".active").focus(); } }, c === color ? icon("check") : null)));
  drawSw();
  const at = b ? str(b.track) : track, list = trackList();
  const sel = h("select", {}, h("option", { value: "" }, "No R&D track"), list.map((t) => h("option", { value: t.id, selected: t.id === at }, str(t.name) || t.id)),
    at && !list.some((t) => t.id === at) ? h("option", { value: at, selected: true }, at) : null);
  title.addEventListener("keydown", (e) => { if (e.key === "Enter") title.closest(".modal").querySelector(".modal-foot .primary").click(); });
  return modal(b ? "Edit notebook" : "New notebook", h("div", { class: "nb-form" }, h("label", { class: "field" }, "Name", title), h("div", { class: "field" }, "Colour", sw), h("label", { class: "field" }, "R&D track", sel)), [
    { label: "Cancel", result: null },
    { label: b ? "Save" : "Create", kind: "primary", value: async () => {
      if (!title.value.trim()) { title.focus(); return undefined; }
      try { return await api(b ? "PATCH" : "POST", `/notebook/books${b ? `/${enc(b.id)}` : ""}`, { title: title.value.trim(), color, track: sel.value }, 30); }
      catch (e) { toast(plainErr(e), "bad"); return undefined; }
    } },
  ]);
}
export async function newBook(track = "") {
  const b = await bookDialog(null, typeof track === "string" ? track : "");
  if (b && b.id) { await loadNotebook(); openBook(b.id); }
}
async function moveNote(n) {
  if (!N.home) await loadNotebook();
  const bk = h("select", {}, h("option", { value: "" }, "Quick notes"), books().map((b) => h("option", { value: b.id, selected: b.id === n.book }, str(b.title))));
  const sec = h("select", {});
  let want = 0;
  const fill = async (keep) => {
    const mine = ++want;
    put(sec, h("option", { value: "" }, "No section")); sec.disabled = true;
    if (!bk.value) return;
    try {
      const r = await api("GET", `/notebook/books/${enc(bk.value)}`, null, 30);
      if (mine !== want) return;
      put(sec, h("option", { value: "" }, "No section"), arr(r.sections).map((s) => h("option", { value: s.id, selected: s.id === keep }, str(s.title))));
      sec.disabled = !arr(r.sections).length;
    } catch (e) { toast(plainErr(e), "bad"); }
  };
  bk.addEventListener("change", () => fill(null)); fill(n.section);
  const from = n.book;
  const r = await modal("Move note", h("div", { class: "nb-form" }, h("label", { class: "field" }, "Notebook", bk), h("label", { class: "field" }, "Section", sec)), [
    { label: "Cancel", result: null },
    { label: "Move", kind: "primary", value: async () => {
      try { await setNote(n.id, { book: bk.value || null, section: sec.value || null }); return { book: bk.value }; }
      catch (e) { toast(plainErr(e), "bad"); return undefined; }
    } },
  ]);
  if (!r) return;
  toast(`Moved to ${bookName(r.book)}`, "good");
  if (from) loadBook(from);
  reload(r.book || null);
}

// ---------- search ----------
let closeFind = () => {};
/** A search box whose results replace `body` while there is a query. */
function finder(placeholder, bookId, view) {
  const out = h("div", { class: "nb-results hidden", "aria-live": "polite" });
  let t = null, n = 0;
  const body = h("div", { class: "nb-stack" });
  const go1 = (hit) => (hit.kind === "source" ? show({ name: "source", id: hit.id, book: hit.book, page: hit.page, quote: str(hit.snippet) }) : openNote(hit.id));
  const find = async () => {
    const q = box.value.trim(), mine = ++n;
    view.q = box.value;
    out.classList.toggle("hidden", !q); body.classList.toggle("hidden", !!q);
    if (!q) return;
    if (!out.firstChild) put(out, card("Search results", "", skeleton(3)));
    try {
      const r = await api("GET", `/notebook/search?q=${enc(q)}${bookId ? `&book=${enc(bookId)}` : ""}`, null, 30);
      if (mine !== n) return;
      const hits = arr(r.hits);
      put(out, card("Search results", "", secHead("Results", plural(hits.length, "match", "matches")), hits.length
        ? h("div", { role: "list" }, hits.map((x, i) => h("div", { class: "mn-row", role: "listitem", "data-key": `hit:${i}` }, h("button", { class: "mn-row-main", "data-nav": "", onclick: () => go1(x) },
          h("span", { class: "mn-kind" }, icon(x.kind === "source" ? "file" : "note")),
          h("span", { class: "mn-row-text" }, h("span", { class: "mn-title" }, str(x.name) || "Untitled"), h("span", { class: "mn-sub mn-wrap" }, str(x.snippet))),
          x.page ? chip(`page ${num(x.page)}`) : null, chip(x.book ? cut(bookName(x.book), 28) : "Quick note")))))
        : emptyState("search", "Nothing found", "Try fewer or different words.")));
    } catch (e) { if (mine === n) put(out, failBanner("Search failed", plainErr(e), find)); }
  };
  const box = searchBox(placeholder, str(view.q), () => { clearTimeout(t); t = setTimeout(find, 250); });
  box.addEventListener("keydown", (e) => { if (e.key === "Escape" && box.value) { e.preventDefault(); e.stopPropagation(); box.value = ""; find(); } });
  closeFind = () => { clearTimeout(t); n++; };
  if (view.q) find();
  return { box, out, body };
}

// ---------- home ----------
function homeScreen(view) {
  const f = finder("Search notes and sources", "", view);
  const trashBtn = h("button", { class: "btn ghost small", onclick: () => go({ name: "trash" }) });
  const el = h("div", { class: "nb-stack" },
    h("div", { class: "bx-toolbar" }, f.box, h("span", { class: "bx-grow" }), trashBtn, btn("New notebook", "book", () => newBook()), btn("New quick note", "plus", () => newNote(), "primary small", { title: "New quick note (Alt+N)" })), f.out, f.body);
  const draw = () => {
    const n = num(home().trash);
    put(trashBtn, icon("trash"), n ? `Trash (${n})` : "Trash");
    if (!N.home) { put(f.body, N.homeErr ? failBanner("Couldn't load your notebook", N.homeErr, loadNotebook) : h("div", { class: "bx-card" }, skeleton(6)), unsentCard(), elsewhereBanner()); return; }
    const pinned = arr(home().pinned), quick = arr(home().quick).filter((x) => !x.pinned), recent = arr(home().recent).filter((x) => x.book && !x.pinned);
    repaint(f.body,
      N.homeErr ? banner(`Showing older data. The last update failed: ${N.homeErr}`, "warn", btn("Retry", "refresh", loadNotebook)) : null,
      unsentCard(), elsewhereBanner(),
      card("Notebooks", "", secHead("Notebooks", books().length || null), books().length ? h("div", { class: "nb-books", role: "list" }, books().map(bookTile))
        : h("div", { class: "nb-hint" }, h("p", { class: "small muted mn-flat" }, "A notebook keeps pages, sources and answers on one subject together."), btn("New notebook", "plus", () => newBook()))),
      h("div", { class: "nb-cols" },
        h("div", { class: "bx-col" },
          pinned.length ? card("Pinned", "", secHead("Pinned", pinned.length), noteList(pinned, { where: true })) : null,
          card("Quick notes", "", secHead("Quick notes", quick.length || null), quick.length ? noteList(quick) : emptyState("note", "No quick notes", "Press New quick note and start typing. It saves itself."))),
        card("Recent pages", "", secHead("Recent pages"), recent.length ? noteList(recent, { where: true }) : h("p", { class: "small muted mn-flat" }, "Pages you edit in notebooks appear here."))));
  };
  return { el, draw, load: loadNotebook, leave: () => closeFind() };
}
function bookTile(b) {
  const menu = () => bookMenu(b);
  const t = trackList().find((x) => x.id === b.track);
  return withMenu(h("div", { class: "nb-book", role: "listitem", "data-key": `book:${b.id}`, style: { "--c": colorVar(b.color) } },
    h("button", { class: "nb-book-main", "data-nav": "", onclick: () => openBook(b.id) },
      h("b", {}, str(b.title) || "Untitled notebook"),
      h("span", { class: "small muted" }, `${plural(num(b.notes), "page")} · ${plural(num(b.sources), "source")}`),
      h("span", { class: "small muted nb-book-foot" }, t ? cut(str(t.name), 30) : num(b.updated) ? `Edited ${since(b.updated, age(b.updated))}` : "Never edited")),
    iconBtn(`More for ${str(b.title)}`, "more", (e) => contextMenu(e, menu()))), menu);
}
const bookMenu = (b) => [
  { label: "Open", icon: "book", run: () => openBook(b.id) },
  { label: "New page", icon: "plus", run: () => newNote(b.id) },
  { label: "Edit name, colour, track…", icon: "pencil", run: () => editBook(b) },
  b.track && trackList().some((t) => t.id === b.track) ? { label: "Show R&D track", icon: "target", run: () => goTrack(b.track) } : null, "-",
  { label: "Delete notebook…", icon: "trash", danger: true, run: () => deleteBook(b) },
];
const editBook = async (b) => { if (await bookDialog(b)) reload(b.id); };
async function deleteBook(b) {
  await Promise.all([...docs.values()].filter((d) => d.book === b.id && dirty(d)).map(flush));
  if (!(await confirmBox(`Delete "${cut(str(b.title), 60)}"?`, `Its ${plural(num(b.notes), "page")} will go to the trash for 30 days. Its ${plural(num(b.sources), "source")}, its sections and its saved answers are deleted for good.`))) return;
  await api("DELETE", `/notebook/books/${enc(b.id)}`, null, 30);
  docs.forEach((d, id) => { if (d.book === b.id && !unsaved(d)) docs.delete(id); });
  N.books.delete(b.id);
  N.stack = N.stack.filter((v) => v.id !== b.id && v.book !== b.id && !(v.doc && v.doc.book === b.id));
  toast("Notebook deleted. Its pages are in the trash.", "good");
  if (N.view.name !== "home") goHome();
  loadNotebook();
}
/** Text the box does not have yet: offline, refused, or waiting for a choice of version. */
function unsentCard() {
  const list = pending().filter((d) => d.state !== "saving" && d.state !== "dirty");
  if (!list.length) return null;
  const why = { conflict: "Changed on another device. Choose a version.", gone: "Deleted on another device. Your text is still here.", error: "Refused by the box", offline: "Waiting for the connection" };
  return card("Not saved yet", "nb-unsent", secHead("Not saved yet", list.length), h("p", { class: "small muted mn-flat" }, "This text is kept on this PC and has not reached the box."),
    h("div", { role: "list" }, list.map((d) => h("div", { class: "mn-row", role: "listitem", "data-key": `draft:${d.id}` }, h("button", { class: "mn-row-main", "data-nav": "", onclick: () => show({ name: "note", doc: d }) },
      h("span", { class: "mn-kind" }, icon("warn")), h("span", { class: "mn-row-text" }, h("span", { class: "mn-title" }, docName(d)), h("span", { class: "mn-sub" }, d.state === "error" ? `${why.error}: ${d.err}` : why[d.state] || "")))))));
}
/** Drafts from before the app pointed at this address. They go nowhere until the reader says so. */
function elsewhereBanner() {
  const n = elsewhere().length;
  return n ? banner(`${plural(n, "unsent note")} on this PC ${n === 1 ? "was" : "were"} written for another server address.`, "warn", btn("Send here", "send", () => { try { bringOver(); } catch (e) { toast(plainErr(e), "bad"); } render(); })) : null;
}
const docName = (d) => cut(d.title.trim() || d.body.split("\n").map((l) => l.replace(/^\s*(#+|[-*+](\s\[[ xX]\])?|>|\d+\.)\s+/, "").trim()).find(Boolean) || "New note", 80);

// ---------- one notebook ----------
function bookScreen(view) {
  const id = view.id, get = () => obj(obj(N.books.get(id)).data);
  view.tab = view.tab || "notes";
  const f = finder("Search this notebook", id, view);
  const head = h("div", { class: "nb-book-head" }), area = h("div", { class: "nb-stack" }), note = h("div");
  const seg = segCtl(() => { const d = get(); return [["notes", d.notes ? `Pages ${arr(d.notes).length}` : "Pages"], ["sources", d.sources ? `Sources ${arr(d.sources).length}` : "Sources"], ["ask", "Ask"]]; },
    () => view.tab, (t) => { view.tab = t; built = ""; draw(); }, "Notebook parts");
  put(f.body, area);
  const el = h("div", { class: "nb-stack" }, head, note, h("div", { class: "bx-toolbar" }, seg, h("span", { class: "bx-grow" }), f.box), f.out, f.body);
  let stop = null, built = "", askUi = null;
  const draw = () => {
    const c = obj(N.books.get(id)), d = get(), b = { id, ...obj(d.book) };
    el.style.setProperty("--c", colorVar(b.color));
    const t = trackList().find((x) => x.id === b.track);
    repaint(head, h("div", { class: "nb-head-row", "data-key": "head" }, crumb("Notebook"), dot(b.color), h("h3", { class: "nb-title" }, str(b.title) || (c.data ? "Untitled notebook" : "Loading…")),
      t ? h("button", { class: "linkbtn small", title: "Show this R&D track", onclick: () => goTrack(t.id) }, icon("target"), cut(str(t.name), 40)) : null, h("span", { class: "bx-grow" }),
      btn("New page", "plus", () => newNote(id), "primary small"), iconBtn("Edit notebook", "pencil", () => run(editBook(b))), iconBtn("More for this notebook", "more", (e) => contextMenu(e, bookMenu(b)))));
    put(note, c.err ? (c.gone ? banner("This notebook was deleted.", "bad", btn("All notebooks", "book", goHome)) : failBanner(c.data ? "Showing older data. The last update failed" : "Couldn't load this notebook", c.err, () => loadBook(id))) : null);
    seg.draw();
    if (!c.data) { built = ""; put(area, c.err ? null : h("div", { class: "bx-card" }, skeleton(6))); return; }
    if (view.tab === "notes") { repaint(area, pagesPart(b, d)); built = "notes"; }
    else if (view.tab === "sources") { repaint(area, sourcesPart(b, d)); built = "sources"; }
    else { if (built !== "ask") { askUi = askPart(b); put(area, askUi.el); built = "ask"; } askUi.draw(b, d); }
    if (!stop && arr(d.sources).some((s) => s.status === "reading")) {
      stop = loop(async () => { await loadBook(id); if (!arr(get().sources).some((s) => s.status === "reading") && stop) { stop(); stop = null; loadNotebook(); } }, 2500, () => !!el.isConnected && !!el.offsetParent);
    }
  };
  return { el, draw, load: () => loadBook(id), leave: () => { closeFind(); if (stop) { stop(); stop = null; } } };
}
function pagesPart(b, d) {
  const secs = arr(d.sections), notes = arr(d.notes);
  const loose = notes.filter((n) => !secs.some((s) => s.id === n.section));
  const add = async () => { const t = await ask("New section", "Section name"); if (t && t.trim()) { await api("POST", `/notebook/books/${enc(b.id)}/sections`, { title: t.trim() }, 30); loadBook(b.id); } };
  const menu = (s) => [
    { label: "New page here", icon: "plus", run: () => newNote(b.id, s.id) },
    { label: "Rename…", icon: "pencil", run: async () => { const t = await ask("Rename section", "Section name", str(s.title)); if (t && t.trim()) { await api("PATCH", `/notebook/sections/${enc(s.id)}`, { title: t.trim() }, 30); loadBook(b.id); } } }, "-",
    { label: "Delete section…", icon: "trash", danger: true, run: async () => { if (await confirmBox(`Delete section "${cut(str(s.title), 60)}"?`, "Its pages stay in this notebook.")) { await api("DELETE", `/notebook/sections/${enc(s.id)}`, null, 30); docs.forEach((x) => { if (x.section === s.id) x.section = null; }); loadBook(b.id); } } },
  ];
  if (!notes.length && !secs.length) return [card("Pages", "", emptyState("note", "No pages yet", "Pages save themselves as you type."), h("div", { class: "nb-center" }, btn("New page", "plus", () => newNote(b.id)), btn("New section", "folder", () => run(add()))))];
  return [
    loose.length || !secs.length ? card("Pages", "", secHead(secs.length ? "No section" : "Pages", loose.length), noteList(loose)) : null,
    secs.map((s) => {
      const list = notes.filter((n) => n.section === s.id);
      return h("section", { class: "bx-card", "aria-label": str(s.title), "data-key": `sec:${s.id}` },
        h("div", { class: "bx-sec-head" }, h("h3", { class: "nb-sec" }, str(s.title) || "Section"), h("span", { class: "bx-sec-trail" }, list.length), iconBtn(`New page in ${str(s.title)}`, "plus", () => newNote(b.id, s.id)), iconBtn(`More for section ${str(s.title)}`, "more", (e) => contextMenu(e, menu(s)))),
        list.length ? noteList(list) : h("p", { class: "small muted mn-flat" }, "No pages in this section."));
    }),
    h("div", {}, btn("New section", "plus", () => run(add()), "ghost small")),
  ];
}

// ---------- sources ----------
async function addText(b, kind) {
  const url = h("input", { class: "wide", type: "url", placeholder: "https://", spellcheck: "false" });
  const title = h("input", { class: "wide", maxlength: "200", placeholder: "Name (optional)" }), text = h("textarea", { rows: "12", class: "wide", placeholder: "Paste the text here" });
  const link = kind === "link";
  url.addEventListener("keydown", (e) => { if (e.key === "Enter") url.closest(".modal").querySelector(".modal-foot .primary").click(); });
  const r = await modal(link ? "Add a link" : "Add pasted text", h("div", { class: "nb-form" }, link
    ? [h("label", { class: "field" }, "Web address", url), h("p", { class: "small muted mn-flat" }, "The box fetches the page or PDF and keeps its text. Only public addresses work.")]
    : [h("label", { class: "field" }, "Name", title), h("label", { class: "field" }, "Text", text)]), [
    { label: "Cancel", result: null },
    { label: "Add", kind: "primary", value: async () => {
      const u = url.value.trim();
      if (link && !isWeb(u)) { toast("Enter an address that starts with http:// or https://", "bad"); url.focus(); return undefined; }
      if (!link && !text.value.trim()) { text.focus(); return undefined; }
      try { return await api("POST", `/notebook/books/${enc(b.id)}/sources`, link ? { url: u } : { title: title.value.trim(), text: text.value }, 60); }
      catch (e) { toast(plainErr(e), "bad"); return undefined; }
    } },
  ], { wide: !link });
  if (r) loadBook(b.id);
}
function pickFiles(b) {
  const i = h("input", { type: "file", multiple: true, accept: FILES });
  i.addEventListener("change", () => addFiles(b.id, [...i.files]));
  i.click();
}
function addFiles(bookId, files) {
  const send = async (f) => {
    if (f.size > MAX_FILE) { toast(`${f.name} is ${bytes(f.size)}. The limit is 25 MB.`, "bad"); return; }
    try { await runTransfer("up", f.name, (tid) => uploadBytes(f, `/notebook/books/${enc(bookId)}/files`, {}, tid), null, null, { retry: () => send(f) }); }
    catch (e) { toast(`${f.name}: ${plainErr(e)}`, "bad"); }
    loadBook(bookId);
  };
  return Promise.all(files.map(send));
}
/** The open notebook, when files dropped on the window should become its sources. */
export const notebookDropTarget = () => (N.pane && N.pane.offsetParent && N.view.name === "book" ? { id: N.view.id, name: bookName(N.view.id) } : null);
export async function notebookDrop(paths) {
  const t = notebookDropTarget();
  if (!t) return;
  if (N.view.tab !== "sources") { N.view.tab = "sources"; drawPane(); }
  await Promise.all(paths.map(async (p) => {
    const name = p.split(/[\\/]/).pop();
    try { await runTransfer("up", name, "upload", { endpoint: `/notebook/books/${enc(t.id)}/files`, localPath: p, fields: {} }); }
    catch (e) { toast(`${name}: ${plainErr(e)}`, "bad"); }
  }));
  loadBook(t.id);
}
const srcStatus = (s) => (s.status === "ready" ? null : s.status === "reading" ? h("span", { class: "bx-chip" }, h("span", { class: "spinner nb-spin", "aria-hidden": "true" }), "Reading") : chip("Could not read", "bad", null, "warn"));
const retrySource = (s) => api("POST", `/notebook/sources/${enc(s.id)}/retry`, null, 60).then(() => loadBook(s.book));
async function deleteSource(s) {
  if (!(await confirmBox(`Delete "${cut(str(s.title), 60)}"?`, "Its text and summary are removed from this notebook. Answers that quoted it keep the quote."))) return;
  await api("DELETE", `/notebook/sources/${enc(s.id)}`, null, 30);
  if (N.view.name === "source" && N.view.id === s.id) goBack();
  reload(s.book);
}
function sourcesPart(b, d) {
  const list = arr(d.sources);
  const add = h("div", { class: "bx-toolbar" }, btn("Add link", "link", () => run(addText(b, "link"))), btn("Add file", "attach", () => pickFiles(b)), btn("Paste text", "note", () => run(addText(b, "text"))),
    h("span", { class: "small muted" }, "PDF, Word, web page or text, up to 25 MB. You can also drop files here."));
  return [add, card("Sources", "", secHead("Sources", list.length || null), list.length ? h("div", { role: "list" }, list.map((s) => {
    const failed = s.status === "failed", ready = s.status === "ready", stale = ready && str(s.error); // stale: reading it again failed, the earlier text stays
    const menu = () => [ready ? { label: "Read", icon: "eye", run: () => openSource(s) } : null, isWeb(s.url) ? { label: "Open original", icon: "open", run: () => openLink(s.url) } : null,
      (failed || stale) && isWeb(s.url) ? { label: "Try again", icon: "refresh", run: () => retrySource(s) } : null, "-", { label: "Delete…", icon: "trash", danger: true, run: () => deleteSource(s) }];
    return withMenu(h("div", { class: "mn-row", role: "listitem", "data-key": `src:${s.id}` },
      h("button", { class: "mn-row-main", "data-nav": "", onclick: () => (ready ? openSource(s) : failed ? toast(str(s.error) || "This source could not be read") : toast("Still reading this source")) },
        h("span", { class: "mn-kind" }, icon(SRC_IC[s.kind] || "file")),
        h("span", { class: "mn-row-text" }, h("span", { class: "mn-title" }, str(s.title) || hostOf(s.url) || "Untitled source"),
          failed ? h("span", { class: "mn-sub mn-wrap bx-bad" }, `${str(s.error) || "It could not be read."}${isWeb(s.url) ? "" : " Add it again; the original was not kept."}`)
            : h("span", { class: "mn-sub" }, [SRC_KIND[s.kind] || str(s.kind), isWeb(s.url) ? hostOf(s.url) : "", num(s.chars) ? `${num(s.chars).toLocaleString()} characters` : "", obj(s.summary).text ? "summarised" : ""].filter(Boolean).join(" · ")),
          stale ? h("span", { class: "mn-sub mn-wrap bx-bad" }, stale) : null),
        srcStatus(s), h("span", { class: "mn-when", title: fullDate(s.created) }, age(s.created))),
      h("span", { class: "mn-acts" }, (failed || stale) && isWeb(s.url) ? btn("Try again", "refresh", () => run(retrySource(s))) : null, failed && !isWeb(s.url) ? btn("Add again", "attach", () => (s.kind === "text" ? run(addText(b, "text")) : pickFiles(b))) : null,
        iconBtn(`More for ${str(s.title)}`, "more", (e) => contextMenu(e, menu())))), menu);
  })) : emptyState("file", "No sources yet", "Add a paper, a web page or some text, then ask questions about it."))];
}
const openSource = (s, extra = {}) => show({ name: "source", id: s.id, book: s.book, ...extra });

// ---------- summaries and answers ----------
function summaryBox(kind, id, s, can, done) {
  const key = `${kind}:${id}`, busy = N.busy.has(key), has = str(obj(s).text);
  const go1 = async () => {
    if (N.busy.has(key)) return;
    N.busy.add(key); drawPane();
    try { await api("POST", `/notebook/${kind}s/${enc(id)}/summary`, null, ASK_SECS); await done(); }
    catch (e) { toast(httpCode(e) === 503 ? "No model service could answer just now. Try again in a minute." : plainErr(e), "bad"); }
    finally { N.busy.delete(key); drawPane(); }
  };
  const covered = num(obj(s).covered);
  return h("section", { class: "bx-card nb-summary", "aria-label": "Summary", "data-key": `sum:${id}` },
    h("div", { class: "bx-sec-head" }, h("h3", {}, "Summary"), h("span", { class: "bx-grow" }), busy ? h("span", { class: "small muted" }, h("span", { class: "spinner nb-spin" }), "Summarising…") : btn(has ? "Summarise again" : "Summarise", "bolt", go1, "small", { disabled: !can })),
    has ? [markdown(has), h("p", { class: "small muted mn-flat" }, [str(s.model), num(s.created) ? since(s.created) : ""].filter(Boolean).join(" · "))]
      : h("p", { class: "small muted mn-flat" }, can ? `No summary of this ${kind === "book" ? "notebook" : "source"} yet.` : "Add a page or a source first."),
    has && covered > 0 && covered < 1 ? banner(`This covers about ${Math.max(1, Math.round(covered * 100))}% of the text. The rest was too long to send.`) : null);
}
function askPart(b) {
  const id = b.id, st = N.asking.get(id) || { q: "", busy: false, err: "" };
  N.asking.set(id, st);
  const q = h("textarea", { rows: "2", maxlength: "2000", class: "nb-q", placeholder: "Ask about the pages and sources in this notebook", "aria-label": "Question" });
  q.value = st.q;
  const send = h("button", { class: "btn primary small", onclick: () => submit() }, icon("send"), "Ask");
  q.addEventListener("input", () => { st.q = q.value; send.disabled = st.busy || !st.q.trim(); });
  q.addEventListener("keydown", (e) => { if (e.key === "Enter" && !e.shiftKey && !e.isComposing) { e.preventDefault(); submit(); } });
  const list = h("div", { class: "nb-stack" }), side = h("div", { class: "bx-col" });
  const submit = async () => {
    const text = st.q.trim();
    if (!text || st.busy) return;
    flushAll();
    st.busy = true; st.err = ""; st.asked = text; drawPane();
    try {
      const a = await api("POST", `/notebook/books/${enc(id)}/ask`, { question: text }, ASK_SECS);
      const c = N.books.get(id);
      if (c && c.data) c.data = { ...c.data, answers: [a, ...arr(c.data.answers).filter((x) => x.id !== a.id)] };
      if (st.q.trim() === text) st.q = "";
    } catch (e) { st.err = httpCode(e) === 503 ? "No model service could answer just now. Your question is still here; try again in a minute." : plainErr(e); }
    finally { st.busy = false; drawPane(); }
  };
  const el = h("div", { class: "nb-ask" }, h("div", { class: "nb-stack" }, h("section", { class: "bx-card", "aria-label": "Ask" }, h("div", { class: "nb-ask-row" }, q, send), privacy()), list), side);
  return { el, draw: (bk, d) => {
    if (q.value !== st.q) q.value = st.q;
    send.disabled = st.busy || !st.q.trim();
    const answers = arr(d.answers), ready = arr(d.sources).filter((s) => s.status === "ready").length, can = ready + arr(d.notes).length > 0;
    repaint(list,
      st.err ? banner(st.err, "bad", btn("Try again", "refresh", submit)) : null,
      st.busy ? h("section", { class: "bx-card nb-answer", "aria-busy": "true" }, h("p", { class: "nb-question" }, st.asked), h("p", { class: "small muted mn-flat" }, h("span", { class: "spinner nb-spin" }), "Reading the matching passages…")) : null,
      answers.map((a) => answerCard(a, id)),
      !answers.length && !st.busy ? card("Answers", "", emptyState("question", can ? "No questions yet" : "Nothing to ask about yet", can ? "Answers cite the exact passage they came from." : "Add a page or a source first.")) : null);
    repaint(side, summaryBox("book", id, obj(bk.summary), can, () => loadBook(id)));
  } };
}
function answerCard(a, bookId) {
  const cites = arr(a.citations), body = markdown(a.answer);
  // Turn each [n] that has a citation into a button. Code keeps its brackets.
  const w = document.createTreeWalker(body, NodeFilter.SHOW_TEXT), texts = [];
  while (w.nextNode()) if (/\[\d+\]/.test(w.currentNode.data) && !w.currentNode.parentNode.closest("code, a")) texts.push(w.currentNode);
  for (const t of texts) t.replaceWith(...t.data.split(/(\[\d+\])/).map((s) => {
    const m = s.match(/^\[(\d+)\]$/), c = m && cites.find((x) => num(x.n) === Number(m[1]));
    return c ? h("button", { class: "nb-cite", title: `${str(c.name)}${c.page ? `, page ${num(c.page)}` : ""}\n\n${cut(str(c.quote), 300)}`, "aria-label": `Open citation ${m[1]}: ${str(c.name)}`, onclick: () => openCite(c, bookId) }, m[1]) : document.createTextNode(s);
  }));
  const del = async () => { await api("DELETE", `/notebook/answers/${enc(a.id)}`, null, 30); loadBook(bookId); };
  return h("section", { class: "bx-card nb-answer", "aria-label": `Answer: ${cut(str(a.question), 80)}`, "data-key": `ans:${a.id}` },
    h("div", { class: "nb-answer-head" }, h("p", { class: "nb-question" }, str(a.question)), iconBtn("Copy answer", "copy", () => copyText(str(a.answer))), iconBtn("Save answer as a page", "note", () => run(saveAnswer(a, bookId))), iconBtn("Delete answer", "trash", () => run(del()))),
    a.grounded === false ? banner("This answer cites nothing in your notebook. Check it before you rely on it.") : null,
    body,
    cites.length ? h("ol", { class: "nb-cites", "aria-label": "Passages cited" }, cites.map((c) => h("li", {}, h("button", { class: "nb-cite-row", title: cut(str(c.quote), 300), onclick: () => openCite(c, bookId) }, h("span", { class: "nb-cite" }, num(c.n)), h("span", { class: "mn-title" }, str(c.name) || "Untitled"), c.page ? h("span", { class: "small muted" }, `page ${num(c.page)}`) : null)))) : null,
    h("p", { class: "small muted mn-flat" }, [str(a.model), num(a.created) ? since(a.created) : ""].filter(Boolean).join(" · ")));
}
async function saveAnswer(a, bookId) {
  const cites = arr(a.citations).map((c) => `${num(c.n)}. ${str(c.name)}${c.page ? `, page ${num(c.page)}` : ""}`);
  const n = await api("POST", "/notebook/notes", { title: cut(str(a.question), 200), body: `${str(a.answer)}${cites.length ? `\n\n## Sources\n\n${cites.join("\n")}` : ""}`, book: bookId }, 30);
  reload(bookId);
  toast(h("span", { class: "mn-toast" }, "Saved as a page", h("button", { class: "linkbtn", onclick: () => openNote(n.id) }, "Open")), "good", 6000);
}
function openCite(c, bookId) {
  if (c.kind === "note") openNote(c.id, { quote: str(c.quote) || " " });
  else show({ name: "source", id: c.id, book: bookId, seq: c.seq, quote: str(c.quote) });
}

// ---------- a source ----------
function sourceScreen(view) {
  const top = h("div", { class: "nb-stack" }), parts = h("div", { class: "nb-parts" }), q = searchBox("Find in this source", "", () => filter());
  const el = h("div", { class: "nb-stack" }, top, parts);
  let s = null, err = null, seen = "";
  const flat = (x) => str(x).toLowerCase().replace(/[^\p{L}\p{N}]+/gu, " ").trim();
  const filter = () => { const t = flat(q.value); let n = 0; parts.querySelectorAll(".nb-part").forEach((p) => { const hit = !t || flat(p.textContent).includes(t); p.classList.toggle("hidden", !hit); n += hit; }); none.classList.toggle("hidden", !t || n > 0); };
  const none = h("p", { class: "small muted hidden" }, "No passage contains that text.");
  const load = async () => {
    try { s = obj(await api("GET", `/notebook/sources/${enc(view.id)}`, null, 60)); err = null; }
    catch (e) { err = httpCode(e) === 404 ? "This source was deleted from the notebook." : plainErr(e); }
    if (N.scr && N.scr.el === el) draw();
  };
  const draw = () => {
    if (!s) { put(top, crumb(bookName(view.book)), err ? failBanner("Couldn't open this source", err, load) : h("div", { class: "bx-card" }, skeleton(8)), err && view.quote && view.quote.trim() ? card("Cited passage", "", secHead("Cited passage"), h("p", { class: "nb-quote" }, view.quote)) : null); return; }
    const list = arr(s.parts);
    repaint(top, h("div", { class: "nb-head-row", "data-key": "head" }, crumb(bookName(s.book || view.book)), h("span", { class: "mn-kind" }, icon(SRC_IC[s.kind] || "file")), h("h3", { class: "nb-title" }, str(s.title) || "Untitled source"), srcStatus(s), h("span", { class: "bx-grow" }),
      isWeb(s.url) ? btn("Open original", "open", () => openLink(s.url), "small", { title: str(s.url) }) : null, iconBtn("Delete source", "trash", () => run(deleteSource(s)))),
      s.status === "failed" ? banner(str(s.error) || "This source could not be read.", "bad", isWeb(s.url) ? btn("Try again", "refresh", () => run(retrySource(s).then(load))) : null) : null,
      s.status === "ready" && str(s.error) ? banner(str(s.error), "warn", isWeb(s.url) ? btn("Try again", "refresh", () => run(retrySource(s).then(load))) : null) : null,
      list.length ? [summaryBox("source", view.id, obj(s.summary), true, load), privacy()] : null);
    const key = `${view.id}:${list.length}:${num(s.chars)}`;
    if (key === seen) return; // keep the reading position and the find box
    seen = key;
    let page = null;
    put(parts, list.length ? h("div", { class: "bx-toolbar" }, q, h("span", { class: "small muted" }, plural(list.length, "passage"))) : null, none, list.map((p) => {
      const mark = p.page && p.page !== page ? h("h4", { class: "nb-page" }, `Page ${num(p.page)}`) : null;
      page = p.page || page;
      return h("div", { class: "nb-part", "data-seq": num(p.seq) }, mark, h("p", {}, str(p.text)));
    }));
    // The cited passage by its number, else the one holding the snippet, else the page.
    const all = [...parts.querySelectorAll(".nb-part")], frag = flat(view.quote).slice(0, 60);
    const hit = view.seq != null ? all.find((x) => x.dataset.seq === String(view.seq)) : (frag && all.find((x) => flat(x.textContent).includes(frag))) || (view.page && all[list.findIndex((p) => p.page === view.page)]);
    if (hit) { hit.classList.add("cited"); hit.tabIndex = -1; requestAnimationFrame(() => { hit.scrollIntoView({ block: "center" }); hit.focus({ preventScroll: true }); }); }
    else if (view.seq != null && list.length) toast("That passage is no longer in this source", "bad");
  };
  return { el, draw, load };
}

// ---------- a note ----------
const SAVE = { saved: ["Saved", "check"], dirty: ["Editing…", "pencil"], saving: ["Saving…", "refresh"], offline: ["Kept on this PC. Will save when the box answers.", "warn"], error: ["Not saved", "warn"], conflict: ["Choose a version", "warn"], gone: ["Deleted elsewhere", "warn"] };
function noteScreen(view) {
  const rail = h("aside", { class: "nb-rail", "aria-label": "Other notes" }), main = h("div", { class: "nb-main" });
  const el = h("div", { class: "nb-note-wrap" }, rail, main);
  const old = view.doc;
  if (old && old.dropped) view.doc = untouched(old) ? newDoc(old.book, old.section) : null; // let go of when this screen was left
  let d = view.doc || null, err = null, ed = null;
  const start = () => { view.doc = d; view.id = d.id; ed = editor(view, d); put(main, ed.el); ed.draw(); drawRail(); if (d.book) loadBook(d.book); };
  const load = async () => {
    if (d && (d.isNew || unsaved(d))) { if (!ed) start(); return; }
    const before = d && d.rev;
    try { const got = await openDoc(d ? d.id : view.id); err = null; if (got !== d) { d = got; ed = null; } }
    catch (e) { if (d && httpCode(e) === 404) { markGone(d); return; } err = httpCode(e) === 404 ? "This note was deleted for good." : plainErr(e); }
    if (N.scr !== scr) return;
    if (d && !ed) start(); else if (d && !err && d.rev !== before) ed.reset(); else if (!d) draw();
  };
  const drawRail = () => {
    if (!d) return;
    const data = d.book ? obj(obj(N.books.get(d.book)).data) : null;
    const secs = data ? arr(data.sections) : [];
    const list = d.book ? arr(data.notes) : [...arr(home().pinned).filter((n) => !n.book), ...arr(home().quick).filter((n) => !n.pinned)];
    const rows = (l) => h("div", { role: "list" }, l.map((n) => noteRow(n, { current: n.id === d.id })));
    repaint(rail, h("div", { class: "nb-rail-head" }, d.book ? dot(bookOf(d.book).color) : icon("note"), h("button", { class: "linkbtn nb-rail-title", onclick: () => (d.book ? openBook(d.book) : goHome()) }, bookName(d.book)), iconBtn("New page here", "plus", () => newNote(d.book, d.section))),
      secs.length ? [rows(list.filter((n) => !secs.some((s) => s.id === n.section))), secs.map((s) => { const l = list.filter((n) => n.section === s.id); return l.length ? [h("h4", { class: "nb-rail-sec" }, str(s.title)), rows(l)] : null; })] : rows(list));
  };
  const draw = () => {
    if (!d) { put(main, crumb(), err ? failBanner("Couldn't open this note", err, load) : h("div", { class: "bx-card" }, skeleton(6))); return; }
    if (!ed) start();
    ed.status(); drawRail();
  };
  const scr = { el, draw, load, docChanged: (x) => { if (x === d && ed) { view.id = d.id; ed.draw(); } }, leave: () => { if (d) { if (untouched(d)) discard(d); else if (dirty(d)) flush(d); } }, focus: () => ed && ed.focus() };
  return scr;
}

const LIST = /^(\s*)([-*+]|(\d+)([.)]))(\s+)(\[[ xX]\]\s+)?/;
function editor(view, d) {
  let mode = settings.get("nbSplit") ? "split" : view.fresh || (!d.body && !view.quote) ? "write" : "read";
  if (view.quote && mode === "write") mode = "read";
  const title = h("input", { class: "nb-note-title", placeholder: "Title", maxlength: "200", "aria-label": "Note title", spellcheck: "true" });
  const ta = h("textarea", { class: "nb-text", placeholder: "Write in Markdown. Start a line with - [ ] for a checklist.", "aria-label": "Note text", spellcheck: "true" });
  const read = h("div", { class: "nb-read" }), bar = h("div", { class: "nb-head-row" }), save = h("span", { class: "nb-save", role: "status" }), alertBox = h("div"), cite = h("div"), meta = h("p", { class: "small muted mn-flat" });
  title.value = d.title; ta.value = d.body;
  let sig = "", stateSig = "";
  let swapping = false;
  const changed = () => { if (swapping) return; d.title = title.value; d.body = ta.value; edited(d); if (mode === "split") later(); };
  let t = null;
  const later = () => { clearTimeout(t); t = setTimeout(drawRead, 150); };
  title.addEventListener("input", changed); ta.addEventListener("input", changed);
  title.addEventListener("keydown", (e) => { if (e.key === "Enter" && !e.isComposing) { e.preventDefault(); if (mode === "read") setMode("write"); ta.focus(); } });
  const insert = (text) => { if (!document.execCommand("insertText", false, text)) { ta.setRangeText(text, ta.selectionStart, ta.selectionEnd, "end"); changed(); } };
  ta.addEventListener("keydown", (e) => {
    if (e.key !== "Enter" || e.shiftKey || e.ctrlKey || e.altKey || e.isComposing || ta.selectionStart !== ta.selectionEnd) return;
    const at = ta.selectionStart, from = ta.value.lastIndexOf("\n", at - 1) + 1, line = ta.value.slice(from, at), m = line.match(LIST);
    if (!m) return;
    e.preventDefault();
    if (line.length === m[0].length) { ta.setSelectionRange(from, at); insert("\n"); return; } // an empty item ends the list
    insert(`\n${m[1]}${m[3] ? `${Number(m[3]) + 1}${m[4]}` : m[2]}${m[5]}${m[6] ? "[ ] " : ""}`);
  });
  /** Turn the selected lines into checklist items, or back into plain lines. */
  const checklist = () => {
    if (mode === "read") setMode("write");
    ta.focus();
    const from = ta.value.lastIndexOf("\n", ta.selectionStart - 1) + 1;
    let to = ta.value.indexOf("\n", ta.selectionEnd); if (to < 0) to = ta.value.length;
    const lines = ta.value.slice(from, to).split("\n"), box = /^(\s*)[-*+]\s+\[[ xX]\]\s?/;
    const all = lines.every((l) => box.test(l) || (!l.trim() && lines.length > 1));
    const next = lines.map((l) => (all ? l.replace(box, "$1") : !l.trim() && lines.length > 1 ? l : box.test(l) ? l : l.replace(/^(\s*)([-*+]\s+)?/, "$1- [ ] "))).join("\n");
    ta.setSelectionRange(from, to); insert(next || "");
    if (!next && from !== to) { ta.setRangeText("", from, to, "end"); changed(); }
  };
  const toggle = (line) => {
    const lines = d.body.split("\n");
    lines[line] = lines[line].replace(/\[([ xX])\]/, (_, c) => (c === " " ? "[x]" : "[ ]"));
    d.body = lines.join("\n");
    const top = ta.scrollTop; ta.value = d.body; ta.scrollTop = top;
    edited(d); drawRead();
    const b = read.querySelector(`.nb-check[data-line="${line}"]`); if (b) b.focus({ preventScroll: true });
  };
  const drawRead = () => {
    if (mode === "write") return;
    const locked = d.state === "conflict" || d.state === "gone";
    put(read, d.body.trim() ? markdown(d.body, locked ? null : toggle) : h("p", { class: "small muted" }, "Nothing written yet."));
    if (view.quote) markQuote();
  };
  const plain = (s) => str(s).toLowerCase().replace(/\[[ x]\]/g, " ").replace(/\]\(https?:[^)]*\)/g, " ").replace(/[^\p{L}\p{N}]+/gu, " ").trim();
  let scrolled = false;
  const markQuote = () => {
    const want = plain(view.quote), hits = want ? [...read.querySelectorAll("p, li, h3, h4, h5, h6, td, pre")].filter((x) => { const s = plain(x.textContent); return s.length > 2 && (want.includes(s) || s.includes(want.slice(0, 200))); }) : [];
    hits.forEach((x) => x.classList.add("nb-cited"));
    put(cite, h("div", { class: "nb-callout" }, icon("lens"), h("div", { class: "bx-grow" }, h("b", {}, hits.length ? "Cited passage, highlighted below" : "Cited passage. The note has changed since, so it is not marked below."), hits.length ? null : h("p", { class: "nb-quote" }, view.quote)), iconBtn("Hide the cited passage", "x", () => { view.quote = null; put(cite); drawRead(); })));
    if (hits[0] && !scrolled) { scrolled = true; requestAnimationFrame(() => hits[0].scrollIntoView({ block: "center" })); }
  };
  const el = h("div", { class: "nb-editor" });
  const setMode = (m) => { mode = m; settings.set("nbSplit", m === "split"); el.dataset.mode = m; seg.draw(); drawRead(); };
  const seg = segCtl(() => [["write", "Write"], ["read", "Read"], ["split", "Both"]], () => mode, setMode, "How to show this note");
  const more = (e) => contextMenu(e, [
    { label: "Move to…", icon: "folder", run: () => moveNote({ id: d.id, book: d.book, section: d.section }) },
    { label: "Copy as Markdown", icon: "copy", run: () => copyText(`${d.title.trim() ? `# ${d.title.trim()}\n\n` : ""}${d.body}`) },
    { label: "Save now", icon: "check", hint: "Ctrl+S", run: () => flush(d) }, "-",
    { label: "Move to trash", icon: "trash", danger: true, run: () => run(remove()) },
  ]);
  const remove = () => toTrash(d.id, docName(d), d.book);
  const pinIt = async () => { await change(d, { pinned: !d.pinned }); draw(); reload(d.book); };
  const status = () => {
    const s = d.state === "saved" && d.isNew ? ["New note", "note"] : SAVE[d.state] || SAVE.saved;
    save.className = `nb-save ${["offline", "error", "conflict", "gone"].includes(d.state) ? "warn" : ""}`;
    save.title = d.err || "";
    if (save.textContent !== s[0]) put(save, icon(s[1]), s[0]);
    const key = `${d.state}|${d.err}|${d.theirs ? d.theirs.rev : ""}|${d.deleted}`;
    if (key === stateSig) return;
    stateSig = key;
    put(alertBox, d.state === "conflict" ? conflictCard(d, reset, hold) : d.state === "gone" ? goneCard(d, reset)
      : d.state === "error" ? banner(`The box refused this text: ${d.err}. It is kept on this PC${refused(d) ? " and will be sent again once you change it" : ""}.`, "bad", refused(d) ? null : btn("Try again", "refresh", () => flush(d)))
      : d.deleted ? banner("This note is in the trash.", "warn", btn("Restore", "refresh", () => run(change(d, { restore: true }).then(() => reload(d.book))))) : null);
    drawRead();
  };
  /**
   * Show text that was replaced from outside. Typing always updates d first, so a
   * difference means exactly that. A word still being composed (IME) is ended
   * before, or its next keystroke would put the old text back.
   */
  const sync = () => {
    const name = d.title.replace(/\n/g, "");
    if (title.value === name && ta.value === d.body) return;
    const at = [title, ta].find((x) => x === document.activeElement), top = ta.scrollTop;
    swapping = true;
    if (at) at.blur();
    if (title.value !== name) title.value = name;
    if (ta.value !== d.body) ta.value = d.body;
    if (at) at.focus({ preventScroll: true });
    ta.scrollTop = top;
    swapping = false;
    drawRead();
  };
  const hold = (on) => { title.readOnly = ta.readOnly = on; }; // no typing into a text that is about to be replaced
  const draw = () => {
    sync();
    const s = `${d.id}|${d.pinned}|${d.book}|${d.section}|${bookName(d.book)}`;
    if (s !== sig) {
      sig = s;
      const had = bar.contains(document.activeElement) ? [...bar.querySelectorAll("button")].indexOf(document.activeElement) : -1;
      put(bar, crumb(), h("span", { class: "nb-where small muted" }, d.book ? dot(bookOf(d.book).color) : null, bookName(d.book)), save, h("span", { class: "bx-grow" }), seg,
        iconBtn("Checklist", "todo", checklist, "Ctrl+Shift+9"), iconBtn(d.pinned ? "Unpin" : "Pin", "pin", () => run(pinIt()), "", d.pinned ? "nb-on" : ""), iconBtn("More for this note", "more", more));
      if (had >= 0) { const b = bar.querySelectorAll("button")[had]; if (b) b.focus(); }
    }
    put(meta, d.updated ? `Edited ${since(d.updated)}` : "", d.created ? `, created ${new Date(d.created * 1000).toLocaleDateString()}` : "");
    status();
  };
  /** The text changed under the editor (another version was taken). */
  const reset = () => { stateSig = ""; draw(); drawRead(); };
  el.addEventListener("keydown", (e) => {
    const k = e.key.toLowerCase();
    if (e.ctrlKey && !e.shiftKey && k === "s") { e.preventDefault(); flush(d); }
    else if (e.ctrlKey && !e.shiftKey && k === "e") { e.preventDefault(); setMode(mode === "read" ? "write" : "read"); (mode === "read" ? seg.querySelector(".active") : ta).focus(); }
    else if (e.ctrlKey && e.shiftKey && e.code === "Digit9") { e.preventDefault(); checklist(); }
  });
  el.dataset.mode = mode;
  put(el, bar, alertBox, cite, title, h("div", { class: "nb-panes" }, ta, read), meta);
  drawRead();
  return { el, draw, status, reset, focus: () => { if (view.fresh) { view.fresh = false; ta.focus(); } } };
}
/** Both versions side by side. Nothing is overwritten until one is picked. */
function conflictCard(d, done, hold) {
  const t = d.theirs, names = t.title.trim() !== d.title.trim();
  const full = (label, title, body) => modal(label, h("div", { class: "nb-full" }, title ? h("h3", {}, title) : null, h("pre", { tabindex: "0" }, body || "(empty)")), [{ label: "Close", kind: "primary", result: null }], { wide: true });
  const side = (label, title, body, kids) => h("div", { class: "nb-ver" }, h("h4", {}, label), names ? h("b", {}, title.trim() || "No title") : null, h("pre", { tabindex: "0", "aria-label": label }, body || "(empty)"),
    h("span", { class: "mn-acts" }, kids, btn("Read in full", "lens", () => full(label, title, body), "ghost small")));
  const act = (fn) => async (e) => { const all = e.currentTarget.closest(".nb-conflict").querySelectorAll("button"); all.forEach((b) => (b.disabled = true)); hold(true); try { await fn(); } catch (er) { toast(plainErr(er), "bad"); all.forEach((b) => (b.disabled = false)); } hold(false); done(); };
  return h("section", { class: "bx-card nb-conflict", role: "alert", "aria-label": "Two versions of this note" },
    h("b", {}, t.deleted ? "This note was moved to the trash on another device while you were writing" : "This note was changed on another device while you were writing"),
    h("p", { class: "small muted mn-flat" }, "Saving is paused. Your text is kept on this PC until you choose."),
    h("div", { class: "nb-vers" },
      side("Your version", d.title, d.body, btn("Keep mine", "check", act(() => keepMine(d)), "primary small")),
      side(t.deleted ? "The version in the trash" : `The other version${num(t.updated) ? `, ${since(t.updated)}` : ""}`, t.title, t.body, btn("Keep the other", "check", act(async () => {
        const mine = keepTheirs(d);
        undoToast("Kept the other version", () => { d.title = mine.title; d.body = mine.body; edited(d); done(); });
      })))),
    h("div", {}, btn("Keep both (mine becomes a copy)", "copy", act(async () => { await keepBoth(d); toast("Your version was saved as a separate note", "good"); }))));
}
const goneCard = (d, done) => banner("This note was deleted for good on another device. Your text is still here.", "bad", h("span", { class: "mn-acts" },
  btn("Save it again", "check", () => run(keepMine(d).then(done))), btn("Discard my text", "trash", async () => { if (await confirmBox("Discard this text?", "It exists only on this PC.", "Discard")) { discard(d); goBack(); reload(); } }, "ghost small")));

// ---------- trash ----------
function trashScreen() {
  const el = h("div", { class: "nb-stack" });
  let data = null, err = null;
  const load = async () => { try { data = obj(await api("GET", "/notebook/trash", null, 30)); err = null; } catch (e) { err = plainErr(e); } if (N.scr && N.scr.el === el) draw(); };
  const restore = async (n) => { await api("PATCH", `/notebook/notes/${enc(n.id)}`, { restore: true }, 30); release(n.id); toast(`Restored "${cut(nameOf(n), 40)}"`, "good"); load(); reload(n.book); };
  const forever = async (n) => { if (!(await confirmBox(`Delete "${cut(nameOf(n), 60)}" for good?`, "This can't be undone.", "Delete for good"))) return; await api("DELETE", `/notebook/notes/${enc(n.id)}?forever=true`, null, 30); release(n.id); load(); loadNotebook(); };
  const peek = async (n) => { const x = await api("GET", `/notebook/notes/${enc(n.id)}`, null, 30); if ((await modal(nameOf(n), markdown(x.body), [{ label: "Close", result: null }, { label: "Restore", kind: "primary", result: true }], { wide: true }))) await restore(n); };
  const draw = () => {
    const list = arr(obj(data).notes);
    repaint(el, h("div", { class: "nb-head-row", "data-key": "head" }, crumb("Notebook"), h("h3", { class: "nb-title" }, "Trash")),
      err ? failBanner("Couldn't load the trash", err, load) : null,
      data ? card("Trash", "", h("p", { class: "small muted mn-flat" }, `Notes stay here for ${num(data.days) || 30} days, then they are deleted for good.`), list.length ? h("div", { role: "list" }, list.map((n) => h("div", { class: "mn-row", role: "listitem", "data-key": `tr:${n.id}` },
        h("button", { class: "mn-row-main", "data-nav": "", onclick: () => run(peek(n)) }, h("span", { class: "mn-row-text" }, h("span", { class: "mn-title" }, nameOf(n)), h("span", { class: "mn-sub" }, str(n.preview) || "No other text")), h("span", { class: "mn-when", title: `Deleted ${fullDate(n.deleted)}` }, age(n.deleted))),
        h("span", { class: "mn-acts" }, btn("Restore", "refresh", () => run(restore(n))), iconBtn(`Delete ${nameOf(n)} for good`, "trash", () => run(forever(n))))))) : emptyState("trash", "The trash is empty"))
        : err ? null : h("div", { class: "bx-card" }, skeleton(4)));
  };
  return { el, draw, load };
}

// ---------- the way in from the rest of Mission ----------
export function notebookCard() {
  const recent = [...new Map([...arr(home().pinned), ...arr(home().recent)].map((n) => [n.id, n])).values()].slice(0, 4), wait = pending().filter((d) => !["saving", "dirty"].includes(d.state)).length;
  return card("Notebook", "nb-home-card", h("div", { class: "bx-sec-head" }, h("h3", {}, "Notebook"), h("button", { class: "linkbtn small bx-sec-link", onclick: () => { openMission("notebook"); goHome(); } }, "Open Notebook")),
    wait ? banner(`${plural(wait, "note")} not saved to the box yet`, "warn", h("button", { class: "linkbtn small", onclick: () => { openMission("notebook"); goHome(); } }, "Show")) : null,
    N.home ? (recent.length ? noteList(recent, { where: true }) : h("p", { class: "small muted mn-flat" }, "Nothing written yet.")) : N.homeErr ? h("p", { class: "small muted mn-flat" }, `Couldn't load your notes: ${N.homeErr}`) : skeleton(2),
    h("div", { "data-key": "nb-new" }, btn("New quick note", "plus", () => newNote(), "small", { title: "New quick note (Alt+N)" })));
}
export function trackNotebooks(trackId) {
  const list = books().filter((b) => b.track === trackId);
  return h("div", { class: "mn-paths" }, h("h4", {}, "Notebooks"), list.map((b) => h("div", { class: "mn-path nb-track-book" }, dot(b.color), h("button", { class: "linkbtn small", onclick: () => openBook(b.id) }, str(b.title) || "Untitled notebook"), h("span", { class: "small muted" }, `${plural(num(b.notes), "page")}, ${plural(num(b.sources), "source")}`))),
    h("div", {}, btn("New notebook for this track", "plus", () => newBook(trackId), "ghost small")));
}

provideCommands(() => [
  { group: "Notebook", title: "New quick note", keywords: "write jot memo notebook", hint: "Alt+N", icon: "plus", run: () => newNote() },
  { group: "Notebook", title: "New notebook", keywords: "create book", icon: "book", run: () => newBook() },
  { group: "Notebook", title: "Notebook: trash", keywords: "deleted notes restore", icon: "trash", run: () => show({ name: "trash" }) },
  ...books().flatMap((b) => [
    { group: "Notebooks", title: `Open ${str(b.title)}`, hint: plural(num(b.notes), "page"), keywords: "notebook", icon: "book", run: () => openBook(b.id) },
    { group: "Notebooks", title: `Ask ${str(b.title)}`, keywords: "notebook question answer", icon: "question", run: () => openBook(b.id, "ask") },
  ]),
  ...[...new Map([...arr(home().pinned), ...arr(home().recent)].map((n) => [n.id, n])).values()].map((n) => ({ group: "Notes", title: nameOf(n), hint: bookName(n.book), keywords: "note page", icon: "note", run: () => openNote(n.id) })),
]);
