// Chat list: grouped by last activity (Today, Yesterday, ...) or by project
// folder, filtered by category and search, auto-titles crossfading in; plus
// the composer-first "New session" flow.
import { api, h, icon, when, whenLong, dayBucket, tilde, hstyle, enc, toast, fail, modal, on, emit, settings, $, provideCommands, U, isPcSession, isWinPath, contextMenu, copyText, put } from "./core.js";
import { store, loadHarnesses, harnessOf, refreshSessions, sessionStatus, STATUS_LABEL } from "./sessions.js";
import { openChat, currentChat, modelPicker, rename, removeChat, catColor, chooseCategory } from "./chat.js";

let ui = null;
let query = "";
let focusIdx = -1;

export function mountSidebar(el) {
  const q = h("input", { type: "search", class: "sb-search", placeholder: "Search chats, projects", spellcheck: "false" });
  ui = { el, q, list: h("div", { class: "sb-list", role: "tree" }), cats: h("div", { class: "sb-cats", role: "toolbar", "aria-label": "Filter by category" }), mode: h("div", { class: "sb-mode seg", role: "group", "aria-label": "Group chats by" }) };
  el.append(
    h("div", { class: "sb-head" },
      h("div", { class: "sb-brand" }, h("img", { src: "helm-mark.svg", alt: "" }), h("span", {}, "Chats")),
      ui.mode,
      h("button", { class: "btn primary small sb-new", title: "New session (Ctrl+N)", onclick: () => newSession() }, icon("plus"), "New")),
    h("div", { class: "sb-tools" }, icon("search", "sb-q-ico"), q),
    ui.cats,
    ui.list,
    h("div", { class: "sb-resize", title: "Drag to resize" }));
  q.addEventListener("input", () => { query = q.value.trim().toLowerCase(); focusIdx = -1; render(); });
  q.addEventListener("keydown", onSearchKey);
  resizer(el.querySelector(".sb-resize"), el, "sidebarWidth", 200, 460, "--sb-w", +1);
  on("sessions", render);
  on("chat-open", render);
  on("chat-close", render);
  on("new-session", () => newSession());
  // The day buckets roll over at midnight even when nothing else changes.
  setInterval(() => render(), 60000);
  render();
}
export const focusSearch = () => { if (ui) { window.helmShowView("chats"); ui.q.focus(); ui.q.select(); } };

/** Drag-resize helper shared with the side panel. dir +1 grows rightwards. */
export function resizer(handle, el, key, min, max, cssVar, dir) {
  document.documentElement.style.setProperty(cssVar, `${settings.get(key)}px`);
  handle.addEventListener("pointerdown", (e) => {
    e.preventDefault();
    handle.setPointerCapture(e.pointerId);
    const x0 = e.clientX, w0 = el.getBoundingClientRect().width;
    document.body.classList.add("resizing");
    const move = (m) => {
      const w = Math.round(Math.max(min, Math.min(max, w0 + dir * (m.clientX - x0))));
      document.documentElement.style.setProperty(cssVar, `${w}px`);
    };
    const up = () => {
      handle.removeEventListener("pointermove", move);
      document.body.classList.remove("resizing");
      settings.set(key, Math.round(el.getBoundingClientRect().width));
    };
    handle.addEventListener("pointermove", move);
    handle.addEventListener("pointerup", up, { once: true });
  });
  handle.addEventListener("dblclick", () => { settings.set(key, key === "sidebarWidth" ? 280 : 440); document.documentElement.style.setProperty(cssVar, `${settings.get(key)}px`); });
}

const base = (p) => (p || "").replace(/[\\/]+$/, "").split(/[\\/]/).pop() || p || "";
function matches(s) {
  const cat = settings.get("chatCat") || "";
  if (cat && (s.category || "General") !== cat) return false;
  if (!query) return true;
  const hay = `${s.title || ""} ${s.id} ${s.cwd || ""} ${s.category || ""} ${s.harness} ${s.model || ""}`.toLowerCase();
  return query.split(/\s+/).every((t) => hay.includes(t));
}
const sorted = () => [...store.sessions].sort((a, b) => (b.updated || 0) - (a.updated || 0));
/** [[key, label, sessions]] by folder (project mode) or by last activity (date mode). */
function groups(mode) {
  const by = new Map();
  const now = new Date();
  for (const s of sorted()) {
    if (!matches(s)) continue;
    let k, label;
    if (mode === "project") { k = s.cwd || "(no folder)"; label = k; }
    else ({ key: k, label } = dayBucket(s.updated || s.created, now));
    if (!by.has(k)) by.set(k, [k, label, []]);
    by.get(k)[2].push(s);
  }
  return [...by.values()];
}

