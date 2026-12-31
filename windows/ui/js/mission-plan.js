// Helm for Windows: the words and sorting behind Mission's Today page and search.
// No DOM and no imports, so tests/mission-plan.test.mjs runs it under node.

const WD = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"];
const WD_LONG = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"];
const MO = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
const MO_LONG = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"];
const arr = (x) => (Array.isArray(x) ? x.filter((v) => v != null) : []);
const num = (x) => (Number.isFinite(Number(x)) ? Number(x) : 0);
const str = (x) => (x == null ? "" : String(x));
const count = (n, one, many = `${one}s`) => `${n} ${n === 1 ? one : many}`;
/** A calendar date as UTC midnight, so the weekday never shifts with the PC's time zone. */
const day = (iso) => { const m = /^(\d{4})-(\d{2})-(\d{2})/.exec(str(iso)); return m ? new Date(Date.UTC(+m[1], +m[2] - 1, +m[3])) : null; };

/** "45 min", "2 h", "2 h 20 min". Rounded to five minutes: these are estimates. */
export function duration(minutes) {
  const m = Math.max(5, Math.round(num(minutes) / 5) * 5);
  const hh = Math.floor(m / 60), mm = m % 60;
  return [hh ? `${hh} h` : "", mm ? `${mm} min` : ""].filter(Boolean).join(" ");
}
/** The focus load in a sentence; "" when nothing is in focus. */
export function loadText(load, focusCount) {
  const mins = num(load && load.minutes), unknown = num(load && load.unknown);
  if (!num(focusCount)) return "";
  if (mins <= 0) return focusCount === 1 ? "No time estimate for the one in focus" : `No time estimates for the ${focusCount} in focus`;
  return `About ${duration(mins)} in focus${unknown ? `, plus ${unknown} with no estimate` : ""}`;
}
/** "Thursday 31 December" */
export function longDate(iso) {
  const d = day(iso);
  return d ? `${WD_LONG[d.getUTCDay()]} ${d.getUTCDate()} ${MO_LONG[d.getUTCMonth()]}` : "";
}
const inDays = (left) => (left === 0 ? "today" : left === 1 ? "tomorrow" : left === -1 ? "yesterday" : left < 0 ? `${-left} days ago` : `in ${left} days`);
/** Agenda day header: "Sat 3 Jan, in 3 days". */
export function dayHead(iso, left) {
  const d = day(iso);
  if (!d) return str(iso);
  const date = `${WD[d.getUTCDay()]} ${d.getUTCDate()} ${MO[d.getUTCMonth()]}`;
  return Number.isFinite(Number(left)) && left !== null && left !== "" ? `${date}, ${inDays(Number(left))}` : date;
}

/** Who a row is for: {text, tone, hint}. The blocker is the server's guess, so it reads as a hint. */
export function whoText(row) {
  if (row && row.who === "agent") return { text: "Agent can take this", tone: "ok", hint: "Nothing in this item's own words stops an agent finishing it" };
  const b = str(row && row.blocker).trim();
  return { text: b ? `Only you: ${b}` : "Only you", tone: "", hint: b ? `Likely needs you for this part: ${b.toLowerCase()}. A guess from the item's own words.` : "Likely needs you. A guess from the item's own words." };
}
const LIVE = new Set(["running", "starting"]);
export const chatLive = (chat) => !!chat && LIVE.has(str(chat.state));
/** The chat a row was handed to: {text, dot, live}; null when there is none. */
export function chatText(chat) {
  if (!chat || !chat.id) return null;
  const live = chatLive(chat);
  return { text: live ? "Agent working" : "Agent finished", dot: live ? (chat.state === "starting" ? "starting" : "running") : "done", live };
}
/** The label on a decision: its track, else the work list it came from in plain words. */
export function decisionLabel(row, trackName = "") {
  if (trackName) return trackName;
  const s = str(row && row.list).replace(/[-_]+/g, " ").trim();
  return s ? s[0].toUpperCase() + s.slice(1) : "Decision";
}
/** Does this row count toward the Mission badge (due today or overdue, or a decision)? */
export const countsToday = (row, today) => !!row && (row.kind === "work" || (!!row.due && str(row.due).slice(0, 10) <= today));

