// Helm for Windows: Mission, the command centre for R&D tracks, opportunities,
// jobs and the links between them. helmd serves it from /mission/*: a small
// summary polled every minute for the nav badge, today's plan (what to do, what
// to decide, what agents are doing), the full payload (tracks, held rows,
// opportunities, career, papers) and the connection graph, each fetched when a
// tab needs it. Box health lives in the Box view, not here.
// Every server string goes into the DOM as a text node (h() / textContent);
// nothing here builds HTML from strings, and only http(s) links are opened.

import {
  api, h, icon, enc, toast, fail, loop, app, on, emit, registerView, provideCommands,
  ago, since, tilde, contextMenu, withMenu, copyText, put, invoke, settings, openModals, modal,
} from "./core.js";
import { newSession } from "./sidebar.js";
import { openChat } from "./chat.js";
import { store, refreshSessions } from "./sessions.js";
import { buildNotebook, goBack, goHome, loadNotebook, newNote, notebookCard, openNote, openSourceById, refreshNotebook, startNotebook, trackNotebooks } from "./notebook.js";
import { chatLive, chatText, countsToday, dayHead, decisionLabel, findRow, groupMoved, hitRoute, loadText, longDate, paceText, rowsOf, whoText } from "./mission-plan.js";
import { missionSearch } from "./mission-search.js";

const TABS = [["overview", "Today", "target"], ["rd", "R&D", "folder"], ["opps", "Opportunities", "inbox"], ["jobs", "Jobs", "helpers"], ["notebook", "Notebook", "note"], ["graph", "Graph", "graph"]];
const CAREER = "/root/application-career";
const SUMMARY_MS = 60_000, POLL_MS = 4_000, REFRESH_MAX_MS = 90_000, PAGE = 200;
const SRC = { opps500: "Applications", checklist: "Checklist", grants: "Grants", jobs: "Job matches", campaign: "Job campaign" };
const STAGE = { needs: "Waiting on you", todo: "To do", drafted: "Drafted", overdue: "Overdue", submitted: "Submitted", closed: "Closed" };
const OUTCOME = { won: ["Won", "ok"], progress: ["In progress", "warn"], lost: ["Not selected", ""] };
const KIND_IC = { opps500: "inbox", checklist: "todo", grants: "inbox", jobs: "helpers", campaign: "send", task: "check", work: "question", ladder: "arrowup", milestone: "target" };
const KIND_LABEL = { opps500: "Application", checklist: "Checklist", grants: "Grant", jobs: "Job", campaign: "Job campaign", task: "To-do", work: "Decision", ladder: "Career ladder", milestone: "Milestone" };
const PRIO = [["high", "High"], ["medium", "Medium"], ["low", "Low"]];
// Track status: label, chip style, icon. Never shown by colour alone.
const STATUS = {
  waiting: ["Waiting on you", "warn", "clock"], drifting: ["Drifting", "bad", "warn"], moving: ["Moving", "ok", "pulse"],
  steady: ["Steady", "", "check"], quiet: ["Quiet", "", "moon"], paused: ["Paused", "", "stop"], done: ["Done", "", "check"],
};
const VERDICT = [
  ["checking", "Still being checked", "Waiting for the web check that every item gets before it reaches your list."],
  ["hold", "On hold", "Could not be confirmed, or worth doing but not yet."],
  ["stale", "Out of date", "The date has passed or nothing has happened for a long time."],
  ["duplicate", "Duplicates", "Already covered by another item."],
  ["drop", "Ruled out", "Closed, not open to you, or not worth the effort."],
];

// ---------- state ----------
/** A payload fetched on demand. The old copy stays on screen while a new one loads. */
function resource(path, sig = null) {
  const r = { data: null, err: null, dirty: false, p: null };
  r.load = (force = false) => {
    if (force) r.dirty = true;
    if (r.p) return r.p;
    if (r.data && !r.dirty) return Promise.resolve(r.data);
    const hadErr = r.err;
    let same = false;
    r.dirty = false; r.err = null;
    r.p = api("GET", path, null, 45).then((d) => { const n = obj(d); same = !!sig && !!r.data && !hadErr && sig(n) === sig(r.data); if (!same) r.data = n; }, (e) => { r.err = errText(e); })
      .then(() => {
        r.p = null;
        if (r.err) r.dirty = true;
        else if (r.dirty) return r.load();
        if (!same) render(); // with `sig`, a payload that says the same thing leaves the screen alone
        return r.data;
      });
    return r.p;
  };
  return r;
}
const planSig = (p) => JSON.stringify({ ...p, age: 0 });
const M = { sum: null, sumAt: 0, sumErr: null, seq: 0, cut: 0, plan: resource("/mission/plan", planSig), full: resource("/mission"), graph: resource("/mission/graph"), refreshing: false };
const ui = { root: null, tabs: null, body: null, fresh: null, find: null, tab: "overview", visible: false, panes: new Map(), stopTick: null };
const trackF = { q: "", status: "all", sort: "recent" };
const newOppF = () => ({ stage: "open", src: "all", group: "all", q: "", sort: "deadline", dropped: false, max: PAGE });
const oppF = { opportunity: newOppF(), job: newOppF() };
const expanded = new Set(); // keys of the open rows
// Today: which folds are open, rows on their way out (id -> row), hand-offs in flight, and the answer boxes being typed in.
const today = { later: false, decisions: false, days: false };
const leaving = new Map(), starting = new Set(), answers = new Map();
const DECISIONS_SHOWN = 6, DAYS_SHOWN = 5;
let pollStop = null;

// ---------- small helpers ----------
const errText = (e) => String(e && e.message ? e.message : e);
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const arr = (x) => (Array.isArray(x) ? x.filter((v) => v != null) : []);
const obj = (x) => (x && typeof x === "object" && !Array.isArray(x) ? x : {});
const num = (x) => (Number.isFinite(Number(x)) ? Number(x) : 0);
const str = (x) => (x == null ? "" : String(x));
const plural = (n, one, many = `${one}s`) => `${nfmt(n)} ${num(n) === 1 ? one : many}`;
const pad2 = (n) => String(n).padStart(2, "0");
const localToday = () => { const d = new Date(); return `${d.getFullYear()}-${pad2(d.getMonth() + 1)}-${pad2(d.getDate())}`; };
const full = () => obj(M.full.data);
const career = (k) => ({ ...obj(obj(obj(M.sum).career)[k]), ...obj(obj(full().career)[k]) });
const isWeb = (u) => /^https?:\/\//i.test(str(u));
const hostOf = (u) => { try { return new URL(u).hostname.replace(/^www\./, ""); } catch { return str(u); } };
const cut = (s, n) => (str(s).length > n ? `${str(s).slice(0, n - 1)}…` : str(s));
const daysLeft = (iso) => {
  if (!iso || !/^\d{4}-\d{2}-\d{2}/.test(iso)) return null;
  const n = Math.round((Date.parse(`${iso.slice(0, 10)}T00:00:00Z`) - Date.parse(`${localToday()}T00:00:00Z`)) / 86_400_000);
  return Number.isFinite(n) ? n : null;
};
/** Compact age for row columns: "16m", "5d", "3w", "4mo" (core ago() switches to a full date after a week). */
const age = (ts) => {
  if (!num(ts)) return "–";
  const d = (Date.now() / 1000 - ts) / 86400;
  return d < 7 ? ago(ts) : d < 60 ? `${Math.floor(d / 7)}w` : d < 730 ? `${Math.floor(d / 30)}mo` : `${Math.floor(d / 365)}y`;
};
const fullDate = (ts) => (num(ts) ? new Date(ts * 1000).toLocaleString() : "");
const nfmt = (n) => (n == null || !Number.isFinite(Number(n)) ? "–" : Number(n).toLocaleString());
const effortText = (m) => (num(m) <= 0 ? "" : m < 60 ? `${Math.round(m)} min` : `${Math.round((m / 60) * 10) / 10} h`);
const chip = (text, cls = "", title = null, ic = null) => h("span", { class: `bx-chip ${cls}`, title }, ic ? icon(ic) : null, text);
const statusChip = (s, title = null) => { const [label, cls, ic] = STATUS[s] || [str(s) || "Unknown", "", "dot"]; return chip(label, `${cls} mn-status`, title, ic); };
const banner = (text, kind = "warn", action = null) => h("div", { class: `bx-banner ${kind}`, role: kind === "bad" ? "alert" : null }, icon("warn"), h("span", { class: "bx-grow" }, text), action);
const secHead = (title, trail = null, extra = null) => h("div", { class: "bx-sec-head" }, h("h3", {}, title), extra, trail != null ? h("span", { class: "bx-sec-trail" }, trail) : null);
const card = (label, cls, ...kids) => h("section", { class: `bx-card ${cls}`, "aria-label": label }, kids);
const skeleton = (n) => h("div", { class: "mn-skel", "aria-busy": "true", "aria-label": "Loading" }, Array.from({ length: n }, () => h("div", { class: "bx-skel-row" })));
const emptyState = (ic, title, sub = "") => h("div", { class: "empty mn-empty" }, h("span", { class: "empty-ic" }, icon(ic)), h("b", {}, title), sub ? h("span", { class: "small" }, sub) : null);
const btn = (label, ic, run, cls = "small", attrs = {}) => h("button", { class: `btn ${cls}`, onclick: run, ...attrs }, ic ? icon(ic) : null, label);
const iconBtn = (label, ic, run, hint = "", cls = "") => h("button", { class: `btn ghost small mn-icon-btn ${cls}`, title: hint ? `${label} (${hint})` : label, "aria-label": label, onclick: run }, icon(ic));
const facts = (rows) => h("dl", { class: "bx-facts" }, rows.filter((r) => r[1]).flatMap(([k, v]) => [h("dt", {}, k), h("dd", {}, v)]));
const webLink = (url, label = hostOf(url)) => h("button", { class: "linkbtn small mn-src", title: url, onclick: () => openLink(url) }, icon("open"), label);
function searchBox(placeholder, value, oninput) {
  const i = h("input", { type: "search", class: "bx-search", placeholder, spellcheck: "false", value, "aria-label": placeholder });
  i.addEventListener("input", () => oninput(i.value));
  return i;
}
/** Segmented control whose labels can change (counts); draw() re-renders. */
function segCtl(items, get, set, label) {
  const el = h("div", { class: "tabs bx-seg mn-seg", role: "radiogroup", "aria-label": label });
  const pick = (id) => { set(id); el.draw(); const b = el.querySelector(".active"); if (b) b.focus(); };
  el.draw = () => {
    const had = el.contains(document.activeElement);
    put(el, items().map(([id, text]) => h("button", {
      class: `tab${get() === id ? " active" : ""}`, role: "radio", "aria-checked": String(get() === id), tabindex: get() === id ? "0" : "-1",
      onclick: () => pick(id),
    }, text)));
    const cur = el.querySelector(".active") || el.firstChild;
    if (cur) { cur.tabIndex = 0; if (had) cur.focus(); }
  };
  el.addEventListener("keydown", (e) => {
    const step = { ArrowRight: 1, ArrowLeft: -1 }[e.key];
    if (!step || e.altKey) return; // Alt+Left is Back
    e.preventDefault();
    const ids = items().map((x) => x[0]);
    pick(ids[(ids.indexOf(get()) + step + ids.length) % ids.length]);
  });
  el.draw();
  return el;
}
function toggleCtl(label, get, set) {
  const cb = h("input", { type: "checkbox", checked: !!get(), onchange: () => set(cb.checked) });
  return h("label", { class: "bx-toggle" }, cb, label);
}
/** A select whose options can change; draw() refills it and keeps the choice. */
function selectCtl(items, get, set, label) {
  const el = h("select", { class: "mn-select", "aria-label": label, onchange: () => set(el.value) });
  el.draw = () => {
    const opts = items();
    const sig = JSON.stringify(opts);
    if (el.dataset.sig !== sig) { el.dataset.sig = sig; put(el, opts.map(([id, text]) => h("option", { value: id }, text))); }
    el.value = opts.some((o) => o[0] === get()) ? get() : opts[0][0];
  };
  el.draw();
  return el;
}
function dueText(iso) {
  const n = daysLeft(iso);
  return n == null ? "" : n < 0 ? `${-n}d overdue` : n === 0 ? "today" : n === 1 ? "tomorrow" : `${n}d left`;
}
function dueChip(iso, note = "") {
  const n = daysLeft(iso);
  if (n == null) return note ? chip(cut(note, 18), "", note) : null;
  return chip(dueText(iso), n < 0 ? "bad" : n <= 7 ? "warn" : "", `${iso}${note ? ` · ${note}` : ""}`);
}
const CATS = ["Research", "Publications", "Ventures"];
const catOf = (p) => str(p.category || p.theme) || "Other";
const catOrder = () => [...new Set([...arr(full().theme_order), ...CATS, ...arr(full().projects).map(catOf)])];
// Colour follows the category everywhere: categories first, then the two other graph node types.
const themeVar = (t) => { if (t === "Applications") return "var(--mc-3)"; if (t === "Notes") return "var(--mc-7)"; const i = [...CATS, ...catOrder().filter((c) => !CATS.includes(c))].indexOf(t); return `var(--mc-${i < 0 ? 7 : i < 3 ? i : Math.min(i + 1, 7)})`; };

/** Up/Down/Home/End move focus through [data-nav] rows; ArrowDown from a search box enters the list. */
function arrowNav(container) {
  container.addEventListener("keydown", (e) => {
    if (!["ArrowDown", "ArrowUp", "Home", "End"].includes(e.key) || e.defaultPrevented || e.altKey || e.ctrlKey) return;
    const t = e.target;
    const items = [...container.querySelectorAll("[data-nav]")].filter((x) => x.offsetParent);
    if (!items.length) return;
    if (t.matches("input, select, textarea")) {
      if (e.key === "ArrowDown" && t.type === "search") { e.preventDefault(); items[0].focus(); }
      return;
    }
    const row = t.closest("[data-key]");
    const cur = t.closest("[data-nav]") || (row && row.querySelector("[data-nav]"));
    if (!cur) return;
    const i = items.indexOf(cur);
    const j = e.key === "Home" ? 0 : e.key === "End" ? items.length - 1 : i + (e.key === "ArrowDown" ? 1 : -1);
    if (j < 0) { const s = container.querySelector("input[type=search]"); if (s) { e.preventDefault(); s.focus(); } return; }
    if (items[j]) { e.preventDefault(); items[j].focus(); items[j].scrollIntoView({ block: "nearest" }); }
  });
}
/** Replace el's content and keep keyboard focus: same control, else the row that took its place. */
const FOCUSABLE = "button, input, select, textarea";
function repaint(el, ...kids) {
  const a = document.activeElement;
  const row = a && a !== el && el.contains(a) ? a.closest("[data-key]") : null;
  const key = row && row.dataset.key;
  const at = row ? [...row.querySelectorAll(FOCUSABLE)].indexOf(a) : -1;
  const pos = row ? [...el.querySelectorAll("[data-key]")].indexOf(row) : -1;
  put(el, ...kids);
  if (!row) return;
  const rows = [...el.querySelectorAll("[data-key]")];
  const same = rows.find((r) => r.dataset.key === key);
  const next = same || rows[Math.min(pos, rows.length - 1)];
  if (!next) return;
  const c = next.querySelectorAll(FOCUSABLE);
  const t = (same && c[at]) || c[0];
  if (t) t.focus({ preventScroll: true });
}

/** The shape every list row shares: a main button that expands, action buttons, a menu, letter shortcuts. */
function listRow({ key, cls = "", style = null, main, acts = [], detail, menu, keys = {}, label = null, needsFull = false, extra = null }) {
  const open = !!detail && expanded.has(key);
  const toggle = () => { if (expanded.has(key)) expanded.delete(key); else { expanded.add(key); if (needsFull) M.full.load(); } render(); };
  const row = h("div", {
    class: `mn-row ${cls}${open ? " open" : ""}`, role: "listitem", "data-key": key, style,
    onkeydown: (e) => {
      if (e.ctrlKey || e.altKey || e.metaKey || !e.target.matches("[data-nav]")) return;
      const run = keys[e.key.toLowerCase()];
      if (run) { e.preventDefault(); run(row); }
    },
  },
  h("button", { class: "mn-row-main", "data-nav": "", "aria-label": label, "aria-expanded": detail ? String(open) : null, onclick: detail ? toggle : main.run },
    main.kids, detail ? h("span", { class: "mn-chev" }, icon(open ? "down" : "chevron")) : null),
  acts.some(Boolean) ? h("div", { class: "mn-acts" }, acts) : null,
  extra,
  open ? h("div", { class: "mn-detail" }, detail()) : null);
  if (menu) withMenu(row, menu);
  return row;
}
const rowText = (title, ...subs) => h("span", { class: "mn-row-text" }, h("span", { class: "mn-title" }, title), subs.filter(Boolean).map((s) => (s.nodeType ? s : h("span", { class: "mn-sub" }, s))));

