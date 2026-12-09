// The chat pane: live event stream, message rendering (tool blocks, diffs,
// activity scenes), usage meter, plan card and the composer.
import {
  T, invoke, api, h, icon, md, U, enc, toast, fail, modal, ask, kfmt, cid, tilde, hstyle,
  app, on, emit, settings, registerView, provideCommands, runTransfer, transferPct, isCancel, fileGlyph, isPcSession, uploadBytes,
} from "./core.js";
import { store, loadHarnesses, harnessOf, refreshSessions, setConn, markSeen } from "./sessions.js";
import { toolKind, oneLine, caption, scene, trail, stepSummary, toolBlock, todoPlan, editsOf, planList, KIND_ICON } from "./tools.js";

let chat = null; // current chat state
const wsBuffer = new Map(); // frames that arrive before ws_open resolves
let ui = null; // DOM refs, built on mount
let nextId = 1;

export const currentChat = () => chat;

function newChatState(s) {
  return {
    id: s.id, session: s, lastSeq: 0, items: [], byMsg: new Map(), byCall: new Map(),
    pending: [], attachments: [], uploads: [], uploading: 0, streamId: null, gen: 0, backoff: 1000, closed: false,
    dirty: false, toolsDirty: false, pendingDirty: false, following: true, lastTop: 0, commands: null,
    rowCache: new Map(), expanded: new Set(), openState: new Map(),
    usage: { input: 0, output: 0, cost: 0, n: 0 }, plan: null, planHidden: false,
  };
}

// ---------- DOM ----------
function mount(el) {
  const input = h("textarea", { id: "input", rows: 1, placeholder: "Message  ·  / for commands", spellcheck: "true" });
  ui = {
    el, input,
    empty: h("div", { class: "chat-empty" },
      h("div", { class: "ce-mark" }, icon("chat")),
      h("h2", {}, "No session open"),
      h("p", { class: "muted" }, "Pick a session on the left, or start a new one."),
      h("div", { class: "row" },
        h("button", { class: "btn primary", onclick: () => emit("new-session") }, icon("plus"), "New session"),
        h("button", { class: "btn ghost", onclick: () => emit("palette") }, icon("command"), "Command palette")),
      h("p", { class: "small muted kbd-hint" }, h("kbd", {}, "Ctrl"), "+", h("kbd", {}, "N"), " new session · ", h("kbd", {}, "Ctrl"), "+", h("kbd", {}, "K"), " palette · ", h("kbd", {}, "Ctrl"), "+", h("kbd", {}, "/"), " shortcuts")),
    badge: h("span", { class: "hx-badge" }),
    pcBadge: h("span", { class: "pc-badge hidden", title: "This session runs on the Windows PC" }, "PC"),
    title: h("div", { class: "ch-title" }),
    sub: h("div", { class: "ch-sub mono" }),
    usage: h("button", { class: "usage-meter hidden", title: "Tokens and cost reported by this session" }),
    model: h("button", { class: "model-chip", title: "Model (/model)", onclick: () => chooseModel() }),
    interrupt: h("button", { class: "btn small warn hidden", title: "Interrupt the running turn (Ctrl+.)", onclick: () => interrupt() }, icon("stop"), "Stop"),
    resume: h("button", { class: "btn small hidden", onclick: () => resume() }, icon("play"), "Resume"),
    items: h("div", { class: "items" }),
    pending: h("div", { class: "pending" }),
    live: h("div", { class: "live-state" }),
    jump: h("button", { class: "jump hidden", title: "Jump to latest", onclick: () => { chat.following = true; scrollToEnd(); } }, icon("arrowdown")),
    plan: h("div", { class: "plan-card hidden" }),
    slash: h("ul", { class: "slash hidden", role: "listbox" }),
    chips: h("div", { class: "chips" }),
  };
  ui.scroll = h("div", { class: "chat-scroll" }, h("div", { class: "chat-col" }, ui.items, ui.pending, ui.live));
  ui.chat = h("div", { class: "chat hidden" },
    h("header", { class: "chat-head" },
      h("div", { class: "ch-left" }, ui.badge, ui.pcBadge, h("div", { class: "ch-text" }, ui.title, ui.sub)),
      h("div", { class: "ch-right" }, ui.usage, ui.model, ui.interrupt, ui.resume,
        h("button", { class: "icon-btn", title: "Rename", onclick: () => rename() }, icon("pencil")),
        h("button", { class: "icon-btn", title: "Stop or delete", onclick: () => removeChat() }, icon("trash")),
        h("button", { class: "icon-btn", title: "Side panel (Ctrl+\\)", onclick: () => emit("toggle-panel") }, icon("panel")))),
    h("div", { class: "chat-body" }, ui.scroll, ui.jump),
    h("div", { class: "composer-wrap" },
      h("div", { class: "chat-col" }, ui.plan,
        h("div", { class: "composer" }, ui.slash, ui.chips,
          h("div", { class: "comp-row" },
            h("button", { class: "icon-btn", title: "Attach files", onclick: pickAttachments }, icon("attach")),
            input,
            h("button", { class: "send-btn", title: "Send (Enter)", onclick: () => send() }, icon("send")))))));
  el.append(ui.empty, ui.chat);

  ui.scroll.addEventListener("scroll", () => {
    const c = chat;
    if (!c) return;
    const s = ui.scroll;
    // A hidden view (display:none) reports scrollTop 0; that is not the user scrolling up.
    if (!s.clientHeight) return;
    const dist = s.scrollHeight - s.scrollTop - s.clientHeight;
    if (dist <= 24) c.following = true;
    else if (s.scrollTop < c.lastTop - 1) c.following = false;
    c.lastTop = s.scrollTop;
    ui.jump.classList.toggle("hidden", c.following);
  }, { passive: true });
  // <details> open state survives re-renders (toggle doesn't bubble; capture).
  ui.items.addEventListener("toggle", (e) => {
    const k = e.target.dataset && e.target.dataset.key;
    if (chat && k) chat.openState.set(k, e.target.open);
  }, true);
  ui.items.addEventListener("click", onItemsClick);
  // Late growth (images, fonts, expanding blocks) keeps a following chat pinned to the latest output.
  new ResizeObserver(() => { if (chat && chat.following && ui.scroll.clientHeight) scrollToEnd(); }).observe(ui.items);
  input.addEventListener("input", () => { autosize(); updateSlash(); });
  input.addEventListener("keydown", onComposerKey);
  input.addEventListener("blur", () => setTimeout(() => ui.slash.classList.add("hidden"), 120));
  on("setting", ({ k }) => { if (k === "rawTools" && chat) { chat.rowCache.clear(); chat.dirty = true; schedule(); } });
  on("sessions", (list) => {
    if (!chat) return;
    const s = list.find((x) => x.id === chat.id);
    if (s) { chat.session = { ...chat.session, ...s }; renderHead(); markSeen(chat.session); }
  });
  on("harnesses", () => chat && renderHead());
  // Captions rotate and the live trail pulses; one cheap tick for both.
  setInterval(() => {
    if (!chat || app.view !== "chats") return;
    for (const el of ui.items.querySelectorAll(".act-live .act-cap")) el.textContent = caption(el.dataset.kind);
  }, 1000);
}
// Coming back to the chat view always lands on the latest output.
function show() { if (chat) { jumpToLatest(); setTimeout(() => ui.input.focus(), 0); } }
function jumpToLatest() {
  if (!chat) return;
  chat.following = true;
  scrollToEnd();
  requestAnimationFrame(() => chat && chat.following && scrollToEnd());
}

