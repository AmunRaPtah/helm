// Helm for Windows 2.1: the PC view. helmd reaches the owner's Windows PC
// over a reverse ssh tunnel, so every call takes a few seconds, transfers
// carry ~11 s of fixed overhead and an offline PC answers 503. Hence: busy
// states on every action, no poll faster than 15 s, polls only while the PC
// view and the tab are on screen, and one clear "PC offline" state from
// GET /pc/status. Tabs: Overview (status, system, power, Claude), Files,
// PowerShell, Processes.

import {
  T, invoke, api, h, icon, enc, toast, fail, modal, ask, confirmBox, loop, app, cid, U,
  registerView, provideCommands, bytes, ago, runTransfer, isCancel, fileKind, KIND_ICON,
  contextMenu, copyText, sortable,
} from "./core.js";
import { newSession } from "./sidebar.js";

const TABS = [["overview", "Overview", "pulse"], ["files", "Files", "folder"], ["shell", "PowerShell", "shell"], ["procs", "Processes", "procs"]];
const STATUS_MS = 20000, SYSTEM_MS = 30000, PROCS_MS = 15000;
const HOME_FALLBACK = "C:/Users";

// ---------- shared PC state ----------
// status: last GET /pc/status; offline when it says so or helmd returned 503.
const PC = { status: null, err: null, checking: false, at: 0, system: null, sysErr: null, listeners: new Set() };
const changed = () => PC.listeners.forEach((fn) => { try { fn(); } catch { /* pane gone */ } });
const is503 = (e) => /HTTP 503/.test(String(e));
const errText = (e) => String(e && e.message ? e.message : e);
const offline = () => !!(PC.status && PC.status.online === false) || (PC.err != null && PC.errOffline);
const home = () => (PC.status && PC.status.home) || HOME_FALLBACK;
// Every PC call funnels through here so a 503 anywhere flips the view to offline.
async function pcApi(method, path, body = null, timeoutSecs = 60) {
  try { return await api(method, path, body, timeoutSecs); }
  catch (e) {
    if (is503(e)) { PC.status = { ...(PC.status || {}), online: false, error: errText(e).replace(/^HTTP 503:\s*/, "") }; PC.at = Date.now(); changed(); }
    throw e;
  }
}
const nice = (e) => (is503(e) ? "The PC is offline (helmd can't reach it right now)" : errText(e));

// One request in flight at a time; callers share it.
let statusP = null;
function checkStatus() { return statusP || (statusP = doCheck().finally(() => { statusP = null; })); }
async function doCheck() {
  PC.checking = true; changed();
  try {
    PC.status = await api("GET", "/pc/status", null, 40);
    PC.err = null; PC.errOffline = false;
  } catch (e) {
    PC.err = errText(e); PC.errOffline = is503(e);
    if (PC.errOffline) PC.status = { ...(PC.status || {}), online: false, error: PC.err.replace(/^HTTP 503:\s*/, "") };
  }
  PC.checking = false; PC.at = Date.now();
  changed();
}
async function loadSystem() {
  if (offline()) return;
  try { PC.system = await pcApi("GET", "/pc/system", null, 60); PC.sysErr = null; }
  catch (e) { PC.sysErr = nice(e); }
  changed();
}

