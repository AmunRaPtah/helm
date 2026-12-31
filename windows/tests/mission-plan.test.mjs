// The words and sorting behind Mission's Today page and search.
// Run from windows/: node --test tests/*.test.mjs
import { after, test } from "node:test";
import assert from "node:assert/strict";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { pathToFileURL } from "node:url";

// The UI has no package.json of its own, so node reads .js as CommonJS: load a .mjs copy.
const source = readFileSync(new URL("../ui/js/mission-plan.js", import.meta.url), "utf8");
assert.ok(!/^import /m.test(source), "mission-plan.js stays free of imports");
const dir = mkdtempSync(join(tmpdir(), "helm-mission-test-"));
after(() => rmSync(dir, { recursive: true, force: true }));
writeFileSync(join(dir, "plan.mjs"), source);
const P = await import(pathToFileURL(join(dir, "plan.mjs")).href);

test("the focus load reads as a sentence", () => {
  assert.equal(P.loadText({ minutes: 140, unknown: 0 }, 4), "About 2 h 20 min in focus");
  assert.equal(P.loadText({ minutes: 140, unknown: 1 }, 4), "About 2 h 20 min in focus, plus 1 with no estimate");
  assert.equal(P.loadText({ minutes: 43, unknown: 0 }, 1), "About 45 min in focus");
  assert.equal(P.loadText({ minutes: 120, unknown: 0 }, 2), "About 2 h in focus");
  assert.equal(P.loadText({ minutes: 0, unknown: 3 }, 3), "No time estimates for the 3 in focus");
  assert.equal(P.loadText({ minutes: 0, unknown: 1 }, 1), "No time estimate for the one in focus");
  assert.equal(P.loadText({ minutes: 60, unknown: 0 }, 0), "", "nothing in focus, nothing to say");
  assert.equal(P.loadText(null, 2), "No time estimates for the 2 in focus", "a missing load is no estimate, not a crash");
  assert.equal(P.duration(2), "5 min", "never rounds an estimate down to nothing");
});

test("dates keep their weekday whatever the PC's time zone", () => {
  assert.equal(P.dayHead("2027-01-03", 3), "Sun 3 Jan, in 3 days");
  assert.equal(P.dayHead("2026-12-31", 0), "Thu 31 Dec, today");
  assert.equal(P.dayHead("2027-01-01", 1), "Fri 1 Jan, tomorrow");
  assert.equal(P.dayHead("2027-01-01", null), "Fri 1 Jan");
  assert.equal(P.dayHead("soon", 2), "soon", "an odd date is shown as it came");
  assert.equal(P.longDate("2026-12-31"), "Thursday 31 December");
  assert.equal(P.longDate(""), "");
});

test("who a row is for, and the chat it was handed to", () => {
  assert.equal(P.whoText({ who: "agent", blocker: "" }).text, "Agent can take this");
  assert.equal(P.whoText({ who: "agent" }).tone, "ok");
  assert.equal(P.whoText({ who: "you", blocker: "Video" }).text, "Only you: Video");
  assert.equal(P.whoText({ who: "you", blocker: "" }).text, "Only you");
  assert.equal(P.whoText({}).text, "Only you", "an older box that says nothing leaves the row with the user");
  assert.equal(P.chatText(null), null);
  assert.equal(P.chatText({ state: "running" }), null, "a chat with no id cannot be opened");
  assert.deepEqual(P.chatText({ id: "a", state: "running" }), { text: "Agent working", dot: "running", live: true });
  assert.deepEqual(P.chatText({ id: "a", state: "starting" }), { text: "Agent working", dot: "starting", live: true });
  assert.deepEqual(P.chatText({ id: "a", state: "idle" }), { text: "Agent finished", dot: "done", live: false });
  assert.equal(P.chatLive({ id: "a", state: "exited" }), false);
});

test("a decision is labelled by its track, else its work list in plain words", () => {
  assert.equal(P.decisionLabel({ list: "job-campaign-500" }), "Job campaign 500");
  assert.equal(P.decisionLabel({ list: "job-campaign-500", track: "x" }, "Job search"), "Job search");
  assert.equal(P.decisionLabel({}), "Decision");
});

test("the badge counts decisions and what is due today or overdue", () => {
  const today = "2026-12-31";
  assert.equal(P.countsToday({ kind: "work", due: null }, today), true);
  assert.equal(P.countsToday({ kind: "opps500", due: "2026-12-31" }, today), true);
  assert.equal(P.countsToday({ kind: "opps500", due: "2026-12-20" }, today), true);
  assert.equal(P.countsToday({ kind: "opps500", due: "2027-01-01" }, today), false);
  assert.equal(P.countsToday({ kind: "task", due: null }, today), false);
});

test("rows are found in whichever list holds them, and leave at once", () => {
  const plan = { focus: [{ id: "a" }], week: [{ id: "b" }], later: [{ id: "c" }, { id: "d" }], decisions: [{ id: "e" }] };
  assert.deepEqual(P.findRow(plan, "d"), { row: { id: "d" }, list: "later", index: 1 });
  assert.equal(P.findRow(plan, "e").list, "decisions");
  assert.equal(P.findRow(plan, "zz"), null);
  assert.equal(P.findRow(null, "a"), null);
  assert.deepEqual(P.rowsOf(plan, "later", new Map([["c", {}]])).map((r) => r.id), ["d"]);
  assert.deepEqual(P.rowsOf(plan, "agents", new Map()), [], "a list the box did not send is empty");
});