// ---------- open / close ----------
export function openChat(s) {
  if (!ui) return;
  window.helmShowView("chats");
  if (chat && chat.id === s.id) { jumpToLatest(); ui.input.focus(); return; }
  closeChat();
  chat = newChatState(s);
  ui.empty.classList.add("hidden");
  ui.chat.classList.remove("hidden");
  ui.items.replaceChildren();
  ui.pending.replaceChildren();
  ui.chips.replaceChildren();
  ui.input.value = "";
  autosize();
  renderHead();
  renderPlan();
  connect();
  markSeen(s);
  const id = s.id;
  api("GET", `/sessions/${id}/commands`).then((r) => chat && chat.id === id && (chat.commands = r.commands || [])).catch(() => {});
  loadHarnesses().catch(() => {});
  emit("chat-open", chat);
  setTimeout(() => ui.input.focus(), 0);
}
export function closeChat() {
  if (!chat) return;
  chat.closed = true;
  if (chat.streamId) invoke("ws_close", { id: chat.streamId }).catch(() => {});
  clearTimeout(chat.retry);
  chat = null;
  if (ui) { ui.chat.classList.add("hidden"); ui.empty.classList.remove("hidden"); }
  emit("chat-close");
}

// ---------- stream ----------
function connect() {
  const c = chat;
  if (!c || c.closed || !app.unlocked) return;
  const gen = ++c.gen;
  c.streamId = null;
  invoke("ws_open", { sessionId: c.id, after: c.lastSeq })
    .then((sid) => {
      if (c.closed || gen !== c.gen) { invoke("ws_close", { id: sid }).catch(() => {}); return; }
      c.streamId = sid;
      const early = wsBuffer.get(sid) || [];
      wsBuffer.clear(); // frames from older, closed streams are never wanted
      early.forEach(onFrame);
    })
    .catch((e) => { setConn(false, e); retryLater(c); });
}
function retryLater(c) {
  if (c.closed || !app.unlocked) return;
  clearTimeout(c.retry);
  c.retry = setTimeout(connect, c.backoff);
  c.backoff = Math.min(c.backoff * 2, 15000);
  renderLive();
}
T.event.listen("ws", (e) => {
  const p = e.payload;
  if (!chat || chat.closed) return;
  if (chat.streamId == null) {
    if (!wsBuffer.has(p.id)) wsBuffer.set(p.id, []);
    wsBuffer.get(p.id).push(p);
    return;
  }
  if (p.id === chat.streamId) onFrame(p);
});
function onFrame(p) {
  const c = chat;
  if (!c) return;
  if (p.closed) { c.streamId = null; retryLater(c); return; }
  c.backoff = 1000;
  let ev;
  try { ev = JSON.parse(p.data); } catch { return; }
  if (ev.type === "ping" || ev.seq == null) return;
  apply(c, ev);
  schedule();
}

function addItem(c, item) {
  item.id = nextId++;
  item.v = 0;
  c.items.push(item);
  c.dirty = true;
  return item;
}
const touch = (c, it) => { it.v++; c.dirty = true; };

