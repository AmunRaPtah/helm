// The Notebook's saving rules against a small stand-in for the box.
// Run from windows/: node --test tests/*.test.mjs
import { after, test } from "node:test";
import assert from "node:assert/strict";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { pathToFileURL } from "node:url";

const source = readFileSync(new URL("../ui/js/notebook-doc.js", import.meta.url), "utf8");
const store = new Map();
globalThis.localStorage = new Proxy({
  getItem: (k) => (store.has(k) ? store.get(k) : null), setItem: (k, v) => { store.set(k, String(v)); }, removeItem: (k) => { store.delete(k); },
}, { ownKeys: () => [...store.keys()], getOwnPropertyDescriptor: (t, k) => (store.has(k) ? { enumerable: true, configurable: true, value: store.get(k) } : undefined) });
// The module's timers must not keep the test run alive.
for (const f of ["setInterval", "setTimeout"]) { const real = globalThis[f]; globalThis[f] = (fn, ms, ...a) => { const t = real(fn, ms, ...a); if (ms >= 100) t.unref(); return t; }; }
globalThis.document = { hidden: false, addEventListener() {} };
globalThis.addEventListener = () => {};
globalThis.HELM = { app: { unlocked: true }, enc: encodeURIComponent, toast() {} };

const dir = mkdtempSync(join(tmpdir(), "helm-notebook-test-"));
after(() => rmSync(dir, { recursive: true, force: true }));
let copies = 0;
/** A fresh copy of the module, as after closing and opening the window. */
async function load(box, address = "https://one.invalid") {
  HELM.api = (...a) => box.api(...a);
  const names = source.match(/import \{([^}]*)\} from "\.\/core\.js";/)[1].split(",").map((x) => x.trim()).filter(Boolean);
  const stub = names.map((n) => (n === "api" ? "const api = (...a) => HELM.api(...a);" : `const ${n} = HELM.${n};`)).join("\n");
  const text = source.replace(/import \{[^}]*\} from "\.\/core\.js";/, stub);
  assert.ok(!/^import /m.test(text), "only core.js is stubbed");
  const file = join(dir, `doc-${copies++}.mjs`);
  writeFileSync(file, text);
  const m = await import(pathToFileURL(file).href);
  m.useServer(address);
  return m;
}
function makeBox() {
  const notes = new Map(), log = [];
  const fail = (code, why) => { throw new Error(`HTTP ${code}: ${why}`); };
  const box = {
    notes, log, before: null, after: null, // hooks: before the box acts, and before its reply gets back
    async api(method, path, body) {
      log.push([method, path, body]);
      if (box.before) await box.before(method, path, body);
      const r = { ...handle(method, path, body) };
      if (box.after) await box.after(method, path, body);
      return r;
    },
  };
  function handle(method, path, body) {
    const id = path.split("/")[3];
    if (method === "POST") {
      if (body.body.length > 1000) fail(413, "This note is too long");
      if (!notes.has(body.id)) notes.set(body.id, { ...body, rev: 1, deleted: null });
      return notes.get(body.id);
    }
    const n = notes.get(id) || fail(404, "No such note");
    if (method === "DELETE") { n.deleted = n.deleted || 1; return {}; }
    if (method === "PATCH") {
      if (body.restore) { if (body.rev !== undefined && body.rev !== n.rev) fail(409, "Changed elsewhere"); n.deleted = null; n.rev++; return n; }
      if (body.rev !== n.rev || n.deleted) fail(409, "Changed elsewhere");
      if ((body.body || "").length > 1000) fail(413, "This note is too long");
      const { rev, ...fields } = body;
      Object.assign(n, fields); n.rev++;
    }
    return n;
  }
  box.edit = (id, text) => { const n = notes.get(id); n.body = text; n.rev++; };
  return box;
}
const offline = () => { throw new Error("Network: no route"); };
const type = (m, d, body, title = "") => { d.title = title; d.body = body; m.edited(d); };
const drafts = () => [...store.keys()].filter((k) => k.startsWith("helm.nb.draft."));
async function start() { store.clear(); const box = makeBox(), m = await load(box); return { box, m }; }
async function saved(m, text) { const d = m.newDoc(); type(m, d, text); await m.flush(d); assert.equal(d.state, "saved"); return d; }
/** As if the window closed: nothing scheduled will run. */
const stop = (...ds) => ds.forEach((d) => { clearTimeout(d.timer); clearTimeout(d.draftTimer); });

test("a new note is saved once under its own 12-hex id and leaves no draft", async () => {
  const { box, m } = await start();
  const d = await saved(m, "Heron count");
  assert.match(d.id, /^[0-9a-f]{12}$/);
  assert.equal(box.notes.get(d.id).body, "Heron count");
  assert.deepEqual(drafts(), []);
});

