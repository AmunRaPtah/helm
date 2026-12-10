// Tool calls: kinds, one-line summaries, client-side diffs, to-do plans and
// the animated activity scenes. Pure helpers plus DOM builders; no network.
import { h, icon, esc, reducedMotion } from "./core.js";

// ---------- kinds ----------
// Same substring rules and order as iOS ToolActivityScene, except that "todo"
// and "plan" are checked first so TodoWrite/update_plan reach the to-do scene
// (on iOS "write" matched first and turned TodoWrite into an edit).
const RULES = [
  ["todo", ["todo", "update_plan", "work_state"]],
  ["terminal", ["bash", "shell", "exec", "command"]],
  ["edit", ["edit", "write", "patch"]],
  ["read", ["read", "view"]],
  ["search", ["grep", "glob", "search", "find"]],
  ["web", ["web", "fetch", "http"]],
  ["agent", ["task", "agent"]],
];
export function toolKind(name) {
  const n = (name || "").toLowerCase();
  for (const [kind, subs] of RULES) if (subs.some((s) => n.includes(s))) return kind;
  return "other";
}
export const KIND_ICON = { terminal: "terminal", read: "pages", edit: "pencil", search: "lens", web: "globe", agent: "helpers", todo: "todo", other: "gear" };
export const CAPTIONS = {
  terminal: ["Typing furiously", "Poking the shell", "Herding processes", "Crunching away"],
  read: ["Leafing through files", "Skimming the pages", "Reading the fine print"],
  edit: ["Sharpening the pencil", "Making careful edits", "Redrafting"],
  search: ["Hunting for clues", "Sweeping the codebase", "Following the trail"],
  web: ["Surfing the web", "Fetching from afar", "Asking the internet"],
  agent: ["Briefing a helper", "Dispatching the crew", "Waiting on the team"],
  todo: ["Making a list", "Checking it twice"],
  other: ["Turning the gears", "Tinkering", "Working the levers"],
};
export function caption(kind, now = Date.now()) {
  const list = CAPTIONS[kind] || CAPTIONS.other;
  const i = reducedMotion() ? 0 : Math.floor(now / 2600) % list.length;
  return `${list[i]}…`;
}

// Playful filler while a turn thinks with nothing concrete to show. Nautical
// where it fits (it is a helm), never cute at the user's expense.
export const IDLE_PHRASES = [
  "Thinking it through", "Gathering context", "Connecting the dots", "Weighing the options", "Sketching an approach",
  "Reading between the lines", "Lining things up", "Checking assumptions", "Following the thread", "Mapping the terrain",
  "Untangling the details", "Considering edge cases", "Drafting a plan", "Piecing it together", "Taking a closer look",
  "Cross-checking", "Tracing the logic", "Sorting signal from noise", "Turning it over", "Testing an idea",
  "Charting a course", "Steadying the helm", "Trimming the sails", "Reading the currents", "Plotting the route",
  "Polishing the details", "Getting the facts straight", "Lining up the next step", "Double-checking the work",
  "Finding the right words", "Balancing trade-offs", "Narrowing it down", "Taking soundings", "Squaring the corners",
];
export function idlePhrase(now = Date.now(), salt = 0) {
  const i = Math.floor(now / 3400) + salt;
  return `${IDLE_PHRASES[((i * 7) % IDLE_PHRASES.length + IDLE_PHRASES.length) % IDLE_PHRASES.length]}…`;
}

