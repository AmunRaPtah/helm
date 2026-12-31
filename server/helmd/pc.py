"""The owner's Windows PC, reached from the box over the reverse SSH tunnel.

The PC keeps `ssh -N contabo-tun` running, which carries `RemoteForward 2222
localhost:22`, so `ssh pc` (see /root/.ssh/config) lands in the PC's OpenSSH
server. Everything here rides that one path:

- Claude Code sessions on the PC (`harness: "pc"`): the runner stays on the box
  in tmux as for every other chat, but the harness process is
  `ssh pc powershell ... claude -p --input-format stream-json ...`. stream-json
  is plain stdin/stdout, so it crosses ssh unchanged and the same parser,
  queue, events.jsonl and clients work as-is.
- PC control endpoints (`/pc/*`): status, system, shell, processes, files,
  power. All commands run as PowerShell through `-EncodedCommand`, so no
  quoting survives into the remote shell.
- Files move with sftp (binary safe; PowerShell stdout is not).

The PC's default SSH shell is PowerShell. Paths are kept in forward-slash form
(`C:/Users/ennyo`), which PowerShell, Node and sftp all accept.
"""
import base64
import html
import json
import os
import re
import shutil
import socket
import subprocess
import tempfile
import threading
import time
from pathlib import Path, PurePosixPath
from typing import Optional

from . import config

PC_HOST = os.environ.get("HELM_PC_HOST", "pc")
PC_HOME = os.environ.get("HELM_PC_HOME", "C:/Users/ennyo")
PC_UPLOADS = f"{PC_HOME}/helm-uploads"
SSH = shutil.which("ssh") or "/usr/bin/ssh"
SFTP = shutil.which("sftp") or "/usr/bin/sftp"
# BatchMode: never hang on a password prompt. ServerAlive: notice a dead
# tunnel in ~45s instead of hanging a session forever.
# ControlMaster: the PC link has ~250 ms RTT and a fresh ssh login costs
# ~17 s of handshakes; one shared master connection makes later calls ~2 s.
SSH_OPTS = ["-o", "BatchMode=yes", "-o", "ConnectTimeout=20",
            "-o", "ServerAliveInterval=15", "-o", "ServerAliveCountMax=3",
            "-o", "ControlMaster=auto", "-o", f"ControlPath={config.HELM_HOME}/pc-ssh-%C",
            "-o", "ControlPersist=15m"]
CACHE_DIR = config.HELM_HOME / "pc-cache"
WIN_PATH_RE = re.compile(r"^[A-Za-z]:([\\/]|$)")
OUTPUT_MAX = 20000


class PcError(Exception):
    def __init__(self, status: int, msg: str):
        super().__init__(msg)
        self.status = status
        self.msg = msg


# ---------------------------------------------------------------- paths

def is_win_path(p: Optional[str]) -> bool:
    return bool(p and WIN_PATH_RE.match(p))


def norm(p: str) -> str:
    """C:\\Users\\x\\ -> C:/Users/x ; C: -> C:/"""
    if not is_win_path(p):
        raise PcError(400, f"not a Windows path: {p!r}")
    p = p.replace("\\", "/")
    p = re.sub(r"/+", "/", p)
    if len(p) == 2:
        p += "/"
    if len(p) > 3:
        p = p.rstrip("/")
    return p[0].upper() + p[1:]


def parent(p: str) -> Optional[str]:
    p = norm(p)
    if len(p) <= 3:
        return None
    up = p.rsplit("/", 1)[0]
    return up + "/" if len(up) == 2 else up


def join(base: str, *parts: str) -> str:
    out = norm(base).rstrip("/")
    for part in parts:
        for seg in PurePosixPath(part.replace("\\", "/")).parts:
            if seg in ("..", "/") or ":" in seg:
                raise PcError(400, f"bad path segment {seg!r}")
            if seg != ".":
                out += "/" + seg
    return norm(out)


def ps_quote(s: str) -> str:
    """A PowerShell single-quoted literal."""
    return "'" + str(s).replace("'", "''") + "'"


def _sftp_path(p: str) -> str:
    # Windows sftp-server wants /C:/... ; quote for the sftp batch parser.
    return '"/' + norm(p).replace('"', '\\"') + '"'


