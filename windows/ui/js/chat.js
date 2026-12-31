// The chat pane: history loading (tail + paging back), the live event stream,
// streaming text, the live status card, tool chips and activity runs, usage
// meter, plan card and the composer.
//
// Rendering model: rows are keyed and cached (rowCache) and only rebuilt when
// their signature changes. Streaming assistant text never goes through that
// path: deltas land in item.text, and a requestAnimationFrame pump reveals it
// at display rate into the one live message, re-parsing only the unfinished
// last block. History is static; only the live message and the status card
// animate.
import {
  T, invoke, api, h, put, icon, md, U, enc, toast, fail, modal, ask, kfmt, cid, tilde, hstyle, when, whenLong, clock, contextMenu,
  app, on, emit, settings, registerView, provideCommands, runTransfer, transferPct, isCancel, fileGlyph, isPcSession, uploadBytes, reducedMotion,
} from "./core.js";
import { store, loadHarnesses, harnessOf, refreshSessions, setConn, markSeen, modelsOf, modelName, refreshUsage, noteUsage } from "./sessions.js";
import { toolKind, oneLine, caption, scene, trail, stepSummary, toolBlock, toolChip, todoPlan, editsOf, planList, activityPhrase, idlePhrase, KIND_ICON } from "./tools.js";
import { highlight, langOf } from "./highlight.js";

let chat = null; // current chat state
const wsBuffer = new Map(); // frames that arrive before ws_open resolves
let ui = null; // DOM refs, built on mount
let nextId = 1;
// Raw events per history page. compact=1 merges a reply's streaming deltas
// (often hundreds per message) into one, so a page is far fewer rows than this.
const PAGE = 500;

export const currentChat = () => chat;

function newChatState(s) {
  return {
    id: s.id, session: s, lastSeq: 0, items: [], byMsg: new Map(), byCall: new Map(),
    pending: [], attachments: [], uploads: [], uploading: 0, streamId: null, gen: 0, backoff: 1000, closed: false,
    dirty: false, toolsDirty: false, pendingDirty: false, following: true, lastTop: 0, commands: null,
    rowCache: new Map(), expanded: new Set(), openState: new Map(), openChips: new Set(),
    usage: { input: 0, output: 0, cost: 0, n: 0 }, plan: null, planHidden: false,
    loading: true, hasMore: false, oldest: 0, loadingOlder: false, replaying: false,
    streaming: new Set(), turnStart: 0, turnTools: 0, doneAt: 0, unseen: false, bump: false, timers: [], connState: "wait",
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
    conn: h("span", { class: "conn-dot wait", title: "Connecting…" }),
    title: h("div", { class: "ch-title" }),
    cat: h("button", { class: "cat-chip hidden", title: "Category (click to change)", onclick: (e) => chooseCategory(e) }),
    sub: h("div", { class: "ch-sub" }),
    usage: h("span", { class: "usage-meter hidden" }),
    model: h("button", { class: "model-chip", title: "Model (/model)", onclick: () => chooseModel() }),
    interrupt: h("button", { class: "btn small warn hidden", title: "Interrupt the running turn (Ctrl+.)", onclick: () => interrupt() }, icon("stop"), "Stop"),
    resume: h("button", { class: "btn small hidden", onclick: () => resume() }, icon("play"), "Resume"),
    top: h("div", { class: "chat-top" }),
    items: h("div", { class: "items" }),
    pending: h("div", { class: "pending" }),
    banner: h("div", { class: "live-banner" }),
    jump: h("button", { class: "jump hidden", title: "Jump to latest", onclick: () => jumpToLatest() }),
    plan: h("div", { class: "plan-card hidden" }),
    slash: h("ul", { class: "slash hidden", role: "listbox" }),
    chips: h("div", { class: "chips" }),
  };
  ui.card = buildCard();
  ui.col = h("div", { class: "chat-col" }, ui.top, ui.items, ui.pending, ui.banner, ui.card.el);
  ui.scroll = h("div", { class: "chat-scroll" }, ui.col);
  ui.compWrap = h("div", { class: "composer-wrap" },
    h("div", { class: "chat-col" }, ui.plan,
      h("div", { class: "composer" }, ui.slash, ui.chips,
        h("div", { class: "comp-row" },
          h("button", { class: "icon-btn", title: "Attach files", onclick: pickAttachments }, icon("attach")),
          h("button", { class: "icon-btn", title: "Commands (/)", onmousedown: (e) => e.preventDefault(), onclick: () => toggleCommands() }, icon("command")),
          input,
          h("button", { class: "send-btn", title: "Send (Enter)", onclick: () => send() }, icon("send"))))));
  ui.body = h("div", { class: "chat-body" }, ui.scroll, ui.jump, ui.compWrap);
  ui.chat = h("div", { class: "chat hidden" },
    h("header", { class: "chat-head" },
      h("div", { class: "ch-left" }, ui.badge, ui.pcBadge,
        h("div", { class: "ch-text" }, h("div", { class: "ch-line" }, ui.conn, ui.title, ui.cat), ui.sub)),
      h("div", { class: "ch-right" }, ui.usage, ui.model, ui.interrupt, ui.resume,
        h("button", { class: "icon-btn roomy", title: "Rename", onclick: () => rename() }, icon("pencil")),
        h("button", { class: "icon-btn roomy", title: "Stop or delete", onclick: () => removeChat() }, icon("trash")),
        h("button", { class: "icon-btn", title: "Side panel (Ctrl+\\)", onclick: () => emit("toggle-panel") }, icon("panel")))),
    ui.body);
  el.append(ui.empty, ui.chat);

  ui.scroll.addEventListener("scroll", onScroll, { passive: true });
  // The composer floats over the transcript (glass); keep the last line clear of it.
  new ResizeObserver(() => ui.body.style.setProperty("--comp-h", `${ui.compWrap.offsetHeight}px`)).observe(ui.compWrap);
  // <details> open state survives re-renders (toggle doesn't bubble; capture).
  ui.items.addEventListener("toggle", (e) => {
    const k = e.target.dataset && e.target.dataset.key;
    if (chat && k) chat.openState.set(k, e.target.open);
  }, true);
  ui.items.addEventListener("click", onItemsClick);
  ui.top.addEventListener("click", (e) => { if (e.target.closest("[data-older]") && chat) loadOlder(chat); });
  // Late growth (images, fonts, expanding blocks, the status card) keeps a following chat pinned.
  new ResizeObserver(() => { if (chat && chat.following && ui.scroll.clientHeight) scrollToEnd(); }).observe(ui.col);
  input.addEventListener("input", () => { autosize(); updateSlash(); });
  input.addEventListener("keydown", onComposerKey);
  input.addEventListener("blur", () => setTimeout(() => ui.slash.classList.add("hidden"), 120));
  on("setting", ({ k }) => { if (k === "rawTools" && chat) { chat.rowCache.clear(); ui.items.replaceChildren(); chat.dirty = true; schedule(); } });
  on("sessions", (list) => {
    const c = chat;
    if (!c) return;
    const s = list.find((x) => x.id === c.id);
    if (!s) return;
    // The list is polled; the stream is newer. A list fetched before the last
    // event must not flip the state back (that left chats stuck on "running").
    const stale = (s.last_seq || 0) < c.lastSeq;
    c.session = { ...c.session, ...s, ...(stale ? { state: c.session.state } : {}) };
    renderHead();
    markSeen(c.session);
  });
  on("harnesses", () => chat && renderHead());
  on("usage", () => chat && renderHead());
  // One cheap tick: elapsed time, rotating phrases. Paused while hidden.
  setInterval(() => { if (chat && app.view === "chats" && !document.hidden) renderCard(); }, 500);
  document.addEventListener("visibilitychange", () => document.body.classList.toggle("app-hidden", document.hidden));
}

