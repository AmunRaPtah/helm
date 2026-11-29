// Tiny regex syntax highlighter for the Preview tab. Not a parser: one pass
// over the text with a per-language alternation of comment / string / number /
// keyword patterns, emitting escaped spans. Good enough to read code.
import { esc } from "./core.js";

const KW = {
  js: "async await break case catch class const continue default delete do else export extends false finally for from function if import in instanceof let new null of return static super switch this throw true try typeof undefined var void while yield",
  py: "and as assert async await break class continue def del elif else except False finally for from global if import in is lambda None nonlocal not or pass raise return self True try while with yield",
  rs: "as async await break const continue crate dyn else enum extern false fn for if impl in let loop match mod move mut pub ref return self Self static struct super trait true type unsafe use where while",
  go: "break case chan const continue default defer else fallthrough for func go goto if import interface map nil package range return select struct switch type var true false",
  swift: "actor associatedtype async await break case catch class continue default defer do else enum extension false fileprivate for func guard if import in init inout internal let nil private protocol public return self Self some static struct switch throw throws true try var where while",
  sh: "if then else elif fi for while until do done case esac function in return local export set unset echo exit source",
  c: "auto break case char const continue default do double else enum extern float for goto if int long register return short signed sizeof static struct switch typedef union unsigned void volatile while class public private protected namespace template typename virtual new delete true false nullptr",
  sql: "select from where and or not insert into values update set delete create table index view drop alter join left right inner outer on group by order having limit offset as distinct null is in like between case when then else end primary key",
};
const LANG = {
  js: "js", mjs: "js", cjs: "js", ts: "js", tsx: "js", jsx: "js", json: "json",
  py: "py", rs: "rs", go: "go", swift: "swift", sh: "sh", bash: "sh", zsh: "sh",
  c: "c", h: "c", cpp: "c", cc: "c", hpp: "c", java: "c", kt: "c", cs: "c",
  sql: "sql", css: "css", scss: "css", html: "html", xml: "html", svg: "html", vue: "html",
  yml: "yaml", yaml: "yaml", toml: "yaml", ini: "yaml", conf: "yaml", env: "yaml",
  md: "md", markdown: "md", diff: "diff", patch: "diff",
};
export function langOf(name) {
  const n = (name || "").toLowerCase().split("/").pop();
  if (n === "dockerfile" || n === "makefile") return "sh";
  return LANG[n.split(".").pop()] || null;
}

const STR = String.raw`"(?:[^"\\\n]|\\.)*"|'(?:[^'\\\n]|\\.)*'`;
const NUM = String.raw`\b(?:0x[\da-fA-F]+|\d+(?:\.\d+)?(?:e[+-]?\d+)?)\b`;
function rules(lang) {
  const kw = KW[lang] ? `\\b(?:${KW[lang].split(" ").join("|")})\\b` : null;
  const hashC = ["py", "sh", "yaml"].includes(lang);
  const parts = [];
  if (lang === "py") parts.push(["s", String.raw`"""[\s\S]*?"""|'''[\s\S]*?'''`]);
  if (!hashC && lang !== "sql") parts.push(["c", String.raw`\/\*[\s\S]*?\*\/|\/\/[^\n]*`]);
  if (hashC) parts.push(["c", String.raw`#[^\n]*`]);
  if (lang === "sql") parts.push(["c", String.raw`--[^\n]*`]);
  if (lang === "js") parts.push(["s", "`(?:[^`\\\\]|\\\\.)*`"]);
  parts.push(["s", STR], ["n", NUM]);
  if (kw) parts.push(["k", kw]);
  if (lang !== "sh") parts.push(["f", String.raw`\b[A-Za-z_]\w*(?=\s*\()`]);
  return parts;
}
const cache = new Map();
function compiled(lang) {
  if (!cache.has(lang)) {
    const parts = rules(lang);
    cache.set(lang, { re: new RegExp(parts.map(([, p]) => `(${p})`).join("|"), lang === "sql" ? "gi" : "g"), cls: parts.map(([c]) => c) });
  }
  return cache.get(lang);
}

/** Highlight `text` as `lang`; returns HTML (already escaped). */
export function highlight(text, lang) {
  if (!lang || text.length > 400000) return esc(text);
  if (lang === "json") lang = "js";
  if (lang === "diff") return text.split("\n").map((l) => `<span class="${l.startsWith("+") ? "hl-add" : l.startsWith("-") ? "hl-del" : l.startsWith("@@") ? "hl-hunk" : ""}">${esc(l)}</span>`).join("\n");
  if (lang === "md") return esc(text).replace(/^(#{1,6} .*)$/gm, '<span class="hl-k">$1</span>').replace(/(`[^`\n]+`)/g, '<span class="hl-s">$1</span>');
  if (lang === "html") return esc(text).replace(/(&lt;\/?[\w-]+)/g, '<span class="hl-k">$1</span>').replace(/(&quot;[^&]*?&quot;)/g, '<span class="hl-s">$1</span>').replace(/(&lt;!--[\s\S]*?--&gt;)/g, '<span class="hl-c">$1</span>');
  if (lang === "css") return esc(text).replace(/(\/\*[\s\S]*?\*\/)/g, '<span class="hl-c">$1</span>').replace(/([\w-]+)(\s*:)/g, '<span class="hl-k">$1</span>$2').replace(/(#[\da-fA-F]{3,8}\b|\b\d+(?:\.\d+)?(?:px|em|rem|%|s|ms|vh|vw)?\b)/g, '<span class="hl-n">$1</span>');
  if (lang === "yaml") lang = "yaml";
  const { re, cls } = compiled(lang);
  let out = "", last = 0, m;
  re.lastIndex = 0;
  while ((m = re.exec(text))) {
    if (!m[0]) { re.lastIndex++; continue; }
    out += esc(text.slice(last, m.index));
    const g = m.findIndex((x, i) => i > 0 && x !== undefined) - 1;
    out += `<span class="hl-${cls[g]}">${esc(m[0])}</span>`;
    last = m.index + m[0].length;
  }
  out += esc(text.slice(last));
  if (lang === "yaml") out = out.replace(/^(\s*-?\s*)([\w.-]+)(\s*[:=])/gm, '$1<span class="hl-k">$2</span>$3');
  return out;
}
