//! Helm for Windows: native shell around the Helm web UI.
//!
//! The UI never sees credentials. They are compiled in as `creds.bin`,
//! encrypted with the owner's password (scrypt + AES-256-GCM, see
//! tools/seal.py). `unlock` decrypts them into memory; every request to
//! helmd then goes through this process over mTLS with the bearer token.

use std::collections::{HashMap, HashSet};
use std::sync::atomic::{AtomicU32, AtomicU64, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};

use aes_gcm::aead::{Aead, KeyInit};
use aes_gcm::{Aes256Gcm, Nonce};
use futures_util::{SinkExt, StreamExt};
use serde::Deserialize;
use serde_json::{json, Value};
use tauri::{AppHandle, Emitter, Manager, State};
use tokio::sync::{mpsc, Mutex};
use tokio_tungstenite::tungstenite::client::IntoClientRequest;
use tokio_tungstenite::tungstenite::Message;
use zeroize::Zeroize;

static SEALED: &[u8] = include_bytes!("../creds.bin");
const MAGIC: &[u8] = b"HELMW1";

#[derive(Deserialize)]
struct Creds {
    base: String,
    token: String,
    cert_pem: String,
    key_pem: String,
}

struct Conn {
    base: String,
    token: String,
    http: reqwest::Client,
    tls: Arc<rustls::ClientConfig>,
}

#[derive(Default)]
struct AppState {
    conn: Mutex<Option<Arc<Conn>>>,
    streams: Mutex<HashMap<u64, mpsc::UnboundedSender<Option<String>>>>,
    next_stream: AtomicU64,
    failures: AtomicU32,
    // Transfer ids the UI asked to cancel; checked on every chunk.
    cancelled: std::sync::Mutex<HashSet<String>>,
}

/// Byte counter for one upload or download. Emits throttled "transfer"
/// events {id, done, total} so the UI can draw a progress bar, and aborts
/// the transfer once its id lands in AppState.cancelled.
struct Progress {
    app: AppHandle,
    id: String,
    total: u64,
    done: u64,
    last: Instant,
}

impl Progress {
    fn new(app: AppHandle, id: String, total: u64) -> Self {
        let p = Progress { app, id, total, done: 0, last: Instant::now() };
        p.emit();
        p
    }
    fn emit(&self) {
        let _ = self.app.emit("transfer", json!({"id": self.id, "done": self.done, "total": self.total}));
    }
    fn tick(&mut self, n: usize) -> Result<(), String> {
        self.done += n as u64;
        if self.app.state::<AppState>().cancelled.lock().map(|c| c.contains(&self.id)).unwrap_or(false) {
            return Err("cancelled".into());
        }
        if self.last.elapsed() >= Duration::from_millis(150) {
            self.last = Instant::now();
            self.emit();
        }
        Ok(())
    }
    fn finish(self) {
        self.emit();
        if let Ok(mut c) = self.app.state::<AppState>().cancelled.lock() {
            c.remove(&self.id);
        }
    }
}

fn decrypt(password: &str) -> Result<Creds, String> {
    let min = MAGIC.len() + 16 + 12 + 16;
    if SEALED.len() < min || &SEALED[..MAGIC.len()] != MAGIC {
        return Err("This build has no sealed credentials.".into());
    }
    let salt = &SEALED[MAGIC.len()..MAGIC.len() + 16];
    let nonce = &SEALED[MAGIC.len() + 16..MAGIC.len() + 28];
    let ct = &SEALED[MAGIC.len() + 28..];
    let params = scrypt::Params::new(17, 8, 1, 32).map_err(|e| e.to_string())?;
    let mut key = [0u8; 32];
    scrypt::scrypt(password.as_bytes(), salt, &params, &mut key).map_err(|e| e.to_string())?;
    let cipher = Aes256Gcm::new_from_slice(&key).map_err(|e| e.to_string())?;
    key.zeroize();
    let mut plain = cipher
        .decrypt(Nonce::from_slice(nonce), ct)
        .map_err(|_| "Wrong password.".to_string())?;
    let creds: Result<Creds, String> =
        serde_json::from_slice(&plain).map_err(|e| format!("Bad credentials: {e}"));
    plain.zeroize();
    creds
}