const base = (p) => String(p || "").replace(/[\\/]+$/, "").split(/[\\/]/).pop();
const clipText = (s, n = 48) => { s = String(s || "").replace(/\s+/g, " ").trim(); return s.length > n ? `${s.slice(0, n - 1)}…` : s; };
const host = (u) => { try { return new URL(u).host.replace(/^www\./, ""); } catch { return clipText(u, 40); } };
/** What the agent is doing right now, from the tool name and input ("Reading build.py"). */
export function activityPhrase(it) {
  if (!it) return "";
  const kind = toolKind(it.name);
  const o = parseInput(it.input) || {};
  const n = (it.name || "").toLowerCase();
  switch (kind) {
    case "terminal": {
      if (typeof o.description === "string" && o.description.trim()) return clipText(o.description, 60);
      const cmd = String(Array.isArray(o.command) ? o.command.join(" ") : o.command || o.cmd || "").trim();
      const c = cmd.replace(/^(cd \S+ && |sudo |env \S+=\S+ )+/, "");
      if (/\b(pytest|npm (run )?test|cargo test|go test|jest|vitest|unittest|node --test)\b/.test(c)) return "Running tests";
      if (/\b(npm|pnpm|yarn) (i|install|add)\b|pip3? install|apt(-get)? install|cargo add/.test(c)) return "Installing packages";
      if (/\b(build|tsc|cargo build|make|webpack|vite build)\b/.test(c)) return "Building";
      if (/^git\b/.test(c)) return `Working with git${c.split(/\s+/)[1] ? ` (${c.split(/\s+/)[1]})` : ""}`;
      if (/^(curl|wget|http)\b/.test(c)) return "Calling an endpoint";
      if (/^(ls|find|tree|du|stat)\b/.test(c)) return "Looking around the files";
      if (/^(cat|head|tail|sed -n|less)\b/.test(c)) return "Reading output";
      if (/^(grep|rg|ag)\b/.test(c)) return "Searching the code";
      if (/^sleep\b/.test(c)) return "Waiting a moment";
      if (/^(python3?|node|deno|bun)\b/.test(c)) return "Running a script";
      const w = c.split(/\s+/)[0];
      return w ? `Running ${clipText(base(w), 24)}` : "Running a command";
    }
    case "read": return o.file_path || o.path ? `Reading ${clipText(base(o.file_path || o.path), 40)}` : "Reading";
    case "edit": {
      const p = o.file_path || o.path || ((editsOf(it)[0] || {}).path) || "";
      return `${n.includes("write") || n.includes("create") ? "Writing" : "Editing"}${p ? ` ${clipText(base(p), 40)}` : " files"}`;
    }
    case "search":
      if (o.pattern && n.includes("glob")) return `Finding ${clipText(o.pattern, 36)}`;
      if (o.pattern || o.query) return `Searching for “${clipText(o.pattern || o.query, 34)}”`;
      return "Searching";
    case "web":
      if (o.url) return `Reading ${host(o.url)}`;
      if (o.query) return `Searching the web for “${clipText(o.query, 30)}”`;
      return "Browsing the web";
    case "agent": return o.description ? `Briefing a helper: ${clipText(o.description, 40)}` : "Briefing a helper";
    case "todo": return "Updating the plan";
    default: return `Using ${clipText(prettyName(it.name), 40)}`;
  }
}

export function parseInput(input) {
  if (input && typeof input === "object") return input;
  const s = (input || "").trim();
  if (!s || (s[0] !== "{" && s[0] !== "[")) return null;
  try { return JSON.parse(s); } catch { return null; }
}

const firstLine = (s) => (String(s || "").split("\n").map((l) => l.trim()).find(Boolean) || "");
const KEYS = ["command", "cmd", "file_path", "path", "pattern", "query", "url", "description", "prompt"];
/** The mono detail line (iOS ToolSummary.oneLine). */
export function oneLine(it) {
  const o = parseInput(it.input);
  if (o && typeof o === "object" && !Array.isArray(o)) {
    for (const k of KEYS) {
      const v = o[k];
      if (typeof v === "string" && v.trim()) return firstLine(v);
      if (Array.isArray(v) && v.length && v.every((x) => typeof x === "string")) return firstLine(v.join(" "));
    }
    for (const k of Object.keys(o).sort()) if (typeof o[k] === "string" && o[k].trim()) return firstLine(o[k]);
    const plan = todoPlan(it);
    if (plan) return `${plan.filter((t) => t.status === "completed").length}/${plan.length} done`;
    return "";
  }
  return firstLine((it.input || "").trim() || it.output || "");
}

