// Helm for Windows: the search field in the Mission header. One box over
// everything Mission knows (to-dos, decisions, tracks, opportunities, jobs,
// papers, dossiers, held items, notes and sources) via GET /mission/search.
// Results drop down in groups; ↑ ↓ move, Enter opens, Esc closes. Every server
// string goes in as a text node.
import { api, h, icon, enc, put } from "./core.js";
import { groupHits, hitIcon, hitSub } from "./mission-plan.js";

const WAIT_MS = 220;

/** `choose(hit)` goes to a hit; `dueChip(iso)` draws a date the way the rest of Mission does. */
export function missionSearch({ choose, dueChip }) {
  const st = { q: "", shown: "", hits: [], sel: 0, seq: 0, open: false, busy: false, err: "", timer: null };
  const input = h("input", {
    type: "search", class: "bx-search mn-find-q", placeholder: "Search Mission", spellcheck: "false", autocomplete: "off", title: "Search Mission (Ctrl+Shift+F)",
    role: "combobox", "aria-label": "Search Mission", "aria-expanded": "false", "aria-controls": "mn-find-list", "aria-autocomplete": "list", "aria-haspopup": "listbox",
  });
  const list = h("div", { class: "mn-find-list", id: "mn-find-list", role: "listbox", "aria-label": "Search results" });
  const note = h("div", { class: "mn-find-note small muted", role: "status" });
  const panel = h("div", { class: "mn-find-panel hidden" }, list, note);
  const el = h("div", { class: "mn-find" }, icon("search", "mn-find-ic"), input, panel);

  const setOpen = (v) => {
    st.open = v && !!st.q;
    panel.classList.toggle("hidden", !st.open);
    input.setAttribute("aria-expanded", String(st.open));
    if (!st.open) input.removeAttribute("aria-activedescendant");
  };
  const mark = (scroll = true) => {
    list.querySelectorAll(".mn-hit").forEach((o) => {
      const on = Number(o.dataset.i) === st.sel;
      o.classList.toggle("sel", on); o.setAttribute("aria-selected", String(on));
      if (on) { input.setAttribute("aria-activedescendant", o.id); if (scroll) o.scrollIntoView({ block: "nearest" }); }
    });
  };
  const draw = () => {
    const groups = groupHits(st.hits);
    put(list, groups.map((g) => h("div", { class: "mn-find-group", role: "group", "aria-label": g.label },
      h("div", { class: "mn-find-head", "aria-hidden": "true" }, g.label, h("span", { class: "mn-count" }, g.hits.length)),
      g.hits.map(({ hit, i }) => h("div", {
        class: "mn-hit", role: "option", id: `mn-hit-${i}`, "data-i": i, "aria-selected": "false",
        onmousemove: () => { if (st.sel !== i) { st.sel = i; mark(false); } },
        onmousedown: (e) => e.preventDefault(), // keep the caret in the field
        onclick: () => pick(i),
      },
      h("span", { class: "mn-kind" }, icon(hitIcon(hit))),
      h("span", { class: "mn-row-text" }, h("span", { class: "mn-title" }, String(hit.title || "Untitled")), hitSub(hit) ? h("span", { class: "mn-sub" }, hitSub(hit)) : null),
      hit.due && hit.type !== "track" ? dueChip(hit.due) : null)))));
    const n = st.hits.length;
    panel.classList.toggle("busy", st.busy); // results for the last words stay, dimmed, until the new ones arrive
    put(note, st.err ? `Search failed: ${st.err}` : st.busy ? [h("span", { class: "spinner", "aria-hidden": "true" }), " Searching…"]
      : n ? `${n} ${n === 1 ? "result" : "results"} · ↑ ↓ move · Enter open · Esc close` : "Nothing found. Try fewer or different words.");
    note.classList.toggle("bad", !!st.err);
    mark();
  };
  const run = async () => {
    const q = st.q, mine = ++st.seq;
    if (!q) { st.hits = []; st.busy = false; setOpen(false); return; }
    st.busy = true; st.err = "";
    draw(); setOpen(document.activeElement === input);
    try {
      const r = await api("GET", `/mission/search?q=${enc(q)}&limit=40`, null, 20);
      if (mine !== st.seq) return;
      // Kept in the order they are shown (group by group), so a row's index is its place in st.hits.
      st.hits = groupHits(Array.isArray(r && r.hits) ? r.hits.filter((x) => x && typeof x === "object") : []).flatMap((g) => g.hits.map((x) => x.hit));
    } catch (e) {
      if (mine !== st.seq) return;
      st.hits = []; st.err = String(e && e.message ? e.message : e).replace(/^HTTP \d+:\s*/, "");
    }
    st.busy = false; st.sel = 0; st.shown = q;
    draw();
  };
  const pick = (i) => {
    const hit = st.hits[i];
    if (!hit) return;
    setOpen(false);
    input.blur();
    choose(hit);
  };
  input.addEventListener("input", () => {
    st.q = input.value.trim();
    clearTimeout(st.timer);
    if (!st.q) { run(); return; }
    st.timer = setTimeout(run, WAIT_MS);
  });
  input.addEventListener("keydown", (e) => {
    if (e.altKey || e.ctrlKey || e.metaKey) return;
    const n = st.hits.length;
    if (e.key === "ArrowDown" || e.key === "ArrowUp") {
      if (!st.q) return;
      e.preventDefault();
      if (!st.open) { setOpen(true); mark(); return; }
      if (n) { st.sel = (st.sel + (e.key === "ArrowDown" ? 1 : -1) + n) % n; mark(); }
    } else if (e.key === "PageDown" || e.key === "PageUp") {
      if (!st.open || !n) return;
      e.preventDefault(); st.sel = Math.max(0, Math.min(n - 1, st.sel + (e.key === "PageDown" ? 8 : -8))); mark();
    } else if (e.key === "Enter") {
      if (!st.q) return;
      e.preventDefault();
      if (st.shown !== st.q) { clearTimeout(st.timer); run(); return; } // the words changed since the last answer: search now
      if (!st.open) { setOpen(true); mark(); } else if (!st.busy) pick(st.sel);
    } else if (e.key === "Escape") {
      // First Esc closes the results and keeps the words; the field's own Esc then clears them.
      if (st.open) { e.preventDefault(); e.stopPropagation(); setOpen(false); }
    }
  });
  input.addEventListener("focus", () => { if (st.q) { setOpen(true); mark(); } });
  el.addEventListener("focusout", (e) => { if (!el.contains(e.relatedTarget)) setOpen(false); });
  return { el, focus: () => { input.focus(); input.select(); } };
}