fn tls_config(c: &Creds) -> Result<rustls::ClientConfig, String> {
    let certs = rustls_pemfile::certs(&mut c.cert_pem.as_bytes())
        .collect::<Result<Vec<_>, _>>()
        .map_err(|e| format!("cert: {e}"))?;
    let key = rustls_pemfile::private_key(&mut c.key_pem.as_bytes())
        .map_err(|e| format!("key: {e}"))?
        .ok_or("no private key in credentials")?;
    let mut roots = rustls::RootCertStore::empty();
    roots.extend(webpki_roots::TLS_SERVER_ROOTS.iter().cloned());
    rustls::ClientConfig::builder_with_provider(Arc::new(rustls::crypto::ring::default_provider()))
        .with_safe_default_protocol_versions()
        .map_err(|e| e.to_string())?
        .with_root_certificates(roots)
        .with_client_auth_cert(certs, key)
        .map_err(|e| format!("client cert: {e}"))
}

async fn conn(state: &State<'_, AppState>) -> Result<Arc<Conn>, String> {
    state.conn.lock().await.clone().ok_or_else(|| "locked".to_string())
}

/// Only absolute paths on the configured host. "@evil.example/x" or
/// ".evil.example/x" appended to the base would otherwise send the bearer
/// token to another host.
fn url(c: &Conn, path: &str) -> Result<String, String> {
    if !path.starts_with('/') {
        return Err(format!("bad path: {path}"));
    }
    Ok(format!("{}{}", c.base.trim_end_matches('/'), path))
}

async fn into_json(resp: reqwest::Response) -> Result<Value, String> {
    let status = resp.status();
    let text = resp.text().await.map_err(|e| e.to_string())?;
    if !status.is_success() {
        let detail = serde_json::from_str::<Value>(&text)
            .ok()
            .and_then(|v| v.get("detail").map(|d| d.as_str().map(String::from).unwrap_or(d.to_string())))
            .unwrap_or(text);
        return Err(format!("HTTP {}: {}", status.as_u16(), detail));
    }
    if text.trim().is_empty() {
        return Ok(Value::Null);
    }
    serde_json::from_str(&text).map_err(|e| format!("bad JSON from server: {e}"))
}

/// Open an http(s) link in the default browser (Mission opportunity links).
/// Only web URLs pass, so the UI can't use this to launch local programs.
#[tauri::command]
fn open_url(url: String) -> Result<(), String> {
    let u = url.trim();
    let lower = u.to_ascii_lowercase();
    if !(lower.starts_with("https://") || lower.starts_with("http://")) || u.chars().any(|c| c.is_control() || c == '"') {
        return Err("only http(s) links can be opened".into());
    }
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        const CREATE_NO_WINDOW: u32 = 0x0800_0000;
        std::process::Command::new("rundll32.exe")
            .args(["url.dll,FileProtocolHandler", u])
            .creation_flags(CREATE_NO_WINDOW)
            .spawn()
            .map_err(|e| format!("could not open the browser: {e}"))?;
    }
    #[cfg(not(windows))]
    {
        std::process::Command::new("xdg-open").arg(u).spawn().map_err(|e| format!("could not open the browser: {e}"))?;
    }
    Ok(())
}

