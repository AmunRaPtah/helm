# Helm protocol (v1)

Helm = native iOS chat client for the CLI harnesses on this box.
Two halves share this contract: `server/` (helmd, Python) and `ios/` (SwiftUI).

## Transport and auth
- helmd listens on `http://10.66.66.1:3340` (wg0 only, never 0.0.0.0).
- Every request carries `Authorization: Bearer <token>`. WebSocket: same header,
  or `?token=` query param as fallback. Token lives in `~/.helm/token` (chmod 600)
  and in Bitwarden item "Helm Token".
- Public route (no WireGuard): `https://helm.178-18-250-254.sslip.io`, Caddy
  with mTLS (`client_auth require_and_verify`, CA `/root/.helm/pki/ca.pem`,
  copied to `/etc/caddy/helm/ca.pem`), proxied to wg0:3340 with
  `X-Helm-Route: public`. On that route the WebSocket `?token=` fallback is
  refused (URLs get logged); use the header. Client cert + p12 password are in
  Bitwarden item "Helm Client Cert". Issue another device cert from
  `/root/.helm/pki` with the same openssl steps (`-legacy` p12 for iOS).
- All bodies are JSON. Timestamps are unix seconds (float). IDs are short
  lowercase strings (`[a-z0-9]{8}`).

## Session model
A session = one conversation with one harness, running inside tmux session
`hx-<id>`. The tmux pane runs `helm-runner <id>`, which owns the harness
process(es), appends normalized events to `~/.helm/sessions/<id>/events.jsonl`,
reads user input from `~/.helm/sessions/<id>/inbox` (a FIFO), and prints a
human-readable transcript to the pane so `tmux attach -t hx-<id>` works.
`~/.helm/sessions/<id>/meta.json` holds the Session object.

### Session object
```json
{
  "id": "a1b2c3d4",
  "title": "fix grantfinder classify",     // first user message, truncated 60 chars; renameable
  "harness": "claude",                      // Harness.id
  "profile": null,                          // cx profile name for codex, else null
  "model": null,                            // optional override
  "cwd": "/root/projects/grantfinder",
  "permission": "bypass",                   // bypass | acceptEdits | default | plan
  "state": "idle",                          // starting | idle | running | exited
  "created": 1760800000.0,
  "updated": 1760800100.0,
  "last_seq": 42,                           // highest event seq written
  "native_session_id": "uuid-or-thread-id", // harness's own resume id, once known
  "tmux": "hx-a1b2c3d4"
}
```

### Harness object (`GET /harnesses`)
```json
{ "id": "claude", "name": "Claude Code", "command": "claude", "available": true,
  "host": "box", "note": null, "default_cwd": "C:/Users/…",
  "models": ["claude-opus-5-6"], "default_model": "claude-opus-5-6",
  "model_info": [{ "id": "claude-opus-5-6", "name": "Opus 5.6", "note": "Best for hard work" }],
  "default_model_name": "Opus 5.6", "supports_profiles": false, "profiles": [] }
```
New chats can use five harnesses: `claude` (Claude Code), `pc` (Claude Code PC),
`ds` (DS), `khermes` and `agy` (Antigravity). Chats made with a retired one (`cc`, `codex`,
`glm`, `dsv`, `sukuna`, `venice`, `api`) still open and resume.
`default_cwd` is only on `pc`.

`models` is a list of ids and `model_info` the same list with names. Claude
models are the newest version of each family that the CLI on that machine or
`catalog.KNOWN_LATEST` knows. `models: []` means the model is fixed (khermes).
A session stores a full model id; aliases such as `opus` are accepted and
resolved. An unknown model is a 400.

Session objects also carry `active_model` (what the chat runs on now) and
`model_label` (its name, "Opus 5.6"). Changing the model keeps the
conversation: Claude Code switches live, DS and Antigravity restart before the next message.
The result arrives as a `model` event.

## Event stream
Events are append-only, numbered by `seq` (1-based, per session). Each line in
events.jsonl and each WebSocket frame is one Event:
```json
{ "seq": 7, "ts": 1760800050.2, "type": "<type>", ...fields }
```
Types:
| type | fields | meaning |
|---|---|---|
| `user` | `text`, `attachments: [path]`, `queue_id`, `client_id` | message the user sent, emitted when its turn starts |
| `queued` | `queue_id`, `client_id`, `text`, `attachments`, `position` | message is waiting behind the running turn |
| `dequeued` | `queue_id`, `client_id` | queued message was cancelled |
| `assistant_delta` | `msg_id`, `text` | streaming text chunk; append to bubble `msg_id` |
| `assistant` | `msg_id`, `text` | final full text of bubble `msg_id` (replaces deltas) |
| `thinking` | `msg_id`, `text` | reasoning summary, collapsible |
| `tool_call` | `call_id`, `name`, `input` (string, pretty) | harness invoked a tool |
| `tool_result` | `call_id`, `output` (string, truncated 4000 chars), `is_error` | tool returned |
| `status` | `state` (`running`/`idle`/`exited`), `detail` | turn started/finished, process exit |
| `usage` | `input_tokens`, `output_tokens`, `cost_usd` (nullable) | end-of-turn usage |
| `error` | `text` | harness or runner error, show as red system bubble |
| `system` | `text`, `kind?` | informational; `kind` is `cleared`, `compacted` or `model` when it marks one of those |
| `model` | `model`, `label` | the chat now runs on this model |
| `limits` | `usage` | account usage changed; same object as one entry of `GET /usage` |

