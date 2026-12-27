"""Turns links and files into plain text for Notebook, as (page or None, text) pairs.

Only public web addresses are fetched, on the usual web ports: the box also hosts private
services, and a page or redirect must not be able to reach them, also not by the box's own
public address.
"""
import contextlib
import http.client
import io
import ipaddress
import re
import signal
import socket
import ssl
import subprocess
import tempfile
import threading
import time
import urllib.parse
import zipfile
from collections import Counter
from html import unescape
from html.parser import HTMLParser

MAX_BYTES = 25 * 1024 * 1024
MAX_CHARS = 3_000_000
CHUNK = 1200
WEB_SECONDS = 60  # for one link, redirects included
KINDS = {"pdf": "pdf", "docx": "docx", "html": "page", "htm": "page"}
TEXTS = set("txt md markdown csv tsv json tex bib rst log xml yaml yml".split())


class Unreadable(Exception):
    """Shown to the user as the reason a source failed."""


def kind_of(filename: str):
    ext = filename.rsplit(".", 1)[-1].lower() if "." in filename else ""
    return KINDS.get(ext) or ("text" if ext in TEXTS else None)


# ---------- web ----------

def _own(ip) -> bool:
    """Is this address one of this box's own? Only those can be bound."""
    with socket.socket(socket.AF_INET6 if ip.version == 6 else socket.AF_INET, socket.SOCK_STREAM) as s:
        try:
            s.bind((str(ip), 0))
            return True
        except OSError:
            return False


def _public(host: str, port: int) -> str:
    """The address to connect to. Connecting to the checked address itself stops a name
    from resolving to something private between the check and the request."""
    if port not in (80, 443):
        raise Unreadable("Notebook only reads public web pages")
    try:
        found = {i[4][0] for i in socket.getaddrinfo(host, port, type=socket.SOCK_STREAM)}
    except (OSError, UnicodeError):
        raise Unreadable("Could not find %s" % host)
    for a in found:
        ip = ipaddress.ip_address(a.split("%")[0])
        ip = getattr(ip, "ipv4_mapped", None) or ip
        if not ip.is_global or ip.is_multicast or _own(ip):
            raise Unreadable("Notebook only reads public web pages")
    return sorted(found, key=lambda a: ":" in a)[0]


def _get(url: str, until: float):
    """(content type, body, location) of one request, without following redirects. The timeouts
    of a socket start again with every byte, so a timer hangs up at `until`."""
    u = urllib.parse.urlsplit(url)
    if u.scheme not in ("http", "https") or not u.hostname:
        raise Unreadable("Notebook only reads public web pages")
    try:
        port = u.port or (443 if u.scheme == "https" else 80)
    except ValueError:
        raise Unreadable("That is not a web address")
    host = u.hostname if u.hostname.isascii() else u.hostname.encode("idna").decode()
    address = _public(host, port)
    sock = socket.create_connection((address, port), timeout=min(20, max(0.1, until - time.monotonic())))
    conn, late = http.client.HTTPConnection(host, port), threading.Event()

    def hang_up():
        late.set()
        with contextlib.suppress(OSError):
            socket.socket.shutdown(sock, socket.SHUT_RDWR)

    timer = threading.Timer(max(0, until - time.monotonic()), hang_up)
    timer.daemon = True
    try:
        timer.start()
        if u.scheme == "https":
            sock = ssl.create_default_context().wrap_socket(sock, server_hostname=host, do_handshake_on_connect=False)
            if late.is_set():
                raise TimeoutError
            sock.do_handshake()
        conn.sock = sock
        safe = "/%:@!$&'()*+,;=~-._"
        path = urllib.parse.quote(u.path or "/", safe=safe) + ("?" + urllib.parse.quote(u.query, safe=safe + "?[]") if u.query else "")
        name = "[%s]" % host if ":" in host else host
        conn.request("GET", path, headers={
            "Host": name if port == (443 if u.scheme == "https" else 80) else "%s:%d" % (name, port),
            "User-Agent": "Mozilla/5.0 (compatible; reader)", "Accept": "*/*", "Accept-Encoding": "identity"})
        r = conn.getresponse()
        if r.status in (301, 302, 303, 307, 308):
            return "", b"", urllib.parse.urljoin(url, r.headers.get("Location") or "")
        if r.status != 200:
            raise Unreadable("The site answered %d" % r.status)
        body = r.read(MAX_BYTES + 1)
        if len(body) > MAX_BYTES:
            raise Unreadable("That is larger than 25 MB")
        if late.is_set():
            raise TimeoutError
        return r.headers.get("Content-Type") or "", body, None
    except (OSError, http.client.HTTPException, ValueError):
        if late.is_set():
            raise Unreadable("The site took too long")
        raise
    finally:
        timer.cancel()
        conn.close()
        sock.close()