#[tauri::command]
async fn unlock(password: String, state: State<'_, AppState>) -> Result<String, String> {
    // Slow down guessing: each failure adds a second before the next try.
    let fails = state.failures.load(Ordering::SeqCst);
    if fails > 0 {
        tokio::time::sleep(Duration::from_secs(fails.min(30) as u64)).await;
    }
    let result = tokio::task::spawn_blocking(move || {
        let mut pw = password;
        let r = decrypt(&pw);
        pw.zeroize();
        r
    })
    .await
    .map_err(|e| e.to_string())?;
    let creds = match result {
        Ok(c) => c,
        Err(e) => {
            state.failures.fetch_add(1, Ordering::SeqCst);
            return Err(e);
        }
    };
    state.failures.store(0, Ordering::SeqCst);
    let tls = Arc::new(tls_config(&creds)?);
    let http = reqwest::Client::builder()
        .use_preconfigured_tls((*tls).clone())
        .connect_timeout(Duration::from_secs(15))
        .build()
        .map_err(|e| e.to_string())?;
    let base = creds.base.clone();
    *state.conn.lock().await = Some(Arc::new(Conn { base: creds.base, token: creds.token, http, tls }));
    Ok(base)
}

#[tauri::command]
async fn lock(state: State<'_, AppState>) -> Result<(), String> {
    *state.conn.lock().await = None;
    for (_, tx) in state.streams.lock().await.drain() {
        let _ = tx.send(None);
    }
    Ok(())
}

#[tauri::command]
async fn api(
    method: String,
    path: String,
    body: Option<Value>,
    timeout_secs: Option<u64>,
    state: State<'_, AppState>,
) -> Result<Value, String> {
    let c = conn(&state).await?;
    let m = reqwest::Method::from_bytes(method.to_uppercase().as_bytes()).map_err(|e| e.to_string())?;
    let mut req = c
        .http
        .request(m, url(&c, &path)?)
        .bearer_auth(&c.token)
        .timeout(Duration::from_secs(timeout_secs.unwrap_or(120)));
    if let Some(b) = body {
        req = req.json(&b);
    }
    into_json(req.send().await.map_err(|e| format!("Network: {e}"))?).await
}

/// Stream one local file as the multipart `file` part to `target`.
async fn upload_file(
    c: &Conn,
    target: &str,
    local_path: &std::path::Path,
    fields: Vec<(String, String)>,
    progress: Option<(AppHandle, String)>,
) -> Result<Value, String> {
    let shown = local_path.display();
    // Stream the file instead of reading it whole into memory: a multi-GB
    // upload used to need that much RAM in the app.
    let file = tokio::fs::File::open(local_path).await.map_err(|e| format!("{shown}: {e}"))?;
    let meta = file.metadata().await.map_err(|e| format!("{shown}: {e}"))?;
    if !meta.is_file() {
        return Err(format!("{shown}: not a file"));
    }
    let len = meta.len();
    let tracker = progress.map(|(app, id)| Progress::new(app, id, len));
    let body_stream = futures_util::stream::try_unfold((file, tracker), |(mut f, mut t)| async move {
        use tokio::io::AsyncReadExt;
        let mut buf = vec![0u8; 256 * 1024];
        let n = f.read(&mut buf).await?;
        if n == 0 {
            if let Some(t) = t {
                t.finish();
            }
            return Ok::<_, std::io::Error>(None);
        }
        if let Some(t) = t.as_mut() {
            t.tick(n).map_err(std::io::Error::other)?;
        }
        buf.truncate(n);
        Ok(Some((buf, (f, t))))
    });
    let name = local_path
        .file_name()
        .map(|n| n.to_string_lossy().to_string())
        .unwrap_or_else(|| "upload".into());
    post_file(c, target, reqwest::Body::wrap_stream(body_stream), len, name, fields).await
}

/// POST one multipart `file` part (a body of known length) plus form fields.
async fn post_file(
    c: &Conn,
    target: &str,
    body: reqwest::Body,
    len: u64,
    name: String,
    fields: Vec<(String, String)>,
) -> Result<Value, String> {
    let mut form = reqwest::multipart::Form::new().part("file", reqwest::multipart::Part::stream_with_length(body, len).file_name(name));
    for (k, v) in fields {
        form = form.text(k, v);
    }
    let resp = c
        .http
        .post(target)
        .bearer_auth(&c.token)
        .timeout(Duration::from_secs(3600))
        .multipart(form)
        .send()
        .await
        .map_err(|e| format!("Network: {e}"))?;
    into_json(resp).await
}