function apply(c, ev) {
  if (ev.seq <= c.lastSeq) return;
  c.lastSeq = ev.seq;
  switch (ev.type) {
    case "user":
      c.pending = c.pending.filter((p) => !((ev.client_id && p.client_id === ev.client_id) || (ev.queue_id && p.queue_id === ev.queue_id)));
      c.pendingDirty = true;
      addItem(c, { kind: "user", text: ev.text || "", attachments: ev.attachments || [], ts: ev.ts });
      break;
    case "queued": {
      let p = c.pending.find((x) => x.client_id && x.client_id === ev.client_id);
      if (!p) { p = { client_id: ev.client_id, text: ev.text || "" }; c.pending.push(p); }
      p.queue_id = ev.queue_id;
      p.state = "queued";
      c.pendingDirty = true;
      break;
    }
    case "dequeued":
      c.pending = c.pending.filter((p) => p.queue_id !== ev.queue_id && !(ev.client_id && p.client_id === ev.client_id));
      c.pendingDirty = true;
      break;
    case "assistant_delta": {
      let it = c.byMsg.get(ev.msg_id);
      if (!it) { it = addItem(c, { kind: "assistant", text: "" }); c.byMsg.set(ev.msg_id, it); }
      it.text += ev.text || "";
      touch(c, it);
      break;
    }
    case "assistant":
    case "thinking": {
      const key = ev.type === "assistant" ? ev.msg_id : `thinking:${ev.msg_id}`;
      let it = c.byMsg.get(key);
      if (!it) { it = addItem(c, { kind: ev.type, text: "" }); c.byMsg.set(key, it); }
      it.text = ev.text || "";
      touch(c, it);
      break;
    }
    case "tool_call": {
      const it = addItem(c, { kind: "tool", name: ev.name || "tool", input: ev.input || "", output: null, isError: false, seq: ev.seq });
      c.byCall.set(ev.call_id, it);
      const plan = todoPlan(it);
      if (plan) { c.plan = plan; c.planHidden = false; c.planDirty = true; }
      c.toolsDirty = true;
      break;
    }
    case "tool_result": {
      let it = c.byCall.get(ev.call_id);
      if (!it) it = addItem(c, { kind: "tool", name: "tool", input: "", output: null });
      it.output = ev.output || "";
      it.isError = !!ev.is_error;
      touch(c, it);
      c.toolsDirty = true;
      break;
    }
    case "status":
      c.session.state = ev.state;
      if (ev.state === "exited") addItem(c, { kind: "line", cls: "exited", text: `Session exited${ev.detail ? `: ${ev.detail}` : ""}` });
      c.headDirty = true;
      c.dirty = true; // live/finished runs change shape
      break;
    case "usage":
      c.usage.input += Number(ev.input_tokens) || 0;
      c.usage.output += Number(ev.output_tokens) || 0;
      c.usage.cost += Number(ev.cost_usd) || 0;
      c.usage.n++;
      c.headDirty = true;
      break;
    case "error":
      addItem(c, { kind: "line", cls: "error", text: ev.text || "error" });
      break;
    case "system":
      addItem(c, { kind: "line", cls: "system", text: ev.text || "" });
      break;
  }
}

// ---------- rendering ----------
let raf = false;
function schedule() {
  if (raf) return;
  raf = true;
  requestAnimationFrame(() => { raf = false; flush(); });
}
function flush() {
  const c = chat;
  if (!c) return;
  if (c.dirty) { c.dirty = false; renderRows(c); }
  if (c.pendingDirty) { c.pendingDirty = false; renderPending(); }
  if (c.headDirty) { c.headDirty = false; renderHead(); }
  if (c.planDirty) { c.planDirty = false; renderPlan(); }
  if (c.toolsDirty) { c.toolsDirty = false; emit("chat-tools", c); }
  if (c.following) scrollToEnd();
}
function scrollToEnd() {
  const s = ui.scroll;
  s.scrollTop = s.scrollHeight;
  if (chat) chat.lastTop = s.scrollTop;
  ui.jump.classList.add("hidden");
}

