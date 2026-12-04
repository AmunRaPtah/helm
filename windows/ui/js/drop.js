// Drop: a single thread shared with the phone and `helm-send` on the box,
// shown as a list plus a detail pane (2.2).
// Send files (picker or drag onto the thread) and notes; items helm-send
// puts in arrive as from:"box". This app sends as sender "pc" (2.1); phone
// and box items are "theirs". Unread = their items newer than dropSeen.
import { api, h, icon, T, toast, fail, on, emit, settings, app, ago, bytes, enc, loop, registerView, provideCommands, runTransfer, isCancel, fileKind, KIND_ICON, imageMime, imageURL, confirmBox, modal, contextMenu, copyText } from "./core.js";

const kindIc = (name) => icon(KIND_ICON[fileKind(name, false)] || "file");
const extOf = (name) => { const m = /\.([a-z0-9]{1,5})$/i.exec(name || ""); return m ? m[1].toUpperCase() : ""; };
const WHO = { box: "Box", phone: "Phone", pc: "PC" };
const st = { items: [], lastId: 0, loaded: false, err: "", visible: false, stop: null, sel: null };
let ui = null;

export const unreadCount = () => st.items.filter((i) => i.from !== "pc" && i.id > (settings.get("dropSeen") || 0)).length;

function markRead() {
  const max = st.items.reduce((m, i) => Math.max(m, i.id), 0);
  if (max > (settings.get("dropSeen") || 0)) settings.set("dropSeen", max);
  emit("drop-unread", 0);
}

async function poll() {
  try {
    const r = await api("GET", `/drop?after=${st.lastId}`);
    const fresh = (r.items || []).filter((i) => !st.items.some((x) => x.id === i.id));
    if (fresh.length || !st.loaded) {
      st.items.push(...fresh);
      st.items.sort((a, b) => a.id - b.id);
      st.lastId = Math.max(st.lastId, r.last_id || 0, ...st.items.map((i) => i.id));
      st.loaded = true;
      st.dir = r.dir;
      if (st.visible) { markRead(); render(true); } else emit("drop-unread", unreadCount());
    }
    st.err = "";
  } catch (e) { st.err = String(e); if (st.visible) render(); }
}
// Full reload, used after deletes (the after= cursor only ever grows).
async function reload() { st.items = []; st.lastId = 0; st.loaded = false; await poll(); render(); }

export function startDropPolling() {
  if (st.stop) return;
  st.stop = loop(poll, () => (st.visible ? 3000 : 20000));
}
on("lock", () => { if (st.stop) { st.stop(); st.stop = null; } });

// 2.2: master-detail. The list (newest first, grouped by day) sits on the
// left, the selected item's preview, details and actions on the right, and
// the compose bar runs along the bottom. Same API calls as the 2.1 thread.
const thumbs = new Map(); // id -> Promise<dataURL|null>, so re-renders don't refetch
const isImg = (it) => it.kind !== "note" && !it.is_dir && imageMime(it.name) && it.exists !== false && (it.size || 0) < 6 * 1024 * 1024;
const thumbOf = (it) => { if (!thumbs.has(it.id)) thumbs.set(it.id, imageURL(it.path, it.name).catch(() => null)); return thumbs.get(it.id); };
const titleOf = (it) => (it.kind === "note" ? (it.text || "").split("\n")[0].trim() || "Note" : it.name);
const dayLabel = (ts) => { const d = new Date(ts * 1000), t = new Date(); const y = new Date(t); y.setDate(t.getDate() - 1);
  return d.toDateString() === t.toDateString() ? "Today" : d.toDateString() === y.toDateString() ? "Yesterday" : d.toLocaleDateString(undefined, { weekday: "long", day: "numeric", month: "long", year: d.getFullYear() === t.getFullYear() ? undefined : "numeric" }); };
const kindText = (it) => (it.kind === "note" ? "Note" : it.exists === false ? "Deleted on the box" : it.is_dir ? "Folder" : bytes(it.size || 0));