/** A number with its label. With `run` it is a button that opens the matching list. */
function stat(value, label, run = null, tone = "") {
  return h(run ? "button" : "div", { class: `mn-stat ${tone}`, onclick: run }, h("b", {}, typeof value === "string" ? value : nfmt(value)), h("span", {}, label));
}
function goalBar(value, goal, label) {
  const g = num(goal), pct = g ? Math.min(100, (num(value) / g) * 100) : 0;
  return h("div", { class: "mn-goalbox" },
    h("div", { class: "mn-funnel-head" }, h("b", {}, g ? `${nfmt(num(value))} of ${nfmt(g)}` : nfmt(num(value))), h("span", { class: "small muted" }, g ? `${label} · ${pct < 10 ? +pct.toFixed(1) : Math.round(pct)}%` : label)),
    g ? h("div", { class: "mn-goal", role: "progressbar", "aria-valuemin": "0", "aria-valuemax": g, "aria-valuenow": num(value), "aria-label": label }, h("i", { style: { width: `${pct}%` } })) : null);
}
const weeks12 = (w) => { const a = arr(w).slice(-12).map(num); return [...new Array(12 - a.length).fill(0), ...a]; };
const weekName = (i) => (i === 11 ? "this week" : i === 10 ? "last week" : `${11 - i} weeks ago`);
/** Twelve weekly columns, oldest first. One series, so no legend; the peak and this week carry a number. */
function weekChart(weeks, unit) {
  const w = weeks12(weeks), max = Math.max(...w, 1), peak = w.lastIndexOf(Math.max(...w));
  const total = w.reduce((a, b) => a + b, 0);
  return h("figure", { class: "mn-weeks" },
    h("div", { class: "mn-weeks-plot", role: "img", "aria-label": `${unit} per week, oldest first: ${w.join(", ")}` },
      w.map((n, i) => h("span", { class: "mn-wk", "data-tip": `${nfmt(n)} · ${weekName(i)}` },
        n && (i === peak || i === 11) ? h("em", {}, nfmt(n)) : null, h("i", { class: n ? "" : "zero", style: { height: n ? `${Math.max(3, (n / max) * 72)}px` : "2px" } })))),
    h("figcaption", {}, h("span", {}, "12 weeks ago"), h("span", {}, `${plural(total, "submission")} in 12 weeks`), h("span", {}, "this week")));
}
const spark = (weeks) => {
  const w = weeks12(weeks), max = Math.max(...w, 1);
  return h("span", { class: "mn-spark", role: "img", title: `Activity per week, oldest first: ${w.join(", ")}`, "aria-label": `Activity per week, oldest first: ${w.join(", ")}` },
    w.map((n) => h("i", { class: n ? "" : "zero", style: { height: n ? `${Math.max(3, Math.round((n / max) * 20))}px` : "2px" } })));
};

// ---------- integration with the rest of Helm ----------
export async function openFolderInFiles(path) {
  if (!path) return;
  window.helmShowView("files");
  const { openFolder } = await import("./files.js");
  openFolder(path);
}
export function newChatHere(path) { if (path) newSession({ cwd: path }); }
/** Open a web link in the default browser (Rust open_url); copy it when that fails. Anything but http(s) is refused. */
export async function openLink(url) {
  if (!url) return;
  if (!isWeb(url)) { toast("That is not a web link", "bad"); return; }
  try { await invoke("open_url", { url }); }
  catch (e) { navigator.clipboard.writeText(url).then(() => toast("Couldn't open the browser; link copied", "bad"), () => fail(e)); }
}
const pathMenu = (path) => (path ? [
  { label: "New chat here", icon: "plus", run: () => newChatHere(path) },
  { label: "Open folder", icon: "folder", hint: "O", run: () => openFolderInFiles(path) },
  { label: "Copy path", icon: "copy", run: () => copyText(path, "Path copied") },
] : []);
function goList(area, f) {
  Object.assign(oppF[area], newOppF(), f);
  openMission(area === "job" ? "jobs" : "opps");
  const p = ui.panes.get(ui.tab);
  if (p && p.sync) p.sync(true);
}
function goTracks(f) {
  Object.assign(trackF, { q: "", status: "all" }, f);
  openMission("rd");
  const p = ui.panes.get("rd");
  if (p) p.sync();
}
async function goTrack(id) {
  expanded.add(`t:${id}`);
  goTracks({});
  if (!M.full.data) await M.full.load();
  scrollToKey(`t:${id}`);
}
/** Scroll a row into view and focus it; `flash` marks it for a moment so the eye finds it. */
function scrollToKey(key, flash = false) {
  const p = ui.panes.get(ui.tab);
  const row = p && p.el.querySelector(`[data-key="${CSS.escape(key)}"]`);
  if (!row) return;
  row.scrollIntoView({ block: "center" });
  const b = row.querySelector("[data-nav]");
  if (b) b.focus({ preventScroll: true });
  if (flash) { row.classList.add("mn-flash"); setTimeout(() => row.classList.remove("mn-flash"), 1600); }
}
function goGraph(id) { openMission("graph"); ui.panes.get("graph").select(id); }

// ---------- data ----------
const summarySig = (s) => JSON.stringify({ ...s, age: 0 });
async function loadSummary() {
  const seq = ++M.seq;
  try {
    const s = obj(await api("GET", "/mission/summary", null, 30));
    if (seq !== M.seq) return;
    const old = M.sum, hadErr = M.sumErr;
    M.sum = s; M.sumAt = Date.now() / 1000; M.sumErr = null; M.cut = 0;
    emitBadge();
    M.plan.dirty = !!M.plan.data; // chats move without a rebuild, so the plan is fetched again on every tick
    if (old && old.generated !== s.generated) { M.full.dirty = !!M.full.data; M.graph.dirty = !!M.graph.data; }
    if (ui.visible) loadForTab();
    if (!old || hadErr || summarySig(old) !== summarySig(s)) render(); else drawFresh();
  } catch (e) {
    if (seq !== M.seq) return;
    M.sumErr = errText(e);
    render();
    throw e;
  }
}
/** The nav badge: what is due today or overdue plus decisions; on an older box, the high rows. */
function emitBadge() {
  const s = obj(M.sum), p = obj(s.plan);
  emit("mission-urgent", Math.max(0, (p.badge == null ? num(s.urgent) : num(p.badge)) - M.cut));
}
const usesPlanBadge = () => obj(obj(M.sum).plan).badge != null;
function loadForTab() {
  if (ui.tab === "overview") M.plan.load();
  M.full.load();
  if (ui.tab === "graph") M.graph.load();
  if (ui.tab === "notebook") refreshNotebook(); else loadNotebook();
}
/** After a change on the box: refresh the summary, then whatever is on screen. */
function reload() {
  if (M.full.data) M.full.dirty = true;
  if (M.plan.data) M.plan.dirty = true;
  return loadSummary().catch(() => {}).then(() => M.plan.p).catch(() => {});
}
/** POST or DELETE that treats {ok:false} as a failure. */
async function change(method, path, body = null, secs = 20) {
  const r = await api(method, path, body, secs);
  if (r && r.ok === false) throw new Error(r.error || "The box refused that change");
  return r;
}

export function startMissionPolling() {
  if (pollStop) return;
  pollStop = loop(loadSummary, SUMMARY_MS);
  startNotebook();
}
on("lock", () => { if (pollStop) { pollStop(); pollStop = null; } });

export async function refreshMission() {
  if (M.refreshing) return;
  const before = M.sum && M.sum.generated;
  M.refreshing = true; drawFresh();
  try {
    await change("POST", "/mission/refresh");
    const t0 = Date.now();
    let done = false;
    while (Date.now() - t0 < REFRESH_MAX_MS && app.unlocked) {
      await sleep(POLL_MS);
      try { await loadSummary(); } catch { /* keep polling */ }
      if (M.sum && M.sum.generated !== before && !M.sum.building) { done = true; break; }
    }
    if (done) toast("Mission updated", "good");
    else if (app.unlocked) toast("Still rebuilding; Mission will update on its own");
  } catch (e) { fail(e); }
  finally { M.refreshing = false; drawFresh(); }
}

// ---------- attention and held actions ----------
const undoToast = (text, undo) => toast(h("span", { class: "mn-toast" }, text, h("button", { class: "linkbtn", onclick: (e) => { e.currentTarget.closest(".toast").remove(); undo(); } }, "Undo")), "", 7000);
const actPath = (id, action, days) => `/mission/attention/${enc(id)}/${action}${days ? `?days=${days}` : ""}`;
const DID = { done: "Marked done", dismiss: "Dismissed", unkeep: "Moved back to held", keep: "Added to your list" };
const REVERSE = { done: "restore", dismiss: "restore", snooze: "restore", keep: "unkeep", unkeep: "keep" };
/** Hide, snooze, keep or un-keep a row. It leaves the screen at once and comes back if the box refuses. */
async function rowAct(a, action, days = 0) {
  const s = M.sum, f = M.full.data;
  const before = { att: s && s.attention, hidden: s && s.attention_hidden, urgent: s && s.urgent, held: f && f.held, n: s && s.held };
  const without = (l) => arr(l).filter((x) => x.id !== a.id);
  if (action === "keep") { if (f) f.held = without(f.held); if (s) s.held = Math.max(0, num(s.held) - 1); }
  else {
    leave(a);
    if (s) {
      s.attention = without(s.attention);
      if (action === "unkeep") s.held = num(s.held) + 1; else s.attention_hidden = num(s.attention_hidden) + 1;
      if (a.priority === "high") { s.urgent = Math.max(0, num(s.urgent) - 1); if (!usesPlanBadge()) emitBadge(); }
    }
  }
  render();
  try {
    await change("POST", actPath(a.id, action === "done" ? "dismiss" : action, days));
    const what = action === "snooze" ? `Snoozed for ${days === 1 ? "a day" : days === 7 ? "a week" : `${days} days`}` : DID[action];
    undoToast(`${what}: ${cut(a.title, 48)}`, () => change("POST", actPath(a.id, REVERSE[action])).catch(fail).then(reload));
  } catch (e) {
    fail(e);
    if (s && s === M.sum) { Object.assign(s, { attention: before.att, attention_hidden: before.hidden, urgent: before.urgent, held: before.n }); emitBadge(); }
    if (f && f === M.full.data) f.held = before.held;
    comeBack(a);
  }
  await reload();
  comeBack(a); // the new plan no longer has the row; if the box refused, it shows again
}
/** Take a row off Today at once. True when the nav badge counted it. */
function leave(a) {
  if (leaving.has(a.id)) return false;
  leaving.set(a.id, a);
  const counted = usesPlanBadge() && countsToday(a, str(obj(M.plan.data).date) || localToday());
  if (counted) { M.cut += 1; emitBadge(); }
  return counted;
}
function comeBack(a) { if (leaving.delete(a.id)) render(); }
async function restoreAll() {
  const any = arr(obj(M.sum).attention)[0];
  try { await change("POST", actPath(any ? any.id : "0000000000", "restore-all")); toast("Restored every hidden item"); }
  catch (e) { fail(e); }
  return reload();
}
const SNOOZE = [[1, "1 day"], [3, "3 days"], [7, "1 week"], [30, "30 days"]];
const snoozeItems = (a) => SNOOZE.map(([d, l]) => ({ label: `Snooze ${l}`, icon: "snooze", run: () => rowAct(a, "snooze", d) }));

// ---------- view shell ----------
const BUILD = { overview: buildOverview, held: buildHeld, rd: buildTracks, opps: buildOpps, jobs: buildJobs, notebook: buildNotebook, graph: buildGraph };
const OLD_TABS = { projects: "rd", research: "rd" };
function activate(tab) {
  tab = OLD_TABS[tab] || tab;
  if (!BUILD[tab]) tab = "overview";
  ui.tab = tab;
  if (!ui.root) return;
  const top = tab === "held" ? "overview" : tab; // the held list belongs to Overview
  ui.tabs.querySelectorAll(".tab").forEach((b) => { const sel = b.dataset.tab === top; b.classList.toggle("active", sel); b.setAttribute("aria-selected", String(sel)); b.tabIndex = sel ? 0 : -1; });
  let p = ui.panes.get(tab);
  if (!p) { p = BUILD[tab](); ui.panes.set(tab, p); ui.body.append(p.el); }
  ui.panes.forEach((x, k) => x.el.classList.toggle("hidden", k !== tab));
  ui.body.scrollTop = 0;
  if (ui.visible) loadForTab();
  render();
}
export function openMission(tab = "overview") { window.helmShowView("mission"); activate(tab); }

function render() {
  drawFresh();
  if (!ui.root) return;
  const p = ui.visible && ui.panes.get(ui.tab);
  if (!p) return;
  // An answer being typed is redrawn with the rest; put its caret back where it was.
  const was = document.activeElement, caret = was && was.classList.contains("mn-answer-q") ? [was.dataset.id, was.selectionStart, was.selectionEnd] : null;
  try { p.draw(); }
  catch (e) { console.error(e); put(p.el, banner(`This screen could not be drawn: ${errText(e)}`, "bad")); ui.panes.delete(ui.tab); }
  const now = document.activeElement;
  if (caret && now !== was && now && now.classList.contains("mn-answer-q") && now.dataset.id === caret[0]) now.setSelectionRange(caret[1], caret[2]);
}

function drawFresh() {
  if (!ui.fresh) return;
  const s = M.sum;
  const building = M.refreshing || (s && s.building);
  const gen = s ? M.sumAt - num(s.age) : 0;
  const mins = s ? Math.max(0, Math.round((Date.now() / 1000 - gen) / 60)) : 0;
  const when = !s ? (M.sumErr ? "Not loaded" : "Loading…") : mins < 1 ? "Updated just now" : mins < 120 ? `Updated ${mins} min ago` : `Updated ${since(gen)}`;
  const had = ui.fresh.contains(document.activeElement);
  const again = h("button", { class: "btn small", disabled: !!building, title: "Rebuild Mission now", onclick: refreshMission }, icon("refresh"), "Refresh");
  put(ui.fresh,
    building ? h("span", { class: "spinner", "aria-hidden": "true" }) : null,
    h("span", { class: "mn-fresh-t", title: s ? `Built ${new Date(gen * 1000).toLocaleString()}${s.build_seconds ? ` in ${Math.round(s.build_seconds)} s` : ""}` : "" },
      building ? "Rebuilding…" : when),
    s && s.stale && !building ? chip("stale", "warn", "The last build is older than expected; refresh to rebuild") : null,
    M.sumErr && s ? chip("offline", "bad", M.sumErr) : null, again);
  if (had) again.focus();
}

registerView("mission", {
  mount(el) {
    ui.root = el;
    el.classList.add("mn-view");
    ui.tabs = h("nav", { class: "tabs bx-tabs mn-tabs", role: "tablist", "aria-label": "Mission sections" },
      TABS.map(([id, label, ic]) => h("button", { class: "tab", role: "tab", "data-tab": id, onclick: () => (id === "notebook" && ui.tab === id ? goHome() : activate(id)) }, icon(ic, "bx-tab-ic"), label)));
    ui.tabs.addEventListener("keydown", (e) => {
      const step = { ArrowRight: 1, ArrowLeft: -1 }[e.key];
      if (!step || e.altKey) return; // Alt+Left is Back
      e.preventDefault();
      const all = [...ui.tabs.querySelectorAll(".tab")];
      const b = all[(all.indexOf(document.activeElement) + step + all.length) % all.length];
      activate(b.dataset.tab); b.focus();
    });
    ui.fresh = h("div", { class: "mn-fresh" });
    ui.find = missionSearch({ choose: (hit) => Promise.resolve(chooseHit(hit)).catch(fail), dueChip });
    ui.body = h("div", { class: "bx-body mn-body" });
    put(el, h("header", { class: "view-head bx-head mn-head" }, h("div", { class: "vh-title" }, icon("target"), h("h2", {}, "Mission")), ui.tabs,
      h("div", { class: "mn-head-end" }, ui.find.el, iconBtn("Subscribe in a calendar", "calendar", calendarSheet), ui.fresh)), ui.body);
    // Ctrl+F focuses the current tab's search (Mission's own where the tab has none),
    // Ctrl+Shift+F always Mission's; Ctrl+R / F5 rebuilds.
    // On the document, so they also work when nothing in the view has focus.
    document.addEventListener("keydown", (e) => {
      if (!app.unlocked || app.view !== "mission" || openModals.size || e.defaultPrevented) return;
      const k = e.key.toLowerCase();
      if (e.ctrlKey && !e.altKey && k === "f") { const p = ui.panes.get(ui.tab), s = !e.shiftKey && p && [...p.el.querySelectorAll("input[type=search]")].find((x) => x.offsetParent); e.preventDefault(); if (s) { s.focus(); s.select(); } else ui.find.focus(); }
      else if ((e.ctrlKey && k === "r") || e.key === "F5") { e.preventDefault(); if (ui.tab === "notebook") refreshNotebook(); refreshMission(); }
      else if (e.altKey && !e.ctrlKey && !e.shiftKey && k === "n") { e.preventDefault(); newNote(); }
      else if (e.altKey && !e.ctrlKey && !e.shiftKey && e.key === "ArrowLeft" && ui.tab === "notebook") { e.preventDefault(); goBack(); }
    });
    activate(ui.tab);
  },
  show() {
    ui.visible = true;
    if (!M.sum) loadSummary().catch(() => {});
    loadForTab();
    if (!ui.stopTick) ui.stopTick = loop(drawFresh, 30_000, () => ui.visible);
    render();
  },
  hide() { ui.visible = false; if (ui.stopTick) { ui.stopTick(); ui.stopTick = null; } },
});