/** Group consecutive tool calls into activity runs (unless raw mode). */
function buildRows(c) {
  const raw = settings.get("rawTools");
  const rows = [];
  let run = null, buf = [];
  const flushRun = () => { if (run) rows.push(run); run = null; };
  for (const it of c.items) {
    if (raw) { rows.push({ key: `i${it.id}`, item: it }); continue; }
    if (it.kind === "tool") {
      if (run) run.items.push(...buf, it);
      else { rows.push(...buf.map((b) => ({ key: `i${b.id}`, item: b }))); run = { key: `activity-${it.id}`, run: true, items: [it], tools: [] }; }
      buf = [];
      run.tools.push(it);
    } else if (it.kind === "thinking" && run) {
      buf.push(it);
    } else {
      flushRun();
      rows.push(...buf.map((b) => ({ key: `i${b.id}`, item: b })));
      buf = [];
      rows.push({ key: `i${it.id}`, item: it });
    }
  }
  flushRun();
  rows.push(...buf.map((b) => ({ key: `i${b.id}`, item: b })));
  // Live = a turn is running and this run is the last row (thinking aside).
  const busy = c.session.state === "running" || c.session.state === "starting";
  for (let i = rows.length - 1; i >= 0; i--) {
    const r = rows[i];
    if (r.run) { r.live = busy; break; }
    if (r.item.kind !== "thinking") break;
  }
  if (raw) { const last = rows[rows.length - 1]; if (last && last.item.kind === "tool") last.live = busy; }
  return rows;
}
function rowSig(r, c) {
  if (r.run) return `${r.items.map((i) => `${i.id}.${i.v}`).join(",")}|${r.live ? 1 : 0}|${c.expanded.has(r.key) ? 1 : 0}`;
  return `${r.item.v}|${r.live ? 1 : 0}`;
}
function renderRows(c) {
  const rows = buildRows(c);
  const keep = new Set();
  let prev = null;
  for (const r of rows) {
    keep.add(r.key);
    const sig = rowSig(r, c);
    let ent = c.rowCache.get(r.key);
    if (!ent || ent.sig !== sig) {
      const el = r.run ? renderRun(c, r) : renderItem(c, r.item, r.live);
      if (ent && ent.el.parentNode) ent.el.replaceWith(el);
      ent = { sig, el };
      c.rowCache.set(r.key, ent);
    }
    const want = prev ? prev.nextSibling : ui.items.firstChild;
    if (want !== ent.el) ui.items.insertBefore(ent.el, want);
    prev = ent.el;
  }
  for (const [k, ent] of c.rowCache) if (!keep.has(k)) { ent.el.remove(); c.rowCache.delete(k); }
  renderLive();
}

function renderItem(c, it, live = false) {
  switch (it.kind) {
    case "user":
      return h("div", { class: "msg user" },
        h("div", { class: "bubble md", html: md(it.text) }),
        it.attachments.length ? h("div", { class: "atts" }, it.attachments.map((a) => h("span", { class: "chip", title: a }, fileGlyph(a), a.split("/").pop()))) : null);
    case "assistant":
      return h("div", { class: "msg assistant md", html: md(it.text) });
    case "thinking": {
      const key = `t${it.id}`;
      const d = h("details", { class: "thinking", "data-key": key }, h("summary", {}, icon("bolt"), "Thinking", icon("chevron", "tb-chev")), h("div", { class: "think-body md", html: md(it.text) }));
      if (c.openState.get(key)) d.open = true;
      return d;
    }
    case "tool":
      return toolBlockKept(c, it, live);
    default:
      return h("div", { class: `line ${it.cls}` }, it.text);
  }
}
function toolBlockKept(c, it, live) {
  const key = String(it.id);
  const el = toolBlock(it, { live, open: c.openState.has(key) ? c.openState.get(key) : null });
  el.dataset.key = key;
  const tb = h("div", { class: "msg tool" }, el);
  // Edits link to the side panel's Changes tab.
  const edits = editsOf(it);
  if (edits.length && edits[0].path) {
    el.querySelector("summary").append(h("button", { class: "linkbtn small tb-open", title: "Show in the Changes panel", onclick: (e) => { e.preventDefault(); e.stopPropagation(); emit("show-change", edits[0].path); } }, "Changes"));
  }
  return tb;
}

function renderRun(c, r) {
  const tools = r.tools;
  const last = tools[tools.length - 1];
  if (r.live) {
    const kind = toolKind(last.name);
    return h("div", { class: "activity act-live" },
      h("div", { class: "act-stage" }, scene(kind)),
      h("div", { class: "act-info" },
        h("div", { class: "act-cap", "data-kind": kind }, caption(kind)),
        h("div", { class: "act-detail mono" }, oneLine(last) || last.name),
        trail(tools, true)),
      h("button", { class: "linkbtn small act-peek", onclick: () => toggleRun(c, r.key) }, c.expanded.has(r.key) ? "Hide steps" : "Show steps"),
      c.expanded.has(r.key) ? h("div", { class: "act-items" }, r.items.map((it) => renderItem(c, it, it === last))) : null);
  }
  const bad = tools.some((t) => t.isError);
  const open = c.expanded.has(r.key);
  const files = new Set(tools.flatMap((t) => editsOf(t).map((e) => e.path)).filter(Boolean));
  return h("div", { class: `activity act-done ${open ? "open" : ""}` },
    h("button", { class: "act-fold", "aria-expanded": open ? "true" : "false", onclick: () => toggleRun(c, r.key) },
      h("span", { class: `act-ico ${bad ? "bad" : ""}` }, icon(bad ? "warn" : "check")),
      h("span", { class: "act-sum" }, stepSummary(tools), files.size ? h("span", { class: "muted" }, ` · ${files.size} file${files.size > 1 ? "s" : ""} changed`) : null),
      trail(tools, false),
      icon("chevron", "act-chev")),
    open ? h("div", { class: "act-items" }, r.items.map((it) => renderItem(c, it, false))) : null);
}
function toggleRun(c, key) {
  if (c.expanded.has(key)) c.expanded.delete(key); else c.expanded.add(key);
  c.dirty = true;
  const keepFollow = c.following;
  c.following = false;
  flush();
  c.following = keepFollow;
}

function onItemsClick(e) {
  const a = e.target.closest("a");
  if (a) {
    e.preventDefault();
    const href = (a.dataset.href || a.getAttribute("href") || "").replace(/&amp;/g, "&");
    if (href) { navigator.clipboard.writeText(href); toast("Link copied"); }
    return;
  }
  const cp = e.target.closest("[data-copy]");
  if (cp) {
    const code = cp.closest(".code");
    const text = code ? code.querySelector("code").textContent : "";
    navigator.clipboard.writeText(text);
    toast("Copied");
  }
}

