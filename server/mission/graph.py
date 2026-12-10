"""Connections graph for mission control.

Nodes: projects, papers, application folders.
Edges are only drawn from evidence on disk:
  - a project's own README/CLAUDE/top-level notes naming another project
  - a paper linked to a project in tags.json, or its text naming one
  - an application folder whose name or documents name a project
"""
import os
import re

GENERIC = {"system", "bridge", "oracle", "research", "publications", "imprint", "signet",
           "sigils", "pihole", "magnus", "meridian", "aqueduct", "leviathan", "prometheus"}
TEXT_EXT = (".md", ".txt", ".qmd", ".json", ".yml", ".yaml")
SKIP = {".git", "node_modules", ".venv", "venv", "__pycache__", "logs", "data", ".next",
        "dist", "build", ".cache", "screenshots", "backups", "extracted_texts"}


def _read(path, cap=40000):
    try:
        with open(path, encoding="utf-8", errors="replace") as f:
            return f.read(cap)
    except OSError:
        return ""


def _top_text(path, max_files=8):
    """Top-level notes of a folder (README, CLAUDE, other .md)."""
    out, n = [], 0
    try:
        names = sorted(os.listdir(path), key=lambda s: (not s.lower().startswith(("readme", "claude")), s.lower()))
    except OSError:
        return ""
    for name in names:
        if n >= max_files:
            break
        fp = os.path.join(path, name)
        if name.lower().endswith((".md", ".txt")) and os.path.isfile(fp):
            out.append(_read(fp))
            n += 1
    return "\n".join(out)


def _deep_text(path, max_files=30):
    out, n = [os.path.basename(path)], 0
    if os.path.isfile(path):
        return os.path.basename(path) + "\n" + _read(path)
    for dp, dn, fn in os.walk(path):
        dn[:] = [d for d in dn if d not in SKIP and not d.startswith(".")]
        out.append(os.path.basename(dp))
        for f in sorted(fn):
            out.append(f)
            if n < max_files and f.lower().endswith(TEXT_EXT):
                out.append(_read(os.path.join(dp, f)))
                n += 1
    return "\n".join(out)


def _matchers(projects):
    ms = []
    for p in projects:
        name, path = p["name"], p["path"]
        pats = [re.compile(re.escape(path) + r"(?![\w-])")]
        if len(name) >= 6 and name.lower() not in GENERIC:
            pats.append(re.compile(r"(?<![\w/-])" + re.escape(name) + r"(?![\w-])", re.I))
        ms.append((name, pats))
    return ms


def _mentions(text, matchers, skip=None):
    found = []
    for name, pats in matchers:
        if name == skip:
            continue
        if any(p.search(text) for p in pats):
            found.append(name)
    return found


def build_graph(data):
    projects = data["projects"]
    theme = {p["name"]: p["theme"] for p in projects}
    matchers = _matchers(projects)
    nodes, edges, seen = [], [], set()

    def edge(a, b, why):
        k = tuple(sorted((a, b)))
        if a == b or k in seen:
            return
        seen.add(k)
        edges.append({"a": a, "b": b, "why": why})

    for p in projects:
        nodes.append({"id": "p:" + p["name"], "label": p["name"], "type": "project",
                      "theme": p["theme"], "last": p["last"], "info": p["desc"]})
    for p in projects:
        for other in _mentions(_top_text(p["path"]), matchers, skip=p["name"]):
            edge("p:" + p["name"], "p:" + other, "notes mention")

    for pa in data["papers"]:
        pid = "r:" + pa["path"]
        linked = pa.get("project") or ""
        names = set(_mentions(_deep_text(pa["path"], 12), matchers))
        if linked in theme:
            names.add(linked)
        nodes.append({"id": pid, "label": pa["title"], "type": "paper",
                      "theme": theme.get(linked, "Research & science"), "last": pa["last"],
                      "info": "Stage: " + pa["stage"] + (" (guessed)" if pa.get("inferred") else "")})
        for n in sorted(names):
            if n == "publications" or n == "research":
                continue
            edge(pid, "p:" + n, "paper from this project" if n == linked else "paper mentions")

    for d in data["dossiers"]:
        names = [n for n in _mentions(_deep_text(d["path"]), matchers)
                 if n not in ("grantfinder", "jobfinder", "mission-control")]
        if not names:
            continue
        did = "a:" + d["path"]
        nodes.append({"id": did, "label": d["cat"] + " / " + d["name"], "type": "application",
                      "theme": "Opportunities & career", "last": d["last"],
                      "info": "%d files in %s" % (d["files"], d["path"])})
        for n in names:
            edge(did, "p:" + n, "application cites")
    return {"nodes": nodes, "edges": edges}