let lastSig = "";
const titles = new Map(); // id -> last title shown, to crossfade auto-titles in
function render() {
  if (!ui) return;
  const openId = currentChat() && currentChat().id;
  const mode = settings.get("sbGroup") === "project" ? "project" : "date";
  const cat = settings.get("chatCat") || "";
  // The list is polled every few seconds; skip the DOM work (and keep hover) when nothing changed.
  const sig = JSON.stringify([openId, query, cat, mode, settings.get("collapsed"), dayBucket(Date.now() / 1000).key, new Date().getDate(),
    store.connected, store.sessions.map((s) => [s.id, s.title, s.state, s.updated, s.category, s.cwd, s.harness, s.model, sessionStatus(s, openId)])]);
  if (sig === lastSig) return;
  lastSig = sig;
  renderMode(mode);
  renderCats(cat);
  const collapsed = new Set(settings.get("collapsed") || []);
  const gs = groups(mode);
  if (!store.sessions.length) {
    ui.list.replaceChildren(h("div", { class: "sb-empty muted small" }, store.connected === false ? "Can't reach helmd." : "No sessions yet."));
    return;
  }
  if (!gs.length) {
    ui.list.replaceChildren(h("div", { class: "sb-empty muted small" }, query ? `Nothing matches "${query}"` : `No chats in ${cat}`,
      cat ? h("button", { class: "linkbtn small", onclick: () => settings.set("chatCat", "") || render() }, "Show all") : null));
    return;
  }
  const now = new Date();
  ui.list.replaceChildren(...gs.map(([key, label, list]) => {
    const shut = !query && mode === "project" && collapsed.has(key);
    const live = list.filter((s) => s.state === "running").length;
    const unread = list.filter((s) => sessionStatus(s, openId) === "done").length;
    if (mode === "date") {
      return h("div", { class: "sb-group by-date", role: "group", "aria-label": label },
        h("div", { class: "sb-dhead" }, h("span", {}, label), live ? h("span", { class: "sb-gbadge run", title: `${live} running` }, live) : null, h("span", { class: "sb-gcount num" }, list.length)),
        h("div", { class: "sb-items" }, list.map((s) => row(s, openId, mode, now))));
    }
    const name = key.split(/[\\/]/).filter(Boolean).pop() || key;
    return h("div", { class: `sb-group ${shut ? "shut" : ""}`, role: "group" },
      h("button", { class: "sb-ghead", title: key, "aria-expanded": shut ? "false" : "true", onclick: () => toggleGroup(key) },
        icon("chevron", "sb-chev"), icon("folder", "sb-fold"),
        h("span", { class: "sb-gname" }, name),
        h("span", { class: "sb-gpath mono" }, tilde(key.replace(/\/[^/]+\/?$/, "")) || ""),
        live ? h("span", { class: "sb-gbadge run", title: `${live} running` }, live) : null,
        unread ? h("span", { class: "sb-gbadge done", title: `${unread} unread` }, unread) : null,
        h("span", { class: "sb-gcount num" }, list.length),
        h("span", { class: "sb-gadd", title: `New session in ${tilde(key)}`, onclick: (e) => { e.stopPropagation(); newSession({ cwd: key }); } }, icon("plus"))),
      shut ? null : h("div", { class: "sb-items" }, list.map((s) => row(s, openId, mode, now))));
  }));
  highlightFocus();
}
function renderMode(mode) {
  if (ui.mode.dataset.v === mode) return;
  ui.mode.dataset.v = mode;
  ui.mode.replaceChildren(...[["date", "clock", "By date"], ["project", "folder", "By project"]].map(([v, ic, t]) =>
    h("button", { class: `seg-b ${v === mode ? "on" : ""}`, title: t, "aria-pressed": v === mode ? "true" : "false", onclick: () => { settings.set("sbGroup", v); render(); } }, icon(ic))));
}
function renderCats(cat) {
  const counts = new Map();
  for (const s of store.sessions) { const k = s.category || "General"; counts.set(k, (counts.get(k) || 0) + 1); }
  if (cat && !counts.has(cat)) counts.set(cat, 0);
  const order = (k) => (k === "General" ? 1e3 : catRank(k));
  const cats = [...counts.keys()].sort((a, b) => order(a) - order(b) || a.localeCompare(b));
  const pick = (v) => { settings.set("chatCat", v); focusIdx = -1; render(); };
  ui.cats.classList.toggle("hidden", cats.length < 2);
  ui.cats.replaceChildren(
    h("button", { class: `sb-cat ${cat ? "" : "on"}`, onclick: () => pick("") }, "All", h("span", { class: "num" }, store.sessions.length)),
    ...cats.map((k) => h("button", { class: `sb-cat ${k === cat ? "on" : ""}`, style: { "--cc": catColor(k) }, title: k, onclick: () => pick(k === cat ? "" : k) },
      h("i"), shortCat(k), h("span", { class: "num" }, counts.get(k)))));
}
const CAT_SHORT = { "Research & science": "Research", "Ventures & products": "Ventures", "Opportunities & career": "Career", "AI agents & infrastructure": "AI & infra", "Finance & trading": "Finance", "Apps & media": "Apps", "Writing & knowledge": "Writing" };
const shortCat = (k) => CAT_SHORT[k] || k;
const catRank = (k) => { const i = Object.keys(CAT_SHORT).indexOf(k); return i < 0 ? 500 : i; };