# ---------------------------------------------------------------- transport

def _encoded(script: str) -> str:
    # Output as UTF-8 so names with accents survive; errors stop the script.
    pre = ("$ProgressPreference='SilentlyContinue';"
           "[Console]::OutputEncoding=[Text.Encoding]::UTF8;"
           "$OutputEncoding=[Text.Encoding]::UTF8;")
    return base64.b64encode((pre + script).encode("utf-16-le")).decode()


def ps_argv(script: str, tty: bool = False) -> list:
    """argv that runs a PowerShell script on the PC."""
    return [SSH, "-T"] + SSH_OPTS + [PC_HOST, "powershell", "-NoLogo", "-NoProfile",
                                     "-NonInteractive", "-ExecutionPolicy", "Bypass",
                                     "-EncodedCommand", _encoded(script)]


_CLIXML_S = re.compile(r'<S S="(\w+)">(.*?)</S>', re.S)


def _clixml(text: str) -> str:
    """PowerShell run from another process writes its error stream as CLIXML
    (`#< CLIXML <Objs>...`); turn that back into the plain text it encodes."""
    if "#< CLIXML" not in text:
        return text

    def decode(block: str) -> str:
        parts = []
        for _, body in _CLIXML_S.findall(block):
            body = re.sub(r"_x([0-9A-Fa-f]{4})_", lambda m: chr(int(m.group(1), 16)), body)
            parts.append(html.unescape(body))
        return "".join(parts).replace("\r\n", "\n")
    return re.sub(r"#< CLIXML\s*(<Objs.*?</Objs>)", lambda m: decode(m.group(1)), text, flags=re.S)


def ps(script: str, timeout: float = 30) -> tuple:
    """(exit, output) of a PowerShell script on the PC. Raises PcError(503)
    when the PC is unreachable."""
    try:
        r = subprocess.run(ps_argv(script), capture_output=True, timeout=timeout,
                           stdin=subprocess.DEVNULL)
    except subprocess.TimeoutExpired:
        raise PcError(504, f"PC did not answer within {timeout:.0f}s")
    out = _clixml(r.stdout.decode("utf-8", "replace")) + _clixml(r.stderr.decode("utf-8", "replace"))
    if r.returncode == 255:
        _mark(False, out.strip()[-300:])
        raise PcError(503, f"PC unreachable: {out.strip()[-300:] or 'ssh failed'}")
    _mark(True)
    return r.returncode, out


def ps_json(script: str, timeout: float = 30):
    rc, out = ps("& {\n" + script + "\n} | ConvertTo-Json -Depth 4 -Compress", timeout)
    text = out.strip()
    # Skip any banner noise before the JSON.
    start = min([i for i in (text.find("{"), text.find("[")) if i >= 0], default=-1)
    if rc != 0 or start < 0:
        if not text:
            return None
        raise PcError(502, f"PC command failed: {text[-500:]}")
    try:
        return json.loads(text[start:])
    except json.JSONDecodeError:
        raise PcError(502, f"bad JSON from PC: {text[:300]}")


def _sftp(batch: str, timeout: float = 3600) -> None:
    try:
        r = subprocess.run([SFTP, "-q", "-b", "-"] + SSH_OPTS + [PC_HOST], input=batch.encode(),
                           capture_output=True, timeout=timeout)
    except subprocess.TimeoutExpired:
        raise PcError(504, "file transfer timed out")
    if r.returncode != 0:
        msg = (r.stderr or r.stdout).decode("utf-8", "replace").strip()
        if r.returncode == 255 and "Connection" in msg:
            _mark(False, msg[-300:])
            raise PcError(503, f"PC unreachable: {msg[-300:]}")
        if "No such file" in msg or "not found" in msg:
            raise PcError(404, msg[-300:])
        raise PcError(502, f"sftp failed: {msg[-300:]}")


# ---------------------------------------------------------------- online state

_state = {"online": None, "checked": 0.0, "error": None, "latency_ms": None}
_state_lock = threading.Lock()
ONLINE_TTL = 20


def _mark(ok: bool, err: Optional[str] = None):
    with _state_lock:
        _state.update(online=ok, checked=time.time(), error=None if ok else err)


_probing = threading.Lock()


