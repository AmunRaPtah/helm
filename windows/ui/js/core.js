// Helm for Windows 2.0: shared helpers. Every view module imports from here.
// All network goes through the Rust side (invoke), which holds the decrypted
// credentials only while unlocked.

export const T = window.__TAURI__;
export const invoke = T.core.invoke;
export const $ = (id) => document.getElementById(id);
export const md = window.renderMarkdown;
export const esc = window.escapeHtml;
export const U = window.HelmUtil;
export const enc = encodeURIComponent;

export const api = (method, path, body = null, timeoutSecs = null) => invoke("api", { method, path, body, timeoutSecs });

/** Read a small box file: {size, truncated, text} or {size, truncated, b64}. */
export const fetchFile = (remotePath, maxBytes = 512 * 1024) => invoke("fetch_file", { remotePath, maxBytes });

export const HARNESS = {
  claude: ["#D97757", "Claude Code"], codex: ["#10A37F", "Codex"], ds: ["#4D6BFE", "DS"], khermes: ["#8B5CF6", "khermes"],
  cc: ["#A970FF", "Compound"], agy: ["#F4B400", "Antigravity"], dsh: ["#38BDF8", "DSH"],
  glm: ["#22C55E", "GLM"], dsv: ["#0EA5E9", "DeepSeek V4"], sukuna: ["#DC2626", "Sukuna"],
  venice: ["#F97316", "Venice"], api: ["#64748B", "API"], pc: ["#D97757", "Claude Code PC"],
};
export const hstyle = (id) => HARNESS[(id || "").toLowerCase()] || ["#8A93A0", id || "?"];
// Sessions that run on the Windows PC (helmd sets host "pc"; older rows only carry the harness).
export const isPcSession = (s) => !!s && (s.host === "pc" || s.harness === "pc" || !!(s.meta && s.meta.host === "pc"));
export const isWinPath = (p) => /^[A-Za-z]:([\\/]|$)/.test(p || "");

/** replaceChildren that skips null/false kids (the DOM call prints them as "null"). */
export function put(el, ...kids) { el.replaceChildren(...kids.flat(Infinity).filter((k) => k != null && k !== false)); return el; }

export function h(tag, attrs = {}, ...kids) {
  const e = tag === "svg" || tag === "path" ? document.createElementNS("http://www.w3.org/2000/svg", tag) : document.createElement(tag);
  for (const [k, v] of Object.entries(attrs || {})) {
    if (v == null || v === false) continue;
    if (k === "class") e.setAttribute("class", v);
    else if (k === "html") e.innerHTML = v;
    else if (k.startsWith("on") && typeof v === "function") e.addEventListener(k.slice(2), v);
    else if (k === "style" && typeof v === "object") {
      for (const [sk, sv] of Object.entries(v)) sk.startsWith("--") ? e.style.setProperty(sk, sv) : (e.style[sk] = sv);
    } else e.setAttribute(k, v === true ? "" : v);
  }
  for (const kid of kids.flat(Infinity)) if (kid != null && kid !== false) e.append(kid.nodeType ? kid : String(kid));
  return e;
}