provideCommands(() => [
  { group: "Mission", title: "Refresh Mission", keywords: "rebuild update dashboard", icon: "refresh", run: () => refreshMission() },
  { group: "Mission", title: "Search Mission", hint: "Ctrl+Shift+F", keywords: "find look up to-do decision track opportunity job paper note", icon: "search", run: searchMission },
  { group: "Mission", title: "Mission: subscribe in a calendar", keywords: "ics webcal feed agenda deadlines", icon: "calendar", run: () => { window.helmShowView("mission"); calendarSheet(); } },
  ...TABS.map(([id, label, ic]) => ({ group: "Mission", title: `Mission: ${label}`, keywords: id === "overview" ? "overview plan focus decisions agenda" : "", icon: ic, run: () => openMission(id) })),
  { group: "Mission", title: "Mission: held items", keywords: "vetting checking ruled out", icon: "clock", run: () => openMission("held") },
  ...(num(obj(M.sum).attention_hidden) ? [{ group: "Mission", title: "Mission: restore hidden items", icon: "refresh", run: restoreAll }] : []),
  ...arr(full().projects).flatMap((p) => [
    { group: "R&D tracks", title: `Show ${str(p.name)}`, hint: (STATUS[p.status] || [""])[0], keywords: `${catOf(p)} ${str(p.field)} track`, icon: "target", run: () => goTrack(p.id) },
    ...(p.path ? [{ group: "R&D tracks", title: `New chat in ${str(p.name)}`, hint: tilde(p.path), keywords: `${catOf(p)} track session`, icon: "plus", run: () => newChatHere(p.path) }] : []),
  ]),
]);

/** Loading and error states for panes that need the full payload; null when it is ready. */
function fullGate(n = 8) {
  if (M.full.data) return null;
  return M.full.err ? fullErr() : h("div", { class: "bx-card" }, skeleton(n));
}
const fullErr = () => banner(`Couldn't load Mission data: ${M.full.err}`, "bad", btn("Retry", "refresh", () => { M.full.load(true); render(); }));
/** Old data is still on screen but the last fetch failed. */
const staleNote = () => (M.full.data && M.full.err ? banner(`Showing older data. The last update failed: ${M.full.err}`, "warn", btn("Retry", "refresh", () => M.full.load(true))) : null);

// =====================================================================
// Today: what to do, what to decide and what agents are doing, from /mission/plan
// =====================================================================
function buildOverview() {
  const el = h("div", { class: "bx-pane mn-pane" });
  arrowNav(el);
  return { el, draw: () => drawOverview(el) };
}
function drawOverview(el) {
  const s = obj(M.sum), p = M.plan.data;
  const retry = () => btn("Retry", "refresh", () => { M.plan.load(true); if (!M.sum) loadSummary().catch(() => {}); });
  if (!p) {
    if (!M.plan.err) { put(el, h("div", { class: "mn-grid mn-today" }, h("div", { class: "bx-card" }, skeleton(8)), h("div", { class: "bx-col" }, h("div", { class: "bx-card" }, skeleton(4)), h("div", { class: "bx-card" }, skeleton(3))))); return; }
    // No plan (the box is unreachable, or older than this app): fall back to the plain list from the summary.
    repaint(el, banner(`Couldn't load today's plan: ${tidyErr(M.plan.err)}`, "bad", retry()),
      M.sum ? h("div", { class: "mn-grid mn-today" }, attentionCard(M.sum), h("div", { class: "bx-col" }, tracksCard(s), notebookCard())) : notebookCard());
    return;
  }
  const errs = Object.entries({ ...obj(s.errors), ...obj(p.errors) });
  const building = M.refreshing || p.building || s.building;
  const open = ["focus", "week", "later", "decisions"].some((k) => rowsOf(p, k, leaving).length);
  repaint(el,
    errs.length ? banner(`Some sources failed in the last build: ${errs.map(([k, v]) => `${k} (${cut(v, 120)})`).join("; ")}`) : null,
    M.plan.err ? banner(`Showing an older plan. The last update failed: ${tidyErr(M.plan.err)}`, "warn", retry()) : null,
    p.stale && !building ? banner("This plan comes from an old build, so dates and counts may be off.", "warn", btn("Refresh", "refresh", refreshMission)) : null,
    staleNote(),
    h("div", { class: "mn-grid mn-today" },
      h("div", { class: "bx-col" }, headline(p, open),
        open ? null : card("Today", "", emptyState("check", "All clear", heldCount(p) ? "Some items are still being checked." : hiddenCount(p) ? "Hidden items come back when their snooze ends." : "")),
        focusCard(p), decisionsCard(p), agentsCard(p), weekCard(p), laterCard(p), heldFoot(p)),
      h("div", { class: "bx-col" }, agendaCard(p), movedCard(p), paceCard(p), tracksCard(s), notebookCard())));
}
const heldCount = (p) => num(obj(p.counts).held ?? (Array.isArray(obj(M.sum).held) ? M.sum.held.length : obj(M.sum).held));
const hiddenCount = (p) => num(obj(p.counts).hidden ?? obj(M.sum).attention_hidden) + [...leaving.values()].filter((a) => findRow(p, a.id)).length;

function headline(p, open) {
  const c = obj(p.counts), mix = [num(c.agent) ? `${nfmt(c.agent)} an agent can take` : "", num(c.yours) ? `${nfmt(c.yours)} only you` : ""].filter(Boolean).join(", ");
  return h("section", { class: "mn-headline", "aria-label": "Today" },
    h("span", { class: "mn-headline-date" }, longDate(p.date) || "Today"),
    h("h3", {}, open ? str(p.headline) || "Nothing needs you today" : "Nothing needs you today"),
    h("p", { class: "mn-flat" }, [loadText(p.load, arr(p.focus).length), mix].filter(Boolean).map((t, i) => [i ? h("span", { class: "mn-sep", "aria-hidden": "true" }, "·") : null, h("span", {}, t)])));
}
const foldHead = (key, title, n, isOpen, flip, meta = "") => h("div", { "data-key": key }, h("button", { class: "mn-group-head mn-fold", "aria-expanded": String(isOpen), "data-nav": "", onclick: () => { flip(); render(); } },
  icon(isOpen ? "down" : "chevron"), h("b", {}, title), h("span", { class: "mn-count" }, n), meta ? h("span", { class: "small muted mn-group-meta" }, meta) : null));
const moreBtn = (key, isOpen, n, flip, what = "") => h("div", { "data-key": key, class: "mn-more" }, btn(isOpen ? "Show fewer" : `Show ${n} more${what}`, isOpen ? "arrowup" : "down", () => { flip(); render(); }, "ghost small", { "aria-expanded": String(isOpen) }));

function focusCard(p) {
  const rows = rowsOf(p, "focus", leaving);
  return rows.length ? card("Focus", "mn-needs mn-focus", secHead("Focus", plural(rows.length, "item")), h("div", { role: "list" }, rows.map((a) => planRow(a)))) : null;
}
function weekCard(p) {
  const rows = rowsOf(p, "week", leaving);
  return rows.length ? card("This week", "mn-needs", secHead("This week", plural(rows.length, "item")), h("div", { role: "list" }, rows.map((a) => planRow(a, { compact: true })))) : null;
}
function laterCard(p) {
  const rows = rowsOf(p, "later", leaving);
  return rows.length ? card("Later", "mn-needs mn-later",
    foldHead("later", "Later", rows.length, today.later, () => { today.later = !today.later; }, "No date, or more than a week away"),
    today.later ? h("div", { role: "list" }, rows.map((a) => planRow(a, { compact: true }))) : null) : null;
}
function heldFoot(p) {
  const held = heldCount(p), hidden = hiddenCount(p);
  return held || hidden ? h("div", { class: "mn-today-foot small muted", "data-key": "held-foot" },
    held ? h("button", { class: "linkbtn small", onclick: () => activate("held") }, `${plural(held, "item")} held back`) : null,
    held && hidden ? "·" : null,
    hidden ? h("span", {}, `${hidden} hidden`) : null,
    hidden ? h("button", { class: "linkbtn small", onclick: restoreAll }, "Restore all") : null) : null;
}

/** The list an older box still sends: every row, grouped by priority. Shown only when there is no plan. */
function attentionCard(s) {
  const att = arr(s.attention);
  const known = (p) => PRIO.some(([k]) => k === p);
  const groups = PRIO.map(([p, label]) => [p, label, att.filter((a) => (known(a.priority) ? a.priority : "low") === p)]).filter((g) => g[2].length);
  const hidden = num(s.attention_hidden), held = Array.isArray(s.held) ? s.held.length : num(s.held);
  return card("Needs you", "mn-needs",
    secHead("Needs you", att.length ? plural(att.length, "item") : null),
    att.length ? groups.map(([p, label, list]) => h("div", { class: `mn-prio mn-prio-${p}` },
      h("div", { class: "mn-prio-head" }, h("i", { class: "mn-prio-dot" }), label, h("span", { class: "mn-count" }, list.length)),
      h("div", { role: "list" }, list.map((a) => planRow(a, { plain: true })))))
      : emptyState("check", "Nothing needs you right now", held ? "Some items are still being checked." : hidden ? "Hidden items come back when their snooze ends." : ""),
    held || hidden ? h("div", { class: "mn-needs-foot small muted" },
      held ? h("button", { class: "linkbtn small", onclick: () => activate("held") }, `${plural(held, "item")} held back`) : null,
      held && hidden ? "·" : null,
      hidden ? h("span", {}, `${hidden} hidden`) : null,
      hidden ? h("button", { class: "linkbtn small", onclick: restoreAll }, "Restore all") : null) : null);
}

// ---------- rows: to do ----------
const oppFor = (a) => (a.ref ? arr(full().opps).find((o) => o.id === a.ref) : null);
const trackName = (id) => { const p = id && arr(full().projects).find((x) => x.id === id); return p ? str(p.name) : ""; };
const chatChip = (c) => h("span", { class: "bx-chip mn-chat-chip" }, h("i", { class: `sdot ${c.dot}` }), c.text);
/**
 * A row of the plan. `compact` keeps it to two lines (the why and next step move into the details);
 * `plain` is the row as an older box knows it, with no hand-off.
 */
function planRow(a, { compact = false, plain = false } = {}) {
  const unchecked = !a.vetted_at && ["opps500", "checklist", "grants", "jobs", "campaign"].includes(a.kind);
  const web = isWeb(a.url), menuBtn = (row) => row.querySelector(".mn-snooze"), title = str(a.title) || "Untitled";
  const c = plain ? null : chatText(a.chat), who = plain || c ? null : whoText(a), busy = starting.has(a.id), left = daysLeft(a.due);
  // A compact row keeps only its date as a chip; who it is for and the rest go in its second line.
  const meta = [KIND_LABEL[a.kind] || str(a.kind), str(a.org), effortText(a.effort),
    ...(compact ? [c ? c.text : who ? who.text : "", a.kept ? "kept by you" : "", unchecked ? "not checked" : ""] : [])].filter(Boolean).join(" · ");
  const hand = plain ? null : c ? () => showChat(a.chat) : () => handOff(a);
  const handLabel = c ? "Open chat" : "Hand to agent", handIc = c ? "chat" : "send";
  const wide = !compact || c || a.who === "agent"; // compact rows spell the button out only where an agent can act
  return listRow({
    key: `n:${a.id}`, cls: `mn-attn${compact ? " mn-compact" : ""}${left != null && left <= 0 ? " mn-hot" : ""}`, needsFull: true,
    main: { kids: [
      h("span", { class: "mn-kind" }, icon(KIND_IC[a.kind] || "dot")),
      h("span", { class: "mn-row-text" },
        h("span", { class: `mn-title${compact ? "" : " mn-wrap"}` }, title),
        h("span", { class: "mn-sub" }, compact && c ? h("i", { class: `sdot ${c.dot} mn-sub-dot` }) : null, meta),
        !compact && a.why ? h("span", { class: "mn-why" }, str(a.why)) : null,
        !compact && a.action ? h("span", { class: "mn-next" }, h("b", {}, "Next: "), str(a.action)) : null),
      h("span", { class: "mn-attn-chips" }, dueChip(a.due), compact ? null : [c ? chatChip(c) : null, who ? chip(who.text, `${who.tone} mn-who`, who.hint, a.who === "agent" ? "bolt" : null) : null,
        a.kept ? chip("kept by you") : null, unchecked ? chip("not checked", "warn", "The web check has not run on this item yet") : null])] },
    acts: [
      !hand ? null : wide ? btn(busy ? "Starting…" : handLabel, busy ? null : handIc, hand, `small mn-hand${a.who === "agent" && !c ? " primary" : ""}`, { disabled: busy, title: `${handLabel} (A)`, "aria-label": `${handLabel}: ${title}` })
        : h("button", { class: "btn ghost small mn-icon-btn mn-hand", disabled: busy, title: `${handLabel} (A)`, "aria-label": `${handLabel}: ${title}`, onclick: hand }, icon(handIc)),
      web ? iconBtn(`Open ${hostOf(a.url)}`, "open", () => openLink(a.url), "L") : compact ? h("span", { class: "mn-icon-gap" }) : null,
      iconBtn("Done", "check", () => rowAct(a, "done"), "Delete"),
      iconBtn("Snooze", "snooze", (e) => contextMenu(e, snoozeItems(a)), "S", "mn-snooze"),
      iconBtn("Dismiss, not for me", "x", () => rowAct(a, "dismiss"))],
    keys: { delete: () => rowAct(a, "done"), s: (row) => contextMenu({ target: menuBtn(row) }, snoozeItems(a)), ...(web ? { l: () => openLink(a.url) } : {}), ...(hand ? { a: hand } : {}) },
    menu: () => [
      hand ? { label: handLabel, icon: handIc, hint: "A", disabled: busy, run: hand } : null,
      web ? { label: "Open link", icon: "open", hint: "L", run: () => openLink(a.url) } : null,
      { label: "Done", icon: "check", hint: "Del", run: () => rowAct(a, "done") }, ...snoozeItems(a),
      { label: "Dismiss, not for me", icon: "x", run: () => rowAct(a, "dismiss") },
      a.kept ? { label: "Move back to held", icon: "clock", run: () => rowAct(a, "unkeep") } : null,
      "-", { label: "Copy title", icon: "copy", run: () => copyText(title) }],
    detail: () => attnDetail(a, compact),
  });
}
/** Everything the web check found, with the pages it read. Shared by the attention and held lists. */
function vetFacts(a) {
  const sources = arr(a.sources).filter(isWeb);
  return [
    a.body ? h("p", { class: "mn-body-text" }, str(a.body)) : null,
    facts([
      ["Due", a.due ? `${a.due} (${dueText(a.due)})` : ""], ["Effort", effortText(a.effort)], ["Requirements", str(a.requirements)],
      ["Open to", arr(a.open_to).join(", ")], ["Stage", STAGE[a.stage] || str(a.stage)],
      ["Checked", num(a.vetted_at) ? since(a.vetted_at, age(a.vetted_at)) : ""]]),
    sources.length ? h("div", { class: "mn-sources" }, h("span", { class: "small muted" }, "Sources"), sources.map((u) => webLink(u, sources.filter((x) => hostOf(x) === hostOf(u)).length > 1 ? cut(str(u).replace(/^https?:\/\/(www\.)?/, ""), 48) : undefined))) : null];
}
function attnDetail(a, compact = false) {
  const o = oppFor(a), folder = o && oppFolder(o), track = trackName(a.track);
  return [
    compact && a.why ? h("p", { class: "mn-why" }, str(a.why)) : null,
    compact && a.action ? h("p", { class: "mn-next" }, h("b", {}, "Next: "), str(a.action)) : null,
    ...vetFacts(a),
    h("div", { class: "mn-detail-acts" },
      isWeb(a.url) ? btn("Open link", "open", () => openLink(a.url)) : null,
      folder ? btn("Open folder", "folder", () => openFolderInFiles(folder)) : null,
      track ? btn(`Show ${cut(track, 30)}`, "target", () => goTrack(a.track), "ghost small") : null,
      o ? btn(o.area === "job" ? "Show in Jobs" : "Show in Opportunities", "inbox", () => goList(o.area === "job" ? "job" : "opportunity", { stage: "all", q: cut(o.title, 41).replace(/…$/, "") }), "ghost small") : null,
      a.kind === "ladder" ? btn("Show the career ladder", "arrowup", () => activate("jobs"), "ghost small") : null,
      a.kept ? btn("Move back to held", "clock", () => rowAct(a, "unkeep"), "ghost small") : null)];
}

