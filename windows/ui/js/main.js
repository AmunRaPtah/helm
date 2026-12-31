// Helm for Windows: shell wiring. Lock screen + 30 min idle lock, the
// navigation pane and status bar, views, theme, settings, global shortcuts and drag-and-drop.
import { T, invoke, $, h, icon, app, on, emit, settings, views, openModals, stopTimers, every, toast, tilde, pastedFiles } from "./core.js";
import { store, refreshSessions, loadHarnesses } from "./sessions.js";
import { mountSidebar, focusSearch, stepSession, newSession } from "./sidebar.js";
import { currentChat, closeChat, interrupt, attachPaths, attachFiles, chooseModel, focusComposer } from "./chat.js";
import { mountPanel, setTab } from "./panel.js";
import { openPalette, showShortcuts } from "./palette.js";
import { sendFiles, sendBlobs, startDropPolling, unreadCount } from "./drop.js";
import "./box.js";
import { startMissionPolling } from "./mission.js";
import { notebookDrop, notebookDropTarget } from "./notebook.js";
import { pcDropHint, pcDrop, pcWatch, startPcWatch } from "./pc.js";
import { uploadToFolder, uploadBlobs, currentFolder } from "./files.js";
import { provideCommands } from "./core.js";

on("palette", () => openPalette());

// [id, label, icon, Ctrl+digit]. PC sits next to Box on the rail but takes
// Ctrl+6 so the 2.0 shortcuts (Ctrl+1..5) keep their meaning; Mission sits
// under Chats and takes Ctrl+7 for the same reason.
const VIEWS = [["chats", "Chats", "chat", 1], ["mission", "Mission", "target", 7], ["box", "Box", "cpu", 2], ["pc", "PC", "terminal", 6], ["files", "Files", "folder", 3], ["drop", "Drop", "drop", 4], ["settings", "Settings", "sliders", 5]];
const viewByKey = (n) => (VIEWS.find((v) => v[3] === n) || [])[0];

// ---------- theme ----------
function applyTheme() {
  const t = settings.get("theme") || "dark";
  const dark = t === "system" ? !window.matchMedia("(prefers-color-scheme: light)").matches : t !== "light";
  document.documentElement.dataset.theme = dark ? "dark" : "light";
}
applyTheme();
window.matchMedia("(prefers-color-scheme: light)").addEventListener("change", applyTheme);
on("setting", ({ k }) => { if (k === "theme") applyTheme(); });

T.app.getVersion().then((v) => { app.version = v; document.querySelectorAll("[data-version]").forEach((e) => (e.textContent = `v${v}`)); }).catch(() => {});

// ---------- navigation pane (2.2) ----------
// A WinUI-style NavigationView: icon + label rows, collapsible to icons with
// the hamburger or Ctrl+B (remembered in settings.navCollapsed). Narrow
// windows (< 1100 px) show the compact pane whatever the setting says.
const rail = $("rail");
const navBtn = (attrs, ic, label, hint, extra = null) => h("button", { class: "rail-btn", ...attrs, "aria-label": label, title: hint ? `${label} (${hint})` : label },
  h("span", { class: "rail-ic" }, icon(ic), extra), h("span", { class: "rail-label" }, label), hint ? h("span", { class: "rail-key" }, hint) : null);
rail.querySelector(".rail-mark").replaceWith(h("div", { class: "rail-top" },
  h("button", { class: "rail-btn rail-toggle", "aria-label": "Collapse navigation", title: "Collapse navigation (Ctrl+B)", onclick: () => toggleNav() }, h("span", { class: "rail-ic" }, icon("menu"))),
  h("div", { class: "rail-brand" }, h("img", { src: "helm-mark.svg", alt: "", class: "rail-mark" }), h("span", { class: "rail-label" }, "Helm"))));
for (const [id, label, ic, key] of VIEWS) {
  rail.querySelector(".rail-nav").append(navBtn({ "data-view": id, onclick: () => showView(id) }, ic, label, `Ctrl+${key}`,
    id === "drop" ? h("b", { class: "rail-badge hidden", id: "drop-badge" })
      : id === "mission" ? h("b", { class: "rail-badge alert hidden", id: "mission-badge" }) : null));
}
rail.querySelector(".rail-foot").append(
  navBtn({ onclick: () => openPalette() }, "command", "Commands", "Ctrl+K"),
  navBtn({ onclick: showShortcuts }, "keyboard", "Shortcuts", "Ctrl+/"),
  navBtn({ onclick: () => lockNow() }, "lock", "Lock", "Ctrl+L"));
