#!/usr/bin/env python3
"""Dev shim: run the Helm Windows UI in an ordinary browser against helmd.

Development only. It lives outside ui/ (tauri's frontendDist), so it is never
bundled. It serves ui/ and injects /__shim.js into index.html at serve time,
which fakes window.__TAURI__ and forwards invoke() calls to this process. The
bearer token is read from ~/.helm/token (or $HELM_TOKEN_FILE) at startup and
held in memory; it is never written to disk or sent to the browser.

    python3 windows/tools/devshim.py [--port 8765] [--helmd http://10.66.66.1:3340]

Binds 127.0.0.1 only. Any password unlocks (there is no seal here). File
pickers return $HELM_SHIM_PICK (a ':'-separated list of local paths) or null;
save dialogs write under /tmp/helm-shim-downloads/. For drag-drop tests,
window.__helmShimDrag(type, paths) fires the webview drag-drop listeners
("enter" | "over" | "leave" | "drop").
"""
import argparse
import asyncio
import json
import os
import pathlib

import aiohttp
from aiohttp import web

UI = pathlib.Path(__file__).resolve().parent.parent / "ui"
CONF = pathlib.Path(__file__).resolve().parent.parent / "src-tauri" / "tauri.conf.json"
DL_DIR = pathlib.Path("/tmp/helm-shim-downloads")

SHIM_JS = r"""
(() => {
  const listeners = new Map();
  let evq = [];
  const es = new WebSocket(`ws://${location.host}/__events`);
  es.onmessage = (m) => { const { event, payload } = JSON.parse(m.data); (listeners.get(event) || []).forEach((f) => f({ event, payload })); };
  const dragFns = [];
  window.__helmShimDrag = (type, paths = []) => dragFns.forEach((f) => f({ payload: { type, paths, position: { x: 0, y: 0 } } }));
  async function invoke(cmd, args = {}, opts = {}) {
    // Raw bodies (Uint8Array/ArrayBuffer) go as-is with their headers, like Tauri's ipc protocol.
    const raw = args instanceof ArrayBuffer || ArrayBuffer.isView(args);
    const r = raw
      ? await fetch("/__invoke_raw", { method: "POST", headers: { ...(opts.headers || {}), "x-shim-cmd": cmd, "content-type": "application/octet-stream" }, body: args })
      : await fetch("/__invoke", { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ cmd, args }) });
    const j = await r.json();
    if (!j.ok) throw j.error;
    return j.value;
  }
  window.__TAURI__ = {
    core: { invoke },
    event: { listen: async (name, fn) => { if (!listeners.has(name)) listeners.set(name, []); listeners.get(name).push(fn); return () => listeners.set(name, listeners.get(name).filter((x) => x !== fn)); } },
    app: { getVersion: () => invoke("__version") },
    dialog: { open: (o) => invoke("__pick", o || {}), save: (o) => invoke("__save", o || {}) },
    webview: { getCurrentWebview: () => ({ onDragDropEvent: async (fn) => { dragFns.push(fn); return () => dragFns.splice(dragFns.indexOf(fn), 1); } }) },
  };
  window.__HELM_SHIM__ = true;
})();
"""