test("delete saves the latest text first", async () => {
  const { box, m } = await start();
  const d = await saved(m, "one");
  type(m, d, "one and two");
  assert.equal(await m.trashNote(d.id), "trashed");
  assert.equal(box.notes.get(d.id).body, "one and two");
  assert.ok(box.notes.get(d.id).deleted);
  assert.deepEqual(drafts(), []);
});

test("delete asks when the box can't take the text, and only force drops it", async () => {
  const { box, m } = await start();
  const d = m.newDoc();
  box.before = offline;
  type(m, d, "never arrived");
  assert.equal(await m.trashNote(d.id), "unsaved");
  assert.equal(drafts().length, 1);
  assert.ok(!box.log.some(([x]) => x === "DELETE"));
  assert.equal(await m.trashNote(d.id, true), "gone");
  assert.deepEqual(drafts(), []);
  stop(d);
});

test("delete asks when the text was refused or is in conflict", async () => {
  const { box, m } = await start();
  const d = await saved(m, "short");
  type(m, d, "x".repeat(1001));
  assert.equal(await m.trashNote(d.id), "unsaved");
  type(m, d, "mine"); box.edit(d.id, "theirs");
  assert.equal(await m.trashNote(d.id), "unsaved");
  assert.equal(d.state, "conflict");
  assert.equal(box.notes.get(d.id).deleted, null);
  assert.equal(await m.trashNote(d.id, true), "trashed");
  assert.equal(box.notes.get(d.id).body, "theirs");
  stop(d);
});

test("a note trashed elsewhere is a conflict, and Keep mine restores it first", async () => {
  const { box, m } = await start();
  const d = await saved(m, "first");
  box.notes.get(d.id).deleted = 5;
  type(m, d, "second"); await m.flush(d);
  assert.equal(d.state, "conflict");
  assert.ok(d.theirs.deleted);
  await m.keepMine(d);
  assert.equal(d.state, "saved");
  assert.equal(box.notes.get(d.id).body, "second");
  assert.equal(box.notes.get(d.id).deleted, null);
});

test("Keep mine never replaces a trashed version nobody has seen", async () => {
  const { box, m } = await start();
  const d = await saved(m, "first");
  box.notes.get(d.id).deleted = 5;
  type(m, d, "second"); await m.flush(d);
  box.edit(d.id, "newer");
  await assert.rejects(m.keepMine(d), /changed again/);
  assert.equal(d.state, "conflict");
  assert.equal(d.theirs.body, "newer");
  await m.keepBoth(d);
  assert.equal(box.notes.get(d.id).deleted, null);
  assert.deepEqual([...box.notes.values()].map((n) => n.body).sort(), ["newer", "second"]);
});

test("Keep mine creates the note again, same id, when it left the trash", async () => {
  const { box, m } = await start();
  const d = await saved(m, "first");
  box.notes.get(d.id).deleted = 5;
  type(m, d, "second"); await m.flush(d);
  box.notes.delete(d.id);
  await m.keepMine(d);
  assert.equal(d.state, "saved");
  assert.equal(box.notes.get(d.id).body, "second");
});

test("a create or update answered with a trashed note is a conflict", async () => {
  const { box, m } = await start();
  const a = m.newDoc();
  type(m, a, "lost"); box.after = offline; await m.flush(a); box.after = null;
  box.notes.get(a.id).deleted = 5;
  await m.flush(a);
  assert.equal(a.state, "conflict");
  const b = await saved(m, "b1");
  type(m, b, "b2"); box.after = (x) => { if (x === "PATCH") box.notes.get(b.id).deleted = 5; };
  const real = box.api; box.api = async (...q) => { const r = await real(...q); return q[0] === "PATCH" ? { ...r, deleted: 5 } : r; };
  await m.flush(b);
  assert.equal(b.state, "conflict");
  assert.equal(b.body, "b2");
  stop(a, b);
});

test("clearing a new note during its first save clears it on the box too", async () => {
  const { box, m } = await start();
  const d = m.newDoc();
  let go; const gate = new Promise((r) => { go = r; });
  box.after = (x) => (x === "POST" ? gate : null);
  type(m, d, "wrong window"); const saving = m.flush(d);
  await new Promise((r) => setTimeout(r, 5));
  type(m, d, "");
  assert.equal(m.untouched(d), false);
  assert.equal(drafts().length, 1);
  go(); await saving;
  assert.equal(box.notes.get(d.id).body, "");
  assert.equal(d.state, "saved");
  stop(d);
});