def from_url(url: str):
    until = time.monotonic() + WEB_SECONDS
    try:
        for _ in range(6):
            ctype, body, url_next = _get(url, until)
            if url_next is None:
                break
            url = url_next
        else:
            raise Unreadable("Too many redirects")
    except (OSError, http.client.HTTPException, ValueError) as e:
        raise Unreadable("Could not open the page (%s)" % type(e).__name__)
    name = urllib.parse.unquote(urllib.parse.urlsplit(url).path.rsplit("/", 1)[-1])
    if body[:5] == b"%PDF-":
        return name, _pdf(body)
    if body[:4] == b"PK\x03\x04" and "wordprocessingml" in ctype:
        return name, _docx(body)
    if not re.match(r"(text/|application/(xhtml|xml|json))", ctype or "text/html"):
        raise Unreadable("Notebook cannot read this kind of file (%s)" % ctype.split(";")[0])
    m = re.search(r"charset=[\"']?([\w-]+)", ctype) or re.search(rb"charset=[\"']?([\w-]+)", body[:2048])
    text = _decode(body, (m.group(1) if isinstance(m.group(1), str) else m.group(1).decode()) if m else "")
    if "html" in ctype or not ctype:
        return _html(text)
    return name, [(None, text)]


# ---------- formats ----------

def from_file(kind: str, data: bytes):
    if kind == "pdf":
        return "", _pdf(data)
    if kind == "docx":
        return "", _docx(data)
    text = _decode(data)
    return _html(text) if kind == "page" else ("", [(None, text)])


def _decode(b: bytes, charset: str = "") -> str:
    for enc in (charset, "utf-8-sig", "utf-16" if b[:2] in (b"\xff\xfe", b"\xfe\xff") else ""):
        try:
            if enc:
                return b.decode(enc)
        except (LookupError, UnicodeDecodeError):
            pass
    return b.decode("cp1252", "replace")


def _pdf(data: bytes) -> list:
    """A small PDF can unpack to endless text, so the output goes to a file of limited size."""
    with tempfile.TemporaryFile() as out, tempfile.TemporaryFile() as err:
        try:
            code = subprocess.run(["prlimit", "--fsize=%d" % (4 * MAX_CHARS), "pdftotext", "-enc", "UTF-8", "-", "-"],
                                  input=data, stdout=out, stderr=err, timeout=120).returncode
        except subprocess.TimeoutExpired:
            raise Unreadable("This PDF took too long to read")
        out.seek(0)
        err.seek(0)
        if code and code != -signal.SIGXFSZ:  # cut off at the limit is still MAX_CHARS of good text
            raise Unreadable("This PDF is locked" if b"password" in err.read(100_000).lower() else "This PDF is damaged")
        text = out.read().decode("utf-8", "replace")
    return [(i, p) for i, p in enumerate(text.split("\f"), 1) if p.strip()]


def _docx(data: bytes) -> list:
    try:
        with zipfile.ZipFile(io.BytesIO(data)) as z, z.open("word/document.xml") as f:
            xml = f.read(4 * MAX_BYTES + 1)
    except (zipfile.BadZipFile, KeyError, RuntimeError, NotImplementedError):
        raise Unreadable("This Word file is damaged or locked")
    if len(xml) > 4 * MAX_BYTES:
        raise Unreadable("This Word file is too large")
    out = []
    for p in xml.decode("utf-8", "replace").split("</w:p>"):
        p = re.sub(r"<w:(tab|br)\b[^>]*>", " ", p)
        t = unescape("".join(re.findall(r"<w:t(?:\s[^>]*)?>([^<]*)</w:t>", p)))
        if t.strip():
            out.append(t)
    return [(None, "\n\n".join(out))]