// ---------- icons (24x24 stroke paths) ----------
const P = {
  pin: "M9 3h6l-1 7 4 4H6l4-4-1-7zM12 14v7",
  book: "M5 19.5V4.5A1.5 1.5 0 0 1 6.5 3H19v15H6.5a1.5 1.5 0 0 0 0 3H19v-3M9 7h6",
  code: "M8 7l-5 5 5 5M16 7l5 5-5 5M14 4l-4 16",
  music: "M9 18V5l11-2v13M9 18a3 3 0 1 1-6 0 3 3 0 0 1 6 0zM20 16a3 3 0 1 1-6 0 3 3 0 0 1 6 0z",
  menu: "M4 6h16M4 12h16M4 18h16",
  more: "M6 12h.01M12 12h.01M18 12h.01",
  sortup: "M12 8l4 5H8z",
  sortdown: "M12 16l-4-5h8z",
  open: "M14 4h6v6M20 4l-9 9M18 14v5H5V6h5",
  link: "M10 14a4 4 0 0 0 5.7 0l3-3a4 4 0 0 0-5.7-5.7l-1 1M14 10a4 4 0 0 0-5.7 0l-3 3a4 4 0 0 0 5.7 5.7l1-1",
  pc: "M3 5h18v11H3zM8 20h8M12 16v4",
  inbox: "M3 13l3-8h12l3 8v6H3zM3 13h5l1 2h6l1-2h5",
  chat: "M4 5h16v11H9l-5 4z",
  drop: "M12 3v12M7 10l5 5 5-5M4 19h16",
  box: "M3 8l9-5 9 5v8l-9 5-9-5zM3 8l9 5 9-5M12 13v8",
  files: "M3 6h6l2 2h10v11H3z",
  settings: "M12 9a3 3 0 1 0 0 6 3 3 0 0 0 0-6zM19 12l2-1-1-3-2 .3-1.3-1.3L17 5l-3-1-1 2h-2L10 4 7 5l.3 2L6 8.3 4 8l-1 3 2 1v0l-2 1 1 3 2-.3L7.3 17 7 19l3 1 1-2h2l1 2 3-1-.3-2 1.3-1.3 2 .3 1-3z",
  lock: "M6 11h12v9H6zM8 11V8a4 4 0 0 1 8 0v3",
  plus: "M12 5v14M5 12h14",
  search: "M11 4a7 7 0 1 0 0 14 7 7 0 0 0 0-14zM16 16l5 5",
  terminal: "M4 5h16v14H4zM7 9l3 3-3 3M12 15h5",
  pages: "M7 3h8l4 4v14H7zM15 3v4h4M10 12h6M10 16h6",
  pencil: "M4 20l4-1 11-11-3-3L5 16zM14 6l3 3",
  lens: "M10 4a6 6 0 1 0 0 12 6 6 0 0 0 0-12zM15 15l5 5",
  globe: "M12 3a9 9 0 1 0 0 18 9 9 0 0 0 0-18zM3 12h18M12 3c3 3 3 15 0 18M12 3c-3 3-3 15 0 18",
  helpers: "M8 8a3 3 0 1 0 0-.1zM16 8a3 3 0 1 0 0-.1zM3 20c0-3 2-5 5-5s5 2 5 5M11 20c0-3 2-5 5-5s5 2 5 5",
  todo: "M4 6l1.5 1.5L8 5M11 6h9M4 12l1.5 1.5L8 11M11 12h9M4 18h4M11 18h9",
  gear: "M12 8a4 4 0 1 0 0 8 4 4 0 0 0 0-8zM12 2v3M12 19v3M2 12h3M19 12h3M5 5l2 2M17 17l2 2M5 19l2-2M17 7l2-2",
  sliders: "M4 6h9M17 6h3M4 12h3M11 12h9M4 18h11M19 18h1M15 4v4M9 10v4M17 16v4",
  chevron: "M9 6l6 6-6 6",
  down: "M6 9l6 6 6-6",
  check: "M5 12l5 5 9-10",
  x: "M6 6l12 12M18 6L6 18",
  warn: "M12 3l10 18H2zM12 10v5M12 18v.5",
  folder: "M3 6h6l2 2h10v11H3z",
  file: "M7 3h8l4 4v14H7zM15 3v4h4",
  panel: "M3 4h18v16H3zM15 4v16",
  sidebar: "M3 4h18v16H3zM9 4v16",
  play: "M7 5l12 7-12 7z",
  stop: "M7 7h10v10H7z",
  refresh: "M20 11a8 8 0 1 0-2.3 5.7M20 4v7h-7",
  send: "M4 12l16-8-6 16-2-7z",
  attach: "M20 11l-8 8a5 5 0 0 1-7-7l9-9a3.5 3.5 0 0 1 5 5l-9 9a2 2 0 0 1-3-3l8-8",
  bolt: "M13 3L5 14h6l-1 7 8-11h-6z",
  cpu: "M7 7h10v10H7zM10 3v4M14 3v4M10 17v4M14 17v4M3 10h4M3 14h4M17 10h4M17 14h4",
  copy: "M8 8h12v12H8zM4 16V4h12",
  trash: "M4 7h16M9 7V4h6v3M6 7l1 13h10l1-13",
  diff: "M6 3v12M3 9h6M15 21V9M12 15h6M18 3a3 3 0 1 0 0 .1",
  eye: "M2 12s4-7 10-7 10 7 10 7-4 7-10 7S2 12 2 12zM12 9a3 3 0 1 0 0 6 3 3 0 0 0 0-6z",
  command: "M9 6a3 3 0 1 0-3 3h12a3 3 0 1 0-3-3v12a3 3 0 1 0 3-3H6a3 3 0 1 0 3 3z",
  keyboard: "M3 6h18v12H3zM7 10h.01M11 10h.01M15 10h.01M7 14h10",
  sun: "M12 8a4 4 0 1 0 0 8 4 4 0 0 0 0-8zM12 2v2M12 20v2M2 12h2M20 12h2M5 5l1.5 1.5M17.5 17.5L19 19M5 19l1.5-1.5M17.5 6.5L19 5",
  moon: "M20 14A8 8 0 1 1 10 4a6 6 0 0 0 10 10z",
  note: "M5 4h14v12l-4 4H5zM15 20v-4h4",
  image: "M3 5h18v14H3zM3 16l5-5 4 4 3-3 6 6M15 9h.01",
  zip: "M7 3h10v18H7zM12 3v2M12 7v2M12 11v2M11 15h2v3h-2z",
  question: "M9 9a3 3 0 1 1 4 2.8c-.7.3-1 .9-1 1.7V15M12 18v.5",
  arrowdown: "M12 4v14M6 12l6 6 6-6",
  arrowup: "M12 20V6M6 12l6-6 6 6",
  wrench: "M14 6a4 4 0 0 0 5 5l-9 9-3-3 9-9a4 4 0 0 1-2-2z",
  pulse: "M3 12h4l3-7 4 14 3-7h4",
  network: "M12 3v6M5 21v-4h14v4M12 9a2 2 0 1 0 0 .1M12 11v6",
  tag: "M3 12.5V4h8.5l9.5 9.5-8 8zM7.5 7.5h.01",
  clock: "M12 3a9 9 0 1 0 0 18 9 9 0 0 0 0-18zM12 7v5l3 3",
  list: "M8 6h13M8 12h13M8 18h13M3 6h.01M3 12h.01M3 18h.01",
  burst: "M12 2v6M12 16v6M2 12h6M16 12h6M5 5l4 4M15 15l4 4M5 19l4-4M15 9l4-4",
  reaper: "M4 20L16 8M14 4a8 8 0 0 1 6 8c-3-1-5-3-6-8z",
  shell: "M4 17l6-5-6-5M12 19h8",
  tmux: "M3 4h18v16H3zM12 4v16M12 12h9",
  service: "M5 5h14v5H5zM5 14h14v5H5zM8 7.5h.01M8 16.5h.01",
  procs: "M4 20V10M10 20V4M16 20v-7M22 20H2",
  dot: "M12 12h.01",
  target: "M12 3a9 9 0 1 0 0 18 9 9 0 0 0 0-18zM12 7.5a4.5 4.5 0 1 0 0 9 4.5 4.5 0 0 0 0-9zM12 11.5v1",
  graph: "M6 4a2 2 0 1 0 0 4 2 2 0 0 0 0-4zM18 7a2 2 0 1 0 0 4 2 2 0 0 0 0-4zM11 16a2 2 0 1 0 0 4 2 2 0 0 0 0-4zM7.9 6.5l8.2 1.9M6.8 7.8l3.4 8.4M16.9 10.6l-4.6 5.8",
  calendar: "M4 6h16v14H4zM4 10h16M8 3v4M16 3v4",
  snooze: "M12 5a8 8 0 1 0 0 16 8 8 0 0 0 0-16zM12 9v4l2.5 2.5M4 4l3 2M20 4l-3 2",
};
export function icon(name, cls = "") {
  const s = document.createElementNS("http://www.w3.org/2000/svg", "svg");
  s.setAttribute("viewBox", "0 0 24 24");
  s.setAttribute("aria-hidden", "true");
  if (cls) s.setAttribute("class", cls);
  const p = document.createElementNS("http://www.w3.org/2000/svg", "path");
  p.setAttribute("d", P[name] || P.dot);
  s.append(p);
  return s;
}
export const ICONS = Object.keys(P);