// ---------- hand-offs and chats ----------
const tidyErr = (e) => { const t = errText(e).replace(/^HTTP \d+:\s*/, "").trim(); return t ? t[0].toUpperCase() + t.slice(1) : "Something went wrong"; };
/** Open a chat in the Chats view, from its id or the session the box just returned. */
async function showChat(s) {
  await refreshSessions();
  const have = arr(store.sessions).find((x) => x.id === s.id) || (s.harness && s.cwd ? s : null);
  if (have) openChat(have); else toast("That chat is no longer on the box", "bad");
}
/** Start an agent on a row or a track (`key` marks it busy), then open the chat it started or already had. */
async function startAgent(it, key, path) {
  if (starting.has(key)) return;
  starting.add(key); render();
  let s = null;
  try {
    s = obj(obj(await change("POST", path, {}, 90)).session);
    if (s.id) it.chat = { id: s.id, state: str(s.state) || "starting", title: str(s.title), updated: Date.now() / 1000, harness: str(s.harness) };
  } catch (e) { toast(tidyErr(e), "bad"); }
  starting.delete(key); render();
  reload();
  if (s && s.id) await showChat(s);
}
const handOff = (a) => startAgent(a, a.id, `/mission/attention/${enc(a.id)}/start`);
/** Put an agent on a track's next step. While that chat runs the box returns it instead of starting another. */
const continueTrack = (p) => startAgent(p, `t:${p.id}`, `/mission/tracks/${enc(p.id)}/start`);
const chatToast = (text, s) => toast(h("span", { class: "mn-toast" }, text, s && s.id ? h("button", { class: "linkbtn", onclick: (e) => { e.currentTarget.closest(".toast").remove(); showChat(s); } }, "Open chat") : null), "good", 8000);
/** Answer a decision: the row leaves at once, an agent records the answer and carries on. */
async function answer(a, text) {
  text = str(text).trim();
  if (!text || leaving.has(a.id)) return;
  answers.set(a.id, text);
  leave(a); render();
  try {
    const r = obj(await change("POST", `/mission/attention/${enc(a.id)}/answer`, { text }, 90));
    answers.delete(a.id);
    chatToast("Answer sent", obj(r.session));
  } catch (e) { toast(tidyErr(e), "bad"); comeBack(a); }
  await reload();
  comeBack(a);
}

// ---------- rows: decisions and agents ----------
function decisionsCard(p) {
  const all = rowsOf(p, "decisions", leaving), flip = () => { today.decisions = !today.decisions; };
  return all.length ? card("Decisions", "mn-needs mn-decisions",
    secHead("Decisions", plural(all.length, "question")),
    h("div", { role: "list" }, (today.decisions ? all : all.slice(0, DECISIONS_SHOWN)).map(decisionRow)),
    all.length > DECISIONS_SHOWN ? moreBtn("dec-more", today.decisions, all.length - DECISIONS_SHOWN, flip) : null) : null;
}
function decisionRow(a) {
  const ask = str(a.body) || str(a.title) || "Untitled", track = trackName(a.track);
  const notNow = () => rowAct(a, "snooze", 7);
  const q = h("input", { type: "text", class: "mn-answer-q", "data-id": a.id, placeholder: "Your answer", maxlength: "2000", autocomplete: "off", "aria-label": `Answer: ${cut(ask, 90)}` });
  q.value = answers.get(a.id) || "";
  const send = btn("Send", "send", () => answer(a, q.value), "small", { disabled: !q.value.trim(), "aria-label": `Send answer: ${cut(ask, 60)}` });
  q.addEventListener("input", () => { if (q.value) answers.set(a.id, q.value); else answers.delete(a.id); send.disabled = !q.value.trim(); });
  q.addEventListener("keydown", (e) => { if (e.key === "Enter" && !e.isComposing) { e.preventDefault(); answer(a, q.value); } });
  const quick = (word) => btn(word, null, () => answer(a, word), "small", { title: `Answer "${word}" and send`, "aria-label": `Answer ${word}: ${cut(ask, 60)}` });
  return listRow({
    key: `n:${a.id}`, cls: "mn-attn mn-decision", needsFull: !!a.track,
    main: { kids: [
      h("span", { class: "mn-kind" }, icon("question")),
      h("span", { class: "mn-row-text" },
        h("span", { class: "mn-title mn-wrap" }, ask),
        h("span", { class: "mn-sub" }, h("b", {}, decisionLabel(a, track)), num(a.asked) ? ` · asked ${since(a.asked, age(a.asked))}` : ""))] },
    acts: [iconBtn("Dismiss, not for me", "x", () => rowAct(a, "dismiss"))],
    extra: h("div", { class: "mn-answer" }, q, send, quick("Yes"), quick("No"), btn("Not now", null, notNow, "ghost small", { title: "Ask again in a week", "aria-label": `Not now: ${cut(ask, 60)}` })),
    keys: { s: notNow },
    menu: () => [
      { label: "Answer yes", icon: "check", run: () => answer(a, "Yes") }, { label: "Answer no", icon: "x", run: () => answer(a, "No") },
      { label: "Not now, ask again in a week", icon: "snooze", hint: "S", run: notNow }, { label: "Dismiss, not for me", icon: "x", run: () => rowAct(a, "dismiss") },
      "-", { label: "Copy question", icon: "copy", run: () => copyText(ask) }],
    detail: a.context || track ? () => [
      a.context ? h("p", { class: "mn-body-text" }, h("b", {}, "What this is about: "), str(a.context)) : null,
      track ? h("div", { class: "mn-detail-acts" }, btn(`Show ${cut(track, 30)}`, "target", () => goTrack(a.track), "ghost small")) : null] : null,
  });
}
function agentsCard(p) {
  const list = arr(p.agents).filter((g) => obj(g.chat).id), live = list.filter((g) => chatLive(g.chat)).length;
  return list.length ? card("Agents at work", "mn-needs mn-agents",
    secHead("Agents at work", live ? `${live} working` : null),
    h("div", { role: "list" }, list.map((g) => {
      const c = chatText(g.chat), title = str(g.title) || str(g.chat.title) || "Untitled", open = () => showChat(g.chat);
      const when = c.live ? (num(g.started) ? `started ${since(g.started, age(g.started))}` : "") : num(g.chat.updated) ? `last active ${since(g.chat.updated, age(g.chat.updated))}` : "";
      return listRow({
        key: `ag:${g.item}`, cls: "mn-agent", label: `Open chat: ${title}, ${c.text}`,
        main: { run: open, kids: [h("i", { class: `sdot ${c.dot}` }),
          rowText(title, [c.text, when].filter(Boolean).join(" · "), g.answer ? h("span", { class: "mn-why" }, h("b", {}, "Your answer: "), str(g.answer)) : null), h("span", { class: "mn-chev" }, icon("chevron"))] },
        keys: { a: open },
        menu: () => [{ label: "Open chat", icon: "chat", hint: "A", run: open },
          str(g.item).startsWith("t:") ? { label: "Show track", icon: "target", run: () => goTrack(str(g.item).slice(2)) } : null,
          { label: "Copy title", icon: "copy", run: () => copyText(title) }],
      });
    }))) : null;
}

// ---------- side column: agenda, what moved, pace ----------
/** Bring a row of the plan into view, opening the fold it sits in. */
async function revealToday(id) {
  openMission("overview");
  if (!M.plan.data) await M.plan.load();
  const at = findRow(M.plan.data, id);
  if (!at || leaving.has(id)) { toast("That item is no longer on your list"); return; }
  if (at.list === "later") today.later = true;
  if (at.list === "decisions" && at.index >= DECISIONS_SHOWN) today.decisions = true;
  render();
  scrollToKey(`n:${id}`, true);
}
function agendaCard(p) {
  const days = arr(p.days).map((d) => ({ ...d, items: arr(d.items).filter((x) => !leaving.has(x.id)) })).filter((d) => d.items.length);
  return card("Agenda", "mn-agenda",
    secHead("Agenda", null, h("button", { class: "linkbtn small bx-sec-link", title: "Subscribe in a calendar", onclick: calendarSheet }, "Subscribe")),
    days.length ? (today.days ? days : days.slice(0, DAYS_SHOWN)).map((d) => h("div", { class: `mn-day${num(d.left) <= 0 ? " now" : ""}` },
      h("h4", {}, dayHead(d.date, d.left)),
      h("div", { role: "list" }, d.items.map((x) => {
        const stone = x.kind === "milestone", title = str(x.title) || "Untitled";
        return listRow({
          key: `day:${d.date}:${x.id}`, cls: "mn-agenda-row", label: `${title}, ${KIND_LABEL[x.kind] || str(x.kind)}`,
          main: { run: () => (stone ? goTrack(x.id) : revealToday(x.id)), kids: [h("span", { class: "mn-kind" }, icon(KIND_IC[x.kind] || "dot")),
            rowText(title, [KIND_LABEL[x.kind] || str(x.kind), !stone && x.who === "agent" ? "an agent can take this" : ""].filter(Boolean).join(" · "))] },
        });
      }))))
      : h("p", { class: "small muted mn-flat" }, "Nothing dated in the next three weeks."),
    days.length > DAYS_SHOWN ? moreBtn("days-more", today.days, days.length - DAYS_SHOWN, () => { today.days = !today.days; }, days.length - DAYS_SHOWN === 1 ? " day" : " days") : null);
}
const MOVED_SHOWN = 5;
function movedCard(p) {
  const groups = groupMoved(p.moved);
  return card("What moved", "mn-moved",
    secHead("What moved", "last 48 hours"),
    groups.length ? groups.map((g) => h("div", { class: "mn-moved-group", "data-key": `mv:${g.name}` },
      h("div", { class: "mn-moved-head" }, g.track ? h("button", { class: "linkbtn small", title: `Show ${g.name}`, onclick: () => goTrack(g.track) }, g.name) : h("b", {}, g.name), h("span", { class: "mn-count" }, g.items.length)),
      h("ul", { class: "mn-plain" }, g.items.slice(0, MOVED_SHOWN).map((m) => h("li", {}, h("span", { class: "mn-when", title: fullDate(m.at) }, age(m.at)), h("span", {}, m.kind === "submitted" ? "Submitted: " : "", str(m.text))))),
      g.items.length > MOVED_SHOWN ? h("span", { class: "small muted" }, `and ${g.items.length - MOVED_SHOWN} more`) : null))
      : h("p", { class: "small muted mn-flat" }, "Nothing recorded in the last two days."));
}
function paceCard(p) {
  const pace = obj(p.pace);
  const block = (key, name, area) => {
    const c = obj(pace[key]), t = paceText(c);
    return Object.keys(c).length ? h("div", { class: "mn-pace", "data-key": `pace:${key}` },
      h("div", { class: "mn-pace-head" }, h("b", {}, name), h("button", { class: "linkbtn small", "aria-label": `Open ${name}`, onclick: () => activate(area === "job" ? "jobs" : "opps") }, "Open")),
      goalBar(c.submitted, c.goal, "submitted"),
      h("p", { class: "mn-flat mn-pace-text" }, h("span", {}, t.week), t.left ? h("span", { class: "muted" }, t.left) : null),
      num(c.waiting) ? h("button", { class: "linkbtn small mn-pace-wait", onclick: () => goList(area, { stage: "needs" }) }, `${nfmt(c.waiting)} waiting on you`) : null) : null;
  };
  const blocks = [block("opps", "Applications", "opportunity"), block("jobs", "Jobs", "job")].filter(Boolean);
  return blocks.length ? card("Pace", "mn-pacecard", secHead("Pace"), blocks) : null;
}

// ---------- search and the calendar feed ----------
/** Go to whatever a search hit stands for. */
async function chooseHit(hit) {
  const r = hitRoute(hit);
  if (r.to === "today") return revealToday(r.id);
  if (r.to === "track") return goTrack(r.id);
  if (r.to === "files") return openFolderInFiles(r.path);
  if (r.to === "note") return openNote(r.id);
  if (r.to === "source") return openSourceById(r.id, r.book);
  if (r.to === "held") {
    openMission("held");
    if (!M.full.data) await M.full.load();
    if (r.id) { expanded.add(`h:${r.id}`); render(); scrollToKey(`h:${r.id}`, true); }
    return null;
  }
  if (r.to === "opps" || r.to === "jobs") {
    const area = r.to === "jobs" ? "job" : "opportunity";
    if (!M.full.data) { openMission(r.to); await M.full.load(); }
    const o = r.id ? arr(full().opps).find((x) => x.id === r.id && areaOf(x) === area) : null;
    if (o) expanded.add(`o:${o.src}:${o.id}`);
    goList(area, { stage: "all", dropped: !!(o && o.dropped), q: cut(r.title, 41).replace(/…$/, "") });
    if (o) scrollToKey(`o:${o.src}:${o.id}`, true);
    return null;
  }
  return openMission(r.to);
}
export function searchMission() { window.helmShowView("mission"); if (ui.find) ui.find.focus(); }
/** The calendar feed's address, with Copy and a way to replace it. */
async function calendarSheet() {
  let cal;
  try { cal = obj(await api("GET", "/mission/calendar", null, 20)); } catch (e) { toast(tidyErr(e), "bad"); return; }
  const addr = h("input", { class: "wide mono mn-cal-addr", readonly: true, spellcheck: "false", value: str(cal.webcal || cal.url), "aria-label": "Calendar address" });
  addr.addEventListener("focus", () => addr.select());
  const again = h("div", { class: "mn-cal-again" });
  const idle = () => put(again, h("span", { class: "small muted bx-grow" }, "If the address got out, make a new one."), btn("New address", "refresh", confirm, "ghost small"));
  const confirm = () => {
    put(again, h("span", { class: "small bx-grow" }, "The current address will stop working. Every calendar that uses it will need the new one."),
      btn("Keep this one", null, () => { idle(); again.querySelector("button").focus(); }, "ghost small"), btn("Make a new address", null, reset, "small danger"));
    again.querySelector("button").focus();
  };
  const reset = async () => {
    try {
      const r = obj(await change("POST", "/mission/calendar/reset"));
      if (!r.webcal && !r.url) throw new Error("The box did not return a new address");
      addr.value = str(r.webcal || r.url);
      toast("New address made. The old one no longer works.", "good");
    } catch (e) { toast(tidyErr(e), "bad"); }
    idle(); addr.focus();
  };
  idle();
  return modal("Subscribe in a calendar", h("div", { class: "mn-cal" },
    h("p", { class: "mn-flat" }, "Add this address in your calendar app. Dated items and track milestones show up there and stay up to date."),
    h("div", { class: "mn-cal-row" }, addr, btn("Copy", "copy", () => copyText(addr.value, "Address copied"), "small")),
    h("p", { class: "small muted mn-flat" }, "Anyone who has the address can read the calendar, so keep it to yourself."),
    again), [{ label: "Close", kind: "primary", result: null }]);
}

// ---------- R&D in short ----------
function tracksCard(s) {
  const cats = arr(s.tracks);
  const flagged = arr(full().projects).filter((p) => p.status === "waiting" || p.status === "drifting")
    .sort((a, b) => str(b.status).localeCompare(str(a.status)) || str(a.due || "9").localeCompare(str(b.due || "9")));
  const SHOWN = 8;
  return card("R&D tracks", "",
    secHead("R&D tracks", null, h("button", { class: "linkbtn small bx-sec-link", onclick: () => goTracks({}) }, "All tracks")),
    cats.length ? h("div", { class: "mn-cats" }, cats.map((c) => {
      const by = Object.entries(STATUS).map(([k, v]) => [v[0], num(obj(c.status)[k])]).filter((x) => x[1]);
      return h("div", { class: "mn-cat" }, h("i", { class: "mn-theme-dot", style: { "--c": themeVar(c.category) } }), h("b", {}, str(c.category)), h("span", { class: "mn-count" }, nfmt(c.total)),
        h("span", { class: "small muted mn-cat-by" }, by.map(([l, n]) => `${n} ${l.toLowerCase()}`).join(", ")));
    })) : h("span", { class: "small muted" }, "No tracks yet."),
    M.full.data ? (flagged.length ? h("div", { role: "list" }, flagged.slice(0, SHOWN).map((p) => listRow({
      key: `f:${p.id}`, cls: "mn-flag",
      main: { run: () => goTrack(p.id), kids: [statusChip(p.status), rowText(str(p.name), h("span", { class: "mn-why" }, str(p.reason) || "No reason given"))] },
      menu: () => [{ label: "Show track", icon: "target", run: () => goTrack(p.id) }, ...pathMenu(p.path)],
    }))) : h("p", { class: "small muted mn-flat" }, "Nothing is drifting or waiting on you."))
      : M.full.err ? fullErr() : skeleton(3),
    flagged.length > SHOWN ? h("button", { class: "linkbtn small mn-flat", onclick: () => goTracks({ status: "drifting" }) }, `${flagged.length - SHOWN} more in R&D`) : null);
}
/** The summary carries ladder_done etc., the full payload a ladder object. */
const ladderNums = (c) => { const l = obj(c.ladder); return { done: l.done ?? c.ladder_done, total: l.total ?? c.ladder_total ?? "?", overdue: l.overdue ?? c.ladder_overdue }; };

