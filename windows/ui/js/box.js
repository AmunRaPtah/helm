// Helm for Windows 2.0: the Box controller (iOS parity). Dashboard, docker,
// systemd, processes, network, cron, quick actions, plus the 1.x tools
// (tmux, shell, GPU burst, reaper). Every poll runs only while Box is the
// visible view and its tab is the current one.

import {
  api, h, icon, enc, toast, fail, modal, confirmBox, textSheet, loop, app,
  registerView, provideCommands, bytes, rate, ago, U, hstyle, reducedMotion,
  contextMenu, copyText, sortable,
} from "./core.js";

const TABS = [
  ["dashboard", "Dashboard", "pulse"], ["containers", "Containers", "box"], ["services", "Services", "service"],
  ["procs", "Processes", "procs"], ["network", "Network", "network"], ["cron", "Cron", "clock"],
  ["actions", "Actions", "bolt"], ["tmux", "tmux", "tmux"], ["shell", "Shell", "shell"],
  ["burst", "Burst", "burst"], ["reaper", "Reaper", "reaper"],
];

// ---------- shell of the view ----------
let rootEl = null, tabsEl = null, bodyEl = null;
let cur = "dashboard", visible = false;
let stops = [];
const panes = new Map(); // tab -> {el, start(opts)}

const live = (tab) => () => visible && app.view === "box" && cur === tab;
function addLoop(tab, fn, ms) { const s = loop(fn, ms, live(tab)); stops.push(s); return s; }
function stopAll() { stops.forEach((s) => s()); stops = []; }

function activate(tab, opts = {}) {
  if (!TABS.some((t) => t[0] === tab)) tab = "dashboard";
  stopAll();
  cur = tab;
  if (!rootEl) return;
  tabsEl.querySelectorAll(".tab").forEach((b) => b.classList.toggle("active", b.dataset.tab === tab));
  let p = panes.get(tab);
  if (!p) {
    p = BUILDERS[tab]();
    panes.set(tab, p);
    bodyEl.append(p.el);
  }
  panes.forEach((x, k) => x.el.classList.toggle("hidden", k !== tab));
  if (visible) p.start(opts);
  else p.pending = opts;
}

export function openBox(tab, opts = {}) { activate(tab, opts); }