// ---------- small helpers (Box look) ----------
const LIME = "var(--lime)", AMBER = "var(--amber)", RED = "var(--red)", GREY = "var(--text3)";
const tint = (p, warn = 75, crit = 90) => (p >= crit ? RED : p >= warn ? AMBER : LIME);
const dot = (color, pulse = false) => h("span", { class: `dot${pulse ? " bx-pulse" : ""}`, style: { background: color } });
function dur(s) {
  s = Math.max(0, Math.floor(s || 0));
  if (s < 60) return `${s}s`;
  if (s < 3600) return `${Math.floor(s / 60)}m`;
  if (s < 86400) return `${Math.floor(s / 3600)}h ${Math.floor((s % 3600) / 60)}m`;
  return `${Math.floor(s / 86400)}d ${Math.floor((s % 86400) / 3600)}h`;
}
const mb = (n) => (n == null ? "?" : n < 1024 ? `${Math.round(n)} MB` : `${(n / 1024).toFixed(1)} GB`);
const gb = (g) => (g >= 1000 ? `${(g / 1000).toFixed(1)} TB` : `${Math.round(g)} GB`);
const banner = (text, kind = "warn") => h("div", { class: `bx-banner ${kind}` }, icon("warn"), h("span", {}, text));
const sectionHead = (title, trailing, extra = null) => h("div", { class: "bx-sec-head" }, h("h3", {}, title), extra, trailing != null ? h("span", { class: "bx-sec-trail" }, trailing) : null);
const factRows = (pairs) => h("dl", { class: "bx-facts" }, pairs.filter((p) => p[1] != null && p[1] !== "").flatMap(([k, v, cls]) => [h("dt", {}, k), h("dd", { class: cls || "" }, v)]));
const skeletonRows = (n) => Array.from({ length: n }, () => h("div", { class: "bx-skel-row" }));
const working = (text) => h("div", { class: "bx-warming" }, h("span", { class: "spinner" }), text);
function meter(label, pct, right) {
  return h("div", { class: "bx-meter" },
    h("div", { class: "bx-meter-head" }, h("span", { class: "bx-meter-label" }, label), h("span", { class: "bx-meter-right mono" }, right)),
    h("div", { class: "bx-bar" }, h("i", { style: { width: `${Math.max(0, Math.min(100, pct || 0))}%`, background: tint(pct || 0) } })));
}
const SVGNS = "http://www.w3.org/2000/svg";
function sv(tag, attrs = {}, ...kids) {
  const e = document.createElementNS(SVGNS, tag);
  for (const [k, v] of Object.entries(attrs)) if (v != null && v !== false) e.setAttribute(k, v);
  for (const k of kids.flat()) if (k != null) e.append(k);
  return e;
}
// A ring gauge with a label and a detail line beside it (CPU, memory).
function gauge(label, pct, detail) {
  const r = 30, c = 2 * Math.PI * r, p = Math.max(0, Math.min(100, pct || 0)), color = tint(p);
  return h("div", { class: "pc-gauge" },
    h("div", { class: "bx-ring" },
      sv("svg", { viewBox: "0 0 76 76", class: "bx-ring-svg", "aria-hidden": "true" },
        sv("circle", { cx: 38, cy: 38, r, class: "bx-ring-track" }),
        sv("circle", { cx: 38, cy: 38, r, class: "bx-ring-arc", style: `stroke:${color};stroke-dasharray:${(c * p) / 100} ${c}` })),
      h("div", { class: "bx-ring-val", style: { color } }, `${Math.round(p)}%`)),
    h("div", { class: "pc-gauge-text" }, h("div", { class: "pc-gauge-label" }, label), h("div", { class: "pc-gauge-detail muted mono" }, detail)));
}
function segTabs(items, current, onpick) {
  const el = h("div", { class: "tabs bx-seg" });
  const render = (active) => el.replaceChildren(...items.map(([id, label]) =>
    h("button", { class: `tab${id === active ? " active" : ""}`, onclick: () => { onpick(id); render(id); } }, label)));
  render(current);
  return el;
}
const offlineCard = () => {
  const s = PC.status || {};
  return h("div", { class: "bx-card pc-offline" },
    h("div", { class: "pc-offline-head" }, dot(RED), h("strong", {}, "PC offline")),
    h("p", { class: "muted small" }, s.error || PC.err || "helmd can't reach the PC."),
    h("p", { class: "muted small" }, "Check that the PC is awake and its Helm tunnel is running, then check again."),
    h("div", {}, h("button", { class: "btn small", disabled: PC.checking, onclick: () => checkStatus() },
      PC.checking ? h("span", { class: "spinner" }) : icon("refresh"), PC.checking ? "Checking…" : "Check again")));
};

// Windows paths as helmd speaks them: forward slashes, "C:/" for a drive root.
const pjoin = (dir, name) => `${dir.replace(/[\\/]+$/, "")}/${name}`;
const nameOf = (p) => p.replace(/[\\/]+$/, "").split(/[\\/]/).pop();

// ---------- view shell ----------
let rootEl = null, tabsEl = null, bodyEl = null, headStatus = null;
let cur = "overview", visible = false, stops = [];
const panes = new Map();
const live = (tab) => () => visible && app.view === "pc" && cur === tab;
function addLoop(tab, fn, ms) { stops.push(loop(fn, ms, live(tab))); }
function stopAll() { stops.forEach((s) => s()); stops = []; }

function activate(tab, opts = {}) {
  if (!TABS.some((t) => t[0] === tab)) tab = "overview";
  stopAll();
  cur = tab;
  if (!rootEl) return;
  tabsEl.querySelectorAll(".tab").forEach((b) => b.classList.toggle("active", b.dataset.tab === tab));
  let p = panes.get(tab);
  if (!p) { p = BUILDERS[tab](); panes.set(tab, p); bodyEl.append(p.el); }
  panes.forEach((x, k) => x.el.classList.toggle("hidden", k !== tab));
  if (visible) p.start(opts); else p.pending = opts;
}

// 2.2 status bar: a light background check (one GET /pc/status a minute,
// skipped while a recent answer exists) and a subscription for the bar.
export function pcWatch(fn) { const f = () => fn({ status: PC.status, checking: PC.checking, offline: offline(), err: PC.err }); PC.listeners.add(f); f(); }
export function startPcWatch() {
  const tick = () => { if (app.unlocked && !document.hidden && Date.now() - PC.at > 50000) checkStatus(); };
  return loop(async () => tick(), 60000);
}
export function openPc(tab = "overview", opts = {}) { window.helmShowView("pc"); activate(tab, opts); }
export const newPcSession = (cwd = null) => newSession(cwd ? { harness: "pc", cwd } : { harness: "pc" });

function renderHeadStatus() {
  if (!headStatus) return;
  const s = PC.status;
  const kids = !s && PC.checking ? [h("span", { class: "spinner" }), "Checking PC…"]
    : offline() ? [dot(RED), "Offline"]
      : s && s.online ? [dot(LIME, true), "Online", s.latency_ms != null ? h("span", { class: "muted mono" }, ` · ${Math.round(s.latency_ms)} ms`) : null]
        : PC.err ? [dot(AMBER), "Status unknown"] : [dot(GREY), "Not checked"];
  headStatus.replaceChildren(...kids);
  headStatus.title = offline() ? ((s && s.error) || PC.err || "offline") : PC.at ? `Checked ${new Date(PC.at).toLocaleTimeString()}` : "";
}
PC.listeners.add(renderHeadStatus);