/// Multipart upload of a local file. `fields` become extra form fields.
#[tauri::command]
async fn upload(
    endpoint: String,
    local_path: String,
    fields: HashMap<String, String>,
    transfer: Option<String>,
    app: AppHandle,
    state: State<'_, AppState>,
) -> Result<Value, String> {
    let c = conn(&state).await?;
    let target = url(&c, &endpoint)?;
    let r = upload_file(&c, &target, std::path::Path::new(&local_path), fields.into_iter().collect(), transfer.clone().map(|id| (app, id))).await;
    cancelled_message(&state, transfer, r)
}

#[derive(Deserialize)]
struct BytesMeta {
    endpoint: String,
    name: String,
    #[serde(default)]
    fields: HashMap<String, String>,
    transfer: Option<String>,
}

/// Decode a %XX-escaped string (what encodeURIComponent produces).
fn percent_decode(s: &str) -> Result<String, String> {
    let b = s.as_bytes();
    let mut out = Vec::with_capacity(b.len());
    let mut i = 0;
    while i < b.len() {
        if b[i] == b'%' {
            let hex = s.get(i + 1..i + 3).ok_or("bad escape")?;
            out.push(u8::from_str_radix(hex, 16).map_err(|_| "bad escape")?);
            i += 3;
        } else {
            out.push(b[i]);
            i += 1;
        }
    }
    String::from_utf8(out).map_err(|e| e.to_string())
}

/// Multipart upload of bytes the webview holds: a pasted screenshot, or a
/// file pasted from Explorer (the webview gets its contents but not a path).
/// The raw invoke body is the file; the `x-helm-meta` header carries
/// URI-encoded JSON {endpoint, name, fields, transfer?}, since header values
/// must be ASCII. Same progress and cancel behaviour as `upload`.
#[tauri::command]
async fn upload_bytes(request: tauri::ipc::Request<'_>, app: AppHandle, state: State<'_, AppState>) -> Result<Value, String> {
    let tauri::ipc::InvokeBody::Raw(data) = request.body() else {
        return Err("upload_bytes expects a raw body".into());
    };
    let data = data.clone();
    let meta = request
        .headers()
        .get("x-helm-meta")
        .and_then(|v| v.to_str().ok())
        .ok_or("missing x-helm-meta")?;
    let meta: BytesMeta = serde_json::from_str(&percent_decode(meta)?).map_err(|e| format!("bad x-helm-meta: {e}"))?;
    let c = conn(&state).await?;
    let target = url(&c, &meta.endpoint)?;
    let len = data.len() as u64;
    let tracker = meta.transfer.clone().map(|id| Progress::new(app, id, len));
    let body_stream = futures_util::stream::try_unfold((data, 0usize, tracker), |(data, off, mut t)| async move {
        if off >= data.len() {
            if let Some(t) = t {
                t.finish();
            }
            return Ok::<_, std::io::Error>(None);
        }
        let end = (off + 256 * 1024).min(data.len());
        let chunk = data[off..end].to_vec();
        if let Some(t) = t.as_mut() {
            t.tick(chunk.len()).map_err(std::io::Error::other)?;
        }
        Ok(Some((chunk, (data, end, t))))
    });
    let r = post_file(&c, &target, reqwest::Body::wrap_stream(body_stream), len, meta.name, meta.fields.into_iter().collect()).await;
    cancelled_message(&state, meta.transfer, r)
}