const LISTS = ["focus", "week", "later", "decisions"];
/** Where a row sits on Today: {row, list, index}, or null. */
export function findRow(plan, id) {
  for (const list of LISTS) {
    const i = arr(plan && plan[list]).findIndex((r) => r.id === id);
    if (i >= 0) return { row: plan[list][i], list, index: i };
  }
  return null;
}
/** One of the plan's lists without the rows that are on their way out. */
export const rowsOf = (plan, list, gone) => arr(plan && plan[list]).filter((r) => !(gone && gone.has(r.id)));

/** What moved, grouped by track or area; groups and their lines both newest first. */
export function groupMoved(moved) {
  const groups = new Map();
  for (const m of [...arr(moved)].sort((a, b) => num(b.at) - num(a.at))) {
    const name = str(m.name) || "Other";
    if (!groups.has(name)) groups.set(name, { name, track: m.track || null, items: [] });
    groups.get(name).items.push(m);
  }
  return [...groups.values()];
}
/** Pace for applications or jobs in words: {week, left, met}. */
export function paceText(p) {
  const o = p && typeof p === "object" ? p : {};
  const goal = num(o.goal), done = num(o.submitted);
  const met = goal > 0 && done >= goal;
  const wl = o.weeks_left;
  return {
    week: `${num(o.this_week)} this week, ${num(o.last_week)} last week`,
    left: met ? "Goal reached" : wl == null || !Number.isFinite(Number(wl)) ? "" : Number(wl) <= 1 ? "About a week to go at this pace" : `About ${count(Number(wl), "week")} to go at this pace`,
    met,
  };
}

// ---------- search ----------
const GROUPS = { todo: "To do", decision: "Decisions", track: "R&D tracks", opp: "Opportunities", job: "Jobs", paper: "Papers", dossier: "Dossiers", held: "Held back", note: "Notes", source: "Sources" };
const HIT_ICON = { todo: "check", decision: "question", track: "target", opp: "inbox", job: "helpers", paper: "pages", dossier: "folder", held: "clock", note: "note", source: "file" };
const STAGES = { needs: "waiting on you", todo: "to do", drafted: "drafted", overdue: "overdue", submitted: "submitted", closed: "closed" };
const groupOf = (hit) => (hit.type === "opp" && hit.area === "job" ? "job" : str(hit.type));
export const hitIcon = (hit) => HIT_ICON[groupOf(hit)] || "dot";
/** Hits in groups, best group first (the server sends best first); each hit keeps its place in the flat order as `i`. */
export function groupHits(hits) {
  const groups = new Map();
  arr(hits).forEach((hit) => {
    const g = groupOf(hit);
    if (!groups.has(g)) groups.set(g, { id: g, label: GROUPS[g] || "Other", hits: [] });
    groups.get(g).hits.push(hit);
  });
  let i = 0;
  return [...groups.values()].map((g) => ({ ...g, hits: g.hits.map((hit) => ({ hit, i: i++ })) }));
}
/** The line under a hit's title. An opportunity's stage arrives as a code; say it in words. */
export function hitSub(hit) {
  const sub = str(hit && hit.sub);
  if (hit && hit.type === "decision" && sub === "Decision") return ""; // the group heading already says so
  if (!hit || hit.type !== "opp") return sub;
  const parts = sub.split(", ");
  const last = parts[parts.length - 1];
  if (STAGES[last]) parts[parts.length - 1] = STAGES[last];
  return parts.join(", ");
}
/** Where choosing a hit leads: {to, ...}. `to` is today, track, opps, jobs, files, held, note, source or notebook. */
export function hitRoute(hit) {
  const t = str(hit && hit.type);
  if (t === "todo" || t === "decision") return hit.id ? { to: "today", id: hit.id } : { to: "overview" };
  if (t === "track") return hit.id ? { to: "track", id: hit.id } : { to: "rd" };
  if (t === "opp") return { to: hit.area === "job" ? "jobs" : "opps", id: hit.id || null, title: str(hit.title) };
  if (t === "paper" || t === "dossier") return hit.path ? { to: "files", path: hit.path } : { to: "rd" };
  if (t === "held") return { to: "held", id: hit.id || null };
  if (t === "source") return hit.id && hit.book ? { to: "source", id: hit.id, book: hit.book } : { to: "notebook" };
  if (t === "note") return hit.id ? { to: "note", id: hit.id } : { to: "notebook" };
  return { to: "overview" };
}