function onScroll() {
  const c = chat;
  if (!c) return;
  const s = ui.scroll;
  // A hidden view (display:none) reports scrollTop 0; that is not the user scrolling up.
  if (!s.clientHeight) return;
  const dist = s.scrollHeight - s.scrollTop - s.clientHeight;
  if (dist <= 32) { c.following = true; c.unseen = false; }
  else if (s.scrollTop < c.lastTop - 1) c.following = false;
  c.lastTop = s.scrollTop;
  renderJump();
  if (s.scrollTop < 480 && c.hasMore && !c.loadingOlder && !c.loading) loadOlder(c);
}
function renderJump() {
  const c = chat;
  const hide = !c || c.following;
  ui.jump.classList.toggle("hidden", hide);
  if (hide) return;
  const pill = c.unseen;
  if (ui.jump.dataset.mode !== (pill ? "pill" : "dot")) {
    ui.jump.dataset.mode = pill ? "pill" : "dot";
    ui.jump.classList.toggle("pill", pill);
    ui.jump.replaceChildren(icon("arrowdown"), pill ? h("span", {}, "New output") : null);
  }
}
// Coming back to the chat view always lands on the latest output.
function show() { if (chat) { jumpToLatest(); setTimeout(() => ui.input.focus(), 0); } }
function jumpToLatest() {
  if (!chat) return;
  chat.following = true;
  chat.unseen = false;
  scrollToEnd();
  requestAnimationFrame(() => chat && chat.following && scrollToEnd());
}