function renderPending() {
  const c = chat;
  ui.pending.replaceChildren(...c.pending.map((p) =>
    h("div", { class: `msg user pending ${p.state || "sending"}` },
      h("div", { class: "bubble md", html: md(p.text || (p.attachments && p.attachments.length ? `(${p.attachments.length} attachment${p.attachments.length > 1 ? "s" : ""})` : "")) }),
      h("div", { class: "pending-meta" },
        p.state === "failed" ? [
          h("span", { class: "err" }, "Not sent"),
          h("button", { class: "linkbtn", onclick: () => sendPending(p) }, "Retry"),
          h("button", { class: "linkbtn", onclick: () => { c.pending = c.pending.filter((x) => x !== p); renderPending(); } }, "Discard"),
        ] : p.state === "queued" ? [
          h("span", {}, "Queued"),
          h("button", { class: "linkbtn", onclick: () => api("DELETE", `/sessions/${c.id}/queue/${p.queue_id}`).catch(fail) }, "Cancel"),
        ] : h("span", {}, c.session.state === "starting" ? "Reconnecting…" : "Sending…")))));
}

// Typing dots while a turn runs (and no activity scene already shows it);
// "Reconnecting to X…" while helmd revives a dead runner.
let lastLive = null;
function renderLive() {
  const c = chat;
  if (!c) return;
  const state = c.session.state;
  const rc = U.reconnectText(state, hstyle(c.session.harness)[1]);
  const lastRow = ui.items.lastElementChild;
  const sceneShowing = lastRow && lastRow.classList.contains("act-live");
  const offline = c.streamId == null && c.gen > 0 && c.backoff > 1000;
  ui.live.replaceChildren(...[
    rc ? h("div", { class: "reconnect" }, h("span", { class: "spinner" }), rc) : null,
    offline && !rc ? h("div", { class: "reconnect" }, h("span", { class: "spinner" }), "Stream disconnected, reconnecting…") : null,
    state === "running" && !sceneShowing ? h("div", { class: "typing" }, h("i"), h("i"), h("i")) : null].filter(Boolean));
  if (state !== lastLive && c.pending.some((p) => p.state === "sending")) renderPending();
  lastLive = state;
}

function renderHead() {
  const c = chat;
  if (!c || !ui) return;
  const s = c.session;
  const [color, name] = hstyle(s.harness);
  ui.badge.textContent = name;
  ui.badge.style.setProperty("--hx", color);
  ui.pcBadge.classList.toggle("hidden", !isPcSession(s));
  ui.title.textContent = s.title || s.id;
  ui.title.title = s.id;
  ui.sub.textContent = [tilde(s.cwd), s.profile, s.permission].filter(Boolean).join(" · ");
  const hx = harnessOf(s.harness);
  const switchable = !!(hx && hx.models && hx.models.length);
  ui.model.replaceChildren(icon("cpu"), h("span", {}, s.model || (hx && hx.default_model) || "default"), ...(switchable ? [icon("down")] : []));
  ui.model.disabled = !switchable;
  ui.model.classList.toggle("fixed", !switchable);
  ui.interrupt.classList.toggle("hidden", s.state !== "running");
  ui.resume.classList.toggle("hidden", s.state !== "exited");
  const u = c.usage;
  ui.usage.classList.toggle("hidden", !u.n);
  if (u.n) {
    ui.usage.replaceChildren(icon("pulse"), h("span", { class: "num" }, `${kfmt(u.input)} in`), h("span", { class: "num" }, `${kfmt(u.output)} out`), u.cost ? h("span", { class: "num cost" }, `$${u.cost < 10 ? u.cost.toFixed(3) : u.cost.toFixed(2)}`) : "");
    ui.usage.title = `${u.n} usage report${u.n > 1 ? "s" : ""}: ${u.input.toLocaleString()} input + ${u.output.toLocaleString()} output tokens${u.cost ? `, $${u.cost.toFixed(4)}` : ""}`;
  }
  renderLive();
}

// To-do plan from the latest TodoWrite / update_plan call.
function renderPlan() {
  const c = chat;
  const p = c && c.plan;
  ui.plan.classList.toggle("hidden", !p || c.planHidden);
  if (!p) return;
  const done = p.filter((t) => t.status === "completed").length;
  const cur = p.find((t) => t.status === "in_progress");
  const open = c.planOpen ?? done < p.length;
  ui.plan.replaceChildren(
    h("div", { class: "plan-head", onclick: () => { c.planOpen = !open; renderPlan(); } },
      icon("todo"), h("b", {}, "Plan"), h("span", { class: "muted num" }, `${done}/${p.length} done`),
      cur && !open ? h("span", { class: "plan-cur" }, cur.active || cur.text) : null,
      h("span", { class: "plan-bar" }, h("i", { style: { transform: `scaleX(${done / p.length})` } })),
      icon(open ? "down" : "chevron", "plan-chev"),
      h("button", { class: "icon-btn small", title: "Hide plan", onclick: (e) => { e.stopPropagation(); c.planHidden = true; renderPlan(); } }, icon("x"))),
    ...(open ? [planList(p)] : []));
}