/// Files and (empty-or-not) subfolders under `root`, as `/`-joined paths
/// relative to it. Symlinks are not followed, so a link loop can't recurse
/// forever; linked files are uploaded, linked folders are skipped.
fn walk_folder(root: &std::path::Path) -> Result<(Vec<(String, std::path::PathBuf)>, Vec<String>), String> {
    let mut files = Vec::new();
    let mut dirs = Vec::new();
    let mut stack = vec![(root.to_path_buf(), String::new())];
    while let Some((dir, rel)) = stack.pop() {
        let mut entries: Vec<_> = std::fs::read_dir(&dir)
            .map_err(|e| format!("{}: {e}", dir.display()))?
            .filter_map(|e| e.ok())
            .collect();
        entries.sort_by_key(|e| e.file_name());
        for e in entries {
            let name = e.file_name().to_string_lossy().to_string();
            let child_rel = if rel.is_empty() { name.clone() } else { format!("{rel}/{name}") };
            let ft = match e.file_type() {
                Ok(t) => t,
                Err(_) => continue,
            };
            if ft.is_dir() {
                dirs.push(child_rel.clone());
                stack.push((e.path(), child_rel));
            } else if ft.is_file() || (ft.is_symlink() && e.path().is_file()) {
                files.push((child_rel, e.path()));
            }
        }
    }
    files.sort_by(|a, b| a.0.cmp(&b.0));
    dirs.sort();
    Ok((files, dirs))
}

/// Upload a local folder recursively into box folder `remote_dir`.
/// Creates `<remote_dir>/<name>` (made unique, so two uploads never merge),
/// then one /box/upload per file with `rel`. Progress arrives as
/// `folder-upload` events `{job, done, total, rel, error?}`.
/// With `host` "pc" the target is the Windows PC instead: /pc/fs/mkdir (no
/// unique option there, so an existing folder is merged into; clashing files
/// are renamed name-1.ext by helmd) and /pc/upload.
#[tauri::command]
async fn upload_folder(
    job: String,
    local_dir: String,
    remote_dir: String,
    host: Option<String>,
    app: AppHandle,
    state: State<'_, AppState>,
) -> Result<Value, String> {
    let c = conn(&state).await?;
    let root = std::path::PathBuf::from(&local_dir);
    let name = root
        .file_name()
        .map(|n| n.to_string_lossy().to_string())
        .ok_or_else(|| format!("{local_dir}: not a folder"))?;
    let walk_root = root.clone();
    let (files, dirs) = tokio::task::spawn_blocking(move || walk_folder(&walk_root))
        .await
        .map_err(|e| e.to_string())??;
    let pc = host.as_deref() == Some("pc");
    let mkdir_path = if pc { "/pc/fs/mkdir" } else { "/box/fs/mkdir" };
    let top = format!("{}/{}", remote_dir.trim_end_matches('/'), name);
    let body = if pc { json!({"path": top}) } else { json!({"path": top, "unique": true}) };
    let mkdir = c
        .http
        .post(url(&c, mkdir_path)?)
        .bearer_auth(&c.token)
        .timeout(Duration::from_secs(if pc { 120 } else { 60 }))
        .json(&body)
        .send()
        .await
        .map_err(|e| format!("Network: {e}"))?;
    let made = into_json(mkdir).await?;
    let dest = made
        .get("path")
        .and_then(|p| p.as_str())
        .ok_or("mkdir returned no path")?
        .to_string();
    let target = url(&c, if pc { "/pc/upload" } else { "/box/upload" })?;
    let total = files.len();
    let mut failed = Vec::new();
    let mut uploaded = 0usize;
    let mut bytes = 0u64;
    let _ = app.emit("folder-upload", json!({"job": job, "done": 0, "total": total}));
    for (i, (rel, path)) in files.iter().enumerate() {
        // Locking mid-upload stops the job instead of carrying on with
        // credentials the UI believes are gone.
        if state.conn.lock().await.is_none() {
            return Err("locked".into());
        }
        let fields = vec![("dir".to_string(), dest.clone()), ("rel".to_string(), rel.clone())];
        let r = upload_file(&c, &target, path, fields, None).await;
        let error = match &r {
            Ok(v) => {
                uploaded += 1;
                bytes += v.get("size").and_then(|s| s.as_u64()).unwrap_or(0);
                None
            }
            Err(e) => {
                failed.push(json!({"rel": rel, "error": e}));
                Some(e.clone())
            }
        };
        let _ = app.emit("folder-upload", json!({"job": job, "done": i + 1, "total": total, "rel": rel, "error": error}));
    }
    // Folders with no files in them would otherwise not exist on the box.
    for d in dirs {
        let has_file = files.iter().any(|(rel, _)| rel.starts_with(&format!("{d}/")));
        if has_file {
            continue;
        }
        let ok = match c
            .http
            .post(url(&c, mkdir_path)?)
            .bearer_auth(&c.token)
            .timeout(Duration::from_secs(if pc { 120 } else { 60 }))
            .json(&json!({"path": format!("{dest}/{d}")}))
            .send()
            .await
        {
            Ok(resp) => into_json(resp).await.is_ok(),
            Err(_) => false,
        };
        if !ok {
            failed.push(json!({"rel": format!("{d}/"), "error": "could not create folder"}));
        }
    }
    Ok(json!({"path": dest, "total": total, "uploaded": uploaded, "bytes": bytes, "failed": failed}))
}