test("what moved is grouped by name, newest first", () => {
  const g = P.groupMoved([
    { at: 10, text: "old commit", kind: "commit", track: "t1", name: "Track one" },
    { at: 30, text: "sent", kind: "submitted", track: null, name: "Applications" },
    { at: 20, text: "new commit", kind: "commit", track: "t1", name: "Track one" },
  ]);
  assert.deepEqual(g.map((x) => x.name), ["Applications", "Track one"]);
  assert.deepEqual(g[1].items.map((x) => x.text), ["new commit", "old commit"]);
  assert.equal(g[1].track, "t1");
  assert.equal(g[0].track, null);
  assert.deepEqual(P.groupMoved(undefined), []);
});

test("pace says this week against last, and how long is left", () => {
  assert.deepEqual(P.paceText({ submitted: 68, goal: 500, this_week: 48, last_week: 2, weeks_left: 34 }),
    { week: "48 this week, 2 last week", left: "About 34 weeks to go at this pace", met: false });
  assert.equal(P.paceText({ submitted: 10, goal: 500, this_week: 0, last_week: 0, weeks_left: null }).left, "", "no pace, no forecast");
  assert.equal(P.paceText({ submitted: 499, goal: 500, weeks_left: 1 }).left, "About a week to go at this pace");
  assert.deepEqual(P.paceText({ submitted: 500, goal: 500, this_week: 3, last_week: 1, weeks_left: null }), { week: "3 this week, 1 last week", left: "Goal reached", met: true });
  assert.equal(P.paceText(null).week, "0 this week, 0 last week");
});

test("search hits are grouped in the order the box ranked them", () => {
  const hits = [
    { type: "decision", title: "d1", id: "1" }, { type: "opp", title: "o1", id: "2", area: "job" },
    { type: "decision", title: "d2", id: "3" }, { type: "opp", title: "o2", id: "4" }, { type: "todo", title: "t1", id: "5" },
  ];
  const g = P.groupHits(hits);
  assert.deepEqual(g.map((x) => x.label), ["Decisions", "Jobs", "Opportunities", "To do"]);
  assert.deepEqual(g.flatMap((x) => x.hits.map((y) => y.i)), [0, 1, 2, 3, 4], "arrow keys walk the list top to bottom");
  assert.deepEqual(g.flatMap((x) => x.hits.map((y) => y.hit.title)), ["d1", "d2", "o1", "o2", "t1"]);
  const flat = g.flatMap((x) => x.hits.map((y) => y.hit));
  assert.deepEqual(P.groupHits(flat).flatMap((x) => x.hits.map((y) => y.hit)), flat, "a list already in shown order keeps it, so an index means the same row");
  assert.deepEqual(P.groupHits(null), []);
  assert.equal(P.hitSub({ type: "decision", sub: "Decision" }), "", "the group heading already says it is a decision");
  assert.equal(P.hitIcon({ type: "opp", area: "job" }), "helpers");
  assert.equal(P.hitIcon({ type: "mystery" }), "dot");
  assert.equal(P.hitSub({ type: "opp", sub: "Wiley, needs" }), "Wiley, waiting on you");
  assert.equal(P.hitSub({ type: "opp", sub: "needs" }), "waiting on you");
  assert.equal(P.hitSub({ type: "track", sub: "Ventures, moving" }), "Ventures, moving");
});

test("choosing a hit leads to the right place", () => {
  assert.deepEqual(P.hitRoute({ type: "todo", id: "a1" }), { to: "today", id: "a1" });
  assert.deepEqual(P.hitRoute({ type: "decision", id: "a2" }), { to: "today", id: "a2" });
  assert.deepEqual(P.hitRoute({ type: "track", id: "t1" }), { to: "track", id: "t1" });
  assert.deepEqual(P.hitRoute({ type: "opp", id: "o1", title: "Grant", area: "opportunity" }), { to: "opps", id: "o1", title: "Grant" });
  assert.deepEqual(P.hitRoute({ type: "opp", id: "o2", title: "Role", area: "job" }), { to: "jobs", id: "o2", title: "Role" });
  assert.equal(P.hitRoute({ type: "opp", title: "No area" }).to, "opps");
  assert.deepEqual(P.hitRoute({ type: "paper", path: "/root/p" }), { to: "files", path: "/root/p" });
  assert.deepEqual(P.hitRoute({ type: "dossier", path: "/root/d" }), { to: "files", path: "/root/d" });
  assert.deepEqual(P.hitRoute({ type: "paper" }), { to: "rd" }, "a paper with no folder still lands on R&D");
  assert.deepEqual(P.hitRoute({ type: "held", id: "h1" }), { to: "held", id: "h1" });
  assert.deepEqual(P.hitRoute({ type: "note", id: "n1" }), { to: "note", id: "n1" });
  assert.deepEqual(P.hitRoute({ type: "source", id: "s1", book: "b1" }), { to: "source", id: "s1", book: "b1" });
  assert.deepEqual(P.hitRoute({ type: "source", id: "s1" }), { to: "notebook" });
  assert.deepEqual(P.hitRoute({ type: "something-new" }), { to: "overview" });
});
