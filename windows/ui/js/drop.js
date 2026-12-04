// Drop: a single thread shared with the phone and `helm-send` on the box.
// Send files (picker or drag onto the thread) and notes; items helm-send
// puts in arrive as from:"box". This app sends as sender "pc" (2.1); phone
// and box items are "theirs". Unread = their items newer than dropSeen.
import { api, h, icon, T, toast, fail, on, emit, settings, app, ago, bytes, enc, loop, registerView, provideCommands, runTransfer, isCancel, fileGlyph, imageMime, imageURL, confirmBox, modal } from "./core.js";

const WHO = { box: "Box", phone: "Phone", pc: "PC" };
const st = { items: [], lastId: 0, loaded: false, err: "", visible: false, stop: null };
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

function mount(el) {
  const note = h("textarea", { class: "dr-note", rows: 1, placeholder: "Write a note, or drop files here…", spellcheck: "true" });
  const sendBtn = h("button", { class: "send-btn", title: "Send note (Enter)", onclick: () => sendNote() }, icon("send"));
  note.addEventListener("input", () => { note.style.height = "auto"; note.style.height = `${Math.min(note.scrollHeight, 160)}px`; });
  note.addEventListener("keydown", (e) => { if (e.key === "Enter" && !e.shiftKey) { e.preventDefault(); sendNote(); } });
  ui = {
    note,
    list: h("div", { class: "dr-list", role: "log", "aria-live": "polite" }),
    head: h("header", { class: "view-head" },
      h("div", { class: "vh-title" }, icon("drop"), h("h2", {}, "Drop"), h("span", { class: "muted small" }, "Shared with your phone and helm-send")),
      h("div", { class: "vh-right" }, h("button", { class: "btn small", onclick: () => reload() }, icon("refresh"), "Refresh"))),
  };
  el.append(h("div", { class: "drop-view" }, ui.head, ui.list,
    h("footer", { class: "dr-compose" },
      h("div", { class: "composer" }, h("div", { class: "comp-row" },
        h("button", { class: "icon-btn", title: "Send files", onclick: pickFiles }, icon("attach")), note, sendBtn)),
      h("div", { class: "kbd-hint small muted" }, "Enter sends · Shift+Enter new line · drag files onto the window to send them"))));
}

function render(scroll = false) {
  if (!ui) return;
  const atEnd = ui.list.scrollHeight - ui.list.scrollTop - ui.list.clientHeight < 60;
  if (!st.loaded) ui.list.replaceChildren(st.err ? h("div", { class: "dr-empty err" }, st.err) : h("div", { class: "dr-empty muted" }, h("span", { class: "spinner" }), " Loading the thread…"));
  else if (!st.items.length) ui.list.replaceChildren(h("div", { class: "dr-empty" }, icon("drop"), h("b", {}, "Nothing dropped yet"), h("p", { class: "muted small" }, "Send a file or a note and it appears on your phone. On the box, run helm-send FILE.")));
  else {
    let lastDay = "";
    const rows = [];
    for (const it of st.items) {
      const day = new Date(it.ts * 1000).toDateString();
      if (day !== lastDay) { rows.push(h("div", { class: "dr-day small muted" }, day === new Date().toDateString() ? "Today" : day)); lastDay = day; }
      rows.push(item(it));
    }
    if (st.err) rows.push(h("div", { class: "line error" }, st.err));
    ui.list.replaceChildren(...rows);
  }
  if (scroll || atEnd) ui.list.scrollTop = ui.list.scrollHeight;
}

function item(it) {
  const mine = it.from === "pc";
  const who = WHO[it.from] || it.from || "Phone";
  const meta = h("div", { class: "dr-meta small muted" }, mine ? h("span", { class: "pc-badge" }, "PC") : `${who}`, ` · ${ago(it.ts)}`,
    h("button", { class: "linkbtn small dr-del", title: "Remove from thread", onclick: () => del(it) }, "Remove"));
  let body;
  if (it.kind === "note") body = h("div", { class: "dr-text" }, it.text);
  else {
    const img = !it.is_dir && imageMime(it.name) && it.exists !== false && (it.size || 0) < 6 * 1024 * 1024;
    const thumb = img ? h("div", { class: "dr-thumb" }) : null;
    if (img) imageURL(it.path, it.name).then((u) => { if (u) thumb.append(h("img", { src: u, alt: it.name })); }).catch(() => {});
    body = h("div", { class: "dr-file" + (it.exists === false ? " gone" : "") },
      thumb,
      h("div", { class: "dr-frow" },
        h("span", { class: "dr-glyph" }, it.is_dir ? "▰" : fileGlyph(it.name)),
        h("div", { class: "dr-ftext" }, h("div", { class: "dr-fname", title: it.path }, it.name), h("div", { class: "small muted" }, it.exists === false ? "Deleted on the box" : it.is_dir ? "Folder" : bytes(it.size || 0))),
        it.exists !== false && !it.is_dir ? h("button", { class: "btn small", onclick: () => download(it) }, icon("arrowdown"), "Save") : null,
        it.exists !== false ? h("button", { class: "btn small ghost", title: "Copy to the Windows PC (Downloads/Helm)", onclick: (e) => saveToPc(it, e.currentTarget) }, icon("send"), "Save to PC") : null,
        it.exists !== false ? h("button", { class: "icon-btn small", title: "Show in Files", onclick: () => showInFiles(it) }, icon("folder")) : null),
      it.text ? h("div", { class: "dr-text" }, it.text) : null);
  }
  return h("div", { class: `dr-item ${mine ? "mine" : "theirs"} from-${it.from}` }, h("div", { class: "dr-bubble" }, body), meta);
}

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
  if (btn && btn.isConnected) { btn.disabled = false; btn.replaceChildren(icon("send"), "Save to PC"); }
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
