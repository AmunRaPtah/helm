import os

from . import catalog

# The harnesses a new chat can use. Adapters for retired ones (cc, codex, glm,
# dsv, sukuna, venice, api) stay in adapters.py so old chats still open.
# Paths are absolute because helmd's systemd PATH differs from a login shell's.
_BASE = [
    {"id": "claude", "name": "Claude Code", "command": "claude", "path": "/usr/local/bin/claude"},
    {"id": "pc", "name": "Claude Code PC", "command": "ssh", "host": "pc"},
    {"id": "ds", "name": "DS", "command": "ds", "path": "/root/.local/bin/ds"},
    {"id": "khermes", "name": "khermes", "command": "khermes", "path": "/root/.local/bin/khermes",
     "note": "Starts a free GPU, so the first reply takes a few minutes"},
    {"id": "agy", "name": "Antigravity", "command": "agy", "path": "/root/.local/bin/agy"},
]
HARNESS_IDS = {h["id"] for h in _BASE}


def get_harnesses() -> list:
    """`models` stays a plain list of ids (older clients read it); `model_info`
    carries the names to show for them."""
    out = []
    for base in _BASE:
        h = {"note": None, "host": "box", "supports_profiles": False, "profiles": [], **base}
        path = h.pop("path", None)
        if h["id"] == "pc":
            from . import pc
            h["available"] = pc.online(block=False)
            h["default_cwd"] = pc.PC_HOME
            if not h["available"]:
                h["note"] = "PC is offline"
        else:
            h["available"] = os.access(path, os.X_OK)
        catalog.refresh_if_old(h["id"])
        h["model_info"] = catalog.model_info(h["id"])
        h["models"] = [m["id"] for m in h["model_info"]]
        h["default_model"] = catalog.default_model(h["id"])
        h["default_model_name"] = catalog.label(h["default_model"])
        out.append(h)
    return out