// ---------- formatting ----------
export function ago(ts) {
  if (!ts) return "";
  const s = Date.now() / 1000 - ts;
  if (s < 60) return "now";
  if (s < 3600) return `${Math.floor(s / 60)}m`;
  if (s < 86400) return `${Math.floor(s / 3600)}h`;
  if (s < 86400 * 7) return `${Math.floor(s / 86400)}d`;
  return new Date(ts * 1000).toLocaleDateString();
}
/** "5m ago", "just now", or the date alone: ago() inside a sentence. */
export const since = (ts, short = ago(ts)) => (short === "now" ? "just now" : /^\d+(m|h|d|w|mo|y)$/.test(short) ? `${short} ago` : short);
// Absolute times for chats (24h, day-first, fixed names so every Windows locale reads the same).
const WD = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"];
const MO = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
const MO_LONG = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"];
const hhmm = (d) => `${String(d.getHours()).padStart(2, "0")}:${String(d.getMinutes()).padStart(2, "0")}`;
const sameDay = (a, b) => a.getFullYear() === b.getFullYear() && a.getMonth() === b.getMonth() && a.getDate() === b.getDate();
/** "14:32" today, "9 Dec, 14:32" this year, else "9 Dec 2025, 14:32". ts in seconds. */
export function when(ts, now = new Date()) {
  if (!ts) return "";
  const d = new Date(ts * 1000);
  if (sameDay(d, now)) return hhmm(d);
  return `${d.getDate()} ${MO[d.getMonth()]}${d.getFullYear() === now.getFullYear() ? "" : ` ${d.getFullYear()}`}, ${hhmm(d)}`;
}
/** "Tue 9 Dec 2026, 14:41" */
export function whenLong(ts) {
  if (!ts) return "";
  const d = new Date(ts * 1000);
  return `${WD[d.getDay()]} ${d.getDate()} ${MO[d.getMonth()]} ${d.getFullYear()}, ${hhmm(d)}`;
}
/** Chat-list bucket by last activity: {key, label}, newest buckets first. */
export function dayBucket(ts, now = new Date()) {
  const d = new Date((ts || 0) * 1000);
  const start = new Date(now.getFullYear(), now.getMonth(), now.getDate()).getTime();
  const t = d.getTime();
  if (t >= start) return { key: "today", label: "Today" };
  if (t >= start - 864e5) return { key: "yesterday", label: "Yesterday" };
  if (t >= start - 7 * 864e5) return { key: "week", label: "Previous 7 days" };
  if (d.getFullYear() === now.getFullYear() && d.getMonth() === now.getMonth()) return { key: "month", label: "Earlier this month" };
  return { key: `m${d.getFullYear()}-${d.getMonth()}`, label: `${MO_LONG[d.getMonth()]}${d.getFullYear() === now.getFullYear() ? "" : ` ${d.getFullYear()}`}` };
}
/** "42s", "3:07", "1:02:09" from milliseconds. */
export function clock(ms) {
  const s = Math.max(0, Math.floor(ms / 1000));
  if (s < 60) return `${s}s`;
  const hh = Math.floor(s / 3600), mm = Math.floor((s % 3600) / 60), ss = String(s % 60).padStart(2, "0");
  return hh ? `${hh}:${String(mm).padStart(2, "0")}:${ss}` : `${mm}:${ss}`;
}
export const kfmt = (n) => (n == null ? "?" : n >= 1e6 ? `${(n / 1e6).toFixed(2)}M` : n >= 1000 ? `${(n / 1000).toFixed(1)}k` : String(n));
export const bytes = (n) => {
  if (n == null) return "";
  const u = ["B", "KB", "MB", "GB", "TB"];
  let i = 0;
  while (n >= 1024 && i < u.length - 1) { n /= 1024; i++; }
  return `${n.toFixed(i ? 1 : 0)} ${u[i]}`;
};
/** SI rate, e.g. "1.2 MB/s" (1000 steps, as the iOS dashboard). */
export const rate = (n) => {
  const u = ["B", "KB", "MB", "GB"];
  let i = 0;
  n = n || 0;
  while (n >= 1000 && i < u.length - 1) { n /= 1000; i++; }
  return `${n < 100 ? n.toFixed(1) : n.toFixed(0)} ${u[i]}/s`;
};
export const cid = () => Math.random().toString(36).slice(2, 10) + Date.now().toString(36);
export const tilde = (p) => (p || "").replace(/^\/root(?=\/|$)/, "~");
export const debounce = (fn, ms) => { let t; return (...a) => { clearTimeout(t); t = setTimeout(() => fn(...a), ms); }; };