// =====================================================================
// Held: what the checks kept off the list, and why
// =====================================================================
function buildHeld() {
  const st = { q: "" };
  const list = h("div", { class: "mn-list" });
  const count = h("span", { class: "bx-sec-trail" });
  const el = h("div", { class: "bx-pane mn-pane" },
    h("div", { class: "bx-toolbar" }, btn("Today", "", () => activate("overview"), "ghost small", { "aria-label": "Back to Today" }),
      h("h3", { class: "bx-inline-title" }, "Held back"), searchBox("Search held items", "", (v) => { st.q = v; draw(); }), h("span", { class: "bx-grow" }), count),
    h("p", { class: "small muted mn-flat" }, "These did not pass the checks for your list. Keep one to move it there anyway."), list);
  arrowNav(el);
  const draw = () => {
    const gate = fullGate();
    if (gate) { put(list, gate); count.textContent = ""; return; }
    const all = arr(full().held), q = st.q.trim().toLowerCase();
    const hit = all.filter((a) => !q || `${a.title} ${a.org} ${a.reason} ${a.why}`.toLowerCase().includes(q));
    count.textContent = plural(hit.length, "item");
    const names = [...VERDICT, ...[...new Set(hit.map((a) => str(a.verdict)))].filter((v) => !VERDICT.some((x) => x[0] === v)).map((v) => [v, v || "Other", ""])];
    repaint(list, staleNote(),
      names.map(([v, label, about]) => [v, label, about, hit.filter((a) => str(a.verdict) === v)]).filter((g) => g[3].length).map(([, label, about, rows]) =>
        card(label, "mn-heldgroup", secHead(label, nfmt(rows.length)), about ? h("p", { class: "small muted mn-flat" }, about) : null, h("div", { role: "list" }, rows.map(heldRow)))),
      hit.length ? null : emptyState("check", all.length ? "No held items match" : "Nothing is held back", all.length ? `Nothing matches "${st.q}".` : "Every item has passed its checks or been ruled out."));
  };
  return { el, draw };
}
function heldRow(a) {
  const web = isWeb(a.url);
  return listRow({
    key: `h:${a.id}`, cls: "mn-attn",
    main: { kids: [h("span", { class: "mn-kind" }, icon(KIND_IC[a.kind] || "dot")),
      h("span", { class: "mn-row-text" }, h("span", { class: "mn-title mn-wrap" }, str(a.title) || "Untitled"),
        h("span", { class: "mn-sub" }, [KIND_LABEL[a.kind] || str(a.kind), str(a.org)].filter(Boolean).join(" · ")),
        a.reason || a.why ? h("span", { class: "mn-why" }, str(a.reason || a.why)) : null),
      dueChip(a.due)] },
    acts: [web ? iconBtn(`Open ${hostOf(a.url)}`, "open", () => openLink(a.url), "L") : null,
      btn("Keep", "plus", () => rowAct(a, "keep"), "small", { title: "Move this to your list (K)", "aria-label": `Keep: ${str(a.title)}` })],
    keys: { k: () => rowAct(a, "keep"), ...(web ? { l: () => openLink(a.url) } : {}) },
    menu: () => [{ label: "Keep", icon: "plus", hint: "K", run: () => rowAct(a, "keep") }, web ? { label: "Open link", icon: "open", hint: "L", run: () => openLink(a.url) } : null,
      { label: "Copy title", icon: "copy", run: () => copyText(str(a.title)) }],
    detail: () => [...vetFacts(a), a.action ? h("p", { class: "mn-next" }, h("b", {}, "Next: "), str(a.action)) : null],
  });
}

// =====================================================================
// R&D: tracks by category, then unfiled folders, papers and dossiers
// =====================================================================
const STATUS_RANK = Object.keys(STATUS);
function buildTracks() {
  const list = h("div", { class: "mn-list" });
  const count = h("span", { class: "bx-sec-trail" });
  const tracks = () => arr(full().projects);
  const search = searchBox("Search tracks", trackF.q, (v) => { trackF.q = v; draw(); });
  const statusSeg = segCtl(() => [["all", `All ${tracks().length}`], ...STATUS_RANK.map((s) => [s, tracks().filter((p) => p.status === s).length, STATUS[s][0]]).filter((x) => x[1] || trackF.status === x[0]).map(([s, n, l]) => [s, `${l} ${n}`])],
    () => trackF.status, (v) => { trackF.status = v; draw(); }, "Status");
  const sortSeg = segCtl(() => [["recent", "Recent"], ["status", "Status"], ["due", "Milestone"], ["name", "Name"]], () => trackF.sort, (v) => { trackF.sort = v; draw(); }, "Sort tracks");
  const el = h("div", { class: "bx-pane mn-pane" },
    h("div", { class: "bx-toolbar" }, search, sortSeg, h("span", { class: "bx-grow" }), count),
    h("div", { class: "bx-toolbar mn-filters" }, statusSeg), list,
    h("p", { class: "small muted bx-foot" }, "↑ ↓ move · Enter details · A continue with agent · C new chat here · O open folder · G show in graph"));
  arrowNav(el);
  const recent = (a, b) => num(b.last) - num(a.last);
  const SORT = {
    recent, name: (a, b) => str(a.name).localeCompare(str(b.name)),
    status: (a, b) => STATUS_RANK.indexOf(a.status) - STATUS_RANK.indexOf(b.status) || recent(a, b),
    due: (a, b) => str(a.due || "9999").localeCompare(str(b.due || "9999")) || recent(a, b),
  };
  const draw = () => {
    statusSeg.draw();
    const gate = fullGate();
    if (gate) { put(list, gate); count.textContent = ""; return; }
    const q = trackF.q.trim().toLowerCase(), all = tracks();
    const hit = all.filter((p) => (trackF.status === "all" || p.status === trackF.status)
      && (!q || `${p.name} ${p.desc} ${p.field} ${catOf(p)} ${p.stage} ${p.next} ${p.reason} ${arr(p.aliases).join(" ")}`.toLowerCase().includes(q)));
    count.textContent = `${hit.length} of ${all.length}`;
    const filtering = q || trackF.status !== "all";
    repaint(list, staleNote(),
      catOrder().map((c) => [c, hit.filter((p) => catOf(p) === c).sort(SORT[trackF.sort])]).filter((g) => g[1].length)
        .map(([c, ps]) => group(c, ps.length, ((n) => (n ? `${n} moving` : ""))(ps.filter((p) => p.status === "moving").length), filtering, () => h("div", { role: "list" }, ps.map(trackRow)), themeVar(c))),
      hit.length ? null : emptyState("search", all.length ? "No tracks match" : "No R&D tracks yet", all.length ? "Try another status or search." : "Tracks are defined in ~/.helm/mission/tracks.json on the box."),
      filtering ? null : [unfiledCard(), papersCard(), dossiersCard()]);
  };
  const sync = () => { search.value = trackF.q; sortSeg.draw(); draw(); };
  return { el, draw, sync };
}
/** Collapsible group; which ones are shut is remembered. `force` keeps it open while filtering. */
function group(name, n, meta, force, body, color = null) {
  const shut = !force && arr(settings.get("missionCollapsed")).includes(name);
  return h("section", { class: "mn-group", style: { "--c": color || "var(--text3)" }, "aria-label": name },
    h("div", { "data-key": `g:${name}` }, h("button", { class: "mn-group-head", "aria-expanded": String(!shut), "data-nav": "", onclick: () => {
      const c = new Set(arr(settings.get("missionCollapsed")));
      if (c.has(name)) c.delete(name); else c.add(name);
      settings.set("missionCollapsed", [...c]); render();
    } }, icon(shut ? "chevron" : "down"), color ? h("i", { class: "mn-theme-dot" }) : null, h("b", {}, name), h("span", { class: "mn-count" }, n), meta ? h("span", { class: "small muted mn-group-meta" }, meta) : null)),
    shut ? null : body());
}
/** A track's agent: the chat when one is working on it, and what the button does. */
function trackAgent(p) {
  const c = chatText(p.chat), live = !!c && c.live, busy = starting.has(`t:${p.id}`);
  return { c, live, busy, label: live ? "Open chat" : "Continue with agent", ic: live ? "chat" : "send", run: live ? () => showChat(p.chat) : () => continueTrack(p) };
}
function trackRow(p) {
  const ag = trackAgent(p), name = str(p.name) || "Unnamed track";
  const keys = { a: ag.run, g: () => goGraph(`p:${p.id}`), ...(p.path ? { c: () => newChatHere(p.path), o: () => openFolderInFiles(p.path) } : {}) };
  return listRow({
    key: `t:${p.id}`, cls: "mn-track", keys,
    main: { kids: [
      h("span", { class: "mn-track-status" }, statusChip(p.status)),
      h("span", { class: "mn-row-text" }, h("span", { class: "mn-title" }, str(p.name) || "Unnamed track", p.field ? h("span", { class: "mn-field" }, str(p.field)) : null),
        h("span", { class: "mn-why" }, str(p.reason) || "No reason given"),
        p.next ? h("span", { class: "mn-next" }, h("b", {}, "Next: "), str(p.next)) : null),
      h("span", { class: "mn-track-side" }, p.stage ? chip(str(p.stage), "", p.stage_guessed ? "Stage guessed from the folder" : "Stage") : null, dueChip(p.due), ag.live ? chatChip(ag.c) : null),
      spark(p.weeks),
      h("span", { class: "mn-when", title: p.last ? `Last activity ${fullDate(p.last)}` : "No activity seen" }, age(p.last))] },
    acts: [h("button", { class: "btn ghost small mn-icon-btn", disabled: ag.busy, title: `${ag.label} (A)`, "aria-label": `${ag.label}: ${name}`, onclick: ag.run }, icon(ag.ic)),
      p.path ? iconBtn(`New chat in ${str(p.name)}`, "plus", () => newChatHere(p.path), "C") : null, iconBtn(`Show ${str(p.name)} in the graph`, "graph", () => goGraph(`p:${p.id}`), "G")],
    menu: () => [{ label: ag.label, icon: ag.ic, hint: "A", disabled: ag.busy, run: ag.run }, ...pathMenu(p.path), { label: "Show in graph", icon: "graph", hint: "G", run: () => goGraph(`p:${p.id}`) }],
    detail: () => trackDetail(p),
  });
}
function trackDetail(p) {
  const recent = arr(p.recent), needs = arr(p.needs), paths = [...new Set([p.path, ...arr(p.paths)].filter(Boolean).map((x) => str(x).replace(/\/\.(?=\/|$)/g, "")))];
  const stages = arr(full().stages), at = Number.isInteger(p.stage_index) ? p.stage_index : -1;
  const papers = arr(full().papers).filter((x) => x.track === p.id);
  const ag = trackAgent(p), name = str(p.name) || "this track";
  return [
    p.desc ? h("p", { class: "mn-body-text" }, str(p.desc)) : null,
    h("div", { class: "mn-detail-acts mn-track-agent" },
      btn(ag.busy ? "Starting…" : ag.label, ag.busy ? null : ag.ic, ag.run, "small primary", { disabled: ag.busy, title: `${ag.label} (A)`, "aria-label": `${ag.label}: ${name}` }),
      ag.c ? chatChip(ag.c) : null,
      ag.c && !ag.live ? btn("Open last chat", "chat", () => showChat(p.chat), "ghost small") : null,
      ag.live ? null : h("span", { class: "small muted" }, p.next ? "An agent picks up the next step in this track's folder." : "An agent picks up where this track stands, in its folder.")),
    at >= 0 && stages.length ? h("ol", { class: "mn-steps", "aria-label": `Stage: ${str(p.stage)}` }, stages.map((s, i) => h("li", { class: i < at ? "past" : i === at ? "now" : "", "aria-current": i === at ? "step" : null }, h("i", {}), str(s)))) : null,
    p.stage_guessed ? h("p", { class: "small muted mn-flat" }, "The stage is a guess from the folder contents.") : null,
    h("div", { class: "mn-cols" },
      h("div", {}, h("h4", {}, "Recent work"), recent.length ? h("ul", { class: "mn-plain" }, recent.map((r) => h("li", {}, h("span", { class: "mn-when", title: fullDate(r.at) }, age(r.at)), h("span", {}, str(r.text)), r.kind ? h("span", { class: "small muted" }, str(r.kind)) : null)))
        : h("p", { class: "small muted mn-flat" }, "Nothing recorded lately.")),
      h("div", {}, h("h4", {}, "Needs from you"), needs.length ? h("ul", { class: "mn-plain" }, needs.map((n) => h("li", {}, h("span", {}, str(n.text)), dueChip(n.due)))) : h("p", { class: "small muted mn-flat" }, "Nothing."),
        facts([["Tasks", num(p.tasks_total) ? `${nfmt(num(p.tasks_done))} of ${nfmt(p.tasks_total)} done` : ""], ["Commits", p.git ? `${nfmt(num(p.commits30))} in 30 days, ${nfmt(num(p.commits))} in all` : ""],
          ["Last commit", num(p.commit) ? since(p.commit, age(p.commit)) : ""], ["Milestone", p.due ? `${p.due} (${dueText(p.due)})` : ""], ["Papers", papers.map((x) => str(x.title)).join("; ")]]))),
    paths.length ? h("div", { class: "mn-paths" }, h("h4", {}, "Folders"), paths.map((x) => h("div", { class: "mn-path" }, h("span", { class: "mono small" }, tilde(x)),
      h("span", { class: "mn-acts" }, btn("New chat here", "plus", () => newChatHere(x)), btn("Open folder", "folder", () => openFolderInFiles(x), "ghost small"))))) : null,
    trackNotebooks(p.id)];
}
function unfiledCard() {
  const u = arr(full().unfiled);
  return u.length ? group("Unfiled folders", u.length, "not on any track yet", false, () => [
    h("p", { class: "small muted mn-hint" }, "New folders with no track. File them, or rule them out, in ~/.helm/mission/tracks.json."),
    h("div", { role: "list" }, u.map((x) => folderRow({ title: str(x.name), sub: tilde(str(x.path)), path: x.path })))]) : null;
}
function papersCard() {
  const papers = arr(full().papers);
  const stages = [...new Set([...arr(full().stages), ...papers.map((p) => str(p.stage) || "No stage")])];
  const of = (s) => papers.filter((p) => (str(p.stage) || "No stage") === s).sort((a, b) => num(b.last) - num(a.last));
  return group("Papers and manuscripts", papers.length, "", false, () => [
    papers.length ? h("ol", { class: "mn-pipeline" }, stages.map((s) => { const n = of(s).length; return h("li", { class: n ? "has" : "" }, h("b", {}, n), h("span", {}, s)); })) : h("p", { class: "small muted mn-hint" }, "No papers found."),
    h("div", { role: "list" }, stages.flatMap(of).map((p) => folderRow({
      title: str(p.title) || "Untitled", sub: [str(p.stage), trackName(p.track) || str(p.project), p.files != null ? plural(p.files, "file") : "", tilde(str(p.path))].filter(Boolean).join(" · "),
      last: p.last, path: p.path, chips: p.inferred ? [chip("stage guessed", "", "Stage guessed from the folder")] : [],
    })))]);
}
function dossiersCard() {
  const ds = arr(full().dossiers).sort((a, b) => num(b.last) - num(a.last));
  return ds.length ? group("Application dossiers", ds.length, "", false, () => h("div", { role: "list" }, ds.map((d) => folderRow({
    title: str(d.name).replace(/-/g, " ") || "Untitled", sub: [str(d.cat).replace(/-/g, " "), d.files != null ? plural(d.files, "file") : "", tilde(str(d.path))].filter(Boolean).join(" · "), last: d.last, path: d.path,
  })))) : null;
}
function folderRow({ title, sub, last = null, path, chips = [] }) {
  const open = () => openFolderInFiles(path);
  return listRow({
    key: `d:${path || title}`, main: { run: open, kids: [rowText(title, sub), chips, last != null ? h("span", { class: "mn-when", title: fullDate(last) }, age(last)) : null] },
    keys: { o: open }, menu: path ? () => pathMenu(path) : null,
    acts: path ? [iconBtn(`Open folder ${title}`, "folder", open, "O")] : [],
  });
}