def online(max_age: float = ONLINE_TTL, block: bool = True) -> bool:
    """Cached reachability probe (ssh banner, normally ~2 s, <=26 s). With
    block=False the last answer is returned at once and refreshed in the
    background, so listing harnesses never waits on a dead tunnel."""
    with _state_lock:
        known = _state["online"]
        fresh = known is not None and time.time() - _state["checked"] < max_age
    if fresh:
        return known
    if not block:
        if _probing.acquire(blocking=False):
            def bg():
                try:
                    _probe()
                finally:
                    _probing.release()
            threading.Thread(target=bg, daemon=True).start()
        return known is not False   # not checked yet: assume it is there
    return _probe()


def _tunnel_target() -> tuple:
    """(host, port) the PC alias resolves to: the reverse-tunnel listener."""
    try:
        cfg = subprocess.run([SSH, "-G", PC_HOST], capture_output=True, text=True, timeout=5).stdout
        kv = dict(l.split(" ", 1) for l in cfg.splitlines() if " " in l)
        return kv.get("hostname", PC_HOST), int(kv.get("port", 22))
    except (OSError, ValueError, subprocess.TimeoutExpired):
        return PC_HOST, 22


def _probe() -> bool:
    """Online = the PC's sshd answers with its banner through the tunnel (~2 s).
    A full login would take ~17 s; a stale tunnel accepts TCP but never sends
    a banner, which this catches."""
    t0 = time.time()
    host, port = _tunnel_target()
    try:
        with socket.create_connection((host, port), timeout=6) as sk:
            sk.settimeout(20)   # a busy link is slow, not offline
            ok = sk.recv(64).startswith(b"SSH-")
        err = None if ok else "no ssh banner"
    except OSError as e:
        ok, err = False, (str(e) or e.__class__.__name__)
        if isinstance(e, socket.timeout):
            err = "timed out (tunnel up but the PC is not answering)"
        elif isinstance(e, ConnectionRefusedError):
            err = "tunnel down (the PC is not connected)"
    with _state_lock:
        _state.update(online=ok, checked=time.time(), error=err,
                      latency_ms=round((time.time() - t0) * 1000) if ok else None)
    return ok


def status() -> dict:
    ok = online(max_age=5)
    with _state_lock:
        s = dict(_state)
    out = {"online": ok, "host": PC_HOST, "home": PC_HOME, "latency_ms": s["latency_ms"],
           "error": s["error"], "checked": s["checked"], "claude": None}
    if ok:
        try:
            _, v = ps("try { (& claude --version 2>$null | Select-Object -First 1) } catch { '' }", 25)
            out["claude"] = v.strip() or None
        except PcError:
            pass
    return out


# ---------------------------------------------------------------- claude sessions

def claude_cmd(meta: dict, stream_flags: list, perm: str) -> list:
    """argv the runner spawns (on the box) for a PC Claude Code session."""
    args = list(stream_flags) + ["--permission-mode", perm]
    if meta.get("model"):
        args += ["--model", meta["model"]]
    if meta.get("native_session_id"):
        args += ["--resume", meta["native_session_id"]]
    cwd = norm(meta.get("cwd") or PC_HOME)
    script = (f"Set-Location -LiteralPath {ps_quote(cwd)};"
              "$env:HELM_SESSION=" + ps_quote(meta.get("id", "")) + ";"
              "& claude " + " ".join(ps_quote(a) for a in args))
    return ps_argv(script)


def shell_argv(cmd: str, cwd: Optional[str]) -> list:
    """`!cmd` in a PC chat: PowerShell in the session folder."""
    pre = f"Set-Location -LiteralPath {ps_quote(norm(cwd))};" if is_win_path(cwd) else ""
    return ps_argv(pre + cmd)


def push_attachment(sid: str, local: str) -> str:
    """Copy a box file into the PC so the PC's Claude can read it; returns the
    PC path."""
    dest_dir = f"{PC_UPLOADS}/{sid}"
    ps(f"New-Item -ItemType Directory -Force -Path {ps_quote(dest_dir)} | Out-Null", 30)
    dest = f"{dest_dir}/{Path(local).name}"
    _sftp(f'put "{local}" {_sftp_path(dest)}\n')
    return dest


# ---------------------------------------------------------------- system / shell / procs