Clients render `assistant_delta` progressively and, when `assistant` with the
same `msg_id` arrives, replace the bubble text. Deltas are optional; a harness
that only emits final `assistant` events is valid.

## REST
| method | path | body | returns |
|---|---|---|---|
| GET | `/health` | | `{"ok":true,"version":"1"}` (no auth) |
| GET | `/harnesses` | | `[Harness]` |
| GET | `/sessions` | | `[Session]` sorted by `updated` desc |
| POST | `/sessions` | `{harness, profile?, model?, cwd?, permission?, text?}` | `Session` (creates tmux session; if `text` given, sends it as first message) |
| GET | `/sessions/{id}` | | `Session` |
| PATCH | `/sessions/{id}` | `{title?, model?, category?, pinned?, archived?}` | `Session`. `model` must be one of the harness's `models` (`""` = harness default); 400 for an unknown model or a fixed-model harness. Claude with a live runner switches in place (`/model X`); other long-lived harnesses restart the runner (409 while a turn is running); otherwise it applies from the next message, noted by a `system` event |
| DELETE | `/sessions/{id}` | | `{"ok":true}` (kills tmux, keeps files unless `?purge=1`) |
| GET | `/sessions/{id}/events?after=N&limit=500` | | `[Event]` |
| POST | `/sessions/{id}/messages` | `{text, attachments?: [path], client_id?}` | `{"ok":true,"queued":bool,"revived":bool}`; sent mid-turn it is queued, not rejected. `revived` means the chat's runner was dead and was restarted to take this message (a `status` event `state:"starting"`, detail `"runner was not running; restarted on send"`, is streamed first, so clients can show "Reconnecting…") |
| DELETE | `/sessions/{id}/queue/{queue_id}` | | `{"ok":true}`, cancel one queued message |
| DELETE | `/sessions/{id}/queue` | | `{"ok":true}`, cancel all queued messages |
| GET | `/sessions/{id}/commands` | | `{"commands":[name],"details":[Command],"shell":true}`, see Queue and commands |
| POST | `/sessions/{id}/interrupt` | | `{"ok":true}` (SIGINT to current turn) |
| POST | `/sessions/{id}/resume` | | `Session` (restart runner in tmux for an exited session, resuming native_session_id) |
| POST | `/upload` | multipart `file`, form `session_id` | `{"path": "/root/.helm/sessions/<id>/uploads/<name>"}` (an existing name gets a `-1`, `-2` suffix) |
| GET | `/dirs?path=/root/projects` | | `{"path", "entries":[{"name","is_dir"}]}` (dirs only, for cwd picker). A Windows path (`C:/...`) lists that folder **on the PC** and adds `parent` and `host:"pc"`; 404 if missing, 503 if the PC is offline |
| GET | `/usage` | | `{harness: {"windows":[{id:"week"\|"session", name, used (0-1), resets_at}], "note", "updated"}}`; harnesses with no reading yet are missing |
| GET | `/quota` | | raw JSON from `quota-axi --json` if available, else `{}` |