// =====================================================================
// Opportunities and job applications share one filterable list
// =====================================================================
const OPEN_STAGES = new Set(["needs", "todo", "drafted", "overdue"]);
const isOpen = (o) => OPEN_STAGES.has(o.stage) && !o.dropped;
const STAGE_F = [
  ["open", "Open", isOpen], ["needs", "Waiting on you", (o) => o.stage === "needs"],
  ["due30", "Due in 30 days", (o) => { const n = daysLeft(o.deadline); return isOpen(o) && n != null && n >= 0 && n <= 30; }],
  ["todo", "To do", (o) => o.stage === "todo"], ["drafted", "Drafted", (o) => o.stage === "drafted"], ["overdue", "Overdue", (o) => o.stage === "overdue"],
  ["submitted", "Submitted", (o) => o.stage === "submitted"], ["progress", "In progress", (o) => o.outcome === "progress"], ["won", "Won", (o) => o.outcome === "won"], ["lost", "Not selected", (o) => o.outcome === "lost"],
  ["closed", "Closed", (o) => o.stage === "closed"], ["all", "All", () => true],
];
const stageOk = (id) => (STAGE_F.find((s) => s[0] === id) || STAGE_F[0])[2];
const areaOf = (o) => (o.area === "job" || (!o.area && (o.src === "jobs" || o.src === "campaign")) ? "job" : "opportunity");
function oppList(area) {
  const F = oppF[area];
  const list = h("div", { class: "mn-list", role: "list" });
  const more = h("div", {});
  const count = h("span", { class: "bx-sec-trail" });
  const set = (k) => (v) => { F[k] = v; F.max = PAGE; draw(); };
  const base = () => arr(full().opps).filter((o) => areaOf(o) === area && (F.dropped || !o.dropped));
  const search = searchBox(area === "job" ? "Search job applications" : "Search opportunities", F.q, set("q"));
  const pass = (o, skip) => (skip === "stage" || stageOk(F.stage)(o)) && (skip === "src" || F.src === "all" || o.src === F.src) && (skip === "group" || F.group === "all" || str(o.group) === F.group);
  const tally = (skip, test) => base().filter((o) => pass(o, skip) && test(o)).length;
  const stageSeg = segCtl(() => STAGE_F.map(([id, l, test]) => [id, l, tally("stage", test)]).filter(([id, , n]) => n || id === F.stage || id === "open" || id === "all").map(([id, l, n]) => [id, `${l} ${n}`]), () => F.stage, set("stage"), "Stage");
  const names = (k, label) => { const v = [...new Set(base().map((o) => str(o[k])).filter(Boolean))]; if (F[k] !== "all" && !v.includes(F[k])) v.push(F[k]); return v.map((x) => [x, `${label(x)} (${tally(k, (o) => str(o[k]) === x)})`]); };
  const srcSel = selectCtl(() => [["all", "All sources"], ...names("src", (x) => SRC[x] || x)], () => F.src, set("src"), "Source");
  const groupSel = area === "job" ? null : selectCtl(() => [["all", "All groups"], ...names("group", (x) => x)], () => F.group, set("group"), "Group");
  const sortSeg = segCtl(() => [["deadline", "Deadline"], ["score", "Fit"], ["title", "Title"]], () => F.sort, set("sort"), "Sort");
  const dropped = toggleCtl("Show dropped", () => F.dropped, set("dropped"));
  const el = h("div", { class: "mn-opplist" },
    h("div", { class: "bx-toolbar" }, search, groupSel, srcSel, sortSeg, dropped, h("span", { class: "bx-grow" }), count),
    h("div", { class: "bx-toolbar mn-filters" }, stageSeg), list, more,
    h("p", { class: "small muted bx-foot" }, "↑ ↓ move · Enter details · L open link · O open folder"));
  const draw = () => {
    [stageSeg, srcSel, groupSel, sortSeg].forEach((c) => c && c.draw());
    const q = F.q.trim().toLowerCase();
    const hit = base().filter((o) => pass(o) && (!q || `${o.title} ${o.org} ${o.kind} ${o.group} ${o.note} ${o.amount} ${o.folder}`.toLowerCase().includes(q)));
    const dl = (o) => { const n = daysLeft(o.deadline); return n == null ? 1e6 : n < 0 && !isOpen(o) ? 1e5 - n : n; }; // finished items with old dates sink
    hit.sort(F.sort === "title" ? (a, b) => str(a.title).localeCompare(str(b.title))
      : F.sort === "score" ? (a, b) => num(b.score) - num(a.score) || dl(a) - dl(b)
        : (a, b) => dl(a) - dl(b) || num(b.score) - num(a.score));
    count.textContent = `${hit.length} shown`;
    repaint(list, hit.length ? hit.slice(0, F.max).map(oppRow) : emptyState("inbox", "Nothing matches", "Try another stage, group or search."));
    put(more, hit.length > F.max ? btn(`Show ${Math.min(PAGE, hit.length - F.max)} more of ${hit.length - F.max}`, "down", () => { F.max += PAGE; draw(); }, "ghost small") : null);
  };
  const sync = () => { search.value = F.q; dropped.querySelector("input").checked = F.dropped; draw(); };
  return { el, draw, sync };
}
const fitCls = (f) => (/high/i.test(f) ? "ok" : /amber|moderate/i.test(f) ? "warn" : "");
const oppFolder = (o) => (o.folder ? `${CAREER}/${str(o.folder).replace(/^\/+/, "")}` : null);
function oppRow(o) {
  const folder = oppFolder(o), web = isWeb(o.url), out = OUTCOME[o.outcome];
  return listRow({
    key: `o:${o.src}:${o.id}`, cls: `mn-opp${o.dropped ? " dropped" : ""}`,
    main: { kids: [
      h("span", { class: "mn-due" }, isOpen(o) || o.stage === "overdue" ? dueChip(o.deadline, str(o.deadline_note)) || chip("no deadline") : chip(str(o.when || o.deadline).slice(0, 10) || "no date", "", str(o.when || o.deadline))),
      rowText(str(o.title) || "Untitled", [str(o.org), o.kind && o.kind !== "unknown" ? str(o.kind) : "", str(o.amount)].filter(Boolean).join(" · ") || SRC[o.src] || str(o.src)),
      h("span", { class: "mn-opp-chips" },
        o.group && areaOf(o) !== "job" ? chip(str(o.group)) : null,
        out ? chip(out[0], out[1]) : chip(STAGE[o.stage] || str(o.stage) || "No stage", o.stage === "overdue" ? "bad" : o.stage === "needs" ? "warn" : ""),
        o.fit ? chip(num(o.score) ? `${o.fit} ${Math.round(o.score)}` : str(o.fit), fitCls(o.fit), "Fit") : null,
        o.dropped ? chip("dropped") : null)] },
    acts: [web ? iconBtn("Open link", "open", () => openLink(o.url), "L") : h("span", { class: "mn-icon-gap" }), folder ? iconBtn("Open folder", "folder", () => openFolderInFiles(folder), "O") : h("span", { class: "mn-icon-gap" })],
    keys: { ...(web ? { l: () => openLink(o.url) } : {}), ...(folder ? { o: () => openFolderInFiles(folder) } : {}) },
    menu: () => [
      web ? { label: "Open link", icon: "open", hint: "L", run: () => openLink(o.url) } : null,
      web ? { label: "Copy link", icon: "link", run: () => copyText(o.url, "Link copied") } : null,
      ...pathMenu(folder), { label: "Copy title", icon: "copy", run: () => copyText(str(o.title)) }],
    detail: () => oppDetail(o),
  });
}
function oppDetail(o) {
  const folder = oppFolder(o), subs = arr(o.subs), out = OUTCOME[o.outcome];
  return h("div", { class: "mn-opp-detail" },
    facts([
      ["Next step", str(o.step)], ["Stage", STAGE[o.stage] || str(o.stage)], ["Outcome", out ? out[0] : ""], ["Organisation", str(o.org)],
      ["Kind", o.kind && o.kind !== "unknown" ? str(o.kind) : ""], ["Amount", str(o.amount)], ["Deadline", [str(o.deadline), str(o.deadline_note)].filter(Boolean).join(" · ")],
      ["When", str(o.when)], ["Fit", o.fit ? `${o.fit}${num(o.score) ? ` (${o.score})` : ""}` : ""], ["Source", SRC[o.src] || str(o.src)], ["Folder", folder ? tilde(folder) : ""]]),
    arr(o.flags).length ? h("div", { class: "mn-chips" }, arr(o.flags).map((f) => chip(str(f), "warn"))) : null,
    o.note ? h("p", { class: "mn-body-text" }, str(o.note)) : null,
    subs.length ? h("ul", { class: "mn-subs" }, subs.map((s) => h("li", { class: s.done ? "done" : "" }, s.done ? icon("check") : h("i", { class: "mn-todo", "aria-hidden": "true" }), h("span", {}, str(s.text))))) : null,
    isWeb(o.url) || folder ? h("div", { class: "mn-detail-acts" },
      isWeb(o.url) ? btn("Open link", "open", () => openLink(o.url)) : null,
      folder ? btn("Open folder", "folder", () => openFolderInFiles(folder)) : null) : null);
}

/** Pane with a dashboard on top and the filterable list under it. */
function dashPane(area, dash) {
  const top = h("div", { class: "mn-list" }), lister = oppList(area);
  const title = secHead(area === "job" ? "Job applications" : "All opportunities");
  title.classList.add("mn-listhead");
  const el = h("div", { class: "bx-pane mn-pane" }, top, title, lister.el);
  arrowNav(el);
  const draw = () => {
    const gate = fullGate();
    [title, lister.el].forEach((x) => x.classList.toggle("hidden", !!gate));
    if (gate) { put(top, gate); return; }
    repaint(top, staleNote(), dash((f) => { Object.assign(oppF[area], newOppF(), f); sync(true); }));
    lister.draw();
  };
  const sync = (scroll) => { if (!M.full.data) return; draw(); lister.sync(); if (scroll) title.scrollIntoView({ block: "start" }); };
  return { el, draw, sync };
}

function buildOpps() {
  return dashPane("opportunity", (show) => {
    const c = career("opps"), groups = arr(c.groups);
    const tile = (n, label, stage, tone) => stat(n, label, () => show({ stage }), tone);
    return [
      h("div", { class: "mn-stats six" }, tile(c.waiting, "waiting on you", "needs"), tile(c.due30, "due in 30 days", "due30"), tile(c.submitted, "submitted", "submitted"),
        tile(c.progress, "in progress", "progress"), tile(c.won, "won", "won"), tile(c.lost, "not selected", "lost")),
      h("div", { class: "mn-two" },
        card("Progress to goal", "", secHead("Progress to goal"), goalBar(c.campaign_submitted, c.goal, "campaign applications sent"),
          h("p", { class: "small muted mn-flat" }, `${plural(num(c.submitted), "application")} submitted in all, campaign included. ${nfmt(num(c.open))} still open.`),
          h("h4", {}, "Submitted per week"), weekChart(c.weeks, "Submissions")),
        card("By group", "", secHead("By group"), groups.length ? h("div", { class: "mn-tablewrap" }, h("table", { class: "mn-table" },
          h("thead", {}, h("tr", {}, ["Group", "Open", "Waiting", "Submitted", "Won"].map((x, i) => h("th", { scope: "col", class: i ? "right" : "" }, x)))),
          h("tbody", {}, groups.map((g) => h("tr", { "data-key": `og:${g.name}` }, h("th", { scope: "row" }, h("button", { class: "linkbtn", title: `List ${str(g.name)}`, onclick: () => show({ group: str(g.name), stage: "all" }) }, str(g.name))),
            [g.open, g.waiting, g.submitted, g.won].map((n) => h("td", { class: num(n) ? "" : "zero" }, nfmt(n)))))))) : emptyState("inbox", "No groups yet"))),
    ];
  });
}

// =====================================================================
// Jobs: applications, career ladder, upskilling, freelance, metrics
// =====================================================================
function buildJobs() {
  return dashPane("job", (show) => {
    const c = career("jobs"), l = ladderNums(c);
    const tile = (n, label, stage) => stat(n, label, () => show({ stage }));
    return [
      h("div", { class: "mn-stats six" }, tile(c.waiting, "waiting on you", "needs"), tile(c.drafted, "drafted", "drafted"), tile(c.matches, "new matches", "todo"), tile(c.submitted, "submitted", "submitted"),
        stat(l.done == null ? null : `${l.done}/${l.total}`, "ladder steps done"), stat(l.overdue, "steps overdue", null, num(l.overdue) ? "bad" : "")),
      h("div", { class: "mn-two" },
        card("Applications", "", secHead("Applications"), goalBar(c.campaign_submitted, c.goal, "campaign applications sent"), h("h4", {}, "Submitted per week"), weekChart(c.weeks, "Job applications"),
          arr(c.sources).length ? [h("h4", {}, "Submitted by source"), h("ul", { class: "mn-kv" }, arr(c.sources).map((s) => h("li", {}, h("span", {}, str(s.name)), h("b", {}, nfmt(s.count)))))] : null),
        h("div", { class: "bx-col" }, upskillCard(arr(c.upskilling)), metricsCard(arr(c.metrics)))),
      ladderCard(obj(c.ladder)), freelanceCard(arr(c.freelance)),
    ];
  });
}
function ladderCard(l) {
  const steps = arr(l.steps), phases = [...new Set(steps.map((s) => str(s.phase) || "Steps"))];
  return card("Career ladder", "mn-ladder",
    secHead("Career ladder", steps.length ? `${nfmt(num(l.done))} of ${nfmt(l.total ?? steps.length)} done` : null),
    arr(l.status).length ? h("ul", { class: "mn-status-lines" }, arr(l.status).map((s) => h("li", {}, str(s)))) : null,
    phases.length ? phases.map((ph) => {
      const mine = steps.filter((s) => (str(s.phase) || "Steps") === ph);
      const done = mine.filter((s) => s.done).length, late = mine.filter((s) => s.overdue).length;
      const key = `ph:${ph}`, open = expanded.has(key) || (!expanded.has(`${key}:shut`) && (late > 0 || ph === phases.find((x) => steps.some((s) => (str(s.phase) || "Steps") === x && !s.done))));
      const flip = () => { expanded.delete(key); expanded.delete(`${key}:shut`); expanded.add(open ? `${key}:shut` : key); render(); };
      let group = "";
      return h("div", { class: "mn-phase", "data-key": key },
        h("button", { class: "mn-group-head", "data-nav": "", "aria-expanded": String(open), onclick: flip }, icon(open ? "down" : "chevron"), h("b", {}, ph), h("span", { class: "mn-count" }, `${done}/${mine.length}`), late ? chip(`${late} overdue`, "bad", null, "warn") : null,
          h("span", { class: "mn-goal mn-phase-bar", "aria-hidden": "true" }, h("i", { style: { width: `${(done / mine.length) * 100}%` } }))),
        open ? h("ul", { class: "mn-stepslist" }, mine.map((s) => {
          const head = s.group && s.group !== ph && s.group !== group ? h("li", { class: "mn-step-group" }, str(s.group)) : null;
          group = s.group;
          return [head, h("li", { class: `mn-step${s.done ? " done" : ""}${s.overdue ? " late" : ""}` }, s.done || s.overdue ? icon(s.done ? "check" : "warn") : h("i", { class: "mn-todo", "aria-hidden": "true" }),
            h("span", { class: "mn-step-text" }, h("span", {}, str(s.text)), s.proof ? h("span", { class: "mn-sub mn-wrap" }, `Proof: ${str(s.proof)}`) : null),
            s.decision && !s.done ? chip("your call", "warn", "This one is your decision") : null, s.done ? null : s.overdue ? chip(dueText(s.due) || "overdue", "bad", str(s.due)) : dueChip(s.due))];
        })) : null);
    }) : emptyState("arrowup", "No ladder steps yet"));
}
const UP = { overdue: ["Overdue", "bad"], planned: ["Planned", ""], later: ["Later", ""], done: ["Done", "ok"] };
function upskillCard(rows) {
  const rank = Object.keys(UP);
  const list = [...rows].sort((a, b) => rank.indexOf(a.state) - rank.indexOf(b.state) || str(a.due || "9").localeCompare(str(b.due || "9")));
  return card("Upskilling", "", secHead("Upskilling", rows.length ? `${rows.filter((r) => r.state === "done").length} of ${rows.length} done` : null),
    list.length ? h("ul", { class: "mn-plain" }, list.map((u) => h("li", { class: u.state === "done" ? "dim" : "" }, h("span", { class: "bx-grow" }, h("span", {}, str(u.title)), h("span", { class: "mn-sub mn-wrap" }, [str(u.track), str(u.hours) && (/^\d+(\.\d+)?$/.test(str(u.hours)) ? `${u.hours} h` : str(u.hours)), str(u.cost)].filter(Boolean).join(" · "))),
      u.state === "planned" || u.state === "overdue" ? dueChip(u.due) : null, u.state === "overdue" && u.due ? null : chip((UP[u.state] || [str(u.state) || "Planned"])[0], (UP[u.state] || ["", ""])[1])))) : emptyState("pages", "Nothing planned"));
}
function metricsCard(rows) {
  return card("Targets", "", secHead("Targets"), rows.length ? h("div", { class: "mn-tablewrap" }, h("table", { class: "mn-table text" }, h("thead", {}, h("tr", {}, ["Metric", "Start", "Target"].map((x) => h("th", { scope: "col" }, x)))),
    h("tbody", {}, rows.map((m) => h("tr", {}, h("th", { scope: "row" }, str(m.name)), h("td", {}, str(m.baseline) || "–"), h("td", {}, str(m.target) || "–")))))) : emptyState("target", "No targets set"));
}
function freelanceCard(rows) {
  return card("Freelance", "", secHead("Freelance", rows.length ? plural(rows.length, "platform") : null),
    rows.length ? h("div", { class: "mn-tablewrap" }, h("table", { class: "mn-table" }, h("thead", {}, h("tr", {}, ["Platform", "Submitted", "Waiting", "Pay", "Last"].map((x, i) => h("th", { scope: "col", class: i === 1 || i === 2 ? "right" : "left" }, x)))),
      h("tbody", {}, rows.map((r) => h("tr", {}, h("th", { scope: "row" }, str(r.name), r.note ? h("span", { class: "mn-sub mn-wrap" }, str(r.note)) : null), h("td", { class: num(r.submitted) ? "" : "zero" }, nfmt(num(r.submitted))), h("td", { class: num(r.waiting) ? "" : "zero" }, nfmt(num(r.waiting))),
        h("td", { class: "left" }, str(r.pay) || "–"), h("td", { class: "left" }, (typeof r.last === "number" ? age(r.last) : str(r.last)) || "–")))))) : emptyState("chat", "No freelance work tracked"));
}