function applyNav() {
  const c = !!settings.get("navCollapsed");
  document.body.classList.toggle("nav-collapsed", c);
  const t = rail.querySelector(".rail-toggle");
  t.setAttribute("aria-label", c ? "Expand navigation" : "Collapse navigation");
  t.title = `${c ? "Expand" : "Collapse"} navigation (Ctrl+B)`;
  t.setAttribute("aria-expanded", String(!c));
}
function toggleNav() {
  // In a narrow window the pane is compact regardless; the toggle then just flips the saved choice.
  settings.set("navCollapsed", !settings.get("navCollapsed"));
}
applyNav();
on("setting", ({ k }) => { if (k === "navCollapsed") applyNav(); });
on("drop-unread", (n) => { const b = $("drop-badge"); b.textContent = n > 9 ? "9+" : String(n); b.classList.toggle("hidden", !n); });
// Mission: what is due today or overdue plus open decisions (/mission/summary "plan.badge"; "urgent" on an older box).
on("mission-urgent", (n) => {
  const b = $("mission-badge");
  b.textContent = n > 99 ? "99+" : String(n);
  b.classList.toggle("hidden", !n);
  b.closest(".rail-btn").title = n ? `Mission: ${n} waiting on you today (Ctrl+7)` : "Mission (Ctrl+7)";
});

// ---------- status bar (2.2) ----------
// Connection to helmd, PC reachability, transfers in flight, current view.
const sbConn = h("span", { class: "stb-item", id: "conn", title: "Connecting…" }, h("i", { class: "stb-dot" }), h("span", { class: "stb-t" }, "Connecting…"));
const sbPc = h("button", { class: "stb-item stb-btn", title: "Open the PC view (Ctrl+6)", onclick: () => showView("pc") }, h("i", { class: "stb-dot" }), h("span", { class: "stb-t" }, "PC: not checked"));
const sbXfer = h("button", { class: "stb-item stb-btn hidden", title: "Show transfers", onclick: () => { const t = $("transfers"); t.classList.remove("hidden"); t.scrollIntoView({ block: "end" }); } },
  icon("arrowdown"), h("span", { class: "stb-t" }), h("span", { class: "stb-bar" }, h("i")));
const sbView = h("span", { class: "stb-item stb-muted" });
$("shell").append(h("footer", { class: "statusbar", role: "status", "aria-label": "Status" }, sbConn, sbPc, sbXfer, h("span", { class: "stb-grow" }), sbView,
  h("span", { class: "stb-item stb-muted", "data-version": "" }, app.version ? `v${app.version}` : "")));
on("conn", ({ ok, err }) => {
  sbConn.className = `stb-item ${ok ? "ok" : "bad"}`;
  sbConn.title = ok ? "Connected to helmd over WireGuard" : `helmd unreachable: ${err}`;
  sbConn.querySelector(".stb-t").textContent = ok ? "Connected" : "Offline";
  document.body.classList.toggle("offline", !ok);
});
pcWatch(({ status, checking, offline }) => {
  const s = status;
  const state = offline ? "bad" : s && s.online ? "ok" : checking ? "busy" : "";
  sbPc.className = `stb-item stb-btn ${state}`;
  sbPc.querySelector(".stb-t").textContent = offline ? "PC offline" : s && s.online ? `PC online${s.latency_ms != null ? ` · ${Math.round(s.latency_ms)} ms` : ""}` : checking ? "PC: checking…" : "PC: not checked";
});
on("transfers", ({ active, pct }) => {
  sbXfer.classList.toggle("hidden", !active);
  sbXfer.querySelector(".stb-t").textContent = `${active} transfer${active === 1 ? "" : "s"}${pct != null ? ` · ${Math.round(pct)}%` : ""}`;
  const bar = sbXfer.querySelector(".stb-bar");
  bar.classList.toggle("indet", pct == null);
  bar.firstChild.style.width = pct == null ? "" : `${pct}%`;
});