test("our own save with a lost reply is not a conflict, also after a restart", async () => {
  const { box, m } = await start();
  const d = await saved(m, "v1");
  type(m, d, "v2"); box.after = offline; await m.flush(d); stop(d);
  type(m, d, "v3"); stop(d); box.after = null;
  const m2 = await load(box);
  m2.recoverDrafts();
  const e = await m2.openDoc(d.id); await m2.flush(e);
  assert.equal(e.state, "saved");
  assert.equal(box.notes.get(d.id).body, "v3");
  assert.deepEqual(drafts(), []);
});

test("somebody else's text after a lost reply is still a conflict", async () => {
  const { box, m } = await start();
  const d = await saved(m, "v1");
  type(m, d, "v2"); box.after = offline; await m.flush(d); stop(d); box.after = null;
  box.edit(d.id, "from the phone");
  type(m, d, "v3"); await m.flush(d);
  assert.equal(d.state, "conflict");
  assert.equal(box.notes.get(d.id).body, "from the phone");
});

test("drafts belong to an address, and move only when asked", async () => {
  const { box, m } = await start();
  box.before = offline;
  const d = m.newDoc(); type(m, d, "for the first box"); await m.flush(d);
  box.before = null;
  assert.equal(m.useServer("https://two.invalid"), true);
  assert.equal(m.recoverDrafts(), 0);
  assert.equal(m.elsewhere().length, 1);
  assert.equal(box.notes.size, 0);
  assert.ok(!drafts()[0].includes("invalid"), "the address itself is not written down");
  m.bringOver(); await new Promise((r) => setTimeout(r, 5));
  assert.equal(box.notes.get(d.id).body, "for the first box");
  assert.deepEqual(drafts(), []);
});

test("an answer from the previous address is ignored", async () => {
  const { box, m } = await start();
  const d = await saved(m, "v1");
  let go; const gate = new Promise((r) => { go = r; });
  box.after = () => gate;
  type(m, d, "v2"); const saving = m.flush(d), read = m.call("GET", `/notebook/notes/${d.id}`);
  await new Promise((r) => setTimeout(r, 5));
  m.useServer("https://two.invalid");
  go();
  await assert.rejects(read, (e) => e === m.STALE);
  await saving;
  assert.equal(d.rev, 1);
  assert.equal(drafts().length, 1);
});

test("text the box can't accept is not sent again until it changes", async () => {
  const { box, m } = await start();
  const d = await saved(m, "ok");
  type(m, d, "x".repeat(1001)); await m.flush(d);
  assert.equal(d.state, "error");
  assert.match(d.err, /too long/);
  const n = box.log.length;
  await m.flush(d); m.flushAll(); await m.flush(d);
  assert.equal(box.log.length, n);
  const m2 = await load(box); m2.recoverDrafts();
  const e = await m2.openDoc(d.id); await m2.flush(e);
  assert.equal(box.log.length, n, "nor after a restart");
  assert.equal(e.state, "error");
  type(m2, e, "short again"); await m2.flush(e);
  assert.equal(e.state, "saved");
  assert.equal(box.notes.get(d.id).body, "short again");
  stop(d, e);
});

test("typing back to the saved text settles as saved", async () => {
  const { box, m } = await start();
  const d = await saved(m, "same"), n = box.log.length;
  type(m, d, "same!"); type(m, d, "same"); await m.flush(d);
  assert.equal(d.state, "saved");
  assert.equal(box.log.length, n);
  assert.deepEqual(drafts(), []);
});

test("a create retried after a lost reply keeps where another device put the note", async () => {
  const { box, m } = await start();
  let lost = true;
  box.after = async () => { if (lost) { lost = false; throw new Error("Network: lost"); } };
  const d = m.newDoc(); type(m, d, "landed"); await m.flush(d);
  assert.equal(d.isNew, true);
  Object.assign(box.notes.get(d.id), { pinned: true, book: "bbbbbbbbbbbb", section: "cccccccccccc" });
  box.before = offline;
  await assert.rejects(m.change(d, { pinned: false }), /isn't saved yet/); // nothing to replay later
  box.before = null;
  const n = box.log.length;
  type(m, d, "landed, and more"); await m.flush(d); stop(d);
  const n1 = box.notes.get(d.id);
  assert.deepEqual([n1.body, n1.pinned, n1.book, n1.section], ["landed, and more", true, "bbbbbbbbbbbb", "cccccccccccc"]);
  assert.deepEqual([d.pinned, d.book, d.section, d.state], [true, "bbbbbbbbbbbb", "cccccccccccc", "saved"]);
  assert.ok(!JSON.stringify(box.log.slice(n + 1)).includes("pinned"), "only text is sent after the create");
});