registerView("pc", {
  mount(el) {
    rootEl = el;
    el.classList.add("bx-view", "pc-view");
    tabsEl = h("nav", { class: "tabs bx-tabs", role: "tablist" },
      TABS.map(([id, label, ic]) => h("button", { class: "tab", "data-tab": id, role: "tab", onclick: () => activate(id) }, icon(ic, "bx-tab-ic"), label)));
    headStatus = h("span", { class: "pc-head-status small" });
    bodyEl = h("div", { class: "bx-body" });
    el.replaceChildren(h("header", { class: "view-head bx-head" }, h("h2", {}, "PC"), headStatus, tabsEl,
      h("span", { class: "bx-grow" }),
      h("button", { class: "btn small", title: "Start a Claude Code session on the Windows PC", onclick: () => newPcSession() }, icon("plus"), "New Claude session on PC")), bodyEl);
    renderHeadStatus();
    activate(cur);
  },
  show() {
    visible = true;
    setTimeout(() => {
      if (!visible) return;
      // Off the Overview tab nothing polls status; refresh a stale one once.
      if (cur !== "overview" && Date.now() - PC.at > 60000) checkStatus();
      const p = panes.get(cur);
      if (!p) { activate(cur); return; }
      stopAll();
      const o = p.pending || {};
      p.pending = null;
      p.start(o);
    }, 0);
  },
  hide() { visible = false; stopAll(); },
});

provideCommands(() => [
  ...TABS.map(([id, label]) => ({ group: "PC", title: `PC: ${label}`, run: () => openPc(id) })),
  { group: "PC", title: "New Claude session on PC…", run: () => newPcSession() },
  { group: "PC", title: "PC: Check status", run: () => { openPc("overview"); checkStatus(); } },
]);

// ================= Overview =================
const POWER = [
  ["restart", "Restart", "danger", "Restart the PC?", "Windows restarts after a short grace period. Unsaved work on the PC is lost; Cancel shutdown aborts it."],
  ["shutdown", "Shut down", "danger", "Shut down the PC?", "Windows shuts down after a short grace period. The PC stays offline until someone turns it on; Cancel shutdown aborts it."],
  ["sleep", "Sleep", "primary", "Put the PC to sleep?", "The PC goes offline until it wakes up, so Helm can't reach it in the meantime."],
];
function buildOverview() {
  const el = h("div", { class: "bx-pane bx-dash" });
  const top = h("div");
  const hero = h("div", { class: "bx-card bx-hero" });
  const res = h("div", { class: "bx-card" });
  const storage = h("div", { class: "bx-card" });
  const power = h("div", { class: "bx-card" });
  const claude = h("div", { class: "bx-card" });
  const powerBusy = { id: null };
  el.append(top, hero, h("div", { class: "bx-dash-grid" }, h("div", { class: "bx-col" }, res, storage), h("div", { class: "bx-col" }, claude, power)));

  const doPower = async (id, label, kind, title, text) => {
    if (id !== "cancel" && !(await confirmBox(title, text, label, kind))) return;
    powerBusy.id = id; render();
    try {
      const r = await pcApi("POST", `/pc/power/${id}`, null, 60);
      if (r.ok === false) toast(r.output || `${label} failed`, "bad");
      else toast(id === "cancel" ? "Pending shutdown or restart cancelled" : `${label}: sent to the PC`, "good");
    } catch (e) { fail(nice(e)); }
    powerBusy.id = null; render();
  };

  const render = () => {
    const s = PC.status, y = PC.system, off = offline();
    top.replaceChildren(off ? offlineCard() : PC.err ? banner(PC.err) : "");
    const color = off ? RED : s && s.online ? LIME : AMBER;
    hero.replaceChildren(
      dot(color, color === LIME),
      h("div", { class: "bx-hero-main" },
        h("div", { class: "bx-hero-title" }, (y && y.hostname) || (s && s.host) || "Windows PC"),
        h("div", { class: "bx-hero-sub muted" }, y ? [y.os, y.version, y.uptime_seconds != null ? `up ${dur(y.uptime_seconds)}` : null, y.user].filter(Boolean).join(" · ")
          : off ? "offline" : !s ? "checking…" : PC.sysErr || "loading system info…")),
      h("div", { class: "bx-hero-rates mono" },
        h("span", {}, s && s.latency_ms != null && !off ? `${Math.round(s.latency_ms)} ms` : "—"),
        h("span", { class: "muted" }, PC.checking ? "checking…" : PC.at ? `checked ${new Date(PC.at).toLocaleTimeString([], { hour: "2-digit", minute: "2-digit" })}` : ""),
        h("button", { class: "linkbtn small", disabled: PC.checking, onclick: () => { checkStatus().then(loadSystem); } }, "Refresh")));

    if (!y) res.replaceChildren(sectionHead("System"), off ? h("p", { class: "muted small" }, "Unavailable while the PC is offline.") : PC.sysErr ? banner(PC.sysErr) : h("div", {}, skeletonRows(4)));
    else {
      const memPct = y.mem_total_mb ? (y.mem_used_mb / y.mem_total_mb) * 100 : 0;
      res.replaceChildren(sectionHead("System", `${y.cores || "?"} cores`),
        h("div", { class: "pc-gauges" },
          gauge("Processor", y.cpu_pct, `${y.cores || "?"} cores`),
          gauge("Memory", memPct, `${mb(y.mem_used_mb)} of ${mb(y.mem_total_mb)}`)),
        factRows([["CPU", y.cpu], ["GPU", (y.gpus || []).map((g) => (typeof g === "string" ? g : g.name || JSON.stringify(g))).join(", ")],
          ["Battery", y.battery_pct != null ? `${Math.round(y.battery_pct)}%${y.on_ac ? " · plugged in" : y.on_ac === false ? " · on battery" : ""}` : "", y.battery_pct != null && y.battery_pct < 20 && !y.on_ac ? "bad" : ""],
          ["Claude", s && s.claude], ["Home", s && s.home, "mono"]]));
    }
    const disks = (y && y.disks) || [];
    storage.classList.toggle("hidden", !disks.length);
    storage.replaceChildren(sectionHead("Storage", `${disks.length} drive${disks.length === 1 ? "" : "s"}`),
      ...disks.map((d) => meter(`${d.mount}${d.label ? ` ${d.label}` : ""}`, d.used_pct, `${Math.round(d.used_pct)}% · ${gb(d.free_gb)} free of ${gb(d.total_gb)}`)));

    claude.replaceChildren(sectionHead("Claude Code on the PC", s && s.claude ? s.claude : null),
      h("p", { class: "muted small" }, "Starts a session that runs on the PC, in a Windows folder (default your home folder)."),
      h("div", { class: "bx-detail-actions" },
        h("button", { class: "btn primary small", disabled: off, onclick: () => newPcSession() }, icon("plus"), "New Claude session on PC"),
        h("button", { class: "btn ghost small", onclick: () => activate("files") }, icon("folder"), "Browse PC files")));

    const pb = (id, label, kind, title, text) => h("button", { class: `btn small ${kind === "danger" ? "danger" : ""}`, disabled: off || !!powerBusy.id, onclick: () => doPower(id, label, kind, title, text) },
      powerBusy.id === id ? h("span", { class: "spinner" }) : null, label);
    power.replaceChildren(sectionHead("Power"),
      h("div", { class: "bx-detail-actions" }, ...POWER.map((p) => pb(...p)),
        h("button", { class: "btn ghost small", disabled: off || !!powerBusy.id, title: "Abort a pending restart or shutdown", onclick: () => doPower("cancel", "Cancel shutdown") },
          powerBusy.id === "cancel" ? h("span", { class: "spinner" }) : null, "Cancel shutdown")),
      h("p", { class: "muted small" }, "Restart and shut down wait a short grace period first, so Cancel shutdown can still stop them."));
  };
  PC.listeners.add(render);
  render();
  return {
    el,
    start() {
      addLoop("overview", checkStatus, STATUS_MS);
      // System (~10 s on the PC) runs alongside status (~5 s), then every 30 s;
      // a 503 from either flips the view to offline.
      addLoop("overview", loadSystem, SYSTEM_MS);
    },
  };
}