// ---------- app state + bus ----------
export const app = { unlocked: false, view: "chats", server: "" }; // server: the address of the box, from unlock
const bus = new EventTarget();
export const on = (name, fn) => bus.addEventListener(name, (e) => fn(e.detail));
export const emit = (name, detail) => bus.dispatchEvent(new CustomEvent(name, { detail }));

// ---------- settings (localStorage, no secrets) ----------
const SKEY = "helm.settings.v2";
const DEFAULTS = { theme: "dark", rawTools: false, panelOpen: false, panelWidth: 440, panelTab: "changes", sidebarWidth: 280, collapsed: [], recents: [], dropSeen: 0, navCollapsed: false };
let S = { ...DEFAULTS };
try { S = { ...DEFAULTS, ...JSON.parse(localStorage.getItem(SKEY) || "{}") }; } catch { /* default */ }
export const settings = {
  get: (k) => S[k],
  set: (k, v) => { S[k] = v; try { localStorage.setItem(SKEY, JSON.stringify(S)); } catch { /* full */ } emit("setting", { k, v }); },
};
export const reducedMotion = () => window.matchMedia("(prefers-reduced-motion: reduce)").matches;

// ---------- toasts and modals ----------
export function toast(text, kind = "", ms = 3200) {
  const t = h("div", { class: `toast ${kind}` }, text);
  $("toasts").append(t);
  setTimeout(() => t.classList.add("out"), ms);
  setTimeout(() => t.remove(), ms + 500);
}
export const fail = (e) => toast(String(e && e.message ? e.message : e), "bad");

export const openModals = new Set(); // close functions, so locking dismisses them
export function modal(title, body, buttons, opts = {}) {
  return new Promise((resolve) => {
    let busy = false;
    const close = (v) => {
      openModals.delete(close);
      root.remove();
      document.removeEventListener("keydown", onKey, true);
      resolve(v);
    };
    const onKey = (e) => { if (e.key === "Escape" && !busy) { e.stopPropagation(); e.preventDefault(); close(null); } };
    const btns = buttons.map((b) => h("button", { class: `btn ${b.kind || "ghost"}`, onclick: async () => {
      // An async action (e.g. "Start" creating a session) runs once: a second
      // click while it is in flight used to create a duplicate session.
      if (busy) return;
      if (!b.value) { close(b.result); return; }
      busy = true;
      btns.forEach((x) => (x.disabled = true));
      let v;
      try { v = await b.value(); } finally { busy = false; btns.forEach((x) => (x.disabled = false)); }
      if (v !== undefined && openModals.has(close)) close(v);
    } }, b.label));
    const root = h("div", { class: "modal-back", onmousedown: (e) => e.target === root && !busy && close(null) },
      h("div", { class: `modal ${opts.wide ? "wide" : ""} ${opts.cls || ""}` },
        title ? h("h3", {}, title) : null,
        h("div", { class: "modal-body" }, typeof body === "function" ? body(close) : body),
        btns.length ? h("div", { class: "modal-foot" }, btns) : null));
    openModals.add(close);
    document.addEventListener("keydown", onKey, true);
    $("modal-root").append(root);
    const f = root.querySelector("input,textarea,select");
    if (f) setTimeout(() => f.focus(), 30);
  });
}
export async function ask(title, label, value = "") {
  const inp = h("input", { value, class: "wide" });
  inp.addEventListener("keydown", (e) => { if (e.key === "Enter") inp.closest(".modal").querySelector(".modal-foot .primary").click(); });
  return modal(title, h("label", { class: "field" }, label, inp), [
    { label: "Cancel", result: null },
    { label: "OK", kind: "primary", result: undefined, value: () => inp.value },
  ]);
}
export const confirmBox = (title, text, label = "Delete", kind = "danger") =>
  modal(title, h("p", {}, text), [{ label: "Cancel", result: false }, { label, kind, result: true }]);