// ---------- actions ----------
export async function interrupt() { if (chat) api("POST", `/sessions/${chat.id}/interrupt`).then(() => toast("Interrupt sent")).catch(fail); }
async function resume() {
  if (!chat) return;
  try { chat.session = await api("POST", `/sessions/${chat.id}/resume`); renderHead(); toast("Resuming…"); } catch (e) { fail(e); }
}
export async function rename() {
  if (!chat) return;
  const t = await ask("Rename session", "Title", chat.session.title || "");
  if (!t || !t.trim()) return;
  try { chat.session = await api("PATCH", `/sessions/${chat.id}`, { title: t.trim() }); renderHead(); refreshSessions(); } catch (e) { fail(e); }
}
export async function removeChat(s = chat && chat.session) {
  if (!s) return;
  const r = await modal("Stop or delete?", h("p", {}, `"${s.title || s.id}": stopping kills its tmux runner and keeps the history; deleting also removes the files.`), [
    { label: "Cancel", result: null }, { label: "Stop only", kind: "warn", result: "stop" }, { label: "Delete", kind: "danger", result: "purge" },
  ]);
  if (!r) return;
  try {
    await api("DELETE", `/sessions/${s.id}${r === "purge" ? "?purge=1" : ""}`);
    if (r === "purge" && chat && chat.id === s.id) closeChat();
    toast(r === "purge" ? "Deleted" : "Stopped");
    refreshSessions();
  } catch (e) { fail(e); }
}

// ---------- composer ----------
function autosize() {
  const i = ui.input;
  i.style.height = "auto";
  i.style.height = `${Math.min(260, i.scrollHeight)}px`;
}
export function focusComposer() { if (chat && ui) ui.input.focus(); }

function onComposerKey(e) {
  const sl = ui.slash;
  const open = !sl.classList.contains("hidden");
  if (open) {
    const opts = [...sl.querySelectorAll("li[data-val]")];
    let i = opts.findIndex((o) => o.classList.contains("sel"));
    if (e.key === "ArrowDown" || e.key === "ArrowUp") {
      e.preventDefault();
      if (opts[i]) opts[i].classList.remove("sel");
      i = (i + (e.key === "ArrowDown" ? 1 : -1) + opts.length) % opts.length;
      opts[i].classList.add("sel");
      opts[i].scrollIntoView({ block: "nearest" });
      return;
    }
    if (e.key === "Tab" && opts[i]) { e.preventDefault(); pickSlash(opts[i].dataset.val); return; }
    if (e.key === "Escape") { e.preventDefault(); e.stopPropagation(); sl.classList.add("hidden"); return; }
    // Enter picks the highlighted option unless the input already says it.
    if (e.key === "Enter" && !e.shiftKey && opts[i] && ui.input.value.trim() !== opts[i].dataset.val.trim()) { e.preventDefault(); pickSlash(opts[i].dataset.val); return; }
  }
  if (e.key === "Enter" && !e.shiftKey && !e.isComposing) { e.preventDefault(); send(); }
}

const CMD_HELP = {
  model: "Switch model", compact: "Summarise the conversation to free context", context: "Show context window usage",
  cost: "Token usage and cost so far", init: "Write a CLAUDE.md for this folder", review: "Review the current changes",
  "security-review": "Security review of pending changes", clear: "Start a fresh conversation", help: "List commands",
  memory: "Edit memory files", agents: "Manage subagents", mcp: "MCP server status", status: "Session status",
  permissions: "Show permission rules", resume: "Resume an earlier conversation", usage: "Plan usage limits",
};
function slashCommands() {
  const c = chat;
  if (!c) return [];
  const names = [...(c.commands || [])];
  const hx = harnessOf(c.session.harness);
  if (hx && hx.models && hx.models.length && !names.includes("model")) names.unshift("model");
  return [...new Set(names)];
}
// Prefix matches first, then word-start, then anywhere in the name.
function rankMatch(name, q) {
  const n = name.toLowerCase();
  if (!q) return 1;
  if (n.startsWith(q)) return 3;
  if (n.split(/[-_:]/).some((w) => w.startsWith(q))) return 2;
  return n.includes(q) ? 1 : 0;
}
function updateSlash() {
  const sl = ui.slash;
  const c = chat;
  const hide = () => sl.classList.add("hidden");
  if (!c) return hide();
  const v = ui.input.value;
  let rows = [], title = "Commands";
  const arg = v.match(/^\/model\s+(\S*)$/);
  const cmd = v.match(/^\/(\S*)$/);
  if (arg) {
    const hx = harnessOf(c.session.harness);
    if (!hx || !hx.models || !hx.models.length) return hide();
    const q = arg[1].toLowerCase();
    title = `Models · ${hx.name}`;
    rows = ["default", ...hx.models].map((m) => [m, rankMatch(m, q)]).filter(([, r]) => r).sort((x, y) => y[1] - x[1])
      .map(([m]) => ({ val: `/model ${m}`, label: m, desc: m === "default" ? hx.default_model || "" : "", cur: (c.session.model || "default") === m }));
  } else if (cmd) {
    const q = cmd[1].toLowerCase();
    rows = slashCommands().map((n) => [n, rankMatch(n, q)]).filter(([, r]) => r).sort((x, y) => y[1] - x[1])
      .map(([n]) => ({ val: `/${n} `, label: `/${n}`, desc: CMD_HELP[n] || "" }));
  } else return hide();
  if (!rows.length) return hide();
  sl.replaceChildren(h("li", { class: "slash-head" }, title, h("span", {}, "↑↓ move · Tab complete · Esc")),
    ...rows.slice(0, 60).map((r, j) => h("li", { class: `${j === 0 ? "sel" : ""}${r.cur ? " cur" : ""}`, "data-val": r.val, onmousedown: (e) => { e.preventDefault(); pickSlash(r.val); } },
      h("span", { class: "slash-name mono" }, r.label), r.desc ? h("span", { class: "slash-desc" }, r.desc) : null, r.cur ? icon("check", "mp-check") : null)));
  sl.classList.remove("hidden");
}
function pickSlash(val) {
  ui.input.value = val;
  ui.slash.classList.add("hidden");
  ui.input.focus();
  autosize();
  updateSlash(); // "/model " opens the model list straight away
}