function row(s, openId, mode, now) {
  const st = sessionStatus(s, openId);
  const [color, hname] = hstyle(s.harness);
  const title = s.title || s.id;
  const prev = titles.get(s.id);
  titles.set(s.id, title);
  const project = base(s.cwd);
  return h("div", {
    class: `sb-row ${s.id === openId ? "active" : ""} st-${st}`, role: "treeitem", tabindex: "-1", "data-id": s.id,
    title: `${title}\n${hname}${s.model ? ` · ${s.model}` : ""} · ${STATUS_LABEL[st]}\n${s.category ? `${s.category} · ` : ""}${tilde(s.cwd)}\nCreated ${whenLong(s.created)}\nLast activity ${whenLong(s.updated)}`,
    onclick: () => openChat(s),
    oncontextmenu: (e) => contextMenu(e, [
      { label: "Open", icon: "chat", run: () => openChat(s) },
      { label: "Rename…", icon: "pencil", run: () => rename(s) },
      { label: "Set category…", icon: "tag", run: () => chooseCategory(e, s) },
      { label: "New session in this folder", icon: "plus", disabled: !s.cwd, run: () => newSession({ cwd: s.cwd }) },
      "-",
      { label: "Copy session ID", icon: "copy", run: () => copyText(s.id, "Session ID copied") },
      s.cwd ? { label: "Copy folder path", icon: "copy", run: () => copyText(s.cwd, "Path copied") } : null,
      "-",
      { label: "Stop or delete…", icon: "trash", danger: true, run: () => removeChat(s) },
    ]),
  },
    h("span", { class: `sdot ${st}`, title: STATUS_LABEL[st] }),
    h("div", { class: "sb-rtext" },
      h("div", { class: "sb-rtop" },
        h("span", { class: `sb-rtitle${prev != null && prev !== title ? " retitle" : ""}` }, title),
        s.state === "running" ? h("span", { class: "sb-live", title: "Running" }, h("i"), h("i"), h("i")) : null,
        h("span", { class: "sb-rtime num", title: `Last activity ${whenLong(s.updated)}` }, when(s.updated, now))),
      h("div", { class: "sb-rmeta" },
        s.category ? h("span", { class: "sb-rcat", style: { "--cc": catColor(s.category) }, title: s.category }, h("i"), shortCat(s.category)) : null,
        mode === "date" && project ? h("span", { class: "sb-rproj", title: tilde(s.cwd) }, project) : null,
        h("span", { class: "hx-mini", style: { "--hx": color } }, hname),
        isPcSession(s) ? h("span", { class: "pc-badge", title: "Runs on the Windows PC" }, "PC") : null)));
}
function toggleGroup(cwd) {
  const c = new Set(settings.get("collapsed") || []);
  if (c.has(cwd)) c.delete(cwd); else c.add(cwd);
  settings.set("collapsed", [...c]);
  render();
}