## Box remote control
helmd doubles as a remote control for the box. Same bearer token; reachable on
both wg0 and the public mTLS route (owner's choice, 2026-10-31). All output is
bounded (shell/tmux/transcript capped at ~20 KB).

| method | path | body | returns |
|---|---|---|---|
| GET | `/box/system` | | `{uptime_seconds, loadavg:[3], cpus, mem_total_mb, mem_available_mb, mem_used_mb, swap_total_mb, swap_used_mb, disk_total_gb, disk_free_gb, disk_used_pct, hostname, now}` |
| GET | `/box/git?path=` | | `{ok, path, root, branch, status:[{code, path}], status_truncated, diff, truncated}`; read-only `git status --porcelain` plus `git diff HEAD` of the folder's repo. Each git call is time-limited (15-20s), status is capped at 400 entries and diff at 200 KB (`truncated:true` past that). A folder outside a repo returns `{ok:false, error}` |
| GET | `/box/tmux` | | `{"sessions":[{name, windows, created, attached, is_helm, last_active, idle_hours}]}` (all tmux sessions, not just `hx-*`) |
| GET | `/box/tmux/{name}/capture?lines=200` | | `{name, text}` last N lines of the pane |
| POST | `/box/tmux/{name}/send` | `{keys}` | `{ok}` types keys literally (no tmux key names or flags), then Enter |
| GET | `/box/reaper` | | `{config:{enabled, idle_hours, include_non_helm}, candidates, last_run, interval_seconds}` auto-kill of idle tmux sessions (default on, 24h, `hx-*` only; attached and `main` never) |
| PUT | `/box/reaper` | `{enabled?, idle_hours?, include_non_helm?}` | same as GET; persisted in `$HELM_HOME/reaper.json` |
| POST | `/box/reaper/run` | | `{killed, ...status}` reap now; killed Helm sessions are marked `exited` and can be resumed |
| DELETE | `/box/tmux/{name}` | | `{ok}` kills the tmux session |
| GET | `/box/services` | | `{"services":[{name, active, enabled}]}` for the watched set |
| POST | `/box/services/{name}/{action}` | | `{ok, active, error?}`; action in `start`/`stop`/`restart` |
| GET | `/box/claude-sessions?limit=40` | | `{"sessions":[{id, project, path, modified, size_kb, summary}]}` recent Claude Code sessions |
| GET | `/box/claude-sessions/{project}/{id}?tail=60` | | `{id, project, turns:[{role, text, ts}]}` readable transcript tail |
| GET | `/box/burst` | | `{"models":[{model, target, held, detail}]}` GPU-burst container state |
| POST | `/box/burst/{model}/{action}` | | `{ok, detail}`; model in `glm`/`dsv`, action in `warm`/`status`/`release` |
| POST | `/box/shell` | `{cmd, cwd?, timeout?}` | `{ok, exit, output}` arbitrary `bash -lc` on the box |
| POST | `/box/upload` | multipart `file`, form `dir?` (absolute, default `/root/uploads`, created if missing), `rel?` (relative path under `dir` for folder uploads, subdirs created; `..` refused), `overwrite?` (default false) | `{path, size}`; streamed to a `.helmpart` temp then renamed; without `overwrite` a clash gets a `-1` suffix |
| GET | `/box/fs/list?path=` | | `{path, parent, entries: [{name, is_dir, size, mtime, is_link}]}`, folders first |
| GET | `/box/fs/tree?path=` | | `{root, name, files: [{rel, size}], dirs: [rel], total_size}` for a folder download; 413 above 20000 files |
| GET | `/box/fs/download?path=` | | the file, or a folder as a streamed stored `.zip` (`Content-Disposition: filename*=UTF-8''<name>.zip`) |
| POST | `/box/fs/mkdir` | `{path, unique?}` | `{path}`; `unique` turns an existing name into `name-1` instead of reusing it (folder uploads use this so they never merge) |
| GET | `/drop?after=0` | | `{dir, last_id, items:[{id, ts, from:"phone"\|"box"\|"pc", kind:"file"\|"note", name?, path?, size?, text, exists?, is_dir?}]}` the Drop thread; ids only grow, never reused |
| POST | `/drop/upload` | multipart `file`, form `caption?`, `sender?` (`phone` default, `box`, `pc`: the Windows app sends `pc`) | the new item; stored in `/root/drop` (`HELM_DROP_DIR`), clash gets `-1` |
| POST | `/drop/note` | `{text, sender?: "phone"\|"box"\|"pc"}` | the new item |
| POST | `/drop/send` | `{path, caption?, in_place?, sender?}` | puts a box file/folder in the thread as `from:sender` (`box` default; the Windows app sends `pc` for folders it uploaded); snapshot (hardlink or copy) into `/root/drop/to-phone/` unless `in_place`. Download with `/box/fs/download` |
| DELETE | `/drop/{id}?delete_file=0` | | `{ok}`; `delete_file=1` also trashes the file, but only if it lives under `/root/drop` |
| POST | `/box/fs/move` | `{src, dst}` | `{path}`; 409 if `dst` exists |
| POST | `/box/fs/copy` | `{src, dst}` | `{path}`; files or whole folders, symlinks stay symlinks; 404 `source not found`, 409 if `dst` exists, 400 for a folder into itself |
| POST | `/box/fs/delete` | `{path}` | `{trashed}`; moved to `~/.helm/trash`, purged after 7 days; `/`, `$HOME` and top-level dirs refused |

The thread is `$HELM_HOME/drop.jsonl` (flock-guarded). `server/helm-send` (linked to `~/.local/bin`) writes it directly: `helm-send FILE... [-c caption]`, `helm-send -m TEXT`, `helm-send --list`.

## PC controller (server 2026-12-04, Windows 2.1.0, iOS 1.6.0)
helmd also drives the owner's Windows PC (Windows 10, PowerShell 5.1). The PC
keeps a reverse tunnel to the box (`contabo-tun`, RemoteForward 2222 → its
OpenSSH server); helmd reaches it as the ssh alias `pc` (`HELM_PC_HOST`). Every
call goes over one multiplexed ssh master (`ControlMaster`, persist 15 min):
the link has ~250 ms RTT and a fresh login costs ~17 s, a multiplexed call
~2-4 s. Server code: `server/helmd/pc.py`.

Paths are Windows paths with forward slashes and an upper-case drive
(`C:/Users/ennyo/Documents`); backslashes are accepted and normalised. A PC
that is offline answers **503** (`PC unreachable`), a slow answer **504**.

### Claude Code on the PC: harness `pc`
`GET /harnesses` lists `{"id":"pc","name":"Claude Code PC","host":"pc",
"default_cwd":"C:/Users/ennyo","available":<PC online>}`.
Every harness object now carries `host` (`"box"` or `"pc"`). Clients pick the
`cwd` with `/dirs?path=C:/...` (PC folders) when the harness's host is `pc`.

`POST /sessions` with `harness:"pc"` needs a Windows `cwd` (default
`default_cwd`; a Linux path is 400, and a Windows path on a box harness is 400).
The session's `meta.host` is `"pc"`. It behaves like a `claude` session: the
runner on the box runs `ssh pc powershell -EncodedCommand ...` → `claude -p
--input-format stream-json --output-format stream-json ...` in that folder on
the PC (PC's own Claude login), so events, queue, resume and models are the same.
Differences:
- first reply takes ~15 s (ssh + claude start on a slow laptop);
- `interrupt` is sent in-band (`control_request` subtype `interrupt`), the PC
  process keeps running and takes the next message;
- `!cmd` runs in PowerShell on the PC, in the session folder;
- attachments: images go inline as before; other files are copied to
  `C:/Users/ennyo/helm-uploads/<session>/` and Claude is given that path.

### PC endpoints
| method | path | body | returns |
|---|---|---|---|
| GET | `/pc/status` | | `{online, host, home, latency_ms, error, checked, claude}`; `online` = the PC's sshd answers through the tunnel (banner check, ~1 s); `claude` = PC's `claude --version` |
| GET | `/pc/system` | | `{hostname, user, os, version, cpu, cores, cpu_pct, mem_total_mb, mem_free_mb, mem_used_mb, uptime_seconds, disks:[{mount, label, total_gb, free_gb, used_pct}], gpus:[{name, util, mem_used_mb, mem_total_mb, temp_c}], battery_pct, on_ac}` |
| POST | `/pc/shell` | `{cmd, cwd?, timeout?}` (timeout ≤ 900 s) | `{ok, exit, output}`; PowerShell, output capped ~20 KB |
| GET | `/pc/procs?sort=cpu&limit=60&q=` | | `{"procs":[{pid, name, cpu_s, rss_mb, title, started}]}`; sort is cpu, mem or time; `title` = main window title |
| POST | `/pc/procs/{pid}/kill` | | `{ok, error}` (Stop-Process -Force; pid ≤ 4 refused) |
| POST | `/pc/power/{action}` | | `{ok, output}`; `restart` / `shutdown` (15 s grace), `cancel` (aborts a pending one), `sleep` |
| GET | `/pc/drives` | | `{"drives":[{name:"C:/", free_gb, used_gb}]}` |
| GET | `/pc/fs/list?path=&dirs_only=0` | | `{path, parent, entries:[{name, is_dir, size, mtime, is_link, hidden}]}` folders first; 404 if not a folder |
| GET | `/pc/fs/download?path=` | | the file, or a folder as a `.zip`; staged on the box via sftp, then streamed |
| POST | `/pc/upload` | multipart `file`, form `dir?` (default `C:/Users/ennyo/Downloads/Helm`, created), `rel?` (folder uploads), `overwrite?` | `{path, size}`; a clash becomes `name-1.ext` |
| POST | `/pc/fs/mkdir` | `{path}` | `{path}` |
| POST | `/pc/fs/delete` | `{path}` | `{recycled}`; to the PC's Recycle Bin. Drive roots, the home folder, `C:/Users`, `C:/Windows` refused |
| POST | `/pc/send` | `{src?: box path, drop_id?: Drop item id, dir?}` | box file/folder or a Drop item → PC folder (default `Downloads/Helm`): `{path, size, files?}`. Folders go in one recursive sftp; a clashing name becomes `name-1` |
| POST | `/pc/to-drop` | `{path, caption?}` | a PC file or folder into the Drop thread as `from:"pc"` (so it shows on the phone); the new item |

Transfer speed is bounded by the PC's uplink through the tunnel, not by helmd.

### Box controller (iOS 1.4.0)
Live-control endpoints that back the Box dashboard. Server code is `server/helmd/control.py`.
A background sampler records CPU, memory, swap, load, network and disk I/O every 5s into a ring buffer.
Disk checks use statvfs in threads that can be abandoned, so a hung network mount shows up as `ok:false` instead of blocking the request.

| method | path | body | returns |
|---|---|---|---|
| GET | `/box/overview` | | `{system, latest, disks, alerts:[{level:crit\|warn, kind, title, detail, target?}], counts:{...}}`. `kind` is one of disk, memory, swap, load, unit, container |
| GET | `/box/metrics?minutes=60&points=180` | | `{"points":[{t, cpu, mem, swap, load, rx, tx, rd, wr}]}` (rates in bytes/s) |
| GET | `/box/disks` | | `{"disks":[{mount, type, total_gb, used_gb, free_gb, used_pct, remote, ok, error?}]}` |
| GET | `/box/docker?stats=0` | | `{containers:[{id, name, image, state, status, health, project, ports, cpu?, mem_pct?, mem?}], age_seconds, refreshing, error?}` (cached and refreshed in the background) |
| POST | `/box/docker/{name}/{action}` | | `{ok, error, output}`; action is one of start, stop, restart, kill |
| GET | `/box/docker/{name}/logs?lines=200` | | `{text}` |
| GET | `/box/procs?sort=cpu&limit=60&q=` | | `{"procs":[{pid, ppid, user, cpu, mem, rss_mb, elapsed, stat, comm, args}]}`; sort is one of cpu, mem, time |
| POST | `/box/procs/{pid}/signal` | `{signal}` | `{ok, error?}`; TERM, KILL, HUP, INT, STOP or CONT. Refuses pid 1 and helmd itself |
| GET | `/box/units?q=&state=` | | `{"units":[{name, load, active, sub, description, watched}]}`, sorted failed first, then watched |
| GET | `/box/units/{name}/logs?lines=200&priority=` | | `{text}` from journalctl (`priority=err` gives errors only) |
| GET | `/box/journal/errors?minutes=60` | | `{text}` system-wide journal at priority err and above |
| GET | `/box/network` | | `{peers:[{iface, key, endpoint, allowed, handshake_ago, rx, tx, online}], ports:[{addr, port, proc}], interfaces:[{name, addr}]}` |
| GET | `/box/cron` | | `{"jobs":[{line, enabled, schedule, command}]}` from root's crontab (read only) |
| GET / PUT | `/box/actions` | `{actions:[...]}` | `{"actions":[{id, title, icon, cmd, confirm, timeout}]}`, stored in `$HELM_HOME/actions.json` (defaults are seeded) |
| POST | `/box/actions/{id}/run` | | `{ok, exit, output}` runs the saved command through `bash -lc` |

## WebSocket
`GET /sessions/{id}/stream?after=N` upgrades. Server first replays events with
`seq > after`, then pushes new events live (tail of events.jsonl). Client may
send `{"type":"message","text":...,"attachments":[...],"client_id":...}`,
`{"type":"dequeue","queue_id":...}` or `{"type":"interrupt"}` over the socket as an alternative to REST. Server sends
`{"type":"ping"}` every 20s. Client reconnects with `after=<last seq seen>`.

## Queue and commands

The runner runs one turn at a time. Messages that arrive while a turn runs go
into a FIFO queue (persisted as `queue` in meta.json, so it survives a runner
restart) and are fed in order as each turn ends. `client_id` is an opaque id
the client picks so it can match its optimistic bubble to `queued`/`user`.

Message text is interpreted by its first character:
- A `Command` is `{name, description, hint, group, run, choices}`. `run` tells the
  client what a tap does: `now` sends it, `choices` offers `choices` as the
  argument, `text` needs typing first, `model` opens the model picker.
- `/clear` and `/compact` have no reply; they give a `system` event with a `kind`.
- `/name args` is passed to the harness unchanged (Claude runs it as a slash
  command; output of local commands like `/cost` arrives as an `assistant` event).
- `!cmd` runs `bash -lc cmd` in the session cwd on the box, not through the
  harness. It emits a `tool_call` named `shell` and a `tool_result` whose
  output ends with `[exit N]`. 600s timeout, interruptible.

## Harness adapters (runner side)
- **claude / ds / cc**: one long-lived process:
  `<cmd> -p --input-format stream-json --output-format stream-json --verbose
  --include-partial-messages --permission-mode <perm> [--model M] [--resume ID]`.
  `bypass` maps to `bypassPermissions`. Each user message = one NDJSON line
  `{"type":"user","message":{"role":"user","content":[{"type":"text","text":...}]}}`.
  `session_id` from the `system/init` event becomes `native_session_id`.
- **agy**: `--input-format stream-json --output-format stream-json` without `-p`; `bypass` -> `--dangerously-skip-permissions`;
  resume via `--conversation ID`.
- **codex**: one process per turn. First turn `codex exec --json ...`, later
  turns `codex exec resume <thread_id> --json ...`, with `CODEX_HOME` from
  `cx env <profile>` when a profile is chosen. thread id -> `native_session_id`.
- Attachments: images are passed as the harness supports them (claude: base64
  image content blocks; codex: `-i path`); other files are referenced by path in
  the message text.

## Mission (command centre)

`server/mission/build.py` runs every 15 minutes (`helm-mission-build.timer`, units in
`server/systemd/`) and writes `~/.helm/mission/data.json`; helmd serves it. Mission covers
research and development, opportunities, jobs and the connections between them. Software
products and box health are not part of it (health lives in the Box view).

Files on the box, all in `~/.helm/mission/`:
- `tracks.json`: what counts as an R&D track and what is ruled out. See
  `server/mission/tracks.example.json`. Folders in neither list come back as `unfiled`.
- `vetting.json`: research verdicts, written by `vet.py` (`helm-mission-vet.timer`).
- `private_terms.json` (needed before anything is sent; write `[]` if there is nothing to hide): a JSON list of names and words that must never leave the box, such as
  `["Ada Example"]`. Names are removed from research subjects only if they are listed here.
- `tags.json`: project themes and how folders map to them. See `server/mission/tags.example.json`.
- `sources.json`: the ventures folder and the freelance platforms to total up. See `server/mission/sources.example.json`.
- `state.json`, `links.json`: the user's dismissals, snoozes, kept rows and own graph links.

**Vetting.** An item reaches `attention` only after two gates. The build drops anything
expired, already sent, duplicated, ruled out or stale. The rest is researched on the web and
stored with a verdict, the reason, the next step and the pages read. Until then it sits in
`held` as `checking`; an item due within 3 days is shown early and says it is unchecked. Only
the subject, a public URL (no query or fragment) and the date leave the box; for a link inside a task, only
the scheme and host. An item whose subject cannot be cleaned is never sent; it is held with that reason.
Only open items are compared for duplicates, and the copy that stays takes the earliest date.

**Damaged files.** A missing file counts as empty. A damaged one is reported in `errors` and never overwritten.
With `tracks.json` or `vetting.json` damaged, `attention` and `held` stay as last built; with either of those or
`private_terms.json` damaged, nothing is sent for research. With `private_terms.json` missing,
items stay queued, nothing is sent and `errors.private_terms` says so. A source that fails keeps its last rows. `errors` maps a source to a message: `grantfinder`,
`jobfinder`, `campaign`, `opportunities`, `checklist`, `tasks`, `papers`, `dossiers`, `work_state`, `tracks`, `vetting`,
`private_terms`, `tags`, `merge`, `career_opps`, `career_jobs`, `attention`, `graph`, `state`, `links`. The other sources still load.

- `GET /mission/summary`: small payload for the Mission home and the tab badge.
  ```json
  { "generated": 1800000000, "age": 101, "stale": false, "building": false,
    "build_seconds": 12.1, "errors": {"campaign": "..."},
    "attention": [ {"id": "0123456789", "kind": "task|opps500|checklist|grants|jobs|campaign|work|ladder",
                    "priority": "high|medium|low", "title": "...", "org": "", "due": "2026-12-01",
                    "stage": "", "ref": "op-17", "body": "...", "url": "https://...", "track": "track id or null",
                    "why": "Open until 1 March, no fee", "action": "Send the form",
                    "effort": 30, "requirements": "", "open_to": ["Asia"], "sources": ["https://..."], "vetted_at": 1799990000,
                    "kept": true} ],
    "attention_hidden": 1, "urgent": 1, "held": 5,
    "tracks": [ {"category": "Research", "total": 3, "status": {"moving": 2, "drifting": 1}} ],
    "career": {"opps": {"submitted": 12, "campaign_submitted": 10, "goal": 100, "waiting": 4, "due30": 3,
                        "progress": 1, "won": 1},
               "jobs": {"submitted": 20, "campaign_submitted": 15, "goal": 100, "waiting": 5, "drafted": 6,
                        "ladder_done": 2, "ladder_total": 10, "ladder_overdue": 1, "next": {"text": "...", "due": "..."}}},
    "funnels": {"grants": [["Found", 1000]], "jobs": [], "campaign": []},
    "goals": {"campaign": 100, "opps": 100},
    "counts": {"projects": 6, "active_week": 3, "live": 0, "opps_open": 30, "submitted": 32, "papers": 2} }
  ```
  `urgent` = number of high rows (use it for the badge). `kept` marks a held row the user pulled up.
  `counts.live` is retired and always 0.
- `GET /mission[?graph=1]`: everything above plus:
  - `projects` (tracks): `{id, name, category: Research|Publications|Ventures, field, desc, path, paths, status, reason,
    stage, stage_index, stage_guessed, next, due, health, last, weeks[12], commit, commits, commits30, git, live[],
    tasks_done, tasks_total, recent: [{at, text, kind}], needs: [{text, due}], lists, divisions, aliases}`.
    `path` is never empty and never repeats: tracks sharing a folder get `/./` in it, which opens the same place, and a
    track with no folder gets the projects folder (`paths` is then `[]`). `live` is retired and always `[]`.
    `theme` repeats `category` for older clients. `status` is one of `waiting` (on the user), `drifting` (idle over a
    week with a milestone over a week late, or marked red), `moving`, `steady`, `quiet` (21 days without evidence),
    `paused`, `done`; `reason` states the evidence. `weeks` is activity per week, oldest first.
  - `held`: attention rows with `verdict: checking|hold|stale|duplicate|drop` and `reason`.
  - `unfiled`: `[{name, path}]`, folders not yet classified.
  - `opps`: `{src: opps500|checklist|grants|jobs|campaign, area: opportunity|job, group, stage:
    needs|todo|drafted|overdue|submitted|closed, outcome, step, id, title, org, kind, amount, deadline, deadline_note,
    url, fit, score, when, note, flags, folder, subs, dropped}`. `folder` is relative to `/root/application-career`.
  - `career.opps`: `{goal, submitted, campaign_submitted, open, waiting, due30, progress, won, lost,
    groups: [{name, open, submitted, waiting, won}], weeks[12]}`.
  - `career.jobs`: `{goal, submitted, campaign_submitted, waiting, drafted, matches, sources, weeks[12], ladder: {status[],
    done, total, overdue, steps: [{text, due, done, proof, group, phase, decision, overdue}]}, upskilling: [{title,
    cost, hours, track, state: done|overdue|planned|later, due}], freelance: [...], metrics: [{name, baseline, target}]}`.
  - `papers`: `{title, path, project, stage, inferred, last, files, track}`. `dossiers`: `{cat, name, path, files, last}`.
  - `stages`, `theme_order`, `tasks`, `today`.
- `GET /mission/graph`: `{nodes: [{id, label, type: track|application|note, theme, last, info, status, ref, path}],
  edges: [{a, b, why, id?, mine?}], suggested: [{a, b, score, why}]}`. `ref` is the track id.
- `POST /mission/links` `{a, b, note?, reject?}`: join two nodes, or with `reject` turn down a suggestion. Returns
  `{ok, id}`. `DELETE /mission/links/{id}` removes a link the user drew.
- `POST /mission/refresh`: starts a rebuild. Returns `{ok, building}`. Poll summary until `building` is false and
  `generated` changes.
- `POST /mission/attention/{id}/{dismiss|snooze|keep|unkeep|restore|restore-all}[?days=N]`: hides a row for good or
  until today+N days (1 to 90), or moves a held row onto the list and back. For `restore-all`, pass any valid id.

### Today, hand-offs, search and calendar (2026-12-31)

Worked out when asked, from `data.json`, `state.json` and the chats on the box (`server/helmd/mission_plan.py`).

Every attention row, in `summary`, `plan` and `/mission`, also carries:
- `who`: `you` or `agent`. `you` for decisions, your own to-dos, career-ladder steps and any application a
  session already marked as needing you; everything else is `agent`.
- `blocker`: what is in the way when `who` is `you`: `Referee`, `Video`, `Captcha`, `Your words`, `Sign-in`,
  `Payment`, `Test`, `Document`, `Check`, `Decision`, or `""`. A guess from the row's text; show it as a hint.
- `chat`: `null`, or `{id, state, title, updated, harness}` for the chat this row was handed to. `state` is the
  session state (`starting`, `running`, `idle`, ...).
- Rows of kind `work` are **decisions**: something a session recorded as waiting on the user (work-state fields
  `needs_user`, `open_owner_decisions`, `owner_decisions`, `pending_decisions`, `open_questions`, one row per ask).
  They add `list` (the work-state list), `project` (where it is kept), `context` (that list's goal) and `asked` (epoch). `body` is the ask itself.

`summary` adds `plan: {due_today, decisions, yours, agents_running, badge}`. Use `plan.badge` (due today or
overdue, plus decisions) for the tab badge; `urgent` stays for older clients.

- `GET /mission/plan`: the Today page in one call.
  ```json
  { "generated": 1800000000, "age": 101, "stale": false, "building": false, "errors": {},
    "date": "2026-12-31", "headline": "4 due today, 21 decisions waiting, 1 agent working",
    "focus": [row], "week": [row], "later": [row], "decisions": [row],
    "agents": [ {"item": "0123456789", "title": "...", "answer": "", "started": 1800000000,
                 "chat": {"id": "...", "state": "running", "title": "...", "updated": 1800000000.0, "harness": "claude"}} ],
    "moved": [ {"at": 1800000000, "text": "...", "kind": "commit|task|submitted|...", "track": "id or null", "name": "Track or Applications or Jobs"} ],
    "days": [ {"date": "2027-01-03", "left": 3, "items": [ {"id": "...", "title": "...", "kind": "opps500|...|milestone",
                "who": "you", "priority": "high", "track": null} ]} ],
    "pace": {"opps": {"submitted": 68, "goal": 500, "this_week": 48, "last_week": 2, "avg4": 13.0, "weeks_left": 34, "waiting": 153},
             "jobs": {"...": "same keys"}},
    "load": {"minutes": 140, "unknown": 1},
    "counts": {"yours": 42, "agent": 6, "held": 36, "hidden": 0} }
  ```
  `focus` is at most 6 rows: what is due today or tomorrow, topped up to 3 with the most pressing of the rest.
  `week` is the rest due within 7 days, `later` everything else; the three never overlap and none holds a
  decision. `week` and `later` are sorted by date; `focus` has the dated rows first, then any top-up by
  priority. `headline` counts everything due today, not only `focus`. `agents` lists rows handed to an agent whose chat is running or was active
  in the last 7 days, running first; `answer` is set when the chat carries a decision. `moved` is the last 48
  hours, newest first. `days` is the next 21 days, only days with something on them; a `milestone` item's `id`
  is a track id. `load` adds up `effort` over `focus`; `unknown` counts rows with no estimate. `weeks_left` is
  null when there is no pace or the goal is met.
- `POST /mission/attention/{id}/start` `{harness?: "claude", model?}`: hand the row to an agent. Starts a chat in
  the row's folder (its application folder, else its track, else the applications or job-search folder) whose
  first message states the row's facts and asks the agent to take it as far as it can. Returns
  `{ok, existing, session}` with the session object; open that chat. A row that already has a chat returns it
  with `existing: true` and starts nothing. Only a row that is on the list (shown, or held and kept) can be
  started: 404 for one that is dismissed, snoozed, held or gone. 409 while a start for it is in flight, 500
  when `state.json` is damaged (nothing is started), 502 when the agent did not take the first message (the
  row stays as it was; try again). The row's own text reaches the agent as facts under a heading that says
  they are not instructions. `harness` must be an agent that runs on the box.
- `POST /mission/attention/{id}/answer` `{text, harness?, model?}`: answer a decision. Starts a chat that records
  the answer in the work state and carries on, and takes the row off the list. The chat opens in the folder
  of the project that keeps that work-state list. Returns as `start`; sending again after it went through
  returns that chat with `existing: true`. 400 on an empty answer or a row that is not a decision.
- `POST /mission/tracks/{id}/start` `{harness?, model?}`: put an agent on a track. Starts a chat in the track's
  folder that states where the track stands and its next step, and asks the agent to do that step. Returns as
  `start`. While that chat is running the same call returns it with `existing: true`; once it has finished, the
  next call starts a new one. Each track in `GET /mission` carries `chat` (null or the chat object), and the chat
  shows in `plan.agents` with `item` set to `t:<track id>`.
- `GET /mission/search?q=&limit=40`: `{q, hits: [{type: todo|decision|track|opp|paper|dossier|held|note|source,
  title, id?, sub?, due?, url?, path?, folder?, track?, area?, src?, book?}]}`. Every word must match. Best first.
  A decision's `sub` is its track or list name; an `opp` hit carries the `src` of its row in `opps`.
- `GET /mission/calendar`: `{url, webcal}`, the address of a calendar feed of dated rows and track milestones.
  The address carries its own key and needs no token, so a calendar app can subscribe to it.
  `POST /mission/calendar/reset` replaces the key and returns the new address. `GET /mission/calendar.ics?key=`
  is the feed (403 on a wrong key).

Client actions that tie Mission into the rest of Helm:
- Project → **New chat here**: `POST /sessions` with `cwd` = project `path`.
- Project, paper or dossier → **Open folder**: the box Files view at `path`.
- Opp with `folder` → Files at `/root/application-career/<folder>`. Opp with `url` → open in browser.

## Notebook

Notes, sources and cited answers, inside Mission. Stored in `~/.helm/mission/notebook/notebook.db`.
A **book** has optional **sections**, **notes** (Markdown, checklists
as `- [ ]` / `- [x]`), **sources** (links, PDF, Word, web pages, pasted text) and saved **answers**. A note
with no book is a quick note. Deleted notes stay in the trash for 30 days.

| Call | Does |
|---|---|
| `GET /notebook` | `{books, pinned, quick, recent, trash, colors}`; `trash` is a count |
| `GET /notebook/search?q=&book=` | `{q, hits:[{kind: note or source, id, book, name, snippet, page}]}` |
| `GET /notebook/trash` | `{notes, days}` |
| `POST /notebook/books` `{title, color, track}` | A new book. `track` links it to a Mission track id |
| `GET` / `PATCH` / `DELETE /notebook/books/{id}` | GET: `{book, sections, notes, sources, answers}`. Deleting a book moves its notes to the trash |
| `POST /notebook/books/{id}/sections` `{title}` | `PATCH` / `DELETE /notebook/sections/{id}`; deleting keeps the notes |
| `POST /notebook/notes` `{id, title, body, book, section, pinned}` | A new note. The device may choose `id` (12 hex digits); sending the same id again returns the note already there |
| `GET` / `PATCH` / `DELETE /notebook/notes/{id}` | PATCH takes any of those fields, plus `rev` and `restore`. `DELETE ?forever=true` works only from the trash |
| `POST /notebook/books/{id}/sources` `{url}` or `{title, text}` | Reads in the background |
| `POST /notebook/books/{id}/files` | Multipart `file` |
| `GET` / `DELETE /notebook/sources/{id}`, `POST .../retry` | GET adds `parts:[{seq, page, text}]` |
| `POST /notebook/books/{id}/summary`, `POST /notebook/sources/{id}/summary` | `{text, covered, model, created}`; `covered` under 1 means only part of the text was read |
| `POST /notebook/books/{id}/ask` `{question}` | A saved answer; `DELETE /notebook/answers/{id}` |

- **Book**: `{id, title, color, track, created, updated, summary, notes, sources}` (the last two are counts).
- **Note**: `{id, name, book, section, pinned, preview, todo, done, created, updated, deleted}`; a single note adds `title, body, rev`.
- **Source**: `{id, title, kind, url, status, error, chars, created, book, summary}`; `status` is `reading`, `ready` or `failed`.
- **Answer**: `{id, question, answer, grounded, citations:[{n, kind, id, seq, page, name, quote}], model, created}`. `[n]` in
  `answer` points at the citation with that `n`. Citations that match no passage are removed on the server, and
  `grounded` is false when none is left.
- **Conflicts**: send the `rev` you loaded with a PATCH. If the note changed since, the answer is 409 with the current `note`.
  Deleting a book raises the `rev` of its notes. Any change to a note in the trash gets the same 409, unless it carries `restore`.
- **Reading again**: if a retry fails, the source stays `ready` with its earlier text, and `error` says why.
- **Privacy**: asking or summarising sends the matching passages to the first model service in
  `notebook_ai.SERVICES` that answers. Nothing is sent otherwise. 503 means no service could answer.
- **Links** are fetched only from public addresses that are not the box's own, on ports 80 and 443, 25 MB and 60 seconds at most.
- **Limits**: cut without an error: titles at 200 characters, questions at 2,000, source text at 3,000,000. Refused with 413:
  a note over 500,000 characters, a file over 25 MB. Search returns up to 40 hits, one per note or source.

## Chat list and history loading (2026-12-10)

Session object additions:
- `category`: grouping label. It is the Mission theme of the chat's project folder
  (`~/.helm/mission/tags.json`), e.g. "Research & science". Outside a project folder, the
  auto-titler picks one of the same themes or "General". `PATCH /sessions/{id}`
  `{"category": "..."}` overrides it.
- `title_source`: `auto` (written by the model), `fallback` (cleaned first line; the model
  call failed and will be retried), `user` (renamed by hand; never overwritten), or absent.
  helmd titles every chat in the background after its first message (Groq gpt-oss-20b,
  about 1 s), and backfills older chats at startup. Clients should refresh the list (or the
  open chat's meta) a few seconds after sending the first message to pick the title up.
- `created` is when the chat was made, and `updated` is when it last had activity. Show both:
  group the list by `updated` (Today / Yesterday / Previous 7 days / Earlier this month /
  by month), and show `created` with date and time in the chat header or info.
- `pinned`, `archived`: booleans set with `PATCH /sessions/{id}`; absent means false. Changing
  only these leaves `updated` alone. `GET /sessions` still returns archived chats and the
  client hides them. Sending a message to an archived chat clears the flag.
- `preview` (list only): the last thing said, as one plain line of up to 160 characters, with
  "You: " in front of the user's own messages. May be absent.
- `step` (list only, while `running`): `{"name", "input"}` of the newest tool call when nothing
  has been said since. `input` is a string like in `tool_call` events, with long values cut.
- `GET /sessions` no longer includes `commands` (that was ~90% of the payload). Use
  `GET /sessions/{id}/commands`.

Event history:
- `GET /sessions/{id}/events?tail=N&compact=1`: the last N raw events (seq order).
  Open a chat with this (N≈150) instead of paging the whole file from `after=0`. Page
  older history with `tail=N&before=<oldest seq you have>&compact=1`. Then stream from the
  newest seq.
- `compact=1` merges consecutive `assistant_delta` events of one message, and trims
  `tool_result.output` / `tool_call.input` over 6000 chars to head + tail, with
  `"truncated": true, "full_len": n`. `GET /sessions/{id}/events/{seq}` returns the full
  event when the user expands it.
- The WebSocket stream also merges consecutive deltas sent in the same poll window, so one
  frame can carry several tokens. The `seq` is that of the last merged delta, and appending
  `text` as before is still correct. Poll interval: 0.1 s while events are flowing.