MAIN_MIN = 500  # characters
MENU_RUN = 8    # short links in a row
PARAGRAPH = 80  # characters


class _Page(HTMLParser):
    DROP = {"script", "style", "noscript", "svg", "nav", "footer", "iframe", "template", "button"}
    BLOCK = {"p", "div", "br", "tr", "li", "section", "article", "main", "header", "h1", "h2", "h3", "h4", "h5", "h6",
             "blockquote", "pre", "table", "ul", "ol", "dt", "dd", "figcaption"}

    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.out, self.title, self.skip, self.open, self.in_title = [], "", [], Counter(), False
        self.main = self.links = 0

    def add(self, text):
        self.out.append((text, self.links > 0, self.main > 0))

    def text(self):
        """The page without its menus: only <main> when that holds most of the text, and no long run of
        short links above the first paragraph. In doubt it all stays: a menu is harmless, a gap is not."""
        out = self.out
        size = lambda ps: sum(len(t.strip()) for t, link, _ in ps if not link)
        main = [p for p in out if p[2]]
        if size(main) >= max(MAIN_MIN, size(out) / 2):
            out = main
        blocks = [["", True]]  # text, and whether all of it is links
        for t, link, _ in out:
            if t == "\n\n":
                if blocks[-1][0].strip():
                    blocks.append(["", True])
            else:
                blocks[-1][0] += t
                blocks[-1][1] = blocks[-1][1] and (link or not t.strip())
        first = next((i for i, (t, linked) in enumerate(blocks) if not linked and len(t.strip()) >= PARAGRAPH), 0)
        kept, run = [], []
        for text, linked in blocks[:first] + [["", False]]:
            if linked and 0 < len(text.strip()) <= 30:
                run.append(text)
                continue
            kept += run if len(run) < MENU_RUN else []
            run = []
            kept.append(text)
        kept += [t for t, _ in blocks[first:]]
        whole = [t for t, _ in blocks]
        return "\n\n".join(kept if sum(map(len, kept)) >= 0.8 * sum(map(len, whole)) else whole)

    def handle_starttag(self, tag, attrs):
        if tag in self.DROP:
            self.skip.append(tag)
            self.open[tag] += 1
        elif tag == "title":
            self.in_title = True
        elif tag == "a":
            self.links = int(any(k == "href" for k, _ in attrs))  # links cannot nest
        elif tag in self.BLOCK:
            self.links = 0  # one that was never closed must not run on
            self.main += tag == "main"
            self.add("\n\n")
        elif tag in ("td", "th"):
            self.add(" ")

    def handle_endtag(self, tag):
        if self.open[tag]:  # also closes anything left open inside it
            last = None
            while last != tag:
                last = self.skip.pop()
                self.open[last] -= 1
        elif tag == "title":
            self.in_title = False
        elif tag == "a":
            self.links = 0
        elif tag in self.BLOCK:
            self.add("\n\n")
            self.main -= tag == "main" and self.main > 0

    def handle_data(self, data):
        if self.in_title and not self.skip:
            self.title += data
        elif not self.skip:
            self.add(re.sub(r"\s+", " ", data))


def _html(text: str):
    p = _Page()
    p.feed(text)
    p.close()
    return re.sub(r"\s+", " ", p.title).strip(), [(None, p.text())]


# ---------- passages ----------

def split(pages: list) -> list:
    """Passages of about CHUNK characters, cut between paragraphs, then sentences."""
    out, total = [], 0
    for page, text in pages:
        text = re.sub(r"[ \t\x00]+", " ", text.replace("\r\n", "\n"))
        text = re.sub(r"\n\s*\n\s*", "\n\n", text).strip()
        text = text[:max(0, MAX_CHARS - total)]
        total += len(text)
        buf = ""
        for para in text.split("\n\n"):
            bits = [para] if len(para) <= CHUNK else re.split(r"(?<=[.!?])\s+", para)
            for i, bit in enumerate(bits):
                while bit:
                    piece, bit = bit[:CHUNK], bit[CHUNK:]
                    if buf and len(buf) + len(piece) + 2 > CHUNK:
                        out.append((page, buf))
                        buf = ""
                    buf += ("" if not buf else " " if i else "\n\n") + piece
        if buf.strip():
            out.append((page, buf))
    return out
