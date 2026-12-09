// Helm for Windows 2.0: the Files view. Browse the box filesystem, upload
// files and whole folders (dialog or drag-drop), download (folders as .zip),
// send to the Windows PC (2.1), rename, delete to the box trash, and
// keyboard navigation.

import {
  T, invoke, U, api, enc, h, icon, ago, bytes, cid, tilde, app, settings,
  toast, fail, ask, confirmBox, runTransfer, isCancel, fileKind, KIND_ICON,
  registerView, provideCommands, contextMenu, copyText, uploadBytes, put,
} from "./core.js";

let ui = null;
let cwd = settings.get("filesPath") || "/root";
let pending = null; // openFolder() before mount
let entries = [];
let sel = -1;
let listGen = 0;
let lastListed = null;
// 2.2 sortable columns: sort the entries array itself (keyboard selection is
// index based), folders always first. null = the server's order.
let sortBy = null; // { k: "name" | "size" | "mtime", dir: 1 | -1 }
const SORT_DEFAULT_DIR = { name: 1, size: -1, mtime: -1 };
function sortEntries() {
  if (!sortBy) return;
  const { k, dir } = sortBy;
  const val = (e) => (k === "name" ? e.name : k === "size" ? (e.is_dir ? -1 : e.size || 0) : e.mtime || 0);
  entries.sort((a, b) => (b.is_dir - a.is_dir) || (k === "name" ? a.name.localeCompare(b.name, undefined, { numeric: true, sensitivity: "base" }) : val(a) - val(b)) * dir);
}
function sortTh(label, k, cls = "") {
  const th = h("th", { class: `th-sortable ${cls}`, tabindex: "0", "data-k": k, "aria-sort": "none" }, label, h("span", { class: "th-sort", "aria-hidden": "true" }, icon("sortdown")));
  const go = () => {
    sortBy = !sortBy || sortBy.k !== k ? { k, dir: SORT_DEFAULT_DIR[k] } : sortBy.dir === SORT_DEFAULT_DIR[k] ? { k, dir: -sortBy.dir } : null;
    const keep = entries[sel];
    if (!sortBy) entries.sort((a, b) => (b.is_dir - a.is_dir) || a.name.localeCompare(b.name, undefined, { numeric: true, sensitivity: "base" }));
    else sortEntries(); sel = keep ? entries.indexOf(keep) : -1; render(); paintSort();
  };
  th.addEventListener("click", go);
  th.addEventListener("keydown", (e) => { if (e.key === "Enter" || e.key === " ") { e.preventDefault(); go(); } });
  return th;
}
function paintSort() {
  ui.table.querySelectorAll("th[data-k]").forEach((th) => {
    const on = sortBy && sortBy.k === th.dataset.k;
    th.setAttribute("aria-sort", on ? (sortBy.dir > 0 ? "ascending" : "descending") : "none");
    th.classList.toggle("sorted", !!on);
    th.querySelector(".th-sort").replaceChildren(icon(on && sortBy.dir > 0 ? "sortup" : "sortdown"));
  });
}

const join = (dir, name) => `${dir.replace(/\/$/, "")}/${name}`;
const parentOf = (p) => p.replace(/\/[^/]+\/?$/, "") || "/";
const nameOf = (p) => p.replace(/[\\/]+$/, "").split(/[\\/]/).pop();