/// Stream a box file (or zipped folder) to a local path. `endpoint` picks
/// the source: /box/fs/download (default) or /pc/fs/download.
#[tauri::command]
async fn download(
    remote_path: String,
    dest: String,
    transfer: Option<String>,
    endpoint: Option<String>,
    app: AppHandle,
    state: State<'_, AppState>,
) -> Result<u64, String> {
    let endpoint = match endpoint.as_deref() {
        None | Some("/box/fs/download") => "/box/fs/download",
        Some("/pc/fs/download") => "/pc/fs/download",
        Some(other) => return Err(format!("unsupported download endpoint {other}")),
    };
    let r = download_inner(remote_path, dest, endpoint, transfer.clone().map(|id| (app, id)), &state).await;
    cancelled_message(&state, transfer, r)
}

/// Turn the low-level error of a cancelled transfer into a plain "cancelled"
/// and forget the id so it can't leak into a later transfer.
fn cancelled_message<T>(state: &State<'_, AppState>, id: Option<String>, r: Result<T, String>) -> Result<T, String> {
    let Some(id) = id else { return r };
    let was = state.cancelled.lock().map(|mut c| c.remove(&id)).unwrap_or(false);
    match r {
        Err(_) if was => Err("cancelled".into()),
        other => other,
    }
}

#[tauri::command]
fn cancel_transfer(id: String, state: State<'_, AppState>) {
    if let Ok(mut c) = state.cancelled.lock() {
        c.insert(id);
    }
}

async fn download_inner(
    remote_path: String,
    dest: String,
    endpoint: &str,
    progress: Option<(AppHandle, String)>,
    state: &State<'_, AppState>,
) -> Result<u64, String> {
    use tokio::io::AsyncWriteExt;
    let c = conn(&state).await?;
    let resp = c
        .http
        .get(url(&c, endpoint)?)
        .query(&[("path", remote_path.as_str())])
        .bearer_auth(&c.token)
        .timeout(Duration::from_secs(6 * 3600))
        .send()
        .await
        .map_err(|e| format!("Network: {e}"))?;
    if !resp.status().is_success() {
        return into_json(resp).await.map(|_| 0);
    }
    let len = resp.content_length().unwrap_or(0);
    let mut tracker = progress.map(|(app, id)| Progress::new(app, id, len));
    let part = format!("{dest}.part");
    let written: Result<u64, String> = async {
        let mut f = tokio::fs::File::create(&part).await.map_err(|e| e.to_string())?;
        let mut stream = resp.bytes_stream();
        let mut total = 0u64;
        while let Some(chunk) = stream.next().await {
            let chunk = chunk.map_err(|e| e.to_string())?;
            total += chunk.len() as u64;
            if let Some(t) = tracker.as_mut() {
                t.tick(chunk.len())?;
            }
            f.write_all(&chunk).await.map_err(|e| e.to_string())?;
        }
        f.flush().await.map_err(|e| e.to_string())?;
        if let Some(t) = tracker.take() {
            t.finish();
        }
        Ok(total)
    }
    .await;
    // A dropped connection used to leave a partial "<name>.part" behind.
    let total = match written {
        Ok(t) => t,
        Err(e) => {
            let _ = tokio::fs::remove_file(&part).await;
            return Err(e);
        }
    };
    let _ = tokio::fs::remove_file(&dest).await;
    tokio::fs::rename(&part, &dest).await.map_err(|e| e.to_string())?;
    Ok(total)
}