export async function send() {
  const c = chat;
  if (!c) return;
  const text = ui.input.value.trim();
  if (!text && !c.attachments.length) return;
  // /model on harnesses without a native /model goes through helmd's PATCH;
  // Claude takes /model itself (and accepts ids outside the short list).
  const mm = !c.attachments.length && text.match(/^\/model(?:\s+(\S+))?$/);
  if (mm && (c.session.harness !== "claude" || !mm[1])) {
    ui.input.value = ""; autosize(); ui.slash.classList.add("hidden");
    if (!mm[1]) chooseModel(); else setModel(mm[1] === "default" ? "" : mm[1]);
    return;
  }
  if (c.uploading) { toast("Wait for the upload to finish"); return; }
  const p = { client_id: cid(), text, attachments: c.attachments.map((a) => a.path), state: "sending" };
  c.pending.push(p);
  c.attachments = [];
  renderChips();
  ui.input.value = "";
  autosize();
  ui.slash.classList.add("hidden");
  c.following = true;
  renderPending();
  scrollToEnd();
  sendPending(p);
}
async function sendPending(p) {
  const c = chat;
  p.state = "sending";
  renderPending();
  try {
    // A dead runner is revived on send (helmd waits up to 30s), so allow 120s.
    const r = await api("POST", `/sessions/${c.id}/messages`, { text: p.text, attachments: p.attachments, client_id: p.client_id }, 120);
    if (r && r.queued && p.state === "sending") p.state = "queued";
    if (r && r.revived && chat === c && c.session.state === "exited") { c.session.state = "starting"; renderHead(); }
  } catch (e) {
    p.state = "failed";
    fail(e);
  }
  if (chat === c) renderPending();
}

// ---------- attachments ----------
function renderChips() {
  const c = chat;
  if (!c) { ui.chips.replaceChildren(); return; }
  const gl = (name) => h("span", { class: "chip-icon" }, fileGlyph(name, false));
  ui.chips.replaceChildren(
    ...c.attachments.map((a) => h("span", { class: "chip" }, gl(a.name), a.name,
      h("button", { class: "x", title: "Remove", onclick: () => { c.attachments = c.attachments.filter((x) => x !== a); renderChips(); } }, "×"))),
    ...c.uploads.map((u) => h("span", { class: `chip ${u.state}`, title: u.error || "" },
      u.state === "busy" ? h("span", { class: "chip-ring", style: { "--p": `${u.pct || 0}` } }) : gl(u.name),
      u.name,
      u.state === "busy" ? h("span", { class: "chip-pct num" }, `${Math.round(u.pct || 0)}%`) : null,
      u.state === "failed" ? h("button", { class: "linkbtn", onclick: () => uploadOne(c, u) }, "Retry") : null,
      h("button", { class: "x", title: u.state === "busy" ? "Cancel" : "Remove", onclick: () => {
        if (u.state === "busy" && u.tid) invoke("cancel_transfer", { id: u.tid }).catch(() => {});
        else { c.uploads = c.uploads.filter((x) => x !== u); renderChips(); }
      } }, "×"))));
}
async function uploadOne(c, u) {
  u.state = "busy"; u.pct = 0; u.error = "";
  c.uploading++;
  renderChips();
  try {
    const fields = { session_id: c.id };
    const run = u.file ? (tid) => uploadBytes(u.file, "/upload", fields, tid) : (tid) => invoke("upload", { endpoint: "/upload", localPath: u.path, fields, transfer: tid });
    const r = await runTransfer("up", u.name, run, null, (t) => {
      u.tid = t.id; u.pct = transferPct(t);
      if (chat === c) renderChips();
    });
    c.uploads = c.uploads.filter((x) => x !== u);
    c.attachments.push({ name: u.name, path: r.path });
  } catch (e) {
    if (isCancel(e)) c.uploads = c.uploads.filter((x) => x !== u);
    else { u.state = "failed"; u.error = String(e); }
  }
  c.uploading--;
  if (chat === c) renderChips();
}
export async function attachPaths(paths) {
  const c = chat;
  if (!c || !paths || !paths.length) return;
  const ups = paths.map((path) => ({ path, name: path.split(/[\\/]/).pop(), state: "busy", pct: 0 }));
  c.uploads.push(...ups);
  await Promise.all(ups.map((u) => uploadOne(c, u)));
}
/** Pasted files (contents, no path): upload their bytes as attachments. */
export async function attachFiles(files) {
  const c = chat;
  if (!c || !files || !files.length) return;
  const ups = files.map((file) => ({ file, name: file.name, state: "busy", pct: 0 }));
  c.uploads.push(...ups);
  await Promise.all(ups.map((u) => uploadOne(c, u)));
}
async function pickAttachments() {
  const picked = await T.dialog.open({ multiple: true, directory: false, title: "Attach files" });
  if (picked) attachPaths(Array.isArray(picked) ? picked : [picked]);
}