// =====================================================================
// Graph: tracks, applications and notes, and why each pair is connected
// =====================================================================
const SVGNS = "http://www.w3.org/2000/svg";
function sv(tag, attrs = {}, ...kids) {
  const e = document.createElementNS(SVGNS, tag);
  for (const [k, v] of Object.entries(attrs)) if (v != null && v !== false) e.setAttribute(k, v);
  for (const k of kids.flat()) if (k != null) e.append(k.nodeType ? k : document.createTextNode(String(k)));
  return e;
}
const pairKey = (a, b) => (a < b ? `${a}\n${b}` : `${b}\n${a}`);
const themeOf = (n) => str(n.theme) || (n.type === "application" ? "Applications" : n.type === "note" ? "Notes" : "Other");
const shapeOf = (n) => (n.type === "application" ? "application" : n.type === "note" ? "note" : "track");
/** Clean the payload once: unique nodes, edges whose two ends exist, neighbours by id. */
function indexGraph(data) {
  const byId = new Map();
  for (const n of arr(data.nodes)) if (n.id && !byId.has(n.id)) byId.set(n.id, n);
  const good = (e) => e.a !== e.b && byId.has(e.a) && byId.has(e.b);
  const edges = arr(data.edges).filter(good), adj = new Map([...byId.keys()].map((id) => [id, []]));
  for (const e of edges) { adj.get(e.a).push([e.b, e]); adj.get(e.b).push([e.a, e]); }
  return { byId, nodes: [...byId.values()], edges, suggested: arr(data.suggested).filter(good), adj };
}
/** Force layout. Positions in `old` are kept, so new data only nudges what is on screen. */
function layoutGraph(G, old) {
  const { nodes } = G, N = nodes.length, idx = new Map(nodes.map((n, i) => [n.id, i]));
  if (N && nodes.every((n) => old.has(n.id))) return old;
  const themes = [...new Set([...catOrder(), "Applications", "Notes", ...nodes.map(themeOf)])].filter((t) => nodes.some((n) => themeOf(n) === t));
  let seed = 7;
  const rnd = () => { seed = (seed * 16807) % 2147483647; return seed / 2147483647; };
  const ring = themes.length > 1 ? 60 + 15 * Math.sqrt(N) : 0, warm = nodes.filter((n) => old.has(n.id)).length > N / 2;
  const P = nodes.map((n) => {
    const a = (themes.indexOf(themeOf(n)) / themes.length) * Math.PI * 2 - Math.PI / 2, ax = Math.cos(a) * ring, ay = Math.sin(a) * ring;
    const was = old.get(n.id), near = warm && G.adj.get(n.id).map(([id]) => old.get(id)).find(Boolean), from = near || { x: ax, y: ay };
    return { x: was ? was.x : from.x + (rnd() - 0.5) * 160, y: was ? was.y : from.y + (rnd() - 0.5) * 160, ax, ay };
  });
  const E = G.edges.map((e) => [idx.get(e.a), idx.get(e.b)]);
  const deg = nodes.map((n) => Math.max(1, G.adj.get(n.id).length));
  const k = 46, k2 = k * k, CUT2 = (k * 4) ** 2;
  const steps = warm ? 60 : Math.round(200 * Math.min(1, (450 / Math.max(N, 1)) ** 2));
  let temp = warm ? 8 : 36;
  const cool = (0.6 / temp) ** (1 / Math.max(1, steps));
  const X = Float64Array.from(P, (p) => p.x), Y = Float64Array.from(P, (p) => p.y);
  const near = [], dx = new Float64Array(N), dy = new Float64Array(N);
  for (let it = 0; it < steps; it++) {
    dx.fill(0); dy.fill(0);
    if (it % 8 === 0) { // who is near whom changes slowly, so the full pair scan runs every eighth step
      near.length = 0;
      for (let i = 0; i < N; i++) for (let j = i + 1; j < N; j++) if ((X[i] - X[j]) ** 2 + (Y[i] - Y[j]) ** 2 < CUT2 * 1.4) near.push(i, j);
    }
    for (let n = 0; n < near.length; n += 2) {
      const i = near[n], j = near[n + 1];
      const ex = X[i] - X[j], ey = Y[i] - Y[j], d2 = Math.max(ex * ex + ey * ey, 0.01);
      if (d2 > CUT2) continue; // local repulsion only, so unlinked nodes don't drift off
      const f = k2 / d2;
      dx[i] += ex * f; dy[i] += ey * f; dx[j] -= ex * f; dy[j] -= ey * f;
    }
    for (const [a, b] of E) {
      const ex = X[a] - X[b], ey = Y[a] - Y[b], d = Math.sqrt(ex * ex + ey * ey) || 0.01;
      const f = d / k / Math.sqrt(Math.min(deg[a], deg[b])); // hubs don't collapse onto each other
      dx[a] -= ex * f; dy[a] -= ey * f; dx[b] += ex * f; dy[b] += ey * f;
    }
    for (let i = 0; i < N; i++) {
      dx[i] += (P[i].ax - X[i]) * 0.08; dy[i] += (P[i].ay - Y[i]) * 0.08;
      const d = Math.sqrt(dx[i] * dx[i] + dy[i] * dy[i]) || 1, m = Math.min(d, temp);
      X[i] += (dx[i] / d) * m; Y[i] += (dy[i] / d) * m;
    }
    temp = Math.max(0.6, temp * cool);
  }
  return new Map(nodes.map((n, i) => [n.id, { x: X[i], y: Y[i] }]));
}