function mount(el) {
  const note = h("textarea", { class: "dr-note", rows: 1, placeholder: "Write a note, or drop files onto the window…", spellcheck: "true", "aria-label": "Note" });
  const sendBtn = h("button", { class: "send-btn", title: "Send note (Enter)", "aria-label": "Send note", onclick: () => sendNote() }, icon("send"));
  note.addEventListener("input", () => { note.style.height = "auto"; note.style.height = `${Math.min(note.scrollHeight, 160)}px`; });
  note.addEventListener("keydown", (e) => { if (e.key === "Enter" && !e.shiftKey) { e.preventDefault(); sendNote(); } });
  ui = {
    note,
    count: h("span", { class: "vh-sub" }),
    list: h("div", { class: "dr-list", role: "listbox", tabindex: "0", "aria-label": "Drop items" }),
    detail: h("div", { class: "dr-detail", "aria-live": "polite" }),
    head: h("header", { class: "view-head" },
      h("div", { class: "vh-title" }, h("h2", {}, "Drop")),
      h("div", { class: "vh-right" },
        h("button", { class: "btn", onclick: pickFiles }, icon("arrowup"), "Send files"),
        h("button", { class: "btn ghost", title: "Reload the thread", onclick: () => reload() }, icon("refresh"), "Refresh"))),
  };
  ui.head.querySelector(".vh-title").append(ui.count);
  ui.list.addEventListener("keydown", (e) => {
    const vis = sorted();
    const i = vis.findIndex((x) => x.id === st.sel);
    if (e.key === "ArrowDown" || e.key === "ArrowUp") { e.preventDefault(); const n = vis[Math.max(0, Math.min(vis.length - 1, i + (e.key === "ArrowDown" ? 1 : -1)))]; if (n) select(n.id, true); }
    else if (e.key === "Home" || e.key === "End") { e.preventDefault(); const n = e.key === "Home" ? vis[0] : vis[vis.length - 1]; if (n) select(n.id, true); }
    else if (e.key === "Delete") { const it = cur(); if (it) { e.preventDefault(); del(it); } }
    else if (e.key === "Enter") { const it = cur(); if (it && it.kind !== "note" && it.exists !== false && !it.is_dir) { e.preventDefault(); download(it); } }
  });
  el.append(h("div", { class: "drop-view" }, ui.head,
    h("div", { class: "dr-split" }, ui.list, ui.detail),
    h("footer", { class: "dr-compose" },
      h("div", { class: "composer" }, h("div", { class: "comp-row" },
        h("button", { class: "icon-btn", title: "Send files", "aria-label": "Send files", onclick: pickFiles }, icon("attach")), note, sendBtn)),
      h("div", { class: "kbd-hint small muted" }, "Enter sends, Shift+Enter adds a line. Files you send reach your phone and the box."))));
}

const sorted = () => st.items.slice().sort((a, b) => b.id - a.id);
const cur = () => st.items.find((x) => x.id === st.sel) || null;
function select(id, focusRow = false) {
  st.sel = id;
  if (!ui) return;
  ui.list.querySelectorAll(".dr-row").forEach((r) => { const on = Number(r.dataset.id) === id; r.classList.toggle("sel", on); r.setAttribute("aria-selected", String(on)); if (on && focusRow) r.scrollIntoView({ block: "nearest" }); });
  renderDetail();
}

function render(fresh = false) {
  if (!ui) return;
  ui.count.textContent = st.loaded && st.items.length ? `${st.items.length} item${st.items.length === 1 ? "" : "s"}` : "";
  if (!st.loaded) {
    ui.list.replaceChildren(st.err ? h("div", { class: "dr-empty err" }, st.err) : h("div", { class: "dr-empty muted" }, h("span", { class: "spinner" }), " Loading…"));
    ui.detail.replaceChildren();
    return;
  }
  if (!st.items.length) {
    ui.list.replaceChildren(h("div", { class: "dr-empty" }, h("span", { class: "empty-ic" }, icon("inbox")), h("b", {}, "Nothing here yet"),
      h("p", { class: "muted small" }, "Send a file or a note and it shows up on your phone. On the box, helm-send FILE puts files here.")));
    st.sel = null;
    renderDetail();
    return;
  }
  const items = sorted();
  // Follow new arrivals only when the newest item was the one selected.
  if (!items.some((x) => x.id === st.sel) || (fresh && st.sel === st.top)) st.sel = items[0].id;
  st.top = items[0].id;
  let lastDay = "";
  const rows = [];
  for (const it of items) {
    const day = dayLabel(it.ts);
    if (day !== lastDay) { rows.push(h("div", { class: "dr-day", role: "presentation" }, day)); lastDay = day; }
    rows.push(row(it));
  }
  if (st.err) rows.unshift(h("div", { class: "dr-banner err small" }, st.err));
  const top = ui.list.scrollTop;
  ui.list.replaceChildren(...rows);
  ui.list.scrollTop = fresh ? 0 : top;
  renderDetail();
}