function mount(el) {
  const path = h("input", { class: "mono fx-path", spellcheck: "false", "aria-label": "Folder path" });
  path.addEventListener("keydown", (e) => { if (e.key === "Enter") { e.preventDefault(); list(path.value.trim() || "/"); } });
  const tools = h("div", { class: "fx-tools" },
    h("button", { class: "icon-btn", title: "Up one folder (Backspace)", "aria-label": "Up one folder", onclick: () => list(parentOf(cwd)) }, icon("arrowup")),
    path,
    h("button", { class: "icon-btn", title: "Refresh", "aria-label": "Refresh", onclick: () => list(cwd) }, icon("refresh")),
    h("button", { class: "btn ghost small", onclick: mkdir }, icon("plus"), "New folder"),
    h("button", { class: "btn ghost small", onclick: pickFolder }, icon("folder"), "Upload folder"),
    h("button", { class: "btn primary small", title: "Upload files here (or drop or paste them)", onclick: pickFiles }, icon("arrowup"), "Upload files"));
  const crumbs = h("nav", { class: "fx-crumbs", "aria-label": "Path" });
  const jobs = h("div", { class: "fx-jobs" });
  const tbody = h("tbody");
  const table = h("table", { class: "fx-table", tabindex: "0", "aria-label": "Files" },
    h("thead", {}, h("tr", {}, sortTh("Name", "name"), sortTh("Size", "size", "r"), sortTh("Modified", "mtime", "r"), h("th", { class: "r fx-acth" }, h("span", { class: "hidden" }, "Actions")))),
    tbody);
  table.addEventListener("keydown", onKey);
  const status = h("div", { class: "fx-status small muted" });
  const wrap = h("div", { class: "fx-wrap" }, table);
  el.classList.add("fx-view");
  el.replaceChildren(
    h("header", { class: "view-head fx-head" }, h("h2", {}, "Files"), tools),
    crumbs, jobs, wrap, status);
  ui = { el, path, crumbs, jobs, tbody, table, status, wrap };
  // Drag-drop (hint and upload) and paste are routed by main.js.
  skeleton();
}
function skeleton() {
  ui.tbody.replaceChildren(...[62, 44, 70, 38, 56, 48, 66].map((w) => h("tr", { class: "fx-skel", "aria-hidden": "true" },
    h("td", {}, h("div", { class: "fx-name" }, h("span", { class: "skel-box" }), h("span", { class: "skel-line", style: { width: `${w}%` } }))),
    h("td", { class: "r" }, h("span", { class: "skel-line sm", style: { width: "44px" } })),
    h("td", { class: "r" }, h("span", { class: "skel-line sm", style: { width: "56px" } })),
    h("td", {}))));
}

// ---------- listing ----------
function renderCrumbs(p) {
  const parts = p.split("/").filter(Boolean);
  const kids = [h("button", { class: "fx-crumb", onclick: () => list("/") }, "/")];
  parts.forEach((part, i) => {
    const to = `/${parts.slice(0, i + 1).join("/")}`;
    if (i) kids.push(h("span", { class: "fx-sep" }, "/"));
    kids.push(h("button", { class: `fx-crumb${i === parts.length - 1 ? " last" : ""}`, onclick: () => list(to) }, part));
  });
  ui.crumbs.replaceChildren(...kids);
}

async function list(p, keepSel = false) {
  if (!ui) { pending = p; return; }
  const gen = ++listGen;
  ui.status.replaceChildren(h("span", { class: "spinner" }), " Loading…");
  // A slow folder dims the old listing instead of leaving it looking current.
  const dim = setTimeout(() => gen === listGen && ui.wrap.classList.add("loading"), 180);
  try {
    const r = await api("GET", `/box/fs/list?path=${enc(p)}`).finally(() => { clearTimeout(dim); if (gen === listGen) ui.wrap.classList.remove("loading"); });
    if (gen !== listGen) return; // a newer navigation won
    const prevName = keepSel && entries[sel] ? entries[sel].name : null;
    const changedDir = r.path !== cwd;
    cwd = r.path;
    lastListed = r.path;
    settings.set("filesPath", cwd);
    ui.path.value = cwd;
    renderCrumbs(cwd);
    entries = [...(r.entries || [])].sort((a, b) => (b.is_dir - a.is_dir) || a.name.localeCompare(b.name, undefined, { numeric: true, sensitivity: "base" }));
    sortEntries();
    sel = prevName ? entries.findIndex((e) => e.name === prevName) : -1;
    if (changedDir) ui.wrap.scrollTop = 0;
    render();
    const dirs = entries.filter((e) => e.is_dir).length;
    ui.status.textContent = `${tilde(cwd)} · ${dirs} folder${dirs === 1 ? "" : "s"}, ${entries.length - dirs} file${entries.length - dirs === 1 ? "" : "s"}`;
  } catch (e) {
    if (gen !== listGen) return;
    ui.status.replaceChildren(h("span", { class: "err" }, String(e && e.message ? e.message : e)));
    if (lastListed === null) {
      ui.path.value = p; renderCrumbs(p);
      ui.tbody.replaceChildren(h("tr", { class: "fx-empty" }, h("td", { colspan: 4 }, h("div", { class: "empty-block" },
        h("span", { class: "empty-ic bad" }, icon("warn")), h("b", {}, "Couldn't open this folder"), h("p", { class: "muted small" }, String(e && e.message ? e.message : e)),
        h("div", { class: "empty-acts" }, h("button", { class: "btn", onclick: () => list(p) }, icon("refresh"), "Try again"), h("button", { class: "btn ghost", onclick: () => list("/root") }, "Go to home folder"))))));
    }
    fail(e);
  }
}

