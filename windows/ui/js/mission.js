// Helm for Windows: Mission, the box-wide dashboard (it used to be the
// standalone mission-control page). helmd serves it from /mission/*: a small
// summary (Needs-you queue, health, funnels) polled every minute for the nav
// badge, the full payload (projects, opportunities, papers, dossiers) fetched
// when a tab needs it, and the project graph fetched only when Graph opens.
// Every server string goes into the DOM as a text node (h() / textContent);
// nothing here builds HTML from strings.

import {
  api, h, icon, enc, toast, fail, loop, app, on, emit, registerView, provideCommands,
  ago, tilde, contextMenu, withMenu, copyText, put, invoke, settings,
} from "./core.js";
import { newSession } from "./sidebar.js";
import { openBox } from "./box.js";

const TABS = [["overview", "Overview", "target"], ["projects", "Projects", "folder"], ["opps", "Opportunities", "inbox"], ["research", "Research", "pages"], ["graph", "Graph", "graph"]];
const CAREER = "/root/application-career";
const SUMMARY_MS = 60_000, POLL_MS = 4_000, REFRESH_MAX_MS = 90_000;
const SRC = { checklist: "Checklist", grants: "Grants", jobs: "Jobs", campaign: "Campaign" };
const STAGE = { needs: "Needs you", todo: "To do", drafted: "Drafted", overdue: "Overdue", submitted: "Submitted", closed: "Closed" };
const KIND_IC = { checklist: "todo", grants: "inbox", jobs: "helpers", campaign: "send", task: "check", box: "cpu" };
const KIND_LABEL = { checklist: "Checklist", grants: "Grant", jobs: "Job", campaign: "Campaign", task: "To-do", box: "Box" };
const PRIO = [["high", "High"], ["medium", "Medium"], ["low", "Low"]];

// ---------- state ----------
const M = {
  sum: null, sumAt: 0, sumErr: null,
  full: null, fullP: null, fullErr: null,
  graph: null, graphP: null, graphErr: null,
  refreshing: false,
};
const ui = { root: null, tabs: null, body: null, fresh: null, tab: "overview", visible: false, panes: new Map(), stopTick: null };
const oppF = { stage: "open", src: "all", q: "", sort: "deadline", dropped: false };
const projF = { q: "", sort: "recent", live: false };
const expanded = new Set(); // Needs-you rows (and opportunity rows) that are open
let pollStop = null;

// ---------- small helpers ----------
const errText = (e) => String(e && e.message ? e.message : e);
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const pad2 = (n) => String(n).padStart(2, "0");
const localToday = () => { const d = new Date(); return `${d.getFullYear()}-${pad2(d.getMonth() + 1)}-${pad2(d.getDate())}`; };
const today = () => (M.full && M.full.today) || localToday();
const daysLeft = (iso) => {
  if (!iso || !/^\d{4}-\d{2}-\d{2}/.test(iso)) return null;
  return Math.round((Date.parse(`${iso.slice(0, 10)}T00:00:00Z`) - Date.parse(`${today()}T00:00:00Z`)) / 86_400_000);
};
/** Compact age for row columns: "16m", "5d", "3w", "4mo" (core ago() switches to a full date after a week). */
const age = (ts) => {
  if (!ts) return "–";
  const d = (Date.now() / 1000 - ts) / 86400;
  return d < 7 ? ago(ts) : d < 60 ? `${Math.floor(d / 7)}w` : d < 730 ? `${Math.floor(d / 30)}mo` : `${Math.floor(d / 365)}y`;
};
const nfmt = (n) => (n == null ? "–" : Number(n).toLocaleString());
const chip = (text, cls = "", title = null) => h("span", { class: `bx-chip ${cls}`, title }, text);
const banner = (text, kind = "warn", action = null) => h("div", { class: `bx-banner ${kind}` }, icon("warn"), h("span", { class: "bx-grow" }, text), action);
const secHead = (title, trail = null, extra = null) => h("div", { class: "bx-sec-head" }, h("h3", {}, title), extra, trail != null ? h("span", { class: "bx-sec-trail" }, trail) : null);
const skeleton = (n) => h("div", { class: "mn-skel" }, Array.from({ length: n }, () => h("div", { class: "bx-skel-row" })));
const emptyState = (ic, title, sub = "") => h("div", { class: "empty mn-empty" }, h("span", { class: "empty-ic" }, icon(ic)), h("b", {}, title), sub ? h("span", { class: "small" }, sub) : null);
function searchBox(placeholder, value, oninput) {
  const i = h("input", { type: "search", class: "bx-search", placeholder, spellcheck: "false", value, "aria-label": placeholder });
  i.addEventListener("input", () => oninput(i.value));
  return i;
}
/** Segmented control whose labels can change (counts); draw() re-renders. */
function segCtl(items, get, set, label) {
  const el = h("div", { class: "tabs bx-seg mn-seg", role: "radiogroup", "aria-label": label });
  el.draw = () => put(el, items().map(([id, text]) => h("button", {
    class: `tab${get() === id ? " active" : ""}`, role: "radio", "aria-checked": String(get() === id),
    onclick: () => { set(id); el.draw(); },
  }, text)));
  el.draw();
  return el;
}
function toggleCtl(label, get, set) {
  const cb = h("input", { type: "checkbox", checked: !!get(), onchange: () => set(cb.checked) });
  return h("label", { class: "bx-toggle" }, cb, label);
}
function dueChip(iso, note = "") {
  const n = daysLeft(iso);
  if (n == null) return note ? chip(note, "", note) : null;
  const text = n < 0 ? `${-n}d overdue` : n === 0 ? "today" : n === 1 ? "tomorrow" : `${n}d left`;
  return chip(text, n < 0 ? "bad" : n <= 7 ? "warn" : n <= 30 ? "" : "ok", `${iso}${note ? ` · ${note}` : ""}`);
}
const themeOrder = () => {
  const order = (M.full && M.full.theme_order) || [];
  const extra = [...new Set(((M.full && M.full.projects) || []).map((p) => p.theme))].filter((t) => t && !order.includes(t));
  return [...order, ...extra];
};
const themeIdx = (t) => { const i = themeOrder().indexOf(t); return i < 0 ? 7 : i % 8; };
const themeVar = (t) => `var(--mc-${themeIdx(t)})`;

/** Up/Down/Home/End move focus through [data-nav] rows; ArrowDown from a search box enters the list. */
function arrowNav(container) {
  container.addEventListener("keydown", (e) => {
    if (!["ArrowDown", "ArrowUp", "Home", "End"].includes(e.key) || e.altKey || e.ctrlKey) return;
    const t = e.target;
    const items = [...container.querySelectorAll("[data-nav]")].filter((x) => x.offsetParent);
    if (!items.length) return;
    if (t.matches("input, select, textarea")) {
      if (e.key === "ArrowDown" && t.type === "search") { e.preventDefault(); items[0].focus(); }
      return;
    }
    const cur = t.closest("[data-nav]");
    if (!cur) return;
    const i = items.indexOf(cur);
    const j = e.key === "Home" ? 0 : e.key === "End" ? items.length - 1 : i + (e.key === "ArrowDown" ? 1 : -1);
    if (j < 0) { const s = container.querySelector("input[type=search]"); if (s) { e.preventDefault(); s.focus(); } return; }
    if (items[j]) { e.preventDefault(); items[j].focus(); items[j].scrollIntoView({ block: "nearest" }); }
  });
}