// ================= Files =================
const FS = { cwd: null, entries: [], parent: null, loading: false, err: null, showHidden: false, drives: null, gen: 0 };
let filesUi = null;
const jobs = new Map(); // folder uploads to the PC

function buildFiles() {
  const el = h("div", { class: "bx-pane pc-files" });
  const path = h("input", { class: "mono fx-path", spellcheck: "false", placeholder: "C:/Users/…", "aria-label": "PC folder path" });
  path.addEventListener("keydown", (e) => { if (e.key === "Enter") { e.preventDefault(); list(path.value.trim() || home()); } });
  const drives = h("select", { class: "pc-drives", title: "Drive", onchange: (e) => e.target.value && list(e.target.value) });
  const up = h("button", { class: "icon-btn", title: "Up one folder", onclick: () => FS.parent && list(FS.parent) }, icon("arrowup"));
  const hiddenT = h("label", { class: "bx-toggle small" }, h("input", { type: "checkbox", onchange: (e) => { FS.showHidden = e.target.checked; render(); } }), "Hidden");
  const tools = h("div", { class: "bx-toolbar pc-ftools" },
    drives, up, path,
    h("button", { class: "icon-btn", title: "Refresh", onclick: () => list(FS.cwd || home()) }, icon("refresh")),
    hiddenT,
    h("button", { class: "btn ghost small", onclick: mkdir }, icon("plus"), "New folder"),
    h("button", { class: "btn ghost small", onclick: pickFolder }, icon("folder"), "Upload folder"),
    h("button", { class: "btn primary small", onclick: pickFiles }, icon("arrowup"), "Upload"),
    h("button", { class: "btn ghost small", title: "Start a Claude Code session on the PC in this folder", onclick: () => newPcSession(FS.cwd || home()) }, icon("terminal"), "Claude here"));
  const top = h("div");
  const jobsEl = h("div", { class: "fx-jobs" });
  const tbody = h("tbody");
  const table = h("table", { class: "fx-table", "aria-label": "PC files", "data-dirs-first": "" },
    h("thead", {}, h("tr", {}, h("th", { "data-sort": "text" }, "Name"), h("th", { class: "r", "data-sort": "num" }, "Size"), h("th", { class: "r", "data-sort": "num" }, "Modified"), h("th", { class: "r fx-acth" }, h("span", { class: "hidden" }, "Actions")))),
    tbody);
  sortable(table, "pc-files");
  const status = h("div", { class: "fx-status small muted" });
  el.append(tools, top, jobsEl, h("div", { class: "fx-wrap" }, table), status);
  filesUi = { path, drives, up, top, jobsEl, tbody, status };
  const onStatus = () => { if (filesUi && !FS.entries.length) render(); };
  PC.listeners.add(onStatus);
  return {
    el,
    async start(opts = {}) {
      if (opts.path) list(opts.path);
      else if (!FS.cwd) {
        // Start in the PC's home folder, which /pc/status reports.
        if (!PC.status) { FS.loading = true; render(); await checkStatus(); }
        if (!FS.cwd) list(home());
      }
      if (!FS.drives && !offline()) loadDrives();
    },
  };
}

