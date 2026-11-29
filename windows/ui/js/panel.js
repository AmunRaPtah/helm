// Right side panel: Changes (files touched this session + git diff),
// Preview (a file via fetch_file, highlighted) and Terminal (the session's
// tmux runner via the capture endpoints). Resizable; Ctrl+\ toggles.
import { api, h, icon, enc, toast, fail, on, emit, settings, fetchFile, tilde, bytes, loop, provideCommands, app } from "./core.js";
import { editsOf, editStats, diffView, splitPatch, shortPath } from "./tools.js";
import { highlight, langOf } from "./highlight.js";
import { currentChat } from "./chat.js";
import { resizer } from "./sidebar.js";

let ui = null;
let chat = null;
const st = { sel: null, git: null, gitBusy: false, gitErr: "", gitFor: null, preview: null, previewBusy: false, termStop: null, termText: "", termAt: 0 };

export function mountPanel(el) {
  const tabs = h("div", { class: "tabs pn-tabs", role: "tablist" },
    [["changes", "Changes", "diff"], ["preview", "Preview", "eye"], ["terminal", "Terminal", "terminal"]].map(([id, label, ic]) =>
      h("button", { class: "tab", role: "tab", "data-tab": id, onclick: () => setTab(id) }, icon(ic), label)));
  ui = {
    el, tabs,
    body: h("div", { class: "pn-body" }),
  };
  el.append(h("div", { class: "pn-resize", title: "Drag to resize, double-click to reset" }),
    h("header", { class: "pn-head" }, tabs, h("button", { class: "icon-btn", title: "Close panel (Ctrl+\\)", onclick: () => setOpen(false) }, icon("x"))),
    ui.body);
  resizer(el.querySelector(".pn-resize"), el, "panelWidth", 300, 1000, "--pn-w", -1);
  on("chat-open", (c) => { chat = c; st.sel = null; st.git = null; st.gitFor = null; st.termText = ""; render(); });
  on("chat-close", () => { chat = null; render(); });
  on("chat-tools", (c) => { chat = c; if (settings.get("panelTab") === "changes") renderSoon(); });
  on("toggle-panel", () => setOpen(!settings.get("panelOpen")));
  on("show-change", (path) => { st.sel = { kind: "session", path }; setOpen(true); setTab("changes"); });
  on("preview", (path) => openPreview(path));
  on("lock", () => stopTerm());
  setOpen(settings.get("panelOpen"), false);
}

export function setOpen(open, save = true) {
  if (save) settings.set("panelOpen", open);
  document.body.classList.toggle("panel-open", !!open);
  if (open) render(); else stopTerm();
}
export function setTab(t) {
  settings.set("panelTab", t);
  if (!settings.get("panelOpen")) setOpen(true);
  else render();
}
let soon = false;
function renderSoon() { if (soon) return; soon = true; setTimeout(() => { soon = false; render(); }, 250); }

function render() {
  if (!ui || !settings.get("panelOpen")) return;
  const tab = settings.get("panelTab") || "changes";
  for (const b of ui.tabs.children) { b.classList.toggle("active", b.dataset.tab === tab); b.setAttribute("aria-selected", b.dataset.tab === tab); }
  if (tab !== "terminal") stopTerm();
  if (tab === "changes") renderChanges();
  else if (tab === "preview") renderPreview();
  else renderTerminal();
}

