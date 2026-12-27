"""Connections graph: R&D tracks, papers, applications and vault notes.

Edges are only drawn from evidence on disk (a note or document that names a track, a paper
that belongs to one, shared work). Links the user draws themselves live in
~/.helm/mission/links.json and are merged in by helmd, so they appear at once.
"""
import os
import re
from collections import defaultdict

from common import CAREER, ROOT, SKIP as BASE_SKIP

VAULT = ROOT + "/knowledge-base"
TEXT_EXT = (".md", ".txt", ".qmd")
SKIP = BASE_SKIP | {"extracted_texts", ".obsidian", ".trash"}
MAX_NOTES = 60


def _read(path, cap=40000):
    try:
        with open(path, encoding="utf-8", errors="replace") as f:
            return f.read(cap)
    except OSError:
        return ""


def _text(path, max_files=25):
    """Names and notes of a folder, shallowest first."""
    if os.path.isfile(path):
        return os.path.basename(path) + "\n" + _read(path)
    out, n = [os.path.basename(path)], 0
    for dp, dn, fn in os.walk(path):
        dn[:] = sorted(d for d in dn if d not in SKIP and not d.startswith("."))
        for f in sorted(fn, key=lambda s: (not s.lower().startswith(("readme", "claude", "charter")), s.lower())):
            if n >= max_files:
                return "\n".join(out)
            if f.lower().endswith(TEXT_EXT):
                out.append(f + "\n" + _read(os.path.join(dp, f)))
                n += 1
    return "\n".join(out)


def _matchers(tracks):
    ms = []
    for t in tracks:
        words = [w for w in t["aliases"] + [t["name"]] if len(w) >= 3]
        pats = [(w.lower(), re.compile(r"(?<![\w-])" + re.escape(w) + r"(?![\w-])", 0 if w.isupper() else re.I))
                for w in words]
        ms.append((t["id"], pats))
    return ms


def _mentions(text, matchers):
    """{track id: times named}"""
    out, low = {}, text.lower()
    for tid, pats in matchers:  # the plain substring test is what keeps this fast
        n = max((len(p.findall(text)) for w, p in pats if w in low), default=0)
        if n:
            out[tid] = n
    return out


def build_graph(data):
    tracks = data["projects"]
    matchers = _matchers(tracks)
    nodes, edges, seen = [], [], set()

    def edge(a, b, why):
        k = tuple(sorted((a, b)))
        if a != b and k not in seen:
            seen.add(k)
            edges.append({"a": a, "b": b, "why": why})

    for t in tracks:
        nodes.append({"id": "p:" + t["id"], "label": t["name"], "type": "track", "theme": t["category"],
                      "last": t["last"], "info": t["desc"], "status": t["status"], "ref": t["id"], "path": t["path"]})
    divisions, paths = defaultdict(list), defaultdict(list)
    for t in tracks:
        for d in t["divisions"]:
            divisions[d].append(t["id"])
        for p in t["paths"]:
            paths[p].append(t["id"])
        named = _mentions("\n".join(_text(p, 8) for p in t["paths"]), matchers)
        for other, n in named.items():
            if n >= 2:  # one passing mention is not a connection
                edge("p:" + t["id"], "p:" + other, "notes name it %d times" % n)
    for shared, why in ((divisions, "same venture division"), (paths, "same folder")):
        for ids in shared.values():
            for i in ids[1:]:
                edge("p:" + ids[0], "p:" + i, why)
    for t in tracks:  # a paper written inside another track's folder came from it
        for o in tracks:
            if t is not o and any(a != b and a.startswith(b + "/") for a in t["paths"] for b in o["paths"]):
                edge("p:" + t["id"], "p:" + o["id"], "lives in its folder")

    for d in data["dossiers"]:
        named = _mentions(_text(d["path"]), matchers)
        top = sorted(named, key=lambda i: -named[i])[:4]
        if not top:
            continue
        nid = "a:" + d["path"]
        nodes.append({"id": nid, "label": d["name"].replace("-", " "), "type": "application", "theme": "Applications",
                      "last": d["last"], "info": d["cat"].replace("-", " "), "status": "", "ref": None, "path": d["path"]})
        for i in top:
            edge(nid, "p:" + i, "application cites it")

    notes = []
    for dp, dn, fn in os.walk(VAULT):
        dn[:] = [x for x in dn if x not in SKIP and not x.startswith(".")]
        for f in fn:
            if not f.endswith(".md"):
                continue
            fp = os.path.join(dp, f)
            named = _mentions(f + "\n" + _read(fp, 20000), matchers)
            if len(named) >= 2:  # a note earns its place by joining things up
                try:
                    notes.append((os.path.getmtime(fp), fp, named))
                except OSError:
                    pass
    notes.sort(key=lambda n: (-len(n[2]), -n[0]))
    for last, fp, named in notes[:MAX_NOTES]:
        nid = "n:" + os.path.relpath(fp, VAULT)
        nodes.append({"id": nid, "label": os.path.basename(fp)[:-3][:80], "type": "note", "theme": "Notes",
                      "last": int(last), "info": os.path.dirname(os.path.relpath(fp, VAULT)) or "Vault", "status": "",
                      "ref": None, "path": fp})
        for i in sorted(named, key=lambda i: -named[i])[:5]:
            edge(nid, "p:" + i, "note names it")
    return {"nodes": nodes, "edges": edges, "suggested": suggest(nodes, edges)}


def suggest(nodes, edges, limit=8):
    """Track pairs with no link that share neighbours, best first."""
    near = defaultdict(set)
    for e in edges:
        near[e["a"]].add(e["b"])
        near[e["b"]].add(e["a"])
    label = {n["id"]: n["label"] for n in nodes}
    tracks = [n["id"] for n in nodes if n["type"] == "track"]
    out = []
    for i, a in enumerate(tracks):
        for b in tracks[i + 1:]:
            if b in near[a]:
                continue
            both = near[a] & near[b]
            # a hub that touches everything says little, so weigh neighbours by how selective they are
            score = sum(1 / len(near[x]) for x in both)
            if len(both) >= 2:
                names = sorted(both, key=lambda x: len(near[x]))[:2]
                out.append({"a": a, "b": b, "score": round(score, 2),
                            "why": "Both connect to " + " and ".join(label[x] for x in names)})
    out.sort(key=lambda s: -s["score"])
    return out[:limit]