_SYSTEM_PS = r"""
$os = Get-CimInstance Win32_OperatingSystem
$cs = Get-CimInstance Win32_ComputerSystem
$cpu = Get-CimInstance Win32_Processor
$load = ($cpu | Measure-Object -Property LoadPercentage -Average).Average
$disks = Get-CimInstance Win32_LogicalDisk -Filter "DriveType=3" | ForEach-Object {
  [pscustomobject]@{ mount = $_.DeviceID; label = $_.VolumeName;
    total_gb = [math]::Round($_.Size/1GB,1); free_gb = [math]::Round($_.FreeSpace/1GB,1);
    used_pct = if ($_.Size) { [math]::Round(100*($_.Size-$_.FreeSpace)/$_.Size,1) } else { 0 } } }
$gpus = @()
$smi = Get-Command nvidia-smi -ErrorAction SilentlyContinue
if ($smi) {
  $gpus = & nvidia-smi --query-gpu=name,utilization.gpu,memory.used,memory.total,temperature.gpu --format=csv,noheader,nounits 2>$null | ForEach-Object {
    $f = $_ -split ',\s*'
    [pscustomobject]@{ name=$f[0]; util=[int]$f[1]; mem_used_mb=[int]$f[2]; mem_total_mb=[int]$f[3]; temp_c=[int]$f[4] } }
}
$bat = Get-CimInstance Win32_Battery -ErrorAction SilentlyContinue | Select-Object -First 1
[pscustomobject]@{
  hostname = $env:COMPUTERNAME; user = $env:USERNAME
  os = $os.Caption; version = $os.Version
  cpu = ($cpu | Select-Object -First 1).Name; cores = $cs.NumberOfLogicalProcessors
  cpu_pct = $load
  mem_total_mb = [math]::Round($os.TotalVisibleMemorySize/1KB)
  mem_free_mb = [math]::Round($os.FreePhysicalMemory/1KB)
  uptime_seconds = [int]((Get-Date) - $os.LastBootUpTime).TotalSeconds
  disks = @($disks); gpus = @($gpus)
  battery_pct = if ($bat) { $bat.EstimatedChargeRemaining } else { $null }
  on_ac = if ($bat) { $bat.BatteryStatus -eq 2 } else { $null }
}
"""


def system() -> dict:
    d = ps_json(_SYSTEM_PS, 40) or {}
    if d.get("mem_total_mb"):
        d["mem_used_mb"] = d["mem_total_mb"] - (d.get("mem_free_mb") or 0)
    return d


def run_shell(cmd: str, cwd: Optional[str] = None, timeout: int = 120) -> dict:
    timeout = max(1, min(int(timeout or 120), 900))
    pre = f"Set-Location -LiteralPath {ps_quote(norm(cwd))};" if cwd else ""
    rc, out = ps(pre + cmd, timeout + 10)
    if len(out) > OUTPUT_MAX:
        half = OUTPUT_MAX // 2
        out = f"{out[:half]}\n[... {len(out) - OUTPUT_MAX} chars cut ...]\n{out[-half:]}"
    return {"ok": rc == 0, "exit": rc, "output": out}


def procs(sort: str = "cpu", limit: int = 60, q: str = "") -> list:
    key = {"cpu": "CPU", "mem": "WorkingSet64", "time": "StartTime"}.get(sort, "CPU")
    limit = max(1, min(int(limit), 300))
    flt = f"| Where-Object {{ $_.ProcessName -like {ps_quote('*' + q + '*')} }}" if q else ""
    script = (f"Get-Process {flt} | Sort-Object {key} -Descending | Select-Object -First {limit} | "
              "ForEach-Object { [pscustomobject]@{ pid=$_.Id; name=$_.ProcessName; "
              "cpu_s=[math]::Round([double]$_.CPU,1); rss_mb=[math]::Round($_.WorkingSet64/1MB,1); "
              "title=$_.MainWindowTitle; started=if($_.StartTime){$_.StartTime.ToString('s')}else{$null} } }")
    r = ps_json(script, 40)
    return r if isinstance(r, list) else ([r] if r else [])