async function loadDrives() {
  try { FS.drives = (await pcApi("GET", "/pc/drives", null, 45)).drives || []; } catch { FS.drives = null; }
  renderDrives();
}
function renderDrives() {
  if (!filesUi) return;
  const ds = FS.drives || [];
  const curDrive = (FS.cwd || "").slice(0, 3).toUpperCase();
  filesUi.drives.replaceChildren(
    ...(ds.length ? ds : [{ name: curDrive || "C:/" }]).map((d) => h("option", { value: d.name, selected: d.name.toUpperCase() === curDrive },
      d.free_gb != null ? `${d.name.replace(/\/$/, "")}  ${gb(d.free_gb)} free` : d.name.replace(/\/$/, ""))));
}

async function list(p, keep = false) {
  const gen = ++FS.gen;
  FS.loading = true; FS.err = null;
  if (filesUi) { filesUi.path.value = p; if (!keep) render(); }
  try {
    const r = await pcApi("GET", `/pc/fs/list?path=${enc(p)}&dirs_only=0`, null, 60);
    if (gen !== FS.gen) return;
    FS.cwd = r.path; FS.parent = r.parent || null;
    FS.entries = (r.entries || []).slice().sort((a, b) => (b.is_dir - a.is_dir) || a.name.localeCompare(b.name, undefined, { sensitivity: "base" }));
  } catch (e) {
    if (gen !== FS.gen) return;
    FS.err = nice(e);
    if (!FS.cwd) FS.entries = [];
  }
  FS.loading = false;
  if (filesUi) { filesUi.path.value = FS.cwd || p; renderDrives(); }
  render();
}

function render() {
  if (!filesUi) return;
  const u = filesUi;
  u.up.disabled = !FS.parent;
  u.top.replaceChildren(offline() && !FS.loading ? offlineCard() : FS.err ? banner(FS.err) : "");
  const shown = FS.entries.filter((e) => FS.showHidden || !e.hidden);
  if (FS.loading && !FS.entries.length) {
    u.tbody.replaceChildren(h("tr", { class: "fx-empty" }, h("td", { colspan: 4 }, h("span", { class: "spinner" }), " Listing the PC folder… (a few seconds over the tunnel)")));
  } else if (!shown.length) {
    u.tbody.replaceChildren(h("tr", { class: "fx-empty" }, h("td", { colspan: 4 }, FS.err ? "Couldn't list this folder." : "This folder is empty. Drop files here to upload them to the PC.")));
  } else {
    u.tbody.replaceChildren(...shown.map((e) => {
      const kind = fileKind(e.name, e.is_dir);
      return h("tr", { class: `${e.is_dir ? "dir" : ""}${e.hidden ? " pc-hidden" : ""}`, title: e.is_dir ? "" : "Double-click to download", onclick: () => e.is_dir && list(pjoin(FS.cwd, e.name)), ondblclick: () => !e.is_dir && download(e),
        oncontextmenu: (ev) => contextMenu(ev, [
          e.is_dir ? { label: "Open", icon: "folder", run: () => list(pjoin(FS.cwd, e.name)) } : null,
          { label: e.is_dir ? "Download as .zip…" : "Download…", icon: "arrowdown", run: () => download(e) },
          { label: "Send to Drop", icon: "drop", run: () => toDrop(e, null) },
          e.is_dir ? { label: "Start Claude here", icon: "terminal", run: () => newPcSession(pjoin(FS.cwd, e.name)) } : null,
          "-",
          { label: "Copy path", icon: "copy", run: () => copyText(pjoin(FS.cwd, e.name), "Path copied") },
          "-",
          { label: "Delete…", icon: "trash", danger: true, run: () => del(e) },
        ]) },
        h("td", { class: "fx-namecell" }, h("div", { class: "fx-name" }, h("span", { class: `fx-ic k-${kind}` }, icon(KIND_ICON[kind])), h("span", { class: "fx-fn" }, e.name), e.is_link ? h("span", { class: "muted small", title: "Link" }, " ↪") : null)),
        h("td", { class: "r small muted num", "data-v": e.is_dir ? "-1" : String(e.size || 0) }, e.is_dir ? "—" : bytes(e.size)),
        h("td", { class: "r small muted", "data-v": String(e.mtime || 0), title: e.mtime ? new Date(e.mtime * 1000).toLocaleString() : "" }, e.mtime ? ago(e.mtime) : ""),
        h("td", { class: "r fx-acts", onclick: (ev) => ev.stopPropagation(), ondblclick: (ev) => ev.stopPropagation() },
          h("button", { class: "icon-btn", title: e.is_dir ? "Download as .zip" : "Download", onclick: () => download(e) }, icon("arrowdown")),
          h("button", { class: "icon-btn", title: "Send to Drop", onclick: (ev) => toDrop(e, ev.currentTarget) }, icon("drop")),
          h("button", { class: "icon-btn fx-del", title: "Delete (to the Recycle Bin)", onclick: () => del(e) }, icon("trash"))));
    }));
  }
  const nd = shown.filter((e) => e.is_dir).length;
  u.status.textContent = FS.cwd ? `${FS.cwd} · ${nd} folder${nd === 1 ? "" : "s"}, ${shown.length - nd} file${shown.length - nd === 1 ? "" : "s"}${FS.loading ? " · loading…" : ""}` : "";
}