/** A read-only text sheet (command output, logs). */
export function textSheet(title, text, extra = null) {
  return modal(title, h("div", { class: "sheet" }, extra, h("pre", { class: "mono out-pre" }, text || "(no output)")),
    [{ label: "Copy", value: () => { navigator.clipboard.writeText(text || ""); toast("Copied"); return undefined; } }, { label: "Close", kind: "primary", result: null }], { wide: true });
}

// ---------- timers ----------
// every(): cleared on lock. Views use their own loop() for "while visible".
export const timers = new Set();
export function every(ms, fn) { const t = setInterval(fn, ms); timers.add(t); return t; }
export function clearEvery(t) { clearInterval(t); timers.delete(t); }
export function stopTimers() { timers.forEach(clearInterval); timers.clear(); }

/**
 * Poll fn every ms while active() holds. Returns stop(). The first call runs
 * at once; a slow call never overlaps the next tick.
 */
export function loop(fn, ms, active = () => true) {
  let stopped = false, t = null;
  const tick = async () => {
    if (stopped) return;
    if (app.unlocked && active()) { try { await fn(); } catch { /* the view shows its own error */ } }
    if (!stopped) t = setTimeout(tick, typeof ms === "function" ? ms() : ms);
  };
  tick();
  return () => { stopped = true; clearTimeout(t); };
}

// ---------- transfers ----------
// Every upload/download carries a transfer id; Rust streams "transfer"
// events {id, done, total} and aborts when cancel_transfer is called.
const transfers = new Map();
export const isCancel = (e) => String(e) === "cancelled";
T.event.listen("transfer", (e) => {
  const t = transfers.get(e.payload.id);
  if (!t) return;
  t.done = e.payload.done;
  t.total = e.payload.total;
  renderTransfer(t);
  if (t.onProgress) t.onProgress(t);
});
export function transferPct(t) { return t.total ? Math.min(100, (t.done / t.total) * 100) : 0; }
function renderTransfer(t) {
  const secs = (Date.now() - t.started) / 1000;
  const r = secs > 0.5 ? t.done / secs : 0;
  const eta = r && t.total > t.done ? Math.round((t.total - t.done) / r) : null;
  const status = t.state === "active"
    ? [t.total ? `${bytes(t.done)} of ${bytes(t.total)}` : bytes(t.done), r ? `${bytes(r)}/s` : null, eta != null ? (eta >= 60 ? `${Math.ceil(eta / 60)} min left` : `${eta}s left`) : null].filter(Boolean).join(" · ")
    : t.state === "done" ? `Done · ${bytes(t.total || t.done)}` : t.state === "cancelled" ? "Cancelled" : t.error;
  t.el.className = `xfer ${t.state}`;
  put(t.el, 
    h("span", { class: "xfer-icon" }, icon(t.state === "failed" ? "warn" : t.state === "done" ? "check" : t.kind === "down" ? "arrowdown" : "arrowup")),
    h("div", { class: "xfer-main" },
      h("div", { class: "xfer-name", title: t.name }, t.name),
      h("div", { class: "xfer-bar" + (t.state === "active" && !t.total ? " indet" : "") }, h("i", { style: { transform: `scaleX(${(t.state === "done" ? 100 : transferPct(t)) / 100})` } })),
      h("div", { class: "xfer-meta" }, status)),
    t.state === "failed" && t.retry
      ? h("button", { class: "btn ghost small xfer-retry", title: "Try again", onclick: () => { dropTransfer(t); try { const r = t.retry(); if (r && r.catch) r.catch(() => {}); } catch { /* the retry reports its own error */ } } }, icon("refresh"), "Retry")
      : null,
    t.state === "active"
      ? h("button", { class: "xfer-x", title: "Cancel", "aria-label": `Cancel ${t.name}`, onclick: () => invoke("cancel_transfer", { id: t.id }).catch(fail) }, icon("x"))
      : h("button", { class: "xfer-x", title: "Dismiss", "aria-label": "Dismiss", onclick: () => dropTransfer(t) }, icon("x")));
  $("transfers").classList.toggle("hidden", !transfers.size);
  emitTransfers();
}
function dropTransfer(t) { transfers.delete(t.id); t.el.remove(); $("transfers").classList.toggle("hidden", !transfers.size); emitTransfers(); }
// Status bar: how many transfers are running and their combined progress.
function emitTransfers() {
  const act = [...transfers.values()].filter((x) => x.state === "active");
  const total = act.reduce((a, x) => a + (x.total || 0), 0), done = act.reduce((a, x) => a + (x.done || 0), 0);
  emit("transfers", { active: act.length, all: transfers.size, pct: total ? Math.min(100, (done / total) * 100) : null });
}
/**
 * Run one upload/download with a card in the transfers tray. cmd is a Tauri
 * command name (invoked with args plus the transfer id) or a function
 * (transferId) => Promise. opts.retry, when given, puts a Retry button on the
 * card if the transfer fails; opts.silent(error) true drops the card at once
 * (an expected failure the caller handles, like a folder given to upload).
 */