def kill(pid: int) -> dict:
    if pid <= 4:
        raise PcError(400, "refusing to kill a system process")
    rc, out = ps(f"Stop-Process -Id {int(pid)} -Force -ErrorAction Stop", 30)
    return {"ok": rc == 0, "error": None if rc == 0 else out.strip()[-300:]}


POWER = {
    # Run detached with a short delay so the HTTP answer gets back first.
    "restart": "shutdown.exe /r /t 15 /c 'Restart requested from Helm'",
    "shutdown": "shutdown.exe /s /t 15 /c 'Shutdown requested from Helm'",
    "cancel": "shutdown.exe /a",
    "sleep": "Start-Process -WindowStyle Hidden powershell -ArgumentList '-NoProfile','-Command',"
             "'Start-Sleep 5; Add-Type -AssemblyName System.Windows.Forms; "
             "[System.Windows.Forms.Application]::SetSuspendState(0,$false,$false)'",
}


def power(action: str) -> dict:
    if action not in POWER:
        raise PcError(400, f"action must be one of {', '.join(POWER)}")
    rc, out = ps(POWER[action], 30)
    return {"ok": rc == 0, "output": out.strip()[-500:]}


# ---------------------------------------------------------------- files

def list_dir(path: str, dirs_only: bool = False) -> dict:
    p = norm(path or PC_HOME)
    script = (f"$p={ps_quote(p)}; if (-not (Test-Path -LiteralPath $p -PathType Container)) "
              "{ Write-Output 'HELM-NOT-DIR'; exit 3 }; "
              f"Get-ChildItem -LiteralPath $p -Force {'-Directory' if dirs_only else ''} "
              "-ErrorAction SilentlyContinue | ForEach-Object { [pscustomobject]@{ "
              "name=$_.Name; is_dir=$_.PSIsContainer; "
              "size=if($_.PSIsContainer){0}else{$_.Length}; "
              "mtime=[int][double]::Parse((Get-Date $_.LastWriteTimeUtc -UFormat %s)); "
              "is_link=[bool]($_.Attributes -band [IO.FileAttributes]::ReparsePoint); "
              "hidden=[bool]($_.Attributes -band [IO.FileAttributes]::Hidden) } }")
    rc, out = ps(script + " | ConvertTo-Json -Depth 3 -Compress", 40)
    if "HELM-NOT-DIR" in out:
        raise PcError(404, f"not a folder on the PC: {p}")
    text = out.strip()
    start = min([i for i in (text.find("{"), text.find("[")) if i >= 0], default=-1)
    items = json.loads(text[start:]) if start >= 0 else []
    if isinstance(items, dict):
        items = [items]
    items.sort(key=lambda e: (not e.get("is_dir"), (e.get("name") or "").lower()))
    return {"path": p, "parent": parent(p), "entries": items}


def drives() -> list:
    r = ps_json("Get-PSDrive -PSProvider FileSystem | ForEach-Object { [pscustomobject]@{ "
                "name=$_.Name + ':/'; free_gb=[math]::Round($_.Free/1GB,1); "
                "used_gb=[math]::Round($_.Used/1GB,1) } }", 30)
    return r if isinstance(r, list) else ([r] if r else [])


def stat(path: str) -> dict:
    p = norm(path)
    r = ps_json(f"$i=Get-Item -LiteralPath {ps_quote(p)} -Force -ErrorAction Stop; "
                "[pscustomobject]@{ is_dir=$i.PSIsContainer; size=if($i.PSIsContainer){0}else{$i.Length}; name=$i.Name }", 30)
    if not r:
        raise PcError(404, f"not found on the PC: {p}")
    return r


def _cache_dir() -> Path:
    CACHE_DIR.mkdir(parents=True, exist_ok=True)
    # Anything older than a day is a leftover from an interrupted download.
    for d in CACHE_DIR.iterdir():
        try:
            if time.time() - d.stat().st_mtime > 86400:
                shutil.rmtree(d, ignore_errors=True) if d.is_dir() else d.unlink()
        except OSError:
            pass
    return Path(tempfile.mkdtemp(dir=CACHE_DIR))