// ---------- open / close ----------
export function openChat(s) {
  if (!ui) return;
  window.helmShowView("chats");
  if (chat && chat.id === s.id) { jumpToLatest(); ui.input.focus(); return; }
  closeChat();
  const c = chat = newChatState(s);
  ui.empty.classList.add("hidden");
  ui.chat.classList.remove("hidden");
  ui.items.replaceChildren();
  ui.pending.replaceChildren();
  ui.chips.replaceChildren();
  ui.input.value = "";
  lastTitle = null;
  autosize();
  renderTop();
  renderHead();
  renderPlan();
  renderCard();
  renderJump();
  markSeen(s);
  loadInitial(c);
  loadCommands(c).catch(() => {});
  loadHarnesses().catch(() => {});
  refreshUsage();
  if (!["auto", "user"].includes(s.title_source)) watchTitle(c);
  emit("chat-open", c);
  setTimeout(() => ui.input.focus(), 0);
}
async function loadCommands(c) {
  const r = await api("GET", `/sessions/${c.id}/commands`);
  c.commands = r.details || (r.commands || []).map((n) => ({ name: n.replace(/^\//, "") }));
}
export function closeChat() {
  if (!chat) return;
  const c = chat;
  c.closed = true;
  if (c.streamId) invoke("ws_close", { id: c.streamId }).catch(() => {});
  clearTimeout(c.retry);
  c.timers.forEach(clearTimeout);
  chat = null;
  if (ui) { ui.chat.classList.add("hidden"); ui.empty.classList.remove("hidden"); ui.card.el.classList.remove("on", "done"); }
  emit("chat-close");
}
// helmd titles a chat about a second after its first message; pick it up.
function watchTitle(c) {
  for (const ms of [3000, 10000]) c.timers.push(setTimeout(() => { if (chat === c && !c.closed) refreshSessions(); }, ms));
}

// ---------- history ----------
const shownKinds = new Set(["user", "assistant", "assistant_delta", "tool_call", "error"]);
const visibleCount = (evs) => evs.reduce((n, e) => n + (shownKinds.has(e.type) ? 1 : 0), 0);
const cursorOf = (ev) => ev.seq_first || ev.seq; // merged deltas: page back from their first seq, or the edge repeats
const pageURL = (c, before = 0) => `/sessions/${c.id}/events?tail=${PAGE}&compact=1${before ? `&before=${before}` : ""}`;

/** Open at the bottom: the last page (more if it compacts to a few rows), then stream from there. */
async function loadInitial(c) {
  let evs = null;
  try {
    evs = await api("GET", pageURL(c));
  } catch (e) {
    evs = null; // helmd without tail=: the stream replays from the start instead
    if (chat === c && !/HTTP 4\d\d/.test(String(e))) setConn(false, e);
  }
  if (chat !== c) return;
  c.replaying = true;
  if (evs) for (const ev of evs) apply(c, ev);
  c.replaying = false;
  c.oldest = evs && evs.length ? cursorOf(evs[0]) : 0;
  c.hasMore = c.oldest > 1;
  c.loading = false;
  if (!c.turnStart && busy(c)) c.turnStart = lastUserTs(c) || Date.now();
  // Only the newest message of a running turn can still be streaming; an
  // interrupted reply that never got its final text is just history.
  const lastAsst = [...c.items].reverse().find((it) => it.kind === "assistant");
  for (const it of [...c.streaming]) if (!busy(c) || it !== lastAsst) { it.streaming = false; c.streaming.delete(it); }
  // Lay the page out and pin it to the bottom in the same frame: no visible jump.
  flush();
  renderTop();
  scrollToEnd();
  connect();
  // Paint after one round trip; if that page was thin (one long reply), fill
  // the screen from older pages behind it. Prepending keeps the viewport still.
  if (evs && c.hasMore && visibleCount(evs) < 30) loadOlder(c);
}
function lastUserTs(c) {
  for (let i = c.items.length - 1; i >= 0; i--) if (c.items[i].kind === "user") return (c.items[i].ts || 0) * 1000;
  return 0;
}

/** Page back one screenful when the user nears the top; keeps the viewport still. */
async function loadOlder(c) {
  if (c.loadingOlder || !c.hasMore) return;
  c.loadingOlder = true;
  renderTop();
  let evs = [];
  try {
    // A page that is all deltas of one long reply adds no rows; keep going a little.
    for (let i = 0; i < 4; i++) {
      const page = await api("GET", pageURL(c, evs.length ? cursorOf(evs[0]) : c.oldest));
      if (chat !== c) return;
      evs = page.concat(evs);
      if (!page.length || cursorOf(page[0]) <= 1 || visibleCount(evs) >= 12) break;
    }
  } catch (e) { c.loadingOlder = false; if (chat === c) { renderTop(); fail(e); } return; }
  if (chat !== c) return;
  c.loadingOlder = false;
  if (!evs.length) { c.hasMore = false; renderTop(); return; }
  c.oldest = cursorOf(evs[0]);
  c.hasMore = c.oldest > 1;
  mergeOlder(c, evs);
  const s = ui.scroll;
  const fromBottom = s.scrollHeight - s.scrollTop;
  renderRows(c);
  renderTop();
  s.scrollTop = s.scrollHeight - fromBottom;
  c.lastTop = s.scrollTop;
  emit("chat-tools", c);
}
/** Fold an older page in front of what is loaded, joining messages and tool calls cut at the page edge. */
function mergeOlder(c, evs) {
  const b = { items: [], byMsg: new Map(), byCall: new Map(), lastSeq: 0, session: { ...c.session }, usage: c.usage, pending: [], replaying: true, older: true };
  for (const ev of evs) apply(b, ev);
  const drop = new Set();
  for (const it of b.items) it.streaming = false;
  for (const [k, it] of b.byMsg) {
    const cur = c.byMsg.get(k);
    if (!cur) { c.byMsg.set(k, it); continue; }
    if (!cur.final && it.kind === cur.kind) { cur.text = it.text + cur.text; cur.shown = cur.text.length; cur.v++; }
    drop.add(it);
  }
  for (const [k, it] of b.byCall) {
    const cur = c.byCall.get(k);
    if (!cur) { c.byCall.set(k, it); continue; }
    if (cur.orphan && !it.orphan) { // the result was loaded first; give it its call
      Object.assign(cur, { name: it.name, input: it.input, inTrunc: it.inTrunc, seq: it.seq, orphan: false });
      cur.v++;
      drop.add(it);
    }
  }
  c.items = [...b.items.filter((it) => !drop.has(it)), ...c.items];
  c.dirty = true;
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
      setConnState(c, "live");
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
  setConnState(c, "off");
}
function setConnState(c, st) {
  if (c.connState === st || chat !== c) return;
  c.connState = st;
  ui.conn.className = `conn-dot ${st}`;
  ui.conn.title = st === "live" ? "Live: streaming from helmd" : st === "off" ? "Stream dropped, reconnecting (picks up where it left off)…" : "Connecting…";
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
  setConnState(c, "live");
  let ev;
  try { ev = JSON.parse(p.data); } catch { return; }
  if (ev.type === "ping" || ev.seq == null) return;
  apply(c, ev);
  schedule();
}

function addItem(c, item) {
  item.id = nextId++;
  item.v = 0;
  item.addedAt = c.replaying ? 0 : performance.now();
  c.items.push(item);
  c.dirty = true;
  c.bump = true;
  return item;
}
const touch = (c, it) => { it.v++; c.dirty = true; c.bump = true; };
const busy = (c) => c.session.state === "running" || c.session.state === "starting";

/** Fold one event into chat state (c may also be a scratch builder for an older page). */
function apply(c, ev) {
  if (ev.seq <= c.lastSeq) return; // duplicates after a reconnect
  c.lastSeq = ev.seq;
  const live = !c.replaying;
  switch (ev.type) {
    case "user":
    {
      const n = c.pending.length;
      if (n) {
        c.pending = c.pending.filter((p) => !((ev.client_id && p.client_id === ev.client_id) || (ev.queue_id && p.queue_id === ev.queue_id)));
        c.pendingDirty = true;
      }
      const it = addItem(c, { kind: "user", text: ev.text || "", attachments: ev.attachments || [], ts: ev.ts });
      if (c.pending.length < n) it.addedAt = 0; // it replaces its own "Sending…" bubble in place; no entrance
    }
      if (!c.older) { c.turnStart = (ev.ts || 0) * 1000 || Date.now(); c.turnTools = 0; }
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
      if (!it) { it = addItem(c, { kind: "assistant", text: "", shown: 0, streaming: true, ts: ev.ts }); c.byMsg.set(ev.msg_id, it); }
      if (it.final) break; // a late delta after the full text
      it.text += ev.text || "";
      if (!live) it.shown = it.text.length;
      if (c.streaming) { c.streaming.add(it); c.bump = true; }
      break;
    }
    case "assistant":
    case "thinking": {
      const key = ev.type === "assistant" ? ev.msg_id : `thinking:${ev.msg_id}`;
      let it = c.byMsg.get(key);
      if (!it) { it = addItem(c, { kind: ev.type, text: "", ts: ev.ts }); c.byMsg.set(key, it); }
      it.text = ev.text || "";
      it.final = true;
      if (ev.type === "assistant" && it.streaming) {
        // Let the reveal finish what it has queued, then settle into static markdown.
        if (live && c.streaming && !reducedMotion() && it.shown < it.text.length) { it.finishing = true; c.streaming.add(it); break; }
        it.streaming = false;
        if (c.streaming) c.streaming.delete(it);
        it.finalAt = live ? performance.now() : 0;
      }
      touch(c, it);
      break;
    }
    case "tool_call": {
      const it = addItem(c, { kind: "tool", name: ev.name || "tool", input: ev.input || "", output: null, isError: false, seq: ev.seq });
      if (ev.truncated) it.inTrunc = { seq: ev.seq, len: ev.full_len };
      c.byCall.set(ev.call_id, it);
      if (!c.older) {
        const plan = todoPlan(it);
        if (plan) { c.plan = plan; c.planHidden = false; c.planDirty = true; }
        c.turnTools++;
      }
      c.toolsDirty = true;
      break;
    }
    case "tool_result": {
      let it = c.byCall.get(ev.call_id);
      if (!it) { it = addItem(c, { kind: "tool", name: "tool", input: "", output: null, orphan: true }); c.byCall.set(ev.call_id, it); }
      it.output = ev.output || "";
      it.isError = !!ev.is_error;
      it.outTrunc = ev.truncated ? { seq: ev.seq, len: ev.full_len } : null;
      if (live) it.doneAt = performance.now();
      touch(c, it);
      c.toolsDirty = true;
      break;
    }
    case "status": {
      if (ev.state === "exited") addItem(c, { kind: "line", cls: "exited", text: `Session exited${ev.detail ? `: ${ev.detail}` : ""}` });
      if (c.older) break; // an old page never changes the current state
      const was = c.session.state;
      c.session.state = ev.state;
      if (ev.state === "running" && was !== "running" && !c.turnStart) c.turnStart = (ev.ts || 0) * 1000 || Date.now();
      if (!busy(c)) {
        c.turnStart = 0;
        for (const it of c.streaming) it.finishing = true; // no final text came; settle what we have
      }
      c.headDirty = true;
      c.dirty = true; // live/finished runs change shape
      break;
    }
    case "usage":
      c.usage.input += Number(ev.input_tokens) || 0;
      c.usage.output += Number(ev.output_tokens) || 0;
      c.usage.cost += Number(ev.cost_usd) || 0;
      c.usage.n++;
      c.headDirty = true;
      if (!c.older && !c.replaying) refreshUsage();
      break;
    case "model":
      if (c.older) break;
      Object.assign(c.session, { active_model: ev.model, model_label: ev.label });
      c.headDirty = true;
      break;
    case "limits":
      if (!c.older && !c.replaying && ev.usage) noteUsage(c.session.harness, ev.usage);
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
  if (!c || c.loading) return;
  if (c.dirty) { c.dirty = false; renderRows(c); }
  if (c.pendingDirty) { c.pendingDirty = false; renderPending(); }
  if (c.headDirty) { c.headDirty = false; renderHead(); }
  if (c.planDirty) { c.planDirty = false; renderPlan(); }
  if (c.toolsDirty) { c.toolsDirty = false; emit("chat-tools", c); }
  let again = false;
  for (const it of c.streaming) {
    const ent = c.rowCache.get(`i${it.id}`);
    if (!ent || !ent.el.isConnected) continue;
    if (pump(c, it, ent.el)) again = true;
  }
  if (c.bump) {
    c.bump = false;
    renderCard();
    if (!c.following && !c.unseen) { c.unseen = true; renderJump(); }
  }
  if (c.following) scrollToEnd();
  if (again || c.dirty) schedule();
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
  const on = busy(c);
  for (let i = rows.length - 1; i >= 0; i--) {
    const r = rows[i];
    if (r.run) { r.live = on; break; }
    if (r.item.kind !== "thinking") break;
  }
  if (raw) { const last = rows[rows.length - 1]; if (last && last.item.kind === "tool") last.live = on; }
  return rows;
}
function rowSig(r, c) {
  if (r.run) {
    const open = r.tools.filter((t) => c.openChips.has(t.id)).map((t) => t.id).join(".");
    return `${r.items.map((i) => `${i.id}.${i.v}`).join(",")}|${r.live ? 1 : 0}|${c.expanded.has(r.key) ? 1 : 0}|${open}`;
  }
  return `${r.item.v}|${r.live ? 1 : 0}|${r.item.streaming ? 1 : 0}`;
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
  renderCard();
}

const recent = (t, ms) => t && performance.now() - t < ms;
function renderItem(c, it, live = false) {
  switch (it.kind) {
    case "user":
      return h("div", { class: `msg user${recent(it.addedAt, 600) ? " enter" : ""}` },
        h("div", { class: "bubble md", html: md(it.text) }),
        it.attachments.length ? h("div", { class: "atts" }, it.attachments.map((a) => h("span", { class: "chip", title: a }, fileGlyph(a), a.split("/").pop()))) : null,
        it.ts ? h("div", { class: "msg-time", title: whenLong(it.ts) }, when(it.ts)) : null);
    case "assistant": {
      if (it.streaming) return liveMessage(it);
      const el = h("div", { class: `msg assistant md${recent(it.finalAt, 900) ? " settle" : ""}${recent(it.addedAt, 600) ? " enter" : ""}`, html: md(it.text) });
      paintCode(el);
      return el;
    }
    case "thinking": {
      const key = `t${it.id}`;
      const d = h("details", { class: "thinking", "data-key": key }, h("summary", {}, icon("bolt"), "Thinking", icon("chevron", "tb-chev")), h("div", { class: "think-body md", html: md(it.text) }));
      if (c.openState.get(key)) d.open = true;
      return d;
    }
    case "tool":
      return toolBlockKept(c, it, live);
    default:
      return h("div", { class: `line ${it.cls}${recent(it.addedAt, 600) ? " enter" : ""}` }, it.text);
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

// Fenced code: syntax colours once the block is complete (static messages and committed live blocks).
const LANG_ALIAS = { python: "py", javascript: "js", typescript: "js", shell: "sh", console: "sh", rust: "rs", golang: "go", jsonc: "json", yml: "yaml", powershell: "sh", ps1: "sh", text: "", txt: "", code: "" };
function paintCode(root) {
  for (const box of root.querySelectorAll(".code")) {
    const tag = ((box.querySelector(".code-head span") || {}).textContent || "").toLowerCase();
    const lang = langOf(`x.${LANG_ALIAS[tag] ?? tag}`);
    const code = box.querySelector("code");
    if (lang && code && code.textContent.length < 200000) code.innerHTML = highlight(code.textContent, lang);
  }
}

// ---------- streaming text ----------
// One live message: committed blocks (rendered once, never touched again) and
// the unfinished tail (re-rendered each frame, a paragraph or an open code
// block). Text is revealed at display rate; the newest characters fade in.
function liveMessage(it) {
  const el = h("div", { class: `msg assistant md live${recent(it.addedAt, 600) ? " enter" : ""}` });
  el._lv = { done: 0, stable: h("div", { class: "lv-stable" }), tail: h("div", { class: "lv-tail" }), fresh: [], raw: 0 };
  el.append(el._lv.stable, el._lv.tail);
  return el;
}
/** Index just past the last blank line outside a code fence (blocks before it are final). */
function stableCut(text, from) {
  let i = from, fence = false, cut = from;
  for (;;) {
    const nl = text.indexOf("\n", i);
    if (nl < 0) break;
    const line = text.slice(i, nl);
    if (/^\s*```/.test(line)) fence = !fence;
    else if (!fence && i > from && !line.trim()) cut = nl + 1;
    i = nl + 1;
  }
  return cut;
}
/** Advance one frame. Returns true while there is more to reveal. */
function pump(c, it, el) {
  const lv = el._lv;
  if (!lv) return false;
  const total = it.text.length;
  const calm = reducedMotion() || document.hidden;
  if (calm || it.shown > total) it.shown = total;
  else if (it.shown < total) {
    const backlog = total - it.shown;
    let next = it.shown + Math.max(2, Math.ceil(backlog * 0.18));
    const sp = it.text.slice(next, next + 12).search(/\s/); // end on a word
    next = Math.min(total, sp >= 0 ? next + sp : next);
    it.shown = next;
  } else if (lv.raw === total) {
    if (it.finishing) finishStream(c, it);
    return false;
  }
  const text = it.text.slice(0, it.shown);
  const cut = stableCut(text, lv.done);
  if (cut > lv.done) {
    const blk = h("div", { class: `lv-blk${calm ? "" : " in"}`, html: md(text.slice(lv.done, cut)) });
    paintCode(blk);
    lv.stable.append(blk);
    lv.done = cut;
    lv.fresh = [];
  }
  const now = performance.now();
  lv.tail.innerHTML = md(text.slice(lv.done));
  for (const code of lv.tail.querySelectorAll(".code")) code.classList.add("streaming");
  if (!calm) {
    const len = lv.tail.textContent.length;
    const added = it.shown - lv.raw;
    if (added > 0) lv.fresh.push({ start: Math.max(0, len - added), t: now });
    // Range i runs to range i+1; once the oldest has fully faded in it needs no span.
    lv.fresh = lv.fresh.filter((f) => f.start < len);
    while (lv.fresh.length && now - lv.fresh[0].t >= 520) lv.fresh.shift();
    wrapFresh(lv.tail, lv.fresh, len, now);
  }
  caretAt(lv.tail.textContent.length ? lv.tail : lv.stable.lastElementChild || lv.tail);
  lv.raw = it.shown;
  return it.shown < total || it.finishing || lv.fresh.length > 0;
}
function finishStream(c, it) {
  it.finishing = false;
  it.streaming = false;
  c.streaming.delete(it);
  it.finalAt = performance.now();
  touch(c, it);
}
/** Wrap text ranges [start_i, start_i+1) in spans whose fade-in continues where it left off. */
function wrapFresh(root, ranges, total, now) {
  if (!ranges.length) return;
  const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
  const nodes = [];
  for (let n = walker.nextNode(); n; n = walker.nextNode()) nodes.push(n);
  let pos = 0;
  for (const node of nodes) {
    const nStart = pos, nEnd = pos + node.data.length;
    pos = nEnd;
    if (nEnd <= ranges[0].start) continue;
    let cur = node, curStart = nStart;
    for (let i = 0; i < ranges.length && cur; i++) {
      const a = Math.max(ranges[i].start, curStart), b = Math.min(i + 1 < ranges.length ? ranges[i + 1].start : total, nEnd);
      if (b <= a) continue;
      if (a > curStart) { cur = cur.splitText(a - curStart); curStart = a; }
      const rest = b < nEnd ? cur.splitText(b - a) : null;
      const span = document.createElement("span");
      span.className = "fr";
      span.style.animationDelay = `${-Math.round(now - ranges[i].t)}ms`;
      cur.parentNode.insertBefore(span, cur);
      span.appendChild(cur);
      cur = rest;
      curStart = b;
    }
  }
}
function caretAt(root) {
  let last = null;
  const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
  for (let n = walker.nextNode(); n; n = walker.nextNode()) if (n.data.trim()) last = n;
  const caret = h("span", { class: "caret", "aria-hidden": "true" });
  const old = ui.items.querySelector(".msg.live .caret");
  if (old) old.remove();
  if (last) last.parentNode.insertBefore(caret, last.nextSibling);
  else root.append(caret);
}

// ---------- activity runs ----------
function renderRun(c, r) {
  const tools = r.tools;
  if (r.live) {
    const all = c.expanded.has(r.key);
    const shown = all ? tools : tools.slice(-8);
    const open = tools.filter((t) => c.openChips.has(t.id));
    const now = performance.now();
    return h("div", { class: "activity act-live" },
      h("div", { class: "act-strip" },
        tools.length > shown.length ? h("button", { class: "tchip more", onclick: () => toggleRun(c, r.key) }, `+${tools.length - shown.length} earlier`) : null,
        shown.map((t, i) => toolChip(t, { live: i === shown.length - 1, open: c.openChips.has(t.id), now })),
        all && tools.length > 8 ? h("button", { class: "tchip more", onclick: () => toggleRun(c, r.key) }, "Fewer") : null),
      open.length ? h("div", { class: "act-items" }, open.map((t) => renderItem(c, t, t === tools[tools.length - 1]))) : null);
  }
  const bad = tools.some((t) => t.isError);
  const open = c.expanded.has(r.key);
  const files = new Set(tools.flatMap((t) => editsOf(t).map((e) => e.path)).filter(Boolean));
  const fresh = tools.some((t) => recent(t.doneAt, 1500)) && !busy(c);
  return h("div", { class: `activity act-done ${open ? "open" : ""}${fresh ? " settle" : ""}` },
    h("button", { class: "act-fold", "aria-expanded": open ? "true" : "false", onclick: () => toggleRun(c, r.key) },
      h("span", { class: `act-ico ${bad ? "bad" : ""}` }, icon(bad ? "warn" : "check")),
      h("span", { class: "act-sum" }, stepSummary(tools), files.size ? h("span", { class: "muted" }, ` · ${files.size} file${files.size > 1 ? "s" : ""} changed`) : null),
      trail(tools, false),
      icon("chevron", "act-chev")),
    open ? h("div", { class: "act-items" }, r.items.map((it) => renderItem(c, it, false))) : null);
}
function relayout(c, fn) {
  fn();
  c.dirty = true;
  const keepFollow = c.following;
  c.following = false;
  flush();
  c.following = keepFollow;
}
function toggleRun(c, key) { relayout(c, () => { if (c.expanded.has(key)) c.expanded.delete(key); else c.expanded.add(key); }); }

function onItemsClick(e) {
  const c = chat;
  if (!c) return;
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
    return;
  }
  const chip = e.target.closest("[data-chip]");
  if (chip) {
    const id = Number(chip.dataset.chip);
    relayout(c, () => {
      if (c.openChips.has(id)) c.openChips.delete(id);
      else { c.openChips.add(id); c.openState.set(String(id), true); }
    });
    return;
  }
  const full = e.target.closest("[data-full]");
  if (full) { e.preventDefault(); loadFull(c, Number(full.dataset.full), full); }
}
/** "Show all": swap a trimmed history payload for the full event. */
async function loadFull(c, id, btn) {
  const it = c.items.find((x) => x.id === id);
  if (!it) return;
  btn.disabled = true;
  btn.textContent = "Loading…";
  try {
    for (const t of [it.inTrunc, it.outTrunc].filter(Boolean)) {
      const ev = await api("GET", `/sessions/${c.id}/events/${t.seq}`);
      if (ev.type === "tool_call") it.input = ev.input || "";
      else if (ev.type === "tool_result") it.output = ev.output || "";
    }
    if (chat !== c) return;
    it.inTrunc = it.outTrunc = null;
    it.full = true;
    c.openState.set(String(it.id), true);
    relayout(c, () => { it.v++; });
  } catch (er) { btn.disabled = false; btn.textContent = "Show all"; fail(er); }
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

// ---------- the live status card ----------
// A glass card under the transcript while a turn runs: a 3D orb, a phrase
// taken from what the agent is doing (or a rotating pool while it thinks),
// the detail line, elapsed time and the step count. Built once; only its
// text changes, so its animations never restart.
function buildCard() {
  const orb = h("div", { class: "orb", "aria-hidden": "true" },
    h("div", { class: "orb-3d" }, h("i", { class: "ring r1" }), h("i", { class: "ring r2" }), h("i", { class: "ring r3" })),
    h("div", { class: "orb-core" }), h("div", { class: "orb-glyph" }));
  const phrase = h("div", { class: "sc-phrase", "aria-live": "polite" });
  const detail = h("div", { class: "sc-detail mono" });
  const meta = h("div", { class: "sc-meta num" });
  const stage = h("div", { class: "sc-stage hidden" });
  const el = h("div", { class: "scard", role: "status" }, orb, h("div", { class: "sc-text" }, phrase, detail, meta), stage);
  // Subtle parallax: the orb leans toward the pointer.
  el.addEventListener("pointermove", (e) => {
    const r = el.getBoundingClientRect();
    el.style.setProperty("--px", ((e.clientX - r.left) / r.width - 0.5).toFixed(3));
    el.style.setProperty("--py", ((e.clientY - r.top) / r.height - 0.5).toFixed(3));
  });
  el.addEventListener("pointerleave", () => { el.style.setProperty("--px", 0); el.style.setProperty("--py", 0); });
  return { el, orb, phrase, detail, meta, stage, glyph: orb.querySelector(".orb-glyph"), cur: "", kind: "", sceneKind: "", tool: null, toolSince: 0 };
}
function setPhrase(card, text) {
  if (card.cur === text) return;
  card.cur = text;
  for (const old of card.phrase.querySelectorAll(".ph:not(.out)")) {
    old.classList.add("out");
    setTimeout(() => old.remove(), 420);
  }
  card.phrase.append(h("span", { class: "ph" }, text));
}
function renderCard() {
  const c = chat;
  const card = ui && ui.card;
  if (!card) return;
  const el = card.el;
  const rc = c && U.reconnectText(c.session.state, hstyle(c.session.harness)[1]);
  if (ui.banner.textContent !== (rc || "")) ui.banner.replaceChildren(...(rc ? [h("div", { class: "reconnect" }, h("span", { class: "spinner" }), rc)] : []));
  // On while a turn runs, and until its reply has finished revealing.
  const on = !!c && !c.loading && (busy(c) || c.streaming.size > 0);
  const now = Date.now();
  if (!on) {
    // Completion: a short settle ("Done · 1:23 · 7 steps"), then the card folds away.
    if (c && el.classList.contains("on") && (!el.classList.contains("done") || now - c.doneAt < 1800)) {
      if (!el.classList.contains("done")) {
        c.doneAt = now;
        el.classList.add("done");
        card.meta.textContent = [c.doneSince ? clock(now - c.doneSince) : "", c.turnTools ? `${c.turnTools} step${c.turnTools === 1 ? "" : "s"}` : ""].filter(Boolean).join("  ·  ");
        setPhrase(card, "Done");
        card.detail.textContent = "";
        card.stage.classList.add("hidden");
        card.sceneKind = "";
        card.glyph.replaceChildren(icon("check"));
      }
      return;
    }
    el.classList.remove("on", "done");
    card.cur = "";
    card.phrase.replaceChildren();
    return;
  }
  if (!el.classList.contains("on") || el.classList.contains("done")) { el.classList.add("on"); el.classList.remove("done"); }
  if (c.turnStart) c.doneSince = c.turnStart;
  // What is happening right now?
  let last = null;
  for (let i = c.items.length - 1; i >= 0; i--) { const it = c.items[i]; if (it.kind !== "line") { last = it; break; } }
  let kind = "think", phrase, detail = "";
  if (c.session.state === "starting") { phrase = "Waking the runner…"; kind = "other"; }
  else if (last && last.kind === "tool" && last.output == null) {
    kind = toolKind(last.name);
    if (card.tool !== last) { card.tool = last; card.toolSince = now; }
    const long = now - card.toolSince > 6000;
    // A long step alternates its real activity with a playful caption.
    phrase = long && Math.floor(now / 3400) % 2 ? caption(kind, now) : `${activityPhrase(last)}…`;
    detail = oneLine(last);
  } else if (last && last.kind === "assistant" && last.streaming) {
    kind = "write";
    phrase = "Writing reply…";
    const words = (last.text.match(/\S+/g) || []).length;
    detail = `${words} word${words === 1 ? "" : "s"}`;
  } else {
    phrase = idlePhrase(now, c.turnTools);
    if (last && last.kind === "thinking") detail = "Reasoning";
  }
  setPhrase(card, phrase);
  if (card.detail.textContent !== detail) card.detail.textContent = detail;
  const steps = c.turnTools;
  const meta = [c.turnStart ? clock(now - c.turnStart) : "", steps ? `${steps} step${steps === 1 ? "" : "s"}` : ""].filter(Boolean).join("  ·  ");
  if (card.meta.textContent !== meta) card.meta.textContent = meta;
  if (card.kind !== kind) {
    card.kind = kind;
    el.dataset.kind = kind;
    card.glyph.replaceChildren(icon(kind === "think" ? "bolt" : kind === "write" ? "pencil" : KIND_ICON[kind] || "gear"));
    card.glyph.classList.remove("swap");
    void card.glyph.offsetWidth; // restart the flip
    card.glyph.classList.add("swap");
  }
  const sk = kind === "think" || kind === "write" ? "" : kind;
  if (card.sceneKind !== sk) {
    card.sceneKind = sk;
    card.stage.classList.toggle("hidden", !sk);
    card.stage.replaceChildren(...(sk ? [scene(sk)] : []));
  }
}

let lastTitle = null;
function renderHead() {
  const c = chat;
  if (!c || !ui) return;
  const s = c.session;
  const [color, name] = hstyle(s.harness);
  ui.badge.textContent = name;
  ui.badge.style.setProperty("--hx", color);
  ui.pcBadge.classList.toggle("hidden", !isPcSession(s));
  const title = s.title || s.id;
  if (ui.title.textContent !== title) {
    ui.title.textContent = title;
    // A new auto-title crossfades in; opening a chat just shows it.
    if (lastTitle != null) { ui.title.classList.remove("retitle"); void ui.title.offsetWidth; ui.title.classList.add("retitle"); }
  }
  lastTitle = title;
  ui.cat.classList.toggle("hidden", !s.category);
  if (s.category) {
    ui.cat.style.setProperty("--cc", catColor(s.category));
    if (ui.cat.textContent !== s.category) ui.cat.replaceChildren(h("i"), s.category);
  }
  const started = s.created ? `Started ${whenLong(s.created)}` : "";
  put(ui.sub,
    h("span", { class: "mono" }, tilde(s.cwd)),
    started ? h("span", {}, started) : null,
    s.updated && busy(c) === false && s.updated - (s.created || 0) > 60 ? h("span", {}, `last active ${when(s.updated)}`) : null);
  ui.sub.title = [
    `Created: ${whenLong(s.created)}`, `Last activity: ${whenLong(s.updated)}`, `Folder: ${s.cwd || "?"}`,
    `${name} · ${modelName(s)}`,
    `Category: ${s.category || "?"}`, `Session: ${s.id}`].join("\n");
  ui.title.title = `${title}${s.title_source === "auto" ? " (auto-titled)" : ""}\n${s.id}`;
  const hx = harnessOf(s.harness);
  const switchable = !!(hx && hx.models && hx.models.length);
  ui.model.replaceChildren(icon("cpu"), h("span", {}, modelName(s)), ...(switchable ? [icon("down")] : []));
  ui.model.disabled = !switchable;
  ui.model.classList.toggle("fixed", !switchable);
  ui.interrupt.classList.toggle("hidden", s.state !== "running");
  ui.resume.classList.toggle("hidden", s.state !== "exited");
  renderUsage(c);
  renderCard();
}

/** 5-hour and weekly allowance used by this chat's agent, or why there is none to show. */
function renderUsage(c) {
  const p = store.usage[c.session.harness], u = c.usage;
  const shown = p && !p.blocked ? [["session", "5h"], ["week", "Week"]].flatMap(([id, label]) => {
    const w = (p.windows || []).find((x) => x.id === id);
    return w ? [{ used: w.used, text: `${label} ${Math.round(w.used * 100)}%` }] : [];
  }) : [];
  const text = shown.map((w) => w.text).join(" · ") || (p && p.note) || "";
  ui.usage.classList.toggle("hidden", !text);
  ui.usage.classList.toggle("warn", !!(p && p.blocked) || shown.some((w) => w.used >= 0.8));
  ui.usage.replaceChildren(icon("pulse"), h("span", { class: "num" }, text));
  ui.usage.title = [
    ...((p && p.windows) || []).map((w) => `${w.name}: ${Math.round(w.used * 100)}% used${w.resets_at ? `, resets ${whenLong(w.resets_at)}` : ""}`),
    p && p.note,
    u.n ? `This chat: ${kfmt(u.input)} tokens in, ${kfmt(u.output)} out${u.cost ? `, $${u.cost.toFixed(2)}` : ""}` : null].filter(Boolean).join("\n");
}

/** Top of the transcript: skeleton while opening, paging state, or where the chat began. */
function renderTop() {
  const c = chat;
  if (!c) return;
  if (c.loading) {
    ui.top.replaceChildren(h("div", { class: "chat-skel", "aria-label": "Loading chat" },
      h("i", { class: "sk u" }), h("i", { class: "sk a" }), h("i", { class: "sk a s" }), h("i", { class: "sk t" }), h("i", { class: "sk a" })));
    return;
  }
  if (c.loadingOlder) ui.top.replaceChildren(h("div", { class: "line top-line" }, h("span", { class: "spinner" }), "Loading earlier messages"));
  else if (c.hasMore) ui.top.replaceChildren(h("button", { class: "linkbtn small top-more", "data-older": "1" }, icon("chevron", "rot-up"), "Load earlier messages"));
  else ui.top.replaceChildren(c.session.created ? h("div", { class: "line top-line" }, `Started ${whenLong(c.session.created)}`) : null);
}

// Category colours follow the Mission theme order (css --mc-N).
const CAT_ORDER = ["Research & science", "Ventures & products", "Opportunities & career", "AI agents & infrastructure", "Finance & trading", "Apps & media", "Writing & knowledge"];
export const catColor = (cat) => { const i = CAT_ORDER.indexOf(cat); return `var(--mc-${i < 0 ? 7 : i})`; };
export const knownCategories = () => [...new Set([...CAT_ORDER, "General", ...store.sessions.map((s) => s.category).filter(Boolean)])];
export function chooseCategory(e, s = chat && chat.session) {
  if (!s) return;
  contextMenu(e, knownCategories().map((cat) => ({
    label: cat, icon: cat === s.category ? "check" : null,
    run: async () => {
      if (cat === s.category) return;
      const r = await api("PATCH", `/sessions/${s.id}`, { category: cat });
      if (chat && chat.id === s.id) { chat.session = { ...chat.session, ...r }; renderHead(); }
      refreshSessions();
    },
  })));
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
// Both await a round trip (rename also a dialog): write back only to the chat
// that asked, never to whichever chat is open by the time the answer lands.
async function resume() {
  const c = chat;
  if (!c) return;
  try {
    const s = await api("POST", `/sessions/${c.id}/resume`);
    c.session = { ...c.session, ...s };
    if (chat === c) renderHead();
    toast("Resuming…");
  } catch (e) { fail(e); }
}
export async function rename(s0 = chat && chat.session) {
  if (!s0) return;
  const t = await ask("Rename session", "Title", s0.title || "");
  if (!t || !t.trim()) return;
  try {
    // A hand-set title is title_source "user"; helmd never auto-titles over it.
    const s = await api("PATCH", `/sessions/${s0.id}`, { title: t.trim() });
    if (chat && chat.id === s0.id) { chat.session = { ...chat.session, ...s }; renderHead(); }
    refreshSessions();
  } catch (e) { fail(e); }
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
    const opts = [...sl.querySelectorAll("li[data-i]")];
    let i = opts.findIndex((o) => o.classList.contains("sel"));
    if (e.key === "ArrowDown" || e.key === "ArrowUp") {
      e.preventDefault();
      if (opts[i]) opts[i].classList.remove("sel");
      i = (i + (e.key === "ArrowDown" ? 1 : -1) + opts.length) % opts.length;
      opts[i].classList.add("sel");
      opts[i].scrollIntoView({ block: "nearest" });
      return;
    }
    if (e.key === "Tab" && opts[i]) { e.preventDefault(); fillSlash(slashRows[opts[i].dataset.i].val); return; }
    if (e.key === "Escape") { e.preventDefault(); e.stopPropagation(); sl.classList.add("hidden"); return; }
    if (e.key === "Enter" && !e.shiftKey && !e.isComposing && opts[i]) { e.preventDefault(); slashRows[opts[i].dataset.i].act(); return; }
  }
  if (e.key === "Enter" && !e.shiftKey && !e.isComposing) { e.preventDefault(); send(); }
}

// Prefix matches first, then word-start, then anywhere in the name.
function rankMatch(name, q) {
  const n = name.toLowerCase();
  if (!q) return 1;
  if (n.startsWith(q)) return 3;
  if (n.split(/[-_:]/).some((w) => w.startsWith(q))) return 2;
  return n.includes(q) ? 1 : 0;
}
let slashRows = [];
const hideSlash = () => ui.slash.classList.add("hidden");
/** What picking a command does: run it, or put it in the box when it needs more. */
function commandRow(d) {
  const run = d.run || (d.name === "model" ? "model" : "text");
  const val = `/${d.name} `;
  return {
    val, label: `/${d.name}`, desc: [d.hint, d.description].filter(Boolean).join("  "), group: d.group,
    act: run === "now" ? () => runCommand(`/${d.name}`) : run === "model" ? () => { hideSlash(); clearSlashText(); chooseModel(); } : () => fillSlash(val),
  };
}
function showSlash(title, rows) {
  slashRows = rows;
  if (!rows.length) return hideSlash();
  const kids = [h("li", { class: "slash-head" }, title, h("span", {}, "↑↓ move · Enter run · Esc"))];
  let group = null;
  rows.forEach((r, j) => {
    if (r.head && r.head !== group) { group = r.head; if (j) kids.push(h("li", { class: "slash-head" }, group)); }
    kids.push(h("li", { class: j === 0 ? "sel" : "", "data-i": j, onmousedown: (e) => { e.preventDefault(); r.act(); } },
      h("span", { class: "slash-name mono" }, r.label), r.desc ? h("span", { class: "slash-desc" }, r.desc) : null, r.cur ? icon("check", "mp-check") : null));
  });
  ui.slash.replaceChildren(...kids);
  ui.slash.scrollTop = 0;
  ui.slash.classList.remove("hidden");
}
function updateSlash() {
  const c = chat;
  if (!c) return hideSlash();
  const v = ui.input.value;
  const cmd = v.match(/^\/(\S*)$/), arg = v.match(/^\/(\S+)\s+(\S*)$/);
  const list = c.commands || [];
  const best = (rows, q) => rows.map((r) => [r, rankMatch(r.label.replace(/^\//, ""), q)]).filter(([, k]) => k).sort((x, y) => y[1] - x[1]).map(([r]) => r);
  if (cmd) return showSlash("Commands", best(list.map(commandRow), cmd[1].toLowerCase()));
  if (!arg) return hideSlash();
  const d = list.find((x) => x.name === arg[1]);
  if (arg[1] === "model") {
    const hx = harnessOf(c.session.harness);
    return showSlash("Model", best(modelsOf(hx).map((m) => ({
      val: `/model ${m.id}`, label: m.name, desc: m.note, cur: m.id === (c.session.active_model || c.session.model),
      act: () => { hideSlash(); clearSlashText(); setModel(m); },
    })), arg[2].toLowerCase()));
  }
  if (d && d.choices && d.choices.length) return showSlash(`/${d.name}`, best(d.choices.map((o) => ({ val: `/${d.name} ${o}`, label: o, act: () => runCommand(`/${d.name} ${o}`) })), arg[2].toLowerCase()));
  hideSlash();
}
/** The commands button: every command, grouped, whatever is typed. */
async function toggleCommands() {
  const c = chat;
  if (!c) return;
  if (!ui.slash.classList.contains("hidden")) return hideSlash();
  ui.input.focus();
  if (!c.commands) {
    try { await loadCommands(c); } catch { toast("Couldn't load the commands. Try again."); return; }
    if (chat !== c) return;
  }
  if (!c.commands.length) { toast("This agent has no commands"); return; }
  const rows = c.commands.map(commandRow).map((r) => ({ ...r, head: r.group }));
  showSlash(rows[0].head || "Commands", rows);
}
function clearSlashText() {
  if (ui.input.value.startsWith("/")) { ui.input.value = ""; autosize(); }
}
// A command goes out on its own: a half-written message and its files stay put.
function runCommand(text) {
  hideSlash();
  clearSlashText();
  submit(text, []);
}
function fillSlash(val) {
  const draft = ui.input.value.startsWith("/") ? "" : ui.input.value;
  ui.input.value = val + draft;
  hideSlash();
  ui.input.focus();
  autosize();
  updateSlash(); // a command with choices lists them straight away
}

export async function send() {
  const c = chat;
  if (!c) return;
  const text = ui.input.value.trim();
  if (!text && !c.attachments.length) return;
  if (!c.attachments.length && text === "/model") { hideSlash(); clearSlashText(); chooseModel(); return; }
  if (c.uploading) { toast("Wait for the upload to finish"); return; }
  const files = c.attachments.map((a) => a.path);
  c.attachments = [];
  renderChips();
  ui.input.value = "";
  autosize();
  hideSlash();
  submit(text, files);
}
function submit(text, attachments) {
  const c = chat;
  const p = { client_id: cid(), text, attachments, state: "sending" };
  c.pending.push(p);
  c.following = true;
  c.unseen = false;
  renderPending();
  scrollToEnd();
  sendPending(p);
  if (!["auto", "user"].includes(c.session.title_source)) watchTitle(c);
}
async function sendPending(p, c = chat) {
  if (!c) return;
  p.state = "sending";
  renderPending();
  try {
    // A dead runner is revived on send (helmd waits up to 30s), so allow 120s.
    const r = await api("POST", `/sessions/${c.id}/messages`, { text: p.text, attachments: p.attachments, client_id: p.client_id }, 120);
    if (r && r.queued && p.state === "sending") p.state = "queued";
    if (r && r.revived && c.session.state === "exited") { c.session.state = "starting"; if (chat === c) renderHead(); }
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
export function modelPicker(hx, current, onPick) {
  const models = modelsOf(hx);
  const q = h("input", { class: `mp-q${models.length > 8 ? "" : " mp-keys"}`, placeholder: "Search models", "aria-label": "Search models", spellcheck: "false", autocomplete: "off" });
  const list = h("ul", { class: "mp-list", role: "listbox" });
  let value = current || "", hits = [], sel = 0;
  const all = models.map((m) => ({ id: m.id, label: m.name, hint: m.note }));
  const render = (scroll = true) => {
    const terms = q.value.trim().toLowerCase().split(/\s+/).filter(Boolean);
    hits = all.filter((o) => terms.every((t) => `${o.label} ${o.hint || ""}`.toLowerCase().includes(t)));
    sel = Math.max(0, Math.min(sel, hits.length - 1));
    list.replaceChildren(...hits.map((o, i) => h("li", {
      class: `mp-opt${i === sel ? " sel" : ""}${o.id === value ? " cur" : ""}`, role: "option",
      onmousedown: (e) => { e.preventDefault(); choose(o.id); }, onmousemove: () => { if (sel !== i) { sel = i; render(false); } },
    }, h("span", { class: "mp-name" }, o.label), o.hint ? h("span", { class: "mp-hint" }, o.hint) : null, o.id === value ? icon("check", "mp-check") : null)));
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
async function setModel(model) {
  const c = chat;
  if (!c) return;
  try {
    c.session = await api("PATCH", `/sessions/${c.id}`, { model: model.id }, 60);
    if (chat === c) renderHead();
    toast(`Model: ${model.name}`, "good");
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
  const now = c.session.active_model || c.session.model || hx.default_model || "";
  const picked = await modal("Model", (close) => h("div", { class: "form" },
    modelPicker(hx, now, (id) => close({ id })).el), [{ label: "Cancel", result: null }]);
  const m = picked && modelsOf(hx).find((x) => x.id === picked.id);
  if (m && m.id !== now) await setModel(m);
}

registerView("chats", { mount, show, hide() {} });

provideCommands(() => chat ? [
  { group: "Session", title: "Switch model…", hint: "/model", run: chooseModel },
  { group: "Session", title: "Rename session…", run: () => rename() },
  chat.session.state === "running" ? { group: "Session", title: "Interrupt turn", hint: "Ctrl+.", run: interrupt } : null,
  chat.session.state === "exited" ? { group: "Session", title: "Resume session", run: resume } : null,
  { group: "Session", title: "Stop or delete session…", run: () => removeChat() },
  { group: "Session", title: "Attach files…", run: pickAttachments },
  { group: "Session", title: "Copy session id", hint: chat.id, run: () => { navigator.clipboard.writeText(chat.id); toast("Copied"); } },
].filter(Boolean) : []);