function render() {
  if (!entries.length) {
    ui.tbody.replaceChildren(h("tr", { class: "fx-empty" }, h("td", { colspan: 4 }, h("div", { class: "empty-block" },
      h("span", { class: "empty-ic" }, icon("folder")), h("b", {}, "This folder is empty"),
      h("p", { class: "muted small" }, "Drop files or folders here, paste with Ctrl+V, or pick them."),
      h("div", { class: "empty-acts" }, h("button", { class: "btn primary", onclick: pickFiles }, icon("arrowup"), "Upload files"), h("button", { class: "btn", onclick: pickFolder }, icon("folder"), "Upload folder"))))));
    return;
  }
  ui.tbody.replaceChildren(...entries.map((e, i) => {
    const kind = fileKind(e.name, e.is_dir);
    return h("tr", {
      class: `${e.is_dir ? "dir" : ""}${i === sel ? " sel" : ""}`,
      title: e.is_dir ? "" : "Double-click to download",
      onclick: () => { select(i); if (e.is_dir) list(join(cwd, e.name)); },
      ondblclick: () => !e.is_dir && download(e),
      oncontextmenu: (ev) => { select(i); contextMenu(ev, menuFor(e)); },
    },
    h("td", { class: "fx-namecell" }, h("div", { class: "fx-name" }, h("span", { class: `fx-ic k-${kind}` }, icon(KIND_ICON[kind])), h("span", { class: "fx-fn" }, e.name), e.is_link ? h("span", { class: "muted small", title: "Symlink" }, " ↪") : null)),
    h("td", { class: "r small muted num" }, e.is_dir ? "—" : bytes(e.size)),
    h("td", { class: "r small muted", title: e.mtime ? new Date(e.mtime * 1000).toLocaleString() : "" }, e.mtime ? ago(e.mtime) : ""),
    h("td", { class: "r fx-acts", onclick: (ev) => ev.stopPropagation(), ondblclick: (ev) => ev.stopPropagation() },
      h("button", { class: "icon-btn", title: e.is_dir ? "Download as .zip" : "Download", onclick: () => download(e) }, icon("arrowdown")),
      h("button", { class: "icon-btn", title: "Send to PC (Downloads/Helm)", onclick: (ev) => sendToPc(e, ev.currentTarget) }, icon("send")),
      h("button", { class: "icon-btn", title: "Rename (F2)", onclick: () => rename(e) }, icon("pencil")),
      h("button", { class: "icon-btn fx-del", title: "Delete (Del)", onclick: () => del(e) }, icon("trash"))));
  }));
}

function menuFor(e) {
  const p = join(cwd, e.name);
  return [
    e.is_dir ? { label: "Open", icon: "folder", hint: "Enter", run: () => list(p) } : null,
    { label: e.is_dir ? "Download as .zip…" : "Download…", icon: "arrowdown", hint: e.is_dir ? "" : "Enter", run: () => download(e) },
    { label: "Send to PC", icon: "pc", run: () => sendToPc(e, null) },
    "-",
    { label: "Copy path", icon: "copy", run: () => copyText(p, "Path copied") },
    { label: "Rename…", icon: "pencil", hint: "F2", run: () => rename(e) },
    "-",
    { label: "Delete…", icon: "trash", danger: true, hint: "Del", run: () => del(e) },
  ];
}

function select(i) {
  sel = Math.max(-1, Math.min(entries.length - 1, i));
  ui.tbody.querySelectorAll("tr").forEach((tr, k) => tr.classList.toggle("sel", k === sel));
  const row = ui.tbody.children[sel];
  if (row) row.scrollIntoView({ block: "nearest" });
}