/// Fetch a small box file into memory for previews and image thumbnails.
/// Returns `{size, truncated, text}` for UTF-8 content, otherwise
/// `{size, truncated, b64}`. Capped at `max_bytes` (default 512 KB, max 8 MB).
#[tauri::command]
async fn fetch_file(remote_path: String, max_bytes: Option<u64>, state: State<'_, AppState>) -> Result<Value, String> {
    let cap = max_bytes.unwrap_or(512 * 1024).min(8 * 1024 * 1024) as usize;
    let c = conn(&state).await?;
    let resp = c
        .http
        .get(url(&c, "/box/fs/download")?)
        .query(&[("path", remote_path.as_str())])
        .bearer_auth(&c.token)
        .timeout(Duration::from_secs(120))
        .send()
        .await
        .map_err(|e| format!("Network: {e}"))?;
    if !resp.status().is_success() {
        return into_json(resp).await;
    }
    let size = resp.content_length().unwrap_or(0);
    let mut buf: Vec<u8> = Vec::new();
    let mut truncated = false;
    let mut stream = resp.bytes_stream();
    while let Some(chunk) = stream.next().await {
        let chunk = chunk.map_err(|e| e.to_string())?;
        let room = cap - buf.len();
        if chunk.len() > room {
            buf.extend_from_slice(&chunk[..room]);
            truncated = true;
            break;
        }
        buf.extend_from_slice(&chunk);
    }
    let size = if size == 0 { buf.len() as u64 } else { size };
    if !buf.contains(&0u8) {
        // A cut can land inside a multi-byte character; drop up to 3 bytes.
        for cut in 0..4usize.min(buf.len() + 1) {
            if let Ok(s) = std::str::from_utf8(&buf[..buf.len() - cut]) {
                if cut == 0 || truncated {
                    return Ok(json!({"size": size, "truncated": truncated, "text": s}));
                }
            }
        }
    }
    Ok(json!({"size": size, "truncated": truncated, "b64": b64(&buf)}))
}

fn b64(data: &[u8]) -> String {
    const T: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let mut out = String::with_capacity((data.len() + 2) / 3 * 4);
    for ch in data.chunks(3) {
        let n = (ch[0] as u32) << 16 | (*ch.get(1).unwrap_or(&0) as u32) << 8 | *ch.get(2).unwrap_or(&0) as u32;
        out.push(T[(n >> 18) as usize & 63] as char);
        out.push(T[(n >> 12) as usize & 63] as char);
        out.push(if ch.len() > 1 { T[(n >> 6) as usize & 63] as char } else { '=' });
        out.push(if ch.len() > 2 { T[n as usize & 63] as char } else { '=' });
    }
    out
}