class Shim:
    def __init__(self, helmd: str, token: str):
        self.base = helmd.rstrip("/")
        self.token = token
        self.unlocked = False
        self.clients: set[web.WebSocketResponse] = set()
        self.streams: dict[int, asyncio.Task] = {}
        self.stream_ws: dict[int, aiohttp.ClientWebSocketResponse] = {}
        self.next_id = 0
        self.http: aiohttp.ClientSession | None = None

    def hdr(self):
        return {"Authorization": f"Bearer {self.token}"}

    async def emit(self, event, payload):
        msg = json.dumps({"event": event, "payload": payload})
        for c in list(self.clients):
            try:
                await c.send_str(msg)
            except Exception:
                self.clients.discard(c)

    async def into_json(self, r: aiohttp.ClientResponse):
        text = await r.text()
        if r.status >= 400:
            detail = text
            try:
                d = json.loads(text).get("detail")
                detail = d if isinstance(d, str) else json.dumps(d)
            except Exception:
                pass
            raise RuntimeError(f"HTTP {r.status}: {detail}")
        return json.loads(text) if text.strip() else None

    # Tauri command equivalents
    async def c_unlock(self, password=""):
        self.unlocked = True
        return self.base

    async def c_lock(self):
        self.unlocked = False
        for i in list(self.streams):
            await self.c_ws_close(i)

    def need(self):
        if not self.unlocked:
            raise RuntimeError("locked")
        if not path_ok(self._path):
            raise RuntimeError(f"bad path: {self._path}")

    async def c_api(self, method, path, body=None, timeoutSecs=None):
        self._path = path
        self.need()
        t = aiohttp.ClientTimeout(total=timeoutSecs or 120)
        async with self.http.request(method.upper(), self.base + path, json=body, headers=self.hdr(), timeout=t) as r:
            return await self.into_json(r)

    async def c_fetch_file(self, remotePath, maxBytes=None):
        self._path = "/"
        self.need()
        cap = min(maxBytes or 512 * 1024, 8 * 1024 * 1024)
        async with self.http.get(self.base + "/box/fs/download", params={"path": remotePath}, headers=self.hdr()) as r:
            if r.status >= 400:
                return await self.into_json(r)
            size = r.content_length or 0
            buf = b""
            while len(buf) <= cap:  # read(n) returns what is buffered, not n bytes
                chunk = await r.content.read(cap + 1 - len(buf))
                if not chunk:
                    break
                buf += chunk
        truncated = len(buf) > cap
        buf = buf[:cap]
        size = size or len(buf)
        if b"\0" not in buf:
            for cut in range(4):
                try:
                    return {"size": size, "truncated": truncated, "text": buf[: len(buf) - cut].decode()}
                except UnicodeDecodeError:
                    continue
        import base64
        return {"size": size, "truncated": truncated, "b64": base64.b64encode(buf).decode()}

    async def c_upload(self, endpoint, localPath, fields=None, transfer=None):
        self._path = endpoint
        self.need()
        p = pathlib.Path(localPath)
        if p.is_dir():
            raise RuntimeError(f"{localPath}: not a file")  # as the Rust side says
        total = p.stat().st_size
        form = aiohttp.FormData()
        for k, v in (fields or {}).items():
            form.add_field(k, str(v))
        form.add_field("file", p.open("rb"), filename=p.name)
        if transfer:
            await self.emit("transfer", {"id": transfer, "done": 0, "total": total})
        async with self.http.post(self.base + endpoint, data=form, headers=self.hdr(), timeout=aiohttp.ClientTimeout(total=3600)) as r:
            v = await self.into_json(r)
        if transfer:
            await self.emit("transfer", {"id": transfer, "done": total, "total": total})
        return v

    async def c_download(self, remotePath, dest, transfer=None, endpoint=None):
        self._path = "/"
        self.need()
        n = 0
        async with self.http.get(self.base + (endpoint if endpoint == "/pc/fs/download" else "/box/fs/download"), params={"path": remotePath}, headers=self.hdr()) as r:
            if r.status >= 400:
                await self.into_json(r)
            total = r.content_length or 0
            with open(dest, "wb") as f:
                async for chunk in r.content.iter_chunked(1 << 16):
                    f.write(chunk)
                    n += len(chunk)
                    if transfer:
                        await self.emit("transfer", {"id": transfer, "done": n, "total": total or n})
        return n

    async def c_upload_bytes(self, data: bytes, meta: dict):
        self._path = meta.get("endpoint", "")
        self.need()
        form = aiohttp.FormData()
        for k, v in (meta.get("fields") or {}).items():
            form.add_field(k, str(v))
        form.add_field("file", data, filename=meta.get("name") or "upload")
        t = meta.get("transfer")
        if t:
            await self.emit("transfer", {"id": t, "done": 0, "total": len(data)})
        async with self.http.post(self.base + self._path, data=form, headers=self.hdr(), timeout=aiohttp.ClientTimeout(total=3600)) as r:
            v = await self.into_json(r)
        if t:
            await self.emit("transfer", {"id": t, "done": len(data), "total": len(data)})
        return v

    async def c_upload_folder(self, job, localDir, remoteDir, host=None):
        """Mirror of the Rust upload_folder: mkdir (unique on the box), one
        upload per file with rel, folder-upload progress events."""
        self._path = "/"
        self.need()
        pc = host == "pc"
        root = pathlib.Path(localDir)
        if not root.is_dir():
            raise RuntimeError(f"{localDir}: not a folder")
        files, dirs = [], []
        for d, dn, fn in os.walk(root):
            dn.sort()
            rel = pathlib.Path(d).relative_to(root)
            for n in dn:
                dirs.append(str(rel / n) if str(rel) != "." else n)
            for n in sorted(fn):
                files.append((str(rel / n) if str(rel) != "." else n, pathlib.Path(d) / n))
        files.sort()
        mk = "/pc/fs/mkdir" if pc else "/box/fs/mkdir"
        top = f"{remoteDir.rstrip('/')}/{root.name}"
        async with self.http.post(self.base + mk, json={"path": top} if pc else {"path": top, "unique": True}, headers=self.hdr()) as r:
            dest = (await self.into_json(r))["path"]
        up = "/pc/upload" if pc else "/box/upload"
        failed, uploaded, nbytes = [], 0, 0
        await self.emit("folder-upload", {"job": job, "done": 0, "total": len(files)})
        for i, (rel, path) in enumerate(files):
            err = None
            try:
                form = aiohttp.FormData()
                form.add_field("dir", dest)
                form.add_field("rel", rel)
                form.add_field("file", path.open("rb"), filename=path.name)
                async with self.http.post(self.base + up, data=form, headers=self.hdr()) as r:
                    v = await self.into_json(r)
                uploaded += 1
                nbytes += v.get("size", 0)
            except Exception as e:  # noqa: BLE001
                err = str(e)
                failed.append({"rel": rel, "error": err})
            await self.emit("folder-upload", {"job": job, "done": i + 1, "total": len(files), "rel": rel, "error": err})
        for d in dirs:
            if any(r.startswith(d + "/") for r, _ in files):
                continue
            try:
                async with self.http.post(self.base + mk, json={"path": f"{dest}/{d}"}, headers=self.hdr()) as r:
                    await self.into_json(r)
            except Exception:  # noqa: BLE001
                failed.append({"rel": f"{d}/", "error": "could not create folder"})
        return {"path": dest, "total": len(files), "uploaded": uploaded, "bytes": nbytes, "failed": failed}

    async def c_cancel_transfer(self, id=None):
        return None

    async def c_ws_open(self, sessionId, after=0):
        self._path = "/"
        self.need()
        self.next_id += 1
        sid = self.next_id
        url = self.base.replace("http", "ws", 1) + f"/sessions/{sessionId}/stream?after={after}"
        ws = await self.http.ws_connect(url, headers=self.hdr(), heartbeat=30)
        self.stream_ws[sid] = ws

        async def pump():
            err = None
            try:
                async for m in ws:
                    if m.type == aiohttp.WSMsgType.TEXT:
                        await self.emit("ws", {"id": sid, "data": m.data})
            except Exception as e:  # noqa: BLE001
                err = str(e)
            await self.emit("ws", {"id": sid, "closed": True, "error": err})
            self.streams.pop(sid, None)
            self.stream_ws.pop(sid, None)

        self.streams[sid] = asyncio.create_task(pump())
        return sid

    async def c_ws_send(self, id, text):
        ws = self.stream_ws.get(id)
        if ws:
            await ws.send_str(text)

    async def c_ws_close(self, id):
        ws = self.stream_ws.pop(id, None)
        if ws:
            await ws.close()

    async def c_open_url(self, url):
        # The desktop app opens the default browser; the shim only logs.
        if not (isinstance(url, str) and url.lower().startswith(("http://", "https://"))):
            raise RuntimeError("only http(s) links can be opened")
        print(f"open_url: {url}", flush=True)
        return None

    async def c___version(self):
        try:
            return json.loads(CONF.read_text())["version"]
        except Exception:
            return "dev"

    async def c___pick(self, **o):
        picks = [x for x in os.environ.get("HELM_SHIM_PICK", "").split(":") if x]
        if not picks:
            return None
        return picks if o.get("multiple") else picks[0]

    async def c___save(self, **o):
        DL_DIR.mkdir(exist_ok=True)
        return str(DL_DIR / pathlib.Path(o.get("defaultPath") or "download").name)