function onKey(e) {
  if (e.target !== ui.table) return;
  const cur = entries[sel];
  if (e.key === "ArrowDown") { e.preventDefault(); select(sel + 1); }
  else if (e.key === "ArrowUp") { e.preventDefault(); select(sel <= 0 ? 0 : sel - 1); }
  else if (e.key === "Home") { e.preventDefault(); select(0); }
  else if (e.key === "End") { e.preventDefault(); select(entries.length - 1); }
  else if (e.key === "Enter" && cur) { e.preventDefault(); if (cur.is_dir) list(join(cwd, cur.name)); else download(cur); }
  else if (e.key === "Backspace") { e.preventDefault(); list(parentOf(cwd)); }
  else if (e.key === "Delete" && cur) { e.preventDefault(); del(cur); }
  else if (e.key === "F2" && cur) { e.preventDefault(); rename(cur); }
}

// ---------- mutations ----------
async function mkdir() {
  const n = await ask("New folder", "Name");
  if (!n || !n.trim()) return;
  try { await api("POST", "/box/fs/mkdir", { path: join(cwd, n.trim()) }); list(cwd); } catch (e) { fail(e); }
}
async function rename(e) {
  const dir = cwd;
  const n = await ask("Rename", "New name", e.name);
  if (!n || !n.trim() || n === e.name) return;
  if (n.includes("/")) { toast("A name can't contain /", "bad"); return; }
  try { await api("POST", "/box/fs/move", { src: join(dir, e.name), dst: join(dir, n.trim()) }); list(dir); } catch (er) { fail(er); }
}
async function del(e) {
  const dir = cwd;
  if (!(await confirmBox(`Delete ${e.name}?`, "It moves to the box trash (~/.helm/trash) and is purged after 7 days."))) return;
  try { await api("POST", "/box/fs/delete", { path: join(dir, e.name) }); toast(`Moved ${e.name} to trash`, "good"); list(dir, true); } catch (er) { fail(er); }
  ui.table.focus();
}
async function download(e) {
  const name = e.is_dir ? `${e.name}.zip` : e.name;
  const dest = await T.dialog.save({ defaultPath: name, title: "Save as" });
  if (!dest) return;
  try { const n = await runTransfer("down", name, "download", { remotePath: join(cwd, e.name), dest }); toast(`Saved ${name} (${bytes(n)})`, "good"); }
  catch (er) { if (!isCancel(er)) fail(er); }
}

// Box -> PC: helmd copies the file or folder over the tunnel into
// C:/Users/<you>/Downloads/Helm. ~11 s fixed overhead, so show it as busy.
async function sendToPc(e, btn) {
  const src = join(cwd, e.name);
  if (btn) { btn.disabled = true; btn.replaceChildren(h("span", { class: "spinner" })); }
  toast(`Sending ${e.name} to the PC…`);
  try {
    const r = await api("POST", "/pc/send", { src }, 3600);
    toast(`On the PC: ${r.path}${r.files ? ` (${r.files} files)` : r.size != null ? ` (${bytes(r.size)})` : ""}`, "good");
  } catch (er) { fail(/HTTP 503/.test(String(er)) ? "The PC is offline, so it can't receive files right now" : er); }
  if (btn && btn.isConnected) { btn.disabled = false; btn.replaceChildren(icon("send")); }
}

// ---------- uploads ----------
async function pickFiles() {
  const picked = await T.dialog.open({ multiple: true, title: `Upload to ${cwd}` });
  if (picked) uploadToFolder(Array.isArray(picked) ? picked : [picked]);
}
async function pickFolder() {
  const picked = await T.dialog.open({ directory: true, multiple: false, title: `Upload a folder to ${cwd}` });
  if (picked) await uploadFolder(Array.isArray(picked) ? picked[0] : picked, cwd);
}

/** Upload local paths (files or folders) into the folder on screen. */
export async function uploadToFolder(paths) {
  const dir = cwd;
  for (const p of paths || []) {
    const name = nameOf(p);
    if (await uploadOne(name, dir, (tid) => invoke("upload", { endpoint: "/box/upload", localPath: p, fields: { dir }, transfer: tid })) === "folder") await uploadFolder(p, dir);
  }
}

/** Pasted files (contents, no path) into the folder on screen. */
export async function uploadBlobs(files) {
  const dir = cwd;
  for (const f of files || []) await uploadOne(f.name, dir, (tid) => uploadBytes(f, "/box/upload", { dir }, tid));
}