function buildGraph() {
  const st = {
    q: "", sel: null, link: null, busy: false, pos: new Map(), vb: null, home: null, seen: null, err: null, moved: false,
    off: new Set(), linked: false, suggest: true, want: null,
  };
  let G = null, svg = null, nodeEls = new Map(), edgeEls = [], labelJob = 0, settle = 0, frame = 0;
  const stage = h("div", { class: "mn-graph-stage", tabindex: "0", role: "group", "aria-label": "Graph canvas. Arrow keys pan, plus and minus zoom, 0 fits everything. Use search to reach a node." });
  const panel = h("aside", { class: "mn-graph-panel", "aria-label": "Graph details" });
  const count = h("span", { class: "bx-sec-trail" });
  const legend = h("div", { class: "mn-legend", role: "group", "aria-label": "Show or hide" });
  const search = searchBox("Search the graph", "", (v) => { st.q = v; paint(); drawPanel(); });
  search.addEventListener("keydown", (e) => { if (e.key === "Enter") { const [m] = matches(); if (m) { e.preventDefault(); pick(m.id, true); } } });
  const connectBtn = btn("Connect", "link", () => setLink(st.link ? null : { a: st.sel, b: null, note: "" }), "small", { "aria-pressed": "false", title: "Link two nodes yourself" });
  const el = h("div", { class: "bx-pane mn-pane mn-graph-pane" },
    h("div", { class: "bx-toolbar" }, search, connectBtn,
      toggleCtl("Linked only", () => st.linked, (v) => { st.linked = v; paint(); }), toggleCtl("Suggestions", () => st.suggest, (v) => { st.suggest = v; paint(); }),
      h("span", { class: "bx-grow" }), count),
    legend,
    h("div", { class: "mn-graph-wrap" },
      h("div", { class: "mn-graph-box" }, stage, h("div", { class: "mn-zoom" }, iconBtn("Zoom in", "plus", () => zoom(0.7)), h("button", { class: "btn ghost small mn-icon-btn", title: "Zoom out", "aria-label": "Zoom out", onclick: () => zoom(1 / 0.7) }, "−"), iconBtn("Fit everything", "target", () => fit(), "0"))),
      panel));
  arrowNav(panel);

  // ---------- what is visible ----------
  const degree = (id) => G.adj.get(id).length;
  const visible = (n) => !st.off.has(themeOf(n)) && (!st.linked || degree(n.id) > 0 || n.id === st.sel);
  const matches = () => {
    const q = st.q.trim().toLowerCase();
    if (!q || !G) return [];
    const at = (n) => str(n.label).toLowerCase().indexOf(q);
    return G.nodes.filter((n) => visible(n) && `${n.label} ${n.info} ${themeOf(n)}`.toLowerCase().includes(q))
      .sort((a, b) => (at(a) < 0) - (at(b) < 0) || at(a) - at(b) || degree(b.id) - degree(a.id));
  };
  const label = (id) => { const n = G && G.byId.get(id); return n ? str(n.label) || id : ""; };

  // ---------- view box ----------
  const setVB = () => {
    clearTimeout(settle); cancelAnimationFrame(frame); settle = 0;
    if (!svg || !st.vb) return;
    st.drawn = { ...st.vb }; svg.style.transform = "";
    svg.setAttribute("viewBox", `${st.vb.x} ${st.vb.y} ${st.vb.w} ${st.vb.h}`);
    const r = stage.getBoundingClientRect();
    if (!r.width) return;
    st.s = Math.max(st.vb.w / r.width, st.vb.h / r.height); // layout units per screen pixel
    svg.style.setProperty("--s", st.s.toFixed(3));
    if (!labelJob) labelJob = requestAnimationFrame(() => { labelJob = 0; labels(); });
  };
  // A wheel or drag only moves the drawn picture with a transform; it is redrawn once the gesture pauses.
  const moveVB = () => {
    const r = stage.getBoundingClientRect(), a = st.drawn, b = st.vb;
    if (!svg || !a || !r.width) return setVB();
    st.s = Math.max(b.w / r.width, b.h / r.height);
    const k = Math.max(a.w / r.width, a.h / r.height) / st.s, off = (p, len) => (a[p] + a[len] / 2 - b[p] - b[len] / 2) / st.s;
    svg.style.transform = `translate(${off("x", "w")}px, ${off("y", "h")}px) scale(${k})`;
    clearTimeout(settle); settle = -1; cancelAnimationFrame(frame);
    frame = requestAnimationFrame(() => { settle = setTimeout(setVB, 140); }); // counted from the painted frame, so slow frames never redraw mid-gesture
  };
  const fit = () => {
    const pts = G ? G.nodes.filter(visible).map((n) => st.pos.get(n.id)) : [];
    if (!pts.length) return;
    const xs = pts.map((p) => p.x), ys = pts.map((p) => p.y), m = 40, x = Math.min(...xs) - m, y = Math.min(...ys) - m;
    st.home = { x, y, w: Math.max(240, Math.max(...xs) - x + m), h: Math.max(200, Math.max(...ys) - y + m) };
    st.vb = { ...st.home }; st.moved = false; setVB();
  };
  const zoom = (f, at = null) => {
    if (!st.vb) return;
    const c = at || { x: st.vb.x + st.vb.w / 2, y: st.vb.y + st.vb.h / 2 };
    const w = Math.max(st.home.w / 14, Math.min(st.home.w * 3, st.vb.w * f)), k = w / st.vb.w;
    st.vb = { x: c.x - (c.x - st.vb.x) * k, y: c.y - (c.y - st.vb.y) * k, w, h: st.vb.h * k };
    st.moved = true; moveVB();
  };
  const pan = (px, py) => { if (!st.vb) return; st.vb.x += px * st.s; st.vb.y += py * st.s; st.moved = true; moveVB(); };
  const centre = (id) => {
    const p = st.pos.get(id);
    if (!p || !st.vb) return;
    const k = Math.min(1, (st.home.w * 0.45) / st.vb.w), w = st.vb.w * k, hh = st.vb.h * k;
    st.vb = { x: p.x - w / 2, y: p.y - hh / 2, w, h: hh }; st.moved = true; setVB();
  };
  new ResizeObserver(() => { if (st.moved || !G) setVB(); else fit(); }).observe(stage);
  stage.addEventListener("keydown", (e) => {
    if (e.ctrlKey || e.altKey || e.metaKey) return;
    const run = { ArrowLeft: () => pan(-60, 0), ArrowRight: () => pan(60, 0), ArrowUp: () => pan(0, -60), ArrowDown: () => pan(0, 60), "+": () => zoom(0.8), "=": () => zoom(0.8), "-": () => zoom(1.25), 0: fit }[e.key];
    if (run) { e.preventDefault(); run(); }
  });
  el.addEventListener("keydown", (e) => {
    if (e.key !== "Escape" || (!st.link && !st.sel && !st.q)) return;
    e.preventDefault();
    if (st.link) setLink(null);
    else if (st.q && e.target === search) { search.value = ""; st.q = ""; paint(); drawPanel(); }
    else select(null);
  });

  // ---------- drawing ----------
  const radius = (n) => (n.type === "application" || n.type === "note" ? 4 : 6) + Math.min(7, Math.sqrt(degree(n.id)) * 1.3);
  function drawSvg() {
    const f = (x) => x.toFixed(1), at = (id) => st.pos.get(id);
    const line = (e, cls, why) => {
      const a = at(e.a), b = at(e.b), xy = { x1: f(a.x), y1: f(a.y), x2: f(b.x), y2: f(b.y) };
      return { e, el: sv("g", { class: `mg-link ${cls}` }, sv("line", { class: "mg-hit", ...xy }), sv("line", { class: "mg-edge", ...xy }), sv("title", {}, `${label(e.a)} and ${label(e.b)}: ${why}`)) };
    };
    edgeEls = [...G.suggested.map((e) => line(e, "sug", `suggested, ${str(e.why)}`)), ...G.edges.map((e) => line(e, e.mine ? "mine" : "", str(e.why) || "linked"))];
    // tracks go last so their marks and names sit above everything else
    nodeEls = new Map([...G.nodes].sort((a, b) => (a.type === "track") - (b.type === "track")).map((n) => {
      const { x, y } = at(n.id), r = radius(n), d = r * 1.25;
      const shape = shapeOf(n) === "application" ? sv("rect", { x: f(-r * 0.9), y: f(-r * 0.9), width: f(r * 1.8), height: f(r * 1.8), rx: 1.5 })
        : shapeOf(n) === "note" ? sv("path", { d: `M0 ${f(-d)}l${f(d)} ${f(d)}l-${f(d)} ${f(d)}l-${f(d)} -${f(d)}z` }) : sv("circle", { r: f(r) });
      const flag = n.status === "drifting" || n.status === "waiting" ? sv("circle", { class: `mg-ring ${n.status}`, r: f(r + 4) }) : null;
      return [n.id, sv("g", { class: "mg-node", "data-id": n.id, transform: `translate(${f(x)} ${f(y)})`, style: `--c: ${themeVar(themeOf(n))}` },
        sv("g", { class: "mg-mark" }, sv("circle", { class: "mg-hit", r: f(Math.max(10, r + 4)) }), flag, shape),
        sv("text", { style: `--r: ${f(r + (flag ? 5 : 0))}` }, cut(str(n.label) || n.id, 34)), sv("title", {}, [str(n.label), n.status ? (STATUS[n.status] || [n.status])[0] : "", str(n.info)].filter(Boolean).join("\n")))];
    }));
    svg = sv("svg", { class: "mg-svg", preserveAspectRatio: "xMidYMid meet", "aria-hidden": "true" }, sv("g", {}, edgeEls.map((x) => x.el)), sv("g", {}, [...nodeEls.values()]));
    let drag = null;
    svg.addEventListener("pointerdown", (e) => {
      if (e.button !== 0) return;
      const g = e.target.closest(".mg-node");
      drag = { id: g && g.dataset.id, x: e.clientX, y: e.clientY, far: false };
    });
    svg.addEventListener("pointermove", (e) => {
      if (!drag) return;
      const mx = e.clientX - drag.x, my = e.clientY - drag.y;
      if (!drag.far && Math.hypot(mx, my) < 4) return;
      if (!drag.far) svg.setPointerCapture(e.pointerId); // only for a real drag, or a double-click would lose its node
      drag.far = true; drag.x = e.clientX; drag.y = e.clientY;
      svg.classList.add("panning"); pan(-mx, -my);
    });
    const end = (e) => {
      const d = drag; drag = null; svg.classList.remove("panning");
      if (settle) setVB();
      if (!d || d.far || e.type === "pointercancel") return;
      if (d.id) pick(d.id); else if (!st.link) select(null);
    };
    svg.addEventListener("pointerup", end);
    svg.addEventListener("pointercancel", end);
    svg.addEventListener("dblclick", (e) => { const g = e.target.closest(".mg-node"); if (g && !st.link) { const n = G.byId.get(g.dataset.id); if (n.type === "track") goTrack(n.ref || n.id.replace(/^p:/, "")); else openFolderInFiles(folderOf(n)); } });
    svg.addEventListener("contextmenu", (e) => { const g = e.target.closest(".mg-node"); if (g) contextMenu(e, nodeMenu(G.byId.get(g.dataset.id))); });
    svg.addEventListener("wheel", (e) => {
      e.preventDefault();
      if (!st.vb) return;
      const r = stage.getBoundingClientRect(), b = st.vb;
      zoom(Math.exp(Math.max(-0.5, Math.min(0.5, e.deltaY * 0.0015))), { x: b.x + b.w / 2 + (e.clientX - r.x - r.width / 2) * st.s, y: b.y + b.h / 2 + (e.clientY - r.y - r.height / 2) * st.s });
    }, { passive: false });
    put(stage, svg);
  }
  /** Classes only: visibility, highlight, search. The SVG itself is rebuilt only for new data. */
  function paint() {
    if (!svg || !G) return;
    const ends = st.link ? [st.link.a, st.link.b].filter(Boolean) : st.sel ? [st.sel] : [];
    const near = new Set(ends);
    if (!st.link && st.sel) for (const [id] of G.adj.get(st.sel) || []) near.add(id);
    const hits = new Set(matches().map((n) => n.id)), searching = !!st.q.trim();
    svg.classList.toggle("hl", near.size > 0 && !st.link);
    svg.classList.toggle("searching", searching && !near.size);
    svg.classList.toggle("linking", !!st.link);
    let shown = 0;
    for (const n of G.nodes) {
      const g = nodeEls.get(n.id), v = visible(n);
      shown += v;
      g.classList.toggle("off", !v); g.classList.toggle("on", near.has(n.id)); g.classList.toggle("sel", ends.includes(n.id)); g.classList.toggle("match", hits.has(n.id));
    }
    let lines = 0;
    for (const { e, el: g } of edgeEls) {
      const sug = g.classList.contains("sug"), v = visible(G.byId.get(e.a)) && visible(G.byId.get(e.b)) && (!sug || st.suggest);
      if (v && !sug) lines++;
      g.classList.toggle("off", !v); g.classList.toggle("on", ends.includes(e.a) || ends.includes(e.b));
    }
    count.textContent = `${plural(shown, "node")} · ${plural(lines, "link")}`;
    connectBtn.setAttribute("aria-pressed", String(!!st.link)); connectBtn.classList.toggle("primary", !!st.link);
    labels();
  }
  /** Greedy label placement in screen pixels: the most useful names first, none overlapping.
      Applications and notes are named only once zoomed in, selected or searched for. */
  function labels() {
    if (!svg || !G || !st.s) return;
    const boxes = [], v = st.vb, s = st.s;
    const score = (n) => { const c = nodeEls.get(n.id).classList; return (c.contains("sel") ? 4000 : 0) + (c.contains("match") ? 2000 : 0) + (c.contains("on") ? 1000 : 0) + (n.type === "track" ? 200 : 0) + degree(n.id); };
    const dim = svg.classList.contains("hl") || svg.classList.contains("searching");
    for (const [n, sc] of G.nodes.map((x) => [x, score(x)]).sort((a, b) => b[1] - a[1])) {
      const g = nodeEls.get(n.id), p = st.pos.get(n.id);
      let ok = !g.classList.contains("off") && p.x > v.x - v.w && p.x < v.x + 2 * v.w && p.y > v.y - v.h && p.y < v.y + 2 * v.h && !(dim && sc < 1000) && (sc >= 200 || s < 0.75);
      if (ok) {
        const x = p.x / s + radius(n) * Math.max(1, 1 / s) + 3, y = p.y / s, b = [x, y - 7, x + Math.min(34, str(n.label).length) * 6.2, y + 7];
        ok = sc >= 4000 || !boxes.some((o) => b[0] < o[2] && b[2] > o[0] && b[1] < o[3] && b[3] > o[1]);
        if (ok) boxes.push(b);
      }
      g.classList.toggle("lbl", ok);
    }
  }
  function drawLegend() {
    const themes = [...new Set([...catOrder(), "Applications", "Notes", ...G.nodes.map(themeOf)])].filter((t) => G.nodes.some((n) => themeOf(n) === t));
    const flagged = G.nodes.some((n) => n.status === "drifting" || n.status === "waiting");
    repaint(legend, themes.map((t) => {
      const mine = G.nodes.filter((n) => themeOf(n) === t);
      return h("span", { "data-key": `lg:${t}` }, h("button", { class: "mn-leg", style: { "--c": themeVar(t) }, "aria-pressed": String(!st.off.has(t)), title: `Show or hide ${t}`, onclick: () => { if (st.off.has(t)) st.off.delete(t); else st.off.add(t); drawLegend(); paint(); drawPanel(); } },
        h("i", { class: `mn-shape s-${shapeOf(mine[0])}` }), t, h("span", { class: "mn-count" }, mine.length)));
    }),
    flagged ? h("span", { class: "mn-leg-note" }, h("i", { class: "mn-ringkey drifting" }), "drifting", h("i", { class: "mn-ringkey waiting" }), "waiting on you") : null,
    h("span", { class: "mn-leg-note" }, h("i", { class: "mn-linekey mine" }), "your link", h("i", { class: "mn-linekey sug" }), "suggested"));
  }

  // ---------- selection and links ----------
  const folderOf = (n) => (n.type === "note" ? str(n.path).replace(/\/[^/]*$/, "") : str(n.path));
  const nodeMenu = (n) => [
    n.type === "track" ? { label: "Show track", icon: "target", run: () => goTrack(n.ref || n.id.replace(/^p:/, "")) } : null,
    { label: "Connect to…", icon: "link", run: () => setLink({ a: n.id, b: null, note: "" }) }, ...pathMenu(folderOf(n)).filter((x) => n.type === "track" || x.icon !== "plus")];
  function select(id, move = false) {
    if (id && !G) { st.want = id; return; } // asked for before the graph loaded
    if (id && !G.byId.has(id)) { toast("That is not in the graph", "bad"); id = null; }
    st.sel = id;
    if (id) st.off.delete(themeOf(G.byId.get(id)));
    drawLegend(); paint(); drawPanel();
    if (id && move) centre(id);
  }
  /** A click or a search hit: selects, or fills the next end of the link being made. */
  function pick(id, move = false) {
    if (!st.link) { select(id, move); return; }
    const l = st.link;
    if (id === l.a) l.a = null; else if (id === l.b) l.b = null; else if (!l.a) l.a = id; else l.b = id;
    if (st.q) { st.q = ""; search.value = ""; }
    paint(); drawPanel();
    if (l.a && l.b) panel.querySelector(".mn-link-note").focus(); else if (move) search.focus();
  }
  function setLink(l) { st.link = l; paint(); drawPanel(); if (l) search.focus(); else if (!el.contains(document.activeElement) || document.activeElement === document.body) connectBtn.focus(); }
  /** Run one change on the box, then fetch the graph again. Resolves to the reply, or null if it failed. */
  async function send(run) {
    if (st.busy) return null;
    st.busy = true; drawPanel();
    let r = null;
    try { r = (await run()) || {}; } catch (e) { fail(e); }
    if (r) await M.graph.load(true);
    st.busy = false; drawPanel();
    return r;
  }
  const post = (a, b, more) => change("POST", "/mission/links", { a, b, ...more });
  const remove = (id) => change("DELETE", `/mission/links/${enc(id)}`);
  async function saveLink() {
    const { a, b, note } = st.link;
    const r = await send(() => post(a, b, { note: note.trim() }));
    if (!r) return;
    st.link = null; select(a);
    undoToast("Linked", () => send(() => remove(r.id)));
  }
  async function accept(s) {
    const r = await send(() => post(s.a, s.b, { note: cut(s.why, 200) }));
    if (r) undoToast("Link added", () => send(() => remove(r.id)));
  }
  async function reject(s) {
    const r = await send(() => post(s.a, s.b, { reject: true }));
    // The box only forgets a rejection when the pair is linked, so undo links it and removes the link.
    if (r) undoToast("Suggestion rejected", () => send(async () => remove((await post(s.a, s.b, {})).id)));
  }
  async function unlink(e) {
    if (await send(() => remove(e.id))) undoToast("Link deleted", () => send(() => post(e.a, e.b, { note: str(e.why) })));
  }

  // ---------- side panel ----------
  const nodeBtn = (id, extra = null) => { const n = G.byId.get(id); return h("button", { class: "mn-node-btn", "data-nav": "", title: str(n.info) || null, onclick: () => pick(id, true) }, h("i", { class: `mn-shape s-${shapeOf(n)}`, style: { "--c": themeVar(themeOf(n)) } }), h("span", {}, label(id)), extra); };
  const pairRow = (key, e, why, ...acts) => h("li", { class: "mn-pair", "data-key": key }, h("div", { class: "mn-pair-ends" }, nodeBtn(e.a), nodeBtn(e.b)), why ? h("p", { class: "small muted" }, why) : null, h("div", { class: "mn-acts" }, acts));
  function linkForm() {
    const l = st.link, slot = (k, name) => h("div", { class: "mn-slot" }, h("span", { class: "small muted" }, name), l[k] ? nodeBtn(l[k], h("span", { class: "small muted" }, "clear")) : h("span", { class: "none small" }, "Click a node or search for one"));
    const note = h("input", { type: "text", class: "mn-link-note", maxlength: "200", placeholder: "Why they connect (optional)", "aria-label": "Why they connect", value: l.note, oninput: () => { l.note = note.value; }, onkeydown: (e) => { if (e.key === "Enter" && l.a && l.b) { e.preventDefault(); saveLink(); } } });
    return h("section", { class: "mn-side", "data-key": "form" }, h("h4", {}, "New link"), slot("a", "From"), slot("b", "To"), note,
      h("div", { class: "mn-detail-acts" }, btn("Save link", "check", saveLink, "primary small", { disabled: !l.a || !l.b || st.busy }), btn("Cancel", "", () => setLink(null), "ghost small")));
  }
  function nodeInfo(n) {
    const nb = [...G.adj.get(n.id)].sort((a, b) => !!b[1].mine - !!a[1].mine || label(a[0]).localeCompare(label(b[0])));
    const folder = folderOf(n);
    return h("section", { class: "mn-side" },
      h("div", { class: "mn-gi-head", "data-key": "sel" }, h("i", { class: `mn-shape s-${shapeOf(n)}`, style: { "--c": themeVar(themeOf(n)) } }), h("h4", { class: "bx-grow" }, label(n.id)), iconBtn("Clear selection", "x", () => select(null), "Esc")),
      h("div", { class: "mn-chips" }, chip(themeOf(n)), n.status ? statusChip(n.status) : null, num(n.last) ? h("span", { class: "small muted", title: fullDate(n.last) }, `active ${since(n.last, age(n.last))}`) : null),
      n.info ? h("p", { class: "mn-body-text" }, str(n.info)) : null,
      h("div", { class: "mn-detail-acts", "data-key": "acts" }, n.type === "track" ? btn("Show track", "target", () => goTrack(n.ref || n.id.replace(/^p:/, ""))) : null, folder ? btn("Open folder", "folder", () => openFolderInFiles(folder), "ghost small") : null, btn("Connect", "link", () => setLink({ a: n.id, b: null, note: "" }), "ghost small")),
      h("h4", {}, nb.length ? `Connected to ${nb.length}` : "No connections yet"),
      h("ul", { class: "mn-neigh" }, nb.map(([id, e]) => h("li", { "data-key": `nb:${id}:${e.id || str(e.why)}` }, h("div", { class: "mn-neigh-row" }, nodeBtn(id), e.mine && e.id ? iconBtn(`Delete your link to ${label(id)}`, "trash", () => unlink(e)) : null), h("p", { class: "small muted" }, e.mine ? "Your link: " : "", str(e.why) || "No reason given")))));
  }
  function drawPanel() {
    if (!G) { put(panel); return; }
    const found = matches(), sel = !st.link && st.sel ? G.byId.get(st.sel) : null, mine = G.edges.filter((e) => e.mine && e.id);
    const hubs = G.nodes.filter((n) => n.type === "track" && visible(n) && degree(n.id)).sort((a, b) => degree(b.id) - degree(a.id)).slice(0, 8);
    const nodeList = (title, list, extra) => h("section", { class: "mn-side" }, h("h4", {}, title), h("ul", { class: "mn-neigh tight" }, list.map((n) => h("li", { "data-key": `f:${n.id}` }, nodeBtn(n.id, extra && extra(n))))));
    const busy = st.busy ? { disabled: true } : {};
    repaint(panel,
      M.graph.err ? banner(`The last update failed: ${M.graph.err}`, "warn", btn("Retry", "", () => M.graph.load(true))) : null,
      st.link ? linkForm() : null,
      st.q.trim() ? (found.length ? nodeList(plural(found.length, "match", "matches"), found.slice(0, 30)) : h("p", { class: "small muted mn-flat" }, `Nothing matches "${st.q}".`)) : null,
      sel ? nodeInfo(sel) : null,
      !sel && !st.link && G.suggested.length ? h("section", { class: "mn-side" }, h("h4", {}, "Suggested links"), h("ul", { class: "mn-neigh" }, G.suggested.map((s) => pairRow(`sg:${pairKey(s.a, s.b)}`, s, str(s.why),
        btn("Accept", "check", () => accept(s), "small", { ...busy, "aria-label": `Accept link between ${label(s.a)} and ${label(s.b)}` }), btn("Reject", "x", () => reject(s), "ghost small", { ...busy, "aria-label": `Reject link between ${label(s.a)} and ${label(s.b)}` }))))) : null,
      !sel && !st.link && mine.length ? h("section", { class: "mn-side" }, h("h4", {}, "Your links"), h("ul", { class: "mn-neigh" }, mine.map((e) => pairRow(`my:${e.id}`, e, str(e.why), btn("Delete", "trash", () => unlink(e), "ghost small", { ...busy, "aria-label": `Delete link between ${label(e.a)} and ${label(e.b)}` }))))) : null,
      !sel && !st.link && !st.q.trim() && hubs.length ? nodeList("Most connected", hubs, (n) => h("span", { class: "mn-count" }, degree(n.id))) : null,
      !sel && !st.link ? h("p", { class: "small muted mn-flat" }, "Click a node to see its connections and why each one exists. Drag to pan, scroll to zoom.") : null);
  }

  const draw = () => {
    const d = M.graph.data;
    if (!d) {
      G = null; svg = null; count.textContent = ""; put(legend); put(panel);
      connectBtn.disabled = true;
      put(stage, h("div", { class: "mn-graph-msg" }, M.graph.err ? banner(`Couldn't load the graph: ${M.graph.err}`, "bad", btn("Retry", "refresh", () => { M.graph.load(true); render(); }))
        : h("div", { class: "bx-warming" }, h("span", { class: "spinner" }), "Loading the graph…")));
      return;
    }
    if (st.seen === d) { if (st.err !== M.graph.err) { st.err = M.graph.err; drawPanel(); } return; } // nothing new; leave the note being typed alone
    st.seen = d; st.err = M.graph.err; connectBtn.disabled = false;
    G = indexGraph(d);
    if (st.sel && !G.byId.has(st.sel)) st.sel = null;
    if (st.link) for (const k of ["a", "b"]) if (!G.byId.has(st.link[k])) st.link[k] = null;
    if (!G.nodes.length) { svg = null; put(legend); put(panel); count.textContent = ""; connectBtn.disabled = true; put(stage, emptyState("graph", "Nothing to connect yet", "Tracks, applications and notes appear here after the next build.")); return; }
    st.pos = layoutGraph(G, st.pos);
    drawSvg(); drawLegend();
    if (st.vb && st.moved) setVB(); else fit();
    paint(); drawPanel();
    if (st.want) { const id = st.want; st.want = null; select(id, true); }
  };
  return { el, draw, select: (id) => select(id, true) };
}

// ---------- shared with the Notebook tab ----------
const trackList = () => arr(full().projects);
export {
  arr, obj, num, str, plural, cut, age, fullDate, chip, banner, secHead, card, skeleton, emptyState, btn, iconBtn,
  searchBox, segCtl, arrowNav, repaint, undoToast, isWeb, hostOf, goTrack, trackList, render,
};
