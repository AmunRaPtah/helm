// Ctrl+K command palette over every module's provideCommands(), and the
// Ctrl+/ shortcuts sheet. Matching: every whitespace term must hit the title,
// group or keywords; title-prefix hits rank first.
import { h, icon, modal, paletteCommands, openModals } from "./core.js";

let open = false;

export async function openPalette(initial = "") {
  if (open) return;
  open = true;
  const q = h("input", { class: "pal-q", placeholder: "Type a command, session or view…", spellcheck: "false", autocomplete: "off", value: initial });
  const list = h("ul", { class: "pal-list", role: "listbox" });
  const all = paletteCommands();
  let hits = [], sel = 0;
  const score = (c, terms) => {
    const t = c.title.toLowerCase();
    const hay = `${t} ${(c.group || "").toLowerCase()} ${(c.keywords || "").toLowerCase()}`;
    if (!terms.every((x) => hay.includes(x))) return -1;
    return (terms.length && t.startsWith(terms[0]) ? 0 : 10) + (terms.length && t.includes(terms[0]) ? 0 : 5);
  };
  const draw = () => {
    const terms = q.value.toLowerCase().split(/\s+/).filter(Boolean);
    hits = all.map((c, i) => ({ c, s: score(c, terms), i })).filter((x) => x.s >= 0)
      .sort((a, b) => (terms.length ? a.s - b.s : 0) || a.i - b.i).slice(0, 80).map((x) => x.c);
    sel = Math.min(sel, Math.max(0, hits.length - 1));
    let lastGroup = null;
    const rows = [];
    hits.forEach((c, i) => {
      if (!terms.length && c.group !== lastGroup) { rows.push(h("li", { class: "pal-group", role: "presentation" }, c.group)); lastGroup = c.group; }
      rows.push(h("li", { class: `pal-opt ${i === sel ? "sel" : ""}`, role: "option", "aria-selected": i === sel, onmousemove: () => { if (sel !== i) { sel = i; mark(); } }, onclick: () => run(i) },
        c.dot ? h("i", { class: `sdot ${c.dot}` }) : h("span", { class: "pal-ico" }, icon(c.icon || "command")),
        h("span", { class: "pal-title" }, c.title),
        terms.length ? h("span", { class: "pal-grp small muted" }, c.group) : null,
        c.hint ? h("kbd", {}, c.hint) : null));
    });
    if (!hits.length) rows.push(h("li", { class: "pal-none muted" }, "No matching command"));
    list.replaceChildren(...rows);
    mark();
  };
  const mark = () => {
    list.querySelectorAll(".pal-opt").forEach((el, i) => { el.classList.toggle("sel", i === sel); el.setAttribute("aria-selected", i === sel); if (i === sel) el.scrollIntoView({ block: "nearest" }); });
  };
  let closeFn = null;
  const run = (i) => {
    const c = hits[i];
    if (!c) return;
    closeFn(null);
    setTimeout(() => { try { c.run(); } catch (e) { console.error(e); } }, 0);
  };
  q.addEventListener("input", () => { sel = 0; draw(); });
  q.addEventListener("keydown", (e) => {
    if (e.key === "ArrowDown") { e.preventDefault(); sel = Math.min(hits.length - 1, sel + 1); mark(); }
    else if (e.key === "ArrowUp") { e.preventDefault(); sel = Math.max(0, sel - 1); mark(); }
    else if (e.key === "PageDown") { e.preventDefault(); sel = Math.min(hits.length - 1, sel + 8); mark(); }
    else if (e.key === "PageUp") { e.preventDefault(); sel = Math.max(0, sel - 8); mark(); }
    else if (e.key === "Enter") { e.preventDefault(); run(sel); }
  });
  draw();
  await modal("", (close) => { closeFn = close; return h("div", { class: "pal" }, h("div", { class: "pal-head" }, icon("search"), q), list); }, [], { wide: true, cls: "palette" });
  open = false;
}

export const SHORTCUTS = [
  ["General", [
    ["Ctrl+K", "Command palette"],
    ["Ctrl+/", "This list"],
    ["Ctrl+L", "Lock Helm"],
    ["Ctrl+1 … 5", "Chats, Box, Files, Drop, Settings"],
    ["Ctrl+6", "PC (the Windows PC)"],
    ["Ctrl+7", "Mission (box-wide dashboard)"],
    ["Ctrl+B", "Collapse or expand the navigation pane"],
    ["Shift+F10", "Context menu (or right-click)"],
    ["Esc", "Close dialog or palette"],
  ]],
  ["Sessions", [
    ["Ctrl+N", "New session"],
    ["Ctrl+F", "Search sessions"],
    ["Alt+↑ / Alt+↓", "Previous / next session"],
    ["↑ ↓ Enter", "Move through search results, open"],
    ["Ctrl+.", "Interrupt the running turn"],
    ["Ctrl+M", "Switch model"],
  ]],
  ["Composer", [
    ["Enter", "Send"],
    ["Shift+Enter", "New line"],
    ["/", "Slash commands (↑ ↓ Tab to pick)"],
    ["Ctrl+Enter", "Start (in New session)"],
  ]],
  ["Mission", [
    ["↑ ↓ Enter", "Move through rows, open or expand"],
    ["A", "Today and R&D: hand to agent or open its chat"],
    ["Delete / S", "Today: done / snooze"],
    ["K", "Held back: keep an item"],
    ["C / G", "R&D: new chat here / show in graph"],
    ["O / L", "Open folder / open link"],
    ["Arrows, + - 0", "Graph: pan, zoom, fit"],
    ["Alt+N", "New quick note"],
    ["Ctrl+E", "Notebook: write or read"],
    ["Ctrl+S", "Notebook: save now"],
    ["Ctrl+Shift+9", "Notebook: checklist"],
    ["Alt+Left", "Notebook: back"],
    ["Ctrl+F", "Search the current tab"],
    ["Ctrl+Shift+F", "Search all of Mission"],
    ["Ctrl+R / F5", "Refresh Mission"],
  ]],
  ["Side panel", [
    ["Ctrl+\\", "Toggle the panel"],
    ["Ctrl+Shift+1 / 2 / 3", "Changes, Preview, Terminal"],
  ]],
];

export function showShortcuts() {
  if ([...openModals].length) return;
  modal("Keyboard shortcuts", h("div", { class: "keys" },
    SHORTCUTS.map(([g, rows]) => h("section", { class: "keys-sec" }, h("h4", {}, g),
      h("dl", {}, rows.map(([k, d]) => [h("dt", {}, k.split(" / ").map((x, i) => [i ? " / " : null, h("kbd", {}, x)])), h("dd", {}, d)]))))),
  [{ label: "Close", kind: "primary", result: null }], { wide: true });
}