// One file: a tray card with Retry on failure; the listing refreshes when it lands.
async function uploadOne(name, dir, run) {
  const notFile = (e) => /: not a file$/.test(String(e));
  const again = () => uploadOne(name, dir, run);
  try {
    await runTransfer("up", name, run, null, null, { retry: again, silent: notFile });
    if (app.view === "files" && cwd === dir) list(dir, true);
    return "ok";
  } catch (e) {
    // A dropped folder: the caller uploads it recursively. Other failures
    // stay in the tray with Retry, so no toast on top.
    return notFile(e) ? "folder" : "failed";
  }
}

// Recursive folder upload runs in Rust (one /box/upload per file with rel);
// progress arrives as "folder-upload" events for the job id.
const jobs = new Map();
T.event.listen("folder-upload", (e) => {
  const p = e.payload;
  const j = jobs.get(p.job);
  if (!j) return;
  j.done = p.done;
  j.total = p.total;
  if (p.error) j.errors.push(`${p.rel}: ${p.error}`);
  renderJob(j);
});
function renderJob(j) {
  const pct = j.total ? (j.done / j.total) * 100 : 0;
  const finished = j.result || j.fatal;
  j.el.className = `fx-job${j.fatal || j.errors.length ? " bad" : finished ? " ok" : ""}`;
  put(j.el, 
    h("div", { class: "fx-job-head" },
      finished ? icon(j.fatal || j.errors.length ? "warn" : "check", "fx-job-ic") : h("span", { class: "spinner" }),
      h("span", { class: "fx-job-text" }, j.result ? U.folderSummary(j.result) : U.folderProgressText(j.name, j.done, j.total, j.errors.length)),
      finished ? h("button", { class: "btn ghost small", onclick: () => { j.el.remove(); jobs.delete(j.id); } }, "Dismiss") : null),
    finished ? null : h("div", { class: `fx-bar${j.total ? "" : " indet"}` }, h("i", { style: { width: `${pct}%` } })),
    j.fatal ? h("div", { class: "err small" }, j.fatal) : null,
    j.errors.length ? h("details", { open: !!j.result },
      h("summary", { class: "small err" }, `${j.errors.length} failed`),
      h("ul", { class: "fx-job-errs mono small" }, j.errors.map((x) => h("li", {}, x)))) : null);
}
async function uploadFolder(localDir, remoteDir) {
  const j = { id: cid(), name: nameOf(localDir), done: 0, total: 0, errors: [], result: null, fatal: null, el: h("div") };
  jobs.set(j.id, j);
  if (ui) ui.jobs.append(j.el);
  renderJob(j);
  try {
    j.result = await invoke("upload_folder", { job: j.id, localDir, remoteDir });
    // Event order vs. the returned value isn't guaranteed; the result is the record.
    j.errors = (j.result.failed || []).map((f) => `${f.rel}: ${f.error}`);
    toast(U.folderSummary(j.result), j.errors.length ? "bad" : "good");
  } catch (e) { j.fatal = String(e); fail(e); }
  renderJob(j);
  if (app.view === "files" && cwd === remoteDir) list(remoteDir, true);
}

// ---------- public ----------
/** The box folder Files is showing (or will show). */
export const currentFolder = () => cwd;
/** Navigate Files to a box folder (call after helmShowView("files")). */
export function openFolder(path) {
  if (!path) return;
  if (!ui) { pending = path; cwd = path; return; }
  list(path);
}

registerView("files", {
  mount,
  show() {
    const p = pending || cwd;
    pending = null;
    list(p, true);
    setTimeout(() => ui && document.activeElement === document.body && ui.table.focus(), 30);
  },
  hide() {},
});

provideCommands(() => [
  { group: "Files", title: "Files: upload files…", run: () => { window.helmShowView("files"); pickFiles(); } },
  { group: "Files", title: "Files: upload a folder…", run: () => { window.helmShowView("files"); pickFolder(); } },
  {
  group: "Files", title: "Files: Go to folder…",
  hint: tilde(cwd),
  run: async () => {
    const p = await ask("Go to folder", "Path on the box", cwd);
    if (!p || !p.trim()) return;
    window.helmShowView("files");
    openFolder(p.trim());
  },
}]);