/// Open the live event stream for a session. Frames arrive as `ws` events:
/// `{id, data}` per frame, then `{id, closed: true, error?}` once.
#[tauri::command]
async fn ws_open(session_id: String, after: u64, app: AppHandle, state: State<'_, AppState>) -> Result<u64, String> {
    let c = conn(&state).await?;
    let id = state.next_stream.fetch_add(1, Ordering::SeqCst) + 1;
    let ws_base = c.base.replacen("https://", "wss://", 1).replacen("http://", "ws://", 1);
    let target = format!("{}/sessions/{}/stream?after={}", ws_base.trim_end_matches('/'), session_id, after);
    let mut req = target.into_client_request().map_err(|e| e.to_string())?;
    req.headers_mut().insert(
        "Authorization",
        format!("Bearer {}", c.token).parse().map_err(|_| "bad token".to_string())?,
    );
    let (tx, mut rx) = mpsc::unbounded_channel::<Option<String>>();
    state.streams.lock().await.insert(id, tx);
    // lock() may have drained the map between conn() above and the insert;
    // don't leave a live authenticated stream behind a locked UI.
    if state.conn.lock().await.is_none() {
        state.streams.lock().await.remove(&id);
        return Err("locked".into());
    }
    let tls = c.tls.clone();
    tauri::async_runtime::spawn(async move {
        let connector = tokio_tungstenite::Connector::Rustls(tls);
        let connected = tokio::time::timeout(
            Duration::from_secs(20),
            tokio_tungstenite::connect_async_tls_with_config(req, None, false, Some(connector)),
        )
        .await;
        let ws = match connected {
            Ok(Ok((ws, _))) => ws,
            Ok(Err(e)) => {
                app.state::<AppState>().streams.lock().await.remove(&id);
                let _ = app.emit("ws", json!({"id": id, "closed": true, "error": e.to_string()}));
                return;
            }
            Err(_) => {
                app.state::<AppState>().streams.lock().await.remove(&id);
                let _ = app.emit("ws", json!({"id": id, "closed": true, "error": "connect timed out"}));
                return;
            }
        };
        let (mut sink, mut source) = ws.split();
        let mut error: Option<String> = None;
        loop {
            tokio::select! {
                out = rx.recv() => match out {
                    Some(Some(text)) => {
                        if let Err(e) = sink.send(Message::Text(text)).await { error = Some(e.to_string()); break; }
                    }
                    _ => { let _ = sink.close().await; break; }
                },
                // helmd pings every 20s; 60s of silence means the link is dead.
                frame = tokio::time::timeout(Duration::from_secs(60), source.next()) => match frame {
                    Ok(Some(Ok(Message::Text(t)))) => { let _ = app.emit("ws", json!({"id": id, "data": t})); }
                    Ok(Some(Ok(Message::Ping(p)))) => { let _ = sink.send(Message::Pong(p)).await; }
                    Ok(Some(Ok(Message::Close(_)))) | Ok(None) => break,
                    Ok(Some(Ok(_))) => {}
                    Ok(Some(Err(e))) => { error = Some(e.to_string()); break; }
                    Err(_) => { error = Some("stream went quiet".into()); break; }
                }
            }
        }
        // Streams that end on their own (server close, timeout) were never
        // removed from the map, so their senders accumulated for the app's life.
        app.state::<AppState>().streams.lock().await.remove(&id);
        let _ = app.emit("ws", json!({"id": id, "closed": true, "error": error}));
    });
    Ok(id)
}

#[tauri::command]
async fn ws_send(id: u64, text: String, state: State<'_, AppState>) -> Result<(), String> {
    match state.streams.lock().await.get(&id) {
        Some(tx) => tx.send(Some(text)).map_err(|_| "stream closed".to_string()),
        None => Err("stream closed".into()),
    }
}

#[tauri::command]
async fn ws_close(id: u64, state: State<'_, AppState>) -> Result<(), String> {
    if let Some(tx) = state.streams.lock().await.remove(&id) {
        let _ = tx.send(None);
    }
    Ok(())
}

#[cfg_attr(mobile, tauri::mobile_entry_point)]
pub fn run() {
    tauri::Builder::default()
        .plugin(tauri_plugin_dialog::init())
        .manage(AppState::default())
        .invoke_handler(tauri::generate_handler![unlock, lock, api, upload, upload_bytes, upload_folder, download, cancel_transfer, fetch_file, open_url, ws_open, ws_send, ws_close])
        .run(tauri::generate_context!())
        .expect("error while running Helm");
}