// ---------- models ----------
// Searchable model list (Venice alone exposes 100+). Every term must match.
export function modelPicker(hx, current, onPick) {
  const models = hx.models || [];
  const q = h("input", { class: "mp-q", placeholder: models.length > 8 ? `Search ${models.length} models` : "Filter models", spellcheck: "false", autocomplete: "off" });
  const list = h("ul", { class: "mp-list", role: "listbox" });
  let value = current || "", hits = [], sel = 0;
  const all = [{ id: "", label: "Default", hint: hx.default_model || "harness default" }, ...models.map((m) => ({ id: m, label: m }))];
  const render = (scroll = true) => {
    const terms = q.value.trim().toLowerCase().split(/\s+/).filter(Boolean);
    hits = all.filter((o) => terms.every((t) => `${o.label} ${o.hint || ""}`.toLowerCase().includes(t)));
    sel = Math.max(0, Math.min(sel, hits.length - 1));
    list.replaceChildren(...hits.map((o, i) => h("li", {
      class: `mp-opt${i === sel ? " sel" : ""}${o.id === value ? " cur" : ""}`, role: "option",
      onmousedown: (e) => { e.preventDefault(); choose(o.id); }, onmousemove: () => { if (sel !== i) { sel = i; render(false); } },
    }, h("span", { class: "mp-name mono" }, o.label), o.hint ? h("span", { class: "mp-hint" }, o.hint) : null, o.id === value ? icon("check", "mp-check") : null)));
    if (!hits.length) list.append(h("li", { class: "mp-none" }, "No model matches"));
    if (scroll) { const el = list.children[sel]; if (el) el.scrollIntoView({ block: "nearest" }); }
  };
  const choose = (id) => { value = id; render(false); if (onPick) onPick(id); };
  q.addEventListener("input", () => { sel = 0; render(); });
  q.addEventListener("keydown", (e) => {
    if (e.key === "ArrowDown" || e.key === "ArrowUp") { e.preventDefault(); sel = (sel + (e.key === "ArrowDown" ? 1 : -1) + hits.length) % Math.max(hits.length, 1); render(); }
    else if (e.key === "Enter") { e.preventDefault(); if (hits[sel]) choose(hits[sel].id); }
  });
  sel = Math.max(0, all.findIndex((o) => o.id === value));
  render();
  return { el: h("div", { class: "mp" }, q, list), get value() { return value; }, focus: () => q.focus() };
}
// claude switches live, other long-lived runners restart with --resume,
// codex picks it up on the next turn. helmd decides.
async function setModel(model) {
  const c = chat;
  if (!c) return;
  try {
    c.session = await api("PATCH", `/sessions/${c.id}`, { model: model || null }, 60);
    if (chat === c) renderHead();
    toast(`Model: ${model || "default"}`, "good");
    refreshSessions();
  } catch (e) {
    fail(String(e).includes("409") || /turn is running/.test(String(e)) ? "A turn is running. Stop it or wait, then switch model." : e);
  }
}
export async function chooseModel() {
  const c = chat;
  if (!c) return;
  let hx;
  try { await loadHarnesses(); hx = harnessOf(c.session.harness); } catch (e) { fail(e); return; }
  if (!hx || !(hx.models && hx.models.length)) { toast(`${hstyle(c.session.harness)[1]} has a fixed model`); return; }
  const note = c.session.harness === "claude" ? "Switches in place; the conversation continues."
    : U.LONG_LIVED.includes(c.session.harness) ? "The runner restarts and resumes this conversation on the new model."
    : "Applies from your next message.";
  const picked = await modal(`Model · ${hx.name}`, (close) => h("div", { class: "form" },
    modelPicker(hx, c.session.model || "", (id) => close({ id })).el,
    h("p", { class: "small muted" }, note)), [{ label: "Cancel", result: null }]);
  if (picked && picked.id !== (c.session.model || "")) await setModel(picked.id);
}

registerView("chats", { mount, show, hide() {} });

provideCommands(() => chat ? [
  { group: "Session", title: "Switch model…", hint: "/model", run: chooseModel },
  { group: "Session", title: "Rename session…", run: rename },
  chat.session.state === "running" ? { group: "Session", title: "Interrupt turn", hint: "Ctrl+.", run: interrupt } : null,
  chat.session.state === "exited" ? { group: "Session", title: "Resume session", run: resume } : null,
  { group: "Session", title: "Stop or delete session…", run: () => removeChat() },
  { group: "Session", title: "Attach files…", run: pickAttachments },
  { group: "Session", title: "Copy session id", hint: chat.id, run: () => { navigator.clipboard.writeText(chat.id); toast("Copied"); } },
].filter(Boolean) : []);