async function mkdir() {
  if (!FS.cwd) return;
  const n = await ask("New folder on the PC", "Name");
  if (!n || !n.trim()) return;
  if (/[\\/:*?"<>|]/.test(n)) { toast("A Windows name can't contain \\ / : * ? \" < > |", "bad"); return; }
  try { await pcApi("POST", "/pc/fs/mkdir", { path: pjoin(FS.cwd, n.trim()) }, 60); list(FS.cwd, true); } catch (e) { fail(nice(e)); }
}
async function del(e) {
  const dir = FS.cwd;
  if (!(await confirmBox(`Delete ${e.name}?`, "It moves to the Recycle Bin on the PC, so it can be restored from there."))) return;
  try {
    const r = await pcApi("POST", "/pc/fs/delete", { path: pjoin(dir, e.name) }, 90);
    toast(r && r.recycled === false ? `Deleted ${e.name}` : `Moved ${e.name} to the Recycle Bin`, "good");
    list(dir, true);
  } catch (er) { fail(nice(er)); }
}
// Saved the way Files saves: a Save-as dialog, then a tracked transfer.
async function download(e) {
  const name = e.is_dir ? `${e.name}.zip` : e.name;
  const dest = await T.dialog.save({ defaultPath: name, title: "Save as" });
  if (!dest) return;
  try {
    const n = await runTransfer("down", name, "download", { remotePath: pjoin(FS.cwd, e.name), dest, endpoint: "/pc/fs/download" });
    toast(`Saved ${name} (${bytes(n)})`, "good");
  } catch (er) { if (!isCancel(er)) fail(nice(er)); }
}
async function toDrop(e, btn) {
  if (btn) { btn.disabled = true; btn.replaceChildren(h("span", { class: "spinner" })); }
  toast(`Sending ${e.name} to Drop…`);
  try { await pcApi("POST", "/pc/to-drop", { path: pjoin(FS.cwd, e.name) }, 3600); toast(`${e.name} is in Drop`, "good"); }
  catch (er) { fail(nice(er)); }
  if (btn && btn.isConnected) { btn.disabled = false; btn.replaceChildren(icon("drop")); }
}

async function pickFiles() {
  const picked = await T.dialog.open({ multiple: true, title: `Upload to ${FS.cwd || home()} on the PC` });
  if (picked) uploadToPc(Array.isArray(picked) ? picked : [picked]);
}
async function pickFolder() {
  const picked = await T.dialog.open({ directory: true, multiple: false, title: `Upload a folder to ${FS.cwd || home()} on the PC` });
  if (picked) await uploadFolderToPc(Array.isArray(picked) ? picked[0] : picked, FS.cwd || home());
}

/** Upload local files or folders into the PC folder on screen. */
export async function uploadToPc(paths) {
  const dir = FS.cwd || home();
  let n = 0;
  for (const p of paths || []) {
    const name = nameOf(p);
    try { await runTransfer("up", name, "upload", { endpoint: "/pc/upload", localPath: p, fields: { dir } }); n++; }
    catch (e) {
      if (/: not a file$/.test(String(e))) { dismissFailedTransfer(name); await uploadFolderToPc(p, dir); }
      else if (!isCancel(e)) fail(nice(e));
    }
  }
  if (n) toast(`Uploaded ${n} file${n > 1 ? "s" : ""} to ${dir}`, "good");
  if (FS.cwd === dir) list(dir, true);
}
function dismissFailedTransfer(name) {
  const box = document.getElementById("transfers");
  if (!box) return;
  for (const x of box.querySelectorAll(".xfer.failed")) {
    const n = x.querySelector(".xfer-name");
    if (n && n.textContent === name) { const b = x.querySelector(".xfer-x"); if (b) b.click(); return; }
  }
}
// Folder uploads run in Rust (upload_folder with host "pc": /pc/fs/mkdir then
// one /pc/upload per file with rel). Progress arrives as "folder-upload".
T.event.listen("folder-upload", (e) => {
  const p = e.payload;
  const j = jobs.get(p.job);
  if (!j) return;
  j.done = p.done; j.total = p.total;
  if (p.error) j.errors.push(`${p.rel}: ${p.error}`);
  renderJob(j);
});
function renderJob(j) {
  const pct = j.total ? (j.done / j.total) * 100 : 0;
  const finished = j.result || j.fatal;
  j.el.className = `fx-job${j.fatal || j.errors.length ? " bad" : finished ? " ok" : ""}`;
  j.el.replaceChildren(
    h("div", { class: "fx-job-head" },
      finished ? icon(j.fatal || j.errors.length ? "warn" : "check", "fx-job-ic") : h("span", { class: "spinner" }),
      h("span", { class: "fx-job-text" }, j.result ? U.folderSummary(j.result) : U.folderProgressText(j.name, j.done, j.total, j.errors.length)),
      finished ? h("button", { class: "btn ghost small", onclick: () => { j.el.remove(); jobs.delete(j.id); } }, "Dismiss") : null),
    finished ? null : h("div", { class: `fx-bar${j.total ? "" : " indet"}` }, h("i", { style: { width: `${pct}%` } })),
    j.fatal ? h("div", { class: "err small" }, j.fatal) : null,
    j.errors.length ? h("details", { open: !!j.result }, h("summary", { class: "small err" }, `${j.errors.length} failed`),
      h("ul", { class: "fx-job-errs mono small" }, j.errors.map((x) => h("li", {}, x)))) : null);
}
async function uploadFolderToPc(localDir, remoteDir) {
  const j = { id: cid(), name: nameOf(localDir), done: 0, total: 0, errors: [], result: null, fatal: null, el: h("div") };
  jobs.set(j.id, j);
  if (filesUi) filesUi.jobsEl.append(j.el);
  renderJob(j);
  try {
    j.result = await invoke("upload_folder", { job: j.id, localDir, remoteDir, host: "pc" });
    j.errors = (j.result.failed || []).map((f) => `${f.rel}: ${f.error}`);
    toast(U.folderSummary(j.result), j.errors.length ? "bad" : "good");
  } catch (e) { j.fatal = nice(e); fail(j.fatal); }
  renderJob(j);
  if (FS.cwd === remoteDir) list(remoteDir, true);
}

/** main.js drag-drop: the hint while dragging over the PC view, and the drop. */
export const pcDropHint = () => `Drop to upload to ${FS.cwd || home()} on the PC`;
export function pcDrop(paths) {
  if (cur !== "files") activate("files");
  uploadToPc(paths);
}

// ================= PowerShell =================
function buildShell() {
  const el = h("div", { class: "bx-pane bx-shell" });
  const cmd = h("input", { class: "mono wide", placeholder: "PowerShell command (runs on the PC)", spellcheck: "false" });
  const cwd = h("input", { class: "mono bx-cwd pc-cwd", value: home(), spellcheck: "false", title: "Working directory on the PC" });
  const out = h("pre", { class: "bx-term mono" }, "Run a PowerShell command on the PC. Each call takes a few seconds over the tunnel.");
  const run = h("button", { class: "btn primary" }, icon("play"), "Run");
  const hist = [];
  let hi = -1;
  const go = async () => {
    const c = cmd.value.trim();
    if (!c || run.disabled) return;
    if ((U.riskyCommand(c) || /\b(Remove-Item|Format-Volume|Stop-Computer|Restart-Computer|Clear-Disk)\b/i.test(c))
      && !(await confirmBox("Run this on the PC?", h("code", { class: "mono" }, c), "Run"))) return;
    if (hist[0] !== c) hist.unshift(c);
    hi = -1;
    run.disabled = true;
    run.replaceChildren(h("span", { class: "spinner" }), "Running");
    out.textContent = `PS ${cwd.value.trim()}> ${c}\n…`;
    try {
      const r = await pcApi("POST", "/pc/shell", { cmd: c, cwd: cwd.value.trim() || null, timeout: 600 }, 640);
      out.textContent = `PS ${cwd.value.trim()}> ${c}\n${r.output || ""}\n[exit ${r.exit}]`;
      out.scrollTop = out.scrollHeight;
    } catch (e) { out.textContent = `PS ${cwd.value.trim()}> ${c}\n${nice(e)}`; }
    run.disabled = false;
    run.replaceChildren(icon("play"), "Run");
    cmd.select();
  };
  run.onclick = go;
  cmd.addEventListener("keydown", (e) => {
    if (e.key === "Enter") go();
    else if (e.key === "ArrowUp" && hist.length) { hi = Math.min(hi + 1, hist.length - 1); cmd.value = hist[hi]; e.preventDefault(); }
    else if (e.key === "ArrowDown") { hi = Math.max(hi - 1, -1); cmd.value = hi >= 0 ? hist[hi] : ""; e.preventDefault(); }
  });
  const offTop = h("div");
  PC.listeners.add(() => {
    offTop.replaceChildren(offline() ? banner("The PC is offline, so commands will fail until it is back.", "bad") : "");
    if (cwd.value === HOME_FALLBACK && PC.status && PC.status.home) cwd.value = PC.status.home;
  });
  el.append(offTop, h("div", { class: "bx-toolbar" }, cwd, cmd, run,
    h("button", { class: "btn ghost small", title: "Copy output", onclick: () => { navigator.clipboard.writeText(out.textContent); toast("Copied"); } }, icon("copy"))), out);
  return { el, start() { setTimeout(() => cmd.focus(), 30); } };
}

// ================= Processes =================
function buildProcs() {
  const st = { procs: null, err: null, sort: "cpu", q: "", paused: false, loading: false };
  const el = h("div", { class: "bx-pane" });
  const listEl = h("div", { class: "bx-list" });
  const trail = h("span", { class: "bx-sec-trail" });
  const search = h("input", { type: "search", class: "bx-search", placeholder: "Search name or window title (Enter)", spellcheck: "false" });
  search.addEventListener("keydown", (e) => { if (e.key === "Enter") { st.q = search.value.trim(); load(true); } });
  search.addEventListener("search", () => { if (!search.value && st.q) { st.q = ""; load(true); } });
  const pauseBtn = h("button", { class: "btn ghost small", onclick: () => { st.paused = !st.paused; render(); } });
  el.append(h("div", { class: "bx-toolbar" },
    segTabs([["cpu", "CPU time"], ["mem", "Memory"], ["time", "Newest"]], st.sort, (s) => { st.sort = s; load(true); }),
    search, pauseBtn, h("button", { class: "btn ghost small", onclick: () => load(true) }, icon("refresh"), "Refresh"), trail), listEl);
  const render = () => {
    pauseBtn.replaceChildren(icon(st.paused ? "play" : "stop"), st.paused ? "Resume" : "Pause");
    trail.replaceChildren(st.loading ? h("span", { class: "spinner" }) : "", st.paused ? " paused" : ` every 15s · ${(st.procs || []).length}`);
    if (!st.procs) { listEl.replaceChildren(offline() ? offlineCard() : st.err ? banner(st.err) : h("div", {}, skeletonRows(10))); return; }
    const kids = offline() ? [offlineCard()] : st.err ? [banner(st.err)] : [];
    if (!st.procs.length) kids.push(h("div", { class: "empty bx-empty" }, h("p", {}, "No matching processes.")));
    else kids.push(sortable(h("table", { class: "bx-table" },
      h("thead", {}, h("tr", {}, h("th", { "data-sort": "text" }, "Process"), h("th", { class: "r", "data-sort": "num" }, "CPU time"), h("th", { class: "r", "data-sort": "num" }, "Memory"), h("th", { class: "r", "data-sort": "num" }, "Started"))),
      h("tbody", {}, st.procs.map((p) => h("tr", { tabindex: "0", onclick: () => procSheet(p, () => load(true)), onkeydown: (e) => e.key === "Enter" && procSheet(p, () => load(true)),
        oncontextmenu: (e) => contextMenu(e, [
          { label: "Details…", icon: "list", run: () => procSheet(p, () => load(true)) },
          { label: "End process…", icon: "x", danger: true, run: () => endProc(p, () => load(true)) },
          "-",
          { label: "Copy PID", icon: "copy", run: () => copyText(p.pid, `Copied PID ${p.pid}`) },
          { label: "Copy name", icon: "copy", run: () => copyText(p.name, "Name copied") },
        ]) },
        h("td", { class: "bx-proc-cell", "data-v": p.name || "" },
          h("div", { class: "bx-row-title" }, h("strong", {}, p.name), h("span", { class: "mono muted small" }, String(p.pid))),
          p.title ? h("div", { class: "small muted bx-args", title: p.title }, p.title) : null),
        h("td", { class: "r mono", "data-v": String(p.cpu_s || 0) }, dur(p.cpu_s)),
        h("td", { class: "r mono", "data-v": String(p.rss_mb || 0) }, mb(p.rss_mb)),
        h("td", { class: "r mono muted", title: p.started || "", "data-v": String(Date.parse(p.started || "") || 0) }, startedAgo(p.started)))))), "pc-procs"));
    listEl.replaceChildren(...kids);
  };
  async function load(force = false) {
    if ((st.paused && !force) || st.loading) return;
    st.loading = true; render();
    try { st.procs = (await pcApi("GET", `/pc/procs?sort=${st.sort}&limit=60&q=${enc(st.q)}`, null, 45)).procs || []; st.err = null; }
    catch (e) { st.err = nice(e); }
    st.loading = false;
    render();
  }
  render();
  return { el, start() { addLoop("procs", () => load(false), PROCS_MS); } };
}
function startedAgo(s) {
  const t = s ? Date.parse(s) : NaN;
  return Number.isFinite(t) ? ago(t / 1000) : "";
}
// Context-menu path: the same kill call as the sheet, behind a confirm box.
async function endProc(p, reload) {
  if (!(await confirmBox(`End ${p.name} (${p.pid})?`, "It ends on the PC. Unsaved work in it is lost.", "End process"))) return;
  try {
    const r = await pcApi("POST", `/pc/procs/${p.pid}/kill`, null, 45);
    if (r.ok) toast(`Ended ${p.name} (${p.pid})`, "good"); else toast(r.error || "Couldn't end the process", "bad");
  } catch (e) { fail(nice(e)); }
  reload();
}
function procSheet(p, reload) {
  const confirmRow = h("div", { class: "bx-confirm hidden" });
  const kill = async (btn) => {
    btn.disabled = true;
    btn.replaceChildren(h("span", { class: "spinner" }), "Ending…");
    try {
      const r = await pcApi("POST", `/pc/procs/${p.pid}/kill`, null, 45);
      if (r.ok) toast(`Ended ${p.name} (${p.pid})`, "good"); else toast(r.error || "Couldn't end the process", "bad");
    } catch (e) { fail(nice(e)); }
    confirmRow.classList.add("hidden");
    reload();
  };
  const askKill = () => {
    confirmRow.classList.remove("hidden");
    const go = h("button", { class: "btn small danger", onclick: () => kill(go) }, "End process");
    confirmRow.replaceChildren(h("span", {}, `End ${p.name} (${p.pid}) on the PC? Unsaved work in it is lost.`),
      h("button", { class: "btn ghost small", onclick: () => confirmRow.classList.add("hidden") }, "Cancel"), go);
  };
  modal(`${p.name} (${p.pid})`, h("div", { class: "bx-proc-sheet" },
    factRows([["PID", String(p.pid), "mono"], ["Window", p.title], ["CPU time", dur(p.cpu_s)], ["Memory", mb(p.rss_mb)],
      ["Started", p.started ? `${p.started.replace("T", " ")} (${startedAgo(p.started)} ago)` : ""]]),
    h("div", { class: "bx-detail-actions" }, h("button", { class: "btn small danger", onclick: askKill }, icon("x"), "End process")),
    confirmRow), [{ label: "Close", kind: "primary", result: null }], { wide: true });
}

const BUILDERS = { overview: buildOverview, files: buildFiles, shell: buildShell, procs: buildProcs };