def pull(path: str) -> tuple:
    """Copy a PC file or folder to a fresh box temp dir; returns (temp_dir,
    local_path, is_dir). The caller removes temp_dir when done."""
    p = norm(path)
    info = stat(p)
    tmp = _cache_dir()
    local = tmp / (info.get("name") or "download")
    try:
        _sftp(f"get {'-r ' if info.get('is_dir') else ''}{_sftp_path(p)} \"{local}\"\n")
    except Exception:
        shutil.rmtree(tmp, ignore_errors=True)
        raise
    return tmp, local, bool(info.get("is_dir"))


def push(local: Path, dest_dir: str, rel: Optional[str] = None, overwrite: bool = False) -> dict:
    """Copy a box file into dest_dir on the PC (rel rebuilds a folder tree).
    Without overwrite, a clash becomes name-1.ext like the box uploads."""
    target_dir = norm(dest_dir)
    name = local.name
    if rel:
        relp = PurePosixPath(rel.replace("\\", "/"))
        if relp.parent != PurePosixPath("."):
            target_dir = join(target_dir, str(relp.parent))
        name = relp.name
    name = name.replace("/", "_").replace("\\", "_")
    script = (f"$d={ps_quote(target_dir)}; New-Item -ItemType Directory -Force -Path $d | Out-Null; "
              f"$n={ps_quote(name)}; $t=Join-Path $d $n; ")
    if not overwrite:
        script += ("$b=[IO.Path]::GetFileNameWithoutExtension($n); $e=[IO.Path]::GetExtension($n); $i=1; "
                   "while (Test-Path -LiteralPath $t) { $t=Join-Path $d ($b + '-' + $i + $e); $i++ }; ")
    script += "Write-Output ('HELM-TARGET=' + $t)"
    _, out = ps(script, 30)
    m = re.search(r"HELM-TARGET=(.+)", out)
    if not m:
        raise PcError(502, f"could not prepare target on the PC: {out.strip()[-300:]}")
    target = norm(m.group(1).strip())
    _sftp(f'put "{local}" {_sftp_path(target)}\n')
    return {"path": target, "size": local.stat().st_size}


def push_dir(local: Path, dest_dir: str) -> dict:
    """A box folder into dest_dir on the PC in one recursive sftp put.
    A clash with an existing folder becomes name-1, like files."""
    target_dir = norm(dest_dir)
    script = (f"$d={ps_quote(target_dir)}; New-Item -ItemType Directory -Force -Path $d | Out-Null; "
              f"$n={ps_quote(local.name)}; $t=Join-Path $d $n; $i=1; "
              "while (Test-Path -LiteralPath $t) { $t=Join-Path $d ($n + '-' + $i); $i++ }; "
              "Write-Output ('HELM-TARGET=' + $t)")
    _, out = ps(script, 30)
    m = re.search(r"HELM-TARGET=(.+)", out)
    if not m:
        raise PcError(502, f"could not prepare target on the PC: {out.strip()[-300:]}")
    target = norm(m.group(1).strip())
    _sftp(f'put -r "{local}" {_sftp_path(target)}\n')
    n = size = 0
    for f in local.rglob("*"):
        if f.is_file() and not f.is_symlink():
            n, size = n + 1, size + f.stat().st_size
    return {"path": target, "files": n, "size": size}


def mkdir(path: str) -> dict:
    p = norm(path)
    rc, out = ps(f"New-Item -ItemType Directory -Force -Path {ps_quote(p)} | Out-Null", 30)
    if rc != 0:
        raise PcError(502, out.strip()[-300:])
    return {"path": p}


def delete(path: str) -> dict:
    """To the PC's Recycle Bin, never a hard delete."""
    p = norm(path)
    if len(p) <= 3 or p.rstrip("/").lower() in (PC_HOME.lower(), "c:/users", "c:/windows"):
        raise PcError(400, f"refusing to delete {p}")
    script = (f"Add-Type -AssemblyName Microsoft.VisualBasic; $p={ps_quote(p)}; "
              "if (Test-Path -LiteralPath $p -PathType Container) { "
              "[Microsoft.VisualBasic.FileIO.FileSystem]::DeleteDirectory($p,'OnlyErrorDialogs','SendToRecycleBin') } "
              "else { [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile($p,'OnlyErrorDialogs','SendToRecycleBin') }")
    rc, out = ps(script, 60)
    if rc != 0:
        raise PcError(502, out.strip()[-300:])
    return {"recycled": p}