function row(it) {
  const mine = it.from === "pc";
  const who = WHO[it.from] || it.from || "Phone";
  const glyph = h("span", { class: `dr-glyph${it.kind === "note" ? " note" : ""}` }, it.kind === "note" ? icon("chat") : it.is_dir ? icon("folder") : kindIc(it.name));
  if (isImg(it)) thumbOf(it).then((u) => { if (u) glyph.replaceChildren(h("img", { src: u, alt: "" })), glyph.classList.add("img"); });
  const r = h("div", { class: `dr-row from-${it.from}${it.exists === false ? " gone" : ""}${it.id === st.sel ? " sel" : ""}`, role: "option", "aria-selected": String(it.id === st.sel), "data-id": String(it.id),
    onclick: () => { select(it.id); ui.list.focus({ preventScroll: true }); } },
  glyph,
  h("div", { class: "dr-rtext" },
    h("div", { class: "dr-rtitle" }, titleOf(it)),
    h("div", { class: "dr-rmeta" }, mine ? h("span", { class: "pc-badge" }, "PC") : h("span", {}, who), h("span", {}, kindText(it)))),
  h("span", { class: "dr-rtime", title: new Date(it.ts * 1000).toLocaleString() }, new Date(it.ts * 1000).toLocaleTimeString(undefined, { hour: "2-digit", minute: "2-digit" })));
  r.addEventListener("contextmenu", (e) => { select(it.id); contextMenu(e, menuFor(it)); });
  return r;
}

function menuFor(it) {
  const live = it.exists !== false;
  return it.kind === "note"
    ? [{ label: "Copy text", icon: "copy", run: () => copyText(it.text || "", "Note copied") }, "-", { label: "Remove…", icon: "trash", danger: true, hint: "Del", run: () => del(it) }]
    : [
      { label: "Save…", icon: "arrowdown", hint: "Enter", disabled: !live || it.is_dir, run: () => download(it) },
      { label: "Save to PC", icon: "pc", disabled: !live, run: () => saveToPc(it, null) },
      { label: "Show in Files", icon: "folder", disabled: !live, run: () => showInFiles(it) },
      { label: "Copy path", icon: "copy", run: () => copyText(it.path, "Path copied") },
      it.text ? { label: "Copy caption", icon: "chat", run: () => copyText(it.text, "Caption copied") } : null,
      "-",
      { label: "Remove…", icon: "trash", danger: true, hint: "Del", run: () => del(it) },
    ];
}

function renderDetail() {
  if (!ui) return;
  const it = cur();
  if (!it) {
    ui.detail.replaceChildren(st.loaded && st.items.length ? h("div", { class: "dr-none muted" }, "Select an item to see it here.") : h("div", { class: "dr-none" }));
    return;
  }
  if (ui.detail.dataset.id === String(it.id) && ui.detail.dataset.sig === sig(it)) return;
  ui.detail.dataset.id = String(it.id); ui.detail.dataset.sig = sig(it);
  const mine = it.from === "pc";
  const who = WHO[it.from] || it.from || "Phone";
  const live = it.exists !== false;
  const when = new Date(it.ts * 1000);
  let preview;
  if (it.kind === "note") preview = h("div", { class: "dr-pv-note" }, it.text);
  else if (isImg(it)) {
    preview = h("div", { class: "dr-pv-img" }, h("span", { class: "spinner" }));
    thumbOf(it).then((u) => { preview.replaceChildren(u ? h("img", { src: u, alt: it.name }) : h("span", { class: "dr-pv-glyph" }, kindIc(it.name), h("small", {}, extOf(it.name)))); });
  } else preview = h("div", { class: "dr-pv-file" }, h("span", { class: "dr-pv-glyph" }, it.is_dir ? icon("folder") : kindIc(it.name), it.is_dir ? null : h("small", {}, extOf(it.name))), h("div", { class: "muted small" }, kindText(it)));
  const acts = it.kind === "note"
    ? [h("button", { class: "btn", onclick: () => copyText(it.text || "", "Note copied") }, icon("copy"), "Copy text")]
    : [
      live && !it.is_dir ? h("button", { class: "btn primary", onclick: () => download(it) }, icon("arrowdown"), "Save…") : null,
      live ? h("button", { class: "btn", title: "Copy to the Windows PC (Downloads/Helm)", onclick: (e) => saveToPc(it, e.currentTarget) }, icon("pc"), "Save to PC") : null,
      live ? h("button", { class: "btn", onclick: () => showInFiles(it) }, icon("folder"), "Show in Files") : null,
    ];
  const facts = [
    ["From", mine ? "This PC" : who],
    ["Sent", `${when.toLocaleString(undefined, { dateStyle: "medium", timeStyle: "short" })} (${ago(it.ts)})`],
    it.kind !== "note" ? ["Size", kindText(it)] : null,
    it.kind !== "note" ? ["Location", h("span", { class: "mono dr-path", title: it.path }, it.path)] : null,
  ].filter(Boolean);
  ui.detail.replaceChildren(h("div", { class: "dr-pane" },
    h("div", { class: "dr-dhead" },
      h("div", { class: "dr-dtitle" }, h("h3", { title: titleOf(it) }, it.kind === "note" ? "Note" : it.name), mine ? h("span", { class: "pc-badge" }, "PC") : null),
      h("div", { class: "dr-dacts" }, ...acts,
        h("button", { class: "icon-btn", title: "More actions", "aria-label": "More actions", onclick: (e) => { const r = e.currentTarget.getBoundingClientRect(); contextMenu({ clientX: r.right - 200, clientY: r.bottom + 4, preventDefault() {}, stopPropagation() {} }, menuFor(it)); } }, icon("more")))),
    preview,
    it.kind !== "note" && it.text ? h("div", { class: "dr-caption" }, it.text) : null,
    h("dl", { class: "dr-facts" }, ...facts.flatMap(([k, v]) => [h("dt", {}, k), h("dd", {}, v)]))));
}
const sig = (it) => `${it.exists}|${it.size}|${it.text || ""}`;