// Up/Down from the search box walks visible rows; Enter opens.
function visibleRows() { return [...ui.list.querySelectorAll(".sb-row")]; }
function highlightFocus() {
  visibleRows().forEach((r, i) => r.classList.toggle("kfocus", i === focusIdx));
}
function onSearchKey(e) {
  const rows = visibleRows();
  if (e.key === "ArrowDown" || e.key === "ArrowUp") {
    e.preventDefault();
    if (!rows.length) return;
    focusIdx = (focusIdx + (e.key === "ArrowDown" ? 1 : -1) + rows.length) % rows.length;
    highlightFocus();
    rows[focusIdx].scrollIntoView({ block: "nearest" });
  } else if (e.key === "Enter") {
    const r = rows[focusIdx >= 0 ? focusIdx : 0];
    const s = r && store.sessions.find((x) => x.id === r.dataset.id);
    if (s) { openChat(s); ui.q.blur(); }
  } else if (e.key === "Escape") {
    ui.q.value = ""; query = ""; focusIdx = -1; render(); ui.q.blur();
  }
}
/** Alt+Up / Alt+Down: previous / next session in sidebar order. */
export function stepSession(d) {
  const rows = visibleRows();
  if (!rows.length) return;
  const cur = currentChat();
  let i = rows.findIndex((r) => cur && r.dataset.id === cur.id);
  i = i < 0 ? 0 : (i + d + rows.length) % rows.length;
  const s = store.sessions.find((x) => x.id === rows[i].dataset.id);
  if (s) { openChat(s); rows[i].scrollIntoView({ block: "nearest" }); }
}

// ---------- new session (composer-first) ----------
function addRecent(cwd) {
  const r = [cwd, ...(settings.get("recents") || []).filter((x) => x !== cwd)].slice(0, 8);
  settings.set("recents", r);
}
function recentFolders(host = null) {
  const seen = new Set(), out = [];
  for (const p of [...(settings.get("recents") || []), ...store.sessions.map((s) => s.cwd)]) {
    if (host && (host === "pc") !== isWinPath(p)) continue;
    if (p && !seen.has(p)) { seen.add(p); out.push(p); }
    if (out.length >= 8) break;
  }
  return out;
}