registerView("box", {
  mount(el) {
    rootEl = el;
    el.classList.add("bx-view");
    tabsEl = h("nav", { class: "tabs bx-tabs", role: "tablist" },
      TABS.map(([id, label, ic]) => h("button", { class: "tab", "data-tab": id, role: "tab", onclick: () => activate(id) }, icon(ic, "bx-tab-ic"), label)));
    bodyEl = h("div", { class: "bx-body" });
    el.replaceChildren(h("header", { class: "view-head bx-head" }, h("h2", {}, "Box"), tabsEl), bodyEl);
    activate(cur);
  },
  show() {
    visible = true;
    // app.view may be set right after show(); start on the next tick.
    setTimeout(() => {
      if (!visible) return;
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
  ...TABS.map(([id, label]) => ({ group: "Box", title: `Box: ${label}`, run: () => { window.helmShowView("box"); openBox(id); } })),
  ...(QA.list || []).map((a) => ({ group: "Box", title: `Run action: ${a.title}`, hint: (a.cmd || "").slice(0, 70), run: () => runAction(a) })),
]);

// ---------- small helpers ----------
const SVGNS = "http://www.w3.org/2000/svg";
function sv(tag, attrs = {}, ...kids) {
  const e = document.createElementNS(SVGNS, tag);
  for (const [k, v] of Object.entries(attrs)) if (v != null && v !== false) e.setAttribute(k, v);
  for (const k of kids.flat()) if (k != null) e.append(k.nodeType ? k : document.createTextNode(String(k)));
  return e;
}
const LIME = "var(--lime)", AMBER = "var(--amber)", RED = "var(--red)", GREY = "var(--text3)";
const tint = (p, warn = 75, crit = 90) => (p >= crit ? RED : p >= warn ? AMBER : LIME);
const dot = (color, pulse = false) => h("span", { class: `dot${pulse ? " bx-pulse" : ""}`, style: { background: color } });
const pad2 = (n) => String(n).padStart(2, "0");
const hhmm = (t) => { const d = new Date(t * 1000); return `${pad2(d.getHours())}:${pad2(d.getMinutes())}`; };
function dur(s) {
  s = Math.max(0, Math.floor(s || 0));
  if (s < 60) return `${s}s`;
  if (s < 3600) return `${Math.floor(s / 60)}m`;
  if (s < 86400) return `${Math.floor(s / 3600)}h ${Math.floor((s % 3600) / 60)}m`;
  return `${Math.floor(s / 86400)}d ${Math.floor((s % 86400) / 3600)}h`;
}
const midTrunc = (s, n = 140) => (s && s.length > n ? `${s.slice(0, Math.ceil(n * 0.62))}…${s.slice(-Math.floor(n * 0.33))}` : s || "");
const errText = (e) => String(e && e.message ? e.message : e);
const banner = (text, kind = "warn") => h("div", { class: `bx-banner ${kind}` }, icon("warn"), h("span", {}, text));
const sectionHead = (title, trailing, extra = null) => h("div", { class: "bx-sec-head" }, h("h3", {}, title), extra, trailing != null ? h("span", { class: "bx-sec-trail" }, trailing) : null);
function searchBox(placeholder, oninput) {
  const i = h("input", { type: "search", class: "bx-search", placeholder, spellcheck: "false" });
  if (oninput) i.addEventListener("input", () => oninput(i.value));
  return i;
}
function segTabs(items, current, onpick) {
  const el = h("div", { class: "tabs bx-seg" });
  const render = (active) => el.replaceChildren(...items().map(([id, label]) =>
    h("button", { class: `tab${id === active ? " active" : ""}`, onclick: () => { onpick(id); render(id); } }, label)));
  render(current);
  el.refresh = render;
  return el;
}
const toggle = (label, checked, onchange) => h("label", { class: "bx-toggle" },
  h("input", { type: "checkbox", checked, onchange: (e) => onchange(e.target.checked) }), label);
function factRows(pairs) {
  return h("dl", { class: "bx-facts" }, pairs.filter((p) => p[1] != null && p[1] !== "").flatMap(([k, v, cls]) => [h("dt", {}, k), h("dd", { class: cls || "" }, v)]));
}
function skeletonRows(n) { return Array.from({ length: n }, () => h("div", { class: "bx-skel-row" })); }

// ---------- log viewer (shared) ----------
function logViewer(title, loader) {
  let follow = true, wrap = true, text = "", filter = "", open = true, loaded = false;
  const out = h("div", { class: "bx-log mono wrap", tabindex: "0" });
  const status = h("span", { class: "small muted bx-log-status" }, "Loading…");
  const filt = h("input", { type: "search", class: "bx-search", placeholder: "Filter lines", spellcheck: "false" });
  const render = () => {
    const q = filter.toLowerCase();
    const lines = text.split("\n").filter((l) => !q || l.toLowerCase().includes(q));
    const frag = document.createDocumentFragment();
    for (const l of lines) {
      const low = l.toLowerCase();
      const cls = /error|fatal|panic|traceback/.test(low) ? "e" : low.includes("warn") ? "w" : "";
      frag.append(h("div", { class: `bx-ll ${cls}` }, l || " "));
    }
    if (!lines.length || (lines.length === 1 && !lines[0])) frag.append(h("div", { class: "bx-ll muted" }, text ? "No lines match." : "(no output)"));
    out.replaceChildren(frag);
    if (follow) out.scrollTop = out.scrollHeight;
  };
  const load = async () => {
    try {
      const r = await loader();
      const t = typeof r === "string" ? r : (r && (r.output ?? r.text)) || "";
      if (!loaded || t !== text) { text = t; loaded = true; render(); }
      status.textContent = `${r && r.ok === false ? "error · " : ""}updated ${hhmm(Date.now() / 1000)}`;
    } catch (e) { status.textContent = errText(e); if (!loaded) { text = errText(e); loaded = true; render(); } }
  };
  filt.addEventListener("input", () => { filter = filt.value; render(); });
  const bar = h("div", { class: "bx-log-bar" },
    toggle("Follow tail", true, (v) => { follow = v; if (v) { out.scrollTop = out.scrollHeight; load(); } }),
    toggle("Wrap", true, (v) => { wrap = v; out.classList.toggle("wrap", v); }),
    filt,
    h("button", { class: "btn ghost small", onclick: load }, icon("refresh"), "Refresh"),
    h("button", { class: "btn ghost small", onclick: () => { navigator.clipboard.writeText(text); toast("Copied"); } }, icon("copy"), "Copy all"),
    status);
  const stop = loop(load, 5000, () => open && (follow || !loaded));
  modal(title, h("div", { class: "bx-logsheet" }, bar, out), [{ label: "Close", kind: "primary", result: null }], { wide: true })
    .then(() => { open = false; stop(); });
}
const unitLogs = (name, lines = 300, priority = "") => logViewer(`${name}${priority ? " · errors" : ""}`,
  () => api("GET", `/box/units/${enc(name)}/logs?lines=${lines}${priority ? `&priority=${priority}` : ""}`, null, 35));
const dockerLogs = (name, lines = 300) => logViewer(`${name} · logs`, () => api("GET", `/box/docker/${enc(name)}/logs?lines=${lines}`, null, 45));

// ---------- quick actions (shared by dashboard, manager, palette) ----------
const QA = { list: null, running: null, listeners: new Set() };
const qaChanged = () => QA.listeners.forEach((f) => { try { f(); } catch { /* pane gone */ } });
async function loadActions() {
  try { QA.list = (await api("GET", "/box/actions")).actions || []; qaChanged(); } catch { /* silent, as iOS */ }
}
async function saveActions(list) {
  try { QA.list = (await api("PUT", "/box/actions", { actions: list })).actions || []; qaChanged(); return true; }
  catch (e) { fail(e); return false; }
}
const ICON_SET = ["bolt", "pulse", "cpu", "terminal", "service", "box", "network", "lock", "warn", "trash", "refresh", "wrench", "clock", "search", "files", "globe", "burst", "reaper", "procs", "shell"];
const SF_MAP = {
  "exclamationmark.octagon": "warn", "exclamationmark.triangle": "warn", internaldrive: "box", memorychip: "cpu",
  cpu: "cpu", trash: "trash", "lock.shield": "lock", lock: "lock", "arrow.clockwise": "refresh", "arrow.triangle.2.circlepath": "refresh",
  terminal: "terminal", network: "network", "shippingbox": "box", clock: "clock", wrench: "wrench", "wrench.and.screwdriver": "wrench",
  magnifyingglass: "search", folder: "files", globe: "globe", "waveform.path.ecg": "pulse", gearshape: "service", bolt: "bolt",
};
const actIcon = (name) => (ICON_SET.includes(name) ? name : SF_MAP[name] || "bolt");
const actTimeout = (a) => Number(a.timeout) || 120;

async function runAction(a) {
  if (QA.running) { toast("An action is already running"); return; }
  if (a.confirm && !(await confirmBox(`Run "${a.title}"?`, h("code", { class: "mono" }, a.cmd), "Run", "danger"))) return;
  QA.running = a.id; qaChanged();
  const body = h("div", { class: "bx-run" }, h("div", { class: "bx-run-head" }, h("span", { class: "spinner" }), h("span", { class: "muted" }, "Running…")),
    h("pre", { class: "mono bx-run-out" }, a.cmd));
  let text = "";
  modal(a.title, body, [
    { label: "Copy", value: () => { navigator.clipboard.writeText(text); toast("Copied"); return undefined; } },
    { label: "Close", kind: "primary", result: null }], { wide: true });
  const t0 = performance.now();
  let r;
  try { r = await api("POST", `/box/actions/${enc(a.id)}/run`, null, actTimeout(a) + 20); }
  catch (e) { r = { ok: false, exit: -1, output: errText(e), duration: (performance.now() - t0) / 1000 }; }
  QA.running = null; qaChanged();
  const code = r.exit ?? (r.ok ? 0 : -1);
  text = r.output || "";
  body.replaceChildren(
    h("div", { class: "bx-run-head" },
      h("span", { class: `bx-chip ${code === 0 ? "ok" : "bad"}` }, `exit ${code}`),
      h("span", { class: "muted mono small" }, `${Number(r.duration || 0).toFixed(1)}s`)),
    h("pre", { class: "mono bx-run-out" }, text || "(no output)"));
}

// ---------- GPU burst (shared) ----------
const BURST = { models: null, busy: new Set(), listeners: new Set(), inflight: false };
const burstChanged = () => BURST.listeners.forEach((f) => { try { f(); } catch { /* */ } });
async function loadBurst(quiet = true) {
  if (BURST.inflight) return;
  BURST.inflight = true;
  try { BURST.models = (await api("GET", "/box/burst", null, 120)).models || []; BURST.error = null; }
  catch (e) { BURST.error = errText(e); if (!quiet) fail(e); }
  BURST.inflight = false;
  burstChanged();
}
async function burstAction(m, action) {
  if (action === "release" && !(await confirmBox(`Release ${m.model.toUpperCase()}?`, "Lets the container scale to zero. A chat using it will cold-start again (~3 min).", "Release"))) return;
  BURST.busy.add(m.model); burstChanged();
  try {
    const r = await api("POST", `/box/burst/${enc(m.model)}/${action}`, null, 120);
    if (r.ok === false) toast(r.error || r.detail || `${action} failed`, "bad");
    else toast(`${m.model}: ${(r.detail || "ok").split("\n")[0].slice(0, 140)}`, "good");
    if (action === "status" && r.detail) m.detail = r.detail;
  } catch (e) { fail(e); }
  BURST.busy.delete(m.model);
  burstChanged();
  if (action !== "status") setTimeout(() => loadBurst(), 1500);
}

// ================= Dashboard =================
const CHART_SERIES = [
  ["cpu", "CPU"], ["mem", "Memory"], ["swap", "Swap"], ["load", "Load"], ["net", "Network"], ["disk", "Disk I/O"],
];
function alertIcon(kind) {
  return { disk: "box", memory: "cpu", swap: "refresh", load: "pulse", unit: "gear", container: "box" }[kind] || "warn";
}

function ring(label, pct, shown, color) {
  const r = 30, c = 2 * Math.PI * r, p = Math.max(0, Math.min(100, pct || 0));
  return h("div", { class: "bx-ring" },
    sv("svg", { viewBox: "0 0 76 76", class: "bx-ring-svg", "aria-hidden": "true" },
      sv("circle", { cx: 38, cy: 38, r, class: "bx-ring-track" }),
      sv("circle", { cx: 38, cy: 38, r, class: "bx-ring-arc", style: `stroke:${color};stroke-dasharray:${(c * p) / 100} ${c}` })),
    h("div", { class: "bx-ring-val", style: { color } }, shown),
    h("div", { class: "bx-ring-label" }, label));
}

// Monotone cubic (Fritsch-Butland) through screen points.
function monoPath(pts) {
  const n = pts.length;
  if (n < 2) return "";
  const f = (v) => v.toFixed(1);
  if (n === 2) return `M${f(pts[0][0])},${f(pts[0][1])}L${f(pts[1][0])},${f(pts[1][1])}`;
  const m = [];
  for (let i = 0; i < n - 1; i++) { const dx = pts[i + 1][0] - pts[i][0]; m.push(dx ? (pts[i + 1][1] - pts[i][1]) / dx : 0); }
  const t = [m[0]];
  for (let i = 1; i < n - 1; i++) {
    const d0 = pts[i][0] - pts[i - 1][0], d1 = pts[i + 1][0] - pts[i][0];
    t.push(m[i - 1] * m[i] <= 0 ? 0 : (3 * (d0 + d1)) / ((2 * d1 + d0) / m[i - 1] + (d1 + 2 * d0) / m[i]));
  }
  t.push(m[n - 2]);
  let d = `M${f(pts[0][0])},${f(pts[0][1])}`;
  for (let i = 0; i < n - 1; i++) {
    const dx = (pts[i + 1][0] - pts[i][0]) / 3;
    d += `C${f(pts[i][0] + dx)},${f(pts[i][1] + t[i] * dx)},${f(pts[i + 1][0] - dx)},${f(pts[i + 1][1] - t[i + 1] * dx)},${f(pts[i + 1][0])},${f(pts[i + 1][1])}`;
  }
  return d;
}

function drawChart(wrap, points, series, cpus) {
  if (!points || points.length < 2) { wrap.replaceChildren(h("div", { class: "bx-skel bx-chart-skel" })); return; }
  const W = Math.max(240, wrap.clientWidth || 600), H = 160, L = 46, R = 8, Tp = 8, B = 20;
  const t0 = points[0].t, t1 = points[points.length - 1].t || t0 + 1;
  const x = (t) => L + ((t - t0) / Math.max(1, t1 - t0)) * (W - L - R);
  let keys, max, fmt, rule = null;
  if (series === "net" || series === "disk") {
    keys = series === "net" ? [["rx", "in", LIME], ["tx", "out", AMBER]] : [["rd", "read", LIME], ["wr", "write", AMBER]];
    max = Math.max(1024, ...points.flatMap((p) => keys.map(([k]) => p[k] || 0))) * 1.1;
    fmt = (v) => rate(v).replace("/s", "");
  } else if (series === "load") {
    keys = [["load", "load", LIME]];
    const c = cpus || 1;
    max = Math.max(c, ...points.map((p) => p.load || 0)) * 1.1;
    fmt = (v) => v.toFixed(v < 10 ? 1 : 0);
    rule = c;
  } else {
    keys = [[series, series, LIME]];
    max = 100;
    fmt = (v) => `${Math.round(v)}%`;
  }
  const y = (v) => Tp + (1 - Math.min(v, max) / max) * (H - Tp - B);
  const svg = sv("svg", { width: W, height: H, class: "bx-chart-svg", role: "img", "aria-label": `${series} history` });
  for (const f of [0, 0.5, 1]) {
    const v = max * f, yy = y(v);
    svg.append(sv("line", { x1: L, x2: W - R, y1: yy, y2: yy, class: "bx-grid" }),
      sv("text", { x: L - 6, y: yy + 3, class: "bx-axis", "text-anchor": "end" }, fmt(v)));
  }
  for (let i = 0; i < 4; i++) {
    const t = t0 + ((t1 - t0) * i) / 3;
    svg.append(sv("text", { x: x(t), y: H - 5, class: "bx-axis", "text-anchor": i === 0 ? "start" : i === 3 ? "end" : "middle" }, hhmm(t)));
  }
  if (rule != null) svg.append(sv("line", { x1: L, x2: W - R, y1: y(rule), y2: y(rule), class: "bx-rule" }));
  keys.forEach(([k, , color], idx) => {
    const pts = points.map((p) => [x(p.t), y(p[k] || 0)]);
    const line = monoPath(pts);
    if (keys.length === 1 || idx === 0) {
      if (keys.length === 1) svg.append(sv("path", { d: `${line}L${pts[pts.length - 1][0].toFixed(1)},${y(0)}L${pts[0][0].toFixed(1)},${y(0)}Z`, class: "bx-area", style: `fill:${color}` }));
    }
    svg.append(sv("path", { d: line, class: "bx-line", style: `stroke:${color}` }));
  });
  // hover readout
  const vline = sv("line", { y1: Tp, y2: H - B, class: "bx-hover-line", visibility: "hidden" });
  svg.append(vline);
  const readout = h("div", { class: "bx-readout hidden" });
  svg.addEventListener("mousemove", (e) => {
    const bx = svg.getBoundingClientRect();
    const px = e.clientX - bx.left;
    let best = 0, bd = Infinity;
    points.forEach((p, i) => { const d = Math.abs(x(p.t) - px); if (d < bd) { bd = d; best = i; } });
    const p = points[best], xx = x(p.t);
    vline.setAttribute("x1", xx); vline.setAttribute("x2", xx); vline.setAttribute("visibility", "visible");
    readout.replaceChildren(h("span", { class: "muted" }, hhmm(p.t)), ...keys.map(([k, lbl, color]) =>
      h("span", {}, h("i", { style: { background: color } }), keys.length > 1 ? `${lbl} ` : "", series === "net" || series === "disk" ? rate(p[k] || 0) : series === "load" ? (p.load || 0).toFixed(2) : `${(p[k] || 0).toFixed(1)}%`)));
    readout.classList.remove("hidden");
    readout.style.left = `${Math.min(Math.max(xx + 10, 0), W - 160)}px`;
  });
  svg.addEventListener("mouseleave", () => { vline.setAttribute("visibility", "hidden"); readout.classList.add("hidden"); });
  const legend = keys.length > 1 ? h("div", { class: "bx-legend" }, keys.map(([, lbl, color]) => h("span", {}, h("i", { style: { background: color } }), lbl))) : null;
  wrap.replaceChildren(...[svg, readout, legend].filter(Boolean));
}

function buildDashboard() {
  const st = { ov: null, err: null, metrics: null, series: "cpu", minutes: 15, tick: 0, metricsBusy: false };
  const el = h("div", { class: "bx-pane bx-dash" });
  const bannerEl = h("div");
  const hero = h("div", { class: "bx-card bx-hero" });
  const rings = h("div", { class: "bx-card bx-rings" });
  const chartWrap = h("div", { class: "bx-chart" });
  const seriesTabs = segTabs(() => CHART_SERIES, st.series, (id) => { st.series = id; renderChart(); });
  const rangeTabs = segTabs(() => [[15, "15m"], [60, "1h"]], st.minutes, (m) => { st.minutes = m; loadMetrics(); });
  const chartCard = h("div", { class: "bx-card bx-chart-card" }, h("div", { class: "bx-chart-head" }, seriesTabs, rangeTabs), chartWrap);
  const attention = h("div", { class: "bx-card bx-attn" });
  const tiles = h("div", { class: "bx-tiles" });
  const pills = h("div", { class: "bx-pills" });
  const pillsCard = h("div", { class: "bx-card" },
    sectionHead("Quick actions", null, h("button", { class: "linkbtn bx-sec-link", onclick: () => activate("actions") }, "Edit")), pills);
  const storage = h("div", { class: "bx-card hidden" });
  const burst = h("div", { class: "bx-card hidden" });
  el.append(bannerEl, hero,
    h("div", { class: "bx-dash-grid" },
      h("div", { class: "bx-col" }, rings, chartCard, pillsCard, storage, burst),
      h("div", { class: "bx-col" }, attention, tiles)));

  const renderHero = () => {
    const o = st.ov, s = (o && o.system) || {}, l = (o && o.latest) || {}, alerts = (o && o.alerts) || [];
    const color = st.err || !o ? AMBER : alerts.some((a) => a.level === "crit") ? RED : alerts.length ? AMBER : LIME;
    hero.replaceChildren(
      dot(color, color !== LIME),
      h("div", { class: "bx-hero-main" },
        h("div", { class: "bx-hero-title" }, s.hostname || "box"),
        h("div", { class: "bx-hero-sub muted" }, o ? `up ${dur(s.uptime_seconds)} · ${s.cpus} CPUs · ${Math.round((s.mem_total_mb || 0) / 1024)} GB RAM` : "connecting…")),
      h("div", { class: "bx-hero-rates mono" },
        h("span", { style: { color: LIME } }, `↓ ${rate(l.rx)}`), h("span", { style: { color: AMBER } }, `↑ ${rate(l.tx)}`)));
  };
  const renderRings = () => {
    const o = st.ov;
    if (!o) { rings.replaceChildren(...Array.from({ length: 4 }, () => h("div", { class: "bx-ring bx-skel-ring" }))); return; }
    const s = o.system || {}, l = o.latest || {};
    const mem = l.mem ?? s.mem_used_pct ?? (s.mem_total_mb ? (100 * s.mem_used_mb) / s.mem_total_mb : 0);
    const load1 = (s.loadavg || [0])[0], lp = (load1 / (s.cpus || 1)) * 100;
    rings.replaceChildren(
      ring("CPU", l.cpu, `${Math.round(l.cpu || 0)}%`, tint(l.cpu || 0)),
      ring("Mem", mem, `${Math.round(mem || 0)}%`, tint(mem || 0)),
      ring("Load", lp, load1.toFixed(1), tint(lp, 100, 200)),
      ring("Disk", s.disk_used_pct, `${Math.round(s.disk_used_pct || 0)}%`, tint(s.disk_used_pct || 0)));
  };
  const renderChart = () => drawChart(chartWrap, st.metrics, st.series, st.ov && st.ov.system && st.ov.system.cpus);
  new ResizeObserver(() => st.metrics && renderChart()).observe(chartWrap);
  const routeAlert = (a) => {
    if (a.kind === "unit") return a.target ? unitLogs(a.target, 300) : activate("services", { scope: "failed" });
    if (a.kind === "container") return a.target ? dockerLogs(a.target, 300) : activate("containers");
    if (["memory", "swap", "load"].includes(a.kind)) return activate("procs");
    return activate("actions");
  };
  const renderAttention = () => {
    const alerts = (st.ov && st.ov.alerts) || [];
    const crit = alerts.some((a) => a.level === "crit");
    attention.classList.toggle("crit", crit);
    attention.replaceChildren(
      sectionHead("Attention", st.ov ? (alerts.length ? `${alerts.length}` : "all clear") : ""),
      !st.ov ? h("div", {}, skeletonRows(3)) : !alerts.length ? h("p", { class: "muted bx-attn-empty" }, "Nothing needs you right now.")
        : h("div", { class: "bx-attn-list" }, alerts.map((a) => h("button", { class: "bx-attn-row", onclick: () => routeAlert(a) },
          h("span", { class: `bx-attn-ic ${a.level === "crit" ? "crit" : "warn"}` }, icon(alertIcon(a.kind))),
          h("span", { class: "bx-attn-text" }, h("span", { class: "bx-attn-title" }, a.title), a.detail ? h("span", { class: "mono small muted" }, a.detail) : null),
          icon("chevron", "bx-chev")))));
  };
  const tile = (ic, value, title, caption, alert, go) => h("button", { class: `bx-tile${alert ? " alert" : ""}`, onclick: go },
    h("div", { class: "bx-tile-top" }, icon(ic, "bx-tile-ic"), alert ? dot(RED, true) : null),
    h("div", { class: "bx-tile-val num" }, value), h("div", { class: "bx-tile-title" }, title), h("div", { class: "bx-tile-cap" }, caption));
  const renderTiles = () => {
    const o = st.ov, c = (o && o.counts) || {}, l = (o && o.latest) || {}, s = (o && o.system) || {};
    const alerts = (o && o.alerts) || [];
    tiles.replaceChildren(
      tile("box", o && c.containers_total != null ? `${c.containers_running}/${c.containers_total}` : "–", "Containers",
        c.containers_unhealthy ? `${c.containers_unhealthy} unhealthy` : "running", alerts.some((a) => a.kind === "container"), () => activate("containers")),
      tile("service", c.units_failed ? String(c.units_failed) : "OK", "Services", c.units_failed ? "failed units" : "no failures", c.units_failed > 0,
        () => activate("services", { scope: c.units_failed ? "failed" : "watched" })),
      tile("procs", `${Math.round(l.cpu || 0)}%`, "Processes", `load ${((s.loadavg || [0])[0] || 0).toFixed(1)}`, false, () => activate("procs")),
      tile("network", `${c.peers_online ?? "–"}/${c.peers ?? "–"}`, "Network", "WireGuard peers", false, () => activate("network")),
      tile("tmux", String(c.tmux ?? "–"), "tmux", `${c.helm_chats ?? 0} Helm chats`, false, () => activate("tmux")),
      tile("clock", "⏱", "Cron", "crontab", false, () => activate("cron")));
  };
  const renderPills = () => {
    if (!QA.list) { pills.replaceChildren(...Array.from({ length: 4 }, () => h("span", { class: "bx-pill bx-skel" }))); return; }
    if (!QA.list.length) { pills.replaceChildren(h("span", { class: "muted small" }, "No quick actions. Add one with Edit.")); return; }
    pills.replaceChildren(...QA.list.map((a) => h("button", { class: "bx-pill", disabled: !!QA.running, title: a.cmd, onclick: () => runAction(a) },
      QA.running === a.id ? h("span", { class: "spinner" }) : h("span", { class: "bx-pill-ic", style: { color: a.confirm ? AMBER : LIME } }, icon(actIcon(a.icon))),
      a.title)));
  };
  const renderStorage = () => {
    const disks = (st.ov && st.ov.disks) || [];
    storage.classList.toggle("hidden", !disks.length);
    const free = (g) => (g >= 1000 ? `${(g / 1000).toFixed(1)} TB` : `${Math.round(g)} GB`);
    storage.replaceChildren(sectionHead("Storage", `${disks.length} mounts`), ...disks.map((d) => d.ok === false
      ? h("div", { class: "bx-meter bad" }, h("div", { class: "bx-meter-head" }, dot(RED, true), h("span", { class: "bx-meter-label" }, d.mount.toUpperCase()), h("span", { class: "bx-meter-right", style: { color: RED } }, d.error || "not responding")))
      : h("div", { class: "bx-meter" },
        h("div", { class: "bx-meter-head" }, h("span", { class: "bx-meter-label" }, d.mount.toUpperCase()), h("span", { class: "bx-meter-right mono" }, `${Math.round(d.used_pct)}% · ${free(d.free_gb)} free`)),
        h("div", { class: "bx-bar" }, h("i", { style: { width: `${Math.min(100, d.used_pct)}%`, background: tint(d.used_pct) } })))));
  };
  const renderBurst = () => {
    const ms = BURST.models || [];
    burst.classList.toggle("hidden", !ms.length);
    burst.replaceChildren(sectionHead("GPU burst", null), ...ms.map((m) => h("div", { class: "bx-burst-row" },
      dot(m.held ? LIME : GREY), h("span", { class: "bx-burst-name" }, m.model.toUpperCase()),
      h("span", { class: "muted small" }, BURST.busy.has(m.model) ? "working…" : U.burstState(m)),
      m.held ? h("button", { class: "btn ghost small danger", disabled: BURST.busy.has(m.model), onclick: () => burstAction(m, "release") }, "Release")
        : h("button", { class: "btn ghost small", disabled: BURST.busy.has(m.model), onclick: () => burstAction(m, "warm") }, "Warm"))));
  };
  const renderAll = () => { bannerEl.replaceChildren(st.err ? banner(`Box unreachable: ${st.err}`) : ""); renderHero(); renderRings(); renderAttention(); renderTiles(); renderStorage(); };
  QA.listeners.add(renderPills);
  BURST.listeners.add(renderBurst);

  async function loadMetrics() {
    if (st.metricsBusy) return;
    st.metricsBusy = true;
    try {
      const r = await api("GET", st.minutes === 60 ? "/box/metrics?minutes=60&points=240" : "/box/metrics?minutes=15&points=180");
      st.metrics = r.points || [];
      renderChart();
    } catch { /* silent */ }
    st.metricsBusy = false;
  }
  async function tick() {
    const n = st.tick++;
    if (n % 2 === 0) loadMetrics();
    if (n % 6 === 0) loadBurst();
    if (n === 0 && !QA.list) loadActions();
    try { st.ov = await api("GET", "/box/overview", null, 30); st.err = null; }
    catch (e) { st.err = errText(e); }
    renderAll();
  }
  renderAll(); renderPills(); renderBurst(); drawChart(chartWrap, null);
  return { el, start() { st.tick = 0; if (QA.list) loadActions(); addLoop("dashboard", tick, 5000); } };
}

// ================= Containers =================
const cTrouble = (c) => c.health === "unhealthy" || c.state === "restarting" || c.state === "dead";
function buildContainers() {
  const st = { list: null, meta: {}, err: null, filter: "all", q: "", sel: null, busy: new Set(), msg: "", hadData: false };
  const el = h("div", { class: "bx-pane bx-split-pane" });
  const listEl = h("div", { class: "bx-list" });
  const foot = h("div", { class: "bx-foot small muted" });
  const detail = h("aside", { class: "bx-detail hidden" });
  const filterTabs = segTabs(() => [["all", "All"], ["running", "Running"], ["stopped", "Stopped"], ["trouble", "Trouble"]], st.filter, (f) => { st.filter = f; render(); });
  const search = searchBox("Search name, image, project", (v) => { st.q = v.toLowerCase(); render(); });
  el.append(h("div", { class: "bx-main" },
    h("div", { class: "bx-toolbar" }, filterTabs, search, h("button", { class: "btn ghost small", onclick: () => load() }, icon("refresh"), "Refresh")),
    listEl, foot), detail);

  const act = async (c, action) => {
    if (action === "kill" && !(await confirmBox(`Kill ${c.name}?`, "Sends SIGKILL. The container stops immediately without cleanup.", "Kill"))) return;
    st.busy.add(c.name); render();
    let r;
    try { r = await api("POST", `/box/docker/${enc(c.name)}/${action}`, null, 100); }
    catch (e) { r = { ok: false, output: errText(e) }; }
    st.busy.delete(c.name);
    if (r.ok) st.msg = `${action}: done`;
    else { st.msg = `${action} failed: ${r.output || r.error || ""}`; textSheet(`${action} ${c.name} failed`, r.output || r.error || ""); }
    if (st.sel !== c.name) st.msg = "";
    await load();
  };
  const rowActions = (c) => {
    const b = (a, label, kind = "") => h("button", { class: `btn ghost small ${kind}`, disabled: st.busy.has(c.name), onclick: (e) => { e.stopPropagation(); act(c, a); } }, label);
    if (c.state === "running") return [b("restart", "Restart"), b("stop", "Stop"), b("pause", "Pause"), b("kill", "Kill", "danger")];
    if (c.state === "paused") return [b("unpause", "Resume")];
    return [b("start", "Start")];
  };
  const dotFor = (c) => (cTrouble(c) ? dot(RED, true) : c.state === "paused" ? dot(AMBER) : c.state === "running" ? dot(LIME) : dot(GREY));
  const memText = (c) => String(c.mem || "").split(" /")[0].split("/")[0].trim();
  const renderDetail = () => {
    const c = st.sel && (st.list || []).find((x) => x.name === st.sel);
    detail.classList.toggle("hidden", !c);
    if (!c) return;
    const running = c.state === "running";
    detail.replaceChildren(
      h("div", { class: "bx-detail-head" }, dotFor(c), h("h3", { class: "mono" }, c.name), h("button", { class: "icon-btn", title: "Close", onclick: () => { st.sel = null; render(); } }, icon("x"))),
      factRows([
        ["State", `${c.state}${c.health ? ` · ${c.health}` : ""}`, cTrouble(c) ? "bad" : ""], ["Status", c.status], ["Image", c.image, "mono"],
        ["Project", c.project || "standalone"], ["Ports", c.ports, "mono"], ["CPU", c.cpu != null ? `${Number(c.cpu).toFixed(1)}%` : null],
        ["Memory", c.mem], ["ID", c.id, "mono"], ["Created", c.created]]),
      h("div", { class: "bx-detail-actions" },
        h("button", { class: "btn small", disabled: st.busy.has(c.name), onclick: () => act(c, "restart") }, "Restart"),
        running ? h("button", { class: "btn small", disabled: st.busy.has(c.name), onclick: () => act(c, "stop") }, "Stop")
          : h("button", { class: "btn small", disabled: st.busy.has(c.name), onclick: () => act(c, c.state === "paused" ? "unpause" : "start") }, c.state === "paused" ? "Resume" : "Start"),
        h("button", { class: "btn small danger", disabled: st.busy.has(c.name), onclick: () => act(c, "kill") }, "Kill"),
        h("button", { class: "btn ghost small", onclick: () => dockerLogs(c.name, 400) }, icon("list"), "Logs")),
      st.busy.has(c.name) ? h("p", { class: "small muted" }, h("span", { class: "spinner" }), " working…") : st.msg ? h("p", { class: `small ${/failed/.test(st.msg) ? "err" : "muted"}` }, st.msg) : null);
  };
  const render = () => {
    const warming = !st.hadData && (st.err || (st.list && !st.list.length && (st.meta.refreshing || st.meta.age_s == null)));
    if (st.list === null || warming) {
      listEl.replaceChildren(
        st.list === null && !st.err ? h("div", {}, skeletonRows(6)) : null,
        warming || st.list === null ? h("div", { class: "bx-warming" }, h("span", { class: "spinner" }), h("span", {}, "Docker is warming up… this can take up to two minutes after helmd restarts."),
          st.err ? h("span", { class: "small muted" }, st.err) : null) : null);
      foot.textContent = "";
      renderDetail();
      return;
    }
    const q = st.q;
    const items = st.list.filter((c) => {
      if (st.filter === "running" && c.state !== "running") return false;
      if (st.filter === "stopped" && c.state === "running") return false;
      if (st.filter === "trouble" && !cTrouble(c)) return false;
      return !q || [c.name, c.image, c.project].some((v) => (v || "").toLowerCase().includes(q));
    });
    const groups = new Map();
    for (const c of items) { const g = c.project || "standalone"; if (!groups.has(g)) groups.set(g, []); groups.get(g).push(c); }
    const rank = (c) => (cTrouble(c) ? 0 : c.state === "running" ? 1 : 2);
    const names = [...groups.keys()].sort((a, b) => (a === "standalone") - (b === "standalone") || a.localeCompare(b));
    const kids = [];
    if (st.err) kids.push(banner(st.err));
    if (!items.length) kids.push(h("div", { class: "empty bx-empty" }, h("h3", {}, "No containers"), h("p", {}, st.list.length ? "Nothing matches this filter." : "Docker reports no containers.")));
    for (const g of names) {
      const cs = groups.get(g).sort((a, b) => rank(a) - rank(b) || a.name.localeCompare(b.name));
      kids.push(h("div", { class: "bx-group" },
        h("div", { class: "bx-group-head" }, h("span", {}, g), h("span", { class: "mono" }, `${cs.filter((c) => c.state === "running").length}/${cs.length}`)),
        cs.map((c) => h("div", { class: `bx-row${st.sel === c.name ? " sel" : ""}`, tabindex: "0", onclick: () => { st.sel = c.name; st.msg = ""; render(); },
          onkeydown: (e) => { if (e.key === "Enter") { st.sel = c.name; render(); } } },
          dotFor(c),
          h("div", { class: "bx-row-main" }, h("div", { class: "mono bx-row-title" }, c.name), h("div", { class: `small ${cTrouble(c) ? "bx-bad" : "muted"} bx-row-sub` }, `${c.status || c.state}${c.health ? ` · ${c.health}` : ""}`)),
          h("div", { class: "bx-row-acts" }, rowActions(c)),
          h("div", { class: "bx-row-right mono small" }, st.busy.has(c.name) ? h("span", { class: "spinner" })
            : c.cpu != null ? [h("span", { style: { color: c.cpu > 80 ? AMBER : "" } }, `${Number(c.cpu).toFixed(1)}%`), h("span", { class: "muted" }, memText(c))] : null)))));
    }
    listEl.replaceChildren(...kids);
    const run = st.list.filter((c) => c.state === "running").length;
    foot.textContent = `${run} running · ${st.list.length} total${st.meta.age_s != null ? ` · updated ${Math.round(st.meta.age_s)}s ago` : ""}${st.meta.refreshing ? " · refreshing" : ""}`;
    renderDetail();
  };
  async function load() {
    try {
      const r = await api("GET", "/box/docker?stats=1", null, 130);
      st.meta = r;
      st.err = r.error || null;
      const empty = !(r.containers || []).length;
      if (!st.hadData && empty && (r.refreshing || r.age_s == null)) { st.list = []; }
      else { st.list = r.containers || []; st.hadData = true; }
    } catch (e) { st.err = errText(e); }
    render();
  }
  render();
  return { el, start() { addLoop("containers", load, 8000); } };
}

// ================= Services (systemd units) =================
const unitColor = (a) => (a === "active" ? LIME : a === "failed" ? RED : ["activating", "deactivating", "reloading"].includes(a) ? AMBER : GREY);
function buildServices() {
  const st = { units: null, err: null, scope: "watched", q: "", sel: null, busy: false, msg: "" };
  const el = h("div", { class: "bx-pane bx-split-pane" });
  const listEl = h("div", { class: "bx-list" });
  const detail = h("aside", { class: "bx-detail hidden" });
  const nFailed = () => (st.units || []).filter((u) => u.active === "failed").length;
  const scopes = segTabs(() => [["watched", "Watched"], ["failed", `Failed ${nFailed()}`], ["active", "Active"], ["all", "All"]], st.scope, (s) => { st.scope = s; render(); });
  const search = searchBox("Search services", (v) => { st.q = v.toLowerCase(); render(); });
  el.append(h("div", { class: "bx-main" }, h("div", { class: "bx-toolbar" }, scopes, search, h("button", { class: "btn ghost small", onclick: () => load() }, icon("refresh"), "Refresh")), listEl), detail);

  const act = async (u, action) => {
    const warn = U.serviceConfirm(u.name, action);
    const Cap = action[0].toUpperCase() + action.slice(1);
    if (warn && !(await confirmBox(`${Cap} ${u.name}?`, warn, Cap, action === "stop" ? "danger" : "warn"))) return;
    st.busy = true; render();
    try {
      const r = await api("POST", `/box/services/${enc(u.name)}/${action}`, null, 90);
      st.msg = r.error ? r.error : `${action}: now ${r.active}`;
      st.msgBad = !!r.error;
      try {
        const fresh = ((await api("GET", `/box/units?q=${enc(u.name)}`)).units || []).find((x) => x.name === u.name);
        if (fresh && st.units) st.units = st.units.map((x) => (x.name === u.name ? fresh : x));
      } catch { /* the list poll catches up */ }
    } catch (e) { st.msg = errText(e); st.msgBad = true; }
    st.busy = false; render();
  };
  const renderDetail = () => {
    const u = st.sel && (st.units || []).find((x) => x.name === st.sel);
    detail.classList.toggle("hidden", !u);
    if (!u) return;
    detail.replaceChildren(
      h("div", { class: "bx-detail-head" }, dot(unitColor(u.active), u.active === "failed" || u.active === "activating"), h("h3", { class: "mono" }, u.name),
        h("button", { class: "icon-btn", title: "Close", onclick: () => { st.sel = null; render(); } }, icon("x"))),
      h("p", { class: "small", style: { color: unitColor(u.active) } }, `${u.active} · ${u.sub}`),
      h("p", { class: "small muted" }, u.description || ""),
      factRows([["Load", u.load], ["Watched", u.watched ? "yes" : "no"]]),
      h("div", { class: "bx-detail-actions" },
        h("button", { class: "btn small", disabled: st.busy, onclick: () => act(u, "restart") }, "Restart"),
        u.active === "active" ? h("button", { class: "btn small danger", disabled: st.busy, onclick: () => act(u, "stop") }, "Stop")
          : h("button", { class: "btn small", disabled: st.busy, onclick: () => act(u, "start") }, "Start")),
      h("div", { class: "bx-detail-actions" },
        h("button", { class: "btn ghost small", onclick: () => unitLogs(u.name, 400) }, icon("list"), "Journal"),
        h("button", { class: "btn ghost small", onclick: () => unitLogs(u.name, 300, "err") }, icon("warn"), "Errors only")),
      st.busy ? h("p", { class: "small muted" }, h("span", { class: "spinner" }), " working…") : st.msg ? h("p", { class: `small ${st.msgBad ? "err" : "muted"}` }, st.msg) : null);
  };
  const render = () => {
    scopes.refresh(st.scope);
    if (!st.units) { listEl.replaceChildren(st.err ? banner(st.err) : h("div", {}, skeletonRows(8))); renderDetail(); return; }
    const q = st.q;
    const items = st.units.filter((u) => {
      if (st.scope === "watched" && !(u.watched || u.active === "failed")) return false;
      if (st.scope === "failed" && u.active !== "failed") return false;
      if (st.scope === "active" && u.active !== "active") return false;
      return !q || u.name.toLowerCase().includes(q) || (u.description || "").toLowerCase().includes(q);
    });
    const kids = st.err ? [banner(st.err)] : [];
    if (!items.length) kids.push(st.scope === "failed" && !q ? h("div", { class: "empty bx-empty" }, h("h3", {}, "Nothing failed"), h("p", {}, "Every service is healthy."))
      : h("div", { class: "empty bx-empty" }, h("h3", {}, "No services"), h("p", {}, "Nothing matches this filter.")));
    kids.push(...items.map((u) => h("div", { class: `bx-row${st.sel === u.name ? " sel" : ""}`, tabindex: "0", onclick: () => { st.sel = u.name; st.msg = ""; render(); },
      onkeydown: (e) => { if (e.key === "Enter") { st.sel = u.name; st.msg = ""; render(); } } },
      dot(unitColor(u.active), u.active === "failed" || u.active === "activating"),
      h("div", { class: "bx-row-main" },
        h("div", { class: "bx-row-title" }, h("span", { class: "mono" }, u.name), u.watched ? h("span", { class: "bx-star", title: "Watched" }, "★") : null),
        h("div", { class: "small muted bx-row-sub" }, u.description || "")),
      h("span", { class: "bx-chip", style: { color: unitColor(u.active) } }, u.sub))));
    listEl.replaceChildren(...kids);
    renderDetail();
  };
  async function load() {
    try { st.units = (await api("GET", "/box/units", null, 30)).units || []; st.err = null; }
    catch (e) { st.err = errText(e); }
    render();
  }
  render();
  return { el, start(opts) { if (opts && opts.scope) { st.scope = opts.scope; render(); } addLoop("services", load, 10000); } };
}

// ================= Processes =================
const rss = (mb) => (mb < 1024 ? `${Math.round(mb)} MB` : `${(mb / 1024).toFixed(1)} GB`);
// Context-menu path: the same signal call as the sheet, behind a confirm box.
async function signalProc(p, sig, reload) {
  if (!(await confirmBox(`Send SIG${sig} to ${p.comm} (${p.pid})?`, sig === "KILL" ? "The process stops at once and can't clean up." : "The process is asked to exit.", `Send SIG${sig}`))) return;
  try {
    const r = await api("POST", `/box/procs/${p.pid}/signal`, { signal: sig }, 30);
    if (r.ok) toast(`SIG${sig} → ${p.comm} (${p.pid})`, "good"); else toast(r.error || "signal failed", "bad");
  } catch (e) { fail(e); }
  reload();
}
function procSheet(p, reload) {
  const sigs = [["TERM", "Terminate"], ["KILL", "Kill"], ["HUP", "Reload"], ["INT", "Interrupt"], (p.stat || "").startsWith("T") ? ["CONT", "Continue"] : ["STOP", "Pause"]];
  const confirmRow = h("div", { class: "bx-confirm hidden" });
  const send = async (sig) => {
    try {
      const r = await api("POST", `/box/procs/${p.pid}/signal`, { signal: sig }, 30);
      if (r.ok) toast(`SIG${sig} → ${p.comm} (${p.pid})`, "good"); else toast(r.error || "signal failed", "bad");
    } catch (e) { fail(e); }
    reload();
  };
  const ask = (sig) => {
    confirmRow.classList.remove("hidden");
    confirmRow.replaceChildren(h("span", {}, `Send SIG${sig} to ${p.comm} (${p.pid})?`),
      h("button", { class: "btn ghost small", onclick: () => confirmRow.classList.add("hidden") }, "Cancel"),
      h("button", { class: `btn small ${sig === "KILL" || sig === "TERM" ? "danger" : "warn"}`, onclick: async () => { confirmRow.classList.add("hidden"); await send(sig); } }, `Send SIG${sig}`));
  };
  modal(`${p.comm} (${p.pid})`, h("div", { class: "bx-proc-sheet" },
    factRows([["PID", String(p.pid), "mono"], ["Parent", String(p.ppid), "mono"], ["User", p.user], ["CPU", `${Number(p.cpu).toFixed(1)}%`],
      ["Memory", `${Number(p.mem).toFixed(1)}% · ${rss(p.rss_mb)}`], ["Running", dur(p.elapsed)], ["State", p.stat, "mono"]]),
    h("pre", { class: "mono bx-cmdline" }, p.args || p.comm),
    h("div", { class: "bx-detail-actions" }, sigs.map(([s, label]) => h("button", { class: `btn small ${s === "KILL" ? "danger" : ""}`, onclick: () => ask(s) }, `${label} · SIG${s}`))),
    confirmRow), [{ label: "Close", kind: "primary", result: null }], { wide: true });
}
function buildProcs() {
  const st = { procs: null, err: null, sort: "cpu", q: "", paused: false };
  const el = h("div", { class: "bx-pane" });
  const listEl = h("div", { class: "bx-list" });
  const trail = h("span", { class: "bx-sec-trail" });
  const search = searchBox("Search command (Enter)");
  search.addEventListener("keydown", (e) => { if (e.key === "Enter") { st.q = search.value.trim(); load(true); } });
  search.addEventListener("search", () => { if (!search.value && st.q) { st.q = ""; load(true); } });
  const pauseBtn = h("button", { class: "btn ghost small", onclick: () => { st.paused = !st.paused; render(); } });
  el.append(h("div", { class: "bx-toolbar" },
    segTabs(() => [["cpu", "CPU"], ["mem", "Memory"], ["time", "Age"]], st.sort, (s) => { st.sort = s; load(true); }),
    search, pauseBtn, trail), listEl);
  const render = () => {
    pauseBtn.replaceChildren(icon(st.paused ? "play" : "stop"), st.paused ? "Resume" : "Pause");
    trail.textContent = st.paused ? "paused" : `live · ${(st.procs || []).length}`;
    if (!st.procs) { listEl.replaceChildren(st.err ? banner(st.err) : h("div", {}, skeletonRows(10))); return; }
    const kids = st.err ? [banner(st.err)] : [];
    if (!st.procs.length) kids.push(h("div", { class: "empty bx-empty" }, h("p", {}, "No matching processes.")));
    const tbl = h("table", { class: "bx-table" },
      h("thead", {}, h("tr", {}, h("th", { "data-sort": "text" }, "Process"), h("th", { class: "r", "data-sort": "num" }, "CPU"), h("th", { class: "r", "data-sort": "num" }, "Memory"), h("th", { class: "r", "data-sort": "num" }, "Age"))),
      h("tbody", {}, st.procs.map((p) => h("tr", { tabindex: "0", onclick: () => procSheet(p, () => load(true)), onkeydown: (e) => e.key === "Enter" && procSheet(p, () => load(true)),
        oncontextmenu: (e) => contextMenu(e, [
          { label: "Details…", icon: "list", run: () => procSheet(p, () => load(true)) },
          { label: "Terminate (SIGTERM)…", icon: "stop", danger: true, run: () => signalProc(p, "TERM", () => load(true)) },
          { label: "Kill (SIGKILL)…", icon: "x", danger: true, run: () => signalProc(p, "KILL", () => load(true)) },
          "-",
          { label: "Copy PID", icon: "copy", run: () => copyText(p.pid, `Copied PID ${p.pid}`) },
          { label: "Copy command line", icon: "copy", run: () => copyText(p.args || p.comm, "Command line copied") },
        ]) },
        h("td", { class: "bx-proc-cell", "data-v": p.comm || "" },
          h("div", { class: "bx-row-title" }, h("strong", {}, p.comm), h("span", { class: "mono muted small" }, String(p.pid)),
            (p.stat || "").startsWith("D") ? h("span", { class: "bx-chip bad" }, "D-state") : null,
            (p.stat || "").startsWith("Z") ? h("span", { class: "bx-chip warn" }, "zombie") : null),
          h("div", { class: "mono small muted bx-args", title: p.args }, midTrunc(p.args, 150))),
        h("td", { class: "r mono", "data-v": String(p.cpu || 0), style: { color: p.cpu >= 90 ? AMBER : "" } }, `${Math.round(p.cpu)}%`),
        h("td", { class: "r mono", "data-v": String(p.rss_mb || 0) }, rss(p.rss_mb)),
        h("td", { class: "r mono muted", "data-v": String(p.elapsed || 0) }, dur(p.elapsed))))));
    sortable(tbl, "box-procs");
    if (st.procs.length) kids.push(tbl);
    listEl.replaceChildren(...kids);
  };
  async function load(force = false) {
    if (st.paused && !force) return;
    try { st.procs = (await api("GET", `/box/procs?sort=${st.sort}&limit=80&q=${enc(st.q)}`, null, 30)).procs || []; st.err = null; }
    catch (e) { st.err = errText(e); }
    render();
  }
  render();
  return { el, start() { addLoop("procs", () => load(false), 4000); } };
}

// ================= Network =================
function buildNetwork() {
  const st = { net: null, err: null, publicOnly: false };
  const el = h("div", { class: "bx-pane" });
  const body = h("div", { class: "bx-net" });
  el.append(h("div", { class: "bx-toolbar" }, h("button", { class: "btn ghost small", onclick: () => load() }, icon("refresh"), "Refresh")), body);
  const isPublic = (a) => a === "0.0.0.0" || a === "*" || a === "::";
  const render = () => {
    if (!st.net) { body.replaceChildren(st.err ? banner(st.err) : h("div", {}, skeletonRows(6))); return; }
    const peers = st.net.peers || [], ports = st.net.ports || [], ifs = st.net.interfaces || [];
    const online = peers.filter((p) => p.online).length;
    const shown = st.publicOnly ? ports.filter((p) => isPublic(p.addr)) : ports;
    body.replaceChildren(
      st.err ? banner(st.err) : "",
      h("section", { class: "bx-card" }, sectionHead("WireGuard", `${online}/${peers.length} online`),
        peers.length ? peers.map((p) => h("div", { class: "bx-row static" },
          dot(p.online ? LIME : GREY, p.online),
          h("div", { class: "bx-row-main" }, h("div", { class: "mono bx-row-title" }, (p.allowed || "").split(",")[0] || "peer"),
            h("div", { class: "small muted mono bx-row-sub" }, `${p.iface} · ${p.key}… · ${p.endpoint || "no endpoint"}`)),
          h("div", { class: "bx-row-right small mono" },
            h("span", { style: { color: p.online ? LIME : "" } }, p.handshake_ago != null ? `${dur(p.handshake_ago)} ago` : "never"),
            h("span", { class: "muted" }, `↓${bytes(p.rx)} ↑${bytes(p.tx)}`))))
          : h("p", { class: "muted small" }, "No WireGuard peers")),
      h("section", { class: "bx-card" }, sectionHead("Interfaces", `${ifs.length}`),
        h("dl", { class: "bx-facts" }, ifs.flatMap((i) => [h("dt", { class: "mono" }, i.name), h("dd", { class: "mono" }, i.addr)]))),
      h("section", { class: "bx-card" }, sectionHead("Listening", `${ports.filter((p) => isPublic(p.addr)).length} public`,
        toggle("Public only", st.publicOnly, (v) => { st.publicOnly = v; render(); })),
        h("table", { class: "bx-table compact" }, h("tbody", {}, shown.map((p) => h("tr", {},
          h("td", { class: "mono", style: isPublic(p.addr) ? { color: AMBER, fontWeight: "600" } : {} }, `:${p.port}`),
          h("td", {}, p.proc || "?"), h("td", { class: "mono muted" }, p.addr)))))));
  };
  async function load() {
    try { st.net = await api("GET", "/box/network", null, 30); st.err = null; } catch (e) { st.err = errText(e); }
    render();
  }
  render();
  return { el, start() { addLoop("network", load, 15000); } };
}

// ================= Cron =================
const DOW = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"];
export function cronEnglish(s) {
  s = String(s || "").trim();
  if (s.startsWith("@")) return s.slice(1);
  const f = s.split(/\s+/);
  if (f.length !== 5) return "";
  const [m, hr, dom, mon, dow] = f;
  const rest = dom === "*" && mon === "*";
  const isInt = (v) => /^\d+$/.test(v);
  if (m === "*" && hr === "*" && dow === "*" && rest) return "every minute";
  if (m.startsWith("*/") && hr === "*" && dow === "*" && rest) return `every ${m.slice(2)} min`;
  if (isInt(m) && hr === "*" && dow === "*" && rest) return `hourly at :${pad2(+m)}`;
  if (isInt(m) && hr.startsWith("*/") && dow === "*" && rest) return `every ${hr.slice(2)}h at :${pad2(+m)}`;
  if (isInt(m) && isInt(hr) && rest) {
    const t = `${pad2(+hr)}:${pad2(+m)}`;
    if (dow === "*") return `daily ${t}`;
    if (isInt(dow) && +dow >= 0 && +dow <= 7) return `${DOW[+dow]} ${t}`;
    return `${t} on ${dow}`;
  }
  return "";
}
function buildCron() {
  const st = { jobs: null, err: null, showOff: false, q: "", loaded: false };
  const el = h("div", { class: "bx-pane" });
  const listEl = h("div", { class: "bx-list" });
  const head = h("span", { class: "bx-sec-trail" });
  el.append(h("div", { class: "bx-toolbar" },
    h("span", { class: "mono bx-cron-title" }, "crontab -l"), head,
    searchBox("Search commands", (v) => { st.q = v.toLowerCase(); render(); }),
    toggle("Show disabled", false, (v) => { st.showOff = v; render(); }),
    h("button", { class: "btn ghost small", onclick: () => load() }, icon("refresh"), "Refresh")), listEl);
  const render = () => {
    if (!st.jobs) { listEl.replaceChildren(st.err ? banner(st.err) : h("div", {}, skeletonRows(8))); return; }
    const on = st.jobs.filter((j) => j.enabled).length;
    head.textContent = `${on} active · ${st.jobs.length - on} off`;
    const items = st.jobs.filter((j) => (st.showOff || j.enabled) && (!st.q || (j.command || "").toLowerCase().includes(st.q)));
    listEl.replaceChildren(...(st.err ? [banner(st.err)] : []),
      ...(items.length ? items.map((j) => {
        const en = cronEnglish(j.schedule);
        return h("div", { class: `bx-cron${j.enabled ? "" : " off"}` },
          h("div", { class: "bx-cron-head" },
            h("span", { class: "mono bx-cron-sched", style: { color: j.enabled ? LIME : GREY } }, j.schedule),
            en ? h("span", { class: "small" }, en) : null,
            j.enabled ? null : h("span", { class: "bx-chip" }, "off"),
            h("span", { class: "small muted bx-cron-line" }, `line ${j.line}`)),
          h("div", { class: "mono small muted bx-cron-cmd", title: j.command }, j.command));
      }) : [h("div", { class: "empty bx-empty" }, h("p", {}, "No cron jobs match."))]));
  };
  async function load() {
    try { st.jobs = (await api("GET", "/box/cron", null, 30)).jobs || []; st.err = null; } catch (e) { st.err = errText(e); }
    render();
  }
  render();
  return { el, start() { if (!st.loaded) { st.loaded = true; load(); } } };
}

// ================= Quick actions manager =================
function actionEditor(a) {
  const isNew = !a;
  const draft = a ? { ...a } : { id: Math.random().toString(36).replace(/[^a-z]/g, "").padEnd(8, "x").slice(0, 8), title: "", cmd: "", icon: "bolt", confirm: false, timeout: 120 };
  const title = h("input", { class: "wide", value: draft.title, placeholder: "Health report", maxlength: 60 });
  const cmd = h("textarea", { class: "mono wide bx-cmd-edit", rows: 7, spellcheck: "false", placeholder: "uptime; free -h" });
  cmd.value = draft.cmd || "";
  let picked = draft.icon || "bolt";
  const grid = h("div", { class: "bx-icon-grid" });
  const renderGrid = () => grid.replaceChildren(...ICON_SET.map((n) => h("button", { type: "button", class: `bx-icon-pick${actIcon(picked) === n && (ICON_SET.includes(picked) || n === actIcon(picked)) ? " on" : ""}`, title: n, onclick: () => { picked = n; renderGrid(); } }, icon(n))));
  renderGrid();
  const conf = h("input", { type: "checkbox", checked: !!draft.confirm });
  const tmo = h("input", { type: "number", min: 10, max: 900, step: 10, value: actTimeout(draft), class: "mono num bx-num" });
  const clampT = () => { let v = Math.round(Number(tmo.value) / 10) * 10; if (!(v >= 10)) v = 10; if (v > 900) v = 900; tmo.value = v; return v; };
  tmo.addEventListener("change", clampT);
  const save = h("button", { class: "btn primary" }, isNew ? "Add" : "Save");
  const sync = () => { save.disabled = !title.value.trim() || !cmd.value.trim(); };
  title.addEventListener("input", sync); cmd.addEventListener("input", sync); sync();
  return modal(isNew ? "New quick action" : `Edit ${draft.title}`, (close) => {
    save.onclick = async () => {
      if (save.disabled) return;
      save.disabled = true;
      const next = { ...draft, title: title.value.trim(), cmd: cmd.value.trim(), icon: picked, confirm: conf.checked, timeout: clampT() };
      const list = (QA.list || []).slice();
      const i = list.findIndex((x) => x.id === draft.id);
      if (i >= 0 && !isNew) list[i] = next; else list.push(next);
      if (await saveActions(list)) close(true); else sync();
    };
    return h("div", { class: "form bx-editor" },
      h("label", { class: "field" }, "Title", title),
      h("label", { class: "field" }, "Command", cmd),
      h("div", { class: "field" }, "Icon", grid),
      h("label", { class: "bx-toggle" }, conf, "Ask before running"),
      h("label", { class: "field bx-inline" }, "Timeout (seconds)", tmo, h("span", { class: "small muted" }, "10 to 900")),
      h("div", { class: "row bx-editor-foot" }, h("button", { class: "btn ghost", onclick: () => close(null) }, "Cancel"), save));
  }, [], { wide: true });
}
function buildActions() {
  const el = h("div", { class: "bx-pane" });
  const listEl = h("div", { class: "bx-list" });
  el.append(h("div", { class: "bx-toolbar" }, h("h3", { class: "bx-inline-title" }, "Quick actions"),
    h("span", { class: "bx-grow" }),
    h("button", { class: "btn ghost small", onclick: () => loadActions() }, icon("refresh"), "Refresh"),
    h("button", { class: "btn primary small", onclick: () => actionEditor(null) }, icon("plus"), "New action")),
  listEl, h("p", { class: "small muted bx-foot" }, "Commands run as root through bash on the box."));
  const move = (i, d) => { const l = QA.list.slice(); const [x] = l.splice(i, 1); l.splice(i + d, 0, x); saveActions(l); };
  const del = async (a) => {
    if (!(await confirmBox(`Delete "${a.title}"?`, "Removes this quick action from the box."))) return;
    saveActions(QA.list.filter((x) => x.id !== a.id));
  };
  const render = () => {
    if (!QA.list) { listEl.replaceChildren(h("div", {}, skeletonRows(6))); return; }
    if (!QA.list.length) { listEl.replaceChildren(h("div", { class: "empty bx-empty" }, h("h3", {}, "No quick actions"), h("p", {}, "Add a command you run often."))); return; }
    listEl.replaceChildren(...QA.list.map((a, i) => h("div", { class: "bx-row", tabindex: "0", onclick: () => actionEditor(a), onkeydown: (e) => e.key === "Enter" && e.target === e.currentTarget && actionEditor(a) },
      h("button", { class: "icon-btn bx-run-btn", title: `Run ${a.title}`, disabled: !!QA.running, onclick: (e) => { e.stopPropagation(); runAction(a); } },
        QA.running === a.id ? h("span", { class: "spinner" }) : icon("play")),
      h("span", { class: "bx-act-ic", style: { color: a.confirm ? AMBER : LIME } }, icon(actIcon(a.icon))),
      h("div", { class: "bx-row-main" }, h("div", { class: "bx-row-title" }, a.title, a.confirm ? h("span", { class: "bx-chip warn" }, "confirm") : null),
        h("div", { class: "mono small muted bx-row-sub" }, a.cmd)),
      h("span", { class: "small muted mono" }, `${actTimeout(a)}s`),
      h("div", { class: "bx-row-acts show", onclick: (e) => e.stopPropagation() },
        h("button", { class: "icon-btn", title: "Move up", disabled: i === 0, onclick: () => move(i, -1) }, icon("arrowup")),
        h("button", { class: "icon-btn", title: "Move down", disabled: i === QA.list.length - 1, onclick: () => move(i, 1) }, icon("arrowdown")),
        h("button", { class: "icon-btn", title: "Edit", onclick: () => actionEditor(a) }, icon("pencil")),
        h("button", { class: "icon-btn bx-del", title: "Delete", onclick: () => del(a) }, icon("trash"))))));
  };
  QA.listeners.add(render);
  render();
  return { el, start() { if (!QA.list) loadActions(); } };
}

// ================= tmux (1.x) =================
function buildTmux() {
  const el = h("div", { class: "bx-pane bx-tmux" });
  const list = h("div", { class: "bx-tmux-list" });
  const pane = h("div", { class: "bx-tmux-pane" }, h("div", { class: "empty" }, h("p", {}, "Pick a tmux session.")));
  el.append(list, pane);
  let current = null, refreshPane = null, autoOn = () => false;
  const loadList = async () => {
    try {
      const r = await api("GET", "/box/tmux");
      const sessions = r.sessions || [];
      list.replaceChildren(h("div", { class: "bx-sec-head" }, h("h3", {}, "Sessions"), h("button", { class: "icon-btn", title: "Refresh", onclick: loadList }, icon("refresh"))),
        ...(sessions.length ? sessions.map((s) => h("button", { class: `bx-tmux-item${current === s.name ? " sel" : ""}`, onclick: () => { current = s.name; loadList(); openPane(s.name); } },
          h("div", { class: "mono" }, s.name, s.is_helm ? h("span", { class: "bx-chip" }, "helm") : null),
          h("div", { class: "small muted" }, `${s.windows} win · ${s.attached ? "attached · " : ""}idle ${s.idle_hours != null ? `${Number(s.idle_hours).toFixed(1)}h` : "?"}`)))
          : [h("p", { class: "muted small" }, "No tmux sessions.")]));
    } catch (e) { list.replaceChildren(banner(errText(e))); }
  };
  const openPane = (name) => {
    const out = h("pre", { class: "bx-term mono" }, "…");
    const keys = h("input", { class: "mono wide", placeholder: "Keys to send (Enter is added)", spellcheck: "false" });
    const auto = h("input", { type: "checkbox", checked: true });
    let following = true, lastTop = 0;
    out.addEventListener("scroll", () => {
      const dist = out.scrollHeight - out.scrollTop - out.clientHeight;
      if (dist <= 24) following = true; else if (out.scrollTop < lastTop - 1) following = false;
      lastTop = out.scrollTop;
    }, { passive: true });
    const refresh = async () => {
      try {
        const r = await api("GET", `/box/tmux/${enc(name)}/capture?lines=400`);
        if (out.textContent !== r.text) {
          out.textContent = r.text;
          if (following) { out.scrollTop = out.scrollHeight; lastTop = out.scrollTop; }
        }
      } catch (e) { out.textContent = errText(e); }
    };
    const sendKeys = async () => {
      if (!keys.value) return;
      try { await api("POST", `/box/tmux/${enc(name)}/send`, { keys: keys.value }); keys.value = ""; following = true; setTimeout(refresh, 400); } catch (e) { fail(e); }
    };
    keys.addEventListener("keydown", (e) => e.key === "Enter" && sendKeys());
    pane.replaceChildren(
      h("div", { class: "bx-toolbar" },
        h("strong", { class: "mono" }, name), h("span", { class: "bx-grow" }),
        h("label", { class: "bx-toggle" }, auto, "Auto-refresh"),
        h("button", { class: "btn ghost small", onclick: refresh }, icon("refresh"), "Refresh"),
        h("button", { class: "btn ghost small danger", onclick: async () => {
          if (!(await confirmBox("Kill tmux session?", `Kills ${name}.`, "Kill"))) return;
          try {
            await api("DELETE", `/box/tmux/${enc(name)}`);
            current = null; refreshPane = null;
            pane.replaceChildren(h("div", { class: "empty" }, h("p", {}, "Killed.")));
            loadList();
          } catch (e) { fail(e); }
        } }, "Kill")),
      out,
      h("div", { class: "bx-toolbar" }, keys, h("button", { class: "btn primary", onclick: sendKeys }, icon("send"), "Send")));
    refreshPane = () => current === name && refresh();
    autoOn = () => auto.checked;
    refresh();
    setTimeout(() => keys.focus(), 30);
  };
  return {
    el,
    start() {
      loadList();
      addLoop("tmux", () => (refreshPane && autoOn() ? refreshPane() : null), 2000);
    },
  };
}

// ================= Shell (1.x) =================
function buildShell() {
  const el = h("div", { class: "bx-pane bx-shell" });
  const cmd = h("input", { class: "mono wide", placeholder: "Command (runs bash -lc on the box)", spellcheck: "false" });
  const cwd = h("input", { class: "mono bx-cwd", value: "/root", spellcheck: "false", title: "Working directory" });
  const out = h("pre", { class: "bx-term mono" }, "Run a command to see output here.");
  const run = h("button", { class: "btn primary" }, icon("play"), "Run");
  const hist = [];
  let hi = -1;
  const go = async () => {
    const c = cmd.value.trim();
    if (!c || run.disabled) return;
    if (U.riskyCommand(c) && !(await confirmBox("Run this on the box?", h("code", { class: "mono" }, c), "Run"))) return;
    if (hist[0] !== c) hist.unshift(c);
    hi = -1;
    run.disabled = true;
    out.textContent = `$ ${c}\n…`;
    try {
      const r = await api("POST", "/box/shell", { cmd: c, cwd: cwd.value.trim() || null, timeout: 600 }, 620);
      out.textContent = `$ ${c}\n${r.output || ""}\n[exit ${r.exit}]`;
      out.scrollTop = out.scrollHeight;
    } catch (e) { out.textContent = `$ ${c}\n${e}`; }
    run.disabled = false;
    cmd.select();
  };
  run.onclick = go;
  cmd.addEventListener("keydown", (e) => {
    if (e.key === "Enter") go();
    else if (e.key === "ArrowUp" && hist.length) { hi = Math.min(hi + 1, hist.length - 1); cmd.value = hist[hi]; e.preventDefault(); }
    else if (e.key === "ArrowDown") { hi = Math.max(hi - 1, -1); cmd.value = hi >= 0 ? hist[hi] : ""; e.preventDefault(); }
  });
  el.append(h("div", { class: "bx-toolbar" }, cwd, cmd, run,
    h("button", { class: "btn ghost small", title: "Copy output", onclick: () => { navigator.clipboard.writeText(out.textContent); toast("Copied"); } }, icon("copy"))), out);
  return { el, start() { setTimeout(() => cmd.focus(), 30); } };
}

// ================= GPU burst (1.x) =================
function buildBurst() {
  const el = h("div", { class: "bx-pane" });
  const wrap = h("div", { class: "bx-burst-cards" });
  el.append(h("div", { class: "bx-toolbar" }, h("h3", { class: "bx-inline-title" }, "GPU burst"), h("span", { class: "bx-grow" }),
    h("button", { class: "btn ghost small", onclick: () => loadBurst(false) }, icon("refresh"), "Refresh")), wrap);
  const render = () => {
    if (BURST.models === null) {
      wrap.replaceChildren(BURST.error ? banner(BURST.error) : h("div", { class: "bx-warming" }, h("span", { class: "spinner" }), "Checking GPU burst containers… (this can take ~30s)"));
      return;
    }
    if (!BURST.models.length) { wrap.replaceChildren(h("div", { class: "empty bx-empty" }, h("p", {}, "No GPU burst launchers on the box."))); return; }
    wrap.replaceChildren(...BURST.models.map((m) => {
      const [color] = hstyle(m.model);
      const busy = BURST.busy.has(m.model);
      const btn = (action, label, kind) => h("button", { class: `btn small ${kind}`, disabled: busy, onclick: () => burstAction(m, action) }, label);
      return h("div", { class: "bx-card bx-burst-card" },
        h("div", { class: "small muted mono" }, m.target || ""),
        h("div", { class: "bx-burst-title", style: { color } }, m.model.toUpperCase()),
        h("div", { class: "small mono" }, dot(m.held ? LIME : GREY), " ", busy ? "working…" : U.burstState(m)),
        m.detail ? h("pre", { class: "mono small bx-burst-detail" }, m.detail) : null,
        h("div", { class: "bx-detail-actions" }, m.held ? btn("release", "Release", "ghost danger") : btn("warm", "Warm", "primary"), btn("status", "Status", "ghost")));
    }));
  };
  BURST.listeners.add(render);
  render();
  return { el, start() { loadBurst(false); } };
}

// ================= Reaper (1.x) =================
function buildReaper() {
  const el = h("div", { class: "bx-pane" });
  const panel = h("div", { class: "bx-card bx-reaper" }, h("p", { class: "muted" }, "Loading…"));
  el.append(panel);
  let st = null;
  const save = async (patch) => {
    if ("idle_hours" in patch && !(patch.idle_hours >= 1 && patch.idle_hours <= 336)) { toast("Idle hours must be 1 to 336", "bad"); render(); return; }
    try { st = await api("PUT", "/box/reaper", patch); render(); } catch (e) { fail(e); load(); }
  };
  const render = () => {
    if (!st) return;
    const cfg = st.config || {};
    const hours = h("input", { type: "number", min: 1, max: 336, step: 1, value: cfg.idle_hours, class: "mono num bx-num" });
    hours.addEventListener("change", () => {
      const v = Math.round(Number(hours.value));
      if (!(v >= 1 && v <= 336)) { toast("Idle hours must be 1 to 336", "bad"); hours.value = cfg.idle_hours; return; }
      if (v !== cfg.idle_hours) save({ idle_hours: v });
    });
    const cands = st.candidates || [];
    const last = st.last_run && st.last_run.at ? `Last run ${ago(st.last_run.at)} ago, killed ${(st.last_run.killed || []).length}.` : "Not run yet since helmd started.";
    const runBtn = h("button", { class: "btn danger", disabled: !cands.length, onclick: async () => {
      if (!(await confirmBox("Kill stale sessions?", `Kills ${cands.map((c) => c.name).join(", ")}. Killed chats can be resumed.`, "Kill"))) return;
      try { const r = await api("POST", "/box/reaper/run"); toast(`Killed ${(r.killed || []).length}`, "good"); st = r; render(); } catch (e) { fail(e); }
    } }, U.reaperRunLabel(st));
    panel.replaceChildren(
      h("h3", {}, "tmux reaper"),
      toggle("Auto-kill idle tmux sessions", !!cfg.enabled, (v) => save({ enabled: v })),
      h("label", { class: "bx-toggle" }, "After", hours, "hours idle"),
      toggle("Include non-Helm sessions", !!cfg.include_non_helm, (v) => save({ include_non_helm: v })),
      h("p", { class: "small muted" }, `Checked every ${Math.round((st.interval_seconds || 900) / 60)} min. Attached sessions and "main" are never killed. Killed chats can be resumed. ${last}`),
      cands.length ? h("ul", { class: "bx-cands mono small" }, cands.map((c) => h("li", {}, `${c.name}  idle ${c.idle_hours != null ? Number(c.idle_hours).toFixed(1) : "?"}h`))) : null,
      h("div", { class: "bx-detail-actions" }, runBtn, h("button", { class: "btn ghost", onclick: load }, icon("refresh"), "Refresh")));
  };
  async function load() {
    try { st = await api("GET", "/box/reaper"); render(); }
    catch (e) { panel.replaceChildren(banner(errText(e))); }
  }
  return { el, start() { load(); } };
}

const BUILDERS = {
  dashboard: buildDashboard, containers: buildContainers, services: buildServices, procs: buildProcs, network: buildNetwork,
  cron: buildCron, actions: buildActions, tmux: buildTmux, shell: buildShell, burst: buildBurst, reaper: buildReaper,
};

// Pulse animations are CSS-only; reducedMotion is honoured in box.css. Kept
// referenced so a future JS animation can check it.
void reducedMotion;
