"""Turns links and files into plain text for Notebook, as (page or None, text) pairs.

Only public web addresses are fetched: the box also hosts private services, and a page or
redirect must not be able to reach them.
"""
import http.client
import io
import ipaddress
import re
import socket
import ssl
import subprocess
import urllib.parse
import zipfile
from html import unescape
from html.parser import HTMLParser

MAX_BYTES = 25 * 1024 * 1024
MAX_CHARS = 3_000_000
CHUNK = 1200
KINDS = {"pdf": "pdf", "docx": "docx", "html": "page", "htm": "page"}
TEXTS = set("txt md markdown csv tsv json tex bib rst log xml yaml yml".split())


class Unreadable(Exception):
    """Shown to the user as the reason a source failed."""


def kind_of(filename: str):
    ext = filename.rsplit(".", 1)[-1].lower() if "." in filename else ""
    return KINDS.get(ext) or ("text" if ext in TEXTS else None)


# ---------- web ----------

def _public(host: str, port: int) -> str:
    """The address to connect to. Connecting to the checked address itself stops a name
    from resolving to something private between the check and the request."""
    try:
        found = {i[4][0] for i in socket.getaddrinfo(host, port, type=socket.SOCK_STREAM)}
    except (OSError, UnicodeError):
        raise Unreadable("Could not find %s" % host)
    for a in found:
        ip = ipaddress.ip_address(a.split("%")[0])
        ip = getattr(ip, "ipv4_mapped", None) or ip
        if not ip.is_global or ip.is_multicast:
            raise Unreadable("Notebook only reads public web pages")
    return sorted(found, key=lambda a: ":" in a)[0]


def _get(url: str):
    """(content type, body, location) of one request, without following redirects."""
    u = urllib.parse.urlsplit(url)
    if u.scheme not in ("http", "https") or not u.hostname:
        raise Unreadable("Notebook only reads public web pages")
    try:
        port = u.port or (443 if u.scheme == "https" else 80)
    except ValueError:
        raise Unreadable("That is not a web address")
    sock = socket.create_connection((_public(u.hostname, port), port), timeout=20)
    conn = http.client.HTTPConnection(u.hostname, port, timeout=30)
    try:
        if u.scheme == "https":
            sock = ssl.create_default_context().wrap_socket(sock, server_hostname=u.hostname)
        conn.sock = sock
        path = urllib.parse.quote(u.path or "/", safe="/%:@!$&'()*+,;=~-._") + ("?" + u.query if u.query else "")
        conn.request("GET", path, headers={"User-Agent": "Mozilla/5.0 (compatible; reader)", "Accept": "*/*",
                                           "Accept-Encoding": "identity"})
        r = conn.getresponse()
        if r.status in (301, 302, 303, 307, 308):
            return "", b"", urllib.parse.urljoin(url, r.headers.get("Location") or "")
        if r.status != 200:
            raise Unreadable("The site answered %d" % r.status)
        body = r.read(MAX_BYTES + 1)
        if len(body) > MAX_BYTES:
            raise Unreadable("That is larger than 25 MB")
        return r.headers.get("Content-Type") or "", body, None
    finally:
        conn.close()
        sock.close()


def from_url(url: str):
    try:
        for _ in range(6):
            ctype, body, url_next = _get(url)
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
    try:
        r = subprocess.run(["pdftotext", "-enc", "UTF-8", "-", "-"], input=data, capture_output=True, timeout=120)
    except subprocess.TimeoutExpired:
        raise Unreadable("This PDF took too long to read")
    if r.returncode:
        raise Unreadable("This PDF is locked" if b"password" in r.stderr.lower() else "This PDF is damaged")
    return [(i, p) for i, p in enumerate(r.stdout.decode("utf-8", "replace").split("\f"), 1) if p.strip()]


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


class _Page(HTMLParser):
    DROP = {"script", "style", "noscript", "svg", "nav", "footer", "iframe", "template", "form", "button"}
    BLOCK = {"p", "div", "br", "tr", "li", "section", "article", "main", "header", "h1", "h2", "h3", "h4", "h5", "h6",
             "blockquote", "pre", "table", "ul", "ol", "dt", "dd", "figcaption"}

    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.out, self.title, self.skip, self.in_title = [], "", [], False

    def handle_starttag(self, tag, attrs):
        if tag in self.DROP:
            self.skip.append(tag)
        elif tag == "title":
            self.in_title = True
        elif tag in self.BLOCK:
            self.out.append("\n\n")
        elif tag in ("td", "th"):
            self.out.append(" ")

    def handle_endtag(self, tag):
        if tag in self.skip:  # also closes anything left open inside it
            while self.skip.pop() != tag:
                pass
        elif tag == "title":
            self.in_title = False
        elif tag in self.BLOCK:
            self.out.append("\n\n")

    def handle_data(self, data):
        if self.in_title and not self.skip:
            self.title += data
        elif not self.skip:
            self.out.append(re.sub(r"\s+", " ", data))


def _html(text: str):
    p = _Page()
    p.feed(text)
    p.close()
    return re.sub(r"\s+", " ", p.title).strip(), [(None, "".join(p.out))]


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