// ---------- Changes ----------
/** Per-file edits from this session's tool calls, in first-touched order. */
function sessionFiles() {
  const files = new Map();
  if (!chat) return files;
  for (const it of chat.items) {
    if (it.kind !== "tool") continue;
    for (const e of editsOf(it)) {
      if (!e.path) continue;
      if (!files.has(e.path)) files.set(e.path, { path: e.path, edits: [], add: 0, del: 0, failed: 0, write: false });
      const f = files.get(e.path);
      if (it.isError) { f.failed++; continue; }
      const s = editStats(e);
      f.edits.push(e); f.add += s.add; f.del += s.del;
      if (e.write) f.write = true;
    }
  }
  return files;
}
function renderChanges() {
  if (!chat) { ui.body.replaceChildren(empty("diff", "No session open", "Open a session to see the files it changed.")); return; }
  const files = [...sessionFiles().values()];
  const cwd = chat.session.cwd;
  const gitFiles = st.git && st.git.ok ? splitPatch(st.git.diff || "") : [];
  const selFile = st.sel && (st.sel.kind === "session" ? files.find((f) => f.path === st.sel.path) : null);
  const selGit = st.sel && st.sel.kind === "git" ? gitFiles.find((g) => g.path === st.sel.path) : null;
  const list = h("div", { class: "pn-files" },
    h("div", { class: "pn-sec" }, h("span", {}, "This session"), h("span", { class: "muted num" }, files.length ? `${files.length} file${files.length > 1 ? "s" : ""}` : "")),
    files.length ? files.map((f) => fileRow(f.path, f.add, f.del, st.sel && st.sel.kind === "session" && st.sel.path === f.path, () => { st.sel = { kind: "session", path: f.path }; render(); }, f.write ? "new" : f.failed && !f.edits.length ? "failed" : "")) :
      h("div", { class: "pn-none muted small" }, "No file edits yet in this session's loaded history."),
    h("div", { class: "pn-sec" }, h("span", {}, "Git working tree"),
      h("button", { class: "linkbtn small", disabled: st.gitBusy, onclick: () => loadGit(cwd) }, st.gitBusy ? "Loading…" : st.git ? "Refresh" : "Load git diff")),
    st.gitErr ? h("div", { class: "pn-none err small" }, st.gitErr) : null,
    st.git && !st.git.ok ? h("div", { class: "pn-none muted small" }, `${tilde(cwd)}: ${st.git.error}`) : null,
    st.git && st.git.ok ? [
      h("div", { class: "pn-git-meta small muted mono" }, icon("bolt"), `${st.git.branch} · ${tilde(st.git.root)}`),
      !st.git.status.length ? h("div", { class: "pn-none muted small" }, "Clean working tree.") : null,
      st.git.status.map((s) => {
        const g = gitFiles.find((x) => x.path === s.path);
        const stt = g ? editStats(g) : null;
        return fileRow(s.path, stt ? stt.add : null, stt ? stt.del : null, st.sel && st.sel.kind === "git" && st.sel.path === s.path,
          () => { st.sel = { kind: "git", path: s.path }; render(); }, s.code.trim() || "", true);
      }),
      st.git.truncated ? h("div", { class: "pn-none muted small" }, "Diff truncated at 200 KB.") : null,
    ] : null);
  let detail;
  if (selFile) {
    detail = h("div", { class: "pn-detail" },
      h("div", { class: "pn-dhead" }, h("span", { class: "mono" }, tilde(selFile.path)),
        h("button", { class: "linkbtn small", onclick: () => openPreview(selFile.path) }, "Preview"),
        h("button", { class: "icon-btn small", title: "Back to list", onclick: () => { st.sel = null; render(); } }, icon("x"))),
      selFile.edits.length ? selFile.edits.map((e, i) => h("div", { class: "pn-edit" },
        selFile.edits.length > 1 ? h("div", { class: "pn-enum small muted" }, `Edit ${i + 1} of ${selFile.edits.length}${e.write ? " · new content" : ""}`) : null,
        diffView(e, { max: 2000 }))) : h("div", { class: "pn-none muted small" }, "Every edit to this file failed."));
  } else if (selGit) {
    detail = h("div", { class: "pn-detail" },
      h("div", { class: "pn-dhead" }, h("span", { class: "mono" }, selGit.path),
        h("button", { class: "linkbtn small", onclick: () => openPreview(`${st.git.root}/${selGit.path}`) }, "Preview"),
        h("button", { class: "icon-btn small", title: "Back to list", onclick: () => { st.sel = null; render(); } }, icon("x"))),
      diffView(selGit, { max: 3000 }));
  } else if (st.sel && st.sel.kind === "git") {
    detail = h("div", { class: "pn-detail" }, h("div", { class: "pn-dhead" }, h("span", { class: "mono" }, st.sel.path), h("button", { class: "icon-btn small", onclick: () => { st.sel = null; render(); } }, icon("x"))),
      h("div", { class: "pn-none muted small" }, "Untracked or binary: no text diff. Use Preview."),
      h("button", { class: "btn small", onclick: () => openPreview(`${st.git.root}/${st.sel.path}`) }, "Preview"));
  }
  ui.body.replaceChildren(h("div", { class: `pn-changes ${detail ? "has-detail" : ""}` }, list, detail || null));
  if (st.git && st.gitFor !== cwd) { st.git = null; }
}
function fileRow(path, add, del, active, onclick, tag = "", git = false) {
  const name = path.split("/").pop();
  return h("button", { class: `pn-file ${active ? "active" : ""}`, title: path, onclick },
    icon("file"),
    h("span", { class: "pn-fname" }, name),
    h("span", { class: "pn-fdir mono" }, git ? path.replace(/\/?[^/]+$/, "") : shortPath(tilde(path.replace(/\/[^/]+$/, "")))),
    tag ? h("span", { class: `pn-tag t-${tag.replace(/\W/g, "") || "x"}` }, tag) : null,
    add != null ? h("span", { class: "tb-stats" }, h("span", { class: "add" }, `+${add}`), h("span", { class: "del" }, `−${del}`)) : null);
}
async function loadGit(cwd) {
  st.gitBusy = true; st.gitErr = ""; render();
  try {
    try {
      st.git = await api("GET", `/box/git?path=${enc(cwd)}`, null, 45);
    } catch (e) {
      // Older helmd without /box/git: same data through /box/shell.
      if (!/404|Not Found/i.test(String(e))) throw e;
      const q = cwd.replace(/'/g, "'\\''");
      const r = await api("POST", "/box/shell", { cmd: `cd '${q}' && git rev-parse --show-toplevel && git rev-parse --abbrev-ref HEAD && echo '@@STATUS' && git status --porcelain=v1 | head -400 && echo '@@DIFF' && git diff HEAD --no-color | head -c 200000`, timeout: 40 }, 60);
      if (!r.ok && !r.output.includes("@@DIFF")) st.git = { ok: false, error: "not a git repository" };
      else {
        const [head, rest] = r.output.split("@@STATUS\n");
        const [status, diff] = (rest || "").split("@@DIFF\n");
        const [root, branch] = head.trim().split("\n");
        st.git = { ok: true, root, branch, diff: diff || "", truncated: (diff || "").length >= 200000,
          status: (status || "").split("\n").filter((l) => l.length > 3).map((l) => ({ code: l.slice(0, 2), path: l.slice(3) })) };
      }
    }
    st.gitFor = cwd;
  } catch (e) { st.gitErr = String(e); }
  st.gitBusy = false;
  render();
}

// ---------- Preview ----------
export async function openPreview(path) {
  if (!path) return;
  st.preview = { path, busy: true };
  setOpen(true);
  setTab("preview");
  try {
    const r = await fetchFile(path, 1024 * 1024);
    if (!st.preview || st.preview.path !== path) return;
    st.preview = { path, ...r };
  } catch (e) { if (st.preview && st.preview.path === path) st.preview = { path, error: String(e) }; }
  render();
}
function renderPreview() {
  const p = st.preview;
  const input = h("input", { class: "mono pn-path", placeholder: "/absolute/path/to/file", value: p ? p.path : "", spellcheck: "false" });
  input.addEventListener("keydown", (e) => { if (e.key === "Enter") openPreview(input.value.trim()); });
  const head = h("div", { class: "pn-ptools" }, input, h("button", { class: "btn small", onclick: () => openPreview(input.value.trim()) }, "Open"));
  let body;
  if (!p) body = empty("eye", "Preview a file", "Type a path, or use Preview on a changed file.");
  else if (p.busy) body = h("div", { class: "pn-none muted" }, h("span", { class: "spinner" }), " Loading…");
  else if (p.error) body = h("div", { class: "pn-none err small" }, p.error);
  else if (p.text == null) body = h("div", { class: "pn-none muted small" }, `Binary file (${bytes(p.size)}). Download it from Files.`);
  else {
    const lang = langOf(p.path);
    const lines = p.text.split("\n").length;
    body = h("div", { class: "pn-code" },
      h("div", { class: "pn-pmeta small muted" }, `${bytes(p.size)} · ${lines.toLocaleString()} lines${lang ? ` · ${lang}` : ""}${p.truncated ? " · truncated at 1 MB" : ""}`,
        h("button", { class: "linkbtn small", onclick: () => { navigator.clipboard.writeText(p.text); toast("Copied"); } }, "Copy")),
      h("pre", { class: "hl mono" }, h("code", { html: numbered(highlight(p.text, lang), lines) })));
  }
  ui.body.replaceChildren(h("div", { class: "pn-preview" }, head, body));
}
// Line numbers as a gutter column; highlight output keeps newlines intact.
function numbered(html, n) {
  const gutter = Array.from({ length: Math.min(n, 50000) }, (_, i) => i + 1).join("\n");
  return `<span class="ln" aria-hidden="true">${gutter}</span><span class="lc">${html}</span>`;
}

// ---------- Terminal ----------
const tmuxName = () => chat && (chat.session.tmux || `hx-${chat.id}`);
function stopTerm() { if (st.termStop) { st.termStop(); st.termStop = null; } }
function renderTerminal() {
  if (!chat) { ui.body.replaceChildren(empty("terminal", "No session open", "The terminal mirrors the open session's tmux runner.")); return; }
  const name = tmuxName();
  const pre = h("pre", { class: "term pn-term mono" }, st.termText || "Connecting…");
  const keys = h("input", { class: "mono", placeholder: `Send keys to ${name} (Enter sends)`, spellcheck: "false" });
  const status = h("span", { class: "small muted pn-tstat" });
  keys.addEventListener("keydown", async (e) => {
    if (e.key !== "Enter") return;
    e.preventDefault();
    const v = keys.value;
    try { await api("POST", `/box/tmux/${enc(name)}/send`, { keys: v }); keys.value = ""; tick(); } catch (err) { fail(err); }
  });
  ui.body.replaceChildren(h("div", { class: "pn-terminal" },
    h("div", { class: "pn-thead" }, icon("tmux"), h("span", { class: "mono" }, name), status,
      h("button", { class: "linkbtn small", onclick: async () => { window.helmShowView("box"); (await import("./box.js")).openBox("tmux"); } }, "Open in Box")),
    pre,
    h("div", { class: "pn-tkeys" }, keys)));
  const tick = async () => {
    try {
      const r = await api("GET", `/box/tmux/${enc(name)}/capture?lines=400`);
      const text = (r.text || "").replace(/\s+$/, "");
      const atEnd = pre.scrollHeight - pre.scrollTop - pre.clientHeight < 30;
      if (text !== st.termText) { st.termText = text; pre.textContent = text || "(empty pane)"; if (atEnd) pre.scrollTop = pre.scrollHeight; }
      status.textContent = "live";
      status.className = "small pn-tstat ok-text";
    } catch (e) {
      status.textContent = /404|not found/i.test(String(e)) ? "runner not running" : "offline";
      status.className = "small pn-tstat err";
      if (!st.termText) pre.textContent = chat.session.state === "exited" ? "The runner has exited. Resume the session to restart it." : String(e);
    }
  };
  stopTerm();
  pre.scrollTop = pre.scrollHeight;
  st.termStop = loop(tick, 2000, () => app.unlocked && settings.get("panelOpen") && settings.get("panelTab") === "terminal");
}

function empty(ic, title, text) {
  return h("div", { class: "pn-empty" }, icon(ic), h("b", {}, title), h("p", { class: "muted small" }, text));
}

provideCommands(() => [
  { group: "Panel", title: "Toggle side panel", hint: "Ctrl+\\", run: () => setOpen(!settings.get("panelOpen")) },
  { group: "Panel", title: "Panel: Changes", hint: "Ctrl+Shift+1", run: () => setTab("changes") },
  { group: "Panel", title: "Panel: Preview", hint: "Ctrl+Shift+2", run: () => setTab("preview") },
  { group: "Panel", title: "Panel: Terminal", hint: "Ctrl+Shift+3", run: () => setTab("terminal") },
  { group: "Panel", title: "Preview a file…", run: () => { setTab("preview"); setTimeout(() => ui.body.querySelector(".pn-path")?.focus(), 0); } },
]);