// ---------- to-do plans ----------
/** [{text, status: pending|in_progress|completed}] or null. */
export function todoPlan(it) {
  if (toolKind(it.name) !== "todo") return null;
  const o = parseInput(it.input);
  if (!o) return null;
  const list = o.todos || o.plan || o.items;
  if (!Array.isArray(list)) return null;
  return list.map((t) => ({
    text: t.content || t.step || t.text || t.title || "",
    active: t.activeForm || "",
    status: (t.status || "pending").replace("in-progress", "in_progress"),
  }));
}

// ---------- edits ----------
/**
 * File edits carried by a tool call: [{path, old, new, write}] for Claude's
 * Edit/MultiEdit/Write, or [{path, patch}] for an apply_patch style input.
 */
export function editsOf(it) {
  if (toolKind(it.name) !== "edit") return [];
  const o = parseInput(it.input);
  const n = (it.name || "").toLowerCase();
  if (o && typeof o === "object") {
    const path = o.file_path || o.path || o.filename || "";
    if (Array.isArray(o.edits)) return o.edits.map((e) => ({ path, old: e.old_string || "", new: e.new_string || "" }));
    if (typeof o.old_string === "string" || typeof o.new_string === "string") return [{ path, old: o.old_string || "", new: o.new_string || "" }];
    if (typeof o.content === "string" && (n.includes("write") || !("old_string" in o))) return [{ path, old: "", new: o.content, write: true }];
    const patch = o.patch || o.input || o.diff;
    if (typeof patch === "string") return splitPatch(patch);
  }
  const raw = typeof it.input === "string" ? it.input : "";
  if (/^\*\*\* Begin Patch|^diff --git|^--- |^@@ /m.test(raw)) return splitPatch(raw);
  return [];
}
// "*** Update File: x" / "diff --git a/x b/x" sections, one entry per file.
export function splitPatch(text) {
  const out = [];
  let cur = null;
  for (const line of text.split("\n")) {
    const m = line.match(/^\*\*\* (?:Update|Add|Delete) File: (.+)$/) || line.match(/^diff --git a\/(.+?) b\//) || line.match(/^\+\+\+ b\/(.+)$/);
    if (m) {
      if (!cur || cur.path !== m[1]) { cur = { path: m[1].trim(), patch: "" }; out.push(cur); }
      continue;
    }
    if (!cur) { cur = { path: "", patch: "" }; out.push(cur); }
    if (/^\*\*\* (Begin|End) Patch/.test(line) || /^(index |--- |new file mode|deleted file mode)/.test(line)) continue;
    cur.patch += `${line}\n`;
  }
  return out.filter((e) => e.patch.trim());
}

// Myers O(ND) line diff. Returns [{t:" "|"-"|"+", s}].
export function diffLines(a, b) {
  const A = a === "" ? [] : a.split("\n");
  const B = b === "" ? [] : b.split("\n");
  const N = A.length, M = B.length, MAX = N + M;
  if (N * M > 4e6) { // too big to diff nicely: show as replace
    return [...A.map((s) => ({ t: "-", s })), ...B.map((s) => ({ t: "+", s }))];
  }
  const V = new Map([[1, 0]]);
  const trace = [];
  outer: for (let d = 0; d <= MAX; d++) {
    trace.push(new Map(V));
    for (let k = -d; k <= d; k += 2) {
      let x = (k === -d || (k !== d && (V.get(k - 1) ?? -1) < (V.get(k + 1) ?? -1))) ? (V.get(k + 1) ?? 0) : (V.get(k - 1) ?? 0) + 1;
      let y = x - k;
      while (x < N && y < M && A[x] === B[y]) { x++; y++; }
      V.set(k, x);
      if (x >= N && y >= M) break outer;
    }
  }
  const out = [];
  let x = N, y = M;
  for (let d = trace.length - 1; d >= 0 && (x > 0 || y > 0); d--) {
    const v = trace[d];
    const k = x - y;
    const down = k === -d || (k !== d && (v.get(k - 1) ?? -1) < (v.get(k + 1) ?? -1));
    const pk = down ? k + 1 : k - 1;
    const px = v.get(pk) ?? 0, py = px - pk;
    while (x > px && y > py) { out.push({ t: " ", s: A[x - 1] }); x--; y--; }
    if (d > 0) { if (down) out.push({ t: "+", s: B[y - 1] }); else out.push({ t: "-", s: A[x - 1] }); }
    x = px; y = py;
  }
  return out.reverse();
}
function patchLines(patch) {
  return patch.replace(/\n$/, "").split("\n").map((l) => l.startsWith("@@") ? { t: "@", s: l } : { t: l[0] === "+" || l[0] === "-" ? l[0] : " ", s: l.slice(1) });
}
export function editStats(e) {
  const lines = e.patch != null ? patchLines(e.patch) : diffLines(e.old, e.new);
  return { add: lines.filter((l) => l.t === "+").length, del: lines.filter((l) => l.t === "-").length, lines };
}

/** Red/green inline diff; unchanged runs longer than 2*ctx collapse. */
export function diffView(e, { ctx = 3, max = 600 } = {}) {
  const { lines } = editStats(e);
  const rows = [];
  const keep = lines.map((l) => l.t !== " ");
  const near = (i) => { for (let j = Math.max(0, i - ctx); j <= Math.min(lines.length - 1, i + ctx); j++) if (keep[j]) return true; return false; };
  let skipped = 0;
  const flushSkip = () => { if (skipped) rows.push(h("div", { class: "dl skip" }, h("span", { class: "dg" }, ""), `⋯ ${skipped} unchanged line${skipped > 1 ? "s" : ""}`)); skipped = 0; };
  let shown = 0;
  for (let i = 0; i < lines.length; i++) {
    const l = lines[i];
    if (l.t === " " && !e.write && lines.length > ctx * 2 + 1 && !near(i)) { skipped++; continue; }
    flushSkip();
    if (++shown > max) { rows.push(h("div", { class: "dl skip" }, h("span", { class: "dg" }, ""), `⋯ ${lines.length - i} more lines`)); break; }
    rows.push(h("div", { class: `dl ${l.t === "+" ? "add" : l.t === "-" ? "del" : l.t === "@" ? "hunk" : ""}` },
      h("span", { class: "dg" }, l.t === "@" ? "" : l.t), l.s));
  }
  flushSkip();
  return h("div", { class: `diff mono ${e.write ? "write" : ""}` }, rows);
}

// ---------- activity scenes ----------
// Small looping illustrations, pure DOM + CSS keyframes. With reduced motion
// the CSS stops the animation and the static step icon shows instead.
export function scene(kind) {
  const s = h("div", { class: `scene sc-${kind}`, "aria-hidden": "true" });
  switch (kind) {
    case "terminal":
      s.append(h("div", { class: "sc-lines" }, [62, 40, 74, 30, 55, 68, 36, 50].map((w) => h("i", { style: { width: `${w}%` } }))), h("b", { class: "sc-cursor" }));
      break;
    case "read":
      s.append(h("i", { class: "pg p3" }), h("i", { class: "pg p2" }), h("i", { class: "pg p1" }, h("u"), h("u"), h("u")), h("i", { class: "pg flip" }));
      break;
    case "edit":
      s.append(h("i", { class: "pg p1" }, h("u", { class: "ink" })), h("span", { class: "pen" }, icon("pencil")));
      break;
    case "search":
      s.append(h("div", { class: "grid" }, Array.from({ length: 25 }, () => h("i"))), h("span", { class: "lensi" }, icon("lens")));
      break;
    case "web":
      s.append(h("div", { class: "globe" }, h("i", { class: "m m1" }), h("i", { class: "m m2" }), h("i", { class: "m m3" }), h("i", { class: "eq" })));
      break;
    case "agent":
      s.append(h("i", { class: "hub" }), h("div", { class: "orbit o1" }, h("i")), h("div", { class: "orbit o2" }, h("i")), h("div", { class: "orbit o3" }, h("i")));
      break;
    case "todo":
      s.append(h("div", { class: "ticks" }, [0, 1, 2].map((i) => h("div", { class: `tk tk${i}` }, h("i", {}, icon("check")), h("u")))));
      break;
    default:
      s.append(h("span", { class: "gear g1" }, icon("gear")), h("span", { class: "gear g2" }, icon("gear")));
  }
  s.append(h("span", { class: "sc-static" }, icon(KIND_ICON[kind] || "gear")));
  return s;
}

/** Trail of the last 10 steps, oldest first, with a +N for the rest. */
export function trail(tools, live) {
  const shown = tools.slice(-10);
  const hidden = tools.length - shown.length;
  return h("div", { class: "trail" },
    hidden > 0 ? h("span", { class: "trail-more" }, `+${hidden}`) : null,
    shown.map((t, i) => {
      const isLast = i === shown.length - 1;
      const cls = t.isError ? "bad" : live && isLast && t.output == null ? "live" : "";
      return h("span", { class: `step ${cls}`, title: `${t.name}${oneLine(t) ? ` · ${oneLine(t)}` : ""}` }, icon(KIND_ICON[toolKind(t.name)] || "gear"));
    }));
}

export function stepSummary(tools) {
  const n = tools.length;
  const bad = tools.filter((t) => t.isError).length;
  return `${n} step${n === 1 ? "" : "s"}${bad ? ` · ${bad} failed` : ""}`;
}

// ---------- tool blocks ----------
/** Compact collapsible block for one tool call (raw mode and expanded runs). */
export function toolBlock(it, { live = false, open = null } = {}) {
  const kind = toolKind(it.name);
  const running = it.output == null && live;
  const status = it.isError ? "failed" : it.output == null ? (live ? "running" : "no result") : "done";
  const edits = editsOf(it);
  const plan = todoPlan(it);
  const o = parseInput(it.input);
  const isBash = kind === "terminal";
  const cmd = isBash && o ? (Array.isArray(o.command) ? o.command.join(" ") : o.command || o.cmd || "") : "";
  let stats = null;
  if (edits.length) {
    let add = 0, del = 0;
    for (const e of edits) { const s = editStats(e); add += s.add; del += s.del; }
    stats = h("span", { class: "tb-stats" }, h("span", { class: "add" }, `+${add}`), h("span", { class: "del" }, `−${del}`));
  }
  const det = h("details", { class: `tb k-${kind} ${status.replace(" ", "-")}`, "data-key": it.id });
  if (open ?? (edits.length > 0 && edits.every((e) => editStats(e).lines.length <= 60))) det.open = true;
  det.append(h("summary", {},
    h("span", { class: "tb-ico" }, running ? h("span", { class: "spinner" }) : it.isError ? icon("warn") : icon(KIND_ICON[kind])),
    h("span", { class: "tb-name" }, prettyName(it.name)),
    h("span", { class: "tb-arg mono" }, edits.length ? shortPath(edits[0].path) : oneLine(it)),
    stats,
    h("span", { class: "tb-state" }, status === "done" ? "" : status),
    icon("chevron", "tb-chev")));
  const body = h("div", { class: "tb-body" });
  if (edits.length) {
    for (const e of edits) {
      if (edits.length > 1 || e.write) body.append(h("div", { class: "tb-file mono" }, e.write ? `new content · ${e.path}` : e.path));
      body.append(diffView(e));
    }
    if (it.isError && it.output) body.append(section("Error", it.output, true));
  } else if (plan) {
    body.append(planList(plan));
  } else if (isBash) {
    body.append(h("div", { class: "tb-cmd mono" }, h("span", { class: "prompt" }, "$"), cmd || oneLine(it)));
    if (o && o.description) body.append(h("div", { class: "tb-desc" }, o.description));
    if (it.output != null) {
      const out = h("details", { class: "tb-out", open: (it.output || "").split("\n").length <= 12 || it.isError },
        h("summary", {}, it.isError ? "Error output" : "Output", h("span", { class: "muted" }, ` · ${(it.output || "").split("\n").length} lines`)),
        h("pre", { class: `mono ${it.isError ? "err" : ""}` }, clip(it.output, it.full ? 200000 : 7000) || "(no output)"));
      body.append(out);
    }
  } else {
    if (it.input && String(it.input).trim()) body.append(section("Input", prettyJSON(it.input), false, it.full));
    if (it.output != null) body.append(section(it.isError ? "Error" : "Output", it.output || "(no output)", it.isError, it.full));
  }
  if (it.inTrunc || it.outTrunc) {
    const t = it.outTrunc || it.inTrunc;
    body.append(h("button", { class: "linkbtn small tb-full", "data-full": it.id }, `Show all (${Number(t.len || 0).toLocaleString()} chars)`));
  }
  det.append(body);
  return det;
}
function section(title, text, bad = false, full = false) {
  return h("div", { class: "tb-sec" },
    h("div", { class: `tb-sec-head ${bad ? "err" : ""}` }, title,
      h("button", { class: "linkbtn small", onclick: (e) => { e.preventDefault(); navigator.clipboard.writeText(text); e.target.textContent = "Copied"; setTimeout(() => (e.target.textContent = "Copy"), 1200); } }, "Copy")),
    h("pre", { class: `mono ${bad ? "err" : ""}` }, clip(text, full ? 200000 : 7000)));
}
// Compacted history is already head + tail; a fully loaded result shows up to 200k.
const clip = (s, n = 6000) => { s = String(s ?? ""); return s.length > n ? `${s.slice(0, n)}\n…` : s; };
function prettyJSON(s) { const o = parseInput(s); return o ? JSON.stringify(o, null, 2) : s; }
export function prettyName(n) { return (n || "tool").replace(/^mcp__([^_]+)__/, "$1 · "); }
export const shortPath = (p) => { const parts = (p || "").split("/"); return parts.length > 3 ? `…/${parts.slice(-2).join("/")}` : p; };

export function planList(plan) {
  return h("ol", { class: "plan" }, plan.map((t) => h("li", { class: t.status },
    h("span", { class: "pl-box" }, t.status === "completed" ? icon("check") : t.status === "in_progress" ? h("i") : null),
    h("span", { class: "pl-text" }, t.status === "in_progress" && t.active ? t.active : t.text))));
}

export { esc };

/**
 * Compact glass chip for one tool call in a live run. Entry and the check
 * morph play only for calls that arrived or finished in the last moment
 * (addedAt/doneAt are set for live events only), so re-renders and history
 * stay still.
 */
export function toolChip(it, { live = false, open = false, now = Date.now() } = {}) {
  const kind = toolKind(it.name);
  const st = it.isError ? "bad" : it.output == null ? (live ? "run" : "idle") : "ok";
  const fresh = it.addedAt && now - it.addedAt < 450;
  const just = it.doneAt && now - it.doneAt < 700;
  const edits = editsOf(it);
  const arg = edits.length && edits[0].path ? shortPath(edits[0].path) : clipText(oneLine(it), 46);
  return h("button", {
    class: `tchip k-${kind} ${st}${fresh ? " fresh" : ""}${just ? " just" : ""}${open ? " open" : ""}`, "data-chip": it.id,
    "aria-expanded": open ? "true" : "false", title: `${prettyName(it.name)}${oneLine(it) ? `\n${oneLine(it)}` : ""}`,
  },
  h("span", { class: "tc-ico" }, icon(KIND_ICON[kind] || "gear")),
  h("span", { class: "tc-name" }, prettyName(it.name)),
  arg ? h("span", { class: "tc-arg mono" }, arg) : null,
  h("span", { class: "tc-st" }, st === "run" ? h("i", { class: "tc-spin" }) : st === "ok" ? icon("check", "tc-check") : st === "bad" ? icon("warn") : null));
}