// ---------- views ----------
function showView(v) {
  if (!views.has(v)) return;
  const prev = app.view;
  if (prev && prev !== v) { const pv = views.get(prev); if (pv && pv.mounted && pv.hide) pv.hide(); }
  app.view = v;
  rail.querySelectorAll(".rail-btn[data-view]").forEach((b) => { b.classList.toggle("active", b.dataset.view === v); b.setAttribute("aria-current", b.dataset.view === v ? "page" : "false"); });
  for (const [name] of VIEWS) $(`view-${name}`).classList.toggle("hidden", name !== v);
  document.body.dataset.view = v;
  sbView.textContent = (VIEWS.find((x) => x[0] === v) || [])[1] || "";
  const view = views.get(v);
  const el = $(`view-${v}`);
  if (!view.mounted) { el.replaceChildren(); view.mount(el); view.mounted = true; }
  if (view.show) view.show();
}
window.helmShowView = showView;

// ---------- settings view ----------
function seg(key, opts) {
  const wrap = h("div", { class: "seg", role: "radiogroup" });
  const draw = () => wrap.replaceChildren(...opts.map(([v, label]) => h("button", { class: `seg-b ${settings.get(key) === v ? "on" : ""}`, role: "radio", "aria-checked": settings.get(key) === v, onclick: () => { settings.set(key, v); draw(); } }, label)));
  draw();
  return wrap;
}
function toggle(key, label, desc) {
  const cb = h("input", { type: "checkbox", class: "switch", checked: !!settings.get(key), onchange: () => settings.set(key, cb.checked) });
  return h("label", { class: "set-row" }, h("div", {}, h("div", { class: "set-label" }, label), h("div", { class: "small muted" }, desc)), cb);
}
views.set("settings", {
  mounted: false,
  mount(el) {
    el.append(h("div", { class: "settings-view" },
      h("header", { class: "view-head" }, h("div", { class: "vh-title" }, icon("sliders"), h("h2", {}, "Settings"))),
      h("section", { class: "set-card" }, h("h4", {}, "Appearance"),
        h("div", { class: "set-row" }, h("div", {}, h("div", { class: "set-label" }, "Theme"), h("div", { class: "small muted" }, "Dark is the default; System follows Windows.")),
          seg("theme", [["dark", "Dark"], ["light", "Light"], ["system", "System"]])),
        toggle("rawTools", "Raw tool cards", "Show every tool call as its own block instead of the animated activity scenes."),
        h("div", { class: "set-row" }, h("div", {}, h("div", { class: "set-label" }, "Motion"), h("div", { class: "small muted" }, "Scenes go static when Windows has Show animations turned off (prefers-reduced-motion).")),
          h("span", { class: "small mono muted" }, window.matchMedia("(prefers-reduced-motion: reduce)").matches ? "reduced" : "full"))),
      h("section", { class: "set-card" }, h("h4", {}, "Security"),
        h("div", { class: "set-row" }, h("div", {}, h("div", { class: "set-label" }, "Auto-lock"), h("div", { class: "small muted" }, "Helm locks after 30 minutes without input and forgets the decrypted credentials.")),
          h("button", { class: "btn small", onclick: () => lockNow() }, icon("lock"), "Lock now"))),
      h("section", { class: "set-card" }, h("h4", {}, "Layout"),
        h("div", { class: "set-row" }, h("div", {}, h("div", { class: "set-label" }, "Reset layout"), h("div", { class: "small muted" }, "Sidebar and panel widths, collapsed project groups.")),
          h("button", { class: "btn small", onclick: () => { settings.set("sidebarWidth", 280); settings.set("panelWidth", 440); settings.set("collapsed", []); document.documentElement.style.setProperty("--sb-w", "280px"); document.documentElement.style.setProperty("--pn-w", "440px"); emit("sessions", store.sessions); toast("Layout reset"); } }, "Reset")),
        h("div", { class: "set-row" }, h("div", {}, h("div", { class: "set-label" }, "Keyboard"), h("div", { class: "small muted" }, "Everything is reachable from the keyboard.")),
          h("button", { class: "btn small", onclick: showShortcuts }, icon("keyboard"), "Shortcuts"))),
      h("p", { class: "small muted set-foot" }, "Helm ", h("span", { "data-version": "" }, app.version ? `v${app.version}` : ""), " · helmd over WireGuard")));
  },
});
provideCommands(() => [
  ...VIEWS.map(([id, label, , key]) => ({ group: "Go to", title: label, hint: `Ctrl+${key}`, run: () => showView(id) })),
  { group: "Helm", title: "Toggle light / dark theme", run: () => settings.set("theme", document.documentElement.dataset.theme === "dark" ? "light" : "dark") },
  { group: "Helm", title: settings.get("rawTools") ? "Show activity scenes" : "Show raw tool cards", run: () => settings.set("rawTools", !settings.get("rawTools")) },
  { group: "Helm", title: "Collapse or expand the navigation pane", hint: "Ctrl+B", run: () => toggleNav() },
  { group: "Helm", title: "Keyboard shortcuts", hint: "Ctrl+/", run: showShortcuts },
  { group: "Helm", title: "Lock Helm", hint: "Ctrl+L", run: () => lockNow() },
  { group: "Helm", title: "Reload sessions and harnesses", run: () => { refreshSessions(); loadHarnesses(true).catch(() => {}); } },
]);