export async function newSession(pre = {}) {
  let hxs;
  const hxP = loadHarnesses().catch((e) => { fail(e); return []; });
  const cur = currentChat();
  const st = {
    cwd: pre.cwd || (cur && cur.session.cwd) || recentFolders("box")[0] || "/root/projects",
    harness: pre.harness || settings.get("lastHarness") || "claude",
    profile: "", model: "", permission: settings.get("lastPermission") || "bypass",
    host: "box", boxCwd: null, pcCwd: null,
  };
  // Harnesses carry host "box" | "pc"; the folder follows the host.
  const hostOf = (id) => ((harnessOf(id) || {}).host === "pc" ? "pc" : "box");
  if (isWinPath(st.cwd)) st.pcCwd = st.cwd; else st.boxCwd = st.cwd;
  const folder = h("input", { class: "mono ns-folder", value: st.cwd, spellcheck: "false" });
  const dirs = h("ul", { class: "dirs ns-dirs" });
  const recents = h("div", { class: "ns-recents" });
  const hxRow = h("div", { class: "ns-harnesses" }, h("span", { class: "muted small" }, h("span", { class: "spinner" }), " Loading harnesses…"));
  const hxNote = h("div", { class: "ns-hxnote small muted hidden" });
  const hostLine = h("span", { class: "small muted ns-host hidden" });
  const profRow = h("div", { class: "ns-profile hidden" });
  const modelBox = h("div", { class: "ns-model" });
  const perm = h("select", {}, ["bypass", "acceptEdits", "default", "plan"].map((p) => h("option", { value: p, selected: p === st.permission }, p)));
  const msg = h("textarea", { class: "ns-msg", rows: 4, placeholder: "What should it do? (optional: leave empty to start idle)" });

  let dirTimer, browseGen = 0;
  const browse = async (path) => {
    const gen = ++browseGen;
    const pc = isWinPath(path);
    // PC listings go over the reverse tunnel and take a few seconds.
    if (pc) dirs.replaceChildren(h("li", { class: "muted small dir-none" }, h("span", { class: "spinner" }), " Listing the PC folder…"));
    try {
      const r = await api("GET", `/dirs?path=${enc(path)}`, null, pc ? 45 : null);
      if (gen !== browseGen) return; // a newer browse (or host switch) won
      st.cwd = r.path;
      if (pc) st.pcCwd = r.path; else st.boxCwd = r.path;
      if (document.activeElement !== folder) folder.value = r.path;
      const up = pc ? r.parent : r.path.replace(/\/[^/]+\/?$/, "") || "/";
      const join = (name) => `${r.path.replace(/[\\/]$/, "")}/${name}`;
      put(dirs, 
        up && r.path !== "/" ? h("li", { class: "dir up", onclick: () => { folder.value = up; browse(up); } }, "‥ up") : null,
        ...r.entries.filter((e) => e.is_dir && !e.hidden && !e.name.startsWith(".")).slice(0, 200)
          .map((e) => h("li", { class: "dir", onclick: () => { const p = join(e.name); folder.value = p; browse(p); } }, `${e.name}/`)));
      if (!dirs.children.length) dirs.append(h("li", { class: "muted small dir-none" }, "No subfolders"));
    } catch (e) {
      if (gen !== browseGen) return;
      const offline = pc && /HTTP 503/.test(String(e));
      dirs.replaceChildren(h("li", { class: "err small dir-none" }, offline ? "The PC is offline (helmd can't reach it). Start the tunnel on the PC and try again." : String(e)));
    }
  };
  const setFolder = (p) => { folder.value = p; st.cwd = p; browse(p); };
  folder.addEventListener("input", () => { clearTimeout(dirTimer); dirTimer = setTimeout(() => browse(folder.value.trim() || (st.host === "pc" ? "C:/" : "/")), st.host === "pc" ? 600 : 250); });
  const renderRecents = () => recents.replaceChildren(...recentFolders(st.host).map((p) => h("button", { class: "chip ns-recent", title: p, onclick: () => setFolder(p) }, icon("clock"), tilde(p))));
  // Switching between a box and a PC harness swaps the folder; each side
  // remembers where it was so switching back restores it.
  const syncHost = (initial = false) => {
    const host = hostOf(st.harness);
    const changed = host !== st.host;
    st.host = host;
    hostLine.classList.toggle("hidden", host !== "pc");
    hostLine.textContent = host === "pc" ? "Folder on the Windows PC" : "";
    folder.placeholder = host === "pc" ? "C:/Users/…" : "/root/…";
    renderRecents();
    if (host === "pc" && !isWinPath(folder.value.trim())) {
      setFolder(st.pcCwd || (harnessOf(st.harness) || {}).default_cwd || "C:/Users");
    } else if (host === "box" && isWinPath(folder.value.trim())) {
      setFolder(st.boxCwd || recentFolders("box")[0] || "/root/projects");
    } else if (initial || changed) browse(folder.value.trim());
  };

  const renderModel = () => {
    const hx = harnessOf(st.harness);
    if (!hx || !(hx.models && hx.models.length)) { modelBox.replaceChildren(h("p", { class: "small muted" }, hx ? `${hx.name} picks its own model.` : "")); st.model = ""; return; }
    if (!hx.models.includes(st.model)) st.model = "";
    modelBox.replaceChildren(modelPicker(hx, st.model, (id) => { st.model = id; }).el);
  };
  const renderProfiles = () => {
    const hx = harnessOf(st.harness);
    const profs = (hx && hx.supports_profiles && hx.profiles) || [];
    profRow.classList.toggle("hidden", !profs.length);
    if (!profs.includes(st.profile)) st.profile = "";
    profRow.replaceChildren(h("span", { class: "ns-label" }, "Profile"),
      h("div", { class: "seg" }, ["", ...profs].map((p) => h("button", { class: `seg-b ${p === st.profile ? "on" : ""}`, onclick: () => { st.profile = p; renderProfiles(); } }, p || "default"))));
  };
  const renderHarnesses = () => {
    hxRow.replaceChildren(...(hxs || []).map((x) => {
      const [color] = hstyle(x.id);
      return h("button", {
        class: `hx-card ${x.id === st.harness ? "on" : ""}`, style: { "--hx": color }, disabled: !x.available,
        title: x.available ? x.name : x.note ? `${x.name}: ${x.note}` : `${x.name} is not installed`,
        onclick: () => { st.harness = x.id; renderHarnesses(); renderProfiles(); renderModel(); syncHost(); },
      }, h("i", { class: "hx-dot" }), h("span", {}, x.name), x.host === "pc" ? h("small", { class: "pc-badge" }, "PC") : null,
      U.LONG_LIVED.includes(x.id) || x.host === "pc" ? null : h("small", { class: "muted" }, "per turn"));
    }));
    // Unavailable harnesses with a reason (the PC one says why: offline, no claude, ...).
    const notes = (hxs || []).filter((x) => !x.available && x.note);
    hxNote.classList.toggle("hidden", !notes.length);
    hxNote.replaceChildren(...notes.map((x) => h("div", {}, icon("warn"), ` ${x.name}: ${x.note}`)));
  };
  hxP.then((r) => {
    hxs = r || [];
    const wanted = harnessOf(st.harness);
    if (!wanted || !wanted.available) {
      if (pre.harness && wanted && wanted.note) toast(`${wanted.name}: ${wanted.note}`, "bad");
      st.harness = (hxs.find((x) => x.available) || hxs[0] || {}).id || "claude";
    }
    renderHarnesses(); renderProfiles(); renderModel(); syncHost(true);
  });
  renderRecents();

  const start = async () => {
    const cwd = folder.value.trim();
    if (hostOf(st.harness) === "pc") {
      if (!isWinPath(cwd)) { toast("PC folder must be a Windows path like C:/Users/…", "bad"); return undefined; }
    } else if (!cwd.startsWith("/")) { toast("Folder must be an absolute path", "bad"); return undefined; }
    const body = { harness: st.harness, cwd, permission: perm.value };
    if (st.profile) body.profile = st.profile;
    if (st.model) body.model = st.model;
    if (msg.value.trim()) body.text = msg.value.trim();
    try {
      const s = await api("POST", "/sessions", body, hostOf(st.harness) === "pc" ? 150 : 90);
      addRecent(cwd);
      settings.set("lastHarness", st.harness);
      settings.set("lastPermission", perm.value);
      return s;
    } catch (e) { fail(e); return undefined; }
  };
  msg.addEventListener("keydown", (e) => { if (e.key === "Enter" && (e.ctrlKey || e.metaKey)) { e.preventDefault(); e.target.closest(".modal").querySelector(".modal-foot .primary").click(); } });
  const s = await modal("New session", h("div", { class: "form ns" },
    h("div", { class: "field" }, h("span", { class: "ns-label" }, "Folder", " ", hostLine), folder, recents, dirs),
    h("div", { class: "field" }, h("span", { class: "ns-label" }, "Harness"), hxRow, hxNote),
    profRow,
    h("div", { class: "field" }, h("span", { class: "ns-label" }, "Model"), modelBox),
    h("div", { class: "field ns-perm" }, h("span", { class: "ns-label" }, "Permissions"), perm),
    h("div", { class: "field" }, h("span", { class: "ns-label" }, "First message"), msg, h("span", { class: "small muted" }, "Ctrl+Enter starts the session"))),
    [{ label: "Cancel", result: null }, { label: "Start session", kind: "primary", value: start }], { wide: true });
  if (s && s.id) {
    await refreshSessions();
    openChat(store.sessions.find((x) => x.id === s.id) || s);
  }
}

provideCommands(() => [
  { group: "Sessions", title: "New session…", hint: "Ctrl+N", run: () => newSession() },
  { group: "Sessions", title: "Search sessions", hint: "Ctrl+F", run: focusSearch },
  ...store.sessions.slice(0, 200).map((s) => ({
    group: "Open session", title: s.title || s.id, hint: `${hstyle(s.harness)[1]} · ${tilde(s.cwd)}`, keywords: `${s.id} ${s.cwd} ${s.harness}`,
    dot: sessionStatus(s, currentChat() && currentChat().id), run: () => openChat(s),
  })),
]);