async function sendNote() {
  const text = ui.note.value.trim();
  if (!text) return;
  ui.note.value = ""; ui.note.style.height = "auto";
  try { await api("POST", "/drop/note", { text, sender: "pc" }); await poll(); render(true); } catch (e) { ui.note.value = text; fail(e); }
}
async function pickFiles() {
  const picked = await T.dialog.open({ multiple: true, directory: false, title: "Send to Drop" });
  if (picked) sendFiles(Array.isArray(picked) ? picked : [picked]);
}
export async function sendFiles(paths) {
  const caption = ui && ui.note.value.trim();
  let n = 0;
  for (const p of paths) {
    const name = p.split(/[\\/]/).pop();
    try {
      await runTransfer("up", name, "upload", { endpoint: "/drop/upload", localPath: p, fields: caption && n === 0 ? { caption, sender: "pc" } : { sender: "pc" } });
      n++;
    } catch (e) { if (!isCancel(e)) fail(e); }
  }
  if (n && caption) ui.note.value = "";
  if (n) { toast(`Sent ${n} file${n > 1 ? "s" : ""} to Drop`, "good"); await poll(); render(true); }
}
async function download(it) {
  const dest = await T.dialog.save({ defaultPath: it.name, title: "Save as" });
  if (!dest) return;
  try { const n = await runTransfer("down", it.name, "download", { remotePath: it.path, dest }); toast(`Saved ${it.name} (${bytes(n)})`, "good"); } catch (e) { if (!isCancel(e)) fail(e); }
}
// Box -> PC: helmd pushes the Drop file over the tunnel into Downloads/Helm
// (~11 s fixed overhead plus transfer time), so keep the button busy.
async function saveToPc(it, btn) {
  if (btn) { btn.disabled = true; btn.replaceChildren(h("span", { class: "spinner" }), "Sending…"); }
  try {
    const r = await api("POST", "/pc/send", { drop_id: Number(it.id) }, 1800);
    toast(`Saved to PC: ${r.path}${r.files ? ` (${r.files} files)` : r.size != null ? ` (${bytes(r.size)})` : ""}`, "good");
  } catch (e) { fail(/HTTP 503/.test(String(e)) ? "The PC is offline, so it can't receive files right now" : e); }
  if (btn && btn.isConnected) { btn.disabled = false; btn.replaceChildren(icon("pc"), "Save to PC"); }
}
async function showInFiles(it) {
  window.helmShowView("files");
  const { openFolder } = await import("./files.js");
  openFolder(it.is_dir ? it.path : it.path.replace(/\/[^/]+$/, ""));
}
async function del(it) {
  const inDrop = it.kind === "file" && st.dir && it.path && it.path.startsWith(`${st.dir}/`);
  const r = inDrop
    ? await modal("Remove from Drop?", h("p", {}, "Remove this item from the thread. You can also move the file itself to the trash."),
      [{ label: "Cancel", result: null }, { label: "Remove, keep file", result: 0 }, { label: "Remove and trash file", kind: "danger", result: 1 }])
    : await confirmBox("Remove from Drop?", it.kind === "note" ? "Remove this note from the thread." : "Remove this item from the thread. The file on the box is kept.", "Remove");
  if (r == null || r === false) return;
  const delFile = r === 1 ? 1 : 0;
  try { await api("DELETE", `/drop/${enc(it.id)}?delete_file=${delFile}`); await reload(); } catch (e) { fail(e); }
}

registerView("drop", {
  mount,
  show() { st.visible = true; startDropPolling(); markRead(); render(true); poll(); setTimeout(() => ui && ui.note.focus(), 0); },
  hide() { st.visible = false; },
});
provideCommands(() => [
  { group: "Drop", title: "Drop: open thread", hint: "Ctrl+4", run: () => window.helmShowView("drop") },
  { group: "Drop", title: "Drop: send files…", run: () => { window.helmShowView("drop"); pickFiles(); } },
]);