// ---------- lock ----------
let idleTimer = null;
const IDLE_LOCK_MS = 30 * 60 * 1000;
let started = false;
let pcWatchStop = null;
on("lock", () => { if (pcWatchStop) { pcWatchStop(); pcWatchStop = null; } });

$("lock-form").addEventListener("submit", async (e) => {
  e.preventDefault();
  const pw = $("lock-pw").value;
  if (!pw) return;
  const btn = $("lock-btn");
  btn.disabled = true; btn.textContent = "Unlocking…"; $("lock-err").textContent = "";
  try {
    app.server = await invoke("unlock", { password: pw });
    $("lock-pw").value = "";
    enterApp();
  } catch (err) {
    $("lock-err").textContent = String(err);
    $("lock-pw").select();
  } finally { btn.disabled = false; btn.textContent = "Unlock"; }
});

function enterApp() {
  app.unlocked = true;
  $("lock").classList.add("hidden");
  $("shell").classList.remove("hidden");
  bumpIdle();
  startApp();
}

// Builds sealed with an empty password (tools/seal.py --no-password) open
// straight into the app: no lock screen, no idle lock, Lock does nothing.
let noPassword = false;
invoke("unlock", { password: "" }).then((address) => { app.server = address; noPassword = true; enterApp(); }, () => { $("lock-pw").focus(); });

async function lockNow() {
  if (!app.unlocked || noPassword) return;
  app.unlocked = false;
  closeChat();
  stopTimers();
  emit("lock");
  await invoke("lock").catch(() => {});
  [...openModals].forEach((close) => close(null));
  $("modal-root").replaceChildren();
  $("shell").classList.add("hidden");
  $("lock").classList.remove("hidden");
  $("lock-pw").focus();
}
function bumpIdle() {
  clearTimeout(idleTimer);
  if (app.unlocked && !noPassword) idleTimer = setTimeout(lockNow, IDLE_LOCK_MS);
}
["mousedown", "keydown", "wheel"].forEach((ev) => document.addEventListener(ev, bumpIdle, { passive: true }));

function startApp() {
  if (!started) {
    started = true;
    mountSidebar($("sidebar"));
    mountPanel($("panel"));
  }
  showView(app.view && views.has(app.view) ? app.view : "chats");
  refreshSessions();
  loadHarnesses().catch(() => {});
  every(5000, () => app.unlocked && refreshSessions());
  startDropPolling();
  startMissionPolling();
  if (!pcWatchStop) pcWatchStop = startPcWatch();
  emit("drop-unread", unreadCount());
}