// ---------- integration with the rest of Helm ----------
export async function openFolderInFiles(path) {
  if (!path) return;
  window.helmShowView("files");
  const { openFolder } = await import("./files.js");
  openFolder(path);
}
export function newChatHere(path) { if (path) newSession({ cwd: path }); }
/** Open a web link in the default browser (Rust open_url); copy it when that fails. */
export async function openLink(url) {
  if (!url) return;
  if (!/^https?:\/\//i.test(url)) { copyText(url, "Link copied"); return; }
  try { await invoke("open_url", { url }); }
  catch (e) { navigator.clipboard.writeText(url).then(() => toast("Couldn't open the browser; link copied", "bad"), () => fail(e)); }
}
function goBox(a) {
  window.helmShowView("box");
  openBox(/service/i.test(a && a.title) ? "services" : "dashboard");
}
function goOpps(f) {
  Object.assign(oppF, { q: "", dropped: false }, f);
  window.helmShowView("mission");
  activate("opps");
  const p = ui.panes.get("opps");
  if (p && p.sync) p.sync();
}

// ---------- data ----------
async function loadSummary() {
  try {
    const s = await api("GET", "/mission/summary", null, 30);
    const changed = !M.sum || M.sum.generated !== s.generated;
    M.sum = s; M.sumAt = Date.now() / 1000; M.sumErr = null;
    emit("mission-urgent", s.urgent || 0);
    if (changed) {
      if (M.full && M.full.generated !== s.generated) { M.full = null; if (ui.visible && ui.tab !== "overview") ensureFull(); }
      if (M.graph && M.graph.generated !== s.generated) { M.graph = null; if (ui.visible && ui.tab === "graph") ensureGraph(); }
    }
  } catch (e) {
    M.sumErr = errText(e);
    throw e;
  } finally { render(); }
}
function ensureFull(force = false) {
  if (M.full && !force) return Promise.resolve(M.full);
  if (M.fullP) return M.fullP;
  M.fullErr = null;
  M.fullP = api("GET", "/mission", null, 45).then((d) => { M.full = d; return d; },
    (e) => { M.fullErr = errText(e); return null; }).finally(() => { M.fullP = null; render(); });
  return M.fullP;
}
function ensureGraph() {
  if (M.graph) return Promise.resolve(M.graph);
  if (M.graphP) return M.graphP;
  M.graphErr = null;
  const gen = M.sum && M.sum.generated;
  M.graphP = api("GET", "/mission/graph", null, 45).then((g) => { M.graph = { ...g, generated: gen }; return M.graph; },
    (e) => { M.graphErr = errText(e); return null; }).finally(() => { M.graphP = null; render(); });
  return M.graphP;
}

export function startMissionPolling() {
  if (pollStop) return;
  pollStop = loop(loadSummary, SUMMARY_MS);
}
on("lock", () => { if (pollStop) { pollStop(); pollStop = null; } });

export async function refreshMission() {
  if (M.refreshing) return;
  const before = M.sum && M.sum.generated;
  M.refreshing = true; drawFresh();
  try {
    const r = await api("POST", "/mission/refresh", null, 20);
    if (r && r.ok === false) throw r.error || "Mission rebuild didn't start";
    const t0 = Date.now();
    let done = false;
    while (Date.now() - t0 < REFRESH_MAX_MS && app.unlocked) {
      await sleep(POLL_MS);
      try { await loadSummary(); } catch { /* keep polling */ }
      if (M.sum && M.sum.generated !== before && !M.sum.building) { done = true; break; }
    }
    if (done) { toast("Mission updated", "good"); if (ui.visible && ui.tab !== "overview") ensureFull(); }
    else if (app.unlocked) toast("Still rebuilding; Mission will update on its own");
  } catch (e) { fail(e); }
  finally { M.refreshing = false; drawFresh(); }
}

// ---------- Needs-you actions ----------
async function attnAct(a, action, days = 0) {
  const s = M.sum;
  if (s) {
    s.attention = (s.attention || []).filter((x) => x.id !== a.id);
    s.attention_hidden = (s.attention_hidden || 0) + 1;
    if (a.priority === "high") { s.urgent = Math.max(0, (s.urgent || 0) - 1); emit("mission-urgent", s.urgent); }
    render();
  }
  try {
    await api("POST", `/mission/attention/${enc(a.id)}/${action}${days ? `?days=${days}` : ""}`);
    const what = action === "dismiss" ? "Marked done" : `Snoozed for ${days === 1 ? "a day" : days === 7 ? "a week" : `${days} days`}`;
    toast(h("span", { class: "mn-toast" }, `${what}: ${a.title.length > 48 ? `${a.title.slice(0, 47)}…` : a.title}`,
      h("button", { class: "linkbtn", onclick: () => attnRestore(a.id) }, "Undo")));
  } catch (e) { fail(e); }
  loadSummary().catch(() => {});
}
async function attnRestore(id) {
  try { await api("POST", `/mission/attention/${enc(id)}/restore`); } catch (e) { fail(e); }
  loadSummary().catch(() => {});
}
async function restoreAll() {
  const any = ((M.sum && M.sum.attention) || [])[0];
  try { await api("POST", `/mission/attention/${enc(any ? any.id : "0000000000")}/restore-all`); toast("Restored every hidden item"); }
  catch (e) { fail(e); }
  loadSummary().catch(() => {});
}
function snoozeMenu(e, a) {
  contextMenu(e, [
    { label: "Snooze 1 day", icon: "snooze", run: () => attnAct(a, "snooze", 1) },
    { label: "Snooze 1 week", icon: "snooze", run: () => attnAct(a, "snooze", 7) },
  ]);
}

// ---------- view shell ----------
const BUILD = {
  overview: buildOverview, projects: buildProjects, opps: buildOpps, research: buildResearch, graph: buildGraph,
};
function activate(tab) {
  if (!BUILD[tab]) tab = "overview";
  ui.tab = tab;
  if (!ui.root) return;
  ui.tabs.querySelectorAll(".tab").forEach((b) => { const on = b.dataset.tab === tab; b.classList.toggle("active", on); b.setAttribute("aria-selected", String(on)); });
  let p = ui.panes.get(tab);
  if (!p) { p = BUILD[tab](); ui.panes.set(tab, p); ui.body.append(p.el); }
  ui.panes.forEach((x, k) => x.el.classList.toggle("hidden", k !== tab));
  if (tab !== "overview") ensureFull();
  if (tab === "graph") ensureGraph();
  render();
}
export function openMission(tab = "overview") { window.helmShowView("mission"); activate(tab); }

function render() {
  drawFresh();
  if (!ui.root) return;
  const p = ui.visible && ui.panes.get(ui.tab);
  if (p) { try { p.draw(); } catch (e) { console.error(e); } }
}

function drawFresh() {
  if (!ui.fresh) return;
  const s = M.sum;
  const building = M.refreshing || (s && s.building);
  const gen = s ? M.sumAt - (s.age || 0) : 0;
  const mins = s ? Math.max(0, Math.round((Date.now() / 1000 - gen) / 60)) : 0;
  const when = !s ? (M.sumErr ? "Not loaded" : "Loading…") : mins < 1 ? "Updated just now" : mins < 120 ? `Updated ${mins} min ago` : `Updated ${ago(gen)} ago`;
  put(ui.fresh,
    building ? h("span", { class: "spinner", "aria-hidden": "true" }) : null,
    h("span", { class: "mn-fresh-t", title: s ? `Built ${new Date(gen * 1000).toLocaleString()}${s.build_seconds ? ` in ${Math.round(s.build_seconds)} s` : ""}` : "" },
      building ? "Rebuilding…" : when),
    s && s.stale && !building ? chip("stale", "warn", "The last build is older than expected; refresh to rebuild") : null,
    M.sumErr && s ? chip("offline", "bad", M.sumErr) : null,
    h("button", { class: "btn small", disabled: !!building, title: "Rebuild Mission now (takes about 40 s)", onclick: refreshMission }, icon("refresh"), "Refresh"));
}

registerView("mission", {
  mount(el) {
    ui.root = el;
    el.classList.add("mn-view");
    ui.tabs = h("nav", { class: "tabs bx-tabs mn-tabs", role: "tablist", "aria-label": "Mission sections" },
      TABS.map(([id, label, ic]) => h("button", { class: "tab", role: "tab", "data-tab": id, onclick: () => activate(id) }, icon(ic, "bx-tab-ic"), label)));
    ui.fresh = h("div", { class: "mn-fresh", "aria-live": "polite" });
    ui.body = h("div", { class: "bx-body mn-body" });
    put(el, h("header", { class: "view-head bx-head mn-head" }, h("div", { class: "vh-title" }, icon("target"), h("h2", {}, "Mission")), ui.tabs, ui.fresh), ui.body);
    // Ctrl+F focuses the current tab's search; Ctrl+R / F5 rebuilds.
    el.addEventListener("keydown", (e) => {
      const k = e.key.toLowerCase();
      if (e.ctrlKey && !e.shiftKey && k === "f") { const s = ui.panes.get(ui.tab) && ui.panes.get(ui.tab).el.querySelector("input[type=search]"); if (s) { e.preventDefault(); s.focus(); s.select(); } }
      else if ((e.ctrlKey && k === "r") || e.key === "F5") { e.preventDefault(); refreshMission(); }
    });
    activate(ui.tab);
  },
  show() {
    ui.visible = true;
    if (!M.sum) loadSummary().catch(() => {});
    if (ui.tab !== "overview") ensureFull();
    if (ui.tab === "graph") ensureGraph();
    if (!ui.stopTick) ui.stopTick = loop(drawFresh, 30_000, () => ui.visible);
    render();
  },
  hide() { ui.visible = false; if (ui.stopTick) { ui.stopTick(); ui.stopTick = null; } },
});

provideCommands(() => [
  { group: "Mission", title: "Refresh Mission", keywords: "rebuild update dashboard", icon: "refresh", run: () => refreshMission() },
  ...TABS.map(([id, label, ic]) => ({ group: "Mission", title: `Mission: ${label}`, icon: ic, run: () => openMission(id) })),
  ...(M.sum && M.sum.attention_hidden ? [{ group: "Mission", title: "Mission: restore hidden Needs-you items", icon: "refresh", run: restoreAll }] : []),
  ...((M.full && M.full.projects) || []).map((p) => ({ group: "Mission projects", title: `New chat in ${p.name}`, hint: tilde(p.path), keywords: `${p.theme} project session`, icon: "plus", run: () => newChatHere(p.path) })),
]);

// =====================================================================
// Overview
// =====================================================================
function buildOverview() {
  const el = h("div", { class: "bx-pane mn-pane mn-overview" });
  arrowNav(el);
  return { el, draw: () => drawOverview(el) };
}
function drawOverview(el) {
  const s = M.sum;
  if (!s) {
    put(el, M.sumErr
      ? h("div", { class: "bx-card" }, banner(`Mission is unavailable: ${M.sumErr}`, "bad", h("button", { class: "btn small", onclick: () => loadSummary().catch(() => {}) }, icon("refresh"), "Retry")))
      : h("div", { class: "mn-grid" }, h("div", { class: "bx-card" }, skeleton(6)), h("div", { class: "bx-col" }, h("div", { class: "bx-card" }, skeleton(3)), h("div", { class: "bx-card" }, skeleton(4)))));
    return;
  }
  const errs = Object.entries(s.errors || {});
  // Keep keyboard focus on the same row across re-renders.
  const focusId = document.activeElement && el.contains(document.activeElement) && document.activeElement.closest("[data-id]") ? document.activeElement.closest("[data-id]").dataset.id : null;
  put(el,
    errs.length ? banner(`Some sources failed in the last build: ${errs.map(([k, v]) => `${k} (${String(v).slice(0, 120)})`).join("; ")}`) : null,
    statTiles(s.counts || {}),
    h("div", { class: "mn-grid" },
      needsCard(s),
      h("div", { class: "bx-col" }, healthCard(s.health || {}), funnelsCard(s.funnels || {}, s.goals || {}))));
  if (focusId) { const r = el.querySelector(`[data-id="${CSS.escape(focusId)}"]`); if (r) r.focus({ preventScroll: true }); }
}

function statTiles(c) {
  const tile = (n, label, tab, f) => h("button", { class: "mn-stat", onclick: () => { if (f) goOpps(f); else activate(tab); } }, h("b", {}, nfmt(n)), h("span", {}, label));
  return h("div", { class: "mn-stats" },
    tile(c.projects, "projects", "projects"), tile(c.active_week, "active this week", "projects"), tile(c.live, "running live", "projects"),
    tile(c.opps_open, "open opportunities", null, { stage: "open", src: "all" }), tile(c.submitted, "submitted", null, { stage: "submitted", src: "all" }),
    tile(c.papers, "papers", "research"));
}

// ---------- Needs you ----------
function needsCard(s) {
  const att = s.attention || [];
  const groups = PRIO.map(([p, label]) => [p, label, att.filter((a) => a.priority === p)]).filter((g) => g[2].length);
  const hidden = s.attention_hidden || 0;
  return h("section", { class: "bx-card mn-needs", "aria-label": "Needs you" },
    secHead("Needs you", att.length ? `${att.length} item${att.length === 1 ? "" : "s"}` : null),
    att.length ? groups.map(([p, label, list]) => h("div", { class: `mn-prio mn-prio-${p}` },
      h("div", { class: "mn-prio-head" }, h("i", { class: "mn-prio-dot" }), label, h("span", { class: "mn-count" }, list.length)),
      h("div", { role: "list" }, list.map(attnRow))))
      : emptyState("check", "Nothing needs you right now", hidden ? "Hidden items come back when their snooze ends." : ""),
    hidden ? h("div", { class: "mn-needs-foot small muted" }, `${hidden} hidden`, " · ",
      h("button", { class: "linkbtn small", onclick: restoreAll }, "Restore all")) : null);
}

function attnTarget(a) {
  const ref = a.ref || "";
  if (a.kind === "box") return { label: "Open Box", run: () => goBox(a) };
  if (ref.startsWith("src:")) { const src = ref.slice(4); return { label: `Show in Opportunities`, run: () => goOpps({ src: SRC[src] ? src : "all", stage: "needs" }) }; }
  if (ref === "missed") return { label: "Show in Opportunities", run: () => goOpps({ src: "checklist", stage: "overdue" }) };
  return null; // tasks, the "tasks" tail and single opportunities expand in place
}
function attnRow(a) {
  const open = expanded.has(a.id);
  const target = attnTarget(a);
  const expandable = !target;
  const toggle = () => { if (expanded.has(a.id)) expanded.delete(a.id); else { expanded.add(a.id); if (a.kind !== "task" || a.ref === "tasks") ensureFull(); } render(); };
  const activateRow = () => (target ? target.run() : toggle());
  const meta = [KIND_LABEL[a.kind] || a.kind, a.org, a.stage && STAGE[a.stage] ? STAGE[a.stage] : a.stage].filter(Boolean).join(" · ");
  const row = h("div", {
    class: `mn-row mn-attn${open ? " open" : ""}`, role: "listitem", tabindex: "0", "data-nav": "", "data-id": a.id,
    "aria-expanded": expandable ? String(open) : null,
    onkeydown: (e) => {
      if (e.target !== row) return;
      if (e.key === "Enter" || e.key === " ") { e.preventDefault(); activateRow(); }
      else if (e.key === "Delete") { e.preventDefault(); attnAct(a, "dismiss"); }
      else if (e.key.toLowerCase() === "s" && !e.ctrlKey) { e.preventDefault(); snoozeMenu({ target: row.querySelector(".mn-snooze") }, a); }
    },
  },
  h("button", { class: "mn-row-main", tabindex: "-1", onclick: activateRow, title: target ? target.label : open ? "Collapse" : "Show details" },
    h("span", { class: `mn-kind k-${a.kind}` }, icon(KIND_IC[a.kind] || "dot")),
    h("span", { class: "mn-row-text" }, h("span", { class: "mn-title" }, a.title), meta ? h("span", { class: "mn-sub" }, meta) : null),
    dueChip(a.due),
    expandable ? h("span", { class: "mn-chev" }, icon(open ? "down" : "chevron")) : h("span", { class: "mn-chev" }, icon("open"))),
  h("div", { class: "mn-acts" },
    h("button", { class: "btn ghost small mn-icon-btn", tabindex: "-1", title: "Done (Delete)", "aria-label": `Done: ${a.title}`, onclick: () => attnAct(a, "dismiss") }, icon("check")),
    h("button", { class: "btn ghost small mn-icon-btn mn-snooze", tabindex: "-1", title: "Snooze (S)", "aria-label": `Snooze: ${a.title}`, onclick: (e) => snoozeMenu(e, a) }, icon("snooze"))),
  open ? attnDetail(a) : null);
  withMenu(row, () => [
    target ? { label: target.label, icon: "open", run: target.run } : { label: open ? "Collapse" : "Show details", icon: "down", run: toggle },
    "-",
    { label: "Done", icon: "check", hint: "Del", run: () => attnAct(a, "dismiss") },
    { label: "Snooze 1 day", icon: "snooze", run: () => attnAct(a, "snooze", 1) },
    { label: "Snooze 1 week", icon: "snooze", run: () => attnAct(a, "snooze", 7) },
    "-",
    { label: "Copy title", icon: "copy", run: () => copyText(a.title) },
  ]);
  return row;
}
function attnDetail(a) {
  const box = h("div", { class: "mn-detail" });
  if (a.kind === "task" && a.ref !== "tasks") {
    box.append(h("p", { class: "mn-body-text" }, a.body || "No details."));
    return box;
  }
  if (!M.full) { box.append(M.fullErr ? h("span", { class: "small bx-bad" }, M.fullErr) : h("span", { class: "small muted" }, h("span", { class: "spinner" }), " Loading…")); return box; }
  if (a.ref === "tasks") {
    const shown = new Set(((M.sum && M.sum.attention) || []).map((x) => x.ref));
    const rest = (M.full.tasks || []).filter((t) => !shown.has(t.id));
    box.append(rest.length ? h("ul", { class: "mn-task-list" }, rest.map((t) => h("li", {},
      h("div", { class: "mn-task-head" }, h("b", {}, t.title), dueChip(t.due), t.priority ? chip(t.priority) : null),
      t.body ? h("div", { class: "small muted mn-body-text" }, t.body) : null))) : h("span", { class: "small muted" }, "No other to-dos."));
    return box;
  }
  const o = (M.full.opps || []).find((x) => x.id === a.ref);
  if (!o) { box.append(h("span", { class: "small muted" }, "No further details.")); return box; }
  box.append(oppDetail(o, true));
  return box;
}

// ---------- health ----------
function meter(label, pct, value, warn, crit, title = null) {
  const p = Math.max(0, Math.min(100, pct || 0));
  const cls = pct >= crit ? "crit" : pct >= warn ? "warn" : "ok";
  return h("div", { class: `mn-meter ${cls}`, title },
    h("span", { class: "mn-meter-l" }, label),
    h("span", { class: "mn-meter-bar" }, h("i", { style: { width: `${p}%` } })),
    h("span", { class: "mn-meter-v" }, value));
}
function healthCard(x) {
  const memUsed = x.mem_total_gb ? (1 - (x.mem_avail_gb || 0) / x.mem_total_gb) * 100 : 0;
  const loadPct = x.cores ? (x.load / x.cores) * 100 : 0;
  const failed = x.failed || [];
  return h("section", { class: "bx-card mn-health", "aria-label": "Box health" },
    secHead("Box health", null, h("button", { class: "linkbtn small bx-sec-link", onclick: () => goBox({}) }, "Open Box")),
    meter("Disk", x.disk_used_pct, `${x.disk_used_pct ?? "?"}% · ${x.disk_free_gb ?? "?"} GB free`, 80, 90),
    meter("Memory", memUsed, `${x.mem_total_gb ? ((x.mem_total_gb - x.mem_avail_gb)).toFixed(1) : "?"} / ${x.mem_total_gb ?? "?"} GB${x.swap_used_gb ? ` · swap ${x.swap_used_gb} GB` : ""}`, 80, 92),
    meter("Load", Math.min(100, loadPct / 2), `${x.load ?? "?"} on ${x.cores ?? "?"} cores`, 50, 100, "Full bar = load at twice the core count"),
    h("div", { class: "mn-health-chips" },
      chip(`${x.containers ?? 0} containers`), chip(`${x.services ?? 0} services`), chip(`${x.tmux ?? 0} tmux`),
      failed.length ? null : chip("no failed units", "ok")),
    failed.length ? h("div", { class: "mn-failed" },
      h("span", { class: "small bx-bad" }, `${failed.length} failed`),
      failed.map((f) => h("button", { class: "bx-chip bad mn-chip-btn", title: "Show in Box › Services", onclick: () => goBox({ title: "service" }) }, f.replace(/\.service$/, "")))) : null);
}

// ---------- funnels ----------
const FUNNEL = [["grants", "Grants"], ["jobs", "Jobs"], ["campaign", "Campaign"]];
function funnelsCard(f, goals) {
  return h("section", { class: "bx-card mn-funnels", "aria-label": "Funnels" },
    secHead("Funnels"),
    FUNNEL.filter(([k]) => (f[k] || []).length).map(([k, label]) => {
      const rows = f[k];
      const max = Math.max(...rows.map((r) => r[1] || 0), 1);
      const sub = rows.find((r) => /submit|applied/i.test(r[0])) || rows[rows.length - 1];
      const goal = goals[k];
      return h("div", { class: "mn-funnel" },
        h("div", { class: "mn-funnel-head" }, h("b", {}, label),
          goal ? h("span", { class: "small muted" }, `${nfmt(sub[1])} of ${nfmt(goal)} goal`) : null),
        goal ? h("div", { class: "mn-goal", title: `${Math.round((sub[1] / goal) * 100)}% of ${goal}` }, h("i", { style: { width: `${Math.min(100, (sub[1] / goal) * 100)}%` } })) : null,
        rows.map(([name, n]) => {
          const waiting = /waiting on you/i.test(name);
          const w = n ? Math.max(3, (Math.log10(n + 1) / Math.log10(max + 1)) * 100) : 0;
          const inner = [h("span", { class: "mn-f-l" }, name), h("span", { class: "mn-f-bar" }, h("i", { style: { width: `${w}%` } })), h("span", { class: "mn-f-v" }, nfmt(n))];
          return waiting && SRC[k]
            ? h("button", { class: "mn-f-row waiting", title: "Show these in Opportunities", onclick: () => goOpps({ src: k, stage: "needs" }) }, inner)
            : h("div", { class: "mn-f-row" }, inner);
        }));
    }));
}

// =====================================================================
// Projects
// =====================================================================
function buildProjects() {
  const list = h("div", { class: "mn-list", role: "list" });
  const count = h("span", { class: "bx-sec-trail" });
  const sortSeg = segCtl(() => [["recent", "Recent"], ["name", "Name"], ["commits", "Commits 30d"]], () => projF.sort, (v) => { projF.sort = v; draw(); }, "Sort projects");
  const el = h("div", { class: "bx-pane mn-pane" },
    h("div", { class: "bx-toolbar" },
      searchBox("Search projects", projF.q, (v) => { projF.q = v; draw(); }),
      sortSeg, toggleCtl("Live only", () => projF.live, (v) => { projF.live = v; draw(); }), h("span", { class: "bx-grow" }), count),
    list,
    h("p", { class: "small muted bx-foot" }, "↑ ↓ move · Enter new chat here · O open folder · Shift+F10 more"));
  arrowNav(el);
  const draw = () => {
    if (!M.full) { put(list, M.fullErr ? fullErrBanner() : skeleton(8)); count.textContent = ""; return; }
    const q = projF.q.trim().toLowerCase();
    const all = M.full.projects || [];
    const hit = all.filter((p) => (!projF.live || (p.live || []).length) && (!q || `${p.name} ${p.desc} ${p.theme} ${(p.live || []).join(" ")}`.toLowerCase().includes(q)));
    const cmp = projF.sort === "name" ? (a, b) => a.name.localeCompare(b.name)
      : projF.sort === "commits" ? (a, b) => (b.commits30 || 0) - (a.commits30 || 0) || (b.last || 0) - (a.last || 0)
        : (a, b) => (b.last || 0) - (a.last || 0);
    const max30 = Math.max(1, ...all.map((p) => p.commits30 || 0));
    count.textContent = `${hit.length} of ${all.length}`;
    const collapsed = new Set(settings.get("missionCollapsed") || []);
    const focusPath = document.activeElement && document.activeElement.dataset ? document.activeElement.dataset.path : null;
    const groups = themeOrder().map((t) => [t, hit.filter((p) => p.theme === t).sort(cmp)]).filter((g) => g[1].length);
    put(list, groups.length ? groups.map(([t, ps]) => {
      const shut = !q && collapsed.has(t);
      const week = Date.now() / 1000 - 7 * 86400;
      return h("section", { class: "mn-group", style: { "--c": themeVar(t) } },
        h("button", { class: "mn-group-head", "aria-expanded": String(!shut), "data-nav": "", onclick: () => {
          const c = new Set(settings.get("missionCollapsed") || []);
          if (c.has(t)) c.delete(t); else c.add(t);
          settings.set("missionCollapsed", [...c]); draw();
        } }, icon(shut ? "chevron" : "down"), h("i", { class: "mn-theme-dot" }), h("b", {}, t), h("span", { class: "mn-count" }, ps.length),
          h("span", { class: "small muted mn-group-meta" }, `${ps.filter((p) => (p.last || 0) >= week).length} active this week`)),
        shut ? null : ps.map((p) => projectRow(p, max30)));
    }) : emptyState("search", "No projects match", q ? `Nothing matches "${projF.q}".` : ""));
    if (focusPath) { const r = list.querySelector(`[data-path="${CSS.escape(focusPath)}"]`); if (r) r.focus({ preventScroll: true }); }
  };
  return { el, draw };
}
function liveChip(s) {
  const [kind, ...rest] = String(s).split(" ");
  const ic = kind === "service" ? "service" : kind === "tmux" ? "tmux" : kind === "container" ? "box" : "dot";
  return h("span", { class: "bx-chip ok mn-live", title: s }, icon(ic), rest.join(" ") || kind);
}
function projectRow(p, max30) {
  const row = h("div", {
    class: "mn-row mn-proj", role: "listitem", tabindex: "0", "data-nav": "", "data-path": p.path,
    onkeydown: (e) => {
      if (e.target !== row || e.ctrlKey || e.altKey) return;
      if (e.key === "Enter") { e.preventDefault(); newChatHere(p.path); }
      else if (e.key.toLowerCase() === "o") { e.preventDefault(); openFolderInFiles(p.path); }
    },
    ondblclick: (e) => { if (!e.target.closest("button")) newChatHere(p.path); },
  },
  h("div", { class: "mn-row-text" },
    h("span", { class: "mn-title" }, p.name, p.git ? null : chip("no git", "", "Not a git repository")),
    p.desc ? h("span", { class: "mn-sub", title: p.desc }, p.desc) : h("span", { class: "mn-sub mono" }, tilde(p.path))),
  h("div", { class: "mn-live-wrap" }, (p.live || []).slice(0, 3).map(liveChip), (p.live || []).length > 3 ? chip(`+${p.live.length - 3}`, "ok", p.live.slice(3).join(", ")) : null),
  h("div", { class: "mn-activity", title: `${p.commits30 || 0} commits in the last 30 days · ${p.commits || 0} total` },
    h("span", { class: "mn-act-bar" }, h("i", { style: { width: `${((p.commits30 || 0) / max30) * 100}%` } })),
    h("span", { class: "mn-act-n" }, p.commits30 ? `${p.commits30}` : "–")),
  h("span", { class: "mn-when", title: p.last ? new Date(p.last * 1000).toLocaleString() : "" }, age(p.last)),
  h("div", { class: "mn-acts" },
    h("button", { class: "btn small", tabindex: "-1", title: `New chat in ${tilde(p.path)} (Enter)`, onclick: () => newChatHere(p.path) }, icon("plus"), "New chat here"),
    h("button", { class: "btn ghost small mn-icon-btn", tabindex: "-1", title: "Open folder in Files (O)", "aria-label": `Open ${p.name} in Files`, onclick: () => openFolderInFiles(p.path) }, icon("folder"))));
  withMenu(row, () => [
    { label: "New chat here", icon: "plus", hint: "Enter", run: () => newChatHere(p.path) },
    { label: "Open folder", icon: "folder", hint: "O", run: () => openFolderInFiles(p.path) },
    "-",
    { label: "Copy path", icon: "copy", run: () => copyText(p.path, "Path copied") },
  ]);
  return row;
}
const fullErrBanner = () => banner(`Couldn't load Mission data: ${M.fullErr}`, "bad", h("button", { class: "btn small", onclick: () => ensureFull(true) }, icon("refresh"), "Retry"));

// =====================================================================
// Opportunities
// =====================================================================
const OPEN_STAGES = new Set(["needs", "todo", "drafted", "overdue"]);
const stageMatch = (o, st) => (st === "all" ? true : st === "open" ? OPEN_STAGES.has(o.stage) && !o.dropped : o.stage === st);
function buildOpps() {
  const list = h("div", { class: "mn-list", role: "list" });
  const count = h("span", { class: "bx-sec-trail" });
  const search = searchBox("Search opportunities", oppF.q, (v) => { oppF.q = v; draw(); });
  const base = () => ((M.full && M.full.opps) || []).filter((o) => oppF.dropped || !o.dropped);
  const srcSeg = segCtl(() => [["all", "All sources"], ...Object.entries(SRC)].map(([id, l]) => [id, `${l} ${base().filter((o) => (id === "all" || o.src === id) && stageMatch(o, oppF.stage)).length}`]),
    () => oppF.src, (v) => { oppF.src = v; draw(); }, "Source");
  const stageSeg = segCtl(() => [["open", "Open"], ...Object.entries(STAGE), ["all", "All"]].map(([id, l]) => [id, `${l} ${base().filter((o) => (oppF.src === "all" || o.src === oppF.src) && stageMatch(o, id)).length}`]),
    () => oppF.stage, (v) => { oppF.stage = v; draw(); }, "Stage");
  const sortSeg = segCtl(() => [["deadline", "Deadline"], ["score", "Fit"], ["title", "Title"]], () => oppF.sort, (v) => { oppF.sort = v; draw(); }, "Sort");
  const dropped = toggleCtl("Show dropped", () => oppF.dropped, (v) => { oppF.dropped = v; draw(); });
  const el = h("div", { class: "bx-pane mn-pane" },
    h("div", { class: "bx-toolbar" }, search, sortSeg, dropped, h("span", { class: "bx-grow" }), count),
    h("div", { class: "bx-toolbar mn-filters" }, stageSeg, srcSeg),
    list,
    h("p", { class: "small muted bx-foot" }, "↑ ↓ move · Enter details · L open link · O open folder"));
  arrowNav(el);
  const draw = () => {
    srcSeg.draw(); stageSeg.draw(); sortSeg.draw();
    if (!M.full) { put(list, M.fullErr ? fullErrBanner() : skeleton(8)); count.textContent = ""; return; }
    const q = oppF.q.trim().toLowerCase();
    const hit = base().filter((o) => (oppF.src === "all" || o.src === oppF.src) && stageMatch(o, oppF.stage)
      && (!q || `${o.title} ${o.org} ${o.kind} ${o.note} ${o.amount} ${o.folder || ""}`.toLowerCase().includes(q)));
    const dl = (o) => { const n = daysLeft(o.deadline); return n == null ? Infinity : n; };
    hit.sort(oppF.sort === "title" ? (a, b) => a.title.localeCompare(b.title)
      : oppF.sort === "score" ? (a, b) => (b.score || 0) - (a.score || 0) || dl(a) - dl(b)
        // Deadline: past-due open items first (most overdue first), then soonest; no deadline last.
        : (a, b) => dl(a) - dl(b) || (b.score || 0) - (a.score || 0));
    count.textContent = `${hit.length} shown`;
    const focusId = document.activeElement && document.activeElement.dataset ? document.activeElement.dataset.oid : null;
    put(list, hit.length ? hit.slice(0, 400).map(oppRow) : emptyState("inbox", "No opportunities match", "Try another stage or source."),
      hit.length > 400 ? h("p", { class: "small muted" }, `Showing the first 400 of ${hit.length}. Search to narrow down.`) : null);
    if (focusId) { const r = list.querySelector(`[data-oid="${CSS.escape(focusId)}"]`); if (r) r.focus({ preventScroll: true }); }
  };
  const sync = () => { search.value = oppF.q; dropped.querySelector("input").checked = oppF.dropped; draw(); };
  return { el, draw, sync };
}
const fitCls = (f) => (/high/i.test(f) ? "ok" : /amber|moderate/i.test(f) ? "warn" : /low/i.test(f) ? "" : "");
const oppFolder = (o) => (o.folder ? `${CAREER}/${o.folder.replace(/^\/+/, "")}` : null);
function oppRow(o) {
  const key = `o:${o.src}:${o.id}`;
  const open = expanded.has(key);
  const folder = oppFolder(o);
  const toggle = () => { if (expanded.has(key)) expanded.delete(key); else expanded.add(key); render(); };
  const row = h("div", {
    class: `mn-row mn-opp${open ? " open" : ""}${o.dropped ? " dropped" : ""}`, role: "listitem", tabindex: "0", "data-nav": "", "data-oid": key, "aria-expanded": String(open),
    onkeydown: (e) => {
      if (e.target !== row || e.ctrlKey || e.altKey) return;
      const k = e.key.toLowerCase();
      if (e.key === "Enter" || e.key === " ") { e.preventDefault(); toggle(); }
      else if (k === "l" && o.url) { e.preventDefault(); openLink(o.url); }
      else if (k === "o" && folder) { e.preventDefault(); openFolderInFiles(folder); }
    },
  },
  h("button", { class: "mn-row-main", tabindex: "-1", onclick: toggle },
    h("span", { class: "mn-due" }, dueChip(o.deadline, o.deadline_note) || chip("no deadline", "", "No deadline set")),
    h("span", { class: "mn-row-text" },
      h("span", { class: "mn-title" }, o.title),
      h("span", { class: "mn-sub" }, [o.org, o.kind && o.kind !== "unknown" ? o.kind : null, o.amount].filter(Boolean).join(" · ") || SRC[o.src] || o.src)),
    h("span", { class: "mn-opp-chips" },
      chip(SRC[o.src] || o.src),
      chip(STAGE[o.stage] || o.stage, o.stage === "overdue" ? "bad" : o.stage === "needs" ? "warn" : o.stage === "submitted" ? "ok" : ""),
      o.fit ? chip(o.score ? `${o.fit} ${Math.round(o.score)}` : o.fit, fitCls(o.fit)) : null,
      o.dropped ? chip("dropped") : null)),
  h("div", { class: "mn-acts" },
    o.url ? h("button", { class: "btn ghost small mn-icon-btn", tabindex: "-1", title: `Open link (L)\n${o.url}`, "aria-label": "Open link", onclick: () => openLink(o.url) }, icon("open")) : h("span", { class: "mn-icon-gap" }),
    folder ? h("button", { class: "btn ghost small mn-icon-btn", tabindex: "-1", title: `Open folder (O)\n${tilde(folder)}`, "aria-label": "Open folder", onclick: () => openFolderInFiles(folder) }, icon("folder")) : h("span", { class: "mn-icon-gap" })),
  open ? h("div", { class: "mn-detail" }, oppDetail(o, false)) : null);
  withMenu(row, () => [
    { label: open ? "Collapse" : "Show details", icon: "down", run: toggle },
    o.url ? { label: "Open link", icon: "open", hint: "L", run: () => openLink(o.url) } : null,
    o.url ? { label: "Copy link", icon: "link", run: () => copyText(o.url, "Link copied") } : null,
    folder ? { label: "Open folder", icon: "folder", hint: "O", run: () => openFolderInFiles(folder) } : null,
    folder ? { label: "New chat in this folder", icon: "plus", run: () => newChatHere(folder) } : null,
    "-",
    { label: "Copy title", icon: "copy", run: () => copyText(o.title) },
  ]);
  return row;
}
function oppDetail(o, withButtons) {
  const folder = oppFolder(o);
  const facts = [
    ["Source", SRC[o.src] || o.src], ["Stage", STAGE[o.stage] || o.stage], ["Kind", o.kind && o.kind !== "unknown" ? o.kind : ""],
    ["Organisation", o.org], ["Amount", o.amount], ["Deadline", o.deadline ? `${o.deadline}${o.deadline_note ? ` · ${o.deadline_note}` : ""}` : o.deadline_note],
    ["When", o.when], ["Fit", o.fit ? `${o.fit}${o.score ? ` (${o.score})` : ""}` : ""], ["Folder", folder ? tilde(folder) : ""],
  ].filter((f) => f[1]);
  const subs = o.subs || [];
  return h("div", { class: "mn-opp-detail" },
    h("dl", { class: "bx-facts" }, facts.flatMap(([k, v]) => [h("dt", {}, k), h("dd", {}, v)])),
    (o.flags || []).length ? h("div", { class: "mn-health-chips" }, o.flags.map((f) => chip(f, "warn"))) : null,
    o.note ? h("p", { class: "mn-body-text" }, o.note) : null,
    subs.length ? h("ul", { class: "mn-subs" }, subs.map((s) => h("li", { class: s.done ? "done" : "" }, icon(s.done ? "check" : "dot"), h("span", {}, s.text)))) : null,
    withButtons || o.url || folder ? h("div", { class: "mn-detail-acts" },
      o.url ? h("button", { class: "btn small", onclick: () => openLink(o.url) }, icon("open"), "Open link") : null,
      folder ? h("button", { class: "btn small", onclick: () => openFolderInFiles(folder) }, icon("folder"), "Open folder") : null,
      withButtons ? h("button", { class: "btn ghost small", onclick: () => goOpps({ src: o.src, stage: o.stage, q: o.title.slice(0, 40) }) }, icon("inbox"), "Show in Opportunities") : null) : null);
}

// =====================================================================
// Research
// =====================================================================
function buildResearch() {
  const body = h("div", { class: "mn-research" });
  const el = h("div", { class: "bx-pane mn-pane" }, body,
    h("p", { class: "small muted bx-foot" }, "↑ ↓ move · Enter or O open folder · Shift+F10 more"));
  arrowNav(el);
  const draw = () => {
    if (!M.full) { put(body, M.fullErr ? fullErrBanner() : h("div", { class: "bx-card" }, skeleton(6))); return; }
    const papers = M.full.papers || [];
    const stages = [...(M.full.stages || [])];
    papers.forEach((p) => { if (p.stage && !stages.includes(p.stage)) stages.push(p.stage); });
    const dossiers = M.full.dossiers || [];
    const cats = [...new Set(dossiers.map((d) => d.cat))].map((c) => [c, dossiers.filter((d) => d.cat === c).sort((a, b) => (b.last || 0) - (a.last || 0))])
      .sort((a, b) => b[1].length - a[1].length || a[0].localeCompare(b[0]));
    put(body,
      h("section", { class: "bx-card", "aria-label": "Papers" },
        secHead("Papers and manuscripts", `${papers.length}`),
        h("ol", { class: "mn-pipeline" }, stages.map((s) => { const n = papers.filter((p) => p.stage === s).length; return h("li", { class: n ? "has" : "" }, h("b", {}, n), h("span", {}, s)); })),
        papers.length ? stages.map((s) => [s, papers.filter((p) => p.stage === s).sort((a, b) => (b.last || 0) - (a.last || 0))]).filter((g) => g[1].length)
          .map(([s, ps]) => h("div", { class: "mn-sub-group" }, h("div", { class: "mn-prio-head" }, s, h("span", { class: "mn-count" }, ps.length)),
            h("div", { role: "list" }, ps.map((p) => folderRow({
              title: p.title, sub: [p.project, `${p.files} files`, tilde(p.path)].filter(Boolean).join(" · "), last: p.last, path: p.path,
              chips: p.inferred ? [chip("stage guessed", "", "Stage inferred from the folder; set it in server/mission/tags.json")] : [],
            })))))
          : emptyState("pages", "No papers found")),
      h("section", { class: "bx-card", "aria-label": "Dossiers" },
        secHead("Application dossiers", `${dossiers.length}`),
        cats.length ? cats.map(([c, ds]) => h("div", { class: "mn-sub-group" }, h("div", { class: "mn-prio-head" }, c.replace(/-/g, " ").replace(/^./, (m) => m.toUpperCase()), h("span", { class: "mn-count" }, ds.length)),
          h("div", { role: "list" }, ds.map((d) => folderRow({ title: d.name, sub: `${d.files} files · ${tilde(d.path)}`, last: d.last, path: d.path, chips: [] })))))
          : emptyState("folder", "No dossiers found")));
  };
  return { el, draw };
}
function folderRow({ title, sub, last, path, chips }) {
  const row = h("div", {
    class: "mn-row mn-folder", role: "listitem", tabindex: "0", "data-nav": "",
    onkeydown: (e) => { if (e.target === row && (e.key === "Enter" || e.key.toLowerCase() === "o") && !e.ctrlKey) { e.preventDefault(); openFolderInFiles(path); } },
  },
  h("div", { class: "mn-row-text" }, h("span", { class: "mn-title" }, title), h("span", { class: "mn-sub" }, sub)),
  chips, h("span", { class: "mn-when" }, age(last)),
  h("div", { class: "mn-acts" }, h("button", { class: "btn small", tabindex: "-1", onclick: () => openFolderInFiles(path) }, icon("folder"), "Open folder")));
  withMenu(row, () => [
    { label: "Open folder", icon: "folder", hint: "Enter", run: () => openFolderInFiles(path) },
    { label: "New chat here", icon: "plus", run: () => newChatHere(path) },
    "-",
    { label: "Copy path", icon: "copy", run: () => copyText(path, "Path copied") },
  ]);
  return row;
}

// =====================================================================
// Graph: force layout seeded by theme, SVG, pan/zoom, hover and search.
// =====================================================================
const SVGNS = "http://www.w3.org/2000/svg";
function sv(tag, attrs = {}, ...kids) {
  const e = document.createElementNS(SVGNS, tag);
  for (const [k, v] of Object.entries(attrs)) if (v != null && v !== false) e.setAttribute(k, v);
  for (const k of kids.flat()) if (k != null) e.append(k.nodeType ? k : document.createTextNode(String(k)));
  return e;
}
function layoutGraph(g) {
  const nodes = g.nodes || [];
  const N = nodes.length;
  const idx = new Map(nodes.map((n, i) => [n.id, i]));
  const themes = themeOrder().length ? themeOrder() : [...new Set(nodes.map((n) => n.theme))];
  let seed = 7;
  const rnd = () => { seed = (seed * 16807) % 2147483647; return seed / 2147483647; };
  const P = nodes.map((n) => {
    const t = Math.max(0, themes.indexOf(n.theme));
    const a = (t / Math.max(1, themes.length)) * Math.PI * 2 + (rnd() - 0.5) * 0.9;
    const r = 120 + rnd() * 160;
    return { x: Math.cos(a) * r, y: Math.sin(a) * r, ax: Math.cos(a) * 300, ay: Math.sin(a) * 300 };
  });
  const E = (g.edges || []).map((e) => [idx.get(e.a), idx.get(e.b), e.why]).filter(([a, b]) => a != null && b != null && a !== b);
  const k = 46, k2 = k * k, CUT2 = (k * 4) ** 2;
  let temp = 36;
  const dx = new Float64Array(N), dy = new Float64Array(N);
  for (let it = 0; it < 200; it++) {
    dx.fill(0); dy.fill(0);
    for (let i = 0; i < N; i++) for (let j = i + 1; j < N; j++) {
      const ex = P[i].x - P[j].x, ey = P[i].y - P[j].y, d2 = Math.max(ex * ex + ey * ey, 0.01);
      if (d2 > CUT2) continue; // local repulsion only, so unlinked nodes don't drift off
      const f = k2 / d2;
      dx[i] += ex * f; dy[i] += ey * f; dx[j] -= ex * f; dy[j] -= ey * f;
    }
    for (const [a, b] of E) {
      const ex = P[a].x - P[b].x, ey = P[a].y - P[b].y, d = Math.sqrt(ex * ex + ey * ey) || 0.01;
      const f = d / k;
      dx[a] -= ex * f; dy[a] -= ey * f; dx[b] += ex * f; dy[b] += ey * f;
    }
    for (let i = 0; i < N; i++) {
      dx[i] += (P[i].ax - P[i].x) * 0.08; dy[i] += (P[i].ay - P[i].y) * 0.08;
      const d = Math.sqrt(dx[i] * dx[i] + dy[i] * dy[i]) || 1;
      const m = Math.min(d, temp);
      P[i].x += (dx[i] / d) * m; P[i].y += (dy[i] / d) * m;
    }
    temp = Math.max(0.6, temp * 0.978);
  }
  return { P, E };
}

function buildGraph() {
  const st = { q: "", pinned: null, layout: null, laidFor: null, vb: null, home: null };
  const stage = h("div", { class: "mn-graph-stage" });
  const info = h("div", { class: "mn-graph-info hidden", role: "status" });
  const count = h("span", { class: "bx-sec-trail" });
  const legend = h("div", { class: "mn-legend" });
  const search = searchBox("Search the graph", "", (v) => { st.q = v; applySearch(); });
  search.addEventListener("keydown", (e) => {
    if (e.key !== "Enter") return;
    e.preventDefault();
    const m = st.nodesEl && st.nodesEl.find((n) => n.classList.contains("match"));
    if (m) { focusNode(Number(m.dataset.i)); }
  });
  const el = h("div", { class: "bx-pane mn-pane mn-graph-pane" },
    h("div", { class: "bx-toolbar" }, search, h("button", { class: "btn ghost small", onclick: () => resetView() }, icon("target"), "Reset view"), h("span", { class: "bx-grow" }), count),
    legend,
    h("div", { class: "mn-graph-wrap" }, stage, info),
    h("p", { class: "small muted bx-foot" }, "Drag to pan · wheel to zoom · click a node to pin it · Enter in search jumps to the first match"));

  let svg = null;
  // --s = layout units per screen pixel, so labels keep a readable size at any zoom.
  const setVB = () => {
    if (!svg || !st.vb) return;
    svg.setAttribute("viewBox", `${st.vb.x} ${st.vb.y} ${st.vb.w} ${st.vb.h}`);
    const r = stage.getBoundingClientRect();
    if (r.width) svg.style.setProperty("--s", Math.max(st.vb.w / r.width, st.vb.h / r.height).toFixed(3));
  };
  const resetView = () => { if (st.home) { st.vb = { ...st.home }; setVB(); } };
  const nodeOf = (i) => M.graph.nodes[i];
  const pathOf = async (n) => {
    if (!n) return null;
    if (n.id.startsWith("a:") || n.id.startsWith("r:")) return n.id.slice(2);
    if (n.id.startsWith("p:")) {
      const full = await ensureFull();
      const p = full && (full.projects || []).find((x) => x.name === n.id.slice(2));
      return p ? p.path : null;
    }
    return null;
  };
  const neighbors = (i) => {
    const s = new Set([i]);
    for (const [a, b] of st.layout.E) { if (a === i) s.add(b); if (b === i) s.add(a); }
    return s;
  };
  function highlight(i) {
    if (!svg) return;
    if (i == null) { svg.classList.remove("hl"); st.nodesEl.forEach((n) => n.classList.remove("on")); st.edgesEl.forEach((e) => e.classList.remove("on")); return; }
    const nb = neighbors(i);
    svg.classList.add("hl");
    st.nodesEl.forEach((n, j) => n.classList.toggle("on", nb.has(j)));
    st.edgesEl.forEach((e) => e.classList.toggle("on", Number(e.dataset.a) === i || Number(e.dataset.b) === i));
  }
  function showInfo(i, pinned) {
    if (i == null) { info.classList.add("hidden"); return; }
    const n = nodeOf(i);
    const links = st.layout.E.filter(([a, b]) => a === i || b === i).slice(0, 8)
      .map(([a, b, why]) => h("li", {}, h("span", {}, nodeOf(a === i ? b : a).label), h("span", { class: "muted" }, ` · ${why}`)));
    const acts = pinned ? h("div", { class: "mn-detail-acts" },
      h("button", { class: "btn small", onclick: async () => { const p = await pathOf(n); if (p) openFolderInFiles(p); else toast("No folder for this node", "bad"); } }, icon("folder"), "Open folder"),
      n.type === "project" ? h("button", { class: "btn small", onclick: async () => { const p = await pathOf(n); if (p) newChatHere(p); } }, icon("plus"), "New chat here") : null,
      h("button", { class: "btn ghost small mn-icon-btn", title: "Unpin", "aria-label": "Unpin", onclick: () => { st.pinned = null; highlight(null); showInfo(null); } }, icon("x"))) : null;
    put(info,
      h("div", { class: "mn-gi-head" }, h("i", { class: `mn-shape s-${n.type}`, style: { "--c": themeVar(n.theme) } }), h("b", {}, n.label)),
      h("div", { class: "small muted" }, [n.type, n.theme, n.last ? `active ${age(n.last)} ago` : null].filter(Boolean).join(" · ")),
      n.info ? h("p", { class: "small mn-gi-text" }, n.info) : null,
      links.length ? h("ul", { class: "mn-gi-links small" }, links) : null,
      acts);
    info.classList.remove("hidden");
  }
  function focusNode(i) {
    const p = st.layout.P[i];
    const w = Math.min(st.home.w, 360), hgt = (w * st.home.h) / st.home.w;
    st.vb = { x: p.x - w / 2, y: p.y - hgt / 2, w, h: hgt };
    setVB();
    st.pinned = i; highlight(i); showInfo(i, true);
  }
  function applySearch() {
    if (!svg) return;
    const q = st.q.trim().toLowerCase();
    let n = 0;
    st.nodesEl.forEach((el, i) => {
      const d = nodeOf(i);
      const m = !!q && `${d.label} ${d.theme} ${d.info || ""}`.toLowerCase().includes(q);
      el.classList.toggle("match", m);
      if (m) n++;
    });
    svg.classList.toggle("searching", !!q);
    count.textContent = q ? `${n} match${n === 1 ? "" : "es"}` : `${M.graph.nodes.length} nodes · ${st.layout.E.length} links`;
  }
  function drawSvg() {
    const g = M.graph;
    if (st.laidFor !== g) { st.layout = layoutGraph(g); st.laidFor = g; st.pinned = null; }
    const { P, E } = st.layout;
    const deg = new Array(P.length).fill(0);
    E.forEach(([a, b]) => { deg[a]++; deg[b]++; });
    const xs = P.map((p) => p.x), ys = P.map((p) => p.y);
    const pad = 60;
    const minX = Math.min(...xs) - pad, minY = Math.min(...ys) - pad;
    st.home = { x: minX, y: minY, w: Math.max(...xs) + pad - minX, h: Math.max(...ys) + pad - minY };
    st.vb = { ...st.home };
    const now = Date.now() / 1000;
    const sr = stage.getBoundingClientRect();
    const s0 = sr.width ? Math.max(st.home.w / sr.width, st.home.h / sr.height) : 1; // node sizes are in screen pixels at the home zoom
    st.edgesEl = E.map(([a, b, why]) => sv("line", { class: "mg-edge", x1: P[a].x.toFixed(1), y1: P[a].y.toFixed(1), x2: P[b].x.toFixed(1), y2: P[b].y.toFixed(1), "data-a": a, "data-b": b }, sv("title", {}, why)));
    st.nodesEl = g.nodes.map((n, i) => {
      const r = (n.type === "project" ? 3.5 + Math.min(5, Math.sqrt(deg[i]) * 1.5) : 3.5) * s0;
      const fresh = n.last && now - n.last < 14 * 86400;
      const { x, y } = P[i];
      const shape = n.type === "application" ? sv("rect", { x: (x - r * 0.85).toFixed(1), y: (y - r * 0.85).toFixed(1), width: (r * 1.7).toFixed(1), height: (r * 1.7).toFixed(1), rx: 1.5 })
        : n.type === "paper" ? sv("path", { d: `M${x.toFixed(1)} ${(y - r * 1.2).toFixed(1)}l${(r * 1.2).toFixed(1)} ${(r * 1.2).toFixed(1)}l-${(r * 1.2).toFixed(1)} ${(r * 1.2).toFixed(1)}l-${(r * 1.2).toFixed(1)} -${(r * 1.2).toFixed(1)}z` })
          : sv("circle", { cx: x.toFixed(1), cy: y.toFixed(1), r: r.toFixed(1) });
      const showLabel = n.type === "project" && (deg[i] >= 3 || fresh);
      const label = n.type === "application" ? n.label.split(" / ").pop() : n.label;
      return sv("g", { class: `mg-node t-${n.type}${fresh ? " fresh" : ""}${showLabel ? " lbl" : ""}`, "data-i": i, style: `--c: ${themeVar(n.theme)}`, tabindex: "-1" },
        shape, sv("text", { x: (x + r + 3 * s0).toFixed(1), y: (y + 3.5 * s0).toFixed(1) }, label.length > 34 ? `${label.slice(0, 33)}…` : label));
    });
    svg = sv("svg", { class: "mg-svg", preserveAspectRatio: "xMidYMid meet", role: "img", "aria-label": "Project graph" },
      sv("g", { class: "mg-edges" }, st.edgesEl), sv("g", { class: "mg-nodes" }, st.nodesEl));
    setVB();
    const nodeAt = (t) => { const g2 = t.closest && t.closest(".mg-node"); return g2 ? Number(g2.dataset.i) : null; };
    svg.addEventListener("pointerover", (e) => { const i = nodeAt(e.target); if (i != null && st.pinned == null) { highlight(i); showInfo(i, false); } });
    svg.addEventListener("pointerout", (e) => { const i = nodeAt(e.target); if (i != null && st.pinned == null && !(e.relatedTarget && e.relatedTarget.closest && e.relatedTarget.closest(".mg-node"))) { highlight(null); showInfo(null); } });
    let drag = null;
    svg.addEventListener("pointerdown", (e) => {
      if (e.button !== 0) return;
      drag = { x: e.clientX, y: e.clientY, vb: { ...st.vb }, moved: false, node: nodeAt(e.target), id: e.pointerId };
    });
    svg.addEventListener("pointermove", (e) => {
      if (!drag) return;
      const rect = svg.getBoundingClientRect();
      const s = Math.max(drag.vb.w / rect.width, drag.vb.h / rect.height);
      const ddx = e.clientX - drag.x, ddy = e.clientY - drag.y;
      if (!drag.moved && Math.abs(ddx) + Math.abs(ddy) > 3) { drag.moved = true; try { svg.setPointerCapture(drag.id); } catch { /* pointer gone */ } }
      if (drag.moved) { st.vb = { ...drag.vb, x: drag.vb.x - ddx * s, y: drag.vb.y - ddy * s }; setVB(); svg.classList.add("panning"); }
    });
    svg.addEventListener("pointerup", () => {
      if (!drag) return;
      const d = drag; drag = null; svg.classList.remove("panning");
      if (d.moved) return;
      if (d.node != null) { st.pinned = d.node; highlight(d.node); showInfo(d.node, true); }
      else { st.pinned = null; highlight(null); showInfo(null); }
    });
    svg.addEventListener("pointerleave", () => { if (drag && !drag.moved) drag = null; });
    svg.addEventListener("pointercancel", () => { drag = null; svg.classList.remove("panning"); });
    svg.addEventListener("dblclick", async (e) => {
      const i = nodeAt(e.target);
      if (i == null) return;
      const p = await pathOf(nodeOf(i));
      if (p) openFolderInFiles(p);
    });
    svg.addEventListener("contextmenu", async (e) => {
      const i = nodeAt(e.target);
      if (i == null) return;
      e.preventDefault();
      const n = nodeOf(i);
      const p = await pathOf(n);
      contextMenu(e, [
        { label: "Open folder", icon: "folder", disabled: !p, run: () => openFolderInFiles(p) },
        n.type === "project" ? { label: "New chat here", icon: "plus", disabled: !p, run: () => newChatHere(p) } : null,
        p ? { label: "Copy path", icon: "copy", run: () => copyText(p, "Path copied") } : null,
      ]);
    });
    svg.addEventListener("wheel", (e) => {
      e.preventDefault();
      const pt = svg.createSVGPoint(); pt.x = e.clientX; pt.y = e.clientY;
      const ctm = svg.getScreenCTM();
      if (!ctm) return;
      const p = pt.matrixTransform(ctm.inverse());
      const f = Math.exp(Math.max(-0.5, Math.min(0.5, e.deltaY * 0.0015)));
      const w = Math.max(st.home.w / 12, Math.min(st.home.w * 3, st.vb.w * f));
      const k = w / st.vb.w;
      st.vb = { x: p.x - (p.x - st.vb.x) * k, y: p.y - (p.y - st.vb.y) * k, w, h: st.vb.h * k };
      setVB();
    }, { passive: false });
    put(stage, svg);
    // legend: themes present + shapes
    const present = themeOrder().filter((t) => g.nodes.some((n) => n.theme === t));
    put(legend, present.map((t) => h("span", { class: "mn-leg", style: { "--c": themeVar(t) } }, h("i", { class: "mn-shape s-project" }), t)),
      h("span", { class: "mn-leg" }, h("i", { class: "mn-shape s-application" }), "application"),
      h("span", { class: "mn-leg" }, h("i", { class: "mn-shape s-paper" }), "paper"));
    applySearch();
  }
  const draw = () => {
    if (!M.graph || (!M.full && !M.fullErr)) { // colours come from theme_order in the full payload
      svg = null;
      put(stage, M.graphErr ? h("div", { class: "mn-graph-msg" }, banner(`Couldn't load the graph: ${M.graphErr}`, "bad", h("button", { class: "btn small", onclick: () => ensureGraph() }, icon("refresh"), "Retry")))
        : h("div", { class: "mn-graph-msg bx-warming" }, h("span", { class: "spinner" }), "Laying out the graph…"));
      info.classList.add("hidden"); count.textContent = ""; return;
    }
    if (svg && st.laidFor === M.graph && stage.contains(svg)) return; // already drawn; keep pan/zoom
    drawSvg();
  };
  return { el, draw };
}