export async function runTransfer(kind, name, cmd, args, onProgress, opts = {}) {
  const t = { id: cid(), kind, name, done: 0, total: 0, started: Date.now(), state: "active", error: "", onProgress, retry: opts.retry || null, el: h("div") };
  transfers.set(t.id, t);
  $("transfers").append(t.el);
  renderTransfer(t);
  if (onProgress) onProgress(t);
  try {
    const r = typeof cmd === "function" ? await cmd(t.id) : await invoke(cmd, { ...args, transfer: t.id });
    t.state = "done";
    return r;
  } catch (e) {
    t.state = isCancel(e) ? "cancelled" : "failed";
    t.error = String(e);
    if (opts.silent && opts.silent(e)) t.silent = true;
    throw e;
  } finally {
    if (t.silent) dropTransfer(t);
    else {
      renderTransfer(t);
      // A failure with Retry stays until dismissed; others clear themselves.
      if (!(t.state === "failed" && t.retry)) setTimeout(() => transfers.get(t.id) === t && dropTransfer(t), t.state === "done" ? 3000 : t.state === "cancelled" ? 2500 : 15000);
    }
  }
}

// ---------- pasted files ----------
// A pasted screenshot or a file copied in Explorer reaches the webview as a
// File with contents but no path, so it goes up as bytes (upload_bytes)
// instead of through the path-based upload command.
export const PASTE_MAX = 200 * 1024 * 1024;
/** Files on a paste event's clipboard (empty when it holds only text). */
export function pastedFiles(e) {
  const dt = e && e.clipboardData;
  if (!dt) return [];
  let files = [...(dt.files || [])];
  if (!files.length) files = [...(dt.items || [])].filter((i) => i.kind === "file").map((i) => i.getAsFile()).filter(Boolean);
  const d = new Date(), pad = (n) => String(n).padStart(2, "0");
  const stamp = `${d.getFullYear()}${pad(d.getMonth() + 1)}${pad(d.getDate())}-${pad(d.getHours())}${pad(d.getMinutes())}${pad(d.getSeconds())}`;
  return files.map((f, i) => {
    // Screenshots arrive as "image.png"; give them a name that won't clash.
    if (f.name && !/^image\.(png|jpe?g|gif|bmp|webp)$/i.test(f.name)) return f;
    const ext = (f.type.split("/")[1] || "png").replace("jpeg", "jpg").replace(/[^a-z0-9]/gi, "");
    return new File([f], `pasted-${stamp}${files.length > 1 ? `-${i + 1}` : ""}.${ext}`, { type: f.type });
  });
}
/** Upload a File's bytes to a multipart endpoint (the Rust upload_bytes). */
export async function uploadBytes(file, endpoint, fields, transfer) {
  if (file.size > PASTE_MAX) throw `${file.name} is ${bytes(file.size)}; paste is limited to ${bytes(PASTE_MAX)}. Drag it in or use the file picker instead.`;
  let buf;
  try { buf = new Uint8Array(await file.arrayBuffer()); } catch { throw `${file.name}: can't read it from the clipboard (folders can't be pasted; drag them in instead)`; }
  const meta = encodeURIComponent(JSON.stringify({ endpoint, name: file.name, fields: fields || {}, transfer: transfer || null }));
  return invoke("upload_bytes", buf, { headers: { "x-helm-meta": meta } });
}