// ---------- shortcuts ----------
document.addEventListener("keydown", (e) => {
  if (!app.unlocked) return;
  const k = e.key.toLowerCase();
  const inModal = openModals.size > 0;
  if (e.ctrlKey && !e.altKey && k === "k") { e.preventDefault(); if (!inModal) openPalette(); return; }
  if (e.ctrlKey && (k === "/" || e.code === "Slash")) { e.preventDefault(); showShortcuts(); return; }
  if (inModal) return;
  if (e.ctrlKey && !e.shiftKey && /^Digit[1-7]$/.test(e.code)) { e.preventDefault(); showView(viewByKey(Number(e.code.slice(5)))); return; }
  if (e.ctrlKey && e.shiftKey && /^Digit[1-3]$/.test(e.code)) { e.preventDefault(); showView("chats"); setTab(["changes", "preview", "terminal"][Number(e.code.slice(5)) - 1]); return; }
  if (e.ctrlKey && (k === "\\" || e.code === "Backslash")) { e.preventDefault(); if (app.view !== "chats") showView("chats"); emit("toggle-panel"); return; }
  if (e.ctrlKey && !e.shiftKey && !e.altKey && k === "b") { e.preventDefault(); toggleNav(); return; }
  if (e.ctrlKey && k === "n") { e.preventDefault(); newSession(); return; }
  if (e.ctrlKey && k === "l") { e.preventDefault(); lockNow(); return; }
  if (e.ctrlKey && k === "f" && app.view === "chats") { e.preventDefault(); focusSearch(); return; }
  if (e.ctrlKey && k === "m" && currentChat()) { e.preventDefault(); chooseModel(); return; }
  if (e.ctrlKey && k === "." && currentChat()) { e.preventDefault(); interrupt(); return; }
  if (e.altKey && (e.key === "ArrowUp" || e.key === "ArrowDown")) { e.preventDefault(); showView("chats"); stepSession(e.key === "ArrowUp" ? -1 : 1); return; }
  if (e.key === "Escape" && app.view === "chats" && currentChat() && document.activeElement && document.activeElement.tagName !== "TEXTAREA") focusComposer();
});

// ---------- drag and drop ----------
let dragDepth = 0;
T.webview.getCurrentWebview().onDragDropEvent((e) => {
  const p = e.payload;
  if (!app.unlocked) return;
  if (p.type === "enter" || p.type === "over") {
    // "over" fires continuously; build the hint once per drag.
    if (!document.body.classList.contains("dragging")) {
      const target = app.view === "drop" ? ["Drop to send to your phone", "Files and folders land in the Drop thread"]
        : app.view === "files" ? ["Drop to upload here", tilde(currentFolder())]
        : app.view === "pc" ? [pcDropHint(), ""]
        : app.view === "chats" && currentChat() ? ["Drop to attach", "Files go with your next message"]
        : app.view === "mission" && notebookDropTarget() ? ["Drop to add as a source", notebookDropTarget().name] : null;
      if (target) {
        $("drag-hint").replaceChildren(h("div", { class: "dh-card" }, h("span", { class: "dh-ic" }, icon("arrowup")), h("b", {}, target[0]), target[1] ? h("span", { class: "dh-sub" }, target[1]) : null));
        document.body.classList.add("dragging");
      }
    }
    dragDepth = 1;
    return;
  }
  document.body.classList.remove("dragging");
  dragDepth = 0;
  if (p.type !== "drop" || !p.paths || !p.paths.length) return;
  if (app.view === "drop") sendFiles(p.paths);
  else if (app.view === "files") uploadToFolder(p.paths);
  else if (app.view === "pc") pcDrop(p.paths);
  else if (app.view === "chats" && currentChat()) attachPaths(p.paths);
  else if (app.view === "mission" && notebookDropTarget()) notebookDrop(p.paths);
  else toast("Open a session, a notebook, Files, PC or Drop to drop files", "bad");
});

// ---------- paste ----------
// Files or a screenshot on the clipboard: Ctrl+V sends them to Drop, uploads
// them into the Files folder, or attaches them in a chat. Text pastes as usual.
document.addEventListener("paste", (e) => {
  if (!app.unlocked || openModals.size) return;
  const to = app.view === "drop" ? sendBlobs : app.view === "files" ? uploadBlobs : app.view === "chats" && currentChat() ? attachFiles : null;
  if (!to) return;
  const files = pastedFiles(e);
  if (!files.length) return;
  e.preventDefault();
  to(files);
});

$("lock-pw").focus();