def path_ok(p: str) -> bool:
    return isinstance(p, str) and p.startswith("/") and not p.startswith("//")


def make_app(shim: Shim) -> web.Application:
    app = web.Application(client_max_size=64 * 1024 * 1024)

    async def startup(_):
        shim.http = aiohttp.ClientSession()

    async def cleanup(_):
        await shim.http.close()

    async def index(_):
        html = (UI / "index.html").read_text()
        html = html.replace('<script src="markdown.js">', '<script src="/__shim.js"></script>\n  <script src="markdown.js">', 1)
        return web.Response(text=html, content_type="text/html")

    async def shim_js(_):
        return web.Response(text=SHIM_JS, content_type="application/javascript")

    async def invoke(req):
        d = await req.json()
        fn = getattr(shim, "c_" + d.get("cmd", ""), None)
        if fn is None:
            return web.json_response({"ok": False, "error": f"unknown command {d.get('cmd')}"})
        try:
            return web.json_response({"ok": True, "value": await fn(**(d.get("args") or {}))})
        except Exception as e:  # noqa: BLE001
            return web.json_response({"ok": False, "error": str(e) if isinstance(e, RuntimeError) else f"Network: {e}"})

    async def invoke_raw(req):
        from urllib.parse import unquote
        try:
            if req.headers.get("x-shim-cmd") != "upload_bytes":
                raise RuntimeError(f"unknown raw command {req.headers.get('x-shim-cmd')}")
            meta = json.loads(unquote(req.headers.get("x-helm-meta", "")))
            return web.json_response({"ok": True, "value": await shim.c_upload_bytes(await req.read(), meta)})
        except Exception as e:  # noqa: BLE001
            return web.json_response({"ok": False, "error": str(e) if isinstance(e, RuntimeError) else f"Network: {e}"})

    async def events(req):
        ws = web.WebSocketResponse(heartbeat=30)
        await ws.prepare(req)
        shim.clients.add(ws)
        async for _ in ws:
            pass
        shim.clients.discard(ws)
        return ws

    app.on_startup.append(startup)
    app.on_cleanup.append(cleanup)
    app.router.add_get("/", index)
    app.router.add_get("/index.html", index)
    app.router.add_get("/__shim.js", shim_js)
    app.router.add_post("/__invoke", invoke)
    app.router.add_post("/__invoke_raw", invoke_raw)
    app.router.add_get("/__events", events)
    app.router.add_static("/", UI)
    return app


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--port", type=int, default=8765)
    ap.add_argument("--helmd", default=os.environ.get("HELMD_URL", "http://10.66.66.1:3340"))
    a = ap.parse_args()
    tok_file = pathlib.Path(os.environ.get("HELM_TOKEN_FILE", "~/.helm/token")).expanduser()
    token = tok_file.read_text().strip()
    print(f"helm dev shim: http://127.0.0.1:{a.port}/  ->  {a.helmd}")
    web.run_app(make_app(Shim(a.helmd, token)), host="127.0.0.1", port=a.port, print=None)


if __name__ == "__main__":
    main()