// ---------- file kinds ----------
const EXT_KIND = {
  code: "js mjs cjs ts tsx jsx py rs go rb java kt swift c h cc cpp hpp cs php sh bash zsh ps1 lua sql toml yaml yml json jsonc xml html htm css scss vue svelte dockerfile makefile r jl ex exs".split(" "),
  doc: "md markdown txt rst log csv tsv pdf doc docx odt rtf tex ini conf cfg env".split(" "),
  img: "png jpg jpeg gif webp svg bmp ico heic avif".split(" "),
  arc: "zip tar gz tgz bz2 xz 7z rar zst".split(" "),
  media: "mp3 wav flac ogg m4a mp4 mkv mov avi webm".split(" "),
};
export function fileKind(name, isDir) {
  if (isDir) return "dir";
  const n = (name || "").toLowerCase();
  const ext = n.includes(".") ? n.split(".").pop() : n;
  for (const [k, list] of Object.entries(EXT_KIND)) if (list.includes(ext)) return k;
  return "file";
}
export const KIND_GLYPH = { dir: "▰", code: "</>", doc: "≣", img: "◩", arc: "▦", media: "♪", file: "▢" };
export const KIND_ICON = { dir: "folder", code: "code", doc: "note", img: "image", arc: "zip", media: "music", file: "file" };
export const fileGlyph = (name, isDir) => KIND_GLYPH[fileKind(name, isDir)];
export const IMG_MIME = { png: "image/png", jpg: "image/jpeg", jpeg: "image/jpeg", gif: "image/gif", webp: "image/webp", bmp: "image/bmp", ico: "image/x-icon", avif: "image/avif", svg: "image/svg+xml" };
export const imageMime = (name) => IMG_MIME[(name || "").toLowerCase().split(".").pop()] || null;

/** Load a box image as a data: URL (the CSP only allows data: images). */
export async function imageURL(path, name, max = 6 * 1024 * 1024) {
  const mime = imageMime(name || path);
  if (!mime) return null;
  const r = await fetchFile(path, max);
  if (r.truncated) return null;
  if (r.b64) return `data:${mime};base64,${r.b64}`;
  if (r.text != null && mime === "image/svg+xml") return `data:${mime};charset=utf-8,${encodeURIComponent(r.text)}`;
  return null;
}

// ---------- views ----------
// Each view registers {mount(el), show(), hide()}. mount runs once.
export const views = new Map();
export function registerView(name, v) { views.set(name, { ...v, mounted: false }); }

/** Commands contributed to the Ctrl+K palette: [{group, title, hint, run}] */
const providers = [];
export function provideCommands(fn) { providers.push(fn); }
export function paletteCommands() { return providers.flatMap((fn) => { try { return fn() || []; } catch { return []; } }); }

// ---------- context menus (2.2) ----------
// contextMenu(event, items): items are {label, icon, run, danger, disabled, hint}
// or "-" for a separator. Opens at the pointer (or under the focused element
// for the keyboard menu key), clamps to the window, and closes on outside
// click, Escape, scroll, resize or blur. Arrow keys move, Enter runs.
let ctxClose = null;
export function contextMenu(e, items) {
  if (e && e.preventDefault) { e.preventDefault(); e.stopPropagation(); }
  if (ctxClose) ctxClose();
  const list = (items || []).filter(Boolean);
  if (!list.length) return;
  const menu = h("div", { class: "ctx-menu", role: "menu" });
  const btns = [];
  for (const it of list) {
    if (it === "-") { menu.append(h("div", { class: "ctx-sep", role: "separator" })); continue; }
    const b = h("button", { class: `ctx-item${it.danger ? " danger" : ""}`, role: "menuitem", disabled: !!it.disabled, tabindex: "-1",
      onclick: () => { close(); try { const r = it.run && it.run(); if (r && r.catch) r.catch(fail); } catch (er) { fail(er); } } },
    it.icon ? icon(it.icon) : h("span", { class: "ctx-noic" }), h("span", { class: "ctx-label" }, it.label), it.hint ? h("span", { class: "ctx-hint" }, it.hint) : null);
    btns.push(b);
    menu.append(b);
  }
  document.body.append(menu);
  let x = e && e.clientX, y = e && e.clientY;
  if (!x && !y && e && e.target && e.target.getBoundingClientRect) { const r = e.target.getBoundingClientRect(); x = r.left + 12; y = r.bottom - 4; }
  const mw = menu.offsetWidth, mh = menu.offsetHeight;
  menu.style.left = `${Math.max(4, Math.min(x || 0, innerWidth - mw - 6))}px`;
  menu.style.top = `${Math.max(4, (y || 0) + mh > innerHeight - 6 ? (y || 0) - mh : (y || 0))}px`;
  const prevFocus = document.activeElement;
  const enabled = () => btns.filter((b) => !b.disabled);
  const focusAt = (i) => { const en = enabled(); if (en.length) en[(i + en.length) % en.length].focus(); };
  const onKey = (ev) => {
    const en = enabled(), i = en.indexOf(document.activeElement);
    if (ev.key === "Escape") { ev.preventDefault(); ev.stopPropagation(); close(); if (prevFocus && prevFocus.focus) prevFocus.focus(); }
    else if (ev.key === "ArrowDown") { ev.preventDefault(); focusAt(i + 1); }
    else if (ev.key === "ArrowUp") { ev.preventDefault(); focusAt(i < 0 ? -1 : i - 1); }
    else if (ev.key === "Home") { ev.preventDefault(); focusAt(0); }
    else if (ev.key === "End") { ev.preventDefault(); focusAt(-1); }
    else if (ev.key === "Tab") { ev.preventDefault(); }
  };
  const onDown = (ev) => { if (!menu.contains(ev.target)) close(); };
  const close = () => {
    if (!menu.isConnected) return;
    menu.remove();
    document.removeEventListener("keydown", onKey, true);
    document.removeEventListener("pointerdown", onDown, true);
    document.removeEventListener("scroll", close, true);
    window.removeEventListener("resize", close);
    window.removeEventListener("blur", close);
    ctxClose = null;
  };
  ctxClose = close;
  document.addEventListener("keydown", onKey, true);
  document.addEventListener("pointerdown", onDown, true);
  document.addEventListener("scroll", close, true);
  window.addEventListener("resize", close);
  window.addEventListener("blur", close);
  if (!e || !e.clientX) focusAt(0); else menu.focus({ preventScroll: true });
}
/** Wire right-click and the keyboard menu key (Shift+F10) on an element. */
export function withMenu(el, itemsFn) {
  el.addEventListener("contextmenu", (e) => contextMenu(e, itemsFn(e)));
  el.addEventListener("keydown", (e) => { if ((e.key === "F10" && e.shiftKey) || e.key === "ContextMenu") contextMenu({ target: el, preventDefault: () => e.preventDefault(), stopPropagation: () => {} }, itemsFn(e)); });
  return el;
}
export const copyText = (t, what = "Copied") => navigator.clipboard.writeText(String(t)).then(() => toast(what), fail);

// ---------- sortable tables (2.2) ----------
// sortable(table, key): headers with data-sort="text"|"num" become buttons
// that sort the tbody client-side (click again to reverse, a third time to go
// back to the server order). The choice is kept per key, survives tbody
// re-renders (a MutationObserver re-applies it), and rows with class "dir" stay
// on top when the table has data-dirs-first. Cells may carry data-v for the
// sort value when the shown text differs (sizes, times).
const sortKeys = new Map();
export function sortable(table, key) {
  const head = table.tHead && table.tHead.rows[0];
  const body = table.tBodies[0];
  if (!head || !body) return table;
  const ths = [...head.cells];
  const order = (tr) => (tr.dataset.ord != null ? Number(tr.dataset.ord) : 0);
  let busy = false;
  const apply = () => {
    if (busy) return;
    busy = true;
    const st = sortKeys.get(key);
    const rows = [...body.rows].filter((r) => !r.classList.contains("fx-empty"));
    rows.forEach((r, i) => { if (r.dataset.ord == null) r.dataset.ord = String(i); });
    let sorted = rows.slice().sort((a, b) => order(a) - order(b));
    if (st) {
      const type = ths[st.i] && ths[st.i].dataset.sort;
      const val = (tr) => { const c = tr.cells[st.i]; if (!c) return ""; const v = c.dataset.v != null ? c.dataset.v : c.textContent.trim(); return type === "num" ? (v === "" || v === "—" ? -Infinity : Number(v)) : v.toLowerCase(); };
      sorted.sort((a, b) => {
        if (table.dataset.dirsFirst != null) { const d = b.classList.contains("dir") - a.classList.contains("dir"); if (d) return d; }
        const x = val(a), y = val(b);
        const c = type === "num" ? x - y : String(x).localeCompare(String(y), undefined, { numeric: true, sensitivity: "base" });
        return (c || order(a) - order(b)) * st.dir;
      });
    }
    if (sorted.some((r, i) => body.rows[i] !== r)) sorted.forEach((r) => body.append(r));
    ths.forEach((th, i) => {
      if (th.dataset.sort == null) return;
      const on = st && st.i === i;
      th.setAttribute("aria-sort", on ? (st.dir > 0 ? "ascending" : "descending") : "none");
      const ic = th.querySelector(".th-sort");
      if (ic) ic.replaceChildren(icon(on ? (st.dir > 0 ? "sortup" : "sortdown") : "sortdown"));
      th.classList.toggle("sorted", !!on);
    });
    busy = false;
  };
  ths.forEach((th, i) => {
    if (th.dataset.sort == null || th.dataset.sortBound) return;
    th.dataset.sortBound = "1";
    th.classList.add("th-sortable");
    th.tabIndex = 0;
    th.append(h("span", { class: "th-sort", "aria-hidden": "true" }));
    const cycle = () => {
      const st = sortKeys.get(key);
      sortKeys.set(key, !st || st.i !== i ? { i, dir: th.dataset.sort === "num" ? -1 : 1 } : st.dir === (th.dataset.sort === "num" ? -1 : 1) ? { i, dir: -st.dir } : null);
      if (!sortKeys.get(key)) sortKeys.delete(key);
      apply();
    };
    th.addEventListener("click", cycle);
    th.addEventListener("keydown", (e) => { if (e.key === "Enter" || e.key === " ") { e.preventDefault(); cycle(); } });
  });
  new MutationObserver(() => { if (!busy) apply(); }).observe(body, { childList: true });
  apply();
  return table;
}
